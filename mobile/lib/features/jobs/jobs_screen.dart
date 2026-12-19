import '../../ui/selection/selection_collection.dart';
import '../../ui/selection/collection_actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/router.dart';
import '../../data/db/app_database.dart';
import '../../data/repositories/artifact_context.dart';
import '../../l10n/app_localizations.dart';
import '../../providers.dart';
import '../../studio_providers.dart';
import '../../library_providers.dart';
import '../../domain/scan/scan_state.dart';
import '../../domain/jobs/job_progress.dart';
import 'package:intl/intl.dart';
import '../shared/empty_state.dart';
import '../shared/screen_layout.dart';

String jobStatusLabel(AppLocalizations l10n, String status) => switch (status) {
  'uploading' => l10n.statusUploading,
  'queued' => l10n.statusQueued,
  'running' => l10n.statusRunning,
  'paused' => l10n.statusPaused,
  'downloading' => l10n.statusDownloading,
  'completed' => l10n.statusCompleted,
  'failed' => l10n.statusFailed,
  _ => l10n.statusLost,
};
String jobTypeLabel(AppLocalizations l10n, String type) => switch (type) {
  'edit_image' => 'AI Photo Edit',
  'undress_image' => l10n.restyleTitle,
  'build_lora_dataset' => l10n.loraDatasetBuild,
  'train_lora' => l10n.loraTrain,
  'generate_lora_images' => l10n.loraGenerate,
  'measure_reface_poses' => l10n.refaceModelCheckingTarget,
  'reface_photo_lora' => l10n.jobTypeRefacePhotoLora,
  'build_dfm_faceset' => l10n.jobTypeBuildDfmFaceset,
  'train_dfm' => l10n.jobTypeTrainDfm,
  _ =>
    '${l10n.refaceTitle} · ${type.contains('video') ? l10n.resultVideo : l10n.resultPhoto}',
};

class JobsScreen extends ConsumerWidget {
  const JobsScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final scan = ref.watch(scanProgressProvider).value;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Activity'),
        actions: [
          IconButton(
            tooltip: l10n.privateResults,
            onPressed: () => context.push(Routes.results),
            icon: const Icon(Icons.photo_library_outlined),
          ),
          IconButton(
            tooltip: l10n.jobSync,
            onPressed: () => ref.read(jobTrackerProvider).start(),
            icon: const Icon(Icons.sync),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Material(
              color: Theme.of(context).colorScheme.surfaceContainerLow,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(
                  color: Theme.of(
                    context,
                  ).colorScheme.outlineVariant.withValues(alpha: 0.3),
                  width: 0.8,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                leading: Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: Theme.of(
                      context,
                    ).colorScheme.primary.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    Icons.document_scanner_outlined,
                    color: Theme.of(context).colorScheme.primary,
                    size: 20,
                  ),
                ),
                title: const Text(
                  'Library analysis',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: scan == null || scan.phase == ScanPhase.idle
                    ? const Text('No active scan')
                    : Text(
                        '${switch (scan.phase) {
                          ScanPhase.paused => 'Paused',
                          ScanPhase.completed => 'Completed',
                          ScanPhase.waiting => 'Waiting',
                          _ => 'In progress',
                        }} · ${scan.done + scan.failed} / ${scan.total}',
                      ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => context.push(Routes.runningScan),
              ),
            ),
          ),
          Expanded(
            child: ref
                .watch(jobsProvider)
                .when(
                  loading: () => const LoadingBox(),
                  error: (_, _) =>
                      RetryState(onRetry: () => ref.invalidate(jobsProvider)),
                  data: (jobs) => jobs.isEmpty
                      ? EmptyState(
                          icon: Icons.pending_actions_outlined,
                          title: l10n.jobsEmpty,
                          body: l10n.jobsEmptyHint,
                          actionLabel: l10n.refaceTitle,
                          onAction: () => context.push(Routes.reface),
                        )
                      : SelectionCollection<JobRow>(
                          name: 'jobs',
                          items: jobs,
                          idOf: (j) => j.id,
                          actions: (items) => jobCollectionActions(ref, items),
                          builder: (context, selection) => ListView(
                            padding: const EdgeInsets.all(16),
                            children: [
                              for (final states in const [
                                ['uploading', 'running', 'downloading'],
                                ['queued'],
                                ['paused'],
                                ['failed', 'lost'],
                                ['completed'],
                              ])
                                if (jobs.any(
                                  (j) => states.contains(j.status),
                                )) ...[
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 12,
                                    ),
                                    child: Text(
                                      states.first == 'uploading'
                                          ? l10n.jobsInProgress
                                          : jobStatusLabel(l10n, states.first),
                                      style: Theme.of(
                                        context,
                                      ).textTheme.titleMedium,
                                    ),
                                  ),
                                  for (final job in jobs.where(
                                    (j) => states.contains(j.status),
                                  ))
                                    selection.tile(
                                      job,
                                      onOpen: () => context.push(
                                        '${Routes.jobs}/${job.id}',
                                      ),
                                      child: _JobTile(job: job),
                                    ),
                                ],
                            ],
                          ),
                        ),
                ),
          ),
        ],
      ),
    );
  }
}

