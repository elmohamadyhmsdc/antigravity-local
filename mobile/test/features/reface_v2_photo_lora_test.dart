import 'dart:convert';

import 'package:antigravity_mobile/app.dart';
import 'package:antigravity_mobile/data/api/dtos/system.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/domain/jobs/job_tracker.dart';
import 'package:antigravity_mobile/domain/scan/scan_state.dart';
import 'package:antigravity_mobile/features/reface/reface_media.dart';
import 'package:antigravity_mobile/studio_providers.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../domain/job_tracker_test.dart' show FakeStudioApi;
import '../support/fakes.dart';
import '../support/fixtures.dart';
import '../support/harness.dart';
import '../support/seed.dart';
import 'studio_test.dart' show next;

void main() {
  Capabilities photoLoraCaps() {
    final base = fixture('Capabilities.idle');
    return Capabilities.fromJson({
      ...base,
      'server_id': testSession.serverId,
      'engines': {
        ...(base['engines'] as Map<String, dynamic>),
        'reface_photo_lora': true,
        'lora_face_only': true,
      },
    });
  }

  appTest(
    'shows Train Face LoRA CTA when selected person has no LoRA for photo target',
    (tester, env) async {
      env.api.capabilities_ = photoLoraCaps();
      final person = await seedPerson(env.db, name: 'Sara');
      await seedFace(env.db, personId: person, seed: 1);
      env.targetPicker = () async => RefaceTarget.photo(tinyPng);

      await env.pump(
        tester,
        extra: [
          initialLocationProvider.overrideWithValue('/reface?person=$person'),
        ],
      );
      await pickRefaceTarget(tester);
      await tester.tap(find.byKey(const Key('target-face-0')));
      await tester.pumpAndSettle();
      await next(tester);

      expect(
        find.byKey(const Key('reface-train-face-lora-cta')),
        findsOneWidget,
      );
      expect(find.text('Train Face LoRA (~20 min)'), findsOneWidget);
    },
    session: testSession,
  );

  appTest(
    'Photorealistic Face LoRA mode submits reface_photo_lora with target & lora blobs',
    (tester, env) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      messenger.setMockMethodCallHandler(paths, (_) async => env.tmp.path);
      addTearDown(() => messenger.setMockMethodCallHandler(paths, null));

      env.api.capabilities_ = photoLoraCaps();
      final person = await seedPerson(env.db, name: 'Sara');
      await seedFace(env.db, personId: person, seed: 1);
      await tester.runAsync(
        () => env.files.write(
          'loras/face_sara.safetensors',
          Uint8List.fromList([1, 2, 3, 4]),
        ),
      );
      await env.db
          .into(env.db.loras)
          .insert(
            LorasCompanion.insert(
              id: 'lora_face_1',
              personId: Value(person),
              path: 'loras/face_sara.safetensors',
              triggerWord: 'sks_sara',
              createdAt: 100,
            ),
          );
      env.targetPicker = () async => RefaceTarget.photo(tinyPng);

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

      await pickRefaceTarget(tester);
      await tester.tap(find.byKey(const Key('target-face-0')));
      await tester.pumpAndSettle();
      await next(tester);

      expect(
        find.text('Smart Auto · Photorealistic (Face LoRA)'),
        findsOneWidget,
      );

      expect(find.byKey(const Key('reface-photo-lora-picker')), findsOneWidget);
      await next(tester);

      expect(find.byKey(const Key('reface-lora-strength')), findsNothing);
      final pro = find.text('Pro Settings');
      await tester.ensureVisible(pro);
      await tester.tap(pro);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reface-lora-strength')), findsOneWidget);
      expect(find.byKey(const Key('reface-lora-weight')), findsOneWidget);
      expect(find.byKey(const Key('reface-lora-hybrid-swap')), findsOneWidget);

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
      expect(job.type, 'reface_photo_lora');
      final req = jsonDecode(job.requestJson) as Map<String, dynamic>;
      final inputs = req['inputs'] as Map<String, dynamic>;
      final params = req['params'] as Map<String, dynamic>;

      expect(inputs.containsKey('target'), isTrue);
      expect(inputs.containsKey('lora'), isTrue);
      expect(params['trigger_word'], 'sks_sara');
      expect(params['strength'], 0.62);
      expect(params['lora_scale'], 0.85);
      expect(params['init_mode'], 'hybrid_swap');
      expect(params['use_occluder'], isTrue);
      expect(params['target_faces'], hasLength(1));
      expect((params['source_faces'] as List), hasLength(1));

      final ctx =
          jsonDecode((await env.db.setting('artifact.context.${job.id}'))!)
              as Map<String, dynamic>;
      expect(ctx['executionEngine'], 'reface_photo_lora');
      expect(ctx['modelId'], 'lora_face_1');
    },
    session: testSession,
  );
}
