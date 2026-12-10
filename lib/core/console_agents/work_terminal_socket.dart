// The terminal of a thread at the dashboard's address (PROTOCOL §10.19,
// `work.terminal`, word `work_terminal`): for a phone that reaches the
// server only by its URL, with no SSH of its own. The wire is Hermes' own
// `/api/host-terminal` (the plugin runs Hermes' terminal registry and PTY in
// process), so this is a port of the official Webapp client
// (`apps/desktop/src/lib/browser-terminal.ts`, hermes-agent, MIT): the
// first text frame is `\0HERMES_TERMINAL_META:{…}`, binary frames are the
// shell's output (an empty one is a liveness probe), every frame sent is
// keystrokes, `ESC[RESIZE:<cols>;<rows>]` resizes, and a dropped socket is
// re-attached with `&attach=<terminalId>` (the shell lives 15 min unseen).
//
// What differs from the Webapp: each dial asks the plugin for a new one-use
// ticket (`work.terminal`, 30 s, this thread only) and sends it in a header,
// never in the URL; the upgrade has no `Origin` and never follows a
// redirect (the same rule as the protocol socket of
// `console_agents_client.dart`). The ticket is never logged or kept.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../services/no_redirect_http_client.dart';
import '../utils/utf8_chunks.dart';
import 'console_agents_errors.dart';
import 'console_agents_work_models.dart';
import '../theme/pacing.dart';

typedef WorkTerminalChannelFactory =
    WebSocketChannel Function(Uri uri, Map<String, String> headers);

enum WorkTerminalPhase { idle, connecting, open, paused, ended }

/// Why a terminal is no longer attached, each said in the app's words.
enum WorkTerminalEnd {
  /// The shell exited by itself (`exit`, Ctrl-D): Hermes' 4410 «Process
  /// exited».
  exited,

  /// 4410 otherwise: the shell or its thread is gone (thread undone, host
  /// removed or with another key). «Abrir otro».
  gone,

  /// 4403: an `Origin` or another thread's terminal (an app error).
  denied,

  /// 4404: the server's terminals are switched off (or service mode).
  off,

  /// 1013: 16 shells already open.
  capacity,

  /// 1011: the shell could not start.
  startFailed,

  /// 4429: too many sockets from this address.
  tooMany,

  /// 4401 again right after a new ticket: the terminal cannot open.
  refused,

  /// The network: the re-attach attempts ran out.
  lost,

  /// `work.terminal` answered `not_found`: the thread is gone.
  notFound,

  /// `host_untrusted`: the SSH computer's key must be confirmed first.
  hostUntrusted,

  /// `forbidden_cwd`: the thread's folder is no longer there.
  forbiddenCwd,

  /// `unsupported_on_host`: no PTY on this server.
  unsupported,

  /// Closed here («Cerrar el terminal»).
  closed,
}

class WorkTerminalSocket extends ChangeNotifier {
  WorkTerminalSocket({
    required this.origin,
    required this.ticket,
    required this.onOutput,
    this.onReattached,
    WorkTerminalChannelFactory? channel,
    this.startTimeout = const Duration(seconds: 10),
    this.maxRetries = 5,
    this.retryBase = HermesPacing.terminalRetry,
    this.stableAfter = const Duration(seconds: 5),
  }) : _channelFactory = channel ?? _defaultChannel;

  /// `scheme://host:port` of the dashboard (the bridge's origin).
  final String origin;

  /// `work.terminal`: a new one-use ticket, asked once per dial.
  final Future<WorkTerminalTicket> Function() ticket;

  /// The shell's output, decoded.
  final void Function(String text) onOutput;

  /// A re-attach replays the shell's last output: the terminal is cleared
  /// first ([truncated]: its oldest part was dropped by the server).
  final void Function(bool truncated)? onReattached;

  final WorkTerminalChannelFactory _channelFactory;
  final Duration startTimeout;
  final int maxRetries;
  final Duration retryBase;

  /// A socket open this long resets the retry count (Desktop's stable open).
  final Duration stableAfter;

