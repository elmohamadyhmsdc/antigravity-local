"""
Grouping core - the DB-free decision step shared by the Streamlit gallery and the mobile API.

`plan()` is a pure function: it gets a snapshot of the library (people models, faces that
belong to nobody yet, bodies, "these two are different" pairs), runs person_linking over it
and returns what should happen. It never reads or writes a database, a file or the network, so
the PC's JSON store (gallery_grouping.py) and the phone's SQLite database (via POST
/v1/grouping/plan) both go through exactly the same code, and the thresholds stay in
person_linking.STRICTNESS.

    mode "apply"   what group_library() does: confident decisions only. The caller applies
                   them, then (for bodies) asks again with fresh models - bodies are linked
                   against the people the earlier stages created.
    mode "review"  what review_state() shows: everything that needs a decision, plus the
                   suggestions that apply mode leaves out.

Stages (any subset, one plan call): match -> cluster -> duplicates -> bodies. "match" claims
the faces that clearly belong to a known person; "cluster" groups the rest.

The wire format is contract/openapi.yaml (GroupingPlanRequest / GroupingPlanResponse);
`plan_request()` is the JSON-in / JSON-out wrapper the API route and the fixture generator use.
"""

import base64
from dataclasses import dataclass, field, replace
import json
import struct
from typing import Any, Dict, Hashable, Iterable, List, Optional, Sequence, Set, Tuple, Union

import numpy as np

import person_linking as pl

EMBEDDING_DIM = 512
CHARACTER_EMBEDDING_DIM = 768  # CCIP; used when strictness == "character"
MODES = ("apply", "review")
ALGORITHMS = ("legacy", "graph_v2")
STAGES = ("match", "cluster", "duplicates", "bodies")
# apply only, opt-in: provisional people that clearly are another person are merged into them (`merges`)
PEOPLE_STAGE = "people"
ALL_STAGES = STAGES + (PEOPLE_STAGE,)
APPLY_STAGES = ("match", "cluster", "bodies")
DEFAULT_MAX_SUGGESTIONS_PER_PERSON = 60

BINARY_MAGIC = b"AGGP"
BINARY_VERSION = 1

# The shape of a request is bounded so a single call cannot exhaust the PC's memory.
MAX_MODELS = 5000
MAX_MEMBERS_PER_MODEL = 1000
MAX_PENDING_FACES = 100_000
MAX_BODIES = 200_000
MAX_BINARY_VECTORS = MAX_MODELS * (1 + MAX_MEMBERS_PER_MODEL) + MAX_PENDING_FACES + MAX_BODIES


class GroupingRequestError(ValueError):
    """The request is malformed (the API answers 400 bad_request with this message)."""


# ---------------------------------------------------------------------------
# In-memory shapes
# ---------------------------------------------------------------------------

@dataclass
class PendingFace:
    """A face that belongs to nobody yet. `embedding` is normalised by plan()."""
    id: int
    embedding: np.ndarray
    quality: float
    frame_key: Optional[Hashable] = None          # faces sharing a key were seen in one photo / frame
    rejected_person_ids: Set[int] = field(default_factory=set)
    embedding_v2: Optional[np.ndarray] = None


@dataclass
class BodyInput:
    id: int
    media_id: Optional[int] = None
    frame_number: Optional[int] = None
    anchor_person_id: Optional[int] = None        # person it belongs to through its face or a manual link
    appearance: Optional[Sequence[float]] = None  # 80-float outfit descriptor
    weak_face_embedding: Optional[Sequence[float]] = None
    rejected_person_ids: Set[int] = field(default_factory=set)
    taken_at: Optional[int] = None                # epoch ms of the photo (event-context linking); None = unknown
    detection_score: Optional[float] = None
    osnet_v1: Optional[np.ndarray] = None
    weak_face_quality: Optional[float] = None


@dataclass
class Snapshot:
    models: Dict[int, pl.PersonModel] = field(default_factory=dict)
    pending: List[PendingFace] = field(default_factory=list)
    bodies: List[BodyInput] = field(default_factory=list)
    distinct_pairs: List[Tuple[int, int]] = field(default_factory=list)
    dismissed_face_ids: Set[int] = field(default_factory=set)
    # Opt-in (the phone sets it; the PC gallery keeps its historical behaviour): people who are the same
    # real person but were never merged do not block each other's matches (see person_linking.match_faces),
    # and in apply mode a new group that clearly is a known person joins them instead of becoming a duplicate.
    link_alike_people: bool = False
    # People the grouping itself created and the user has not named, confirmed or locked. Only these may be
    # folded into another person automatically (the "people" stage). Empty = never merge people on its own.
    provisional_person_ids: Set[int] = field(default_factory=set)
    algorithm: str = "legacy"


@dataclass
class FaceAssignment:
    face_id: int
    person_id: int
    score: float
    margin: float
    decision: str                                  # "auto" | "suggest"

    def as_dict(self) -> Dict[str, Any]:
        return {"face_id": self.face_id, "person_id": self.person_id, "score": self.score,
                "margin": self.margin, "decision": self.decision}


@dataclass
class FaceGroup:
    face_ids: List[int]
    cohesion: float
    quality: float
    auto_create: bool

    def as_dict(self) -> Dict[str, Any]:
        return {"face_ids": self.face_ids, "cohesion": self.cohesion, "quality": self.quality,
                "auto_create": self.auto_create}


@dataclass
class DuplicatePeople:
    person_a: int
    person_b: int
    score: float

    def as_dict(self) -> Dict[str, Any]:
        return {"person_a": self.person_a, "person_b": self.person_b, "score": self.score}


