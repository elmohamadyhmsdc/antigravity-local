import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

import '../../data/api/dtos/external_backup.dart';
import '../../data/api/external_backup_api.dart';
import '../../data/db/app_database.dart';
import '../../data/media/media_library.dart';
import '../scan/scan_state.dart';
import 'backup_folder_router.dart';

class ExternalBackupSnapshot {
  const ExternalBackupSnapshot({
    this.run,
    this.counts = const {},
    this.bytes = 0,
    this.bytesPerSecond = 0,
    this.currentFile,
    this.busy = false,
  });

  final ExternalBackupRunRow? run;
  final Map<String, int> counts;
  final int bytes;
  final double bytesPerSecond;
  final String? currentFile;
  final bool busy;

  int get processed => const [
    'verified',
    'skipped',
    'relocated',
    'failed',
    'unreadable_device',
  ].fold(0, (sum, status) => sum + (counts[status] ?? 0));
}

class ExternalBackupEngine {
  ExternalBackupEngine({
    required this._db,
    required this._media,
    required this._keepAlive,
    required this._connection,
    required this._exportDatabase,
    this.notificationTitle = 'External drive backup',
    this.preparingText = 'Preparing media',
  });

  static const _largeFile = 50 * 1024 * 1024;
  static const _inProgress = ['pending', 'uploading', 'failed'];
  final String notificationTitle, preparingText;
  final AppDatabase _db;
  final BackupMediaSource _media;
  final ScanKeepAlive _keepAlive;
  final ({String id, ExternalBackupApi api})? Function() _connection;
  final Future<File> Function(Directory) _exportDatabase;
  final _state = ValueNotifier(const ExternalBackupSnapshot());
  ValueListenable<ExternalBackupSnapshot> get snapshot => _state;
  final _stopwatch = Stopwatch();
  DateTime? _lastNotification;
  DateTime? _lastProgress;
  int _sessionBytes = 0;
  bool _busy = false;
  bool _disposed = false;
  CancelToken? _cancel;
  Future<void>? _recovery;

  int get _now => DateTime.now().millisecondsSinceEpoch;

  Future<void> recoverInterrupted() => _recovery ??= _recover();
  Future<void> _recover() async {
    await (_db.update(
      _db.externalBackupRuns,
    )..where((run) => run.status.equals('running'))).write(
      ExternalBackupRunsCompanion(
        status: const Value('paused'),
        updatedAt: Value(_now),
      ),
    );
    await refresh();
  }

  Future<void> refresh() async {
    if (_busy || _disposed) return;
    final query = _db.select(_db.externalBackupRuns)
      ..orderBy([
        (run) => OrderingTerm.desc(run.status.equals('paused')),
        (run) => OrderingTerm.desc(run.startedAt),
      ])
      ..limit(1);
    final run = await query.getSingleOrNull();
    if (!_busy && run != null) await _publish(run.id);
  }

  Future<List<ExternalBackupItemRow>> inspect(String id, String status) =>
      (_db.select(_db.externalBackupItems)
            ..where((row) => row.runId.equals(id) & row.status.equals(status))
            ..orderBy([(row) => OrderingTerm.asc(row.fileName)]))
          .get();

  Future<void> startNewRun({
    required BackupDrive drive,
    required String rootFolder,
    required bool includeDbBackup,
  }) => _exclusive(() async {
    final connection = _connection();
    if (connection == null) throw StateError('Connect to the paired PC first.');
    final random = Random.secure();
    final id = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final stamp = _now;
    await _db
        .into(_db.externalBackupRuns)
        .insert(
          ExternalBackupRunsCompanion.insert(
            id: id,
            serverId: connection.id,
            driveLetter: drive.letter,
            driveLabel: drive.label,
            rootFolder: rootFolder,
            includeDbBackup: includeDbBackup,
            status: 'running',
            startedAt: stamp,
            updatedAt: stamp,
          ),
        );
    await _run(id, retryOnly: false);
  });

  Future<void> resumeRun(String runId) =>
      _exclusive(() => _run(runId, retryOnly: false));

  Future<void> retryFailed(String runId) =>
      _exclusive(() => _run(runId, retryOnly: true));

