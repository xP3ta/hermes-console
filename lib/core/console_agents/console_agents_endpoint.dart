// Where Console Agents lives for one connection (plan §3.2 lane A,
// `console_agents_endpoint.dart`; URL from F4a `effectiveAgentsUrl`).
//
// PROTOCOL §1: base `http://<host>:<port>`, no TLS of its own; `ws://` on
// loopback/tailnet or `wss://` behind a TLS proxy. Cleartext is accepted
// only towards a private address (loopback, LAN, Tailscale), the same rule
// the app applies to the Dashboard (`TransportPrivacy.requireAllowed`).
//
// A bridge endpoint ([ConsoleAgentsEndpoint.bridge]) is the same service
// reached through the Hermes Dashboard plugin (`console-agents`
// `docs/PLUGIN.md`): the Dashboard's own origin plus
// `/api/plugins/console-agents`, so the Bearer goes exactly where it
// already goes for the Dashboard. Same ticket path; `GET /v1/status` (with
// the Bearer) instead of `/v1/health`; the ticket rides in a header on the
// upgrade, never in its query.
library;

import '../models/connection.dart';
import '../utils/transport_privacy.dart';
import 'console_agents_bridge_contract.dart';
import 'console_agents_errors.dart';
import 'own_address.dart';

final class ConsoleAgentsEndpoint {
  ConsoleAgentsEndpoint._(
    this._base, {
    this.bridge = false,
    this.derived = false,
  });

  /// `http(s)://host:port[/prefix]` without a trailing slash.
  final Uri _base;

  /// Whether this is the Dashboard plugin bridge (and not the service's own
  /// listener).
  final bool bridge;

  /// Whether this is port 9131 of the Dashboard's host, derived because the
  /// person typed no URL ([ConsoleAgentsEndpoint.derivedFor]).
  final bool derived;

  /// `scheme://host:port` of the base, for the «Bearer only to the
  /// Dashboard's origin» checks.
  String get origin => _base.origin;

  /// Whether the transport is TLS (`https`/`wss`).
  bool get secure => _base.scheme == 'https';

  /// The base URL as text, for the connection editor and messages. Holds no
  /// secret: the ticket only ever goes into [webSocket].
  String get display => _base.toString();

  /// Parses [url] (with or without scheme; `ws`/`wss` read as `http`/`https`).
  /// Throws [ConsoleAgentsException] with
  /// [ConsoleAgentsFailureKind.badEndpoint] when it is empty, has no host,
  /// another scheme, a query or fragment, or is cleartext towards a public
  /// address.
  factory ConsoleAgentsEndpoint.parse(String? url) {
    final raw = url?.trim() ?? '';
    if (raw.isEmpty) throw _bad();
    var text = raw.contains('://') ? raw : 'http://$raw';
    while (text.endsWith('/')) {
      text = text.substring(0, text.length - 1);
    }
    final uri = Uri.tryParse(text);
    if (uri == null || uri.host.isEmpty) throw _bad();
    if (uri.hasQuery || uri.hasFragment || uri.userInfo.isNotEmpty) {
      throw _bad();
    }
    final scheme = switch (uri.scheme.toLowerCase()) {
      'http' || 'ws' => 'http',
      'https' || 'wss' => 'https',
      _ => null,
    };
    if (scheme == null) throw _bad();
    final base = uri.replace(scheme: scheme);
    if (TransportPrivacy.classify(base.toString()) ==
        TransportPrivacyClass.publicCleartext) {
      throw _bad();
    }
    return ConsoleAgentsEndpoint._(base);
  }

  /// Whether the Hermes Bearer may be sent here (`POST /v1/ws-ticket`).
  ///
  /// [parse] lets cleartext reach any private address so the person can
  /// point the app at their service, but a private address is not a private
  /// path: a LAN IP, a `.local` or a bare name answers on any Wi-Fi the phone
  /// joins. The Bearer goes out under the app's rule for credentials sent
  /// with nobody checking the network (`TransportPrivacy.isEncryptedPath`):
  /// TLS, loopback, or a Tailscale address while the tunnel is up
  /// ([overlayActive]). Same rule for an explicit and a derived URL.
  bool carriesCredentials({required bool overlayActive}) =>
      TransportPrivacy.isEncryptedPath(
        _base.toString(),
        overlayActive: overlayActive,
      );

