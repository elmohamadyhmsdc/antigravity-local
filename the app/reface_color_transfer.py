"""Pure NumPy/OpenCV color transfer algorithms for Reface 2.0.

Implements Monge-Kantorovich Linear (MKL) covariance transfer and Reinhard LAB
mean/std transfer (RCT) over masked face pixels, with per-track temporal EMA
smoothing on target statistics so video lighting transitions never flicker.
Zero GPU or model dependencies.
"""

from __future__ import annotations

from typing import Dict, Optional, Tuple

import cv2
import numpy as np

COLOR_TRANSFER_MODES = ("mkl", "rct", "none")
_MKL_EIG_FLOOR = 1e-5
_MIN_MASK_PIXELS = 16


def _prepare_mask(mask: Optional[np.ndarray], shape: Tuple[int, int]) -> Optional[np.ndarray]:
    if mask is None:
        return None
    m = np.asarray(mask, dtype=np.float32)
    if m.ndim == 3:
        m = m[..., 0]
    if m.shape[:2] != shape:
        m = cv2.resize(m, (shape[1], shape[0]), interpolation=cv2.INTER_LINEAR)
    sel = m > 0.5
    if int(sel.sum()) < _MIN_MASK_PIXELS:
        return None
    return sel


def _match_target_shape(target_bgr: np.ndarray, shape: Tuple[int, int]) -> np.ndarray:
    if target_bgr.shape[:2] == shape:
        return target_bgr
    return cv2.resize(target_bgr, (shape[1], shape[0]), interpolation=cv2.INTER_LINEAR)


def _sample_pixels(img: np.ndarray, sel: Optional[np.ndarray]) -> np.ndarray:
    if sel is not None:
        return img[sel].astype(np.float64)
    return img.reshape(-1, 3).astype(np.float64)


def _compute_mean_cov(samples: np.ndarray) -> Tuple[np.ndarray, np.ndarray]:
    mean = samples.mean(axis=0)
    if samples.shape[0] < 2:
        return mean, np.zeros((3, 3), dtype=np.float64)
    centered = samples - mean
    cov = (centered.T @ centered) / float(samples.shape[0])
    cov = 0.5 * (cov + cov.T)
    return mean, cov


def _mkl_matrix(cov_s: np.ndarray, cov_t: np.ndarray, eps: float = _MKL_EIG_FLOOR) -> np.ndarray:
    """Compute the Monge-Kantorovich optimal linear transport matrix T."""
    eig_s, vec_s = np.linalg.eigh(0.5 * (cov_s + cov_s.T))
    eig_s = np.maximum(eig_s, eps)
    sqrt_s = np.sqrt(eig_s)
    cov_s_sqrt = (vec_s * sqrt_s) @ vec_s.T
    cov_s_inv_sqrt = (vec_s / sqrt_s) @ vec_s.T

    inner = cov_s_sqrt @ (0.5 * (cov_t + cov_t.T)) @ cov_s_sqrt
    inner = 0.5 * (inner + inner.T)
    eig_c, vec_c = np.linalg.eigh(inner)
    eig_c = np.maximum(eig_c, 0.0)
    inner_sqrt = (vec_c * np.sqrt(eig_c)) @ vec_c.T

    transform = cov_s_inv_sqrt @ inner_sqrt @ cov_s_inv_sqrt
    return 0.5 * (transform + transform.T)


class TemporalColorSmoother:
    """Per-track EMA smoother for target color distribution statistics."""

    def __init__(self) -> None:
        self._state: Dict[Tuple[int, str], Tuple[np.ndarray, np.ndarray]] = {}

    def reset(self, track_id: Optional[int] = None) -> None:
        """Clear temporal color statistics for one track or all tracks."""
        if track_id is None:
            self._state.clear()
            return
        tid = int(track_id)
        for key in [k for k in self._state if k[0] == tid]:
            self._state.pop(key, None)

    def smooth(
        self,
        track_id: int,
        mode: str,
        stat_a: np.ndarray,
        stat_b: np.ndarray,
        alpha: float = 0.35,
    ) -> Tuple[np.ndarray, np.ndarray]:
        """Exponentially smooth `(stat_a, stat_b)` for `(track_id, mode)`."""
        key = (int(track_id), str(mode))
        a = float(np.clip(alpha, 0.0, 1.0))
        cur_a = np.asarray(stat_a, dtype=np.float64)
        cur_b = np.asarray(stat_b, dtype=np.float64)
        prev = self._state.get(key)
        if prev is None or prev[0].shape != cur_a.shape or prev[1].shape != cur_b.shape:
            self._state[key] = (cur_a.copy(), cur_b.copy())
            return cur_a, cur_b
        out_a = a * cur_a + (1.0 - a) * prev[0]
        out_b = a * cur_b + (1.0 - a) * prev[1]
        self._state[key] = (out_a.copy(), out_b.copy())
        return out_a, out_b


