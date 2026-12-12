import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart';

import '../api/dtos/grouping.dart';
import '../../domain/grouping/identity_constraints.dart';
import '../../domain/grouping/identity_evidence.dart';
import '../db/app_database.dart';
import 'people_repository.dart';
import 'review_questions.dart';

class ReviewMatchFace {
  const ReviewMatchFace({
    required this.faceId,
    required this.cropPath,
    required this.score,
    required this.decision,
    this.margin = 0.1,
    this.quality = 1,
    this.facePx = 0,
  });

  final int faceId;
  final String? cropPath;
  final double score;
  final String decision; // auto | suggest
  final double margin;
  final double quality;
  final double facePx;
}

/// "These faces look like Sara" - the Matches tab.
class ReviewMatchGroup {
  const ReviewMatchGroup({required this.person, required this.faces});

  final PersonSummary person;
  final List<ReviewMatchFace> faces;
}

class ReviewGroupFace {
  const ReviewGroupFace({
    required this.faceId,
    required this.cropPath,
    required this.quality,
  });

  final int faceId;
  final String? cropPath;
  final double quality;
}

/// "These faces look like one new person" - the New groups tab.
class ReviewGroupItem {
  const ReviewGroupItem({
    required this.id,
    required this.faces,
    required this.cohesion,
    required this.quality,
  });

  final int id;
  final List<ReviewGroupFace> faces;
  final double cohesion;
  final double quality;
}

/// "These two may be the same person" - the Duplicates tab.
class ReviewDuplicateItem {
  const ReviewDuplicateItem({
    required this.a,
    required this.b,
    required this.score,
  });

  final PersonSummary a;
  final PersonSummary b;
  final double score;
}

/// "This body wears the same outfit as Sara" - the Outfit links tab.
class ReviewBodyLinkItem {
  const ReviewBodyLinkItem({
    required this.bodyId,
    required this.mediaId,
    required this.cropPath,
    required this.person,
    required this.method,
    required this.confidence,
  });

  final int bodyId;
  final int? mediaId;
  final String? cropPath;
  final PersonSummary person;
  final String method;
  final double confidence;
}

/// A face already on a person that the audit doubts.
class ReviewDoubtfulFace {
  const ReviewDoubtfulFace({
    required this.faceId,
    required this.cropPath,
    required this.score,
    this.suggested,
  });

  final int faceId;
  final String? cropPath;

  /// How much it looks like the person's core (low = most doubtful).
  final double score;

  /// Another person it fits better, when there is one.
  final PersonSummary? suggested;
}

/// "Are you sure these are Sara?" - a batch of her most doubtful faces. A person with more doubtful
/// faces than [chunkSize] is several questions, worst first.
class ReviewDoubtfulItem {
  const ReviewDoubtfulItem({
    required this.person,
    required this.faces,
    required this.remaining,
  });

  /// Faces per question: a screenful you can scan at once.
  static const chunkSize = 24;

  final PersonSummary person;
  final List<ReviewDoubtfulFace> faces;

  /// Doubtful faces of this person in all (this batch included).
  final int remaining;

  double get averageScore =>
      faces.fold<double>(0, (s, f) => s + f.score) / faces.length;
}

class ReviewCounts {
  const ReviewCounts({
    this.matches = 0,
    this.groups = 0,
    this.duplicates = 0,
    this.bodyLinks = 0,
    this.doubtful = 0,
    this.decisions,
  });

  final int matches; // faces
  final int groups;
  final int duplicates;
  final int bodyLinks;
  final int doubtful; // faces on a person that the audit doubts
  final int? decisions;

  /// "N need a decision".
  int get total => decisions ?? rawTotal;
  int get rawTotal => matches + groups + duplicates + bodyLinks + doubtful;

  @override
  bool operator ==(Object other) =>
      other is ReviewCounts &&
      other.matches == matches &&
      other.groups == groups &&
      other.duplicates == duplicates &&
      other.bodyLinks == bodyLinks &&
      other.doubtful == doubtful &&
      other.decisions == decisions;

  @override
  int get hashCode =>
      Object.hash(matches, groups, duplicates, bodyLinks, doubtful, decisions);
}

/// The PC's last review plan (round 3 of the grouping run), kept on the phone.
class ReviewRepository {
  ReviewRepository(this._db, this._people);

  final AppDatabase _db;
  final PeopleRepository _people;

  /// 'person' or 'character': each kind has its own review plan, stored side by side.
  String get kind => _people.kind;

  Stream<void> _changes(Iterable<ResultSetImplementation>? tables) => _db
      .tableUpdates(
        TableUpdateQuery.onAllTables(
          tables ??
              [
                _db.reviewMatches,
                _db.reviewGroups,
                _db.reviewDuplicates,
                _db.reviewBodyLinks,
                _db.reviewDoubtful,
                _db.faceConfirmations,
                _db.faces,
                _db.persons,
                _db.bodies,
                _db.faceRejections,
                _db.bodyRejections,
                _db.personDistinct,
                _db.reviewSnoozes,
              ],
        ),
      )
      .map((_) {});

  // Subscribe before the first read. Updates arriving during a read collapse into
  // one fresh read, instead of queuing a full backlog reload for every event.
  Stream<T> _watch<T>(
    Future<T> Function() read, {
    Iterable<ResultSetImplementation>? tables,
  }) => Stream<T>.multi((sink) {
    var active = true;
    var reading = false;
    var dirty = true;
    Future<void> refresh() async {
      if (reading) return;
      reading = true;
      try {
        while (active && dirty) {
          dirty = false;
          try {
            final value = await read();
            if (active) sink.add(value);
          } catch (error, stack) {
            if (active) sink.addError(error, stack);
          }
        }
      } finally {
        reading = false;
      }
    }

    final subscription = _changes(tables).listen((_) {
      dirty = true;
      unawaited(refresh());
    });
    sink.onCancel = () {
      active = false;
      return subscription.cancel();
    };
    unawaited(refresh());
  });

