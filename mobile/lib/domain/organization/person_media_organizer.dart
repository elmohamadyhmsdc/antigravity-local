import 'dart:async';

import 'package:drift/drift.dart';

import '../../data/db/app_database.dart';
import '../../data/platform/media_organizer.dart';
import '../../data/repositories/app_settings.dart';
import '../library_action.dart';
import 'folder_routing_policy.dart';

export 'folder_routing_policy.dart'
    show
        FolderBreakdownEntry,
        FolderLayout,
        FolderRoute,
        FolderRouteKind,
        OrganizePlanSummary,
        OrganizeRoutingConfig,
        canOrganizePerson,
        organizationSegment,
        summarizePlanEntries;

class PersonOrganizeItem {
  const PersonOrganizeItem({
    required this.media,
    required this.owners,
    required this.source,
    required this.ownerId,
    required this.sequence,
    required this.request,
    required this.status,
    this.route,
  });

  final MediaRow media;
  final List<PersonRow> owners;
  final OriginalMediaInfo? source;
  final int? ownerId;
  final int sequence;
  final OriginalMediaMove? request;
  final String status;
  final FolderRoute? route;

  bool get canApply =>
      request != null && (status == 'ready' || status == 'already');
}

OrganizePlanSummary summarizeOrganizePlan(List<PersonOrganizeItem> items) =>
    summarizePlanEntries(
      items.map((i) => (status: i.status, targetPath: i.request?.targetPath)),
    );

class PersonMediaOrganizer {
  PersonMediaOrganizer({
    required this.db,
    required this.bridge,
    this.beforeMove,
    this.afterMove,
    this.rootFolder,
    this.runExclusive,
    this.sharedFolderPolicy = SharedFolderPolicy.askManually,
    this.sharedPairMinMedia = 3,
    this.keepOriginalFilenames = false,
    this.routingConfigReader,
  });

  final AppDatabase db;
  final MediaOrganizerBridge bridge;
  final LibraryActionRunner? runExclusive;

  /// Where the person folders go, ending in '/': the top-level 'Your Gallery/' when the app has
  /// "All files access", else [dcimRoot] (Android only lets MediaStore put photos under DCIM/Pictures).
  final Future<String> Function()? rootFolder;
  static const dcimRoot = 'DCIM/Your Gallery/';
  static const topRoot = 'Your Gallery/';
  final Future<void> Function()? beforeMove;
  final FutureOr<void> Function()? afterMove;
  final SharedFolderPolicy sharedFolderPolicy;
  final int sharedPairMinMedia;
  final bool keepOriginalFilenames;
  final Future<OrganizeRoutingConfig> Function()? routingConfigReader;
  bool _busy = false;
  bool get isRunning => _busy;

  Future<OrganizeRoutingConfig> readRoutingConfig({
    SharedFolderPolicy? policyOverride,
    bool? keepOriginalFilenamesOverride,
  }) async {
    final base = await (routingConfigReader?.call() ??
        Future.value(
          OrganizeRoutingConfig(
            policy: sharedFolderPolicy,
            sharedPairMinMedia: sharedPairMinMedia,
            keepOriginalFilenames: keepOriginalFilenames,
          ),
        ));
    return OrganizeRoutingConfig(
      policy: policyOverride ?? base.policy,
      sharedPairMinMedia: base.sharedPairMinMedia,
      keepOriginalFilenames:
          keepOriginalFilenamesOverride ?? base.keepOriginalFilenames,
    );
  }

  Future<int?> pruneEmptyFolders() async {
    final storage = bridge;
    if (storage is! AndroidMediaOrganizer) return null;
    return runExclusive?.call(storage.pruneEmptyFolders) ??
        storage.pruneEmptyFolders();
  }

