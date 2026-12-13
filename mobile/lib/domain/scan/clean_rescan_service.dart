import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../../data/api/dtos/embedding.dart';
import '../../data/db/app_database.dart';
import '../../data/files/file_store.dart';
import '../../data/index/embedding_index.dart';
import '../corrections/body_link_guard.dart';
import '../../data/repositories/kind_corrections.dart' show sameDetectionBox;
import '../grouping/grouping_config.dart';
import '../grouping/grouping_inputs.dart'
    show FaceVector, activeEmbeddingModel, robustPersonModel;
import 'drawn_faces.dart';

/// Summary shown in the Clean Rescan confirmation dialog before wiping old detections.
class CleanRescanPreview {
  const CleanRescanPreview({
    required this.namedPeople,
    required this.namedCharacters,
    required this.confirmedAnchors,
    required this.totalMedia,
    required this.hasRunningWork,
  });

  final int namedPeople;
  final int namedCharacters;
  final int confirmedAnchors;
  final int totalMedia;
  final bool hasRunningWork;
}

/// Persisted Golden Seed embedding model for a preserved named person or character.
class CleanRescanSeed {
  const CleanRescanSeed({
    required this.personId,
    required this.kind,
    required this.proto,
    required this.members,
    this.protoV2,
    this.membersV2,
    required this.count,
  });

  final int personId;
  final String kind;
  final Float32List proto;
  final List<Float32List> members;
  final Float32List? protoV2;
  final List<Float32List>? membersV2;
  final int count;

  Map<String, Object?> toJson() => {
    'kind': kind,
    'proto': _encodeFloat32(proto),
    'members': [for (final m in members) _encodeFloat32(m)],
    if (protoV2 != null) 'proto_v2': _encodeFloat32(protoV2!),
    if (membersV2 != null && membersV2!.isNotEmpty)
      'members_v2': [for (final m in membersV2!) _encodeFloat32(m)],
    'count': count,
  };

  static CleanRescanSeed? fromJson(int personId, Map<String, dynamic> map) {
    final kind = map['kind'];
    final protoRaw = map['proto'];
    final membersRaw = map['members'];
    final countRaw = map['count'];
    if (kind is! String ||
        protoRaw is! String ||
        membersRaw is! List ||
        countRaw is! num) {
      return null;
    }
    final proto = _decodeFloat32(protoRaw);
    if (proto == null) return null;
    final members = <Float32List>[];
    for (final item in membersRaw) {
      if (item is String) {
        final vec = _decodeFloat32(item);
        if (vec != null) members.add(vec);
      }
    }
    if (members.isEmpty) return null;
    final protoV2Raw = map['proto_v2'];
    final protoV2 = protoV2Raw is String ? _decodeFloat32(protoV2Raw) : null;
    final membersV2Raw = map['members_v2'];
    List<Float32List>? membersV2;
    if (membersV2Raw is List) {
      final parsed = <Float32List>[];
      for (final item in membersV2Raw) {
        if (item is String) {
          final vec = _decodeFloat32(item);
          if (vec != null) parsed.add(vec);
        }
      }
      if (parsed.isNotEmpty) membersV2 = parsed;
    }
    return CleanRescanSeed(
      personId: personId,
      kind: kind,
      proto: proto,
      members: members,
      protoV2: protoV2,
      membersV2: membersV2,
      count: countRaw.toInt(),
    );
  }
}

/// Persisted confirmed face or manual body bounding-box anchor on an asset.
class CleanRescanAnchor {
  const CleanRescanAnchor({
    required this.personId,
    required this.kind,
    required this.part,
    this.frame,
    this.ts,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
  });

  final int personId;
  final String kind;
  final String part; // 'face' | 'body'
  final int? frame;
  final int? ts;
  final double x;
  final double y;
  final double w;
  final double h;

  Map<String, Object?> toJson() => {
    'personId': personId,
    'kind': kind,
    'part': part,
    if (frame != null) 'frame': frame,
    if (ts != null) 'ts': ts,
    'x': x,
    'y': y,
    'w': w,
    'h': h,
  };

