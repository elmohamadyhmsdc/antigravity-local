import 'dart:math' as math;
import 'dart:typed_data';

import 'package:drift/drift.dart';

import '../../data/api/dtos/embedding.dart';
import '../../data/db/app_database.dart';
import '../grouping/grouping_config.dart';
import '../grouping/grouping_inputs.dart' show activeEmbeddingModel;
import '../scan/drawn_faces.dart';
import 'identity_selection.dart';

class DoubtResult {
  const DoubtResult({this.people = 0, this.faces = 0});

  /// People who have at least one doubtful face.
  final int people;
  final int faces;
}

/// "Are you sure these are Sara?" - looks at every face already on a person, the ones the user named
/// included, and lists the ones that do not look like the rest. Pure phone work (no PC): it compares
/// each face with the person's own core, which is the average of the faces the user vouched for
/// (`face_confirmations`) when there are a few, else the medoid of the person's faces.
///
/// A mistake in a library this size cannot be found by hand, so the result is a list the quick review
/// asks about in bulk (`review_doubtful`), worst first, each with the other person it fits better when
/// there is one. Nothing is moved here: only the user's answer changes anything.
class DoubtAudit {
  DoubtAudit(this._db, {this.kind = 'person'});

  final AppDatabase _db;

  /// 'person' (ArcFace, 512-d) or 'character' (CCIP, 768-d).
  final String kind;

  bool get _character => kind == 'character';
  int get _dim => _character ? characterEmbeddingDim : embeddingDim;
  double get _minFacePx =>
      _character ? groupingMinCharacterFacePx : groupingMinFacePx;

  /// The similarity under which a face is out whatever the person's spread. Looser for real faces
  /// (profiles and lighting move a face a lot), tight for CCIP vectors (a drawing is its character).
  double get _floor => _character ? 0.70 : 0.35;

  /// A better home must score at least this against the other person's core.
  double get _suggestFloor => _character ? 0.82 : 0.45;

