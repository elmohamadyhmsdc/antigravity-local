"""
Pose rules and descriptor in Python - the SAME rules as mobile/lib/domain/pose/{pose_geometry,pose_rules,
pose_descriptor}.dart (roadmap sections 2 and 3), used only by the Phase 0 evaluation (`eval_pose_filters.py`).
Parity is held by the shared golden cases in mobile_api/contract/fixtures/pose/cases.json, checked by
`test_pose_filters.py` here and by `mobile/test/domain/pose_cases_test.dart` on the phone.

Pure numpy; no models, files or database.
"""

import json
import math
from typing import Dict, List, Optional, Set, Tuple

import numpy as np

KPT_VISIBLE = 0.3
MIRROR = [0, 2, 1, 4, 3, 6, 5, 8, 7, 10, 9, 12, 11, 14, 13, 16, 15]
MIN_SHARED = 8
DEFAULT_SIGMA = 0.22
L_EYE, R_EYE, L_EAR, R_EAR = 1, 2, 3, 4
L_SH, R_SH, L_EL, R_EL, L_WR, R_WR = 5, 6, 7, 8, 9, 10
L_HIP, R_HIP, L_KN, R_KN, L_AN, R_AN = 11, 12, 13, 14, 15, 16
LEGS = ((L_HIP, L_KN, L_AN), (R_HIP, R_KN, R_AN))


class Pose:
    """`points`: 17 x [x, y, score] in IMAGE PIXELS (kpts are normalised by width and height separately
    on the phone: denormalise first, see `from_normalised`)."""

    def __init__(
        self,
        points,
        extent: Optional[str] = None,
        face_yaw: Optional[float] = None,
        face_pitch: Optional[float] = None,
    ):
        self.p = np.asarray(points, dtype=np.float64).reshape(17, 3)
        self.extent, self.face_yaw, self.face_pitch = extent, face_yaw, face_pitch

    @classmethod
    def from_normalised(
        cls, kpts_json, width, height, extent=None, face_yaw=None, face_pitch=None
    ) -> Optional["Pose"]:
        if not kpts_json or not width or not height:
            return None
        try:
            raw = np.asarray(json.loads(kpts_json) if isinstance(kpts_json, str) else kpts_json, dtype=np.float64)
        except ValueError:
            return None
        if raw.shape != (17, 3):
            return None
        raw[:, 0] *= width
        raw[:, 1] *= height
        return cls(raw, extent, face_yaw, face_pitch)

    def has(self, ids) -> bool:
        return all(np.isfinite(self.p[i]).all() and self.p[i, 2] >= KPT_VISIBLE for i in ids)

    def xy(self, i):
        return self.p[i, :2]

    @property
    def visible_count(self) -> int:
        return int((self.p[:, 2] >= KPT_VISIBLE).sum())

    def mid(self, a, b):
        return (self.xy(a) + self.xy(b)) / 2

    @property
    def has_shoulders(self):
        return self.has((L_SH, R_SH))

    @property
    def has_hips(self):
        return self.has((L_HIP, R_HIP))

    @property
    def torso(self) -> Optional[float]:
        if not (self.has_shoulders and self.has_hips):
            return None
        return float(np.linalg.norm(self.mid(L_SH, R_SH) - self.mid(L_HIP, R_HIP)))

    @property
    def shoulder_width(self) -> Optional[float]:
        return float(np.linalg.norm(self.xy(L_SH) - self.xy(R_SH))) if self.has_shoulders else None

    @property
    def hip_width(self) -> Optional[float]:
        return float(np.linalg.norm(self.xy(L_HIP) - self.xy(R_HIP))) if self.has_hips else None

    @property
    def leg_length(self) -> Optional[float]:
        total = 0.0
        count = 0
        for hip, knee, ankle in LEGS:
            if self.has((hip, knee, ankle)):
                total += _dist(self.xy(hip), self.xy(knee)) + _dist(self.xy(knee), self.xy(ankle))
                count += 1
        return None if count == 0 else total / count

    @property
    def spine_tilt(self) -> Optional[float]:
        if not (self.has_shoulders and self.has_hips):
            return None
        d = np.abs(self.mid(L_SH, R_SH) - self.mid(L_HIP, R_HIP))
        return math.degrees(math.atan2(d[0], d[1]))

    @property
    def legs_possible(self):
        return self.extent in ("full", "knee")

    @property
    def ankles_possible(self):
        return self.extent == "full"


def angle(a, b, c) -> float:
    v1, v2 = np.asarray(a) - np.asarray(b), np.asarray(c) - np.asarray(b)
    n = np.linalg.norm(v1) * np.linalg.norm(v2)
    if n == 0:
        return 0.0
    return math.degrees(math.acos(float(np.clip(v1 @ v2 / n, -1, 1))))