@dataclass
class PersonMerge:
    absorb: int       # a provisional person ...
    into: int         # ... whose faces all belong to this one
    score: float

    def as_dict(self) -> Dict[str, Any]:
        return {"absorb": self.absorb, "into": self.into, "score": self.score}


@dataclass
class GroupingPlan:
    mode: str
    assignments: List[FaceAssignment] = field(default_factory=list)
    groups: List[FaceGroup] = field(default_factory=list)
    duplicates: List[DuplicatePeople] = field(default_factory=list)
    body_links: List[pl.BodyLink] = field(default_factory=list)
    unsorted_face_ids: List[int] = field(default_factory=list)
    merges: Optional[List[PersonMerge]] = None    # set only when the people stage ran

    def as_dict(self) -> Dict[str, Any]:
        """GroupingPlanResponse."""
        return {
            "mode": self.mode,
            "assignments": [a.as_dict() for a in self.assignments],
            "groups": [g.as_dict() for g in self.groups],
            "duplicates": [d.as_dict() for d in self.duplicates],
            "body_links": [{"body_id": l.body_id, "person_id": l.person_id, "method": l.method,
                            "confidence": l.confidence, "decision": l.decision} for l in self.body_links],
            "unsorted_face_ids": self.unsorted_face_ids,
            **({} if self.merges is None else {"merges": [m.as_dict() for m in self.merges]}),
        }


# ---------------------------------------------------------------------------
# The decision step
# ---------------------------------------------------------------------------

def _known_person_for(emb: np.ndarray, qual: np.ndarray, rejected: List[Set[int]], models: Dict[int, pl.PersonModel],
                      pids: List[int], protos: np.ndarray, params: pl.GroupingParams, *,
                      adaptive: bool = False, emb_v2: Optional[np.ndarray] = None) -> Optional[Tuple[int, float]]:
    """The known person a freshly clustered group clearly is (person-pair score >= merge_auto, the bar at
    which new groups are folded together), else None. A person any face of the group was told it is NOT
    is never a candidate. Without this a person split in two keeps spawning a third."""
    group = pl.build_person_models(emb, [0] * len(emb), qual)[0]
    if emb_v2 is not None:
        e2, valid_v2 = pl._normalize_valid_rows(emb_v2)
        if e2 is not None and valid_v2 is not None and bool(np.any(valid_v2)):
            v2_idx = np.nonzero(valid_v2)[0]
            q_arr = np.clip(np.asarray(qual, dtype=np.float32), 0.05, 1.0)
            w = q_arr[v2_idx] ** 2
            group.proto_v2 = pl.normalize_rows((e2[v2_idx] * w[:, None]).sum(0))
            order = v2_idx[np.argsort(-q_arr[v2_idx])]
            group.members_v2 = e2[order]
    quick = protos @ group.proto
    if group.proto_v2 is not None:
        v2_mask = [i for i, p in enumerate(pids) if models[p].proto_v2 is not None]
        if v2_mask:
            p2 = pl.normalize_rows(np.stack([models[pids[i]].proto_v2 for i in v2_mask]))
            q2 = p2 @ group.proto_v2
            for idx_pos, val in zip(v2_mask, q2.tolist()):
                if val > quick[idx_pos]:
                    quick[idx_pos] = val
    candidates = []
    for k in np.nonzero(quick >= params.merge_auto - 0.15)[0].tolist():
        pid = pids[k]
        if any(pid in r for r in rejected):
            continue
        score = pl.person_pair_score(group, models[pid])
        if score >= params.merge_auto - (params.match_margin if adaptive else 0):
            candidates.append((pid, score))
    candidates.sort(key=lambda candidate: -candidate[1])
    if not candidates or candidates[0][1] < params.merge_auto:
        return None
    pid, score = candidates[0]
    if adaptive:
        if len(candidates) > 1 and score - candidates[1][1] < params.match_margin:
            return None
        matches = pl.match_faces(emb, {pid: models[pid]}, params, adaptive_qualities=qual,
                                 embeddings_v2=emb_v2)
        if any(match.decision != "auto" for match in matches):
            return None
    return pid, score


MAX_NEGATIVE_PAIRS = 20_000


def negative_similarities(
    snapshot: Snapshot,
    e: np.ndarray,
    keys: Sequence[Optional[Hashable]],
    *,
    e_v2: Optional[np.ndarray] = None,
    allow_same_frame_repeats: bool = False,
) -> List[float]:
    """Similarities of pairs that are certainly two different people: unsorted faces seen in one photo /
    frame, and people marked distinct (the user said so, or they appear together). What "auto" calibrates on."""
    out: List[float] = []
    by_key: Dict[Hashable, List[int]] = {}
    for i, k in enumerate(keys):
        if k is not None:
            by_key.setdefault(k, []).append(i)
    e2_norm, valid_v2 = pl._normalize_valid_rows(e_v2) if allow_same_frame_repeats else (None, None)
    v1_only_repeat_thr = 0.86 if (len(e) and int(e.shape[1]) >= 700) else 0.62
    dual_repeat_thr = 0.86 if (len(e) and int(e.shape[1]) >= 700) else 0.58
    for idx in by_key.values():
        if len(idx) < 2:
            continue
        sims = e[idx] @ e[idx].T
        iu = np.triu_indices(len(idx), 1)
        if allow_same_frame_repeats:
            # Do not treat unmistakable mirror/collage reflections of the same person as
            # known-different negative pairs that force strict look-alike mode library-wide.
            for r, c in zip(iu[0].tolist(), iu[1].tolist()):
                s1 = float(sims[r, c])
                ia, ib = idx[r], idx[c]
                if e2_norm is not None and valid_v2 is not None and bool(valid_v2[ia]) and bool(valid_v2[ib]):
                    s2 = float(e2_norm[ia] @ e2_norm[ib])
                    if s1 >= dual_repeat_thr and s2 >= dual_repeat_thr:
                        continue
                elif s1 >= v1_only_repeat_thr:
                    continue
                out.append(s1)
        else:
            out.extend(sims[iu].tolist())
        if len(out) >= MAX_NEGATIVE_PAIRS:
            return out[:MAX_NEGATIVE_PAIRS]
    models = snapshot.models
    for a, b in snapshot.distinct_pairs:
        ma, mb = models.get(a), models.get(b)
        if ma is None or mb is None or ma.proto.shape != mb.proto.shape:
            continue
        # one value per pair: how alike these two people typically look
        out.append(float((ma.members[:20] @ mb.members[:20].T).mean()))
        if len(out) >= MAX_NEGATIVE_PAIRS:
            break
    return out


