// el propietario (Fold, 08-dic), de la hoja que abre «N de M tareas»: «El diseño es
// terrible». La maqueta (scratch/maqueta_tareas/tareas.html) pide:
//  - la hoja centrada y anclada sobre la píldora (salía pegada a la
//    izquierda: se anclaba a la caja de toda la tarjeta, a lo ancho);
//  - título «Tareas · 1 de 5» con su barra de avance;
//  - secciones En curso (resaltada, círculo girando) / Pendientes · N /
//    Hechas · N (tachadas y atenuadas), cada tarea en 2 líneas como mucho;
//  - sin el botón «⋯»;
//  - todo hecho: «Tareas · 5 de 5 · listo», la barra llena, sin secciones;
//  - con 20 tareas, la lista hace scroll dentro de la hoja, que no pasa de
//    su altura máxima; el título y la barra se quedan arriba.
// El contador no cuenta las canceladas: 1 hecha + 1 pendiente = «1 de 2».
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/models/agent_task_list.dart';
import 'package:hermes_android/core/models/subagent_activity.dart';
import 'package:hermes_android/core/services/delegation_control.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/chat_live_work.dart';
import 'package:hermes_android/core/widgets/subagent_activity_card.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import 'support/inter_font.dart';

final SubagentActivityScope _scope = SubagentActivityScope(
  connectionId: 'connection-tasks-sheet',
  parentSessionId: 'parent-tasks-sheet',
  runtimeSessionId: 'runtime-tasks-sheet',
  turnEpoch: 1,
);

SubagentActivity _finished(String id) => SubagentActivity(
  key: SubagentActivityKey(
    scope: _scope,
    identityKind: SubagentIdentityKind.subagent,
    stableId: id,
  ),
  source: SubagentActivitySource.native,
  phase: SubagentActivityPhase.completed,
  subagentId: id,
  childSessionId: 'session-$id',
  details: const SubagentActivityDetails(goalPreview: 'Revisar el proyecto'),
);

class _Delegation implements HermesDelegationGateway {
  @override
  Future<bool> delegationPaused() async => false;

  @override
  Future<bool> setDelegationPaused(bool paused) async => paused;
}

AgentTaskList _list(List<AgentTaskStatus> statuses, {String? long}) =>
    AgentTaskList(
      revision: 1,
      items: [
        for (final (i, status) in statuses.indexed)
          AgentTaskItem(
            id: 't$i',
            content: i == 1 && long != null ? long : 'PUBLIC_TASK_$i',
            status: status,
          ),
      ],
    );

const _done = AgentTaskStatus.completed;
const _now = AgentTaskStatus.inProgress;
const _todo = AgentTaskStatus.pending;
const _cancelled = AgentTaskStatus.cancelled;

/// The maqueta's plan: 1 hecha, 1 en curso, 3 pendientes: «1 de 5».
final _plan = _list(const [_done, _now, _todo, _todo, _todo]);

const _long =
    'Lectura: listar los cinco ficheros más recientes de scratch con su '
    'tamaño, su fecha y su propietario, ordenados del más nuevo al más '
    'viejo, y decir cuál pesa más y por qué podría ser así en este caso';

Widget _host(Widget child) => MaterialApp(
  locale: const Locale('es'),
  theme: AppTheme.fromId('dark'),
  localizationsDelegates: const [
    Strings.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  supportedLocales: Strings.supportedLocales,
  // As in the chat: the pill right above the composer, at the bottom.
  home: Scaffold(
    body: SafeArea(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          child,
          const SizedBox(key: ValueKey('composer'), height: 72),
        ],
      ),
    ),
  ),
);

// Never pumpAndSettle: the task in progress spins forever.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

/// The Fold open (884 × 1104 dp), or a phone.
void _view(WidgetTester tester, {Size size = const Size(884, 1104)}) {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size;
  addTearDown(tester.view.reset);
}

