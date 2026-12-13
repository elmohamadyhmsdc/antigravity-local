"""
grouping_core tests - the DB-free grouping step the Streamlit gallery and the mobile API now share.

Standalone script (repo convention): prints PASS/FAIL per test and exits 1 on failure. CPU only,
no models, no GPU, never touches the real data/ folder (temporary JsonDatabase instances).

What it proves
  1. gallery_grouping (now a thin wrapper over grouping_core) behaves EXACTLY like the code it
     replaced. The pre-refactor group_library / relink_bodies / review_state are embedded below
     verbatim as the reference and both are run on identical copies of the libraries test_gallery.py
     builds (plus harder ones: frame conflicts, rejections, dismissed faces, bodies, all strictness
     presets, every flag combination). The final database state, the GroupingSummary and the whole
     ReviewState must be equal.
  2. The JSON path (what POST /v1/grouping/plan runs) gives the same result as the in-memory path,
     including the phone's three-round orchestration.
  3. The committed golden GroupingPlan fixtures are reproduced byte for byte, both from the
     committed requests and by regenerating them with make_fixtures.py in a temp folder.
  4. Malformed requests are refused with a clear message.

    venv\\Scripts\\python.exe test_grouping_core.py
    venv\\Scripts\\python.exe test_grouping_core.py fixtures     # only names containing "fixtures"
"""

import base64
import copy
import importlib.util
import json
import shutil
import sys
import tempfile
import traceback
from pathlib import Path
from typing import Dict, List

import numpy as np

HERE = Path(__file__).resolve().parent
CONTRACT = HERE / "mobile_api" / "contract"

_TESTS = []


def test(fn):
    _TESTS.append(fn)
    return fn


def check(cond, msg):
    if not cond:
        raise AssertionError(msg)


# ---------------------------------------------------------------------------
# The reference: gallery_grouping as it was before grouping_core existed (verbatim)
# ---------------------------------------------------------------------------

import person_linking as pl  # noqa: E402
import gallery_grouping as gg  # noqa: E402
import grouping_core as gc  # noqa: E402
from database import JsonDatabase  # noqa: E402
from test_gallery import identity, outfit_image, seed_library  # noqa: E402


def legacy_arrays(db, faces):
    e = pl.normalize_rows(db.get_embeddings_for([f["id"] for f in faces]))
    q = np.array([gg.face_quality_of(f) for f in faces], dtype=np.float32)
    keys = [gg.frame_key(f) for f in faces]
    rejected = [set(f.get("rejected_person_ids") or ()) for f in faces]
    return e, q, keys, rejected


def legacy_group_library(db, strictness="balanced", match_existing=True, create_new=True, link_bodies=True,
                         log=print):
    params = pl.params_for(strictness)
    summary = gg.GroupingSummary()

    with db.batch():
        unassigned = [f for f in db.faces.values() if f.get("person_id") is None]

        if match_existing and unassigned:
            models = gg.person_models(db)
            if models:
                e, q, keys, rejected = legacy_arrays(db, unassigned)
                for m in pl.match_faces(e, models, params, keys, rejected):
                    if m.decision == "auto":
                        db.assign_face_to_person(unassigned[m.index]["id"], m.person_id)
                        summary.assigned_to_existing += 1
                unassigned = [f for f in unassigned if f.get("person_id") is None]
                log(f"[grouping] {summary.assigned_to_existing} faces matched to existing people")

        if create_new and unassigned:
            e, q, keys, _ = legacy_arrays(db, unassigned)
            for cluster in pl.cluster_faces(e, q, params, keys):
                if not pl.should_auto_create(cluster, params):
                    continue
                face_ids = [unassigned[i]["id"] for i in cluster.indices]
                pid = db.create_person()
                db.update_person(pid, {"name": f"Person {pid}", "auto_created": True})
                db.batch_assign_faces(face_ids, pid)
                best = max((db.get_face(fid) for fid in face_ids), key=gg.face_quality_of)
                db.set_person_avatar(pid, best["id"])
                summary.new_people += 1
                summary.faces_in_new_people += len(face_ids)
            log(f"[grouping] {summary.new_people} new people created")

        if link_bodies and db.bodies:
            summary.bodies_linked = legacy_relink_bodies(db, params)

        summary.pending_faces = sum(1 for f in db.faces.values() if f.get("person_id") is None)
    return summary


def legacy_relink_bodies(db, params):
    linked = 0
    with db.batch():
        for body in db.bodies.values():
            if body.get("link_method") in gg.DERIVED_BODY_LINKS:
                body["person_id"] = None
                body["link_method"] = None
                body["link_confidence"] = None
        db.save_db()
        models = gg.person_models(db)
        if not models:
            return 0
        for link in pl.link_faceless_bodies(list(db.bodies.values()), db.body_person_id, models, params):
            if link.decision == "auto":
                db.link_body_to_person(link.body_id, link.person_id, link.method, link.confidence)
                linked += 1
    return linked


def legacy_review_state(db, strictness="balanced", max_suggestions_per_person=60):
    params = pl.params_for(strictness)
    state = gg.ReviewState()
    # Intentional correction to the old policy: a hidden face stays outside
    # every automatic suggestion, including matches and the unsorted review list.
    unassigned = [f for f in db.faces.values() if f.get("person_id") is None and not f.get("review_dismissed")]
    models = gg.person_models(db)

    claimed = set()
    if unassigned and models:
        e, q, keys, rejected = legacy_arrays(db, unassigned)
        for m in pl.match_faces(e, models, params, keys, rejected):
            if m.decision in ("auto", "suggest"):
                face = unassigned[m.index]
                state.suggestions.setdefault(m.person_id, []).append(
                    gg.FaceSuggestion(face["id"], m.person_id, round(m.score, 3)))
                claimed.add(face["id"])
    for pid, items in state.suggestions.items():
        items.sort(key=lambda s: -s.score)
        del items[max_suggestions_per_person:]

    rest = [f for f in unassigned if f["id"] not in claimed and not f.get("review_dismissed")]
    if rest:
        e, q, keys, _ = legacy_arrays(db, rest)
        for cluster in pl.cluster_faces(e, q, params, keys):
            face_ids = [rest[i]["id"] for i in cluster.indices]
            state.groups.append(gg.GroupSuggestion(face_ids, round(cluster.cohesion, 3), round(cluster.quality, 3)))
            claimed.update(face_ids)

    if len(models) > 1:
        state.duplicates = pl.suggest_merges(models, params, db.distinct_pairs())

    if db.bodies and models:
        state.body_links = [l for l in pl.link_faceless_bodies(list(db.bodies.values()), db.body_person_id,
                                                              models, params)
                            if l.decision == "suggest"]

    state.unsorted_face_ids = [f["id"] for f in unassigned if f["id"] not in claimed]
    return state


# ---------------------------------------------------------------------------
# Libraries
# ---------------------------------------------------------------------------

def temp_db():
    tmp = Path(tempfile.mkdtemp(prefix="grouping_core_test_"))
    return JsonDatabase(data_dir=tmp), tmp


def db_state(db):
    """Everything group_library may change, in a comparable form."""
    return {
        "persons": {pid: (p.get("name"), p.get("auto_created"), p.get("avatar_face_id"), p.get("face_count"),
                          tuple(p.get("distinct_from") or ()))
                    for pid, p in sorted(db.persons.items())},
        "faces": {fid: (f.get("person_id"), tuple(f.get("rejected_person_ids") or ()), f.get("review_dismissed"))
                  for fid, f in sorted(db.faces.items())},
        "bodies": {bid: (b.get("person_id"), b.get("link_method"), b.get("link_confidence"), b.get("face_id"))
                   for bid, b in sorted(db.bodies.items())},
    }


def lib_basic(db):
    seed_library(db)


def lib_stranger(db):
    with db.batch():
        pid = db.create_person("Known")
        for v in identity(70, 4):
            db.add_face(v, "known.jpg", person_id=pid, quality_score=0.8)
        db.add_face(identity(71, 1)[0], "stranger.jpg", quality_score=0.8)


def lib_review(db):
    with db.batch():
        vecs = identity(80, 10)
        pid = db.create_person("Known")
        for v in vecs[:5]:
            db.add_face(v, "known.jpg", person_id=pid, quality_score=0.8)
        for i, v in enumerate(vecs[5:]):
            db.add_face(v, f"loose{i}.jpg", quality_score=0.8)
        other = identity(81, 10)
        p2, p3 = db.create_person("Split A"), db.create_person("Split B")
        for v in other[:5]:
            db.add_face(v, "a.jpg", person_id=p2, quality_score=0.8)
        for v in other[5:]:
            db.add_face(v, "b.jpg", person_id=p3, quality_score=0.8)


def lib_bodies(db):
    red = pl.appearance_descriptor(outfit_image((40, 40, 200), (150, 60, 40)), (20, 40, 180, 390))
    green = pl.appearance_descriptor(outfit_image((60, 180, 60), (240, 240, 240)), (20, 40, 180, 390))
    with db.batch():
        pid = db.create_person("Known")
        fid = db.add_face(identity(90, 1)[0], "clip.mp4", person_id=pid, quality_score=0.8,
                          extra={"media_id": 7, "frame_number": 0})
        db.add_body({"media_id": 7, "frame_number": 0, "face_id": fid, "appearance": [float(v) for v in red],
                     "bbox": {}})
        db.add_body({"media_id": 7, "frame_number": 90, "appearance": [float(v) for v in red], "bbox": {}})
        db.add_body({"media_id": 7, "frame_number": 90, "bbox": {}, "appearance": [float(v) for v in green]})
        manual = db.add_body({"media_id": 7, "frame_number": 120, "bbox": {}, "appearance": [float(v) for v in red]})
        # a body with a weak face of the known person and a rejected derived link
        weak = db.add_body({"media_id": 7, "frame_number": 150, "bbox": {},
                            "weak_face_embedding": [float(v) for v in identity(90, 1)[0]]})
        db.add_body({"media_id": 8, "frame_number": 1, "bbox": {}, "appearance": [float(v) for v in red],
                     "rejected_person_ids": [pid]})
    db.link_body_to_person(manual, pid, "manual")
    db.reject_body_from_person(weak, pid)


