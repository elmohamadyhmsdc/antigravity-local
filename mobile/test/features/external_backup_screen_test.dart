import 'package:antigravity_mobile/data/api/api_exception.dart';
import 'package:antigravity_mobile/data/api/dtos/system.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/features/backup/external_backup_screen.dart';
import 'package:antigravity_mobile/l10n/app_localizations.dart';
import 'package:antigravity_mobile/library_providers.dart';
import 'package:antigravity_mobile/providers.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/fixtures.dart';

void main() {
  final ready = ServerReady(
    Capabilities.fromJson(fixture('Capabilities.idle')),
  );

  Future<void> show(
    WidgetTester tester,
    TestEnv env,
    FakeExternalBackupApi api, {
    ServerStatus? status,
  }) async {
    await tester.binding.setSurfaceSize(const Size(650, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => env.dispose(tester));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...env.overrides,
          externalBackupApiProvider.overrideWithValue(api),
          serverStatusProvider.overrideWithValue(AsyncData(status ?? ready)),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ExternalBackupScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'shows destination details and starts a backup on the chosen drive',
    (tester) async {
      final env = TestEnv(session: testSession);
      final api = FakeExternalBackupApi();
      await show(tester, env, api);
      expect(find.text('X:  Archive'), findsOneWidget);
      expect(find.text('FAT32'), findsOneWidget);
      expect(
        find.text('FAT32 files must be smaller than 4 GiB.'),
        findsOneWidget,
      );
      expect(find.text('System drive'), findsOneWidget);
      expect(find.text('Existing backup'), findsOneWidget);
      await tester.tap(find.text('X:  Archive'));
      await tester.enterText(
        find.byKey(const Key('external-backup-root')),
        'Pictures',
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('external-backup-start')));
      await tester.pumpAndSettle();
      expect(api.requests.single, startsWith('X/Pictures/'));
      expect(find.text('Backup finished'), findsOneWidget);
    },
  );

  testWidgets('keeps start disabled without a connected PC', (tester) async {
    final env = TestEnv();
    await show(tester, env, FakeExternalBackupApi());
    expect(
      find.text('Connect to your paired PC to start or resume a backup.'),
      findsOneWidget,
    );
    final start = tester.widget<FilledButton>(
      find.byKey(const Key('external-backup-start')),
    );
    expect(start.onPressed, isNull);
  });

  testWidgets('restores an interrupted run and lists the exact failure', (
    tester,
  ) async {
    final env = TestEnv(session: testSession);
    await env.db
        .into(env.db.externalBackupRuns)
        .insert(
          ExternalBackupRunsCompanion.insert(
            id: 'local',
            serverId: testSession.serverId,
            driveLetter: 'X',
            driveLabel: 'Archive',
            rootFolder: 'Pictures',
            status: 'running',
            includeDbBackup: false,
            startedAt: 1,
            updatedAt: 1,
            totalItems: const Value(1),
            enumerated: const Value(true),
          ),
        );
    await env.db
        .into(env.db.externalBackupItems)
        .insert(
          ExternalBackupItemsCompanion.insert(
            runId: 'local',
            assetId: 'asset',
            kind: 'photo',
            bucket: 'unassigned',
            fileName: 'portrait.jpg',
            targetRelPath: 'Unassigned/Unknown_Date/portrait.jpg',
            originalRelPath: const Value('DCIM/Camera'),
            modifiedAt: 1,
            status: 'failed',
            lastError: const Value('Hash mismatch'),
            updatedAt: 1,
          ),
        );
    await show(
      tester,
      env,
      FakeExternalBackupApi(),
      status: const ServerOffline(
        ApiException(code: 'offline', message: 'Offline'),
      ),
    );
    expect(find.text('Backup paused'), findsOneWidget);
    final resume = tester.widget<FilledButton>(
      find.byKey(const Key('external-backup-resume')),
    );
    expect(resume.onPressed, isNull);
    await tester.tap(find.byKey(const Key('external-backup-inspect-failed')));
    await tester.pumpAndSettle();
    expect(find.text('portrait.jpg'), findsOneWidget);
    expect(find.text('DCIM/Camera\nHash mismatch'), findsOneWidget);
    expect(find.text('Retry failed (1)'), findsOneWidget);
  });
}
