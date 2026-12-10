// Owner's rule: with messages queued, the way to the queue ALWAYS exists
// (the one pill's «N en cola» is its only entry): when the person closed
// the agents' group, when a thread's permission takes the band, and when a
// thread failed. Its tap opens the queue, where a message is removed.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/models/desktop_control_center.dart';
import 'package:hermes_android/core/widgets/subagent_activity_card.dart';

import '../support/hilos_redesign_support.dart'
    show fileNeed, loadAppFonts, runningRow, serve, toSaveRow;
import 'p1_one_pill_support.dart';

Future<void> _openQueueAndRemove(WidgetTester tester, P1Chat fixture) async {
  final entry = find.byKey(const ValueKey('work-pill-queue-tap'));
  expect(entry, findsOneWidget, reason: 'the queue has no entry');
  await tester.tap(entry);
  await p1Settle(tester, 6);
  expect(find.byKey(const ValueKey('chat-queue-sheet')), findsOneWidget);
  final id = fixture.chat.queuedEntries.single.id;
  final delete = find.byKey(ValueKey('chat-queue-delete-$id'));
  await tester.ensureVisible(delete);
  await tester.pump();
  await tester.tap(delete);
  await p1Settle(tester, 4);
  expect(fixture.chat.queuedEntries, isEmpty);
}

void main() {
  setUpAll(loadAppFonts);
  tearDown(WorkFeed.disposeShared);

  testWidgets('the agents\' group closed by the person: the queue stays', (
    tester,
  ) async {
    p1Channels();
    // No process either: closing the group leaves nothing of its own.
    final fixture = await mountP1Chat(
      tester,
      hilos: false,
      processes: const AgentCenterSnapshot(snapshots: [], processes: []),
    );
    final card = tester
        .widgetList<SubagentActivityCard>(find.byType(SubagentActivityCard))
        .firstWhere((c) => c.live != null);
    card.onDismiss!();
    await p1Settle(tester);
    expect(fixture.chat.enqueue('Luego revisa los tests'), isTrue);
    await p1Settle(tester);
    await _openQueueAndRemove(tester, fixture);
    await unmountP1Chat(tester, fixture);
  });

  testWidgets('a thread asks a permission: the queue stays beside it', (
    tester,
  ) async {
    p1Channels();
    final fixture = await mountP1Chat(tester, needs: [fileNeed()]);
    expect(fixture.chat.enqueue('Luego revisa los tests'), isTrue);
    await p1Settle(tester);
    expect(
      find.byKey(const ValueKey('work-permission-need_apr_file')),
      findsOneWidget,
    );
    await _openQueueAndRemove(tester, fixture);
    await unmountP1Chat(tester, fixture);
  });

  // Owner, 30 nov: a failed thread says so in the thread itself (with
  // «Reintentar»), never as a strip over the chat's input.
  testWidgets('a thread failed: no strip over the input; the queue stays', (
    tester,
  ) async {
    p1Channels();
    final fixture = await mountP1Chat(tester);
    final env = fixture.env!;
    serve(env, [runningRow((w) => w['state'] = 'failed')]);
    await WorkFeed.peek(p1Connection(), hub: env.hub)!.refresh();
    expect(fixture.chat.enqueue('Luego revisa los tests'), isTrue);
    await p1Settle(tester);
    expect(
      find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith('work-failed-'),
      ),
      findsNothing,
    );
    await _openQueueAndRemove(tester, fixture);
    await unmountP1Chat(tester, fixture);
  });

  // A finished thread alone keeps the pill, «N terminados», to reopen it
  // in «Agentes» (v30) until it is removed from «Terminados». Its unsaved
  // changes show nothing: no «Guardar» strip in the chat (owner, 30 nov).
  testWidgets('a finished thread alone keeps «N terminados», no «Guardar»', (
    tester,
  ) async {
    p1Channels();
    final fixture = await mountP1Chat(
      tester,
      subagents: const [],
      processes: const AgentCenterSnapshot(snapshots: [], processes: []),
    );
    final env = fixture.env!;
    serve(env, [toSaveRow()]);
    await WorkFeed.peek(p1Connection(), hub: env.hub)!.refresh();
    await p1Settle(tester);
    final pill = find.byKey(const ValueKey('work-pill'));
    expect(pill, findsOneWidget);
    expect(
      find.descendant(of: pill, matching: find.textContaining('terminado')),
      findsOneWidget,
    );
    expect(find.text('Guardar'), findsNothing);
    expect(find.textContaining('sin guardar'), findsNothing);
    expect(find.byKey(const ValueKey('work-chat-band')), findsNothing);
    await unmountP1Chat(tester, fixture);
  });
}