  /// Replaces the stored suggestions (one transaction). Suggestions about things that no longer
  /// exist (a face assigned meanwhile, a deleted person) are dropped.
  Future<void> replaceAll(
    GroupingPlanResponse review,
  ) => _db.transaction(() async {
    final own = [Variable.withString(kind)];
    await _db.customUpdate(
      'DELETE FROM review_matches WHERE face_id IN (SELECT id FROM faces WHERE kind = ?)',
      variables: own,
      updates: {_db.reviewMatches},
    );
    await (_db.delete(
      _db.reviewGroups,
    )..where((g) => g.kind.equals(kind))).go();
    await _db.customUpdate(
      'DELETE FROM review_duplicates WHERE person_a IN (SELECT id FROM persons WHERE kind = ?)',
      variables: own,
      updates: {_db.reviewDuplicates},
    );
    await _db.customUpdate(
      'DELETE FROM review_body_links WHERE body_id IN (SELECT id FROM bodies WHERE kind = ?)',
      variables: own,
      updates: {_db.reviewBodyLinks},
    );

    final persons = {
      for (final r
          in await _db
              .customSelect(
                'SELECT id FROM persons WHERE kind = ?',
                variables: own,
                readsFrom: {_db.persons},
              )
              .get())
        r.read<int>('id'),
    };
    final unassigned = {
      for (final r
          in await _db
              .customSelect(
                'SELECT id FROM faces WHERE person_id IS NULL AND review_dismissed = 0 AND kind = ?',
                variables: own,
                readsFrom: {_db.faces},
              )
              .get())
        r.read<int>('id'),
    };
    final bodies = {
      for (final r
          in await _db
              .customSelect(
                "SELECT id FROM bodies WHERE kind = ? AND face_id IS NULL AND link_method IS NOT 'manual'",
                variables: own,
                readsFrom: {_db.bodies},
              )
              .get())
        r.read<int>('id'),
    };
    final rejected = {
      for (final row in await _db.select(_db.faceRejections).get())
        '${row.faceId}:${row.personId}',
    };
    final distinct = {
      for (final row in await _db.select(_db.personDistinct).get())
        '${row.personA}:${row.personB}',
    };
    final rejectedBodies = {
      for (final row in await _db.select(_db.bodyRejections).get())
        '${row.bodyId}:${row.personId}',
    };

    await _db.batch((b) {
      b.insertAll(_db.reviewMatches, [
        for (final a in review.assignments)
          if (persons.contains(a.personId) &&
              unassigned.contains(a.faceId) &&
              !rejected.contains('${a.faceId}:${a.personId}'))
            ReviewMatchesCompanion.insert(
              faceId: Value(a.faceId),
              personId: a.personId,
              score: a.score,
              margin: a.margin,
              decision: a.decision,
            ),
      ], mode: InsertMode.insertOrReplace);
      b.insertAll(_db.reviewGroups, [
        for (final g in review.groups)
          if (g.faceIds.any(unassigned.contains))
            ReviewGroupsCompanion.insert(
              faceIds: jsonEncode(
                g.faceIds.where(unassigned.contains).toList(),
              ),
              cohesion: g.cohesion,
              quality: g.quality,
              autoCreate: Value(g.autoCreate),
              kind: Value(kind),
            ),
      ]);
      b.insertAll(_db.reviewDuplicates, [
        for (final d in review.duplicates)
          if (persons.contains(d.personA) &&
              persons.contains(d.personB) &&
              !distinct.contains(
                '${d.personA < d.personB ? d.personA : d.personB}:${d.personA < d.personB ? d.personB : d.personA}',
              ))
            ReviewDuplicatesCompanion.insert(
              personA: d.personA < d.personB ? d.personA : d.personB,
              personB: d.personA < d.personB ? d.personB : d.personA,
              score: d.score,
            ),
      ], mode: InsertMode.insertOrReplace);
      b.insertAll(_db.reviewBodyLinks, [
        for (final l in review.bodyLinks)
          if (!l.isAuto &&
              !isClothingOnlyLink(l.method) &&
              persons.contains(l.personId) &&
              bodies.contains(l.bodyId) &&
              !rejectedBodies.contains('${l.bodyId}:${l.personId}'))
            ReviewBodyLinksCompanion.insert(
              bodyId: Value(l.bodyId),
              personId: l.personId,
              method: l.method,
              confidence: l.confidence,
            ),
      ], mode: InsertMode.insertOrReplace);
    });
  });

  // ---- reading --------------------------------------------------------------------

  /// Counts describe the same grouped, actionable questions shown by quick
  /// review. Raw tab counts remain available for inspecting deferred evidence.
  Future<ReviewCounts> counts({
    bool focusMode = false,
    int focusMinFaces = 5,
  }) async {
    final lists = await _readLists();
    return ReviewCounts(
      matches: lists.matches.fold(0, (n, g) => n + g.faces.length),
      groups: lists.groups.length,
      duplicates: lists.duplicates.length,
      bodyLinks: lists.outfits.length,
      doubtful: lists.doubtful.fold(0, (n, g) => n + g.faces.length),
      decisions: _questionsFrom(
        lists,
        focusMode: focusMode,
        focusMinFaces: focusMinFaces,
      ).length,
    );
  }

  Stream<ReviewCounts> watchCounts({
    bool focusMode = false,
    int focusMinFaces = 5,
  }) =>
      _watch(() => counts(focusMode: focusMode, focusMinFaces: focusMinFaces));

