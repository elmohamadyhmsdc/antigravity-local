import 'dart:convert';
import 'dart:typed_data';

import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/domain/pose/pose_auto_clusterer.dart';
import 'package:antigravity_mobile/domain/pose/pose_descriptor.dart';
import 'package:antigravity_mobile/domain/pose/pose_geometry.dart';
import 'package:antigravity_mobile/domain/pose/pose_index.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/seed.dart';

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

Map<int, List<double>> _mirrored(Map<int, List<double>> pts) => {
  for (final e in pts.entries)
    Kp.mirror[e.key]: [1000 - e.value[0], e.value[1]],
};

Map<int, List<double>> _rotated(Map<int, List<double>> pts) => {
  for (final e in pts.entries) e.key: [1500 - e.value[1], e.value[0]],
};

String _kpts(
  Map<int, List<double>> pts, {
  int w = 1000,
  int h = 1500,
  Set<int> faint = const {},
}) => jsonEncode([
  for (var i = 0; i < 17; i++)
    pts.containsKey(i)
        ? [pts[i]![0] / w, pts[i]![1] / h, faint.contains(i) ? 0.1 : 0.9]
        : [0.0, 0.0, 0.0],
]);

void main() {
  group('PoseAutoClusterer DB & lifecycle', () {
    late AppDatabase db;
    late PoseIndex index;
    late PoseAutoClusterer clusterer;
    late int media;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      index = PoseIndex(db);
      clusterer = PoseAutoClusterer(db);
      media = await seedMedia(db, asset: 'p', width: 1000, height: 1500);
    });
    tearDown(() => db.close());

    Future<int> addBody(
      Map<int, List<double>> pts, {
      String extent = 'full',
      int? personId,
      Set<int> faint = const {},
      String? aiSummary,
    }) async {
      final id = await seedBody(
        db,
        mediaId: media,
        personId: personId,
        linkMethod: personId == null ? null : 'manual',
      );
      await (db.update(db.bodies)..where((b) => b.id.equals(id))).write(
        BodiesCompanion(kpts: Value(_kpts(pts, faint: faint)), extent: Value(extent)),
      );
      if (aiSummary != null) {
        await db.customStatement(
          '''INSERT INTO body_pose_semantics (body_id, version, tags_json, summary, updated_at)
             VALUES (?, 1, '["on_bed"]', ?, 100)''',
          [id, aiSummary],
        );
      }
      return id;
    }

    test('separates distinct poses, merges mirrored poses, picks top 4 samples & aiHint', () async {
      // Cluster 1 (standing arms up + mirrored) - 5 bodies
      final armsUp = _moved(_standing(), {
        Kp.lWrist: [680, 220],
        Kp.rWrist: [320, 220],
      });
      final armsUpIds = <int>[];
      for (var i = 0; i < 3; i++) {
        armsUpIds.add(await addBody(armsUp));
      }
      for (var i = 0; i < 2; i++) {
        armsUpIds.add(await addBody(_mirrored(armsUp)));
      }

      // Cluster 2 (standing arms down, back view) - 4 bodies (must NOT merge with frontal!)
      final backIds = <int>[];
      for (var i = 0; i < 4; i++) {
        backIds.add(await addBody(_standing(), faint: {Kp.nose, Kp.lEye, Kp.rEye}));
      }

      // Cluster 3 (lying relaxed) - 4 bodies with AI summary hint
      final lyingRelaxed = _rotated(
        _moved(_standing(), {
          Kp.lKnee: [620, 960],
          Kp.rKnee: [380, 960],
          Kp.lAnkle: [760, 1180],
          Kp.rAnkle: [240, 1180],
        }),
      );
      for (var i = 0; i < 4; i++) {
        await addBody(lyingRelaxed, aiSummary: 'lying relaxed on bed');
      }

      await index.rebuild();
      final progressEvents = <AutoClusterProgress>[];
      final count = await clusterer.rebuild(onProgress: progressEvents.add);
      expect(count, 3);
      expect(progressEvents.last.running, isFalse);

      final standingClusters = await clusterer.listClusters(bucket: 'standing');
      expect(standingClusters, hasLength(2));
      for (final c in standingClusters) {
        expect(c.status, 'unnamed');
        expect(c.sampleBodyIds.length, lessThanOrEqualTo(4));
      }
      final armsUpCluster = standingClusters.firstWhere((c) => c.bodyCount == 5);
      expect(armsUpCluster.sampleBodyIds, hasLength(4));
      expect(armsUpCluster.tags, contains('arms_up'));

      final lyingClusters = await clusterer.listClusters(bucket: 'lying');
      expect(lyingClusters, hasLength(1));
      expect(lyingClusters.single.aiHint, 'lying relaxed on bed');
      expect(lyingClusters.single.tags, contains('on_bed'));
      expect(await clusterer.countClusters(), 3);
      expect(await clusterer.countClusters(bucket: 'standing'), 2);

      // Paginated clusterBodies
      final page = await clusterer.clusterBodies(armsUpCluster.id, limit: 3, offset: 0);
      expect(page.total, 5);
      expect(page.ids, hasLength(3));
    });

    test('excludes already-named pose_categories bodies and promotes 1-tap with removed exclusion', () async {
      final armsSpread = _moved(_standing(), {
        Kp.lElbow: [800, 400],
        Kp.rElbow: [200, 400],
        Kp.lWrist: [950, 400],
        Kp.rWrist: [50, 400],
      });
      final ids = <int>[];
      for (var i = 0; i < 5; i++) {
        ids.add(await addBody(armsSpread));
      }
      await index.rebuild();
      await clusterer.rebuild();

      final clusters = await clusterer.listClusters(bucket: 'standing');
      expect(clusters, hasLength(1));
      final cluster = clusters.single;
      final removedId = ids.last;

      final catId = await clusterer.promoteToNamedPose(
        cluster.id,
        'T-Pose',
        removed: {removedId},
      );
      final cat = await (db.select(db.poseCategories)
            ..where((c) => c.id.equals(catId)))
          .getSingle();
      expect(cat.name, 'T-Pose');

      final matches = await (db.select(db.bodyPoseMatches)
            ..where((m) => m.categoryId.equals(catId)))
          .get();
      expect(matches.where((m) => m.state == 'rejected').map((m) => m.bodyId), [removedId]);
      expect(matches.where((m) => m.state == 'manual'), hasLength(1));
      expect(matches.where((m) => m.state == 'auto'), hasLength(3));

      // Unnamed clusters list no longer shows promoted cluster
      expect(await clusterer.listClusters(bucket: 'standing'), isEmpty);

      // Rebuilding again does not recreate an unnamed cluster for bodies already in pose_categories
      await clusterer.rebuild();
      expect(await clusterer.listClusters(bucket: 'standing'), isEmpty);
    });

    test('dismissCluster survives rebuilds and restoreDismissed brings it back', () async {
      for (var i = 0; i < 4; i++) {
        await addBody(_standing());
      }
      await index.rebuild();
      await clusterer.rebuild();
      final cluster = (await clusterer.listClusters(bucket: 'standing')).single;

      await clusterer.dismissCluster(cluster.id);
      expect(await clusterer.listClusters(bucket: 'standing'), isEmpty);

      // Rebuild must keep it dismissed
      await clusterer.rebuild();
      expect(await clusterer.listClusters(bucket: 'standing'), isEmpty);

      // Restore dismissed
      await clusterer.restoreDismissed(bucket: 'standing');
      await clusterer.rebuild();
      expect(await clusterer.listClusters(bucket: 'standing'), hasLength(1));
    });

    test('mergeClusters combines members and recomputes centroid + top 4 samples', () async {
      final c1Ids = <int>[];
      final c2Ids = <int>[];
      for (var i = 0; i < 3; i++) {
        c1Ids.add(await addBody(_standing()));
      }
      final armsUp = _moved(_standing(), {
        Kp.lWrist: [680, 220],
        Kp.rWrist: [320, 220],
      });
      for (var i = 0; i < 3; i++) {
        c2Ids.add(await addBody(armsUp));
      }
      await index.rebuild();
      await clusterer.rebuild();

      final clusters = await clusterer.listClusters(bucket: 'standing');
      expect(clusters, hasLength(2));
      final targetId = await clusterer.mergeClusters(clusters[1].id, clusters[0].id);

      final remaining = await clusterer.listClusters(bucket: 'standing');
      expect(remaining, hasLength(1));
      expect(remaining.single.id, targetId);
      expect(remaining.single.bodyCount, 6);
      expect(remaining.single.sampleBodyIds, hasLength(4));
    });
  });

  test('scale: clusters 10,000 synthetic 34-d descriptors in < 2000 ms', () {
    final baseStanding = buildPoseFeature(
      Pose([
        for (var i = 0; i < 17; i++)
          Pt(_standing()[i]![0], _standing()[i]![1], 0.9),
      ], extent: 'full'),
    )!;
    final prototypes = <PoseFeature>[];
    for (var k = 0; k < 10; k++) {
      final d = Float32List.fromList(baseStanding.data);
      // Perturb arm & knee positions distinctly for 10 pose shapes
      d[2 * Kp.lElbow + 1] += (k - 5) * 0.30;
      d[2 * Kp.rElbow + 1] += (k - 5) * 0.30;
      d[2 * Kp.lWrist + 1] += (k - 5) * 0.50;
      d[2 * Kp.rWrist + 1] += (k - 5) * 0.50;
      d[2 * Kp.lKnee + 1] += (k % 3) * 0.40;
      d[2 * Kp.lAnkle + 1] += (k % 3) * 0.40;
      prototypes.add(PoseFeature(d, baseStanding.mask, 'torso'));
    }

    final inputs = <AutoClusterInput>[];
    for (var i = 0; i < 10000; i++) {
      final p = prototypes[i % 10];
      final d = Float32List.fromList(p.data);
      // Tiny realistic jitter
      final jitter = ((i % 7) - 3) * 0.005;
      d[2 * Kp.lWrist] += jitter;
      inputs.add(
        AutoClusterInput(
          bodyId: i + 1,
          feature: PoseFeature(d, p.mask, 'torso'),
          tags: {'standing', 'frontal'},
        ),
      );
    }

    final sw = Stopwatch()..start();
    final result = clusterPoseBucket(inputs);
    sw.stop();

    expect(sw.elapsedMilliseconds, lessThan(2000));
    expect(result.length, 10);
    expect(
      result.fold<int>(0, (s, c) => s + c.members.length),
      10000,
    );
  });
}
