import 'dart:math' as math;
import 'dart:typed_data';

import 'package:drift/drift.dart';

import '../../data/api/dtos/embedding.dart';
import '../../data/api/dtos/grouping.dart';
import '../../data/db/app_database.dart';
import '../../data/repositories/app_settings.dart' show SettingKeys;
import '../../data/repositories/face_refresh.dart';
import '../identity/identity_selection.dart';
import '../scan/clean_rescan_service.dart';
import '../scan/drawn_faces.dart';
import 'grouping_config.dart';
import 'identity_constraints.dart';

/// One face as the grouping maths sees it.
class FaceVector {
  const FaceVector(this.embedding, this.quality);

  final Float32List embedding;
  final double quality;
}

typedef FaceRepairCandidate = ({
  GroupingFace face,
  int sourceId,
  int targetId,
  String modelId,
  Uint8List embedding,
});

Float32List _normalized(Float32List v) {
  var sum = 0.0;
  for (final x in v) {
    sum += x * x;
  }
  final out = Float32List(v.length);
  if (sum <= 0) return out;
  final inv = 1.0 / math.sqrt(sum);
  for (var i = 0; i < v.length; i++) {
    out[i] = v[i] * inv;
  }
  return out;
}

/// `person_linking.build_person_models` for one person: `proto` is the unit-length mean of ALL the
/// faces weighted by clip(quality, 0.05, 1)^2, `members` the best-quality faces (unit vectors,
/// at most [cap]) and `count` how many faces the person has.
GroupingModel buildPersonModel(
  int personId,
  List<FaceVector> faces, {
  int cap = groupingMemberCap,
  Set<int> trusted = const {},
}) {
  assert(faces.isNotEmpty);
  final unit = [for (final f in faces) _normalized(f.embedding)];
  final q = [for (final f in faces) f.quality.clamp(0.05, 1.0).toDouble()];
  final dim = unit.first.length; // 512 for people, 768 for characters
  final sum = Float64List(dim);
  for (var i = 0; i < unit.length; i++) {
    final w = q[i] * q[i] * (trusted.contains(i) ? 2 : 1);
    final e = unit[i];
    for (var d = 0; d < dim; d++) {
      sum[d] += e[d] * w;
    }
  }
  final proto = _normalized(Float32List.fromList(sum));
  final order = List<int>.generate(faces.length, (i) => i)
    ..sort((a, b) {
      final trustedA = trusted.contains(a);
      final trustedB = trusted.contains(b);
      if (trustedA != trustedB) return trustedA ? -1 : 1;
      final byQuality = q[b].compareTo(q[a]);
      return byQuality != 0 ? byQuality : a.compareTo(b); // best first, stable
    });
  return GroupingModel(
    pid: personId,
    proto: proto,
    members: [for (final i in order.take(cap)) unit[i]],
    count: faces.length,
  );
}

