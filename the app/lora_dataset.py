"""
Antigravity Local - LoRA dataset builder

Turns a person's saved face records into a face+body training set for
sd-scripts, reusing the app's existing face restoration and person
segmentation building blocks. Runs in the main venv (Python 3.13) —
no torch/diffusers dependency, only onnxruntime + cv2 + mediapipe,
all already installed there.
"""

import os
from pathlib import Path
from typing import Dict, Optional

import cv2
import numpy as np

from face_restore import FaceRestorer
from mask_utils import get_person_bbox

QUALITY_THRESHOLD = 0.6  # matches database.py / reface_engine_v3.py convention
DATASET_MODES = ("full", "face_only")
FACE_ONLY_SIZE = 512
FACE_ONLY_MARGIN = 1.6

IMAGE_EXTENSIONS = {".jpg", ".jpeg", ".png", ".bmp", ".webp"}
VIDEO_EXTENSIONS = {".mp4", ".mov", ".m4v", ".avi", ".mkv", ".webm", ".3gp", ".wmv"}

# A clip adds at most this many frames, at least this far apart, so one long video can't flood the
# dataset with near-identical shots of the same moment.
FRAMES_PER_VIDEO = 12
MIN_SECONDS_BETWEEN_FRAMES = 1.0
VIDEO_FRAMES_DIRNAME = "_frames"


def _is_image_source(source_path: str) -> bool:
    return Path(source_path).suffix.lower() in IMAGE_EXTENSIONS


def _is_video_source(source_path: str) -> bool:
    return Path(source_path).suffix.lower() in VIDEO_EXTENSIONS


def sample_video_frames(video_path: str, frames_dir: Path, max_frames: int = FRAMES_PER_VIDEO,
                        min_gap_seconds: float = MIN_SECONDS_BETWEEN_FRAMES) -> list:
    """Saves evenly spaced frames of a video as JPGs in frames_dir (emptied first) and returns their
    paths, so the photo pipeline — face detection, body crop, captioning — can treat them as photos.
    Returns [] for a video OpenCV can't open."""
    frames_dir = Path(frames_dir)
    frames_dir.mkdir(parents=True, exist_ok=True)
    for old in frames_dir.glob("*.jpg"):
        old.unlink()

    cap = cv2.VideoCapture(str(video_path))
    try:
        total = int(cap.get(cv2.CAP_PROP_FRAME_COUNT)) if cap.isOpened() else 0
        if total <= 0:
            return []
        fps = cap.get(cv2.CAP_PROP_FPS) or 30.0
        count = max(1, min(max_frames, int(total / fps / min_gap_seconds)))
        paths = []
        for k in range(count):
            cap.set(cv2.CAP_PROP_POS_FRAMES, int((k + 0.5) * total / count))
            ok, frame = cap.read()
            if not ok or frame is None:
                continue
            path = frames_dir / f"frame_{k:02d}.jpg"
            cv2.imwrite(str(path), frame, [cv2.IMWRITE_JPEG_QUALITY, 95])
            paths.append(str(path))
        return paths
    finally:
        cap.release()


def classify_shot_type(bbox, image_shape) -> str:
    """Classifies a bounding box [x1, y1, x2, y2] into a shot type based on its
    vertical height relative to the image height."""
    if bbox is None or not image_shape or image_shape[0] <= 0:
        return "close-up portrait"
    box_height = float(bbox[3] - bbox[1])
    img_height = float(image_shape[0])
    ratio = box_height / img_height
    if ratio >= 0.70:
        return "full length shot"
    elif ratio >= 0.35:
        return "upper body shot"
    else:
        return "close-up portrait"


_DEFAULT_RESTORER = object()


