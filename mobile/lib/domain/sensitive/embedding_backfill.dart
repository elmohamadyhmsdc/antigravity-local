import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:drift/drift.dart';

import '../../data/api/api_exception.dart';
import '../../data/api/dtos/analyze.dart';
import '../../data/api/dtos/embedding.dart';
import '../../data/api/mobile_api.dart';
import '../../data/db/app_database.dart';
import '../../data/files/crop_cache.dart';
import '../../data/files/crop_cutter.dart';
import '../../data/files/file_store.dart';
import '../../data/media/media_library.dart';
import '../../data/repositories/sensitive_store.dart';
import '../scan/scan_state.dart';
import 'sensitive_policy.dart';

/// Bump when the PC's embedding model or morphology changes (`body_embeddings.MODEL_VERSION`).
const bodyEmbeddingModelVersion = 1;

/// Persisted marker on `media.sensitive_version` / `media.body_embedding_version`
/// when a photo's original asset is permanently missing or unreadable.
const bodyUpgradeUnavailableVersion = -1;

/// Settings key. Absent / anything but 'false' = on; the user can switch it off.
const embeddingBackfillKey = 'body_embeddings_backfill_enabled';

/// NudeNet labels that make a patch (the PC's `body_embeddings.CHEST_LABELS | LOWER_LABELS`) and the score the
/// PC ignores below.
const _patchLabels = [
  'FEMALE_BREAST_EXPOSED',
  'MALE_BREAST_EXPOSED',
  'BELLY_EXPOSED',
  'BUTTOCKS_EXPOSED',
  'FEMALE_GENITALIA_EXPOSED',
  'MALE_GENITALIA_EXPOSED',
  'ANUS_EXPOSED',
];
const _patchLabelSet = {
  'FEMALE_BREAST_EXPOSED',
  'MALE_BREAST_EXPOSED',
  'BELLY_EXPOSED',
  'BUTTOCKS_EXPOSED',
  'FEMALE_GENITALIA_EXPOSED',
  'MALE_GENITALIA_EXPOSED',
  'ANUS_EXPOSED',
};
const _patchMinScore = 0.5;

class BodyBackfillSummary {
  const BodyBackfillSummary({
    required this.total,
    required this.upgraded,
    required this.pending,
    this.skipped = 0,
  });

  final int total;
  final int upgraded;
  final int pending;
  final int skipped;

  double get fraction =>
      total == 0 ? 1.0 : ((upgraded + skipped) / total).clamp(0.0, 1.0);
}

class BodyBackfillProgress {
  const BodyBackfillProgress({
    this.running = false,
    this.paused = false,
    this.total = 0,
    this.upgraded = 0,
    this.skipped = 0,
    this.processed = 0,
    this.syntheticBodiesCreated = 0,
    this.lastError,
    this.wasBusy = false,
  });

  final bool running;
  final bool paused;
  final int total;
  final int upgraded;
  final int skipped;
  final int processed;
  final int syntheticBodiesCreated;
  final String? lastError;
  final bool wasBusy;

  int get pending => (total - upgraded - skipped).clamp(0, total);
}

/// Roadmap 7.5 for photos scanned before Phase 8: asks the PC for the chest / lower-body embeddings and
/// morphology of the bodies that have exposed regions (`/v1/analyze/sensitive` with `embeddings`), one photo
/// at a time, in the background. Also synthesizes a `partial` body box for close-up exposed-body photos
/// where YOLO found no full body so they can still be matched to verified people.
class EmbeddingBackfill {
  EmbeddingBackfill({
    required this.db,
    required this.media,
    required this.api,
    this.maxSide = 2560,
    this.files,
    this.keepAlive,
    this.keepAliveTitle = 'Upgrading body fingerprints',
    Future<(int, int)?> Function(Uint8List)? decodeDimensions,
    DateTime Function()? clock,
  }) : _decodeDimensions = decodeDimensions ?? _defaultDecodeDimensions,
       _store = SensitiveStore(db),
       _clock = clock ?? DateTime.now;

  final AppDatabase db;
  final MediaLibrary media;
  final MobileApi? Function() api;
  final int maxSide;
  final FileStore? files;
  final ScanKeepAlive? keepAlive;
  final String keepAliveTitle;
  final Future<(int, int)?> Function(Uint8List) _decodeDimensions;
  final SensitiveStore _store;
  final DateTime Function() _clock;