class _JobTile extends StatelessWidget {
  const _JobTile({required this.job});
  final JobRow job;
  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isCompleted = job.status == 'completed';
    final isFailed = job.status == 'failed' || job.status == 'lost';
    final statusColor = isCompleted
        ? Colors.green
        : isFailed
        ? scheme.error
        : scheme.primary;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: scheme.surfaceContainerLow,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.3),
            width: 0.8,
          ),
        ),
        child: ListTile(
          key: Key('job-${job.id}'),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 6,
          ),
          leading: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: statusColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            alignment: Alignment.center,
            child: Icon(
              isCompleted
                  ? Icons.check_circle_outline_rounded
                  : isFailed
                  ? Icons.error_outline_rounded
                  : Icons.pending_actions_rounded,
              color: statusColor,
              size: 20,
            ),
          ),
          title: Text(
            jobTypeLabel(l10n, job.type),
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 2),
              Text(
                '${jobStatusLabel(l10n, job.status)} · ${(job.progress * 100).round()}%',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              if (!const [
                'completed',
                'failed',
                'lost',
                'paused',
              ].contains(job.status)) ...[
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: job.progress,
                    minHeight: 5,
                    backgroundColor: scheme.surfaceContainerHighest,
                  ),
                ),
              ],
              if (job.error != null) ...[
                const SizedBox(height: 4),
                Text(
                  job.error!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                  ),
                ),
              ],
            ],
          ),
          trailing: Icon(
            Icons.chevron_right_rounded,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
            size: 20,
          ),
          onTap: () => context.push('${Routes.jobs}/${job.id}'),
        ),
      ),
    );
  }
}

class JobDetailScreen extends ConsumerWidget {
  const JobDetailScreen({super.key, required this.id});
  final String id;

