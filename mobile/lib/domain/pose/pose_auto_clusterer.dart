import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:drift/drift.dart';

import '../../data/db/app_database.dart';
import 'pose_descriptor.dart';
import 'pose_geometry.dart';
import 'pose_index.dart';
import 'pose_rules.dart';

const autoClusterBuckets = [
  'standing',
  'sitting',
  'lying',
  'low_bending',
  'other',
  'upper_only',
];

class PoseAutoClusterSummary {
  const PoseAutoClusterSummary({
    required this.id,
    required this.bucket,
    required this.scaleSource,
    required this.centroidBlob,
    required this.visibleMask,
    required this.sampleBodyIds,
    required this.bodyCount,
    required this.status,
    this.promotedCategoryId,
    this.tags = const [],
    this.aiHint,
  });

  final int id;
  final String bucket;
  final String scaleSource;
  final Uint8List centroidBlob;
  final int visibleMask;
  final List<int> sampleBodyIds;
  final int bodyCount;
  final String status;
  final int? promotedCategoryId;
  final List<String> tags;
  final String? aiHint;

  PoseFeature get centroidFeature =>
      PoseFeature.fromBlob(centroidBlob, visibleMask, scaleSource);
}

class AutoClusterProgress {
  const AutoClusterProgress({
    required this.running,
    required this.doneBuckets,
    required this.totalBuckets,
    required this.clustersFound,
  });

  final bool running;
  final int doneBuckets;
  final int totalBuckets;
  final int clustersFound;
}

class AutoClusterInput {
  const AutoClusterInput({
    required this.bodyId,
    required this.feature,
    this.tags = const {},
  });

  final int bodyId;
  final PoseFeature feature;
  final Set<String> tags;
}

class AutoClusterBucketResult {
  const AutoClusterBucketResult({
    required this.centroid,
    required this.sampleBodyIds,
    required this.members,
    required this.consensusTags,
  });

  final PoseFeature centroid;
  final List<int> sampleBodyIds;
  final List<({int bodyId, double similarity})> members;
  final List<String> consensusTags;
}

class _Prototype {
  _Prototype(PoseFeature seed, this.orientTags)
    : scaleSource = seed.scaleSource,
      sum = Float64List(34),
      counts = List<int>.filled(17, 0),
      centroidData = Float32List.fromList(seed.data),
      mask = seed.mask,
      memberCount = 1 {
    for (var i = 0; i < 17; i++) {
      if (seed.mask & (1 << i) != 0) {
        sum[2 * i] = seed.data[2 * i];
        sum[2 * i + 1] = seed.data[2 * i + 1];
        counts[i] = 1;
      }
    }
  }

  final String scaleSource;
  final Float64List sum;
  final List<int> counts;
  final Float32List centroidData;
  int mask;
  int memberCount;
  final Set<String> orientTags;

  PoseFeature get feature => PoseFeature(centroidData, mask, scaleSource);

  void addAligned(PoseFeature aligned, Set<String> itemOrient) {
    for (var i = 0; i < 17; i++) {
      if (aligned.mask & (1 << i) == 0) continue;
      sum[2 * i] += aligned.data[2 * i];
      sum[2 * i + 1] += aligned.data[2 * i + 1];
      counts[i]++;
      mask |= 1 << i;
      centroidData[2 * i] = sum[2 * i] / counts[i];
      centroidData[2 * i + 1] = sum[2 * i + 1] / counts[i];
    }
    memberCount++;
    orientTags.addAll(itemOrient);
  }

  void absorb(_Prototype other, bool mirrorOther) {
    final otherFeature = mirrorOther ? mirrorFeature(other.feature) : other.feature;
    for (var i = 0; i < 17; i++) {
      final srcIdx = mirrorOther ? Kp.mirror[i] : i;
      final c = other.counts[srcIdx];
      if (c == 0) continue;
      sum[2 * i] += otherFeature.data[2 * i] * c;
      sum[2 * i + 1] += otherFeature.data[2 * i + 1] * c;
      counts[i] += c;
      mask |= 1 << i;
      centroidData[2 * i] = sum[2 * i] / counts[i];
      centroidData[2 * i + 1] = sum[2 * i + 1] / counts[i];
    }
    memberCount += other.memberCount;
    orientTags.addAll(other.orientTags);
  }
}

int _popCount(int v) {
  var n = 0;
  for (var x = v; x != 0; x &= x - 1) {
    n++;
  }
  return n;
}

