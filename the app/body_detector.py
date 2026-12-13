"""
Person (body) detection + body keypoints for the gallery, on onnxruntime only.

- Detector: YOLOX-m trained on COCO + Human-Art (OpenMMLab rtmposev1 ONNX SDK
  export, NMS built in). Input 640x640 letterboxed raw BGR, pad 114.
- Keypoints: RTMPose-m body7, 17 COCO keypoints via SimCC. Input 256x192 RGB,
  ImageNet mean/std, bbox padded 1.25x. The keypoints let person_linking tie a
  face to the right body in crowded photos (nose/eyes/ears land inside the face
  box) and pick torso/leg regions for the outfit descriptor.

Both models are fetched automatically on first use (~145 MB total) into
models/body/. `venv` has CPU-only torch, so this deliberately avoids torch.
"""

import os
import time
import zipfile
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, List, Optional, Tuple

import cv2
import numpy as np

MODELS_DIR = Path(__file__).parent / "models" / "body"
YOLO_SEG_FILE = "yolo11l-seg.onnx"
RTMPOSE_L_FILE = "rtmpose_l_body7.onnx"

_SDK = "https://download.openmmlab.com/mmpose/v1/projects/rtmposev1/onnx_sdk/"
MODEL_SPECS = {
    "person": {
        "file": "yolox_m_humanart.onnx",
        "url": _SDK + "yolox_m_8xb8-300e_humanart-c2c7a14a.zip",
        "zip_size": 94223081,
        "onnx_size": 101400344,
    },
    "pose": {
        "file": "rtmpose_m_body7.onnx",
        "url": _SDK + "rtmpose-m_simcc-body7_pt-body7_420e-256x192-e48f03d0_20230504.zip",
        "zip_size": 50799818,
        "onnx_size": 54330655,
    },
}

KPT_NAMES = ("nose", "l_eye", "r_eye", "l_ear", "r_ear", "l_shoulder", "r_shoulder",
             "l_elbow", "r_elbow", "l_wrist", "r_wrist", "l_hip", "r_hip",
             "l_knee", "r_knee", "l_ankle", "r_ankle")


def _download(url: str, dest: Path, expected_size: int, log: Callable[[str], None]) -> None:
    part = dest.with_name(dest.name + ".part")
    with urllib.request.urlopen(url, timeout=30) as resp, open(part, "wb") as out:
        total = int(resp.headers.get("Content-Length") or expected_size)
        done, next_report = 0, 0.1
        while True:
            chunk = resp.read(1 << 20)
            if not chunk:
                break
            out.write(chunk)
            done += len(chunk)
            if total and done / total >= next_report:
                log(f"[body models] {dest.name}: {done / 1e6:.0f}/{total / 1e6:.0f} MB")
                next_report += 0.1
    if part.stat().st_size != expected_size:
        size = part.stat().st_size
        part.unlink(missing_ok=True)
        raise IOError(f"{dest.name}: got {size} bytes, expected {expected_size}")
    os.replace(part, dest)


def ensure_model(key: str, log: Callable[[str], None] = print, models_dir: Path = None) -> Path:
    """Path to a ready ONNX file, downloading + unzipping it if needed.
    Downloads go through a .part file with a size check and one retry."""
    spec = MODEL_SPECS[key]
    models_dir = Path(models_dir or MODELS_DIR)
    target = models_dir / spec["file"]
    if target.exists() and target.stat().st_size == spec["onnx_size"]:
        return target
    models_dir.mkdir(parents=True, exist_ok=True)
    zip_path = models_dir / (Path(spec["file"]).stem + ".zip")
    last_err = None
    for attempt in (1, 2):
        try:
            if not (zip_path.exists() and zip_path.stat().st_size == spec["zip_size"]):
                log(f"[body models] downloading {spec['file']} ({spec['zip_size'] / 1e6:.0f} MB, attempt {attempt})")
                _download(spec["url"], zip_path, spec["zip_size"], log)
            with zipfile.ZipFile(zip_path) as zf:
                member = next(n for n in zf.namelist() if n.endswith("end2end.onnx"))
                part = target.with_name(target.name + ".part")
                with zf.open(member) as src, open(part, "wb") as out:
                    while True:
                        chunk = src.read(1 << 20)
                        if not chunk:
                            break
                        out.write(chunk)
            if part.stat().st_size != spec["onnx_size"]:
                part.unlink(missing_ok=True)
                raise IOError(f"{spec['file']}: unexpected size after unzip")
            os.replace(part, target)
            zip_path.unlink(missing_ok=True)
            log(f"[body models] ready: {target}")
            return target
        except Exception as e:  # network hiccup or truncated zip: start clean once more
            last_err = e
            zip_path.unlink(missing_ok=True)
            time.sleep(1)
    raise RuntimeError(f"Could not fetch body model '{key}': {last_err}")