def _dist(a, b) -> float:
    return float(np.linalg.norm(np.asarray(a) - np.asarray(b)))


def _point_to_segment_dist(p, a, b) -> float:
    pa = np.asarray(p, dtype=np.float64)
    aa = np.asarray(a, dtype=np.float64)
    bb = np.asarray(b, dtype=np.float64)
    ab = bb - aa
    len2 = float(ab @ ab)
    if len2 == 0.0:
        return float(np.linalg.norm(pa - aa))
    t = max(0.0, min(1.0, float((pa - aa) @ ab) / len2))
    proj = aa + t * ab
    return float(np.linalg.norm(pa - proj))


def is_standing(p: Pose) -> bool:
    if not p.ankles_possible:
        return False
    tilt = p.spine_tilt
    if tilt is None or tilt >= 25:
        return False
    for hip, knee, ankle in LEGS:
        if not p.has((hip, knee, ankle)):
            return False
        h, k, a = p.xy(hip), p.xy(knee), p.xy(ankle)
        if angle(h, k, a) <= 155 or not (h[1] < k[1] < a[1]) or _dist(h, k) < 0.7 * _dist(k, a):
            return False
    return True


def is_sitting(p: Pose) -> bool:
    if not p.legs_possible:
        return False
    tilt, torso = p.spine_tilt, p.torso
    if tilt is None or torso is None or tilt >= 35:
        return False
    for hip, knee, ankle in LEGS:
        if not p.has((hip, knee, ankle)):
            continue
        h, k, a = p.xy(hip), p.xy(knee), p.xy(ankle)
        bend = angle(h, k, a)
        side = 70 <= bend <= 135 and abs(h[1] - k[1]) < 0.35 * torso
        frontal = _dist(h, k) < 0.6 * _dist(k, a) and k[1] > h[1]
        if side or frontal:
            return not is_standing(p)
    return False


def _standing_after_rotation(p: Pose) -> bool:
    for turn in (1.0, -1.0):
        pts = p.p.copy()
        pts[:, 0], pts[:, 1] = -turn * p.p[:, 1], turn * p.p[:, 0]
        if is_standing(Pose(pts, p.extent)):
            return True
    return False


def is_lying(p: Pose, guard_rotated_standing: bool = False) -> bool:
    tilt = p.spine_tilt
    if tilt is None or tilt <= 60:
        return False
    return not (guard_rotated_standing and _standing_after_rotation(p))


def _raised(p: Pose, torso: float) -> Tuple[Optional[bool], Optional[bool]]:
    def side(sh, wr):
        return None if not p.has((sh, wr)) else bool(p.xy(wr)[1] < p.xy(sh)[1] - 0.25 * torso)
    return side(L_SH, L_WR), side(R_SH, R_WR)


def _arms_spread(p: Pose, torso: float) -> bool:
    if not p.has((L_SH, R_SH, L_EL, R_EL, L_WR, R_WR)):
        return False
    for s, e, w in ((L_SH, L_EL, L_WR), (R_SH, R_EL, R_WR)):
        if abs(p.xy(w)[1] - p.xy(s)[1]) > 0.25 * torso or angle(p.xy(s), p.xy(e), p.xy(w)) <= 150:
            return False
    return _dist(p.xy(L_WR), p.xy(R_WR)) > 2.2 * p.shoulder_width


def _hands_on_hips(p: Pose, torso: float) -> bool:
    if not p.has((L_SH, R_SH, L_EL, R_EL, L_WR, R_WR, L_HIP, R_HIP)):
        return False
    top, bottom = p.mid(L_SH, R_SH), p.mid(L_HIP, R_HIP)
    d = bottom - top
    length = float(np.linalg.norm(d))

    def from_midline(q):
        return 0.0 if length == 0 else abs((q[0] - top[0]) * d[1] - (q[1] - top[1]) * d[0]) / length

    for s, e, w, h in ((L_SH, L_EL, L_WR, L_HIP), (R_SH, R_EL, R_WR, R_HIP)):
        if _dist(p.xy(w), p.xy(h)) > 0.3 * torso or angle(p.xy(s), p.xy(e), p.xy(w)) >= 120:
            return False
        if from_midline(p.xy(e)) <= from_midline(p.xy(s)):
            return False
    return True


def is_frontal(p: Pose) -> bool:
    torso, span = p.torso, p.shoulder_width
    if torso is None or span is None or span < 0.6 * torso:
        return False
    if p.face_yaw is not None:
        return abs(p.face_yaw) < 25
    return p.has((L_EYE, R_EYE, L_EAR, R_EAR))