  void pause() => _cancel?.cancel('Backup paused');
  void dispose() {
    _disposed = true;
    pause();
    _state.dispose();
  }

  Future<void> _exclusive(Future<void> Function() action) async {
    await recoverInterrupted();
    if (_busy || _disposed) return;
    _busy = true;
    _cancel = CancelToken();
    _sessionBytes = 0;
    _lastNotification = null;
    _lastProgress = null;
    _stopwatch
      ..reset()
      ..start();
    try {
      await action();
    } finally {
      _busy = false;
      _cancel = null;
      _stopwatch.stop();
      final run = _state.value.run;
      if (!_disposed && run != null) await _publish(run.id);
    }
  }

  Future<ExternalBackupRunRow> _readRun(String id) => (_db.select(
    _db.externalBackupRuns,
  )..where((run) => run.id.equals(id))).getSingle();

  Future<void> _changeRun(String id, ExternalBackupRunsCompanion values) =>
      (_db.update(
        _db.externalBackupRuns,
      )..where((run) => run.id.equals(id))).write(values);

  Future<void> _changeItem(int id, ExternalBackupItemsCompanion values) =>
      (_db.update(
        _db.externalBackupItems,
      )..where((row) => row.id.equals(id))).write(values);

  Future<void> _publish(String id, {String? file}) async {
    if (_disposed) return;
    final run = await _readRun(id);
    final rows = await _db
        .customSelect(
          '''
      SELECT status, COUNT(*) AS count, SUM(bytes_uploaded) AS bytes
      FROM external_backup_items WHERE run_id = ? GROUP BY status
    ''',
          variables: [Variable(id)],
        )
        .get();
    if (_disposed) return;
    _state.value = ExternalBackupSnapshot(
      run: run,
      counts: {
        for (final row in rows)
          row.read<String>('status'): row.read<int>('count'),
      },
      bytes: rows.fold(0, (sum, row) => sum + row.read<int>('bytes')),
      bytesPerSecond: _busy && _stopwatch.elapsedMilliseconds > 0
          ? _sessionBytes * 1000 / _stopwatch.elapsedMilliseconds
          : 0,
      currentFile: file,
      busy: _busy,
    );
  }

  Future<void> _pulse(String id, {String? file}) async {
    final now = DateTime.now();
    final last = _lastProgress;
    if (last != null && now.difference(last) < const Duration(seconds: 1)) {
      return;
    }
    _lastProgress = now;
    await _publish(id, file: file);
    await _notify();
  }

  Future<void> _notify() async {
    final now = DateTime.now();
    if (_lastNotification != null &&
        now.difference(_lastNotification!) < const Duration(seconds: 2)) {
      return;
    }
    _lastNotification = now;
    final state = _state.value;
    await _keepAlive.update(
      '${state.processed} / ${state.run?.totalItems ?? 0}',
    );
  }

  void _checkPaused() {
    if (_cancel?.isCancelled ?? true) throw const _BackupPaused();
  }

