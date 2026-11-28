import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';

import '../../domain/grouping/identity_constraints.dart';
import '../db/app_database.dart';
import '../index/embedding_index.dart';
import 'artifact_context.dart';
import 'action_frames.dart';
import 'people_repository.dart';

/// Moves generated originals out of the evidence tables while retaining
/// their display membership in People and Characters.
class AiMediaRepository {
  AiMediaRepository(this.db, this.index);

  final AppDatabase db;
  final EmbeddingIndex? index;
  static const digestPrefix = 'ai.media.sha256.';
  static const generatedResultTypes = [
    'generate_lora_images',
    'reface_image',
    'reface_video',
    'undress_image',
    'edit_image',
  ];

  Future<void> requireOriginal(File file) async {
    if (file.uri.pathSegments.last.startsWith('Antigravity-AI-')) {
      throw const FormatException(
        'AI-generated media is excluded from analysis.',
      );
    }
    final hasKnownGenerated = await db.customSelect('''
      SELECT (EXISTS (SELECT 1 FROM media WHERE ai_origin IS NOT NULL)
        OR EXISTS (SELECT 1 FROM results WHERE type IN ($_resultTypesSql))) AS found
    ''').getSingle();
    if (!hasKnownGenerated.read<bool>('found')) return;
    final digest = (await sha256.bind(file.openRead()).single).toString();
    await requireOriginalDigest(digest);
  }

  Future<void> requireOriginalDigest(String digest) async {
    final match = await db
        .customSelect(
          '''
      SELECT 1 AS found FROM results WHERE sha256 = ?1
        AND type IN ($_resultTypesSql)
      UNION ALL SELECT 1 FROM settings s JOIN media m ON s.key = '$digestPrefix' || m.id
        WHERE s.value = ?1 AND m.ai_origin IS NOT NULL
      LIMIT 1
    ''',
          variables: [Variable.withString(digest)],
        )
        .getSingleOrNull();
    if (match != null) {
      throw const FormatException(
        'AI-generated media is excluded from analysis.',
      );
    }
  }

  static final _resultTypesSql =
      generatedResultTypes.map((type) => "'$type'").join(',');

  Future<void> requireOriginalBytes(List<int> bytes) =>
      requireOriginalDigest(sha256.convert(bytes).toString());

  Future<void> addToAlbum(int mediaId, int personId) =>
      db.transaction(() async {
        final media = await (db.select(
          db.media,
        )..where((m) => m.id.equals(mediaId))).getSingleOrNull();
        if (media?.aiOrigin == null) return;
        await db
            .into(db.mediaAlbumLinks)
            .insert(
              MediaAlbumLinksCompanion.insert(
                mediaId: mediaId,
                personId: personId,
              ),
              mode: InsertMode.insertOrIgnore,
            );
      });

