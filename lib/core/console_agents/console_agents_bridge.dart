// Detection of the Hermes Dashboard bridge to Console Agents (plugin
// `console-agents`, PLUGIN.md §2.1 and §2.5 step 1): `GET /v1/status` on the
// Dashboard's own origin, with the sign-in the app already sends there
// ([AgentsDashboardRequest]; without one, the injected Bearer).
//
// That GET carries the Bearer, so it is gated exactly like a ticket POST
// (`ConsoleAgentsTicketIssuer.issue`): the path must be one the Bearer may
// travel on (TLS, loopback, or Tailscale with the tunnel up) before the
// Bearer is asked for, again right before the GET, before a refresh after a
// 401, and right before the retried GET. A redirect is never followed, so
// the Bearer reaches no other origin; a 3xx reads as [unknown], never as
// «absent». The answer is classified strictly: only Hermes' 404 without the
// plugin's `via` marker means «absent», and only a 200 whose JSON carries
// that marker is the plugin speaking. `detail` (English, for logs) is never
// kept: the screens translate by `service`.
//
// Nothing here logs; no exception text leaves this file.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show immutable;
import 'package:http/http.dart' as http;

import '../services/origin_bound_http_client.dart';
import 'agents_bearer.dart';
import 'console_agents_bridge_contract.dart';
import 'console_agents_endpoint.dart';
import 'console_agents_errors.dart';

/// Who runs the agents (`mode` of `GET /v1/status`).
enum ConsoleAgentsMode {
  /// The plugin runs them itself, as the Dashboard's account: switched on and
  /// configured from the app.
  personal,

  /// The separately installed system service (a shared server): configured on
  /// the server.
  service;

  static ConsoleAgentsMode of(Object? raw) =>
      raw == 'personal' ? personal : service;
}

/// What `GET /v1/status` said about the bridge.
enum ConsoleAgentsBridgeState {
  /// Hermes' own 404: the plugin is not installed, or not enabled.
  absent,

  /// The plugin answers and its service is not usable (see
  /// [ConsoleAgentsBridgeStatus.service] and `websocket`).
  noService,

  /// The plugin answers, its service is ready and the WebSocket goes
  /// through.
  ready,

  /// The plugin speaks another bridge contract or service protocol.
  unsupported,

  /// This connection has no Bearer the Dashboard accepts on its own (cookie
  /// Webapp login, proxy Basic Auth, no auth): nothing was sent.
  noSignIn,

  /// The Bearer was refused, refreshed once and refused again.
  signInRejected,

  /// The Bearer may not travel to the Dashboard now: nothing was sent.
  insecurePath,

  /// Anything else: network error, timeout, 5xx, a redirect, a 200 that is
  /// not the plugin's. Asked again later.
  unknown,
}

@immutable
final class ConsoleAgentsBridgeStatus {
  const ConsoleAgentsBridgeStatus(
    this.state, {
    this.service,
    this.websocket = true,
    this.mode = ConsoleAgentsMode.service,
    this.statesMode = true,
    this.pluginVersion,
    this.installedVersion,
    this.restartRequired,
    this.features = const [],
  });

  /// `features` of `GET /v1/status` (PROTOCOL §10.1): without `work` the app
  /// hides Hilos. Empty on a plugin up to 1.1.0.
  final List<String> features;

  bool get hasWork => features.contains('work');

  /// `plugin_version` of a plugin answer: the code that is running.
  final String? pluginVersion;

  /// `installed_version`: the plugin on the server's disk.
  final String? installedVersion;

  /// `restart_required`: true when the running code is not the installed
  /// one, so the Dashboard has to be restarted; null when the plugin does
  /// not say.
  final bool? restartRequired;

  /// False for a plugin answer without `mode`: one from before the personal
  /// mode, to be updated.
  final bool statesMode;

  /// `mode` of a plugin answer; a plugin that does not say is the one that
  /// only bridges the system service.
  final ConsoleAgentsMode mode;

  final ConsoleAgentsBridgeState state;

