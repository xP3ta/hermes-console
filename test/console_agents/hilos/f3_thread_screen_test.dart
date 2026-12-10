// The thread's own screen as mocks v2 01, 02 (right) and 10 draw it: the
// composer box carries ■ while an agent works.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_screen.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/design/ambient_backdrop.dart';
import 'package:hermes_android/core/widgets/chat_control_sheet.dart'
    show ChatControlHeading, ChatControlRow;
import 'package:hermes_android/core/widgets/floating_chat_header.dart';
import 'package:hermes_android/core/widgets/island.dart' show ChatIsland;
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';

const _running = 'wrk_Lg1nF1xAAAAAAAAAAAAAAA';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(WorkFeed.disposeShared);

  testWidgets('a working thread\'s box shows ■ (its stop)', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final env = FakeWork();
    // The coder at work (the fixture's list has it waiting on a permission,
    // where the box says «Escribe a…» and ↑).
    Map<String, dynamic> working(Map<String, dynamic> row) => {
      ...row,
      'agents': [
        for (final a in (row['agents'] as List).cast<Map<String, dynamic>>())
          a['role'] == 'code' ? {...a, 'turn': 'running'} : a,
      ],
    };
    final list = FakeConsoleAgentsServer.resultOf('work.list');
    env.client.answers['work.list'] = (_) => {
      ...list,
      'works': [
        for (final w in (list['works'] as List).cast<Map<String, dynamic>>())
          w['id'] == _running ? working(w) : w,
      ],
    };
    final detail = FakeConsoleAgentsServer.resultOf('work.get');
    env.client.answers['work.get'] = (_) => {
      ...detail,
      'work': working(detail['work'] as Map<String, dynamic>),
    };
    env.client.answers['needs.list'] = (_) => {'needs': <Object>[], 'count': 0};
    await tester.pumpWidget(
      workApp(
        WorkScreen(connection: env.connection, workId: _running, hub: env.hub),
      ),
    );
    await settle(tester);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('work-composer-box')),
        matching: find.byKey(const ValueKey('stop')),
      ),
      findsOneWidget,
    );
    await endWork(tester);
  });

  // Owner, 30 nov: the header says the thread's name; no faces of who
  // worked, no «Equipo».
  testWidgets('the header is the thread\'s name, no faces, no team', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final env = FakeWork();
    await tester.pumpWidget(
      workApp(
        WorkScreen(connection: env.connection, workId: _running, hub: env.hub),
      ),
    );
    await settle(tester);
    // v30: the chat's floating header of glass, not a Material bar.
    expect(find.byType(AppBar), findsNothing);
    final bar = find.byKey(const ValueKey('work-header'));
    expect(tester.widget<FloatingChatHeader>(bar).glass, isTrue);
    expect(
      find.descendant(
        of: find.byType(WorkScreen),
        matching: find.byType(HermesReadingZone),
      ),
      findsOneWidget,
    );
    expect(
      find.ancestor(
        of: find.byType(TextField),
        matching: find.byKey(const ValueKey('work-foot-glass')),
      ),
      findsOneWidget,
    );
    // The title, and only ⋯ beside it (no team button nor +/−).
    final title =
        FakeConsoleAgentsServer.resultOf('work.get')['work']['title'] as String;
    expect(
      find.descendant(of: bar, matching: find.text(title)),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('work-faces')), findsNothing);
    expect(find.byKey(const ValueKey('work-changes')), findsNothing);
    expect(
      find.descendant(
        of: bar,
        matching: find.byKey(const ValueKey('work-more')),
      ),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel(RegExp(RegExp.escape(title))), findsWidgets);
    expect(find.byKey(const ValueKey('work-team')), findsNothing);
    await endWork(tester);
  });

  // v30: the foot floats over the turns like the chat's, the turns keep
  // its room at their end, and the sides keep clear of a notch.
  testWidgets('the foot floats over the turns; the sides clear a notch', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(915, 412);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(left: 48, right: 48);
    addTearDown(tester.view.reset);
    final env = FakeWork();
    await tester.pumpWidget(
      workApp(
        WorkScreen(connection: env.connection, workId: _running, hub: env.hub),
      ),
    );
    await settle(tester);
    final list = find.byKey(const ValueKey('work-timeline'));
    final foot = tester.getRect(find.byKey(const ValueKey('work-foot-glass')));
    expect(tester.getRect(list).bottom, foot.bottom);
    final padding = tester.widget<ListView>(list).padding! as EdgeInsets;
    expect(padding.bottom, greaterThanOrEqualTo(foot.height));
    expect(tester.getRect(list).left, greaterThanOrEqualTo(48));
    expect(
      tester.getRect(find.byKey(const ValueKey('work-more'))).right,
      lessThanOrEqualTo(915 - 48),
    );
    await endWork(tester);
  });

  testWidgets('a thread not loaded yet has no empty island', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final env = FakeWork();
    await tester.pumpWidget(
      workApp(
        WorkScreen(connection: env.connection, workId: _running, hub: env.hub),
      ),
    );
    // Its first frame: nothing loaded, the header with no island yet.
    expect(find.byKey(const ValueKey('work-header')), findsOneWidget);
    expect(find.byType(ChatIsland), findsNothing);
    await settle(tester);
    expect(find.byType(ChatIsland), findsOneWidget);
    await endWork(tester);
  });

  // v30: ⋯ → «Historial» reopens a thread read-only; «Seguir aquí» gives
  // its box back. The ⋯ has a dot only with changes.
  testWidgets('⋯ → Historial reopens read-only; «Seguir aquí» writes', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final env = FakeWork();
    await tester.pumpWidget(
      workApp(
        WorkScreen(connection: env.connection, workId: _running, hub: env.hub),
      ),
    );
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('work-more')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('work-menu-history')));
    await settle(tester);
    expect(find.byKey(const ValueKey('work-history-panel')), findsOneWidget);
    final row = find.descendant(
      of: find.byKey(const ValueKey('work-history-panel')),
      matching: find.byKey(const ValueKey('work-history-row-$_running')),
    );
    await tester.tap(row);
    await settle(tester);
    expect(find.byType(WorkScreen), findsOneWidget);
    expect(find.byKey(const ValueKey('work-read-only')), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    // Read-only means it: ⋯ offers nothing that writes, and an agent
    // entered from «Agentes» is read-only too.
    await tester.tap(find.byKey(const ValueKey('work-more')));
    await settle(tester);
    expect(find.byKey(const ValueKey('work-menu-history')), findsOneWidget);
    for (final writes in ['rename', 'permissions', 'archive', 'stop']) {
      expect(find.byKey(ValueKey('work-menu-$writes')), findsNothing);
    }
    await tester.tapAt(const Offset(4, 4));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('work-agents-pill')));
    await settle(tester);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('work-agents-sheet')),
        matching: find.byKey(const ValueKey('work-agents-stop-ring')),
      ),
      findsNothing,
    );
    await tester.tap(
      find.byKey(const ValueKey('work-agents-row-cas_C0deAAAAAAAAAAAAAAAAAA')),
    );
    await settle(tester);
    expect(find.byType(WorkAgentScreen), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.byKey(const ValueKey('work-agent-back')));
    await settle(tester);
    final sheet = find.byKey(const ValueKey('work-agents-sheet'));
    if (sheet.evaluate().isNotEmpty) {
      await tester.tapAt(const Offset(4, 4));
      await settle(tester);
    }
    await tester.tap(find.byKey(const ValueKey('work-keep-here')));
    await settle(tester);
    expect(find.byKey(const ValueKey('work-read-only')), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    await endWork(tester);
  });

  // v30: the thread's ⋯ is the chat's window of glass (its rows, its
  // headings): the panels, then usage, permissions and history, then what
  // changes the thread. A dot on ⋯ only with changes.
  testWidgets('⋯ is the chat\'s window; a dot only with changes', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final env = FakeWork();
    await tester.pumpWidget(
      workApp(
        WorkScreen(connection: env.connection, workId: _running, hub: env.hub),
      ),
    );
    await settle(tester);
    final work =
        FakeConsoleAgentsServer.resultOf('work.get')['work']
            as Map<String, dynamic>;
    final changes = work['changes'] as Map<String, dynamic>?;
    final changed = ((changes?['files'] as num?) ?? 0) > 0;
    expect(
      find.byKey(const ValueKey('work-more-dot')),
      changed ? findsOneWidget : findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('work-more')));
    await settle(tester);
    final menu = find.byKey(const ValueKey('work-menu'));
    expect(menu, findsOneWidget);
    expect(
      find.descendant(of: menu, matching: find.byType(ChatControlHeading)),
      findsOneWidget,
    );
    for (final row in [
      'terminal',
      'files',
      'changes',
      'permissions',
      'history',
      'rename',
      'archive',
    ]) {
      final key = find.descendant(
        of: menu,
        matching: find.byKey(ValueKey('work-menu-$row')),
      );
      expect(tester.widget(key), isA<ChatControlRow>(), reason: row);
    }
    await tester.tap(find.byKey(const ValueKey('work-menu-history')));
    await settle(tester);
    expect(find.byKey(const ValueKey('work-history-panel')), findsOneWidget);
    await endWork(tester);
  });

  // Wide window: a panel chosen from ⋯ opens beside the thread («Cambios»
  // is the chat's one panel since v31, see work_thread_menu_test).
  testWidgets('wide: ⋯ → Uso opens beside the thread', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final env = FakeWork();
    await tester.pumpWidget(
      workApp(
        WorkScreen(connection: env.connection, workId: _running, hub: env.hub),
      ),
    );
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('work-more')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('work-menu-usage')));
    await settle(tester);
    expect(find.byKey(const ValueKey('work-side-panel')), findsOneWidget);
    await endWork(tester);
  });
}
