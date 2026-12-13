import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/lan_host.dart';

class LanInterface {
  const LanInterface(this.name, this.address, this.prefix);
  final String name, address;
  final int prefix;
  static int? _v4(String host) {
    final ip = InternetAddress.tryParse(host);
    if (ip == null || ip.type != InternetAddressType.IPv4) return null;
    return ip.rawAddress.fold<int>(0, (value, byte) => (value << 8) | byte);
  }

  bool contains(String host) {
    final local = _v4(address), remote = _v4(host);
    if (local == null || remote == null || prefix < 1 || prefix > 32) {
      return false;
    }
    return local >> (32 - prefix) == remote >> (32 - prefix);
  }

  String? get broadcast {
    final value = _v4(address);
    if (value == null || prefix < 1 || prefix > 30) return null;
    final broadcast = value | ((1 << (32 - prefix)) - 1);
    return [24, 16, 8, 0].map((shift) => (broadcast >> shift) & 255).join('.');
  }

  /// Conventional subnet gateway / hotspot host (`.1` in the subnet, e.g.
  /// `192.168.137.1` when the phone is connected to a Windows Mobile Hotspot).
  String? get gateway {
    final value = _v4(address);
    if (value == null || prefix < 1 || prefix > 30) return null;
    final hostMask = (1 << (32 - prefix)) - 1;
    final gw = (value & ~hostMask) | 1;
    if (gw == value) return null;
    return [24, 16, 8, 0].map((shift) => (gw >> shift) & 255).join('.');
  }
}

class LanEndpoint {
  const LanEndpoint(this.host, this.port, {this.serverId, this.name});
  final String host;
  final int port;
  final String? serverId, name;
  String get label => '$host:$port';
}

abstract interface class LanNetwork {
  bool get supported;
  Future<List<LanInterface>> interfaces();
  Future<List<LanEndpoint>> discover({String? serverId});
}

List<LanInterface>? _cachedInterfaces;
DateTime? _cachedInterfacesAt;
const _interfaceCacheTtl = Duration(milliseconds: 2500);

/// Clears the short-lived LAN interface cache (called on network change or app resume).
void invalidateLanInterfaceCache() {
  _cachedInterfaces = null;
  _cachedInterfacesAt = null;
}

class SystemLanNetwork implements LanNetwork {
  static const _channel = MethodChannel('antigravity/network');

  @override
  bool get supported => Platform.isAndroid;

  @override
  Future<List<LanInterface>> interfaces({bool forceRefresh = false}) async {
    if (!supported) return const [];
    final now = DateTime.now();
    final cached = _cachedInterfaces;
    final cachedAt = _cachedInterfacesAt;
    if (!forceRefresh &&
        cached != null &&
        cachedAt != null &&
        now.difference(cachedAt) < _interfaceCacheTtl) {
      return cached;
    }
    final rows =
        await _channel.invokeListMethod<dynamic>('interfaces') ?? const [];
    final parsed = [
      for (final row in rows)
        if (row is Map &&
            row['name'] is String &&
            row['address'] is String &&
            row['prefix'] is int)
          LanInterface(
            row['name'] as String,
            row['address'] as String,
            row['prefix'] as int,
          ),
    ];
    _cachedInterfaces = parsed;
    _cachedInterfacesAt = now;
    return parsed;
  }

  Future<void> _acquireMulticastLock() async {
    if (!supported) return;
    try {
      await _channel.invokeMethod<dynamic>('acquireMulticastLock');
    } on Object {
      /* Non-fatal if multicast lock is unavailable. */
    }
  }

  Future<void> _releaseMulticastLock() async {
    if (!supported) return;
    try {
      await _channel.invokeMethod<dynamic>('releaseMulticastLock');
    } on Object {
      /* Non-fatal */
    }
  }

  Future<List<LanEndpoint>> _discoverMdns({
    String? serverId,
    Duration timeout = const Duration(milliseconds: 1600),
  }) async {
    if (!supported) return const [];
    try {
      final rows =
          await _channel.invokeListMethod<dynamic>('discoverMdns', {
            'timeoutMs': timeout.inMilliseconds,
            'serverId': ?serverId,
          }) ??
          const [];
      final out = <LanEndpoint>[];
      for (final row in rows) {
        if (row is! Map) continue;
        final host = row['host'];
        final port = row['port'];
        if (host is! String ||
            port is! int ||
            port < 1 ||
            port > 65535 ||
            !isLanHost(host)) {
          continue;
        }
        final foundServerId = row['serverId'] is String
            ? row['serverId'] as String
            : null;
        if (serverId != null &&
            foundServerId != null &&
            foundServerId != serverId) {
          continue;
        }
        out.add(
          LanEndpoint(
            host,
            port,
            serverId: foundServerId,
            name: row['name'] is String ? row['name'] as String : null,
          ),
        );
      }
      return out;
    } on Object {
      return const [];
    }
  }

  @override
  Future<List<LanEndpoint>> discover({String? serverId}) async {
    final ifaces = await interfaces(forceRefresh: true);
    await _acquireMulticastLock();
    try {
      final batches = await Future.wait<List<LanEndpoint>>([
        discoverLan(ifaces, serverId: serverId),
        _discoverMdns(serverId: serverId),
      ]);
      final merged = <String, LanEndpoint>{};
      for (final batch in batches) {
        for (final endpoint in batch) {
          merged.putIfAbsent(endpoint.label, () => endpoint);
        }
      }
      return merged.values.toList();
    } finally {
      await _releaseMulticastLock();
    }
  }
}

