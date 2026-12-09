// Roadmap 7.5 for photos scanned before Phase 8: the pause-aware, one-photo-per-transaction embedding backfill.

import 'dart:typed_data';

import 'package:antigravity_mobile/data/api/api_exception.dart';
import 'package:antigravity_mobile/data/api/dtos/analyze.dart';
import 'package:antigravity_mobile/data/api/dtos/embedding.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/domain/sensitive/embedding_backfill.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/seed.dart';

Float32List unit(int hot) => Float32List(384)..[hot] = 1;

void main() {
  late AppDatabase db;
  late FakeMobileApi api;
  late FakeMediaLibrary media;
  late EmbeddingBackfill backfill;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    api = FakeMobileApi();
    media = FakeMediaLibrary();
    backfill = EmbeddingBackfill(
      db: db,
      media: media,
      api: () => api,
      decodeDimensions: (_) async => (1000, 800),
    );
  });
  tearDown(() => db.close());

  Future<int> photo(
    String asset, {
    int regionsVersion = 1,
    String? label,
    double score = 0.9,
    int bodies = 1,
  }) async {
    final id = await seedMedia(db, asset: asset);
    await (db.update(db.media)..where((m) => m.id.equals(id))).write(
      MediaCompanion(sensitiveVersion: Value(regionsVersion)),
    );
    for (var i = 0; i < bodies; i++) {
      await seedBody(db, mediaId: id);
    }
    if (label != null) {
      await db
          .into(db.sensitiveRegions)
          .insert(
            SensitiveRegionsCompanion.insert(
              mediaId: id,
              label: label,
              exposed: true,
              score: score,
              x: 0.1,
              y: 0.1,
              w: 0.2,
              h: 0.2,
              modelVersion: 1,
              createdAt: 1,
            ),
          );
    }
    return id;
  }

  AnalyzeSensitiveResponse answer(int bodies, {bool chest = true}) =>
      AnalyzeSensitiveResponse(
        modelVersion: 1,
        regions: const [],
        bodies: [
          for (var i = 0; i < bodies; i++)
            BodyEmbeddingsDto(
              chestEmbedding: chest && i == 0 ? unit(5) : null,
              morphology: chest && i == 0 ? {'scale_source': 'kpts'} : null,
            ),
        ],
      );

  test(
    'a photo with an exposed region is embedded in place and marked; others are marked without a request',
    () async {
      final withRegion = await photo('a', label: 'FEMALE_BREAST_EXPOSED');
      final without = await photo('b');
      final covered = await photo('c', label: 'BELLY_COVERED');
      final weak = await photo('d', label: 'BUTTOCKS_EXPOSED', score: 0.3);
      api.sensitiveResult = answer(1);
      expect(await backfill.pending(), 4);

      expect(await backfill.run(), 4);
      expect(await backfill.pending(), 0);
      expect(
        api.sensitiveCalls,
        hasLength(1),
        reason: 'only the photo with a patch-worthy region cost a request',
      );
      expect(api.sensitiveEmbeddingFlags, [true]);

      final body = await (db.select(
        db.bodies,
      )..where((b) => b.mediaId.equals(withRegion))).getSingle();
      expect(vectorFromBlob(body.chestEmbedding!), unit(5));
      expect(body.morphology, contains('scale_source'));
      expect(body.buttocksEmbedding, isNull);
      final versions = {
        for (final m in await db.select(db.media).get())
          m.id: m.bodyEmbeddingVersion,
      };
      expect(versions[withRegion], bodyEmbeddingModelVersion);
      expect(versions[without], bodyEmbeddingModelVersion);
      expect(versions[covered], bodyEmbeddingModelVersion);
      expect(versions[weak], bodyEmbeddingModelVersion);
      expect(await backfill.run(), 0, reason: 'nothing left');
    },
  );

  test(
    'regions must be known first, and videos / unfinished photos are left alone',
    () async {
      await photo('unchecked', regionsVersion: 0, label: 'ANUS_EXPOSED');
      await seedMedia(db, asset: 'v', kind: 'video');
      expect(await backfill.pending(), 0);
      expect(await backfill.run(), 0);
      expect(api.sensitiveCalls, isEmpty);
    },
  );

  test(
    'stops when asked, keeps the queue, and an answer that does not line up with the bodies is not trusted',
    () async {
      await photo('a', label: 'FEMALE_BREAST_EXPOSED', bodies: 2);
      await photo('b', label: 'FEMALE_BREAST_EXPOSED');
      api.sensitiveResult = answer(1); // 2 bodies sent, 1 answered
      var calls = 0;
      expect(await backfill.run(shouldContinue: () => calls++ < 1), 0);
      expect(
        await backfill.pending(),
        2,
        reason: 'the mismatched answer was refused, nothing marked',
      );
      api.sensitiveResult = answer(2);
      expect(await backfill.run(limit: 1), 1);
      expect(await backfill.pending(), 1);
    },
  );

  test(
    'a PC without the model, a busy GPU or the user switch stops it quietly',
    () async {
      await photo('a', label: 'FEMALE_BREAST_EXPOSED');
      api.sensitiveError = const ApiException(
        code: 'model_missing',
        message: 'x',
        statusCode: 409,
      );
      expect(await backfill.run(), 0);
      expect(await backfill.pending(), 1);
      api.sensitiveError = const ApiException(
        code: 'gpu_busy',
        message: 'x',
        retryable: true,
        statusCode: 503,
      );
      expect(await backfill.run(), 0);
      api.sensitiveError = null;
      api.sensitiveResult = answer(1);
      await backfill.setEnabled(false);
      expect(await backfill.run(), 0, reason: 'switched off');
      expect(api.sensitiveCalls, hasLength(2));
      await backfill.setEnabled(true);
      expect(await backfill.run(), 1);
    },
  );

  test(
    'synthesizes a partial body row for close-up exposed photos with zero YOLO bodies',
    () async {
      final closeup = await photo(
        'closeup',
        label: 'FEMALE_BREAST_EXPOSED',
        bodies: 0,
      );
      api.sensitiveResult = answer(1);
      expect(await backfill.run(), 1);
      expect(api.sensitiveCalls, hasLength(1));
      final bodies = await (db.select(
        db.bodies,
      )..where((b) => b.mediaId.equals(closeup))).get();
      expect(bodies, hasLength(1));
      expect(bodies.single.extent, 'partial');
      expect(vectorFromBlob(bodies.single.chestEmbedding!), unit(5));
      final reg = await (db.select(
        db.sensitiveRegions,
      )..where((r) => r.mediaId.equals(closeup))).getSingle();
      expect(reg.bodyId, bodies.single.id);
    },
  );

  test(
    'runFullUpgrade processes unchecked sensitive_version == 0 photos and reports summary',
    () async {
      await photo('unchecked', regionsVersion: 0, bodies: 1);
      api.sensitiveResult = AnalyzeSensitiveResponse(
        modelVersion: 1,
        regions: const [
          SensitiveRegionDto(
            label: 'BUTTOCKS_EXPOSED',
            exposed: true,
            score: 0.92,
            bbox: BBox(x: 100, y: 100, w: 200, h: 200),
            bodyIndex: 0,
          ),
        ],
        bodies: [
          BodyEmbeddingsDto(
            buttocksEmbedding: unit(9),
            morphology: {'scale_source': 'bbox'},
          ),
        ],
      );
      final before = await backfill.countUpgradeSummary();
      expect(before.total, 1);
      expect(before.pending, 1);

      final progress = await backfill.runFullUpgrade();
      expect(progress.processed, 1);
      expect(progress.pending, 0);
      final after = await backfill.countUpgradeSummary();
      expect(after.upgraded, 1);
      expect(after.pending, 0);
    },
  );

  test(
    'runFullUpgrade marks permanently unreadable photos as skipped and resetSkipped restores them',
    () async {
      final goneId = await photo('gone', regionsVersion: 0, bodies: 1);
      media.unreadable.add('gone');

      final first = await backfill.runFullUpgrade();
      expect(first.lastError, isNull);
      expect(first.processed, 0);
      expect(first.pending, 0);
      expect(first.skipped, 1);

      final summary = await backfill.countUpgradeSummary();
      expect(summary.total, 1);
      expect(summary.upgraded, 0);
      expect(summary.pending, 0);
      expect(summary.skipped, 1);

      final row = await (db.select(db.media)..where((m) => m.id.equals(goneId)))
          .getSingle();
      expect(row.sensitiveVersion, bodyUpgradeUnavailableVersion);
      expect(row.bodyEmbeddingVersion, bodyUpgradeUnavailableVersion);

      expect(await backfill.resetSkipped(), 1);
      final afterReset = await backfill.countUpgradeSummary();
      expect(afterReset.pending, 1);
      expect(afterReset.skipped, 0);

      media.unreadable.remove('gone');
      api.sensitiveResult = answer(1);
      final second = await backfill.runFullUpgrade();
      expect(second.lastError, isNull);
      expect(second.processed, 1);
      expect(second.pending, 0);
      expect(second.skipped, 0);
    },
  );

  test(
    'falls back to viewerImage when downscaledJpeg returns null',
    () async {
      await photo('fallback', regionsVersion: 0, bodies: 1);
      media.unreadable.add('fallback');
      media.bytes['fallback'] = Uint8List.fromList([0xFF, 0xD8, 5, 0xFF, 0xD9]);
      api.sensitiveResult = answer(1);

      final progress = await backfill.runFullUpgrade();
      expect(progress.lastError, isNull);
      expect(progress.processed, 1);
      expect(progress.pending, 0);
      expect(progress.skipped, 0);
      expect(api.sensitiveCalls, hasLength(1));
    },
  );

  test(
    'marks per-photo 400 bad_image unavailable without blocking remaining photos, but stops on auth error',
    () async {
      await photo('corrupt', regionsVersion: 0, bodies: 1);
      await photo('valid', regionsVersion: 0, bodies: 1);
      media.bytes['corrupt'] = Uint8List.fromList([0x00, 0x01]);
      media.bytes['valid'] = Uint8List.fromList([0xFF, 0xD8, 2, 0xFF, 0xD9]);
      api.sensitiveHandler = (bytes, bodies, embeddings) {
        if (bytes.first == 0x00) {
          throw const ApiException(
            code: 'bad_image',
            message: 'Corrupt JPEG',
            statusCode: 400,
          );
        }
        return answer(bodies.length);
      };

      final progress = await backfill.runFullUpgrade();
      expect(progress.lastError, isNull);
      expect(progress.processed, 1);
      expect(progress.pending, 0);
      expect(progress.skipped, 1);

      final summary = await backfill.countUpgradeSummary();
      expect(summary.upgraded, 1);
      expect(summary.pending, 0);
      expect(summary.skipped, 1);

      // Non-per-photo errors (e.g. 401 unauthorized) must stop and leave the photo pending.
      await photo('auth-blocked', regionsVersion: 0, bodies: 1);
      api.sensitiveHandler = null;
      api.sensitiveError = const ApiException(
        code: 'unauthorized',
        message: 'Unauthorized',
        statusCode: 401,
      );
      final authProgress = await backfill.runFullUpgrade();
      expect(authProgress.lastError, 'Unauthorized');
      final afterAuth = await backfill.countUpgradeSummary();
      expect(afterAuth.pending, 1);
      expect(afterAuth.skipped, 1);
    },
  );
}
