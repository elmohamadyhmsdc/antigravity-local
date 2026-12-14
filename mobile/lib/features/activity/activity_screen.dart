import 'package:drift/drift.dart' show Value;
import '../../ui/selection/selection_collection.dart';
import '../../ui/selection/collection_actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/router.dart';
import '../../data/db/app_database.dart';
import '../../domain/grouping/grouping_runner.dart';
import '../../domain/grouping/library_update_state.dart';
import '../../domain/queue/pc_task_queue.dart';
import '../../domain/scan/active_scan_state.dart';
import '../../domain/scan/scan_state.dart';
import '../../ui/activity/activity_presentation.dart';
import '../../ui/activity/activity_state_provider.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../../providers.dart';
import '../../studio_providers.dart';
import '../../ui/collection/segmented_bar.dart';
import '../../ui/scaffolds/sheet_scaffold.dart';
import '../../ui/sheets/confirm_sheet.dart';
import '../../ui/states/empty_state.dart';
import '../../ui/states/progress_card.dart';
import '../jobs/jobs_screen.dart' show jobStatusLabel, jobTypeLabel;
import '../shared/empty_state.dart' show LoadingBox, RetryState;

/// A1 — Unified Activity Screen (Now || History).
/// The single home for observing library scans and background AI jobs.
class ActivityScreen extends ConsumerStatefulWidget {
  const ActivityScreen({super.key, this.initialTab = 0});

  final int initialTab; // 0 = Now, 1 = History

  @override
  ConsumerState<ActivityScreen> createState() => _ActivityScreenState();
}

class _ActivityScreenState extends ConsumerState<ActivityScreen> {
  late int _selectedTab;
  int _historyFilter = 0; // 0 = All, 1 = Completed, 2 = Failed

  @override
  void initState() {
    super.initState();
    _selectedTab = widget.initialTab;
  }

