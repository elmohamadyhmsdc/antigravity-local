import 'dart:typed_data';

import 'package:antigravity_mobile/data/api/dtos/analyze.dart'
    show patchEmbeddingDim;
import 'package:antigravity_mobile/data/api/dtos/embedding.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/repositories/identity_rescan.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/seed.dart';

void main() {
  late AppDatabase db;
  late IdentityRescan rescan;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    rescan = IdentityRescan(db);
  });

  tearDown(() => db.close());

  test(
    'Smart Body Refresh targets only multi-body, exposed, partial, and unpaired-body real photos and skips videos and anime',
    () async {
      final alice = await seedPerson(db, name: 'Alice');

      // 1. Multi-body real photo -> INCLUDED
      final multiPhoto = await seedMedia(db, asset: 'multi');
      await seedBody(db, mediaId: multiPhoto);
      await seedBody(db, mediaId: multiPhoto);

      // 2. Exposed real photo -> INCLUDED
      final exposedPhoto = await seedMedia(db, asset: 'exposed');
      final expFace = await seedFace(
        db,
        mediaId: exposedPhoto,
        personId: alice,
      );
      final expBody = await seedBody(
        db,
        mediaId: exposedPhoto,
        faceId: expFace,
      );
      await (db.update(db.bodies)..where((b) => b.id.equals(expBody))).write(
        BodiesCompanion(
          chestEmbedding: Value(
            embeddingToBlob(Float32List(patchEmbeddingDim)..[0] = 1.0),
          ),
        ),
      );

      // 3. Unpaired body in real photo with a face -> INCLUDED
      final unpairedPhoto = await seedMedia(db, asset: 'unpaired');
      await seedFace(db, mediaId: unpairedPhoto, personId: alice);
      await seedBody(db, mediaId: unpairedPhoto);

      // 4. Partial synthetic body in real photo -> INCLUDED
      final partialPhoto = await seedMedia(db, asset: 'partial');
      final partialBody = await seedBody(db, mediaId: partialPhoto);
      await (db.update(
        db.bodies,
      )..where((b) => b.id.equals(partialBody))).write(
        const BodiesCompanion(extent: Value('partial')),
      );

      // 5. Clean single-body clothed real photo -> EXCLUDED
      final cleanPhoto = await seedMedia(db, asset: 'clean');
      final cleanFace = await seedFace(
        db,
        mediaId: cleanPhoto,
        personId: alice,
      );
      await seedBody(db, mediaId: cleanPhoto, faceId: cleanFace);

      // 6. Video with 2 bodies -> EXCLUDED
      final video = await seedMedia(db, asset: 'vid', kind: 'video');
      await seedBody(db, mediaId: video, frameNumber: 10);
      await seedBody(db, mediaId: video, frameNumber: 10);

      // 7. Illustrated/anime photo with 2 bodies -> EXCLUDED
      final animePhoto = await seedMedia(db, asset: 'anime');
      await (db.update(
        db.media,
      )..where((m) => m.id.equals(animePhoto))).write(
        const MediaCompanion(illustrated: Value(true)),
      );
      await seedBody(db, mediaId: animePhoto);
      await seedBody(db, mediaId: animePhoto);

      expect(await rescan.countSmartBodyRefreshPhotos(), 4);

      await rescan.queueSmartBodyRefresh();
      expect(await rescan.hasQueued(), isTrue);
      await rescan.activateNext();
      expect(await rescan.libraryActive(), isTrue);

      final rows = await db.select(db.media).get();
      final byId = {for (final r in rows) r.id: r.scanStatus};
      expect(byId[multiPhoto], 'pending');
      expect(byId[exposedPhoto], 'pending');
      expect(byId[unpairedPhoto], 'pending');
      expect(byId[partialPhoto], 'pending');
      expect(byId[cleanPhoto], 'done');
      expect(byId[video], 'done');
      expect(byId[animePhoto], 'done');
    },
  );
}
