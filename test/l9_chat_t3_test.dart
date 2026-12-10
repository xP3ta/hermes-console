import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/models/activity_snapshot.dart';
import 'package:hermes_android/core/models/subagent_activity.dart';
import 'package:hermes_android/core/screens/subagent_detail_screen.dart'
    show SubagentDetailScreen;
import 'package:hermes_android/core/screens/turn_activity_memory.dart';
import 'package:hermes_android/core/services/session_reconciler.dart'
    show assistantActivityTraceKey;
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/theme/hermes_tokens.dart';
import 'package:hermes_android/core/theme/live_turn_tokens.dart';
import 'package:hermes_android/core/widgets/chat/live_turn_window.dart';
import 'package:hermes_android/core/widgets/chat/turn_activity_pill.dart';
import 'package:hermes_android/core/widgets/chat_event_cards.dart';
import 'package:hermes_android/core/widgets/chat_turn_activity.dart';
import 'package:hermes_android/core/widgets/subagent_activity_card.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

// L9 · el chat principal estilo T3, SOLO ADITIVO (decisión del propietario,
// 04-dic). Referencia: T3 real en el Fold (vídeo del 04-dic 17:43) y la v61.
//
// Primero se fija lo que el chat de un perfil ya enseña hoy, para que nada
// de lo añadido lo quite: «Trabajando 1:15» en una línea, las acciones como
// filas planas en una ventana de cuatro, el pensamiento cerrado sin
// fragmento (ronda 1), «✓ Trabajó …» al pie del turno terminado y la píldora
// de trabajo abajo y centrada. Luego, lo que se añade de T3.

final _start = DateTime(2026, 12, 4, 17, 42);
final _now = _start.add(const Duration(seconds: 75));
final _scope = SubagentActivityScope(
  connectionId: 'test',
  parentSessionId: 'parent',
  runtimeSessionId: 'runtime',
  turnEpoch: 1,
);

SubagentActivity _agent(
  String id, {
  SubagentActivityPhase phase = SubagentActivityPhase.running,
  String? goal,
  String? tool,
  String? toolPreview,
  String? summary,
  String? model,
  double? seconds,
}) => SubagentActivity(
  key: SubagentActivityKey(
    scope: _scope,
    identityKind: SubagentIdentityKind.subagent,
    stableId: id,
  ),
  source: SubagentActivitySource.native,
  phase: phase,
  subagentId: id,
  details: SubagentActivityDetails(
    goalPreview: goal,
    startedAt: _start.add(const Duration(seconds: 60)),
    activeToolName: tool,
    activeToolPreview: toolPreview,
    summaryPreview: summary,
    model: model,
    durationSeconds: seconds,
    completedAt: seconds == null
        ? null
        : _start.add(Duration(seconds: 60 + seconds.round())),
  ),
);

/// Los dos subagentes del vídeo de T3: uno terminado con su resultado y
/// otro trabajando con la herramienta en la mano.
final _agents = [
  _agent(
    'nativo',
    phase: SubagentActivityPhase.completed,
    goal: 'Prueba subagente nativo',
    summary: 'subagente nativo OK',
    model: 'Haiku 5.5',
    seconds: 3,
  ),
  _agent(
    'delegate',
    goal: 'Prueba delegate',
    tool: 'read_file',
    toolPreview: 'lib/main.dart',
    model: 'gpt-6-luna',
  ),
];

Widget _host(Widget child, {double width = 390}) => MaterialApp(
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: AppTheme.fromMode(AppThemeMode.dark),
  builder: (context, body) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: true),
    child: body!,
  ),
  home: Scaffold(
    body: Align(
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: width,
        child: SingleChildScrollView(child: child),
      ),
    ),
  ),
);

const _names = ['terminal', 'read_file', 'web_search'];

List<ChatTraceEvent> _tools(int done, {bool running = true}) => [
  for (var i = 0; i < done; i++)
    ChatTraceEvent(
      id: 't$i',
      label: _names[i % _names.length],
      status: 'completed',
      detail: 'objetivo $i',
      duration: const Duration(milliseconds: 1500),
    ),
  if (running)
    ChatTraceEvent(
      id: 't$done',
      label: _names[done % _names.length],
      status: 'running',
      detail: 'en curso',
      startedAt: _start.add(const Duration(seconds: 70)),
    ),
];

