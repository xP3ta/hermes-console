// Chat de un hilo v61 (el propietario aprueba la maqueta; Claude como molde para todos
// los agentes): la píldora «Trabajando» abajo y centrada; títulos legibles
// (sin «Run», alias, sin detalle repetido, «File x» = la ruta); la línea en
// vivo nunca vacía; el turno terminado en «Trabajó N min · resumen por
// tipo»; el texto y el último razonamiento siempre visibles.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_timeline.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_live_line.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_turn_view.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_turns.dart';
import 'package:hermes_android/core/models/activity_snapshot.dart';

import '../support/work_fake_client.dart';

const _s = 'cas_C0deAAAAAAAAAAAAAAAAAA';
const double _t0 = 1795800000;
final _now = DateTime.fromMillisecondsSinceEpoch(((_t0 + 300) * 1000).round());

AgentStepItem _tool(
  String key,
  String name, {
  String? detail,
  double at = _t0 + 10,
  bool running = false,
}) => AgentStepItem(
  key: key,
  at: at,
  step: ActivityStep(
    id: key,
    kind: ActivityStepKind.tool,
    label: name,
    detail: detail,
    status: running ? ActivityStepStatus.running : ActivityStepStatus.done,
    duration: const Duration(milliseconds: 11),
  ),
);

AgentStepItem _think(String key, String text, {bool running = false}) =>
    AgentStepItem(
      key: key,
      at: _t0 + 20,
      step: ActivityStep(
        id: key,
        kind: ActivityStepKind.reasoning,
        label: '',
        status: running ? ActivityStepStatus.running : ActivityStepStatus.done,
        text: text,
      ),
    );

WorkTurn _turn(List<AgentTimelineItem> items, {bool live = false}) {
  final turn = WorkTurn(
    session: _s,
    index: 0,
    live: live,
    asked: const AgentUserItem(
      key: 'u1',
      clientId: null,
      text: 'Revisa la reconexión',
      state: AgentSendState.sent,
      at: _t0,
    ),
  );
  turn.items.addAll(items);
  return turn;
}

