/// Roadmap sections 3.1 - 3.4: the TIER-A single-person rules (the ones a filter chip may use once
/// Phase 0 shows precision >= 0.85). Tier B / C poses are not rules: they are "find similar" or a
/// named pose from an example (section 6).
///
/// Every rule is gated by the body's extent and by the visibility of exactly the keypoints it reads;
/// a rule that cannot be evaluated yields nothing (never "false and recorded").
library;

import 'dart:math' as math;

import 'pose_geometry.dart';

enum PoseDimension {
  posture,
  orientation,
  legs,
  arms,
  framing,
  aiContext,
  aiPosture,
}

enum PoseFamily {
  standing('standing'),
  sitting('sitting'),
  lying('lying'),
  lowBending('low_bending'),
  other('other');

  const PoseFamily(this.id);
  final String id;

  static PoseFamily? byId(String? id) {
    for (final f in values) {
      if (f.id == id) return f;
    }
    return null;
  }
}

abstract final class PoseTag {
  static const lying = 'lying';
  static const standing = 'standing';
  static const sitting = 'sitting';
  static const bent = 'bent';
  static const armsUp = 'arms_up';
  static const oneArmUp = 'one_arm_up';
  static const armsSpread = 'arms_spread';
  static const handsOnHips = 'hands_on_hips';
  static const frontal = 'frontal';
  static const profile = 'profile';
  static const back = 'back';

  // Standing sub-postures
  static const standingStraight = 'standing_straight';
  static const standingWide = 'standing_wide';
  static const standingLeaning = 'standing_leaning';
  static const standingStride = 'standing_stride';
  static const standingOneLeg = 'standing_one_leg';

  // Sitting sub-postures
  static const sittingUpright = 'sitting_upright';
  static const sittingReclined = 'sitting_reclined';
  static const sittingForward = 'sitting_forward';
  static const sittingLegsApart = 'sitting_legs_apart';
  static const sittingLegsCrossed = 'sitting_legs_crossed';
  static const sittingFloor = 'sitting_floor';

  // Lying sub-postures
  static const lyingSupine = 'lying_supine';
  static const lyingProne = 'lying_prone';
  static const lyingSide = 'lying_side';
  static const lyingPropped = 'lying_propped';
  static const lyingLegsBent = 'lying_legs_bent';
  static const lyingLegsUp = 'lying_legs_up';
  static const lyingLegsSpread = 'lying_legs_spread';

  // Low & Bending sub-postures
  static const bentForward = 'bent_forward';
  static const bentDeep = 'bent_deep';
  static const squatting = 'squatting';
  static const kneeling = 'kneeling';
  static const allFours = 'all_fours';
  static const archedBack = 'arched_back';

  // Orientation detailed
  static const threeQuarter = 'three_quarter';
  static const profileLeft = 'profile_left';
  static const profileRight = 'profile_right';
  static const overShoulder = 'over_shoulder';
  static const upsideDown = 'upside_down';

  // Legs detailed
  static const legsTogether = 'legs_together';
  static const legsApart = 'legs_apart';
  static const legsCrossed = 'legs_crossed';
  static const kneesBent = 'knees_bent';
  static const oneKneeUp = 'one_knee_up';
  static const splitsStraddle = 'splits_straddle';
  static const legRaised = 'leg_raised';

  // Arms detailed
  static const handsBehindHead = 'hands_behind_head';
  static const armsCrossed = 'arms_crossed';
  static const handToFace = 'hand_to_face';
  static const handsTogether = 'hands_together';
  static const armsDown = 'arms_down';
  static const handsOnThighs = 'hands_on_thighs';
  static const armsSupporting = 'arms_supporting';

  // Framing detailed
  static const extentFull = 'extent_full';
  static const extentKnee = 'extent_knee';
  static const extentUpper = 'extent_upper';
  static const extentCloseup = 'extent_closeup';

  // PC Semantic AI surfaces (8)
  static const onBed = 'on_bed';
  static const onCouch = 'on_couch';
  static const onChair = 'on_chair';
  static const onFloor = 'on_floor';
  static const againstWall = 'against_wall';
  static const inWater = 'in_water';
  static const mirrorSelfie = 'mirror_selfie';
  static const outdoors = 'outdoors';

  // PC Semantic AI postures (12)
  static const aiKneeling = 'ai_kneeling';
  static const aiAllFours = 'ai_all_fours';
  static const aiSquatting = 'ai_squatting';
  static const aiLyingBack = 'ai_lying_back';
  static const aiLyingStomach = 'ai_lying_stomach';
  static const aiLyingSide = 'ai_lying_side';
  static const aiBendingOver = 'ai_bending_over';
  static const aiSittingFloor = 'ai_sitting_floor';
  static const aiStraddling = 'ai_straddling';
  static const aiStretching = 'ai_stretching';
  static const aiEmbracing = 'ai_embracing';
  static const aiLookingBack = 'ai_looking_back';

  static const all = [
    lying,
    standing,
    sitting,
    bent,
    armsUp,
    oneArmUp,
    armsSpread,
    handsOnHips,
    frontal,
    profile,
    back,
  ];

  /// Posture / arms / orientation, the three groups of the filter UI.
  static const posture = [lying, standing, sitting, bent];
  static const arms = [armsUp, oneArmUp, armsSpread, handsOnHips];
  static const orientation = [frontal, profile, back];

