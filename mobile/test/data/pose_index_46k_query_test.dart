import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/files/file_store.dart';
import 'package:antigravity_mobile/data/repositories/app_settings.dart';
import 'package:antigravity_mobile/domain/backup/backup_service.dart';
import 'package:antigravity_mobile/domain/pose/pose_descriptor.dart';
import 'package:antigravity_mobile/domain/pose/pose_geometry.dart';
import 'package:antigravity_mobile/domain/pose/pose_index.dart';
import 'package:antigravity_mobile/domain/pose/pose_rules.dart';
import 'package:drift/drift.dart' show Value, Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/seed.dart';

const _standing = <List<double>>[
  [500, 300],
  [530, 280],
  [470, 280],
  [560, 290],
  [440, 290],
  [650, 400],
  [350, 400],
  [670, 550],
  [330, 550],
  [680, 700],
  [320, 700],
  [560, 800],
  [440, 800],
  [560, 1050],
  [440, 1050],
  [560, 1300],
  [440, 1300],
];

String _kpts(
  List<List<double>> pts, {
  int w = 1000,
  int h = 1500,
  Set<int> faint = const {},
}) => jsonEncode([
  for (var i = 0; i < 17; i++)
    [pts[i][0] / w, pts[i][1] / h, faint.contains(i) ? 0.1 : 0.9],
]);

List<List<double>> _rotated(List<List<double>> pts) => [
  for (final p in pts) [1500 - p[1], p[0]],
];