  /// Detection occurrences cover deduplicated faces in other photos/videos.
  /// Direct rows also support older/imported records without occurrence rows.
  static const _links = '''
    SELECT d.media_id, COALESCE(f.person_id, bf.person_id, b.person_id) AS person_id
    FROM media_detections d LEFT JOIN faces f ON d.kind = 'f' AND f.id = d.ref_id
      AND f.hidden = 0 AND f.ownership IS NOT 'none'
    LEFT JOIN bodies b ON d.kind = 'b' AND b.id = d.ref_id
      AND b.hidden = 0 AND b.ownership IS NOT 'none'
    LEFT JOIN faces bf ON bf.id = b.face_id AND bf.hidden = 0 AND bf.ownership IS NOT 'none'
    UNION SELECT media_id, person_id FROM faces
      WHERE media_id IS NOT NULL AND hidden = 0 AND ownership IS NOT 'none'
    UNION SELECT b.media_id, COALESCE(f.person_id, b.person_id) FROM bodies b
      LEFT JOIN faces f ON f.id = b.face_id AND f.hidden = 0 AND f.ownership IS NOT 'none'
      WHERE b.media_id IS NOT NULL AND b.hidden = 0 AND b.ownership IS NOT 'none'
    ''';

  Future<List<QueryRow>> _linksFor(String column, Iterable<int> ids) async {
    final keys = ids.toSet().toList();
    final result = <QueryRow>[];
    for (var i = 0; i < keys.length; i += 300) {
      final chunk = keys.skip(i).take(300).toList();
      final placeholders = List.filled(chunk.length, '?').join(',');
      result.addAll(
        await db
            .customSelect(
              'SELECT * FROM ($_links) WHERE $column IN ($placeholders)',
              variables: [for (final id in chunk) Variable.withInt(id)],
              readsFrom: {db.mediaDetections, db.faces, db.bodies},
            )
            .get(),
      );
    }
    return result;
  }

  Future<Map<int, Set<int>>> ownersForMedia(Iterable<int> mediaIds) async {
    final owners = <int, Set<int>>{};
    for (final row in await _linksFor('media_id', mediaIds)) {
      final id = row.readNullable<int>('person_id');
      if (id != null) {
        owners.putIfAbsent(row.read<int>('media_id'), () => {}).add(id);
      }
    }
    return owners;
  }

  Future<Set<int>> mediaForPeople(Iterable<int> personIds) async => {
    for (final row in await _linksFor('person_id', personIds))
      row.read<int>('media_id'),
  };

  Future<Set<int>> namedPersonIds() async => {
    for (final row in await db.select(db.persons).get())
      if (canOrganizePerson(row)) row.id,
  };

  Future<FolderLayout> _folders() async => FolderLayout(
    await (rootFolder?.call() ?? Future.value(dcimRoot)),
    await db.select(db.identityGroups).get(),
    await db.select(db.persons).get(),
  );

  Future<Map<String, int>> _pairCountsForScopedMedia(
    Map<int, Set<int>> scopedOwnersByMedia,
    FolderLayout layout,
  ) async {
    final pairPeople = <int>{
      for (final owners in scopedOwnersByMedia.values)
        if (owners.length == 2) ...owners,
    };
    if (pairPeople.isEmpty) return const {};

    final personMediaHits = <int, int>{};
    for (final row in await _linksFor('person_id', pairPeople)) {
      final mediaId = row.read<int>('media_id');
      personMediaHits[mediaId] = (personMediaHits[mediaId] ?? 0) + 1;
    }
    final sharedCandidateMedia = [
      for (final e in personMediaHits.entries)
        if (e.value >= 2) e.key,
    ];
    if (sharedCandidateMedia.isEmpty) return const {};

    final allOwners = await ownersForMedia(sharedCandidateMedia);
    final namedSets = [
      for (final set in allOwners.values)
        [
          for (final id in set)
            if (layout.people.containsKey(id)) id,
        ],
    ];
    return computePairFrequencies(namedSets);
  }

  Future<Map<int, int>> _personFaceCounts() async {
    final rows = await db
        .customSelect(
          'SELECT person_id, COUNT(*) AS cnt FROM faces '
          'WHERE person_id IS NOT NULL AND hidden = 0 '
          "AND ownership IS NOT 'none' GROUP BY person_id",
          readsFrom: {db.faces},
        )
        .get();
    return {
      for (final r in rows) r.read<int>('person_id'): r.read<int>('cnt'),
    };
  }