  static const standingSub = [
    standing,
    standingStraight,
    standingWide,
    standingLeaning,
    standingStride,
    standingOneLeg,
  ];
  static const sittingSub = [
    sitting,
    sittingUpright,
    sittingReclined,
    sittingForward,
    sittingLegsApart,
    sittingLegsCrossed,
    sittingFloor,
  ];
  static const lyingSub = [
    lying,
    lyingSupine,
    lyingProne,
    lyingSide,
    lyingPropped,
    lyingLegsBent,
    lyingLegsUp,
    lyingLegsSpread,
  ];
  static const lowBendingSub = [
    bent,
    bentForward,
    bentDeep,
    squatting,
    kneeling,
    allFours,
    archedBack,
  ];
  static const orientationDetailed = [
    frontal,
    threeQuarter,
    profile,
    profileLeft,
    profileRight,
    back,
    overShoulder,
    upsideDown,
  ];
  static const legsDetailed = [
    legsTogether,
    legsApart,
    legsCrossed,
    kneesBent,
    oneKneeUp,
    splitsStraddle,
    legRaised,
  ];
  static const armsDetailed = [
    armsUp,
    oneArmUp,
    armsSpread,
    handsOnHips,
    handsBehindHead,
    armsCrossed,
    handToFace,
    handsTogether,
    armsDown,
    handsOnThighs,
    armsSupporting,
  ];
  static const framingDetailed = [
    extentFull,
    extentKnee,
    extentUpper,
    extentCloseup,
  ];
  static const aiSurfaces = [
    onBed,
    onCouch,
    onChair,
    onFloor,
    againstWall,
    inWater,
    mirrorSelfie,
    outdoors,
  ];
  static const aiPostures = [
    aiKneeling,
    aiAllFours,
    aiSquatting,
    aiLyingBack,
    aiLyingStomach,
    aiLyingSide,
    aiBendingOver,
    aiSittingFloor,
    aiStraddling,
    aiStretching,
    aiEmbracing,
    aiLookingBack,
  ];

  static const allDetailed = [
    ...standingSub,
    ...sittingSub,
    ...lyingSub,
    ...lowBendingSub,
    ...orientationDetailed,
    ...legsDetailed,
    ...armsDetailed,
    ...framingDetailed,
  ];

  static const allWithAi = [
    ...allDetailed,
    ...aiSurfaces,
    ...aiPostures,
  ];

  static List<String> subTagsForFamily(PoseFamily family) => switch (family) {
    PoseFamily.standing => standingSub,
    PoseFamily.sitting => sittingSub,
    PoseFamily.lying => lyingSub,
    PoseFamily.lowBending => lowBendingSub,
    PoseFamily.other => const [],
  };

  static PoseFamily familyOf(Set<String> tags) {
    if (tags.contains(allFours) || tags.contains(aiAllFours)) {
      return PoseFamily.lowBending;
    }
    if (tags.contains(lying) ||
        tags.contains(lyingPropped) ||
        tags.contains(aiLyingBack) ||
        tags.contains(aiLyingStomach) ||
        tags.contains(aiLyingSide)) {
      return PoseFamily.lying;
    }
    if (tags.contains(squatting) ||
        tags.contains(kneeling) ||
        tags.contains(bent) ||
        tags.contains(bentForward) ||
        tags.contains(bentDeep) ||
        tags.contains(aiKneeling) ||
        tags.contains(aiSquatting) ||
        tags.contains(aiBendingOver)) {
      return PoseFamily.lowBending;
    }
    if (tags.contains(sitting) ||
        tags.contains(sittingReclined) ||
        tags.contains(aiSittingFloor)) {
      return PoseFamily.sitting;
    }
    if (tags.contains(standing) ||
        tags.contains(standingStride) ||
        tags.contains(standingOneLeg)) {
      return PoseFamily.standing;
    }
    return PoseFamily.other;
  }
}

/// All Tier-A tags that hold for [pose]. [guardRotatedStanding] is the optional section 3.1 guard
/// (only when EXIF orientation cannot be fixed at the source): a body that is Standing after a 90 degree
/// rotation is a sideways photo, not a lying person.
Set<String> tierATags(Pose pose, {bool guardRotatedStanding = false}) {
  final tags = <String>{};
  if (isLying(pose, guardRotatedStanding: guardRotatedStanding)) {
    tags.add(PoseTag.lying);
  }
  if (isStanding(pose)) tags.add(PoseTag.standing);
  if (isSitting(pose)) tags.add(PoseTag.sitting);
  if (isBent(pose)) tags.add(PoseTag.bent);
  final torso = pose.torso;
  if (torso != null) {
    final up = _raisedArms(pose, torso);
    if (up.left == true && up.right == true) tags.add(PoseTag.armsUp);
    if ((up.left == true && up.right == false) ||
        (up.left == false && up.right == true)) {
      tags.add(PoseTag.oneArmUp);
    }
    if (_armsSpread(pose, torso)) tags.add(PoseTag.armsSpread);
    if (_handsOnHips(pose, torso)) tags.add(PoseTag.handsOnHips);
  }
  // Orientation to the camera is not asked of a body lying across the frame (decision: roadmap 3.4 is silent).
  final tilt = pose.spineTilt;
  if (tilt == null || tilt <= 60) {
    if (isFrontal(pose)) tags.add(PoseTag.frontal);
    if (isProfile(pose)) tags.add(PoseTag.profile);
    if (isBack(pose)) tags.add(PoseTag.back);
  }
  return tags;
}

// ---- 3.1 basic postures ---------------------------------------------------------------------------

/// phi > 60 degrees with shoulders and hips visible.
bool isLying(Pose pose, {bool guardRotatedStanding = false}) {
  final tilt = pose.spineTilt;
  if (tilt == null || tilt <= 60) return false;
  if (guardRotatedStanding && _standingAfterRotation(pose)) return false;
  return true;
}

/// Body leaning / bending over with spine tilt >= 25 degrees and not lying down.
bool isBent(Pose pose) {
  final tilt = pose.spineTilt;
  return tilt != null && tilt >= 25 && tilt <= 60;
}