  Future<void> _clearFinished(WidgetRef ref) async {
    final confirmed = await ConfirmSheet.show(
      context: context,
      title: 'Clear finished tasks',
      message: 'Remove all completed and failed tasks from the history?',
      confirmLabel: 'Clear',
      isDanger: false,
    );
    if (confirmed != true || !mounted) return;

    final jobs = ref.read(jobsProvider).value ?? const [];
    final tracker = ref.read(jobTrackerProvider);
    for (final job in jobs) {
      if (['completed', 'failed', 'lost'].contains(job.status)) {
        await tracker.remove(job);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scan = ref.watch(scanProgressProvider).value;
    final jobsAsync = ref.watch(jobsProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.homeActivity),
        actions: [
          if (_selectedTab == 1)
            IconButton(
              tooltip: 'Clear finished tasks',
              icon: const Icon(Icons.delete_sweep_outlined),
              onPressed: () => _clearFinished(ref),
            ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: SegmentedBar<int>(
              segments: const [
                SegmentItem(
                  value: 0,
                  label: 'Now',
                  icon: Icons.pending_actions,
                ),
                SegmentItem(value: 1, label: 'History', icon: Icons.history),
              ],
              selected: _selectedTab,
              onSelected: (i) => setState(() => _selectedTab = i),
            ),
          ),
          Expanded(
            child: jobsAsync.when(
              loading: () => const LoadingBox(),
              error: (_, _) => RetryState(
                onRetry: () {
                  ref.invalidate(jobsProvider);
                  ref.invalidate(scanProgressProvider);
                },
              ),
              data: (jobs) => _selectedTab == 0
                  ? _buildNowTab(context, scan, jobs)
                  : _buildHistoryTab(context, jobs),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNowTab(
    BuildContext context,
    ScanProgress? scan,
    List<JobRow> jobs,
  ) {
    final l10n = AppLocalizations.of(context);
    final activeJobs = jobs.where((j) {
      return const [
        'uploading',
        'running',
        'queued',
        'downloading',
        'paused',
      ].contains(j.status);
    }).toList();

    final isScanActive =
        scan != null && (scan.isActive || scan.phase == ScanPhase.paused);
    final libraryUpdate = ref.watch(libraryUpdateProvider);
    final activeScans = ref.watch(activeScanProvider);
    final faces = ref.watch(glintBackfillProgressProvider).value;
    final bodies = ref.watch(bodyBackfillProgressProvider).value;
    final positions = ref.watch(poseSemanticsProgressProvider).value;
    final organize = ref.watch(magicOrganizeProgressProvider);
    final queueState =
        ref.watch(pcTaskQueueStateProvider).value ??
        ref.read(pcTaskQueueProvider).state;
    final hasUpgrades =
        faces?.running == true ||
        bodies?.running == true ||
        positions?.running == true ||
        organize != null;

    if (!isScanActive &&
        libraryUpdate == null &&
        activeScans.isEmpty &&
        !hasUpgrades &&
        activeJobs.isEmpty) {
      return const Center(
        child: EmptyState(
          icon: Icons.check_circle_outline,
          title: 'No active activity',
          subtitle:
              'Library scans and background AI tasks will show progress here.',
        ),
      );
    }

    final theme = Theme.of(context);
    final engine = ref.read(scanEngineProvider);

    return SelectionCollection<JobRow>(
      name: 'active-jobs',
      items: activeJobs,
      idOf: (j) => j.id,
      actions: (items) => jobCollectionActions(ref, items),
      builder: (context, selection) => ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          if (libraryUpdate != null) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(
                'Library Update',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
            ProgressCard(
              data: ProgressCardData(
                type: ProgressCardType.job,
                title: 'Updating library',
                subtitle: libraryUpdate.cancelling
                    ? 'Stopping…'
                    : '${libraryUpdate.progress.collectionLabel} · ${libraryUpdate.progress.stageLabel}',
                progress: libraryUpdate.progress.step > 0
                    ? libraryUpdate.progress.fraction
                    : null,
                stepLabel: libraryUpdate.progress.step > 0
                    ? 'Step ${libraryUpdate.progress.step} of ${libraryUpdate.progress.totalSteps}'
                    : 'Starting…',
                etaLabel:
                    '${formatElapsedDuration(libraryUpdate.elapsed)} elapsed',
                onCancel: libraryUpdate.cancelling
                    ? null
                    : () => ref
                          .read(libraryUpdateProvider.notifier)
                          .cancelByUser(),
              ),
            ),
          ],
          // 1. Library scan progress card
          if (isScanActive) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(
                'Library Scan',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
            ProgressCard(
              data: ProgressCardData(
                type: ProgressCardType.scan,
                title: scan.grouping
                    ? l10n.scanSorting
                    : (scan.activityTitle ?? 'Library Face & Pose Analysis'),
                subtitle: (scan.grouping || scan.phase == ScanPhase.waiting) &&
                        scan.message != null
                    ? scan.message
                    : scan.phase == ScanPhase.preparing
                    ? (scan.found > 0
                          ? 'Listing albums · ${scan.found} found'
                          : 'Preparing scan…')
                    : '${scan.done + scan.failed} of ${scan.total} items scanned (${scan.facesFound} faces, ${scan.bodiesFound} bodies)',
                progress: scan.fraction,
                isPaused: scan.phase == ScanPhase.paused,
                onPause: scan.isActive ? engine.pause : null,
                onCancel: scan.isActive
                    ? () {
                        if (queueState.current?.kind == PcTaskKind.scan) {
                          ref.read(pcTaskQueueProvider).pauseCurrent();
                        }
                        engine.cancel();
                      }
                    : null,
                onResume: scan.phase == ScanPhase.paused
                    ? () => engine.start(enumerate: false)
                    : null,
                onTap: () => context.push(Routes.settingsLibrary),
              ),
            ),
            if (scan.phase == ScanPhase.paused)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 4,
                ),
                child: Text(
                  scan.pauseReason == PauseReason.user
                      ? 'You paused the scan.'
                      : (scan.pauseReason?.name ?? 'Scan paused'),
                  style: theme.textTheme.bodyMedium,
                ),
              ),
            StreamBuilder<List<MediaRow>>(
              stream: ref.watch(libraryRepositoryProvider).watchFailedMedia(),
              builder: (context, snapshot) {
                final failed = snapshot.data ?? const [];
                if (failed.isEmpty) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 4,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${failed.length} failed files',
                          style: theme.textTheme.bodyMedium,
                        ),
                      ),
                      TextButton(
                        onPressed: () async {
                          await ref
                              .read(libraryRepositoryProvider)
                              .requeueFailed();
                        },
                        child: const Text('Retry all'),
                      ),
                    ],
                  ),
                );
              },
            ),
            if (scan.failed > 0)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.warning_amber_rounded),
                  label: Text('${scan.failed} files could not be scanned'),
                  onPressed: () {
                    SheetScaffold.show(
                      context: context,
                      builder: (_) =>
                          FailedItemsSheet(failedCount: scan.failed),
                    );
                  },
                ),
              ),
            const SizedBox(height: 16),
          ],

          // 1b. Active Background Scans & Rescans
          if (activeScans.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(
                'Active Scans',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
            for (final bgScan in activeScans)
              ProgressCard(
                data: ProgressCardData(
                  type: ProgressCardType.scan,
                  title: bgScan.title,
                  subtitle: bgScan.cancelling ? 'Cancelling…' : bgScan.detail,
                  progress: bgScan.progress,
                  stepLabel: bgScan.total > 0
                      ? '${bgScan.done} of ${bgScan.total}'
                      : null,
                  onCancel: bgScan.cancelling
                      ? null
                      : () => ref
                            .read(activeScanProvider.notifier)
                            .cancel(bgScan.id),
                ),
              ),
            const SizedBox(height: 16),
          ],

          // 1c. Active Library Upgrades & Magic Organize
          if (hasUpgrades) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(
                'Library Upgrades',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
            if (faces?.running == true)
              ProgressCard(
                data: ProgressCardData(
                  type: ProgressCardType.scan,
                  title: l10n.activityUpgradingFaces,
                  subtitle: '${faces!.upgraded} of ${faces.total} faces',
                  progress: faces.fraction,
                  onCancel: () {
                    if (queueState.current?.kind == PcTaskKind.faceUpgrade) {
                      ref.read(pcTaskQueueProvider).pauseCurrent();
                    } else {
                      ref.read(glintBackfillProvider).pause();
                    }
                  },
                ),
              ),
            if (bodies?.running == true)
              ProgressCard(
                data: ProgressCardData(
                  type: ProgressCardType.scan,
                  title: l10n.activityUpgradingBodies,
                  subtitle: '${bodies!.upgraded} of ${bodies.total} photos',
                  progress: bodies.total > 0
                      ? (bodies.upgraded / bodies.total).clamp(0.0, 1.0)
                      : null,
                  onCancel: () {
                    if (queueState.current?.kind == PcTaskKind.bodyUpgrade) {
                      ref.read(pcTaskQueueProvider).pauseCurrent();
                    } else {
                      ref.read(embeddingBackfillProvider).pause();
                    }
                  },
                ),
              ),
            if (positions?.running == true)
              ProgressCard(
                data: ProgressCardData(
                  type: ProgressCardType.scan,
                  title: l10n.activityUpgradingPositions,
                  subtitle: '${positions!.upgraded} of ${positions.total} bodies',
                  progress: positions.fraction,
                  onCancel: () {
                    if (queueState.current?.kind == PcTaskKind.poseSemantics) {
                      ref.read(pcTaskQueueProvider).pauseCurrent();
                    } else {
                      ref.read(poseSemanticsBackfillProvider).pause();
                    }
                  },
                ),
              ),
            if (organize != null)
              ProgressCard(
                data: ProgressCardData(
                  type: ProgressCardType.job,
                  title: l10n.magicOrganizeTitle,
                  subtitle: magicOrganizeStageLabel(l10n, organize),
                  progress: organize.fraction,
                  onCancel: () {
                    if (queueState.current?.kind == PcTaskKind.magicOrganize) {
                      ref.read(pcTaskQueueProvider).pauseCurrent();
                    }
                  },
                ),
              ),
            const SizedBox(height: 16),
          ],

          // 2. Active Background AI Tasks
          if (activeJobs.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(
                'Active Tasks (${activeJobs.length})',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
            for (final job in activeJobs)
              selection.tile(
                job,
                onOpen: () => context.push('${Routes.activity}/${job.id}'),
                child: ProgressCard(
                  data: ProgressCardData(
                    type: ProgressCardType.job,
                    title: jobTypeLabel(l10n, job.type),
                    subtitle: jobStatusLabel(l10n, job.status),
                    progress: job.progress,
                    isPaused: job.status == 'paused',
                    onResume: job.status == 'paused'
                        ? () => ref.read(jobTrackerProvider).resume(job)
                        : null,
                    onPause:
                        const [
                          'uploading',
                          'running',
                          'downloading',
                        ].contains(job.status)
                        ? () => ref.read(jobTrackerProvider).pause(job)
                        : null,
                    onTap: () => context.push('${Routes.activity}/${job.id}'),
                    onCancel: () async {
                      final confirmed = await ConfirmSheet.show(
                        context: context,
                        title: 'Cancel Task',
                        message:
                            'Are you sure you want to cancel this ${jobTypeLabel(l10n, job.type)} task?',
                        confirmLabel: 'Cancel Task',
                        isDanger: true,
                      );
                      if (confirmed == true) {
                        final tracker = ref.read(jobTrackerProvider);
                        await tracker.pause(job);
                        await tracker.remove(job);
                      }
                    },
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildHistoryTab(BuildContext context, List<JobRow> jobs) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);

    final finishedJobs = jobs.where((j) {
      if (_historyFilter == 1) return j.status == 'completed';
      if (_historyFilter == 2) {
        return j.status == 'failed' || j.status == 'lost';
      }
      return const [
        'completed',
        'failed',
        'lost',
        'cancelled',
      ].contains(j.status);
    }).toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: SegmentedBar<int>(
            segments: const [
              SegmentItem(value: 0, label: 'All'),
              SegmentItem(value: 1, label: 'Completed'),
              SegmentItem(value: 2, label: 'Failed'),
            ],
            selected: _historyFilter,
            onSelected: (val) => setState(() => _historyFilter = val),
          ),
        ),
        Expanded(
          child: finishedJobs.isEmpty
              ? const Center(
                  child: EmptyState(
                    icon: Icons.history,
                    title: 'No task history',
                    subtitle: 'Finished and failed tasks will appear here.',
                  ),
                )
              : SelectionCollection<JobRow>(
                  name: 'history-jobs',
                  items: finishedJobs,
                  idOf: (j) => j.id,
                  actions: (items) => jobCollectionActions(ref, items),
                  builder: (context, selection) => ListView.separated(
                    padding: const EdgeInsets.all(16),
                    itemCount: finishedJobs.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final job = finishedJobs[index];
                      final isFailed =
                          job.status == 'failed' || job.status == 'lost';
                      final isCompleted = job.status == 'completed';

                      return selection.tile(
                        job,
                        onOpen: () =>
                            context.push('${Routes.activity}/${job.id}'),
                        child: ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          leading: CircleAvatar(
                            backgroundColor: isFailed
                                ? theme.colorScheme.errorContainer
                                : theme.colorScheme.surfaceContainerHighest,
                            child: Icon(
                              isFailed
                                  ? Icons.error_outline
                                  : (isCompleted
                                        ? Icons.check
                                        : Icons.hourglass_empty),
                              color: isFailed
                                  ? theme.colorScheme.error
                                  : theme.colorScheme.primary,
                            ),
                          ),
                          title: Text(jobTypeLabel(l10n, job.type)),
                          subtitle: Text(
                            '${jobStatusLabel(l10n, job.status)}${job.error != null ? ' · ${job.error}' : ''}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (isFailed)
                                IconButton(
                                  icon: const Icon(Icons.refresh),
                                  tooltip: 'Retry',
                                  onPressed: () async {
                                    await ref
                                        .read(jobTrackerProvider)
                                        .resume(job);
                                  },
                                ),
                              IconButton(
                                icon: const Icon(Icons.chevron_right),
                                onPressed: () {
                                  context.push('${Routes.activity}/${job.id}');
                                },
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }
}

/// Sheet showing failed scan items with direct retry option.
class FailedItemsSheet extends ConsumerWidget {
  const FailedItemsSheet({super.key, required this.failedCount});

  final int failedCount;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final db = ref.watch(databaseProvider);

    return SheetScaffold(
      title: 'Failed Scan Items',
      actions: [
        FilledButton(
          onPressed: () {
            ref.read(scanEngineProvider).start(enumerate: false);
            Navigator.pop(context);
          },
          child: const Text('Retry scan'),
        ),
      ],
      child: StreamBuilder<List<MediaRow>>(
        stream:
            (db.select(db.media)
                  ..where((m) => m.scanStatus.equals('failed'))
                  ..limit(50))
                .watch(),
        builder: (context, snapshot) {
          final items = snapshot.data ?? const [];
          if (items.isEmpty) {
            return Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                'No detailed error records found.',
                style: theme.textTheme.bodyMedium,
              ),
            );
          }
          return SelectionCollection<MediaRow>(
            name: 'failed-media',
            embedded: true,
            partial: items.length >= 50,
            items: items,
            idOf: (m) => m.id,
            actions: (_) => [
              CollectionAction<MediaRow>(
                id: 'retry',
                label: 'Queue selected files for retry',
                icon: Icons.refresh,
                run: (context, selected) async {
                  await ref
                      .read(libraryRepositoryProvider)
                      .requeueFailed(mediaIds: selected.map((m) => m.id));
                  return true;
                },
              ),
              CollectionAction<MediaRow>(
                id: 'skip',
                label: 'Skip selected failed files',
                icon: Icons.skip_next,
                run: (context, selected) async {
                  await (db.update(db.media)
                        ..where((m) => m.scanStatus.equals('failed'))
                        ..where(
                          (m) => m.id.isIn(
                            selected
                                .where((row) => row.scanStatus == 'failed')
                                .map((row) => row.id),
                          ),
                        ))
                      .write(
                        const MediaCompanion(scanStatus: Value('skipped')),
                      );
                  return true;
                },
              ),
            ],
            builder: (context, selection) => ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: items.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, index) {
                final media = items[index];
                return selection.tile(
                  media,
                  child: ListTile(
                    leading: const Icon(Icons.broken_image_outlined),
                    title: Text(
                      media.assetId,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      media.scanError ?? 'Scan failed',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}