def plan(snapshot: Snapshot, mode: str = "apply", stages: Iterable[str] = APPLY_STAGES,
         strictness: Union[str, pl.GroupingParams] = "balanced",
         max_suggestions_per_person: int = DEFAULT_MAX_SUGGESTIONS_PER_PERSON) -> GroupingPlan:
    """Decide how the snapshot's faces and bodies should be grouped. See the module docstring."""
    if mode not in MODES:
        raise GroupingRequestError(f"mode must be one of {', '.join(MODES)}")
    if snapshot.algorithm not in ALGORITHMS:
        raise GroupingRequestError(f"algorithm must be one of {', '.join(ALGORITHMS)}")
    wanted = set(stages)
    unknown = wanted - set(ALL_STAGES)
    if unknown:
        raise GroupingRequestError(f"unknown stage(s): {', '.join(sorted(unknown))}")
    review = mode == "review"
    if not review and "duplicates" in wanted:
        raise GroupingRequestError("the duplicates stage is only available in review mode")
    if review and PEOPLE_STAGE in wanted:
        raise GroupingRequestError("the people stage is only available in apply mode")
    use_graph_v2 = snapshot.algorithm == "graph_v2"
    if use_graph_v2 and snapshot.models:
        models = {}
        for pid, m in snapshot.models.items():
            sub_k = 12 if m.verified else 6
            sub_v1 = m.sub_protos if m.sub_protos is not None else pl.build_sub_prototypes(m.members, max_k=sub_k)
            sub_v2 = m.sub_protos_v2
            if sub_v2 is None and m.members_v2 is not None and len(m.members_v2) > 0:
                sub_v2 = pl.build_sub_prototypes(m.members_v2, max_k=sub_k)
            models[pid] = replace(m, sub_protos=sub_v1, sub_protos_v2=sub_v2)
    else:
        models = snapshot.models
    # A manual hide applies to every automatic round, including matching and
    # auto-created groups, not just the review card that was dismissed.
    pending = [face for face in snapshot.pending if face.id not in snapshot.dismissed_face_ids]
    n = len(pending)
    result = GroupingPlan(mode=mode)

    if n:
        e = pl.normalize_rows(np.stack([np.asarray(f.embedding, dtype=np.float32) for f in pending]))
        q = np.array([float(f.quality or 0.0) for f in pending], dtype=np.float32)
        keys = [f.frame_key for f in pending]
        rejected = [set(f.rejected_person_ids or ()) for f in pending]
    else:
        e = np.zeros((0, EMBEDDING_DIM), dtype=np.float32)
        q = np.zeros(0, dtype=np.float32)
        keys, rejected = [], []

    e_v2: Optional[np.ndarray] = None
    has_model_v2 = any(m.proto_v2 is not None for m in models.values())
    if use_graph_v2 and n and any(f.embedding_v2 is not None for f in pending):
        v2_dim = next(len(f.embedding_v2) for f in pending if f.embedding_v2 is not None)
        e_v2 = np.zeros((n, v2_dim), dtype=np.float32)
        for i, f in enumerate(pending):
            if f.embedding_v2 is not None:
                vec = np.asarray(f.embedding_v2, dtype=np.float32)
                norm = float(np.linalg.norm(vec))
                if np.isfinite(vec).all() and norm > 1e-6:
                    e_v2[i] = vec / norm

    adaptive = strictness in (pl.AUTO, "character")
    if isinstance(strictness, pl.GroupingParams):
        params = strictness
    elif strictness == pl.AUTO:
        params = pl.auto_params(
            negative_similarities(snapshot, e, keys, e_v2=e_v2, allow_same_frame_repeats=use_graph_v2)
        )
    elif strictness == "character":
        params = pl.character_auto_params(
            negative_similarities(snapshot, e, keys, e_v2=e_v2, allow_same_frame_repeats=use_graph_v2)
        )
    else:
        params = pl.params_for(strictness)

    claimed: Set[int] = set()   # positions in `pending` that are spoken for

    link_alike = snapshot.link_alike_people and bool(models)
    alike: Optional[Dict[int, Set[int]]] = None
    if link_alike and not adaptive and len(models) > 1 and n and "match" in wanted:
        alike = {}
        for a, b, score in pl.suggest_merges(models, params, [tuple(p) for p in snapshot.distinct_pairs]):
            if score >= params.merge_auto:
                alike.setdefault(a, set()).add(b)
                alike.setdefault(b, set()).add(a)

    ambiguous = set()
    match_v2 = e_v2 if (e_v2 is not None and has_model_v2) else None
    if "match" in wanted and models and n:
        per_person: Dict[int, List[FaceAssignment]] = {}
        accepted = ("auto", "suggest") if review else ("auto",)
        for m in pl.match_faces(e, models, params, keys, rejected, alike,
                                adaptive_qualities=q if adaptive else None,
                                embeddings_v2=match_v2,
                                allow_same_frame_repeats=use_graph_v2):
            if adaptive and m.decision == "suggest" and m.score >= params.match_auto:
                ambiguous.add(m.index)
            if m.decision in accepted:
                per_person.setdefault(m.person_id, []).append(
                    FaceAssignment(pending[m.index].id, m.person_id, round(m.score, 3), round(m.margin, 3),
                                   m.decision))
                claimed.add(m.index)
        for items in per_person.values():
            items.sort(key=lambda a: -a.score)
            result.assignments.extend(items[:max_suggestions_per_person] if review else items)

    if "cluster" in wanted:
        if review:
            rest = [i for i in range(n)
                    if i not in claimed and pending[i].id not in snapshot.dismissed_face_ids]
        else:
            rest = [i for i in range(n) if i not in claimed]
        if rest:
            sub = np.asarray(rest)
            fold_pids = sorted(models) if link_alike and not review else []
            fold_protos = np.stack([models[p].proto for p in fold_pids]) if fold_pids else None
            clusters = (
                pl.graph_cluster_faces(
                    e[sub], q[sub], params, [keys[i] for i in rest], adaptive=adaptive,
                    embeddings_v2=e_v2[sub] if e_v2 is not None else None,
                )
                if use_graph_v2
                else pl.cluster_faces(e[sub], q[sub], params, [keys[i] for i in rest], adaptive=adaptive)
            )
            for c in clusters:
                idx = [rest[i] for i in c.indices]
                uncertain = not ambiguous.isdisjoint(idx)
                if fold_pids and not uncertain:
                    target = _known_person_for(
                        e[idx], q[idx], [rejected[i] for i in idx], models, fold_pids,
                        fold_protos, params, adaptive=adaptive,
                        emb_v2=match_v2[idx] if match_v2 is not None else None,
                    )
                    if target is not None:
                        pid, score = target
                        result.assignments.extend(
                            FaceAssignment(pending[i].id, pid, round(score, 3),
                                           round(score - params.merge_auto, 3), "auto") for i in idx)
                        continue
                result.groups.append(FaceGroup([pending[i].id for i in idx], round(c.cohesion, 3),
                                               round(c.quality, 3), not uncertain and
                                               bool(pl.should_auto_create(c, params, adaptive=adaptive))))
                if review:
                    claimed.update(idx)

    if "duplicates" in wanted and len(models) > 1:
        result.duplicates = [DuplicatePeople(a, b, s) for a, b, s in
                             pl.suggest_merges(models, params, [tuple(p) for p in snapshot.distinct_pairs])]

    if "bodies" in wanted and snapshot.bodies:
        records = [{"id": b.id, "media_id": b.media_id, "frame_number": b.frame_number,
                    "appearance": b.appearance, "weak_face_embedding": b.weak_face_embedding,
                    "rejected_person_ids": b.rejected_person_ids, "anchor_person_id": b.anchor_person_id,
                    "taken_at": b.taken_at, "detection_score": b.detection_score,
                    "osnet_v1": b.osnet_v1, "weak_face_quality": b.weak_face_quality}
                   for b in snapshot.bodies]
        body_params = params
        if adaptive:
            weak = [b for b in snapshot.bodies if b.weak_face_embedding is not None]
            vectors = pl.normalize_rows(np.stack([b.weak_face_embedding for b in weak])) if weak else e[:0]
            body_keys = [(b.media_id, b.frame_number) if b.media_id is not None else None for b in weak]
            negatives = negative_similarities(snapshot, vectors, body_keys)
            body_params = pl.auto_params(negatives) if strictness == pl.AUTO else pl.character_auto_params(negatives)
        for link in pl.link_faceless_bodies(records, lambda b: b["anchor_person_id"], models, body_params,
                                            adaptive=adaptive):
            # apply mode returns the suggestions too (the caller applies only "auto"); review shows only those
            if review and link.decision != "suggest":
                continue
            result.body_links.append(link)

    if PEOPLE_STAGE in wanted:
        distinct = [tuple(p) for p in snapshot.distinct_pairs]
        bar = params.people_merge_auto
        if strictness == pl.AUTO and snapshot.provisional_person_ids and len(models) > 1:
            bar = pl.people_merge_threshold(models, bar, distinct)
        result.merges = [PersonMerge(a, b, s) for a, b, s in
                         pl.auto_merge_people(models, snapshot.provisional_person_ids, bar, distinct,
                                              params=params if adaptive else None)]

    if review:
        result.unsorted_face_ids = [pending[i].id for i in range(n) if i not in claimed]
    return result