/// Standing needs the whole leg: phi < 25, both knees straight, hip above knee above ankle, thigh not
/// foreshortened.
bool isStanding(Pose pose) {
  if (!pose.ankleRulesPossible) return false;
  final tilt = pose.spineTilt;
  if (tilt == null || tilt >= 25) return false;
  for (final (hip, knee, ankle) in _legs) {
    if (!pose.has([hip, knee, ankle])) return false;
    final h = pose[hip], k = pose[knee], a = pose[ankle];
    if (angle(h, k, a) <= 155) return false;
    if (!(h.y < k.y && k.y < a.y)) return false;
    if (dist(h, k) < 0.7 * dist(k, a)) return false;
  }
  return true;
}

/// phi < 35 and either (a) a side-ish seat: the knee bent between 70 and 135 degrees with the thigh
/// near horizontal, or (b) a frontal seat: the thigh foreshortened and the knee below the hip.
bool isSitting(Pose pose) {
  if (!pose.legsPossible) return false;
  final tilt = pose.spineTilt, torso = pose.torso;
  if (tilt == null || torso == null || tilt >= 35) return false;
  for (final (hip, knee, ankle) in _legs) {
    if (!pose.has([hip, knee, ankle])) continue;
    final h = pose[hip], k = pose[knee], a = pose[ankle];
    final bend = angle(h, k, a);
    final side = bend >= 70 && bend <= 135 && (h.y - k.y).abs() < 0.35 * torso;
    final frontal = dist(h, k) < 0.6 * dist(k, a) && k.y > h.y;
    if (side || frontal) return !isStanding(pose);
  }
  return false;
}

const _legs = [(Kp.lHip, Kp.lKnee, Kp.lAnkle), (Kp.rHip, Kp.rKnee, Kp.rAnkle)];

/// The Standing rule after turning the keypoints 90 degrees (a sideways photo of a standing person).
bool _standingAfterRotation(Pose pose) {
  for (final turn in [1.0, -1.0]) {
    final turned = Pose([
      for (final p in pose.points) Pt(-turn * p.y, turn * p.x, p.score),
    ], extent: pose.extent);
    if (isStanding(turned)) return true;
  }
  return false;
}

// ---- 3.2 arms -------------------------------------------------------------------------------------

/// Per arm: true raised, false lowered (visible, not raised), null unknown (wrist / shoulder missing).
({bool? left, bool? right}) _raisedArms(Pose pose, double torso) {
  bool? side(int shoulder, int wrist) {
    if (!pose.has([shoulder, wrist])) return null;
    return pose[wrist].y < pose[shoulder].y - 0.25 * torso;
  }

  return (
    left: side(Kp.lShoulder, Kp.lWrist),
    right: side(Kp.rShoulder, Kp.rWrist),
  );
}

/// Wrists at shoulder height (within 0.25 torso), elbows straight, the wrist span wider than 2.2 shoulder widths.
bool _armsSpread(Pose pose, double torso) {
  const ids = [
    Kp.lShoulder,
    Kp.rShoulder,
    Kp.lElbow,
    Kp.rElbow,
    Kp.lWrist,
    Kp.rWrist,
  ];
  if (!pose.has(ids)) return false;
  for (final (s, e, w) in const [
    (Kp.lShoulder, Kp.lElbow, Kp.lWrist),
    (Kp.rShoulder, Kp.rElbow, Kp.rWrist),
  ]) {
    if ((pose[w].y - pose[s].y).abs() > 0.25 * torso) return false;
    if (angle(pose[s], pose[e], pose[w]) <= 150) return false;
  }
  return dist(pose[Kp.lWrist], pose[Kp.rWrist]) > 2.2 * pose.shoulderWidth!;
}

/// Each wrist within 0.3 torso of its own hip, elbows bent under 120 degrees, each elbow farther from
/// the body midline than its shoulder (distances, not image-x signs).
bool _handsOnHips(Pose pose, double torso) {
  const ids = [
    Kp.lShoulder,
    Kp.rShoulder,
    Kp.lElbow,
    Kp.rElbow,
    Kp.lWrist,
    Kp.rWrist,
    Kp.lHip,
    Kp.rHip,
  ];
  if (!pose.has(ids)) return false;
  final top = pose.shoulderMid, bottom = pose.hipMid;
  double fromMidline(Pt p) {
    final dx = bottom.x - top.x, dy = bottom.y - top.y;
    final len = math.sqrt(dx * dx + dy * dy);
    if (len == 0) return 0;
    return ((p.x - top.x) * dy - (p.y - top.y) * dx).abs() / len;
  }

  for (final (s, e, w, h) in const [
    (Kp.lShoulder, Kp.lElbow, Kp.lWrist, Kp.lHip),
    (Kp.rShoulder, Kp.rElbow, Kp.rWrist, Kp.rHip),
  ]) {
    if (dist(pose[w], pose[h]) > 0.3 * torso) return false;
    if (angle(pose[s], pose[e], pose[w]) >= 120) return false;
    if (fromMidline(pose[e]) <= fromMidline(pose[s])) return false;
  }
  return true;
}

// ---- 3.4 orientation --------------------------------------------------------------------------------

bool isFrontal(Pose pose) {
  final torso = pose.torso, span = pose.shoulderWidth;
  if (torso == null || span == null || span < 0.6 * torso) return false;
  final yaw = pose.faceYaw;
  if (yaw != null) return yaw.abs() < 25;
  return pose.has(const [Kp.lEye, Kp.rEye, Kp.lEar, Kp.rEar]);
}

bool isProfile(Pose pose) {
  final yaw = pose.faceYaw;
  if (yaw != null && yaw.abs() > 60) return true;
  final torso = pose.torso, span = pose.shoulderWidth;
  if (torso == null || span == null) return false;
  final ears =
      (pose[Kp.lEar].visible ? 1 : 0) + (pose[Kp.rEar].visible ? 1 : 0);
  return ears == 1 && span < 0.35 * torso;
}

/// Nose and both eyes unseen (score under 0.2), both shoulders visible, no linked face.
bool isBack(Pose pose) {
  if (pose.faceYaw != null || !pose.hasShoulders) return false;
  return [Kp.nose, Kp.lEye, Kp.rEye].every((i) => pose[i].score < 0.2);
}

