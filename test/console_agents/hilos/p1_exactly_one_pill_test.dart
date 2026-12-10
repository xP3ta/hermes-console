// Owner's v30: Hermes' chat draws ONE work pill over its box, whatever is
// going on at once — its agents at work, a thread of the chat at work and
// a queued message: one ConsoleWorkPill, never the old chat chip, the
// queue chip or the threads' band pill beside it.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_pill.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/widgets/chat/console_work_pill.dart';

import '../support/hilos_redesign_support.dart' show loadAppFonts;
import 'p1_one_pill_support.dart';

void main() {
  setUpAll(loadAppFonts);
  tearDown(WorkFeed.disposeShared);

  testWidgets('agents + a thread + a queued message: exactly ONE pill', (
    tester,
  ) async {
    p1Channels();
    final fixture = await mountP1Chat(tester);
    expect(fixture.chat.enqueue('Luego revisa los tests'), isTrue);
    await p1Settle(tester);

    expect(find.byType(ConsoleWorkPill), findsOneWidget);
    expect(find.byType(WorkPill), findsNothing);
    for (final old in [
      'work-agents-pill',
      'chat-queue-chip',
      'delegates-capsule',
    ]) {
      expect(find.byKey(ValueKey(old)), findsNothing, reason: old);
    }
    // The one pill carries all three: its agents (the chat's and the
    // thread's) and the queue.
    expect(find.byKey(const ValueKey('work-pill-agents')), findsOneWidget);
    expect(find.byKey(const ValueKey('work-pill-queue')), findsOneWidget);
    expect(find.text('1 en cola'), findsOneWidget);
    await unmountP1Chat(tester, fixture);
  });
}
