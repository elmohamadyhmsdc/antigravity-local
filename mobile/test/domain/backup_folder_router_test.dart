import 'package:flutter_test/flutter_test.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/media/media_library.dart';
import 'package:antigravity_mobile/domain/backup/backup_folder_router.dart';

void main() {
  const asset = AssetInfo(
    id: '1',
    width: 10,
    height: 10,
    modifiedAt: 0,
    takenAt: 0,
  );
  const alice = PersonRow(
    id: 1,
    name: 'Alice',
    groupId: 1,
    createdAt: 0,
    hidden: false,
    favorite: false,
    pinned: false,
    groupingLocked: false,
    kind: 'person',
  );
  const bob = PersonRow(
    id: 2,
    name: 'Bob',
    groupId: 1,
    createdAt: 0,
    hidden: false,
    favorite: false,
    pinned: false,
    groupingLocked: false,
    kind: 'person',
  );
  const character = PersonRow(
    id: 3,
    name: 'A:B',
    createdAt: 0,
    hidden: false,
    favorite: false,
    pinned: false,
    groupingLocked: false,
    kind: 'character',
  );
  final router = BackupFolderRouter(
    [
      const IdentityGroupRow(
        id: 1,
        name: 'Family',
        nameKey: 'family',
        createdAt: 0,
      ),
    ],
    [alice, bob, character],
  );

  test('routes named people, shared groups, and characters', () {
    expect(
      router.route(asset, fileName: 'a.jpg', owners: [alice]).path,
      'People/Family/Alice/a.jpg',
    );
    expect(
      router.route(asset, fileName: 'a.jpg', owners: [bob, alice]).path,
      'People/Shared/Group/Family/a.jpg',
    );
    expect(
      router.route(asset, fileName: 'a.jpg', owners: [character]).path,
      'Characters/A_B/a.jpg',
    );
  });

  test('routes unknown dates, scan failures and invalid dimensions', () {
    expect(router.route(asset).path, 'Unassigned/Unknown_Date/asset_1.jpg');
    expect(
      router
          .route(
            asset,
            fileName: 'a.jpg',
            scanStatus: 'failed',
            originalPath: 'DCIM/../Camera',
          )
          .path,
      'Unreadable_Media/Scan_Failed/DCIM/Camera/a.jpg',
    );
    const invalid = AssetInfo(
      id: '2',
      width: 0,
      height: 0,
      modifiedAt: 0,
      takenAt: 0,
    );
    expect(
      router.route(invalid, fileName: 'NUL.jpg').path,
      'Unreadable_Media/Corrupted_Or_Raw/_NUL.jpg',
    );
  });
  test('uses modified time as a date fallback for unscanned media', () {
    final asset = AssetInfo(
      id: '42',
      width: 100,
      height: 100,
      takenAt: 0,
      modifiedAt: DateTime(2026, 12, 12).millisecondsSinceEpoch,
      kind: 'video',
    );
    expect(
      router.route(asset, fileName: 'clip.mov').path,
      'Unassigned/2026/2026-12/clip.mov',
    );
  });

  test('routes a successful scan even when MediaStore reports 0x0', () {
    const video = AssetInfo(
      id: 'video',
      width: 0,
      height: 0,
      modifiedAt: 0,
      takenAt: 0,
      kind: 'video',
    );
    expect(
      router
          .route(
            video,
            fileName: 'clip.mov',
            scanStatus: 'done',
            owners: [alice],
          )
          .path,
      'People/Family/Alice/clip.mov',
    );
    expect(
      router
          .route(
            video,
            fileName: 'clip.mov',
            scanStatus: 'done',
            owners: [character],
          )
          .path,
      'Characters/A_B/clip.mov',
    );
    expect(
      router.route(video, fileName: 'clip.mov', scanStatus: 'done').path,
      'Unassigned/Unknown_Date/clip.mov',
    );
    expect(
      router.route(video, fileName: 'clip.mov', owners: [alice]).path,
      'Unreadable_Media/Corrupted_Or_Raw/clip.mov',
    );
  });
}
