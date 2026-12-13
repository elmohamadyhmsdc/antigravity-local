import 'dart:convert';
import 'dart:typed_data';

import 'package:antigravity_mobile/data/api/dtos/analyze.dart'
    show patchEmbeddingDim;
import 'package:antigravity_mobile/data/api/dtos/embedding.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/repositories/people_repository.dart';
import 'package:antigravity_mobile/domain/grouping/verified_body_matcher.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/seed.dart';

Float32List _patchUnit(int a, [int? b, double wb = 0.0]) {
  final v = Float32List(patchEmbeddingDim);
  v[a] = 1.0;
  if (b != null) v[b] = wb;
  return v;
}

Future<int> _seedExposedBody(
  AppDatabase db, {
  required int mediaId,
  int? personId,
  String? linkMethod,
  Float32List? chest,
  Float32List? buttocks,
  Map<String, dynamic>? morphology,
}) async {
  final id = await seedBody(
    db,
    mediaId: mediaId,
    personId: personId,
    linkMethod: linkMethod,
  );
  await (db.update(db.bodies)..where((b) => b.id.equals(id))).write(
    BodiesCompanion(
      chestEmbedding: Value(chest == null ? null : embeddingToBlob(chest)),
      buttocksEmbedding: Value(
        buttocks == null ? null : embeddingToBlob(buttocks),
      ),
      morphology: Value(morphology == null ? null : jsonEncode(morphology)),
    ),
  );
  return id;
}

