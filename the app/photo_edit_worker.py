"""Offline inference worker for masked photo edits. No file outputs."""
import base64
import io
import json
import os
import re
import sys

GARMENT_TRANSLATIONS = {
    'مايوه': 'swimwear', 'مايوهات': 'swimwear',
    # Clothing / garments
    'بدله': 'formal business suit', 'طقم': 'outfit suit',
    'بليزر': 'blazer jacket', 'توكسيدو': 'tuxedo suit', 'فيست': 'vest', 'صديري': 'waistcoat vest',
    'فستان': 'elegant dress', 'فساتين': 'dresses', 'دريس': 'dress',
    'جيبه': 'skirt', 'تنوره': 'skirt', 'بلوزه': 'blouse',
    'قميص': 'shirt', 'قمصان': 'shirts',
    'تيشيرت': 't-shirt', 'تيشرت': 't-shirt', 'تشرت': 't-shirt', 'بولو': 'polo shirt',
    'بنطلون': 'trousers pants', 'بنطال': 'trousers pants', 'بناطيل': 'trousers',
    'جينز': 'denim jeans', 'شورت': 'shorts',
    'جاكيت': 'jacket', 'جاكت': 'jacket', 'معطف': 'coat', 'بالطو': 'overcoat',
    'بلوفر': 'sweater pullover', 'سويتر': 'sweater',
    'سويت شيرت': 'hoodie sweatshirt', 'سويتشرت': 'hoodie sweatshirt', 'هودي': 'hoodie',
    'عبايه': 'abaya', 'عباءه': 'abaya', 'حجاب': 'hijab scarf', 'طرحه': 'scarf',
    'كاب': 'baseball cap', 'طاقيه': 'hat', 'قبعه': 'hat', 'برنيطه': 'fedora hat',
    'حذاء': 'shoes', 'احذيه': 'shoes', 'كوتشي': 'sneakers', 'جزمه': 'boots', 'صندل': 'sandals',
    'ساعه': 'luxury wristwatch',
    'نظاره': 'glasses', 'نضاره': 'sunglasses', 'نظارات': 'glasses', 'نضارات': 'sunglasses',
    'شنطه': 'leather handbag', 'حقيبه': 'handbag',
    'كرفته': 'necktie', 'كرافته': 'necktie', 'ربطه عنق': 'necktie', 'بيبيون': 'bowtie',
    'حزام': 'leather belt', 'سلسله': 'necklace', 'عقد': 'necklace', 'خاتم': 'ring', 'اسوره': 'bracelet',
}

ARABIC_EN_MAP = {
    **GARMENT_TRANSLATIONS,
    'سباحه': 'swimming', 'البحر': 'the sea', 'بحر': 'sea', 'الشاطئ': 'the beach', 'شاطئ': 'beach',
    'بدون': 'without', 'منغير': 'without', 'صدر': 'chest', 'بطن': 'abdomen',
    'ذراع': 'arm', 'ذراعين': 'arms', 'ساق': 'leg', 'ساقين': 'legs', 'جسم': 'body',
    'بشره': 'skin', 'مكشوف': 'bare', 'عاري': 'bare', 'شيل': 'remove', 'اشيل': 'remove',
    'صدري': 'chest', 'سدري': 'chest', 'باين': 'visible', 'يبقي': 'is',
    'طويل': 'long', 'قصير': 'short', 'واسعه': 'loose', 'طويله': 'long',
    'قصيره': 'short', 'للركبه': 'knee-length', 'كت': 'sleeveless',
    # Colors
    'احمر': 'red', 'حمراء': 'red', 'نبيتي': 'burgundy maroon',
    'ازرق': 'blue', 'زرقاء': 'blue',
    'كحلي': 'navy blue', 'سماوي': 'sky blue',
    'اسود': 'black', 'سوداء': 'black',
    'ابيض': 'white', 'بيضاء': 'white',
    'اخضر': 'green', 'خضراء': 'green', 'زيتي': 'olive green',
    'اصفر': 'yellow', 'صفراء': 'yellow',
    'رمادي': 'grey', 'رصاصي': 'charcoal grey',
    'بني': 'brown', 'بيج': 'beige', 'بيتش': 'peach',
    'وردي': 'pink', 'بمبي': 'pink', 'روز': 'rose pink',
    'بنفسجي': 'purple', 'موف': 'violet purple',
    'ذهبي': 'golden', 'فضي': 'silver', 'برونزي': 'bronze',
    # Materials
    'جلد': 'leather', 'حرير': 'silk', 'صوف': 'wool', 'قطن': 'cotton',
    'كتان': 'linen', 'مخمل': 'velvet', 'شيفون': 'chiffon', 'ستان': 'satin',
    'ساتان': 'satin', 'دانتيل': 'lace',
    # Styles
    'سواريه': 'evening party', 'كلاسيك': 'formal classic', 'فورمال': 'formal',
    'كاجوال': 'casual', 'انيق': 'elegant', 'شيك': 'stylish chic',
    'فخم': 'luxurious', 'ضيق': 'slim fit', 'واسع': 'oversized relaxed fit',
    'كاروهات': 'plaid checkered', 'مقلم': 'striped', 'ساده': 'solid plain',
    'صيفي': 'summer', 'شتوي': 'winter', 'رياضي': 'sportswear athletic',
}


