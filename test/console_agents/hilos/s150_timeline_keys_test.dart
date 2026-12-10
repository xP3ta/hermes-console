// The thread's timeline gives no turn's row a GlobalKey: nothing measures
// the turns built in the lazy list, whether or not the ↓ drives it.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_scope.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_thread_controller.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_timeline.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/widgets/workspace/chat_workspace_host.dart'
    show ChatReadingWidth;

import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';

const _code = 'cas_C0deAAAAAAAAAAAAAAAAAA';

Map<String, dynamic> _serve(FakeWork env) {
  final work =
      FakeConsoleAgentsServer.resultOf('work.get')['work']
          as Map<String, dynamic>;
  work['state'] = 'done';
  work['attention'] = null;
  work['agents'] = [
    {
      'session': _code,
      'agent': 'claude',
      'label': 'Claude Code',
      'role': 'code',
      'state': 'stopped',
      'turn': 'idle',
    },
  ];
  work['subagents'] = <Object>[];
  env.client.answers['work.list'] = (_) => {
    'works': [work],
    'rev': work['rev'],
    'more': false,
  };
  env.client.answers['work.get'] = (_) => {
    'work': work,
    'sessions': <Object>[],
  };
  env.client.answers['session.history'] = (_) => {
    'events': [
      for (var turn = 0; turn < 3; turn++) ...[
        {
          'seq': 2 * turn + 1,
          'ts': 1795800000.0 + 100 * turn,
          'type': 'user.message',
          'payload': {'id': 'u$turn', 'text': 'Encargo $turn'},
        },
        {
          'seq': 2 * turn + 2,
          'ts': 1795800010.0 + 100 * turn,
          'type': 'message',
          'payload': {'id': 'm$turn', 'text': 'Respuesta $turn'},
        },
      ],
    ],
    'more': false,
  };
  return work;
}

/// Turn rows (a turn's reading-width body) wrapped in a GlobalKey.
int _globalRowKeys(WidgetTester tester) => tester
    .widgetList<KeyedSubtree>(find.byType(KeyedSubtree))
    .where(
      (subtree) =>
          subtree.key is GlobalKey && subtree.child is ChatReadingWidth,
    )
    .length;

void main() {
  for (final withScrub in [false, true]) {
    testWidgets('turn rows carry no GlobalKey (WorkScrub: $withScrub)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(412, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final env = FakeWork();
      final work = _serve(env);
      await tester.pumpWidget(workApp(const SizedBox()));
      final feed = WorkFeed.acquire(env.connection, hub: env.hub);
      await settle(tester);
      final c = WorkThreadController(feed: feed, workId: work['id'] as String);
      final scrub = withScrub ? WorkScrub() : null;
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: WorkTimeline(
              scrub: scrub,
              scope: WorkScope(
                connection: env.connection,
                controller: c,
                openPane: (_, _) {},
                openAgent: (_, _) {},
              ),
            ),
          ),
        ),
      );
      await settle(tester);
      expect(find.text('Encargo 2'), findsOneWidget);
      // Nothing measures the rows: no row keys.
      expect(_globalRowKeys(tester), 0);
      c.dispose();
      scrub?.dispose();
      feed.release();
      await endWork(tester);
    });
  }
}
