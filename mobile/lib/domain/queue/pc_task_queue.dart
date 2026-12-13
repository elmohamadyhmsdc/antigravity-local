import 'dart:async';
import 'dart:convert';

import '../../data/api/api_exception.dart';
import '../scan/scan_state.dart';

enum PcTaskKind {
  scan,
  faceUpgrade,
  bodyUpgrade,
  poseSemantics,
  magicOrganize,
}

enum PcTaskStatus {
  queued,
  running,
  waitingForPc,
  paused,
  completed,
  failed,
  cancelled,
}

enum PcAvailability { ready, busy, offline }

class PcTaskExecutionResult {
  const PcTaskExecutionResult._(this.status, [this.reason]);

  const PcTaskExecutionResult.completed() : this._(PcTaskStatus.completed);
  const PcTaskExecutionResult.paused() : this._(PcTaskStatus.paused);
  const PcTaskExecutionResult.busy([String? reason])
    : this._(PcTaskStatus.waitingForPc, reason);
  const PcTaskExecutionResult.offline([String? reason])
    : this._(PcTaskStatus.waitingForPc, reason ?? 'Waiting for PC…');
  const PcTaskExecutionResult.failed(String error)
    : this._(PcTaskStatus.failed, error);

  final PcTaskStatus status;
  final String? reason;

  bool get isWaitingForPc => status == PcTaskStatus.waitingForPc;
}

class PcQueuedTask {
  const PcQueuedTask({
    required this.id,
    required this.kind,
    required this.status,
    required this.enqueuedAt,
    this.startedAt,
    this.finishedAt,
    this.error,
    this.enumerateScan = true,
    this.retrySkipped = false,
  });

  final String id;
  final PcTaskKind kind;
  final PcTaskStatus status;
  final DateTime enqueuedAt;
  final DateTime? startedAt;
  final DateTime? finishedAt;
  final String? error;
  final bool enumerateScan;
  final bool retrySkipped;

  PcQueuedTask copyWith({
    PcTaskStatus? status,
    DateTime? startedAt,
    DateTime? finishedAt,
    String? error,
    bool clearError = false,
  }) {
    return PcQueuedTask(
      id: id,
      kind: kind,
      status: status ?? this.status,
      enqueuedAt: enqueuedAt,
      startedAt: startedAt ?? this.startedAt,
      finishedAt: finishedAt ?? this.finishedAt,
      error: clearError ? null : (error ?? this.error),
      enumerateScan: enumerateScan,
      retrySkipped: retrySkipped,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': kind.name,
    'status': status.name,
    'enqueuedAt': enqueuedAt.millisecondsSinceEpoch,
    if (startedAt != null) 'startedAt': startedAt!.millisecondsSinceEpoch,
    if (finishedAt != null) 'finishedAt': finishedAt!.millisecondsSinceEpoch,
    if (error != null) 'error': error,
    'enumerateScan': enumerateScan,
    'retrySkipped': retrySkipped,
  };

  factory PcQueuedTask.fromJson(Map<String, dynamic> json) {
    final kindName = json['kind'] as String? ?? 'scan';
    final statusName = json['status'] as String? ?? 'queued';
    return PcQueuedTask(
      id: json['id'] as String? ?? '',
      kind: PcTaskKind.values.firstWhere(
        (k) => k.name == kindName,
        orElse: () => PcTaskKind.scan,
      ),
      status: PcTaskStatus.values.firstWhere(
        (s) => s.name == statusName,
        orElse: () => PcTaskStatus.queued,
      ),
      enqueuedAt: DateTime.fromMillisecondsSinceEpoch(
        (json['enqueuedAt'] as num?)?.toInt() ?? 0,
      ),
      startedAt: json['startedAt'] is num
          ? DateTime.fromMillisecondsSinceEpoch((json['startedAt'] as num).toInt())
          : null,
      finishedAt: json['finishedAt'] is num
          ? DateTime.fromMillisecondsSinceEpoch((json['finishedAt'] as num).toInt())
          : null,
      error: json['error'] as String?,
      enumerateScan: json['enumerateScan'] as bool? ?? true,
      retrySkipped: json['retrySkipped'] as bool? ?? false,
    );
  }
}

class PcTaskQueueState {
  const PcTaskQueueState({
    this.current,
    this.queued = const [],
    this.history = const [],
    this.pausedByUser = false,
    this.waitingReason,
  });

