// Family T: the tools a helper used, kept per helper from its root agent's
// stream (`subagent.tool`, §10.17) for «Agentes»: each new tool closes the
// one before, `subagent.complete` closes the last, at most 200 are kept.
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_thread_controller.dart';
import 'package:hermes_android/core/console_agents/console_agents_client.dart';
import 'package:hermes_android/core/console_agents/console_agents_endpoint.dart';
import 'package:hermes_android/core/console_agents/console_agents_models.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart'
    show GatewayReconnectBackoff;

import '../support/fake_console_agents_server.dart';
import '../support/wait.dart';

const _token = 'tok_t_steps_tests_0123456789abcdef';

void main() {
  late FakeConsoleAgentsServer server;
  late ConsoleAgentsClient client;
  final threads = <AgentThreadController>[];

  setUp(() async {
    server = await FakeConsoleAgentsServer.start();
    server.validTokens.add(_token);
    client = ConsoleAgentsClient(
      endpoint: ConsoleAgentsEndpoint.parse(server.baseUrl),
      bearer: ({bool forceRefresh = false}) async => _token,
      backoff: GatewayReconnectBackoff(
        base: const Duration(milliseconds: 5),
        random: () => 1,
      ),
      requestTimeout: const Duration(seconds: 5),
      readyTimeout: const Duration(seconds: 5),
    );
  });

  tearDown(() async {
    for (final t in threads) {
      t.dispose();
    }
    threads.clear();
    await client.dispose();
    await server.close();
  });

  Future<AgentThreadController> open(FakeAgentSession s) async {
    final t = AgentThreadController.open(
      client,
      AgentSession.fromJson(s.toJson())!,
    );
    threads.add(t);
    await waitFor(() => !t.loading);
    return t;
  }

  void tool(FakeAgentSession s, String id, String name, String preview) =>
      server.emit(s.id, 'subagent.tool', {
        'subagent_id': id,
        'goal': 'Escribir las pruebas',
        'tool_name': name,
        'tool_preview': preview,
        'tool_count': 1,
      });

  test('a new tool closes the one before; complete closes the last', () async {
    final s = server.seedSession();
    tool(s, 'sa-1', 'read_file', 'README.md');
    tool(s, 'sa-1', 'terminal', 'npm test');
    tool(s, 'sa-2', 'search_files', 'avatar');
    var t = await open(s);
    var steps = t.subagentSteps('sa-1');
    expect([for (final x in steps) x.tool], ['read_file', 'terminal']);
    expect([for (final x in steps) x.preview], ['README.md', 'npm test']);
    expect(steps.first.open, isFalse);
    expect(steps.last.open, isTrue, reason: 'the one in hand');
    // Another helper's tools are its own.
    expect(t.subagentSteps('sa-2').single.tool, 'search_files');
    expect(t.subagentSteps('nobody'), isEmpty);
    t.dispose();
    threads.remove(t);
    server.emit(s.id, 'subagent.complete', {
      'subagent_id': 'sa-1',
      'status': 'completed',
    });
    t = await open(s);
    steps = t.subagentSteps('sa-1');
    expect(steps, hasLength(2));
    expect(steps.every((x) => !x.open), isTrue);
  });

  test('at most 200 tools a helper, the newest kept', () async {
    final s = server.seedSession();
    for (var i = 0; i < 205; i++) {
      tool(s, 'sa-1', 'read_file', 'f$i.dart');
    }
    final t = await open(s);
    final steps = t.subagentSteps('sa-1');
    expect(steps, hasLength(AgentThreadController.maxSubagentSteps));
    expect(steps.first.preview, 'f5.dart');
    expect(steps.last.preview, 'f204.dart');
  });
}
