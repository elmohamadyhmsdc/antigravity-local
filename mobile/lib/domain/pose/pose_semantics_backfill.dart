import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart';

import '../../data/api/api_exception.dart';
import '../../data/api/dtos/analyze.dart';
import '../../data/api/mobile_api.dart';
import '../../data/db/app_database.dart';
import '../../data/files/crop_cache.dart';
import '../../data/files/crop_cutter.dart';
import '../../data/files/file_store.dart';
import '../../data/media/media_library.dart';
import '../../data/platform/video_frames.dart';
import '../scan/glint_backfill.dart' show BatchCropCutter;
import '../scan/scan_state.dart';

const poseSemanticsBatchSize = 16;
const poseSemanticsCurrentVersion = 1;
const poseSemanticsUnavailableVersion = -1;
const _videoFrameChunkSize = 8;

class PoseSemanticsSummary {
  const PoseSemanticsSummary({
    required this.total,
    required this.upgraded,
    required this.pending,
    this.skipped = 0,
  });

  final int total;
  final int upgraded;
  final int pending;
  final int skipped;

  @override
  bool operator ==(Object other) =>
      other is PoseSemanticsSummary &&
      other.total == total &&
      other.upgraded == upgraded &&
      other.pending == pending &&
      other.skipped == skipped;

  @override
  int get hashCode => Object.hash(total, upgraded, pending, skipped);
}

class PoseSemanticsProgress {
  const PoseSemanticsProgress({
    this.running = false,
    this.paused = false,
    this.processed = 0,
    this.upgraded = 0,
    this.skipped = 0,
    this.total = 0,
    this.lastError,
    this.wasBusy = false,
  });

  final bool running;
  final bool paused;
  final int processed;
  final int upgraded;
  final int skipped;
  final int total;
  final String? lastError;
  final bool wasBusy;

  double get fraction =>
      total <= 0 ? 0.0 : ((upgraded + skipped) / total).clamp(0.0, 1.0);

  PoseSemanticsProgress copyWith({
    bool? running,
    bool? paused,
    int? processed,
    int? upgraded,
    int? skipped,
    int? total,
    String? lastError,
    bool clearError = false,
    bool? wasBusy,
  }) {
    return PoseSemanticsProgress(
      running: running ?? this.running,
      paused: paused ?? this.paused,
      processed: processed ?? this.processed,
      upgraded: upgraded ?? this.upgraded,
      skipped: skipped ?? this.skipped,
      total: total ?? this.total,
      lastError: clearError ? null : (lastError ?? this.lastError),
      wasBusy: wasBusy ?? this.wasBusy,
    );
  }
}

/// Optional batched backfill worker that sends body crops (1..16 per request)
/// to `POST /v1/analyze/pose_semantics` on the paired PC and stores surface +
/// AI posture tags into `body_pose_semantics` and `body_pose_tags (source='ai')`.
class PoseSemanticsBackfill {
  PoseSemanticsBackfill({
    required this.db,
    required this.files,
    required this.api,
    this.cropCache,
    this.batchSize = poseSemanticsBatchSize,
    this.media,
    this.videoFrames,
    BatchCropCutter? cutBatch,
    this.keepAlive,
    this.keepAliveTitle = 'Analyzing body positions',
    this.maxRegeneratedPerBatch = 16,
    this.maxSide = 1600,
    this.yieldInterval = const Duration(milliseconds: 8),
  }) : cutBatch =
           cutBatch ?? (media != null || videoFrames != null ? cutCrops : null);

  final AppDatabase db;
  final FileStore files;
  final MobileApi? Function() api;
  final CropCache? Function()? cropCache;
  final int batchSize;
  final MediaLibrary? media;
  final LocalVideoFrames? videoFrames;
  final BatchCropCutter? cutBatch;
  final ScanKeepAlive? keepAlive;
  final String keepAliveTitle;
  final int maxRegeneratedPerBatch;
  final int maxSide;
  final Duration yieldInterval;

  final _controller = StreamController<PoseSemanticsProgress>.broadcast();
  PoseSemanticsProgress _progress = const PoseSemanticsProgress();
  bool _running = false;
  bool _pauseRequested = false;

  PoseSemanticsProgress get progress => _progress;
  Stream<PoseSemanticsProgress> get stream => _controller.stream;
  bool get isRunning => _running;

  void _emit(PoseSemanticsProgress next) {
    _progress = next;
    if (!_controller.isClosed) _controller.add(next);
  }