def lib_hard(db):
    """Same-frame conflicts, video faces without frame numbers, rejections, dismissed faces,
    low-quality leftovers, two known people, a split person and a distinct pair."""
    rng = np.random.default_rng(5)
    with db.batch():
        a, b = db.create_person("Ann"), db.create_person("Bob")
        c1, c2 = db.create_person("Cy A"), db.create_person("Cy B")
        db.mark_persons_distinct(a, b)
        va, vb, vc = identity(100, 14), identity(101, 12), identity(102, 12)
        for i, v in enumerate(va[:6]):
            db.add_face(v, f"a{i}.jpg", person_id=a, quality_score=float(rng.uniform(0.5, 0.95)),
                        extra={"media_id": 1000 + i})
        for i, v in enumerate(vb[:5]):
            db.add_face(v, f"b{i}.jpg", person_id=b, quality_score=float(rng.uniform(0.5, 0.95)),
                        extra={"media_id": 2000 + i})
        for i, v in enumerate(vc[:6]):
            db.add_face(v, f"c{i}.jpg", person_id=c1 if i < 3 else c2, quality_score=0.8,
                        extra={"media_id": 3000 + i})
        # loose faces of Ann/Bob, two of them in one photo (never the same person)
        db.add_face(va[6], "p.jpg", quality_score=0.8, extra={"media_id": 4000, "frame_number": None})
        db.add_face(vb[6], "p.jpg", quality_score=0.8, extra={"media_id": 4000, "frame_number": None})
        for i, v in enumerate(va[7:]):
            db.add_face(v, f"la{i}.jpg", quality_score=float(rng.uniform(0.3, 0.9)), extra={"media_id": 5000 + i})
        # an unknown person seen in 5 different photos and one low-quality extra
        for i, v in enumerate(identity(110, 5)):
            db.add_face(v, f"n{i}.jpg", quality_score=0.75, extra={"media_id": 6000 + i})
        db.add_face(identity(110, 1, spread=0.7)[0], "nlow.jpg", quality_score=0.3, extra={"media_id": 6100})
        # legacy video faces: no frame number, so no same-frame constraint
        for i, v in enumerate(identity(111, 4)):
            db.add_face(v, "clip.mp4", quality_score=0.7, extra={"media_id": 7000})
        # strangers
        for k in range(3):
            db.add_face(identity(120 + k, 1)[0], f"s{k}.jpg", quality_score=0.6, extra={"media_id": 8000 + k})
    ids = sorted(db.faces)
    # user feedback: a loose face of Ann was rejected from Ann; two faces were dismissed from review
    loose = [fid for fid in ids if db.faces[fid]["person_id"] is None]
    db.reject_face_from_person(loose[0], a)
    db.dismiss_face_group([loose[-1], loose[-2]])


LIBRARIES = {"basic": lib_basic, "stranger": lib_stranger, "review": lib_review, "bodies": lib_bodies,
             "hard": lib_hard}


def build(name):
    db, tmp = temp_db()
    LIBRARIES[name](db)
    return db, tmp


def both(name):
    """Two identical databases from the same builder."""
    a, ta = build(name)
    b, tb = build(name)
    check(db_state(a) == db_state(b), f"library {name!r} must be deterministic")
    return a, b, [ta, tb]


# ---------------------------------------------------------------------------
# 1. gallery_grouping == the code it replaced
# ---------------------------------------------------------------------------

@test
def test_group_library_matches_the_pre_refactor_behaviour_on_every_library_and_option():
    combos = [dict(), dict(match_existing=False), dict(create_new=False), dict(link_bodies=False),
              dict(match_existing=False, create_new=False)]
    ran = 0
    for name in LIBRARIES:
        for strictness in ("balanced", "strict", "loose"):
            for opts in combos:
                new_db, old_db, tmps = both(name)
                try:
                    logs_new, logs_old = [], []
                    s_new = gg.group_library(new_db, strictness, log=logs_new.append, **opts)
                    s_old = legacy_group_library(old_db, strictness, log=logs_old.append, **opts)
                    label = f"{name}/{strictness}/{opts}"
                    check(s_new == s_old, f"{label}: summary {s_new} != {s_old}")
                    check(logs_new == logs_old, f"{label}: log lines {logs_new} != {logs_old}")
                    check(db_state(new_db) == db_state(old_db), f"{label}: database state differs")
                    ran += 1
                finally:
                    for t in tmps:
                        shutil.rmtree(t, ignore_errors=True)
    check(ran == len(LIBRARIES) * 3 * len(combos), f"ran {ran} comparisons")


@test
def test_group_library_actually_does_something_on_the_hard_library():
    """Guard against a vacuous comparison: the hard library must exercise every branch."""
    db, tmp = build("hard")
    try:
        summary = gg.group_library(db, "balanced", log=lambda *_: None)
        check(summary.assigned_to_existing >= 5, f"known people should absorb their loose faces: {summary}")
        check(summary.new_people >= 1, f"the unknown person should be created: {summary}")
        check(summary.pending_faces >= 1, f"strangers stay pending: {summary}")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    db, tmp = build("bodies")
    try:
        summary = gg.group_library(db, "balanced", log=lambda *_: None)
        check(summary.bodies_linked >= 1, f"an outfit link must be made: {summary}")
        manual = [b for b in db.bodies.values() if b.get("link_method") == "manual"]
        check(len(manual) == 1, "the manual link survives")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


@test
def test_review_state_matches_the_pre_refactor_behaviour_before_and_after_grouping():
    for name in LIBRARIES:
        for strictness in ("balanced", "strict", "loose"):
            new_db, old_db, tmps = both(name)
            try:
                check(gg.review_state(new_db, strictness) == legacy_review_state(old_db, strictness),
                      f"{name}/{strictness}: review state differs before grouping")
                capped = gg.review_state(new_db, strictness, max_suggestions_per_person=2)
                check(capped == legacy_review_state(old_db, strictness, max_suggestions_per_person=2),
                      f"{name}/{strictness}: capped review state differs")
                check(all(len(v) <= 2 for v in capped.suggestions.values()), "the cap is honoured")
                gg.group_library(new_db, strictness, log=lambda *_: None)
                legacy_group_library(old_db, strictness, log=lambda *_: None)
                check(gg.review_state(new_db, strictness) == legacy_review_state(old_db, strictness),
                      f"{name}/{strictness}: review state differs after grouping")
            finally:
                for t in tmps:
                    shutil.rmtree(t, ignore_errors=True)


@test
def test_review_state_on_the_hard_library_has_something_in_every_section():
    db, tmp = build("hard")
    try:
        state = gg.review_state(db, "balanced")
        check(state.suggestions, "suggestions for known people")
        check(state.groups, "a new group")
        check(state.unsorted_face_ids, "unsorted faces")
        check(any(f.get("rejected_person_ids") for f in db.faces.values()), "a rejection is in the library")
        dismissed = {fid for fid, f in db.faces.items() if f.get("review_dismissed")}
        in_groups = {fid for g in state.groups for fid in g.face_ids}
        check(dismissed and not (dismissed & in_groups), "dismissed faces never come back as a group")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    db, tmp = build("review")
    try:
        check(gg.review_state(db, "balanced").duplicates, "the split person is a duplicate suggestion")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    db, tmp = build("bodies")
    try:
        gg.group_library(db, "balanced", log=lambda *_: None)
        # after grouping, whatever is only a suggestion is reported
        check(isinstance(gg.review_state(db, "balanced").body_links, list), "body links are a list")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


# ---------------------------------------------------------------------------
# 2. the JSON path (POST /v1/grouping/plan) == the in-memory path
# ---------------------------------------------------------------------------

def b64(vec) -> str:
    return base64.b64encode(np.asarray(vec, dtype="<f4").tobytes()).decode("ascii")


def models_json(db, cap=300) -> List[Dict]:
    """What the phone sends as `models`: one prototype + the best `cap` members per person."""
    faces = [f for f in db.faces.values() if f.get("person_id") is not None]
    if not faces:
        return []
    models = pl.build_person_models(db.get_embeddings_for([f["id"] for f in faces]),
                                    [f["person_id"] for f in faces], [gg.face_quality_of(f) for f in faces], cap=cap)
    return [{"pid": pid, "proto": b64(m.proto), "members": [b64(x) for x in m.members], "count": int(m.count)}
            for pid, m in sorted(models.items())]


def key_text(key):
    return None if key is None else f"{key[0]}:{'' if key[1] is None else key[1]}"


def pending_json(db) -> List[Dict]:
    out = []
    for f in db.faces.values():
        if f.get("person_id") is None:
            # raw stored vector: the server normalises once, exactly like the in-memory path does
            out.append({"id": f["id"], "embedding": b64(np.asarray(f["embedding"], dtype=np.float32)),
                        "quality": gg.face_quality_of(f), "frame_key": key_text(gg.frame_key(f)),
                        "rejected_person_ids": sorted(f.get("rejected_person_ids") or ())})
    return out


def bodies_json(db, drop_derived=False) -> List[Dict]:
    out = []
    for b in db.bodies.values():
        anchor = db.body_person_id(b)
        if drop_derived and b.get("face_id") is None and b.get("link_method") in gg.DERIVED_BODY_LINKS:
            anchor = None
        wf = b.get("weak_face_embedding")
        out.append({"id": b["id"], "media_id": b.get("media_id"), "frame_number": b.get("frame_number"),
                    "anchor_person_id": anchor, "appearance": b.get("appearance"),
                    "weak_face_embedding": None if wf is None else b64(wf),
                    "rejected_person_ids": sorted(b.get("rejected_person_ids") or ())})
    return out


def request_from_db(db, mode, stages, strictness="balanced", cap=300, drop_derived=False):
    return {"mode": mode, "stages": stages, "strictness": strictness, "models": models_json(db, cap),
            "pending": pending_json(db),
            "dismissed_face_ids": sorted(fid for fid, f in db.faces.items() if f.get("review_dismissed")),
            "distinct_pairs": [list(p) for p in db.distinct_pairs()],
            "bodies": bodies_json(db, drop_derived), "max_suggestions_per_person": 60}