void main() {
  late AppDatabase db;
  late PoseIndex index;
  late int media;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    index = PoseIndex(db);
    media = await seedMedia(db, asset: 'p', width: 1000, height: 1500);
  });
  tearDown(() => db.close());

  Future<int> addBody(
    List<List<double>> pts, {
    String extent = 'full',
    int? personId,
    int? faceId,
    String? cropPath,
    Set<int> faint = const {},
  }) async {
    final id = await seedBody(
      db,
      mediaId: media,
      personId: personId,
      faceId: faceId,
      linkMethod: personId == null ? null : 'manual',
    );
    await (db.update(db.bodies)..where((b) => b.id.equals(id))).write(
      BodiesCompanion(
        kpts: Value(_kpts(pts, faint: faint)),
        extent: Value(extent),
        cropPath: Value(cropPath),
      ),
    );
    return id;
  }

  test('pose tables and indexes are created idempotently at schema v24', () async {
    expect(AppDatabase.currentSchemaVersion, 24);
    final tables = (await db
            .customSelect("SELECT name FROM sqlite_master WHERE type = 'table'")
            .get())
        .map((r) => r.read<String>('name'))
        .toSet();
    expect(
      tables,
      containsAll([
        'body_pose_tags',
        'pose_auto_clusters',
        'pose_auto_cluster_members',
        'body_pose_semantics',
      ]),
    );
    final indexes = (await db
            .customSelect("SELECT name FROM sqlite_master WHERE type = 'index'")
            .get())
        .map((r) => r.read<String>('name'))
        .toSet();
    expect(
      indexes,
      containsAll([
        'body_pose_tags_tag_body',
        'body_pose_tags_body',
        'pose_auto_clusters_bucket_status',
        'pose_auto_cluster_members_body',
        'body_pose_semantics_version',
      ]),
    );
    final plan = (await db
            .customSelect(
              "EXPLAIN QUERY PLAN SELECT body_id FROM body_pose_tags WHERE tag = 'standing'",
            )
            .get())
        .map((r) => r.read<String>('detail'))
        .join(' ');
    expect(plan, contains('body_pose_tags_tag_body'));
  });

  test('rebuild writes detailed geo tags, reads sensitive_regions + face pitch, and preserves ai tags', () async {
    final fArched = await seedFace(db, mediaId: media);
    await db.customStatement('UPDATE faces SET pitch = 24.0 WHERE id = $fArched');
    final archedPts = [
      for (var i = 0; i < 17; i++)
        switch (i) {
          7 => [680.0, 460.0],
          8 => [320.0, 460.0],
          9 => [660.0, 600.0],
          10 => [340.0, 600.0],
          _ => _standing[i],
        },
    ];
    final bArched = await addBody(archedPts, faceId: fArched);
    final bPlainUp = await addBody(_standing, faceId: fArched);

    final bSupineBreast = await addBody(
      _rotated(_standing),
      faint: {Kp.nose, Kp.lEye, Kp.rEye},
    );
    await db.into(db.sensitiveRegions).insert(
      SensitiveRegionsCompanion.insert(
        mediaId: media,
        bodyId: Value(bSupineBreast),
        label: 'FEMALE_BREAST_EXPOSED',
        exposed: true,
        score: 0.9,
        x: 0.2,
        y: 0.3,
        w: 0.2,
        h: 0.2,
        modelVersion: 1,
        createdAt: 1,
      ),
    );

    final bProne = await addBody(_rotated(_standing), faint: {Kp.nose, Kp.lEye, Kp.rEye});
    await db.into(db.sensitiveRegions).insert(
      SensitiveRegionsCompanion.insert(
        mediaId: media,
        bodyId: Value(bProne),
        label: 'BUTTOCKS_EXPOSED',
        exposed: true,
        score: 0.9,
        x: 0.2,
        y: 0.3,
        w: 0.2,
        h: 0.2,
        modelVersion: 1,
        createdAt: 1,
      ),
    );
    await db.customStatement(
      '''INSERT INTO body_pose_semantics (body_id, version, tags_json, summary, updated_at)
         VALUES (?, 1, '["on_bed"]', 'lying on bed', 100)''',
      [bProne],
    );
    await db.customStatement(
      "INSERT INTO body_pose_tags (body_id, tag, source) VALUES (?, 'on_bed', 'ai')",
      [bProne],
    );

    expect(poseFeatureVersion, 3);
    await index.rebuild();

    final archedTags = (await db
            .customSelect(
              "SELECT tag, source FROM body_pose_tags WHERE body_id = ?",
              variables: [Variable.withInt(bArched)],
            )
            .get())
        .map((r) => r.read<String>('tag'))
        .toSet();
    expect(archedTags, containsAll([PoseTag.standing, PoseTag.archedBack]));

    final plainUpTags = (await db
            .customSelect(
              "SELECT tag FROM body_pose_tags WHERE body_id = ?",
              variables: [Variable.withInt(bPlainUp)],
            )
            .get())
        .map((r) => r.read<String>('tag'))
        .toSet();
    expect(plainUpTags, isNot(contains(PoseTag.archedBack)));

    final supineBreastTags = (await db
            .customSelect(
              "SELECT tag FROM body_pose_tags WHERE body_id = ?",
              variables: [Variable.withInt(bSupineBreast)],
            )
            .get())
        .map((r) => r.read<String>('tag'))
        .toSet();
    expect(supineBreastTags, containsAll([PoseTag.lying, PoseTag.lyingSupine]));

    final proneRows = await db
        .customSelect(
          "SELECT tag, source FROM body_pose_tags WHERE body_id = ?",
          variables: [Variable.withInt(bProne)],
        )
        .get();
    final proneGeo = {
      for (final r in proneRows)
        if (r.read<String>('source') == 'geo') r.read<String>('tag'),
    };
    final proneAi = {
      for (final r in proneRows)
        if (r.read<String>('source') == 'ai') r.read<String>('tag'),
    };
    expect(proneGeo, containsAll([PoseTag.lying, PoseTag.lyingProne]));
    expect(proneAi, contains('on_bed'));

    // Rebuilding geo rows again must NEVER delete ai rows
    await db.customStatement('UPDATE body_pose_features SET version = 0');
    await index.rebuild();
    final afterAi = await db
        .customSelect(
          "SELECT tag FROM body_pose_tags WHERE body_id = ? AND source = 'ai'",
          variables: [Variable.withInt(bProne)],
        )
        .get();
    expect(afterAi.map((r) => r.read<String>('tag')), contains('on_bed'));
  });

  test('queryBodies supports AND multi-filter, >400 pagination, family filter, and AI textQuery', () async {
    final sara = await seedPerson(db, name: 'Sara');
    // Seed 450 bodies (more than old 400 cap!)
    final standingIds = <int>[];
    for (var i = 0; i < 420; i++) {
      standingIds.add(await addBody(_standing, personId: i < 10 ? sara : null));
    }
    final lyingProneId = await addBody(
      _rotated(_standing),
      faint: {Kp.nose, Kp.lEye, Kp.rEye},
      personId: sara,
    );
    await db.customStatement(
      '''INSERT INTO body_pose_semantics (body_id, version, tags_json, summary, updated_at)
         VALUES (?, 1, '["on_bed","ai_lying_stomach"]', 'person lying face down on white bed', 100)''',
      [lyingProneId],
    );
    // Upper-only body with no core posture -> belongs to 'other' family
    final upperOtherId = await addBody(_standing, extent: 'upper');
    await index.rebuild(batch: 200);

    // Multi-page pagination past 400
    final page1 = await index.queryBodies(
      tags: {PoseTag.standing, PoseTag.frontal},
      limit: 60,
      offset: 0,
    );
    expect(page1.total, 420);
    expect(page1.ids, hasLength(60));
    final page7 = await index.queryBodies(
      tags: {PoseTag.standing, PoseTag.frontal},
      limit: 60,
      offset: 360,
    );
    expect(page7.total, 420);
    expect(page7.ids, hasLength(60));
    expect(page1.ids.toSet().intersection(page7.ids.toSet()), isEmpty);

    // Person-scoped multi-tag AND
    final saraStanding = await index.queryBodies(
      tags: {PoseTag.standing, PoseTag.standingStraight},
      personId: sara,
    );
    expect(saraStanding.total, 10);

    // Multi-tag intersection on lying + lying_prone + on_bed
    final bedProne = await index.queryBodies(
      tags: {PoseTag.lying, PoseTag.lyingProne, PoseTag.onBed},
    );
    expect(bedProne.ids, [lyingProneId]);
    expect(bedProne.total, 1);

    // textQuery searches body_pose_semantics.summary
    final searched = await index.queryBodies(textQuery: 'white bed');
    expect(searched.ids, [lyingProneId]);

    // 'other' family returns upperOtherId
    final other = await index.queryBodies(family: PoseFamily.other.id);
    expect(other.ids, [upperOtherId]);
  });

  test('tagCounts computes faceted co-occurrence counts and familyCounts/familySampleCrops work', () async {
    final sara = await seedPerson(db, name: 'Sara');
    await addBody(_standing, personId: sara, cropPath: 'bodies/1.jpg');
    await addBody(
      _rotated(_standing),
      personId: sara,
      faint: {Kp.nose, Kp.lEye, Kp.rEye},
      cropPath: 'bodies/2.jpg',
    );
    await addBody(_standing, extent: 'upper', cropPath: 'bodies/3.jpg');
    await index.rebuild();

    final lyingFacet = await index.tagCounts(activeTags: {PoseTag.lying});
    expect(lyingFacet[PoseTag.lying], 1);
    expect(lyingFacet[PoseTag.lyingProne], 1);
    expect(lyingFacet[PoseTag.standing], isNull);

    final famCounts = await index.familyCounts();
    expect(famCounts[PoseFamily.standing.id], 1);
    expect(famCounts[PoseFamily.lying.id], 1);
    expect(famCounts[PoseFamily.other.id], 1);

    final saraFam = await index.familyCounts(personId: sara);
    expect(saraFam[PoseFamily.standing.id], 1);
    expect(saraFam[PoseFamily.lying.id], 1);
    expect(saraFam[PoseFamily.other.id] ?? 0, 0);

    final samples = await index.familySampleCrops();
    expect(samples[PoseFamily.standing.id]?.count, 1);
    expect(samples[PoseFamily.standing.id]?.cropPaths, ['bodies/1.jpg']);
  });

  test('BackupService exports/restores body_pose_semantics and handles older backups without it', () async {
    final dirA = Directory.systemTemp.createTempSync('ag_bk_pose_a_');
    final dirB = Directory.systemTemp.createTempSync('ag_bk_pose_b_');
    addTearDown(() {
      dirA.deleteSync(recursive: true);
      dirB.deleteSync(recursive: true);
    });
    final dbB = AppDatabase(NativeDatabase.memory());
    addTearDown(dbB.close);

    final filesA = FileStore(Directory('${dirA.path}/crops'));
    final filesB = FileStore(Directory('${dirB.path}/crops'));
    final backupA = BackupService(db: db, files: filesA, settings: AppSettings(db));
    final backupB = BackupService(db: dbB, files: filesB, settings: AppSettings(dbB));

    final bId = await addBody(_standing);
    await db.customStatement(
      '''INSERT INTO body_pose_semantics (body_id, version, tags_json, summary, updated_at)
         VALUES (?, 1, '["outdoors"]', 'standing outdoors', 555)''',
      [bId],
    );

    final archive = await backupA.export(Directory('${dirA.path}/out'));
    // Seed a stale pre-restore body + AI tag on dbB with the same body_id to verify restore clears caches
    final staleMedia = await seedMedia(dbB, asset: 'stale', width: 1000, height: 1500);
    final staleBody = await seedBody(dbB, mediaId: staleMedia);
    expect(staleBody, bId);
    await dbB.customStatement(
      "INSERT INTO body_pose_tags (body_id, tag, source) VALUES (?, 'stale_tag', 'ai')",
      [staleBody],
    );
    await backupB.restore(archive);

    final restored = await dbB
        .customSelect('SELECT body_id, version, tags_json, summary FROM body_pose_semantics')
        .getSingle();
    expect(restored.read<int>('body_id'), bId);
    expect(restored.read<String>('summary'), 'standing outdoors');

    // Rebuilding PoseIndex on restored DB must re-hydrate 'ai' tags from body_pose_semantics without stale rows
    await PoseIndex(dbB).rebuild();
    final restoredAiTags = (await dbB
            .customSelect(
              "SELECT tag FROM body_pose_tags WHERE body_id = ? AND source = 'ai'",
              variables: [Variable.withInt(bId)],
            )
            .get())
        .map((r) => r.read<String>('tag'))
        .toList();
    expect(restoredAiTags, ['outdoors']);

    // Older backup lacking body_pose_semantics entry restores cleanly with 0 rows
    final zip = ZipDecoder().decodeBytes(await archive.readAsBytes());
    final oldArchive = Archive();
    for (final f in zip.files) {
      if (f.name.startsWith('db/body_pose_semantics.')) continue;
      if (f.name == 'manifest.json') {
        final m = jsonDecode(utf8.decode(f.content as List<int>)) as Map<String, dynamic>;
        (m['rows'] as Map<String, dynamic>).remove('body_pose_semantics');
        (m['db_files'] as Map<String, dynamic>).removeWhere(
          (k, _) => k.startsWith('db/body_pose_semantics.'),
        );
        oldArchive.addFile(ArchiveFile.string('manifest.json', jsonEncode(m)));
      } else {
        oldArchive.addFile(ArchiveFile.bytes(f.name, f.content as List<int>));
      }
    }
    final oldFile = File('${dirA.path}/old.agbackup')
      ..writeAsBytesSync(ZipEncoder().encode(oldArchive));
    await backupB.restore(oldFile);
    final rowsAfterOld = await dbB
        .customSelect('SELECT COUNT(*) AS n FROM body_pose_semantics')
        .getSingle();
    expect(rowsAfterOld.read<int>('n'), 0);
  });
}
