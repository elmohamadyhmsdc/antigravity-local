"""Whole-person descriptors for comparing human detections across files."""
import base64
from pathlib import Path

import cv2
import numpy as np


MODEL = Path(__file__).resolve().parent / "models" / "reid" / "osnet_x1_0.onnx"
MEAN = np.array([.485, .456, .406], np.float32)
STD = np.array([.229, .224, .225], np.float32)


def _bare_skin_share(crop_bgr: np.ndarray) -> float:
    """Fraction of YCrCb bare-skin pixels in the central torso/body crop."""
    ch, cw = crop_bgr.shape[:2]
    if ch < 8 or cw < 8:
        return 0.0
    y0, y1 = int(ch * 0.15), max(int(ch * 0.85), int(ch * 0.15) + 1)
    x0, x1 = int(cw * 0.20), max(int(cw * 0.80), int(cw * 0.20) + 1)
    center = crop_bgr[y0:y1, x0:x1]
    if center.size == 0:
        return 0.0
    ycrcb = cv2.cvtColor(center, cv2.COLOR_BGR2YCrCb)
    mask = cv2.inRange(ycrcb, (0, 133, 77), (255, 173, 127))
    return float(np.count_nonzero(mask)) / float(mask.size)


class BodyReid:
    def __init__(self):
        import onnxruntime as ort
        options = ort.SessionOptions()
        options.intra_op_num_threads = 4
        self.session = ort.InferenceSession(str(MODEL), sess_options=options, providers=["CPUExecutionProvider"])
        self.input_name = self.session.get_inputs()[0].name

    def describe(self, image, bodies, exposed_body_indices=None):
        height, width = image.shape[:2]
        boxes = np.asarray([b.bbox[:4] for b in bodies], dtype=np.float32)
        result = [None] * len(boxes)
        exposed = set(exposed_body_indices) if exposed_body_indices else set()
        indices, crops = [], []
        for i, box in enumerate(boxes):
            if i in exposed or not np.isfinite(box).all() or not bodies[i].score >= .55:
                continue
            x, y, right, bottom = np.clip(box, 0, [width, height, width, height]).astype(int)
            w, h = right - x, bottom - y
            if w < 28 or h < 80 or h < 1.25 * w:
                continue
            # An overlapping neighbour can dominate the cropped descriptor.
            overlap = np.maximum(0, np.minimum(boxes[:, 2:], [right, bottom])
                                 - np.maximum(boxes[:, :2], [x, y])).prod(axis=1)
            overlap[i] = 0
            if np.any(overlap > .30 * w * h):
                continue
            crop_bgr = image[y:bottom, x:right]
            if _bare_skin_share(crop_bgr) >= 0.45:
                continue
            rgb = cv2.resize(crop_bgr, (128, 256))[:, :, ::-1]
            crops.append(((rgb.astype(np.float32) / 255.0 - MEAN) / STD).transpose(2, 0, 1))
            indices.append(i)
            if len(crops) == 16:
                self._encode(crops, indices, result)
                crops, indices = [], []
        if crops:
            self._encode(crops, indices, result)
        return result

    def _encode(self, crops, indices, result):
        vectors = self.session.run(None, {self.input_name: np.stack(crops)})[0]
        for i, v in zip(indices, vectors):
            peak = np.abs(v).max()
            if v.shape == (512,) and np.isfinite(v).all() and peak > 0:
                packed = np.rint(v / peak * 127).astype(np.int8)
                result[i] = base64.b64encode(packed.tobytes()).decode("ascii")
