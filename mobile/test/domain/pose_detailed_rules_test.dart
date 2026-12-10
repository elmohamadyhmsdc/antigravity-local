import 'package:antigravity_mobile/domain/pose/pose_geometry.dart';
import 'package:antigravity_mobile/domain/pose/pose_rules.dart';
import 'package:flutter_test/flutter_test.dart';

Map<int, List<double>> _standing() => {
  Kp.nose: [500, 300],
  Kp.lEye: [530, 280],
  Kp.rEye: [470, 280],
  Kp.lEar: [560, 290],
  Kp.rEar: [440, 290],
  Kp.lShoulder: [650, 400],
  Kp.rShoulder: [350, 400],
  Kp.lElbow: [670, 550],
  Kp.rElbow: [330, 550],
  Kp.lWrist: [680, 700],
  Kp.rWrist: [320, 700],
  Kp.lHip: [560, 800],
  Kp.rHip: [440, 800],
  Kp.lKnee: [560, 1050],
  Kp.rKnee: [440, 1050],
  Kp.lAnkle: [560, 1300],
  Kp.rAnkle: [440, 1300],
};

Map<int, List<double>> _moved(
  Map<int, List<double>> base,
  Map<int, List<double>> changes,
) => {...base, ...changes};

Map<int, List<double>> _rotated(Map<int, List<double>> pts) => {
  for (final e in pts.entries) e.key: [1500 - e.value[1], e.value[0]],
};

Pose _pose(
  Map<int, List<double>> pts, {
  String? extent = 'full',
  double? yaw,
  double? roll,
  double? pitch,
  Set<int> hidden = const {},
  Set<int> faint = const {},
}) => Pose(
  [
    for (var i = 0; i < 17; i++)
      pts.containsKey(i)
          ? Pt(
              pts[i]![0],
              pts[i]![1],
              hidden.contains(i) ? 0.0 : (faint.contains(i) ? 0.1 : 0.9),
            )
          : const Pt(0, 0, 0),
  ],
  extent: extent,
  faceYaw: yaw,
  faceRoll: roll,
  facePitch: pitch,
);

