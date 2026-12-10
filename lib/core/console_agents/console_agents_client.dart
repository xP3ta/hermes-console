// WebSocket JSON-RPC client of Console Agents (PROTOCOL §1–§3), one per
// connection and shared by every screen: a socket per screen would run into
// the service's 8 sockets per identity (§8).
//
// Reused from the Hermes gateway client: [JsonRpcWireDecoder] (same frame
// grammar, `PROTOCOL.md` §2 «misma forma que el gateway de Hermes») and
// [GatewayReconnectBackoff]. Request ids are integers, as that decoder
// requires.
//
// Lifecycle:
// - [start] connects: ticket (`console_agents_auth.dart`) → `GET
//   /v1/ws?ticket=` → `gateway.ready` (protocol must be 1) → `hello`.
// - `heartbeat:true` → `gateway.ping` every 15 s; a ping without answer
//   drops the socket.
// - Where: [ConsoleAgentsClient.resolveEndpoint] is asked before every
//   attempt (the hub's detection: a typed URL, the Hermes Dashboard bridge
//   of PLUGIN.md, or the derived port). On the bridge the ticket rides in
//   the `X-Console-Agents-Ticket` header of the upgrade, not in its query.
//   No upgrade follows a redirect ([NoRedirectHttpClient]).
// - Close 4401 (token expiry or the 15-minute socket life, §1.3) → new
//   ticket with the current Bearer and reconnect at once. The Bearer is only
//   refreshed when the ticket endpoint answers 401, so the 15-minute cadence
//   of loopback mode does not refresh anything.
// - Any other drop → [GatewayReconnectBackoff].
// - Terminal failures (no usable Bearer, Bearer refused after a refresh,
//   another protocol, bad URL, Origin refused) stop until [reconnect].
// - Every ready socket bumps [ConsoleAgentsStatus.generation]; thread
//   controllers resume their session on it.
// - [readOnly] (a read-only connection, 1.5.0 review 1 finding 3): deny by
//   default. Only the methods in [ConsoleAgentsClient.readMethods] reach the
//   wire; anything else fails with [ConsoleAgentsReadOnly] before a frame is
//   written. `session.resume` is not a read: it starts the agent when it is
//   not running (PROTOCOL §3), so a read-only thread reads its history.
//
// Privacy: nothing here logs. The ticket lives in a local variable and in
// the upgrade URI handed to the channel factory; transport exceptions are
// mapped to [ConsoleAgentsException] without their text, because dart:io
// writes the upgrade URI (with `?ticket=`) into it.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show WebSocketException;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../services/json_rpc_wire.dart';
import '../services/no_redirect_http_client.dart';
import '../services/screen_read_timing.dart';
import '../services/tui_gateway_client.dart' show GatewayReconnectBackoff;
import 'agents_bearer.dart';
import 'console_agents_auth.dart';
import 'console_agents_endpoint.dart';
import '../theme/pacing.dart';
import 'console_agents_errors.dart';
import 'console_agents_models.dart';

/// Opens the socket for an upgrade URI with [headers]: none on the service's
/// own listener (the ticket is in the query), the ticket header on the
/// Dashboard bridge. Tests inject one; the default adds nothing else (no
/// `Origin`, PROTOCOL §1.3) and never follows a redirect.
typedef ConsoleAgentsChannelFactory =
    WebSocketChannel Function(Uri uri, Map<String, String> headers);

/// Where to connect, asked before every connection attempt (the hub's
/// detection: a typed URL, the Dashboard bridge or the derived port).
/// Throws [ConsoleAgentsException] when there is nowhere to go now; nothing
/// is sent then.
typedef ConsoleAgentsEndpointResolver =
    Future<ConsoleAgentsEndpoint> Function();

enum ConsoleAgentsConnectionState {
  /// [ConsoleAgentsClient.start] not called yet, or [ConsoleAgentsClient.stop].
  idle,
  connecting,
  ready,

  /// Lost or refused for a transient reason; a retry is scheduled.
  backingOff,

  /// Refused for a reason only the person can change; see [failure].
  failed,
  disposed,
}

@immutable
final class ConsoleAgentsStatus {
  const ConsoleAgentsStatus(this.state, {this.failure, this.generation = 0});

  final ConsoleAgentsConnectionState state;

  /// Why the last attempt failed (also set while [backingOff]).
  final ConsoleAgentsFailureKind? failure;

  /// Bumped every time a socket becomes ready.
  final int generation;

  bool get ready => state == ConsoleAgentsConnectionState.ready;

  @override
  String toString() =>
      'ConsoleAgentsStatus(${state.name}, ${failure?.name}, $generation)';
}

/// A socket-wide event (no session): `work.changed` and `needs.changed`
/// (PROTOCOL §10.5, §10.7), sent only to a socket that asked to watch.
@immutable
final class ConsoleAgentsGlobalEvent {
  const ConsoleAgentsGlobalEvent(this.type, this.payload);

  final String type;
  final Map<String, dynamic> payload;
}

/// The WebSocket close code of PROTOCOL §1.3.
const int consoleAgentsCloseExpired = 4401;

/// The Dashboard bridge's close code for a service that went away
/// (PLUGIN.md §2.3).
const int consoleAgentsCloseServiceUnavailable = 4503;

/// Personal mode's close code, with [consoleAgentsReasonPluginDisabled], when
/// the plugin is switched off in the Dashboard (PROTOCOL §9.5). The bridge
/// uses the same code for a refused `Origin`, with another reason.
const int consoleAgentsClosePluginDisabled = 4403;
const String consoleAgentsReasonPluginDisabled = 'plugin disabled';

