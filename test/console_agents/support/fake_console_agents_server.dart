// A fake Console Agents service (protocol 1, console-agents
// `docs/PROTOCOL.md` at c69e487, plus §10 «Hilos» at harness-plugin
// 89c2ce0) on a real loopback HttpServer: REST
// `POST /v1/ws-ticket`, the `GET /v1/ws?ticket=` upgrade and JSON-RPC over
// a real dart:io WebSocket, the way `test/support/legacy_tui_gateway_server.dart`
// fakes Hermes' gateway.
//
// It keeps per-session event logs with a growing `seq` (deltas are sent but
// not stored, as the service does), one-use tickets, subscriptions per
// socket, open approvals, and records everything a test asserts on: the
// headers of every request, the tickets it minted and every frame received.
//
// With `bridge: true` it is the same service behind the Hermes Dashboard
// plugin `console-agents` (PLUGIN.md §2): everything under
// `/api/plugins/console-agents`, `GET /v1/status` with the Bearer, a `via`
// marker on the plugin's own answers, the ticket in the
// `X-Console-Agents-Ticket` upgrade header only (a `?ticket=` is ignored:
// 4401 and the ticket stays unspent, plugin adc80ae), a bad ticket closed
// with 4401 after the upgrade, and Hermes' own 404/401 without `via`.
// The status codes and bodies are the ones recorded from the plugin on an
// isolated Hermes 0.23.4 (gated and loopback) on 2026-11-26.
//
// [mode] `personal` plays the 1.5.0 contract's additions: `mode` in the
// status, the ticket with any Dashboard sign-in ([validCookies] too),
// `agents.set`, `settings.get`/`settings.set` and the refusal of a switched
// off agent. [mode] `service` (or null, a plugin that does not say) answers
// -32601 to those and `bearer_required` to a ticket without a Bearer. These
// follow the contract text, not a recording of the plugin.
//
// [features] (§10.1) switches §10 on: it travels in `hello`, `gateway.ready`
// and `/v1/status` only when set, so a test that does not set it plays a
// plugin up to 1.1.0. A §10 method whose words are announced answers from the
// contract's fixtures (`test/console_agents/fixtures/work/`, copied from
// 1b7e167): params equal to an `errors[]` example give that error, equal to
// an `examples[]` request that response, else the main one. Writes without
// their confirmation flag are refused as the contract says. `work.changed`
// and `needs.changed` go only to sockets that asked to watch.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

typedef FakeHandler =
    FutureOr<Object?> Function(FakeAgentsSocket socket, Map<String, dynamic> p);

class FakeRpcError implements Exception {
  FakeRpcError(this.code, this.message, [this.reason, this.login]);
  final int code;
  final String message;
  final String? reason;
  final String? login;
}

class FakeAgentsSocket {
  FakeAgentsSocket(this.socket, this.index);
  final WebSocket socket;
  final int index;
  final Set<String> subscribed = {};

  /// The follow (§10.19 `subscription`) of each session on this socket: one
  /// per session, a new one replaces the old (plugin `server.py` `_forward`).
  final Map<String, String> follows = {};

  /// This socket asked for `work.changed` / `needs.changed`.
  bool watchingWork = false;
  bool watchingNeeds = false;
  bool get open => socket.closeCode == null;

  void sendJson(Map<String, dynamic> frame) {
    if (socket.closeCode != null) return;
    try {
      socket.add(jsonEncode(frame));
    } on StateError {
      // `close()` was called and closeCode is not set yet: the frame is lost,
      // as on a real network.
    }
  }
}

class FakeAgentSession {
  FakeAgentSession(this.id, this.agent, this.cwd, this.title);
  final String id;
  final String agent;
  final String cwd;
  String title;
  String state = 'idle';
  String model = '';
  String? work;
  String? role;
  String? permissions;
  int seq = 0;
  bool running = false;
  double updatedAt = 0;
  final List<Map<String, dynamic>> stored = [];
  final Map<String, Map<String, dynamic>> openApprovals = {};

  Map<String, dynamic> toJson() => {
    'id': id,
    'agent': agent,
    'cwd': cwd,
    'title': title,
    'agent_session': 'ses_$id',
    'model': model,
    'state': state,
    'created_at': 1700000000.0,
    'updated_at': updatedAt,
    'last_seq': seq,
    'work': ?work,
    'role': ?role,
    'permissions': ?permissions,
  };
}

class FakeConsoleAgentsServer {
  FakeConsoleAgentsServer._(this._server, {this.bridge = false}) {
    _server.listen(_onRequest);
  }

