import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/router.dart';
import '../../domain/grouping/grouping_runner.dart';
import '../../domain/grouping/library_update_state.dart';
import '../../domain/queue/pc_task_queue.dart';
import '../../domain/scan/active_scan_state.dart';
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
    final organizing =
        ref.watch(manualSortRunningProvider) ||
        ref.watch(magicOrganizeProgressProvider) != null;
    final recentJobs = (ref.watch(jobsProvider).value ?? const [])
        .where(
          (job) =>
              job.status == 'completed' ||
              job.status == 'failed' ||
              job.status == 'lost',
        )
        .take(2);
    final queueState =
        ref.watch(pcTaskQueueStateProvider).value ??
        ref.read(pcTaskQueueProvider).state;
    final anyActive =
        scan?.isActive == true || queueState.isRunning || server is ServerBusy;
    final canResumeUpgrade = server is ServerReady || server is ServerBusy;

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
                onPressed:
                    scan?.isActive == true ||
                        queueState.containsKind(PcTaskKind.scan)
                    ? null
                    : () {
                        if (session == null) {
                          open(Routes.pair);
                        } else {
                          ref
                              .read(pcTaskQueueProvider)
                              .enqueue(PcTaskKind.scan);
                        }
                      },
                child: Text(
                  anyActive && scan?.isActive != true
                      ? l10n.queueScan
                      : l10n.scanNow,
                ),
              ),
              FilledButton.tonal(
                onPressed:
                    organizing ||
                        queueState.containsKind(PcTaskKind.magicOrganize)
                    ? null
                    : () => enqueueOrRunMagicOrganize(context, ref),
                child: Text(
                  anyActive && !organizing
                      ? l10n.queueMagicOrganize
                      : l10n.magicOrganizeTitle,
                ),
              ),
              FilledButton.tonal(
                key: const Key('control-center-settings'),
                onPressed: () => open(Routes.settings),
                child: Text(l10n.settings),
              ),
            ],
          ),
          if (queueState.waitingReason != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  const Icon(Icons.hourglass_top_rounded, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      queueState.waitingReason!,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 20),
          Text(l10n.controlActiveWork, style: theme.textTheme.titleLarge),
          for (final task in tasks)
            ProgressCard(
              margin: const EdgeInsets.only(top: 8),
              data: ProgressCardData(
                type: task is ActivityScanning || task is ActivityBackgroundScan
                    ? ProgressCardType.scan
                    : ProgressCardType.job,
                title: switch (task) {
                  ActivityLibraryUpdate() => 'Updating library',
                  ActivityBackgroundScan(:final task) => task.title,
                  _ => activityLabel(l10n, task),
                },
                subtitle: switch (task) {
                  ActivityLibraryUpdate(:final update) => update.cancelling
                      ? 'Stopping…'
                      : '${update.progress.collectionLabel} · ${update.progress.stageLabel}',
                  ActivityBackgroundScan(:final task) => task.cancelling
                      ? 'Cancelling…'
                      : task.detail,
                  ActivityScanning() => scan?.message,
                  _ => null,
                },
                progress: switch (task) {
                  ActivityScanning(:final progress) ||
                  ActivityJob(:final progress) ||
                  ActivityUpgrade(:final progress) => progress.clamp(0, 1),
                  ActivityOrganizing(:final progress) => progress.fraction,
                  ActivityLibraryUpdate(:final progress) => progress,
                  ActivityBackgroundScan(:final progress) => progress,
                  _ => 0,
                },
                stepLabel: switch (task) {
                  ActivityLibraryUpdate(:final update) =>
                    update.progress.step > 0
                        ? 'Step ${update.progress.step} of ${update.progress.totalSteps}'
                        : 'Starting…',
                  ActivityBackgroundScan(:final task) =>
                    task.total > 0 ? '${task.done} of ${task.total}' : null,
                  _ => null,
                },
                etaLabel: switch (task) {
                  ActivityLibraryUpdate(:final update) =>
                    '${formatElapsedDuration(update.elapsed)} elapsed',
                  _ => null,
                },
                onPause: switch (task) {
                  ActivityScanning() => () {
                    if (queueState.current?.kind == PcTaskKind.scan) {
                      ref.read(pcTaskQueueProvider).pauseCurrent();
                    } else {
                      ref.read(scanEngineProvider).pause();
                    }
                  },
                  ActivityUpgrade(kind: ActivityUpgradeKind.faces) => () {
                    if (queueState.current?.kind == PcTaskKind.faceUpgrade) {
                      ref.read(pcTaskQueueProvider).pauseCurrent();
                    } else {
                      ref.read(glintBackfillProvider).pause();
                    }
                  },
                  ActivityUpgrade(kind: ActivityUpgradeKind.bodies) => () {
                    if (queueState.current?.kind == PcTaskKind.bodyUpgrade) {
                      ref.read(pcTaskQueueProvider).pauseCurrent();
                    } else {
                      ref.read(embeddingBackfillProvider).pause();
                    }
                  },
                  ActivityUpgrade(kind: ActivityUpgradeKind.positions) => () {
                    if (queueState.current?.kind == PcTaskKind.poseSemantics) {
                      ref.read(pcTaskQueueProvider).pauseCurrent();
                    } else {
                      ref.read(poseSemanticsBackfillProvider).pause();
                    }
                  },
                  _ => null,
                },
                onCancel: switch (task) {
                  ActivityScanning() => () {
                    if (queueState.current?.kind == PcTaskKind.scan) {
                      ref.read(pcTaskQueueProvider).pauseCurrent();
                    }
                    ref.read(scanEngineProvider).cancel();
                  },
                  ActivityBackgroundScan(:final task) => task.cancelling
                      ? null
                      : () => ref
                            .read(activeScanProvider.notifier)
                            .cancel(task.id),
                  ActivityOrganizing() => () {
                    if (queueState.current?.kind == PcTaskKind.magicOrganize) {
                      ref.read(pcTaskQueueProvider).pauseCurrent();
                    }
                  },
                  ActivityUpgrade(kind: ActivityUpgradeKind.faces) => () {
                    if (queueState.current?.kind == PcTaskKind.faceUpgrade) {
                      ref.read(pcTaskQueueProvider).pauseCurrent();
                    } else {
                      ref.read(glintBackfillProvider).pause();
                    }
                  },
                  ActivityUpgrade(kind: ActivityUpgradeKind.bodies) => () {
                    if (queueState.current?.kind == PcTaskKind.bodyUpgrade) {
                      ref.read(pcTaskQueueProvider).pauseCurrent();
                    } else {
                      ref.read(embeddingBackfillProvider).pause();
                    }
                  },
                  ActivityUpgrade(kind: ActivityUpgradeKind.positions) => () {
                    if (queueState.current?.kind == PcTaskKind.poseSemantics) {
                      ref.read(pcTaskQueueProvider).pauseCurrent();
                    } else {
                      ref.read(poseSemanticsBackfillProvider).pause();
                    }
                  },
                  ActivityLibraryUpdate(:final update) => update.cancelling
                      ? null
                      : () => ref
                            .read(libraryUpdateProvider.notifier)
                            .cancelByUser(),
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
                onResume: () => ref
                    .read(pcTaskQueueProvider)
                    .enqueue(PcTaskKind.scan, enumerateScan: false),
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
                    ? () => ref
                          .read(pcTaskQueueProvider)
                          .enqueue(PcTaskKind.faceUpgrade)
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
                    ? () => ref
                          .read(pcTaskQueueProvider)
                          .enqueue(PcTaskKind.bodyUpgrade)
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
                    ? () => ref
                          .read(pcTaskQueueProvider)
                          .enqueue(PcTaskKind.poseSemantics)
                    : null,
              ),
            ),
          if (queueState.queued.isNotEmpty) ...[
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.queueUpNext(queueState.queued.length),
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                TextButton(
                  key: const Key('control-center-clear-queue'),
                  onPressed: () =>
                      ref.read(pcTaskQueueProvider).clearQueued(),
                  child: Text(l10n.queueClear),
                ),
              ],
            ),
            for (var idx = 0; idx < queueState.queued.length; idx++)
              ListTile(
                key: Key('queue-item-${queueState.queued[idx].id}'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: CircleAvatar(
                  radius: 12,
                  child: Text('${idx + 1}', style: theme.textTheme.labelSmall),
                ),
                title: Text(
                  _queueTaskLabel(l10n, queueState.queued[idx].kind),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (idx > 0)
                      IconButton(
                        key: Key('queue-move-up-${queueState.queued[idx].id}'),
                        icon: const Icon(Icons.arrow_upward, size: 18),
                        tooltip: l10n.queueMoveUp,
                        onPressed: () => ref
                            .read(pcTaskQueueProvider)
                            .moveUp(queueState.queued[idx].id),
                      ),
                    IconButton(
                      key: Key('queue-remove-${queueState.queued[idx].id}'),
                      icon: const Icon(Icons.close, size: 18),
                      tooltip: l10n.queueRemove,
                      onPressed: () => ref
                          .read(pcTaskQueueProvider)
                          .removeQueued(queueState.queued[idx].id),
                    ),
                  ],
                ),
              ),
          ],
          if (queueState.pausedByUser &&
              (queueState.queued.isNotEmpty || queueState.current != null)) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.tonal(
                key: const Key('control-center-resume-queue'),
                onPressed: () => ref.read(pcTaskQueueProvider).resumeQueue(),
                child: Text(l10n.queueResume),
              ),
            ),
          ],
          if (tasks.isEmpty &&
              queueState.current == null &&
              queueState.queued.isEmpty &&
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

String _queueTaskLabel(AppLocalizations l10n, PcTaskKind kind) => switch (kind) {
  PcTaskKind.scan => l10n.queueTaskScan,
  PcTaskKind.faceUpgrade => l10n.queueTaskFaceUpgrade,
  PcTaskKind.bodyUpgrade => l10n.queueTaskBodyUpgrade,
  PcTaskKind.poseSemantics => l10n.queueTaskPoseSemantics,
  PcTaskKind.magicOrganize => l10n.queueTaskMagicOrganize,
};
