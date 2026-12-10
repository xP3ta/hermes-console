// The polish pass after the Android integration run (28 Nov, harness-plugin
// 1455eff, PROTOCOL §10.24): what the plugin wrote is said in the app's
// words (`user.message.note`, the helper card, `session.error.kind`, the
// reviewer's VERDICT line), «pensando» during a turn, no running clock where
// nothing runs, the compact command box, «Cambios» counted on opening, and a
// turn that arrives live stays where it happened (H9).
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_thread_controller.dart';
import 'package:hermes_android/core/console_agents/agent_timeline.dart';
import 'package:hermes_android/core/services/notifications/work_need_notices.dart';
import 'package:hermes_android/core/services/notifications/notification_strings.dart';
import 'package:hermes_android/core/services/notifications/notification_service.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_helpers_view.dart';
import 'package:hermes_android/core/console_agents/console_agents_client.dart';
import 'package:hermes_android/core/console_agents/console_agents_models.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/agent_permission_card.dart';
import 'package:hermes_android/core/console_agents/ui/agent_timeline_views.dart';
import 'package:hermes_android/core/console_agents/ui/agents_texts.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_scope.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_texts.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_thread_controller.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_timeline.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/models/git_review.dart';
import 'package:hermes_android/core/work_hermes/work_git_copy.dart'
    show debugWorkChangesGateway;
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_git_hub_gateway.dart';
import '../support/fake_console_agents_server.dart';
import '../support/wait.dart';
import '../support/work_fake_client.dart';
import 'r2_panes_support.dart';

final Strings _s = StringsEs();

const _code = 'cas_C0deAAAAAAAAAAAAAAAAAA';
const _review = 'cas_RevwAAAAAAAAAAAAAAAA';

/// The `user.message` examples of the contract's fixture, by `note.kind`
/// (the main one, from a bot without a note, under `none`).
Map<String, Map<String, dynamic>> _messages() {
  final fixture = FakeConsoleAgentsServer.fixtures['event.user.message']!;
  final out = <String, Map<String, dynamic>>{
    'none': FakeConsoleAgentsServer.eventPayload('user.message'),
  };
  for (final raw in fixture['examples'] as List) {
    final params = (raw as Map<String, dynamic>)['params'] as Map;
    final payload = Map<String, dynamic>.from(params['payload'] as Map);
    out[(payload['note'] as Map)['kind'] as String] = payload;
  }
  return out;
}

AgentEvent _event(String session, int seq, String type, Object payload) =>
    AgentEvent(
      sessionId: session,
      seq: seq,
      type: type,
      payload: Map<String, dynamic>.from(payload as Map),
    );

AgentThreadController _thread(FakeWork env, String id) =>
    AgentThreadController.open(
      env.client,
      AgentSession.fromJson({
        'id': id,
        'agent': 'codex',
        'cwd': '/x',
        'state': 'idle',
      })!,
      historyOnly: true,
    );

AgentUserItem _user(Map<String, dynamic> payload) {
  final env = FakeWork();
  final t = _thread(env, _code);
  t.debugApplyLive([_event(_code, 1, 'user.message', payload)]);
  final item = t.items.whereType<AgentUserItem>().single;
  t.dispose();
  return item;
}

Work _workOf(Map<String, dynamic> over) {
  final base =
      FakeConsoleAgentsServer.eventPayload('work.changed')['work']
          as Map<String, dynamic>;
  return Work.fromJson({...base, ...over})!;
}

