import '../../features/jobs/jobs_screen.dart' show jobTypeLabel;
import '../../l10n/app_localizations.dart';
import 'activity_state_provider.dart';

String activityLabel(
  AppLocalizations l10n,
  ActivityState activity,
) => switch (activity) {
  ActivityScanning(:final done, :final total) =>
    total > 0 ? l10n.activityScanningCount(done, total) : l10n.scanPreparing,
  ActivityJob(:final type, :final progress) =>
    '${jobTypeLabel(l10n, type)} ${(progress * 100).toInt()}%',
  ActivityUpgrade(:final kind, :final total, :final progress) => [
    switch (kind) {
      ActivityUpgradeKind.faces => l10n.activityUpgradingFaces,
      ActivityUpgradeKind.bodies => l10n.activityUpgradingBodies,
    },
    if (total > 0) '${(progress * 100).toInt()}%',
  ].join(' · '),
  ActivityOrganizing(:final progress) =>
    '${l10n.magicOrganizeTitle} · ${l10n.magicOrganizeStepCounter(progress.step, progress.totalSteps)}',
  ActivityMultiple(
    :final primaryDescription,
    :final primary,
    :final extraCount,
  ) =>
    '${primary == null ? (primaryDescription ?? l10n.statusRunning) : activityLabel(l10n, primary)} (+$extraCount)',
  ActivityFailed(:final message) => message ?? l10n.statusFailed,
  ActivityIdle() => '',
};
