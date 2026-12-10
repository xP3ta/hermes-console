// Family F2 (T3 pill, mock v22, owner 29 nov): ONE short chip above the
// input — 28 dp drawn, 48 dp touched, centred, as wide as what it says and
// 3 dp above the input — «● 👥 activos/total» that opens «Agentes» in its
// place (never wider than the input), and nothing once they stopped (no
// «Guardar»: owner, 30 nov); a permission as a small pill with ✕ ✓ whose rules
// stay (✓ at once only for a change seen whole; ✕ only when offered; none
// in read-only), in the profile's chat and in a thread. And the fixes of the
// last review: a start lost on the network is tried again; read-only says
// «Sin empezar» without a loader; «Reintentar» sends once; «Agentes» follows
// a thread that starts while it is open.
import 'dart:io' show SocketException;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_client.dart'
    show
        ConsoleAgentsConnectionState,
        ConsoleAgentsGlobalEvent,
        ConsoleAgentsStatus;
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_agent_chat.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_chat_band.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_clock.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_pill.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_screen.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/widgets/chat/chat_live_work.dart';
import 'package:hermes_android/core/widgets/console_loader.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_console_agents_server.dart';
import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';
import 't_agents_scenario.dart';

const _phone = Size(412, 915);
final _input = find.byKey(const ValueKey('f2-input'));
final _pill = find.byKey(const ValueKey('work-agents-pill'));
final _face = find.byKey(const ValueKey('work-agents-pill-face'));
final _sheet = find.byKey(const ValueKey('work-agents-sheet'));

