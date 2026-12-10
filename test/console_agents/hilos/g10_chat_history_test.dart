// Audit G10 (v30 «Historial del chat»): the history of a chat's threads is
// reached from the ⋯ of a chat of Hermes too, not only from a thread's.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_history_panel.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_screen.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat_control_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';

ChatControlLabels _labels() => const ChatControlLabels(
  title: 'Este chat',
  refresh: 'Actualizar',
  details: 'Detalles',
  cron: 'Programar',
  delete: 'Borrar',
  readOnly: 'Solo lectura',
  content: 'Artefactos',
  history: 'Historial',
);

Widget _sheet({VoidCallback? onHistory}) => MaterialApp(
  theme: AppTheme.fromId('console'),
  home: Scaffold(
    body: ChatControlSheet(
      labels: _labels(),
      conversationTitle: 'Arreglar el botón',
      onRefresh: () {},
      onContent: () {},
      onHistory: onHistory,
    ),
  ),
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('the chat\'s ⋯ has «Historial» when it is offered', (
    tester,
  ) async {
    var opened = 0;
    await tester.pumpWidget(_sheet(onHistory: () => opened++));
    final row = find.byKey(const ValueKey('chat-control-history'));
    expect(row, findsOneWidget);
    expect(
      find.descendant(of: row, matching: find.text('Historial')),
      findsOneWidget,
    );
    await tester.tap(row);
    expect(opened, 1);
  });

  testWidgets('no threads to tell: no «Historial»', (tester) async {
    await tester.pumpWidget(_sheet());
    expect(find.byKey(const ValueKey('chat-control-history')), findsNothing);
  });

  testWidgets('it lists the threads born from the chat; one opens read '
      'only', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final env = FakeWork();
    serve(env, [workingRow()]);
    await tester.pumpWidget(
      workApp(
        Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () => showChatWorkHistory(
                context,
                connection: env.connection,
                hub: env.hub,
                chatSession: chatSession,
              ),
              child: const Text('⋯ → Historial'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('⋯ → Historial'));
    await settle(tester);
    expect(find.byKey(const ValueKey('work-history-panel')), findsOneWidget);
    final row = find.byKey(const ValueKey('work-history-row-$runningWork'));
    expect(row, findsOneWidget);
    await tester.tap(row);
    await settle(tester);
    final screen = tester.widget<WorkScreen>(find.byType(WorkScreen));
    expect(screen.workId, runningWork);
    expect(screen.reading, isTrue);
    await endWork(tester);
  });
}