def crop_square_face(image_bgr: np.ndarray, bbox_xyxy=None, margin: float = FACE_ONLY_MARGIN,
                     output_size: int = FACE_ONLY_SIZE) -> Optional[np.ndarray]:
    """Return a square (output_size x output_size) face crop with `margin` around `bbox_xyxy`."""
    if image_bgr is None or image_bgr.size == 0:
        return None
    h, w = image_bgr.shape[:2]
    if bbox_xyxy is None:
        side = min(h, w)
        if side <= 0:
            return None
        cx, cy = w * 0.5, h * 0.5
        target_side = int(side)
    else:
        x1, y1, x2, y2 = [float(v) for v in bbox_xyxy[:4]]
        bw, bh = x2 - x1, y2 - y1
        if bw <= 0 or bh <= 0:
            return None
        target_side = max(16, int(round(max(bw, bh) * float(margin))))
        cx, cy = (x1 + x2) * 0.5, (y1 + y2) * 0.5
    ix0 = int(round(cx - target_side * 0.5))
    iy0 = int(round(cy - target_side * 0.5))
    ix1 = ix0 + target_side
    iy1 = iy0 + target_side
    rx0, ry0 = max(0, ix0), max(0, iy0)
    rx1, ry1 = min(w, ix1), min(h, iy1)
    if rx1 <= rx0 or ry1 <= ry0:
        return None
    patch = image_bgr[ry0:ry1, rx0:rx1]
    pl, pt = rx0 - ix0, ry0 - iy0
    pr, pb = ix1 - rx1, iy1 - ry1
    if pl > 0 or pt > 0 or pr > 0 or pb > 0:
        patch = cv2.copyMakeBorder(patch, pt, pb, pl, pr, cv2.BORDER_REPLICATE)
    interp = cv2.INTER_AREA if patch.shape[0] > output_size else cv2.INTER_LANCZOS4
    return cv2.resize(patch, (output_size, output_size), interpolation=interp)


def extract_face_and_body_crop(face_record: Dict, face_app, restorer=_DEFAULT_RESTORER,
                               *, dataset_mode: str = "full") -> Dict:
    """
    Given one face record (as stored in database.py's faces.json) and an
    insightface FaceAnalysis instance, return:
        {
            "face_crop": np.ndarray (BGR) or None,
            "body_crop": np.ndarray (BGR) or None,
            "skipped_body": bool,   # True if no body crop could be produced
            "restored": bool,       # True if CodeFormer restoration ran
            "face_shot_type": str,  # Shot type description for face crop
            "body_shot_type": str or None, # Shot type description for body crop
        }

    Video-sourced faces (source_path is a video file) always skip the body
    crop: face_miner.py tracks a frame_number during mining, but
    database.py's add_face() never persists it, so the exact source frame
    cannot be re-seeked after the fact. Falls back to the already-saved
    face-only crop (image_path) in that case, and whenever the source image
    is missing or unreadable.
    """
    if dataset_mode not in DATASET_MODES:
        raise ValueError(f"Unsupported dataset_mode: {dataset_mode!r}")
    face_only = dataset_mode == "face_only"

    if face_record.get('identity_kind') == 'character':
        image = cv2.imread(face_record.get('source_path', ''))
        result = {
            "face_crop": None,
            "body_crop": None,
            "skipped_body": True,
            "restored": False,
            "face_shot_type": "close-up portrait",
            "body_shot_type": None,
        }
        if image is None:
            return result
        h, w = image.shape[:2]
        def crop(box):
            if box is None:
                return None
            x1, y1, x2, y2 = [int(v) for v in box]
            x1, x2 = max(0, x1), min(w, x2)
            y1, y2 = max(0, y1), min(h, y2)
            return image[y1:y2, x1:x2].copy() if x2 > x1 and y2 > y1 else None
        if face_only:
            result['face_crop'] = crop_square_face(image, face_record.get('portrait_bbox')) if face_record.get('portrait_bbox') is not None else None
            return result
        result['face_crop'] = crop(face_record.get('portrait_bbox'))
        result['body_crop'] = crop(face_record.get('body_bbox'))
        result['skipped_body'] = result['body_crop'] is None
        if result['body_crop'] is not None and face_record.get('body_bbox'):
            result['body_shot_type'] = classify_shot_type(face_record['body_bbox'], (h, w))
        return result

    if restorer is _DEFAULT_RESTORER:
        restorer = None if face_only else FaceRestorer(model_name="codeformer", weight=0.5)

    source_path = face_record.get("source_path", "")
    quality_score = float(face_record.get("quality_score", 0.0))
    result = {
        "face_crop": None,
        "body_crop": None,
        "skipped_body": True,
        "restored": False,
        "face_shot_type": "close-up portrait",
        "body_shot_type": None,
    }

    view = face_record.get('training_view')
    if face_only and view in ('body', 'confirmed_body'):
        return result

    source_image = None
    if source_path and _is_image_source(source_path) and os.path.exists(source_path):
        source_image = cv2.imread(source_path)

    if source_image is None:
        # Fall back to the already-saved face crop; no body crop possible.
        saved_crop_path = face_record.get("image_path")
        if saved_crop_path and os.path.exists(saved_crop_path):
            face_crop = cv2.imread(saved_crop_path)
        else:
            face_crop = None
        if face_only and face_crop is not None:
            face_crop = crop_square_face(face_crop, None)
        if face_crop is not None and restorer is not None and quality_score < QUALITY_THRESHOLD:
            face_crop = restorer.enhance(face_crop)
            result["restored"] = restorer.available
        result["face_crop"] = face_crop
        return result

    h, w = source_image.shape[:2]
    if view in ('body', 'confirmed_body'):
        result.update(body_crop=source_image, skipped_body=False,
                      body_shot_type=face_record.get('body_shot_type', 'body shot'))
        return result
    bx, by = int(face_record.get("bbox_x") or 0), int(face_record.get("bbox_y") or 0)
    bw, bh = int(face_record.get("bbox_width") or 0), int(face_record.get("bbox_height") or 0)
    x1, y1 = max(0, bx), max(0, by)
    x2, y2 = min(w, bx + bw), min(h, by + bh)

    if face_only:
        bbox = (bx, by, bx + bw, by + bh) if (bw > 0 and bh > 0) else None
        face_crop = crop_square_face(source_image, bbox)
        if face_crop is not None and restorer is not None and quality_score < QUALITY_THRESHOLD:
            face_crop = restorer.enhance(face_crop)
            result["restored"] = restorer.available
        result["face_crop"] = face_crop
        return result

    face_crop = source_image[y1:y2, x1:x2].copy() if x2 > x1 and y2 > y1 else None
    if view == 'portrait':
        face_crop = source_image
    if face_crop is not None and restorer is not None and quality_score < QUALITY_THRESHOLD:
        face_crop = restorer.enhance(face_crop)
        result["restored"] = restorer.available
    result["face_crop"] = face_crop
    if view == 'portrait':
        return result

    # An identity-matched frame must never fall back to a whole-image person
    # detector, which might choose the larger bystander in a group photo.
    person_bbox = (face_record['body_bbox'] if 'body_bbox' in face_record
                   else get_person_bbox(source_image, face_app))
    if person_bbox is not None:
        px1, py1, px2, py2 = person_bbox
        body_crop = source_image[py1:py2, px1:px2].copy() if px2 > px1 and py2 > py1 else None
        if body_crop is not None:
            result["body_crop"] = body_crop
            result["skipped_body"] = False
            result["body_shot_type"] = face_record.get('body_shot_type') or classify_shot_type(person_bbox, (h, w))

    return result