  Future<Map<int, Map<int, double>>> _faceAreasForMedia(
    Iterable<int> mediaIds,
  ) async {
    final ids = mediaIds.toSet().toList();
    if (ids.isEmpty) return const {};
    final out = <int, Map<int, double>>{};
    for (var i = 0; i < ids.length; i += 300) {
      final chunk = ids.skip(i).take(300).toList();
      final placeholders = List.filled(chunk.length, '?').join(',');
      final rows = await db
          .customSelect(
            'SELECT d.media_id, f.person_id, '
            'MAX(d.w * d.h) AS area '
            'FROM media_detections d '
            "JOIN faces f ON d.kind = 'f' AND f.id = d.ref_id "
            "WHERE d.media_id IN ($placeholders) AND f.person_id IS NOT NULL "
            "AND f.hidden = 0 AND f.ownership IS NOT 'none' "
            'GROUP BY d.media_id, f.person_id '
            'UNION ALL '
            'SELECT media_id, person_id, MAX(bbox_w * bbox_h) AS area '
            'FROM faces WHERE media_id IN ($placeholders) '
            "AND person_id IS NOT NULL AND hidden = 0 AND ownership IS NOT 'none' "
            'GROUP BY media_id, person_id',
            variables: [
              for (final id in chunk) Variable.withInt(id),
              for (final id in chunk) Variable.withInt(id),
            ],
            readsFrom: {db.mediaDetections, db.faces},
          )
          .get();
      for (final row in rows) {
        final mediaId = row.read<int>('media_id');
        final personId = row.read<int>('person_id');
        final area = row.readNullable<double>('area') ?? 0.0;
        final byPerson = out.putIfAbsent(mediaId, () => {});
        if ((byPerson[personId] ?? 0.0) < area) {
          byPerson[personId] = area;
        }
      }
    }
    return out;
  }

