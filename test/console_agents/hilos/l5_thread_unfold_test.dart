// L5 · 1 (el propietario, 04-dic): los chats de hilos no despliegan su contenido
// (herramientas, razonamiento). Reproducido en el chat de un agente con un
// turno real en forma (razonamiento, 40 lecturas, otro razonamiento,
// respuesta) y otros turnos debajo para que la lista se desplace; y en el
// turno solo (v61): en vivo, los bloques por tipo a la vista; un turno de
// solo razonamiento no ofrece un pliegue que no abre nada.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_timeline.dart';
import 'package:hermes_android/core/console_agents/ui/agent_startup_banner.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_scope.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_thread_controller.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_timeline.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_turn_view.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_turns.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/models/activity_snapshot.dart';

import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';

const _code = 'cas_C0deAAAAAAAAAAAAAAAAAA';
const double _t0 = 1795800000;
const _long =
    'Una respuesta larga para que la lista tenga recorrido y el turno de '
    'arriba quede fuera de la vista al llegar al final del chat. ';

Map<String, dynamic> _event(int seq, double ts, String type, Object payload) =>
    {'seq': seq, 'ts': ts, 'type': type, 'payload': payload};

/// Turn 0: reasoning, forty reads, reasoning, the answer. Then three
/// plain turns.
List<Map<String, dynamic>> _events() {
  var seq = 0;
  final out = <Map<String, dynamic>>[
    _event(++seq, _t0, 'user.message', {'id': 'u0', 'text': 'Arregla 4401'}),
    _event(++seq, _t0 + 1, 'thinking', {'text': 'Primero miro el cliente.'}),
    for (var i = 0; i < 40; i++) ...[
      _event(++seq, _t0 + 2 + i, 'tool.start', {
        'tool_id': 'r$i',
        'name': 'read_file',
        'detail': 'lib/core/a$i.dart',
      }),
      _event(++seq, _t0 + 2 + i, 'tool.end', {
        'tool_id': 'r$i',
        'name': '',
        'ok': true,
        'ms': 9,
      }),
    ],
    _event(++seq, _t0 + 60, 'thinking', {'text': 'Ya sé dónde está el bucle.'}),
    _event(++seq, _t0 + 300, 'message', {'id': 'm0', 'text': 'Listo.'}),
  ];
  for (var turn = 1; turn <= 3; turn++) {
    out
      ..add(
        _event(++seq, _t0 + 1000 * turn, 'user.message', {
          'id': 'u$turn',
          'text': 'Encargo $turn',
        }),
      )
      ..add(
        _event(++seq, _t0 + 1000 * turn + 10, 'message', {
          'id': 'm$turn',
          'text': _long * 20,
        }),
      );
  }
  return out;
}

/// [events] and [running] are read at each request: a test can end a
/// live turn and reload.
void _serve(
  FakeWork env, {
  List<Map<String, dynamic>> Function()? events,
  bool Function()? running,
}) {
  final live = running ?? () => false;
  final read = events ?? _events;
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
      'state': live() ? 'running' : 'stopped',
      'turn': live() ? 'running' : 'idle',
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
    'events': read(),
    'more': false,
  };
  env.client.answers['session.resume'] = (params) => {
    'session': {
      'id': _code,
      'agent': 'claude',
      'state': live() ? 'running' : 'stopped',
    },
    'events': read(),
    'more': false,
    'open_approvals': <Object>[],
    'running': live(),
  };
}

/// The agent's chat (`only`), as el propietario reads it.
Future<WorkThreadController> _pump(
  WidgetTester tester, {
  List<Map<String, dynamic>> Function()? events,
  bool Function()? running,
}) async {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final env = FakeWork();
  _serve(env, events: events, running: running);
  await tester.pumpWidget(workApp(const SizedBox()));
  final feed = WorkFeed.acquire(env.connection, hub: env.hub);
  addTearDown(feed.release);
  await settle(tester);
  final work = FakeConsoleAgentsServer.resultOf('work.get')['work'] as Map;
  final c = WorkThreadController(feed: feed, workId: work['id'] as String);
  addTearDown(c.dispose);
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
  return c;
}

