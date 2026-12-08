import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/router.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../../ui/collection/segmented_bar.dart';
import '../people/unsorted_screen.dart';
import 'excluded_review_screen.dart';
import 'quick_review_screen.dart';
import 'review_screen.dart';

class ReviewHubScreen extends ConsumerStatefulWidget {
  const ReviewHubScreen({
    super.key,
    this.queue,
    this.kind = 'person',
    this.view,
  });

  final String? queue;
  final String kind;
  final String? view;

  @override
  ConsumerState<ReviewHubScreen> createState() => _ReviewHubScreenState();
}

class _ReviewHubScreenState extends ConsumerState<ReviewHubScreen> {
  late String _kind = widget.kind;

  void _open({String? queue, String? view}) => context.push(
    Uri(
      path: Routes.review,
      queryParameters: {'kind': _kind, 'queue': ?queue, 'view': ?view},
    ).toString(),
  );

  @override
  Widget build(BuildContext context) {
    if (widget.view == 'quick' || widget.view == 'all') {
      return ReviewEntryScreen(view: widget.view, kind: widget.kind);
    }
    final queue = widget.queue;
    if (queue == 'unsorted') return UnsortedScreen(kind: widget.kind);
    if (queue == 'excluded') return const ExcludedReviewScreen();
    final tab = switch (queue) {
      'suggestions' => 0,
      'groups' => 1,
      'duplicates' => 2,
      'bodyLinks' => 3,
      'doubtful' => 4,
      _ => null,
    };
    if (tab != null) {
      return ReviewScreen(
        key: ValueKey((widget.kind, tab)),
        kind: widget.kind,
        initialTab: tab,
      );
    }
    if (widget.view != 'hub') return ReviewEntryScreen(kind: widget.kind);

    final l = AppLocalizations.of(context);
    final counts = ref.watch(reviewCountsByKindProvider(_kind)).value;
    final unsorted = ref.watch(reviewUnsortedCountByKindProvider(_kind)).value;
    final excluded = ref.watch(reviewExcludedCountsProvider).value;
    final queues = [
      (
        'suggestions',
        Icons.face_outlined,
        l.reviewQueueMatches,
        counts?.matches,
      ),
      ('groups', Icons.group_add_outlined, l.reviewQueueGroups, counts?.groups),
      (
        'duplicates',
        Icons.compare_arrows,
        l.reviewQueueDuplicates,
        counts?.duplicates,
      ),
      (
        'doubtful',
        Icons.fact_check_outlined,
        l.reviewQueueDoubtful,
        counts?.doubtful,
      ),
      (
        'bodyLinks',
        Icons.accessibility_new,
        l.reviewQueueBodies,
        counts?.bodyLinks,
      ),
      ('unsorted', Icons.person_search_outlined, l.unsortedCardTitle, unsorted),
      (
        'excluded',
        Icons.visibility_off_outlined,
        l.reviewQueueExcluded,
        excluded?.total,
      ),
    ];
    return Scaffold(
      appBar: AppBar(title: Text(l.reviewQueues), scrolledUnderElevation: 0),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            SegmentedBar<String>(
              segments: [
                SegmentItem(value: 'person', label: l.navPeople),
                SegmentItem(value: 'character', label: l.peopleCharacters),
              ],
              selected: _kind,
              onSelected: (value) => setState(() => _kind = value),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              key: const Key('review-quick-mode'),
              onPressed: () => _open(view: 'quick'),
              icon: const Icon(Icons.bolt_outlined),
              label: Text(l.quickReviewTitle),
            ),
            const SizedBox(height: 12),
            Material(
              color: Theme.of(context).colorScheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(16),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  for (final (index, (id, icon, label, count))
                      in queues.indexed) ...[
                    if (index > 0)
                      const Divider(height: 1, indent: 16, endIndent: 16),
                    ListTile(
                      key: Key(
                        'queue-${id == 'bodyLinks' ? 'body-links' : id}',
                      ),
                      leading: Icon(icon),
                      title: Text(label),
                      trailing: _QueueCount(count: count),
                      onTap: () => _open(queue: id),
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

class _QueueCount extends StatelessWidget {
  const _QueueCount({required this.count});
  final int? count;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (count case final count?)
          Text(
            '$count',
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: count > 0 ? scheme.primary : scheme.onSurfaceVariant,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        const SizedBox(width: 8),
        const Icon(Icons.chevron_right),
      ],
    );
  }
}
