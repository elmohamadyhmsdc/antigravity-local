/// Roadmap Phase 2: the cached pose descriptor of every body, the Tier-A chips and "find similar".
///
/// * The cache is `body_pose_features`; a row is (re)built when its `version` is old or the body is new,
///   and the scan store deletes the row when it rewrites a body's keypoints in place.
/// * `tags` holds the Tier-A tags as `,standing,frontal,` so `LIKE '%,standing,%'` matches whole tags.
/// * Heavy work (parsing, rules, scoring 50k descriptors) runs in a short-lived isolate with plain data;
///   the database is only touched on the calling isolate.
library;

import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:drift/drift.dart';

import '../../data/db/app_database.dart';
import 'outfit_palette.dart';
import 'pose_descriptor.dart';
import 'pose_geometry.dart';
import 'pose_rules.dart';

/// Bump when the rules or the descriptor change: every row is rebuilt.
const poseRulesVersion = poseFeatureVersion;

const _maxResults = 200;

typedef _Job = ({
  int id,
  String? kpts,
  int? w,
  int? h,
  String? extent,
  double? yaw,
  double? pitch,
  bool exposedChest,
  bool exposedButtocks,
});
typedef _Built = ({
  int id,
  Uint8List feature,
  int mask,
  String scaleSource,
  String tags,
  List<String> tagList,
});

String encodeTags(Iterable<String> tags) {
  final sorted = tags.toList()..sort();
  return sorted.isEmpty ? '' : ',${sorted.join(',')},';
}

List<String> decodeTags(String tags) => [
  for (final t in tags.split(','))
    if (t.isNotEmpty) t,
];

List<_Built> _build(List<_Job> jobs) {
  final out = <_Built>[];
  for (final j in jobs) {
    final pose = Pose.fromJson(
      j.kpts,
      j.w,
      j.h,
      extent: j.extent,
      faceYaw: j.yaw,
      facePitch: j.pitch,
    );
    if (pose == null) {
      out.add((
        id: j.id,
        feature: Uint8List(0),
        mask: 0,
        scaleSource: '',
        tags: '',
        tagList: const [],
      ));
      continue;
    }
    final feature = buildPoseFeature(pose);
    final tagSet = detailedPoseTags(
      pose,
      exposedChest: j.exposedChest,
      exposedButtocks: j.exposedButtocks,
    );
    final tagList = tagSet.toList()..sort();
    out.add((
      id: j.id,
      feature: feature == null ? Uint8List(0) : feature.toBlob(),
      mask: feature?.mask ?? 0,
      scaleSource: feature?.scaleSource ?? '',
      tags: tagList.isEmpty ? '' : ',${tagList.join(',')},',
      tagList: tagList,
    ));
  }
  return out;
}

typedef CandidatePose = ({
  int id,
  Uint8List feature,
  int mask,
  String scaleSource,
  String tags,
});

List<({int id, double score, double similarity, double coverage})>
rankCandidates(
  ({Uint8List feature, int mask, String scaleSource, String tags}) query,
  List<CandidatePose> candidates, {
  int limit = _maxResults,
  double sigma = defaultPoseSigma,
  bool strict = true,
}) {
  final q = PoseFeature.fromBlob(query.feature, query.mask, query.scaleSource);
  final scored =
      <({int id, double score, double similarity, double coverage})>[];
  final qTags = decodeTags(query.tags);
  for (final c in candidates) {
    if (strict && query.tags.isNotEmpty && c.tags.isNotEmpty) {
      final cTags = decodeTags(c.tags);
      var conflict = false;
      for (final dimension in [
        PoseTag.orientation,
        PoseTag.posture,
        PoseTag.arms,
      ]) {
        final left = qTags.where(dimension.contains).toSet();
        final right = cTags.where(dimension.contains).toSet();
        if (left.isNotEmpty &&
            right.isNotEmpty &&
            left.intersection(right).isEmpty) {
          conflict = true;
          break;
        }
      }
      if (conflict) continue;
    }

    final m = comparePoses(
      q,
      PoseFeature.fromBlob(c.feature, c.mask, c.scaleSource),
      sigma: sigma,
    );
    if (m != null) {
      if (strict &&
          (m.similarity < minimumPoseSimilarity ||
              m.coverage < minimumPoseCoverage)) {
        continue;
      }
      scored.add((
        id: c.id,
        score: m.score,
        similarity: m.similarity,
        coverage: m.coverage,
      ));
    }
  }
  scored.sort((a, b) => b.score.compareTo(a.score));
  return scored.take(limit).toList();
}