  Stream<List<ReviewMatchGroup>> watchMatches() => _watch(() => matches());

  String _matchCandidates({required bool forPerson}) =>
      '''
    FROM review_matches m JOIN faces f ON f.id = m.face_id
    WHERE f.person_id IS NULL AND f.review_dismissed = 0 AND f.kind = ?
      ${forPerson ? 'AND m.person_id = ?' : ''}
      AND f.hidden = 0 AND (f.ownership IS NULL OR f.ownership != 'none')
      AND EXISTS (SELECT 1 FROM persons p WHERE p.id = m.person_id AND p.hidden = 0 AND p.grouping_locked = 0)
      AND NOT EXISTS (SELECT 1 FROM face_rejections r WHERE r.face_id = f.id AND r.person_id = m.person_id)
  ''';

  Future<List<ReviewMatchGroup>> matches({
    Map<int, PersonSummary>? peopleById,
    int? personId,
  }) async {
    final people =
        peopleById ?? {for (final p in await _people.people()) p.id: p};
    final rows = await _db
        .customSelect(
          '''
          SELECT m.face_id, m.person_id, m.score, m.margin, m.decision, f.quality_score, f.face_px, f.crop_path, f.track_id
          ${_matchCandidates(forPerson: personId != null)}
          ORDER BY m.person_id, m.score DESC, f.quality_score DESC, m.face_id
          ''',
          variables: [
            Variable.withString(kind),
            if (personId != null) Variable.withInt(personId),
          ],
          readsFrom: {_db.reviewMatches, _db.faces, _db.faceRejections},
        )
        .get();
    final byPerson = <int, List<ReviewMatchFace>>{};
    final shown =
        <String>{}; // person:track - the best-scoring face stands for its track
    for (final r in rows) {
      final track = r.readNullable<int>('track_id');
      if (track != null && !shown.add('${r.read<int>('person_id')}:$track')) {
        continue;
      }
      byPerson
          .putIfAbsent(r.read<int>('person_id'), () => [])
          .add(
            ReviewMatchFace(
              faceId: r.read<int>('face_id'),
              cropPath: r.readNullable<String>('crop_path'),
              score: r.read<double>('score'),
              decision: r.read<String>('decision'),
              margin: r.read<double>('margin'),
              quality: r.read<double>('quality_score'),
              facePx: r.read<double>('face_px'),
            ),
          );
    }
    final out = [
      for (final e in byPerson.entries)
        if (people[e.key] != null)
          ReviewMatchGroup(person: people[e.key]!, faces: e.value),
    ]..sort((a, b) => b.faces.length.compareTo(a.faces.length));
    return out;
  }

  Stream<List<ReviewGroupItem>> watchGroups() => _watch(() => groupItems());

  /// Groups whose faces are still unsorted (a face sorted since the plan was made drops out).
  Future<List<ReviewGroupItem>> groupItems() async {
    final rows = await (_db.select(
      _db.reviewGroups,
    )..where((g) => g.kind.equals(kind))).get();
    if (rows.isEmpty) return const [];
    final faces = <int, ReviewGroupFace>{};
    final all = rows
        .expand((r) => PeopleRepository.decodeFaceIds(r.faceIds))
        .toSet();
    for (final f in await _people.facesByIds(all)) {
      if (f.personId == null && !f.dismissed && !f.hidden) {
        faces[f.id] = ReviewGroupFace(
          faceId: f.id,
          cropPath: f.cropPath,
          quality: f.quality,
        );
      }
    }
    final tracks = await _trackOf(faces.keys);
    final out = <ReviewGroupItem>[];
    for (final r in rows) {
      final best =
          <
            Object,
            ReviewGroupFace
          >{}; // track (or the face itself) -> best face
      for (final id in PeopleRepository.decodeFaceIds(r.faceIds)) {
        final face = faces[id];
        if (face == null) continue;
        final key = tracks[id] ?? 'f$id';
        if (best[key] == null || face.quality > best[key]!.quality) {
          best[key] = face;
        }
      }
      final list = best.values.toList();
      if (list.isNotEmpty) {
        out.add(
          ReviewGroupItem(
            id: r.id,
            faces: list,
            cohesion: r.cohesion,
            quality: r.quality,
          ),
        );
      }
    }
    return out;
  }

  Stream<List<ReviewDuplicateItem>> watchDuplicates() =>
      _watch(() => duplicates());

  Stream<List<ReviewDuplicateItem>> watchDuplicatesFor(int personId) => _watch(
    () => duplicates(personId: personId),
    tables: [
      _db.reviewDuplicates,
      _db.personDistinct,
      _db.persons,
      _db.faces,
      _db.identityGroups,
    ],
  );

  Future<List<ReviewDuplicateItem>> duplicates({
    Map<int, PersonSummary>? peopleById,
    int? personId,
  }) async {
    final rows = await _db
        .customSelect(
          '''
      SELECT d.person_a, d.person_b, d.score FROM review_duplicates d
      WHERE NOT EXISTS (
        SELECT 1 FROM person_distinct x
        WHERE x.person_a = d.person_a AND x.person_b = d.person_b
      )
      ${personId == null ? '' : 'AND (d.person_a = ?1 OR d.person_b = ?1)'}
      ORDER BY d.score DESC
      ''',
          variables: [if (personId != null) Variable.withInt(personId)],
          readsFrom: {_db.reviewDuplicates, _db.personDistinct},
        )
        .get();
    if (rows.isEmpty) return const [];
    final ids = {
      for (final row in rows) ...[
        row.read<int>('person_a'),
        row.read<int>('person_b'),
      ],
    };
    final people = peopleById ?? await _people.peopleByIds(ids);
    return [
      for (final r in rows)
        if (people[r.read<int>('person_a')]?.kind == kind &&
            people[r.read<int>('person_b')]?.kind == kind)
          ReviewDuplicateItem(
            a: people[r.read<int>('person_a')]!,
            b: people[r.read<int>('person_b')]!,
            score: r.read<double>('score'),
          ),
    ];
  }

