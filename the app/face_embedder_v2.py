"""Secondary high-accuracy face identity embedder using GlintR100 (glintr100.onnx).

Purely additive alongside buffalo_l@1 (w600k_r50). Never imported or used by Reface or database.py.
"""

from __future__ import annotations

import gc
from pathlib import Path
from typing import Any, List, Optional, Sequence, Tuple, Union

import cv2
import numpy as np

MODEL_ID = "glintr100@1"
EMBEDDING_DIM = 512
INPUT_SIZE = 112
MAX_BATCH = 64
GPU_MAX_BATCH = 16
DEFAULT_MODEL_PATH = Path(__file__).resolve().parent / "models" / "eval" / "glintr100.onnx"

# Standard InsightFace ArcFace 112x112 5-point reference template
# (left eye, right eye, nose tip, left mouth corner, right mouth corner).
ARCFACE_DST_112 = np.array(
    [
        [38.2946, 51.6963],
        [73.5318, 51.5014],
        [56.0252, 71.7366],
        [41.5493, 92.3655],
        [70.7299, 92.2041],
    ],
    dtype=np.float32,
)


def available(model_path: Union[str, Path] = DEFAULT_MODEL_PATH) -> bool:
    """Return True when the GlintR100 ONNX model file is present on disk."""
    return Path(model_path).is_file()


def _to_bgr(image: np.ndarray) -> np.ndarray:
    if image is None or not isinstance(image, np.ndarray) or image.size == 0:
        raise ValueError("Empty face image")
    if image.ndim == 2:
        return cv2.cvtColor(image, cv2.COLOR_GRAY2BGR)
    if image.ndim == 3 and image.shape[2] == 4:
        return cv2.cvtColor(image, cv2.COLOR_BGRA2BGR)
    if image.ndim != 3 or image.shape[2] != 3:
        raise ValueError(f"Expected HxWx3 BGR image, got shape {image.shape}")
    return image


def align_face_112(bgr_image: np.ndarray, kps_5x2: Optional[np.ndarray]) -> np.ndarray:
    """Align a face image to 112x112 using 5 landmarks (or resize fallback) and normalize for GlintR100.

    Returns a contiguous float32 NCHW tensor of shape (3, 112, 112) in RGB order scaled to [-1, 1].
    """
    bgr = _to_bgr(bgr_image)
    aligned: Optional[np.ndarray] = None
    if kps_5x2 is not None:
        src = np.asarray(kps_5x2, dtype=np.float32)
        if src.shape == (5, 2) and np.isfinite(src).all() and np.ptp(src, axis=0).max() > 1.0:
            matrix, _ = cv2.estimateAffinePartial2D(src, ARCFACE_DST_112, method=cv2.LMEDS)
            if matrix is not None and np.isfinite(matrix).all():
                aligned = cv2.warpAffine(
                    bgr,
                    matrix,
                    (INPUT_SIZE, INPUT_SIZE),
                    flags=cv2.INTER_LINEAR,
                    borderMode=cv2.BORDER_CONSTANT,
                    borderValue=0.0,
                )
    if aligned is None:
        h, w = bgr.shape[:2]
        interp = cv2.INTER_AREA if min(h, w) >= INPUT_SIZE else cv2.INTER_LINEAR
        aligned = cv2.resize(bgr, (INPUT_SIZE, INPUT_SIZE), interpolation=interp)

    rgb = cv2.cvtColor(aligned, cv2.COLOR_BGR2RGB)
    chw = ((rgb.astype(np.float32) - 127.5) / 127.5).transpose(2, 0, 1)
    return np.ascontiguousarray(chw, dtype=np.float32)


def _l2_normalize_rows(vectors: np.ndarray) -> np.ndarray:
    arr = np.asarray(vectors, dtype=np.float32)
    norms = np.linalg.norm(arr, axis=1, keepdims=True)
    safe = np.where(norms > 1e-12, norms, 1.0)
    out = np.where(norms > 1e-12, arr / safe, 0.0)
    return np.ascontiguousarray(out, dtype="<f4")


def _crop_bbox(bgr: np.ndarray, bbox: Any) -> Optional[np.ndarray]:
    if bbox is None:
        return None
    box = np.asarray(bbox, dtype=np.float32).reshape(-1)
    if box.shape[0] < 4 or not np.isfinite(box[:4]).all():
        return None
    h, w = bgr.shape[:2]
    x1 = max(0, min(w - 1, int(np.floor(box[0]))))
    y1 = max(0, min(h - 1, int(np.floor(box[1]))))
    x2 = max(x1 + 1, min(w, int(np.ceil(box[2]))))
    y2 = max(y1 + 1, min(h, int(np.ceil(box[3]))))
    crop = bgr[y1:y2, x1:x2]
    return crop if crop.size > 0 else None