  Future<DoubtResult> run({
    int? anchorPersonId,
    bool anchorAll = false,
    bool rebuilding = false,
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() == true) return const DoubtResult();
    final people = await _db
        .customSelect(
          'SELECT id, avatar_face_id FROM persons WHERE kind = ? AND grouping_locked = 0 AND hidden = 0 ORDER BY id',
          variables: [Variable.withString(kind)],
          readsFrom: {_db.persons},
        )
        .get();

    final model = await activeEmbeddingModel(_db, kind);
    final flagged = <int, List<_Doubt>>{};
    final cores = <int, Float32List>{};
    final exemplars = <int, List<IdentityFace>>{};
    final coresV2 = <int, Float32List>{};
    final exemplarsV2 = <int, List<Float32List>>{};
    final coreModels = <int, String>{};
    final slice = Stopwatch()..start();
    for (final p in people) {
      if (isCancelled?.call() == true) return const DoubtResult();
      final pid = p.read<int>('id');
      final rows = await _db
          .customSelect(
            '''
            SELECT f.id, f.embedding, f.model_id, f.glint_embedding, f.glint_model_id,
                   f.quality_score, f.face_px, f.det_score, f.sharpness, f.yaw, f.pitch,
                   fc.face_id IS NOT NULL AS confirmed
            FROM faces f
            LEFT JOIN face_confirmations fc ON fc.face_id = f.id AND fc.person_id = f.person_id
            WHERE f.person_id = ? AND f.hidden = 0 AND (f.ownership IS NULL OR f.ownership != 'none') AND (?2 IS NULL OR f.model_id = ?2)
            ''',
            variables: [Variable.withInt(pid), Variable<String>(model)],
            readsFrom: {_db.faces, _db.faceConfirmations},
          )
          .get();
      final faces = <IdentityFace>[];
      final v2ById = <int, Float32List>{};
      final trusted = <int>{};
      final modelIds = <String>{};
      final doubts = <_Doubt>[];
      for (final r in rows) {
        final id = r.read<int>('id');
        final v = _vector(r.read<Uint8List>('embedding'));
        if (v == null) continue;
        final confirmed = r.read<bool>('confirmed');
        if (!_character && isDrawnFace(v)) {
          if (!confirmed) doubts.add(_Doubt(id, v, 0));
          continue;
        }
        // Missing/poor evidence is not an accusation of wrong identity.
        if (!r.read<double>('quality_score').isFinite ||
            r.read<double>('quality_score') < 0.45 ||
            r.read<double>('face_px') < _minFacePx ||
            r.read<double>('det_score') < 0.5 ||
            (!_character && r.read<double>('sharpness') <= 0)) {
          continue;
        }
        modelIds.add(r.read<String>('model_id'));
        if (confirmed) trusted.add(id);
        final v2 = _vectorV2(
          r.readNullable<Uint8List>('glint_embedding'),
          r.readNullable<String>('glint_model_id'),
        );
        if (v2 != null) v2ById[id] = v2;
        faces.add(
          IdentityFace(
            id: id,
            embedding: v,
            quality: r.read<double>('quality_score'),
            yaw: r.readNullable<double>('yaw'),
            pitch: r.readNullable<double>('pitch'),
          ),
        );
      }
      if ((pid == anchorPersonId || anchorAll) && trusted.isEmpty) {
        final cover = p.readNullable<int>('avatar_face_id');
        if (faces.any((f) => f.id == cover)) trusted.add(cover!);
      }
      final anchored =
          pid == anchorPersonId ||
          ((anchorAll || rebuilding) && trusted.isNotEmpty);
      if (faces.length >= (anchored ? 2 : 3) && modelIds.length == 1) {
        // Old imports can contain compatible-sized but unrelated model spaces.
        // Without a selected library model, do not invent comparisons across them.
        final selection = selectIdentity(
          faces,
          floor: _floor,
          maxTrim: 0.6,
          dedupe: false,
          medoidSample: 60,
          trusted: trusted,
          minToTrim: anchored
              ? 2
              : rebuilding || anchorAll
              ? 3
              : 5,
          minTrusted: anchored ? 1 : 3,
        );
        // Keep different confirmed views instead of reducing a person to one
        // average face. An unusual but supported profile is not a repair task.
        final refs = selectIdentity(
          trusted.isEmpty
              ? selection.kept
              : faces.where((f) => trusted.contains(f.id)).toList(),
          top: 24,
          minToTrim: 1000000,
          dedupe: true,
        ).kept;
        exemplars[pid] = refs;
        final refsV2 = <Float32List>[
          for (final r in refs)
            if (v2ById.containsKey(r.id)) v2ById[r.id]!,
        ];
        final coreV2 = refsV2.isNotEmpty ? _coreV2(refs, v2ById) : null;
        if (coreV2 != null) {
          coresV2[pid] = coreV2;
          exemplarsV2[pid] = refsV2;
        }
        final outliers = selection.outliers.toSet();
        for (final f in faces) {
          final fV2 = v2ById[f.id];
          if (outliers.contains(f.id)) {
            final score = selection.similarity[f.id];
            if (score == null) continue;
            final nearest1 = refs.fold<double>(
              -1,
              (s, ref) => math.max(s, _cosine(f.embedding, ref.embedding)),
            );
            double? nearest2;
            double? coreSim2;
            if (fV2 != null && refsV2.isNotEmpty && coreV2 != null) {
              nearest2 = refsV2.fold<double>(
                -1,
                (s, ref2) => math.max(s, _cosine(fV2, ref2)),
              );
              coreSim2 = _cosine(fV2, coreV2);
            }
            final nearest = _dualSim(nearest1, nearest2);
            final effectiveScore = _dualSim(score, coreSim2);
            if (nearest >= (_character ? 0.82 : 0.45)) continue;
            doubts.add(
              _Doubt(
                f.id,
                f.embedding,
                math.max(effectiveScore, nearest),
                embeddingV2: fV2,
              ),
            );
          } else if (!_character &&
              !trusted.contains(f.id) &&
              fV2 != null &&
              coreV2 != null &&
              refsV2.length >= 3) {
            // GlintR100 veto: catch clear look-alike intruders even when v1 was fooled.
            final s2Core = _cosine(fV2, coreV2);
            final s2Nearest = refsV2.fold<double>(
              -1,
              (s, ref2) => math.max(s, _cosine(fV2, ref2)),
            );
            if (s2Core < 0.25 && s2Nearest < 0.30) {
              doubts.add(
                _Doubt(
                  f.id,
                  f.embedding,
                  math.max(s2Core, s2Nearest),
                  embeddingV2: fV2,
                ),
              );
            }
          }
        }
        cores[pid] = _core(refs);
        coreModels[pid] = modelIds.single;
      }
      if (doubts.isNotEmpty) flagged[pid] = doubts;
      // a big library is a lot of arithmetic: never hold the screen (or the Pause button) for long
      if (slice.elapsedMilliseconds > 12) {
        await Future<void>.delayed(Duration.zero);
        slice
          ..reset()
          ..start();
      }
    }

    // Where a doubtful face fits better: the other person whose core it is closest to.
    for (final entry in flagged.entries) {
      if (isCancelled?.call() == true) return const DoubtResult();
      for (final d in entry.value) {
        final v = d.embedding;
        final v2 = d.embeddingV2;
        if (!_character && isDrawnFace(v)) continue;
        int? best;
        var bestScore = -1.0, runnerUp = -1.0;
        // Coarse identity retrieval first. Do not run 24 exemplar comparisons
        // against every person for every face in a large repair backlog.
        final candidates = [
          for (final c in cores.entries)
            if (c.key != entry.key &&
                coreModels[c.key] == coreModels[entry.key])
              (
                c.key,
                _cosine(v, c.value),
                v2 != null && coresV2[c.key] != null
                    ? _cosine(v2, coresV2[c.key]!)
                    : null,
              ),
        ]..sort((a, b) {
            final sa = a.$3 != null ? math.max(a.$2, a.$3!) : a.$2;
            final sb = b.$3 != null ? math.max(b.$2, b.$3!) : b.$2;
            return sb.compareTo(sa);
          });
        for (final candidate in candidates.take(8)) {
          final pid = candidate.$1;
          final refs = exemplars[pid]!;
          final scores = [for (final f in refs) _cosine(v, f.embedding)]
            ..sort((a, b) => b.compareTo(a));
          final top = scores.take(3).toList();
          final s1 =
              0.5 * candidate.$2 +
              0.5 * top.reduce((a, b) => a + b) / top.length;
          double? s2;
          final c2 = candidate.$3;
          final refs2 = exemplarsV2[pid];
          if (v2 != null && c2 != null && refs2 != null && refs2.isNotEmpty) {
            final scores2 = [for (final r2 in refs2) _cosine(v2, r2)]
              ..sort((a, b) => b.compareTo(a));
            final top2 = scores2.take(3).toList();
            s2 = 0.5 * c2 + 0.5 * top2.reduce((a, b) => a + b) / top2.length;
          }
          final s = _dualSim(s1, s2);
          if (s > bestScore) {
            runnerUp = bestScore;
            bestScore = s;
            best = pid;
          } else if (s > runnerUp) {
            runnerUp = s;
          }
        }
        if (slice.elapsedMilliseconds > 12) {
          await Future<void>.delayed(Duration.zero);
          slice
            ..reset()
            ..start();
        }
        if (best != null &&
            bestScore >= _suggestFloor &&
            bestScore > d.score + 0.10 &&
            bestScore > runnerUp + 0.10) {
          d.suggested = best;
          d.suggestedScore = bestScore;
        }
      }
    }

    if (isCancelled?.call() == true) return const DoubtResult();
    var count = 0;
    await _db.transaction(() async {
      await _db.customUpdate(
        'DELETE FROM review_doubtful WHERE person_id IN (SELECT id FROM persons WHERE kind = ?)',
        variables: [Variable.withString(kind)],
        updates: {_db.reviewDoubtful},
      );
      for (final e in flagged.entries) {
        for (final d in e.value) {
          // Audit calculation yields to the UI. Recheck the exact face and
          // assignment so a correction/rescan during it cannot revive an error.
          final inserted = await _db.customUpdate(
            '''
            INSERT OR REPLACE INTO review_doubtful
              (face_id, person_id, score, suggested_person_id, suggested_score)
            SELECT f.id, f.person_id, ?, ?, ? FROM faces f JOIN persons p ON p.id = f.person_id
            WHERE f.id = ? AND f.person_id = ? AND f.embedding = ?
              AND f.hidden = 0 AND p.grouping_locked = 0
              AND (f.ownership IS NULL OR f.ownership != 'none')
              AND NOT EXISTS (SELECT 1 FROM face_confirmations c WHERE c.face_id = f.id AND c.person_id = f.person_id)
          ''',
            variables: [
              Variable.withReal(d.score),
              Variable<int>(d.suggested),
              Variable<double>(d.suggestedScore),
              Variable.withInt(d.faceId),
              Variable.withInt(e.key),
              Variable<Uint8List>(embeddingToBlob(d.embedding)),
            ],
            updates: {_db.reviewDoubtful},
          );
          count += inserted;
        }
      }
    });
    return DoubtResult(people: flagged.length, faces: count);
  }

