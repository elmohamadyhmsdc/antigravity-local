"""Smart person segmentation & pixel-precise watermark stroke masking."""

import math
from pathlib import Path
from typing import Dict, Optional, Tuple

import cv2
import numpy as np

APP = Path(__file__).resolve().parent


def _body_mask_in_frame(
    image_bgr: np.ndarray,
    body,
    outline_engine,
    h: int,
    w: int,
) -> np.ndarray:
    mask = np.zeros((h, w), dtype=np.uint8)
    b_mask = getattr(body, "mask", None)
    b_origin = getattr(body, "mask_origin", None)
    if b_mask is not None and b_origin is not None:
        m_arr = np.asarray(b_mask)
        if m_arr.ndim == 2 and m_arr.size > 0:
            ox, oy = int(b_origin[0]), int(b_origin[1])
            mh, mw = m_arr.shape[:2]
            ix1, iy1 = max(0, ox), max(0, oy)
            ix2, iy2 = min(w, ox + mw), min(h, oy + mh)
            if ix2 > ix1 and iy2 > iy1:
                mask[iy1:iy2, ix1:ix2] = (
                    m_arr[iy1 - oy : iy2 - oy, ix1 - ox : ix2 - ox] > 0
                ).astype(np.uint8) * 255
                if np.any(mask):
                    return mask

    if outline_engine is not None:
        poly, = outline_engine.body_outlines(image_bgr, [body])
        if poly is not None and len(poly) >= 3 and np.isfinite(poly).all():
            cv2.fillPoly(mask, [np.rint(poly).astype(np.int32)], 255)
            if np.any(mask):
                return mask

    x1, y1, x2, y2 = [int(round(v)) for v in body.bbox[:4]]
    x1, y1 = max(0, x1), max(0, y1)
    x2, y2 = min(w, x2), min(h, y2)
    if x2 > x1 and y2 > y1:
        mask[y1:y2, x1:x2] = 255
    return mask


def _bbox_distance(px: float, py: float, bbox) -> float:
    x1, y1, x2, y2 = [float(v) for v in bbox[:4]]
    dx = max(0.0, x1 - px, px - x2)
    dy = max(0.0, y1 - py, py - y2)
    return math.hypot(dx, dy)


