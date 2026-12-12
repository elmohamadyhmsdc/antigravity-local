"""Anime / Cartoon Face Detector using YOLOv8 ONNX (deepghs/anime_face_detection).

Implements letterboxing, output decoding with geometry gates (aspect-ratio & min size),
NMS, and coordinate transformation back to the original image space.
"""
from __future__ import annotations

import os
from typing import List, Tuple, Dict, Any, Optional

import cv2
import numpy as np
import onnxruntime as ort

try:
    import cuda_dll_dirs
    cuda_dll_dirs.add_nvidia_dll_dirs()
except ImportError:
    pass

MIN_FACE_AR = 0.35
MAX_FACE_AR = 1.8
MIN_FACE_PX = 20.0
DEFAULT_CONF = 0.55
DEFAULT_IOU = 0.45
DEFAULT_SIZE = 640
PAD_NORM = 114.0 / 255.0


def letterbox(img: np.ndarray, target_size: int = DEFAULT_SIZE) -> Tuple[np.ndarray, float, int, int]:
    """Scale image maintaining aspect ratio and center-pad to (target_size, target_size).

    Returns:
        canvas: (target_size, target_size, 3) uint8 image with 114 border padding.
        scale: float scaling factor.
        pad_x: horizontal padding offset.
        pad_y: vertical padding offset.
    """
    h, w = img.shape[:2]
    scale = min(target_size / float(w), target_size / float(h))
    nw = max(1, int(round(w * scale)))
    nh = max(1, int(round(h * scale)))
    pad_x = (target_size - nw) // 2
    pad_y = (target_size - nh) // 2

    resized = cv2.resize(img, (nw, nh), interpolation=cv2.INTER_LINEAR)
    canvas = np.full((target_size, target_size, 3), 114, dtype=np.uint8)
    canvas[pad_y:pad_y + nh, pad_x:pad_x + nw] = resized
    return canvas, scale, pad_x, pad_y


def decode_yolo(output: Any, score_thresh: float = DEFAULT_CONF) -> Tuple[List[List[float]], List[float]]:
    """Decode YOLOv8 output matrix [1, 4+nc, N] or [1, N, 4+nc] to letterbox-space boxes [x1,y1,x2,y2].

    Applies aspect ratio and minimum size geometry filters to drop text banners and UI graphics.
    """
    mat = np.asarray(output)
    if mat.ndim == 3:
        mat = mat[0]
    elif mat.ndim != 2:
        return [], []

    dim0, dim1 = mat.shape
    # Determine layout: channel-major (channels in [5, 64] and dim1 > dim0) vs anchor-major
    channel_major = (5 <= dim0 <= 64) and (dim1 < 5 or dim1 >= dim0)
    channels = dim0 if channel_major else dim1
    anchors = dim1 if channel_major else dim0

    if channels < 5:
        return [], []

    boxes: List[List[float]] = []
    scores: List[float] = []

    for j in range(anchors):
        if channel_major:
            s = float(mat[4, j])
            for c in range(5, channels):
                s = max(s, float(mat[c, j]))
        else:
            s = float(mat[j, 4])
            for c in range(5, channels):
                s = max(s, float(mat[j, c]))

        if not np.isfinite(s) or s < score_thresh:
            continue

        if channel_major:
            cx = float(mat[0, j])
            cy = float(mat[1, j])
            w = float(mat[2, j])
            h = float(mat[3, j])
        else:
            cx = float(mat[j, 0])
            cy = float(mat[j, 1])
            w = float(mat[j, 2])
            h = float(mat[j, 3])

        if not np.isfinite([cx, cy, w, h]).all() or w <= 0.0 or h <= 0.0:
            continue

        # Face-plausibility gate: drawn faces are roughly square.
        ar = w / h
        if ar < MIN_FACE_AR or ar > MAX_FACE_AR:
            continue
        if w < MIN_FACE_PX or h < MIN_FACE_PX:
            continue

        x1 = cx - w / 2.0
        y1 = cy - h / 2.0
        x2 = cx + w / 2.0
        y2 = cy + h / 2.0

        boxes.append([x1, y1, x2, y2])
        scores.append(s)

    return boxes, scores


