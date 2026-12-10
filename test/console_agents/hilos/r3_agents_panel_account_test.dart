// The Agents panel (sessions outside Hilos) with Console Code accounts
// (PROTOCOL §10.20, word `accounts`): the new-session sheet offers the
// chosen agent's accounts only when the server announces the word and the
// agent has more than one option; the account reaches `session.create`, and
// the dashboard's own sign-in sends nothing.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_thread_controller.dart';
import 'package:hermes_android/core/console_agents/console_agents_models.dart';
import 'package:hermes_android/core/console_agents/ui/agent_picker_sheet.dart';

import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';

List<ConsoleAgent> _agents() => [
  for (final raw
      in FakeConsoleAgentsServer.resultOf('agents.list')['agents'] as List)
    ConsoleAgent.fromJson(raw)!,
];

Future<AgentPick?> _pick(
  WidgetTester tester,
  FakeWorkClient client, {
  required String agent,
  String? account,
}) async {
  AgentPick? picked;
  await tester.pumpWidget(
    workApp(
      Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              picked = await showAgentPickerSheet(
                context,
                client: client,
                agents: _agents(),
                defaultFolder: '/home/me/work/tienda',
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await settle(tester);
  await tester.tap(find.byKey(ValueKey('agent-pick-$agent')));
  await settle(tester);
  if (account != null) {
    await tester.ensureVisible(
      find.byKey(const ValueKey('agent-pick-account')),
    );
    await tester.tap(find.byKey(const ValueKey('agent-pick-account')));
    await settle(tester);
    await tester.tap(find.byKey(ValueKey('agent-pick-account-$account')));
    await settle(tester);
  }
  final start = find.byKey(const ValueKey('agent-pick-start'));
  await tester.ensureVisible(start);
  await tester.tap(start);
  await settle(tester);
  return picked;
}

void main() {
  testWidgets('an agent with accounts offers them; the choice is returned', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final client = FakeWorkClient();
    final picked = await _pick(
      tester,
      client,
      agent: 'claude',
      account: 'trabajo',
    );
    expect(picked, (
      agent: 'claude',
      folder: '/home/me/work/tienda',
      account: 'trabajo',
    ));
    await endWork(tester);
  });

  testWidgets('the dashboard sign-in returns no account', (tester) async {
    final client = FakeWorkClient();
    final picked = await _pick(
      tester,
      client,
      agent: 'claude',
      account: 'default',
    );
    expect(picked!.account, isNull);
    await endWork(tester);
  });

  testWidgets('without `accounts` there is no account row', (tester) async {
    final client = FakeWorkClient(
      features: [
        for (final w in FakeConsoleAgentsServer.allFeatures)
          if (w != 'accounts') w,
      ],
    );
    await tester.pumpWidget(
      workApp(
        Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showAgentPickerSheet(
                context,
                client: client,
                agents: _agents(),
                defaultFolder: '/home/me/work/tienda',
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('agent-pick-claude')));
    await settle(tester);
    expect(find.byKey(const ValueKey('agent-pick-account')), findsNothing);
    await endWork(tester);
  });

  testWidgets('an agent without accounts has no account row', (tester) async {
    final client = FakeWorkClient();
    final agents = _agents();
    final plain = agents.firstWhere((a) => a.accounts.isEmpty);
    await tester.pumpWidget(
      workApp(
        Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showAgentPickerSheet(
                context,
                client: client,
                agents: agents,
                defaultFolder: '/home/me/work/tienda',
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await settle(tester);
    final row = find.byKey(ValueKey('agent-pick-${plain.id}'));
    await tester.ensureVisible(row);
    await tester.tap(row);
    await settle(tester);
    expect(find.byKey(const ValueKey('agent-pick-account')), findsNothing);
    await endWork(tester);
  });

  test('the account reaches session.create; default sends none', () async {
    final client = FakeWorkClient();
    client.answers['session.create'] = (p) => {
      'session': {
        'id': 'cas_AccAAAAAAAAAAAAAAAAAAA',
        'agent': p['agent'],
        'cwd': p['cwd'],
        'state': 'starting',
        'account': p['account'],
      },
      'events': <Object>[],
    };
    final thread = await AgentThreadController.create(
      client,
      agent: 'codex',
      cwd: '/home/me/work/tienda',
      account: 'personal',
    );
    expect(client.sent('session.create').single['account'], 'personal');
    expect(thread.session.account, 'personal');
    thread.dispose();
    final plain = await AgentThreadController.create(
      client,
      agent: 'codex',
      cwd: '/home/me/work/tienda',
      account: 'default',
    );
    expect(client.sent('session.create').last.containsKey('account'), isFalse);
    plain.dispose();
  });
}
