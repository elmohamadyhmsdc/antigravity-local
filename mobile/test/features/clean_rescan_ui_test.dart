import 'package:antigravity_mobile/data/api/api_exception.dart';
import 'package:antigravity_mobile/data/api/dtos/system.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/domain/queue/pc_task_queue.dart';
import 'package:antigravity_mobile/domain/scan/clean_rescan_service.dart';
import 'package:antigravity_mobile/domain/scan/scan_state.dart';
import 'package:antigravity_mobile/features/settings/sections/maintenance_section.dart';
import 'package:antigravity_mobile/l10n/app_localizations.dart';
import 'package:antigravity_mobile/library_providers.dart';
import 'package:antigravity_mobile/providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/fixtures.dart';
import '../support/seed.dart';

void main() {
  Capabilities readyCaps() => Capabilities.fromJson(fixture('Capabilities.idle'));

  Future<PcTaskQueue> buildQueue(
    TestEnv env,
    List<PcQueuedTask> startedTasks,
  ) async {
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
      checkPcAvailability: () => PcAvailability.ready,
      runTask: (task) async {
        startedTasks.add(task);
        return const PcTaskExecutionResult.completed();
      },
      keepAlive: const NoKeepAlive(),
      delay: (_) => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }

  testWidgets(
    'Clean rescan from scratch shows exact preview counts and runs prepare + enqueues scan',
    (tester) async {
      final env = TestEnv(session: testSession);
      addTearDown(() async => env.dispose(tester));

      final photoId = await seedMedia(env.db, asset: 'p1', status: 'done');
      final aliceId = await seedPerson(env.db, name: 'Alice');
      await seedFace(env.db, mediaId: photoId, personId: aliceId);

      final startedTasks = <PcQueuedTask>[];
      final queue = await buildQueue(env, startedTasks);
      addTearDown(queue.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...env.overrides,
            serverStatusProvider.overrideWith(
              (ref) => Stream.value(ServerReady(readyCaps())),
            ),
            pcTaskQueueProvider.overrideWithValue(queue),
          ],
          child: const MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SingleChildScrollView(
                child: MaintenanceSection(focused: true),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open Repair grouping sheet.
      await tester.tap(find.byKey(const Key('settings-grouping-repair')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('settings-clean-rescan-library')),
        findsOneWidget,
      );
      expect(find.text('Clean rescan from scratch'), findsOneWidget);

      // Tap Clean rescan from scratch -> confirmation dialog with preview counts.
      await tester.tap(find.byKey(const Key('settings-clean-rescan-library')));
      await tester.pumpAndSettle();

      expect(find.text('Clean rescan from scratch?'), findsOneWidget);
      expect(find.textContaining('1 named people'), findsOneWidget);
      expect(find.textContaining('rescan 1 items from scratch'), findsOneWidget);
      expect(find.byKey(const Key('clean-rescan-backup-first')), findsOneWidget);

      // Confirm Clean & rescan.
      await tester.tap(find.byKey(const Key('clean-rescan-confirm')));
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 25));
        final done = await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          return await CleanRescanService.isActive(env.db) &&
              startedTasks.isNotEmpty;
        });
        if (done == true) break;
      }
      await tester.pumpAndSettle();

      expect(await CleanRescanService.isActive(env.db), isTrue);
      expect(await env.db.select(env.db.faces).get(), isEmpty);
      expect(
        (await env.db.select(env.db.persons).get()).map((p) => p.id),
        [aliceId],
      );
      expect(startedTasks.map((t) => t.kind), [PcTaskKind.scan]);
      expect(startedTasks.single.enumerateScan, isTrue);
    },
  );

  testWidgets(
    'Clean rescan confirm button is disabled when PC is offline',
    (tester) async {
      final env = TestEnv(session: testSession);
      addTearDown(() async => env.dispose(tester));

      await seedMedia(env.db, asset: 'p1', status: 'done');
      await seedPerson(env.db, name: 'Bob');

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...env.overrides,
            serverStatusProvider.overrideWith(
              (ref) => Stream.value(
                ServerOffline(ApiException.network('unreachable')),
              ),
            ),
          ],
          child: const MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SingleChildScrollView(
                child: MaintenanceSection(focused: true),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('settings-grouping-repair')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('settings-clean-rescan-library')));
      await tester.pumpAndSettle();

      expect(
        find.text('Connect to your PC before starting a clean rescan.'),
        findsOneWidget,
      );
      final confirmBtn = tester.widget<FilledButton>(
        find.byKey(const Key('clean-rescan-confirm')),
      );
      expect(confirmBtn.onPressed, isNull);
    },
  );
}