def phone_rounds(db, strictness="balanced", cap=300):
    """The phone's orchestration, played on a JsonDatabase: round 1 apply [match, cluster] (autos in one
    go, new people get real ids), round 2 apply [bodies] with derived links cleared first, and
    returns the round-3 review plan. Every call goes through the JSON wire format."""
    with db.batch():
        r1 = gc.plan_request(request_from_db(db, "apply", ["match", "cluster"], strictness, cap))
        for a in r1["assignments"]:
            db.assign_face_to_person(a["face_id"], a["person_id"])
        for g in r1["groups"]:
            if g["auto_create"]:
                pid = db.create_person()
                db.update_person(pid, {"name": f"Person {pid}", "auto_created": True})
                db.batch_assign_faces(g["face_ids"], pid)
                best = max((db.get_face(fid) for fid in g["face_ids"]), key=gg.face_quality_of)
                db.set_person_avatar(pid, best["id"])
        for body in db.bodies.values():
            if body.get("link_method") in gg.DERIVED_BODY_LINKS:
                body["person_id"] = None
                body["link_method"] = None
                body["link_confidence"] = None
        r2 = gc.plan_request(request_from_db(db, "apply", ["bodies"], strictness, cap, drop_derived=True))
        for l in r2["body_links"]:
            if l["decision"] == "auto":
                db.link_body_to_person(l["body_id"], l["person_id"], l["method"], l["confidence"])
    return gc.plan_request(request_from_db(db, "review", list(gc.STAGES), strictness, cap))


@test
def test_the_json_path_with_the_phones_three_rounds_equals_group_library_and_review_state():
    for name in LIBRARIES:
        for strictness in ("balanced", "strict", "loose"):
            wire_db, ref_db, tmps = both(name)
            try:
                review = phone_rounds(wire_db, strictness)
                gg.group_library(ref_db, strictness, log=lambda *_: None)
                label = f"{name}/{strictness}"
                check(db_state(wire_db) == db_state(ref_db), f"{label}: the phone's rounds end in a different library")
                state = gg.review_state(ref_db, strictness)
                suggestions = {}
                for a in review["assignments"]:
                    suggestions.setdefault(a["person_id"], []).append((a["face_id"], a["score"]))
                check(suggestions == {p: [(s.face_id, s.score) for s in v] for p, v in state.suggestions.items()},
                      f"{label}: suggestions differ")
                check([(g["face_ids"], g["cohesion"], g["quality"]) for g in review["groups"]]
                      == [(g.face_ids, g.cohesion, g.quality) for g in state.groups], f"{label}: groups differ")
                check([(d["person_a"], d["person_b"], d["score"]) for d in review["duplicates"]]
                      == list(state.duplicates), f"{label}: duplicates differ")
                check([(l["body_id"], l["person_id"], l["method"], l["confidence"]) for l in review["body_links"]]
                      == [(l.body_id, l.person_id, l.method, l.confidence) for l in state.body_links],
                      f"{label}: body links differ")
                check(review["unsorted_face_ids"] == state.unsorted_face_ids, f"{label}: unsorted faces differ")
            finally:
                for t in tmps:
                    shutil.rmtree(t, ignore_errors=True)


@test
def test_member_cap_limits_are_enforced_and_the_documented_range_is_accepted():
    """The accuracy of a smaller cap is eval_member_cap.py's job (it needs a real curated library). Here: the
    server takes 50..1000 members per person - duplicate scoring reads the first 50 - and refuses more."""
    rng = np.random.default_rng(3)
    vecs = rng.standard_normal((1001, 512)).astype(np.float32)
    vecs /= np.linalg.norm(vecs, axis=1, keepdims=True)

    def request(n_members):
        return {"mode": "review", "stages": ["match", "duplicates"], "strictness": "balanced",
                "models": [{"pid": 1, "proto": b64(vecs[0]), "members": [b64(v) for v in vecs[:n_members]],
                            "count": n_members},
                           {"pid": 2, "proto": b64(vecs[1]), "members": [b64(v) for v in vecs[1:1 + n_members]],
                            "count": n_members}],
                "pending": [], "distinct_pairs": [], "bodies": []}

    for n in (50, 100, 300, 1000):
        check(gc.plan_request(request(n))["mode"] == "review", f"{n} members per person should be accepted")
    refused(request(1001), "members")


# ---------------------------------------------------------------------------
# 3. golden fixtures
# ---------------------------------------------------------------------------

GOLDEN = ["apply_basic", "review_all", "review_distinct_pair"]


def read_fixture(name):
    return json.loads((CONTRACT / "fixtures" / f"{name}.json").read_text(encoding="utf-8"))


@test
def test_committed_grouping_requests_produce_the_committed_responses():
    for name in GOLDEN:
        req, expected = read_fixture(f"GroupingPlanRequest.{name}"), read_fixture(f"GroupingPlanResponse.{name}")
        got = gc.plan_request(copy.deepcopy(req))
        check(got == expected, f"{name}: grouping_core.plan_request differs from the committed response\n"
                               f"got      {json.dumps(got)[:300]}\nexpected {json.dumps(expected)[:300]}")
        check(json.dumps(got, indent=2, ensure_ascii=False) + "\n"
              == json.dumps(expected, indent=2, ensure_ascii=False) + "\n",
              f"{name}: same data but different number formatting / key order")


@test
def test_make_fixtures_regenerates_the_grouping_fixtures_identically():
    spec = importlib.util.spec_from_file_location("make_fixtures_under_test", CONTRACT / "make_fixtures.py")
    mf = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mf)
    tmp = Path(tempfile.mkdtemp(prefix="fixtures_regen_"))
    try:
        mf.OUT = tmp
        # the same call order as make_fixtures.py's main: the seeded rng is shared between the generators
        mf.system_fixtures()
        mf.analyze_fixture()
        mf.grouping_fixtures()
        checked = 0
        for kind in ("GroupingPlanRequest", "GroupingPlanResponse"):
            for name in GOLDEN:
                fresh = (tmp / f"{kind}.{name}.json").read_bytes().replace(b"\r\n", b"\n")
                committed = (CONTRACT / "fixtures" / f"{kind}.{name}.json").read_bytes().replace(b"\r\n", b"\n")
                check(fresh == committed, f"{kind}.{name}.json differs from the committed fixture after regenerating")
                checked += 1
        check(checked == 6, f"compared {checked} files")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


# ---------------------------------------------------------------------------
# 4. bad requests
# ---------------------------------------------------------------------------

def refused(req, part):
    try:
        gc.plan_request(req)
    except gc.GroupingRequestError as e:
        check(part in str(e), f"message {str(e)!r} should mention {part!r}")
        return
    raise AssertionError(f"the request should have been refused ({part!r})")


@test
def test_malformed_requests_are_refused_with_a_clear_message():
    good = read_fixture("GroupingPlanRequest.review_all")

    def mutated(fn):
        r = copy.deepcopy(good)
        fn(r)
        return r

    refused(mutated(lambda r: r.__setitem__("mode", "yolo")), "mode")
    refused(mutated(lambda r: r["stages"].append("telepathy")), "stages")
    refused(mutated(lambda r: r.__setitem__("stages", ["match", "match"])), "repeat")
    refused(mutated(lambda r: r.__setitem__("strictness", "reckless")), "strictness")
    refused(mutated(lambda r: r.__setitem__("strictness", ["strict"])), "strictness")
    refused(mutated(lambda r: r.__setitem__("max_suggestions_per_person", 0)), "max_suggestions_per_person")
    refused(mutated(lambda r: r.__setitem__("models", {})), "models")
    refused(mutated(lambda r: r["models"][0].__setitem__("members", [])), "members")
    refused(mutated(lambda r: r["models"][0].__setitem__("proto", "AAAA")), "proto")
    refused(mutated(lambda r: r["models"][0].__setitem__("proto", "###")), "base64")
    refused(mutated(lambda r: r["models"].append(copy.deepcopy(r["models"][0]))), "twice")
    refused(mutated(lambda r: r["pending"][0].__setitem__("embedding", b64(np.full(512, np.nan)))), "NaN")
    refused(mutated(lambda r: r["pending"].append(copy.deepcopy(r["pending"][0]))), "twice")
    refused(mutated(lambda r: r["pending"][0].__setitem__("quality", "high")), "quality")
    refused(mutated(lambda r: r["pending"][0].__setitem__("frame_key", 12)), "frame_key")
    refused(mutated(lambda r: r["pending"][0].__setitem__("id", True)), "id")
    refused(mutated(lambda r: r["bodies"][0].__setitem__("appearance", [0.1] * 79)), "appearance")
    refused(mutated(lambda r: r.__setitem__("distinct_pairs", [[1]])), "distinct_pairs")
    refused(mutated(lambda r: r.__setitem__("mode", "apply")), "duplicates")  # review_all asks for duplicates
    refused([], "JSON object")
    # ...and the unmodified request is fine
    check(gc.plan_request(copy.deepcopy(good))["mode"] == "review", "the good request works")


@test
def test_an_empty_library_gives_an_empty_plan():
    req = {"mode": "review", "stages": list(gc.STAGES), "strictness": "balanced", "models": [], "pending": [],
           "distinct_pairs": [], "bodies": []}
    out = gc.plan_request(req)
    check(out == {"mode": "review", "assignments": [], "groups": [], "duplicates": [], "body_links": [],
                  "unsorted_face_ids": []}, f"unexpected: {out}")
    req["mode"] = "apply"
    req["stages"] = ["match", "cluster", "bodies"]
    check(gc.plan_request(req)["unsorted_face_ids"] == [], "apply mode never lists unsorted faces")


# ---------------------------------------------------------------------------
# link_alike_people: a person split in two must not keep spawning a third
# ---------------------------------------------------------------------------

def _unit(rng):
    v = rng.normal(size=512)
    return v / np.linalg.norm(v)


def _faces_near(center, n, rng, noise=0.6):
    return pl.normalize_rows(np.stack([center + noise * _unit(rng) for _ in range(n)]))


def _split_person_snapshot(link, pending_n=3, stranger=False):
    """People 1 and 2 are the same real person (never merged); `pending_n` new faces of that person."""
    rng = np.random.default_rng(7)
    u, v = _unit(rng), _unit(rng)
    models = pl.build_person_models(np.vstack([_faces_near(u, 6, rng), _faces_near(u, 6, rng)]),
                                    [1] * 6 + [2] * 6, [0.8] * 12)
    pending = _faces_near(v if stranger else u, pending_n, rng)
    return gc.Snapshot(models=models,
                       pending=[gc.PendingFace(100 + i, pending[i], 0.8, f"m{i}:") for i in range(pending_n)],
                       link_alike_people=link)


@test
def test_alike_people_do_not_block_each_others_matches():
    base = gc.plan(_split_person_snapshot(False, 2), "apply", ["match"])
    check(not base.assignments, f"without the flag the margin against the twin blocks the match: {base.assignments}")
    out = gc.plan(_split_person_snapshot(True, 2), "apply", ["match"])
    check(sorted(a.face_id for a in out.assignments) == [100, 101] and all(a.decision == "auto" for a in out.assignments),
          f"with the flag both faces join the person: {out.assignments}")
    check(len({a.person_id for a in out.assignments}) <= 2, "they join one of the two halves")


