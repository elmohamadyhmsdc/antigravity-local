"""Stateless clothing restyle and character LoRA adapters over the installed engines."""

import base64
import json
import math
import queue
import re
import shutil
import subprocess
import tempfile
import threading
import time
import zipfile
from pathlib import Path, PurePosixPath
from types import SimpleNamespace

import cv2
import numpy as np

from . import APP_DIR
from .errors import ApiError, bad_request
from .schemas import CHARACTER_FACE_MODEL_ID
from . import EMBEDDING_MODEL_ID

ARTIFACT_TYPES = {'undress_image', 'build_lora_dataset', 'train_lora', 'generate_lora_images', 'build_identity'}
CHECKPOINT_NATIVE_FAILURES = {0xC0000005, 0xC0000006}


class PortraitGenerationError(ValueError):
    """A public generation failure message with no internal paths or model data."""


def dataset_anchor(params):
    """Decode the explicitly identified embedding space; legacy requests are ArcFace."""
    model = params.get('identity_model_id', EMBEDDING_MODEL_ID)
    if model not in (EMBEDDING_MODEL_ID, CHARACTER_FACE_MODEL_ID):
        raise ValueError('Unsupported identity model.')
    raw = base64.b64decode(params['anchor_embedding'], validate=True)
    expected = 768 if model == CHARACTER_FACE_MODEL_ID else 512
    if len(raw) != expected * 4:
        raise ValueError('Wrong identity embedding size.')
    anchor = np.frombuffer(raw, dtype='<f4').copy()
    norm = float(np.linalg.norm(anchor))
    if not np.isfinite(anchor).all() or not math.isfinite(norm) or norm < 1e-8:
        raise ValueError('Invalid identity embedding.')
    return model, anchor / norm


def bounded(params, key, default, low, high, integer=False):
    value = params.get(key, default)
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value) or not low <= value <= high:
        raise bad_request(f'{key} must be between {low} and {high}.')
    if integer and type(value) is not int:
        raise bad_request(f'{key} must be an integer.')
    return value


