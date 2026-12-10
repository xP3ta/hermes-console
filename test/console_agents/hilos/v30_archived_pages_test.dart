// v30 (review, 1 dic): the archived threads of a compacted chat are read
// part by part; «load more» goes on in each part from its own last row, so
// a busy part is not skipped past the oldest row of a quiet one.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_list_view.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';

import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';

Map<String, dynamic> _row(String chat, int n, double at) {
  final json =
      FakeConsoleAgentsServer.resultOf('work.get')['work']
          as Map<String, dynamic>;
  return json
    ..['id'] = 'wrk_${'$chat$n'.padRight(22, 'A')}'
    ..['title'] = '$chat $n'
    ..['state'] = 'done'
    ..['archived'] = true
    ..['updated_at'] = at
    ..['origin'] = {'kind': 'chat', 'session': chat};
}

void main() {
  testWidgets('«load more» goes on in every part from its own last row', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 892);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final env = FakeWork();
    // Part a: 50 recent rows, then 50 older ones. Part b: one old row.
    final a = [for (var i = 0; i < 100; i++) _row('a', i, 2000.0 - i)];
    final b = [_row('b', 0, 100)];
    env.client.answers['work.list'] = (params) {
      final rows = params['origin_session'] == 'a' ? a : b;
      final before = params['before'] as double?;
      final older = [
        for (final row in rows)
          if (before == null || (row['updated_at'] as double) < before) row,
      ];
      final page = older.take(50).toList();
      return {'works': page, 'rev': 9, 'more': older.length > page.length};
    };
    final feed = WorkFeed.acquire(env.connection, hub: env.hub);
    addTearDown(feed.release);
    await tester.runAsync(feed.refresh);
    await tester.pumpWidget(
      workApp(
        ArchivedWorksScreen(
          feed: feed,
          chats: const ['a', 'b'],
          onOpen: (_) {},
        ),
      ),
    );
    await settle(tester);
    final more = find.text('Ver más antiguos');
    await tester.dragUntilVisible(
      more,
      find.byType(ListView),
      const Offset(0, -400),
    );
    await tester.tap(more);
    await settle(tester);
    // The 51st row of part a, older than its first page, newer than b's.
    final next = a[50]['id'] as String;
    await tester.dragUntilVisible(
      find.byKey(ValueKey('work-archived-$next')),
      find.byType(ListView),
      const Offset(0, -400),
    );
    expect(find.byKey(ValueKey('work-archived-$next')), findsOneWidget);
    // Newest first across parts: part b's old row only after part a's.
    await tester.dragUntilVisible(
      find.byKey(ValueKey('work-archived-${b[0]['id']}')),
      find.byType(ListView),
      const Offset(0, -400),
    );
    expect(
      tester
          .getTopLeft(find.byKey(ValueKey('work-archived-${a[99]['id']}')))
          .dy,
      lessThan(
        tester
            .getTopLeft(find.byKey(ValueKey('work-archived-${b[0]['id']}')))
            .dy,
      ),
    );
    await endWork(tester);
  });
}