# ---------------------------------------------------------------------------
# Wire format (GroupingPlanRequest in, GroupingPlanResponse out)
# ---------------------------------------------------------------------------

def decode_embedding(text: Any, what: str = "embedding", dim: int = EMBEDDING_DIM) -> np.ndarray:
    """`dim` (512 for people, 768 for characters) x float32 little-endian, base64 -> float32 vector."""
    if not isinstance(text, str):
        raise GroupingRequestError(f"{what} must be a base64 string")
    try:
        raw = base64.b64decode(text, validate=True)
    except ValueError:
        raise GroupingRequestError(f"{what} is not valid base64")
    if len(raw) != dim * 4:
        raise GroupingRequestError(f"{what} must be {dim} float32 values")
    vec = np.frombuffer(raw, dtype="<f4").astype(np.float32)
    if not np.isfinite(vec).all():
        raise GroupingRequestError(f"{what} contains NaN or infinity")
    return vec


def _expect(cond: bool, message: str):
    if not cond:
        raise GroupingRequestError(message)


def _int(value: Any, what: str) -> int:
    _expect(isinstance(value, int) and not isinstance(value, bool), f"{what} must be an integer")
    return value


def _opt_int(value: Any, what: str) -> Optional[int]:
    return None if value is None else _int(value, what)