def segment_person_mask(
    image_bgr: np.ndarray,
    point_norm: Optional[Tuple[float, float]] = None,
    *,
    app_dir: Path = APP,
) -> Dict[str, object]:
    """Segment one tapped person (or all people when point_norm is None) in image_bgr."""
    if image_bgr is None or image_bgr.ndim != 3:
        raise ValueError("image_bgr must be an HxWx3 image.")
    h, w = image_bgr.shape[:2]
    root = Path(app_dir)

    from body_detector import BodyAnalyzer
    from onnx_providers import safe_onnx_providers
    from outlines import OutlineEngine

    providers = safe_onnx_providers(mem_limit_mb=1024)
    analyzer = BodyAnalyzer(
        use_pose=True,
        providers=providers,
        models_dir=root / "models" / "body",
        allow_downloads=False,
        log=lambda _: None,
    )
    bodies = analyzer.analyze(image_bgr, score_thr=0.35, prefer_seg=True)
    if not bodies:
        return {
            "mask": np.zeros((h, w), dtype=np.uint8),
            "matched": False,
            "coverage": 0.0,
            "people_count": 0,
        }

    needs_outline = any(
        getattr(b, "mask", None) is None or getattr(b, "mask_origin", None) is None
        for b in bodies
    )
    outline_engine = (
        OutlineEngine(models_dir=root / "models", providers=providers)
        if needs_outline
        else None
    )

    body_masks = [
        _body_mask_in_frame(image_bgr, b, outline_engine, h, w)
        for b in bodies
    ]

    if point_norm is None:
        combined = np.zeros((h, w), dtype=np.uint8)
        for m in body_masks:
            combined = np.bitwise_or(combined, m)
        chosen_mask = combined
        matched = bool(np.any(chosen_mask))
    else:
        px = float(np.clip(float(point_norm[0]), 0.0, 1.0)) * max(1, w - 1)
        py = float(np.clip(float(point_norm[1]), 0.0, 1.0)) * max(1, h - 1)
        ix, iy = int(round(px)), int(round(py))

        containing = [
            (int(np.count_nonzero(m)), -float(getattr(b, "score", 0.0)), idx)
            for idx, (b, m) in enumerate(zip(bodies, body_masks))
            if m[iy, ix] > 0
        ]
        if containing:
            containing.sort()
            best_idx = containing[0][2]
            chosen_mask = body_masks[best_idx]
            matched = True
        else:
            max_dist = 0.08 * math.hypot(h, w)
            nearest = []
            for idx, (b, m) in enumerate(zip(bodies, body_masks)):
                bbox_dist = _bbox_distance(px, py, b.bbox)
                if bbox_dist <= max_dist:
                    # Compute exact mask distance inside local window when possible
                    ys_m, xs_m = np.where(m > 0)
                    if len(xs_m):
                        d2 = (xs_m.astype(np.float32) - px) ** 2 + (ys_m.astype(np.float32) - py) ** 2
                        mask_dist = float(math.sqrt(float(d2.min())))
                    else:
                        mask_dist = bbox_dist
                    if mask_dist <= max_dist:
                        nearest.append((mask_dist, int(np.count_nonzero(m)), idx))
            if nearest:
                nearest.sort()
                chosen_mask = body_masks[nearest[0][2]]
                matched = True
            else:
                chosen_mask = np.zeros((h, w), dtype=np.uint8)
                matched = False

    if matched and np.any(chosen_mask):
        radius = (
            max(6, min(10, int(round(max(h, w) / 220))))
            if min(h, w) >= 200
            else max(3, min(6, min(h, w) // 30))
        )
        k_sz = 2 * radius + 1
        kernel = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (k_sz, k_sz))
        chosen_mask = cv2.dilate(chosen_mask, kernel)
        chosen_mask = ((chosen_mask >= 128).astype(np.uint8) * 255)

    coverage = float(np.count_nonzero(chosen_mask)) / float(max(1, h * w))
    return {
        "mask": chosen_mask,
        "matched": matched,
        "coverage": coverage,
        "people_count": len(bodies),
    }


def _extract_strokes_in_patch(
    patch_bgr: np.ndarray,
    *,
    stroke_margin_px: int = 3,
    min_component_area: int = 4,
    allow_opaque_fallback: bool = True,
) -> Tuple[np.ndarray, int]:
    """Extract pixel-precise text/logo strokes inside a BGR patch."""
    ph, pw = patch_bgr.shape[:2]
    if ph < 2 or pw < 2:
        return np.zeros((ph, pw), dtype=np.uint8), 0

    lab = cv2.cvtColor(patch_bgr, cv2.COLOR_BGR2LAB)
    l_chan, a_chan, b_chan = cv2.split(lab)

    k7 = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (7, 7))
    k15 = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (15, 15))

    th7 = cv2.morphologyEx(l_chan, cv2.MORPH_TOPHAT, k7)
    th15 = cv2.morphologyEx(l_chan, cv2.MORPH_TOPHAT, k15)
    bh7 = cv2.morphologyEx(l_chan, cv2.MORPH_BLACKHAT, k7)
    bh15 = cv2.morphologyEx(l_chan, cv2.MORPH_BLACKHAT, k15)
    lum_res = np.maximum.reduce([th7, th15, bh7, bh15]).astype(np.float32)

    a_res = np.maximum(
        cv2.morphologyEx(a_chan, cv2.MORPH_TOPHAT, k15),
        cv2.morphologyEx(a_chan, cv2.MORPH_BLACKHAT, k15),
    ).astype(np.float32)
    b_res = np.maximum(
        cv2.morphologyEx(b_chan, cv2.MORPH_TOPHAT, k15),
        cv2.morphologyEx(b_chan, cv2.MORPH_BLACKHAT, k15),
    ).astype(np.float32)
    chroma_res = np.maximum(a_res, b_res)

    residual = np.maximum(lum_res, 1.2 * chroma_res)
    res_u8 = np.clip(residual, 0, 255).astype(np.uint8)

    otsu_thr, _ = cv2.threshold(res_u8, 0, 255, cv2.THRESH_BINARY + cv2.THRESH_OTSU)
    thr = max(14.0, float(otsu_thr) * 0.90)

    edges = cv2.Canny(l_chan, 50, 150)
    gx = cv2.Sobel(l_chan, cv2.CV_32F, 1, 0, ksize=3)
    gy = cv2.Sobel(l_chan, cv2.CV_32F, 0, 1, ksize=3)
    grad = np.hypot(gx, gy)
    grad_thr = max(35.0, float(np.percentile(grad, 92)))

    stroke_bin = (
        (residual >= thr)
        | ((edges > 0) & (residual >= max(8.0, float(otsu_thr) * 0.45)))
        | ((grad >= grad_thr) & (residual >= 10.0))
    ).astype(np.uint8) * 255

    num_labels, labels, stats, _ = cv2.connectedComponentsWithStats(stroke_bin, connectivity=8)
    filtered = np.zeros((ph, pw), dtype=np.uint8)
    patch_area = ph * pw
    min_area = min_component_area if patch_area >= 400 else max(2, min_component_area - 1)
    max_area = int(0.70 * patch_area) if patch_area >= 400 else patch_area

    for lbl in range(1, num_labels):
        area = int(stats[lbl, cv2.CC_STAT_AREA])
        if min_area <= area <= max_area:
            filtered[labels == lbl] = 255

    stroke_pixels = int(np.count_nonzero(filtered))

    if stroke_pixels < 0.005 * patch_area:
        if allow_opaque_fallback:
            fallback = np.zeros((ph, pw), dtype=np.uint8)
            margin_y = 2 if ph > 10 else 0
            margin_x = 2 if pw > 10 else 0
            fallback[margin_y : ph - margin_y, margin_x : pw - margin_x] = 255
            return fallback, 0
        return np.zeros((ph, pw), dtype=np.uint8), 0

    if stroke_margin_px > 0:
        k_sz = 2 * int(stroke_margin_px) + 1
        k_dil = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (k_sz, k_sz))
        final_mask = cv2.dilate(filtered, k_dil)
    else:
        final_mask = filtered

    return ((final_mask >= 128).astype(np.uint8) * 255), stroke_pixels


