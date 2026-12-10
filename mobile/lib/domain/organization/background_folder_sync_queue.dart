import 'dart:async';
import 'dart:convert';

import '../../data/db/app_database.dart';
import '../scan/scan_state.dart';
import 'dynamic_auto_organizer.dart';

class _PendingSyncState {
  _PendingSyncState({Set<int>? mediaIds, Set<int>? personIds})
    : mediaIds = mediaIds ?? <int>{},
      personIds = personIds ?? <int>{};

  final Set<int> mediaIds;
  final Set<int> personIds;

  bool get isEmpty => mediaIds.isEmpty && personIds.isEmpty;
}

/// Durable, restart-resumable background folder organization queue.
///
/// Pending media IDs and person IDs are persisted in `settings['organize.pending_sync.v1']`
/// (no Drift schema bump). Manual confirmations, body links, merges, and renames enqueue
/// work in a few milliseconds without blocking the UI; the queue drains in bounded chunks
/// under an optional Android foreground service keep-alive and automatically resumes on
/// next app launch if the app was closed mid-sync.
class BackgroundFolderSyncQueue {
  BackgroundFolderSyncQueue({
    required this.db,
    required this.autoOrganizer,
    this.keepAlive = const NoKeepAlive(),
    this.isScanRunning,
    this.chunkSize = 200,
  });

  static const settingKey = 'organize.pending_sync.v1';

  final AppDatabase db;
  final DynamicAutoOrganizer autoOrganizer;
  final ScanKeepAlive keepAlive;
  final bool Function()? isScanRunning;
  final int chunkSize;

  Future<void> _stateOp = Future<void>.value();
  bool _draining = false;
  bool _recheck = false;
  bool _recheckSilentOnly = true;
  bool _disposed = false;
  Completer<void>? _drainDone;

  bool get isDraining => _draining;

  Future<void> waitUntilIdle() async {
    while (_drainDone != null) {
      await _drainDone!.future;
    }
  }

  Future<({Set<int> mediaIds, Set<int> personIds})> pendingSnapshot() async {
    final state = await _readStateSerialized();
    return (
      mediaIds: Set<int>.from(state.mediaIds),
      personIds: Set<int>.from(state.personIds),
    );
  }

  /// Persists [mediaIds] for background folder sync and triggers a drain unless
  /// [startDrain] is false (e.g. when an active scan already took ownership).
  Future<void> enqueueMedia(
    Iterable<int> mediaIds, {
    bool startDrain = true,
  }) async {
    if (_disposed) return;
    final ids = mediaIds.toSet();
    if (ids.isEmpty) return;
    await _mutateState((s) => s.mediaIds.addAll(ids));
    if (startDrain) unawaited(drain());
  }

  /// Persists [personId] for background folder sync and immediately triggers a drain.
  Future<void> enqueuePerson(int personId, {bool startDrain = true}) =>
      enqueuePeople([personId], startDrain: startDrain);

  /// Persists [personIds] for background folder sync and triggers a drain unless
  /// [startDrain] is false.
  Future<void> enqueuePeople(
    Iterable<int> personIds, {
    bool startDrain = true,
  }) async {
    if (_disposed) return;
    final ids = personIds.toSet();
    if (ids.isEmpty) return;
    await _mutateState((s) => s.personIds.addAll(ids));
    if (startDrain) unawaited(drain());
  }

  /// Called at app startup and after a scan completes to finish any folder syncs
  /// that were interrupted when the app closed or deferred while scanning.
  Future<void> resumeIfPending() async {
    if (_disposed) return;
    final state = await _readStateSerialized();
    if (state.isEmpty) return;
    await drain(silentOnly: true);
  }