final _thought = ChatTraceEvent(
  id: 'r',
  label: 'Razonamiento',
  status: 'running',
  kind: ChatTraceEventKind.reasoning,
  preview:
      'Lo leo como una prueba de humo del chat\n'
      'Segunda línea, que plegada no sale',
);

/// El turno en vivo tal como lo monta el chat de un perfil (ChatScreen):
/// `LiveTurnScope(inlineActivity: true)` y la traza con `stepCards`.
Widget _liveTurn(
  List<ChatTraceEvent> events, {
  List<SubagentActivity> subagents = const [],
  void Function(SubagentActivity activity)? onOpen,
  String? headline = 'Pensando…',
}) => LiveTurnScope(
  inlineActivity: true,
  onOpenSubagent: onOpen,
  status: LiveTurnStatus(
    active: true,
    startedAt: _start,
    headline: headline,
    subagents: subagents,
  ),
  clock: () => _now,
  child: ThinkingTraceCard(
    active: true,
    stepCards: true,
    events: events,
    headerBuilder: (_, summary, details) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [summary, details],
    ),
  ),
);

/// El mismo turno terminado, con su pie como en ChatScreen.
Widget _settledTurn(
  List<ChatTraceEvent> events, {
  List<SubagentActivity> subagents = const [],
}) => LiveTurnScope(
  inlineActivity: true,
  status: LiveTurnStatus.idle,
  clock: () => _now,
  child: ThinkingTraceCard(
    active: false,
    stepCards: true,
    events: events,
    duration: const Duration(seconds: 72),
    subagents: subagents,
    headerBuilder: (_, summary, details) => TurnActivityFooter(
      summary: summary,
      details: details,
      actions: const [SizedBox.square(dimension: HermesSpace.tap)],
    ),
  ),
);

/// El texto del pensamiento solo asoma en la fila plegada de T3, y solo su
/// primera línea.
void _onlyFirstLineInT3Row() {
  expect(
    find.descendant(
      of: find.byKey(const ValueKey('turn-thought-t3')),
      matching: find.textContaining('prueba de humo'),
    ),
    findsOneWidget,
  );
  expect(find.textContaining('prueba de humo'), findsOneWidget);
  expect(find.textContaining('Segunda línea'), findsNothing);
}

Finder _keyed(String prefix) => find.byWidgetPredicate(
  (widget) =>
      widget.key is ValueKey<String> &&
      (widget.key! as ValueKey<String>).value.startsWith(prefix),
);

