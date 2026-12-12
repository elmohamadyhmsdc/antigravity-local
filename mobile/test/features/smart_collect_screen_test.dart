import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:antigravity_mobile/app.dart';
import 'package:antigravity_mobile/data/api/dtos/analyze.dart'
    show patchEmbeddingDim;
import 'package:antigravity_mobile/data/api/dtos/embedding.dart';
import 'package:antigravity_mobile/data/db/app_database.dart'
    show BodiesCompanion;
import 'package:antigravity_mobile/data/repositories/app_settings.dart';
import 'package:antigravity_mobile/domain/grouping/person_collector_service.dart';
import 'package:antigravity_mobile/domain/grouping/verified_body_matcher.dart';
import 'package:antigravity_mobile/features/people/organize_media_screen.dart';
import 'package:antigravity_mobile/library_providers.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_media_organizer.dart';
import '../support/fakes.dart';
import '../support/harness.dart';
import '../support/seed.dart';

class _HeldFaceRefresh extends PersonCollectorService {
  _HeldFaceRefresh(super.db);

  final resume = Completer<void>();
  var _firstSearch = true;

  @override
  Future<CollectSnapshot> scanForPerson(
    int personId, {
    int maxCandidates = 500,
    Map<int, Float32List>? v2VectorsByFaceId,
  }) async {
    if (_firstSearch) {
      _firstSearch = false;
    } else {
      await resume.future;
    }
    return super.scanForPerson(
      personId,
      maxCandidates: maxCandidates,
      v2VectorsByFaceId: v2VectorsByFaceId,
    );
  }
}

class _HeldBodyMatcher extends VerifiedBodyMatcher {
  _HeldBodyMatcher(super.db);

  Completer<BodyCollectSnapshot>? pending;

  @override
  Future<BodyCollectSnapshot> scanForPerson(
    int personId, {
    int maxCandidates = 300,
  }) {
    pending = Completer<BodyCollectSnapshot>();
    return pending!.future;
  }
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

Future<void> _settle(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 80));
  await tester.pumpAndSettle();
}

