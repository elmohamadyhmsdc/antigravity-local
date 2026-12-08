import 'dart:convert';
import 'dart:io';

import 'package:antigravity_mobile/app.dart';
import 'package:antigravity_mobile/data/api/dtos/system.dart';
import 'package:antigravity_mobile/data/repositories/dfm_repository.dart';
import 'package:antigravity_mobile/domain/jobs/job_tracker.dart';
import 'package:antigravity_mobile/domain/scan/scan_state.dart';
import 'package:antigravity_mobile/features/reface/reface_media.dart';
import 'package:antigravity_mobile/studio_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../domain/job_tracker_test.dart' show FakeStudioApi;
import '../support/fakes.dart';
import '../support/fixtures.dart';
import '../support/harness.dart';
import '../support/seed.dart';
import 'reface_direct_identity_test.dart' show tapVisible;
import 'studio_test.dart' show next;

void main() {
  Capabilities videoV2Caps({bool glint = true, bool dfmBlob = true}) {
    final base = fixture('Capabilities.idle');
    return Capabilities.fromJson({
      ...base,
      'server_id': testSession.serverId,
      'engines': {
        ...(base['engines'] as Map<String, dynamic>),
        'reface_video_v2': true,
        'face_glint_v2': glint,
        'dfm_blob_upload': dfmBlob,
      },
    });
  }

  appTest(
    'video target with reface_video_v2 sends pipeline_version v2, mkl color_transfer, glint tracking, and 0.0 boost',
    (tester, env) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      messenger.setMockMethodCallHandler(paths, (_) async => env.tmp.path);
      addTearDown(() => messenger.setMockMethodCallHandler(paths, null));

      env.api.capabilities_ = videoV2Caps(glint: true);
      final person = await seedPerson(env.db, name: 'Sara');
      await seedFace(env.db, personId: person, seed: 1);
      final video = File('${env.tmp.path}/target.mp4');
      await tester.runAsync(() => video.writeAsBytes([1, 2, 3, 4]));
      env.targetPicker = () async => RefaceTarget.video(video);

      await env.pump(
        tester,
        extra: [
          initialLocationProvider.overrideWithValue('/reface?person=$person'),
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

      await tapVisible(tester, const Key('reface-all-faces'));
      await pickRefaceTarget(tester);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();

      await next(tester);
      // No phone .dfm for Sara -> inline Train Video Model (.dfm) CTA is shown
      expect(find.byKey(const Key('reface-train-dfm-cta')), findsOneWidget);

      await next(tester);
      expect(find.byKey(const Key('reface-color-transfer')), findsNothing);
      final pro = find.text('Pro Settings');
      await tester.ensureVisible(pro);
      await tester.tap(pro);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reface-color-transfer')), findsOneWidget);

      final submit = find.byKey(const Key('reface-next'));
      await tester.ensureVisible(submit);
      await tester.pumpAndSettle();
      await tester.tap(submit);
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();
        if ((await env.db.select(env.db.jobs).get()).isNotEmpty &&
            find.byType(LinearProgressIndicator).evaluate().isEmpty) {
          break;
        }
      }
      await tester.pumpAndSettle();

      final job = (await env.db.select(env.db.jobs).get()).single;
      expect(job.type, 'reface_video');
      final req = jsonDecode(job.requestJson) as Map<String, dynamic>;
      final params = req['params'] as Map<String, dynamic>;
      expect(params['pipeline_version'], 'v2');
      expect(params['color_transfer'], 'mkl');
      expect(params['use_glint_tracking'], isTrue);
      expect(params['landmark_smoothing'], 'zero_phase');
      expect(params['identity_boost'], 0.0);
      expect(params.containsKey('use_3d_geometry'), isFalse);
    },
    session: testSession,
  );

  appTest(
    'phone-owned private .dfm uploads via inputs.dfm without params.dfm_model',
    (tester, env) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      messenger.setMockMethodCallHandler(paths, (_) async => env.tmp.path);
      addTearDown(() => messenger.setMockMethodCallHandler(paths, null));

      env.api.capabilities_ = videoV2Caps(glint: true, dfmBlob: true);
      final person = await seedPerson(env.db, name: 'Sara');
      await seedFace(env.db, personId: person, seed: 1);

      await tester.runAsync(() async {
        await env.files.write(
          'dfms/sara_job.dfm',
          Uint8List.fromList([9, 8, 7, 6]),
        );
        await DfmRepository(env.db, env.files).saveModel(
          DfmModelRecord(
            id: 'sara_job',
            personId: person,
            name: 'sara_amp_192',
            path: 'dfms/sara_job.dfm',
            architecture: 'amp',
            resolution: 192,
            iterations: 50000,
            createdAt: 100,
            sha256: 'aa',
            sizeBytes: 4,
          ),
        );
      });

      final video = File('${env.tmp.path}/target.mp4');
      await tester.runAsync(() => video.writeAsBytes([1, 2, 3, 4]));
      env.targetPicker = () async => RefaceTarget.video(video);

      await env.pump(
        tester,
        extra: [
          initialLocationProvider.overrideWithValue('/reface?person=$person'),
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

      await tapVisible(tester, const Key('reface-all-faces'));
      await pickRefaceTarget(tester);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();

      await next(tester);
      expect(find.text('Smart Auto · Trained identity model'), findsOneWidget);
      expect(find.byKey(const Key('reface-dfm-picker')), findsOneWidget);
      await next(tester);
      final submit = find.byKey(const Key('reface-next'));
      await tester.ensureVisible(submit);
      await tester.pumpAndSettle();
      await tester.tap(submit);
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();
        if ((await env.db.select(env.db.jobs).get()).isNotEmpty &&
            find.byType(LinearProgressIndicator).evaluate().isEmpty) {
          break;
        }
      }
      await tester.pumpAndSettle();

      final job = (await env.db.select(env.db.jobs).get()).single;
      final req = jsonDecode(job.requestJson) as Map<String, dynamic>;
      final inputs = req['inputs'] as Map<String, dynamic>;
      final params = req['params'] as Map<String, dynamic>;
      expect(inputs.containsKey('dfm'), isTrue);
      expect(params.containsKey('dfm_model'), isFalse);
      expect(params['pipeline_version'], 'v2');
      expect(params['color_transfer'], 'mkl');
      expect(params.containsKey('identity_boost'), isFalse);
    },
    session: testSession,
  );
}
