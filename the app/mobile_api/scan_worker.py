"""Persistent, disposable inference process. Local JSON IPC; no executable serialization.

A native ONNX/CUDA access violation must not terminate the API, pairing, or device controls.
Pixels cross an anonymous pipe and are never written to a file by this worker.
"""
import base64
from contextlib import contextmanager
import gc
import json
import math
import os
from pathlib import Path
import queue
import subprocess
import sys
import tempfile
import threading
from dataclasses import asdict
from types import SimpleNamespace

import numpy as np

from analysis import FrameAnalysis
from . import APP_DIR
from .errors import ApiError

PREFIX = 'AG_SCAN_RESULT '
MAX_MESSAGE = 96 * 1024 * 1024


def encode_result(result):
    from .schemas import py
    payload = _encode_base(result)
    if getattr(result, 'osnet_v1', None) is not None:
        payload['osnet_v1'] = result.osnet_v1
    # Only present when requested, so an older parent process never sees an unknown key.
    if getattr(result, 'sensitive', None) is not None:
        payload['sensitive'] = py(result.sensitive)
    if getattr(result, 'body_embeddings', None) is not None:
        payload['body_embeddings'] = py(result.body_embeddings)
    if getattr(result, 'character_body_embeddings', None) is not None:
        payload['character_body_embeddings'] = py(result.character_body_embeddings)
    if getattr(result, 'face_embeddings_v2', None) is not None:
        payload['face_embeddings_v2'] = py(result.face_embeddings_v2)
    return payload


def _encode_base(result):
    from .schemas import py
    return py(dict(faces=[dict(bbox=f.bbox, kps=f.kps, det_score=f.det_score,
                               normed_embedding=f.normed_embedding) for f in result.faces],
        quality=result.quality, passes_gate=result.passes_gate,
        bodies=[dict(bbox=b.bbox, score=b.score, kpts=b.kpts, kpt_scores=b.kpt_scores,
                     **({'extent': b.extent} if getattr(b, 'extent', None) is not None else {})) for b in result.bodies],
        appearances=result.appearances, pairs=result.pairs, image_w=result.image_w,
        image_h=result.image_h, timings_ms=result.timings_ms,
        characters=[dict(bbox=c.bbox, score=c.score, descriptor=c.descriptor, model_id=c.model_id,
                         face_bbox=c.face_bbox, face_score=c.face_score, face_embedding=c.face_embedding,
                         body_bbox=c.body_bbox, body_score=c.body_score, body_kpts=c.body_kpts,
                         body_kpt_scores=c.body_kpt_scores, body_appearance=c.body_appearance,
                         body_outline=getattr(c, 'body_outline', None))
                    for c in result.characters],
        forced=list(getattr(result, 'forced', [])),
        face_outlines=[f.tolist() if isinstance(f, np.ndarray) else f for f in getattr(result, 'face_outlines', [])],
        body_outlines=[b.tolist() if isinstance(b, np.ndarray) else b for b in getattr(result, 'body_outlines', [])]))


def decode_result(value):
    for face in value['faces']:
        for key in ('bbox', 'kps', 'normed_embedding'):
            face[key] = np.asarray(face[key], dtype=np.float32)
    for body in value['bodies']:
        for key in ('bbox', 'kpts', 'kpt_scores'):
            if body[key] is not None: body[key] = np.asarray(body[key], dtype=np.float32)
    value['faces'] = [SimpleNamespace(**f) for f in value['faces']]
    value['bodies'] = [SimpleNamespace(**b) for b in value['bodies']]
    from character_detection import Character
    def optional(c, key):
        return None if c.get(key) is None else np.asarray(c[key], np.float32)
    value['characters'] = [Character(np.asarray(c['bbox'], np.float32), c['score'],
                                     np.asarray(c['descriptor'], np.float32), c['model_id'],
                                     face_bbox=optional(c, 'face_bbox'), face_score=c.get('face_score') or 0.0,
                                     face_embedding=optional(c, 'face_embedding'),
                                     body_bbox=optional(c, 'body_bbox'), body_score=c.get('body_score') or 0.0,
                                     body_kpts=optional(c, 'body_kpts'),
                                     body_kpt_scores=optional(c, 'body_kpt_scores'),
                                     body_appearance=optional(c, 'body_appearance'),
                                     body_outline=optional(c, 'body_outline'))
                           for c in value.get('characters', [])]
    if 'face_outlines' in value:
        value['face_outlines'] = [
            np.asarray(poly, dtype=np.float32) if poly is not None else None
            for poly in value['face_outlines']
        ]
    if 'body_outlines' in value:
        value['body_outlines'] = [
            np.asarray(poly, dtype=np.float32) if poly is not None else None
            for poly in value['body_outlines']
        ]
    if 'face_embeddings_v2' in value and value['face_embeddings_v2'] is not None:
        value['face_embeddings_v2'] = [
            np.asarray(vec, dtype=np.float32) if vec is not None else None
            for vec in value['face_embeddings_v2']
        ]
    return FrameAnalysis(**value)


