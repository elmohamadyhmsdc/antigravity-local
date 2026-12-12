import 'dart:async';
import 'dart:math' as math;

import 'package:drift/drift.dart' show Variable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/people_repository.dart';
import '../../domain/grouping/person_collector_service.dart';
import '../../domain/grouping/verified_body_matcher.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../../providers.dart';
import '../shared/crop_image.dart';
import '../shared/empty_state.dart';
import '../shared/image_preview.dart';
import 'people_actions.dart';
import 'person_detail_screen.dart';

/// Smart Person Collector: Active Learning face collection across confidence bands
/// with 1-tap Merge Radar and full-photo inspection.
class SmartCollectScreen extends ConsumerStatefulWidget {
  const SmartCollectScreen({super.key, required this.personId});

  final int personId;

  @override
  ConsumerState<SmartCollectScreen> createState() => _SmartCollectScreenState();
}

class _SmartCollectScreenState extends ConsumerState<SmartCollectScreen> {
  static const _searchTimeout = Duration(minutes: 2);

  CollectSnapshot? _snapshot;
  BodyCollectSnapshot? _bodySnapshot;
  bool _loading = true;
  bool _faceLoadFailed = false;
  bool _bodyLoading = false;
  bool _bodyLoadFailed = false;
  bool _saving = false;
  bool _merging = false;
  bool _showBodies = false;
  CollectBand _band = CollectBand.almostCertain;
  BodyCollectBand _bodyBand = BodyCollectBand.sameSession;
  final Set<int> _selectedFaces = {};
  final Set<int> _selectedBodies = {};
  final Set<int> _selectedRadarIds = {};
  final Set<int> _mergedRadarIds = {};
  bool _rejectUncheckedAlmostCertain = true;
  int _generation = 0;
  int _bodyGeneration = 0;

  bool get _busy => _saving || _merging;
  bool get _canEditFaces => !_busy && !_loading && !_faceLoadFailed;

  @override
  void initState() {
    super.initState();
    final cached = ref
        .read(personCollectorServiceProvider)
        .peekCachedSnapshot(widget.personId);
    if (cached != null) {
      _snapshot = cached;
      _loading = false;
      _selectedFaces.addAll(cached.almostCertain.map((c) => c.faceId));
    }
    final cachedBodies = ref
        .read(verifiedBodyMatcherProvider)
        .peekCachedSnapshot(widget.personId);
    if (cachedBodies != null) {
      _bodySnapshot = cachedBodies;
      if (_bodyBand == BodyCollectBand.sameSession &&
          cachedBodies.sameSession.isEmpty &&
          cachedBodies.strongMatch.isNotEmpty) {
        _bodyBand = BodyCollectBand.strongMatch;
      }
      _selectedBodies.addAll(cachedBodies.sameSession.map((c) => c.bodyId));
    }
    _load(silent: cached != null);
  }

  Future<void> _load({bool silent = false}) async {
    final version = ++_generation;
    if (!silent) {
      setState(() {
        _loading = true;
        _faceLoadFailed = false;
        _bodySnapshot = null;
        _bodyLoading = false;
        _bodyLoadFailed = false;
        _selectedBodies.clear();
      });
    }
    try {
      final snapshot = await ref
          .read(personCollectorServiceProvider)
          .scanForPerson(widget.personId)
          .timeout(_searchTimeout);
      if (!mounted || version != _generation) return;
      if (silent && identical(snapshot, _snapshot)) return;
      _applySnapshot(snapshot, preserveSelection: silent && _snapshot != null);
      if (silent && !_showBodies) {
        setState(() {
          _bodySnapshot = null;
          _bodyLoadFailed = false;
          _selectedBodies.clear();
        });
      }
    } catch (_) {
      if (!mounted || version != _generation) return;
      if (silent && _snapshot != null) return;
      setState(() {
        _loading = false;
        _faceLoadFailed = true;
      });
    }
  }

  Future<void> _loadBodies({bool silent = false}) async {
    if (_bodyLoading && !silent) return;
    final version = _generation;
    final bodyVersion = ++_bodyGeneration;
    if (!silent) {
      setState(() {
        _bodyLoading = true;
        _bodyLoadFailed = false;
        _bodySnapshot = null;
        _selectedBodies.clear();
      });
    }
    try {
      final bodySnapshot = await ref
          .read(verifiedBodyMatcherProvider)
          .scanForPerson(widget.personId)
          .timeout(_searchTimeout);
      if (!mounted ||
          version != _generation ||
          bodyVersion != _bodyGeneration) {
        return;
      }
      if (silent && identical(bodySnapshot, _bodySnapshot)) return;
      final prev = _bodySnapshot;
      setState(() {
        _bodyLoading = false;
        _bodySnapshot = bodySnapshot;
        if (_bodyBand == BodyCollectBand.sameSession &&
            bodySnapshot.sameSession.isEmpty &&
            bodySnapshot.strongMatch.isNotEmpty) {
          _bodyBand = BodyCollectBand.strongMatch;
        }
        if (silent && prev != null) {
          final validIds = {
            ...bodySnapshot.sameSession.map((c) => c.bodyId),
            ...bodySnapshot.strongMatch.map((c) => c.bodyId),
            ...bodySnapshot.possible.map((c) => c.bodyId),
          };
          final prevSameSession = {for (final c in prev.sameSession) c.bodyId};
          _selectedBodies.retainWhere(validIds.contains);
          for (final c in bodySnapshot.sameSession) {
            if (!prevSameSession.contains(c.bodyId)) {
              _selectedBodies.add(c.bodyId);
            }
          }
        } else {
          _selectedBodies
            ..clear()
            ..addAll(bodySnapshot.sameSession.map((c) => c.bodyId));
        }
      });
    } catch (_) {
      if (!mounted ||
          version != _generation ||
          bodyVersion != _bodyGeneration) {
        return;
      }
      if (silent && _bodySnapshot != null) return;
      setState(() {
        _bodyLoading = false;
        _bodyLoadFailed = true;
      });
    }
  }