  final PcQueuedTask? current;
  final List<PcQueuedTask> queued;
  final List<PcQueuedTask> history;
  final bool pausedByUser;
  final String? waitingReason;

  bool get isRunning => current != null;
  int get queuedCount => queued.length;

  /// Returns 1-based queue position if [kind] is queued (0 if currently running, null if absent).
  int? positionOf(PcTaskKind kind) {
    if (current?.kind == kind) return 0;
    final idx = queued.indexWhere((t) => t.kind == kind);
    return idx >= 0 ? idx + 1 : null;
  }

  PcQueuedTask? taskForKind(PcTaskKind kind) {
    if (current?.kind == kind) return current;
    for (final t in queued) {
      if (t.kind == kind) return t;
    }
    return null;
  }

  bool containsKind(PcTaskKind kind) => positionOf(kind) != null;

  PcTaskQueueState copyWith({
    PcQueuedTask? current,
    bool clearCurrent = false,
    List<PcQueuedTask>? queued,
    List<PcQueuedTask>? history,
    bool? pausedByUser,
    String? waitingReason,
    bool clearWaitingReason = false,
  }) {
    return PcTaskQueueState(
      current: clearCurrent ? null : (current ?? this.current),
      queued: queued ?? this.queued,
      history: history ?? this.history,
      pausedByUser: pausedByUser ?? this.pausedByUser,
      waitingReason: clearWaitingReason
          ? null
          : (waitingReason ?? this.waitingReason),
    );
  }

  Map<String, dynamic> toJson() => {
    if (current != null) 'current': current!.toJson(),
    'queued': queued.map((t) => t.toJson()).toList(),
    'history': history.map((t) => t.toJson()).toList(),
    'pausedByUser': pausedByUser,
  };

  factory PcTaskQueueState.fromJson(Map<String, dynamic> json) {
    final currentRaw = json['current'];
    final queuedRaw = json['queued'] as List<dynamic>? ?? const [];
    final historyRaw = json['history'] as List<dynamic>? ?? const [];
    return PcTaskQueueState(
      current: currentRaw is Map<String, dynamic>
          ? PcQueuedTask.fromJson(currentRaw)
          : null,
      queued: queuedRaw
          .whereType<Map<String, dynamic>>()
          .map(PcQueuedTask.fromJson)
          .toList(),
      history: historyRaw
          .whereType<Map<String, dynamic>>()
          .map(PcQueuedTask.fromJson)
          .toList(),
      pausedByUser: json['pausedByUser'] as bool? ?? false,
    );
  }
}

/// Sequential orchestrator for all PC-backed library tasks (`scan`,
/// `faceUpgrade`, `bodyUpgrade`, `poseSemantics`, `magicOrganize`).
/// Persists queue state in `settings['pc.task_queue.v1']` (no Drift schema bump).
class PcTaskQueue {
  PcTaskQueue({
    required this.readSetting,
    required this.writeSetting,
    required this.checkPcAvailability,
    required this.runTask,
    this.pauseTask,
    this.keepAlive,
    this.onBeforeRunTask,
    Future<void> Function(Duration)? delay,
    DateTime Function()? clock,
  }) : _delay = delay ?? Future<void>.delayed,
       _clock = clock ?? DateTime.now;

  static const settingKey = 'pc.task_queue.v1';
  static const _maxHistory = 10;

