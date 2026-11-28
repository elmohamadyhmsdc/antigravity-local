import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/review_visual_repository.dart';
import '../../domain/corrections/corrections_queries.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../shared/crop_image.dart';
import '../shared/empty_state.dart';
import 'review_action_scope.dart';
import 'review_case_card.dart';
import 'review_media_viewer.dart';

final reviewExcludedCountsProvider = StreamProvider.autoDispose<ExcludedCounts>(
  (ref) => ref.watch(correctionsQueriesProvider).watchExcludedCounts(),
);

extension on ExcludedCategory {
  (IconData, String, String?) presentation(AppLocalizations l) =>
      switch (this) {
        ExcludedCategory.facesNone => (
          Icons.face_retouching_off,
          l.reviewExcludedFaces,
          'f',
        ),
        ExcludedCategory.facesDismissed => (
          Icons.cancel_outlined,
          l.reviewDismissedFaces,
          'f',
        ),
        ExcludedCategory.bodiesNone => (
          Icons.person_off_outlined,
          l.reviewExcludedBodies,
          'b',
        ),
        ExcludedCategory.bodiesHidden => (
          Icons.visibility_off_outlined,
          l.reviewHiddenBodies,
          'b',
        ),
        ExcludedCategory.equipmentRejected => (
          Icons.category_outlined,
          l.reviewRejectedEquipment,
          null,
        ),
        ExcludedCategory.sensitiveDismissed => (
          Icons.hide_image_outlined,
          l.reviewDismissedRegions,
          null,
        ),
      };
}

class ExcludedReviewScreen extends ConsumerWidget {
  const ExcludedReviewScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l.reviewQueueExcluded)),
      body: ref
          .watch(reviewExcludedCountsProvider)
          .when(
            loading: () =>
                ReviewLoadingIndicator(label: l.reviewLoadingSuggestions),
            error: (_, _) => RetryState(
              onRetry: () => ref.invalidate(reviewExcludedCountsProvider),
            ),
            data: (counts) => ListView(
              padding: const EdgeInsets.all(12),
              children: [
                Card(
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      for (final category in ExcludedCategory.values)
                        ListTile(
                          key: Key('excluded-${category.name}'),
                          leading: Icon(category.presentation(l).$1),
                          title: Text(category.presentation(l).$2),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text('${counts.forCategory(category)}'),
                              const SizedBox(width: 8),
                              const Icon(Icons.chevron_right),
                            ],
                          ),
                          onTap: () => Navigator.of(context).push<void>(
                            MaterialPageRoute(
                              builder: (_) =>
                                  _ExcludedEntriesScreen(category: category),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
    );
  }
}

class _ExcludedEntriesScreen extends ConsumerStatefulWidget {
  const _ExcludedEntriesScreen({required this.category});

  final ExcludedCategory category;

  @override
  ConsumerState<_ExcludedEntriesScreen> createState() =>
      _ExcludedEntriesScreenState();
}

class _ExcludedEntriesScreenState
    extends ConsumerState<_ExcludedEntriesScreen> {
  static const _pageSize = 60;
  final _items = <ExcludedEntry>[];
  int? _before;
  bool _loading = false, _more = true, _failed = false;
  bool _retryReset = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool reset = false}) async {
    if (_loading || (!reset && !_more)) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final page = await ref
          .read(correctionsQueriesProvider)
          .excludedPage(
            widget.category,
            before: reset ? null : _before,
            limit: _pageSize + 1,
          );
      if (!mounted) return;
      setState(() {
        if (reset) _items.clear();
        _items.addAll(page.take(_pageSize));
        _before = _items.lastOrNull?.id;
        _more = page.length > _pageSize;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _failed = true;
          _retryReset = reset;
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<bool> _restore(ExcludedEntry item) async {
    final messenger = ScaffoldMessenger.of(context);
    final l = AppLocalizations.of(context);
    final restored = await ref
        .read(correctionsQueriesProvider)
        .returnDismissedFaceToUnsorted(item.id);
    if (!mounted) return restored;
    setState(() => _items.removeWhere((row) => row.id == item.id));
    if (_items.isEmpty && _more) await _load();
    if (messenger.mounted) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            restored ? l.reviewRestoredToUnsorted : l.quickSuggestionChanged,
          ),
        ),
      );
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final (icon, title, kind) = widget.category.presentation(l);
    final count = ref
        .watch(reviewExcludedCountsProvider)
        .value
        ?.forCategory(widget.category);
    return ReviewActionScope(
      child: Scaffold(
        appBar: AppBar(
          title: Text(title),
          actions: [
            IconButton(
              tooltip: l.retry,
              onPressed: _loading ? null : () => _load(reset: true),
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: _items.isEmpty
            ? _loading
                  ? ReviewLoadingIndicator(label: l.reviewPreparingPhotos)
                  : _failed
                  ? RetryState(onRetry: () => _load(reset: true))
                  : EmptyState(icon: icon, title: l.reviewNoExcludedEntries)
            : RefreshIndicator(
                onRefresh: () => _load(reset: true),
                child: ListView.builder(
                  padding: const EdgeInsets.all(12),
                  physics: const AlwaysScrollableScrollPhysics(),
                  itemCount: _items.length + 2,
                  itemBuilder: (context, index) {
                    if (index == 0) {
                      return count == null
                          ? const SizedBox.shrink()
                          : Padding(
                              padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                              child: Text(
                                l.reviewItemsCount(count),
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            );
                    }
                    if (index == _items.length + 1) {
                      if (_loading) {
                        return ReviewLoadingIndicator(
                          label: l.reviewPreparingPhotos,
                        );
                      }
                      if (!_more && !_failed) return const SizedBox.shrink();
                      return Center(
                        child: TextButton(
                          onPressed: () => _load(reset: _failed && _retryReset),
                          child: Text(_failed ? l.retry : l.reviewLoadMore),
                        ),
                      );
                    }
                    final item = _items[index - 1];
                    final media = item.mediaId;
                    final label = item.mediaKind == 'video'
                        ? l.reviewRelatedVideo
                        : l.reviewRelatedPhoto;
                    void open() {
                      if (kind != null) {
                        openReviewMedia(
                          context,
                          [ReviewTarget(kind, item.id)],
                          title: title,
                          decisions: item.canReturnToUnsorted
                              ? ReviewViewerDecisions(
                                  acceptLabel: l.reviewRestoreToUnsorted,
                                  save: (_) => _restore(item),
                                )
                              : null,
                        );
                      } else if (media != null) {
                        openReviewOriginal(
                          context,
                          media,
                          timestamp: item.timestamp,
                        );
                      }
                    }

                    return ReviewCaseCard(
                      key: Key('excluded-entry-${item.id}'),
                      heading: InkWell(
                        onTap: kind == null && media == null ? null : open,
                        child: ReviewCaseHeading(
                          leading: SizedBox.square(
                            dimension: 48,
                            child: item.cropPath == null
                                ? Icon(icon)
                                : CropImage(
                                    path: item.cropPath,
                                    cacheWidth: 144,
                                    expandable: false,
                                  ),
                          ),
                          title: item.label ?? (media == null ? title : label),
                          trailing: kind != null || media != null
                              ? const Icon(Icons.chevron_right)
                              : null,
                        ),
                      ),
                      actions: item.canReturnToUnsorted
                          ? Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: TextButton(
                                onPressed: () =>
                                    ReviewActionScope.run(context, () async {
                                      await _restore(item);
                                    }),
                                child: Text(l.reviewRestoreToUnsorted),
                              ),
                            )
                          : null,
                    );
                  },
                ),
              ),
      ),
    );
  }
}