List<int> _colorMatches(
  List<({int id, Uint8List appearance})> rows,
  OutfitColor color,
  OutfitRegion? region,
) {
  final out = <int>[];
  for (final r in rows) {
    final view = ByteData.sublistView(r.appearance);
    final d = [
      for (var i = 0; i + 4 <= r.appearance.length; i += 4)
        view.getFloat32(i, Endian.little),
    ];
    if (hasColor(d, color, region: region)) out.add(r.id);
  }
  return out;
}

class PoseIndex {
  PoseIndex(this._db);

  final AppDatabase _db;

  /// Bodies with keypoints and no up-to-date row.
  Future<int> pending() async =>
      (await _db
              .customSelect(
                '''SELECT COUNT(*) AS n FROM bodies b JOIN media m ON m.id = b.media_id
               WHERE b.hidden = 0 AND b.kind = 'person' AND b.kpts IS NOT NULL
                 AND NOT EXISTS (SELECT 1 FROM body_pose_features x WHERE x.body_id = b.id AND x.version = ?)''',
                variables: [Variable.withInt(poseRulesVersion)],
                readsFrom: {_db.bodies, _db.media, _db.bodyPoseFeatures},
              )
              .getSingle())
          .read<int>('n');

  /// Builds the missing / outdated rows, [batch] at a time, until none is left or [shouldContinue]
  /// turns false. Preserves `source = 'ai'` rows in `body_pose_tags`. Returns how many rows were written.
  Future<int> rebuild({
    int batch = 800,
    void Function(int done, int total)? onProgress,
    bool Function()? shouldContinue,
  }) async {
    final total = onProgress == null ? 0 : await pending();
    var written = 0;
    while (shouldContinue?.call() ?? true) {
      final rows = await _db
          .customSelect(
            '''SELECT b.id, b.kpts, b.extent, m.width, m.height, f.yaw, f.pitch,
                      EXISTS(
                        SELECT 1 FROM sensitive_regions sr
                        WHERE sr.body_id = b.id AND sr.exposed = 1
                          AND COALESCE(sr.user_state, '') != 'dismissed'
                          AND (
                            UPPER(sr.label) LIKE '%BREAST%'
                            OR UPPER(sr.label) LIKE '%CHEST%'
                            OR UPPER(sr.label) LIKE '%BELLY%'
                          )
                      ) AS exposed_chest,
                      EXISTS(
                        SELECT 1 FROM sensitive_regions sr
                        WHERE sr.body_id = b.id AND sr.exposed = 1
                          AND COALESCE(sr.user_state, '') != 'dismissed'
                          AND (
                            UPPER(sr.label) LIKE '%BUTTOCKS%'
                            OR UPPER(sr.label) LIKE '%ANUS%'
                          )
                      ) AS exposed_buttocks
               FROM bodies b JOIN media m ON m.id = b.media_id LEFT JOIN faces f ON f.id = b.face_id
               WHERE b.hidden = 0 AND b.kind = 'person' AND b.kpts IS NOT NULL
                 AND NOT EXISTS (SELECT 1 FROM body_pose_features x WHERE x.body_id = b.id AND x.version = ?)
               ORDER BY b.id LIMIT ?''',
            variables: [
              Variable.withInt(poseRulesVersion),
              Variable.withInt(batch),
            ],
            readsFrom: {
              _db.bodies,
              _db.media,
              _db.faces,
              _db.bodyPoseFeatures,
              _db.sensitiveRegions,
            },
          )
          .get();
      if (rows.isEmpty) break;
      final jobs = <_Job>[
        for (final r in rows)
          (
            id: r.read<int>('id'),
            kpts: r.readNullable<String>('kpts'),
            w: r.readNullable<int>('width'),
            h: r.readNullable<int>('height'),
            extent: r.readNullable<String>('extent'),
            yaw: r.readNullable<double>('yaw'),
            pitch: r.readNullable<double>('pitch'),
            exposedChest: r.read<int>('exposed_chest') != 0,
            exposedButtocks: r.read<int>('exposed_buttocks') != 0,
          ),
      ];
      final built = await _buildIsolated(jobs);
      await _db.transaction(() async {
        await _db.batch((b) {
          for (final x in built) {
            b.insert(
              _db.bodyPoseFeatures,
              BodyPoseFeaturesCompanion.insert(
                bodyId: Value(x.id),
                version: poseRulesVersion,
                feature: x.feature,
                visibleMask: x.mask,
                scaleSource: x.scaleSource,
                tags: Value(x.tags),
              ),
              mode: InsertMode.insertOrReplace,
            );
          }
        });
        for (var i = 0; i < built.length; i += 400) {
          final slice = built.sublist(i, i + 400 > built.length ? built.length : i + 400);
          final placeholders = List.filled(slice.length, '?').join(',');
          await _db.customStatement(
            "DELETE FROM body_pose_tags WHERE source = 'geo' AND body_id IN ($placeholders)",
            [for (final x in slice) x.id],
          );
        }
        final pairs = <(int, String)>[];
        for (final x in built) {
          for (final t in x.tagList) {
            pairs.add((x.id, t));
          }
        }
        for (var i = 0; i < pairs.length; i += 200) {
          final chunk = pairs.sublist(i, i + 200 > pairs.length ? pairs.length : i + 200);
          final tuples = List.filled(chunk.length, "(?, ?, 'geo')").join(',');
          await _db.customStatement(
            'INSERT OR IGNORE INTO body_pose_tags (body_id, tag, source) VALUES $tuples',
            [for (final p in chunk) ...[p.$1, p.$2]],
          );
        }
      });
      written += built.length;
      onProgress?.call(written, total);
    }
    await _syncAiTagsFromSemantics();
    return written;
  }