@test
def test_distinct_people_still_block_each_other():
    snap = _split_person_snapshot(True, 2)
    snap.distinct_pairs = [(1, 2)]     # the user said these are different people (or they share a photo)
    out = gc.plan(snap, "apply", ["match"])
    check(not out.assignments, f"a pair marked distinct keeps the margin rule: {out.assignments}")


@test
def test_a_new_group_that_is_a_known_person_joins_them_instead_of_duplicating():
    base = gc.plan(_split_person_snapshot(False), "apply", ["cluster"])
    check(len(base.groups) == 1 and base.groups[0].auto_create and not base.assignments,
          f"without the flag a duplicate person would be created: {base.groups}")
    out = gc.plan(_split_person_snapshot(True), "apply", ["cluster"])
    check(not out.groups, f"no new group: {out.groups}")
    check(sorted(a.face_id for a in out.assignments) == [100, 101, 102]
          and len({a.person_id for a in out.assignments}) == 1
          and all(a.decision == "auto" for a in out.assignments), f"one known person gets them: {out.assignments}")
    review = gc.plan(_split_person_snapshot(True), "review", ["cluster"])
    check(len(review.groups) == 1, "review mode still shows the group")


@test
def test_a_stranger_group_and_a_rejected_person_are_not_folded():
    out = gc.plan(_split_person_snapshot(True, stranger=True), "apply", ["cluster"])
    check(len(out.groups) == 1 and not out.assignments, f"a stranger stays a new person: {out}")
    snap = _split_person_snapshot(True)
    for f in snap.pending:
        f.rejected_person_ids = {1, 2}
    out = gc.plan(snap, "apply", ["cluster"])
    check(len(out.groups) == 1 and not out.assignments, "people the faces were rejected from are never targets")


@test
def test_link_alike_people_must_be_a_boolean():
    req = {"mode": "apply", "stages": ["match"], "strictness": "balanced", "models": [], "pending": [],
           "distinct_pairs": [], "bodies": [], "link_alike_people": "yes"}
    refused(req, "link_alike_people")
    req["link_alike_people"] = True
    check(gc.plan_request(req)["assignments"] == [], "the flag is accepted")


def _with_cosine(base, rng, s):
    """A unit vector whose cosine to the unit vector `base` is exactly `s`."""
    o = rng.normal(size=len(base))
    o -= (o @ base) * base
    o /= np.linalg.norm(o)
    return s * base + np.sqrt(1.0 - s * s) * o


def _two_people_in_one_video(frames, rng, cross=0.35):
    """Faces of two different people A and B, both in every sampled frame of one video. Same-person faces
    have cosine ~0.60, A-vs-B faces ~`cross` (siblings, or two people in the same light and pose)."""
    a = _unit(rng)
    b = _with_cosine(a, rng, cross / 0.6)
    pending, truth = [], []
    for f in range(frames):
        for label, centre in ((0, a), (1, b)):
            pending.append(gc.PendingFace(1000 + len(pending), _with_cosine(centre, rng, np.sqrt(0.6)), 0.9,
                                          f"7:{f * 30}"))
            truth.append(label)
    return pending, truth


@test
def test_two_people_seen_together_in_a_long_video_are_never_fused_into_one():
    """2026-11-11: the one-person-per-frame rule was only a large distance inside average linkage. Over a
    long video the many A-vs-B pairs drowned it: 80 frames of two people fused into ONE group, and then the
    per-frame clean-up dropped half of the faces. More frames (more proof they differ) made it worse."""
    for frames in (20, 80, 160):
        pending, truth = _two_people_in_one_video(frames, np.random.default_rng(frames))
        for mode in ("apply", "review"):
            out = gc.plan(gc.Snapshot(pending=pending), mode, ["cluster"])
            label = {f.id: t for f, t in zip(pending, truth)}
            for g in out.groups:
                check(len({label[i] for i in g.face_ids}) == 1,
                      f"{frames} frames, {mode}: a group mixes two people "
                      f"({sum(label[i] == 0 for i in g.face_ids)} A + {sum(label[i] == 1 for i in g.face_ids)} B)")
            grouped = sum(len(g.face_ids) for g in out.groups)
            check(len(out.groups) == 2 and grouped == len(pending),
                  f"{frames} frames, {mode}: expected the two people as two whole groups, got "
                  f"{[len(g.face_ids) for g in out.groups]} ({len(pending) - grouped} faces dropped)")
    # The big-inbox path (micro-clusters first, used above 2500 seed faces) obeys the same rule.
    pending, truth = _two_people_in_one_video(80, np.random.default_rng(3))
    e = np.stack([f.embedding for f in pending])
    clusters = pl.cluster_faces(e, [f.quality for f in pending], pl.params_for("balanced"),
                                [f.frame_key for f in pending], direct_limit=10)
    check(all(len({truth[i] for i in c.indices}) == 1 for c in clusters),
          f"big-inbox path mixes people: {[sorted({truth[i] for i in c.indices}) for c in clusters]}")
    check(sum(len(c.indices) for c in clusters) == len(pending), "big-inbox path drops faces")


@test
def test_one_person_twice_in_one_photo_is_still_one_person():
    """The guard above must not split a person over one mirror selfie / photo of a photo: one face of that
    photo is left out (as before), the person stays one group."""
    rng = np.random.default_rng(21)
    p = _unit(rng)
    pending = [gc.PendingFace(500 + i, _with_cosine(p, rng, np.sqrt(0.6)), 0.9, f"{40 + i}:") for i in range(30)]
    pending.append(gc.PendingFace(600, _with_cosine(p, rng, np.sqrt(0.6)), 0.9, "40:"))   # the mirror image
    for mode in ("apply", "review"):
        out = gc.plan(gc.Snapshot(pending=pending), mode, ["cluster"])
        check(len(out.groups) == 1 and len(out.groups[0].face_ids) == 30,
              f"{mode}: one person, one face of the mirror photo left out: {[len(g.face_ids) for g in out.groups]}")


@test
def test_a_faceless_body_never_joins_a_person_already_in_its_frame():
    """2026-11-11: the weak-face rule linked a faceless body to a person whose own body was in that same
    frame (the outfit and event rules already refused that): one person, two bodies, one frame."""
    rng = np.random.default_rng(5)
    p = _unit(rng)
    models = pl.build_person_models(_faces_near(p, 8, rng), [1] * 8, [0.9] * 8)
    weak = _faces_near(p, 1, rng)[0]
    bodies = [gc.BodyInput(1, media_id=5, frame_number=30, anchor_person_id=1),
              gc.BodyInput(2, media_id=5, frame_number=30, weak_face_embedding=weak),
              gc.BodyInput(3, media_id=5, frame_number=60, weak_face_embedding=weak)]
    for mode in ("apply", "review"):
        out = gc.plan(gc.Snapshot(models=models, bodies=bodies), mode, ["bodies"])
        linked = {l.body_id for l in out.body_links if l.person_id == 1}
        check(2 not in linked, f"{mode}: body 2 shares frame 30 with person 1's own body: {out.body_links}")
    out = gc.plan(gc.Snapshot(models=models, bodies=bodies), "apply", ["bodies"])
    check([(l.body_id, l.method, l.decision) for l in out.body_links] == [(3, "weak_face", "auto")],
          f"the same weak face in another frame still links: {out.body_links}")


@test
def test_cluster_cohesion_matches_the_pairwise_mean():
    rng = np.random.default_rng(41)
    base = _unit(rng)
    faces = _faces_near(base, 24, rng)
    groups = pl.cluster_faces(faces, [0.9] * len(faces), pl.params_for("balanced"))
    check(len(groups) == 1 and len(groups[0].indices) == len(faces), "the fixture should form one cluster")
    members = pl.normalize_rows(faces)[groups[0].indices].astype(np.float64)
    pairwise = members @ members.T
    expected = pairwise[np.triu_indices(len(members), k=1)].mean()
    check(abs(groups[0].cohesion - expected) < 1e-10, "cohesion must use the mean over distinct pairs")


# ---------------------------------------------------------------------------
# people stage: provisional duplicates are merged; auto thresholds follow the library
# ---------------------------------------------------------------------------

def _split_people(provisional, distinct=()):
    snap = _split_person_snapshot(True, 1)
    snap.pending = []
    snap.provisional_person_ids = set(provisional)
    snap.distinct_pairs = list(distinct)
    return gc.plan(snap, "apply", ["people"], "auto")


@test
def test_a_provisional_duplicate_is_merged_into_the_users_person():
    out = _split_people({2})
    check([(m.absorb, m.into) for m in out.merges] == [(2, 1)], f"2 joins 1: {out.merges}")
    out = _split_people({1, 2})
    check(len(out.merges) == 1 and {out.merges[0].absorb, out.merges[0].into} == {1, 2},
          f"two provisional halves become one: {out.merges}")


@test
def test_people_the_user_owns_are_never_merged_on_their_own():
    check(_split_people(set()).merges == [], "nothing provisional, nothing merged")
    # 1 and 3 are the user's (named), 2 is provisional and alike both: 1 and 3 must not be joined through it
    rng = np.random.default_rng(7)
    u = _unit(rng)
    e = np.vstack([_faces_near(u, 6, rng), _faces_near(u, 6, rng), _faces_near(u, 6, rng)])
    models = pl.build_person_models(e, [1] * 6 + [2] * 6 + [3] * 6, [0.8] * 18)
    merges = pl.auto_merge_people(models, {2}, 0.5)
    check(len(merges) == 1 and merges[0][0] == 2 and merges[0][1] in (1, 3), f"only 2 moves: {merges}")


@test
def test_people_seen_together_or_marked_different_are_never_merged():
    check(_split_people({2}, [(1, 2)]).merges == [], "a distinct pair stays two people")
    # chain: 2 ~ 1 and 2 ~ 3, but 1 and 3 appear in one photo -> 2 may join only one of them
    rng = np.random.default_rng(7)
    u = _unit(rng)
    e = np.vstack([_faces_near(u, 6, rng), _faces_near(u, 6, rng), _faces_near(u, 6, rng)])
    models = pl.build_person_models(e, [1] * 6 + [2] * 6 + [3] * 6, [0.8] * 18)
    merges = pl.auto_merge_people(models, {1, 2, 3}, 0.5, [(1, 3)])
    joined = {}
    for a, b, _ in merges:
        joined[a] = b
    check(not (joined.get(1) == 3 or joined.get(3) == 1) and len(merges) == 1, f"1 and 3 stay apart: {merges}")


