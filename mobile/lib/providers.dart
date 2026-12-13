import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'data/api/api_exception.dart';
import 'data/api/dtos/system.dart';
import 'data/api/mobile_api.dart';
import 'data/db/app_database.dart';
import 'data/platform/platform_services.dart';
import 'data/repositories/session_store.dart';
import 'data/secrets/secret_store.dart';
import 'data/platform/lan_network.dart';
import 'data/api/connection_recovery.dart';

// ---- storage ----------------------------------------------------------------------

/// The opened (encrypted) database. Overridden in main.dart and in tests.
final databaseProvider = Provider<AppDatabase>(
  (ref) => throw UnimplementedError('databaseProvider must be overridden'),
);

final secretStoreProvider = Provider<SecretStore>(
  (ref) => const FlutterSecretStore(FlutterSecureStorage()),
);

final sessionStoreProvider = Provider<SessionStore>(
  (ref) =>
      SessionStore(ref.watch(databaseProvider), ref.watch(secretStoreProvider)),
);

final knownEndpointsStoreProvider = Provider<KnownEndpointsStore>(
  (ref) => KnownEndpointsStore(ref.watch(databaseProvider)),
);

// ---- session (which PC we are paired with) ------------------------------------------

/// The session loaded at start-up (main.dart overrides this).
final initialSessionProvider = Provider<ServerSession?>((ref) => null);

class SessionNotifier extends Notifier<ServerSession?> {
  @override
  ServerSession? build() => ref.read(initialSessionProvider);

  Future<void> pair(ServerSession session) async {
    await ref.read(sessionStoreProvider).save(session);
    unawaited(ref.read(knownEndpointsStoreProvider).remember(session));
    state = session;
  }

  Future<bool> relocate(ServerSession expected, ServerSession verified) async {
    if (!identical(state, expected) ||
        expected.serverId != verified.serverId ||
        expected.token != verified.token ||
        expected.fingerprint != verified.fingerprint) {
      return false;
    }
    await ref.read(sessionStoreProvider).move(verified);
    if (!identical(state, expected)) return false;
    unawaited(ref.read(knownEndpointsStoreProvider).remember(verified));
    state = verified;
    return true;
  }

  /// Forget the PC. Library data on the phone is untouched.
  Future<void> forget() async {
    final current = state;
    if (current != null) {
      await ref.read(sessionStoreProvider).clear(current.serverId);
      unawaited(ref.read(knownEndpointsStoreProvider).clear(current.serverId));
    }
    state = null;
  }
}

final sessionProvider = NotifierProvider<SessionNotifier, ServerSession?>(
  SessionNotifier.new,
);

// ---- network ------------------------------------------------------------------------

final pairingApiProvider = Provider<PairingApi>(
  (ref) => const HttpPairingApi(),
);

final endpointVerifierProvider =
    Provider<Future<VerifiedEndpoint> Function(ServerSession, LanEndpoint)>(
      (ref) =>
          (session, endpoint) => verifyEndpoint(session, endpoint),
    );

/// Non-destructive signal to wake [serverStatusProvider] immediately (e.g. on app
/// resume or LAN change) without invalidating the provider or flashing "Checking/Offline".
class ServerStatusTrigger {
  final _controller = StreamController<void>.broadcast();

  Stream<void> get stream => _controller.stream;

  void trigger() {
    if (!_controller.isClosed) _controller.add(null);
  }

  void dispose() => _controller.close();
}

final serverStatusTriggerProvider = Provider<ServerStatusTrigger>((ref) {
  final trigger = ServerStatusTrigger();
  ref.onDispose(trigger.dispose);
  return trigger;
});

/// Single-flight endpoint recovery shared between mid-request [HttpMobileApi]
/// retries and [serverStatusProvider] so concurrent drops run only one probe.
class ConnectionRecoveryCoordinator {
  ConnectionRecoveryCoordinator(this._ref);

  final Ref _ref;
  Future<VerifiedEndpoint?>? _inFlight;
  DateTime? _lastFailedAt;
  static const _failureCooldown = Duration(seconds: 2);

