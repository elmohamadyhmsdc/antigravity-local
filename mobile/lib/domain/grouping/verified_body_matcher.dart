import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:drift/drift.dart';

import '../../data/api/dtos/analyze.dart' show patchEmbeddingDim;
import '../../data/db/app_database.dart';
import '../../data/repositories/people_repository.dart';
import 'identity_constraints.dart';
import 'person_collector_service.dart' show buildDartSubPrototypes;

/// Session continuity window for sole-person faceless body linking (±20 minutes).
const bodySessionWindowMs = 20 * 60 * 1000;

/// Confidence bands shown in Smart Collect -> Bodies & Exposed.
enum BodyCollectBand { sameSession, strongMatch, possible }

/// Structured signal reasons explaining why a faceless body matched a verified person.
enum BodyMatchReason {
  sameVideo,
  sameSession,
  chestMatch,
  lowerMatch,
  osnetMatch,
  skinMatch,
  molesMatch,
}

class BodyCollectCandidate {
  const BodyCollectCandidate({
    required this.bodyId,
    required this.mediaId,
    required this.cropPath,
    required this.score,
    required this.margin,
    required this.band,
    required this.reasons,
    this.chestScore,
    this.buttocksScore,
    this.osnetScore,
    this.isVideo = false,
    this.timestampMs,
  });

  final int bodyId;
  final int? mediaId;
  final String? cropPath;
  final double score;
  final double margin;
  final BodyCollectBand band;
  final List<BodyMatchReason> reasons;
  final double? chestScore;
  final double? buttocksScore;
  final double? osnetScore;
  final bool isVideo;
  final int? timestampMs;
}

class BodyCollectSnapshot {
  const BodyCollectSnapshot({
    required this.personId,
    required this.confirmedBodyCount,
    required this.hasBodyFingerprint,
    required this.sameSession,
    required this.strongMatch,
    required this.possible,
  });

  final int personId;
  final int confirmedBodyCount;
  final bool hasBodyFingerprint;
  final List<BodyCollectCandidate> sameSession;
  final List<BodyCollectCandidate> strongMatch;
  final List<BodyCollectCandidate> possible;

  int get totalCandidates =>
      sameSession.length + strongMatch.length + possible.length;
}

class BodyDecisionsResult {
  const BodyDecisionsResult({
    required this.linkedCount,
    required this.rejectedCount,
    this.linkedMediaIds = const {},
  });

  final int linkedCount;
  final int rejectedCount;
  final Set<int> linkedMediaIds;
}

class BodyCollectCommitResult {
  const BodyCollectCommitResult({
    required this.linkedCount,
    required this.rejectedCount,
    required this.snapshot,
  });

  final int linkedCount;
  final int rejectedCount;
  final BodyCollectSnapshot snapshot;
}

class _PatchModel {
  const _PatchModel({
    required this.proto,
    required this.subPrototypes,
    required this.members,
  });

  final Float32List proto;
  final List<Float32List> subPrototypes;
  final List<Float32List> members;
}

class _MorphologyData {
  const _MorphologyData({
    this.skinToneLab,
    this.scaleSource,
    this.lowerScaleSource,
    this.breastSpanRatio,
    this.buttocksSpanRatio,
    this.areolaContrast,
    this.microMarks = const [],
  });

  final List<double>? skinToneLab; // [L*, a*, b*]
  final String? scaleSource;
  final String? lowerScaleSource;
  final double? breastSpanRatio;
  final double? buttocksSpanRatio;
  final double? areolaContrast;
  final List<(double, double)> microMarks; // (dx, dy)
}

class _PersonBodyProfile {
  const _PersonBodyProfile({
    required this.pid,
    this.chestModel,
    this.buttocksModel,
    this.osnetMembers = const [],
    this.skinToneLab,
    this.breastSpanMedian,
    this.buttocksSpanMedian,
    this.markSets = const [],
    this.sessionTimes = const [],
    this.videoMediaIds = const {},
    this.anchorBodyIds = const {},
  });

  final int pid;
  final _PatchModel? chestModel;
  final _PatchModel? buttocksModel;
  final List<Float32List> osnetMembers;
  final List<double>? skinToneLab;
  final double? breastSpanMedian;
  final double? buttocksSpanMedian;
  final List<List<(double, double)>> markSets;
  final List<int> sessionTimes; // sorted ascending epoch ms
  final Set<int> videoMediaIds;
  final Set<int> anchorBodyIds;

  bool get hasAnyVisual =>
      chestModel != null || buttocksModel != null || osnetMembers.isNotEmpty;
}

class _CandidateBodyData {
  const _CandidateBodyData({
    required this.bodyId,
    required this.mediaId,
    required this.frameNumber,
    required this.cropPath,
    required this.takenAt,
    required this.isVideo,
    required this.timestampMs,
    this.chest,
    this.buttocks,
    this.osnet,
    this.morphology = const _MorphologyData(),
    this.rejectedPids = const {},
    this.distinctBodyIds = const {},
    this.hasUnpairedFaceInFrame = false,
    this.hasOverlappingUnpairedFace = false,
    this.isSoleBodyWithFaceInFrame = false,
  });

  final int bodyId;
  final int? mediaId;
  final int? frameNumber;
  final String? cropPath;
  final int? takenAt;
  final bool isVideo;
  final int? timestampMs;
  final Float32List? chest;
  final Float32List? buttocks;
  final Float32List? osnet;
  final _MorphologyData morphology;
  final Set<int> rejectedPids;
  final Set<int> distinctBodyIds;
  final bool hasUnpairedFaceInFrame;
  final bool hasOverlappingUnpairedFace;
  final bool isSoleBodyWithFaceInFrame;
}

class _SessionEvent {
  const _SessionEvent(this.takenAt, this.pid);

  final int takenAt;
  final int pid;
}

class _ScoredBodyMatch {
  const _ScoredBodyMatch({
    required this.bodyId,
    required this.personId,
    required this.mediaId,
    required this.frameNumber,
    required this.cropPath,
    required this.isVideo,
    required this.timestampMs,
    required this.score,
    required this.margin,
    required this.isAuto,
    required this.isStrongSuggestion,
    required this.band,
    required this.reasons,
    this.chestScore,
    this.buttocksScore,
    this.osnetScore,
  });

  final int bodyId;
  final int personId;
  final int? mediaId;
  final int? frameNumber;
  final String? cropPath;
  final bool isVideo;
  final int? timestampMs;
  final double score;
  final double margin;
  final bool isAuto;
  final bool isStrongSuggestion;
  final BodyCollectBand? band;
  final List<BodyMatchReason> reasons;
  final double? chestScore;
  final double? buttocksScore;
  final double? osnetScore;
}

// ---------------------------------------------------------------------------
// Pure math helpers (isolate-safe)
// ---------------------------------------------------------------------------

Float32List? _unitFloat32(Uint8List? blob, int expectedDim) {
  if (blob == null || blob.lengthInBytes != expectedDim * 4) return null;
  final Float32List raw;
  if (Endian.host == Endian.little) {
    if ((blob.offsetInBytes & 3) == 0) {
      raw = Float32List.view(blob.buffer, blob.offsetInBytes, expectedDim);
    } else {
      raw = Uint8List.fromList(blob).buffer.asFloat32List(0, expectedDim);
    }
  } else {
    final view = ByteData.sublistView(blob);
    final tmp = Float32List(expectedDim);
    for (var i = 0; i < expectedDim; i++) {
      tmp[i] = view.getFloat32(i * 4, Endian.little);
    }
    raw = tmp;
  }
  var normSq = 0.0;
  for (var i = 0; i < expectedDim; i++) {
    final v = raw[i];
    if (!v.isFinite) return null;
    normSq += v * v;
  }
  if (normSq <= 1e-12) return null;
  final inv = 1.0 / math.sqrt(normSq);
  final out = Float32List(expectedDim);
  for (var i = 0; i < expectedDim; i++) {
    out[i] = raw[i] * inv;
  }
  return out;
}

Float32List? _unitOsnet(Uint8List? blob) {
  if (blob == null || blob.lengthInBytes != 512) return null;
  final bytes = Int8List.sublistView(blob);
  final out = Float32List(512);
  var normSq = 0.0;
  for (var i = 0; i < 512; i++) {
    final v = bytes[i].toDouble();
    out[i] = v;
    normSq += v * v;
  }
  if (normSq <= 1e-12) return null;
  final inv = 1.0 / math.sqrt(normSq);
  for (var i = 0; i < 512; i++) {
    out[i] = out[i] * inv;
  }
  return out;
}

double _dot(Float32List a, Float32List b) {
  final len = a.length;
  if (len == b.length &&
      (len & 3) == 0 &&
      (a.offsetInBytes & 15) == 0 &&
      (b.offsetInBytes & 15) == 0) {
    final va = Float32x4List.view(a.buffer, a.offsetInBytes, len >> 2);
    final vb = Float32x4List.view(b.buffer, b.offsetInBytes, len >> 2);
    var acc = Float32x4.zero();
    for (var i = 0; i < va.length; i++) {
      acc += va[i] * vb[i];
    }
    return (acc.x + acc.y + acc.z + acc.w).clamp(-1.0, 1.0);
  }
  var s = 0.0;
  for (var i = 0; i < len; i++) {
    s += a[i] * b[i];
  }
  return s.clamp(-1.0, 1.0);
}