def validate_artifact(body, caps):
    kind, params, inputs = body.get('type'), body.get('params'), body.get('inputs')
    if kind not in ARTIFACT_TYPES or not isinstance(params, dict) or not isinstance(inputs, dict):
        raise bad_request('A supported Studio type, params and inputs are required.')
    slots = {'undress_image': ('image', {'image', 'refs'}), 'build_lora_dataset': ('images', {'images'}),
             'train_lora': ('dataset', {'dataset'}), 'generate_lora_images': ('lora', {'lora', 'reference'}), 'build_identity': ('images', {'images'})}
    required, allowed = slots[kind]
    if required not in inputs or set(inputs) - allowed:
        raise bad_request('The job has missing or unsupported input slots.')
    for name, value in inputs.items():
        if name in ('images', 'refs'):
            limit = 64 if name == 'images' else 4
            if not isinstance(value, list) or not 1 <= len(value) <= limit:
                raise bad_request(f'{name} must contain 1 to {limit} images.')
        elif not isinstance(value, str):
            raise bad_request(f'{name} must reference one blob.')
    trigger = params.get('trigger_word')
    if kind not in ('undress_image', 'build_identity') and (not isinstance(trigger, str) or re.fullmatch(r'[A-Za-z][A-Za-z0-9_]{2,63}', trigger) is None):
        raise bad_request('Use a trigger word of 3 to 64 letters, digits or underscores.')
    engine = {'undress_image': 'undress', 'train_lora': 'lora_train', 'generate_lora_images': 'lora_generate', 'build_identity': 'identity_bundle'}.get(kind)
    if engine and not caps['engines'][engine]:
        raise ApiError(409, 'engine_unavailable', 'The required engine is unavailable on this PC.')
    if kind in ('undress_image', 'generate_lora_images'):
        for key in ('prompt', 'negative_prompt'):
            if key in params and (not isinstance(params[key], str) or len(params[key]) > 4000):
                raise bad_request(f'{key} must be text of at most 4000 characters.')
        bounded(params, 'seed', -1, -1, 2**31-1, True)
        bounded(params, 'steps', 26, 5, 80, True)
        bounded(params, 'guidance_scale', 6, 1, 15)
    if kind == 'undress_image':
        allowed_params = {'prompt', 'negative_prompt', 'seed', 'steps', 'guidance_scale', 'strength', 'face_bbox',
                          'ref_scale', 'refine', 'refine_strength', 'refine_steps', 'controlnet_scale'}
        bounded(params, 'strength', .6, .05, 1)
        bounded(params, 'ref_scale', .85, 0, 1)
        bounded(params, 'refine_strength', .4, .05, 1)
        bounded(params, 'refine_steps', 35, 5, 80, True)
        bounded(params, 'controlnet_scale', 0, 0, 1)
        if 'refine' in params and not isinstance(params['refine'], bool):
            raise bad_request('refine must be true or false.')
        if params.get('refine', True) and not caps['engines'].get('restyle_refine', caps['engines']['undress']):
            raise ApiError(409, 'engine_unavailable', 'SDXL refinement weights are unavailable. Turn off refinement to use basic Restyle.')
        box = params.get('face_bbox')
        if box is not None and (not isinstance(box, dict) or set(box) != {'x','y','w','h'} or any(
                isinstance(v, bool) or not isinstance(v, (float,int)) or not math.isfinite(v) or v < 0
                for v in box.values()) or box['w'] <= 0 or box['h'] <= 0):
            raise bad_request('The protected face box is invalid.')
    elif kind == 'build_identity':
        allowed_params = {'label', 'min_quality', 'top_k'}
        if 'label' in params and (not isinstance(params['label'], str) or len(params['label']) > 128):
            raise bad_request('label must be text of at most 128 characters.')
        bounded(params, 'min_quality', 0.25, 0.0, 1.0)
        bounded(params, 'top_k', 20, 1, 100, True)
    elif kind == 'build_lora_dataset':
        allowed_params = {'trigger_word', 'repeats', 'anchor_embedding', 'identity_model_id', 'max_frames_per_video',
                          'enable_face_detailer', 'resolution_mode', 'training_views', 'training_outlines', 'dataset_mode'}
        if params.get('dataset_mode', 'full') not in ('full', 'face_only'):
            raise bad_request("dataset_mode must be 'full' or 'face_only'.")
        if 'training_views' in params:
            views = params['training_views']
            if (params.get('identity_model_id', EMBEDDING_MODEL_ID) != EMBEDDING_MODEL_ID
                    or not isinstance(views, list) or len(views) != len(inputs['images'])
                    or any(v not in ('original', 'portrait', 'body', 'confirmed_body') for v in views)):
                raise bad_request('Provide one supported training view per human dataset input.')
        if 'training_outlines' in params:
            outlines, views = params['training_outlines'], params.get('training_views')
            if not isinstance(outlines, list) or views is None or len(outlines) != len(views):
                raise bad_request('Training outlines must align with training views.')
            for view, outline in zip(views, outlines):
                if outline is None:
                    continue
                if (view not in ('body', 'confirmed_body') or not isinstance(outline, list)
                        or not 6 <= len(outline) <= 192 or len(outline) % 2
                        or any(type(v) not in (int, float) or not 0 <= v <= 1 for v in outline)):
                    raise bad_request('Use a normalized body polygon with 3 to 96 points.')
        if 'enable_face_detailer' in params and not isinstance(params['enable_face_detailer'], bool):
            raise bad_request('enable_face_detailer must be true or false.')
        # Older phone builds sent the training resolution with the dataset job, and a failed job that is
        # retried re-sends its stored request: accepted (checked, not used - it is a training setting).
        if 'resolution_mode' in params and params['resolution_mode'] not in ('512x768', '512x512'):
            raise bad_request("resolution_mode must be '512x768' or '512x512'.")
        bounded(params, 'repeats', 20, 1, 100, True)
        bounded(params, 'max_frames_per_video', 12, 1, 24, True)
        try:
            dataset_anchor(params)
        except (ValueError, TypeError, KeyError):
            raise bad_request('A valid identity anchor for the selected model is required.')
    elif kind == 'train_lora':
        allowed_params = {'trigger_word','output_name','base_checkpoint','epochs','network_dim','network_alpha','learning_rate','batch_size','max_resolution','identity_model_id','preserve_body_framing'}
        output_name=params.get('output_name','character')
        if not isinstance(output_name,str) or re.fullmatch(r'[A-Za-z0-9_-]{1,64}',output_name) is None:
            raise bad_request('Use a simple model output name.')
        bounded(params, 'epochs', 10, 1, 50, True)
        dim = bounded(params, 'network_dim', 32, 4, 128, True)
        bounded(params, 'network_alpha', 16, 1, dim, True)
        bounded(params, 'learning_rate', .0001, .000001, .001)
        bounded(params, 'batch_size', 1, 1, 2, True)
        if params.get('max_resolution',512) not in (512,768):
            raise bad_request('Choose 512 or 768 resolution.')
        if 'preserve_body_framing' in params and not isinstance(params['preserve_body_framing'], bool):
            raise bad_request('preserve_body_framing must be true or false.')
    else:
        allowed_params = {'trigger_word','base_checkpoint','prompt','negative_prompt','seed','steps','guidance_scale',
                          'num_images','lora_scale','multi_angle','reference_mode','reference_strength','reference_scale','identity_model_id',
                          'generation_mode','aspect_ratio','pose_media_id','enable_face_detailer','pose_strength','angles','head_poses'}
        if 'head_poses' in params:
            poses = params['head_poses']
            if ('angles' in params or 'reference' in inputs or params.get('generation_mode', 'portrait') != 'portrait'
                    or not isinstance(poses, list) or not 1 <= len(poses) <= 16
                    or len(poses) != params.get('num_images', 4)
                    or any(not isinstance(pose, dict) or set(pose) != {'yaw', 'pitch', 'roll'}
                           or any(type(v) not in (float, int) or not -180 <= v <= 180 for v in pose.values())
                           for pose in poses)):
                raise bad_request('Provide one valid yaw, pitch and roll per requested portrait.')
        if 'angles' in params:
            from lora_generate import ANGLE_PROMPTS
            names = params['angles']
            if (not isinstance(names, list) or not 1 <= len(names) <= 16
                    or any(not isinstance(n, str) or n not in ANGLE_PROMPTS for n in names)):
                raise bad_request('angles must list 1 to 16 of: ' + ', '.join(ANGLE_PROMPTS) + '.')
            if len(names) != params.get('num_images', 4):
                raise bad_request('angles must have one entry per image (num_images).')
            if 'reference' in inputs or params.get('generation_mode', 'portrait') != 'portrait':
                raise bad_request('Head angles are for portraits without a reference image.')
        bounded(params, 'num_images', 4, 1, 16, True)
        bounded(params, 'lora_scale', .75, 0, 1.5)
        bounded(params, 'reference_strength', .6, .05, 1)
        bounded(params, 'reference_scale', .5, 0, 1)
        if params.get('reference_mode','composition') not in ('composition','style','both'):
            raise bad_request('Choose a supported reference mode.')
        if 'multi_angle' in params and not isinstance(params['multi_angle'], bool):
            raise bad_request('multi_angle must be true or false.')
        if 'generation_mode' in params and params['generation_mode'] not in ('portrait', 'full_body'):
            raise bad_request("generation_mode must be 'portrait' or 'full_body'.")
        if 'aspect_ratio' in params and params['aspect_ratio'] not in ('square', 'vertical_768', 'tall_896'):
            raise bad_request("aspect_ratio must be 'square', 'vertical_768', or 'tall_896'.")
        if 'pose_media_id' in params and (isinstance(params['pose_media_id'], bool) or not isinstance(params['pose_media_id'], int)):
            raise bad_request('pose_media_id must be an integer ID.')
        if 'enable_face_detailer' in params and not isinstance(params['enable_face_detailer'], bool):
            raise bad_request('enable_face_detailer must be true or false.')
        if 'pose_strength' in params:
            bounded(params, 'pose_strength', 1.0, 0, 2)
    if set(params) - allowed_params:
        raise bad_request('An unsupported job option was supplied.')
    if kind in ('train_lora','generate_lora_images') and 'identity_model_id' in params and params['identity_model_id'] not in (EMBEDDING_MODEL_ID, CHARACTER_FACE_MODEL_ID):
        raise bad_request('Unsupported identity model.')
    if kind in ('train_lora','generate_lora_images') and params.get('base_checkpoint') not in caps['lora_base_checkpoints']:
        raise bad_request('Choose a base checkpoint reported by this PC.')