// ---- Detailed 46k Pose Rules ----------------------------------------------------------------------

/// All detailed geometric tags that hold for [pose] (superset of [tierATags], plus sub-postures,
/// detailed orientation, legs, arms, and framing).
Set<String> detailedPoseTags(
  Pose pose, {
  bool exposedChest = false,
  bool exposedButtocks = false,
  bool guardRotatedStanding = false,
}) {
  final tags = tierATags(pose, guardRotatedStanding: guardRotatedStanding);
  final tilt = pose.spineTilt;
  final torso = pose.torso;
  final hipW = pose.hipWidth;
  final shW = pose.shoulderWidth;

  // Framing
  switch (pose.extent) {
    case 'full':
      tags.add(PoseTag.extentFull);
    case 'knee':
      tags.add(PoseTag.extentKnee);
    case 'upper':
      tags.add(PoseTag.extentUpper);
    case 'head' || 'partial':
      tags.add(PoseTag.extentCloseup);
  }

  // Standing variants
  final standing = tags.contains(PoseTag.standing);
  if (standing && tilt != null && hipW != null && hipW > 0) {
    final ankleSpan = dist(pose[Kp.lAnkle], pose[Kp.rAnkle]);
    if (tilt < 10 && ankleSpan < 1.35 * hipW) {
      tags.add(PoseTag.standingStraight);
    }
    if (ankleSpan >= 1.55 * hipW) {
      tags.add(PoseTag.standingWide);
    }
    if (tilt >= 10 && tilt < 25) {
      tags.add(PoseTag.standingLeaning);
    }
  }
  if (tilt != null &&
      tilt < 25 &&
      pose.legsPossible &&
      pose.has([Kp.lHip, Kp.lKnee, Kp.lAnkle, Kp.rHip, Kp.rKnee, Kp.rAnkle])) {
    final legLen = pose.legLength;
    final ankleSpan = dist(pose[Kp.lAnkle], pose[Kp.rAnkle]);
    final lAngle = angle(pose[Kp.lHip], pose[Kp.lKnee], pose[Kp.lAnkle]);
    final rAngle = angle(pose[Kp.rHip], pose[Kp.rKnee], pose[Kp.rAnkle]);
    if (legLen != null && legLen > 0 && ankleSpan > 0.55 * legLen) {
      final lBent = lAngle >= 115 && lAngle <= 165;
      final rBent = rAngle >= 115 && rAngle <= 165;
      if (lBent || rBent) {
        tags.add(PoseTag.standingStride);
      }
    }
    if (pose.ankleRulesPossible && torso != null && torso > 0) {
      final lStraight = lAngle > 155;
      final rStraight = rAngle > 155;
      final lAnkleY = pose[Kp.lAnkle].y;
      final rAnkleY = pose[Kp.rAnkle].y;
      if ((rStraight && rAnkleY - lAnkleY > 0.30 * torso) ||
          (lStraight && lAnkleY - rAnkleY > 0.30 * torso)) {
        tags.add(PoseTag.standingOneLeg);
      }
    }
  }

  // Sitting variants
  final sitting = tags.contains(PoseTag.sitting);
  if (sitting && tilt != null) {
    if (tilt < 15) {
      tags.add(PoseTag.sittingUpright);
    }
    if (tilt >= 15 && tilt < 35 && pose.hasShoulders && pose.hasHips) {
      final kneeMid = _visibleKneeMid(pose);
      if (kneeMid != null) {
        final sX = pose.shoulderMid.x;
        final hX = pose.hipMid.x;
        final kX = kneeMid.x;
        if ((sX - hX) * (kX - hX) > 0 && (sX - kX).abs() < (hX - kX).abs()) {
          tags.add(PoseTag.sittingForward);
        }
      }
    }
    if (hipW != null && hipW > 0) {
      final kneesApart =
          pose.has([Kp.lKnee, Kp.rKnee]) &&
          dist(pose[Kp.lKnee], pose[Kp.rKnee]) >= 1.45 * hipW;
      final anklesApart =
          pose.has([Kp.lAnkle, Kp.rAnkle]) &&
          dist(pose[Kp.lAnkle], pose[Kp.rAnkle]) >= 1.65 * hipW;
      if (kneesApart || anklesApart) {
        tags.add(PoseTag.sittingLegsApart);
      }
    }
    if (_legsCrossed(pose, torso)) {
      tags.add(PoseTag.sittingLegsCrossed);
    }
    if (torso != null &&
        pose.hasHips &&
        (pose[Kp.lAnkle].visible || pose[Kp.rAnkle].visible)) {
      final minAnkleY = math.min(
        pose[Kp.lAnkle].visible ? pose[Kp.lAnkle].y : double.infinity,
        pose[Kp.rAnkle].visible ? pose[Kp.rAnkle].y : double.infinity,
      );
      if ((pose.hipMid.y - minAnkleY).abs() < 0.45 * torso) {
        tags.add(PoseTag.sittingFloor);
      }
    }
  }
  if (pose.legsPossible &&
      tilt != null &&
      tilt >= 15 &&
      tilt < 45 &&
      torso != null &&
      pose.hasShoulders &&
      pose.hasHips) {
    final kneeMid = _visibleKneeMid(pose);
    if (kneeMid != null && _anyKneeInRange(pose, 65, 145)) {
      final sX = pose.shoulderMid.x;
      final hX = pose.hipMid.x;
      final kX = kneeMid.x;
      if ((sX - hX) * (kX - hX) < 0) {
        tags.add(PoseTag.sittingReclined);
      }
    }
  }

  // Low & Bending (compute all_fours early so propped/lying checks can avoid confusion)
  final allFours = _isAllFours(pose, tilt, torso);
  if (allFours) {
    tags.add(PoseTag.allFours);
  }
  if (_isSquatting(pose, tilt, torso)) {
    tags.add(PoseTag.squatting);
  }
  if (_isKneeling(pose, tilt, torso)) {
    tags.add(PoseTag.kneeling);
  }
  if (tilt != null &&
      tilt >= 25 &&
      tilt <= 65 &&
      pose.legsPossible &&
      pose.hasShoulders &&
      pose.hasHips) {
    var bentForward = false;
    for (final (hip, knee, ankle) in _legs) {
      if (!pose.has([hip, knee, ankle])) continue;
      if (angle(pose[hip], pose[knee], pose[ankle]) > 135 &&
          angle(pose.shoulderMid, pose[hip], pose[knee]) < 125) {
        bentForward = true;
        break;
      }
    }
    if (bentForward) tags.add(PoseTag.bentForward);
  }
  if (tilt != null &&
      tilt > 50 &&
      torso != null &&
      torso > 0 &&
      pose.hasShoulders &&
      pose.hasHips) {
    for (final (hip, knee, ankle) in _legs) {
      if (!pose.has([hip, knee, ankle])) continue;
      if (angle(pose.shoulderMid, pose[hip], pose[knee]) < 95 &&
          pose[ankle].y > pose[hip].y + 0.30 * torso) {
        tags.add(PoseTag.bentDeep);
        break;
      }
    }
  }
  if (pose.hasShoulders && pose.hasHips && torso != null && torso > 0) {
    final pitch = pose.facePitch;
    final elbowsRaisedBack =
        pose.has([Kp.lElbow, Kp.rElbow]) &&
        pose[Kp.lElbow].y < pose.shoulderMid.y + 0.25 * torso &&
        pose[Kp.rElbow].y < pose.shoulderMid.y + 0.25 * torso;
    final archedPosture =
        tags.contains(PoseTag.allFours) ||
        tags.contains(PoseTag.kneeling) ||
        tags.contains(PoseTag.bent) ||
        tags.contains(PoseTag.bentForward) ||
        tags.contains(PoseTag.bentDeep) ||
        tags.contains(PoseTag.lying) ||
        tags.contains(PoseTag.sittingReclined);
    if (pitch != null &&
        pitch > 15 &&
        (pitch >= 35 || archedPosture || elbowsRaisedBack)) {
      tags.add(PoseTag.archedBack);
    } else if (pitch == null &&
        pose[Kp.nose].visible &&
        pose[Kp.nose].y < pose.shoulderMid.y - 0.32 * torso &&
        pose.has([Kp.lElbow, Kp.rElbow]) &&
        pose[Kp.lElbow].y < pose.hipMid.y - 0.55 * torso &&
        pose[Kp.rElbow].y < pose.hipMid.y - 0.55 * torso &&
        (pose.hasHips && pose.shoulderMid.y < pose.hipMid.y)) {
      // Only trigger arched_back without pitch when elbows are pulled back high
      if (pose.has([Kp.lWrist, Kp.rWrist]) &&
          (pose[Kp.lWrist].y < pose[Kp.lElbow].y ||
              dist(pose[Kp.lElbow], pose[Kp.rElbow]) <
                  (shW ?? 0) * 1.15 &&
                  pose[Kp.lElbow].y < pose.shoulderMid.y + 0.25 * torso &&
                  pose[Kp.rElbow].y < pose.shoulderMid.y + 0.25 * torso)) {
        // Avoid triggering on regular standing arms down
        if (pose[Kp.lWrist].y < pose.hipMid.y - 0.1 * torso &&
            pose[Kp.rWrist].y < pose.hipMid.y - 0.1 * torso &&
            !tags.contains(PoseTag.armsUp)) {
          tags.add(PoseTag.archedBack);
        }
      }
    }
  }

  // Lying variants
  final lying = tags.contains(PoseTag.lying);
  if (lying && torso != null && torso > 0) {
    final wideShoulders = shW != null && shW >= 0.45 * torso;
    final narrowShoulders = shW != null && shW < 0.40 * torso;
    final faceUp =
        isFrontal(pose) ||
        (pose.has([Kp.nose, Kp.lEye, Kp.rEye]) &&
            (pose.faceYaw == null || pose.faceYaw!.abs() < 45)) ||
        (exposedChest && !exposedButtocks);
    final faceDown =
        isBack(pose) ||
        (pose.hasShoulders &&
            pose.faceYaw == null &&
            [Kp.nose, Kp.lEye, Kp.rEye].every((i) => pose[i].score < 0.2)) ||
        (exposedButtocks && !exposedChest);
    if (wideShoulders && faceUp) {
      tags.add(PoseTag.lyingSupine);
    } else if (faceDown) {
      tags.add(PoseTag.lyingProne);
    }
    if (isProfile(pose) || narrowShoulders) {
      tags.add(PoseTag.lyingSide);
    }
    for (final (hip, knee, ankle) in _legs) {
      if (pose.has([hip, knee, ankle]) &&
          angle(pose[hip], pose[knee], pose[ankle]) < 125) {
        tags.add(PoseTag.lyingLegsBent);
        break;
      }
    }
    if (pose.hasHips) {
      final thresholdY = pose.hipMid.y - 0.35 * torso;
      for (final idx in const [Kp.lKnee, Kp.rKnee, Kp.lAnkle, Kp.rAnkle]) {
        if (pose[idx].visible && pose[idx].y < thresholdY) {
          tags.add(PoseTag.lyingLegsUp);
          break;
        }
      }
    }
    if (hipW != null && hipW > 0 && pose.hasShoulders && pose.hasHips) {
      final sx = pose.shoulderMid.x - pose.hipMid.x;
      final sy = pose.shoulderMid.y - pose.hipMid.y;
      final len = math.sqrt(sx * sx + sy * sy);
      if (len > 0) {
        final nx = -sy / len;
        final ny = sx / len;
        final kneesSpread =
            pose.has([Kp.lKnee, Kp.rKnee]) &&
            ((pose[Kp.lKnee].x - pose[Kp.rKnee].x) * nx +
                        (pose[Kp.lKnee].y - pose[Kp.rKnee].y) * ny)
                    .abs() >=
                1.45 * hipW;
        final anklesSpread =
            pose.has([Kp.lAnkle, Kp.rAnkle]) &&
            ((pose[Kp.lAnkle].x - pose[Kp.rAnkle].x) * nx +
                        (pose[Kp.lAnkle].y - pose[Kp.rAnkle].y) * ny)
                    .abs() >=
                1.45 * hipW;
        if (kneesSpread || anklesSpread) {
          tags.add(PoseTag.lyingLegsSpread);
        }
      }
    }
  }
  if (!allFours &&
      tilt != null &&
      tilt >= 42 &&
      tilt <= 65 &&
      torso != null &&
      torso > 0 &&
      pose.hasShoulders &&
      pose.hasHips) {
    final supporting = _hasSupportingElbowsOrWrists(pose, torso);
    final horizLegs = _hasHorizontalLegs(pose, torso);
    if (supporting || horizLegs) {
      tags.add(PoseTag.lyingPropped);
    }
  }

  // Orientation detailed
  if (tilt == null || tilt <= 60) {
    final yaw = pose.faceYaw;
    if ((yaw != null && yaw.abs() >= 25 && yaw.abs() <= 60) ||
        (yaw == null &&
            torso != null &&
            shW != null &&
            shW >= 0.35 * torso &&
            shW < 0.60 * torso &&
            (pose[Kp.nose].visible ||
                pose[Kp.lEye].visible ||
                pose[Kp.rEye].visible))) {
      tags.add(PoseTag.threeQuarter);
    }
    if (tags.contains(PoseTag.profile)) {
      if (yaw != null) {
        if (yaw < -60) tags.add(PoseTag.profileLeft);
        if (yaw > 60) tags.add(PoseTag.profileRight);
      } else if (pose.hasShoulders && pose[Kp.nose].visible) {
        if (pose[Kp.nose].x < pose.shoulderMid.x) {
          tags.add(PoseTag.profileLeft);
        } else if (pose[Kp.nose].x > pose.shoulderMid.x) {
          tags.add(PoseTag.profileRight);
        }
      }
    }
    if (torso != null &&
        shW != null &&
        shW < 0.55 * torso &&
        yaw != null &&
        yaw.abs() < 45) {
      tags.add(PoseTag.overShoulder);
    }
  }
  if (torso != null &&
      pose.hasShoulders &&
      pose.hasHips &&
      pose.shoulderMid.y > pose.hipMid.y + 0.25 * torso) {
    tags.add(PoseTag.upsideDown);
  }

  // Legs detailed
  if (pose.legsPossible && hipW != null && hipW > 0) {
    if (pose.has([Kp.lKnee, Kp.rKnee, Kp.lAnkle, Kp.rAnkle])) {
      final kneeSpan = dist(pose[Kp.lKnee], pose[Kp.rKnee]);
      final ankleSpan = dist(pose[Kp.lAnkle], pose[Kp.rAnkle]);
      if (kneeSpan < 0.75 * hipW && ankleSpan < 0.90 * hipW) {
        tags.add(PoseTag.legsTogether);
      }
    }
    final kneesApart =
        pose.has([Kp.lKnee, Kp.rKnee]) &&
        dist(pose[Kp.lKnee], pose[Kp.rKnee]) >= 1.35 * hipW;
    final anklesApart =
        pose.has([Kp.lAnkle, Kp.rAnkle]) &&
        dist(pose[Kp.lAnkle], pose[Kp.rAnkle]) >= 1.60 * hipW;
    if (kneesApart || anklesApart) {
      tags.add(PoseTag.legsApart);
    }
    if (_legsCrossed(pose, torso)) {
      tags.add(PoseTag.legsCrossed);
    }
    if (pose.has([Kp.lHip, Kp.lKnee, Kp.lAnkle, Kp.rHip, Kp.rKnee, Kp.rAnkle])) {
      final lA = angle(pose[Kp.lHip], pose[Kp.lKnee], pose[Kp.lAnkle]);
      final rA = angle(pose[Kp.rHip], pose[Kp.rKnee], pose[Kp.rAnkle]);
      if (lA < 125 && rA < 125) {
        tags.add(PoseTag.kneesBent);
      }
      if (torso != null && torso > 0) {
        if ((lA < 110 &&
                rA > 145 &&
                pose[Kp.rKnee].y - pose[Kp.lKnee].y > 0.25 * torso) ||
            (rA < 110 &&
                lA > 145 &&
                pose[Kp.lKnee].y - pose[Kp.rKnee].y > 0.25 * torso)) {
          tags.add(PoseTag.oneKneeUp);
        }
      }
    }
    if (torso != null && torso > 0 && pose.hasHips) {
      final wideKnees =
          pose.has([Kp.lKnee, Kp.rKnee]) &&
          angle(pose[Kp.lKnee], pose.hipMid, pose[Kp.rKnee]) >= 120;
      final wideAnkles =
          pose.has([Kp.lAnkle, Kp.rAnkle]) &&
          dist(pose[Kp.lAnkle], pose[Kp.rAnkle]) >= 2.4 * torso;
      if (wideKnees || wideAnkles) {
        tags.add(PoseTag.splitsStraddle);
      }
      if (pose.ankleRulesPossible && pose.has([Kp.lAnkle, Kp.rAnkle])) {
        final lHigh = pose[Kp.lAnkle].y < pose.hipMid.y + 0.15 * torso;
        final rHigh = pose[Kp.rAnkle].y < pose.hipMid.y + 0.15 * torso;
        final lDown = pose[Kp.lAnkle].y > pose.hipMid.y + 0.45 * torso;
        final rDown = pose[Kp.rAnkle].y > pose.hipMid.y + 0.45 * torso;
        if ((lHigh && rDown) || (rHigh && lDown)) {
          tags.add(PoseTag.legRaised);
        }
      }
    }
  }

  // Arms detailed
  if (torso != null && torso > 0 && pose.hasShoulders) {
    final headPts = [
      for (final idx in const [Kp.nose, Kp.lEye, Kp.rEye, Kp.lEar, Kp.rEar])
        if (pose[idx].visible) pose[idx],
    ];
    if (headPts.isNotEmpty) {
      for (final wIdx in const [Kp.lWrist, Kp.rWrist]) {
        if (!pose[wIdx].visible) continue;
        if (headPts.any((hp) => dist(pose[wIdx], hp) <= 0.35 * torso)) {
          tags.add(PoseTag.handToFace);
          break;
        }
      }
      if (pose.has([Kp.lElbow, Kp.rElbow, Kp.lWrist, Kp.rWrist])) {
        final refHead = pose[Kp.nose].visible ? pose[Kp.nose] : headPts.first;
        final lNear = headPts.any(
          (hp) => dist(pose[Kp.lWrist], hp) <= 0.45 * torso,
        );
        final rNear = headPts.any(
          (hp) => dist(pose[Kp.rWrist], hp) <= 0.45 * torso,
        );
        final lBent =
            angle(pose[Kp.lShoulder], pose[Kp.lElbow], pose[Kp.lWrist]) < 115;
        final rBent =
            angle(pose[Kp.rShoulder], pose[Kp.rElbow], pose[Kp.rWrist]) < 115;
        final elbowsWider =
            shW != null && dist(pose[Kp.lElbow], pose[Kp.rElbow]) > shW;
        if (lNear &&
            rNear &&
            lBent &&
            rBent &&
            elbowsWider &&
            refHead.visible) {
          tags.add(PoseTag.handsBehindHead);
        }
      }
    }
    if (pose.has([Kp.lWrist, Kp.rWrist])) {
      final lw = pose[Kp.lWrist];
      final rw = pose[Kp.rWrist];
      final ls = pose[Kp.lShoulder];
      final rs = pose[Kp.rShoulder];
      final minY = pose.shoulderMid.y - 0.10 * torso;
      final maxY = (pose.hasHips ? pose.hipMid.y : pose.shoulderMid.y + torso) +
          0.10 * torso;
      if (lw.y >= minY &&
          lw.y <= maxY &&
          rw.y >= minY &&
          rw.y <= maxY &&
          dist(lw, rs) < dist(lw, ls) &&
          dist(rw, ls) < dist(rw, rs)) {
        tags.add(PoseTag.armsCrossed);
      }
      if (dist(lw, rw) < 0.28 * torso &&
          lw.y > pose.shoulderMid.y &&
          rw.y > pose.shoulderMid.y) {
        tags.add(PoseTag.handsTogether);
      }
    }
    if (pose.has([Kp.lElbow, Kp.rElbow, Kp.lWrist, Kp.rWrist]) && shW != null) {
      final lDown =
          pose[Kp.lWrist].y > pose[Kp.lShoulder].y + 0.55 * torso &&
          angle(pose[Kp.lShoulder], pose[Kp.lElbow], pose[Kp.lWrist]) > 145;
      final rDown =
          pose[Kp.rWrist].y > pose[Kp.rShoulder].y + 0.55 * torso &&
          angle(pose[Kp.rShoulder], pose[Kp.rElbow], pose[Kp.rWrist]) > 145;
      if (lDown && rDown && dist(pose[Kp.lWrist], pose[Kp.rWrist]) < 1.6 * shW) {
        tags.add(PoseTag.armsDown);
      }
      if ((lying ||
              allFours ||
              sitting ||
              tags.contains(PoseTag.bent) ||
              tags.contains(PoseTag.lyingPropped)) &&
          pose[Kp.lWrist].y > pose[Kp.lShoulder].y + 0.35 * torso &&
          pose[Kp.rWrist].y > pose[Kp.rShoulder].y + 0.35 * torso &&
          angle(pose[Kp.lShoulder], pose[Kp.lElbow], pose[Kp.lWrist]) > 135 &&
          angle(pose[Kp.rShoulder], pose[Kp.rElbow], pose[Kp.rWrist]) > 135) {
        tags.add(PoseTag.armsSupporting);
      }
    }
    if (pose.legsPossible) {
      var leftOnThigh = false;
      var rightOnThigh = false;
      var leftChecked = false;
      var rightChecked = false;
      if (pose.has([Kp.lHip, Kp.lKnee, Kp.lWrist])) {
        leftChecked = true;
        leftOnThigh =
            pose[Kp.lWrist].y >= pose[Kp.lHip].y - 0.05 * torso &&
            pointToSegmentDist(pose[Kp.lWrist], pose[Kp.lHip], pose[Kp.lKnee]) <=
                0.35 * torso;
      }
      if (pose.has([Kp.rHip, Kp.rKnee, Kp.rWrist])) {
        rightChecked = true;
        rightOnThigh =
            pose[Kp.rWrist].y >= pose[Kp.rHip].y - 0.05 * torso &&
            pointToSegmentDist(pose[Kp.rWrist], pose[Kp.rHip], pose[Kp.rKnee]) <=
                0.35 * torso;
      }
      if ((leftChecked && rightChecked && leftOnThigh && rightOnThigh) ||
          (leftChecked && !rightChecked && leftOnThigh) ||
          (!leftChecked && rightChecked && rightOnThigh)) {
        tags.add(PoseTag.handsOnThighs);
      }
    }
  }

  return tags;
}