@test
def test_a_stranger_is_not_merged():
    rng = np.random.default_rng(3)
    e = np.vstack([_faces_near(_unit(rng), 6, rng), _faces_near(_unit(rng), 6, rng)])
    models = pl.build_person_models(e, [1] * 6 + [2] * 6, [0.8] * 12)
    check(pl.auto_merge_people(models, {1, 2}, 0.45) == [], "two different people stay two")


@test
def test_the_people_stage_is_apply_only_and_merges_appear_only_when_asked():
    snap = _split_person_snapshot(True, 1)
    snap.pending = []
    try:
        gc.plan(snap, "review", ["people"])
        check(False, "review mode must refuse the people stage")
    except gc.GroupingRequestError:
        pass
    check("merges" not in gc.plan(snap, "apply", ["match"]).as_dict(), "old rounds answer exactly as before")
    check(gc.plan(snap, "apply", ["people"]).as_dict()["merges"] == [], "asked, nothing provisional -> []")


@test
def test_auto_thresholds_follow_how_alike_different_people_look():
    loose, balanced, strict = (pl.params_for(s) for s in ("loose", "balanced", "strict"))
    check(pl.params_for_risk(0.0) == loose and pl.params_for_risk(1.0) == strict
          and pl.params_for_risk(0.5) == balanced, "risk 0 / 0.5 / 1 are the three presets")
    unalike = pl.auto_params([0.05] * 40)
    lookalike = pl.auto_params([0.45] * 40)
    check(unalike.match_auto < balanced.match_auto < lookalike.match_auto,
          f"match bar follows the library: {unalike.match_auto} {lookalike.match_auto}")
    check(unalike.cluster_distance > lookalike.cluster_distance, "and so does the clustering cut")
    few_unalike = pl.auto_params([0.05, 0.06])
    check(few_unalike == pl.auto_params([]), "two pairs are too few to loosen anything")
    check(pl.auto_params([0.45]).match_auto == strict.match_auto, "...but one look-alike pair is enough to tighten")


@test
def test_auto_never_groups_more_loosely_than_its_base_and_fixes_two_face_people():
    unalike = pl.auto_params([0.02] * 50)
    check(unalike == pl.auto_params([]), "an unalike library gets the base profile, not a looser one")
    check(unalike.pair_create_cohesion < 1.0, "auto makes very alike 2-face groups people")
    check(pl.auto_params([0.45] * 50).pair_create_cohesion > unalike.pair_create_cohesion,
          "...with a higher bar when different people look alike")
    tight = pl.Cluster([0, 1], cohesion=unalike.pair_create_cohesion + 0.01, quality=0.8)
    loose = pl.Cluster([0, 1], cohesion=unalike.pair_create_cohesion - 0.05, quality=0.8)
    check(pl.should_auto_create(tight, unalike) and not pl.should_auto_create(loose, unalike), "pair rule")
    check(not pl.should_auto_create(tight, pl.params_for("balanced")), "the presets keep their behaviour")


@test
def test_brothers_seen_together_raise_the_merge_bar_for_the_whole_library():
    rng = np.random.default_rng(11)
    u = _unit(rng)
    v = pl.normalize_rows(u + 0.9 * _unit(rng))       # a look-alike: alike, but not the same person
    e = np.vstack([_faces_near(u, 6, rng, 0.5), _faces_near(v, 6, rng, 0.5)])
    models = pl.build_person_models(e, [1] * 6 + [2] * 6, [0.8] * 12)
    score = pl.person_pair_score(models[1], models[2])
    floor = 0.28
    check(pl.people_merge_threshold(models, floor) == floor, "two people alone teach nothing")
    check(pl.people_merge_threshold(models, floor, [(1, 2)]) >= score + 0.0499, "seen together -> bar above them")


@test
def test_a_merge_needs_both_sides_to_be_each_others_best_match():
    rng = np.random.default_rng(13)
    u = _unit(rng)
    halves = np.vstack([_faces_near(u, 6, rng), _faces_near(u, 6, rng)])
    relative = _faces_near(pl.normalize_rows(u + 0.8 * _unit(rng)), 6, rng)
    models = pl.build_person_models(np.vstack([halves, relative]), [1] * 6 + [2] * 6 + [3] * 6, [0.8] * 18)
    merges = pl.auto_merge_people(models, {2, 3}, 0.05)
    check([(a, b) for a, b, _ in merges] == [(2, 1)], f"the half joins, the relative does not: {merges}")


@test
def test_auto_uses_same_frame_faces_of_the_request():
    rng = np.random.default_rng(5)
    u = _unit(rng)
    # brothers: two faces per photo, very alike, never the same person
    pend = []
    for k in range(12):
        a, b = _faces_near(u, 2, rng, noise=0.8)
        pend += [gc.PendingFace(2 * k, a, 0.8, f"m{k}:"), gc.PendingFace(2 * k + 1, b, 0.8, f"m{k}:")]
    snap = gc.Snapshot(pending=pend)
    negs = gc.negative_similarities(snap, pl.normalize_rows(np.stack([p.embedding for p in pend])),
                                    [p.frame_key for p in pend])
    check(len(negs) == 12, f"one pair per photo: {len(negs)}")
    check(pl.lookalike_risk(negs) > pl.AUTO_DEFAULT_RISK, f"look-alikes raise the risk: {pl.lookalike_risk(negs)}")
    req = json.loads(json.dumps({"mode": "apply", "stages": ["match", "cluster", "people"], "strictness": "auto",
                                 "models": [], "pending": [], "distinct_pairs": [], "bodies": [],
                                 "provisional_person_ids": [3, 4]}))
    snap, *_ = gc.snapshot_from_request(req)
    check(snap.provisional_person_ids == {3, 4}, "provisional ids are read")
    check(gc.plan_request(req)["merges"] == [], "an empty library answers an empty list")


@test
def test_adaptive_faces_with_equal_scores_need_evidence_proportional_to_quality():
    for profile, dim, params in (("auto", 512, pl.auto_params()),
                                 ("character", 768, pl.character_auto_params([]))):
        known, other = np.eye(2, dim, dtype=np.float32)
        score = params.match_auto + 0.025
        face = score * known + np.sqrt(1.0 - score * score) * other
        snapshot = gc.Snapshot(
            models={1: pl.PersonModel(1, known, known[None, :], 1)},
            pending=[gc.PendingFace(1, face, 0.95), gc.PendingFace(2, face, 0.25)],
        )
        plan = gc.plan(snapshot, "review", ["match"], profile)
        check({a.face_id: a.decision for a in plan.assignments} == {1: "auto", 2: "suggest"},
              f"{profile}: reduce confidence when only the detection quality drops")


@test
def test_an_ambiguous_candidate_does_not_get_assigned_or_spawn_a_duplicate():
    face, offset = np.eye(2, 512, dtype=np.float32)
    a = pl.normalize_rows(face + 0.4 * offset)
    b = pl.normalize_rows(face - 0.4 * offset)
    snapshot = gc.Snapshot(
        models={1: pl.PersonModel(1, a, a[None, :], 1),
                2: pl.PersonModel(2, b, b[None, :], 1)},
        pending=[gc.PendingFace(i, face, .9, f"photo-{i}") for i in range(3)],
        link_alike_people=True,
    )
    plan = gc.plan(snapshot, "apply", ["match", "cluster"], "auto")
    check(not plan.assignments and len(plan.groups) == 1 and not plan.groups[0].auto_create,
          f"nearly tied identities cannot be bypassed by a fresh group: {plan}")


@test
def test_a_good_cluster_average_cannot_auto_create_with_a_weak_member():
    face, offset = np.eye(2, 512, dtype=np.float32)
    outsider = pl.normalize_rows(0.35 * face + np.sqrt(1 - .35 ** 2) * offset)
    snapshot = gc.Snapshot(pending=[gc.PendingFace(i, v, .9, f"photo-{i}")
                                    for i, v in enumerate([face, face, face, outsider])])
    plan = gc.plan(snapshot, "apply", ["cluster"], "auto")
    check(len(plan.groups) == 1 and len(plan.groups[0].face_ids) == 4 and not plan.groups[0].auto_create,
          f"the weakest face needs its own support: {plan}")


@test
def test_adaptive_weak_face_body_links_use_the_body_detection_score():
    known, other = np.eye(2, 512, dtype=np.float32)
    score = pl.auto_params().match_auto + 0.04
    weak = score * known + np.sqrt(1.0 - score * score) * other
    snapshot = gc.Snapshot(
        models={1: pl.PersonModel(1, known, known[None, :], 1)},
        bodies=[gc.BodyInput(1, media_id=1, weak_face_embedding=weak, detection_score=0.95),
                gc.BodyInput(2, media_id=2, weak_face_embedding=weak, detection_score=0.20)],
    )
    plan = gc.plan(snapshot, "apply", ["bodies"], pl.AUTO)
    check({b.body_id: b.decision for b in plan.body_links} == {1: "auto", 2: "suggest"},
          "equal weak-face similarities can warrant different decisions")


@test
def test_grouping_core_imports_no_database():
    import ast
    tree = ast.parse((HERE / "grouping_core.py").read_text(encoding="utf-8"))
    modules = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            modules.update(a.name.split(".")[0] for a in node.names)
        elif isinstance(node, ast.ImportFrom) and node.module:
            modules.add(node.module.split(".")[0])
    check("database" not in modules and "gallery_grouping" not in modules, f"imports: {sorted(modules)}")


# ---------------------------------------------------------------------------
# Phase 1: sub-prototypes, graph clustering, purity split, dual-v2 & AGGP binary
# ---------------------------------------------------------------------------