String? lanSourceAddress(String host, List<LanInterface> interfaces) {
  final matches = interfaces.where((i) => i.contains(host)).toList()
    ..sort((a, b) => b.prefix.compareTo(a.prefix));
  return matches.firstOrNull?.address;
}

/// Binding to the hotspot's local interface avoids sending LAN sockets down the
/// phone's cellular default route. Falls back to normal OS routing if binding
/// fails (e.g. right after a Wi-Fi roam). TLS identity checks still happen afterwards.
Future<ConnectionTask<Socket>> startLanConnection(String host, int port) async {
  String? source;
  if (Platform.isAndroid &&
      InternetAddress.tryParse(host)?.isLoopback != true) {
    try {
      source = lanSourceAddress(host, await SystemLanNetwork().interfaces());
    } on Object {
      /* Normal OS routing remains available if interface inspection fails. */
    }
  }
  if (source == null) {
    return Socket.startConnect(host, port);
  }
  try {
    return await Socket.startConnect(host, port, sourceAddress: source);
  } on SocketException {
    invalidateLanInterfaceCache();
    return Socket.startConnect(host, port);
  }
}

/// UDP only locates candidates. Every candidate must pass the saved TLS pin and
/// server-id check before a saved token or any user media is sent.
Future<List<LanEndpoint>> discoverLan(
  List<LanInterface> interfaces, {
  String? serverId,
  int port = 8445,
  Duration duration = const Duration(milliseconds: 1600),
  List<String>? targets,
  List<String> extraTargets = const [],
}) async {
  final random = Random.secure();
  final nonce = List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
  final request = utf8.encode(
    jsonEncode({'service': 'antigravity-mobile', 'version': 1, 'nonce': nonce}),
  );
  final results = <String, LanEndpoint>{};
  final bindings = interfaces.isEmpty
      ? <LanInterface?>[null]
      : interfaces.take(4).toList();
  final done = Completer<void>();
  Timer? earlyFinish;
  final totalTimer = Timer(duration, () {
    if (!done.isCompleted) done.complete();
  });

  void scheduleEarlyFinish() {
    if (serverId == null || earlyFinish != null || done.isCompleted) return;
    earlyFinish = Timer(const Duration(milliseconds: 150), () {
      if (!done.isCompleted) done.complete();
    });
  }

  try {
    await Future.wait(
      bindings.map((interface) async {
        RawDatagramSocket? socket;
        StreamSubscription<RawSocketEvent>? events;
        try {
          socket = await RawDatagramSocket.bind(
            interface?.address ?? InternetAddress.anyIPv4,
            0,
          );
          socket.broadcastEnabled = true;
          final active = socket;
          events = socket.listen((event) {
            if (event != RawSocketEvent.read) return;
            Datagram? packet;
            while ((packet = active.receive()) != null) {
              final data = packet!;
              if (data.data.length > 2048 ||
                  !isLanHost(data.address.address) ||
                  results.length >= 16) {
                continue;
              }
              try {
                final value = jsonDecode(utf8.decode(data.data));
                if (value is! Map ||
                    value['service'] != 'antigravity-mobile' ||
                    value['version'] != 1 ||
                    value['nonce'] != nonce ||
                    value['port'] is! int ||
                    value['port'] < 1 ||
                    value['port'] > 65535 ||
                    value['server_id'] is! String ||
                    (serverId != null && value['server_id'] != serverId)) {
                  continue;
                }
                final endpoint = LanEndpoint(
                  data.address.address,
                  value['port'] as int,
                  serverId: value['server_id'] as String,
                  name: value['name'] is String ? value['name'] as String : null,
                );
                results[endpoint.label] = endpoint;
                if (serverId != null && endpoint.serverId == serverId) {
                  scheduleEarlyFinish();
                }
              } on Object {
                /* Ignore unrelated or malformed LAN packets. */
              }
            }
            // dart:io reports a failed send() (errno 101 while Wi-Fi is down) asynchronously
            // on this stream; without a handler it escapes as an unhandled exception.
          }, onError: (Object _) {});

          final hosts =
              targets ??
              {
                interface?.broadcast,
                interface?.gateway,
                '255.255.255.255',
                ...extraTargets,
              }.whereType<String>().toList();

          void sendBurst() {
            for (final host in hosts) {
              try {
                active.send(request, InternetAddress(host), port);
              } on SocketException {
                /* Try the other interfaces. */
              }
            }
          }

          sendBurst();
          // Send a second UDP burst 350ms later if no target match arrived yet,
          // recovering cleanly from single-packet Wi-Fi drops.
          final secondBurstDelay = duration > const Duration(milliseconds: 450)
              ? const Duration(milliseconds: 350)
              : null;
          if (secondBurstDelay != null) {
            await Future.any<void>([
              done.future,
              Future<void>.delayed(secondBurstDelay),
            ]);
            if (!done.isCompleted) {
              sendBurst();
            }
          }
          await done.future;
        } on SocketException {
          /* A removed interface must not fail other routes. */
        } finally {
          await events?.cancel();
          socket?.close();
        }
      }),
    );
  } finally {
    totalTimer.cancel();
    earlyFinish?.cancel();
  }
  return results.values.toList();
}

final lanNetworkProvider = Provider<LanNetwork>((ref) => SystemLanNetwork());