void main() {
  group('lo que el chat ya enseña sigue igual', () {
    testWidgets('en vivo: «Trabajando 1:15» en una línea, filas planas en '
        'una ventana de cuatro y el pensamiento sin fragmento', (tester) async {
      await tester.pumpWidget(
        _host(_liveTurn([_thought, ..._tools(6)], subagents: _agents)),
      );
      await tester.pump(const Duration(seconds: 1));

      final word = find.byKey(const ValueKey('chat-inline-activity-text'));
      final clock = find.byKey(const ValueKey('chat-inline-activity-clock'));
      expect(tester.widget<Text>(word).data, 'Trabajando');
      expect(tester.widget<Text>(clock).data, '1:15');
      expect(
        tester.getRect(clock).center.dy,
        closeTo(tester.getRect(word).center.dy, 1),
        reason: 'la palabra y su reloj van en una línea',
      );

      final rows = find.descendant(
        of: find.byKey(const ValueKey('live-turn-window')),
        matching: find.byType(LiveTurnRowPill),
      );
      expect(rows, findsNWidgets(HermesLiveTurn.windowRows));
      for (final row in tester.widgetList<LiveTurnRowPill>(rows)) {
        expect(row.plain, isTrue, reason: 'fila ${row.row.id} plana');
      }

      expect(find.byKey(const ValueKey('live-turn-fragment')), findsNothing);
      // Reescrito en L9 (coordinador, punto 2: razonamiento plegado como
      // T3). Antes: ningún texto del pensamiento. Sigue: el fragmento en
      // cursiva no sale y el pensamiento nace cerrado. Se añade la fila de
      // T3: solo su primera línea, en gris, dentro de `turn-thought-t3`.
      _onlyFirstLineInT3Row();
      // El diseño B (tarjetas con barra de progreso) sigue sin montarse.
      expect(find.byKey(const ValueKey('delegated-child-cards')), findsNothing);
    });

    testWidgets('terminado: «✓ Trabajó …» al pie, cerrado y con su check', (
      tester,
    ) async {
      await tester.pumpWidget(_host(_settledTurn(_tools(3, running: false))));
      await tester.pump(const Duration(seconds: 1));
      final line = find.byKey(const ValueKey('chat-inline-activity'));
      expect(line, findsOneWidget);
      expect(
        find.descendant(of: line, matching: find.byIcon(HIcons.done_rounded)),
        findsOneWidget,
      );
      final text = tester.widget<Text>(
        find.byKey(const ValueKey('chat-inline-activity-text')),
      );
      expect(text.data, startsWith('Trabajó 1 min 12 s'));
      expect(find.byKey(const ValueKey('live-turn-window')), findsNothing);
      expect(find.byKey(const ValueKey('turn-step-cards')), findsNothing);
      // Reescrito en L9 (coordinador, punto 4: «Trabajó N min ›» como T3).
      // Antes fijaba el ⌄ de hoy. Lo que se mantiene: el texto, el check,
      // el sitio (al pie) y que un toque abre los pasos. Cambia el glifo:
      // «›» cerrado, que gira hacia abajo al abrir (T3: «Worked for 17s ›»).
      Finder chevron() => find.descendant(
        of: line,
        matching: find.byIcon(HIcons.chevron_right_rounded),
      );
      expect(chevron(), findsOneWidget, reason: '«Trabajó … ›»');
      expect(
        find.descendant(
          of: line,
          matching: find.byIcon(HIcons.expand_more_rounded),
        ),
        findsNothing,
      );
      double turns() => tester
          .widget<AnimatedRotation>(
            find.ancestor(of: chevron(), matching: find.byType(AnimatedRotation)),
          )
          .turns;
      expect(turns(), 0, reason: 'cerrado: apunta a la derecha');
      await tester.tap(line);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const ValueKey('turn-step-cards')), findsOneWidget);
      expect(turns(), .25, reason: 'abierto: apunta hacia abajo');
    });

    testWidgets('la línea en vivo nunca está vacía: sin eventos, sin titular '
        'o solo pensando dice «Trabajando» y su reloj', (tester) async {
      for (final (events, headline) in [
        (<ChatTraceEvent>[], null),
        (<ChatTraceEvent>[], 'Pensando…'),
        ([_thought], 'Pensando…'),
      ]) {
        await tester.pumpWidget(_host(_liveTurn(events, headline: headline)));
        await tester.pump(const Duration(seconds: 1));
        final word = tester.widget<Text>(
          find.byKey(const ValueKey('chat-inline-activity-text')),
        );
        expect(word.data, 'Trabajando', reason: '$headline · $events');
        expect(
          find.byKey(const ValueKey('chat-inline-activity-clock')),
          findsOneWidget,
        );
        await tester.pumpWidget(const SizedBox());
      }
      // Pensando: la segunda línea lo dice (el razonamiento plegado), sin
      // enseñar su texto (el propietario, ronda 1 del 02-dic).
      await tester.pumpWidget(_host(_liveTurn([_thought])));
      await tester.pump(const Duration(seconds: 1));
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('live-turn-running')),
          matching: find.textContaining('Pensando'),
        ),
        findsOneWidget,
      );
      _onlyFirstLineInT3Row();
    });

    testWidgets('la píldora de trabajo va abajo y centrada', (tester) async {
      tester.view
        ..physicalSize = const Size(390, 800)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
          localizationsDelegates: Strings.localizationsDelegates,
          supportedLocales: Strings.supportedLocales,
          theme: AppTheme.fromMode(AppThemeMode.dark),
          home: Scaffold(
            // A todo lo ancho, como la pone ChatScreen (`Positioned` con
            // left y right a 0): el centrado es cosa de la píldora.
            body: Column(
              mainAxisAlignment: MainAxisAlignment.end,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SubagentActivityCard(
                  capsule: true,
                  capsulePadding: const EdgeInsets.symmetric(
                    horizontal: HermesSpace.x4,
                  ),
                  activities: _agents,
                  now: _now,
                  turnSnapshot: ActivitySnapshot(
                    turnActive: true,
                    turnStartedAt: _start,
                  ),
                  canSteer: (_) => false,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      final pill = find.byKey(const ValueKey('delegates-capsule'));
      expect(pill, findsOneWidget);
      expect(tester.getRect(pill).center.dx, closeTo(195, 1));
      expect(tester.getRect(pill).bottom, greaterThan(800 - HermesSpace.tap));
    });
  });

  group('razonamiento plegado como T3', () {
    // T3 (vídeo del 04-dic): cada razonamiento es una fila gris de una
    // línea, con el cerebro, su primera línea y «⌄»; un toque lo abre.
    testWidgets('bajo «Trabajando», una fila con la primera línea del último '
        'razonamiento, gris y de una línea, que se abre al tocarla', (
      tester,
    ) async {
      await tester.pumpWidget(_host(_liveTurn([_thought, ..._tools(2)])));
      await tester.pump(const Duration(seconds: 1));
      final row = find.byKey(const ValueKey('turn-thought-t3'));
      expect(row, findsOneWidget, reason: 'la fila de T3');
      final text = tester.widget<Text>(
        find.byKey(const ValueKey('turn-thought-t3-text')),
      );
      expect(text.data, 'Lo leo como una prueba de humo del chat');
      expect(text.maxLines, 1);
      expect(
        find.descendant(
          of: row,
          matching: find.byIcon(HIcons.expand_more_rounded),
        ),
        findsOneWidget,
      );
      expect(
        tester.getRect(row).top,
        greaterThanOrEqualTo(
          tester.getRect(find.byKey(const ValueKey('live-turn-card'))).bottom,
        ),
      );
      expect(tester.getSize(row).height, greaterThanOrEqualTo(HermesSpace.tap));
      // Nada de lo de hoy se va: la segunda línea sigue diciendo «Pensando».
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('live-turn-running')),
          matching: find.textContaining('Pensando'),
        ),
        findsOneWidget,
      );
      await tester.tap(row);
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('Segunda línea'), findsOneWidget);
    });

    testWidgets('un razonamiento terminado entre herramientas también sale, '
        'y sin razonamiento no hay fila', (tester) async {
      final done = ChatTraceEvent(
        id: 'r0',
        label: 'Razonamiento',
        status: 'completed',
        kind: ChatTraceEventKind.reasoning,
        preview: 'Primero miro el cliente',
        duration: const Duration(seconds: 3),
      );
      await tester.pumpWidget(_host(_liveTurn([done, ..._tools(2)])));
      await tester.pump(const Duration(seconds: 1));
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('turn-thought-t3-text')))
            .data,
        'Primero miro el cliente',
      );
      await tester.pumpWidget(_host(_liveTurn(_tools(2))));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const ValueKey('turn-thought-t3')), findsNothing);
    });
  });

  group('la línea en vivo nunca vacía', () {
    // La segunda línea («⌨ Ejecutando df ⌄») sale cuando dice algo más que
    // «Trabajando». Con un paso sin nombre (el plugin manda `name:''` en
    // algunos eventos) o un titular vacío se pintaba sin texto: icono y
    // caret solos. O dice algo, o no sale; «Trabajando» y su reloj siguen.
    final cases = <String, LiveTurnStatus>{
      'herramienta sin nombre': LiveTurnStatus(
        active: true,
        startedAt: _start,
        step: const ActivityStep(
          id: 'a',
          kind: ActivityStepKind.tool,
          label: '',
          status: ActivityStepStatus.running,
        ),
      ),
      'skill sin nombre': LiveTurnStatus(
        active: true,
        startedAt: _start,
        step: const ActivityStep(
          id: 'a',
          kind: ActivityStepKind.skill,
          label: '',
          status: ActivityStepStatus.running,
        ),
      ),
      'titular vacío': LiveTurnStatus(
        active: true,
        startedAt: _start,
        headline: '',
      ),
      'titular en blanco': LiveTurnStatus(
        active: true,
        startedAt: _start,
        headline: '  ',
      ),
    };
    for (final MapEntry(key: name, value: status) in cases.entries) {
      testWidgets('$name: la segunda línea dice algo o no sale', (
        tester,
      ) async {
        await tester.pumpWidget(
          _host(
            LiveTurnScope(
              inlineActivity: true,
              status: status,
              clock: () => _now,
              child: ThinkingTraceCard(
                active: true,
                stepCards: true,
                events: const [],
                headerBuilder: (_, summary, details) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [summary, details],
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(seconds: 1));
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('chat-inline-activity-text')),
              )
              .data,
          'Trabajando',
        );
        final second = find.byKey(const ValueKey('live-turn-running-text'));
        final said = second.evaluate().isEmpty
            ? null
            : tester.widget<Text>(second).data;
        expect(
          said == null || said.trim().isNotEmpty,
          isTrue,
          reason: 'segunda línea vacía: «$said»',
        );
      });
    }
  });

  group('quién abre la tarjeta (coordinador, punto 6)', () {
    // El chat pasa `onOpenSubagent` solo si hay quien abra: la cápsula con
    // `_subagentController` montada. Sin ella, la tarjeta no ofrece «›».
    testWidgets('el controlador da con qué abrir solo con su cápsula montada', (
      tester,
    ) async {
      final controller = SubagentActivityController();
      expect(controller.opener, isNull, reason: 'sin cápsula');
      await tester.pumpWidget(
        _host(
          SubagentActivityCard(
            capsule: true,
            controller: controller,
            activities: _agents,
            now: _now,
            turnSnapshot: ActivitySnapshot(
              turnActive: true,
              turnStartedAt: _start,
            ),
            canSteer: (_) => false,
          ),
        ),
      );
      expect(controller.opener, isNotNull, reason: 'cápsula montada');
      await tester.pumpWidget(const SizedBox());
      expect(controller.opener, isNull, reason: 'cápsula desmontada');
    });

    testWidgets('una tarjeta ya pintada gana y pierde su «›» cuando cambia '
        'quien abre, con el mismo estado del turno', (tester) async {
      // El chat reconstruye el ámbito con el mismo `status` cuando se monta
      // la cápsula o se empieza a editar un mensaje: la tarjeta debe
      // enterarse sin que cambie nada más.
      final status = LiveTurnStatus(
        active: true,
        startedAt: _start,
        headline: 'Pensando…',
        subagents: [_agent('solo', goal: 'Prueba delegate')],
      );
      final child = ThinkingTraceCard(
        active: true,
        stepCards: true,
        events: _tools(2),
        headerBuilder: (_, summary, details) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [summary, details],
        ),
      );
      // Como en ChatScreen: el host no se rehace; solo el ámbito, con el
      // mismo `child` (el transcript cacheado del ValueListenableBuilder).
      void Function(SubagentActivity)? open;
      late StateSetter rebuildScope;
      await tester.pumpWidget(
        _host(
          StatefulBuilder(
            builder: (context, setState) {
              rebuildScope = setState;
              return LiveTurnScope(
                inlineActivity: true,
                status: status,
                clock: () => _now,
                onOpenSubagent: open,
                child: child,
              );
            },
          ),
        ),
      );
      Finder chevron() => find.descendant(
        of: find.byKey(const ValueKey('turn-subagent-card-solo')),
        matching: find.byIcon(HIcons.chevron_right_rounded),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(chevron(), findsNothing);
      rebuildScope(() => open = (_) {});
      await tester.pump(const Duration(seconds: 1));
      expect(chevron(), findsOneWidget, reason: 'llegó quien abre');
      rebuildScope(() => open = null);
      await tester.pump(const Duration(seconds: 1));
      expect(chevron(), findsNothing, reason: 'ya no hay quien abra');
    });
  });

  group('al terminar, las tarjetas quedan dentro de «Trabajó ›» (T3)', () {
    // T3 (vídeo del 04-dic, fotogramas 22 y 29): al acabar, todo queda
    // plegado bajo «Worked for 17s ›», también los subagentes.
    final finished = [
      for (final a in _agents)
        _agent(
          a.key.stableId,
          phase: SubagentActivityPhase.completed,
          goal: a.goalPreview,
          summary: 'OK',
          model: a.details.model,
          seconds: 4,
        ),
    ];

    testWidgets('plegado no se ven; al abrir «Trabajó ›» están, quietas', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(_settledTurn(_tools(2, running: false), subagents: finished)),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const ValueKey('turn-subagent-cards')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('chat-inline-activity')));
      await tester.pump(const Duration(seconds: 1));
      final cards = find.byKey(const ValueKey('turn-subagent-cards'));
      expect(cards, findsOneWidget);
      expect(
        find.byKey(const ValueKey('turn-subagent-card-nativo')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: cards, matching: find.textContaining('Terminado')),
        findsNWidgets(2),
      );
    });

    test('un hijo que termina después del turno (o sigue en segundo plano) '
        'se sigue observando hasta que todos son terminales', () {
      // Revisión, punto 3: el último retrato con el turno activo puede
      // tener un hijo aún trabajando; si solo se observa con el turno
      // activo, el pliegue se queda «Trabajando» para siempre.
      final memory = TurnActivityMemory();
      memory.observeSubagents(1, _agents); // nativo terminado, delegate no
      Map<String, dynamic> row() => memory.withDelegates({
        'id': 'answer-1',
        'role': 'assistant',
        'content': 'Respuesta',
      }, 1);
      expect(
        (row()[TurnActivityMemory.subagentsKey] as List).last.isTerminal,
        isFalse,
      );
      // El turno ya no está activo; la lista viva trae al hijo terminado y a
      // uno de otro turno, que no se cuela.
      final ended = _agent(
        'delegate',
        phase: SubagentActivityPhase.completed,
        goal: 'Prueba delegate',
        summary: 'delegate OK',
        seconds: 9,
      );
      memory.settleSubagents(1, [
        ended,
        _agent('otro', goal: 'De otro turno'),
      ]);
      final shown = row()[TurnActivityMemory.subagentsKey] as List;
      expect(shown, hasLength(2));
      expect(shown.every((a) => (a as SubagentActivity).isTerminal), isTrue);
      expect(identical(shown.last, ended), isTrue);
      // Ya todos terminales: lo que llegue después no lo cambia.
      memory.settleSubagents(1, [_agent('delegate', goal: 'Prueba delegate')]);
      expect(
        identical((row()[TurnActivityMemory.subagentsKey] as List).last, ended),
        isTrue,
      );
    });

    testWidgets('con el pliegue ya pintado, la tarjeta del hijo que termina '
        'tras el turno se pone al día', (tester) async {
      // Como ChatScreen: la fila del pie no se rehace; solo el ámbito, con
      // la lista viva de subagentes, y con el mismo `child`.
      final ended = _agent(
        'delegate',
        phase: SubagentActivityPhase.completed,
        goal: 'Prueba delegate',
        summary: 'delegate OK',
        seconds: 9,
      );
      var roster = <SubagentActivity>[];
      late StateSetter rebuildScope;
      final child = ThinkingTraceCard(
        active: false,
        stepCards: true,
        events: _tools(2, running: false),
        duration: const Duration(seconds: 72),
        subagents: _agents,
        headerBuilder: (_, summary, details) => TurnActivityFooter(
          summary: summary,
          details: details,
          actions: const [],
        ),
      );
      await tester.pumpWidget(
        _host(
          StatefulBuilder(
            builder: (context, setState) {
              rebuildScope = setState;
              return LiveTurnScope(
                inlineActivity: true,
                status: LiveTurnStatus.idle,
                clock: () => _now,
                roster: roster,
                child: child,
              );
            },
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('chat-inline-activity')));
      await tester.pump(const Duration(seconds: 1));
      final card = find.byKey(const ValueKey('turn-subagent-card-delegate'));
      expect(
        find.descendant(of: card, matching: find.textContaining('Trabajando')),
        findsOneWidget,
      );
      rebuildScope(() => roster = [ended]);
      await tester.pump(const Duration(seconds: 1));
      expect(
        find.descendant(of: card, matching: find.textContaining('Terminado')),
        findsOneWidget,
        reason: 'el hijo terminó tras el turno',
      );
      expect(
        find.descendant(of: card, matching: find.text('delegate OK')),
        findsOneWidget,
      );
    });

    test('la memoria del turno guarda sus subagentes y los conserva en una '
        'relectura de la misma respuesta', () {
      final memory = TurnActivityMemory();
      memory.observeSubagents(1, _agents);
      memory.observeSubagents(1, finished);
      final shown = memory.withDelegates({
        'id': 'answer-1',
        'role': 'assistant',
        'content': 'Respuesta',
        assistantActivityTraceKey: [
          {
            'id': 't1',
            'kind': 'tool',
            'label': 'terminal',
            'status': 'completed',
          },
        ],
      }, 1);
      expect(shown[TurnActivityMemory.subagentsKey], finished);
      memory.settle(shown);
      final reread = memory.settle({
        'id': 'answer-1',
        'role': 'assistant',
        'content': 'Respuesta',
      });
      expect(reread[TurnActivityMemory.subagentsKey], finished);
      // Nunca pasan a otro turno.
      expect(
        memory
            .withDelegates({'id': 'answer-2'}, 2)
            .containsKey(TurnActivityMemory.subagentsKey),
        isFalse,
      );
    });
  });

  group('el «›» del pliegue de un turno terminado (revisión, punto 4)', () {
    // Comprobación: el abridor es el de la cápsula ACTUAL. Con un hijo que
    // ya no está en su lista no abre ese subagente: abre la lista entera de
    // la cápsula (SubagentActivityCard._openFromController → _openList).
    testWidgets('con un hijo que ya no está en su lista, el controlador abre '
        'la lista de la cápsula, no ese hijo', (tester) async {
      final controller = SubagentActivityController();
      await tester.pumpWidget(
        _host(
          SubagentActivityCard(
            capsule: true,
            controller: controller,
            activities: [_agents.first],
            now: _now,
            turnSnapshot: ActivitySnapshot(
              turnActive: true,
              turnStartedAt: _start,
            ),
            canSteer: (_) => false,
          ),
        ),
      );
      final outsider = _agent('de-otro-turno', goal: 'Ya no está');
      controller.open(outsider);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(SubagentDetailScreen), findsNothing);
      expect(find.byKey(const ValueKey('delegates-sheet')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('por eso, terminado el turno, sus tarjetas no ofrecen «›» '
        'aunque haya quien abra', (tester) async {
      await tester.pumpWidget(
        _host(
          LiveTurnScope(
            inlineActivity: true,
            status: LiveTurnStatus.idle,
            clock: () => _now,
            onOpenSubagent: (_) {},
            child: ThinkingTraceCard(
              active: false,
              stepCards: true,
              events: _tools(2, running: false),
              duration: const Duration(seconds: 72),
              subagents: _agents,
              headerBuilder: (_, summary, details) => TurnActivityFooter(
                summary: summary,
                details: details,
                actions: const [],
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('chat-inline-activity')));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const ValueKey('turn-subagent-cards')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('turn-subagent-cards')),
          matching: find.byIcon(HIcons.chevron_right_rounded),
        ),
        findsNothing,
        reason: 'el abridor actual no abre hijos de otro turno',
      );
    });
  });

  group('tarjeta de subagente en el turno (T3)', () {
    testWidgets('bajo la línea viva, una tarjeta con borde por subagente: '
        'punto, título, estado, tiempo, modelo y resultado', (tester) async {
      await tester.pumpWidget(_host(_liveTurn(_tools(2), subagents: _agents)));
      await tester.pump(const Duration(seconds: 1));

      final cards = find.byKey(const ValueKey('turn-subagent-cards'));
      expect(cards, findsOneWidget, reason: 'T3 pinta el subagente en el chat');
      expect(
        tester.getRect(cards).top,
        greaterThan(
          tester.getRect(find.byKey(const ValueKey('live-turn-card'))).bottom,
        ),
        reason: 'va bajo «Trabajando», no encima',
      );

      final done = find.byKey(const ValueKey('turn-subagent-card-nativo'));
      expect(done, findsOneWidget);
      Finder inDone(Finder f) => find.descendant(of: done, matching: f);
      expect(
        inDone(find.textContaining('Prueba subagente nativo')),
        findsOneWidget,
      );
      expect(inDone(find.textContaining('Terminado')), findsOneWidget);
      expect(inDone(find.text('0:03')), findsOneWidget);
      expect(inDone(find.text('Haiku 5.5')), findsOneWidget);
      expect(inDone(find.text('subagente nativo OK')), findsOneWidget);
      // El tiempo va a la derecha del título, como en T3.
      expect(
        tester.getRect(inDone(find.text('0:03'))).left,
        greaterThan(
          tester
              .getRect(inDone(find.textContaining('Prueba subagente nativo')))
              .right,
        ),
      );

      final live = find.byKey(const ValueKey('turn-subagent-card-delegate'));
      Finder inLive(Finder f) => find.descendant(of: live, matching: f);
      expect(inLive(find.textContaining('Prueba delegate')), findsOneWidget);
      expect(inLive(find.textContaining('Trabajando')), findsOneWidget);
      expect(inLive(find.text('0:15')), findsOneWidget);
      expect(inLive(find.textContaining('main.dart')), findsOneWidget);

      // Una tarjeta con borde, no una fila suelta.
      for (final card in [done, live]) {
        final bordered = find.descendant(
          of: card,
          matching: find.byWidgetPredicate(
            (w) =>
                w is DecoratedBox &&
                w.decoration is BoxDecoration &&
                (w.decoration as BoxDecoration).border != null,
          ),
        );
        expect(bordered, findsOneWidget);
      }
    });

    testWidgets('a 390 dp un título largo cede, el estado se lee entero', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          _liveTurn(
            _tools(2),
            subagents: [
              _agent(
                'largo',
                goal: 'Revisa la reconexión del cliente de agentes y el 4401',
              ),
            ],
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      final card = find.byKey(const ValueKey('turn-subagent-card-largo'));
      final status = find.descendant(
        of: card,
        matching: find.byKey(const ValueKey('turn-subagent-card-status')),
      );
      expect(status, findsOneWidget, reason: 'el estado, aparte del título');
      final painter = TextPainter(
        text: TextSpan(
          text: tester.widget<Text>(status).data,
          style: tester.widget<Text>(status).style,
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      expect(
        tester.getSize(status).width,
        greaterThanOrEqualTo(painter.width - 0.5),
        reason: 'el estado no se corta',
      );
      painter.dispose();
    });

    testWidgets('a 360 dp con texto ×2, título largo y «Sin confirmar», la '
        'tarjeta no desborda', (tester) async {
      tester.view
        ..physicalSize = const Size(360, 1600)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(360, 1600),
            textScaler: TextScaler.linear(2),
          ),
          child: _host(
            _liveTurn(
              _tools(2),
              subagents: [
                _agent(
                  'largo',
                  phase: SubagentActivityPhase.unknown,
                  goal: 'Revisa la reconexión del cliente de agentes y el 4401',
                ),
              ],
              onOpen: (_) {},
            ),
            width: 360,
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('turn-subagent-card-largo')),
        findsOneWidget,
      );
    });

    testWidgets('en vivo, el «›» abre el detalle de ESE subagente', (
      tester,
    ) async {
      final controller = SubagentActivityController();
      await tester.pumpWidget(
        _host(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SubagentActivityCard(
                capsule: true,
                controller: controller,
                activities: _agents,
                now: _now,
                turnSnapshot: ActivitySnapshot(
                  turnActive: true,
                  turnStartedAt: _start,
                ),
                canSteer: (_) => false,
              ),
              Builder(
                builder: (context) => _liveTurn(
                  _tools(2),
                  subagents: _agents,
                  onOpen: controller.opener,
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.byKey(const ValueKey('turn-subagent-card-nativo')));
      // El toque y luego la transición de la ruta del detalle.
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const ValueKey('delegates-sheet')), findsNothing);
      expect(find.byType(SubagentDetailScreen), findsOneWidget);
    });

    testWidgets('un toque abre el subagente, como su fila en la hoja: «›» y '
        '48 dp de toque', (tester) async {
      final opened = <String>[];
      await tester.pumpWidget(
        _host(
          _liveTurn(
            _tools(2),
            subagents: [_agent('solo', goal: 'Prueba delegate')],
            onOpen: (activity) => opened.add(activity.key.stableId),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      final card = find.byKey(const ValueKey('turn-subagent-card-solo'));
      expect(
        find.descendant(
          of: card,
          matching: find.byIcon(HIcons.chevron_right_rounded),
        ),
        findsOneWidget,
        reason: 'T3: el tiempo y «›» a la derecha',
      );
      expect(tester.getSize(card).height, greaterThanOrEqualTo(HermesSpace.tap));
      await tester.tap(card);
      expect(opened, ['solo']);
    });

    testWidgets('sin quien la abra, ni «›» ni alto inflado a 48 dp', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          _liveTurn(
            _tools(2),
            subagents: [_agent('solo', goal: 'Prueba delegate')],
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      final card = find.byKey(const ValueKey('turn-subagent-card-solo'));
      expect(
        find.descendant(
          of: card,
          matching: find.byIcon(HIcons.chevron_right_rounded),
        ),
        findsNothing,
      );
      // Una sola línea (sin modelo ni herramienta): su alto natural.
      expect(tester.getSize(card).height, lessThan(HermesSpace.tap));
    });

    testWidgets('sin subagentes no hay tarjetas; terminado sin subagentes '
        'recordados, tampoco', (tester) async {
      await tester.pumpWidget(_host(_liveTurn(_tools(2))));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const ValueKey('turn-subagent-cards')), findsNothing);
      await tester.pumpWidget(_host(_settledTurn(_tools(2, running: false))));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const ValueKey('turn-subagent-cards')), findsNothing);
      expect(_keyed('turn-subagent-card-'), findsNothing);
    });
  });
}