  Future<void> _run(String id, {required bool retryOnly}) async {
    var run = await _readRun(id);
    try {
      await _changeRun(
        id,
        ExternalBackupRunsCompanion(
          status: const Value('running'),
          lastError: const Value(null),
          finishedAt: const Value(null),
          updatedAt: Value(_now),
        ),
      );
      await _publish(id);
      final connection = _connection();
      if (connection == null || connection.id != run.serverId) {
        throw const ExternalBackupException(
          null,
          'wrong_server',
          'Connect to the PC used for this backup.',
        );
      }
      final api = connection.api;
      await _keepAlive.start(title: notificationTitle, text: preparingText);
      _checkPaused();
      final pcId =
          run.pcRunId ??
          (await api.startOrResumeRun(
            drive: run.driveLetter,
            rootFolder: run.rootFolder,
            requestId: id,
          )).id;
      await _changeRun(id, ExternalBackupRunsCompanion(pcRunId: Value(pcId)));

      if (!run.enumerated) {
        await _enumerate(id);
      }
      final statuses = retryOnly ? const ['failed'] : _inProgress;
      var after = 0;
      while (true) {
        _checkPaused();
        final batch =
            await (_db.select(_db.externalBackupItems)
                  ..where(
                    (item) =>
                        item.runId.equals(id) &
                        item.id.isBiggerThanValue(after) &
                        item.status.isIn(statuses),
                  )
                  ..orderBy([(item) => OrderingTerm.asc(item.id)])
                  ..limit(32))
                .get();
        if (batch.isEmpty) break;
        after = batch.last.id;
        await _transferBatch(id, pcId, api, batch);
      }

      _checkPaused();
      await _updateTotals(id);
      run = await _readRun(id);
      if (run.includeDbBackup && !run.dbBackupUploaded) {
        final directory = await Directory.systemTemp.createTemp(
          'external-backup-db-',
        );
        try {
          final file = await _exportDatabase(directory);
          _checkPaused();
          await api.uploadDbBackup(pcId, file, cancelToken: _cancel);
          await _changeRun(
            id,
            const ExternalBackupRunsCompanion(dbBackupUploaded: Value(true)),
          );
        } finally {
          await directory.delete(recursive: true);
        }
      }
      _checkPaused();
      final result = await api.finalize(pcId);
      final failed = await inspect(id, 'failed');
      await _changeRun(
        id,
        ExternalBackupRunsCompanion(
          status: Value(
            failed.isNotEmpty ? 'completed_with_errors' : result.status,
          ),
          updatedAt: Value(_now),
          finishedAt: Value(_now),
        ),
      );
    } on Object catch (error) {
      final paused = error is _BackupPaused || (_cancel?.isCancelled ?? false);
      await _changeRun(
        id,
        ExternalBackupRunsCompanion(
          status: const Value('paused'),
          lastError: Value(paused ? null : error.toString()),
          updatedAt: Value(_now),
        ),
      );
    } finally {
      await _keepAlive.stop();
    }
  }

  Future<void> _enumerate(String runId) async {
    if (!await _media.requestBackupAccess()) {
      throw StateError(
        'Full photo and video access is required to back up all media.',
      );
    }
    final persons = await _db.select(_db.persons).get();
    final groups = await _db.select(_db.identityGroups).get();
    final router = BackupFolderRouter(groups, persons);
    final personsById = {for (final person in persons) person.id: person};
    await for (final page in _media.allDeviceMedia()) {
      _checkPaused();
      if (page.isEmpty) continue;
      final catalog = {
        for (final row
            in await (_db.select(_db.media)..where(
                  (row) =>
                      row.assetId.isIn(page.map((asset) => asset.asset.id)),
                ))
                .get())
          row.assetId: row,
      };
      final owners = await _owners(
        catalog.values.map((media) => media.id).toList(),
        personsById,
      );
      await _db.batch((batch) {
        for (final descriptor in page) {
          final asset = descriptor.asset;
          final entry = catalog[asset.id];
          final route = router.route(
            asset,
            fileName: descriptor.fileName,
            mimeType: descriptor.mimeType,
            originalPath: descriptor.relativePath,
            scanStatus: entry?.scanStatus,
            owners: owners[entry?.id] ?? const [],
          );
          batch.insert(
            _db.externalBackupItems,
            ExternalBackupItemsCompanion.insert(
              runId: runId,
              assetId: asset.id,
              mediaId: Value(entry?.id),
              kind: asset.kind,
              bucket: route.bucket,
              targetRelPath: route.path,
              originalRelPath: Value(descriptor.relativePath),
              fileName: descriptor.fileName ?? route.path.split('/').last,
              sizeBytes: Value(entry?.sizeBytes ?? 0),
              modifiedAt: max(0, asset.modifiedAt),
              scanStatus: Value(entry?.scanStatus),
              scanError: Value(entry?.scanError),
              status: 'pending',
              updatedAt: _now,
            ),
            mode: InsertMode.insertOrIgnore,
          );
        }
      });
      await _updateTotals(runId);
      await _publish(runId);
      await _notify();
    }
    await _changeRun(
      runId,
      const ExternalBackupRunsCompanion(enumerated: Value(true)),
    );
  }

