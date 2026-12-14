import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:antigravity_mobile/data/api/dtos/embedding.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/files/file_store.dart';
import 'package:antigravity_mobile/data/index/embedding_index.dart';
import 'package:antigravity_mobile/data/repositories/app_settings.dart';
import 'package:antigravity_mobile/data/repositories/people_repository.dart';
import 'package:antigravity_mobile/domain/grouping/grouping_inputs.dart';
import 'package:antigravity_mobile/domain/grouping/person_collector_service.dart';
import 'package:antigravity_mobile/domain/grouping/verified_body_matcher.dart';
import 'package:antigravity_mobile/domain/identity/identity_fingerprint_service.dart';
import 'package:antigravity_mobile/domain/pose/pose_index.dart';
import 'package:antigravity_mobile/domain/scan/photo_result_store.dart';
import 'package:antigravity_mobile/domain/scan/redetect.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/seed.dart';

Float32List _charVec(int seed) {
  final r = math.Random(seed);
  final v = Float32List(characterEmbeddingDim);
  var sum = 0.0;
  for (var i = 0; i < characterEmbeddingDim; i++) {
    final x = r.nextDouble() * 2 - 1;
    v[i] = x;
    sum += x * x;
  }
  final inv = 1.0 / math.sqrt(sum);
  for (var i = 0; i < characterEmbeddingDim; i++) {
    v[i] *= inv;
  }
  return v;
}

Float32List _ortho(Float32List basis, int seed) {
  final raw = unitVec(seed);
  final proj = dot(raw, basis);
  final out = Float32List(embeddingDim);
  var sum = 0.0;
  for (var i = 0; i < embeddingDim; i++) {
    out[i] = raw[i] - proj * basis[i];
    sum += out[i] * out[i];
  }
  final inv = 1.0 / math.sqrt(sum);
  for (var i = 0; i < embeddingDim; i++) {
    out[i] *= inv;
  }
  return out;
}

Float32List _withCosine(Float32List a, Float32List b, double sim) {
  final ortho = math.sqrt(math.max(0.0, 1.0 - sim * sim));
  final out = Float32List(embeddingDim);
  var sum = 0.0;
  for (var i = 0; i < embeddingDim; i++) {
    out[i] = sim * a[i] + ortho * b[i];
    sum += out[i] * out[i];
  }
  final inv = 1.0 / math.sqrt(sum);
  for (var i = 0; i < embeddingDim; i++) {
    out[i] *= inv;
  }
  return out;
}

String _standingKpts() {
  final pts = <List<double>>[
    [0.50, 0.12, 0.95], // nose
    [0.48, 0.10, 0.90], // l_eye
    [0.52, 0.10, 0.90], // r_eye
    [0.46, 0.12, 0.85], // l_ear
    [0.54, 0.12, 0.85], // r_ear
    [0.40, 0.25, 0.95], // l_shoulder
    [0.60, 0.25, 0.95], // r_shoulder
    [0.36, 0.42, 0.90], // l_elbow
    [0.64, 0.42, 0.90], // r_elbow
    [0.34, 0.56, 0.85], // l_wrist
    [0.66, 0.56, 0.85], // r_wrist
    [0.43, 0.55, 0.95], // l_hip
    [0.57, 0.55, 0.95], // r_hip
    [0.43, 0.74, 0.95], // l_knee
    [0.57, 0.74, 0.95], // r_knee
    [0.43, 0.92, 0.95], // l_ankle
    [0.57, 0.92, 0.95], // r_ankle
  ];
  return jsonEncode(pts);
}