/// The model the phone sends for a person: [buildPersonModel] over the faces that really are them, with
/// the members chosen to cover how they look instead of being the N sharpest.
///
/// - Outliers (a stranger grouped in by mistake, a ruined crop) are left out, so one wrong face cannot
///   drag the prototype toward someone else and then attract more wrong faces. Gentle on purpose
///   (`floor` 0.30, at most 40% trimmed, never under 6 faces): a profile of the right person must stay.
/// - When there are more faces than [cap], half of the members are the best quality and the other half
///   are picked farthest-first in embedding space, so profiles, tilts and lighting changes stay
///   represented (the match score uses the most similar members). The best-quality half comes first: the
///   PC reads only the first 50 for duplicate-person scoring.
/// With few clean faces this is exactly [buildPersonModel].
GroupingModel robustPersonModel(
  int personId,
  List<FaceVector> faces, {
  int cap = groupingMemberCap,
  Set<int> trusted = const {},
  double trimFloor = 0.30,
}) {
  final selection = selectIdentity(
    [
      for (var i = 0; i < faces.length; i++)
        IdentityFace(
          id: i,
          embedding: faces[i].embedding,
          quality: faces[i].quality,
        ),
    ],
    floor: trimFloor,
    minToTrim: 6,
    dedupe: false,
    trusted: trusted,
    medoidSample:
        40, // this runs on every grouping round for every person: keep it cheap
  );
  final keptIds = {for (final f in selection.kept) f.id};
  final keptIndices = [
    for (var i = 0; i < faces.length; i++)
      if (keptIds.contains(i)) i,
  ];
  final clean = [for (final i in keptIndices) faces[i]];
  if (clean.isEmpty) return buildPersonModel(personId, faces, cap: cap);
  final trustedKept = {
    for (var i = 0; i < keptIndices.length; i++)
      if (trusted.contains(keptIndices[i])) i,
  };
  final base = buildPersonModel(
    personId,
    clean,
    cap: cap,
    trusted: trustedKept,
  );
  if (clean.length <= cap) return base;

  final unit = [for (final f in clean) _normalized(f.embedding)];
  final byQuality = List<int>.generate(clean.length, (i) => i)
    ..sort((a, b) {
      final trustedA = trustedKept.contains(a);
      final trustedB = trustedKept.contains(b);
      if (trustedA != trustedB) return trustedA ? -1 : 1;
      final c = clean[b].quality.compareTo(clean[a].quality);
      return c != 0 ? c : a.compareTo(b);
    });
  final chosen = byQuality.take(cap ~/ 2).toList();
  // the farthest-first search costs candidates x members x dimensions: a person with thousands of faces
  // (a long video) is searched among an evenly spaced 600 of them
  final candidates = clean.length <= 600
      ? List<int>.generate(clean.length, (i) => i)
      : [for (var i = 0; i < 600; i++) i * clean.length ~/ 600];
  // farthest-first: the face least like anything chosen so far
  final nearest = List<double>.filled(clean.length, double.negativeInfinity);
  void touch(int added) {
    for (final i in candidates) {
      var dot = 0.0;
      for (var d = 0; d < unit[i].length; d++) {
        dot += unit[i][d] * unit[added][d];
      }
      if (dot > nearest[i]) nearest[i] = dot;
    }
  }

  for (final c in chosen) {
    touch(c);
  }
  final taken = chosen.toSet();
  while (chosen.length < cap) {
    var pick = -1;
    var lowest = double.infinity;
    for (final i in candidates) {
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
  return GroupingModel(
    pid: base.pid,
    proto: base.proto,
    members: [for (final i in chosen) unit[i]],
    count: base.count,
  );
}

/// The embedding model the library's [kind] faces must come from, or null when none is recorded yet.
/// Faces of another model have the same shape but live in another space: comparing them with this
/// library's faces is meaningless, so grouping and the audit leave them out (the scan itself pauses on a
/// model change; a backup or a sidecar can still bring such faces in).
Future<String?> activeEmbeddingModel(AppDatabase db, String kind) async {
  if (kind == 'character') return characterEmbeddingModelId;
  final saved = await db.setting(SettingKeys.modelId);
  return saved == null || saved.isEmpty ? null : saved;
}

/// "Same photo / frame" key: faces sharing it cannot be one person (person_linking's one-person-
/// per-frame rule). Null = no constraint.
String? frameKeyOf(int? mediaId, int? frameNumber) =>
    mediaId == null ? null : '$mediaId:${frameNumber ?? ''}';

const _derivedLinks = [
  'appearance',
  'weak_face',
  'event_outfit',
  'face_body',
  'body_session',
];

/// Event-context window (matches person_linking.GroupingParams.event_window_ms): identified bodies
/// further than this from every faceless body are not sent.
const eventWindowMs = 6 * 3600 * 1000;

/// Reads the library out of the database in the shapes the PC's grouping function takes.
class GroupingInputs {
  GroupingInputs(this._db, {this.kind = 'person'});

  final AppDatabase _db;

  /// 'person' (buffalo_l, 512-d) or 'character' (CCIP, 768-d): only that kind's rows are read.
  final String kind;

  int get _dim => kind == 'character' ? characterEmbeddingDim : embeddingDim;

  double get _minPx =>
      kind == 'character' ? groupingMinCharacterFacePx : groupingMinFacePx;

  /// A stored vector the PC will accept: right length, finite numbers. One damaged row would
  /// otherwise make the PC refuse the whole request (400) on every run, so it is left out instead.
  Float32List? _vector(Uint8List blob) {
    try {
      final v = vectorFromBlob(blob);
      if (v.length != _dim) return null;
      for (final x in v) {
        if (!x.isFinite) return null;
      }
      // Keep legacy artwork out of People models, matches and repair evidence.
      if (kind == 'person' && isDrawnFace(v)) return null;
      return v;
    } on FormatException {
      return null;
    }
  }

  Float32List? _vectorV2(Uint8List? blob, String? modelId) {
    if (kind != 'person' || blob == null) return null;
    if (modelId != null && modelId != 'glintr100@1') return null;
    try {
      final v = vectorFromBlob(blob);
      if (v.length != embeddingDim) return null;
      var normSq = 0.0;
      for (final x in v) {
        if (!x.isFinite) return null;
        normSq += x * x;
      }
      return normSq > 1e-12 ? _normalized(v) : null;
    } on FormatException {
      return null;
    }
  }

  Future<List<GroupingModel>> models({
    int cap = groupingMemberCap,
    Set<int>? onlyPeople,
    bool binaryF16 = false,
  }) async {
    final seeds = await CleanRescanService.loadSeeds(_db, kind: kind);
    final rows = await _db
        .customSelect(
          "SELECT DISTINCT f.person_id, CASE WHEN TRIM(COALESCE(p.name, '')) != '' THEN 1 ELSE 0 END AS is_named "
          'FROM faces f JOIN persons p ON p.id = f.person_id '
          'WHERE f.person_id IS NOT NULL AND p.grouping_locked = 0 AND p.kind = ? '
          'ORDER BY f.person_id',
          variables: [Variable.withString(kind)],
          readsFrom: {_db.faces, _db.persons},
        )
        .get();
    final namedById = <int, bool>{
      for (final row in rows)
        row.read<int>('person_id'): row.read<int>('is_named') != 0,
    };
    final peopleSet = <int>{
      for (final row in rows)
        if (onlyPeople == null ||
            onlyPeople.contains(row.read<int>('person_id')))
          row.read<int>('person_id'),
    };
    if (seeds.isNotEmpty) {
      final seedRows = await _db
          .customSelect(
            "SELECT id, CASE WHEN TRIM(COALESCE(name, '')) != '' THEN 1 ELSE 0 END AS is_named "
            'FROM persons WHERE grouping_locked = 0 AND kind = ?',
            variables: [Variable.withString(kind)],
            readsFrom: {_db.persons},
          )
          .get();
      for (final r in seedRows) {
        final pid = r.read<int>('id');
        if (!seeds.containsKey(pid)) continue;
        if (onlyPeople != null && !onlyPeople.contains(pid)) continue;
        peopleSet.add(pid);
        namedById[pid] = r.read<int>('is_named') != 0;
      }
    }
    final people = peopleSet.toList()..sort();
    final fpRows = await _db
        .customSelect(
          "SELECT key FROM settings WHERE key LIKE 'identity_fingerprint.%' AND value != ''",
          readsFrom: {_db.settings},
        )
        .get();
    final fingerprintedIds = <int>{
      for (final r in fpRows)
        if (int.tryParse(
              r.read<String>('key').substring('identity_fingerprint.'.length),
            )
            case final int id)
          id,
    };
    cap = effectiveMemberCap(people.length, cap: cap, binaryF16: binaryF16);
    final libraryModel = await activeEmbeddingModel(_db, kind);
    final out = <GroupingModel>[];
    final slice = Stopwatch()..start();
    for (final pid in people) {
      final seed = seeds[pid];
      final rows = await _db
          .customSelect(
            "SELECT id, quality_score, embedding, glint_embedding, glint_model_id, EXISTS (SELECT 1 FROM face_confirmations c "
            "WHERE c.face_id = faces.id AND c.person_id = faces.person_id) AS confirmed, "
            "(SELECT value FROM settings WHERE key = '${FaceRefresh.evidencePrefix}' || faces.id) AS face_refresh "
            "FROM faces WHERE person_id = ? AND face_px >= ? AND hidden = 0 AND (ownership IS NULL OR ownership != 'none') AND (?3 IS NULL OR model_id = ?3) AND NOT EXISTS (SELECT 1 FROM review_doubtful d WHERE d.face_id = faces.id AND d.person_id = faces.person_id)",
            variables: [
              Variable.withInt(pid),
              Variable.withReal(_minPx),
              Variable<String>(libraryModel),
            ],
            readsFrom: {
              _db.faces,
              _db.settings,
              _db.faceConfirmations,
              _db.reviewDoubtful,
            },
          )
          .get();
      // A person whose faces did not change keeps the model of the last round: grouping runs every
      // 100 new faces, and only a few people change between two runs.
      var idSum = 0, maxId = 0, revisions = 0, v2Count = 0;
      final confirmed = <int>[];
      for (final r in rows) {
        final id = r.read<int>('id');
        idSum += id;
        if (r.read<bool>('confirmed')) confirmed.add(id);
        if (r.readNullable<Uint8List>('glint_embedding') != null) v2Count++;
        if (id > maxId) maxId = id;
        revisions +=
            int.tryParse(r.readNullable<String>('face_refresh') ?? '') ?? 0;
      }
      final isVerified =
          fingerprintedIds.contains(pid) ||
          (kind == 'person' &&
              ((namedById[pid] ?? false) ||
                  confirmed.length >= 3 ||
                  seed != null));
      final seedSig = seed == null
          ? '0'
          : '1:${seed.count}:${seed.members.length}:${seed.membersV2?.length ?? 0}';
      final signature =
          '$cap:${rows.length}:$idSum:$maxId:$revisions:$v2Count:$isVerified:$seedSig:${Object.hashAllUnordered(confirmed)}';
      final cached = _modelCache[pid];
      if (cached != null && cached.$1 == signature) {
        out.add(cached.$2);
        continue;
      }
      final faces = <FaceVector>[];
      final trusted = <int>{};
      final facesV2 = <FaceVector>[];
      final trustedV2 = <int>{};
      for (final r in rows) {
        final v = _vector(r.read<Uint8List>('embedding'));
        final quality = r.read<double>('quality_score');
        if (v != null && quality.isFinite) {
          final isConfirmed = r.read<bool>('confirmed');
          if (isConfirmed) trusted.add(faces.length);
          faces.add(FaceVector(v, quality));
          final v2 = _vectorV2(
            r.readNullable<Uint8List>('glint_embedding'),
            r.readNullable<String>('glint_model_id'),
          );
          if (v2 != null) {
            if (isConfirmed) trustedV2.add(facesV2.length);
            facesV2.add(FaceVector(v2, quality));
          }
        }
      }
      if (faces.isEmpty) {
        if (seed == null || seed.proto.length != _dim) continue;
        final seedModel = GroupingModel(
          pid: pid,
          proto: seed.proto,
          members: seed.members.take(cap).toList(),
          count: seed.count,
          protoV2: kind == 'person' ? seed.protoV2 : null,
          membersV2: kind == 'person'
              ? seed.membersV2?.take(cap).toList()
              : null,
          verified: isVerified,
        );
        _modelCache[pid] = (signature, seedModel);
        out.add(seedModel);
        continue;
      }
      if (seed != null && faces.length < 5 && seed.proto.length == _dim) {
        for (final m in seed.members) {
          if (m.length == _dim) faces.add(FaceVector(m, 0.85));
        }
        if (kind == 'person' && seed.membersV2 != null) {
          for (final m in seed.membersV2!) {
            if (m.length == embeddingDim) facesV2.add(FaceVector(m, 0.85));
          }
        }
      }
      final trimFloor = isVerified ? 0.22 : 0.30;
      final v1Model = robustPersonModel(
        pid,
        faces,
        cap: cap,
        trusted: trusted,
        trimFloor: trimFloor,
      );
      final v2Model = facesV2.isNotEmpty
          ? robustPersonModel(
              pid,
              facesV2,
              cap: cap,
              trusted: trustedV2,
              trimFloor: trimFloor,
            )
          : null;
      final model = GroupingModel(
        pid: v1Model.pid,
        proto: v1Model.proto,
        members: v1Model.members,
        count: v1Model.count,
        protoV2: v2Model?.proto,
        membersV2: v2Model?.members,
        verified: isVerified,
      );
      _modelCache[pid] = (signature, model);
      out.add(model);
      // never hold the screen for more than a frame or two: the scan, Pause and every other screen
      // share this thread
      if (slice.elapsedMilliseconds > 12) {
        await Future<void>.delayed(Duration.zero);
        slice
          ..reset()
          ..start();
      }
    }
    if (onlyPeople == null) {
      final live = {for (final m in out) m.pid};
      _modelCache.removeWhere((pid, _) => !live.contains(pid));
    }
    return out;
  }

  /// person id -> (signature of the faces it was built from, the model).
  final _modelCache = <int, (String, GroupingModel)>{};

  void clearModelCache() => _modelCache.clear();

  /// Only the audit's clear alternatives are checked on the PC. Page the
  /// embeddings so an existing library can be repaired without a huge upload.
  Stream<List<FaceRepairCandidate>> repairCandidates() async* {
    const pageSize = 256;
    final model = await activeEmbeddingModel(_db, kind);
    var after = 0;
    while (true) {
      final rows = await _db
          .customSelect(
            '''
        SELECT f.id, f.model_id, f.embedding, f.glint_embedding, f.glint_model_id, f.quality_score, f.media_id, f.frame_number,
               d.person_id, d.suggested_person_id
        FROM review_doubtful d JOIN faces f ON f.id = d.face_id AND f.person_id = d.person_id
        WHERE f.id > ?1 AND f.kind = ?2 AND (?3 IS NULL OR f.model_id = ?3)
          AND d.suggested_person_id IS NOT NULL AND f.review_dismissed = 0
        ORDER BY f.id LIMIT $pageSize
        ''',
            variables: [
              Variable.withInt(after),
              Variable.withString(kind),
              Variable<String>(model),
            ],
          )
          .get();
      if (rows.isEmpty) return;
      after = rows.last.read<int>('id');
      final candidates = <FaceRepairCandidate>[];
      for (final row in rows) {
        final blob = row.read<Uint8List>('embedding');
        final vector = _vector(blob);
        final quality = row.read<double>('quality_score');
        if (vector == null || !quality.isFinite) continue;
        final v2 = _vectorV2(
          row.readNullable<Uint8List>('glint_embedding'),
          row.readNullable<String>('glint_model_id'),
        );
        candidates.add((
          face: GroupingFace(
            id: row.read<int>('id'),
            embedding: vector,
            embeddingV2: v2,
            quality: quality,
            frameKey: frameKeyOf(
              row.readNullable<int>('media_id'),
              row.readNullable<int>('frame_number'),
            ),
          ),
          sourceId: row.read<int>('person_id'),
          targetId: row.read<int>('suggested_person_id'),
          modelId: row.read<String>('model_id'),
          embedding: blob,
        ));
      }
      if (candidates.isNotEmpty) yield candidates;
    }
  }

  /// Faces that belong to nobody, with the people they were told they are NOT.
  Future<List<GroupingFace>> pending() async {
    final rejected = <int, List<int>>{};
    for (final r
        in await _db
            .customSelect(
              'SELECT fr.face_id, fr.person_id FROM face_rejections fr JOIN faces f ON f.id = fr.face_id WHERE f.person_id IS NULL AND f.kind = ?',
              variables: [Variable.withString(kind)],
              readsFrom: {_db.faceRejections, _db.faces},
            )
            .get()) {
      rejected
          .putIfAbsent(r.read<int>('face_id'), () => [])
          .add(r.read<int>('person_id'));
    }
    final rows = await _db
        .customSelect(
          "SELECT id, embedding, glint_embedding, glint_model_id, quality_score, media_id, frame_number FROM faces WHERE person_id IS NULL AND (ownership IS NULL OR ownership != 'none') AND hidden = 0 AND kind = ? AND face_px >= ? AND (?3 IS NULL OR model_id = ?3) ORDER BY id",
          variables: [
            Variable.withString(kind),
            Variable.withReal(_minPx),
            Variable<String>(await activeEmbeddingModel(_db, kind)),
          ],
          readsFrom: {_db.faces},
        )
        .get();
    final out = <GroupingFace>[];
    final slice = Stopwatch()..start();
    for (final r in rows) {
      if (slice.elapsedMilliseconds > 12) {
        await Future<void>.delayed(Duration.zero);
        slice
          ..reset()
          ..start();
      }
      final v = _vector(r.read<Uint8List>('embedding'));
      final quality = r.read<double>('quality_score');
      if (v == null || !quality.isFinite) continue;
      final v2 = _vectorV2(
        r.readNullable<Uint8List>('glint_embedding'),
        r.readNullable<String>('glint_model_id'),
      );
      out.add(
        GroupingFace(
          id: r.read<int>('id'),
          embedding: v,
          embeddingV2: v2,
          quality: quality,
          frameKey: frameKeyOf(
            r.readNullable<int>('media_id'),
            r.readNullable<int>('frame_number'),
          ),
          rejectedPersonIds: rejected[r.read<int>('id')] ?? const [],
        ),
      );
    }
    return out;
  }

  Future<List<int>> dismissedFaceIds() async => [
    for (final r
        in await _db
            .customSelect(
              'SELECT id FROM faces WHERE person_id IS NULL AND review_dismissed = 1 AND kind = ? ORDER BY id',
              variables: [Variable.withString(kind)],
              readsFrom: {_db.faces},
            )
            .get())
      r.read<int>('id'),
  ];

  /// People the user said are different, plus people who appear in the same photo / video frame:
  /// one person cannot be twice in a frame, so such a pair is never "possibly the same person"
  /// (and, for the PC, never a pair of twins to fold together).
  Future<List<(int, int)>> distinctPairs() async => [
    for (final r
        in await _db
            .customSelect(
              '''
              SELECT d.person_a AS a, d.person_b AS b
              FROM person_distinct d JOIN persons p ON p.id = d.person_a WHERE p.kind = ?1
              UNION
              SELECT x.pid, y.pid
              FROM (SELECT media_id AS m, COALESCE(frame_number, -1) AS fr, person_id AS pid
                    FROM faces WHERE person_id IS NOT NULL AND kind = ?1 AND media_id IS NOT NULL
                    GROUP BY media_id, COALESCE(frame_number, -1), person_id) x
              JOIN (SELECT media_id AS m, COALESCE(frame_number, -1) AS fr, person_id AS pid
                    FROM faces WHERE person_id IS NOT NULL AND kind = ?1 AND media_id IS NOT NULL
                    GROUP BY media_id, COALESCE(frame_number, -1), person_id) y
                ON y.m = x.m AND y.fr = x.fr AND y.pid > x.pid
              ORDER BY 1, 2
              ''',
              variables: [Variable.withString(kind)],
              readsFrom: {_db.personDistinct, _db.persons, _db.faces},
            )
            .get())
      (r.read<int>('a'), r.read<int>('b')),
  ];

  /// Bodies the PC needs to link faceless ones by outfit / weak face. Only photos that hold at
  /// least one faceless body with something to go on are sent (an identified body matters only as
  /// an anchor for faceless bodies of its own photo), which keeps the payload small.
  ///
  /// `dropDerived`: round 2 re-derives the outfit / weak-face links, so those are not anchors; the
  /// review round sends every current link, exactly like the PC's review_state.
  Future<List<GroupingBody>> bodies({required bool dropDerived}) async {
    final rejected = <int, List<int>>{};
    for (final r
        in await _db
            .customSelect(
              'SELECT r.body_id, r.person_id FROM body_rejections r JOIN bodies b ON b.id = r.body_id WHERE b.kind = ?',
              variables: [Variable.withString(kind)],
              readsFrom: {_db.bodyRejections, _db.bodies},
            )
            .get()) {
      rejected
          .putIfAbsent(r.read<int>('body_id'), () => [])
          .add(r.read<int>('person_id'));
    }
    final rows = await _db
        .customSelect(
          '''
          SELECT b.id, b.media_id, b.frame_number, b.appearance, b.weak_face_embedding, b.weak_face_quality, b.score,
                 CASE WHEN b.link_method = 'manual' OR (b.face_id IS NULL AND (b.person_id IS NULL OR ?2))
                      OR (bf.person_id IS NOT NULL
                        AND (TRIM(COALESCE(p.name, '')) != '' OR EXISTS (
                          SELECT 1 FROM face_confirmations c WHERE c.face_id = bf.id AND c.person_id = bf.person_id))
                        AND NOT EXISTS (
                          SELECT 1 FROM review_doubtful d WHERE d.face_id = bf.id AND d.person_id = bf.person_id))
                      THEN b.osnet_v1 END AS osnet_v1,
                 b.face_id, b.link_method, ${bodyOwner('b', 'bf')} AS owner_id, m.taken_at AS taken_at
          FROM bodies b LEFT JOIN faces bf ON bf.id = b.face_id LEFT JOIN media m ON m.id = b.media_id
          LEFT JOIN persons p ON p.id = bf.person_id
          WHERE b.kind = ?1 AND (b.ownership IS NULL OR b.ownership != 'none') AND b.hidden = 0
          ORDER BY b.id
          ''',
          variables: [
            Variable.withString(kind),
            Variable.withBool(dropDerived),
          ],
          readsFrom: {
            _db.bodies,
            _db.faces,
            _db.media,
            _db.bodyRejections,
            _db.reviewDoubtful,
            _db.persons,
            _db.faceConfirmations,
          },
        )
        .get();

    final all = <GroupingBody>[];
    var hasLooseReid = false;
    final looseWithEvidenceMedia = <int?>{};
    final looseTimes =
        <int>[]; // taken_at of faceless bodies with an outfit (event context)
    for (final r in rows) {
      final hasFace = r.readNullable<int>('face_id') != null;
      final method = r.readNullable<String>('link_method');
      var anchor = r.readNullable<int>('owner_id');
      if (anchor == null && hasFace) continue;
      if (!hasFace && dropDerived && _derivedLinks.contains(method)) {
        anchor = null;
      }
      final appearance = r.readNullable<Uint8List>('appearance');
      final weak = r.readNullable<Uint8List>('weak_face_embedding');
      final reid = r.readNullable<Uint8List>('osnet_v1');
      final weakQuality = r.readNullable<double>('weak_face_quality');
      final score = r.read<double>('score');
      final body = GroupingBody(
        id: r.read<int>('id'),
        mediaId: r.readNullable<int>('media_id'),
        frameNumber: r.readNullable<int>('frame_number'),
        anchorPersonId: anchor,
        appearance: appearance == null ? null : _appearance(appearance),
        weakFaceEmbedding: weak == null ? null : _vector(weak),
        osnetV1: kind == 'person' && reid?.length == 512 ? reid : null,
        weakFaceQuality:
            weak != null && weakQuality != null && weakQuality.isFinite
            ? weakQuality.clamp(0.0, 1.0).toDouble()
            : null,
        detectionScore: score.isFinite
            ? score.clamp(0.0, 1.0).toDouble()
            : null,
        rejectedPersonIds: rejected[r.read<int>('id')] ?? const [],
        takenAt: r.readNullable<int>('taken_at'),
      );
      all.add(body);
      if (anchor == null && body.osnetV1 != null) hasLooseReid = true;
      if (anchor == null &&
          (body.appearance != null ||
              body.weakFaceEmbedding != null ||
              body.osnetV1 != null)) {
        looseWithEvidenceMedia.add(body.mediaId);
        final t = body.takenAt;
        if (t != null && body.appearance != null) looseTimes.add(t);
      }
    }
    looseTimes.sort();
    return [
      for (final b in all)
        if ((looseWithEvidenceMedia.contains(b.mediaId) &&
                (b.anchorPersonId != null ||
                    b.appearance != null ||
                    b.weakFaceEmbedding != null ||
                    b.osnetV1 != null)) ||
            (hasLooseReid && b.anchorPersonId != null && b.osnetV1 != null) ||
            _anchorForEvent(b, looseTimes))
          b,
    ];
  }

  /// An identified body whose outfit and time could explain a faceless body of another photo taken
  /// within [eventWindowMs] (binary search over the sorted times of those faceless bodies).
  static bool _anchorForEvent(GroupingBody b, List<int> looseTimes) {
    final t = b.takenAt;
    if (b.anchorPersonId == null ||
        t == null ||
        b.appearance == null ||
        looseTimes.isEmpty) {
      return false;
    }
    var lo = 0, hi = looseTimes.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (looseTimes[mid] < t - eventWindowMs) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo < looseTimes.length && looseTimes[lo] <= t + eventWindowMs;
  }

  static List<double>? _appearance(Uint8List blob) {
    if (blob.lengthInBytes != 80 * 4) return null;
    final view = ByteData.sublistView(blob);
    final values = [
      for (var i = 0; i + 4 <= blob.length; i += 4)
        view.getFloat32(i, Endian.little),
    ];
    return values.every((v) => v.isFinite && v >= 0) ? values : null;
  }

  /// People the grouping made on its own and the user never took over: no name, not locked, pinned,
  /// favourite or hidden, no face confirmed by hand, nothing built from them (identity sets, datasets,
  /// LoRAs). Only these may be merged into another person automatically.
  Future<List<int>> provisionalPersonIds({bool forRebuild = false}) async => [
    for (final r
        in await _db
            .customSelect(
              """
              SELECT p.id FROM persons p
              WHERE p.kind = ?1 AND (p.name IS NULL OR TRIM(p.name) = '')
                AND p.grouping_locked = 0 AND p.pinned = 0 AND p.favorite = 0 AND p.hidden = 0
                AND NOT EXISTS (SELECT 1 FROM face_confirmations c JOIN faces f ON f.id = c.face_id
                                WHERE c.person_id = p.id AND f.person_id = p.id)
                AND NOT EXISTS (SELECT 1 FROM identity_sets s WHERE s.person_id = p.id)
                AND NOT EXISTS (SELECT 1 FROM datasets d WHERE d.person_id = p.id)
                AND NOT EXISTS (SELECT 1 FROM loras l WHERE l.person_id = p.id)
                ${forRebuild ? '''
                AND NOT EXISTS (SELECT 1 FROM media_album_links l WHERE l.person_id = p.id)
                AND p.group_id IS NULL
                AND NOT EXISTS (SELECT 1 FROM face_confirmations c WHERE c.person_id = p.id)
                AND NOT EXISTS (SELECT 1 FROM faces f WHERE f.person_id = p.id AND f.ownership IS NOT NULL)
                AND NOT EXISTS (SELECT 1 FROM bodies b WHERE b.person_id = p.id AND b.link_method = 'manual')
                AND NOT EXISTS (SELECT 1 FROM face_rejections r WHERE r.person_id = p.id)
                AND NOT EXISTS (SELECT 1 FROM body_rejections r WHERE r.person_id = p.id)
                AND NOT EXISTS (SELECT 1 FROM person_distinct d WHERE d.person_a = p.id OR d.person_b = p.id)
                AND NOT EXISTS (SELECT 1 FROM kind_overrides k WHERE k.target_person_id = p.id)
                AND NOT EXISTS (SELECT 1 FROM body_marks b WHERE b.person_id = p.id)
                AND NOT EXISTS (SELECT 1 FROM outfit_categories o WHERE o.person_id = p.id)
                AND NOT EXISTS (SELECT 1 FROM person_media_moves m WHERE m.person_id = p.id)
                AND NOT EXISTS (SELECT 1 FROM jobs j WHERE j.person_id = p.id)
                AND NOT EXISTS (SELECT 1 FROM results r WHERE r.person_id = p.id)
                ''' : ''}
              ORDER BY p.id
              """,
              variables: [Variable.withString(kind)],
              readsFrom: {
                _db.persons,
                _db.faceConfirmations,
                _db.faces,
                _db.identitySets,
                _db.datasets,
                _db.loras,
              },
            )
            .get())
      r.read<int>('id'),
  ];

  /// A full request for one round.
  Future<GroupingPlanRequest> request({
    required String mode,
    required List<String> stages,
    required String strictness,
    int cap = groupingMemberCap,
    bool dropDerived = false,
    bool binaryF16 = false,
    String? algorithm,
  }) async {
    final needsModels = stages.any((s) => s != 'cluster');
    return GroupingPlanRequest(
      mode: mode,
      stages: stages,
      strictness: strictness,
      algorithm: algorithm,
      models: needsModels
          ? await models(cap: cap, binaryF16: binaryF16)
          : const [],
      pending: stages.contains('match') || stages.contains('cluster')
          ? await pending()
          : const [],
      dismissedFaceIds: await dismissedFaceIds(),
      distinctPairs: await distinctPairs(),
      bodies: stages.contains('bodies')
          ? await bodies(dropDerived: dropDerived)
          : const [],
      maxSuggestionsPerPerson: groupingMaxSuggestionsPerPerson,
      linkAlikePeople: true,
      provisionalPersonIds: stages.contains('people')
          ? await provisionalPersonIds()
          : const [],
    );
  }
}