  /// `service` of a plugin answer, else null.
  final ConsoleAgentsBridgeService? service;

  /// `websocket` of a plugin answer: false when the Dashboard runs plugins
  /// out of process (`plugins.isolation: host`), where `service` may still
  /// say `ready`.
  final bool websocket;

  bool get ready => state == ConsoleAgentsBridgeState.ready;

  @override
  String toString() =>
      'ConsoleAgentsBridgeStatus(${state.name}, ${service?.name}, '
      '$websocket, ${mode.name})';
}

/// Asks the bridge at [endpoint] (a [ConsoleAgentsEndpoint.bridge]) for its
/// status. [mayCarry] answers whether the Bearer may travel there right
/// now (`ConsoleAgentsEndpoint.mayCarryCredentials`).
Future<ConsoleAgentsBridgeStatus> probeConsoleAgentsBridge({
  required ConsoleAgentsEndpoint endpoint,
  required AgentsBearerProvider bearer,
  required Future<bool> Function() mayCarry,
  AgentsDashboardRequest? dashboard,
  http.Client? httpClient,
  Duration timeout = const Duration(seconds: 8),
}) async {
  assert(endpoint.bridge, 'only a bridge endpoint has /v1/status');
  const noPath = ConsoleAgentsBridgeStatus(
    ConsoleAgentsBridgeState.insecurePath,
  );
  final client = OriginBoundHttpClient(httpClient);
  try {
    if (!await mayCarry()) return noPath;
    if (dashboard != null) {
      return await _probeThroughDashboard(
        endpoint,
        dashboard,
        mayCarry,
        timeout,
      );
    }
    final first = await _bearer(bearer, forceRefresh: false);
    if (first == null) {
      return const ConsoleAgentsBridgeStatus(ConsoleAgentsBridgeState.noSignIn);
    }
    if (!await mayCarry()) return noPath;
    final answer = await _get(client, endpoint.status, first, timeout);
    if (answer.status != 401) return _classify(answer);
    // A 401 is Hermes' (the plugin never answers /v1/status with one): the
    // Bearer expired. Refresh once, as for any Hermes route.
    if (!await mayCarry()) return noPath;
    final fresh = await _bearer(bearer, forceRefresh: true);
    if (fresh == null) {
      return const ConsoleAgentsBridgeStatus(
        ConsoleAgentsBridgeState.signInRejected,
      );
    }
    if (!await mayCarry()) return noPath;
    final retry = await _get(client, endpoint.status, fresh, timeout);
    if (retry.status == 401) {
      return const ConsoleAgentsBridgeStatus(
        ConsoleAgentsBridgeState.signInRejected,
      );
    }
    return _classify(retry);
  } on Object {
    return const ConsoleAgentsBridgeStatus(ConsoleAgentsBridgeState.unknown);
  } finally {
    if (httpClient == null) client.close();
  }
}

/// `GET /v1/status` with the Dashboard's ordinary sign-in. The requester
/// renews and resends after a 401 itself, so a 401 here is final.
Future<ConsoleAgentsBridgeStatus> _probeThroughDashboard(
  ConsoleAgentsEndpoint endpoint,
  AgentsDashboardRequest send,
  Future<bool> Function() mayCarry,
  Duration timeout,
) async {
  final http.Response? response;
  try {
    response = await send(
      'GET',
      endpoint.status,
      mayCarry: mayCarry,
    ).timeout(timeout);
  } on ConsoleAgentsException catch (error) {
    return ConsoleAgentsBridgeStatus(
      error.kind == ConsoleAgentsFailureKind.authRejected
          ? ConsoleAgentsBridgeState.signInRejected
          : ConsoleAgentsBridgeState.unknown,
    );
  }
  if (response == null) {
    return const ConsoleAgentsBridgeStatus(
      ConsoleAgentsBridgeState.insecurePath,
    );
  }
  final answer = _answerOf(response);
  final body = answer.body;
  if (answer.status == 401) {
    final needsBearer =
        body is Map<String, dynamic> &&
        body[ConsoleAgentsBridgeContract.viaKey] ==
            ConsoleAgentsBridgeContract.viaMarker &&
        body['error'] == 'bearer_required';
    return ConsoleAgentsBridgeStatus(
      needsBearer
          ? ConsoleAgentsBridgeState.noSignIn
          : ConsoleAgentsBridgeState.signInRejected,
    );
  }
  return _classify(answer);
}

