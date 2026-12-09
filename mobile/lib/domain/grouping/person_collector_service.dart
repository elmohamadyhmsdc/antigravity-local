import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:drift/drift.dart';

import '../../data/api/dtos/embedding.dart';
import '../../data/db/app_database.dart';
import '../../data/index/embedding_index.dart';
import '../../data/repositories/people_repository.dart';
import '../scan/drawn_faces.dart';
import 'grouping_config.dart';
import 'grouping_inputs.dart';

enum CollectBand { almostCertain, likely, toughAngles }

enum PurityAction { splitToNewPerson, rejectAndUnassign, confirmAsCore }

class CollectCandidate {
  const CollectCandidate({
    required this.faceId,
    required this.mediaId,
    required this.cropPath,
    required this.score,
    required this.margin,
    required this.band,
    this.isVideo = false,
    this.timestampMs,
    this.facePx = 0,
  });

  final int faceId;
  final int? mediaId;
  final String? cropPath;
  final double score;
  final double margin;
  final CollectBand band;
  final bool isVideo;
  final int? timestampMs;
  final double facePx;
}

class MergeRadarCandidate {
  const MergeRadarCandidate({
    required this.person,
    required this.score,
    this.sampleCropPaths = const [],
  });

  final PersonSummary person;
  final double score;
  final List<String> sampleCropPaths;
}

class CollectSnapshot {
  const CollectSnapshot({
    required this.personId,
    required this.personKind,
    required this.totalAssigned,
    required this.almostCertain,
    required this.likely,
    required this.toughAngles,
    required this.mergeRadar,
    this.rivalNames = const {},
  });

  final int personId;
  final String personKind;
  final int totalAssigned;
  final List<CollectCandidate> almostCertain;
  final List<CollectCandidate> likely;
  final List<CollectCandidate> toughAngles;
  final List<MergeRadarCandidate> mergeRadar;
  final Map<int, String> rivalNames;

  int get totalCandidates =>
      almostCertain.length + likely.length + toughAngles.length;
}

class PurityCluster {
  const PurityCluster({
    required this.faceIds,
    required this.sampleCropPaths,
    required this.meanSimToCore,
    required this.isCore,
    this.confirmedCount = 0,
  });

  final List<int> faceIds;
  final List<String> sampleCropPaths;
  final double meanSimToCore;
  final bool isCore;
  final int confirmedCount;
}

class PurityReport {
  const PurityReport({
    required this.personId,
    this.personKind = 'person',
    required this.core,
    required this.intruders,
    required this.outlierFaceIds,
    this.outlierCropPaths = const {},
  });

  final int personId;
  final String personKind;
  final PurityCluster core;
  final List<PurityCluster> intruders;
  final List<int> outlierFaceIds;
  final Map<int, String?> outlierCropPaths;

  bool get isClean => intruders.isEmpty && outlierFaceIds.isEmpty;
}

class CollectCommitResult {
  const CollectCommitResult({
    required this.addedCount,
    required this.rejectedCount,
    required this.snapshot,
  });

  final int addedCount;
  final int rejectedCount;
  final CollectSnapshot snapshot;
}

class _CollectorThresholds {
  const _CollectorThresholds({
    required this.dim,
    required this.minPx,
    required this.almostCertainScore,
    required this.almostCertainMargin,
    required this.likelyScore,
    required this.toughScore,
    required this.mergeRadarScore,
    required this.purityEdgeFloor,
    required this.purityPairCreateBar,
    required this.purityOutlierFloor,
    required this.v2VetoFloor,
  });

  factory _CollectorThresholds.forKind(String kind) {
    if (kind == 'character') {
      return const _CollectorThresholds(
        dim: characterEmbeddingDim,
        minPx: groupingMinCharacterFacePx,
        almostCertainScore: 0.86,
        almostCertainMargin: 0.05,
        likelyScore: 0.78,
        toughScore: 0.70,
        mergeRadarScore: 0.80,
        purityEdgeFloor: 0.78,
        purityPairCreateBar: 0.85,
        purityOutlierFloor: 0.65,
        v2VetoFloor: 0.70,
      );
    }
    return const _CollectorThresholds(
      dim: embeddingDim,
      minPx: groupingMinFacePx,
      almostCertainScore: 0.52,
      almostCertainMargin: 0.08,
      likelyScore: 0.38,
      toughScore: 0.28,
      mergeRadarScore: 0.42,
      purityEdgeFloor: 0.42,
      purityPairCreateBar: 0.60,
      purityOutlierFloor: 0.25,
      v2VetoFloor: 0.25,
    );
  }

  final int dim;
  final double minPx;
  final double almostCertainScore;
  final double almostCertainMargin;
  final double likelyScore;
  final double toughScore;
  final double mergeRadarScore;
  final double purityEdgeFloor;
  final double purityPairCreateBar;
  final double purityOutlierFloor;
  final double v2VetoFloor;
}

Float32List _normalizeUnit(Float32List v) {
  var sum = 0.0;
  for (var i = 0; i < v.length; i++) {
    sum += v[i] * v[i];
  }
  final out = Float32List(v.length);
  if (!sum.isFinite || sum <= 1e-16) return out;
  final inv = 1.0 / math.sqrt(sum);
  for (var i = 0; i < v.length; i++) {
    out[i] = v[i] * inv;
  }
  return out;
}

double _dotProd(Float32List a, Float32List b) {
  var s = 0.0;
  for (var i = 0; i < a.length; i++) {
    s += a[i] * b[i];
  }
  return s;
}

Float32List _weightedMeanUnit(
  List<Float32List> vectors,
  List<double> weights,
  int dim,
) {
  final sum = Float64List(dim);
  for (var i = 0; i < vectors.length; i++) {
    final w = weights[i];
    final v = vectors[i];
    for (var d = 0; d < dim; d++) {
      sum[d] += v[d] * w;
    }
  }
  return _normalizeUnit(Float32List.fromList(sum));
}