  /// Rebuilds pose features and geometric pose tags for specific [bodyIds]
  /// (supporting both `person` and `character` bodies). Preserves `source = 'ai'` tags.
  Future<int> rebuildForBodies(Iterable<int> bodyIds) async {
    final ids = bodyIds.toSet().toList()..sort();
    if (ids.isEmpty) return 0;
    var written = 0;
    for (var offset = 0; offset < ids.length; offset += 400) {
      final chunk = ids.sublist(
        offset,
        offset + 400 > ids.length ? ids.length : offset + 400,
      );
      final marks = List.filled(chunk.length, '?').join(',');
      final rows = await _db
          .customSelect(
            '''SELECT b.id, b.kpts, b.extent, m.width, m.height, f.yaw, f.pitch,
                      EXISTS(
                        SELECT 1 FROM sensitive_regions sr
                        WHERE sr.body_id = b.id AND sr.exposed = 1
                          AND COALESCE(sr.user_state, '') != 'dismissed'
                          AND (
                            UPPER(sr.label) LIKE '%BREAST%'
                            OR UPPER(sr.label) LIKE '%CHEST%'
                            OR UPPER(sr.label) LIKE '%BELLY%'
                          )
                      ) AS exposed_chest,
                      EXISTS(
                        SELECT 1 FROM sensitive_regions sr
                        WHERE sr.body_id = b.id AND sr.exposed = 1
                          AND COALESCE(sr.user_state, '') != 'dismissed'
                          AND (
                            UPPER(sr.label) LIKE '%BUTTOCKS%'
                            OR UPPER(sr.label) LIKE '%ANUS%'
                          )
                      ) AS exposed_buttocks
               FROM bodies b JOIN media m ON m.id = b.media_id LEFT JOIN faces f ON f.id = b.face_id
               WHERE b.hidden = 0 AND b.kpts IS NOT NULL AND b.id IN ($marks)''',
            variables: [for (final id in chunk) Variable.withInt(id)],
            readsFrom: {
              _db.bodies,
              _db.media,
              _db.faces,
              _db.sensitiveRegions,
            },
          )
          .get();
      if (rows.isEmpty) continue;
      final jobs = <_Job>[
        for (final r in rows)
          (
            id: r.read<int>('id'),
            kpts: r.readNullable<String>('kpts'),
            w: r.readNullable<int>('width'),
            h: r.readNullable<int>('height'),
            extent: r.readNullable<String>('extent'),
            yaw: r.readNullable<double>('yaw'),
            pitch: r.readNullable<double>('pitch'),
            exposedChest: r.read<int>('exposed_chest') != 0,
            exposedButtocks: r.read<int>('exposed_buttocks') != 0,
          ),
      ];
      final built = await _buildIsolated(jobs);
      await _db.transaction(() async {
        await _db.batch((b) {
          for (final x in built) {
            b.insert(
              _db.bodyPoseFeatures,
              BodyPoseFeaturesCompanion.insert(
                bodyId: Value(x.id),
                version: poseRulesVersion,
                feature: x.feature,
                visibleMask: x.mask,
                scaleSource: x.scaleSource,
                tags: Value(x.tags),
              ),
              mode: InsertMode.insertOrReplace,
            );
          }
        });
        final builtMarks = List.filled(built.length, '?').join(',');
        await _db.customStatement(
          "DELETE FROM body_pose_tags WHERE source = 'geo' AND body_id IN ($builtMarks)",
          [for (final x in built) x.id],
        );
        final pairs = <(int, String)>[];
        for (final x in built) {
          for (final t in x.tagList) {
            pairs.add((x.id, t));
          }
        }
        for (var i = 0; i < pairs.length; i += 200) {
          final slice = pairs.sublist(
            i,
            i + 200 > pairs.length ? pairs.length : i + 200,
          );
          final tuples = List.filled(slice.length, "(?, ?, 'geo')").join(',');
          await _db.customStatement(
            'INSERT OR IGNORE INTO body_pose_tags (body_id, tag, source) VALUES $tuples',
            [
              for (final p in slice) ...[p.$1, p.$2],
            ],
          );
        }
      });
      written += built.length;
    }
    return written;
  }

