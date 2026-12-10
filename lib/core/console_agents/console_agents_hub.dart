// One [ConsoleAgentsClient] per connection (1.5.0 plan §3.3 I-1, lane A
// hand-off: «one shared ConsoleAgentsClient per connection»).
//
// Every screen that talks to Console Agents takes a [ConsoleAgentsLease]
// and releases it when it goes: «Agentes del servidor», a project's agent
// threads and each agent thread screen (a dock tab swap can dispose the
// screen under a pushed thread, so the thread holds its own lease). The
// client, and the Dashboard client that answers its Bearer (F4b,
// `DashboardClient.consoleAgentsBearer`), are closed with the last lease.
//
// Entries are keyed by the connection id, its effective Console Agents URL,
// its Dashboard URL (the Bearer comes from that Dashboard) and whether it is
// read-only: an edited URL, or a connection made read-only, gives a new
// client; the old one goes with its leases.
//
// Where the client goes is detected, not typed (PLUGIN.md §2.5), by
// [ConsoleAgentsLease.detect], which every screen asks before its first
// connect and the client asks before each connection attempt:
// 1. A Console Agents URL the person typed always wins: the Bearer may
//    travel there (`ConsoleAgentsEndpoint.carriesCredentials`; nothing is
//    asked when it may not), then a plain `GET /v1/health` (no credential).
// 2. Otherwise the Hermes Dashboard bridge (plugin `console-agents`) on the
//    Dashboard's own origin, exactly the one its client signs in to
//    ([dashboardOriginOf]): `GET /v1/status` with the Dashboard's ordinary
//    sign-in, cookie included ([AgentsDashboardRequest]), under the same
//    transport rule, no redirects ([probeConsoleAgentsBridge]). Ready → the
//    bridge; plugin present without its service → [serviceUnavailable];
//    plugin absent → step 3.
// 3. Only when Hermes answered «no such plugin» (a 404 without the plugin's
//    marker): the derived port 9131 of an http Dashboard, as before 1.5.0's
//    bridge. Never after `ready:false`, an unknown answer, a closed path or
//    a missing sign-in (the safest reading), and never when the Dashboard's
//    host is the phone itself, by one of its own addresses or a name that
//    resolves to one (N1; `ConsoleAgentsEndpoint.mayCarryCredentials`, as
//    loopback already was). If it does not answer either:
//    [pluginMissing], which the screen explains with the setup steps.
// Answers are remembered per entry (a non-ready one for [healthRetry]); a
// client that is failing or backing off makes the next screen ask again,
// and «Check again» forces it. An entry that found the derived port keeps
// it while its client is fine.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/connection.dart';
import '../services/screen_read_timing.dart';
import '../services/connection_manager.dart'
    show DashboardAuthException, DashboardAuthFailureCode, DashboardClient;
import 'agents_bearer.dart';
import 'console_agents_auth.dart';
import 'console_agents_bridge.dart';
import 'console_agents_client.dart';
import 'console_agents_endpoint.dart';
import 'console_agents_errors.dart';

/// Builds the client of one entry (tests inject a fake one). [endpoint] is
/// the hub's detection, asked before every attempt. [readOnly] is the
/// connection's: the client must refuse everything but reads.
typedef ConsoleAgentsClientFactory =
    ConsoleAgentsClient Function(
      ConsoleAgentsEndpointResolver endpoint,
      AgentsBearerProvider bearer,
      bool readOnly,
    );

/// The two ways one connection signs Console Agents requests: the Bearer
/// the service's own listener takes, and the Dashboard's ordinary sign-in
/// for the bridge.
typedef ConsoleAgentsDashboardSource = ({
  AgentsBearerProvider bearer,
  AgentsDashboardRequest? request,
  void Function() close,
});

/// Asks the Dashboard bridge for its status (tests inject one).
typedef ConsoleAgentsBridgeProbe =
    Future<ConsoleAgentsBridgeStatus> Function(
      ConsoleAgentsEndpoint bridge,
      AgentsBearerProvider bearer,
      Future<bool> Function() mayCarry,
    );

/// Answers whether the service answers `GET /v1/health`.
typedef ConsoleAgentsHealthProbe = Future<bool> Function(Uri health);

