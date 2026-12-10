// L5 · 5 (el propietario, 04-dic, el «Continue after restart» de T3): solo la parte
// de app. Un turno que cortó un reinicio (el servicio marca la sesión
// parada sin cerrar el turno; o lo cierra «interrupted» sin que nadie lo
// parara) se ofrece para seguir al reabrir el hilo. Con el ajuste
// activado, la app le pide al agente que siga, una sola vez por turno;
// desactivado (por defecto: manda un mensaje y gasta cuota en nombre del
// dueño), una fila «Continuar» en el chat. Lo que paró el dueño, no.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_resume_after_restart.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_scope.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_thread_controller.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_timeline.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/widgets/hermes_ui.dart' show HermesGroup;
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/design_shots.dart' show loadDesignFonts;
import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';

const _code = 'cas_C0deAAAAAAAAAAAAAAAAAA';
const double _t0 = 1795800000;

Map<String, dynamic> _event(int seq, String type, Object payload) => {
  'seq': seq,
  'ts': _t0 + seq,
  'type': type,
  'payload': payload,
};

/// The owner's message, the turn, a read; then [end] (none: the service
/// restarted under it).
List<Map<String, dynamic>> _events({Map<String, dynamic>? end}) => [
  _event(1, 'user.message', {'id': 'u0', 'text': 'Arregla 4401'}),
  _event(2, 'turn.start', <String, dynamic>{}),
  _event(3, 'tool.start', {
    'tool_id': 'r0',
    'name': 'read_file',
    'detail': 'lib/a.dart',
  }),
  _event(4, 'tool.end', {'tool_id': 'r0', 'name': '', 'ok': true, 'ms': 9}),
  if (end != null) _event(5, 'turn.end', end),
];

FakeWork _serve(
  List<Map<String, dynamic>> events, {
  bool readOnly = false,
  String agentTurn = 'idle',
}) {
  final env = FakeWork(readOnly: readOnly);
  final work =
      FakeConsoleAgentsServer.resultOf('work.get')['work']
          as Map<String, dynamic>;
  work['state'] = 'stopped';
  work['attention'] = null;
  work['agents'] = [
    {
      'session': _code,
      'agent': 'claude',
      'label': 'Claude Code',
      'role': 'code',
      'state': agentTurn == 'idle' ? 'stopped' : 'running',
      'turn': agentTurn,
    },
  ];
  work['subagents'] = <Object>[];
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
    'events': events,
    'more': false,
  };
  env.client.answers['session.resume'] = (_) => {
    'session': {'id': _code, 'agent': 'claude', 'state': 'stopped'},
    'events': events,
    'more': false,
    'open_approvals': <Object>[],
    'running': false,
  };
  env.client.answers['work.send'] = (_) => <String, dynamic>{
    'delivered': 'sent',
  };
  return env;
}