_MorphologyData _parseMorphology(String? raw) {
  if (raw == null || raw.isEmpty) return const _MorphologyData();
  try {
    final map = jsonDecode(raw);
    if (map is! Map<String, dynamic>) return const _MorphologyData();
    List<double>? lab;
    final rawLab = map['skin_tone_lab'];
    if (rawLab is List && rawLab.length == 3) {
      final vals = [
        for (final v in rawLab) (v is num) ? v.toDouble() : double.nan,
      ];
      if (vals.every((v) => v.isFinite)) lab = vals;
    }
    double? finiteNum(String key) {
      final v = map[key];
      if (v is num && v.toDouble().isFinite) return v.toDouble();
      return null;
    }

    final marks = <(double, double)>[];
    final rawMarks = map['micro_marks'];
    if (rawMarks is List) {
      for (final m in rawMarks) {
        if (m is List && m.length >= 2 && m[0] is num && m[1] is num) {
          final dx = (m[0] as num).toDouble();
          final dy = (m[1] as num).toDouble();
          if (dx.isFinite && dy.isFinite) marks.add((dx, dy));
        }
      }
    }
    return _MorphologyData(
      skinToneLab: lab,
      scaleSource: map['scale_source'] as String?,
      lowerScaleSource: map['lower_scale_source'] as String?,
      breastSpanRatio: finiteNum('breast_span_ratio'),
      buttocksSpanRatio: finiteNum('buttocks_span_ratio'),
      areolaContrast: finiteNum('areola_contrast'),
      microMarks: marks,
    );
  } catch (_) {
    return const _MorphologyData();
  }
}

List<Float32List> _diverseSample(List<Float32List> vecs, {int cap = 80}) {
  if (vecs.length <= cap) return vecs;
  final pool = vecs.length <= 400
      ? List<int>.generate(vecs.length, (i) => i)
      : [for (var i = 0; i < 400; i++) i * vecs.length ~/ 400];
  final chosen = <int>[pool.first];
  final taken = <int>{pool.first};
  final nearest = List<double>.filled(vecs.length, double.negativeInfinity);
  void touch(int idx) {
    final v = vecs[idx];
    for (final i in pool) {
      final sim = _dot(vecs[i], v);
      if (sim > nearest[i]) nearest[i] = sim;
    }
  }

  touch(pool.first);
  while (chosen.length < cap) {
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
    chosen.add(pick);
    taken.add(pick);
    touch(pick);
  }
  return [for (final i in chosen) vecs[i]];
}

_PatchModel? _buildPatchModel(List<Float32List> vecs) {
  if (vecs.isEmpty) return null;
  final dim = vecs.first.length;
  final sum = Float64List(dim);
  for (final v in vecs) {
    for (var d = 0; d < dim; d++) {
      sum[d] += v[d];
    }
  }
  final protoRaw = Float32List.fromList(sum);
  var normSq = 0.0;
  for (final x in protoRaw) {
    normSq += x * x;
  }
  if (normSq <= 1e-12) return null;
  final inv = 1.0 / math.sqrt(normSq);
  for (var d = 0; d < dim; d++) {
    protoRaw[d] *= inv;
  }
  final sample = _diverseSample(vecs, cap: 80);
  final subs = sample.length >= 6
      ? buildDartSubPrototypes(
          sample,
          List<double>.filled(sample.length, 1.0),
          maxK: 8,
        )
      : const <Float32List>[];
  return _PatchModel(proto: protoRaw, subPrototypes: subs, members: sample);
}

double _scorePatch(Float32List vec, _PatchModel model, {int topK = 3}) {
  final protoSim = _dot(vec, model.proto);
  final kk = math.min(topK, model.members.length);
  var topMean = protoSim;
  if (kk > 0) {
    final top = List<double>.filled(kk, double.negativeInfinity);
    for (final m in model.members) {
      final s = _dot(vec, m);
      var minIdx = 0;
      for (var i = 1; i < kk; i++) {
        if (top[i] < top[minIdx]) minIdx = i;
      }
      if (s > top[minIdx]) top[minIdx] = s;
    }
    var sum = 0.0;
    for (final v in top) {
      sum += v;
    }
    topMean = sum / kk;
  }
  if (model.subPrototypes.isNotEmpty) {
    var bestSub = double.negativeInfinity;
    for (final sp in model.subPrototypes) {
      final s = _dot(vec, sp);
      if (s > bestSub) bestSub = s;
    }
    return 0.35 * protoSim + 0.40 * bestSub + 0.25 * topMean;
  }
  return 0.50 * protoSim + 0.50 * topMean;
}

double _scoreOsnet(Float32List vec, List<Float32List> members, {int topK = 3}) {
  if (members.isEmpty) return 0.0;
  final kk = math.min(topK, members.length);
  final top = List<double>.filled(kk, double.negativeInfinity);
  for (final m in members) {
    final s = _dot(vec, m);
    var minIdx = 0;
    for (var i = 1; i < kk; i++) {
      if (top[i] < top[minIdx]) minIdx = i;
    }
    if (s > top[minIdx]) top[minIdx] = s;
  }
  var sum = 0.0;
  for (final v in top) {
    sum += v;
  }
  return sum / kk;
}

double _median(List<double> values) {
  final sorted = [...values]..sort();
  final mid = sorted.length ~/ 2;
  if (sorted.length.isOdd) return sorted[mid];
  return 0.5 * (sorted[mid - 1] + sorted[mid]);
}

/// Lighting-tolerant CIE76 distance between two bare-skin L*a*b* profiles.
/// Luminance (L*) is weighted at 0.5 to tolerate shadows/exposure changes while
/// preserving full chromaticity (a*, b*) sensitivity.
double? _skinDistance(List<double>? a, List<double>? b) {
  if (a == null || b == null || a.length != 3 || b.length != 3) return null;
  final dl = 0.5 * (a[0] - b[0]);
  final da = a[1] - b[1];
  final db = a[2] - b[2];
  return math.sqrt(dl * dl + da * da + db * db);
}

int _maxMoleMatches(
  List<(double, double)> candidate,
  List<List<(double, double)>> referenceSets, {
  double tol = 0.12,
}) {
  if (candidate.length < 2 || referenceSets.isEmpty) return 0;
  final tolSq = tol * tol;
  var best = 0;
  for (final ref in referenceSets) {
    if (ref.length < 2) continue;
    for (final sign in const [1.0, -1.0]) {
      final usedRef = <int>{};
      var hits = 0;
      for (final (cx, cy) in candidate) {
        final mx = cx * sign;
        for (var j = 0; j < ref.length; j++) {
          if (usedRef.contains(j)) continue;
          final dx = mx - ref[j].$1;
          final dy = cy - ref[j].$2;
          if (dx * dx + dy * dy <= tolSq) {
            usedRef.add(j);
            hits++;
            break;
          }
        }
      }
      if (hits > best) best = hits;
    }
  }
  return best;
}

bool _hasTimeWithin(List<int> sortedTimes, int? t, int windowMs) {
  if (t == null || sortedTimes.isEmpty) return false;
  var lo = 0, hi = sortedTimes.length;
  final target = t - windowMs;
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    if (sortedTimes[mid] < target) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return lo < sortedTimes.length && sortedTimes[lo] <= t + windowMs;
}

bool _otherPersonInSession({
  required List<_SessionEvent> allEvents,
  required Map<int, Set<int>> videoOwners,
  required int? mediaId,
  required bool isVideo,
  required int? takenAt,
  required int excludingPid,
  required int windowMs,
}) {
  if (isVideo && mediaId != null) {
    final owners = videoOwners[mediaId];
    if (owners != null && owners.any((p) => p != excludingPid)) return true;
  }
  if (takenAt == null || allEvents.isEmpty) return false;
  final loBound = takenAt - windowMs;
  final hiBound = takenAt + windowMs;
  var lo = 0, hi = allEvents.length;
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    if (allEvents[mid].takenAt < loBound) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  for (var i = lo; i < allEvents.length && allEvents[i].takenAt <= hiBound; i++) {
    if (allEvents[i].pid != excludingPid) return true;
  }
  return false;
}

class _EvalEntry {
  const _EvalEntry({
    required this.pid,
    required this.score,
    required this.vBest,
    required this.sChest,
    required this.sButtocks,
    required this.sOsnet,
    required this.dSkin,
    required this.skinVeto,
    required this.morphVeto,
    required this.skinMatch,
    required this.hasMoleMatch,
    required this.inSameVideo,
    required this.inSessionWindow,
    required this.solePersonInSession,
    required this.reasons,
  });

  final int pid;
  final double score;
  final double vBest;
  final double? sChest;
  final double? sButtocks;
  final double? sOsnet;
  final double? dSkin;
  final bool skinVeto;
  final bool morphVeto;
  final bool skinMatch;
  final bool hasMoleMatch;
  final bool inSameVideo;
  final bool inSessionWindow;
  final bool solePersonInSession;
  final List<BodyMatchReason> reasons;
}

