import 'dart:async';
import 'dart:io';

import 'package:antigravity_mobile/data/api/api_exception.dart';
import 'package:antigravity_mobile/data/api/connection_recovery.dart';
import 'package:antigravity_mobile/data/api/dtos/system.dart';
import 'package:antigravity_mobile/data/api/mobile_api.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/platform/lan_network.dart';
import 'package:antigravity_mobile/providers.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

class _StubLanNetwork implements LanNetwork {
  _StubLanNetwork({
    this.ifaces = const [],
    this.discovered = const [],
  });

  final List<LanInterface> ifaces;
  final List<LanEndpoint> discovered;
  int discoverCalls = 0;

  @override
  bool get supported => true;

  @override
  Future<List<LanInterface>> interfaces() async => ifaces;

  @override
  Future<List<LanEndpoint>> discover({String? serverId}) async {
    discoverCalls++;
    return discovered;
  }
}

class _DelayedApi extends FakeMobileApi {
  _DelayedApi({
    required this.onHealth,
    required this.caps,
  });

  final Future<Health> Function() onHealth;
  final Capabilities caps;

  @override
  Future<Health> health() => onHealth();

  @override
  Future<Capabilities> capabilities() async => caps;
}

void main() {
  final saved = testSession;
  final caps = FakeMobileApi().capabilities_;
  final matchingHealth = Health(
    apiVersion: '1',
    serverId: saved.serverId,
    name: saved.name,
  );

  test('LanInterface.gateway computes subnet .1 gateway and skips when already .1', () {
    expect(const LanInterface('wlan0', '192.168.137.45', 24).gateway, '192.168.137.1');
    expect(const LanInterface('swlan0', '10.183.49.1', 24).gateway, isNull);
    expect(const LanInterface('wlan0', '10.0.5.12', 16).gateway, '10.0.0.1');
  });

  test('KnownEndpointsStore remembers unique endpoints most-recent-first capped at 6', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = KnownEndpointsStore(db);

    for (var i = 1; i <= 8; i++) {
      await store.remember(saved.copyWith(host: '192.168.1.$i', port: 8443));
    }
    // Re-remember an older IP: moves to front without duplicating.
    await store.remember(saved.copyWith(host: '192.168.1.4', port: 8443));

    final loaded = await store.load(saved.serverId);
    expect(loaded.map((e) => e.host).toList(), [
      '192.168.1.4',
      '192.168.1.8',
      '192.168.1.7',
      '192.168.1.6',
      '192.168.1.5',
      '192.168.1.3',
    ]);

    await store.clear(saved.serverId);
    expect(await store.load(saved.serverId), isEmpty);
  });

  test('recoverEndpoint returns immediately on first verified remembered IP without waiting for hung candidates or discovery', () async {
    final network = _StubLanNetwork(
      ifaces: const [LanInterface('wlan0', '192.168.1.99', 24)],
      discovered: const [LanEndpoint('192.168.1.250', 8443)],
    );
    final hung = Completer<Health>();

    final verified = await recoverEndpoint(
      saved.copyWith(host: '192.168.1.10'),
      network,
      skipSavedHost: true,
      knownEndpoints: const [
        LanEndpoint('192.168.1.55', 8443), // dead / hangs
        LanEndpoint('192.168.1.22', 8443), // live!
      ],
      factory: (session) {
        if (session.host == '192.168.1.22') {
          return _DelayedApi(onHealth: () async => matchingHealth, caps: caps);
        }
        return _DelayedApi(onHealth: () => hung.future, caps: caps);
      },
    ).timeout(const Duration(milliseconds: 500));

    expect(verified, isNotNull);
    expect(verified!.session.host, '192.168.1.22');
    // Found in Stage 1 via remembered endpoints: Stage 2 UDP/mDNS discovery was skipped.
    expect(network.discoverCalls, 0);
  });

  test('recoverEndpoint falls back to Stage 2 discovery when remembered/gateway/USB probes fail', () async {
    final network = _StubLanNetwork(
      ifaces: const [LanInterface('wlan0', '192.168.1.99', 24)],
      discovered: const [LanEndpoint('192.168.1.77', 8443)],
    );

    final verified = await recoverEndpoint(
      saved.copyWith(host: '192.168.1.10'),
      network,
      skipSavedHost: true,
      knownEndpoints: const [LanEndpoint('192.168.1.55', 8443)],
      factory: (session) {
        if (session.host == '192.168.1.77') {
          return _DelayedApi(onHealth: () async => matchingHealth, caps: caps);
        }
        return _DelayedApi(
          onHealth: () async => throw ApiException.network('unreachable'),
          caps: caps,
        );
      },
    );

    expect(verified, isNotNull);
    expect(verified!.session.host, '192.168.1.77');
    expect(network.discoverCalls, 1);
  });

  test('isStaleConnectionError matches dropped keep-alive sockets and excludes cert/cancel errors', () {
    DioException dioErr(DioExceptionType type, Object? error) => DioException(
      requestOptions: RequestOptions(path: '/v1/capabilities'),
      type: type,
      error: error,
    );

    expect(
      isStaleConnectionError(
        dioErr(
          DioExceptionType.connectionError,
          const SocketException('Connection reset by peer'),
        ),
      ),
      isTrue,
    );
    expect(
      isStaleConnectionError(
        dioErr(
          DioExceptionType.unknown,
          const HttpException('Connection closed before full header was received'),
        ),
      ),
      isTrue,
    );
    expect(
      isStaleConnectionError(
        dioErr(
          DioExceptionType.unknown,
          const TlsException('Connection closed'),
        ),
      ),
      isTrue,
    );
    expect(
      isStaleConnectionError(
        dioErr(DioExceptionType.badCertificate, const HandshakeException('bad cert')),
      ),
      isFalse,
    );
    expect(
      isStaleConnectionError(
        dioErr(DioExceptionType.cancel, null),
      ),
      isFalse,
    );
  });

  test('serverStatusTrigger wakes status polling without flashing ServerChecking', () async {
    final env = TestEnv(session: saved);
    final container = ProviderContainer(overrides: env.overrides);
    final seen = <ServerStatus>[];
    final readyCount = Completer<void>();
    var readyHits = 0;

    final sub = container.listen<AsyncValue<ServerStatus>>(
      serverStatusProvider,
      (_, next) {
        final v = next.value;
        if (v != null) {
          seen.add(v);
          if (v is ServerReady) {
            readyHits++;
            if (readyHits >= 2 && !readyCount.isCompleted) {
              readyCount.complete();
            }
          }
        }
      },
      fireImmediately: true,
    );

    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(seen.whereType<ServerReady>(), hasLength(1));

    // Triggering a refresh must NOT flash ServerChecking again.
    container.read(serverStatusTriggerProvider).trigger();
    await readyCount.future.timeout(const Duration(seconds: 2));

    expect(seen.whereType<ServerChecking>(), hasLength(1));
    expect(seen.whereType<ServerReady>().length, greaterThanOrEqualTo(2));

    sub.close();
    container.dispose();
    await env.db.close();
  });
}