Widget _view(Widget child) =>
    workApp(Scaffold(body: SingleChildScrollView(child: child)));

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });
  tearDown(() => debugWorkChangesGateway = null);

  group('«pensando» during a turn (contract 1)', () {
    final t = WorkTexts(_s);
    Work at(String kind, {String turn = 'running'}) => _workOf({
      'current': {
        'stage': 1,
        'session': _code,
        'kind': kind,
        'task': null,
        'tool': null,
        'since': 1795800125.0,
      },
      'agents': [
        {
          'session': _code,
          'agent': 'claude',
          'label': 'Claude Code',
          'role': 'code',
          'state': 'running',
          'turn': turn,
        },
      ],
    });

    test('thinking is the agent at work, never «En pausa»', () {
      expect(t.currentText(at('thinking')), 'Claude Code está pensando');
    });

    test('idle with the agent in a turn (older plugin) is not a pause', () {
      expect(t.currentText(at('idle')), 'Claude Code está pensando');
      expect(t.currentText(at('idle', turn: 'idle')), _s.hilNowIdle);
    });
  });

  group('what the plugin wrote, in the owner\'s words (contract 2)', () {
    final m = _messages();

    test('the fixture\'s notes are read, live and from the history', () async {
      final env = FakeWork();
      env.client.answers['session.history'] = (_) => {
        'events': [
          {
            'seq': 1,
            'ts': 1795800000.0,
            'type': 'user.message',
            'payload': m['brief'],
          },
        ],
        'more': false,
      };
      final t = _thread(env, _code);
      addTearDown(t.dispose);
      await waitFor(() => t.items.isNotEmpty);
      final read = t.items.whereType<AgentUserItem>().single;
      expect(read.note?.kind, 'brief');
      expect(read.note?.text, 'El inicio de sesión caduca a los 5 minutos.');
      expect(read.note?.task, 'solo el servidor');
      t.debugApplyLive([
        _event(_code, 2, 'user.message', m['helper_results']!),
      ]);
      final live = t.items.whereType<AgentUserItem>().last;
      expect(live.note?.kind, 'helper_results');
      expect(live.note?.count, 2);
      expect(_user(m['none']!).note, isNull);
    });

    test('each kind: never the English text the agent got', () {
      ({String body, List<String> lines, String? caption}) view(String kind) =>
          agentUserMessageView(_s, _user(m[kind]!), agent: 'Codex');
      void shows(
        String kind,
        String body,
        List<String> lines,
        String? caption,
      ) {
        final shown = view(kind);
        expect(shown.body, body, reason: kind);
        expect(shown.lines, lines, reason: kind);
        expect(shown.caption, caption, reason: kind);
      }

      shows('brief', 'El inicio de sesión caduca a los 5 minutos.', [
        'Parte de este agente: solo el servidor',
      ], 'Encargo');
      shows('review_ask', '', ['Se pidió a Codex que revise el trabajo'], null);
      shows(
        'review_changes',
        'Falta la prueba de 7 días.',
        const [],
        'Codex pide cambios',
      );
      shows('helper_results', '', ['Resultados de 2 ayudantes'], null);
      expect(view('files').body, 'Mira el error de la captura y el log.');
      for (final kind in m.keys.where((k) => k != 'none')) {
        final shown = view(kind);
        expect(
          [shown.body, ...shown.lines, ?shown.caption].join('\n'),
          isNot(
            matches(
              RegExp('EXTERNAL|HELPER RESULTS|VERDICT|Review the|Attached'),
            ),
          ),
          reason: kind,
        );
      }
      // A bot's brief, one helper by name, an unknown kind.
      final bot = {
        ...m['brief']!,
        'from': {'kind': 'bot', 'label': 'Atlas'},
      };
      expect(agentUserMessageView(_s, _user(bot)).caption, 'Encargo de Atlas');
      final one = {
        ...m['helper_results']!,
        'from': {'kind': 'agent', 'label': 'OpenCode'},
        'note': {'kind': 'helper_results', 'count': 1},
      };
      expect(agentUserMessageView(_s, _user(one)).lines, [
        'Resultado de OpenCode',
      ]);
      final odd = {
        ...m['brief']!,
        'note': {'kind': 'something_new'},
      };
      expect(agentUserMessageView(_s, _user(odd)).body, isEmpty);
      // No note: as before.
      expect(
        agentUserMessageView(_s, _user(m['none']!)).body,
        m['none']!['text'],
      );
    });

    testWidgets('the brief is the brief, not «Desde otro dispositivo»', (
      tester,
    ) async {
      await tester.pumpWidget(
        _view(AgentItemView(item: _user(m['brief']!), agentLabel: 'Claude')),
      );
      expect(
        find.text('El inicio de sesión caduca a los 5 minutos.'),
        findsOneWidget,
      );
      expect(
        find.text('Parte de este agente: solo el servidor'),
        findsOneWidget,
      );
      expect(find.text('Encargo'), findsOneWidget);
      expect(find.text(AgentsTexts.forStrings(_s).otherDevice), findsNothing);
      expect(find.textContaining('EXTERNAL'), findsNothing);
    });

    testWidgets('the thread itself never reads «work»', (tester) async {
      final from = {
        'text': 'Hola',
        'id': '',
        'from': {'kind': 'work'},
      };
      await tester.pumpWidget(_view(AgentItemView(item: _user(from))));
      expect(find.text(_s.hilAskedBy(_s.hilFromThread)), findsOneWidget);
      expect(find.textContaining('work'), findsNothing);
    });
  });

  group('the VERDICT line (contract 3)', () {
    test('only a last matching line goes', () {
      expect(withoutWorkVerdict('Todo bien.\n\nVERDICT: OK\n'), 'Todo bien.');
      expect(
        withoutWorkVerdict('Falta algo.\n**Verdict:** changes'),
        'Falta algo.',
      );
      expect(
        withoutWorkVerdict('VERDICT: OK\nmás texto'),
        'VERDICT: OK\nmás texto',
      );
      expect(withoutWorkVerdict('sin veredicto'), 'sin veredicto');
    });

    test('a reviewer\'s summary loses it; another\'s keeps its text', () {
      expect(
        WorkSummary.fromJson({
          'text': 'Bien.\nVERDICT: OK',
          'by': 'review',
        })!.text,
        'Bien.',
      );
      expect(
        WorkSummary.fromJson({
          'text': 'Bien.\nVERDICT: OK',
          'by': 'code',
        })!.text,
        'Bien.\nVERDICT: OK',
      );
    });
  });

  test('the helper card says who starts whom (contract 4)', () {
    final needs = FakeConsoleAgentsServer.resultOf('needs.list');
    final card = WorkNeeds.fromJson(
      needs,
    ).needs.firstWhere((n) => n.approval?.helperBy != null).approval!;
    expect(
      agentPermissionHeadline(_s, card, 'Claude Code').title,
      '¿Dejar que Claude Code arranque OpenCode como ayudante?',
    );
  });

  test('session.error by kind, with the agent (contract 5)', () {
    final t = AgentsTexts.forStrings(_s);
    String said(String kind, {int? code, String message = 'English.'}) =>
        t.notice(
          AgentNoticeItem(
            key: 'n',
            kind: AgentNoticeKind.sessionError,
            text: message,
            code: code,
            error: kind,
          ),
          agent: 'Codex',
        );
    expect(
      said('new_conversation'),
      'Codex no pudo seguir la conversación anterior; empieza una nueva.',
    );
    expect(said('agent_error'), 'Codex contestó con un error.');
    expect(
      said('agent_error', code: -32603),
      'Codex contestó con un error (-32603).',
    );
    expect(said('start_failed'), 'Codex no pudo arrancar.');
    expect(said('not_named'), 'Codex no dio un id de conversación.');
    expect(said('model_failed'), 'Codex no pudo cambiar de modelo.');
    expect(said('not_delivered'), 'No se pudo entregar el mensaje a Codex.');
    // 1.2.0-c40: why it did not start, when the owner can act.
    String start(String reason, [String account = '']) => t.notice(
      AgentNoticeItem(
        key: 'n',
        kind: AgentNoticeKind.sessionError,
        text: 'English.',
        error: 'start_failed',
        reason: reason,
        account: account,
      ),
      agent: 'OpenCode',
    );
    expect(
      start('account_missing', 'trabajo'),
      'La cuenta trabajo de OpenCode ya no está en este servidor.',
    );
    expect(
      start('rules_unconfirmed'),
      'OpenCode no arrancó: no se pudo confirmar que respete tus reglas de '
      'permisos.',
    );
    expect(start('busy'), 'OpenCode no pudo arrancar.');
    expect(start(''), 'OpenCode no pudo arrancar.');
    // A kind this app does not know: the plugin's sentence.
    expect(said('later_kind'), 'English.');
  });

  test('a failed start carries its reason and account from the wire', () {
    final env = FakeWork();
    final t = _thread(env, _code);
    addTearDown(t.dispose);
    t.debugApplyLive([
      _event(_code, 1, 'session.error', {
        'message': 'OpenCode could not start.',
        'kind': 'start_failed',
        'reason': 'account_missing',
        'account': 'trabajo',
      }),
    ]);
    final notice = t.items.whereType<AgentNoticeItem>().single;
    expect(notice.error, 'start_failed');
    expect(notice.reason, 'account_missing');
    expect(notice.account, 'trabajo');
  });

  group('no running clock where nothing runs (item 4)', () {
    final t = WorkTexts(_s);
    final now = DateTime.fromMillisecondsSinceEpoch(1795802340 * 1000);
    WorkStage stage(String kind) => WorkStage.fromJson({
      'kind': kind,
      'state': 'now',
      'round': 1,
      'started_at': 1795800000.0,
    })!;

    test('«Guardar», the owner\'s step and a finished thread say «Ahora»', () {
      expect(t.stageState(stage('save'), now: now), _s.hilStageNow);
      for (final state in ['done', 'failed', 'stopped', 'undone']) {
        expect(
          t.stageState(
            stage('code'),
            now: now,
            work: _workOf({'state': state}),
          ),
          _s.hilStageNow,
          reason: state,
        );
      }
      expect(
        t.stageState(
          stage('review'),
          now: now,
          work: _workOf({
            'current': {'stage': 2, 'kind': 'waiting_owner'},
          }),
        ),
        _s.hilStageNow,
      );
      // Work in progress keeps its clock.
      expect(
        t.stageState(stage('code'), now: now, work: _workOf({})),
        '${_s.hilStageNow} · 39:00',
      );
    });
  });

  group('the command box is compact (item 7, mock f18)', () {
    Future<void> card(WidgetTester tester, String command) => tester.pumpWidget(
      _view(
        AgentPermissionCard(
          request: AgentApprovalRequest(
            requestId: 'r1',
            title: 'Run this command?',
            command: command,
            choices: AgentApprovalChoice.values,
            cwd: '/srv/app',
          ),
          agentName: 'Claude Code',
          answering: false,
          onAnswer: (_) {},
        ),
      ),
    );

    testWidgets('one line for a short command', (tester) async {
      await card(tester, 'npm test');
      final box = tester.getSize(
        find.byKey(const ValueKey('agent-approval-command')),
      );
      final line = tester.getSize(find.text('npm test'));
      expect(box.height, lessThan(line.height * 2 + 1));
    });

    testWidgets('a long one is cut; a tap shows it all', (tester) async {
      final long = List.filled(
        40,
        'npm run build --workspace app',
      ).join(' && ');
      await card(tester, long);
      final folded = tester.getSize(
        find.byKey(const ValueKey('agent-approval-command')),
      );
      expect(find.byType(SelectableText), findsNothing);
      await tester.tap(find.byKey(const ValueKey('agent-approval-command')));
      await tester.pump();
      expect(find.byType(SelectableText), findsOneWidget);
      final open = tester.getSize(
        find.byKey(const ValueKey('agent-approval-command')),
      );
      expect(open.height, greaterThan(folded.height * 2));
    });
  });

  testWidgets('opening «Cambios» counts the changes once (item 8)', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final env = FakeWork();
    env.client.answers['work.get'] = (_) => localWorkAnswer();
    debugWorkChangesGateway = (_) => FakeGitHubGateway(
      files: const [GitReviewFile(path: 'src/sesion.js', added: 3)],
    );
    await tester.pumpWidget(
      workApp(
        PaneHarness(env: env, workId: workLocalId, pane: WorkPane.changes),
      ),
    );
    await settle(tester);
    await settle(tester);
    // The one panel (v31, G1) reads the copy's own Git and lists it.
    expect(find.text('sesion.js'), findsOneWidget);
    final recounts = env.client
        .sent('work.get')
        .where((p) => p['refresh_changes'] == true);
    expect(recounts, hasLength(1));
    expect(tester.takeException(), isNull);
    await endWork(tester);
  });

  group('a turn that comes live stays where it happened (item 11, H9)', () {
    /// The thread with its coder only; the reviewer joins later.
    Map<String, dynamic> serve(FakeWork env) {
      final work =
          FakeConsoleAgentsServer.resultOf('work.get')['work']
              as Map<String, dynamic>;
      work['state'] = 'running';
      work['attention'] = null;
      work['needs_count'] = 0;
      work['agents'] = [
        {
          'session': _code,
          'agent': 'claude',
          'label': 'Claude Code',
          'role': 'code',
          // Its turn ended and its process went: its history is read.
          'state': 'stopped',
          'turn': 'idle',
        },
      ];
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
        'events': p['session'] == _code
            ? [
                {
                  'seq': 1,
                  'ts': 1795800000.0,
                  'type': 'user.message',
                  'payload': {'id': 'u1', 'text': 'Arregla el login'},
                },
                {
                  'seq': 2,
                  'ts': 1795800050.0,
                  'type': 'message',
                  'payload': {'id': 'm1', 'text': 'Hecho por Claude'},
                },
              ]
            : <Object>[],
        'more': false,
      };
      env.client.answers['session.resume'] = (p) => {
        'session': {'id': p['session'], 'agent': 'codex', 'state': 'running'},
        'events': <Object>[],
        'more': false,
        'open_approvals': <Object>[],
        'running': true,
      };
      return work;
    }

    testWidgets('a reviewer whose whole turn falls between two notices', (
      tester,
    ) async {
      final env = FakeWork();
      final work = serve(env);
      await tester.pumpWidget(workApp(const SizedBox()));
      final feed = WorkFeed.acquire(env.connection, hub: env.hub);
      await settle(tester);
      final c = WorkThreadController(feed: feed, workId: work['id'] as String);
      await settle(tester);
      Work row(int rev, String state, String turn) => Work.fromJson({
        ...work,
        'state': 'reviewing',
        'rev': (work['rev'] as int) + rev,
        'agents': [
          ...(work['agents'] as List),
          {
            'session': _review,
            'agent': 'codex',
            'label': 'Codex',
            'role': 'review',
            'state': state,
            'turn': turn,
          },
        ],
      })!;
      // The reviewer is added (starting), then runs its turn and ends it
      // before the feed tells anyone: the screen only sees it idle.
      feed.apply(row(1, 'starting', 'idle'));
      await settle(tester);
      feed.apply(row(2, 'running', 'running'));
      feed.apply(row(3, 'idle', 'idle'));
      await settle(tester);
      expect(
        env.client.sent('session.resume').map((p) => p['session']),
        contains(_review),
      );
      expect(c.threadFor(_review)!.following, isTrue);
      c.dispose();
      feed.release();
      await endWork(tester);
    });

    testWidgets('a reviewer that joins after opening shows live, in order', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(412, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final env = FakeWork();
      final work = serve(env);
      await tester.pumpWidget(workApp(const SizedBox()));
      final feed = WorkFeed.acquire(env.connection, hub: env.hub);
      await settle(tester);
      final c = WorkThreadController(feed: feed, workId: work['id'] as String);
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: WorkTimeline(
              scope: WorkScope(
                connection: env.connection,
                controller: c,
                openPane: (_, _) {},
                openAgent: (_, _) {},
              ),
            ),
          ),
        ),
      );
      await settle(tester);
      expect(find.text('Hecho por Claude'), findsOneWidget);

      // The plugin adds the reviewer and starts its turn.
      feed.apply(
        Work.fromJson({
          ...work,
          'state': 'reviewing',
          'rev': (work['rev'] as int) + 1,
          'agents': [
            ...(work['agents'] as List),
            {
              'session': _review,
              'agent': 'codex',
              'label': 'Codex',
              'role': 'review',
              'state': 'running',
              'turn': 'running',
            },
          ],
        })!,
      );
      await settle(tester);
      final reviewer = c.threadFor(_review);
      expect(reviewer, isNotNull);
      expect(reviewer!.following, isTrue);

      // Its turn arrives on the socket: live frames carry no `ts`.
      final ask = _messages()['review_ask']!;
      reviewer.debugApplyLive([
        _event(_review, 1, 'user.message', ask),
        _event(_review, 2, 'turn.start', const {}),
        _event(_review, 3, 'message', {
          'id': 'r1',
          'text': 'Todo correcto.\nVERDICT: OK',
        }),
        _event(_review, 4, 'turn.end', {'outcome': 'done'}),
      ]);
      await settle(tester);

      // After its end it is still the newest turn, under the coder's.
      expect(c.turns.last.session, _review);
      expect(c.turns.last.live, isFalse);
      final review = find.text('Todo correcto.');
      expect(review, findsOneWidget);
      expect(
        tester.getTopLeft(review).dy,
        greaterThan(tester.getTopLeft(find.text('Hecho por Claude')).dy),
      );
      expect(find.textContaining('VERDICT'), findsNothing);
      expect(
        find.text('Se pidió a Codex que revise el trabajo'),
        findsOneWidget,
      );
      expect(find.textContaining('Review the work'), findsNothing);

      c.dispose();
      feed.release();
      await endWork(tester);
    });
  });

  group('a failed or stopped step says so (plugin 0167130, c37)', () {
    final t = WorkTexts(_s);
    final now = DateTime.fromMillisecondsSinceEpoch(1795802340 * 1000);
    WorkStage stage(String state) => WorkStage.fromJson({
      'kind': 'code',
      'state': state,
      'round': 1,
      'started_at': 1795800000.0,
      'ended_at': 1795800100.0,
    })!;

    test('read from the wire; an unknown state is a finished step', () {
      expect(WorkStageState.of('failed'), WorkStageState.failed);
      expect(WorkStageState.of('stopped'), WorkStageState.stopped);
      expect(WorkStageState.of('aborted_later'), WorkStageState.ended);
      expect(WorkStageState.of(null), WorkStageState.next);
      expect(t.stageState(stage('failed'), now: now), _s.hilStatusFailed);
      expect(t.stageState(stage('stopped'), now: now), _s.hilStatusStopped);
      expect(t.stageState(stage('aborted_later'), now: now), _s.hilStatusDone);
    });

  });

  group('a helper stays under the turn that asked for it (F11)', () {
    WorkSubagent helper(String id, double? at, {String? parent}) =>
        WorkSubagent.fromJson({
          'subagent_id': id,
          'goal': 'Buscar usos del login',
          'status': 'completed',
          'root_session': _code,
          'parent_id': ?parent,
          'started_at': ?at,
        })!;

    test('by when it began, its own helpers with it', () {
      final rows = [
        helper('sa-1', 1795800020),
        helper('sa-2', 1795800020.5, parent: 'sa-1'),
        helper('sa-3', 1795800200),
        helper('sa-4', null),
      ];
      final split = workHelperTreesByTurn(workHelperTree(rows, _code), [
        1795800000,
        1795800100,
        1795800300,
      ]);
      expect(split[0].map((e) => e.sub.id), ['sa-1', 'sa-2']);
      expect(split[1].map((e) => e.sub.id), ['sa-3']);
      expect(split[2].map((e) => e.sub.id), ['sa-4']);
    });

    testWidgets('on screen it does not move to the next turn', (tester) async {
      tester.view.physicalSize = const Size(412, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final env = FakeWork();
      final work =
          FakeConsoleAgentsServer.resultOf('work.get')['work']
              as Map<String, dynamic>;
      work['state'] = 'done';
      work['attention'] = null;
      work['agents'] = [
        {
          'session': _code,
          'agent': 'claude',
          'label': 'Claude Code',
          'role': 'code',
          'state': 'stopped',
          'turn': 'idle',
        },
      ];
      work['subagents'] = [
        {
          'subagent_id': 'sa-1',
          'goal': 'Buscar usos del login',
          'status': 'completed',
          'root_session': _code,
          'started_at': 1795800010.0,
          'origin': 'native',
        },
      ];
      env.client.answers['work.list'] = (_) => {
        'works': [work],
        'rev': work['rev'],
        'more': false,
      };
      env.client.answers['work.get'] = (_) => {
        'work': work,
        'sessions': <Object>[],
      };
      env.client.answers['session.history'] = (_) => {
        'events': [
          {
            'seq': 1,
            'ts': 1795800000.0,
            'type': 'user.message',
            'payload': {'id': 'u1', 'text': 'Primer encargo'},
          },
          {
            'seq': 2,
            'ts': 1795800030.0,
            'type': 'message',
            'payload': {'id': 'm1', 'text': 'Respuesta 1'},
          },
          {
            'seq': 3,
            'ts': 1795800100.0,
            'type': 'user.message',
            'payload': {'id': 'u2', 'text': 'Revisa los cambios'},
          },
          {
            'seq': 4,
            'ts': 1795800110.0,
            'type': 'message',
            'payload': {'id': 'm2', 'text': 'Respuesta 2'},
          },
        ],
        'more': false,
      };
      await tester.pumpWidget(workApp(const SizedBox()));
      final feed = WorkFeed.acquire(env.connection, hub: env.hub);
      await settle(tester);
      final c = WorkThreadController(feed: feed, workId: work['id'] as String);
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: WorkTimeline(
              scope: WorkScope(
                connection: env.connection,
                controller: c,
                openPane: (_, _) {},
                openAgent: (_, _) {},
              ),
            ),
          ),
        ),
      );
      await settle(tester);
      final row = find.textContaining('Buscar usos del login');
      expect(row, findsOneWidget);
      final y = tester.getTopLeft(row).dy;
      expect(
        y,
        lessThan(tester.getTopLeft(find.text('Revisa los cambios')).dy),
      );
      expect(y, greaterThan(tester.getTopLeft(find.text('Primer encargo')).dy));
      c.dispose();
      feed.release();
      await endWork(tester);
    });
  });

  group('a bot\'s proposal names its bot, once (android-42/43)', () {
    testWidgets('the need is told once the thread\'s row is there', (
      tester,
    ) async {
      final env = FakeWork();
      env.client.answers['work.list'] = (_) => {
        'works': <Object>[],
        'rev': 1,
        'more': false,
      };
      env.client.answers['needs.list'] = (_) => {
        'needs': <Object>[],
        'count': 0,
      };
      final creators = <String?>[];
      WorkFeed.onNeeds = (feed) {
        for (final need in feed.needs.needs) {
          creators.add(feed.work(need.work)?.createdBy.label);
        }
      };
      addTearDown(() => WorkFeed.onNeeds = null);
      await tester.pumpWidget(workApp(const SizedBox()));
      final feed = WorkFeed.acquire(env.connection, hub: env.hub);
      await settle(tester);
      final row =
          FakeConsoleAgentsServer.resultOf('work.get')['work']
              as Map<String, dynamic>;
      row['id'] = 'wrk_Pr0p0salAAAAAAAAAAAAAA';
      row['title'] = 'Plan del bot 4';
      row['state'] = 'running';
      row['rev'] = 99;
      row['created_by'] = {
        'kind': 'bot',
        'profile': 'default',
        'label': 'Hermes',
      };
      // The plugin sends both in the same millisecond, needs first.
      env.client.fakeEvents.add(
        const ConsoleAgentsGlobalEvent('needs.changed', {
          'needs': [
            // A proposal is never told now (owner, 29 nov): a bot's thread
            // that asks for a permission is, with its bot's name.
            {
              'id': 'pr_wrk_Pr0p0salAAAAAAAAAAAAAA',
              'kind': 'approval',
              'work': 'wrk_Pr0p0salAAAAAAAAAAAAAA',
              'agent': 'claude',
              'title': 'Plan del bot 4',
              'since': 1795800200.0,
            },
          ],
          'count': 1,
        }),
      );
      env.client.fakeEvents.add(
        ConsoleAgentsGlobalEvent('work.changed', {'work': row}),
      );
      await settle(tester);
      expect(creators, ['Hermes']);
      feed.release();
      await endWork(tester);
    });

    test('its headline is the sentence, its body only what it lacks', () {
      final t = NotifL10n('es');
      final named = NotificationService.workNeedHeadline(
        t,
        const WorkNeedNotice(
          needId: 'pr_1',
          kind: 'proposal',
          workId: 'wrk_1',
          title: 'Plan del bot 4',
          creator: 'Hermes',
        ),
      );
      expect(named.title, 'Hermes propone «Plan del bot 4»');
      expect(named.name, isEmpty);
    });
  });
}