Pt? _visibleKneeMid(Pose pose) {
  final l = pose[Kp.lKnee].visible;
  final r = pose[Kp.rKnee].visible;
  if (l && r) return mid(pose[Kp.lKnee], pose[Kp.rKnee]);
  if (l) return pose[Kp.lKnee];
  if (r) return pose[Kp.rKnee];
  return null;
}

bool _anyKneeInRange(Pose pose, double minDeg, double maxDeg) {
  for (final (hip, knee, ankle) in _legs) {
    if (!pose.has([hip, knee, ankle])) continue;
    final a = angle(pose[hip], pose[knee], pose[ankle]);
    if (a >= minDeg && a <= maxDeg) return true;
  }
  return false;
}

bool _legsCrossed(Pose pose, double? torso) {
  if (!pose.legsPossible || !pose.hasHips || torso == null || torso <= 0) {
    return false;
  }
  final hipDx = pose[Kp.lHip].x - pose[Kp.rHip].x;
  if (hipDx.abs() >= 0.15 * torso) {
    if (pose.has([Kp.lAnkle, Kp.rAnkle]) &&
        (pose[Kp.lAnkle].x - pose[Kp.rAnkle].x) * hipDx < 0) {
      return true;
    }
    if (pose.has([Kp.lKnee, Kp.rKnee]) &&
        (pose[Kp.lKnee].x - pose[Kp.rKnee].x) * hipDx < 0) {
      return true;
    }
  }
  if (pose.has([Kp.lAnkle, Kp.rKnee]) &&
      dist(pose[Kp.lAnkle], pose[Kp.rKnee]) < 0.35 * torso) {
    return true;
  }
  if (pose.has([Kp.rAnkle, Kp.lKnee]) &&
      dist(pose[Kp.rAnkle], pose[Kp.lKnee]) < 0.35 * torso) {
    return true;
  }
  return false;
}