  /// The PC's score for a pair, if it flagged it.
  Future<double?> duplicateScore(int a, int b) async {
    if (await _people.areDistinct(a, b)) return null;
    final x = a < b ? a : b;
    final y = a < b ? b : a;
    final row =
        await (_db.select(_db.reviewDuplicates)
              ..where((d) => d.personA.equals(x) & d.personB.equals(y)))
            .getSingleOrNull();
    return row?.score;
  }

  Stream<List<ReviewBodyLinkItem>> watchBodyLinks() =>
      _watch(() => bodyLinks());

  String _bodyLinkCandidates({required bool forPerson}) =>
      '''
    FROM review_body_links l JOIN bodies b ON b.id = l.body_id
    LEFT JOIN faces f ON f.id = b.face_id
    WHERE f.person_id IS NULL AND b.person_id IS NULL AND b.kind = ?
      ${forPerson ? 'AND l.person_id = ?' : ''}
      AND l.method NOT IN ('appearance', 'event_outfit')
      AND b.hidden = 0 AND (b.ownership IS NULL OR b.ownership != 'none')
      AND NOT EXISTS (SELECT 1 FROM body_rejections r WHERE r.body_id = b.id AND r.person_id = l.person_id)
      AND NOT ${bodyConflictWithPerson('b.id', 'l.person_id')}
      AND NOT ${bodySharesFrameWithPerson('b.id', 'l.person_id')}
  ''';

  Future<List<ReviewBodyLinkItem>> bodyLinks({
    Map<int, PersonSummary>? peopleById,
    int? personId,
  }) async {
    final people =
        peopleById ?? {for (final p in await _people.people()) p.id: p};
    final rows = await _db
        .customSelect(
          '''
          SELECT l.body_id, l.person_id, l.method, l.confidence, b.media_id, b.crop_path, b.track_id
          ${_bodyLinkCandidates(forPerson: personId != null)}
          ORDER BY l.confidence DESC
          ''',
          variables: [
            Variable.withString(kind),
            if (personId != null) Variable.withInt(personId),
          ],
          readsFrom: {_db.reviewBodyLinks, _db.bodies, _db.faces},
        )
        .get();
    final shown = <String>{};
    return [
      for (final r in rows)
        if (people[r.read<int>('person_id')] != null &&
            (r.readNullable<int>('track_id') == null ||
                shown.add(
                  '${r.read<int>('person_id')}:${r.read<int>('track_id')}',
                )))
          ReviewBodyLinkItem(
            bodyId: r.read<int>('body_id'),
            mediaId: r.readNullable<int>('media_id'),
            cropPath: r.readNullable<String>('crop_path'),
            person: people[r.read<int>('person_id')]!,
            method: r.read<String>('method'),
            confidence: r.read<double>('confidence'),
          ),
    ];
  }

  /// Match suggestions for one person (the Suggestions tab of their page).
  Future<List<ReviewMatchFace>> matchesFor(int personId) async {
    final person = await _people.person(personId);
    if (person == null || person.kind != kind) return const [];
    final groups = await matches(
      peopleById: {personId: person},
      personId: personId,
    );
    return groups.isEmpty ? const [] : groups.single.faces;
  }

  Stream<List<ReviewMatchFace>> watchMatchesFor(int personId) => _watch(
    () => matchesFor(personId),
    tables: [_db.reviewMatches, _db.faces, _db.persons, _db.faceRejections],
  );

  String get _matchCountForPersonSql =>
      'SELECT COUNT(*) - COUNT(f.track_id) + COUNT(DISTINCT f.track_id) AS n '
      '${_matchCandidates(forPerson: true)}';

  Stream<int> watchMatchCountFor(int personId) => _db
      .customSelect(
        _matchCountForPersonSql,
        variables: [Variable.withString(kind), Variable.withInt(personId)],
        readsFrom: {
          _db.reviewMatches,
          _db.faces,
          _db.persons,
          _db.faceRejections,
        },
      )
      .watchSingle()
      .map((row) => row.read<int>('n'))
      .distinct();

  /// Count the same eligible items as album review, once per video track.
  Stream<int> watchAlbumCount(int personId) => _db
      .customSelect(
        '''
        SELECT
          ($_matchCountForPersonSql) +
          (SELECT COUNT(*) - COUNT(b.track_id) + COUNT(DISTINCT b.track_id)
           ${_bodyLinkCandidates(forPerson: true)}) AS n
        ''',
        variables: [
          Variable.withString(kind),
          Variable.withInt(personId),
          Variable.withString(kind),
          Variable.withInt(personId),
        ],
        readsFrom: {
          _db.reviewMatches,
          _db.reviewBodyLinks,
          _db.persons,
          _db.faces,
          _db.bodies,
          _db.faceRejections,
          _db.bodyRejections,
          _db.bodyDistinct,
          _db.media,
          _db.mediaDetections,
        },
      )
      .watchSingle()
      .map((row) => row.read<int>('n'))
      .distinct();

  Stream<List<ReviewBodyLinkItem>> watchBodyLinksFor(int personId) => _watch(
    () async {
      final person = await _people.person(personId);
      if (person == null || person.kind != kind) return <ReviewBodyLinkItem>[];
      return bodyLinks(peopleById: {personId: person}, personId: personId);
    },
    tables: [
      _db.reviewBodyLinks,
      _db.bodies,
      _db.faces,
      _db.persons,
      _db.bodyRejections,
      _db.bodyDistinct,
      _db.media,
      _db.mediaDetections,
    ],
  );

