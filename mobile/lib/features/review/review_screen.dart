import '../../ui/selection/selection_collection.dart';
import '../../providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/router.dart';
import '../../data/api/api_exception.dart';
import '../../data/repositories/people_repository.dart';
import '../../data/repositories/review_questions.dart';
import '../../data/repositories/review_repository.dart';
import '../../data/repositories/review_visual_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../people/person_detail_screen.dart';
import '../shared/crop_image.dart';
import '../shared/empty_state.dart';
import '../shared/person_picker.dart';
import 'review_media_viewer.dart';
import 'review_action_scope.dart';
import 'review_photo_tile.dart';
import 'review_words.dart';

/// The review lists of one kind ('person' | 'character').
final reviewMatchesProvider = StreamProvider.autoDispose
    .family<List<ReviewMatchGroup>, String>(
      (ref, kind) =>
          ref.watch(reviewRepositoryByKindProvider(kind)).watchMatches(),
    );

final reviewGroupsProvider = StreamProvider.autoDispose
    .family<List<ReviewGroupItem>, String>(
      (ref, kind) =>
          ref.watch(reviewRepositoryByKindProvider(kind)).watchGroups(),
    );

/// Faces already on a person that the audit doubts ("Are you sure these are X?").
final reviewDoubtfulProvider = StreamProvider.autoDispose
    .family<List<ReviewDoubtfulItem>, String>(
      (ref, kind) =>
          ref.watch(reviewRepositoryByKindProvider(kind)).watchDoubtful(),
    );

/// The detailed review lists for one identity kind.
class ReviewScreen extends ConsumerWidget {
  const ReviewScreen({super.key, this.kind = 'person', this.initialTab = 0});
  final int initialTab;