def _encode_aggp_v1(req: Dict) -> bytes:
    import struct
    v1_vecs: List[np.ndarray] = []
    v2_vecs: List[np.ndarray] = []

    def add_v1(b64_str: str) -> int:
        v1_vecs.append(np.frombuffer(base64.b64decode(b64_str), dtype="<f4").astype(np.float32))
        return len(v1_vecs) - 1

    def add_v2(b64_str: str) -> int:
        v2_vecs.append(np.frombuffer(base64.b64decode(b64_str), dtype="<f4").astype(np.float32))
        return len(v2_vecs) - 1

    models_meta = []
    for m in req["models"]:
        proto_idx = add_v1(m["proto"])
        member_start = len(v1_vecs)
        for mem in m["members"]:
            add_v1(mem)
        entry = {
            "pid": m["pid"],
            "count": m["count"],
            "proto_idx": proto_idx,
            "member_start": member_start,
            "member_len": len(m["members"]),
        }
        if m.get("proto_v2") is not None:
            entry["proto_v2_idx"] = add_v2(m["proto_v2"])
        if m.get("members_v2"):
            v2_start = len(v2_vecs)
            for mem2 in m["members_v2"]:
                add_v2(mem2)
            entry["member_v2_start"] = v2_start
            entry["member_v2_len"] = len(m["members_v2"])
        models_meta.append(entry)

    pending_meta = []
    for f in req["pending"]:
        entry = {
            "id": f["id"],
            "quality": f["quality"],
            "frame_key": f["frame_key"],
            "rejected_person_ids": f.get("rejected_person_ids", []),
            "emb_idx": add_v1(f["embedding"]),
        }
        if f.get("embedding_v2") is not None:
            entry["emb_v2_idx"] = add_v2(f["embedding_v2"])
        pending_meta.append(entry)

    bodies_meta = []
    for b in req["bodies"]:
        entry = dict(b)
        wf = entry.pop("weak_face_embedding", None)
        if wf is not None:
            entry["weak_face_idx"] = add_v1(wf)
        bodies_meta.append(entry)

    vec_dim = len(v1_vecs[0]) if v1_vecs else (768 if req["strictness"] == "character" else 512)
    vec_v2_dim = len(v2_vecs[0]) if v2_vecs else 0
    meta = {
        "mode": req["mode"],
        "stages": req["stages"],
        "strictness": req["strictness"],
        "models": models_meta,
        "pending": pending_meta,
        "dismissed_face_ids": req.get("dismissed_face_ids", []),
        "distinct_pairs": req["distinct_pairs"],
        "bodies": bodies_meta,
        "max_suggestions_per_person": req.get("max_suggestions_per_person", 60),
        "vec_dim": vec_dim,
        "vec_count": len(v1_vecs),
        "vec_v2_dim": vec_v2_dim,
        "vec_v2_count": len(v2_vecs),
    }
    if "algorithm" in req:
        meta["algorithm"] = req["algorithm"]
    if req.get("link_alike_people"):
        meta["link_alike_people"] = True
    if req.get("provisional_person_ids"):
        meta["provisional_person_ids"] = req["provisional_person_ids"]

    meta_bytes = json.dumps(meta, separators=(",", ":")).encode("utf-8")
    header = b"AGGP" + struct.pack("<HI", 1, len(meta_bytes))
    payload_v1 = np.stack(v1_vecs).astype("<f2").tobytes() if v1_vecs else b""
    payload_v2 = np.stack(v2_vecs).astype("<f2").tobytes() if v2_vecs else b""
    return header + meta_bytes + payload_v1 + payload_v2


@test
def test_build_sub_prototypes_is_deterministic_and_captures_multiple_poses():
    rng = np.random.default_rng(77)
    check(pl.build_sub_prototypes(_faces_near(_unit(rng), 5, rng)) is None, "<6 members returns None")
    pose_a = _unit(rng)
    pose_b = _unit(rng)
    pose_c = _unit(rng)
    members = np.vstack([
        _faces_near(pose_a, 12, rng, noise=0.15),
        _faces_near(pose_b, 12, rng, noise=0.15),
        _faces_near(pose_c, 12, rng, noise=0.15),
    ])
    quals = [0.95] * 12 + [0.85] * 12 + [0.75] * 12
    s1 = pl.build_sub_prototypes(members, quals, max_k=6)
    s2 = pl.build_sub_prototypes(members, quals, max_k=6)
    check(s1 is not None and len(s1) == 3, f"unexpected sub_protos shape: {None if s1 is None else s1.shape}")
    check(np.allclose(s1, s2), "build_sub_prototypes must be deterministic")
    norms = np.linalg.norm(s1, axis=1)
    check(np.allclose(norms, 1.0, atol=1e-5), f"sub_protos must be unit length: {norms}")
    # Each pose center should have a close sub-prototype
    for pose in (pose_a, pose_b, pose_c):
        best = float((s1 @ pose).max())
        check(best > 0.85, f"pose center not captured by sub_protos: {best}")


@test
def test_graph_cluster_faces_joins_multi_angle_chain_and_blocks_single_blurry_bridge():
    rng = np.random.default_rng(91)
    params = pl.params_for("balanced")  # edge_floor = 0.30
    basis = np.eye(4, 512, dtype=np.float32)

    # Multi-angle chain of one person:
    # A = basis[0], B = 0.65*A + 0.76*basis[1] (sim(A,B)=0.65),
    # C = 0.65*B_unit + 0.76*basis[2] (sim(B,C)=0.65, sim(A,C)=0.4225 -> let's make A-C < 0.25!)
    # Use angle 55 deg per hop: cos(55)=0.5736, cos(110)=-0.342 < 0.30!
    a = basis[0]
    b = pl.normalize_rows(0.57 * basis[0] + np.sqrt(1 - 0.57 ** 2) * basis[1])
    c = pl.normalize_rows(-0.30 * basis[0] + 0.775 * basis[1] + 0.556 * basis[2])
    # Verify chain similarities: A.B=0.57 >= 0.30, B.C = -0.30*0.57 + 0.775*sqrt(1-0.57^2) = 0.466 >= 0.30, A.C=-0.30 < 0.30
    check(float(a @ b) > 0.50 and float(b @ c) > 0.40 and float(a @ c) < 0.0, "chain geometry sanity")
    chain_vecs = np.vstack([
        _faces_near(a, 5, rng, noise=0.12),
        _faces_near(b, 5, rng, noise=0.12),
        _faces_near(c, 5, rng, noise=0.12),
    ])
    chain_clusters = pl.graph_cluster_faces(chain_vecs, [0.85] * len(chain_vecs), params)
    check(len(chain_clusters) == 1 and len(chain_clusters[0].indices) == 15,
          f"multi-angle chain must join into 1 cluster: {[len(cl.indices) for cl in chain_clusters]}")

    # Two distinct people (orthogonal cores) connected by a single weak bridge (sim = 0.35, no shared neighbors)
    p1 = basis[0]
    p2 = basis[3]
    group1 = np.vstack([p1[None, :] for _ in range(4)] +
                       [pl.normalize_rows(0.95 * p1 + 0.312 * p2)[None, :]])
    group2 = np.vstack([p2[None, :] for _ in range(4)] +
                       [pl.normalize_rows(0.95 * p2 + 0.312 * p1)[None, :]])
    # Cross similarity between group1[-1] and group2[-1] is 2*0.95*0.312 = 0.5928! Wait: keep it ~0.35:
    # Make bridge vectors 0.98 * p1 + 0.199 * p2 and 0.98 * p2 + 0.199 * p1 -> cross = 2*0.98*0.199 = 0.390,
    # Wait: cross between 0.98*p1+0.199*p2 and p2 is 0.199 < 0.30, so only the bridge pair exceeds 0.30 (with 0 shared neighbors)!
    bridge1 = pl.normalize_rows(0.98 * p1 + 0.199 * p2)
    bridge2 = pl.normalize_rows(0.98 * p2 + 0.199 * p1)
    # sim(bridge1, bridge2) = 0.39 >= 0.30, sim(bridge1, p1) = 0.98 >= 0.30, sim(bridge1, p2) = 0.199 < 0.30
    two_people = np.vstack([_faces_near(p1, 4, rng, noise=0.08), bridge1[None, :],
                            _faces_near(p2, 4, rng, noise=0.08), bridge2[None, :]])
    split = pl.graph_cluster_faces(two_people, [0.85] * 10, params)
    check(len(split) == 2 and sorted(len(cl.indices) for cl in split) == [5, 5],
          f"single weak bridge must NOT merge two distinct people: {[cl.indices for cl in split]}")
    for cl in split:
        truth = {0 if i < 5 else 1 for i in cl.indices}
        check(len(truth) == 1, f"cluster mixed two people across weak bridge: {cl.indices}")


@test
def test_graph_cluster_faces_respects_frames_and_two_photo_people():
    rng = np.random.default_rng(55)
    params = pl.auto_params()
    # Two people in a shared video stay separated
    pending, truth = _two_people_in_one_video(30, rng)
    e = np.stack([f.embedding for f in pending])
    q = [f.quality for f in pending]
    keys = [f.frame_key for f in pending]
    clusters = pl.graph_cluster_faces(e, q, params, keys, adaptive=True)
    check(len(clusters) == 2 and sum(len(c.indices) for c in clusters) == len(pending),
          f"expected 2 video clusters, got {[len(c.indices) for c in clusters]}")
    check(all(len({truth[i] for i in c.indices}) == 1 for c in clusters), "video clusters mixed people")

    # Genuine 2-photo cohesive person
    u = _unit(rng)
    pair = np.vstack([u[None, :], pl.normalize_rows(0.85 * u + 0.526 * _unit(rng))[None, :]])
    pair_clusters = pl.graph_cluster_faces(pair, [0.9, 0.9], params, ["p1:", "p2:"])
    check(len(pair_clusters) == 1 and len(pair_clusters[0].indices) == 2,
          f"2-photo cohesive person should form a cluster: {pair_clusters}")
    check(pl.should_auto_create(pair_clusters[0], params, adaptive=True), "2-photo cohesive person auto-creates")


@test
def test_split_contaminated_person_separates_core_intruders_and_outliers():
    rng = np.random.default_rng(64)
    alice = _unit(rng)
    bob = _unit(rng)
    carol = _unit(rng)
    # 6 Alice faces (0..5), 3 Bob faces (6..8, coherent intruder group), 1 Carol outlier (9)
    embs = np.vstack([
        _faces_near(alice, 6, rng, noise=0.15),
        _faces_near(bob, 3, rng, noise=0.15),
        carol[None, :],
    ])
    quals = [0.9] * 6 + [0.85] * 3 + [0.7]
    # Confirmed Alice at index 0
    res = pl.split_contaminated_person(embs, quals, confirmed_indices=[0], min_intruder_size=2)
    check(res["core_indices"] == [0, 1, 2, 3, 4, 5], f"wrong core: {res}")
    check(len(res["intruder_groups"]) == 1 and res["intruder_groups"][0]["indices"] == [6, 7, 8],
          f"wrong intruders: {res}")
    check(res["outlier_indices"] == [9], f"wrong outliers: {res}")

    # Without confirmed_indices: largest quality-weighted community (Alice) is core
    res_unconf = pl.split_contaminated_person(embs, quals, confirmed_indices=[], min_intruder_size=2)
    check(res_unconf["core_indices"] == [0, 1, 2, 3, 4, 5], f"unconfirmed core mismatch: {res_unconf}")
    check(res_unconf["outlier_indices"] == [9], f"unconfirmed outliers mismatch: {res_unconf}")


