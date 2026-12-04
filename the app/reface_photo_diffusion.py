"""Photo Reface 2.0 orchestrator: Face-Only LoRA Diffusion Inpainting (main venv).

Runs face detection, generous-context crop preparation, jawline-inclusive BiSeNet
+ XSeg occluder masking, optional fast hybrid-swap initialization, isolated
`venv_ai` diffusion worker execution, and bit-identical paste-back compositing.
Never imports PyTorch in the API process.
"""

import base64
import gc
import json
import os
import subprocess
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor, TimeoutError
from pathlib import Path
from typing import Callable, Dict, Optional, Sequence, Tuple

import cv2
import numpy as np

APP_DIR = Path(__file__).resolve().parent
V6_MODEL_REL = Path("models/undress/andregn--Realistic_Vision_V6.0-inpainting")
V5_MODEL_REL = Path("models/undress/Uminosachi--realisticVisionV51_v51VAE-inpainting")
VENV_AI_REL = Path("venv_ai/Scripts/python.exe")
WORKER_SCRIPT = APP_DIR / "reface_photo_worker.py"

WORK_SIZE = 768
DEFAULT_STRENGTH = 0.62
DEFAULT_STEPS = 28
DEFAULT_LORA_SCALE = 0.85
DEFAULT_GUIDANCE = 5.5
DEFAULT_MASK_EXPAND = 0.22
DEFAULT_CONTEXT_SCALE = 2.4
INIT_MODES = ("target", "hybrid_swap")
PREFIX = "@@reface_photo_lora "

DEFAULT_PROMPT_TEMPLATE = (
    "raw candid photograph of {trigger} person, natural lighting matching the scene, "
    "realistic skin pores and micro-texture, natural eyes and expression, sharp DSLR focus, 35mm photography"
)
DEFAULT_NEGATIVE_PROMPT = (
    "plastic skin, airbrushed, CGI, 3d render, wax figure, doll, over-smoothed, "
    "deformed, asymmetric eyes, blurry, cartoon, anime, painting, watermark"
)


def _is_inpaint_model_complete(model_dir: Path) -> bool:
    required = (
        model_dir / "model_index.json",
        model_dir / "unet" / "diffusion_pytorch_model.safetensors",
        model_dir / "vae" / "diffusion_pytorch_model.safetensors",
        model_dir / "text_encoder" / "model.safetensors",
    )
    return all(p.is_file() and p.stat().st_size > 0 for p in required)


def photo_lora_inpaint_model(app_dir: Path = APP_DIR) -> Optional[Path]:
    """Resolve local Realistic_Vision_V6.0-inpainting first, falling back to V5.1-inpainting."""
    root = Path(app_dir)
    for rel in (V6_MODEL_REL, V5_MODEL_REL):
        candidate = root / rel
        if _is_inpaint_model_complete(candidate):
            return candidate
    return None


def ready(app_dir: Path = APP_DIR) -> bool:
    """Return True iff venv_ai Python, a local inpaint model, and buffalo_l exist on disk."""
    root = Path(app_dir)
    if not (root / VENV_AI_REL).is_file():
        return False
    if photo_lora_inpaint_model(root) is None:
        return False
    face_dir = Path.home() / ".insightface" / "models" / "buffalo_l"
    return all((face_dir / name).is_file() for name in ("det_10g.onnx", "w600k_r50.onnx"))