def default_providers() -> list:
    from onnx_providers import safe_onnx_providers

    return safe_onnx_providers(mem_limit_mb=1024)


def _session(path: Path, providers):
    import onnxruntime as ort
    from onnx_providers import safe_session_options

    so = safe_session_options()
    try:
        return ort.InferenceSession(str(path), sess_options=so, providers=providers)
    except Exception:
        # A full GPU (e.g. a LoRA training job) shouldn't stop the gallery scan
        return ort.InferenceSession(str(path), sess_options=so, providers=["CPUExecutionProvider"])


@dataclass
class Body:
    bbox: np.ndarray                               # x1, y1, x2, y2 (float, image pixels)
    score: float
    kpts: Optional[np.ndarray] = None              # (17, 2)
    kpt_scores: Optional[np.ndarray] = None        # (17,)
    mask: Optional[np.ndarray] = None              # optional uint8 (bh, bw) binary mask inside integer bbox
    mask_origin: Optional[Tuple[int, int]] = None  # (x1, y1) pixel origin of `mask`


def is_plausible_human_body(
    body: Body,
    img_shape,
    *,
    has_face: bool = False,
    has_exposed_region: bool = False,
    is_forced: bool = False,
) -> bool:
    """Anatomical verification gate rejecting pillow/bedsheet/furniture false positives."""
    if is_forced or has_face or has_exposed_region:
        return True
    x1, y1, x2, y2 = [float(v) for v in body.bbox[:4]]
    bw, bh = x2 - x1, y2 - y1
    if bw < 24.0 or bh < 32.0:
        return False
    if body.kpts is None or body.kpt_scores is None:
        return float(body.score) >= 0.72
    kpts = np.asarray(body.kpts, dtype=np.float32)
    scores = np.asarray(body.kpt_scores, dtype=np.float32)
    if kpts.ndim != 2 or kpts.shape[0] < 17 or scores.shape[0] < 17:
        return float(body.score) >= 0.72
    mx, my = bw * 0.10, bh * 0.10
    in_box = (
        (kpts[:, 0] >= x1 - mx)
        & (kpts[:, 0] <= x2 + mx)
        & (kpts[:, 1] >= y1 - my)
        & (kpts[:, 1] <= y2 + my)
    )
    vis = (scores >= 0.45) & in_box
    vis_count = int(vis.sum())
    if vis_count < 3:
        return False
    pts = kpts[vis]
    kw = float(pts[:, 0].max() - pts[:, 0].min())
    kh = float(pts[:, 1].max() - pts[:, 1].min())
    if max(kw, kh) < 0.12 * max(bw, bh):
        return False
    has_torso_pair = bool(
        (vis[5] and vis[6])
        or (vis[11] and vis[12])
        or ((vis[5] or vis[6]) and (vis[11] or vis[12]))
    )
    if float(body.score) < 0.60 and vis_count < 5 and not has_torso_pair:
        return False
    return True


def _area(box) -> float:
    return max(float(box[2] - box[0]), 0.0) * max(float(box[3] - box[1]), 0.0)


def tile_windows(w: int, h: int, size: int, overlap: float = 0.25):
    """(x0, y0, width, height) windows of about `size` px that cover a w x h picture, neighbours overlapping."""
    def starts(length):
        if length <= size:
            return [0]
        stride = max(1, int(size * (1.0 - overlap)))
        xs = list(range(0, length - size, stride)) + [length - size]
        return sorted(set(xs))
    return [(x, y, min(size, w - x), min(size, h - y)) for y in starts(h) for x in starts(w)]


