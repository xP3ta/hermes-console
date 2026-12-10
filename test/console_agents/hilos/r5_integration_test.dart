// What the Android integration run against the real plugin found (28 Nov,
// harness-plugin 371f4b6/7b0c5d3, isolated Hermes, emulator): the server's
// English name of this computer, and the «Cambios» pane losing the commit
// message when the keyboard opened.
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_timeline.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_hub.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/agents_texts.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_thread_controller.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_scope.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_texts.dart';
import 'package:hermes_android/core/models/git_review.dart';
import 'package:hermes_android/core/work_hermes/work_git_copy.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_git_hub_gateway.dart';
import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';
import 'r2_panes_support.dart';

final _s = StringsEs();

Work _work({required Map<String, dynamic> host}) {
  final json =
      FakeConsoleAgentsServer.resultOf('work.get')['work']
          as Map<String, dynamic>;
  json['host'] = host;
  return Work.fromJson(json)!;
}

/// A thread in [state] whose team agents' turn is [turn], served by [env].
Map<String, dynamic> _serve(
  FakeWork env, {
  required String state,
  String turn = 'idle',
}) {
  final work =
      FakeConsoleAgentsServer.resultOf('work.get')['work']
          as Map<String, dynamic>;
  work['state'] = state;
  work['attention'] = null;
  work['needs_count'] = 0;
  for (final a in work['agents'] as List) {
    (a as Map)['turn'] = turn;
    // An agent without a turn of a thread that is not live has no process
    // (`state: stopped`): only then would a resume start it.
    a['state'] =
        turn == 'idle' && !const ['running', 'reviewing'].contains(state)
        ? 'stopped'
        : 'running';
  }
  env.client.answers['work.list'] = (_) => {
    'works': [work],
    'rev': work['rev'],
    'more': false,
  };
  env.client.answers['work.get'] = (_) => {
    'work': work,
    'sessions': <Object>[],
  };
  env.client.answers['session.history'] = (p) => {
    'events': [
      {
        'seq': 1,
        'type': 'user.message',
        'payload': {'text': 'Arregla el login', 'id': 'u1'},
        'ts': 1.0,
      },
      {
        'seq': 2,
        'type': 'message',
        'payload': {'id': 'm1', 'text': 'Hecho en ${p['session']}'},
        'ts': 2.0,
      },
    ],
    'more': false,
  };
  env.client.answers['session.resume'] = (p) => {
    'session': {'id': p['session'], 'agent': 'claude', 'state': 'running'},
    'events': <Object>[],
    'more': false,
    'open_approvals': <Object>[],
    'running': true,
    'subscription': 'sub_${p['session']}',
  };
  env.client.answers['work.send'] = (_) => {'delivered': 'queued'};
  return work;
}

Future<(WorkFeed, WorkThreadController)> _open(
  WidgetTester tester,
  FakeWork env,
  Map<String, dynamic> work,
) async {
  await tester.pumpWidget(workApp(const SizedBox()));
  final feed = WorkFeed.acquire(env.connection, hub: env.hub);
  await settle(tester);
  final c = WorkThreadController(feed: feed, workId: work['id'] as String);
  await settle(tester);
  return (feed, c);
}

String _code(Map<String, dynamic> work) =>
    ((work['agents'] as List).first as Map)['session'] as String;

