"""Self-contained tiled FP16 Real-ESRGAN RRDBNet upscaler with optional GPEN face enhance.

Supports:
  - `photo`: RealESRGAN_x4plus (23 RRDB blocks, 4x)
  - `anime`: RealESRGAN_x4plus_anime_6B (6 RRDB blocks, 4x)

Avoids the unmaintained `basicsr` package while preserving exact state_dict keys.
Keeps PyTorch imports lazy so CapabilityProbe / API processes never load CUDA at import time.
"""

import gc
import math
from pathlib import Path
from typing import Dict, Optional, Tuple

import cv2
import numpy as np
from PIL import Image

APP = Path(__file__).resolve().parent
UPSCALE_REL_DIR = Path("models/photo_edit/upscale")
PHOTO_MODEL_REL = UPSCALE_REL_DIR / "RealESRGAN_x4plus.pth"
ANIME_MODEL_REL = UPSCALE_REL_DIR / "RealESRGAN_x4plus_anime_6B.pth"

PRESET_SPECS = {
    "photo": {"rel_path": PHOTO_MODEL_REL, "num_block": 23},
    "anime": {"rel_path": ANIME_MODEL_REL, "num_block": 6},
}

FACE_ENHANCE_WEIGHTS = {
    "off": 0.0,
    "natural": 0.55,
    "strong": 0.85,
}


def upscale_models_available(app_dir: Path = APP) -> Dict[str, bool]:
    """Return availability flags for photo and anime upscaler weights (no torch import)."""
    root = Path(app_dir)
    return {
        name: (root / spec["rel_path"]).is_file() and (root / spec["rel_path"]).stat().st_size > 0
        for name, spec in PRESET_SPECS.items()
    }


def build_rrdbnet(
    *,
    num_in_ch: int = 3,
    num_out_ch: int = 3,
    scale: int = 4,
    num_feat: int = 64,
    num_block: int = 23,
    num_grow_ch: int = 32,
):
    """Construct a pure-PyTorch RRDBNet matching xinntao/Real-ESRGAN checkpoint keys."""
    import torch
    import torch.nn as nn
    import torch.nn.functional as F

    class ResidualDenseBlock(nn.Module):
        def __init__(self, nf: int, gc_ch: int):
            super().__init__()
            self.conv1 = nn.Conv2d(nf, gc_ch, 3, 1, 1)
            self.conv2 = nn.Conv2d(nf + gc_ch, gc_ch, 3, 1, 1)
            self.conv3 = nn.Conv2d(nf + 2 * gc_ch, gc_ch, 3, 1, 1)
            self.conv4 = nn.Conv2d(nf + 3 * gc_ch, gc_ch, 3, 1, 1)
            self.conv5 = nn.Conv2d(nf + 4 * gc_ch, nf, 3, 1, 1)
            self.lrelu = nn.LeakyReLU(negative_slope=0.2, inplace=True)

        def forward(self, x):
            x1 = self.lrelu(self.conv1(x))
            x2 = self.lrelu(self.conv2(torch.cat((x, x1), 1)))
            x3 = self.lrelu(self.conv3(torch.cat((x, x1, x2), 1)))
            x4 = self.lrelu(self.conv4(torch.cat((x, x1, x2, x3), 1)))
            x5 = self.conv5(torch.cat((x, x1, x2, x3, x4), 1))
            return x5 * 0.2 + x

    class RRDB(nn.Module):
        def __init__(self, nf: int, gc_ch: int):
            super().__init__()
            self.rdb1 = ResidualDenseBlock(nf, gc_ch)
            self.rdb2 = ResidualDenseBlock(nf, gc_ch)
            self.rdb3 = ResidualDenseBlock(nf, gc_ch)

        def forward(self, x):
            out = self.rdb1(x)
            out = self.rdb2(out)
            out = self.rdb3(out)
            return out * 0.2 + x

    class RRDBNet(nn.Module):
        def __init__(self):
            super().__init__()
            self.scale = scale
            self.conv_first = nn.Conv2d(num_in_ch, num_feat, 3, 1, 1)
            self.body = nn.Sequential(*[RRDB(num_feat, num_grow_ch) for _ in range(num_block)])
            self.conv_body = nn.Conv2d(num_feat, num_feat, 3, 1, 1)
            self.conv_up1 = nn.Conv2d(num_feat, num_feat, 3, 1, 1)
            self.conv_up2 = nn.Conv2d(num_feat, num_feat, 3, 1, 1)
            self.conv_hr = nn.Conv2d(num_feat, num_feat, 3, 1, 1)
            self.conv_last = nn.Conv2d(num_feat, num_out_ch, 3, 1, 1)
            self.lrelu = nn.LeakyReLU(negative_slope=0.2, inplace=True)

        def forward(self, x):
            feat = self.conv_first(x)
            body_feat = self.conv_body(self.body(feat))
            feat = feat + body_feat
            feat = self.lrelu(self.conv_up1(F.interpolate(feat, scale_factor=2, mode="nearest")))
            feat = self.lrelu(self.conv_up2(F.interpolate(feat, scale_factor=2, mode="nearest")))
            out = self.conv_last(self.lrelu(self.conv_hr(feat)))
            return out

    return RRDBNet()