WD14_MODEL_PATH = Path(__file__).parent / "models" / "wd14_tagger_model.onnx"
WD14_TAGS_PATH = Path(__file__).parent / "models" / "wd14_tagger_tags.csv"

QUALITY_FLAG_TAGS = ("low quality", "blurry", "old photo")
BLUR_LAPLACIAN_THRESHOLD = 100.0  # below this variance, treat the crop as blurry


class WD14Tagger:
    """Thin ONNX wrapper around the WD14 tagger (SmilingWolf/wd-v1-4-moat-tagger-v2).
    Runs in the main venv via onnxruntime-gpu, same as face_restore.py's models."""

    def __init__(self, model_path: Path = WD14_MODEL_PATH, tags_path: Path = WD14_TAGS_PATH, threshold: float = 0.35):
        self.available = False
        self.threshold = threshold
        self.session = None
        self.tag_names = []
        if not model_path.exists() or not tags_path.exists():
            print(f"[TAGGER] model or tags file missing ({model_path}, {tags_path}); auto-tagging disabled")
            return
        try:
            import onnxruntime as ort
            import csv

            so = ort.SessionOptions()
            self.session = ort.InferenceSession(str(model_path), sess_options=so,
                                                 providers=["CUDAExecutionProvider", "CPUExecutionProvider"])
            self._input_name = self.session.get_inputs()[0].name
            self._input_size = self.session.get_inputs()[0].shape[1]  # NHWC, e.g. 448
            with open(tags_path, newline="", encoding="utf-8") as f:
                reader = csv.DictReader(f)
                self.tag_names = [row["name"] for row in reader]
            self.available = True
            print(f"[TAGGER] WD14 loaded ({len(self.tag_names)} tags)")
        except Exception as e:
            print(f"[TAGGER] failed to load: {e}")
            self.session = None

    def tag(self, image_bgr: np.ndarray, max_tags: int = 15) -> list:
        """Returns a list of tag strings above threshold, sorted by confidence."""
        if not self.available or image_bgr is None:
            return []
        try:
            size = self._input_size
            img = cv2.resize(image_bgr, (size, size), interpolation=cv2.INTER_AREA)
            img = img.astype(np.float32)[None, ...]  # NHWC, BGR (model was trained on BGR-order arrays)
            probs = self.session.run(None, {self._input_name: img})[0][0]
            tagged = [(self.tag_names[i], float(p)) for i, p in enumerate(probs) if p >= self.threshold]
            tagged.sort(key=lambda t: t[1], reverse=True)
            return [t[0].replace("_", " ") for t in tagged[:max_tags]]
        except Exception as e:
            print(f"[TAGGER] tagging failed: {e}")
            return []