/// Deterministic spherical k-means sub-prototypes over a person's saved unit vectors.
/// Returns `const []` when fewer than 6 vectors are given; drops singleton sub-clusters
/// unless every non-empty sub-cluster is a singleton.
List<Float32List> buildDartSubPrototypes(
  List<Float32List> unitVectors,
  List<double> qualities, {
  int maxK = 6,
}) {
  final n = unitVectors.length;
  if (n < 6) return const [];
  if (qualities.length != n) {
    throw ArgumentError(
      'qualities length (${qualities.length}) must match unitVectors length ($n)',
    );
  }
  final dim = unitVectors.first.length;
  final m = [for (final v in unitVectors) _normalizeUnit(v)];
  final q = [
    for (final qv in qualities)
      qv.isFinite ? qv.clamp(0.05, 1.0).toDouble() : 0.05,
  ];
  final k = math.min(maxK, math.max(2, n ~/ 12));

  // Deterministic farthest-first seeding starting from index 0 (caller passes best/trusted first).
  final centers = <Float32List>[m[0]];
  final maxSim = List<double>.generate(n, (i) => _dotProd(m[i], m[0]));
  while (centers.length < k) {
    var nxt = 0;
    var lowest = double.infinity;
    for (var i = 0; i < n; i++) {
      if (maxSim[i] < lowest) {
        lowest = maxSim[i];
        nxt = i;
      }
    }
    final picked = m[nxt];
    centers.add(picked);
    for (var i = 0; i < n; i++) {
      final sim = _dotProd(m[i], picked);
      if (sim > maxSim[i]) maxSim[i] = sim;
    }
  }

  var c = centers;
  final assign = List<int>.filled(n, 0);
  for (var iter = 0; iter < 5; iter++) {
    for (var i = 0; i < n; i++) {
      var bestIdx = 0;
      var bestSim = double.negativeInfinity;
      for (var ci = 0; ci < c.length; ci++) {
        final sim = _dotProd(m[i], c[ci]);
        if (sim > bestSim) {
          bestSim = sim;
          bestIdx = ci;
        }
      }
      assign[i] = bestIdx;
    }
    final next = <Float32List>[];
    for (var ci = 0; ci < c.length; ci++) {
      final sum = Float64List(dim);
      var any = false;
      for (var i = 0; i < n; i++) {
        if (assign[i] != ci) continue;
        any = true;
        final w = q[i];
        final v = m[i];
        for (var d = 0; d < dim; d++) {
          sum[d] += v[d] * w;
        }
      }
      if (any) {
        final unit = _normalizeUnit(Float32List.fromList(sum));
        if (unit.any((x) => x != 0)) next.add(unit);
      }
    }
    if (next.isEmpty) break;
    c = next;
  }

  for (var i = 0; i < n; i++) {
    var bestIdx = 0;
    var bestSim = double.negativeInfinity;
    for (var ci = 0; ci < c.length; ci++) {
      final sim = _dotProd(m[i], c[ci]);
      if (sim > bestSim) {
        bestSim = sim;
        bestIdx = ci;
      }
    }
    assign[i] = bestIdx;
  }

  final kept = <Float32List>[];
  final nonEmpty = <Float32List>[];
  for (var ci = 0; ci < c.length; ci++) {
    final sum = Float64List(dim);
    var cnt = 0;
    for (var i = 0; i < n; i++) {
      if (assign[i] != ci) continue;
      cnt++;
      final w = q[i];
      final v = m[i];
      for (var d = 0; d < dim; d++) {
        sum[d] += v[d] * w;
      }
    }
    if (cnt >= 1) {
      final vec = _normalizeUnit(Float32List.fromList(sum));
      if (vec.any((x) => x != 0)) {
        nonEmpty.add(vec);
        if (cnt >= 2) kept.add(vec);
      }
    }
  }
  return kept.isNotEmpty ? kept : nonEmpty;
}

class _IdentityModelData {
  const _IdentityModelData({
    required this.proto,
    required this.subPrototypes,
    required this.members,
    this.protoV2,
    this.subPrototypesV2 = const [],
    this.membersV2 = const [],
  });

  final Float32List proto;
  final List<Float32List> subPrototypes;
  final List<Float32List> members;
  final Float32List? protoV2;
  final List<Float32List> subPrototypesV2;
  final List<Float32List> membersV2;
}

double _scoreAgainstModel(
  Float32List vec,
  _IdentityModelData model, {
  int topK = 3,
}) {
  final protoSim = _dotProd(vec, model.proto);
  var topKMean = protoSim;
  if (model.members.isNotEmpty) {
    final kk = math.min(topK, model.members.length);
    final top = List<double>.filled(kk, double.negativeInfinity);
    for (final m in model.members) {
      final sim = _dotProd(vec, m);
      var minIdx = 0;
      for (var i = 1; i < kk; i++) {
        if (top[i] < top[minIdx]) minIdx = i;
      }
      if (sim > top[minIdx]) top[minIdx] = sim;
    }
    var sum = 0.0;
    for (final v in top) {
      sum += v;
    }
    topKMean = sum / kk;
  }
  if (model.subPrototypes.isNotEmpty) {
    var bestSub = double.negativeInfinity;
    for (final s in model.subPrototypes) {
      final sim = _dotProd(vec, s);
      if (sim > bestSub) bestSub = sim;
    }
    return 0.25 * protoSim + 0.45 * bestSub + 0.30 * topKMean;
  }
  if (model.members.isNotEmpty) {
    return 0.50 * protoSim + 0.50 * topKMean;
  }
  return protoSim;
}

double _scoreWithOptionalV2(
  Float32List v1,
  Float32List? v2,
  _IdentityModelData model, {
  required double vetoFloor,
}) {
  final s1 = _scoreAgainstModel(v1, model);
  if (v2 == null || model.protoV2 == null) return s1;
  final modelV2 = _IdentityModelData(
    proto: model.protoV2!,
    subPrototypes: model.subPrototypesV2,
    members: model.membersV2,
  );
  final s2 = _scoreAgainstModel(v2, modelV2);
  if (math.min(s1, s2) < vetoFloor) return math.min(s1, s2);
  return 0.45 * s1 + 0.55 * s2;
}

_IdentityModelData _buildModelData(
  List<Float32List> sortedUnits,
  List<double> sortedQualities,
  List<bool> sortedConfirmed,
  int dim, {
  List<Float32List?>? sortedV2,
  int memberCap = 100,
}) {
  final weights = [
    for (var i = 0; i < sortedUnits.length; i++)
      sortedQualities[i] *
          sortedQualities[i] *
          (sortedConfirmed[i] ? 2.0 : 1.0),
  ];
  final proto = _weightedMeanUnit(sortedUnits, weights, dim);
  final maxSubK = sortedUnits.length >= 30 ? 12 : 6;
  final subPrototypes = buildDartSubPrototypes(
    sortedUnits.length > 600 ? sortedUnits.sublist(0, 600) : sortedUnits,
    sortedQualities.length > 600
        ? sortedQualities.sublist(0, 600)
        : sortedQualities,
    maxK: maxSubK,
  );
  final members = _diverseMembers(sortedUnits, cap: memberCap);

  Float32List? protoV2;
  List<Float32List> subProtosV2 = const [];
  List<Float32List> membersV2 = const [];
  if (sortedV2 != null) {
    final v2Vecs = <Float32List>[];
    final v2Weights = <double>[];
    final v2Quals = <double>[];
    for (var i = 0; i < sortedV2.length; i++) {
      final v2 = sortedV2[i];
      if (v2 == null) continue;
      final u2 = _normalizeUnit(v2);
      if (u2.any((x) => x != 0)) {
        v2Vecs.add(u2);
        v2Weights.add(weights[i]);
        v2Quals.add(sortedQualities[i]);
      }
    }
    if (v2Vecs.isNotEmpty) {
      protoV2 = _weightedMeanUnit(v2Vecs, v2Weights, v2Vecs.first.length);
      subProtosV2 = buildDartSubPrototypes(
        v2Vecs,
        v2Quals,
        maxK: v2Vecs.length >= 30 ? 12 : 6,
      );
      membersV2 = _diverseMembers(v2Vecs, cap: memberCap);
    }
  }

  return _IdentityModelData(
    proto: proto,
    subPrototypes: subPrototypes,
    members: members,
    protoV2: protoV2,
    subPrototypesV2: subProtosV2,
    membersV2: membersV2,
  );
}

List<Float32List> _diverseMembers(List<Float32List> sortedUnits, {int cap = 100}) {
  if (sortedUnits.length <= cap) return sortedUnits;
  final half = cap ~/ 2;
  final chosenIndices = List<int>.generate(half, (i) => i);
  final pool = sortedUnits.length <= 600
      ? List<int>.generate(sortedUnits.length, (i) => i)
      : [for (var i = 0; i < 600; i++) i * sortedUnits.length ~/ 600];
  final nearest = List<double>.filled(sortedUnits.length, double.negativeInfinity);
  void touch(int idx) {
    final added = sortedUnits[idx];
    for (final i in pool) {
      final sim = _dotProd(sortedUnits[i], added);
      if (sim > nearest[i]) nearest[i] = sim;
    }
  }

  for (final c in chosenIndices) {
    touch(c);
  }
  final taken = chosenIndices.toSet();
  while (chosenIndices.length < cap) {
    var pick = -1;
    var lowest = double.infinity;
    for (final i in pool) {
      if (taken.contains(i)) continue;
      if (nearest[i] < lowest) {
        lowest = nearest[i];
        pick = i;
      }
    }
    if (pick < 0) break;
    chosenIndices.add(pick);
    taken.add(pick);
    touch(pick);
  }
  return [for (final i in chosenIndices) sortedUnits[i]];
}

