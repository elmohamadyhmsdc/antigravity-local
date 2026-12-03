import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/repositories/app_settings.dart';
import 'package:antigravity_mobile/data/repositories/identity_groups.dart';
import 'package:antigravity_mobile/data/repositories/library_repository.dart';
import 'package:antigravity_mobile/data/media/media_library.dart';
import 'package:drift/drift.dart' show Value;
import 'package:antigravity_mobile/data/platform/media_organizer.dart';
import 'package:antigravity_mobile/domain/organization/person_media_organizer.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_media_organizer.dart';
import '../support/seed.dart';

void main() {
  late AppDatabase db;
  late FakeMediaOrganizer bridge;
  late PersonMediaOrganizer organizer;
  late int luffy;
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    bridge = FakeMediaOrganizer();
    organizer = PersonMediaOrganizer(db: db, bridge: bridge);
    luffy = await seedPerson(db, name: 'Luffy');
    final group = await IdentityGroupsRepository(db).create('One Piece');
    await IdentityGroupsRepository(db).assign([luffy], group);
  });
  tearDown(() => db.close());
  Future<int> media(String asset, {String kind = 'photo', int? owner}) async {
    final id = await seedMedia(db, asset: asset, kind: kind);
    await seedFace(db, mediaId: id, personId: owner ?? luffy);
    bridge.seed(asset, name: kind == 'video' ? 'clip.mp4' : 'photo.HEIC');
    return id;
  }

  test(
    'moving an anime file to a new album retains its scan mode and identities',
    () async {
      final id = await media('1');
      await (db.update(db.media)..where((m) => m.id.equals(id))).write(
        const MediaCompanion(
          illustrated: Value(true),
          scanVersion: Value(scanVersion),
        ),
      );
      await organizer.apply(await organizer.plan({luffy}));
      final result = await LibraryRepository(db).syncAssets([
        const AssetInfo(
          id: '1',
          width: 1200,
          height: 800,
          modifiedAt: 2000,
          takenAt: 1000,
        ),
      ]);
      expect(result.changed, 0);
      expect((await db.select(db.media).get()).single.illustrated, isTrue);
      expect(await db.select(db.faces).get(), hasLength(1));
    },
  );

  test(
    'preview uses nested groups, separate image/video numbers and never writes files',
    () async {
      await media('1');
      await media('2', kind: 'video');
      await media('3');
      final plan = await organizer.plan({luffy});
      expect(plan.map((i) => i.request!.targetPath).toSet(), {
        'DCIM/Your Gallery/One Piece/Luffy/',
      });
      expect(plan.map((i) => i.request!.targetName), [
        'Luffy_image_0001.heic',
        'Luffy_video_0001.mp4',
        'Luffy_image_0002.heic',
      ]);
      expect(bridge.moves, isEmpty);
      expect(await db.select(db.personMediaMoves).get(), isEmpty);
    },
  );
  test(
    'with All files access the person folders go in the top-level Your Gallery, outside DCIM',
    () async {
      final top = PersonMediaOrganizer(
        db: db,
        bridge: bridge,
        rootFolder: () async => PersonMediaOrganizer.topRoot,
      );
      final id = await media('1');
      await top.apply(await top.plan({luffy}));
      expect(bridge.originals['1']!.path, 'Your Gallery/One Piece/Luffy/');
      final journal = (await db.select(db.personMediaMoves).get()).single;
      expect(journal.state, 'moved');
      expect(journal.targetPath, 'Your Gallery/One Piece/Luffy/');
      expect((await db.select(db.media).get()).single.id, id);
    },
  );

  test(
    'a rename that made Android re-create the row moves the library record to the new asset id',
    () async {
      final renumbering = _RenumberingOrganizer();
      final organizer = PersonMediaOrganizer(db: db, bridge: renumbering);
      final id = await seedMedia(db, asset: '1');
      await seedFace(db, mediaId: id, personId: luffy);
      renumbering.seed('1', name: 'photo.jpg');
      final results = await organizer.apply(await organizer.plan({luffy}));
      expect(results.single.status, 'moved');
      final row = (await db.select(db.media).get()).single;
      expect(row.id, id);
      expect(row.assetId, '901');
      final journal = (await db.select(db.personMediaMoves).get()).single;
      expect(journal.assetId, '901');
      expect(journal.state, 'moved');
      expect(await db.select(db.faces).get(), hasLength(1));
    },
  );

  test('only named People can become folder owners', () async {
    final unnamed = await seedPerson(db);
    final character = await seedPerson(db, name: 'Cartoon');
    await (db.update(db.persons)..where((p) => p.id.equals(character))).write(
      const PersonsCompanion(kind: Value('character')),
    );
    await media('real');
    await media('unnamed', owner: unnamed);
    await media('toon', owner: character);
    final plan = await organizer.plan({luffy, unnamed, character});
    expect(plan.single.media.assetId, 'real');
    expect(plan.single.request!.targetPath, 'DCIM/Your Gallery/One Piece/Luffy/');
    await organizer.apply(plan);
    expect(bridge.moves.single.single.asset.assetId, 'real');
    expect(bridge.originals['unnamed']!.path, 'DCIM/Camera/');
    expect(bridge.originals['toon']!.path, 'DCIM/Camera/');
  });

  test('a stale preview cannot move a person who was unnamed after approval', () async {
    await media('1');
    final preview = await organizer.plan({luffy});
    await (db.update(db.persons)..where((p) => p.id.equals(luffy))).write(
      const PersonsCompanion(name: Value(null)),
    );
    final result = await organizer.apply(preview);
    expect(result.single.status, 'stale_owner');
    expect(bridge.moves, isEmpty);
    expect(await db.select(db.personMediaMoves).get(), isEmpty);
  });

  test('each shared file gets exactly one owner and one native move', () async {
    final zoro = await seedPerson(db, name: 'Zoro');
    final id = await media('1');
    await seedFace(db, mediaId: id, personId: zoro);
    expect((await organizer.plan({luffy, zoro})).single.status, 'choose_owner');
    final chosen = await organizer.plan({luffy, zoro}, choices: {id: zoro});
    expect(chosen.single.ownerId, zoro);
    await organizer.apply(chosen);
    expect(bridge.moves.single, hasLength(1));
    expect(bridge.originals['1']!.path, 'DCIM/Your Gallery/Zoro/');
    expect(await db.select(db.media).get(), hasLength(1));
    expect(await db.select(db.faces).get(), hasLength(2));
  });
  test(
    'journal commits before the native move and updates timestamps without dropping detections',
    () async {
      final id = await media('1');
      bridge.beforeWrite = () async {
        expect(
          (await db.select(db.personMediaMoves).get()).single.state,
          'pending',
        );
      };
      await organizer.apply(await organizer.plan({luffy}));
      final row = (await db.select(db.media).get()).single;
      expect(
        (row.id, row.assetId, row.modifiedAt, row.scanStatus),
        (id, '1', 2000, 'done'),
      );
      expect(await db.select(db.mediaDetections).get(), hasLength(1));
      final repeated = await organizer.plan({luffy});
      expect(repeated.single.status, 'already');
      expect(repeated.single.request!.targetName, 'Luffy_image_0001.heic');
    },
  );
  test(
    'denied permission keeps originals and never marks a file moved',
    () async {
      await media('1');
      bridge.cancel = true;
      final result = await organizer.apply(await organizer.plan({luffy}));
      expect(result.single.status, 'cancelled');
      expect(bridge.originals['1']!.path, 'DCIM/Camera/');
      expect(
        (await db.select(db.personMediaMoves).get()).single.state,
        'cancelled',
      );
      expect((await db.select(db.media).get()).single.modifiedAt, 1000);
    },
  );
  test(
    'an interrupted move is reconciled by stable asset ID and does not move twice',
    () async {
      await media('1');
      bridge.crashAfter = 1;
      await expectLater(
        organizer.apply(await organizer.plan({luffy})),
        throwsStateError,
      );
      expect(
        (await db.select(db.personMediaMoves).get()).single.state,
        'pending',
      );
      expect((await organizer.plan({luffy})).single.status, 'pending');
      bridge.crashAfter = null;
      final pending = await organizer.pending();
      expect(pending.single.status, 'already');
      await organizer.apply(pending);
      expect(
        (await db.select(db.personMediaMoves).get()).single.state,
        'moved',
      );
      expect((await db.select(db.media).get()).single.modifiedAt, 2000);
    },
  );
  test(
    'cancelling queued work reconciles moved files and leaves untouched originals in place',
    () async {
      await media('1');
      await media('2');
      bridge.crashAfter = 1;
      await expectLater(
        organizer.apply(await organizer.plan({luffy})),
        throwsStateError,
      );
      await organizer.cancelPending();
      final rows = await db.select(db.personMediaMoves).get();
      expect(rows.firstWhere((j) => j.assetId == '1').state, 'moved');
      expect(rows.firstWhere((j) => j.assetId == '2').state, 'cancelled');
      expect(bridge.originals['1']!.path, contains('One Piece/Luffy'));
      expect(bridge.originals['2']!.path, 'DCIM/Camera/');
      expect(await organizer.pending(), isEmpty);
    },
  );
  test(
    'destination conflicts and edits after detection are excluded',
    () async {
      await media('1');
      bridge.seed(
        'existing',
        name: 'Luffy_image_0001.heic',
        path: 'DCIM/Your Gallery/One Piece/Luffy/',
      );
      final conflict = await organizer.plan({luffy});
      expect(conflict.single.status, 'ready');
      expect(conflict.single.request!.targetName, contains('_m'));
      expect(bridge.originals['existing']!.name, 'Luffy_image_0001.heic');
      bridge.originals.remove('existing');
      bridge.seed('1', modifiedAt: 3000);
      expect((await organizer.plan({luffy})).single.status, 'stale_scan');
    },
  );
  test(
    'sanitized duplicate names get distinct folders; non-Latin names remain readable',
    () async {
      final other = await seedPerson(db, name: 'Luffy');
      await IdentityGroupsRepository(
        db,
      ).assign([other], (await db.select(db.identityGroups).get()).single.id);
      await media('1');
      await media('2', owner: other);
      final plan = await organizer.plan({luffy, other});
      expect(plan.map((i) => i.request!.targetPath).toSet(), hasLength(2));
      expect(organizationSegment('../لوفي/زورو'), contains('لوفي_زورو'));
      expect(organizationSegment('..'), isNot('..'));
    },
  );

  group('Phase 3 shared folder routing & original filenames', () {
    test(
      'smartShared routes recurring pair to CommonGroup/Shared/A & B and single-person plan respects co-owners',
      () async {
        final smart = PersonMediaOrganizer(
          db: db,
          bridge: bridge,
          sharedFolderPolicy: SharedFolderPolicy.smartShared,
          sharedPairMinMedia: 3,
        );
        final onePiece = (await db.select(db.identityGroups).get()).single.id;
        final zoro = await seedPerson(db, name: 'Zoro');
        await IdentityGroupsRepository(db).assign([zoro], onePiece);

        // 3 photos with Luffy + Zoro (recurring pair >= 3)
        final p1 = await media('p1');
        await seedFace(db, mediaId: p1, personId: zoro);
        final p2 = await media('p2');
        await seedFace(db, mediaId: p2, personId: zoro);
        final p3 = await media('p3');
        await seedFace(db, mediaId: p3, personId: zoro);

        // 1 solo photo of Luffy
        await media('solo');

        // CRITICAL: plan({luffy}) alone MUST still inspect Zoro and route p1..p3 to Shared/Luffy & Zoro/!
        final singlePersonPlan = await smart.plan({luffy});
        final byAsset = {
          for (final item in singlePersonPlan) item.media.assetId: item,
        };
        expect(
          byAsset['solo']!.request!.targetPath,
          'DCIM/Your Gallery/One Piece/Luffy/',
        );
        for (final asset in ['p1', 'p2', 'p3']) {
          expect(
            byAsset[asset]!.request!.targetPath,
            'DCIM/Your Gallery/One Piece/Shared/Luffy & Zoro/',
          );
          expect(byAsset[asset]!.ownerId, isNull);
        }

        await smart.apply(singlePersonPlan);
        final replan = await smart.plan({luffy});
        for (final item in replan) {
          expect(item.status, 'already');
        }
      },
    );

    test(
      'smartShared routes infrequent pairs and 3-owner photos to Shared/Group Photos/ and respects mixed groups',
      () async {
        final smart = PersonMediaOrganizer(
          db: db,
          bridge: bridge,
          sharedFolderPolicy: SharedFolderPolicy.smartShared,
          sharedPairMinMedia: 3,
        );
        final zoro = await seedPerson(db, name: 'Zoro'); // ungrouped
        final nami = await seedPerson(db, name: 'Nami'); // ungrouped

        // 2 photos with Luffy (One Piece) + Zoro (ungrouped) -> below min 3, mixed groups -> top-level Shared/Group Photos/
        final m1 = await media('m1');
        await seedFace(db, mediaId: m1, personId: zoro);
        final m2 = await media('m2');
        await seedFace(db, mediaId: m2, personId: zoro);

        // 1 photo with Luffy + Zoro + Nami -> 3 owners -> top-level Shared/Group Photos/
        final m3 = await media('m3');
        await seedFace(db, mediaId: m3, personId: zoro);
        await seedFace(db, mediaId: m3, personId: nami);

        final plan = await smart.plan({luffy});
        expect(
          plan.map((i) => i.request!.targetPath).toSet(),
          {'DCIM/Your Gallery/Shared/Group Photos/'},
        );
      },
    );

    test('singleShared and primaryOwner policies route multi-owner photos', () async {
      final zoro = await seedPerson(db, name: 'Zoro');
      final onePiece = (await db.select(db.identityGroups).get()).single.id;
      await IdentityGroupsRepository(db).assign([zoro], onePiece);

      final id = await media('s1');
      await seedFace(db, mediaId: id, personId: zoro);
      // Give Zoro a second face so Zoro has higher total face count.
      await media('zoro_solo', owner: zoro);

      final singleShared = PersonMediaOrganizer(
        db: db,
        bridge: bridge,
        sharedFolderPolicy: SharedFolderPolicy.singleShared,
      );
      final singlePlan = await singleShared.plan({luffy, zoro}, mediaIds: {id});
      expect(
        singlePlan.single.request!.targetPath,
        'DCIM/Your Gallery/One Piece/Shared/',
      );

      final primary = PersonMediaOrganizer(
        db: db,
        bridge: bridge,
        sharedFolderPolicy: SharedFolderPolicy.primaryOwner,
      );
      final primaryPlan = await primary.plan({luffy, zoro}, mediaIds: {id});
      // Both have same default bbox area from seedFace, so Zoro wins on higher faceCount (2 vs 1).
      expect(primaryPlan.single.ownerId, zoro);
      expect(
        primaryPlan.single.request!.targetPath,
        'DCIM/Your Gallery/One Piece/Zoro/',
      );
    });

    test(
      'keepOriginalFilenames preserves sanitized filename and avoids intra-batch collisions',
      () async {
        final keepNames = PersonMediaOrganizer(
          db: db,
          bridge: bridge,
          sharedFolderPolicy: SharedFolderPolicy.smartShared,
          keepOriginalFilenames: true,
        );
        await seedMedia(db, asset: 'a1');
        await seedFace(db, mediaId: 1, personId: luffy);
        bridge.seed('a1', name: 'Vacation:01.JPG', path: 'DCIM/Camera/');

        await seedMedia(db, asset: 'a2');
        await seedFace(db, mediaId: 2, personId: luffy);
        bridge.seed('a2', name: 'Vacation:01.JPG', path: 'Pictures/Backup/');

        final plan = await keepNames.plan({luffy});
        expect(plan.map((i) => i.request!.targetName).toList(), [
          'Vacation_01.jpg',
          'Vacation_01_m2.jpg',
        ]);
        await keepNames.apply(plan);
        expect(bridge.originals['a1']!.name, 'Vacation_01.jpg');
        expect(bridge.originals['a2']!.name, 'Vacation_01_m2.jpg');
      },
    );

    test(
      'interrupted shared move reconciles via pending() and rejects stale unnamed co-owner',
      () async {
        final smart = PersonMediaOrganizer(
          db: db,
          bridge: bridge,
          sharedFolderPolicy: SharedFolderPolicy.smartShared,
          sharedPairMinMedia: 1,
        );
        final zoro = await seedPerson(db, name: 'Zoro');
        final id = await media('shared1');
        await seedFace(db, mediaId: id, personId: zoro);

        final plan = await smart.plan({luffy});
        bridge.crashAfter = 1;
        await expectLater(smart.apply(plan), throwsStateError);

        bridge.crashAfter = null;
        final pending = await smart.pending();
        expect(pending, hasLength(1));
        expect(pending.single.status, 'already');
        await smart.apply(pending);
        expect(
          (await db.select(db.personMediaMoves).get()).single.state,
          'moved',
        );

        // If Zoro is unnamed after preview, apply returns stale_owner.
        final id2 = await media('shared2');
        await seedFace(db, mediaId: id2, personId: zoro);
        final plan2 = await smart.plan({luffy}, mediaIds: {id2});
        await (db.update(db.persons)..where((p) => p.id.equals(zoro))).write(
          const PersonsCompanion(name: Value(null)),
        );
        final stale = await smart.apply(plan2);
        expect(stale.single.status, 'stale_owner');
      },
    );
  });
}

/// Reports what the native bridge reports when a file rename made MediaStore drop and re-insert the row.
class _RenumberingOrganizer extends FakeMediaOrganizer {
  @override
  Future<List<OriginalMoveResult>> move(List<OriginalMediaMove> items) async {
    final moved = await super.move(items);
    return [
      for (final r in moved)
        r.status != 'moved'
            ? r
            : OriginalMoveResult(
                assetId: r.assetId,
                status: 'moved',
                detail: 'new_asset_id',
                actual: OriginalMediaInfo(
                  assetId: '901',
                  name: r.actual!.name,
                  path: r.actual!.path,
                  modifiedAt: r.actual!.modifiedAt,
                  size: r.actual!.size,
                ),
              ),
    ];
  }
}
