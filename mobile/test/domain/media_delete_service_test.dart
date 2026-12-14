import 'dart:io';
import 'dart:typed_data';

import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/files/file_store.dart';
import 'package:antigravity_mobile/data/index/embedding_index.dart';
import 'package:antigravity_mobile/data/platform/media_delete_channel.dart';
import 'package:antigravity_mobile/domain/media/media_delete_service.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/seed.dart';

class _FakeMediaDeleteBridge implements MediaDeleteBridge {
  final trashCalls = <List<MediaDeleteTarget>>[];
  final permanentDeleteCalls = <List<MediaDeleteTarget>>[];
  final querySizeCalls = <List<MediaDeleteTarget>>[];

  MediaDeleteResult? scriptedResult;
  Map<String, int> sizes = const {};

  @override
  Future<MediaDeleteResult> trashMedia(List<MediaDeleteTarget> targets) async {
    trashCalls.add(List.of(targets));
    return scriptedResult ??
        MediaDeleteResult(
          deletedAssetIds: [for (final t in targets) t.assetId],
        );
  }

  @override
  Future<MediaDeleteResult> deleteMediaPermanently(
    List<MediaDeleteTarget> targets,
  ) async {
    permanentDeleteCalls.add(List.of(targets));
    return scriptedResult ??
        MediaDeleteResult(
          deletedAssetIds: [for (final t in targets) t.assetId],
        );
  }

  @override
  Future<Map<String, int>> queryMediaSizes(
    List<MediaDeleteTarget> targets,
  ) async {
    querySizeCalls.add(List.of(targets));
    return {
      for (final t in targets)
        if (sizes.containsKey(t.assetId)) t.assetId: sizes[t.assetId]!,
    };
  }
}