  Float32List? _vector(Uint8List blob) {
    try {
      final v = vectorFromBlob(blob);
      if (v.length != _dim) return null;
      for (final x in v) {
        if (!x.isFinite) return null;
      }
      var norm = 0.0;
      for (final x in v) {
        norm += x * x;
      }
      return norm > 1e-12 && norm.isFinite ? v : null;
    } on FormatException {
      return null;
    }
  }

  Float32List? _vectorV2(Uint8List? blob, String? modelId) {
    if (_character || blob == null) return null;
    if (modelId != null && modelId != 'glintr100@1') return null;
    return _vector(blob);
  }

  static double _dualSim(double s1, double? s2) {
    if (s2 == null) return s1;
    final low = math.min(s1, s2);
    if (low < 0.25) return low;
    return 0.45 * s1 + 0.55 * s2;
  }

  static Float32List? _coreV2(
    List<IdentityFace> refs,
    Map<int, Float32List> v2ById,
  ) {
    Float32List? sum;
    for (final f in refs) {
      final v2 = v2ById[f.id];
      if (v2 == null) continue;
      sum ??= Float32List(v2.length);
      var norm = 0.0;
      for (final x in v2) {
        norm += x * x;
      }
      final inv = norm > 0 ? 1.0 / math.sqrt(norm) : 0.0;
      for (var i = 0; i < sum.length; i++) {
        sum[i] += v2[i] * inv * f.quality;
      }
    }
    return sum;
  }

  static Float32List _core(List<IdentityFace> faces) {
    final sum = Float32List(faces.first.embedding.length);
    for (final f in faces) {
      var norm = 0.0;
      for (final x in f.embedding) {
        norm += x * x;
      }
      final inv = norm > 0 ? 1.0 / math.sqrt(norm) : 0.0;
      for (var i = 0; i < sum.length; i++) {
        sum[i] += f.embedding[i] * inv * f.quality;
      }
    }
    return sum;
  }

  static double _cosine(Float32List a, Float32List b) {
    var dot = 0.0, na = 0.0, nb = 0.0;
    for (var i = 0; i < a.length; i++) {
      dot += a[i] * b[i];
      na += a[i] * a[i];
      nb += b[i] * b[i];
    }
    return na > 0 && nb > 0 ? dot / math.sqrt(na * nb) : 0.0;
  }
}

class _Doubt {
  _Doubt(this.faceId, this.embedding, this.score, {this.embeddingV2});

  final int faceId;
  final Float32List embedding;
  final Float32List? embeddingV2;
  final double score;
  int? suggested;
  double? suggestedScore;
}