/// The bearer of one connection, plus what to close with it.
typedef ConsoleAgentsBearerSource = ({
  AgentsBearerProvider bearer,
  void Function() close,
});

/// Whether a screen should connect to Console Agents.
enum ConsoleAgentsAvailability {
  /// The Bearer may travel there and the service answered (its
  /// `GET /v1/health`, or the bridge's `ready`).
  available,

  /// The Bearer may not travel there (cleartext off loopback, or a Tailscale
  /// address with the tunnel down): nothing was asked.
  insecurePath,

  /// No service answers there (a typed URL; or the bridge's answer was not
  /// understood: network, 5xx, a redirect).
  absent,

  /// Hermes says the Dashboard has no `console-agents` plugin (not
  /// installed or not enabled), and no service answers on the derived port.
  pluginMissing,

  /// The plugin answers and its service does not (see
  /// [ConsoleAgentsDetection.bridge]).
  serviceUnavailable,

  /// The plugin speaks another bridge contract or service protocol.
  unsupported,

  /// This connection has no Bearer the Dashboard accepts on its own (cookie
  /// Webapp login, proxy Basic Auth, no auth).
  noSignIn,

  /// The Dashboard refused the Bearer, refreshed once.
  signInRejected,
}

/// How the client reaches the service when it is [available].
enum ConsoleAgentsRoute {
  /// The URL the person typed.
  typed,

  /// The Hermes Dashboard bridge (plugin `console-agents`).
  bridge,

  /// Port 9131 of an http Dashboard's host (no plugin there).
  derived,
}

/// One answer of [ConsoleAgentsLease.detect].
@immutable
final class ConsoleAgentsDetection {
  const ConsoleAgentsDetection(
    this.availability, {
    this.route,
    this.endpoint,
    this.bridge,
  });

  final ConsoleAgentsAvailability availability;

  /// Set when [availability] is `available`.
  final ConsoleAgentsRoute? route;
  final ConsoleAgentsEndpoint? endpoint;

  /// The bridge's answer, when it was asked.
  final ConsoleAgentsBridgeStatus? bridge;

  bool get available => availability == ConsoleAgentsAvailability.available;

  /// What a client that cannot connect now reports.
  ConsoleAgentsFailureKind get failure => switch (availability) {
    ConsoleAgentsAvailability.insecurePath =>
      ConsoleAgentsFailureKind.insecurePath,
    ConsoleAgentsAvailability.serviceUnavailable =>
      ConsoleAgentsFailureKind.serviceUnavailable,
    ConsoleAgentsAvailability.unsupported =>
      ConsoleAgentsFailureKind.unsupportedVersion,
    ConsoleAgentsAvailability.noSignIn =>
      ConsoleAgentsFailureKind.authUnsupported,
    ConsoleAgentsAvailability.signInRejected =>
      ConsoleAgentsFailureKind.authRejected,
    ConsoleAgentsAvailability.pluginMissing =>
      ConsoleAgentsFailureKind.pluginDisabled,
    ConsoleAgentsAvailability.available ||
    ConsoleAgentsAvailability.absent => ConsoleAgentsFailureKind.unreachable,
  };

  @override
  String toString() =>
      'ConsoleAgentsDetection(${availability.name}, ${route?.name}, $bridge)';
}

final class ConsoleAgentsLease {
  ConsoleAgentsLease._(this._hub, this._entry);

  final ConsoleAgentsHub _hub;
  final _HubEntry _entry;
  bool _released = false;

  ConsoleAgentsClient get client => _entry.client;

  /// Where and whether a screen should connect (see the library comment).
  /// [force] (the «Check again» button) forgets every remembered answer.
  /// The transport is checked every time.
  Future<ConsoleAgentsDetection> detect({bool force = false}) =>
      _hub._detect(_entry, force: force);

  /// The URL the person typed for this connection, if any (no request).
  ConsoleAgentsEndpoint? get typedEndpoint => _entry.typed;

  /// [detect]'s availability.
  Future<ConsoleAgentsAvailability> availability() async =>
      (await detect()).availability;

  /// Whether [availability] is [ConsoleAgentsAvailability.available].
  Future<bool> reachable() async =>
      await availability() == ConsoleAgentsAvailability.available;