_EvalEntry? _evalCandidateAgainstProfile({
  required _CandidateBodyData cand,
  required _PersonBodyProfile prof,
  required Set<int> inFrame,
  required List<_SessionEvent> allEvents,
  required Map<int, Set<int>> videoOwners,
  required int sessionWindowMs,
}) {
  if (!prof.hasAnyVisual) return null;
  if (cand.rejectedPids.contains(prof.pid)) return null;
  if (inFrame.contains(prof.pid)) return null;
  if (cand.distinctBodyIds.isNotEmpty &&
      prof.anchorBodyIds.any(cand.distinctBodyIds.contains)) {
    return null;
  }

  final sChest = (cand.chest != null && prof.chestModel != null)
      ? _scorePatch(cand.chest!, prof.chestModel!)
      : null;
  final sButtocks = (cand.buttocks != null && prof.buttocksModel != null)
      ? _scorePatch(cand.buttocks!, prof.buttocksModel!)
      : null;
  final sOsnet = (cand.osnet != null && prof.osnetMembers.isNotEmpty)
      ? _scoreOsnet(cand.osnet!, prof.osnetMembers)
      : null;
  if (sChest == null && sButtocks == null && sOsnet == null) return null;

  final vBest = math.max(sChest ?? 0.0, sButtocks ?? 0.0);
  final dSkin = _skinDistance(cand.morphology.skinToneLab, prof.skinToneLab);
  final skinVeto = dSkin != null && dSkin > 15.0;
  final skinMatch = dSkin != null && dSkin <= 8.5;

  var morphVeto = false;
  if (cand.morphology.scaleSource == 'kpts') {
    if (cand.morphology.breastSpanRatio != null &&
        prof.breastSpanMedian != null) {
      final a = cand.morphology.breastSpanRatio!;
      final b = prof.breastSpanMedian!;
      if (math.max(a, b) > 0 && (a - b).abs() / math.max(a, b) > 0.45) {
        morphVeto = true;
      }
    }
    final lowerSrc =
        cand.morphology.lowerScaleSource ?? cand.morphology.scaleSource;
    if (lowerSrc == 'kpts' &&
        cand.morphology.buttocksSpanRatio != null &&
        prof.buttocksSpanMedian != null) {
      final a = cand.morphology.buttocksSpanRatio!;
      final b = prof.buttocksSpanMedian!;
      if (math.max(a, b) > 0 && (a - b).abs() / math.max(a, b) > 0.45) {
        morphVeto = true;
      }
    }
  }

  final moleMatches = _maxMoleMatches(
    cand.morphology.microMarks,
    prof.markSets,
  );
  final hasMoleMatch = moleMatches >= 2;

  final inSameVideo =
      cand.isVideo &&
      cand.mediaId != null &&
      prof.videoMediaIds.contains(cand.mediaId!);
  final inSessionWindow =
      inSameVideo ||
      _hasTimeWithin(prof.sessionTimes, cand.takenAt, sessionWindowMs);
  final solePersonInSession =
      inSessionWindow &&
      !_otherPersonInSession(
        allEvents: allEvents,
        videoOwners: videoOwners,
        mediaId: cand.mediaId,
        isVideo: cand.isVideo,
        takenAt: cand.takenAt,
        excludingPid: prof.pid,
        windowMs: sessionWindowMs,
      );

  var score = vBest > 0 ? vBest : (sOsnet ?? 0.0);
  if (sChest != null && sButtocks != null) {
    score = math.max(score, 0.5 * sChest + 0.5 * sButtocks + 0.04);
  }
  if (skinMatch) score += 0.03;
  if (hasMoleMatch) score += 0.05;
  if (sOsnet != null && sOsnet >= 0.78 && vBest >= 0.65) score += 0.04;
  if (solePersonInSession) score += 0.04;
  if (skinVeto || morphVeto) score -= 0.25;
  score = score.clamp(0.0, 1.0);

  final reasons = <BodyMatchReason>[
    if (inSameVideo)
      BodyMatchReason.sameVideo
    else if (inSessionWindow)
      BodyMatchReason.sameSession,
    if (sChest != null && sChest >= 0.62) BodyMatchReason.chestMatch,
    if (sButtocks != null && sButtocks >= 0.62) BodyMatchReason.lowerMatch,
    if (sOsnet != null && sOsnet >= 0.72) BodyMatchReason.osnetMatch,
    if (skinMatch) BodyMatchReason.skinMatch,
    if (hasMoleMatch) BodyMatchReason.molesMatch,
  ];

  return _EvalEntry(
    pid: prof.pid,
    score: score,
    vBest: vBest,
    sChest: sChest,
    sButtocks: sButtocks,
    sOsnet: sOsnet,
    dSkin: dSkin,
    skinVeto: skinVeto,
    morphVeto: morphVeto,
    skinMatch: skinMatch,
    hasMoleMatch: hasMoleMatch,
    inSameVideo: inSameVideo,
    inSessionWindow: inSessionWindow,
    solePersonInSession: solePersonInSession,
    reasons: reasons,
  );
}

List<_ScoredBodyMatch> _evaluateBodiesIsolate({
  required List<_PersonBodyProfile> profiles,
  required List<_CandidateBodyData> candidates,
  required List<_SessionEvent> allEvents,
  required Map<int, Set<int>> videoOwners,
  required Map<String, Set<int>> framePeople,
  int? targetPersonId,
  int sessionWindowMs = bodySessionWindowMs,
}) {
  if (profiles.isEmpty || candidates.isEmpty) return const [];
  final _PersonBodyProfile? targetProf = targetPersonId == null
      ? null
      : profiles.where((p) => p.pid == targetPersonId).firstOrNull;
  if (targetPersonId != null &&
      (targetProf == null || !targetProf.hasAnyVisual)) {
    return const [];
  }

  final out = <_ScoredBodyMatch>[];

  for (final cand in candidates) {
    if (cand.chest == null && cand.buttocks == null && cand.osnet == null) {
      continue;
    }
    // Never attribute a body to another person when it is the sole body in a photo containing a
    // visible face, or when an unpaired visible face sits directly on/above this body box.
    if (cand.isSoleBodyWithFaceInFrame || cand.hasOverlappingUnpairedFace) {
      continue;
    }
    final frameKey = cand.mediaId == null
        ? null
        : '${cand.mediaId}:${cand.frameNumber ?? ''}';
    final inFrame = frameKey == null
        ? const <int>{}
        : (framePeople[frameKey] ?? const <int>{});

    late final _EvalEntry chosen;
    late final List<_EvalEntry> evals;
    if (targetProf != null) {
      // Target-first fast path: skip all rival evaluations for the ~99% of
      // bodies that cannot qualify for any band on the target person.
      final targetEval = _evalCandidateAgainstProfile(
        cand: cand,
        prof: targetProf,
        inFrame: inFrame,
        allEvents: allEvents,
        videoOwners: videoOwners,
        sessionWindowMs: sessionWindowMs,
      );
      if (targetEval == null || targetEval.skinVeto) continue;
      final couldBeSession =
          targetEval.inSessionWindow &&
          (targetEval.vBest >= 0.70 || (targetEval.sOsnet ?? 0.0) >= 0.75);
      final couldBeStrong =
          !targetEval.morphVeto &&
          (targetEval.vBest >= 0.82 ||
              (targetEval.sChest != null &&
                  targetEval.sButtocks != null &&
                  targetEval.sChest! >= 0.75 &&
                  targetEval.sButtocks! >= 0.75) ||
              (targetEval.hasMoleMatch && targetEval.vBest >= 0.65) ||
              (targetEval.sOsnet != null && targetEval.sOsnet! >= 0.84));
      final couldBePossible =
          targetEval.vBest >= 0.75 || (targetEval.sOsnet ?? 0.0) >= 0.79;
      if (!couldBeSession && !couldBeStrong && !couldBePossible) continue;

      chosen = targetEval;
      evals = [targetEval];
      for (final prof in profiles) {
        if (prof.pid == targetProf.pid) continue;
        final rivalEval = _evalCandidateAgainstProfile(
          cand: cand,
          prof: prof,
          inFrame: inFrame,
          allEvents: allEvents,
          videoOwners: videoOwners,
          sessionWindowMs: sessionWindowMs,
        );
        if (rivalEval != null) evals.add(rivalEval);
      }
    } else {
      evals = <_EvalEntry>[];
      for (final prof in profiles) {
        final e = _evalCandidateAgainstProfile(
          cand: cand,
          prof: prof,
          inFrame: inFrame,
          allEvents: allEvents,
          videoOwners: videoOwners,
          sessionWindowMs: sessionWindowMs,
        );
        if (e != null) evals.add(e);
      }
      if (evals.isEmpty) continue;
      evals.sort((a, b) => b.score.compareTo(a.score));
      chosen = evals.first;
    }

    // Modality-specific runner-up margins against all OTHER verified people.
    var bestRivalScore = 0.0;
    var bestRivalVisual = 0.0;
    var bestRivalOsnet = 0.0;
    var hasRivalVisual = false;
    var hasRivalOsnet = false;
    for (final e in evals) {
      if (e.pid == chosen.pid) continue;
      if (e.score > bestRivalScore) bestRivalScore = e.score;
      if (e.vBest > 0) {
        hasRivalVisual = true;
        if (e.vBest > bestRivalVisual) bestRivalVisual = e.vBest;
      }
      if (e.sOsnet != null) {
        hasRivalOsnet = true;
        if (e.sOsnet! > bestRivalOsnet) bestRivalOsnet = e.sOsnet!;
      }
    }
    final margin = chosen.score - bestRivalScore;
    final vMargin = hasRivalVisual ? chosen.vBest - bestRivalVisual : 1.0;
    final osnetMargin = (chosen.sOsnet != null && hasRivalOsnet)
        ? chosen.sOsnet! - bestRivalOsnet
        : 1.0;

    // Strict Multi-Signal Auto-Link (LoRA Purity First):
    // Requires sole verified person in the same video or ±20 min session
    // PLUS independent visual confirmation AND rival margin AND zero vetoes.
    // Without a rival visual profile, demand a higher absolute bar instead of
    // trusting a vacuous margin.
    final vAutoFloor = hasRivalVisual ? 0.84 : 0.88;
    final dualAutoFloor = hasRivalVisual ? 0.78 : 0.82;
    final osnetAutoFloor = hasRivalOsnet ? 0.85 : 0.88;
    final sessionSkinOk =
        chosen.inSameVideo || chosen.dSkin == null || chosen.dSkin! <= 11.0;
    final bool visualAutoOk =
        sessionSkinOk &&
        ((chosen.vBest >= vAutoFloor && vMargin >= 0.09) ||
            (chosen.sChest != null &&
                chosen.sButtocks != null &&
                chosen.sChest! >= dualAutoFloor &&
                chosen.sButtocks! >= dualAutoFloor &&
                vMargin >= 0.07) ||
            (chosen.sOsnet != null &&
                chosen.sOsnet! >= osnetAutoFloor &&
                osnetMargin >= 0.09 &&
                (chosen.dSkin == null || chosen.dSkin! <= 12.0)));
    final bool isAuto =
        targetPersonId == null &&
        !cand.hasUnpairedFaceInFrame &&
        chosen.solePersonInSession &&
        !chosen.skinVeto &&
        !chosen.morphVeto &&
        visualAutoOk;

    // Strong suggestion (for Review & Smart Collect Strong Match band).
    final vStrongFloor = hasRivalVisual ? 0.85 : 0.88;
    final dualStrongFloor = hasRivalVisual ? 0.78 : 0.82;
    final osnetStrongFloor = hasRivalOsnet ? 0.86 : 0.89;
    final bool isStrong =
        !chosen.skinVeto &&
        !chosen.morphVeto &&
        ((chosen.vBest >= vStrongFloor && vMargin >= 0.08) ||
            (chosen.sChest != null &&
                chosen.sButtocks != null &&
                chosen.sChest! >= dualStrongFloor &&
                chosen.sButtocks! >= dualStrongFloor &&
                vMargin >= 0.06) ||
            (chosen.hasMoleMatch && chosen.vBest >= 0.68) ||
            (chosen.sOsnet != null &&
                chosen.sOsnet! >= osnetStrongFloor &&
                osnetMargin >= 0.08));

    final vPossibleFloor = hasRivalVisual ? 0.78 : 0.82;
    final osnetPossibleFloor = hasRivalOsnet ? 0.81 : 0.84;
    BodyCollectBand? band;
    if (!chosen.skinVeto &&
        chosen.inSessionWindow &&
        (chosen.vBest >= 0.74 || (chosen.sOsnet ?? 0.0) >= 0.78)) {
      band = BodyCollectBand.sameSession;
    } else if (isStrong) {
      band = BodyCollectBand.strongMatch;
    } else if (!chosen.skinVeto &&
        ((chosen.vBest >= vPossibleFloor && vMargin >= 0.06) ||
            ((chosen.sOsnet ?? 0.0) >= osnetPossibleFloor &&
                osnetMargin >= 0.06))) {
      band = BodyCollectBand.possible;
    }

    if (!isAuto && band == null) continue;
    out.add(
      _ScoredBodyMatch(
        bodyId: cand.bodyId,
        personId: chosen.pid,
        mediaId: cand.mediaId,
        frameNumber: cand.frameNumber,
        cropPath: cand.cropPath,
        isVideo: cand.isVideo,
        timestampMs: cand.timestampMs,
        score: chosen.score,
        margin: margin,
        isAuto: isAuto,
        isStrongSuggestion:
            !cand.hasUnpairedFaceInFrame &&
            (isStrong ||
                (chosen.inSessionWindow &&
                    !chosen.skinVeto &&
                    !chosen.morphVeto &&
                    chosen.vBest >= 0.78 &&
                    vMargin >= 0.07)),
        band: band,
        reasons: chosen.reasons,
        chestScore: chosen.sChest,
        buttocksScore: chosen.sButtocks,
        osnetScore: chosen.sOsnet,
      ),
    );
  }
  out.sort((a, b) => b.score.compareTo(a.score));
  return out;
}