def _mask_containment(
    mask_a: Optional[np.ndarray],
    orig_a: Optional[Tuple[int, int]],
    mask_b: Optional[np.ndarray],
    orig_b: Optional[Tuple[int, int]],
) -> Optional[float]:
    """Fraction of `mask_a`'s foreground pixels that also belong to `mask_b`, or None if unavailable."""
    if mask_a is None or orig_a is None or mask_b is None or orig_b is None:
        return None
    ah, aw = mask_a.shape[:2]
    bh, bw = mask_b.shape[:2]
    if ah <= 0 or aw <= 0 or bh <= 0 or bw <= 0:
        return None
    a_area = int(np.count_nonzero(mask_a))
    if a_area <= 0:
        return None
    ax1, ay1 = int(orig_a[0]), int(orig_a[1])
    bx1, by1 = int(orig_b[0]), int(orig_b[1])
    ix1, iy1 = max(ax1, bx1), max(ay1, by1)
    ix2, iy2 = min(ax1 + aw, bx1 + bw), min(ay1 + ah, by1 + bh)
    if ix2 <= ix1 or iy2 <= iy1:
        return 0.0
    sub_a = mask_a[iy1 - ay1:iy2 - ay1, ix1 - ax1:ix2 - ax1] > 0
    sub_b = mask_b[iy1 - by1:iy2 - by1, ix1 - bx1:ix2 - bx1] > 0
    return float(np.count_nonzero(sub_a & sub_b)) / float(a_area)


def _merge_person_indices(
    dets: np.ndarray,
    iou_thr: float = 0.5,
    contain_thr: float = 0.85,
    masks: Optional[List[Tuple[Optional[np.ndarray], Optional[Tuple[int, int]]]]] = None,
) -> List[int]:
    if len(dets) == 0:
        return []
    if len(dets) == 1:
        return [0]
    order = np.argsort(-dets[:, 4])
    keep: List[int] = []
    for idx in order:
        i = int(idx)
        x1, y1, x2, y2 = dets[i, :4]
        area = max(x2 - x1, 1e-6) * max(y2 - y1, 1e-6)
        dup = False
        for j in keep:
            a1, b1, a2, b2 = dets[j, :4]
            iw, ih = min(x2, a2) - max(x1, a1), min(y2, b2) - max(y1, b1)
            if iw <= 0 or ih <= 0:
                continue
            inter = iw * ih
            other = max(a2 - a1, 1e-6) * max(b2 - b1, 1e-6)
            iou = inter / (area + other - inter)
            if iou >= iou_thr:
                dup = True
                break
            if inter / area >= contain_thr:
                # If per-person instance masks exist and disagree (< 50% foreground overlap),
                # this is a distinct foreground person sitting inside a wider background box.
                if masks is not None and i < len(masks) and j < len(masks):
                    mc = _mask_containment(masks[i][0], masks[i][1], masks[j][0], masks[j][1])
                    if mc is not None and mc < 0.50:
                        continue
                dup = True
                break
        if not dup:
            keep.append(i)
    return keep


def merge_person_boxes(dets: np.ndarray, iou_thr: float = 0.5, contain_thr: float = 0.85) -> np.ndarray:
    """NMS over (N, 5) boxes found at different scales. Besides IoU, a box that sits (almost) entirely inside a
    stronger one is dropped too: it is the same person's torso or legs seen by a window that cut them off."""
    if len(dets) < 2:
        return dets
    return dets[_merge_person_indices(dets, iou_thr=iou_thr, contain_thr=contain_thr)]