  static Future<FakeConsoleAgentsServer> start({bool bridge = false}) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    return FakeConsoleAgentsServer._(server, bridge: bridge);
  }

  final HttpServer _server;
  final Random _random = Random(7);

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  // ------------------------------------------------------- bridge settings

  /// Plays the Dashboard with the plugin bridge (see the file comment).
  final bool bridge;
  static const String bridgePrefix = '/api/plugins/console-agents';

  /// Whether the plugin is installed and enabled (else Hermes' 404).
  bool pluginPresent = true;

  /// `service` of `/v1/status` (`ready`, `not_running`, `untrusted`…).
  String bridgeService = 'ready';

  /// `websocket` of `/v1/status` (false: `plugins.isolation: host`).
  bool bridgeWebSocket = true;
  int bridgeVersion = 1;

  /// `mode` of `/v1/status`; null leaves it out (service).
  String? mode;

  /// `installed_version` / `restart_required` of `/v1/status`, when said.
  String? installedVersion;
  bool? restartRequired;
  bool get _personal => bridge && mode == 'personal';

  /// Dashboard session cookies the fake Hermes accepts (`name=value`).
  final Set<String> validCookies = {};

  /// When set, `POST /auth/password-login` answers it as the session cookie
  /// (`name=value`) and accepts it from then on.
  String? loginCookie;
  int logins = 0;

  /// The Cookie header of every bridge request, null when it had none.
  final List<({String path, String? cookie})> cookiesSeen = [];

  /// `features` of §10.1; null: a plugin that does not know §10.
  List<String>? features;

  static const List<String> allFeatures = [
    'work',
    'needs',
    'bots',
    'hosts',
    'issues',
    'forges',
    'usage',
    'external',
    'session_permissions',
    'helpers',
    'work_add_agent',
    'host_files',
    'host_shell',
    'work_attachments',
    'clone',
    'work_terminal',
    'webhooks_update',
    'subscriptions',
    'changes_upstream',
    'accounts',
    'test_tally',
    'issues_closed',
    'pr_files',
    'forges_work',
    'work_retry',
    'cards_full',
    'cards_diff',
    'hosts_rescan',
  ];

  /// `settings.get` / `settings.set` (personal mode).
  String permissions = 'ask';
  String? defaultCwd;

  /// Plugin 1.2.1: `permissions` is the mode of a session outside a thread;
  /// threads are born in «full» (`thread_permissions`) until a mode is saved
  /// with `settings.set {permissions}` (`permissions_saved`), which threads
  /// then follow too.
  bool permissionsSaved = false;

  Map<String, Object?> get _settings => {
    'permissions': permissions,
    'thread_permissions': permissionsSaved ? permissions : 'full',
    'permissions_saved': permissionsSaved,
    'default_cwd': defaultCwd,
  };

  /// When set, `/v1/status` answers 302 with this Location.
  String? statusRedirect;

  /// When set, every upgrade (`/v1/ws`, bridge or not) answers this 3xx
  /// with this Location, after its headers are recorded: an auth proxy in
  /// front of the Dashboard sending a request without `Authorization` to
  /// its login page on another origin.
  (int, String)? upgradeRedirect;

  /// Every request: method, path, query, and the Authorization header.
  final List<({String method, String path, String query, String? auth})>
  requests = [];
  int statusGets = 0;

  // ------------------------------------------------------------- settings

  /// Bearers the fake Hermes accepts.
  final Set<String> validTokens = {};
  int protocol = 1;
  bool heartbeat = true;
  int maxTextBytes = 256 * 1024;

  /// Answers for the next ticket POSTs, consumed first (status, error).
  final List<(int, String)> ticketScript = [];

  /// Statuses refusing the next upgrades, consumed first.
  final List<(int, String)> upgradeScript = [];

  /// `method` → number of `rate_limited` answers to give before running it.
  final Map<String, int> rateLimitNext = {};

  /// Per-method overrides of the default behaviour.
  final Map<String, FakeHandler> handlers = {};

  /// Runs after a request is decoded and before it is answered (also before
  /// the default behaviour). A test emits live events here to race them
  /// against the answer.
  FutureOr<void> Function(
    FakeAgentsSocket socket,
    String method,
    Map<String, dynamic> params,
  )?
  beforeAnswer;

  /// Runs after the default behaviour computed the result and before it is
  /// written: live events emitted here reach the client before the answer.
  FutureOr<void> Function(
    FakeAgentsSocket socket,
    String method,
    Map<String, dynamic> params,
  )?
  beforeWrite;

  List<Map<String, dynamic>> agents = [
    {
      'id': 'opencode',
      'label': 'OpenCode',
      'kind': 'builtin',
      'custom': false,
      'program': 'opencode',
      'args': <String>[],
      'installed': true,
      'login': 'opencode auth login',
      'install': 'npm i -g opencode-ai',
      'mark': 'opencode',
      'continues': true,
      'asks_checked': true,
    },
    {
      'id': 'gemini',
      'label': 'Gemini CLI',
      'kind': 'builtin',
      'custom': false,
      'program': 'gemini',
      'args': <String>[],
      'installed': true,
      'login': 'gemini',
      'install': 'npm i -g @google/gemini-cli',
      'mark': 'gemini',
      'continues': false,
      'asks_checked': false,
    },
    {
      'id': 'qwen',
      'label': 'Qwen Code',
      'kind': 'builtin',
      'custom': false,
      'program': 'qwen',
      'args': <String>[],
      'installed': false,
      'login': 'qwen',
      'install': 'npm i -g @qwen-code/qwen-code',
      'mark': 'qwen',
      'continues': false,
      'asks_checked': false,
    },
  ];
  List<String> roots = ['/srv/projects'];
  Map<String, List<String>> dirs = {
    '/srv/projects': ['app', 'site'],
    '/srv/projects/app': ['lib'],
  };

  // -------------------------------------------------------------- records

  final List<Map<String, String>> ticketRequestHeaders = [];
  final List<Map<String, String>> upgradeRequestHeaders = [];
  final List<String> issuedTickets = [];
  final List<String> bearersSeen = [];
  final List<(FakeAgentsSocket, Map<String, dynamic>)> frames = [];
  final List<FakeAgentsSocket> sockets = [];
  final Map<String, FakeAgentSession> sessions = {};
  int ticketPosts = 0;
  int upgrades = 0;

  final Set<String> _liveTickets = {};
  final StreamController<(FakeAgentsSocket, Map<String, dynamic>)>
  _frameEvents = StreamController.broadcast(sync: true);

  List<Map<String, dynamic>> framesOf(String method) => [
    for (final (_, f) in frames)
      if (f['method'] == method) f,
  ];

  /// Completes with the next frame of [method] (or one already received
  /// when [already] is true).
  Future<Map<String, dynamic>> nextFrame(String method) {
    return _frameEvents.stream
        .firstWhere((e) => e.$2['method'] == method)
        .then((e) => e.$2)
        .timeout(const Duration(seconds: 10));
  }

  Future<void> close() async {
    for (final s in sockets) {
      await s.socket.close();
    }
    await _frameEvents.close();
    await _server.close(force: true);
  }

  // ----------------------------------------------------------------- HTTP

  Map<String, String> _headers(HttpRequest request) {
    final out = <String, String>{};
    request.headers.forEach((name, values) => out[name] = values.join(','));
    return out;
  }

  Future<void> _onRequest(HttpRequest request) async {
    requests.add((
      method: request.method,
      path: request.uri.path,
      query: request.uri.query,
      auth: request.headers.value('authorization'),
    ));
    if (bridge) return _onBridgeRequest(request);
    final path = request.uri.path;
    if (path == '/v1/health') {
      return _json(request.response, 200, {
        'ok': true,
        'service': 'console-agents',
      });
    }
    if (path == '/v1/ws-ticket' && request.method == 'POST') {
      return _ticket(request);
    }
    if (path == '/v1/ws') return _upgrade(request);
    return _json(request.response, 404, {'error': 'not_found'});
  }

  bool _bearerOk(HttpRequest request) {
    final auth = request.headers.value('authorization') ?? '';
    final bearer = auth.startsWith('Bearer ') ? auth.substring(7) : '';
    bearersSeen.add(bearer);
    return validTokens.contains(bearer);
  }

  bool _cookieOk(HttpRequest request) => (request.headers.value('cookie') ?? '')
      .split(';')
      .any((c) => validCookies.contains(c.trim()));

  bool _dashboardSignedIn(HttpRequest request) {
    final bearer = _bearerOk(request);
    return bearer || _cookieOk(request);
  }

  Future<void> _onBridgeRequest(HttpRequest request) async {
    final full = request.uri.path;
    final response = request.response;
    final cookie = loginCookie;
    if (full == '/auth/password-login' && cookie != null) {
      logins++;
      await request.drain<void>();
      validCookies.add(cookie);
      response.headers.set('Set-Cookie', '$cookie; Path=/; HttpOnly');
      return _json(response, 200, <String, Object>{'ok': true}, via: false);
    }
    if (!full.startsWith('$bridgePrefix/')) {
      await request.drain<void>();
      return _json(response, 404, {'detail': 'Not Found'}, via: false);
    }
    final path = full.substring(bridgePrefix.length);
    final isUpgrade = path == '/v1/ws';
    // Hermes' auth middleware runs first on HTTP (never on upgrades).
    cookiesSeen.add((path: full, cookie: request.headers.value('cookie')));
    if (!isUpgrade && !_dashboardSignedIn(request)) {
      await request.drain<void>();
      return _json(response, 401, {'detail': 'Unauthorized'}, via: false);
    }
    if (!pluginPresent) {
      await request.drain<void>();
      if (isUpgrade) {
        response.statusCode = 403;
        return response.close();
      }
      return _json(response, 404, {'detail': 'Plugin not found'}, via: false);
    }
    if (path == '/v1/status' && request.method == 'GET') {
      statusGets++;
      await request.drain<void>();
      final redirect = statusRedirect;
      if (redirect != null) {
        response.statusCode = 302;
        response.headers.set('Location', redirect);
        return response.close();
      }
      final ready = bridgeService == 'ready' && bridgeWebSocket;
      return _json(response, 200, {
        'mode': ?mode,
        'plugin': 'console-agents',
        'plugin_version': '1.0.0',
        'installed_version': ?installedVersion,
        'restart_required': ?restartRequired,
        'bridge': bridgeVersion,
        'protocol': protocol,
        'service': bridgeService,
        'websocket': bridgeWebSocket,
        'ready': ready,
        'features': ?features,
        'detail': 'a detail the app never shows',
      });
    }
    if (path == '/v1/ws-ticket' && request.method == 'POST') {
      if (bridgeService != 'ready') {
        ticketPosts++;
        await request.drain<void>();
        return _json(response, 503, {'error': 'service_$bridgeService'});
      }
      return _ticket(request);
    }
    if (isUpgrade) return _upgrade(request);
    await request.drain<void>();
    return _json(response, 404, {'error': 'not_found'});
  }

  Future<void> _json(
    HttpResponse response,
    int status,
    Object body, {
    bool via = true,
  }) async {
    final out = bridge && via && body is Map<String, dynamic>
        ? {...body, 'via': 'console-agents-bridge'}
        : body;
    response.statusCode = status;
    response.headers.contentType = ContentType.json;
    response.headers.set('Cache-Control', 'no-store');
    response.write(jsonEncode(out));
    await response.close();
  }

  Future<void> _ticket(HttpRequest request) async {
    ticketPosts++;
    ticketRequestHeaders.add(_headers(request));
    await request.drain<void>();
    if (request.headers.value('origin') != null) {
      return _json(request.response, 403, {'error': 'origin'});
    }
    if (ticketScript.isNotEmpty) {
      final (status, error) = ticketScript.removeAt(0);
      if (status != 200) {
        return _json(request.response, status, {'error': error});
      }
    }
    // On the bridge Hermes checked the sign-in already (_onBridgeRequest);
    // the system service itself takes only a Bearer.
    if (bridge &&
        !_personal &&
        !(request.headers.value('authorization') ?? '').startsWith('Bearer ')) {
      return _json(request.response, 401, {'error': 'bearer_required'});
    }
    if (!bridge && !_bearerOk(request)) {
      return _json(request.response, 401, {'error': 'unauthenticated'});
    }
    final ticket = base64Url
        .encode(List.generate(32, (_) => _random.nextInt(256)))
        .replaceAll('=', '');
    issuedTickets.add(ticket);
    _liveTickets.add(ticket);
    return _json(request.response, 200, {'ticket': ticket, 'ttl_seconds': 30});
  }

  Future<void> _upgrade(HttpRequest request) async {
    upgradeRequestHeaders.add(_headers(request));
    final redirect = upgradeRedirect;
    if (redirect != null) {
      await request.drain<void>();
      request.response
        ..statusCode = redirect.$1
        ..headers.set('Location', redirect.$2);
      return request.response.close();
    }
    if (request.headers.value('origin') != null) {
      return _json(request.response, 403, {'error': 'origin'});
    }
    if (upgradeScript.isNotEmpty) {
      final (status, error) = upgradeScript.removeAt(0);
      return _json(request.response, status, {'error': error});
    }
    final ticket =
        (bridge
            ? request.headers.value('x-console-agents-ticket')
            : request.uri.queryParameters['ticket']) ??
        '';
    // One use: a spent or unknown ticket is refused. The bridge accepts
    // the upgrade and closes with 4401 (PLUGIN.md §2.3).
    final live = _liveTickets.remove(ticket);
    if (!live && !bridge) {
      return _json(request.response, 401, {'error': 'unauthenticated'});
    }
    if (!WebSocketTransformer.isUpgradeRequest(request)) {
      return _json(request.response, 400, {'error': 'bad_request'});
    }
    if (!live) {
      final refused = await WebSocketTransformer.upgrade(request);
      await refused.close(4401, 'unauthenticated');
      return;
    }
    upgrades++;
    final ws = await WebSocketTransformer.upgrade(request);
    final socket = FakeAgentsSocket(ws, sockets.length);
    sockets.add(socket);
    socket.sendJson({
      'jsonrpc': '2.0',
      'method': 'event',
      'params': {
        'type': 'gateway.ready',
        'payload': {
          'service': 'console-agents',
          'protocol': protocol,
          'version': '0.1.0',
          'heartbeat': heartbeat,
          'features': ?features,
        },
      },
    });
    ws.listen(
      (raw) => unawaited(_onFrame(socket, raw)),
      onDone: () => socket.subscribed.clear(),
      cancelOnError: true,
    );
  }

  /// Closes [socket] with [code] (4401 = token expiry or socket life).
  Future<void> closeSocket(FakeAgentsSocket socket, [int code = 4401]) =>
      socket.socket.close(code, 'expired');

  FakeAgentsSocket get lastSocket => sockets.last;

  // -------------------------------------------------------------- JSON-RPC

  Future<void> _onFrame(FakeAgentsSocket socket, Object? raw) async {
    if (raw is! String) return;
    final frame = jsonDecode(raw) as Map<String, dynamic>;
    frames.add((socket, frame));
    if (!_frameEvents.isClosed) _frameEvents.add((socket, frame));
    final id = frame['id'];
    final method = frame['method'] as String? ?? '';
    final params = (frame['params'] as Map<String, dynamic>?) ?? {};
    void answer(Map<String, dynamic> body) {
      socket.sendJson({'jsonrpc': '2.0', 'id': id, ...body});
    }

    final early = beforeAnswer;
    if (early != null) await early(socket, method, params);
    final limited = rateLimitNext[method] ?? 0;
    if (limited > 0) {
      rateLimitNext[method] = limited - 1;
      answer({
        'error': {
          'code': -32000,
          'message': 'rate limited',
          'data': {'reason': 'rate_limited'},
        },
      });
      return;
    }
    try {
      final handler = handlers[method];
      final result = handler != null
          ? await handler(socket, params)
          : await _default(socket, method, params);
      final late = beforeWrite;
      if (late != null) await late(socket, method, params);
      if (result is _NoAnswer) return;
      answer({'result': result ?? <String, dynamic>{}});
    } on FakeRpcError catch (error) {
      answer({
        'error': {
          'code': error.code,
          'message': error.message,
          if (error.reason != null)
            'data': {'reason': error.reason, 'login': ?error.login},
        },
      });
    }
  }

  /// A handler returning this writes no answer (the socket "drops" first).
  static const Object noAnswer = _NoAnswer();

  FakeAgentSession _session(Map<String, dynamic> p) {
    final s = sessions[p['session']];
    if (s == null) throw FakeRpcError(-32000, 'not found', 'not_found');
    return s;
  }

  List<Map<String, dynamic>> _after(FakeAgentSession s, int after, int limit) =>
      [
        for (final e in s.stored)
          if ((e['seq'] as int) > after) e,
      ].take(limit).toList();

  Future<Object?> _default(
    FakeAgentsSocket socket,
    String method,
    Map<String, dynamic> p,
  ) async {
    switch (method) {
      case 'hello':
        return {
          'service': 'console-agents',
          'protocol': protocol,
          'version': '0.1.0',
          'features': ?features,
          'user': {'id': 'u1', 'provider': 'native'},
          'limits': {
            'max_text_bytes': maxTextBytes,
            'max_frame_bytes': 1048576,
          },
        };
      case 'gateway.ping':
      case 'client.capabilities':
        return {};
      case 'agents.list':
        return {'agents': agents};
      case 'roots.list':
        return {'roots': roots};
      case 'dirs.list':
        return {'path': p['path'], 'dirs': dirs[p['path']] ?? <String>[]};
      case 'agents.set':
        if (!_personal) throw FakeRpcError(-32601, 'method not found');
        final index = agents.indexWhere((a) => a['id'] == p['agent']);
        if (index < 0) throw FakeRpcError(-32000, 'not found', 'not_found');
        final on = p['enabled'] == true;
        agents[index] = {
          ...agents[index],
          'enabled': on,
          'reason': on ? null : 'disabled',
        };
        return {'agent': agents[index]};
      case 'settings.get':
        if (!_personal) throw FakeRpcError(-32601, 'method not found');
        return _settings;
      case 'settings.set':
        if (!_personal) throw FakeRpcError(-32601, 'method not found');
        final wanted = p['permissions'];
        if (p.containsKey('permissions') &&
            !const ['ask', 'edits', 'full'].contains(wanted)) {
          throw FakeRpcError(-32602, 'unknown permissions');
        }
        final cwd = p['default_cwd'] as String?;
        if (cwd != null &&
            !roots.any((r) => cwd == r || cwd.startsWith('$r/'))) {
          throw FakeRpcError(-32000, 'forbidden folder', 'forbidden_cwd');
        }
        if (wanted is String) {
          permissions = wanted;
          permissionsSaved = true;
        }
        if (p.containsKey('default_cwd')) defaultCwd = cwd;
        return _settings;
      case 'session.create':
        _checkFull(p);
        // The contract's refusals (§10.20: an account with `resume`…).
        _fixtureError(method, p);
        if (agents.any((a) => a['id'] == p['agent'] && a['enabled'] == false)) {
          throw FakeRpcError(-32000, 'agent is off', 'refused');
        }
        final id =
            'cas_${'x' * 18}${sessions.length.toString().padLeft(4, '0')}';
        final s = FakeAgentSession(
          id,
          p['agent'] as String,
          p['cwd'] as String,
          (p['title'] as String?) ?? '',
        );
        s.updatedAt = 1700000000.0 + sessions.length;
        s.permissions = p['permissions'] as String?;
        sessions[id] = s;
        socket.subscribed.add(id);
        emit(id, 'session.state', {'state': 'starting'});
        // §10.19: creating is a follow too.
        final follow = _subscribes
            ? 'sub_${(++_subscriptionCounter).toString().padLeft(16, '0')}'
            : null;
        if (follow != null) socket.follows[id] = follow;
        return {
          'session': s.toJson(),
          'events': List.of(s.stored),
          'subscription': ?follow,
        };
      case 'session.resume':
        final s = _session(p);
        if (agents.any((a) => a['id'] == s.agent && a['enabled'] == false)) {
          throw FakeRpcError(-32000, 'agent is off', 'refused');
        }
        socket.subscribed.add(s.id);
        final after = (p['after_seq'] as int?) ?? 0;
        final limit = _pageLimit(p);
        final events = _after(s, after, limit);
        final more =
            s.stored.where((e) => (e['seq'] as int) > after).length > limit;
        // §10.19: each resume is a new follow that replaces the socket's.
        final subscription = _subscribes
            ? 'sub_${(++_subscriptionCounter).toString().padLeft(16, '0')}'
            : null;
        if (subscription != null) socket.follows[s.id] = subscription;
        return {
          'session': s.toJson(),
          'events': events,
          'more': more,
          'open_approvals': s.openApprovals.values.toList(),
          'running': s.running,
          'subscription': ?subscription,
        };
      case 'session.history':
        final s = _session(p);
        final after = (p['after_seq'] as int?) ?? 0;
        final limit = _pageLimit(p);
        final events = _after(s, after, limit);
        final more =
            s.stored.where((e) => (e['seq'] as int) > after).length > limit;
        return {'events': events, 'more': more};
      case 'session.detach':
        final subscription = p['subscription'];
        if (subscription is String && _subscribes) {
          final current = socket.follows[p['session']];
          detaches.add((
            session: p['session'] as String,
            subscription: subscription,
          ));
          // A late detach of an earlier follow leaves the newer one on.
          if (current != null && current != subscription) {
            return {'detached': false};
          }
          final had = socket.subscribed.remove(p['session']);
          socket.follows.remove(p['session']);
          return {'detached': had};
        }
        socket.subscribed.remove(p['session']);
        socket.follows.remove(p['session']);
        detaches.add((session: p['session'] as String, subscription: null));
        return _subscribes ? {'detached': true} : {};
      case 'session.send':
        final s = _session(p);
        final text = p['text'] as String? ?? '';
        if (utf8.encode(text).length > maxTextBytes) {
          throw FakeRpcError(-32000, 'too large', 'too_large');
        }
        emit(s.id, 'user.message', {'id': p['id'] ?? '', 'text': text});
        return {};
      case 'session.stop':
        _session(p);
        return {};
      case 'session.set_model':
        final s = _session(p);
        s.model = p['model'] as String;
        return {};
      case 'approval.respond':
        final s = _session(p);
        final choice = p['choice'];
        if (choice != 'once' && choice != 'deny') {
          throw FakeRpcError(-32602, 'bad choice');
        }
        final requestId = p['request_id'] as String;
        // PROTOCOL §9.5: an id that is not open any more is `refused`.
        if (s.openApprovals.remove(requestId) == null) {
          throw FakeRpcError(-32000, 'no such request', 'refused');
        }
        emit(s.id, 'approval.answered', {
          'request_id': requestId,
          'choice': choice,
        }, except: socket);
        return {};
      case 'session.list':
        if (p['work'] != null && sessions.isEmpty) {
          return _fixtureAnswer(socket, method, p);
        }
        final cwd = p['cwd'] as String?;
        final before = (p['before'] as num?)?.toDouble();
        final limit = (p['limit'] as int?) ?? 100;
        final rows =
            sessions.values
                .where((s) => p['work'] == null || s.work == p['work'])
                .where((s) => cwd == null || s.cwd == cwd)
                .where((s) => before == null || s.updatedAt < before)
                .toList()
              ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        return {
          'sessions': [for (final s in rows.take(limit)) s.toJson()],
        };
      case 'session.rename':
        final s = _session(p);
        s.title = p['title'] as String;
        return {'session': s.toJson()};
      case 'session.close':
        final s = _session(p);
        s.state = 'stopped';
        return {};
      case 'session.delete':
        final s = _session(p);
        sessions.remove(s.id);
        return {};
      case 'session.set_permissions':
        _requireFeature(method);
        _checkFull(p);
        final known = sessions[p['session']];
        if (known != null) {
          known.permissions = p['permissions'] as String?;
          return {'session': known.toJson()};
        }
        return _fixtureAnswer(socket, method, p);
      default:
        if (workFixtures.containsKey(method)) {
          _requireFeature(method);
          _checkConfirmed(method, p);
          return _fixtureAnswer(socket, method, p);
        }
        throw FakeRpcError(-32601, 'method not found');
    }
  }

  // ----------------------------------------------------------- §10 «Hilos»

  static const String workFixtureDir = 'test/console_agents/fixtures/work';

  /// Every fixture by its name (`work.list`, `event.plan`, `tool.work_create`).
  static final Map<String, Map<String, dynamic>> fixtures = {
    for (final file
        in Directory(workFixtureDir).listSync().whereType<File>().toList()
          ..sort((a, b) => a.path.compareTo(b.path)))
      if (file.path.endsWith('.json'))
        file.uri.pathSegments.last.replaceFirst(RegExp(r'\.json$'), ''):
            jsonDecode(file.readAsStringSync()) as Map<String, dynamic>,
  };

  /// The method fixtures.
  static final Map<String, Map<String, dynamic>> workFixtures = {
    for (final MapEntry(:key, :value) in fixtures.entries)
      if (value['method'] is String) key: value,
  };

  /// A deep copy of a method fixture's main result, to build variations.
  static Map<String, dynamic> resultOf(String method) =>
      copy(fixtures[method]!['response']['result'] as Map<String, dynamic>);

  /// A deep copy of the main request's params.
  static Map<String, dynamic> paramsOf(String method) => copy(
    (fixtures[method]!['request']['params'] as Map<String, dynamic>?) ?? {},
  );

  /// A deep copy of an event fixture's payload.
  static Map<String, dynamic> eventPayload(String type) => copy(
    fixtures['event.$type']!['frame']['params']['payload']
        as Map<String, dynamic>,
  );

  static Map<String, dynamic> copy(Map<String, dynamic> value) =>
      jsonDecode(jsonEncode(value)) as Map<String, dynamic>;

  bool get _subscribes => features?.contains('subscriptions') ?? false;
  int _subscriptionCounter = 0;

  /// Every `session.detach`, with the follow it named (null: none).
  final List<({String session, String? subscription})> detaches = [];

  static const Map<String, String> _featureBySpecific = {
    'work.add_agent': 'work_add_agent',
    'work.files': 'host_files',
    'work.shell': 'host_shell',
    'work.terminal': 'work_terminal',
    'work.retry': 'work_retry',
    'prs.files': 'pr_files',
    'prs.diff': 'pr_files',
  };

  static const Map<String, String> _featureByPrefix = {
    'subagent': 'helpers',
    'repos': 'clone',
    'attachments': 'work_attachments',
    'webhooks': 'webhooks_update',
    'work': 'work',
    'needs': 'needs',
    'bots': 'bots',
    'hosts': 'hosts',
    'issues': 'issues',
    'prs': 'issues',
    'forges': 'forges',
    'usage': 'usage',
    'external': 'external',
  };

  void _requireFeature(String method) {
    final word = method == 'session.set_permissions'
        ? 'session_permissions'
        : _featureBySpecific[method] ??
              _featureByPrefix[method.split('.').first];
    final said = features ?? const <String>[];
    if (!said.contains('work') || (word != null && !said.contains(word))) {
      throw FakeRpcError(-32601, 'method not found');
    }
  }

  void _checkFull(Map<String, dynamic> p) {
    final edits = p['edits'];
    for (final params in [p, if (edits is Map<String, dynamic>) edits]) {
      if (params['permissions'] == 'full' && params['confirm_full'] != true) {
        throw FakeRpcError(-32602, 'confirm full', 'confirm_required');
      }
    }
  }

  static const Set<String> _confirmedWrites = {
    'work.undo',
    'issues.comment',
    'issues.create',
    'prs.merge',
    'forges.logout',
  };

  void _checkConfirmed(String method, Map<String, dynamic> p) {
    _checkFull(p);
    if (_confirmedWrites.contains(method) && p['confirm'] != true) {
      throw FakeRpcError(-32602, 'confirm', 'confirm_required');
    }
  }

  Object? _fixtureAnswer(
    FakeAgentsSocket socket,
    String method,
    Map<String, dynamic> p,
  ) {
    if (p['watch'] == true) {
      if (method == 'work.list') socket.watchingWork = true;
      if (method == 'needs.list') socket.watchingNeeds = true;
    }
    final fixture = workFixtures[method]!;
    final wanted = _canonical(p);
    // The main request first: an error example may share its params when
    // the outcome depends on the thread's state (`work.retry`, §10.23).
    if (_canonical(fixture['request']['params'] ?? const {}) == wanted) {
      return resultOf(method);
    }
    for (final raw in [
      ...(fixture['errors'] as List<dynamic>?) ?? const [],
      ...(fixture['examples'] as List<dynamic>?) ?? const [],
    ]) {
      final example = raw as Map<String, dynamic>;
      final params = example['request']['params'] ?? <String, dynamic>{};
      if (_canonical(params) != wanted) continue;
      final response = example['response'] as Map<String, dynamic>;
      final error = response['error'] as Map<String, dynamic>?;
      if (error == null) {
        return copy(response['result'] as Map<String, dynamic>);
      }
      final data = (error['data'] as Map<String, dynamic>?) ?? const {};
      throw FakeRpcError(
        error['code'] as int,
        error['message'] as String,
        data['reason'] as String?,
        data['login'] as String?,
      );
    }
    return resultOf(method);
  }

  /// Throws the error of an `errors[]` example whose params are exactly
  /// [p]; nothing otherwise.
  void _fixtureError(String method, Map<String, dynamic> p) {
    final fixture = workFixtures[method];
    if (fixture == null) return;
    final wanted = _canonical(p);
    for (final raw in (fixture['errors'] as List<dynamic>?) ?? const []) {
      final example = raw as Map<String, dynamic>;
      if (_canonical(example['request']['params'] ?? const {}) != wanted) {
        continue;
      }
      final error = example['response']['error'] as Map<String, dynamic>;
      final data = (error['data'] as Map<String, dynamic>?) ?? const {};
      throw FakeRpcError(
        error['code'] as int,
        error['message'] as String,
        data['reason'] as String?,
        data['login'] as String?,
      );
    }
  }

  static String _canonical(Object? value) {
    Object? sorted(Object? v) => switch (v) {
      final Map<String, dynamic> m => {
        for (final key in m.keys.toList()..sort()) key: sorted(m[key]),
      },
      final List<dynamic> l => [for (final item in l) sorted(item)],
      _ => v,
    };
    return jsonEncode(sorted(value));
  }

  /// A `work.changed` to the sockets that watch threads.
  void emitWorkChanged(Map<String, dynamic> work) {
    for (final socket in sockets) {
      if (!socket.open || !socket.watchingWork) continue;
      socket.sendJson({
        'jsonrpc': '2.0',
        'method': 'event',
        'params': {
          'type': 'work.changed',
          'rev': work['rev'],
          'payload': {'work': work},
        },
      });
    }
  }

  /// A `needs.changed` to the sockets that watch needs.
  void emitNeedsChanged(Map<String, dynamic> payload) {
    for (final socket in sockets) {
      if (!socket.open || !socket.watchingNeeds) continue;
      socket.sendJson({
        'jsonrpc': '2.0',
        'method': 'event',
        'params': {'type': 'needs.changed', 'payload': payload},
      });
    }
  }

  /// Rows a history page carries at most, below what is asked (the service
  /// keeps a page under about 4 MiB and says `more`).
  int? pageRows;

  int _pageLimit(Map<String, dynamic> p) {
    final asked = (p['limit'] as int?) ?? 500;
    final cap = pageRows;
    return cap != null && cap < asked ? cap : asked;
  }

  // ------------------------------------------------------------- emitting

  /// Emits an event of [session] to its subscribed sockets (all but
  /// [except]) and stores it unless it is a `delta` (or [store] is false).
  int emit(
    String session,
    String type,
    Map<String, dynamic> payload, {
    bool? store,
    FakeAgentsSocket? except,
    bool send = true,
  }) {
    final s = sessions[session]!;
    final seq = ++s.seq;
    final event = {
      'seq': seq,
      'ts': 1700000000.0 + seq,
      'type': type,
      'payload': payload,
    };
    if (store ?? (type != 'delta' && type != 'tool.output')) {
      s.stored.add(event);
    }
    if (type == 'approval.request') {
      s.openApprovals[payload['request_id'] as String] = payload;
    }
    if (type == 'approval.answered' || type == 'prompt.expired') {
      s.openApprovals.remove(payload['request_id']);
    }
    if (type == 'turn.start') s.running = true;
    if (type == 'turn.end') s.running = false;
    if (type == 'session.state') s.state = payload['state'] as String;
    if (send) {
      for (final socket in sockets) {
        if (socket == except || !socket.open) continue;
        if (!socket.subscribed.contains(session)) continue;
        socket.sendJson({
          'jsonrpc': '2.0',
          'method': 'event',
          'params': {
            'type': type,
            'session_id': session,
            'seq': seq,
            'payload': payload,
          },
        });
      }
    }
    return seq;
  }

  /// Sends a `session.gap` (not stored, no seq of its own here).
  void gap(String session, FakeAgentsSocket socket, int missed) {
    socket.sendJson({
      'jsonrpc': '2.0',
      'method': 'event',
      'params': {
        'type': 'session.gap',
        'session_id': session,
        'seq': sessions[session]!.seq,
        'payload': {'missed': missed},
      },
    });
  }

  /// Adds a session directly (as if created earlier by another device).
  FakeAgentSession seedSession({
    String agent = 'opencode',
    String cwd = '/srv/projects/app',
    String title = '',
    double? updatedAt,
  }) {
    final id = 'cas_seed${sessions.length.toString().padLeft(18, '0')}';
    final s = FakeAgentSession(id, agent, cwd, title)
      ..updatedAt = updatedAt ?? 1700000000.0 + sessions.length;
    sessions[id] = s;
    return s;
  }
}

class _NoAnswer {
  const _NoAnswer();
}