def _is_blurry(image_bgr: np.ndarray) -> bool:
    gray = cv2.cvtColor(image_bgr, cv2.COLOR_BGR2GRAY)
    return cv2.Laplacian(gray, cv2.CV_64F).var() < BLUR_LAPLACIAN_THRESHOLD


def build_caption(
    image_bgr: np.ndarray,
    trigger_word: str,
    quality_score: float,
    tagger: Optional[WD14Tagger] = None,
    captioner=None,
    description: Optional[str] = None,
    shot_type: Optional[str] = None,
    observation_tags=(),
    *,
    dataset_mode: str = "full",
) -> str:
    """
    Builds the caption using the idea.txt trick: trigger word + class first,
    then natural language description (`description`, e.g. from the Florence-2
    worker, or an in-process `captioner`),
    then descriptive tags (WD14 tagger),
    then explicit quality-flag tags for low-quality or blurry sources so the
    LoRA learns those are photo defects, not identity.

    In `dataset_mode="face_only"`, generates a clean face-focused portrait
    caption without full-body/clothing filler tokens.
    """
    if dataset_mode not in DATASET_MODES:
        raise ValueError(f"Unsupported dataset_mode: {dataset_mode!r}")

    if dataset_mode == "face_only":
        parts = [f"close-up candid portrait photo of {trigger_word} person, natural skin texture, sharp facial features"]
        parts.extend(t for t in observation_tags if t in ("front view", "three-quarter view", "profile view"))
    else:
        if shot_type:
            parts = [f"{shot_type} of {trigger_word} person"]
        else:
            parts = [f"{trigger_word} person"]

        parts.extend(observation_tags)

        if description:
            parts.append(description)
        elif captioner is not None and getattr(captioner, "available", False):
            try:
                desc = captioner.caption(image_bgr)
                if desc:
                    parts.append(desc)
            except Exception as e:
                print(f"[CAPTIONER] caption generation failed: {e}")

        if tagger is not None and tagger.available:
            parts.extend(tagger.tag(image_bgr))

    quality_flags = []
    if quality_score < QUALITY_THRESHOLD:
        quality_flags.append("low quality")
    if _is_blurry(image_bgr):
        quality_flags.append("blurry")
    parts.extend(quality_flags)

    return ", ".join(parts)


import re
import uuid


MIN_IMAGES_WARN = 15
MIN_IMAGES_BLOCK = 5
DEFAULT_REPEATS = 20


def _slugify(name: str) -> str:
    slug = re.sub(r"[^a-zA-Z0-9]+", "_", name).strip("_").lower()
    return slug or "person"


def _get_or_create_trigger_word(person_id: int) -> str:
    from database import get_person_lora_info, set_person_lora_info
    info = get_person_lora_info(person_id)
    if info.get("trigger_word"):
        return info["trigger_word"]
    trigger = f"sks{person_id}{uuid.uuid4().hex[:4]}"
    set_person_lora_info(person_id, trigger_word=trigger)
    return trigger


def _weighted_body_image(crop, outline):
    if outline is None:
        return None
    h, w = crop.shape[:2]
    points = np.asarray(outline, dtype=np.float64).reshape(-1, 2)
    polygon = np.rint(points * [w - 1, h - 1]).astype(np.int32)
    area = cv2.contourArea(polygon) / (w * h)
    if not 0.08 <= area <= 0.98:
        return None
    # Keep RGB intact. sd-scripts reads alpha separately as the loss weight.
    # Retain background supervision at 25% as these outlines are approximate.
    alpha = np.full((h, w), 64, np.uint8)
    cv2.fillPoly(alpha, [polygon], 255, lineType=cv2.LINE_AA)
    alpha = cv2.GaussianBlur(alpha, (0, 0), max(1.0, min(h, w) / 200))
    return np.dstack((crop, alpha))