bool _isSquatting(Pose pose, double? tilt, double? torso) {
  if (!pose.legsPossible ||
      tilt == null ||
      tilt >= 45 ||
      torso == null ||
      torso <= 0 ||
      !pose.hasHips) {
    return false;
  }
  if (!pose.has([Kp.lKnee, Kp.rKnee, Kp.lAnkle, Kp.rAnkle])) return false;
  final lA = angle(pose[Kp.lHip], pose[Kp.lKnee], pose[Kp.lAnkle]);
  final rA = angle(pose[Kp.rHip], pose[Kp.rKnee], pose[Kp.rAnkle]);
  if (lA >= 85 || rA >= 85) return false;
  final ankleMidY = (pose[Kp.lAnkle].y + pose[Kp.rAnkle].y) / 2;
  return (pose.hipMid.y - ankleMidY).abs() < 0.65 * torso;
}

bool _isKneeling(Pose pose, double? tilt, double? torso) {
  if (!pose.legsPossible ||
      tilt == null ||
      tilt >= 35 ||
      torso == null ||
      torso <= 0 ||
      !pose.hasHips) {
    return false;
  }
  if (!pose.has([Kp.lKnee, Kp.rKnee])) return false;
  for (final (hip, knee) in const [
    (Kp.lHip, Kp.lKnee),
    (Kp.rHip, Kp.rKnee),
  ]) {
    if (pose[knee].y <= pose[hip].y) return false;
    if ((pose[hip].x - pose[knee].x).abs() >= 0.40 * torso) return false;
  }
  var bentUnder95 = false;
  for (final (hip, knee, ankle) in _legs) {
    if (!pose.has([hip, knee, ankle])) continue;
    final a = angle(pose[hip], pose[knee], pose[ankle]);
    if (a < 95 &&
        (pose[ankle].y <= pose[knee].y + 0.20 * torso ||
            (pose[ankle].x - pose[knee].x).abs() > 0.30 * torso)) {
      bentUnder95 = true;
    }
  }
  if (bentUnder95) return true;
  if (!pose[Kp.lAnkle].visible &&
      !pose[Kp.rAnkle].visible &&
      pose.extent == 'knee' &&
      (pose.hipMid.y - _visibleKneeMid(pose)!.y).abs() > 0.55 * torso) {
    return true;
  }
  return false;
}