class _RawFaceCandidate {
  const _RawFaceCandidate({
    required this.faceId,
    required this.mediaId,
    required this.cropPath,
    required this.isVideo,
    required this.timestampMs,
    required this.facePx,
    required this.unit,
    this.v2Unit,
  });

  final int faceId;
  final int? mediaId;
  final String? cropPath;
  final bool isVideo;
  final int? timestampMs;
  final double facePx;
  final Float32List unit;
  final Float32List? v2Unit;
}

class _ScoredCandidateData {
  const _ScoredCandidateData({
    required this.faceId,
    required this.mediaId,
    required this.cropPath,
    required this.isVideo,
    required this.timestampMs,
    required this.facePx,
    required this.score,
    required this.margin,
    required this.band,
  });

  final int faceId;
  final int? mediaId;
  final String? cropPath;
  final bool isVideo;
  final int? timestampMs;
  final double facePx;
  final double score;
  final double margin;
  final CollectBand band;
}

class _PurityFaceInput {
  const _PurityFaceInput({
    required this.id,
    required this.unit,
    required this.v2Unit,
    required this.quality,
    required this.frameKey,
    required this.cropPath,
    required this.confirmed,
  });

  final int id;
  final Float32List unit;
  final Float32List? v2Unit;
  final double quality;
  final String? frameKey;
  final String? cropPath;
  final bool confirmed;
}

class _PurityResultData {
  const _PurityResultData({
    required this.coreIndices,
    required this.intruderGroups,
    required this.outlierIndices,
    required this.confirmedCoreCount,
  });

  final List<int> coreIndices;
  final List<({List<int> indices, double meanSimToCore})> intruderGroups;
  final List<int> outlierIndices;
  final int confirmedCoreCount;
}

/// On-device Smart Collector (Active Learning), Merge Radar, and Purity Split
/// engine backed by the local SQLite database and optional [EmbeddingIndex].
class PersonCollectorService {
  PersonCollectorService(this._db, {this.index});

  final AppDatabase _db;
  final EmbeddingIndex? index;

  Float32List? _parseVector(Uint8List blob, int dim, String kind) {
    try {
      final v = vectorFromBlob(blob);
      if (v.length != dim) return null;
      for (final x in v) {
        if (!x.isFinite) return null;
      }
      if (kind == 'person' && isDrawnFace(v)) return null;
      final u = _normalizeUnit(v);
      return u.any((x) => x != 0) ? u : null;
    } on FormatException {
      return null;
    }
  }

  Float32List? _parseV2Vector(Uint8List? blob, String? modelId, String kind) {
    if (kind != 'person' || blob == null) return null;
    if (modelId != null && modelId != 'glintr100@1') return null;
    try {
      final v = vectorFromBlob(blob);
      if (v.length != embeddingDim) return null;
      for (final x in v) {
        if (!x.isFinite) return null;
      }
      final u = _normalizeUnit(v);
      return u.any((x) => x != 0) ? u : null;
    } on FormatException {
      return null;
    }
  }

  Float32List? _resolveV2(
    int faceId,
    QueryRow row,
    String kind,
    Map<int, Float32List>? overrideMap,
  ) {
    final override = overrideMap?[faceId];
    if (override != null) {
      final u = _normalizeUnit(override);
      return u.any((x) => x != 0) ? u : null;
    }
    return _parseV2Vector(
      row.readNullable<Uint8List>('glint_embedding'),
      row.readNullable<String>('glint_model_id'),
      kind,
    );
  }

  Future<Set<(int, int?)>> _occupiedFramesForPerson(int personId) async {
    final rows = await _db
        .customSelect(
          '''
          SELECT f.media_id, f.frame_number
          FROM faces f
          WHERE f.person_id = ?1 AND f.hidden = 0
            AND (f.ownership IS NULL OR f.ownership != 'none')
            AND f.media_id IS NOT NULL
          UNION
          SELECT d.media_id, d.frame_number
          FROM faces f
          JOIN media_detections d ON d.kind = 'f' AND d.ref_id = f.id
          JOIN media m ON m.id = d.media_id
          WHERE f.person_id = ?1 AND f.hidden = 0
            AND (f.ownership IS NULL OR f.ownership != 'none')
            AND (m.kind = 'photo' OR d.frame_number IS NOT NULL)
          ''',
          variables: [Variable.withInt(personId)],
          readsFrom: {_db.faces, _db.mediaDetections, _db.media},
        )
        .get();
    return {
      for (final r in rows)
        if (r.readNullable<int>('media_id') != null)
          (r.read<int>('media_id'), r.readNullable<int>('frame_number')),
    };
  }

