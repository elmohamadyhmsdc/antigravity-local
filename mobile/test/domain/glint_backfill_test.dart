import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:antigravity_mobile/data/api/api_exception.dart';
import 'package:antigravity_mobile/data/api/dtos/analyze.dart';
import 'package:antigravity_mobile/data/api/dtos/embedding.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/files/crop_cache.dart';
import 'package:antigravity_mobile/data/files/file_store.dart';
import 'package:antigravity_mobile/data/platform/video_frames.dart';
import 'package:antigravity_mobile/domain/scan/glint_backfill.dart';
import 'package:antigravity_mobile/domain/scan/scan_state.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/seed.dart';

class _RecordingMediaLibrary extends FakeMediaLibrary {
  final viewerCalls = <({String assetId, int maxSide})>[];

  @override
  Future<Uint8List?> viewerImage(String assetId, {int maxSide = 1800}) async {
    viewerCalls.add((assetId: assetId, maxSide: maxSide));
    return super.viewerImage(assetId, maxSide: maxSide);
  }
}

class _FakeVideoFrames implements LocalVideoFrames {
  final calls = <({String assetId, List<int> timesMs, int maxSide})>[];
  int closeCount = 0;

  @override
  Future<VideoProbe?> probe(String assetId) async => null;

  @override
  Future<List<Uint8List?>> frames(
    String assetId,
    List<int> timesMs, {
    int maxSide = 2048,
  }) async {
    calls.add((assetId: assetId, timesMs: List.of(timesMs), maxSide: maxSide));
    return [
      for (final ts in timesMs)
        Uint8List.fromList([0xFF, 0xD8, ts & 0xFF, 0xFF, 0xD9]),
    ];
  }

  @override
  Future<void> close() async {
    closeCount++;
  }
}

class _RecordingKeepAlive implements ScanKeepAlive {
  final events = <String>[];
  final starts = <({String title, String text})>[];
  final updates = <String>[];

  @override
  Future<void> start({required String title, required String text}) async {
    events.add('start');
    starts.add((title: title, text: text));
  }

  @override
  Future<void> update(String text) async {
    events.add('update');
    updates.add(text);
  }

  @override
  Future<void> stop() async {
    events.add('stop');
  }
}