def extract_dataset(source, directory):
    """Accept only bounded image/caption bundles; never extract executables or serialized state."""
    total = 0
    with zipfile.ZipFile(source) as archive:
        entries = archive.infolist()
        if len(entries) > 2048:
            raise ValueError('The dataset contains too many files.')
        for entry in entries:
            name = PurePosixPath(entry.filename)
            if name.is_absolute() or '..' in name.parts or '\\' in entry.filename or ':' in entry.filename:
                raise ValueError('Unsafe dataset filename.')
            if entry.is_dir():
                continue
            if name.suffix.lower() not in ('.jpg','.jpeg','.png','.txt') or len(name.parts) != 2:
                raise ValueError('Datasets may contain only images and captions in one training folder.')
            match=re.fullmatch(r'(\d+)_[A-Za-z0-9_]+ person', name.parts[0])
            if not match or not 1<=int(match.group(1))<=100:
                raise ValueError('The training folder must use the repeats_trigger person layout.')
            total += entry.file_size
            if total > 512*1024*1024 or entry.file_size > (8192 if name.suffix == '.txt' else 32*1024*1024):
                raise ValueError('The expanded dataset is too large.')
            if (entry.external_attr >> 16) & 0o170000 == 0o120000:
                raise ValueError('Dataset links are not allowed.')
            destination = directory.joinpath(*name.parts)
            destination.parent.mkdir(parents=True, exist_ok=True)
            with archive.open(entry) as src, open(destination,'wb') as target:
                shutil.copyfileobj(src,target)
    folders = [p for p in directory.iterdir() if p.is_dir()]
    if len(folders) != 1:
        raise ValueError('Choose one character dataset.')
    images = [p for p in folders[0].iterdir() if p.suffix.lower() in ('.jpg','.jpeg','.png')]
    if len(images) < 5 or any(not p.with_suffix('.txt').exists() for p in images):
        raise ValueError('Training needs at least five captioned images.')
    return folders[0]