  /// Scans unassigned faces and unnamed candidate clusters for [personId],
  /// returning confidence-banded candidates with rival margin protection and
  /// Merge Radar suggestions.
  Future<CollectSnapshot> scanForPerson(
    int personId, {
    int maxCandidates = 500,
    Map<int, Float32List>? v2VectorsByFaceId,
  }) async {
    final personRow = await (_db.select(
      _db.persons,
    )..where((p) => p.id.equals(personId))).getSingleOrNull();
    if (personRow == null) {
      return CollectSnapshot(
        personId: personId,
        personKind: 'person',
        totalAssigned: 0,
        almostCertain: const [],
        likely: const [],
        toughAngles: const [],
        mergeRadar: const [],
      );
    }
    final kind = personRow.kind;
    final thresholds = _CollectorThresholds.forKind(kind);
    final libraryModel = await activeEmbeddingModel(_db, kind);

    final totalAssignedRow = await _db
        .customSelect(
          'SELECT COUNT(*) AS n FROM faces WHERE person_id = ? AND hidden = 0',
          variables: [Variable.withInt(personId)],
          readsFrom: {_db.faces},
        )
        .getSingle();
    final totalAssigned = totalAssignedRow.read<int>('n');

    final targetRows = await _db
        .customSelect(
          '''
          SELECT f.id, f.quality_score, f.embedding, f.glint_embedding, f.glint_model_id,
                 EXISTS (
                   SELECT 1 FROM face_confirmations c
                   WHERE c.face_id = f.id AND c.person_id = f.person_id
                 ) AS confirmed
          FROM faces f
          WHERE f.person_id = ?1 AND f.hidden = 0
            AND (f.ownership IS NULL OR f.ownership != 'none')
            AND f.face_px >= ?2
            AND (?3 IS NULL OR f.model_id = ?3)
            AND NOT EXISTS (
              SELECT 1 FROM review_doubtful d
              WHERE d.face_id = f.id AND d.person_id = f.person_id
            )
          ORDER BY confirmed DESC, f.quality_score DESC, f.id ASC
          ''',
          variables: [
            Variable.withInt(personId),
            Variable.withReal(thresholds.minPx),
            Variable<String>(libraryModel),
          ],
          readsFrom: {_db.faces, _db.faceConfirmations, _db.reviewDoubtful},
        )
        .get();

    final targetFaceIds = <int>{};
    final targetUnits = <Float32List>[];
    final targetQualities = <double>[];
    final targetConfirmed = <bool>[];
    final targetV2 = <Float32List?>[];
    for (final r in targetRows) {
      final fid = r.read<int>('id');
      targetFaceIds.add(fid);
      final q = r.read<double>('quality_score');
      final u = _parseVector(
        r.read<Uint8List>('embedding'),
        thresholds.dim,
        kind,
      );
      if (u == null || !q.isFinite) continue;
      targetUnits.add(u);
      targetQualities.add(q.clamp(0.05, 1.0).toDouble());
      targetConfirmed.add(r.read<bool>('confirmed'));
      targetV2.add(_resolveV2(fid, r, kind, v2VectorsByFaceId));
    }

    if (targetUnits.isEmpty) {
      return CollectSnapshot(
        personId: personId,
        personKind: kind,
        totalAssigned: totalAssigned,
        almostCertain: const [],
        likely: const [],
        toughAngles: const [],
        mergeRadar: const [],
      );
    }

    _IdentityModelData buildTargetModel() => _buildModelData(
      targetUnits,
      targetQualities,
      targetConfirmed,
      thresholds.dim,
      sortedV2: targetV2,
    );
    final targetModel = targetUnits.length > 100
        ? await Isolate.run(buildTargetModel)
        : buildTargetModel();

    final occupiedFrames = await _occupiedFramesForPerson(personId);

    // Load ALL rival named people of the same kind (including locked ones) for margin protection.
    final rivalRows = await _db
        .customSelect(
          '''
          SELECT p.id AS pid, p.name AS pname, f.id AS fid, f.quality_score, f.embedding,
                 f.glint_embedding, f.glint_model_id,
                 EXISTS (
                   SELECT 1 FROM face_confirmations c
                   WHERE c.face_id = f.id AND c.person_id = f.person_id
                 ) AS confirmed
          FROM persons p
          JOIN faces f ON f.person_id = p.id
          WHERE p.kind = ?1 AND p.id != ?2 AND p.hidden = 0
            AND p.name IS NOT NULL AND TRIM(p.name) != ''
            AND f.hidden = 0 AND (f.ownership IS NULL OR f.ownership != 'none')
            AND f.face_px >= ?3
            AND (?4 IS NULL OR f.model_id = ?4)
            AND NOT EXISTS (
              SELECT 1 FROM review_doubtful d
              WHERE d.face_id = f.id AND d.person_id = f.person_id
            )
          ORDER BY p.id ASC, confirmed DESC, f.quality_score DESC, f.id ASC
          ''',
          variables: [
            Variable.withString(kind),
            Variable.withInt(personId),
            Variable.withReal(thresholds.minPx),
            Variable<String>(libraryModel),
          ],
          readsFrom: {
            _db.persons,
            _db.faces,
            _db.faceConfirmations,
            _db.reviewDoubtful,
          },
        )
        .get();

    final rivalNames = <int, String>{};
    final rivalUnits = <int, List<Float32List>>{};
    final rivalQuals = <int, List<double>>{};
    final rivalConfirmed = <int, List<bool>>{};
    final rivalV2 = <int, List<Float32List?>>{};
    for (final r in rivalRows) {
      final pid = r.read<int>('pid');
      final name = r.readNullable<String>('pname')?.trim();
      if (name == null || name.isEmpty) continue;
      final q = r.read<double>('quality_score');
      final u = _parseVector(
        r.read<Uint8List>('embedding'),
        thresholds.dim,
        kind,
      );
      if (u == null || !q.isFinite) continue;
      rivalNames[pid] = name;
      rivalUnits.putIfAbsent(pid, () => []).add(u);
      rivalQuals.putIfAbsent(pid, () => []).add(q.clamp(0.05, 1.0).toDouble());
      rivalConfirmed.putIfAbsent(pid, () => []).add(r.read<bool>('confirmed'));
      rivalV2
          .putIfAbsent(pid, () => [])
          .add(_resolveV2(r.read<int>('fid'), r, kind, v2VectorsByFaceId));
    }

    List<_IdentityModelData> buildRivalModels() => [
      for (final pid in rivalUnits.keys)
        _buildModelData(
          rivalUnits[pid]!,
          rivalQuals[pid]!,
          rivalConfirmed[pid]!,
          thresholds.dim,
          sortedV2: rivalV2[pid],
          memberCap: 50,
        ),
    ];
    final rivalModels = rivalRows.length > 100
        ? await Isolate.run(buildRivalModels)
        : buildRivalModels();

    // Fast prefilter via EmbeddingIndex.topK when available & populated for 'person'.
    // Pre-filter to eligible unassigned IDs (ID-only query, no embedding blobs)
    // so >2,000 high-similarity assigned/dismissed/rejected faces cannot
    // saturate the top-K limit before eligible candidates are considered.
    Set<int>? shortlistIds;
    final idx = index;
    if (idx != null && kind == 'person') {
      final eligibleIds = await _loadEligibleUnassignedIds(
        personId: personId,
        kind: kind,
        minPx: thresholds.minPx,
        libraryModel: libraryModel,
      );
      if (eligibleIds.isEmpty) {
        shortlistIds = const {};
      } else if (await idx.size() > 0) {
        final queries = <Float32List>[
          targetModel.proto,
          if (targetModel.subPrototypes.isNotEmpty)
            ...targetModel.subPrototypes
          else
            ...targetModel.members,
        ];
        final hits = await idx.topK(
          queries,
          minCosine: thresholds.toughScore - 0.12,
          limit: math.max(maxCandidates * 4, 2000),
          excludeIds: targetFaceIds,
          includeIds: eligibleIds,
        );
        shortlistIds = {for (final h in hits) h.id};
      }
    }

    final rawCandidates = <_RawFaceCandidate>[];
    if (shortlistIds == null || shortlistIds.isNotEmpty) {
      final candidateRows = await _loadEligibleUnassigned(
        personId: personId,
        kind: kind,
        minPx: thresholds.minPx,
        libraryModel: libraryModel,
        shortlistIds: shortlistIds,
      );
      final candidateIds = [for (final r in candidateRows) r.read<int>('id')];
      final aliasOccurrences = await _occurrencesForFaces(candidateIds);
      for (final r in candidateRows) {
        final fid = r.read<int>('id');
        final directMedia = r.readNullable<int>('media_id');
        final directFrame = r.readNullable<int>('frame_number');
        if (directMedia != null &&
            occupiedFrames.contains((directMedia, directFrame))) {
          continue;
        }
        final aliases = aliasOccurrences[fid];
        if (aliases != null && aliases.any(occupiedFrames.contains)) {
          continue;
        }
        final u = _parseVector(
          r.read<Uint8List>('embedding'),
          thresholds.dim,
          kind,
        );
        if (u == null) continue;
        rawCandidates.add(
          _RawFaceCandidate(
            faceId: fid,
            mediaId: directMedia,
            cropPath: r.readNullable<String>('crop_path'),
            isVideo: r.readNullable<String>('media_kind') == 'video',
            timestampMs: r.readNullable<int>('timestamp_ms'),
            facePx: r.read<double>('face_px'),
            unit: u,
            v2Unit: _resolveV2(fid, r, kind, v2VectorsByFaceId),
          ),
        );
      }
    }

    List<_ScoredCandidateData> scoreCandidates() {
      final results = <_ScoredCandidateData>[];
      for (final c in rawCandidates) {
        final score = _scoreWithOptionalV2(
          c.unit,
          c.v2Unit,
          targetModel,
          vetoFloor: thresholds.v2VetoFloor,
        );
        if (score < thresholds.toughScore) continue;
        var bestRival = 0.0;
        for (final rival in rivalModels) {
          final rScore = _scoreWithOptionalV2(
            c.unit,
            c.v2Unit,
            rival,
            vetoFloor: thresholds.v2VetoFloor,
          );
          if (rScore > bestRival) bestRival = rScore;
        }
        final margin = score - bestRival;
        final band =
            (score >= thresholds.almostCertainScore &&
                margin >= thresholds.almostCertainMargin)
            ? CollectBand.almostCertain
            : score >= thresholds.likelyScore
            ? CollectBand.likely
            : CollectBand.toughAngles;
        results.add(
          _ScoredCandidateData(
            faceId: c.faceId,
            mediaId: c.mediaId,
            cropPath: c.cropPath,
            isVideo: c.isVideo,
            timestampMs: c.timestampMs,
            facePx: c.facePx,
            score: score,
            margin: margin,
            band: band,
          ),
        );
      }
      results.sort((a, b) {
        final byScore = b.score.compareTo(a.score);
        return byScore != 0 ? byScore : a.faceId.compareTo(b.faceId);
      });
      return results.length <= maxCandidates
          ? results
          : results.sublist(0, maxCandidates);
    }

    final scored = rawCandidates.isEmpty
        ? const <_ScoredCandidateData>[]
        : rawCandidates.length > 250
        ? await Isolate.run(scoreCandidates)
        : scoreCandidates();

    final almostCertain = <CollectCandidate>[];
    final likely = <CollectCandidate>[];
    final toughAngles = <CollectCandidate>[];
    for (final s in scored) {
      final candidate = CollectCandidate(
        faceId: s.faceId,
        mediaId: s.mediaId,
        cropPath: s.cropPath,
        score: s.score,
        margin: s.margin,
        band: s.band,
        isVideo: s.isVideo,
        timestampMs: s.timestampMs,
        facePx: s.facePx,
      );
      switch (s.band) {
        case CollectBand.almostCertain:
          almostCertain.add(candidate);
        case CollectBand.likely:
          likely.add(candidate);
        case CollectBand.toughAngles:
          toughAngles.add(candidate);
      }
    }

    final mergeRadar = await _computeMergeRadar(
      personId: personId,
      kind: kind,
      thresholds: thresholds,
      libraryModel: libraryModel,
      targetModel: targetModel,
      v2VectorsByFaceId: v2VectorsByFaceId,
    );

    return CollectSnapshot(
      personId: personId,
      personKind: kind,
      totalAssigned: totalAssigned,
      almostCertain: almostCertain,
      likely: likely,
      toughAngles: toughAngles,
      mergeRadar: mergeRadar,
      rivalNames: rivalNames,
    );
  }