def _int_list(value: Any, what: str) -> List[int]:
    _expect(isinstance(value, list), f"{what} must be a list")
    return [_int(v, f"{what}[]") for v in value]


def _list(req: Dict, key: str, required: bool = True) -> List:
    value = req.get(key)
    if value is None and not required:
        return []
    _expect(isinstance(value, list), f"{key} must be a list")
    return value


def _appearance(value: Any, what: str) -> Optional[List[float]]:
    if value is None:
        return None
    _expect(isinstance(value, list) and len(value) == 2 * pl.REGION_LEN
            and all(isinstance(v, (int, float)) and not isinstance(v, bool) for v in value),
            f"{what} must be {2 * pl.REGION_LEN} numbers")
    return [float(v) for v in value]


def _parse_header(req: Dict) -> Tuple[str, List[str], str, int, str, int]:
    _expect(isinstance(req, dict), "the request must be a JSON object")
    mode = req.get("mode")
    _expect(mode in MODES, f"mode must be one of {', '.join(MODES)}")
    stages = _list(req, "stages")
    _expect(all(s in ALL_STAGES for s in stages), f"stages may only contain {', '.join(ALL_STAGES)}")
    _expect(len(set(stages)) == len(stages), "stages must not repeat")
    strictness = req.get("strictness")
    _expect(isinstance(strictness, str) and strictness in pl.STRICTNESS_NAMES,
            f"strictness must be one of {', '.join(pl.STRICTNESS_NAMES)}")
    dim = CHARACTER_EMBEDDING_DIM if strictness == "character" else EMBEDDING_DIM
    cap = req.get("max_suggestions_per_person", DEFAULT_MAX_SUGGESTIONS_PER_PERSON)
    _expect(isinstance(cap, int) and not isinstance(cap, bool) and cap >= 1,
            "max_suggestions_per_person must be a positive integer")
    algorithm = req.get("algorithm", "legacy")
    _expect(isinstance(algorithm, str) and algorithm in ALGORITHMS,
            f"algorithm must be one of {', '.join(ALGORITHMS)}")
    return mode, list(stages), strictness, dim, algorithm, cap


def _parse_bodies_and_tail(req: Dict, dim: int, vecs: Optional[np.ndarray] = None) -> Tuple[
    List[BodyInput], List[Tuple[int, int]], Set[int], bool, Set[int]
]:
    bodies_json = _list(req, "bodies")
    _expect(len(bodies_json) <= MAX_BODIES, f"at most {MAX_BODIES} bodies")
    bodies: List[BodyInput] = []
    for i, b in enumerate(bodies_json):
        _expect(isinstance(b, dict), f"bodies[{i}] must be an object")
        weak = b.get("weak_face_embedding")
        weak_idx = b.get("weak_face_idx")
        score = b.get("detection_score")
        quality = b.get("weak_face_quality")
        _expect(quality is None or type(quality) in (int, float) and 0 <= quality <= 1,
                f"bodies[{i}].weak_face_quality must be between 0 and 1")
        reid = b.get("osnet_v1")
        vector = None
        if reid is not None:
            _expect(isinstance(reid, str) and len(reid) == 684, f"bodies[{i}].osnet_v1 must encode 512 bytes")
            try:
                raw = base64.b64decode(reid, validate=True)
            except ValueError:
                raise GroupingRequestError(f"bodies[{i}].osnet_v1 is not valid base64")
            _expect(len(raw) == 512, f"bodies[{i}].osnet_v1 must encode 512 bytes")
            if dim == EMBEDDING_DIM:
                vector = np.frombuffer(raw, dtype=np.int8)
        _expect(score is None or type(score) in (int, float) and 0 <= score <= 1,
                f"bodies[{i}].detection_score must be between 0 and 1")
        weak_vec: Optional[np.ndarray] = None
        if weak_idx is not None and vecs is not None:
            weak_vec = _vec_at(vecs, weak_idx, f"bodies[{i}].weak_face_idx")
        elif weak is not None:
            weak_vec = decode_embedding(weak, f"bodies[{i}].weak_face_embedding", dim)
        bodies.append(BodyInput(
            id=_int(b.get("id"), f"bodies[{i}].id"),
            media_id=_opt_int(b.get("media_id"), f"bodies[{i}].media_id"),
            frame_number=_opt_int(b.get("frame_number"), f"bodies[{i}].frame_number"),
            anchor_person_id=_opt_int(b.get("anchor_person_id"), f"bodies[{i}].anchor_person_id"),
            appearance=_appearance(b.get("appearance"), f"bodies[{i}].appearance"),
            weak_face_embedding=weak_vec,
            rejected_person_ids=set(_int_list(b.get("rejected_person_ids", []), f"bodies[{i}].rejected_person_ids")),
            taken_at=_opt_int(b.get("taken_at"), f"bodies[{i}].taken_at"), detection_score=score,
            osnet_v1=vector, weak_face_quality=quality))

    distinct = []
    for i, p in enumerate(_list(req, "distinct_pairs")):
        _expect(isinstance(p, list) and len(p) == 2, f"distinct_pairs[{i}] must be a pair of person ids")
        distinct.append((_int(p[0], f"distinct_pairs[{i}][0]"), _int(p[1], f"distinct_pairs[{i}][1]")))

    dismissed = set(_int_list(req.get("dismissed_face_ids", []), "dismissed_face_ids"))
    link_alike = req.get("link_alike_people", False)
    _expect(isinstance(link_alike, bool), "link_alike_people must be true or false")
    provisional = set(_int_list(req.get("provisional_person_ids", []), "provisional_person_ids"))
    return bodies, distinct, dismissed, link_alike, provisional