  final Future<String?> Function() readSetting;
  final Future<void> Function(String value) writeSetting;
  final PcAvailability Function() checkPcAvailability;
  final Future<PcTaskExecutionResult> Function(PcQueuedTask task) runTask;
  final Future<void> Function(PcTaskKind kind)? pauseTask;
  final ScanKeepAlive? keepAlive;
  final void Function()? onBeforeRunTask;
  final Future<void> Function(Duration) _delay;
  final DateTime Function() _clock;

  final _controller = StreamController<PcTaskQueueState>.broadcast();
  PcTaskQueueState _state = const PcTaskQueueState();
  bool _pumping = false;
  bool _disposed = false;
  int _nextId = 1;
  Completer<void>? _waitSignal;

  PcTaskQueueState get state => _state;
  Stream<PcTaskQueueState> get stream => _controller.stream;

  void _emit(PcTaskQueueState next) {
    _state = next;
    if (!_controller.isClosed) {
      _controller.add(next);
    }
  }

  Future<void> _persist() async {
    try {
      await writeSetting(jsonEncode(_state.toJson()));
    } catch (_) {
      // Non-fatal in unit tests or closed DBs.
    }
  }

  /// Restores persisted queue state on startup. Any unfinished work from a
  /// previous session is restored as `queued` with `pausedByUser = true` so
  /// cold launch never unexpectedly hammers the PC.
  Future<void> restore() async {
    try {
      final raw = await readSetting();
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;
      final loaded = PcTaskQueueState.fromJson(decoded);
      final seenKinds = <PcTaskKind>{};
      final restored = <PcQueuedTask>[];
      for (final rawTask in <PcQueuedTask>[
        if (loaded.current != null) loaded.current!,
        ...loaded.queued,
      ]) {
        if (seenKinds.add(rawTask.kind)) {
          restored.add(rawTask.copyWith(status: PcTaskStatus.queued));
        }
      }
      _emit(
        PcTaskQueueState(
          queued: restored,
          history: loaded.history.take(_maxHistory).toList(),
          pausedByUser: restored.isNotEmpty || loaded.pausedByUser,
        ),
      );
    } catch (_) {
      // Ignore corrupt persisted queue JSON.
    }
  }

  Future<PcQueuedTask> enqueue(
    PcTaskKind kind, {
    bool enumerateScan = true,
    bool retrySkipped = false,
    bool autoResume = true,
  }) async {
    final existing = _state.taskForKind(kind);
    if (existing != null) {
      if (_state.pausedByUser && autoResume) {
        await resumeQueue();
      }
      return existing;
    }
    final now = _clock();
    final task = PcQueuedTask(
      id: '${kind.name}_${now.microsecondsSinceEpoch}_${_nextId++}',
      kind: kind,
      status: PcTaskStatus.queued,
      enqueuedAt: now,
      enumerateScan: enumerateScan,
      retrySkipped: retrySkipped,
    );
    _emit(
      _state.copyWith(
        queued: [..._state.queued, task],
        pausedByUser: autoResume ? false : _state.pausedByUser,
        clearWaitingReason: autoResume,
      ),
    );
    await _persist();
    if (!_state.pausedByUser) {
      unawaited(_pump());
    }
    return task;
  }

  void notifyPcStatusChanged() {
    final signal = _waitSignal;
    if (signal != null && !signal.isCompleted) {
      signal.complete();
    }
    if (!_pumping &&
        !_state.pausedByUser &&
        (_state.queued.isNotEmpty || _state.current != null)) {
      unawaited(_pump());
    }
  }

  Future<void> pauseCurrent() async {
    final activeKind = _state.current?.kind;
    _emit(_state.copyWith(pausedByUser: true, clearWaitingReason: true));
    final signal = _waitSignal;
    if (signal != null && !signal.isCompleted) {
      signal.complete();
    }
    if (activeKind != null) {
      try {
        await pauseTask?.call(activeKind);
      } catch (_) {}
    }
    await _persist();
  }

