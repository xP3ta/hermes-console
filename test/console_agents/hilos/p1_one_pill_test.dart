// Owner, 29 nov (fold-07-dos-pildoras.jpg): in the profile's chat two pills
// stacked over the input — the old capsule («1 proceso») and the threads'
// chip («1/13»). Now ONE pill, the flat work pill (owner's v30), counts
// everything alive (the threads' agents, Hermes' subagents and background
// processes) and its sheet shows them; the capsule is never drawn, nor
// the old chip, nor the band's pill in Hermes' chat.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/widgets/chat/delegated_work_pill.dart';
import 'package:hermes_android/core/models/desktop_control_center.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart'
    show DesktopSubagentSnapshot;
import 'package:hermes_android/core/widgets/subagent_activity_card.dart';

import '../support/hilos_redesign_support.dart'
    show fileNeed, loadAppFonts, runningRow, serve, workingRow;
import 'p1_one_pill_support.dart';

/// Every pill that could sit over the input: the one work pill, and the
/// old chip, band pill or capsule should any of them come back.
int _chips() => p1PillCount();

/// No capsule face: the capsule's place draws the one pill (its chip).
void _noCapsuleFace(WidgetTester tester) {
  expect(p1OldCapsule, findsNothing);
  for (final pill in tester.widgetList<DelegatedWorkPill>(
    find.byType(DelegatedWorkPill),
  )) {
    expect(pill.capsule, isFalse, reason: 'a capsule with its own face');
  }
}

/// What sits over the input now: the pill(s), a thread's permission, its
/// strip (a key, a sign-in, a limit) or its failure.
int _onScreen() =>
    _chips() +
    find
        .byWidgetPredicate((w) {
          final k = w.key;
          if (k is! ValueKey<String>) return false;
          final v = k.value;
          return v.startsWith('work-permission-need') ||
              (v.startsWith('work-need-') && !v.startsWith('work-need-open')) ||
              (v.startsWith('work-failed-') &&
                  !v.startsWith('work-failed-open'));
        })
        .evaluate()
        .length;

/// The chat's card with the one pill's shared state.
SubagentActivityCard _card(WidgetTester tester) => tester
    .widgetList<SubagentActivityCard>(find.byType(SubagentActivityCard))
    .firstWhere((c) => c.live != null);

/// Frame by frame (one 16 ms `pump` each): never two at once; with work
/// alive never none (or for at most [none] frames in a row: a hand-over
/// the other side hears a frame later); and the shared «shown» (what the
/// band hears) never differs from the drawn pill for more than the one
/// frame the other side needs to hear it, nor without a frame asked.
Future<void> _frames(
  WidgetTester tester,
  String step, {
  int n = 40,
  bool alive = true,
  int none = 0,
}) async {
  var stale = 0;
  var empty = 0;
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 16));
    final count = _onScreen();
    expect(count, lessThanOrEqualTo(1), reason: '$step, frame $i: two');
    empty = count == 0 ? empty + 1 : 0;
    if (alive) {
      expect(empty, lessThanOrEqualTo(none), reason: '$step, frame $i: none');
    }
    final drawn = find
        .byKey(const ValueKey('chat-work-chip'))
        .evaluate()
        .isNotEmpty;
    if (_card(tester).live!.state.shown == drawn) {
      stale = 0;
      continue;
    }
    stale++;
    expect(
      stale,
      1,
      reason: '$step, frame $i: «shown» stale for $stale frames',
    );
    expect(
      tester.binding.hasScheduledFrame,
      isTrue,
      reason: '$step, frame $i: «shown» stale and no frame asked',
    );
  }
}

Map<String, dynamic> _keyNeed() => {
  ...fileNeed(),
  'id': 'need_key',
  'kind': 'host_key',
  'approval': null,
};

