import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:drift/drift.dart';

import '../../domain/organization/dynamic_auto_organizer.dart';
import '../../domain/grouping/identity_constraints.dart';
import '../db/app_database.dart';
import '../files/file_store.dart';
import '../index/embedding_index.dart';
import '../api/dtos/embedding.dart';
import 'identity_rescan.dart';
import 'face_suppression_store.dart';
import 'artifact_context.dart';
import 'action_frames.dart';

class PersonSummary {
  const PersonSummary({
    required this.id,
    required this.name,
    required this.faceCount,
    required this.avatarCropPath,
    required this.createdAt,
    this.hidden = false,
    this.favorite = false,
    this.pinned = false,
    this.groupingLocked = false,
    this.kind = 'person',
    this.groupId,
    this.groupName,
  });

  final int id;
  final String? name; // null = never named; the UI shows "Person <id>"
  final int faceCount;
  final String? avatarCropPath;
  final DateTime createdAt;
  final bool hidden, favorite, pinned, groupingLocked;

  /// 'person' or 'character' (a drawn figure).
  final String kind;
  final int? groupId;
  final String? groupName;

  bool get isNamed => (name ?? '').trim().isNotEmpty;
}

class FaceItem {
  const FaceItem({
    required this.id,
    required this.personId,
    required this.mediaId,
    required this.quality,
    required this.cropPath,
    required this.facePx,
    required this.dismissed,
    this.hidden = false,
    this.kind = 'person',
  });

  final int id;
  final int? personId;
  final int? mediaId;
  final double quality;
  final String? cropPath;
  final double facePx;
  final bool dismissed;
  final bool hidden;
  final String kind; // 'person' | 'character'
}

class BodyItem {
  const BodyItem({
    required this.id,
    required this.mediaId,
    required this.faceId,
    required this.personId,
    required this.cropPath,
    required this.extent,
    required this.linkMethod,
    required this.linkConfidence,
    required this.score,
  });

  final int id;
  final int? mediaId;
  final int? faceId;
  final int?
  personId; // through its face, else the link made by hand / by outfit
  final String? cropPath;
  final String? extent; // full | knee | upper | head
  final String? linkMethod; // manual | appearance | weak_face
  final double? linkConfidence;
  final double score;
}

/// A merge that would contradict the data (not a failure of the database).
class MergeBlockedException implements Exception {
  const MergeBlockedException(this.message);

  final String message;

  @override
  String toString() => message;
}

Iterable<List<int>> _chunks(Iterable<int> ids, [int size = 400]) sync* {
  final list = ids.toSet().toList();
  for (var i = 0; i < list.length; i += size) {
    yield list.sublist(i, i + size > list.length ? list.length : i + size);
  }
}

String _marks(int n) => List.filled(n, '?').join(',');

