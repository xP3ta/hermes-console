// «Historial», the chat's panel (v30): the threads born from one chat and
// their helpers, by day (today, yesterday, a date), newest first, with a
// chip per agent and a search over the thread's title, the agent's name and
// the helper's. A tap on a row closes the panel and opens it (read-only,
// the coordinator's side): a thread with no session, a helper with its own.
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_history_panel.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';
import 't_agents_scenario.dart';

const _phone = Size(412, 915);
const _codexSession = 'cas_CodexAAAAAAAAAAAAAAAAA';
const _subSession = 'cas_SubAAAAAAAAAAAAAAAAAAA';
const _subId = 'toolu_01RevisorDePruebas0001';
const _subName = 'Revisor de pruebas';
const _otherChat = 'wrk_OtherChatAAAAAAAAAAAAA';

final _now = DateTime(2026, 11, 30, 12);
double _ts(DateTime at) => at.millisecondsSinceEpoch / 1000;

Map<String, dynamic> _ofChat(Map<String, dynamic> w, [String? chat]) =>
    w..['origin'] = {'kind': 'chat', 'session': chat ?? chatSession};

/// Today: one at work (Claude) and one with Codex and a helper of its own;
/// yesterday: one stopped; five days ago: one done; and one of another chat.
List<Map<String, dynamic>> _works() {
  final codex = tThread(
    tAsking,
    tAskingTitle,
    tAskingSession,
    'stopped',
    createdAt: _ts(_now.subtract(const Duration(hours: 3))),
  );
  final agent = (codex['agents'] as List).cast<Map<String, dynamic>>().first
    ..['agent'] = 'codex'
    ..['label'] = ''
    ..['session'] = _codexSession;
  codex['agents'] = [agent];
  codex['subagents'] = [
    {
      'subagent_id': _subId,
      'goal': 'Escribir las pruebas',
      'status': 'completed',
      'origin': 'requested',
      'agent': 'codex',
      'name': _subName,
      'child_session_id': _subSession,
      'root_session': _codexSession,
    },
  ];
  return [
    _ofChat(
      tThread(
        tWorking,
        tWorkingTitle,
        tWorkingSession,
        'working',
        createdAt: _ts(_now.subtract(const Duration(hours: 2))),
      ),
    ),
    _ofChat(codex),
    _ofChat(
      tThread(
        tStopped,
        tStoppedTitle,
        tStoppedSession,
        'stopped',
        createdAt: _ts(DateTime(2026, 11, 29, 18, 20)),
      ),
    ),
    _ofChat(
      tThread(
        tDone,
        tDoneTitle,
        tDoneSession,
        'done',
        createdAt: _ts(DateTime(2026, 11, 25, 10)),
      ),
    ),
    _ofChat(
      tThread(
        _otherChat,
        'Un hilo de otro chat',
        'cas_OtherAAAAAAAAAAAAAAAAA',
        'done',
        createdAt: _ts(_now.subtract(const Duration(hours: 1))),
      ),
      'otro-chat',
    ),
  ];
}

/// A thread of this chat with two agents: Claude and Codex.
Map<String, dynamic> _twoAgents() {
  final w = tThread(
    tWorking,
    tWorkingTitle,
    tWorkingSession,
    'working',
    createdAt: _ts(_now.subtract(const Duration(hours: 2))),
  );
  final claude = (w['agents'] as List).cast<Map<String, dynamic>>().first;
  final codex = Map<String, dynamic>.of(claude)
    ..['agent'] = 'codex'
    ..['label'] = ''
    ..['session'] = _codexSession;
  w['agents'] = [claude, codex];
  return _ofChat(w);
}

/// A thread with a helper, born from no chat.
Map<String, dynamic> _orphan() {
  final w = _twoAgents()..remove('origin');
  w['subagents'] = [
    {
      'subagent_id': _subId,
      'goal': 'Escribir las pruebas',
      'status': 'completed',
      'origin': 'requested',
      'agent': 'codex',
      'name': _subName,
      'child_session_id': _subSession,
      'root_session': _codexSession,
    },
  ];
  return w;
}

typedef _Opened = ({Work work, String? session});