bool _orientationConflict(Set<String> a, Set<String> b) =>
    a.isNotEmpty && b.isNotEmpty && a.intersection(b).isEmpty;

Set<String> _orientSet(Set<String> tags) => {
  for (final t in PoseTag.orientation)
    if (tags.contains(t)) t,
};

({double similarity, double coverage, double score})? _compareFast(
  PoseFeature a,
  PoseFeature b,
  Float64List errorsBuf, {
  double sigma = defaultPoseSigma,
}) {
  if (a.scaleSource != b.scaleSource) return null;
  final both = a.mask & b.mask;
  final shared = _popCount(both);
  if (shared < minSharedPoints) return null;
  var total = 0.0;
  var weight = 0.0;
  for (var i = 0; i < 17; i++) {
    if (both & (1 << i) == 0) {
      errorsBuf[i] = 0;
      continue;
    }
    final dx = a.data[2 * i] - b.data[2 * i];
    final dy = a.data[2 * i + 1] - b.data[2 * i + 1];
    final e = dx * dx + dy * dy;
    errorsBuf[i] = e;
    final w = i < Kp.lShoulder ? 0.25 : 1.0;
    total += e * w;
    weight += w;
  }
  var worstRegion = 0.0;
  const regions = [
    [5, 7, 9],
    [6, 8, 10],
    [11, 13, 15],
    [12, 14, 16],
    [5, 6, 11, 12],
  ];
  for (final region in regions) {
    var count = 0;
    var sum = 0.0;
    for (final i in region) {
      if (both & (1 << i) == 0) continue;
      sum += errorsBuf[i];
      count++;
    }
    if (count >= 2) {
      final avg = sum / count;
      if (avg > worstRegion) worstRegion = avg;
    }
  }
  final squaredError = 0.45 * total / weight + 0.55 * worstRegion;
  final sim = math.exp(-squaredError / (2 * sigma * sigma));
  final cov = shared / _popCount(a.mask | b.mask);
  return (similarity: sim, coverage: cov, score: sim * cov);
}