  Future<Map<int, List<PersonRow>>> _owners(
    List<int> ids,
    Map<int, PersonRow> persons,
  ) async {
    if (ids.isEmpty) return {};
    final placeholders = List.filled(ids.length, '?').join(',');
    final rows = await _db.customSelect('''
      SELECT f.media_id, f.person_id FROM faces f
      WHERE f.media_id IN ($placeholders) AND f.hidden = 0 AND f.person_id IS NOT NULL
        AND NOT EXISTS (SELECT 1 FROM face_rejections r
          WHERE r.face_id = f.id AND r.person_id = f.person_id)
      UNION
      SELECT b.media_id, b.person_id FROM bodies b
      WHERE b.media_id IN ($placeholders) AND b.hidden = 0 AND b.person_id IS NOT NULL
        AND NOT EXISTS (SELECT 1 FROM body_rejections r
          WHERE r.body_id = b.id AND r.person_id = b.person_id)
    ''', variables: [...ids, ...ids].map(Variable<int>.new).toList()).get();
    final result = <int, List<PersonRow>>{};
    for (final row in rows) {
      final person = persons[row.read<int>('person_id')];
      if (person != null) {
        (result[row.read<int>('media_id')] ??= []).add(person);
      }
    }
    return result;
  }

  Future<void> _updateTotals(String id) async {
    final totals = await _db
        .customSelect(
          '''
      SELECT COUNT(*) AS count, COALESCE(SUM(size_bytes), 0) AS bytes
      FROM external_backup_items WHERE run_id = ?
    ''',
          variables: [Variable(id)],
        )
        .getSingle();
    await _changeRun(
      id,
      ExternalBackupRunsCompanion(
        totalItems: Value(totals.read<int>('count')),
        totalBytes: Value(totals.read<int>('bytes')),
        updatedAt: Value(_now),
      ),
    );
  }

  Future<void> _transferBatch(
    String id,
    String pcId,
    ExternalBackupApi api,
    List<ExternalBackupItemRow> rows,
  ) async {
    _checkPaused();
    final known = [
      for (final row in rows)
        if (row.sizeBytes > 0) _planItem(row),
    ];
    final plans = <String, BackupPlanResult>{};
    if (known.isNotEmpty) {
      try {
        for (final plan in await api.planBatch(pcId, known)) {
          plans[plan.assetId] = plan;
        }
      } on ExternalBackupException catch (error) {
        if (error.pausesRun) rethrow;
        // Retry individual items below so a rejected item cannot block the batch.
      }
    }

    final pending = <ExternalBackupItemRow>[];
    for (final row in rows) {
      _checkPaused();
      if (!await _completeFromPlan(row, plans[row.assetId])) pending.add(row);
    }
    await _pulse(id);

    // Open at most two handles at a time. A large file runs alone regardless of type.
    for (var index = 0; index < pending.length; index++) {
      _checkPaused();
      final first = pending[index];
      final original = await _media.openRawForBackup(first.assetId);
      final firstPlan = plans[first.assetId];
      if (original.size > _largeFile || index + 1 == pending.length) {
        await _transfer(id, pcId, api, first, original, firstPlan);
      } else {
        final second = pending[++index];
        final secondPlan = plans[second.assetId];
        BackupReadableFile? next;
        try {
          next = await _media.openRawForBackup(second.assetId);
        } on Object {
          await original.dispose();
          rethrow;
        }
        if (next.size > _largeFile) {
          try {
            await _transfer(id, pcId, api, first, original, firstPlan);
          } on Object {
            await next.dispose();
            rethrow;
          }
          await _transfer(id, pcId, api, second, next, secondPlan);
        } else {
          await Future.wait([
            _transfer(id, pcId, api, first, original, firstPlan),
            _transfer(id, pcId, api, second, next, secondPlan),
          ]);
        }
      }
      await _pulse(id);
    }
    await _updateTotals(id);
  }

  BackupPlanItem _planItem(
    ExternalBackupItemRow row, {
    int? size,
    String? bucket,
    String? target,
  }) => BackupPlanItem(
    assetId: row.assetId,
    bucket: bucket ?? row.bucket,
    targetPath: target ?? row.targetRelPath,
    fileName: row.fileName,
    size: size ?? row.sizeBytes,
    modifiedAt: row.modifiedAt,
    originalPath: row.originalRelPath,
    scanStatus: row.scanStatus,
    scanError: row.scanError,
  );