def _write_dataset_records(face_records, trigger_word: str, slug: str, output_root: Path, repeats: int,
                            face_app, restorer: Optional[FaceRestorer], tagger: Optional["WD14Tagger"], progress=None,
                            captioner=None, *, dataset_mode: str = "full") -> Dict:
    """Shared write loop: turns a list of face-record-shaped dicts (either pulled
    from the database or synthesized fresh by detect_face_record_from_image)
    into the sd-scripts folder layout. Both build_dataset() and
    build_dataset_from_uploads() call this after assembling their records.

    captioner None means Florence-2 descriptions from its own venv_ai process
    (florence_captioner.caption_paths), so a torch/CUDA crash there can never take
    down this process; any failure just leaves the descriptions out.
    AG_FLORENCE_CAPTIONS=0 turns them off. An explicit captioner runs in-process."""
    if dataset_mode not in DATASET_MODES:
        raise ValueError(f"Unsupported dataset_mode: {dataset_mode!r}")
    face_only = dataset_mode == "face_only"

    dataset_dir = Path(output_root) / slug / f"{repeats}_{trigger_word} person"
    dataset_dir.mkdir(parents=True, exist_ok=True)

    image_count = 0
    skipped_body_count = 0
    written = []   # (image path, quality score)

    for i, face in enumerate(face_records):
        if progress:
            progress(0.8 * i / max(len(face_records), 1), f"Cropping {i + 1}/{len(face_records)}")
        extracted = extract_face_and_body_crop(face, face_app, restorer=restorer, dataset_mode=dataset_mode)
        if extracted["skipped_body"]:
            skipped_body_count += 1

        kinds = (("face", extracted["face_crop"]),) if face_only else (("face", extracted["face_crop"]), ("body", extracted["body_crop"]))
        for kind, crop in kinds:
            if crop is None:
                continue
            stem = f"{slug}_{i:04d}_{kind}"
            weighted = _weighted_body_image(crop, face.get('training_outline')) if kind == 'body' else None
            img_path = dataset_dir / (f"{stem}_weighted.png" if weighted is not None else f"{stem}.jpg")
            if not cv2.imwrite(str(img_path), weighted if weighted is not None else crop):
                raise OSError('Could not write the training crop.')
            shot_type = extracted.get(f"{kind}_shot_type") or ("close-up portrait" if kind == "face" else "upper body shot")
            tags = face.get(f'{kind}_tags', ())
            written.append((img_path, float(face.get("quality_score", 0.0)), shot_type, tags))

    descriptions = {}
    if not face_only and captioner is None and written:
        if progress:
            progress(0.8, f"Describing {len(written)} images (Florence-2)")
        from florence_captioner import caption_paths
        # Progress callbacks may raise to cancel (mobile jobs); caption_paths kills its worker then.
        descriptions = caption_paths(
            [item[0] for item in written],
            progress=(lambda done, total: progress(0.8 + 0.1 * done / total,
                                                   f"Describing {done}/{total} (Florence-2)")) if progress else None)

    for n, (img_path, quality, shot_type, tags) in enumerate(written):
        if progress:
            progress(0.9 + 0.1 * n / len(written), f"Captioning {n + 1}/{len(written)}")
        crop = cv2.imread(str(img_path))
        caption = build_caption(crop, trigger_word=trigger_word, quality_score=quality,
                                tagger=None if face_only else tagger,
                                captioner=None if face_only else captioner,
                                description=descriptions.get(str(img_path)),
                                shot_type=shot_type, observation_tags=tags,
                                dataset_mode=dataset_mode)
        img_path.with_suffix(".txt").write_text(caption, encoding="utf-8")
        image_count += 1

    warning = None
    blocked = False
    if image_count < MIN_IMAGES_BLOCK:
        blocked = True
        warning = f"Only {image_count} images available; need at least {MIN_IMAGES_BLOCK} to train."
    elif image_count < MIN_IMAGES_WARN:
        warning = f"Only {image_count} images available; {MIN_IMAGES_WARN}+ is recommended for a good LoRA."

    return {
        "dataset_dir": str(dataset_dir),
        "dataset_files": [name for image, *_ in written
                          for name in (image.name, image.with_suffix(".txt").name)],
        "image_count": image_count,
        "skipped_body_count": skipped_body_count,
        "dataset_mode": dataset_mode,
        "warning": warning,
        "blocked": blocked,
    }