void main() {
  late AppDatabase db;
  late Directory tmp;
  late FileStore files;
  late InMemoryEmbeddingIndex index;
  late IdentityFingerprintService service;
  late FakeMediaLibrary mediaLib;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    tmp = await Directory.systemTemp.createTemp('id_fp_test_');
    files = FileStore(tmp);
    index = InMemoryEmbeddingIndex();
    mediaLib = FakeMediaLibrary();
    final store = PhotoResultStore(db: db, files: files, index: index);
    final redetector = Redetector(
      db: db,
      files: files,
      index: index,
      store: store,
      media: mediaLib,
      settings: AppSettings(db),
      api: () => null,
    );
    service = IdentityFingerprintService(
      db: db,
      redetector: redetector,
      collector: PersonCollectorService(db, index: index),
      bodyMatcher: VerifiedBodyMatcher(db),
      poseIndex: PoseIndex(db),
      peopleRepoForKind: (kind) =>
          PeopleRepository(db, files, index: index, kind: kind),
    );
  });

  tearDown(() async {
    await db.close();
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  test(
    'confirmAndBuildFingerprint confirms all faces, promotes derived bodies, backs up setting, and marks GroupingInputs verified',
    () async {
      final vecA = unitVec(11);
      final vecB = _ortho(vecA, 22);
      final personId = await seedPerson(db, name: null);
      final m1 = await seedMedia(db, asset: 'p1');
      final m2 = await seedMedia(db, asset: 'p2');

      final f1 = await seedFace(
        db,
        mediaId: m1,
        personId: personId,
        embedding: vecA,
      );
      final vecA2 = _withCosine(vecA, vecB, 0.93);
      final f2 = await seedFace(
        db,
        mediaId: m2,
        personId: personId,
        embedding: vecA2,
      );
      await index.addAll([(f1, vecA), (f2, vecA2)]);

      // Seed a derived faceless body with pose keypoints.
      final b1 = await seedBody(
        db,
        mediaId: m2,
        personId: personId,
        linkMethod: 'appearance',
      );
      await (db.update(db.bodies)..where((b) => b.id.equals(b1))).write(
        BodiesCompanion(kpts: Value(_standingKpts())),
      );

      final reviewBefore = await service.buildReviewReport(personId);
      expect(reviewBefore.totalFaces, 2);
      expect(reviewBefore.confirmedFaces, 0);
      expect(reviewBefore.flaggedBodies, hasLength(1));
      expect(reviewBefore.flaggedBodies.single.bodyId, b1);
      expect(reviewBefore.flaggedBodies.single.reason, 'derived_link');
      expect(reviewBefore.bodiesWithPoses, 1);

      final fp = await service.confirmAndBuildFingerprint(personId);
      expect(fp.personId, personId);
      expect(fp.confirmedFaceCount, 2);
      expect(fp.bodyCount, 1);
      expect(fp.poseCount, 1);
      expect(SettingKeys.isBackedUp(IdentityFingerprint.keyFor(personId)), true);

      final bodyRow = await (db.select(
        db.bodies,
      )..where((b) => b.id.equals(b1))).getSingle();
      expect(bodyRow.linkMethod, 'manual');

      final models = await GroupingInputs(db, kind: 'person').models();
      expect(models, hasLength(1));
      expect(models.single.pid, personId);
      expect(models.single.verified, isTrue);
    },
  );

  test(
    'runFingerprintSweep auto-adds ONLY almostCertain faces and leaves likely faces for review',
    () async {
      final vecA = unitVec(101);
      final vecOrtho = _ortho(vecA, 202);
      final personId = await seedPerson(db, name: 'Nadia');
      final m1 = await seedMedia(db, asset: 'seed_1');
      final m2 = await seedMedia(db, asset: 'cand_almost');
      final m3 = await seedMedia(db, asset: 'cand_likely');

      final fSeed = await seedFace(
        db,
        mediaId: m1,
        personId: personId,
        embedding: vecA,
      );
      await index.addAll([(fSeed, vecA)]);

      final vecAlmost = _withCosine(vecA, vecOrtho, 0.90);
      final fAlmost = await seedFace(
        db,
        mediaId: m2,
        personId: null,
        embedding: vecAlmost,
      );
      await index.addAll([(fAlmost, vecAlmost)]);

      // Build an orthogonal direction independent of vecOrtho so vecLikely stays
      // at ~0.44 cosine to both vecA and vecAlmost after vecAlmost is auto-added.
      final raw3 = _ortho(vecA, 303);
      final projOrtho = dot(raw3, vecOrtho);
      final vecOrtho2 = Float32List(embeddingDim);
      var sum2 = 0.0;
      for (var i = 0; i < embeddingDim; i++) {
        vecOrtho2[i] = raw3[i] - projOrtho * vecOrtho[i];
        sum2 += vecOrtho2[i] * vecOrtho2[i];
      }
      final inv2 = 1.0 / math.sqrt(sum2);
      for (var i = 0; i < embeddingDim; i++) {
        vecOrtho2[i] *= inv2;
      }
      final vecLikely = _withCosine(vecA, vecOrtho2, 0.44);
      final fLikely = await seedFace(
        db,
        mediaId: m3,
        personId: null,
        embedding: vecLikely,
      );
      await index.addAll([(fLikely, vecLikely)]);

      await service.confirmAndBuildFingerprint(personId);
      final sweep = await service.runFingerprintSweep(personId);

      expect(sweep.autoAddedFaces, 1);
      expect(sweep.autoAddedFacePhotos, 1);
      expect(sweep.remainingLikelyFaces, 1);

      final almostRow = await (db.select(
        db.faces,
      )..where((f) => f.id.equals(fAlmost))).getSingle();
      final likelyRow = await (db.select(
        db.faces,
      )..where((f) => f.id.equals(fLikely))).getSingle();
      expect(almostRow.personId, personId);
      expect(likelyRow.personId, isNull);
    },
  );

  test(
    'supports character identities: pose rebuild, review, confirm fingerprint, and same-video body sweep',
    () async {
      final vecC = _charVec(77);
      final charId = await db
          .into(db.persons)
          .insert(
            PersonsCompanion.insert(
              name: const Value('Luffy'),
              createdAt: 1,
              kind: const Value('character'),
            ),
          );
      final vid = await seedMedia(db, asset: 'ep01', kind: 'video');

      await db
          .into(db.faces)
          .insert(
            FacesCompanion.insert(
              mediaId: Value(vid),
              personId: Value(charId),
              modelId: 'ccip-caformer24@1',
              embedding: embeddingToBlob(vecC),
              qualityScore: 0.8,
              qualityVersion: 2,
              detScore: 0.9,
              facePx: 100,
              sharpness: 0,
              bboxX: 0.1,
              bboxY: 0.1,
              bboxW: 0.2,
              bboxH: 0.2,
              frameNumber: const Value(1),
              createdAt: 1,
              kind: const Value('character'),
            ),
          );
      final charBody = await db
          .into(db.bodies)
          .insert(
            BodiesCompanion.insert(
              mediaId: Value(vid),
              bboxX: 0.2,
              bboxY: 0.1,
              bboxW: 0.4,
              bboxH: 0.8,
              score: 0.9,
              kpts: Value(_standingKpts()),
              frameNumber: const Value(2),
              createdAt: 1,
              kind: const Value('character'),
            ),
          );

      final fp = await service.confirmAndBuildFingerprint(charId);
      expect(fp.kind, 'character');
      expect(fp.confirmedFaceCount, 1);

      final sweep = await service.runFingerprintSweep(charId);
      expect(sweep.autoLinkedBodies, 1);
      expect(sweep.autoLinkedBodyVideos, 1);

      final bodyAfter = await (db.select(
        db.bodies,
      )..where((b) => b.id.equals(charBody))).getSingle();
      expect(bodyAfter.personId, charId);

      final review = await service.buildReviewReport(charId);
      expect(review.bodiesWithPoses, 1);
      expect(review.topPoseTags, isNotEmpty);
    },
  );

  test(
    'character same-video body sweep links at most one body per frame and skips frames with unpaired character faces',
    () async {
      final vecC = _charVec(88);
      final charId = await db
          .into(db.persons)
          .insert(
            PersonsCompanion.insert(
              name: const Value('Nami'),
              createdAt: 1,
              kind: const Value('character'),
            ),
          );
      final vid = await seedMedia(db, asset: 'ep02', kind: 'video');

      // Confirmed character face on frame 1.
      await db
          .into(db.faces)
          .insert(
            FacesCompanion.insert(
              mediaId: Value(vid),
              personId: Value(charId),
              modelId: 'ccip-caformer24@1',
              embedding: embeddingToBlob(vecC),
              qualityScore: 0.8,
              qualityVersion: 2,
              detScore: 0.9,
              facePx: 100,
              sharpness: 0,
              bboxX: 0.1,
              bboxY: 0.1,
              bboxW: 0.2,
              bboxH: 0.2,
              frameNumber: const Value(1),
              createdAt: 1,
              kind: const Value('character'),
            ),
          );

      // Frame 2 has TWO unassigned character bodies -> at most ONE should link!
      final bFrame2High = await db
          .into(db.bodies)
          .insert(
            BodiesCompanion.insert(
              mediaId: Value(vid),
              bboxX: 0.1,
              bboxY: 0.1,
              bboxW: 0.3,
              bboxH: 0.7,
              score: 0.95,
              frameNumber: const Value(2),
              createdAt: 1,
              kind: const Value('character'),
            ),
          );
      final bFrame2Low = await db
          .into(db.bodies)
          .insert(
            BodiesCompanion.insert(
              mediaId: Value(vid),
              bboxX: 0.5,
              bboxY: 0.1,
              bboxW: 0.3,
              bboxH: 0.7,
              score: 0.70,
              frameNumber: const Value(2),
              createdAt: 1,
              kind: const Value('character'),
            ),
          );

      // Frame 3 has an unpaired visible character face -> body on frame 3 must NOT auto-link!
      await db
          .into(db.faces)
          .insert(
            FacesCompanion.insert(
              mediaId: Value(vid),
              personId: const Value(null),
              modelId: 'ccip-caformer24@1',
              embedding: embeddingToBlob(_charVec(99)),
              qualityScore: 0.8,
              qualityVersion: 2,
              detScore: 0.9,
              facePx: 100,
              sharpness: 0,
              bboxX: 0.2,
              bboxY: 0.1,
              bboxW: 0.2,
              bboxH: 0.2,
              frameNumber: const Value(3),
              createdAt: 1,
              kind: const Value('character'),
            ),
          );
      final bFrame3 = await db
          .into(db.bodies)
          .insert(
            BodiesCompanion.insert(
              mediaId: Value(vid),
              bboxX: 0.2,
              bboxY: 0.1,
              bboxW: 0.3,
              bboxH: 0.7,
              score: 0.90,
              frameNumber: const Value(3),
              createdAt: 1,
              kind: const Value('character'),
            ),
          );

      await service.confirmAndBuildFingerprint(charId);
      final sweep = await service.runFingerprintSweep(charId);
      expect(sweep.autoLinkedBodies, 1);

      final rows = {
        for (final b in await db.select(db.bodies).get()) b.id: b.personId,
      };
      expect(rows[bFrame2High], charId);
      expect(rows[bFrame2Low], isNull);
      expect(rows[bFrame3], isNull);
    },
  );
}
