// The plugin's review r1 (console-agents 25ccc45, PROTOCOL §9.5) as the app
// meets it, over real loopback sockets against the fake bridge: the new
// `session.error` kinds, short history pages, an approval that is no longer
// valid, and the plugin switched off (close 4403).
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_thread_controller.dart';
import 'package:hermes_android/core/console_agents/agent_timeline.dart';
import 'package:hermes_android/core/console_agents/console_agents_client.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_hub.dart';
import 'package:hermes_android/core/console_agents/console_agents_models.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/services/connection_manager.dart'
    show DashboardClient;

import 'support/fake_console_agents_server.dart';
import 'support/wait.dart';

const _cookie = 'hermes_session_at=SENTINEL_COOKIE_r1';

void main() {
  late FakeConsoleAgentsServer server;
  late ConsoleAgentsHub hub;
  late ConsoleAgentsLease lease;
  late ConsoleAgentsClient client;

  setUp(() async {
    server = await FakeConsoleAgentsServer.start(bridge: true)
      ..mode = 'personal'
      ..loginCookie = _cookie;
    final base = Uri.parse(server.baseUrl);
    hub = ConsoleAgentsHub(
      healthProbe: (_) async => false,
      dashboardSource: (_) {
        final dashboard = DashboardClient(
          host: base.host,
          port: base.port,
          useHttps: false,
          basicUser: 'ana',
          basicPass: 'synthetic-pass',
        );
        return (
          bearer: dashboard.consoleAgentsBearer,
          request: dashboard.consoleAgentsRequest,
          close: dashboard.close,
        );
      },
    );
    lease = hub.acquire(
      SavedConnection(
        id: 'r1',
        label: 'r1',
        host: base.host,
        port: 8642,
        apiKey: '',
        dashboardUrl: server.baseUrl,
      ),
    );
    await lease.detect();
    client = lease.client..start();
  });

  tearDown(() async {
    lease.release();
    await server.close();
  });

  Future<AgentThreadController> thread() async {
    final seeded = server.seedSession(agent: 'claude', title: 'Hilo');
    final controller = AgentThreadController.open(
      client,
      (await client.listSessions()).singleWhere((s) => s.id == seeded.id),
    );
    addTearDown(controller.dispose);
    await waitFor(() => !controller.loading);
    return controller;
  }

  List<AgentNoticeKind> kinds(AgentThreadController c) => [
    for (final n in c.items.whereType<AgentNoticeItem>()) n.kind,
  ];

  /// The last event emitted has been applied.
  Future<void> applied(AgentThreadController c) =>
      waitFor(() => c.lastSeq == server.sessions[c.session.id]!.seq);

  for (final (wire, kind) in [
    ('resume_failed', AgentNoticeKind.resumeFailed),
    ('mode_unsupported', AgentNoticeKind.modeUnsupported),
    ('start_refused', AgentNoticeKind.startRefused),
    ('no_chat_mode', AgentNoticeKind.noChatMode),
  ]) {
    // The three new kinds also cover the exit; `no_chat_mode` keeps it, as
    // before.
    final exitToo = kind == AgentNoticeKind.noChatMode;
    test('$wire is said once, not again by the turn; a later run says its own '
        'end', () async {
      final c = await thread();
      final id = c.session.id;
      await c.send('Hola');
      server
        ..emit(id, 'turn.start', {})
        ..emit(id, 'session.error', {
          'kind': wire,
          'message': 'the plugin’s sentence',
          'code': -32603,
        })
        ..emit(id, 'turn.end', {'outcome': 'error', 'error': 'Other words.'})
        ..emit(id, 'exit', {'code': 1, 'reason': 'It stopped.'})
        ..emit(id, 'session.state', {'state': 'stopped'});
      await applied(c);
      final first = [kind, if (exitToo) AgentNoticeKind.exit];
      expect(kinds(c), first);
      expect(c.items.whereType<AgentNoticeItem>().first.code, -32603);
      expect(c.running, isFalse);

      // The agent starts again and dies for another reason.
      server
        ..emit(id, 'session.state', {'state': 'idle'})
        ..emit(id, 'exit', {'code': 9, 'reason': 'Killed.'});
      await applied(c);
      expect(kinds(c), [...first, AgentNoticeKind.exit]);
    });
  }

  test('too_long and a numbered error keep the thread going; a turn error '
      'in the same words is not repeated, another one is', () async {
    final c = await thread();
    final id = c.session.id;
    await c.send('Hola');
    server
      ..emit(id, 'turn.start', {})
      ..emit(id, 'session.error', {'kind': 'too_long', 'message': 'long'})
      ..emit(id, 'turn.end', {'outcome': 'done'});
    await applied(c);
    expect(kinds(c), [AgentNoticeKind.tooLong]);

    await c.send('Otra');
    server
      ..emit(id, 'turn.start', {})
      ..emit(id, 'session.error', {'code': -32001, 'message': 'It failed (1).'})
      ..emit(id, 'turn.end', {'outcome': 'error', 'error': 'It failed (1).'});
    await applied(c);
    expect(kinds(c), [AgentNoticeKind.tooLong, AgentNoticeKind.sessionError]);

    await c.send('Y otra');
    server
      ..emit(id, 'turn.start', {})
      ..emit(id, 'session.error', {'message': 'Could not switch the model.'})
      ..emit(id, 'turn.end', {'outcome': 'error', 'error': 'Too many steps.'});
    await applied(c);
    expect(kinds(c).skip(2), [
      AgentNoticeKind.sessionError,
      AgentNoticeKind.turnError,
    ]);
  });

  test('history pages shorter than asked are all read', () async {
    final seeded = server.seedSession(agent: 'claude', title: 'Largo');
    for (var i = 0; i < 60; i++) {
      server.emit(seeded.id, 'user.message', {'id': 'm$i', 'text': 'n$i'});
    }
    server.pageRows = 1;
    final c = AgentThreadController.open(
      client,
      (await client.listSessions()).single,
    );
    addTearDown(c.dispose);
    await waitFor(
      () => !c.loading && c.items.length == 60,
      timeout: const Duration(seconds: 20),
    );
    expect(server.framesOf('session.history').length, greaterThan(40));
  });

  test('a request id is passed back as it came, and an answer that is '
      'refused closes the card without an error', () async {
    final c = await thread();
    const opaque = 'apr_Zm9v/YmFy+.=:7';
    server.emit(c.session.id, 'approval.request', {
      'request_id': opaque,
      'title': 'Run?',
      'command': 'ls',
      'choices': ['once', 'deny'],
    });
    await applied(c);
    // The agent's process went and took the card with it, unheard here.
    server.sessions[c.session.id]!.openApprovals.clear();
    await c.respond(opaque, AgentApprovalChoice.once);
    expect(
      server.framesOf('approval.respond').single['params']['request_id'],
      opaque,
    );
    expect(c.openApprovals, isEmpty);
    expect(c.lastError, isNull);
    expect(kinds(c), [AgentNoticeKind.approvalExpired]);
  });

  test('4403 «plugin disabled» stops retrying; switched on again, the next '
      'start connects', () async {
    await client.listAgents();
    final tickets = server.ticketPosts;
    server.pluginPresent = false;
    await server.lastSocket.socket.close(4403, 'plugin disabled');
    await waitFor(
      () => client.status.value.state == ConsoleAgentsConnectionState.failed,
    );
    expect(
      client.status.value.failure,
      ConsoleAgentsFailureKind.pluginDisabled,
    );
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(server.ticketPosts, tickets);

    // Still off: asked, and said again.
    client.reconnect();
    await waitFor(
      () => client.status.value.state == ConsoleAgentsConnectionState.failed,
    );
    expect(
      client.status.value.failure,
      ConsoleAgentsFailureKind.pluginDisabled,
    );

    server.pluginPresent = true;
    client.start();
    await waitFor(() => client.status.value.ready);
    expect(server.ticketPosts, tickets + 1);
  });

  test('4403 for another reason is retried', () async {
    await client.listAgents();
    await server.lastSocket.socket.close(4403, 'origin');
    await waitFor(
      () => server.sockets.length == 2 && client.status.value.ready,
    );
  });
}