  static CleanRescanAnchor? fromJson(Map<String, dynamic> map) {
    final pid = map['personId'];
    final kind = map['kind'];
    final part = map['part'];
    final x = map['x'];
    final y = map['y'];
    final w = map['w'];
    final h = map['h'];
    if (pid is! num ||
        kind is! String ||
        (part != 'face' && part != 'body') ||
        x is! num ||
        y is! num ||
        w is! num ||
        h is! num) {
      return null;
    }
    return CleanRescanAnchor(
      personId: pid.toInt(),
      kind: kind,
      part: part,
      frame: (map['frame'] as num?)?.toInt(),
      ts: (map['ts'] as num?)?.toInt(),
      x: x.toDouble(),
      y: y.toDouble(),
      w: w.toDouble(),
      h: h.toDouble(),
    );
  }
}

/// Crash-safe full clean rescan from scratch that wipes all stale detections and
/// provisional clusters while preserving every named person/character, group,
/// LoRA, dataset, studio result, tattoo (`body_marks`), outfit/pose category,
/// and confirmed face/body anchor using durable Golden Seed embeddings.
///
/// Zero Drift schema bump (stays v24): all state lives in `settings['clean_rescan.*']`
/// and `FileStore` folder `avatar_seed/`.
class CleanRescanService {
  CleanRescanService(
    this._db,
    this._files, {
    this.index,
    this.onCachesInvalidated,
  });

  final AppDatabase _db;
  final FileStore _files;
  final EmbeddingIndex? index;
  final void Function()? onCachesInvalidated;

  static const keyPrefix = 'clean_rescan.';
  static const activeKey = 'clean_rescan.active';
  static const seedsKey = 'clean_rescan.seeds.v1';
  static const anchorsKey = 'clean_rescan.anchors.v1';
  static const avatarPrefix = 'clean_rescan.avatar.';
  static const avatarSeedFolder = 'avatar_seed';
  static const _seedCap = 32;

  static Future<bool> isActive(AppDatabase db) async =>
      (await db.setting(activeKey)) == 'true';

  static Stream<bool> watchActive(AppDatabase db) =>
      (db.select(db.settings)..where((s) => s.key.equals(activeKey)))
          .watchSingleOrNull()
          .map((row) => row?.value == 'true')
          .distinct();

