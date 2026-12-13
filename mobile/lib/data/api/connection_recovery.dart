import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Variable;

import '../db/app_database.dart';
import '../platform/lan_network.dart';
import 'api_exception.dart';
import 'dtos/system.dart';
import 'lan_host.dart';
import 'mobile_api.dart';

typedef ApiFactory = MobileApi Function(ServerSession session);

class VerifiedEndpoint {
  const VerifiedEndpoint(this.session, this.capabilities);
  final ServerSession session;
  final Capabilities capabilities;
}

/// Remembers up to [_maxEndpoints] previously verified `host:port` endpoints per
/// paired PC in `settings` (no Drift schema bump) so switching between home Wi-Fi,
/// mobile hotspot, or USB `adb reverse` reconnects in milliseconds without scanning.
class KnownEndpointsStore {
  KnownEndpointsStore(this._db);

  final AppDatabase _db;
  static const _maxEndpoints = 6;

  static String settingKey(String serverId) => 'pc.known_endpoints.$serverId';

  Future<List<LanEndpoint>> load(String serverId) async {
    try {
      final row = await _db
          .customSelect(
            'SELECT value FROM settings WHERE key = ?',
            variables: [Variable.withString(settingKey(serverId))],
            readsFrom: {_db.settings},
          )
          .getSingleOrNull();
      final raw = row?.read<String>('value');
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final out = <LanEndpoint>[];
      final seen = <String>{};
      for (final item in decoded) {
        if (item is! Map) continue;
        final host = item['host'];
        final port = item['port'];
        if (host is! String ||
            port is! int ||
            port < 1 ||
            port > 65535 ||
            !isLanHost(host)) {
          continue;
        }
        final ep = LanEndpoint(host, port, serverId: serverId);
        if (seen.add(ep.label)) out.add(ep);
      }
      return out;
    } on Object {
      return const [];
    }
  }

  Future<void> remember(ServerSession session) async {
    if (!isLanHost(session.host) || session.port < 1 || session.port > 65535) {
      return;
    }
    try {
      final existing = await load(session.serverId);
      final current = LanEndpoint(
        session.host,
        session.port,
        serverId: session.serverId,
        name: session.name,
      );
      final next = <LanEndpoint>[
        current,
        for (final ep in existing)
          if (ep.label != current.label) ep,
      ].take(_maxEndpoints).toList();
      final encoded = jsonEncode([
        for (final ep in next) {'host': ep.host, 'port': ep.port},
      ]);
      await _db
          .into(_db.settings)
          .insertOnConflictUpdate(
            SettingsCompanion.insert(
              key: settingKey(session.serverId),
              value: encoded,
            ),
          );
    } on Object {
      /* Non-fatal: endpoint memory is purely a reconnect accelerator. */
    }
  }

  Future<void> clear(String serverId) async {
    try {
      await _db.customUpdate(
        'DELETE FROM settings WHERE key = ?',
        variables: [Variable.withString(settingKey(serverId))],
        updates: {_db.settings},
      );
    } on Object {
      /* Non-fatal */
    }
  }
}

Future<VerifiedEndpoint> verifyEndpoint(
  ServerSession saved,
  LanEndpoint endpoint, {
  ApiFactory? factory,
}) async {
  if (!isLanHost(endpoint.host) || endpoint.port < 1 || endpoint.port > 65535) {
    throw ApiException.badResponse(
      'Choose a local PC address and a valid port.',
    );
  }
  final moved = saved.copyWith(host: endpoint.host, port: endpoint.port);
  final api = factory == null
      ? HttpMobileApi(moved, connectTimeout: const Duration(seconds: 3))
      : factory(moved);
  try {
    // Health deliberately carries no token. Discovery metadata is never trusted as identity.
    final health = await api.health();
    if (health.serverId != saved.serverId) {
      throw ApiException.badResponse('This address belongs to a different PC.');
    }
    final caps = await api.capabilities();
    if (caps.serverId != saved.serverId) {
      throw ApiException.badResponse(
        'The PC identity changed during connection.',
      );
    }
    return VerifiedEndpoint(moved, caps);
  } finally {
    if (api is HttpMobileApi) api.close();
  }
}