def is_profile(p: Pose) -> bool:
    if p.face_yaw is not None and abs(p.face_yaw) > 60:
        return True
    torso, span = p.torso, p.shoulder_width
    if torso is None or span is None:
        return False
    ears = int(p.p[L_EAR, 2] >= KPT_VISIBLE) + int(p.p[R_EAR, 2] >= KPT_VISIBLE)
    return ears == 1 and span < 0.35 * torso


def is_back(p: Pose) -> bool:
    if p.face_yaw is not None or not p.has_shoulders:
        return False
    return all(p.p[i, 2] < 0.2 for i in (0, L_EYE, R_EYE))


TIER_A = ("lying", "standing", "sitting", "arms_up", "one_arm_up", "arms_spread", "hands_on_hips",
          "frontal", "profile", "back")


def tier_a_tags(p: Pose, guard_rotated_standing: bool = False) -> Set[str]:
    tags = set()
    if is_lying(p, guard_rotated_standing):
        tags.add("lying")
    if is_standing(p):
        tags.add("standing")
    if is_sitting(p):
        tags.add("sitting")
    if p.spine_tilt is not None and 25 <= p.spine_tilt <= 60:
        tags.add("bent")
    torso = p.torso
    if torso is not None:
        left, right = _raised(p, torso)
        if left is True and right is True:
            tags.add("arms_up")
        if (left is True and right is False) or (left is False and right is True):
            tags.add("one_arm_up")
        if _arms_spread(p, torso):
            tags.add("arms_spread")
        if _hands_on_hips(p, torso):
            tags.add("hands_on_hips")
    # Orientation to the camera is not asked of a body lying across the frame (decision: roadmap 3.4 is silent).
    tilt = p.spine_tilt
    if tilt is None or tilt <= 60:
        if is_frontal(p):
            tags.add("frontal")
        if is_profile(p):
            tags.add("profile")
        if is_back(p):
            tags.add("back")
    return tags


def _visible_knee_mid(p: Pose):
    l_vis = p.has((L_KN,))
    r_vis = p.has((R_KN,))
    if l_vis and r_vis:
        return p.mid(L_KN, R_KN)
    if l_vis:
        return p.xy(L_KN)
    if r_vis:
        return p.xy(R_KN)
    return None


def _any_knee_in_range(p: Pose, lo: float, hi: float) -> bool:
    for hip, knee, ankle in LEGS:
        if p.has((hip, knee, ankle)):
            a = angle(p.xy(hip), p.xy(knee), p.xy(ankle))
            if lo <= a <= hi:
                return True
    return False


def _legs_crossed(p: Pose, torso: Optional[float]) -> bool:
    if not p.legs_possible or not p.has_hips or torso is None or torso <= 0:
        return False
    hip_dx = float(p.xy(L_HIP)[0] - p.xy(R_HIP)[0])
    if abs(hip_dx) >= 0.15 * torso:
        if p.has((L_AN, R_AN)) and (p.xy(L_AN)[0] - p.xy(R_AN)[0]) * hip_dx < 0:
            return True
        if p.has((L_KN, R_KN)) and (p.xy(L_KN)[0] - p.xy(R_KN)[0]) * hip_dx < 0:
            return True
    if p.has((L_AN, R_KN)) and _dist(p.xy(L_AN), p.xy(R_KN)) < 0.35 * torso:
        return True
    if p.has((R_AN, L_KN)) and _dist(p.xy(R_AN), p.xy(L_KN)) < 0.35 * torso:
        return True
    return False


def _is_squatting(p: Pose, tilt: Optional[float], torso: Optional[float]) -> bool:
    if not p.legs_possible or tilt is None or tilt >= 45 or torso is None or torso <= 0 or not p.has_hips:
        return False
    if not p.has((L_KN, R_KN, L_AN, R_AN)):
        return False
    la = angle(p.xy(L_HIP), p.xy(L_KN), p.xy(L_AN))
    ra = angle(p.xy(R_HIP), p.xy(R_KN), p.xy(R_AN))
    if la >= 85 or ra >= 85:
        return False
    ankle_mid_y = (float(p.xy(L_AN)[1]) + float(p.xy(R_AN)[1])) / 2.0
    return abs(float(p.mid(L_HIP, R_HIP)[1]) - ankle_mid_y) < 0.65 * torso