  /// Hydrates `source = 'ai'` rows in `body_pose_tags` from `body_pose_semantics`
  /// when semantics exist without corresponding `body_pose_tags` rows (e.g. after `.agbackup` restore).
  Future<void> _syncAiTagsFromSemantics() async {
    final pendingAi = await _db
        .customSelect('''
          SELECT s.body_id, s.tags_json
          FROM body_pose_semantics s
          JOIN bodies b ON b.id = s.body_id
          WHERE s.version >= 1
            AND s.tags_json != '[]'
            AND b.hidden = 0
            AND NOT EXISTS (
              SELECT 1 FROM body_pose_tags t
              WHERE t.body_id = s.body_id AND t.source = 'ai'
            )
        ''')
        .get();
    if (pendingAi.isEmpty) return;
    final pairs = <(int, String)>[];
    for (final r in pendingAi) {
      final bodyId = r.read<int>('body_id');
      try {
        final decoded = jsonDecode(r.read<String>('tags_json'));
        if (decoded is List) {
          for (final item in decoded) {
            if (item is String && item.isNotEmpty) {
              pairs.add((bodyId, item));
            }
          }
        }
      } catch (_) {}
    }
    if (pairs.isEmpty) return;
    await _db.transaction(() async {
      for (var i = 0; i < pairs.length; i += 200) {
        final chunk = pairs.sublist(i, i + 200 > pairs.length ? pairs.length : i + 200);
        final tuples = List.filled(chunk.length, "(?, ?, 'ai')").join(',');
        await _db.customStatement(
          'INSERT OR IGNORE INTO body_pose_tags (body_id, tag, source) VALUES $tuples',
          [for (final p in chunk) ...[p.$1, p.$2]],
        );
      }
    });
  }

