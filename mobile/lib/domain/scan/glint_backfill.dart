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
import '../../data/files/file_store.dart';

const glintBatchSize = 64;
const glintModelId = 'glintr100@1';

class GlintBackfillSummary {
  const GlintBackfillSummary({
    required this.total,
    required this.upgraded,
    required this.pending,
  });

  final int total;
  final int upgraded;
  final int pending;

  @override
  bool operator ==(Object other) =>
      other is GlintBackfillSummary &&
      other.total == total &&
      other.upgraded == upgraded &&
      other.pending == pending;

  @override
  int get hashCode => Object.hash(total, upgraded, pending);
}

class GlintBackfillProgress {
  const GlintBackfillProgress({
    this.running = false,
    this.paused = false,
    this.processed = 0,
    this.upgraded = 0,
    this.total = 0,
    this.lastError,
  });

  final bool running;
  final bool paused;
  final int processed;
  final int upgraded;
  final int total;
  final String? lastError;

  double get fraction => total <= 0 ? 0.0 : (upgraded / total).clamp(0.0, 1.0);

  GlintBackfillProgress copyWith({
    bool? running,
    bool? paused,
    int? processed,
    int? upgraded,
    int? total,
    String? lastError,
    bool clearError = false,
  }) {
    return GlintBackfillProgress(
      running: running ?? this.running,
      paused: paused ?? this.paused,
      processed: processed ?? this.processed,
      upgraded: upgraded ?? this.upgraded,
      total: total ?? this.total,
      lastError: clearError ? null : (lastError ?? this.lastError),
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
  });

  final AppDatabase db;
  final FileStore files;
  final MobileApi? Function() api;
  final CropCache? Function()? cropCache;
  final int batchSize;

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

  Stream<int> watchPending() => db
      .customSelect(
        'SELECT COUNT(*) AS n FROM faces WHERE $_eligibleWhere AND glint_embedding IS NULL',
        readsFrom: {db.faces},
      )
      .watchSingle()
      .map((row) => row.read<int>('n'));

  Stream<GlintBackfillSummary> watchSummary() => db
      .customSelect(
        'SELECT COUNT(*) AS total, '
        'COALESCE(SUM(CASE WHEN glint_embedding IS NOT NULL THEN 1 ELSE 0 END), 0) AS upgraded '
        'FROM faces WHERE $_eligibleWhere',
        readsFrom: {db.faces},
      )
      .watchSingle()
      .map((row) {
        final total = row.read<int>('total');
        final upgraded = row.read<int>('upgraded');
        return GlintBackfillSummary(
          total: total,
          upgraded: upgraded,
          pending: math.max(0, total - upgraded),
        );
      });