class ConsoleAgentsClient {
  /// Exactly one of [endpoint] (fixed) and [resolveEndpoint] (decided per
  /// attempt).
  ConsoleAgentsClient({
    ConsoleAgentsEndpoint? endpoint,
    ConsoleAgentsEndpointResolver? resolveEndpoint,
    required AgentsBearerProvider bearer,
    AgentsDashboardRequest? dashboard,
    http.Client? httpClient,
    ConsoleAgentsChannelFactory? channelFactory,
    GatewayReconnectBackoff? backoff,
    this.pingInterval = const Duration(seconds: 15),
    this.requestTimeout = const Duration(seconds: 30),
    this.readyTimeout = const Duration(seconds: 10),
    // Growing waits, as the plugin asks (PROTOCOL §10.19, «Concurrencia»):
    // a thread with many agents resuming at once may be answered
    // `rate_limited` and must back off, not give up.
    this.rateLimitDelays = HermesPacing.rateLimitRetries,
    this.readOnly = false,
  }) : assert(
         (endpoint == null) != (resolveEndpoint == null),
         'give an endpoint or a resolver',
       ),
       _resolveEndpoint = resolveEndpoint ?? (() async => endpoint!),
       _newIssuer = ((target) => ConsoleAgentsTicketIssuer(
         endpoint: target,
         bearer: bearer,
         dashboard: dashboard,
         httpClient: httpClient,
       )),
       _channelFactory = channelFactory ?? _defaultChannel,
       _backoff = backoff ?? GatewayReconnectBackoff();

  final ConsoleAgentsEndpointResolver _resolveEndpoint;

  /// A ticket issuer for an endpoint, with this client's Bearer and HTTP
  /// client.
  final ConsoleAgentsTicketIssuer Function(ConsoleAgentsEndpoint) _newIssuer;

  /// The issuer of the endpoint last connected to (one per endpoint: the
  /// bridge and a typed URL are different ticket endpoints).
  ConsoleAgentsTicketIssuer? _issuer;
  final ConsoleAgentsChannelFactory _channelFactory;
  final GatewayReconnectBackoff _backoff;
  final Duration pingInterval;
  final Duration requestTimeout;
  final Duration readyTimeout;

  /// Waits before re-sending a request the service answered `rate_limited`
  /// (not executed, so safe to send again). One retry per entry.
  final List<Duration> rateLimitDelays;

  /// The connection is read-only: only [readMethods] are sent.
  final bool readOnly;

  /// What a read-only connection may send: the handshake, the heartbeat and
  /// reads that neither start an agent nor change anything on the server.
  /// Everything else (create, resume, send, stop, model, approvals, rename,
  /// close, delete, detach, and any method added later) is refused.
  static const Set<String> readMethods = {
    'hello',
    'gateway.ping',
    'agents.list',
    'roots.list',
    'dirs.list',
    'settings.get',
    'session.list',
    'session.history',
    // PROTOCOL §10 reads (`watch` only subscribes this socket).
    'work.list',
    'work.get',
    'needs.list',
    'bots.status',
    'hosts.list',
    'issues.list',
    'issues.view',
    'forges.status',
    'usage.get',
    'external.list',
    // §10.9 / §10.17 / §10.19 reads.
    'work.files',
    'subagent.list',
    'subagent.tail',
    'repos.clone.status',
    // The owner's repositories (word `repos`; placeholder until the plugin
    // names it).
    'repos.list',
    // §10.22 reads.
    'prs.files',
    'prs.diff',
  };

  /// `work.git` mixes reads and writes: only these ops are reads.
  static const Set<String> _readGitOps = {'list', 'diff'};

  bool _refused(String method, [Map<String, dynamic>? params]) {
    if (!readOnly) return false;
    if (method == 'work.git') return !_readGitOps.contains(params?['op']);
    return !readMethods.contains(method);
  }

  /// The `features` words (§10.1) a call of §10 needs besides `work`: the
  /// method's own word and the words of the later params it carries (a
  /// `work.add_agent` with an `account` needs both `work_add_agent` and
  /// `accounts`). Empty for a call of §3/§9.
  static List<String> _featuresOf(String method, Map<String, dynamic>? params) {
    final prefix = method.split('.').first;
    final String? own = switch (method) {
      'work.add_agent' => 'work_add_agent',
      'work.files' => 'host_files',
      'work.shell' => 'host_shell',
      'work.terminal' => 'work_terminal',
      'work.retry' => 'work_retry',
      'prs.files' || 'prs.diff' => 'pr_files',
      'repos.list' => 'repos',
      'session.set_permissions' => 'session_permissions',
      'session.list' when params?['work'] != null => 'work',
      _ => switch (prefix) {
        'work' => 'work',
        'needs' => 'needs',
        'bots' => 'bots',
        'hosts' => 'hosts',
        'issues' || 'prs' => 'issues',
        'forges' => 'forges',
        'usage' => 'usage',
        'external' => 'external',
        'subagent' => 'helpers',
        'repos' => 'clone',
        'attachments' => 'work_attachments',
        'webhooks' => 'webhooks_update',
        _ => null,
      },
    };
    final words = <String>{
      ?own,
      if (method == 'work.stop' && params?['target'] != null) 'helpers',
      if (method == 'usage.get' && params?['tree'] != null) 'helpers',
      if (method == 'session.detach' && params?['subscription'] != null)
        'subscriptions',
      if ((method == 'work.send' || method == 'work.create') &&
          params?['attachments'] != null)
        'work_attachments',
      if (method == 'issues.list' && params?['filter'] == 'closed')
        'issues_closed',
      // A forge call that names its repository (`owner/name`) instead of a
      // folder or a thread.
      if ((prefix == 'issues' || prefix == 'prs') && params?['repo'] != null)
        'repos',
      if ((prefix == 'issues' || prefix == 'prs') && params?['work'] != null)
        'forges_work',
      if (_carriesAccount(method, params)) 'accounts',
      if (method == 'session.create' && params?['resume'] != null) 'external',
      if (method == 'session.create' &&
          (params?['permissions'] != null || params?['confirm_full'] != null))
        'session_permissions',
    };
    return words.toList(growable: false);
  }

