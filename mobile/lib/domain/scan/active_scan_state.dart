import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/platform/foreground_keep_alive.dart';
import 'scan_state.dart';

/// Snapshot of a secondary/ad-hoc scan or background backfill running on the
/// mobile app (e.g. Deep Precision Rescan, Person Re-detect, Sensitive/Body/
/// Garment/Equipment/Pose/Outline backfill).
class ActiveScanTask {
  const ActiveScanTask({
    required this.id,
    required this.title,
    required this.detail,
    this.done = 0,
    this.total = 0,
    required this.startedAt,
    this.cancelling = false,
  });

  final String id;
  final String title;
  final String detail;
  final int done;
  final int total;
  final DateTime startedAt;
  final bool cancelling;

  double? get progress => total > 0 ? (done / total).clamp(0.0, 1.0) : null;

  String get notificationText {
    if (cancelling) return 'Cancelling…';
    if (total > 0) {
      final pct = ((done / total).clamp(0.0, 1.0) * 100).round();
      return '$detail · $done/$total ($pct%)';
    }
    return detail;
  }

  ActiveScanTask copyWith({
    String? title,
    String? detail,
    int? done,
    int? total,
    bool? cancelling,
  }) => ActiveScanTask(
    id: id,
    title: title ?? this.title,
    detail: detail ?? this.detail,
    done: done ?? this.done,
    total: total ?? this.total,
    startedAt: startedAt,
    cancelling: cancelling ?? this.cancelling,
  );
}

final activeScanKeepAliveProvider = Provider<ScanKeepAlive>(
  (ref) => const ForegroundServiceKeepAlive(
    channelName: 'antigravity_active_scan',
    channelDescription: 'Active scan and background analysis progress.',
  ),
);

/// Tracks all secondary/ad-hoc scans and background backfills so every running
/// scan shows what it is doing in the Android notification, Activity Pill,
/// Control Center, and Activity screen — and can be cancelled from any of them.
class ActiveScanController extends Notifier<List<ActiveScanTask>> {
  final Map<String, void Function()> _cancelCallbacks = {};

  ScanKeepAlive get _keepAlive => ref.read(activeScanKeepAliveProvider);

  @override
  List<ActiveScanTask> build() => const [];

  void start({
    required String id,
    required String title,
    required String detail,
    int done = 0,
    int total = 0,
    void Function()? onCancel,
    DateTime? startedAt,
  }) {
    if (onCancel != null) {
      _cancelCallbacks[id] = onCancel;
    } else {
      _cancelCallbacks.remove(id);
    }
    final task = ActiveScanTask(
      id: id,
      title: title,
      detail: detail,
      done: done,
      total: total,
      startedAt: startedAt ?? DateTime.now(),
    );
    state = [
      for (final existing in state)
        if (existing.id != id) existing,
      task,
    ];
    _syncNotification();
  }

  void update(
    String id, {
    String? title,
    String? detail,
    int? done,
    int? total,
  }) {
    final idx = state.indexWhere((t) => t.id == id);
    if (idx < 0) return;
    final updated = state[idx].copyWith(
      title: title,
      detail: detail,
      done: done,
      total: total,
    );
    final next = List<ActiveScanTask>.of(state);
    next[idx] = updated;
    state = next;
    _syncNotification();
  }

  void cancel(String id) {
    final idx = state.indexWhere((t) => t.id == id);
    if (idx >= 0 && !state[idx].cancelling) {
      final next = List<ActiveScanTask>.of(state);
      next[idx] = state[idx].copyWith(cancelling: true);
      state = next;
      _syncNotification();
    }
    final cb = _cancelCallbacks[id];
    if (cb != null) {
      try {
        cb();
      } on Object {
        // Best-effort cancellation.
      }
    }
  }

  void cancelAll() {
    for (final id in state.map((t) => t.id).toList()) {
      cancel(id);
    }
  }

  void finish(String id) {
    _cancelCallbacks.remove(id);
    final next = state.where((t) => t.id != id).toList();
    if (next.length == state.length) return;
    state = next;
    _syncNotification();
  }

  void _syncNotification() {
    if (state.isEmpty) {
      unawaited(_keepAlive.stop().catchError((Object _) {}));
      return;
    }
    final primary = state.first;
    final title = state.length == 1
        ? primary.title
        : '${primary.title} (+${state.length - 1})';
    final text = primary.notificationText;
    final hasCancel = state.any((t) => _cancelCallbacks.containsKey(t.id));
    unawaited(
      _keepAlive
          .startWithCancel(
            title: title,
            text: text,
            onCancel: hasCancel ? cancelAll : null,
          )
          .catchError((Object _) {}),
    );
  }
}

final activeScanProvider =
    NotifierProvider<ActiveScanController, List<ActiveScanTask>>(
      ActiveScanController.new,
    );