  void release() {
    if (_released) return;
    _released = true;
    _hub._release(_entry);
  }
}

final class _HubEntry {
  _HubEntry({
    required this.key,
    required this.bearer,
    required this.request,
    required this.closeBearer,
    required this.typed,
    required this.bridge,
    required this.derived,
  });

  final String key;
  late final ConsoleAgentsClient client;
  final AgentsBearerProvider bearer;
  final AgentsDashboardRequest? request;
  final void Function() closeBearer;

  /// The URL the person typed; when set, the only one.
  final ConsoleAgentsEndpoint? typed;

  /// The Dashboard bridge (no typed URL).
  final ConsoleAgentsEndpoint? bridge;

  /// Port 9131 of an http Dashboard's host (no typed URL).
  final ConsoleAgentsEndpoint? derived;

  int refs = 0;

  /// The endpoint the last detection chose; what the client connects to.
  ConsoleAgentsEndpoint? chosen;
  ConsoleAgentsDetection? detection;
  DateTime? detectedAt;
  Future<ConsoleAgentsDetection>? inflight;

  Future<bool>? health;
  DateTime? healthFailedAt;
}

class ConsoleAgentsHub {
  ConsoleAgentsHub({
    ConsoleAgentsClientFactory? clientFactory,
    ConsoleAgentsHealthProbe? healthProbe,
    ConsoleAgentsBearerSource Function(SavedConnection connection)?
    bearerSource,
    this.healthRetry = const Duration(minutes: 1),
    DateTime Function()? now,
    Future<bool> Function()? overlayProbe,
    ConsoleAgentsBridgeProbe? bridgeProbe,
    ConsoleAgentsDashboardSource Function(SavedConnection connection)?
    dashboardSource,
    this.channelFactory,
  }) : _healthProbe = healthProbe ?? _defaultHealth,
       // ignore: prefer_initializing_formals
       _clientFactory = clientFactory,
       // ignore: prefer_initializing_formals
       _bridgeProbe = bridgeProbe,
       _source = bearerSource != null
           ? ((connection) {
               final source = bearerSource(connection);
               return (
                 bearer: source.bearer,
                 request: null,
                 close: source.close,
               );
             })
           : (dashboardSource ?? _dashboardAuth),
       _now = now ?? DateTime.now,
       _overlayProbe = overlayProbe ?? ConsoleAgentsTicketIssuer.overlayActive;

  static ConsoleAgentsHub instance = ConsoleAgentsHub();

  final ConsoleAgentsClientFactory? _clientFactory;
  final ConsoleAgentsHealthProbe _healthProbe;
  final ConsoleAgentsBridgeProbe? _bridgeProbe;
  final ConsoleAgentsDashboardSource Function(SavedConnection) _source;

  /// The WebSocket of the clients this hub builds (tests inject one).
  @visibleForTesting
  final ConsoleAgentsChannelFactory? channelFactory;
  final DateTime Function() _now;
  final Future<bool> Function() _overlayProbe;

  /// How long a failed health answer, or a bridge answer other than ready,
  /// is believed.
  final Duration healthRetry;

  /// Minimum interval between consecutive network-change probes, matching
  /// `SharedGatewayPool.networkChangeMinInterval`.
  static const Duration networkChangeMinInterval = Duration(seconds: 3);

  /// Holdoff window for resetting backoff ladders on repeated resumes.
  static const Duration wakeReconnectHoldoff = Duration(seconds: 15);

  DateTime? _lastNetworkChangeAt;
  DateTime? _networkBackoffSealedAt;

  final Map<String, _HubEntry> _entries = {};

  /// The bridge's last answer per connection key, kept for [healthRetry]
  /// after its entry goes, so the projects row's detection serves the
  /// screen it opens without a second Bearer request.
  final Map<String, (ConsoleAgentsDetection, DateTime)> _remembered = {};

  @visibleForTesting
  int get liveClientCount => _entries.length;

  /// `GET /v1/health` of a derived or typed address. It carries no
  /// credential, and still follows no redirect: a 3xx is «not there», like
  /// every other Console Agents request.
  @visibleForTesting
  static Future<bool> defaultHealthProbe(Uri health) => _defaultHealth(health);