@test
def test_dual_embedding_identity_scores_and_match_veto():
    rng = np.random.default_rng(33)
    p1 = _unit(rng)
    p1_v2 = _unit(rng)
    other_v2 = _unit(rng)
    model = pl.PersonModel(
        pid=1,
        proto=p1,
        members=p1[None, :],
        count=1,
        proto_v2=p1_v2,
        members_v2=p1_v2[None, :],
    )
    params = pl.params_for("balanced")
    # Face 0: agrees in both v1 and v2 -> auto
    # Face 1: agrees in v1 (0.95) but disagrees in v2 (0.05 < suggest 0.25) -> vetoed (demoted from auto)
    # Face 2: agrees in v1 (0.95) and missing v2 (all zeros) -> falls back cleanly to v1 -> auto
    q_v1 = np.vstack([p1, p1, p1])
    q_v2 = np.vstack([p1_v2, other_v2, np.zeros(512, dtype=np.float32)])
    pids, scores, veto = pl.identity_scores_dual(q_v1, {1: model}, embeddings_v2=q_v2, suggest_bar=params.suggest)
    check(pids == [1], f"pids: {pids}")
    check(bool(veto[0, 0]) is False and bool(veto[1, 0]) is True and bool(veto[2, 0]) is False,
          f"veto mask mismatch: {veto.tolist()}")
    matches = pl.match_faces(q_v1, {1: model}, params, embeddings_v2=q_v2)
    check(matches[0].decision == "auto", f"agreeing dual should be auto: {matches[0]}")
    check(matches[1].decision != "auto", f"disagreeing v2 must veto auto: {matches[1]}")
    check(matches[2].decision == "auto", f"missing v2 row must fall back to v1 auto: {matches[2]}")


@test
def test_binary_f16_aggp_round_trip_and_malformed_rejection():
    for name in GOLDEN:
        req = read_fixture(f"GroupingPlanRequest.{name}")
        raw = _encode_aggp_v1(req)
        meta, vecs, vecs_v2 = gc.decode_binary_plan_request(raw)
        check(meta["mode"] == req["mode"] and len(vecs_v2) == 0, "decoded header mismatch")
        bin_plan = gc.plan_binary_request(raw)
        json_plan = gc.plan_request(req)
        # f16 quantization can shift 3-decimal rounded scores by <= 0.002 on rare borders, decisions match
        check(bin_plan["mode"] == json_plan["mode"], "mode mismatch")
        check([(a["face_id"], a["person_id"], a["decision"]) for a in bin_plan["assignments"]]
              == [(a["face_id"], a["person_id"], a["decision"]) for a in json_plan["assignments"]],
              f"{name}: binary vs json assignments differ")
        check([g["face_ids"] for g in bin_plan["groups"]] == [g["face_ids"] for g in json_plan["groups"]],
              f"{name}: binary vs json groups differ")

    # Also test graph_v2 + v2 vectors through binary path
    req_v2 = copy.deepcopy(read_fixture("GroupingPlanRequest.apply_basic"))
    req_v2["algorithm"] = "graph_v2"
    vec = _unit(np.random.default_rng(12))
    req_v2["models"][0]["proto_v2"] = b64(vec)
    req_v2["models"][0]["members_v2"] = [b64(vec)]
    req_v2["pending"][0]["embedding_v2"] = b64(vec)
    raw_v2 = _encode_aggp_v1(req_v2)
    out_v2 = gc.plan_binary_request(raw_v2)
    check(out_v2["mode"] == "apply", "graph_v2 binary plan succeeds")

    # Malformed binary payloads raise GroupingRequestError
    good_raw = _encode_aggp_v1(read_fixture("GroupingPlanRequest.apply_basic"))
    for bad, msg in (
        (b"NOPE" + good_raw[4:], "magic"),
        (b"AGGP\x02\x00\x02\x00{}", "version"),
        (good_raw[:-4], "size"),
        (b"short", "short"),
    ):
        try:
            gc.plan_binary_request(bad)
            raise AssertionError(f"should have failed ({msg})")
        except gc.GroupingRequestError:
            pass


@test
def test_person_pair_score_uses_dual_consensus_and_veto():
    e0, e1, e2 = np.eye(3, 512, dtype=np.float32)
    # Pair with moderate v1 (~0.40) and strong v2 (~0.90) -> boosted dual consensus
    v1_b = pl.normalize_rows(0.40 * e0 + np.sqrt(1 - 0.40 ** 2) * e1)
    v2_b = pl.normalize_rows(0.90 * e0 + np.sqrt(1 - 0.90 ** 2) * e2)
    a = pl.PersonModel(1, e0, np.repeat(e0[None, :], 4, axis=0), 4,
                       proto_v2=e0, members_v2=np.repeat(e0[None, :], 4, axis=0))
    b_agree = pl.PersonModel(2, v1_b, np.repeat(v1_b[None, :], 4, axis=0), 4,
                             proto_v2=v2_b, members_v2=np.repeat(v2_b[None, :], 4, axis=0))
    s_agree = pl.person_pair_score(a, b_agree)
    check(abs(s_agree - (0.45 * 0.40 + 0.55 * 0.90)) < 1e-3, f"expected dual blend, got {s_agree}")

    # Pair with strong v1 (1.0) and disagreeing v2 (0.0 < 0.25) -> vetoed to min(s1, s2)
    b_veto = pl.PersonModel(3, e0, np.repeat(e0[None, :], 4, axis=0), 4,
                            proto_v2=e2, members_v2=np.repeat(e2[None, :], 4, axis=0))
    s_veto = pl.person_pair_score(a, b_veto)
    check(s_veto < 0.05, f"disagreeing v2 must veto pair score, got {s_veto}")

    # Missing v2 on one side falls back cleanly to v1
    b_v1_only = pl.PersonModel(4, v1_b, np.repeat(v1_b[None, :], 4, axis=0), 4)
    s_fallback = pl.person_pair_score(a, b_v1_only)
    check(abs(s_fallback - 0.40) < 1e-3, f"expected v1 fallback 0.40, got {s_fallback}")


@test
def test_suggest_merges_uses_dual_glintr100_prefilter_and_veto():
    e0, e1, e2 = np.eye(3, 512, dtype=np.float32)
    params = pl.params_for("balanced")
    # v1=0.28 is below old prefilter (merge_suggest - 0.15 = 0.30), above veto (0.25); v2=0.92 boosts dual to 0.632
    v1_b = pl.normalize_rows(0.28 * e0 + np.sqrt(1 - 0.28 ** 2) * e1)
    v2_b = pl.normalize_rows(0.92 * e0 + np.sqrt(1 - 0.92 ** 2) * e2)
    a = pl.PersonModel(1, e0, np.repeat(e0[None, :], 5, axis=0), 5,
                       proto_v2=e0, members_v2=np.repeat(e0[None, :], 5, axis=0))
    b = pl.PersonModel(2, v1_b, np.repeat(v1_b[None, :], 5, axis=0), 5,
                       proto_v2=v2_b, members_v2=np.repeat(v2_b[None, :], 5, axis=0))
    c_veto = pl.PersonModel(3, e0, np.repeat(e0[None, :], 5, axis=0), 5,
                            proto_v2=e2, members_v2=np.repeat(e2[None, :], 5, axis=0))
    sug = pl.suggest_merges({1: a, 2: b, 3: c_veto}, params)
    pairs = [(x, y) for x, y, _ in sug]
    check((1, 2) in pairs, f"dual-boosted pair (1,2) must be suggested: {sug}")
    check((1, 3) not in pairs and (2, 3) not in pairs, f"v2-vetoed pair must not be suggested: {sug}")


@test
def test_auto_merge_people_robust_outlier_and_dual_veto():
    e0, e1, e2 = np.eye(3, 512, dtype=np.float32)
    params = pl.params_for("balanced")
    strong = pl.normalize_rows(0.90 * e0 + np.sqrt(1 - 0.90 ** 2) * e1)
    outlier = pl.normalize_rows(0.32 * e0 + np.sqrt(1 - 0.32 ** 2) * e1)

    target = pl.PersonModel(1, e0, np.repeat(e0[None, :], 6, axis=0), 6,
                            proto_v2=e0, members_v2=np.repeat(e0[None, :], 6, axis=0))

    # 6-member cluster with 5 strong faces + 1 profile outlier (0.32 >= suggest, < match_auto 0.45) -> merges
    big_members = np.vstack([np.repeat(strong[None, :], 5, axis=0), outlier[None, :]])
    big_proto = pl.normalize_rows(big_members.mean(axis=0))
    big = pl.PersonModel(2, big_proto, big_members, 6,
                         proto_v2=big_proto, members_v2=big_members)
    merges = pl.auto_merge_people({1: target, 2: big}, {2}, 0.45, params=params)
    check([(a, b) for a, b, _ in merges] == [(2, 1)], f"6-face cluster with 1 profile outlier must merge: {merges}")

    # 3-member cluster with 1 weak outlier stays strict -> does NOT auto-merge
    small_members = np.vstack([strong[None, :], strong[None, :], outlier[None, :]])
    small_proto = pl.normalize_rows(small_members.mean(axis=0))
    small = pl.PersonModel(3, small_proto, small_members, 3,
                           proto_v2=small_proto, members_v2=small_members)
    check(pl.auto_merge_people({1: target, 3: small}, {3}, 0.45, params=params) == [],
          "small <=3 cluster with weak member must remain strict")

    # 6-member cluster where v1 agrees strongly but v2 disagrees on half -> blocked by dual veto
    veto_v2 = np.vstack([np.repeat(e0[None, :], 2, axis=0), np.repeat(e2[None, :], 4, axis=0)])
    veto_proto_v2 = pl.normalize_rows(veto_v2.mean(axis=0))
    contaminated = pl.PersonModel(4, e0, np.repeat(e0[None, :], 6, axis=0), 6,
                                  proto_v2=veto_proto_v2, members_v2=veto_v2)
    check(pl.auto_merge_people({1: target, 4: contaminated}, {4}, 0.45, params=params) == [],
          "cluster with v2-vetoed members must NOT auto-merge")

    # Partial v2 backfill (len(members_v2) < len(members)): agrees -> merges; disagrees -> blocked
    partial_ok = pl.PersonModel(5, big_proto, big_members, 6,
                                proto_v2=e0, members_v2=np.repeat(e0[None, :], 4, axis=0))
    merges_ok = pl.auto_merge_people({1: target, 5: partial_ok}, {5}, 0.45, params=params)
    check([(a, b) for a, b, _ in merges_ok] == [(5, 1)], f"partial v2 agreement must merge: {merges_ok}")

    partial_bad = pl.PersonModel(6, big_proto, big_members, 6,
                                 proto_v2=e2, members_v2=np.repeat(e2[None, :], 4, axis=0))
    check(pl.auto_merge_people({1: target, 6: partial_bad}, {6}, 0.45, params=params) == [],
          "partial v2 disagreement must block auto-merge")