  /// A Console Code account is asked for (§10.20).
  static bool _carriesAccount(String method, Map<String, dynamic>? params) {
    bool inAgents(Object? agents) =>
        agents is List && agents.any((a) => a is Map && a['account'] != null);
    return switch (method) {
      'work.add_agent' || 'session.create' => params?['account'] != null,
      'work.create' => inAgents(params?['agents']),
      'work.confirm' => inAgents(
        params?['edits'] is Map ? (params!['edits'] as Map)['agents'] : null,
      ),
      _ => false,
    };
  }

  Set<String> _features = const {};

  /// What the server announced on the last ready socket; kept while it
  /// reconnects, so nothing appears and disappears on a dropped network.
  Set<String> get features => _features;

  /// Whether the server has Hilos and, if given, [word] too (§10.1: without
  /// `work` nothing of §10 may be called).
  bool supports([String word = 'work']) =>
      _features.contains('work') && _features.contains(word);

  final StreamController<ConsoleAgentsGlobalEvent> _globalEvents =
      StreamController<ConsoleAgentsGlobalEvent>.broadcast(sync: true);

  /// Socket-wide events after the handshake.
  Stream<ConsoleAgentsGlobalEvent> get globalEvents => _globalEvents.stream;

  /// The upgrade never follows a redirect (1.5.0 detect review 1, finding
  /// 1): dart:io would repeat it at the `Location`, on any origin, with
  /// every header but `Authorization`/`Cookie`, so the bridge's ticket
  /// header would reach that origin unspent. A 3xx is a failed handshake
  /// ([_upgradeFailure]: `unreachable`). The client is the upgrade's own and
  /// is closed once the handshake settles: on success the socket has left
  /// its pool; on failure or timeout `force` aborts a connect in flight.
  static WebSocketChannel _defaultChannel(
    Uri uri,
    Map<String, String> headers,
  ) {
    final client = NoRedirectHttpClient();
    final channel = IOWebSocketChannel.connect(
      uri,
      headers: headers.isEmpty ? null : headers,
      connectTimeout: const Duration(seconds: 10),
      customClient: client,
    );
    // Both callbacks: an unlistened error future would be uncaught.
    channel.ready.then<void>(
      (_) => client.close(),
      onError: (Object _) => client.close(force: true),
    );
    return channel;
  }

  /// The endpoint of the last connection attempt; null before the first.
  ConsoleAgentsEndpoint? get endpoint => _issuer?.endpoint;

  ConsoleAgentsTicketIssuer _issuerFor(ConsoleAgentsEndpoint endpoint) {
    final current = _issuer;
    if (current != null && identical(current.endpoint, endpoint)) {
      return current;
    }
    current?.close();
    return _issuer = _newIssuer(endpoint);
  }

  final ValueNotifier<ConsoleAgentsStatus> _status = ValueNotifier(
    const ConsoleAgentsStatus(ConsoleAgentsConnectionState.idle),
  );
  ValueListenable<ConsoleAgentsStatus> get status => _status;

  final StreamController<AgentEvent> _events =
      StreamController<AgentEvent>.broadcast(sync: true);

  /// Session events of every subscribed session, in arrival order.
  Stream<AgentEvent> get events => _events.stream;

  ConsoleAgentsHello? _hello;
  ConsoleAgentsHello? get hello => _hello;

  /// UTF-8 bytes `session.send` accepts (`hello.limits.max_text_bytes`).
  int get maxTextBytes =>
      _hello?.maxTextBytes ?? consoleAgentsDefaultMaxTextBytes;

  WebSocketChannel? _channel;
  StreamSubscription<Object?>? _sub;
  Timer? _pingTimer;
  Timer? _retryTimer;
  DateTime? _openedAt;
  int _nextId = 1;
  int _socketToken = 0;
  bool _wanted = false;
  bool _expiredRetried = false;
  final Map<int, _Pending> _pending = {};
  Completer<void>? _readyWaiter;
  Completer<Map<String, dynamic>>? _handshake;
  Future<bool>? _probeInFlight;

  // ---------------------------------------------------------------- lifecycle

  /// Connects (idempotent) and keeps reconnecting until [stop].
  void start() {
    if (_status.value.state == ConsoleAgentsConnectionState.disposed) return;
    _wanted = true;
    final s = _status.value.state;
    // A plugin that was off may have been switched on since.
    if (s == ConsoleAgentsConnectionState.idle ||
        (s == ConsoleAgentsConnectionState.failed &&
            _status.value.failure == ConsoleAgentsFailureKind.pluginDisabled)) {
      unawaited(_connect());
    }
  }

  /// After a terminal failure (or to skip a backoff wait): try now.
  void reconnect() {
    if (_status.value.state == ConsoleAgentsConnectionState.disposed) return;
    _wanted = true;
    _retryTimer?.cancel();
    _retryTimer = null;
    _backoff.markHealthy();
    _expiredRetried = false;
    final s = _status.value.state;
    if (s == ConsoleAgentsConnectionState.connecting ||
        s == ConsoleAgentsConnectionState.ready) {
      return;
    }
    unawaited(_connect());
  }