  /// Loads persisted Golden Seed models (optionally filtered by [kind]).
  static Future<Map<int, CleanRescanSeed>> loadSeeds(
    AppDatabase db, {
    String? kind,
  }) async {
    if (!await isActive(db)) return const {};
    final raw = await db.setting(seedsKey);
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return const {};
      final out = <int, CleanRescanSeed>{};
      for (final entry in decoded.entries) {
        final pid = int.tryParse(entry.key);
        if (pid == null || entry.value is! Map<String, dynamic>) continue;
        final seed = CleanRescanSeed.fromJson(
          pid,
          entry.value as Map<String, dynamic>,
        );
        if (seed == null) continue;
        if (kind != null && seed.kind != kind) continue;
        out[pid] = seed;
      }
      return out;
    } on FormatException {
      return const {};
    }
  }

  /// Preview exact counts preserved and items to be rescanned.
  Future<CleanRescanPreview> preview({bool hasRunningWork = false}) async {
    final namedRows = await _db
        .customSelect(
          "SELECT kind, COUNT(*) AS n FROM persons "
          "WHERE TRIM(COALESCE(name, '')) != '' GROUP BY kind",
          readsFrom: {_db.persons},
        )
        .get();
    var namedPeople = 0;
    var namedCharacters = 0;
    for (final row in namedRows) {
      final k = row.read<String>('kind');
      final n = row.read<int>('n');
      if (k == 'character') {
        namedCharacters = n;
      } else if (k == 'person') {
        namedPeople = n;
      }
    }

    final preservedIds = await _findPreservedPersonIds();
    var confirmedAnchors = 0;
    if (preservedIds.isNotEmpty) {
      final idList = jsonEncode(preservedIds.toList());
      final faceCount = (await _db
              .customSelect(
                "SELECT COUNT(*) AS n FROM face_confirmations c "
                "JOIN faces f ON f.id = c.face_id AND f.person_id = c.person_id "
                "JOIN media m ON m.id = f.media_id "
                "JOIN media_detections d ON d.kind = 'f' AND d.ref_id = f.id "
                "WHERE m.ai_origin IS NULL "
                "AND f.person_id IN (SELECT value FROM json_each(?))",
                variables: [Variable.withString(idList)],
                readsFrom: {
                  _db.faceConfirmations,
                  _db.faces,
                  _db.media,
                  _db.mediaDetections,
                },
              )
              .getSingle())
          .read<int>('n');
      final bodyCount = (await _db
              .customSelect(
                "SELECT COUNT(*) AS n FROM bodies b "
                "JOIN media m ON m.id = b.media_id "
                "JOIN media_detections d ON d.kind = 'b' AND d.ref_id = b.id "
                "WHERE b.link_method = 'manual' AND b.hidden = 0 "
                "AND (b.ownership IS NULL OR b.ownership != 'none') "
                "AND m.ai_origin IS NULL "
                "AND b.person_id IN (SELECT value FROM json_each(?))",
                variables: [Variable.withString(idList)],
                readsFrom: {_db.bodies, _db.media, _db.mediaDetections},
              )
              .getSingle())
          .read<int>('n');
      confirmedAnchors = faceCount + bodyCount;
    }

    // If a clean rescan is already active, include any still-pending saved anchors.
    if (await isActive(_db)) {
      final existingAnchors = await _loadAnchorsMap(_db);
      for (final list in existingAnchors.values) {
        confirmedAnchors += list.length;
      }
    }

    final totalMedia = (await _db
            .customSelect(
              "SELECT COUNT(*) AS n FROM media WHERE ai_origin IS NULL",
              readsFrom: {_db.media},
            )
            .getSingle())
        .read<int>('n');

    return CleanRescanPreview(
      namedPeople: namedPeople,
      namedCharacters: namedCharacters,
      confirmedAnchors: confirmedAnchors,
      totalMedia: totalMedia,
      hasRunningWork: hasRunningWork,
    );
  }

  /// Snapshots Golden Seeds, cover crops, and confirmed anchors for all preserved
  /// identities, then atomically wipes stale detections/provisional clusters and
  /// resets all non-AI media rows to `pending`.
  Future<void> prepareCleanRescan() async {
    // Step A: Find all identities to preserve.
    final preservedIds = await _findPreservedPersonIds();
    final existingSeeds = await loadSeeds(_db);
    final existingAnchors = await _loadAnchorsMap(_db);

    // Step B: Build Golden Seed models & copy avatar covers before purging crops.
    final seeds = <int, CleanRescanSeed>{};
    final avatarPaths = <int, String>{};
    final personModelId = await activeEmbeddingModel(_db, 'person');
    final charModelId = await activeEmbeddingModel(_db, 'character');

    if (preservedIds.isNotEmpty) {
      final idList = jsonEncode(preservedIds.toList());
      final personRows = await _db
          .customSelect(
            "SELECT id, kind, avatar_face_id FROM persons "
            "WHERE id IN (SELECT value FROM json_each(?)) ORDER BY id",
            variables: [Variable.withString(idList)],
            readsFrom: {_db.persons},
          )
          .get();

      for (final pRow in personRows) {
        final pid = pRow.read<int>('id');
        final kind = pRow.read<String>('kind');
        final avatarFaceId = pRow.readNullable<int>('avatar_face_id');
        final minPx = kind == 'character'
            ? groupingMinCharacterFacePx
            : groupingMinFacePx;
        final dim = kind == 'character' ? characterEmbeddingDim : embeddingDim;
        final modelFilter = kind == 'character' ? charModelId : personModelId;

        final faceRows = await _db
            .customSelect(
              "SELECT id, quality_score, embedding, glint_embedding, glint_model_id, crop_path, "
              "EXISTS (SELECT 1 FROM face_confirmations c "
              "  WHERE c.face_id = faces.id AND c.person_id = faces.person_id) AS confirmed "
              "FROM faces "
              "WHERE person_id = ?1 AND face_px >= ?2 AND hidden = 0 "
              "  AND (ownership IS NULL OR ownership != 'none') "
              "  AND (?3 IS NULL OR model_id = ?3) "
              "  AND NOT EXISTS (SELECT 1 FROM review_doubtful d "
              "    WHERE d.face_id = faces.id AND d.person_id = faces.person_id) "
              "ORDER BY quality_score DESC, id ASC",
              variables: [
                Variable.withInt(pid),
                Variable.withReal(minPx),
                Variable<String>(modelFilter),
              ],
              readsFrom: {
                _db.faces,
                _db.faceConfirmations,
                _db.reviewDoubtful,
              },
            )
            .get();

        final faces = <FaceVector>[];
        final trusted = <int>{};
        final facesV2 = <FaceVector>[];
        final trustedV2 = <int>{};

        for (final r in faceRows) {
          final v = _parseVector(r.read<Uint8List>('embedding'), dim, kind);
          final quality = r.read<double>('quality_score');
          if (v == null || !quality.isFinite) continue;
          final isConfirmed = r.read<bool>('confirmed');
          if (isConfirmed) trusted.add(faces.length);
          faces.add(FaceVector(v, quality));
          if (kind == 'person') {
            final v2 = _parseVectorV2(
              r.readNullable<Uint8List>('glint_embedding'),
              r.readNullable<String>('glint_model_id'),
            );
            if (v2 != null) {
              if (isConfirmed) trustedV2.add(facesV2.length);
              facesV2.add(FaceVector(v2, quality));
            }
          }
        }

        if (faces.isNotEmpty) {
          final v1Model = robustPersonModel(
            pid,
            faces,
            cap: _seedCap,
            trusted: trusted,
            trimFloor: 0.22,
          );
          final v2Model = facesV2.isNotEmpty
              ? robustPersonModel(
                  pid,
                  facesV2,
                  cap: _seedCap,
                  trusted: trustedV2,
                  trimFloor: 0.22,
                )
              : null;
          seeds[pid] = CleanRescanSeed(
            personId: pid,
            kind: kind,
            proto: v1Model.proto,
            members: v1Model.members,
            protoV2: v2Model?.proto,
            membersV2: v2Model?.members,
            count: v1Model.count,
          );
        } else if (existingSeeds.containsKey(pid)) {
          // Re-running clean rescan mid-progress: keep previously snapshotted seed.
          seeds[pid] = existingSeeds[pid]!;
        }

        // Copy best avatar crop into avatar_seed/<pid>.jpg.
        final copied = await _copyAvatarSeed(pid, avatarFaceId);
        if (copied != null) {
          avatarPaths[pid] = copied;
        }
      }
    }

    // Step C: Collect confirmed face & manual body anchors keyed by asset_id.
    final anchors = <String, List<CleanRescanAnchor>>{};
    for (final entry in existingAnchors.entries) {
      final kept = [
        for (final a in entry.value)
          if (preservedIds.contains(a.personId)) a,
      ];
      if (kept.isNotEmpty) anchors[entry.key] = kept;
    }

    if (preservedIds.isNotEmpty) {
      final idList = jsonEncode(preservedIds.toList());
      final confirmedFaces = await _db
          .customSelect(
            "SELECT m.asset_id, f.person_id, f.kind, f.frame_number, f.timestamp_ms, "
            "  d.x, d.y, d.w, d.h "
            "FROM face_confirmations c "
            "JOIN faces f ON f.id = c.face_id AND f.person_id = c.person_id "
            "JOIN media m ON m.id = f.media_id "
            "JOIN media_detections d ON d.kind = 'f' AND d.ref_id = f.id "
            "WHERE m.ai_origin IS NULL "
            "  AND f.person_id IN (SELECT value FROM json_each(?))",
            variables: [Variable.withString(idList)],
            readsFrom: {
              _db.faceConfirmations,
              _db.faces,
              _db.media,
              _db.mediaDetections,
            },
          )
          .get();
      for (final r in confirmedFaces) {
        final assetId = r.read<String>('asset_id');
        (anchors[assetId] ??= []).add(
          CleanRescanAnchor(
            personId: r.read<int>('person_id'),
            kind: r.read<String>('kind'),
            part: 'face',
            frame: r.readNullable<int>('frame_number'),
            ts: r.readNullable<int>('timestamp_ms'),
            x: r.read<double>('x'),
            y: r.read<double>('y'),
            w: r.read<double>('w'),
            h: r.read<double>('h'),
          ),
        );
      }

      final manualBodies = await _db
          .customSelect(
            "SELECT m.asset_id, b.person_id, b.kind, b.frame_number, b.timestamp_ms, "
            "  d.x, d.y, d.w, d.h "
            "FROM bodies b "
            "JOIN media m ON m.id = b.media_id "
            "JOIN media_detections d ON d.kind = 'b' AND d.ref_id = b.id "
            "WHERE b.link_method = 'manual' AND b.hidden = 0 "
            "  AND (b.ownership IS NULL OR b.ownership != 'none') "
            "  AND m.ai_origin IS NULL "
            "  AND b.person_id IN (SELECT value FROM json_each(?))",
            variables: [Variable.withString(idList)],
            readsFrom: {_db.bodies, _db.media, _db.mediaDetections},
          )
          .get();
      for (final r in manualBodies) {
        final assetId = r.read<String>('asset_id');
        (anchors[assetId] ??= []).add(
          CleanRescanAnchor(
            personId: r.read<int>('person_id'),
            kind: r.read<String>('kind'),
            part: 'body',
            frame: r.readNullable<int>('frame_number'),
            ts: r.readNullable<int>('timestamp_ms'),
            x: r.read<double>('x'),
            y: r.read<double>('y'),
            w: r.read<double>('w'),
            h: r.read<double>('h'),
          ),
        );
      }
    }

    // Step D: Atomic transaction — persist seeds/anchors, wipe derived tables, reset media.
    final seedsJson = jsonEncode({
      for (final entry in seeds.entries) '${entry.key}': entry.value.toJson(),
    });
    final anchorsJson = jsonEncode({
      for (final entry in anchors.entries)
        entry.key: [for (final a in entry.value) a.toJson()],
    });

    await _db.transaction(() async {
      await _db.putSetting(seedsKey, seedsJson);
      await _db.putSetting(anchorsKey, anchorsJson);
      await _db.customStatement(
        "DELETE FROM settings WHERE key LIKE '$avatarPrefix%'",
      );
      for (final entry in avatarPaths.entries) {
        await _db.putSetting('$avatarPrefix${entry.key}', entry.value);
      }
      await _db.putSetting(activeKey, 'true');

      // Clear avatar_face_id before deleting faces so no dangling ref exists.
      await _db.customUpdate(
        'UPDATE persons SET avatar_face_id = NULL',
        updates: {_db.persons},
      );

      // Delete review & derived tables in FK-safe order.
      for (final table in const [
        'review_matches',
        'review_groups',
        'review_duplicates',
        'review_body_links',
        'review_snoozes',
        'review_doubtful',
        'body_pose_matches',
        'body_outfit_matches',
        'body_pose_features',
        'body_pose_tags',
        'pose_auto_cluster_members',
        'pose_auto_clusters',
        'body_pose_semantics',
        'body_garment_tags',
        'sensitive_regions',
        'equipment_photos',
      ]) {
        await _db.customStatement('DELETE FROM $table');
      }
      await _db.customStatement(
        "DELETE FROM equipment_objects WHERE state = 'suggested'",
      );
      for (final table in const [
        'face_confirmations',
        'face_rejections',
        'body_rejections',
        'body_distinct',
        'identity_set_faces',
        'media_detections',
        'bodies',
        'body_clusters',
        'faces',
        'character_samples',
        'character_identities',
      ]) {
        await _db.customStatement('DELETE FROM $table');
      }

      // Delete unpreserved (provisional/unnamed) persons only.
      if (preservedIds.isEmpty) {
        await _db.customUpdate('DELETE FROM persons', updates: {_db.persons});
      } else {
        await _db.customUpdate(
          'DELETE FROM persons WHERE id NOT IN (SELECT value FROM json_each(?))',
          variables: [Variable.withString(jsonEncode(preservedIds.toList()))],
          updates: {_db.persons},
        );
      }

      // Delete stale scan/video/upgrade/pose-cache settings.
      await _db.customStatement('''
        DELETE FROM settings WHERE
          key LIKE 'video.job.%' OR
          key LIKE 'video.local.%' OR
          key LIKE 'video.coverage.%' OR
          key LIKE 'video.detail.%' OR
          key LIKE 'action.frame.%' OR
          key LIKE 'scan.identity_rescan.%' OR
          key LIKE 'scan.face_refresh.%' OR
          key IN ('pose.clusters.version', 'pose.index.version', 'organize.pending_sync.v1')
      ''');

      // Reset all non-AI media rows to pending so every photo & video rescans from scratch.
      await _db.customUpdate(
        '''
        UPDATE media
        SET scan_status = 'pending',
            scan_version = 0,
            last_scanned_frame = 0,
            scanned_at = NULL,
            scan_attempts = 0,
            scan_error = NULL,
            sensitive_version = 0,
            is_sensitive = 0,
            body_embedding_version = 0,
            garment_version = 0
        WHERE ai_origin IS NULL
        ''',
        updates: {_db.media},
      );
    });

    // Notify Drift stream listeners for tables cleared via customStatement.
    _db.markTablesUpdated({
      _db.persons,
      _db.faces,
      _db.bodies,
      _db.media,
      _db.mediaDetections,
      _db.faceConfirmations,
      _db.reviewMatches,
      _db.reviewGroups,
      _db.reviewDuplicates,
      _db.reviewBodyLinks,
      _db.reviewDoubtful,
      _db.sensitiveRegions,
      _db.settings,
    });

    // Step E: Clear in-memory caches and old face/body crops ONLY.
    await index?.clear();
    onCachesInvalidated?.call();
    await _deleteCropSubfolder(FileStore.facesFolder);
    await _deleteCropSubfolder(FileStore.bodiesFolder);
  }

  /// Re-attaches saved confirmed face & manual body anchors for [media] right
  /// after fresh detections are stored during a clean rescan.
  static Future<int> applyAnchorsForMedia(
    AppDatabase db,
    MediaRow media, {
    int? frameNumber,
    int? timestampMs,
    required int now,
  }) async {
    if (!await isActive(db)) return 0;
    final allAnchors = await _loadAnchorsMap(db);
    final list = allAnchors[media.assetId];
    if (list == null || list.isEmpty) return 0;

    final found = await db
        .customSelect(
          '''SELECT d.kind AS part, d.ref_id, d.x, d.y, d.w, d.h,
               CASE d.kind WHEN 'f' THEN (SELECT kind FROM faces WHERE id = d.ref_id)
                           ELSE (SELECT kind FROM bodies WHERE id = d.ref_id) END AS row_kind
             FROM media_detections d WHERE d.media_id = ? AND d.frame_number IS ?''',
          variables: [Variable.withInt(media.id), Variable<int>(frameNumber)],
          readsFrom: {db.mediaDetections, db.faces, db.bodies},
        )
        .get();
    if (found.isEmpty) return 0;

    var applied = 0;
    final remaining = <CleanRescanAnchor>[];
    final usedDetections = <String>{};

    for (final anchor in list) {
      if (!_anchorMatchesTime(anchor, frameNumber, timestampMs)) {
        remaining.add(anchor);
        continue;
      }
      final person = await (db.select(
        db.persons,
      )..where((p) => p.id.equals(anchor.personId))).getSingleOrNull();
      if (person == null) {
        // Target person was deleted: drop anchor.
        continue;
      }
      final partCode = anchor.part == 'face' ? 'f' : 'b';
      final box = (x: anchor.x, y: anchor.y, w: anchor.w, h: anchor.h);
      var matched = false;

      for (final d in found) {
        final dPart = d.read<String>('part');
        final refId = d.read<int>('ref_id');
        final detKey = '$dPart:$refId';
        if (usedDetections.contains(detKey)) continue;
        if (dPart != partCode ||
            d.readNullable<String>('row_kind') != person.kind) {
          continue;
        }
        final seen = (
          x: d.read<double>('x'),
          y: d.read<double>('y'),
          w: d.read<double>('w'),
          h: d.read<double>('h'),
        );
        if (!sameDetectionBox(box, seen, anchor.part)) continue;

        final idVar = Variable.withInt(refId);
        final pidVar = Variable.withInt(person.id);
        if (partCode == 'f') {
          await db.customUpdate(
            'UPDATE faces SET person_id = ?, review_dismissed = 0 WHERE id = ?',
            variables: [pidVar, idVar],
            updates: {db.faces},
          );
          await db.customInsert(
            'INSERT INTO face_confirmations (face_id, person_id, confirmed_at) '
            'VALUES (?, ?, ?) '
            'ON CONFLICT(face_id) DO UPDATE SET person_id = excluded.person_id, confirmed_at = excluded.confirmed_at',
            variables: [idVar, pidVar, Variable.withInt(now)],
            updates: {db.faceConfirmations},
          );
          await db.customUpdate(
            'DELETE FROM review_matches WHERE face_id = ?',
            variables: [idVar],
            updates: {db.reviewMatches},
          );
          usedDetections.add(detKey);
          matched = true;
          applied++;
          break;
        } else {
          final bodyRow = await (db.select(
            db.bodies,
          )..where((b) => b.id.equals(refId))).getSingleOrNull();
          if (bodyRow != null &&
              bodyRow.ownership != 'none' &&
              !bodyRow.hidden) {
            // Never overwrite a body whose detected face belongs to a different person.
            if (bodyRow.faceId != null) {
              final linkedFace = await (db.select(
                db.faces,
              )..where((f) => f.id.equals(bodyRow.faceId!))).getSingleOrNull();
              if (linkedFace != null && linkedFace.personId != null) {
                if (linkedFace.personId != person.id) {
                  continue;
                }
                // Already cleanly linked via its face to the same person; no stale manual override needed.
                usedDetections.add(detKey);
                matched = true;
                applied++;
                break;
              }
            }
            await BodyLinkGuard(db).onManualLink(bodyRow.id, person.id);
            await db.customUpdate(
              "UPDATE bodies SET person_id = ?, link_method = 'manual', link_confidence = NULL WHERE id = ?",
              variables: [pidVar, idVar],
              updates: {db.bodies},
            );
            usedDetections.add(detKey);
            matched = true;
            applied++;
            break;
          }
        }
      }

      if (!matched) {
        remaining.add(anchor);
      }
    }

    if (applied > 0 || remaining.length != list.length) {
      if (remaining.isEmpty) {
        allAnchors.remove(media.assetId);
      } else {
        allAnchors[media.assetId] = remaining;
      }
      await db.putSetting(
        anchorsKey,
        jsonEncode({
          for (final entry in allAnchors.entries)
            entry.key: [for (final a in entry.value) a.toJson()],
        }),
      );
    }
    return applied;
  }

  /// Retires all temporary Golden Seed data and avatar seed copies once the
  /// full clean rescan completes with zero pending/failed items.
  static Future<void> complete(AppDatabase db, FileStore files) async {
    await db.transaction(() async {
      await db.customUpdate(
        "DELETE FROM settings WHERE key LIKE '$keyPrefix%'",
        updates: {db.settings},
      );
    });
    final seedDir = Directory(p.join(files.root.path, avatarSeedFolder));
    try {
      if (await seedDir.exists()) {
        await seedDir.delete(recursive: true);
      }
    } on FileSystemException {
      // Best-effort cleanup; StorageSweeper will catch any leftovers.
    }
  }

  Future<Set<int>> _findPreservedPersonIds() async {
    final rows = await _db
        .customSelect(
          '''
          SELECT id FROM persons WHERE TRIM(COALESCE(name, '')) != ''
          UNION SELECT person_id FROM datasets WHERE person_id IS NOT NULL
          UNION SELECT person_id FROM loras WHERE person_id IS NOT NULL
          UNION SELECT person_id FROM results WHERE person_id IS NOT NULL
          UNION SELECT person_id FROM body_marks WHERE person_id IS NOT NULL
          UNION SELECT person_id FROM outfit_categories WHERE person_id IS NOT NULL
          UNION SELECT person_id FROM identity_sets WHERE person_id IS NOT NULL
          UNION SELECT person_id FROM jobs WHERE person_id IS NOT NULL
          ''',
          readsFrom: {
            _db.persons,
            _db.datasets,
            _db.loras,
            _db.results,
            _db.bodyMarks,
            _db.outfitCategories,
            _db.identitySets,
            _db.jobs,
          },
        )
        .get();
    return {for (final r in rows) r.read<int>('id')};
  }

  Future<String?> _copyAvatarSeed(int pid, int? avatarFaceId) async {
    String? sourceRel;
    if (avatarFaceId != null) {
      final row = await _db
          .customSelect(
            'SELECT crop_path FROM faces WHERE id = ? AND person_id = ? AND hidden = 0',
            variables: [Variable.withInt(avatarFaceId), Variable.withInt(pid)],
            readsFrom: {_db.faces},
          )
          .getSingleOrNull();
      sourceRel = row?.readNullable<String>('crop_path');
    }
    if (sourceRel == null || sourceRel.isEmpty) {
      final row = await _db
          .customSelect(
            'SELECT crop_path FROM faces WHERE person_id = ? AND crop_path IS NOT NULL AND hidden = 0 '
            'ORDER BY quality_score DESC, id ASC LIMIT 1',
            variables: [Variable.withInt(pid)],
            readsFrom: {_db.faces},
          )
          .getSingleOrNull();
      sourceRel = row?.readNullable<String>('crop_path');
    }
    final destRel = '$avatarSeedFolder/$pid.jpg';
    if (sourceRel == null || sourceRel.isEmpty) {
      // Already have a seed avatar from an earlier clean rescan? Keep it.
      final existing = _files.resolve(destRel);
      return await existing.exists() ? destRel : null;
    }
    try {
      final srcFile = _files.resolve(sourceRel);
      if (!await srcFile.exists()) {
        final existing = _files.resolve(destRel);
        return await existing.exists() ? destRel : null;
      }
      final bytes = await srcFile.readAsBytes();
      if (bytes.isEmpty) return null;
      return await _files.write(destRel, bytes);
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  Future<void> _deleteCropSubfolder(String folderName) async {
    final dir = Directory(p.join(_files.root.path, folderName));
    try {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } on FileSystemException {
      // Best-effort cleanup; remaining files are ignored and cleaned by StorageSweeper.
    }
  }

  static Future<Map<String, List<CleanRescanAnchor>>> _loadAnchorsMap(
    AppDatabase db,
  ) async {
    final raw = await db.setting(anchorsKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return {};
      final out = <String, List<CleanRescanAnchor>>{};
      for (final entry in decoded.entries) {
        if (entry.value is! List) continue;
        final parsed = <CleanRescanAnchor>[];
        for (final item in entry.value as List) {
          if (item is Map<String, dynamic>) {
            final anchor = CleanRescanAnchor.fromJson(item);
            if (anchor != null) parsed.add(anchor);
          }
        }
        if (parsed.isNotEmpty) out[entry.key] = parsed;
      }
      return out;
    } on FormatException {
      return {};
    }
  }

  static bool _anchorMatchesTime(
    CleanRescanAnchor anchor,
    int? frameNumber,
    int? timestampMs,
  ) {
    if (anchor.ts == null && timestampMs == null) {
      return anchor.frame == null ||
          frameNumber == null ||
          anchor.frame == frameNumber;
    }
    if (anchor.ts != null && timestampMs != null) {
      return (anchor.ts! - timestampMs).abs() <= 500;
    }
    if (anchor.frame != null && frameNumber != null) {
      return anchor.frame == frameNumber;
    }
    return false;
  }

  static Float32List? _parseVector(Uint8List blob, int dim, String kind) {
    try {
      final v = vectorFromBlob(blob);
      if (v.length != dim) return null;
      for (final x in v) {
        if (!x.isFinite) return null;
      }
      if (kind == 'person' && isDrawnFace(v)) return null;
      return v;
    } on FormatException {
      return null;
    }
  }

  static Float32List? _parseVectorV2(Uint8List? blob, String? modelId) {
    if (blob == null) return null;
    if (modelId != null && modelId != 'glintr100@1') return null;
    try {
      final v = vectorFromBlob(blob);
      if (v.length != embeddingDim) return null;
      for (final x in v) {
        if (!x.isFinite) return null;
      }
      return v;
    } on FormatException {
      return null;
    }
  }
}

String _encodeFloat32(Float32List vec) {
  final bytes = vec.buffer.asUint8List(vec.offsetInBytes, vec.lengthInBytes);
  return base64Encode(bytes);
}

Float32List? _decodeFloat32(String b64) {
  try {
    final bytes = base64Decode(b64);
    if (bytes.lengthInBytes % 4 != 0 || bytes.isEmpty) return null;
    final copy = Uint8List.fromList(bytes);
    final vec = copy.buffer.asFloat32List();
    for (final x in vec) {
      if (!x.isFinite) return null;
    }
    return vec;
  } on FormatException {
    return null;
  }
}