def _detect_auto_zone_strokes(
    patch_bgr: np.ndarray,
    *,
    stroke_margin_px: int,
) -> Tuple[np.ndarray, int]:
    """Run stroke detection in a candidate watermark zone with texture/false-positive filtering."""
    ph, pw = patch_bgr.shape[:2]
    if ph < 16 or pw < 16:
        return np.zeros((ph, pw), dtype=np.uint8), 0

    lab = cv2.cvtColor(patch_bgr, cv2.COLOR_BGR2LAB)
    l_chan = lab[:, :, 0]
    k7 = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (7, 7))
    k15 = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (15, 15))
    res = np.maximum.reduce([
        cv2.morphologyEx(l_chan, cv2.MORPH_TOPHAT, k7),
        cv2.morphologyEx(l_chan, cv2.MORPH_TOPHAT, k15),
        cv2.morphologyEx(l_chan, cv2.MORPH_BLACKHAT, k7),
        cv2.morphologyEx(l_chan, cv2.MORPH_BLACKHAT, k15),
    ])
    # Require clear localized contrast above smooth gradient / low-level sensor noise
    if float(res.max()) < 24.0:
        return np.zeros((ph, pw), dtype=np.uint8), 0

    mask, stroke_px = _extract_strokes_in_patch(
        patch_bgr,
        stroke_margin_px=stroke_margin_px,
        min_component_area=4,
        allow_opaque_fallback=False,
    )
    if stroke_px == 0:
        return mask, 0

    zone_area = ph * pw
    density = stroke_px / float(max(1, zone_area))
    if density < 0.001 or density > 0.38:
        return np.zeros((ph, pw), dtype=np.uint8), 0

    # Keep coherent text/logo clusters (avoid isolated speckles across natural foliage)
    num_labels, labels, stats, _ = cv2.connectedComponentsWithStats(mask, connectivity=8)
    kept = np.zeros((ph, pw), dtype=np.uint8)
    kept_components = 0
    for lbl in range(1, num_labels):
        cw = int(stats[lbl, cv2.CC_STAT_WIDTH])
        ch = int(stats[lbl, cv2.CC_STAT_HEIGHT])
        area = int(stats[lbl, cv2.CC_STAT_AREA])
        # Reject edge-to-edge lines/horizons or oversized non-text blobs
        if cw > 0.92 * pw and ch > 0.70 * ph:
            continue
        if area >= 12:
            kept[labels == lbl] = 255
            kept_components += 1

    if kept_components == 0:
        return np.zeros((ph, pw), dtype=np.uint8), 0

    final_px = int(np.count_nonzero(kept))
    return kept, min(stroke_px, final_px)