Future<void> _pump(
  WidgetTester tester,
  WorkTurn turn, {
  bool alone = false,
  bool expanded = false,
}) async {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    workApp(
      Scaffold(
        body: SingleChildScrollView(
          child: WorkTurnView(
            turn: turn,
            agent: null,
            agentLabel: 'Antigravity',
            connectionId: 'c1',
            now: _now,
            expanded: expanded,
            onExpand: () {},
            alone: alone,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

String _textsUnder(WidgetTester tester, Finder of) => [
  for (final e
      in find.descendant(of: of, matching: find.byType(RichText)).evaluate())
    (e.widget as RichText).text.toPlainText(),
].join(' | ');

void main() {
  group('v61 · píldora', () {
    testWidgets('«Trabajando» del chat del agente, abajo y centrada', (
      tester,
    ) async {
      await _pump(
        tester,
        _turn([_tool('t1', 'read_file', running: true)], live: true),
        alone: true,
      );
      final card = find.byKey(const ValueKey('work-live-card-$_s'));
      final head = find.descendant(
        of: card,
        matching: find.byType(WorkLiveHead),
      );
      final text = tester.getRect(
        find.descendant(of: head, matching: find.byType(Text)).first,
      );
      final box = tester.getRect(card);
      expect(text.center.dx, closeTo(box.center.dx, 1), reason: 'centrada');
      // Negativa: el texto nunca pegado a la izquierda de su tarjeta.
      expect(text.left, greaterThan(box.left + 24));
    });
  });

  group('v61 · títulos legibles', () {
    testWidgets('sin «Run», alias, sin detalle repetido, «File x» = ruta', (
      tester,
    ) async {
      await _pump(
        tester,
        _turn([
          _tool('t1', 'Run update_steps', detail: 'Run update_steps'),
          _tool('t2', 'Run invoke_subagent', detail: 'Run invoke_subagent'),
          _tool('t3', 'Run send_message'),
          _tool('t4', 'read_file', detail: 'File pubspec.yaml'),
        ]),
        expanded: true,
      );
      // Tramo 15: unfolded, the tools go in blocks; open them.
      for (final kind in ['explore', 'other']) {
        await tester.tap(find.byKey(ValueKey('work-tool-block-$_s-$kind')));
        await tester.pump();
      }
      final all = _textsUnder(tester, find.byType(WorkTurnView));
      expect(all, contains('Actualizó el plan'));
      expect(all, contains('Pidió ayuda a un subagente'));
      expect(all, contains('Envió un mensaje'));
      expect(all, contains('pubspec.yaml'));
      // Negativas: ninguna fila «Run …», ni duplicada, ni «File x».
      expect(all, isNot(contains('Run ')));
      expect(all, isNot(contains('File pubspec.yaml')));
      expect(all, isNot(contains('Actualizó el plan · Actualizó el plan')));
    });
  });

  group('v61 · línea en vivo nunca vacía', () {
    testWidgets('pensando: «Pensando» y su primera línea', (tester) async {
      await _pump(
        tester,
        _turn([
          _tool('t1', 'read_file', detail: 'File a.dart'),
          _think(
            'r1',
            'El reintento no tiene espera.\nHace falta un backoff.',
            running: true,
          ),
        ], live: true),
      );
      final line = find.byKey(const ValueKey('work-live-line-$_s'));
      expect(line, findsOneWidget);
      final said = _textsUnder(tester, line);
      expect(said, contains('Pensando'));
      expect(said, contains('El reintento no tiene espera.'));
      // Negativa: nunca «Ejecutando » vacío.
      expect(find.text('Ejecutando '), findsNothing);
    });

    testWidgets('herramienta en curso: el bloque y cuántas van', (
      tester,
    ) async {
      await _pump(
        tester,
        _turn([
          for (var i = 0; i < 3; i++) _tool('t$i', 'read_file'),
          _tool('t3', 'read_file', detail: 'File lib/a.dart', running: true),
        ], live: true),
      );
      final said = _textsUnder(
        tester,
        find.byKey(const ValueKey('work-live-line-$_s')),
      );
      expect(said.trim(), isNotEmpty);
      expect(said, contains('· 4'));
      // Negativa: ni en inglés ni con «File».
      expect(said, isNot(contains('File ')));
    });

    testWidgets('el paso ya terminó (11 ms): la línea sigue diciendo algo', (
      tester,
    ) async {
      await _pump(
        tester,
        _turn([_tool('t1', 'terminal', detail: 'flutter test')], live: true),
      );
      final said = _textsUnder(
        tester,
        find.byKey(const ValueKey('work-live-line-$_s')),
      );
      expect(said.trim(), isNotEmpty);
    });
  });

  group('v61 · turno terminado', () {
    testWidgets('«Trabajó 5 min» y el resumen por tipo, no «N pasos»', (
      tester,
    ) async {
      await _pump(
        tester,
        _turn([
          for (var i = 0; i < 3; i++) _tool('t$i', 'read_file'),
          _tool('c1', 'terminal'),
          _tool('c2', 'terminal', at: _t0 + 300),
          _think('r1', 'Pienso.'),
          const AgentAssistantItem(key: 'a1', text: 'Listo.', at: _t0 + 300),
        ]),
      );
      final all = _textsUnder(tester, find.byType(WorkTurnView));
      expect(all, contains('Trabajó 5 min'));
      expect(all, contains('2 comandos'));
      // Negativa: ya no cuenta «pasos» (contaba el razonamiento).
      expect(all, isNot(contains('pasos')));
      expect(all, contains('Listo.'));
    });
  });

  group('v61 · texto y razonamiento visibles', () {
    testWidgets('el último razonamiento se ve abierto, 3 líneas y ver más', (
      tester,
    ) async {
      await _pump(
        tester,
        _turn([
          _think('r0', 'Un razonamiento viejo.'),
          _tool('t1', 'read_file'),
          _think('r1', 'Uno\nDos\nTres\nCuatro\nCinco'),
          const AgentAssistantItem(key: 'a1', text: 'Listo.', at: _t0 + 300),
        ]),
      );
      final last = find.byKey(const ValueKey('work-reasoning-$_s'));
      expect(last, findsOneWidget);
      final text = tester.widget<Text>(
        find.descendant(of: last, matching: find.byType(Text)).last,
      );
      expect(text.maxLines, 3);
      expect(find.byKey(const ValueKey('work-reasoning-more-$_s')), findsOne);
      expect(find.textContaining('Listo.'), findsOneWidget);
      // Negativa: solo el último, no los viejos.
      expect(find.textContaining('Un razonamiento viejo.'), findsNothing);
    });

    testWidgets('en vivo y desplegado, el último razonamiento una sola vez', (
      tester,
    ) async {
      await _pump(
        tester,
        _turn([
          _think('r1', 'Miro la reconexión.'),
          _tool('t1', 'read_file', running: true),
        ], live: true),
        expanded: true,
      );
      expect(find.byKey(const ValueKey('work-reasoning-$_s')), findsOneWidget);
      // Negativa: nunca repetido entre el texto y los pasos.
      expect(find.textContaining('Miro la reconexión.'), findsOneWidget);
    });
  });

  group('v61 · herramientas por tipo (tramo 15)', () {
    final many = [
      for (var i = 0; i < 40; i++)
        _tool('f$i', 'read_file', detail: 'a$i.dart'),
      _tool('c1', 'terminal'),
      _tool('c2', 'Run terminal', at: _t0 + 300),
      const AgentAssistantItem(key: 'a1', text: 'Listo.', at: _t0 + 300),
    ];

    testWidgets('desplegado: un bloque por tipo, cerrados', (tester) async {
      await _pump(tester, _turn(many), expanded: true);
      const read = ValueKey('work-tool-block-$_s-explore');
      const run = ValueKey('work-tool-block-$_s-run');
      expect(find.byKey(read), findsOneWidget);
      expect(find.byKey(run), findsOneWidget);
      expect(_textsUnder(tester, find.byKey(read)), contains('40'));
      expect(_textsUnder(tester, find.byKey(run)), contains('2 comandos'));
      // Negativa: ninguna fila suelta hasta abrir un bloque.
      expect(find.byKey(const ValueKey('work-item-$_s-f0')), findsNothing);
      expect(find.byKey(const ValueKey('work-item-$_s-c1')), findsNothing);
      expect(find.textContaining('Listo.'), findsOneWidget);
    });

    testWidgets('un bloque abre su lista, virtualizada', (tester) async {
      await _pump(tester, _turn(many), expanded: true);
      await tester.tap(
        find.byKey(const ValueKey('work-tool-block-$_s-explore')),
      );
      await tester.pump();
      final list = find.byKey(const ValueKey('work-tool-list-$_s-explore'));
      expect(list, findsOneWidget);
      expect(find.byKey(const ValueKey('work-item-$_s-f0')), findsOneWidget);
      // Virtualizada: la fila 40 no se construye hasta que se ve.
      expect(find.byKey(const ValueKey('work-item-$_s-f39')), findsNothing);
      // Negativa: el otro bloque sigue cerrado.
      expect(find.byKey(const ValueKey('work-item-$_s-c1')), findsNothing);
      await tester.drag(list, const Offset(0, -4000));
      await tester.pump();
      expect(find.byKey(const ValueKey('work-item-$_s-f39')), findsOneWidget);
    });

    testWidgets('plegado: sin bloques', (tester) async {
      await _pump(tester, _turn(many));
      expect(
        find.byKey(const ValueKey('work-tool-block-$_s-explore')),
        findsNothing,
      );
    });
  });
}