  void pause() {
    _pauseRequested = true;
    if (_running) {
      _emit(_progress.copyWith(paused: true));
    }
  }

  Future<void> dispose() => _controller.close();

  static const _eligibleWhere =
      "b.hidden = 0 AND b.kind = 'person' AND (b.crop_path IS NOT NULL OR b.media_id IS NOT NULL)";

  static const _pendingWhere =
      '$_eligibleWhere AND (s.body_id IS NULL OR (s.version >= 0 AND s.version < $poseSemanticsCurrentVersion))';

  static const _skippedWhere =
      '$_eligibleWhere AND s.version = $poseSemanticsUnavailableVersion';

  static const _summarySql =
      'SELECT '
      '(SELECT COUNT(*) FROM bodies b WHERE $_eligibleWhere) AS total, '
      '(SELECT COUNT(*) FROM bodies b LEFT JOIN body_pose_semantics s ON s.body_id = b.id WHERE $_pendingWhere) AS pending, '
      '(SELECT COUNT(*) FROM bodies b JOIN body_pose_semantics s ON s.body_id = b.id WHERE $_skippedWhere) AS skipped';

  Stream<int> watchPending() => db
      .customSelect(
        'SELECT COUNT(*) AS n FROM bodies b '
        'LEFT JOIN body_pose_semantics s ON s.body_id = b.id '
        'WHERE $_pendingWhere',
        readsFrom: {db.bodies},
      )
      .watchSingle()
      .map((row) => row.read<int>('n'));

  Stream<PoseSemanticsSummary> watchSummary() => db
      .customSelect(_summarySql, readsFrom: {db.bodies})
      .watchSingle()
      .map(_summaryFromRow);

  Future<PoseSemanticsSummary> countSummary() async {
    final row = await db
        .customSelect(_summarySql, readsFrom: {db.bodies})
        .getSingle();
    return _summaryFromRow(row);
  }

  /// Clears permanent-skip markers (`version = -1`) so skipped bodies can be retried.
  Future<int> resetSkipped() async {
    final count = await db.customUpdate(
      'DELETE FROM body_pose_semantics WHERE version = $poseSemanticsUnavailableVersion',
      updates: {db.bodies},
      updateKind: UpdateKind.delete,
    );
    return count;
  }

  static PoseSemanticsSummary _summaryFromRow(QueryRow row) {
    final total = row.read<int>('total');
    final pending = row.read<int>('pending');
    final skipped = row.read<int>('skipped');
    return PoseSemanticsSummary(
      total: total,
      upgraded: math.max(0, total - pending - skipped),
      pending: pending,
      skipped: skipped,
    );
  }