  /// Probes a live socket immediately on foreground resume or network change
  /// so a half-open socket fails promptly instead of waiting for the next
  /// periodic ping, and wakes clients stuck in backoff or `insecurePath`
  /// (CHAT-04).
  Future<bool> probeNow({
    bool resetBackoff = true,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final current = _status.value;
    if (!_wanted || current.state == ConsoleAgentsConnectionState.disposed) {
      return false;
    }
    if (current.state == ConsoleAgentsConnectionState.backingOff ||
        (current.state == ConsoleAgentsConnectionState.failed &&
            current.failure == ConsoleAgentsFailureKind.insecurePath)) {
      if (resetBackoff) reconnect();
      return false;
    }
    if (current.state != ConsoleAgentsConnectionState.ready) {
      return false;
    }
    final existing = _probeInFlight;
    if (existing != null) return existing;
    final token = _socketToken;
    final future = _runProbe(token, timeout);
    _probeInFlight = future;
    return future.whenComplete(() {
      if (identical(_probeInFlight, future)) _probeInFlight = null;
    });
  }

  Future<bool> _runProbe(int token, Duration timeout) async {
    try {
      await _send('gateway.ping', null, timeout: timeout);
      return token == _socketToken &&
          _status.value.state == ConsoleAgentsConnectionState.ready;
    } on ConsoleAgentsRpcException {
      // Any JSON-RPC reply over the socket proves the peer is reachable.
      return token == _socketToken &&
          _status.value.state == ConsoleAgentsConnectionState.ready;
    } on Object {
      if (token == _socketToken) {
        final channel = _channel;
        if (channel != null) unawaited(_closeQuietly(channel));
        _onSocketGone(token);
      }
      return false;
    }
  }

  /// Closes the socket and stays idle. Pending requests fail with
  /// [ConsoleAgentsDisconnected].
  Future<void> stop() async {
    _wanted = false;
    _expiredRetried = false;
    _retryTimer?.cancel();
    _retryTimer = null;
    await _dropSocket();
    if (_status.value.state != ConsoleAgentsConnectionState.disposed) {
      _setStatus(ConsoleAgentsConnectionState.idle);
    }
  }

  Future<void> dispose() async {
    await stop();
    _status.value = ConsoleAgentsStatus(
      ConsoleAgentsConnectionState.disposed,
      generation: _status.value.generation,
    );
    _failReadyWaiter();
    await _events.close();
    await _globalEvents.close();
    _issuer?.close();
    _issuer = null;
  }

  void _setStatus(
    ConsoleAgentsConnectionState state, {
    ConsoleAgentsFailureKind? failure,
    bool bump = false,
  }) {
    if (_status.value.state == ConsoleAgentsConnectionState.disposed) return;
    final generation = _status.value.generation + (bump ? 1 : 0);
    _status.value = ConsoleAgentsStatus(
      state,
      failure: failure,
      generation: generation,
    );
    if (state == ConsoleAgentsConnectionState.ready) {
      final waiter = _readyWaiter;
      _readyWaiter = null;
      if (waiter != null && !waiter.isCompleted) waiter.complete();
    } else if (state == ConsoleAgentsConnectionState.failed ||
        state == ConsoleAgentsConnectionState.idle) {
      _failReadyWaiter();
    }
  }

  void _failReadyWaiter() {
    final waiter = _readyWaiter;
    _readyWaiter = null;
    if (waiter != null && !waiter.isCompleted) {
      waiter.completeError(
        ConsoleAgentsException(
          _status.value.failure ?? ConsoleAgentsFailureKind.unreachable,
        ),
      );
    }
  }

  Future<void> _connect() async {
    if (!_wanted) return;
    final token = ++_socketToken;
    _setStatus(ConsoleAgentsConnectionState.connecting);
    try {
      final endpoint = await _resolveEndpoint();
      if (!_alive(token)) return;
      final issuer = _issuerFor(endpoint);
      final ticket = await issuer.issue();
      if (!_alive(token)) return;
      // The ticket is as good as the Bearer for 30 s: the tunnel may have
      // dropped while it was being bought (review 2, finding B).
      await issuer.requireCredentialPath();
      if (!_alive(token)) return;
      WebSocketChannel? opened;
      final WebSocketChannel channel;
      try {
        channel = opened = _channelFactory(
          endpoint.webSocket(ticket),
          endpoint.upgradeHeaders(ticket),
        );
        await channel.ready.timeout(readyTimeout);
      } on Object catch (error) {
        // A socket that missed the ready timeout may still finish its
        // upgrade later: close it, or it holds one of the server's slots.
        if (opened != null) unawaited(_closeQuietly(opened));
        throw ConsoleAgentsException(
          _upgradeFailure(error, bridge: endpoint.bridge),
        );
      }
      if (!_alive(token)) {
        unawaited(_closeQuietly(channel));
        return;
      }
      _channel = channel;
      final readyEvent = Completer<Map<String, dynamic>>();
      _handshake = readyEvent;
      _sub = channel.stream.listen(
        (raw) => _onFrame(raw, readyEvent),
        onError: (Object _) => _onSocketGone(token),
        onDone: () => _onSocketGone(token),
        cancelOnError: true,
      );
      final Map<String, dynamic> ready;
      try {
        ready = await readyEvent.future.timeout(readyTimeout);
      } on TimeoutException {
        throw const ConsoleAgentsException(
          ConsoleAgentsFailureKind.unreachable,
        );
      }
      if (!_alive(token)) return;
      if (ready['protocol'] != consoleAgentsProtocol) {
        throw const ConsoleAgentsException(
          ConsoleAgentsFailureKind.unsupportedVersion,
        );
      }
      final helloRaw = await _send('hello', null, timeout: readyTimeout);
      if (!_alive(token)) return;
      final hello = ConsoleAgentsHello.fromJson(AgentWire.map(helloRaw));
      if (hello.protocol != 0 && hello.protocol != consoleAgentsProtocol) {
        throw const ConsoleAgentsException(
          ConsoleAgentsFailureKind.unsupportedVersion,
        );
      }
      _hello = hello;
      _features = {
        ...hello.features.isNotEmpty
            ? hello.features
            : [
                for (final f in AgentWire.list(ready['features']))
                  if (f is String) f,
              ],
      };
      _handshake = null;
      _openedAt = DateTime.now();
      if (ready['heartbeat'] == true) _startPing(token);
      _setStatus(ConsoleAgentsConnectionState.ready, bump: true);
    } on ConsoleAgentsException catch (error) {
      if (!_alive(token)) return;
      await _dropSocket();
      _afterFailure(error.kind);
    } on Object {
      if (!_alive(token)) return;
      await _dropSocket();
      _afterFailure(ConsoleAgentsFailureKind.unreachable);
    }
  }

  bool _alive(int token) =>
      _wanted &&
      token == _socketToken &&
      _status.value.state != ConsoleAgentsConnectionState.disposed;

  void _afterFailure(ConsoleAgentsFailureKind kind) {
    final failure = ConsoleAgentsException(kind);
    if (!failure.transient) {
      _setStatus(ConsoleAgentsConnectionState.failed, failure: kind);
      return;
    }
    _setStatus(ConsoleAgentsConnectionState.backingOff, failure: kind);
    _scheduleRetry(_backoff.nextDelay());
  }

  void _scheduleRetry(Duration delay) {
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, () {
      _retryTimer = null;
      if (_wanted) unawaited(_connect());
    });
  }