  void _applySnapshot(
    CollectSnapshot snapshot, {
    bool preserveSelection = false,
  }) {
    final prev = _snapshot;
    setState(() {
      _snapshot = snapshot;
      _loading = false;
      if (preserveSelection && prev != null) {
        final validIds = {
          ...snapshot.almostCertain.map((c) => c.faceId),
          ...snapshot.likely.map((c) => c.faceId),
          ...snapshot.toughAngles.map((c) => c.faceId),
        };
        final prevAlmost = {for (final c in prev.almostCertain) c.faceId};
        _selectedFaces.retainWhere(validIds.contains);
        for (final c in snapshot.almostCertain) {
          if (!prevAlmost.contains(c.faceId)) {
            _selectedFaces.add(c.faceId);
          }
        }
      } else {
        _selectedFaces
          ..clear()
          ..addAll(snapshot.almostCertain.map((c) => c.faceId));
      }
      _selectedRadarIds.clear();
      _mergedRadarIds.clear();
    });
  }

  CollectSnapshot _removeFacesFromSnapshot(
    CollectSnapshot snapshot,
    Set<int> removedIds, {
    int addedCount = 0,
  }) => CollectSnapshot(
    personId: snapshot.personId,
    personKind: snapshot.personKind,
    totalAssigned: snapshot.totalAssigned + addedCount,
    almostCertain: [
      for (final c in snapshot.almostCertain)
        if (!removedIds.contains(c.faceId)) c,
    ],
    likely: [
      for (final c in snapshot.likely)
        if (!removedIds.contains(c.faceId)) c,
    ],
    toughAngles: [
      for (final c in snapshot.toughAngles)
        if (!removedIds.contains(c.faceId)) c,
    ],
    mergeRadar: snapshot.mergeRadar,
    rivalNames: snapshot.rivalNames,
  );

  BodyCollectSnapshot _removeBodiesFromSnapshot(
    BodyCollectSnapshot snapshot,
    Set<int> removedIds, {
    int addedLinked = 0,
  }) => BodyCollectSnapshot(
    personId: snapshot.personId,
    confirmedBodyCount: snapshot.confirmedBodyCount + addedLinked,
    hasBodyFingerprint: snapshot.hasBodyFingerprint,
    sameSession: [
      for (final c in snapshot.sameSession)
        if (!removedIds.contains(c.bodyId)) c,
    ],
    strongMatch: [
      for (final c in snapshot.strongMatch)
        if (!removedIds.contains(c.bodyId)) c,
    ],
    possible: [
      for (final c in snapshot.possible)
        if (!removedIds.contains(c.bodyId)) c,
    ],
  );

  List<BodyCollectCandidate> _bodyCandidatesFor(
    BodyCollectSnapshot snapshot,
    BodyCollectBand band,
  ) => switch (band) {
    BodyCollectBand.sameSession => snapshot.sameSession,
    BodyCollectBand.strongMatch => snapshot.strongMatch,
    BodyCollectBand.possible => snapshot.possible,
  };