def _vec_at(table: np.ndarray, idx: Any, what: str) -> np.ndarray:
    i = _int(idx, what)
    _expect(0 <= i < len(table), f"{what} out of bounds ({i} not in 0..{len(table)})")
    return table[i]


def _vec_slice(table: np.ndarray, start: Any, length: Any, what: str) -> np.ndarray:
    s = _int(start, f"{what}_start")
    n = _int(length, f"{what}_len")
    _expect(1 <= n <= MAX_MEMBERS_PER_MODEL, f"{what}_len must be 1..{MAX_MEMBERS_PER_MODEL}")
    _expect(0 <= s and s + n <= len(table), f"{what} slice {s}..{s + n} out of bounds ({len(table)})")
    return table[s:s + n]


def snapshot_from_request(req: Dict) -> Tuple[Snapshot, str, List[str], str, int]:
    """Validate a GroupingPlanRequest and decode it. -> (snapshot, mode, stages, strictness, max_suggestions)."""
    mode, stages, strictness, dim, algorithm, cap = _parse_header(req)

    models_json = _list(req, "models")
    _expect(len(models_json) <= MAX_MODELS, f"at most {MAX_MODELS} models")
    models: Dict[int, pl.PersonModel] = {}
    for i, m in enumerate(models_json):
        _expect(isinstance(m, dict), f"models[{i}] must be an object")
        pid = _int(m.get("pid"), f"models[{i}].pid")
        _expect(pid not in models, f"models[{i}]: person {pid} appears twice")
        members_json = m.get("members")
        _expect(isinstance(members_json, list) and 1 <= len(members_json) <= MAX_MEMBERS_PER_MODEL,
                f"models[{i}].members must hold 1..{MAX_MEMBERS_PER_MODEL} embeddings")
        count = _int(m.get("count"), f"models[{i}].count")
        _expect(count >= 1, f"models[{i}].count must be at least 1")
        proto_v2 = None
        if m.get("proto_v2") is not None:
            proto_v2 = decode_embedding(m["proto_v2"], f"models[{i}].proto_v2", EMBEDDING_DIM)
        members_v2 = None
        if m.get("members_v2") is not None:
            mv2_json = m["members_v2"]
            _expect(isinstance(mv2_json, list) and 1 <= len(mv2_json) <= MAX_MEMBERS_PER_MODEL,
                    f"models[{i}].members_v2 must hold 1..{MAX_MEMBERS_PER_MODEL} embeddings")
            members_v2 = np.stack([decode_embedding(x, f"models[{i}].members_v2[{j}]", EMBEDDING_DIM)
                                   for j, x in enumerate(mv2_json)])
        verified = m.get("verified", False)
        _expect(isinstance(verified, bool), f"models[{i}].verified must be true or false")
        models[pid] = pl.PersonModel(
            pid, decode_embedding(m.get("proto"), f"models[{i}].proto", dim),
            np.stack([decode_embedding(x, f"models[{i}].members[{j}]", dim) for j, x in enumerate(members_json)]),
            count, proto_v2=proto_v2, members_v2=members_v2, verified=verified)

    pending_json = _list(req, "pending")
    _expect(len(pending_json) <= MAX_PENDING_FACES, f"at most {MAX_PENDING_FACES} pending faces")
    pending: List[PendingFace] = []
    seen_ids: Set[int] = set()
    for i, f in enumerate(pending_json):
        _expect(isinstance(f, dict), f"pending[{i}] must be an object")
        fid = _int(f.get("id"), f"pending[{i}].id")
        _expect(fid not in seen_ids, f"pending[{i}]: face {fid} appears twice")
        seen_ids.add(fid)
        quality = f.get("quality")
        _expect(isinstance(quality, (int, float)) and not isinstance(quality, bool),
                f"pending[{i}].quality must be a number")
        key = f.get("frame_key")
        _expect(key is None or isinstance(key, str), f"pending[{i}].frame_key must be a string or null")
        emb_v2 = (None if f.get("embedding_v2") is None
                  else decode_embedding(f["embedding_v2"], f"pending[{i}].embedding_v2", EMBEDDING_DIM))
        pending.append(PendingFace(fid, decode_embedding(f.get("embedding"), f"pending[{i}].embedding", dim),
                                   float(quality), key,
                                   set(_int_list(f.get("rejected_person_ids", []), f"pending[{i}].rejected_person_ids")),
                                   embedding_v2=emb_v2))

    bodies, distinct, dismissed, link_alike, provisional = _parse_bodies_and_tail(req, dim)
    return (Snapshot(models, pending, bodies, distinct, dismissed, link_alike, provisional, algorithm=algorithm),
            mode, stages, strictness, cap)


def plan_request(req: Dict) -> Dict[str, Any]:
    """GroupingPlanRequest (decoded JSON) -> GroupingPlanResponse (JSON-able dict)."""
    snapshot, mode, stages, strictness, cap = snapshot_from_request(req)
    return plan(snapshot, mode, stages, strictness, cap).as_dict()


