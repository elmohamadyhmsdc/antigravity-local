import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:antigravity_mobile/data/api/dtos/embedding.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/files/file_store.dart';
import 'package:antigravity_mobile/data/index/embedding_index.dart';
import 'package:antigravity_mobile/data/repositories/people_repository.dart';
import 'package:antigravity_mobile/domain/grouping/person_collector_service.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/seed.dart';

/// Produces a unit vector orthogonal to [basis] using [seed].
Float32List orthogonalTo(Float32List basis, int seed) {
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

/// Unit vector with exact cosine [sim] to [a] along orthogonal component [b].
Float32List withCosine(Float32List a, Float32List b, double sim) {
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

void main() {
  late AppDatabase db;
  late Directory tmp;
  late PeopleRepository repo;
  late InMemoryEmbeddingIndex index;
  late PersonCollectorService collector;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    tmp = Directory.systemTemp.createTempSync('ag_collector_');
    index = InMemoryEmbeddingIndex();
    repo = PeopleRepository(db, FileStore(tmp), index: index);
    collector = PersonCollectorService(db, index: index);
  });

  tearDown(() async {
    await db.close();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  group('buildDartSubPrototypes', () {
    test('returns empty when fewer than 6 vectors are given', () {
      final vecs = [for (var i = 0; i < 5; i++) unitVec(i + 1)];
      expect(
        buildDartSubPrototypes(vecs, List.filled(5, 0.8)),
        isEmpty,
      );
    });

    test('produces deterministic multi-angle sub-prototypes and drops singletons', () {
      final a = unitVec(10);
      final b = orthogonalTo(a, 20);
      final c = orthogonalTo(a, 30);
      // 18 faces near pose A, 18 faces near pose B, and 1 singleton near C (k = 37 ~/ 12 = 3).
      final padded = <Float32List>[
        for (var i = 0; i < 18; i++) withCosine(a, b, 0.96 - i * 0.002),
        for (var i = 0; i < 18; i++) withCosine(b, a, 0.96 - i * 0.002),
        c,
      ];
      final subs = buildDartSubPrototypes(
        padded,
        List.filled(padded.length, 0.8),
        maxK: 3,
      );
      expect(subs.length, 2);
      // Sub-prototypes are unit vectors aligned with A and B, singleton C dropped.
      final maxA = subs.map((s) => dot(s, a)).reduce(math.max);
      final maxB = subs.map((s) => dot(s, b)).reduce(math.max);
      expect(maxA, greaterThan(0.92));
      expect(maxB, greaterThan(0.92));
    });
  });

  group('PersonCollectorService.scanForPerson & Active Learning', () {
    test(
      'buckets candidates, protects margin against locked/named rivals, and excludes rejections and same-frame conflicts',
      () async {
        final saraVec = unitVec(100);
        final ortho1 = orthogonalTo(saraVec, 101);
        final ortho2 = orthogonalTo(saraVec, 102);
        // Rival named locked person close to one lookalike angle.
        final rivalVec = withCosine(saraVec, ortho1, 0.50);

        final sara = await seedPerson(db, name: 'Sara');
        final lockedRival = await seedPerson(db, name: 'Twin');
        await db.customUpdate(
          'UPDATE persons SET grouping_locked = 1 WHERE id = $lockedRival',
        );

        final mOccupied = await seedMedia(db, asset: 'occupied');
        final mAliasOccupied = await seedMedia(db, asset: 'alias-occupied');
        final mFree = await seedMedia(db, asset: 'free');

        final saraFace1 = await seedFace(
          db,
          mediaId: mOccupied,
          personId: sara,
          embedding: saraVec,
          cropPath: 'crops/s1.jpg',
        );
        // Also put an alias detection for Sara's face on mAliasOccupied.
        await db
            .into(db.mediaDetections)
            .insert(
              MediaDetectionsCompanion.insert(
                mediaId: mAliasOccupied,
                kind: 'f',
                refId: saraFace1,
                x: 0.2,
                y: 0.2,
                w: 0.1,
                h: 0.1,
              ),
            );
        await seedFace(
          db,
          personId: lockedRival,
          embedding: rivalVec,
          cropPath: 'crops/r1.jpg',
        );

        final strongFace = await seedFace(
          db,
          mediaId: mFree,
          embedding: withCosine(saraVec, ortho2, 0.72),
          cropPath: 'crops/strong.jpg',
        );
        // Lookalike that scores ~0.60 against Sara AND ~0.58 against Twin -> margin < 0.08 -> drops to likely!
        final lookalikeVec = withCosine(
          saraVec,
          ortho1,
          0.60,
        );
        final lookalikeFace = await seedFace(
          db,
          mediaId: mFree,
          embedding: lookalikeVec,
          cropPath: 'crops/lookalike.jpg',
        );
        final likelyFace = await seedFace(
          db,
          mediaId: mFree,
          embedding: withCosine(saraVec, ortho2, 0.43),
          cropPath: 'crops/likely.jpg',
        );
        final toughFace = await seedFace(
          db,
          mediaId: mFree,
          embedding: withCosine(saraVec, ortho2, 0.32),
          cropPath: 'crops/tough.jpg',
        );
        final rejectedFace = await seedFace(
          db,
          mediaId: mFree,
          embedding: withCosine(saraVec, ortho2, 0.85),
          cropPath: 'crops/rejected.jpg',
        );
        await repo.rejectFaces([rejectedFace], fromPersonId: sara);

        final sameFrameFace = await seedFace(
          db,
          mediaId: mOccupied,
          embedding: withCosine(saraVec, ortho2, 0.90),
          cropPath: 'crops/sameframe.jpg',
        );
        // Candidate in mAliasOccupied (alias conflict via media_detections).
        final aliasConflictFace = await seedFace(
          db,
          embedding: withCosine(saraVec, ortho2, 0.90),
          cropPath: 'crops/aliasconflict.jpg',
        );
        await db
            .into(db.mediaDetections)
            .insert(
              MediaDetectionsCompanion.insert(
                mediaId: mAliasOccupied,
                kind: 'f',
                refId: aliasConflictFace,
                x: 0.5,
                y: 0.5,
                w: 0.1,
                h: 0.1,
              ),
            );

        // Populate EmbeddingIndex to exercise topK prefilter too.
        await index.addAll([
          (saraFace1, saraVec),
          (strongFace, withCosine(saraVec, ortho2, 0.72)),
          (lookalikeFace, lookalikeVec),
          (likelyFace, withCosine(saraVec, ortho2, 0.43)),
          (toughFace, withCosine(saraVec, ortho2, 0.32)),
          (rejectedFace, withCosine(saraVec, ortho2, 0.85)),
          (sameFrameFace, withCosine(saraVec, ortho2, 0.90)),
          (aliasConflictFace, withCosine(saraVec, ortho2, 0.90)),
        ]);

        final snap = await collector.scanForPerson(sara);
        expect(snap.almostCertain.map((c) => c.faceId), [strongFace]);
        expect(
          snap.likely.map((c) => c.faceId).toSet(),
          {lookalikeFace, likelyFace},
        );
        expect(snap.toughAngles.map((c) => c.faceId), [toughFace]);
        expect(snap.rivalNames[lockedRival], 'Twin');

        final allReturnedIds = {
          ...snap.almostCertain.map((c) => c.faceId),
          ...snap.likely.map((c) => c.faceId),
          ...snap.toughAngles.map((c) => c.faceId),
        };
        expect(allReturnedIds, isNot(contains(rejectedFace)));
        expect(allReturnedIds, isNot(contains(sameFrameFace)));
        expect(allReturnedIds, isNot(contains(aliasConflictFace)));
      },
    );

    test(
      'commitBatch writes confirmations & rejections and boosts Active Learning recall on new angles',
      () async {
        final frontal = unitVec(200);
        final profile = orthogonalTo(frontal, 201);
        // Independent orthogonal axis for frontal jitter so initial faces have ~0 cosine to profile.
        final jitter = orthogonalTo(profile, 202);
        final sara = await seedPerson(db, name: 'Sara');
        // Seed 5 frontal faces initially (< 6 -> no sub-prototypes yet).
        for (var i = 0; i < 5; i++) {
          await seedFace(
            db,
            personId: sara,
            embedding: withCosine(frontal, jitter, 0.98 - i * 0.005),
            quality: 0.8,
          );
        }
        // Bridge faces (angled, cosine >= 0.54 to frontal) are in almostCertain.
        final bridgeVec = withCosine(frontal, profile, 0.58);
        final bridge = await seedFace(db, embedding: bridgeVec);
        // Far profile face is orthogonal to initial frontal faces before bridge is confirmed,
        // so it is NOT discovered initially; after confirming bridge + bridge2 (giving >= 6
        // faces -> sub-prototypes + confirmed 2x weight), it unlocks!
        final farProfileVec = profile;
        final farProfile = await seedFace(db, embedding: farProfileVec);
        final bridge2 = await seedFace(
          db,
          embedding: withCosine(frontal, profile, 0.55),
        );
        final wrongFace = await seedFace(
          db,
          embedding: withCosine(frontal, profile, 0.54),
        );

        final noIndexCollector = PersonCollectorService(db);
        final before = await noIndexCollector.scanForPerson(sara);
        expect(
          before.almostCertain.map((c) => c.faceId),
          containsAll([bridge, bridge2, wrongFace]),
        );
        expect(
          [
            ...before.almostCertain,
            ...before.likely,
            ...before.toughAngles,
          ].map((c) => c.faceId),
          isNot(contains(farProfile)),
        );

        // Commit bridge + bridge2, reject wrongFace -> creates sub-prototypes + 2x confirmed weight.
        final commit = await noIndexCollector.commitBatch(
          personId: sara,
          acceptFaceIds: [bridge, bridge2],
          rejectFaceIds: [wrongFace],
          peopleRepo: repo,
        );
        expect(commit.addedCount, 2);
        expect(commit.rejectedCount, 1);

        final confirmations = await db.select(db.faceConfirmations).get();
        expect(
          confirmations.map((c) => c.faceId).toSet(),
          {bridge, bridge2},
        );
        final rejections = await db.select(db.faceRejections).get();
        expect(rejections.single.faceId, wrongFace);

        // Far profile now gets boosted via sub-prototypes + confirmed members!
        final afterIds = {
          ...commit.snapshot.almostCertain.map((c) => c.faceId),
          ...commit.snapshot.likely.map((c) => c.faceId),
          ...commit.snapshot.toughAngles.map((c) => c.faceId),
        };
        expect(afterIds, contains(farProfile));
        expect(afterIds, isNot(contains(wrongFace)));
      },
    );

    test(
      'MergeRadar finds matching unnamed clusters and excludes distinct and shared-frame people',
      () async {
        final saraVec = unitVec(300);
        final ortho = orthogonalTo(saraVec, 301);
        final sara = await seedPerson(db, name: 'Sara');
        final mShared = await seedMedia(db, asset: 'shared-photo');

        await seedFace(
          db,
          mediaId: mShared,
          personId: sara,
          embedding: saraVec,
          cropPath: 'crops/sara.jpg',
        );

        // Valid unnamed cluster matching Sara (score >= 0.42).
        final matchCluster = await seedPerson(db, name: null);
        await seedFace(
          db,
          personId: matchCluster,
          embedding: withCosine(saraVec, ortho, 0.70),
          cropPath: 'crops/m1.jpg',
        );
        await seedFace(
          db,
          personId: matchCluster,
          embedding: withCosine(saraVec, ortho, 0.68),
          cropPath: 'crops/m2.jpg',
        );

        // Marked distinct -> must be excluded.
        final distinctCluster = await seedPerson(db, name: null);
        await seedFace(
          db,
          personId: distinctCluster,
          embedding: withCosine(saraVec, ortho, 0.85),
          cropPath: 'crops/d1.jpg',
        );
        await repo.markDistinct(sara, distinctCluster);

        // Shares a frame via media_detections -> must be excluded.
        final sharedCluster = await seedPerson(db, name: null);
        final sharedFace = await seedFace(
          db,
          embedding: withCosine(saraVec, ortho, 0.88),
          cropPath: 'crops/sh1.jpg',
        );
        await db.customUpdate(
          'UPDATE faces SET person_id = $sharedCluster WHERE id = $sharedFace',
        );
        await db
            .into(db.mediaDetections)
            .insert(
              MediaDetectionsCompanion.insert(
                mediaId: mShared,
                kind: 'f',
                refId: sharedFace,
                x: 0.6,
                y: 0.2,
                w: 0.1,
                h: 0.1,
              ),
            );

        // Named person -> not in MergeRadar (only unnamed clusters).
        final namedCluster = await seedPerson(db, name: 'Other');
        await seedFace(
          db,
          personId: namedCluster,
          embedding: withCosine(saraVec, ortho, 0.85),
        );

        final snap = await PersonCollectorService(db).scanForPerson(sara);
        expect(snap.mergeRadar.map((r) => r.person.id), [matchCluster]);
        expect(
          snap.mergeRadar.single.sampleCropPaths,
          containsAll(['crops/m1.jpg', 'crops/m2.jpg']),
        );
      },
    );
  });

  group('PersonCollectorService.analyzePurity & applyPurityAction', () {
    test(
      'separates mixed identities, anchors on confirmed core, and detects isolated outliers',
      () async {
        final personA = unitVec(400);
        final personB = orthogonalTo(personA, 401);
        final orthoC = orthogonalTo(personB, 403);
        final orthoD = orthogonalTo(personA, 404);

        final sara = await seedPerson(db, name: 'Sara');
        // Core A has 3 faces (1 confirmed -> anchors core even though B has 4 faces!).
        // Variation along orthoC stays orthogonal to personB!
        final a1 = await seedFace(
          db,
          personId: sara,
          embedding: personA,
          cropPath: 'crops/a1.jpg',
        );
        final a2 = await seedFace(
          db,
          personId: sara,
          embedding: withCosine(personA, orthoC, 0.90),
          cropPath: 'crops/a2.jpg',
        );
        final a3 = await seedFace(
          db,
          personId: sara,
          embedding: withCosine(personA, orthoC, 0.88),
          cropPath: 'crops/a3.jpg',
        );
        await repo.confirmFaces([a1], sara);

        // Intruder group B has 4 faces tightly clustered around personB (orthogonal to personA).
        final bIds = <int>[];
        for (var i = 0; i < 4; i++) {
          bIds.add(
            await seedFace(
              db,
              personId: sara,
              embedding: withCosine(personB, orthoD, 0.95 - i * 0.01),
              cropPath: 'crops/b$i.jpg',
            ),
          );
        }

        // Isolated outlier orthogonal to both A and B.
        final outlier = await seedFace(
          db,
          personId: sara,
          embedding: orthogonalTo(personB, 405),
          cropPath: 'crops/out.jpg',
        );

        final report = await PersonCollectorService(db).analyzePurity(sara);
        expect(report.core.faceIds.toSet(), {a1, a2, a3});
        expect(report.core.confirmedCount, 1);
        expect(report.intruders, hasLength(1));
        expect(report.intruders.single.faceIds.toSet(), bIds.toSet());
        expect(report.outlierFaceIds, [outlier]);

        // Split intruder group to a new person.
        await PersonCollectorService(db).applyPurityAction(
          personId: sara,
          faceIds: report.intruders.single.faceIds,
          action: PurityAction.splitToNewPerson,
          peopleRepo: repo,
        );
        final people = await db.select(db.persons).get();
        expect(people, hasLength(2));
        final splitPerson = people.firstWhere((p) => p.id != sara);
        expect(await repo.areDistinct(sara, splitPerson.id), isTrue);

        // Reject outlier.
        await PersonCollectorService(db).applyPurityAction(
          personId: sara,
          faceIds: report.outlierFaceIds,
          action: PurityAction.rejectAndUnassign,
          peopleRepo: repo,
        );
        final rejections = await db.select(db.faceRejections).get();
        expect(
          rejections.where((r) => r.personId == sara).map((r) => r.faceId),
          contains(outlier),
        );

        // Confirm core remaining faces.
        await PersonCollectorService(db).applyPurityAction(
          personId: sara,
          faceIds: [a2, a3],
          action: PurityAction.confirmAsCore,
          peopleRepo: repo,
        );
        final confs = await db.select(db.faceConfirmations).get();
        expect(confs.map((c) => c.faceId).toSet(), containsAll([a1, a2, a3]));
      },
    );

    test(
      'scanForPerson does not starve eligible unassigned candidates when >2000 high-sim assigned/dismissed/rejected faces are in EmbeddingIndex',
      () async {
        final frontal = unitVec(600);
        final ortho = orthogonalTo(frontal, 601);
        final minority = orthogonalTo(ortho, 602);
        final sara = await seedPerson(db, name: 'Sara');
        final other = await seedPerson(db, name: 'Other');

        // Target has 2 faces (< 6 -> no subPrototypes, so topK uses proto + members):
        // one frontal face and one minority angle face.
        final s1 = await seedFace(db, personId: sara, embedding: frontal);
        final s2 = await seedFace(db, personId: sara, embedding: minority);
        await index.addAll([(s1, frontal), (s2, minority)]);

        // Seed 2,100 high-similarity faces that are NOT eligible unassigned candidates:
        // assigned to Other, dismissed, and rejected.
        final blob = embeddingToBlob(frontal);
        final indexBatch = <(int, Float32List)>[];
        await db.batch((b) {
          for (var i = 0; i < 1500; i++) {
            b.insert(
              db.faces,
              FacesCompanion.insert(
                personId: Value(other),
                modelId: 'buffalo_l@1',
                embedding: blob,
                qualityScore: 0.9,
                qualityVersion: 2,
                detScore: 0.9,
                facePx: 100,
                sharpness: 200,
                bboxX: 0.1,
                bboxY: 0.1,
                bboxW: 0.2,
                bboxH: 0.2,
                createdAt: 1,
              ),
            );
          }
          for (var i = 0; i < 600; i++) {
            b.insert(
              db.faces,
              FacesCompanion.insert(
                personId: const Value(null),
                modelId: 'buffalo_l@1',
                embedding: blob,
                qualityScore: 0.9,
                qualityVersion: 2,
                detScore: 0.9,
                facePx: 100,
                sharpness: 200,
                bboxX: 0.1,
                bboxY: 0.1,
                bboxW: 0.2,
                bboxH: 0.2,
                reviewDismissed: const Value(true),
                createdAt: 1,
              ),
            );
          }
        });
        final allSeeded = await db.select(db.faces).get();
        for (final f in allSeeded) {
          if (f.id != s1 && f.id != s2) {
            indexBatch.add((f.id, frontal));
          }
        }
        await index.addAll(indexBatch);

        // Eligible unassigned candidate matching frontal AND another matching minority angle
        // (lower raw similarity than the 2,100 ineligible faces).
        final candFrontal = await seedFace(
          db,
          embedding: withCosine(frontal, ortho, 0.72),
        );
        final candMinority = await seedFace(
          db,
          embedding: withCosine(minority, ortho, 0.85),
        );
        await index.addAll([
          (candFrontal, withCosine(frontal, ortho, 0.72)),
          (candMinority, withCosine(minority, ortho, 0.85)),
        ]);

        final snap = await collector.scanForPerson(sara);
        final foundIds = {
          ...snap.almostCertain.map((c) => c.faceId),
          ...snap.likely.map((c) => c.faceId),
          ...snap.toughAngles.map((c) => c.faceId),
        };
        expect(foundIds, containsAll([candFrontal, candMinority]));
      },
    );

    test(
      'DB-stored glintEmbedding automatically activates dual-model consensus veto in scanForPerson and analyzePurity',
      () async {
        final v1Base = unitVec(700);
        final v1Ortho = orthogonalTo(v1Base, 701);
        final v2Base = unitVec(702);
        final v2Ortho = orthogonalTo(v2Base, 703);

        final sara = await seedPerson(db, name: 'Sara');
        final fSara = await seedFace(db, personId: sara, embedding: v1Base, quality: 0.9);
        await (db.update(db.faces)..where((f) => f.id.equals(fSara))).write(
          FacesCompanion(
            glintEmbedding: Value(embeddingToBlob(v2Base)),
            glintModelId: const Value('glintr100@1'),
          ),
        );

        // True candidate: moderate v1 (0.45) + high v2 (0.85) -> kept in almostCertain
        final trueCand = await seedFace(
          db,
          embedding: withCosine(v1Base, v1Ortho, 0.45),
        );
        await (db.update(db.faces)..where((f) => f.id.equals(trueCand))).write(
          FacesCompanion(
            glintEmbedding: Value(embeddingToBlob(withCosine(v2Base, v2Ortho, 0.85))),
            glintModelId: const Value('glintr100@1'),
          ),
        );

        // Lookalike candidate: high v1 (0.72) but low v2 (0.10 < 0.25 vetoFloor) -> vetoed out!
        final lookalike = await seedFace(
          db,
          embedding: withCosine(v1Base, v1Ortho, 0.72),
        );
        await (db.update(db.faces)..where((f) => f.id.equals(lookalike))).write(
          FacesCompanion(
            glintEmbedding: Value(embeddingToBlob(withCosine(v2Base, v2Ortho, 0.10))),
            glintModelId: const Value('glintr100@1'),
          ),
        );

        final noIndexCollector = PersonCollectorService(db);
        final snap = await noIndexCollector.scanForPerson(sara);
        final allReturned = {
          ...snap.almostCertain.map((c) => c.faceId),
          ...snap.likely.map((c) => c.faceId),
          ...snap.toughAngles.map((c) => c.faceId),
        };
        expect(allReturned, contains(trueCand));
        expect(allReturned, isNot(contains(lookalike)));

        // Purity analysis also reads glintEmbedding from DB automatically
        await (db.update(db.faces)..where((f) => f.id.equals(lookalike))).write(
          FacesCompanion(personId: Value(sara)),
        );
        final purity = await noIndexCollector.analyzePurity(sara);
        expect(purity.core.faceIds, contains(fSara));
        expect(purity.outlierFaceIds, contains(lookalike));
      },
    );

    test(
      'caches CollectSnapshot for instant repeat open and invalidates when DB changes',
      () async {
        final base = unitVec(800);
        final ortho = orthogonalTo(base, 801);
        final sara = await seedPerson(db, name: 'Sara');
        final fSara = await seedFace(db, personId: sara, embedding: base);
        final cand1 = await seedFace(
          db,
          embedding: withCosine(base, ortho, 0.72),
        );
        await index.addAll([
          (fSara, base),
          (cand1, withCosine(base, ortho, 0.72)),
        ]);

        expect(collector.peekCachedSnapshot(sara), isNull);
        final first = await collector.scanForPerson(sara);
        expect(collector.peekCachedSnapshot(sara), same(first));

        // Repeat scan with unchanged DB returns the exact cached snapshot.
        final second = await collector.scanForPerson(sara);
        expect(identical(first, second), isTrue);

        // Adding a new unassigned face changes the DB stamp and refreshes the snapshot.
        final cand2 = await seedFace(
          db,
          embedding: withCosine(base, ortho, 0.68),
        );
        await index.addAll([(cand2, withCosine(base, ortho, 0.68))]);

        final third = await collector.scanForPerson(sara);
        expect(identical(first, third), isFalse);
        expect(
          third.almostCertain.map((c) => c.faceId),
          containsAll([cand1, cand2]),
        );
      },
    );

    test(
      'supports character (768-d CCIP) collection, caching, and Merge Radar',
      () async {
        Float32List charUnit(int seed) {
          final r = math.Random(seed);
          final v = Float32List(characterEmbeddingDim);
          var sum = 0.0;
          for (var i = 0; i < characterEmbeddingDim; i++) {
            final x = (r.nextDouble() * 2 - 1) + (r.nextDouble() * 2 - 1);
            v[i] = x;
            sum += x * x;
          }
          final inv = 1.0 / math.sqrt(sum);
          for (var i = 0; i < characterEmbeddingDim; i++) {
            v[i] *= inv;
          }
          return v;
        }

        Float32List charWithCosine(Float32List a, Float32List b, double sim) {
          final proj = dot(b, a);
          final orthoVec = Float32List(characterEmbeddingDim);
          var orthoSum = 0.0;
          for (var i = 0; i < characterEmbeddingDim; i++) {
            orthoVec[i] = b[i] - proj * a[i];
            orthoSum += orthoVec[i] * orthoVec[i];
          }
          final orthoInv = 1.0 / math.sqrt(orthoSum);
          final orthoScale = math.sqrt(math.max(0.0, 1.0 - sim * sim));
          final out = Float32List(characterEmbeddingDim);
          var sum = 0.0;
          for (var i = 0; i < characterEmbeddingDim; i++) {
            out[i] = sim * a[i] + orthoScale * orthoVec[i] * orthoInv;
            sum += out[i] * out[i];
          }
          final inv = 1.0 / math.sqrt(sum);
          for (var i = 0; i < characterEmbeddingDim; i++) {
            out[i] *= inv;
          }
          return out;
        }

        Future<int> seedCharFace({
          int? personId,
          required Float32List vec,
          String? cropPath,
        }) => db.into(db.faces).insert(
          FacesCompanion.insert(
            personId: Value(personId),
            kind: const Value('character'),
            modelId: characterEmbeddingModelId,
            embedding: embeddingToBlob(vec),
            qualityScore: 0.9,
            qualityVersion: 2,
            detScore: 0.95,
            facePx: 120,
            sharpness: 200,
            bboxX: 0.1,
            bboxY: 0.1,
            bboxW: 0.2,
            bboxH: 0.2,
            cropPath: Value(cropPath),
            createdAt: 1,
          ),
        );

        final base = charUnit(900);
        final other = charUnit(901);
        final heroId = await db.into(db.persons).insert(
          PersonsCompanion.insert(
            name: const Value('Hero'),
            kind: const Value('character'),
            createdAt: 1,
          ),
        );
        await seedCharFace(personId: heroId, vec: base, cropPath: 'crops/h1.jpg');

        final matchFace = await seedCharFace(
          vec: charWithCosine(base, other, 0.92),
          cropPath: 'crops/cm1.jpg',
        );
        final clusterId = await db.into(db.persons).insert(
          PersonsCompanion.insert(
            kind: const Value('character'),
            createdAt: 2,
          ),
        );
        await seedCharFace(
          personId: clusterId,
          vec: charWithCosine(base, other, 0.90),
          cropPath: 'crops/cr1.jpg',
        );

        final first = await collector.scanForPerson(heroId);
        expect(first.personKind, 'character');
        expect(first.almostCertain.map((c) => c.faceId), [matchFace]);
        expect(first.mergeRadar.map((r) => r.person.id), [clusterId]);

        final second = await collector.scanForPerson(heroId);
        expect(identical(first, second), isTrue);
      },
    );

    test(
      'loadRadarPersonFaces ranks mixed cluster faces by similarity and moving a subset clears stale avatar without merging the rest',
      () async {
        final base = unitVec(950);
        final ortho = orthogonalTo(base, 951);
        final sara = await seedPerson(db, name: 'Sara');
        await seedFace(db, personId: sara, embedding: base, quality: 0.9);

        final mixed = await seedPerson(db);
        final match1 = await seedFace(
          db,
          personId: mixed,
          embedding: withCosine(base, ortho, 0.85),
          cropPath: 'crops/mix_m1.jpg',
        );
        final match2 = await seedFace(
          db,
          personId: mixed,
          embedding: withCosine(base, ortho, 0.65),
          cropPath: 'crops/mix_m2.jpg',
        );
        final stranger = await seedFace(
          db,
          personId: mixed,
          embedding: ortho,
          cropPath: 'crops/mix_other.jpg',
        );
        await (db.update(db.persons)..where((p) => p.id.equals(mixed))).write(
          PersonsCompanion(avatarFaceId: Value(match1)),
        );

        final ranked = await collector.loadRadarPersonFaces(
          targetPersonId: sara,
          sourcePersonId: mixed,
        );
        expect(ranked.map((f) => f.faceId).toList(), [match1, match2, stranger]);
        expect(ranked[0].likelyMatch, isTrue);
        expect(ranked[1].likelyMatch, isTrue);
        expect(ranked[2].likelyMatch, isFalse);

        await collector.commitDecisions(
          personId: sara,
          acceptFaceIds: [match1],
          rejectFaceIds: const [],
          peopleRepo: repo,
        );

        final movedRow = await (db.select(
          db.faces,
        )..where((f) => f.id.equals(match1))).getSingle();
        final stayedMatch = await (db.select(
          db.faces,
        )..where((f) => f.id.equals(match2))).getSingle();
        final stayedStranger = await (db.select(
          db.faces,
        )..where((f) => f.id.equals(stranger))).getSingle();
        final mixedRow = await (db.select(
          db.persons,
        )..where((p) => p.id.equals(mixed))).getSingle();

        expect(movedRow.personId, sara);
        expect(stayedMatch.personId, mixed);
        expect(stayedStranger.personId, mixed);
        expect(mixedRow.avatarFaceId, isNull);
      },
    );
  });
}
