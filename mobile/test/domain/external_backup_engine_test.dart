import 'dart:io';

import 'package:antigravity_mobile/data/api/external_backup_api.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/domain/backup/external_backup_engine.dart';
import 'package:antigravity_mobile/domain/scan/scan_state.dart';
import 'package:drift/drift.dart' hide isNull;
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

void main() {
  late TestEnv env;
  late FakeExternalBackupApi api;
  late ExternalBackupEngine engine;

  ExternalBackupEngine buildEngine() => ExternalBackupEngine(
    db: env.db,
    media: env.library,
    keepAlive: const NoKeepAlive(),
    connection: () => (id: 'pc', api: api),
    exportDatabase: (dir) =>
        File('${dir.path}/test.agbackup').writeAsString('archive'),
  );

  setUp(() async {
    env = TestEnv();
    api = FakeExternalBackupApi();
    engine = buildEngine();
    env.library.setAlbum('unscanned', syntheticAssets(4));
    for (final id in ['asset-1', 'asset-2', 'asset-3']) {
      env.library.files[id] = await File(
        '${env.tmp.path}/$id.jpg',
      ).writeAsString('abcd');
    }
  });
  tearDown(() async {
    engine.dispose();
    await env.db.close();
    await env.tmp.delete(recursive: true);
  });

  Future<void> start({bool archive = false}) => engine.startNewRun(
    drive: FakeExternalBackupApi.drive,
    rootFolder: 'Archive',
    includeDbBackup: archive,
  );

  Future<void> catalogWithKnownSizes() async {
    for (var i = 1; i <= 4; i++) {
      await env.db
          .into(env.db.media)
          .insert(
            MediaCompanion.insert(
              assetId: 'asset-$i',
              kind: 'photo',
              sizeBytes: const Value(4),
            ),
          );
    }
  }

  test(
    'plans known originals together and skips opening reused files',
    () async {
      await catalogWithKnownSizes();
      api.planStatus.addAll({
        'asset-1': 'already_backed_up',
        'asset-2': 'already_backed_up',
        'asset-3': 'relocated',
        'asset-4': 'already_backed_up',
      });
      await start();
      expect(
        api.planBatches.map((batch) => batch.map((item) => item.assetId)),
        [
          ['asset-1', 'asset-2', 'asset-3', 'asset-4'],
        ],
      );
      expect(env.library.backupOpens, isEmpty);
      expect(api.uploads, isEmpty);
      expect(engine.snapshot.value.counts, {'skipped': 3, 'relocated': 1});
    },
  );

  test('replans only an upload whose actual size changed', () async {
    await catalogWithKnownSizes();
    await env.library.files['asset-1']!.writeAsString('new bytes');
    for (var i = 2; i <= 4; i++) {
      api.planStatus['asset-$i'] = 'already_backed_up';
    }
    await start();
    expect(api.planBatches.map((batch) => batch.map((item) => item.size)), [
      [4, 4, 4, 4],
      [9],
    ]);
    expect(env.library.backupOpens, ['asset-1']);
    expect(api.uploads, ['asset-1']);
    expect(engine.snapshot.value.bytes, 9);
  });

  test(
    'tracks uploaded, skipped, relocated and unreadable device media',
    () async {
      api.planStatus.addAll({
        'asset-2': 'already_backed_up',
        'asset-3': 'relocated',
      });
      await env.db
          .into(env.db.media)
          .insert(
            MediaCompanion.insert(
              assetId: 'asset-1',
              kind: 'photo',
              scanStatus: const Value('failed'),
            ),
          );
      await start(archive: true);
      final state = engine.snapshot.value;
      expect(state.run!.status, 'completed_with_errors');
      expect(state.counts, {
        'verified': 1,
        'skipped': 1,
        'relocated': 1,
        'unreadable_device': 1,
      });
      expect(state.bytes, 4);
      expect(state.run!.totalItems, 4);
      expect(api.uploads, ['asset-1']);
      expect(api.unreadable, ['asset-4']);
      expect(
        api.plans.where((item) => item.assetId == 'asset-1').single.bucket,
        'scan_failed',
      );
      expect(api.archives, 1);
      expect(api.finalized, 1);
    },
  );

  for (final (status, code) in [
    (503, 'drive_disconnected'),
    (507, 'insufficient_storage'),
  ]) {
    test(
      'pauses on $code and resumes unfinished media after restart',
      () async {
        api.uploadFailures['asset-3'] = ExternalBackupException(
          status,
          code,
          code,
        );
        await start();
        final run = engine.snapshot.value.run!;
        expect(run.status, 'paused');
        expect(run.lastError, code);
        expect(engine.snapshot.value.counts['verified'], 2);
        await (env.db.update(env.db.externalBackupRuns)
              ..where((row) => row.id.equals(run.id)))
            .write(const ExternalBackupRunsCompanion(status: Value('running')));
        engine.dispose();
        engine = buildEngine();
        await engine.recoverInterrupted();
        expect(engine.snapshot.value.run!.status, 'paused');
        api.uploadFailures.clear();
        api.offsets['asset-3'] = 2;
        api.uploads.clear();
        await engine.resumeRun(run.id);
        expect(api.uploads, ['asset-3']);
        expect(api.reportedOffsets['asset-3'], 2);
        expect(engine.snapshot.value.counts['verified'], 3);
        expect(api.requests, hasLength(1));
      },
    );
  }

  test('retry failed uploads only the failed items', () async {
    api.uploadFailures['asset-2'] = const ExternalBackupException(
      422,
      'hash_mismatch',
      'Hash mismatch',
    );
    await start();
    final state = engine.snapshot.value;
    expect(state.counts['failed'], 1);
    final failed = await engine.inspect(state.run!.id, 'failed');
    expect(failed.single.lastError, 'Hash mismatch');
    api.uploadFailures.clear();
    api.uploads.clear();
    await engine.retryFailed(state.run!.id);
    expect(api.uploads, ['asset-2']);
    expect(engine.snapshot.value.counts['verified'], 3);
  });

  test(
    'pause cancels active transfers and preserves outstanding items',
    () async {
      api.duringUpload = (_) async => engine.pause();
      await start();
      final paused = engine.snapshot.value;
      expect(paused.run!.status, 'paused');
      expect(paused.run!.lastError, isNull);
      expect(api.finalized, 0);
      api.duringUpload = null;
      await engine.resumeRun(paused.run!.id);
      expect(engine.snapshot.value.counts['verified'], 3);
    },
  );
}