def run_artifact(job, directory, report, stopped, ctx):
    kind, params = job['type'], job['params']
    if kind in ('undress_image','train_lora','generate_lora_images') and hasattr(ctx.engines,'unload'):
        ctx.engines.unload()
    if kind == 'undress_image':
        from undress_core import UndressClient, VENV_AI_PYTHON, UNDRESS_SCRIPT
        import os
        client = UndressClient(VENV_AI_PYTHON, UNDRESS_SCRIPT,
                              env=dict(os.environ,HF_HUB_OFFLINE='1',TRANSFORMERS_OFFLINE='1'))
        payload = dict(params, image_path=str(directory/'input.image'),
                       ref_images=[str(p) for p in sorted(directory.glob('input.refs.*'))])
        box = payload.get('face_bbox')
        if box is not None:
            payload['face_bbox'] = [box['x'],box['y'],box['x']+box['w'],box['y']+box['h']]
        def status(message):
            if stopped():
                client.close()
                raise InterruptedError()
            report(.25,'Restyling clothing')
        try:
            if stopped(): return None
            result = client.generate(payload, timeout=7200, status_callback=status, stop_requested=stopped)
            if stopped(): return None
            if not result.get('success'):
                # The worker's own traceback is the only place the real cause lives; keep it in the PC log.
                import logging
                logging.getLogger('mobile_api').error('Restyle worker failed: %s\n%s',
                    result.get('error') or '(no message)', result.get('traceback') or '(no traceback)')
                raise ValueError(result.get('error') or 'Clothes restyle failed in the venv_ai worker; see the PC log.')
            (directory/'result.png').write_bytes(base64.b64decode(result['output_image'],validate=True))
            return {'seed':params.get('seed',-1)}
        except InterruptedError:
            return None
        finally:
            client.close()
    if kind == 'build_identity':
        from identity_bundle import build_identity_bundle_from_images
        ctx.engines.load(faces=True)
        inputs = sorted(directory.glob('input.images.*'))
        if not inputs:
            raise ValueError('No input images provided for identity bundle.')
        report(0.1, 'Detecting and aligning source faces')
        label = params.get('label', 'unnamed')
        min_quality = params.get('min_quality', 0.25)
        top_k = params.get('top_k', 20)
        bundle = build_identity_bundle_from_images(
            inputs,
            label=label,
            detector=getattr(ctx.engines, '_face_app', None),
            min_quality=min_quality,
            top_k=top_k,
        )
        if stopped():
            return None
        if not bundle.sources:
            raise ValueError("No usable source faces were found. Choose clear photos of one person.")
        report(0.9, 'Computing identity consensus and angle profile')
        bundle_file = directory / 'identity_bundle.json'
        bundle_file.write_text(bundle.to_json(indent=2), encoding='utf-8')
        return {
            'identity_id': bundle.identity_id,
            'bundle_hash': bundle.bundle_hash,
            'source_count': len(bundle.sources),
            'excluded_count': len(bundle.excluded_sources),
            'consistency_score': bundle.metrics.get('consistency_score', 0.0),
            'coverage_percentage': bundle.metrics.get('coverage_percentage', 0.0),
        }
    if kind == 'build_lora_dataset':
        from lora_dataset import detect_face_record_from_image, detect_character_record_from_image, _write_dataset_records, WD14Tagger, sample_video_frames
        from face_restore import FaceRestorer
        identity_model, anchor = dataset_anchor(params)
        records = []
        inputs = sorted(directory.glob('input.images.*'))
        if identity_model == CHARACTER_FACE_MODEL_ID:
            import analysis
            ctx.engines.load(faces=False)
            detector, embedder = analysis.get_anime_detector(), analysis.get_ccip_embedder()
            if detector is None or embedder is None:
                raise ValueError('The character face detector or CCIP identity model is unavailable.')
        else:
            ctx.engines.load()
        for index, source in enumerate(inputs):
            if stopped(): return None
            report(index/max(len(inputs),1)*.4,'Finding the selected identity')
            image = cv2.imread(str(source))
            view = params['training_views'][index] if 'training_views' in params else 'original'
            photo = directory/f'photo_{index}.jpg'
            if image is None:
                if view != 'original':
                    raise ValueError('A selected training crop must contain one readable image.')
                frames=sample_video_frames(str(source),directory/'frames'/str(index),max_frames=params.get('max_frames_per_video',12))
                if not frames: raise ValueError('A dataset input is not a readable photo or video.')
            else:
                if max(image.shape[:2])>4096:
                    scale=4096/max(image.shape[:2]);image=cv2.resize(image,None,fx=scale,fy=scale)
                cv2.imwrite(str(photo),image)
                frames=[str(photo)]
            for frame in frames:
                if stopped():return None
                record = (detect_character_record_from_image(frame, detector, embedder, ctx.engines._body, anchor)
                          if identity_model == CHARACTER_FACE_MODEL_ID else
                          detect_face_record_from_image(frame,ctx.engines._face_app,anchor,
                            body_analyzer=getattr(ctx.engines, '_body', None), training_view=view))
                if record is not None:
                    if 'training_outlines' in params:
                        record['training_outline'] = params['training_outlines'][index]
                    records.append(record)
        def crop_progress(fraction,message):
            if stopped(): raise InterruptedError()
            report(.4+.5*fraction,message)
        dataset_mode = params.get('dataset_mode', 'full')
        default_detailer = dataset_mode != 'face_only'
        use_detailer = (
            identity_model != CHARACTER_FACE_MODEL_ID
            and params.get('enable_face_detailer', default_detailer) is not False
        )
        try:
            result = _write_dataset_records(records,params['trigger_word'],'mobile',directory/'dataset',
                params.get('repeats',20),getattr(ctx.engines, '_face_app', None),
                # the face detailer pass: GPEN restores each real face crop (drawn faces never go through it)
                FaceRestorer(model_name='gpen_bfr_512') if use_detailer else None,
                None if dataset_mode == 'face_only' else WD14Tagger(), crop_progress,
                dataset_mode=dataset_mode)
        except InterruptedError: return None
        if result['blocked']: raise ValueError(result['warning'])
        folder = Path(result['dataset_dir'])
        with zipfile.ZipFile(directory/'dataset.zip','w',compression=zipfile.ZIP_STORED) as bundle:
            for name in result['dataset_files']:
                bundle.write(folder / name, f'{folder.name}/{name}')
        return {'trigger_word':params['trigger_word'],'image_count':result['image_count'], 'identity_model_id':identity_model,
                'face_detailer': use_detailer, 'dataset_mode': dataset_mode}
    if kind == 'train_lora':
        from lora_trainer import build_training_args, latest_resume_state, update_training_state, VENV_LORA_PYTHON, SD_SCRIPTS_TRAIN_SCRIPT, SD_SCRIPTS_DIR
        extracted = directory/'training'
        if not extracted.exists():
            extracted.mkdir()
            dataset = extract_dataset(directory/'input.dataset',extracted)
        else:
            dataset = next(extracted.iterdir())
        run_dir = directory/'training-output'
        run_dir.mkdir(exist_ok=True)
        output_name=params.get('output_name','character')
        resume = latest_resume_state(run_dir,output_name)
        args = build_training_args(str(dataset),str(run_dir),output_name,
            str(APP_DIR/'models'/f"{params['base_checkpoint']}.safetensors"),
            epochs=params.get('epochs',10),network_dim=params.get('network_dim',32),network_alpha=params.get('network_alpha',16),
            learning_rate=params.get('learning_rate',.0001),batch_size=params.get('batch_size',1),max_resolution=params.get('max_resolution',512),
            resume_state=str(resume[1]) if resume else None,resumed_epochs=resume[0] if resume else 0,
            preserve_body_framing=params.get('preserve_body_framing', False))
        state = {}
        def line(raw):
            update_training_state(state,raw,resume[0] if resume else 0)
            safe = {k:v for k,v in state.items() if k in ('stage','epoch','total_epochs','step','total_steps','loss','seconds_per_step')}
            # sd-scripts' parser uses sec_per_step; publish the stable wire name.
            speed = state.get('sec_per_step')
            if isinstance(speed, (int, float)) and math.isfinite(speed) and speed > 0:
                safe['seconds_per_step'] = speed
            progress = min(.99,state.get('step',0)/max(state.get('total_steps',1),1))
            report(progress,'Training character LoRA',details=safe)
        code = run_process([str(VENV_LORA_PYTHON),str(SD_SCRIPTS_TRAIN_SCRIPT),*args],directory,stopped,line,cwd=SD_SCRIPTS_DIR)
        if stopped(): return None
        if code != 0: raise ValueError('Training failed; inspect the PC job log.')
        shutil.copyfile(run_dir/f'{output_name}.safetensors',directory/'lora.safetensors')
        return {'trigger_word':params['trigger_word'], **({'identity_model_id':params['identity_model_id']} if 'identity_model_id' in params else {})}
    from lora_generate import EVENT_PREFIX, STAGE_LOADING_CHECKPOINT
    subject = 'full-body images' if params.get('generation_mode') == 'full_body' else 'portraits'
    output = directory/'generated'
    output.mkdir(exist_ok=True)
    current = len(list(output.glob('*.png')))
    if current < params.get('num_images',4):
        # diffusers chooses the decoder from the filename. Keep the safetensors
        # extension even though the content-addressed upload has no extension.
        lora = directory/'uploaded.safetensors'
        if not lora.exists(): shutil.copyfile(directory/'input.lora',lora)
        payload = dict(params, base_checkpoint=str(APP_DIR/'models'/f"{params['base_checkpoint']}.safetensors"),
                       lora_path=str(lora),output_dir=str(output),num_images=params.get('num_images',4)-current,
                       file_prefix=f'image_{current}', angle_offset=current)
        if params.get('seed',-1) >= 0: payload['seed']=params['seed']+current
        if (directory/'input.reference').exists(): payload['reference_image']=str(directory/'input.reference')
        stage = None
        def line(raw):
            nonlocal stage
            if raw.startswith(EVENT_PREFIX):
                event=json.loads(raw[len(EVENT_PREFIX):])
                if event.get('event') == 'stage':
                    stage = event.get('stage')
                report(min(.99,len(list(output.glob('*.png')))/params.get('num_images',4)),f'Generating {subject}',
                       details={k:v for k,v in event.items() if k in ('stage','step','steps','index','total')})
        command = [str(APP_DIR/'venv_ai'/'Scripts'/'python.exe'), str(APP_DIR/'lora_generate.py')]
        code = run_process(command, directory, stopped, line, stdin=json.dumps(payload))
        if stopped(): return None
        if (stage == STAGE_LOADING_CHECKPOINT and
                (code & 0xffffffff) in CHECKPOINT_NATIVE_FAILURES):
            report(current / params.get('num_images', 4),
                   'Retrying generation with lower-memory checkpoint loading',
                   details={'stage': 'Retrying base checkpoint'})
            with tempfile.TemporaryDirectory(prefix='inference-base-', dir=directory) as temporary:
                recovery = dict(payload, safe_checkpoint_path=str(Path(temporary) / 'base.safetensors'))
                stage = STAGE_LOADING_CHECKPOINT
                code = run_process(command, directory, stopped, line, stdin=json.dumps(recovery))
            if stopped(): return None
        if code != 0:
            status = f'0x{code & 0xffffffff:08X}' if code < 0 or code > 255 else str(code)
            if stage == STAGE_LOADING_CHECKPOINT or (code & 0xffffffff) in CHECKPOINT_NATIVE_FAILURES:
                raise PortraitGenerationError(
                    f'The PC generation worker stopped while loading or running the model ({status}). '
                    'Check the PC job log and retry.')
            raise PortraitGenerationError(f'Could not generate {subject} (worker exit {status}). Check the PC job log.')
    pictures=sorted(output.glob('*.png'))
    if len(pictures) != params.get('num_images',4): raise ValueError(f'Some generated {subject} are missing.')
    with zipfile.ZipFile(directory/'portraits.zip','w',compression=zipfile.ZIP_STORED) as bundle:
        for path in pictures: bundle.write(path,path.name)
    return {'trigger_word':params['trigger_word'],'image_count':len(pictures), **({'identity_model_id':params['identity_model_id']} if 'identity_model_id' in params else {})}


