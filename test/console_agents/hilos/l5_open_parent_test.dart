// L5 · 3 (el propietario, 04-dic): en el chat de un hilo hijo (el de un ayudante que
// pidió un agente del hilo) falta «Open parent», como en T3: volver al chat
// del agente que lo pidió. Va arriba del transcript (la cabecera es de otro
// carril). Si el chat del padre ya está debajo, se vuelve a él; si no, se
// abre; nunca se apila padre → hijo → padre.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';

const _running = 'wrk_Lg1nF1xAAAAAAAAAAAAAAA';
const _coder = 'cas_C0deAAAAAAAAAAAAAAAAAA';
const _helper = 'cas_He1perAAAAAAAAAAAAAAAA';
const _requested = 'sa-0-1a2b3c4d';

FakeWork _server() {
  final env = FakeWork();
  env.client.answers['session.resume'] = (params) => {
    'session': {
      'id': params['session'],
      'agent': params['session'] == _helper ? 'codex' : 'claude',
      'cwd': '/home/me/work/tienda',
      'state': 'running',
    },
    'events': [
      {
        'seq': 1,
        'ts': 1795800100.0,
        'type': 'user.message',
        'payload': FakeConsoleAgentsServer.eventPayload('user.message'),
      },
      {
        'seq': 2,
        'ts': 1795800101.0,
        'type': 'message',
        'payload': {'id': 'm1', 'text': 'Reparto el trabajo.'},
      },
    ],
    'more': false,
    'open_approvals': <Object>[],
    'running': true,
  };
  env.client.answers['session.detach'] = (_) => <String, dynamic>{};
  return env;
}

/// The agents' chats on the stack, bottom first.
List<String> _chats(WidgetTester tester) => [
  for (final screen in tester.widgetList<WorkAgentScreen>(
    find.byType(WorkAgentScreen, skipOffstage: false),
  ))
    screen.session,
];

Future<void> _openHelper(WidgetTester tester) async {
  // In an agent's own chat its helpers are T3's group: open it first.
  final group = find.byKey(const ValueKey('work-subagents-head-$_coder'));
  if (group.evaluate().isNotEmpty) {
    await tester.ensureVisible(group);
    await tester.tap(group);
    await tester.pump();
  }
  final open = find.byKey(const ValueKey('work-helper-open-$_requested'));
  final list = find
      .descendant(
        of: find.byKey(const ValueKey('work-timeline')).last,
        matching: find.byType(Scrollable),
      )
      .first;
  await tester.scrollUntilVisible(open, -200, scrollable: list);
  await tester.pump();
  await tester.tap(open);
  await settle(tester);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('el chat del ayudante abre el de su padre; el del padre no '
      'tiene «padre»', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final env = _server();
    await tester.pumpWidget(
      workApp(
        WorkScreen(connection: env.connection, workId: _running, hub: env.hub),
      ),
    );
    await settle(tester);
    await _openHelper(tester);
    expect(_chats(tester), [_helper]);
    final parent = find.byKey(const ValueKey('work-open-parent'));
    expect(parent, findsOneWidget);
    expect(
      find.descendant(of: parent, matching: find.textContaining('Claude Code')),
      findsOneWidget,
    );
    expect(tester.getSize(parent).height, greaterThanOrEqualTo(48));
    await tester.tap(parent);
    await settle(tester);
    // No estaba debajo: se abre el del padre.
    expect(_chats(tester), [_helper, _coder]);
    // Negativa: un agente del equipo no es hijo de nadie aquí.
    expect(find.byKey(const ValueKey('work-open-parent')), findsNothing);
    await endWork(tester);
  });

  testWidgets('si el chat del padre está debajo, se vuelve a él', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final env = _server();
    await tester.pumpWidget(
      workApp(
        WorkScreen(connection: env.connection, workId: _running, hub: env.hub),
      ),
    );
    await settle(tester);
    // Hilo → chat del que programa → su ayudante.
    final coder = find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('work-agent-$_coder/'),
    );
    expect(coder, findsWidgets);
    await tester.tap(coder.first);
    await settle(tester);
    expect(_chats(tester), [_coder]);
    await _openHelper(tester);
    expect(_chats(tester), [_coder, _helper]);
    await tester.tap(find.byKey(const ValueKey('work-open-parent')));
    await settle(tester);
    // Negativa: nunca padre → hijo → padre.
    expect(_chats(tester), [_coder]);
    await endWork(tester);
  });
}
