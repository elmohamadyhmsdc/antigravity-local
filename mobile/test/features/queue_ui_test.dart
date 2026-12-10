import 'dart:async';

import 'package:antigravity_mobile/data/api/dtos/system.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/domain/pose/pose_semantics_backfill.dart';
import 'package:antigravity_mobile/domain/queue/pc_task_queue.dart';
import 'package:antigravity_mobile/domain/scan/glint_backfill.dart';
import 'package:antigravity_mobile/domain/scan/scan_state.dart';
import 'package:antigravity_mobile/domain/sensitive/embedding_backfill.dart';
import 'package:antigravity_mobile/features/settings/sections/ai_upgrades_section.dart';
import 'package:antigravity_mobile/l10n/app_localizations.dart';
import 'package:antigravity_mobile/library_providers.dart';
import 'package:antigravity_mobile/providers.dart';
import 'package:antigravity_mobile/ui/chrome/control_center_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/fixtures.dart';

void main() {
  Capabilities fullCaps() {
    final json = fixture('Capabilities.idle');
    final engines = Map<String, dynamic>.from(json['engines'] as Map);
    engines['face_glint_v2'] = true;
    engines['pose_semantics'] = true;
    engines['sensitive_detection'] = true;
    engines['body_embeddings'] = true;
    json['engines'] = engines;
    return Capabilities.fromJson(json);
  }

  Future<PcTaskQueue> seedQueue(
    TestEnv env, {
    required PcAvailability Function() availability,
    required Future<PcTaskExecutionResult> Function(PcQueuedTask) runTask,
  }) async {
    return PcTaskQueue(
      readSetting: () async {
        final row = await (env.db.select(
          env.db.settings,
        )..where((s) => s.key.equals(PcTaskQueue.settingKey))).getSingleOrNull();
        return row?.value;
      },
      writeSetting: (v) async {
        await env.db.into(env.db.settings).insertOnConflictUpdate(
          SettingsCompanion.insert(key: PcTaskQueue.settingKey, value: v),
        );
      },
      checkPcAvailability: availability,
      runTask: runTask,
      keepAlive: const NoKeepAlive(),
      delay: (_) => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
  }

  testWidgets('ai_upgrades_allow_enqueuing_while_scan_is_active', (tester) async {
    final env = TestEnv(session: testSession);
    addTearDown(() async => env.dispose(tester));
    final caps = fullCaps();
    final gate = Completer<void>();
    final queue = await seedQueue(
      env,
      availability: () => PcAvailability.ready,
      runTask: (task) async {
        if (task.kind == PcTaskKind.scan) {
          await gate.future;
        }
        return const PcTaskExecutionResult.completed();
      },
    );
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
      queue.dispose();
    });
    await queue.enqueue(PcTaskKind.scan);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...env.overrides,
          serverStatusProvider.overrideWithValue(AsyncData(ServerReady(caps))),
          scanProgressProvider.overrideWith(
            (ref) => Stream.value(
              const ScanProgress(phase: ScanPhase.running, done: 1, total: 10),
            ),
          ),
          glintBackfillSummaryProvider.overrideWith(
            (ref) => Stream.value(
              const GlintBackfillSummary(total: 10, upgraded: 2, pending: 8),
            ),
          ),
          bodyBackfillSummaryProvider.overrideWith(
            (ref) => Stream.value(
              const BodyBackfillSummary(total: 10, upgraded: 2, pending: 8),
            ),
          ),
          poseSemanticsSummaryProvider.overrideWith(
            (ref) => Stream.value(
              const PoseSemanticsSummary(total: 10, upgraded: 2, pending: 8),
            ),
          ),
          pcTaskQueueProvider.overrideWithValue(queue),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(
            body: SingleChildScrollView(child: AiUpgradesSection(collapsible: false)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Add to queue'), findsNWidgets(3));

    final faceBtn = find.byKey(const Key('settings-glint-start'));
    await tester.ensureVisible(faceBtn);
    await tester.tap(faceBtn);
    await tester.pumpAndSettle();

    final bodyBtn = find.byKey(const Key('settings-body-start'));
    await tester.ensureVisible(bodyBtn);
    await tester.tap(bodyBtn);
    await tester.pumpAndSettle();

    expect(find.text('Queued (#1)'), findsOneWidget);
    expect(find.text('Queued (#2)'), findsOneWidget);
    expect(find.text('Remove'), findsNWidgets(2));
  });

  testWidgets('ai_upgrades_allow_enqueuing_while_pc_is_server_busy', (tester) async {
    final env = TestEnv(session: testSession);
    addTearDown(() async => env.dispose(tester));
    final caps = fullCaps();
    final queue = await seedQueue(
      env,
      availability: () => PcAvailability.busy,
      runTask: (_) async => const PcTaskExecutionResult.completed(),
    );
    addTearDown(queue.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...env.overrides,
          serverStatusProvider.overrideWithValue(AsyncData(ServerBusy(caps))),
          glintBackfillSummaryProvider.overrideWith(
            (ref) => Stream.value(
              const GlintBackfillSummary(total: 5, upgraded: 0, pending: 5),
            ),
          ),
          bodyBackfillSummaryProvider.overrideWith(
            (ref) => Stream.value(
              const BodyBackfillSummary(total: 5, upgraded: 0, pending: 5),
            ),
          ),
          poseSemanticsSummaryProvider.overrideWith(
            (ref) => Stream.value(
              const PoseSemanticsSummary(total: 5, upgraded: 0, pending: 5),
            ),
          ),
          pcTaskQueueProvider.overrideWithValue(queue),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(
            body: SingleChildScrollView(child: AiUpgradesSection(collapsible: false)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Add to queue'), findsNWidgets(3));
    await tester.tap(find.byKey(const Key('settings-glint-start')));
    await tester.pump();
    expect(queue.state.containsKind(PcTaskKind.faceUpgrade), isTrue);
  });

  testWidgets('control_center_displays_reorders_and_removes_queued_tasks', (tester) async {
    final env = TestEnv(session: testSession);
    addTearDown(() async => env.dispose(tester));
    final caps = fullCaps();
    final gate = Completer<void>();
    final queue = await seedQueue(
      env,
      availability: () => PcAvailability.ready,
      runTask: (task) async {
        if (task.kind == PcTaskKind.scan) {
          await gate.future;
        }
        return const PcTaskExecutionResult.completed();
      },
    );
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
      queue.dispose();
    });

    await queue.enqueue(PcTaskKind.scan);
    final tFace = await queue.enqueue(PcTaskKind.faceUpgrade);
    final tBody = await queue.enqueue(PcTaskKind.bodyUpgrade);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...env.overrides,
          serverStatusProvider.overrideWithValue(AsyncData(ServerReady(caps))),
          pcTaskQueueProvider.overrideWithValue(queue),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(body: ControlCenterSheet()),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Up next (2)'), findsOneWidget);
    expect(find.byKey(Key('queue-item-${tFace.id}')), findsOneWidget);
    expect(find.byKey(Key('queue-item-${tBody.id}')), findsOneWidget);

    // Move bodyUpgrade up before faceUpgrade
    await tester.tap(find.byKey(Key('queue-move-up-${tBody.id}')));
    await tester.pump();
    expect(queue.state.queued.first.id, tBody.id);

    // Remove faceUpgrade
    await tester.tap(find.byKey(Key('queue-remove-${tFace.id}')));
    await tester.pump();
    expect(queue.state.queued.map((t) => t.id).toList(), [tBody.id]);

    // Clear remaining queued items
    await tester.tap(find.byKey(const Key('control-center-clear-queue')));
    await tester.pump();
    expect(queue.state.queued, isEmpty);
  });
}