void _view(WidgetTester tester, [Size size = _phone]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// The band as the chat mounts it, right above an input.
Future<FakeWork> _band(
  WidgetTester tester,
  List<Map<String, dynamic>> works, {
  List<Map<String, dynamic>> needs = const [],
  bool readOnly = false,
  bool reduceMotion = false,
  ChatLiveWork? live,
}) async {
  final env = FakeWork(readOnly: readOnly);
  serve(env, works, needs: needs);
  final turns = ValueNotifier(0);
  addTearDown(turns.dispose);
  await tester.pumpWidget(
    workApp(
      Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(disableAnimations: reduceMotion),
          child: Scaffold(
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
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Container(key: const ValueKey('f2-input'), height: 46),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await settle(tester);
  return env;
}

Map<String, dynamic> _proposedRow() {
  final list = FakeConsoleAgentsServer.resultOf('work.list');
  return {
    ...(list['works'] as List).cast<Map<String, dynamic>>().firstWhere(
      (w) => w['id'] == proposedWork,
    ),
  };
}

Future<void> _thread(WidgetTester tester, FakeWork env, String workId) async {
  await tester.pumpWidget(
    workApp(
      WorkScreen(connection: env.connection, workId: workId, hub: env.hub),
    ),
  );
  await settle(tester);
}

/// A thread whose main agent waits on one card ([request]).
FakeWork _asking(Map<String, dynamic> request, {bool readOnly = false}) {
  final env = FakeWork(readOnly: readOnly);
  serve(env, [runningRow()]);
  env.client.answers['session.resume'] = (p) => {
    'session': {'id': p['session'], 'agent': 'claude', 'state': 'running'},
    'events': <Object>[],
    'more': false,
    'open_approvals': [request],
    'running': true,
  };
  return env;
}

const _command = {
  'request_id': 'acp-1',
  'title': 'Run this command?',
  'command': 'git rev-parse --git-common-dir',
  'choices': ['deny', 'once'],
  'cwd': '/home/me/work/tienda',
};

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugWorkNow = () => DateTime.fromMillisecondsSinceEpoch(1795800170 * 1000);
  });
  tearDown(() {
    debugWorkNow = DateTime.now;
    WorkFeed.clock = DateTime.now;
  });

  group('the one pill', () {
    testWidgets('one, 32 dp drawn in 48, centred, as wide as what it says, '
        '3 dp above the input', (tester) async {
      _view(tester);
      await _band(tester, tFour());
      expect(_pill, findsOneWidget);
      // No second pill: no «Guardar», no strip, no permission.
      expect(find.text('Guardar'), findsNothing);
      expect(find.byKey(const ValueKey('work-permission-open')), findsNothing);
      final face = tester.getRect(_face);
      final input = tester.getRect(_input);
      // T3's capsule (floating-working-control.tsx:348), 32 dp as in
      // 1.4.4 (ronda 1, el propietario; adc35d34).
      expect(face.height, 32);
      expect(tester.getSize(_pill).height, 48);
      expect(face.center.dx, closeTo(input.center.dx, 0.5));
      expect(input.top - face.bottom, closeTo(3, 0.01));
      // Its content's width, far from the input's.
      expect(face.width, lessThan(input.width / 2));
      expect(face.width, lessThanOrEqualTo(input.width));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await endWork(tester);
    });

    testWidgets('«activos/total», said to screen readers', (tester) async {
      _view(tester);
      final handle = tester.ensureSemantics();
      await _band(tester, tFour());
      expect(find.text('2/4'), findsOneWidget);
      expect(find.bySemanticsLabel('2 de 4 agentes activos'), findsOneWidget);
      handle.dispose();
      await endWork(tester);
    });

    testWidgets('a tap opens «Agentes» in its place, never wider than the '
        'input; its head is the chip opened', (tester) async {
      _view(tester);
      await _band(tester, tFour());
      final face = tester.getRect(_face);
      final input = tester.getRect(_input);
      await tester.tap(_pill);
      await settle(tester);
      final sheet = tester.getRect(_sheet);
      expect(sheet.bottom, closeTo(face.bottom, 0.5));
      expect(sheet.left, greaterThanOrEqualTo(input.left - 0.5));
      expect(sheet.right, lessThanOrEqualTo(input.right + 0.5));
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('work-agents-active')))
            .textSpan!
            .toPlainText(),
        'Trabajando  2 activos · 2 terminados',
      );
      await endWork(tester);
    });

    // v34 (T3 floating-working-control.tsx:270-276): no dot in the
    // capsule; with reduced motion the pill does not animate its size.
    testWidgets('no dot; with reduced motion the pill does not animate its '
        'size', (tester) async {
      _view(tester);
      await _band(tester, tFour(), reduceMotion: true);
      expect(find.byKey(const ValueKey('work-pill-dot')), findsNothing);
      final size = tester.widget<AnimatedSize>(
        find.descendant(
          of: find.byType(WorkPill),
          matching: find.byType(AnimatedSize),
        ),
      );
      expect(size.duration, Duration.zero);
      await endWork(tester);
    });

    // Owner, 30 nov: no «Guardar» in the chat; Hermes' agent decides and
    // saves. A stopped thread with changes leaves no pill at all.
    // v30: the pill stays while there are ended threads, to reopen them;
    // still no «Guardar» nor what waits to be saved.
    testWidgets('stopped with changes: only «N terminados», no «Guardar», '
        'no «Cambios sin guardar»', (tester) async {
      _view(tester);
      await _band(tester, tEnded());
      expect(find.byKey(const ValueKey('work-save-$tStopped')), findsNothing);
      expect(_pill, findsOneWidget);
      expect(find.text('2 terminados'), findsOneWidget);
      expect(find.text('+31 −6'), findsNothing);
      expect(find.text('Guardar'), findsNothing);
      expect(find.textContaining('sin guardar'), findsNothing);
      await endWork(tester);
    });

    testWidgets('read-only: no «Guardar»', (tester) async {
      _view(tester);
      await _band(tester, tEnded(), readOnly: true);
      expect(find.text('Guardar'), findsNothing);
      await endWork(tester);
    });

    testWidgets('a thread has the same pill above its input, and «Agentes» '
        'uses the thread\'s own sessions', (tester) async {
      _view(tester);
      final env = FakeWork();
      serve(env, [workingRow()]);
      await _thread(tester, env, runningWork);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('work-thread-pill')),
          matching: _pill,
        ),
        findsOneWidget,
      );
      expect(tester.getRect(_face).height, 32);
      // 14053: the team's agents (Claude active, the reviewer not started);
      // its helpers hang from Claude and add nothing.
      expect(find.text('1/2'), findsOneWidget);
      await tester.tap(_pill);
      await settle(tester);
      expect(_sheet, findsOneWidget);
      // Nothing leased: the screen's controller is borrowed.
      expect(WorkThreadLeases.open, 0);
      // One chat per agent: entered from «Agentes», its ⋯ is the thread's
      // menu (v30), never a second copy of the thread.
      await tester.tap(
        find.byKey(
          const ValueKey('work-agents-row-cas_C0deAAAAAAAAAAAAAAAAAA'),
        ),
      );
      await settle(tester);
      expect(find.byType(WorkAgentScreen), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('work-agent-thread')));
      await settle(tester);
      expect(find.byKey(const ValueKey('work-menu')), findsOneWidget);
      expect(find.byType(WorkScreen, skipOffstage: false), findsOneWidget);
      expect(find.byType(WorkAgentScreen, skipOffstage: false), findsOneWidget);
      await endWork(tester);
    });
  });

  group('the permission pill', () {
    testWidgets('small, centred, 3 dp above the input; a tap opens the card '
        'with its diff in its place', (tester) async {
      _view(tester, const Size(600, 915));
      await _band(tester, [runningRow()], needs: [fileNeed()]);
      final face = tester.getRect(
        find.byKey(const ValueKey('work-permission-face')),
      );
      final input = tester.getRect(_input);
      expect(face.height, 34);
      expect(face.width, lessThan(input.width));
      expect(face.center.dx, closeTo(input.center.dx, 0.5));
      expect(input.top - face.bottom, closeTo(3, 0.01));
      expect(_pill, findsNothing);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await tester.tap(find.byKey(const ValueKey('work-permission-open')));
      await settle(tester);
      final sheet = find.byKey(const ValueKey('work-permission-sheet'));
      expect(sheet, findsOneWidget);
      expect(tester.getRect(sheet).bottom, closeTo(face.bottom, 0.5));
      expect(tester.getRect(sheet).right, lessThanOrEqualTo(input.right + 0.5));
      expect(
        find.byKey(const ValueKey('agent-approval-files')),
        findsOneWidget,
      );
      await endWork(tester);
    });

    testWidgets('✕ only when the request offers it', (tester) async {
      _view(tester, const Size(600, 915));
      final need = fileNeed();
      (need['approval'] as Map<String, dynamic>)['choices'] = ['once'];
      await _band(tester, [runningRow()], needs: [need]);
      expect(find.byKey(const ValueKey('work-permission-deny')), findsNothing);
      expect(find.byKey(const ValueKey('work-permission-allow')), findsOne);
      await endWork(tester);
    });

    testWidgets('in a thread: a command\'s ✓ opens its card (nothing '
        'answered), ✕ denies', (tester) async {
      _view(tester);
      final env = _asking(_command);
      await _thread(tester, env, runningWork);
      expect(find.textContaining('pide permiso'), findsOneWidget);
      expect(find.byKey(const ValueKey('agent-approval-once')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('work-permission-allow')));
      await settle(tester);
      expect(env.client.sent('approval.respond'), isEmpty);
      expect(
        find.byKey(const ValueKey('work-permission-sheet')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('agent-approval-once')), findsOneWidget);
      await tester.tapAt(const Offset(20, 200));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('work-permission-deny')));
      await settle(tester);
      expect(env.client.sent('approval.respond').single['choice'], 'deny');
      await endWork(tester);
    });

    testWidgets('read-only: what it asks is said, neither ✕ nor ✓', (
      tester,
    ) async {
      _view(tester, const Size(600, 915));
      await _band(tester, [runningRow()], needs: [fileNeed()], readOnly: true);
      expect(find.textContaining('pide permiso'), findsOneWidget);
      expect(find.byKey(const ValueKey('work-permission-deny')), findsNothing);
      expect(find.byKey(const ValueKey('work-permission-allow')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('work-permission-open')));
      await settle(tester);
      expect(find.byKey(const ValueKey('agent-approval-once')), findsNothing);
      await endWork(tester);
    });
  });

  group('fixes of the last review', () {
    testWidgets('(a) a start lost on the network is tried again at the next '
        'good read, and forgotten when the feed hides', (tester) async {
      WorkFeed.clock = debugWorkNow;
      final env = FakeWork();
      serve(env, [_proposedRow()]);
      var fail = true;
      env.client.answers['work.confirm'] = (_) {
        if (fail) throw const SocketException('down');
        return {
          'work': {..._proposedRow(), 'state': 'running', 'rev': 999},
        };
      };
      await tester.pumpWidget(const SizedBox());
      final feed = WorkFeed.acquire(env.connection, hub: env.hub);
      addTearDown(feed.release);
      await settle(tester);
      expect(env.client.sent('work.confirm'), hasLength(1));
      expect(feed.startError(proposedWork), isA<SocketException>());
      // The next good read: it goes again.
      fail = false;
      env.client.fakeStatus.value = const ConsoleAgentsStatus(
        ConsoleAgentsConnectionState.ready,
        generation: 2,
      );
      await settle(tester);
      expect(env.client.sent('work.confirm'), hasLength(2));
      expect(feed.startError(proposedWork), isNull);

      // And when the feed hides (the server stops offering Hilos).
      serve(env, [
        {..._proposedRow(), 'id': 'wrk_Pr0p0salBBBBBBBBBBBBBB'},
      ]);
      fail = true;
      env.client.fakeStatus.value = const ConsoleAgentsStatus(
        ConsoleAgentsConnectionState.ready,
        generation: 3,
      );
      await settle(tester);
      expect(feed.startError('wrk_Pr0p0salBBBBBBBBBBBBBB'), isNotNull);
      env.client.said.remove('work');
      env.client.fakeStatus.value = const ConsoleAgentsStatus(
        ConsoleAgentsConnectionState.ready,
        generation: 4,
      );
      await settle(tester);
      expect(feed.startError('wrk_Pr0p0salBBBBBBBBBBBBBB'), isNull);
      await endWork(tester);
    });

    testWidgets('(b) read-only: «Sin empezar» without a loader', (
      tester,
    ) async {
      _view(tester);
      final env = FakeWork(readOnly: true);
      serve(env, [_proposedRow()]);
      await _thread(tester, env, proposedWork);
      expect(
        find.byKey(const ValueKey('work-starting-read-only')),
        findsOneWidget,
      );
      expect(find.textContaining('Sin empezar'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('work-starting')),
          matching: find.byType(ConsoleLoader),
        ),
        findsNothing,
      );
      expect(env.client.sent('work.confirm'), isEmpty);
      await endWork(tester);
    });

    testWidgets('(b) «Reintentar» shows the loader at once and sends once', (
      tester,
    ) async {
      _view(tester);
      WorkFeed.clock = debugWorkNow;
      final env = FakeWork();
      serve(env, [_proposedRow()]);
      var answer = 0;
      env.client.answers['work.confirm'] = (_) async {
        answer++;
        if (answer == 1) {
          throw const ConsoleAgentsRpcException(
            method: 'work.confirm',
            code: -32000,
            reason: ConsoleAgentsRpcReason.busy,
            message: '',
          );
        }
        // The second one stays on its way for a while.
        await Future<void>.delayed(const Duration(seconds: 2));
        return {
          'work': {..._proposedRow(), 'state': 'running', 'rev': 999},
        };
      };
      await _thread(tester, env, proposedWork);
      expect(env.client.sent('work.confirm'), hasLength(1));
      final retry = find.text('Reintentar');
      expect(retry, findsOneWidget);
      await tester.tap(retry);
      await tester.pump();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('work-starting')),
          matching: find.byType(ConsoleLoader),
        ),
        findsOneWidget,
      );
      // Started again by the feed only once, whatever the screen redraws.
      await tester.pump(const Duration(milliseconds: 300));
      expect(env.client.sent('work.confirm'), hasLength(2));
      await tester.pump(const Duration(seconds: 3));
      expect(env.client.sent('work.confirm'), hasLength(2));
      await endWork(tester);
    });

    testWidgets('(d) a thread that starts with «Agentes» open is followed: '
        'its agent can be stopped', (tester) async {
      _view(tester);
      // Old: the app does not start it; another device does.
      WorkFeed.clock = () => debugWorkNow().add(const Duration(hours: 13));
      final env = await _band(tester, [_proposedRow(), workingRow()]);
      await tester.tap(_pill);
      await settle(tester);
      expect(_sheet, findsOneWidget);
      expect(WorkThreadLeases.open, 1);
      const session = 'cas_Pr0p0salCodeAAAAAAAAA';
      final started = _proposedRow()
        ..['state'] = 'running'
        ..['rev'] = 999
        ..['agents'] = [
          {
            ...((_proposedRow()['agents'] as List).first
                as Map<String, dynamic>),
            'session': session,
            'state': 'running',
            'turn': 'running',
          },
        ];
      env.client.fakeEvents.add(
        ConsoleAgentsGlobalEvent('work.changed', {'work': started}),
      );
      await settle(tester);
      expect(WorkThreadLeases.open, 2);
      final stop = find.byKey(const ValueKey('work-agents-stop-$session'));
      expect(stop, findsOneWidget);
      await tester.tap(stop);
      await settle(tester);
      // Stopping does something: it asks first, or stops.
      expect(
        find.byType(Dialog).evaluate().isNotEmpty ||
            find.textContaining('Parar').evaluate().isNotEmpty ||
            env.client.sent('session.cancel').isNotEmpty ||
            env.client.sent('work.stop').isNotEmpty,
        isTrue,
      );
      await endWork(tester);
      expect(WorkThreadLeases.open, 0);
    });
  });

  testWidgets('the band goes away with a permission showing: the chat\'s '
      'chip is not left hidden (bandBusy and the threads reset)', (
    tester,
  ) async {
    _view(tester, const Size(600, 915));
    final live = ChatLiveWork();
    addTearDown(live.dispose);
    await _band(tester, [runningRow()], needs: [fileNeed()], live: live);
    expect(live.bandBusy, isTrue);
    expect(live.threads.total, greaterThan(0));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(live.bandBusy, isFalse, reason: 'the chip hidden for good');
    expect(live.threads, ChatThreadsCount.none);
    await endWork(tester);
  });
}
