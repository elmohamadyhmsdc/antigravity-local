"""Reface 2.0: Two-Pass GlintR100 Video Engine & Clean MKL/RCT Compositor.

Pass 1 detects faces across the trim range, optionally extracts GlintR100
embeddings (unloading GlintR100 immediately before Pass 2 loads the swapper),
links tracks across scenes, selects tracks holistically by identity, fills 1-4
frame detector dropouts, and applies zero-phase Savitzky-Golay smoothing.

Pass 2 renders frames chronologically through a single-resample CleanFaceCompositor
using MKL/RCT color transfer, DFM celeb_mask*face_mask or dilated region_orig
(never destructive BiSeNet intersection), and XSeg occlusion protection.
"""

from __future__ import annotations

import gc
import subprocess
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor, TimeoutError as FutureTimeout
from datetime import datetime
from fractions import Fraction
from pathlib import Path
from types import SimpleNamespace
from typing import Callable, Dict, List, Optional, Sequence, Set, Tuple

import cv2
import numpy as np

from face_compositor import alignment_matrix, compose_affine, frame_roi, scale_affine, _into_roi
from face_masking import DEFAULT_REGIONS, box_mask, feather_mask, harden_occlusion, region_from_seg
from face_swappers import available_swappers, load_swapper
from ffmpeg_utils import _ffmpeg_exe, mux_audio
from identity import AveragedSource, build_source_from_faceset
from reface_color_transfer import TemporalColorSmoother, apply_color_transfer
from reface_engine import Faceset, RefaceResult
from reface_track_pass import (
    FaceTrack,
    FrameDetection,
    TrackObservation,
    downsample_for_scene_cut,
    interpolate_track_gaps,
    is_scene_cut,
    link_detections_to_tracks,
    select_tracks_by_identity,
    smooth_track_landmarks,
)
from reface_tracking import unit
from reface_video_io import validate_video

SWAPPER_PREFERENCE = ("hyperswap_1b_256", "hyperswap_1c_256", "inswapper_128")
VALID_PRESETS = ("ultrafast", "superfast", "veryfast", "faster", "fast", "medium", "slow", "slower", "veryslow")


def _video_fps(cap) -> float:
    fps = float(cap.get(cv2.CAP_PROP_FPS) or 0.0)
    return fps if np.isfinite(fps) and 1.0 <= fps <= 240.0 else 25.0


def _rate_arg(fps: float) -> str:
    frac = Fraction(float(fps)).limit_denominator(1001)
    return f"{frac.numerator}/{frac.denominator}"


def _unpack_swap_result(got) -> Tuple[Optional[np.ndarray], Optional[np.ndarray]]:
    if isinstance(got, (tuple, list)):
        if len(got) >= 2:
            return got[0], got[1]
        return (got[0] if got else None), None
    return got, None


def _face_height(bbox) -> Optional[float]:
    if bbox is None or len(bbox) < 4:
        return None
    return float(abs(bbox[3] - bbox[1]))


def _to_float_mask(mask: Optional[np.ndarray]) -> Optional[np.ndarray]:
    if mask is None:
        return None
    arr = np.asarray(mask, dtype=np.float32)
    if arr.ndim == 3:
        arr = arr[..., 0]
    if arr.dtype == np.uint8 or arr.max() > 1.0 + 1e-3:
        arr = arr / 255.0
    return np.clip(arr, 0.0, 1.0)


