import 'dart:convert';
import 'dart:typed_data';

import 'package:antigravity_mobile/app.dart';
import 'package:antigravity_mobile/data/api/dtos/system.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/repositories/dfm_repository.dart';
import 'package:antigravity_mobile/domain/jobs/job_tracker.dart';
import 'package:antigravity_mobile/domain/scan/scan_state.dart';
import 'package:antigravity_mobile/studio_providers.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../domain/job_tracker_test.dart' show FakeStudioApi;
import '../support/fakes.dart';
import '../support/fixtures.dart';
import '../support/harness.dart';
import '../support/seed.dart';

void main() {
  Capabilities dfmCaps({bool dfmTrain = true}) {
    final base = fixture('Capabilities.idle');
    return Capabilities.fromJson({
      ...base,
      'server_id': testSession.serverId,
      'engines': {
        ...(base['engines'] as Map<String, dynamic>),
        'dfm_train': dfmTrain,
        'dfm_blob_upload': true,
      },
    });
  }

  appTest(
    'DfmTrainScreen shows GlintR100 purity, switches AMP vs SAEHD, builds faceset and queues train_dfm',
    (tester, env) async {
      env.api.capabilities_ = dfmCaps(dfmTrain: true);
      final personId = await seedPerson(env.db, name: 'Sara');
      final cropRel = await tester.runAsync(
        () => env.files.write('faces/sara_crop.jpg', tinyPng),
      );
      final faceId = await seedFace(
        env.db,
        personId: personId,
        cropPath: cropRel,
        seed: 1,
      );
      // Attach a valid 512-d GlintR100 vector
      final glint = Float32List(512)..[0] = 1.0;
      await (env.db.update(
        env.db.faces,
      )..where((f) => f.id.equals(faceId))).write(
        FacesCompanion(glintEmbedding: Value(glint.buffer.asUint8List())),
      );

      await env.pump(
        tester,
        extra: [
          initialLocationProvider.overrideWithValue(
            '/studio/reface/train-dfm?personId=$personId',
          ),
          studioApiProvider.overrideWithValue(FakeStudioApi()),
          jobTrackerProvider.overrideWith((ref) {
            final tracker = JobTracker(
              repository: ref.read(studioRepositoryProvider),
              api: () => null,
              keepAlive: const NoKeepAlive(),
            );
            ref.onDispose(tracker.dispose);
            return tracker;
          }),
        ],
      );

      expect(find.byKey(const Key('dfm-face-count')), findsOneWidget);
      expect(find.text('1 sharp face available'), findsOneWidget);
      expect(
        find.textContaining('Enhanced face matching active'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('dfm-pick-target-video')), findsNothing);

      final pro = find.byKey(const PageStorageKey('dfm-pro-settings'));
      await tester.ensureVisible(pro);
      await tester.tap(pro);
      await tester.pumpAndSettle();

      // Target-specific training asks for the target video.
      await tester.ensureVisible(find.text('Target-Specific (SAEHD)'));
      await tester.tap(find.text('Target-Specific (SAEHD)'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('dfm-pick-target-video')), findsOneWidget);

      // Switch back to AMP
      await tester.tap(find.text('Universal (AMP)'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('dfm-pick-target-video')), findsNothing);

      // Build faceset from gallery
      final buildBtn = find.byKey(const Key('dfm-build-faceset'));
      await tester.scrollUntilVisible(
        buildBtn,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(buildBtn);
      await tester.pumpAndSettle();
      await tester.tap(buildBtn);
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();
        if ((await env.db.select(env.db.jobs).get()).isNotEmpty) break;
      }

      final jobsAfterFaceset = await env.db.select(env.db.jobs).get();
      expect(jobsAfterFaceset, hasLength(1));
      expect(jobsAfterFaceset.single.type, 'build_dfm_faceset');
      final fsReq =
          jsonDecode(jobsAfterFaceset.single.requestJson)
              as Map<String, dynamic>;
      final fsParams = fsReq['params'] as Map<String, dynamic>;
      expect(fsParams['anchor_embedding'], isA<String>());
      expect(fsParams['anchor_embedding_v2'], isA<String>());

      // Save a ready faceset and verify Start .dfm training queues train_dfm
      await tester.runAsync(() async {
        await env.files.write(
          'dfm_facesets/fs_ready.zip',
          Uint8List.fromList([1, 2, 3, 4]),
        );
        await DfmRepository(env.db, env.files).saveFaceset(
          DfmFacesetRecord(
            id: 'fs_ready',
            personId: personId,
            path: 'dfm_facesets/fs_ready.zip',
            faceCount: 24,
            createdAt: 200,
            sha256: 'ab' * 32,
          ),
        );
      });
      await tester.pumpAndSettle();

      final trainBtn = find.byKey(const Key('dfm-start-training'));
      await tester.scrollUntilVisible(
        trainBtn,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(trainBtn);
      await tester.pumpAndSettle();
      await tester.tap(trainBtn);
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();
        if ((await env.db.select(env.db.jobs).get()).length >= 2) break;
      }

      final allJobs = await env.db.select(env.db.jobs).get();
      final trainJob = allJobs.firstWhere((j) => j.type == 'train_dfm');
      final trainReq = jsonDecode(trainJob.requestJson) as Map<String, dynamic>;
      final trainParams = trainReq['params'] as Map<String, dynamic>;
      final trainInputs = trainReq['inputs'] as Map<String, dynamic>;
      expect(trainInputs.containsKey('faceset'), isTrue);
      expect(trainParams['architecture'], 'amp');
      expect(trainParams['resolution'], 192);
      expect(trainParams['target_iterations'], 50000);
      expect(trainParams['batch_size'], 4);
    },
    session: testSession,
  );

  appTest(
    'DfmTrainScreen lets user review, remove with undo, and build faceset from edited photos',
    (tester, env) async {
      env.api.capabilities_ = dfmCaps(dfmTrain: true);
      final personId = await seedPerson(env.db, name: 'Mona');
      final m1 = await seedMedia(env.db, asset: 'asset-1', modifiedAt: 1000);
      final m2 = await seedMedia(env.db, asset: 'asset-2', modifiedAt: 2000);
      env.library.bytes['asset-1'] = tinyPng;
      env.library.bytes['asset-2'] = tinyPng;
      await seedFace(env.db, mediaId: m1, personId: personId, seed: 10);
      await seedFace(env.db, mediaId: m2, personId: personId, seed: 20);

      await env.pump(
        tester,
        extra: [
          initialLocationProvider.overrideWithValue(
            '/studio/reface/train-dfm?personId=$personId',
          ),
          studioApiProvider.overrideWithValue(FakeStudioApi()),
          jobTrackerProvider.overrideWith((ref) {
            final tracker = JobTracker(
              repository: ref.read(studioRepositoryProvider),
              api: () => null,
              keepAlive: const NoKeepAlive(),
            );
            ref.onDispose(tracker.dispose);
            return tracker;
          }),
        ],
      );

      expect(find.byKey(const Key('dfm-selected-count')), findsOneWidget);
      expect(find.text('2 training photos · Auto-picked'), findsOneWidget);

      // Open training data review screen
      await tester.tap(find.byKey(const Key('dfm-review-photos')));
      await tester.pumpAndSettle();

      expect(find.text('2 / 128 photos · Auto-picked'), findsOneWidget);

      // Remove one photo -> count drops to 1
      await tester.tap(find.byIcon(Icons.close).first);
      await tester.pumpAndSettle();
      expect(find.text('1 / 128 photos · Edited'), findsOneWidget);

      // Undo restores it back to 2
      await tester.tap(find.byKey(const Key('dfm-review-undo')));
      await tester.pumpAndSettle();
      expect(find.text('2 / 128 photos · Edited'), findsOneWidget);

      // Remove one again and confirm selection
      await tester.tap(find.byIcon(Icons.close).first);
      await tester.pumpAndSettle();
      expect(find.text('1 / 128 photos · Edited'), findsOneWidget);

      await tester.tap(find.byKey(const Key('dfm-review-done')));
      await tester.pumpAndSettle();

      expect(find.text('1 training photo · Edited'), findsOneWidget);

      // Build faceset uses the edited 1-photo selection
      final buildBtn = find.byKey(const Key('dfm-build-faceset'));
      await tester.scrollUntilVisible(
        buildBtn,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(buildBtn);
      await tester.pumpAndSettle();
      await tester.tap(buildBtn);
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();
        if ((await env.db.select(env.db.jobs).get()).isNotEmpty) break;
      }

      final jobs = await env.db.select(env.db.jobs).get();
      expect(jobs, hasLength(1));
      expect(jobs.single.type, 'build_dfm_faceset');
      final req = jsonDecode(jobs.single.requestJson) as Map<String, dynamic>;
      final inputs = req['inputs'] as Map<String, dynamic>;
      expect((inputs['images'] as List).length, 1);
    },
    session: testSession,
  );
}