/// 2-stage O(N x K) Leader + Merge/Medoid clustering executed inside a Dart Isolate.
List<AutoClusterBucketResult> clusterPoseBucket(
  List<AutoClusterInput> items, {
  double matchThreshold = 0.80,
  double mergeThreshold = 0.88,
  double minCoverage = 0.72,
  int maxPrototypes = 64,
  int minClusterSize = 3,
}) {
  if (items.length < minClusterSize) return const [];
  final sorted = [...items]
    ..sort((a, b) {
      final vc = b.feature.visibleCount.compareTo(a.feature.visibleCount);
      return vc != 0 ? vc : a.bodyId.compareTo(b.bodyId);
    });
  final orientByIdx = [for (final item in sorted) _orientSet(item.tags)];
  final mirroredByIdx = [
    for (final item in sorted) mirrorFeature(item.feature),
  ];
  final errBuf = Float64List(17);
  final protos = <_Prototype>[];

  // Stage 1: Leader Pass
  for (var idx = 0; idx < sorted.length; idx++) {
    final item = sorted[idx];
    if (!item.feature.isValid) continue;
    final itemOrient = orientByIdx[idx];
    final itemMirrored = mirroredByIdx[idx];
    _Prototype? bestProto;
    var bestScore = -1.0;
    var bestUseMirror = false;

    for (final p in protos) {
      if (p.scaleSource != item.feature.scaleSource) continue;
      if (_orientationConflict(p.orientTags, itemOrient)) continue;
      final straight = _compareFast(p.feature, item.feature, errBuf);
      final flipped = _compareFast(p.feature, itemMirrored, errBuf);
      final useMirror =
          flipped != null && (straight == null || flipped.score > straight.score);
      final m = useMirror ? flipped : straight;
      if (m == null) continue;
      if (m.similarity >= matchThreshold &&
          m.coverage >= minCoverage &&
          m.score > bestScore) {
        bestScore = m.score;
        bestProto = p;
        bestUseMirror = useMirror;
      }
    }

    if (bestProto != null) {
      bestProto.addAligned(
        bestUseMirror ? itemMirrored : item.feature,
        itemOrient,
      );
    } else if (protos.length < maxPrototypes) {
      protos.add(_Prototype(item.feature, Set<String>.from(itemOrient)));
    }
  }

  if (protos.isEmpty) return const [];

  // Stage 2: Merge close prototypes
  protos.sort((a, b) => b.memberCount.compareTo(a.memberCount));
  final active = List<bool>.filled(protos.length, true);
  for (var i = 0; i < protos.length; i++) {
    if (!active[i]) continue;
    for (var j = i + 1; j < protos.length; j++) {
      if (!active[j]) continue;
      final pA = protos[i];
      final pB = protos[j];
      if (pA.scaleSource != pB.scaleSource) continue;
      if (_orientationConflict(pA.orientTags, pB.orientTags)) continue;
      final straight = _compareFast(pA.feature, pB.feature, errBuf);
      final flipped = _compareFast(pA.feature, mirrorFeature(pB.feature), errBuf);
      final useMirror =
          flipped != null && (straight == null || flipped.score > straight.score);
      final m = useMirror ? flipped : straight;
      if (m != null &&
          m.similarity >= mergeThreshold &&
          m.coverage >= minCoverage) {
        pA.absorb(pB, useMirror);
        active[j] = false;
      }
    }
  }

  final surviving = [
    for (var i = 0; i < protos.length; i++)
      if (active[i]) protos[i],
  ];

  // Re-assign all items to closest surviving prototype
  final buckets = List.generate(
    surviving.length,
    (_) => <({int idx, double similarity})>[],
  );
  for (var idx = 0; idx < sorted.length; idx++) {
    final item = sorted[idx];
    if (!item.feature.isValid) continue;
    final itemOrient = orientByIdx[idx];
    final itemMirrored = mirroredByIdx[idx];
    var bestK = -1;
    var bestScore = -1.0;
    var bestSim = 0.0;
    for (var k = 0; k < surviving.length; k++) {
      final p = surviving[k];
      if (p.scaleSource != item.feature.scaleSource) continue;
      if (_orientationConflict(p.orientTags, itemOrient)) continue;
      final straight = _compareFast(p.feature, item.feature, errBuf);
      final flipped = _compareFast(p.feature, itemMirrored, errBuf);
      final m =
          (flipped != null && (straight == null || flipped.score > straight.score))
              ? flipped
              : straight;
      if (m == null) continue;
      if (m.similarity >= matchThreshold &&
          m.coverage >= minCoverage &&
          m.score > bestScore) {
        bestScore = m.score;
        bestSim = m.similarity;
        bestK = k;
      }
    }
    if (bestK >= 0) {
      buckets[bestK].add((idx: idx, similarity: bestSim));
    }
  }

  final out = <AutoClusterBucketResult>[];
  for (var k = 0; k < surviving.length; k++) {
    final assigned = buckets[k];
    if (assigned.length < minClusterSize) continue;
    assigned.sort((a, b) {
      final s = b.similarity.compareTo(a.similarity);
      return s != 0 ? s : sorted[a.idx].bodyId.compareTo(sorted[b.idx].bodyId);
    });
    final tagFreq = <String, int>{};
    for (final m in assigned) {
      for (final t in sorted[m.idx].tags) {
        tagFreq[t] = (tagFreq[t] ?? 0) + 1;
      }
    }
    final minTagCount = (assigned.length * 0.6).ceil();
    final consensus = [
      for (final e in tagFreq.entries)
        if (e.value >= minTagCount) e.key,
    ]..sort();
    out.add(
      AutoClusterBucketResult(
        centroid: surviving[k].feature,
        sampleBodyIds: [
          for (final m in assigned.take(4)) sorted[m.idx].bodyId,
        ],
        members: [
          for (final m in assigned)
            (bodyId: sorted[m.idx].bodyId, similarity: m.similarity),
        ],
        consensusTags: consensus,
      ),
    );
  }
  out.sort((a, b) => b.members.length.compareTo(a.members.length));
  return out;
}

class PoseAutoClusterer {
  PoseAutoClusterer(this._db);

  final AppDatabase _db;