def load_rrdbnet(
    preset: str = "photo",
    *,
    app_dir: Path = APP,
    device: Optional[str] = None,
):
    """Load the requested Real-ESRGAN RRDBNet model on CUDA FP16 or CPU FP32."""
    import torch

    if preset not in PRESET_SPECS:
        raise ValueError(f"Unsupported upscale preset: {preset}")
    spec = PRESET_SPECS[preset]
    model_path = Path(app_dir) / spec["rel_path"]
    if not model_path.is_file():
        raise FileNotFoundError(f"Missing upscaler weights: {model_path}")

    dev = device or ("cuda" if torch.cuda.is_available() else "cpu")
    use_fp16 = dev.startswith("cuda")

    try:
        ckpt = torch.load(str(model_path), map_location="cpu", weights_only=True)
    except TypeError:
        ckpt = torch.load(str(model_path), map_location="cpu")

    if isinstance(ckpt, dict):
        state = ckpt.get("params_ema") or ckpt.get("params") or ckpt
    else:
        state = ckpt
    cleaned = {
        (k[7:] if k.startswith("module.") else k): v
        for k, v in state.items()
    }

    model = build_rrdbnet(num_block=int(spec["num_block"]), scale=4)
    model.load_state_dict(cleaned, strict=True)
    model.eval()
    model = model.to(dev)
    if use_fp16:
        model = model.half()
    return model, dev, use_fp16


def _tile_starts(length: int, tile_size: int, overlap: int) -> list:
    if length <= tile_size:
        return [0]
    stride = max(1, tile_size - overlap)
    starts = list(range(0, length - tile_size, stride))
    starts.append(length - tile_size)
    return sorted(set(starts))


def _tile_feather_weight(
    tile_h: int,
    tile_w: int,
    x0: int,
    y0: int,
    img_w: int,
    img_h: int,
    overlap: int,
    net_scale: int,
) -> np.ndarray:
    out_h = tile_h * net_scale
    out_w = tile_w * net_scale
    ramp = max(1, overlap * net_scale)

    wy = np.ones((out_h,), dtype=np.float32)
    wx = np.ones((out_w,), dtype=np.float32)

    if y0 > 0:
        r = min(ramp, out_h)
        wy[:r] = np.minimum(wy[:r], np.linspace(0.0, 1.0, r, dtype=np.float32))
    if y0 + tile_h < img_h:
        r = min(ramp, out_h)
        wy[-r:] = np.minimum(wy[-r:], np.linspace(1.0, 0.0, r, dtype=np.float32))
    if x0 > 0:
        r = min(ramp, out_w)
        wx[:r] = np.minimum(wx[:r], np.linspace(0.0, 1.0, r, dtype=np.float32))
    if x0 + tile_w < img_w:
        r = min(ramp, out_w)
        wx[-r:] = np.minimum(wx[-r:], np.linspace(1.0, 0.0, r, dtype=np.float32))

    return (wy[:, None] * wx[None, :])[..., None]