// Top-level wrapper keeps SQLite / VerifiedBodyMatcher out of the isolate closure context.
Future<List<_ScoredBodyMatch>> _runEvaluateBodies({
  required List<_PersonBodyProfile> profiles,
  required List<_CandidateBodyData> candidates,
  required List<_SessionEvent> allEvents,
  required Map<int, Set<int>> videoOwners,
  required Map<String, Set<int>> framePeople,
  int? targetPersonId,
  int sessionWindowMs = bodySessionWindowMs,
}) {
  if (candidates.length * profiles.length <= 200) {
    return Future.value(
      _evaluateBodiesIsolate(
        profiles: profiles,
        candidates: candidates,
        allEvents: allEvents,
        videoOwners: videoOwners,
        framePeople: framePeople,
        targetPersonId: targetPersonId,
        sessionWindowMs: sessionWindowMs,
      ),
    );
  }
  return Isolate.run(
    () => _evaluateBodiesIsolate(
      profiles: profiles,
      candidates: candidates,
      allEvents: allEvents,
      videoOwners: videoOwners,
      framePeople: framePeople,
      targetPersonId: targetPersonId,
      sessionWindowMs: sessionWindowMs,
    ),
  );
}

class _RawAnchorBodyRow {
  const _RawAnchorBodyRow({
    required this.id,
    required this.ownerId,
    required this.chestBlob,
    required this.buttocksBlob,
    required this.osnetBlob,
    required this.morphologyJson,
  });

  final int id;
  final int ownerId;
  final Uint8List? chestBlob;
  final Uint8List? buttocksBlob;
  final Uint8List? osnetBlob;
  final String? morphologyJson;
}

class _RawCandidateBodyRow {
  const _RawCandidateBodyRow({
    required this.id,
    required this.mediaId,
    required this.frameNumber,
    required this.cropPath,
    required this.takenAt,
    required this.isVideo,
    required this.timestampMs,
    required this.chestBlob,
    required this.buttocksBlob,
    required this.osnetBlob,
    required this.morphologyJson,
    required this.rejectedPids,
    required this.distinctBodyIds,
    this.hasUnpairedFaceInFrame = false,
    this.hasOverlappingUnpairedFace = false,
    this.isSoleBodyWithFaceInFrame = false,
  });

  final int id;
  final int? mediaId;
  final int? frameNumber;
  final String? cropPath;
  final int? takenAt;
  final bool isVideo;
  final int? timestampMs;
  final Uint8List? chestBlob;
  final Uint8List? buttocksBlob;
  final Uint8List? osnetBlob;
  final String? morphologyJson;
  final Set<int> rejectedPids;
  final Set<int> distinctBodyIds;
  final bool hasUnpairedFaceInFrame;
  final bool hasOverlappingUnpairedFace;
  final bool isSoleBodyWithFaceInFrame;
}

({List<_PersonBodyProfile> profiles, Map<int, int> confirmedCountByPid})
_buildBodyProfilesWork({
  required Set<int> verifiedIds,
  required List<_RawAnchorBodyRow> anchors,
  required Map<int, List<int>> sortedTimesByPid,
  required Map<int, Set<int>> videoIdsByPid,
}) {
  final chestsByPid = <int, List<Float32List>>{};
  final buttocksByPid = <int, List<Float32List>>{};
  final osnetsByPid = <int, List<Float32List>>{};
  final skinL = <int, List<double>>{};
  final skinA = <int, List<double>>{};
  final skinB = <int, List<double>>{};
  final breastSpans = <int, List<double>>{};
  final buttocksSpans = <int, List<double>>{};
  final markSetsByPid = <int, List<List<(double, double)>>>{};
  final anchorIdsByPid = <int, Set<int>>{};
  final confirmedCountByPid = <int, int>{};

  for (final r in anchors) {
    final pid = r.ownerId;
    if (!verifiedIds.contains(pid)) continue;
    confirmedCountByPid[pid] = (confirmedCountByPid[pid] ?? 0) + 1;
    anchorIdsByPid.putIfAbsent(pid, () => {}).add(r.id);
    final c = _unitFloat32(r.chestBlob, patchEmbeddingDim);
    if (c != null) chestsByPid.putIfAbsent(pid, () => []).add(c);
    final bt = _unitFloat32(r.buttocksBlob, patchEmbeddingDim);
    if (bt != null) buttocksByPid.putIfAbsent(pid, () => []).add(bt);
    final os = _unitOsnet(r.osnetBlob);
    if (os != null) osnetsByPid.putIfAbsent(pid, () => []).add(os);
    final morph = _parseMorphology(r.morphologyJson);
    if (morph.skinToneLab != null) {
      skinL.putIfAbsent(pid, () => []).add(morph.skinToneLab![0]);
      skinA.putIfAbsent(pid, () => []).add(morph.skinToneLab![1]);
      skinB.putIfAbsent(pid, () => []).add(morph.skinToneLab![2]);
    }
    if (morph.scaleSource == 'kpts' && morph.breastSpanRatio != null) {
      breastSpans.putIfAbsent(pid, () => []).add(morph.breastSpanRatio!);
    }
    final lowerSrc = morph.lowerScaleSource ?? morph.scaleSource;
    if (lowerSrc == 'kpts' && morph.buttocksSpanRatio != null) {
      buttocksSpans.putIfAbsent(pid, () => []).add(morph.buttocksSpanRatio!);
    }
    if (morph.microMarks.length >= 2) {
      final list = markSetsByPid.putIfAbsent(pid, () => []);
      if (list.length < 40) list.add(morph.microMarks);
    }
  }

  final profiles = <_PersonBodyProfile>[];
  for (final pid in verifiedIds) {
    final chestModel = _buildPatchModel(chestsByPid[pid] ?? const []);
    final buttocksModel = _buildPatchModel(buttocksByPid[pid] ?? const []);
    final osnetMembers = _diverseSample(osnetsByPid[pid] ?? const [], cap: 80);
    if (chestModel == null && buttocksModel == null && osnetMembers.isEmpty) {
      continue;
    }
    final ls = skinL[pid];
    final labMedian = (ls != null && ls.length >= 2)
        ? [_median(ls), _median(skinA[pid]!), _median(skinB[pid]!)]
        : null;
    final bSpans = breastSpans[pid];
    final lSpans = buttocksSpans[pid];
    profiles.add(
      _PersonBodyProfile(
        pid: pid,
        chestModel: chestModel,
        buttocksModel: buttocksModel,
        osnetMembers: osnetMembers,
        skinToneLab: labMedian,
        breastSpanMedian: (bSpans != null && bSpans.length >= 3)
            ? _median(bSpans)
            : null,
        buttocksSpanMedian: (lSpans != null && lSpans.length >= 3)
            ? _median(lSpans)
            : null,
        markSets: markSetsByPid[pid] ?? const [],
        sessionTimes: sortedTimesByPid[pid] ?? const [],
        videoMediaIds: videoIdsByPid[pid] ?? const {},
        anchorBodyIds: anchorIdsByPid[pid] ?? const {},
      ),
    );
  }
  return (profiles: profiles, confirmedCountByPid: confirmedCountByPid);
}

