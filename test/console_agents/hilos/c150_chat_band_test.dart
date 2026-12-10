// Hermes' chat with its threads' band (c150): with only ended threads the
// one pill stays and opens «Agentes»; all of them removed, it goes. The
// band's permission sheet has the frame and the grip of the chat's sheets.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_chat_band.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_clock.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/design/tokens.dart' show HermesChrome;
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/chat_live_work.dart';
import 'package:hermes_android/core/widgets/pill_morph.dart'
    show PillMorphSurface;
import 'package:hermes_android/core/widgets/subagent_activity_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';
import 't_agents_scenario.dart';

final _pill = find.byKey(const ValueKey('work-pill'));
final _sheet = find.byKey(const ValueKey('work-agents-sheet'));

void _view(WidgetTester tester) {
  tester.view.physicalSize = const Size(600, 915);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// The band and the chat's own card (its one pill) over an input, as the
/// chat mounts them, sharing [live].
Future<FakeWork> _chat(
  WidgetTester tester,
  List<Map<String, dynamic>> works, {
  List<Map<String, dynamic>> needs = const [],
  required ChatLiveWork live,
}) async {
  final env = FakeWork();
  serve(env, works, needs: needs);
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
              liveWork: live,
            ),
            SubagentActivityCard(
              activities: const [],
              turnWorking: false,
              capsule: true,
              live: live,
            ),
            const SizedBox(height: 46),
          ],
        ),
      ),
    ),
  );
  await settle(tester);
  await settle(tester);
  return env;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugWorkNow = () => DateTime.fromMillisecondsSinceEpoch(1795800170 * 1000);
  });
  tearDown(() {
    debugWorkNow = DateTime.now;
    WorkFeed.clock = DateTime.now;
  });

  testWidgets('only ended threads: the band tells them, the one pill says '
      '«2 terminados» and opens «Agentes»', (tester) async {
    _view(tester);
    final live = ChatLiveWork();
    addTearDown(live.dispose);
    await _chat(tester, tEnded(), live: live);
    expect(live.threads.active, 0);
    expect(live.threads.ended, 2);
    expect(_pill.hitTestable(), findsOneWidget);
    expect(
      find.descendant(of: _pill, matching: find.text('2 terminados')),
      findsOneWidget,
    );
    await tester.tap(_pill);
    await settle(tester);
    expect(_sheet, findsOneWidget);
    await endWork(tester);
  });

  testWidgets('every ended thread removed from «Terminados»: no pill', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'work_agents_hidden_v1:c1': [
        '$tStopped:$tStoppedSession',
        '$tDone:$tDoneSession',
      ],
    });
    _view(tester);
    final live = ChatLiveWork();
    addTearDown(live.dispose);
    await _chat(tester, tEnded(), live: live);
    expect(live.threads.ended, 0);
    expect(live.threads.active, 0);
    expect(_pill, findsNothing);
    await endWork(tester);
  });

  testWidgets('the permission sheet: the chat\'s sheets\' frame and grip', (
    tester,
  ) async {
    _view(tester);
    final live = ChatLiveWork();
    addTearDown(live.dispose);
    await _chat(tester, [runningRow()], needs: [fileNeed()], live: live);
    await tester.tap(find.byKey(const ValueKey('work-permission-open')));
    await settle(tester);
    final sheet = find.byKey(const ValueKey('work-permission-sheet'));
    expect(sheet, findsOneWidget);
    final chrome = HermesChrome.of(Theme.of(tester.element(sheet)).hermes);
    final material = tester.widget<Material>(sheet);
    final shape = material.shape as RoundedRectangleBorder?;
    expect(shape, isNotNull, reason: 'framed like the chat\'s sheets');
    expect(
      shape!.borderRadius,
      BorderRadius.circular(PillMorphSurface.sheetRadius),
    );
    expect(material.color, chrome.opaque);
    expect(shape.side.color, chrome.line);
    final handle = find.descendant(
      of: sheet,
      matching: find.byKey(const ValueKey('work-permission-handle')),
    );
    expect(handle, findsOneWidget);
    expect(tester.getSize(handle), PillMorphSurface.handleSize);
    // The card sits inside the frame, under the grip.
    final card = find.descendant(of: sheet, matching: find.byType(Scrollable));
    expect(
      tester.getRect(handle).bottom,
      lessThanOrEqualTo(tester.getRect(card.first).top),
    );
    await endWork(tester);
  });
}