def build_dataset(person_id: int, person_name: str, face_app, output_root: Path = None,
                   repeats: int = DEFAULT_REPEATS, restorer: Optional[FaceRestorer] = None,
                   tagger: Optional["WD14Tagger"] = None, captioner=None,
                   *, dataset_mode: str = "full", enable_face_detailer: Optional[bool] = None) -> Dict:
    """
    Builds an sd-scripts-compatible dataset for one person from faces already
    mined into the gallery database (database.py's get_faces_by_person):
        {output_root}/{slug}/{repeats}_{trigger} person/*.jpg + *.txt

    Returns {"dataset_dir": str, "image_count": int, "skipped_body_count": int,
             "warning": Optional[str], "blocked": bool}
    """
    if dataset_mode not in DATASET_MODES:
        raise ValueError(f"Unsupported dataset_mode: {dataset_mode!r}")
    from database import get_faces_by_person
    if output_root is None:
        output_root = Path(__file__).parent / "lora_datasets"
    if restorer is None:
        use_detailer = (dataset_mode != "face_only") if enable_face_detailer is None else bool(enable_face_detailer)
        restorer = FaceRestorer(model_name="codeformer", weight=0.5) if use_detailer else None
    if tagger is None and dataset_mode != "face_only":
        tagger = WD14Tagger()

    trigger_word = _get_or_create_trigger_word(person_id)
    slug = _slugify(person_name)
    faces = get_faces_by_person(person_id)
    return _write_dataset_records(faces, trigger_word, slug, output_root, repeats, face_app, restorer, tagger,
                                 captioner=captioner, dataset_mode=dataset_mode)


def _body_evidence(body, image_shape):
    """Describe visible anatomy/pose from this crop, in pixel coordinates. No physical measurements."""
    from person_linking import body_extent
    points = np.asarray(body.kpts, dtype=float)
    scores = np.asarray(body.kpt_scores, dtype=float)
    if points.shape != (17, 2) or scores.shape != (17,):
        return 'body shot', []
    h, w = image_shape[:2]
    visible = (np.isfinite(scores) & (scores >= 0.5) & np.isfinite(points).all(axis=1)
               & (points[:, 0] >= 0) & (points[:, 0] < w) & (points[:, 1] >= 0) & (points[:, 1] < h))
    shot = 'body shot'
    if visible[5:7].any():
        extent = body_extent(visible.astype(float))
        # A clipped torso or a detached ankle does not establish full framing.
        if extent in ('full', 'knee') and not visible[11:13].any():
            extent = None
        shot = {'full': 'full length shot', 'knee': 'knee-up shot', 'upper': 'upper body shot',
                'head': 'head and shoulders shot'}.get(extent, shot)
    tags = []
    for label, joints in [('bent arm', [(5, 7, 9), (6, 8, 10)]),
                          ('bent knee', [(11, 13, 15), (12, 14, 16)])]:
        for a, b, c in joints:
            if not all(visible[[a, b, c]]):
                continue
            v, z = points[a] - points[b], points[c] - points[b]
            nv, nz = np.linalg.norm(v), np.linalg.norm(z)
            if min(nv, nz) >= 8 and np.dot(v, z) / (nv * nz) > -0.5:
                tags.append(label)
                break
    return shot, tags