void main() {
  late AppDatabase db;
  late VerifiedBodyMatcher matcher;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    matcher = VerifiedBodyMatcher(db);
  });

  tearDown(() => db.close());

  test(
    'auto-links bare-skin exposed body when sole verified person in ±20m session agrees visually',
    () async {
      final alice = await seedPerson(db, name: 'Alice');
      final t0 = 1700000000000;
      final m1 = await seedMedia(db, asset: 'a1', takenAt: t0);
      final m2 = await seedMedia(db, asset: 'a2', takenAt: t0 + 60 * 1000);
      final m3 = await seedMedia(db, asset: 'a3', takenAt: t0 + 5 * 60 * 1000);

      // Two confirmed anchor bodies for Alice with exposed chest + skin tone.
      await _seedExposedBody(
        db,
        mediaId: m1,
        personId: alice,
        linkMethod: 'manual',
        chest: _patchUnit(0),
        morphology: {
          'scale_source': 'kpts',
          'skin_tone_lab': [68.0, 14.0, 18.0],
        },
      );
      await _seedExposedBody(
        db,
        mediaId: m2,
        personId: alice,
        linkMethod: 'manual',
        chest: _patchUnit(0, 1, 0.1),
        morphology: {
          'scale_source': 'kpts',
          'skin_tone_lab': [69.0, 14.5, 17.5],
        },
      );

      // Unassigned faceless exposed body 5 minutes later in same shoot.
      final cand = await _seedExposedBody(
        db,
        mediaId: m3,
        chest: _patchUnit(0, 2, 0.2),
        morphology: {
          'scale_source': 'bbox',
          'skin_tone_lab': [67.0, 15.0, 18.0],
        },
      );

      final linked = await matcher.applyAutoLinks();
      expect(linked, 1);
      final row = await (db.select(
        db.bodies,
      )..where((b) => b.id.equals(cand))).getSingle();
      expect(row.personId, alice);
      expect(row.linkMethod, 'body_session');
    },
  );

  test(
    'refuses auto-link across different days or when another person is in the session, surfacing them in Body Collector',
    () async {
      final alice = await seedPerson(db, name: 'Alice');
      final bob = await seedPerson(db, name: 'Bob');
      final t0 = 1700000000000;
      final m1 = await seedMedia(db, asset: 'a1', takenAt: t0);
      final m2 = await seedMedia(db, asset: 'a2', takenAt: t0 + 60 * 1000);
      // Different day (+48 hours)
      final mCrossDay = await seedMedia(
        db,
        asset: 'cross',
        takenAt: t0 + 48 * 3600 * 1000,
      );
      // Same session as Alice, but Bob also has a photo 3 minutes away
      final mBob = await seedMedia(db, asset: 'bob', takenAt: t0 + 3 * 60 * 1000);
      final mMultiSession = await seedMedia(
        db,
        asset: 'multi',
        takenAt: t0 + 4 * 60 * 1000,
      );

      await _seedExposedBody(
        db,
        mediaId: m1,
        personId: alice,
        linkMethod: 'manual',
        chest: _patchUnit(10),
        morphology: {
          'skin_tone_lab': [68.0, 14.0, 18.0],
        },
      );
      await _seedExposedBody(
        db,
        mediaId: m2,
        personId: alice,
        linkMethod: 'manual',
        chest: _patchUnit(10, 11, 0.05),
        morphology: {
          'skin_tone_lab': [68.5, 14.2, 18.0],
        },
      );
      // Bob appears in the same session window
      await _seedExposedBody(
        db,
        mediaId: mBob,
        personId: bob,
        linkMethod: 'manual',
        chest: _patchUnit(50),
      );

      final crossBody = await _seedExposedBody(
        db,
        mediaId: mCrossDay,
        chest: _patchUnit(10, 12, 0.1),
        morphology: {
          'skin_tone_lab': [68.0, 14.0, 18.0],
        },
      );
      final multiBody = await _seedExposedBody(
        db,
        mediaId: mMultiSession,
        chest: _patchUnit(10, 13, 0.1),
        morphology: {
          'skin_tone_lab': [68.0, 14.0, 18.0],
        },
      );

      // Neither may auto-link!
      expect(await matcher.applyAutoLinks(), 0);

      // Both appear cleanly in Alice's Smart Collect -> Bodies & Exposed bands!
      final snap = await matcher.scanForPerson(alice);
      expect(snap.hasBodyFingerprint, isTrue);
      expect(snap.sameSession.map((c) => c.bodyId), contains(multiBody));
      expect(snap.strongMatch.map((c) => c.bodyId), contains(crossBody));

      // Publishing review suggestions includes crossBody with method='exposed_body'
      final suggested = await matcher.publishSuggestions();
      expect(suggested, greaterThanOrEqualTo(1));
      final revRows = await db.select(db.reviewBodyLinks).get();
      expect(
        revRows.any(
          (r) =>
              r.bodyId == crossBody &&
              r.personId == alice &&
              r.method == 'exposed_body',
        ),
        isTrue,
      );
    },
  );

  test(
    'skin-tone veto blocks auto-link and collector even on high DINOv2 similarity',
    () async {
      final alice = await seedPerson(db, name: 'Alice');
      final t0 = 1700000000000;
      final m1 = await seedMedia(db, asset: 'a1', takenAt: t0);
      final m2 = await seedMedia(db, asset: 'a2', takenAt: t0 + 60 * 1000);
      final m3 = await seedMedia(db, asset: 'a3', takenAt: t0 + 2 * 60 * 1000);

      await _seedExposedBody(
        db,
        mediaId: m1,
        personId: alice,
        linkMethod: 'manual',
        chest: _patchUnit(20),
        morphology: {
          'skin_tone_lab': [75.0, 12.0, 16.0],
        },
      );
      await _seedExposedBody(
        db,
        mediaId: m2,
        personId: alice,
        linkMethod: 'manual',
        chest: _patchUnit(20),
        morphology: {
          'skin_tone_lab': [74.0, 12.5, 15.5],
        },
      );
      // Very different skin tone (deltaE > 25)
      await _seedExposedBody(
        db,
        mediaId: m3,
        chest: _patchUnit(20),
        morphology: {
          'skin_tone_lab': [35.0, 26.0, 32.0],
        },
      );

      expect(await matcher.applyAutoLinks(), 0);
      final snap = await matcher.scanForPerson(alice);
      expect(snap.totalCandidates, 0);
    },
  );

  test(
    'micro_marks constellation (including mirrored selfie) boosts strongMatch and commitBatch persists manual links + feedback',
    () async {
      final alice = await seedPerson(db, name: 'Alice');
      final t0 = 1700000000000;
      final m1 = await seedMedia(db, asset: 'a1', takenAt: t0);
      final m2 = await seedMedia(
        db,
        asset: 'a2',
        takenAt: t0 + 72 * 3600 * 1000,
      );
      final m3 = await seedMedia(
        db,
        asset: 'a3',
        takenAt: t0 + 96 * 3600 * 1000,
      );

      await _seedExposedBody(
        db,
        mediaId: m1,
        personId: alice,
        linkMethod: 'manual',
        chest: _patchUnit(30),
        morphology: {
          'micro_marks': [
            [0.25, 0.40, 0.12],
            [-0.18, 0.62, 0.15],
          ],
        },
      );
      // Moderate chest similarity (~0.70) + mirrored moles -> promoted to strongMatch!
      final mirroredMoleBody = await _seedExposedBody(
        db,
        mediaId: m2,
        chest: _patchUnit(30, 31, 1.0), // cosine = 1/sqrt(2) ~= 0.707
        morphology: {
          'micro_marks': [
            [-0.24, 0.41, 0.11],
            [0.19, 0.61, 0.14],
          ],
        },
      );
      final rejectBody = await _seedExposedBody(
        db,
        mediaId: m3,
        chest: _patchUnit(30, 32, 0.9),
      );

      final snap = await matcher.scanForPerson(alice);
      final hit = snap.strongMatch
          .where((c) => c.bodyId == mirroredMoleBody)
          .firstOrNull;
      expect(hit, isNotNull);
      expect(hit!.reasons, contains(BodyMatchReason.molesMatch));

      final commit = await matcher.commitBatch(
        personId: alice,
        acceptBodyIds: [mirroredMoleBody],
        rejectBodyIds: [rejectBody],
      );
      expect(commit.linkedCount, 1);
      expect(commit.rejectedCount, 1);
      expect(await db.setting(PeopleRepository.feedbackRevisionKey), isNotNull);

      final linkedRow = await (db.select(
        db.bodies,
      )..where((b) => b.id.equals(mirroredMoleBody))).getSingle();
      expect(linkedRow.personId, alice);
      expect(linkedRow.linkMethod, 'manual');

      // Rejected body must not reappear
      expect(
        commit.snapshot.strongMatch.any((c) => c.bodyId == rejectBody) ||
            commit.snapshot.possible.any((c) => c.bodyId == rejectBody),
        isFalse,
      );
    },
  );

  test(
    'caches BodyCollectSnapshot for repeat open and commitDecisions returns only newly linked media IDs',
    () async {
      final alice = await seedPerson(db, name: 'Alice');
      final t0 = 1700000000000;
      final m1 = await seedMedia(db, asset: 'cache_b1', takenAt: t0);
      final m2 = await seedMedia(
        db,
        asset: 'cache_b2',
        takenAt: t0 + 60 * 1000,
      );
      final m3 = await seedMedia(
        db,
        asset: 'cache_b3',
        takenAt: t0 + 3 * 60 * 1000,
      );

      await _seedExposedBody(
        db,
        mediaId: m1,
        personId: alice,
        linkMethod: 'manual',
        chest: _patchUnit(40),
      );
      await _seedExposedBody(
        db,
        mediaId: m2,
        personId: alice,
        linkMethod: 'manual',
        chest: _patchUnit(40, 41, 0.05),
      );
      final cand = await _seedExposedBody(
        db,
        mediaId: m3,
        chest: _patchUnit(40, 42, 0.1),
      );

      expect(matcher.peekCachedSnapshot(alice), isNull);
      final first = await matcher.scanForPerson(alice);
      expect(matcher.peekCachedSnapshot(alice), same(first));
      final second = await matcher.scanForPerson(alice);
      expect(identical(first, second), isTrue);

      final decisions = await matcher.commitDecisions(
        personId: alice,
        acceptBodyIds: [cand],
        rejectBodyIds: const [],
      );
      expect(decisions.linkedCount, 1);
      expect(decisions.linkedMediaIds, {m3});
      expect(await db.setting(PeopleRepository.feedbackRevisionKey), isNotNull);

      final third = await matcher.scanForPerson(alice);
      expect(identical(first, third), isFalse);
      expect(third.totalCandidates, 0);
    },
  );

  test(
    'never auto-links or suggests a sole body to Person B when Person A face is in the same photo',
    () async {
      final alice = await seedPerson(db, name: 'Alice');
      final bob = await seedPerson(db, name: 'Bob');
      final t0 = 1700000000000;
      final mBob1 = await seedMedia(db, asset: 'bob1', takenAt: t0);
      final mBob2 = await seedMedia(db, asset: 'bob2', takenAt: t0 + 60 * 1000);
      final mSingleAlice = await seedMedia(
        db,
        asset: 'single_alice',
        takenAt: t0 + 3 * 60 * 1000,
      );

      // Bob has two confirmed anchor bodies in the session.
      await _seedExposedBody(
        db,
        mediaId: mBob1,
        personId: bob,
        linkMethod: 'manual',
        chest: _patchUnit(60),
        morphology: {
          'skin_tone_lab': [68.0, 14.0, 18.0],
        },
      );
      await _seedExposedBody(
        db,
        mediaId: mBob2,
        personId: bob,
        linkMethod: 'manual',
        chest: _patchUnit(60, 61, 0.05),
        morphology: {
          'skin_tone_lab': [68.5, 14.2, 18.0],
        },
      );

      // Single-person photo of Alice: Face = Alice, unpaired body happens to score high on Bob!
      await seedFace(
        db,
        mediaId: mSingleAlice,
        personId: alice,
        x: 0.35,
        y: 0.15,
        w: 0.2,
        h: 0.2,
      );
      final aliceUnpairedBody = await _seedExposedBody(
        db,
        mediaId: mSingleAlice,
        chest: _patchUnit(60),
        morphology: {
          'skin_tone_lab': [68.0, 14.0, 18.0],
        },
      );

      expect(await matcher.applyAutoLinks(), 0);
      expect(await matcher.publishSuggestions(), 0);
      final bobSnap = await matcher.scanForPerson(bob);
      expect(bobSnap.totalCandidates, 0);

      final row = await (db.select(
        db.bodies,
      )..where((b) => b.id.equals(aliceUnpairedBody))).getSingle();
      expect(row.personId, isNull);
    },
  );

  test(
    'does not treat missing rival visual profile as free margin on borderline similarity',
    () async {
      final alice = await seedPerson(db, name: 'Alice');
      final t0 = 1700000000000;
      final m1 = await seedMedia(db, asset: 'nr1', takenAt: t0);
      final m2 = await seedMedia(db, asset: 'nr2', takenAt: t0 + 60 * 1000);
      final m3 = await seedMedia(db, asset: 'nr3', takenAt: t0 + 3 * 60 * 1000);

      await _seedExposedBody(
        db,
        mediaId: m1,
        personId: alice,
        linkMethod: 'manual',
        chest: _patchUnit(70),
      );
      await _seedExposedBody(
        db,
        mediaId: m2,
        personId: alice,
        linkMethod: 'manual',
        chest: _patchUnit(70),
      );
      // Cosine = 1 / sqrt(1 + 0.72^2) ~= 0.811: below no-rival auto floor (0.88)
      await _seedExposedBody(
        db,
        mediaId: m3,
        chest: _patchUnit(70, 71, 0.72),
      );

      expect(await matcher.applyAutoLinks(), 0);
    },
  );
}
