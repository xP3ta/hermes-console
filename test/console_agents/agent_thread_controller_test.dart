// AgentThreadController and AgentSessionsController against the fake
// service on a real socket (plan §3.2 lane A): resume/live overlap without
// duplicates, live frames that beat the answer, session.gap → history,
// open_approvals after reconnecting, approval.answered from another socket,
// once/deny only, signed_out / no_chat_mode / exit, uncertain sends, and
// the list (cwd filter, paging, create, delete).
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_sessions_controller.dart';
import 'package:hermes_android/core/console_agents/agent_thread_controller.dart';
import 'package:hermes_android/core/console_agents/agent_timeline.dart';
import 'package:hermes_android/core/console_agents/console_agents_client.dart';
import 'package:hermes_android/core/console_agents/console_agents_endpoint.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_models.dart';
import 'package:hermes_android/core/models/activity_snapshot.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart'
    show GatewayReconnectBackoff;

import 'support/fake_console_agents_server.dart';
import 'support/wait.dart';

const _token = 'tok_thread_tests_0123456789abcdef';

void main() {
  late FakeConsoleAgentsServer server;
  final clients = <ConsoleAgentsClient>[];
  final threads = <AgentThreadController>[];

  setUp(() async {
    server = await FakeConsoleAgentsServer.start();
    server.validTokens.add(_token);
  });

  tearDown(() async {
    for (final t in threads) {
      t.dispose();
    }
    threads.clear();
    for (final c in clients) {
      await c.dispose();
    }
    clients.clear();
    await server.close();
  });

  ConsoleAgentsClient client({bool readOnly = false}) {
    final c = ConsoleAgentsClient(
      endpoint: ConsoleAgentsEndpoint.parse(server.baseUrl),
      bearer: ({bool forceRefresh = false}) async => _token,
      readOnly: readOnly,
      backoff: GatewayReconnectBackoff(
        base: const Duration(milliseconds: 5),
        random: () => 1,
      ),
      requestTimeout: const Duration(seconds: 5),
      readyTimeout: const Duration(seconds: 5),
    );
    clients.add(c);
    return c;
  }

  AgentSession sessionOf(FakeAgentSession s) =>
      AgentSession.fromJson(s.toJson())!;

  Future<AgentThreadController> open(
    ConsoleAgentsClient c,
    FakeAgentSession s,
  ) async {
    final t = AgentThreadController.open(c, sessionOf(s));
    threads.add(t);
    await waitFor(() => !t.loading);
    return t;
  }

  List<String> texts(AgentThreadController t) => [
    for (final i in t.items)
      switch (i) {
        AgentUserItem(:final text) => 'user:$text',
        AgentAssistantItem(:final text) => 'bot:$text',
        AgentStepItem(:final step) => 'step:${step.label}:${step.status.name}',
        AgentNoticeItem(:final kind) => 'notice:${kind.name}',
      },
  ];

  test('resume answer and live frames overlap: no duplicates, no loss', () async {
    final s = server.seedSession();
    server.emit(s.id, 'user.message', {'id': 'x1', 'text': 'hola'});
    server.emit(s.id, 'turn.start', {});
    server.emit(s.id, 'message', {'id': 'm1', 'text': 'primera'});
    var once = true;
    // Seq 4 is live AND in the answer; seq 5 is live only and arrives
    // before the answer.
    server.beforeAnswer = (socket, method, p) {
      if (method == 'session.resume' && once) {
        socket.subscribed.add(s.id);
        server.emit(s.id, 'message', {'id': 'm2', 'text': 'segunda'});
      }
    };
    server.beforeWrite = (socket, method, p) {
      if (method == 'session.resume' && once) {
        once = false;
        server.emit(s.id, 'message', {'id': 'm3', 'text': 'tercera'});
      }
    };
    final t = await open(client(), s);
    expect(texts(t), [
      'user:hola',
      'bot:primera',
      'bot:segunda',
      'bot:tercera',
    ]);
    expect(t.lastSeq, 5);
    expect(t.items.map((i) => i.key).toSet(), hasLength(4));
  });

  test('session.gap → history from the last applied seq', () async {
    final s = server.seedSession();
    final c = client();
    final t = await open(c, s);
    server.emit(s.id, 'turn.start', {});
    await waitFor(() => t.lastSeq == 1);
    // Two events this socket never got.
    server.emit(s.id, 'message', {'id': 'a', 'text': 'perdido 1'}, send: false);
    server.emit(s.id, 'message', {'id': 'b', 'text': 'perdido 2'}, send: false);
    server.gap(s.id, server.lastSocket, 2);
    await waitFor(() => t.lastSeq == 3);
    expect(server.framesOf('session.history').single['params']['after_seq'], 1);
    expect(texts(t), ['bot:perdido 1', 'bot:perdido 2']);
  });

  test('a new socket resumes from the last seq; open_approvals wins', () async {
    final s = server.seedSession();
    final c = client();
    final t = await open(c, s);
    server.emit(s.id, 'approval.request', {
      'request_id': 'acp-0',
      'title': 'Run this command?',
      'command': 'echo hi',
      'choices': ['deny', 'once'],
      'cwd': s.cwd,
    });
    await waitFor(() => t.openApprovals.length == 1);
    final seqBefore = t.lastSeq;
    // While this phone is away another device answers acp-0 and the agent
    // opens acp-1.
    server.beforeAnswer = (socket, method, p) {
      if (method != 'session.resume') return;
      server.beforeAnswer = null;
      server.emit(s.id, 'approval.answered', {
        'request_id': 'acp-0',
        'choice': 'deny',
      }, send: false);
      server.emit(s.id, 'approval.request', {
        'request_id': 'acp-1',
        'title': 'Edit file?',
        'command': 'patch app.dart',
        'choices': ['deny', 'once'],
        'cwd': s.cwd,
      }, send: false);
    };
    final generation = c.status.value.generation;
    await server.closeSocket(server.lastSocket, consoleAgentsCloseExpired);
    await waitFor(() => c.status.value.generation > generation);
    await waitFor(() => server.framesOf('session.resume').length == 2);
    await waitFor(() => t.openApprovals.map((a) => a.requestId).join() == 'acp-1');
    expect(
      server.framesOf('session.resume').last['params']['after_seq'],
      seqBefore,
    );
  });

  test('approval.answered from another socket closes the card', () async {
    final s = server.seedSession();
    final mine = await open(client(), s);
    final other = await open(client(), s);
    server.emit(s.id, 'approval.request', {
      'request_id': 'acp-0',
      'title': 'Run this command?',
      'command': 'echo hi',
      'choices': ['deny', 'once'],
      'cwd': s.cwd,
    });
    await waitFor(
      () => mine.openApprovals.isNotEmpty && other.openApprovals.isNotEmpty,
    );
    await other.respond('acp-0', AgentApprovalChoice.once);
    expect(other.openApprovals, isEmpty, reason: 'closed on the {} answer');
    await waitFor(() => mine.openApprovals.isEmpty);
    expect(server.framesOf('approval.respond').single['params']['choice'],
        'once');
  });

  test('a deny-only card ignores «once»', () async {
    final s = server.seedSession();
    final t = await open(client(), s);
    server.emit(s.id, 'approval.request', {
      'request_id': 'acp-9',
      'title': 'Delete?',
      'command': 'rm -rf build',
      'choices': ['deny'],
      'cwd': s.cwd,
    });
    await waitFor(() => t.openApprovals.isNotEmpty);
    expect(t.openApprovals.single.choices, [AgentApprovalChoice.deny]);
    await t.respond('acp-9', AgentApprovalChoice.once);
    expect(server.framesOf('approval.respond'), isEmpty);
    await t.respond('acp-9', AgentApprovalChoice.deny);
    expect(server.framesOf('approval.respond').single['params']['choice'],
        'deny');
  });

  test('delta streams, message replaces it, tool.end keeps the name', () async {
    final s = server.seedSession();
    final t = await open(client(), s);
    server.emit(s.id, 'turn.start', {});
    server.emit(s.id, 'delta', {'text': 'Ho'});
    server.emit(s.id, 'delta', {'text': 'la'});
    await waitFor(() => t.streamingText == 'Hola');
    expect(t.running, isTrue);
    server.emit(s.id, 'tool.start', {
      'tool_id': 't1',
      'name': 'terminal',
      'detail': 'echo hi',
    });
    server.emit(s.id, 'tool.end', {
      'tool_id': 't1',
      'name': '',
      'ok': true,
      'ms': 12,
    });
    server.emit(s.id, 'message', {'id': 'm1', 'text': 'Hola mundo'});
    server.emit(s.id, 'turn.end', {'outcome': 'done'});
    await waitFor(() => !t.running);
    expect(t.streamingText, isEmpty);
    expect(texts(t), ['step:terminal:done', 'bot:Hola mundo']);
    final step = (t.items.first as AgentStepItem).step;
    expect(step.duration, const Duration(milliseconds: 12));
    // The chat's own projection of a command step: the program, not its
    // arguments (ActivityStep.detail → sanitizeActivityDetail).
    expect(step.detail, startsWith('echo'));
  });

  test('signed_out, no_chat_mode and exit become notices', () async {
    final s = server.seedSession();
    final t = await open(client(), s);
    server.emit(s.id, 'session.error', {
      'message': 'not signed in',
      'kind': 'signed_out',
      'login': 'opencode auth login',
    });
    server.emit(s.id, 'session.error', {
      'message': 'no ACP',
      'kind': 'no_chat_mode',
    });
    server.emit(s.id, 'exit', {'code': 1, 'reason': 'boom'});
    await waitFor(() => t.items.length == 3);
    final notices = t.items.cast<AgentNoticeItem>();
    expect(notices.map((n) => n.kind), [
      AgentNoticeKind.signedOut,
      AgentNoticeKind.noChatMode,
      AgentNoticeKind.exit,
    ]);
    expect(notices.first.login, 'opencode auth login');
    expect(notices.last.text, 'boom');
    expect(t.session.state, AgentSessionState.stopped);
  });

  // Plugin c58: a stop someone asked for (here a SIGHUP's 129) is said once
  // as interrupted, never as an unexpected end.
  test('a requested stop is interrupted, not a failure', () async {
    final s = server.seedSession();
    final t = await open(client(), s);
    server.emit(s.id, 'turn.start', {});
    server.emit(s.id, 'turn.end', {'outcome': 'interrupted', 'stopped': true});
    server.emit(s.id, 'exit', {
      'code': 129,
      'reason': 'Claude Code stopped unexpectedly (exit code 129)',
      'stopped': true,
      'stopped_by': 'owner',
    });
    await waitFor(() => t.session.state == AgentSessionState.stopped);
    final notices = t.items.whereType<AgentNoticeItem>().toList();
    expect(notices.map((n) => n.kind), [AgentNoticeKind.interrupted]);
  });

  test('a send lost with the socket and not run becomes «not sent»', () async {
    final s = server.seedSession();
    final c = client();
    final t = await open(c, s);
    server.handlers['session.send'] = (socket, p) async {
      server.handlers.remove('session.send');
      await server.closeSocket(socket, 1011);
      return FakeConsoleAgentsServer.noAnswer;
    };
    final sent = t.send('¿sigues ahí?');
    await waitFor(
      () => t.items.whereType<AgentUserItem>().any(
        (i) => i.state != AgentSendState.sending,
      ),
    );
    await sent;
    await waitFor(
      () =>
          t.items.whereType<AgentUserItem>().single.state ==
          AgentSendState.notSent,
    );
    expect(server.framesOf('session.resume'), hasLength(2));
    // The person retries: same bubble, delivered once.
    await t.retry(t.items.whereType<AgentUserItem>().single);
    await waitFor(
      () =>
          t.items.whereType<AgentUserItem>().single.state ==
          AgentSendState.sent,
    );
    expect(t.items.whereType<AgentUserItem>(), hasLength(1));
  });

  test('a send lost with the socket but run is settled by the echo', () async {
    final s = server.seedSession();
    final c = client();
    final t = await open(c, s);
    server.handlers['session.send'] = (socket, p) async {
      server.handlers.remove('session.send');
      server.emit(s.id, 'user.message', {
        'id': p['id'],
        'text': p['text'],
      }, send: false);
      await server.closeSocket(socket, 1011);
      return FakeConsoleAgentsServer.noAnswer;
    };
    await t.send('ejecuta los tests');
    await waitFor(() => server.framesOf('session.resume').length == 2);
    await waitFor(
      () =>
          t.items.whereType<AgentUserItem>().single.state ==
          AgentSendState.sent,
    );
    expect(texts(t), ['user:ejecuta los tests']);
    expect(server.framesOf('session.send'), hasLength(1));
  });

  test('create: live events before the answer are kept', () async {
    final c = client();
    server.beforeWrite = (socket, method, p) {
      if (method != 'session.create') return;
      final id = server.sessions.keys.last;
      server.emit(id, 'session.state', {'state': 'idle'});
      server.emit(id, 'session.info', {'model': 'Big Pickle'});
      server.emit(id, 'session.models', {
        'options': [
          {'id': 'opencode/big-pickle', 'label': 'Big Pickle', 'detail': ''},
        ],
      });
    };
    final t = await AgentThreadController.create(
      c,
      agent: 'opencode',
      cwd: '/srv/projects/app',
    );
    threads.add(t);
    expect(t.lastSeq, 4);
    expect(t.session.state, AgentSessionState.idle);
    expect(t.session.model, 'Big Pickle');
    expect(t.models.single.id, 'opencode/big-pickle');
    await t.setModel('opencode/big-pickle');
    expect(
      server.framesOf('session.set_model').single['params']['model'],
      'opencode/big-pickle',
    );
  });

  test('a deleted thread reports not_found and stops', () async {
    final s = server.seedSession();
    final gone = sessionOf(s);
    server.sessions.remove(s.id);
    final t = AgentThreadController.open(client(), gone);
    threads.add(t);
    await waitFor(() => t.loadError != null);
    expect(
      t.loadError,
      isA<ConsoleAgentsRpcException>().having(
        (e) => e.reason,
        'reason',
        ConsoleAgentsRpcReason.notFound,
      ),
    );
    expect(t.session.state, AgentSessionState.stopped);
  });

  test('dispose detaches the thread', () async {
    final s = server.seedSession();
    final t = AgentThreadController.open(client(), sessionOf(s));
    await waitFor(() => !t.loading);
    t.dispose();
    await waitFor(() => server.framesOf('session.detach').isNotEmpty);
  });

  // Android integration H9: a live frame has no `ts` (PROTOCOL §4); its row
  // gets the time it arrived, so a Hilo keeps it after what was read.
  test('a live row gets the time it arrived, after the history', () async {
    final s = server.seedSession();
    server.emit(s.id, 'message', {'id': 'm0', 'text': 'antes'});
    final t = AgentThreadController.open(client(), sessionOf(s));
    addTearDown(t.dispose);
    await waitFor(() => !t.loading && t.items.isNotEmpty);
    final before = t.items.single.at;
    expect(before, greaterThan(0));
    server.emit(s.id, 'message', {'id': 'm1', 'text': 'en vivo'});
    await waitFor(() => t.items.length == 2);
    expect(t.items.last.at, greaterThanOrEqualTo(before));
  });

  test('two screens on one client: only the last one detaches', () async {
    final s = server.seedSession();
    final c = client();
    final a = AgentThreadController.open(c, sessionOf(s));
    final b = AgentThreadController.open(c, sessionOf(s));
    await waitFor(() => !a.loading && !b.loading);
    a.dispose();
    server.emit(s.id, 'message', {'id': 'm1', 'text': 'sigue llegando'});
    await waitFor(() => b.items.isNotEmpty);
    expect(server.framesOf('session.detach'), isEmpty);
    b.dispose();
    await waitFor(() => server.framesOf('session.detach').length == 1);
  });

  group('sessions list', () {
    test('lists one folder, pages with before, creates and deletes', () async {
      for (var i = 0; i < 5; i++) {
        server.seedSession(title: 'app $i', updatedAt: 1700000100.0 + i);
      }
      server.seedSession(cwd: '/srv/projects/site', title: 'site');
      final list = AgentSessionsController(
        client(),
        cwd: '/srv/projects/app',
        pageSize: 2,
      );
      addTearDown(list.dispose);
      await list.refresh();
      expect(list.agents, hasLength(3));
      expect(list.sessions.map((s) => s.title), ['app 4', 'app 3']);
      expect(list.hasMore, isTrue);
      await list.loadMore();
      expect(list.sessions.map((s) => s.title), [
        'app 4',
        'app 3',
        'app 2',
        'app 1',
      ]);
      expect(
        server.framesOf('session.list').last['params']['before'],
        1700000103.0,
      );
      await list.loadMore();
      await list.loadMore();
      expect(list.hasMore, isFalse);
      expect(list.sessions, hasLength(5));

      final thread = await list.createThread(
        agent: 'opencode',
        folder: '/srv/projects/app',
      );
      expect(thread, isNotNull);
      threads.add(thread!);
      expect(list.sessions.first.id, thread.session.id);

      final victim = list.sessions[1];
      expect(await list.delete(victim), isTrue);
      expect(list.sessions.any((s) => s.id == victim.id), isFalse);
      expect(server.sessions.containsKey(victim.id), isFalse);

      expect(await list.rename(list.sessions.first, 'nuevo'), isTrue);
      expect(list.sessions.first.title, 'nuevo');
      expect(await list.close(list.sessions.first), isTrue);
      expect(list.sessions.first.state, AgentSessionState.stopped);
    });

    test('a refused create surfaces the reason', () async {
      server.handlers['session.create'] = (_, _) =>
          throw FakeRpcError(-32000, 'cwd', 'forbidden_cwd');
      final list = AgentSessionsController(client());
      addTearDown(list.dispose);
      await list.refresh();
      final thread = await list.createThread(agent: 'opencode', folder: '/etc');
      expect(thread, isNull);
      expect(
        list.actionError,
        isA<ConsoleAgentsRpcException>().having(
          (e) => e.reason,
          'reason',
          ConsoleAgentsRpcReason.forbiddenCwd,
        ),
      );
    });

    test('a connection that cannot reach agents says so', () async {
      final c = ConsoleAgentsClient(
        endpoint: ConsoleAgentsEndpoint.parse(server.baseUrl),
        bearer: ({bool forceRefresh = false}) async => null,
      );
      clients.add(c);
      final list = AgentSessionsController(c);
      addTearDown(list.dispose);
      await list.refresh();
      expect(
        list.error,
        isA<ConsoleAgentsException>().having(
          (e) => e.kind,
          'kind',
          ConsoleAgentsFailureKind.authUnsupported,
        ),
      );
    });
  });

  test('steps reuse the chat model', () {
    // Compile-time guard: the timeline's steps are the chat's ActivityStep.
    const item = AgentStepItem(
      key: 'k',
      step: ActivityStep(
        id: 'k',
        kind: ActivityStepKind.tool,
        label: 'read_file',
        status: ActivityStepStatus.done,
      ),
    );
    expect(item.step.kind, ActivityStepKind.tool);
  });

  // Review 1, finding 3: a read-only connection lists and reads; every
  // write, and `session.resume` (it starts the agent), is refused on the
  // phone before a frame is written.
  test('read-only: lists and reads; nothing else reaches the wire', () async {
    final s = server.seedSession(title: 'Leer');
    server.emit(s.id, 'user.message', {'id': 'x1', 'text': 'hola'});
    server.emit(s.id, 'turn.start', {});
    server.emit(s.id, 'message', {'id': 'm1', 'text': 'respuesta'});
    server.emit(s.id, 'turn.end', {'reason': 'end_turn'});
    server.emit(s.id, 'approval.request', {
      'request_id': 'acp-ro',
      'title': 'Run?',
      'command': 'ls',
      'choices': ['deny', 'once'],
      'cwd': '/srv/projects/app',
    });
    final c = client(readOnly: true);

    final sessions = AgentSessionsController(c);
    addTearDown(sessions.dispose);
    await sessions.refresh();
    expect(sessions.error, isNull);
    expect(sessions.sessions.map((x) => x.id), [s.id]);

    final t = await open(c, s);
    expect(t.loadError, isNull);
    expect(texts(t), containsAll(['user:hola', 'bot:respuesta']));

    Matcher refused() => throwsA(isA<ConsoleAgentsReadOnly>());
    await expectLater(t.send('otra'), refused());
    await t.stop();
    expect(t.lastError, isA<ConsoleAgentsReadOnly>());
    t.clearError();
    await t.setModel('big');
    expect(t.lastError, isA<ConsoleAgentsReadOnly>());
    t.clearError();
    await t.rename('nuevo');
    expect(t.lastError, isA<ConsoleAgentsReadOnly>());
    await t.reload();
    expect(t.loadError, isNull);

    expect(
      await sessions.createThread(agent: 'opencode', folder: s.cwd),
      isNull,
    );
    expect(sessions.actionError, isA<ConsoleAgentsReadOnly>());
    final row = sessions.sessions.single;
    expect(await sessions.rename(row, 'x'), isFalse);
    expect(await sessions.close(row), isFalse);
    expect(await sessions.delete(row), isFalse);

    await expectLater(
      c.createSession(agent: 'opencode', cwd: s.cwd),
      refused(),
    );
    await expectLater(c.resumeSession(s.id), refused());
    await expectLater(c.send(s.id, 'x'), refused());
    await expectLater(c.stopTurn(s.id), refused());
    await expectLater(c.setModel(s.id, 'big'), refused());
    await expectLater(
      c.respondApproval(s.id, 'acp-ro', AgentApprovalChoice.once),
      refused(),
    );
    await expectLater(c.rename(s.id, 'x'), refused());
    await expectLater(c.closeSession(s.id), refused());
    await expectLater(c.deleteSession(s.id), refused());
    await expectLater(c.detach(s.id), refused());
    await expectLater(c.request('session.anything_new'), refused());

    t.dispose();
    threads.remove(t);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    for (final method in const [
      'session.create',
      'session.resume',
      'session.send',
      'session.stop',
      'session.set_model',
      'approval.respond',
      'session.rename',
      'session.close',
      'session.delete',
      'session.detach',
      'session.anything_new',
    ]) {
      expect(server.framesOf(method), isEmpty, reason: method);
    }
    expect(server.framesOf('session.history'), isNotEmpty);
    expect(server.framesOf('session.list'), isNotEmpty);
    expect(s.title, 'Leer');
    expect(server.sessions, hasLength(1));
  });
}
