import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/api/api_exception.dart';
import '../../domain/cleanup/background_faces.dart';
import '../../domain/grouping/magic_organize.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../../providers.dart';
import 'review_screen.dart' show manualSortRunningProvider;

/// Runs the one-tap Magic Organize flow with live stage progress and an actionable
/// before/after summary (including Undo for hidden background faces).
Future<MagicOrganizeResult?> runMagicOrganize(
  BuildContext context,
  WidgetRef ref,
) async {
  final l10n = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final status = ref.read(manualSortRunningProvider.notifier);
  if (!status.begin()) return null;

  final progress = ValueNotifier<MagicOrganizeProgress>(
    const MagicOrganizeProgress(
      stage: MagicOrganizeStage.cleaningBackground,
      step: 1,
    ),
  );
  final navigator = Navigator.of(context, rootNavigator: true);
  var dialogOpen = true;
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    useRootNavigator: true,
    builder: (dialogContext) => PopScope(
      canPop: false,
      child: _MagicOrganizeProgressDialog(progress: progress),
    ),
  ).whenComplete(() => dialogOpen = false);

  MagicOrganizeResult? result;
  String? errorMessage;
  try {
    result = await ref
        .read(magicOrganizeServiceProvider)
        .run(onProgress: (p) => progress.value = p);
    if (!result.skipped) {
      ref.read(groupingCascadeNoticeProvider.notifier).dismiss();
    }
  } on ApiException catch (e) {
    errorMessage = e.isGpuBusy ? l10n.gpuBusyMessage : e.message;
  } catch (e) {
    debugPrint('Magic Organize failed (${e.runtimeType}).');
    errorMessage = l10n.magicOrganizeFailed;
  } finally {
    if (dialogOpen && navigator.mounted) {
      navigator.pop();
    }
    progress.dispose();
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

  final db = ref.read(databaseProvider);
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
                onPressed: () => BackgroundFaces(db).restore(hiddenIds),
              ),
      ),
    );
  return result;
}

class _MagicOrganizeProgressDialog extends StatelessWidget {
  const _MagicOrganizeProgressDialog({required this.progress});

  final ValueNotifier<MagicOrganizeProgress> progress;

  String _stageText(AppLocalizations l10n, MagicOrganizeStage stage) =>
      switch (stage) {
        MagicOrganizeStage.cleaningBackground => l10n.magicOrganizeStepClean,
        MagicOrganizeStage.focusingMain => l10n.magicOrganizeStepFocus,
        MagicOrganizeStage.organizingLibrary => l10n.magicOrganizeStepOrganize,
        MagicOrganizeStage.finishing => l10n.magicOrganizeStepFinish,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return ValueListenableBuilder<MagicOrganizeProgress>(
      valueListenable: progress,
      builder: (context, p, _) {
        final indeterminate = p.stage == MagicOrganizeStage.organizingLibrary;
        return AlertDialog(
          key: const Key('magic-organize-progress'),
          icon: Icon(Icons.auto_fix_high, color: theme.colorScheme.primary),
          title: Text(l10n.magicOrganizeRunningTitle),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(_stageText(l10n, p.stage), style: theme.textTheme.bodyMedium),
              const SizedBox(height: 12),
              LinearProgressIndicator(value: indeterminate ? null : p.fraction),
              const SizedBox(height: 8),
              Text(
                l10n.magicOrganizeStepCounter(p.step, p.totalSteps),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                textAlign: TextAlign.end,
              ),
            ],
          ),
        );
      },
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
      color: scheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Icon(
              Icons.auto_awesome,
              size: 18,
              color: scheme.onSecondaryContainer,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    l10n.cascadeLearnedTitle,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: scheme.onSecondaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    parts.join(' · '),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSecondaryContainer,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              key: const Key('cascade-learned-dismiss'),
              visualDensity: VisualDensity.compact,
              tooltip: l10n.close,
              icon: Icon(
                Icons.close,
                size: 18,
                color: scheme.onSecondaryContainer,
              ),
              onPressed: () =>
                  ref.read(groupingCascadeNoticeProvider.notifier).dismiss(),
            ),
          ],
        ),
      ),
    );
  }
}
