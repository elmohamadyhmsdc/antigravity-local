import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:antigravity_mobile/data/api/dtos/embedding.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/files/file_store.dart';
import 'package:antigravity_mobile/data/index/embedding_index.dart';
import 'package:antigravity_mobile/data/repositories/app_settings.dart';
import 'package:antigravity_mobile/data/repositories/people_repository.dart';
import 'package:antigravity_mobile/domain/grouping/grouping_inputs.dart';
import 'package:antigravity_mobile/domain/scan/clean_rescan_service.dart';
import 'package:antigravity_mobile/domain/storage/storage_sweeper.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/seed.dart';

Float32List _unitVec(int dim, int axis, {double noise = 0.0}) {
  final v = Float32List(dim);
  v[axis % dim] = 1.0;
  if (noise != 0.0) {
    v[(axis + 1) % dim] = noise;
  }
  var sum = 0.0;
  for (final x in v) {
    sum += x * x;
  }
  final inv = 1.0 / math.sqrt(sum);
  for (var i = 0; i < dim; i++) {
    v[i] *= inv;
  }
  return v;
}

Uint8List _blob(Float32List v) =>
    Uint8List.fromList(v.buffer.asUint8List(v.offsetInBytes, v.lengthInBytes));

void main() {
  late AppDatabase db;
  late Directory dir;
  late FileStore files;
  late InMemoryEmbeddingIndex index;
  late CleanRescanService service;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    dir = Directory.systemTemp.createTempSync('ag_clean_rescan_');
    files = FileStore(Directory('${dir.path}/crops'));
    index = InMemoryEmbeddingIndex();
    service = CleanRescanService(db, files, index: index);
  });

  tearDown(() async {
    await db.close();
    dir.deleteSync(recursive: true);
  });

  test(
    'prepareCleanRescan preserves named identities, marks, seeds, anchors, and wipes stale detections',
    () async {
      // Seed media: 1 real photo (scanned) + 1 studio AI photo (must stay untouched).
      final photoId = await seedMedia(db, asset: 'asset-1', status: 'done');
      final studioId = await db
          .into(db.media)
          .insert(
            MediaCompanion.insert(
              assetId: 'studio-1',
              kind: 'photo',
              aiOrigin: const Value('studio'),
              scanStatus: const Value('skipped'),
            ),
          );

      // Seed named person, named character, and unnamed provisional person.
      final aliceId = await seedPerson(db, name: 'Alice');
      final charId = await db
          .into(db.persons)
          .insert(
            PersonsCompanion.insert(
              name: const Value('Asuka'),
              kind: const Value('character'),
              createdAt: 1000,
            ),
          );
      final unnamedId = await seedPerson(db);

      // Write face crop, body crop, and tattoo mark crop.
      final aliceCrop = await files.write(
        'faces/10.jpg',
        Uint8List.fromList([1, 2, 3, 4]),
      );
      await files.write('bodies/20.jpg', Uint8List.fromList([5, 6, 7, 8]));
      final markPath = await files.write(
        'marks/1.png',
        Uint8List.fromList([9, 9, 9]),
      );

      final v1 = _unitVec(embeddingDim, 0);
      final v2 = _unitVec(embeddingDim, 3);
      final vChar = _unitVec(characterEmbeddingDim, 5);

      final aliceFaceId = await db
          .into(db.faces)
          .insert(
            FacesCompanion.insert(
              mediaId: Value(photoId),
              personId: Value(aliceId),
              kind: const Value('person'),
              modelId: 'buffalo_l@1',
              embedding: _blob(v1),
              glintEmbedding: Value(_blob(v2)),
              glintModelId: const Value('glintr100@1'),
              bboxX: 0.2,
              bboxY: 0.2,
              bboxW: 0.2,
              bboxH: 0.2,
              detScore: 0.99,
              sharpness: 100.0,
              qualityVersion: 1,
              qualityScore: 0.9,
              facePx: 120.0,
              cropPath: Value(aliceCrop),
              createdAt: 1000,
            ),
          );
      await db
          .into(db.mediaDetections)
          .insert(
            MediaDetectionsCompanion.insert(
              mediaId: photoId,
              kind: 'f',
              refId: aliceFaceId,
              x: 0.2,
              y: 0.2,
              w: 0.2,
              h: 0.2,
            ),
          );
      await db
          .into(db.faceConfirmations)
          .insert(
            FaceConfirmationsCompanion.insert(
              faceId: Value(aliceFaceId),
              personId: aliceId,
              confirmedAt: 1000,
            ),
          );
      await db
          .into(db.faces)
          .insert(
            FacesCompanion.insert(
              mediaId: Value(photoId),
              personId: Value(charId),
              kind: const Value('character'),
              modelId: 'ccip-caformer24@1',
              embedding: _blob(vChar),
              bboxX: 0.5,
              bboxY: 0.2,
              bboxW: 0.2,
              bboxH: 0.2,
              detScore: 0.99,
              sharpness: 100.0,
              qualityVersion: 1,
              qualityScore: 0.85,
              facePx: 110.0,
              createdAt: 1000,
            ),
          );
      await db
          .into(db.faces)
          .insert(
            FacesCompanion.insert(
              mediaId: Value(photoId),
              personId: Value(unnamedId),
              kind: const Value('person'),
              modelId: 'buffalo_l@1',
              embedding: _blob(_unitVec(embeddingDim, 10)),
              bboxX: 0.7,
              bboxY: 0.2,
              bboxW: 0.2,
              bboxH: 0.2,
              detScore: 0.99,
              sharpness: 100.0,
              qualityVersion: 1,
              qualityScore: 0.8,
              facePx: 100.0,
              createdAt: 1000,
            ),
          );

      // Seed a body mark (tattoo) on Alice — must survive.
      await db
          .into(db.bodyMarks)
          .insert(
            BodyMarksCompanion.insert(
              personId: aliceId,
              segment: 'r_forearm',
              anchor: '{}',
              patchPath: markPath,
              createdAt: 1000,
            ),
          );

      await index.addAll([(aliceFaceId, v1)]);
      expect(await index.size(), 1);

      // Preview counts.
      final preview = await service.preview();
      expect(preview.namedPeople, 1);
      expect(preview.namedCharacters, 1);
      expect(preview.confirmedAnchors, 1);
      expect(preview.totalMedia, 1);

      // Run prepareCleanRescan.
      var cachesInvalidated = false;
      final svc = CleanRescanService(
        db,
        files,
        index: index,
        onCachesInvalidated: () => cachesInvalidated = true,
      );
      await svc.prepareCleanRescan();

      expect(cachesInvalidated, isTrue);
      expect(await index.size(), 0);
      expect(await CleanRescanService.isActive(db), isTrue);

      // Named person & character survived; unnamed provisional person was deleted.
      final persons = await db.select(db.persons).get();
      expect(persons.map((p) => p.id).toSet(), {aliceId, charId});

      // Faces & detections were wiped.
      expect(await db.select(db.faces).get(), isEmpty);
      expect(await db.select(db.mediaDetections).get(), isEmpty);

      // Body mark survived.
      final marks = await db.select(db.bodyMarks).get();
      expect(marks.length, 1);
      expect(marks.single.personId, aliceId);
      expect(files.resolve(markPath).existsSync(), isTrue);

      // Old faces/ & bodies/ crops deleted, avatar_seed/ preserved.
      expect(files.resolve('faces/10.jpg').existsSync(), isFalse);
      expect(files.resolve('bodies/20.jpg').existsSync(), isFalse);
      expect(files.resolve('avatar_seed/$aliceId.jpg').existsSync(), isTrue);

      // PeopleRepository falls back to avatar_seed cover crop.
      final peopleRepo = PeopleRepository(db, files);
      final aliceSummary = (await peopleRepo.people()).single;
      expect(aliceSummary.avatarCropPath, 'avatar_seed/$aliceId.jpg');

      // StorageSweeper protects avatar_seed and body_marks.
      final sweeper = StorageSweeper(db: db, files: files);
      final refs = await sweeper.referencedPaths();
      expect(refs, contains('avatar_seed/$aliceId.jpg'));
      expect(refs, contains(markPath));

      // Backup includes clean_rescan.* keys.
      expect(SettingKeys.isBackedUp(CleanRescanService.activeKey), isTrue);
      expect(SettingKeys.isBackedUp(CleanRescanService.seedsKey), isTrue);

      // Media reset: non-AI media is pending with version 0; studio media untouched.
      final photoRow = await (db.select(
        db.media,
      )..where((m) => m.id.equals(photoId))).getSingle();
      expect(photoRow.scanStatus, 'pending');
      expect(photoRow.scanVersion, 0);
      expect(photoRow.sensitiveVersion, 0);
      expect(photoRow.bodyEmbeddingVersion, 0);
      final studioRow = await (db.select(
        db.media,
      )..where((m) => m.id.equals(studioId))).getSingle();
      expect(studioRow.scanStatus, 'skipped');

      // Golden Seeds loaded for both person & character.
      final personSeeds = await CleanRescanService.loadSeeds(
        db,
        kind: 'person',
      );
      expect(personSeeds.keys, [aliceId]);
      expect(personSeeds[aliceId]!.protoV2, isNotNull);

      final charSeeds = await CleanRescanService.loadSeeds(
        db,
        kind: 'character',
      );
      expect(charSeeds.keys, [charId]);

      // GroupingInputs emits Golden Seed model when 0 fresh faces exist.
      final inputs = GroupingInputs(db, kind: 'person');
      final seedModels = await inputs.models();
      expect(seedModels.length, 1);
      expect(seedModels.single.pid, aliceId);
      expect(seedModels.single.verified, isTrue);
      expect(seedModels.single.protoV2, isNotNull);

      // Re-scanning asset-1 snaps confirmed anchor back immediately.
      final freshFaceId = await db
          .into(db.faces)
          .insert(
            FacesCompanion.insert(
              mediaId: Value(photoId),
              kind: const Value('person'),
              modelId: 'buffalo_l@1',
              embedding: _blob(v1),
              bboxX: 0.205,
              bboxY: 0.195,
              bboxW: 0.2,
              bboxH: 0.2,
              detScore: 0.99,
              sharpness: 100.0,
              qualityVersion: 1,
              qualityScore: 0.92,
              facePx: 125.0,
              createdAt: 2000,
            ),
          );
      await db
          .into(db.mediaDetections)
          .insert(
            MediaDetectionsCompanion.insert(
              mediaId: photoId,
              kind: 'f',
              refId: freshFaceId,
              x: 0.205,
              y: 0.195,
              w: 0.2,
              h: 0.2,
            ),
          );
      final applied = await CleanRescanService.applyAnchorsForMedia(
        db,
        photoRow,
        now: 2000,
      );
      expect(applied, 1);

      final updatedFace = await (db.select(
        db.faces,
      )..where((f) => f.id.equals(freshFaceId))).getSingle();
      expect(updatedFace.personId, aliceId);
      final confirmations = await db.select(db.faceConfirmations).get();
      expect(confirmations.length, 1);
      expect(confirmations.single.faceId, freshFaceId);

      // Completing clean rescan retires all seed settings & avatar_seed/.
      await CleanRescanService.complete(db, files);
      expect(await CleanRescanService.isActive(db), isFalse);
      expect(await CleanRescanService.loadSeeds(db), isEmpty);
      expect(files.resolve('avatar_seed/$aliceId.jpg').existsSync(), isFalse);
    },
  );

  test(
    'applyAnchorsForMedia never overwrites a face-linked body with a conflicting person anchor',
    () async {
      final alice = await seedPerson(db, name: 'Alice');
      final bob = await seedPerson(db, name: 'Bob');
      final photoId = await seedMedia(db, asset: 'conflict-asset');
      final photoRow = await (db.select(
        db.media,
      )..where((m) => m.id.equals(photoId))).getSingle();

      // Saved stale manual body anchor pointing to Bob at the body's location.
      await db.putSetting(
        CleanRescanService.anchorsKey,
        '{"conflict-asset":[{"personId":$bob,"kind":"person","part":"body","x":0.1,"y":0.1,"w":0.8,"h":0.8}]}',
      );

      // Fresh rescan paired the body to Alice's face.
      final aliceFace = await seedFace(
        db,
        mediaId: photoId,
        personId: alice,
        x: 0.35,
        y: 0.12,
        w: 0.2,
        h: 0.2,
      );
      final bodyId = await seedBody(
        db,
        mediaId: photoId,
        faceId: aliceFace,
        x: 0.1,
        y: 0.1,
        w: 0.8,
        h: 0.8,
      );

      final applied = await CleanRescanService.applyAnchorsForMedia(
        db,
        photoRow,
        now: 3000,
      );
      expect(applied, 0);
      final bodyRow = await (db.select(
        db.bodies,
      )..where((b) => b.id.equals(bodyId))).getSingle();
      expect(bodyRow.faceId, aliceFace);
      expect(bodyRow.personId, isNull);
      expect(bodyRow.linkMethod, isNull);
    },
  );
}