/// Opens the sheet from «N de M tareas»; [plan] then changes what the
/// card is given while the sheet stays open.
Future<void> _open(
  WidgetTester tester,
  AgentTaskList tasks, {
  ValueNotifier<AgentTaskList>? plan,
}) async {
  final live = ChatLiveWork();
  addTearDown(live.dispose);
  final shown = plan ?? ValueNotifier(tasks);
  await tester.pumpWidget(
    _host(
      ValueListenableBuilder<AgentTaskList>(
        valueListenable: shown,
        builder: (context, tasks, _) => SubagentActivityCard(
          activities: [
            for (final id in ['a', 'b']) _finished(id),
          ],
          turnWorking: true,
          capsule: true,
          live: live,
          activeTurn: 1,
          latestTurn: 1,
          turnOf: (_) => 1,
          tasks: tasks,
          delegationControl: _Delegation(),
        ),
      ),
    ),
  );
  await _settle(tester);
  await tester.tap(find.byKey(const ValueKey('work-pill-tasks')));
  await _settle(tester);
}

final _sheet = find.byKey(const ValueKey('delegates-sheet'));

Finder _inSheet(Finder finder) => find.descendant(of: _sheet, matching: finder);

Finder _row(int i) => find.byKey(ValueKey('agent-task-row-t$i'));

