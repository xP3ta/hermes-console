// Ticket for the Console Agents WebSocket (PROTOCOL §1.1).
//
// On the Dashboard bridge the ticket is asked with the connection's ordinary
// Dashboard sign-in ([AgentsDashboardRequest]: cookie, session token or
// bearer); «this connection cannot reach agents» is only said when the
// plugin itself answers `bearer_required`. The service's own listener (typed
// URL, derived port) takes the injected Bearer of F4a and nothing else:
//
// - `POST /v1/ws-ticket` with `Authorization: Bearer <Hermes token>`, no
//   `Origin` (native client, §1.3) and no body.
// - 401: ask the provider for a fresh token once and retry once. A second
//   401 is terminal ([ConsoleAgentsFailureKind.authRejected]): the service
//   counts auth failures per address and other clients share that bucket.
// - 403/429/503 and network errors map to [ConsoleAgentsException]; the
//   caller decides the backoff.
// - Before the Bearer is even asked for (asking has side effects: a native
//   renewal, a loopback check), the transport must be one the Bearer may
//   travel on ([ConsoleAgentsEndpoint.carriesCredentials]); otherwise the
//   ticket fails as [ConsoleAgentsFailureKind.insecurePath] and nothing goes
//   out. Checked again after every Bearer is in hand, right before its
//   POST, and before the renewal after a 401: asking for a Bearer can take
//   seconds (a native renewal) and the tunnel may drop meanwhile (1.5.0
//   review 2, finding B). The client checks once more before it opens the
//   socket with the ticket. This is the only place a ticket is asked for.
//
// The token and the ticket never reach a log, an exception or a field that
// outlives the call: the ticket is returned to the client, which puts it in
// the upgrade URI (or, on the bridge, its header) and drops it.
//
// Redirects are never followed ([OriginBoundHttpClient]): the Bearer goes to
// the URL asked for and to no Location it answers with; a 3xx is
// `unreachable`. On the Dashboard bridge (`ConsoleAgentsEndpoint.bridge`)
// that URL is the Dashboard's own origin, and a ticket is only believed
// from a body that carries the plugin's `via` marker (PLUGIN.md §2). The
// upgrade that spends the ticket does not follow redirects either
// (`ConsoleAgentsClient`, [NoRedirectHttpClient]).
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;

import '../services/origin_bound_http_client.dart';
import '../utils/vpn_interface.dart';
import 'agents_bearer.dart';
import 'console_agents_bridge_contract.dart';
import 'console_agents_endpoint.dart';
import 'console_agents_errors.dart';