  // ---- "are you sure?" ------------------------------------------------------------

  Stream<List<ReviewDoubtfulItem>> watchDoubtful() => _watch(() => doubtful());

  /// Faces on a person that the audit doubts, per person, worst first, in batches of
  /// [ReviewDoubtfulItem.chunkSize]. A face answered since (confirmed, moved, rejected, hidden) is gone.
  Future<List<ReviewDoubtfulItem>> doubtful({
    Map<int, PersonSummary>? peopleById,
  }) async {
    final people =
        peopleById ?? {for (final p in await _people.people()) p.id: p};
    final rows = await _db
        .customSelect(
          '''
          SELECT d.face_id, d.person_id, d.score, f.crop_path,
                 t.id AS suggested_person_id
          FROM review_doubtful d JOIN faces f ON f.id = d.face_id
          LEFT JOIN persons t ON t.id = d.suggested_person_id
            AND t.id != d.person_id AND t.kind = f.kind
            AND t.hidden = 0 AND t.grouping_locked = 0
            AND NOT EXISTS (
              SELECT 1 FROM face_rejections r
              WHERE r.face_id = d.face_id AND r.person_id = t.id
            )
          WHERE f.person_id = d.person_id AND f.hidden = 0 AND f.kind = ?
            AND NOT EXISTS (SELECT 1 FROM face_confirmations c WHERE c.face_id = f.id AND c.person_id = f.person_id)
          ORDER BY d.person_id, d.score ASC, d.face_id
          ''',
          variables: [Variable.withString(kind)],
          readsFrom: {
            _db.reviewDoubtful,
            _db.faces,
            _db.faceConfirmations,
            _db.faceRejections,
            _db.persons,
          },
        )
        .get();
    final byPerson = <int, List<ReviewDoubtfulFace>>{};
    for (final r in rows) {
      final pid = r.read<int>('person_id');
      if (people[pid] == null) continue;
      final suggested = r.readNullable<int>('suggested_person_id');
      byPerson
          .putIfAbsent(pid, () => [])
          .add(
            ReviewDoubtfulFace(
              faceId: r.read<int>('face_id'),
              cropPath: r.readNullable<String>('crop_path'),
              score: r.read<double>('score'),
              suggested: suggested == null ? null : people[suggested],
            ),
          );
    }
    final out = <ReviewDoubtfulItem>[];
    for (final e in byPerson.entries) {
      for (var i = 0; i < e.value.length; i += ReviewDoubtfulItem.chunkSize) {
        out.add(
          ReviewDoubtfulItem(
            person: people[e.key]!,
            faces: e.value.sublist(
              i,
              math.min(i + ReviewDoubtfulItem.chunkSize, e.value.length),
            ),
            remaining: e.value.length,
          ),
        );
      }
    }
    return out;
  }

  /// "Yes, these are her."
  Future<void> confirmDoubtful(Iterable<int> faceIds, int personId) =>
      _people.confirmFaces(faceIds, personId);

  /// "No, these are not her": they leave her, and auto-grouping never puts them back. With
  /// [moveTo], a face the audit found a better home for goes there instead of waiting unsorted.
  Future<void> removeDoubtful(
    Iterable<int> faceIds,
    int personId, {
    Map<int, int> moveTo = const {},
  }) => _db.transaction(() async {
    final requested = faceIds.toSet();
    final ids = [
      for (final f in await _people.facesByIds(requested))
        if (f.personId == personId) f.id,
    ];
    await _people.rejectFaces(ids, fromPersonId: personId);
    final byTarget = <int, List<int>>{};
    for (final id in ids) {
      final to = moveTo[id];
      if (to != null && to != personId) {
        byTarget.putIfAbsent(to, () => []).add(id);
      }
    }
    for (final e in byTarget.entries) {
      final target = await _people.person(e.key);
      if (target != null && target.kind == kind) {
        await _people.assignFaces(e.value, e.key);
      }
    }
  });

  /// Confirms a shown destination while the audit and face assignment still agree.
  Future<int> moveSuggestedFaces({
    required List<int> faceIds,
    required int fromPersonId,
    required int toPersonId,
  }) => _db.transaction(() async {
    if (faceIds.isEmpty || fromPersonId == toPersonId) return 0;
    final target = await _people.person(toPersonId);
    if (target == null ||
        target.kind != kind ||
        target.hidden ||
        target.groupingLocked) {
      return 0;
    }
    final placeholders = List.filled(faceIds.length, '?').join(',');
    final matches = await _db
        .customSelect(
          '''
          SELECT f.id
          FROM faces f JOIN review_doubtful d ON d.face_id = f.id
          WHERE f.id IN ($placeholders)
            AND f.person_id = ? AND d.person_id = f.person_id
            AND d.suggested_person_id = ? AND f.kind = ?
            AND f.hidden = 0 AND f.review_dismissed = 0 AND f.ownership IS NOT 'none'
            AND NOT EXISTS (SELECT 1 FROM face_confirmations c WHERE c.face_id = f.id)
            AND NOT EXISTS (
              SELECT 1 FROM face_rejections r
              WHERE r.face_id = f.id AND r.person_id = d.suggested_person_id
            )
          ''',
          variables: [
            for (final id in faceIds) Variable.withInt(id),
            Variable.withInt(fromPersonId),
            Variable.withInt(toPersonId),
            Variable.withString(kind),
          ],
          readsFrom: {
            _db.faces,
            _db.reviewDoubtful,
            _db.faceConfirmations,
            _db.faceRejections,
          },
        )
        .get();
    final eligible = [for (final row in matches) row.read<int>('id')];
    if (eligible.isEmpty) return 0;
    await _people.rejectFaces(eligible, fromPersonId: fromPersonId);
    await _people.assignFaces(eligible, toPersonId);
    return eligible.length;
  });

