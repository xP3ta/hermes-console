// A fake service with Hilos on, plus the hub and the saved connection that
// reach it over a real loopback socket (typed URL, health answered by the
// probe), for the feed and screen tests.
import 'package:hermes_android/core/console_agents/console_agents_hub.dart';
import 'package:hermes_android/core/models/connection.dart';

import 'fake_console_agents_server.dart';

const workTestToken = 'test-token-not-a-secret';

class WorkTestServer {
  WorkTestServer._(this.server, this.hub);

  final FakeConsoleAgentsServer server;
  final ConsoleAgentsHub hub;

  static Future<WorkTestServer> start({List<String>? features}) async {
    final server = await FakeConsoleAgentsServer.start();
    server.validTokens.add(workTestToken);
    server.features = features ?? FakeConsoleAgentsServer.allFeatures;
    final hub = ConsoleAgentsHub(
      healthProbe: (_) async => true,
      healthRetry: Duration.zero,
      bearerSource: (_) => (
        bearer: ({bool forceRefresh = false}) async => workTestToken,
        close: () {},
      ),
    );
    return WorkTestServer._(server, hub);
  }

  SavedConnection connection({String id = 'c1', bool readOnly = false}) =>
      SavedConnection(
        id: id,
        label: 'Mi servidor',
        host: '127.0.0.1',
        port: 8642,
        apiKey: '',
        agentsUrl: server.baseUrl,
        readOnly: readOnly,
      );

  Future<void> close() => server.close();
}
