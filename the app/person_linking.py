"""
Identity grouping for the gallery: match faces to known people, cluster the
rest into new people, suggest duplicate people, and tie bodies to people.

Pure NumPy / scikit-learn / SciPy - no models, files or database - so it's
unit-testable on CPU (test_gallery.py). Face similarities are cosine
similarities of InsightFace buffalo_l (w600k_r50) embeddings. Thresholds were
tuned on the curated library with eval_grouping.py (2026-09-19): the old greedy
0.35 grouping split 3 real people into 17 groups; average-linkage + matching
against known people recovers them with no wrong merges.

Hard rule used everywhere: two faces (or two bodies) seen in the same photo or
video frame are never the same person.
"""

import bisect
from collections import defaultdict
from dataclasses import dataclass, replace
from typing import Callable, Dict, Hashable, Iterable, List, Optional, Sequence, Tuple

import cv2
import numpy as np


# ---------------------------------------------------------------------------
# Parameters
# ---------------------------------------------------------------------------

@dataclass(frozen=True)
class GroupingParams:
    match_auto: float = 0.40        # identity score to auto-assign a face to a known person
    match_margin: float = 0.10      # ...and its lead over the runner-up person
    suggest: float = 0.25           # identity score worth asking the user about
    cluster_distance: float = 0.70  # average-linkage cut (1 - mean cosine similarity)
    seed_quality: float = 0.45      # lower-quality faces may join groups but never start them
    min_group_size: int = 2         # smallest cluster shown as a group
    auto_create_size: int = 3       # clusters at least this big (and cohesive) become people
    auto_create_cohesion: float = 0.40
    pair_create_cohesion: float = 1.01  # a 2-face group this alike becomes a person too (1.01 = never; "auto" sets it)
    merge_suggest: float = 0.40     # person-to-person score for "possibly the same person"
    merge_auto: float = 0.60        # new groups this alike are folded together without asking
    people_merge_auto: float = 0.50  # a provisional person this alike another is merged into it (apply "people")
    body_auto: float = 0.86         # outfit similarity to auto-link a faceless body (same video/photo)
    body_margin: float = 0.06
    body_suggest: float = 0.78
    # Event-context linking (roadmap section 7.2): a faceless body in ANOTHER photo taken within the window of a
    # photo where the same outfit is on an identified body. Starting values; Phase 0 (eval_body_links.py)
    # calibrates them against the curated library. The tolerance a lighting change needs is why they sit above body_*.
    event_auto: float = 0.90
    event_suggest: float = 0.82
    event_window_ms: int = 6 * 3600 * 1000
    event_skin_share: float = 0.55  # torso histogram mass in skin hues above which the outfit says nothing


STRICTNESS: Dict[str, GroupingParams] = {
    "strict": GroupingParams(match_auto=0.48, match_margin=0.14, suggest=0.30, cluster_distance=0.64,
                             seed_quality=0.55, auto_create_size=4, auto_create_cohesion=0.45,
                             merge_suggest=0.45, merge_auto=0.65, people_merge_auto=0.56, body_auto=0.90, body_margin=0.08, body_suggest=0.82,
                             event_auto=0.92, event_suggest=0.85),
    "balanced": GroupingParams(),
    "loose": GroupingParams(match_auto=0.34, match_margin=0.07, suggest=0.22, cluster_distance=0.75,
                            seed_quality=0.40, auto_create_size=2, auto_create_cohesion=0.35,
                            merge_suggest=0.35, merge_auto=0.55, people_merge_auto=0.45, body_auto=0.82, body_margin=0.05, body_suggest=0.74,
                            event_auto=0.87, event_suggest=0.78),
    # Drawn characters (CCIP caformer-24 embeddings, 768-d). deepghs publishes 0.178 as the cosine
    # distance below which two images show one character (similarity ~0.82); these sit just
    # above it on purpose - a wrong automatic merge is worse than a pair left for the user's
    # Merge. NOT yet measured on this library: eval it before loosening.
    "character": GroupingParams(match_auto=0.86, match_margin=0.05, suggest=0.74, cluster_distance=0.18,
                                seed_quality=0.55, min_group_size=2, auto_create_size=3,
                                auto_create_cohesion=0.82, merge_suggest=0.80, merge_auto=0.92,
                                people_merge_auto=0.92),
}


def params_for(strictness: str) -> GroupingParams:
    if strictness == AUTO:
        return auto_params()
    return STRICTNESS.get(strictness, STRICTNESS["balanced"])


# ---------------------------------------------------------------------------
# "auto": thresholds that follow the library instead of a setting
# ---------------------------------------------------------------------------
# The user should not have to know whether their gallery needs "strict" or "loose". What decides it is how
# alike DIFFERENT people in this library look: a family of brothers needs the strict bars, a gallery of
# unrelated friends does not. Faces seen together in one photo / frame (and people the user said are
# different) are known-different pairs, so their high similarities measure exactly that.
#
# Measured with eval_grouping_sim.py on LFW (2026-11-15): loosening the face-matching bars below balanced
# never paid off (wrong faces x3, the unalike libraries already sort ~91% at balanced); what the user saw -
# dozens of questions and duplicate people - came from people seen in only two photos (a 2-face group was
# never made a person, it became a question) and from split people never being merged. So "auto" starts at
# balanced and only ever tightens, and fixes those two things instead:
#   - a 2-face group becomes a person when its two faces are unmistakably alike (pair_create_cohesion);
#   - a provisional person is merged into the person it clearly is (people_merge_auto, see
#     people_merge_threshold: never below what different people in this very library score).

AUTO = "auto"
AUTO_BASE_RISK = 0.35           # balanced-ish; what a library without look-alikes gets, and the floor
AUTO_DEFAULT_RISK = AUTO_BASE_RISK
AUTO_MIN_NEGATIVES = 8          # fewer pairs than this say too little (only the max counts, and only to tighten)
AUTO_LOOKALIKE_LOW = 0.22       # known-different pairs this alike (98th pct) or less -> base risk
AUTO_LOOKALIKE_HIGH = 0.40      # ... this alike -> risk 1 (strict)
AUTO_PAIR_COHESION = (0.50, 0.68)       # 2-face groups: bar at base risk .. at risk 1
AUTO_PEOPLE_MERGE = (0.28, 0.48)        # provisional person merge floor: at base risk .. at risk 1
STRICTNESS_NAMES = ("strict", "balanced", "loose", "character", AUTO)
_INT_FIELDS = {"min_group_size", "auto_create_size", "event_window_ms"}


def _lerp_params(a: GroupingParams, b: GroupingParams, t: float) -> GroupingParams:
    out = {}
    for name in GroupingParams.__dataclass_fields__:
        x, y = getattr(a, name), getattr(b, name)
        v = x + (y - x) * t
        out[name] = int(round(v)) if name in _INT_FIELDS else round(float(v), 4)
    return GroupingParams(**out)


def params_for_risk(risk: float) -> GroupingParams:
    """0 = loose, 0.5 = balanced, 1 = strict, linear in between."""
    r = float(np.clip(risk, 0.0, 1.0))
    if r <= 0.5:
        return _lerp_params(STRICTNESS["loose"], STRICTNESS["balanced"], r / 0.5)
    return _lerp_params(STRICTNESS["balanced"], STRICTNESS["strict"], (r - 0.5) / 0.5)


def lookalike_risk(negative_similarities: Sequence[float]) -> float:
    """How risky automatic grouping is in this library (AUTO_BASE_RISK..1), from the similarities of
    known-different pairs. It never goes below the base: unalike libraries are not grouped more loosely."""
    s = np.asarray(list(negative_similarities), dtype=np.float32)
    if len(s) == 0:
        return AUTO_BASE_RISK
    # with few pairs the max is all we have; it can only make grouping more careful
    hi = float(np.percentile(s, 98)) if len(s) >= AUTO_MIN_NEGATIVES else float(s.max())
    t = float(np.clip((hi - AUTO_LOOKALIKE_LOW) / (AUTO_LOOKALIKE_HIGH - AUTO_LOOKALIKE_LOW), 0.0, 1.0))
    return AUTO_BASE_RISK + (1.0 - AUTO_BASE_RISK) * t


def auto_params(negative_similarities: Sequence[float] = ()) -> GroupingParams:
    risk = lookalike_risk(negative_similarities)
    t = (risk - AUTO_BASE_RISK) / (1.0 - AUTO_BASE_RISK)
    lo, hi = AUTO_PAIR_COHESION
    mlo, mhi = AUTO_PEOPLE_MERGE
    return replace(params_for_risk(risk), pair_create_cohesion=round(lo + (hi - lo) * t, 4),
                   people_merge_auto=round(mlo + (mhi - mlo) * t, 4))


def character_auto_params(negative_similarities: Sequence[float]) -> GroupingParams:
    """Calibrate in CCIP's own score range, using faces known to be different."""
    params = STRICTNESS["character"]
    if not negative_similarities:
        return params
    highest = float(np.percentile(negative_similarities, 98))
    extra = float(np.clip(highest - (1.0 - params.cluster_distance) + 0.04, 0.0, 0.06))
    return replace(params, match_auto=params.match_auto + extra,
                   cluster_distance=params.cluster_distance - extra,
                   auto_create_cohesion=params.auto_create_cohesion + extra,
                   merge_auto=params.merge_auto + extra, people_merge_auto=params.people_merge_auto + extra)


PEOPLE_MERGE_SAMPLE = 3000      # person pairs scored to learn how alike different people are here
PEOPLE_MERGE_MARGIN = 0.08      # a merge must clear the library's high different-people score by this


def people_merge_threshold(models: Dict[int, PersonModel], floor: float,
                           distinct: Optional[Iterable[Tuple[int, int]]] = None, seed: int = 0) -> float:
    """The person-pair score above which two people are one person IN THIS LIBRARY: never below `floor`,
    and above how alike different people here score - every pair the user marked different (or that
    appear together) plus a high percentile of all pairs (almost all of which are different people)."""
    pids = sorted(models)
    t = floor
    if len(pids) < 2:
        return t
    for a, b in (distinct or ()):
        if a in models and b in models:
            t = max(t, person_pair_score(models[a], models[b]) + 0.05)
    n = len(pids)
    total = n * (n - 1) // 2
    rng = np.random.default_rng(seed)
    if total <= PEOPLE_MERGE_SAMPLE:
        pairs = [(i, j) for i in range(n) for j in range(i + 1, n)]
    else:
        ii = rng.integers(0, n, PEOPLE_MERGE_SAMPLE * 2)
        jj = rng.integers(0, n, PEOPLE_MERGE_SAMPLE * 2)
        pairs = [(i, j) for i, j in zip(ii.tolist(), jj.tolist()) if i != j][:PEOPLE_MERGE_SAMPLE]
    if len(pairs) >= 10:
        scores = np.array([person_pair_score(models[pids[i]], models[pids[j]]) for i, j in pairs])
        # duplicates are a few pairs out of many: a high percentile is still "different people"
        q = 98 if len(scores) >= 200 else 90
        t = max(t, float(np.percentile(scores, q)) + PEOPLE_MERGE_MARGIN)
    return round(t, 4)