def normalize_arabic(text: str) -> str:
    text = re.sub(r'[\u064b-\u0652\u0670\u0640]', '', text)
    text = text.replace('أ', 'ا').replace('إ', 'ا').replace('آ', 'ا')
    text = text.replace('ة', 'ه').replace('ى', 'ي')
    return text


def replacement_parts(text: str):
    """Separate an explicitly named source from the desired appearance."""
    patterns = (
        r'^(?:replace|change|turn|convert|swap|make)\s+(.+?)\s+(?:with|into|to|for)\s+(.+)$',
        r'^(.+?)\s+(?:عشان\s+)?(?:اخليه|اخليها|وخليه|وخليها)\s+(.+)$',
        r'^(?:شيل|اشيل|ازيل|احذف)\s+(.+?)\s+و(?:خلي\s+)?(.+?\s+(?:يبقي\s+)?(?:باين|مكشوف))$',
    )
    normalized = re.sub(r'^(?:انا\s+)?(?:عايز|عاوزه|عايزه)\s+', '', normalize_arabic(text).strip())
    for pattern in patterns:
        match = re.fullmatch(pattern, normalized, flags=re.I)
        if match:
            return match[1], match[2]
    # Egyptian Arabic often attaches the preposition directly to the target.
    change = re.match(r'^(?:ا?(?:بدل|حول|غير|خلي)|استبدل)\s+', normalized)
    if change:
        words = normalized[change.end():].split()
        for i, word in enumerate(words[1:-1], 1):
            if word in ('الي', 'ل', 'ب', 'يبقي', 'تبقي'):
                return ' '.join(words[:i]), ' '.join(words[i+1:])
        for i, word in enumerate(words[1:], 1):
            if word[:1] in ('ل', 'ب') and word[1:].removeprefix('ال') in GARMENT_TRANSLATIONS:
                return ' '.join(words[:i]), ' '.join([word[1:], *words[i+1:]])
        # A direct transformation e.g. "خلي البنطلون شورت" has no preposition.
        if len(words) >= 2 and all(w.removeprefix('ال') in GARMENT_TRANSLATIONS for w in words[:2]):
            return words[0], ' '.join(words[1:])
    return None, text


def translate_instruction(text: str) -> str:
    _, text = replacement_parts(text)
    words = re.sub(r'\bمن\s+غير\b', 'منغير', text).split()
    translated = []
    has_arabic = False
    for word in words:
        clean = word.strip('.,!?-،؛:"\'')
        norm = normalize_arabic(clean.lower())
        if norm in ARABIC_EN_MAP:
            translated.append(ARABIC_EN_MAP[norm])
            has_arabic = True
        elif norm.startswith('ال') and len(norm) > 3 and norm[2:] in ARABIC_EN_MAP:
            translated.append(ARABIC_EN_MAP[norm[2:]])
            has_arabic = True
        elif norm.startswith('و') and norm[1:].removeprefix('ال') in ARABIC_EN_MAP:
            translated.append('and ' + ARABIC_EN_MAP[norm[1:].removeprefix('ال')])
            has_arabic = True
        elif any('\u0600' <= c <= '\u06ff' for c in word):
            has_arabic = True
            translated.append(word)
        else:
            translated.append(word)
    if has_arabic and translated:
        return ' '.join(translated)
    return text


