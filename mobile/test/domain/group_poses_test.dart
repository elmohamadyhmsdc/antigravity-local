// Roadmap section 4 (Tier A): group photo, side-by-side lineup, all facing the camera - photos only.

import 'dart:convert';

import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/domain/pose/group_poses.dart';
import 'package:antigravity_mobile/domain/pose/pose_geometry.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/seed.dart';

/// A standing person whose shoulders are at [shoulderY] and whose torso is 400 px, centred at [cx].
Pose person(double cx, double shoulderY) => Pose([
  for (var i = 0; i < 17; i++)
    switch (i) {
      5 => Pt(cx + 150, shoulderY, 0.9),
      6 => Pt(cx - 150, shoulderY, 0.9),
      11 => Pt(cx + 60, shoulderY + 400, 0.9),
      12 => Pt(cx - 60, shoulderY + 400, 0.9),
      _ => const Pt(0, 0, 0),
    },
]);

GroupMember member(
  double cx,
  double shoulderY, {
  double? yaw,
  double width = 0.2,
}) => GroupMember(
  box: (x: cx / 1000 - width / 2, y: shoulderY / 1500, w: width, h: 0.5),
  pose: person(cx, shoulderY),
  faceYaw: yaw,
);

void main() {
  group('rules', () {
    test('a group needs three bodies', () {
      expect(
        multiPersonTags([member(200, 400), member(500, 400)]),
        isNot(contains(GroupTag.group)),
      );
      expect(
        multiPersonTags([member(200, 400), member(500, 400), member(800, 400)]),
        contains(GroupTag.group),
      );
    });

    test(
      'a lineup: shoulders level (within 0.3 of the median torso) and boxes apart',
      () {
        expect(
          multiPersonTags([member(200, 400), member(500, 450)]),
          contains(GroupTag.lineup),
        );
        expect(
          multiPersonTags([member(200, 400), member(500, 700)]),
          isNot(contains(GroupTag.lineup)),
          reason: '300 px apart > 0.3 x 400',
        );
        expect(
          multiPersonTags([member(500, 400), member(520, 400)]),
          isNot(contains(GroupTag.lineup)),
          reason: 'boxes overlap',
        );
        final noPose = GroupMember(box: (x: 0.7, y: 0.2, w: 0.2, h: 0.5));
        expect(
          multiPersonTags([member(200, 400), noPose]),
          isNot(contains(GroupTag.lineup)),
          reason: 'no shoulders: no answer',
        );
      },
    );

    test('all facing needs a face looking at the camera on EVERY body', () {
      expect(
        multiPersonTags([member(200, 400, yaw: 5), member(600, 400, yaw: -12)]),
        contains(GroupTag.allFacing),
      );
      expect(
        multiPersonTags([member(200, 400, yaw: 5), member(600, 400, yaw: 40)]),
        isNot(contains(GroupTag.allFacing)),
      );
      expect(
        multiPersonTags([member(200, 400, yaw: 5), member(600, 400)]),
        isNot(contains(GroupTag.allFacing)),
        reason: 'a missing face hides it',
      );
    });

    test('one body has no multi-person tag', () {
      expect(multiPersonTags([member(200, 400, yaw: 0)]), isEmpty);
    });

    test('duo requires exactly two bodies', () {
      expect(
        multiPersonTags([member(200, 400), member(500, 400)]),
        contains(GroupTag.duo),
      );
      expect(
        multiPersonTags([member(200, 400), member(500, 400), member(800, 400)]),
        isNot(contains(GroupTag.duo)),
      );
    });

    test('close_contact triggers on overlapping boxes or close torso centers', () {
      // Overlapping boxes (IoU > 0.25)
      expect(
        multiPersonTags([
          member(450, 400, width: 0.3),
          member(510, 400, width: 0.3),
        ]),
        contains(GroupTag.closeContact),
      );
      // Close torso centers (< 0.85 * medianTorso = 340) even with narrower boxes
      expect(
        multiPersonTags([
          member(400, 400, width: 0.08),
          member(650, 400, width: 0.08),
        ]),
        contains(GroupTag.closeContact),
      );
      // Far apart -> no close_contact
      expect(
        multiPersonTags([
          member(200, 400, width: 0.1),
          member(800, 400, width: 0.1),
        ]),
        isNot(contains(GroupTag.closeContact)),
      );
    });

    test('side_by_side_sitting and mixed_heights use pose posture rules', () {
      Pose fullBody(double cx, {required bool sitting}) {
        final pts = <int, List<double>>{
          Kp.nose: [cx, 300],
          Kp.lEye: [cx + 30, 280],
          Kp.rEye: [cx - 30, 280],
          Kp.lEar: [cx + 60, 290],
          Kp.rEar: [cx - 60, 290],
          Kp.lShoulder: [cx + 150, 400],
          Kp.rShoulder: [cx - 150, 400],
          Kp.lHip: [cx + 60, 800],
          Kp.rHip: [cx - 60, 800],
          Kp.lKnee: sitting ? [cx + 220, 820] : [cx + 60, 1050],
          Kp.rKnee: sitting ? [cx + 140, 820] : [cx - 60, 1050],
          Kp.lAnkle: sitting ? [cx + 220, 1080] : [cx + 60, 1300],
          Kp.rAnkle: sitting ? [cx + 140, 1080] : [cx - 60, 1300],
        };
        return Pose([
          for (var i = 0; i < 17; i++)
            pts.containsKey(i) ? Pt(pts[i]![0], pts[i]![1], 0.9) : const Pt(0, 0, 0),
        ], extent: 'full');
      }

      final sit1 = GroupMember(
        box: (x: 0.1, y: 0.2, w: 0.2, h: 0.6),
        pose: fullBody(200, sitting: true),
      );
      final sit2 = GroupMember(
        box: (x: 0.6, y: 0.2, w: 0.2, h: 0.6),
        pose: fullBody(700, sitting: true),
      );
      final stand1 = GroupMember(
        box: (x: 0.6, y: 0.2, w: 0.2, h: 0.7),
        pose: fullBody(700, sitting: false),
      );

      expect(
        multiPersonTags([sit1, sit2]),
        contains(GroupTag.sideBySideSitting),
      );
      expect(
        multiPersonTags([sit1, sit2]),
        isNot(contains(GroupTag.mixedHeights)),
      );
      expect(
        multiPersonTags([sit1, stand1]),
        contains(GroupTag.mixedHeights),
      );
      expect(
        multiPersonTags([sit1, stand1]),
        isNot(contains(GroupTag.sideBySideSitting)),
      );
    });

    test('facing_each_other and one_behind_other', () {
      // Left person (cx=300) looking right (yaw > 25), right person (cx=700) looking left (yaw < -25)
      expect(
        multiPersonTags([
          member(300, 400, yaw: 65),
          member(700, 400, yaw: -65),
        ]),
        contains(GroupTag.facingEachOther),
      );
      // Looking away from each other -> NOT facing_each_other
      expect(
        multiPersonTags([
          member(300, 400, yaw: -65),
          member(700, 400, yaw: 65),
        ]),
        isNot(contains(GroupTag.facingEachOther)),
      );
      // one_behind_other: horizontal overlap > 0.45 of min width and vertical shoulder offset > 0.20 * medianTorso
      expect(
        multiPersonTags([
          member(500, 350, width: 0.2),
          member(520, 500, width: 0.2),
        ]),
        contains(GroupTag.oneBehindOther),
      );
      // Missing keypoints never falsely emit interaction tags
      final noPoseA = GroupMember(box: (x: 0.1, y: 0.2, w: 0.2, h: 0.5));
      final noPoseB = GroupMember(box: (x: 0.7, y: 0.2, w: 0.2, h: 0.5));
      expect(
        multiPersonTags([noPoseA, noPoseB]),
        equals({GroupTag.duo}),
      );
      // Mixed shoulder visibility (one has pixel pose, one only has normalized box) must not invert left/right
      final leftWithPose = member(200, 400, yaw: 65);
      final rightBoxOnly = GroupMember(
        box: (x: 0.7, y: 0.2, w: 0.2, h: 0.5),
        faceYaw: -65,
      );
      expect(
        multiPersonTags([leftWithPose, rightBoxOnly]),
        contains(GroupTag.facingEachOther),
      );
      expect(
        multiPersonTags([
          member(200, 400, yaw: -65),
          GroupMember(box: (x: 0.7, y: 0.2, w: 0.2, h: 0.5), faceYaw: 65),
        ]),
        isNot(contains(GroupTag.facingEachOther)),
      );
    });
  });

  group('photos', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    String kpts(Pose p) => jsonEncode([
      for (final k in p.points) [k.x / 1000, k.y / 1500, k.score],
    ]);

    Future<void> body(int media, Pose p, {int? face, int? frame}) async {
      final id = await seedBody(
        db,
        mediaId: media,
        faceId: face,
        frameNumber: frame,
      );
      await (db.update(db.bodies)..where((b) => b.id.equals(id))).write(
        BodiesCompanion(
          kpts: Value(kpts(p)),
          bboxX: Value((p[5].x - 200) / 1000 - 0.05),
          bboxY: Value(p[5].y / 1500),
          bboxW: const Value(0.1),
          bboxH: const Value(0.5),
        ),
      );
    }

    test(
      'photos with several bodies get their tags; videos and single bodies do not',
      () async {
        final trio = await seedMedia(
          db,
          asset: 'trio',
          width: 1000,
          height: 1500,
        );
        await body(trio, person(200, 400));
        await body(trio, person(500, 400));
        await body(trio, person(800, 400));
        final pair = await seedMedia(
          db,
          asset: 'pair',
          width: 1000,
          height: 1500,
        );
        await body(pair, person(250, 400));
        await body(pair, person(700, 900));
        final single = await seedMedia(
          db,
          asset: 'single',
          width: 1000,
          height: 1500,
        );
        await body(single, person(500, 400));
        final video = await seedMedia(
          db,
          asset: 'v',
          kind: 'video',
          width: 1000,
          height: 1500,
        );
        await body(video, person(200, 400), frame: 0);
        await body(video, person(500, 400), frame: 0);

        final photos = GroupPhotos(db);
        final tags = await photos.tagsByPhoto();
        expect(tags.keys, containsAll([trio, pair]));
        expect(tags[pair], contains(GroupTag.duo));
        expect(tags[trio], containsAll([GroupTag.group, GroupTag.lineup]));
        expect(await photos.photosWith(GroupTag.group), [trio]);
        expect(await photos.photosWith(GroupTag.allFacing), isEmpty);
        expect((await photos.counts())[GroupTag.group], 1);
      },
    );

    test('face yaw comes from the linked face', () async {
      final media = await seedMedia(
        db,
        asset: 'faces',
        width: 1000,
        height: 1500,
      );
      final f1 = await seedFace(db, mediaId: media);
      final f2 = await seedFace(db, mediaId: media);
      await db.customStatement('UPDATE faces SET yaw = 4 WHERE id = $f1');
      await db.customStatement('UPDATE faces SET yaw = -9 WHERE id = $f2');
      await body(media, person(250, 400), face: f1);
      await body(media, person(700, 400), face: f2);
      expect(await GroupPhotos(db).photosWith(GroupTag.allFacing), [media]);
    });
  });
}
