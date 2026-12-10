// Helpers in a thread (PROTOCOL §10.17, mock f20) and the turns around them:
// the tree under each agent with «Parar todos», a helper that cannot stop or
// be written to alone pointing at its parent, a native helper opening the
// app's own subagent page, a requested one opening its conversation, the
// «Claude y 2 ayudantes trabajando» line, helper permission cards, the
// service a step used (f2), attachment chips, the usage tree, a `timeout`
// that is a failure, and a thread with many agents resuming at most
// [WorkThreadController.maxResuming] sessions at once without blanking
// (r2_helpers_resume_test.dart: real sockets, no widget binding).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_timeline.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_models.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/agent_permission_card.dart';
import 'package:hermes_android/core/console_agents/ui/agent_timeline_views.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_helpers_service.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_helpers_view.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_scope.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_sent_attachments.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_thread_controller.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_usage_view.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/models/activity_snapshot.dart';
import 'package:hermes_android/core/models/subagent_activity.dart';
import 'package:hermes_android/core/screens/subagent_detail_screen.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';

final _s = StringsEs();

const _running = 'wrk_Lg1nF1xAAAAAAAAAAAAAAA';
const _coder = 'cas_C0deAAAAAAAAAAAAAAAAAA';
const _helper = 'cas_He1perAAAAAAAAAAAAAAAA';
const _native = 'toolu_01EscribirPruebas0002';
const _nativeDone = 'toolu_01BuscarSesion00000001';
const _requested = 'sa-0-1a2b3c4d';

Work _fixtureWork() =>
    Work.fromJson(FakeConsoleAgentsServer.resultOf('work.get')['work'])!;

/// A server whose team agents have a turn to show.
FakeWork _server() {
  final env = FakeWork();
  env.client.answers['session.resume'] = (params) => {
    'session': {
      'id': params['session'],
      'agent': params['session'] == _helper ? 'codex' : 'claude',
      'cwd': '/home/me/work/tienda',
      'state': 'running',
    },
    'events': [
      {
        'seq': 1,
        'ts': 1795800100.0,
        'type': 'user.message',
        'payload': FakeConsoleAgentsServer.eventPayload('user.message'),
      },
      {
        'seq': 2,
        'ts': 1795800101.0,
        'type': 'message',
        'payload': {'id': 'm1', 'text': 'Reparto el trabajo.'},
      },
    ],
    'more': false,
    'open_approvals': <Object>[],
    'running': true,
  };
  env.client.answers['session.detach'] = (_) => <String, dynamic>{};
  return env;
}

void _view(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// The thread's own list (the stepper and the cards scroll too). It opens at
/// its end, so what is above is reached scrolling up.
final Finder _timeline = find
    .descendant(
      of: find.byKey(const ValueKey('work-timeline')),
      matching: find.byType(Scrollable),
    )
    .first;

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await settle(tester);
}

