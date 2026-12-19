"""Automated DeepFaceLab (.dfm) faceset curation and 6 GB VRAM-safe model trainer."""

from __future__ import annotations

import base64
import json
import math
import os
import pickle
import re
import shutil
import signal
import struct
import subprocess
import tempfile
import zipfile
from dataclasses import dataclass
from pathlib import Path, PurePosixPath
from typing import Any, Callable, Dict, Iterable, List, Optional, Sequence, Tuple, Union

import cv2
import numpy as np

import dfm_engine
import face_quality

DFL_ROOT = Path(__file__).resolve().parent.parent / "DeepFaceLab_NVIDIA_RTX3000_series"
GENERIC_DST_DIR = Path(__file__).resolve().parent / "models" / "dfm_generic_dst"
GENERIC_DST_FALLBACK_DIRS = (
    DFL_ROOT / "_internal" / "pretrain_CelebA",
    DFL_ROOT / "workspace" / "data_dst" / "aligned",
)
_GENERIC_IMAGE_EXTENSIONS = frozenset((".jpg", ".jpeg", ".png", ".webp"))

MIN_FACESET_IMAGES = 8
MAX_FACESET_IMAGES = 128
MAX_ZIP_FILES = 2048
MAX_ZIP_TOTAL_BYTES = 512 * 1024 * 1024
MAX_ZIP_ENTRY_BYTES = 32 * 1024 * 1024
ALLOWED_ZIP_EXTENSIONS = frozenset((".jpg", ".jpeg", ".png", ".json"))
IDENTITY_COSINE_THRESHOLD = 0.35
DEDUP_COSINE_THRESHOLD = 0.965

# 6 GB VRAM-safe presets tuned for RTX 4050 Laptop GPU
DFL_PRESETS: Dict[str, Dict[str, Any]] = {
    "amp_128": {
        "architecture": "amp",
        "model_class": "AMP",
        "resolution": 128,
        "batch_size": 8,
        "ae_dims": 192,
        "inter_dims": 768,
        "e_dims": 64,
        "d_dims": 64,
        "d_mask_dims": 22,
        "face_type": "wf",
    },
    "amp_192": {
        "architecture": "amp",
        "model_class": "AMP",
        "resolution": 192,
        "batch_size": 4,
        "ae_dims": 224,
        "inter_dims": 896,
        "e_dims": 64,
        "d_dims": 64,
        "d_mask_dims": 22,
        "face_type": "wf",
    },
    "amp_224": {
        "architecture": "amp",
        "model_class": "AMP",
        "resolution": 224,
        "batch_size": 2,
        "ae_dims": 224,
        "inter_dims": 896,
        "e_dims": 64,
        "d_dims": 64,
        "d_mask_dims": 22,
        "face_type": "wf",
    },
    "saehd_192": {
        "architecture": "saehd",
        "model_class": "SAEHD",
        "resolution": 192,
        "batch_size": 4,
        "ae_dims": 224,
        "e_dims": 64,
        "d_dims": 64,
        "d_mask_dims": 22,
        "archi": "liae-ud",
        "face_type": "wf",
    },
    "saehd_224": {
        "architecture": "saehd",
        "model_class": "SAEHD",
        "resolution": 224,
        "batch_size": 2,
        "ae_dims": 224,
        "e_dims": 64,
        "d_dims": 64,
        "d_mask_dims": 22,
        "archi": "liae-ud",
        "face_type": "wf",
    },
}

_SAEHD_128_FALLBACK: Dict[str, Any] = {
    "architecture": "saehd",
    "model_class": "SAEHD",
    "resolution": 128,
    "batch_size": 8,
    "ae_dims": 192,
    "e_dims": 64,
    "d_dims": 64,
    "d_mask_dims": 22,
    "archi": "liae-ud",
    "face_type": "wf",
}

# Canonical normalized 68-point facial landmarks aligned to DFL_WHOLE_FACE
_CANONICAL_5_NORM = dfm_engine.DFL_WHOLE_FACE.astype(np.float32)

_DFL_PROGRESS_RE = re.compile(
    r"(?:\[\d{2}:\d{2}:\d{2}\])?"
    r"\[#?(\d+)\]"
    r"\[(\d+(?:\.\d+)?)(ms|s)\]"
    r"\[(-?\d+(?:\.\d+)?)\]"
    r"(?:\[(-?\d+(?:\.\d+)?)\])?"
)


@dataclass(frozen=True)
class DflEnvironment:
    """Resolved paths and readiness state for the vendored DeepFaceLab runtime."""

    ready: bool
    python_exe: Optional[Path]
    main_py: Optional[Path]
    reason: str


def probe_dfl_environment(dfl_root: Union[str, Path] = DFL_ROOT) -> DflEnvironment:
    """Inspect DeepFaceLab installation read-only without launching any process."""
    root = Path(dfl_root)
    if not root.is_dir():
        return DflEnvironment(False, None, None, f"DeepFaceLab directory not found: {root}")

    internal = root / "_internal"
    if not internal.is_dir():
        return DflEnvironment(False, None, None, f"DeepFaceLab _internal directory missing under {root}")

    main_py = internal / "DeepFaceLab" / "main.py"
    if not main_py.is_file():
        return DflEnvironment(False, None, None, f"DeepFaceLab main.py not found: {main_py}")

    python_candidates = sorted(internal.glob("python-*/python.exe"))
    if not python_candidates:
        direct_py = internal / "python" / "python.exe"
        if direct_py.is_file():
            python_candidates = [direct_py]
    python_exe = next((p for p in python_candidates if p.is_file()), None)
    if python_exe is None:
        return DflEnvironment(False, None, main_py, f"Embedded DeepFaceLab python.exe not found under {internal}")

    return DflEnvironment(True, python_exe, main_py, "ready")


def resolve_dfl_preset(architecture: str, resolution: int) -> Dict[str, Any]:
    """Return a copy of the 6 GB VRAM-safe preset for the given architecture and resolution."""
    if isinstance(architecture, str):
        arch = architecture.strip().lower()
    else:
        raise ValueError("architecture must be 'amp' or 'saehd'")
    if arch not in ("amp", "saehd"):
        raise ValueError(f"Unsupported DFL architecture: {architecture!r}")
    if isinstance(resolution, bool) or not isinstance(resolution, int) or resolution not in (128, 192, 224):
        raise ValueError(f"Unsupported DFL resolution: {resolution!r} (expected 128, 192, or 224)")
    key = f"{arch}_{resolution}"
    if key in DFL_PRESETS:
        return dict(DFL_PRESETS[key])
    if key == "saehd_128":
        return dict(_SAEHD_128_FALLBACK)
    raise ValueError(f"No preset for {key}")