  Future<List<PersonOrganizeItem>> plan(
    Set<int> personIds, {
    Map<int, int?> choices = const {},
    Set<int>? mediaIds,
    SharedFolderPolicy? policyOverride,
    bool? keepOriginalFilenamesOverride,
    Map<int, Map<int, double>> faceAreasByMedia = const {},
  }) async {
    if (personIds.isEmpty) return [];
    final layout = await _folders();
    final config = await readRoutingConfig(
      policyOverride: policyOverride,
      keepOriginalFilenamesOverride: keepOriginalFilenamesOverride,
    );
    final requestedPeople = {
      for (final id in personIds)
        if (layout.people[id] != null) id: layout.people[id]!,
    };
    if (requestedPeople.isEmpty) return [];

    final Set<int> targetMediaIds;
    final List<QueryRow> allLinks;
    if (mediaIds == null) {
      final scopedLinks = await _linksFor('person_id', requestedPeople.keys);
      targetMediaIds = {
        for (final link in scopedLinks) link.read<int>('media_id'),
      };
      if (targetMediaIds.isEmpty) return [];
      allLinks = await _linksFor('media_id', targetMediaIds);
    } else {
      if (mediaIds.isEmpty) return [];
      allLinks = await _linksFor('media_id', mediaIds);
      targetMediaIds = {
        for (final link in allLinks)
          if (requestedPeople.containsKey(link.readNullable<int>('person_id')))
            link.read<int>('media_id'),
      };
      if (targetMediaIds.isEmpty) return [];
    }

    // Collect ALL named owners of every planned media item so single-person
    // organization still knows about co-occurring named people.
    final ownersByMedia = <int, Set<int>>{};
    for (final link in allLinks) {
      final person = link.readNullable<int>('person_id');
      final mediaId = link.read<int>('media_id');
      if (!targetMediaIds.contains(mediaId)) continue;
      if (person != null && layout.people.containsKey(person)) {
        ownersByMedia.putIfAbsent(mediaId, () => {}).add(person);
      }
    }
    if (ownersByMedia.isEmpty) return [];

    final media = <MediaRow>[];
    final ids = ownersByMedia.keys.toList();
    for (var i = 0; i < ids.length; i += 300) {
      media.addAll(
        await (db.select(
          db.media,
        )..where((m) => m.id.isIn(ids.skip(i).take(300)))).get(),
      );
    }
    media.sort((a, b) {
      final date = (a.takenAt ?? a.id).compareTo(b.takenAt ?? b.id);
      return date == 0 ? a.id.compareTo(b.id) : date;
    });

    final pairCounts = config.policy == SharedFolderPolicy.smartShared
        ? (mediaIds == null
              ? computePairFrequencies(ownersByMedia.values)
              : await _pairCountsForScopedMedia(ownersByMedia, layout))
        : const <String, int>{};

    final multiOwnerMediaIds = [
      for (final entry in ownersByMedia.entries)
        if (entry.value.length > 1) entry.key,
    ];
    final Map<int, int> personFaceCounts;
    final Map<int, Map<int, double>> resolvedFaceAreas;
    if (config.policy == SharedFolderPolicy.primaryOwner &&
        multiOwnerMediaIds.isNotEmpty) {
      personFaceCounts = await _personFaceCounts();
      final missingAreas = [
        for (final id in multiOwnerMediaIds)
          if (!faceAreasByMedia.containsKey(id)) id,
      ];
      resolvedFaceAreas = {
        ...faceAreasByMedia,
        if (missingAreas.isNotEmpty) ...await _faceAreasForMedia(missingAreas),
      };
    } else {
      personFaceCounts = const {};
      resolvedFaceAreas = faceAreasByMedia;
    }

    final originals = <String, OriginalMediaInfo>{};
    for (var i = 0; i < media.length; i += 1000) {
      for (final original in await bridge.inspect([
        for (final m in media.skip(i).take(1000))
          OrganizeAsset(m.assetId, m.kind),
      ])) {
        originals[original.assetId] = original;
      }
    }
    final journal = await db.select(db.personMediaMoves).get();
    final oldByMedia = {for (final j in journal) j.mediaId: j};
    final next = <String, int>{};
    for (final j in journal) {
      final key = j.personId != null
          ? '${j.personId}:${j.mediaKind}'
          : 'path:${j.targetPath}:${j.mediaKind}';
      if ((next[key] ?? 0) < j.sequence) next[key] = j.sequence;
    }

    final plannedTargets = <String>{};
    final output = <PersonOrganizeItem>[];
    for (final m in media) {
      final ownerIds = ownersByMedia[m.id]!.toList()..sort();
      final owners = [for (final id in ownerIds) layout.people[id]!];
      final route = layout.resolve(
        owners: owners,
        policy: config.policy,
        sharedPairMinMedia: config.sharedPairMinMedia,
        pairCounts: pairCounts,
        explicitChoice: choices[m.id],
        hasExplicitChoiceKey: choices.containsKey(m.id),
        faceAreas: resolvedFaceAreas[m.id] ?? const {},
        personFaceCounts: personFaceCounts,
      );
      final source = originals[m.assetId];
      String status = !route.isResolved
          ? 'choose_owner'
          : source?.available != true
          ? 'missing'
          : 'ready';
      if (status == 'ready' &&
          m.modifiedAt > 0 &&
          source!.modifiedAt != m.modifiedAt) {
        status = 'stale_scan';
      }
      final prior = oldByMedia[m.id];
      if (prior != null &&
          prior.state == 'pending' &&
          (prior.personId == null ||
              ownersByMedia[m.id]?.contains(prior.personId) == true) &&
          layout.accepts(
            prior.personId,
            prior.mediaKind,
            prior.targetPath,
            prior.targetName,
            mediaOwners: owners,
            policy: config.policy,
            keepOriginalFilenames: config.keepOriginalFilenames,
          )) {
        status = 'pending';
      }
      var sequence = 0;
      OriginalMediaMove? request;
      if (route.isResolved && source?.available == true && status == 'ready') {
        final targetPath = route.targetPath!;
        final seqKey = '${route.sequenceKeyPrefix}:${m.kind}';
        if (prior != null &&
            prior.personId == route.ownerId &&
            prior.targetPath == targetPath &&
            prior.mediaKind == m.kind) {
          sequence = prior.sequence;
        } else {
          sequence = (next[seqKey] ?? 0) + 1;
          next[seqKey] = sequence;
        }
        final extension = resolveMediaExtension(source!.name, source.mimeType);
        if (extension == null) {
          status = 'unsupported';
        } else {
          final prefix = route.filePrefix(m.kind);
          var name = layout.buildTargetFileName(
            route: route,
            mediaKind: m.kind,
            sourceName: source.name,
            extension: extension,
            sequence: sequence,
            keepOriginalFilenames: config.keepOriginalFilenames,
          );
          if (!config.keepOriginalFilenames &&
              prior != null &&
              prior.targetPath == targetPath &&
              source.name == prior.targetName &&
              prior.targetName.startsWith(prefix)) {
            name = prior.targetName;
          } else if (config.keepOriginalFilenames &&
              source.path == targetPath &&
              source.name.endsWith('_m${m.id}.$extension')) {
            name = source.name;
          }

          final targetKey = '${targetPath.toLowerCase()}|${name.toLowerCase()}';
          if (plannedTargets.contains(targetKey)) {
            final dot = name.lastIndexOf('.');
            name =
                '${name.substring(0, dot)}_m${m.id}.${name.substring(dot + 1)}';
          }
          plannedTargets.add('${targetPath.toLowerCase()}|${name.toLowerCase()}');
          request = OriginalMediaMove(
            asset: OrganizeAsset(m.assetId, m.kind),
            source: source,
            targetName: name,
            targetPath: targetPath,
          );
        }
      }
      output.add(
        PersonOrganizeItem(
          media: m,
          owners: owners,
          source: source,
          ownerId: route.ownerId,
          sequence: sequence,
          request: request,
          status: status,
          route: route.isResolved ? route : null,
        ),
      );
    }
    return _preflight(output);
  }