  /// The upgrade failed. dart:io puts the URI, ticket included, in the
  /// exception text; only the HTTP status is read out of it, here, and the
  /// text is dropped.
  static ConsoleAgentsFailureKind _upgradeFailure(
    Object error, {
    required bool bridge,
  }) {
    if (error is TimeoutException) return ConsoleAgentsFailureKind.unreachable;
    final inner = error is WebSocketChannelException ? error.inner : error;
    int? status = inner is WebSocketException ? inner.httpStatusCode : null;
    if (status == null) {
      final match = RegExp(
        r'status code:?\s*(\d{3})',
        caseSensitive: false,
      ).firstMatch(error.toString());
      status = match == null ? null : int.tryParse(match.group(1)!);
    }
    return switch (status) {
      // A refused ticket (spent or expired) is not a refused Bearer: a new
      // ticket is the answer, and the ticket endpoint checks the Bearer.
      401 => ConsoleAgentsFailureKind.unreachable,
      // On the bridge a refused handshake is Hermes' (PLUGIN.md §2.3): the
      // plugin was disabled after the ticket, or Host/Origin; the next
      // attempt asks for a ticket again, which tells.
      403 when bridge => ConsoleAgentsFailureKind.unreachable,
      403 => ConsoleAgentsFailureKind.originRefused,
      // The body (`too_many_connections` or `rate_limited`) is not readable
      // here; both mean «wait».
      429 => ConsoleAgentsFailureKind.tooManyConnections,
      503 => ConsoleAgentsFailureKind.identityUnavailable,
      _ => ConsoleAgentsFailureKind.unreachable,
    };
  }

  void _onSocketGone(int token) {
    if (token != _socketToken) return;
    if (_status.value.state != ConsoleAgentsConnectionState.ready) {
      // Lost during the handshake: fail what it waits for, and _connect
      // drops the socket and schedules the retry.
      final handshake = _handshake;
      if (handshake != null && !handshake.isCompleted) {
        handshake.completeError(
          const ConsoleAgentsException(ConsoleAgentsFailureKind.unreachable),
        );
      }
      _failPending();
      return;
    }
    final channel = _channel;
    final code = channel?.closeCode;
    final reason = channel?.closeReason;
    final openedFor = _openedAt == null
        ? Duration.zero
        : DateTime.now().difference(_openedAt!);
    unawaited(_dropSocket());
    if (!_wanted ||
        _status.value.state == ConsoleAgentsConnectionState.disposed) {
      return;
    }
    if (openedFor >= GatewayReconnectBackoff.stableOpenInterval) {
      _backoff.markHealthy();
      _expiredRetried = false;
    }
    if (code == consoleAgentsCloseExpired && !_expiredRetried) {
      // PROTOCOL §1.3: new ticket and reconnect; no wait on the first expiry
      // after a healthy session. Consecutive immediate 4401 closes fall through
      // to capped exponential backoff (CHAT-03).
      _expiredRetried = true;
      _setStatus(ConsoleAgentsConnectionState.connecting);
      unawaited(_connect());
      return;
    }
    if (code == consoleAgentsClosePluginDisabled &&
        reason == consoleAgentsReasonPluginDisabled) {
      // Retrying cannot help until someone switches it on.
      _setStatus(
        ConsoleAgentsConnectionState.failed,
        failure: ConsoleAgentsFailureKind.pluginDisabled,
      );
      return;
    }
    _setStatus(
      ConsoleAgentsConnectionState.backingOff,
      // The bridge closes with 4503 when its service went away (PLUGIN.md
      // §2.3): back off; the hub asks `/v1/status` again before a screen
      // reconnects.
      failure: code == consoleAgentsCloseServiceUnavailable
          ? ConsoleAgentsFailureKind.serviceUnavailable
          : ConsoleAgentsFailureKind.unreachable,
    );
    _scheduleRetry(_backoff.nextDelay());
  }

  Future<void> _dropSocket() async {
    _socketToken++;
    _pingTimer?.cancel();
    _pingTimer = null;
    _openedAt = null;
    final sub = _sub;
    _sub = null;
    final channel = _channel;
    _channel = null;
    _handshake = null;
    _failPending();
    await sub?.cancel();
    if (channel != null) await _closeQuietly(channel);
  }

  void _failPending() {
    final pending = Map.of(_pending);
    _pending.clear();
    for (final p in pending.values) {
      p.timer?.cancel();
      if (!p.completer.isCompleted) {
        p.completer.completeError(ConsoleAgentsDisconnected(p.method));
      }
    }
  }

  static Future<void> _closeQuietly(WebSocketChannel channel) async {
    try {
      await channel.sink.close().timeout(const Duration(seconds: 1));
    } on Object {
      // Already gone.
    }
  }