def detect_face_record_from_image(image_path: str, face_app, anchor_embedding=None, *,
                                  body_analyzer=None, training_view='original') -> Optional[Dict]:
    """
    Runs face detection directly on an image that was NOT pre-mined into the
    gallery database (e.g. freshly uploaded, like Reface V2's "Upload New"
    source mode) and returns a face-record-shaped dict compatible with
    extract_face_and_body_crop(). Uses the same quality-score formula as
    face_miner.py's detect_faces() (det_score weighted by face-size ratio),
    so quality-based restoration/captioning behaves identically either way.
    Returns None if the image can't be read or no face is found in it.
    """
    image = cv2.imread(image_path)
    if image is None:
        return None
    faces = face_app.get(image)
    body_view = training_view in ('body', 'confirmed_body')
    if not faces and training_view == 'confirmed_body':
        bodies = body_analyzer.analyze(image) if body_analyzer is not None else []
        if len(bodies) > 1:
            return None
        shot, tags = _body_evidence(bodies[0], image.shape) if bodies else ('body shot', [])
        return {'source_path': image_path, 'training_view': training_view,
                'body_shot_type': shot, 'body_tags': tags, 'quality_score': 1.0}
    if not faces or (training_view != 'original' and len(faces) != 1):
        return None

    if anchor_embedding is not None:
        anchor = np.asarray(anchor_embedding, dtype=np.float32)
        anchor = anchor / max(float(np.linalg.norm(anchor)), 1e-8)
        scores = np.asarray([float(np.dot(anchor, f.normed_embedding)) for f in faces])
        if not np.isfinite(scores).all():
            return None
        best = int(np.argmax(scores))
        if scores[best] < 0.4 or (len(scores) > 1 and scores[best] - np.partition(scores, -2)[-2] < 0.05):
            return None
        main_face = faces[best]
    else:
        main_face = max(faces, key=lambda f: (f.bbox[2] - f.bbox[0]) * (f.bbox[3] - f.bbox[1]))
    x1, y1, x2, y2 = main_face.bbox.astype(int)
    width, height = int(x2 - x1), int(y2 - y1)

    confidence = float(main_face.det_score)
    img_area = image.shape[0] * image.shape[1]
    size_ratio = (width * height) / img_area if img_area > 0 else 0
    quality_score = min(confidence * (1 + size_ratio * 2), 1.0)

    record = {
        "source_path": image_path,
        "bbox_x": int(x1), "bbox_y": int(y1), "bbox_width": width, "bbox_height": height,
        "quality_score": quality_score,
        "image_path": image_path,
    }
    if anchor_embedding is None:
        return record
    record.update(training_view=training_view, body_bbox=None, body_shot_type='body shot')
    pose = getattr(main_face, 'pose', None)
    if pose is not None and len(pose) >= 2 and np.isfinite(pose[1]) and abs(pose[1]) <= 90:
        yaw = abs(pose[1])
        record['face_tags'] = ['profile view' if yaw >= 55 else 'three-quarter view' if yaw >= 25 else 'front view']
    if training_view == 'portrait':
        return record
    from person_linking import associate_faces_bodies
    bodies = body_analyzer.analyze(image) if body_analyzer is not None else []
    if body_view and len(bodies) > 1:
        return None
    pairs = associate_faces_bodies([f.bbox for f in faces], bodies, [getattr(f, 'kps', None) for f in faces])
    bi = next((b for f, b, _ in pairs if f == best), None)
    if bi is None:
        return None if body_view and bodies else record
    body = bodies[bi]
    h, w = image.shape[:2]
    x1, y1, x2, y2 = np.clip(np.rint(body.bbox), [0, 0, 0, 0], [w, h, w, h]).astype(int)
    if any((x1 <= (f.bbox[0] + f.bbox[2])/2 < x2 and y1 <= (f.bbox[1] + f.bbox[3])/2 < y2)
           for i, f in enumerate(faces) if i != best):
        return record
    record['body_bbox'] = (x1, y1, x2, y2)
    record['body_shot_type'], record['body_tags'] = _body_evidence(body, image.shape)
    return record


def detect_character_record_from_image(image_path, detector, embedder, body_analyzer, anchor_embedding):
    """Match CCIP against detected portraits, then crop only that figure's associated body."""
    from character_embedder import asymmetric_ccip_crop
    from person_linking import associate_faces_bodies, STRICTNESS

    image = cv2.imread(str(image_path))
    if image is None:
        return None
    anchor = np.asarray(anchor_embedding, dtype=np.float32)
    if anchor.shape != (768,) or not np.isfinite(anchor).all() or np.linalg.norm(anchor) < 1e-8:
        raise ValueError('A valid CCIP identity anchor is required.')
    anchor = anchor / np.linalg.norm(anchor)
    detected = detector.detect(image, score_thresh=0.55)
    candidates = []
    face_boxes = []
    h, w = image.shape[:2]
    for face in detected:
        box = np.asarray(face['bbox'], dtype=np.float32)
        if box.shape != (4,) or not np.isfinite(box).all() or box[2] <= box[0] or box[3] <= box[1]:
            continue
        face_index = len(face_boxes)
        face_boxes.append(box)
        portrait = asymmetric_ccip_crop(box, w, h)
        x1, y1, x2, y2 = portrait
        crop = image[y1:y2, x1:x2]
        if min(crop.shape[:2], default=0) < 2:
            continue
        embedding = np.asarray(embedder.embed_crop(crop), dtype=np.float32)
        if embedding.shape != (768,) or not np.isfinite(embedding).all():
            continue
        norm = float(np.linalg.norm(embedding))
        if not np.isfinite(norm) or norm < 1e-8:
            continue
        candidates.append((float(np.dot(anchor, embedding / norm)), face_index, portrait, float(face['score'])))
    candidates.sort(key=lambda item: item[0], reverse=True)
    policy = STRICTNESS['character']
    if not candidates or candidates[0][0] < policy.match_auto:
        return None
    if len(candidates) > 1 and candidates[0][0] - candidates[1][0] < policy.match_margin:
        return None
    score, face_index, portrait, confidence = candidates[0]
    bodies = body_analyzer.analyze(image) if body_analyzer is not None else []
    pairs = associate_faces_bodies(face_boxes, bodies) if bodies else []
    body_idx = next((bi for fi, bi, _ in pairs if fi == face_index), None)
    return {'source_path': str(image_path), 'identity_kind': 'character',
            'portrait_bbox': portrait,
            'body_bbox': None if body_idx is None else np.asarray(bodies[body_idx].bbox).tolist(),
            'quality_score': max(0.0, min(1.0, confidence)), 'identity_similarity': score}


