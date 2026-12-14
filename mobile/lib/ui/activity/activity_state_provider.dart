import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/grouping/library_update_state.dart';
import '../../domain/grouping/magic_organize.dart';
import '../../domain/scan/active_scan_state.dart';
import '../../domain/scan/scan_state.dart';
import '../../library_providers.dart';
import '../../studio_providers.dart';
import '../../data/db/app_database.dart';

sealed class ActivityState {
  const ActivityState();

  bool get isIdle => this is ActivityIdle;
  bool get isBusy => !isIdle;
}

class ActivityIdle extends ActivityState {
  const ActivityIdle();
}

class ActivityScanning extends ActivityState {
  const ActivityScanning({
    required this.done,
    required this.total,
    this.phase = ScanPhase.running,
    this.title,
    this.detail,
    this.pausing = false,
  });

  final int done;
  final int total;
  final ScanPhase phase;
  final String? title;
  final String? detail;
  final bool pausing;

  double get progress => total > 0 ? (done / total).clamp(0.0, 1.0) : 0.0;
}

class ActivityBackgroundScan extends ActivityState {
  const ActivityBackgroundScan(this.task);

  final ActiveScanTask task;

  double? get progress => task.progress;
}

class ActivityJob extends ActivityState {
  const ActivityJob({
    required this.id,
    required this.type,
    required this.progress,
    this.status = 'running',
  });

  final String id;
  final String type;
  final double progress;
  final String status;
}

enum ActivityUpgradeKind { faces, bodies, positions }

class ActivityUpgrade extends ActivityState {
  const ActivityUpgrade({
    required this.kind,
    required this.processed,
    required this.total,
  });

  final ActivityUpgradeKind kind;
  final int processed;
  final int total;

  double get progress => total > 0 ? (processed / total).clamp(0, 1) : 0;
}

class ActivityOrganizing extends ActivityState {
  const ActivityOrganizing(this.progress);

  final MagicOrganizeProgress progress;
}

class ActivityLibraryUpdate extends ActivityState {
  const ActivityLibraryUpdate(this.update);

  final LibraryUpdateState update;

  double? get progress =>
      update.progress.step > 0 ? update.progress.fraction : null;
}

class ActivityMultiple extends ActivityState {
  const ActivityMultiple({
    this.primaryDescription,
    this.primary,
    required this.extraCount,
  });

  final String? primaryDescription;
  final ActivityState? primary;
  final int extraCount;
}

class ActivityFailed extends ActivityState {
  const ActivityFailed({required this.message, this.jobId});

  final String? message;
  final String? jobId;
}

final magicOrganizeProgressProvider =
    NotifierProvider<MagicOrganizeProgressNotifier, MagicOrganizeProgress?>(
      MagicOrganizeProgressNotifier.new,
    );

class MagicOrganizeProgressNotifier extends Notifier<MagicOrganizeProgress?> {
  @override
  MagicOrganizeProgress? build() => null;

  void update(MagicOrganizeProgress? progress) => state = progress;
}

bool _isActiveJob(JobRow job) => switch (job.status) {
  'uploading' || 'queued' || 'running' || 'downloading' => true,
  _ => false,
};

final activeTasksProvider = Provider<List<ActivityState>>((ref) {
  final scan = ref.watch(scanProgressProvider).value;
  final jobs = ref.watch(jobsProvider).value ?? const <JobRow>[];
  final faces = ref.watch(glintBackfillProgressProvider).value;
  final bodies = ref.watch(bodyBackfillProgressProvider).value;
  final positions = ref.watch(poseSemanticsProgressProvider).value;
  final organize = ref.watch(magicOrganizeProgressProvider);
  final libraryUpdate = ref.watch(libraryUpdateProvider);
  final activeScans = ref.watch(activeScanProvider);

  return [
    if (scan != null && scan.isActive)
      ActivityScanning(
        done: scan.done,
        total: scan.total,
        phase: scan.phase,
        title: scan.activityTitle,
        detail: scan.message,
        pausing: scan.pausing,
      ),
    for (final bgScan in activeScans) ActivityBackgroundScan(bgScan),
    if (organize != null) ActivityOrganizing(organize),
    if (libraryUpdate != null) ActivityLibraryUpdate(libraryUpdate),
    if (faces != null && faces.running)
      ActivityUpgrade(
        kind: ActivityUpgradeKind.faces,
        processed: faces.processed,
        total: faces.total,
      ),
    if (bodies != null && bodies.running)
      ActivityUpgrade(
        kind: ActivityUpgradeKind.bodies,
        processed: bodies.processed,
        total: bodies.total,
      ),
    if (positions != null && positions.running)
      ActivityUpgrade(
        kind: ActivityUpgradeKind.positions,
        processed: positions.processed,
        total: positions.total,
      ),
    for (final job in jobs.where(_isActiveJob))
      ActivityJob(
        id: job.id,
        type: job.type,
        progress: job.progress,
        status: job.status,
      ),
  ];
});

final activityStateProvider = Provider<ActivityState>((ref) {
  final tasks = ref.watch(activeTasksProvider);
  final queueState = ref.watch(pcTaskQueueStateProvider).value;
  final queuedCount = queueState?.queuedCount ?? 0;

  if (tasks.isNotEmpty) {
    final totalExtra = (tasks.length - 1) + queuedCount;
    if (totalExtra > 0) {
      return ActivityMultiple(
        primary: tasks.first,
        extraCount: totalExtra,
        primaryDescription: queueState?.waitingReason,
      );
    }
    return tasks.single;
  }

  if (queueState != null && queueState.waitingReason != null) {
    return ActivityMultiple(
      primaryDescription: queueState.waitingReason,
      extraCount: queuedCount,
    );
  }

  final jobs = ref.watch(jobsProvider).value ?? const <JobRow>[];
  for (final job in jobs) {
    if ((job.status == 'failed' || job.status == 'lost') && !job.acknowledged) {
      return ActivityFailed(message: job.error, jobId: job.id);
    }
  }
  return const ActivityIdle();
});
