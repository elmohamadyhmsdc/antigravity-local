import 'dart:convert';

import 'package:antigravity_mobile/app.dart';
import 'package:antigravity_mobile/data/api/dtos/system.dart';
import 'package:antigravity_mobile/domain/curation/auto_dataset_curator.dart';
import 'package:antigravity_mobile/domain/jobs/job_tracker.dart';
import 'package:antigravity_mobile/domain/scan/scan_state.dart';
import 'package:antigravity_mobile/features/lora/curation_controller.dart';
import 'package:antigravity_mobile/features/lora/curation_review_screen.dart';
import 'package:antigravity_mobile/l10n/app_localizations.dart';
import 'package:antigravity_mobile/library_providers.dart';
import 'package:antigravity_mobile/providers.dart';
import 'package:antigravity_mobile/studio_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../domain/job_tracker_test.dart' show FakeStudioApi;
import '../support/fakes.dart';
import '../support/harness.dart';
import '../support/seed.dart';

void main() {
  test('AutoDatasetCurator faceOnly mode curates up to 40 sharp faces and no bodies', () {
    final candidates = <CurationCandidate>[
      for (var i = 0; i < 45; i++)
        CurationCandidate(
          detectionId: i + 1,
          mediaId: i + 1,
          assetId: 'face_$i',
          isVideo: false,
          category: CurationCategory.face,
          quality: i < 42 ? 0.85 : 0.2,
          yaw: (i * 7 - 60).toDouble(),
          facePx: 180,
        ),
      for (var i = 0; i < 10; i++)
        CurationCandidate(
          detectionId: 100 + i,
          mediaId: 100 + i,
          assetId: 'upper_$i',
          isVideo: false,
          category: CurationCategory.upper,
          quality: 0.9,
        ),
      for (var i = 0; i < 10; i++)
        CurationCandidate(
          detectionId: 200 + i,
          mediaId: 200 + i,
          assetId: 'body_$i',
          isVideo: false,
          category: CurationCategory.body,
          quality: 0.9,
          extent: 'full',
        ),
    ];

    const fullCurator = AutoDatasetCurator(mode: CurationDatasetMode.fullCharacter);
    final fullResult = fullCurator.curate(candidates);
    expect(fullResult.faces.length, 7);
    expect(fullResult.upper.length, 5);
    expect(fullResult.body.length, 8);

    const faceOnlyCurator = AutoDatasetCurator(mode: CurationDatasetMode.faceOnly);
    final faceOnlyResult = faceOnlyCurator.curate(candidates);
    expect(faceOnlyResult.faces.length, 40);
    expect(faceOnlyResult.upper, isEmpty);
    expect(faceOnlyResult.body, isEmpty);
    expect(faceOnlyResult.faces.every((c) => c.quality >= 0.45), isTrue);
  });

  test('CurationNotifier setDatasetMode defaults faceDetailerEnabled=false in faceOnly', () {
    final controller = CurationNotifier(
      initialState: const CurationState(
        personId: 1,
        personName: 'Sara',
        faceDetailerEnabled: true,
      ),
    );
    expect(controller.state.datasetMode, CurationDatasetMode.fullCharacter);

    controller.setDatasetMode(CurationDatasetMode.faceOnly);
    expect(controller.state.datasetMode, CurationDatasetMode.faceOnly);
    expect(controller.state.faceDetailerEnabled, isFalse);

    controller.setDatasetMode(CurationDatasetMode.fullCharacter);
    expect(controller.state.datasetMode, CurationDatasetMode.fullCharacter);
    expect(controller.state.faceDetailerEnabled, isTrue);
  });

  appTest(
    'CurationReviewScreen supports face_only mode and sends dataset_mode: face_only',
    (tester, env) async {
      final personId = await seedPerson(env.db, name: 'Sara');
      for (var i = 0; i < 6; i++) {
        await seedFace(env.db, personId: personId, seed: i + 1);
      }

      final faceCandidates = [
        for (var i = 0; i < 6; i++)
          CurationCandidate(
            detectionId: i + 1,
            mediaId: i + 1,
            assetId: 'asset_$i',
            isVideo: false,
            category: CurationCategory.face,
            quality: 0.9,
            facePx: 180,
          ),
      ];

      final status = ServerReady(
        Capabilities.fromJson({
          'api_version': '1.0.0',
          'server_id': testSession.serverId,
          'name': 'PC',
          'embedding_model': {'id': 'buffalo_l@1', 'dim': 512},
          'engines': {
            'reface': true,
            'reface_v3': true,
            'reface_v2': true,
            'dfm_models': <String>[],
            'undress': false,
            'lora_train': true,
            'lora_generate': true,
            'body_detection': true,
            'lora_face_only': true,
          },
          'restorers': <String>[],
          'lora_base_checkpoints': <String>[],
          'limits': {'max_image_px': 4096, 'max_upload_mb': 2048, 'blob_cache_mb': 20480},
        }),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(env.db),
            fileStoreProvider.overrideWithValue(env.files),
            mediaLibraryProvider.overrideWithValue(env.library),
            serverStatusProvider.overrideWithValue(AsyncData(status)),
            curationControllerProvider.overrideWith(
              () => CurationNotifier(
                initialState: CurationState(
                  personId: personId,
                  personName: 'Sara',
                  faces: faceCandidates,
                  triggerWord: 'sks_sara',
                  datasetMode: CurationDatasetMode.faceOnly,
                  faceDetailerEnabled: false,
                ),
              ),
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: CurationReviewScreen(
              personId: personId,
              personName: 'Sara',
              initialMode: CurationDatasetMode.faceOnly,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('curation-dataset-mode')), findsOneWidget);
      expect(find.byKey(const Key('curation-tab-all')), findsOneWidget);
      expect(find.byKey(const Key('curation-tab-face')), findsOneWidget);
      expect(find.byKey(const Key('curation-tab-upper')), findsNothing);
      expect(find.byKey(const Key('curation-tab-body')), findsNothing);
    },
    session: testSession,
  );

  appTest(
    'CurationReviewScreen route ?mode=face_only submits dataset_mode: face_only',
    (tester, env) async {
      final personId = await seedPerson(env.db, name: 'Sara');
      final base = unitVec(1);
      for (var i = 0; i < 6; i++) {
        final mediaId = await seedMedia(env.db, asset: 'asset_$i');
        await seedFace(
          env.db,
          mediaId: mediaId,
          personId: personId,
          embedding: near(base, i + 10, 0.1),
          quality: 0.9,
        );
        env.library.bytes['asset_$i'] = tinyPng;
      }

      final caps = {
        'api_version': '1.0.0',
        'server_id': testSession.serverId,
        'name': 'PC',
        'embedding_model': {'id': 'buffalo_l@1', 'dim': 512},
        'engines': {
          'reface': true,
          'reface_v3': true,
          'reface_v2': true,
          'dfm_models': <String>[],
          'undress': false,
          'lora_train': true,
          'lora_generate': true,
          'body_detection': true,
          'lora_face_only': true,
        },
        'restorers': <String>[],
        'lora_base_checkpoints': <String>[],
        'limits': {'max_image_px': 4096, 'max_upload_mb': 2048, 'blob_cache_mb': 20480},
      };
      env.api.capabilities_ = Capabilities.fromJson(caps);

      await env.pump(
        tester,
        extra: [
          initialLocationProvider.overrideWithValue(
            '/studio/curation/$personId?mode=face_only&name=Sara',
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

      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pumpAndSettle();
        if (find.byKey(const Key('curation-card-1')).evaluate().isNotEmpty) {
          break;
        }
      }

      await tester.tap(find.byKey(const Key('curation-submit')));
      for (var i = 0; i < 80; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        if ((await env.db.select(env.db.jobs).get()).isNotEmpty) break;
      }
      await tester.pump();

      final snackbars = find.byType(SnackBar).evaluate();
      if (snackbars.isNotEmpty) {
        final bar = snackbars.first.widget as SnackBar;
        fail('Unexpected SnackBar: ${(bar.content as Text).data}');
      }

      final jobs = await env.db.select(env.db.jobs).get();
      expect(jobs, hasLength(1));
      final req = jsonDecode(jobs.single.requestJson) as Map<String, dynamic>;
      expect(req['type'], 'build_lora_dataset');
      final params = req['params'] as Map<String, dynamic>;
      expect(params['dataset_mode'], 'face_only');
      expect(params['enable_face_detailer'], isFalse);
    },
    session: testSession,
  );
}
