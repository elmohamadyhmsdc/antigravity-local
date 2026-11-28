import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/router.dart';
import '../../data/repositories/people_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../people/person_detail_screen.dart';
import '../shared/crop_image.dart';
import '../shared/empty_state.dart';
import '../shared/screen_layout.dart';
import '../review/review_media_viewer.dart';
import '../review/review_words.dart';
import '../../data/repositories/review_questions.dart';

final _pcScoreProvider = FutureProvider.autoDispose.family<double?, (int, int)>(
  (ref, pair) =>
      ref.watch(reviewRepositoryProvider).duplicateScore(pair.$1, pair.$2),
);

final _comparisonFacesProvider = FutureProvider.autoDispose
    .family<List<FaceItem>, int>(
      (ref, id) => ref
          .watch(peopleRepositoryProvider)
          .reviewReferenceFaces(id, 0, limit: 6),
    );

/// S11 - two people side by side: are they the same person? Merge them (one into the other) or
/// record that they are different so the PC never suggests the pair again.
class MergeScreen extends ConsumerStatefulWidget {
  const MergeScreen({super.key, required this.a, required this.b});

  final int a;
  final int b;

  @override
  ConsumerState<MergeScreen> createState() => _MergeScreenState();
}

class _MergeScreenState extends ConsumerState<MergeScreen> {
  var _keepA = true; // true: B is merged into A
  var _busy = false;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final a = ref.watch(personProvider(widget.a)).value;
    final b = ref.watch(personProvider(widget.b)).value;
    final score = ref.watch(_pcScoreProvider((widget.a, widget.b))).value;

    if (a == null || b == null) {
      return Scaffold(
        appBar: AppBar(title: Text(l10n.mergeTitle)),
        body:
            ref.watch(personProvider(widget.a)).isLoading ||
                ref.watch(personProvider(widget.b)).isLoading
            ? const LoadingBox()
            : EmptyState(
                icon: Icons.person_off_outlined,
                title: l10n.personGone,
              ),
      );
    }
    final keep = _keepA ? a : b;
    final drop = _keepA ? b : a;

    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(title: Text(l10n.mergeTitle)),
        bottomNavigationBar: StickyActionBar(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FilledButton.icon(
                key: const Key('merge-confirm'),
                icon: const Icon(Icons.merge_type),
                label: Text(
                  l10n.mergeInto(
                    personName(l10n, drop),
                    personName(l10n, keep),
                  ),
                ),
                onPressed: _busy
                    ? null
                    : () => _run(() => _merge(context, keep, drop)),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                key: const Key('merge-distinct'),
                icon: const Icon(Icons.people_outline),
                label: Text(l10n.differentPeople),
                onPressed: _busy
                    ? null
                    : () => _run(() async {
                        await ref
                            .read(peopleRepositoryProvider)
                            .markDistinct(a.id, b.id);
                        if (context.mounted) leave(context, Routes.review);
                      }),
              ),
            ],
          ),
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 4, 12),
              child: Text(
                l10n.mergeIntro,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
            AdaptivePair(
              first: _Side(
                label: 'A',
                person: a,
                reference: b,
                highlighted: _keepA,
              ),
              second: _Side(
                label: 'B',
                person: b,
                reference: a,
                highlighted: !_keepA,
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 12),
              child: Text(
                key: const Key('merge-score'),
                score == null
                    ? l10n.mergeNotFlagged
                    : scoreLabel(
                        l10n,
                        advanced: ref.watch(reviewAdvancedProvider),
                        kind: ReviewQuestionKind.duplicate,
                        score: score,
                      ),
                textAlign: TextAlign.center,
              ),
            ),
            SegmentedButton<bool>(
              key: const Key('merge-direction'),
              segments: [
                ButtonSegment(value: true, label: Text(l10n.keepPerson('A'))),
                ButtonSegment(value: false, label: Text(l10n.keepPerson('B'))),
              ],
              selected: {_keepA},
              onSelectionChanged: _busy
                  ? null
                  : (s) => setState(() => _keepA = s.first),
            ),
            const SizedBox(height: 16),
            TextButton(
              onPressed: _busy ? null : () => leave(context, Routes.review),
              child: Text(l10n.cancel),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              AppLocalizations.of(context).peopleActionError('$error'),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _merge(
    BuildContext context,
    PersonSummary keep,
    PersonSummary drop,
  ) async {
    final l10n = AppLocalizations.of(context);
    final router = GoRouter.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final impacts = await Future.wait([
      ref.read(peopleRepositoryProvider).impactOf(keep.id),
      ref.read(peopleRepositoryProvider).impactOf(drop.id),
    ]);
    final conflicts = await ref
        .read(bodyLinkGuardProvider)
        .findMergeConflicts(drop.id, keep.id);
    if (!context.mounted) return;
    String summary(Map<String, int> values) => values.entries
        .map((entry) => '${entry.key}: ${entry.value}')
        .join(', ');
    final conflictNotice = conflicts.isNotEmpty
        ? '\n\nNote: ${conflicts.length} conflicting distinct bodies will remain unassigned.'
        : '';
    final ok = await confirm(
      context,
      title: l10n.mergeConfirmTitle,
      body:
          '${l10n.mergeConfirmBody(personName(l10n, drop), drop.faceCount, personName(l10n, keep))}\n\nKept: ${summary(impacts[0])}\nMoved: ${summary(impacts[1])}\nOriginal files stay in place.$conflictNotice',
      confirmLabel: l10n.merge,
      cancelLabel: l10n.cancel,
    );
    if (!ok) return;
    try {
      await ref
          .read(peopleRepositoryProvider)
          .mergePeople(
            sourceId: drop.id,
            targetId: keep.id,
            allowSharedFrames: true,
          );
    } on MergeBlockedException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
      return;
    }
    messenger.showSnackBar(
      SnackBar(content: Text(l10n.mergedInto(personName(l10n, keep)))),
    );
    router.pushReplacement('${Routes.people}/${keep.id}');
  }
}

class _Side extends ConsumerWidget {
  const _Side({
    required this.label,
    required this.person,
    required this.reference,
    required this.highlighted,
  });

  final String label;
  final PersonSummary person;
  final PersonSummary reference;
  final bool highlighted;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final faces =
        ref.watch(_comparisonFacesProvider(person.id)).value ??
        const <FaceItem>[];
    final name = personName(l10n, person);
    void compare([int? initialFace]) => reviewPersonPhotos(
      context,
      person.id,
      name,
      reference: reference,
      initialFace: initialFace,
    );
    return Card(
      color: highlighted
          ? scheme.primaryContainer.withValues(alpha: 0.5)
          : null,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          children: [
            Text(label, style: Theme.of(context).textTheme.labelSmall),
            const SizedBox(height: 4),
            PersonAvatar(cropPath: person.avatarCropPath, radius: 36),
            const SizedBox(height: 6),
            Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleSmall,
            ),
            Text(
              l10n.facesCount(person.faceCount),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            GridView.count(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              crossAxisCount: 3,
              mainAxisSpacing: 3,
              crossAxisSpacing: 3,
              children: [
                for (final f in faces)
                  InkWell(
                    onTap: () => compare(f.id),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: CropImage(path: f.cropPath, cacheWidth: 160),
                    ),
                  ),
              ],
            ),
            TextButton(
              key: Key('merge-view-all-${person.id}'),
              onPressed: person.faceCount == 0 ? null : compare,
              child: Text(l10n.compare),
            ),
          ],
        ),
      ),
    );
  }
}