final class ConsoleAgentsTicketIssuer {
  ConsoleAgentsTicketIssuer({
    required ConsoleAgentsEndpoint endpoint,
    required AgentsBearerProvider bearer,
    AgentsDashboardRequest? dashboard,
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 15),
  }) : _target = endpoint,
       _bearerProvider = bearer,
       // ignore: prefer_initializing_formals
       _dashboard = dashboard,
       _http = OriginBoundHttpClient(httpClient),
       _ownsHttp = httpClient == null;

  final ConsoleAgentsEndpoint _target;

  /// Where the tickets come from.
  ConsoleAgentsEndpoint get endpoint => _target;
  final AgentsBearerProvider _bearerProvider;

  /// The Dashboard's own sign-in, used for the bridge and nothing else.
  final AgentsDashboardRequest? _dashboard;
  final http.Client _http;
  final bool _ownsHttp;
  final Duration timeout;

  /// Whether a Tailscale tunnel is up (WireGuard: a 100.64/10 or `.ts.net`
  /// endpoint is an encrypted path only then). Tests set it.
  @visibleForTesting
  static Future<bool> Function() overlayProbe = vpnInterfaceActive;

  /// [overlayProbe] for the rest of the package (the hub asks the same
  /// question before probing `/v1/health`).
  static Future<bool> overlayActive() => overlayProbe();

  /// Throws [ConsoleAgentsFailureKind.insecurePath] unless the Bearer (or
  /// the ticket bought with it) may travel to the endpoint right now. No
  /// side effect besides reading the network interfaces for a Tailscale
  /// address.
  Future<void> requireCredentialPath() async {
    if (!await _target.mayCarryCredentials(overlayProbe)) {
      throw const ConsoleAgentsException(ConsoleAgentsFailureKind.insecurePath);
    }
  }

  /// A one-use ticket valid for 30 s.
  Future<String> issue() async {
    await requireCredentialPath();
    final dashboard = _dashboard;
    if (dashboard != null && _target.bridge) {
      return _issueThroughDashboard(dashboard);
    }
    final first = await _bearerProvider(forceRefresh: false);
    if (first == null || first.isEmpty) {
      throw const ConsoleAgentsException(
        ConsoleAgentsFailureKind.authUnsupported,
      );
    }
    await requireCredentialPath();
    final outcome = await _post(first);
    if (outcome.ticket != null) return outcome.ticket!;
    if (outcome.status != 401 || outcome.bearerRequired) {
      throw _failure(outcome);
    }
    // PROTOCOL §1.1: refresh the token once and retry once.
    await requireCredentialPath();
    final fresh = await _bearerProvider(forceRefresh: true);
    if (fresh == null || fresh.isEmpty) {
      throw const ConsoleAgentsException(ConsoleAgentsFailureKind.authRejected);
    }
    await requireCredentialPath();
    final retry = await _post(fresh);
    if (retry.ticket != null) return retry.ticket!;
    if (retry.status == 401 && !retry.bearerRequired) {
      throw const ConsoleAgentsException(ConsoleAgentsFailureKind.authRejected);
    }
    throw _failure(retry);
  }

  /// The bridge's ticket, asked with the Dashboard's ordinary sign-in
  /// (cookie included). Renewing and resending after a 401 is the
  /// requester's, as for any other Dashboard route.
  Future<String> _issueThroughDashboard(AgentsDashboardRequest send) async {
    final http.Response? response;
    try {
      response = await send(
        'POST',
        _target.ticket,
        mayCarry: () => _target.mayCarryCredentials(overlayProbe),
      ).timeout(timeout);
    } on ConsoleAgentsException {
      rethrow;
    } on Object {
      // The exception text may hold the request; it is not passed on.
      throw const ConsoleAgentsException(ConsoleAgentsFailureKind.unreachable);
    }
    if (response == null) {
      throw const ConsoleAgentsException(ConsoleAgentsFailureKind.insecurePath);
    }
    final outcome = _read(response);
    if (outcome.ticket != null) return outcome.ticket!;
    throw _failure(outcome);
  }

  Future<_TicketOutcome> _post(String bearer) async {
    final http.Response response;
    try {
      final request = http.Request('POST', _target.ticket)
        ..followRedirects = false
        ..headers.addAll({
          'Authorization': 'Bearer $bearer',
          'Accept': 'application/json',
        });
      response = await _http
          .send(request)
          .then(http.Response.fromStream)
          .timeout(timeout);
    } on Object {
      // The exception text may hold the request; it is not passed on.
      throw const ConsoleAgentsException(ConsoleAgentsFailureKind.unreachable);
    }
    return _read(response);
  }

  _TicketOutcome _read(http.Response response) {
    if (response.statusCode >= 300 && response.statusCode < 400) {
      // A redirect is not followed, whatever its Location.
      return const _TicketOutcome(0, null, null);
    }
    String? error;
    String? ticket;
    var bearerRequired = false;
    try {
      final body = jsonDecode(utf8.decode(response.bodyBytes));
      if (body is Map<String, dynamic>) {
        final fromBridge =
            body[ConsoleAgentsBridgeContract.viaKey] ==
            ConsoleAgentsBridgeContract.viaMarker;
        final t = body['ticket'];
        // On the bridge only the plugin mints tickets.
        if (t is String && t.isNotEmpty && (!_target.bridge || fromBridge)) {
          ticket = t;
        }
        final e = body['error'];
        if (e is String) error = e;
        // Only the plugin itself says «this sign-in cannot reach agents»
        // (a service-mode server that needs the client's bearer).
        bearerRequired = fromBridge && e == 'bearer_required';
      }
    } on Object {
      // Not JSON (a proxy page): the status decides.
    }
    if (response.statusCode == 200 && ticket != null) {
      return _TicketOutcome(200, null, ticket);
    }
    return _TicketOutcome(
      response.statusCode,
      error,
      null,
      bearerRequired: bearerRequired,
    );
  }

  static ConsoleAgentsException _failure(_TicketOutcome o) =>
      ConsoleAgentsException(
        o.bearerRequired
            ? ConsoleAgentsFailureKind.authUnsupported
            : httpFailureKind(o.status, o.error),
      );

  /// Maps an HTTP refusal of `/v1/ws-ticket` or of the `/v1/ws` upgrade
  /// (PROTOCOL §1.1, §1.2; on the bridge also PLUGIN.md §2.2) to a failure
  /// kind.
  static ConsoleAgentsFailureKind httpFailureKind(int status, String? error) =>
      switch (status) {
        401 => ConsoleAgentsFailureKind.authRejected,
        403 => ConsoleAgentsFailureKind.originRefused,
        429 when error == 'too_many_connections' =>
          ConsoleAgentsFailureKind.tooManyConnections,
        429 => ConsoleAgentsFailureKind.rateLimited,
        // The bridge's service behind it: not installed, stopped, untrusted
        // (something else holds its socket), unhealthy, timed out, or the
        // Dashboard runs plugins out of process (no WebSocket).
        502 || 503 || 504 when error != null && error.startsWith('service_') =>
          ConsoleAgentsFailureKind.serviceUnavailable,
        // Personal mode could not start in the Dashboard.
        503 when error == 'personal_unavailable' =>
          ConsoleAgentsFailureKind.serviceUnavailable,
        501 when error == 'isolation_host' =>
          ConsoleAgentsFailureKind.serviceUnavailable,
        503 => ConsoleAgentsFailureKind.identityUnavailable,
        _ => ConsoleAgentsFailureKind.unreachable,
      };

  void close() {
    if (_ownsHttp) _http.close();
  }
}

final class _TicketOutcome {
  const _TicketOutcome(
    this.status,
    this.error,
    this.ticket, {
    this.bearerRequired = false,
  });
  final bool bearerRequired;
  final int status;
  final String? error;
  final String? ticket;
}