class AnimeFaceDetector:
    """YOLOv8 Anime Face Detector using ONNX Runtime with CUDA and CPU fallback."""

    def __init__(self, model_path: str, *, mem_limit_mb: int = 768):
        if not os.path.exists(model_path):
            raise FileNotFoundError(f"Anime face detection model not found: {model_path}")

        from onnx_providers import create_inference_session

        self.session = create_inference_session(model_path, mem_limit_mb=mem_limit_mb)
        self.input_name = self.session.get_inputs()[0].name
        
        # Check input size if statically defined
        shape = self.session.get_inputs()[0].shape
        self.size = DEFAULT_SIZE
        if len(shape) >= 4 and isinstance(shape[2], int) and shape[2] > 0:
            self.size = shape[2]

    def detect(
        self,
        img: np.ndarray,
        score_thresh: float = DEFAULT_CONF,
        iou_thresh: float = DEFAULT_IOU,
    ) -> List[Dict[str, Any]]:
        """Detect anime faces in an image (BGR or RGB).

        Returns:
            list of dicts with 'bbox': [x1, y1, x2, y2] in original image pixels, and 'score': float.
        """
        orig_h, orig_w = img.shape[:2]
        canvas, scale, pad_x, pad_y = letterbox(img, self.size)

        # Preprocessing: BGR/RGB uint8 -> RGB float32 [0..1] CHW
        # Assuming input is BGR as standard in OpenCV, or RGB
        # YOLOv8 standard: RGB / 255.0
        blob = cv2.cvtColor(canvas, cv2.COLOR_BGR2RGB) if canvas.ndim == 3 else canvas
        blob = blob.astype(np.float32) / 255.0
        blob = np.transpose(blob, (2, 0, 1))  # (3, H, W)
        blob = np.expand_dims(blob, axis=0)  # (1, 3, H, W)

        raw_out = self.session.run(None, {self.input_name: blob})
        boxes, scores = decode_yolo(raw_out[0], score_thresh=score_thresh)

        if not boxes:
            return []

        # Convert to format required by cv2.dnn.NMSBoxes: [x, y, w, h]
        cv_boxes = []
        for b in boxes:
            cv_boxes.append([int(b[0]), int(b[1]), int(b[2] - b[0]), int(b[3] - b[1])])

        indices = cv2.dnn.NMSBoxes(cv_boxes, scores, score_thresh, iou_thresh)
        if len(indices) == 0:
            return []

        kept_indices = indices.flatten() if hasattr(indices, "flatten") else [i[0] for i in indices]

        results = []
        for idx in kept_indices:
            b = boxes[idx]
            s = scores[idx]

            # Undo letterbox padding and scaling
            x1 = max(0.0, min(float(orig_w), (b[0] - pad_x) / scale))
            y1 = max(0.0, min(float(orig_h), (b[1] - pad_y) / scale))
            x2 = max(0.0, min(float(orig_w), (b[2] - pad_x) / scale))
            y2 = max(0.0, min(float(orig_h), (b[3] - pad_y) / scale))

            if x2 > x1 and y2 > y1:
                results.append({
                    "bbox": [round(x1, 1), round(y1, 1), round(x2, 1), round(y2, 1)],
                    "score": round(float(s), 4),
                })

        return results


    def detect_multiscale(self, img, score_thresh=DEFAULT_CONF, iou_thresh=DEFAULT_IOU):
        """Keep the full view and inspect up to nine overlapping detail windows.

        Confidence and geometry gates stay unchanged. Windows only improve the
        input scale; clipped faces at internal tile edges cannot create new hits.
        Call this for illustrated sources, not as a relaxed photo classifier.
        """
        h, w = img.shape[:2]
        baseline = list(self.detect(img, score_thresh=score_thresh, iou_thresh=iou_thresh))
        found = list(baseline)
        if max(h, w) <= 960:
            return found
        # At most 3 x 3 windows, also for unusually large API uploads.
        side = max(960, int(np.ceil(max(h, w) / 2.5)))

        def starts(length):
            if length <= side:
                return [0]
            count = min(3, int(np.ceil((length - side) / (side * .75))) + 1)
            return sorted(set(int(round(v)) for v in np.linspace(0, length - side, count)))

        for y in starts(h):
            for x in starts(w):
                tile = img[y:min(y + side, h), x:min(x + side, w)]
                th, tw = tile.shape[:2]
                try:
                    hits = self.detect(tile, score_thresh=score_thresh, iou_thresh=iou_thresh)
                except Exception:
                    # Optional detail recovery must not discard a successful full pass.
                    return baseline
                for hit in hits:
                    box = np.asarray(hit['bbox'], dtype=float)
                    if box.shape != (4,) or not np.isfinite(box).all():
                        continue
                    # A neighbouring window/full view handles faces cut by this edge.
                    if ((x > 0 and box[0] <= 2) or (y > 0 and box[1] <= 2)
                            or (x + tw < w and box[2] >= tw - 2)
                            or (y + th < h and box[3] >= th - 2)):
                        continue
                    box += [x, y, x, y]
                    found.append(dict(hit, bbox=box.tolist()))
        kept = []
        for hit in sorted(found, key=lambda item: -item['score']):
            box = np.asarray(hit['bbox'], dtype=float)
            area = max(0, box[2] - box[0]) * max(0, box[3] - box[1])
            duplicate = False
            for other in kept:
                b = np.asarray(other['bbox'], dtype=float)
                intersection = np.maximum(0, np.minimum(box[2:], b[2:]) - np.maximum(box[:2], b[:2])).prod()
                other_area = (b[2] - b[0]) * (b[3] - b[1])
                union = area + other_area - intersection
                if union > 0 and intersection / union >= iou_thresh:
                    duplicate = True
                    break
            if not duplicate:
                kept.append(hit)
        return kept

    def detect_with_rotation(
        self,
        img: np.ndarray,
        score_thresh: float = DEFAULT_CONF,
        iou_thresh: float = DEFAULT_IOU,
        *,
        multiscale: bool = False,
    ) -> List[Dict[str, Any]]:
        """Detect anime faces upright first; if 0 hits are found, try 90°/270°/180° for lying/tilted characters."""
        hits = (
            self.detect_multiscale(img, score_thresh=score_thresh, iou_thresh=iou_thresh)
            if multiscale
            else self.detect(img, score_thresh=score_thresh, iou_thresh=iou_thresh)
        )
        if hits:
            return hits
        orig_h, orig_w = img.shape[:2]
        rot_codes = (
            (90, cv2.ROTATE_90_CLOCKWISE),
            (270, cv2.ROTATE_90_COUNTERCLOCKWISE),
            (180, cv2.ROTATE_180),
        )
        for angle, code in rot_codes:
            rot_img = cv2.rotate(img, code)
            rot_hits = self.detect(rot_img, score_thresh=score_thresh, iou_thresh=iou_thresh)
            if not rot_hits:
                continue
            mapped = []
            for h in rot_hits:
                x1, y1, x2, y2 = [float(v) for v in h["bbox"]]
                corners = np.array([[x1, y1], [x2, y1], [x2, y2], [x1, y2]], dtype=np.float32)
                rx, ry = corners[:, 0].copy(), corners[:, 1].copy()
                if angle == 90:
                    ux, uy = ry, (orig_h - 1.0) - rx
                elif angle == 180:
                    ux, uy = (orig_w - 1.0) - rx, (orig_h - 1.0) - ry
                else:  # 270
                    ux, uy = (orig_w - 1.0) - ry, rx
                bx1 = float(np.clip(ux.min(), 0.0, orig_w))
                by1 = float(np.clip(uy.min(), 0.0, orig_h))
                bx2 = float(np.clip(ux.max(), 0.0, orig_w))
                by2 = float(np.clip(uy.max(), 0.0, orig_h))
                if bx2 > bx1 and by2 > by1:
                    mapped.append({
                        "bbox": [round(bx1, 1), round(by1, 1), round(bx2, 1), round(by2, 1)],
                        "score": h["score"],
                    })
            if mapped:
                return mapped
        return []