  Future<void> _action(
    BuildContext context,
    Future<void> Function() action,
  ) async {
    try {
      await action();
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  Widget _controls(BuildContext context, WidgetRef ref, JobRow job) {
    final l10n = AppLocalizations.of(context);
    final tracker = ref.read(jobTrackerProvider);
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        if (const [
          'uploading',
          'running',
          'queued',
          'downloading',
        ].contains(job.status))
          OutlinedButton.icon(
            key: const Key('job-pause'),
            onPressed: () => _action(context, () => tracker.pause(job)),
            icon: const Icon(Icons.pause),
            label: Text(l10n.jobPause),
          ),
        if (job.error != null &&
            const ['uploading', 'downloading'].contains(job.status))
          FilledButton.icon(
            key: const Key('job-retry-active'),
            onPressed: () => _action(context, () async {
              ref.read(serverStatusTriggerProvider).trigger();
              tracker.start();
            }),
            icon: const Icon(Icons.refresh),
            label: Text(l10n.jobRetry),
          ),
        if (const ['paused', 'failed', 'lost'].contains(job.status))
          FilledButton.icon(
            key: const Key('job-resume'),
            onPressed: () => _action(context, () => tracker.resume(job)),
            icon: const Icon(Icons.play_arrow),
            label: Text(
              job.status == 'paused' ? l10n.jobResume : l10n.jobRetry,
            ),
          ),
        if (job.status == 'completed')
          FilledButton.icon(
            key: const Key('job-result'),
            onPressed: () => context.push('${Routes.results}/${job.id}'),
            icon: const Icon(Icons.photo),
            label: Text(l10n.jobResult),
          ),
        if (const [
          'completed',
          'paused',
          'failed',
          'lost',
        ].contains(job.status))
          TextButton.icon(
            onPressed: () => _action(context, () async {
              if (!await confirm(
                context,
                title: l10n.jobRemove,
                body: l10n.jobRemoveBody,
                confirmLabel: l10n.jobRemove,
                cancelLabel: l10n.cancel,
                destructive: true,
              )) {
                return;
              }
              await tracker.remove(job);
              if (context.mounted) leave(context, Routes.jobs);
            }),
            icon: const Icon(Icons.delete_outline),
            label: Text(l10n.jobRemove),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final jobState = ref.watch(jobProvider(id));
    final currentJob = jobState.value;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.jobDetails)),
      bottomNavigationBar: currentJob == null
          ? null
          : StickyActionBar(child: _controls(context, ref, currentJob)),
      body: jobState.when(
        loading: () => const LoadingBox(),
        error: (_, _) =>
            RetryState(onRetry: () => ref.invalidate(jobProvider(id))),
        data: (job) {
          if (job == null) {
            return EmptyState(
              icon: Icons.pending_actions_outlined,
              title: l10n.jobsEmpty,
            );
          }
          final progress = JobProgress(job.detailsJson);
          final remaining = progress.remaining(job.status);
          final detailLabels = {
            'stage': l10n.jobStage,
            'epoch': l10n.jobEpoch,
            'total_epochs': l10n.jobTotalEpochs,
            'step': l10n.jobStep,
            'total_steps': l10n.jobTotalSteps,
            'loss': l10n.jobLoss,
            'seconds_per_step': l10n.jobSecondsPerStep,
          };
          return ListView(
            padding: const EdgeInsets.all(24),
            children: [
              ScreenIntro(title: jobTypeLabel(l10n, job.type)),
              SurfaceSection(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      jobStatusLabel(l10n, job.status),
                      key: const Key('job-status'),
                    ),
                    const SizedBox(height: 8),
                    LinearProgressIndicator(value: job.progress),
                    Text('${(job.progress * 100).round()}%'),
                    if (job.message?.isNotEmpty == true) Text(job.message!),
                    if (remaining != null)
                      Text(
                        l10n.jobTimeRemaining(
                          remaining.inHours > 0
                              ? l10n.jobHoursMinutes(
                                  remaining.inHours,
                                  remaining.inMinutes % 60,
                                )
                              : l10n.jobMinutes(
                                  remaining.inMinutes +
                                      (remaining.inSeconds % 60 > 0 ? 1 : 0),
                                ),
                        ),
                        key: const Key('job-eta'),
                      ),
                  ],
                ),
              ),
              StreamBuilder<ArtifactContext?>(
                stream: ref.read(studioRepositoryProvider).watchContext(job.id),
                builder: (context, snapshot) {
                  final relation = snapshot.data;
                  if (relation == null) return const SizedBox.shrink();
                  return Column(
                    children: [
                      if (relation.mediaId != null)
                        ListTile(
                          leading: const Icon(Icons.photo_outlined),
                          title: const Text('Source media'),
                          onTap: () => context.push(
                            '${Routes.media}/${relation.mediaId}',
                          ),
                        ),
                      if (relation.referenceMediaId != null)
                        ListTile(
                          leading: const Icon(Icons.image_outlined),
                          title: const Text('Reference photo'),
                          onTap: () => context.push(
                            '${Routes.media}/${relation.referenceMediaId}',
                          ),
                        ),
                      if (relation.personId != null)
                        ListTile(
                          leading: const Icon(Icons.person_outline),
                          title: const Text('Source identity'),
                          onTap: () => context.push(
                            '${Routes.people}/${relation.personId}',
                          ),
                        ),
                      if (relation.targetPersonId != null)
                        ListTile(
                          leading: const Icon(Icons.person_pin_outlined),
                          title: const Text('Target person'),
                          onTap: () => context.push(
                            '${Routes.people}/${relation.targetPersonId}',
                          ),
                        ),
                      if (relation.modelId != null)
                        ListTile(
                          leading: const Icon(Icons.model_training_outlined),
                          title: const Text('Model'),
                          onTap: () => context.push(
                            '${Routes.lora}/model/${relation.modelId}',
                          ),
                        ),
                      if (relation.datasetId != null)
                        ListTile(
                          leading: const Icon(Icons.folder_outlined),
                          title: const Text('Dataset'),
                          onTap: () => context.push(
                            '${Routes.datasets}/${relation.datasetId}',
                          ),
                        ),
                    ],
                  );
                },
              ),
              if (job.type.startsWith('reface_') &&
                  progress.details.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(l10n.refaceQuality),
                if (progress.details['preview'] == true)
                  Text(l10n.refacePreview),
                for (final entry in {
                  'faces_swapped': l10n.refaceSwapped,
                  'faces_skipped': l10n.refaceSkipped,
                  'faces_failed': l10n.refaceFailed,
                }.entries)
                  if (progress.details[entry.key] != null)
                    Text('${entry.value}: ${progress.details[entry.key]}'),
                if (progress.details['settings'] case final Map settings) ...[
                  Text('${l10n.refaceEngine}: ${settings['swapper']}'),
                  Text('${l10n.refaceRestorer}: ${settings['restorer']}'),
                ],
                if (progress.details['identity'] case final Map identity)
                  if (identity['kept'] != null)
                    Text(
                      '${l10n.refaceIdentity}: ${identity['kept']}/${identity['input']}',
                    ),
                if (progress.details['warnings'] case final List warnings)
                  for (final warning in warnings) Text('$warning'),
              ],
              if (!job.type.startsWith('reface_') &&
                  progress.details.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(l10n.trainingDetails),
                for (final entry in progress.details.entries)
                  if (detailLabels.containsKey(entry.key))
                    Text('${detailLabels[entry.key]}: ${entry.value}'),
              ],
              ref
                  .watch(jobEventsProvider(id))
                  .when(
                    loading: () => const SizedBox.shrink(),
                    error: (_, _) => const SizedBox.shrink(),
                    data: (events) => events.isEmpty
                        ? const SizedBox.shrink()
                        : ExpansionTile(
                            key: const Key('job-history'),
                            tilePadding: EdgeInsets.zero,
                            title: Text(l10n.jobHistory),
                            children: [
                              for (final event in events)
                                ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  title: Text(
                                    jobStatusLabel(l10n, event.status),
                                  ),
                                  subtitle: Text(
                                    [
                                      DateFormat.yMd().add_Hms().format(
                                        DateTime.fromMillisecondsSinceEpoch(
                                          event.createdAt,
                                        ),
                                      ),
                                      if (event.message?.isNotEmpty == true)
                                        event.message!,
                                    ].join('\n'),
                                  ),
                                ),
                            ],
                          ),
                  ),
              if (job.error != null) ...[
                const SizedBox(height: 16),
                StatusNotice(
                  message: job.error!,
                  icon: Icons.error_outline,
                  isError: true,
                ),
                const SizedBox(height: 8),
                Text(l10n.jobErrorHint),
              ],
              const SizedBox(height: 24),
            ],
          );
        },
      ),
    );
  }
}