bool _isAllFours(Pose pose, double? tilt, double? torso) {
  if (!pose.legsPossible ||
      tilt == null ||
      tilt < 50 ||
      torso == null ||
      torso <= 0 ||
      !pose.hasShoulders ||
      !pose.hasHips) {
    return false;
  }
  var kneeOk = false;
  for (final (hip, knee, ankle) in _legs) {
    if (!pose.has([hip, knee, ankle])) continue;
    if (pose[knee].y > pose[hip].y + 0.15 * torso &&
        angle(pose[hip], pose[knee], pose[ankle]) < 125) {
      kneeOk = true;
      break;
    }
  }
  if (!kneeOk) return false;
  for (final (s, w) in const [
    (Kp.lShoulder, Kp.lWrist),
    (Kp.rShoulder, Kp.rWrist),
  ]) {
    if (pose.has([s, w]) && pose[w].y > pose[s].y + 0.15 * torso) {
      return true;
    }
  }
  return false;
}

bool _hasSupportingElbowsOrWrists(Pose pose, double torso) {
  for (final (s, e, w) in const [
    (Kp.lShoulder, Kp.lElbow, Kp.lWrist),
    (Kp.rShoulder, Kp.rElbow, Kp.rWrist),
  ]) {
    if (pose.has([s, e]) && pose[e].y > pose[s].y + 0.20 * torso) return true;
    if (pose.has([s, w]) && pose[w].y > pose[s].y + 0.30 * torso) return true;
  }
  return false;
}

bool _hasHorizontalLegs(Pose pose, double torso) {
  for (final (h, k) in const [(Kp.lHip, Kp.lKnee), (Kp.rHip, Kp.rKnee)]) {
    if (pose.has([h, k]) && (pose[h].y - pose[k].y).abs() < 0.35 * torso) {
      return true;
    }
  }
  return false;
}