Future<void> _openThread(
  WidgetTester tester,
  FakeWork env, {
  double scale = 1,
}) async {
  await tester.pumpWidget(
    workApp(
      WorkScreen(connection: env.connection, workId: _running, hub: env.hub),
      textScale: scale,
    ),
  );
  await settle(tester);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => debugWorkHelperDetailOpener = null);

  group('pure', () {
    test('a helper that ran out of time failed, it did not finish', () {
      expect(subagentPhaseFromStatus('timeout'), SubagentActivityPhase.failed);
      expect(subagentPhaseFromStatus('error'), SubagentActivityPhase.failed);
      expect(
        subagentPhaseFromStatus('interrupted'),
        SubagentActivityPhase.cancelled,
      );
      final scope = SubagentActivityScope(
        connectionId: 'c1',
        parentSessionId: 'p',
        runtimeSessionId: 'r',
        turnEpoch: 0,
      );
      final event = SubagentActivityEvent.tryParseNative(
        type: 'subagent.complete',
        scope: scope,
        payload: {'subagent_id': 'sa-1', 'status': 'timeout'},
      )!;
      expect(event.phase, SubagentActivityPhase.failed);
    });

    test('the tree hangs each helper under who asked for it', () {
      final work = _fixtureWork();
      final tree = workHelperTree(workHelperRows(work, const {}), _coder);
      expect(tree.map((e) => e.sub.id), [_nativeDone, _native, _requested]);
      expect(tree.every((e) => e.level == 0), isTrue);
      expect(workLiveHelpers(tree), 2);
      // A grandchild nests under its parent.
      final child = WorkSubagent(
        id: 'sa-1-child',
        parentId: _requested,
        depth: 1,
        status: WorkSubagentStatus.running,
        rootSession: _coder,
        startedAt: 1795800200,
      );
      final nested = workHelperTree([...work.subagents, child], _coder);
      final index = nested.indexWhere((e) => e.sub.id == 'sa-1-child');
      expect(nested[index - 1].sub.id, _requested);
      expect(nested[index].level, 1);
      expect(workHelperTree(work.subagents, 'cas_other'), isEmpty);
    });

    test('a live row updates the thread\'s, an ended row is final', () {
      final work = _fixtureWork();
      final live = WorkSubagent.fromEvent({
        'subagent_id': _native,
        'status': 'completed',
        'summary': 'Dos pruebas nuevas.',
      }, root: _coder)!;
      final stale = WorkSubagent.fromEvent({
        'subagent_id': _nativeDone,
        'status': 'running',
      }, root: _coder)!;
      final rows = {
        for (final r in workHelperRows(work, {
          _native: live,
          _nativeDone: stale,
        }))
          r.id: r,
      };
      expect(rows[_native]!.status, WorkSubagentStatus.completed);
      expect(rows[_native]!.summary, 'Dos pruebas nuevas.');
      expect(rows[_native]!.goal, 'Escribir las pruebas');
      expect(rows[_nativeDone]!.status, WorkSubagentStatus.completed);
    });

    test(
      'a step shows a service only when its own name or command says so',
      () {
        ActivityStep tool(String label, {String? detail}) => ActivityStep(
          id: 't',
          kind: ActivityStepKind.tool,
          label: label,
          status: ActivityStepStatus.done,
          detail: detail,
        );
        expect(
          workStepService(tool('mcp__github__get_issue'))?.label,
          'GitHub',
        );
        expect(workStepService(tool('mcp_sentry_get_issue'))?.slug, 'sentry');
        expect(workStepService(tool('mcp__mi_server__x')), isNull);
        expect(
          workStepService(tool('terminal', detail: 'gh issue view 41'))?.slug,
          'github',
        );
        expect(workCommandService('cd app && glab mr list')?.label, 'GitLab');
        expect(workCommandService('npm test'), isNull);
        expect(workCommandService('gh'), isNull);
        expect(workStepService(tool('read_file', detail: 'gh.md')), isNull);
      },
    );

    test('a helper\'s card names the helper and whom it helps', () {
      AgentApprovalRequest card({String? id, String? name}) =>
          AgentApprovalRequest(
            requestId: 'r',
            title: '',
            command: 'npm test',
            choices: const [AgentApprovalChoice.once],
            cwd: '',
            subagentId: id,
            subagentName: name,
          );
      expect(agentPermissionAsker(_s, card(), 'Claude Code'), 'Claude Code');
      expect(
        agentPermissionAsker(
          _s,
          card(id: _native, name: 'general-purpose'),
          'Claude Code',
        ),
        'general-purpose (ayudante de Claude Code)',
      );
      expect(
        agentPermissionAsker(
          _s,
          card(id: _requested, name: 'Codex'),
          'Codex',
          helperOf: 'Claude Code',
        ),
        'Codex (ayudante de Claude Code)',
      );
      expect(
        agentPermissionAsker(_s, card(id: 'x', name: 'Codex'), 'Codex'),
        'Codex (ayudante)',
      );
    });
  });

  group('the tree in a thread', () {
    for (final size in const [Size(360, 780), Size(933, 704)]) {
      for (final scale in const [1.0, 1.6]) {
        testWidgets('rows, «Parar todos», ${size.width} × $scale', (
          tester,
        ) async {
          final semantics = tester.ensureSemantics();
          _view(tester, size);
          final env = _server();
          await _openThread(tester, env, scale: scale);
          final row = find.byKey(const ValueKey('work-helper-$_requested'));
          await tester.scrollUntilVisible(row, -200, scrollable: _timeline);
          expect(row, findsOneWidget);
          expect(
            find.byKey(const ValueKey('work-helper-$_nativeDone')),
            findsOneWidget,
          );
          expect(
            find.textContaining(_s.hilHAskedFor('Codex', 'Claude Code')),
            findsOneWidget,
          );
          expect(
            find.textContaining(_s.hilHHelperOf('Claude Code')),
            findsWidgets,
          );
          expect(tester.takeException(), isNull);
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          // Only the team is resumed: the helper's session waits for a tap.
          expect(
            env.client.sent('session.resume').map((p) => p['session']),
            isNot(contains(_helper)),
          );
          semantics.dispose();
          await endWork(tester);
        });
      }
    }

    testWidgets('«Parar todos» stops the agent with its helpers', (
      tester,
    ) async {
      _view(tester, const Size(412, 915));
      final env = _server();
      await _openThread(tester, env);
      final stop = find.byKey(const ValueKey('work-stop-all-$_coder'));
      await tester.scrollUntilVisible(stop, -200, scrollable: _timeline);
      expect(find.textContaining(_s.hilHHelpers(3)), findsWidgets);
      await _tap(tester, stop);
      await _tap(tester, find.text(_s.hilHStopAll).last);
      expect(env.client.sent('work.stop').single, {
        'work': _running,
        'target': _coder,
      });
      await endWork(tester);
    });

    testWidgets('a helper that cannot stop alone points at its parent', (
      tester,
    ) async {
      _view(tester, const Size(412, 915));
      final env = _server();
      await _openThread(tester, env);
      final more = find.byKey(const ValueKey('work-helper-more-$_native'));
      await tester.scrollUntilVisible(more, -200, scrollable: _timeline);
      await _tap(tester, more);
      expect(find.text(_s.hilHCannotStop('Claude Code')), findsOneWidget);
      // It does not take messages either: the option says why.
      expect(find.text(_s.hilHCannotWrite('Claude Code')), findsOneWidget);
      await _tap(
        tester,
        find.byKey(const ValueKey('work-helper-action-stop-parent')),
      );
      await _tap(tester, find.text(_s.hilHStopParent('Claude Code')).last);
      expect(env.client.sent('work.stop').single['target'], _coder);
      await endWork(tester);
    });

    testWidgets('a requested helper stops alone and takes a message', (
      tester,
    ) async {
      _view(tester, const Size(412, 915));
      final env = _server();
      await _openThread(tester, env);
      final more = find.byKey(const ValueKey('work-helper-more-$_requested'));
      await tester.scrollUntilVisible(more, -200, scrollable: _timeline);
      await _tap(tester, more);
      await _tap(
        tester,
        find.byKey(const ValueKey('work-helper-action-write')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('work-text-field')),
        'Mira también la cookie.',
      );
      await _tap(tester, find.byKey(const ValueKey('work-text-confirm')));
      final sent = env.client.sent('work.send').single;
      expect(sent['to'], _requested);
      expect(sent['text'], 'Mira también la cookie.');

      await _tap(tester, more);
      await _tap(tester, find.byKey(const ValueKey('work-helper-action-stop')));
      await _tap(tester, find.text(_s.hilStop).last);
      expect(env.client.sent('work.stop').single['target'], _requested);
      await endWork(tester);
    });

    testWidgets('stopping a helper the plugin refuses goes to its parent', (
      tester,
    ) async {
      _view(tester, const Size(412, 915));
      final env = _server();
      env.client.answers['work.stop'] = (p) {
        if (p['target'] == _requested) {
          throw const ConsoleAgentsRpcException(
            method: 'work.stop',
            code: -32000,
            reason: ConsoleAgentsRpcReason.unsupportedChild,
            message: '',
            parent: _coder,
          );
        }
        return FakeConsoleAgentsServer.resultOf('work.stop');
      };
      await _openThread(tester, env);
      final more = find.byKey(const ValueKey('work-helper-more-$_requested'));
      await tester.scrollUntilVisible(more, -200, scrollable: _timeline);
      await _tap(tester, more);
      await _tap(tester, find.byKey(const ValueKey('work-helper-action-stop')));
      await _tap(tester, find.text(_s.hilStop).last);
      // The plugin said who to stop instead.
      await _tap(tester, find.text(_s.hilHStopParent('Claude Code')).last);
      expect(env.client.sent('work.stop').map((p) => p['target']), [
        _requested,
        _coder,
      ]);
      await endWork(tester);
    });

    testWidgets('a native helper opens the app\'s subagent page', (
      tester,
    ) async {
      _view(tester, const Size(412, 915));
      final env = _server();
      await _openThread(tester, env);
      final open = find.byKey(const ValueKey('work-helper-open-$_native'));
      await tester.scrollUntilVisible(open, -200, scrollable: _timeline);
      await _tap(tester, open);
      expect(find.byType(SubagentDetailScreen), findsOneWidget);
      expect(find.textContaining('Escribir las pruebas'), findsWidgets);
      // What it is doing comes from the plugin's tail of its branch.
      await tester.pump(const Duration(seconds: 2));
      expect(env.client.sent('subagent.tail'), isNotEmpty);
      expect(env.client.sent('subagent.tail').first, {
        'session_id': _coder,
        'subagent_id': _native,
      });
      await endWork(tester);
    });

    testWidgets('a requested helper opens its own conversation', (
      tester,
    ) async {
      _view(tester, const Size(412, 915));
      final env = _server();
      await _openThread(tester, env);
      final open = find.byKey(const ValueKey('work-helper-open-$_requested'));
      await tester.scrollUntilVisible(open, -200, scrollable: _timeline);
      await _tap(tester, open);
      expect(find.byType(WorkAgentScreen), findsOneWidget);
      expect(
        env.client.sent('session.resume').map((p) => p['session']),
        contains(_helper),
      );
      // One chat per agent: its ⋯ is the thread's menu (v30), never a
      // second copy of the thread over it.
      await _tap(tester, find.byKey(const ValueKey('work-agent-thread')));
      expect(find.byKey(const ValueKey('work-menu')), findsOneWidget);
      expect(find.byType(WorkScreen, skipOffstage: false), findsOneWidget);
      expect(find.byType(WorkAgentScreen, skipOffstage: false), findsOneWidget);
      await endWork(tester);
    });
  });

  testWidgets('the use of each agent and helper, nested and partial', (
    tester,
  ) async {
    final env = FakeWork();
    final example =
        (FakeConsoleAgentsServer.fixtures['usage.get']!['examples'] as List)
            .cast<Map<String, dynamic>>()
            .firstWhere((e) => e['request']['params']['tree'] == true);
    env.client.answers['usage.get'] = (_) => FakeConsoleAgentsServer.copy(
      example['response']['result'] as Map<String, dynamic>,
    );
    await tester.pumpWidget(workApp(const SizedBox()));
    final feed = WorkFeed.acquire(env.connection, hub: env.hub);
    await settle(tester);
    final controller = WorkThreadController(feed: feed, workId: _running);
    await settle(tester);
    await tester.pumpWidget(
      workApp(
        Scaffold(
          body: WorkUsageView(
            // The helpers' tree is tokens (F7: «Uso» opens on «Límites»).
            initialTab: WorkUsageTab.tokens,
            scope: WorkScope(
              connection: env.connection,
              controller: controller,
              hub: env.hub,
              openPane: (_, _) {},
              openAgent: (_, _) {},
            ),
          ),
        ),
      ),
    );
    await settle(tester);
    expect(env.client.sent('usage.get').last, {'work': _running, 'tree': true});
    final tree = find.byKey(const ValueKey('work-usage-tree'));
    await tester.scrollUntilVisible(tree, 300);
    final native = find.byKey(const ValueKey('work-usage-node-$_nativeDone'));
    await tester.scrollUntilVisible(native, 200);
    expect(native, findsOneWidget);
    expect(find.text(_s.hilHUsageNotCounted), findsWidgets);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('work-usage-partial')),
      200,
    );
    expect(find.text('0'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    await endWork(tester);
  });

  testWidgets('attachments show by name and size; a sent image, small', (
    tester,
  ) async {
    WorkSentAttachments.instance.remember('att_img', '/no/such/file.png');
    await tester.pumpWidget(
      workApp(
        Scaffold(
          body: AgentItemView(
            item: AgentUserItem(
              key: 'u1',
              clientId: 'b1',
              text: '',
              state: AgentSendState.sent,
              attachments: WorkMessageAttachment.listOf([
                {
                  'id': 'att_img',
                  'name': 'captura.png',
                  'size': 482113,
                  'mime': 'image/png',
                  'kind': 'image',
                },
                {
                  'id': 'att_log',
                  'name': 'app.log',
                  'size': 9123441,
                  'mime': 'application/octet-stream',
                  'kind': 'file',
                },
              ]),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('agent-attachment-att_img')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('agent-attachment-thumb-att_img')),
      findsOneWidget,
    );
    expect(find.text('app.log'), findsOneWidget);
    expect(find.text('8.7 MB'), findsOneWidget);
    expect(find.text('471 KB'), findsOneWidget);
    expect(tester.takeException(), isNull);
    WorkSentAttachments.instance.forget('att_img');
  });

  testWidgets('a step with a service carries its mark', (tester) async {
    await tester.pumpWidget(
      workApp(
        Scaffold(
          body: AgentItemView(
            item: AgentStepItem(
              key: 's',
              step: const ActivityStep(
                id: 's',
                kind: ActivityStepKind.tool,
                label: 'mcp__github__get_issue',
                status: ActivityStepStatus.done,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('agent-step-service-github')),
      findsOneWidget,
    );
    expect(find.text('GitHub'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a helper\'s card says whose helper asks', (tester) async {
    await tester.pumpWidget(
      workApp(
        Scaffold(
          body: AgentPermissionCard(
            request: const AgentApprovalRequest(
              requestId: 'r',
              title: '',
              command: 'npm test -- sesion',
              choices: [AgentApprovalChoice.deny, AgentApprovalChoice.once],
              cwd: '',
              subagentId: _native,
              subagentName: 'general-purpose',
            ),
            agentName: 'Claude Code',
            answering: false,
            onAnswer: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      find.text(_s.hilPermRun('general-purpose (ayudante de Claude Code)')),
      findsOneWidget,
    );
  });
}