  /// The only path the ticket may be sent to: the plugin's own routes.
  static const String pathPrefix = '/api/plugins/console-agents/';

  /// The Webapp's marker of the first frame.
  static const String meta = '\u0000HERMES_TERMINAL_META:';

  /// Hermes `pty_session.WS_CLOSE_PROCESS_EXITED_REASON`.
  static const String processExitedReason = 'Process exited';

  static WebSocketChannel _defaultChannel(
    Uri uri,
    Map<String, String> headers,
  ) {
    // Same as the protocol socket: a 3xx is a failed handshake, so the
    // ticket header never reaches a `Location`. No Origin is ever set.
    final client = NoRedirectHttpClient();
    final channel = IOWebSocketChannel.connect(
      uri,
      headers: headers,
      connectTimeout: const Duration(seconds: 10),
      customClient: client,
    );
    channel.ready.then<void>(
      (_) => client.close(),
      onError: (Object _) => client.close(force: true),
    );
    return channel;
  }

  WorkTerminalPhase _phase = WorkTerminalPhase.idle;
  WorkTerminalEnd? _end;
  String? _terminalId;
  String _shell = '';
  String _cwd = '';
  int _cols = 80;
  int _rows = 24;
  int _generation = 0;
  int _retries = 0;
  bool _authRetried = false;
  bool _disposed = false;
  WebSocketChannel? _channel;
  StreamSubscription<Object?>? _sub;
  Timer? _startTimer;
  Timer? _retryTimer;
  DateTime? _openedAt;

  WorkTerminalPhase get phase => _phase;

  /// Why it ended (with [WorkTerminalPhase.ended]).
  WorkTerminalEnd? get end => _end;

  /// The shell Hermes started (`bash`, `zsh`…), once open.
  String get shell => _shell;
  String get cwd => _cwd;

  /// The server's id of this shell, kept to re-attach. Not a secret: it
  /// opens nothing without a new ticket of this thread.
  String? get terminalId => _terminalId;

  bool get isOpen => _phase == WorkTerminalPhase.open;

  /// Opens a new shell.
  Future<void> open() {
    _terminalId = null;
    _end = null;
    _retries = 0;
    _authRetried = false;
    return _dial(attach: false);
  }

  /// Leaves the shell running on the server (it waits 15 min) and drops the
  /// socket: the app went to the background.
  void pause() {
    if (_phase != WorkTerminalPhase.open &&
        _phase != WorkTerminalPhase.connecting) {
      return;
    }
    _generation++;
    _closeChannel();
    _set(WorkTerminalPhase.paused);
  }

  /// Back from the background: the same shell with a new ticket.
  Future<void> resume() async {
    if (_phase != WorkTerminalPhase.paused) return;
    if (_terminalId == null) return open();
    _retries = 0;
    _authRetried = false;
    await _dial(attach: true);
  }

  /// Ends the shell on the server: a new ticket with `action=close`.
  Future<void> closeShell() async {
    final id = _terminalId;
    _generation++;
    _closeChannel();
    if (id != null) {
      try {
        final t = await ticket();
        final uri = _uri(t, attach: id, action: 'close');
        if (uri != null) {
          final channel = _channelFactory(uri, {t.header: t.ticket});
          // Hermes answers the close with its metadata and a normal closure.
          await channel.stream.drain<void>().timeout(
            startTimeout,
            onTimeout: () {},
          );
          await channel.sink.close();
        }
      } on Object {
        // The shell ends by itself 15 min after nobody looks at it.
      }
    }
    _terminalId = null;
    _finish(WorkTerminalEnd.closed);
  }

  /// The terminal's size changed (rotate, fold, the pane resized).
  void resize(int cols, int rows) {
    if (cols <= 0 || rows <= 0) return;
    if (cols == _cols && rows == _rows) return;
    _cols = cols;
    _rows = rows;
    if (isOpen) _sendRaw('\u001b[RESIZE:$_cols;$_rows]');
  }

