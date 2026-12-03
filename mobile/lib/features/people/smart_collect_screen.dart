import 'dart:math' as math;

import 'package:drift/drift.dart' show Variable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/people_repository.dart';
import '../../domain/grouping/person_collector_service.dart';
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
  CollectSnapshot? _snapshot;
  Object? _error;
  bool _loading = true;
  bool _busy = false;
  CollectBand _band = CollectBand.almostCertain;
  final Set<int> _selectedFaces = {};
  final Set<int> _selectedRadarIds = {};
  bool _rejectUncheckedAlmostCertain = true;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final version = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final snapshot = await ref
          .read(personCollectorServiceProvider)
          .scanForPerson(widget.personId);
      if (!mounted || version != _generation) return;
      _applySnapshot(snapshot);
    } catch (e) {
      if (!mounted || version != _generation) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  void _applySnapshot(CollectSnapshot snapshot) {
    setState(() {
      _snapshot = snapshot;
      _loading = false;
      _error = null;
      _selectedFaces
        ..clear()
        ..addAll(snapshot.almostCertain.map((c) => c.faceId));
      _selectedRadarIds.clear();
    });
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
    if (snapshot == null || _busy) return;
    final rejectIds = _rejectUncheckedAlmostCertain
        ? _uncheckedAlmostCertain(snapshot)
        : const <int>[];
    final acceptIds = _selectedFaces.toList();
    if (acceptIds.isEmpty && rejectIds.isEmpty) return;

    setState(() => _busy = true);
    final l10n = AppLocalizations.of(context);
    try {
      final result = await ref
          .read(personCollectorServiceProvider)
          .commitBatch(
            personId: widget.personId,
            acceptFaceIds: acceptIds,
            rejectFaceIds: rejectIds,
            peopleRepo: peopleRepositoryFor(ref, snapshot.personKind),
          );
      if (!mounted) return;
      _applySnapshot(result.snapshot);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              l10n.smartCollectAddedSummary(
                result.addedCount,
                result.snapshot.almostCertain.length,
              ),
            ),
          ),
        );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('$e')));
    } finally {
      if (mounted) setState(() => _busy = false);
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

    setState(() => _busy = true);
    try {
      final result = await ref
          .read(personCollectorServiceProvider)
          .commitBatch(
            personId: widget.personId,
            acceptFaceIds: const [],
            rejectFaceIds: inBand,
            peopleRepo: peopleRepositoryFor(ref, snapshot.personKind),
          );
      if (!mounted) return;
      _applySnapshot(result.snapshot);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('$e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _mergeSelectedRadar() async {
    final snapshot = _snapshot;
    if (snapshot == null || _selectedRadarIds.isEmpty || _busy) return;
    setState(() => _busy = true);
    final l10n = AppLocalizations.of(context);
    final repo = peopleRepositoryFor(ref, snapshot.personKind);
    var merged = 0;
    String? blockedMessage;
    try {
      for (final sourceId in _selectedRadarIds.toList()) {
        try {
          await repo.mergePeople(
            sourceId: sourceId,
            targetId: widget.personId,
            allowSharedFrames: false,
          );
          merged++;
        } on MergeBlockedException catch (e) {
          blockedMessage ??= e.message;
        }
      }
      final updated = await ref
          .read(personCollectorServiceProvider)
          .scanForPerson(widget.personId);
      if (!mounted) return;
      _applySnapshot(updated);
      final msg = blockedMessage != null && merged == 0
          ? blockedMessage
          : blockedMessage != null
          ? '${l10n.mergeRadarMerged(merged)} · $blockedMessage'
          : l10n.mergeRadarMerged(merged);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(msg)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('$e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _inspectCandidate(CollectCandidate c) async {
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
        !_busy &&
        snapshot != null &&
        (_selectedFaces.isNotEmpty ||
            (_rejectUncheckedAlmostCertain && uncheckedAlmost.isNotEmpty));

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
            onPressed: _busy || _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading
          ? const LoadingBox()
          : _error != null || snapshot == null
          ? RetryState(onRetry: _load)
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
                        if (snapshot.mergeRadar.isNotEmpty) ...[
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
                                  for (final cand in snapshot.mergeRadar)
                                    _MergeRadarTile(
                                      candidate: cand,
                                      selected: _selectedRadarIds.contains(
                                        cand.person.id,
                                      ),
                                      onToggle: _busy
                                          ? null
                                          : () => setState(() {
                                              if (!_selectedRadarIds.remove(
                                                cand.person.id,
                                              )) {
                                                _selectedRadarIds.add(
                                                  cand.person.id,
                                                );
                                              }
                                            }),
                                    ),
                                  const SizedBox(height: 8),
                                  FilledButton.tonalIcon(
                                    key: const Key('collect-merge-btn'),
                                    onPressed: _selectedRadarIds.isEmpty || _busy
                                        ? null
                                        : _mergeSelectedRadar,
                                    icon: const Icon(Icons.merge),
                                    label: Text(
                                      l10n.mergeRadarButton(
                                        _selectedRadarIds.length,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: 12),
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
                                onPressed: _busy
                                    ? null
                                    : () => setState(() {
                                        _selectedFaces.addAll(
                                          currentList.map((c) => c.faceId),
                                        );
                                      }),
                                child: Text(l10n.selectAll),
                              ),
                              TextButton(
                                key: const Key('collect-clear'),
                                onPressed: _busy
                                    ? null
                                    : () => setState(() {
                                        _selectedFaces.removeAll(
                                          currentList.map((c) => c.faceId),
                                        );
                                      }),
                                child: Text(l10n.collectClearSelection),
                              ),
                              if (_band == CollectBand.almostCertain &&
                                  uncheckedAlmost.isNotEmpty)
                                FilterChip(
                                  key: const Key(
                                    'collect-reject-unchecked-toggle',
                                  ),
                                  label: Text(l10n.smartCollectRejectUnchecked),
                                  selected: _rejectUncheckedAlmostCertain,
                                  onSelected: _busy
                                      ? null
                                      : (v) => setState(
                                          () =>
                                              _rejectUncheckedAlmostCertain = v,
                                        ),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (currentList.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: EmptyState(
                      icon: Icons.face_retouching_natural_outlined,
                      title: l10n.smartCollectEmpty,
                      body: l10n.smartCollectEmptyBody,
                    ),
                  )
                else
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
                          onToggle: _busy
                              ? null
                              : () => setState(() {
                                  if (!_selectedFaces.remove(c.faceId)) {
                                    _selectedFaces.add(c.faceId);
                                  }
                                }),
                          onInspect: () => _inspectCandidate(c),
                        );
                      },
                    ),
                  ),
              ],
            ),
      bottomNavigationBar: snapshot == null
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
                child: Row(
                  children: [
                    if (bandSelectedCount > 0) ...[
                      Flexible(
                        child: OutlinedButton(
                          key: const Key('collect-reject-btn'),
                          onPressed: _busy ? null : _rejectSelectedInBand,
                          child: Text(
                            l10n.smartCollectRejectSelected(bandSelectedCount),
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
                        icon: _busy
                            ? const SizedBox.square(
                                dimension: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.check),
                        label: Text(
                          l10n.smartCollectConfirmAdd(_selectedFaces.length),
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

class _MergeRadarTile extends StatelessWidget {
  const _MergeRadarTile({
    required this.candidate,
    required this.selected,
    required this.onToggle,
  });

  final MergeRadarCandidate candidate;
  final bool selected;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final cue = candidate.score >= 0.55
        ? l10n.likelihoodVeryLikely
        : l10n.likelihoodLikely;

    return InkWell(
      key: Key('radar-item-${candidate.person.id}'),
      borderRadius: BorderRadius.circular(12),
      onTap: onToggle,
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? scheme.primaryContainer.withValues(alpha: 0.35)
              : scheme.surfaceContainer,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? scheme.primary : scheme.outlineVariant,
          ),
        ),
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
                        itemCount: math.min(4, candidate.sampleCropPaths.length),
                        separatorBuilder: (_, _) => const SizedBox(width: 6),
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