  Future<int> rebuild({
    String? bucket,
    void Function(AutoClusterProgress)? onProgress,
    bool Function()? shouldContinue,
  }) async {
    final targetBuckets = bucket != null ? [bucket] : autoClusterBuckets;
    // Load all non-hidden person bodies with valid pose descriptors that are NOT already in a
    // user-named pose category ('auto' or 'manual').
    final rows = await _db
        .customSelect(
          '''SELECT x.body_id, x.feature, x.visible_mask, x.scale_source, x.tags
             FROM body_pose_features x
             JOIN bodies b ON b.id = x.body_id
             WHERE b.hidden = 0 AND b.kind = 'person' AND x.visible_mask > 0
               AND NOT EXISTS (
                 SELECT 1 FROM body_pose_matches m
                 JOIN pose_categories c ON c.id = m.category_id
                 WHERE m.body_id = x.body_id
                   AND c.kind != 'group_pose'
                   AND m.state IN ('auto', 'manual')
               )''',
          readsFrom: {
            _db.bodyPoseFeatures,
            _db.bodies,
            _db.bodyPoseMatches,
            _db.poseCategories,
          },
        )
        .get();

    final aiTagRows = await _db
        .customSelect(
          "SELECT body_id, tag FROM body_pose_tags WHERE source = 'ai'",
        )
        .get();
    final aiTagsByBody = <int, Set<String>>{};
    for (final r in aiTagRows) {
      (aiTagsByBody[r.read<int>('body_id')] ??= <String>{}).add(
        r.read<String>('tag'),
      );
    }

    final byBucket = <String, List<AutoClusterInput>>{
      for (final b in targetBuckets) b: [],
    };
    for (final r in rows) {
      final bodyId = r.read<int>('body_id');
      final scaleSource = r.read<String>('scale_source');
      final tagSet = decodeTags(r.read<String>('tags')).toSet();
      final aiTags = aiTagsByBody[bodyId];
      if (aiTags != null) tagSet.addAll(aiTags);
      final bodyBucket = scaleSource == 'shoulder'
          ? 'upper_only'
          : PoseTag.familyOf(tagSet).id;
      final list = byBucket[bodyBucket];
      if (list == null) continue;
      final feature = PoseFeature.fromBlob(
        r.read<Uint8List>('feature'),
        r.read<int>('visible_mask'),
        scaleSource,
      );
      if (!feature.isValid) continue;
      list.add(
        AutoClusterInput(
          bodyId: bodyId,
          feature: feature,
          tags: tagSet,
        ),
      );
    }

    var totalClusters = 0;
    var doneBuckets = 0;
    for (final bName in targetBuckets) {
      if (!(shouldContinue?.call() ?? true)) break;
      final inputs = byBucket[bName] ?? const <AutoClusterInput>[];
      final dismissedRows = await _db
          .customSelect(
            "SELECT centroid, visible_mask, scale_source FROM pose_auto_clusters WHERE bucket = ? AND status = 'dismissed'",
            variables: [Variable.withString(bName)],
          )
          .get();
      final dismissed = [
        for (final d in dismissedRows)
          PoseFeature.fromBlob(
            d.read<Uint8List>('centroid'),
            d.read<int>('visible_mask'),
            d.read<String>('scale_source'),
          ),
      ];

      final discovered = inputs.length < 3
          ? const <AutoClusterBucketResult>[]
          : await _clusterIsolated(inputs);

      final kept = <AutoClusterBucketResult>[];
      for (final c in discovered) {
        final isDismissed = dismissed.any((d) {
          final m = comparePoses(c.centroid, d);
          return m != null && m.similarity >= 0.88 && m.coverage >= 0.72;
        });
        if (!isDismissed) kept.add(c);
      }

      final aiHints = <int, String?>{};
      for (var i = 0; i < kept.length; i++) {
        aiHints[i] = await _topAiHint([
          for (final m in kept[i].members.take(12)) m.bodyId,
        ]);
      }

      final now = DateTime.now().millisecondsSinceEpoch;
      await _db.transaction(() async {
        await _db.customStatement(
          "DELETE FROM pose_auto_clusters WHERE bucket = ? AND status = 'unnamed'",
          [bName],
        );
        for (var i = 0; i < kept.length; i++) {
          final c = kept[i];
          await _db.customStatement(
            '''INSERT INTO pose_auto_clusters
               (bucket, scale_source, centroid, visible_mask, sample_body_ids, body_count, status, tags, ai_hint, created_at)
               VALUES (?, ?, ?, ?, ?, ?, 'unnamed', ?, ?, ?)''',
            [
              bName,
              c.centroid.scaleSource,
              c.centroid.toBlob(),
              c.centroid.mask,
              jsonEncode(c.sampleBodyIds),
              c.members.length,
              encodeTags(c.consensusTags),
              aiHints[i],
              now,
            ],
          );
          final clusterId = (await _db
                  .customSelect('SELECT last_insert_rowid() AS id')
                  .getSingle())
              .read<int>('id');
          for (var start = 0; start < c.members.length; start += 200) {
            final end = math.min(start + 200, c.members.length);
            final chunk = c.members.sublist(start, end);
            final tuples = List.filled(chunk.length, '(?, ?, ?)').join(',');
            await _db.customStatement(
              'INSERT OR IGNORE INTO pose_auto_cluster_members (cluster_id, body_id, similarity) VALUES $tuples',
              [for (final m in chunk) ...[clusterId, m.bodyId, m.similarity]],
            );
          }
        }
      });

      totalClusters += kept.length;
      doneBuckets++;
      onProgress?.call(
        AutoClusterProgress(
          running: doneBuckets < targetBuckets.length,
          doneBuckets: doneBuckets,
          totalBuckets: targetBuckets.length,
          clustersFound: totalClusters,
        ),
      );
    }

    if (bucket == null && (shouldContinue?.call() ?? true)) {
      await _db.putSetting('pose.clusters.version', '$poseRulesVersion');
    }
    onProgress?.call(
      AutoClusterProgress(
        running: false,
        doneBuckets: doneBuckets,
        totalBuckets: targetBuckets.length,
        clustersFound: totalClusters,
      ),
    );
    return totalClusters;
  }