  static Future<bool> _defaultHealth(Uri health) async {
    final client = http.Client();
    // `[lecturas]`: this probe has its own client, not the REST one.
    final read = ScreenReadTiming.start(
      ScreenReadTiming.rest('GET', health.path),
    );
    try {
      final request = http.Request('GET', health)..followRedirects = false;
      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 5));
      await response.stream.drain<void>();
      read?.done(ok: response.statusCode == 200);
      return response.statusCode == 200;
    } on Object {
      read?.done(ok: false);
      return false;
    } finally {
      client.close();
    }
  }

  static ConsoleAgentsDashboardSource _dashboardAuth(
    SavedConnection connection,
  ) => dashboardSourceOf(DashboardClient.lazy(connection));

  /// The credential of [dashboard]; [owned] false leaves it open when the
  /// hub lets go (its owner closes it).
  static ConsoleAgentsDashboardSource dashboardSourceOf(
    DashboardClient dashboard, {
    bool owned = true,
  }) {
    return (
      bearer: ({bool forceRefresh = false}) =>
          dashboard.consoleAgentsBearer(forceRefresh: forceRefresh),
      request: (method, url, {required mayCarry}) async {
        try {
          return await dashboard.consoleAgentsRequest(
            method,
            url,
            mayCarry: mayCarry,
          );
        } on DashboardAuthException catch (error) {
          throw ConsoleAgentsException(switch (error.code) {
            DashboardAuthFailureCode.rateLimited =>
              ConsoleAgentsFailureKind.rateLimited,
            DashboardAuthFailureCode.loginRequired ||
            DashboardAuthFailureCode.invalidCredentials ||
            DashboardAuthFailureCode.sessionTokenWithheld =>
              ConsoleAgentsFailureKind.authRejected,
            DashboardAuthFailureCode.loginFailed ||
            DashboardAuthFailureCode.sessionCookieMissing =>
              ConsoleAgentsFailureKind.unreachable,
          });
        }
      },
      close: owned ? dashboard.close : () {},
    );
  }

  /// The origin [DashboardClient.lazy] sends [connection]'s Bearer to:
  /// `scheme://dashboardHost:dashboardPort`, no path and no emulator rewrite
  /// (the same expression; a test keeps them equal). The bridge lives there
  /// and nowhere else.
  static String dashboardOriginOf(SavedConnection connection) =>
      '${connection.dashboardUseHttps ? 'https' : 'http'}://'
      '${connection.dashboardHost}:${connection.dashboardPort}';

  /// Which entry [connection] uses. Also the key a screen compares to know
  /// that an edited connection needs another client.
  static String keyOf(SavedConnection connection) =>
      '${connection.id}\n${connection.agentsUrl?.trim() ?? ''}'
      '\n${connection.effectiveAgentsUrl ?? ''}'
      '\n${connection.effectiveDashboardUrl}'
      '\n${dashboardOriginOf(connection)}'
      '\n${connection.readOnly ? 'ro' : 'rw'}';

  static bool _typed(SavedConnection connection) =>
      connection.agentsUrl?.trim().isNotEmpty ?? false;

  /// A lease on [connection]'s client, created on first use. Throws
  /// [ConsoleAgentsException] (`badEndpoint`) when the connection has no
  /// usable Console Agents URL: a typed one that does not parse, or neither
  /// a Dashboard origin nor a derived port to try.
  ConsoleAgentsLease acquire(SavedConnection connection) {
    if (connection.sshGateway) {
      throw const ConsoleAgentsException(ConsoleAgentsFailureKind.badEndpoint);
    }
    final key = keyOf(connection);
    var entry = _entries[key];
    if (entry == null) {
      final ConsoleAgentsEndpoint? typed;
      final ConsoleAgentsEndpoint? bridge;
      final ConsoleAgentsEndpoint? derived;
      if (_typed(connection)) {
        typed = ConsoleAgentsEndpoint.forConnection(connection);
        bridge = null;
        derived = null;
      } else {
        typed = null;
        bridge = _orNull(
          () => ConsoleAgentsEndpoint.bridge(dashboardOriginOf(connection)),
        );
        derived = _orNull(() => ConsoleAgentsEndpoint.derivedFor(connection));
        if (bridge == null && derived == null) {
          throw const ConsoleAgentsException(
            ConsoleAgentsFailureKind.badEndpoint,
          );
        }
      }
      final source = _source(connection);
      final created = _HubEntry(
        key: key,
        bearer: source.bearer,
        request: source.request,
        closeBearer: source.close,
        typed: typed,
        bridge: bridge,
        derived: derived,
      );
      final factory = _clientFactory;
      final client = factory != null
          ? factory(() => _resolve(created), source.bearer, connection.readOnly)
          : ConsoleAgentsClient(
              resolveEndpoint: () => _resolve(created),
              bearer: source.bearer,
              dashboard: source.request,
              channelFactory: channelFactory,
              readOnly: connection.readOnly,
            );
      // A factory that ignored the flag would hand a read-only connection a
      // client that writes: refuse it rather than trust it.
      if (connection.readOnly && !client.readOnly) {
        unawaited(client.dispose());
        source.close();
        throw StateError('a read-only connection needs a read-only client');
      }
      created.client = client;
      client.status.addListener(() {
        // Switched off: nothing detected holds any more, so the next
        // attempt asks the Dashboard again (it may be on by then).
        final status = client.status.value;
        if (status.state == ConsoleAgentsConnectionState.failed &&
            status.failure == ConsoleAgentsFailureKind.pluginDisabled) {
          _forgetDetection(created);
        }
      });
      _seed(created);
      entry = created;
      _entries[key] = entry;
    }
    entry.refs++;
    return ConsoleAgentsLease._(this, entry);
  }

  /// Who runs the agents of [client]'s server, from its last detection; null
  /// when [client] is not one of this hub's or the bridge was not asked.
  ConsoleAgentsMode? modeOf(ConsoleAgentsClient client) {
    for (final entry in _entries.values) {
      if (identical(entry.client, client)) {
        return entry.detection?.route == ConsoleAgentsRoute.bridge
            ? entry.detection?.bridge?.mode
            : null;
      }
    }
    return null;
  }

  /// One more lease on the entry that owns [client] (an agent thread opened
  /// from a list keeps the client alive on its own). Null when [client] is
  /// not one of this hub's (tests that build their own).
  ConsoleAgentsLease? retain(ConsoleAgentsClient client) {
    for (final entry in _entries.values) {
      if (identical(entry.client, client)) {
        entry.refs++;
        return ConsoleAgentsLease._(this, entry);
      }
    }
    return null;
  }

  /// A new entry starts from the bridge's answer of the last [healthRetry]
  /// (not a derived port's: its health is asked per entry).
  void _seed(_HubEntry entry) {
    final now = _now();
    _remembered.removeWhere((_, v) => now.difference(v.$2) >= healthRetry);
    final memo = _remembered[entry.key];
    final bridge = entry.bridge;
    if (memo == null || bridge == null) return;
    final (detection, at) = memo;
    if (detection.available) {
      if (detection.route != ConsoleAgentsRoute.bridge) return;
      entry.chosen = bridge;
      entry.detection = ConsoleAgentsDetection(
        ConsoleAgentsAvailability.available,
        route: ConsoleAgentsRoute.bridge,
        endpoint: bridge,
        bridge: detection.bridge,
      );
    } else {
      entry.detection = detection;
    }
    entry.detectedAt = at;
  }

  static ConsoleAgentsEndpoint? _orNull(ConsoleAgentsEndpoint Function() f) {
    try {
      return f();
    } on ConsoleAgentsException {
      return null;
    }
  }

  /// The client's [ConsoleAgentsEndpointResolver]: a typed URL as it is
  /// (the ticket issuer checks its path before every send, as before the
  /// bridge), the endpoint already chosen (no request), else a detection,
  /// which may itself answer from memory. Throws when there is nowhere to
  /// go now.
  Future<ConsoleAgentsEndpoint> _resolve(_HubEntry entry) async {
    final typed = entry.typed;
    if (typed != null) return typed;
    final chosen = entry.chosen;
    if (chosen != null) return chosen;
    final detection = await _detect(entry);
    final endpoint = detection.endpoint;
    if (detection.available && endpoint != null) return endpoint;
    throw ConsoleAgentsException(detection.failure);
  }

  Future<ConsoleAgentsDetection> _detect(
    _HubEntry entry, {
    bool force = false,
  }) {
    if (force) _forgetDetection(entry);
    final running = entry.inflight;
    if (running != null) return running;
    final future = _detectNow(entry);
    entry.inflight = future;
    return future.whenComplete(() {
      if (identical(entry.inflight, future)) entry.inflight = null;
    });
  }

  void _forgetDetection(_HubEntry entry) {
    _remembered.remove(entry.key);
    entry.chosen = null;
    entry.detection = null;
    entry.detectedAt = null;
    entry.health = null;
    entry.healthFailedAt = null;
  }

  bool _clientInTrouble(_HubEntry entry) =>
      switch (entry.client.status.value.state) {
        ConsoleAgentsConnectionState.failed ||
        ConsoleAgentsConnectionState.backingOff => true,
        _ => false,
      };

  Future<ConsoleAgentsDetection> _detectNow(_HubEntry entry) async {
    final typed = entry.typed;
    if (typed != null) return _direct(entry, typed, ConsoleAgentsRoute.typed);
    final bridge = entry.bridge;
    final derived = entry.derived;
    if (bridge == null) {
      return derived == null
          ? const ConsoleAgentsDetection(ConsoleAgentsAvailability.absent)
          : _direct(entry, derived, ConsoleAgentsRoute.derived);
    }
    Future<bool> mayCarry() => bridge.mayCarryCredentials(_overlayProbe);
    // Checked every time, before anything remembered: no request at all
    // while the Bearer may not travel to the Dashboard.
    if (!await mayCarry()) {
      return const ConsoleAgentsDetection(
        ConsoleAgentsAvailability.insecurePath,
      );
    }
    final last = entry.detection;
    final at = entry.detectedAt;
    if (last != null && at != null && !_clientInTrouble(entry)) {
      if (last.available) {
        // The derived port still checks its own path and remembered health.
        return last.route == ConsoleAgentsRoute.derived && derived != null
            ? _direct(entry, derived, ConsoleAgentsRoute.derived)
            : last;
      }
      if (_now().difference(at) < healthRetry) return last;
    }
    entry.chosen = null;
    final probe = _bridgeProbe;
    final status = probe != null
        ? await probe(bridge, entry.bearer, mayCarry)
        : await probeConsoleAgentsBridge(
            endpoint: bridge,
            bearer: entry.bearer,
            dashboard: entry.request,
            mayCarry: mayCarry,
          );
    final ConsoleAgentsDetection detection;
    switch (status.state) {
      case ConsoleAgentsBridgeState.ready:
        entry.chosen = bridge;
        detection = ConsoleAgentsDetection(
          ConsoleAgentsAvailability.available,
          route: ConsoleAgentsRoute.bridge,
          endpoint: bridge,
          bridge: status,
        );
      case ConsoleAgentsBridgeState.absent:
        final fallback = derived == null
            ? null
            : await _direct(entry, derived, ConsoleAgentsRoute.derived);
        detection = fallback != null && fallback.available
            ? ConsoleAgentsDetection(
                ConsoleAgentsAvailability.available,
                route: ConsoleAgentsRoute.derived,
                endpoint: derived,
                bridge: status,
              )
            : ConsoleAgentsDetection(
                ConsoleAgentsAvailability.pluginMissing,
                bridge: status,
              );
      case ConsoleAgentsBridgeState.noService:
        detection = ConsoleAgentsDetection(
          ConsoleAgentsAvailability.serviceUnavailable,
          bridge: status,
        );
      case ConsoleAgentsBridgeState.unsupported:
        detection = ConsoleAgentsDetection(
          ConsoleAgentsAvailability.unsupported,
          bridge: status,
        );
      case ConsoleAgentsBridgeState.noSignIn:
        detection = ConsoleAgentsDetection(
          ConsoleAgentsAvailability.noSignIn,
          bridge: status,
        );
      case ConsoleAgentsBridgeState.signInRejected:
        detection = ConsoleAgentsDetection(
          ConsoleAgentsAvailability.signInRejected,
          bridge: status,
        );
      case ConsoleAgentsBridgeState.insecurePath:
        // The path closed mid-probe: not remembered.
        return const ConsoleAgentsDetection(
          ConsoleAgentsAvailability.insecurePath,
        );
      case ConsoleAgentsBridgeState.unknown:
        detection = ConsoleAgentsDetection(
          ConsoleAgentsAvailability.absent,
          bridge: status,
        );
    }
    entry.detection = detection;
    entry.detectedAt = _now();
    _remembered[entry.key] = (detection, entry.detectedAt!);
    return detection;
  }

  /// A typed URL, or the derived port: transport first (nothing asked when
  /// the Bearer may not travel there), then its remembered `/v1/health`.
  Future<ConsoleAgentsDetection> _direct(
    _HubEntry entry,
    ConsoleAgentsEndpoint endpoint,
    ConsoleAgentsRoute route,
  ) async {
    if (!await endpoint.mayCarryCredentials(_overlayProbe)) {
      return const ConsoleAgentsDetection(
        ConsoleAgentsAvailability.insecurePath,
      );
    }
    if (!await _reachable(entry, endpoint)) {
      return const ConsoleAgentsDetection(ConsoleAgentsAvailability.absent);
    }
    entry.chosen = endpoint;
    final detection = ConsoleAgentsDetection(
      ConsoleAgentsAvailability.available,
      route: route,
      endpoint: endpoint,
    );
    if (route == ConsoleAgentsRoute.derived) {
      entry.detection = detection;
      entry.detectedAt = _now();
    }
    return detection;
  }

  Future<bool> _reachable(_HubEntry entry, ConsoleAgentsEndpoint endpoint) {
    final failedAt = entry.healthFailedAt;
    if (failedAt != null && _now().difference(failedAt) >= healthRetry) {
      entry.health = null;
      entry.healthFailedAt = null;
    }
    return entry.health ??= _healthProbe(endpoint.health).then((ok) {
      if (!ok) entry.healthFailedAt = _now();
      return ok;
    });
  }

  /// Wakes every live Console Agents client on foreground resume (CHAT-04).
  Future<void> wakeAfterResume() => probeAll();

  /// Probes every live Console Agents client on foreground resume or network
  /// change: forgets cached negative detections for backing-off/insecurePath
  /// entries, resets backoff once per holdoff window (or immediately on
  /// [networkChanged]), and pings ready sockets to drop half-open TCP paths.
  Future<void> probeAll({bool networkChanged = false}) async {
    final now = _now();
    if (networkChanged) {
      final last = _lastNetworkChangeAt;
      if (last != null &&
          !now.isBefore(last) &&
          now.difference(last) < networkChangeMinInterval) {
        return;
      }
      _lastNetworkChangeAt = now;
    }
    final sealedAt = _networkBackoffSealedAt;
    final resetBackoff =
        networkChanged ||
        sealedAt == null ||
        now.isBefore(sealedAt) ||
        now.difference(sealedAt) >= wakeReconnectHoldoff;
    final entries = _entries.values.toList();
    if (resetBackoff) {
      final hadRecoverable = entries.any((entry) {
        final st = entry.client.status.value;
        return st.state == ConsoleAgentsConnectionState.backingOff ||
            (st.state == ConsoleAgentsConnectionState.failed &&
                st.failure == ConsoleAgentsFailureKind.insecurePath);
      });
      _networkBackoffSealedAt = hadRecoverable ? now : null;
      for (final entry in entries) {
        final st = entry.client.status.value;
        if (st.state == ConsoleAgentsConnectionState.backingOff ||
            (st.state == ConsoleAgentsConnectionState.failed &&
                st.failure == ConsoleAgentsFailureKind.insecurePath)) {
          _forgetDetection(entry);
        }
      }
    }
    await Future.wait([
      for (final entry in entries)
        entry.client
            .probeNow(resetBackoff: resetBackoff)
            .then<void>((_) {}, onError: (Object _) {}),
    ]);
  }

  void _release(_HubEntry entry) {
    entry.refs--;
    if (entry.refs > 0) return;
    if (identical(_entries[entry.key], entry)) _entries.remove(entry.key);
    unawaited(entry.client.dispose());
    entry.closeBearer();
  }
}