  void _startPing(int token) {
    _pingTimer?.cancel();
    _pingTimer = Timer.periodic(pingInterval, (_) async {
      if (token != _socketToken) return;
      try {
        await _send('gateway.ping', null, timeout: pingInterval);
      } on Object {
        // No answer in time (or the send failed). If nothing replaced this
        // socket meanwhile, it is dead even if TCP has not noticed: drop it
        // and reconnect. A replaced socket already moved the token.
        if (token == _socketToken) {
          final channel = _channel;
          if (channel != null) unawaited(_closeQuietly(channel));
          _onSocketGone(token);
        }
      }
    });
  }

  // ------------------------------------------------------------------ frames

  void _onFrame(Object? raw, Completer<Map<String, dynamic>> readyEvent) {
    final JsonRpcWireFrame? frame;
    try {
      frame = JsonRpcWireDecoder.decodeTransportFrame(
        raw,
        replayCapable: false,
      );
    } on Object {
      return; // A malformed frame is dropped, not fatal.
    }
    switch (frame) {
      case JsonRpcResponseFrame():
        final pending = _pending.remove(frame.id);
        if (pending == null) return;
        pending.timer?.cancel();
        if (pending.completer.isCompleted) return;
        if (frame.hasResult) {
          pending.completer.complete(frame.result);
        } else {
          final error = frame.error ?? const <String, dynamic>{};
          final data = AgentWire.map(error['data']);
          pending.completer.completeError(
            ConsoleAgentsRpcException(
              method: pending.method,
              code: AgentWire.integer(error['code']),
              reason: ConsoleAgentsRpcReason.of(data['reason']),
              message: AgentWire.str(error['message']),
              login: AgentWire.strOrNull(data['login']),
              parent: AgentWire.strOrNull(data['parent']),
              data: data,
            ),
          );
        }
      case JsonRpcEventFrame(:final event):
        switch (event) {
          case GlobalGatewayEvent(:final type, :final payload):
            if (type == 'gateway.ready') {
              if (!readyEvent.isCompleted) readyEvent.complete(payload);
              return;
            }
            if (_globalEvents.isClosed) return;
            _globalEvents.add(ConsoleAgentsGlobalEvent(type, payload));
          case SessionGatewayEvent(
            :final type,
            :final sessionId,
            :final sequence,
            :final payload,
          ):
            if (_events.isClosed) return;
            _events.add(
              AgentEvent(
                sessionId: sessionId,
                seq: sequence ?? 0,
                type: type,
                payload: payload,
              ),
            );
        }
      case JsonRpcNotificationFrame() || JsonRpcServerRequestFrame() || null:
        // PROTOCOL §2: no server→client requests; approvals are events.
        return;
    }
  }

  // ---------------------------------------------------------------- requests