def _normalize_embedding(vec: Union[str, Sequence[float], np.ndarray], *, name: str = "embedding") -> np.ndarray:
    if isinstance(vec, str):
        raw = base64.b64decode(vec, validate=True)
        if len(raw) != 512 * 4:
            raise ValueError(f"{name} must decode to 512 float32 values.")
        arr = np.frombuffer(raw, dtype="<f4").copy()
    else:
        arr = np.asarray(vec, dtype=np.float32).reshape(-1)
    if arr.shape != (512,) or not np.isfinite(arr).all():
        raise ValueError(f"{name} must be a finite 512-d vector.")
    norm = float(np.linalg.norm(arr))
    if not math.isfinite(norm) or norm < 1e-8:
        raise ValueError(f"{name} has zero norm.")
    return (arr / norm).astype(np.float32)


def _extract_kps(face: Any) -> Optional[np.ndarray]:
    kps = getattr(face, "kps", None)
    if kps is not None:
        arr = np.asarray(kps, dtype=np.float32)
        if arr.ndim == 2 and arr.shape[0] in (5, 68, 106) and arr.shape[1] >= 2 and np.isfinite(arr[:, :2]).all():
            return arr[:, :2]
    lm68 = getattr(face, "landmark_3d_68", None)
    if lm68 is not None:
        arr = np.asarray(lm68, dtype=np.float32)
        if arr.ndim == 2 and arr.shape[0] >= 68 and arr.shape[1] >= 2 and np.isfinite(arr[:, :2]).all():
            return arr[:68, :2]
    return None


def _synthesize_68_landmarks(output_size: int) -> np.ndarray:
    """Produce a plausible 68x2 landmark array in DFL_WHOLE_FACE crop coordinates."""
    s = float(output_size)
    pts = np.zeros((68, 2), dtype=np.float32)
    # Jawline 0..16
    for i in range(17):
        t = (i - 8) / 8.0
        pts[i] = [(0.49 + 0.25 * t) * s, (0.45 + 0.34 * (1.0 - t * t)) * s]
    # Left eyebrow 17..21, Right eyebrow 22..26
    for i in range(5):
        pts[17 + i] = [(0.27 + i * 0.04) * s, (0.33 - 0.015 * math.sin(i * math.pi / 4.0)) * s]
        pts[22 + i] = [(0.55 + i * 0.04) * s, (0.33 - 0.015 * math.sin(i * math.pi / 4.0)) * s]
    # Nose bridge 27..30, nose bottom 31..35
    for i in range(4):
        pts[27 + i] = [0.49 * s, (0.39 + i * 0.05) * s]
    for i in range(5):
        pts[31 + i] = [(0.43 + i * 0.03) * s, 0.56 * s]
    # Left eye 36..41 around DFL_WHOLE_FACE[0], Right eye 42..47 around DFL_WHOLE_FACE[1]
    le = _CANONICAL_5_NORM[0] * s
    re = _CANONICAL_5_NORM[1] * s
    eye_offsets = [(-0.05, 0.0), (-0.02, -0.02), (0.02, -0.02), (0.05, 0.0), (0.02, 0.02), (-0.02, 0.02)]
    for i, (dx, dy) in enumerate(eye_offsets):
        pts[36 + i] = [le[0] + dx * s, le[1] + dy * s]
        pts[42 + i] = [re[0] + dx * s, re[1] + dy * s]
    # Outer mouth 48..59, inner mouth 60..67 around mouth corners
    lm = _CANONICAL_5_NORM[3] * s
    rm = _CANONICAL_5_NORM[4] * s
    mc = (lm + rm) * 0.5
    for i in range(12):
        ang = 2.0 * math.pi * i / 12.0
        pts[48 + i] = [mc[0] - math.cos(ang) * 0.11 * s, mc[1] + math.sin(ang) * 0.04 * s]
    for i in range(8):
        ang = 2.0 * math.pi * i / 8.0
        pts[60 + i] = [mc[0] - math.cos(ang) * 0.07 * s, mc[1] + math.sin(ang) * 0.02 * s]
    return pts


def _aligned_landmarks_68(face: Any, matrix: np.ndarray, output_size: int) -> np.ndarray:
    lm68 = getattr(face, "landmark_3d_68", None)
    if lm68 is not None:
        arr = np.asarray(lm68, dtype=np.float32)
        if arr.ndim == 2 and arr.shape[0] >= 68 and arr.shape[1] >= 2 and np.isfinite(arr[:68, :2]).all():
            pts = arr[:68, :2]
            ones = np.ones((68, 1), dtype=np.float32)
            hom = np.concatenate([pts, ones], axis=1)
            return (hom @ matrix.T).astype(np.float32)
    return _synthesize_68_landmarks(output_size)


def _pickle_dumps_numpy1_compat(obj: Any) -> bytes:
    """Serialize with pickle protocol 2 using NumPy 1.x module paths for DeepFaceLab (Python 3.6)."""
    raw = pickle.dumps(obj, protocol=2)
    return raw.replace(b"numpy._core.", b"numpy.core.").replace(b"numpy._core\n", b"numpy.core\n")


def _repair_dfl_jpeg_numpy_pickle(path: Path) -> bool:
    """Rewrite legacy NumPy 2.x `numpy._core` pickle paths inside a DFL APP15 JPEG segment."""
    try:
        raw = path.read_bytes()
    except OSError:
        return False
    if b"numpy._core" not in raw or len(raw) < 6 or raw[:2] != b"\xff\xd8":
        return False

    pos = 2
    n = len(raw)
    out = bytearray(raw[:2])
    changed = False
    while pos + 4 <= n:
        if raw[pos] != 0xFF:
            out.extend(raw[pos:])
            break
        marker_start = pos
        while pos < n and raw[pos] == 0xFF:
            pos += 1
        if pos >= n:
            out.extend(raw[marker_start:])
            break
        marker = raw[pos]
        pos += 1
        if marker in (0xDA, 0xD9):  # SOS or EOI
            out.extend(raw[marker_start:])
            break
        if marker == 0x01 or 0xD0 <= marker <= 0xD7:
            out.extend(raw[marker_start:pos])
            continue
        if pos + 2 > n:
            out.extend(raw[marker_start:])
            break
        seg_len = struct.unpack(">H", raw[pos : pos + 2])[0]
        if seg_len < 2 or pos + seg_len > n:
            out.extend(raw[marker_start:])
            break
        payload = raw[pos + 2 : pos + seg_len]
        if marker == 0xEF and b"numpy._core" in payload:
            fixed = payload.replace(b"numpy._core.", b"numpy.core.").replace(b"numpy._core\n", b"numpy.core\n")
            if fixed != payload and len(fixed) + 2 <= 65535:
                out.extend(b"\xff\xef")
                out.extend(struct.pack(">H", len(fixed) + 2))
                out.extend(fixed)
                changed = True
            else:
                out.extend(raw[marker_start : pos + seg_len])
        else:
            out.extend(raw[marker_start : pos + seg_len])
        pos += seg_len
    else:
        if pos < n:
            out.extend(raw[pos:])

    if changed:
        path.write_bytes(bytes(out))
    return changed