  Future<Set<int>> _loadEligibleUnassignedIds({
    required int personId,
    required String kind,
    required double minPx,
    required String? libraryModel,
  }) async {
    final rows = await _db
        .customSelect(
          '''
          SELECT f.id
          FROM faces f
          WHERE f.person_id IS NULL AND f.hidden = 0 AND f.review_dismissed = 0
            AND (f.ownership IS NULL OR f.ownership != 'none')
            AND f.kind = ?1 AND f.face_px >= ?2
            AND (?3 IS NULL OR f.model_id = ?3)
            AND NOT EXISTS (
              SELECT 1 FROM face_rejections r
              WHERE r.face_id = f.id AND r.person_id = ?4
            )
          ''',
          variables: [
            Variable.withString(kind),
            Variable.withReal(minPx),
            Variable<String>(libraryModel),
            Variable.withInt(personId),
          ],
          readsFrom: {_db.faces, _db.faceRejections},
        )
        .get();
    return {for (final r in rows) r.read<int>('id')};
  }

  Future<List<QueryRow>> _loadEligibleUnassigned({
    required int personId,
    required String kind,
    required double minPx,
    required String? libraryModel,
    required Set<int>? shortlistIds,
  }) async {
    if (shortlistIds == null) {
      return _db
          .customSelect(
            '''
            SELECT f.id, f.media_id, f.frame_number, f.crop_path, f.embedding,
                   f.glint_embedding, f.glint_model_id, f.timestamp_ms, f.face_px, m.kind AS media_kind
            FROM faces f
            LEFT JOIN media m ON m.id = f.media_id
            WHERE f.person_id IS NULL AND f.hidden = 0 AND f.review_dismissed = 0
              AND (f.ownership IS NULL OR f.ownership != 'none')
              AND f.kind = ?1 AND f.face_px >= ?2
              AND (?3 IS NULL OR f.model_id = ?3)
              AND NOT EXISTS (
                SELECT 1 FROM face_rejections r
                WHERE r.face_id = f.id AND r.person_id = ?4
              )
            ORDER BY f.id ASC
            ''',
            variables: [
              Variable.withString(kind),
              Variable.withReal(minPx),
              Variable<String>(libraryModel),
              Variable.withInt(personId),
            ],
            readsFrom: {_db.faces, _db.media, _db.faceRejections},
          )
          .get();
    }
    final out = <QueryRow>[];
    final ids = shortlistIds.toList()..sort();
    for (var i = 0; i < ids.length; i += 400) {
      final chunk = ids.sublist(i, math.min(i + 400, ids.length));
      final marks = List.filled(chunk.length, '?').join(',');
      final rows = await _db
          .customSelect(
            '''
            SELECT f.id, f.media_id, f.frame_number, f.crop_path, f.embedding,
                   f.glint_embedding, f.glint_model_id, f.timestamp_ms, f.face_px, m.kind AS media_kind
            FROM faces f
            LEFT JOIN media m ON m.id = f.media_id
            WHERE f.id IN ($marks)
              AND f.person_id IS NULL AND f.hidden = 0 AND f.review_dismissed = 0
              AND (f.ownership IS NULL OR f.ownership != 'none')
              AND f.kind = ? AND f.face_px >= ?
              AND (? IS NULL OR f.model_id = ?)
              AND NOT EXISTS (
                SELECT 1 FROM face_rejections r
                WHERE r.face_id = f.id AND r.person_id = ?
              )
            ORDER BY f.id ASC
            ''',
            variables: [
              for (final id in chunk) Variable.withInt(id),
              Variable.withString(kind),
              Variable.withReal(minPx),
              Variable<String>(libraryModel),
              Variable<String>(libraryModel),
              Variable.withInt(personId),
            ],
            readsFrom: {_db.faces, _db.media, _db.faceRejections},
          )
          .get();
      out.addAll(rows);
    }
    return out;
  }

  Future<Map<int, List<(int, int?)>>> _occurrencesForFaces(
    List<int> faceIds,
  ) async {
    if (faceIds.isEmpty) return const {};
    final out = <int, List<(int, int?)>>{};
    for (var i = 0; i < faceIds.length; i += 400) {
      final chunk = faceIds.sublist(i, math.min(i + 400, faceIds.length));
      final marks = List.filled(chunk.length, '?').join(',');
      final rows = await _db
          .customSelect(
            '''
            SELECT d.ref_id, d.media_id, d.frame_number
            FROM media_detections d
            JOIN media m ON m.id = d.media_id
            WHERE d.kind = 'f' AND d.ref_id IN ($marks)
              AND (m.kind = 'photo' OR d.frame_number IS NOT NULL)
            ''',
            variables: [for (final id in chunk) Variable.withInt(id)],
            readsFrom: {_db.mediaDetections, _db.media},
          )
          .get();
      for (final r in rows) {
        out
            .putIfAbsent(r.read<int>('ref_id'), () => [])
            .add((r.read<int>('media_id'), r.readNullable<int>('frame_number')));
      }
    }
    return out;
  }