  /// 'person' or 'character': characters are reviewed with exactly the same four tabs.
  final String kind;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final sorting = ref.watch(manualSortRunningProvider);
    final counts =
        ref.watch(reviewCountsByKindProvider(kind)).value ??
        const ReviewCounts();
    return DefaultTabController(
      length: 5,
      initialIndex: initialTab.clamp(0, 4),
      child: ReviewActionScope(
        child: Scaffold(
          appBar: AppBar(
            title: Text(
              counts.total == 0
                  ? l10n.reviewTitle
                  : l10n.reviewTitleCount(counts.total),
            ),
            actions: [
              IconButton(
                key: const Key('review-open-quick'),
                tooltip: l10n.quickReviewTitle,
                icon: const Icon(Icons.swipe_outlined),
                onPressed: () => context.push(
                  '${Routes.review}?view=quick${kind == 'character' ? '&kind=character' : ''}',
                ),
              ),
              IconButton(
                key: const Key('review-open-queues'),
                tooltip: l10n.reviewQueues,
                icon: const Icon(Icons.playlist_play),
                onPressed: () =>
                    context.push('${Routes.review}?view=hub&kind=$kind'),
              ),
              IconButton(
                key: const Key('review-sort-now'),
                tooltip: sorting ? l10n.sorting : l10n.sortNow,
                icon: sorting
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.auto_fix_high),
                onPressed: sorting ? null : () => sortNow(context, ref),
              ),
            ],
            bottom: TabBar(
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              tabs: [
                Tab(
                  key: const Key('review-tab-matches'),
                  text: l10n.reviewTabMatches(counts.matches),
                ),
                Tab(
                  key: const Key('review-tab-groups'),
                  text: l10n.reviewTabGroups(counts.groups),
                ),
                Tab(
                  key: const Key('review-tab-duplicates'),
                  text: l10n.reviewTabDuplicates(counts.duplicates),
                ),
                Tab(
                  key: const Key('review-tab-outfits'),
                  text: l10n.reviewTabOutfits(counts.bodyLinks),
                ),
                Tab(
                  key: const Key('review-tab-doubtful'),
                  text: l10n.reviewTabDoubtful(counts.doubtful),
                ),
              ],
            ),
          ),
          body: Column(
            children: [
              if (kind == 'person') const _CompactVideosBanner(),
              Expanded(
                child: TabBarView(
                  children: [
                    _MatchesTab(kind: kind),
                    _GroupsTab(kind: kind),
                    _DuplicatesTab(kind: kind),
                    _OutfitsTab(kind: kind),
                    _DoubtfulTab(kind: kind),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Videos scanned before tracking still have a row per frame: offer to combine them once.
class _CompactVideosBanner extends ConsumerStatefulWidget {
  const _CompactVideosBanner();

  @override
  ConsumerState<_CompactVideosBanner> createState() =>
      _CompactVideosBannerState();
}

class _CompactVideosBannerState extends ConsumerState<_CompactVideosBanner> {
  (int, int)? _progress;

  Future<void> _run() async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _progress = (0, 0));
    try {
      final result = await ref
          .read(videoCompactorProvider)
          .compactAll(
            onProgress: (done, total) {
              if (mounted) setState(() => _progress = (done, total));
            },
          );
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            l10n.compactVideosDone(
              result.videos,
              result.facesRemoved,
              result.bodiesRemoved,
            ),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _progress = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final pending = ref.watch(videosToCompactProvider).value ?? 0;
    final progress = _progress;
    if (pending == 0 && progress == null) return const SizedBox.shrink();
    return Padding(
      key: const Key('review-compact-videos'),
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: progress != null
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.compactVideosRunning(
                        progress.$1 + 1 > progress.$2
                            ? progress.$2
                            : progress.$1 + 1,
                        progress.$2,
                      ),
                    ),
                    const SizedBox(height: 8),
                    LinearProgressIndicator(
                      value: progress.$2 == 0
                          ? null
                          : progress.$1 / progress.$2,
                    ),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(l10n.compactVideosBanner(pending)),
                    const SizedBox(height: 8),
                    FilledButton.tonalIcon(
                      key: const Key('review-compact-videos-run'),
                      icon: const Icon(Icons.compress),
                      label: Text(l10n.compactVideosAction),
                      onPressed: _run,
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

class ManualSortRunning extends Notifier<bool> {
  @override
  bool build() => false;

  bool begin() {
    if (state) return false;
    state = true;
    return true;
  }

  void finish() => state = false;
}

final manualSortRunningProvider = NotifierProvider<ManualSortRunning, bool>(
  ManualSortRunning.new,
);

/// Runs grouping now (also behind "Sort now" in Settings).
Future<void> sortNow(
  BuildContext context,
  WidgetRef ref, {
  bool rebuild = false,
}) async {
  final l10n = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final status = ref.read(manualSortRunningProvider.notifier);
  if (!status.begin()) return;
  var message = rebuild ? l10n.regroupFailed : l10n.sortFailed;
  try {
    final grouping = ref.read(groupingRunnerProvider);
    final run = await ref
        .read(scanEngineProvider)
        .runLibraryAction(
          rebuild ? grouping.rebuild : () => grouping.run(repairExisting: true),
        );
    message = run.skipped
        ? (rebuild ? l10n.regroupNeedsPc : l10n.sortNeedsPc)
        : rebuild
        ? l10n.regroupDone(
            run.facesRepaired,
            run.bodiesLinked,
            run.review.total,
          )
        : l10n.sortDone(
            run.assigned,
            run.newPeople,
            run.review.total,
            run.facesRepaired,
          );
  } on ApiException catch (e) {
    message = e.isGpuBusy ? l10n.gpuBusyMessage : e.message;
  } catch (e) {
    debugPrint('Sort now failed (${e.runtimeType}).');
  } finally {
    status.finish();
    if (messenger.mounted) {
      messenger
        ..removeCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }
}

// ---------------------------------------------------------------------------------------------

class _MatchesTab extends ConsumerWidget {
  const _MatchesTab({required this.kind});

  final String kind;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final groups = ref.watch(reviewMatchesProvider(kind));
    return groups.when(
      loading: () =>
          ReviewLoadingIndicator(label: l10n.reviewLoadingSuggestions),
      error: (_, _) => RetryState(
        onRetry: () => ref.invalidate(reviewMatchesProvider(kind)),
      ),
      data: (items) {
        if (items.isEmpty) {
          return EmptyState(
            icon: Icons.task_alt,
            title: l10n.reviewMatchesEmpty,
          );
        }
        final total = items.fold<int>(0, (sum, g) => sum + g.faces.length);
        return ListView.builder(
          key: const Key('review-matches'),
          padding: const EdgeInsets.all(12),
          itemCount: items.length + 1,
          itemBuilder: (context, index) {
            if (index == 0) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: FilledButton.tonalIcon(
                  key: const Key('accept-all-matches'),
                  icon: const Icon(Icons.done_all),
                  label: Text(l10n.acceptAllMatches(total)),
                  onPressed: () async {
                    final ok = await confirm(
                      context,
                      title: l10n.acceptAllMatches(total),
                      body: l10n.acceptAllMatchesBody,
                      confirmLabel: l10n.accept,
                      cancelLabel: l10n.cancel,
                    );
                    if (!ok) return;
                    final repo = reviewRepositoryFor(ref, kind);
                    if (!context.mounted) return;
                    await ReviewActionScope.run(context, () async {
                      for (final g in items) {
                        await repo.acceptMatches([
                          for (final f in g.faces) f.faceId,
                        ], g.person.id);
                      }
                    });
                  },
                ),
              );
            }
            final g = items[index - 1];
            return _MatchCard(key: ValueKey(g.person.id), group: g);
          },
        );
      },
    );
  }
}

class _MatchCard extends ConsumerStatefulWidget {
  const _MatchCard({super.key, required this.group});

  final ReviewMatchGroup group;

  @override
  ConsumerState<_MatchCard> createState() => _MatchCardState();
}

class _MatchCardState extends ConsumerState<_MatchCard> {
  final _off = <int>{};

  void _openPhotos([int index = 0, bool compare = false]) {
    final g = widget.group;
    final l = AppLocalizations.of(context);
    openReviewMedia(
      context,
      [for (final f in g.faces) ReviewTarget('f', f.faceId)],
      initialTarget: index,
      reference: g.person,
      compareInitially: compare,
      title: AppLocalizations.of(
        context,
      ).reviewMatchQuestion(personName(AppLocalizations.of(context), g.person)),
      selectedTargets: {
        for (final f in g.faces)
          if (!_off.contains(f.faceId)) ('f', f.faceId),
      },
      onSelectionChanged: (keys, selected) =>
          _setSelected(keys.map((key) => key.$2), selected),
      decisions: ReviewViewerDecisions(
        acceptLabel: l.reviewApplySelection,
        rejectLabel: l.reject,
        selectionSummary: (selected) =>
            l.reviewSelectionOutcome(selected, g.faces.length - selected),
        isEnabled: (accept) =>
            accept || g.faces.any((f) => !_off.contains(f.faceId)),
        save: (accept) async {
          if (!mounted) return false;
          await _saveSelection(g, accept: accept);
          return true;
        },
      ),
    );
  }

  void _setSelected(Iterable<int> faces, bool selected) {
    if (!mounted) return;
    setState(() {
      if (selected) {
        _off.removeAll(faces);
      } else {
        _off.addAll(faces);
      }
    });
  }

  Future<void> _saveSelection(
    ReviewMatchGroup g, {
    required bool accept,
  }) async {
    final repo = reviewRepositoryFor(ref, g.person.kind);
    if (accept) {
      await repo.answerMatchBatch(
        [for (final f in g.faces) f.faceId],
        g.person.id,
        excluded: {..._off},
      );
    } else {
      await repo.rejectMatches([
        for (final f in g.faces)
          if (!_off.contains(f.faceId)) f.faceId,
      ], g.person.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final g = widget.group;
    final chosen = [
      for (final f in g.faces)
        if (!_off.contains(f.faceId)) f.faceId,
    ];
    return Card(
      key: Key('match-card-${g.person.id}'),
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              onTap: () => context.push('${Routes.people}/${g.person.id}'),
              child: Row(
                children: [
                  PersonAvatar(cropPath: g.person.avatarCropPath, radius: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      l10n.reviewMatchQuestion(personName(l10n, g.person)),
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 128,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: g.faces.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (_, i) {
                  final f = g.faces[i];
                  return ReviewPhotoTile(
                    photoKey: Key('match-face-${f.faceId}'),
                    selectionKey: Key('match-select-${f.faceId}'),
                    cropPath: f.cropPath,
                    selected: !_off.contains(f.faceId),
                    onOpen: () => _openPhotos(i),
                    onSelect: () =>
                        _setSelected([f.faceId], _off.contains(f.faceId)),
                  );
                },
              ),
            ),
            Wrap(
              spacing: 8,
              children: [
                TextButton.icon(
                  key: Key('match-compare-${g.person.id}'),
                  icon: const Icon(Icons.compare_outlined),
                  label: Text(l10n.compare),
                  onPressed: () => _openPhotos(0, true),
                ),
                TextButton.icon(
                  key: Key('match-view-all-${g.person.id}'),
                  icon: const Icon(Icons.fullscreen),
                  label: Text(l10n.reviewViewAll(g.faces.length)),
                  onPressed: _openPhotos,
                ),
              ],
            ),
            Text(
              l10n.reviewSelectionOutcome(
                chosen.length,
                g.faces.length - chosen.length,
              ),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  key: Key('match-accept-${g.person.id}'),
                  onPressed: () => ReviewActionScope.run(
                    context,
                    () => _saveSelection(g, accept: true),
                  ),
                  child: Text(
                    chosen.isEmpty
                        ? l10n.notThem(g.faces.length)
                        : l10n.addFacesTo(chosen.length),
                  ),
                ),
                OutlinedButton(
                  key: Key('match-reject-${g.person.id}'),
                  onPressed: chosen.isEmpty
                      ? null
                      : () => ReviewActionScope.run(
                          context,
                          () => _saveSelection(g, accept: false),
                        ),
                  child: Text(l10n.notThem(chosen.length)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------

class _GroupsTab extends ConsumerWidget {
  const _GroupsTab({required this.kind});

  final String kind;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final groups = ref.watch(reviewGroupsProvider(kind));
    return groups.when(
      loading: () =>
          ReviewLoadingIndicator(label: l10n.reviewLoadingSuggestions),
      error: (_, _) =>
          RetryState(onRetry: () => ref.invalidate(reviewGroupsProvider(kind))),
      data: (items) {
        if (items.isEmpty) {
          return EmptyState(
            icon: Icons.task_alt,
            title: l10n.reviewGroupsEmpty,
          );
        }
        return ListView.builder(
          key: const Key('review-groups'),
          padding: const EdgeInsets.all(12),
          itemCount: items.length + 1,
          itemBuilder: (context, index) {
            if (index == 0) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: FilledButton.tonalIcon(
                  key: const Key('create-all-groups'),
                  icon: const Icon(Icons.group_add_outlined),
                  label: Text(l10n.createAllGroups(items.length)),
                  onPressed: () => ReviewActionScope.run(context, () async {
                    final review = reviewRepositoryFor(ref, kind);
                    for (final g in items) {
                      await review.createPersonFromGroup(
                        faceIds: [for (final f in g.faces) f.faceId],
                      );
                      await review.forgetGroup(g.id);
                    }
                  }),
                ),
              );
            }
            final g = items[index - 1];
            return _GroupCard(key: ValueKey(g.id), group: g, kind: kind);
          },
        );
      },
    );
  }
}

class _GroupCard extends ConsumerStatefulWidget {
  const _GroupCard({super.key, required this.group, required this.kind});

  final ReviewGroupItem group;
  final String kind;

  @override
  ConsumerState<_GroupCard> createState() => _GroupCardState();
}

class _GroupCardState extends ConsumerState<_GroupCard> {
  final _name = TextEditingController();
  final _off = <int>{};

  void _openPhotos([int index = 0]) {
    final g = widget.group;
    openReviewMedia(
      context,
      [for (final f in g.faces) ReviewTarget('f', f.faceId)],
      initialTarget: index,
      title: AppLocalizations.of(context).reviewGroupQuestion,
      selectedTargets: {
        for (final f in g.faces)
          if (!_off.contains(f.faceId)) ('f', f.faceId),
      },
      onSelectionChanged: (keys, selected) {
        if (mounted) {
          setState(() {
            if (selected) {
              _off.removeAll(keys.map((key) => key.$2));
            } else {
              _off.addAll(keys.map((key) => key.$2));
            }
          });
        }
      },
    );
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final g = widget.group;
    final ids = [
      for (final f in g.faces)
        if (!_off.contains(f.faceId)) f.faceId,
    ];
    return Card(
      key: Key('group-card-${g.id}'),
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.reviewGroupQuestion,
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 8),
            Text(
              l10n.reviewGroupHelp,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 128,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: g.faces.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (_, i) {
                  final f = g.faces[i];
                  return ReviewPhotoTile(
                    photoKey: Key('group-face-${f.faceId}'),
                    selectionKey: Key('group-select-${f.faceId}'),
                    cropPath: f.cropPath,
                    selected: !_off.contains(f.faceId),
                    onSelect: () => setState(() {
                      if (!_off.remove(f.faceId)) _off.add(f.faceId);
                    }),
                    onOpen: () => _openPhotos(i),
                  );
                },
              ),
            ),
            TextButton.icon(
              key: Key('group-view-all-${g.id}'),
              icon: const Icon(Icons.fullscreen),
              label: Text(l10n.reviewViewAll(g.faces.length)),
              onPressed: _openPhotos,
            ),
            Text(
              l10n.reviewSelectionOutcome(
                ids.length,
                g.faces.length - ids.length,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              key: Key('group-name-${g.id}'),
              controller: _name,
              textCapitalization: TextCapitalization.words,
              decoration: InputDecoration(
                isDense: true,
                border: const OutlineInputBorder(),
                labelText: l10n.personNameLabel,
                hintText: l10n.personNameOptional,
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                FilledButton(
                  key: Key('group-create-${g.id}'),
                  onPressed: ids.isEmpty
                      ? null
                      : () => ReviewActionScope.run(context, () async {
                          await reviewRepositoryFor(
                            ref,
                            widget.kind,
                          ).answerGroup(
                            groupId: g.id,
                            faceIds: [for (final f in g.faces) f.faceId],
                            excluded: {..._off},
                            name: _name.text,
                          );
                        }),
                  child: Text(l10n.createPerson),
                ),
                OutlinedButton(
                  key: Key('group-add-${g.id}'),
                  onPressed: ids.isEmpty
                      ? null
                      : () async {
                          final choice = await pickPerson(
                            context,
                            allowNew: false,
                            title: l10n.addToPerson,
                            kind: widget.kind,
                          );
                          if (choice?.personId == null) return;
                          final review = reviewRepositoryFor(ref, widget.kind);
                          if (!context.mounted) return;
                          await ReviewActionScope.run(context, () async {
                            await review.answerGroup(
                              groupId: g.id,
                              faceIds: [for (final f in g.faces) f.faceId],
                              excluded: {..._off},
                              personId: choice!.personId!,
                            );
                          });
                        },
                  child: Text(l10n.addToPerson),
                ),
                TextButton(
                  key: Key('group-dismiss-${g.id}'),
                  onPressed: () => ReviewActionScope.run(context, () async {
                    await reviewRepositoryFor(
                      ref,
                      widget.kind,
                    ).dismissGroup(g.id);
                  }),
                  child: Text(l10n.notAPerson),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------

class _DuplicatesTab extends ConsumerWidget {
  const _DuplicatesTab({required this.kind});

  final String kind;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final items = ref.watch(reviewDuplicatesProvider(kind));
    return items.when(
      loading: () =>
          ReviewLoadingIndicator(label: l10n.reviewLoadingSuggestions),
      error: (_, _) => RetryState(
        onRetry: () => ref.invalidate(reviewDuplicatesProvider(kind)),
      ),
      data: (pairs) {
        if (pairs.isEmpty) {
          return EmptyState(
            icon: Icons.task_alt,
            title: l10n.reviewDuplicatesEmpty,
          );
        }
        return SelectionCollection<ReviewDuplicateItem>(
          name: 'review-pairs',
          items: pairs,
          idOf: (d) => '${d.a.id}:${d.b.id}',
          actions: (_) => [
            CollectionAction<ReviewDuplicateItem>(
              id: 'distinct',
              label: l10n.differentPeople,
              icon: Icons.person_off_outlined,
              run: (context, selected) async {
                await ref.read(databaseProvider).transaction(() async {
                  for (final pair in selected) {
                    await peopleRepositoryFor(
                      ref,
                      kind,
                    ).markDistinct(pair.a.id, pair.b.id);
                  }
                });
                return true;
              },
            ),
          ],
          builder: (context, selection) => ListView.builder(
            key: const Key('review-duplicates'),
            padding: const EdgeInsets.all(12),
            itemCount: pairs.length,
            itemBuilder: (context, index) {
              final d = pairs[index];
              return selection.tile(
                d,
                child: Card(
                  key: Key('dup-card-${d.a.id}-${d.b.id}'),
                  margin: const EdgeInsets.only(bottom: 12),
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: _PersonChip(person: d.a, reference: d.b),
                            ),
                            const Icon(Icons.compare_arrows),
                            Expanded(
                              child: _PersonChip(person: d.b, reference: d.a),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          scoreLabel(
                            l10n,
                            advanced: ref.watch(reviewAdvancedProvider),
                            kind: ReviewQuestionKind.duplicate,
                            score: d.score,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          children: [
                            FilledButton(
                              key: Key('dup-compare-${d.a.id}-${d.b.id}'),
                              onPressed: () => context.push(
                                '${Routes.merge}/${d.a.id}/${d.b.id}',
                              ),
                              child: Text(l10n.compare),
                            ),
                            OutlinedButton(
                              key: Key('dup-distinct-${d.a.id}-${d.b.id}'),
                              onPressed: () => ReviewActionScope.run(
                                context,
                                () => peopleRepositoryFor(
                                  ref,
                                  kind,
                                ).markDistinct(d.a.id, d.b.id),
                              ),
                              child: Text(l10n.differentPeople),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }
}

class _PersonChip extends StatelessWidget {
  const _PersonChip({required this.person, required this.reference});

  final PersonSummary person;
  final PersonSummary reference;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      children: [
        PersonAvatar(cropPath: person.avatarCropPath, radius: 30),
        const SizedBox(height: 4),
        Text(
          personName(l10n, person),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        Text(
          l10n.facesCount(person.faceCount),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        TextButton(
          onPressed: () => reviewPersonPhotos(
            context,
            person.id,
            personName(l10n, person),
            reference: reference,
          ),
          child: Text(l10n.reviewViewAll(person.faceCount)),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------------------------

/// "Are you sure these are Sara?": her faces that do not look like the rest, worst first, in batches.
/// The quick review answers the same batches one face at a time; here a whole batch is one tap.
class _DoubtfulTab extends ConsumerWidget {
  const _DoubtfulTab({required this.kind});

  final String kind;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = ref.watch(reviewDoubtfulProvider(kind));
    return items.when(
      loading: () => ReviewLoadingIndicator(
        label: AppLocalizations.of(context).reviewLoadingSuggestions,
      ),
      error: (_, _) => RetryState(
        onRetry: () => ref.invalidate(reviewDoubtfulProvider(kind)),
      ),
      data: (batches) {
        if (batches.isEmpty) {
          return const EmptyState(
            icon: Icons.verified_outlined,
            title: 'Every face looks like its person',
            body:
                'Sort now checks the faces already on people - the ones you named too - and lists the odd ones here.',
          );
        }
        final repo = reviewRepositoryFor(ref, kind);
        return SelectionCollection<ReviewDoubtfulItem>(
          name: 'review-doubtful-batches',
          items: batches,
          idOf: (b) => '${b.person.id}:${b.faces.first.faceId}',
          actions: (_) => [
            for (final accepted in [true, false])
              CollectionAction<ReviewDoubtfulItem>(
                id: accepted ? 'confirm' : 'remove',
                label: accepted
                    ? 'Confirm selected batches'
                    : 'Remove selected wrong assignments',
                icon: accepted ? Icons.check : Icons.person_off_outlined,
                run: (context, selected) async {
                  await ref.read(databaseProvider).transaction(() async {
                    for (final batch in selected) {
                      final ids = batch.faces.map((f) => f.faceId);
                      if (accepted) {
                        await repo.confirmDoubtful(ids, batch.person.id);
                      } else {
                        await repo.removeDoubtful(ids, batch.person.id);
                      }
                    }
                  });
                  return true;
                },
              ),
          ],
          builder: (context, selection) => ListView.builder(
            key: const Key('review-doubtful'),
            padding: const EdgeInsets.all(12),
            itemCount: batches.length,
            itemBuilder: (context, index) {
              final b = batches[index];
              return selection.tile(
                b,
                child: Card(
                  key: Key('doubtful-${b.person.id}-${b.faces.first.faceId}'),
                  margin: const EdgeInsets.only(bottom: 12),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            PersonAvatar(
                              cropPath: b.person.avatarCropPath,
                              radius: 20,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Are you sure these are ${personName(AppLocalizations.of(context), b.person)}? '
                                '(${b.faces.length} of ${b.remaining})',
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (var i = 0; i < b.faces.length; i++)
                              InkWell(
                                onTap: () => openReviewMedia(
                                  context,
                                  [
                                    for (final f in b.faces)
                                      ReviewTarget('f', f.faceId),
                                  ],
                                  initialTarget: i,
                                  reference: b.person,
                                  compareInitially: true,
                                ),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(8),
                                  child: SizedBox(
                                    width: 64,
                                    height: 64,
                                    child: CropImage(path: b.faces[i].cropPath),
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton(
                                key: Key('doubtful-remove-${b.person.id}'),
                                onPressed: () => ReviewActionScope.run(
                                  context,
                                  () => repo.removeDoubtful([
                                    for (final f in b.faces) f.faceId,
                                  ], b.person.id),
                                ),
                                child: Text(
                                  AppLocalizations.of(
                                    context,
                                  ).notThem(b.faces.length),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: FilledButton(
                                key: Key('doubtful-confirm-${b.person.id}'),
                                onPressed: () => ReviewActionScope.run(
                                  context,
                                  () => repo.confirmDoubtful([
                                    for (final f in b.faces) f.faceId,
                                  ], b.person.id),
                                ),
                                child: Text(
                                  AppLocalizations.of(context).accept,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }
}

class _OutfitsTab extends ConsumerWidget {
  const _OutfitsTab({required this.kind});

  final String kind;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final items = ref.watch(reviewBodyLinksProvider(kind));
    return items.when(
      loading: () =>
          ReviewLoadingIndicator(label: l10n.reviewLoadingSuggestions),
      error: (_, _) => RetryState(
        onRetry: () => ref.invalidate(reviewBodyLinksProvider(kind)),
      ),
      data: (links) {
        if (links.isEmpty) {
          return EmptyState(
            icon: Icons.task_alt,
            title: l10n.reviewOutfitsEmpty,
          );
        }
        final repo = reviewRepositoryFor(ref, kind);
        return SelectionCollection<ReviewBodyLinkItem>(
          name: 'review-body-links',
          items: links,
          idOf: (l) => l.bodyId,
          actions: (_) => [
            for (final accepted in [true, false])
              CollectionAction<ReviewBodyLinkItem>(
                id: accepted ? 'accept' : 'reject',
                label: accepted
                    ? 'Accept selected links'
                    : 'Reject selected links',
                icon: accepted ? Icons.check : Icons.close,
                run: (context, selected) async {
                  await ref.read(databaseProvider).transaction(() async {
                    for (final link in selected) {
                      if (accepted) {
                        await repo.acceptBodyLink(link.bodyId, link.person.id);
                      } else {
                        await repo.rejectBodyLink(link.bodyId, link.person.id);
                      }
                    }
                  });
                  return true;
                },
              ),
          ],
          builder: (context, selection) => ListView.builder(
            key: const Key('review-outfits'),
            padding: const EdgeInsets.all(12),
            itemCount: links.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) {
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: FilledButton.tonalIcon(
                    key: const Key('accept-all-outfits'),
                    icon: const Icon(Icons.done_all),
                    label: Text(l10n.acceptAllOutfits(links.length)),
                    onPressed: () => ReviewActionScope.run(context, () async {
                      for (final l in links) {
                        await repo.acceptBodyLink(l.bodyId, l.person.id);
                      }
                    }),
                  ),
                );
              }
              final l = links[index - 1];
              return selection.tile(l, child: _OutfitCard(link: l));
            },
          ),
        );
      },
    );
  }
}

class _OutfitCard extends ConsumerWidget {
  const _OutfitCard({required this.link});
  final ReviewBodyLinkItem link;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final name = personName(l, link.person);
    final repo = reviewRepositoryFor(ref, link.person.kind);
    void view({bool compare = false}) => openReviewMedia(
      context,
      [ReviewTarget('b', link.bodyId)],
      title: l.reviewOutfitQuestion(name),
      reference: link.person,
      compareInitially: compare,
      decisions: ReviewViewerDecisions(
        acceptLabel: l.reviewYesPerson(name),
        rejectLabel: l.reviewNotPerson,
        save: (yes) async {
          if (yes) {
            await repo.acceptBodyLink(link.bodyId, link.person.id);
          } else {
            await repo.rejectBodyLink(link.bodyId, link.person.id);
          }
          return true;
        },
      ),
    );
    return Card(
      key: Key('outfit-card-${link.bodyId}'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l.reviewOutfitQuestion(name),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              l.reviewOutfitHelp,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                InkWell(
                  onTap: view,
                  child: SizedBox(
                    width: 96,
                    height: 128,
                    child: CropImage(
                      path: link.cropPath,
                      placeholderIcon: Icons.accessibility_new,
                    ),
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: Icon(Icons.compare_arrows),
                ),
                Expanded(
                  child: Column(
                    children: [
                      PersonAvatar(
                        cropPath: link.person.avatarCropPath,
                        radius: 36,
                      ),
                      const SizedBox(height: 8),
                      Text(name),
                    ],
                  ),
                ),
              ],
            ),
            Text(
              scoreLabel(
                l,
                advanced: ref.watch(reviewAdvancedProvider),
                kind: ReviewQuestionKind.outfit,
                score: link.confidence,
                method: link.method,
              ),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            Wrap(
              spacing: 8,
              children: [
                TextButton.icon(
                  key: Key('outfit-view-${link.bodyId}'),
                  onPressed: view,
                  icon: const Icon(Icons.fullscreen),
                  label: Text(l.reviewFullPhoto),
                ),
                TextButton.icon(
                  icon: const Icon(Icons.compare_outlined),
                  onPressed: () => view(compare: true),
                  label: Text(l.compare),
                ),
              ],
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  key: Key('outfit-accept-${link.bodyId}'),
                  onPressed: () => ReviewActionScope.run(
                    context,
                    () => repo.acceptBodyLink(link.bodyId, link.person.id),
                  ),
                  child: Text(l.reviewYesPerson(name)),
                ),
                OutlinedButton(
                  key: Key('outfit-reject-${link.bodyId}'),
                  onPressed: () => ReviewActionScope.run(
                    context,
                    () => repo.rejectBodyLink(link.bodyId, link.person.id),
                  ),
                  child: Text(l.reviewNotPerson),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
