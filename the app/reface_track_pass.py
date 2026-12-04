"""Two-pass video tracking, identity locking, gap interpolation, and zero-phase smoothing.

Pass 1 collects per-frame detections and links them into continuous FaceTrack
objects split cleanly at scene cuts. Identity selection evaluates each track
holistically (with optional GlintR100 consensus) and locks every observation of
selected tracks, then fills brief detector dropouts and applies zero-phase
Savitzky-Golay smoothing to landmarks and bounding boxes.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Dict, Iterable, List, Optional, Sequence, Set, Tuple, Union

import cv2
import numpy as np

from reface_tracking import assignment, iou, unit

LANDMARK_SMOOTHING_MODES = ("zero_phase", "ema", "none")


@dataclass
class FrameDetection:
    frame_idx: int
    bbox: np.ndarray
    kps: Optional[np.ndarray] = None
    det_score: float = 1.0
    embedding: Optional[np.ndarray] = None
    embedding_v2: Optional[np.ndarray] = None


@dataclass
class TrackObservation:
    frame_idx: int
    bbox: np.ndarray
    kps: Optional[np.ndarray] = None
    det_score: float = 1.0
    embedding: Optional[np.ndarray] = None
    embedding_v2: Optional[np.ndarray] = None
    interpolated: bool = False


@dataclass
class FaceTrack:
    track_id: int
    observations: List[TrackObservation] = field(default_factory=list)
    selected: bool = False
    score: float = 0.0
    glint_verified: bool = False


def downsample_for_scene_cut(frame_bgr: np.ndarray) -> np.ndarray:
    """Downsample a BGR frame to 32x18 float32 for cheap scene-cut detection."""
    return cv2.resize(frame_bgr, (32, 18), interpolation=cv2.INTER_AREA).astype(np.float32)


def is_scene_cut(
    prev_small: Optional[np.ndarray],
    curr_small: Optional[np.ndarray],
    threshold: float = 55.0,
) -> bool:
    """Return True when the 32x18 L1 mean difference exceeds `threshold`."""
    if prev_small is None or curr_small is None:
        return False
    a = np.asarray(prev_small, dtype=np.float32)
    b = np.asarray(curr_small, dtype=np.float32)
    if a.shape != b.shape or a.size == 0:
        return False
    return float(np.mean(np.abs(a - b))) > float(threshold)


def _as_bbox(bbox) -> np.ndarray:
    arr = np.asarray(bbox, dtype=np.float32).reshape(-1)[:4]
    if arr.shape[0] != 4 or not np.isfinite(arr).all():
        return np.zeros(4, dtype=np.float32)
    return arr.copy()


def _as_kps(kps) -> Optional[np.ndarray]:
    if kps is None:
        return None
    arr = np.asarray(kps, dtype=np.float32)
    if arr.shape != (5, 2) or not np.isfinite(arr).all():
        return None
    return arr.copy()


def _bbox_center(bbox: np.ndarray) -> np.ndarray:
    return 0.5 * (bbox[:2] + bbox[2:4])


def _bbox_size(bbox: np.ndarray) -> float:
    return float(max(bbox[2] - bbox[0], bbox[3] - bbox[1], 1.0))


def _normalize_frame_detections(
    frame_detections: Union[
        Dict[int, Sequence[FrameDetection]],
        Sequence[Sequence[FrameDetection]],
        Sequence[FrameDetection],
    ],
) -> List[Tuple[int, List[FrameDetection]]]:
    if isinstance(frame_detections, dict):
        return [(int(k), list(v)) for k, v in sorted(frame_detections.items(), key=lambda kv: int(kv[0]))]
    seq = list(frame_detections)
    if not seq:
        return []
    if isinstance(seq[0], FrameDetection):
        grouped: Dict[int, List[FrameDetection]] = {}
        for det in seq:
            grouped.setdefault(int(det.frame_idx), []).append(det)
        return [(k, grouped[k]) for k in sorted(grouped)]
    out: List[Tuple[int, List[FrameDetection]]] = []
    for idx, frame_list in enumerate(seq):
        items = list(frame_list)
        f_idx = int(items[0].frame_idx) if items else idx
        out.append((f_idx, items))
    return out


class _ActiveTrackState:
    __slots__ = ("track", "last_frame", "last_bbox", "velocity", "ema_emb", "ema_emb_v2")

    def __init__(self, track: FaceTrack, obs: TrackObservation) -> None:
        self.track = track
        self.last_frame = obs.frame_idx
        self.last_bbox = obs.bbox.copy()
        self.velocity = np.zeros(2, dtype=np.float32)
        self.ema_emb = unit(obs.embedding)
        self.ema_emb_v2 = unit(obs.embedding_v2)

    def update(self, obs: TrackObservation) -> None:
        dt = max(1, obs.frame_idx - self.last_frame)
        c_prev = _bbox_center(self.last_bbox)
        c_curr = _bbox_center(obs.bbox)
        inst_vel = (c_curr - c_prev) / float(dt)
        if len(self.track.observations) <= 1:
            self.velocity = inst_vel
        else:
            self.velocity = (0.5 * self.velocity + 0.5 * inst_vel).astype(np.float32)
        self.track.observations.append(obs)
        self.last_frame = obs.frame_idx
        self.last_bbox = obs.bbox.copy()
        u1 = unit(obs.embedding)
        if u1 is not None:
            self.ema_emb = u1 if self.ema_emb is None else unit(0.7 * self.ema_emb + 0.3 * u1)
        u2 = unit(obs.embedding_v2)
        if u2 is not None:
            self.ema_emb_v2 = u2 if self.ema_emb_v2 is None else unit(0.7 * self.ema_emb_v2 + 0.3 * u2)


def link_detections_to_tracks(
    frame_detections: Union[
        Dict[int, Sequence[FrameDetection]],
        Sequence[Sequence[FrameDetection]],
        Sequence[FrameDetection],
    ],
    scene_cuts: Iterable[int] = (),
    *,
    max_gap_frames: int = 4,
) -> List[FaceTrack]:
    """Link per-frame detections into continuous FaceTrack objects.

    Combines constant-velocity bbox IoU + center distance with cosine embedding
    affinity (`w600k_r50` / `glintr100`), tolerates up to `max_gap_frames`
    dropped frames, and cleanly splits tracks at every frame index in `scene_cuts`.
    """
    frames = _normalize_frame_detections(frame_detections)
    cut_set: Set[int] = {int(c) for c in (scene_cuts or ())}
    max_gap = max(0, int(max_gap_frames))

    active: List[_ActiveTrackState] = []
    finished: List[FaceTrack] = []
    next_id = 1
    prev_frame_idx: Optional[int] = None

    for frame_idx, dets in frames:
        # Check if any scene cut occurred between prev_frame_idx and frame_idx (inclusive).
        has_cut = frame_idx in cut_set
        if not has_cut and prev_frame_idx is not None and cut_set:
            has_cut = any(prev_frame_idx < c <= frame_idx for c in cut_set)
        prev_frame_idx = frame_idx

        if has_cut and active:
            finished.extend(st.track for st in active)
            active.clear()

        # Retire tracks whose gap exceeded max_gap_frames.
        still_active: List[_ActiveTrackState] = []
        for st in active:
            if (frame_idx - st.last_frame - 1) > max_gap:
                finished.append(st.track)
            else:
                still_active.append(st)
        active = still_active

        if not dets:
            continue

        obs_list = [
            TrackObservation(
                frame_idx=int(frame_idx),
                bbox=_as_bbox(d.bbox),
                kps=_as_kps(d.kps),
                det_score=float(d.det_score),
                embedding=unit(d.embedding),
                embedding_v2=unit(d.embedding_v2),
                interpolated=False,
            )
            for d in dets
        ]

        if not active:
            for obs in obs_list:
                tr = FaceTrack(track_id=next_id, observations=[obs])
                next_id += 1
                active.append(_ActiveTrackState(tr, obs))
            continue

        unmatched_cost = 1.35
        n_det = len(obs_list)
        n_trk = len(active)
        cost = np.full((n_det, n_trk + n_det), unmatched_cost, dtype=np.float64)

        for r, obs in enumerate(obs_list):
            det_c = _bbox_center(obs.bbox)
            det_sz = _bbox_size(obs.bbox)
            for c, st in enumerate(active):
                dt = max(1, frame_idx - st.last_frame)
                shift = st.velocity * float(dt)
                pred_bbox = st.last_bbox.copy()
                pred_bbox[0] += shift[0]
                pred_bbox[2] += shift[0]
                pred_bbox[1] += shift[1]
                pred_bbox[3] += shift[1]
                pred_c = _bbox_center(pred_bbox)
                scale = max(det_sz, _bbox_size(st.last_bbox))

                pred_iou = iou(obs.bbox, pred_bbox)
                last_iou = iou(obs.bbox, st.last_bbox)
                best_iou = max(pred_iou, 0.7 * last_iou)
                norm_dist = float(np.linalg.norm(det_c - pred_c)) / scale

                sim1 = (
                    float(obs.embedding @ st.ema_emb)
                    if obs.embedding is not None and st.ema_emb is not None
                    else None
                )
                sim2 = (
                    float(obs.embedding_v2 @ st.ema_emb_v2)
                    if obs.embedding_v2 is not None and st.ema_emb_v2 is not None
                    else None
                )
                if sim1 is not None and sim2 is not None:
                    sim = 0.5 * sim1 + 0.5 * sim2
                elif sim1 is not None:
                    sim = sim1
                else:
                    sim = sim2

                if sim is not None and sim < 0.25:
                    continue
                if sim is None and best_iou < 0.08 and norm_dist > 1.3:
                    continue
                max_dist = 2.6 + 0.45 * dt if (sim is not None and sim >= 0.45) else 1.8 + 0.3 * dt
                if norm_dist > max_dist and best_iou < 0.05:
                    continue

                spatial_cost = (1.0 - best_iou) * 0.45 + min(norm_dist, 2.0) * 0.22
                id_cost = (1.0 - sim) * 0.75 if sim is not None else 0.30
                gap_cost = 0.025 * (dt - 1)
                total = spatial_cost + id_cost + gap_cost
                if total < unmatched_cost:
                    cost[r, c] = total

        matches = assignment(cost)
        for r, obs in enumerate(obs_list):
            c = matches.get(r, n_trk + r)
            if c < n_trk and cost[r, c] < unmatched_cost:
                active[c].update(obs)
            else:
                tr = FaceTrack(track_id=next_id, observations=[obs])
                next_id += 1
                active.append(_ActiveTrackState(tr, obs))

    finished.extend(st.track for st in active)
    finished.sort(key=lambda t: (t.observations[0].frame_idx if t.observations else 0, t.track_id))
    return finished


def _track_top_observations(track: FaceTrack, attr: str, limit: int = 16) -> List[Tuple[TrackObservation, np.ndarray]]:
    candidates: List[Tuple[float, TrackObservation, np.ndarray]] = []
    for obs in track.observations:
        if obs.interpolated:
            continue
        vec = unit(getattr(obs, attr, None))
        if vec is None:
            continue
        area = max(1.0, float((obs.bbox[2] - obs.bbox[0]) * (obs.bbox[3] - obs.bbox[1])))
        quality = max(0.01, float(obs.det_score)) * float(np.sqrt(area))
        candidates.append((quality, obs, vec))
    candidates.sort(key=lambda item: item[0], reverse=True)
    return [(obs, vec) for _, obs, vec in candidates[:limit]]


def _track_prototype(top_items: List[Tuple[TrackObservation, np.ndarray]]) -> Optional[np.ndarray]:
    if not top_items:
        return None
    weights = np.array([max(0.05, float(obs.det_score)) for obs, _ in top_items], dtype=np.float32)
    vecs = np.stack([vec for _, vec in top_items], axis=0)
    weighted = (vecs * weights[:, None]).sum(axis=0)
    return unit(weighted)


def select_tracks_by_identity(
    tracks: Sequence[FaceTrack],
    target_embeddings: Optional[Sequence],
    selected_indices: Optional[Sequence[int]],
    *,
    min_similarity: float = 0.35,
    margin: float = 0.05,
    use_glint_consensus: bool = True,
    target_embeddings_v2: Optional[Sequence] = None,
) -> List[FaceTrack]:
    """Evaluate each track holistically and lock every observation of selected tracks.

    - Selects all tracks when `target_embeddings` is None or empty.
    - Uses up to 16 clearest observations per track to resist profile-turn dips.
    - Enforces strict bystander margin against unselected references.
    - Cross-checks and propagates GlintR100 (`embedding_v2`) track consistency.
    """
    track_list = list(tracks)
    if target_embeddings is None or len(target_embeddings) == 0:
        for tr in track_list:
            tr.selected = True
            tr.score = 1.0
            tr.glint_verified = bool(
                use_glint_consensus and any(obs.embedding_v2 is not None for obs in tr.observations)
            )
        return track_list

    refs_list = [unit(e) for e in target_embeddings]
    if any(r is None for r in refs_list):
        raise ValueError("Invalid target reference embedding")
    refs = np.stack(refs_list, axis=0)
    sel_set = {int(i) for i in (selected_indices or ())}
    if not sel_set or any(i < 0 or i >= len(refs) for i in sel_set):
        for tr in track_list:
            tr.selected = False
            tr.score = 0.0
            tr.glint_verified = False
        return track_list
    oth_indices = [i for i in range(len(refs)) if i not in sel_set]
    sel_indices = sorted(sel_set)

    # First pass: w600k_r50 track-level evaluation.
    w_stats: List[Tuple[float, float, Optional[np.ndarray], Optional[np.ndarray]]] = []
    for tr in track_list:
        tr.selected = False
        tr.glint_verified = False
        top_w = _track_top_observations(tr, "embedding", limit=16)
        proto_w = _track_prototype(top_w)
        top_g = _track_top_observations(tr, "embedding_v2", limit=16) if use_glint_consensus else []
        proto_g = _track_prototype(top_g)

        if proto_w is None:
            tr.score = 0.0
            w_stats.append((0.0, -1.0, None, proto_g))
            continue

        scores = proto_w @ refs.T
        best_sel = float(max(scores[i] for i in sel_indices))
        best_oth = float(max(scores[i] for i in oth_indices)) if oth_indices else -1.0
        tr.score = best_sel

        passed_bystander = (not oth_indices) or (best_sel >= best_oth and (best_sel - best_oth) >= margin)
        if best_sel >= min_similarity and passed_bystander:
            tr.selected = True
        w_stats.append((best_sel, best_oth, proto_w, proto_g))

    if not use_glint_consensus:
        return track_list

    # Second pass: GlintR100 (`embedding_v2`) track-level cross-check & propagation.
    if target_embeddings_v2 is not None and len(target_embeddings_v2) == len(refs):
        refs_v2 = np.stack([unit(e) for e in target_embeddings_v2], axis=0)
        for tr, (best_sel, best_oth, _, proto_g) in zip(track_list, w_stats):
            if proto_g is None:
                continue
            g_scores = proto_g @ refs_v2.T
            g_sel = float(max(g_scores[i] for i in sel_indices))
            g_oth = float(max(g_scores[i] for i in oth_indices)) if oth_indices else -1.0
            g_ok = g_sel >= min_similarity and ((not oth_indices) or (g_sel - g_oth) >= margin)
            if tr.selected:
                if g_ok:
                    tr.glint_verified = True
                elif best_sel < min_similarity + 0.10 and g_sel < 0.25:
                    tr.selected = False
                    tr.glint_verified = False
            elif g_sel >= 0.45 and ((not oth_indices) or (g_sel - g_oth) >= 0.08) and (not oth_indices or best_sel >= best_oth):
                tr.selected = True
                tr.glint_verified = True
                tr.score = max(tr.score, g_sel)
        return track_list

    # Bootstrap GlintR100 prototypes from high-confidence w600k_r50 tracks.
    anchor_sel_vecs: List[np.ndarray] = []
    anchor_sel_weights: List[float] = []
    anchor_oth_vecs: List[np.ndarray] = []
    anchor_oth_weights: List[float] = []

    for tr, (best_sel, best_oth, _, proto_g) in zip(track_list, w_stats):
        if proto_g is None:
            continue
        if tr.selected and best_sel >= min_similarity + 0.08 and ((not oth_indices) or (best_sel - best_oth) >= margin):
            anchor_sel_vecs.append(proto_g)
            anchor_sel_weights.append(max(0.1, best_sel))
        elif not tr.selected and ((oth_indices and best_oth >= min_similarity and best_oth > best_sel + margin) or best_sel < 0.22):
            anchor_oth_vecs.append(proto_g)
            anchor_oth_weights.append(1.0)

    # Fallback: if all selected tracks were below +0.08 boost, use the highest-scoring selected track.
    if not anchor_sel_vecs:
        best_idx = max(
            (i for i, (tr, st) in enumerate(zip(track_list, w_stats)) if tr.selected and st[3] is not None),
            key=lambda i: w_stats[i][0],
            default=None,
        )
        if best_idx is not None:
            anchor_sel_vecs.append(w_stats[best_idx][3])
            anchor_sel_weights.append(max(0.1, w_stats[best_idx][0]))

    glint_sel_proto = (
        unit(np.sum(np.stack(anchor_sel_vecs, axis=0) * np.asarray(anchor_sel_weights, np.float32)[:, None], axis=0))
        if anchor_sel_vecs
        else None
    )
    glint_oth_proto = (
        unit(np.sum(np.stack(anchor_oth_vecs, axis=0) * np.asarray(anchor_oth_weights, np.float32)[:, None], axis=0))
        if anchor_oth_vecs
        else None
    )

    if glint_sel_proto is None:
        return track_list

    for tr, (best_sel, best_oth, _, proto_g) in zip(track_list, w_stats):
        if proto_g is None:
            continue
        g_sel = float(proto_g @ glint_sel_proto)
        g_oth = float(proto_g @ glint_oth_proto) if glint_oth_proto is not None else -1.0

        if tr.selected:
            if g_sel >= 0.35 and (glint_oth_proto is None or g_sel >= g_oth):
                tr.glint_verified = True
            elif best_sel < min_similarity + 0.12 and (g_sel < 0.25 or (glint_oth_proto is not None and g_oth > g_sel + 0.05)):
                # Veto bystander bleed where w600k_r50 was borderline and GlintR100 disagrees.
                tr.selected = False
                tr.glint_verified = False
        else:
            # Rescue a turned/occluded track of the same person confirmed by GlintR100.
            borderline_w = best_sel >= (min_similarity - 0.10) and ((not oth_indices) or best_sel >= best_oth - 0.02)
            strong_glint = g_sel >= 0.45 and (glint_oth_proto is None or (g_sel - g_oth) >= 0.08)
            if borderline_w and strong_glint:
                tr.selected = True
                tr.glint_verified = True
                tr.score = max(tr.score, g_sel)

    return track_list


def interpolate_track_gaps(
    tracks: Sequence[FaceTrack],
    scene_cuts: Iterable[int] = (),
    *,
    max_gap_frames: int = 4,
    max_displacement_ratio: float = 1.5,
    only_selected: bool = False,
) -> List[FaceTrack]:
    """Bidirectionally interpolate bbox and kps across 1..max_gap_frames internal dropouts.

    Refuses to bridge across a scene cut or across displacements exceeding
    `max_displacement_ratio * face_size`. Marks generated observations with `interpolated=True`.
    """
    track_list = list(tracks)
    cut_set: Set[int] = {int(c) for c in (scene_cuts or ())}
    max_gap = max(0, int(max_gap_frames))
    if max_gap <= 0:
        return track_list

    for tr in track_list:
        if only_selected and not tr.selected:
            continue
        if len(tr.observations) < 2:
            continue
        tr.observations.sort(key=lambda o: o.frame_idx)
        filled: List[TrackObservation] = []
        for idx in range(len(tr.observations) - 1):
            a = tr.observations[idx]
            b = tr.observations[idx + 1]
            filled.append(a)
            gap = b.frame_idx - a.frame_idx - 1
            if not (1 <= gap <= max_gap):
                continue
            if cut_set and any(a.frame_idx < c <= b.frame_idx for c in cut_set):
                continue
            disp = float(np.linalg.norm(_bbox_center(b.bbox) - _bbox_center(a.bbox)))
            face_sz = max(_bbox_size(a.bbox), _bbox_size(b.bbox))
            if disp > float(max_displacement_ratio) * face_sz:
                continue
            for step in range(1, gap + 1):
                t = step / float(gap + 1)
                bbox = ((1.0 - t) * a.bbox + t * b.bbox).astype(np.float32)
                if a.kps is not None and b.kps is not None:
                    kps = ((1.0 - t) * a.kps + t * b.kps).astype(np.float32)
                else:
                    kps = None
                det_score = float((1.0 - t) * a.det_score + t * b.det_score)
                filled.append(
                    TrackObservation(
                        frame_idx=a.frame_idx + step,
                        bbox=bbox,
                        kps=kps,
                        det_score=det_score,
                        embedding=a.embedding if t <= 0.5 or b.embedding is None else b.embedding,
                        embedding_v2=a.embedding_v2 if t <= 0.5 or b.embedding_v2 is None else b.embedding_v2,
                        interpolated=True,
                    )
                )
        filled.append(tr.observations[-1])
        tr.observations = filled
    return track_list


def _savgol_1d_interp(signal: np.ndarray, window: int, polyorder: int) -> np.ndarray:
    """Zero-phase Savitzky-Golay filter with polynomial boundary evaluation (mode='interp').

    Pure NumPy implementation matching scipy.signal.savgol_filter(..., mode='interp'):
    preserves polynomials up to `polyorder` (including constant-velocity linear pans)
    with zero phase lag across both interior and boundary samples.
    """
    n = signal.shape[0]
    if n <= 2:
        return signal.copy()
    w = min(int(window), n)
    if w % 2 == 0:
        w -= 1
    if w < 3:
        return signal.copy()
    p = min(int(polyorder), w - 2) if w == 3 else min(int(polyorder), w - 1)
    p = max(1, p)
    half = w // 2

    x = np.arange(-half, half + 1, dtype=np.float64)
    # Vandermonde design matrix [1, x, x^2, ...]
    A = np.vander(x, p + 1, increasing=True)
    pinv = np.linalg.pinv(A)  # (p+1, w)
    center_weights = pinv[0]  # evaluates fitted polynomial at x=0

    out = signal.astype(np.float64, copy=True)
    # Interior samples: centered symmetric convolution
    if n >= w:
        for i in range(half, n - half):
            out[i] = center_weights @ signal[i - half : i + half + 1]
        # Left boundary [0 .. half-1]: evaluate polynomial fitted to [0 .. w-1]
        left_coeffs = pinv @ signal[:w]
        for i in range(half):
            xi = float(i - half)
            powers = np.array([xi ** k for k in range(p + 1)], dtype=np.float64)
            out[i] = powers @ left_coeffs
        # Right boundary [n - half .. n - 1]: evaluate polynomial fitted to [n - w .. n - 1]
        right_coeffs = pinv @ signal[n - w :]
        for j in range(half):
            i = n - half + j
            xi = float(j + 1)
            powers = np.array([xi ** k for k in range(p + 1)], dtype=np.float64)
            out[i] = powers @ right_coeffs
    return out.astype(signal.dtype, copy=False)


def _ema_1d(signal: np.ndarray, alpha: float = 0.6) -> np.ndarray:
    out = signal.astype(np.float64, copy=True)
    a = float(np.clip(alpha, 0.0, 1.0))
    for i in range(1, out.shape[0]):
        out[i] = a * out[i] + (1.0 - a) * out[i - 1]
    return out.astype(signal.dtype, copy=False)


def _split_contiguous_segments(
    observations: Sequence[TrackObservation],
    cut_set: Set[int],
) -> List[List[TrackObservation]]:
    if not observations:
        return []
    segments: List[List[TrackObservation]] = [[observations[0]]]
    for obs in observations[1:]:
        prev = segments[-1][-1]
        contiguous = obs.frame_idx == prev.frame_idx + 1
        crosses_cut = bool(cut_set) and any(prev.frame_idx < c <= obs.frame_idx for c in cut_set)
        if contiguous and not crosses_cut:
            segments[-1].append(obs)
        else:
            segments.append([obs])
    return segments


def smooth_track_landmarks(
    tracks: Sequence[FaceTrack],
    scene_cuts: Iterable[int] = (),
    *,
    mode: str = "zero_phase",
    window: int = 7,
    polyorder: int = 2,
    ema_alpha: float = 0.6,
) -> List[FaceTrack]:
    """Smooth landmarks (`kps`) and `bbox` per continuous shot segment.

    Modes:
    - `'zero_phase'`: centered Savitzky-Golay filter (`window=7, polyorder=2`),
      zero lag on constant-velocity pans and strong jitter suppression.
    - `'ema'`: forward exponential moving average (`ema_alpha=0.6`).
    - `'none'`: no smoothing.
    """
    if mode not in LANDMARK_SMOOTHING_MODES:
        raise ValueError(f"Unsupported landmark smoothing mode: {mode!r}")
    track_list = list(tracks)
    if mode == "none":
        return track_list

    cut_set: Set[int] = {int(c) for c in (scene_cuts or ())}
    for tr in track_list:
        if len(tr.observations) < 3:
            continue
        tr.observations.sort(key=lambda o: o.frame_idx)
        for seg in _split_contiguous_segments(tr.observations, cut_set):
            if len(seg) < 3:
                continue
            bboxes = np.stack([obs.bbox for obs in seg], axis=0).astype(np.float64)
            for col in range(4):
                bboxes[:, col] = (
                    _savgol_1d_interp(bboxes[:, col], window, polyorder)
                    if mode == "zero_phase"
                    else _ema_1d(bboxes[:, col], alpha=ema_alpha)
                )
            for obs, bb in zip(seg, bboxes):
                obs.bbox = bb.astype(np.float32)

            if all(obs.kps is not None for obs in seg):
                kps_arr = np.stack([obs.kps for obs in seg], axis=0).astype(np.float64)  # (T, 5, 2)
                for p_idx in range(5):
                    for ax in range(2):
                        kps_arr[:, p_idx, ax] = (
                            _savgol_1d_interp(kps_arr[:, p_idx, ax], window, polyorder)
                            if mode == "zero_phase"
                            else _ema_1d(kps_arr[:, p_idx, ax], alpha=ema_alpha)
                        )
                for obs, kp in zip(seg, kps_arr):
                    obs.kps = kp.astype(np.float32)
    return track_list