class PersonDetector:
    SIZE = 640

    def __init__(self, model_path: Path, providers=None):
        self.session = _session(model_path, providers or default_providers())
        self.input_name = self.session.get_inputs()[0].name

    def detect(self, img_bgr: np.ndarray, score_thr: float = 0.5, min_height: int = 48) -> np.ndarray:
        """(N, 5) array of x1, y1, x2, y2, score. One 640 x 640 look at the whole picture."""
        dets = self._raw(img_bgr, score_thr)
        dets = dets[(dets[:, 3] - dets[:, 1]) >= min_height]
        return dets[np.argsort(-dets[:, 4])]

    def _raw(self, img_bgr: np.ndarray, score_thr: float) -> np.ndarray:
        h, w = img_bgr.shape[:2]
        ratio = min(self.SIZE / h, self.SIZE / w)
        nh, nw = max(1, int(round(h * ratio))), max(1, int(round(w * ratio)))
        padded = np.full((self.SIZE, self.SIZE, 3), 114, dtype=np.uint8)
        padded[:nh, :nw] = cv2.resize(img_bgr, (nw, nh), interpolation=cv2.INTER_LINEAR)
        blob = padded.transpose(2, 0, 1)[None].astype(np.float32)
        dets, labels = self.session.run(None, {self.input_name: blob})
        dets, labels = dets[0], labels[0]
        keep = (labels == 0) & (dets[:, 4] >= score_thr)
        dets = dets[keep].copy()
        if not len(dets):
            return np.zeros((0, 5), dtype=np.float32)
        dets[:, :4] /= ratio
        dets[:, [0, 2]] = dets[:, [0, 2]].clip(0, w)
        dets[:, [1, 3]] = dets[:, [1, 3]].clip(0, h)
        return dets

    def detect_multiscale(self, img_bgr: np.ndarray, score_thr: float = 0.5, min_height: int = 48,
                          tiles=(1024, 640), overlap: float = 0.25, tile_thr: Optional[float] = None) -> np.ndarray:
        """Like detect(), plus overlapping zoomed-in windows, so people who are small in a big photo are seen.

        A phone photo is shrunk to 640 px for the detector: a 120 px person in a 2560 px picture ends up 30 px
        tall, below what the network resolves. Each window is letterboxed to 640 on its own, which is 2.5x (a
        1024 window) or 4x (a 640 window) larger for the people inside it. Windows are only used when the
        picture is bigger than the window, a person cut by a window's inner edge is dropped (the neighbouring
        window or the full view holds the whole person), and everything is merged by NMS, so a person seen at
        several scales is one box.
        """
        h, w = img_bgr.shape[:2]
        tile_thr = score_thr if tile_thr is None else tile_thr
        found = [self._raw(img_bgr, score_thr)]
        for size in tiles:
            if max(h, w) <= size * 1.15:
                continue
            for x0, y0, tw, th in tile_windows(w, h, size, overlap):
                part = self._raw(img_bgr[y0:y0 + th, x0:x0 + tw], tile_thr)
                if not len(part):
                    continue
                edge = 3.0
                cut = ((part[:, 0] <= edge) & (x0 > 0)) | ((part[:, 2] >= tw - edge) & (x0 + tw < w)) | \
                      ((part[:, 1] <= edge) & (y0 > 0)) | ((part[:, 3] >= th - edge) & (y0 + th < h))
                part = part[~cut].copy()
                part[:, [0, 2]] += x0
                part[:, [1, 3]] += y0
                found.append(part)
        dets = merge_person_boxes(np.concatenate(found, 0) if found else np.zeros((0, 5), np.float32))
        dets = dets[(dets[:, 3] - dets[:, 1]) >= min_height]
        return dets[np.argsort(-dets[:, 4])]


