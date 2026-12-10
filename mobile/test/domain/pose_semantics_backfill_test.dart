import 'dart:io';
import 'dart:typed_data';

import 'package:antigravity_mobile/data/api/api_exception.dart';
import 'package:antigravity_mobile/data/api/dtos/analyze.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/files/crop_cache.dart' show CropKind;
import 'package:antigravity_mobile/data/files/file_store.dart';
import 'package:antigravity_mobile/data/platform/video_frames.dart';
import 'package:antigravity_mobile/domain/pose/pose_semantics_backfill.dart';
import 'package:antigravity_mobile/domain/scan/scan_state.dart';
import 'package:drift/drift.dart' show Value, Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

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

void main() {
  late AppDatabase db;
  late Directory tempDir;
  late FileStore files;
  late FakeMobileApi api;
  late _RecordingKeepAlive keepAlive;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    tempDir = await Directory.systemTemp.createTemp('pose_sem_test_');
    files = FileStore(tempDir);
    api = FakeMobileApi();
    keepAlive = _RecordingKeepAlive();
  });

  tearDown(() async {
    await db.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<int> insertMedia(
    String assetId, {
    String kind = 'photo',
    int width = 800,
    int height = 1000,
  }) => db
      .into(db.media)
      .insert(
        MediaCompanion.insert(
          assetId: assetId,
          kind: kind,
          width: Value(width),
          height: Value(height),
        ),
      );

  Future<int> insertBody({
    required int mediaId,
    required String cropPath,
    bool hidden = false,
    bool writeFile = true,
    List<int>? fileBytes,
    int? timestampMs,
    List<String> geoTags = const ['standing'],
  }) async {
    final id = await db
        .into(db.bodies)
        .insert(
          BodiesCompanion.insert(
            mediaId: Value(mediaId),
            bboxX: 0.2,
            bboxY: 0.1,
            bboxW: 0.4,
            bboxH: 0.7,
            score: 0.9,
            cropPath: Value(cropPath),
            createdAt: 1,
            timestampMs: Value(timestampMs),
            hidden: Value(hidden),
          ),
        );
    for (final tag in geoTags) {
      await db.customStatement(
        "INSERT OR IGNORE INTO body_pose_tags (body_id, tag, source) VALUES (?1, ?2, 'geo')",
        [id, tag],
      );
    }
    if (writeFile) {
      final f = files.resolve(cropPath);
      await f.parent.create(recursive: true);
      await f.writeAsBytes(
        fileBytes ?? <int>[0xFF, 0xD8, id & 0xFF, 0xFF, 0xD9],
      );
    }
    return id;
  }

  Future<List<({String tag, String source})>> readTags(int bodyId) async {
    final actual = await db
        .customSelect(
          'SELECT tag, source FROM body_pose_tags WHERE body_id = ?1 ORDER BY source, tag',
          variables: [Variable.withInt(bodyId)],
        )
        .get();
    return [
      for (final r in actual)
        (tag: r.read<String>('tag'), source: r.read<String>('source')),
    ];
  }

  test(
    'batches eligible crops, writes semantics and AI tags, preserves geo rows, and runs KeepAlive',
    () async {
      final m1 = await insertMedia('m1');
      final m2 = await insertMedia('m2');
      final b1 = await insertBody(
        mediaId: m1,
        cropPath: 'crops/bodies/b1.jpg',
        geoTags: ['standing', 'facing_camera'],
      );
      final b2 = await insertBody(
        mediaId: m2,
        cropPath: 'crops/bodies/b2.jpg',
        geoTags: ['sitting'],
      );
      final bHidden = await insertBody(
        mediaId: m2,
        cropPath: 'crops/bodies/bh.jpg',
        hidden: true,
      );

      api.poseSemanticsHandler = (crops) => AnalyzePoseSemanticsResponse(
        modelVersion: 1,
        bodies: [
          for (var i = 0; i < crops.length; i++)
            PoseSemanticsBodyDto(
              tags: i == 0
                  ? const ['on_bed', 'ai_kneeling']
                  : const ['on_couch', 'ai_looking_back'],
              summary: i == 0 ? 'Kneeling on a bed' : 'Sitting on a couch',
            ),
        ],
      );

      final backfill = PoseSemanticsBackfill(
        db: db,
        files: files,
        api: () => api,
        keepAlive: keepAlive,
        yieldInterval: Duration.zero,
      );

      final before = await backfill.countSummary();
      expect(before.total, 2);
      expect(before.pending, 2);
      expect(before.upgraded, 0);

      final progress = await backfill.run();
      expect(progress.running, isFalse);
      expect(progress.paused, isFalse);
      expect(progress.lastError, isNull);
      expect(progress.upgraded, 2);
      expect(progress.skipped, 0);
      expect(api.poseSemanticsBatchCalls.length, 1);
      expect(api.poseSemanticsBatchCalls.single.length, 2);

      // KeepAlive lifecycle executed cleanly
      expect(keepAlive.events.first, 'start');
      expect(keepAlive.events.last, 'stop');

      // Geometric tags preserved; AI tags added
      final tags1 = await readTags(b1);
      expect(
        tags1,
        unorderedEquals([
          (tag: 'standing', source: 'geo'),
          (tag: 'facing_camera', source: 'geo'),
          (tag: 'on_bed', source: 'ai'),
          (tag: 'ai_kneeling', source: 'ai'),
        ]),
      );
      final tags2 = await readTags(b2);
      expect(
        tags2,
        unorderedEquals([
          (tag: 'sitting', source: 'geo'),
          (tag: 'on_couch', source: 'ai'),
          (tag: 'ai_looking_back', source: 'ai'),
        ]),
      );

      // Hidden body excluded
      final semHidden = await db
          .customSelect(
            'SELECT version FROM body_pose_semantics WHERE body_id = $bHidden',
          )
          .get();
      expect(semHidden, isEmpty);

      final after = await backfill.countSummary();
      expect(after.pending, 0);
      expect(after.upgraded, 2);
    },
  );

  test(
    'isolates per-crop 400 errors and null answers with version = -1 and supports resetSkipped',
    () async {
      final m = await insertMedia('m_bad');
      final bGood = await insertBody(
        mediaId: m,
        cropPath: 'crops/bodies/good.jpg',
        fileBytes: [1, 2, 3],
      );
      final bBad400 = await insertBody(
        mediaId: m,
        cropPath: 'crops/bodies/bad400.jpg',
        fileBytes: [9, 9, 9],
      );
      final bNull = await insertBody(
        mediaId: m,
        cropPath: 'crops/bodies/null_crop.jpg',
        fileBytes: [4, 5, 6],
      );
      final bMissing = await insertBody(
        mediaId: m,
        cropPath: 'crops/bodies/missing.jpg',
        writeFile: false,
      );

      var failCorrupt = true;
      api.poseSemanticsHandler = (crops) {
        if (failCorrupt &&
            crops.any((c) => c.length == 3 && c[0] == 9 && c[1] == 9)) {
          throw const ApiException(
            statusCode: 400,
            code: 'bad_image',
            message: 'Corrupt crop',
          );
        }
        return AnalyzePoseSemanticsResponse(
          modelVersion: 1,
          bodies: [
            for (final c in crops)
              c[0] == 4
                  ? null
                  : const PoseSemanticsBodyDto(
                      tags: ['outdoors'],
                      summary: 'Standing outdoors',
                    ),
          ],
        );
      };

      final backfill = PoseSemanticsBackfill(
        db: db,
        files: files,
        api: () => api,
        yieldInterval: Duration.zero,
      );

      final p1 = await backfill.run();
      expect(p1.lastError, isNull);
      expect(p1.upgraded, 1);
      expect(p1.skipped, 3);

      final sum1 = await backfill.countSummary();
      expect(sum1.pending, 0);
      expect(sum1.upgraded, 1);
      expect(sum1.skipped, 3);

      // Verify skipped rows got version = -1 and valid row got version = 1
      final rows = await db
          .customSelect(
            'SELECT body_id, version FROM body_pose_semantics ORDER BY body_id',
          )
          .get();
      final byId = {
        for (final r in rows) r.read<int>('body_id'): r.read<int>('version'),
      };
      expect(byId[bGood], 1);
      expect(byId[bBad400], poseSemanticsUnavailableVersion);
      expect(byId[bNull], poseSemanticsUnavailableVersion);
      expect(byId[bMissing], poseSemanticsUnavailableVersion);

      // Retrying skipped after crop becomes valid / server accepts
      failCorrupt = false;
      final missingFile = files.resolve('crops/bodies/missing.jpg');
      await missingFile.parent.create(recursive: true);
      await missingFile.writeAsBytes([7, 7, 7]);
      final badNullFile = files.resolve('crops/bodies/null_crop.jpg');
      await badNullFile.writeAsBytes([8, 8, 8]);

      final reset = await backfill.resetSkipped();
      expect(reset, 3);
      final p2 = await backfill.run();
      expect(p2.upgraded, 4);
      expect(p2.skipped, 0);
    },
  );

  test(
    'regenerates missing crops in memory from photos and videos without writing to disk',
    () async {
      final mPhoto = await insertMedia('asset_p');
      final mVideo = await insertMedia('asset_v', kind: 'video');
      await insertBody(
        mediaId: mPhoto,
        cropPath: 'crops/bodies/p_missing.jpg',
        writeFile: false,
      );
      await insertBody(
        mediaId: mVideo,
        cropPath: 'crops/bodies/v_missing.jpg',
        writeFile: false,
        timestampMs: 1200,
      );

      final media = FakeMediaLibrary()
        ..bytes['asset_p'] = Uint8List.fromList([0xFF, 0xD8, 10, 0xFF, 0xD9]);
      final videoFrames = _FakeVideoFrames();

      final cutKinds = <CropKind>[];
      final backfill = PoseSemanticsBackfill(
        db: db,
        files: files,
        api: () => api,
        media: media,
        videoFrames: videoFrames,
        cutBatch: (source, kind, boxes) async {
          cutKinds.add(kind);
          return [
            for (var i = 0; i < boxes.length; i++)
              Uint8List.fromList([0xFF, 0xD8, 42 + i, 0xFF, 0xD9]),
          ];
        },
        yieldInterval: Duration.zero,
      );

      final p = await backfill.run();
      expect(p.lastError, isNull);
      expect(p.upgraded, 2);
      expect(p.skipped, 0);
      expect(cutKinds, everyElement(CropKind.body));
      expect(videoFrames.calls.length, 1);
      expect(videoFrames.closeCount, greaterThanOrEqualTo(1));
      // Zero disk bloat
      expect(await files.resolve('crops/bodies/p_missing.jpg').exists(), isFalse);
      expect(await files.resolve('crops/bodies/v_missing.jpg').exists(), isFalse);
    },
  );

  test(
    'supports pause mid-run and handles disconnected PC or model_missing cleanly',
    () async {
      final m = await insertMedia('m_pause');
      for (var i = 0; i < 4; i++) {
        await insertBody(mediaId: m, cropPath: 'crops/bodies/p$i.jpg');
      }

      // Disconnected PC leaves pending untouched (no skips)
      final offline = PoseSemanticsBackfill(
        db: db,
        files: files,
        api: () => null,
        yieldInterval: Duration.zero,
      );
      final offRes = await offline.run();
      expect(offRes.lastError, isNotNull);
      expect((await offline.countSummary()).pending, 4);

      // Pause after first 2-item batch
      late PoseSemanticsBackfill bf;
      var pauseNext = true;
      api.poseSemanticsHandler = (crops) {
        if (pauseNext) {
          pauseNext = false;
          bf.pause();
        }
        return AnalyzePoseSemanticsResponse(
          modelVersion: 1,
          bodies: [
            for (var i = 0; i < crops.length; i++)
              const PoseSemanticsBodyDto(tags: ['on_chair'], summary: 'On chair'),
          ],
        );
      };
      bf = PoseSemanticsBackfill(
        db: db,
        files: files,
        api: () => api,
        batchSize: 2,
        yieldInterval: Duration.zero,
      );
      final pausedRes = await bf.run();
      expect(pausedRes.paused, isTrue);
      expect(pausedRes.upgraded, 2);
      expect((await bf.countSummary()).pending, 2);

      // Resume finishes remaining 2 items
      final doneRes = await bf.run();
      expect(doneRes.paused, isFalse);
      expect(doneRes.upgraded, 4);
      expect((await bf.countSummary()).pending, 0);

      // model_missing surfaces clean error without marking items skipped
      final m2 = await insertMedia('m_missing_model');
      await insertBody(mediaId: m2, cropPath: 'crops/bodies/mm.jpg');
      api.poseSemanticsError = const ApiException(
        statusCode: 409,
        code: 'model_missing',
        message: 'missing',
      );
      final mmRes = await bf.run();
      expect(mmRes.lastError, contains('Florence-2'));
      expect((await bf.countSummary()).pending, 1);
      expect((await bf.countSummary()).skipped, 0);
    },
  );

  test(
    'excludes character bodies from eligibility and includes person bodies with null crop_path',
    () async {
      final m = await insertMedia('m_kinds');
      await db.into(db.bodies).insert(
        BodiesCompanion.insert(
          mediaId: Value(m),
          kind: const Value('character'),
          bboxX: 0.1,
          bboxY: 0.1,
          bboxW: 0.3,
          bboxH: 0.5,
          score: 0.9,
          cropPath: const Value('crops/bodies/char.jpg'),
          createdAt: 1,
        ),
      );
      await db.into(db.bodies).insert(
        BodiesCompanion.insert(
          mediaId: Value(m),
          kind: const Value('person'),
          bboxX: 0.2,
          bboxY: 0.1,
          bboxW: 0.3,
          bboxH: 0.6,
          score: 0.9,
          cropPath: const Value(null),
          createdAt: 1,
        ),
      );

      final bf = PoseSemanticsBackfill(
        db: db,
        files: files,
        api: () => api,
        yieldInterval: Duration.zero,
      );
      final sum = await bf.countSummary();
      expect(sum.total, 1, reason: 'character body excluded; person with media_id included');
      expect(sum.pending, 1);
    },
  );
}
