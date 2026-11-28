import 'dart:io';

import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/index/embedding_index.dart';
import 'package:antigravity_mobile/data/media/media_library.dart';
import 'package:antigravity_mobile/data/repositories/ai_media_repository.dart';
import 'package:antigravity_mobile/data/repositories/library_repository.dart';
import 'package:antigravity_mobile/data/repositories/media_queries.dart';
import 'package:antigravity_mobile/domain/grouping/grouping_inputs.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/seed.dart';

void main() {
  late AppDatabase db;
  late InMemoryEmbeddingIndex index;
  late AiMediaRepository ai;
  late LibraryRepository library;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    index = InMemoryEmbeddingIndex();
    ai = AiMediaRepository(db, index);
    library = LibraryRepository(db, aiMedia: ai);
  });
  tearDown(() async {
    await index.dispose();
    await db.close();
  });

  test(
    'marking saves both album memberships and removes evidence, including a real alias',
    () async {
      final media = await seedMedia(db, asset: 'art');
      final alias = await seedMedia(db, asset: 'unmarked');
      final person = await seedPerson(db);
      final character = await seedPerson(db);
      await (db.update(db.persons)..where((p) => p.id.equals(character))).write(
        const PersonsCompanion(kind: Value('character')),
      );
      final face = await seedFace(db, mediaId: media, personId: person);
      final drawn = await seedFace(
        db,
        mediaId: media,
        personId: character,
        seed: 2,
      );
      await (db.update(db.faces)..where((f) => f.id.equals(drawn))).write(
        const FacesCompanion(kind: Value('character')),
      );
      await seedBody(db, mediaId: media, faceId: face);
      await db
          .into(db.mediaDetections)
          .insert(
            MediaDetectionsCompanion.insert(
              mediaId: alias,
              kind: 'f',
              refId: face,
              x: .1,
              y: .1,
              w: .3,
              h: .3,
            ),
          );
      await index.addAll([(face, unitVec(1))]);

      await ai.mark(media);
      expect((await library.mediaById(media))!.aiOrigin, 'manual');
      expect((await library.mediaById(alias))!.scanStatus, 'pending');
      expect(await db.select(db.faces).get(), isEmpty);
      expect(await db.select(db.bodies).get(), isEmpty);
      expect(await GroupingInputs(db).models(), isEmpty);
      expect(await index.size(), 0);
      expect(
        (await MediaQueries(db).ids(MediaFilter(personId: person))).toSet(),
        {media, alias},
      );
      expect(await MediaQueries(db).ids(MediaFilter(personId: character)), [
        media,
      ]);
      expect((await library.claimNext())!.id, alias);
      expect(await library.claimNext(), isNull);
      await ai.unmark(media);
      expect((await library.claimNext())!.id, media);
      expect(await MediaQueries(db).ids(MediaFilter(personId: character)), [
        media,
      ]);
    },
  );

  test(
    'studio exports retain their owner and their content stays out of Studio input',
    () async {
      final person = await seedPerson(db);
      final digest = sha256.convert([1, 2, 3]).toString();
      final result = ResultRow(
        id: 'generated',
        type: 'reface_image',
        path: 'results/generated.png',
        originalPath: 'results/generated.png',
        mime: 'image/png',
        sizeBytes: 3,
        sha256: digest,
        personId: person,
        createdAt: 1,
        favourite: false,
      );
      await ai.registerStudioExport('42', result);
      final item = (await library.mediaByAssetId('42'))!;
      await ai.unmark(item.id);
      expect((await library.mediaById(item.id))!.aiOrigin, 'studio');
      expect(await MediaQueries(db).ids(MediaFilter(personId: person)), [
        item.id,
      ]);
      await expectLater(
        ai.requireOriginalBytes([1, 2, 3]),
        throwsFormatException,
      );

      await library.syncAssets(const [
        AssetInfo(
          id: 'new',
          width: 100,
          height: 100,
          modifiedAt: 1,
          takenAt: 1,
          studioGenerated: true,
        ),
        AssetInfo(id: '42', width: 100, height: 100, modifiedAt: 1, takenAt: 1),
      ]);
      expect((await library.mediaByAssetId('new'))!.aiOrigin, 'studio');
      expect(await library.claimNext(), isNull);
    },
  );

  test('manual labels also prevent exact copies from being imported', () async {
    final path = await Directory.systemTemp.createTemp('ai_media_test');
    addTearDown(() => path.delete(recursive: true));
    final file = await File('${path.path}/photo.jpg').writeAsBytes([1, 2, 3]);
    final id = await seedMedia(db);
    await ai.mark(id, original: file);
    await expectLater(
      ai.requireOriginalBytes([1, 2, 3]),
      throwsFormatException,
    );
    await ai.unmark(id);
    await ai.requireOriginalBytes([1, 2, 3]);
  });
}