/// Probes [candidates] in parallel and resolves **immediately** with the first
/// candidate that passes pinned TLS + `serverId` verification, without waiting
/// for unreachable candidates to time out.
Future<VerifiedEndpoint?> _firstVerified(
  ServerSession saved,
  Iterable<LanEndpoint> candidates, {
  ApiFactory? factory,
}) async {
  final list = candidates.take(8).toList();
  if (list.isEmpty) return null;

  final winner = Completer<VerifiedEndpoint?>();
  var remaining = list.length;
  ApiException? unauthorized;

  for (final endpoint in list) {
    unawaited(() async {
      try {
        final verified = await verifyEndpoint(
          saved,
          endpoint,
          factory: factory,
        );
        if (!winner.isCompleted) {
          winner.complete(verified);
        }
      } on ApiException catch (error) {
        if (error.isUnauthorized) unauthorized ??= error;
      } on Object {
        /* Ignore unreachable candidate. */
      } finally {
        remaining--;
        if (remaining == 0 && !winner.isCompleted) {
          if (unauthorized != null) {
            winner.completeError(unauthorized!);
          } else {
            winner.complete(null);
          }
        }
      }
    }());
  }

  return winner.future;
}

/// Recovers a paired PC's reachable endpoint in two fast stages:
///  1. **Direct parallel probe (no network scan):** checks remembered recent IPs
///     (current-subnet first), USB `127.0.0.1`, and active hotspot `.1` gateways,
///     returning immediately on the first verified match (~30–150ms).
///  2. **Parallel LAN discovery:** runs Android mDNS (`_antigravity._tcp.`) and
///     dual-burst UDP discovery and races all newly found candidates.
Future<VerifiedEndpoint?> recoverEndpoint(
  ServerSession saved,
  LanNetwork network, {
  ApiFactory? factory,
  List<LanEndpoint> knownEndpoints = const [],
  bool includeDirectProbe = true,
  bool skipSavedHost = false,
}) async {
  final tried = <String>{};
  final savedLabel = '${saved.host}:${saved.port}';
  if (skipSavedHost) tried.add(savedLabel);

  if (includeDirectProbe) {
    List<LanInterface> ifaces = const [];
    try {
      ifaces = await network.interfaces();
    } on Object {
      /* Proceed with known endpoints even if interface inspection fails. */
    }

    final stage1 = <LanEndpoint>[];
    void addCandidate(LanEndpoint ep) {
      if (!isLanHost(ep.host) || ep.port < 1 || ep.port > 65535) return;
      if (tried.add(ep.label)) stage1.add(ep);
    }

    // 1a. Remembered endpoints on an active LAN subnet first (most likely instant hit).
    for (final ep in knownEndpoints) {
      if (ifaces.any((i) => i.contains(ep.host))) {
        addCandidate(ep);
      }
    }
    // 1b. Other remembered endpoints (e.g. home Wi-Fi or hotspot IP).
    for (final ep in knownEndpoints) {
      addCandidate(ep);
    }
    // 1c. Active subnet `.1` gateways (e.g. Windows Mobile Hotspot 192.168.137.1).
    for (final iface in ifaces) {
      final gw = iface.gateway;
      if (gw != null) {
        addCandidate(LanEndpoint(gw, saved.port, serverId: saved.serverId));
      }
    }
    // 1d. USB `adb reverse` loopback fallback.
    addCandidate(LanEndpoint('127.0.0.1', saved.port, serverId: saved.serverId));

    if (stage1.isNotEmpty) {
      final direct = await _firstVerified(saved, stage1, factory: factory);
      if (direct != null) return direct;
    }
  }

  // Stage 2: Parallel mDNS + dual-burst UDP discovery.
  final discovered = await network.discover(serverId: saved.serverId);
  final stage2 = <LanEndpoint>[
    for (final ep in discovered)
      if (tried.add(ep.label)) ep,
  ];
  if (stage2.isEmpty) return null;
  return _firstVerified(saved, stage2, factory: factory);
}