  Future<String?> _topAiHint(List<int> bodyIds) async {
    if (bodyIds.isEmpty) return null;
    final placeholders = List.filled(bodyIds.length, '?').join(',');
    final rows = await _db
        .customSelect(
          '''SELECT summary FROM body_pose_semantics
             WHERE body_id IN ($placeholders) AND summary IS NOT NULL AND TRIM(summary) != '' ''',
          variables: [for (final id in bodyIds) Variable.withInt(id)],
        )
        .get();
    if (rows.isEmpty) return null;
    final freq = <String, int>{};
    for (final r in rows) {
      final s = r.read<String>('summary').trim();
      if (s.isNotEmpty) freq[s] = (freq[s] ?? 0) + 1;
    }
    if (freq.isEmpty) return null;
    var best = '';
    var bestCount = -1;
    for (final e in freq.entries) {
      if (e.value > bestCount) {
        bestCount = e.value;
        best = e.key;
      }
    }
    return best;
  }

  Future<int> countClusters({
    String? bucket,
    String status = 'unnamed',
    int? personId,
  }) async {
    if (personId == null) {
      final clauses = <String>['c.status = ?'];
      final vars = <Variable>[Variable.withString(status)];
      if (bucket != null) {
        clauses.add('c.bucket = ?');
        vars.add(Variable.withString(bucket));
      }
      final row = await _db
          .customSelect(
            'SELECT COUNT(*) AS n FROM pose_auto_clusters c WHERE ${clauses.join(' AND ')}',
            variables: vars,
          )
          .getSingle();
      return row.read<int>('n');
    }
    final clauses = <String>[
      'c.status = ?',
      'b.hidden = 0',
      "b.kind = 'person'",
      'COALESCE(f.person_id, b.person_id) = ?',
    ];
    final vars = <Variable>[
      Variable.withString(status),
      Variable.withInt(personId),
    ];
    if (bucket != null) {
      clauses.add('c.bucket = ?');
      vars.add(Variable.withString(bucket));
    }
    final row = await _db
        .customSelect(
          '''SELECT COUNT(DISTINCT c.id) AS n
             FROM pose_auto_clusters c
             JOIN pose_auto_cluster_members m ON m.cluster_id = c.id
             JOIN bodies b ON b.id = m.body_id
             LEFT JOIN faces f ON f.id = b.face_id
             WHERE ${clauses.join(' AND ')}''',
          variables: vars,
        )
        .getSingle();
    return row.read<int>('n');
  }