  bool _running = false;
  bool _pauseRequested = false;
  BodyBackfillProgress _progress = const BodyBackfillProgress();
  final _progressController =
      StreamController<BodyBackfillProgress>.broadcast();

  bool get isRunning => _running;
  BodyBackfillProgress get progress => _progress;
  Stream<BodyBackfillProgress> get progressStream => _progressController.stream;

  void pause() {
    _pauseRequested = true;
  }

  void dispose() {
    _progressController.close();
  }

  void _emit(BodyBackfillProgress p) {
    _progress = p;
    if (!_progressController.isClosed) _progressController.add(p);
  }

  static Future<(int, int)?> _defaultDecodeDimensions(Uint8List bytes) async {
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final size = (frame.image.width, frame.image.height);
      frame.image.dispose();
      codec.dispose();
      return size;
    } catch (_) {
      return null;
    }
  }

  Future<bool> get enabled async =>
      await db.setting(embeddingBackfillKey) != 'false';

  Future<void> setEnabled(bool on) =>
      db.putSetting(embeddingBackfillKey, on ? 'true' : 'false');

  /// Photos still to check (after sensitive_version >= 1).
  Future<int> pending() async =>
      (await db
              .customSelect(
                "SELECT COUNT(*) AS n FROM media WHERE kind = 'photo' AND scan_status = 'done' "
                'AND sensitive_version >= 1 AND body_embedding_version >= 0 AND body_embedding_version < ?',
                variables: [Variable.withInt(bodyEmbeddingModelVersion)],
                readsFrom: {db.media},
              )
              .getSingle())
          .read<int>('n');

  static const _summarySql = '''
          SELECT
            (SELECT COUNT(*) FROM media WHERE kind = 'photo' AND scan_status = 'done' AND ai_origin IS NULL) AS total,
            (SELECT COUNT(*) FROM media WHERE kind = 'photo' AND scan_status = 'done' AND ai_origin IS NULL
               AND sensitive_version >= 0 AND body_embedding_version >= 0
               AND (sensitive_version < ?1 OR body_embedding_version < ?2)) AS pending,
            (SELECT COUNT(*) FROM media WHERE kind = 'photo' AND scan_status = 'done' AND ai_origin IS NULL
               AND (sensitive_version < 0 OR body_embedding_version < 0)) AS skipped
          ''';

  static BodyBackfillSummary _summaryFromRow(QueryRow row) {
    final total = row.read<int>('total');
    final pending = row.read<int>('pending');
    final skipped = row.read<int>('skipped');
    return BodyBackfillSummary(
      total: total,
      upgraded: (total - pending - skipped).clamp(0, total),
      pending: pending,
      skipped: skipped,
    );
  }

  /// Full library body-fingerprint upgrade counts (includes photos with sensitive_version == 0).
  Future<BodyBackfillSummary> countUpgradeSummary() async {
    final row = await db
        .customSelect(
          _summarySql,
          variables: [
            Variable.withInt(sensitiveModelVersion),
            Variable.withInt(bodyEmbeddingModelVersion),
          ],
          readsFrom: {db.media},
        )
        .getSingle();
    return _summaryFromRow(row);
  }

  Stream<BodyBackfillSummary> watchUpgradeSummary() {
    return db
        .customSelect(
          _summarySql,
          variables: [
            Variable.withInt(sensitiveModelVersion),
            Variable.withInt(bodyEmbeddingModelVersion),
          ],
          readsFrom: {db.media},
        )
        .watchSingle()
        .map(_summaryFromRow);
  }

  /// Clears permanent-skip markers so previously unreadable photos can be retried.
  Future<int> resetSkipped() => db.customUpdate(
    'UPDATE media SET '
    'sensitive_version = CASE WHEN sensitive_version < 0 THEN 0 ELSE sensitive_version END, '
    'body_embedding_version = CASE WHEN body_embedding_version < 0 THEN 0 ELSE body_embedding_version END '
    'WHERE sensitive_version < 0 OR body_embedding_version < 0',
    updates: {db.media},
    updateKind: UpdateKind.update,
  );

  static bool _isPerPhotoImageError(ApiException e) =>
      e.code == 'bad_image' ||
      e.code == 'too_large' ||
      e.code == 'bad_request' ||
      e.statusCode == 400 ||
      e.statusCode == 413;

  Future<void> _markUnavailable(MediaRow row) =>
      (db.update(db.media)..where((m) => m.id.equals(row.id))).write(
        MediaCompanion(
          sensitiveVersion: row.sensitiveVersion < sensitiveModelVersion
              ? const Value(bodyUpgradeUnavailableVersion)
              : const Value.absent(),
          bodyEmbeddingVersion:
              row.bodyEmbeddingVersion < bodyEmbeddingModelVersion
              ? const Value(bodyUpgradeUnavailableVersion)
              : const Value.absent(),
        ),
      );

  Future<int> run({
    bool Function()? shouldContinue,
    void Function(int done)? onProgress,
    int? limit,
  }) async {
    if (_running || !await enabled) return 0;
    _running = true;
    _pauseRequested = false;
    var done = 0;
    final skipped = <int>{};
    try {
      while ((limit == null || done < limit) &&
          !_pauseRequested &&
          (shouldContinue?.call() ?? true)) {
        final client = api();
        if (client == null) break;
        final next =
            await (db.select(db.media)
                  ..where(
                    (m) =>
                        m.kind.equals('photo') &
                        m.scanStatus.equals('done') &
                        m.sensitiveVersion.isBiggerOrEqualValue(1) &
                        m.bodyEmbeddingVersion.isBiggerOrEqualValue(0) &
                        m.bodyEmbeddingVersion.isSmallerThanValue(
                          bodyEmbeddingModelVersion,
                        ) &
                        m.id.isNotIn(skipped),
                  )
                  ..orderBy([(m) => OrderingTerm.asc(m.id)])
                  ..limit(1))
                .getSingleOrNull();
        if (next == null) break;
        try {
          final res = await _one(client, next, includeRegions: false);
          if (res.ok) {
            done++;
            onProgress?.call(done);
          } else if (res.unrecoverable) {
            await _markUnavailable(next);
          } else {
            skipped.add(next.id);
          }
        } on ApiException catch (e) {
          if (e.code == 'model_missing' ||
              e.code == 'gpu_busy' ||
              e.retryable) {
            break;
          }
          if (_isPerPhotoImageError(e)) {
            await _markUnavailable(next);
          } else {
            break;
          }
        } catch (_) {
          skipped.add(next.id);
        }
      }
    } finally {
      _running = false;
    }
    return done;
  }

  /// User-initiated full Body & Exposed Fingerprint upgrade (Settings card): handles BOTH
  /// `sensitive_version == 0` and `body_embedding_version == 0` in one pass, synthesizes partial
  /// bodies for close-up exposed shots, supports Pause/Resume, and keeps a Foreground Service alive.
  Future<BodyBackfillProgress> runFullUpgrade({
    bool Function()? shouldContinue,
    int? limit,
  }) async {
    if (_running) return _progress;
    _running = true;
    _pauseRequested = false;
    var processed = 0;
    var syntheticCreated = 0;
    String? lastError;
    var wasBusy = false;
    final skipped = <int>{};
    var summary = await countUpgradeSummary();
    _emit(
      BodyBackfillProgress(
        running: true,
        paused: false,
        total: summary.total,
        upgraded: summary.upgraded,
        skipped: summary.skipped,
        processed: 0,
        syntheticBodiesCreated: 0,
      ),
    );
    try {
      await keepAlive?.startWithCancel(
        title: keepAliveTitle,
        text: 'Upgrading bodies · ${summary.upgraded} / ${summary.total} photos',
        onCancel: pause,
      );
    } catch (_) {
      // Foreground keep-alive is best-effort.
    }
    try {
      while ((limit == null || processed < limit) &&
          !_pauseRequested &&
          (shouldContinue?.call() ?? true)) {
        final client = api();
        if (client == null) {
          lastError = 'PC server is not connected.';
          break;
        }
        final next =
            await (db.select(db.media)
                  ..where(
                    (m) =>
                        m.kind.equals('photo') &
                        m.scanStatus.equals('done') &
                        m.aiOrigin.isNull() &
                        m.sensitiveVersion.isBiggerOrEqualValue(0) &
                        m.bodyEmbeddingVersion.isBiggerOrEqualValue(0) &
                        (m.sensitiveVersion.isSmallerThanValue(
                              sensitiveModelVersion,
                            ) |
                            m.bodyEmbeddingVersion.isSmallerThanValue(
                              bodyEmbeddingModelVersion,
                            )) &
                        m.id.isNotIn(skipped),
                  )
                  ..orderBy([(m) => OrderingTerm.asc(m.id)])
                  ..limit(1))
                .getSingleOrNull();
        if (next == null) break;
        try {
          final res = await _one(client, next, includeRegions: true);
          if (res.ok) {
            processed++;
            if (res.syntheticCreated) syntheticCreated++;
            if (processed % 5 == 0 || processed == 1) {
              summary = await countUpgradeSummary();
              _emit(
                BodyBackfillProgress(
                  running: true,
                  paused: false,
                  total: summary.total,
                  upgraded: summary.upgraded,
                  skipped: summary.skipped,
                  processed: processed,
                  syntheticBodiesCreated: syntheticCreated,
                ),
              );
              try {
                await keepAlive?.update(
                  'Upgrading bodies · ${summary.upgraded} / ${summary.total} photos',
                );
              } catch (_) {}
            }
          } else if (res.unrecoverable) {
            await _markUnavailable(next);
          } else {
            skipped.add(next.id);
          }
        } on ApiException catch (e) {
          if (e.code == 'model_missing') {
            lastError =
                'Body embedding model (NudeNet / DINOv2) is not installed on the PC.';
            break;
          }
          if (e.code == 'gpu_busy' || e.isResourcePressure || e.retryable) {
            lastError = e.message;
            wasBusy = e.isGpuBusy || e.isResourcePressure;
            break;
          }
          if (_isPerPhotoImageError(e)) {
            await _markUnavailable(next);
          } else {
            lastError = e.message;
            break;
          }
        } catch (e) {
          lastError = '$e';
          skipped.add(next.id);
        }
      }
    } finally {
      _running = false;
      try {
        await keepAlive?.stop();
      } catch (_) {}
      summary = await countUpgradeSummary();
      _emit(
        BodyBackfillProgress(
          running: false,
          paused: _pauseRequested,
          total: summary.total,
          upgraded: summary.upgraded,
          skipped: summary.skipped,
          processed: processed,
          syntheticBodiesCreated: syntheticCreated,
          lastError: lastError,
          wasBusy: wasBusy,
        ),
      );
    }
    return _progress;
  }

  Future<void> _mark(int mediaId) =>
      (db.update(db.media)..where((m) => m.id.equals(mediaId))).write(
        const MediaCompanion(
          bodyEmbeddingVersion: Value(bodyEmbeddingModelVersion),
        ),
      );

  Future<({bool ok, bool syntheticCreated, bool unrecoverable})> _one(
    MobileApi client,
    MediaRow row, {
    required bool includeRegions,
  }) async {
    final needsRegions =
        includeRegions && row.sensitiveVersion < sensitiveModelVersion;
    if (!needsRegions) {
      final patchWorthy =
          (await db
                  .customSelect(
                    'SELECT COUNT(*) AS n FROM sensitive_regions WHERE media_id = ? AND score >= ? '
                    'AND label IN (${_patchLabels.map((_) => '?').join(',')})',
                    variables: [
                      Variable.withInt(row.id),
                      Variable.withReal(_patchMinScore),
                      for (final l in _patchLabels) Variable.withString(l),
                    ],
                    readsFrom: {db.sensitiveRegions},
                  )
                  .getSingle())
              .read<int>('n');
      if (patchWorthy == 0) {
        await _mark(row.id); // nothing to embed: no request, no GPU
        return (ok: true, syntheticCreated: false, unrecoverable: false);
      }
    }
    var bytes = await media.downscaledJpeg(
      row.assetId,
      width: row.width ?? 0,
      height: row.height ?? 0,
      maxSide: maxSide,
    );
    if (bytes == null || bytes.isEmpty) {
      bytes = await media.viewerImage(row.assetId, maxSide: maxSide);
    }
    if (bytes == null || bytes.isEmpty) {
      return (ok: false, syntheticCreated: false, unrecoverable: true);
    }
    final dims = await _decodeDimensions(bytes);
    if (dims == null || dims.$1 <= 0 || dims.$2 <= 0) {
      return (ok: false, syntheticCreated: false, unrecoverable: true);
    }
    final (w, h) = dims;
    final bodies =
        await (db.select(db.bodies)
              ..where(
                (b) =>
                    // people AND drawn characters: both get the same vectors
                    b.mediaId.equals(row.id) & b.frameNumber.isNull(),
              )
              ..orderBy([(b) => OrderingTerm.asc(b.id)])
              ..limit(64))
            .get();

    // Case 1: photo already has bodies -> embed them directly (and store regions if needed).
    if (bodies.isNotEmpty) {
      final response = await client.analyzeSensitive(bytes, [
        for (final b in bodies)
          SensitiveBodyTargetDto(
            bbox: BBox(
              x: b.bboxX * w,
              y: b.bboxY * h,
              w: b.bboxW * w,
              h: b.bboxH * h,
            ),
            kpts: _pixelKpts(b.kpts, w, h),
          ),
      ], embeddings: true);
      final results = response.bodies;
      if (results == null || results.length != bodies.length) {
        return (ok: false, syntheticCreated: false, unrecoverable: false);
      }
      if (needsRegions) {
        await _store.replaceRegions(
          row.id,
          response.regions,
          imageW: w,
          imageH: h,
          bodyIds: {for (var i = 0; i < bodies.length; i++) i: bodies[i].id},
          modelVersion: response.modelVersion < sensitiveModelVersion
              ? sensitiveModelVersion
              : response.modelVersion,
        );
      }
      await db.transaction(() async {
        for (var i = 0; i < bodies.length; i++) {
          final r = results[i];
          if (r.chestEmbedding == null &&
              r.buttocksEmbedding == null &&
              r.morphology == null) {
            continue;
          }
          await db.customUpdate(
            'UPDATE bodies SET chest_embedding = COALESCE(?, chest_embedding), '
            'buttocks_embedding = COALESCE(?, buttocks_embedding), morphology = COALESCE(?, morphology) WHERE id = ?',
            variables: [
              Variable<Uint8List>(
                r.chestEmbedding == null
                    ? null
                    : embeddingToBlob(r.chestEmbedding!),
              ),
              Variable<Uint8List>(
                r.buttocksEmbedding == null
                    ? null
                    : embeddingToBlob(r.buttocksEmbedding!),
              ),
              Variable<String>(
                r.morphology == null ? null : jsonEncode(r.morphology),
              ),
              Variable.withInt(bodies[i].id),
            ],
            updates: {db.bodies},
          );
        }
        await _mark(row.id);
      });
      return (ok: true, syntheticCreated: false, unrecoverable: false);
    }

    // Case 2: close-up / partial photo with NO YOLO body rows.
    // First ensure we have sensitive regions, then synthesize one partial body box if exposed regions exist.
    if (needsRegions) {
      final regResponse = await client.analyzeSensitive(bytes, const []);
      await _store.replaceRegions(
        row.id,
        regResponse.regions,
        imageW: w,
        imageH: h,
        bodyIds: const {},
        modelVersion: regResponse.modelVersion < sensitiveModelVersion
            ? sensitiveModelVersion
            : regResponse.modelVersion,
      );
    }

    final regionRows =
        await (db.select(db.sensitiveRegions)..where(
              (r) =>
                  r.mediaId.equals(row.id) &
                  r.score.isBiggerOrEqualValue(_patchMinScore),
            ))
            .get();
    final eligible = [
      for (final r in regionRows)
        if (_patchLabelSet.contains(r.label)) r,
    ];
    if (eligible.isEmpty) {
      await _mark(row.id);
      return (ok: true, syntheticCreated: false, unrecoverable: false);
    }

    final synth = _syntheticNormalizedBox(eligible, pad: 0.20);
    if (synth == null) {
      await _mark(row.id);
      return (ok: true, syntheticCreated: false, unrecoverable: false);
    }
    final target = SensitiveBodyTargetDto(
      bbox: BBox(
        x: synth.x * w,
        y: synth.y * h,
        w: synth.w * w,
        h: synth.h * h,
      ),
    );
    final response = await client.analyzeSensitive(bytes, [
      target,
    ], embeddings: true);
    final results = response.bodies;
    if (results == null || results.length != 1) {
      return (ok: false, syntheticCreated: false, unrecoverable: false);
    }
    final r = results.first;
    if (r.chestEmbedding == null &&
        r.buttocksEmbedding == null &&
        r.morphology == null) {
      await _mark(row.id);
      return (ok: true, syntheticCreated: false, unrecoverable: false);
    }

    Uint8List? cropBytes;
    if (files != null) {
      try {
        cropBytes = await cutCrop(bytes, CropKind.body, (
          x: synth.x,
          y: synth.y,
          w: synth.w,
          h: synth.h,
        ));
      } catch (_) {
        cropBytes = null;
      }
    }

    var createdBodyId = 0;
    await db.transaction(() async {
      createdBodyId = await db
          .into(db.bodies)
          .insert(
            BodiesCompanion.insert(
              mediaId: Value(row.id),
              bboxX: synth.x,
              bboxY: synth.y,
              bboxW: synth.w,
              bboxH: synth.h,
              score: synth.score,
              extent: const Value('partial'),
              chestEmbedding: Value(
                r.chestEmbedding == null
                    ? null
                    : embeddingToBlob(r.chestEmbedding!),
              ),
              buttocksEmbedding: Value(
                r.buttocksEmbedding == null
                    ? null
                    : embeddingToBlob(r.buttocksEmbedding!),
              ),
              morphology: Value(
                r.morphology == null ? null : jsonEncode(r.morphology),
              ),
              createdAt: _clock().millisecondsSinceEpoch,
            ),
          );
      await db.customUpdate(
        'UPDATE sensitive_regions SET body_id = ? WHERE media_id = ? AND body_id IS NULL',
        variables: [Variable.withInt(createdBodyId), Variable.withInt(row.id)],
        updates: {db.sensitiveRegions},
      );
      await _mark(row.id);
    });
    if (files != null && cropBytes != null && createdBodyId > 0) {
      try {
        final cropPath = await files!.writeBodyCrop(createdBodyId, cropBytes);
        await (db.update(db.bodies)..where((b) => b.id.equals(createdBodyId)))
            .write(BodiesCompanion(cropPath: Value(cropPath)));
      } catch (_) {}
    }
    return (ok: true, syntheticCreated: true, unrecoverable: false);
  }

  static ({double x, double y, double w, double h, double score})?
  _syntheticNormalizedBox(
    List<SensitiveRegionRow> regions, {
    double pad = 0.20,
  }) {
    if (regions.isEmpty) return null;
    var minX = 1.0, minY = 1.0, maxX = 0.0, maxY = 0.0, maxScore = 0.0;
    for (final r in regions) {
      minX = math.min(minX, r.x);
      minY = math.min(minY, r.y);
      maxX = math.max(maxX, r.x + r.w);
      maxY = math.max(maxY, r.y + r.h);
      if (r.score > maxScore) maxScore = r.score;
    }
    final bw = maxX - minX;
    final bh = maxY - minY;
    if (bw <= 1e-4 || bh <= 1e-4) return null;
    final px = bw * pad;
    final py = bh * pad;
    final x1 = (minX - px).clamp(0.0, 1.0);
    final y1 = (minY - py).clamp(0.0, 1.0);
    final x2 = (maxX + px).clamp(0.0, 1.0);
    final y2 = (maxY + py).clamp(0.0, 1.0);
    if (x2 - x1 <= 1e-4 || y2 - y1 <= 1e-4) return null;
    return (x: x1, y: y1, w: x2 - x1, h: y2 - y1, score: maxScore);
  }

  static List<List<double>>? _pixelKpts(String? json, int w, int h) {
    if (json == null) return null;
    try {
      final raw = jsonDecode(json) as List<dynamic>;
      if (raw.length != 17) return null;
      return [
        for (final p in raw)
          [
            (p[0] as num).toDouble() * w,
            (p[1] as num).toDouble() * h,
            (p[2] as num).toDouble(),
          ],
      ];
    } catch (_) {
      return null;
    }
  }
}