  Future<void> drain({bool silentOnly = false}) async {
    if (_disposed) return;
    if (_draining) {
      _recheck = true;
      if (!silentOnly) _recheckSilentOnly = false;
      return;
    }
    _draining = true;
    final done = Completer<void>();
    _drainDone = done;
    var keepAliveStarted = false;
    try {
      var state = await _readStateSerialized();
      if (state.isEmpty) return;
      if (!await autoOrganizer.isEnabled()) {
        await _mutateState((s) {
          s.mediaIds.clear();
          s.personIds.clear();
        });
        return;
      }
      if (isScanRunning?.call() ?? false) return;
      if (silentOnly && !await autoOrganizer.canMoveSilently()) return;

      try {
        await keepAlive.start(
          title: 'Organizing folders',
          text: 'Syncing confirmed photos…',
        );
        keepAliveStarted = true;
      } catch (_) {}

      // Reconcile any moves left 'pending' in person_media_moves from a hard kill mid-move.
      if (!autoOrganizer.organizer.isRunning &&
          !(isScanRunning?.call() ?? false)) {
        try {
          final interrupted = await autoOrganizer.organizer.pending();
          final resumable = interrupted.where((i) => i.canApply).toList();
          if (resumable.isNotEmpty) {
            await autoOrganizer.organizer.apply(resumable);
          }
        } catch (_) {
          // Leave interrupted moves for the next startup retry.
          return;
        }
      }

      var firstPass = true;
      while (!_disposed) {
        if (firstPass) {
          firstPass = false;
        } else {
          state = await _readStateSerialized();
          if (state.isEmpty) break;
          if (!await autoOrganizer.isEnabled()) {
            await _mutateState((s) {
              s.mediaIds.clear();
              s.personIds.clear();
            });
            break;
          }
        }
        if ((isScanRunning?.call() ?? false) ||
            autoOrganizer.organizer.isRunning) {
          break;
        }

        if (state.personIds.isNotEmpty) {
          final personIds = state.personIds.toList();
          final named = await autoOrganizer.organizer.namedPersonIds();
          final eligible = personIds.where(named.contains).toList();
          final resolvedMedia = eligible.isEmpty
              ? const <int>{}
              : await autoOrganizer.organizer.mediaForPeople(eligible);
          await _mutateState((s) {
            s.personIds.removeAll(personIds);
            s.mediaIds.addAll(resolvedMedia);
          });
          continue;
        }

        final remaining = state.mediaIds.length;
        final chunk = state.mediaIds.take(chunkSize).toList();
        if (chunk.isEmpty) break;

        if (keepAliveStarted) {
          try {
            await keepAlive.update(
              remaining == 1
                  ? 'Syncing 1 photo…'
                  : 'Syncing $remaining photos…',
            );
          } catch (_) {}
        }

        try {
          await autoOrganizer.syncBatch(chunk);
        } catch (_) {
          // Leave chunk persisted in SQLite so the next startup / trigger retries it.
          break;
        }

        if (_disposed) break;
        // If a scan or concurrent organizer run deferred the batch, keep IDs persisted.
        if ((isScanRunning?.call() ?? false) ||
            autoOrganizer.organizer.isRunning) {
          break;
        }

        await _mutateState((s) => s.mediaIds.removeAll(chunk));
      }
    } catch (_) {
      // Non-fatal (e.g. database closed during test teardown).
    } finally {
      if (keepAliveStarted) {
        try {
          await keepAlive.stop();
        } catch (_) {}
      }
      _draining = false;
      if (!done.isCompleted) done.complete();
      if (identical(_drainDone, done)) _drainDone = null;
      if (!_disposed && _recheck) {
        final nextSilent = _recheckSilentOnly;
        _recheck = false;
        _recheckSilentOnly = true;
        unawaited(drain(silentOnly: nextSilent));
      }
    }
  }

  Future<_PendingSyncState> _readStateSerialized() {
    final completer = Completer<_PendingSyncState>();
    _stateOp = _stateOp.then((_) async {
      try {
        completer.complete(await _readStateUnsafe());
      } catch (_) {
        completer.complete(_PendingSyncState());
      }
    });
    return completer.future;
  }

  Future<void> _mutateState(void Function(_PendingSyncState state) fn) {
    final completer = Completer<void>();
    _stateOp = _stateOp.then((_) async {
      try {
        if (_disposed) {
          completer.complete();
          return;
        }
        final state = await _readStateUnsafe();
        fn(state);
        await _writeStateUnsafe(state);
        completer.complete();
      } catch (_) {
        if (!completer.isCompleted) completer.complete();
      }
    });
    return completer.future;
  }

  Future<_PendingSyncState> _readStateUnsafe() async {
    final raw = await db.setting(settingKey);
    if (raw == null || raw.isEmpty) return _PendingSyncState();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return _PendingSyncState();
      final mediaRaw = decoded['mediaIds'];
      final personRaw = decoded['personIds'];
      return _PendingSyncState(
        mediaIds: {
          if (mediaRaw is List)
            for (final v in mediaRaw)
              if (v is num) v.toInt(),
        },
        personIds: {
          if (personRaw is List)
            for (final v in personRaw)
              if (v is num) v.toInt(),
        },
      );
    } catch (_) {
      return _PendingSyncState();
    }
  }

  Future<void> _writeStateUnsafe(_PendingSyncState state) async {
    if (state.isEmpty) {
      await (db.delete(
        db.settings,
      )..where((s) => s.key.equals(settingKey))).go();
      return;
    }
    final sortedMedia = state.mediaIds.toList()..sort();
    final sortedPeople = state.personIds.toList()..sort();
    await db.putSetting(
      settingKey,
      jsonEncode({'mediaIds': sortedMedia, 'personIds': sortedPeople}),
    );
  }

  void dispose() {
    _disposed = true;
  }
}