void main() {
  group('standing variants', () {
    test('standing_straight vs standing_wide vs standing_leaning', () {
      final straight = _pose(_standing());
      expect(
        detailedPoseTags(straight),
        containsAll([PoseTag.standing, PoseTag.standingStraight]),
      );
      expect(detailedPoseTags(straight), isNot(contains(PoseTag.standingWide)));

      // hipWidth = 120; >= 1.55 * 120 = 186
      final wide = _pose(
        _moved(_standing(), {
          Kp.lKnee: [620, 1050],
          Kp.rKnee: [380, 1050],
          Kp.lAnkle: [660, 1300],
          Kp.rAnkle: [340, 1300],
        }),
      );
      expect(
        detailedPoseTags(wide),
        containsAll([PoseTag.standing, PoseTag.standingWide, PoseTag.legsApart]),
      );

      // Spine tilted 15 deg (between 10 and 25) -> standing_leaning
      final leaning = _pose(
        _moved(_standing(), {
          Kp.lShoulder: [760, 400],
          Kp.rShoulder: [460, 400],
          Kp.nose: [610, 300],
          Kp.lEye: [640, 280],
          Kp.rEye: [580, 280],
          Kp.lEar: [670, 290],
          Kp.rEar: [550, 290],
        }),
      );
      expect(
        detailedPoseTags(leaning),
        containsAll([PoseTag.standing, PoseTag.standingLeaning]),
      );
    });

    test('standing_stride and standing_one_leg', () {
      // Stride: wide ankle span (> 0.55 * legLen ~ 275) + one knee bent (115..165)
      final stride = _pose(
        _moved(_standing(), {
          Kp.lKnee: [720, 1000],
          Kp.lAnkle: [740, 1280],
          Kp.rAnkle: [380, 1300],
        }),
      );
      expect(detailedPoseTags(stride), contains(PoseTag.standingStride));

      // One leg raised: r leg straight, l ankle raised > 0.30 * 400 = 120 above standing ankle
      final oneLeg = _pose(
        _moved(_standing(), {
          Kp.lKnee: [640, 960],
          Kp.lAnkle: [610, 1140],
        }),
      );
      expect(detailedPoseTags(oneLeg), contains(PoseTag.standingOneLeg));
    });
  });

  group('sitting variants', () {
    test('sitting_upright, sitting_reclined, sitting_forward, sitting_legs_apart, sitting_legs_crossed, sitting_floor', () {
      // Upright side-ish sitting
      final upright = _pose(
        _moved(_standing(), {
          Kp.lKnee: [800, 820],
          Kp.rKnee: [700, 820],
          Kp.lAnkle: [800, 1080],
          Kp.rAnkle: [700, 1080],
        }),
      );
      expect(
        detailedPoseTags(upright),
        containsAll([PoseTag.sitting, PoseTag.sittingUpright]),
      );

      // Sitting legs apart: knee span >= 1.45 * 120 = 174
      final legsApart = _pose(
        _moved(_standing(), {
          Kp.lKnee: [680, 890],
          Kp.rKnee: [320, 890],
          Kp.lAnkle: [690, 1220],
          Kp.rAnkle: [310, 1220],
        }),
      );
      expect(
        detailedPoseTags(legsApart),
        containsAll([PoseTag.sitting, PoseTag.sittingLegsApart, PoseTag.legsApart]),
      );

      // Sitting legs crossed: lAnkle (410) left of rAnkle (590) when lHip (560) > rHip (440)
      final legsCrossed = _pose(
        _moved(_standing(), {
          Kp.lKnee: [530, 880],
          Kp.rKnee: [470, 880],
          Kp.lAnkle: [410, 1180],
          Kp.rAnkle: [590, 1180],
        }),
      );
      expect(
        detailedPoseTags(legsCrossed),
        containsAll([PoseTag.sitting, PoseTag.sittingLegsCrossed, PoseTag.legsCrossed]),
      );

      // Sitting on floor: ankles near hipMid.y (800) within 0.45 * 400 = 180
      final floor = _pose(
        _moved(_standing(), {
          Kp.lKnee: [720, 820],
          Kp.rKnee: [680, 820],
          Kp.lAnkle: [690, 960],
          Kp.rAnkle: [650, 960],
        }),
      );
      expect(
        detailedPoseTags(floor),
        containsAll([PoseTag.sitting, PoseTag.sittingFloor]),
      );

      // Sitting reclined: 15 <= phi < 45, shoulders behind hips (away from knees)
      final reclined = _pose(
        _moved(_standing(), {
          Kp.lShoulder: [470, 440],
          Kp.rShoulder: [170, 440],
          Kp.nose: [320, 340],
          Kp.lEye: [350, 320],
          Kp.rEye: [290, 320],
          Kp.lEar: [380, 330],
          Kp.rEar: [260, 330],
          Kp.lKnee: [800, 830],
          Kp.rKnee: [700, 830],
          Kp.lAnkle: [800, 1080],
          Kp.rAnkle: [700, 1080],
        }),
      );
      expect(detailedPoseTags(reclined), contains(PoseTag.sittingReclined));

      // Sitting forward: 15 <= phi < 35, shoulders leaning toward knees
      final forward = _pose(
        _moved(_standing(), {
          Kp.lShoulder: [820, 440],
          Kp.rShoulder: [520, 440],
          Kp.nose: [670, 340],
          Kp.lEye: [700, 320],
          Kp.rEye: [640, 320],
          Kp.lEar: [730, 330],
          Kp.rEar: [610, 330],
          Kp.lKnee: [800, 830],
          Kp.rKnee: [700, 830],
          Kp.lAnkle: [800, 1080],
          Kp.rAnkle: [700, 1080],
        }),
      );
      expect(
        detailedPoseTags(forward),
        containsAll([PoseTag.sitting, PoseTag.sittingForward]),
      );
    });
  });

  group('lying variants', () {
    test('lying_supine, lying_prone, lying_side, lying_propped, lying_legs_bent, lying_legs_up, lying_legs_spread', () {
      // Rotated standing: spine horizontal; torso = 400, shoulderWidth = 300 (>= 0.45 * 400)
      final supine = _pose(_rotated(_standing()), yaw: 0);
      expect(
        detailedPoseTags(supine, exposedChest: true),
        containsAll([PoseTag.lying, PoseTag.lyingSupine]),
      );

      final prone = _pose(
        _rotated(_standing()),
        faint: {Kp.nose, Kp.lEye, Kp.rEye},
      );
      expect(
        detailedPoseTags(prone, exposedButtocks: true),
        containsAll([PoseTag.lying, PoseTag.lyingProne]),
      );

      final side = _pose(
        _rotated(
          _moved(_standing(), {
            Kp.lShoulder: [540, 400],
            Kp.rShoulder: [460, 400],
          }),
        ),
        yaw: 80,
      );
      expect(
        detailedPoseTags(side),
        containsAll([PoseTag.lying, PoseTag.lyingSide]),
      );

      // Propped: 42 <= phi <= 65 with elbows supporting below shoulders
      final propped = _pose(
        _moved(_standing(), {
          Kp.lShoulder: [300, 560],
          Kp.rShoulder: [180, 560],
          Kp.lElbow: [280, 740],
          Kp.rElbow: [160, 740],
          Kp.lWrist: [340, 790],
          Kp.rWrist: [220, 790],
          Kp.lHip: [580, 800],
          Kp.rHip: [500, 800],
          Kp.lKnee: [830, 810],
          Kp.rKnee: [830, 770],
          Kp.lAnkle: [1080, 810],
          Kp.rAnkle: [1080, 770],
        }),
      );
      expect(detailedPoseTags(propped), contains(PoseTag.lyingPropped));

      // Lying legs bent, legs up, legs spread
      final legsUpSpread = _pose(
        _rotated(
          _moved(_standing(), {
            Kp.lKnee: [750, 900],
            Kp.rKnee: [250, 900],
            Kp.lAnkle: [560, 1180],
            Kp.rAnkle: [440, 1180],
          }),
        ),
      );
      expect(
        detailedPoseTags(legsUpSpread),
        containsAll([PoseTag.lying, PoseTag.lyingLegsBent, PoseTag.lyingLegsSpread]),
      );

      // Legs strictly higher in image y than hipMid.y - 0.35 * torso
      final legsUp = _pose(
        _moved(_rotated(_standing()), {
          Kp.lKnee: [250, 320],
          Kp.lAnkle: [250, 140],
        }),
      );
      expect(detailedPoseTags(legsUp), contains(PoseTag.lyingLegsUp));
    });
  });

  group('low & bending variants', () {
    test('squatting, kneeling, all_fours, bent_forward, bent_deep, arched_back', () {
      // Squatting: knees < 85, hipMid.y near ankleMid.y (< 0.65 * torso), phi < 45
      final squat = _pose(
        _moved(_standing(), {
          Kp.lHip: [560, 800],
          Kp.rHip: [440, 800],
          Kp.lKnee: [680, 780],
          Kp.rKnee: [320, 780],
          Kp.lAnkle: [580, 960],
          Kp.rAnkle: [420, 960],
        }),
      );
      expect(detailedPoseTags(squat), contains(PoseTag.squatting));

      // Kneeling: upright torso, vertical thighs, knees bent < 95, ankles tucked behind/near hip or unseen
      final kneel = _pose(
        _moved(_standing(), {
          Kp.lHip: [560, 800],
          Kp.rHip: [440, 800],
          Kp.lKnee: [560, 1080],
          Kp.rKnee: [440, 1080],
          Kp.lAnkle: [780, 1040],
          Kp.rAnkle: [660, 1040],
        }),
      );
      expect(detailedPoseTags(kneel), contains(PoseTag.kneeling));

      // All fours: phi >= 50, knees below hips, knee bent < 125, wrists below shoulders
      final allFours = _pose({
        Kp.nose: [260, 620],
        Kp.lEye: [260, 600],
        Kp.rEye: [240, 600],
        Kp.lEar: [290, 590],
        Kp.rEar: [270, 590],
        Kp.lShoulder: [360, 580],
        Kp.rShoulder: [340, 600],
        Kp.lElbow: [360, 740],
        Kp.rElbow: [340, 760],
        Kp.lWrist: [360, 900],
        Kp.rWrist: [340, 920],
        Kp.lHip: [740, 620],
        Kp.rHip: [720, 640],
        Kp.lKnee: [740, 900],
        Kp.rKnee: [720, 920],
        Kp.lAnkle: [920, 920],
        Kp.rAnkle: [900, 940],
      });
      expect(detailedPoseTags(allFours), contains(PoseTag.allFours));

      // Bent forward & bent deep
      final bentFwd = _pose(
        _moved(_standing(), {
          Kp.lShoulder: [880, 600],
          Kp.rShoulder: [720, 600],
          Kp.nose: [800, 520],
          Kp.lEye: [820, 510],
          Kp.rEye: [780, 510],
          Kp.lEar: [840, 515],
          Kp.rEar: [760, 515],
        }),
      );
      expect(
        detailedPoseTags(bentFwd),
        containsAll([PoseTag.bent, PoseTag.bentForward]),
      );

      final bentDeep = _pose(
        _moved(_standing(), {
          Kp.lShoulder: [920, 820],
          Kp.rShoulder: [840, 820],
          Kp.nose: [880, 770],
          Kp.lEye: [900, 760],
          Kp.rEye: [860, 760],
          Kp.lEar: [910, 765],
          Kp.rEar: [850, 765],
        }),
      );
      expect(detailedPoseTags(bentDeep), contains(PoseTag.bentDeep));

      // Arched back: pitch > 15 and arms pulled back
      final arched = _pose(
        _moved(_standing(), {
          Kp.lElbow: [680, 460],
          Kp.rElbow: [320, 460],
          Kp.lWrist: [660, 600],
          Kp.rWrist: [340, 600],
        }),
        pitch: 24,
      );
      expect(detailedPoseTags(arched), contains(PoseTag.archedBack));
      // Plain standing looking slightly up (> 15 deg) must NOT falsely trigger arched_back
      expect(
        detailedPoseTags(_pose(_standing(), pitch: 20)),
        isNot(contains(PoseTag.archedBack)),
      );
    });
  });

  group('orientation, legs, arms, framing & backward compatibility', () {
    test('orientation: three_quarter, profile_left, profile_right, over_shoulder, upside_down', () {
      expect(
        detailedPoseTags(_pose(_standing(), yaw: 38)),
        contains(PoseTag.threeQuarter),
      );
      expect(
        detailedPoseTags(_pose(_standing(), yaw: -75)),
        containsAll([PoseTag.profile, PoseTag.profileLeft]),
      );
      expect(
        detailedPoseTags(_pose(_standing(), yaw: 75)),
        containsAll([PoseTag.profile, PoseTag.profileRight]),
      );

      // Over shoulder: narrow shoulders (< 0.55 * torso) + face yaw looking toward camera (|yaw| < 45)
      final overShoulder = _pose(
        _moved(_standing(), {
          Kp.lShoulder: [570, 400],
          Kp.rShoulder: [430, 400],
        }),
        yaw: 15,
      );
      expect(detailedPoseTags(overShoulder), contains(PoseTag.overShoulder));

      // Upside down: shoulders well below hips
      final upsideDown = _pose({
        for (final e in _standing().entries)
          e.key: [e.value[0], 1600 - e.value[1]],
      });
      expect(detailedPoseTags(upsideDown), contains(PoseTag.upsideDown));
    });

    test('legs: legs_together, legs_apart, legs_crossed, knees_bent, one_knee_up, splits_straddle, leg_raised', () {
      // legs_together: kneeSpan < 0.75 * 120 = 90, ankleSpan < 0.90 * 120 = 108
      final together = _pose(
        _moved(_standing(), {
          Kp.lKnee: [525, 1050],
          Kp.rKnee: [475, 1050],
          Kp.lAnkle: [525, 1300],
          Kp.rAnkle: [475, 1300],
        }),
      );
      expect(detailedPoseTags(together), contains(PoseTag.legsTogether));

      // one_knee_up
      final oneKneeUp = _pose(
        _moved(_standing(), {
          Kp.lKnee: [620, 820],
          Kp.lAnkle: [580, 1080],
        }),
      );
      expect(detailedPoseTags(oneKneeUp), contains(PoseTag.oneKneeUp));

      // splits_straddle + leg_raised
      final splits = _pose(
        _moved(_standing(), {
          Kp.lKnee: [820, 920],
          Kp.rKnee: [180, 920],
          Kp.lAnkle: [1060, 960],
          Kp.rAnkle: [-60, 960],
        }),
      );
      expect(detailedPoseTags(splits), contains(PoseTag.splitsStraddle));

      final legRaised = _pose(
        _moved(_standing(), {
          Kp.lKnee: [700, 740],
          Kp.lAnkle: [880, 720],
        }),
      );
      expect(detailedPoseTags(legRaised), contains(PoseTag.legRaised));
    });

    test('arms: hands_behind_head, arms_crossed, hand_to_face, hands_together, arms_down, hands_on_thighs, arms_supporting', () {
      // hands_behind_head
      final behindHead = _pose(
        _moved(_standing(), {
          Kp.lElbow: [780, 320],
          Kp.rElbow: [220, 320],
          Kp.lWrist: [560, 290],
          Kp.rWrist: [440, 290],
        }),
      );
      expect(
        detailedPoseTags(behindHead),
        containsAll([PoseTag.handsBehindHead, PoseTag.handToFace]),
      );

      // arms_crossed
      final crossed = _pose(
        _moved(_standing(), {
          Kp.lElbow: [700, 560],
          Kp.rElbow: [300, 560],
          Kp.lWrist: [380, 540],
          Kp.rWrist: [620, 540],
        }),
      );
      expect(detailedPoseTags(crossed), contains(PoseTag.armsCrossed));

      // hands_together
      final together = _pose(
        _moved(_standing(), {
          Kp.lWrist: [520, 680],
          Kp.rWrist: [480, 680],
        }),
      );
      expect(detailedPoseTags(together), contains(PoseTag.handsTogether));

      // arms_down on default standing
      expect(detailedPoseTags(_pose(_standing())), contains(PoseTag.armsDown));

      // hands_on_thighs
      final onThighs = _pose(
        _moved(_standing(), {
          Kp.lWrist: [580, 1020],
          Kp.rWrist: [420, 1020],
        }),
      );
      expect(detailedPoseTags(onThighs), contains(PoseTag.handsOnThighs));

      // arms_supporting (in sitting with straight arms braced downward)
      final supporting = _pose(
        _moved(_standing(), {
          Kp.lElbow: [700, 620],
          Kp.rElbow: [300, 620],
          Kp.lWrist: [740, 840],
          Kp.rWrist: [260, 840],
          Kp.lKnee: [800, 820],
          Kp.rKnee: [700, 820],
          Kp.lAnkle: [800, 1080],
          Kp.rAnkle: [700, 1080],
        }),
      );
      expect(detailedPoseTags(supporting), contains(PoseTag.armsSupporting));
    });

    test('framing extent tags and visibility gating + tierATags compatibility', () {
      expect(
        detailedPoseTags(_pose(_standing(), extent: 'full')),
        contains(PoseTag.extentFull),
      );
      expect(
        detailedPoseTags(_pose(_standing(), extent: 'knee')),
        contains(PoseTag.extentKnee),
      );
      expect(
        detailedPoseTags(_pose(_standing(), extent: 'upper')),
        contains(PoseTag.extentUpper),
      );
      expect(
        detailedPoseTags(_pose(_standing(), extent: 'partial')),
        contains(PoseTag.extentCloseup),
      );
      expect(
        detailedPoseTags(_pose(_standing(), extent: 'head')),
        contains(PoseTag.extentCloseup),
      );

      // Missing ankles/knees never trigger leg sub-tags
      final upperOnly = _pose(
        _standing(),
        extent: 'upper',
        hidden: {Kp.lKnee, Kp.rKnee, Kp.lAnkle, Kp.rAnkle},
      );
      final upperTags = detailedPoseTags(upperOnly);
      expect(upperTags.where(PoseTag.legsDetailed.contains), isEmpty);
      expect(upperTags, isNot(contains(PoseTag.standing)));

      // Backward compatibility: tierATags still returns ONLY original 11 Tier-A tags
      final tierA = tierATags(_pose(_standing()));
      expect(tierA, {PoseTag.standing, PoseTag.frontal});
      expect(tierA.every(PoseTag.all.contains), isTrue);
    });
  });
}