_Answer _answerOf(http.Response response) {
  Object? body;
  try {
    body = jsonDecode(utf8.decode(response.bodyBytes));
  } on Object {
    body = null;
  }
  return _Answer(response.statusCode, body);
}

/// A short version string, or null for anything else.
String? _version(Object? raw) =>
    raw is String && RegExp(r'^[0-9A-Za-z.+_-]{1,32}$').hasMatch(raw)
    ? raw
    : null;

Future<String?> _bearer(
  AgentsBearerProvider provider, {
  required bool forceRefresh,
}) async {
  final token = await provider(forceRefresh: forceRefresh);
  return token == null || token.isEmpty ? null : token;
}

final class _Answer {
  const _Answer(this.status, this.body);
  final int status;
  final Object? body;
}

Future<_Answer> _get(
  http.Client client,
  Uri url,
  String bearer,
  Duration timeout,
) async {
  final request = http.Request('GET', url)
    ..followRedirects = false
    ..headers.addAll({
      'Authorization': 'Bearer $bearer',
      'Accept': 'application/json',
    });
  final http.Response response;
  try {
    response = await client
        .send(request)
        .then(http.Response.fromStream)
        .timeout(timeout);
  } on Object {
    // The exception text may hold the request; it is not passed on.
    return const _Answer(0, null);
  }
  return _answerOf(response);
}

ConsoleAgentsBridgeStatus _classify(_Answer answer) {
  final body = answer.body;
  final fromPlugin =
      body is Map<String, dynamic> &&
      body[ConsoleAgentsBridgeContract.viaKey] ==
          ConsoleAgentsBridgeContract.viaMarker;
  if (answer.status == 404) {
    // Hermes' «Not Found» / «Plugin not found», never the plugin's.
    return ConsoleAgentsBridgeStatus(
      fromPlugin
          ? ConsoleAgentsBridgeState.unknown
          : ConsoleAgentsBridgeState.absent,
    );
  }
  if (answer.status != 200 || !fromPlugin) {
    return const ConsoleAgentsBridgeStatus(ConsoleAgentsBridgeState.unknown);
  }
  final map = body;
  if (map['bridge'] != ConsoleAgentsBridgeContract.bridgeVersion ||
      map['protocol'] != ConsoleAgentsBridgeContract.protocolVersion) {
    return ConsoleAgentsBridgeStatus(
      ConsoleAgentsBridgeState.unsupported,
      mode: ConsoleAgentsMode.of(map['mode']),
      statesMode: map['mode'] is String,
      pluginVersion: _version(map['plugin_version']),
      installedVersion: _version(map['installed_version']),
      restartRequired: _flag(map['restart_required']),
    );
  }
  final service = ConsoleAgentsBridgeService.of(map['service']);
  final websocket = map['websocket'] == true;
  final ready =
      map['ready'] == true &&
      service == ConsoleAgentsBridgeService.ready &&
      websocket;
  return ConsoleAgentsBridgeStatus(
    ready ? ConsoleAgentsBridgeState.ready : ConsoleAgentsBridgeState.noService,
    service: service,
    websocket: websocket,
    mode: ConsoleAgentsMode.of(map['mode']),
    statesMode: map['mode'] is String,
    pluginVersion: _version(map['plugin_version']),
    installedVersion: _version(map['installed_version']),
    restartRequired: _flag(map['restart_required']),
    features: [
      if (map['features'] case final List<Object?> words)
        for (final word in words)
          if (word is String) word,
    ],
  );
}

bool? _flag(Object? raw) => raw is bool ? raw : null;