def _encode_dfl_jpeg(aligned_bgr: np.ndarray, landmarks_68: np.ndarray, source_filename: str) -> bytes:
    ok, buf = cv2.imencode(".jpg", aligned_bgr, [cv2.IMWRITE_JPEG_QUALITY, 95])
    if not ok:
        raise ValueError("Could not encode aligned face JPEG.")
    jpg = buf.tobytes()
    if len(jpg) < 4 or jpg[:2] != b"\xff\xd8":
        return jpg

    dfl_dict = {
        "face_type": "whole_face",
        "landmarks": np.asarray(landmarks_68, dtype=np.float32),
        "source_filename": str(source_filename),
        "eyebrows_expand_mod": 1.0,
    }
    payload = _pickle_dumps_numpy1_compat(dfl_dict)
    if len(payload) + 2 > 65535:
        return jpg
    app15 = b"\xff\xef" + struct.pack(">H", len(payload) + 2) + payload

    # Insert APP15 right after APP0 (if present) or immediately after SOI
    insert_at = 2
    if len(jpg) >= 6 and jpg[2] == 0xFF and (jpg[3] & 0xF0) == 0xE0:
        seg_len = struct.unpack(">H", jpg[4:6])[0]
        if 2 + 2 + seg_len <= len(jpg):
            insert_at = 4 + seg_len
    return jpg[:insert_at] + app15 + jpg[insert_at:]


def _has_dfl_app15(raw_bytes: bytes) -> bool:
    """Return True when JPEG bytes contain a DFL APP15 (0xFF 0xEF) segment before SOS."""
    if len(raw_bytes) < 6 or raw_bytes[:2] != b"\xff\xd8":
        return False
    pos = 2
    n = len(raw_bytes)
    while pos + 4 <= n:
        if raw_bytes[pos] != 0xFF:
            return False
        while pos < n and raw_bytes[pos] == 0xFF:
            pos += 1
        if pos >= n:
            return False
        marker = raw_bytes[pos]
        pos += 1
        if marker == 0xDA or marker == 0xD9:  # SOS or EOI
            return False
        if marker in (0xD0, 0xD1, 0xD2, 0xD3, 0xD4, 0xD5, 0xD6, 0xD7, 0x01):
            continue
        if pos + 2 > n:
            return False
        seg_len = struct.unpack(">H", raw_bytes[pos : pos + 2])[0]
        if seg_len < 2 or pos + seg_len > n:
            return False
        if marker == 0xEF:  # APP15
            return True
        pos += seg_len
    return False


def find_generic_dst_dir(generic_dst_dir: Optional[Union[str, Path]] = None) -> Optional[Path]:
    """Return the first existing generic DST directory containing at least MIN_FACESET_IMAGES images."""
    candidates: List[Path] = []
    if generic_dst_dir is not None:
        candidates.append(Path(generic_dst_dir))
    else:
        candidates.append(GENERIC_DST_DIR)
        candidates.extend(GENERIC_DST_FALLBACK_DIRS)

    for folder in candidates:
        if not folder.is_dir():
            continue
        count = 0
        for item in folder.iterdir():
            if item.is_file() and item.suffix.lower() in _GENERIC_IMAGE_EXTENSIONS:
                count += 1
                if count >= MIN_FACESET_IMAGES:
                    return folder
    return None


def populate_generic_dst(
    dst_dir: Union[str, Path],
    *,
    generic_dst_dir: Optional[Union[str, Path]] = None,
    max_faces: int = 512,
    output_size: int = 512,
    detector: Any = None,
    stopped: Optional[Callable[[], bool]] = None,
) -> Tuple[int, Optional[Path]]:
    """Populate `dst_dir` from a fixed PC generic faceset folder for universal AMP training.

    Accepts either pre-aligned DFL JPEGs (copied directly) or ordinary photos of diverse
    people (automatically detected, aligned to DFL whole_face 512x512, and tagged with APP15).
    """
    source_dir = find_generic_dst_dir(generic_dst_dir)
    if source_dir is None:
        return 0, None

    target_dir = Path(dst_dir)
    target_dir.mkdir(parents=True, exist_ok=True)
    image_files = sorted(
        p for p in source_dir.iterdir() if p.is_file() and p.suffix.lower() in _GENERIC_IMAGE_EXTENSIONS
    )

    active_detector = detector
    created_detector = False
    saved = 0
    written_paths: List[Path] = []
    try:
        for img_path in image_files:
            if saved >= max_faces:
                break
            if stopped and stopped():
                return 0, None

            raw = img_path.read_bytes()
            if img_path.suffix.lower() in (".jpg", ".jpeg") and _has_dfl_app15(raw):
                out_file = target_dir / f"generic_{saved:05d}.jpg"
                out_file.write_bytes(raw)
                written_paths.append(out_file)
                saved += 1
                continue

            img = cv2.imdecode(np.frombuffer(raw, dtype=np.uint8), cv2.IMREAD_COLOR)
            if img is None or img.size == 0:
                continue
            if active_detector is None:
                from mobile_api.engines import load_face_analyzer

                active_detector = load_face_analyzer()
                created_detector = True

            faces = _detect_faces(active_detector, img)
            for face in faces:
                if saved >= max_faces:
                    break
                bbox = getattr(face, "bbox", None)
                if bbox is None or len(bbox) < 4:
                    continue
                if min(float(bbox[2] - bbox[0]), float(bbox[3] - bbox[1])) < 64.0:
                    continue
                kps = _extract_kps(face)
                if kps is None:
                    continue
                try:
                    aligned, matrix = dfm_engine.align_face(
                        img, kps, output_size=output_size, face_type="whole_face"
                    )
                except ValueError:
                    continue
                lm68 = _aligned_landmarks_68(face, matrix, output_size)
                jpg_bytes = _encode_dfl_jpeg(aligned, lm68, f"generic_{saved:05d}.jpg")
                out_file = target_dir / f"generic_{saved:05d}.jpg"
                out_file.write_bytes(jpg_bytes)
                written_paths.append(out_file)
                saved += 1
    finally:
        if created_detector:
            del active_detector

    if saved < MIN_FACESET_IMAGES:
        for p in written_paths:
            p.unlink(missing_ok=True)
        return 0, None
    return saved, source_dir