  Future<void> _commitBodyBatch() async {
    final bodySnapshot = _bodySnapshot;
    final snapshot = _snapshot;
    if (bodySnapshot == null || snapshot == null || _busy) return;
    final acceptIds = _selectedBodies.toList();
    if (acceptIds.isEmpty) return;

    _bodyGeneration++;
    setState(() => _saving = true);
    final l10n = AppLocalizations.of(context);
    try {
      final result = await ref
          .read(verifiedBodyMatcherProvider)
          .commitDecisions(
            personId: widget.personId,
            acceptBodyIds: acceptIds,
            rejectBodyIds: const [],
            peopleRepo: peopleRepositoryFor(ref, snapshot.personKind),
          );
      if (!mounted) return;
      final acceptSet = acceptIds.toSet();
      final nextSnapshot = _removeBodiesFromSnapshot(
        bodySnapshot,
        acceptSet,
        addedLinked: result.linkedCount,
      );
      setState(() {
        _saving = false;
        _bodySnapshot = nextSnapshot;
        _selectedBodies
          ..removeAll(acceptSet)
          ..addAll(nextSnapshot.sameSession.map((c) => c.bodyId));
      });
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              l10n.smartCollectBodiesAddedSummary(
                result.linkedCount,
                nextSnapshot.sameSession.length,
              ),
            ),
          ),
        );
      // Silently refresh active-learning body matches in the background without blocking UI.
      unawaited(_loadBodies(silent: true));
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _rejectSelectedBodiesInBand() async {
    final bodySnapshot = _bodySnapshot;
    final snapshot = _snapshot;
    if (bodySnapshot == null || snapshot == null || _busy) return;
    final inBand = _bodyCandidatesFor(bodySnapshot, _bodyBand)
        .map((c) => c.bodyId)
        .where(_selectedBodies.contains)
        .toList();
    if (inBand.isEmpty) return;

    _bodyGeneration++;
    setState(() => _saving = true);
    try {
      await ref
          .read(verifiedBodyMatcherProvider)
          .commitDecisions(
            personId: widget.personId,
            acceptBodyIds: const [],
            rejectBodyIds: inBand,
            peopleRepo: peopleRepositoryFor(ref, snapshot.personKind),
          );
      if (!mounted) return;
      final removedSet = inBand.toSet();
      setState(() {
        _saving = false;
        _bodySnapshot = _removeBodiesFromSnapshot(bodySnapshot, removedSet);
        _selectedBodies.removeAll(removedSet);
      });
      unawaited(_loadBodies(silent: true));
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _inspectBodyCandidate(BodyCollectCandidate c) async {
    ImagePreviewSource? source;
    if (c.mediaId != null) {
      final db = ref.read(databaseProvider);
      final rows = await db
          .customSelect(
            'SELECT asset_id FROM media WHERE id = ?',
            variables: [Variable.withInt(c.mediaId!)],
          )
          .get();
      if (rows.isNotEmpty) {
        source = ImagePreviewSource.asset(
          rows.first.read<String>('asset_id'),
          video: c.isVideo,
          timestampMs: c.timestampMs ?? 0,
        );
      }
    }
    source ??= c.cropPath != null ? ImagePreviewSource.crop(c.cropPath) : null;
    if (source == null || !mounted) return;
    await openImagePreview(context, source);
  }

  List<CollectCandidate> _candidatesFor(
    CollectSnapshot snapshot,
    CollectBand band,
  ) => switch (band) {
    CollectBand.almostCertain => snapshot.almostCertain,
    CollectBand.likely => snapshot.likely,
    CollectBand.toughAngles => snapshot.toughAngles,
  };

  List<int> _uncheckedAlmostCertain(CollectSnapshot snapshot) => [
    for (final c in snapshot.almostCertain)
      if (!_selectedFaces.contains(c.faceId)) c.faceId,
  ];

  Future<void> _commitBatch() async {
    final snapshot = _snapshot;
    if (snapshot == null || !_canEditFaces) return;
    final rejectIds = _rejectUncheckedAlmostCertain
        ? _uncheckedAlmostCertain(snapshot)
        : const <int>[];
    final acceptIds = _selectedFaces.toList();
    if (acceptIds.isEmpty && rejectIds.isEmpty) return;

    _generation++;
    setState(() => _saving = true);
    final l10n = AppLocalizations.of(context);
    try {
      final result = await ref
          .read(personCollectorServiceProvider)
          .commitDecisions(
            personId: widget.personId,
            acceptFaceIds: acceptIds,
            rejectFaceIds: rejectIds,
            peopleRepo: peopleRepositoryFor(ref, snapshot.personKind),
          );
      if (!mounted) return;
      final removedIds = {...acceptIds, ...rejectIds};
      final nextSnapshot = _removeFacesFromSnapshot(
        snapshot,
        removedIds,
        addedCount: result.addedCount,
      );
      setState(() {
        _saving = false;
        _snapshot = nextSnapshot;
        _selectedFaces
          ..removeAll(removedIds)
          ..addAll(nextSnapshot.almostCertain.map((c) => c.faceId));
      });
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              l10n.smartCollectAddedSummary(
                result.addedCount,
                nextSnapshot.almostCertain.length,
              ),
            ),
          ),
        );
      // Silently refresh active-learning matches in the background without blocking UI.
      unawaited(_load(silent: true));
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _rejectSelectedInBand() async {
    final snapshot = _snapshot;
    if (snapshot == null || _busy) return;
    final inBand = _candidatesFor(snapshot, _band)
        .map((c) => c.faceId)
        .where(_selectedFaces.contains)
        .toList();
    if (inBand.isEmpty) return;

    _generation++;
    setState(() => _saving = true);
    try {
      await ref
          .read(personCollectorServiceProvider)
          .commitDecisions(
            personId: widget.personId,
            acceptFaceIds: const [],
            rejectFaceIds: inBand,
            peopleRepo: peopleRepositoryFor(ref, snapshot.personKind),
          );
      if (!mounted) return;
      final removedSet = inBand.toSet();
      setState(() {
        _saving = false;
        _snapshot = _removeFacesFromSnapshot(snapshot, removedSet);
        _selectedFaces.removeAll(removedSet);
      });
      unawaited(_load(silent: true));
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _mergeSelectedRadar() async {
    final snapshot = _snapshot;
    if (snapshot == null || _selectedRadarIds.isEmpty || !_canEditFaces) return;
    final l10n = AppLocalizations.of(context);
    final repo = peopleRepositoryFor(ref, snapshot.personKind);
    final targetId = widget.personId;
    final merged = <int>{};
    String? blockedMessage;
    String? failureMessage;
    setState(() => _merging = true);
    try {
      for (final sourceId in _selectedRadarIds.toList()) {
        try {
          final saved = await repo.mergePeople(
            sourceId: sourceId,
            targetId: targetId,
            syncFolders: false,
          );
          if (saved) merged.add(sourceId);
        } on MergeBlockedException catch (e) {
          blockedMessage ??= e.message;
        }
      }
    } catch (error) {
      debugPrint('Merge Radar failed (${error.runtimeType}).');
      failureMessage = l10n.mergeRadarFailed;
    }
    if (merged.isNotEmpty) {
      // Folder sync can inspect thousands of originals or wait for Android.
      repo.syncMergedPersonFolders(targetId);
    }
    if (!mounted) return;
    setState(() {
      _merging = false;
      _mergedRadarIds.addAll(merged);
      _selectedRadarIds.removeAll(merged);
    });
    final message = [
      if (merged.isNotEmpty) l10n.mergeRadarMerged(merged.length),
      ?blockedMessage,
      ?failureMessage,
      if (merged.isEmpty && blockedMessage == null && failureMessage == null)
        l10n.mergeRadarUnavailable,
    ].join('\n');
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
    if (merged.isNotEmpty || failureMessage == null) unawaited(_load());
  }

  Future<void> _openRadarPicker(MergeRadarCandidate candidate) async {
    final snapshot = _snapshot;
    if (snapshot == null || !_canEditFaces) return;
    final collector = ref.read(personCollectorServiceProvider);
    final picked = await showModalBottomSheet<List<int>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _RadarPickFacesSheet(
        targetPersonId: widget.personId,
        candidate: candidate,
        loadFaces: () => collector.loadRadarPersonFaces(
          targetPersonId: widget.personId,
          sourcePersonId: candidate.person.id,
        ),
        onInspectFace: (face) => _inspectFaceMedia(
          mediaId: face.mediaId,
          cropPath: face.cropPath,
          isVideo: face.isVideo,
          timestampMs: face.timestampMs,
        ),
      ),
    );
    if (!mounted || picked == null || picked.isEmpty) return;
    final l10n = AppLocalizations.of(context);
    final repo = peopleRepositoryFor(ref, snapshot.personKind);
    setState(() => _saving = true);
    try {
      final decisions = await collector.commitDecisions(
        personId: widget.personId,
        acceptFaceIds: picked,
        rejectFaceIds: const [],
        peopleRepo: repo,
      );
      if (!mounted) return;
      final movedAll = picked.length >= candidate.person.faceCount;
      setState(() {
        _saving = false;
        if (movedAll) {
          _mergedRadarIds.add(candidate.person.id);
          _selectedRadarIds.remove(candidate.person.id);
        }
      });
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(l10n.mergeRadarMoved(decisions.addedCount))),
        );
      unawaited(_load(silent: true));
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _inspectCandidate(CollectCandidate c) => _inspectFaceMedia(
    mediaId: c.mediaId,
    cropPath: c.cropPath,
    isVideo: c.isVideo,
    timestampMs: c.timestampMs,
  );

  Future<void> _inspectFaceMedia({
    int? mediaId,
    String? cropPath,
    bool isVideo = false,
    int? timestampMs,
  }) async {
    ImagePreviewSource? source;
    if (mediaId != null) {
      final db = ref.read(databaseProvider);
      final rows = await db
          .customSelect(
            'SELECT asset_id FROM media WHERE id = ?',
            variables: [Variable.withInt(mediaId)],
          )
          .get();
      if (rows.isNotEmpty) {
        source = ImagePreviewSource.asset(
          rows.first.read<String>('asset_id'),
          video: isVideo,
          timestampMs: timestampMs ?? 0,
        );
      }
    }
    source ??= cropPath != null ? ImagePreviewSource.crop(cropPath) : null;
    if (source == null || !mounted) return;
    await openImagePreview(context, source);
  }

  Future<void> _moveToFolder(PersonSummary person) =>
      openMoveToFolderForPerson(context, ref, person);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final personAsync = ref.watch(personProvider(widget.personId));
    final person = personAsync.value;
    final snapshot = _snapshot;
    final radar =
        snapshot?.mergeRadar.where(
          (candidate) => !_mergedRadarIds.contains(candidate.person.id),
        ) ??
        const <MergeRadarCandidate>[];

    final currentList = snapshot == null
        ? const <CollectCandidate>[]
        : _candidatesFor(snapshot, _band);
    final bandSelectedCount = currentList
        .where((c) => _selectedFaces.contains(c.faceId))
        .length;
    final uncheckedAlmost = snapshot == null
        ? const <int>[]
        : _uncheckedAlmostCertain(snapshot);
    final canCommit =
        _canEditFaces &&
        snapshot != null &&
        (_selectedFaces.isNotEmpty ||
            (_rejectUncheckedAlmostCertain && uncheckedAlmost.isNotEmpty));

    final bodySnapshot = _bodySnapshot;
    final currentBodyList = bodySnapshot == null
        ? const <BodyCollectCandidate>[]
        : _bodyCandidatesFor(bodySnapshot, _bodyBand);
    final bodyBandSelectedCount = currentBodyList
        .where((c) => _selectedBodies.contains(c.bodyId))
        .length;
    final canCommitBodies =
        !_busy && bodySnapshot != null && _selectedBodies.isNotEmpty;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.smartCollectTitle),
        actions: [
          if (person != null && person.kind == 'person')
            IconButton(
              key: const Key('collect-move-folder'),
              tooltip: l10n.smartCollectMoveToFolder,
              onPressed: _busy ? null : () => _moveToFolder(person),
              icon: const Icon(Icons.drive_file_move_outlined),
            ),
          IconButton(
            key: const Key('collect-refresh'),
            tooltip: l10n.retry,
            onPressed: _busy || _loading || (_showBodies && _bodyLoading)
                ? null
                : () {
                    if (_showBodies) {
                      ref
                          .read(verifiedBodyMatcherProvider)
                          .invalidateCache(personId: widget.personId);
                      _loadBodies();
                    } else {
                      ref
                          .read(personCollectorServiceProvider)
                          .invalidateCache(personId: widget.personId);
                      _load();
                    }
                  },
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: snapshot == null
          ? _loading
                ? _CollectLoading(label: l10n.smartCollectSearchingFaces)
                : RetryState(onRetry: _load)
          : CustomScrollView(
              slivers: [
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (person != null)
                          Card(
                            margin: EdgeInsets.zero,
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Row(
                                children: [
                                  PersonAvatar(
                                    cropPath: person.avatarCropPath,
                                    radius: 24,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          personName(l10n, person),
                                          style: theme.textTheme.titleMedium,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          l10n.facesCount(
                                            snapshot.totalAssigned,
                                          ),
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                                color: scheme.onSurfaceVariant,
                                              ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        if (snapshot.personKind == 'person') ...[
                          const SizedBox(height: 12),
                          SegmentedButton<bool>(
                            key: const Key('collect-mode-switch'),
                            segments: [
                              ButtonSegment<bool>(
                                value: false,
                                icon: const Icon(Icons.face_outlined, size: 18),
                                label: Text(
                                  l10n.smartCollectTabFaces(
                                    snapshot.totalCandidates,
                                  ),
                                ),
                              ),
                              ButtonSegment<bool>(
                                value: true,
                                icon: const Icon(
                                  Icons.accessibility_new_outlined,
                                  size: 18,
                                ),
                                label: Text(
                                  bodySnapshot == null
                                      ? l10n.smartCollectBodiesTab
                                      : l10n.smartCollectTabBodies(
                                          bodySnapshot.totalCandidates,
                                        ),
                                ),
                              ),
                            ],
                            selected: {_showBodies},
                            onSelectionChanged: _busy
                                ? null
                                : (v) {
                                    setState(() => _showBodies = v.first);
                                    if (_showBodies) {
                                      if (bodySnapshot == null &&
                                          !_bodyLoadFailed) {
                                        _loadBodies();
                                      } else if (bodySnapshot != null) {
                                        _loadBodies(silent: true);
                                      }
                                    }
                                  },
                          ),
                        ],
                        if (!_showBodies && _loading) ...[
                          const SizedBox(height: 12),
                          Semantics(
                            liveRegion: true,
                            child: Text(l10n.smartCollectRefreshingFaces),
                          ),
                          const SizedBox(height: 6),
                          const LinearProgressIndicator(),
                        ],
                        if (!_showBodies && _faceLoadFailed) ...[
                          const SizedBox(height: 12),
                          Semantics(
                            liveRegion: true,
                            child: Text(l10n.smartCollectRefreshFailed),
                          ),
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: TextButton(
                              onPressed: _busy ? null : _load,
                              child: Text(l10n.retry),
                            ),
                          ),
                        ],
                        if (!_showBodies && radar.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          Card(
                            key: const Key('collect-merge-radar'),
                            margin: EdgeInsets.zero,
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Icon(
                                        Icons.radar,
                                        color: scheme.primary,
                                        size: 20,
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          l10n.mergeRadarTitle,
                                          style: theme.textTheme.titleSmall,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    l10n.mergeRadarSubtitle,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  for (final cand in radar)
                                    _MergeRadarTile(
                                      candidate: cand,
                                      selected: _selectedRadarIds.contains(
                                        cand.person.id,
                                      ),
                                      onToggle: _canEditFaces
                                          ? () => setState(() {
                                              if (!_selectedRadarIds.remove(
                                                cand.person.id,
                                              )) {
                                                _selectedRadarIds.add(
                                                  cand.person.id,
                                                );
                                              }
                                            })
                                          : null,
                                      onPickPhotos: _canEditFaces
                                          ? () => _openRadarPicker(cand)
                                          : null,
                                    ),
                                  const SizedBox(height: 8),
                                  FilledButton.tonalIcon(
                                    key: const Key('collect-merge-btn'),
                                    onPressed:
                                        _canEditFaces &&
                                            _selectedRadarIds.isNotEmpty
                                        ? _mergeSelectedRadar
                                        : null,
                                    icon: const Icon(Icons.merge),
                                    label: Semantics(
                                      liveRegion: _merging,
                                      child: Text(
                                        _merging
                                            ? l10n.mergeRadarSaving
                                            : l10n.mergeRadarButton(
                                                _selectedRadarIds.length,
                                              ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: 12),
                        if (!_showBodies) ...[
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              ChoiceChip(
                                key: const Key('collect-band-almostCertain'),
                                label: Text(
                                  l10n.smartCollectAlmostCertain(
                                    snapshot.almostCertain.length,
                                  ),
                                ),
                                selected: _band == CollectBand.almostCertain,
                                showCheckmark: false,
                                onSelected: (_) => setState(
                                  () => _band = CollectBand.almostCertain,
                                ),
                              ),
                              ChoiceChip(
                                key: const Key('collect-band-likely'),
                                label: Text(
                                  l10n.smartCollectLikely(
                                    snapshot.likely.length,
                                  ),
                                ),
                                selected: _band == CollectBand.likely,
                                showCheckmark: false,
                                onSelected: (_) =>
                                    setState(() => _band = CollectBand.likely),
                              ),
                              ChoiceChip(
                                key: const Key('collect-band-toughAngles'),
                                label: Text(
                                  l10n.smartCollectToughAngles(
                                    snapshot.toughAngles.length,
                                  ),
                                ),
                                selected: _band == CollectBand.toughAngles,
                                showCheckmark: false,
                                onSelected: (_) => setState(
                                  () => _band = CollectBand.toughAngles,
                                ),
                              ),
                            ],
                          ),
                          if (currentList.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 8,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                TextButton(
                                  key: const Key('collect-select-all'),
                                  onPressed: _canEditFaces
                                      ? () => setState(() {
                                          _selectedFaces.addAll(
                                            currentList.map((c) => c.faceId),
                                          );
                                        })
                                      : null,
                                  child: Text(l10n.selectAll),
                                ),
                                TextButton(
                                  key: const Key('collect-clear'),
                                  onPressed: _canEditFaces
                                      ? () => setState(() {
                                          _selectedFaces.removeAll(
                                            currentList.map((c) => c.faceId),
                                          );
                                        })
                                      : null,
                                  child: Text(l10n.collectClearSelection),
                                ),
                                if (_band == CollectBand.almostCertain &&
                                    uncheckedAlmost.isNotEmpty)
                                  FilterChip(
                                    key: const Key(
                                      'collect-reject-unchecked-toggle',
                                    ),
                                    label: Text(
                                      l10n.smartCollectRejectUnchecked,
                                    ),
                                    selected: _rejectUncheckedAlmostCertain,
                                    onSelected: _canEditFaces
                                        ? (v) => setState(
                                            () =>
                                                _rejectUncheckedAlmostCertain =
                                                    v,
                                          )
                                        : null,
                                  ),
                              ],
                            ),
                          ],
                        ] else if (bodySnapshot != null) ...[
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              ChoiceChip(
                                key: const Key('collect-body-band-session'),
                                label: Text(
                                  l10n.smartCollectBodiesSession(
                                    bodySnapshot.sameSession.length,
                                  ),
                                ),
                                selected:
                                    _bodyBand == BodyCollectBand.sameSession,
                                showCheckmark: false,
                                onSelected: (_) => setState(
                                  () => _bodyBand = BodyCollectBand.sameSession,
                                ),
                              ),
                              ChoiceChip(
                                key: const Key('collect-body-band-strong'),
                                label: Text(
                                  l10n.smartCollectBodiesStrong(
                                    bodySnapshot.strongMatch.length,
                                  ),
                                ),
                                selected:
                                    _bodyBand == BodyCollectBand.strongMatch,
                                showCheckmark: false,
                                onSelected: (_) => setState(
                                  () => _bodyBand = BodyCollectBand.strongMatch,
                                ),
                              ),
                              ChoiceChip(
                                key: const Key('collect-body-band-possible'),
                                label: Text(
                                  l10n.smartCollectBodiesPossible(
                                    bodySnapshot.possible.length,
                                  ),
                                ),
                                selected: _bodyBand == BodyCollectBand.possible,
                                showCheckmark: false,
                                onSelected: (_) => setState(
                                  () => _bodyBand = BodyCollectBand.possible,
                                ),
                              ),
                            ],
                          ),
                          if (currentBodyList.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 8,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                TextButton(
                                  key: const Key('collect-body-select-all'),
                                  onPressed: _busy
                                      ? null
                                      : () => setState(() {
                                          _selectedBodies.addAll(
                                            currentBodyList.map(
                                              (c) => c.bodyId,
                                            ),
                                          );
                                        }),
                                  child: Text(l10n.selectAll),
                                ),
                                TextButton(
                                  key: const Key('collect-body-clear'),
                                  onPressed: _busy
                                      ? null
                                      : () => setState(() {
                                          _selectedBodies.removeAll(
                                            currentBodyList.map(
                                              (c) => c.bodyId,
                                            ),
                                          );
                                        }),
                                  child: Text(l10n.collectClearSelection),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ],
                    ),
                  ),
                ),
                if (!_showBodies && currentList.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: EmptyState(
                      icon: Icons.face_retouching_natural_outlined,
                      title: l10n.smartCollectEmpty,
                      body: l10n.smartCollectEmptyBody,
                    ),
                  )
                else if (!_showBodies)
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                    sliver: SliverGrid.builder(
                      key: const Key('collect-grid'),
                      gridDelegate:
                          const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 136,
                            crossAxisSpacing: 8,
                            mainAxisSpacing: 8,
                            childAspectRatio: 0.92,
                          ),
                      itemCount: currentList.length,
                      itemBuilder: (context, index) {
                        final c = currentList[index];
                        final checked = _selectedFaces.contains(c.faceId);
                        return _CollectCandidateTile(
                          candidate: c,
                          selected: checked,
                          onToggle: _canEditFaces
                              ? () => setState(() {
                                  if (!_selectedFaces.remove(c.faceId)) {
                                    _selectedFaces.add(c.faceId);
                                  }
                                })
                              : null,
                          onInspect: () => _inspectCandidate(c),
                        );
                      },
                    ),
                  )
                else if (_bodyLoading)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: _CollectLoading(
                      label: l10n.smartCollectSearchingBodies,
                    ),
                  )
                else if (bodySnapshot == null)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: RetryState(onRetry: _loadBodies),
                  )
                else if (currentBodyList.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: EmptyState(
                      icon: Icons.accessibility_new_outlined,
                      title: l10n.smartCollectBodiesEmpty,
                      body: !bodySnapshot.hasBodyFingerprint
                          ? l10n.smartCollectBodiesNoFingerprintBody
                          : l10n.smartCollectBodiesEmptyBody,
                    ),
                  )
                else
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                    sliver: SliverGrid.builder(
                      key: const Key('collect-body-grid'),
                      gridDelegate:
                          const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 156,
                            crossAxisSpacing: 8,
                            mainAxisSpacing: 8,
                            childAspectRatio: 0.78,
                          ),
                      itemCount: currentBodyList.length,
                      itemBuilder: (context, index) {
                        final c = currentBodyList[index];
                        final checked = _selectedBodies.contains(c.bodyId);
                        return _BodyCollectCandidateTile(
                          candidate: c,
                          selected: checked,
                          onToggle: _busy
                              ? null
                              : () => setState(() {
                                  if (!_selectedBodies.remove(c.bodyId)) {
                                    _selectedBodies.add(c.bodyId);
                                  }
                                }),
                          onInspect: () => _inspectBodyCandidate(c),
                        );
                      },
                    ),
                  ),
              ],
            ),
      bottomNavigationBar:
          snapshot == null || (_showBodies && bodySnapshot == null)
          ? null
          : SafeArea(
              top: false,
              child: Container(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHigh,
                  border: Border(
                    top: BorderSide(
                      color: scheme.outlineVariant.withValues(alpha: 0.4),
                    ),
                  ),
                ),
                child: _showBodies
                    ? Row(
                        children: [
                          if (bodyBandSelectedCount > 0) ...[
                            Flexible(
                              child: OutlinedButton(
                                key: const Key('collect-body-reject-btn'),
                                onPressed: _busy
                                    ? null
                                    : _rejectSelectedBodiesInBand,
                                child: Text(
                                  l10n.smartCollectRejectSelected(
                                    bodyBandSelectedCount,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                          ],
                          Expanded(
                            child: FilledButton.icon(
                              key: const Key('collect-body-commit-btn'),
                              onPressed: canCommitBodies
                                  ? _commitBodyBatch
                                  : null,
                              icon: _saving
                                  ? const SizedBox.square(
                                      dimension: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.check),
                              label: Text(
                                l10n.smartCollectConfirmBodies(
                                  _selectedBodies.length,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ],
                      )
                    : Row(
                        children: [
                          if (bandSelectedCount > 0) ...[
                            Flexible(
                              child: OutlinedButton(
                                key: const Key('collect-reject-btn'),
                                onPressed: _canEditFaces
                                    ? _rejectSelectedInBand
                                    : null,
                                child: Text(
                                  l10n.smartCollectRejectSelected(
                                    bandSelectedCount,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                          ],
                          Expanded(
                            child: FilledButton.icon(
                              key: const Key('collect-commit-btn'),
                              onPressed: canCommit ? _commitBatch : null,
                              icon: _saving
                                  ? const SizedBox.square(
                                      dimension: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.check),
                              label: Text(
                                l10n.smartCollectConfirmAdd(
                                  _selectedFaces.length,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
            ),
    );
  }
}

class _CollectLoading extends StatelessWidget {
  const _CollectLoading({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 360),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              liveRegion: true,
              child: Text(label, textAlign: TextAlign.center),
            ),
            const SizedBox(height: 12),
            const LinearProgressIndicator(),
          ],
        ),
      ),
    ),
  );
}

class _MergeRadarTile extends StatelessWidget {
  const _MergeRadarTile({
    required this.candidate,
    required this.selected,
    required this.onToggle,
    this.onPickPhotos,
  });

  final MergeRadarCandidate candidate;
  final bool selected;
  final VoidCallback? onToggle;
  final VoidCallback? onPickPhotos;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final cue = candidate.score >= 0.55
        ? l10n.likelihoodVeryLikely
        : l10n.likelihoodLikely;

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      decoration: BoxDecoration(
        color: selected
            ? scheme.primaryContainer.withValues(alpha: 0.35)
            : scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: selected ? scheme.primary : scheme.outlineVariant,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            key: Key('radar-item-${candidate.person.id}'),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
            onTap: onToggle,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
              child: Row(
                children: [
                  Checkbox(
                    value: selected,
                    onChanged: onToggle == null ? null : (_) => onToggle!(),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${personName(l10n, candidate.person)} · ${l10n.facesCount(candidate.person.faceCount)}',
                          style: theme.textTheme.labelLarge,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          cue,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.primary,
                          ),
                        ),
                        if (candidate.sampleCropPaths.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          SizedBox(
                            height: 44,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              itemCount: math.min(
                                4,
                                candidate.sampleCropPaths.length,
                              ),
                              separatorBuilder: (_, _) =>
                                  const SizedBox(width: 6),
                              itemBuilder: (context, index) => ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: SizedBox(
                                  width: 44,
                                  height: 44,
                                  child: CropImage(
                                    path: candidate.sampleCropPaths[index],
                                    expandable: false,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 10, 8),
            child: OutlinedButton.icon(
              key: Key('radar-pick-${candidate.person.id}'),
              onPressed: onPickPhotos,
              style: OutlinedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
              ),
              icon: const Icon(Icons.photo_library_outlined, size: 16),
              label: Text(l10n.mergeRadarPickPhotos),
            ),
          ),
        ],
      ),
    );
  }
}

class _RadarPickFacesSheet extends StatefulWidget {
  const _RadarPickFacesSheet({
    required this.targetPersonId,
    required this.candidate,
    required this.loadFaces,
    required this.onInspectFace,
  });

  final int targetPersonId;
  final MergeRadarCandidate candidate;
  final Future<List<RadarPersonFace>> Function() loadFaces;
  final Future<void> Function(RadarPersonFace face) onInspectFace;

  @override
  State<_RadarPickFacesSheet> createState() => _RadarPickFacesSheetState();
}

class _RadarPickFacesSheetState extends State<_RadarPickFacesSheet> {
  List<RadarPersonFace>? _faces;
  Object? _error;
  final Set<int> _selected = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final faces = await widget.loadFaces();
      if (!mounted) return;
      setState(() {
        _faces = faces;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final faces = _faces;
    final matchingIds = faces == null
        ? const <int>[]
        : [
            for (final f in faces)
              if (f.likelyMatch) f.faceId,
          ];

    return DraggableScrollableSheet(
      initialChildSize: 0.85,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      expand: false,
      builder: (context, scrollController) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.mergeRadarPickTitle(
                    personName(l10n, widget.candidate.person),
                  ),
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 2),
                Text(
                  l10n.mergeRadarPickSubtitle,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                if (faces != null && faces.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      if (matchingIds.isNotEmpty)
                        ActionChip(
                          key: const Key('radar-pick-select-matching'),
                          avatar: const Icon(Icons.auto_awesome, size: 16),
                          label: Text(
                            l10n.mergeRadarSelectMatching(matchingIds.length),
                          ),
                          onPressed: () => setState(() {
                            _selected
                              ..clear()
                              ..addAll(matchingIds);
                          }),
                        ),
                      ActionChip(
                        key: const Key('radar-pick-select-all'),
                        label: Text(l10n.selectAll),
                        onPressed: () => setState(() {
                          _selected
                            ..clear()
                            ..addAll(faces.map((f) => f.faceId));
                        }),
                      ),
                      if (_selected.isNotEmpty)
                        ActionChip(
                          key: const Key('radar-pick-clear'),
                          label: Text(l10n.collectClearSelection),
                          onPressed: () => setState(_selected.clear),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _error != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text('$_error'),
                          const SizedBox(height: 8),
                          FilledButton.tonal(
                            onPressed: _load,
                            child: Text(l10n.retry),
                          ),
                        ],
                      ),
                    ),
                  )
                : faces == null
                ? const Center(child: CircularProgressIndicator())
                : faces.isEmpty
                ? Center(child: Text(l10n.mergeRadarNoFaces))
                : GridView.builder(
                    controller: scrollController,
                    padding: const EdgeInsets.all(12),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          mainAxisSpacing: 8,
                          crossAxisSpacing: 8,
                          childAspectRatio: 0.85,
                        ),
                    itemCount: faces.length,
                    itemBuilder: (context, index) {
                      final face = faces[index];
                      final isSelected = _selected.contains(face.faceId);
                      return InkWell(
                        key: Key('radar-face-${face.faceId}'),
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => setState(() {
                          if (!_selected.remove(face.faceId)) {
                            _selected.add(face.faceId);
                          }
                        }),
                        onLongPress: () => widget.onInspectFace(face),
                        child: Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: isSelected
                                  ? scheme.primary
                                  : scheme.outlineVariant,
                              width: isSelected ? 2.5 : 1,
                            ),
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                CropImage(
                                  path: face.cropPath,
                                  expandable: false,
                                ),
                                if (isSelected)
                                  Container(
                                    color: scheme.primary.withValues(
                                      alpha: 0.22,
                                    ),
                                  ),
                                Positioned(
                                  top: 6,
                                  left: 6,
                                  child: Icon(
                                    isSelected
                                        ? Icons.check_circle
                                        : Icons.radio_button_unchecked,
                                    size: 22,
                                    color: isSelected
                                        ? scheme.primary
                                        : Colors.white.withValues(alpha: 0.9),
                                    shadows: const [
                                      Shadow(
                                        blurRadius: 4,
                                        color: Colors.black54,
                                      ),
                                    ],
                                  ),
                                ),
                                Positioned(
                                  top: 2,
                                  right: 2,
                                  child: Material(
                                    color: Colors.black45,
                                    shape: const CircleBorder(),
                                    child: InkWell(
                                      key: Key(
                                        'radar-face-inspect-${face.faceId}',
                                      ),
                                      customBorder: const CircleBorder(),
                                      onTap: () => widget.onInspectFace(face),
                                      child: const Padding(
                                        padding: EdgeInsets.all(5),
                                        child: Icon(
                                          Icons.open_in_full,
                                          size: 14,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                if (face.likelyMatch)
                                  Positioned(
                                    left: 6,
                                    right: 6,
                                    bottom: 6,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: scheme.primaryContainer
                                            .withValues(alpha: 0.9),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        l10n.likelihoodLikely,
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
                                              color: scheme.onPrimaryContainer,
                                            ),
                                        textAlign: TextAlign.center,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: const Key('radar-pick-confirm'),
                  onPressed: _selected.isEmpty
                      ? null
                      : () => Navigator.of(context).pop(_selected.toList()),
                  icon: const Icon(Icons.person_add_alt_1),
                  label: Text(l10n.mergeRadarMoveSelected(_selected.length)),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CollectCandidateTile extends StatelessWidget {
  const _CollectCandidateTile({
    required this.candidate,
    required this.selected,
    required this.onToggle,
    required this.onInspect,
  });

  final CollectCandidate candidate;
  final bool selected;
  final VoidCallback? onToggle;
  final VoidCallback onInspect;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: Key('collect-face-${candidate.faceId}'),
        borderRadius: BorderRadius.circular(12),
        onTap: onToggle,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? scheme.primary : scheme.outlineVariant,
              width: selected ? 2.2 : 1.0,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            fit: StackFit.expand,
            children: [
              CropImage(path: candidate.cropPath, expandable: false),
              Positioned(
                top: 4,
                left: 4,
                child: Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selected ? scheme.primary : Colors.black54,
                  ),
                  padding: const EdgeInsets.all(2),
                  child: Icon(
                    selected
                        ? Icons.check_circle
                        : Icons.radio_button_unchecked,
                    size: 18,
                    color: selected ? scheme.onPrimary : Colors.white,
                  ),
                ),
              ),
              Positioned(
                top: 2,
                right: 2,
                child: IconButton(
                  key: Key('collect-inspect-${candidate.faceId}'),
                  tooltip: l10n.collectInspectPhoto,
                  onPressed: onInspect,
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.black54,
                    foregroundColor: Colors.white,
                    minimumSize: const Size(28, 28),
                    maximumSize: const Size(32, 32),
                    padding: const EdgeInsets.all(4),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: const Icon(Icons.search, size: 16),
                ),
              ),
              if (candidate.isVideo)
                Positioned(
                  left: 4,
                  bottom: 4,
                  child: Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: const Icon(
                      Icons.videocam,
                      size: 14,
                      color: Colors.white,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BodyCollectCandidateTile extends StatelessWidget {
  const _BodyCollectCandidateTile({
    required this.candidate,
    required this.selected,
    required this.onToggle,
    required this.onInspect,
  });

  final BodyCollectCandidate candidate;
  final bool selected;
  final VoidCallback? onToggle;
  final VoidCallback onInspect;

  String _reasonLabel(AppLocalizations l10n, BodyMatchReason r) => switch (r) {
    BodyMatchReason.sameVideo => l10n.bodyReasonVideo,
    BodyMatchReason.sameSession => l10n.bodyReasonSession,
    BodyMatchReason.chestMatch => l10n.bodyReasonChest,
    BodyMatchReason.lowerMatch => l10n.bodyReasonLower,
    BodyMatchReason.osnetMatch => l10n.bodyReasonOsnet,
    BodyMatchReason.skinMatch => l10n.bodyReasonSkin,
    BodyMatchReason.molesMatch => l10n.bodyReasonMoles,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final pct = (candidate.score * 100).round();
    final reasonText = candidate.reasons
        .take(3)
        .map((r) => _reasonLabel(l10n, r))
        .join(' · ');

    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: Key('collect-body-${candidate.bodyId}'),
        borderRadius: BorderRadius.circular(12),
        onTap: onToggle,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? scheme.primary : scheme.outlineVariant,
              width: selected ? 2.2 : 1.0,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            fit: StackFit.expand,
            children: [
              CropImage(path: candidate.cropPath, expandable: false),
              Positioned(
                top: 4,
                left: 4,
                child: Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selected ? scheme.primary : Colors.black54,
                  ),
                  padding: const EdgeInsets.all(2),
                  child: Icon(
                    selected
                        ? Icons.check_circle
                        : Icons.radio_button_unchecked,
                    size: 18,
                    color: selected ? scheme.onPrimary : Colors.white,
                  ),
                ),
              ),
              Positioned(
                top: 2,
                right: 2,
                child: IconButton(
                  key: Key('collect-body-inspect-${candidate.bodyId}'),
                  tooltip: l10n.collectInspectPhoto,
                  onPressed: onInspect,
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.black54,
                    foregroundColor: Colors.white,
                    minimumSize: const Size(28, 28),
                    maximumSize: const Size(32, 32),
                    padding: const EdgeInsets.all(4),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: const Icon(Icons.search, size: 16),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 4,
                  ),
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Colors.black87],
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '$pct%',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (reasonText.isNotEmpty)
                        Text(
                          reasonText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 10,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