void main() {
  late AppDatabase db;
  late Directory tmp;
  late FileStore files;
  late InMemoryEmbeddingIndex index;
  late _FakeMediaDeleteBridge bridge;

  late int media1Id;
  late int media2Id;
  late int personId;
  late int face1Id;
  late int face2Id;
  late int body1Id;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    tmp = Directory.systemTemp.createTempSync('ag_media_delete_');
    files = FileStore(Directory('${tmp.path}/crops'));
    index = InMemoryEmbeddingIndex();
    bridge = _FakeMediaDeleteBridge();

    media1Id = await seedMedia(db, asset: 'asset-1', status: 'done');
    media2Id = await seedMedia(db, asset: 'asset-2', status: 'done');
    personId = await seedPerson(db, name: 'Alice');

    final cropFace1 = await files.writeFaceCrop(1, Uint8List.fromList([1, 2, 3]));
    final cropFace2 = await files.writeFaceCrop(2, Uint8List.fromList([4, 5, 6]));
    final cropBody1 = await files.writeBodyCrop(1, Uint8List.fromList([7, 8, 9]));
    final cropBody2 = await files.writeBodyCrop(2, Uint8List.fromList([10, 11, 12]));

    final v1 = unitVec(1);
    final v2 = unitVec(2);
    face1Id = await seedFace(
      db,
      mediaId: media1Id,
      personId: personId,
      embedding: v1,
      cropPath: cropFace1,
    );
    face2Id = await seedFace(
      db,
      mediaId: media2Id,
      personId: personId,
      embedding: v2,
      cropPath: cropFace2,
    );
    await index.addAll([(face1Id, v1), (face2Id, v2)]);

    await (db.update(db.persons)..where((p) => p.id.equals(personId))).write(
      PersonsCompanion(avatarFaceId: Value(face1Id)),
    );

    body1Id = await seedBody(
      db,
      mediaId: media1Id,
      faceId: face1Id,
      personId: personId,
      cropPath: cropBody1,
    );
    await seedBody(
      db,
      mediaId: media2Id,
      faceId: face2Id,
      personId: personId,
      cropPath: cropBody2,
    );

    await db
        .into(db.reviewMatches)
        .insert(
          ReviewMatchesCompanion.insert(
            faceId: Value(face1Id),
            personId: personId,
            score: 0.72,
            margin: 0.1,
            decision: 'suggest',
          ),
        );
    await db
        .into(db.reviewDoubtful)
        .insert(
          ReviewDoubtfulCompanion.insert(
            faceId: Value(face1Id),
            personId: personId,
            score: 0.4,
          ),
        );
    await db
        .into(db.bodyGarmentTags)
        .insert(
          BodyGarmentTagsCompanion.insert(
            bodyId: body1Id,
            tag: 'dress',
            category: 'clothing',
            score: 0.85,
          ),
        );
    await db
        .into(db.sensitiveRegions)
        .insert(
          SensitiveRegionsCompanion.insert(
            mediaId: media1Id,
            bodyId: Value(body1Id),
            label: 'BELLY_EXPOSED',
            exposed: true,
            score: 0.9,
            x: 0.2,
            y: 0.2,
            w: 0.2,
            h: 0.2,
            modelVersion: 1,
            createdAt: 1,
          ),
        );
    await db
        .into(db.equipmentObjects)
        .insert(
          EquipmentObjectsCompanion.insert(
            mediaId: media1Id,
            bodyId: Value(body1Id),
            objectKey: 'bag-1',
            label: 'Handbag',
            x: 0.1,
            y: 0.3,
            w: 0.1,
            h: 0.1,
          ),
        );
    await db
        .into(db.bodyMarks)
        .insert(
          BodyMarksCompanion.insert(
            personId: personId,
            sourceBodyId: Value(body1Id),
            segment: 'r_forearm',
            anchor: '{}',
            patchPath: 'marks/1.png',
            createdAt: 1,
          ),
        );
  });

  tearDown(() async {
    await index.dispose();
    await db.close();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test(
    'trash calls bridge.trashMedia and purges deleted media, detections, stale avatar_face_id, index, and crops',
    () async {
      var exclusiveRuns = 0;
      final service = MediaDeleteService(
        db: db,
        bridge: bridge,
        files: files,
        index: index,
        runExclusive: <T>(work) {
          exclusiveRuns++;
          return work();
        },
      );

      final result = await service.deleteTargets([
        MediaDeleteTarget(
          assetId: 'asset-1',
          kind: 'photo',
          mediaId: media1Id,
        ),
      ]);

      expect(result.cancelled, isFalse);
      expect(result.deletedAssetIds, ['asset-1']);
      expect(bridge.trashCalls, hasLength(1));
      expect(bridge.permanentDeleteCalls, isEmpty);
      expect(exclusiveRuns, 1);

      expect(
        await (db.select(
          db.media,
        )..where((m) => m.id.equals(media1Id))).getSingleOrNull(),
        isNull,
      );
      expect(
        await (db.select(
          db.faces,
        )..where((f) => f.mediaId.equals(media1Id))).get(),
        isEmpty,
      );
      expect(
        await (db.select(
          db.bodies,
        )..where((b) => b.mediaId.equals(media1Id))).get(),
        isEmpty,
      );
      expect(
        await (db.select(
          db.mediaDetections,
        )..where((d) => d.mediaId.equals(media1Id))).get(),
        isEmpty,
      );
      expect(
        await (db.select(
          db.reviewMatches,
        )..where((r) => r.faceId.equals(face1Id))).get(),
        isEmpty,
      );
      expect(
        await (db.select(
          db.reviewDoubtful,
        )..where((r) => r.faceId.equals(face1Id))).get(),
        isEmpty,
      );
      expect(
        await (db.select(
          db.bodyGarmentTags,
        )..where((t) => t.bodyId.equals(body1Id))).get(),
        isEmpty,
      );
      expect(
        await (db.select(
          db.sensitiveRegions,
        )..where((r) => r.mediaId.equals(media1Id))).get(),
        isEmpty,
      );
      expect(
        await (db.select(
          db.equipmentObjects,
        )..where((o) => o.mediaId.equals(media1Id))).get(),
        isEmpty,
      );

      final person = await (db.select(
        db.persons,
      )..where((p) => p.id.equals(personId))).getSingle();
      expect(person.avatarFaceId, isNull);

      final mark = await (db.select(
        db.bodyMarks,
      )..where((m) => m.personId.equals(personId))).getSingle();
      expect(mark.sourceBodyId, isNull);

      expect(await index.size(), 1);
      expect(await files.resolve('faces/1.jpg').exists(), isFalse);
      expect(await files.resolve('bodies/1.jpg').exists(), isFalse);

      // Unrelated media-2 remains completely intact.
      expect(
        await (db.select(
          db.media,
        )..where((m) => m.id.equals(media2Id))).getSingleOrNull(),
        isNotNull,
      );
      expect(await files.resolve('faces/2.jpg').exists(), isTrue);
      expect(await files.resolve('bodies/2.jpg').exists(), isTrue);
    },
  );

  test(
    'cancelled Android prompt leaves database, index, and crops 100% untouched',
    () async {
      bridge.scriptedResult = const MediaDeleteResult(cancelled: true);
      var exclusiveRuns = 0;
      final service = MediaDeleteService(
        db: db,
        bridge: bridge,
        files: files,
        index: index,
        runExclusive: <T>(work) {
          exclusiveRuns++;
          return work();
        },
      );

      final result = await service.deleteTargets([
        MediaDeleteTarget(
          assetId: 'asset-1',
          kind: 'photo',
          mediaId: media1Id,
        ),
      ]);

      expect(result.cancelled, isTrue);
      expect(result.hasDeleted, isFalse);
      expect(exclusiveRuns, 0);
      expect(
        await (db.select(
          db.media,
        )..where((m) => m.id.equals(media1Id))).getSingleOrNull(),
        isNotNull,
      );
      expect(
        await (db.select(
          db.faces,
        )..where((f) => f.mediaId.equals(media1Id))).get(),
        hasLength(1),
      );
      final person = await (db.select(
        db.persons,
      )..where((p) => p.id.equals(personId))).getSingle();
      expect(person.avatarFaceId, face1Id);
      expect(await index.size(), 2);
      expect(await files.resolve('faces/1.jpg').exists(), isTrue);
    },
  );

  test('permanent delete calls bridge.deleteMediaPermanently', () async {
    final service = MediaDeleteService(
      db: db,
      bridge: bridge,
      files: files,
      index: index,
    );

    final result = await service.deleteTargets([
      MediaDeleteTarget(
        assetId: 'asset-1',
        kind: 'photo',
        mediaId: media1Id,
      ),
    ], permanent: true);

    expect(result.deletedAssetIds, ['asset-1']);
    expect(bridge.permanentDeleteCalls, hasLength(1));
    expect(bridge.trashCalls, isEmpty);
    expect(
      await (db.select(
        db.media,
      )..where((m) => m.id.equals(media1Id))).getSingleOrNull(),
      isNull,
    );
  });
}