def _pose_bucket(yaw: Optional[float], pitch: Optional[float]) -> str:
    if yaw is None or pitch is None:
        return "frontal"
    if yaw <= -18.0:
        return "left"
    if yaw >= 18.0:
        return "right"
    if pitch <= -12.0:
        return "up"
    if pitch >= 12.0:
        return "down"
    return "frontal"


def _detect_faces(detector: Any, image_bgr: np.ndarray) -> List[Any]:
    if callable(detector):
        return list(detector(image_bgr))
    return list(detector.get(image_bgr))


def _glint_embeddings_for_faces(
    glint_embedder: Any,
    image_bgr: np.ndarray,
    faces: Sequence[Any],
) -> List[Optional[np.ndarray]]:
    if hasattr(glint_embedder, "embed_frame_faces"):
        return list(glint_embedder.embed_frame_faces(image_bgr, faces))
    if hasattr(glint_embedder, "embed_batch"):
        items = [(image_bgr, _extract_kps(f)) for f in faces]
        vecs = glint_embedder.embed_batch(items)
        return [np.asarray(v, dtype=np.float32) for v in vecs]
    return [None] * len(faces)


def build_dfm_faceset(
    image_paths: Sequence[Union[str, Path]],
    output_zip: Union[str, Path],
    anchor_embedding: Union[str, Sequence[float], np.ndarray],
    *,
    anchor_embedding_v2: Optional[Union[str, Sequence[float], np.ndarray]] = None,
    min_quality: float = 0.35,
    min_face_px: int = 96,
    output_size: int = 512,
    max_faces: int = 128,
    detector: Any = None,
    glint_embedder: Any = None,
    report: Optional[Callable[[float, str], None]] = None,
    stopped: Optional[Callable[[], bool]] = None,
) -> Optional[Dict[str, Any]]:
    """Detect, verify, align (whole_face 512x512), deduplicate, and zip faces for DFM training."""
    if not image_paths:
        raise ValueError("No input images were provided.")
    if max_faces < MIN_FACESET_IMAGES:
        raise ValueError(f"max_faces must be at least {MIN_FACESET_IMAGES}.")

    anchor_v1 = _normalize_embedding(anchor_embedding, name="anchor_embedding")
    anchor_v2 = (
        _normalize_embedding(anchor_embedding_v2, name="anchor_embedding_v2")
        if anchor_embedding_v2 is not None
        else None
    )

    active_detector = detector
    created_detector = False
    if active_detector is None:
        from mobile_api.engines import load_face_analyzer

        active_detector = load_face_analyzer()
        created_detector = True

    active_glint = glint_embedder
    created_glint = False
    if anchor_v2 is not None and active_glint is None:
        from face_embedder_v2 import GlintR100Embedder, available as glint_available

        if glint_available():
            active_glint = GlintR100Embedder()
            created_glint = True

    candidates: List[Dict[str, Any]] = []
    rejection_reasons: Dict[str, int] = {}
    rejected_count = 0

    def _reject(reason: str) -> None:
        nonlocal rejected_count
        rejected_count += 1
        rejection_reasons[reason] = rejection_reasons.get(reason, 0) + 1

    try:
        total = max(1, len(image_paths))
        for idx, raw_path in enumerate(image_paths):
            if stopped and stopped():
                return None
            if report:
                report(0.75 * idx / total, "Curating DFM faceset")

            path = Path(raw_path)
            img = cv2.imread(str(path))
            if img is None or img.size == 0:
                _reject("unreadable_image")
                continue

            faces = _detect_faces(active_detector, img)
            if not faces:
                _reject("no_face_detected")
                continue

            glint_vecs: List[Optional[np.ndarray]] = [None] * len(faces)
            if anchor_v2 is not None and active_glint is not None:
                glint_vecs = _glint_embeddings_for_faces(active_glint, img, faces)

            for f_idx, (face, g_vec) in enumerate(zip(faces, glint_vecs)):
                if stopped and stopped():
                    return None
                bbox = getattr(face, "bbox", None)
                if bbox is None or len(bbox) < 4:
                    _reject("invalid_bbox")
                    continue
                x1, y1, x2, y2 = [float(v) for v in bbox[:4]]
                if min(x2 - x1, y2 - y1) < float(min_face_px):
                    _reject("too_small")
                    continue
                det_score = float(getattr(face, "det_score", 1.0))
                if det_score < 0.30:
                    _reject("low_det_score")
                    continue

                kps = _extract_kps(face)
                if kps is None:
                    _reject("missing_landmarks")
                    continue

                raw_emb = getattr(face, "normed_embedding", None)
                if raw_emb is None:
                    raw_emb = getattr(face, "embedding", None)
                if raw_emb is None:
                    _reject("missing_embedding")
                    continue
                try:
                    emb_v1 = _normalize_embedding(raw_emb, name="face.embedding")
                except ValueError:
                    _reject("invalid_embedding")
                    continue

                sim_v1 = float(np.dot(emb_v1, anchor_v1))
                if sim_v1 < IDENTITY_COSINE_THRESHOLD:
                    _reject("intruder_arcface")
                    continue

                if anchor_v2 is not None and active_glint is not None:
                    if g_vec is None:
                        _reject("missing_glint_embedding")
                        continue
                    try:
                        emb_v2 = _normalize_embedding(g_vec, name="face.embedding_v2")
                    except ValueError:
                        _reject("invalid_glint_embedding")
                        continue
                    sim_v2 = float(np.dot(emb_v2, anchor_v2))
                    if sim_v2 < IDENTITY_COSINE_THRESHOLD:
                        _reject("intruder_glint")
                        continue

                try:
                    aligned, matrix = dfm_engine.align_face(
                        img, kps, output_size=output_size, face_type="whole_face"
                    )
                except ValueError:
                    _reject("degenerate_landmarks")
                    continue

                aligned_112 = cv2.resize(aligned, (112, 112), interpolation=cv2.INTER_AREA)
                q_info = face_quality.assess(face, aligned_112)
                q_score = float(q_info["quality_score"])
                if q_score < float(min_quality):
                    _reject("low_quality")
                    continue

                pose = q_info.get("pose") or {}
                yaw = pose.get("yaw")
                pitch = pose.get("pitch")
                sharp = float(q_info.get("sharpness", 0.0))
                bucket = _pose_bucket(yaw, pitch)
                fine_bin = (
                    int(round((yaw or 0.0) / 15.0)),
                    int(round((pitch or 0.0) / 15.0)),
                )
                lm68 = _aligned_landmarks_68(face, matrix, output_size)
                candidates.append(
                    {
                        "aligned": aligned,
                        "landmarks_68": lm68,
                        "emb_v1": emb_v1,
                        "quality": q_score,
                        "sharpness": sharp,
                        "bucket": bucket,
                        "fine_bin": fine_bin,
                        "yaw": yaw,
                        "pitch": pitch,
                        "source_name": f"{path.stem}_{f_idx}.jpg",
                    }
                )

        if stopped and stopped():
            return None

        # Deduplicate near-identical faces (highest quality & sharpness wins)
        candidates.sort(key=lambda c: (c["quality"], c["sharpness"]), reverse=True)
        deduped: List[Dict[str, Any]] = []
        duplicates_removed = 0
        for cand in candidates:
            if any(float(np.dot(cand["emb_v1"], kept["emb_v1"])) >= DEDUP_COSINE_THRESHOLD for kept in deduped):
                duplicates_removed += 1
                continue
            deduped.append(cand)

        if len(deduped) < MIN_FACESET_IMAGES:
            raise ValueError(
                f"Need at least {MIN_FACESET_IMAGES} valid unique faces for DFM training, found {len(deduped)}."
            )

        # Pose-diverse selection up to max_faces (round-robin across fine pose bins)
        if len(deduped) > max_faces:
            by_bin: Dict[Tuple[int, int], List[Dict[str, Any]]] = {}
            for cand in deduped:
                by_bin.setdefault(cand["fine_bin"], []).append(cand)
            selected: List[Dict[str, Any]] = []
            bins = sorted(by_bin.keys(), key=lambda b: by_bin[b][0]["quality"], reverse=True)
            while len(selected) < max_faces:
                added_round = False
                for b in bins:
                    if by_bin[b]:
                        selected.append(by_bin[b].pop(0))
                        added_round = True
                        if len(selected) >= max_faces:
                            break
                if not added_round:
                    break
        else:
            selected = deduped

        if report:
            report(0.85, "Packing aligned DFM faceset")

        pose_buckets: Dict[str, int] = {}
        file_names: List[str] = []
        out_path = Path(output_zip)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        glint_filtered = bool(anchor_v2 is not None and active_glint is not None)

        fd, tmp_name = tempfile.mkstemp(prefix=".dfm_faceset_", suffix=".zip", dir=str(out_path.parent))
        os.close(fd)
        tmp_zip = Path(tmp_name)
        try:
            with zipfile.ZipFile(tmp_zip, "w", compression=zipfile.ZIP_STORED) as zf:
                for i, item in enumerate(selected):
                    fname = f"{i:04d}.jpg"
                    file_names.append(fname)
                    bucket = item["bucket"]
                    pose_buckets[bucket] = pose_buckets.get(bucket, 0) + 1
                    jpg_bytes = _encode_dfl_jpeg(item["aligned"], item["landmarks_68"], item["source_name"])
                    zf.writestr(fname, jpg_bytes)

                manifest = {
                    "version": 1,
                    "output_size": int(output_size),
                    "face_type": "whole_face",
                    "faces_kept": len(selected),
                    "faces_rejected": rejected_count,
                    "duplicates_removed": duplicates_removed,
                    "rejection_reasons": rejection_reasons,
                    "pose_buckets": pose_buckets,
                    "glint_filtered": glint_filtered,
                    "files": file_names,
                }
                zf.writestr("manifest.json", json.dumps(manifest, indent=2))
            os.replace(tmp_zip, out_path)
        finally:
            if tmp_zip.exists():
                tmp_zip.unlink(missing_ok=True)

        if report:
            report(1.0, "DFM faceset ready")

        return {
            "faces_kept": len(selected),
            "faces_rejected": rejected_count,
            "duplicates_removed": duplicates_removed,
            "pose_buckets": pose_buckets,
            "glint_filtered": glint_filtered,
            "output_zip": str(out_path),
        }
    finally:
        if created_glint and active_glint is not None and hasattr(active_glint, "unload"):
            active_glint.unload()
        if created_detector:
            del active_detector


