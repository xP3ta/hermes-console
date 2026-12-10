// Audit C9 (v27/v29 «un solo chat por agente») and R6 («Modelo y sesión»
// in every chat): the ⋯ of an agent's chat is the menu of THAT chat. Its
// «Modelo y sesión» is that agent's, not the thread's main agent's, and no
// row renames, archives, stops or undoes the whole thread.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';

const _coder = 'cas_C0deAAAAAAAAAAAAAAAAAA';
const _reviewer = 'cas_Rev1ewAAAAAAAAAAAAAAAA';

/// The thread at work, each agent on its own model.
Map<String, dynamic> _row() => workingRow()
  ..update('agents', (agents) {
    for (final agent in (agents as List).cast<Map<String, dynamic>>()) {
      agent['model'] = switch (agent['session']) {
        _coder => 'claude-opus-main',
        _reviewer => 'gpt-review-model',
        _ => null,
      };
    }
    return agents;
  });

Future<FakeWork> _agentChat(WidgetTester tester, {String? open}) async {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final env = FakeWork();
  serve(env, [_row()]);
  await tester.pumpWidget(
    workApp(
      WorkScreen(
        connection: env.connection,
        workId: runningWork,
        hub: env.hub,
        openSession: open,
      ),
    ),
  );
  await settle(tester);
  return env;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('an agent\'s ⋯ is its chat\'s menu: no row for the whole '
      'thread', (tester) async {
    await _agentChat(tester, open: _reviewer);
    expect(find.byType(WorkAgentScreen), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('work-agent-thread')));
    await settle(tester);
    expect(find.byKey(const ValueKey('work-menu')), findsOneWidget);
    for (final kept in ['model', 'history', 'files']) {
      expect(find.byKey(ValueKey('work-menu-$kept')), findsOneWidget);
    }
    for (final gone in ['rename', 'archive', 'stop', 'undo', 'permissions']) {
      expect(find.byKey(ValueKey('work-menu-$gone')), findsNothing);
    }
    await endWork(tester);
  });

  testWidgets('its «Modelo y sesión» is that agent\'s (R6)', (tester) async {
    await _agentChat(tester, open: _reviewer);
    await tester.tap(find.byKey(const ValueKey('work-agent-thread')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('work-menu-model')));
    await settle(tester);
    final sheet = find.byKey(const ValueKey('work-model-session'));
    expect(sheet, findsOneWidget);
    expect(
      find.descendant(of: sheet, matching: find.text('gpt-review-model')),
      findsWidgets,
    );
    expect(
      find.descendant(of: sheet, matching: find.text('claude-opus-main')),
      findsNothing,
    );
    await endWork(tester);
  });

  testWidgets('the thread\'s own ⋯ keeps its actions and its main agent', (
    tester,
  ) async {
    await _agentChat(tester);
    await tester.tap(find.byKey(const ValueKey('work-more')));
    await settle(tester);
    for (final kept in ['rename', 'archive', 'stop', 'model']) {
      expect(find.byKey(ValueKey('work-menu-$kept')), findsOneWidget);
    }
    await tester.tap(find.byKey(const ValueKey('work-menu-model')));
    await settle(tester);
    // The coder's model (the server may name it «Opus»), never the
    // reviewer's.
    final sheet = find.byKey(const ValueKey('work-model-session'));
    expect(sheet, findsOneWidget);
    expect(
      find.descendant(of: sheet, matching: find.text('gpt-review-model')),
      findsNothing,
    );
    await endWork(tester);
  });
}