def prepare_face_inpaint_crop(
    image_bgr: np.ndarray,
    face_bbox: Sequence[float],
    work_size: int = WORK_SIZE,
    context_scale: float = DEFAULT_CONTEXT_SCALE,
) -> Tuple[np.ndarray, Tuple[int, int, int, int], Tuple[int, int, int, int]]:
    """Compute a generous-context square crop centered on `face_bbox`, padded only if needed.

    Returns `(crop_work_bgr, crop_rect_xyxy, pad_ltrb)` where `pad_ltrb` is the
    border padding in pre-resize crop pixels so `composite_inpaint_result` can
    unpad and restore exact aspect ratio without pixel shift.
    """
    if image_bgr is None or image_bgr.size == 0:
        raise ValueError("Input image is empty.")
    h, w = image_bgr.shape[:2]
    x1, y1, x2, y2 = [float(v) for v in face_bbox[:4]]
    bw, bh = max(1.0, x2 - x1), max(1.0, y2 - y1)
    cx, cy = (x1 + x2) * 0.5, (y1 + y2) * 0.5
    target_side = max(256, int(round(max(bw, bh) * float(context_scale))))

    ix0 = int(round(cx - target_side * 0.5))
    iy0 = int(round(cy - target_side * 0.5))
    ix1 = ix0 + target_side
    iy1 = iy0 + target_side

    rx0, ry0 = max(0, ix0), max(0, iy0)
    rx1, ry1 = min(w, ix1), min(h, iy1)
    if rx1 <= rx0 or ry1 <= ry0:
        # Degenerate out-of-bounds bbox: clamp to image center.
        rx0, ry0, rx1, ry1 = 0, 0, w, h
        pl = max(0, (target_side - w) // 2)
        pt = max(0, (target_side - h) // 2)
        pr = max(0, target_side - w - pl)
        pb = max(0, target_side - h - pt)
    else:
        pl, pt = rx0 - ix0, ry0 - iy0
        pr, pb = ix1 - rx1, iy1 - ry1

    patch = image_bgr[ry0:ry1, rx0:rx1]
    if pl > 0 or pt > 0 or pr > 0 or pb > 0:
        patch = cv2.copyMakeBorder(patch, pt, pb, pl, pr, cv2.BORDER_REPLICATE)

    interp = cv2.INTER_AREA if patch.shape[0] > work_size else cv2.INTER_LANCZOS4
    crop_work = cv2.resize(patch, (work_size, work_size), interpolation=interp)
    return crop_work, (rx0, ry0, rx1, ry1), (pl, pt, pr, pb)


def _fallback_ellipse_mask(h: int, w: int, mask_expand: float) -> np.ndarray:
    mask = np.zeros((h, w), dtype=np.uint8)
    rx = min(w // 2 - 2, max(8, int(round(w * 0.23 * (1.0 + float(mask_expand))))))
    ry = min(h // 2 - 2, max(8, int(round(h * 0.28 * (1.0 + float(mask_expand))))))
    cv2.ellipse(mask, (w // 2, h // 2), (max(1, rx), max(1, ry)), 0, 0, 360, 1, -1)
    return mask


def build_jawline_face_mask(
    crop_bgr: np.ndarray,
    masker=None,
    mask_expand: float = DEFAULT_MASK_EXPAND,
    use_occluder: bool = True,
) -> Tuple[np.ndarray, np.ndarray]:
    """Build `(inpaint_mask_u8, blend_alpha_f32)` with jawline dilation and optional XSeg occlusion.

    `blend_alpha_f32` is strictly `0.0` outside the active dilated mask and on
    occluded pixels so unselected background/hand/glasses pixels stay bit-identical.
    """
    from face_masking import DEFAULT_REGIONS, harden_occlusion, region_from_seg

    h, w = crop_bgr.shape[:2]
    seg = masker.segment(crop_bgr) if masker is not None and hasattr(masker, "segment") else None

    if seg is not None:
        base_mask = (region_from_seg(seg, DEFAULT_REGIONS) > 0.5).astype(np.uint8)
        ys, xs = np.where(base_mask > 0)
        if xs.size == 0 or ys.size == 0:
            dilated = _fallback_ellipse_mask(h, w, mask_expand)
        else:
            face_span = max(int(xs.max() - xs.min() + 1), int(ys.max() - ys.min() + 1))
            dilate_px = max(0, int(round(face_span * float(mask_expand))))
            if dilate_px > 0:
                k = 2 * dilate_px + 1
                kernel = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (k, k))
                dilated = cv2.dilate(base_mask, kernel)
            else:
                dilated = base_mask.copy()
            # Exclude hair/hat/cloth outside the core face contour while keeping jaw/chin expansion.
            exclude = region_from_seg(seg, ["hair", "hat", "cloth"]) > 0.5
            dilated[exclude & (base_mask == 0)] = 0
    else:
        dilated = _fallback_ellipse_mask(h, w, mask_expand)

    occ_hard = None
    if use_occluder and masker is not None and hasattr(masker, "occlusion_mask"):
        occ = masker.occlusion_mask(crop_bgr)
        if occ is not None:
            occ_hard = harden_occlusion(occ)

    if occ_hard is not None:
        active = ((dilated > 0) & (occ_hard > 0.5)).astype(np.uint8)
    else:
        active = (dilated > 0).astype(np.uint8)

    inpaint_mask_u8 = (active * 255).astype(np.uint8)
    dist = cv2.distanceTransform(np.pad(active, 1), cv2.DIST_L2, 5)[1:-1, 1:-1]
    feather_px = max(4.0, min(h, w) * 0.035)
    blend_alpha_f32 = np.clip(dist / feather_px, 0.0, 1.0).astype(np.float32)
    if occ_hard is not None:
        blend_alpha_f32 = blend_alpha_f32 * occ_hard.astype(np.float32)
    blend_alpha_f32[active == 0] = 0.0
    return inpaint_mask_u8, blend_alpha_f32


def composite_inpaint_result(
    original_bgr: np.ndarray,
    generated_768_bgr: np.ndarray,
    blend_alpha_768: np.ndarray,
    crop_rect_xyxy: Tuple[int, int, int, int],
    pad_ltrb: Tuple[int, int, int, int],
) -> np.ndarray:
    """Unpad, resize, and alpha-blend `generated_768_bgr` back into a copy of `original_bgr`.

    Guarantees every pixel where `blend_alpha == 0` is bit-identical to `original_bgr`.
    """
    rx0, ry0, rx1, ry1 = [int(v) for v in crop_rect_xyxy]
    pl, pt, pr, pb = [int(v) for v in pad_ltrb]
    cw, ch = rx1 - rx0, ry1 - ry0
    if cw <= 0 or ch <= 0:
        return original_bgr.copy()
    full_w, full_h = pl + cw + pr, pt + ch + pb

    gen_interp = cv2.INTER_LANCZOS4 if full_w > generated_768_bgr.shape[1] else cv2.INTER_AREA
    gen_full = cv2.resize(generated_768_bgr, (full_w, full_h), interpolation=gen_interp)
    alpha_full = cv2.resize(blend_alpha_768.astype(np.float32), (full_w, full_h), interpolation=cv2.INTER_LINEAR)

    gen_patch = gen_full[pt:pt + ch, pl:pl + cw]
    alpha_patch = np.clip(alpha_full[pt:pt + ch, pl:pl + cw], 0.0, 1.0)

    out = original_bgr.copy()
    region = out[ry0:ry1, rx0:rx1]
    nz = alpha_patch > 0.0
    if not np.any(nz):
        return out

    alpha3 = alpha_patch[..., None]
    blended = np.clip(
        np.rint(region.astype(np.float32) * (1.0 - alpha3) + gen_patch.astype(np.float32) * alpha3),
        0,
        255,
    ).astype(np.uint8)
    region_out = region.copy()
    region_out[nz] = blended[nz]
    out[ry0:ry1, rx0:rx1] = region_out
    return out


def _encode_png_b64(image: np.ndarray) -> str:
    ok, buf = cv2.imencode(".png", image)
    if not ok:
        raise ValueError("Failed to encode PNG for photo diffusion worker.")
    return base64.b64encode(buf.tobytes()).decode("ascii")


def _decode_png_b64(encoded: str) -> np.ndarray:
    raw = base64.b64decode(encoded, validate=True)
    arr = np.frombuffer(raw, dtype=np.uint8)
    decoded = cv2.imdecode(arr, cv2.IMREAD_COLOR)
    if decoded is None:
        raise ValueError("Photo diffusion worker returned an unreadable PNG image.")
    return decoded


def _invoke_photo_worker(
    payload: Dict,
    *,
    stopped: Callable[[], bool],
    app_dir: Path = APP_DIR,
    timeout: int = 900,
) -> Optional[np.ndarray]:
    worker_python = Path(app_dir) / VENV_AI_REL
    env = dict(os.environ, HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1", TOKENIZERS_PARALLELISM="false")
    request = json.dumps(payload).encode("utf-8")
    with tempfile.TemporaryFile() as errors, ThreadPoolExecutor(max_workers=1) as pool:
        process = subprocess.Popen(
            [str(worker_python), "-u", str(WORKER_SCRIPT)],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=errors,
            env=env,
            cwd=str(app_dir),
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        pending = pool.submit(process.communicate, request)
        deadline = time.monotonic() + timeout
        try:
            while True:
                try:
                    output, _ = pending.result(timeout=0.25)
                    break
                except TimeoutError:
                    if stopped() or time.monotonic() > deadline:
                        process.kill()
                        process.wait(timeout=10)
                        pending.result(timeout=10)
                        if stopped():
                            return None
                        raise TimeoutError("Photo LoRA Reface worker timed out.")
        except Exception:
            if process.poll() is None:
                process.kill()
                process.wait(timeout=10)
            raise

        lines = [line[len(PREFIX):] for line in output.decode("utf-8", errors="replace").splitlines() if line.startswith(PREFIX)]
        if process.returncode != 0 or not lines:
            detail = ""
            if lines:
                try:
                    detail = json.loads(lines[-1]).get("error", "")
                except Exception:
                    detail = ""
            raise ValueError(detail or f"Photo LoRA Reface worker failed (exit {process.returncode}).")
        result = json.loads(lines[-1])
        if not result.get("ok"):
            raise ValueError(result.get("error") or "Photo LoRA Reface worker failed.")
        return _decode_png_b64(result["image_png_b64"])


def _run_hybrid_swap_init(crop_bgr: np.ndarray, params: Dict) -> np.ndarray:
    """Run a fast raw swap (no GPEN, no relight) on `crop_bgr` to anchor expression/gaze."""
    from mobile_api.schemas import decode_embedding
    from reface import RefaceEngine, faceset_from_bundle
    from reface_engine import FaceData, Faceset

    bundle = params.get("identity_bundle")
    if isinstance(bundle, dict):
        from identity_bundle import IdentityBundle
        faceset = faceset_from_bundle(IdentityBundle.from_dict(bundle), name="hybrid")
    else:
        faceset = Faceset("hybrid")
        for face in params.get("source_faces", []):
            pose = face.get("pose") or {}
            fd = FaceData(
                "",
                decode_embedding(face["embedding"]),
                tuple(pose.get(k, 0) or 0 for k in ("yaw", "pitch", "roll")),
                [],
                face["quality"],
            )
            fd.generated = face.get("generated", False)
            faceset.add_face(fd)

    if not faceset.faces:
        return crop_bgr

    with tempfile.TemporaryDirectory(prefix="reface_hybrid_") as tmp:
        tmp_dir = Path(tmp)
        src_path = tmp_dir / "crop.png"
        cv2.imwrite(str(src_path), crop_bgr)
        engine = RefaceEngine(
            output_dir=str(tmp_dir / "out"),
            quality_profile="fast",
            restorer="none",
            use_parser=False,
            use_occluder=False,
        )
        try:
            detected = engine._detect(crop_bgr, embeddings=True)
            if not detected:
                return crop_bgr
            # Select the face closest to the crop center.
            ch, cw = crop_bgr.shape[:2]
            cx, cy = cw * 0.5, ch * 0.5
            center_idx = min(
                range(len(detected)),
                key=lambda idx: ((detected[idx].bbox[0] + detected[idx].bbox[2]) * 0.5 - cx) ** 2
                + ((detected[idx].bbox[1] + detected[idx].bbox[3]) * 0.5 - cy) ** 2,
            )
            res = engine.reface_image(str(src_path), faceset, target_face_indices=[center_idx])
            if res.success and res.output_path:
                swapped = cv2.imread(res.output_path)
                if swapped is not None and swapped.shape == crop_bgr.shape:
                    return swapped
            return crop_bgr
        finally:
            engine.unload()
            del engine
            gc.collect()


def run_reface_photo_lora(
    target_path,
    lora_path,
    output_path,
    params: Dict,
    *,
    worker_runner: Optional[Callable[[Dict], object]] = None,
    face_detector=None,
    masker=None,
    swapper_init: Optional[Callable] = None,
    report: Optional[Callable] = None,
    stopped: Optional[Callable[[], bool]] = None,
    app_dir: Path = APP_DIR,
) -> Optional[Dict]:
    """Run Photo Reface 2.0 on `target_path` using `lora_path`, writing PNG to `output_path`."""
    report_cb = report or (lambda *_args, **_kwargs: None)
    stopped_cb = stopped or (lambda: False)

    if stopped_cb():
        return None

    image_bgr = cv2.imread(str(target_path))
    if image_bgr is None:
        raise ValueError("The target photo could not be opened.")

    trigger_word = params["trigger_word"]
    strength = float(params.get("strength", DEFAULT_STRENGTH))
    steps = int(params.get("steps", DEFAULT_STEPS))
    lora_scale = float(params.get("lora_scale", DEFAULT_LORA_SCALE))
    guidance_scale = float(params.get("guidance_scale", DEFAULT_GUIDANCE))
    mask_expand = float(params.get("mask_expand", DEFAULT_MASK_EXPAND))
    use_occluder = bool(params.get("use_occluder", True))
    seed = int(params.get("seed", -1))
    init_mode = params.get("init_mode", "target")
    if init_mode not in INIT_MODES:
        raise ValueError(f"Unsupported init_mode: {init_mode!r}")

    prompt = params.get("prompt") or DEFAULT_PROMPT_TEMPLATE.format(trigger=trigger_word)
    negative_prompt = params.get("negative_prompt") or DEFAULT_NEGATIVE_PROMPT

    report_cb(0.05, "Detecting faces")
    owns_detector = face_detector is None
    if owns_detector:
        from mobile_api.engines import load_face_analyzer
        detector = load_face_analyzer()
        faces = detector.get(image_bgr)
        del detector
        gc.collect()
    elif callable(face_detector):
        faces = face_detector(image_bgr)
    else:
        faces = face_detector.get(image_bgr)

    if not faces:
        raise ValueError("No faces were detected in the target photo.")

    if params.get("target_faces"):
        from mobile_api.reface_runner import match_boxes
        selected_indices = match_boxes(params["target_faces"], faces)
    else:
        selected_indices = list(range(len(faces)))

    model_dir = params.get("model_dir") or photo_lora_inpaint_model(app_dir)
    if worker_runner is None and model_dir is None:
        raise ValueError("The local inpainting model is not installed.")

    # Prepare crops, masks, and optional hybrid init before launching diffusion so
    # all ONNX sessions are unloaded before PyTorch touches CUDA VRAM.
    owns_masker = masker is None
    active_masker = masker
    if owns_masker:
        from face_masking import FaceMasker
        active_masker = FaceMasker(load_parser=True, load_occluder=use_occluder)

    prepared = []
    eff_strength = strength
    try:
        for i, face_idx in enumerate(selected_indices):
            if stopped_cb():
                return None
            face = faces[face_idx]
            crop_768, crop_rect, pad_ltrb = prepare_face_inpaint_crop(
                image_bgr, face.bbox, work_size=WORK_SIZE, context_scale=DEFAULT_CONTEXT_SCALE
            )
            inpaint_mask_u8, blend_alpha_f32 = build_jawline_face_mask(
                crop_768, masker=active_masker, mask_expand=mask_expand, use_occluder=use_occluder
            )
            init_crop = crop_768
            face_strength = strength
            if init_mode == "hybrid_swap":
                if swapper_init is not None:
                    init_crop = swapper_init(crop_768, face, params)
                    face_strength = min(strength, 0.58)
                elif params.get("source_faces") or params.get("identity_bundle"):
                    init_crop = _run_hybrid_swap_init(crop_768, params)
                    face_strength = min(strength, 0.58)
            eff_strength = face_strength
            prepared.append((i, init_crop, inpaint_mask_u8, blend_alpha_f32, crop_rect, pad_ltrb, face_strength))
    finally:
        if owns_masker and active_masker is not None and hasattr(active_masker, "unload"):
            active_masker.unload()
            del active_masker
            gc.collect()

    result_bgr = image_bgr.copy()
    total_faces = len(prepared)
    for idx, init_crop, inpaint_mask_u8, blend_alpha_f32, crop_rect, pad_ltrb, face_strength in prepared:
        if stopped_cb():
            return None
        report_cb(0.2 + 0.7 * idx / max(total_faces, 1), f"Inpainting face {idx + 1}/{total_faces}")
        face_seed = seed + idx if seed >= 0 else -1
        payload = {
            "crop_png_b64": _encode_png_b64(init_crop),
            "mask_png_b64": _encode_png_b64(inpaint_mask_u8),
            "lora_path": str(lora_path),
            "trigger_word": trigger_word,
            "model_dir": str(model_dir) if model_dir is not None else "",
            "strength": face_strength,
            "steps": steps,
            "lora_scale": lora_scale,
            "guidance_scale": guidance_scale,
            "seed": face_seed,
            "prompt": prompt,
            "negative_prompt": negative_prompt,
        }
        if worker_runner is not None:
            out = worker_runner(payload)
            if stopped_cb() or out is None:
                return None
            if isinstance(out, np.ndarray):
                generated_bgr = out
            elif isinstance(out, dict) and "image_bgr" in out:
                generated_bgr = out["image_bgr"]
            elif isinstance(out, dict):
                if not out.get("ok", True):
                    raise ValueError(out.get("error") or "Photo LoRA worker failed.")
                generated_bgr = _decode_png_b64(out["image_png_b64"])
            else:
                raise ValueError("Unsupported photo diffusion worker response.")
        else:
            generated_bgr = _invoke_photo_worker(payload, stopped=stopped_cb, app_dir=app_dir)
            if generated_bgr is None or stopped_cb():
                return None

        result_bgr = composite_inpaint_result(
            result_bgr, generated_bgr, blend_alpha_f32, crop_rect, pad_ltrb
        )

    out_path = Path(output_path)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    if not cv2.imwrite(str(out_path), result_bgr):
        raise OSError(f"Could not write output PNG: {out_path}")

    report_cb(1.0, "Completed")
    return {
        "engine": "reface_photo_lora",
        "faces_swapped": total_faces,
        "init_mode": init_mode,
        "strength": eff_strength,
        "steps": steps,
        "lora_scale": lora_scale,
    }