final Finder _outer = find
    .descendant(
      of: find.byKey(const ValueKey('work-timeline')),
      matching: find.byType(Scrollable),
    )
    .first;

double _pixels(WidgetTester tester) =>
    tester.state<ScrollableState>(_outer).position.pixels;

/// Up to turn 0 and its «Trabajó» open.
Future<void> _unfold(WidgetTester tester) async {
  final fold = find.byKey(const ValueKey('work-fold-$_code/u-1'));
  await tester.scrollUntilVisible(fold, -200, scrollable: _outer);
  await tester.pump();
  await tester.tap(fold);
  await tester.pump();
}

void main() {
  testWidgets('desplegado, el razonamiento anterior también se puede leer', (
    tester,
  ) async {
    await _pump(tester);
    await _unfold(tester);
    // El último razonamiento se ve siempre (v61).
    expect(find.textContaining('Ya sé dónde está el bucle.'), findsOneWidget);
    // Abrir cada bloque del turno: el razonamiento anterior tiene que estar.
    for (final block in find
        .byWidgetPredicate(
          (w) =>
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith(
                'work-tool-block-$_code-',
              ),
        )
        .evaluate()
        .toList()) {
      await tester.tap(find.byKey(block.widget.key!));
      await tester.pump();
    }
    expect(
      find.textContaining('Primero miro el cliente.'),
      findsOneWidget,
      reason: 'desplegado, el razonamiento anterior no aparece en ningún sitio',
    );
  });

  testWidgets('leer la lista de un bloque no arrastra el chat al final', (
    tester,
  ) async {
    final c = await _pump(tester);
    await _unfold(tester);
    await tester.tap(find.byKey(const ValueKey('work-tool-block-$_code-explore')));
    await tester.pump();
    final list = find.byKey(const ValueKey('work-tool-list-$_code-explore'));
    expect(list, findsOneWidget);
    final before = _pixels(tester);
    // Hasta el final de las 40 lecturas, dentro del bloque.
    for (var i = 0; i < 4; i++) {
      await tester.drag(list, const Offset(0, -300));
      await settle(tester);
    }
    await settle(tester);
    final read = _pixels(tester);
    // Llega algo del agente (un latido en vivo).
    c.live.value++;
    await tester.pump();
    await tester.pump();
    expect(
      _pixels(tester),
      closeTo(read, 1),
      reason:
          'antes ${before.toStringAsFixed(0)}, tras leer el bloque '
          '${read.toStringAsFixed(0)}: el chat no debe saltar al final',
    );
  });

  testWidgets('escondidos en vivo, al terminar el turno queda plegado', (
    tester,
  ) async {
    var live = true;
    final start = [
      _event(1, _t0, 'user.message', {'id': 'u0', 'text': 'Arregla 4401'}),
      _event(2, _t0 + 1, 'turn.start', <String, dynamic>{}),
      for (var i = 0; i < 3; i++) ...[
        _event(3 + 2 * i, _t0 + 2 + i, 'tool.start', {
          'tool_id': 'r$i',
          'name': 'read_file',
          'detail': 'lib/a$i.dart',
        }),
        _event(4 + 2 * i, _t0 + 2 + i, 'tool.end', {
          'tool_id': 'r$i',
          'name': '',
          'ok': true,
          'ms': 9,
        }),
      ],
      _event(9, _t0 + 9, 'tool.start', {
        'tool_id': 'c0',
        'name': 'terminal',
        'detail': 'flutter test',
      }),
    ];
    final end = [
      _event(10, _t0 + 60, 'tool.end', {
        'tool_id': 'c0',
        'name': '',
        'ok': true,
        'ms': 50000,
      }),
      _event(11, _t0 + 61, 'message', {'id': 'm0', 'text': 'Listo.'}),
      _event(12, _t0 + 62, 'turn.end', {'outcome': 'done'}),
    ];
    final c = await _pump(
      tester,
      events: () => [...start, if (!live) ...end],
      running: () => live,
    );
    const blocks = ValueKey('work-tool-blocks-$_code');
    // En vivo se ven (v61); el propietario los esconde tocando la línea en vivo.
    expect(find.byKey(blocks), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('work-live-line-$_code')));
    await tester.pump();
    expect(find.byKey(blocks), findsNothing);
    // El turno termina.
    live = false;
    await c.threadFor(_code)!.reload();
    await settle(tester);
    expect(find.text('Listo.'), findsOneWidget);
    expect(
      find.byKey(blocks),
      findsNothing,
      reason: 'terminado se pliega bajo «Trabajó»; esconderlo en vivo no '
          'debe dejarlo desplegado',
    );
  });

  testWidgets('el arranque de Pi, en el orden real del plugin, cae plegado '
      'bajo el mensaje del dueño, antes de «Trabajó»', (tester) async {
    // La forma de una sesión Pi de state.db: user.message, turn.start,
    // session.*, el arranque como `message` acp-m1, y luego herramientas.
    const banner =
        'pi v1.7.0\n---\n\n## Skills\n'
        '- /home/user/.agents/skills/media-use/SKILL.md\n'
        '- /home/user/.agents/skills/general-video/SKILL.md\n';
    final events = [
      _event(1, _t0, 'session.info', {
        'work': {'work': 'w', 'role': 'code'},
      }),
      _event(2, _t0, 'session.state', {'state': 'starting'}),
      _event(3, _t0, 'user.message', {'id': '', 'text': 'Lee ./BRIEF.md'}),
      _event(4, _t0 + 1, 'turn.start', <String, dynamic>{}),
      _event(5, _t0 + 1, 'session.state', {'state': 'idle'}),
      _event(6, _t0 + 2, 'session.info', {'model': 'qwen4'}),
      _event(7, _t0 + 3, 'message', {'id': 'acp-m1', 'text': banner}),
      _event(8, _t0 + 4, 'tool.start', {
        'tool_id': 'b0',
        'name': 'read_file',
        'detail': 'BRIEF.md',
      }),
      _event(9, _t0 + 4, 'tool.end', {
        'tool_id': 'b0',
        'name': '',
        'ok': true,
        'ms': 9,
      }),
      _event(10, _t0 + 30, 'message', {'id': 'acp-m2', 'text': 'Hecho.'}),
      _event(11, _t0 + 31, 'turn.end', {'outcome': 'done'}),
    ];
    await _pump(tester, events: () => events);
    final view = find.byType(AgentStartupBannerView);
    expect(view, findsOneWidget);
    expect(find.textContaining('SKILL.md'), findsNothing);
    // Dentro del turno del dueño: debajo de su mensaje, encima de la
    // respuesta.
    final asked = tester.getRect(find.text('Lee ./BRIEF.md'));
    final answer = tester.getRect(find.textContaining('Hecho.'));
    final shown = tester.getRect(view);
    expect(shown.top, greaterThan(asked.bottom));
    expect(shown.bottom, lessThanOrEqualTo(answer.top));
    // Es el arranque, no trabajo del turno: va antes de «Trabajó».
    final worked = tester.getRect(
      find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith('work-fold-$_code/'),
      ),
    );
    expect(
      shown.bottom,
      lessThanOrEqualTo(worked.top),
      reason: 'el arranque sale tras «Trabajó», a mitad del turno',
    );
  });

  testWidgets('con los eventos reales (tool.start → tool.end), la '
      'herramienta abierta enseña su comando entero', (tester) async {
    const command =
        'flutter test test/console_agents/hilos/l5_thread_unfold_test.dart '
        '--reporter expanded';
    final events = [
      _event(1, _t0, 'user.message', {'id': 'u0', 'text': 'Pasa los tests'}),
      _event(2, _t0 + 1, 'turn.start', <String, dynamic>{}),
      _event(3, _t0 + 2, 'tool.start', {
        'tool_id': 'c0',
        'name': 'terminal',
        'detail': command,
      }),
      _event(4, _t0 + 40, 'tool.end', {
        'tool_id': 'c0',
        'name': '',
        'ok': true,
        'ms': 38000,
      }),
      _event(5, _t0 + 41, 'message', {'id': 'm0', 'text': 'Pasan.'}),
      _event(6, _t0 + 42, 'turn.end', {'outcome': 'done'}),
    ];
    await _pump(tester, events: () => events);
    await tester.tap(find.byKey(const ValueKey('work-fold-$_code/u-1')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('work-tool-block-$_code-run')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('work-tool-row-t-c0')));
    await tester.pump();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('work-tool-content-t-c0')),
        matching: find.textContaining('--reporter expanded'),
      ),
      findsOneWidget,
      reason: 'el paso terminado perdió su comando: solo queda el ejecutable',
    );
  });

  group('el turno solo (v61)', () {
    AgentStepItem step(
      String key,
      ActivityStepKind kind, {
      String label = '',
      String? text,
      String? detail,
      bool running = false,
    }) => AgentStepItem(
      key: key,
      at: _t0 + 10,
      step: ActivityStep(
        id: key,
        kind: kind,
        label: label,
        text: text,
        detail: detail,
        status: running ? ActivityStepStatus.running : ActivityStepStatus.done,
      ),
    );

    Future<void> turnView(
      WidgetTester tester,
      List<AgentTimelineItem> items, {
      bool live = false,
      bool expanded = false,
      String? Function(String stepKey)? outputOf,
    }) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final turn = WorkTurn(
        session: _code,
        index: 0,
        live: live,
        asked: const AgentUserItem(
          key: 'u-1',
          clientId: null,
          text: 'Arregla 4401',
          state: AgentSendState.sent,
          at: _t0,
        ),
      )..items.addAll(items);
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: SingleChildScrollView(
              child: WorkTurnView(
                turn: turn,
                agent: null,
                agentLabel: 'Antigravity',
                connectionId: 'c1',
                now: DateTime.fromMillisecondsSinceEpoch(
                  ((_t0 + 300) * 1000).round(),
                ),
                expanded: expanded,
                onExpand: () {},
                outputOf: outputOf,
                alone: true,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('en vivo, los bloques por tipo se ven sin tocar nada', (
      tester,
    ) async {
      await turnView(tester, [
        for (var i = 0; i < 3; i++)
          step('r$i', ActivityStepKind.tool, label: 'read_file'),
        step('c1', ActivityStepKind.tool, label: 'terminal'),
        step('c2', ActivityStepKind.tool, label: 'terminal', running: true),
      ], live: true);
      expect(
        find.byKey(const ValueKey('work-tool-block-$_code-explore')),
        findsOneWidget,
        reason: 'v61 «1 · En vivo»: «Leyó 3 ficheros» a la vista',
      );
      expect(
        find.byKey(const ValueKey('work-tool-block-$_code-run')),
        findsOneWidget,
      );
      // La línea en vivo sigue ahí.
      expect(find.byKey(const ValueKey('work-live-line-$_code')), findsOne);
    });

    testWidgets('solo razonamiento: sin pliegue que no abre nada', (
      tester,
    ) async {
      await turnView(tester, [
        step('t1', ActivityStepKind.reasoning, text: 'Miro la reconexión.'),
        const AgentAssistantItem(key: 'a1', text: 'Listo.', at: _t0 + 300),
      ]);
      expect(find.textContaining('Miro la reconexión.'), findsOneWidget);
      // Negativa: el «Trabajó» no lleva chevron si no hay nada debajo.
      expect(find.byKey(const ValueKey('work-fold-$_code/u-1')), findsNothing);
    });

    testWidgets('un bloque abierto mide lo que sus filas: sin hueco y sin inflarlas', (
      tester,
    ) async {
      await turnView(tester, [
        for (var i = 0; i < 3; i++)
          step('r$i', ActivityStepKind.tool, label: 'read_file'),
        step('c1', ActivityStepKind.tool, label: 'terminal', running: true),
      ], live: true);
      await tester.tap(
        find.byKey(const ValueKey('work-tool-block-$_code-explore')),
      );
      await tester.pump();
      final list = tester.getRect(
        find.byKey(const ValueKey('work-tool-list-$_code-explore')),
      );
      final last = tester.getRect(
        find.byKey(const ValueKey('work-item-$_code-r2')),
      );
      expect(
        list.bottom - last.bottom,
        lessThan(1),
        reason: 'hueco bajo la última fila: ${list.bottom - last.bottom} dp',
      );
      // Negativa: las filas no se tocan (no tienen acción), así que no se
      // inflan a 48 dp; quedan compactas como en la v61 «3 · Abierto».
      expect(last.height, lessThan(48));
    });

    testWidgets('lecturas reales con su fichero y un comando corto: filas '
        'compactas, sin chevron ni toque (no hay nada más que enseñar)', (
      tester,
    ) async {
      await turnView(tester, [
        for (var i = 0; i < 12; i++)
          step(
            'r$i',
            ActivityStepKind.tool,
            label: 'read_file',
            detail: 'lib/core/console_agents/a$i.dart',
          ),
        step('l1', ActivityStepKind.tool, label: 'terminal', detail: 'ls'),
        step('c1', ActivityStepKind.tool, label: 'terminal', running: true),
      ], live: true);
      await tester.tap(
        find.byKey(const ValueKey('work-tool-block-$_code-explore')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('work-tool-block-$_code-run')));
      await tester.pump();
      for (final key in [for (var i = 0; i < 12; i++) 'r$i', 'l1']) {
        final row = find.byKey(ValueKey('work-item-$_code-$key'));
        expect(row, findsOneWidget, reason: key);
        // La fila ya enseña «a0.dart» o «ls»: abrirla solo lo repetiría.
        expect(
          find.byKey(ValueKey('work-tool-row-$key')),
          findsNothing,
          reason: '$key no tiene nada más que enseñar',
        );
        expect(
          find.descendant(
            of: row,
            matching: find.byIcon(HIcons.expand_more_rounded),
          ),
          findsNothing,
          reason: '$key sin chevron',
        );
        expect(tester.getSize(row).height, lessThan(48), reason: key);
      }
      final list = tester.getRect(
        find.byKey(const ValueKey('work-tool-list-$_code-explore')),
      );
      expect(
        list.height,
        lessThan(12 * 36),
        reason: '12 lecturas miden ${list.height} dp',
      );
    });

    testWidgets('el bloque del razonamiento lleva el icono de pensar', (
      tester,
    ) async {
      await turnView(tester, [
        step('t0', ActivityStepKind.reasoning, text: 'Primero el cliente.'),
        step('r0', ActivityStepKind.tool, label: 'read_file'),
        step('t1', ActivityStepKind.reasoning, text: 'Ya sé dónde está.'),
        step('c1', ActivityStepKind.tool, label: 'terminal', running: true),
      ], live: true);
      final block = find.byKey(
        const ValueKey('work-tool-block-$_code-reasoning'),
      );
      expect(block, findsOneWidget);
      expect(
        find.descendant(
          of: block,
          matching: find.byIcon(HIcons.psychology_outlined),
        ),
        findsOneWidget,
      );
    });
    testWidgets('una herramienta se abre: su comando entero y la salida que '
        'la app guardó en vivo', (tester) async {
      // Un comando real de más de 64 caracteres (la fila lo corta ahí).
      const command =
          'flutter test test/console_agents/hilos/l5_thread_unfold_test.dart '
          'test/console_agents/hilos/t14_v61_turn_test.dart --reporter expanded';
      await turnView(
        tester,
        [
          step('c1', ActivityStepKind.tool, label: 'terminal', detail: command),
          const AgentAssistantItem(key: 'a1', text: 'Listo.', at: _t0 + 300),
        ],
        expanded: true,
        outputOf: (key) => key == 'c1' ? '00:07 +14: All tests passed!' : null,
      );
      await tester.tap(find.byKey(const ValueKey('work-tool-block-$_code-run')));
      await tester.pump();
      // Cerrada: la fila corta a 2 líneas y la salida no se ve.
      expect(find.textContaining('All tests passed!'), findsNothing);
      final row = find.byKey(const ValueKey('work-tool-row-c1'));
      expect(row, findsOneWidget, reason: 'la fila de la herramienta no se abre');
      expect(tester.getSize(row).height, greaterThanOrEqualTo(48));
      await tester.tap(row);
      await tester.pump();
      final content = find.byKey(const ValueKey('work-tool-content-c1'));
      expect(content, findsOneWidget);
      expect(
        find.descendant(
          of: content,
          matching: find.textContaining('t14_v61_turn_test.dart --reporter expanded'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: content,
          matching: find.textContaining('All tests passed!'),
        ),
        findsOneWidget,
      );
    });
  });
}