def _load_lama_model(removal_model_path, device):
    import hashlib
    import torch
    from download_photo_edit_removal import SHA256

    with removal_model_path.open('rb') as source:
        digest = hashlib.sha256(source.read()).hexdigest()
    if digest != SHA256:
        raise ValueError('Object-removal model checksum mismatch')
    return torch.jit.load(str(removal_model_path), map_location=device).eval()


def _run_lama_single(model, rgb_np, mask_np, device, dilation_radius):
    import cv2
    import numpy as np
    import torch

    h, w = rgb_np.shape[:2]
    r = max(0, int(dilation_radius))
    if min(h, w) < 64:
        r = min(r, max(1, min(h, w) // 16))
    if r > 0:
        k_sz = 2 * r + 1
        kernel = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (k_sz, k_sz))
        dilated = cv2.dilate(mask_np, kernel, iterations=1)
    else:
        dilated = mask_np

    pad_h = (8 - h % 8) % 8
    pad_w = (8 - w % 8) % 8
    if pad_h or pad_w:
        rgb_pad = cv2.copyMakeBorder(rgb_np, 0, pad_h, 0, pad_w, cv2.BORDER_REFLECT_101)
        mask_pad = cv2.copyMakeBorder(dilated, 0, pad_h, 0, pad_w, cv2.BORDER_CONSTANT, value=0)
    else:
        rgb_pad = rgb_np
        mask_pad = dilated

    pixels = torch.from_numpy(np.ascontiguousarray(rgb_pad.transpose(2, 0, 1))).float().div(255.0).unsqueeze(0).to(device)
    selected = torch.from_numpy((mask_pad >= 128).astype(np.float32)).unsqueeze(0).unsqueeze(0).to(device)
    with torch.inference_mode():
        out = model(pixels, selected)[0, :, :h, :w].permute(1, 2, 0).float().cpu().numpy()
    return np.clip(np.rint(out * 255.0), 0, 255).astype(np.uint8)


def _lama_tile_starts(length, tile_size, overlap):
    if length <= tile_size:
        return [0]
    stride = max(1, tile_size - overlap)
    starts = list(range(0, length - tile_size, stride))
    starts.append(length - tile_size)
    return sorted(set(starts))


def _lama_tile_weight(th, tw, x0, y0, w, h, overlap):
    import numpy as np

    wy = np.ones((th,), dtype=np.float32)
    wx = np.ones((tw,), dtype=np.float32)
    if y0 > 0:
        r = min(overlap, th)
        wy[:r] = np.minimum(wy[:r], np.linspace(0.0, 1.0, r, dtype=np.float32))
    if y0 + th < h:
        r = min(overlap, th)
        wy[-r:] = np.minimum(wy[-r:], np.linspace(1.0, 0.0, r, dtype=np.float32))
    if x0 > 0:
        r = min(overlap, tw)
        wx[:r] = np.minimum(wx[:r], np.linspace(0.0, 1.0, r, dtype=np.float32))
    if x0 + tw < w:
        r = min(overlap, tw)
        wx[-r:] = np.minimum(wx[-r:], np.linspace(1.0, 0.0, r, dtype=np.float32))
    return (wy[:, None] * wx[None, :])[..., None]


def _run_lama_tiled(model, rgb_np, mask_np, device, dilation_radius, tile_size=768, overlap=192):
    import numpy as np

    h, w = rgb_np.shape[:2]
    if max(h, w) <= 1024:
        return _run_lama_single(model, rgb_np, mask_np, device, dilation_radius)

    tw_max = min(tile_size, w)
    th_max = min(tile_size, h)
    ov = max(16, min(overlap, tw_max // 2, th_max // 2))
    xs = _lama_tile_starts(w, tw_max, ov)
    ys = _lama_tile_starts(h, th_max, ov)

    acc = np.zeros((h, w, 3), dtype=np.float32)
    weight_acc = np.zeros((h, w, 1), dtype=np.float32)
    for y0 in ys:
        th = min(th_max, h - y0)
        for x0 in xs:
            tw = min(tw_max, w - x0)
            tile_rgb = rgb_np[y0 : y0 + th, x0 : x0 + tw]
            tile_mask = mask_np[y0 : y0 + th, x0 : x0 + tw]
            if not (tile_mask >= 128).any():
                pred = tile_rgb.astype(np.float32)
            else:
                pred = _run_lama_single(model, tile_rgb, tile_mask, device, dilation_radius).astype(np.float32)
            w_map = _lama_tile_weight(th, tw, x0, y0, w, h, ov)
            acc[y0 : y0 + th, x0 : x0 + tw] += pred * w_map
            weight_acc[y0 : y0 + th, x0 : x0 + tw] += w_map

    merged = acc / np.maximum(weight_acc, 1e-6)
    return np.clip(np.rint(merged), 0, 255).astype(np.uint8)


def main():
    os.environ['HF_HUB_OFFLINE'] = '1'
    os.environ['TRANSFORMERS_OFFLINE'] = '1'
    os.environ['TOKENIZERS_PARALLELISM'] = 'false'

    from PIL import Image
    import torch
    import cv2
    from diffusers import StableDiffusionInpaintPipeline, DPMSolverMultistepScheduler
    import numpy as np
    from photo_edit import (
        APP, BASE_MODEL, CYBER_MODEL, SDXL_MODEL, REMOVAL_MODEL, PREFIX,
        WORK_SIZE, WORK_SIZE_SDXL, MODEL_SDXL, MODEL_CYBER_REALISTIC, MODEL_REALISTIC_VISION,
        validate_options, png64
    )

    raw = sys.stdin.buffer.read(32*1024*1024+1)
    if len(raw) > 32*1024*1024:
        raise ValueError('The edit request is too large')
    request = json.loads(raw)
    if request.get('task') == 'parse_clothes':
        from mobile_api.model_readiness import clothing_parser_path
        from transformers import AutoModelForSemanticSegmentation, SegformerImageProcessor
        from undress_engine import parse_clothes

        local = clothing_parser_path(APP)
        if local is None:
            raise ValueError('The local clothing parser is missing')
        torch.set_num_threads(min(4, os.cpu_count() or 1))
        processor = SegformerImageProcessor.from_pretrained(str(local), local_files_only=True)
        parser = AutoModelForSemanticSegmentation.from_pretrained(str(local), local_files_only=True).eval()
        with Image.open(io.BytesIO(base64.b64decode(request['image'], validate=True))) as image:
            labels = parse_clothes(image.convert('RGB'), processor, parser)
        print(PREFIX + json.dumps(dict(safe=True, image=png64(labels))), flush=True)
        return

    if request.get('task') == 'upscale':
        from photo_edit_upscale import upscale_image

        if 'input_path' in request:
            with Image.open(request['input_path']) as opened:
                rgb_in = np.asarray(opened.convert('RGB')).copy()
        else:
            with Image.open(io.BytesIO(base64.b64decode(request['image'], validate=True))) as opened:
                rgb_in = np.asarray(opened.convert('RGB')).copy()
        upscaled = upscale_image(
            rgb_in,
            scale=int(request.get('upscale_factor', 2)),
            preset=str(request.get('upscale_preset', 'photo')),
            face_enhance=str(request.get('face_enhance', 'natural')),
            app_dir=APP,
        )
        if 'output_path' in request:
            Image.fromarray(upscaled).save(request['output_path'], format='PNG')
            print(PREFIX + json.dumps(dict(safe=True, saved=True, width=int(upscaled.shape[1]), height=int(upscaled.shape[0]))), flush=True)
        else:
            print(PREFIX + json.dumps(dict(safe=True, image=png64(upscaled))), flush=True)
        return

    device = 'cuda' if torch.cuda.is_available() else 'cpu'
    dtype = torch.float16 if device == 'cuda' else torch.float32

    if request.get('task') == 'lama_hd':
        with Image.open(io.BytesIO(base64.b64decode(request['image'], validate=True))) as img_open:
            orig_rgb = np.asarray(img_open.convert('RGB')).copy()
        with Image.open(io.BytesIO(base64.b64decode(request['mask'], validate=True))) as mask_open:
            mask_np = np.asarray(mask_open.convert('L')).copy()
        if orig_rgb.shape[:2] != mask_np.shape[:2]:
            raise ValueError('Mismatched image and mask dimensions')
        op = request.get('operation', 'remove')
        dilation_radius = 3 if op == 'watermark' else 7
        model = _load_lama_model(REMOVAL_MODEL, device)
        result_rgb = _run_lama_tiled(model, orig_rgb, mask_np, device, dilation_radius)
        print(PREFIX + json.dumps(dict(safe=True, image=png64(result_rgb))), flush=True)
        return

    option_keys = (
        'operation', 'instruction', 'steps', 'seed', 'strength', 'model',
        'remove_quality', 'upscale_factor', 'upscale_preset', 'face_enhance',
    )
    options = validate_options({k: request[k] for k in option_keys if k in request})
    model_choice = options.get('model', MODEL_REALISTIC_VISION)
    work_size = int(request.get('work_size', WORK_SIZE_SDXL if model_choice == MODEL_SDXL else WORK_SIZE))

    def image(key, mode):
        opened = Image.open(io.BytesIO(base64.b64decode(request[key],validate=True)))
        if opened.size != (work_size, work_size):
            raise ValueError(f'Unsupported edit dimensions: {opened.size} != {(work_size, work_size)}')
        return opened.convert(mode)
    original,mask = image('image','RGB'),image('mask','L')

    sdxl_available = (SDXL_MODEL / 'model_index.json').is_file()
    use_pro_sdxl_remove = (
        options['operation'] == 'remove'
        and options.get('remove_quality', 'clean') == 'pro'
        and sdxl_available
    )

    if options['operation'] in ('remove', 'watermark') and not use_pro_sdxl_remove:
        # Big-LaMa deep inpainting with tight boundary dilation eliminates ghosting/halos
        dilation_radius = 3 if options['operation'] == 'watermark' else 7
        model = _load_lama_model(REMOVAL_MODEL, device)
        result_rgb = _run_lama_tiled(
            model,
            np.asarray(original).copy(),
            np.asarray(mask).copy(),
            device,
            dilation_radius,
        )
        print(PREFIX + json.dumps(dict(safe=True, image=png64(result_rgb))), flush=True)
        return

    if use_pro_sdxl_remove:
        from diffusers import StableDiffusionXLInpaintPipeline
        pipe = StableDiffusionXLInpaintPipeline.from_pretrained(
            str(SDXL_MODEL),
            variant='fp16',
            local_files_only=True,
            torch_dtype=dtype,
            use_safetensors=True,
        )
        try:
            pipe.scheduler = DPMSolverMultistepScheduler.from_config(
                pipe.scheduler.config,
                use_karras_sigmas=True,
                algorithm_type="sde-dpmsolver++",
            )
        except Exception:
            pipe.scheduler = DPMSolverMultistepScheduler.from_config(pipe.scheduler.config)
        if hasattr(pipe, 'enable_attention_slicing'):
            pipe.enable_attention_slicing()
        if hasattr(pipe, 'enable_vae_slicing'):
            pipe.enable_vae_slicing()
        if hasattr(pipe, 'enable_vae_tiling'):
            pipe.enable_vae_tiling()
        if device == 'cuda' and hasattr(pipe, 'enable_model_cpu_offload'):
            pipe.enable_model_cpu_offload()
            gen_device = 'cpu'
        else:
            pipe.to(device)
            gen_device = device
        pipe.set_progress_bar_config(disable=True)
        prompt = (
            "clean empty natural background, seamless continuation of surrounding scenery, "
            "matching lighting, texture and depth of field, photorealistic"
        )
        negative = (
            "person, human, face, body, silhouette, shadow of person, limbs, "
            "text, watermark, artifacts, blurry, distorted"
        )
        generated = pipe(
            prompt=prompt,
            negative_prompt=negative,
            image=original,
            mask_image=mask,
            height=work_size,
            width=work_size,
            strength=0.95,
            num_inference_steps=options['steps'],
            guidance_scale=7.5,
            generator=torch.Generator(device=gen_device).manual_seed(options['seed']),
        )
        print(PREFIX + json.dumps(dict(safe=True, image=png64(np.asarray(generated.images[0].convert('RGB'))))), flush=True)
        return

    references = request.get('references', [])
    if references:
        from mobile_api.reference_reface import load_reference_inpaint_pipeline

        pipe = load_reference_inpaint_pipeline(.65)
    elif model_choice == MODEL_SDXL:
        from diffusers import StableDiffusionXLInpaintPipeline
        pipe = StableDiffusionXLInpaintPipeline.from_pretrained(
            str(SDXL_MODEL),
            variant='fp16',
            local_files_only=True,
            torch_dtype=dtype,
            use_safetensors=True,
        )
    elif model_choice == MODEL_CYBER_REALISTIC:
        pipe = StableDiffusionInpaintPipeline.from_single_file(
            str(CYBER_MODEL),
            local_files_only=True,
            torch_dtype=dtype,
            safety_checker=None,
        )
    else:
        pipe = StableDiffusionInpaintPipeline.from_pretrained(
            str(BASE_MODEL),
            local_files_only=True,
            use_safetensors=True,
            torch_dtype=dtype,
            safety_checker=None,
            requires_safety_checker=False,
        )

    try:
        pipe.scheduler = DPMSolverMultistepScheduler.from_config(
            pipe.scheduler.config,
            use_karras_sigmas=True,
            algorithm_type="sde-dpmsolver++",
        )
    except Exception:
        try:
            pipe.scheduler = DPMSolverMultistepScheduler.from_config(pipe.scheduler.config, use_karras_sigmas=True)
        except Exception:
            pipe.scheduler = DPMSolverMultistepScheduler.from_config(pipe.scheduler.config)

    if not references:
        if hasattr(pipe, 'enable_attention_slicing'):
            pipe.enable_attention_slicing()
        if hasattr(pipe, 'enable_vae_slicing'):
            pipe.enable_vae_slicing()
        pipe.to(device)
    pipe.set_progress_bar_config(disable=True)

    translated_instruction = translate_instruction(options['instruction'])
    prompt = (
        f"{translated_instruction}, photorealistic, natural texture and proportions, "
        "matching the perspective and lighting of the surrounding photo"
    )
    if request.get('preserve_body_shape'):
        prompt += ', original build and pose of the person, ordinary unretouched skin texture'
    # Ensure prompt stays within CLIP token limit (77 tokens) without failing the job
    tokenizer = getattr(pipe, 'tokenizer', None)
    if tokenizer is not None and hasattr(tokenizer, 'model_max_length'):
        if len(tokenizer(prompt, truncation=False).input_ids) > tokenizer.model_max_length:
            input_ids = tokenizer(
                prompt,
                truncation=True,
                max_length=tokenizer.model_max_length - 2,
            ).input_ids
            prompt = tokenizer.decode(input_ids, skip_special_tokens=True)

    negative = (
        "(deformed, distorted, disfigured:1.35), (bad anatomy, wrong anatomy:1.2), "
        "extra limb, missing limb, floating limbs, (mutated hands and fingers:1.4), "
        "disconnected limbs, mutation, mutated, ugly, blurry, amputation, "
        "unnatural body proportions, warped fabric, disproportional body, bloated, "
        "artifacts, lowres, low quality, duplicate, text, watermark"
    )
    if request.get('preserve_body_shape'):
        negative += ', exaggerated muscle definition, sculpted abs, fitness model, plastic skin, leftover cuffs, stray garment logos'

    strength = float(options.get('strength', 0.85))
    strength = max(0.2, min(1.0, strength))

    guidance = {}
    if references:
        images = []
        for encoded in references:
            with Image.open(io.BytesIO(base64.b64decode(encoded, validate=True))) as reference:
                images.append(reference.convert('RGB'))
        # One adapter with several images, rather than one adapter per reference.
        guidance['ip_adapter_image'] = [images]
    generated = pipe(prompt=prompt, negative_prompt=negative, image=original, mask_image=mask,
                     height=work_size, width=work_size, strength=strength,
                     num_inference_steps=options['steps'], guidance_scale=7.5,
                     generator=torch.Generator(device='cpu' if references else device).manual_seed(options['seed']),
                     **guidance)

    print(PREFIX+json.dumps(dict(safe=True,image=png64(np.asarray(generated.images[0].convert('RGB'))))),flush=True)


if __name__ == '__main__':
    main()
