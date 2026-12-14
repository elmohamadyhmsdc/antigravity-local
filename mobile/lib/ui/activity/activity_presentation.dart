import '../../domain/grouping/grouping_runner.dart';
import '../../domain/grouping/magic_organize.dart';
import '../../features/jobs/jobs_screen.dart' show jobTypeLabel;
import '../../l10n/app_localizations.dart';
import 'activity_state_provider.dart';

String magicOrganizeStageLabel(
  AppLocalizations l10n,
  MagicOrganizeProgress progress,
) => switch (progress.stage) {
  MagicOrganizeStage.preparing => l10n.magicOrganizeStepPrepare,
  MagicOrganizeStage.cleaningBackground => l10n.magicOrganizeStepClean,
  MagicOrganizeStage.focusingMain => l10n.magicOrganizeStepFocus,
  MagicOrganizeStage.organizingLibrary => switch (progress.rebuildStage) {
    GroupingRebuildStage.waiting => l10n.magicOrganizeStepWait,
    GroupingRebuildStage.preparing => l10n.magicOrganizeStepPrepareGroups,
    GroupingRebuildStage.faces => l10n.magicOrganizeStepGroupFaces,
    GroupingRebuildStage.bodies => l10n.magicOrganizeStepLinkBodies,
    GroupingRebuildStage.review => l10n.magicOrganizeStepUpdateReview,
    null => l10n.magicOrganizeStepOrganize,
  },
  MagicOrganizeStage.finishing => l10n.magicOrganizeStepFinish,
};

String activityLabel(
  AppLocalizations l10n,
  ActivityState activity,
) => switch (activity) {
  ActivityScanning(
    :final done,
    :final total,
    :final title,
    :final detail,
    :final pausing,
  ) =>
    pausing
        ? 'Stopping scan…'
        : detail != null && detail.isNotEmpty
        ? (title != null ? '$title · $detail' : detail)
        : total > 0
        ? (title != null
              ? '$title · $done/$total'
              : l10n.activityScanningCount(done, total))
        : (title ?? l10n.scanPreparing),
  ActivityBackgroundScan(:final task) => task.cancelling
      ? 'Cancelling ${task.title}…'
      : task.total > 0
      ? '${task.title} · ${task.done}/${task.total}'
      : '${task.title} · ${task.detail}',
  ActivityJob(:final type, :final progress) =>
    '${jobTypeLabel(l10n, type)} ${(progress * 100).toInt()}%',
  ActivityUpgrade(:final kind, :final total, :final progress) => [
    switch (kind) {
      ActivityUpgradeKind.faces => l10n.activityUpgradingFaces,
      ActivityUpgradeKind.bodies => l10n.activityUpgradingBodies,
      ActivityUpgradeKind.positions => l10n.activityUpgradingPositions,
    },
    if (total > 0) '${(progress * 100).toInt()}%',
  ].join(' · '),
  ActivityOrganizing(:final progress) => magicOrganizeStageLabel(
    l10n,
    progress,
  ),
  ActivityLibraryUpdate(:final update) => update.cancelling
      ? 'Stopping library update…'
      : 'Updating library · ${update.progress.shortLabel}',
  ActivityMultiple(
    :final primaryDescription,
    :final primary,
    :final extraCount,
  ) =>
    '${primary == null ? (primaryDescription ?? l10n.statusRunning) : activityLabel(l10n, primary)}${extraCount > 0 ? ' (+$extraCount)' : ''}',
  ActivityFailed(:final message) => message ?? l10n.statusFailed,
  ActivityIdle() => '',
};
