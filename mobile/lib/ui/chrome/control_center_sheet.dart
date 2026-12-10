import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/router.dart';
import '../../domain/scan/scan_state.dart';
import '../../features/review/magic_organize_flow.dart';
import '../../features/review/review_screen.dart'
    show manualSortRunningProvider;
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../../providers.dart';
import '../../studio_providers.dart';
import '../activity/activity_presentation.dart';
import '../activity/activity_state_provider.dart';
import '../states/progress_card.dart';
import 'status_badge_button.dart' show pcStatusPresentation;

class ControlCenterSheet extends ConsumerWidget {
  const ControlCenterSheet({super.key});

  static Future<void> show(BuildContext context) => showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => const ControlCenterSheet(),
  );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final session = ref.watch(sessionProvider);
    final server = session == null
        ? null
        : ref.watch(serverStatusProvider).value;
    final status = pcStatusPresentation(l10n, server, paired: session != null);
    final tasks = ref.watch(activeTasksProvider);
    final scan = ref.watch(scanProgressProvider).value;
    final faces = ref.watch(glintBackfillProgressProvider).value;
    final bodies = ref.watch(bodyBackfillProgressProvider).value;
    final positions = ref.watch(poseSemanticsProgressProvider).value;
    final organizing = ref.watch(manualSortRunningProvider);
    final recentJobs = (ref.watch(jobsProvider).value ?? const [])
        .where(
          (job) =>
              job.status == 'completed' ||
              job.status == 'failed' ||
              job.status == 'lost',
        )
        .take(2);
    final canResumeUpgrade = server is ServerReady && scan?.isActive != true;

    void open(String location) {
      final router = GoRouter.of(context);
      Navigator.of(context).pop();
      router.push(location);
    }

    return SafeArea(
      top: false,
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        children: [
          Text(l10n.controlCenter, style: theme.textTheme.headlineMedium),
          const SizedBox(height: 12),
          ListTile(
            key: const Key('control-center-pc'),
            tileColor: theme.colorScheme.surfaceContainer,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
            ),
            leading: Icon(Icons.circle, size: 10, color: status.dot),
            title: Text(session?.name ?? l10n.settingsPc),
            subtitle: Text(status.label),
            trailing: const Icon(Icons.chevron_right),
            onTap: () =>
                open(session == null ? Routes.pair : Routes.settingsComputer),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              FilledButton.tonal(
                onPressed: scan?.isActive == true
                    ? null
                    : () {
                        if (session == null) {
                          open(Routes.pair);
                        } else {
                          ref.read(scanEngineProvider).start();
                        }
                      },
                child: Text(l10n.scanNow),
              ),
              FilledButton.tonal(
                onPressed: organizing
                    ? null
                    : () => runMagicOrganize(context, ref),
                child: Text(l10n.magicOrganizeTitle),
              ),
              FilledButton.tonal(
                key: const Key('control-center-settings'),
                onPressed: () => open(Routes.settings),
                child: Text(l10n.settings),
              ),
            ],
          ),
          const SizedBox(height: 20),
          Text(l10n.controlActiveWork, style: theme.textTheme.titleLarge),
          for (final task in tasks)
            ProgressCard(
              margin: const EdgeInsets.only(top: 8),
              data: ProgressCardData(
                type: task is ActivityScanning
                    ? ProgressCardType.scan
                    : ProgressCardType.job,
                title: activityLabel(l10n, task),
                progress: switch (task) {
                  ActivityScanning(:final progress) ||
                  ActivityJob(:final progress) ||
                  ActivityUpgrade(:final progress) => progress.clamp(0, 1),
                  ActivityOrganizing(:final progress) => progress.fraction,
                  _ => 0,
                },
                onPause: switch (task) {
                  ActivityScanning() =>
                    () => ref.read(scanEngineProvider).pause(),
                  ActivityUpgrade(kind: ActivityUpgradeKind.faces) =>
                    () => ref.read(glintBackfillProvider).pause(),
                  ActivityUpgrade(kind: ActivityUpgradeKind.bodies) =>
                    () => ref.read(embeddingBackfillProvider).pause(),
                  ActivityUpgrade(kind: ActivityUpgradeKind.positions) =>
                    () => ref.read(poseSemanticsBackfillProvider).pause(),
                  _ => null,
                },
                onTap: task is ActivityJob
                    ? () => open('${Routes.activity}/${task.id}')
                    : null,
              ),
            ),
          if (scan?.phase == ScanPhase.paused)
            ProgressCard(
              margin: const EdgeInsets.only(top: 8),
              data: ProgressCardData(
                type: ProgressCardType.scan,
                title: l10n.scanPaused,
                progress: scan!.fraction ?? 0,
                isPaused: true,
                onResume: () =>
                    ref.read(scanEngineProvider).start(enumerate: false),
              ),
            ),
          if (faces?.paused == true && faces?.running != true)
            ProgressCard(
              margin: const EdgeInsets.only(top: 8),
              data: ProgressCardData(
                type: ProgressCardType.job,
                title: l10n.activityUpgradingFaces,
                progress: faces!.fraction,
                isPaused: true,
                onResume: canResumeUpgrade
                    ? () => ref.read(glintBackfillProvider).run()
                    : null,
              ),
            ),
          if (bodies?.paused == true && bodies?.running != true)
            ProgressCard(
              margin: const EdgeInsets.only(top: 8),
              data: ProgressCardData(
                type: ProgressCardType.job,
                title: l10n.activityUpgradingBodies,
                progress: bodies!.total > 0
                    ? (bodies.processed / bodies.total).clamp(0.0, 1.0)
                    : 0.0,
                isPaused: true,
                onResume: canResumeUpgrade
                    ? () => ref.read(embeddingBackfillProvider).runFullUpgrade()
                    : null,
              ),
            ),
          if (positions?.paused == true && positions?.running != true)
            ProgressCard(
              margin: const EdgeInsets.only(top: 8),
              data: ProgressCardData(
                type: ProgressCardType.job,
                title: l10n.activityUpgradingPositions,
                progress: positions!.fraction,
                isPaused: true,
                onResume: canResumeUpgrade
                    ? () => ref.read(poseSemanticsBackfillProvider).run()
                    : null,
              ),
            ),
          if (tasks.isEmpty &&
              scan?.phase != ScanPhase.paused &&
              faces?.paused != true &&
              bodies?.paused != true &&
              positions?.paused != true)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Text(l10n.controlNoActiveWork),
            ),
          for (final job in recentJobs)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                activityLabel(
                  l10n,
                  ActivityJob(
                    id: job.id,
                    type: job.type,
                    progress: job.progress,
                  ),
                ),
              ),
              subtitle: Text(
                job.status == 'completed'
                    ? l10n.statusCompleted
                    : l10n.statusFailed,
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => open('${Routes.activity}/${job.id}'),
            ),
          TextButton.icon(
            key: const Key('control-center-activity'),
            onPressed: () => open(Routes.activity),
            icon: const Icon(Icons.history_rounded),
            label: Text(l10n.controlHistory),
          ),
        ],
      ),
    );
  }
}