def _enhance_faces_gpen(
    image_bgr: np.ndarray,
    *,
    level: str,
    app_dir: Path,
) -> np.ndarray:
    weight = FACE_ENHANCE_WEIGHTS.get(level, 0.0)
    if weight <= 0.0:
        return image_bgr

    root = Path(app_dir)
    gpen_path = root / "models" / "gpen_bfr_512.onnx"
    det_path = Path.home() / ".insightface" / "models" / "buffalo_l" / "det_10g.onnx"
    if not gpen_path.is_file() or not det_path.is_file():
        return image_bgr

    from face_compositor import alignment_matrix, frame_roi
    from face_restore import FaceRestorer
    from insightface.app import FaceAnalysis
    from onnx_providers import safe_onnx_providers

    providers = safe_onnx_providers(mem_limit_mb=1024)
    face_app = FaceAnalysis(
        name="buffalo_l",
        allowed_modules=["detection"],
        providers=providers,
    )
    face_app.prepare(ctx_id=0 if "CUDAExecutionProvider" in str(providers) else -1, det_size=(640, 640), det_thresh=0.5)
    faces = face_app.get(image_bgr)
    if not faces:
        return image_bgr

    restorer = FaceRestorer("gpen_bfr_512", model_path=str(gpen_path), providers=providers)
    if not restorer.available:
        return image_bgr

    out_bgr = image_bgr.copy()
    size = restorer.size

    # Pre-build smooth oval blend mask in aligned crop space
    oval = np.zeros((size, size), dtype=np.uint8)
    center = (size // 2, int(round(size * 0.48)))
    axes = (max(8, int(round(size * 0.36))), max(8, int(round(size * 0.40))))
    cv2.ellipse(oval, center, axes, 0, 0, 360, 255, -1)
    dist = cv2.distanceTransform(oval, cv2.DIST_L2, 5)
    feather_px = max(8.0, size * 0.06)
    crop_alpha = np.clip(dist / feather_px, 0.0, 1.0).astype(np.float32) * float(weight)

    try:
        for face in faces:
            kps = getattr(face, "kps", None)
            if kps is None:
                continue
            mat = alignment_matrix(kps, size)
            if mat is None:
                continue
            aligned = cv2.warpAffine(
                out_bgr,
                mat,
                (size, size),
                flags=cv2.INTER_LINEAR,
                borderMode=cv2.BORDER_REFLECT_101,
            )
            restored = restorer.enhance(aligned)
            inv = cv2.invertAffineTransform(mat)
            roi = frame_roi(inv, size, size, out_bgr.shape)
            if roi is None:
                continue
            x0, y0, x1, y1 = roi
            rw, rh = x1 - x0, y1 - y0
            inv_roi = inv.copy()
            inv_roi[0, 2] -= x0
            inv_roi[1, 2] -= y0
            warped_face = cv2.warpAffine(
                restored,
                inv_roi,
                (rw, rh),
                flags=cv2.INTER_LINEAR,
                borderMode=cv2.BORDER_REFLECT_101,
            )
            warped_alpha = cv2.warpAffine(
                crop_alpha,
                inv_roi,
                (rw, rh),
                flags=cv2.INTER_LINEAR,
                borderMode=cv2.BORDER_CONSTANT,
                borderValue=0.0,
            )[..., None]
            base = out_bgr[y0:y1, x0:x1].astype(np.float32)
            blended = base * (1.0 - warped_alpha) + warped_face.astype(np.float32) * warped_alpha
            out_bgr[y0:y1, x0:x1] = np.clip(np.rint(blended), 0, 255).astype(np.uint8)
    finally:
        restorer.unload()
        del face_app
        gc.collect()

    return out_bgr


def _compute_target_size(w: int, h: int, scale: int, max_output_pixels: int) -> Tuple[int, int]:
    target_w = w * scale
    target_h = h * scale
    if target_w * target_h > max_output_pixels:
        ratio = math.sqrt(max_output_pixels / float(target_w * target_h))
        target_w = max(1, int(math.floor(target_w * ratio)))
        target_h = max(1, int(math.floor(target_h * ratio)))
    return target_w, target_h


def upscale_image(
    image_rgb: np.ndarray,
    *,
    scale: int = 2,
    preset: str = "photo",
    face_enhance: str = "natural",
    app_dir: Path = APP,
    device: Optional[str] = None,
    tile_size: int = 512,
    tile_pad: int = 32,
    max_output_pixels: int = 32_000_000,
    model=None,
) -> np.ndarray:
    """Upscale an RGB uint8 image 2x or 4x using tiled FP16 RRDBNet + optional GPEN face enhancement."""
    if scale not in (2, 4):
        raise ValueError("Upscale factor must be 2 or 4.")
    if preset not in PRESET_SPECS:
        raise ValueError("Upscale preset must be 'photo' or 'anime'.")
    if face_enhance not in FACE_ENHANCE_WEIGHTS:
        raise ValueError("face_enhance must be 'off', 'natural', or 'strong'.")
    if not isinstance(image_rgb, np.ndarray) or image_rgb.ndim != 3 or image_rgb.shape[2] != 3:
        raise ValueError("Input image must be an HxWx3 RGB array.")

    import torch

    h, w = image_rgb.shape[:2]
    if h == 0 or w == 0:
        raise ValueError("Input image must be non-empty.")

    net_scale = int(getattr(model, "scale", 4)) if model is not None else 4
    owned_model = model is None
    if model is None:
        model, dev, use_fp16 = load_rrdbnet(preset=preset, app_dir=app_dir, device=device)
    else:
        first_param = next(model.parameters(), None)
        dev = device or (str(first_param.device) if first_param is not None else "cpu")
        use_fp16 = bool(first_param is not None and first_param.dtype == torch.float16)
        model.eval()

    tile_w = min(int(tile_size), w)
    tile_h = min(int(tile_size), h)
    overlap = max(2, min(int(tile_pad), max(2, min(tile_w, tile_h) // 2)))

    xs = _tile_starts(w, tile_w, overlap)
    ys = _tile_starts(h, tile_h, overlap)

    out_h_full = h * net_scale
    out_w_full = w * net_scale
    acc = np.zeros((out_h_full, out_w_full, 3), dtype=np.float32)
    weight_acc = np.zeros((out_h_full, out_w_full, 1), dtype=np.float32)

    try:
        with torch.inference_mode():
            for y0 in ys:
                th = min(tile_h, h - y0)
                for x0 in xs:
                    tw = min(tile_w, w - x0)
                    patch = np.ascontiguousarray(image_rgb[y0 : y0 + th, x0 : x0 + tw])
                    tensor = torch.from_numpy(patch.transpose(2, 0, 1)).unsqueeze(0).to(dev)
                    tensor = tensor.half() if use_fp16 else tensor.float()
                    tensor = tensor.div(255.0)

                    pred = model(tensor)
                    pred_np = (
                        pred[0]
                        .clamp(0.0, 1.0)
                        .float()
                        .cpu()
                        .numpy()
                        .transpose(1, 2, 0)
                    )

                    w_map = _tile_feather_weight(th, tw, x0, y0, w, h, overlap, net_scale)
                    oy0, oy1 = y0 * net_scale, (y0 + th) * net_scale
                    ox0, ox1 = x0 * net_scale, (x0 + tw) * net_scale
                    acc[oy0:oy1, ox0:ox1] += pred_np * w_map
                    weight_acc[oy0:oy1, ox0:ox1] += w_map
    finally:
        if owned_model:
            del model
            gc.collect()
            if torch.cuda.is_available():
                torch.cuda.empty_cache()

    merged = acc / np.maximum(weight_acc, 1e-6)
    out_4x = np.clip(np.rint(merged * 255.0), 0, 255).astype(np.uint8)

    target_w, target_h = _compute_target_size(w, h, scale, max_output_pixels)
    if (target_w, target_h) != (out_w_full, out_h_full):
        out_rgb = np.asarray(
            Image.fromarray(out_4x).resize((target_w, target_h), Image.Resampling.LANCZOS)
        ).copy()
    else:
        out_rgb = out_4x

    if face_enhance in ("natural", "strong") and preset != "anime":
        out_bgr = cv2.cvtColor(out_rgb, cv2.COLOR_RGB2BGR)
        enhanced_bgr = _enhance_faces_gpen(out_bgr, level=face_enhance, app_dir=app_dir)
        out_rgb = cv2.cvtColor(enhanced_bgr, cv2.COLOR_BGR2RGB)

    return out_rgb