def _is_kneeling(p: Pose, tilt: Optional[float], torso: Optional[float]) -> bool:
    if not p.legs_possible or tilt is None or tilt >= 35 or torso is None or torso <= 0 or not p.has_hips:
        return False
    if not p.has((L_KN, R_KN)):
        return False
    for hip, knee in ((L_HIP, L_KN), (R_HIP, R_KN)):
        if p.xy(knee)[1] <= p.xy(hip)[1] or abs(float(p.xy(hip)[0] - p.xy(knee)[0])) >= 0.40 * torso:
            return False
    for hip, knee, ankle in LEGS:
        if not p.has((hip, knee, ankle)):
            continue
        a = angle(p.xy(hip), p.xy(knee), p.xy(ankle))
        if a < 95 and (p.xy(ankle)[1] <= p.xy(knee)[1] + 0.20 * torso or abs(float(p.xy(ankle)[0] - p.xy(knee)[0])) > 0.30 * torso):
            return True
    if not p.has((L_AN,)) and not p.has((R_AN,)) and p.extent == "knee":
        km = _visible_knee_mid(p)
        if km is not None and abs(float(p.mid(L_HIP, R_HIP)[1] - km[1])) > 0.55 * torso:
            return True
    return False


def _is_all_fours(p: Pose, tilt: Optional[float], torso: Optional[float]) -> bool:
    if not p.legs_possible or tilt is None or tilt < 50 or torso is None or torso <= 0 or not p.has_shoulders or not p.has_hips:
        return False
    knee_ok = False
    for hip, knee, ankle in LEGS:
        if p.has((hip, knee, ankle)) and p.xy(knee)[1] > p.xy(hip)[1] + 0.15 * torso and angle(p.xy(hip), p.xy(knee), p.xy(ankle)) < 125:
            knee_ok = True
            break
    if not knee_ok:
        return False
    return any(p.has((s, w)) and p.xy(w)[1] > p.xy(s)[1] + 0.15 * torso for s, w in ((L_SH, L_WR), (R_SH, R_WR)))


def _has_supporting_arms(p: Pose, torso: float) -> bool:
    for s, e, w in ((L_SH, L_EL, L_WR), (R_SH, R_EL, R_WR)):
        if p.has((s, e)) and p.xy(e)[1] > p.xy(s)[1] + 0.20 * torso:
            return True
        if p.has((s, w)) and p.xy(w)[1] > p.xy(s)[1] + 0.30 * torso:
            return True
    return False


def _has_horizontal_legs(p: Pose, torso: float) -> bool:
    return any(p.has((h, k)) and abs(float(p.xy(h)[1] - p.xy(k)[1])) < 0.35 * torso for h, k in ((L_HIP, L_KN), (R_HIP, R_KN)))