@contextmanager
def _staged_pixels(img: np.ndarray):
    arr = np.ascontiguousarray(img, dtype=np.uint8)
    with tempfile.TemporaryDirectory(prefix="ag-scan-px-", ignore_cleanup_errors=True) as tmpdir:
        path = Path(tmpdir) / "pixels.bin"
        arr.tofile(path)
        yield str(path), list(arr.shape)


def _decode_request_image(request: dict) -> np.ndarray:
    shape = request['shape']
    if len(shape) != 3 or shape[2] != 3 or min(shape) < 1 or max(shape) > 4096:
        raise ValueError('Invalid image shape')
    if 'pixels_path' in request:
        p = Path(request['pixels_path'])
        if p.stat().st_size != math.prod(shape):
            raise ValueError('Invalid pixel buffer size')
        return np.fromfile(p, dtype=np.uint8).reshape(shape)
    return np.frombuffer(base64.b64decode(request['pixels'], validate=True), np.uint8).reshape(shape)


class ScanWorker:
    def __init__(self, log=print, *, command=None, timeout=180, idle_timeout_s: float = 60.0):
        self.log, self.timeout = log, timeout
        self.idle_timeout_s = float(idle_timeout_s)
        self.command = command or [sys.executable, '-u', '-X', 'faulthandler', '-m', 'mobile_api.scan_worker']
        self.process = None
        self._idle_timer = None
        self._lock = threading.RLock()

    def _cancel_idle_timer_locked(self):
        timer, self._idle_timer = self._idle_timer, None
        if timer is not None:
            timer.cancel()

    def _arm_idle_timer_locked(self):
        self._cancel_idle_timer_locked()
        if self.idle_timeout_s > 0 and self.loaded:
            timer = threading.Timer(self.idle_timeout_s, self.close)
            timer.daemon = True
            self._idle_timer = timer
            timer.start()

    @property
    def loaded(self):
        return self.process is not None and self.process.poll() is None

    def _start(self):
        if self.loaded: return
        self.close()
        responses = queue.Queue()
        process = subprocess.Popen(self.command, cwd=APP_DIR, stdin=subprocess.PIPE,
            stdout=subprocess.PIPE, stderr=None,
            env=dict(os.environ, PYTHONIOENCODING='utf-8', PYTHONFAULTHANDLER='1',
                     HF_HUB_OFFLINE='1', TRANSFORMERS_OFFLINE='1'),
            creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
        self.process, self.responses = process, responses
        from . import process_guard
        process_guard.attach_child(process)
        def read():
            try:
                while line := process.stdout.readline(MAX_MESSAGE + 1):
                    if len(line) > MAX_MESSAGE: break
                    text = line.decode('utf-8', errors='replace').rstrip()
                    if text.startswith(PREFIX): responses.put(text[len(PREFIX):])
                    elif text: self.log('[scan worker] '+text)
            finally:
                responses.put(None)
        threading.Thread(target=read, name='scan-worker-output', daemon=True).start()
        self.log(f'[scan worker] started pid={process.pid}')

    def analyze(self, img, options):
        with self._lock:
            self._cancel_idle_timer_locked()
            self._start()
            try:
                with _staged_pixels(img) as (pixels_path, shape):
                    message = json.dumps({'shape': shape,
                        'pixels_path': pixels_path,
                        'options': asdict(options)}, separators=(',', ':')).encode('utf-8') + b'\n'
                    self.process.stdin.write(message)
                    self.process.stdin.flush()
                    raw = self.responses.get(timeout=self.timeout)
                if raw is None:
                    self.process.wait(timeout=5)
                    raise RuntimeError(f'inference process exited with code {self.process.returncode} '
                                       f'(0x{self.process.returncode & 0xffffffff:08X})')
                response = json.loads(raw)
                if response.get('error'): raise RuntimeError(response['error'])
                return decode_result(response['result'])
            except (OSError, ValueError, RuntimeError, queue.Empty, subprocess.TimeoutExpired) as error:
                self.log(f'[scan worker] analysis failed: {error}')
                self.close()
                raise ApiError(503, 'engine_unavailable',
                    'The image analysis worker stopped. The server is online; retry this image.',
                    retryable=True, headers={'Retry-After': '2'}) from error
            finally:
                self._arm_idle_timer_locked()

    def pose_faces(self, img):
        """Return raw pose detections without the library scan's filtering."""
        with self._lock:
            self._cancel_idle_timer_locked()
            self._start()
            try:
                with _staged_pixels(img) as (pixels_path, shape):
                    message = json.dumps({'type': 'pose_faces', 'shape': shape,
                        'pixels_path': pixels_path},
                        separators=(',', ':')).encode('utf-8') + b'\n'
                    self.process.stdin.write(message)
                    self.process.stdin.flush()
                    raw = self.responses.get(timeout=self.timeout)
                if raw is None:
                    self.process.wait(timeout=5)
                    raise RuntimeError(f'pose worker exited with code {self.process.returncode} '
                                       f'(0x{self.process.returncode & 0xffffffff:08X})')
                response = json.loads(raw)
                if response.get('error'):
                    raise RuntimeError(response['error'])
                faces = []
                for face in response['faces']:
                    vector = face['normed_embedding']
                    vector = np.asarray(vector, dtype=np.float32) if vector is not None else None
                    faces.append(SimpleNamespace(
                        bbox=np.asarray(face['bbox'], dtype=np.float32),
                        kps=np.asarray(face['kps'], dtype=np.float32) if face['kps'] is not None else None,
                        normed_embedding=vector, embedding=vector,
                        det_score=face['det_score'], pose=face['pose'],
                    ))
                return faces
            except (OSError, ValueError, RuntimeError, queue.Empty, subprocess.TimeoutExpired) as error:
                self.log(f'[scan worker] pose measurement failed: {error}')
                self.close()
                raise ApiError(503, 'engine_unavailable', 'The pose measurement worker stopped. Retry the target.',
                               retryable=True) from error
            finally:
                self._arm_idle_timer_locked()

    def outlines(self, img, targets):
        with self._lock:
            self._cancel_idle_timer_locked()
            self._start()
            try:
                with _staged_pixels(img) as (pixels_path, shape):
                    message = json.dumps({'type': 'outlines',
                        'shape': shape,
                        'pixels_path': pixels_path,
                        'targets': targets}, separators=(',', ':')).encode('utf-8') + b'\n'
                    self.process.stdin.write(message)
                    self.process.stdin.flush()
                    raw = self.responses.get(timeout=self.timeout)
                if raw is None:
                    self.process.wait(timeout=5)
                    raise RuntimeError(f'inference process exited with code {self.process.returncode} '
                                       f'(0x{self.process.returncode & 0xffffffff:08X})')
                response = json.loads(raw)
                if response.get('error'): raise RuntimeError(response['error'])
                return response['outlines']
            except (OSError, ValueError, RuntimeError, queue.Empty, subprocess.TimeoutExpired) as error:
                self.log(f'[scan worker] outlines failed: {error}')
                self.close()
                raise ApiError(503, 'engine_unavailable',
                    'The image analysis worker stopped. The server is online; retry this image.',
                    retryable=True, headers={'Retry-After': '2'}) from error
            finally:
                self._arm_idle_timer_locked()

    def anime_face(self, img, roi=None, high_res=True):
        with self._lock:
            self._cancel_idle_timer_locked()
            self._start()
            try:
                with _staged_pixels(img) as (pixels_path, shape):
                    message = json.dumps({'type': 'anime_face',
                        'shape': shape,
                        'pixels_path': pixels_path,
                        'roi': roi, 'high_res': bool(high_res)}, separators=(',', ':')).encode('utf-8') + b'\n'
                    self.process.stdin.write(message)
                    self.process.stdin.flush()
                    raw = self.responses.get(timeout=self.timeout)
                if raw is None:
                    self.process.wait(timeout=5)
                    raise RuntimeError(f'inference process exited with code {self.process.returncode} '
                                       f'(0x{self.process.returncode & 0xffffffff:08X})')
                response = json.loads(raw)
                if response.get('error'): raise RuntimeError(response['error'])
                if response.get('api_error'):
                    error = response['api_error']
                    raise ApiError(error['status'], error['code'], error['message'],
                                   retryable=error.get('retryable', False))
                return response['detections']
            except (OSError, ValueError, RuntimeError, queue.Empty, subprocess.TimeoutExpired) as error:
                self.log(f'[scan worker] anime face failed: {error}')
                self.close()
                raise ApiError(503, 'engine_unavailable',
                    'The image analysis worker stopped. The server is online; retry this image.',
                    retryable=True, headers={'Retry-After': '2'}) from error
            finally:
                self._arm_idle_timer_locked()

    def sensitive(self, img, bodies, embeddings=False):
        """Roadmap section 8 backfill: regions for `bodies` (dicts: bbox xyxy px, kpts, kpt_scores)."""
        from .schemas import py
        with self._lock:
            self._cancel_idle_timer_locked()
            self._start()
            try:
                with _staged_pixels(img) as (pixels_path, shape):
                    message = json.dumps({'type': 'sensitive',
                        'shape': shape,
                        'pixels_path': pixels_path,
                        'bodies': py(bodies), 'embeddings': bool(embeddings)}, separators=(',', ':')).encode('utf-8') + b'\n'
                    self.process.stdin.write(message)
                    self.process.stdin.flush()
                    raw = self.responses.get(timeout=self.timeout)
                if raw is None:
                    self.process.wait(timeout=5)
                    raise RuntimeError(f'inference process exited with code {self.process.returncode} '
                                       f'(0x{self.process.returncode & 0xffffffff:08X})')
                response = json.loads(raw)
                if response.get('error'): raise RuntimeError(response['error'])
                return response['sensitive']
            except (OSError, ValueError, RuntimeError, queue.Empty, subprocess.TimeoutExpired) as error:
                self.log(f'[scan worker] sensitive failed: {error}')
                self.close()
                raise ApiError(503, 'engine_unavailable',
                    'The image analysis worker stopped. The server is online; retry this image.',
                    retryable=True, headers={'Retry-After': '2'}) from error
            finally:
                self._arm_idle_timer_locked()

    def face_embeddings_v2(self, crops):
        """Batched GlintR100 embeddings for (bgr_crop, optional_5x2_kps) items."""
        from .schemas import py
        with self._lock:
            self._cancel_idle_timer_locked()
            self._start()
            encoded_crops = []
            for img, kps in crops:
                if img is None:
                    encoded_crops.append(None)
                else:
                    encoded_crops.append({
                        'shape': list(img.shape),
                        'pixels': base64.b64encode(np.ascontiguousarray(img, dtype=np.uint8)).decode('ascii'),
                        'kps': py(kps) if kps is not None else None,
                    })
            message = json.dumps(
                {'type': 'face_embeddings_v2', 'crops': encoded_crops},
                separators=(',', ':'),
            ).encode('utf-8') + b'\n'
            try:
                self.process.stdin.write(message)
                self.process.stdin.flush()
                raw = self.responses.get(timeout=self.timeout)
                if raw is None:
                    self.process.wait(timeout=5)
                    raise RuntimeError(f'inference process exited with code {self.process.returncode} '
                                       f'(0x{self.process.returncode & 0xffffffff:08X})')
                response = json.loads(raw)
                if response.get('error'):
                    raise RuntimeError(response['error'])
                if response.get('api_error'):
                    error = response['api_error']
                    raise ApiError(error['status'], error['code'], error['message'],
                                   retryable=error.get('retryable', False))
                return [
                    np.asarray(v, dtype=np.float32) if v is not None else None
                    for v in response['embeddings']
                ]
            except (OSError, ValueError, RuntimeError, queue.Empty, subprocess.TimeoutExpired) as error:
                self.log(f'[scan worker] face_embeddings_v2 failed: {error}')
                self.close()
                raise ApiError(503, 'engine_unavailable',
                    'The image analysis worker stopped. The server is online; retry this image.',
                    retryable=True, headers={'Retry-After': '2'}) from error
            finally:
                self._arm_idle_timer_locked()

    def close(self):
        with self._lock:
            self._cancel_idle_timer_locked()
            process, self.process = self.process, None
            if process is None: return
            if process.stdin:
                try: process.stdin.close()
                except OSError: pass
            try: process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=5)
            if process.stdout: process.stdout.close()