void main() {
  setUpAll(loadInterFont);

  testWidgets('en el Fold abierto la hoja sale centrada sobre la píldora, '
      'no pegada a la izquierda', (tester) async {
    _view(tester);
    await _open(tester, _plan);
    final pill = tester.getRect(find.byKey(const ValueKey('work-pill')));
    final sheet = tester.getRect(_sheet);
    expect(
      sheet.center.dx,
      moreOrLessEquals(pill.center.dx, epsilon: 2),
      reason: 'hoja $sheet, píldora $pill',
    );
    expect(sheet.bottom, lessThanOrEqualTo(pill.top), reason: 'sobre ella');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('«Tareas · 1 de 5» con su barra; En curso resaltada, '
      'Pendientes y Hechas en ese orden; sin «⋯»', (tester) async {
    _view(tester);
    await _open(tester, _plan);
    expect(_inSheet(find.text('Tareas · 1 de 5')), findsOneWidget);
    final bar = tester.widget<LinearProgressIndicator>(
      _inSheet(find.byKey(const ValueKey('agent-task-sheet-progress'))),
    );
    expect(bar.value, moreOrLessEquals(1 / 5));
    // Green already half-way, as the maqueta.
    expect(bar.color, AppTheme.fromId('dark').hermes.success);
    for (final title in const ['En curso', 'Pendientes · 3', 'Hechas · 1']) {
      expect(_inSheet(find.text(title)), findsOneWidget, reason: title);
    }
    double top(Finder f) => tester.getTopLeft(f).dy;
    expect(top(find.text('En curso')), lessThan(top(_row(1))));
    expect(top(_row(1)), lessThan(top(find.text('Pendientes · 3'))));
    expect(top(find.text('Pendientes · 3')), lessThan(top(_row(2))));
    expect(top(_row(4)), lessThan(top(find.text('Hechas · 1'))));
    expect(top(find.text('Hechas · 1')), lessThan(top(_row(0))));
    // The one at work: its band and its spinning circle.
    expect(
      find.descendant(
        of: _row(1),
        matching: find.byKey(const ValueKey('agent-task-current-band')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: _row(1),
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
    );
    // A done one: struck through and dimmed.
    final doneText = tester.widget<Text>(
      find.descendant(of: _row(0), matching: find.byType(Text)),
    );
    expect(doneText.style?.decoration, TextDecoration.lineThrough);
    expect(_inSheet(find.byIcon(HIcons.more_horiz_rounded)), findsNothing);
    // Opened from «N de M tareas»: the tasks alone, as the maqueta, no
    // tabs repeating the count; the bar right under the title.
    expect(_inSheet(find.byKey(const ValueKey('delegates-tabs'))), findsNothing);
    expect(_inSheet(find.text('Tareas 1/5')), findsNothing);
    final titleBox = tester.getRect(_inSheet(find.text('Tareas · 1 de 5')));
    final barBox = tester.getRect(
      _inSheet(find.byKey(const ValueKey('agent-task-sheet-progress'))),
    );
    expect(barBox.top - titleBox.bottom, inInclusiveRange(0, 24));
    expect(_inSheet(find.text('Revisar el proyecto')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('cada tarea, 2 líneas como mucho', (tester) async {
    _view(tester, size: const Size(390, 844));
    await _open(tester, _list(const [_done, _now, _todo], long: _long));
    final text = tester.widget<Text>(
      find.descendant(of: _row(1), matching: find.byType(Text)),
    );
    expect(text.maxLines, 2);
    expect(text.overflow, TextOverflow.ellipsis);
    final height = tester
        .getSize(find.descendant(of: _row(1), matching: find.byType(Text)))
        .height;
    final line = tester
        .getSize(find.descendant(of: _row(2), matching: find.byType(Text)))
        .height;
    expect(height, lessThanOrEqualTo(line * 2 + 1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('todo hecho: «Tareas · 5 de 5 · listo», la barra llena y sin '
      'secciones', (tester) async {
    _view(tester);
    // The last one ends while the sheet is open.
    final plan = ValueNotifier(_list(const [_done, _done, _done, _done, _now]));
    addTearDown(plan.dispose);
    await _open(tester, plan.value, plan: plan);
    expect(_inSheet(find.text('Tareas · 4 de 5')), findsOneWidget);
    plan.value = _list(const [_done, _done, _done, _done, _done]);
    await _settle(tester);
    expect(_inSheet(find.text('Tareas · 5 de 5 · listo')), findsOneWidget);
    final bar = tester.widget<LinearProgressIndicator>(
      _inSheet(find.byKey(const ValueKey('agent-task-sheet-progress'))),
    );
    expect(bar.value, 1);
    expect(_inSheet(find.text('Hechas · 5')), findsNothing);
    for (var i = 0; i < 5; i++) {
      expect(_row(i), findsOneWidget);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('el contador no cuenta las canceladas: «Tareas · 1 de 2»', (
    tester,
  ) async {
    _view(tester);
    await _open(tester, _list(const [_done, _todo, _cancelled]));
    expect(_inSheet(find.text('Tareas · 1 de 2')), findsOneWidget);
    expect(_row(2), findsOneWidget, reason: 'la cancelada se sigue viendo');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('con 20 tareas la lista hace scroll dentro de la hoja, que no '
      'pasa de su altura máxima; el título y la barra no se van', (
    tester,
  ) async {
    _view(tester, size: const Size(390, 844));
    await _open(
      tester,
      _list([_done, _done, _now, for (var i = 0; i < 17; i++) _todo]),
    );
    final sheet = tester.getRect(_sheet);
    expect(sheet.height, lessThanOrEqualTo(844 * 0.7 + 1));
    final list = _inSheet(find.byKey(const ValueKey('agent-task-sheet-list')));
    final scrollable = find
        .ancestor(of: list, matching: find.byType(Scrollable))
        .first;
    final position = tester.state<ScrollableState>(scrollable).position;
    expect(position.maxScrollExtent, greaterThan(0));
    final title = _inSheet(find.text('Tareas · 2 de 20'));
    final titleTop = tester.getTopLeft(title).dy;
    await tester.drag(scrollable, const Offset(0, -2000));
    await _settle(tester);
    expect(_row(19).hitTestable(), findsOneWidget);
    expect(tester.getTopLeft(title).dy, titleTop, reason: 'el título se queda');
    expect(
      _inSheet(find.byKey(const ValueKey('agent-task-sheet-progress')))
          .hitTestable(),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
  });
}
