import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/repositories/app_settings.dart';
import 'package:antigravity_mobile/domain/organization/folder_routing_policy.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

PersonRow _person(
  int id,
  String? name, {
  int? groupId,
  String kind = 'person',
}) => PersonRow(
  id: id,
  name: name,
  avatarFaceId: null,
  createdAt: 1,
  hidden: false,
  favorite: false,
  pinned: false,
  groupingLocked: false,
  kind: kind,
  groupId: groupId,
);

IdentityGroupRow _group(int id, String name) => IdentityGroupRow(
  id: id,
  name: name,
  nameKey: name.toLowerCase(),
  createdAt: 1,
);

void main() {
  group('SharedFolderPolicy settings', () {
    test('wireValue and fromWire round-trip and default to smartShared', () {
      for (final policy in SharedFolderPolicy.values) {
        expect(SharedFolderPolicy.fromWire(policy.wireValue), policy);
        expect(SharedFolderPolicy.fromWire(policy.name), policy);
      }
      expect(SharedFolderPolicy.fromWire(null), SharedFolderPolicy.smartShared);
      expect(
        SharedFolderPolicy.fromWire('unknown_value'),
        SharedFolderPolicy.smartShared,
      );
    });

    test('SettingsSnapshot defaults, clamping, copyWith, and backedUp keys', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final settings = AppSettings(db);

      final initial = await settings.load();
      expect(initial.sharedFolderPolicy, SharedFolderPolicy.smartShared);
      expect(initial.sharedPairMinMedia, 3);
      expect(initial.keepOriginalFilenames, isFalse);

      await settings.setSharedFolderPolicy(SharedFolderPolicy.primaryOwner);
      await settings.setSharedPairMinMedia(999);
      await settings.setKeepOriginalFilenames(true);

      final updated = await settings.load();
      expect(updated.sharedFolderPolicy, SharedFolderPolicy.primaryOwner);
      expect(updated.sharedPairMinMedia, 50);
      expect(updated.keepOriginalFilenames, isTrue);

      await settings.setSharedPairMinMedia(0);
      expect((await settings.load()).sharedPairMinMedia, 1);

      final copied = updated.copyWith(
        sharedFolderPolicy: SharedFolderPolicy.singleShared,
        sharedPairMinMedia: 5,
        keepOriginalFilenames: false,
      );
      expect(copied.sharedFolderPolicy, SharedFolderPolicy.singleShared);
      expect(copied.sharedPairMinMedia, 5);
      expect(copied.keepOriginalFilenames, isFalse);

      expect(
        SettingKeys.backedUp,
        containsAll([
          SettingKeys.sharedFolderPolicy,
          SettingKeys.sharedPairMinMedia,
          SettingKeys.keepOriginalFilenames,
        ]),
      );
    });
  });

  group('FolderLayout.resolve', () {
    final family = _group(1, 'Family');
    final friends = _group(2, 'Friends');
    final ahmed = _person(1, 'Ahmed', groupId: 1);
    final sara = _person(2, 'Sara', groupId: 1);
    final omar = _person(3, 'Omar', groupId: 2);
    final lina = _person(4, 'Lina');

    FolderLayout makeLayout({String root = 'DCIM/Your Gallery/'}) =>
        FolderLayout(root, [family, friends], [ahmed, sara, omar, lina]);

    test('single owner routes to solo folder with optional group prefix', () {
      final layout = makeLayout();
      final r1 = layout.resolve(
        owners: [ahmed],
        policy: SharedFolderPolicy.smartShared,
      );
      expect(r1.kind, FolderRouteKind.singleOwner);
      expect(r1.ownerId, ahmed.id);
      expect(r1.targetPath, 'DCIM/Your Gallery/Family/Ahmed/');

      final r2 = layout.resolve(
        owners: [lina],
        policy: SharedFolderPolicy.smartShared,
      );
      expect(r2.targetPath, 'DCIM/Your Gallery/Lina/');
    });

    test('smartShared routes recurring pair to CommonGroup/Shared/A & B/', () {
      final layout = makeLayout();
      final pairs = computePairFrequencies([
        [sara.id, ahmed.id],
        [ahmed.id, sara.id],
        [ahmed.id, sara.id],
      ]);

      final route = layout.resolve(
        owners: [sara, ahmed],
        policy: SharedFolderPolicy.smartShared,
        sharedPairMinMedia: 3,
        pairCounts: pairs,
      );
      expect(route.kind, FolderRouteKind.sharedPair);
      expect(route.ownerId, isNull);
      expect(
        route.targetPath,
        'DCIM/Your Gallery/Family/Shared/Ahmed & Sara/',
      );
    });

    test('smartShared omits group prefix when owners belong to different or no groups', () {
      final layout = makeLayout(root: 'Your Gallery/');
      final pairs = computePairFrequencies([
        [ahmed.id, omar.id],
        [ahmed.id, omar.id],
        [ahmed.id, lina.id],
        [ahmed.id, lina.id],
      ]);

      final diffGroup = layout.resolve(
        owners: [omar, ahmed],
        policy: SharedFolderPolicy.smartShared,
        sharedPairMinMedia: 2,
        pairCounts: pairs,
      );
      expect(diffGroup.targetPath, 'Your Gallery/Shared/Ahmed & Omar/');

      final ungroupedMix = layout.resolve(
        owners: [lina, ahmed],
        policy: SharedFolderPolicy.smartShared,
        sharedPairMinMedia: 2,
        pairCounts: pairs,
      );
      expect(ungroupedMix.targetPath, 'Your Gallery/Shared/Ahmed & Lina/');
    });

    test('smartShared routes infrequent pairs and 3+ owners to Shared/Group Photos/', () {
      final layout = makeLayout();
      final pairs = computePairFrequencies([
        [ahmed.id, sara.id],
        [ahmed.id, sara.id],
      ]);

      final belowThreshold = layout.resolve(
        owners: [ahmed, sara],
        policy: SharedFolderPolicy.smartShared,
        sharedPairMinMedia: 3,
        pairCounts: pairs,
      );
      expect(belowThreshold.kind, FolderRouteKind.sharedGroup);
      expect(
        belowThreshold.targetPath,
        'DCIM/Your Gallery/Family/Shared/Group Photos/',
      );

      final threeOwners = layout.resolve(
        owners: [ahmed, sara, omar],
        policy: SharedFolderPolicy.smartShared,
        sharedPairMinMedia: 1,
        pairCounts: pairs,
      );
      expect(threeOwners.kind, FolderRouteKind.sharedGroup);
      expect(threeOwners.targetPath, 'DCIM/Your Gallery/Shared/Group Photos/');
    });

    test('singleShared routes all 2+ owners to Shared/', () {
      final layout = makeLayout();
      final sameGroup = layout.resolve(
        owners: [ahmed, sara],
        policy: SharedFolderPolicy.singleShared,
      );
      expect(sameGroup.kind, FolderRouteKind.sharedSingle);
      expect(sameGroup.targetPath, 'DCIM/Your Gallery/Family/Shared/');

      final mixedGroup = layout.resolve(
        owners: [ahmed, omar],
        policy: SharedFolderPolicy.singleShared,
      );
      expect(mixedGroup.targetPath, 'DCIM/Your Gallery/Shared/');
    });

    test('primaryOwner picks deterministic primary by area > face count > name', () {
      final layout = makeLayout();
      final byArea = layout.resolve(
        owners: [ahmed, sara],
        policy: SharedFolderPolicy.primaryOwner,
        faceAreas: {ahmed.id: 0.05, sara.id: 0.25},
        personFaceCounts: {ahmed.id: 100, sara.id: 2},
      );
      expect(byArea.kind, FolderRouteKind.primaryOwner);
      expect(byArea.ownerId, sara.id);
      expect(byArea.targetPath, 'DCIM/Your Gallery/Family/Sara/');

      final byCount = layout.resolve(
        owners: [ahmed, sara],
        policy: SharedFolderPolicy.primaryOwner,
        personFaceCounts: {ahmed.id: 10, sara.id: 40},
      );
      expect(byCount.ownerId, sara.id);

      final byName = layout.resolve(
        owners: [sara, ahmed],
        policy: SharedFolderPolicy.primaryOwner,
      );
      expect(byName.ownerId, ahmed.id);
    });

    test('askManually leaves multi-owner unresolved and manual choice overrides any policy', () {
      final layout = makeLayout();
      final ask = layout.resolve(
        owners: [ahmed, sara],
        policy: SharedFolderPolicy.askManually,
      );
      expect(ask.kind, FolderRouteKind.unresolved);
      expect(ask.isResolved, isFalse);

      final manual = layout.resolve(
        owners: [ahmed, sara],
        policy: SharedFolderPolicy.smartShared,
        explicitChoice: sara.id,
      );
      expect(manual.kind, FolderRouteKind.manualOverride);
      expect(manual.ownerId, sara.id);
      expect(manual.targetPath, 'DCIM/Your Gallery/Family/Sara/');
    });

    test('sanitizes pair names to UTF-8 <= 80 bytes and builds original filenames', () {
      final p1 = _person(10, 'عبدالرحمن_محمد_الأول_طويل_جدا_جدا_جدا');
      final p2 = _person(11, 'فاطمة/الزهراء:اسم*طويل');
      final layout = FolderLayout('DCIM/Your Gallery/', const [], [p1, p2]);
      final pairs = computePairFrequencies([
        [p1.id, p2.id],
      ]);
      final route = layout.resolve(
        owners: [p1, p2],
        policy: SharedFolderPolicy.smartShared,
        sharedPairMinMedia: 1,
        pairCounts: pairs,
      );
      final segment = route.targetPath!
          .replaceFirst('DCIM/Your Gallery/Shared/', '')
          .replaceAll('/', '');
      expect(segment.codeUnits, isNotEmpty);
      expect(segment.length, lessThanOrEqualTo(80));
      expect(segment, isNot(contains('/')));
      expect(segment, isNot(contains(':')));

      final originalName = layout.buildTargetFileName(
        route: route,
        mediaKind: 'photo',
        sourceName: 'IMG 2026:01?.HEIC',
        extension: 'heic',
        sequence: 1,
        keepOriginalFilenames: true,
      );
      expect(originalName, 'IMG 2026_01_.heic');

      final numberedName = layout.buildTargetFileName(
        route: route,
        mediaKind: 'photo',
        sourceName: 'IMG_0001.HEIC',
        extension: 'heic',
        sequence: 7,
        keepOriginalFilenames: false,
      );
      expect(numberedName, 'Shared_image_0007.heic');
    });

    test('summarizePlanEntries aggregates counts and sorts folder breakdown', () {
      final summary = summarizePlanEntries([
        (status: 'ready', targetPath: 'DCIM/Your Gallery/Shared/A & B/'),
        (status: 'ready', targetPath: 'DCIM/Your Gallery/Shared/A & B/'),
        (status: 'already', targetPath: 'DCIM/Your Gallery/A/'),
        (status: 'choose_owner', targetPath: null),
        (status: 'missing', targetPath: null),
        (status: 'pending', targetPath: 'DCIM/Your Gallery/B/'),
      ]);
      expect(summary.total, 6);
      expect(summary.ready, 2);
      expect(summary.already, 1);
      expect(summary.chooseOwner, 1);
      expect(summary.pending, 1);
      expect(summary.skipped, 1);
      expect(summary.folders.first.folderPath, 'DCIM/Your Gallery/Shared/A & B/');
      expect(summary.folders.first.count, 2);
    });
  });
}