def build_dataset_from_uploads(image_paths, person_id: int, person_name: str, face_app,
                                output_root: Path = None, repeats: int = DEFAULT_REPEATS,
                                restorer: Optional[FaceRestorer] = None, tagger: Optional["WD14Tagger"] = None,
                                progress=None, captioner=None,
                                *, dataset_mode: str = "full", enable_face_detailer: Optional[bool] = None) -> Dict:
    """
    Builds an sd-scripts-compatible dataset directly from a list of uploaded
    image paths, without requiring those photos to already be mined into the
    gallery database first - mirrors the Reface V2 page's "Upload New" source
    mode. person_id only needs a person record for trigger_word/lora_path
    bookkeeping (create one on the fly with database.add_person() if the
    character doesn't already exist as a gallery person).

    Videos in the list are sampled with sample_video_frames() into a
    `_frames/<video name>/` folder next to the video, and each frame is then
    handled like an uploaded photo. `progress(fraction, text)` — e.g. a
    Streamlit progress bar's .progress — is called as items are processed.

    Returns the same shape as build_dataset(), plus "skipped_no_face_count"
    for uploaded images (or video frames) where no face could be detected at
    all, "video_count", and "unreadable_video_count".
    """
    if dataset_mode not in DATASET_MODES:
        raise ValueError(f"Unsupported dataset_mode: {dataset_mode!r}")
    if output_root is None:
        output_root = Path(__file__).parent / "lora_datasets"
    if restorer is None:
        use_detailer = (dataset_mode != "face_only") if enable_face_detailer is None else bool(enable_face_detailer)
        restorer = FaceRestorer(model_name="codeformer", weight=0.5) if use_detailer else None
    if tagger is None and dataset_mode != "face_only":
        tagger = WD14Tagger()

    trigger_word = _get_or_create_trigger_word(person_id)
    slug = _slugify(person_name)

    image_paths = list(image_paths)
    records = []
    skipped_no_face = 0
    video_count = unreadable_videos = 0

    def report(done, text):
        # Finding faces is the first half of the bar, cropping + captioning the second.
        if progress:
            progress(min(done, 1.0) / 2, text)

    for n, path in enumerate(image_paths):
        if _is_video_source(path):
            video_count += 1
            report(n / max(len(image_paths), 1), f"Sampling frames from video {Path(path).name} ({n + 1}/{len(image_paths)})")
            frames = sample_video_frames(path, Path(path).parent / VIDEO_FRAMES_DIRNAME / Path(path).name)
            if not frames:
                unreadable_videos += 1
        else:
            frames = [path]
        for frame_path in frames:
            report(n / max(len(image_paths), 1), f"Finding faces {n + 1}/{len(image_paths)}")
            record = detect_face_record_from_image(frame_path, face_app)
            if record is None:
                skipped_no_face += 1
                continue
            records.append(record)

    result = _write_dataset_records(records, trigger_word, slug, output_root, repeats, face_app, restorer, tagger,
                                    progress=(lambda f, text: progress(0.5 + f / 2, text)) if progress else None,
                                    captioner=captioner, dataset_mode=dataset_mode)
    if progress:
        progress(1.0, "Done")
    result.update(skipped_no_face_count=skipped_no_face, video_count=video_count,
                  unreadable_video_count=unreadable_videos)
    return result