  Future<Object?> _send(
    String method,
    Map<String, dynamic>? params, {
    Duration? timeout,
  }) {
    if (_refused(method, params)) {
      return Future.error(ConsoleAgentsReadOnly(method));
    }
    final channel = _channel;
    if (channel == null) {
      return Future.error(ConsoleAgentsDisconnected(method));
    }
    final id = _nextId++;
    final completer = Completer<Object?>();
    final pending = _Pending(method, completer);
    _pending[id] = pending;
    pending.timer = Timer(timeout ?? requestTimeout, () {
      if (_pending.remove(id) != null && !completer.isCompleted) {
        completer.completeError(ConsoleAgentsDisconnected(method));
      }
    });
    try {
      channel.sink.add(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': id,
          'method': method,
          'params': ?params,
        }),
      );
    } on Object {
      _pending.remove(id);
      pending.timer?.cancel();
      return Future.error(ConsoleAgentsDisconnected(method));
    }
    return completer.future;
  }

  Future<void> _whenReady() {
    final s = _status.value;
    if (s.ready && _channel != null) return Future.value();
    if (s.state == ConsoleAgentsConnectionState.failed) {
      return Future.error(
        ConsoleAgentsException(
          s.failure ?? ConsoleAgentsFailureKind.unreachable,
        ),
      );
    }
    if (s.state == ConsoleAgentsConnectionState.disposed) {
      return Future.error(
        const ConsoleAgentsException(ConsoleAgentsFailureKind.unreachable),
      );
    }
    start();
    final waiter = _readyWaiter ??= Completer<void>();
    return waiter.future.timeout(
      requestTimeout,
      onTimeout: () => throw ConsoleAgentsException(
        _status.value.failure ?? ConsoleAgentsFailureKind.unreachable,
      ),
    );
  }

  /// Sends [method] once the socket is ready. A `rate_limited` answer is
  /// re-sent after each of [rateLimitDelays]; `unauthenticated` (the socket
  /// outlived its token and is about to close with 4401) is re-sent once on
  /// the next socket. Both mean the service did not execute it.
  // `[lecturas]`: from the ask (the wait for the socket included) to the
  // answer, method name only.
  Future<Object?> request(String method, [Map<String, dynamic>? params]) =>
      ScreenReadTiming.wrap(
        ScreenReadTiming.agents(method),
        _request(method, params),
      );

  Future<Object?> _request(String method, Map<String, dynamic>? params) async {
    if (_refused(method, params)) throw ConsoleAgentsReadOnly(method);
    var rateRetries = 0;
    var authRetried = false;
    while (true) {
      await _whenReady();
      final needed = _featuresOf(method, params);
      if (needed.any((word) => !supports(word))) {
        // §10.1: the server does not announce it; nothing is sent. The same
        // answer the service gives an unknown method.
        throw ConsoleAgentsRpcException(
          method: method,
          code: -32601,
          reason: ConsoleAgentsRpcReason.other,
          message: '',
        );
      }
      try {
        return await _send(method, params);
      } on ConsoleAgentsRpcException catch (error) {
        if (error.reason == ConsoleAgentsRpcReason.rateLimited &&
            rateRetries < rateLimitDelays.length) {
          await Future<void>.delayed(rateLimitDelays[rateRetries++]);
          continue;
        }
        if (error.reason == ConsoleAgentsRpcReason.unauthenticated &&
            !authRetried) {
          authRetried = true;
          final generation = _status.value.generation;
          await _nextGeneration(generation);
          continue;
        }
        rethrow;
      }
    }
  }

  Future<void> _nextGeneration(int after) async {
    if (_status.value.generation > after && _status.value.ready) return;
    final done = Completer<void>();
    void listener() {
      final s = _status.value;
      if ((s.generation > after && s.ready) ||
          s.state == ConsoleAgentsConnectionState.failed ||
          s.state == ConsoleAgentsConnectionState.disposed) {
        if (!done.isCompleted) done.complete();
      }
    }

    _status.addListener(listener);
    try {
      await done.future.timeout(requestTimeout, onTimeout: () {});
    } finally {
      _status.removeListener(listener);
    }
  }

  Future<Map<String, dynamic>> _object(
    String method, [
    Map<String, dynamic>? params,
  ]) async => AgentWire.map(await request(method, params));

  // ----------------------------------------------------------------- methods

  /// `agents.list`. Agents with `asks_checked:false` are kept: the screen
  /// shows them with a warning. [refresh] asks the server to ask each agent
  /// again instead of answering from what it remembers (installed, version,
  /// signed in).
  Future<List<ConsoleAgent>> listAgents({bool refresh = false}) async {
    final result = await _object(
      'agents.list',
      refresh ? const {'refresh': true} : null,
    );
    return [
      for (final raw in AgentWire.list(result['agents']))
        ?ConsoleAgent.fromJson(raw),
    ];
  }

  /// `agents.set` (personal mode): switches an agent on or off on the
  /// server. Null when the answer carries no agent.
  Future<ConsoleAgent?> setAgentEnabled(String agent, bool enabled) async {
    final result = await _object('agents.set', {
      'agent': agent,
      'enabled': enabled,
    });
    return ConsoleAgent.fromJson(result['agent']);
  }

  /// `settings.get` (personal mode).
  Future<ConsoleAgentsSettings> getSettings() async =>
      ConsoleAgentsSettings.fromJson(await _object('settings.get'));

  /// `settings.set`: only what is given changes. [clearDefaultCwd] sends
  /// `default_cwd: null`.
  Future<ConsoleAgentsSettings> setSettings({
    AgentPermissions? permissions,
    String? defaultCwd,
    bool clearDefaultCwd = false,
  }) async => ConsoleAgentsSettings.fromJson(
    await _object('settings.set', {
      'permissions': ?permissions?.wire,
      if (clearDefaultCwd) 'default_cwd': null else 'default_cwd': ?defaultCwd,
    }),
  );

  Future<List<String>> listRoots() async {
    final result = await _object('roots.list');
    return [
      for (final r in AgentWire.list(result['roots']))
        if (r is String && r.isNotEmpty) r,
    ];
  }

  /// `dirs.list`: visible subfolders of [path], sorted, at most 1000.
  Future<List<String>> listDirs(String path) async {
    final result = await _object('dirs.list', {'path': path});
    return [
      for (final d in AgentWire.list(result['dirs']))
        if (d is String && d.isNotEmpty) d,
    ];
  }

  /// `session.create`. The caller must already listen to [events]: live
  /// events of the new session can arrive before this answer.
  ///
  /// [account] is a Console Code account (§10.20, word `accounts`); null or
  /// `default` sends nothing (the dashboard's own sign-in).
  Future<({AgentSession session, List<AgentEvent> events})> createSession({
    required String agent,
    required String cwd,
    String? title,
    String? account,
  }) async {
    final generation = _status.value.generation;
    final result = await _object('session.create', {
      'agent': agent,
      'cwd': cwd,
      if (title != null && title.trim().isNotEmpty) 'title': title.trim(),
      if (account != null && account.isNotEmpty && account != 'default')
        'account': account,
    });
    final session = AgentSession.fromJson(result['session']);
    if (session != null) {
      // §10.19: creating a session is also a follow of it.
      final follow = AgentWire.strOrNull(result['subscription']);
      if (follow != null) _createdFollows[session.id] = follow;
      _follows[session.id] = (
        generation: generation,
        answer: Future.value(
          AgentResumeResult(
            session: session,
            events: const [],
            more: false,
            openApprovals: const [],
            running: false,
            subscription: follow,
          ),
        ),
      );
      _followIds[session.id] = follow;
    }
    if (session == null) {
      throw const ConsoleAgentsRpcException(
        method: 'session.create',
        code: -32000,
        reason: ConsoleAgentsRpcReason.internal,
        message: '',
      );
    }
    return (
      session: session,
      events: AgentEvent.storedList(session.id, result['events']),
    );
  }

  /// `session.resume`: this socket follows [session]. The plugin keeps one
  /// follow per session and socket (a new one replaces the old), so the
  /// screens of this client share it: see [followOf].
  Future<AgentResumeResult> resumeSession(
    String session, {
    int afterSeq = 0,
    int? limit,
  }) {
    final generation = _status.value.generation;
    final answer = _resume(session, afterSeq: afterSeq, limit: limit);
    _follows[session] = (generation: generation, answer: answer);
    answer.then<void>(
      (result) {
        if (identical(_follows[session]?.answer, answer)) {
          _followIds[session] = result.subscription;
        }
      },
      onError: (Object _) {
        if (identical(_follows[session]?.answer, answer)) {
          _follows.remove(session);
        }
      },
    );
    return answer;
  }

  /// The follow of [session] this socket has (or is asking for) now, made
  /// by any screen: another screen joins it instead of resuming again, which
  /// would replace it (§10.19) and drop what it had queued. Null when there
  /// is none on the current socket.
  Future<AgentResumeResult>? followOf(String session) {
    final follow = _follows[session];
    if (follow == null || follow.generation != _status.value.generation) {
      return null;
    }
    return follow.answer;
  }

  /// The last screen let [session] go: whether this socket followed it and
  /// the `subscription` of that follow. Forgets both.
  ({bool followed, String? subscription}) forgetFollow(String session) {
    final followed =
        _follows.remove(session) != null || _followIds.containsKey(session);
    return (followed: followed, subscription: _followIds.remove(session));
  }

  Future<AgentResumeResult> _resume(
    String session, {
    required int afterSeq,
    int? limit,
  }) async {
    final result = await _object('session.resume', {
      'session': session,
      'after_seq': afterSeq,
      'limit': ?limit,
    });
    final parsed = AgentSession.fromJson(result['session']);
    if (parsed == null) {
      throw const ConsoleAgentsRpcException(
        method: 'session.resume',
        code: -32000,
        reason: ConsoleAgentsRpcReason.notFound,
        message: '',
      );
    }
    return AgentResumeResult(
      session: parsed,
      events: AgentEvent.storedList(session, result['events']),
      more: AgentWire.boolean(result['more']),
      openApprovals: [
        for (final raw in AgentWire.list(result['open_approvals']))
          ?AgentApprovalRequest.fromJson(raw),
      ],
      running: AgentWire.boolean(result['running']),
      subscription: AgentWire.strOrNull(result['subscription']),
    );
  }

  Future<AgentHistoryPage> history(
    String session, {
    int afterSeq = 0,
    int? limit,
  }) async {
    final result = await _object('session.history', {
      'session': session,
      'after_seq': afterSeq,
      'limit': ?limit,
    });
    return AgentHistoryPage(
      events: AgentEvent.storedList(session, result['events']),
      more: AgentWire.boolean(result['more']),
    );
  }

  final Map<String, int> _sessionHolders = {};

  /// Each session this socket follows (see [followOf]) and the newest
  /// follow's `subscription`.
  final Map<
    String,
    ({int generation, Future<AgentResumeResult> answer})
  >
  _follows = {};
  final Map<String, String?> _followIds = {};

  /// The follow (`subscription`, §10.19) a `session.create` answered, kept
  /// until the screen that created the session takes it.
  final Map<String, String> _createdFollows = {};

  /// The follow [createSession] got for [session], once.
  String? takeCreatedFollow(String session) => _createdFollows.remove(session);

  /// A screen starts following [session] on this shared socket.
  void retainSession(String session) =>
      _sessionHolders[session] = (_sessionHolders[session] ?? 0) + 1;

  /// A screen stops following [session]. True when nobody else on this
  /// client follows it, so `session.detach` may be sent; otherwise detaching
  /// would cut the other screen's events.
  bool releaseSession(String session) {
    final left = (_sessionHolders[session] ?? 1) - 1;
    if (left <= 0) {
      _sessionHolders.remove(session);
      return true;
    }
    _sessionHolders[session] = left;
    return false;
  }

  /// `session.detach`. With [subscription] (a server with `subscriptions`,
  /// §10.19) only that follow ends, so a late detach of an earlier follow
  /// never silences a newer one; the answer says whether it was still on.
  Future<bool> detach(String session, {String? subscription}) async {
    final withId = subscription != null && supports('subscriptions');
    final result = AgentWire.map(
      await request('session.detach', {
        'session': session,
        if (withId) 'subscription': subscription,
      }),
    );
    return result['detached'] is bool ? result['detached'] as bool : true;
  }

  /// `session.send`. [clientId] comes back in `user.message.id`. Refused on
  /// the phone above [maxTextBytes] UTF-8 bytes.
  Future<void> send(String session, String text, {String? clientId}) async {
    final bytes = utf8.encode(text).length;
    if (bytes > maxTextBytes) {
      throw ConsoleAgentsTextTooLarge(bytes, maxTextBytes);
    }
    await request('session.send', {
      'session': session,
      'text': text,
      'id': ?clientId,
    });
  }

  Future<void> stopTurn(String session) async {
    await request('session.stop', {'session': session});
  }

  Future<void> setModel(String session, String model) async {
    await request('session.set_model', {'session': session, 'model': model});
  }

  /// `approval.respond`: only `once` or `deny` exist ([AgentApprovalChoice]).
  Future<void> respondApproval(
    String session,
    String requestId,
    AgentApprovalChoice choice,
  ) async {
    await request('approval.respond', {
      'session': session,
      'request_id': requestId,
      'choice': choice.wire,
    });
  }

  /// `session.list` by `updated_at` desc; [before] is the `updatedAt` of
  /// the last row of the previous page.
  Future<List<AgentSession>> listSessions({
    String? agent,
    String? cwd,
    double? before,
    int? limit,
  }) async {
    final result = await _object('session.list', {
      'agent': ?agent,
      'cwd': ?cwd,
      'before': ?before,
      'limit': ?limit,
    });
    return [
      for (final raw in AgentWire.list(result['sessions']))
        ?AgentSession.fromJson(raw),
    ];
  }

  Future<AgentSession?> rename(String session, String title) async {
    final result = await _object('session.rename', {
      'session': session,
      'title': title,
    });
    return AgentSession.fromJson(result['session']);
  }

  Future<void> closeSession(String session) async {
    await request('session.close', {'session': session});
  }

  Future<void> deleteSession(String session) async {
    await request('session.delete', {'session': session});
  }
}

final class _Pending {
  _Pending(this.method, this.completer);
  final String method;
  final Completer<Object?> completer;
  Timer? timer;
}
