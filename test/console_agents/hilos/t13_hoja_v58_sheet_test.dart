// Hoja v58: la hoja «Trabajando N activos» en dos grupos, HILOS y EN SEGUNDO
// PLANO; la cabecera fija y la lista debajo; un solo estilo de parar.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_agents_sheet.dart'
    show workAgentCountWithBackground;
import 'package:hermes_android/core/console_agents/ui/work/work_chat_band.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';
import 't_agents_scenario.dart';

Future<void> _band(WidgetTester tester) async {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final env = FakeWork();
  serve(env, tFour());
  final turns = ValueNotifier(0);
  addTearDown(turns.dispose);
  await tester.pumpWidget(
    workApp(
      Scaffold(
        body: Column(
          children: [
            const Spacer(),
            WorkChatBand(
              connection: env.connection,
              hub: env.hub,
              sessions: const {chatSession},
              session: chatSession,
              profile: 'atlas',
              finishedTurns: turns,
            ),
          ],
        ),
      ),
    ),
  );
  await settle(tester);
  await tester.tap(find.byKey(const ValueKey('work-agents-pill')));
  await settle(tester);
}

void main() {
  test('«N activos» cuenta bien: un solo proceso es «1 activo»', () async {
    final s = await Strings.delegate.load(const Locale('es'));
    final one = workAgentCountWithBackground((
      active: 0,
      total: 0,
      working: 0,
      ended: 0,
    ), background: 1);
    expect(one.active, 1);
    expect(s.hilAgtActive(one.active), '1 activo');
    final two = workAgentCountWithBackground((
      active: 1,
      total: 1,
      working: 1,
      ended: 0,
    ), background: 1);
    expect(s.hilAgtActive(two.active), '2 activos');
    // Negativa: nunca «1 activos».
    expect(s.hilAgtActive(1), isNot(contains('activos')));
  });

  testWidgets('el grupo HILOS con su número; la cabecera fija sobre la lista', (
    tester,
  ) async {
    await _band(tester);
    final label = find.byKey(const ValueKey('work-agents-threads-label'));
    expect(label, findsOneWidget);
    expect(
      tester
          .widget<Text>(find.descendant(of: label, matching: find.byType(Text)))
          .data,
      matches(RegExp(r'^HILOS · \d+$')),
    );
    final head = find.byKey(const ValueKey('work-agents-head'));
    final list = find.byKey(const ValueKey('work-agents-list'));
    // Negativa: la cabecera no se desliza con la lista ni la tapa.
    expect(find.descendant(of: list, matching: head), findsNothing);
    expect(
      tester.getRect(list).top,
      greaterThanOrEqualTo(tester.getRect(head).bottom - 0.5),
    );
    await endWork(tester);
  });

  testWidgets('el parar de un hilo es el mismo círculo relleno de 32 dp', (
    tester,
  ) async {
    await _band(tester);
    final stop = find.byKey(ValueKey('work-agents-stop-$tWorkingSession'));
    final circle = find.descendant(
      of: stop,
      matching: find.byKey(const ValueKey('hermes-stop-circle')),
    );
    expect(tester.getSize(circle), const Size.square(32));
    expect(tester.widget<Material>(circle).color!.a, greaterThan(0));
    expect(tester.getSize(stop), const Size.square(48));
    // Negativa: ya no hay anillo sin relleno.
    expect(find.byKey(const ValueKey('work-agents-stop-ring')), findsNothing);
    await endWork(tester);
  });
}