def run_process(command,directory,stopped,on_line,stdin=None,cwd=APP_DIR):
    """Drain output while polling pause even during silent model loading; no orphan child."""
    import os
    env=dict(os.environ,PYTHONIOENCODING='utf-8',PYTHONUNBUFFERED='1',HF_HUB_OFFLINE='1',
             PYTHONFAULTHANDLER='1')
    process=subprocess.Popen(command,cwd=str(cwd),stdin=subprocess.PIPE if stdin is not None else subprocess.DEVNULL,
        stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,encoding='utf-8',errors='replace',bufsize=1,env=env,
        creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
    lines=queue.Queue()
    def read():
        try:
            with process.stdout as output:
                for raw in output:
                    lines.put(raw.rstrip())
        finally:
            lines.put(None)
    threading.Thread(target=read,daemon=True).start()
    try:
        with open(directory/'engine.log','a',encoding='utf-8') as log:
            if stdin is not None:
                process.stdin.write(stdin)
                process.stdin.close()
            while True:
                if stopped(): return -1
                try: raw=lines.get(timeout=.5)
                except queue.Empty: continue
                if raw is None: break
                log.write(raw+'\n');log.flush()
                try: on_line(raw)
                except (ValueError,KeyError,TypeError): pass  # display-only parsing
            code = process.wait()
            log.write(f'Worker exit: {code} (0x{code & 0xffffffff:08X})\n')
            return code
    finally:
        if process.poll() is None: process.kill()
        process.wait()
        if process.stdin is not None:
            process.stdin.close()