@test
def test_known_person_for_uses_dual_glintr100():
    e0, e1, e2 = np.eye(3, 512, dtype=np.float32)
    # Known person 1 at e0 in both v1 and v2
    known = pl.PersonModel(1, e0, np.repeat(e0[None, :], 6, axis=0), 6,
                           proto_v2=e0, members_v2=np.repeat(e0[None, :], 6, axis=0))
    # New cluster has moderate v1 (0.34) but very strong v2 (0.95) -> dual ~0.675 folds into person 1
    v1_c = pl.normalize_rows(0.34 * e0 + np.sqrt(1 - 0.34 ** 2) * e1)
    v2_c = pl.normalize_rows(0.95 * e0 + np.sqrt(1 - 0.95 ** 2) * e2)
    pending = [
        gc.PendingFace(10 + i, v1_c, 0.9, f"m{i}:", embedding_v2=v2_c)
        for i in range(4)
    ]
    out = gc.plan(gc.Snapshot(models={1: known}, pending=pending, link_alike_people=True, algorithm="graph_v2"),
                  "apply", ["cluster"], "balanced")
    check(not out.groups and sorted(a.face_id for a in out.assignments) == [10, 11, 12, 13],
          f"dual-supported group should fold into known person: {out}")

    # Same v1 strong (0.90) but v2 orthogonal (e2) -> must NOT fold into person 1
    v1_hi = pl.normalize_rows(0.90 * e0 + np.sqrt(1 - 0.90 ** 2) * e1)
    pending_veto = [
        gc.PendingFace(20 + i, v1_hi, 0.9, f"k{i}:", embedding_v2=e2)
        for i in range(4)
    ]
    out_veto = gc.plan(gc.Snapshot(models={1: known}, pending=pending_veto, link_alike_people=True,
                                   algorithm="graph_v2"),
                       "apply", ["cluster"], "balanced")
    check(not out_veto.assignments and len(out_veto.groups) == 1,
          f"v2-vetoed group must NOT fold into known person: {out_veto}")


@test
def test_verified_person_skips_diversity_penalty_and_builds_richer_sub_protos():
    e0, e1, e2 = np.eye(3, 512, dtype=np.float32)
    params = pl.auto_params()
    # Wide pose spread: half at e0 + 0.75*e1, half at e0 - 0.75*e1 so median(members @ proto) is low (~0.80)
    a = pl.normalize_rows(e0 + 0.75 * e1)
    b = pl.normalize_rows(e0 - 0.75 * e1)
    members = np.vstack([np.repeat(a[None, :], 4, axis=0), np.repeat(b[None, :], 4, axis=0)])
    proto = pl.normalize_rows(members.mean(axis=0))
    # Construct a query whose score sits right above params.match_auto, but below params.match_auto + identity_penalty
    # identity_penalty for unverified ~= 0.04 * (1 - 0.80) = 0.008; query near proto + e2
    unverified = pl.PersonModel(1, proto, members, len(members), verified=False)
    verified = pl.PersonModel(1, proto, members, len(members), verified=True)
    # Find alpha where score is just above match_auto (+0.003) so unverified penalty pushes it to suggest, verified stays auto
    target = params.match_auto + 0.003
    # For q = alpha * proto + sqrt(1-alpha^2) * e2, proto_sim = alpha, top_mean = alpha * 0.8 -> score = 0.9 * alpha
    alpha = min(0.99, target / 0.90)
    query = pl.normalize_rows(alpha * proto + np.sqrt(1.0 - alpha ** 2) * e2)
    m_unv = pl.match_faces(query[None, :], {1: unverified}, params, adaptive_qualities=[0.95])[0]
    m_ver = pl.match_faces(query[None, :], {1: verified}, params, adaptive_qualities=[0.95])[0]
    check(m_unv.decision == "suggest" and m_ver.decision == "auto",
          f"verified model must skip diversity penalty: unv={m_unv}, ver={m_ver}")
    # JSON request round-trip of verified flag
    req = {
        "mode": "apply", "stages": ["match"], "strictness": "auto", "algorithm": "graph_v2",
        "models": [{
            "pid": 7, "proto": b64(proto), "members": [b64(r) for r in members],
            "count": len(members), "verified": True,
        }],
        "pending": [], "distinct_pairs": [], "bodies": [],
    }
    snap, *_ = gc.snapshot_from_request(req)
    check(snap.models[7].verified is True, "verified flag must be parsed from JSON request")


@test
def test_graph_v2_assigns_all_mirror_and_collage_faces_while_separating_distinct_people():
    rng = np.random.default_rng(123)
    alice_v1, alice_v2 = _unit(rng), _unit(rng)
    bob_v1, bob_v2 = _unit(rng), _unit(rng)
    # Look-alike brother in same photo (~0.45 similarity to Alice, NOT same person)
    sib_v1 = _with_cosine(alice_v1, rng, 0.45)
    sib_v2 = _with_cosine(alice_v2, rng, 0.42)

    alice_model = pl.PersonModel(
        1, alice_v1, np.repeat(alice_v1[None, :], 6, axis=0), 6,
        proto_v2=alice_v2, members_v2=np.repeat(alice_v2[None, :], 6, axis=0), verified=True,
    )
    bob_model = pl.PersonModel(
        2, bob_v1, np.repeat(bob_v1[None, :], 6, axis=0), 6,
        proto_v2=bob_v2, members_v2=np.repeat(bob_v2[None, :], 6, axis=0), verified=True,
    )

    # 1. Known person in a 4-panel collage + a mirror selfie with a sibling in another photo
    pending = [
        # 4-panel collage of Alice (all 4 share frame "collage:")
        gc.PendingFace(10 + k, _with_cosine(alice_v1, rng, 0.88), 0.9, "collage:",
                       embedding_v2=_with_cosine(alice_v2, rng, 0.90))
        for k in range(4)
    ] + [
        # Mirror selfie of Alice (2 faces in "mirror:")
        gc.PendingFace(20, _with_cosine(alice_v1, rng, 0.86), 0.9, "mirror:",
                       embedding_v2=_with_cosine(alice_v2, rng, 0.88)),
        gc.PendingFace(21, _with_cosine(alice_v1, rng, 0.85), 0.9, "mirror:",
                       embedding_v2=_with_cosine(alice_v2, rng, 0.87)),
        # Group photo: Alice + look-alike sibling (must NOT both assign to Alice!)
        gc.PendingFace(30, _with_cosine(alice_v1, rng, 0.90), 0.9, "group:",
                       embedding_v2=_with_cosine(alice_v2, rng, 0.92)),
        gc.PendingFace(31, sib_v1, 0.9, "group:", embedding_v2=sib_v2),
    ]
    out = gc.plan(
        gc.Snapshot(models={1: alice_model, 2: bob_model}, pending=pending, algorithm="graph_v2"),
        "apply", ["match"], "auto",
    )
    assigned_alice = sorted(a.face_id for a in out.assignments if a.person_id == 1 and a.decision == "auto")
    check(assigned_alice == [10, 11, 12, 13, 20, 21, 30],
          f"all 4 collage panels + both mirror faces + group Alice must assign, sibling 31 must not: {out.assignments}")

    # 2. Brand-new person seen in a 4-panel collage + 2 regular photos -> ONE cluster containing all 6 faces
    carol_v1, carol_v2 = _unit(rng), _unit(rng)
    new_pending = [
        gc.PendingFace(100 + k, _with_cosine(carol_v1, rng, 0.88), 0.9, "c_collage:",
                       embedding_v2=_with_cosine(carol_v2, rng, 0.90))
        for k in range(4)
    ] + [
        gc.PendingFace(110, _with_cosine(carol_v1, rng, 0.87), 0.9, "c_solo1:",
                       embedding_v2=_with_cosine(carol_v2, rng, 0.89)),
        gc.PendingFace(111, _with_cosine(carol_v1, rng, 0.86), 0.9, "c_solo2:",
                       embedding_v2=_with_cosine(carol_v2, rng, 0.88)),
    ]
    out_cluster = gc.plan(
        gc.Snapshot(pending=new_pending, algorithm="graph_v2"),
        "apply", ["cluster"], "auto",
    )
    check(len(out_cluster.groups) == 1 and sorted(out_cluster.groups[0].face_ids) == [100, 101, 102, 103, 110, 111],
          f"all 4 collage panels + solo faces should form 1 cluster: {out_cluster.groups}")

    # 3. Mirror/collage pairs must NOT poison negative_similarities in graph_v2 mode
    e_new = pl.normalize_rows(np.stack([p.embedding for p in new_pending]))
    e2_new = pl.normalize_rows(np.stack([p.embedding_v2 for p in new_pending]))
    negs = gc.negative_similarities(
        gc.Snapshot(pending=new_pending), e_new, [p.frame_key for p in new_pending],
        e_v2=e2_new, allow_same_frame_repeats=True,
    )
    check(negs == [], f"same-person collage pairs must not be treated as negatives: {negs}")


def main(argv):
    pattern = argv[0] if argv else ""
    selected = [t for t in _TESTS if pattern in t.__name__]
    if not selected:
        print(f"No test matches '{pattern}'.\nKnown: " + ", ".join(t.__name__ for t in _TESTS))
        return 1
    failed = 0
    for t in selected:
        try:
            t()
            print(f"[PASS] {t.__name__}")
        except Exception as e:  # noqa: BLE001
            failed += 1
            print(f"[FAIL] {t.__name__}: {e}")
            traceback.print_exc()
    print(f"\n{len(selected) - failed}/{len(selected)} passed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
