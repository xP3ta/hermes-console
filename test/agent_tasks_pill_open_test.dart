// el propietario (Fold, captura 0:21, un turno en curso): «las tareas no las puedo ni
// ver en el chat». La cápsula sobre el input decía «4 terminados | 1 de 7
// tareas»; tocar «1 de 7 tareas» abría los agentes (o la hoja de hilos, que
// no pinta tareas) y la lista del agente no aparecía en ningún sitio.
//
// Tocar el segmento de tareas abre, sobre el chat, la lista entera: cada
// tarea con su título y su estado (hecha, en curso, pendiente).
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/agent_task_list.dart';
import 'package:hermes_android/core/models/subagent_activity.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/chat_live_work.dart';
import 'package:hermes_android/core/widgets/subagent_activity_card.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'support/inter_font.dart';

final SubagentActivityScope _scope = SubagentActivityScope(
  connectionId: 'connection-tasks',
  parentSessionId: 'parent-tasks',
  runtimeSessionId: 'runtime-tasks',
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

const _titles = [
  'PUBLIC_TASK_ONE',
  'PUBLIC_TASK_TWO',
  'PUBLIC_TASK_THREE',
  'PUBLIC_TASK_FOUR',
  'PUBLIC_TASK_FIVE',
  'PUBLIC_TASK_SIX',
  'PUBLIC_TASK_SEVEN',
];

// 1 hecha, 1 en curso, 5 pendientes: «1 de 7 tareas».
final AgentTaskList _seven = AgentTaskList(
  revision: 1,
  items: [
    for (final (i, title) in _titles.indexed)
      AgentTaskItem(
        id: 't$i',
        content: title,
        status: switch (i) {
          0 => AgentTaskStatus.completed,
          1 => AgentTaskStatus.inProgress,
          _ => AgentTaskStatus.pending,
        },
      ),
  ],
);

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
  home: Scaffold(
    body: SafeArea(
      child: Align(alignment: Alignment.bottomCenter, child: child),
    ),
  ),
);

// Nunca pumpAndSettle: la tarea en curso gira sin fin.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> _pumpCapsule(WidgetTester tester, ChatLiveWork live) async {
  await tester.pumpWidget(
    _host(
      SubagentActivityCard(
        activities: [
          for (final id in ['a', 'b', 'c', 'd']) _finished(id),
        ],
        turnWorking: true,
        capsule: true,
        live: live,
        activeTurn: 1,
        latestTurn: 1,
        turnOf: (_) => 1,
        tasks: _seven,
      ),
    ),
  );
  await _settle(tester);
}

/// La cápsula de la captura: «4 terminados | 1 de 7 tareas».
void _expectCapsuleOfTheCapture() {
  final agents = find.byKey(const ValueKey('work-pill-agents'));
  expect(agents.hitTestable(), findsOneWidget);
  expect(
    find.descendant(of: agents, matching: find.text('4 terminados')),
    findsOneWidget,
  );
  final tasks = find.byKey(const ValueKey('work-pill-tasks'));
  expect(tasks.hitTestable(), findsOneWidget);
  expect(
    find.descendant(of: tasks, matching: find.text('1 de 7 tareas')),
    findsOneWidget,
  );
}

/// La lista entera, visible, cada tarea con su título y su estado.
void _expectTheWholeList(WidgetTester tester) {
  final checklist = find.byKey(const ValueKey('agent-task-checklist'));
  expect(checklist.hitTestable(), findsOneWidget);
  for (final (i, title) in _titles.indexed) {
    final row = find.byKey(ValueKey('agent-task-row-t$i'));
    expect(
      find.descendant(of: checklist, matching: row),
      findsOneWidget,
      reason: title,
    );
    expect(
      find.descendant(of: row, matching: find.text(title)),
      findsOneWidget,
      reason: title,
    );
    final state = switch (i) {
      0 => 'agent-task-icon-completed',
      1 => 'agent-task-icon-in-progress',
      _ => 'agent-task-icon-pending',
    };
    expect(
      find.descendant(of: row, matching: find.byKey(ValueKey(state))),
      findsOneWidget,
      reason: '$title: $state',
    );
  }
}

void main() {
  setUpAll(loadInterFont);

  testWidgets('tocar «1 de 7 tareas» junto a «4 terminados» muestra la lista '
      'con el título y el estado de cada tarea', (tester) async {
    final live = ChatLiveWork();
    addTearDown(live.dispose);
    await _pumpCapsule(tester, live);
    _expectCapsuleOfTheCapture();

    await tester.tap(find.byKey(const ValueKey('work-pill-tasks')));
    await _settle(tester);

    _expectTheWholeList(tester);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('con hilos en el chat (su hoja no pinta tareas), tocar las '
      'tareas también muestra la lista entera', (tester) async {
    final live = ChatLiveWork();
    addTearDown(live.dispose);
    var threadsOpened = 0;
    // La banda de hilos: su hoja pinta los hilos y la parte del chat.
    bool openThreads(GlobalKey anchor) {
      threadsOpened++;
      final section = live.section;
      showDialog<void>(
        context: anchor.currentContext!,
        builder: (context) => Dialog(
          key: const ValueKey('threads-sheet'),
          child: SingleChildScrollView(
            child: section?.call(context, () {}) ?? const SizedBox(),
          ),
        ),
      );
      return true;
    }

    live.attachThreadsOpener(openThreads);
    addTearDown(() => live.detachThreadsOpener(openThreads));
    await _pumpCapsule(tester, live);
    _expectCapsuleOfTheCapture();

    await tester.tap(find.byKey(const ValueKey('work-pill-tasks')));
    await _settle(tester);

    _expectTheWholeList(tester);
    expect(threadsOpened, 0, reason: 'las tareas no están en la hoja de hilos');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