void main() {
  late AppDatabase db;
  late Directory tmp;
  late FileStore files;
  late FakeMobileApi api;
  FakeMobileApi? activeApi;
  late GlintBackfill backfill;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    tmp = Directory.systemTemp.createTempSync('ag_glint_backfill_');
    files = FileStore(Directory('${tmp.path}/crops'));
    api = FakeMobileApi();
    activeApi = api;
    backfill = GlintBackfill(db: db, files: files, api: () => activeApi);
  });

  tearDown(() async {
    await backfill.dispose();
    await db.close();
    tmp.deleteSync(recursive: true);
  });

  test('mapKpsToCrop maps frame-normalized landmarks to 20%-padded crop coordinates', () {
    // 1000x500 image, face bbox [0.2, 0.2, 0.2, 0.4] -> 200x200 px, pad = 40 px
    // crop rect = [160..440, 60..340] -> norm [0.16..0.44, 0.12..0.68], cropW=0.28, cropH=0.56
    final kpsJson = jsonEncode([
      [0.30, 0.40], // exact center of bbox & crop -> (0.5, 0.5)
      [0.37, 0.40],
      [0.30, 0.47],
      [0.23, 0.54],
      [0.37, 0.54],
    ]);
    final mapped = GlintBackfill.mapKpsToCrop(
      kpsJson: kpsJson,
      bboxX: 0.2,
      bboxY: 0.2,
      bboxW: 0.2,
      bboxH: 0.4,
      mediaWidth: 1000,
      mediaHeight: 500,
    );
    expect(mapped, isNotNull);
    expect(mapped!.length, 5);
    expect(mapped[0][0], closeTo(0.5, 1e-4));
    expect(mapped[0][1], closeTo(0.5, 1e-4));

    expect(
      GlintBackfill.mapKpsToCrop(
        kpsJson: 'bad',
        bboxX: 0.2,
        bboxY: 0.2,
        bboxW: 0.2,
        bboxH: 0.2,
      ),
      isNull,
    );
  });

  test('batches up to 64 crops per request, skips missing files, and updates summary', () async {
    final mediaId = await seedMedia(db, width: 1000, height: 1000);
    final kps = jsonEncode([
      [0.15, 0.15],
      [0.25, 0.15],
      [0.20, 0.20],
      [0.16, 0.25],
      [0.24, 0.25],
    ]);

    final faceIds = <int>[];
    for (var i = 0; i < 66; i++) {
      final fid = await seedFace(db, mediaId: mediaId, seed: i + 1);
      final rel = await files.writeFaceCrop(fid, Uint8List.fromList([0xFF, 0xD8, i & 0xFF, 0xFF, 0xD9]));
      await (db.update(db.faces)..where((f) => f.id.equals(fid))).write(
        FacesCompanion(cropPath: Value(rel), kps: Value(kps)),
      );
      faceIds.add(fid);
    }

    // Add one face whose crop file is missing on disk; must not loop or fail the run.
    final missingId = await seedFace(db, mediaId: mediaId, seed: 999);
    await (db.update(db.faces)..where((f) => f.id.equals(missingId))).write(
      const FacesCompanion(cropPath: Value('faces/missing_crop.jpg')),
    );

    final before = await backfill.countSummary();
    expect(before.total, 67);
    expect(before.upgraded, 0);
    expect(before.pending, 67);

    final progress = await backfill.run();
    expect(progress.running, isFalse);
    expect(progress.lastError, isNull);
    expect(progress.upgraded, 66);

    expect(api.glintBatchCalls.length, 2);
    expect(api.glintBatchCalls[0].crops.length, 64);
    expect(api.glintBatchCalls[1].crops.length, 2);
    expect(api.glintBatchCalls[0].kps.first, isNotNull);

    final after = await backfill.countSummary();
    expect(after.upgraded, 66);
    expect(after.pending, 1);

    final row0 = await (db.select(db.faces)..where((f) => f.id.equals(faceIds.first)))
        .getSingle();
    expect(row0.glintModelId, 'glintr100@1');
    expect(embeddingFromBlob(row0.glintEmbedding!).length, 512);
  });

  test('supports pause after batch and resume to finish remaining faces', () async {
    final mediaId = await seedMedia(db);
    final custom = GlintBackfill(db: db, files: files, api: () => activeApi, batchSize: 2);
    addTearDown(custom.dispose);

    for (var i = 0; i < 5; i++) {
      final fid = await seedFace(db, mediaId: mediaId, seed: i + 1);
      final rel = await files.writeFaceCrop(fid, Uint8List.fromList([0xFF, 0xD8, i, 0xFF, 0xD9]));
      await (db.update(db.faces)..where((f) => f.id.equals(fid))).write(
        FacesCompanion(cropPath: Value(rel)),
      );
    }

    api.glintHandler = (crops, kps) {
      custom.pause();
      return FaceEmbeddingsV2Response(
        modelV2Id: 'glintr100@1',
        embeddings: [for (var i = 0; i < crops.length; i++) unitVec(800 + i)],
      );
    };

    final firstRun = await custom.run();
    expect(firstRun.paused, isTrue);
    expect(firstRun.upgraded, 2);
    expect((await custom.countSummary()).pending, 3);

    api.glintHandler = null;
    final secondRun = await custom.run();
    expect(secondRun.paused, isFalse);
    expect(secondRun.upgraded, 5);
    expect((await custom.countSummary()).pending, 0);
  });

  test('stops cleanly with friendly error on 409 model_missing', () async {
    final mediaId = await seedMedia(db);
    final fid = await seedFace(db, mediaId: mediaId, seed: 1);
    final rel = await files.writeFaceCrop(fid, Uint8List.fromList([0xFF, 0xD8, 1, 0xFF, 0xD9]));
    await (db.update(db.faces)..where((f) => f.id.equals(fid))).write(
      FacesCompanion(cropPath: Value(rel)),
    );

    api.glintError = const ApiException(
      code: 'model_missing',
      message: 'Glint missing',
      statusCode: 409,
    );

    final result = await backfill.run();
    expect(result.running, isFalse);
    expect(result.lastError, contains('GlintR100'));
    expect((await backfill.countSummary()).upgraded, 0);
  });

  test(
    'regenerates missing photo crops strictly in memory with single decode and zero disk writes',
    () async {
      final mediaId = await seedMedia(
        db,
        asset: 'photo-1',
        kind: 'photo',
        width: 1000,
        height: 800,
      );
      final faceIds = <int>[];
      for (var i = 0; i < 3; i++) {
        final fid = await seedFace(
          db,
          mediaId: mediaId,
          seed: i + 1,
          x: 0.1 * (i + 1),
          y: 0.2,
          w: 0.15,
          h: 0.2,
        );
        await (db.update(db.faces)..where((f) => f.id.equals(fid))).write(
          FacesCompanion(cropPath: Value('faces/$fid.jpg')),
        );
        faceIds.add(fid);
      }

      final media = _RecordingMediaLibrary();
      media.bytes['photo-1'] = Uint8List.fromList([1, 2, 3, 4]);
      final cutCalls =
          <({
            Uint8List source,
            CropKind kind,
            List<({double x, double y, double w, double h})> boxes,
          })>[];

      final worker = GlintBackfill(
        db: db,
        files: files,
        api: () => activeApi,
        media: media,
        yieldInterval: Duration.zero,
        cutBatch: (source, kind, boxes) async {
          cutCalls.add((source: source, kind: kind, boxes: List.of(boxes)));
          return [
            for (var i = 0; i < boxes.length; i++)
              Uint8List.fromList([0xFF, 0xD8, i + 10, 0xFF, 0xD9]),
          ];
        },
      );
      addTearDown(worker.dispose);

      final result = await worker.run();
      expect(result.lastError, isNull);
      expect(result.upgraded, 3);
      expect(media.viewerCalls.length, 1);
      expect(media.viewerCalls.single.assetId, 'photo-1');
      expect(cutCalls.length, 1);
      expect(cutCalls.single.kind, CropKind.face);
      expect(cutCalls.single.boxes.length, 3);
      expect(media.cacheClears, greaterThanOrEqualTo(1));

      final facesDir = Directory('${tmp.path}/crops/${FileStore.facesFolder}');
      expect(
        facesDir.existsSync() ? facesDir.listSync() : const [],
        isEmpty,
        reason: 'regenerated crops must stay strictly in memory',
      );

      for (final fid in faceIds) {
        final row = await (db.select(db.faces)..where((f) => f.id.equals(fid)))
            .getSingle();
        expect(row.glintEmbedding, isNotNull);
        expect(row.glintModelId, 'glintr100@1');
      }
    },
  );

  test(
    'batches video frame extraction per unique timestamp and closes decoder',
    () async {
      final mediaId = await seedMedia(
        db,
        asset: 'video-1',
        kind: 'video',
        width: 1920,
        height: 1080,
      );
      final faceIds = <int>[];
      for (final ts in [1200, 1200, 4800]) {
        final fid = await seedFace(db, mediaId: mediaId, seed: ts);
        await (db.update(db.faces)..where((f) => f.id.equals(fid))).write(
          FacesCompanion(
            cropPath: Value('faces/$fid.jpg'),
            timestampMs: Value(ts),
          ),
        );
        faceIds.add(fid);
      }

      final vf = _FakeVideoFrames();
      final cutCalls =
          <List<({double x, double y, double w, double h})>>[];
      final worker = GlintBackfill(
        db: db,
        files: files,
        api: () => activeApi,
        videoFrames: vf,
        yieldInterval: Duration.zero,
        cutBatch: (source, kind, boxes) async {
          cutCalls.add(List.of(boxes));
          return [
            for (var i = 0; i < boxes.length; i++)
              Uint8List.fromList([0xFF, 0xD8, i + 20, 0xFF, 0xD9]),
          ];
        },
      );
      addTearDown(worker.dispose);

      final result = await worker.run();
      expect(result.lastError, isNull);
      expect(result.upgraded, 3);
      expect(vf.calls.length, 1);
      expect(vf.calls.single.assetId, 'video-1');
      expect(vf.calls.single.timesMs, [1200, 4800]);
      expect(vf.closeCount, 1);
      expect(cutCalls.length, 2);
      expect(cutCalls[0].length, 2);
      expect(cutCalls[1].length, 1);

      final facesDir = Directory('${tmp.path}/crops/${FileStore.facesFolder}');
      expect(
        facesDir.existsSync() ? facesDir.listSync() : const [],
        isEmpty,
      );
      for (final fid in faceIds) {
        final row = await (db.select(db.faces)..where((f) => f.id.equals(fid)))
            .getSingle();
        expect(row.glintEmbedding, isNotNull);
      }
    },
  );

  test(
    'chunks long video frame extraction to at most 8 timestamps per native call',
    () async {
      final mediaId = await seedMedia(
        db,
        asset: 'long-video',
        kind: 'video',
        width: 1920,
        height: 1080,
      );
      for (var i = 0; i < 11; i++) {
        final ts = (i + 1) * 1000;
        final fid = await seedFace(db, mediaId: mediaId, seed: i + 1);
        await (db.update(db.faces)..where((f) => f.id.equals(fid))).write(
          FacesCompanion(
            cropPath: Value('faces/$fid.jpg'),
            timestampMs: Value(ts),
          ),
        );
      }

      final vf = _FakeVideoFrames();
      final worker = GlintBackfill(
        db: db,
        files: files,
        api: () => activeApi,
        videoFrames: vf,
        yieldInterval: Duration.zero,
        cutBatch: (source, kind, boxes) async => [
          for (var i = 0; i < boxes.length; i++)
            Uint8List.fromList([0xFF, 0xD8, i + 30, 0xFF, 0xD9]),
        ],
      );
      addTearDown(worker.dispose);

      final result = await worker.run();
      expect(result.lastError, isNull);
      expect(result.upgraded, 11);
      expect(vf.calls.length, 2);
      expect(vf.calls[0].timesMs.length, 8);
      expect(vf.calls[1].timesMs.length, 3);
      expect(vf.closeCount, 1);
    },
  );

  test(
    'flushes regenerated batches early via maxRegeneratedPerBatch without skipping rows',
    () async {
      final media = _RecordingMediaLibrary();
      for (var i = 0; i < 5; i++) {
        final asset = 'photo-$i';
        final mid = await seedMedia(db, asset: asset, kind: 'photo');
        final fid = await seedFace(db, mediaId: mid, seed: i + 1);
        await (db.update(db.faces)..where((f) => f.id.equals(fid))).write(
          FacesCompanion(cropPath: Value('faces/$fid.jpg')),
        );
        media.bytes[asset] = Uint8List.fromList([1, 2, i]);
      }

      final worker = GlintBackfill(
        db: db,
        files: files,
        api: () => activeApi,
        media: media,
        batchSize: 64,
        maxRegeneratedPerBatch: 2,
        yieldInterval: Duration.zero,
        cutBatch: (source, kind, boxes) async => [
          for (var i = 0; i < boxes.length; i++)
            Uint8List.fromList([0xFF, 0xD8, i + 1, 0xFF, 0xD9]),
        ],
      );
      addTearDown(worker.dispose);

      final result = await worker.run();
      expect(result.lastError, isNull);
      expect(result.upgraded, 5);
      expect(api.glintBatchCalls.map((c) => c.crops.length).toList(), [2, 2, 1]);
      expect(media.viewerCalls.length, 5);
      final summary = await worker.countSummary();
      expect(summary.upgraded, 5);
      expect(summary.pending, 0);
    },
  );

  test(
    'handles nullable media_id rows with cached and missing crops in keyset cursor pagination',
    () async {
      final cachedNullFace = await seedFace(db, mediaId: null, seed: 1);
      final cachedRel = await files.writeFaceCrop(
        cachedNullFace,
        Uint8List.fromList([0xFF, 0xD8, 1, 0xFF, 0xD9]),
      );
      await (db.update(db.faces)..where((f) => f.id.equals(cachedNullFace)))
          .write(FacesCompanion(cropPath: Value(cachedRel)));

      final missingNullFace = await seedFace(db, mediaId: null, seed: 2);
      await (db.update(db.faces)..where((f) => f.id.equals(missingNullFace)))
          .write(FacesCompanion(cropPath: Value('faces/$missingNullFace.jpg')));

      final mid = await seedMedia(db, asset: 'after-null', kind: 'photo');
      final mediaFace = await seedFace(db, mediaId: mid, seed: 3);
      await (db.update(db.faces)..where((f) => f.id.equals(mediaFace)))
          .write(FacesCompanion(cropPath: Value('faces/$mediaFace.jpg')));

      final media = _RecordingMediaLibrary();
      media.bytes['after-null'] = Uint8List.fromList([1, 2, 3]);

      final worker = GlintBackfill(
        db: db,
        files: files,
        api: () => activeApi,
        media: media,
        batchSize: 1,
        maxRegeneratedPerBatch: 1,
        yieldInterval: Duration.zero,
        cutBatch: (source, kind, boxes) async => [
          for (var i = 0; i < boxes.length; i++)
            Uint8List.fromList([0xFF, 0xD8, i + 5, 0xFF, 0xD9]),
        ],
      );
      addTearDown(worker.dispose);

      final result = await worker.run();
      expect(result.lastError, isNull);
      expect(result.upgraded, 2);
      expect(
        (await (db.select(db.faces)..where((f) => f.id.equals(cachedNullFace)))
                .getSingle())
            .glintEmbedding,
        isNotNull,
      );
      expect(
        (await (db.select(db.faces)..where((f) => f.id.equals(missingNullFace)))
                .getSingle())
            .glintEmbedding,
        isNull,
      );
      expect(
        (await (db.select(db.faces)..where((f) => f.id.equals(mediaFace)))
                .getSingle())
            .glintEmbedding,
        isNotNull,
      );
    },
  );

  test(
    'invokes keepAlive start, update, and stop across normal, paused, and error runs',
    () async {
      final mediaId = await seedMedia(db);
      for (var i = 0; i < 3; i++) {
        final fid = await seedFace(db, mediaId: mediaId, seed: i + 1);
        final rel = await files.writeFaceCrop(
          fid,
          Uint8List.fromList([0xFF, 0xD8, i, 0xFF, 0xD9]),
        );
        await (db.update(db.faces)..where((f) => f.id.equals(fid)))
            .write(FacesCompanion(cropPath: Value(rel)));
      }

      final ka = _RecordingKeepAlive();
      final worker = GlintBackfill(
        db: db,
        files: files,
        api: () => activeApi,
        batchSize: 2,
        keepAlive: ka,
        keepAliveTitle: 'Test Glint',
        yieldInterval: Duration.zero,
      );
      addTearDown(worker.dispose);

      api.glintHandler = (crops, kps) {
        worker.pause();
        return FaceEmbeddingsV2Response(
          modelV2Id: 'glintr100@1',
          embeddings: [for (var i = 0; i < crops.length; i++) unitVec(700 + i)],
        );
      };

      final pausedRun = await worker.run();
      expect(pausedRun.paused, isTrue);
      expect(ka.events, ['start', 'update', 'stop']);
      expect(ka.starts.single.title, 'Test Glint');

      ka.events.clear();
      api.glintHandler = null;
      api.glintError = const ApiException(
        code: 'model_missing',
        message: 'Glint missing',
        statusCode: 409,
      );

      final errRun = await worker.run();
      expect(errRun.lastError, contains('GlintR100'));
      expect(ka.events, ['start', 'stop']);
    },
  );

  test(
    'creates partial covering indexes and uses them in countSummary and pending fetch query plans',
    () async {
      final indexes = (await db
              .customSelect(
                "SELECT name FROM sqlite_master WHERE type = 'index'",
              )
              .get())
          .map((r) => r.read<String>('name'))
          .toSet();
      expect(
        indexes,
        containsAll(['faces_glint_eligible', 'faces_glint_pending']),
      );

      final summaryPlan = (await db
              .customSelect(
                '''
                EXPLAIN QUERY PLAN
                SELECT
                  (SELECT COUNT(*) FROM faces WHERE kind = 'person' AND hidden = 0 AND crop_path IS NOT NULL) AS total,
                  (SELECT COUNT(*) FROM faces WHERE kind = 'person' AND hidden = 0 AND crop_path IS NOT NULL AND glint_embedding IS NULL) AS pending
                ''',
              )
              .get())
          .map((r) => r.read<String>('detail'))
          .join('\n');
      expect(summaryPlan, contains('faces_glint_eligible'));
      expect(summaryPlan, contains('faces_glint_pending'));

      final fetchPlan = (await db
              .customSelect(
                '''
                EXPLAIN QUERY PLAN
                SELECT f.id, f.media_id, f.crop_path, f.kps,
                       f.bbox_x, f.bbox_y, f.bbox_w, f.bbox_h, f.timestamp_ms,
                       m.asset_id AS media_asset_id, m.kind AS media_kind,
                       m.width AS media_w, m.height AS media_h
                FROM faces f
                LEFT JOIN media m ON m.id = f.media_id
                WHERE f.kind = 'person' AND f.hidden = 0
                  AND f.crop_path IS NOT NULL AND f.glint_embedding IS NULL
                ORDER BY f.media_id ASC, f.id ASC
                LIMIT 64
                ''',
              )
              .get())
          .map((r) => r.read<String>('detail'))
          .join('\n');
      expect(fetchPlan, contains('faces_glint_pending'));
    },
  );

  test(
    'marks faces with permanently missing originals as unavailable and resetSkipped retries them',
    () async {
      final mediaId = await seedMedia(db, asset: 'deleted-photo', kind: 'photo');
      final fid = await seedFace(db, mediaId: mediaId, seed: 1);
      await (db.update(db.faces)..where((f) => f.id.equals(fid))).write(
        FacesCompanion(cropPath: Value('faces/$fid.jpg')),
      );

      final media = _RecordingMediaLibrary()..unreadable.add('deleted-photo');
      final worker = GlintBackfill(
        db: db,
        files: files,
        api: () => activeApi,
        media: media,
        yieldInterval: Duration.zero,
        cutBatch: (source, kind, boxes) async => [
          for (var i = 0; i < boxes.length; i++)
            Uint8List.fromList([0xFF, 0xD8, i + 1, 0xFF, 0xD9]),
        ],
      );
      addTearDown(worker.dispose);

      final first = await worker.run();
      expect(first.lastError, isNull);
      expect(first.upgraded, 0);
      expect(first.skipped, 1);

      final afterFirst = await worker.countSummary();
      expect(afterFirst.total, 1);
      expect(afterFirst.upgraded, 0);
      expect(afterFirst.pending, 0);
      expect(afterFirst.skipped, 1);

      final row = await (db.select(db.faces)..where((f) => f.id.equals(fid)))
          .getSingle();
      expect(row.glintEmbedding, isNull);
      expect(row.glintModelId, glintUnavailableModelId);

      // Restoring the file + resetSkipped allows it to upgrade on retry.
      media.unreadable.remove('deleted-photo');
      media.bytes['deleted-photo'] = Uint8List.fromList([1, 2, 3, 4]);
      expect(await worker.resetSkipped(), 1);
      final afterReset = await worker.countSummary();
      expect(afterReset.pending, 1);
      expect(afterReset.skipped, 0);

      final second = await worker.run();
      expect(second.lastError, isNull);
      expect(second.upgraded, 1);
      expect(second.skipped, 0);
      final afterSecond = await worker.countSummary();
      expect(afterSecond.pending, 0);
      expect(afterSecond.skipped, 0);
      expect(afterSecond.upgraded, 1);
    },
  );

  test(
    'falls back to downscaledJpeg when viewerImage returns null and recovers 0-byte disk crops',
    () async {
      final mediaId = await seedMedia(
        db,
        asset: 'fallback-photo',
        kind: 'photo',
        width: 1000,
        height: 800,
      );
      final fid = await seedFace(db, mediaId: mediaId, seed: 2);
      // Write a 0-byte corrupt crop on disk so the worker must regenerate in memory.
      final rel = await files.writeFaceCrop(fid, Uint8List(0));
      await (db.update(db.faces)..where((f) => f.id.equals(fid))).write(
        FacesCompanion(cropPath: Value(rel)),
      );

      // viewerImage returns null (not in media.bytes), downscaledJpeg returns default JPEG.
      final media = _RecordingMediaLibrary();
      final worker = GlintBackfill(
        db: db,
        files: files,
        api: () => activeApi,
        media: media,
        yieldInterval: Duration.zero,
        cutBatch: (source, kind, boxes) async => [
          for (var i = 0; i < boxes.length; i++)
            Uint8List.fromList([0xFF, 0xD8, i + 42, 0xFF, 0xD9]),
        ],
      );
      addTearDown(worker.dispose);

      final res = await worker.run();
      expect(res.lastError, isNull);
      expect(res.upgraded, 1);
      expect(media.reads, contains('fallback-photo'));
      final summary = await worker.countSummary();
      expect(summary.upgraded, 1);
      expect(summary.pending, 0);
      expect(summary.skipped, 0);
    },
  );

  test(
    'recovers missing primary original from an alternate media_detections duplicate copy',
    () async {
      final primaryId = await seedMedia(db, asset: 'primary-gone', kind: 'photo');
      final altId = await seedMedia(db, asset: 'alt-copy', kind: 'photo');
      final kps = jsonEncode([
        [0.15, 0.15],
        [0.25, 0.15],
        [0.20, 0.20],
        [0.16, 0.25],
        [0.24, 0.25],
      ]);
      final fid = await seedFace(db, mediaId: primaryId, seed: 3);
      await (db.update(db.faces)..where((f) => f.id.equals(fid))).write(
        FacesCompanion(cropPath: Value('faces/$fid.jpg'), kps: Value(kps)),
      );
      await db.into(db.mediaDetections).insert(
            MediaDetectionsCompanion.insert(
              mediaId: altId,
              kind: 'f',
              refId: fid,
              x: 0.2,
              y: 0.2,
              w: 0.3,
              h: 0.3,
            ),
          );

      final media = _RecordingMediaLibrary()..unreadable.add('primary-gone');
      media.bytes['alt-copy'] = Uint8List.fromList([9, 8, 7, 6]);
      final worker = GlintBackfill(
        db: db,
        files: files,
        api: () => activeApi,
        media: media,
        yieldInterval: Duration.zero,
        cutBatch: (source, kind, boxes) async => [
          Uint8List.fromList([0xFF, 0xD8, 77, 0xFF, 0xD9]),
        ],
      );
      addTearDown(worker.dispose);

      final res = await worker.run();
      expect(res.lastError, isNull);
      expect(res.upgraded, 1);
      expect(api.glintBatchCalls.length, 1);
      expect(
        api.glintBatchCalls.single.kps.single,
        isNull,
        reason: 'primary frame kps must not be sent for an alternate media crop',
      );
      final summary = await worker.countSummary();
      expect(summary.upgraded, 1);
      expect(summary.pending, 0);
      expect(summary.skipped, 0);
    },
  );

  test(
    'isolates 400 bad_image crops in a multi-crop batch and marks only unrecoverable faces unavailable',
    () async {
      final goodMedia = await seedMedia(db, asset: 'good-photo', kind: 'photo');
      final badMedia = await seedMedia(db, asset: 'bad-photo', kind: 'photo');
      final goodFace = await seedFace(db, mediaId: goodMedia, seed: 10);
      final badFace = await seedFace(db, mediaId: badMedia, seed: 11);

      final goodBytes = Uint8List.fromList([0xFF, 0xD8, 1, 0xFF, 0xD9]);
      final badBytes = Uint8List.fromList([0x00, 0x01, 0x02, 0x03]);
      final goodRel = await files.writeFaceCrop(goodFace, goodBytes);
      final badRel = await files.writeFaceCrop(badFace, badBytes);
      await (db.update(db.faces)..where((f) => f.id.equals(goodFace))).write(
        FacesCompanion(cropPath: Value(goodRel)),
      );
      await (db.update(db.faces)..where((f) => f.id.equals(badFace))).write(
        FacesCompanion(cropPath: Value(badRel)),
      );

      final media = _RecordingMediaLibrary()..unreadable.add('bad-photo');
      api.glintHandler = (crops, kps) {
        for (final c in crops) {
          if (c.length >= 2 && c[0] == 0x00) {
            throw const ApiException(
              code: 'bad_image',
              message: 'Corrupt crop',
              statusCode: 400,
            );
          }
        }
        return FaceEmbeddingsV2Response(
          modelV2Id: 'glintr100@1',
          embeddings: [for (var i = 0; i < crops.length; i++) unitVec(900 + i)],
        );
      };

      final worker = GlintBackfill(
        db: db,
        files: files,
        api: () => activeApi,
        media: media,
        yieldInterval: Duration.zero,
      );
      addTearDown(worker.dispose);

      final res = await worker.run();
      expect(res.lastError, isNull);
      expect(res.upgraded, 1);
      expect(res.skipped, 1);

      final summary = await worker.countSummary();
      expect(summary.upgraded, 1);
      expect(summary.pending, 0);
      expect(summary.skipped, 1);

      final badRow = await (db.select(db.faces)
            ..where((f) => f.id.equals(badFace)))
          .getSingle();
      expect(badRow.glintEmbedding, isNull);
      expect(badRow.glintModelId, glintUnavailableModelId);
    },
  );

  test(
    'marks a face unavailable when the server returns a null embedding for it',
    () async {
      final mediaId = await seedMedia(db, asset: 'null-emb-photo', kind: 'photo');
      final fid = await seedFace(db, mediaId: mediaId, seed: 20);
      final rel = await files.writeFaceCrop(
        fid,
        Uint8List.fromList([0xFF, 0xD8, 9, 0xFF, 0xD9]),
      );
      await (db.update(db.faces)..where((f) => f.id.equals(fid))).write(
        FacesCompanion(cropPath: Value(rel)),
      );

      api.glintHandler = (crops, kps) => const FaceEmbeddingsV2Response(
            modelV2Id: 'glintr100@1',
            embeddings: [null],
          );

      final res = await backfill.run();
      expect(res.lastError, isNull);
      expect(res.upgraded, 0);
      expect(res.skipped, 1);
      final summary = await backfill.countSummary();
      expect(summary.pending, 0);
      expect(summary.skipped, 1);
    },
  );
}