final _panel = find.byKey(const ValueKey('work-history-panel'));
Finder _row(String id) => find.byKey(ValueKey('work-history-row-$id'));
Finder _day(String day) => find.byKey(ValueKey('work-history-day-$day'));

late Strings _s;

/// The panel open over a button, on [works] of [chat] (this chat's by
/// default), with the thread [current] open when given.
Future<List<_Opened>> _open(
  WidgetTester tester,
  List<Map<String, dynamic>> works, {
  String? chat = chatSession,
  String? current,
}) async {
  tester.view.physicalSize = _phone;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final env = FakeWork();
  serve(env, works);
  final opened = <_Opened>[];
  await tester.pumpWidget(workApp(const SizedBox()));
  final feed = WorkFeed.standalone(
    env.connection,
    hub: env.hub,
    notifyEvery: const Duration(milliseconds: 10),
  );
  addTearDown(feed.release);
  await feed.refresh();
  await settle(tester);
  await tester.pumpWidget(
    workApp(
      Scaffold(
        body: Builder(
          builder: (context) {
            _s = Strings.of(context);
            return Center(
              child: TextButton(
                key: const ValueKey('open-history'),
                onPressed: () => showWorkHistoryPanel(
                  context,
                  feed: feed,
                  chatSession: chat,
                  current: current == null ? null : feed.work(current),
                  onOpen: (work, {session}) =>
                      opened.add((work: work, session: session)),
                ),
                child: const Text('open'),
              ),
            );
          },
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const ValueKey('open-history')));
  await settle(tester);
  return opened;
}

void main() {
  testWidgets('by day, newest first, only this chat', (tester) async {
    await withClock(Clock.fixed(_now), () async {
      await _open(tester, _works());
      expect(_panel, findsOneWidget);
      expect(find.text(_s.hilHistory), findsOneWidget);
      expect(
        find.descendant(of: _day('2026-11-30'), matching: find.byType(Text)),
        findsWidgets,
      );
      expect(
        find.descendant(
          of: _day('2026-11-30'),
          matching: find.text(_s.hilHistToday),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _day('2026-11-29'),
          matching: find.text(_s.hilHistYesterday),
        ),
        findsOneWidget,
      );
      expect(_day('2026-11-25'), findsOneWidget);
      double y(Finder f) => tester.getTopLeft(f).dy;
      final order = [
        _day('2026-11-30'),
        _row(tWorking),
        _row(tAsking),
        _day('2026-11-29'),
        _row(tStopped),
        _day('2026-11-25'),
        _row(tDone),
      ];
      for (var i = 1; i < order.length; i++) {
        expect(y(order[i - 1]), lessThan(y(order[i])), reason: '$i');
      }
      expect(_row(_otherChat), findsNothing);
      // The helper hangs from its thread.
      expect(
        find.byKey(const ValueKey('work-history-sub-$_subId')),
        findsOneWidget,
      );
      await endWork(tester);
    });
  });

  testWidgets('a chip per agent keeps only its threads', (tester) async {
    await withClock(Clock.fixed(_now), () async {
      await _open(tester, _works());
      await tester.tap(find.byKey(const ValueKey('work-history-chip-codex')));
      await settle(tester);
      expect(_row(tAsking), findsOneWidget);
      expect(_row(tWorking), findsNothing);
      expect(_row(tStopped), findsNothing);
      expect(_row(tDone), findsNothing);
      expect(_day('2026-11-29'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('work-history-chip-')));
      await settle(tester);
      expect(_row(tWorking), findsOneWidget);
      expect(_row(tDone), findsOneWidget);
      await endWork(tester);
    });
  });

  testWidgets('search: title, agent and helper names', (tester) async {
    await withClock(Clock.fixed(_now), () async {
      await _open(tester, _works());
      final field = find.descendant(
        of: find.byKey(const ValueKey('work-history-search')),
        matching: find.byType(TextField),
      );
      await tester.enterText(field, 'readme');
      await settle(tester);
      expect(_row(tDone), findsOneWidget);
      expect(_row(tWorking), findsNothing);
      expect(_row(tAsking), findsNothing);

      await tester.enterText(field, 'revisor');
      await settle(tester);
      expect(_row(tAsking), findsOneWidget);
      expect(_row(tDone), findsNothing);

      await tester.enterText(field, 'codex');
      await settle(tester);
      expect(_row(tAsking), findsOneWidget);
      expect(_row(tWorking), findsNothing);

      await tester.enterText(field, 'zzzz nada');
      await settle(tester);
      expect(find.byKey(const ValueKey('work-history-empty')), findsOneWidget);
      expect(find.text(_s.hilHistNoMatch), findsOneWidget);
      await endWork(tester);
    });
  });

  testWidgets('a chat with no threads says so', (tester) async {
    await withClock(Clock.fixed(_now), () async {
      await _open(tester, [_works().last]);
      expect(_panel, findsOneWidget);
      expect(find.byKey(const ValueKey('work-history-empty')), findsOneWidget);
      expect(find.text(_s.hilHistEmpty), findsOneWidget);
      expect(_row(_otherChat), findsNothing);
      await endWork(tester);
    });
  });

  testWidgets('a thread opens with no session and closes the panel', (
    tester,
  ) async {
    await withClock(Clock.fixed(_now), () async {
      final opened = await _open(tester, _works());
      await tester.ensureVisible(_row(tStopped));
      await tester.tap(_row(tStopped));
      await settle(tester);
      expect(opened, hasLength(1));
      expect(opened.single.work.id, tStopped);
      expect(opened.single.session, isNull);
      expect(_panel, findsNothing);
      await endWork(tester);
    });
  });

  testWidgets('a helper opens with its own session', (tester) async {
    await withClock(Clock.fixed(_now), () async {
      final opened = await _open(tester, _works());
      final sub = find.byKey(const ValueKey('work-history-sub-$_subId'));
      await tester.ensureVisible(sub);
      await tester.tap(sub);
      await settle(tester);
      expect(opened, hasLength(1));
      expect(opened.single.work.id, tAsking);
      expect(opened.single.session, _subSession);
      expect(_panel, findsNothing);
      await endWork(tester);
    });
  });

  testWidgets('a thread with two agents: a row per agent, on its session', (
    tester,
  ) async {
    await withClock(Clock.fixed(_now), () async {
      final opened = await _open(tester, [_twoAgents()]);
      final claude = find.byKey(
        const ValueKey('work-history-agent-$tWorkingSession'),
      );
      final codex = find.byKey(
        const ValueKey('work-history-agent-$_codexSession'),
      );
      expect(claude, findsOneWidget);
      expect(codex, findsOneWidget);
      await tester.ensureVisible(codex);
      await tester.tap(codex);
      await settle(tester);
      expect(opened, hasLength(1));
      expect(opened.single.work.id, tWorking);
      expect(opened.single.session, _codexSession);
      expect(_panel, findsNothing);
      await endWork(tester);
    });
  });

  for (final (name, chat) in [
    ('no chat', null),
    ('a chat with no threads', 'otro-chat-vacio'),
  ]) {
    testWidgets('$name: the open thread, its agents and helpers', (
      tester,
    ) async {
      await withClock(Clock.fixed(_now), () async {
        final opened = await _open(
          tester,
          [_orphan()],
          chat: chat,
          current: tWorking,
        );
        expect(find.byKey(const ValueKey('work-history-empty')), findsNothing);
        expect(_row(tWorking), findsOneWidget);
        expect(
          find.byKey(const ValueKey('work-history-agent-$tWorkingSession')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('work-history-agent-$_codexSession')),
          findsOneWidget,
        );
        final sub = find.byKey(const ValueKey('work-history-sub-$_subId'));
        expect(sub, findsOneWidget);
        await tester.ensureVisible(sub);
        await tester.tap(sub);
        await settle(tester);
        expect(opened.single.work.id, tWorking);
        expect(opened.single.session, _subSession);
        await endWork(tester);
      });
    });
  }

  testWidgets('no chat and no open thread: says so', (tester) async {
    await withClock(Clock.fixed(_now), () async {
      await _open(tester, [_orphan()], chat: null);
      expect(_panel, findsOneWidget);
      expect(find.byKey(const ValueKey('work-history-empty')), findsOneWidget);
      expect(find.text(_s.hilHistEmpty), findsOneWidget);
      expect(_row(tWorking), findsNothing);
      await endWork(tester);
    });
  });
}