def refine_watermark_mask(
    image_bgr: np.ndarray,
    roi_norm: Optional[Tuple[float, float, float, float]] = None,
    *,
    stroke_margin_px: int = 3,
) -> Dict[str, object]:
    """Extract pixel-precise watermark stroke mask in an ROI or across common image zones."""
    if image_bgr is None or image_bgr.ndim != 3:
        raise ValueError("image_bgr must be an HxWx3 image.")
    h, w = image_bgr.shape[:2]
    full_mask = np.zeros((h, w), dtype=np.uint8)

    if roi_norm is not None:
        x1_n, y1_n, x2_n, y2_n = [float(v) for v in roi_norm]
        x1 = max(0, min(w - 1, int(math.floor(min(x1_n, x2_n) * w))))
        y1 = max(0, min(h - 1, int(math.floor(min(y1_n, y2_n) * h))))
        x2 = max(x1 + 1, min(w, int(math.ceil(max(x1_n, x2_n) * w))))
        y2 = max(y1 + 1, min(h, int(math.ceil(max(y1_n, y2_n) * h))))

        patch = image_bgr[y1:y2, x1:x2]
        patch_mask, stroke_pixels = _extract_strokes_in_patch(
            patch,
            stroke_margin_px=stroke_margin_px,
            allow_opaque_fallback=True,
        )
        full_mask[y1:y2, x1:x2] = patch_mask
    else:
        zones = (
            (0.00, 0.00, 0.34, 0.24),  # top-left
            (0.66, 0.00, 1.00, 0.24),  # top-right
            (0.00, 0.76, 0.34, 1.00),  # bottom-left
            (0.66, 0.76, 1.00, 1.00),  # bottom-right
            (0.15, 0.82, 0.85, 1.00),  # bottom margin
            (0.15, 0.00, 0.85, 0.18),  # top margin
        )
        stroke_pixels = 0
        for zx1, zy1, zx2, zy2 in zones:
            x1 = max(0, int(math.floor(zx1 * w)))
            y1 = max(0, int(math.floor(zy1 * h)))
            x2 = min(w, int(math.ceil(zx2 * w)))
            y2 = min(h, int(math.ceil(zy2 * h)))
            if x2 - x1 < 16 or y2 - y1 < 16:
                continue
            z_mask, z_px = _detect_auto_zone_strokes(
                image_bgr[y1:y2, x1:x2],
                stroke_margin_px=stroke_margin_px,
            )
            if z_px > 0:
                full_mask[y1:y2, x1:x2] = np.bitwise_or(full_mask[y1:y2, x1:x2], z_mask)
                stroke_pixels += z_px

    coverage = float(np.count_nonzero(full_mask)) / float(max(1, h * w))
    return {
        "mask": full_mask,
        "coverage": coverage,
        "stroke_pixels": int(stroke_pixels),
    }