  /// [carriesCredentials], asking [overlayActive] only when the answer
  /// depends on it (a Tailscale address over cleartext): TLS, loopback and
  /// every other address are decided without touching the network
  /// interfaces. A probe that throws counts as no tunnel.
  ///
  /// A [derived] endpoint must also not be the phone itself (N1, ccode
  /// fd3a091): a Dashboard opened at the phone's own tailnet address, or a
  /// name that resolves to it, is a Hermes on this phone, and 9131 beside
  /// it is whatever local app took it, as on loopback. Asked here, so the
  /// hub's health probe and every ticket send (the issuer checks before
  /// each request and before the upgrade) refuse it on the address they
  /// would use. Only asked once the cheaper checks said yes; it fails
  /// closed ([OwnAddress.namesThisDevice]).
  Future<bool> mayCarryCredentials(
    Future<bool> Function() overlayActive,
  ) async {
    if (!await _pathAllows(overlayActive)) return false;
    if (!derived) return true;
    try {
      return !await OwnAddress.isThisDevice(_base.host);
    } on Object {
      return false;
    }
  }

  Future<bool> _pathAllows(Future<bool> Function() overlayActive) async {
    if (carriesCredentials(overlayActive: false)) return true;
    if (!carriesCredentials(overlayActive: true)) return false;
    try {
      return await overlayActive();
    } on Object {
      return false;
    }
  }

  /// The bridge on [dashboardOrigin] (`scheme://host:port`, exactly the
  /// origin the connection's Dashboard client sends the Bearer to; no path,
  /// query or user info). Throws [ConsoleAgentsFailureKind.badEndpoint] for
  /// anything else, or for cleartext towards a public address.
  factory ConsoleAgentsEndpoint.bridge(String dashboardOrigin) {
    final uri = Uri.tryParse(dashboardOrigin.trim());
    if (uri == null ||
        uri.host.isEmpty ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.userInfo.isNotEmpty) {
      throw _bad();
    }
    final base = Uri.parse(
      '${uri.origin}${ConsoleAgentsBridgeContract.basePath}',
    );
    if (TransportPrivacy.classify(base.toString()) ==
        TransportPrivacyClass.publicCleartext) {
      throw _bad();
    }
    return ConsoleAgentsEndpoint._(base, bridge: true);
  }

  /// The endpoint of [connection]: its explicit Console Agents URL or the
  /// Dashboard host on port 9131 (plan D6, `SavedConnection.effectiveAgentsUrl`).
  factory ConsoleAgentsEndpoint.forConnection(SavedConnection connection) =>
      ConsoleAgentsEndpoint.parse(connection.effectiveAgentsUrl);

  /// Port 9131 of [connection]'s Dashboard host, for a connection with no
  /// typed URL (the hub's step 3). Throws
  /// [ConsoleAgentsFailureKind.badEndpoint] when there is a typed URL: that
  /// one is the person's choice and keeps its own rule.
  factory ConsoleAgentsEndpoint.derivedFor(SavedConnection connection) {
    if (connection.agentsUrl?.trim().isNotEmpty ?? false) throw _bad();
    final parsed = ConsoleAgentsEndpoint.parse(connection.effectiveAgentsUrl);
    return ConsoleAgentsEndpoint._(parsed._base, derived: true);
  }

  static ConsoleAgentsException _bad() =>
      const ConsoleAgentsException(ConsoleAgentsFailureKind.badEndpoint);

  Uri _at(String path, {String scheme = '', Map<String, String>? query}) {
    final prefix = _base.path.endsWith('/')
        ? _base.path.substring(0, _base.path.length - 1)
        : _base.path;
    return _base.replace(
      scheme: scheme.isEmpty ? _base.scheme : scheme,
      path: '$prefix$path',
      queryParameters: query,
    );
  }

  /// `POST /v1/ws-ticket` (PROTOCOL §1.1).
  Uri get ticket => _at('/v1/ws-ticket');

  /// `GET /v1/health` (no auth). Not on the bridge: there it would be a
  /// 404 that reads like «plugin absent»; use [status].
  Uri get health {
    if (bridge) throw StateError('the bridge has no /v1/health');
    return _at('/v1/health');
  }

  /// `GET /v1/status` of the bridge (with the Bearer, PLUGIN.md §2.1).
  Uri get status {
    if (!bridge) throw StateError('only the bridge has /v1/status');
    return _at(ConsoleAgentsBridgeContract.statusPath);
  }

  /// The upgrade URI. On the service's own listener, `GET /v1/ws?ticket=…`:
  /// this URI then holds a secret for 30 s and is handed to the socket
  /// factory and nowhere else (no log, no error, no diagnostic). On the
  /// bridge, no query at all: the ticket goes in [upgradeHeaders].
  Uri webSocket(String ticket) => bridge
      ? _at(
          ConsoleAgentsBridgeContract.webSocketPath,
          scheme: secure ? 'wss' : 'ws',
        )
      : _at('/v1/ws', scheme: secure ? 'wss' : 'ws', query: {'ticket': ticket});

  /// Headers of the upgrade: the ticket on the bridge, none otherwise. A
  /// secret for 30 s, under the same rules as [webSocket].
  Map<String, String> upgradeHeaders(String ticket) =>
      bridge ? {ConsoleAgentsBridgeContract.ticketHeader: ticket} : const {};
}