  Future<GlintBackfillSummary> countSummary() async {
    final row = await db
        .customSelect(
          'SELECT COUNT(*) AS total, '
          'COALESCE(SUM(CASE WHEN glint_embedding IS NOT NULL THEN 1 ELSE 0 END), 0) AS upgraded '
          'FROM faces WHERE $_eligibleWhere',
          readsFrom: {db.faces},
        )
        .getSingle();
    final total = row.read<int>('total');
    final upgraded = row.read<int>('upgraded');
    return GlintBackfillSummary(
      total: total,
      upgraded: upgraded,
      pending: math.max(0, total - upgraded),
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
    final total = initial.total;
    String? lastError;
    _emit(
      GlintBackfillProgress(
        running: true,
        paused: false,
        processed: 0,
        upgraded: upgraded,
        total: total,
      ),
    );

    var afterId = 0;
    try {
      while (!_pauseRequested && (shouldContinue?.call() ?? true)) {
        final activeClient = api();
        if (activeClient == null) {
          lastError = 'Pair and connect your PC to upgrade.';
          break;
        }
        final rows = await db
            .customSelect(
              '''
              SELECT f.id, f.crop_path, f.kps, f.bbox_x, f.bbox_y, f.bbox_w, f.bbox_h,
                     m.width AS media_w, m.height AS media_h
              FROM faces f
              LEFT JOIN media m ON m.id = f.media_id
              WHERE f.kind = 'person' AND f.hidden = 0
                AND f.glint_embedding IS NULL AND f.crop_path IS NOT NULL
                AND f.id > ?1
              ORDER BY f.id ASC
              LIMIT ?2
              ''',
              variables: [Variable.withInt(afterId), Variable.withInt(batchSize)],
              readsFrom: {db.faces, db.media},
            )
            .get();
        if (rows.isEmpty) break;
        afterId = rows.last.read<int>('id');

        final faceIds = <int>[];
        final crops = <Uint8List>[];
        final kpsList = <List<List<double>>?>[];

        for (final row in rows) {
          if (_pauseRequested || !(shouldContinue?.call() ?? true)) break;
          final fid = row.read<int>('id');
          final cropPath = row.readNullable<String>('crop_path');
          if (cropPath == null || cropPath.isEmpty) continue;
          Uint8List? bytes;
          try {
            var file = files.resolve(cropPath);
            if (!await file.exists()) {
              final cache = cropCache?.call();
              if (cache != null) {
                final ensured = await cache.ensure(cropPath);
                if (ensured != null) file = ensured;
              }
            }
            if (await file.exists()) {
              bytes = await file.readAsBytes();
            }
          } on Object {
            bytes = null;
          }
          if (bytes == null || bytes.isEmpty) continue;

          faceIds.add(fid);
          crops.add(bytes);
          kpsList.add(
            mapKpsToCrop(
              kpsJson: row.readNullable<String>('kps'),
              bboxX: row.read<double>('bbox_x'),
              bboxY: row.read<double>('bbox_y'),
              bboxW: row.read<double>('bbox_w'),
              bboxH: row.read<double>('bbox_h'),
              mediaWidth: row.readNullable<int>('media_w'),
              mediaHeight: row.readNullable<int>('media_h'),
            ),
          );
        }

        processed += rows.length;
        if (_pauseRequested || !(shouldContinue?.call() ?? true)) break;
        if (crops.isEmpty) {
          _emit(
            GlintBackfillProgress(
              running: true,
              paused: false,
              processed: processed,
              upgraded: upgraded,
              total: total,
            ),
          );
          continue;
        }

        final FaceEmbeddingsV2Response res;
        try {
          res = await activeClient.analyzeFaceEmbeddingsV2(
            crops: crops,
            kps: kpsList,
          );
        } on ApiException catch (e) {
          lastError = e.code == 'model_missing'
              ? 'GlintR100 model is not installed on your PC.'
              : e.message;
          break;
        } on Object catch (e) {
          lastError = '$e';
          break;
        }

        if (res.embeddings.length != faceIds.length) {
          lastError = 'Server returned ${res.embeddings.length} embeddings for ${faceIds.length} crops.';
          break;
        }

        var batchUpgraded = 0;
        await db.transaction(() async {
          for (var i = 0; i < faceIds.length; i++) {
            final vec = res.embeddings[i];
            if (vec == null) continue;
            await (db.update(db.faces)..where((f) => f.id.equals(faceIds[i])))
                .write(
                  FacesCompanion(
                    glintEmbedding: Value(embeddingToBlob(vec)),
                    glintModelId: Value(res.modelV2Id),
                  ),
                );
            batchUpgraded++;
          }
        });
        upgraded += batchUpgraded;
        _emit(
          GlintBackfillProgress(
            running: true,
            paused: false,
            processed: processed,
            upgraded: upgraded,
            total: total,
          ),
        );
      }
    } finally {
      _running = false;
      _emit(
        GlintBackfillProgress(
          running: false,
          paused: _pauseRequested,
          processed: processed,
          upgraded: upgraded,
          total: total,
          lastError: lastError,
        ),
      );
    }
    return _progress;
  }
}
