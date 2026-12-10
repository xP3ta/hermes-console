// The thread's ⋯ (v30): it acts on the thread as it is now, never on the
// one it was when it opened; the history it opens survives its ⋯ going
// away; its dot of changes is said, not only drawn.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_client.dart'
    show ConsoleAgentsGlobalEvent;
import 'package:hermes_android/core/console_agents/ui/work/work_screen.dart';
import 'package:hermes_android/core/work_hermes/work_git_copy.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_git_hub_gateway.dart';
import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';

void _view(WidgetTester tester) {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<FakeWork> _thread(
  WidgetTester tester,
  List<Map<String, dynamic>> rows,
) async {
  _view(tester);
  final env = FakeWork();
  serve(env, rows);
  await tester.pumpWidget(
    workApp(
      WorkScreen(connection: env.connection, workId: runningWork, hub: env.hub),
    ),
  );
  await settle(tester);
  return env;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    // The one «Cambios» reads the copy with a Git client of its own.
    debugWorkChangesGateway = (_) => FakeGitHubGateway();
  });
  tearDown(() => debugWorkChangesGateway = null);

  testWidgets('«Parar todo» goes once the thread ended', (tester) async {
    final env = await _thread(tester, [workingRow()]);
    await tester.tap(find.byKey(const ValueKey('work-more')));
    await settle(tester);
    expect(find.byKey(const ValueKey('work-menu-stop')), findsOneWidget);
    env.client.fakeEvents.add(
      ConsoleAgentsGlobalEvent('work.changed', {'work': toSaveRow()}),
    );
    await settle(tester);
    expect(find.byKey(const ValueKey('work-menu-stop')), findsNothing);
    await endWork(tester);
  });

  testWidgets('the history outlives its ⋯', (tester) async {
    await _thread(tester, [workingRow()]);
    await tester.tap(find.byKey(const ValueKey('work-more')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('work-menu-history')));
    await settle(tester);
    final row = find.byKey(const ValueKey('work-history-row-$runningWork'));
    expect(row, findsOneWidget);
    // The thread under it goes (its ⋯ with it) while the history is open.
    await tester.pumpWidget(workApp(const SizedBox()));
    await tester.pump();
    await tester.tap(row);
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(WorkScreen), findsNothing);
    await endWork(tester);
  });

  testWidgets('the dot of changes is said', (tester) async {
    await _thread(tester, [
      workingRow()
        ..['changes'] = {
          'files': 3,
          'additions': 12,
          'deletions': 4,
          'dirty': 3,
          'ahead': 0,
        },
    ]);
    expect(find.byKey(const ValueKey('work-more-dot')), findsOneWidget);
    final semantics = tester.ensureSemantics();
    expect(find.bySemanticsLabel(RegExp('3 cambios')), findsOneWidget);
    semantics.dispose();
    await endWork(tester);
  });

  // v31: the thread's ⋯ → Cambios is the chat's one «Cambios», on its
  // copy. m1472 (the owner, 6 Dec, f048161d): that is the one screen
  // (WorkGitCambios), «Este hilo» on this thread's copy.
  testWidgets('Cambios opens the one panel on the thread', (tester) async {
    await _thread(tester, [workingRow()]);
    await tester.tap(find.byKey(const ValueKey('work-more')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('work-menu-changes')));
    await settle(tester);
    final cambios = tester.widget<WorkGitCambios>(find.byType(WorkGitCambios));
    expect(cambios.hereId, runningWork);
    final here = cambios.sources.singleWhere((s) => s.id == runningWork);
    // Not read only: it may ask the thread's agent and start a repository.
    expect(here.onAsk, isNotNull);
    expect(here.createRepo, isTrue);
    // A pane as the others: its own screen, and back to the thread.
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await settle(tester);
    expect(find.byType(WorkGitCambios), findsNothing);
    await endWork(tester);
  });

  // Reopened from the history to be read: its «Cambios» writes nothing.
  testWidgets('read only, the thread\'s Cambios is read only', (tester) async {
    _view(tester);
    final env = FakeWork();
    serve(env, [workingRow()]);
    await tester.pumpWidget(
      workApp(
        WorkScreen(
          connection: env.connection,
          workId: runningWork,
          hub: env.hub,
          reading: true,
        ),
      ),
    );
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('work-more')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('work-menu-changes')));
    await settle(tester);
    // m1472: the one screen writes nothing but what a source allows; read
    // only, no source asks an agent or starts a repository.
    final sources = tester
        .widget<WorkGitCambios>(find.byType(WorkGitCambios))
        .sources;
    expect(sources, isNotEmpty);
    for (final source in sources) {
      expect(source.onAsk, isNull, reason: source.id);
      expect(source.createRepo, isFalse, reason: source.id);
    }
    await endWork(tester);
  });

  // A wide window: beside the thread, as the other panes.
  testWidgets('wide: Cambios opens beside the thread', (tester) async {
    await _thread(tester, [workingRow()]);
    tester.view.physicalSize = const Size(1280, 800);
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('work-more')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('work-menu-changes')));
    await settle(tester);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('work-side-panel')),
        matching: find.byType(WorkGitCambios),
      ),
      findsOneWidget,
    );
    await endWork(tester);
  });

  // «Modelo y sesión» from the thread's ⋯, for its main agent.
  testWidgets('⋯ → Modelo y sesión', (tester) async {
    await _thread(tester, [workingRow()]);
    await tester.tap(find.byKey(const ValueKey('work-more')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('work-menu-model')));
    await settle(tester);
    expect(find.byKey(const ValueKey('work-model-session')), findsOneWidget);
    await endWork(tester);
  });
}
