import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:antigravity_mobile/data/api/api_exception.dart';
import 'package:antigravity_mobile/data/api/dtos/analyze.dart';
import 'package:antigravity_mobile/data/api/dtos/embedding.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/files/file_store.dart';
import 'package:antigravity_mobile/domain/scan/glint_backfill.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/seed.dart';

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
}