  /// Drops the cached row of a body whose keypoints were rewritten (preserves `'ai'` tags).
  Future<void> invalidate(int bodyId) async {
    await (_db.delete(
      _db.bodyPoseFeatures,
    )..where((x) => x.bodyId.equals(bodyId))).go();
    await _db.customStatement(
      "DELETE FROM body_pose_tags WHERE body_id = ? AND source = 'geo'",
      [bodyId],
    );
  }

  static const _allFoursTagsSql = "('all_fours','ai_all_fours')";
  static const _lyingTagsSql =
      "('lying','lying_propped','ai_lying_back','ai_lying_stomach','ai_lying_side')";
  static const _lowBendingTagsSql =
      "('all_fours','ai_all_fours','squatting','kneeling','bent','bent_forward','bent_deep','ai_kneeling','ai_squatting','ai_bending_over')";
  static const _sittingTagsSql =
      "('sitting','sitting_reclined','ai_sitting_floor')";
  static const _standingTagsSql =
      "('standing','standing_stride','standing_one_leg')";

  static String? _familySqlClause(String? family) {
    if (family == null || family.isEmpty) return null;
    switch (family) {
      case 'standing':
        return "(EXISTS (SELECT 1 FROM body_pose_tags tf WHERE tf.body_id = b.id AND tf.tag IN $_standingTagsSql) "
            "AND NOT EXISTS (SELECT 1 FROM body_pose_tags tx WHERE tx.body_id = b.id AND tx.tag IN "
            "('sitting','sitting_reclined','ai_sitting_floor','lying','lying_propped','ai_lying_back','ai_lying_stomach','ai_lying_side','all_fours','ai_all_fours','squatting','kneeling','bent','bent_forward','bent_deep','ai_kneeling','ai_squatting','ai_bending_over')))";
      case 'sitting':
        return "(EXISTS (SELECT 1 FROM body_pose_tags tf WHERE tf.body_id = b.id AND tf.tag IN $_sittingTagsSql) "
            "AND NOT EXISTS (SELECT 1 FROM body_pose_tags tx WHERE tx.body_id = b.id AND tx.tag IN "
            "('lying','lying_propped','ai_lying_back','ai_lying_stomach','ai_lying_side','all_fours','ai_all_fours','squatting','kneeling','bent','bent_forward','bent_deep','ai_kneeling','ai_squatting','ai_bending_over')))";
      case 'lying':
        return "(EXISTS (SELECT 1 FROM body_pose_tags tf WHERE tf.body_id = b.id AND tf.tag IN $_lyingTagsSql) "
            "AND NOT EXISTS (SELECT 1 FROM body_pose_tags taf WHERE taf.body_id = b.id AND taf.tag IN $_allFoursTagsSql))";
      case 'low_bending':
        return "(EXISTS (SELECT 1 FROM body_pose_tags tf WHERE tf.body_id = b.id AND tf.tag IN $_lowBendingTagsSql) "
            "AND (EXISTS (SELECT 1 FROM body_pose_tags taf WHERE taf.body_id = b.id AND taf.tag IN $_allFoursTagsSql) "
            "OR NOT EXISTS (SELECT 1 FROM body_pose_tags tly WHERE tly.body_id = b.id AND tly.tag IN $_lyingTagsSql)))";
      case 'other':
        return "EXISTS (SELECT 1 FROM body_pose_features bpf WHERE bpf.body_id = b.id AND bpf.visible_mask > 0) "
            "AND NOT EXISTS (SELECT 1 FROM body_pose_tags tf WHERE tf.body_id = b.id AND tf.tag IN "
            "('standing','standing_stride','standing_one_leg','sitting','sitting_reclined','ai_sitting_floor','lying','lying_propped','ai_lying_back','ai_lying_stomach','ai_lying_side','all_fours','ai_all_fours','squatting','kneeling','bent','bent_forward','bent_deep','ai_kneeling','ai_squatting','ai_bending_over'))";
      default:
        return null;
    }
  }