def safe_extract_faceset_zip(source_zip: Union[str, Path], dest_dir: Union[str, Path]) -> List[Path]:
    """Safely extract a bounded faceset zip, rejecting traversal, symlinks, and disallowed files."""
    dest = Path(dest_dir)
    dest.mkdir(parents=True, exist_ok=True)
    dest_resolved = dest.resolve()

    total_bytes = 0
    extracted_images: List[Path] = []

    with zipfile.ZipFile(source_zip, "r") as archive:
        entries = archive.infolist()
        if len(entries) > MAX_ZIP_FILES:
            raise ValueError(f"Faceset zip contains too many entries (max {MAX_ZIP_FILES}).")

        for entry in entries:
            raw_name = entry.filename
            if "\\" in raw_name or ":" in raw_name:
                raise ValueError(f"Unsafe faceset entry filename: {raw_name!r}")
            rel = PurePosixPath(raw_name)
            if rel.is_absolute() or ".." in rel.parts or any(p in ("", ".") for p in rel.parts):
                if not entry.is_dir():
                    raise ValueError(f"Unsafe faceset entry path: {raw_name!r}")
            if (entry.external_attr >> 16) & 0o170000 == 0o120000:
                raise ValueError(f"Symlinks are not allowed in faceset zip: {raw_name!r}")
            if entry.is_dir():
                continue

            suffix = rel.suffix.lower()
            if suffix not in ALLOWED_ZIP_EXTENSIONS:
                raise ValueError(f"Unsupported file type in faceset zip: {raw_name!r}")
            if entry.file_size > MAX_ZIP_ENTRY_BYTES:
                raise ValueError(f"Faceset entry exceeds 32 MiB limit: {raw_name!r}")

            total_bytes += entry.file_size
            if total_bytes > MAX_ZIP_TOTAL_BYTES:
                raise ValueError("Expanded faceset zip exceeds 512 MiB limit.")

            target = (dest / Path(*rel.parts)).resolve()
            if not target.is_relative_to(dest_resolved):
                raise ValueError(f"Path traversal detected in faceset zip: {raw_name!r}")

            target.parent.mkdir(parents=True, exist_ok=True)
            written_entry = 0
            with archive.open(entry, "r") as src, open(target, "wb") as out:
                while True:
                    chunk = src.read(65536)
                    if not chunk:
                        break
                    written_entry += len(chunk)
                    if written_entry > MAX_ZIP_ENTRY_BYTES:
                        raise ValueError(f"Faceset entry exceeds 32 MiB actual size: {raw_name!r}")
                    out.write(chunk)

            if suffix in (".jpg", ".jpeg", ".png"):
                extracted_images.append(target)

    return sorted(extracted_images)