  Future<bool> _completeFromPlan(
    ExternalBackupItemRow row,
    BackupPlanResult? plan,
  ) async {
    final status = switch (plan?.status) {
      'already_backed_up' => 'skipped',
      'relocated' => 'relocated',
      _ => null,
    };
    if (status == null) return false;
    await _changeItem(
      row.id,
      ExternalBackupItemsCompanion(
        attempts: Value(row.attempts + 1),
        status: Value(status),
        lastError: const Value(null),
        updatedAt: Value(_now),
      ),
    );
    return true;
  }

  Future<void> _transfer(
    String id,
    String pcId,
    ExternalBackupApi api,
    ExternalBackupItemRow row,
    BackupReadableFile original,
    BackupPlanResult? planned,
  ) async {
    try {
      _checkPaused();
      await _changeItem(
        row.id,
        ExternalBackupItemsCompanion(
          attempts: Value(row.attempts + 1),
          updatedAt: Value(_now),
        ),
      );
      final file = original.file;
      var target = row.targetRelPath;
      var bucket = row.bucket;
      if (original.size == 0 &&
          bucket != 'scan_failed' &&
          bucket != 'corrupted_or_raw') {
        final path = (row.originalRelPath ?? '')
            .split(RegExp(r'[/\\]'))
            .where((part) => !const ['', '.', '..'].contains(part.trim()))
            .map(backupPathSegment);
        target = [
          'Unreadable_Media',
          'Corrupted_Or_Raw',
          ...path,
          target.split('/').last,
        ].join('/');
        bucket = 'corrupted_or_raw';
      }
      final planItem = _planItem(
        row,
        bucket: bucket,
        target: target,
        size: original.size,
      );
      await _changeItem(
        row.id,
        ExternalBackupItemsCompanion(
          sizeBytes: Value(original.size),
          bucket: Value(bucket),
          targetRelPath: Value(target),
        ),
      );
      if (file == null) {
        final reason =
            original.reason ?? 'The device could not open this media.';
        await api.recordUnreadable(pcId, planItem, _limitError(reason));
        await _changeItem(
          row.id,
          ExternalBackupItemsCompanion(
            status: const Value('unreadable_device'),
            lastError: Value(reason),
            updatedAt: Value(_now),
          ),
        );
        return;
      }

      final plan = planned != null && original.size == row.sizeBytes
          ? planned
          : (await api.planBatch(pcId, [planItem])).single;
      if (await _completeFromPlan(row, plan)) return;

      _checkPaused();
      await _pulse(id, file: row.fileName);
      final hash = await ExternalBackupApi.hashFile(file, check: _checkPaused);
      _checkPaused();
      await _changeItem(
        row.id,
        ExternalBackupItemsCompanion(
          status: const Value('uploading'),
          sha256: Value(hash),
          updatedAt: Value(_now),
        ),
      );
      var previousOffset = plan.offset;
      await api.uploadFileResumable(
        pcId,
        plan.itemKey,
        file,
        sha256: hash,
        size: original.size,
        offset: plan.offset,
        cancelToken: _cancel,
        onOffset: (offset) async {
          _sessionBytes += max(0, offset - previousOffset);
          previousOffset = offset;
          await _changeItem(
            row.id,
            ExternalBackupItemsCompanion(
              bytesUploaded: Value(offset),
              updatedAt: Value(_now),
            ),
          );
          await _pulse(id, file: row.fileName);
        },
      );
      await _changeItem(
        row.id,
        ExternalBackupItemsCompanion(
          status: const Value('verified'),
          lastError: const Value(null),
          updatedAt: Value(_now),
        ),
      );
    } on Object catch (error) {
      if (error is _BackupPaused || (_cancel?.isCancelled ?? false)) rethrow;
      if (error is ExternalBackupException && error.pausesRun) rethrow;
      await _changeItem(
        row.id,
        ExternalBackupItemsCompanion(
          status: const Value('failed'),
          lastError: Value(error.toString()),
          updatedAt: Value(_now),
        ),
      );
    } finally {
      await original.dispose();
    }
  }

  String _limitError(String reason) =>
      reason.length <= 4096 ? reason : reason.substring(0, 4096);
}

class _BackupPaused implements Exception {
  const _BackupPaused();
}
