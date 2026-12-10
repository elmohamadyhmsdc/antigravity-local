import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/api/api_exception.dart';
import '../../domain/cleanup/background_faces.dart';
import '../../domain/grouping/magic_organize.dart';
import '../../domain/queue/pc_task_queue.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../../providers.dart';
import '../../ui/activity/activity_presentation.dart';
import '../../ui/activity/activity_state_provider.dart';
import 'review_screen.dart' show manualSortRunningProvider;

/// Enqueues Magic Organize when PC/scan/queue is busy, or runs it directly when idle.
Future<MagicOrganizeResult?> enqueueOrRunMagicOrganize(
  BuildContext context,
  WidgetRef ref,
) async {
  final l10n = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final queue = ref.read(pcTaskQueueProvider);
  final queueState = queue.state;
  final scanning = ref.read(scanProgressProvider).value?.isActive == true;
  final facesRunning =
      ref.read(glintBackfillProgressProvider).value?.running == true;
  final bodiesRunning =
      ref.read(bodyBackfillProgressProvider).value?.running == true;
  final positionsRunning =
      ref.read(poseSemanticsProgressProvider).value?.running == true;
  final serverBusy = ref.read(serverStatusProvider).value is ServerBusy;

  if (queueState.isRunning ||
      queueState.queued.isNotEmpty ||
      scanning ||
      facesRunning ||
      bodiesRunning ||
      positionsRunning ||
      serverBusy) {
    final already = queueState.positionOf(PcTaskKind.magicOrganize);
    final task = await queue.enqueue(PcTaskKind.magicOrganize);
    final pos = queue.state.positionOf(task.kind) ?? 1;
    if (messenger.mounted) {
      messenger
        ..removeCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              already != null
                  ? l10n.queueAlreadyQueuedSnack(pos)
                  : l10n.queueAddedSnack(pos),
            ),
          ),
        );
    }
    return null;
  }
  return runMagicOrganize(context, ref);
}

/// Runs the one-tap Magic Organize flow with live stage progress and an actionable
/// before/after summary (including Undo for hidden background faces).
Future<MagicOrganizeResult?> runMagicOrganize(
  BuildContext context,
  WidgetRef ref,
) async {
  final l10n = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final status = ref.read(manualSortRunningProvider.notifier);
  final progress = ref.read(magicOrganizeProgressProvider.notifier);
  if (!status.begin()) return null;

  BackgroundFaces? background;
  MagicOrganizeResult? result;
  String? errorMessage;
  try {
    progress.update(
      const MagicOrganizeProgress(stage: MagicOrganizeStage.preparing, step: 1),
    );
    final service = ref.read(magicOrganizeServiceProvider);
    final cascade = ref.read(groupingCascadeNoticeProvider.notifier);
    background = BackgroundFaces(ref.read(databaseProvider));
    result = await service.run(onProgress: progress.update);
    if (!result.skipped) cascade.dismiss();
  } on ApiException catch (e) {
    errorMessage = e.isGpuBusy ? l10n.gpuBusyMessage : e.message;
  } catch (e) {
    debugPrint('Magic Organize failed (${e.runtimeType}).');
    errorMessage = l10n.magicOrganizeFailed;
  } finally {
    progress.update(null);
    status.finish();
  }

  if (!messenger.mounted) return result;

  if (errorMessage != null || result == null) {
    messenger
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(errorMessage ?? l10n.magicOrganizeFailed)),
      );
    return result;
  }

  final hiddenIds = result.hiddenFaceIds;
  final String message;
  if (result.skipped) {
    message = l10n.magicOrganizeNeedsPc;
  } else if (!result.changedAnything) {
    message = l10n.magicOrganizeAlreadyClean(result.reviewAfter);
  } else {
    final headline = l10n.magicOrganizeSummaryReview(
      result.reviewBefore,
      result.reviewAfter,
    );
    final details = l10n.magicOrganizeSummaryDetails(
      result.assigned + result.newPeople,
      result.peopleMerged,
      result.bodiesLinked,
      result.backgroundHidden,
    );
    message = '$headline\n$details';
  }

  messenger
    ..removeCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        key: const Key('magic-organize-summary'),
        duration: const Duration(seconds: 6),
        content: Text(message),
        action: hiddenIds.isEmpty
            ? null
            : SnackBarAction(
                label: l10n.peopleAction('undo'),
                onPressed: () => background?.restore(hiddenIds),
              ),
      ),
    );
  return result;
}

class MagicOrganizeStatus extends ConsumerWidget {
  const MagicOrganizeStatus({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final progress = ref.watch(magicOrganizeProgressProvider);
    if (progress == null) return const SizedBox.shrink();

    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Semantics(
      liveRegion: true,
      child: Material(
        key: const Key('magic-organize-status'),
        color: theme.colorScheme.surfaceContainerLow,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(
            children: [
              Icon(
                Icons.auto_fix_high_rounded,
                size: 18,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      magicOrganizeStageLabel(l10n, progress),
                      style: theme.textTheme.bodyMedium,
                    ),
                    Text(
                      l10n.magicOrganizeStepCounter(
                        progress.step,
                        progress.totalSteps,
                      ),
                      style: theme.textTheme.bodySmall,
                    ),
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

/// Compact dismissible strip showing what the background active-learning cascade
/// automatically resolved after recent Accept / Merge / Link decisions.
class CascadeLearnedBanner extends ConsumerWidget {
  const CascadeLearnedBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notice = ref.watch(groupingCascadeNoticeProvider);
    if (notice == null || !notice.hasActivity) {
      return const SizedBox.shrink();
    }
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final parts = <String>[
      if (notice.reviewReduced > 0)
        l10n.cascadeLearnedReviewReduced(notice.reviewReduced),
      if (notice.assigned > 0) l10n.cascadeLearnedFaces(notice.assigned),
      if (notice.peopleMerged > 0)
        l10n.cascadeLearnedMerged(notice.peopleMerged),
      if (notice.bodiesLinked > 0)
        l10n.cascadeLearnedBodies(notice.bodiesLinked),
    ];
    if (parts.isEmpty) return const SizedBox.shrink();

    return Material(
      key: const Key('cascade-learned-banner'),
      color: scheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Icon(Icons.auto_awesome, size: 18, color: scheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    l10n.cascadeLearnedTitle,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    parts.join(' · '),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.primary,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              key: const Key('cascade-learned-dismiss'),
              visualDensity: VisualDensity.compact,
              tooltip: l10n.close,
              icon: Icon(Icons.close, size: 18, color: scheme.primary),
              onPressed: () =>
                  ref.read(groupingCascadeNoticeProvider.notifier).dismiss(),
            ),
          ],
        ),
      ),
    );
  }
}
