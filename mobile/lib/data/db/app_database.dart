import 'dart:convert';

import 'package:drift/drift.dart';

import 'tables.dart';

part 'app_database.g.dart';

/// Counts shown on Home. `unsorted` = faces that belong to nobody yet and were
/// not dismissed from review.
class LibraryStats {
  const LibraryStats({
    this.people = 0,
    this.faces = 0,
    this.photos = 0,
    this.videos = 0,
    this.unsorted = 0,
  });

  final int people;
  final int faces;
  final int photos;
  final int videos;
  final int unsorted;

  bool get isEmpty => people == 0 && faces == 0 && photos == 0 && videos == 0;

  @override
  bool operator ==(Object other) =>
      other is LibraryStats &&
      other.people == people &&
      other.faces == faces &&
      other.photos == photos &&
      other.videos == videos &&
      other.unsorted == unsorted;

  @override
  int get hashCode => Object.hash(people, faces, photos, videos, unsorted);

  @override
  String toString() =>
      'LibraryStats(people: $people, faces: $faces, photos: $photos, videos: $videos, unsorted: $unsorted)';
}

@DriftDatabase(
  tables: [
    IdentityGroups,
    Persons,
    Media,
    MediaAlbumLinks,
    Faces,
    FaceSuppressions,
    KindOverrides,
    Bodies,
    FaceRejections,
    BodyRejections,
    PersonDistinct,
    Servers,
    Settings,
    UploadQueue,
    BlobHints,
    MediaDetections,
    ReviewMatches,
    ReviewGroups,
    ReviewDuplicates,
    ReviewBodyLinks,
    ReviewSnoozes,
    Jobs,
    Results,
    Datasets,
    DatasetItems,
    Loras,
    IdentitySets,
    IdentitySetFaces,
    JobEvents,
    CharacterIdentities,
    CharacterSamples,
    BodyClusters,
    BodyMarks,
    BodyPoseFeatures,
    PoseCategories,
    OutfitCategories,
    BodyPoseMatches,
    BodyOutfitMatches,
    SensitiveRegions,
    BodyGarmentTags,
    EquipmentObjects,
    EquipmentPhotos,
    PersonMediaMoves,
    FaceOverrides,
    BodyOverrides,
    BodyDistinct,
    FaceConfirmations,
    ReviewDoubtful,
    ExternalBackupRuns,
    ExternalBackupItems,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  /// Bump together with a new `if (from < N)` step in [migration] and a test in
  /// test/data/app_database_test.dart.
  static const currentSchemaVersion = 25;

  @override
  int get schemaVersion => currentSchemaVersion;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await _createExternalBackupIndexes();
      await _createBrowseIndexes();
      await _createGlintIndexes();
      await _createPoseTables();
    },
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        await m.createTable(uploadQueue);
        await m.createTable(blobHints);
      }
      if (from < 3) {
        await m.addColumn(media, media.takenAt);
        await m.addColumn(media, media.scanAttempts);
        await m.addColumn(media, media.scanError);
        await m.createTable(mediaDetections);
        await m.createTable(reviewMatches);
        await m.createTable(reviewGroups);
        await m.createTable(reviewDuplicates);
        await m.createTable(reviewBodyLinks);
        for (final index in [
          mediaScanStatus,
          facesPersonId,
          facesMediaId,
          bodiesMediaId,
          bodiesPersonId,
          bodiesFaceId,
          faceRejectionsPersonId,
          mediaDetectionsMediaId,
          mediaDetectionsRef,
        ]) {
          await m.createIndex(index);
        }
      }
      if (from < 4) {
        await m.createTable(jobs);
        await m.createTable(results);
        await m.createIndex(jobsStatus);
        await m.createIndex(resultsCreatedAt);
      }
      if (from < 5) {
        // Fresh v4 tables already use the current shape when upgrading from v1-v3.
        if (from >= 4) {
          await m.addColumn(jobs, jobs.inputFiles);
          await m.addColumn(jobs, jobs.detailsJson);
        }
        await m.createTable(datasets);
        await m.createTable(datasetItems);
        await m.createTable(loras);
      }
      if (from < 6) {
        await m.createTable(identitySets);
        await m.createTable(identitySetFaces);
        await m.createTable(jobEvents);
      }
      if (from < 7) {
        await m.createTable(faceSuppressions);
        await m.createIndex(faceSuppressionsAsset);
      }
      if (from < 8) {
        await m.createTable(characterIdentities);
        await m.createTable(characterSamples);
        await m.createIndex(characterSamplesIdentity);
        await m.createIndex(characterSamplesMedia);
      }
      // Also tolerate imports/tests whose table already has newer columns.
      Future<void> addMissing(
        TableInfo<Table, dynamic> table,
        List<GeneratedColumn<Object>> columns,
      ) async {
        final existing = (await customSelect(
          'PRAGMA table_info(${table.actualTableName})',
        ).get()).map((r) => r.read<String>('name')).toSet();
        for (final column in columns) {
          if (!existing.contains(column.name)) {
            await m.addColumn(table, column);
          }
        }
      }

      if (from < 9) {
        await addMissing(persons, [
          persons.hidden,
          persons.favorite,
          persons.pinned,
          persons.groupingLocked,
        ]);
        await addMissing(faces, [faces.hidden]);
      }
      if (from < 10) {
        await m.createTable(reviewSnoozes);
      }
      if (from < 11) {
        final mediaColumns = (await customSelect(
          'PRAGMA table_info(media)',
        ).get()).map((r) => r.read<String>('name')).toSet();
        if (!mediaColumns.contains(media.illustrated.name)) {
          await m.addColumn(media, media.illustrated);
        }
        // The old global "scan characters" switch ran the body detector on every
        // photo, so real people were stored as characters and got no faces. Those
        // files are rescanned for people; anime albums are now marked one by one.
        await customStatement('''
          UPDATE media SET scan_status = 'pending', scan_version = 0,
            last_scanned_frame = 0, scan_attempts = 0, scan_error = NULL
          WHERE id IN (SELECT media_id FROM character_samples)''');
        for (final row in await customSelect(
          "SELECT key, value FROM settings WHERE key LIKE 'video.job.%'",
        ).get()) {
          try {
            final params =
                ((jsonDecode(row.read<String>('value')) as Map)['request']
                    as Map?)?['params'];
            if (params is! Map || params['detect_characters'] != true) {
              continue;
            }
          } on Object {
            // An unreadable checkpoint is dropped too.
          }
          await customStatement('DELETE FROM settings WHERE key = ?', [
            row.read<String>('key'),
          ]);
        }
        await customStatement('DELETE FROM character_samples');
        await customStatement('DELETE FROM character_identities');
        await customStatement(
          "DELETE FROM settings WHERE key = 'scan.characters'",
        );
      }
      if (from < 12) {
        // Existing video frames stay as they are until the library is compacted.
        await addMissing(faces, [faces.trackId]);
        await addMissing(bodies, [bodies.trackId]);
        await customStatement(
          'CREATE INDEX IF NOT EXISTS faces_track_id ON faces (track_id)',
        );
        await customStatement(
          'CREATE INDEX IF NOT EXISTS bodies_track_id ON bodies (track_id)',
        );
      }
      if (from < 13) {
        await addMissing(mediaDetections, [mediaDetections.outline]);
      }
      if (from < 14) {
        await addMissing(persons, [persons.kind]);
        await addMissing(faces, [faces.kind]);
        await addMissing(bodies, [bodies.kind]);
        await addMissing(reviewGroups, [reviewGroups.kind]);
        // Characters now have faces and bodies like people. The old one-box samples
        // carry no face or body, so their files are scanned again.
        await customStatement('''
          UPDATE media SET scan_status = 'pending', scan_version = 0,
            last_scanned_frame = 0, scan_attempts = 0, scan_error = NULL
          WHERE id IN (SELECT media_id FROM character_samples)''');
        await customStatement('DELETE FROM character_samples');
        await customStatement('DELETE FROM character_identities');
        await customStatement(
          'CREATE INDEX IF NOT EXISTS faces_kind ON faces (kind)',
        );
      }
      if (from < 15) {
        await m.createTable(kindOverrides);
        await customStatement(
          'CREATE INDEX IF NOT EXISTS kind_overrides_asset ON kind_overrides (asset_id)',
        );
      }
      if (from < 16) {
        // Purely additive: nullable / defaulted columns and new tables. No rescan, no data rewrite.
        await addMissing(media, [
          media.sensitiveOverride,
          media.isSensitive,
          media.sensitiveVersion,
          media.bodyEmbeddingVersion,
          media.garmentVersion,
        ]);
        await addMissing(bodies, [
          bodies.chestEmbedding,
          bodies.buttocksEmbedding,
          bodies.chestClusterId,
          bodies.buttocksClusterId,
          bodies.morphology,
        ]);
        final tables = (await customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table'",
        ).get()).map((r) => r.read<String>('name')).toSet();
        // Parents first (clusters and categories before what points at them).
        for (final table in <TableInfo<Table, dynamic>>[
          bodyClusters,
          bodyMarks,
          bodyPoseFeatures,
          poseCategories,
          outfitCategories,
          bodyPoseMatches,
          bodyOutfitMatches,
          sensitiveRegions,
          bodyGarmentTags,
        ]) {
          if (!tables.contains(table.actualTableName)) {
            await m.createTable(table);
          }
        }
        for (final sql in const [
          'CREATE INDEX IF NOT EXISTS body_clusters_person ON body_clusters (person_id)',
          'CREATE INDEX IF NOT EXISTS body_marks_person ON body_marks (person_id)',
          'CREATE INDEX IF NOT EXISTS body_pose_matches_cat ON body_pose_matches (category_id)',
          'CREATE INDEX IF NOT EXISTS body_outfit_matches_cat ON body_outfit_matches (category_id)',
          'CREATE INDEX IF NOT EXISTS sensitive_regions_media ON sensitive_regions (media_id)',
          'CREATE INDEX IF NOT EXISTS sensitive_regions_body ON sensitive_regions (body_id)',
          'CREATE INDEX IF NOT EXISTS body_garment_tags_tag ON body_garment_tags (tag)',
        ]) {
          await customStatement(sql);
        }
      }
      if (from < 17) {
        final existing = (await customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table'",
        ).get()).map((r) => r.read<String>('name')).toSet();
        if (!existing.contains('equipment_objects')) {
          await m.createTable(equipmentObjects);
        }
        if (!existing.contains('equipment_photos')) {
          await m.createTable(equipmentPhotos);
        }
        await customStatement(
          'CREATE INDEX IF NOT EXISTS equipment_objects_media ON equipment_objects (media_id)',
        );
      }
      if (from < 18) {
        final existing = (await customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table'",
        ).get()).map((r) => r.read<String>('name')).toSet();
        if (!existing.contains('identity_groups')) {
          await m.createTable(identityGroups);
        }
        await addMissing(persons, [persons.groupId]);
        if (!existing.contains('person_media_moves')) {
          await m.createTable(personMediaMoves);
        }
      }
      if (from < 19) {
        final existing = (await customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table'",
        ).get()).map((r) => r.read<String>('name')).toSet();
        if (!existing.contains('body_overrides')) {
          await m.createTable(bodyOverrides);
        }
        if (!existing.contains('body_distinct')) {
          await m.createTable(bodyDistinct);
        }
        if (!existing.contains('face_overrides')) {
          await m.createTable(faceOverrides);
        }
        await addMissing(bodies, [bodies.ownership, bodies.hidden]);
        await addMissing(faces, [faces.ownership]);
        await customStatement(
          'CREATE INDEX IF NOT EXISTS body_overrides_asset ON body_overrides (asset_id)',
        );
        await customStatement(
          'CREATE INDEX IF NOT EXISTS face_overrides_asset ON face_overrides (asset_id)',
        );
      }
      if (from < 20) {
        final existing = (await customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table'",
        ).get()).map((r) => r.read<String>('name')).toSet();
        if (!existing.contains('face_confirmations')) {
          await m.createTable(faceConfirmations);
        }
        if (!existing.contains('review_doubtful')) {
          await m.createTable(reviewDoubtful);
        }
        await customStatement(
          'CREATE INDEX IF NOT EXISTS face_confirmations_person ON face_confirmations (person_id)',
        );
        await customStatement(
          'CREATE INDEX IF NOT EXISTS review_doubtful_person ON review_doubtful (person_id)',
        );
      }
      if (from < 21) {
        final columns = await customSelect('PRAGMA table_info(bodies)').get();
        if (!columns.any((c) => c.read<String>('name') == 'osnet_v1')) {
          await m.addColumn(bodies, bodies.osnetV1);
        }
      }
      if (from < 22) {
        final columns = await customSelect('PRAGMA table_info(media)').get();
        if (!columns.any((c) => c.read<String>('name') == 'ai_origin')) {
          await m.addColumn(media, media.aiOrigin);
        }
        final tables = await customSelect(
          "SELECT name FROM sqlite_master WHERE name = 'media_album_links'",
        ).get();
        if (tables.isEmpty) await m.createTable(mediaAlbumLinks);
        await customStatement(
          'CREATE INDEX IF NOT EXISTS media_album_links_person ON media_album_links (person_id)',
        );
      }
      if (from < 23) await _createBrowseIndexes();
      if (from < 24) {
        await addMissing(faces, [faces.glintEmbedding, faces.glintModelId]);
      }
      if (from < 25) {
        await transaction(() async {
          await m.createTable(externalBackupRuns);
          await m.createTable(externalBackupItems);
          await _createExternalBackupIndexes();
        });
      }
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
      await _createGlintIndexes();
      await _createPoseTables();
    },
  );

  Future<void> _createExternalBackupIndexes() => customStatement(
    'CREATE INDEX IF NOT EXISTS external_backup_items_run_status '
    'ON external_backup_items (run_id, status)',
  );

  Future<void> _createBrowseIndexes() async {
    await customStatement(
      'CREATE INDEX IF NOT EXISTS review_matches_person ON review_matches (person_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS review_body_links_person ON review_body_links (person_id)',
    );
    await customStatement('''
      CREATE INDEX IF NOT EXISTS faces_person_cover ON faces (person_id, quality_score DESC)
      WHERE crop_path IS NOT NULL AND hidden = 0
    ''');
  }

  Future<void> _createGlintIndexes() async {
    await customStatement('''
      CREATE INDEX IF NOT EXISTS faces_glint_eligible
      ON faces (id)
      WHERE kind = 'person' AND hidden = 0 AND crop_path IS NOT NULL
    ''');
    await customStatement('''
      CREATE INDEX IF NOT EXISTS faces_glint_pending
      ON faces (media_id, id)
      WHERE kind = 'person' AND hidden = 0 AND crop_path IS NOT NULL AND glint_embedding IS NULL
    ''');
  }

  Future<void> _createPoseTables() async {
    await customStatement('''
      CREATE TABLE IF NOT EXISTS body_pose_tags (
        body_id INTEGER NOT NULL REFERENCES bodies(id) ON DELETE CASCADE,
        tag TEXT NOT NULL,
        source TEXT NOT NULL DEFAULT 'geo',
        PRIMARY KEY (body_id, tag, source)
      )
    ''');
    await customStatement(
      'CREATE INDEX IF NOT EXISTS body_pose_tags_tag_body ON body_pose_tags (tag, body_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS body_pose_tags_body ON body_pose_tags (body_id)',
    );
    await customStatement('''
      CREATE TABLE IF NOT EXISTS pose_auto_clusters (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        bucket TEXT NOT NULL,
        scale_source TEXT NOT NULL,
        centroid BLOB NOT NULL,
        visible_mask INTEGER NOT NULL,
        sample_body_ids TEXT NOT NULL,
        body_count INTEGER NOT NULL DEFAULT 0,
        status TEXT NOT NULL DEFAULT 'unnamed',
        promoted_category_id INTEGER REFERENCES pose_categories(id) ON DELETE SET NULL,
        tags TEXT NOT NULL DEFAULT '',
        ai_hint TEXT,
        created_at INTEGER NOT NULL
      )
    ''');
    await customStatement(
      'CREATE INDEX IF NOT EXISTS pose_auto_clusters_bucket_status ON pose_auto_clusters (bucket, status, body_count DESC)',
    );
    await customStatement('''
      CREATE TABLE IF NOT EXISTS pose_auto_cluster_members (
        cluster_id INTEGER NOT NULL REFERENCES pose_auto_clusters(id) ON DELETE CASCADE,
        body_id INTEGER NOT NULL REFERENCES bodies(id) ON DELETE CASCADE,
        similarity REAL NOT NULL,
        PRIMARY KEY (cluster_id, body_id)
      )
    ''');
    await customStatement(
      'CREATE INDEX IF NOT EXISTS pose_auto_cluster_members_body ON pose_auto_cluster_members (body_id)',
    );
    await customStatement('''
      CREATE TABLE IF NOT EXISTS body_pose_semantics (
        body_id INTEGER PRIMARY KEY REFERENCES bodies(id) ON DELETE CASCADE,
        version INTEGER NOT NULL DEFAULT 0,
        tags_json TEXT NOT NULL DEFAULT '[]',
        summary TEXT,
        updated_at INTEGER NOT NULL
      )
    ''');
    await customStatement(
      'CREATE INDEX IF NOT EXISTS body_pose_semantics_version ON body_pose_semantics (version, body_id)',
    );
  }

  /// Live library counts for Home.
  Stream<LibraryStats> watchLibraryStats() {
    return customSelect(
      '''
      SELECT
        (SELECT COUNT(*) FROM persons WHERE kind = 'person') AS people,
        (SELECT COUNT(*) FROM faces WHERE kind = 'person') AS faces,
        (SELECT COUNT(*) FROM media WHERE kind = 'photo' AND ai_origin IS NULL) AS photos,
        (SELECT COUNT(*) FROM media WHERE kind = 'video' AND ai_origin IS NULL) AS videos,
        (SELECT COUNT(*) FROM faces WHERE person_id IS NULL AND review_dismissed = 0 AND kind = 'person') AS unsorted
      ''',
      readsFrom: {persons, faces, media},
    ).watchSingle().map(
      (row) => LibraryStats(
        people: row.read<int>('people'),
        faces: row.read<int>('faces'),
        photos: row.read<int>('photos'),
        videos: row.read<int>('videos'),
        unsorted: row.read<int>('unsorted'),
      ),
    );
  }

  Future<LibraryStats> libraryStats() => watchLibraryStats().first;

  // ---- servers + settings (used by the session store) ----------------------------

  Future<ServerRow?> latestServer() {
    return (select(servers)
          ..orderBy([(s) => OrderingTerm.desc(s.pairedAt)])
          ..limit(1))
        .getSingleOrNull();
  }

  Future<void> upsertServer(ServersCompanion row) =>
      into(servers).insertOnConflictUpdate(row);

  Future<void> deleteServer(String id) =>
      (delete(servers)..where((s) => s.id.equals(id))).go();

  Future<void> touchServer(String id, int nowMs) =>
      (update(servers)..where((s) => s.id.equals(id))).write(
        ServersCompanion(lastSeenAt: Value(nowMs)),
      );

  Future<String?> setting(String key) async {
    final row = await (select(
      settings,
    )..where((s) => s.key.equals(key))).getSingleOrNull();
    return row?.value;
  }

  Future<void> moveServer(String id, String host, int port) async {
    await (update(servers)..where((s) => s.id.equals(id))).write(
      ServersCompanion(host: Value(host), port: Value(port)),
    );
  }

  Future<void> putSetting(String key, String value) => into(
    settings,
  ).insertOnConflictUpdate(SettingsCompanion.insert(key: key, value: value));
}