void main() {
  group('SmartCollectScreen', () {
    appTest(
      'shows faces while the optional body search loads and can be retried',
      (tester, env) async {
        final sara = await seedPerson(env.db, name: 'Sara');
        final matching = unitVec(25);
        await seedFace(env.db, personId: sara, embedding: matching);
        final face = await seedFace(env.db, embedding: matching);
        final bodies = _HeldBodyMatcher(env.db);
        await env.pump(
          tester,
          extra: [
            initialLocationProvider.overrideWithValue('/people/$sara/collect'),
            verifiedBodyMatcherProvider.overrideWithValue(bodies),
          ],
        );
        await _settle(tester);

        expect(find.byKey(Key('collect-face-$face')), findsOneWidget);
        expect(bodies.pending, isNull);
        await tester.tap(find.text('Bodies & Exposed'));
        await tester.pump();
        expect(
          find.text('Looking for body matches using saved fingerprints…'),
          findsOneWidget,
        );
        await tester.tap(find.text('Faces (1)'));
        await _settle(tester);
        expect(find.byKey(Key('collect-face-$face')), findsOneWidget);
        bodies.pending!.completeError(StateError('body search failed'));
        await tester.pump();

        await tester.tap(find.text('Bodies & Exposed'));
        await _settle(tester);
        await tester.tap(find.widgetWithText(FilledButton, 'Try again'));
        await tester.pump();
        bodies.pending!.complete(
          BodyCollectSnapshot(
            personId: sara,
            confirmedBodyCount: 1,
            hasBodyFingerprint: true,
            sameSession: const [],
            strongMatch: const [],
            possible: const [],
          ),
        );
        await _settle(tester);
        expect(find.text('Bodies & Exposed (0)'), findsOneWidget);
        expect(find.text('No matching faceless bodies here'), findsOneWidget);
      },
      session: testSession,
    );

    appTest(
      'navigates from PersonDetailScreen, switches Confidence Bands, and commits Active Learning batch',
      (tester, env) async {
        final frontal = unitVec(10);
        final profile = _ortho(frontal, 11);
        final jitter = _ortho(profile, 12);

        final sara = await seedPerson(env.db, name: 'Sara');
        for (var i = 0; i < 5; i++) {
          await seedFace(
            env.db,
            personId: sara,
            embedding: _withCosine(frontal, jitter, 0.98 - i * 0.004),
          );
        }

        final strong1 = await seedFace(
          env.db,
          embedding: _withCosine(frontal, profile, 0.72),
        );
        final strong2 = await seedFace(
          env.db,
          embedding: _withCosine(frontal, profile, 0.58),
        );
        final likelyFace = await seedFace(
          env.db,
          embedding: _withCosine(frontal, profile, 0.43),
        );
        final toughFace = await seedFace(
          env.db,
          embedding: _withCosine(frontal, profile, 0.31),
        );

        await env.pump(
          tester,
          extra: [initialLocationProvider.overrideWithValue('/people/$sara')],
        );
        await _settle(tester);

        await tester.tap(find.byKey(const Key('person-smart-collect')));
        await _settle(tester);

        expect(find.text('Almost certain (2)'), findsOneWidget);
        expect(find.text('Likely (1)'), findsOneWidget);
        expect(find.text('Tough angles (1)'), findsOneWidget);
        expect(find.byKey(Key('collect-face-$strong1')), findsOneWidget);
        expect(find.byKey(Key('collect-face-$strong2')), findsOneWidget);
        expect(find.text('Confirm & Add 2'), findsOneWidget);

        // Switch to Likely tab -> shows likelyFace.
        await tester.tap(find.byKey(const Key('collect-band-likely')));
        await _settle(tester);
        expect(find.byKey(Key('collect-face-$likelyFace')), findsOneWidget);

        // Switch to Tough angles tab -> shows toughFace.
        await tester.tap(find.byKey(const Key('collect-band-toughAngles')));
        await _settle(tester);
        expect(find.byKey(Key('collect-face-$toughFace')), findsOneWidget);

        // Back to Almost certain: uncheck strong2, commit -> strong1 added, strong2 rejected.
        await tester.tap(find.byKey(const Key('collect-band-almostCertain')));
        await _settle(tester);
        await tester.tap(find.byKey(Key('collect-face-$strong2')));
        await _settle(tester);
        expect(find.text('Confirm & Add 1'), findsOneWidget);

        await tester.tap(find.byKey(const Key('collect-commit-btn')));
        await _settle(tester);

        final faces = {
          for (final f in await env.db.select(env.db.faces).get()) f.id: f,
        };
        expect(faces[strong1]!.personId, sara);
        expect(faces[strong2]!.personId, isNull);
        final rejections = await env.db.select(env.db.faceRejections).get();
        expect(rejections.map((r) => r.faceId), [strong2]);
        expect(find.text('Almost certain (0)'), findsOneWidget);
      },
      session: testSession,
    );

    appTest(
      'Merge Radar reports success before folder moves and face refresh finish',
      (tester, env) async {
        final base = unitVec(50);
        final ortho = _ortho(base, 51);
        final sara = await seedPerson(env.db, name: 'Sara');
        await seedFace(env.db, personId: sara, embedding: base);

        final cluster = await seedPerson(env.db, name: null);
        final sourceMedia = await seedMedia(env.db, asset: 'merge_source');
        final cf1 = await seedFace(
          env.db,
          personId: cluster,
          mediaId: sourceMedia,
          embedding: _withCosine(base, ortho, 0.72),
        );
        final cf2 = await seedFace(
          env.db,
          personId: cluster,
          embedding: _withCosine(base, ortho, 0.70),
        );
        final collector = _HeldFaceRefresh(env.db);
        final resumeMove = Completer<void>();
        final organizer = FakeMediaOrganizer()
          ..seed('merge_source')
          ..beforeWrite = () => resumeMove.future;

        await env.pump(
          tester,
          extra: [
            initialLocationProvider.overrideWithValue('/people/$sara/collect'),
            personCollectorServiceProvider.overrideWithValue(collector),
            mediaOrganizerBridgeProvider.overrideWithValue(organizer),
          ],
        );
        await _settle(tester);

        expect(find.byKey(const Key('collect-merge-radar')), findsOneWidget);
        expect(find.byKey(Key('radar-item-$cluster')), findsOneWidget);

        await tester.tap(find.byKey(Key('radar-item-$cluster')));
        await _settle(tester);
        expect(find.text('Merge selected (1)'), findsOneWidget);

        await tester.tap(find.byKey(const Key('collect-merge-btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text('Merged 1 cluster'), findsOneWidget);
        expect(find.text('Refreshing face suggestions…'), findsOneWidget);
        expect(find.byKey(Key('radar-item-$cluster')), findsNothing);
        expect(organizer.moves, hasLength(1));

        final people = await env.db.select(env.db.persons).get();
        expect(people.map((p) => p.id), [sara]);
        final faces = {
          for (final f in await env.db.select(env.db.faces).get())
            f.id: f.personId,
        };
        expect(faces[cf1], sara);
        expect(faces[cf2], sara);
        expect(find.byKey(const Key('collect-merge-radar')), findsNothing);

        collector.resume.complete();
        await _settle(tester);
        expect(find.text('Refreshing face suggestions…'), findsNothing);
        expect(find.byKey(const Key('collect-merge-radar')), findsNothing);
        expect(resumeMove.isCompleted, isFalse);
        resumeMove.complete();
        await _settle(tester);
      },
      session: testSession,
    );

    appTest(
      'renders Merge Radar with 4 sample crops and bottom bar cleanly on 320dp at 1.8x text scale',
      (tester, env) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        tester.platformDispatcher.textScaleFactorTestValue = 1.8;
        addTearDown(() {
          tester.platformDispatcher.clearTextScaleFactorTestValue();
          tester.view.reset();
        });

        final base = unitVec(80);
        final ortho = _ortho(base, 81);
        final sara = await seedPerson(env.db, name: 'Sara');
        await seedFace(env.db, personId: sara, embedding: base);

        // Candidate face in Almost certain so Reject N + Confirm & Add N both render.
        await seedFace(env.db, embedding: _withCosine(base, ortho, 0.75));

        final cluster = await seedPerson(env.db, name: null);
        for (var i = 0; i < 4; i++) {
          await seedFace(
            env.db,
            personId: cluster,
            embedding: _withCosine(base, ortho, 0.72 - i * 0.01),
            cropPath: 'crops/radar_$i.jpg',
          );
        }

        await env.pump(
          tester,
          extra: [
            initialLocationProvider.overrideWithValue('/people/$sara/collect'),
          ],
        );
        await _settle(tester);

        expect(find.byKey(const Key('collect-merge-radar')), findsOneWidget);
        expect(find.byKey(const Key('collect-reject-btn')), findsOneWidget);
        expect(find.byKey(const Key('collect-commit-btn')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
      session: testSession,
    );

    appTest(
      'Move to Folder on PersonDetailScreen prompts NameSheet if unnamed then opens Organize screen',
      (tester, env) async {
        final unnamed = await seedPerson(env.db, name: null);
        final mediaId = await seedMedia(env.db, asset: 'move_asset_1');
        await seedFace(env.db, mediaId: mediaId, personId: unnamed);
        await AppSettings(env.db).setAutoOrganizeEnabled(false);
        final bridge = FakeMediaOrganizer()..seed('move_asset_1');

        await env.pump(
          tester,
          extra: [
            mediaOrganizerBridgeProvider.overrideWithValue(bridge),
            initialLocationProvider.overrideWithValue('/people/$unnamed'),
          ],
        );
        await _settle(tester);

        await tester.tap(find.byKey(const Key('person-menu')));
        await _settle(tester);
        final moveBtn = find.byKey(const Key('person-move-to-folder'));
        expect(moveBtn, findsOneWidget);
        await tester.tap(moveBtn);
        await _settle(tester);

        // Unnamed person prompts NameSheet.
        expect(find.byKey(const Key('name-sheet-input')), findsOneWidget);
        await tester.enterText(
          find.byKey(const Key('name-sheet-input')),
          'Mona',
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('name-sheet-save')));
        await _settle(tester);

        // Person is now named and Organize screen opened.
        final updated = (await env.db.select(env.db.persons).get()).single;
        expect(updated.name, 'Mona');
        expect(find.byType(OrganizePersonMediaScreen), findsOneWidget);
        expect(find.byKey(const Key('organize-apply')), findsOneWidget);
      },
      session: testSession,
    );

    appTest(
      'reopening Collect More shows cached candidates immediately without a loading screen',
      (tester, env) async {
        final base = unitVec(90);
        final ortho = _ortho(base, 91);
        final sara = await seedPerson(env.db, name: 'Sara');
        await seedFace(env.db, personId: sara, embedding: base);
        final cand = await seedFace(
          env.db,
          embedding: _withCosine(base, ortho, 0.74),
        );
        final collector = _HeldFaceRefresh(env.db);

        await env.pump(
          tester,
          extra: [
            initialLocationProvider.overrideWithValue('/people/$sara'),
            personCollectorServiceProvider.overrideWithValue(collector),
          ],
        );
        await _settle(tester);

        // First open populates the cache.
        await tester.tap(find.byKey(const Key('person-smart-collect')));
        await _settle(tester);
        expect(find.byKey(Key('collect-face-$cand')), findsOneWidget);

        // Go back to PersonDetailScreen, then open Collect More again while refresh is held.
        await tester.pageBack();
        await _settle(tester);
        await tester.tap(find.byKey(const Key('person-smart-collect')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Cached face is visible immediately with no full-screen loading spinner.
        expect(find.byKey(Key('collect-face-$cand')), findsOneWidget);
        expect(
          find.text(
            'Searching your library for matching faces and related groups…',
          ),
          findsNothing,
        );
        expect(find.byType(LinearProgressIndicator), findsNothing);

        collector.resume.complete();
        await _settle(tester);
      },
      session: testSession,
    );

    appTest(
      'body Confirm & Link completes immediately before background folder move finishes',
      (tester, env) async {
        Float32List patchUnit(int idx, [int? b, double wb = 0.0]) {
          final v = Float32List(patchEmbeddingDim);
          v[idx] = 1.0;
          if (b != null) v[b] = wb;
          return v;
        }

        final sara = await seedPerson(env.db, name: 'Sara');
        final base = unitVec(95);
        final t0 = 1700000000000;
        final m1 = await seedMedia(env.db, asset: 'body_anchor_1', takenAt: t0);
        final m2 = await seedMedia(
          env.db,
          asset: 'body_anchor_2',
          takenAt: t0 + 60 * 1000,
        );
        final mCand = await seedMedia(
          env.db,
          asset: 'body_cand_1',
          takenAt: t0 + 3 * 60 * 1000,
        );
        await seedFace(env.db, mediaId: m1, personId: sara, embedding: base);

        Future<int> seedExposed(int mediaId, Float32List chest, {int? pid}) async {
          final id = await seedBody(
            env.db,
            mediaId: mediaId,
            personId: pid,
            linkMethod: pid == null ? null : 'manual',
          );
          await (env.db.update(env.db.bodies)..where((b) => b.id.equals(id)))
              .write(BodiesCompanion(chestEmbedding: Value(embeddingToBlob(chest))));
          return id;
        }

        await seedExposed(m1, patchUnit(5), pid: sara);
        await seedExposed(m2, patchUnit(5, 6, 0.05), pid: sara);
        final candBody = await seedExposed(mCand, patchUnit(5, 7, 0.1));

        final resumeMove = Completer<void>();
        final organizer = FakeMediaOrganizer()
          ..seed('body_anchor_1')
          ..seed('body_anchor_2')
          ..seed('body_cand_1')
          ..beforeWrite = () => resumeMove.future;

        await env.pump(
          tester,
          extra: [
            initialLocationProvider.overrideWithValue('/people/$sara/collect'),
            mediaOrganizerBridgeProvider.overrideWithValue(organizer),
          ],
        );
        await _settle(tester);

        await tester.tap(find.text('Bodies & Exposed'));
        await _settle(tester);
        expect(find.byKey(Key('collect-body-$candBody')), findsOneWidget);

        await tester.tap(find.byKey(const Key('collect-body-commit-btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // UI & DB completed immediately while the background file move is still held.
        expect(find.text('Linked 1 bodies · 0 same-session left'), findsOneWidget);
        expect(find.byKey(Key('collect-body-$candBody')), findsNothing);
        final row = await (env.db.select(
          env.db.bodies,
        )..where((b) => b.id.equals(candBody))).getSingle();
        expect(row.personId, sara);
        expect(row.linkMethod, 'manual');
        expect(organizer.moves, hasLength(1));
        expect(
          organizer.moves.single.map((m) => m.asset.assetId),
          ['body_cand_1'],
          reason: 'only the newly linked body media should be queued for folder sync',
        );
        expect(resumeMove.isCompleted, isFalse);

        resumeMove.complete();
        await _settle(tester);
      },
      session: testSession,
    );

    appTest(
      'Merge Radar Pick photos moves only selected faces from a mixed cluster',
      (tester, env) async {
        final base = unitVec(120);
        final ortho = _ortho(base, 121);
        final sara = await seedPerson(env.db, name: 'Sara');
        await seedFace(env.db, personId: sara, embedding: base, quality: 0.9);

        final mixed = await seedPerson(env.db);
        final matchA = await seedFace(
          env.db,
          personId: mixed,
          embedding: _withCosine(base, ortho, 0.85),
        );
        final matchB = await seedFace(
          env.db,
          personId: mixed,
          embedding: _withCosine(base, ortho, 0.78),
        );
        final stranger = await seedFace(
          env.db,
          personId: mixed,
          embedding: ortho,
        );

        await env.pump(
          tester,
          extra: [
            initialLocationProvider.overrideWithValue('/people/$sara/collect'),
          ],
        );
        await _settle(tester);

        expect(find.byKey(Key('radar-item-$mixed')), findsOneWidget);
        await tester.tap(find.byKey(Key('radar-pick-$mixed')));
        await _settle(tester);

        expect(find.byKey(Key('radar-face-$matchA')), findsOneWidget);
        expect(find.byKey(Key('radar-face-$matchB')), findsOneWidget);
        expect(find.byKey(Key('radar-face-$stranger')), findsOneWidget);

        // Use "Select matching" to select only the faces resembling Sara.
        await tester.tap(find.byKey(const Key('radar-pick-select-matching')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('radar-pick-confirm')));
        await _settle(tester);

        final rowA = await (env.db.select(
          env.db.faces,
        )..where((f) => f.id.equals(matchA))).getSingle();
        final rowB = await (env.db.select(
          env.db.faces,
        )..where((f) => f.id.equals(matchB))).getSingle();
        final rowS = await (env.db.select(
          env.db.faces,
        )..where((f) => f.id.equals(stranger))).getSingle();

        expect(rowA.personId, sara);
        expect(rowB.personId, sara);
        expect(rowS.personId, mixed);
      },
      session: testSession,
    );
  });
}