def _apply_mkl_with_stats(
    source_bgr: np.ndarray,
    target_bgr: np.ndarray,
    mask: Optional[np.ndarray],
    track_id: int = 0,
    smoother: Optional[TemporalColorSmoother] = None,
    alpha: float = 0.35,
) -> np.ndarray:
    if source_bgr is None or source_bgr.size == 0 or target_bgr is None or target_bgr.size == 0:
        raise ValueError("Source and target images must be non-empty.")
    h, w = source_bgr.shape[:2]
    target_matched = _match_target_shape(target_bgr, (h, w))
    sel = _prepare_mask(mask, (h, w))

    src_f = source_bgr.astype(np.float64) / 255.0
    tgt_f = target_matched.astype(np.float64) / 255.0

    src_samples = _sample_pixels(src_f, sel)
    tgt_samples = _sample_pixels(tgt_f, sel)

    mu_s, cov_s = _compute_mean_cov(src_samples)
    mu_t, cov_t = _compute_mean_cov(tgt_samples)

    if smoother is not None:
        mu_t, cov_t = smoother.smooth(track_id, "mkl", mu_t, cov_t, alpha=alpha)

    transform = _mkl_matrix(cov_s, cov_t, eps=_MKL_EIG_FLOOR)
    flat = src_f.reshape(-1, 3)
    transferred = (flat - mu_s) @ transform + mu_t
    if not np.isfinite(transferred).all():
        transferred = np.nan_to_num(transferred, nan=0.0, posinf=1.0, neginf=0.0)
    out = np.clip(transferred.reshape(h, w, 3) * 255.0, 0.0, 255.0).round().astype(np.uint8)
    return out


def color_transfer_mkl(
    source_bgr: np.ndarray,
    target_bgr: np.ndarray,
    mask: Optional[np.ndarray] = None,
) -> np.ndarray:
    """Monge-Kantorovich Linear color transfer from `target_bgr` onto `source_bgr`.

    Statistics are computed over `mask > 0.5` (with an eigenvalue floor of 1e-5
    so constant-color crops never produce NaNs) and applied across the crop.
    """
    return _apply_mkl_with_stats(source_bgr, target_bgr, mask)


def _apply_rct_with_stats(
    source_bgr: np.ndarray,
    target_bgr: np.ndarray,
    mask: Optional[np.ndarray],
    track_id: int = 0,
    smoother: Optional[TemporalColorSmoother] = None,
    alpha: float = 0.35,
) -> np.ndarray:
    if source_bgr is None or source_bgr.size == 0 or target_bgr is None or target_bgr.size == 0:
        raise ValueError("Source and target images must be non-empty.")
    h, w = source_bgr.shape[:2]
    target_matched = _match_target_shape(target_bgr, (h, w))
    sel = _prepare_mask(mask, (h, w))

    src_lab = cv2.cvtColor(source_bgr, cv2.COLOR_BGR2LAB).astype(np.float64)
    tgt_lab = cv2.cvtColor(target_matched, cv2.COLOR_BGR2LAB).astype(np.float64)

    src_samples = _sample_pixels(src_lab, sel)
    tgt_samples = _sample_pixels(tgt_lab, sel)

    mu_s, std_s = src_samples.mean(axis=0), src_samples.std(axis=0)
    mu_t, std_t = tgt_samples.mean(axis=0), tgt_samples.std(axis=0)

    if smoother is not None:
        mu_t, std_t = smoother.smooth(track_id, "rct", mu_t, std_t, alpha=alpha)

    scale = std_t / np.maximum(std_s, _MKL_EIG_FLOOR)
    transferred = (src_lab - mu_s) * scale + mu_t
    if not np.isfinite(transferred).all():
        transferred = np.nan_to_num(transferred, nan=0.0, posinf=255.0, neginf=0.0)
    lab_u8 = np.clip(transferred, 0.0, 255.0).round().astype(np.uint8)
    return cv2.cvtColor(lab_u8, cv2.COLOR_LAB2BGR)


def color_transfer_rct(
    source_bgr: np.ndarray,
    target_bgr: np.ndarray,
    mask: Optional[np.ndarray] = None,
) -> np.ndarray:
    """Reinhard LAB mean/std color transfer over `mask > 0.5`."""
    return _apply_rct_with_stats(source_bgr, target_bgr, mask)


def apply_color_transfer(
    swapped_bgr: np.ndarray,
    target_bgr: np.ndarray,
    mask: Optional[np.ndarray],
    mode: str = "mkl",
    track_id: int = 0,
    smoother: Optional[TemporalColorSmoother] = None,
    alpha: float = 0.35,
) -> np.ndarray:
    """Apply `mode` ('mkl', 'rct', or 'none') color transfer with optional EMA smoothing."""
    if mode == "none":
        return swapped_bgr
    if mode == "mkl":
        return _apply_mkl_with_stats(
            swapped_bgr, target_bgr, mask, track_id=track_id, smoother=smoother, alpha=alpha
        )
    if mode == "rct":
        return _apply_rct_with_stats(
            swapped_bgr, target_bgr, mask, track_id=track_id, smoother=smoother, alpha=alpha
        )
    raise ValueError(f"Unsupported color transfer mode: {mode!r}")