List<_CandidateBodyData> _parseCandidateBodiesWork(
  List<_RawCandidateBodyRow> rows,
) {
  final out = <_CandidateBodyData>[];
  for (final r in rows) {
    final chest = _unitFloat32(r.chestBlob, patchEmbeddingDim);
    final buttocks = _unitFloat32(r.buttocksBlob, patchEmbeddingDim);
    final osnet = _unitOsnet(r.osnetBlob);
    if (chest == null && buttocks == null && osnet == null) continue;
    out.add(
      _CandidateBodyData(
        bodyId: r.id,
        mediaId: r.mediaId,
        frameNumber: r.frameNumber,
        cropPath: r.cropPath,
        takenAt: r.takenAt,
        isVideo: r.isVideo,
        timestampMs: r.timestampMs,
        chest: chest,
        buttocks: buttocks,
        osnet: osnet,
        morphology: _parseMorphology(r.morphologyJson),
        rejectedPids: r.rejectedPids,
        distinctBodyIds: r.distinctBodyIds,
        hasUnpairedFaceInFrame: r.hasUnpairedFaceInFrame,
        hasOverlappingUnpairedFace: r.hasOverlappingUnpairedFace,
        isSoleBodyWithFaceInFrame: r.isSoleBodyWithFaceInFrame,
      ),
    );
  }
  return out;
}

class _BodyMatcherContext {
  const _BodyMatcherContext({
    required this.verifiedIds,
    required this.profiles,
    required this.allEvents,
    required this.videoOwners,
    required this.framePeople,
    required this.confirmedCountByPid,
  });

  final Set<int> verifiedIds;
  final List<_PersonBodyProfile> profiles;
  final List<_SessionEvent> allEvents;
  final Map<int, Set<int>> videoOwners;
  final Map<String, Set<int>> framePeople;
  final Map<int, int> confirmedCountByPid;
}

/// On-device Multi-Signal Verified Body & Exposed-Region Fingerprint Matcher.
///
/// Combines DINOv2 exposed-region embeddings (`chest_embedding`, `buttocks_embedding`),
/// `morphology` (`skin_tone_lab`, span ratios, `micro_marks` mole constellations),
/// `osnet_v1` silhouette descriptors, and shooting-session / video continuity (`taken_at`).
class VerifiedBodyMatcher {
  VerifiedBodyMatcher(this._db, {this.sessionWindowMs = bodySessionWindowMs});

  static const _maxSnapshotCacheEntries = 16;

  final AppDatabase _db;
  final int sessionWindowMs;

  ({String stamp, _BodyMatcherContext ctx})? _cachedContext;
  ({String stamp, List<_CandidateBodyData> candidates})? _cachedCandidates;
  final Map<String, ({String stamp, BodyCollectSnapshot snapshot})>
      _snapshotCache = {};

  /// Returns the last computed [BodyCollectSnapshot] for [personId] synchronously.
  BodyCollectSnapshot? peekCachedSnapshot(
    int personId, {
    int maxCandidates = 300,
  }) => _snapshotCache['$personId:$maxCandidates']?.snapshot;

  /// Clears cached body snapshots (for [personId] only, or all caches when omitted).
  void invalidateCache({int? personId}) {
    if (personId != null) {
      _snapshotCache.removeWhere((k, _) => k.startsWith('$personId:'));
      return;
    }
    _snapshotCache.clear();
    _cachedContext = null;
    _cachedCandidates = null;
  }

  static const _confirmedBodyOwnerSql = '''
    COALESCE(
      CASE WHEN f.hidden = 0 AND (f.ownership IS NULL OR f.ownership != 'none')
        AND f.kind = 'person' AND f.person_id IS NOT NULL
        AND NOT EXISTS (
          SELECT 1 FROM review_doubtful d
          WHERE d.face_id = f.id AND d.person_id = f.person_id
        ) THEN f.person_id END,
      CASE WHEN b.link_method = 'manual' AND b.person_id IS NOT NULL
        THEN b.person_id END
    )
  ''';

  Future<String> _computeBodyStamp() async {
    final row = await _db
        .customSelect(
          '''
          SELECT
            (SELECT COUNT(*) || ':' || COALESCE(SUM(id), 0) || ':' ||
                    COALESCE(SUM(CASE WHEN TRIM(COALESCE(name, '')) != '' THEN id ELSE 0 END), 0) || ':' ||
                    COALESCE(SUM(hidden), 0) || ':' || COALESCE(SUM(grouping_locked), 0)
             FROM persons WHERE kind = 'person') AS p_sig,
            (SELECT COUNT(*) || ':' || COALESCE(SUM(COALESCE(person_id, 0)), 0) || ':' || COALESCE(SUM(id), 0)
             FROM bodies) AS b_all,
            (SELECT COUNT(*) || ':' || COALESCE(SUM(id), 0)
             FROM bodies WHERE person_id IS NULL) AS b_unassigned,
            (SELECT COUNT(*) || ':' || COALESCE(SUM(id), 0)
             FROM bodies WHERE face_id IS NULL) AS b_faceless,
            (SELECT COUNT(*) || ':' || COALESCE(SUM(COALESCE(person_id, 0)), 0) || ':' || COALESCE(SUM(id), 0)
             FROM faces) AS f_all,
            (SELECT COUNT(*) || ':' || COALESCE(SUM(face_id), 0)
             FROM face_confirmations) AS fc_sig,
            (SELECT COUNT(*) || ':' || COALESCE(SUM(face_id), 0)
             FROM review_doubtful) AS rd_sig,
            (SELECT COUNT(*) || ':' || COALESCE(SUM(body_id + person_id), 0)
             FROM body_rejections) AS br_sig,
            (SELECT COUNT(*) || ':' || COALESCE(SUM(body_a + body_b), 0)
             FROM body_distinct) AS bd_sig,
            (SELECT COUNT(*) FROM media WHERE body_embedding_version != 0) AS be_sig,
            (SELECT value FROM settings WHERE key = ?1) AS fb_sig
          ''',
          variables: [Variable.withString(PeopleRepository.feedbackRevisionKey)],
          readsFrom: {
            _db.persons,
            _db.bodies,
            _db.faces,
            _db.faceConfirmations,
            _db.reviewDoubtful,
            _db.bodyRejections,
            _db.bodyDistinct,
            _db.media,
            _db.settings,
          },
        )
        .getSingle();
    return [
      row.readNullable<String>('p_sig') ?? '',
      row.readNullable<String>('b_all') ?? '',
      row.readNullable<String>('b_unassigned') ?? '',
      row.readNullable<String>('b_faceless') ?? '',
      row.readNullable<String>('f_all') ?? '',
      row.readNullable<String>('fc_sig') ?? '',
      row.readNullable<String>('rd_sig') ?? '',
      row.readNullable<String>('br_sig') ?? '',
      row.readNullable<String>('bd_sig') ?? '',
      '${row.read<int>('be_sig')}',
      row.readNullable<String>('fb_sig') ?? '',
    ].join('|');
  }

  void _storeSnapshot(String key, String stamp, BodyCollectSnapshot snapshot) {
    _snapshotCache.remove(key);
    _snapshotCache[key] = (stamp: stamp, snapshot: snapshot);
    while (_snapshotCache.length > _maxSnapshotCacheEntries) {
      _snapshotCache.remove(_snapshotCache.keys.first);
    }
  }