/// People, their faces and bodies, and every manual correction. All writes are transactions and
/// keep the "auto-grouping never redoes a correction" memory (face_rejections, person_distinct).
class PeopleRepository {
  PeopleRepository(
    this._db,
    this._files, {
    this._index,
    this.autoOrganizer,
    this.kind = 'person',
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final AppDatabase _db;
  final FileStore _files;
  final EmbeddingIndex? _index;
  final DynamicAutoOrganizer? autoOrganizer;
  final DateTime Function() _clock;
  Future<void> _mergeFolderSync = Future<void>.value();

  /// 'person' (real faces, buffalo_l) or 'character' (drawn faces, CCIP). Lists, the unsorted
  /// pool, and new people are scoped to it; everything done to a given id works for both.
  final String kind;

  int get _now => _clock().millisecondsSinceEpoch;

  // ---- reading --------------------------------------------------------------------

  static const _personSql = '''
    SELECT p.id, p.name, p.created_at, p.hidden, p.favorite, p.pinned, p.grouping_locked, p.kind, p.group_id,
      (SELECT name FROM identity_groups g WHERE g.id = p.group_id) AS group_name,
      (SELECT COUNT(*) FROM faces f WHERE f.person_id = p.id) AS face_count,
      COALESCE(
        (SELECT crop_path FROM faces WHERE id = p.avatar_face_id AND person_id = p.id AND hidden = 0),
        (SELECT crop_path FROM faces WHERE person_id = p.id AND crop_path IS NOT NULL AND hidden = 0
           ORDER BY quality_score DESC LIMIT 1),
        (SELECT value FROM settings WHERE key = 'clean_rescan.avatar.' || p.id)
      ) AS avatar_crop
    FROM persons p
  ''';

  PersonSummary _person(QueryRow r) => PersonSummary(
    id: r.read<int>('id'),
    name: r.readNullable<String>('name'),
    faceCount: r.read<int>('face_count'),
    avatarCropPath: r.readNullable<String>('avatar_crop'),
    createdAt: DateTime.fromMillisecondsSinceEpoch(r.read<int>('created_at')),
    hidden: r.read<bool>('hidden'),
    favorite: r.read<bool>('favorite'),
    pinned: r.read<bool>('pinned'),
    groupingLocked: r.read<bool>('grouping_locked'),
    kind: r.read<String>('kind'),
    groupId: r.readNullable<int>('group_id'),
    groupName: r.readNullable<String>('group_name'),
  );

  /// Shared identity collection; the UI applies its optional kind filter.
  Stream<List<PersonSummary>> watchIdentities() => _db
      .customSelect(
        '$_personSql ORDER BY face_count DESC, p.id',
        readsFrom: {_db.persons, _db.faces, _db.identityGroups, _db.settings},
      )
      .watch()
      .map((rows) => rows.map(_person).toList());

  Future<List<PersonSummary>> identities() async =>
      (await _db
              .customSelect(
                '$_personSql ORDER BY face_count DESC, p.id',
                readsFrom: {
                  _db.persons,
                  _db.faces,
                  _db.identityGroups,
                  _db.settings,
                },
              )
              .get())
          .map(_person)
          .toList();

  Stream<List<PersonSummary>> watchPeople() => _db
      .customSelect(
        '$_personSql WHERE p.kind = ? ORDER BY face_count DESC, p.id',
        variables: [Variable.withString(kind)],
        readsFrom: {_db.persons, _db.faces, _db.identityGroups, _db.settings},
      )
      .watch()
      .map((rows) => rows.map(_person).toList());

  Future<List<PersonSummary>> people() async =>
      (await _db
              .customSelect(
                '$_personSql WHERE p.kind = ? ORDER BY face_count DESC, p.id',
                variables: [Variable.withString(kind)],
                readsFrom: {
                  _db.persons,
                  _db.faces,
                  _db.identityGroups,
                  _db.settings,
                },
              )
              .get())
          .map(_person)
          .toList();

  Stream<PersonSummary?> watchPerson(int id) => _db
      .customSelect(
        '$_personSql WHERE p.id = ?',
        variables: [Variable.withInt(id)],
        readsFrom: {_db.persons, _db.faces, _db.identityGroups, _db.settings},
      )
      .watch()
      .map((rows) => rows.isEmpty ? null : _person(rows.first));

  Selectable<QueryRow> _peopleByIdsQuery(Iterable<int> ids) => _db.customSelect(
    '$_personSql WHERE p.id IN (SELECT value FROM json_each(?))',
    variables: [Variable.withString(jsonEncode(ids.toList()))],
    readsFrom: {_db.persons, _db.faces, _db.identityGroups, _db.settings},
  );

  Stream<Map<int, PersonSummary>> watchPeopleByIds(Iterable<int> ids) =>
      _peopleByIdsQuery(ids).watch().map(
        (rows) => {for (final row in rows) row.read<int>('id'): _person(row)},
      );

  Future<Map<int, PersonSummary>> peopleByIds(Iterable<int> ids) async => {
    for (final row in await _peopleByIdsQuery(ids).get())
      row.read<int>('id'): _person(row),
  };

  Future<PersonSummary?> person(int id) async {
    final rows = await _db
        .customSelect(
          '$_personSql WHERE p.id = ?',
          variables: [Variable.withInt(id)],
          readsFrom: {_db.persons, _db.faces, _db.identityGroups},
        )
        .get();
    return rows.isEmpty ? null : _person(rows.first);
  }

  FaceItem _face(QueryRow r) => FaceItem(
    id: r.read<int>('id'),
    personId: r.readNullable<int>('person_id'),
    mediaId: r.readNullable<int>('media_id'),
    quality: r.read<double>('quality_score'),
    cropPath: r.readNullable<String>('crop_path'),
    facePx: r.read<double>('face_px'),
    dismissed: r.read<bool>('review_dismissed'),
    hidden: r.read<bool>('hidden'),
    kind: r.read<String>('kind'),
  );

  static const _faceCols =
      'id, person_id, media_id, quality_score, crop_path, face_px, review_dismissed, hidden, kind';

  /// A person's faces, best quality first. `personId == null` lists the unsorted faces.
  Stream<List<FaceItem>> watchFaces(int? personId) => _db
      .customSelect(
        personId == null
            ? 'SELECT $_faceCols FROM faces WHERE person_id IS NULL AND kind = ? ORDER BY quality_score DESC, id'
            : 'SELECT $_faceCols FROM faces WHERE person_id = ? ORDER BY quality_score DESC, id',
        variables: [
          if (personId != null)
            Variable.withInt(personId)
          else
            Variable.withString(kind),
        ],
        readsFrom: {_db.faces},
      )
      .watch()
      .map((rows) => rows.map(_face).toList());

  Future<List<FaceItem>> facesByIds(Iterable<int> ids) async {
    final out = <FaceItem>[];
    for (final chunk in _chunks(ids)) {
      final rows = await _db
          .customSelect(
            'SELECT $_faceCols FROM faces WHERE id IN (${_marks(chunk.length)})',
            variables: [for (final i in chunk) Variable.withInt(i)],
            readsFrom: {_db.faces},
          )
          .get();
      out.addAll(rows.map(_face));
    }
    return out;
  }

  Stream<int> watchUnsortedCount({bool includeDismissed = true}) => _db
      .customSelect(
        '''
        SELECT COUNT(*) AS n FROM faces
        WHERE person_id IS NULL AND hidden = 0 AND kind = ?
          AND (? OR (review_dismissed = 0 AND ownership IS NOT 'none'))
        ''',
        variables: [
          Variable.withString(kind),
          Variable.withBool(includeDismissed),
        ],
        readsFrom: {_db.faces},
      )
      .watchSingle()
      .map((r) => r.read<int>('n'));

  Stream<List<BodyItem>> watchBodies(int personId) => _db
      .customSelect(
        '''
        SELECT b.id, b.media_id, b.face_id, b.crop_path, b.extent, b.link_method, b.link_confidence,
               b.score, ${bodyOwner('b', 'bf')} AS person_id
        FROM bodies b LEFT JOIN faces bf ON bf.id = b.face_id
        WHERE (bf.person_id = ?1 OR b.person_id = ?1) AND ${bodyOwner('b', 'bf')} = ?1
        ORDER BY b.score DESC, b.id LIMIT 600
        ''',
        variables: [Variable.withInt(personId)],
        readsFrom: {_db.bodies, _db.faces, _db.bodyRejections},
      )
      .watch()
      .map((rows) => rows.map(_body).toList());

  Future<BodyItem?> body(int id) async {
    final rows = await _db
        .customSelect(
          '''
          SELECT b.id, b.media_id, b.face_id, b.crop_path, b.extent, b.link_method, b.link_confidence,
                 b.score, ${bodyOwner('b', 'bf')} AS person_id
          FROM bodies b LEFT JOIN faces bf ON bf.id = b.face_id WHERE b.id = ?
          ''',
          variables: [Variable.withInt(id)],
          readsFrom: {_db.bodies, _db.faces, _db.bodyRejections},
        )
        .get();
    return rows.isEmpty ? null : _body(rows.first);
  }

  BodyItem _body(QueryRow r) => BodyItem(
    id: r.read<int>('id'),
    mediaId: r.readNullable<int>('media_id'),
    faceId: r.readNullable<int>('face_id'),
    personId: r.readNullable<int>('person_id'),
    cropPath: r.readNullable<String>('crop_path'),
    extent: r.readNullable<String>('extent'),
    linkMethod: r.readNullable<String>('link_method'),
    linkConfidence: r.readNullable<double>('link_confidence'),
    score: r.read<double>('score'),
  );

  // ---- people ---------------------------------------------------------------------

  /// A new person, optionally from faces (the best quality one becomes the cover).
  Future<int> createPerson({String? name, Iterable<int> faceIds = const []}) =>
      _db.transaction(() async {
        final trimmed = name?.trim();
        final id = await _db
            .into(_db.persons)
            .insert(
              PersonsCompanion.insert(
                name: Value(
                  trimmed == null || trimmed.isEmpty ? null : trimmed,
                ),
                kind: Value(kind),
                createdAt: _now,
              ),
            );
        if (faceIds.isNotEmpty) {
          await _assign(faceIds, id);
          await _setBestAvatar(id, faceIds);
        }
        return id;
      });

  Future<void> renamePerson(int id, String? name) async {
    if (await _writePersonName(id, name) && kind == 'person') {
      await autoOrganizer?.enqueuePersonGroup(id);
    }
  }

  Future<bool> _writePersonName(int id, String? name) async {
    final trimmed = name?.trim();
    final saved = trimmed == null || trimmed.isEmpty ? null : trimmed;
    final renamed =
        await (_db.update(_db.persons)..where((p) => p.id.equals(id))).write(
          PersonsCompanion(name: Value(saved)),
        );
    if (renamed > 0 && saved != null) await _requestGrouping();
    return renamed > 0 && saved != null;
  }

  static const feedbackRevisionKey = 'grouping.feedback.pending';

  Future<void> _requestGrouping() async {
    if (kind != 'person') return;
    await _db.customUpdate(
      "INSERT INTO settings (key, value) VALUES (?, '1') ON CONFLICT(key) "
      "DO UPDATE SET value = CAST(value AS INTEGER) + 1",
      variables: [Variable.withString(feedbackRevisionKey)],
      updates: {_db.settings},
    );
  }

  Future<void> setAvatar(int personId, int faceId) async {
    final face = await (_db.select(
      _db.faces,
    )..where((f) => f.id.equals(faceId))).getSingleOrNull();
    if (face == null || face.personId != personId) return;
    await (_db.update(_db.persons)..where((p) => p.id.equals(personId))).write(
      PersonsCompanion(avatarFaceId: Value(faceId)),
    );
  }

  Future<void> _setBestAvatar(
    int personId,
    Iterable<int> candidateFaceIds,
  ) async {
    FaceItem? best;
    for (final f in await facesByIds(candidateFaceIds)) {
      if (f.personId == personId &&
          (best == null || f.quality > best.quality)) {
        best = f;
      }
    }
    if (best != null) {
      await (_db.update(_db.persons)..where((p) => p.id.equals(personId)))
          .write(PersonsCompanion(avatarFaceId: Value(best.id)));
    }
  }

  /// Faces and bodies come loose, then the person goes.
  Future<void> deletePerson(int id) => _db.transaction(() async {
    await _db.customUpdate(
      'UPDATE faces SET review_dismissed = 1 WHERE person_id = ?',
      variables: [Variable.withInt(id)],
      updates: {_db.faces},
    );
    await _db.customUpdate(
      'UPDATE bodies SET link_method = NULL, link_confidence = NULL WHERE person_id = ?',
      variables: [Variable.withInt(id)],
      updates: {_db.bodies},
    );
    await (_db.delete(_db.persons)..where((p) => p.id.equals(id))).go();
  });

  /// "Dissolve": the person goes, every face and body goes back to be sorted - unlike [deletePerson], which
  /// also hides the faces from review and grouping. Rejections about the person go with it.
  Future<void> dissolvePerson(
    int id, {
    bool keepReviewDismissals = false,
  }) => _db.transaction(() async {
    await _db.customUpdate(
      'UPDATE faces SET person_id = NULL${keepReviewDismissals ? '' : ', review_dismissed = 0'} WHERE person_id = ?',
      variables: [Variable.withInt(id)],
      updates: {_db.faces},
    );
    await _db.customUpdate(
      'UPDATE bodies SET person_id = NULL, link_method = NULL, link_confidence = NULL WHERE person_id = ?',
      variables: [Variable.withInt(id)],
      updates: {_db.bodies},
    );
    if (keepReviewDismissals) {
      await (_db.update(_db.bodyClusters)..where((c) => c.personId.equals(id)))
          .write(const BodyClustersCompanion(personId: Value(null)));
    }
    await (_db.delete(_db.persons)..where((p) => p.id.equals(id))).go();
  });

  Future<void> dissolvePeople(
    Iterable<int> ids, {
    bool keepReviewDismissals = false,
  }) => _db.transaction(() async {
    for (final id in ids.toSet()) {
      await dissolvePerson(id, keepReviewDismissals: keepReviewDismissals);
    }
  });

  // ---- faces ----------------------------------------------------------------------

  Future<void> _assign(Iterable<int> faceIds, int personId) async {
    for (final chunk in _chunks(faceIds)) {
      await _clearDerivedBodyLinks(chunk);
      final marks = _marks(chunk.length);
      final ids = [for (final i in chunk) Variable.withInt(i)];
      await _db.customUpdate(
        'UPDATE persons SET avatar_face_id = NULL WHERE id != ? AND avatar_face_id IN ($marks)',
        variables: [Variable.withInt(personId), ...ids],
        updates: {_db.persons},
      );
      await _db.customUpdate(
        'UPDATE faces SET person_id = ?, review_dismissed = 0 WHERE id IN ($marks)',
        variables: [Variable.withInt(personId), ...ids],
        updates: {_db.faces},
      );
      await _db.customUpdate(
        'DELETE FROM face_rejections WHERE person_id = ? AND face_id IN ($marks)',
        variables: [Variable.withInt(personId), ...ids],
        updates: {_db.faceRejections},
      );
      await _db.customUpdate(
        'DELETE FROM review_matches WHERE face_id IN ($marks)',
        variables: ids,
        updates: {_db.reviewMatches},
      );
      // assigned by hand (or accepted in the review): the user vouches for it
      await _vouch(chunk, personId);
    }
  }

  /// A changed face identity invalidates body identities derived from it. Keep
  /// explicit manual body decisions; the joined face owner remains authoritative.
  Future<void> _clearDerivedBodyLinks(List<int> ids) async {
    if (ids.isEmpty) return;
    final marks = _marks(ids.length);
    final vars = [for (final id in ids) Variable.withInt(id)];
    await _db.customUpdate(
      "UPDATE body_clusters SET person_id = NULL WHERE id IN (SELECT chest_cluster_id FROM bodies WHERE face_id IN ($marks) UNION SELECT buttocks_cluster_id FROM bodies WHERE face_id IN ($marks))",
      variables: [...vars, ...vars],
      updates: {_db.bodyClusters},
    );
    await _db.customUpdate(
      "UPDATE bodies SET person_id = NULL, link_method = NULL, link_confidence = NULL WHERE face_id IN ($marks) AND (link_method IS NULL OR link_method != 'manual')",
      variables: vars,
      updates: {_db.bodies},
    );
    await _db.customUpdate(
      'DELETE FROM review_body_links WHERE body_id IN (SELECT id FROM bodies WHERE face_id IN ($marks))',
      variables: vars,
      updates: {_db.reviewBodyLinks},
    );
  }

  /// Marks faces as confirmed on [personId] and drops them from the "are you sure?" list.
  Future<void> _vouch(Iterable<int> faceIds, int personId) async {
    final ids = faceIds.toList();
    if (ids.isEmpty) return;
    final marks = _marks(ids.length);
    await _db.customUpdate(
      'INSERT OR REPLACE INTO face_confirmations (face_id, person_id, confirmed_at) SELECT id, ?, ? FROM faces WHERE id IN ($marks)',
      variables: [
        Variable.withInt(personId),
        Variable.withInt(_now),
        for (final i in ids) Variable.withInt(i),
      ],
      updates: {_db.faceConfirmations},
    );
    await _requestGrouping();
    await _db.customUpdate(
      'DELETE FROM review_doubtful WHERE face_id IN ($marks)',
      variables: [for (final i in ids) Variable.withInt(i)],
      updates: {_db.reviewDoubtful},
    );
  }

  /// "Yes, these really are [personId]": the audit never doubts them again, and they become the trusted
  /// core the person's other faces are judged against.
  Future<void> confirmFaces(
    Iterable<int> faceIds,
    int personId,
  ) => _db.transaction(() async {
    for (final chunk in _chunks(faceIds)) {
      final marks = _marks(chunk.length);
      // only faces that are still on that person
      final onPerson = [
        for (final r
            in await _db
                .customSelect(
                  'SELECT id FROM faces WHERE person_id = ? AND id IN ($marks)',
                  variables: [
                    Variable.withInt(personId),
                    for (final i in chunk) Variable.withInt(i),
                  ],
                  readsFrom: {_db.faces},
                )
                .get())
          r.read<int>('id'),
      ];
      await _vouch(onPerson, personId);
    }
  });

  /// Assign (or move) faces to a person. A rejection of that very pair is forgotten.
  Future<void> assignFaces(Iterable<int> faceIds, int personId) =>
      _db.transaction(() => _assign(faceIds, personId));

  /// An explicit rescan may release clear identity outliers to be clustered
  /// again, even when the second person has no existing identity yet.
  Future<int> regroupDoubtfulFaces(
    int? personId, {
    bool includeSuggested = false,
  }) => _db.transaction(() async {
    final rows = await _db
        .customSelect(
          '''SELECT f.id FROM faces f
      JOIN review_doubtful d ON d.face_id = f.id AND d.person_id = f.person_id
      JOIN persons p ON p.id = f.person_id
      WHERE (?1 IS NULL OR p.id = ?1) AND p.kind = ?2 AND p.grouping_locked = 0
        AND (?1 IS NOT NULL OR ?3 OR d.suggested_person_id IS NULL)
        AND f.kind = p.kind AND p.avatar_face_id IS NOT f.id
        AND f.hidden = 0 AND f.review_dismissed = 0 AND f.ownership IS NULL
        AND d.score < ?
        AND NOT EXISTS (SELECT 1 FROM face_confirmations c WHERE c.face_id = f.id)
        AND NOT EXISTS (SELECT 1 FROM identity_set_faces i WHERE i.face_id = f.id)
        AND NOT EXISTS (SELECT 1 FROM bodies b WHERE b.face_id = f.id AND b.link_method = 'manual')
        AND NOT EXISTS (SELECT 1 FROM kind_overrides k WHERE k.target_person_id = p.id)
        AND NOT EXISTS (SELECT 1 FROM faces sibling WHERE sibling.track_id = f.track_id
          AND sibling.id != f.id AND (sibling.person_id IS NOT f.person_id OR
            sibling.id = p.avatar_face_id OR sibling.ownership IS NOT NULL OR
            EXISTS (SELECT 1 FROM face_confirmations c WHERE c.face_id = sibling.id) OR
            EXISTS (SELECT 1 FROM identity_set_faces i WHERE i.face_id = sibling.id) OR
            EXISTS (SELECT 1 FROM bodies b WHERE b.face_id = sibling.id AND b.link_method = 'manual') OR
            NOT EXISTS (SELECT 1 FROM review_doubtful sd
              WHERE sd.face_id = sibling.id AND sd.person_id = p.id AND sd.score < ?)))
      ORDER BY f.id''',
          variables: [
            Variable<int>(personId),
            Variable.withString(kind),
            Variable.withBool(includeSuggested),
            Variable.withReal(kind == 'character' ? .70 : .35),
            Variable.withReal(kind == 'character' ? .70 : .35),
          ],
          readsFrom: {
            _db.faces,
            _db.persons,
            _db.reviewDoubtful,
            _db.faceConfirmations,
            _db.identitySetFaces,
            _db.bodies,
            _db.kindOverrides,
          },
        )
        .get();
    final ids = [for (final row in rows) row.read<int>('id')];
    for (final chunk in _chunks(ids)) {
      final marks = _marks(chunk.length);
      final vars = [for (final id in chunk) Variable.withInt(id)];
      await _clearDerivedBodyLinks(chunk);
      await _db.customUpdate(
        '''INSERT OR IGNORE INTO face_rejections (face_id, person_id)
        SELECT id, person_id FROM faces WHERE id IN ($marks)''',
        variables: vars,
        updates: {_db.faceRejections},
      );
      await _db.customUpdate(
        'UPDATE faces SET person_id = NULL, review_dismissed = 0 WHERE id IN ($marks)',
        variables: vars,
        updates: {_db.faces},
      );
      await _db.customUpdate(
        'DELETE FROM review_doubtful WHERE face_id IN ($marks)',
        variables: vars,
        updates: {_db.reviewDoubtful},
      );
      await _db.customUpdate(
        'DELETE FROM review_matches WHERE face_id IN ($marks)',
        variables: vars,
        updates: {_db.reviewMatches},
      );
    }
    return ids.length;
  });

  /// Applies a PC-confirmed audit suggestion while its input still holds.
  Future<bool> applyFaceRepair({
    required int faceId,
    required int sourceId,
    required int targetId,
    required String modelId,
    required Uint8List embedding,
  }) => _db.transaction(() async {
    if (sourceId == targetId) return false;
    final changed = await _db.customUpdate(
      '''
      WITH appearances AS (
        SELECT media_id, frame_number FROM faces WHERE id = ?1 AND media_id IS NOT NULL
        UNION
        SELECT media_id, frame_number FROM media_detections WHERE kind = 'f' AND ref_id = ?1
      )
      UPDATE faces SET person_id = ?3
      WHERE id = ?1 AND person_id = ?2 AND model_id = ?4 AND embedding = ?5
        AND hidden = 0 AND review_dismissed = 0 AND ownership IS NULL
        AND EXISTS (SELECT 1 FROM review_doubtful d
                    WHERE d.face_id = ?1 AND d.person_id = ?2 AND d.suggested_person_id = ?3)
        AND EXISTS (SELECT 1 FROM persons p WHERE p.id = ?2 AND p.kind = faces.kind
                    AND p.grouping_locked = 0 AND p.hidden = 0 AND p.avatar_face_id IS NOT ?1)
        AND EXISTS (SELECT 1 FROM persons p WHERE p.id = ?3 AND p.kind = faces.kind
                    AND p.grouping_locked = 0 AND p.hidden = 0)
        AND NOT EXISTS (SELECT 1 FROM face_confirmations c WHERE c.face_id = ?1)
        AND NOT EXISTS (SELECT 1 FROM identity_set_faces i WHERE i.face_id = ?1)
        AND NOT EXISTS (SELECT 1 FROM kind_overrides k WHERE k.target_person_id = ?2)
        AND NOT EXISTS (SELECT 1 FROM face_rejections r WHERE r.face_id = ?1 AND r.person_id = ?3)
        AND NOT EXISTS (SELECT 1 FROM bodies b WHERE b.face_id = ?1 AND b.link_method = 'manual')
        AND NOT EXISTS (SELECT 1 FROM faces f WHERE f.track_id = faces.track_id AND f.id != ?1)
        AND NOT EXISTS (
          SELECT 1 FROM appearances a JOIN faces f
            ON f.media_id = a.media_id AND f.frame_number IS a.frame_number
          WHERE f.person_id = ?3
          UNION ALL
          SELECT 1 FROM appearances a JOIN media_detections d
            ON d.media_id = a.media_id AND d.frame_number IS a.frame_number AND d.kind = 'f'
          JOIN faces f ON f.id = d.ref_id AND f.person_id = ?3
        )
      ''',
      variables: [
        Variable.withInt(faceId),
        Variable.withInt(sourceId),
        Variable.withInt(targetId),
        Variable.withString(modelId),
        Variable<Uint8List>(embedding),
      ],
      updates: {_db.faces},
    );
    if (changed == 0) return false;
    await _clearDerivedBodyLinks([faceId]);
    await (_db.delete(
      _db.reviewDoubtful,
    )..where((d) => d.faceId.equals(faceId))).go();
    await (_db.delete(
      _db.reviewMatches,
    )..where((r) => r.faceId.equals(faceId))).go();
    return true;
  });

  /// "This is not that person": the face leaves the person and auto-grouping never puts it back.
  /// `fromPersonId` null = whoever it is assigned to now.
  Future<void> rejectFaces(
    Iterable<int> faceIds, {
    int? fromPersonId,
  }) => _db.transaction(() async {
    final byPerson = <int, List<FaceItem>>{};
    for (final face in await facesByIds(faceIds)) {
      final pid = fromPersonId ?? face.personId;
      if (pid != null) byPerson.putIfAbsent(pid, () => []).add(face);
    }
    for (final entry in byPerson.entries) {
      final pid = entry.key;
      final ownedIds = {
        for (final face in entry.value)
          if (face.personId == pid) face.id,
      };
      for (final chunk in _chunks(entry.value.map((f) => f.id))) {
        final marks = _marks(chunk.length);
        final vars = [for (final id in chunk) Variable.withInt(id)];
        await _db.customUpdate(
          'INSERT OR IGNORE INTO face_rejections (face_id, person_id) SELECT id, ? FROM faces WHERE id IN ($marks)',
          variables: [Variable.withInt(pid), ...vars],
          updates: {_db.faceRejections},
        );
        final owned = chunk.where(ownedIds.contains).toList();
        if (owned.isNotEmpty) await _clearDerivedBodyLinks(owned);
        await _db.customUpdate(
          'UPDATE faces SET person_id = NULL WHERE person_id = ? AND id IN ($marks)',
          variables: [Variable.withInt(pid), ...vars],
          updates: {_db.faces},
        );
        await _db.customUpdate(
          'DELETE FROM review_matches WHERE person_id = ? AND face_id IN ($marks)',
          variables: [Variable.withInt(pid), ...vars],
          updates: {_db.reviewMatches},
        );
        await _db.customUpdate(
          'DELETE FROM face_confirmations WHERE person_id = ? AND face_id IN ($marks)',
          variables: [Variable.withInt(pid), ...vars],
          updates: {_db.faceConfirmations},
        );
        await _db.customUpdate(
          'DELETE FROM review_doubtful WHERE person_id = ? AND face_id IN ($marks)',
          variables: [Variable.withInt(pid), ...vars],
          updates: {_db.reviewDoubtful},
        );
      }
    }
  });

  /// Removes faces/crops and remembers their occurrences so rescanning cannot recreate them.
  Future<void> deleteFaces(Iterable<int> faceIds) async {
    final crops = <String?>[];
    await _db.transaction(() async {
      for (final chunk in _chunks(faceIds)) {
        final marks = _marks(chunk.length);
        final ids = [for (final i in chunk) Variable.withInt(i)];
        await FaceSuppressionStore(_db).remember(chunk);
        final rows = await _db
            .customSelect(
              'SELECT crop_path FROM faces WHERE id IN ($marks)',
              variables: ids,
              readsFrom: {_db.faces},
            )
            .get();
        crops.addAll(rows.map((r) => r.readNullable<String>('crop_path')));
        await _db.customUpdate(
          "DELETE FROM media_detections WHERE kind = 'f' AND ref_id IN ($marks)",
          variables: ids,
          updates: {_db.mediaDetections},
        );
        await _db.customUpdate(
          'UPDATE persons SET avatar_face_id = NULL WHERE avatar_face_id IN ($marks)',
          variables: ids,
          updates: {_db.persons},
        );
        await _db.customUpdate(
          'DELETE FROM faces WHERE id IN ($marks)',
          variables: ids,
          updates: {_db.faces},
        );
      }
    });
    await _files.deleteAll(crops);
    await _index?.remove(faceIds);
  }

  /// Hides faces from automatic grouping and review until manually assigned.
  Future<void> dismissFaces(Iterable<int> faceIds) async {
    await _db.transaction(() async {
      for (final chunk in _chunks(faceIds)) {
        await _db.customUpdate(
          'UPDATE faces SET review_dismissed = 1 WHERE id IN (${_marks(chunk.length)})',
          variables: [for (final i in chunk) Variable.withInt(i)],
          updates: {_db.faces},
        );
        await _db.customUpdate(
          'DELETE FROM review_matches WHERE face_id IN (${_marks(chunk.length)})',
          variables: [for (final id in chunk) Variable.withInt(id)],
          updates: {_db.reviewMatches},
        );
      }
    });
  }

  // ---- people vs people -----------------------------------------------------------

  (int, int) _ordered(int a, int b) => a < b ? (a, b) : (b, a);

  Future<void> markDistinct(int a, int b) async {
    if (a == b) return;
    final (x, y) = _ordered(a, b);
    await _db
        .into(_db.personDistinct)
        .insert(
          PersonDistinctCompanion.insert(personA: x, personB: y),
          mode: InsertMode.insertOrIgnore,
        );
    await _db.customUpdate(
      'DELETE FROM review_duplicates WHERE (person_a = ?1 AND person_b = ?2) OR (person_a = ?2 AND person_b = ?1)',
      variables: [Variable.withInt(x), Variable.withInt(y)],
      updates: {_db.reviewDuplicates},
    );
  }

  Future<bool> areDistinct(int a, int b) async {
    final (x, y) = _ordered(a, b);
    final row =
        await (_db.select(_db.personDistinct)
              ..where((d) => d.personA.equals(x) & d.personB.equals(y)))
            .getSingleOrNull();
    return row != null;
  }

  /// Everything of `sourceId` moves to `targetId`, then `sourceId` is deleted (the PC's
  /// database.merge_persons). Corrections made against the source ("not this person",
  /// "different from ...") now hold for the target.
  /// Exact persisted items affected by a merge, including hidden references.
  Future<Map<String, int>> impactOf(int personId) async {
    final counts = await _db
        .customSelect(
          'SELECT '
          '(SELECT COUNT(*) FROM faces WHERE person_id = ?1) AS faces, '
          '(SELECT COUNT(*) FROM bodies WHERE person_id = ?1) AS bodies, '
          '(SELECT COUNT(*) FROM identity_sets WHERE person_id = ?1) AS identities, '
          '(SELECT COUNT(*) FROM loras WHERE person_id = ?1) AS models, '
          '(SELECT COUNT(*) FROM datasets WHERE person_id = ?1) AS datasets, '
          '(SELECT COUNT(*) FROM jobs WHERE person_id = ?1) AS jobs, '
          '(SELECT COUNT(*) FROM results WHERE person_id = ?1) AS results, '
          '(SELECT COUNT(*) FROM body_marks WHERE person_id = ?1) AS marks',
          variables: [Variable.withInt(personId)],
        )
        .getSingle();
    return {
      for (final key in [
        'faces',
        'bodies',
        'identities',
        'models',
        'datasets',
        'jobs',
        'results',
        'marks',
      ])
        key: counts.read<int>(key),
    };
  }

  /// Co-occurrence is evidence against automatic merging. Collages, mirrors
  /// and duplicate boxes can repeat one person, so a manual merge may override it.
  Future<int> sharedFrames(int a, int b) => sharedFramesAmong([a, b]);

  Future<int> sharedFramesAmong(Iterable<int> personIds) async {
    final ids = personIds.toSet().toList();
    if (ids.length < 2) return 0;
    final marks = _marks(ids.length);
    return (await _db
            .customSelect(
              '''WITH appearances AS (
        SELECT media_id, frame_number, person_id FROM faces
          WHERE media_id IS NOT NULL AND person_id IN ($marks)
        UNION
        SELECT d.media_id, COALESCE(d.frame_number, f.frame_number), f.person_id FROM media_detections d
          JOIN faces f ON d.kind = 'f' AND f.id = d.ref_id
          WHERE f.person_id IN ($marks)
      )
      SELECT COUNT(*) AS n FROM (
        SELECT media_id, frame_number FROM appearances
        GROUP BY media_id, frame_number HAVING COUNT(DISTINCT person_id) > 1
      )''',
              variables: [
                for (var copy = 0; copy < 2; copy++)
                  for (final id in ids) Variable.withInt(id),
              ],
              readsFrom: {_db.faces, _db.mediaDetections},
            )
            .getSingle())
        .read<int>('n');
  }

  /// Automatic merges respect co-occurrence. User-confirmed merges can keep
  /// repeated appearances, while incompatible identity kinds are always refused.
  Future<void> _checkMergeable(
    PersonRow source,
    PersonRow target, {
    required bool allowSharedFrames,
  }) async {
    if (source.kind != target.kind) {
      throw const MergeBlockedException(
        'A person and a drawn character cannot be merged.',
      );
    }
    if (allowSharedFrames) return;
    final shared = await sharedFrames(source.id, target.id);
    if (shared > 0) {
      throw MergeBlockedException(
        'These identities share $shared photo/video frame(s). Automatic merging was skipped. '
        'Use Merge manually if this is a collage, reflection or repeated detection of the same person.',
      );
    }
  }

  Future<bool> mergePeople({
    required int sourceId,
    required int targetId,
    bool allowSharedFrames = false,
    bool requestFeedback = true,
    bool syncFolders = true,
  }) async {
    if (sourceId == targetId) return false;
    final merged = await _mergePeople(
      sourceId: sourceId,
      targetId: targetId,
      allowSharedFrames: allowSharedFrames,
      requestFeedback: requestFeedback,
    );
    if (merged && syncFolders) {
      await autoOrganizer?.enqueuePersonGroup(targetId);
    }
    return merged;
  }

  /// Schedules one durable folder sync after a batch of already committed merges.
  void syncMergedPersonFolders(int personId) {
    final organizer = autoOrganizer;
    if (organizer == null) return;
    if (organizer.hasDurableQueue) {
      unawaited(organizer.enqueuePersonGroup(personId));
      return;
    }
    _mergeFolderSync = _mergeFolderSync.then((_) async {
      await organizer.syncPersonGroup(personId);
    });
    unawaited(_mergeFolderSync);
  }

  Future<bool> _mergePeople({
    required int sourceId,
    required int targetId,
    bool allowSharedFrames = false,
    bool requestFeedback = false,
  }) {
    return _db.transaction(() async {
      final source = await (_db.select(
        _db.persons,
      )..where((p) => p.id.equals(sourceId))).getSingleOrNull();
      final target = await (_db.select(
        _db.persons,
      )..where((p) => p.id.equals(targetId))).getSingleOrNull();
      if (source == null || target == null) return false;
      await _checkMergeable(
        source,
        target,
        allowSharedFrames: allowSharedFrames,
      );
      final s = Variable.withInt(sourceId);
      final t = Variable.withInt(targetId);

      await _db.customInsert(
        'INSERT OR IGNORE INTO media_album_links (media_id, person_id) '
        'SELECT media_id, ? FROM media_album_links WHERE person_id = ?',
        variables: [t, s],
        updates: {_db.mediaAlbumLinks},
      );

      await IdentityRescan(_db).retarget(sourceId, targetId);

      await mergeActionPersonReferences(_db, sourceId, targetId);

      final contexts = await (_db.select(
        _db.settings,
      )..where((row) => row.key.like('$artifactContextPrefix%'))).get();
      for (final row in contexts) {
        final context = ArtifactContext.decode(row.value);
        if (context == null ||
            (context.personId != sourceId &&
                context.targetPersonId != sourceId)) {
          continue;
        }
        await (_db.update(
          _db.settings,
        )..where((item) => item.key.equals(row.key))).write(
          SettingsCompanion(
            value: Value(
              jsonEncode(context.mergePerson(sourceId, targetId).toJson()),
            ),
          ),
        );
      }

      await _db.customUpdate(
        'UPDATE faces SET person_id = ? WHERE person_id = ?',
        variables: [t, s],
        updates: {_db.faces},
      );
      await (_db.update(_db.identitySets)
            ..where((set) => set.personId.equals(sourceId)))
          .write(IdentitySetsCompanion(personId: Value(targetId)));
      // Move dependent artifacts before deleting the source identity. Their FK
      // deletion rules would otherwise orphan models/results or erase marks.
      await (_db.update(_db.loras)
            ..where((row) => row.personId.equals(sourceId)))
          .write(LorasCompanion(personId: Value(targetId)));
      await (_db.update(_db.datasets)
            ..where((row) => row.personId.equals(sourceId)))
          .write(DatasetsCompanion(personId: Value(targetId)));
      await (_db.update(_db.jobs)
            ..where((row) => row.personId.equals(sourceId)))
          .write(JobsCompanion(personId: Value(targetId)));
      await (_db.update(_db.results)
            ..where((row) => row.personId.equals(sourceId)))
          .write(ResultsCompanion(personId: Value(targetId)));
      await (_db.update(_db.bodyMarks)
            ..where((row) => row.personId.equals(sourceId)))
          .write(BodyMarksCompanion(personId: Value(targetId)));
      await (_db.update(_db.bodyClusters)
            ..where((row) => row.personId.equals(sourceId)))
          .write(BodyClustersCompanion(personId: Value(targetId)));
      await (_db.update(_db.outfitCategories)
            ..where((row) => row.personId.equals(sourceId)))
          .write(OutfitCategoriesCompanion(personId: Value(targetId)));
      await (_db.update(_db.kindOverrides)
            ..where((row) => row.targetPersonId.equals(sourceId)))
          .write(KindOverridesCompanion(targetPersonId: Value(targetId)));
      await (_db.update(_db.personMediaMoves)
            ..where((row) => row.personId.equals(sourceId)))
          .write(PersonMediaMovesCompanion(personId: Value(targetId)));
      await _db.customUpdate(
        'INSERT OR IGNORE INTO face_rejections (face_id, person_id) SELECT face_id, ? FROM face_rejections WHERE person_id = ?',
        variables: [t, s],
        updates: {_db.faceRejections},
      );
      await _db.customUpdate(
        'UPDATE bodies SET person_id = NULL WHERE person_id = ?1 AND EXISTS (SELECT 1 FROM body_distinct d JOIN bodies tb ON (tb.id = CASE WHEN d.body_a = bodies.id THEN d.body_b ELSE d.body_a END) WHERE (d.body_a = bodies.id OR d.body_b = bodies.id) AND tb.person_id = ?2)',
        variables: [s, t],
        updates: {_db.bodies},
      );
      await _db.customUpdate(
        'UPDATE bodies SET person_id = ? WHERE person_id = ?',
        variables: [t, s],
        updates: {_db.bodies},
      );
      await _db.customUpdate(
        'INSERT OR IGNORE INTO body_rejections (body_id, person_id) SELECT body_id, ? FROM body_rejections WHERE person_id = ?',
        variables: [t, s],
        updates: {_db.bodyRejections},
      );
      // a face that was rejected from the target must not stay rejected from the person it now is
      await _db.customUpdate(
        'DELETE FROM face_rejections WHERE person_id = ? AND face_id IN (SELECT id FROM faces WHERE person_id = ?)',
        variables: [t, t],
        updates: {_db.faceRejections},
      );

      final partners = <int>{};
      for (final r
          in await _db
              .customSelect(
                'SELECT person_a, person_b FROM person_distinct WHERE person_a = ?1 OR person_b = ?1',
                variables: [s],
                readsFrom: {_db.personDistinct},
              )
              .get()) {
        partners
          ..add(r.read<int>('person_a'))
          ..add(r.read<int>('person_b'));
      }
      partners
        ..remove(sourceId)
        ..remove(targetId);
      for (final other in partners) {
        final (x, y) = _ordered(other, targetId);
        await _db
            .into(_db.personDistinct)
            .insert(
              PersonDistinctCompanion.insert(personA: x, personB: y),
              mode: InsertMode.insertOrIgnore,
            );
      }

      await _db.customUpdate(
        'UPDATE review_matches SET person_id = ? WHERE person_id = ?',
        variables: [t, s],
        updates: {_db.reviewMatches},
      );
      // what the user vouched for stays vouched for on the merged person; the audit asks again
      await _db.customUpdate(
        'UPDATE face_confirmations SET person_id = ? WHERE person_id = ?',
        variables: [t, s],
        updates: {_db.faceConfirmations},
      );
      await _db.customUpdate(
        'DELETE FROM review_doubtful WHERE person_id IN (?, ?)',
        variables: [t, s],
        updates: {_db.reviewDoubtful},
      );
      await _db.customUpdate(
        '''DELETE FROM review_matches WHERE
        face_id IN (SELECT id FROM faces WHERE person_id IS NOT NULL)
        OR EXISTS (SELECT 1 FROM face_rejections r WHERE r.face_id = review_matches.face_id AND r.person_id = review_matches.person_id)
      ''',
        updates: {_db.reviewMatches},
      );
      await _db.customUpdate(
        '''DELETE FROM review_duplicates WHERE EXISTS (
        SELECT 1 FROM person_distinct d WHERE d.person_a = review_duplicates.person_a AND d.person_b = review_duplicates.person_b)
      ''',
        updates: {_db.reviewDuplicates},
      );
      await _db.customUpdate(
        'DELETE FROM body_rejections WHERE person_id = ? AND body_id IN (SELECT id FROM bodies WHERE person_id = ?)',
        variables: [t, t],
        updates: {_db.bodyRejections},
      );

      final updates = PersonsCompanion(
        groupId: Value(target.groupId ?? source.groupId),
        favorite: Value(target.favorite || source.favorite),
        pinned: Value(target.pinned || source.pinned),
        groupingLocked: Value(target.groupingLocked || source.groupingLocked),
        name:
            (target.name ?? '').trim().isEmpty &&
                (source.name ?? '').trim().isNotEmpty
            ? Value(source.name)
            : const Value.absent(),
        avatarFaceId: target.avatarFaceId == null && source.avatarFaceId != null
            ? Value(source.avatarFaceId)
            : const Value.absent(),
      );
      await (_db.update(
        _db.persons,
      )..where((p) => p.id.equals(targetId))).write(updates);
      await (_db.delete(_db.persons)..where((p) => p.id.equals(sourceId))).go();
      if (requestFeedback) await _requestGrouping();
      return true;
    });
  }

  Future<void> setPersonGroup(int personId, int? groupId) async {
    await (_db.update(_db.persons)..where((p) => p.id.equals(personId))).write(
      PersonsCompanion(groupId: Value(groupId)),
    );
    if (autoOrganizer != null) {
      await autoOrganizer!.enqueuePersonGroup(personId);
    }
  }

  // ---- bodies ---------------------------------------------------------------------

  Future<List<QueryRow>> _confirmableBodies(int a, int b, int? personId) => _db
      .customSelect(
        '''
          SELECT b.id, b.media_id, ${bodyOwner('b', 'f')} AS owner FROM bodies b
          LEFT JOIN faces f ON f.id = b.face_id
          WHERE b.id IN (?1, ?2) AND b.kind = 'person' AND b.hidden = 0
            AND b.ownership IS NOT 'none' AND b.media_id IS NOT NULL
            AND NOT EXISTS (SELECT 1 FROM body_distinct d WHERE
              (d.body_a = ?1 AND d.body_b = ?2) OR (d.body_a = ?2 AND d.body_b = ?1))
            AND NOT ${bodyConflictWithPerson('b.id', '?3')}
            AND NOT ${bodySharesFrameWithPerson('b.id', '?3')}
            AND NOT EXISTS (SELECT 1 FROM body_rejections r WHERE r.body_id = b.id AND r.person_id = ?3)
        ''',
        variables: [
          Variable.withInt(a),
          Variable.withInt(b),
          Variable<int>(personId),
        ],
      )
      .get();

  Future<void> confirmBodyAppearance(int bodyId, int personId) =>
      _db.transaction(() async {
        final rows = await _confirmableBodies(bodyId, bodyId, personId);
        if (rows.isNotEmpty &&
            rows.single.readNullable<int>('owner') == null &&
            (await person(personId))?.kind == 'person') {
          await linkBody(bodyId, personId);
        }
      });

  /// Confirm just the two compared appearances. Recheck their current owners
  /// inside the transaction because grouping can run while the picker is open.
  Future<bool> confirmBodyPair(
    int a,
    int b, {
    int? personId,
    String? newName,
  }) => _db.transaction(() async {
    final rows = await _confirmableBodies(a, b, personId);
    if (rows.length != 2 ||
        rows.first.read<int>('media_id') == rows.last.read<int>('media_id')) {
      return false;
    }
    if (rows.any(
      (r) =>
          r.readNullable<int>('owner') != null &&
          r.readNullable<int>('owner') != personId,
    )) {
      return false;
    }
    if (personId != null && (await person(personId))?.kind != 'person') {
      return false;
    }
    final target = personId ?? await createPerson(name: newName);
    for (final row in rows) {
      if (row.readNullable<int>('owner') == null) {
        await linkBody(row.read<int>('id'), target);
      }
    }
    return true;
  });

  /// "This body is that person" (made by hand, so regrouping never undoes it).
  Future<void> linkBody(int bodyId, int personId) => _db.transaction(() async {
    await (_db.update(_db.bodies)..where((b) => b.id.equals(bodyId))).write(
      BodiesCompanion(
        personId: Value(personId),
        linkMethod: const Value('manual'),
        linkConfidence: const Value(null),
      ),
    );
    await (_db.delete(
      _db.reviewBodyLinks,
    )..where((l) => l.bodyId.equals(bodyId))).go();
    await _db.customUpdate(
      'DELETE FROM body_rejections WHERE body_id = ? AND person_id = ?',
      variables: [Variable.withInt(bodyId), Variable.withInt(personId)],
      updates: {_db.bodyRejections},
    );
    await _requestGrouping();
  });

  /// "This body is not that person": remembered, so outfit matching does not suggest it again.
  Future<void> rejectBody(int bodyId, {int? personId}) => _db.transaction(
    () async {
      final body = await this.body(bodyId);
      if (body == null) return;
      final pid = personId ?? body.personId;
      if (pid == null) return;
      await _db
          .into(_db.bodyRejections)
          .insert(
            BodyRejectionsCompanion.insert(bodyId: bodyId, personId: pid),
            mode: InsertMode.insertOrIgnore,
          );
      final row = await (_db.select(
        _db.bodies,
      )..where((b) => b.id.equals(bodyId))).getSingle();
      if (row.personId == pid) {
        await (_db.update(_db.bodies)..where((b) => b.id.equals(bodyId))).write(
          const BodiesCompanion(
            personId: Value(null),
            linkMethod: Value(null),
            linkConfidence: Value(null),
          ),
        );
      }
      if (row.faceId != null) {
        final face = await (_db.select(
          _db.faces,
        )..where((f) => f.id.equals(row.faceId!))).getSingleOrNull();
        if (face?.personId == pid) {
          // the face stays, it just is not this body's face
          await (_db.update(_db.bodies)..where((b) => b.id.equals(bodyId)))
              .write(const BodiesCompanion(faceId: Value(null)));
        }
      }
      await (_db.delete(
        _db.reviewBodyLinks,
      )..where((l) => l.bodyId.equals(bodyId))).go();
    },
  );

  /// The crop of a person's cover, resolved to a file.
  Future<String?> avatarOf(int personId) async =>
      (await person(personId))?.avatarCropPath;

  Future<Future<void> Function()> setPersonFlags(
    Iterable<int> ids, {
    bool? hidden,
    bool? favorite,
    bool? pinned,
    bool? groupingLocked,
  }) async {
    final before = <PersonRow>[];
    await _db.transaction(() async {
      for (final chunk in _chunks(ids)) {
        before.addAll(
          await (_db.select(_db.persons)..where((p) => p.id.isIn(chunk))).get(),
        );
        await (_db.update(_db.persons)..where((p) => p.id.isIn(chunk))).write(
          PersonsCompanion(
            hidden: hidden == null ? const Value.absent() : Value(hidden),
            favorite: favorite == null ? const Value.absent() : Value(favorite),
            pinned: pinned == null ? const Value.absent() : Value(pinned),
            groupingLocked: groupingLocked == null
                ? const Value.absent()
                : Value(groupingLocked),
          ),
        );
      }
    });
    return () => _db.transaction(() async {
      for (final p in before) {
        await (_db.update(_db.persons)..where((r) => r.id.equals(p.id))).write(
          PersonsCompanion(
            hidden: hidden == null ? const Value.absent() : Value(p.hidden),
            favorite: favorite == null
                ? const Value.absent()
                : Value(p.favorite),
            pinned: pinned == null ? const Value.absent() : Value(p.pinned),
            groupingLocked: groupingLocked == null
                ? const Value.absent()
                : Value(p.groupingLocked),
          ),
        );
      }
    });
  }

  Future<Future<void> Function()> setFacesHidden(
    Iterable<int> ids,
    bool hidden,
  ) async {
    final before = await facesByIds(ids);
    await _db.transaction(() async {
      for (final chunk in _chunks(ids)) {
        await (_db.update(_db.faces)..where((f) => f.id.isIn(chunk))).write(
          FacesCompanion(hidden: Value(hidden)),
        );
      }
    });
    return () => _db.transaction(() async {
      for (final f in before) {
        await (_db.update(_db.faces)..where((r) => r.id.equals(f.id))).write(
          FacesCompanion(hidden: Value(f.hidden)),
        );
      }
    });
  }

  Future<List<FaceItem>> personFaces(int personId) =>
      watchFaces(personId).first;

  /// Read a bounded set of reference faces without loading the album.
  Future<List<FaceItem>> reviewReferenceFaces(
    int personId,
    int offset, {
    int limit = 2,
  }) async {
    final rows = await _db
        .customSelect(
          '''
      SELECT $_faceCols FROM faces
      WHERE person_id = ? AND hidden = 0
        AND NOT EXISTS (SELECT 1 FROM review_doubtful d WHERE d.face_id = faces.id)
      ORDER BY quality_score DESC, id LIMIT ? OFFSET ?
      ''',
          variables: [
            Variable.withInt(personId),
            Variable.withInt(limit),
            Variable.withInt(offset),
          ],
          readsFrom: {_db.faces, _db.reviewDoubtful},
        )
        .get();
    return rows.map(_face).toList();
  }

  Future<List<int>> visiblePersonFaceIds(int personId) async {
    final rows = await _db
        .customSelect(
          'SELECT id FROM faces WHERE person_id = ? AND hidden = 0 ORDER BY quality_score DESC, id',
          variables: [Variable.withInt(personId)],
          readsFrom: {_db.faces},
        )
        .get();
    return [for (final row in rows) row.read<int>('id')];
  }

  Future<void> clearAssignments(Iterable<int> ids) => _db.transaction(() async {
    for (final chunk in _chunks(ids)) {
      await _clearDerivedBodyLinks(chunk);
      await (_db.update(_db.faces)..where((f) => f.id.isIn(chunk))).write(
        const FacesCompanion(
          personId: Value(null),
          reviewDismissed: Value(false),
        ),
      );
      await (_db.delete(
        _db.reviewMatches,
      )..where((m) => m.faceId.isIn(chunk))).go();
      await (_db.delete(
        _db.faceConfirmations,
      )..where((c) => c.faceId.isIn(chunk))).go();
      await (_db.delete(
        _db.reviewDoubtful,
      )..where((d) => d.faceId.isIn(chunk))).go();
    }
  });

  Future<void> bestCover(int id) async => _setBestAvatar(
    id,
    (await personFaces(id)).where((f) => !f.hidden).map((f) => f.id),
  );

  Future<void> deletePeople(Iterable<int> ids) => _db.transaction(() async {
    for (final id in ids.toSet()) {
      await deletePerson(id);
    }
  });

  Future<void> mergeMany(
    Iterable<int> ids,
    int targetId, {
    String? name,
    int? coverFaceId,
    bool allowSharedFrames = false,
    bool requestFeedback = true,
  }) async {
    final sources = ids.toSet()..remove(targetId);
    final named = await _db.transaction(() async {
      if (await person(targetId) == null) {
        throw StateError('The target person no longer exists.');
      }
      for (final id in sources) {
        await _mergePeople(
          sourceId: id,
          targetId: targetId,
          allowSharedFrames: allowSharedFrames,
        );
      }
      final named = name != null && await _writePersonName(targetId, name);
      if (coverFaceId != null) await setAvatar(targetId, coverFaceId);
      if (requestFeedback && sources.isNotEmpty) await _requestGrouping();
      return named;
    });
    if (kind == 'person' && (sources.isNotEmpty || named)) {
      await autoOrganizer?.enqueuePersonGroup(targetId);
    }
  }

  Future<List<FaceItem>> availableFaces({int? excludePersonId}) async {
    final rows = await _db
        .customSelect(
          'SELECT id FROM faces WHERE hidden = 0 AND kind = ? ${excludePersonId == null ? '' : 'AND (person_id IS NULL OR person_id != ?)'} ORDER BY quality_score DESC',
          variables: [
            Variable.withString(kind),
            if (excludePersonId != null) Variable.withInt(excludePersonId),
          ],
        )
        .get();
    return facesByIds(rows.map((r) => r.read<int>('id')));
  }

  Future<int> splitFaces(int sourceId, Iterable<int> faces, String? name) =>
      _db.transaction(() async {
        final id = await createPerson(name: name, faceIds: faces);
        await rejectFaces(faces, fromPersonId: sourceId);
        await markDistinct(sourceId, id);
        return id;
      });

  Future<int?> faceTimestamp(int id) async => (await (_db.select(
    _db.faces,
  )..where((f) => f.id.equals(id))).getSingleOrNull())?.timestampMs;

  Future<Map<String, Object?>> faceDetails(int id) async {
    final row = await (_db.select(
      _db.faces,
    )..where((f) => f.id.equals(id))).getSingle();
    return {
      'Face': row.id,
      'Person': row.personId,
      'Media': row.mediaId,
      'Timestamp (ms)': row.timestampMs,
      'Frame': row.frameNumber,
      'Quality': row.qualityScore,
      'Detection confidence': row.detScore,
      'Face size (px)': row.facePx,
      'Sharpness': row.sharpness,
      'Yaw': row.yaw,
      'Pitch': row.pitch,
      'Roll': row.roll,
      'Model': row.modelId,
      'Hidden': row.hidden,
    };
  }

  Future<Map<String, Object?>> personDetails(int id) async {
    final rows = await _db
        .customSelect(
          '''
      SELECT COUNT(DISTINCT m.id) AS media_count,
      COUNT(DISTINCT CASE WHEN m.kind = 'photo' THEN m.id END) AS photos,
      COUNT(DISTINCT CASE WHEN m.kind = 'video' THEN m.id END) AS videos,
      MIN(m.taken_at) AS first_seen, MAX(m.taken_at) AS last_seen
      FROM media m JOIN media_detections d ON d.media_id = m.id
      JOIN faces f ON d.kind = 'f' AND d.ref_id = f.id WHERE f.person_id = ?
    ''',
          variables: [Variable.withInt(id)],
        )
        .getSingle();
    final p = await person(id);
    return {'Person': id, 'Name': p?.name, 'Faces': p?.faceCount, ...rows.data};
  }

  Future<List<(FaceItem, double)>> similarFaces(int id) async {
    final source = await (_db.select(
      _db.faces,
    )..where((f) => f.id.equals(id))).getSingle();
    final rows =
        await (_db.select(_db.faces)..where(
              (f) =>
                  f.modelId.equals(source.modelId) &
                  f.id.equals(id).not() &
                  f.hidden.equals(false),
            ))
            .get();
    final data = [
      (id, source.embedding),
      for (final r in rows) (r.id, r.embedding),
    ];
    final hits = await Isolate.run(() {
      final query = vectorFromBlob(data.first.$2);
      final scores = <(int, double)>[];
      for (final (key, blob) in data.skip(1)) {
        final vector = vectorFromBlob(blob);
        var score = 0.0;
        for (var i = 0; i < query.length; i++) {
          score += query[i] * vector[i];
        }
        scores.add((key, score));
      }
      scores.sort((a, b) => b.$2.compareTo(a.$2));
      return scores.take(50).toList();
    });
    final faces = {
      for (final f in await facesByIds(hits.map((h) => h.$1))) f.id: f,
    };
    return [
      for (final h in hits)
        if (faces.containsKey(h.$1)) (faces[h.$1]!, h.$2),
    ];
  }

  /// Faces' ids of a review group stored as JSON.
  static List<int> decodeFaceIds(String json) => [
    for (final v in jsonDecode(json) as List) v as int,
  ];
}