  Future<List<PoseAutoClusterSummary>> listClusters({
    String? bucket,
    String status = 'unnamed',
    int? personId,
    int limit = 100,
    int offset = 0,
  }) async {
    if (personId == null) {
      final clauses = <String>['c.status = ?'];
      final vars = <Variable>[Variable.withString(status)];
      if (bucket != null) {
        clauses.add('c.bucket = ?');
        vars.add(Variable.withString(bucket));
      }
      final rows = await _db
          .customSelect(
            '''SELECT c.*
               FROM pose_auto_clusters c
               WHERE ${clauses.join(' AND ')}
               ORDER BY c.body_count DESC, c.id ASC
               LIMIT ? OFFSET ?''',
            variables: [...vars, Variable.withInt(limit), Variable.withInt(offset)],
          )
          .get();
      return [for (final r in rows) _summaryFromRow(r)];
    }

    final clauses = <String>[
      'c.status = ?',
      'b.hidden = 0',
      "b.kind = 'person'",
      'COALESCE(f.person_id, b.person_id) = ?',
    ];
    final vars = <Variable>[
      Variable.withString(status),
      Variable.withInt(personId),
    ];
    if (bucket != null) {
      clauses.add('c.bucket = ?');
      vars.add(Variable.withString(bucket));
    }
    final rows = await _db
        .customSelect(
          '''SELECT c.*, COUNT(m.body_id) AS person_body_count
             FROM pose_auto_clusters c
             JOIN pose_auto_cluster_members m ON m.cluster_id = c.id
             JOIN bodies b ON b.id = m.body_id
             LEFT JOIN faces f ON f.id = b.face_id
             WHERE ${clauses.join(' AND ')}
             GROUP BY c.id
             ORDER BY person_body_count DESC, c.id ASC
             LIMIT ? OFFSET ?''',
          variables: [...vars, Variable.withInt(limit), Variable.withInt(offset)],
        )
        .get();
    final out = <PoseAutoClusterSummary>[];
    for (final r in rows) {
      final cid = r.read<int>('id');
      final sampleRows = await _db
          .customSelect(
            '''SELECT m.body_id
               FROM pose_auto_cluster_members m
               JOIN bodies b ON b.id = m.body_id
               LEFT JOIN faces f ON f.id = b.face_id
               WHERE m.cluster_id = ? AND b.hidden = 0 AND b.kind = 'person'
                 AND COALESCE(f.person_id, b.person_id) = ?
               ORDER BY m.similarity DESC
               LIMIT 4''',
            variables: [Variable.withInt(cid), Variable.withInt(personId)],
          )
          .get();
      out.add(
        _summaryFromRow(
          r,
          overrideCount: r.read<int>('person_body_count'),
          overrideSamples: [for (final sr in sampleRows) sr.read<int>('body_id')],
        ),
      );
    }
    return out;
  }

  PoseAutoClusterSummary _summaryFromRow(
    QueryRow r, {
    int? overrideCount,
    List<int>? overrideSamples,
  }) {
    final samples = overrideSamples ??
        ((jsonDecode(r.read<String>('sample_body_ids')) as List<dynamic>)
            .cast<int>());
    return PoseAutoClusterSummary(
      id: r.read<int>('id'),
      bucket: r.read<String>('bucket'),
      scaleSource: r.read<String>('scale_source'),
      centroidBlob: r.read<Uint8List>('centroid'),
      visibleMask: r.read<int>('visible_mask'),
      sampleBodyIds: samples,
      bodyCount: overrideCount ?? r.read<int>('body_count'),
      status: r.read<String>('status'),
      promotedCategoryId: r.readNullable<int>('promoted_category_id'),
      tags: decodeTags(r.read<String>('tags')),
      aiHint: r.readNullable<String>('ai_hint'),
    );
  }

  Future<({List<int> ids, int total})> clusterBodies(
    int clusterId, {
    int? personId,
    int limit = 60,
    int offset = 0,
  }) async {
    final clauses = <String>[
      'm.cluster_id = ?',
      'b.hidden = 0',
      "b.kind = 'person'",
    ];
    final vars = <Variable>[Variable.withInt(clusterId)];
    if (personId != null) {
      clauses.add('COALESCE(f.person_id, b.person_id) = ?');
      vars.add(Variable.withInt(personId));
    }
    final whereSql = clauses.join(' AND ');
    final total = (await _db
            .customSelect(
              '''SELECT COUNT(*) AS n
                 FROM pose_auto_cluster_members m
                 JOIN bodies b ON b.id = m.body_id
                 LEFT JOIN faces f ON f.id = b.face_id
                 WHERE $whereSql''',
              variables: vars,
            )
            .getSingle())
        .read<int>('n');
    if (total == 0) return (ids: const <int>[], total: 0);
    final rows = await _db
        .customSelect(
          '''SELECT m.body_id
             FROM pose_auto_cluster_members m
             JOIN bodies b ON b.id = m.body_id
             LEFT JOIN faces f ON f.id = b.face_id
             WHERE $whereSql
             ORDER BY m.similarity DESC, m.body_id ASC
             LIMIT ? OFFSET ?''',
          variables: [...vars, Variable.withInt(limit), Variable.withInt(offset)],
        )
        .get();
    return (ids: [for (final r in rows) r.read<int>('body_id')], total: total);
  }