  Future<void> resumeQueue() async {
    _emit(_state.copyWith(pausedByUser: false, clearWaitingReason: true));
    await _persist();
    unawaited(_pump());
  }

  Future<void> removeQueued(String taskId) async {
    final next = _state.queued.where((t) => t.id != taskId).toList();
    if (next.length == _state.queued.length) return;
    _emit(_state.copyWith(queued: next));
    await _persist();
  }

  Future<void> moveUp(String taskId) async {
    final list = [..._state.queued];
    final idx = list.indexWhere((t) => t.id == taskId);
    if (idx <= 0) return;
    final item = list.removeAt(idx);
    list.insert(idx - 1, item);
    _emit(_state.copyWith(queued: list));
    await _persist();
  }

  Future<void> clearQueued() async {
    if (_state.queued.isEmpty) return;
    _emit(_state.copyWith(queued: const []));
    await _persist();
  }

  Future<void> _waitForPcStep(Duration duration) async {
    final signal = _waitSignal = Completer<void>();
    await Future.any<void>([_delay(duration), signal.future]);
    if (identical(_waitSignal, signal)) {
      _waitSignal = null;
    }
  }

  static String _taskNotificationText(PcTaskKind kind, int queuedAfter) {
    final base = switch (kind) {
      PcTaskKind.scan => 'Library scan',
      PcTaskKind.faceUpgrade => 'Face accuracy upgrade',
      PcTaskKind.bodyUpgrade => 'Body matching upgrade',
      PcTaskKind.poseSemantics => 'Body position analysis',
      PcTaskKind.magicOrganize => 'Magic Organize',
    };
    return queuedAfter > 0 ? '$base (+$queuedAfter queued)' : base;
  }

