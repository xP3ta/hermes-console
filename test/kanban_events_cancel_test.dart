import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/kanban.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/kanban_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Leaving the board cancels the live events stream. On a quiet board no
/// event arrives, so the socket has to close on the cancel itself, not on
/// the next event.
void main() {
  late HttpServer server;
  late StreamController<WebSocket> sockets;

  setUp(() async {
    sockets = StreamController<WebSocket>.broadcast();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      sockets.add(await WebSocketTransformer.upgrade(request));
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await sockets.close();
  });

  KanbanClient client() {
    final connection = SavedConnection(
      id: 'kanban-cancel',
      label: 'QA',
      host: '127.0.0.1',
      port: server.port,
      apiKey: 'gateway-key',
      dashboardUrl: 'http://127.0.0.1:${server.port}',
    );
    final dashboard = DashboardClient(
      host: 'hermes.local',
      manualToken: 'session-token',
      httpClientOverride: MockClient(
        (request) async => http.Response(jsonEncode({'ticket': 'tk'}), 200),
      ),
    );
    return KanbanClient(connection, dashboardClient: dashboard);
  }

  test('an event still reaches the board', () async {
    final remote = sockets.stream.first;
    final opened = Completer<void>();
    final received = <KanbanEvent>[];
    final sub = client()
        .events(onOpen: opened.complete)
        .listen(received.add);
    await opened.future.timeout(const Duration(seconds: 5));
    (await remote.timeout(const Duration(seconds: 5))).add(
      jsonEncode({
        'events': [
          {'id': 7, 'task_id': 't1', 'kind': 'updated'},
        ],
      }),
    );
    for (var i = 0; i < 50 && received.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(received, hasLength(1));
    await sub.cancel().timeout(const Duration(seconds: 2), onTimeout: () {});
  });

  test('cancelling a quiet board closes its socket at once', () async {
    final remote = sockets.stream.first;
    final opened = Completer<void>();
    final sub = client().events(onOpen: opened.complete).listen((_) {});
    await opened.future.timeout(const Duration(seconds: 5));
    final socket = await remote.timeout(const Duration(seconds: 5));
    final closed = Completer<int?>();
    socket.listen(
      (_) {},
      onDone: () {
        if (!closed.isCompleted) closed.complete(socket.closeCode);
      },
    );

    var cancelReturned = false;
    unawaited(
      sub.cancel().then((_) => cancelReturned = true),
    );
    final code = await closed.future.timeout(
      const Duration(seconds: 2),
      onTimeout: () => -1,
    );

    expect(code, 1000, reason: 'the server never saw the socket close');
    expect(cancelReturned, isTrue, reason: 'cancel() never returned');
  });

  test('a failing onOpen ends the stream and closes its socket', () async {
    final remote = sockets.stream.first;
    final errors = <Object>[];
    final done = Completer<void>();
    client()
        .events(onOpen: () => throw StateError('board gone'))
        .listen((_) {}, onError: errors.add, onDone: done.complete);
    final socket = await remote.timeout(const Duration(seconds: 5));
    final closed = Completer<void>();
    socket.listen((_) {}, onDone: closed.complete);

    await done.future.timeout(const Duration(seconds: 2));
    expect(errors.single, isA<StateError>());
    await expectLater(
      closed.future.timeout(const Duration(seconds: 2)),
      completes,
    );
  });

  test('cancelling before the socket opens leaves no socket behind', () async {
    final remote = sockets.stream.first;
    final sub = client().events().listen((_) {});
    await sub.cancel().timeout(const Duration(seconds: 2), onTimeout: () {});
    // The dial may already be on its way: whatever the server accepts
    // closes without anyone listening.
    final socket = await remote.timeout(
      const Duration(seconds: 2),
      onTimeout: () => throw TimeoutException('no dial'),
    ).then<WebSocket?>((s) => s, onError: (Object _) => null);
    if (socket == null) return;
    final closed = Completer<void>();
    socket.listen((_) {}, onDone: closed.complete);
    await expectLater(
      closed.future.timeout(const Duration(seconds: 2)),
      completes,
    );
  });
}