  Future<List<MergeRadarCandidate>> _computeMergeRadar({
    required int personId,
    required String kind,
    required _CollectorThresholds thresholds,
    required String? libraryModel,
    required _IdentityModelData targetModel,
    required Map<int, Float32List>? v2VectorsByFaceId,
  }) async {
    // Find conflicts once per search instead of rebuilding both sides of the
    // shared-frame query for every face in each unnamed group.
    final rows = await _db
        .customSelect(
          '''
          WITH target_frames AS (
            SELECT media_id, frame_number FROM faces
            WHERE person_id = ?2 AND hidden = 0 AND media_id IS NOT NULL
            UNION
            SELECT d.media_id, d.frame_number FROM faces tf
            JOIN media_detections d ON d.kind = 'f' AND d.ref_id = tf.id
            JOIN media m ON m.id = d.media_id
            WHERE tf.person_id = ?2 AND tf.hidden = 0
              AND (m.kind = 'photo' OR d.frame_number IS NOT NULL)
          ),
          conflicting_people AS (
            SELECT cf.person_id FROM target_frames t
            JOIN faces cf
              ON cf.media_id = t.media_id AND cf.frame_number IS t.frame_number
            WHERE cf.hidden = 0 AND cf.person_id IS NOT NULL
            UNION
            SELECT cf.person_id FROM target_frames t
            JOIN media_detections d
              ON d.media_id = t.media_id AND d.frame_number IS t.frame_number
             AND d.kind = 'f'
            JOIN media m ON m.id = d.media_id
            JOIN faces cf ON cf.id = d.ref_id
            WHERE cf.hidden = 0 AND cf.person_id IS NOT NULL
              AND (m.kind = 'photo' OR d.frame_number IS NOT NULL)
          )
          SELECT p.id AS pid, f.id AS fid, f.quality_score, f.embedding, f.glint_embedding, f.glint_model_id, f.crop_path,
                 EXISTS (
                   SELECT 1 FROM face_confirmations c
                   WHERE c.face_id = f.id AND c.person_id = f.person_id
                 ) AS confirmed
          FROM persons p
          JOIN faces f ON f.person_id = p.id
          WHERE p.kind = ?1 AND p.id != ?2 AND p.hidden = 0
            AND (p.name IS NULL OR TRIM(p.name) = '')
            AND f.hidden = 0 AND (f.ownership IS NULL OR f.ownership != 'none')
            AND f.face_px >= ?3
            AND (?4 IS NULL OR f.model_id = ?4)
            AND NOT EXISTS (
              SELECT 1 FROM person_distinct d
              WHERE (d.person_a = ?2 AND d.person_b = p.id)
                 OR (d.person_b = ?2 AND d.person_a = p.id)
            )
            AND p.id NOT IN (SELECT person_id FROM conflicting_people)
          ORDER BY p.id ASC, confirmed DESC, f.quality_score DESC, f.id ASC
          ''',
          variables: [
            Variable.withString(kind),
            Variable.withInt(personId),
            Variable.withReal(thresholds.minPx),
            Variable<String>(libraryModel),
          ],
          readsFrom: {
            _db.persons,
            _db.faces,
            _db.faceConfirmations,
            _db.personDistinct,
            _db.mediaDetections,
            _db.media,
          },
        )
        .get();
    if (rows.isEmpty) return const [];

    final byPidUnits = <int, List<Float32List>>{};
    final byPidQuals = <int, List<double>>{};
    final byPidConf = <int, List<bool>>{};
    final byPidCrops = <int, List<String>>{};
    final byPidV2 = <int, List<Float32List?>>{};
    for (final r in rows) {
      final pid = r.read<int>('pid');
      final q = r.read<double>('quality_score');
      final u = _parseVector(
        r.read<Uint8List>('embedding'),
        thresholds.dim,
        kind,
      );
      if (u == null || !q.isFinite) continue;
      byPidUnits.putIfAbsent(pid, () => []).add(u);
      byPidQuals.putIfAbsent(pid, () => []).add(q.clamp(0.05, 1.0).toDouble());
      byPidConf.putIfAbsent(pid, () => []).add(r.read<bool>('confirmed'));
      final crop = r.readNullable<String>('crop_path');
      if (crop != null && crop.isNotEmpty) {
        final crops = byPidCrops.putIfAbsent(pid, () => []);
        if (crops.length < 4 && !crops.contains(crop)) crops.add(crop);
      }
      byPidV2
          .putIfAbsent(pid, () => [])
          .add(_resolveV2(r.read<int>('fid'), r, kind, v2VectorsByFaceId));
    }
    if (byPidUnits.isEmpty) return const [];

    List<({int personId, double score})> scoreRadar() {
      final hits = <({int personId, double score})>[];
      for (final MapEntry(key: pid, value: units) in byPidUnits.entries) {
        final v2 = byPidV2[pid]!;
        final model = _buildModelData(
          units,
          byPidQuals[pid]!,
          byPidConf[pid]!,
          thresholds.dim,
          sortedV2: v2,
          memberCap: 50,
        );
        final protoScore = _scoreWithOptionalV2(
          model.proto,
          model.protoV2,
          targetModel,
          vetoFloor: thresholds.v2VetoFloor,
        );
        final memberScores = <double>[
          for (var i = 0; i < math.min(50, units.length); i++)
            _scoreWithOptionalV2(
              units[i],
              v2[i],
              targetModel,
              vetoFloor: thresholds.v2VetoFloor,
            ),
        ]..sort((a, b) => b.compareTo(a));
        final topCount = math.min(5, memberScores.length);
        final topMemberMean = topCount == 0
            ? protoScore
            : memberScores.take(topCount).reduce((a, b) => a + b) / topCount;
        final score = 0.5 * protoScore + 0.5 * topMemberMean;
        if (score >= thresholds.mergeRadarScore) {
          hits.add((personId: pid, score: score));
        }
      }
      hits.sort((a, b) {
        final byScore = b.score.compareTo(a.score);
        return byScore != 0 ? byScore : a.personId.compareTo(b.personId);
      });
      return hits;
    }

    final scored = rows.length > 100 || byPidUnits.length > 50
        ? await Isolate.run(scoreRadar)
        : scoreRadar();

    if (scored.isEmpty) return const [];
    // Load PersonSummary rows cleanly via SQL without needing FileStore.
    final pids = [for (final h in scored) h.personId];
    final summaries = await _loadPersonSummaries(pids);
    return [
      for (final h in scored)
        if (summaries[h.personId] != null)
          MergeRadarCandidate(
            person: summaries[h.personId]!,
            score: h.score,
            sampleCropPaths: byPidCrops[h.personId] ?? const [],
          ),
    ];
  }

  Future<Map<int, PersonSummary>> _loadPersonSummaries(List<int> ids) async {
    if (ids.isEmpty) return const {};
    final out = <int, PersonSummary>{};
    for (var i = 0; i < ids.length; i += 400) {
      final chunk = ids.sublist(i, math.min(i + 400, ids.length));
      final marks = List.filled(chunk.length, '?').join(',');
      final rows = await _db
          .customSelect(
            '''
            SELECT p.id, p.name, p.created_at, p.hidden, p.favorite, p.pinned,
                   p.grouping_locked, p.kind, p.group_id,
                   (SELECT name FROM identity_groups g WHERE g.id = p.group_id) AS group_name,
                   (SELECT COUNT(*) FROM faces f WHERE f.person_id = p.id) AS face_count,
                   COALESCE(
                     (SELECT crop_path FROM faces WHERE id = p.avatar_face_id AND person_id = p.id AND hidden = 0),
                     (SELECT crop_path FROM faces WHERE person_id = p.id AND crop_path IS NOT NULL AND hidden = 0
                        ORDER BY quality_score DESC LIMIT 1)
                   ) AS avatar_crop
            FROM persons p
            WHERE p.id IN ($marks)
            ''',
            variables: [for (final id in chunk) Variable.withInt(id)],
            readsFrom: {_db.persons, _db.faces, _db.identityGroups},
          )
          .get();
      for (final r in rows) {
        final pid = r.read<int>('id');
        out[pid] = PersonSummary(
          id: pid,
          name: r.readNullable<String>('name'),
          faceCount: r.read<int>('face_count'),
          avatarCropPath: r.readNullable<String>('avatar_crop'),
          createdAt: DateTime.fromMillisecondsSinceEpoch(
            r.read<int>('created_at'),
          ),
          hidden: r.read<bool>('hidden'),
          favorite: r.read<bool>('favorite'),
          pinned: r.read<bool>('pinned'),
          groupingLocked: r.read<bool>('grouping_locked'),
          kind: r.read<String>('kind'),
          groupId: r.readNullable<int>('group_id'),
          groupName: r.readNullable<String>('group_name'),
        );
      }
    }
    return out;
  }