  Future<void> _pump() async {
    if (_pumping || _disposed || _state.pausedByUser) return;
    if (_state.queued.isEmpty && _state.current == null) return;
    _pumping = true;
    var keepAliveStarted = false;
    try {
      try {
        await keepAlive?.start(
          title: 'PC Task Queue',
          text: 'Running queued tasks…',
        );
        keepAliveStarted = true;
      } catch (_) {}

      var offlineWaited = Duration.zero;
      var offlineBackoff = const Duration(seconds: 5);

      while (!_disposed &&
          !_state.pausedByUser &&
          (_state.current != null || _state.queued.isNotEmpty)) {
        final PcQueuedTask head;
        final List<PcQueuedTask> remaining;
        if (_state.current != null) {
          head = _state.current!;
          remaining = _state.queued;
        } else {
          head = _state.queued.first;
          remaining = _state.queued.sublist(1);
        }

        final avail = checkPcAvailability();
        if (avail != PcAvailability.ready) {
          final reason = avail == PcAvailability.busy
              ? 'Waiting for PC GPU job to finish…'
              : 'Waiting for PC…';
          final waitingHead = head.copyWith(status: PcTaskStatus.waitingForPc);
          _emit(
            _state.copyWith(
              current: waitingHead,
              queued: remaining,
              waitingReason: reason,
            ),
          );
          try {
            await keepAlive?.update(reason);
          } catch (_) {}
          if (avail == PcAvailability.busy) {
            offlineWaited = Duration.zero;
            offlineBackoff = const Duration(seconds: 5);
            await _waitForPcStep(const Duration(seconds: 5));
          } else {
            if (offlineWaited >= const Duration(minutes: 5)) {
              final restoredHead = waitingHead.copyWith(
                status: PcTaskStatus.queued,
              );
              _emit(
                _state.copyWith(
                  clearCurrent: true,
                  queued: [restoredHead, ..._state.queued],
                  pausedByUser: true,
                  waitingReason: 'Waiting for PC…',
                ),
              );
              await _persist();
              break;
            }
            await _waitForPcStep(offlineBackoff);
            offlineWaited += offlineBackoff;
            final nextSec = (offlineBackoff.inSeconds * 2).clamp(5, 60);
            offlineBackoff = Duration(seconds: nextSec);
          }
          if (_state.pausedByUser && _state.current != null) {
            final pausedHead = _state.current!.copyWith(
              status: PcTaskStatus.queued,
            );
            _emit(
              _state.copyWith(
                clearCurrent: true,
                queued: [pausedHead, ..._state.queued],
                clearWaitingReason: true,
              ),
            );
            await _persist();
            break;
          }
          continue;
        }

        offlineWaited = Duration.zero;
        offlineBackoff = const Duration(seconds: 5);

        final running = head.copyWith(
          status: PcTaskStatus.running,
          startedAt: head.startedAt ?? _clock(),
          clearError: true,
        );
        _emit(
          _state.copyWith(
            current: running,
            queued: remaining,
            clearWaitingReason: true,
          ),
        );
        await _persist();

        try {
          await keepAlive?.update(
            _taskNotificationText(running.kind, remaining.length),
          );
        } catch (_) {}

        onBeforeRunTask?.call();

        PcTaskExecutionResult result;
        try {
          result = await runTask(running);
        } on ApiException catch (e) {
          if (e.isGpuBusy || e.isResourcePressure) {
            result = PcTaskExecutionResult.busy(e.message);
          } else if (e.isOffline) {
            result = PcTaskExecutionResult.offline(e.message);
          } else {
            result = PcTaskExecutionResult.failed(e.message);
          }
        } catch (e) {
          result = PcTaskExecutionResult.failed('$e');
        }

        if (_disposed) break;

        if (result.isWaitingForPc) {
          // Hold at current (not duplicated in queued) and wait for PC to become ready.
          final waitingTask = running.copyWith(
            status: PcTaskStatus.waitingForPc,
          );
          _emit(
            _state.copyWith(
              current: waitingTask,
              waitingReason:
                  result.reason ?? 'Waiting for PC GPU job to finish…',
            ),
          );
          try {
            await keepAlive?.update(
              result.reason ?? 'Waiting for PC GPU job to finish…',
            );
          } catch (_) {}
          await _persist();
          await _waitForPcStep(const Duration(seconds: 5));
          if (_state.pausedByUser && _state.current != null) {
            final pausedHead = _state.current!.copyWith(
              status: PcTaskStatus.queued,
            );
            _emit(
              _state.copyWith(
                clearCurrent: true,
                queued: [pausedHead, ..._state.queued],
                clearWaitingReason: true,
              ),
            );
            await _persist();
            break;
          }
          continue;
        }

        if (result.status == PcTaskStatus.paused || _state.pausedByUser) {
          final pausedTask = running.copyWith(status: PcTaskStatus.queued);
          _emit(
            _state.copyWith(
              clearCurrent: true,
              queued: [pausedTask, ..._state.queued],
              pausedByUser: true,
              clearWaitingReason: true,
            ),
          );
          await _persist();
          break;
        }

        final finished = running.copyWith(
          status: result.status == PcTaskStatus.failed
              ? PcTaskStatus.failed
              : PcTaskStatus.completed,
          finishedAt: _clock(),
          error: result.status == PcTaskStatus.failed ? result.reason : null,
        );
        final nextHistory = [finished, ..._state.history].take(_maxHistory).toList();
        _emit(
          _state.copyWith(
            clearCurrent: true,
            history: nextHistory,
            clearWaitingReason: true,
          ),
        );
        await _persist();
      }
    } finally {
      _pumping = false;
      if (keepAliveStarted) {
        try {
          await keepAlive?.stop();
        } catch (_) {}
      }
    }
  }

  void dispose() {
    _disposed = true;
    final signal = _waitSignal;
    if (signal != null && !signal.isCompleted) {
      signal.complete();
    }
    _controller.close();
  }
}