  /// Keystrokes (or a quick command) for the shell.
  void send(String data) {
    if (data.isEmpty || !isOpen) return;
    _sendRaw(data);
  }

  void _sendRaw(String data) {
    try {
      _channel?.sink.add(data);
    } on Object {
      // The socket is closing: its end arrives on the stream.
    }
  }

  Uri? _uri(WorkTerminalTicket t, {String? attach, String? action}) {
    if (!t.path.startsWith(pathPrefix) || t.path.contains('..')) return null;
    final base = Uri.tryParse(origin);
    if (base == null || base.host.isEmpty) return null;
    final secure = base.scheme == 'https';
    return Uri(
      scheme: secure ? 'wss' : 'ws',
      host: base.host,
      port: base.hasPort ? base.port : null,
      path: t.path,
      queryParameters: {
        ...t.query,
        'cols': '$_cols',
        'rows': '$_rows',
        'attach': ?attach,
        'action': ?action,
      },
    );
  }

  Future<void> _dial({required bool attach}) async {
    final generation = ++_generation;
    _closeChannel();
    _retryTimer?.cancel();
    _end = null;
    _set(WorkTerminalPhase.connecting);
    final WorkTerminalTicket t;
    try {
      t = await ticket();
    } on ConsoleAgentsRpcException catch (error) {
      if (_stale(generation)) return;
      _finish(_refusal(error.reason));
      return;
    } on Object {
      if (_stale(generation)) return;
      _retryOrLose(attach: attach);
      return;
    }
    if (_stale(generation)) return;
    final resuming = attach && _terminalId != null;
    final uri = _uri(t, attach: resuming ? _terminalId : null);
    if (uri == null) {
      _finish(WorkTerminalEnd.denied);
      return;
    }
    final WebSocketChannel channel;
    try {
      channel = _channelFactory(uri, {t.header: t.ticket});
    } on Object {
      _retryOrLose(attach: attach);
      return;
    }
    _channel = channel;
    var handshake = false;
    final decoder = Utf8ChunkDecoder((text) {
      if (!_stale(generation) && text.isNotEmpty) onOutput(text);
    });
    _startTimer?.cancel();
    _startTimer = Timer(startTimeout, () {
      if (_stale(generation) || handshake) return;
      _closeChannel();
      _retryOrLose(attach: attach);
    });
    _sub = channel.stream.listen(
      (frame) {
        if (_stale(generation)) return;
        if (frame is String && frame.startsWith(meta)) {
          final parsed = _meta(frame.substring(meta.length));
          if (parsed == null ||
              (resuming && parsed.terminalId != _terminalId)) {
            // Not the shell asked for: never write into another one.
            _closeChannel();
            _terminalId = null;
            _finish(WorkTerminalEnd.gone);
            return;
          }
          handshake = true;
          _startTimer?.cancel();
          _shell = parsed.shell;
          if (parsed.cwd != null) _cwd = parsed.cwd!;
          if (parsed.terminalId != null) _terminalId = parsed.terminalId;
          _openedAt = DateTime.now();
          _authRetried = false;
          if (resuming) {
            onReattached?.call(parsed.truncated);
            // A resumed shell keeps its old size: step one row away when
            // the replay was trimmed so a full-screen program redraws.
            if (parsed.truncated) {
              _sendRaw(
                '\u001b[RESIZE:$_cols;${_rows > 1 ? _rows - 1 : _rows + 1}]',
              );
            }
            _sendRaw('\u001b[RESIZE:$_cols;$_rows]');
          }
          _set(WorkTerminalPhase.open);
          return;
        }
        if (frame is String) {
          if (frame.isNotEmpty) onOutput(frame);
          return;
        }
        if (frame is List<int>) {
          // An empty binary frame only says the server is alive.
          if (frame.isEmpty) return;
          decoder.add(frame);
        }
      },
      onDone: () {
        decoder.close();
        if (_stale(generation)) return;
        _startTimer?.cancel();
        _onClosed(
          channel.closeCode,
          channel.closeReason ?? '',
          handshake: handshake,
          attach: attach,
        );
      },
      onError: (Object _) {
        // `onDone` follows with the close code.
      },
      cancelOnError: false,
    );
  }