  /// Atomically confirms & assigns [acceptFaceIds] and rejects [rejectFaceIds],
  /// then immediately runs Active Learning ([scanForPerson]) to surface newly
  /// unlocked matches.
  Future<CollectCommitResult> commitBatch({
    required int personId,
    required List<int> acceptFaceIds,
    required List<int> rejectFaceIds,
    required PeopleRepository peopleRepo,
  }) async {
    final rejectSet = rejectFaceIds.toSet();
    final accept = [
      for (final id in acceptFaceIds.toSet())
        if (!rejectSet.contains(id)) id,
    ];
    final reject = rejectSet.toList();

    await _db.transaction(() async {
      if (accept.isNotEmpty) {
        await peopleRepo.assignFaces(accept, personId);
      }
      if (reject.isNotEmpty) {
        await peopleRepo.rejectFaces(reject, fromPersonId: personId);
      }
    });

    final snapshot = await scanForPerson(personId);
    return CollectCommitResult(
      addedCount: accept.length,
      rejectedCount: reject.length,
      snapshot: snapshot,
    );
  }

  /// Analyzes all non-hidden faces currently on [personId] via intra-person
  /// Mutual k-NN + Shared-Neighbor Weighted Label Propagation, separating
  /// the core identity from coherent intruder clusters and isolated outliers.
  Future<PurityReport> analyzePurity(
    int personId, {
    Map<int, Float32List>? v2VectorsByFaceId,
  }) async {
    final personRow = await (_db.select(
      _db.persons,
    )..where((p) => p.id.equals(personId))).getSingleOrNull();
    if (personRow == null) {
      return PurityReport(
        personId: personId,
        core: const PurityCluster(
          faceIds: [],
          sampleCropPaths: [],
          meanSimToCore: 1.0,
          isCore: true,
        ),
        intruders: const [],
        outlierFaceIds: const [],
      );
    }
    final kind = personRow.kind;
    final thresholds = _CollectorThresholds.forKind(kind);
    final libraryModel = await activeEmbeddingModel(_db, kind);

    final rows = await _db
        .customSelect(
          '''
          SELECT f.id, f.embedding, f.glint_embedding, f.glint_model_id, f.quality_score, f.media_id, f.frame_number, f.crop_path,
                 EXISTS (
                   SELECT 1 FROM face_confirmations c
                   WHERE c.face_id = f.id AND c.person_id = f.person_id
                 ) AS confirmed
          FROM faces f
          WHERE f.person_id = ?1 AND f.hidden = 0
            AND (f.ownership IS NULL OR f.ownership != 'none')
            AND (?2 IS NULL OR f.model_id = ?2)
          ORDER BY f.quality_score DESC, f.id ASC
          ''',
          variables: [Variable.withInt(personId), Variable<String>(libraryModel)],
          readsFrom: {_db.faces, _db.faceConfirmations},
        )
        .get();

    final inputs = <_PurityFaceInput>[];
    for (final r in rows) {
      final id = r.read<int>('id');
      final q = r.read<double>('quality_score');
      final u = _parseVector(r.read<Uint8List>('embedding'), thresholds.dim, kind);
      if (u == null || !q.isFinite) continue;
      inputs.add(
        _PurityFaceInput(
          id: id,
          unit: u,
          v2Unit: _resolveV2(id, r, kind, v2VectorsByFaceId),
          quality: q.clamp(0.05, 1.0).toDouble(),
          frameKey: frameKeyOf(
            r.readNullable<int>('media_id'),
            r.readNullable<int>('frame_number'),
          ),
          cropPath: r.readNullable<String>('crop_path'),
          confirmed: r.read<bool>('confirmed'),
        ),
      );
    }

    if (inputs.isEmpty) {
      return PurityReport(
        personId: personId,
        personKind: kind,
        core: const PurityCluster(
          faceIds: [],
          sampleCropPaths: [],
          meanSimToCore: 1.0,
          isCore: true,
        ),
        intruders: const [],
        outlierFaceIds: const [],
      );
    }

    final result = inputs.length > 64
        ? await Isolate.run(() => _computePurity(inputs, thresholds))
        : _computePurity(inputs, thresholds);

    List<String> cropsFor(List<int> indices) {
      final paths = <String>[];
      for (final idx in indices) {
        final crop = inputs[idx].cropPath;
        if (crop != null && crop.isNotEmpty && !paths.contains(crop)) {
          paths.add(crop);
          if (paths.length >= 6) break;
        }
      }
      return paths;
    }

    final coreFaceIds = [for (final idx in result.coreIndices) inputs[idx].id];
    final core = PurityCluster(
      faceIds: coreFaceIds,
      sampleCropPaths: cropsFor(result.coreIndices),
      meanSimToCore: 1.0,
      isCore: true,
      confirmedCount: result.confirmedCoreCount,
    );
    final intruders = [
      for (final g in result.intruderGroups)
        PurityCluster(
          faceIds: [for (final idx in g.indices) inputs[idx].id],
          sampleCropPaths: cropsFor(g.indices),
          meanSimToCore: g.meanSimToCore,
          isCore: false,
        ),
    ];
    final outlierFaceIds = [
      for (final idx in result.outlierIndices) inputs[idx].id,
    ];
    final outlierCropPaths = {
      for (final idx in result.outlierIndices)
        inputs[idx].id: inputs[idx].cropPath,
    };

    return PurityReport(
      personId: personId,
      personKind: kind,
      core: core,
      intruders: intruders,
      outlierFaceIds: outlierFaceIds,
      outlierCropPaths: outlierCropPaths,
    );
  }

  /// Applies a user decision from [PurityReport] to [faceIds].
  Future<void> applyPurityAction({
    required int personId,
    required List<int> faceIds,
    required PurityAction action,
    required PeopleRepository peopleRepo,
  }) async {
    if (faceIds.isEmpty) return;
    switch (action) {
      case PurityAction.splitToNewPerson:
        await peopleRepo.splitFaces(personId, faceIds, null);
      case PurityAction.rejectAndUnassign:
        await peopleRepo.rejectFaces(faceIds, fromPersonId: personId);
      case PurityAction.confirmAsCore:
        await peopleRepo.confirmFaces(faceIds, personId);
    }
  }
}