def main():
    import faulthandler
    import traceback
    faulthandler.enable(all_threads=True)
    # Third party model loaders print diagnostics; keep the protocol separate.
    output = sys.stdout
    sys.stdout = sys.stderr
    from analysis import AnalyzeOptions, det_sizes, detect_faces
    from .engines import InsightEngines, load_face_analyzer
    from .schemas import py
    engines = InsightEngines(isolate_scans=False)
    pose_analyzer = None
    processed = 0
    for line in sys.stdin.buffer:
        request = None
        image = None
        response = None
        try:
            try:
                if len(line) > MAX_MESSAGE: raise ValueError('Image IPC message is too large')
                request = json.loads(line)
                if request.get('type') == 'face_embeddings_v2':
                    crops = []
                    for item in request.get('crops', []):
                        if item is None:
                            crops.append((None, None))
                            continue
                        c_shape = item['shape']
                        if len(c_shape) != 3 or c_shape[2] != 3 or min(c_shape) < 1 or max(c_shape) > 4096:
                            raise ValueError('Invalid crop image shape')
                        c_img = np.frombuffer(base64.b64decode(item['pixels'], validate=True), np.uint8).reshape(c_shape)
                        c_kps = np.asarray(item['kps'], dtype=np.float32) if item.get('kps') is not None else None
                        crops.append((c_img, c_kps))
                    try:
                        vectors = engines.compute_face_embeddings_v2(crops)
                    except FileNotFoundError as exc:
                        raise ApiError(409, 'model_missing', str(exc)) from exc
                    response = {'embeddings': py(vectors)}
                else:
                    image = _decode_request_image(request)
                    if request.get('type') == 'outlines':
                        outlines = engines.compute_outlines(image, request.get('targets', []))
                        response = {'outlines': outlines}
                    elif request.get('type') == 'anime_face':
                        response = {'detections': engines.targeted_analyze(
                            image, 'anime_face', request.get('roi'), high_res=bool(request.get('high_res', True)))}
                    elif request.get('type') == 'pose_faces':
                        if pose_analyzer is None:
                            pose_analyzer = load_face_analyzer()
                        sizes = list(dict.fromkeys([*det_sizes(image), (1280, 1280)]))
                        faces = detect_faces(pose_analyzer, image, sizes=sizes)
                        response = {'faces': py([
                            dict(bbox=f.bbox, kps=f.kps, normed_embedding=f.normed_embedding,
                                 det_score=f.det_score, pose=getattr(f, 'pose', None))
                            for f in faces
                        ])}
                    elif request.get('type') == 'sensitive':
                        bodies = [{'bbox': b['bbox'], 'kpts': b.get('kpts'), 'kpt_scores': b.get('kpt_scores')}
                                  for b in request.get('bodies', [])]
                        response = {'sensitive': engines.compute_sensitive(image, bodies, bool(request.get('embeddings')))}
                    else:
                        result = engines.analyze(image, AnalyzeOptions(**request['options']))
                        response = {'result': encode_result(result)}
            except ApiError as error:
                if (request or {}).get('type') in ('anime_face', 'face_embeddings_v2'):
                    response = {'api_error': dict(status=error.status, code=error.code,
                                                  message=error.message, retryable=error.retryable)}
                else:
                    response = {'error': str(error)}
            except Exception as error:
                traceback.print_exc()
                response = {'error': str(error)}
            output.write(PREFIX + json.dumps(response, separators=(',', ':')) + '\n')
            output.flush()
        finally:
            image = None
            request = None
            response = None
            processed += 1
            if processed % 250 == 0:
                gc.collect()
    engines.unload()


if __name__ == '__main__': main()