def decode_binary_plan_request(raw: bytes) -> Tuple[Dict[str, Any], np.ndarray, np.ndarray]:
    """Decode an `AGGP` v1 binary float16 grouping request into (meta, vecs_v1, vecs_v2)."""
    _expect(isinstance(raw, (bytes, bytearray, memoryview)) and len(raw) >= 10,
            "binary grouping request too short")
    buf = memoryview(raw)
    _expect(bytes(buf[:4]) == BINARY_MAGIC, "invalid binary grouping magic")
    version, meta_len = struct.unpack_from("<HI", buf, 4)
    _expect(version == BINARY_VERSION, f"unsupported binary grouping version: {version}")
    _expect(meta_len >= 2 and 10 + meta_len <= len(buf), "invalid metadata length")
    try:
        meta = json.loads(bytes(buf[10:10 + meta_len]).decode("utf-8"))
    except (UnicodeDecodeError, ValueError):
        raise GroupingRequestError("binary grouping metadata is not valid UTF-8 JSON")
    _expect(isinstance(meta, dict), "binary grouping metadata must be a JSON object")

    vec_dim = _int(meta.get("vec_dim"), "vec_dim")
    vec_count = _int(meta.get("vec_count"), "vec_count")
    vec_v2_dim = _int(meta.get("vec_v2_dim", 0), "vec_v2_dim")
    vec_v2_count = _int(meta.get("vec_v2_count", 0), "vec_v2_count")
    _expect(vec_dim >= 0 and vec_count >= 0 and vec_v2_dim >= 0 and vec_v2_count >= 0,
            "vector dimensions and counts must be non-negative")
    _expect(vec_count <= MAX_BINARY_VECTORS and vec_v2_count <= MAX_BINARY_VECTORS,
            "too many binary vectors")
    expected_v1 = vec_count * vec_dim * 2
    expected_v2 = vec_v2_count * vec_v2_dim * 2
    actual_payload = len(buf) - (10 + meta_len)
    _expect(actual_payload == expected_v1 + expected_v2,
            f"binary vector payload size mismatch: expected {expected_v1 + expected_v2}, got {actual_payload}")

    off1 = 10 + meta_len
    if vec_count > 0:
        _expect(vec_dim > 0, "vec_dim must be positive when vec_count > 0")
        vecs = np.frombuffer(buf, dtype="<f2", count=vec_count * vec_dim, offset=off1) \
            .reshape(vec_count, vec_dim).astype(np.float32)
        _expect(bool(np.isfinite(vecs).all()), "binary v1 vectors contain NaN or infinity")
    else:
        vecs = np.zeros((0, vec_dim), dtype=np.float32)

    off2 = off1 + expected_v1
    if vec_v2_count > 0:
        _expect(vec_v2_dim > 0, "vec_v2_dim must be positive when vec_v2_count > 0")
        vecs_v2 = np.frombuffer(buf, dtype="<f2", count=vec_v2_count * vec_v2_dim, offset=off2) \
            .reshape(vec_v2_count, vec_v2_dim).astype(np.float32)
        _expect(bool(np.isfinite(vecs_v2).all()), "binary v2 vectors contain NaN or infinity")
    else:
        vecs_v2 = np.zeros((0, vec_v2_dim), dtype=np.float32)
    return meta, vecs, vecs_v2


def snapshot_from_binary(raw: bytes) -> Tuple[Snapshot, str, List[str], str, int]:
    """Validate and decode an `AGGP` v1 binary float16 request into (snapshot, mode, stages, strictness, cap)."""
    meta, vecs, vecs_v2 = decode_binary_plan_request(raw)
    mode, stages, strictness, dim, algorithm, cap = _parse_header(meta)
    if len(vecs) > 0:
        _expect(vecs.shape[1] == dim, f"vec_dim must be {dim} for strictness {strictness!r}")
        vecs = pl.normalize_rows(vecs)
    if len(vecs_v2) > 0:
        _expect(vecs_v2.shape[1] == EMBEDDING_DIM, f"vec_v2_dim must be {EMBEDDING_DIM}")
        vecs_v2 = pl.normalize_rows(vecs_v2)

    models_json = _list(meta, "models")
    _expect(len(models_json) <= MAX_MODELS, f"at most {MAX_MODELS} models")
    models: Dict[int, pl.PersonModel] = {}
    for i, m in enumerate(models_json):
        _expect(isinstance(m, dict), f"models[{i}] must be an object")
        pid = _int(m.get("pid"), f"models[{i}].pid")
        _expect(pid not in models, f"models[{i}]: person {pid} appears twice")
        count = _int(m.get("count"), f"models[{i}].count")
        _expect(count >= 1, f"models[{i}].count must be at least 1")
        proto = _vec_at(vecs, m.get("proto_idx"), f"models[{i}].proto_idx")
        if "member_start" in m:
            members = _vec_slice(vecs, m.get("member_start"), m.get("member_len"), f"models[{i}].member")
        else:
            m_idx = _int_list(m.get("member_indices"), f"models[{i}].member_indices")
            _expect(1 <= len(m_idx) <= MAX_MEMBERS_PER_MODEL,
                    f"models[{i}].member_indices must hold 1..{MAX_MEMBERS_PER_MODEL} indices")
            members = np.stack([_vec_at(vecs, idx, f"models[{i}].member_indices[]") for idx in m_idx])
        proto_v2 = (None if m.get("proto_v2_idx") is None
                    else _vec_at(vecs_v2, m["proto_v2_idx"], f"models[{i}].proto_v2_idx"))
        members_v2 = None
        if m.get("member_v2_start") is not None:
            members_v2 = _vec_slice(vecs_v2, m["member_v2_start"], m.get("member_v2_len"), f"models[{i}].member_v2")
        elif m.get("member_v2_indices") is not None:
            m2_idx = _int_list(m["member_v2_indices"], f"models[{i}].member_v2_indices")
            _expect(1 <= len(m2_idx) <= MAX_MEMBERS_PER_MODEL,
                    f"models[{i}].member_v2_indices must hold 1..{MAX_MEMBERS_PER_MODEL} indices")
            members_v2 = np.stack([_vec_at(vecs_v2, idx, f"models[{i}].member_v2_indices[]") for idx in m2_idx])
        verified = m.get("verified", False)
        _expect(isinstance(verified, bool), f"models[{i}].verified must be true or false")
        models[pid] = pl.PersonModel(pid, proto, members, count, proto_v2=proto_v2, members_v2=members_v2,
                                     verified=verified)

    pending_json = _list(meta, "pending")
    _expect(len(pending_json) <= MAX_PENDING_FACES, f"at most {MAX_PENDING_FACES} pending faces")
    pending: List[PendingFace] = []
    seen_ids: Set[int] = set()
    for i, f in enumerate(pending_json):
        _expect(isinstance(f, dict), f"pending[{i}] must be an object")
        fid = _int(f.get("id"), f"pending[{i}].id")
        _expect(fid not in seen_ids, f"pending[{i}]: face {fid} appears twice")
        seen_ids.add(fid)
        quality = f.get("quality")
        _expect(isinstance(quality, (int, float)) and not isinstance(quality, bool),
                f"pending[{i}].quality must be a number")
        key = f.get("frame_key")
        _expect(key is None or isinstance(key, str), f"pending[{i}].frame_key must be a string or null")
        emb = _vec_at(vecs, f.get("emb_idx"), f"pending[{i}].emb_idx")
        emb_v2 = (None if f.get("emb_v2_idx") is None
                  else _vec_at(vecs_v2, f["emb_v2_idx"], f"pending[{i}].emb_v2_idx"))
        pending.append(PendingFace(
            fid, emb, float(quality), key,
            set(_int_list(f.get("rejected_person_ids", []), f"pending[{i}].rejected_person_ids")),
            embedding_v2=emb_v2,
        ))

    bodies, distinct, dismissed, link_alike, provisional = _parse_bodies_and_tail(meta, dim, vecs=vecs)
    return (Snapshot(models, pending, bodies, distinct, dismissed, link_alike, provisional, algorithm=algorithm),
            mode, stages, strictness, cap)