  // ---- quick review ---------------------------------------------------------------

  Future<Map<String, ReviewSnooze>> _snoozes() async => {
    for (final r in await _db.select(_db.reviewSnoozes).get())
      r.questionKey: ReviewSnooze(score: r.score, evidence: r.evidence),
  };

  /// One question at a time for the quick review: everything the tabs show, minus "Not sure"
  /// answers that no new evidence has reopened.
  Future<_ReviewLists>? _reading;

  // Counts and cards often subscribe together. Share in-flight reads rather
  // than loading an 18000-item backlog twice. Never retain a stale snapshot.
  Future<_ReviewLists> _readLists() =>
      _reading ??= _loadLists().whenComplete(() => _reading = null);

  Future<_ReviewLists> _loadLists() async {
    final people = {for (final p in await _people.people()) p.id: p};
    return (
      matches: await matches(peopleById: people),
      groups: await groupItems(),
      duplicates: await duplicates(peopleById: people),
      outfits: await bodyLinks(peopleById: people),
      doubtful: await doubtful(peopleById: people),
      snoozes: await _snoozes(),
    );
  }

  List<ReviewQuestion> _questionsFrom(
    _ReviewLists lists, {
    bool includeDeferred = false,
    bool focusMode = false,
    int focusMinFaces = 5,
  }) => buildQuestions(
    matches: lists.matches,
    groups: lists.groups,
    duplicates: lists.duplicates,
    outfits: lists.outfits,
    doubtful: lists.doubtful,
    snoozes: lists.snoozes,
    includeDeferred: includeDeferred,
    focusMode: focusMode,
    focusMinFaces: focusMinFaces,
  );

  Future<List<ReviewQuestion>> questions({
    bool includeDeferred = false,
    bool focusMode = false,
    int focusMinFaces = 5,
  }) async => _questionsFrom(
    await _readLists(),
    includeDeferred: includeDeferred,
    focusMode: focusMode,
    focusMinFaces: focusMinFaces,
  );

  Stream<List<ReviewQuestion>> watchQuestions({
    bool focusMode = false,
    int focusMinFaces = 5,
  }) => _watch(
    () => questions(focusMode: focusMode, focusMinFaces: focusMinFaces),
  );

  // Park the actual members, so regrouping cannot bring the same unresolved
  // matches back under a different batch key. Undo uses the same members.
  List<ReviewQuestion> _snoozeEntries(ReviewQuestion q) => q.isMatchBatch
      ? [for (final f in q.matchFaces) ReviewQuestion.match(q.match!, f)]
      : [q];

  /// "Not sure": park the question on this phone until its score or its faces grow.
  Future<void> snooze(ReviewQuestion q) => _db.transaction(() async {
    for (final entry in _snoozeEntries(q)) {
      await _db
          .into(_db.reviewSnoozes)
          .insertOnConflictUpdate(
            ReviewSnoozesCompanion.insert(
              questionKey: entry.key,
              score: entry.score,
              evidence: entry.evidence,
              snoozedAt: DateTime.now().millisecondsSinceEpoch,
            ),
          );
    }
  });

  Future<void> unsnooze(ReviewQuestion q) =>
      (_db.delete(_db.reviewSnoozes)..where(
            (s) =>
                s.questionKey.isIn(_snoozeEntries(q).map((entry) => entry.key)),
          ))
          .go();

  // ---- decisions ------------------------------------------------------------------

  /// Resolves the visible appearances and their video tracks together. A stale
  /// card preserves newer assignments; explicit checkbox exceptions win.
  Future<void> answerMatchBatch(
    List<int> faceIds,
    int personId, {
    Set<int> excluded = const {},
  }) => _db.transaction(() async {
    final target = await _people.person(personId);
    if (target == null ||
        target.kind != kind ||
        target.hidden ||
        target.groupingLocked) {
      return;
    }
    final skipped = excluded.intersection(faceIds.toSet());
    final selected = faceIds.toSet().difference(skipped);
    final rejectIds = (await expandTracks(
      skipped,
    )).toSet().difference(selected);
    final keepIds = (await expandTracks(
      selected,
      notRejectedBy: personId,
    )).toSet().difference(rejectIds);
    final eligible = await _availableForReview({
      ...keepIds,
      ...rejectIds,
    }, personId);
    // Never expand across a selected exception sharing a track with a kept face.
    final keep = eligible.intersection(keepIds);
    final reject = eligible.intersection(rejectIds);
    if (reject.isNotEmpty) {
      await _people.rejectFaces(reject, fromPersonId: personId);
    }
    if (keep.isNotEmpty) await _people.assignFaces(keep, personId);
  });

  Future<Set<int>> _availableForReview(Set<int> ids, int? personId) async {
    final result = <int>{};
    final list = ids.toList();
    for (var i = 0; i < list.length; i += 500) {
      final chunk = list.sublist(i, math.min(i + 500, list.length));
      final rows =
          await (_db.select(_db.faces)..where(
                (f) =>
                    f.id.isIn(chunk) &
                    f.personId.isNull() &
                    f.hidden.not() &
                    f.reviewDismissed.not() &
                    f.kind.equals(kind) &
                    (f.ownership.isNull() | f.ownership.equals('none').not()),
              ))
              .get();
      final rejected = personId == null
          ? <int>{}
          : {
              for (final row
                  in await (_db.select(_db.faceRejections)..where(
                        (r) =>
                            r.faceId.isIn(chunk) & r.personId.equals(personId),
                      ))
                      .get())
                row.faceId,
            };
      result.addAll(
        rows.where((f) => !rejected.contains(f.id)).map((f) => f.id),
      );
    }
    return result;
  }

