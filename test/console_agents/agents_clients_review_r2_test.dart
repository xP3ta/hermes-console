// The clients' review r2 (A-5, A-6) over real loopback sockets against the
// fake bridge: the thread feed keeps one client for a while and offers no
// thread of an unavailable server; a thread whose resume was refused asks for
// it again before sending, so the answer arrives on its socket.
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_chats_feed.dart';
import 'package:hermes_android/core/console_agents/agent_thread_controller.dart';
import 'package:hermes_android/core/console_agents/agent_timeline.dart';
import 'package:hermes_android/core/console_agents/console_agents_client.dart';
import 'package:hermes_android/core/console_agents/console_agents_hub.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/services/connection_manager.dart'
    show DashboardClient;

import 'support/fake_console_agents_server.dart';
import 'support/wait.dart';

const _cookie = 'hermes_session_at=SENTINEL_COOKIE_r2';

void main() {
  late FakeConsoleAgentsServer server;
  late ConsoleAgentsHub hub;
  late SavedConnection connection;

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
    connection = SavedConnection(
      id: 'r2',
      label: 'r2',
      host: base.host,
      port: 8642,
      apiKey: '',
      dashboardUrl: server.baseUrl,
    );
  });

  tearDown(() => server.close());

  group('the thread feed', () {
    AgentChatsFeed feed({Duration linger = const Duration(seconds: 30)}) {
      final f = AgentChatsFeed(connection, hub: hub, linger: linger);
      addTearDown(f.dispose);
      return f;
    }

    test('refreshes close together share one ticket and one socket; the client '
        'is let go after a quiet while', () async {
      server.seedSession(title: 'Uno');
      final f = feed(linger: const Duration(milliseconds: 300));
      await f.refresh();
      expect(f.sessions.map((s) => s.title), ['Uno']);
      server.seedSession(title: 'Dos');
      await f.refresh();
      await f.refresh();
      expect(f.sessions, hasLength(2), reason: 'each refresh still reads');
      expect(server.ticketPosts, 1);
      expect(server.sockets, hasLength(1));
      expect(hub.liveClientCount, 1);

      await waitFor(() => hub.liveClientCount == 0);
      await f.refresh();
      expect(server.ticketPosts, 2);
    });

    test('disposing lets the client go at once', () async {
      server.seedSession();
      final f = AgentChatsFeed(connection, hub: hub);
      await f.refresh();
      expect(hub.liveClientCount, 1);
      f.dispose();
      expect(hub.liveClientCount, 0);
    });

    test(
      'a read that fails keeps the threads and lets the client go',
      () async {
        server.seedSession(title: 'Uno');
        final f = feed();
        await f.refresh();
        server.handlers['session.list'] = (_, _) =>
            throw FakeRpcError(-32000, 'busy', 'internal');
        await f.refresh();
        expect(f.sessions.map((s) => s.title), ['Uno']);
        expect(hub.liveClientCount, 0);
      },
    );

    test('a kept client whose plugin was switched off and on again reads '
        'again', () async {
      server.seedSession(title: 'Uno');
      final f = feed();
      await f.refresh();
      final lease = hub.acquire(connection);
      addTearDown(lease.release);
      await server.lastSocket.socket.close(4403, 'plugin disabled');
      await waitFor(
        () =>
            lease.client.status.value.state ==
            ConsoleAgentsConnectionState.failed,
      );
      server.seedSession(title: 'Dos');
      await f.refresh();
      expect(f.sessions, hasLength(2));
    });

    for (final (what, take)
        in <(String, void Function(FakeConsoleAgentsServer))>[
          ('the plugin is gone', (s) => s.pluginPresent = false),
          ('the service does not run', (s) => s.bridgeService = 'not_running'),
        ]) {
      test('no thread is offered once $what', () async {
        server.seedSession();
        final f = feed();
        await f.refresh();
        expect(f.sessions, hasLength(1));
        final revision = f.revision;
        take(server);
        final lease = hub.acquire(connection);
        expect((await lease.detect(force: true)).available, isFalse);
        lease.release();
        await f.refresh();
        expect(f.sessions, isEmpty);
        expect(f.revision, greaterThan(revision));
      });
    }
  });

  group('a thread the server has no room for (integration H5)', () {
    late ConsoleAgentsLease lease;

    setUp(() async {
      lease = hub.acquire(connection);
      await lease.detect();
      lease.client.start();
    });

    tearDown(() => lease.release());

    Never full(Object? _, Object? _) => throw FakeRpcError(
      -32000,
      'you run as many agents as allowed; close a session first',
      'limit',
    );

    test(
      'reads its history, and a send that finds room clears the limit',
      () async {
        final seeded = server.seedSession(title: 'Hilo');
        server.emit(seeded.id, 'message', {'id': 'm0', 'text': 'antes'});
        server.handlers['session.resume'] = full;
        final c = AgentThreadController.open(
          lease.client,
          (await lease.client.listSessions()).single,
        );
        addTearDown(c.dispose);
        await waitFor(() => !c.loading);
        expect(c.loadError, isNull);
        expect(c.items.whereType<AgentAssistantItem>(), hasLength(1));
        expect(c.limitReached, isTrue);

        server.handlers['session.send'] = full;
        await c.send('Hola');
        expect(c.limitReached, isTrue);
        expect(
          c.items.whereType<AgentUserItem>().single.state,
          AgentSendState.notSent,
        );

        // A slot was freed elsewhere.
        server.handlers.clear();
        await c.retry(c.items.whereType<AgentUserItem>().single);
        expect(c.limitReached, isFalse);
        expect(
          c.items.whereType<AgentUserItem>().single.state,
          AgentSendState.sent,
        );
        server.emit(c.session.id, 'message', {'id': 'm1', 'text': 'respuesta'});
        await waitFor(
          () => c.items.whereType<AgentAssistantItem>().any(
            (i) => i.text == 'respuesta',
          ),
        );
      },
    );

    test('a send alone can find the limit', () async {
      server.seedSession(title: 'Hilo');
      final c = AgentThreadController.open(
        lease.client,
        (await lease.client.listSessions()).single,
      );
      addTearDown(c.dispose);
      await waitFor(() => !c.loading);
      expect(c.limitReached, isFalse);
      server.handlers['session.send'] = full;
      await c.send('Hola');
      expect(c.limitReached, isTrue);
    });
  });

  group('a thread whose resume was refused', () {
    late ConsoleAgentsLease lease;

    setUp(() async {
      lease = hub.acquire(connection);
      await lease.detect();
      lease.client.start();
    });

    tearDown(() => lease.release());

    void switchAgent(bool on) =>
        server.agents[0] = {...server.agents[0], 'enabled': on};

    Future<AgentThreadController> refused() async {
      final seeded = server.seedSession(title: 'Hilo');
      server.emit(seeded.id, 'message', {'id': 'm0', 'text': 'antes'});
      switchAgent(false);
      final c = AgentThreadController.open(
        lease.client,
        (await lease.client.listSessions()).single,
      );
      addTearDown(c.dispose);
      await waitFor(() => !c.loading);
      expect(c.items.whereType<AgentAssistantItem>(), hasLength(1));
      return c;
    }

    List<Object?> writes() => [
      for (final (_, frame) in server.frames)
        if (frame['method'] == 'session.resume' ||
            frame['method'] == 'session.send')
          frame['method'],
    ];

    test('resumes before the next send, and the answer arrives', () async {
      final c = await refused();
      expect(writes(), ['session.resume']);
      // Switched on from another device.
      switchAgent(true);
      await c.send('Hola');
      expect(writes(), ['session.resume', 'session.resume', 'session.send']);
      server.emit(c.session.id, 'message', {'id': 'm1', 'text': 'respuesta'});
      await waitFor(
        () => c.items.whereType<AgentAssistantItem>().any(
          (i) => i.text == 'respuesta',
        ),
      );
      expect(
        c.items.whereType<AgentUserItem>().single.state,
        AgentSendState.sent,
      );

      // Subscribed now: no further resume.
      await c.send('Otra');
      expect(writes().last, 'session.send');
      expect(writes().where((m) => m == 'session.resume'), hasLength(2));
    });

    test(
      'still refused: the send goes out and the next one asks again',
      () async {
        final c = await refused();
        server.handlers['session.send'] = (_, _) =>
            throw FakeRpcError(-32000, 'agent is off', 'refused');
        await c.send('Hola');
        expect(writes(), ['session.resume', 'session.resume', 'session.send']);
        expect(
          c.items.whereType<AgentUserItem>().single.state,
          AgentSendState.notSent,
        );
        switchAgent(true);
        server.handlers.remove('session.send');
        await c.retry(c.items.whereType<AgentUserItem>().single);
        expect(writes().sublist(3), ['session.resume', 'session.send']);
        expect(
          c.items.whereType<AgentUserItem>().single.state,
          AgentSendState.sent,
        );
      },
    );
  });
}