def plan_binary_request(raw: bytes) -> Dict[str, Any]:
    """Decode an `AGGP` v1 binary float16 request, run plan(), and return GroupingPlanResponse dict."""
    snapshot, mode, stages, strictness, cap = snapshot_from_binary(raw)
    return plan(snapshot, mode, stages, strictness, cap).as_dict()


def purity_split_request(req: Dict) -> Dict[str, Any]:
    """Validate and run person_linking.split_contaminated_person over a JSON request."""
    _expect(isinstance(req, dict), "the request must be a JSON object")
    strictness = req.get("strictness", "balanced")
    _expect(isinstance(strictness, str) and strictness in pl.STRICTNESS_NAMES,
            f"strictness must be one of {', '.join(pl.STRICTNESS_NAMES)}")
    dim = CHARACTER_EMBEDDING_DIM if strictness == "character" else EMBEDDING_DIM

    face_ids = _int_list(_list(req, "face_ids"), "face_ids")
    n = len(face_ids)
    _expect(1 <= n <= MAX_PENDING_FACES, f"face_ids must hold 1..{MAX_PENDING_FACES} items")
    _expect(len(set(face_ids)) == n, "face_ids must not repeat")

    emb_raw = _list(req, "embeddings")
    _expect(len(emb_raw) == n, "embeddings length must match face_ids")
    embeddings = np.stack([decode_embedding(x, f"embeddings[{i}]", dim) for i, x in enumerate(emb_raw)])

    qual_raw = _list(req, "qualities")
    _expect(len(qual_raw) == n, "qualities length must match face_ids")
    qualities = []
    for i, qv in enumerate(qual_raw):
        _expect(isinstance(qv, (int, float)) and not isinstance(qv, bool) and np.isfinite(float(qv)),
                f"qualities[{i}] must be a finite number")
        qualities.append(float(qv))

    keys_raw = req.get("frame_keys")
    if keys_raw is None:
        frame_keys = [None] * n
    else:
        _expect(isinstance(keys_raw, list) and len(keys_raw) == n, "frame_keys length must match face_ids")
        for i, k in enumerate(keys_raw):
            _expect(k is None or isinstance(k, str), f"frame_keys[{i}] must be a string or null")
        frame_keys = keys_raw

    emb_v2_raw = req.get("embeddings_v2")
    embeddings_v2 = None
    if emb_v2_raw is not None:
        _expect(isinstance(emb_v2_raw, list) and len(emb_v2_raw) == n,
                "embeddings_v2 length must match face_ids")
        if any(x is not None for x in emb_v2_raw):
            embeddings_v2 = np.zeros((n, EMBEDDING_DIM), dtype=np.float32)
            for i, x in enumerate(emb_v2_raw):
                if x is not None:
                    embeddings_v2[i] = decode_embedding(x, f"embeddings_v2[{i}]", EMBEDDING_DIM)

    confirmed_ids = set(_int_list(req.get("confirmed_face_ids", []), "confirmed_face_ids"))
    confirmed_indices = [i for i, fid in enumerate(face_ids) if fid in confirmed_ids]

    min_intruder = req.get("min_intruder_size", 2)
    _expect(isinstance(min_intruder, int) and not isinstance(min_intruder, bool) and min_intruder >= 2,
            "min_intruder_size must be an integer >= 2")

    res = pl.split_contaminated_person(
        embeddings,
        qualities,
        frame_keys=frame_keys,
        confirmed_indices=confirmed_indices,
        embeddings_v2=embeddings_v2,
        min_intruder_size=min_intruder,
    )
    return {
        "core_face_ids": [face_ids[i] for i in res["core_indices"]],
        "intruder_groups": [
            {
                "face_ids": [face_ids[i] for i in g["indices"]],
                "cohesion": g["cohesion"],
                "mean_sim_to_core": g["mean_sim_to_core"],
            }
            for g in res["intruder_groups"]
        ],
        "outlier_face_ids": [face_ids[i] for i in res["outlier_indices"]],
    }