def write_dfl_model_options(
    model_dir: Union[str, Path],
    *,
    architecture: str = "amp",
    resolution: int = 192,
    target_iterations: int = 50000,
    batch_size: int = 4,
) -> Path:
    """Persist DeepFaceLab `<CLASS>_default_options.dat` so training runs non-interactively."""
    preset = resolve_dfl_preset(architecture, resolution)
    model_class = preset["model_class"]
    m_dir = Path(model_dir)
    m_dir.mkdir(parents=True, exist_ok=True)

    options: Dict[str, Any] = {
        "resolution": int(resolution),
        "face_type": preset["face_type"],
        "models_opt_on_gpu": True,
        "autobackup_hour": 0,
        "write_preview_history": False,
        "target_iter": int(target_iterations),
        "random_src_flip": False,
        "random_dst_flip": True,
        "batch_size": int(batch_size),
        "ae_dims": int(preset["ae_dims"]),
        "e_dims": int(preset["e_dims"]),
        "d_dims": int(preset["d_dims"]),
        "d_mask_dims": int(preset["d_mask_dims"]),
        "uniform_yaw": True,
        "blur_out_mask": False,
        "lr_dropout": "n",
        "random_warp": True,
        "gan_power": 0.0,
        "gan_patch_size": int(resolution) // 8,
        "gan_dims": 16,
        "ct_mode": "mkl",
        "clipgrad": False,
    }
    if model_class == "AMP":
        options["inter_dims"] = int(preset["inter_dims"])
        options["morph_factor"] = 0.5
    else:
        options["archi"] = preset["archi"]
        options["masked_training"] = True
        options["eyes_mouth_prio"] = True
        options["adabelief"] = True
        options["random_hsv_power"] = 0.05
        options["true_face_power"] = 0.0
        options["face_style_power"] = 0.0
        options["bg_style_power"] = 0.0
        options["pretrain"] = False

    out_file = m_dir / f"{model_class}_default_options.dat"
    out_file.write_bytes(pickle.dumps(options, protocol=2))
    return out_file


def build_dfl_train_command(
    env: DflEnvironment,
    model_dir: Union[str, Path],
    src_dir: Union[str, Path],
    dst_dir: Union[str, Path],
    *,
    architecture: str = "amp",
    resolution: int = 192,
    target_iterations: int = 50000,
    batch_size: int = 4,
    model_name: str = "person",
    pretrain_dir: Optional[Union[str, Path]] = None,
    force_gpu_idxs: Optional[str] = None,
) -> List[str]:
    """Build the DeepFaceLab `main.py train` CLI argument list."""
    if not env.ready or env.python_exe is None or env.main_py is None:
        raise ValueError(f"DeepFaceLab environment is not ready: {env.reason}")
    preset = resolve_dfl_preset(architecture, resolution)
    if batch_size < 1:
        raise ValueError("batch_size must be positive")
    if target_iterations < 1:
        raise ValueError("target_iterations must be positive")

    cmd = [
        str(env.python_exe),
        str(env.main_py),
        "train",
        "--training-data-src-dir",
        str(src_dir),
        "--training-data-dst-dir",
        str(dst_dir),
        "--model-dir",
        str(model_dir),
        "--model",
        preset["model_class"],
        "--no-preview",
        "--silent-start",
        "--force-model-name",
        str(model_name),
    ]
    if pretrain_dir is not None:
        cmd.extend(["--pretraining-data-dir", str(pretrain_dir)])
    if force_gpu_idxs is not None:
        cmd.extend(["--force-gpu-idxs", str(force_gpu_idxs)])
    return cmd


def build_dfl_export_command(
    env: DflEnvironment,
    model_dir: Union[str, Path],
    *,
    architecture: str = "amp",
    model_name: str = "person",
) -> List[str]:
    """Build the DeepFaceLab `main.py exportdfm` CLI argument list."""
    if not env.ready or env.python_exe is None or env.main_py is None:
        raise ValueError(f"DeepFaceLab environment is not ready: {env.reason}")
    arch = architecture.strip().lower()
    if arch not in ("amp", "saehd"):
        raise ValueError(f"Unsupported DFL architecture: {architecture!r}")
    model_class = "AMP" if arch == "amp" else "SAEHD"
    _ = model_name  # retained for explicit caller context and locating exported .dfm
    return [
        str(env.python_exe),
        str(env.main_py),
        "exportdfm",
        "--model-dir",
        str(model_dir),
        "--model",
        model_class,
    ]


def parse_dfl_progress_line(line: str) -> Optional[Dict[str, Any]]:
    """Parse a DeepFaceLab training status line into iteration, step_time_ms, and losses."""
    if not line:
        return None
    match = _DFL_PROGRESS_RE.search(line)
    if match is None:
        return None
    iteration = int(match.group(1))
    time_val = float(match.group(2))
    unit = match.group(3)
    step_time_ms = time_val if unit == "ms" else time_val * 1000.0
    src_loss = float(match.group(4))
    dst_loss = float(match.group(5)) if match.group(5) is not None else None
    return {
        "iteration": iteration,
        "step_time_ms": round(step_time_ms, 2),
        "src_loss": src_loss,
        "dst_loss": dst_loss,
    }


def _dfl_subprocess_env(env: DflEnvironment, temp_dir: Path) -> Dict[str, str]:
    sub_env = dict(os.environ)
    if env.main_py is None:
        return sub_env
    internal = env.main_py.parent.parent
    py_dir = env.python_exe.parent if env.python_exe is not None else internal
    extra_paths = [
        str(py_dir),
        str(py_dir / "Scripts"),
        str(internal / "CUDA"),
        str(internal / "CUDNN"),
        str(internal / "CUDNN" / "Win10.0"),
        str(internal / "ffmpeg"),
    ]
    sub_env["PATH"] = os.pathsep.join(extra_paths + [sub_env.get("PATH", "")])
    sub_env.pop("PYTHONHOME", None)
    temp_dir.mkdir(parents=True, exist_ok=True)
    site_dir = temp_dir / "_dfl_site"
    site_dir.mkdir(parents=True, exist_ok=True)
    # Cap multiprocessing.cpu_count() to 2 inside DeepFaceLab so Windows does not
    # exhaust virtual commit / paging file spawning 15-20 concurrent OpenCV/SciPy workers.
    (site_dir / "sitecustomize.py").write_text(
        "import multiprocessing as _mp\n"
        "_orig_cpu_count = _mp.cpu_count\n"
        "_mp.cpu_count = lambda: min(2, _orig_cpu_count())\n",
        encoding="utf-8",
    )
    sub_env["PYTHONPATH"] = str(site_dir)
    sub_env["TMP"] = str(temp_dir)
    sub_env["TEMP"] = str(temp_dir)
    sub_env["PYTHONUNBUFFERED"] = "1"
    return sub_env