  ({String whereSql, List<Variable> vars}) _buildBodyFilter({
    Set<String> tags = const {},
    String? family,
    String? textQuery,
    int? personId,
  }) {
    final clauses = <String>["b.hidden = 0", "b.kind = 'person'"];
    final vars = <Variable>[];
    if (personId != null) {
      clauses.add('COALESCE(f.person_id, b.person_id) = ?');
      vars.add(Variable.withInt(personId));
    }
    final famClause = _familySqlClause(family);
    if (famClause != null) {
      clauses.add(famClause);
    }
    for (final tag in tags) {
      clauses.add(
        'EXISTS (SELECT 1 FROM body_pose_tags bt WHERE bt.body_id = b.id AND bt.tag = ?)',
      );
      vars.add(Variable.withString(tag));
    }
    final trimmed = textQuery?.trim().toLowerCase() ?? '';
    if (trimmed.isNotEmpty) {
      final escaped = trimmed
          .replaceAll(r'\', r'\\')
          .replaceAll('%', r'\%')
          .replaceAll('_', r'\_');
      final pattern = '%$escaped%';
      clauses.add('''(
        EXISTS (SELECT 1 FROM body_pose_semantics s WHERE s.body_id = b.id AND LOWER(s.summary) LIKE ? ESCAPE '\\')
        OR EXISTS (SELECT 1 FROM body_pose_tags tq WHERE tq.body_id = b.id AND LOWER(tq.tag) LIKE ? ESCAPE '\\')
      )''');
      vars.add(Variable.withString(pattern));
      vars.add(Variable.withString(pattern));
    }
    return (whereSql: clauses.join(' AND '), vars: vars);
  }

  /// Indexed multi-filter AND query with exact total count and pagination (zero 400 cap).
  Future<({List<int> ids, int total})> queryBodies({
    Set<String> tags = const {},
    String? family,
    String? textQuery,
    int? personId,
    int limit = 60,
    int offset = 0,
  }) async {
    final filter = _buildBodyFilter(
      tags: tags,
      family: family,
      textQuery: textQuery,
      personId: personId,
    );
    final reads = <ResultSetImplementation<dynamic, dynamic>>{
      _db.bodies,
      _db.faces,
      _db.bodyPoseFeatures,
    };
    final countRow = await _db
        .customSelect(
          '''SELECT COUNT(*) AS n
             FROM bodies b
             LEFT JOIN faces f ON f.id = b.face_id
             WHERE ${filter.whereSql}''',
          variables: filter.vars,
          readsFrom: reads,
        )
        .getSingle();
    final total = countRow.read<int>('n');
    if (total == 0) return (ids: const <int>[], total: 0);

    final rows = await _db
        .customSelect(
          '''SELECT b.id
             FROM bodies b
             LEFT JOIN faces f ON f.id = b.face_id
             WHERE ${filter.whereSql}
             ORDER BY b.id DESC
             LIMIT ? OFFSET ?''',
          variables: [
            ...filter.vars,
            Variable.withInt(limit),
            Variable.withInt(offset),
          ],
          readsFrom: reads,
        )
        .get();
    return (ids: [for (final r in rows) r.read<int>('id')], total: total);
  }

  /// Bodies carrying [tag] (optionally one person's), newest first.
  Future<List<int>> bodiesWithTag(
    String tag, {
    int? personId,
    int limit = 500,
  }) async {
    final res = await queryBodies(
      tags: {tag},
      personId: personId,
      limit: limit,
    );
    return res.ids;
  }

  /// Faceted co-occurrence tag counts via indexed `GROUP BY` on `body_pose_tags`.
  Future<Map<String, int>> tagCounts({
    Set<String> activeTags = const {},
    String? family,
    int? personId,
  }) async {
    final filter = _buildBodyFilter(
      tags: activeTags,
      family: family,
      personId: personId,
    );
    final rows = await _db
        .customSelect(
          '''SELECT t.tag, COUNT(DISTINCT t.body_id) AS n
             FROM body_pose_tags t
             JOIN bodies b ON b.id = t.body_id
             LEFT JOIN faces f ON f.id = b.face_id
             WHERE ${filter.whereSql}
             GROUP BY t.tag''',
          variables: filter.vars,
          readsFrom: {_db.bodies, _db.faces, _db.bodyPoseFeatures},
        )
        .get();
    return {
      for (final r in rows) r.read<String>('tag'): r.read<int>('n'),
    };
  }

  /// Counts per major position family (`standing`, `sitting`, `lying`, `low_bending`, `other`).
  Future<Map<String, int>> familyCounts({int? personId}) async {
    final counts = <String, int>{};
    for (final fam in PoseFamily.values) {
      final filter = _buildBodyFilter(family: fam.id, personId: personId);
      final row = await _db
          .customSelect(
            '''SELECT COUNT(*) AS n
               FROM bodies b
               LEFT JOIN faces f ON f.id = b.face_id
               WHERE ${filter.whereSql}''',
            variables: filter.vars,
            readsFrom: {_db.bodies, _db.faces, _db.bodyPoseFeatures},
          )
          .getSingle();
      counts[fam.id] = row.read<int>('n');
    }
    return counts;
  }

  /// Up to [sampleLimit] sample crop paths + total count per family.
  Future<Map<String, ({int count, List<String> cropPaths})>> familySampleCrops({
    int? personId,
    int sampleLimit = 4,
  }) async {
    final counts = await familyCounts(personId: personId);
    final out = <String, ({int count, List<String> cropPaths})>{};
    for (final fam in PoseFamily.values) {
      final count = counts[fam.id] ?? 0;
      if (count == 0) {
        out[fam.id] = (count: 0, cropPaths: const []);
        continue;
      }
      final filter = _buildBodyFilter(family: fam.id, personId: personId);
      final rows = await _db
          .customSelect(
            '''SELECT b.crop_path
               FROM bodies b
               LEFT JOIN faces f ON f.id = b.face_id
               WHERE ${filter.whereSql} AND b.crop_path IS NOT NULL AND b.crop_path != ''
               ORDER BY b.id DESC
               LIMIT ?''',
            variables: [...filter.vars, Variable.withInt(sampleLimit)],
            readsFrom: {_db.bodies, _db.faces, _db.bodyPoseFeatures},
          )
          .get();
      out[fam.id] = (
        count: count,
        cropPaths: [for (final r in rows) r.read<String>('crop_path')],
      );
    }
    return out;
  }

  /// The [limit] bodies whose pose looks most like [bodyId]'s, best first (ranked by
  /// similarity x coverage; bodies that cannot be compared are left out; the body itself too).
  Future<List<({int bodyId, double score, double similarity, double coverage})>>
  findSimilar(
    int bodyId, {
    int limit = _maxResults,
    double sigma = defaultPoseSigma,
    int? personId,
    bool strict = true,
  }) async {
    final query =
        await (_db.select(_db.bodyPoseFeatures)..where(
              (x) =>
                  x.bodyId.equals(bodyId) & x.visibleMask.isBiggerThanValue(0),
            ))
            .getSingleOrNull();
    if (query == null) return const [];
    final candidates = await _candidates(excluding: bodyId, personId: personId);
    final q = (
      feature: query.feature,
      mask: query.visibleMask,
      scaleSource: query.scaleSource,
      tags: query.tags,
    );
    final ranked = await _rankIsolated(
      q,
      candidates,
      limit,
      sigma,
      strict: strict,
    );
    return [
      for (final r in ranked)
        (
          bodyId: r.id,
          score: r.score,
          similarity: r.similarity,
          coverage: r.coverage,
        ),
    ];
  }

  /// Same, from a stored exemplar copy (a named pose whose exemplar body may be gone).
  Future<List<({int bodyId, double score, double similarity, double coverage})>>
  findSimilarToFeature(
    PoseFeature exemplar, {
    int limit = _maxResults,
    double sigma = defaultPoseSigma,
    int? personId,
    String tags = '',
    bool strict = true,
  }) async {
    final candidates = await _candidates(personId: personId);
    final q = (
      feature: exemplar.toBlob(),
      mask: exemplar.mask,
      scaleSource: exemplar.scaleSource,
      tags: tags,
    );
    final ranked = await _rankIsolated(
      q,
      candidates,
      limit,
      sigma,
      strict: strict,
    );
    return [
      for (final r in ranked)
        (
          bodyId: r.id,
          score: r.score,
          similarity: r.similarity,
          coverage: r.coverage,
        ),
    ];
  }

  Future<List<CandidatePose>> _candidates({
    int? excluding,
    int? personId,
  }) async {
    final rows = await _db
        .customSelect(
          '''SELECT x.body_id, x.feature, x.visible_mask, x.scale_source, x.tags
             FROM body_pose_features x JOIN bodies b ON b.id = x.body_id
             LEFT JOIN faces f ON f.id = b.face_id
             WHERE b.hidden = 0 AND b.kind = 'person' AND x.visible_mask > 0 ${excluding == null ? '' : 'AND x.body_id != ?'}
             ${personId == null ? '' : 'AND COALESCE(f.person_id, b.person_id) = ?'}''',
          variables: [
            if (excluding != null) Variable.withInt(excluding),
            if (personId != null) Variable.withInt(personId),
          ],
          readsFrom: {_db.bodyPoseFeatures, _db.bodies, _db.faces},
        )
        .get();
    return [
      for (final r in rows)
        (
          id: r.read<int>('body_id'),
          feature: r.read<Uint8List>('feature'),
          mask: r.read<int>('visible_mask'),
          scaleSource: r.read<String>('scale_source'),
          tags: r.read<String>('tags'),
        ),
    ];
  }

  /// Bodies whose torso / legs (or either) are mostly [color]: a colour chip.
  Future<List<int>> bodiesWithColor(
    OutfitColor color, {
    OutfitRegion? region,
    int? personId,
  }) async {
    final rows = await _db
        .customSelect(
          '''SELECT b.id, b.appearance FROM bodies b LEFT JOIN faces f ON f.id = b.face_id
             WHERE b.hidden = 0 AND b.kind = 'person' AND b.appearance IS NOT NULL
             ${personId == null ? '' : 'AND COALESCE(f.person_id, b.person_id) = ?'}
             ORDER BY b.id DESC''',
          variables: [if (personId != null) Variable.withInt(personId)],
          readsFrom: {_db.bodies, _db.faces},
        )
        .get();
    final data = [
      for (final r in rows)
        (id: r.read<int>('id'), appearance: r.read<Uint8List>('appearance')),
    ];
    return _colorsIsolated(data, color, region);
  }
}

// Top-level wrappers: a closure created inside a method would capture `this` (and with it SQLite),
// which cannot cross into an isolate.
Future<List<_Built>> _buildIsolated(List<_Job> jobs) =>
    Isolate.run(() => _build(jobs));

Future<List<({int id, double score, double similarity, double coverage})>>
_rankIsolated(
  ({Uint8List feature, int mask, String scaleSource, String tags}) query,
  List<CandidatePose> candidates,
  int limit,
  double sigma, {
  bool strict = true,
}) => Isolate.run(
  () => rankCandidates(
    query,
    candidates,
    limit: limit,
    sigma: sigma,
    strict: strict,
  ),
);

Future<List<int>> _colorsIsolated(
  List<({int id, Uint8List appearance})> rows,
  OutfitColor color,
  OutfitRegion? region,
) => Isolate.run(() => _colorMatches(rows, color, region));