  Future<List<PersonOrganizeItem>> _preflight(
    List<PersonOrganizeItem> items, {
    bool resolveCollisions = true,
  }) async {
    final statuses = <String, String>{};
    final ready = items
        .where((i) => i.request != null && i.status == 'ready')
        .toList();
    for (var i = 0; i < ready.length; i += 1000) {
      for (final result in await bridge.preflight([
        for (final item in ready.skip(i).take(1000)) item.request!,
      ])) {
        statuses[result.assetId] = result.status;
      }
    }
    final checked = [
      for (final item in items)
        PersonOrganizeItem(
          media: item.media,
          owners: item.owners,
          source: item.source,
          ownerId: item.ownerId,
          sequence: item.sequence,
          request: item.request,
          status: item.status == 'ready'
              ? statuses[item.media.assetId] ?? 'failed'
              : item.status,
          route: item.route,
        ),
    ];
    if (!resolveCollisions || !checked.any((i) => i.status == 'conflict')) {
      return checked;
    }
    // Resolve collisions BEFORE presenting the preview. Never replace a file or
    // quietly choose another destination after the user approves the plan.
    final revised = [
      for (final item in checked)
        if (item.status != 'conflict' || item.request == null)
          item
        else
          PersonOrganizeItem(
            media: item.media,
            owners: item.owners,
            source: item.source,
            ownerId: item.ownerId,
            sequence: item.sequence,
            status: 'ready',
            route: item.route,
            request: OriginalMediaMove(
              asset: item.request!.asset,
              source: item.request!.source,
              targetPath: item.request!.targetPath,
              targetName:
                  '${item.request!.targetName.substring(0, item.request!.targetName.lastIndexOf('.'))}_m${item.media.id}.${item.request!.targetName.split('.').last}',
            ),
          ),
    ];
    return _preflight(revised, resolveCollisions: false);
  }