class AnimeHeadDetector(AnimeFaceDetector):
    """YOLOv8 anime/cartoon/3D head detector fallback (deepghs/imgutils-models head_detect_best_s.onnx).

    Catches side-profiles, turned heads, western cartoons, and 3D characters that face-only
    detectors miss. Bounded to 512 MB VRAM via safe_onnx_providers.
    """

    def __init__(self, model_path: str):
        super().__init__(model_path, mem_limit_mb=512)

    def recover_missing_faces(
        self,
        img: np.ndarray,
        existing_faces: List[Dict[str, Any]],
        bodies=(),
        *,
        score_thresh: float = 0.45,
        iou_thresh: float = DEFAULT_IOU,
    ) -> List[Dict[str, Any]]:
        """Return head detections that do not overlap any face in `existing_faces`."""
        heads = self.detect_with_rotation(img, score_thresh=score_thresh, iou_thresh=iou_thresh, multiscale=False)
        if not heads:
            return []
        recovered: List[Dict[str, Any]] = []
        existing_boxes = [np.asarray(f["bbox"], dtype=np.float32) for f in existing_faces]
        for h in heads:
            hb = np.asarray(h["bbox"], dtype=np.float32)
            ha = max(0.0, float(hb[2] - hb[0])) * max(0.0, float(hb[3] - hb[1]))
            if ha <= 0:
                continue
            overlaps = False
            for eb in existing_boxes:
                iw = max(0.0, float(min(hb[2], eb[2]) - max(hb[0], eb[0])))
                ih = max(0.0, float(min(hb[3], eb[3]) - max(hb[1], eb[1])))
                inter = iw * ih
                ea = max(0.0, float(eb[2] - eb[0])) * max(0.0, float(eb[3] - eb[1]))
                if inter > 0 and (inter / max(ha + ea - inter, 1e-6) >= 0.25 or inter / max(min(ha, ea), 1e-6) >= 0.50):
                    overlaps = True
                    break
            if not overlaps:
                recovered.append(h)
                existing_boxes.append(hb)
        return recovered