def detailed_pose_tags(
    p: Pose,
    exposed_chest: bool = False,
    exposed_buttocks: bool = False,
    guard_rotated_standing: bool = False,
) -> Set[str]:
    tags = tier_a_tags(p, guard_rotated_standing=guard_rotated_standing)
    tilt = p.spine_tilt
    torso = p.torso
    hip_w = p.hip_width
    sh_w = p.shoulder_width

    if p.extent == "full":
        tags.add("extent_full")
    elif p.extent == "knee":
        tags.add("extent_knee")
    elif p.extent == "upper":
        tags.add("extent_upper")
    elif p.extent in ("head", "partial"):
        tags.add("extent_closeup")

    standing = "standing" in tags
    if standing and tilt is not None and hip_w is not None and hip_w > 0:
        ankle_span = _dist(p.xy(L_AN), p.xy(R_AN))
        if tilt < 10 and ankle_span < 1.35 * hip_w:
            tags.add("standing_straight")
        if ankle_span >= 1.55 * hip_w:
            tags.add("standing_wide")
        if 10 <= tilt < 25:
            tags.add("standing_leaning")

    if tilt is not None and tilt < 25 and p.legs_possible and p.has((L_HIP, L_KN, L_AN, R_HIP, R_KN, R_AN)):
        leg_len = p.leg_length
        ankle_span = _dist(p.xy(L_AN), p.xy(R_AN))
        la = angle(p.xy(L_HIP), p.xy(L_KN), p.xy(L_AN))
        ra = angle(p.xy(R_HIP), p.xy(R_KN), p.xy(R_AN))
        if leg_len is not None and leg_len > 0 and ankle_span > 0.55 * leg_len:
            if (115 <= la <= 165) or (115 <= ra <= 165):
                tags.add("standing_stride")
        if p.ankles_possible and torso is not None and torso > 0:
            l_ay = float(p.xy(L_AN)[1])
            r_ay = float(p.xy(R_AN)[1])
            if (ra > 155 and r_ay - l_ay > 0.30 * torso) or (la > 155 and l_ay - r_ay > 0.30 * torso):
                tags.add("standing_one_leg")

    sitting = "sitting" in tags
    if sitting and tilt is not None:
        if tilt < 15:
            tags.add("sitting_upright")
        if 15 <= tilt < 35 and p.has_shoulders and p.has_hips:
            km = _visible_knee_mid(p)
            if km is not None:
                sx, hx, kx = float(p.mid(L_SH, R_SH)[0]), float(p.mid(L_HIP, R_HIP)[0]), float(km[0])
                if (sx - hx) * (kx - hx) > 0 and abs(sx - kx) < abs(hx - kx):
                    tags.add("sitting_forward")
        if hip_w is not None and hip_w > 0:
            if (p.has((L_KN, R_KN)) and _dist(p.xy(L_KN), p.xy(R_KN)) >= 1.45 * hip_w) or (
                p.has((L_AN, R_AN)) and _dist(p.xy(L_AN), p.xy(R_AN)) >= 1.65 * hip_w
            ):
                tags.add("sitting_legs_apart")
        if _legs_crossed(p, torso):
            tags.add("sitting_legs_crossed")
        if torso is not None and p.has_hips and (p.has((L_AN,)) or p.has((R_AN,))):
            min_ay = min(
                float(p.xy(L_AN)[1]) if p.has((L_AN,)) else float("inf"),
                float(p.xy(R_AN)[1]) if p.has((R_AN,)) else float("inf"),
            )
            if abs(float(p.mid(L_HIP, R_HIP)[1]) - min_ay) < 0.45 * torso:
                tags.add("sitting_floor")

    if p.legs_possible and tilt is not None and 15 <= tilt < 45 and torso is not None and p.has_shoulders and p.has_hips:
        km = _visible_knee_mid(p)
        if km is not None and _any_knee_in_range(p, 65, 145):
            sx, hx, kx = float(p.mid(L_SH, R_SH)[0]), float(p.mid(L_HIP, R_HIP)[0]), float(km[0])
            if (sx - hx) * (kx - hx) < 0:
                tags.add("sitting_reclined")

    all_fours = _is_all_fours(p, tilt, torso)
    if all_fours:
        tags.add("all_fours")
    if _is_squatting(p, tilt, torso):
        tags.add("squatting")
    if _is_kneeling(p, tilt, torso):
        tags.add("kneeling")
    if tilt is not None and 25 <= tilt <= 65 and p.legs_possible and p.has_shoulders and p.has_hips:
        s_mid = p.mid(L_SH, R_SH)
        for hip, knee, ankle in LEGS:
            if p.has((hip, knee, ankle)) and angle(p.xy(hip), p.xy(knee), p.xy(ankle)) > 135 and angle(s_mid, p.xy(hip), p.xy(knee)) < 125:
                tags.add("bent_forward")
                break
    if tilt is not None and tilt > 50 and torso is not None and torso > 0 and p.has_shoulders and p.has_hips:
        s_mid = p.mid(L_SH, R_SH)
        for hip, knee, ankle in LEGS:
            if p.has((hip, knee, ankle)) and angle(s_mid, p.xy(hip), p.xy(knee)) < 95 and p.xy(ankle)[1] > p.xy(hip)[1] + 0.30 * torso:
                tags.add("bent_deep")
                break
    if p.has_shoulders and p.has_hips and torso is not None and torso > 0:
        elbows_raised_back = (
            p.has((L_EL, R_EL))
            and p.xy(L_EL)[1] < p.mid(L_SH, R_SH)[1] + 0.25 * torso
            and p.xy(R_EL)[1] < p.mid(L_SH, R_SH)[1] + 0.25 * torso
        )
        arched_posture = bool(
            tags.intersection(
                {"all_fours", "kneeling", "bent", "bent_forward", "bent_deep", "lying", "sitting_reclined"}
            )
        )
        if p.face_pitch is not None and p.face_pitch > 15 and (
            p.face_pitch >= 35 or arched_posture or elbows_raised_back
        ):
            tags.add("arched_back")
        elif (
            p.face_pitch is None
            and p.has((0,))
            and p.xy(0)[1] < p.mid(L_SH, R_SH)[1] - 0.32 * torso
            and p.has((L_EL, R_EL, L_WR, R_WR))
            and p.xy(L_EL)[1] < p.mid(L_HIP, R_HIP)[1] - 0.55 * torso
            and p.xy(R_EL)[1] < p.mid(L_HIP, R_HIP)[1] - 0.55 * torso
            and p.mid(L_SH, R_SH)[1] < p.mid(L_HIP, R_HIP)[1]
            and p.xy(L_WR)[1] < p.mid(L_HIP, R_HIP)[1] - 0.1 * torso
            and p.xy(R_WR)[1] < p.mid(L_HIP, R_HIP)[1] - 0.1 * torso
            and "arms_up" not in tags
        ):
            if p.xy(L_WR)[1] < p.xy(L_EL)[1] or (
                _dist(p.xy(L_EL), p.xy(R_EL)) < (sh_w or 0) * 1.15
                and p.xy(L_EL)[1] < p.mid(L_SH, R_SH)[1] + 0.25 * torso
                and p.xy(R_EL)[1] < p.mid(L_SH, R_SH)[1] + 0.25 * torso
            ):
                tags.add("arched_back")

    lying = "lying" in tags
    if lying and torso is not None and torso > 0:
        wide_sh = sh_w is not None and sh_w >= 0.45 * torso
        narrow_sh = sh_w is not None and sh_w < 0.40 * torso
        face_up = (
            is_frontal(p)
            or (p.has((0, L_EYE, R_EYE)) and (p.face_yaw is None or abs(p.face_yaw) < 45))
            or (exposed_chest and not exposed_buttocks)
        )
        face_down = (
            is_back(p)
            or (p.has_shoulders and p.face_yaw is None and all(p.p[i, 2] < 0.2 for i in (0, L_EYE, R_EYE)))
            or (exposed_buttocks and not exposed_chest)
        )
        if wide_sh and face_up:
            tags.add("lying_supine")
        elif face_down:
            tags.add("lying_prone")
        if is_profile(p) or narrow_sh:
            tags.add("lying_side")
        for hip, knee, ankle in LEGS:
            if p.has((hip, knee, ankle)) and angle(p.xy(hip), p.xy(knee), p.xy(ankle)) < 125:
                tags.add("lying_legs_bent")
                break
        if p.has_hips:
            ty = float(p.mid(L_HIP, R_HIP)[1]) - 0.35 * torso
            if any(p.has((idx,)) and p.xy(idx)[1] < ty for idx in (L_KN, R_KN, L_AN, R_AN)):
                tags.add("lying_legs_up")
        if hip_w is not None and hip_w > 0 and p.has_shoulders and p.has_hips:
            s_vec = p.mid(L_SH, R_SH) - p.mid(L_HIP, R_HIP)
            slen = float(np.linalg.norm(s_vec))
            if slen > 0:
                nx, ny = float(-s_vec[1] / slen), float(s_vec[0] / slen)
                k_sp = p.has((L_KN, R_KN)) and abs((p.xy(L_KN)[0] - p.xy(R_KN)[0]) * nx + (p.xy(L_KN)[1] - p.xy(R_KN)[1]) * ny) >= 1.45 * hip_w
                a_sp = p.has((L_AN, R_AN)) and abs((p.xy(L_AN)[0] - p.xy(R_AN)[0]) * nx + (p.xy(L_AN)[1] - p.xy(R_AN)[1]) * ny) >= 1.45 * hip_w
                if k_sp or a_sp:
                    tags.add("lying_legs_spread")

    if not all_fours and tilt is not None and 42 <= tilt <= 65 and torso is not None and torso > 0 and p.has_shoulders and p.has_hips:
        if _has_supporting_arms(p, torso) or _has_horizontal_legs(p, torso):
            tags.add("lying_propped")

    if tilt is None or tilt <= 60:
        yaw = p.face_yaw
        if (yaw is not None and 25 <= abs(yaw) <= 60) or (
            yaw is None and torso is not None and sh_w is not None and 0.35 * torso <= sh_w < 0.60 * torso
            and (p.has((0,)) or p.has((L_EYE,)) or p.has((R_EYE,)))
        ):
            tags.add("three_quarter")
        if "profile" in tags:
            if yaw is not None:
                if yaw < -60:
                    tags.add("profile_left")
                if yaw > 60:
                    tags.add("profile_right")
            elif p.has_shoulders and p.has((0,)):
                sx = float(p.mid(L_SH, R_SH)[0])
                nx = float(p.xy(0)[0])
                if nx < sx:
                    tags.add("profile_left")
                elif nx > sx:
                    tags.add("profile_right")
        if torso is not None and sh_w is not None and sh_w < 0.55 * torso and yaw is not None and abs(yaw) < 45:
            tags.add("over_shoulder")

    if torso is not None and p.has_shoulders and p.has_hips and p.mid(L_SH, R_SH)[1] > p.mid(L_HIP, R_HIP)[1] + 0.25 * torso:
        tags.add("upside_down")

    if p.legs_possible and hip_w is not None and hip_w > 0:
        if p.has((L_KN, R_KN, L_AN, R_AN)):
            if _dist(p.xy(L_KN), p.xy(R_KN)) < 0.75 * hip_w and _dist(p.xy(L_AN), p.xy(R_AN)) < 0.90 * hip_w:
                tags.add("legs_together")
        if (p.has((L_KN, R_KN)) and _dist(p.xy(L_KN), p.xy(R_KN)) >= 1.35 * hip_w) or (
            p.has((L_AN, R_AN)) and _dist(p.xy(L_AN), p.xy(R_AN)) >= 1.60 * hip_w
        ):
            tags.add("legs_apart")
        if _legs_crossed(p, torso):
            tags.add("legs_crossed")
        if p.has((L_HIP, L_KN, L_AN, R_HIP, R_KN, R_AN)):
            la = angle(p.xy(L_HIP), p.xy(L_KN), p.xy(L_AN))
            ra = angle(p.xy(R_HIP), p.xy(R_KN), p.xy(R_AN))
            if la < 125 and ra < 125:
                tags.add("knees_bent")
            if torso is not None and torso > 0:
                if (la < 110 and ra > 145 and p.xy(R_KN)[1] - p.xy(L_KN)[1] > 0.25 * torso) or (
                    ra < 110 and la > 145 and p.xy(L_KN)[1] - p.xy(R_KN)[1] > 0.25 * torso
                ):
                    tags.add("one_knee_up")
        if torso is not None and torso > 0 and p.has_hips:
            wide_k = p.has((L_KN, R_KN)) and angle(p.xy(L_KN), p.mid(L_HIP, R_HIP), p.xy(R_KN)) >= 120
            wide_a = p.has((L_AN, R_AN)) and _dist(p.xy(L_AN), p.xy(R_AN)) >= 2.4 * torso
            if wide_k or wide_a:
                tags.add("splits_straddle")
            if p.ankles_possible and p.has((L_AN, R_AN)):
                hy = float(p.mid(L_HIP, R_HIP)[1])
                l_hi = p.xy(L_AN)[1] < hy + 0.15 * torso
                r_hi = p.xy(R_AN)[1] < hy + 0.15 * torso
                l_dn = p.xy(L_AN)[1] > hy + 0.45 * torso
                r_dn = p.xy(R_AN)[1] > hy + 0.45 * torso
                if (l_hi and r_dn) or (r_hi and l_dn):
                    tags.add("leg_raised")

    if torso is not None and torso > 0 and p.has_shoulders:
        head_pts = [p.xy(idx) for idx in (0, L_EYE, R_EYE, L_EAR, R_EAR) if p.has((idx,))]
        if head_pts:
            for w_idx in (L_WR, R_WR):
                if p.has((w_idx,)) and any(_dist(p.xy(w_idx), hp) <= 0.35 * torso for hp in head_pts):
                    tags.add("hand_to_face")
                    break
            if p.has((L_EL, R_EL, L_WR, R_WR)):
                l_near = any(_dist(p.xy(L_WR), hp) <= 0.45 * torso for hp in head_pts)
                r_near = any(_dist(p.xy(R_WR), hp) <= 0.45 * torso for hp in head_pts)
                l_bent = angle(p.xy(L_SH), p.xy(L_EL), p.xy(L_WR)) < 115
                r_bent = angle(p.xy(R_SH), p.xy(R_EL), p.xy(R_WR)) < 115
                if l_near and r_near and l_bent and r_bent and sh_w is not None and _dist(p.xy(L_EL), p.xy(R_EL)) > sh_w:
                    tags.add("hands_behind_head")
        if p.has((L_WR, R_WR)):
            lw, rw, ls, rs = p.xy(L_WR), p.xy(R_WR), p.xy(L_SH), p.xy(R_SH)
            sm_y = float(p.mid(L_SH, R_SH)[1])
            min_y = sm_y - 0.10 * torso
            max_y = (float(p.mid(L_HIP, R_HIP)[1]) if p.has_hips else sm_y + torso) + 0.10 * torso
            if min_y <= lw[1] <= max_y and min_y <= rw[1] <= max_y and _dist(lw, rs) < _dist(lw, ls) and _dist(rw, ls) < _dist(rw, rs):
                tags.add("arms_crossed")
            if _dist(lw, rw) < 0.28 * torso and lw[1] > sm_y and rw[1] > sm_y:
                tags.add("hands_together")
        if p.has((L_EL, R_EL, L_WR, R_WR)) and sh_w is not None:
            l_dn = p.xy(L_WR)[1] > p.xy(L_SH)[1] + 0.55 * torso and angle(p.xy(L_SH), p.xy(L_EL), p.xy(L_WR)) > 145
            r_dn = p.xy(R_WR)[1] > p.xy(R_SH)[1] + 0.55 * torso and angle(p.xy(R_SH), p.xy(R_EL), p.xy(R_WR)) > 145
            if l_dn and r_dn and _dist(p.xy(L_WR), p.xy(R_WR)) < 1.6 * sh_w:
                tags.add("arms_down")
            if (lying or all_fours or sitting or "bent" in tags or "lying_propped" in tags) and (
                p.xy(L_WR)[1] > p.xy(L_SH)[1] + 0.35 * torso
                and p.xy(R_WR)[1] > p.xy(R_SH)[1] + 0.35 * torso
                and angle(p.xy(L_SH), p.xy(L_EL), p.xy(L_WR)) > 135
                and angle(p.xy(R_SH), p.xy(R_EL), p.xy(R_WR)) > 135
            ):
                tags.add("arms_supporting")
        if p.legs_possible:
            lc = rc = lot = rot = False
            if p.has((L_HIP, L_KN, L_WR)):
                lc = True
                lot = p.xy(L_WR)[1] >= p.xy(L_HIP)[1] - 0.05 * torso and _point_to_segment_dist(p.xy(L_WR), p.xy(L_HIP), p.xy(L_KN)) <= 0.35 * torso
            if p.has((R_HIP, R_KN, R_WR)):
                rc = True
                rot = p.xy(R_WR)[1] >= p.xy(R_HIP)[1] - 0.05 * torso and _point_to_segment_dist(p.xy(R_WR), p.xy(R_HIP), p.xy(R_KN)) <= 0.35 * torso
            if (lc and rc and lot and rot) or (lc and not rc and lot) or (not lc and rc and rot):
                tags.add("hands_on_thighs")

    return tags