  Future<VerifiedEndpoint?> recoverEndpointNow({
    bool skipSavedHost = false,
    bool ignoreCooldown = false,
    bool notifyStatus = true,
  }) async {
    final existing = _inFlight;
    if (existing != null) return existing;
    if (!ignoreCooldown &&
        _lastFailedAt != null &&
        DateTime.now().difference(_lastFailedAt!) < _failureCooldown) {
      return null;
    }
    final saved = _ref.read(sessionProvider);
    final network = _ref.read(lanNetworkProvider);
    if (saved == null || !network.supported) return null;

    final future = () async {
      final known = await _ref
          .read(knownEndpointsStoreProvider)
          .load(saved.serverId);
      final recovered = await recoverEndpoint(
        saved,
        network,
        knownEndpoints: known,
        skipSavedHost: skipSavedHost,
      );
      if (recovered == null) {
        _lastFailedAt = DateTime.now();
        return null;
      }
      _lastFailedAt = null;
      if (recovered.session.host != saved.host ||
          recovered.session.port != saved.port) {
        await _ref
            .read(sessionProvider.notifier)
            .relocate(saved, recovered.session);
      } else {
        final api = _ref.read(mobileApiProvider);
        if (api is HttpMobileApi) api.resetTransport();
        unawaited(
          _ref.read(knownEndpointsStoreProvider).remember(recovered.session),
        );
      }
      if (notifyStatus) {
        _ref.read(serverStatusTriggerProvider).trigger();
      }
      return recovered;
    }();
    _inFlight = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlight, future)) _inFlight = null;
    }
  }

  Future<bool> recover() async {
    try {
      return (await recoverEndpointNow()) != null;
    } on ApiException {
      return false;
    } on Object {
      return false;
    }
  }
}

final connectionRecoveryProvider = Provider<ConnectionRecoveryCoordinator>(
  (ref) => ConnectionRecoveryCoordinator(ref),
);

/// The authenticated, certificate-pinned client for the paired PC (null when not paired).
final mobileApiProvider = Provider<MobileApi?>((ref) {
  final identity = ref.watch(
    sessionProvider.select(
      (s) => s == null ? null : (s.serverId, s.fingerprint, s.token),
    ),
  );
  if (identity == null) return null;
  final client = HttpMobileApi(
    ref.read(sessionProvider)!,
    onRecoverConnection: () => ref.read(connectionRecoveryProvider).recover(),
  );
  ref.listen(sessionProvider, (_, next) {
    if (next != null &&
        (next.serverId, next.fingerprint, next.token) == identity) {
      client.relocate(next);
    }
  });
  ref.onDispose(client.close);
  return client;
});

final lanSignatureProvider = StreamProvider.autoDispose<String>((ref) {
  final network = ref.watch(lanNetworkProvider);
  if (!network.supported) return Stream.value('');
  final events = StreamController<String>();
  var closed = false;
  Timer? timer;
  Future<void> poll() async {
    try {
      final interfaces = await network.interfaces();
      if (!closed) {
        events.add(
          (interfaces.map((i) => '${i.name}:${i.address}/${i.prefix}').toList()
                ..sort())
              .join(','),
        );
      }
    } on Object {
      /* Retain the last known signature. */
    }
    if (!closed) timer = Timer(const Duration(seconds: 5), poll);
  }

  poll();
  ref.onDispose(() {
    closed = true;
    timer?.cancel();
    events.close();
  });
  return events.stream.distinct();
});

// ---- OS services ----------------------------------------------------------------------

final permissionsServiceProvider = Provider<PermissionsService>(
  (ref) => const OsPermissionsService(),
);
final photoPickerProvider = Provider<PhotoPicker>(
  (ref) => GalleryPhotoPicker(),
);
final deviceNameProvider = FutureProvider<String>((ref) => readDeviceName());

// ---- server status (Home chip) --------------------------------------------------------

sealed class ServerStatus {
  const ServerStatus();
}

class ServerChecking extends ServerStatus {
  const ServerChecking();
}

class ServerReady extends ServerStatus {
  const ServerReady(this.capabilities);
  final Capabilities capabilities;
}

class ServerBusy extends ServerStatus {
  const ServerBusy(this.capabilities);
  final Capabilities capabilities;
  BusyInfo get busy => capabilities.busy!;
}

class ServerOffline extends ServerStatus {
  const ServerOffline(this.error);
  final ApiException error;
}

/// The PC no longer accepts our token (it was revoked on the PC).
class ServerRevoked extends ServerStatus {
  const ServerRevoked();
}

const statusPollInterval = Duration(seconds: 15);
const _offlinePollIntervals = [
  Duration(seconds: 3),
  Duration(seconds: 5),
  Duration(seconds: 8),
];