  Future<_BodyMatcherContext> _loadContext({
    int? includePersonId,
    String? stamp,
  }) async {
    final cached = _cachedContext;
    if (stamp != null &&
        cached != null &&
        cached.stamp == stamp &&
        (includePersonId == null ||
            cached.ctx.verifiedIds.contains(includePersonId))) {
      return cached.ctx;
    }

    // 1. Verified person IDs (named OR has confirmed face OR has manual body; plus targetPersonId if given).
    final verifiedRows = await _db
        .customSelect(
          '''
          SELECT p.id FROM persons p
          WHERE p.kind = 'person' AND p.hidden = 0 AND p.grouping_locked = 0
            AND (
              TRIM(COALESCE(p.name, '')) != ''
              OR EXISTS (SELECT 1 FROM face_confirmations c WHERE c.person_id = p.id)
              OR EXISTS (SELECT 1 FROM bodies b WHERE b.person_id = p.id AND b.link_method = 'manual' AND b.hidden = 0)
              ${includePersonId == null ? '' : 'OR p.id = ?1'}
            )
          ORDER BY p.id
          ''',
          variables: [
            if (includePersonId != null) Variable.withInt(includePersonId),
          ],
          readsFrom: {
            _db.persons,
            _db.faceConfirmations,
            _db.bodies,
          },
        )
        .get();
    final verifiedIds = {for (final r in verifiedRows) r.read<int>('id')};
    if (verifiedIds.isEmpty) {
      const empty = _BodyMatcherContext(
        verifiedIds: {},
        profiles: [],
        allEvents: [],
        videoOwners: {},
        framePeople: {},
        confirmedCountByPid: {},
      );
      if (stamp != null) _cachedContext = (stamp: stamp, ctx: empty);
      return empty;
    }

    // 2. Confirmed bodies of verified people.
    final anchorRows = await _db
        .customSelect(
          '''
          SELECT b.id, b.media_id, b.chest_embedding, b.buttocks_embedding,
                 b.osnet_v1, b.morphology, $_confirmedBodyOwnerSql AS owner_id
          FROM bodies b
          LEFT JOIN faces f ON f.id = b.face_id
          WHERE b.kind = 'person' AND b.hidden = 0
            AND (b.ownership IS NULL OR b.ownership != 'none')
            AND $_confirmedBodyOwnerSql IS NOT NULL
          ORDER BY b.id
          ''',
          readsFrom: {_db.bodies, _db.faces, _db.reviewDoubtful},
        )
        .get();

    final rawAnchors = <_RawAnchorBodyRow>[];
    for (final r in anchorRows) {
      final pid = r.readNullable<int>('owner_id');
      if (pid == null || !verifiedIds.contains(pid)) continue;
      rawAnchors.add(
        _RawAnchorBodyRow(
          id: r.read<int>('id'),
          ownerId: pid,
          chestBlob: r.readNullable<Uint8List>('chest_embedding'),
          buttocksBlob: r.readNullable<Uint8List>('buttocks_embedding'),
          osnetBlob: r.readNullable<Uint8List>('osnet_v1'),
          morphologyJson: r.readNullable<String>('morphology'),
        ),
      );
    }

    // 3. All known person sightings across photos/videos (faces + confirmed bodies)
    // for session timestamps, video ownership, and same-frame conflict checks.
    final sightingRows = await _db
        .customSelect(
          '''
          SELECT f.person_id AS pid, f.media_id, f.frame_number, m.taken_at, m.kind AS media_kind
          FROM faces f
          JOIN media m ON m.id = f.media_id
          WHERE f.person_id IS NOT NULL AND f.hidden = 0 AND f.kind = 'person'
            AND (f.ownership IS NULL OR f.ownership != 'none')
            AND NOT EXISTS (
              SELECT 1 FROM review_doubtful d
              WHERE d.face_id = f.id AND d.person_id = f.person_id
            )
          UNION
          SELECT $_confirmedBodyOwnerSql AS pid, b.media_id, b.frame_number, m.taken_at, m.kind AS media_kind
          FROM bodies b
          LEFT JOIN faces f ON f.id = b.face_id
          JOIN media m ON m.id = b.media_id
          WHERE b.hidden = 0 AND b.kind = 'person'
            AND (b.ownership IS NULL OR b.ownership != 'none')
            AND $_confirmedBodyOwnerSql IS NOT NULL
          ''',
          readsFrom: {_db.faces, _db.bodies, _db.media, _db.reviewDoubtful},
        )
        .get();

    final timesByPid = <int, Set<int>>{};
    final videoIdsByPid = <int, Set<int>>{};
    final videoOwners = <int, Set<int>>{};
    final framePeople = <String, Set<int>>{};
    final allEvents = <_SessionEvent>[];

    for (final r in sightingRows) {
      final pid = r.readNullable<int>('pid');
      final mediaId = r.readNullable<int>('media_id');
      if (pid == null || mediaId == null) continue;
      final frameNumber = r.readNullable<int>('frame_number');
      final takenAt = r.readNullable<int>('taken_at');
      final isVideo = r.read<String>('media_kind') == 'video';
      framePeople.putIfAbsent('$mediaId:${frameNumber ?? ''}', () => {}).add(pid);
      if (isVideo) {
        videoOwners.putIfAbsent(mediaId, () => {}).add(pid);
        videoIdsByPid.putIfAbsent(pid, () => {}).add(mediaId);
      }
      if (takenAt != null) {
        timesByPid.putIfAbsent(pid, () => {}).add(takenAt);
        allEvents.add(_SessionEvent(takenAt, pid));
      }
    }
    allEvents.sort((a, b) => a.takenAt.compareTo(b.takenAt));

    final sortedTimesByPid = <int, List<int>>{
      for (final MapEntry(key: pid, value: set) in timesByPid.entries)
        pid: set.toList()..sort(),
    };

    final built = rawAnchors.length > 50
        ? await Isolate.run(
            () => _buildBodyProfilesWork(
              verifiedIds: verifiedIds,
              anchors: rawAnchors,
              sortedTimesByPid: sortedTimesByPid,
              videoIdsByPid: videoIdsByPid,
            ),
          )
        : _buildBodyProfilesWork(
            verifiedIds: verifiedIds,
            anchors: rawAnchors,
            sortedTimesByPid: sortedTimesByPid,
            videoIdsByPid: videoIdsByPid,
          );

    final ctx = _BodyMatcherContext(
      verifiedIds: verifiedIds,
      profiles: built.profiles,
      allEvents: allEvents,
      videoOwners: videoOwners,
      framePeople: framePeople,
      confirmedCountByPid: built.confirmedCountByPid,
    );
    if (stamp != null) {
      _cachedContext = (stamp: stamp, ctx: ctx);
    }
    return ctx;
  }

  Future<List<_CandidateBodyData>> _loadUnassignedCandidates({
    String? stamp,
  }) async {
    final cached = _cachedCandidates;
    if (stamp != null && cached != null && cached.stamp == stamp) {
      return cached.candidates;
    }

    final rejRows = await _db
        .customSelect(
          "SELECT r.body_id, r.person_id FROM body_rejections r JOIN bodies b ON b.id = r.body_id WHERE b.kind = 'person'",
          readsFrom: {_db.bodyRejections, _db.bodies},
        )
        .get();
    final rejectedByBody = <int, Set<int>>{};
    for (final r in rejRows) {
      rejectedByBody
          .putIfAbsent(r.read<int>('body_id'), () => {})
          .add(r.read<int>('person_id'));
    }

    final distinctRows = await _db.select(_db.bodyDistinct).get();
    final distinctByBody = <int, Set<int>>{};
    for (final d in distinctRows) {
      distinctByBody.putIfAbsent(d.bodyA, () => {}).add(d.bodyB);
      distinctByBody.putIfAbsent(d.bodyB, () => {}).add(d.bodyA);
    }

    final rows = await _db
        .customSelect(
          '''
          SELECT b.id, b.media_id, b.frame_number, b.timestamp_ms, b.crop_path,
                 b.chest_embedding, b.buttocks_embedding, b.osnet_v1, b.morphology,
                 m.taken_at, m.kind AS media_kind,
                 CASE WHEN b.media_id IS NOT NULL AND EXISTS (
                   SELECT 1 FROM faces uf
                   WHERE uf.media_id = b.media_id
                     AND uf.frame_number IS b.frame_number
                     AND uf.kind = 'person' AND uf.hidden = 0
                     AND (uf.ownership IS NULL OR uf.ownership != 'none')
                     AND uf.face_px >= 28
                     AND NOT EXISTS (
                       SELECT 1 FROM bodies ob
                       WHERE ob.face_id = uf.id AND ob.hidden = 0
                     )
                 ) THEN 1 ELSE 0 END AS has_unpaired_face,
                 CASE WHEN b.media_id IS NOT NULL AND EXISTS (
                   SELECT 1 FROM faces uf
                   WHERE uf.media_id = b.media_id
                     AND uf.frame_number IS b.frame_number
                     AND uf.kind = 'person' AND uf.hidden = 0
                     AND (uf.ownership IS NULL OR uf.ownership != 'none')
                     AND NOT EXISTS (
                       SELECT 1 FROM bodies ob
                       WHERE ob.face_id = uf.id AND ob.hidden = 0
                     )
                     AND uf.bbox_x + uf.bbox_w / 2.0 BETWEEN b.bbox_x - 0.05 * b.bbox_w AND b.bbox_x + 1.05 * b.bbox_w
                     AND uf.bbox_y + uf.bbox_h / 2.0 BETWEEN b.bbox_y - 0.25 * b.bbox_h AND b.bbox_y + 1.05 * b.bbox_h
                 ) THEN 1 ELSE 0 END AS has_overlapping_unpaired_face,
                 CASE WHEN b.media_id IS NOT NULL
                   AND (SELECT COUNT(*) FROM bodies sb
                        WHERE sb.media_id = b.media_id
                          AND sb.frame_number IS b.frame_number
                          AND sb.kind = 'person' AND sb.hidden = 0
                          AND (sb.ownership IS NULL OR sb.ownership != 'none')) = 1
                   AND EXISTS (
                     SELECT 1 FROM faces af
                     WHERE af.media_id = b.media_id
                       AND af.frame_number IS b.frame_number
                       AND af.kind = 'person' AND af.hidden = 0
                       AND (af.ownership IS NULL OR af.ownership != 'none')
                   )
                 THEN 1 ELSE 0 END AS is_sole_body_with_face
          FROM bodies b
          LEFT JOIN media m ON m.id = b.media_id
          WHERE b.kind = 'person' AND b.hidden = 0
            AND b.person_id IS NULL AND b.face_id IS NULL
            AND (b.ownership IS NULL OR b.ownership != 'none')
            AND (b.chest_embedding IS NOT NULL OR b.buttocks_embedding IS NOT NULL OR b.osnet_v1 IS NOT NULL)
          ORDER BY b.id
          ''',
          readsFrom: {_db.bodies, _db.media, _db.faces},
        )
        .get();

    final rawRows = <_RawCandidateBodyRow>[
      for (final r in rows)
        _RawCandidateBodyRow(
          id: r.read<int>('id'),
          mediaId: r.readNullable<int>('media_id'),
          frameNumber: r.readNullable<int>('frame_number'),
          cropPath: r.readNullable<String>('crop_path'),
          takenAt: r.readNullable<int>('taken_at'),
          isVideo: r.readNullable<String>('media_kind') == 'video',
          timestampMs: r.readNullable<int>('timestamp_ms'),
          chestBlob: r.readNullable<Uint8List>('chest_embedding'),
          buttocksBlob: r.readNullable<Uint8List>('buttocks_embedding'),
          osnetBlob: r.readNullable<Uint8List>('osnet_v1'),
          morphologyJson: r.readNullable<String>('morphology'),
          rejectedPids: rejectedByBody[r.read<int>('id')] ?? const {},
          distinctBodyIds: distinctByBody[r.read<int>('id')] ?? const {},
          hasUnpairedFaceInFrame: r.read<int>('has_unpaired_face') != 0,
          hasOverlappingUnpairedFace:
              r.read<int>('has_overlapping_unpaired_face') != 0,
          isSoleBodyWithFaceInFrame:
              r.read<int>('is_sole_body_with_face') != 0,
        ),
    ];

    final out = rawRows.length > 100
        ? await Isolate.run(() => _parseCandidateBodiesWork(rawRows))
        : _parseCandidateBodiesWork(rawRows);
    if (stamp != null) {
      _cachedCandidates = (stamp: stamp, candidates: out);
    }
    return out;
  }