# --- descriptor ---------------------------------------------------------------------------------------

class Feature:
    def __init__(self, data: np.ndarray, mask: int, scale_source: str):
        self.data, self.mask, self.scale_source = data, mask, scale_source

    @property
    def count(self) -> int:
        return bin(self.mask).count("1")


def build_feature(p: Pose) -> Optional[Feature]:
    if not np.isfinite(p.p).all():
        return None
    torso = p.torso
    if torso is not None and torso > 1:
        origin, scale, source = p.mid(L_HIP, R_HIP), torso, "torso"
    elif (p.has_shoulders and p.has((L_EYE, R_EYE, L_EAR, R_EAR))
          and (p.face_yaw is None or abs(p.face_yaw) < 25)):
        width = p.shoulder_width
        if width <= 1:
            return None
        origin, scale, source = p.mid(L_SH, R_SH), width * 1.35, "shoulder"
    else:
        return None
    data, mask = np.zeros(34, dtype=np.float32), 0
    for i in range(17):
        if p.p[i, 2] < KPT_VISIBLE:
            continue
        mask |= 1 << i
        data[2 * i], data[2 * i + 1] = (p.p[i, :2] - origin) / scale
    feature = Feature(data, mask, source)
    return feature if feature.count >= MIN_SHARED else None