Future<ServerStatus> checkServer(
  MobileApi api, {
  Capabilities? lastKnown,
}) async {
  try {
    final caps = await api.capabilities();
    return caps.isBusy ? ServerBusy(caps) : ServerReady(caps);
  } on ApiException catch (e) {
    if (e.isUnauthorized) return const ServerRevoked();
    if (lastKnown != null && e.isOffline) {
      try {
        final health = await api.health();
        if (health.serverId == lastKnown.serverId) {
          return lastKnown.isBusy
              ? ServerBusy(lastKnown)
              : ServerReady(lastKnown);
        }
      } on Object {
        /* Health also failed; genuinely offline */
      }
    }
    return ServerOffline(e);
  }
}

/// Keeps the paired PC status warm across navigation. Trigger via
/// [serverStatusTriggerProvider] to check immediately without flashing Offline.
final serverStatusProvider = StreamProvider<ServerStatus>((ref) {
  final api = ref.watch(mobileApiProvider);
  final trigger = ref.watch(serverStatusTriggerProvider);
  final controller = StreamController<ServerStatus>();
  Timer? timer;
  StreamSubscription<void>? triggerSub;
  var closed = false;
  var polling = false;
  var rerunRequested = false;
  var offlineStreak = 0;
  String? rememberedEndpoint;
  Capabilities? lastKnown;

  Future<void> poll({bool ignoreRecoveryCooldown = false}) async {
    if (api == null || closed) return;
    if (polling) {
      rerunRequested = true;
      return;
    }
    polling = true;
    timer?.cancel();
    try {
      var status = await checkServer(api, lastKnown: lastKnown);
      // A single dropped keep-alive socket heals in milliseconds on a fresh
      // transport without touching discovery or flashing Offline in the UI.
      if (!closed &&
          status is ServerOffline &&
          lastKnown != null &&
          api is HttpMobileApi) {
        api.resetTransport();
        status = await checkServer(api, lastKnown: lastKnown);
      }
      if (status is ServerReady) lastKnown = status.capabilities;
      if (status is ServerBusy) lastKnown = status.capabilities;
      if (closed) return;
      final saved = ref.read(sessionProvider);
      if (!closed && status is ServerOffline && saved != null) {
        try {
          final recovered = await ref
              .read(connectionRecoveryProvider)
              .recoverEndpointNow(
                skipSavedHost: true,
                ignoreCooldown: ignoreRecoveryCooldown,
                notifyStatus: false,
              );
          if (!closed && recovered != null) {
            lastKnown = recovered.capabilities;
            status = recovered.capabilities.isBusy
                ? ServerBusy(recovered.capabilities)
                : ServerReady(recovered.capabilities);
          }
        } on ApiException catch (error) {
          if (error.isUnauthorized) status = const ServerRevoked();
        } on Object {
          /* Keep the original connection error. */
        }
      }
      if (closed) return;
      if (status is ServerReady || status is ServerBusy) {
        offlineStreak = 0;
        final current = ref.read(sessionProvider);
        if (current != null) {
          final label = '${current.host}:${current.port}';
          if (rememberedEndpoint != label) {
            rememberedEndpoint = label;
            unawaited(ref.read(knownEndpointsStoreProvider).remember(current));
          }
        }
      } else if (status is ServerOffline) {
        offlineStreak++;
      }
      controller.add(status);
    } finally {
      polling = false;
      if (!closed) {
        if (rerunRequested) {
          rerunRequested = false;
          unawaited(poll(ignoreRecoveryCooldown: true));
        } else {
          final delay = offlineStreak > 0
              ? _offlinePollIntervals[
                    (offlineStreak - 1).clamp(
                      0,
                      _offlinePollIntervals.length - 1,
                    )
                  ]
              : statusPollInterval;
          timer = Timer(delay, () => unawaited(poll()));
        }
      }
    }
  }

  triggerSub = trigger.stream.listen((_) {
    offlineStreak = 0;
    unawaited(poll(ignoreRecoveryCooldown: true));
  });

  controller.add(const ServerChecking());
  unawaited(poll(ignoreRecoveryCooldown: true));
  ref.onDispose(() {
    closed = true;
    timer?.cancel();
    triggerSub?.cancel();
    controller.close();
  });
  return controller.stream;
});

// ---- library stats (Home tiles) ----------------------------------------------------------

final libraryStatsProvider = StreamProvider.autoDispose<LibraryStats>(
  (ref) => ref.watch(databaseProvider).watchLibraryStats(),
);