  Future<List<PersonOrganizeItem>> pending() async {
    final layout = await _folders();
    final config = await readRoutingConfig();
    final records = await (db.select(
      db.personMediaMoves,
    )..where((m) => m.state.equals('pending'))).get();
    final owners = await ownersForMedia(records.map((j) => j.mediaId));
    final items = <PersonOrganizeItem>[];
    for (final j in records) {
      final media = await (db.select(
        db.media,
      )..where((m) => m.id.equals(j.mediaId))).getSingleOrNull();
      if (media == null || media.assetId != j.assetId) continue;
      final mediaOwners = [
        for (final id in owners[j.mediaId] ?? const <int>{})
          ?layout.people[id],
      ];
      final bool accepted;
      if (j.personId != null) {
        final owner = layout.people[j.personId];
        accepted =
            owner != null &&
            owners[j.mediaId]?.contains(owner.id) == true &&
            layout.accepts(
              owner.id,
              j.mediaKind,
              j.targetPath,
              j.targetName,
              mediaOwners: mediaOwners,
              policy: config.policy,
              keepOriginalFilenames: config.keepOriginalFilenames,
            );
      } else {
        accepted =
            mediaOwners.length >= 2 &&
            (layout.accepts(
                  null,
                  j.mediaKind,
                  j.targetPath,
                  j.targetName,
                  mediaOwners: mediaOwners,
                  policy: SharedFolderPolicy.smartShared,
                  keepOriginalFilenames: config.keepOriginalFilenames,
                ) ||
                layout.accepts(
                  null,
                  j.mediaKind,
                  j.targetPath,
                  j.targetName,
                  mediaOwners: mediaOwners,
                  policy: SharedFolderPolicy.singleShared,
                  keepOriginalFilenames: config.keepOriginalFilenames,
                ));
      }
      if (!accepted) continue;
      final source = OriginalMediaInfo(
        assetId: j.assetId,
        name: j.sourceName,
        path: j.sourcePath,
        modifiedAt: j.sourceModifiedAt,
        size: j.sourceSize,
      );
      items.add(
        PersonOrganizeItem(
          media: media,
          owners: j.personId != null
              ? [layout.people[j.personId]!]
              : mediaOwners,
          source: source,
          ownerId: j.personId,
          sequence: j.sequence,
          request: OriginalMediaMove(
            asset: OrganizeAsset(j.assetId, j.mediaKind),
            source: source,
            targetName: j.targetName,
            targetPath: j.targetPath,
          ),
          status: 'ready',
        ),
      );
    }
    return _preflight(items, resolveCollisions: false);
  }

  /// Stop queued work only. Files already moved are reconciled, never moved back
  /// or deleted; a fresh preview can then resolve stale/conflicting requests.
  Future<void> cancelPending() async {
    if (_busy) throw StateError('A media move is already running');
    final records = await (db.select(
      db.personMediaMoves,
    )..where((j) => j.state.equals('pending'))).get();
    final actual = <String, OriginalMediaInfo>{};
    for (var i = 0; i < records.length; i += 1000) {
      for (final info in await bridge.inspect([
        for (final j in records.skip(i).take(1000))
          OrganizeAsset(j.assetId, j.mediaKind),
      ])) {
        actual[info.assetId] = info;
      }
    }
    await db.transaction(() async {
      for (final j in records) {
        final info = actual[j.assetId];
        final moved =
            info?.available == true &&
            info!.name == j.targetName &&
            info.path == j.targetPath;
        if (moved) {
          await (db.update(db.media)..where(
                (m) => m.id.equals(j.mediaId) & m.assetId.equals(j.assetId),
              ))
              .write(MediaCompanion(modifiedAt: Value(info.modifiedAt)));
        }
        await (db.update(
          db.personMediaMoves,
        )..where((m) => m.mediaId.equals(j.mediaId))).write(
          PersonMediaMovesCompanion(
            state: Value(moved ? 'moved' : 'cancelled'),
            updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
          ),
        );
      }
    });
  }

  /// Only explicit, previewed requests reach the bridge. Unknown outcomes stay
  /// pending and can be reconciled against the unchanged MediaStore asset ID.
  Future<List<OriginalMoveResult>> apply(
    List<PersonOrganizeItem> items, {
    void Function(int, int)? onProgress,
    SharedFolderPolicy? policyOverride,
    bool? keepOriginalFilenamesOverride,
  }) =>
      runExclusive?.call(
        () => _apply(
          items,
          onProgress: onProgress,
          policyOverride: policyOverride,
          keepOriginalFilenamesOverride: keepOriginalFilenamesOverride,
        ),
      ) ??
      _apply(
        items,
        onProgress: onProgress,
        policyOverride: policyOverride,
        keepOriginalFilenamesOverride: keepOriginalFilenamesOverride,
      );