  /// Applies strict multi-signal same-session / same-video auto-links (`link_method = 'body_session'`)
  /// for verified people. Re-derives previous `body_session` links while preserving manual links.
  Future<int> applyAutoLinks() async {
    await _db.customUpdate(
      "UPDATE bodies SET person_id = NULL, link_method = NULL, link_confidence = NULL "
      "WHERE link_method = 'body_session' AND kind = 'person' "
      'AND NOT EXISTS (SELECT 1 FROM persons p WHERE p.id = bodies.person_id AND p.grouping_locked = 1)',
      updates: {_db.bodies},
    );
    invalidateCache();
    final stamp = await _computeBodyStamp();
    final ctx = await _loadContext(stamp: stamp);
    if (ctx.profiles.isEmpty) return 0;
    final candidates = await _loadUnassignedCandidates(stamp: stamp);
    if (candidates.isEmpty) return 0;

    final scored = await _runEvaluateBodies(
      profiles: ctx.profiles,
      candidates: candidates,
      allEvents: ctx.allEvents,
      videoOwners: ctx.videoOwners,
      framePeople: ctx.framePeople,
      sessionWindowMs: sessionWindowMs,
    );
    final autoMatches = scored.where((m) => m.isAuto).toList();
    if (autoMatches.isEmpty) return 0;

    final linked = await _db.transaction(() async {
      var count = 0;
      final usedFramePerson = <String>{};
      for (final m in autoMatches) {
        final key = m.mediaId == null
            ? null
            : '${m.mediaId}:${m.frameNumber ?? ''}:${m.personId}';
        if (key != null && !usedFramePerson.add(key)) continue;
        final updated = await _db.customUpdate(
          "UPDATE bodies SET person_id = ?1, link_method = 'body_session', link_confidence = ?2 "
          "WHERE id = ?3 AND person_id IS NULL AND face_id IS NULL AND link_method IS NOT 'manual' "
          "AND (ownership IS NULL OR ownership != 'none') AND hidden = 0 AND kind = 'person' "
          'AND NOT EXISTS (SELECT 1 FROM body_rejections r WHERE r.body_id = bodies.id AND r.person_id = ?1) '
          'AND NOT ${bodyConflictWithPerson('bodies.id', '?1')} '
          'AND NOT ${bodySharesFrameWithPerson('?3', '?1')}',
          variables: [
            Variable.withInt(m.personId),
            Variable.withReal(double.parse(m.score.toStringAsFixed(4))),
            Variable.withInt(m.bodyId),
          ],
          updates: {_db.bodies},
        );
        if (updated > 0) {
          count += updated;
          await _db.customUpdate(
            'DELETE FROM review_body_links WHERE body_id = ?',
            variables: [Variable.withInt(m.bodyId)],
            updates: {_db.reviewBodyLinks},
          );
        }
      }
      return count;
    });
    if (linked > 0) invalidateCache();
    return linked;
  }

  /// Applies strict multi-signal auto-links (`link_method = 'body_session'`) ONLY for
  /// [personId] (used by the Verified Fingerprint Sweep). Never touches other people's bodies.
  Future<
    ({
      int linkedCount,
      int photoCount,
      int videoCount,
      Set<int> linkedMediaIds,
    })
  >
  applyAutoLinksForPerson(int personId) async {
    final stamp = await _computeBodyStamp();
    final ctx = await _loadContext(includePersonId: personId, stamp: stamp);
    if (!ctx.profiles.any((p) => p.pid == personId)) {
      return (
        linkedCount: 0,
        photoCount: 0,
        videoCount: 0,
        linkedMediaIds: const <int>{},
      );
    }
    final candidates = await _loadUnassignedCandidates(stamp: stamp);
    if (candidates.isEmpty) {
      return (
        linkedCount: 0,
        photoCount: 0,
        videoCount: 0,
        linkedMediaIds: const <int>{},
      );
    }

    final scored = await _runEvaluateBodies(
      profiles: ctx.profiles,
      candidates: candidates,
      allEvents: ctx.allEvents,
      videoOwners: ctx.videoOwners,
      framePeople: ctx.framePeople,
      sessionWindowMs: sessionWindowMs,
      targetPersonId: personId,
    );
    final autoMatches = scored
        .where((m) => m.isAuto && m.personId == personId)
        .toList();
    if (autoMatches.isEmpty) {
      return (
        linkedCount: 0,
        photoCount: 0,
        videoCount: 0,
        linkedMediaIds: const <int>{},
      );
    }

    final linkedMediaIds = <int>{};
    final photoIds = <int>{};
    final videoIds = <int>{};
    final linked = await _db.transaction(() async {
      var count = 0;
      final usedFramePerson = <String>{};
      for (final m in autoMatches) {
        final key = m.mediaId == null
            ? null
            : '${m.mediaId}:${m.frameNumber ?? ''}:${m.personId}';
        if (key != null && !usedFramePerson.add(key)) continue;
        final updated = await _db.customUpdate(
          "UPDATE bodies SET person_id = ?1, link_method = 'body_session', link_confidence = ?2 "
          "WHERE id = ?3 AND person_id IS NULL AND face_id IS NULL AND link_method IS NOT 'manual' "
          "AND (ownership IS NULL OR ownership != 'none') AND hidden = 0 AND kind = 'person' "
          'AND NOT EXISTS (SELECT 1 FROM body_rejections r WHERE r.body_id = bodies.id AND r.person_id = ?1) '
          'AND NOT ${bodyConflictWithPerson('bodies.id', '?1')} '
          'AND NOT ${bodySharesFrameWithPerson('?3', '?1')}',
          variables: [
            Variable.withInt(m.personId),
            Variable.withReal(double.parse(m.score.toStringAsFixed(4))),
            Variable.withInt(m.bodyId),
          ],
          updates: {_db.bodies},
        );
        if (updated > 0) {
          count += updated;
          if (m.mediaId != null) {
            linkedMediaIds.add(m.mediaId!);
            if (m.isVideo) {
              videoIds.add(m.mediaId!);
            } else {
              photoIds.add(m.mediaId!);
            }
          }
          await _db.customUpdate(
            'DELETE FROM review_body_links WHERE body_id = ?',
            variables: [Variable.withInt(m.bodyId)],
            updates: {_db.reviewBodyLinks},
          );
        }
      }
      return count;
    });
    if (linked > 0) invalidateCache();
    return (
      linkedCount: linked,
      photoCount: photoIds.length,
      videoCount: videoIds.length,
      linkedMediaIds: linkedMediaIds,
    );
  }

