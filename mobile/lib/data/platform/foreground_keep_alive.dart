import 'dart:io';
import 'dart:async';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../../domain/scan/scan_state.dart';

const _workPortName = 'antigravity.active_phone_work';
ReceivePort? _workPort;

void _registerWorkPort() {
  if (_workPort != null) return;
  final port = ReceivePort();
  IsolateNameServer.removePortNameMapping(_workPortName);
  IsolateNameServer.registerPortWithName(port.sendPort, _workPortName);
  port.listen((message) {
    if (message is SendPort) message.send(foregroundServiceCoordinator.hasWork);
  });
  _workPort = port;
}

@pragma('vm:entry-point')
void backgroundWorkEntryPoint() =>
    FlutterForegroundTask.setTaskHandler(_WorkGuard());

/// A service restarted by Android must not show stale progress after the app's
/// process was killed. Only the retained main engine owns the actual queue.
class _WorkGuard extends TaskHandler {
  Future<void> _check() async {
    final owner = IsolateNameServer.lookupPortByName(_workPortName);
    var active = false;
    if (owner != null) {
      final reply = ReceivePort();
      try {
        owner.send(reply.sendPort);
        active =
            await reply.first.timeout(
              const Duration(seconds: 10),
              onTimeout: () => false,
            ) ==
            true;
      } finally {
        reply.close();
      }
    }
    if (!active) await FlutterForegroundTask.stopService();
  }

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) => _check();
  @override
  void onRepeatEvent(DateTime timestamp) => unawaited(_check());
  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}
  @override
  void onNotificationPressed() => FlutterForegroundTask.launchApp();
}

abstract interface class ForegroundBackend {
  Future<bool> get running;
  Future<void> start(String title, String text);
  Future<void> update(String title, String text);
  Future<void> stop();
}

class AndroidForegroundBackend implements ForegroundBackend {
  var _initialised = false;
  void _init() {
    if (_initialised) return;
    _registerWorkPort();
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'antigravity_scan',
        channelName: 'Background work',
        channelDescription: 'Scan and Studio progress while the screen is off.',
        channelImportance: NotificationChannelImportance.DEFAULT,
        priority: NotificationPriority.DEFAULT,
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.repeat(15000),
        allowWakeLock: true,
        allowWifiLock: true,
        stopWithTask: false,
        // Work lives in the retained engine. Do not restart a notification
        // alone in a fresh process without restoring the phone's job queue.
        allowAutoRestart: false,
      ),
    );
    _initialised = true;
  }

  void _check(ServiceRequestResult result) {
    if (result case ServiceRequestFailure(:final error)) throw error;
  }

  @override
  Future<bool> get running async =>
      Platform.isAndroid && await FlutterForegroundTask.isRunningService;
  @override
  Future<void> start(String title, String text) async {
    if (!Platform.isAndroid) return;
    _init();
    _check(
      await FlutterForegroundTask.startService(
        serviceId: 4711,
        serviceTypes: [ForegroundServiceTypes.dataSync],
        notificationTitle: title,
        notificationText: text,
        callback: backgroundWorkEntryPoint,
      ),
    );
  }

  @override
  Future<void> update(String title, String text) async {
    _check(
      await FlutterForegroundTask.updateService(
        notificationTitle: title,
        notificationText: text,
      ),
    );
  }

  @override
  Future<void> stop() async =>
      _check(await FlutterForegroundTask.stopService());
}

abstract interface class NativeWakeLock {
  Future<void> acquire();
  Future<void> release();
}

class AndroidNativeWakeLock implements NativeWakeLock {
  const AndroidNativeWakeLock();
  static const _channel = MethodChannel('antigravity/wakelock');

  @override
  Future<void> acquire() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('acquire');
    } on Object {
      // Non-fatal if platform channel is unavailable or in tests.
    }
  }

  @override
  Future<void> release() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('release');
    } on Object {
      // Non-fatal if platform channel is unavailable or in tests.
    }
  }
}