  Future<void> registerStudioExport(String assetId, ResultRow result) async {
    final removed = await db.transaction(() async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await db
          .into(db.media)
          .insert(
            MediaCompanion.insert(
              assetId: assetId,
              kind: result.mime.startsWith('video/') ? 'video' : 'photo',
              takenAt: Value(now),
              aiOrigin: const Value('studio'),
              scanStatus: const Value('skipped'),
            ),
            mode: InsertMode.insertOrIgnore,
          );
      final media = await (db.select(
        db.media,
      )..where((m) => m.assetId.equals(assetId))).getSingle();
      final faces = await _exclude(media.id, 'studio');
      await db.putSetting('$digestPrefix${media.id}', result.sha256);
      final personId = result.personId;
      if (personId != null &&
          await (db.select(
                db.persons,
              )..where((p) => p.id.equals(personId))).getSingleOrNull() !=
              null) {
        await addToAlbum(media.id, personId);
      }
      return faces;
    });
    if (removed.isNotEmpty) await index?.remove(removed);
  }

  Future<void> mark(int mediaId, {bool studio = false, File? original}) async {
    String? digest;
    if (original != null) {
      try {
        digest = (await sha256.bind(original.openRead()).single).toString();
      } on FileSystemException {
        // The media ID will still carry the exclusion.
      }
    }
    final removed = await db.transaction(() async {
      final faces = await _exclude(mediaId, studio ? 'studio' : 'manual');
      if (digest != null) await db.putSetting('$digestPrefix$mediaId', digest);
      return faces;
    });
    if (removed.isNotEmpty) await index?.remove(removed);
  }

  Future<void> unmark(int mediaId) async {
    await (db.update(
      db.media,
    )..where((m) => m.id.equals(mediaId) & m.aiOrigin.equals('manual'))).write(
      const MediaCompanion(
        aiOrigin: Value(null),
        scanStatus: Value('pending'),
        scanVersion: Value(0),
      ),
    );
  }

  Future<List<int>> _exclude(int mediaId, String origin) async {
    final media = await (db.select(
      db.media,
    )..where((m) => m.id.equals(mediaId))).getSingleOrNull();
    if (media == null || media.aiOrigin == 'studio' || media.aiOrigin == origin) {
      return [];
    }
    final vars = [Variable.withInt(mediaId)];
    final faces = await (db.select(
      db.faces,
    )..where((f) => f.mediaId.equals(mediaId))).get();

    const removedDetections = '''
      ((d.kind = 'f' AND d.ref_id IN (SELECT id FROM faces WHERE media_id = ?1))
      OR (d.kind = 'b' AND d.ref_id IN (SELECT id FROM bodies WHERE media_id = ?1)))
    ''';
    // A real duplicate may reference a crop measured in this file. Remember its
    // album and let the original pixels supply fresh evidence on the next scan.
    await db.customInsert(
      '''
      INSERT OR IGNORE INTO media_album_links (media_id, person_id)
      SELECT media_id, person_id FROM (
        SELECT d.media_id, COALESCE(f.person_id, ${bodyOwner('b', 'bf')}) AS person_id
          FROM media_detections d
          LEFT JOIN faces f ON d.kind = 'f' AND f.id = d.ref_id
          LEFT JOIN bodies b ON d.kind = 'b' AND b.id = d.ref_id
          LEFT JOIN faces bf ON bf.id = b.face_id
          WHERE d.media_id = ?1 OR $removedDetections
        UNION ALL SELECT f.media_id, f.person_id FROM faces f WHERE f.media_id = ?1
        UNION ALL SELECT b.media_id, ${bodyOwner('b', 'f')} FROM bodies b
          LEFT JOIN faces f ON f.id = b.face_id WHERE b.media_id = ?1
      ) WHERE person_id IS NOT NULL
    ''',
      variables: vars,
      updates: {db.mediaAlbumLinks},
    );
    await db.customUpdate(
      '''
      DELETE FROM settings WHERE key IN (
        SELECT 'video.job.' || d.media_id FROM media_detections d WHERE $removedDetections
        UNION SELECT 'video.local.' || d.media_id FROM media_detections d WHERE $removedDetections
      )
    ''',
      variables: vars,
      updates: {db.settings},
    );
    await db.customUpdate(
      '''
      UPDATE media SET scan_status = 'pending', scan_attempts = 0, scan_version = 0,
        last_scanned_frame = 0, scan_error = NULL
      WHERE ai_origin IS NULL AND id != ?1
        AND id IN (SELECT d.media_id FROM media_detections d WHERE $removedDetections)
    ''',
      variables: vars,
      updates: {db.media},
    );
    await db.customUpdate(
      '''
      DELETE FROM review_groups WHERE EXISTS (
        SELECT 1 FROM json_each(review_groups.face_ids) j JOIN faces f ON f.id = j.value
        WHERE f.media_id = ?1
      )
    ''',
      variables: vars,
      updates: {db.reviewGroups},
    );
    await db.customUpdate(
      '''
      DELETE FROM media_detections AS d WHERE d.media_id = ?1 OR $removedDetections
    ''',
      variables: vars,
      updates: {db.mediaDetections},
    );
    await (db.delete(
      db.characterSamples,
    )..where((s) => s.mediaId.equals(mediaId))).go();
    await (db.delete(
      db.sensitiveRegions,
    )..where((s) => s.mediaId.equals(mediaId))).go();
    await (db.delete(
      db.equipmentObjects,
    )..where((e) => e.mediaId.equals(mediaId))).go();
    await (db.delete(
      db.equipmentPhotos,
    )..where((e) => e.mediaId.equals(mediaId))).go();
    await db.customUpdate(
      'DELETE FROM body_marks WHERE source_body_id IN (SELECT id FROM bodies WHERE media_id = ?)',
      variables: vars,
      updates: {db.bodyMarks},
    );
    await db.customUpdate(
      '''
      DELETE FROM body_clusters WHERE id IN (
        SELECT chest_cluster_id FROM bodies WHERE media_id = ?1
        UNION SELECT buttocks_cluster_id FROM bodies WHERE media_id = ?1
      )
    ''',
      variables: vars,
      updates: {db.bodyClusters, db.bodies},
    );
    await (db.delete(db.bodies)..where((b) => b.mediaId.equals(mediaId))).go();
    await (db.delete(db.faces)..where((f) => f.mediaId.equals(mediaId))).go();
    final owners = {for (final face in faces) ?face.personId};
    if (owners.isNotEmpty) {
      await (db.delete(
        db.reviewDuplicates,
      )..where((r) => r.personA.isIn(owners) | r.personB.isIn(owners))).go();
      await (db.delete(
        db.reviewBodyLinks,
      )..where((r) => r.personId.isIn(owners))).go();
      await (db.update(db.bodies)..where(
            (b) =>
                b.personId.isIn(owners) &
                b.faceId.isNull() &
                b.linkMethod.isIn([
                  'weak_face',
                  'face_body',
                  'appearance',
                  'event_outfit',
                ]),
          ))
          .write(
            const BodiesCompanion(
              personId: Value(null),
              linkMethod: Value(null),
              linkConfidence: Value(null),
            ),
          );
    }
    final keys = [
      'video.job.$mediaId',
      'video.local.$mediaId',
      'pose.matches.version',
      'areas.matches.version',
      for (final owner in owners) ...[
        'identity_bundle_$owner',
        identityBundleSourcesKey(owner),
      ],
    ];
    await db.customUpdate(
      "DELETE FROM settings WHERE key IN (${List.filled(keys.length, '?').join(',')}) OR key LIKE ?",
      variables: [
        for (final key in keys) Variable.withString(key),
        Variable.withString('$actionFramePrefix$mediaId.%'),
      ],
      updates: {db.settings},
    );
    await (db.update(db.media)..where((m) => m.id.equals(mediaId))).write(
      MediaCompanion(
        aiOrigin: Value(origin),
        scanStatus: const Value('skipped'),
        scanError: const Value(null),
        scanVersion: const Value(0),
        lastScannedFrame: const Value(0),
        isSensitive: const Value(false),
        sensitiveVersion: const Value(0),
        garmentVersion: const Value(0),
        bodyEmbeddingVersion: const Value(0),
      ),
    );
    if (faces.isNotEmpty) {
      await db.putSetting(
        PeopleRepository.feedbackRevisionKey,
        DateTime.now().microsecondsSinceEpoch.toString(),
      );
    }
    return [for (final f in faces) f.id];
  }
}