  /// Refreshes review-only exposed body suggestions (`method = 'exposed_body'`) for verified people.
  /// Never overwrites stronger face / weak-face / mark links already in `review_body_links`.
  Future<int> publishSuggestions({int maxPerPerson = 40}) async {
    await _db.customUpdate(
      "DELETE FROM review_body_links WHERE method = 'exposed_body'",
      updates: {_db.reviewBodyLinks},
    );
    final stamp = await _computeBodyStamp();
    final ctx = await _loadContext(stamp: stamp);
    if (ctx.profiles.isEmpty) return 0;
    final candidates = await _loadUnassignedCandidates(stamp: stamp);
    if (candidates.isEmpty) return 0;

    final scored = await _runEvaluateBodies(
      profiles: ctx.profiles,
      candidates: candidates,
      allEvents: ctx.allEvents,
      videoOwners: ctx.videoOwners,
      framePeople: ctx.framePeople,
      sessionWindowMs: sessionWindowMs,
    );
    final strong = scored.where((m) => m.isStrongSuggestion).toList();
    if (strong.isEmpty) return 0;

    return _db.transaction(() async {
      var inserted = 0;
      final perPerson = <int, int>{};
      for (final m in strong) {
        final c = perPerson[m.personId] ?? 0;
        if (c >= maxPerPerson) continue;
        final n = await _db.customUpdate(
          "INSERT OR IGNORE INTO review_body_links (body_id, person_id, method, confidence) "
          "SELECT b.id, ?2, 'exposed_body', ?3 FROM bodies b "
          'JOIN persons p ON p.id = ?2 AND p.kind = \'person\' AND p.grouping_locked = 0 '
          "WHERE b.id = ?1 AND b.person_id IS NULL AND b.face_id IS NULL AND b.hidden = 0 "
          "AND (b.ownership IS NULL OR b.ownership != 'none') "
          'AND NOT EXISTS (SELECT 1 FROM body_rejections r WHERE r.body_id = b.id AND r.person_id = ?2) '
          'AND NOT ${bodyConflictWithPerson('b.id', '?2')} '
          'AND NOT ${bodySharesFrameWithPerson('?1', '?2')}',
          variables: [
            Variable.withInt(m.bodyId),
            Variable.withInt(m.personId),
            Variable.withReal(double.parse(m.score.toStringAsFixed(4))),
          ],
          updates: {_db.reviewBodyLinks},
        );
        if (n > 0) {
          inserted += n;
          perPerson[m.personId] = c + 1;
        }
      }
      return inserted;
    });
  }

  /// Scans unassigned faceless bodies for [personId] (used by Smart Collect -> Bodies & Exposed).
  Future<BodyCollectSnapshot> scanForPerson(
    int personId, {
    int maxCandidates = 300,
  }) async {
    final cacheKey = '$personId:$maxCandidates';
    final stamp = await _computeBodyStamp();
    final cachedSnap = _snapshotCache[cacheKey];
    if (cachedSnap != null && cachedSnap.stamp == stamp) {
      return cachedSnap.snapshot;
    }

    final ctx = await _loadContext(includePersonId: personId, stamp: stamp);
    final targetConfirmedBodies = ctx.confirmedCountByPid[personId] ?? 0;
    final hasFingerprint = ctx.profiles.any((p) => p.pid == personId);
    if (!hasFingerprint) {
      final snap = BodyCollectSnapshot(
        personId: personId,
        confirmedBodyCount: targetConfirmedBodies,
        hasBodyFingerprint: false,
        sameSession: const [],
        strongMatch: const [],
        possible: const [],
      );
      _storeSnapshot(cacheKey, stamp, snap);
      return snap;
    }
    final candidates = await _loadUnassignedCandidates(stamp: stamp);
    if (candidates.isEmpty) {
      final snap = BodyCollectSnapshot(
        personId: personId,
        confirmedBodyCount: targetConfirmedBodies,
        hasBodyFingerprint: true,
        sameSession: const [],
        strongMatch: const [],
        possible: const [],
      );
      _storeSnapshot(cacheKey, stamp, snap);
      return snap;
    }

    final scored = await _runEvaluateBodies(
      profiles: ctx.profiles,
      candidates: candidates,
      allEvents: ctx.allEvents,
      videoOwners: ctx.videoOwners,
      framePeople: ctx.framePeople,
      targetPersonId: personId,
      sessionWindowMs: sessionWindowMs,
    );

    final sameSession = <BodyCollectCandidate>[];
    final strongMatch = <BodyCollectCandidate>[];
    final possible = <BodyCollectCandidate>[];

    for (final m in scored) {
      final b = m.band;
      if (b == null) continue;
      if (sameSession.length + strongMatch.length + possible.length >=
          maxCandidates) {
        break;
      }
      final item = BodyCollectCandidate(
        bodyId: m.bodyId,
        mediaId: m.mediaId,
        cropPath: m.cropPath,
        score: m.score,
        margin: m.margin,
        band: b,
        reasons: m.reasons,
        chestScore: m.chestScore,
        buttocksScore: m.buttocksScore,
        osnetScore: m.osnetScore,
        isVideo: m.isVideo,
        timestampMs: m.timestampMs,
      );
      switch (b) {
        case BodyCollectBand.sameSession:
          sameSession.add(item);
        case BodyCollectBand.strongMatch:
          strongMatch.add(item);
        case BodyCollectBand.possible:
          possible.add(item);
      }
    }

    final snapshot = BodyCollectSnapshot(
      personId: personId,
      confirmedBodyCount: targetConfirmedBodies,
      hasBodyFingerprint: true,
      sameSession: sameSession,
      strongMatch: strongMatch,
      possible: possible,
    );
    _storeSnapshot(cacheKey, stamp, snapshot);
    return snapshot;
  }

  /// Commits manual body accept/reject decisions immediately in SQLite,
  /// triggers persistent active-learning feedback, and enqueues ONLY the
  /// affected media IDs into the durable background folder-sync queue.
  Future<BodyDecisionsResult> commitDecisions({
    required int personId,
    required List<int> acceptBodyIds,
    required List<int> rejectBodyIds,
    PeopleRepository? peopleRepo,
  }) async {
    var linked = 0;
    var rejected = 0;
    final acceptedIds = <int>[];

    await _db.transaction(() async {
      for (final bodyId in acceptBodyIds) {
        final n = await _db.customUpdate(
          "UPDATE bodies SET person_id = ?1, link_method = 'manual', link_confidence = 1.0 "
          "WHERE id = ?2 AND person_id IS NULL AND face_id IS NULL AND hidden = 0 "
          "AND (ownership IS NULL OR ownership != 'none') AND kind = 'person' "
          'AND NOT ${bodyConflictWithPerson('bodies.id', '?1')}',
          variables: [Variable.withInt(personId), Variable.withInt(bodyId)],
          updates: {_db.bodies},
        );
        if (n > 0) {
          linked += n;
          acceptedIds.add(bodyId);
          await _db.customUpdate(
            'DELETE FROM review_body_links WHERE body_id = ?',
            variables: [Variable.withInt(bodyId)],
            updates: {_db.reviewBodyLinks},
          );
          await _db.customUpdate(
            'DELETE FROM body_rejections WHERE body_id = ? AND person_id = ?',
            variables: [Variable.withInt(bodyId), Variable.withInt(personId)],
            updates: {_db.bodyRejections},
          );
        }
      }
      for (final bodyId in rejectBodyIds) {
        await _db.customUpdate(
          'INSERT OR IGNORE INTO body_rejections (body_id, person_id) VALUES (?1, ?2)',
          variables: [
            Variable.withInt(bodyId),
            Variable.withInt(personId),
          ],
          updates: {_db.bodyRejections},
        );
        await _db.customUpdate(
          'DELETE FROM review_body_links WHERE body_id = ? AND person_id = ?',
          variables: [Variable.withInt(bodyId), Variable.withInt(personId)],
          updates: {_db.reviewBodyLinks},
        );
        rejected++;
      }
    });

    final linkedMediaIds = <int>{};
    if (acceptedIds.isNotEmpty) {
      for (var i = 0; i < acceptedIds.length; i += 400) {
        final chunk = acceptedIds.sublist(
          i,
          math.min(i + 400, acceptedIds.length),
        );
        final marks = List.filled(chunk.length, '?').join(',');
        final rows = await _db
            .customSelect(
              'SELECT DISTINCT media_id FROM bodies WHERE id IN ($marks) AND media_id IS NOT NULL',
              variables: [for (final id in chunk) Variable.withInt(id)],
              readsFrom: {_db.bodies},
            )
            .get();
        for (final r in rows) {
          linkedMediaIds.add(r.read<int>('media_id'));
        }
      }
    }

    if (linked > 0 || rejected > 0) {
      await _db.putSetting(
        PeopleRepository.feedbackRevisionKey,
        DateTime.now().microsecondsSinceEpoch.toString(),
      );
      if (peopleRepo != null && linkedMediaIds.isNotEmpty) {
        // Persist only the newly-linked media to the durable background sync queue
        // so Confirm & Link returns immediately and moves continue across restarts.
        await peopleRepo.autoOrganizer?.enqueueMedia(linkedMediaIds);
      }
    }

    invalidateCache();
    return BodyDecisionsResult(
      linkedCount: linked,
      rejectedCount: rejected,
      linkedMediaIds: linkedMediaIds,
    );
  }

  /// Commits manual body accept/reject decisions from Smart Collect -> Bodies & Exposed,
  /// triggers active-learning feedback, and returns the updated snapshot.
  Future<BodyCollectCommitResult> commitBatch({
    required int personId,
    required List<int> acceptBodyIds,
    required List<int> rejectBodyIds,
    PeopleRepository? peopleRepo,
  }) async {
    final decisions = await commitDecisions(
      personId: personId,
      acceptBodyIds: acceptBodyIds,
      rejectBodyIds: rejectBodyIds,
      peopleRepo: peopleRepo,
    );
    final snapshot = await scanForPerson(personId);
    return BodyCollectCommitResult(
      linkedCount: decisions.linkedCount,
      rejectedCount: decisions.rejectedCount,
      snapshot: snapshot,
    );
  }
}
