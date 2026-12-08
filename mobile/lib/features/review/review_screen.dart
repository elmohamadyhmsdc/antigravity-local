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
import 'magic_organize_flow.dart';
import 'review_media_viewer.dart';
import 'review_action_scope.dart';
import 'review_assignment_card.dart';
import 'review_case_card.dart';
import 'review_group_actions.dart';
import 'review_photo_tile.dart';
import 'review_queue_page.dart';
import 'review_tab_navigation.dart';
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

  /// 'person' or 'character': both use the same review queues.
  final String kind;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final sorting = ref.watch(manualSortRunningProvider);
    final counts = ref.watch(reviewCountsByKindProvider(kind)).value;
    final theme = Theme.of(context);
    final fontFamily = theme.textTheme.labelMedium?.fontFamily;
    ButtonStyle? queueButtonType(ButtonStyle? style) {
      final text = style?.textStyle;
      if (style == null || text == null) return style;
      return style.copyWith(
        textStyle: WidgetStateProperty.resolveWith(
          (states) => text.resolve(states)?.copyWith(fontFamily: fontFamily),
        ),
      );
    }

    return DefaultTabController(
      length: 5,
      initialIndex: initialTab.clamp(0, 4),
      child: ReviewActionScope(
        child: Theme(
          data: theme.copyWith(
            appBarTheme: theme.appBarTheme.copyWith(
              titleTextStyle: theme.appBarTheme.titleTextStyle?.copyWith(
                fontFamily: fontFamily,
              ),
            ),
            filledButtonTheme: FilledButtonThemeData(
              style: queueButtonType(theme.filledButtonTheme.style),
            ),
            outlinedButtonTheme: OutlinedButtonThemeData(
              style: queueButtonType(theme.outlinedButtonTheme.style),
            ),
            textButtonTheme: TextButtonThemeData(
              style: queueButtonType(theme.textButtonTheme.style),
            ),
          ),
          child: Scaffold(
            appBar: AppBar(
              title: Text(
                counts == null || counts.total == 0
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
                  tooltip: sorting ? l10n.sorting : l10n.magicOrganizeTitle,
                  icon: sorting
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.auto_fix_high),
                  onPressed: sorting
                      ? null
                      : () => runMagicOrganize(context, ref),
                ),
              ],
            ),
            body: Column(
              children: [
                ReviewTabNavigation(
                  tabs: [
                    (
                      id: 'matches',
                      label: l10n.reviewFacesTab,
                      icon: Icons.face_outlined,
                      count: counts?.matches,
                    ),
                    (
                      id: 'groups',
                      label: l10n.reviewGroupsTab,
                      icon: Icons.group_add_outlined,
                      count: counts?.groups,
                    ),
                    (
                      id: 'duplicates',
                      label: l10n.reviewDuplicatesTab,
                      icon: Icons.compare_arrows,
                      count: counts?.duplicates,
                    ),
                    (
                      id: 'outfits',
                      label: l10n.reviewBodiesTab,
                      icon: Icons.accessibility_new,
                      count: counts?.bodyLinks,
                    ),
                    (
                      id: 'doubtful',
                      label: l10n.reviewCheckTab,
                      icon: Icons.fact_check_outlined,
                      count: counts?.doubtful,
                    ),
                  ],
                ),
                const CascadeLearnedBanner(),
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

bool _matchesPerson(AppLocalizations l, PersonSummary person, String query) =>
    personName(l, person).toLowerCase().contains(query);

class _MatchesTab extends ConsumerWidget {
  const _MatchesTab({required this.kind});

  final String kind;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final repo = reviewRepositoryFor(ref, kind);
    final database = ref.read(databaseProvider);

    Future<bool> decide(List<ReviewMatchGroup> groups, bool accept) async {
      await database.transaction(() async {
        for (final group in groups) {
          final ids = [for (final face in group.faces) face.faceId];
          if (accept) {
            await repo.acceptMatches(ids, group.person.id);
          } else {
            await repo.rejectMatches(ids, group.person.id);
          }
        }
      });
      return true;
    }

    return ReviewQueuePage<ReviewMatchGroup>(
      key: PageStorageKey(('review-matches', kind)),
      id: 'review-matches',
      tabIndex: 0,
      title: l.reviewQueueMatches,
      emptyTitle: l.reviewMatchesEmpty,
      icon: Icons.face_outlined,
      data: ref.watch(reviewMatchesProvider(kind)),
      retry: () => ref.invalidate(reviewMatchesProvider(kind)),
      idOf: (group) => group.person.id,
      summary: (groups) => l.reviewFaceOverview(
        groups.fold(0, (sum, group) => sum + group.faces.length),
        groups.length,
      ),
      matchesSearch: (group, query) => _matchesPerson(l, group.person, query),
      options: [
        ReviewQueueOption(
          'most',
          l.reviewMostFaces,
          compare: (a, b) => b.faces.length.compareTo(a.faces.length),
        ),
      ],
      itemBuilder: (_, group) =>
          _MatchCard(key: ValueKey(group.person.id), group: group),
      selectionActions: (_) => [
        CollectionAction(
          id: 'accept',
          label: l.reviewAcceptCases,
          icon: Icons.done_all,
          confirmation: l.reviewAcceptShownBody,
          run: (_, groups) => decide(groups, true),
        ),
        CollectionAction(
          id: 'reject',
          label: l.reviewRejectCases,
          icon: Icons.person_off_outlined,
          confirmation: l.reviewRejectCasesBody,
          run: (_, groups) => decide(groups, false),
        ),
      ],
      bulkAction: (context, shown) {
        final count = shown.fold(0, (sum, group) => sum + group.faces.length);
        return TextButton.icon(
          key: const Key('accept-all-matches'),
          icon: const Icon(Icons.done_all, size: 18),
          label: Text(l.acceptAllMatches(count)),
          onPressed: () async {
            final ok = await confirm(
              context,
              title: l.acceptAllMatches(count),
              body: l.reviewAcceptShownBody,
              confirmLabel: l.accept,
              cancelLabel: l.cancel,
            );
            if (!ok || !context.mounted) return;
            await ReviewActionScope.run(context, () async {
              await decide(shown, true);
            });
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

class _MatchCardState extends ConsumerState<_MatchCard>
    with AutomaticKeepAliveClientMixin<_MatchCard> {
  final _off = <int>{};

  @override
  bool get wantKeepAlive => _off.isNotEmpty;

  void _openPhotos([int index = 0, bool compare = false]) {
    final g = widget.group;
    final l = AppLocalizations.of(context);
    final advanced = ref.read(reviewAdvancedProvider);
    final scores = {for (final face in g.faces) face.faceId: face.score};
    openReviewMedia(
      context,
      [for (final f in g.faces) ReviewTarget('f', f.faceId)],
      initialTarget: index,
      reference: g.person,
      compareInitially: compare,
      evidence: (target) => switch (scores[target.id]) {
        final score? => scoreLabel(
          l,
          advanced: advanced,
          kind: ReviewQuestionKind.match,
          score: score,
        ),
        null => null,
      },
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
    updateKeepAlive();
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
    super.build(context);
    final l10n = AppLocalizations.of(context);
    final g = widget.group;
    final chosen = [
      for (final f in g.faces)
        if (!_off.contains(f.faceId)) f.faceId,
    ];
    return ReviewCaseCard(
      key: Key('match-card-${g.person.id}'),
      heading: ReviewCaseHeading(
        title: l10n.reviewMatchQuestion(personName(l10n, g.person)),
        subtitle: l10n.reviewSelectionOutcome(
          chosen.length,
          g.faces.length - chosen.length,
        ),
        trailing: PopupMenuButton<bool>(
          tooltip: l10n.peopleAction('more'),
          onSelected: (profile) {
            if (profile) {
              context.push('${Routes.people}/${g.person.id}');
            } else {
              _openPhotos();
            }
          },
          itemBuilder: (_) => [
            PopupMenuItem(value: true, child: Text(l10n.reviewOpenProfile)),
            PopupMenuItem(
              value: false,
              key: Key('match-view-all-${g.person.id}'),
              child: Text(l10n.reviewViewAll(g.faces.length)),
            ),
          ],
        ),
      ),
      evidence: ReviewEvidenceStrip(
        label: l10n.reviewCandidatesLabel,
        reference: ReviewEvidenceTile(
          key: Key('match-compare-${g.person.id}'),
          title: l10n.reviewKnownFaceLabel,
          subtitle: l10n.compare,
          cropPath: g.person.avatarCropPath,
          onTap: () => _openPhotos(0, true),
        ),
        itemCount: g.faces.length,
        itemBuilder: (_, i) {
          final f = g.faces[i];
          return ReviewPhotoTile(
            photoKey: Key('match-face-${f.faceId}'),
            selectionKey: Key('match-select-${f.faceId}'),
            cropPath: f.cropPath,
            selected: !_off.contains(f.faceId),
            onOpen: () => _openPhotos(i),
            onSelect: () => _setSelected([f.faceId], _off.contains(f.faceId)),
          );
        },
      ),
      actions: ReviewCaseActions(
        primary: FilledButton(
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
        secondary: OutlinedButton(
          key: Key('match-reject-${g.person.id}'),
          onPressed: chosen.isEmpty
              ? null
              : () => ReviewActionScope.run(
                  context,
                  () => _saveSelection(g, accept: false),
                ),
          child: Text(l10n.notThem(chosen.length)),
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
    final l = AppLocalizations.of(context);
    final repo = reviewRepositoryFor(ref, kind);
    final database = ref.read(databaseProvider);

    Future<bool> decide(List<ReviewGroupItem> groups, bool create) async {
      await database.transaction(() async {
        for (final group in groups) {
          if (create) {
            await repo.createPersonFromGroup(
              faceIds: [for (final face in group.faces) face.faceId],
            );
            await repo.forgetGroup(group.id);
          } else {
            await repo.dismissGroup(group.id);
          }
        }
      });
      return true;
    }

    return ReviewQueuePage<ReviewGroupItem>(
      key: PageStorageKey(('review-groups', kind)),
      id: 'review-groups',
      tabIndex: 1,
      title: l.reviewQueueGroups,
      emptyTitle: l.reviewGroupsEmpty,
      icon: Icons.group_add_outlined,
      data: ref.watch(reviewGroupsProvider(kind)),
      retry: () => ref.invalidate(reviewGroupsProvider(kind)),
      idOf: (group) => group.id,
      summary: (groups) => l.reviewGroupsOverview(
        groups.length,
        groups.fold(0, (sum, group) => sum + group.faces.length),
      ),
      options: [
        ReviewQueueOption(
          'largest',
          l.reviewLargestGroups,
          compare: (a, b) => b.faces.length.compareTo(a.faces.length),
        ),
        ReviewQueueOption(
          'smallest',
          l.reviewSmallestGroups,
          compare: (a, b) => a.faces.length.compareTo(b.faces.length),
        ),
      ],
      itemBuilder: (_, group) =>
          _GroupCard(key: ValueKey(group.id), group: group, kind: kind),
      selectionActions: (_) => [
        CollectionAction(
          id: 'create',
          label: l.reviewCreateSelectedGroups,
          icon: Icons.group_add_outlined,
          run: (_, groups) => decide(groups, true),
        ),
        CollectionAction(
          id: 'dismiss',
          label: l.reviewDismissGroups,
          icon: Icons.visibility_off_outlined,
          run: (_, groups) => decide(groups, false),
        ),
      ],
      bulkAction: (context, shown) => TextButton.icon(
        key: const Key('create-all-groups'),
        icon: const Icon(Icons.group_add_outlined, size: 18),
        label: Text(l.createAllGroups(shown.length)),
        onPressed: () => ReviewActionScope.run(context, () async {
          await decide(shown, true);
        }),
      ),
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

class _GroupCardState extends ConsumerState<_GroupCard>
    with AutomaticKeepAliveClientMixin<_GroupCard> {
  final _name = TextEditingController();
  final _off = <int>{};

  @override
  bool get wantKeepAlive => _off.isNotEmpty || _name.text.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _name.addListener(updateKeepAlive);
  }

  void _include(Iterable<int> ids, bool include) {
    if (!mounted) return;
    setState(() {
      if (include) {
        _off.removeAll(ids);
      } else {
        _off.addAll(ids);
      }
    });
    updateKeepAlive();
  }

  void _openPhotos([int index = 0]) {
    final g = widget.group;
    final l = AppLocalizations.of(context);
    final repo = reviewRepositoryFor(ref, widget.kind);
    openReviewMedia(
      context,
      [for (final f in g.faces) ReviewTarget('f', f.faceId)],
      initialTarget: index,
      title: l.reviewGroupQuestion,
      selectedTargets: {
        for (final f in g.faces)
          if (!_off.contains(f.faceId)) ('f', f.faceId),
      },
      onSelectionChanged: (keys, selected) =>
          _include(keys.map((key) => key.$2), selected),
      decisions: groupViewerDecisions(
        l,
        kind: widget.kind,
        total: g.faces.length,
        assign: (choice) async {
          await _saveGroup(
            repo,
            g,
            name: choice.newName,
            personId: choice.personId,
          );
          return true;
        },
        dismiss: () async {
          await repo.dismissGroup(g.id);
          return true;
        },
      ),
    );
  }

  Future<int> _saveGroup(
    ReviewRepository repo,
    ReviewGroupItem group, {
    String? name,
    int? personId,
  }) => repo.answerGroup(
    groupId: group.id,
    faceIds: [for (final f in group.faces) f.faceId],
    excluded: {..._off},
    name: name,
    personId: personId,
  );

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final l10n = AppLocalizations.of(context);
    final g = widget.group;
    final ids = [
      for (final f in g.faces)
        if (!_off.contains(f.faceId)) f.faceId,
    ];
    return ReviewCaseCard(
      key: Key('group-card-${g.id}'),
      heading: ReviewCaseHeading(
        leading: const Icon(Icons.group_add_outlined),
        title: l10n.facesCount(g.faces.length),
        subtitle: l10n.reviewSelectionOutcome(
          ids.length,
          g.faces.length - ids.length,
        ),
        trailing: IconButton(
          key: Key('group-view-all-${g.id}'),
          tooltip: l10n.reviewViewAll(g.faces.length),
          icon: const Icon(Icons.photo_library_outlined),
          onPressed: _openPhotos,
        ),
      ),
      evidence: ReviewEvidenceStrip(
        itemCount: g.faces.length,
        itemBuilder: (_, i) {
          final f = g.faces[i];
          return ReviewPhotoTile(
            photoKey: Key('group-face-${f.faceId}'),
            selectionKey: Key('group-select-${f.faceId}'),
            cropPath: f.cropPath,
            selected: !_off.contains(f.faceId),
            onSelect: () => _include([f.faceId], _off.contains(f.faceId)),
            onOpen: () => _openPhotos(i),
          );
        },
      ),
      actions: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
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
          ReviewCaseActions(
            primary: FilledButton(
              key: Key('group-create-${g.id}'),
              onPressed: ids.isEmpty
                  ? null
                  : () => ReviewActionScope.run(context, () async {
                      await _saveGroup(
                        reviewRepositoryFor(ref, widget.kind),
                        g,
                        name: _name.text,
                      );
                    }),
              child: Text(l10n.createPerson),
            ),
            secondary: OutlinedButton(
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
                      if (!context.mounted) return;
                      final review = reviewRepositoryFor(ref, widget.kind);
                      await ReviewActionScope.run(context, () async {
                        await _saveGroup(
                          review,
                          g,
                          personId: choice!.personId!,
                        );
                      });
                    },
              child: Text(l10n.addToPerson),
            ),
          ),
          TextButton(
            key: Key('group-dismiss-${g.id}'),
            onPressed: () => ReviewActionScope.run(context, () async {
              await reviewRepositoryFor(ref, widget.kind).dismissGroup(g.id);
            }),
            child: Text(l10n.notAPerson),
          ),
        ],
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
    final l = AppLocalizations.of(context);
    final people = peopleRepositoryFor(ref, kind);
    final database = ref.read(databaseProvider);
    return ReviewQueuePage<ReviewDuplicateItem>(
      key: PageStorageKey(('review-duplicates', kind)),
      id: 'review-duplicates',
      tabIndex: 2,
      title: l.reviewQueueDuplicates,
      emptyTitle: l.reviewDuplicatesEmpty,
      icon: Icons.compare_arrows,
      data: ref.watch(reviewDuplicatesProvider(kind)),
      retry: () => ref.invalidate(reviewDuplicatesProvider(kind)),
      idOf: (pair) => '${pair.a.id}:${pair.b.id}',
      summary: (pairs) => l.reviewPairsOverview(pairs.length),
      matchesSearch: (pair, query) =>
          _matchesPerson(l, pair.a, query) || _matchesPerson(l, pair.b, query),
      options: [
        ReviewQueueOption(
          'most',
          l.reviewMostFaces,
          compare: (a, b) => (b.a.faceCount + b.b.faceCount).compareTo(
            a.a.faceCount + a.b.faceCount,
          ),
        ),
      ],
      selectionName: 'review-pairs',
      selectionActions: (_) => [
        CollectionAction(
          id: 'distinct',
          label: l.differentPeople,
          icon: Icons.person_off_outlined,
          run: (context, selected) async {
            await database.transaction(() async {
              for (final pair in selected) {
                await people.markDistinct(pair.a.id, pair.b.id);
              }
            });
            return true;
          },
        ),
      ],
      itemBuilder: (_, pair) => _DuplicateCard(pair: pair, kind: kind),
    );
  }
}

class _DuplicateCard extends ConsumerWidget {
  const _DuplicateCard({required this.pair, required this.kind});
  final ReviewDuplicateItem pair;
  final String kind;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final d = pair;
    final evidence = scoreLabel(
      l,
      advanced: ref.watch(reviewAdvancedProvider),
      kind: ReviewQuestionKind.duplicate,
      score: d.score,
    );
    final people = peopleRepositoryFor(ref, kind);
    final path = '${Routes.merge}/${d.a.id}/${d.b.id}';
    final decisions = ReviewViewerDecisions(
      acceptLabel: l.reviewMergeReview,
      rejectLabel: l.differentPeople,
      prepare: (viewer, accept) async {
        if (accept) {
          await viewer.push(path);
          return null;
        }
        return () async {
          await people.markDistinct(d.a.id, d.b.id);
          return true;
        };
      },
    );
    return ReviewCaseCard(
      key: Key('dup-card-${d.a.id}-${d.b.id}'),
      heading: ReviewCaseHeading(title: l.reviewPersonPair, subtitle: evidence),
      evidence: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: _PersonChip(
              person: d.a,
              reference: d.b,
              decisions: decisions,
              evidence: evidence,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _PersonChip(
              person: d.b,
              reference: d.a,
              decisions: decisions,
              evidence: evidence,
            ),
          ),
        ],
      ),
      actions: ReviewCaseActions(
        primary: FilledButton(
          key: Key('dup-compare-${d.a.id}-${d.b.id}'),
          onPressed: () => context.push(path),
          child: Text(l.compare),
        ),
        secondary: OutlinedButton(
          key: Key('dup-distinct-${d.a.id}-${d.b.id}'),
          onPressed: () => ReviewActionScope.run(
            context,
            () => people.markDistinct(d.a.id, d.b.id),
          ),
          child: Text(l.differentPeople, textAlign: TextAlign.center),
        ),
      ),
    );
  }
}

class _PersonChip extends StatelessWidget {
  const _PersonChip({
    required this.person,
    required this.reference,
    required this.decisions,
    required this.evidence,
  });

  final PersonSummary person;
  final PersonSummary reference;
  final ReviewViewerDecisions decisions;
  final String evidence;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Tooltip(
      message: l10n.reviewViewAll(person.faceCount),
      child: ReviewEvidenceTile(
        title: personName(l10n, person),
        subtitle: l10n.facesCount(person.faceCount),
        cropPath: person.avatarCropPath,
        aspectRatio: 1.4,
        onTap: () => reviewPersonPhotos(
          context,
          person.id,
          personName(l10n, person),
          reference: reference,
          decisions: decisions,
          evidence: evidence,
        ),
      ),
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
    final l = AppLocalizations.of(context);
    final repo = reviewRepositoryFor(ref, kind);
    final database = ref.read(databaseProvider);
    bool hasMove(ReviewDoubtfulItem batch) =>
        batch.faces.any((face) => face.suggested != null);
    return ReviewQueuePage<ReviewDoubtfulItem>(
      key: PageStorageKey(('review-doubtful', kind)),
      id: 'review-doubtful',
      tabIndex: 4,
      title: l.reviewQueueDoubtful,
      emptyTitle: l.reviewNoAssignmentsToCheck,
      icon: Icons.fact_check_outlined,
      data: ref.watch(reviewDoubtfulProvider(kind)),
      retry: () => ref.invalidate(reviewDoubtfulProvider(kind)),
      idOf: (batch) => '${batch.person.id}:${batch.faces.first.faceId}',
      summary: (batches) => l.reviewFaceOverview(
        batches.fold(0, (sum, batch) => sum + batch.faces.length),
        batches.map((batch) => batch.person.id).toSet().length,
      ),
      matchesSearch: (batch, query) =>
          _matchesPerson(l, batch.person, query) ||
          batch.faces.any(
            (face) =>
                face.suggested != null &&
                _matchesPerson(l, face.suggested!, query),
          ),
      defaultOptionLabel: l.reviewAllChecks,
      options: [
        ReviewQueueOption('with-move', l.reviewWithMove, includes: hasMove),
        ReviewQueueOption(
          'without-move',
          l.reviewWithoutMove,
          includes: (batch) => !hasMove(batch),
        ),
      ],
      selectionName: 'review-doubtful-batches',
      selectionActions: (_) => [
        for (final keep in [true, false])
          CollectionAction(
            id: keep ? 'confirm' : 'remove',
            label: keep ? l.reviewKeepSelected : l.reviewRemoveSelected,
            icon: keep ? Icons.check : Icons.person_off_outlined,
            run: (_, batches) async {
              await database.transaction(() async {
                for (final batch in batches) {
                  final ids = batch.faces.map((face) => face.faceId);
                  if (keep) {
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
      itemBuilder: (_, batch) => ReviewAssignmentCard(
        key: Key('doubtful-${batch.person.id}-${batch.faces.first.faceId}'),
        batch: batch,
      ),
    );
  }
}

class _OutfitsTab extends ConsumerWidget {
  const _OutfitsTab({required this.kind});

  final String kind;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final items = ref.watch(reviewBodyLinksProvider(kind));
    final repo = reviewRepositoryFor(ref, kind);
    final database = ref.read(databaseProvider);
    final methods = {
      for (final item in items.value ?? const <ReviewBodyLinkItem>[])
        bodyEvidenceCategory(item.method),
    };

    Future<bool> decide(List<ReviewBodyLinkItem> links, bool accept) async {
      await database.transaction(() async {
        for (final link in links) {
          if (accept) {
            await repo.acceptBodyLink(link.bodyId, link.person.id);
          } else {
            await repo.rejectBodyLink(link.bodyId, link.person.id);
          }
        }
      });
      return true;
    }

    return ReviewQueuePage<ReviewBodyLinkItem>(
      key: PageStorageKey(('review-outfits', kind)),
      id: 'review-outfits',
      tabIndex: 3,
      title: l.reviewQueueBodies,
      emptyTitle: l.reviewOutfitsEmpty,
      icon: Icons.accessibility_new,
      data: items,
      retry: () => ref.invalidate(reviewBodyLinksProvider(kind)),
      idOf: (link) => link.bodyId,
      summary: (links) => l.reviewBodyOverview(
        links.length,
        links.map((link) => link.person.id).toSet().length,
      ),
      matchesSearch: (link, query) => _matchesPerson(l, link.person, query),
      defaultOptionLabel: l.reviewAllEvidence,
      options: [
        for (final method in methods)
          ReviewQueueOption(
            method,
            bodyEvidenceLabel(l, method),
            includes: (link) => bodyEvidenceCategory(link.method) == method,
          ),
      ],
      selectionName: 'review-body-links',
      selectionActions: (_) => [
        for (final accept in [true, false])
          CollectionAction(
            id: accept ? 'accept' : 'reject',
            label: accept
                ? l.reviewAcceptSelectedBodies
                : l.reviewRejectSelectedBodies,
            icon: accept ? Icons.done_all : Icons.close,
            run: (_, links) => decide(links, accept),
          ),
      ],
      bulkAction: (context, shown) => TextButton.icon(
        key: const Key('accept-all-outfits'),
        icon: const Icon(Icons.done_all, size: 18),
        label: Text(l.acceptAllOutfits(shown.length)),
        onPressed: () => ReviewActionScope.run(context, () async {
          await decide(shown, true);
        }),
      ),
      itemBuilder: (_, link) => _OutfitCard(link: link),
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
    final advanced = ref.watch(reviewAdvancedProvider);
    final score = scoreLabel(
      l,
      advanced: advanced,
      kind: ReviewQuestionKind.outfit,
      score: link.confidence,
      method: link.method,
    );
    final evidence = advanced
        ? score
        : '${bodyReviewMethod(l, link.method)} · $score';
    Future<bool> save(bool yes) async {
      if (yes) {
        await repo.acceptBodyLink(link.bodyId, link.person.id);
      } else {
        await repo.rejectBodyLink(link.bodyId, link.person.id);
      }
      return true;
    }

    void view({bool compare = false}) => openReviewMedia(
      context,
      [ReviewTarget('b', link.bodyId)],
      title: l.reviewOutfitQuestion(name),
      reference: link.person,
      compareInitially: compare,
      evidence: (_) => evidence,
      decisions: ReviewViewerDecisions(
        acceptLabel: l.reviewYesPerson(name),
        rejectLabel: l.reviewNotPerson,
        save: save,
      ),
    );
    return ReviewCaseCard(
      key: Key('outfit-card-${link.bodyId}'),
      heading: ReviewCaseHeading(
        title: l.reviewOutfitQuestion(name),
        subtitle: evidence,
        trailing: IconButton(
          tooltip: l.reviewOpenProfile,
          icon: const Icon(Icons.person_outline),
          onPressed: () => context.push('${Routes.people}/${link.person.id}'),
        ),
      ),
      evidence: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: ReviewEvidenceTile(
              key: Key('outfit-view-${link.bodyId}'),
              title: l.reviewBodyCandidate,
              cropPath: link.cropPath,
              aspectRatio: 1.3,
              fit: BoxFit.contain,
              placeholder: Icons.accessibility_new,
              onTap: view,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: ReviewEvidenceTile(
              title: l.reviewKnownFaceLabel,
              subtitle: l.compare,
              cropPath: link.person.avatarCropPath,
              aspectRatio: 1.3,
              onTap: () => view(compare: true),
            ),
          ),
        ],
      ),
      actions: ReviewCaseActions(
        primary: FilledButton(
          key: Key('outfit-accept-${link.bodyId}'),
          onPressed: () => ReviewActionScope.run(context, () async {
            await save(true);
          }),
          child: Text(l.reviewYesPerson(name), textAlign: TextAlign.center),
        ),
        secondary: OutlinedButton(
          key: Key('outfit-reject-${link.bodyId}'),
          onPressed: () => ReviewActionScope.run(context, () async {
            await save(false);
          }),
          child: Text(l.reviewNotPerson, textAlign: TextAlign.center),
        ),
      ),
    );
  }
}