bool _said(WorkThreadController c, String session, String text) => c
    .threadFor(session)!
    .items
    .whereType<AgentAssistantItem>()
    .any((m) => m.text == text);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });
  tearDown(() => debugWorkChangesGateway = null);

  group('this server, in the app\'s words', () {
    test('the plugin\'s «This server» is never shown', () {
      final t = WorkTexts(_s);
      final local = _work(
        host: {'id': 'local', 'kind': 'local', 'label': 'This server'},
      );
      expect(t.subtitle(local), isNot(contains('This server')));
      expect(t.subtitle(local), contains(_s.hilThisServer));
      expect(t.hostName(local.host), _s.hilThisServer);
    });

    test('another computer keeps its own name, or its id', () {
      final t = WorkTexts(_s);
      final ssh = _work(
        host: {'id': 'ssh_Casa', 'kind': 'ssh', 'label': 'casa'},
      );
      expect(t.hostName(ssh.host), 'casa');
      expect(t.subtitle(ssh), contains('casa'));
      expect(
        workHostName(_s, id: 'ssh_Casa', kind: 'ssh', label: ''),
        'ssh_Casa',
      );
    });
  });

  group('«Cambios» with the keyboard open (phone)', () {
    // Owner, 30 Nov (carril cambios r2): the thread's «Cambios» is the one
    // panel and keeps its «Guardar», the commit bar with its message; a
    // short window with the keyboard open keeps the files, the bar and
    // what was written, without overflowing.
    testWidgets('a short window keeps the files and the message', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final env = FakeWork();
      env.client.answers['work.get'] = (_) => localWorkAnswer();
      final git = FakeGitHubGateway(
        files: const [GitReviewFile(path: 'src/sesion.js', added: 28)],
      );
      debugWorkChangesGateway = (_) => git;
      await tester.pumpWidget(
        workApp(
          PaneHarness(env: env, workId: workLocalId, pane: WorkPane.changes),
        ),
      );
      await settle(tester);
      expect(find.byKey(const ValueKey('work-save-note')), findsNothing);
      final message = find.byKey(const ValueKey('git-commit-message'));
      expect(message, findsOneWidget);
      await tester.enterText(message, 'Arregla el login');
      tester.view.viewInsets = const FakeViewPadding(bottom: 330);
      await settle(tester);
      expect(tester.takeException(), isNull);
      // No buttons of the old view; the one panel's «Guardar» stays.
      expect(find.byKey(const ValueKey('work-save')), findsNothing);
      expect(find.byKey(const ValueKey('p-changes-actions')), findsNothing);
      expect(find.byKey(const ValueKey('git-agent-saves')), findsNothing);
      expect(find.byKey(const ValueKey('git-commit-bar')), findsOneWidget);
      expect(find.text('sesion.js'), findsOneWidget);
      expect(
        tester.widget<TextField>(message).controller?.text,
        'Arregla el login',
      );
      tester.view.viewInsets = FakeViewPadding.zero;
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(
        tester.widget<TextField>(message).controller?.text,
        'Arregla el login',
      );
      await endWork(tester);
    });
  });

  group('viewing a thread that is not running (plugin 7b0c5d3)', () {
    for (final state in ['done', 'failed', 'undone']) {
      testWidgets('$state: its history is read, nothing is resumed', (
        tester,
      ) async {
        final env = FakeWork();
        final work = _serve(env, state: state);
        final (feed, c) = await _open(tester, env, work);
        expect(env.client.sent('session.resume'), isEmpty);
        expect(env.client.sent('session.history'), isNotEmpty);
        final code = _code(work);
        expect(_said(c, code, 'Hecho en $code'), isTrue);
        c.dispose();
        feed.release();
        await endWork(tester);
      });
    }

    testWidgets('a card left in the history of a stopped one is not shown', (
      tester,
    ) async {
      final env = FakeWork();
      final work = _serve(env, state: 'failed');
      env.client.answers['session.history'] = (p) => {
        'events': [
          {
            'seq': 1,
            'type': 'approval.request',
            'payload': {
              'request_id': 'cli-1',
              'kind': 'command',
              'title': 'npm test',
              'command': 'npm test',
            },
            'ts': 1.0,
          },
        ],
        'more': false,
      };
      final (feed, c) = await _open(tester, env, work);
      expect(env.client.sent('session.resume'), isEmpty);
      expect(c.approvals, isEmpty);
      expect(c.threadFor(_code(work))!.openApprovals, isEmpty);
      c.dispose();
      feed.release();
      await endWork(tester);
    });

    testWidgets('the owner writes: that agent is resumed first', (
      tester,
    ) async {
      final env = FakeWork();
      final work = _serve(env, state: 'done');
      final (feed, c) = await _open(tester, env, work);
      final code = _code(work);
      await c.send('Una cosa más', session: code, now: false);
      await settle(tester);
      expect(env.client.sent('session.resume').map((p) => p['session']), [
        code,
      ]);
      expect(env.client.sent('work.send'), hasLength(1));
      c.dispose();
      feed.release();
      await endWork(tester);
    });

    testWidgets('an agent that becomes active is followed live', (
      tester,
    ) async {
      final env = FakeWork();
      final work = _serve(env, state: 'done');
      final (feed, c) = await _open(tester, env, work);
      expect(env.client.sent('session.resume'), isEmpty);
      final code = _code(work);
      final row = Map<String, dynamic>.from(work)
        ..['state'] = 'running'
        ..['rev'] = (work['rev'] as int) + 1
        ..['agents'] = [
          for (final a in work['agents'] as List)
            <String, dynamic>{
              ...(a as Map<String, dynamic>),
              if (a['session'] == code) 'turn': 'running',
            },
        ];
      feed.apply(Work.fromJson(row)!);
      await settle(tester);
      expect(env.client.sent('session.resume').map((p) => p['session']), [
        code,
      ]);
      expect(c.threadFor(code)!.following, isTrue);
      c.dispose();
      feed.release();
      await endWork(tester);
    });

    testWidgets('a running agent is resumed at once', (tester) async {
      final env = FakeWork();
      final work = _serve(env, state: 'running', turn: 'running');
      final (feed, c) = await _open(tester, env, work);
      expect(env.client.sent('session.resume'), isNotEmpty);
      c.dispose();
      feed.release();
      await endWork(tester);
    });

    testWidgets('undone: a refused resume (folder gone) still reads it', (
      tester,
    ) async {
      final env = FakeWork();
      final work = _serve(env, state: 'undone');
      env.client.answers['session.resume'] = (_) =>
          throw const ConsoleAgentsRpcException(
            method: 'session.resume',
            code: -32010,
            reason: ConsoleAgentsRpcReason.forbiddenCwd,
            message: 'forbidden_cwd',
          );
      final (feed, c) = await _open(tester, env, work);
      final code = _code(work);
      // The owner writes to an undone thread: resume is refused, the
      // history stays on screen and no error replaces it.
      c.threadFor(code)!.follow();
      await settle(tester);
      expect(env.client.sent('session.resume'), isNotEmpty);
      expect(c.threadFor(code)!.loadError, isNull);
      expect(_said(c, code, 'Hecho en $code'), isTrue);
      c.dispose();
      feed.release();
      await endWork(tester);
    });
  });

  group('words of the desktop integration (plugin 7b0c5d3)', () {
    test('a thread the owner made: no «null», no «Creado por»', () {
      final json =
          FakeConsoleAgentsServer.resultOf('work.get')['work']
              as Map<String, dynamic>;
      json['created_by'] = {
        'kind': 'owner',
        'profile': null,
        'label': null,
        'session': null,
        'client': 'android',
      };
      final work = Work.fromJson(json)!;
      final subtitle = WorkTexts(_s).subtitle(work);
      expect(subtitle, isNot(contains('null')));
      expect(subtitle, isNot(contains(_s.hilDirectedBy(''))));
      expect(work.createdBy.isBot, isFalse);
    });

    test('a bot without a label is named by its profile', () {
      final json =
          FakeConsoleAgentsServer.resultOf('work.get')['work']
              as Map<String, dynamic>;
      json['created_by'] = {'kind': 'bot', 'profile': 'atlas', 'label': null};
      expect(WorkTexts.botName(Work.fromJson(json)!), 'atlas');
    });

    testWidgets('an agent that is not installed says so', (tester) async {
      late AgentsTexts t;
      await tester.pumpWidget(
        workApp(
          Builder(
            builder: (context) {
              t = AgentsTexts.of(context);
              return const SizedBox();
            },
          ),
        ),
      );
      ConsoleAgentsRpcException refused(String message) =>
          ConsoleAgentsRpcException(
            method: 'work.create',
            code: -32000,
            reason: ConsoleAgentsRpcReason.refused,
            message: message,
          );
      expect(
        t.error(refused('Codex is not available here (not_installed)')),
        _s.hilCliMissing('Codex'),
      );
      expect(
        t.error(refused('Claude Code is not available here (signed_out)')),
        'Claude Code: ${_s.agtSignedOut}',
      );
      expect(
        t.error(
          const ConsoleAgentsRpcException(
            method: 'session.create',
            code: -32000,
            reason: ConsoleAgentsRpcReason.notInstalled,
            message: 'Codex is not installed on the server (npm i -g codex)',
          ),
        ),
        _s.acpNotInstalled,
      );
      // Any other refusal keeps the server's words.
      expect(t.error(refused('busy right now')), 'busy right now');
    });
  });

  group('Hilos come back on their own (the server was not up yet)', () {
    testWidgets('a failed first look is asked again and shows them', (
      tester,
    ) async {
      final env = FakeWork();
      var up = false;
      var probes = 0;
      final hub = ConsoleAgentsHub(
        healthProbe: (_) async {
          probes++;
          return up;
        },
        healthRetry: Duration.zero,
        bearerSource: (_) => (
          bearer: ({bool forceRefresh = false}) async => 'tok',
          close: () {},
        ),
        clientFactory: (_, _, _) => env.client,
      );
      await tester.pumpWidget(workApp(const SizedBox()));
      final feed = WorkFeed.standalone(
        env.connection,
        hub: hub,
        notifyEvery: const Duration(milliseconds: 10),
      );
      await feed.refresh();
      await settle(tester);
      expect(feed.state, WorkFeedState.hidden);
      // The tunnel is up now; nobody pulls to refresh.
      up = true;
      await tester.pump(WorkFeed.retryEvery.first);
      await settle(tester);
      expect(probes, greaterThan(1));
      expect(feed.state, WorkFeedState.ready);
      expect(feed.visible, isTrue);
      feed.release();
      await endWork(tester);
    });

    testWidgets(
      'a server that never answers is asked a bounded number of times',
      (tester) async {
        final env = FakeWork();
        var probes = 0;
        final hub = ConsoleAgentsHub(
          healthProbe: (_) async {
            probes++;
            return false;
          },
          healthRetry: Duration.zero,
          bearerSource: (_) => (
            bearer: ({bool forceRefresh = false}) async => 'tok',
            close: () {},
          ),
          clientFactory: (_, _, _) => env.client,
        );
        await tester.pumpWidget(workApp(const SizedBox()));
        final feed = WorkFeed.standalone(
          env.connection,
          hub: hub,
          notifyEvery: const Duration(milliseconds: 10),
        );
        await feed.refresh();
        // Asked again a bounded number of times, then left alone.
        for (final wait in WorkFeed.retryEvery) {
          await tester.pump(wait);
          await settle(tester);
        }
        final asked = probes;
        await tester.pump(const Duration(minutes: 5));
        expect(probes, asked);
        expect(asked, lessThanOrEqualTo(WorkFeed.retryEvery.length + 1));
        feed.release();
        await endWork(tester);
      },
    );
  });
}