void main() {
  setUpAll(loadAppFonts);
  tearDown(WorkFeed.disposeShared);

  testWidgets('1 process + subagents + a thread: exactly ONE pill, no '
      'capsule; its sheet lists the subagents and the processes', (
    tester,
  ) async {
    p1Channels();
    final fixture = await mountP1Chat(tester);
    _noCapsuleFace(tester);
    expect(p1WorkPills, findsOneWidget);
    expect(p1OldChip, findsNothing, reason: 'the old chip beside the pill');
    expect(_chips(), 1);
    // The one pill counts the thread and the chat's agents.
    expect(find.byKey(const ValueKey('work-pill-agents')), findsOneWidget);
    await tester.tap(p1WorkPills);
    await p1Settle(tester, 8);
    // The chat's own part of the sheet: its subagents and its processes.
    // Hoja v58 (tramo 13): «HILOS · N» and the threads' cards come first and
    // the list is lazy (half height), so the chat's part is built once the
    // list is scrolled to it, as the owner does.
    final chatLive = find.byKey(const ValueKey('work-agents-chat-live'));
    await tester.scrollUntilVisible(
      chatLive,
      120,
      scrollable: find
          .descendant(
            of: find.byKey(const ValueKey('work-agents-list')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await p1Settle(tester, 2);
    expect(chatLive, findsOneWidget);
    expect(
      find.descendant(
        of: chatLive,
        matching: find.byKey(const ValueKey('subagent-panel')),
      ),
      findsOneWidget,
    );
    await tester.tapAt(const Offset(200, 60));
    await p1Settle(tester, 4);
    await unmountP1Chat(tester, fixture);
  });

  testWidgets('a thread asks a permission while Hermes works: the '
      'permission takes the place, the chat\'s pill steps aside (never two)', (
    tester,
  ) async {
    p1Channels();
    final fixture = await mountP1Chat(tester, needs: [fileNeed()]);
    _noCapsuleFace(tester);
    expect(
      find.byKey(const ValueKey('work-permission-need_apr_file')),
      findsOneWidget,
    );
    expect(p1WorkPills, findsNothing, reason: 'a pill beside the permission');
    expect(_chips(), 0, reason: 'a pill beside the permission');
    // Answered (gone from the server): the pill takes its place again.
    serve(fixture.env!, [workingRow()]);
    await WorkFeed.peek(p1Connection(), hub: fixture.env!.hub)!.refresh();
    await p1Settle(tester);
    expect(
      find.byKey(const ValueKey('work-permission-need_apr_file')),
      findsNothing,
    );
    expect(_chips(), 1, reason: 'after the permission: one pill, not 0 or 2');
    await unmountP1Chat(tester, fixture);
  });

  testWidgets('the pill first, then a thread\'s permission comes and goes: '
      'one pill at every step (the pill comes back after it)', (tester) async {
    p1Channels();
    final fixture = await mountP1Chat(tester);
    final env = fixture.env!;
    final feed = WorkFeed.peek(p1Connection(), hub: env.hub)!;
    expect(_chips(), 1);
    serve(env, [workingRow()], needs: [fileNeed()]);
    await feed.refresh();
    await p1Settle(tester);
    final ask = find.byKey(const ValueKey('work-permission-need_apr_file'));
    expect(ask, findsOneWidget);
    expect(_chips(), 0, reason: 'a pill beside the permission');
    serve(env, [workingRow()]);
    await feed.refresh();
    await p1Settle(tester);
    expect(ask, findsNothing);
    expect(_chips(), 1, reason: 'after the permission: one pill, not 0 or 2');
    expect(p1WorkPills, findsOneWidget);
    await unmountP1Chat(tester, fixture);
  });

  testWidgets('no thread, only Hermes\' process and subagents: still ONE '
      'pill, the same one', (tester) async {
    p1Channels();
    final fixture = await mountP1Chat(tester, hilos: false);
    _noCapsuleFace(tester);
    expect(_chips(), 1);
    expect(p1WorkPills, findsOneWidget);
    // A tap opens the chat's own sheet, as the capsule did (its tabs, its
    // pause, its stops): «subagent-panel».
    await tester.tap(p1WorkPills);
    await p1Settle(tester, 8);
    expect(find.byKey(const ValueKey('subagent-panel')), findsOneWidget);
    await tester.tapAt(const Offset(200, 60));
    await p1Settle(tester, 4);
    await unmountP1Chat(tester, fixture);
  });

  testWidgets('frame by frame: a permission comes and is answered, from '
      'the pill and back — never two, never none', (tester) async {
    p1Channels();
    final fixture = await mountP1Chat(tester);
    final env = fixture.env!;
    final feed = WorkFeed.peek(p1Connection(), hub: env.hub)!;
    await _frames(tester, 'settled');
    serve(env, [workingRow()], needs: [fileNeed()]);
    await feed.refresh();
    await _frames(tester, 'permission comes');
    expect(p1WorkPills, findsNothing);
    serve(env, [workingRow()]);
    await feed.refresh();
    await _frames(tester, 'permission answered');
    expect(p1WorkPills, findsOneWidget);
    await unmountP1Chat(tester, fixture);
  });

  // Owner, 30 nov: a key or a failure is said in the thread, never as a
  // strip over the input: the one pill stays through both.
  testWidgets('frame by frame: a thread\'s key, then its failure, draw no '
      'strip — never two, never none', (tester) async {
    p1Channels();
    final fixture = await mountP1Chat(tester);
    final env = fixture.env!;
    final feed = WorkFeed.peek(p1Connection(), hub: env.hub)!;
    serve(env, [workingRow()], needs: [_keyNeed()]);
    await feed.refresh();
    await _frames(tester, 'key need comes');
    expect(find.byKey(const ValueKey('work-need-need_key')), findsNothing);
    expect(p1WorkPills, findsOneWidget);
    serve(env, [workingRow()]);
    await feed.refresh();
    await _frames(tester, 'key need goes');
    serve(env, [runningRow((w) => w['state'] = 'failed')]);
    await feed.refresh();
    await _frames(tester, 'thread fails');
    expect(
      find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith('work-failed-'),
      ),
      findsNothing,
    );
    serve(env, [workingRow()]);
    await feed.refresh();
    await _frames(tester, 'thread works again');
    expect(p1WorkPills, findsOneWidget);
    await unmountP1Chat(tester, fixture);
  });

  testWidgets('frame by frame: the chat\'s own approval hides the band and '
      'the pill — never two', (tester) async {
    p1Channels();
    final fixture = await mountP1Chat(tester);
    fixture.chat.pendingApproval = {
      'request_id': 'p1-own',
      'command': 'echo hola',
      'description': 'Approval',
      'choices': ['once', 'deny'],
    };
    await fixture.chat.refreshSubagentsForTesting();
    await _frames(tester, 'own approval', alive: false);
    fixture.chat.pendingApproval = null;
    await fixture.chat.refreshSubagentsForTesting();
    await _frames(tester, 'own approval answered', alive: false);
    await p1Settle(tester);
    expect(_chips(), 1);
    expect(p1WorkPills, findsOneWidget);
    await unmountP1Chat(tester, fixture);
  });

  testWidgets('frame by frame: the chat\'s own work ends (its hold runs '
      'out) while a thread works — the one pill stays, with the thread', (
    tester,
  ) async {
    p1Channels();
    // Reduced motion: no beating dot asks frames, so a «shown» left for a
    // frame nobody asks stays stale (zero pills) and is caught.
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final fixture = await mountP1Chat(
      tester,
      processes: const AgentCenterSnapshot(snapshots: [], processes: []),
    );
    expect(find.byKey(const ValueKey('chat-work-chip')), findsOneWidget);
    fixture.gateway.subagents = [
      for (final a in p1Subagents)
        DesktopSubagentSnapshot(
          subagentId: a.subagentId,
          status: 'completed',
          goal: a.goal,
          model: a.model,
        ),
    ];
    await fixture.chat.refreshSubagentsForTesting();
    await _frames(tester, 'work done');
    // The hold (3 s) ends inside the frames below, each one checked: no
    // band pill takes over in Hermes' chat, so not one frame of none.
    await tester.pump(const Duration(seconds: 2));
    await _frames(tester, 'hold over', n: 100);
    expect(find.byKey(const ValueKey('chat-work-chip')), findsOneWidget);
    expect(p1WorkPills, findsOneWidget);
    expect(p1OldChip, findsNothing, reason: 'the band\'s pill came back');
    expect(find.byKey(const ValueKey('work-pill-agents')), findsOneWidget);
    await unmountP1Chat(tester, fixture);
  });

  testWidgets('frame by frame: a thread works (the one pill shows it), then '
      'the chat delegates — the same pill counts both, never two', (
    tester,
  ) async {
    p1Channels();
    final fixture = await mountP1Chat(
      tester,
      subagents: const [],
      processes: const AgentCenterSnapshot(snapshots: [], processes: []),
    );
    await _frames(tester, 'a thread only');
    expect(find.byKey(const ValueKey('chat-work-chip')), findsOneWidget);
    expect(p1WorkPills, findsOneWidget);
    expect(p1OldChip, findsNothing, reason: 'the band\'s pill came back');
    fixture.gateway.subagents = p1Subagents;
    await fixture.chat.refreshSubagentsForTesting();
    await _frames(tester, 'the chat delegates');
    expect(find.byKey(const ValueKey('chat-work-chip')), findsOneWidget);
    expect(p1WorkPills, findsOneWidget);
    await unmountP1Chat(tester, fixture);
  });
}