  Future<int> promoteToNamedPose(
    int clusterId,
    String name, {
    Set<int> removed = const {},
  }) =>
      _db.transaction(() async {
        final cluster = await _db
            .customSelect(
              'SELECT * FROM pose_auto_clusters WHERE id = ?',
              variables: [Variable.withInt(clusterId)],
            )
            .getSingle();
        final members = await _db
            .customSelect(
              'SELECT body_id, similarity FROM pose_auto_cluster_members WHERE cluster_id = ? ORDER BY similarity DESC',
              variables: [Variable.withInt(clusterId)],
            )
            .get();
        final sampleIds = (jsonDecode(cluster.read<String>('sample_body_ids'))
                as List<dynamic>)
            .cast<int>();
        final memberIds = [for (final m in members) m.read<int>('body_id')];
        final exemplarId = sampleIds
                .where((id) => !removed.contains(id))
                .firstOrNull ??
            memberIds.where((id) => !removed.contains(id)).firstOrNull ??
            sampleIds.firstOrNull;

        final catId = await _db
            .into(_db.poseCategories)
            .insert(
              PoseCategoriesCompanion.insert(
                name: name.trim(),
                kind: const Value('person'),
                exemplarBodyId: Value(exemplarId),
                exemplarFeature: cluster.read<Uint8List>('centroid'),
                exemplarMask: cluster.read<int>('visible_mask'),
                exemplarScaleSource: cluster.read<String>('scale_source'),
                threshold: 0.78,
                createdAt: DateTime.now().millisecondsSinceEpoch,
              ),
            );
        await _db.putSetting(
          'pose.category.tags.$catId',
          cluster.read<String>('tags'),
        );
        for (var i = 0; i < members.length; i += 500) {
          final slice = members.sublist(
            i,
            math.min(i + 500, members.length),
          );
          await _db.batch((b) {
            for (final m in slice) {
              final bId = m.read<int>('body_id');
              final sim = m.read<double>('similarity');
              final state = removed.contains(bId)
                  ? 'rejected'
                  : (bId == exemplarId ? 'manual' : 'auto');
              b.insert(
                _db.bodyPoseMatches,
                BodyPoseMatchesCompanion.insert(
                  bodyId: bId,
                  categoryId: catId,
                  similarity: state == 'manual' ? 1.0 : sim,
                  state: state,
                ),
                mode: InsertMode.insertOrReplace,
              );
            }
          });
        }
        await _db.customStatement(
          "UPDATE pose_auto_clusters SET status = 'promoted', promoted_category_id = ? WHERE id = ?",
          [catId, clusterId],
        );
        return catId;
      });

  Future<void> dismissCluster(int clusterId) => _db.customStatement(
    "UPDATE pose_auto_clusters SET status = 'dismissed' WHERE id = ?",
    [clusterId],
  );

  Future<void> restoreDismissed({String? bucket}) async {
    if (bucket != null) {
      await _db.customStatement(
        "DELETE FROM pose_auto_clusters WHERE status = 'dismissed' AND bucket = ?",
        [bucket],
      );
    } else {
      await _db.customStatement(
        "DELETE FROM pose_auto_clusters WHERE status = 'dismissed'",
      );
    }
  }