  Future<List<OriginalMoveResult>> _apply(
    List<PersonOrganizeItem> items, {
    void Function(int, int)? onProgress,
    SharedFolderPolicy? policyOverride,
    bool? keepOriginalFilenamesOverride,
  }) async {
    if (_busy) throw StateError('A media move is already running');
    final approved = items.where((i) => i.canApply).toList();
    if (approved.isEmpty) return [];
    _busy = true;
    final results = <OriginalMoveResult>[];
    try {
      await beforeMove?.call();
      final layout = await _folders();
      final config = await readRoutingConfig(
        policyOverride: policyOverride,
        keepOriginalFilenamesOverride: keepOriginalFilenamesOverride,
      );
      final owners = await ownersForMedia(
        approved.map((item) => item.media.id),
      );
      final selected = <PersonOrganizeItem>[];
      for (final item in approved) {
        final request = item.request!;
        final ownerIds = owners[item.media.id] ?? const <int>{};
        final mediaOwners = [
          for (final id in ownerIds) ?layout.people[id],
        ];
        final validOwner = item.ownerId != null
            ? ownerIds.contains(item.ownerId)
            : mediaOwners.length >= 2;
        if (validOwner &&
            layout.accepts(
              item.ownerId,
              item.media.kind,
              request.targetPath,
              request.targetName,
              mediaOwners: mediaOwners,
              policy: config.policy,
              keepOriginalFilenames: config.keepOriginalFilenames,
            )) {
          selected.add(item);
        } else {
          results.add(
            OriginalMoveResult(
              assetId: item.media.assetId,
              status: 'stale_owner',
            ),
          );
        }
      }
      if (selected.isEmpty) return results;
      await db.transaction(() async {
        for (final item in selected) {
          final r = item.request!;
          await db
              .into(db.personMediaMoves)
              .insertOnConflictUpdate(
                PersonMediaMovesCompanion.insert(
                  mediaId: Value(item.media.id),
                  personId: Value(item.ownerId),
                  assetId: item.media.assetId,
                  mediaKind: item.media.kind,
                  sourceName: r.source.name,
                  sourcePath: r.source.path,
                  targetName: r.targetName,
                  targetPath: r.targetPath,
                  sourceModifiedAt: r.source.modifiedAt,
                  sourceSize: r.source.size,
                  state: 'pending',
                  sequence: item.sequence,
                  updatedAt: DateTime.now().millisecondsSinceEpoch,
                ),
              );
        }
      });
      var done = 0;
      for (var i = 0; i < selected.length; i += 1000) {
        final batch = selected.skip(i).take(1000).toList();
        final response = await bridge.move([
          for (final item in batch) item.request!,
        ]);
        for (final result in response) {
          final item = batch
              .where((i) => i.media.assetId == result.assetId)
              .firstOrNull;
          if (item == null) continue;
          await db.transaction(() async {
            final actual = result.actual;
            // A file rename (All files access) normally keeps the MediaStore row. If Android re-created it,
            // the bridge reports the new id: the library record follows it, unless another record owns it.
            final renumbered =
                result.moved &&
                actual != null &&
                result.detail == 'new_asset_id' &&
                actual.assetId != item.media.assetId &&
                await (db.select(db.media)
                          ..where((m) => m.assetId.equals(actual.assetId)))
                        .getSingleOrNull() ==
                    null;
            if (result.moved &&
                actual != null &&
                (renumbered || actual.assetId == item.media.assetId)) {
              await (db.update(db.media)..where(
                    (m) =>
                        m.id.equals(item.media.id) &
                        m.assetId.equals(item.media.assetId),
                  ))
                  .write(
                    MediaCompanion(
                      modifiedAt: Value(actual.modifiedAt),
                      assetId: renumbered
                          ? Value(actual.assetId)
                          : const Value.absent(),
                    ),
                  );
            }
            final complete =
                result.moved &&
                actual != null &&
                (renumbered || actual.assetId == item.media.assetId);
            await (db.update(
              db.personMediaMoves,
            )..where((j) => j.mediaId.equals(item.media.id))).write(
              PersonMediaMovesCompanion(
                assetId: renumbered
                    ? Value(actual.assetId)
                    : const Value.absent(),
                state: Value(
                  complete
                      ? 'moved'
                      : result.status == 'uncertain'
                      ? 'pending'
                      : result.status,
                ),
                targetName: complete
                    ? Value(actual.name)
                    : const Value.absent(),
                targetPath: complete
                    ? Value(actual.path)
                    : const Value.absent(),
                detail: Value(result.detail),
                updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
              ),
            );
          });
          results.add(result);
          done++;
          onProgress?.call(done, selected.length);
        }
        if (response.any((r) => r.status == 'cancelled')) break;
      }
    } finally {
      _busy = false;
      await afterMove?.call();
    }
    return results;
  }
}
