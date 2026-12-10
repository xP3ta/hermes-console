// A channel that plays the terminal socket of PROTOCOL §10.19 (Hermes'
// `/api/host-terminal` wire), for the pane tests. No app imports, so the
// socket's own tests run alone.
import 'dart:async';

import 'package:web_socket_channel/web_socket_channel.dart';

/// One terminal socket as the server would play it.
class FakeTerminalChannel implements WebSocketChannel {
  FakeTerminalChannel(this.uri, this.headers);

  final Uri uri;
  final Map<String, String> headers;
  final StreamController<dynamic> _in = StreamController<dynamic>();
  final List<Object?> sent = [];
  int? _code;
  String? _reason;
  bool closedByClient = false;

  @override
  Stream<dynamic> get stream => _in.stream;

  @override
  late final WebSocketSink sink = _FakeSink(this);

  @override
  Future<void> get ready => Future.value();

  @override
  String? get protocol => null;

  @override
  int? get closeCode => _code;

  @override
  String? get closeReason => _reason;

  void meta({
    String terminalId = 'term-1',
    bool truncated = false,
    String cwd = '/home/me/tienda',
  }) => _in.add(
    '\u0000HERMES_TERMINAL_META:{"shell":"bash","terminalId":"$terminalId",'
    '"cwd":"$cwd","reconnected":false,"retentionSeconds":900,'
    '"truncated":$truncated}',
  );

  void output(List<int> bytes) => _in.add(bytes);

  void close(int code, [String reason = '']) {
    if (_in.isClosed) return;
    _code = code;
    _reason = reason;
    unawaited(_in.close());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeSink implements WebSocketSink {
  _FakeSink(this.channel);

  final FakeTerminalChannel channel;
  final Completer<void> _done = Completer<void>();

  @override
  void add(dynamic data) => channel.sent.add(data);

  @override
  Future<void> get done => _done.future;

  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    channel.closedByClient = true;
    channel.close(closeCode ?? 1000, closeReason ?? '');
    if (!_done.isCompleted) _done.complete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