def mirror_feature(f: Feature) -> Feature:
    data, mask = np.zeros(34, dtype=np.float32), 0
    for i in range(17):
        j = MIRROR[i]
        data[2 * j], data[2 * j + 1] = -f.data[2 * i], f.data[2 * i + 1]
        if f.mask & (1 << i):
            mask |= 1 << j
    return Feature(data, mask, f.scale_source)


def _compare(a: Feature, b: Feature, sigma: float):
    both = a.mask & b.mask
    shared = bin(both).count("1")
    if shared < MIN_SHARED:
        return None
    errors = {}
    total = weight = 0.0
    for i in range(17):
        if not both & (1 << i):
            continue
        dx = float(a.data[2 * i]) - float(b.data[2 * i])
        dy = float(a.data[2 * i + 1]) - float(b.data[2 * i + 1])
        errors[i] = dx * dx + dy * dy
        w = 0.25 if i < L_SH else 1.0
        total += errors[i] * w
        weight += w
    worst = 0.0
    for region in ((5, 7, 9), (6, 8, 10), (11, 13, 15), (12, 14, 16), (5, 6, 11, 12)):
        visible = [errors[i] for i in region if i in errors]
        if len(visible) >= 2:
            worst = max(worst, sum(visible) / len(visible))
    squared_error = 0.45 * total / weight + 0.55 * worst
    return math.exp(-squared_error / (2 * sigma * sigma)), shared / (a.mask | b.mask).bit_count(), shared



def compare(a: Feature, b: Feature, sigma: float = DEFAULT_SIGMA):
    """(similarity, coverage, shared) or None when not comparable; the best of straight / mirrored."""
    def valid(f):
        return (f.data.shape == (34,) and np.isfinite(f.data).all()
                and 0 < f.mask < (1 << 17) and f.count >= MIN_SHARED)
    if (a.scale_source != b.scale_source or not valid(a) or not valid(b)
            or not math.isfinite(sigma) or sigma <= 0):
        return None
    straight, flipped = _compare(a, b, sigma), _compare(a, mirror_feature(b), sigma)
    if straight is None:
        return flipped
    if flipped is None:
        return straight
    return flipped if flipped[0] * flipped[1] > straight[0] * straight[1] else straight