def _interrupt_process(proc: subprocess.Popen) -> None:
    if proc.poll() is not None:
        return
    try:
        if os.name == "nt":
            proc.send_signal(signal.CTRL_BREAK_EVENT)
        else:
            proc.send_signal(signal.SIGINT)
    except Exception:
        pass
    try:
        proc.wait(timeout=20)
    except subprocess.TimeoutExpired:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=5)


def _default_subprocess_runner(
    cmd: Sequence[str],
    *,
    cwd: Path,
    env_vars: Dict[str, str],
    stdin_text: str,
    on_line: Callable[[str], None],
    stopped: Optional[Callable[[], bool]] = None,
    stop_when_reached: Optional[Callable[[str], bool]] = None,
) -> int:
    creationflags = subprocess.CREATE_NEW_PROCESS_GROUP if os.name == "nt" else 0
    proc = subprocess.Popen(
        list(cmd),
        cwd=str(cwd),
        env=env_vars,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        creationflags=creationflags,
    )
    try:
        if proc.stdin is not None:
            proc.stdin.write(stdin_text.encode("utf-8"))
            proc.stdin.flush()
            proc.stdin.close()
    except OSError:
        pass

    assert proc.stdout is not None
    buf = bytearray()
    while True:
        if stopped and stopped():
            _interrupt_process(proc)
            return proc.returncode if proc.returncode is not None else -1
        ch = proc.stdout.read(1)
        if not ch:
            if buf:
                line = buf.decode("utf-8", errors="replace").strip()
                if line:
                    on_line(line)
                buf.clear()
            break
        if ch in (b"\n", b"\r"):
            if buf:
                line = buf.decode("utf-8", errors="replace").strip()
                buf.clear()
                if line:
                    on_line(line)
                    if stop_when_reached and stop_when_reached(line):
                        _interrupt_process(proc)
                        return 0
        else:
            buf.extend(ch)
    return proc.wait()