# ---------------------------------------------------------------------------
# Embeddings
# ---------------------------------------------------------------------------

def normalize_rows(x) -> np.ndarray:
    x = np.asarray(x, dtype=np.float32)
    if x.ndim == 1:
        n = float(np.linalg.norm(x))
        return x / n if n > 0 else x
    if x.size == 0:
        return x.reshape(0, x.shape[1] if x.ndim == 2 else 0)
    n = np.linalg.norm(x, axis=1, keepdims=True)
    n[n == 0] = 1.0
    return x / n


@dataclass
class PersonModel:
    pid: int
    proto: np.ndarray    # quality-weighted mean embedding (unit)
    members: np.ndarray  # member embeddings, best quality first (unit)
    count: int
    sub_protos: Optional[np.ndarray] = None
    proto_v2: Optional[np.ndarray] = None
    members_v2: Optional[np.ndarray] = None
    sub_protos_v2: Optional[np.ndarray] = None
    verified: bool = False


def build_sub_prototypes(members: np.ndarray, qualities: Optional[Sequence[float]] = None,
                         max_k: int = 6) -> Optional[np.ndarray]:
    """Deterministic spherical k-means sub-prototypes over a person's saved members."""
    m = normalize_rows(members)
    if len(m) < 6:
        return None
    k = min(max_k, max(2, len(m) // 12))
    q = (np.clip(np.asarray(qualities, dtype=np.float32), 0.05, 1.0)
         if qualities is not None else np.ones(len(m), dtype=np.float32))
    if len(q) != len(m):
        raise ValueError(f"qualities length ({len(q)}) must match members length ({len(m)})")
    # Farthest-first deterministic seeding starting from index 0 (highest quality).
    centers = [m[0]]
    max_sim = m @ m[0]
    while len(centers) < k:
        nxt = int(np.argmin(max_sim))
        centers.append(m[nxt])
        max_sim = np.maximum(max_sim, m @ m[nxt])
    c = normalize_rows(np.stack(centers))
    for _ in range(5):
        assign = np.argmax(m @ c.T, axis=1)
        new_c = []
        for ci in range(len(c)):
            mask = assign == ci
            if np.any(mask):
                new_c.append(normalize_rows((m[mask] * q[mask, None]).sum(axis=0)))
        if not new_c:
            break
        c = normalize_rows(np.stack(new_c))
    assign = np.argmax(m @ c.T, axis=1)
    kept = []
    non_empty = []
    for ci in range(len(c)):
        mask = assign == ci
        cnt = int(mask.sum())
        if cnt >= 1:
            vec = normalize_rows((m[mask] * q[mask, None]).sum(axis=0))
            non_empty.append(vec)
            if cnt >= 2:
                kept.append(vec)
    chosen = kept if kept else non_empty
    return normalize_rows(np.stack(chosen)).astype(np.float32) if chosen else None


def build_person_models(embeddings: np.ndarray, person_ids: Sequence[int], qualities: Sequence[float],
                        cap: int = 300) -> Dict[int, PersonModel]:
    """One model per person from their assigned faces."""
    e = normalize_rows(embeddings)
    q = np.clip(np.asarray(qualities, dtype=np.float32), 0.05, 1.0)
    by_pid: Dict[int, List[int]] = defaultdict(list)
    for i, pid in enumerate(person_ids):
        if pid is not None:
            by_pid[int(pid)].append(i)
    models = {}
    for pid, idx in by_pid.items():
        idx = np.asarray(idx)
        w = q[idx] ** 2
        proto = normalize_rows((e[idx] * w[:, None]).sum(0))
        order = idx[np.argsort(-q[idx])][:cap]
        models[pid] = PersonModel(pid, proto, e[order], len(idx))
    return models


def _normalize_valid_rows(embeddings_v2: Optional[np.ndarray]) -> Tuple[Optional[np.ndarray], Optional[np.ndarray]]:
    """Return (unit_rows, valid_mask) for optional secondary embeddings, keeping invalid/zero rows zeroed."""
    if embeddings_v2 is None:
        return None, None
    raw = np.asarray(embeddings_v2, dtype=np.float32)
    if raw.ndim != 2:
        raise ValueError("embeddings_v2 must be a 2D array")
    norms = np.linalg.norm(raw, axis=1)
    valid = np.isfinite(raw).all(axis=1) & (norms > 1e-6)
    out = np.zeros_like(raw, dtype=np.float32)
    if np.any(valid):
        out[valid] = raw[valid] / norms[valid, None]
    return out, valid


def _score_column(e: np.ndarray, proto: np.ndarray, members: Optional[np.ndarray],
                  sub_protos: Optional[np.ndarray], k: int) -> np.ndarray:
    """Single-space identity score against one person model."""
    proto_sim = e @ proto
    has_members = members is not None and len(members) > 0
    has_subs = sub_protos is not None and len(sub_protos) > 0
    if has_members:
        sims = e @ members.T
        kk = min(k, sims.shape[1])
        top = np.partition(sims, sims.shape[1] - kk, axis=1)[:, -kk:] if kk < sims.shape[1] else sims
        top_mean = top.mean(1)
        if has_subs:
            sub_sim = (e @ sub_protos.T).max(axis=1)
            return 0.25 * proto_sim + 0.45 * sub_sim + 0.30 * top_mean
        return 0.5 * proto_sim + 0.5 * top_mean
    if has_subs:
        sub_sim = (e @ sub_protos.T).max(axis=1)
        return 0.35 * proto_sim + 0.65 * sub_sim
    return proto_sim


def identity_scores_dual(embeddings: np.ndarray, models: Dict[int, PersonModel], k: int = 3, *,
                         embeddings_v2: Optional[np.ndarray] = None,
                         suggest_bar: float = 0.25) -> Tuple[List[int], np.ndarray, np.ndarray]:
    """(person ids, N x P score matrix, N x P disagreement veto mask).
    Combines v1 and optional v2 scores as 0.45 * s_v1 + 0.55 * s_v2 where both sides carry
    valid v2 representations, flagging veto where min(s_v1, s_v2) < suggest_bar."""
    pids = sorted(models)
    e = normalize_rows(embeddings)
    if not pids or len(e) == 0:
        shape = (len(e), len(pids))
        return pids, np.zeros(shape, dtype=np.float32), np.zeros(shape, dtype=bool)
    e2, valid_v2 = _normalize_valid_rows(embeddings_v2)
    if e2 is not None and len(e2) != len(e):
        raise ValueError(f"embeddings_v2 length ({len(e2)}) must match embeddings ({len(e)})")
    s = np.zeros((len(e), len(pids)), dtype=np.float32)
    veto_mask = np.zeros((len(e), len(pids)), dtype=bool)
    has_any_v2 = valid_v2 is not None and bool(np.any(valid_v2))
    for j, pid in enumerate(pids):
        m = models[pid]
        s_v1 = _score_column(e, m.proto, m.members, m.sub_protos, k)
        if has_any_v2 and m.proto_v2 is not None:
            proto2 = normalize_rows(m.proto_v2)
            members2 = normalize_rows(m.members_v2) if m.members_v2 is not None and len(m.members_v2) > 0 else None
            subs2 = normalize_rows(m.sub_protos_v2) if m.sub_protos_v2 is not None and len(m.sub_protos_v2) > 0 else None
            s_v2 = _score_column(e2[valid_v2], proto2, members2, subs2, k)
            s1_sub = s_v1[valid_v2]
            veto_mask[valid_v2, j] = np.minimum(s1_sub, s_v2) < suggest_bar
            s[:, j] = s_v1
            s[valid_v2, j] = 0.45 * s1_sub + 0.55 * s_v2
        else:
            s[:, j] = s_v1
    return pids, s, veto_mask


def identity_scores(embeddings: np.ndarray, models: Dict[int, PersonModel], k: int = 3, *,
                    embeddings_v2: Optional[np.ndarray] = None) -> Tuple[List[int], np.ndarray]:
    """(person ids, N x P score matrix). Score = mean of the similarity to the
    person's prototype and the mean of the top-k most similar member faces (or
    0.25 * proto + 0.45 * sub_proto + 0.30 * top_k when sub_protos are built)."""
    if embeddings_v2 is not None:
        pids, s, _ = identity_scores_dual(embeddings, models, k=k, embeddings_v2=embeddings_v2)
        return pids, s
    pids = sorted(models)
    e = normalize_rows(embeddings)
    if not pids or len(e) == 0:
        return pids, np.zeros((len(e), len(pids)), dtype=np.float32)
    s = np.zeros((len(e), len(pids)), dtype=np.float32)
    for j, pid in enumerate(pids):
        m = models[pid]
        s[:, j] = _score_column(e, m.proto, m.members, m.sub_protos, k)
    return pids, s


# ---------------------------------------------------------------------------
# Matching faces to known people
# ---------------------------------------------------------------------------

@dataclass
class Match:
    index: int                 # position in the input
    person_id: Optional[int]
    score: float
    margin: float
    decision: Optional[str]    # "auto", "suggest" or None


def _group_by_frame(frame_keys: Sequence[Optional[Hashable]]) -> List[List[int]]:
    groups: Dict[Hashable, List[int]] = defaultdict(list)
    singles = []
    for i, key in enumerate(frame_keys):
        if key is None:
            singles.append([i])
        else:
            groups[key].append(i)
    return list(groups.values()) + singles


def _assign_within_frames(s: np.ndarray, frame_keys) -> np.ndarray:
    """Column index per row (-1 = none) so no two rows from the same frame share a column."""
    from scipy.optimize import linear_sum_assignment
    choice = np.full(s.shape[0], -1, dtype=int)
    if s.shape[1] == 0:
        return choice
    for idx in _group_by_frame(frame_keys):
        if len(idx) == 1:
            i = idx[0]
            if s[i].max() > -1:
                choice[i] = int(s[i].argmax())
            continue
        sub = s[idx]
        rows, cols = linear_sum_assignment(-sub)
        for r, c in zip(rows, cols):
            if sub[r, c] > -1:
                choice[idx[r]] = int(c)
    return choice


SAME_FRAME_REPEAT_FACE_SIM = 0.58
SAME_FRAME_REPEAT_CHAR_SIM = 0.86


def _same_frame_repeat_threshold(dim: int) -> float:
    return SAME_FRAME_REPEAT_CHAR_SIM if dim >= 700 else SAME_FRAME_REPEAT_FACE_SIM


def _same_frame_identity_match(
    e: np.ndarray,
    i: int,
    j: int,
    e2: Optional[np.ndarray] = None,
    valid_v2: Optional[np.ndarray] = None,
) -> bool:
    """True only when two faces in the same photo/frame are unmistakably the same person
    (e.g. a mirror reflection or multi-panel collage), requiring dual-model agreement when available."""
    thr = _same_frame_repeat_threshold(int(e.shape[1]))
    if float(e[i] @ e[j]) < thr:
        return False
    if e2 is not None and valid_v2 is not None and bool(valid_v2[i]) and bool(valid_v2[j]):
        if float(e2[i] @ e2[j]) < thr:
            return False
    return True


def _observation_penalties(
    e: np.ndarray,
    qualities: Sequence[float],
    frame_keys,
    params: GroupingParams,
    *,
    allow_same_frame_repeats: bool = False,
    e2: Optional[np.ndarray] = None,
    valid_v2: Optional[np.ndarray] = None,
) -> np.ndarray:
    """Require stronger evidence for low-quality detections and similar faces in the same frame."""
    penalties = 0.10 * np.clip(0.80 - np.asarray(qualities, dtype=np.float32), 0, 0.80)
    repeat_thr = _same_frame_repeat_threshold(int(e.shape[1])) if len(e) else SAME_FRAME_REPEAT_FACE_SIM
    has_v2 = e2 is not None and valid_v2 is not None and bool(np.any(valid_v2))
    for idx in _group_by_frame(frame_keys):
        if len(idx) < 2:
            continue
        faces = e[idx]
        idx_arr = np.asarray(idx, dtype=int)
        for offset in range(0, len(idx), 256):
            end = min(offset + 256, len(idx))
            similarities = faces[offset:end] @ faces.T
            similarities[np.arange(end - offset), np.arange(offset, end)] = -1.0
            if allow_same_frame_repeats:
                # Mirror / collage views of the same person are not look-alike strangers.
                same_id = similarities >= repeat_thr
                if has_v2:
                    sub_idx = idx_arr[offset:end]
                    sims2 = e2[sub_idx] @ e2[idx_arr].T
                    both_v2 = valid_v2[sub_idx, None] & valid_v2[None, idx_arr]
                    same_id = same_id & (~both_v2 | (sims2 >= repeat_thr))
                similarities = np.where(same_id, -1.0, similarities)
            penalties[idx[offset:end]] += np.clip(
                similarities.max(axis=1) - params.match_auto + params.match_margin, 0, 0.08)
    return penalties


def match_faces(embeddings: np.ndarray, models: Dict[int, PersonModel], params: GroupingParams,
                frame_keys: Optional[Sequence[Optional[Hashable]]] = None,
                rejected: Optional[Sequence[Iterable[int]]] = None,
                alike: Optional[Dict[int, set]] = None, *,
                adaptive_qualities: Optional[Sequence[float]] = None,
                embeddings_v2: Optional[np.ndarray] = None,
                allow_same_frame_repeats: bool = False) -> List[Match]:
    """Best known person for each face, honouring "not this person" feedback and
    the one-person-per-frame rule (with high-confidence mirror/collage repeat support when enabled).

    `alike` maps a person id to the people that are (almost certainly) the same real person, i.e.
    duplicates the user has not merged yet. Such a person is not a rival: a face that fits both
    halves of a split person clearly belongs to them, so the runner-up margin ignores them."""
    n = len(embeddings)
    if embeddings_v2 is not None:
        pids, s, veto_mask = identity_scores_dual(
            embeddings, models, embeddings_v2=embeddings_v2, suggest_bar=params.suggest
        )
    else:
        pids, s = identity_scores(embeddings, models)
        veto_mask = None
    if not pids:
        return [Match(i, None, 0.0, 0.0, None) for i in range(n)]
    col = {pid: j for j, pid in enumerate(pids)}
    if rejected:
        for i, rej in enumerate(rejected):
            for pid in rej or ():
                if pid in col:
                    s[i, col[pid]] = -2.0
    keys = frame_keys if frame_keys is not None else [None] * n
    choice = _assign_within_frames(s, keys)
    e_norm = normalize_rows(embeddings) if (adaptive_qualities is not None or allow_same_frame_repeats) else None
    e2_norm, valid_v2 = _normalize_valid_rows(embeddings_v2) if allow_same_frame_repeats else (None, None)
    if allow_same_frame_repeats and n >= 2 and e_norm is not None:
        dim = int(e_norm.shape[1])
        repeat_score_floor = params.match_auto if dim >= 700 else max(params.match_auto, 0.52)
        for idx in _group_by_frame(keys):
            if len(idx) < 2:
                continue
            taken_by_col: Dict[int, List[int]] = defaultdict(list)
            for i0 in idx:
                c0 = int(choice[i0])
                if c0 >= 0 and float(s[i0, c0]) >= params.match_auto:
                    taken_by_col[c0].append(i0)
            if not taken_by_col:
                continue
            for i in idx:
                best_c = int(s[i].argmax())
                if best_c == choice[i] or float(s[i, best_c]) < repeat_score_floor:
                    continue
                if veto_mask is not None and bool(veto_mask[i, best_c]):
                    continue
                if choice[i] >= 0 and float(s[i, best_c]) <= float(s[i, choice[i]]) + 0.05:
                    continue
                owners = taken_by_col.get(best_c)
                if not owners:
                    continue
                if any(_same_frame_identity_match(e_norm, i, i0, e2_norm, valid_v2) for i0 in owners):
                    choice[i] = best_c
                    owners.append(i)
    observation_penalties = (
        np.zeros(n)
        if adaptive_qualities is None
        else _observation_penalties(
            e_norm,
            adaptive_qualities,
            keys,
            params,
            allow_same_frame_repeats=allow_same_frame_repeats,
            e2=e2_norm,
            valid_v2=valid_v2,
        )
    )
    # Broad models need more evidence because one similar exemplar can otherwise
    # outweigh a poor fit with the identity's other saved views. Verified (named or
    # confirmed) people earn wide spread through genuine multi-angle coverage, not contamination.
    identity_penalties = [0.04 * max(0.0, 1.0 - float(np.median(models[pid].members @ models[pid].proto)))
                          if adaptive_qualities is not None and not models[pid].verified and len(models[pid].members) >= 3 else 0.0
                          for pid in pids]
    out = []
    for i in range(n):
        j = choice[i]
        if j < 0:
            out.append(Match(i, None, 0.0, 0.0, None))
            continue
        score = float(s[i, j])
        if alike and alike.get(pids[j]):
            keep = np.ones(s.shape[1], dtype=bool)
            keep[j] = False
            for twin in alike[pids[j]]:
                if twin in col:
                    keep[col[twin]] = False
            others = s[i][keep]
        else:
            others = np.delete(s[i], j)
        runner_up = float(others.max()) if len(others) else 0.0
        margin = score - max(runner_up, 0.0)
        extra = float(observation_penalties[i]) + identity_penalties[j]
        if score >= params.match_auto + extra and margin >= params.match_margin + extra / 2:
            decision = "suggest" if (veto_mask is not None and bool(veto_mask[i, j])) else "auto"
        elif score >= params.suggest:
            decision = "suggest"
        else:
            decision = None
        out.append(Match(i, pids[j] if decision else None, score, margin, decision))
    return out


# ---------------------------------------------------------------------------
# Clustering faces nobody has named yet
# ---------------------------------------------------------------------------

@dataclass
class Cluster:
    indices: List[int]    # positions in the input
    cohesion: float       # mean pairwise similarity
    quality: float        # mean face quality
    weakest_identity: float = 1.0


def _key_sets(frame_keys: Sequence[Optional[Hashable]]) -> List[set]:
    return [set() if k is None else {k} for k in frame_keys]


def _cannot_link_mask(key_sets: Sequence[set]) -> np.ndarray:
    """n x n: True where two items share a photo / frame (an item may stand for several faces)."""
    n = len(key_sets)
    mask = np.zeros((n, n), dtype=bool)
    by_key: Dict[Hashable, List[int]] = defaultdict(list)
    for i, keys in enumerate(key_sets):
        for k in keys:
            by_key[k].append(i)
    for idx in by_key.values():
        if len(idx) > 1:
            ix = np.asarray(idx)
            mask[np.ix_(ix, ix)] = True
    np.fill_diagonal(mask, False)
    return mask


# Two branches of the clustering tree that share two or more photos / frames, and at least this share of
# the smaller one's, are different people seen together (two people through one video): never merged.
# A single conflict (a mirror selfie, a photo of a photo: one person twice in one picture) keeps the old
# rule - a maximal distance inside the average, then cluster_faces keeps one face per frame.
FRAME_CONFLICT_SHARE = 0.2


def _constrained_cut(z: np.ndarray, key_sets: Sequence[set], distance: float) -> np.ndarray:
    """Flat clusters from an average-linkage tree: the largest subtrees that merged below `distance`
    without joining two branches that share many photos / frames (FRAME_CONFLICT_SHARE). Without frame
    conflicts this is exactly the plain cut (merges at a height below the threshold are kept)."""
    n = len(key_sets)
    total = n + len(z)
    keys: List[Optional[set]] = [set(k) for k in key_sets] + [None] * len(z)
    clash = [False] * total     # this subtree holds a refused merge: it is no cluster
    for i, (a, b, _, _) in enumerate(z):
        a, b, node = int(a), int(b), n + i
        if clash[a] or clash[b]:
            clash[node] = True
        else:
            big, small = (keys[a], keys[b]) if len(keys[a]) >= len(keys[b]) else (keys[b], keys[a])
            shared = sum(1 for k in small if k in big)
            if shared >= 2 and shared >= FRAME_CONFLICT_SHARE * len(small):
                clash[node] = True
            else:
                big.update(small)
                keys[node] = big
        keys[a] = keys[b] = None
    labels = np.full(n, -1, dtype=int)
    next_label = 0
    stack = [total - 1]
    while stack:
        node = stack.pop()
        if node >= n and (clash[node] or z[node - n, 2] >= distance):
            stack.extend((int(z[node - n, 0]), int(z[node - n, 1])))
            continue
        leaves, todo = [], [node]
        while todo:
            x = todo.pop()
            if x < n:
                leaves.append(x)
            else:
                todo.extend((int(z[x - n, 0]), int(z[x - n, 1])))
        labels[leaves] = next_label
        next_label += 1
    return labels


def _average_linkage(e: np.ndarray, frame_keys, distance: float,
                     key_sets: Optional[Sequence[set]] = None,
                     penalties: Optional[np.ndarray] = None) -> np.ndarray:
    """Average-linkage labels at `distance`, with the one-person-per-frame rule as a HARD constraint.

    Same-frame pairs still get the maximum distance (it delays such merges), but on its own that is only
    a penalty inside an average: two people who share 80 video frames have 6400 cross pairs and 80
    "same-frame" ones, so they used to fuse. The tree is therefore never cut into a cluster that joins
    two branches sharing several frames (see FRAME_CONFLICT_SHARE). `key_sets` (one set per row) replaces
    `frame_keys` when a row stands for several faces (the big-inbox micro-clusters)."""
    from scipy.cluster.hierarchy import linkage
    from scipy.spatial.distance import squareform
    if len(e) == 1:
        return np.zeros(1, dtype=int)
    sets = list(key_sets) if key_sets is not None else _key_sets(frame_keys)
    d = np.clip(1.0 - e @ e.T, 0.0, 2.0).astype(np.float64)
    if penalties is not None:
        # Use the weaker observation's evidence for each pair.
        d += np.maximum(penalties[:, None], penalties[None, :])
    d[_cannot_link_mask(sets)] = 2.0
    d = (d + d.T) / 2.0
    np.fill_diagonal(d, 0.0)
    z = linkage(squareform(d, checks=False), method="average")
    return _constrained_cut(z, sets, distance)


def _leader_then_link(e: np.ndarray, q: np.ndarray, frame_keys, distance: float,
                      micro: float = 0.25, penalties: Optional[np.ndarray] = None) -> np.ndarray:
    """For big inboxes: fold near-identical faces into micro-clusters first, then
    average-link the micro-cluster centroids. Keeps memory O(N * leaders).
    A micro-cluster never takes two faces of one frame, and two micro-clusters that share a frame
    never end up in one cluster."""
    order = np.argsort(-q)
    leaders: List[int] = []
    lead_keys: List[set] = []
    lead_vecs = np.zeros_like(e)
    owner = np.full(len(e), -1, dtype=int)
    if penalties is not None:
        micro = min(micro, 0.8 * distance)
    for i in order:
        key = frame_keys[i]
        if leaders:
            sims = lead_vecs[:len(leaders)] @ e[i]
            if penalties is not None:
                sims -= np.maximum(penalties[i], penalties[leaders])
            j = int(sims.argmax())
            if 1.0 - sims[j] <= micro and (key is None or key not in lead_keys[j]):
                owner[i] = j
                if key is not None:
                    lead_keys[j].add(key)
                continue
        owner[i] = len(leaders)
        lead_vecs[len(leaders)] = e[i]
        leaders.append(int(i))
        lead_keys.append(set() if key is None else {key})
    cents = normalize_rows(np.stack([e[owner == j].mean(0) for j in range(len(leaders))]))
    lead_penalties = None
    if penalties is not None:
        lead_penalties = np.zeros(len(leaders), dtype=np.float32)
        np.maximum.at(lead_penalties, owner, penalties)
    lead_labels = _average_linkage(cents, None, distance, key_sets=lead_keys, penalties=lead_penalties)
    return lead_labels[owner]


def _finalize_clusters(
    e: np.ndarray,
    q: np.ndarray,
    keys: Sequence[Optional[Hashable]],
    labels: np.ndarray,
    params: GroupingParams,
    *,
    adaptive: bool = False,
    e2: Optional[np.ndarray] = None,
    valid_v2: Optional[np.ndarray] = None,
    build_subs: bool = False,
    allow_same_frame_repeats: bool = False,
) -> List[Cluster]:
    """Enforce one-face-per-frame (allowing verified mirror/collage repeats when enabled),
    drop tiny clusters, attach loose faces, merge alike groups, and score."""
    # One face per frame per cluster: keep the member closest to the cluster centre
    for lab in set(labels[labels >= 0].tolist()):
        idx = np.where(labels == lab)[0]
        centre = normalize_rows(e[idx].mean(0))
        seen: Dict[Hashable, int] = {}
        for i in idx[np.argsort(-(e[idx] @ centre))]:
            key = keys[i]
            if key is None:
                continue
            if key in seen:
                if allow_same_frame_repeats and _same_frame_identity_match(e, int(i), seen[key], e2, valid_v2):
                    continue
                labels[i] = -1
            else:
                seen[key] = int(i)

    # Drop clusters that are too small to count as a group
    for lab in set(labels[labels >= 0].tolist()):
        if (labels == lab).sum() < params.min_group_size:
            labels[labels == lab] = -1

    # Let the leftovers (low quality, ejected, singletons) join a group they clearly belong to
    group_labels = sorted(set(labels[labels >= 0].tolist()))
    loose = np.where(labels < 0)[0]
    if group_labels and len(loose):
        models = build_person_models(e[labels >= 0], labels[labels >= 0].tolist(), q[labels >= 0])
        has_v2 = e2 is not None and valid_v2 is not None and bool(np.any(valid_v2))
        if build_subs or has_v2:
            for lab, m in models.items():
                if build_subs:
                    m.sub_protos = build_sub_prototypes(m.members)
                if has_v2:
                    idx_lab = np.where(labels == lab)[0]
                    v2_idx = idx_lab[valid_v2[idx_lab]]
                    if len(v2_idx):
                        w = np.clip(q[v2_idx], 0.05, 1.0) ** 2
                        m.proto_v2 = normalize_rows((e2[v2_idx] * w[:, None]).sum(0))
                        order = v2_idx[np.argsort(-q[v2_idx])]
                        m.members_v2 = e2[order]
                        if build_subs:
                            m.sub_protos_v2 = build_sub_prototypes(m.members_v2)
        loose_v2 = e2[loose] if has_v2 and bool(np.any(valid_v2[loose])) else None
        matches = match_faces(
            e[loose],
            models,
            params,
            adaptive_qualities=q[loose] if adaptive else None,
            embeddings_v2=loose_v2,
            allow_same_frame_repeats=allow_same_frame_repeats,
        )
        repeat_floor = params.match_auto if int(e.shape[1]) >= 700 else max(params.match_auto, 0.55)
        for m in matches:
            if m.decision != "auto":
                continue
            i = int(loose[m.index])
            members = np.where(labels == m.person_id)[0]
            same_frame_members = [int(j) for j in members if keys[i] is not None and keys[j] == keys[i]]
            if same_frame_members:
                if not (
                    allow_same_frame_repeats
                    and m.score >= repeat_floor
                    and all(_same_frame_identity_match(e, i, j, e2, valid_v2) for j in same_frame_members)
                ):
                    continue
            labels[i] = m.person_id

    labels = _merge_alike_groups(
        e, q, keys, labels, params.merge_auto,
        e2=e2, valid_v2=valid_v2, allow_same_frame_repeats=allow_same_frame_repeats,
    )

    clusters = []
    for lab in set(labels[labels >= 0].tolist()):
        idx = np.where(labels == lab)[0]
        members = e[idx].astype(np.float64)
        k = len(idx)
        # The sum of pairwise dot products is the squared norm of the sum.
        # Remove the diagonal to score only pairs of distinct observations.
        total = members.sum(axis=0)
        cohesion = float((total @ total - np.einsum("ij,ij->", members, members)) /
                         (k * (k - 1))) if k > 1 else 1.0
        weakest = 1.0
        if adaptive and k > 1:
            rest = total - members
            weakest = float(np.min(np.einsum("ij,ij->i", normalize_rows(rest), members)))
        clusters.append(Cluster(idx.tolist(), cohesion, float(q[idx].mean()), weakest))
    clusters.sort(key=lambda c: (-len(c.indices), -c.cohesion))
    return clusters


def cluster_faces(embeddings: np.ndarray, qualities: Sequence[float], params: GroupingParams,
                  frame_keys: Optional[Sequence[Optional[Hashable]]] = None,
                  direct_limit: int = 2500, *, adaptive: bool = False) -> List[Cluster]:
    """Groups of faces that look like one person, biggest first. Faces that fit
    no group are simply left out."""
    e = normalize_rows(embeddings)
    n = len(e)
    if n == 0:
        return []
    q = np.asarray(qualities, dtype=np.float32)
    keys = list(frame_keys) if frame_keys is not None else [None] * n

    seeds = np.where(q >= params.seed_quality)[0]
    labels = np.full(n, -1, dtype=int)
    if len(seeds) >= 2:
        seed_keys = [keys[i] for i in seeds]
        penalties = _observation_penalties(e, q, keys, params)[seeds] if adaptive else None
        if len(seeds) <= direct_limit:
            seed_labels = _average_linkage(e[seeds], seed_keys, params.cluster_distance, penalties=penalties)
        else:
            seed_labels = _leader_then_link(e[seeds], q[seeds], seed_keys, params.cluster_distance,
                                            penalties=penalties)
        labels[seeds] = seed_labels
    elif len(seeds) == 1:
        labels[seeds] = 0

    return _finalize_clusters(e, q, keys, labels, params, adaptive=adaptive)


def _mutual_knn_graph(
    e: np.ndarray,
    keys: Sequence[Optional[Hashable]],
    edge_floor: float,
    k: int = 30,
    *,
    penalties: Optional[np.ndarray] = None,
    e2: Optional[np.ndarray] = None,
    valid_v2: Optional[np.ndarray] = None,
    pair_create_bar: float = 1.01,
) -> List[List[Tuple[int, float]]]:
    """Chunked exact top-k mutual k-NN graph with shared-neighbor consistency filtering."""
    m = len(e)
    if m < 2 or k < 1:
        return [[] for _ in range(m)]
    kk = min(k, m - 1)
    idx_by_key: Dict[Hashable, List[int]] = defaultdict(list)
    for idx, key in enumerate(keys):
        if key is not None:
            idx_by_key[key].append(idx)

    top_sets: List[Dict[int, float]] = [{} for _ in range(m)]
    has_v2 = e2 is not None and valid_v2 is not None and bool(np.any(valid_v2))
    for start in range(0, m, 1024):
        end = min(start + 1024, m)
        sims = e[start:end] @ e.T
        if has_v2:
            sims2 = e2[start:end] @ e2.T
            both_v2 = valid_v2[start:end, None] & valid_v2[None, :]
            veto = both_v2 & (np.minimum(sims, sims2) < edge_floor - 0.06)
            sims = np.where(both_v2, 0.45 * sims + 0.55 * sims2, sims)
            sims[veto] = -2.0
        if penalties is not None:
            sims = sims - np.maximum(penalties[start:end, None], penalties[None, :])
        sims[np.arange(end - start), np.arange(start, end)] = -2.0
        for row_idx in range(start, end):
            key = keys[row_idx]
            if key is not None:
                same = idx_by_key[key]
                if len(same) > 1:
                    sims[row_idx - start, same] = -2.0
        if kk < m:
            top_cols = np.argpartition(sims, m - kk, axis=1)[:, -kk:]
        else:
            top_cols = np.broadcast_to(np.arange(m), (end - start, m))
        row_arange = np.arange(end - start)[:, None]
        top_vals = sims[row_arange, top_cols]
        for r in range(end - start):
            cols = top_cols[r]
            vals = top_vals[r]
            valid = vals >= edge_floor
            if np.any(valid):
                top_sets[start + r] = {int(c): float(v) for c, v in zip(cols[valid], vals[valid])}

    adj: List[List[Tuple[int, float]]] = [[] for _ in range(m)]
    for i in range(m):
        ni = top_sets[i]
        deg_i = len(ni)
        if deg_i == 0:
            continue
        for j, sim_ij in ni.items():
            if j <= i:
                continue
            nj = top_sets[j]
            if i not in nj:
                continue
            deg_j = len(nj)
            shared = len(ni.keys() & nj.keys())
            if deg_i >= 3 and deg_j >= 3 and shared < 1 and sim_ij < pair_create_bar:
                continue
            union = deg_i + deg_j - shared
            jaccard = (shared / union) if union > 0 else 0.0
            weight = sim_ij * (0.7 + 0.3 * jaccard)
            adj[i].append((j, weight))
            adj[j].append((i, weight))
    return adj


def _constrained_label_propagation(
    adj: List[List[Tuple[int, float]]],
    q: np.ndarray,
    keys: Sequence[Optional[Hashable]],
    max_rounds: int = 25,
) -> np.ndarray:
    """Weighted Chinese-Whispers label propagation respecting single-frame uniqueness."""
    m = len(adj)
    lab = np.arange(m, dtype=int)
    label_frames: Dict[int, set] = {
        i: ({keys[i]} if keys[i] is not None else set()) for i in range(m)
    }
    order = sorted(range(m), key=lambda i: (-float(q[i]), i))
    for _ in range(max_rounds):
        changed = False
        for i in order:
            nbrs = adj[i]
            if not nbrs:
                continue
            weights: Dict[int, float] = defaultdict(float)
            for j, w in nbrs:
                weights[int(lab[j])] += w
            cur = int(lab[i])
            ki = keys[i]
            best_label = cur
            for cand, _ in sorted(weights.items(), key=lambda kv: (-kv[1], kv[0])):
                if cand == cur:
                    best_label = cur
                    break
                if ki is None or ki not in label_frames[cand]:
                    best_label = cand
                    break
            if best_label != cur:
                if ki is not None:
                    label_frames[cur].discard(ki)
                    label_frames[best_label].add(ki)
                lab[i] = best_label
                changed = True
        if not changed:
            break
    return lab


def graph_cluster_faces(
    embeddings: np.ndarray,
    qualities: Sequence[float],
    params: GroupingParams,
    frame_keys: Optional[Sequence[Optional[Hashable]]] = None,
    *,
    adaptive: bool = False,
    embeddings_v2: Optional[np.ndarray] = None,
    k: int = 30,
) -> List[Cluster]:
    """Mutual k-NN + shared-neighbor + constrained label-propagation face clustering (O(N * k) memory)."""
    e = normalize_rows(embeddings)
    n = len(e)
    if n == 0:
        return []
    q = np.asarray(qualities, dtype=np.float32)
    keys = list(frame_keys) if frame_keys is not None else [None] * n
    e2, valid_v2 = _normalize_valid_rows(embeddings_v2)
    if e2 is not None and len(e2) != n:
        raise ValueError(f"embeddings_v2 length ({len(e2)}) must match embeddings ({n})")

    seeds = np.where(q >= params.seed_quality)[0]
    labels = np.full(n, -1, dtype=int)
    if len(seeds) >= 2:
        seed_keys = [keys[i] for i in seeds]
        penalties = (
            _observation_penalties(
                e, q, keys, params,
                allow_same_frame_repeats=True, e2=e2, valid_v2=valid_v2,
            )[seeds]
            if adaptive
            else None
        )
        edge_floor = 1.0 - params.cluster_distance
        adj = _mutual_knn_graph(
            e[seeds],
            seed_keys,
            edge_floor,
            k=k,
            penalties=penalties,
            e2=e2[seeds] if e2 is not None else None,
            valid_v2=valid_v2[seeds] if valid_v2 is not None else None,
            pair_create_bar=max(params.pair_create_cohesion, 0.55),
        )
        labels[seeds] = _constrained_label_propagation(adj, q[seeds], seed_keys, max_rounds=25)
    elif len(seeds) == 1:
        labels[seeds] = 0

    return _finalize_clusters(
        e, q, keys, labels, params,
        adaptive=adaptive, e2=e2, valid_v2=valid_v2, build_subs=True,
        allow_same_frame_repeats=True,
    )


def split_contaminated_person(
    embeddings: np.ndarray,
    qualities: Sequence[float],
    frame_keys: Optional[Sequence[Optional[Hashable]]] = None,
    confirmed_indices: Sequence[int] = (),
    *,
    embeddings_v2: Optional[np.ndarray] = None,
    min_intruder_size: int = 2,
) -> Dict[str, object]:
    """Separate a person's faces into core identity, coherent intruder groups, and clear outliers."""
    e = normalize_rows(embeddings)
    n = len(e)
    if n == 0:
        return {"core_indices": [], "intruder_groups": [], "outlier_indices": []}
    q = np.clip(np.asarray(qualities, dtype=np.float32), 0.05, 1.0)
    keys = list(frame_keys) if frame_keys is not None else [None] * n
    e2, valid_v2 = _normalize_valid_rows(embeddings_v2)
    if e2 is not None and len(e2) != n:
        raise ValueError(f"embeddings_v2 length ({len(e2)}) must match embeddings ({n})")
    confirmed = {int(i) for i in confirmed_indices if 0 <= int(i) < n}

    if n == 1:
        return {"core_indices": [0], "intruder_groups": [], "outlier_indices": []}

    adj = _mutual_knn_graph(
        e,
        keys,
        edge_floor=0.42,
        k=min(30, n - 1),
        e2=e2,
        valid_v2=valid_v2,
        pair_create_bar=0.60,
    )
    lab = _constrained_label_propagation(adj, q, keys, max_rounds=25)
    communities: Dict[int, List[int]] = defaultdict(list)
    for i, c in enumerate(lab.tolist()):
        communities[c].append(i)

    core_set: set = set()
    core_comm_ids: set = set()
    if confirmed:
        for cid, idxs in communities.items():
            if confirmed.intersection(idxs):
                core_comm_ids.add(cid)
                core_set.update(idxs)
    else:
        best_cid, best_comm = max(
            communities.items(),
            key=lambda kv: (float(q[kv[1]].sum()), len(kv[1]), -min(kv[1])),
        )
        core_comm_ids.add(best_cid)
        core_set = set(best_comm)

    core_idx = sorted(core_set)
    w = q[core_idx] ** 2
    core_proto = normalize_rows((e[core_idx] * w[:, None]).sum(axis=0))
    sim_to_core = (e @ core_proto).astype(np.float64)

    has_v2 = e2 is not None and valid_v2 is not None and bool(np.any(valid_v2[core_idx]))
    if has_v2:
        v2_core = [i for i in core_idx if valid_v2[i]]
        w2 = q[v2_core] ** 2
        core_proto_v2 = normalize_rows((e2[v2_core] * w2[:, None]).sum(axis=0))
        s2_all = (e2 @ core_proto_v2).astype(np.float64)
        for i in range(n):
            if valid_v2[i]:
                s1 = sim_to_core[i]
                s2 = s2_all[i]
                sim_to_core[i] = min(s1, s2) if min(s1, s2) < 0.25 else (0.45 * s1 + 0.55 * s2)

    intruder_groups = []
    outliers: List[int] = []
    # Check unconfirmed outliers inside core if core has multiple faces
    if len(core_set) > 1:
        for i in list(core_idx):
            if i not in confirmed and sim_to_core[i] < 0.25 and len(core_set) > 1:
                core_set.remove(i)
                outliers.append(i)

    for cid, idxs in communities.items():
        if cid in core_comm_ids:
            continue
        if len(idxs) >= min_intruder_size:
            members = e[idxs].astype(np.float64)
            total = members.sum(axis=0)
            cohesion = (float((total @ total - np.einsum("ij,ij->", members, members)) /
                              (len(idxs) * (len(idxs) - 1)))
                        if len(idxs) > 1 else 1.0)
            mean_sim = float(np.mean([sim_to_core[i] for i in idxs]))
            intruder_groups.append({
                "indices": sorted(idxs),
                "cohesion": round(cohesion, 4),
                "mean_sim_to_core": round(mean_sim, 4),
            })
        else:
            for i in idxs:
                if sim_to_core[i] < 0.25:
                    outliers.append(i)
                else:
                    core_set.add(i)

    intruder_groups.sort(key=lambda g: (-len(g["indices"]), -g["cohesion"]))
    return {
        "core_indices": sorted(core_set),
        "intruder_groups": intruder_groups,
        "outlier_indices": sorted(outliers),
    }


def _merge_alike_groups(e: np.ndarray, q: np.ndarray, keys, labels: np.ndarray, threshold: float, *,
                        e2: Optional[np.ndarray] = None,
                        valid_v2: Optional[np.ndarray] = None,
                        allow_same_frame_repeats: bool = False) -> np.ndarray:
    """Average linkage stops early on pose-split groups of one person; fold
    groups whose person-pair score clears `threshold` (union-find, best pair
    first, never across a same-frame conflict unless all shared-frame pairs are verified repeats)."""
    labs = sorted(set(labels[labels >= 0].tolist()))
    if len(labs) < 2:
        return labels
    models = build_person_models(e[labels >= 0], labels[labels >= 0].tolist(), q[labels >= 0])
    has_v2 = e2 is not None and valid_v2 is not None and bool(np.any(valid_v2))
    if has_v2:
        for lab, m in models.items():
            idx_lab = np.where(labels == lab)[0]
            v2_idx = idx_lab[valid_v2[idx_lab]]
            if len(v2_idx):
                w = np.clip(q[v2_idx], 0.05, 1.0) ** 2
                m.proto_v2 = normalize_rows((e2[v2_idx] * w[:, None]).sum(0))
                order = v2_idx[np.argsort(-q[v2_idx])]
                m.members_v2 = e2[order]
    protos = np.stack([models[lab].proto for lab in labs])
    quick = _pair_quick_matrix(models, labs, protos)
    pairs = []
    ii, jj = np.nonzero(np.triu(quick >= threshold - 0.15, 1))
    for i, j in zip(ii.tolist(), jj.tolist()):
        a, b = labs[i], labs[j]
        sc = person_pair_score(models[a], models[b])
        if sc >= threshold:
            pairs.append((sc, a, b))
    parent = {lab: lab for lab in labs}
    members_by_frame: Dict[int, Dict[Hashable, List[int]]] = {}
    for lab in labs:
        by_f: Dict[Hashable, List[int]] = defaultdict(list)
        for i in np.where(labels == lab)[0]:
            if keys[i] is not None:
                by_f[keys[i]].append(int(i))
        members_by_frame[lab] = by_f

    def root(x):
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    for _, a, b in sorted(pairs, reverse=True):
        ra, rb = root(a), root(b)
        if ra == rb:
            continue
        shared_keys = members_by_frame[ra].keys() & members_by_frame[rb].keys()
        if shared_keys:
            if not allow_same_frame_repeats:
                continue
            if not all(
                _same_frame_identity_match(e, ia, ib, e2, valid_v2)
                for fk in shared_keys
                for ia in members_by_frame[ra][fk]
                for ib in members_by_frame[rb][fk]
            ):
                continue
        parent[rb] = ra
        for fk, idxs in members_by_frame.pop(rb).items():
            members_by_frame[ra][fk].extend(idxs)
    out = labels.copy()
    for lab in labs:
        out[labels == lab] = root(lab)
    return out


def should_auto_create(cluster: Cluster, params: GroupingParams, *, adaptive: bool = False) -> bool:
    n = len(cluster.indices)
    if adaptive and (cluster.quality < params.seed_quality or
                     cluster.weakest_identity < max(params.match_auto, 1.0 - params.cluster_distance)):
        return False
    if n >= params.auto_create_size and cluster.cohesion >= params.auto_create_cohesion:
        return True
    # someone seen in just two photos: only when the two faces are unmistakably one person
    return n == 2 and cluster.cohesion >= params.pair_create_cohesion


# ---------------------------------------------------------------------------
# Duplicate people
# ---------------------------------------------------------------------------

def _pair_quick_matrix(models: Dict[int, PersonModel], pids: Sequence[int], protos: np.ndarray) -> np.ndarray:
    """Fast prototype cosine prefilter, taking max(v1, v2) where both sides have v2 prototypes."""
    quick = protos @ protos.T
    v2_idx = [i for i, p in enumerate(pids) if models[p].proto_v2 is not None]
    if len(v2_idx) >= 2:
        ix = np.asarray(v2_idx)
        protos_v2 = normalize_rows(np.stack([models[pids[i]].proto_v2 for i in v2_idx]))
        q2 = protos_v2 @ protos_v2.T
        quick[np.ix_(ix, ix)] = np.maximum(quick[np.ix_(ix, ix)], q2)
    return quick


def _single_space_pair_score(proto_a: np.ndarray, members_a: np.ndarray,
                             proto_b: np.ndarray, members_b: np.ndarray,
                             top: int = 5) -> float:
    proto = float(proto_a @ proto_b)
    cross = members_a[:50] @ members_b[:50].T
    best = np.sort(cross.max(1))[::-1][:top]
    return 0.5 * proto + 0.5 * float(best.mean())


def person_pair_score(a: PersonModel, b: PersonModel, top: int = 5, *,
                      veto_bar: float = 0.25) -> float:
    s_v1 = _single_space_pair_score(a.proto, a.members, b.proto, b.members, top=top)
    if (a.proto_v2 is not None and b.proto_v2 is not None
            and a.members_v2 is not None and len(a.members_v2) > 0
            and b.members_v2 is not None and len(b.members_v2) > 0):
        s_v2 = _single_space_pair_score(
            normalize_rows(a.proto_v2), normalize_rows(a.members_v2),
            normalize_rows(b.proto_v2), normalize_rows(b.members_v2),
            top=top,
        )
        if min(s_v1, s_v2) < veto_bar:
            return min(s_v1, s_v2)
        return 0.45 * s_v1 + 0.55 * s_v2
    return s_v1


def suggest_merges(models: Dict[int, PersonModel], params: GroupingParams,
                   distinct: Optional[Iterable[Tuple[int, int]]] = None) -> List[Tuple[int, int, float]]:
    """(person a, person b, score) pairs that may be the same person, best first.
    Pairs the user already marked as different are skipped."""
    skip = {frozenset(p) for p in (distinct or ())}
    pids = sorted(models)
    if len(pids) < 2:
        return []
    protos = np.stack([models[p].proto for p in pids])
    quick = _pair_quick_matrix(models, pids, protos)
    out = []
    # row-major over the upper triangle = the order of the nested loops this replaces
    ii, jj = np.nonzero(np.triu(quick >= params.merge_suggest - 0.15, 1))
    for i, j in zip(ii.tolist(), jj.tolist()):
        if frozenset((pids[i], pids[j])) in skip:
            continue
        sc = person_pair_score(models[pids[i]], models[pids[j]])
        if sc >= params.merge_suggest:
            out.append((pids[i], pids[j], round(sc, 4)))
    out.sort(key=lambda t: -t[2])
    return out


def auto_merge_people(models: Dict[int, PersonModel], provisional: Iterable[int], threshold: float,
                      distinct: Optional[Iterable[Tuple[int, int]]] = None, *,
                      params: Optional[GroupingParams] = None) -> List[Tuple[int, int, float]]:
    """(absorb, into, score): people the grouping created on its own that clearly are another person.

    A person split in two (an early scan round saw only part of their photos, or two poses) used to stay
    two people for good: apply mode never merged people, only review asked "same person?". Here only
    PROVISIONAL people (made by grouping, not named / confirmed / locked by the user) are ever absorbed, and
    two people the user owns are never joined, even through a provisional one. Pairs are taken best first
    (union-find); a join is refused when any pair across the two sides is distinct (the user said so, or
    they appear in one photo / frame). Each side's target is its user-owned person, else its biggest."""
    prov = set(provisional) & set(models)
    if not prov or len(models) < 2:
        return []
    skip = {frozenset(p) for p in (distinct or ())}
    pids = sorted(models)
    protos = np.stack([models[p].proto for p in pids])
    quick = _pair_quick_matrix(models, pids, protos)
    pairs = []
    ii, jj = np.nonzero(np.triu(quick >= threshold - 0.15, 1))
    for i, j in zip(ii.tolist(), jj.tolist()):
        a, b = pids[i], pids[j]
        if (a not in prov and b not in prov) or frozenset((a, b)) in skip:
            continue
        sc = person_pair_score(models[a], models[b])
        if sc >= threshold - 0.05:
            pairs.append((sc, a, b))
    # mutual best: each side's most alike person is the other one. A look-alike relative scoring just over
    # the bar still loses to the half of himself, so it is never pulled in through a third person.
    choices: Dict[int, List[float]] = defaultdict(list)
    for sc, a, b in pairs:
        choices[a].append(sc)
        choices[b].append(sc)
    for scores in choices.values():
        scores.sort(reverse=True)
    pairs = [(sc, a, b) for sc, a, b in pairs
             if sc >= threshold and sc >= choices[a][0] and sc >= choices[b][0]]
    if params is not None:
        def _members_agree(scores: np.ndarray, vetoes: Optional[np.ndarray] = None) -> bool:
            if len(scores) == 0:
                return False
            if len(scores) <= 3:
                if float(np.min(scores)) < params.match_auto:
                    return False
                if vetoes is not None and bool(np.any(vetoes)):
                    return False
                return True
            if float(np.median(scores)) < params.match_auto:
                return False
            if float(np.percentile(scores, 10)) < params.suggest:
                return False
            if vetoes is not None:
                top_half = np.argsort(-scores)[: max(2, len(scores) // 2)]
                if bool(np.any(vetoes[top_half])):
                    return False
            return True

        def supported(sc, a, b):
            for source, target in ((a, b), (b, a)):
                rivals = choices[source]
                if len(rivals) > 1 and sc - rivals[1] < params.match_margin / 2:
                    return False
                ms, mt = models[source], models[target]
                has_v2_both = (ms.members_v2 is not None and len(ms.members_v2) > 0
                               and mt.proto_v2 is not None)
                if has_v2_both and len(ms.members_v2) == len(ms.members):
                    _, s_mat, v_mat = identity_scores_dual(
                        ms.members, {target: mt},
                        embeddings_v2=ms.members_v2, suggest_bar=params.suggest,
                    )
                    if not _members_agree(s_mat[:, 0], v_mat[:, 0]):
                        return False
                else:
                    _, s_mat = identity_scores(ms.members, {target: mt})
                    if not _members_agree(s_mat[:, 0]):
                        return False
                    if has_v2_both:
                        proto2 = normalize_rows(mt.proto_v2)
                        members2 = (normalize_rows(mt.members_v2)
                                    if mt.members_v2 is not None and len(mt.members_v2) > 0 else None)
                        subs2 = (normalize_rows(mt.sub_protos_v2)
                                 if mt.sub_protos_v2 is not None and len(mt.sub_protos_v2) > 0 else None)
                        s2 = _score_column(normalize_rows(ms.members_v2), proto2, members2, subs2, k=3)
                        if not _members_agree(s2):
                            return False
            return True

        pairs = [(sc, a, b) for sc, a, b in pairs if supported(sc, a, b)]
    if not pairs:
        return []
    parent = {p: p for p in pids}
    members = {p: {p} for p in pids}

    def root(x):
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    best: Dict[int, float] = {}
    for sc, a, b in sorted(pairs, reverse=True):
        ra, rb = root(a), root(b)
        if ra == rb:
            continue
        if sum(1 for p in members[ra] | members[rb] if p not in prov) > 1:
            continue
        if any(frozenset((x, y)) in skip for x in members[ra] for y in members[rb]):
            continue
        parent[rb] = ra
        members[ra] |= members.pop(rb)
        best[a] = max(best.get(a, 0.0), sc)
        best[b] = max(best.get(b, 0.0), sc)
    out = []
    for r, group in members.items():
        if len(group) < 2:
            continue
        owned = [p for p in group if p not in prov]
        into = owned[0] if owned else max(group, key=lambda p: (models[p].count, -p))
        for p in sorted(group):
            if p != into:
                out.append((p, into, round(best.get(p, 0.0), 4)))
    out.sort(key=lambda t: (-t[2], t[0]))
    return out


# ---------------------------------------------------------------------------
# Faces <-> bodies within one image
# ---------------------------------------------------------------------------

HEAD_KPTS = (0, 1, 2, 3, 4)
KPT_VISIBLE = 0.3


def _inter(a, b) -> float:
    w = min(a[2], b[2]) - max(a[0], b[0])
    h = min(a[3], b[3]) - max(a[1], b[1])
    return max(0.0, w) * max(0.0, h)


def face_body_score(face_box, body_box, face_kps=None, body_kpts=None, body_kpt_scores=None) -> float:
    """0..1 plausibility that this face belongs to this body."""
    fx1, fy1, fx2, fy2 = [float(v) for v in face_box[:4]]
    bx1, by1, bx2, by2 = [float(v) for v in body_box[:4]]
    fw, fh = max(fx2 - fx1, 1.0), max(fy2 - fy1, 1.0)
    bw, bh = max(bx2 - bx1, 1.0), max(by2 - by1, 1.0)
    containment = _inter((fx1, fy1, fx2, fy2), (bx1, by1, bx2, by2)) / (fw * fh)
    if containment < 0.5:
        # A detector can start the body box at the shoulders. Recover a clipped
        # head only when two detectors locate the same nose and the head pose agrees.
        if containment >= .20 and face_kps is not None and body_kpts is not None and body_kpt_scores is not None:
            points = np.asarray(body_kpts)
            scores = np.asarray(body_kpt_scores)
            reliable = [i for i in HEAD_KPTS if scores[i] >= .65]
            if 0 in reliable and len(reliable) >= 3:
                inside = sum(fx1 <= points[i, 0] <= fx2 and fy1 <= points[i, 1] <= fy2 for i in reliable)
                nose_gap = np.linalg.norm(np.asarray(face_kps)[2] - points[0]) / fw
                if inside >= 3 and nose_gap <= .15:
                    return float(.65 + .20 * inside / len(reliable) - nose_gap)
        return 0.0
    rel_y = ((fy1 + fy2) / 2 - by1) / bh
    rel_x = ((fx1 + fx2) / 2 - bx1) / bw
    v_upright = 1.0 if rel_y <= 0.35 else max(0.0, 1.0 - (rel_y - 0.35) / 0.25)
    # Lying, sideways, or tight close-up boxes (width comparable to or exceeding height) can place
    # the head near any edge (left, right, top, or bottom) rather than strictly the top 35%.
    if bw >= 0.85 * bh:
        edge_dist = min(rel_x, 1.0 - rel_x, rel_y, 1.0 - rel_y)
        v_lying = 1.0 if edge_dist <= 0.38 else max(0.35, 1.0 - (edge_dist - 0.38) / 0.30)
        v = max(v_upright, v_lying)
    else:
        v = v_upright
    ratio = fw / bw
    s = 1.0 if 0.1 <= ratio <= 0.85 else 0.5
    geo = containment * v * s
    if body_kpts is None or body_kpt_scores is None:
        return geo
    k = np.asarray(body_kpts, dtype=np.float32)
    ks = np.asarray(body_kpt_scores, dtype=np.float32)
    vis = [i for i in HEAD_KPTS if ks[i] >= KPT_VISIBLE]
    if not vis:
        return 0.6 * geo  # head keypoints not visible: weaker evidence
    pad_x, pad_y = 0.25 * fw, 0.25 * fh
    inside = {i: (fx1 - pad_x) <= k[i][0] <= (fx2 + pad_x)
                 and (fy1 - pad_y) <= k[i][1] <= (fy2 + pad_y) for i in vis}
    # Overlapping body boxes may contain a neighbour's face. Geometry alone
    # contributes 0.4, above the association threshold (0.35), even when the
    # body's detected head is elsewhere. Treat several confident contradictory
    # head points as negative evidence; sparse/uncertain pose keeps its fallback.
    reliable_head = [i for i in vis if ks[i] >= 0.5]
    if len(reliable_head) >= 3 and not any(inside[i] for i in reliable_head):
        return 0.0
    kp = float(np.mean(list(inside.values())))
    if face_kps is not None and ks[0] >= KPT_VISIBLE:
        nose_d = float(np.linalg.norm(np.asarray(face_kps, dtype=np.float32)[2] - k[0])) / fw
        kp = 0.5 * kp + 0.5 * max(0.0, 1.0 - nose_d / 0.5)
    # When pose head keypoints confirm this face inside the body (e.g., bent-over or inverted pose),
    # do not let upright-only vertical assumptions zero out the geometric term.
    if kp >= 0.60 and v < 0.75:
        geo = containment * 0.75 * s
    return 0.4 * geo + 0.6 * kp


def associate_faces_bodies(face_boxes: Sequence, bodies: Sequence, face_kps: Optional[Sequence] = None,
                           min_score: float = 0.35,
                           min_margin: float = 0.05) -> List[Tuple[int, int, float]]:
    """One-to-one (face index, body index, score) pairs. `bodies` items need
    .bbox and optionally .kpts / .kpt_scores (body_detector.Body).

    Ambiguous competing assignments stay unlinked. The margin compares the
    whole frame against its best alternative without each selected edge; a
    locally second-best edge can still be globally unambiguous. Scores are
    geometric plausibility, not identity probabilities.
    """
    from scipy.optimize import linear_sum_assignment
    if not len(face_boxes) or not len(bodies):
        return []
    m = np.zeros((len(face_boxes), len(bodies)), dtype=np.float32)
    for i, fb in enumerate(face_boxes):
        fk = face_kps[i] if face_kps is not None else None
        for j, b in enumerate(bodies):
            m[i, j] = face_body_score(fb, b.bbox, fk, getattr(b, "kpts", None), getattr(b, "kpt_scores", None))
    eligible = np.isfinite(m) & (m >= min_score)
    # One dummy per face makes unmatched explicit, including crowded frames
    # with more faces than bodies. Invalid edges cannot consume a real body.
    weights = np.pad(np.where(eligible, m, 0.0), ((0, 0), (0, len(face_boxes))))
    rows, cols = linear_sum_assignment(-weights)
    best = float(weights[rows, cols].sum(dtype=np.float64))
    pairs = []
    for r, c in zip(rows, cols):
        if c >= len(bodies) or not eligible[r, c]:
            continue
        alternative = weights.copy()
        alternative[r, c] = 0.0
        ar, ac = linear_sum_assignment(-alternative)
        gap = best - float(alternative[ar, ac].sum(dtype=np.float64))
        if gap <= min_margin:
            continue
        pairs.append((int(r), int(c), float(m[r, c])))
    return pairs


EXTENT_LABELS = {"full": "Full body", "knee": "Knee-up", "upper": "Upper body", "head": "Head & shoulders"}


def body_extent(kpt_scores) -> Optional[str]:
    if kpt_scores is None:
        return None
    ks = np.asarray(kpt_scores, dtype=np.float32)
    if max(ks[15], ks[16]) >= KPT_VISIBLE:
        return "full"
    if max(ks[13], ks[14]) >= KPT_VISIBLE:
        return "knee"
    if max(ks[11], ks[12]) >= KPT_VISIBLE or max(ks[7], ks[8]) >= KPT_VISIBLE:
        return "upper"
    return "head"


# ---------------------------------------------------------------------------
# Outfit descriptor (same clothes -> same person, within one video/photo)
# ---------------------------------------------------------------------------

_H_BINS, _S_EDGES, _V_EDGES = 12, (50, 120, 190, 256), (0, 64, 128, 192, 256)
REGION_LEN = _H_BINS * (len(_S_EDGES) - 1) + (len(_V_EDGES) - 1)   # 40
REGION_WEIGHTS = (0.6, 0.4)  # torso, legs


def _region_hist(hsv: np.ndarray) -> np.ndarray:
    if hsv.size == 0:
        return np.zeros(REGION_LEN, dtype=np.float32)
    h, s, v = hsv[..., 0].ravel(), hsv[..., 1].ravel(), hsv[..., 2].ravel()
    chroma = (s >= _S_EDGES[0]) & (v >= 40)
    h2, _, _ = np.histogram2d(h[chroma], s[chroma], bins=[_H_BINS, list(_S_EDGES)], range=[[0, 180], [0, 256]])
    vh, _ = np.histogram(v[~chroma], bins=list(_V_EDGES))
    hist = np.concatenate([h2.ravel(), vh]).astype(np.float32)
    total = hist.sum()
    if total < 20:  # too few pixels to say anything
        return np.zeros(REGION_LEN, dtype=np.float32)
    return np.sqrt(hist / total)  # Hellinger form: dot product = Bhattacharyya coefficient


def _kp_box(k, ks, idx, thr=KPT_VISIBLE):
    pts = [k[i] for i in idx if ks[i] >= thr]
    if len(pts) < 2:
        return None
    pts = np.asarray(pts)
    return pts[:, 0].min(), pts[:, 1].min(), pts[:, 0].max(), pts[:, 1].max()


def outfit_regions(bbox, kpts=None, kpt_scores=None):
    """(torso box, legs box) in image pixels; either may be None."""
    x1, y1, x2, y2 = [float(v) for v in bbox[:4]]
    w, h = x2 - x1, y2 - y1
    torso = legs = None
    if kpts is not None and kpt_scores is not None:
        k, ks = np.asarray(kpts), np.asarray(kpt_scores)
        tb = _kp_box(k, ks, (5, 6, 11, 12))
        if tb is not None and tb[3] - tb[1] > 4 and tb[2] - tb[0] > 4:
            tw = tb[2] - tb[0]
            torso = (tb[0] + 0.1 * tw, tb[1] + 0.1 * (tb[3] - tb[1]), tb[2] - 0.1 * tw, tb[3])
            lb = _kp_box(k, ks, (11, 12, 13, 14, 15, 16))
            if lb is not None and lb[3] - tb[3] > 8:
                legs = (lb[0] - 0.1 * tw, tb[3], lb[2] + 0.1 * tw, lb[3])
            return torso, legs
    torso = (x1 + 0.25 * w, y1 + 0.22 * h, x2 - 0.25 * w, y1 + 0.55 * h)
    legs = (x1 + 0.25 * w, y1 + 0.58 * h, x2 - 0.25 * w, y1 + 0.92 * h)
    return torso, legs


def appearance_descriptor(img_bgr: np.ndarray, bbox, kpts=None, kpt_scores=None) -> Optional[np.ndarray]:
    """80 floats: HSV histograms of the torso and legs regions (zeros where a
    region isn't visible). None if nothing usable is visible."""
    ih, iw = img_bgr.shape[:2]
    parts = []
    for box in outfit_regions(bbox, kpts, kpt_scores):
        if box is None:
            parts.append(np.zeros(REGION_LEN, dtype=np.float32))
            continue
        bx1, by1 = int(max(0, box[0])), int(max(0, box[1]))
        bx2, by2 = int(min(iw, box[2])), int(min(ih, box[3]))
        if bx2 - bx1 < 3 or by2 - by1 < 3:
            parts.append(np.zeros(REGION_LEN, dtype=np.float32))
            continue
        hsv = cv2.cvtColor(img_bgr[by1:by2, bx1:bx2], cv2.COLOR_BGR2HSV)
        parts.append(_region_hist(hsv))
    desc = np.concatenate(parts)
    return desc if desc.any() else None


def appearance_similarity(a, b) -> float:
    """Weighted Bhattacharyya coefficient over the regions both bodies show (0..1)."""
    if a is None or b is None:
        return 0.0
    a, b = np.asarray(a, dtype=np.float32), np.asarray(b, dtype=np.float32)
    total = weight = 0.0
    for r, wt in enumerate(REGION_WEIGHTS):
        ra, rb = a[r * REGION_LEN:(r + 1) * REGION_LEN], b[r * REGION_LEN:(r + 1) * REGION_LEN]
        if ra.any() and rb.any():
            total += wt * float(ra @ rb)
            weight += wt
    return total / weight if weight else 0.0


def appearance_similarity_many(a, matrix) -> np.ndarray:
    """appearance_similarity(a, row) for every row of `matrix` (m x 80), vectorised and identical in value."""
    a = np.asarray(a, dtype=np.float32)
    matrix = np.asarray(matrix, dtype=np.float32).reshape(-1, len(a))
    total = np.zeros(len(matrix), dtype=np.float64)
    weight = np.zeros(len(matrix), dtype=np.float64)
    for r, wt in enumerate(REGION_WEIGHTS):
        ra = a[r * REGION_LEN:(r + 1) * REGION_LEN]
        if not ra.any():
            continue
        rows = matrix[:, r * REGION_LEN:(r + 1) * REGION_LEN]
        both = rows.any(axis=1)
        total += wt * np.einsum("ij,j->i", rows, ra) * both
        weight += wt * both
    return np.divide(total, weight, out=np.zeros_like(total), where=weight > 0)


# Torso hue bins 0-1 (OpenCV hue 0-30) at saturation bins 0-1 (50-190): where skin lives. Orange / beige / brown
# clothes land here too, which is the point: such an outfit cannot be told from a bare torso by this descriptor.
_SKIN_HUE_BINS = (0, 1)
_SKIN_SAT_BINS = (0, 1)


def skin_dominated(descriptor, share: float = 0.45) -> bool:
    """True when the TORSO region of an 80-float outfit descriptor is mostly skin-coloured. On bare skin the
    descriptor measures skin tone, so two different shirtless people of similar tone score >= 0.9: such a body
    must not be linked by outfit (roadmap section 7.2). A body with no torso region is not skin-dominated."""
    if descriptor is None:
        return False
    torso = np.asarray(descriptor, dtype=np.float32)[:REGION_LEN]
    if not torso.any():
        return False
    p = torso.astype(np.float64) ** 2           # the descriptor is the square root of the histogram
    chroma = p[:_H_BINS * (len(_S_EDGES) - 1)].reshape(_H_BINS, len(_S_EDGES) - 1)
    skin = sum(chroma[h, s] for h in _SKIN_HUE_BINS for s in _SKIN_SAT_BINS)
    return bool(skin >= share * p.sum())


def bone_ratio_veto(kpts_a, scores_a, kpts_b, scores_b, spread: float) -> bool:
    """SOFT veto (roadmap 7.1): only when both bodies are frontal, upright and full-length, and the
    shoulder-width / torso-length ratio differs by more than `spread` (relative). Never a positive signal.
    `spread <= 0` disables it; the value comes from Phase 0's measured within-person spread (not wired into
    link_faceless_bodies yet: the grouping request carries no keypoints)."""
    if spread <= 0:
        return False

    def ratio(k, s):
        k, s = np.asarray(k, dtype=np.float64), np.asarray(s, dtype=np.float64)
        if any(s[i] < KPT_VISIBLE for i in (5, 6, 11, 12, 15, 16)):
            return None
        sh, hp = (k[5] + k[6]) / 2, (k[11] + k[12]) / 2
        torso = float(np.linalg.norm(hp - sh))
        width = float(np.linalg.norm(k[5] - k[6]))
        tilt = abs(hp[0] - sh[0]) / max(abs(hp[1] - sh[1]), 1e-6)
        if torso < 1.0 or tilt > 0.47 or width < 0.6 * torso:       # tilt > ~25 deg: not upright; narrow: not frontal
            return None
        return width / torso

    ra, rb = ratio(kpts_a, scores_a), ratio(kpts_b, scores_b)
    if ra is None or rb is None:
        return False
    return abs(ra - rb) / max(ra, rb) > spread


# ---------------------------------------------------------------------------
# Bodies without a usable face
# ---------------------------------------------------------------------------

@dataclass
class BodyLink:
    body_id: int
    person_id: int
    method: str          # "appearance", "weak_face" or "event_outfit"
    confidence: float
    decision: str        # "auto" or "suggest"


class _EventTimeline:
    """Identified bodies that carry an outfit and a time, sorted by time (roadmap section 7.2)."""

    def __init__(self, anchors: Sequence[Tuple[Dict, int]], params: GroupingParams):
        rows = sorted((a for a in anchors
                       if a[0].get("taken_at") is not None and a[0].get("appearance") is not None
                       and not skin_dominated(a[0]["appearance"], params.event_skin_share)),
                      key=lambda a: a[0]["taken_at"])
        self.times = [a[0]["taken_at"] for a in rows]
        self.pids = [a[1] for a in rows]
        self.media = [a[0].get("media_id") for a in rows]
        self.matrix = (np.asarray([a[0]["appearance"] for a in rows], dtype=np.float32)
                       if rows else np.zeros((0, 2 * REGION_LEN), dtype=np.float32))

    def link(self, body: Dict, frame_people: set, rejected: set, params: GroupingParams) -> Optional["BodyLink"]:
        """The person whose identified body wore this outfit within the window, in another photo."""
        t, app = body.get("taken_at"), body.get("appearance")
        if t is None or app is None or not self.times or skin_dominated(app, params.event_skin_share):
            return None
        lo = bisect.bisect_left(self.times, t - params.event_window_ms)
        hi = bisect.bisect_right(self.times, t + params.event_window_ms)
        if hi <= lo:
            return None
        sims = appearance_similarity_many(app, self.matrix[lo:hi])
        per_person: Dict[int, float] = {}
        for k, sim in enumerate(sims):
            pid, media = self.pids[lo + k], self.media[lo + k]
            if pid in rejected or pid in frame_people:
                continue            # corrected before, or already in this very frame
            if media is not None and media == body.get("media_id"):
                continue            # the same photo/video is the other rule's business
            if sim > per_person.get(pid, 0.0):
                per_person[pid] = float(sim)
        if not per_person:
            return None
        ranked = sorted(per_person.items(), key=lambda t: -t[1])
        pid, sim = ranked[0]
        runner = ranked[1][1] if len(ranked) > 1 else 0.0
        if sim >= params.event_auto and sim - runner >= params.body_margin:
            return BodyLink(body["id"], pid, "event_outfit", round(sim, 4), "auto")
        if sim >= params.event_suggest:   # two people in a near-equal outfit end up here: ask, never decide
            return BodyLink(body["id"], pid, "event_outfit", round(sim, 4), "suggest")
        return None


def _body_reid_matches(loose, anchors_by_media, people_by_frame):
    """Rank other-file body exemplars. A repeated video frame is not another source."""
    anchors = [(pid, media, a["osnet_v1"]) for media, rows in anchors_by_media.items()
               for a, pid in rows if media is not None and a.get("osnet_v1") is not None]
    queries = [i for i, b in enumerate(loose) if b.get("osnet_v1") is not None and b.get("media_id") is not None]
    if not anchors or not queries:
        return {}
    matrix = normalize_rows([a[2] for a in anchors])
    owners = np.array([a[0] for a in anchors])
    files = np.array([a[1] for a in anchors])
    matches = {}
    for start in range(0, len(queries), 32):
        batch = queries[start:start + 32]
        scores = normalize_rows([loose[i]["osnet_v1"] for i in batch]) @ matrix.T
        for i, row in zip(batch, scores):
            b = loose[i]
            row[files == b["media_id"]] = -1
            j = int(np.argmax(row))
            score, pid = float(row[j]), int(owners[j])
            if (score < .80 or pid in (b.get("rejected_person_ids") or ())
                    or pid in people_by_frame.get((b["media_id"], b.get("frame_number")), ())):
                continue
            if score - row[owners != pid].max(initial=0.) < .06:
                continue
            corroborated = bool(np.any((owners == pid) & (files != files[j]) & (row >= .80)))
            matches[i] = (pid, min(score, 1.), corroborated)
    return matches


def link_faceless_bodies(bodies: Sequence[Dict], anchor_person: Callable[[Dict], Optional[int]],
                         models: Dict[int, PersonModel], params: GroupingParams, *,
                         adaptive: bool = False) -> List[BodyLink]:
    """Suggest/auto-link bodies whose own face wasn't usable.

    `bodies` are body records (dicts with id, media_id, frame_number, appearance,
    weak_face_embedding, rejected_person_ids). `anchor_person(body)` returns the
    person a body already belongs to through its face or a manual link, else None.
    Evidence, strongest first:
      1. a low-quality face on the body that still matches a known person clearly
      2. the same outfit as an identified body in the same photo/video
    """
    anchors_by_media: Dict[Hashable, List[Tuple[Dict, int]]] = defaultdict(list)
    people_by_frame: Dict[Tuple, set] = defaultdict(set)
    loose = []
    for b in bodies:
        pid = anchor_person(b)
        if pid is not None:
            anchors_by_media[b.get("media_id")].append((b, pid))
            people_by_frame[(b.get("media_id"), b.get("frame_number"))].add(pid)
        else:
            loose.append(b)

    # Event context only exists when bodies carry `taken_at`; without it every result is what it always was.
    timeline = None
    if any(b.get("taken_at") is not None for b in loose):
        built = _EventTimeline([(b, pid) for rows in anchors_by_media.values() for b, pid in rows], params)
        timeline = built if built.times else None

    # Reuse the model scoring across weak faces instead of dispatching matrix products
    # for every body and every known person separately.
    weak_matches: Dict[int, Match] = {}
    if models:
        weak_indices = [i for i, b in enumerate(loose) if b.get("weak_face_embedding") is not None]
        for offset in range(0, len(weak_indices), 256):
            indices = weak_indices[offset:offset + 256]
            qualities = [loose[i]["weak_face_quality"] if loose[i].get("weak_face_quality") is not None
                         else 0.65 * loose[i]["detection_score"] if loose[i].get("detection_score") is not None
                         else 0.50 for i in indices] if adaptive else None
            keys = [(loose[i]["media_id"], loose[i].get("frame_number")) if loose[i].get("media_id") is not None
                    else None for i in indices] if adaptive else None
            matches = match_faces(np.asarray([loose[i]["weak_face_embedding"] for i in indices], dtype=np.float32),
                                  models, params, keys, rejected=[loose[i].get("rejected_person_ids") for i in indices],
                                  adaptive_qualities=qualities)
            weak_matches.update(zip(indices, matches))

    outfit_by_media = {}
    body_matches = _body_reid_matches(loose, anchors_by_media, people_by_frame)
    proposals: List[BodyLink] = []
    for i, b in enumerate(loose):
        rejected = set(b.get("rejected_person_ids") or ())
        best: Optional[BodyLink] = None
        # People whose identified body is in this very photo / frame cannot be this body too.
        media_id = b.get("media_id")
        frame_people = people_by_frame.get((media_id, b.get("frame_number")), ())
        m = weak_matches.get(i)
        if m is not None:
            if m.person_id in frame_people:
                pass    # the best match is already elsewhere in the frame: the weak face proves nothing
            elif m.decision == "auto":
                best = BodyLink(b["id"], m.person_id, "weak_face", round(m.score, 4), "auto")
            elif m.decision == "suggest":
                best = BodyLink(b["id"], m.person_id, "weak_face", round(m.score, 4), "suggest")
        app = b.get("appearance")
        body_match = body_matches.get(i)
        if body_match is not None:
            pid, similarity, corroborated = body_match
            if best is None and (m is None or m.person_id is None):
                best = BodyLink(b["id"], pid, "body_reid", round(similarity, 4), "suggest")
            elif best is not None and pid != best.person_id:
                # Independent measurements disagree. A colour match cannot resolve it.
                best.decision = "suggest"
            elif (best is not None and best.decision == "suggest" and corroborated
                  and m.margin >= params.match_margin and m.score >= params.match_auto):
                best = BodyLink(b["id"], pid, "face_body", round(m.score, 4), "auto")
        if app is not None and (best is None or best.decision != "auto") and body_match is None:
            per_person: Dict[int, float] = {}
            if media_id not in outfit_by_media:
                anchors = [(pid, a["appearance"]) for a, pid in anchors_by_media.get(media_id, [])
                           if a.get("appearance") is not None]
                outfit_by_media[media_id] = ([pid for pid, _ in anchors],
                                           np.asarray([v for _, v in anchors], dtype=np.float32))
            pids, matrix = outfit_by_media[media_id]
            if pids:
                for pid, sim in zip(pids, appearance_similarity_many(app, matrix)):
                    if pid not in frame_people and pid not in rejected:
                        per_person[pid] = max(per_person.get(pid, 0.0), float(sim))
            if per_person:
                ranked = sorted(per_person.items(), key=lambda t: -t[1])
                pid, sim = ranked[0]
                runner = ranked[1][1] if len(ranked) > 1 else 0.0
                distinctive = not adaptive or not skin_dominated(app, params.event_skin_share)
                if distinctive and sim >= params.body_auto and sim - runner >= params.body_margin:
                    best = BodyLink(b["id"], pid, "appearance", round(sim, 4), "auto")
                elif sim >= params.body_suggest and best is None:
                    best = BodyLink(b["id"], pid, "appearance", round(sim, 4), "suggest")
        if best is None and timeline is not None:
            best = timeline.link(b, frame_people, rejected, params)
        if best is not None:
            proposals.append(best)

    # Two faceless bodies in one frame can't both be the same person: keep the stronger
    by_frame: Dict[Tuple, BodyLink] = {}
    frame_of = {b["id"]: (b.get("media_id"), b.get("frame_number")) for b in loose}
    kept = []
    for p in sorted(proposals, key=lambda p: (p.decision != "auto", -p.confidence)):
        key = (frame_of[p.body_id], p.person_id)
        if key in by_frame:
            continue
        by_frame[key] = p
        kept.append(p)
    return kept


def with_overrides(params: GroupingParams, **kw) -> GroupingParams:
    return replace(params, **kw)
