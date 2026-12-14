import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

import '../../data/api/api_exception.dart';
import '../../data/api/dtos/analyze.dart';
import '../../data/api/dtos/embedding.dart';
import '../../data/api/mobile_api.dart';
import '../../data/db/app_database.dart';
import '../../data/files/crop_cache.dart';
import '../../data/files/crop_cutter.dart';
import '../../data/files/file_store.dart';
import '../../data/media/media_library.dart';
import '../../data/platform/video_frames.dart';
import 'scan_state.dart';

typedef BatchCropCutter = Future<List<Uint8List?>> Function(
  Uint8List source,
  CropKind kind,
  List<({double x, double y, double w, double h})> boxes,
);

const glintBatchSize = 64;
const glintModelId = 'glintr100@1';
const glintUnavailableModelId = 'unavailable';
const _videoFrameChunkSize = 8;

class GlintBackfillSummary {
  const GlintBackfillSummary({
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
      other is GlintBackfillSummary &&
      other.total == total &&
      other.upgraded == upgraded &&
      other.pending == pending &&
      other.skipped == skipped;

  @override
  int get hashCode => Object.hash(total, upgraded, pending, skipped);
}

class GlintBackfillProgress {
  const GlintBackfillProgress({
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

  GlintBackfillProgress copyWith({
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
    return GlintBackfillProgress(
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

/// Fast batched backfill worker that upgrades existing `buffalo_l@1` face crops
/// with `glintr100@1` embeddings via `POST /v1/analyze/face_embeddings_v2`.
class GlintBackfill {
  GlintBackfill({
    required this.db,
    required this.files,
    required this.api,
    this.cropCache,
    this.batchSize = glintBatchSize,
    this.media,
    this.videoFrames,
    BatchCropCutter? cutBatch,
    this.keepAlive,
    this.keepAliveTitle = 'Upgrading face accuracy',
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

  final _controller = StreamController<GlintBackfillProgress>.broadcast();
  GlintBackfillProgress _progress = const GlintBackfillProgress();
  bool _running = false;
  bool _pauseRequested = false;

  GlintBackfillProgress get progress => _progress;
  Stream<GlintBackfillProgress> get stream => _controller.stream;
  bool get isRunning => _running;

  void _emit(GlintBackfillProgress next) {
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
      "kind = 'person' AND hidden = 0 AND crop_path IS NOT NULL";

  static const _pendingWhere =
      "$_eligibleWhere AND glint_embedding IS NULL AND (glint_model_id IS NULL OR glint_model_id != '$glintUnavailableModelId')";

  static const _skippedWhere =
      "$_eligibleWhere AND glint_embedding IS NULL AND glint_model_id = '$glintUnavailableModelId'";

  static const _summarySql =
      'SELECT '
      '(SELECT COUNT(*) FROM faces WHERE $_eligibleWhere) AS total, '
      '(SELECT COUNT(*) FROM faces WHERE $_pendingWhere) AS pending, '
      '(SELECT COUNT(*) FROM faces WHERE $_skippedWhere) AS skipped';

  Stream<int> watchPending() => db
      .customSelect(
        'SELECT COUNT(*) AS n FROM faces WHERE $_pendingWhere',
        readsFrom: {db.faces},
      )
      .watchSingle()
      .map((row) => row.read<int>('n'));

  Stream<GlintBackfillSummary> watchSummary() => db
      .customSelect(_summarySql, readsFrom: {db.faces})
      .watchSingle()
      .map(_summaryFromRow);

  Future<GlintBackfillSummary> countSummary() async {
    final row = await db
        .customSelect(_summarySql, readsFrom: {db.faces})
        .getSingle();
    return _summaryFromRow(row);
  }

  /// Clears the permanent-skip marker so faces whose originals were previously
  /// missing or unreadable can be retried on the next [run].
  Future<int> resetSkipped() => db.customUpdate(
    "UPDATE faces SET glint_model_id = NULL "
    "WHERE glint_embedding IS NULL AND glint_model_id = '$glintUnavailableModelId'",
    updates: {db.faces},
    updateKind: UpdateKind.update,
  );

  static GlintBackfillSummary _summaryFromRow(QueryRow row) {
    final total = row.read<int>('total');
    final pending = row.read<int>('pending');
    final skipped = row.read<int>('skipped');
    return GlintBackfillSummary(
      total: total,
      upgraded: math.max(0, total - pending - skipped),
      pending: pending,
      skipped: skipped,
    );
  }

  /// Maps full-frame normalized 5-point landmarks (`faces.kps`) into normalized
  /// `[0, 1]` coordinates relative to the saved 20%-padded face crop.
  @visibleForTesting
  static List<List<double>>? mapKpsToCrop({
    required String? kpsJson,
    required double bboxX,
    required double bboxY,
    required double bboxW,
    required double bboxH,
    int? mediaWidth,
    int? mediaHeight,
  }) {
    if (kpsJson == null || kpsJson.isEmpty) return null;
    if (bboxW <= 0 || bboxH <= 0) return null;
    List<dynamic> raw;
    try {
      final decoded = jsonDecode(kpsJson);
      if (decoded is! List || decoded.length != 5) return null;
      raw = decoded;
    } catch (_) {
      return null;
    }

    final double padX;
    final double padY;
    if (mediaWidth != null &&
        mediaWidth > 0 &&
        mediaHeight != null &&
        mediaHeight > 0) {
      final padPx =
          math.max(bboxW * mediaWidth, bboxH * mediaHeight) * 0.2;
      padX = padPx / mediaWidth;
      padY = padPx / mediaHeight;
    } else {
      final pad = math.max(bboxW, bboxH) * 0.2;
      padX = pad;
      padY = pad;
    }

    final left = (bboxX - padX).clamp(0.0, 1.0);
    final top = (bboxY - padY).clamp(0.0, 1.0);
    final right = (bboxX + bboxW + padX).clamp(0.0, 1.0);
    final bottom = (bboxY + bboxH + padY).clamp(0.0, 1.0);
    final cropW = right - left;
    final cropH = bottom - top;
    if (cropW <= 1e-6 || cropH <= 1e-6) return null;

    final out = <List<double>>[];
    for (final pt in raw) {
      if (pt is! List || pt.length != 2 || pt[0] is! num || pt[1] is! num) {
        return null;
      }
      final x = (pt[0] as num).toDouble();
      final y = (pt[1] as num).toDouble();
      if (!x.isFinite || !y.isFinite) return null;
      final lx = (x - left) / cropW;
      final ly = (y - top) / cropH;
      if (!lx.isFinite || !ly.isFinite || lx < -0.25 || lx > 1.25 || ly < -0.25 || ly > 1.25) {
        return null;
      }
      out.add([lx, ly]);
    }
    return out;
  }

  Future<GlintBackfillProgress> run({
    bool Function()? shouldContinue,
  }) async {
    if (_running) return _progress;
    final client = api();
    final initial = await countSummary();
    if (client == null) {
      _emit(
        GlintBackfillProgress(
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
      GlintBackfillProgress(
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
    var afterFaceId = 0;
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
          afterFaceId: afterFaceId,
        );
        if (rows.isEmpty) break;

        final faceIds = <int>[];
        final batchRows = <_PendingFaceRow>[];
        final fromDisk = <bool>[];
        final crops = <Uint8List>[];
        final kpsList = <List<List<double>>?>[];
        final unrecoverableIds = <int>[];

        var i = 0;
        var rowsConsumed = 0;
        var regeneratedInBatch = 0;
        _PendingFaceRow? lastProcessedRow;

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

          final missingRows = <_PendingFaceRow>[];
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
              _addCrop(
                faceIds,
                batchRows,
                fromDisk,
                crops,
                kpsList,
                row,
                bytes,
                disk: true,
              );
            } else if (useInMemoryRegen) {
              missingRows.add(row);
            } else {
              final ensuredBytes = await _ensureViaCropCache(cropPath);
              if (ensuredBytes != null && ensuredBytes.isNotEmpty) {
                _addCrop(
                  faceIds,
                  batchRows,
                  fromDisk,
                  crops,
                  kpsList,
                  row,
                  ensuredBytes,
                  disk: true,
                );
              }
            }
          }

          if (_pauseRequested || !(shouldContinue?.call() ?? true)) break;

          if (missingRows.isNotEmpty) {
            regeneratedInBatch += missingRows.length;
            final beforeCount = faceIds.length;
            final regen = await _regenerateGroupInMemory(
              missingRows: missingRows,
              faceIds: faceIds,
              batchRows: batchRows,
              fromDisk: fromDisk,
              crops: crops,
              kpsList: kpsList,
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
                for (var k = beforeCount; k < faceIds.length; k++) faceIds[k],
              };
              for (final row in missingRows) {
                if (recovered.contains(row.id)) continue;
                if (_pauseRequested || !(shouldContinue?.call() ?? true)) break;
                final altCrop = await _tryRecoverFromAlternateMedia(row);
                if (altCrop != null && altCrop.isNotEmpty) {
                  decodedAnyOriginals = true;
                  faceIds.add(row.id);
                  batchRows.add(row);
                  fromDisk.add(false);
                  crops.add(altCrop);
                  // Landmarks in `faces.kps` belong to the primary media frame.
                  kpsList.add(null);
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
        afterFaceId = lastProcessedRow.id;
        processed += rowsConsumed;

        if (unrecoverableIds.isNotEmpty) {
          await _markUnavailable(unrecoverableIds);
          skipped += unrecoverableIds.toSet().length;
        }

        if (crops.isEmpty) {
          _emit(
            GlintBackfillProgress(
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
          faceIds: faceIds,
          batchRows: batchRows,
          fromDisk: fromDisk,
          crops: crops,
          kpsList: kpsList,
          useInMemoryRegen: useInMemoryRegen,
          shouldContinue: shouldContinue,
        );
        if (batchResult.decodedOriginals) {
          decodedAnyOriginals = true;
        }
        upgraded += batchResult.upgraded;
        if (batchResult.error != null) {
          lastError = batchResult.error;
          wasBusy = batchResult.wasBusy;
          break;
        }
        _emit(
          GlintBackfillProgress(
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
        GlintBackfillProgress(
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
    await db.transaction(() async {
      for (final id in unique) {
        await (db.update(db.faces)
              ..where((f) => f.id.equals(id) & f.glintEmbedding.isNull()))
            .write(
              const FacesCompanion(
                glintModelId: Value(glintUnavailableModelId),
              ),
            );
      }
    });
  }

  Future<({int upgraded, String? error, bool decodedOriginals, bool wasBusy})>
  _submitBatch({
    required MobileApi client,
    required List<int> faceIds,
    required List<_PendingFaceRow> batchRows,
    required List<bool> fromDisk,
    required List<Uint8List> crops,
    required List<List<List<double>>?> kpsList,
    required bool useInMemoryRegen,
    bool Function()? shouldContinue,
  }) async {
    try {
      final res = await client.analyzeFaceEmbeddingsV2(
        crops: crops,
        kps: kpsList,
      );
      if (res.embeddings.length != faceIds.length) {
        return (
          upgraded: 0,
          error:
              'Server returned ${res.embeddings.length} embeddings for ${faceIds.length} crops.',
          decodedOriginals: false,
          wasBusy: false,
        );
      }
      final batchUpgraded = await _saveEmbeddings(faceIds, res);
      return (
        upgraded: batchUpgraded,
        error: null,
        decodedOriginals: false,
        wasBusy: false,
      );
    } on ApiException catch (e) {
      if (_isPerCropImageError(e)) {
        final isolated = await _submitIsolated(
          client: client,
          faceIds: faceIds,
          batchRows: batchRows,
          fromDisk: fromDisk,
          crops: crops,
          kpsList: kpsList,
          useInMemoryRegen: useInMemoryRegen,
          shouldContinue: shouldContinue,
        );
        return (
          upgraded: isolated.upgraded,
          error: isolated.error,
          decodedOriginals: isolated.decodedOriginals,
          wasBusy: false,
        );
      }
      final message = e.code == 'model_missing'
          ? 'GlintR100 model is not installed on your PC.'
          : e.message;
      return (
        upgraded: 0,
        error: message,
        decodedOriginals: false,
        wasBusy: e.isGpuBusy || e.isResourcePressure,
      );
    } on Object catch (e) {
      return (upgraded: 0, error: '$e', decodedOriginals: false, wasBusy: false);
    }
  }

  Future<({int upgraded, String? error, bool decodedOriginals})>
  _submitIsolated({
    required MobileApi client,
    required List<int> faceIds,
    required List<_PendingFaceRow> batchRows,
    required List<bool> fromDisk,
    required List<Uint8List> crops,
    required List<List<List<double>>?> kpsList,
    required bool useInMemoryRegen,
    bool Function()? shouldContinue,
  }) async {
    var upgraded = 0;
    var decodedOriginals = false;
    final badFaceIds = <int>[];
    for (var idx = 0; idx < faceIds.length; idx++) {
      if (_pauseRequested || !(shouldContinue?.call() ?? true)) break;
      final fid = faceIds[idx];
      final row = batchRows[idx];
      try {
        final res = await client.analyzeFaceEmbeddingsV2(
          crops: [crops[idx]],
          kps: [kpsList[idx]],
        );
        if (res.embeddings.length != 1) {
          return (
            upgraded: upgraded,
            error:
                'Server returned ${res.embeddings.length} embeddings for 1 crops.',
            decodedOriginals: decodedOriginals,
          );
        }
        upgraded += await _saveEmbeddings([fid], res);
      } on ApiException catch (e) {
        if (!_isPerCropImageError(e)) {
          final message = e.code == 'model_missing'
              ? 'GlintR100 model is not installed on your PC.'
              : e.message;
          return (
            upgraded: upgraded,
            error: message,
            decodedOriginals: decodedOriginals,
          );
        }
        var recovered = false;
        if (fromDisk[idx] && useInMemoryRegen) {
          final retryIds = <int>[];
          final retryRows = <_PendingFaceRow>[];
          final retryDisk = <bool>[];
          final retryCrops = <Uint8List>[];
          final retryKps = <List<List<double>>?>[];
          final regen = await _regenerateGroupInMemory(
            missingRows: [row],
            faceIds: retryIds,
            batchRows: retryRows,
            fromDisk: retryDisk,
            crops: retryCrops,
            kpsList: retryKps,
            shouldContinue: shouldContinue,
          );
          if (regen.decoded) decodedOriginals = true;
          if (retryCrops.isEmpty) {
            final altCrop = await _tryRecoverFromAlternateMedia(row);
            if (altCrop != null && altCrop.isNotEmpty) {
              decodedOriginals = true;
              retryIds.add(row.id);
              retryCrops.add(altCrop);
              retryKps.add(null);
            }
          }
          if (retryCrops.isNotEmpty) {
            try {
              final retryRes = await client.analyzeFaceEmbeddingsV2(
                crops: retryCrops,
                kps: retryKps,
              );
              if (retryRes.embeddings.length == 1) {
                upgraded += await _saveEmbeddings(retryIds, retryRes);
                recovered = true;
              }
            } on ApiException catch (retryErr) {
              if (!_isPerCropImageError(retryErr)) {
                final message = retryErr.code == 'model_missing'
                    ? 'GlintR100 model is not installed on your PC.'
                    : retryErr.message;
                return (
                  upgraded: upgraded,
                  error: message,
                  decodedOriginals: decodedOriginals,
                );
              }
            } on Object catch (retryErr) {
              return (
                upgraded: upgraded,
                error: '$retryErr',
                decodedOriginals: decodedOriginals,
              );
            }
          }
        }
        if (!recovered) {
          badFaceIds.add(fid);
        }
      } on Object catch (e) {
        return (
          upgraded: upgraded,
          error: '$e',
          decodedOriginals: decodedOriginals,
        );
      }
    }
    if (badFaceIds.isNotEmpty &&
        !_pauseRequested &&
        (shouldContinue?.call() ?? true)) {
      await _markUnavailable(badFaceIds);
    }
    return (
      upgraded: upgraded,
      error: null,
      decodedOriginals: decodedOriginals,
    );
  }

  Future<int> _saveEmbeddings(
    List<int> faceIds,
    FaceEmbeddingsV2Response res,
  ) async {
    var batchUpgraded = 0;
    await db.transaction(() async {
      for (var idx = 0; idx < faceIds.length; idx++) {
        final vec = res.embeddings[idx];
        if (vec == null) {
          await (db.update(db.faces)
                ..where(
                  (f) => f.id.equals(faceIds[idx]) & f.glintEmbedding.isNull(),
                ))
              .write(
                const FacesCompanion(
                  glintModelId: Value(glintUnavailableModelId),
                ),
              );
          continue;
        }
        await (db.update(db.faces)..where((f) => f.id.equals(faceIds[idx])))
            .write(
              FacesCompanion(
                glintEmbedding: Value(embeddingToBlob(vec)),
                glintModelId: Value(res.modelV2Id),
              ),
            );
        batchUpgraded++;
      }
    });
    return batchUpgraded;
  }

  Future<void> _keepAliveStart({
    required int total,
    required int upgraded,
  }) async {
    try {
      await keepAlive?.startWithCancel(
        title: keepAliveTitle,
        text: 'Upgrading faces · $upgraded / $total',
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
      await keepAlive?.update('Upgrading faces · $upgraded / $total');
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

  Future<List<_PendingFaceRow>> _fetchPendingPage({
    required bool hasCursor,
    required int? afterMediaId,
    required int afterFaceId,
  }) async {
    final String cursorClause;
    final List<Variable<Object>> variables;
    if (!hasCursor) {
      cursorClause = '';
      variables = [Variable.withInt(batchSize)];
    } else if (afterMediaId == null) {
      cursorClause =
          'AND ((f.media_id IS NULL AND f.id > ?1) OR f.media_id IS NOT NULL)';
      variables = [Variable.withInt(afterFaceId), Variable.withInt(batchSize)];
    } else {
      cursorClause = 'AND (f.media_id > ?1 OR (f.media_id = ?1 AND f.id > ?2))';
      variables = [
        Variable.withInt(afterMediaId),
        Variable.withInt(afterFaceId),
        Variable.withInt(batchSize),
      ];
    }
    final limitParam = '?${variables.length}';
    final rows = await db
        .customSelect(
          '''
          SELECT f.id, f.media_id, f.crop_path, f.kps,
                 f.bbox_x, f.bbox_y, f.bbox_w, f.bbox_h, f.timestamp_ms,
                 m.asset_id AS media_asset_id, m.kind AS media_kind,
                 m.width AS media_w, m.height AS media_h
          FROM faces f
          LEFT JOIN media m ON m.id = f.media_id
          WHERE f.kind = 'person' AND f.hidden = 0
            AND f.crop_path IS NOT NULL AND f.glint_embedding IS NULL
            AND (f.glint_model_id IS NULL OR f.glint_model_id != '$glintUnavailableModelId')
            $cursorClause
          ORDER BY f.media_id ASC, f.id ASC
          LIMIT $limitParam
          ''',
          variables: variables,
          readsFrom: {db.faces, db.media},
        )
        .get();
    return rows.map(_PendingFaceRow.fromQueryRow).toList(growable: false);
  }

  void _addCrop(
    List<int> faceIds,
    List<_PendingFaceRow> batchRows,
    List<bool> fromDisk,
    List<Uint8List> crops,
    List<List<List<double>>?> kpsList,
    _PendingFaceRow row,
    Uint8List bytes, {
    required bool disk,
  }) {
    faceIds.add(row.id);
    batchRows.add(row);
    fromDisk.add(disk);
    crops.add(bytes);
    kpsList.add(
      mapKpsToCrop(
        kpsJson: row.kpsJson,
        bboxX: row.bboxX,
        bboxY: row.bboxY,
        bboxW: row.bboxW,
        bboxH: row.bboxH,
        mediaWidth: row.mediaW,
        mediaHeight: row.mediaH,
      ),
    );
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

  Future<Uint8List?> _tryRecoverFromAlternateMedia(_PendingFaceRow row) async {
    final cutter = cutBatch ?? cutCrops;
    final alts = await db
        .customSelect(
          '''
          SELECT d.media_id, d.x, d.y, d.w, d.h, d.timestamp_ms,
                 m.asset_id, m.kind, m.width, m.height
          FROM media_detections d
          JOIN media m ON m.id = d.media_id
          WHERE d.kind = 'f' AND d.ref_id = ?1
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
        final cutResults = await cutter(source, CropKind.face, [box]);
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
    required List<_PendingFaceRow> missingRows,
    required List<int> faceIds,
    required List<_PendingFaceRow> batchRows,
    required List<bool> fromDisk,
    required List<Uint8List> crops,
    required List<List<List<double>>?> kpsList,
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
      final byTimestamp = <int, List<_PendingFaceRow>>{};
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
            final facesAtTs = byTimestamp[chunkTs[t]]!;
            final boxes = [
              for (final r in facesAtTs)
                (x: r.bboxX, y: r.bboxY, w: r.bboxW, h: r.bboxH),
            ];
            List<Uint8List?> cutResults;
            try {
              cutResults = await cutter(frameBytes, CropKind.face, boxes);
            } on Object {
              cutResults = const [];
            }
            for (
              var j = 0;
              j < facesAtTs.length && j < cutResults.length;
              j++
            ) {
              final crop = cutResults[j];
              if (crop == null || crop.isEmpty) continue;
              _addCrop(
                faceIds,
                batchRows,
                fromDisk,
                crops,
                kpsList,
                facesAtTs[j],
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
        // Non-fatal: unreadable video skips its missing faces.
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
      cutResults = await cutter(sourceBytes, CropKind.face, boxes);
    } on Object {
      cutResults = const [];
    } finally {
      sourceBytes = null;
    }
    for (var j = 0; j < missingRows.length && j < cutResults.length; j++) {
      final crop = cutResults[j];
      if (crop == null || crop.isEmpty) continue;
      _addCrop(
        faceIds,
        batchRows,
        fromDisk,
        crops,
        kpsList,
        missingRows[j],
        crop,
        disk: false,
      );
    }
    return (decoded: true, attempted: true);
  }
}

class _PendingFaceRow {
  const _PendingFaceRow({
    required this.id,
    required this.mediaId,
    required this.cropPath,
    required this.kpsJson,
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

  factory _PendingFaceRow.fromQueryRow(QueryRow row) => _PendingFaceRow(
    id: row.read<int>('id'),
    mediaId: row.readNullable<int>('media_id'),
    cropPath: row.readNullable<String>('crop_path'),
    kpsJson: row.readNullable<String>('kps'),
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

  final int id;
  final int? mediaId;
  final String? cropPath;
  final String? kpsJson;
  final double bboxX;
  final double bboxY;
  final double bboxW;
  final double bboxH;
  final int? timestampMs;
  final String? mediaAssetId;
  final String? mediaKind;
  final int? mediaW;
  final int? mediaH;
}