  Future<PoseSemanticsProgress> run({
    bool Function()? shouldContinue,
  }) async {
    if (_running) return _progress;
    final client = api();
    final initial = await countSummary();
    if (client == null) {
      _emit(
        PoseSemanticsProgress(
          running: false,
          paused: false,
          processed: 0,
          upgraded: initial.upgraded,
          skipped: initial.skipped,
          total: initial.total,
          lastError: 'Pair and connect your PC to upgrade.',
        ),
      );
      return _progress;
    }

    _running = true;
    _pauseRequested = false;
    var processed = 0;
    var upgraded = initial.upgraded;
    var skipped = initial.skipped;
    final total = initial.total;
    String? lastError;
    var wasBusy = false;
    _emit(
      PoseSemanticsProgress(
        running: true,
        paused: false,
        processed: 0,
        upgraded: upgraded,
        skipped: skipped,
        total: total,
      ),
    );

    var hasCursor = false;
    int? afterMediaId;
    var afterBodyId = 0;
    var decodedAnyOriginals = false;
    var decodedSinceCacheClear = 0;
    final useInMemoryRegen = media != null || videoFrames != null;
    final regenCap = math.max(1, maxRegeneratedPerBatch);

    try {
      await _keepAliveStart(total: total, upgraded: upgraded);

      while (!_pauseRequested && (shouldContinue?.call() ?? true)) {
        final activeClient = api();
        if (activeClient == null) {
          lastError = 'Pair and connect your PC to upgrade.';
          break;
        }
        final rows = await _fetchPendingPage(
          hasCursor: hasCursor,
          afterMediaId: afterMediaId,
          afterBodyId: afterBodyId,
        );
        if (rows.isEmpty) break;

        final bodyIds = <int>[];
        final batchRows = <_PendingBodyRow>[];
        final fromDisk = <bool>[];
        final crops = <Uint8List>[];
        final unrecoverableIds = <int>[];

        var i = 0;
        var rowsConsumed = 0;
        var regeneratedInBatch = 0;
        _PendingBodyRow? lastProcessedRow;

        while (i < rows.length) {
          if (_pauseRequested || !(shouldContinue?.call() ?? true)) break;
          if (regeneratedInBatch >= regenCap && rowsConsumed > 0) break;

          final groupMediaId = rows[i].mediaId;
          var groupEnd = i + 1;
          while (groupEnd < rows.length &&
              rows[groupEnd].mediaId == groupMediaId) {
            groupEnd++;
          }
          final group = rows.sublist(i, groupEnd);

          final missingRows = <_PendingBodyRow>[];
          for (final row in group) {
            if (_pauseRequested || !(shouldContinue?.call() ?? true)) break;
            final cropPath = row.cropPath;
            if (cropPath == null || cropPath.isEmpty) {
              if (useInMemoryRegen) {
                missingRows.add(row);
              } else {
                unrecoverableIds.add(row.id);
              }
              continue;
            }

            Uint8List? bytes;
            try {
              final file = files.resolve(cropPath);
              if (await file.exists()) {
                bytes = await file.readAsBytes();
              }
            } on Object {
              bytes = null;
            }

            if (bytes != null && bytes.isNotEmpty) {
              _addCrop(bodyIds, batchRows, fromDisk, crops, row, bytes, disk: true);
            } else if (useInMemoryRegen) {
              missingRows.add(row);
            } else {
              final ensuredBytes = await _ensureViaCropCache(cropPath);
              if (ensuredBytes != null && ensuredBytes.isNotEmpty) {
                _addCrop(
                  bodyIds,
                  batchRows,
                  fromDisk,
                  crops,
                  row,
                  ensuredBytes,
                  disk: true,
                );
              } else {
                unrecoverableIds.add(row.id);
              }
            }
          }

          if (_pauseRequested || !(shouldContinue?.call() ?? true)) break;

          if (missingRows.isNotEmpty) {
            regeneratedInBatch += missingRows.length;
            final beforeCount = bodyIds.length;
            final regen = await _regenerateGroupInMemory(
              missingRows: missingRows,
              bodyIds: bodyIds,
              batchRows: batchRows,
              fromDisk: fromDisk,
              crops: crops,
              shouldContinue: shouldContinue,
            );
            if (regen.decoded) {
              decodedAnyOriginals = true;
              decodedSinceCacheClear++;
              if (decodedSinceCacheClear >= 10) {
                decodedSinceCacheClear = 0;
                try {
                  await media?.clearCache();
                } on Object {
                  /* non-fatal */
                }
              }
              if (yieldInterval > Duration.zero) {
                await Future<void>.delayed(yieldInterval);
              }
            }
            if (regen.attempted &&
                !_pauseRequested &&
                (shouldContinue?.call() ?? true)) {
              final recovered = {
                for (var k = beforeCount; k < bodyIds.length; k++) bodyIds[k],
              };
              for (final row in missingRows) {
                if (recovered.contains(row.id)) continue;
                if (_pauseRequested || !(shouldContinue?.call() ?? true)) break;
                final altCrop = await _tryRecoverFromAlternateMedia(row);
                if (altCrop != null && altCrop.isNotEmpty) {
                  decodedAnyOriginals = true;
                  _addCrop(
                    bodyIds,
                    batchRows,
                    fromDisk,
                    crops,
                    row,
                    altCrop,
                    disk: false,
                  );
                } else {
                  unrecoverableIds.add(row.id);
                }
              }
            }
          }

          if (_pauseRequested || !(shouldContinue?.call() ?? true)) break;

          rowsConsumed += group.length;
          lastProcessedRow = group.last;
          i = groupEnd;
        }

        if (_pauseRequested || !(shouldContinue?.call() ?? true)) break;
        if (lastProcessedRow == null) break;

        hasCursor = true;
        afterMediaId = lastProcessedRow.mediaId;
        afterBodyId = lastProcessedRow.id;
        processed += rowsConsumed;

        if (unrecoverableIds.isNotEmpty) {
          await _markUnavailable(unrecoverableIds);
          skipped += unrecoverableIds.toSet().length;
        }

        if (crops.isEmpty) {
          _emit(
            PoseSemanticsProgress(
              running: true,
              paused: false,
              processed: processed,
              upgraded: upgraded,
              skipped: skipped,
              total: total,
            ),
          );
          continue;
        }

        final batchResult = await _submitBatch(
          client: activeClient,
          bodyIds: bodyIds,
          batchRows: batchRows,
          fromDisk: fromDisk,
          crops: crops,
          useInMemoryRegen: useInMemoryRegen,
          shouldContinue: shouldContinue,
        );
        if (batchResult.decodedOriginals) {
          decodedAnyOriginals = true;
        }
        upgraded += batchResult.upgraded;
        skipped += batchResult.skipped;
        if (batchResult.error != null) {
          lastError = batchResult.error;
          wasBusy = batchResult.wasBusy;
          break;
        }
        _emit(
          PoseSemanticsProgress(
            running: true,
            paused: false,
            processed: processed,
            upgraded: upgraded,
            skipped: skipped,
            total: total,
          ),
        );
        await _keepAliveUpdate(total: total, upgraded: upgraded);
      }
    } finally {
      if (decodedAnyOriginals) {
        try {
          await media?.clearCache();
        } on Object {
          /* non-fatal */
        }
      }
      await _keepAliveStop();
      try {
        final finalSummary = await countSummary();
        upgraded = finalSummary.upgraded;
        skipped = finalSummary.skipped;
      } on Object {
        /* non-fatal */
      }
      _running = false;
      _emit(
        PoseSemanticsProgress(
          running: false,
          paused: _pauseRequested,
          processed: processed,
          upgraded: upgraded,
          skipped: skipped,
          total: total,
          lastError: lastError,
          wasBusy: wasBusy,
        ),
      );
    }
    return _progress;
  }