  /// Save only the appearances the album showed and the user decided on.
  Future<({int added, int rejected})> answerAlbum({
    required int personId,
    required List<int> faceIds,
    required Set<int> excludedFaces,
    required List<int> bodyIds,
    required Set<int> excludedBodies,
  }) => _db.transaction(() async {
    final person = await _people.person(personId);
    if (person == null || person.kind != kind || person.hidden) {
      return (added: 0, rejected: 0);
    }
    var added = 0, rejected = 0;
    if (faceIds.isNotEmpty) {
      final requested = await _availableForReview(faceIds.toSet(), personId);
      final matched = <int>{};
      final reqList = requested.toList();
      for (var i = 0; i < reqList.length; i += 500) {
        final chunk = reqList.sublist(i, math.min(i + 500, reqList.length));
        final placeholders = List.filled(chunk.length, '?').join(',');
        final rows = await _db
            .customSelect(
              'SELECT face_id FROM review_matches '
              'WHERE person_id = ? AND face_id IN ($placeholders)',
              variables: [
                Variable.withInt(personId),
                for (final id in chunk) Variable.withInt(id),
              ],
              readsFrom: {_db.reviewMatches},
            )
            .get();
        for (final row in rows) {
          matched.add(row.read<int>('face_id'));
        }
      }
      final skipped = matched.intersection(excludedFaces);
      final selected = matched.difference(skipped);
      final rejectIds = (await expandTracks(
        skipped,
      )).toSet().difference(selected);
      final keepIds = (await expandTracks(
        selected,
        notRejectedBy: personId,
      )).toSet().difference(rejectIds);
      final eligible = await _availableForReview({
        ...keepIds,
        ...rejectIds,
      }, personId);
      final keep = eligible.intersection(keepIds);
      final reject = eligible.intersection(rejectIds);
      if (reject.isNotEmpty) {
        await _people.rejectFaces(reject, fromPersonId: personId);
        rejected += reject.length;
      }
      if (keep.isNotEmpty) {
        await _people.assignFaces(keep, personId);
        added += keep.length;
      }
    }
    if (bodyIds.isNotEmpty) {
      final suggestions = await bodyLinks(
        peopleById: {personId: person},
        personId: personId,
      );
      for (final suggestion in suggestions.where(
        (s) => bodyIds.contains(s.bodyId),
      )) {
        final id = suggestion.bodyId;
        if (excludedBodies.contains(id)) {
          for (final trackBodyId in await _expandBodyTrack(id, null)) {
            await _people.rejectBody(trackBodyId, personId: personId);
            rejected++;
          }
        } else {
          for (final trackBodyId in await _expandBodyTrack(id, personId)) {
            final conflict = await _db
                .customSelect(
                  'SELECT ${bodyConflictWithPerson('?1', '?2')} AS conflicts',
                  variables: [
                    Variable.withInt(trackBodyId),
                    Variable.withInt(personId),
                  ],
                )
                .getSingle();
            if (conflict.read<bool>('conflicts')) continue;
            await _people.linkBody(trackBodyId, personId);
            added++;
          }
        }
      }
    }
    return (added: added, rejected: rejected);
  });

  /// Unticked faces are remembered as not this identity, including for new groups.
  Future<int> answerGroup({
    required int groupId,
    required List<int> faceIds,
    Set<int> excluded = const {},
    String? name,
    int? personId,
  }) => _db.transaction(() async {
    final skipped = excluded.intersection(faceIds.toSet());
    final selected = faceIds.toSet().difference(skipped);
    if (selected.isEmpty) throw StateError('Select at least one face');
    final rejected = (await expandTracks(skipped)).toSet().difference(selected);
    final kept = (await expandTracks(
      selected,
      notRejectedBy: personId,
    )).toSet().difference(rejected);
    final available = await _availableForReview({
      ...kept,
      ...rejected,
    }, personId);
    kept.retainAll(available);
    rejected.retainAll(available);
    if (kept.isEmpty) {
      throw StateError(
        'These suggestions have changed. Review the remaining faces.',
      );
    }
    final target =
        personId ?? await _people.createPerson(name: name, faceIds: kept);
    if (rejected.isNotEmpty) {
      await _people.rejectFaces(rejected, fromPersonId: target);
    }
    await _people.assignFaces(kept, target);
    await forgetGroup(groupId);
    return target;
  });

  /// "Add these faces to the person" for a whole Matches card.
  Future<void> acceptMatches(Iterable<int> faceIds, int personId) async =>
      _people.assignFaces(
        await expandTracks(faceIds, notRejectedBy: personId),
        personId,
      );

  Future<void> rejectMatches(Iterable<int> faceIds, int personId) async =>
      _people.rejectFaces(await expandTracks(faceIds), fromPersonId: personId);

  /// A New groups card becomes a person: its faces and the rest of their video tracks.
  Future<int> createPersonFromGroup({
    String? name,
    required Iterable<int> faceIds,
  }) async =>
      _people.createPerson(name: name, faceIds: await expandTracks(faceIds));

  Future<void> assignGroup(Iterable<int> faceIds, int personId) async =>
      _people.assignFaces(
        await expandTracks(faceIds, notRejectedBy: personId),
        personId,
      );

