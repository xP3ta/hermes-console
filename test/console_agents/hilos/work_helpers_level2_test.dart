// Helpers of a helper (level 2): the plugin gives them the team agent's
// `root_session` and their parent's `parent_id`. They hang under their
// parent in the team agent's chat, and from the top in the parent's own
// chat (a requested helper's conversation, `WorkTimeline.only`).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_helpers_view.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';

const _running = 'wrk_Lg1nF1xAAAAAAAAAAAAAAA';
const _coder = 'cas_C0deAAAAAAAAAAAAAAAAAA';
const _helper = 'cas_He1perAAAAAAAAAAAAAAAA';

/// The requested helper of the contract's thread, with [_helper] as its
/// own session.
const _requested = 'sa-0-1a2b3c4d';

/// The helper [_requested] asked for, as the plugin tells it.
const _grandchild = 'toolu_01RevisarCierreMovil03';

Map<String, dynamic> _grandchildRow() => {
  'subagent_id': _grandchild,
  'parent_id': _requested,
  'depth': 1,
  'root_session': _coder,
  'child_session_id': null,
  'status': 'running',
  'goal': 'Revisar el cierre en el móvil',
  'name': 'general-purpose',
  'agent': 'codex',
  'origin': 'native',
  'started_at': 1795800200.0,
};

/// `work.get` of the contract's thread with [_grandchildRow] added.
Map<String, dynamic> _detail() {
  final detail = FakeConsoleAgentsServer.resultOf('work.get');
  ((detail['work'] as Map)['subagents'] as List).add(_grandchildRow());
  return detail;
}

/// `work.list` with the same row: the thread's list row is what the screen
/// draws while its detail is not newer.
Map<String, dynamic> _list() {
  final list = FakeConsoleAgentsServer.resultOf('work.list');
  for (final row in (list['works'] as List).cast<Map<String, dynamic>>()) {
    if (row['id'] == _running) {
      (row['subagents'] as List).add(_grandchildRow());
    }
  }
  return list;
}

Work _work() => Work.fromJson(_detail()['work'])!;

/// A server whose agents (the team's and the helper's) have a turn.
FakeWork _server() {
  final env = FakeWork();
  env.client.answers['work.get'] = (_) => _detail();
  env.client.answers['work.list'] = (_) => _list();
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

final Finder _timeline = find
    .descendant(
      of: find.byKey(const ValueKey('work-timeline')),
      matching: find.byType(Scrollable),
    )
    .first;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('the tree: under its parent for the team agent, from the top for '
      'the parent', () {
    final rows = workHelperRows(_work(), const {});
    final team = workHelperTree(rows, _coder);
    final at = team.indexWhere((e) => e.sub.id == _grandchild);
    expect(at, greaterThan(0));
    expect(team[at - 1].sub.id, _requested);
    expect(team[at].level, team[at - 1].level + 1);
    final own = workHelperTree(rows, _helper);
    expect(own.map((e) => (e.sub.id, e.level)), [(_grandchild, 0)]);
    // Nobody else's helpers.
    expect(workHelperTree(rows, 'cas_other'), isEmpty);
  });

  testWidgets('it shows in the team agent\'s chat and in its parent\'s', (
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
    // The team agent's chat: right under the helper that asked for it.
    final parent = find.byKey(const ValueKey('work-helper-$_requested'));
    await tester.scrollUntilVisible(parent, -200, scrollable: _timeline);
    await tester.pump();
    final child = find.byKey(const ValueKey('work-helper-$_grandchild'));
    expect(child, findsOneWidget);
    expect(
      tester.getTopLeft(child).dy,
      greaterThan(tester.getTopLeft(parent).dy),
    );
    // The parent's own chat.
    final open = find.byKey(const ValueKey('work-helper-open-$_requested'));
    await tester.ensureVisible(open);
    await tester.pump();
    await tester.tap(open);
    await settle(tester);
    expect(find.byType(WorkAgentScreen), findsOneWidget);
    final inAgent = find.descendant(
      of: find.byType(WorkAgentScreen),
      matching: find.byKey(
        const ValueKey('work-helper-$_grandchild'),
        skipOffstage: false,
      ),
    );
    final scroll = find
        .descendant(
          of: find.byType(WorkAgentScreen),
          matching: find.byKey(const ValueKey('work-timeline')),
        )
        .first;
    final list = find
        .descendant(of: scroll, matching: find.byType(Scrollable))
        .first;
    if (inAgent.evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('work-helper-$_grandchild')),
        -200,
        scrollable: list,
        maxScrolls: 20,
      );
    }
    expect(inAgent, findsOneWidget);
    await endWork(tester);
  });
}
