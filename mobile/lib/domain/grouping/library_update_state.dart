import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'grouping_runner.dart';

/// Live UI/notification state for automatic background library grouping
/// ("Applying your confirmed faces & bodies…") triggered after user confirmations.
class LibraryUpdateState {
  const LibraryUpdateState({
    required this.progress,
    required this.startedAt,
    required this.updatedAt,
    this.cancelling = false,
  });

  final GroupingProgress progress;
  final DateTime startedAt;
  final DateTime updatedAt;
  final bool cancelling;

  Duration get elapsed => updatedAt.difference(startedAt);

  String get notificationText => cancelling
      ? 'Stopping library update…'
      : progress.describe(now: updatedAt);

  LibraryUpdateState copyWith({
    GroupingProgress? progress,
    DateTime? updatedAt,
    bool? cancelling,
  }) => LibraryUpdateState(
    progress: progress ?? this.progress,
    startedAt: startedAt,
    updatedAt: updatedAt ?? this.updatedAt,
    cancelling: cancelling ?? this.cancelling,
  );
}

/// Coordinates visibility, cancellation, and automatic preemption of background
/// confirmation grouping so user-initiated scans and Control Center actions are
/// never silently blocked.
class LibraryUpdateController extends Notifier<LibraryUpdateState?> {
  VoidCallback? _onCancel;
  VoidCallback? _onPreempt;

  @override
  LibraryUpdateState? build() => null;

  void start(
    GroupingProgress initial, {
    required VoidCallback onCancel,
    required VoidCallback onPreempt,
  }) {
    _onCancel = onCancel;
    _onPreempt = onPreempt;
    state = LibraryUpdateState(
      progress: initial,
      startedAt: initial.startedAt,
      updatedAt: initial.startedAt,
    );
  }

  void update(GroupingProgress progress, {DateTime? now}) {
    final current = state;
    if (current == null || current.cancelling) return;
    state = current.copyWith(
      progress: progress,
      updatedAt: now ?? DateTime.now(),
    );
  }

  void tick([DateTime? now]) {
    final current = state;
    if (current == null || current.cancelling) return;
    state = current.copyWith(updatedAt: now ?? DateTime.now());
  }

  /// User tapped Stop/Cancel in Control Center. Cancels immediately and
  /// suppresses automatic retries for the current confirmation revision.
  void cancelByUser() {
    final current = state;
    if (current != null && !current.cancelling) {
      state = current.copyWith(cancelling: true);
    }
    _onCancel?.call();
  }

  /// Preempted by an explicit scan or PC task queue start. Cancels immediately
  /// without suppressing a future run once the library is idle again.
  void preempt() {
    final current = state;
    if (current != null && !current.cancelling) {
      state = current.copyWith(cancelling: true);
    }
    _onPreempt?.call();
  }

  void finish() {
    _onCancel = null;
    _onPreempt = null;
    state = null;
  }
}

final libraryUpdateProvider =
    NotifierProvider<LibraryUpdateController, LibraryUpdateState?>(
      LibraryUpdateController.new,
    );