  void _onClosed(
    int? code,
    String reason, {
    required bool handshake,
    required bool attach,
  }) {
    _channel = null;
    _sub = null;
    final stable =
        _openedAt != null &&
        DateTime.now().difference(_openedAt!) >= stableAfter;
    if (stable) _retries = 0;
    _openedAt = null;
    switch (code) {
      case 4401:
        // A used or expired ticket, or the socket's 15 min are over: a new
        // ticket re-attaches once.
        if (_authRetried) {
          _finish(WorkTerminalEnd.refused);
          return;
        }
        _authRetried = true;
        unawaited(_dial(attach: _terminalId != null));
      case 4410:
        _terminalId = null;
        _finish(
          reason == processExitedReason
              ? WorkTerminalEnd.exited
              : WorkTerminalEnd.gone,
        );
      case 4403:
        _finish(WorkTerminalEnd.denied);
      case 4404:
        _finish(WorkTerminalEnd.off);
      case 1013:
        _finish(WorkTerminalEnd.capacity);
      case 1011:
        _finish(WorkTerminalEnd.startFailed);
      case 4429:
        _finish(WorkTerminalEnd.tooMany);
      default:
        _retryOrLose(attach: _terminalId != null || attach);
    }
  }

  void _retryOrLose({required bool attach}) {
    if (_disposed) return;
    if (_retries >= maxRetries) {
      _finish(WorkTerminalEnd.lost);
      return;
    }
    final wait = retryBase * (1 << _retries);
    _retries++;
    _set(WorkTerminalPhase.connecting);
    _retryTimer?.cancel();
    final generation = ++_generation;
    _retryTimer = Timer(wait, () {
      if (_stale(generation)) return;
      unawaited(_dial(attach: attach && _terminalId != null));
    });
  }

  static WorkTerminalEnd _refusal(ConsoleAgentsRpcReason reason) =>
      switch (reason) {
        ConsoleAgentsRpcReason.notFound => WorkTerminalEnd.notFound,
        ConsoleAgentsRpcReason.hostUntrusted => WorkTerminalEnd.hostUntrusted,
        ConsoleAgentsRpcReason.forbiddenCwd => WorkTerminalEnd.forbiddenCwd,
        ConsoleAgentsRpcReason.unsupportedOnHost => WorkTerminalEnd.unsupported,
        _ => WorkTerminalEnd.refused,
      };

  static ({String shell, String? terminalId, String? cwd, bool truncated})?
  _meta(String raw) {
    try {
      final json = jsonDecode(raw);
      if (json is! Map) return null;
      final shell = json['shell'];
      if (shell is! String || shell.trim().isEmpty) return null;
      final id = json['terminalId'];
      final cwd = json['cwd'];
      return (
        shell: shell,
        terminalId: id is String && id.isNotEmpty ? id : null,
        cwd: cwd is String ? cwd : null,
        truncated: json['truncated'] == true,
      );
    } on FormatException {
      return null;
    }
  }

  bool _stale(int generation) => _disposed || generation != _generation;

  void _finish(WorkTerminalEnd end) {
    _retryTimer?.cancel();
    _startTimer?.cancel();
    _closeChannel();
    _end = end;
    _set(WorkTerminalPhase.ended);
  }

  void _closeChannel() {
    _startTimer?.cancel();
    final sub = _sub;
    final channel = _channel;
    _sub = null;
    _channel = null;
    unawaited(sub?.cancel());
    if (channel != null) {
      unawaited(channel.sink.close().then<void>((_) {}, onError: (_) {}));
    }
  }

  void _set(WorkTerminalPhase phase) {
    if (_disposed) return;
    _phase = phase;
    notifyListeners();
  }

  @override
  String toString() => 'WorkTerminalSocket(${_phase.name})';

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _retryTimer?.cancel();
    _closeChannel();
    super.dispose();
  }
}