  static bool _isPerCropImageError(ApiException e) =>
      e.code == 'bad_image' ||
      e.code == 'too_large' ||
      e.statusCode == 400 ||
      e.statusCode == 413;

  Future<void> _markUnavailable(Iterable<int> ids) async {
    final unique = ids.toSet().toList();
    if (unique.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.transaction(() async {
      for (final id in unique) {
        await db.customStatement(
          '''
          INSERT INTO body_pose_semantics (body_id, version, tags_json, summary, updated_at)
          VALUES (?1, ?2, '[]', NULL, ?3)
          ON CONFLICT(body_id) DO UPDATE SET
            version = CASE WHEN body_pose_semantics.version > 0 THEN body_pose_semantics.version ELSE excluded.version END,
            updated_at = excluded.updated_at
          ''',
          [id, poseSemanticsUnavailableVersion, now],
        );
      }
    });
    db.markTablesUpdated({db.bodies});
  }

  Future<({int upgraded, int skipped, String? error, bool decodedOriginals, bool wasBusy})>
  _submitBatch({
    required MobileApi client,
    required List<int> bodyIds,
    required List<_PendingBodyRow> batchRows,
    required List<bool> fromDisk,
    required List<Uint8List> crops,
    required bool useInMemoryRegen,
    bool Function()? shouldContinue,
  }) async {
    try {
      final res = await client.analyzePoseSemantics(crops: crops);
      if (res.bodies.length != bodyIds.length) {
        return (
          upgraded: 0,
          skipped: 0,
          error:
              'Server returned ${res.bodies.length} bodies for ${bodyIds.length} crops.',
          decodedOriginals: false,
          wasBusy: false,
        );
      }
      final saved = await _saveResults(bodyIds, res);
      return (
        upgraded: saved.upgraded,
        skipped: saved.skipped,
        error: null,
        decodedOriginals: false,
        wasBusy: false,
      );
    } on ApiException catch (e) {
      if (_isPerCropImageError(e)) {
        final isolated = await _submitIsolated(
          client: client,
          bodyIds: bodyIds,
          batchRows: batchRows,
          fromDisk: fromDisk,
          crops: crops,
          useInMemoryRegen: useInMemoryRegen,
          shouldContinue: shouldContinue,
        );
        return (
          upgraded: isolated.upgraded,
          skipped: isolated.skipped,
          error: isolated.error,
          decodedOriginals: isolated.decodedOriginals,
          wasBusy: false,
        );
      }
      final message = e.code == 'model_missing'
          ? 'Florence-2 pose semantics model is not installed on your PC.'
          : e.message;
      return (
        upgraded: 0,
        skipped: 0,
        error: message,
        decodedOriginals: false,
        wasBusy: e.isGpuBusy || e.isResourcePressure,
      );
    } on Object catch (e) {
      return (
        upgraded: 0,
        skipped: 0,
        error: '$e',
        decodedOriginals: false,
        wasBusy: false,
      );
    }
  }

  Future<({int upgraded, int skipped, String? error, bool decodedOriginals})>
  _submitIsolated({
    required MobileApi client,
    required List<int> bodyIds,
    required List<_PendingBodyRow> batchRows,
    required List<bool> fromDisk,
    required List<Uint8List> crops,
    required bool useInMemoryRegen,
    bool Function()? shouldContinue,
  }) async {
    var upgraded = 0;
    var skipped = 0;
    var decodedOriginals = false;
    final badBodyIds = <int>[];
    for (var idx = 0; idx < bodyIds.length; idx++) {
      if (_pauseRequested || !(shouldContinue?.call() ?? true)) break;
      final bid = bodyIds[idx];
      final row = batchRows[idx];
      try {
        final res = await client.analyzePoseSemantics(crops: [crops[idx]]);
        if (res.bodies.length != 1) {
          return (
            upgraded: upgraded,
            skipped: skipped,
            error: 'Server returned ${res.bodies.length} bodies for 1 crop.',
            decodedOriginals: decodedOriginals,
          );
        }
        final saved = await _saveResults([bid], res);
        upgraded += saved.upgraded;
        skipped += saved.skipped;
      } on ApiException catch (e) {
        if (!_isPerCropImageError(e)) {
          final message = e.code == 'model_missing'
              ? 'Florence-2 pose semantics model is not installed on your PC.'
              : e.message;
          return (
            upgraded: upgraded,
            skipped: skipped,
            error: message,
            decodedOriginals: decodedOriginals,
          );
        }
        var recovered = false;
        if (fromDisk[idx] && useInMemoryRegen) {
          final retryIds = <int>[];
          final retryRows = <_PendingBodyRow>[];
          final retryDisk = <bool>[];
          final retryCrops = <Uint8List>[];
          final regen = await _regenerateGroupInMemory(
            missingRows: [row],
            bodyIds: retryIds,
            batchRows: retryRows,
            fromDisk: retryDisk,
            crops: retryCrops,
            shouldContinue: shouldContinue,
          );
          if (regen.decoded) decodedOriginals = true;
          if (retryCrops.isEmpty) {
            final altCrop = await _tryRecoverFromAlternateMedia(row);
            if (altCrop != null && altCrop.isNotEmpty) {
              decodedOriginals = true;
              retryIds.add(row.id);
              retryCrops.add(altCrop);
            }
          }
          if (retryCrops.isNotEmpty) {
            try {
              final retryRes = await client.analyzePoseSemantics(
                crops: retryCrops,
              );
              if (retryRes.bodies.length == 1) {
                final saved = await _saveResults(retryIds, retryRes);
                upgraded += saved.upgraded;
                skipped += saved.skipped;
                recovered = true;
              }
            } on ApiException catch (retryErr) {
              if (!_isPerCropImageError(retryErr)) {
                final message = retryErr.code == 'model_missing'
                    ? 'Florence-2 pose semantics model is not installed on your PC.'
                    : retryErr.message;
                return (
                  upgraded: upgraded,
                  skipped: skipped,
                  error: message,
                  decodedOriginals: decodedOriginals,
                );
              }
            } on Object catch (retryErr) {
              return (
                upgraded: upgraded,
                skipped: skipped,
                error: '$retryErr',
                decodedOriginals: decodedOriginals,
              );
            }
          }
        }
        if (!recovered) {
          badBodyIds.add(bid);
        }
      } on Object catch (e) {
        return (
          upgraded: upgraded,
          skipped: skipped,
          error: '$e',
          decodedOriginals: decodedOriginals,
        );
      }
    }
    if (badBodyIds.isNotEmpty &&
        !_pauseRequested &&
        (shouldContinue?.call() ?? true)) {
      await _markUnavailable(badBodyIds);
      skipped += badBodyIds.toSet().length;
    }
    return (
      upgraded: upgraded,
      skipped: skipped,
      error: null,
      decodedOriginals: decodedOriginals,
    );
  }

  Future<({int upgraded, int skipped})> _saveResults(
    List<int> bodyIds,
    AnalyzePoseSemanticsResponse res,
  ) async {
    var batchUpgraded = 0;
    var batchSkipped = 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    final version = res.modelVersion > 0
        ? res.modelVersion
        : poseSemanticsCurrentVersion;

    await db.transaction(() async {
      for (var idx = 0; idx < bodyIds.length; idx++) {
        final bid = bodyIds[idx];
        final body = res.bodies[idx];
        if (body == null) {
          await db.customStatement(
            '''
            INSERT INTO body_pose_semantics (body_id, version, tags_json, summary, updated_at)
            VALUES (?1, ?2, '[]', NULL, ?3)
            ON CONFLICT(body_id) DO UPDATE SET
              version = CASE WHEN body_pose_semantics.version > 0 THEN body_pose_semantics.version ELSE excluded.version END,
              updated_at = excluded.updated_at
            ''',
            [bid, poseSemanticsUnavailableVersion, now],
          );
          batchSkipped++;
          continue;
        }

        final cleanTags =
            body.tags
                .map((t) => t.trim())
                .where((t) => t.isNotEmpty)
                .toSet()
                .toList()
              ..sort();
        await db.customStatement(
          '''
          INSERT OR REPLACE INTO body_pose_semantics
            (body_id, version, tags_json, summary, updated_at)
          VALUES (?1, ?2, ?3, ?4, ?5)
          ''',
          [bid, version, jsonEncode(cleanTags), body.summary.trim(), now],
        );
        // Replace AI tags without ever touching geometric ('geo') rows.
        await db.customStatement(
          "DELETE FROM body_pose_tags WHERE body_id = ?1 AND source = 'ai'",
          [bid],
        );
        for (final tag in cleanTags) {
          await db.customStatement(
            "INSERT OR IGNORE INTO body_pose_tags (body_id, tag, source) VALUES (?1, ?2, 'ai')",
            [bid, tag],
          );
        }
        batchUpgraded++;
      }
    });
    db.markTablesUpdated({db.bodies});
    return (upgraded: batchUpgraded, skipped: batchSkipped);
  }

  Future<void> _keepAliveStart({
    required int total,
    required int upgraded,
  }) async {
    try {
      await keepAlive?.startWithCancel(
        title: keepAliveTitle,
        text: 'Analyzing poses · $upgraded / $total bodies',
        onCancel: pause,
      );
    } on Object {
      /* non-fatal */
    }
  }

  Future<void> _keepAliveUpdate({
    required int total,
    required int upgraded,
  }) async {
    try {
      await keepAlive?.update('Analyzing poses · $upgraded / $total bodies');
    } on Object {
      /* non-fatal */
    }
  }

  Future<void> _keepAliveStop() async {
    try {
      await keepAlive?.stop();
    } on Object {
      /* non-fatal */
    }
  }

  Future<List<_PendingBodyRow>> _fetchPendingPage({
    required bool hasCursor,
    required int? afterMediaId,
    required int afterBodyId,
  }) async {
    final String cursorClause;
    final List<Variable<Object>> variables;
    if (!hasCursor) {
      cursorClause = '';
      variables = [Variable.withInt(batchSize)];
    } else if (afterMediaId == null) {
      cursorClause =
          'AND ((b.media_id IS NULL AND b.id > ?1) OR b.media_id IS NOT NULL)';
      variables = [Variable.withInt(afterBodyId), Variable.withInt(batchSize)];
    } else {
      cursorClause = 'AND (b.media_id > ?1 OR (b.media_id = ?1 AND b.id > ?2))';
      variables = [
        Variable.withInt(afterMediaId),
        Variable.withInt(afterBodyId),
        Variable.withInt(batchSize),
      ];
    }
    final limitParam = '?${variables.length}';
    final rows = await db
        .customSelect(
          '''
          SELECT b.id, b.media_id, b.crop_path,
                 b.bbox_x, b.bbox_y, b.bbox_w, b.bbox_h, b.timestamp_ms,
                 m.asset_id AS media_asset_id, m.kind AS media_kind,
                 m.width AS media_w, m.height AS media_h
          FROM bodies b
          LEFT JOIN media m ON m.id = b.media_id
          LEFT JOIN body_pose_semantics s ON s.body_id = b.id
          WHERE $_pendingWhere
            $cursorClause
          ORDER BY b.media_id ASC, b.id ASC
          LIMIT $limitParam
          ''',
          variables: variables,
          readsFrom: {db.bodies, db.media},
        )
        .get();
    return rows.map(_PendingBodyRow.fromQueryRow).toList(growable: false);
  }

  void _addCrop(
    List<int> bodyIds,
    List<_PendingBodyRow> batchRows,
    List<bool> fromDisk,
    List<Uint8List> crops,
    _PendingBodyRow row,
    Uint8List bytes, {
    required bool disk,
  }) {
    bodyIds.add(row.id);
    batchRows.add(row);
    fromDisk.add(disk);
    crops.add(bytes);
  }

  Future<Uint8List?> _ensureViaCropCache(String cropPath) async {
    final cache = cropCache?.call();
    if (cache == null) return null;
    try {
      final ensured = await cache.ensure(cropPath);
      if (ensured != null && await ensured.exists()) {
        return await ensured.readAsBytes();
      }
    } on Object {
      return null;
    }
    return null;
  }

  Future<Uint8List?> _loadPhotoBytes(
    MediaLibrary m,
    String assetId, {
    int? width,
    int? height,
  }) async {
    Uint8List? sourceBytes;
    try {
      if (m is PhotoManagerLibrary &&
          width != null &&
          width > 0 &&
          height != null &&
          height > 0) {
        sourceBytes = await m.viewerImageWithDimensions(
          assetId,
          width: width,
          height: height,
          maxSide: maxSide,
        );
      } else {
        sourceBytes = await m.viewerImage(assetId, maxSide: maxSide);
      }
    } on Object {
      sourceBytes = null;
    }
    if (sourceBytes != null && sourceBytes.isNotEmpty) return sourceBytes;
    try {
      sourceBytes = await m.downscaledJpeg(
        assetId,
        width: width ?? 0,
        height: height ?? 0,
        maxSide: maxSide,
      );
    } on Object {
      sourceBytes = null;
    }
    return sourceBytes != null && sourceBytes.isNotEmpty ? sourceBytes : null;
  }

  Future<Uint8List?> _tryRecoverFromAlternateMedia(_PendingBodyRow row) async {
    final cutter = cutBatch ?? cutCrops;
    final alts = await db
        .customSelect(
          '''
          SELECT d.media_id, d.x, d.y, d.w, d.h, d.timestamp_ms,
                 m.asset_id, m.kind, m.width, m.height
          FROM media_detections d
          JOIN media m ON m.id = d.media_id
          WHERE d.kind = 'b' AND d.ref_id = ?1
            AND (?2 IS NULL OR d.media_id != ?2)
          ORDER BY d.id ASC
          LIMIT 4
          ''',
          variables: [Variable.withInt(row.id), Variable<int>(row.mediaId)],
          readsFrom: {db.mediaDetections, db.media},
        )
        .get();
    for (final alt in alts) {
      final assetId = alt.readNullable<String>('asset_id');
      if (assetId == null || assetId.isEmpty) continue;
      final kind = alt.read<String>('kind');
      final box = (
        x: alt.read<double>('x'),
        y: alt.read<double>('y'),
        w: alt.read<double>('w'),
        h: alt.read<double>('h'),
      );
      Uint8List? source;
      if (kind == 'video') {
        final vf = videoFrames;
        if (vf == null) continue;
        try {
          final frames = await vf.frames(
            assetId,
            [alt.readNullable<int>('timestamp_ms') ?? 0],
            maxSide: maxSide,
          );
          if (frames.isNotEmpty) source = frames.first;
        } on Object {
          source = null;
        } finally {
          try {
            await vf.close();
          } on Object {
            /* non-fatal */
          }
        }
      } else {
        final m = media;
        if (m == null) continue;
        source = await _loadPhotoBytes(
          m,
          assetId,
          width: alt.readNullable<int>('width'),
          height: alt.readNullable<int>('height'),
        );
      }
      if (source == null || source.isEmpty) continue;
      try {
        final cutResults = await cutter(source, CropKind.body, [box]);
        if (cutResults.isNotEmpty &&
            cutResults.first != null &&
            cutResults.first!.isNotEmpty) {
          return cutResults.first;
        }
      } on Object {
        continue;
      }
    }
    return null;
  }

  Future<({bool decoded, bool attempted})> _regenerateGroupInMemory({
    required List<_PendingBodyRow> missingRows,
    required List<int> bodyIds,
    required List<_PendingBodyRow> batchRows,
    required List<bool> fromDisk,
    required List<Uint8List> crops,
    bool Function()? shouldContinue,
  }) async {
    final sample = missingRows.first;
    final assetId = sample.mediaAssetId;
    if (assetId == null || assetId.isEmpty) {
      return (decoded: false, attempted: true);
    }

    final cutter = cutBatch ?? cutCrops;
    if (sample.mediaKind == 'video') {
      final vf = videoFrames;
      if (vf == null) return (decoded: false, attempted: false);
      final byTimestamp = <int, List<_PendingBodyRow>>{};
      for (final row in missingRows) {
        (byTimestamp[row.timestampMs ?? 0] ??= []).add(row);
      }
      final uniqueTimestamps = byTimestamp.keys.toList()..sort();
      var decodedAny = false;
      try {
        for (
          var start = 0;
          start < uniqueTimestamps.length;
          start += _videoFrameChunkSize
        ) {
          if (_pauseRequested || !(shouldContinue?.call() ?? true)) break;
          final chunkTs = uniqueTimestamps.sublist(
            start,
            math.min(start + _videoFrameChunkSize, uniqueTimestamps.length),
          );
          final frames = await vf.frames(assetId, chunkTs, maxSide: maxSide);
          for (var t = 0; t < chunkTs.length; t++) {
            if (_pauseRequested || !(shouldContinue?.call() ?? true)) break;
            final frameBytes = t < frames.length ? frames[t] : null;
            if (frameBytes == null || frameBytes.isEmpty) continue;
            decodedAny = true;
            final bodiesAtTs = byTimestamp[chunkTs[t]]!;
            final boxes = [
              for (final r in bodiesAtTs)
                (x: r.bboxX, y: r.bboxY, w: r.bboxW, h: r.bboxH),
            ];
            List<Uint8List?> cutResults;
            try {
              cutResults = await cutter(frameBytes, CropKind.body, boxes);
            } on Object {
              cutResults = const [];
            }
            for (
              var j = 0;
              j < bodiesAtTs.length && j < cutResults.length;
              j++
            ) {
              final crop = cutResults[j];
              if (crop == null || crop.isEmpty) continue;
              _addCrop(
                bodyIds,
                batchRows,
                fromDisk,
                crops,
                bodiesAtTs[j],
                crop,
                disk: false,
              );
            }
          }
          if (yieldInterval > Duration.zero &&
              start + _videoFrameChunkSize < uniqueTimestamps.length) {
            await Future<void>.delayed(yieldInterval);
          }
        }
      } on Object {
        // Non-fatal: unreadable video skips its missing bodies.
      } finally {
        try {
          await vf.close();
        } on Object {
          /* non-fatal */
        }
      }
      return (decoded: decodedAny, attempted: true);
    }

    final m = media;
    if (m == null) return (decoded: false, attempted: false);
    var sourceBytes = await _loadPhotoBytes(
      m,
      assetId,
      width: sample.mediaW,
      height: sample.mediaH,
    );
    if (sourceBytes == null || sourceBytes.isEmpty) {
      return (decoded: false, attempted: true);
    }

    final boxes = [
      for (final r in missingRows)
        (x: r.bboxX, y: r.bboxY, w: r.bboxW, h: r.bboxH),
    ];
    List<Uint8List?> cutResults;
    try {
      cutResults = await cutter(sourceBytes, CropKind.body, boxes);
    } on Object {
      cutResults = const [];
    } finally {
      sourceBytes = null;
    }
    for (var j = 0; j < missingRows.length && j < cutResults.length; j++) {
      final crop = cutResults[j];
      if (crop == null || crop.isEmpty) continue;
      _addCrop(
        bodyIds,
        batchRows,
        fromDisk,
        crops,
        missingRows[j],
        crop,
        disk: false,
      );
    }
    return (decoded: true, attempted: true);
  }
}

class _PendingBodyRow {
  const _PendingBodyRow({
    required this.id,
    required this.mediaId,
    required this.cropPath,
    required this.bboxX,
    required this.bboxY,
    required this.bboxW,
    required this.bboxH,
    required this.timestampMs,
    required this.mediaAssetId,
    required this.mediaKind,
    required this.mediaW,
    required this.mediaH,
  });

  final int id;
  final int? mediaId;
  final String? cropPath;
  final double bboxX;
  final double bboxY;
  final double bboxW;
  final double bboxH;
  final int? timestampMs;
  final String? mediaAssetId;
  final String? mediaKind;
  final int? mediaW;
  final int? mediaH;

  factory _PendingBodyRow.fromQueryRow(QueryRow row) => _PendingBodyRow(
    id: row.read<int>('id'),
    mediaId: row.readNullable<int>('media_id'),
    cropPath: row.readNullable<String>('crop_path'),
    bboxX: row.read<double>('bbox_x'),
    bboxY: row.read<double>('bbox_y'),
    bboxW: row.read<double>('bbox_w'),
    bboxH: row.read<double>('bbox_h'),
    timestampMs: row.readNullable<int>('timestamp_ms'),
    mediaAssetId: row.readNullable<String>('media_asset_id'),
    mediaKind: row.readNullable<String>('media_kind'),
    mediaW: row.readNullable<int>('media_w'),
    mediaH: row.readNullable<int>('media_h'),
  );
}