_PurityResultData _computePurity(
  List<_PurityFaceInput> inputs,
  _CollectorThresholds thresholds,
) {
  final n = inputs.length;
  if (n == 1) {
    return _PurityResultData(
      coreIndices: const [0],
      intruderGroups: const [],
      outlierIndices: const [],
      confirmedCoreCount: inputs[0].confirmed ? 1 : 0,
    );
  }

  final dim = inputs.first.unit.length;
  final k = math.min(30, n - 1);
  final confirmedSet = {
    for (var i = 0; i < n; i++)
      if (inputs[i].confirmed) i,
  };

  // Mutual k-NN graph with shared-neighbor consistency and same-frame cannot-link.
  final topSets = List<Map<int, double>>.generate(n, (_) => {});
  for (var i = 0; i < n; i++) {
    final fi = inputs[i];
    final sims = <(int, double)>[];
    for (var j = 0; j < n; j++) {
      if (i == j) continue;
      final fj = inputs[j];
      if (fi.frameKey != null && fi.frameKey == fj.frameKey) continue;
      var sim = _dotProd(fi.unit, fj.unit);
      if (fi.v2Unit != null && fj.v2Unit != null) {
        final sim2 = _dotProd(fi.v2Unit!, fj.v2Unit!);
        if (math.min(sim, sim2) < thresholds.purityEdgeFloor - 0.06) {
          continue;
        }
        sim = 0.45 * sim + 0.55 * sim2;
      }
      if (sim >= thresholds.purityEdgeFloor) {
        sims.add((j, sim));
      }
    }
    sims.sort((a, b) {
      final bySim = b.$2.compareTo(a.$2);
      return bySim != 0 ? bySim : a.$1.compareTo(b.$1);
    });
    for (final (j, sim) in sims.take(k)) {
      topSets[i][j] = sim;
    }
  }

  final adj = List<List<(int, double)>>.generate(n, (_) => []);
  for (var i = 0; i < n; i++) {
    final ni = topSets[i];
    final degI = ni.length;
    if (degI == 0) continue;
    for (final entry in ni.entries) {
      final j = entry.key;
      if (j <= i) continue;
      final nj = topSets[j];
      if (!nj.containsKey(i)) continue;
      final simIj = entry.value;
      final degJ = nj.length;
      var shared = 0;
      for (final nbr in ni.keys) {
        if (nj.containsKey(nbr)) shared++;
      }
      if (degI >= 3 &&
          degJ >= 3 &&
          shared < 1 &&
          simIj < thresholds.purityPairCreateBar) {
        continue;
      }
      final union = degI + degJ - shared;
      final jaccard = union > 0 ? shared / union : 0.0;
      final weight = simIj * (0.7 + 0.3 * jaccard);
      adj[i].add((j, weight));
      adj[j].add((i, weight));
    }
  }

  // Constrained weighted label propagation respecting single-frame uniqueness.
  final lab = List<int>.generate(n, (i) => i);
  final labelFrames = <int, Set<String>>{
    for (var i = 0; i < n; i++)
      i: {if (inputs[i].frameKey != null) inputs[i].frameKey!},
  };
  final order = List<int>.generate(n, (i) => i)
    ..sort((a, b) {
      final byQ = inputs[b].quality.compareTo(inputs[a].quality);
      return byQ != 0 ? byQ : a.compareTo(b);
    });
  for (var round = 0; round < 25; round++) {
    var changed = false;
    for (final i in order) {
      final nbrs = adj[i];
      if (nbrs.isEmpty) continue;
      final weights = <int, double>{};
      for (final (j, w) in nbrs) {
        final lj = lab[j];
        weights[lj] = (weights[lj] ?? 0.0) + w;
      }
      final cur = lab[i];
      final ki = inputs[i].frameKey;
      var bestLabel = cur;
      final candidates = weights.entries.toList()
        ..sort((a, b) {
          final byW = b.value.compareTo(a.value);
          return byW != 0 ? byW : a.key.compareTo(b.key);
        });
      for (final entry in candidates) {
        final cand = entry.key;
        if (cand == cur) {
          bestLabel = cur;
          break;
        }
        if (ki == null || !(labelFrames[cand]?.contains(ki) ?? false)) {
          bestLabel = cand;
          break;
        }
      }
      if (bestLabel != cur) {
        if (ki != null) {
          labelFrames[cur]?.remove(ki);
          labelFrames.putIfAbsent(bestLabel, () => {}).add(ki);
        }
        lab[i] = bestLabel;
        changed = true;
      }
    }
    if (!changed) break;
  }

  final communities = <int, List<int>>{};
  for (var i = 0; i < n; i++) {
    communities.putIfAbsent(lab[i], () => []).add(i);
  }

  final coreSet = <int>{};
  final coreCommIds = <int>{};
  if (confirmedSet.isNotEmpty) {
    for (final entry in communities.entries) {
      if (entry.value.any(confirmedSet.contains)) {
        coreCommIds.add(entry.key);
        coreSet.addAll(entry.value);
      }
    }
  } else {
    var bestCid = communities.keys.first;
    var bestQSum = -1.0;
    var bestLen = -1;
    var bestMinIdx = n;
    for (final entry in communities.entries) {
      final idxs = entry.value;
      var qSum = 0.0;
      var minIdx = n;
      for (final idx in idxs) {
        qSum += inputs[idx].quality;
        if (idx < minIdx) minIdx = idx;
      }
      if (qSum > bestQSum ||
          (qSum == bestQSum &&
              (idxs.length > bestLen ||
                  (idxs.length == bestLen && minIdx < bestMinIdx)))) {
        bestCid = entry.key;
        bestQSum = qSum;
        bestLen = idxs.length;
        bestMinIdx = minIdx;
      }
    }
    coreCommIds.add(bestCid);
    coreSet.addAll(communities[bestCid]!);
  }

  final coreIdx = coreSet.toList()..sort();
  final coreProto = _weightedMeanUnit(
    [for (final i in coreIdx) inputs[i].unit],
    [for (final i in coreIdx) inputs[i].quality * inputs[i].quality],
    dim,
  );

  final v2Core = [
    for (final i in coreIdx)
      if (inputs[i].v2Unit != null) i,
  ];
  final coreProtoV2 = v2Core.isEmpty
      ? null
      : _weightedMeanUnit(
          [for (final i in v2Core) inputs[i].v2Unit!],
          [for (final i in v2Core) inputs[i].quality * inputs[i].quality],
          inputs[v2Core.first].v2Unit!.length,
        );

  final simToCore = List<double>.generate(n, (i) {
    final s1 = _dotProd(inputs[i].unit, coreProto);
    if (coreProtoV2 != null && inputs[i].v2Unit != null) {
      final s2 = _dotProd(inputs[i].v2Unit!, coreProtoV2);
      if (math.min(s1, s2) < thresholds.v2VetoFloor) {
        return math.min(s1, s2);
      }
      return 0.45 * s1 + 0.55 * s2;
    }
    return s1;
  });

  final outliers = <int>[];
  if (coreSet.length > 1) {
    for (final i in coreIdx) {
      if (!confirmedSet.contains(i) &&
          simToCore[i] < thresholds.purityOutlierFloor &&
          coreSet.length > 1) {
        coreSet.remove(i);
        outliers.add(i);
      }
    }
  }

  final intruders = <({List<int> indices, double meanSimToCore})>[];
  for (final entry in communities.entries) {
    if (coreCommIds.contains(entry.key)) continue;
    final idxs = [...entry.value]..sort();
    if (idxs.length >= 2) {
      var sum = 0.0;
      for (final i in idxs) {
        sum += simToCore[i];
      }
      intruders.add((indices: idxs, meanSimToCore: sum / idxs.length));
    } else {
      for (final i in idxs) {
        if (simToCore[i] < thresholds.purityOutlierFloor) {
          outliers.add(i);
        } else {
          coreSet.add(i);
        }
      }
    }
  }

  intruders.sort((a, b) {
    final byLen = b.indices.length.compareTo(a.indices.length);
    return byLen != 0 ? byLen : a.meanSimToCore.compareTo(b.meanSimToCore);
  });

  final finalCore = coreSet.toList()..sort();
  final confirmedCoreCount = finalCore.where(confirmedSet.contains).length;
  outliers.sort();
  return _PurityResultData(
    coreIndices: finalCore,
    intruderGroups: intruders,
    outlierIndices: outliers,
    confirmedCoreCount: confirmedCoreCount,
  );
}
