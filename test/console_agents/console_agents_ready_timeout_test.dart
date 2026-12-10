import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_client.dart';
import 'package:hermes_android/core/console_agents/console_agents_endpoint.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart'
    show GatewayReconnectBackoff;
import 'package:web_socket_channel/web_socket_channel.dart';

import 'support/fake_console_agents_server.dart';
import 'support/wait.dart';

const _token = 'tok_SENTINEL_ready_timeout_0b1c2d3e';

/// A socket whose upgrade never finishes in time: `ready` stays pending.
class _NeverReadyChannel implements WebSocketChannel {
  final _NeverReadySink _sink = _NeverReadySink();

  bool get closed => _sink.closeCalls > 0;

  @override
  Future<void> get ready => Completer<void>().future;

  @override
  Stream<dynamic> get stream => const Stream<dynamic>.empty();

  @override
  WebSocketSink get sink => _sink;

  @override
  String? get protocol => null;

  @override
  int? get closeCode => null;

  @override
  String? get closeReason => null;

  // The stream-channel helpers are never used by the client.
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);
}

class _NeverReadySink implements WebSocketSink {
  int closeCalls = 0;

  @override
  void add(dynamic data) {}

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<void> addStream(Stream<dynamic> stream) async {}

  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    closeCalls++;
  }

  @override
  Future<void> get done => Completer<void>().future;
}

void main() {
  test('a socket that misses the ready timeout is closed', () async {
    final server = await FakeConsoleAgentsServer.start();
    server.validTokens.add(_token);
    addTearDown(server.close);
    final channels = <_NeverReadyChannel>[];
    final client = ConsoleAgentsClient(
      endpoint: ConsoleAgentsEndpoint.parse(server.baseUrl),
      bearer: ({bool forceRefresh = false}) async => _token,
      backoff: GatewayReconnectBackoff(
        base: const Duration(seconds: 30),
        random: () => 1,
      ),
      requestTimeout: const Duration(seconds: 5),
      readyTimeout: const Duration(milliseconds: 50),
      channelFactory: (uri, headers) {
        final channel = _NeverReadyChannel();
        channels.add(channel);
        return channel;
      },
    );
    addTearDown(client.dispose);

    client.start();
    await waitFor(() => channels.isNotEmpty);
    await waitFor(
      () =>
          client.status.value.state !=
          ConsoleAgentsConnectionState.connecting,
    );

    expect(
      channels.single.closed,
      isTrue,
      reason: 'the timed-out socket was left open',
    );
  });
}