class GlintR100Embedder:
    """Lazy-loading ONNXRuntime wrapper for GlintR100 512-d face embeddings."""

    model_id = MODEL_ID
    embedding_dim = EMBEDDING_DIM

    def __init__(
        self,
        model_path: Union[str, Path] = DEFAULT_MODEL_PATH,
        providers: Optional[Sequence[Any]] = None,
    ):
        self.model_path = Path(model_path)
        self._providers = list(providers) if providers is not None else None
        self._session = None
        self._input_name: Optional[str] = None
        self._output_name: Optional[str] = None

    @staticmethod
    def available(model_path: Union[str, Path] = DEFAULT_MODEL_PATH) -> bool:
        return available(model_path)

    @property
    def loaded(self) -> bool:
        return self._session is not None

    def _ensure_session(self) -> None:
        if self._session is not None:
            return
        if not self.model_path.is_file():
            raise FileNotFoundError(f"GlintR100 model not found: {self.model_path}")
        try:
            from cuda_dll_dirs import add_nvidia_dll_dirs
            add_nvidia_dll_dirs()
        except ImportError:
            pass
        import onnxruntime as ort
        from onnx_providers import create_inference_session, safe_session_options

        # glintr100.onnx declares static output [1, 512] but emits [N, 512] at runtime; silence harmless warning.
        if self._providers is None:
            self._session = create_inference_session(
                str(self.model_path), mem_limit_mb=768, log_severity_level=3
            )
        else:
            opts = safe_session_options(log_severity_level=3)
            avail = set(ort.get_available_providers())
            chosen = [
                p for p in self._providers
                if (p[0] if isinstance(p, tuple) else p) in avail
            ] or ["CPUExecutionProvider"]
            self._session = ort.InferenceSession(str(self.model_path), sess_options=opts, providers=chosen)
        self._input_name = self._session.get_inputs()[0].name
        self._output_name = self._session.get_outputs()[0].name

    def embed_batch(
        self,
        crops_with_kps: Sequence[Tuple[np.ndarray, Optional[np.ndarray]]],
        *,
        flip_tta: bool = True,
    ) -> np.ndarray:
        """Compute L2-normalized (N, 512) float32 embeddings for aligned/resized face crops."""
        if not crops_with_kps:
            return np.zeros((0, EMBEDDING_DIM), dtype="<f4")
        self._ensure_session()
        assert self._session is not None
        active_providers = self._session.get_providers() if hasattr(self._session, "get_providers") else []
        max_batch = GPU_MAX_BATCH if "CUDAExecutionProvider" in active_providers else MAX_BATCH
        chunk_size = max(1, max_batch // 2) if flip_tta else max_batch
        chunks: List[np.ndarray] = []
        for start in range(0, len(crops_with_kps), chunk_size):
            batch_items = crops_with_kps[start : start + chunk_size]
            aligned = [align_face_112(img, kps) for img, kps in batch_items]
            if flip_tta:
                flipped = [np.ascontiguousarray(a[:, :, ::-1], dtype=np.float32) for a in aligned]
                tensor = np.stack(aligned + flipped, axis=0)
                raw = self._session.run([self._output_name], {self._input_name: tensor})[0]
                arr = np.asarray(raw, dtype=np.float32).reshape(len(batch_items) * 2, EMBEDDING_DIM)
                n = len(batch_items)
                orig_v = _l2_normalize_rows(arr[:n])
                flip_v = _l2_normalize_rows(arr[n:])
                chunks.append(_l2_normalize_rows(orig_v + flip_v))
            else:
                tensor = np.stack(aligned, axis=0)
                raw = self._session.run([self._output_name], {self._input_name: tensor})[0]
                arr = np.asarray(raw, dtype=np.float32).reshape(len(batch_items), EMBEDDING_DIM)
                chunks.append(_l2_normalize_rows(arr))
        return np.ascontiguousarray(np.concatenate(chunks, axis=0), dtype="<f4")

    def embed_frame_faces(self, bgr_image: np.ndarray, faces: Sequence[Any]) -> List[Optional[np.ndarray]]:
        """Align and embed each detected face in `bgr_image` using its full-frame pixel `kps`."""
        if not faces:
            return []
        bgr = _to_bgr(bgr_image)
        valid_indices: List[int] = []
        batch_inputs: List[Tuple[np.ndarray, Optional[np.ndarray]]] = []
        for idx, face in enumerate(faces):
            kps = getattr(face, "kps", None)
            if kps is not None:
                arr = np.asarray(kps, dtype=np.float32)
                if arr.shape == (5, 2) and np.isfinite(arr).all() and np.ptp(arr, axis=0).max() > 1.0:
                    valid_indices.append(idx)
                    batch_inputs.append((bgr, arr))
                    continue
            crop = _crop_bbox(bgr, getattr(face, "bbox", None))
            if crop is not None:
                valid_indices.append(idx)
                batch_inputs.append((crop, None))

        results: List[Optional[np.ndarray]] = [None] * len(faces)
        if not batch_inputs:
            return results
        vectors = self.embed_batch(batch_inputs)
        for idx, vec in zip(valid_indices, vectors):
            if np.isfinite(vec).all() and float(np.linalg.norm(vec)) > 0.0:
                results[idx] = vec
        return results

    def unload(self) -> None:
        """Release the ONNX session and run garbage collection."""
        self._session = None
        self._input_name = None
        self._output_name = None
        gc.collect()
