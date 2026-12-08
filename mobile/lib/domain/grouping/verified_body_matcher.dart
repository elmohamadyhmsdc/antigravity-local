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
  final copy = Uint8List.fromList(blob);
  final raw = copy.buffer.asFloat32List();
  var normSq = 0.0;
  for (var i = 0; i < raw.length; i++) {
    final v = raw[i];
    if (!v.isFinite) return null;
    normSq += v * v;
  }
  if (normSq <= 1e-12) return null;
  final inv = 1.0 / math.sqrt(normSq);
  for (var i = 0; i < raw.length; i++) {
    raw[i] = raw[i] * inv;
  }
  return raw;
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
  var s = 0.0;
  for (var i = 0; i < a.length; i++) {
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
    return 0.25 * protoSim + 0.45 * bestSub + 0.30 * topMean;
  }
  return 0.45 * protoSim + 0.55 * topMean;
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
  final out = <_ScoredBodyMatch>[];

  for (final cand in candidates) {
    if (cand.chest == null && cand.buttocks == null && cand.osnet == null) {
      continue;
    }
    final frameKey = cand.mediaId == null
        ? null
        : '${cand.mediaId}:${cand.frameNumber ?? ''}';
    final inFrame = frameKey == null ? const <int>{} : (framePeople[frameKey] ?? const <int>{});

    final evals = <_EvalEntry>[];
    for (final prof in profiles) {
      if (!prof.hasAnyVisual) continue;
      if (cand.rejectedPids.contains(prof.pid)) continue;
      if (inFrame.contains(prof.pid)) continue;
      if (cand.distinctBodyIds.isNotEmpty &&
          prof.anchorBodyIds.any(cand.distinctBodyIds.contains)) {
        continue;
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
      if (sChest == null && sButtocks == null && sOsnet == null) continue;

      final vBest = math.max(sChest ?? 0.0, sButtocks ?? 0.0);
      final dSkin = _skinDistance(cand.morphology.skinToneLab, prof.skinToneLab);
      final skinVeto = dSkin != null && dSkin > 18.0;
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
          inSameVideo || _hasTimeWithin(prof.sessionTimes, cand.takenAt, sessionWindowMs);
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

      evals.add(
        _EvalEntry(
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
        ),
      );
    }

    if (evals.isEmpty) continue;
    evals.sort((a, b) => b.score.compareTo(a.score));

    final chosen = targetPersonId == null
        ? evals.first
        : evals.where((e) => e.pid == targetPersonId).firstOrNull;
    if (chosen == null) continue;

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
    final bool visualAutoOk =
        (chosen.vBest >= 0.72 && vMargin >= 0.06) ||
        (chosen.sChest != null &&
            chosen.sButtocks != null &&
            chosen.sChest! >= 0.65 &&
            chosen.sButtocks! >= 0.65 &&
            vMargin >= 0.05) ||
        (chosen.sOsnet != null &&
            chosen.sOsnet! >= 0.78 &&
            osnetMargin >= 0.06 &&
            (chosen.dSkin == null || chosen.dSkin! <= 12.0));
    final bool isAuto =
        targetPersonId == null &&
        chosen.solePersonInSession &&
        !chosen.skinVeto &&
        !chosen.morphVeto &&
        visualAutoOk;

    // Strong suggestion (for Review & Smart Collect Strong Match band).
    final bool isStrong =
        !chosen.skinVeto &&
        !chosen.morphVeto &&
        ((chosen.vBest >= 0.76 && vMargin >= 0.04) ||
            (chosen.sChest != null &&
                chosen.sButtocks != null &&
                chosen.sChest! >= 0.68 &&
                chosen.sButtocks! >= 0.68 &&
                vMargin >= 0.03) ||
            (chosen.hasMoleMatch && chosen.vBest >= 0.62) ||
            (chosen.sOsnet != null &&
                chosen.sOsnet! >= 0.80 &&
                osnetMargin >= 0.04));

    BodyCollectBand? band;
    if (!chosen.skinVeto &&
        chosen.inSessionWindow &&
        (chosen.vBest >= 0.58 || (chosen.sOsnet ?? 0.0) >= 0.68)) {
      band = BodyCollectBand.sameSession;
    } else if (isStrong) {
      band = BodyCollectBand.strongMatch;
    } else if (!chosen.skinVeto &&
        (chosen.vBest >= 0.64 || (chosen.sOsnet ?? 0.0) >= 0.74)) {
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
        isStrongSuggestion: isStrong || (chosen.inSessionWindow && !chosen.skinVeto && chosen.vBest >= 0.64),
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
}) => Isolate.run(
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

/// On-device Multi-Signal Verified Body & Exposed-Region Fingerprint Matcher.
///
/// Combines DINOv2 exposed-region embeddings (`chest_embedding`, `buttocks_embedding`),
/// `morphology` (`skin_tone_lab`, span ratios, `micro_marks` mole constellations),
/// `osnet_v1` silhouette descriptors, and shooting-session / video continuity (`taken_at`).
class VerifiedBodyMatcher {
  VerifiedBodyMatcher(this._db, {this.sessionWindowMs = bodySessionWindowMs});

  final AppDatabase _db;
  final int sessionWindowMs;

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

  Future<
    ({
      List<_PersonBodyProfile> profiles,
      List<_SessionEvent> allEvents,
      Map<int, Set<int>> videoOwners,
      Map<String, Set<int>> framePeople,
      int targetConfirmedBodies,
    })
  >
  _loadContext({int? includePersonId}) async {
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
      return (
        profiles: const <_PersonBodyProfile>[],
        allEvents: const <_SessionEvent>[],
        videoOwners: const <int, Set<int>>{},
        framePeople: const <String, Set<int>>{},
        targetConfirmedBodies: 0,
      );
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
    var targetConfirmedCount = 0;

    for (final r in anchorRows) {
      final pid = r.readNullable<int>('owner_id');
      if (pid == null || !verifiedIds.contains(pid)) continue;
      if (includePersonId != null && pid == includePersonId) {
        targetConfirmedCount++;
      }
      anchorIdsByPid.putIfAbsent(pid, () => {}).add(r.read<int>('id'));
      final c = _unitFloat32(
        r.readNullable<Uint8List>('chest_embedding'),
        patchEmbeddingDim,
      );
      if (c != null) chestsByPid.putIfAbsent(pid, () => []).add(c);
      final bt = _unitFloat32(
        r.readNullable<Uint8List>('buttocks_embedding'),
        patchEmbeddingDim,
      );
      if (bt != null) buttocksByPid.putIfAbsent(pid, () => []).add(bt);
      final os = _unitOsnet(r.readNullable<Uint8List>('osnet_v1'));
      if (os != null) osnetsByPid.putIfAbsent(pid, () => []).add(os);
      final morph = _parseMorphology(r.readNullable<String>('morphology'));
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
      final times = (timesByPid[pid] ?? const <int>{}).toList()..sort();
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
          sessionTimes: times,
          videoMediaIds: videoIdsByPid[pid] ?? const {},
          anchorBodyIds: anchorIdsByPid[pid] ?? const {},
        ),
      );
    }

    return (
      profiles: profiles,
      allEvents: allEvents,
      videoOwners: videoOwners,
      framePeople: framePeople,
      targetConfirmedBodies: targetConfirmedCount,
    );
  }

  Future<List<_CandidateBodyData>> _loadUnassignedCandidates() async {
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
                 m.taken_at, m.kind AS media_kind
          FROM bodies b
          LEFT JOIN media m ON m.id = b.media_id
          WHERE b.kind = 'person' AND b.hidden = 0
            AND b.person_id IS NULL AND b.face_id IS NULL
            AND (b.ownership IS NULL OR b.ownership != 'none')
            AND (b.chest_embedding IS NOT NULL OR b.buttocks_embedding IS NOT NULL OR b.osnet_v1 IS NOT NULL)
          ORDER BY b.id
          ''',
          readsFrom: {_db.bodies, _db.media},
        )
        .get();

    final out = <_CandidateBodyData>[];
    for (final r in rows) {
      final id = r.read<int>('id');
      final chest = _unitFloat32(
        r.readNullable<Uint8List>('chest_embedding'),
        patchEmbeddingDim,
      );
      final buttocks = _unitFloat32(
        r.readNullable<Uint8List>('buttocks_embedding'),
        patchEmbeddingDim,
      );
      final osnet = _unitOsnet(r.readNullable<Uint8List>('osnet_v1'));
      if (chest == null && buttocks == null && osnet == null) continue;
      out.add(
        _CandidateBodyData(
          bodyId: id,
          mediaId: r.readNullable<int>('media_id'),
          frameNumber: r.readNullable<int>('frame_number'),
          cropPath: r.readNullable<String>('crop_path'),
          takenAt: r.readNullable<int>('taken_at'),
          isVideo: r.readNullable<String>('media_kind') == 'video',
          timestampMs: r.readNullable<int>('timestamp_ms'),
          chest: chest,
          buttocks: buttocks,
          osnet: osnet,
          morphology: _parseMorphology(r.readNullable<String>('morphology')),
          rejectedPids: rejectedByBody[id] ?? const {},
          distinctBodyIds: distinctByBody[id] ?? const {},
        ),
      );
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
    final ctx = await _loadContext();
    if (ctx.profiles.isEmpty) return 0;
    final candidates = await _loadUnassignedCandidates();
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

    return _db.transaction(() async {
      var linked = 0;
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
          'AND NOT ${bodyConflictWithPerson('bodies.id', '?1')}',
          variables: [
            Variable.withInt(m.personId),
            Variable.withReal(double.parse(m.score.toStringAsFixed(4))),
            Variable.withInt(m.bodyId),
          ],
          updates: {_db.bodies},
        );
        if (updated > 0) {
          linked += updated;
          await _db.customUpdate(
            'DELETE FROM review_body_links WHERE body_id = ?',
            variables: [Variable.withInt(m.bodyId)],
            updates: {_db.reviewBodyLinks},
          );
        }
      }
      return linked;
    });
  }

  /// Refreshes review-only exposed body suggestions (`method = 'exposed_body'`) for verified people.
  /// Never overwrites stronger face / weak-face / mark links already in `review_body_links`.
  Future<int> publishSuggestions({int maxPerPerson = 40}) async {
    await _db.customUpdate(
      "DELETE FROM review_body_links WHERE method = 'exposed_body'",
      updates: {_db.reviewBodyLinks},
    );
    final ctx = await _loadContext();
    if (ctx.profiles.isEmpty) return 0;
    final candidates = await _loadUnassignedCandidates();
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
          'AND NOT ${bodyConflictWithPerson('b.id', '?2')}',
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
    final ctx = await _loadContext(includePersonId: personId);
    final hasFingerprint = ctx.profiles.any((p) => p.pid == personId);
    if (!hasFingerprint) {
      return BodyCollectSnapshot(
        personId: personId,
        confirmedBodyCount: ctx.targetConfirmedBodies,
        hasBodyFingerprint: false,
        sameSession: const [],
        strongMatch: const [],
        possible: const [],
      );
    }
    final candidates = await _loadUnassignedCandidates();
    if (candidates.isEmpty) {
      return BodyCollectSnapshot(
        personId: personId,
        confirmedBodyCount: ctx.targetConfirmedBodies,
        hasBodyFingerprint: true,
        sameSession: const [],
        strongMatch: const [],
        possible: const [],
      );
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

    return BodyCollectSnapshot(
      personId: personId,
      confirmedBodyCount: ctx.targetConfirmedBodies,
      hasBodyFingerprint: true,
      sameSession: sameSession,
      strongMatch: strongMatch,
      possible: possible,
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
    var linked = 0;
    var rejected = 0;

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

    if (linked > 0 || rejected > 0) {
      await _db.putSetting(
        PeopleRepository.feedbackRevisionKey,
        DateTime.now().microsecondsSinceEpoch.toString(),
      );
      if (peopleRepo != null && linked > 0) {
        // Re-sync auto-organized folders if enabled for the affected person.
        await peopleRepo.autoOrganizer?.syncPersonGroup(personId);
      }
    }

    final snapshot = await scanForPerson(personId);
    return BodyCollectCommitResult(
      linkedCount: linked,
      rejectedCount: rejected,
      snapshot: snapshot,
    );
  }
}