def _elliptical_mask(h: int, w: int) -> np.ndarray:
    mask = np.zeros((h, w), dtype=np.float32)
    cv2.ellipse(
        mask,
        (w // 2, h // 2),
        (max(1, int(w * 0.42)), max(1, int(h * 0.45))),
        0,
        0,
        360,
        1.0,
        -1,
    )
    k = max(3, int(round(min(h, w) * 0.06)) | 1)
    return np.clip(cv2.GaussianBlur(mask, (k, k), 0), 0.0, 1.0)


class CleanFaceCompositor:
    """Single-resample clean compositor for Reface 2.0.

    - Zero-shot swappers: uses dilated BiSeNet `region_orig` (+3%, 0.035 feather),
      never destructive `region_res * region_orig` intersection.
    - DFM models: uses DFM's own `celeb_mask * face_mask` (softly feathered 0.03).
    - Preserves occluders via XSeg (`harden_occlusion`) for both paths.
    - Applies MKL/RCT color transfer with per-track temporal smoothing.
    - Never applies `reface_3d_geometry`, `focus_match` blur, or forced restorer.
    """

    def __init__(
        self,
        masker=None,
        restorer=None,
        *,
        color_transfer: str = "mkl",
        use_parser: bool = True,
        use_occluder: bool = True,
        mask_regions: Optional[Sequence[str]] = None,
        blend: float = 1.0,
        color_alpha: float = 0.35,
        restore_size: int = 512,
        temporal: bool = True,
    ) -> None:
        self.masker = masker
        self.restorer = restorer
        self.color_transfer = color_transfer
        self.use_parser = bool(use_parser)
        self.use_occluder = bool(use_occluder)
        self.mask_regions = list(mask_regions or DEFAULT_REGIONS)
        self.blend = float(np.clip(blend, 0.0, 1.0))
        self.color_alpha = float(color_alpha)
        self.restore_size = int(restore_size)
        self.temporal = bool(temporal)
        self.color_smoother = TemporalColorSmoother()
        self.last_status = "swapped"
        self.last_reason = ""

    def reset(self) -> None:
        """Reset per-track temporal color state (call at video start and scene cuts)."""
        self.color_smoother.reset()

    def unload(self) -> None:
        if self.restorer is not None and hasattr(self.restorer, "unload"):
            self.restorer.unload()
        if self.masker is not None and hasattr(self.masker, "unload"):
            self.masker.unload()
        self.reset()

    def _build_mask(
        self,
        orig_aligned: np.ndarray,
        t_swap_to_ffhq: np.ndarray,
        swap_shape: Tuple[int, int],
        *,
        is_dfm: bool,
        dfm_celeb_mask: Optional[np.ndarray] = None,
        dfm_face_mask: Optional[np.ndarray] = None,
    ) -> np.ndarray:
        size = self.restore_size
        if is_dfm:
            c_m = _to_float_mask(dfm_celeb_mask)
            f_m = _to_float_mask(dfm_face_mask)
            if c_m is not None and f_m is not None:
                if c_m.shape[:2] != f_m.shape[:2]:
                    f_m = cv2.resize(f_m, (c_m.shape[1], c_m.shape[0]), interpolation=cv2.INTER_LINEAR)
                dfm_raw = c_m * f_m
            elif c_m is not None:
                dfm_raw = c_m
            elif f_m is not None:
                dfm_raw = f_m
            else:
                dfm_raw = _elliptical_mask(swap_shape[0], swap_shape[1])

            if dfm_raw.shape[:2] != swap_shape:
                dfm_raw = cv2.resize(dfm_raw, (swap_shape[1], swap_shape[0]), interpolation=cv2.INTER_LINEAR)
            warped_mask = cv2.warpAffine(
                dfm_raw,
                t_swap_to_ffhq,
                (size, size),
                flags=cv2.INTER_LINEAR,
                borderMode=cv2.BORDER_CONSTANT,
                borderValue=0.0,
            )
            k = max(3, int(round(size * 0.03)) | 1)
            mask = np.clip(cv2.GaussianBlur(warped_mask, (k, k), 0), 0.0, 1.0)
        else:
            seg_orig = None
            if self.use_parser and self.masker is not None and hasattr(self.masker, "segment"):
                try:
                    seg_orig = self.masker.segment(orig_aligned)
                except Exception:
                    seg_orig = None
            if seg_orig is not None:
                region_orig = region_from_seg(seg_orig, self.mask_regions)
                if float((region_orig > 0.01).mean()) < 0.005:
                    mask = box_mask(size, size)
                else:
                    # Dilate slightly (+3%) and feather smoothly without BiSeNet intersection shrinkage.
                    mask = feather_mask(region_orig, erode=-0.03, feather=0.035)
            else:
                mask = box_mask(size, size)

        if self.use_occluder and self.masker is not None and hasattr(self.masker, "occlusion_mask"):
            try:
                occ = self.masker.occlusion_mask(orig_aligned)
            except Exception:
                occ = None
            if occ is not None:
                occ_f = np.asarray(occ, dtype=np.float32)
                if occ_f.shape[:2] != (size, size):
                    occ_f = cv2.resize(occ_f, (size, size), interpolation=cv2.INTER_LINEAR)
                mask = mask * harden_occlusion(np.clip(occ_f, 0.0, 1.0))

        return np.clip(mask, 0.0, 1.0).astype(np.float32)

    def composite(
        self,
        frame: np.ndarray,
        aligned_swap: np.ndarray,
        m_swap: np.ndarray,
        kps: np.ndarray,
        *,
        track_id: int = 0,
        native_px: Optional[float] = None,
        original_frame: Optional[np.ndarray] = None,
        is_dfm: bool = False,
        dfm_celeb_mask: Optional[np.ndarray] = None,
        dfm_face_mask: Optional[np.ndarray] = None,
        restore: bool = False,
    ) -> np.ndarray:
        """Composite a swapped face crop onto `frame` using a single resample."""
        self.last_status = "failed"
        self.last_reason = "alignment failed"

        size = self.restore_size
        m_ffhq = alignment_matrix(kps, size)
        if m_ffhq is None:
            return frame

        source_frame = frame if original_frame is None else original_frame
        orig_aligned = cv2.warpAffine(source_frame, m_ffhq, (size, size), borderMode=cv2.BORDER_REPLICATE)

        try:
            t = compose_affine(m_ffhq, m_swap)
        except Exception:
            return frame

        warped = cv2.warpAffine(
            aligned_swap,
            t,
            (size, size),
            flags=cv2.INTER_CUBIC,
            borderMode=cv2.BORDER_REPLICATE,
        )
        ones = np.ones(aligned_swap.shape[:2], dtype=np.float32)
        cov = cv2.warpAffine(ones, t, (size, size), borderValue=0.0)
        cov = np.clip(cv2.GaussianBlur(cov, (0, 0), 2.0), 0.0, 1.0)[..., None]
        placed = np.clip(
            warped.astype(np.float32) * cov + orig_aligned.astype(np.float32) * (1.0 - cov),
            0.0,
            255.0,
        ).astype(np.uint8)

        if restore and not is_dfm and self.restorer is not None and getattr(self.restorer, "available", False):
            try:
                enhanced = self.restorer.enhance(placed)
                if enhanced is not None and enhanced.size > 0:
                    if enhanced.shape[:2] != (size, size):
                        enhanced = cv2.resize(enhanced, (size, size), interpolation=cv2.INTER_LINEAR)
                    placed = enhanced
            except Exception:
                pass

        mask = self._build_mask(
            orig_aligned,
            t,
            aligned_swap.shape[:2],
            is_dfm=is_dfm,
            dfm_celeb_mask=dfm_celeb_mask,
            dfm_face_mask=dfm_face_mask,
        )
        if not np.any(mask > 0.01):
            self.last_status = "skipped"
            self.last_reason = "face is occluded"
            return frame

        placed = apply_color_transfer(
            placed,
            orig_aligned,
            mask,
            mode=self.color_transfer,
            track_id=track_id,
            smoother=self.color_smoother if self.temporal else None,
            alpha=self.color_alpha,
        )

        result = self._paste(frame, placed, mask, m_ffhq, native_px)
        self.last_status = "swapped"
        self.last_reason = ""
        return result

    def _paste(
        self,
        frame: np.ndarray,
        crop: np.ndarray,
        mask: np.ndarray,
        m_ffhq: np.ndarray,
        native_px: Optional[float],
    ) -> np.ndarray:
        size = crop.shape[0]
        im = cv2.invertAffineTransform(m_ffhq)
        if native_px and native_px < size * 0.5:
            f = max(0.25, float(native_px) / size)
            d = max(8, int(size * f))
            crop = cv2.resize(crop, (d, d), interpolation=cv2.INTER_AREA)
            mask = cv2.resize(mask, (d, d), interpolation=cv2.INTER_AREA)
            im = scale_affine(im, d / float(size))

        roi = frame_roi(im, crop.shape[1], crop.shape[0], frame.shape)
        if roi is None:
            return frame
        x0, y0, x1, y1 = roi
        im = _into_roi(im, x0, y0)
        back = cv2.warpAffine(crop, im, (x1 - x0, y1 - y0), borderMode=cv2.BORDER_REPLICATE)
        m_back = cv2.warpAffine(mask, im, (x1 - x0, y1 - y0))
        m_back = np.clip(m_back * self.blend, 0.0, 1.0)[..., None]

        out = frame.copy()
        region = frame[y0:y1, x0:x1].astype(np.float32)
        out[y0:y1, x0:x1] = np.clip(region * (1.0 - m_back) + back.astype(np.float32) * m_back, 0.0, 255.0).astype(
            np.uint8
        )
        return out


def _resolve_swapper_name(requested: str = "auto") -> str:
    have = available_swappers()
    if requested and requested != "auto":
        return requested if requested in have else "inswapper_128"
    return next((n for n in SWAPPER_PREFERENCE if n in have), "inswapper_128")


class RefaceVideoV2Engine:
    """Two-pass Reface 2.0 video & image engine."""

    VERSION = "v2"

    def __init__(
        self,
        output_dir: Optional[str] = None,
        *,
        dfm_path: Optional[str] = None,
        swapper: str = "auto",
        restorer: str = "none",
        restorer_weight: float = 0.5,
        use_parser: bool = True,
        use_occluder: bool = True,
        color_transfer: str = "mkl",
        use_glint_tracking: bool = True,
        landmark_smoothing: str = "zero_phase",
        identity_boost: float = 0.0,
        blend: float = 1.0,
        video_crf: int = 14,
        video_preset: str = "medium",
        restore_size: int = 512,
        # Dependency injection seams for unit testing without GPU/ONNX models:
        detector=None,
        glint_embedder=None,
        swapper_obj=None,
        dfm_obj=None,
        masker=None,
        restorer_obj=None,
    ) -> None:
        if isinstance(video_crf, bool) or not isinstance(video_crf, (int, np.integer)) or not 0 <= video_crf <= 51:
            raise ValueError("Video CRF must be an integer between 0 and 51")
        if video_preset not in VALID_PRESETS:
            raise ValueError("Unsupported video encoder preset")
        if color_transfer not in ("mkl", "rct", "none"):
            raise ValueError(f"Unsupported color_transfer: {color_transfer!r}")
        if landmark_smoothing not in ("zero_phase", "ema", "none"):
            raise ValueError(f"Unsupported landmark_smoothing: {landmark_smoothing!r}")

        self.output_dir = Path(output_dir) if output_dir else Path(tempfile.gettempdir()) / "reface_v2_out"
        self.output_dir.mkdir(parents=True, exist_ok=True)
        self.dfm_path = dfm_path
        self.swapper_requested = swapper
        self.swapper_name = _resolve_swapper_name(swapper)
        self.restorer_name = restorer or "none"
        self.restorer_weight = float(restorer_weight)
        self.use_parser = bool(use_parser)
        self.use_occluder = bool(use_occluder)
        self.color_transfer = color_transfer
        self.use_glint_tracking = bool(use_glint_tracking)
        self.landmark_smoothing = landmark_smoothing
        self.identity_boost = float(np.clip(0.0 if identity_boost is None else identity_boost, 0.0, 1.0))
        self.blend = float(blend)
        self.video_crf = int(video_crf)
        self.video_preset = video_preset
        self.restore_size = int(restore_size)
        self.providers = ["CUDAExecutionProvider", "CPUExecutionProvider"]

        self._injected_detector = detector
        self._injected_glint = glint_embedder
        self._injected_swapper = swapper_obj
        self._injected_dfm = dfm_obj
        self._injected_masker = masker
        self._injected_restorer = restorer_obj

        self.app = None
        self.dfm = dfm_obj
        self.swapper = swapper_obj
        self.masker = masker
        self.restorer = restorer_obj
        self.compositor = CleanFaceCompositor(
            masker=self.masker,
            restorer=self.restorer,
            color_transfer=self.color_transfer,
            use_parser=self.use_parser,
            use_occluder=self.use_occluder,
            blend=self.blend,
            restore_size=self.restore_size,
            temporal=True,
        )
        self._video_encoding = None

    def effective_settings(self) -> dict:
        return {
            "engine": "reface_video_v2",
            "pipeline_version": "v2",
            "swapper": "dfm" if (self.dfm is not None or self.dfm_path) else self.swapper_name,
            "restorer": self.restorer_name if self.restorer_name != "auto" else "none",
            "color_transfer": self.color_transfer,
            "use_glint_tracking": self.use_glint_tracking,
            "landmark_smoothing": self.landmark_smoothing,
            "identity_boost": self.identity_boost,
            "parser": self.use_parser,
            "occluder": self.use_occluder,
            "video_encoding": dict(self._video_encoding) if self._video_encoding else None,
        }

    def unload(self) -> None:
        if self.compositor is not None:
            self.compositor.unload()
        self.app = None
        self.swapper = None
        self.dfm = None
        self.restorer = None
        self.masker = None
        gc.collect()
        try:
            import sys
            torch = sys.modules.get("torch")
            if torch is not None and torch.cuda.is_initialized():
                torch.cuda.empty_cache()
                torch.cuda.ipc_collect()
        except Exception:
            pass

    # ------------------------------------------------------------------ Pass 1

    def _ensure_detector(self):
        if self._injected_detector is not None:
            return self._injected_detector
        if self.app is None:
            from cuda_dll_dirs import add_nvidia_dll_dirs
            add_nvidia_dll_dirs()
            from insightface.app import FaceAnalysis

            self.app = FaceAnalysis(
                name="buffalo_l",
                allowed_modules=["detection", "recognition"],
                providers=self.providers,
            )
            self.app.prepare(ctx_id=0, det_size=(640, 640))
        return self.app

    def _release_detector(self) -> None:
        if self._injected_detector is None:
            self.app = None
            gc.collect()

    def _acquire_glint_embedder(self):
        if not self.use_glint_tracking:
            return None
        if self._injected_glint is not None:
            return self._injected_glint
        from face_embedder_v2 import GlintR100Embedder, available as glint_available

        if not glint_available():
            return None
        return GlintR100Embedder(providers=self.providers)

    def _detect_faces(self, detector, frame: np.ndarray) -> list:
        if callable(detector):
            return list(detector(frame))
        if hasattr(detector, "det_model"):
            from insightface.app.common import Face

            if max(frame.shape[:2]) >= 1600:
                bboxes, kpss = detector.det_model.detect(frame, input_size=[(640, 640), (1280, 1280)], max_num=0)
            else:
                bboxes, kpss = detector.det_model.detect(frame, max_num=0, metric="default")
            rec = getattr(detector, "models", {}).get("recognition")
            faces = []
            for i in range(bboxes.shape[0]):
                face = Face(
                    bbox=bboxes[i, 0:4],
                    kps=kpss[i] if kpss is not None else None,
                    det_score=bboxes[i, 4],
                )
                if rec is not None:
                    rec.get(frame, face)
                faces.append(face)
            return faces
        return list(detector.get(frame))

    def _detect(self, img: np.ndarray, embeddings: bool = False) -> list:
        detector = self._ensure_detector()
        return self._detect_faces(detector, img)

    def _detect_frame(self, detector, glint, frame: np.ndarray, frame_idx: int) -> List[FrameDetection]:
        faces = self._detect_faces(detector, frame)
        if not faces:
            return []
        glint_vecs: List[Optional[np.ndarray]] = [None] * len(faces)
        if glint is not None:
            try:
                glint_vecs = glint.embed_frame_faces(frame, faces)
            except Exception:
                glint_vecs = [None] * len(faces)

        detections: List[FrameDetection] = []
        for face, g_vec in zip(faces, glint_vecs):
            emb = getattr(face, "normed_embedding", None)
            if emb is None:
                emb = getattr(face, "embedding", None)
            detections.append(
                FrameDetection(
                    frame_idx=int(frame_idx),
                    bbox=np.asarray(face.bbox[:4], dtype=np.float32),
                    kps=np.asarray(face.kps, dtype=np.float32) if getattr(face, "kps", None) is not None else None,
                    det_score=float(getattr(face, "det_score", 1.0)),
                    embedding=unit(emb),
                    embedding_v2=unit(g_vec),
                )
            )
        return detections

    # ------------------------------------------------------------------ Pass 2

    def _ensure_pass2_models(self) -> None:
        if self.dfm is None and self.dfm_path:
            from dfm_engine import DFMEngine

            dfm = DFMEngine(self.dfm_path)
            if not dfm.is_loaded():
                raise ValueError(f"Could not load DFM model: {self.dfm_path}")
            self.dfm = dfm

        if self.dfm is None and self.swapper is None:
            if self._injected_swapper is not None:
                self.swapper = self._injected_swapper
            else:
                wanted = _resolve_swapper_name(self.swapper_requested)
                if wanted != "inswapper_128":
                    self.swapper = load_swapper(wanted, self.providers)
                    if self.swapper is not None:
                        self.swapper_name = wanted
                if self.swapper is None:
                    from cuda_dll_dirs import add_nvidia_dll_dirs
                    add_nvidia_dll_dirs()
                    from inswapper_loader import LowMemoryINSwapper

                    model_path = Path(__file__).resolve().parent / "models" / "inswapper_128.onnx"
                    self.swapper = LowMemoryINSwapper(str(model_path), providers=self.providers)
                    self.swapper_name = "inswapper_128"

        if self.masker is None and self._injected_masker is None and (self.use_parser or self.use_occluder):
            from face_masking import FaceMasker

            self.masker = FaceMasker(
                providers=self.providers,
                load_parser=self.use_parser and (self.dfm is None),
                load_occluder=self.use_occluder,
            )

        if self.restorer is None and self._injected_restorer is None:
            if self.dfm is None and self.restorer_name not in ("none", "auto", "__disabled__"):
                from face_restore import FaceRestorer

                self.restorer = FaceRestorer(
                    model_name=self.restorer_name,
                    providers=self.providers,
                    weight=self.restorer_weight,
                )

        self.compositor.masker = self.masker
        self.compositor.restorer = self.restorer

    def _boosted_source(self, source: AveragedSource, obs_embedding: Optional[np.ndarray]) -> AveragedSource:
        if self.identity_boost <= 0.0 or obs_embedding is None:
            return source
        c = 0.35 * self.identity_boost
        src_vec = np.asarray(source.normed_embedding, dtype=np.float32)
        tgt_vec = np.asarray(obs_embedding, dtype=np.float32)
        return AveragedSource(src_vec * (1.0 + c) - tgt_vec * c)

    def _swap_one(
        self,
        canvas: np.ndarray,
        orig_frame: np.ndarray,
        obs: TrackObservation,
        source: Optional[AveragedSource],
        track_id: int,
    ) -> Tuple[np.ndarray, str, str]:
        if obs.kps is None:
            return canvas, "failed", "missing landmarks"
        if self.dfm is not None:
            from dfm_engine import align_face

            aligned, m_swap = align_face(orig_frame, obs.kps, output_size=self.dfm.resolution, face_type="whole_face")
            dfm_res = self.dfm.swap_face(aligned)
            if not dfm_res.success or dfm_res.swapped_face is None:
                return canvas, "failed", dfm_res.message or "DFM swap failed"
            updated = self.compositor.composite(
                canvas,
                dfm_res.swapped_face,
                m_swap,
                obs.kps,
                track_id=track_id,
                native_px=_face_height(obs.bbox),
                original_frame=orig_frame,
                is_dfm=True,
                dfm_celeb_mask=dfm_res.celeb_mask,
                dfm_face_mask=dfm_res.face_mask,
                restore=False,
            )
            return updated, self.compositor.last_status, self.compositor.last_reason

        if source is None:
            return canvas, "failed", "missing source identity"
        face_obj = SimpleNamespace(
            bbox=obs.bbox,
            kps=obs.kps,
            det_score=obs.det_score,
            embedding=obs.embedding,
            normed_embedding=obs.embedding,
        )
        active_source = source.for_face(face_obj, track_id) if hasattr(source, "for_face") else source
        boosted = self._boosted_source(active_source, obs.embedding)
        crop, m_swap = _unpack_swap_result(self.swapper.get(orig_frame, face_obj, boosted, paste_back=False))
        if m_swap is None:
            if not isinstance(crop, np.ndarray) or crop.shape != orig_frame.shape:
                return canvas, "failed", "swapper returned no crop affine"
            m_swap = alignment_matrix(obs.kps, self.restore_size)
            if m_swap is None:
                return canvas, "failed", "invalid face landmarks"
            crop = cv2.warpAffine(crop, m_swap, (self.restore_size, self.restore_size), borderMode=cv2.BORDER_REPLICATE)

        should_restore = self.restorer is not None and getattr(self.restorer, "available", False)
        updated = self.compositor.composite(
            canvas,
            crop,
            m_swap,
            obs.kps,
            track_id=track_id,
            native_px=_face_height(obs.bbox),
            original_frame=orig_frame,
            is_dfm=False,
            restore=should_restore,
        )
        return updated, self.compositor.last_status, self.compositor.last_reason

    # ------------------------------------------------------------------ Encoder

    def _open_writer(self, out_path: Path, fps: float, w: int, h: int):
        log = tempfile.TemporaryFile()
        try:
            command = [
                _ffmpeg_exe(),
                "-y",
                "-loglevel",
                "error",
                "-f",
                "rawvideo",
                "-pix_fmt",
                "bgr24",
                "-s",
                f"{w}x{h}",
                "-r",
                _rate_arg(fps),
                "-i",
                "-",
                "-an",
                "-vf",
                "pad=ceil(iw/2)*2:ceil(ih/2)*2",
                "-c:v",
                "libx264",
                "-preset",
                self.video_preset,
                "-crf",
                str(self.video_crf),
                "-pix_fmt",
                "yuv420p",
                str(out_path),
            ]
            proc = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=log)
            proc._reface_log = log
            proc._reface_writer = ThreadPoolExecutor(max_workers=1, thread_name_prefix="encode_v2")
            self._video_encoding = {
                "codec": "libx264",
                "crf": self.video_crf,
                "preset": self.video_preset,
                "pixel_format": "yuv420p",
            }
            return None, proc
        except OSError:
            log.close()
            if w % 2 or h % 2:
                raise ValueError("FFmpeg is required for video frames with odd dimensions")
            writer = cv2.VideoWriter(str(out_path), cv2.VideoWriter_fourcc(*"mp4v"), fps, (w, h))
            if not writer.isOpened():
                writer.release()
                raise OSError("Could not open the video encoder")
            self._video_encoding = {"codec": "mp4v", "pixel_format": "yuv420p"}
            return writer, None

    def _write(self, writer, proc, frame: np.ndarray) -> None:
        if proc is not None:
            if proc.poll() is not None:
                raise OSError("FFmpeg stopped before the video was rendered")
            pixels = np.ascontiguousarray(frame).tobytes()

            def _send():
                written = proc.stdin.write(pixels)
                proc.stdin.flush()
                return written

            pool = getattr(proc, "_reface_writer", None)
            try:
                written = pool.submit(_send).result(timeout=60) if pool else _send()
            except FutureTimeout as exc:
                proc.kill()
                proc.wait(timeout=10)
                raise OSError("The video encoder stopped accepting frames") from exc
            if written != len(pixels):
                raise OSError("The encoder accepted an incomplete video frame")
        elif writer is not None and writer.isOpened():
            writer.write(frame)
        else:
            raise OSError("The video encoder is not open")

    def _close_writer(self, writer, proc) -> None:
        if proc is None:
            if writer is not None:
                writer.release()
            return
        try:
            proc.stdin.close()
            code = proc.wait(timeout=60)
            if code:
                log = getattr(proc, "_reface_log", None)
                error = ""
                if log is not None:
                    log.seek(0, 2)
                    log.seek(max(0, log.tell() - 4096))
                    error = log.read().decode("utf-8", errors="replace")
                raise OSError(f"Video encoder failed ({code}): {error}")
        finally:
            self._abort_writer(None, proc)

    @staticmethod
    def _abort_writer(writer, proc) -> None:
        if writer is not None:
            writer.release()
        if proc is not None:
            if proc.poll() is None:
                proc.kill()
                proc.wait(timeout=10)
            try:
                if proc.stdin and not proc.stdin.closed:
                    proc.stdin.close()
            except (OSError, ValueError):
                pass
            if proc.poll() is None:
                proc.kill()
                proc.wait(timeout=10)
            pool = getattr(proc, "_reface_writer", None)
            if pool is not None:
                pool.shutdown(wait=True)
            log = getattr(proc, "_reface_log", None)
            if log is not None:
                log.close()

    # ------------------------------------------------------------------ Public API

    def reface_image_v2(
        self,
        target_image_path: str,
        faceset: Optional[Faceset],
        target_face_indices: Optional[List[int]] = None,
        target_face_embeddings: Optional[list] = None,
        **_ignore,
    ) -> RefaceResult:
        """Swap faces on a single image using CleanFaceCompositor (MKL/RCT, no BiSeNet shrinkage)."""
        ts = datetime.now().strftime("%Y%m%d_%H%M%S_%f")
        try:
            target = cv2.imread(str(target_image_path))
            if target is None:
                return RefaceResult(False, None, f"Could not load: {target_image_path}")

            source = build_source_from_faceset(faceset) if faceset is not None else None
            if source is None and self.dfm is None and not self.dfm_path:
                return RefaceResult(False, None, "Faceset has no usable source faces")

            detector = self._ensure_detector()
            dets = self._detect_frame(detector, None, target, 0)
            self._release_detector()
            if not dets:
                return RefaceResult(False, None, "No faces detected in target")

            chosen: List[Tuple[int, FrameDetection]] = []
            if target_face_indices is not None and target_face_embeddings:
                refs = np.stack([unit(e) for e in target_face_embeddings], axis=0)
                sel = set(int(i) for i in target_face_indices)
                oth = [i for i in range(len(refs)) if i not in sel]
                for idx, det in enumerate(dets):
                    if det.embedding is None:
                        continue
                    scores = refs @ det.embedding
                    best = int(np.argmax(scores))
                    best_oth = float(max(scores[i] for i in oth)) if oth else -1.0
                    if best in sel and float(scores[best]) >= 0.35 and (not oth or float(scores[best]) - best_oth >= 0.05):
                        chosen.append((idx, det))
            elif target_face_indices is not None:
                for i in target_face_indices:
                    if 0 <= i < len(dets):
                        chosen.append((i, dets[i]))
            else:
                chosen = list(enumerate(dets))

            if not chosen:
                return RefaceResult(False, None, "None of the selected faces were found in the target")

            self._ensure_pass2_models()
            self.compositor.temporal = False
            self.compositor.reset()

            orig = target.copy()
            result = target.copy()
            swapped = skipped = failed = 0
            for tid, det in chosen:
                obs = TrackObservation(
                    frame_idx=0,
                    bbox=det.bbox,
                    kps=det.kps,
                    det_score=det.det_score,
                    embedding=det.embedding,
                )
                result, status, _ = self._swap_one(result, orig, obs, source, track_id=tid)
                if status == "swapped":
                    swapped += 1
                elif status == "skipped":
                    skipped += 1
                else:
                    failed += 1

            if swapped == 0:
                return RefaceResult(False, None, "No faces were swapped in the target photo", 0)

            out_path = self.output_dir / f"refaced_v2_{ts}.png"
            if not cv2.imwrite(str(out_path), result):
                raise OSError("Could not save the result photo")

            details = {
                "pipeline_version": "v2",
                "color_transfer": self.color_transfer,
                "faces_swapped": swapped,
                "faces_skipped": skipped,
                "faces_failed": failed,
                "faces_degraded": 0,
                "settings": self.effective_settings(),
            }
            return RefaceResult(True, str(out_path), f"Reface 2.0 complete ({swapped}/{len(chosen)} faces)", swapped, details)
        except Exception as exc:
            return RefaceResult(False, None, f"Error: {exc}")

    def reface_video(
        self,
        target_video_path: str,
        faceset: Optional[Faceset],
        target_face_indices: Optional[List[int]] = None,
        progress_callback: Optional[Callable[[int, int], Optional[bool]]] = None,
        status_callback: Optional[Callable[[float, str], None]] = None,
        stop_callback: Optional[Callable[[], bool]] = None,
        start_time: float = 0.0,
        end_time: Optional[float] = None,
        target_face_embeddings: Optional[list] = None,
        resume_from_frame: int = 0,
        finalize: bool = True,
        **_ignore,
    ) -> RefaceResult:
        """Render `[start_time, end_time)` via 2-Pass GlintR100 tracking + CleanFaceCompositor."""
        ts = datetime.now().strftime("%Y%m%d_%H%M%S_%f")
        cap = writer = proc = None
        try:
            source = build_source_from_faceset(faceset) if faceset is not None else None
            if source is None and self.dfm is None and not self.dfm_path:
                return RefaceResult(False, None, "Faceset has no usable source faces")

            cap = cv2.VideoCapture(str(target_video_path))
            if not cap.isOpened():
                return RefaceResult(False, None, f"Could not open: {target_video_path}")

            fps = _video_fps(cap)
            total = int(cap.get(cv2.CAP_PROP_FRAME_COUNT))
            if total <= 0:
                total = 10 ** 9

            start_frame = max(0, min(int(round(start_time * fps)) if start_time > 0 else 0, max(total - 1, 0)))
            end_frame = min(int(round(end_time * fps)), total) if (end_time and end_time > 0) else total
            end_frame = max(start_frame + 1, min(end_frame, total))
            first = min(start_frame + max(0, int(resume_from_frame or 0)), end_frame)
            n_target = end_frame - first
            if n_target <= 0:
                cap.release()
                return RefaceResult(True, None, "V2 video: nothing left to render", 0)

            # ---- PASS 1: Detection, GlintR100 embedding, track linking, identity lock, gap fill, smoothing ----
            if status_callback is not None:
                status_callback(0.0, "Analyzing video tracks")

            frame_detections: Dict[int, List[FrameDetection]] = {}
            scene_cuts: List[int] = []
            glint_used = False
            stopped_in_pass1 = False
            pass1_span = max(1, end_frame - start_frame)

            detector = self._ensure_detector()
            glint = self._acquire_glint_embedder()
            glint_used = glint is not None
            try:
                if start_frame > 0:
                    cap.set(cv2.CAP_PROP_POS_FRAMES, start_frame)
                prev_small = None
                for offset in range(end_frame - start_frame):
                    f_idx = start_frame + offset
                    ok, frame = cap.read()
                    if not ok:
                        break
                    small = downsample_for_scene_cut(frame)
                    if is_scene_cut(prev_small, small):
                        scene_cuts.append(f_idx)
                    prev_small = small
                    frame_detections[f_idx] = self._detect_frame(detector, glint, frame, f_idx)
                    if status_callback is not None and (offset % 3 == 0 or offset == pass1_span - 1):
                        status_callback(min(0.25, 0.25 * (offset + 1) / pass1_span), "Analyzing video tracks")
                    if stop_callback is not None and stop_callback():
                        stopped_in_pass1 = True
                        break
            finally:
                if glint is not None and hasattr(glint, "unload"):
                    glint.unload()
                glint = None
                self._release_detector()

            if stopped_in_pass1:
                cap.release()
                cap = None
                return RefaceResult(
                    True,
                    None,
                    "V2 video stopped during analysis",
                    0,
                    {"pipeline_version": "v2", "frames_done": 0, "glint_tracking_used": glint_used},
                )

            tracks = link_detections_to_tracks(frame_detections, scene_cuts=scene_cuts, max_gap_frames=4)
            select_tracks_by_identity(
                tracks,
                target_face_embeddings,
                target_face_indices,
                use_glint_consensus=self.use_glint_tracking,
            )
            interpolate_track_gaps(tracks, scene_cuts=scene_cuts, max_gap_frames=4, only_selected=True)
            smooth_track_landmarks(tracks, scene_cuts=scene_cuts, mode=self.landmark_smoothing)

            selected_tracks = [t for t in tracks if t.selected]
            frames_interpolated = sum(1 for t in selected_tracks for o in t.observations if o.interpolated)

            # Longest contiguous unswapped/interpolated gap inside [first, end_frame)
            frame_map: Dict[int, List[Tuple[FaceTrack, TrackObservation]]] = {}
            for tr in selected_tracks:
                for obs in tr.observations:
                    frame_map.setdefault(obs.frame_idx, []).append((tr, obs))

            longest_gap = 0
            cur_gap = 0
            for f_idx in range(first, end_frame):
                if f_idx in frame_map:
                    cur_gap = 0
                else:
                    cur_gap += 1
                    if cur_gap > longest_gap:
                        longest_gap = cur_gap

            # ---- PASS 2: Chronological render with CleanFaceCompositor + FFmpeg pipe ----
            self._ensure_pass2_models()
            self.compositor.temporal = True
            self.compositor.reset()

            name = f"refaced_v2_video_{ts}.mp4" if finalize else f"refaced_v2_part_{ts}_{first}.mp4"
            out_path = self.output_dir / name
            cut_set: Set[int] = set(scene_cuts)

            cap.set(cv2.CAP_PROP_POS_FRAMES, first)
            processed = 0
            swaps = 0
            frames_swapped = 0
            faces_skipped = 0
            faces_failed = 0
            stopped = False

            for offset in range(n_target):
                f_idx = first + offset
                ok, frame = cap.read()
                if not ok:
                    break
                if f_idx in cut_set:
                    self.compositor.reset()
                if writer is None and proc is None:
                    writer, proc = self._open_writer(out_path, fps, frame.shape[1], frame.shape[0])

                orig = frame.copy()
                canvas = frame
                frame_had_swap = False
                for tr, obs in frame_map.get(f_idx, ()):
                    canvas, status, _ = self._swap_one(canvas, orig, obs, source, track_id=tr.track_id)
                    if status == "swapped":
                        swaps += 1
                        frame_had_swap = True
                    elif status == "skipped":
                        faces_skipped += 1
                    else:
                        faces_failed += 1
                if frame_had_swap:
                    frames_swapped += 1

                self._write(writer, proc, canvas)
                processed += 1
                if status_callback is not None and (processed % 3 == 0 or processed == n_target):
                    status_callback(min(0.98, 0.25 + 0.73 * processed / max(1, n_target)), "Rendering video")
                if progress_callback is not None and progress_callback(processed, n_target) is False:
                    stopped = True
                    break
                if stop_callback is not None and stop_callback():
                    stopped = True
                    break

            cap.release()
            cap = None
            self._close_writer(writer, proc)
            writer = proc = None

            if processed == 0:
                return RefaceResult(False, None, "Could not read any frame of the video")
            if not stopped and total != 10 ** 9 and processed != n_target:
                raise ValueError("The source video ended before the requested range was rendered")

            validate_video(out_path, processed, fps)
            if finalize and swaps == 0:
                raise ValueError("No faces were swapped in this video")
            if finalize:
                mux_audio(out_path, str(target_video_path), start_time, end_time)
                validate_video(out_path, processed, fps)

            if progress_callback is not None and not stopped:
                progress_callback(processed, processed)

            details = {
                "pipeline_version": "v2",
                "tracks_total": len(tracks),
                "tracks_selected": len(selected_tracks),
                "frames_interpolated": frames_interpolated,
                "frames_swapped": frames_swapped,
                "frames_done": processed,
                "frames_recovered": frames_interpolated,
                "longest_gap_frames": longest_gap,
                "color_transfer": self.color_transfer,
                "landmark_smoothing": self.landmark_smoothing,
                "glint_tracking_used": glint_used,
                "faces_swapped": swaps,
                "faces_skipped": faces_skipped,
                "faces_failed": faces_failed,
                "faces_degraded": 0,
                "settings": self.effective_settings(),
            }
            msg = f"V2 video {'stopped' if stopped else 'complete'} ({swaps} swaps in {processed} frames)"
            return RefaceResult(True, str(out_path), msg, swaps, details)
        except Exception as exc:
            return RefaceResult(False, None, f"Error: {exc}")
        finally:
            if cap is not None:
                cap.release()
            self._abort_writer(writer, proc)


def reface_image_v2(
    target_image_path: str,
    faceset: Optional[Faceset],
    target_face_indices: Optional[List[int]] = None,
    target_face_embeddings: Optional[list] = None,
    **engine_kwargs,
) -> RefaceResult:
    """Convenience entry point for still-photo Reface 2.0 (CleanFaceCompositor)."""
    engine = RefaceVideoV2Engine(**engine_kwargs)
    try:
        return engine.reface_image_v2(
            target_image_path,
            faceset,
            target_face_indices=target_face_indices,
            target_face_embeddings=target_face_embeddings,
        )
    finally:
        engine.unload()
