// SPDX-License-Identifier: MIT
//
// Review 3 F1-6 on a legacy gateway: a -32601 for `session.cwd.set` says only
// that this method is missing. It hides the folder picker of the chat, but
// must not mark the whole projects center unsupported (`projects.tree` and
// the project sessions kept failing without reaching the server until the
// next reconnection).
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/desktop_control_gateway.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

final class _TicketDashboard extends DashboardClient {
  _TicketDashboard() : super(host: '127.0.0.1', port: 1, manualToken: 'x');

  @override
  Future<DashboardWebSocketAuth> webSocketAuth() async =>
      const DashboardWebSocketAuth(queryName: 'ticket', credential: 'ticket');
}

/// Answers every request with [answer]: a result map, or an error map under
/// the `error` key.
final class _ScriptedChannel implements WebSocketChannel {
  _ScriptedChannel(this.requests, this.answer) {
    _incoming.add(
      jsonEncode({
        'jsonrpc': '2.0',
        'method': 'event',
        'params': {'type': 'gateway.ready', 'payload': <String, dynamic>{}},
      }),
    );
  }

  final List<Map<String, dynamic>> requests;
  final Map<String, dynamic> Function(Map<String, dynamic> frame) answer;
  final StreamController<dynamic> _incoming = StreamController<dynamic>();

  @override
  Future<void> get ready async {}

  @override
  Stream<dynamic> get stream => _incoming.stream;

  @override
  late final WebSocketSink sink = _Sink((data) {
    final frame = Map<String, dynamic>.from(jsonDecode(data as String) as Map);
    requests.add(frame);
    final reply = answer(frame);
    _incoming.add(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': frame['id'],
        if (reply.containsKey('error'))
          'error': reply['error']
        else
          'result': reply,
      }),
    );
  });

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Sink implements WebSocketSink {
  _Sink(this.onAdd);

  final void Function(dynamic) onAdd;
  final Completer<void> _done = Completer<void>();

  @override
  void add(dynamic data) => onAdd(data);

  @override
  Future<void> get done => _done.future;

  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    if (!_done.isCompleted) _done.complete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('F1-6: a -32601 for session.cwd.set leaves the projects center '
      'usable', () async {
    final requests = <Map<String, dynamic>>[];
    final client = TuiGatewayClient(
      SavedConnection(
        id: 'review3-cwd',
        label: 'Review 3 cwd',
        host: 'hermes.local',
        port: 8642,
        apiKey: 'test-only',
      ),
      dashboard: _TicketDashboard(),
      channelFactory: (_, _) => _ScriptedChannel(
        requests,
        (frame) => switch (frame['method']) {
          'session.cwd.set' => {
            'error': {'code': -32601, 'message': 'unknown method'},
          },
          'projects.tree' => {'projects': <Object>[]},
          _ => <String, dynamic>{},
        },
      ),
    );
    addTearDown(client.close);

    await expectLater(
      client.setSessionWorkingDirectory('runtime-a', '/srv/app'),
      throwsA(
        isA<DesktopControlFailure>().having(
          (f) => f.kind,
          'kind',
          DesktopControlFailureKind.unsupported,
        ),
      ),
    );
    await client.projectTree();
    expect(requests.where((f) => f['method'] == 'projects.tree'), hasLength(1));
  });
}