class YoloSegPersonDetector:
    """Ultralytics YOLO11l-seg / YOLOv8-seg ONNX person detector + per-person instance masks."""

    SIZE = 640
    NUM_MASKS = 32

    def __init__(self, model_path: Path, providers=None):
        self.session = _session(model_path, providers or default_providers())
        self.input_name = self.session.get_inputs()[0].name

    def _raw_with_masks(
        self,
        img_bgr: np.ndarray,
        score_thr: float,
        nms_iou: float = 0.50,
    ) -> Tuple[np.ndarray, List[Tuple[Optional[np.ndarray], Optional[Tuple[int, int]]]]]:
        h, w = img_bgr.shape[:2]
        ratio = min(self.SIZE / h, self.SIZE / w)
        nh, nw = max(1, int(round(h * ratio))), max(1, int(round(w * ratio)))
        padded = np.full((self.SIZE, self.SIZE, 3), 114, dtype=np.uint8)
        padded[:nh, :nw] = cv2.resize(img_bgr, (nw, nh), interpolation=cv2.INTER_LINEAR)
        rgb = cv2.cvtColor(padded, cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0
        blob = rgb.transpose(2, 0, 1)[None]
        out0, out1 = self.session.run(None, {self.input_name: blob})[:2]
        preds = out0[0]
        if preds.shape[0] > preds.shape[1] and preds.shape[1] >= 4 + 1 + self.NUM_MASKS:
            preds = preds.T  # normalize to (4 + nc + 32, num_anchors)
        protos = out1[0]  # (32, mh, mw)
        person_scores = preds[4, :]
        keep_idx = np.where(person_scores >= score_thr)[0]
        if not len(keep_idx):
            return np.zeros((0, 5), dtype=np.float32), []

        cx = preds[0, keep_idx]
        cy = preds[1, keep_idx]
        bw = preds[2, keep_idx]
        bh = preds[3, keep_idx]
        x1 = (cx - bw / 2.0) / ratio
        y1 = (cy - bh / 2.0) / ratio
        x2 = (cx + bw / 2.0) / ratio
        y2 = (cy + bh / 2.0) / ratio
        scores = person_scores[keep_idx].astype(np.float32)
        coeffs = preds[-self.NUM_MASKS:, keep_idx].T  # (K, 32)

        boxes_xywh = [
            [float(x1[i]), float(y1[i]), float(max(x2[i] - x1[i], 1.0)), float(max(y2[i] - y1[i], 1.0))]
            for i in range(len(keep_idx))
        ]
        nms = cv2.dnn.NMSBoxes(boxes_xywh, scores.tolist(), score_thr, nms_iou)
        if len(nms) == 0:
            return np.zeros((0, 5), dtype=np.float32), []
        kept = [int(i) for i in np.asarray(nms).reshape(-1)]

        mh, mw = protos.shape[1], protos.shape[2]
        proto_flat = protos.reshape(self.NUM_MASKS, -1)
        valid_mh = max(1, int(round(nh * mh / self.SIZE)))
        valid_mw = max(1, int(round(nw * mw / self.SIZE)))

        dets = []
        masks: List[Tuple[Optional[np.ndarray], Optional[Tuple[int, int]]]] = []
        for k in kept:
            bx1 = float(np.clip(x1[k], 0, w))
            by1 = float(np.clip(y1[k], 0, h))
            bx2 = float(np.clip(x2[k], 0, w))
            by2 = float(np.clip(y2[k], 0, h))
            dets.append([bx1, by1, bx2, by2, float(scores[k])])

            ix1, iy1 = int(np.floor(bx1)), int(np.floor(by1))
            ix2, iy2 = int(np.ceil(bx2)), int(np.ceil(by2))
            if ix2 <= ix1 or iy2 <= iy1:
                masks.append((None, None))
                continue
            raw_m = coeffs[k] @ proto_flat
            raw_m = 1.0 / (1.0 + np.exp(-np.clip(raw_m, -30.0, 30.0)))
            m_proto = raw_m.reshape(mh, mw)[:valid_mh, :valid_mw]
            # Map bbox to valid proto coordinates and resize tightly to (iy2-iy1, ix2-ix1)
            px1 = int(np.clip(np.floor(bx1 * valid_mw / max(w, 1)), 0, valid_mw - 1))
            py1 = int(np.clip(np.floor(by1 * valid_mh / max(h, 1)), 0, valid_mh - 1))
            px2 = int(np.clip(np.ceil(bx2 * valid_mw / max(w, 1)), px1 + 1, valid_mw))
            py2 = int(np.clip(np.ceil(by2 * valid_mh / max(h, 1)), py1 + 1, valid_mh))
            crop_m = cv2.resize(
                m_proto[py1:py2, px1:px2].astype(np.float32),
                (ix2 - ix1, iy2 - iy1),
                interpolation=cv2.INTER_LINEAR,
            )
            bin_m = (crop_m >= 0.50).astype(np.uint8)
            masks.append((bin_m, (ix1, iy1)))

        return np.asarray(dets, dtype=np.float32), masks

    def detect_with_masks(
        self,
        img_bgr: np.ndarray,
        score_thr: float = 0.5,
        min_height: int = 48,
    ) -> Tuple[np.ndarray, List[Tuple[Optional[np.ndarray], Optional[Tuple[int, int]]]]]:
        dets, masks = self._raw_with_masks(img_bgr, score_thr)
        if not len(dets):
            return dets, []
        keep = [i for i in range(len(dets)) if (dets[i, 3] - dets[i, 1]) >= min_height]
        keep.sort(key=lambda i: -float(dets[i, 4]))
        return dets[keep], [masks[i] for i in keep]

    def detect_multiscale_with_masks(
        self,
        img_bgr: np.ndarray,
        score_thr: float = 0.5,
        min_height: int = 48,
        tiles=(1024,),
        overlap: float = 0.25,
        tile_thr: Optional[float] = None,
    ) -> Tuple[np.ndarray, List[Tuple[Optional[np.ndarray], Optional[Tuple[int, int]]]]]:
        h, w = img_bgr.shape[:2]
        tile_thr = score_thr if tile_thr is None else tile_thr
        all_dets = []
        all_masks: List[Tuple[Optional[np.ndarray], Optional[Tuple[int, int]]]] = []
        base_dets, base_masks = self._raw_with_masks(img_bgr, score_thr)
        if len(base_dets):
            all_dets.append(base_dets)
            all_masks.extend(base_masks)
        for size in tiles:
            if max(h, w) <= size * 1.15:
                continue
            for x0, y0, tw, th in tile_windows(w, h, size, overlap):
                part, pmasks = self._raw_with_masks(img_bgr[y0:y0 + th, x0:x0 + tw], tile_thr)
                if not len(part):
                    continue
                edge = 3.0
                cut = (
                    ((part[:, 0] <= edge) & (x0 > 0))
                    | ((part[:, 2] >= tw - edge) & (x0 + tw < w))
                    | ((part[:, 1] <= edge) & (y0 > 0))
                    | ((part[:, 3] >= th - edge) & (y0 + th < h))
                )
                kept_local = np.where(~cut)[0]
                if not len(kept_local):
                    continue
                part = part[kept_local].copy()
                part[:, [0, 2]] += x0
                part[:, [1, 3]] += y0
                all_dets.append(part)
                for li in kept_local:
                    m, orig = pmasks[int(li)]
                    if m is not None and orig is not None:
                        all_masks.append((m, (orig[0] + x0, orig[1] + y0)))
                    else:
                        all_masks.append((None, None))
        if not all_dets:
            return np.zeros((0, 5), dtype=np.float32), []
        merged_dets = np.concatenate(all_dets, axis=0)
        keep_idx = _merge_person_indices(merged_dets, masks=all_masks)
        keep_idx = [i for i in keep_idx if (merged_dets[i, 3] - merged_dets[i, 1]) >= min_height]
        keep_idx.sort(key=lambda i: -float(merged_dets[i, 4]))
        return merged_dets[keep_idx], [all_masks[i] for i in keep_idx]


class PoseEstimator:
    W, H = 192, 256
    MEAN = np.array([123.675, 116.28, 103.53], dtype=np.float32)
    STD = np.array([58.395, 57.12, 57.375], dtype=np.float32)
    SIMCC_SPLIT = 2.0

    def __init__(self, model_path: Path, providers=None):
        self.session = _session(model_path, providers or default_providers())
        inp = self.session.get_inputs()[0]
        self.input_name = inp.name
        shape = getattr(inp, "shape", None) or ()
        if len(shape) >= 4 and isinstance(shape[2], int) and isinstance(shape[3], int):
            self.H = int(shape[2])
            self.W = int(shape[3])
        else:
            self.H = PoseEstimator.H
            self.W = PoseEstimator.W

    def _box_to_cs(self, box):
        x1, y1, x2, y2 = [float(v) for v in box[:4]]
        cx, cy = (x1 + x2) / 2, (y1 + y2) / 2
        bw, bh = max(x2 - x1, 1.0) * 1.25, max(y2 - y1, 1.0) * 1.25
        aspect = self.W / self.H
        if bw > bh * aspect:
            bh = bw / aspect
        else:
            bw = bh * aspect
        return cx, cy, bw, bh

    def estimate(self, img_bgr: np.ndarray, boxes: np.ndarray, batch: int = 16):
        """Keypoints (N, 17, 2) in image pixels and their scores (N, 17)."""
        if not len(boxes):
            return np.zeros((0, 17, 2), np.float32), np.zeros((0, 17), np.float32)
        rgb = cv2.cvtColor(img_bgr, cv2.COLOR_BGR2RGB)
        all_k, all_s = [], []
        for start in range(0, len(boxes), batch):
            metas, inputs = [], []
            for box in boxes[start:start + batch]:
                cx, cy, bw, bh = self._box_to_cs(box)
                s = self.W / bw
                m = np.array([[s, 0, -(cx - bw / 2) * s], [0, s, -(cy - bh / 2) * s]], dtype=np.float32)
                crop = cv2.warpAffine(rgb, m, (self.W, self.H), flags=cv2.INTER_LINEAR)
                inputs.append(((crop.astype(np.float32) - self.MEAN) / self.STD).transpose(2, 0, 1))
                metas.append((cx, cy, bw, bh))
            simcc_x, simcc_y = self.session.run(None, {self.input_name: np.stack(inputs)})
            xs = simcc_x.argmax(-1) / self.SIMCC_SPLIT
            ys = simcc_y.argmax(-1) / self.SIMCC_SPLIT
            scores = np.minimum(simcc_x.max(-1), simcc_y.max(-1))
            for i, (cx, cy, bw, bh) in enumerate(metas):
                k = np.stack([xs[i] / self.W * bw + cx - bw / 2,
                              ys[i] / self.H * bh + cy - bh / 2], axis=-1)
                all_k.append(k.astype(np.float32))
                all_s.append(scores[i].astype(np.float32))
        return np.stack(all_k), np.stack(all_s)


class BodyAnalyzer:
    """Lazy wrapper: models load (and download) on first analyze(). If anything
    fails, `available` turns False and `error` says why - callers keep scanning
    faces without bodies."""

    def __init__(self, use_pose: bool = True, providers=None, log: Callable[[str], None] = print,
                 models_dir: Path = None, allow_downloads: bool = True,
                 multiscale: bool = True, tiles=(1024,)):
        self.use_pose = use_pose
        # Big photos are also looked at in zoomed windows (see PersonDetector.detect_multiscale): in a 2560 px
        # picture the one-look detector misses every person under about a tenth of the frame's height.
        self.multiscale = multiscale
        self.tiles = tuple(tiles)
        self.providers = providers
        self.log = log
        self.models_dir = models_dir
        self.allow_downloads = allow_downloads
        self.detector: Optional[PersonDetector] = None
        self.seg_detector: Optional[YoloSegPersonDetector] = None
        self.pose: Optional[PoseEstimator] = None
        self.error: Optional[str] = None
        self._loaded = False

    def load(self) -> bool:
        if self._loaded:
            return self.detector is not None or self.seg_detector is not None
        self._loaded = True
        try:
            providers = self.providers or default_providers()
            models_root = Path(self.models_dir or MODELS_DIR)
            def model(key):
                if self.allow_downloads: return ensure_model(key, self.log, self.models_dir)
                spec = MODEL_SPECS[key]
                path = models_root / spec['file']
                if not path.is_file() or path.stat().st_size != spec['onnx_size']:
                    raise FileNotFoundError('Local body model is missing or incomplete: '+spec['file'])
                return path
            self.detector = PersonDetector(model("person"), providers)
            seg_path = models_root / YOLO_SEG_FILE
            if seg_path.is_file() and seg_path.stat().st_size > 20 * 1024 * 1024:
                try:
                    self.seg_detector = YoloSegPersonDetector(seg_path, providers)
                except Exception as seg_err:
                    self.log(f"[body models] optional YOLO11-seg disabled: {seg_err}")
                    self.seg_detector = None
            if self.use_pose:
                pose_l = models_root / RTMPOSE_L_FILE
                if pose_l.is_file() and pose_l.stat().st_size > 40 * 1024 * 1024:
                    pose_path = pose_l
                else:
                    pose_path = model("pose")
                self.pose = PoseEstimator(pose_path, providers)
        except Exception as e:
            self.error = str(e)
            self.detector = None
            self.seg_detector = None
            self.log(f"[body models] body detection disabled: {e}")
        return self.detector is not None or self.seg_detector is not None

    @property
    def available(self) -> bool:
        return self.load()

    def analyze(self, img_bgr: np.ndarray, score_thr: float = 0.5, *, prefer_seg: bool = True) -> List[Body]:
        if not self.load():
            return []
        if prefer_seg and self.seg_detector is not None:
            if self.multiscale:
                dets, masks = self.seg_detector.detect_multiscale_with_masks(
                    img_bgr, score_thr=score_thr, tiles=self.tiles
                )
            else:
                dets, masks = self.seg_detector.detect_with_masks(img_bgr, score_thr=score_thr)
            return self._with_pose(img_bgr, dets, masks=masks)
        if self.detector is None:
            return []
        if self.multiscale:
            dets = self.detector.detect_multiscale(img_bgr, score_thr=score_thr, tiles=self.tiles)
        else:
            dets = self.detector.detect(img_bgr, score_thr=score_thr)
        return self._with_pose(img_bgr, dets)

    def _with_pose(self, img_bgr: np.ndarray, dets: np.ndarray, masks=None) -> List[Body]:
        bodies = []
        for idx, d in enumerate(dets):
            m, orig = (masks[idx] if masks is not None and idx < len(masks) else (None, None))
            bodies.append(Body(bbox=d[:4].astype(np.float32), score=float(d[4]), mask=m, mask_origin=orig))
        if self.pose is not None and bodies:
            kpts, kscores = self.pose.estimate(img_bgr, dets[:, :4])
            for b, k, s in zip(bodies, kpts, kscores):
                b.kpts, b.kpt_scores = k, s
        return bodies

    def recover_for_faces(self, img_bgr: np.ndarray, face_boxes, bodies: List[Body], score_thr: float = 0.5,
                          max_faces: int = 8, *, prefer_seg: bool = True) -> List[Body]:
        """Look closely for the body of every face that has none yet; returns `bodies` plus what was found.

        A face with no body is usually a person who is small in the picture (the detector sees the whole
        photo at 640 px), partly hidden, or in a pose the whole-picture pass did not box. A window around the
        face (about 7 face-heights wide, 10 tall) is letterboxed on its own, so the person is several times
        larger than in the full view, and the box must hold that face (person_linking.face_body_score). A
        recovered box replaces an earlier body that overlaps it but belongs to no face.
        """
        import person_linking as pl
        if not self.load() or not len(face_boxes):
            return bodies
        h, w = img_bgr.shape[:2]
        taken = {fi for fi, _, _ in pl.associate_faces_bodies(face_boxes, bodies)} if bodies else set()
        todo = sorted((i for i in range(len(face_boxes)) if i not in taken),
                      key=lambda i: -(face_boxes[i][2] - face_boxes[i][0]) * (face_boxes[i][3] - face_boxes[i][1]))
        recovered, recovered_masks, claimed = [], [], []
        for i in todo[:max_faces]:
            fx1, fy1, fx2, fy2 = [float(v) for v in face_boxes[i][:4]]
            fh = max(fy2 - fy1, 1.0)
            if fh < 10 or fh > 0.25 * h:
                continue      # a speck, or a close-up whose body the whole-picture pass already saw
            cx = (fx1 + fx2) / 2
            wx1, wx2 = int(max(0, cx - 3.5 * fh)), int(min(w, cx + 3.5 * fh))
            wy1, wy2 = int(max(0, fy1 - 1.2 * fh)), int(min(h, fy1 + 8.8 * fh))
            if wx2 - wx1 < 32 or wy2 - wy1 < 32:
                continue
            crop_win = img_bgr[wy1:wy2, wx1:wx2]
            if prefer_seg and self.seg_detector is not None:
                raw, raw_masks = self.seg_detector._raw_with_masks(crop_win, min(score_thr, 0.4))
            elif self.detector is not None:
                raw = self.detector._raw(crop_win, min(score_thr, 0.4))
                raw_masks = [(None, None)] * len(raw)
            else:
                raw = np.zeros((0, 5), dtype=np.float32)
                raw_masks = []
            best = None
            for idx_d, d in enumerate(raw):
                box = np.array([d[0] + wx1, d[1] + wy1, d[2] + wx1, d[3] + wy1], np.float32)
                if box[3] - box[1] < 1.8 * fh:
                    continue
                fit = pl.face_body_score(face_boxes[i], box)
                if fit >= 0.35 and (best is None or fit * d[4] > best[0]):
                    m, orig = raw_masks[idx_d]
                    shifted_mask = (m, (orig[0] + wx1, orig[1] + wy1)) if (m is not None and orig is not None) else (None, None)
                    best = (fit * float(d[4]), box, float(d[4]), shifted_mask)
            if best is not None and not any(pl._inter(best[1], c) / max(_area(best[1]), 1.0) > 0.7 for c in claimed):
                claimed.append(best[1])
                recovered.append(np.array([*best[1], best[2]], np.float32))
                recovered_masks.append(best[3])
        if not recovered:
            return bodies
        # an earlier body the recovered one covers, which no face took, was the same person: replace it
        owned = {bi for _, bi, _ in pl.associate_faces_bodies(face_boxes, bodies)} if bodies else set()
        keep = [b for j, b in enumerate(bodies) if j in owned or not any(
            pl._inter(b.bbox, r[:4]) / max(_area(b.bbox), 1.0) > 0.7 or
            pl._inter(b.bbox, r[:4]) / max(_area(r[:4]), 1.0) > 0.7 for r in recovered)]
        return keep + self._with_pose(img_bgr, np.stack(recovered), masks=recovered_masks)