def _extract_target_video_faces(
    video_path: Path,
    dst_dir: Path,
    *,
    max_frames: int = 96,
    output_size: int = 512,
    detector: Any = None,
    stopped: Optional[Callable[[], bool]] = None,
) -> int:
    cap = cv2.VideoCapture(str(video_path))
    if not cap.isOpened():
        raise ValueError(f"Could not open target video: {video_path}")
    active_detector = detector
    created_detector = False
    try:
        total = int(cap.get(cv2.CAP_PROP_FRAME_COUNT))
        if total <= 0:
            raise ValueError("Target video has no readable frames.")
        if active_detector is None:
            from mobile_api.engines import load_face_analyzer

            active_detector = load_face_analyzer()
            created_detector = True

        step = max(1, total // max_frames)
        dst_dir.mkdir(parents=True, exist_ok=True)
        saved = 0
        idx = 0
        while idx < total and saved < max_frames:
            if stopped and stopped():
                return saved
            cap.set(cv2.CAP_PROP_POS_FRAMES, idx)
            ok, frame = cap.read()
            idx += step
            if not ok or frame is None:
                continue
            faces = _detect_faces(active_detector, frame)
            if not faces:
                continue
            # Pick largest face per frame for SAEHD target destination faceset
            best = max(faces, key=lambda f: float((f.bbox[2] - f.bbox[0]) * (f.bbox[3] - f.bbox[1])))
            kps = _extract_kps(best)
            if kps is None:
                continue
            try:
                aligned, matrix = dfm_engine.align_face(frame, kps, output_size=output_size, face_type="whole_face")
            except ValueError:
                continue
            lm68 = _aligned_landmarks_68(best, matrix, output_size)
            jpg_bytes = _encode_dfl_jpeg(aligned, lm68, f"dst_{saved:04d}.jpg")
            (dst_dir / f"{saved:04d}.jpg").write_bytes(jpg_bytes)
            saved += 1
        if saved < 4:
            raise ValueError(f"Need at least 4 detectable faces in target video for SAEHD, found {saved}.")
        return saved
    finally:
        cap.release()
        if created_detector:
            del active_detector


def _locate_exported_dfm(model_dir: Path, model_name: str, model_class: str) -> Optional[Path]:
    candidates = [
        model_dir / f"{model_name}_{model_class}_model.dfm",
        model_dir / f"{model_name}.dfm",
        model_dir / f"{model_class}_model.dfm",
    ]
    for cand in candidates:
        if cand.is_file():
            return cand
    found = sorted(model_dir.glob("*.dfm"), key=lambda p: p.stat().st_mtime, reverse=True)
    return found[0] if found else None


def run_dfm_training(
    faceset_zip: Union[str, Path],
    output_dfm_path: Union[str, Path],
    params: Dict[str, Any],
    *,
    target_video_path: Optional[Union[str, Path]] = None,
    generic_dst_dir: Optional[Union[str, Path]] = None,
    detector: Any = None,
    env: Optional[DflEnvironment] = None,
    work_dir: Optional[Union[str, Path]] = None,
    runner: Optional[Callable[..., int]] = None,
    report: Optional[Callable[..., None]] = None,
    stopped: Optional[Callable[[], bool]] = None,
) -> Optional[Dict[str, Any]]:
    """Run resumable DeepFaceLab training and export the finished `.dfm` model."""
    active_env = env or probe_dfl_environment()
    if not active_env.ready:
        raise RuntimeError(f"DeepFaceLab environment is not ready: {active_env.reason}")

    architecture = str(params.get("architecture", "amp")).strip().lower()
    resolution = int(params.get("resolution", 192))
    preset = resolve_dfl_preset(architecture, resolution)
    model_class = preset["model_class"]
    model_name = str(params.get("model_name", "person"))
    target_iterations = int(params.get("target_iterations", 50000))
    batch_size = int(params.get("batch_size", preset["batch_size"]))

    managed_tmp: Optional[tempfile.TemporaryDirectory] = None
    if work_dir is None:
        managed_tmp = tempfile.TemporaryDirectory(prefix="dfl_train_")
        base_dir = Path(managed_tmp.name)
    else:
        base_dir = Path(work_dir)
        base_dir.mkdir(parents=True, exist_ok=True)

    try:
        src_dir = base_dir / "data_src" / "aligned"
        dst_dir = base_dir / "data_dst" / "aligned"
        model_dir = base_dir / "model"
        model_dir.mkdir(parents=True, exist_ok=True)

        existing_src = [p for p in src_dir.glob("*") if p.suffix.lower() in (".jpg", ".jpeg", ".png")] if src_dir.exists() else []
        if not existing_src:
            if report:
                report(0.02, "Extracting DFM faceset")
            extracted = safe_extract_faceset_zip(faceset_zip, src_dir)
            if len(extracted) < MIN_FACESET_IMAGES:
                raise ValueError(f"Faceset must contain at least {MIN_FACESET_IMAGES} images.")
            existing_src = extracted

        existing_dst = [p for p in dst_dir.glob("*") if p.suffix.lower() in (".jpg", ".jpeg", ".png")] if dst_dir.exists() else []
        used_generic_dst = False
        generic_dst_count = 0
        generic_dst_warning: Optional[str] = None
        if not existing_dst:
            dst_dir.mkdir(parents=True, exist_ok=True)
            if architecture == "saehd":
                if target_video_path is None:
                    raise ValueError("SAEHD training requires a target video.")
                if report:
                    report(0.05, "Extracting target video faces")
                _extract_target_video_faces(Path(target_video_path), dst_dir, detector=detector, stopped=stopped)
                if stopped and stopped():
                    return None
            else:
                if report:
                    report(0.05, "Preparing universal AMP destination faceset")
                generic_dst_count, _src_folder = populate_generic_dst(
                    dst_dir,
                    generic_dst_dir=generic_dst_dir,
                    detector=detector,
                    stopped=stopped,
                )
                if stopped and stopped():
                    return None
                if generic_dst_count >= MIN_FACESET_IMAGES:
                    used_generic_dst = True
                else:
                    generic_dst_warning = (
                        "No diverse faceset found in models/dfm_generic_dst; "
                        "AMP trained on source faces only and may generalize poorly on other people."
                    )
                    for img_path in existing_src:
                        shutil.copy2(img_path, dst_dir / img_path.name)
        elif architecture == "amp":
            used_generic_dst = any(p.name.startswith("generic_") for p in existing_dst)
            generic_dst_count = sum(1 for p in existing_dst if p.name.startswith("generic_"))

        # Ensure previously built facesets encoded under NumPy 2.x are readable by DFL (NumPy 1.x).
        for folder in (src_dir, dst_dir):
            if folder.exists():
                for img_path in folder.glob("*.jpg"):
                    _repair_dfl_jpeg_numpy_pickle(img_path)

        write_dfl_model_options(
            model_dir,
            architecture=architecture,
            resolution=resolution,
            target_iterations=target_iterations,
            batch_size=batch_size,
        )

        train_cmd = build_dfl_train_command(
            active_env,
            model_dir,
            src_dir,
            dst_dir,
            architecture=architecture,
            resolution=resolution,
            target_iterations=target_iterations,
            batch_size=batch_size,
            model_name=model_name,
        )
        export_cmd = build_dfl_export_command(
            active_env,
            model_dir,
            architecture=architecture,
            model_name=model_name,
        )

        state: Dict[str, Any] = {"iteration": 0, "src_loss": None, "dst_loss": None, "fatal_error": None}

        def _on_line(line: str) -> None:
            parsed = parse_dfl_progress_line(line)
            if parsed is None:
                if line.startswith("Error:") and state["fatal_error"] is None:
                    state["fatal_error"] = line
                return
            state["iteration"] = parsed["iteration"]
            state["src_loss"] = parsed["src_loss"]
            state["dst_loss"] = parsed["dst_loss"]
            if report is not None:
                frac = 0.08 + 0.84 * min(1.0, parsed["iteration"] / max(1, target_iterations))
                report(
                    min(0.92, frac),
                    f"Training {model_class} ({parsed['iteration']}/{target_iterations})",
                    details={
                        "iteration": parsed["iteration"],
                        "target_iterations": target_iterations,
                        "src_loss": parsed["src_loss"],
                        "dst_loss": parsed["dst_loss"],
                        "step_time_ms": parsed["step_time_ms"],
                    },
                )

        def _reached(line: str) -> bool:
            if state["fatal_error"] is not None:
                return True
            if "Reached target iteration" in line:
                return True
            parsed = parse_dfl_progress_line(line)
            return bool(parsed and parsed["iteration"] >= target_iterations)

        exec_runner = runner or _default_subprocess_runner
        env_vars = _dfl_subprocess_env(active_env, base_dir / "_tmp")
        cwd = active_env.main_py.parent if active_env.main_py is not None else base_dir

        if report:
            report(0.08, f"Starting {model_class} training")
        train_rc = exec_runner(
            train_cmd,
            cwd=cwd,
            env_vars=env_vars,
            stdin_text="\n" * 64,
            on_line=_on_line,
            stopped=stopped,
            stop_when_reached=_reached,
        )
        if stopped and stopped():
            return None
        if state["fatal_error"] is not None:
            raise RuntimeError(f"DeepFaceLab training failed: {state['fatal_error']}")
        if train_rc != 0:
            raise RuntimeError(f"DeepFaceLab training exited with code {train_rc}")

        if report:
            report(0.94, "Exporting .dfm model")
        export_rc = exec_runner(
            export_cmd,
            cwd=cwd,
            env_vars=env_vars,
            stdin_text="0\nn\n",
            on_line=lambda _line: None,
            stopped=stopped,
            stop_when_reached=None,
        )
        if stopped and stopped():
            return None
        if export_rc != 0:
            raise RuntimeError(f"DeepFaceLab exportdfm exited with code {export_rc}")

        exported = _locate_exported_dfm(model_dir, model_name, model_class)
        if exported is None or not exported.is_file():
            raise RuntimeError("DeepFaceLab exportdfm did not produce a .dfm file.")

        out_path = Path(output_dfm_path)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(exported, out_path)

        if report:
            report(1.0, "DFM model ready")

        result_meta: Dict[str, Any] = {
            "model_name": model_name,
            "architecture": architecture,
            "resolution": resolution,
            "iterations": state["iteration"] or target_iterations,
            "src_loss": state["src_loss"],
            "dst_loss": state["dst_loss"],
            "used_generic_dst": used_generic_dst,
            "generic_dst_count": generic_dst_count,
        }
        if generic_dst_warning:
            result_meta["warnings"] = [generic_dst_warning]
        return result_meta
    finally:
        if managed_tmp is not None:
            managed_tmp.cleanup()