  Future<int> mergeClusters(int sourceId, int targetId) async {
    if (sourceId == targetId) return targetId;
    return _db.transaction(() async {
      final targetRow = await _db
          .customSelect(
            'SELECT * FROM pose_auto_clusters WHERE id = ?',
            variables: [Variable.withInt(targetId)],
          )
          .getSingle();
      final scaleSource = targetRow.read<String>('scale_source');
      final memberRows = await _db
          .customSelect(
            '''SELECT m.body_id, MAX(m.similarity) AS sim, f.feature, f.visible_mask, f.tags
               FROM pose_auto_cluster_members m
               JOIN body_pose_features f ON f.body_id = m.body_id
               WHERE m.cluster_id IN (?, ?)
               GROUP BY m.body_id''',
            variables: [Variable.withInt(sourceId), Variable.withInt(targetId)],
          )
          .get();
      final aiRows = await _db
          .customSelect(
            '''SELECT t.body_id, t.tag
               FROM body_pose_tags t
               WHERE t.source = 'ai'
                 AND t.body_id IN (
                   SELECT body_id FROM pose_auto_cluster_members WHERE cluster_id IN (?, ?)
                 )''',
            variables: [Variable.withInt(sourceId), Variable.withInt(targetId)],
          )
          .get();
      final aiTagsByBody = <int, Set<String>>{};
      for (final ar in aiRows) {
        (aiTagsByBody[ar.read<int>('body_id')] ??= <String>{}).add(
          ar.read<String>('tag'),
        );
      }
      if (memberRows.isEmpty) {
        await _db.customStatement(
          'DELETE FROM pose_auto_clusters WHERE id = ?',
          [sourceId],
        );
        return targetId;
      }

      final targetCentroid = PoseFeature.fromBlob(
        targetRow.read<Uint8List>('centroid'),
        targetRow.read<int>('visible_mask'),
        scaleSource,
      );
      final sum = Float64List(34);
      final counts = List<int>.filled(17, 0);
      var mask = 0;
      final tagFreq = <String, int>{};
      final members = <({int bodyId, double similarity, PoseFeature feature})>[];

      for (final r in memberRows) {
        final bId = r.read<int>('body_id');
        final feat = PoseFeature.fromBlob(
          r.read<Uint8List>('feature'),
          r.read<int>('visible_mask'),
          scaleSource,
        );
        final straight = comparePoses(targetCentroid, feat, allowMirror: false);
        final flipped = comparePoses(
          targetCentroid,
          mirrorFeature(feat),
          allowMirror: false,
        );
        final useMirror =
            flipped != null && (straight == null || flipped.score > straight.score);
        final aligned = useMirror ? mirrorFeature(feat) : feat;
        for (var i = 0; i < 17; i++) {
          if (aligned.mask & (1 << i) == 0) continue;
          sum[2 * i] += aligned.data[2 * i];
          sum[2 * i + 1] += aligned.data[2 * i + 1];
          counts[i]++;
          mask |= 1 << i;
        }
        final mergedTags = decodeTags(r.read<String>('tags')).toSet();
        final aiTags = aiTagsByBody[bId];
        if (aiTags != null) mergedTags.addAll(aiTags);
        for (final t in mergedTags) {
          tagFreq[t] = (tagFreq[t] ?? 0) + 1;
        }
        members.add((
          bodyId: bId,
          similarity: r.read<double>('sim'),
          feature: feat,
        ));
      }

      final centroidData = Float32List(34);
      for (var i = 0; i < 17; i++) {
        if (counts[i] > 0) {
          centroidData[2 * i] = sum[2 * i] / counts[i];
          centroidData[2 * i + 1] = sum[2 * i + 1] / counts[i];
        }
      }
      final newCentroid = PoseFeature(centroidData, mask, scaleSource);
      final rescored = <({int bodyId, double similarity})>[];
      for (final m in members) {
        final match = comparePoses(newCentroid, m.feature);
        rescored.add((
          bodyId: m.bodyId,
          similarity: match?.similarity ?? m.similarity,
        ));
      }
      rescored.sort((a, b) => b.similarity.compareTo(a.similarity));
      final topSamples = [for (final m in rescored.take(4)) m.bodyId];
      final minTagCount = (rescored.length * 0.6).ceil();
      final consensus = [
        for (final e in tagFreq.entries)
          if (e.value >= minTagCount) e.key,
      ]..sort();
      final aiHint = await _topAiHint([
        for (final m in rescored.take(12)) m.bodyId,
      ]);

      await _db.customStatement(
        'DELETE FROM pose_auto_cluster_members WHERE cluster_id = ?',
        [targetId],
      );
      for (var start = 0; start < rescored.length; start += 200) {
        final end = math.min(start + 200, rescored.length);
        final chunk = rescored.sublist(start, end);
        final tuples = List.filled(chunk.length, '(?, ?, ?)').join(',');
        await _db.customStatement(
          'INSERT OR IGNORE INTO pose_auto_cluster_members (cluster_id, body_id, similarity) VALUES $tuples',
          [for (final m in chunk) ...[targetId, m.bodyId, m.similarity]],
        );
      }
      await _db.customStatement(
        '''UPDATE pose_auto_clusters
           SET centroid = ?, visible_mask = ?, sample_body_ids = ?, body_count = ?, tags = ?, ai_hint = ?
           WHERE id = ?''',
        [
          newCentroid.toBlob(),
          newCentroid.mask,
          jsonEncode(topSamples),
          rescored.length,
          encodeTags(consensus),
          aiHint,
          targetId,
        ],
      );
      await _db.customStatement(
        'DELETE FROM pose_auto_clusters WHERE id = ?',
        [sourceId],
      );
      return targetId;
    });
  }
}

Future<List<AutoClusterBucketResult>> _clusterIsolated(
  List<AutoClusterInput> inputs,
) => Isolate.run(() => clusterPoseBucket(inputs));