class NoopNativeWakeLock implements NativeWakeLock {
  const NoopNativeWakeLock();
  @override
  Future<void> acquire() async {}
  @override
  Future<void> release() async {}
}

/// Serialize Scan/Studio leases: a finishing scan must not stop Studio's service.
class ForegroundServiceCoordinator {
  ForegroundServiceCoordinator(
    this.backend, {
    this.wakeLock = const AndroidNativeWakeLock(),
  });
  final ForegroundBackend backend;
  final NativeWakeLock wakeLock;
  final error = ValueNotifier<Object?>(null);
  final _leases = <String, ({String title, String text, bool fallbackOnly})>{};
  String? _lastRenderedTitle;
  String? _lastRenderedText;
  Future<void> _pending = Future.value();
  bool get hasWork => _leases.isNotEmpty;
  Future<void> _enqueue(bool Function() change, {bool retryOnError = false}) {
    return _pending = _pending.then((_) async {
      final wasEmpty = _leases.isEmpty;
      final changed = change();
      if (!changed && !(retryOnError && error.value != null)) {
        return;
      }
      try {
        final running = await backend.running;
        if (_leases.isEmpty) {
          if (!wasEmpty) {
            await wakeLock.release();
          }
          _lastRenderedTitle = null;
          _lastRenderedText = null;
          if (running) await backend.stop();
        } else {
          if (wasEmpty) {
            await wakeLock.acquire();
          }
          final primary = _leases.values
              .where((lease) => !lease.fallbackOnly)
              .toList();
          final visible = primary.isNotEmpty
              ? primary
              : _leases.values.toList();
          final title = visible.length == 1
              ? visible.first.title
              : 'Your Gallery';
          final text = visible.map((lease) => lease.text).join(' • ');
          if (running) {
            if (title != _lastRenderedTitle ||
                text != _lastRenderedText ||
                (retryOnError && error.value != null)) {
              await backend.update(title, text);
              _lastRenderedTitle = title;
              _lastRenderedText = text;
            }
          } else {
            await backend.start(title, text);
            _lastRenderedTitle = title;
            _lastRenderedText = text;
          }
        }
        error.value = null;
      } on Object catch (failure) {
        // Keep foreground work available, expose the restriction, retry later.
        error.value = failure;
      }
    });
  }

  Future<void> acquire(
    String key,
    String title,
    String text, {
    bool fallbackOnly = false,
  }) => _enqueue(() {
    final next = (title: title, text: text, fallbackOnly: fallbackOnly);
    if (_leases[key] == next) return false;
    _leases[key] = next;
    return true;
  }, retryOnError: true);

  Future<void> update(String key, String text) => _enqueue(() {
    final lease = _leases[key];
    if (lease == null) return false;
    if (lease.text == text) return false;
    _leases[key] = (
      title: lease.title,
      text: text,
      fallbackOnly: lease.fallbackOnly,
    );
    return true;
  }, retryOnError: true);

  Future<void> release(String key) =>
      _enqueue(() => _leases.remove(key) != null);
}

final foregroundServiceCoordinator = ForegroundServiceCoordinator(
  AndroidForegroundBackend(),
);

/// Work stays in the retained app isolate, with wake/Wi-Fi locks and progress.
class ForegroundServiceKeepAlive implements ScanKeepAlive {
  const ForegroundServiceKeepAlive({
    required this.channelName,
    required this.channelDescription,
    this.coordinator,
    this.fallbackOnly = false,
  });
  final String channelName, channelDescription;
  final ForegroundServiceCoordinator? coordinator;

  /// When true, this lease keeps the foreground service alive across task
  /// transitions without adding duplicate text while another task owns the
  /// notification.
  final bool fallbackOnly;
  ForegroundServiceCoordinator get _service =>
      coordinator ?? foregroundServiceCoordinator;
  @override
  Future<void> start({required String title, required String text}) =>
      _service.acquire(channelName, title, text, fallbackOnly: fallbackOnly);
  @override
  Future<void> update(String text) => _service.update(channelName, text);
  @override
  Future<void> stop() => _service.release(channelName);
}