/// The agent's chat over [env], as el propietario reopens it.
Future<void> _open(WidgetTester tester, FakeWork env) async {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(workApp(const SizedBox()));
  final feed = WorkFeed.acquire(env.connection, hub: env.hub);
  await settle(tester);
  final work = FakeConsoleAgentsServer.resultOf('work.get')['work'] as Map;
  final c = WorkThreadController(feed: feed, workId: work['id'] as String);
  await tester.pumpWidget(
    workApp(
      Scaffold(
        body: WorkTimeline(
          only: _code,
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
  addTearDown(() {
    c.dispose();
    feed.release();
  });
}

int _sends(FakeWork env) =>
    env.client.calls.where((call) => call.$1 == 'work.send').length;

const _row = ValueKey('work-resume-$_code');
const _action = ValueKey('work-resume-action-$_code');

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('desactivado: el turno cortado ofrece «Continuar» y no manda '
      'nada solo', (tester) async {
    final env = _serve(_events());
    await _open(tester, env);
    expect(find.byKey(_row), findsOneWidget);
    expect(_sends(env), 0, reason: 'por defecto no manda nada solo');
    expect(tester.getSize(find.byKey(_action)).height, greaterThanOrEqualTo(48));
    await tester.tap(find.byKey(_action));
    await settle(tester);
    expect(_sends(env), 1);
    await endWork(tester);
  });

  testWidgets('activado: lo pide una sola vez, aunque se reabra', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'work_resume_after_restart_v1': true,
    });
    final env = _serve(_events());
    await _open(tester, env);
    expect(_sends(env), 1);
    // Se reabre: el mismo turno cortado no se pide otra vez.
    await tester.pumpWidget(const SizedBox());
    await _open(tester, env);
    expect(_sends(env), 1);
    await endWork(tester);
  });

  testWidgets('«interrupted» sin que nadie lo parara también se ofrece', (
    tester,
  ) async {
    final env = _serve(_events(end: {'outcome': 'interrupted'}));
    await _open(tester, env);
    expect(find.byKey(_row), findsOneWidget);
    await endWork(tester);
  });

  testWidgets('lo que paró el dueño, terminó o falló no se ofrece', (
    tester,
  ) async {
    for (final end in [
      {'outcome': 'interrupted', 'stopped': true},
      {'outcome': 'done'},
      {'outcome': 'error', 'error': 'Claude Code hit a rate limit'},
    ]) {
      SharedPreferences.setMockInitialValues({
        'work_resume_after_restart_v1': true,
      });
      final env = _serve(_events(end: end));
      await _open(tester, env);
      expect(find.byKey(_row), findsNothing, reason: '$end');
      expect(_sends(env), 0, reason: '$end');
      await tester.pumpWidget(const SizedBox());
    }
    await endWork(tester);
  });

  testWidgets('una conexión de solo lectura nunca manda', (tester) async {
    SharedPreferences.setMockInitialValues({
      'work_resume_after_restart_v1': true,
    });
    final env = _serve(_events(), readOnly: true);
    await _open(tester, env);
    expect(_sends(env), 0);
    expect(find.byKey(_action), findsNothing);
    await endWork(tester);
  });

  testWidgets('el ajuste, en su grupo de Ajustes como los demás: sin '
      'avisos de maquetación y se guarda', (tester) async {
    await tester.pumpWidget(
      workApp(
        const Scaffold(
          body: HermesGroup(children: [WorkResumeAfterRestartSetting()]),
        ),
      ),
    );
    await settle(tester);
    // Como las filas de Ajustes: nada que tape su tinta dentro del grupo.
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('settings-work-resume-after-restart')));
    await settle(tester);
    expect(await WorkResumePrefs.enabled(), isTrue);
  });

  testWidgets('a 390 dp su explicación cabe entera en sus 2 líneas', (
    tester,
  ) async {
    // Con la fuente de la app: la de test mide 1 em por letra.
    await loadDesignFonts();
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      workApp(
        const Scaffold(
          body: HermesGroup(children: [WorkResumeAfterRestartSetting()]),
        ),
      ),
    );
    await settle(tester);
    final body = find.descendant(
      of: find.byKey(const ValueKey('settings-work-resume-after-restart')),
      matching: find.textContaining('Al reabrir'),
    );
    expect(body, findsOneWidget);
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: body, matching: find.byType(RichText)),
    );
    expect(paragraph.didExceedMaxLines, isFalse, reason: 'se corta con «…»');
  });

  testWidgets('no afirma la causa: el corte puede ser un reinicio o el tope '
      'de tiempo del turno', (tester) async {
    // Los «interrupted» sin «stopped» reales son el tope de 60 min del
    // servidor («ran past the server's time limit»), no un reinicio.
    final env = _serve(_events(end: {'outcome': 'interrupted'}));
    await _open(tester, env);
    final row = find.byKey(_row);
    final said = [
      for (final e in find
          .descendant(of: row, matching: find.byType(RichText))
          .evaluate())
        (e.widget as RichText).text.toPlainText(),
    ].join(' ');
    expect(said, isNot(contains('reinici')));
    await tester.tap(find.byKey(_action));
    await settle(tester);
    final sent = env.client.calls.lastWhere((c) => c.$1 == 'work.send').$2;
    expect(sent['text'] as String, isNot(contains('reinici')));
    expect(sent['to'], _code);
    await endWork(tester);
  });

  testWidgets('si el hilo dice que el agente ya corre o espera, ni se '
      'ofrece ni se manda', (tester) async {
    for (final turn in ['running', 'waiting']) {
      SharedPreferences.setMockInitialValues({
        'work_resume_after_restart_v1': true,
      });
      // El historial va por detrás de la fila del hilo: el corte ya se
      // retomó (otra pantalla, el bot) y el agente vuelve a trabajar.
      final env = _serve(
        _events(end: {'outcome': 'interrupted'}),
        agentTurn: turn,
      );
      await _open(tester, env);
      expect(find.byKey(_row), findsNothing, reason: turn);
      expect(_sends(env), 0, reason: turn);
      await tester.pumpWidget(const SizedBox());
    }
    await endWork(tester);
  });

  testWidgets('dos toques a «Continuar» mandan un solo mensaje', (tester) async {
    // Entre el envío y la llegada de su user.message (que borra el corte)
    // la fila sigue ahí.
    final env = _serve(_events());
    await _open(tester, env);
    await tester.tap(find.byKey(_action));
    await settle(tester);
    if (find.byKey(_action).evaluate().isNotEmpty) {
      await tester.tap(find.byKey(_action), warnIfMissed: false);
      await settle(tester);
    }
    expect(_sends(env), 1);
    await endWork(tester);
  });
}