  /// "Ignore": not a person worth keeping / not important. Hides the faces from group suggestions and
  /// from grouping for good, and removes the group. Returns the faces (video tracks included) so the
  /// answer can be undone.
  Future<List<int>> dismissGroup(int groupId) => _db.transaction(() async {
    final row = await (_db.select(
      _db.reviewGroups,
    )..where((g) => g.id.equals(groupId))).getSingleOrNull();
    if (row == null) return const <int>[];
    final ids = await expandTracks(PeopleRepository.decodeFaceIds(row.faceIds));
    await _people.dismissFaces(ids);
    await (_db.delete(
      _db.reviewGroups,
    )..where((g) => g.id.equals(groupId))).go();
    return ids;
  });

  /// "Ignore" for faces the review asked about: they (and the rest of their video tracks) never come
  /// back in Review or in grouping. They stay in the library.
  Future<List<int>> ignoreFaces(Iterable<int> faceIds) async {
    final ids = await expandTracks(faceIds);
    await _people.dismissFaces(ids);
    return ids;
  }

  /// "Ignore" for faces already on a person ("Are you sure these are X?"): they leave her, are never
  /// put back, and are not asked about again.
  Future<List<int>> ignoreDoubtful(Iterable<int> faceIds, int personId) =>
      _db.transaction(() async {
        final ids = faceIds.toList();
        await _people.rejectFaces(ids, fromPersonId: personId);
        await _people.dismissFaces(ids);
        return ids;
      });

  /// Undo of an "Ignore": the faces are unsorted again and Review / grouping consider them.
  Future<void> restoreIgnored(Iterable<int> faceIds) =>
      _people.clearAssignments(faceIds);

  Future<void> forgetGroup(int groupId) =>
      (_db.delete(_db.reviewGroups)..where((g) => g.id.equals(groupId))).go();

  Future<void> acceptBodyLink(int bodyId, int personId) =>
      _db.transaction(() async {
        final suggestion =
            await (_db.select(_db.reviewBodyLinks)..where(
                  (r) => r.bodyId.equals(bodyId) & r.personId.equals(personId),
                ))
                .getSingleOrNull();
        if (suggestion == null) return;
        if (suggestion.method == 'body_reid') {
          await _people.confirmBodyAppearance(bodyId, personId);
          return;
        }
        for (final id in await _expandBodyTrack(bodyId, personId)) {
          await _people.linkBody(id, personId);
        }
      });

  Future<void> rejectBodyLink(int bodyId, int personId) =>
      _db.transaction(() async {
        for (final id in await _expandBodyTrack(bodyId, null)) {
          await _people.rejectBody(id, personId: personId);
        }
      });

  // ---- video tracks ---------------------------------------------------------------

  /// The faces plus the still unsorted faces of their video tracks (a review card shows one
  /// face per track, but the answer is about the whole appearance). `notRejectedBy` leaves out
  /// track faces the user already said are not that person.
  Future<List<int>> expandTracks(
    Iterable<int> faceIds, {
    int? notRejectedBy,
  }) async {
    final ids = faceIds.toSet();
    final tracks = (await _trackOf(ids)).values.toSet().toList();
    for (var i = 0; i < tracks.length; i += 500) {
      final chunk = tracks.sublist(i, math.min(i + 500, tracks.length));
      for (final r
          in await _db
              .customSelect(
                'SELECT id FROM faces WHERE person_id IS NULL AND review_dismissed = 0 AND NOT EXISTS (SELECT 1 FROM face_rejections r WHERE r.face_id = faces.id AND r.person_id IS ?) AND track_id IN (${List.filled(chunk.length, '?').join(',')}) ORDER BY id',
                variables: [
                  Variable<int>(notRejectedBy),
                  for (final t in chunk) Variable.withInt(t),
                ],
                readsFrom: {_db.faces, _db.faceRejections},
              )
              .get()) {
        ids.add(r.read<int>('id'));
      }
    }
    return ids.toList();
  }

  Future<Map<int, int>> _trackOf(Iterable<int> faceIds) async {
    final ids = faceIds.toSet().toList();
    final out = <int, int>{};
    for (var i = 0; i < ids.length; i += 500) {
      final chunk = ids.sublist(i, math.min(i + 500, ids.length));
      for (final r
          in await _db
              .customSelect(
                'SELECT id, track_id FROM faces WHERE track_id IS NOT NULL AND id IN (${List.filled(chunk.length, '?').join(',')})',
                variables: [for (final id in chunk) Variable.withInt(id)],
                readsFrom: {_db.faces},
              )
              .get()) {
        out[r.read<int>('id')] = r.read<int>('track_id');
      }
    }
    return out;
  }

  /// The body plus the unlinked bodies of its video track (minus those already refused for
  /// `notRejectedBy`).
  Future<List<int>> _expandBodyTrack(int bodyId, int? notRejectedBy) async => [
    bodyId,
    for (final r
        in await _db
            .customSelect(
              '''
              SELECT o.id FROM bodies b JOIN bodies o ON o.track_id = b.track_id AND o.id != b.id
              LEFT JOIN faces f ON f.id = o.face_id
              WHERE b.id = ? AND o.person_id IS NULL AND f.person_id IS NULL
                AND NOT EXISTS (SELECT 1 FROM body_rejections r WHERE r.body_id = o.id AND r.person_id IS ?)
              ORDER BY o.id
              ''',
              variables: [
                Variable.withInt(bodyId),
                Variable<int>(notRejectedBy),
              ],
              readsFrom: {_db.bodies, _db.faces, _db.bodyRejections},
            )
            .get())
      r.read<int>('id'),
  ];
}

typedef _ReviewLists = ({
  List<ReviewMatchGroup> matches,
  List<ReviewGroupItem> groups,
  List<ReviewDuplicateItem> duplicates,
  List<ReviewBodyLinkItem> outfits,
  List<ReviewDoubtfulItem> doubtful,
  Map<String, ReviewSnooze> snoozes,
});
