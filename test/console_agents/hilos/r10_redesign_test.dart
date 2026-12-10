// The approved Hilos design (28 nov, plan points 1–11; the T3 pill, v22):
// above the composer only a short «activos/total» chip that opens
// «Agentes» (no «Guardar» since 30 nov), or a small pill for a permission (✕/✓,
// what it asks behind a tap); never a proposal, which starts by itself,
// 29 nov; one
// quiet line (no card, family T) where the chat delegated; entering an
// agent's chat; the list «de un vistazo» whose threads
// open their chat; «Nuevo hilo» as a new chat with the main profile.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_timeline.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_agent_chat.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_agent_rows.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_bot_ask_tile.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_card_threads.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_plan_card.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_chat_band.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_clock.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_list_view.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_navigation.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_turn_view.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_turns.dart';
import 'package:hermes_android/core/console_agents/work_chat_anchors.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/design/ambient_backdrop.dart';
import 'package:hermes_android/core/models/activity_snapshot.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/widgets/chat/live_turn_window.dart';
import 'package:hermes_android/core/widgets/chat_turn_activity.dart'
    show turnToolIcon;
import 'package:hermes_android/core/widgets/chat/turn_activity_pill.dart';
import 'package:hermes_android/core/widgets/floating_chat_header.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_console_agents_server.dart';
import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';

const _pixel = Size(412, 915);

void _view(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// The band as the chat mounts it: over a spacer, above nothing else.
Future<FakeWork> _band(
  WidgetTester tester,
  List<Map<String, dynamic>> works, {
  List<Map<String, dynamic>> needs = const [],
  bool readOnly = false,
  ValueChanged<List<Work>>? onWorks,
}) async {
  final env = FakeWork(readOnly: readOnly);
  serve(env, works, needs: needs);
  final turns = ValueNotifier(0);
  addTearDown(turns.dispose);
  await tester.pumpWidget(
    workApp(
      Scaffold(
        body: RepaintBoundary(
          child: Column(
            children: [
              const Spacer(),
              WorkChatBand(
                connection: env.connection,
                hub: env.hub,
                sessions: const {chatSession},
                session: chatSession,
                profile: 'atlas',
                finishedTurns: turns,
                onWorks: onWorks,
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await settle(tester);
  return env;
}

void main() {
  setUpAll(() async {
    if (shotsWanted) await loadAppFonts();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugWorkNow = () => DateTime.fromMillisecondsSinceEpoch(1795800170 * 1000);
  });
  tearDown(() {
    debugWorkNow = DateTime.now;
    debugWorkAgentChatOpener = null;
    debugWorkBotChatOpener = null;
  });

  group('the pill above the composer', () {
    testWidgets('one line, «activos/total», tells the chat its threads', (
      tester,
    ) async {
      _view(tester, _pixel);
      List<Work>? told;
      await _band(tester, [workingRow()], onWorks: (w) => told = w);
      final pill = find.byKey(const ValueKey('work-agents-pill'));
      expect(pill, findsOneWidget);
      // T3 (v22) with 14053 (owner, 1 dec): «activos/total» of the team's
      // agents. Claude (its two helpers at work hang from it and add
      // nothing) active, of two (the reviewer not yet started counts only
      // in the total). Before: «3/5», the helpers counted as agents.
      expect(find.text('1/2'), findsOneWidget);
      expect(find.text('3/5'), findsNothing);
      // Drawn 44 dp (v34, T3), touched at 48 dp.
      expect(tester.getSize(pill).height, 48);
      expect(
        tester
            .getSize(find.byKey(const ValueKey('work-agents-pill-face')))
            .height,
        lessThanOrEqualTo(44),
      );
      expect(told?.map((w) => w.id), [runningWork]);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await endWork(tester);
    });

    testWidgets('opens «Agentes»: a card per agent, no helpers, a red stop', (
      tester,
    ) async {
      _view(tester, _pixel);
      final env = await _band(tester, [workingRow()]);
      await tester.tap(find.byKey(const ValueKey('work-agents-pill')));
      await settle(tester);
      expect(find.byKey(const ValueKey('work-agents-sheet')), findsOneWidget);
      // The team agent and its helpers.
      expect(
        find.byKey(
          const ValueKey('work-agents-row-cas_C0deAAAAAAAAAAAAAAAAAA'),
        ),
        findsOneWidget,
      );
      // One card per agent (owner, 1 dic): its helpers are in its chat.
      expect(
        find.byKey(
          const ValueKey('work-agents-row-toolu_01EscribirPruebas0002'),
        ),
        findsNothing,
      );
      // What it does, in WorkTexts' words (family T: never «Ahora: Leyendo
      // README.md», the tool's own detail).
      expect(find.text('Claude Code está leyendo README.md'), findsWidgets);
      // The sheet follows the agents' sessions only while it is open.
      expect(WorkThreadLeases.open, 1);
      expect(env.client.sent('session.resume'), isNotEmpty);
      final stop = find.byKey(
        const ValueKey('work-agents-stop-cas_C0deAAAAAAAAAAAAAAAAAA'),
      );
      expect(stop, findsOneWidget);
      await tester.tap(stop);
      await settle(tester);
      // Stopping asks first (the agent and all it asked for).
      expect(
        find.byType(Dialog).evaluate().isNotEmpty ||
            find.textContaining('Parar').evaluate().isNotEmpty,
        isTrue,
      );
      await endWork(tester);
      expect(WorkThreadLeases.open, 0);
    });

    // One rule for the agent not started yet (the reviewer here): it is
    // not active, so it is not among the active cards either; it waits
    // apart, after them. «1/2» stays: it is in the total.
    testWidgets('«N activos» is the number of active cards; the one not '
        'started waits apart, after them', (tester) async {
      _view(tester, _pixel);
      await _band(tester, [workingRow()]);
      expect(find.text('1/2'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('work-agents-pill')));
      await settle(tester);
      final head = tester
          .widget<Text>(find.byKey(const ValueKey('work-agents-active')))
          .textSpan!
          .toPlainText();
      expect(head, contains('1 activo'));
      Finder cards(String prefix) => find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith(prefix),
      );
      final active = cards('work-agents-active-');
      expect(active, findsNWidgets(1));
      const claude = ValueKey('work-agents-row-cas_C0deAAAAAAAAAAAAAAAAAA');
      const review = ValueKey('work-agents-row-cas_Rev1ewAAAAAAAAAAAAAAAA');
      expect(
        find.descendant(of: active, matching: find.byKey(claude)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: active, matching: find.byKey(review)),
        findsNothing,
      );
      final waiting = cards('work-agents-waiting-');
      expect(
        find.descendant(of: waiting, matching: find.byKey(review)),
        findsOneWidget,
      );
      expect(
        tester.getRect(waiting).top,
        greaterThan(tester.getRect(active).bottom),
      );
      await endWork(tester);
    });

    // An agent's row enters its chat; its helpers are not in the sheet.
    testWidgets('a row enters that agent\'s chat', (tester) async {
      _view(tester, _pixel);
      final entered = <(String, String?, String?)>[];
      debugWorkAgentChatOpener = (work, session, helper) =>
          entered.add((work, session, helper?.id));
      await _band(tester, [workingRow()]);
      await tester.tap(find.byKey(const ValueKey('work-agents-pill')));
      await settle(tester);
      expect(
        find.byKey(const ValueKey('work-agents-row-sa-0-1a2b3c4d')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(
          const ValueKey('work-agents-row-cas_C0deAAAAAAAAAAAAAAAAAA'),
        ),
      );
      await settle(tester);
      expect(entered, [(runningWork, 'cas_C0deAAAAAAAAAAAAAAAAAA', null)]);
      await endWork(tester);
    });
  });

  group('permission in the pill\'s place', () {
    testWidgets('a file change: ✓ answers at once, a tap shows its diff', (
      tester,
    ) async {
      // The permission is one line now (v8-2): with the test font (every
      // glyph a square) «Claude Code pide permiso» and «README.md» fit
      // whole side by side from 640 dp (it was 412 with two lines).
      _view(tester, const Size(640, 915));
      final env = await _band(tester, [runningRow()], needs: [fileNeed()]);
      expect(
        find.byKey(const ValueKey('work-permission-need_apr_file')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('work-agents-pill')), findsNothing);
      expect(find.textContaining('pide permiso'), findsOneWidget);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      // Tap = the card with its diff.
      await tester.tap(find.textContaining('pide permiso'));
      await settle(tester);
      expect(
        find.byKey(const ValueKey('work-permission-sheet')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('work-permission-card-need_apr_file')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('agent-approval-files')),
        findsOneWidget,
      );
      await tester.tapAt(const Offset(10, 10));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('work-permission-allow')));
      await settle(tester);
      final sent = env.client.sent('approval.respond').single;
      expect(sent['session'], 'cas_C0deAAAAAAAAAAAAAAAAAA');
      expect(sent['request_id'], 'apr_file');
      expect(sent['choice'], 'once');
      await endWork(tester);
    });

    testWidgets('a command: ✓ opens the card, whose rules still apply', (
      tester,
    ) async {
      _view(tester, _pixel);
      final needs =
          (FakeConsoleAgentsServer.resultOf('needs.list')['needs'] as List)
              .cast<Map<String, dynamic>>()
              .where((n) => n['work'] == runningWork)
              .toList();
      final env = await _band(tester, [runningRow()], needs: needs);
      expect(find.textContaining('1 de 4'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('work-permission-allow')));
      await settle(tester);
      expect(env.client.sent('approval.respond'), isEmpty);
      expect(
        find.byKey(const ValueKey('work-permission-sheet')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('agent-approval-once')), findsOneWidget);
      await endWork(tester);
    });

    for (final (name, title) in const [
      ('a tool to use', 'Allow Claude Code to use GitHub: create issue?'),
      ('files it does not name', 'Allow Claude Code to change files?'),
      ('a title the app does not know', 'Claude Code wants something'),
    ]) {
      testWidgets('$name: ✓ opens the card, nothing is answered', (
        tester,
      ) async {
        _view(tester, _pixel);
        final need = fileNeed();
        final approval = need['approval'] as Map<String, dynamic>
          ..['title'] = title
          ..remove('files')
          ..remove('files_total');
        need['approval'] = approval;
        final env = await _band(tester, [runningRow()], needs: [need]);
        await tester.tap(find.byKey(const ValueKey('work-permission-allow')));
        await settle(tester);
        expect(env.client.sent('approval.respond'), isEmpty);
        expect(
          find.byKey(const ValueKey('work-permission-sheet')),
          findsOneWidget,
        );
        await endWork(tester);
      });
    }

    testWidgets('360 dp, a name that does not fit: ✓ opens the card', (
      tester,
    ) async {
      _view(tester, const Size(360, 780));
      final need = fileNeed();
      final approval = need['approval'] as Map<String, dynamic>;
      const long =
          'lib/features/checkout/presentation/widgets/order_summary_panel.dart';
      approval['title'] = 'Allow Claude Code to change $long?';
      (approval['files'] as List).first['path'] = long;
      final env = await _band(tester, [runningRow()], needs: [need]);
      // One line (v8-2): who asks, and the file, never upper-cased.
      expect(find.text('Claude Code pide permiso'), findsOneWidget);
      expect(find.byKey(const ValueKey('work-strip-detail')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('work-permission-allow')));
      await settle(tester);
      expect(env.client.sent('approval.respond'), isEmpty);
      expect(
        find.byKey(const ValueKey('work-permission-sheet')),
        findsOneWidget,
      );
      await endWork(tester);
    });

    testWidgets('two files: the first and «+1»', (tester) async {
      _view(tester, _pixel);
      final need = fileNeed();
      final approval = need['approval'] as Map<String, dynamic>;
      (approval['files'] as List).add({
        'path': 'NOTAS.md',
        'kind': 'update',
        'diff': '+otra\n',
      });
      approval['files_total'] = 2;
      _view(tester, const Size(640, 915));
      final env = await _band(tester, [runningRow()], needs: [need]);
      expect(find.textContaining('README.md +1'), findsOneWidget);
      // One of two files shows: ✓ opens the card, nothing is answered
      // (review v2: every change is seen before it is allowed).
      await tester.tap(find.byKey(const ValueKey('work-permission-allow')));
      await settle(tester);
      expect(env.client.sent('approval.respond'), isEmpty);
      expect(
        find.byKey(const ValueKey('work-permission-sheet')),
        findsOneWidget,
      );
      await endWork(tester);
    });

    testWidgets('✕ denies; read-only offers neither', (tester) async {
      _view(tester, _pixel);
      final env = await _band(tester, [runningRow()], needs: [fileNeed()]);
      await tester.tap(find.byKey(const ValueKey('work-permission-deny')));
      await settle(tester);
      expect(env.client.sent('approval.respond').single['choice'], 'deny');
      await endWork(tester);
      await _band(tester, [runningRow()], needs: [fileNeed()], readOnly: true);
      expect(find.byKey(const ValueKey('work-permission-deny')), findsNothing);
      expect(find.byKey(const ValueKey('work-permission-allow')), findsNothing);
      await endWork(tester);
    });
  });

  group('proposal and «Guardar», compact', () {
    Map<String, dynamic> proposedRow() {
      final list = FakeConsoleAgentsServer.resultOf('work.list');
      return (list['works'] as List).cast<Map<String, dynamic>>().firstWhere(
        (w) => w['id'] == proposedWork,
      );
    }

    // Owner, 29 nov: «el botón Empezar, la tarjeta "xPeta propone un hilo ·
    // Espera tu confirmación" y el aviso NO deben aparecer NUNCA». The feed
    // starts the thread with the same `work.confirm` the button sent.
    Future<FakeWork> proposedBand(
      WidgetTester tester, {
      bool readOnly = false,
      Map<String, dynamic> extra = const {},
    }) async {
      final env = FakeWork(readOnly: readOnly);
      final row = {...proposedRow(), ...extra};
      serve(env, [row, workingRow()]);
      env.client.answers['work.confirm'] = (p) {
        // Plugin 1.2.0: `full` is refused for a bot's thread.
        if ((p['edits'] as Map?)?['permissions'] == 'full') {
          throw const ConsoleAgentsRpcException(
            method: 'work.confirm',
            code: -32000,
            reason: ConsoleAgentsRpcReason.botForbidden,
            message: "a bot's work cannot have full access",
          );
        }
        return {
          'work': {...row, 'state': 'running', 'rev': 999},
        };
      };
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
                  profileName: 'xPeta',
                  finishedTurns: turns,
                ),
              ],
            ),
          ),
        ),
      );
      await settle(tester);
      return env;
    }

    void noProposalCard() {
      expect(find.textContaining('propone un hilo'), findsNothing);
      expect(find.textContaining('Espera tu confirmación'), findsNothing);
      expect(find.text('Empezar'), findsNothing);
      expect(
        find.byKey(const ValueKey('work-proposal-$proposedWork')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('work-proposal-start-$proposedWork')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('work-proposal-sheet')), findsNothing);
    }

    testWidgets('a proposed thread is never a card: it starts by itself, '
        'once, with the permissions the server gave it', (tester) async {
      _view(tester, _pixel);
      WorkFeed.clock = () => debugWorkNow();
      addTearDown(() => WorkFeed.clock = DateTime.now);
      final env = await proposedBand(tester, extra: {'permissions': 'ask'});
      noProposalCard();
      final sent = env.client.sent('work.confirm');
      expect(sent, hasLength(1));
      expect(sent.single['work'], proposedWork);
      // A bot's thread: the server decides (1.2.1: «Todo» unless the owner
      // chose less for that bot; 1.2.0 refuses `full` from here).
      expect(sent.single['edits'], isNull);
      await endWork(tester);
    });

    testWidgets('«Todo» is started with confirm_full, without a dialog', (
      tester,
    ) async {
      _view(tester, _pixel);
      WorkFeed.clock = () => debugWorkNow();
      addTearDown(() => WorkFeed.clock = DateTime.now);
      final env = await proposedBand(tester, extra: {'permissions': 'full'});
      noProposalCard();
      expect(find.byType(AlertDialog), findsNothing);
      final sent = env.client.sent('work.confirm').single;
      expect((sent['edits'] as Map)['confirm_full'], isTrue);
      await endWork(tester);
    });

    testWidgets('read-only: no card and nothing started', (tester) async {
      _view(tester, _pixel);
      WorkFeed.clock = () => debugWorkNow();
      addTearDown(() => WorkFeed.clock = DateTime.now);
      final env = await proposedBand(tester, readOnly: true);
      noProposalCard();
      expect(env.client.sent('work.confirm'), isEmpty);
      await endWork(tester);
    });

    testWidgets('an old proposal is not set going by opening the app', (
      tester,
    ) async {
      _view(tester, _pixel);
      WorkFeed.clock = () => debugWorkNow().add(const Duration(hours: 13));
      addTearDown(() => WorkFeed.clock = DateTime.now);
      final env = await proposedBand(tester);
      noProposalCard();
      expect(env.client.sent('work.confirm'), isEmpty);
      await endWork(tester);
    });

    // Owner, 30 nov: no «Guardar» in the chat (it was «+n −m [Guardar]»
    // in the pill's place): a thread to save leaves the band empty.
    testWidgets('a thread to save: no green chip, no «Guardar»', (
      tester,
    ) async {
      _view(tester, _pixel);
      await _band(tester, [toSaveRow()]);
      expect(
        find.byKey(const ValueKey('work-save-$runningWork')),
        findsNothing,
      );
      expect(find.text('Guardar'), findsNothing);
      expect(find.textContaining('sin guardar'), findsNothing);
      // v30: only the ended thread's pill, to reopen it.
      expect(find.byKey(const ValueKey('work-agents-pill')), findsOneWidget);
      expect(find.textContaining(RegExp(r'^\d+ terminados?$')), findsOneWidget);
      await endWork(tester);
    });
  });

  group('the cards where the chat delegated', () {
    test('a thread hangs from the row of its work_create', () {
      final older = <String, dynamic>{'role': 'assistant', 'content': 'a'};
      final row = <String, dynamic>{
        'role': 'assistant',
        'content': 'Se lo encargo a Claude.',
        '_activity_trace': [
          {
            'kind': 'tool',
            'label': 'work_create',
            'status': 'done',
            'timestamp': 1795799995.0,
          },
        ],
      };
      final anchors = workChatAnchors(
        [row, older],
        [
          (id: runningWork, createdAt: 1795800000.0),
          (id: proposedWork, createdAt: 1795900000.0),
        ],
        traceKey: '_activity_trace',
      );
      expect(anchors.anchored[row], [runningWork]);
      expect(anchors.anchored[older], isNull);
      expect(anchors.loose, [proposedWork]);
    });

    // Family T (owner, 29 nov): where the chat delegated there is no card
    // any more (the old «one card per agent» test checked what the task
    // removes); one quiet line while they work, the detail in «Agentes».
    testWidgets('one quiet line while they work; no card', (tester) async {
      _view(tester, _pixel);
      final env = FakeWork();
      serve(env, [workingRow()]);
      await tester.pumpWidget(const SizedBox());
      final feed = WorkFeed.acquire(env.connection, hub: env.hub);
      addTearDown(feed.release);
      await settle(tester);
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: WorkChatAgentLine(
              connection: env.connection,
              hub: env.hub,
              workIds: const [runningWork],
            ),
          ),
        ),
      );
      await settle(tester);
      expect(find.byKey(const ValueKey('work-chat-line')), findsOneWidget);
      expect(find.textContaining('Trabajando'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('work-chat-card-cas_C0deAAAAAAAAAAAAAAAAAA')),
        findsNothing,
      );
      expect(find.text('Ahora: Leyendo README.md'), findsNothing);
      // It reads the feed only: no agent stream is opened for it.
      expect(env.client.sent('session.resume'), isEmpty);
      await endWork(tester);
    });
  });

  group('an agent\'s chat', () {
    testWidgets('full screen, its own box; a helper without it, read-only', (
      tester,
    ) async {
      _view(tester, _pixel);
      final env = FakeWork();
      // The helper Claude asked for takes no messages now.
      serve(env, [
        workingRow()..update('subagents', (subs) {
          for (final sub in (subs as List).cast<Map<String, dynamic>>()) {
            sub['accepting_steer'] = false;
          }
          return subs;
        }),
      ]);
      await tester.pumpWidget(const SizedBox());
      final feed = WorkFeed.acquire(env.connection, hub: env.hub);
      addTearDown(feed.release);
      await settle(tester);
      await tester.pumpWidget(
        workApp(
          WorkAgentChat(
            connection: env.connection,
            workId: runningWork,
            session: 'cas_C0deAAAAAAAAAAAAAAAAAA',
            hub: env.hub,
          ),
        ),
      );
      await settle(tester);
      expect(find.byType(WorkAgentScreen), findsOneWidget);
      expect(
        env.client.sent('session.resume').map((p) => p['session']),
        contains('cas_C0deAAAAAAAAAAAAAAAAAA'),
      );
      expect(find.byType(TextField), findsOneWidget);
      // 14053: its helpers hang from its turn in the transcript; no pill
      // lists them a second time (nor counts them) above its box.
      expect(find.byKey(const ValueKey('work-agents-pill')), findsNothing);
      // The helper with its own session takes no messages: no box.
      await tester.pumpWidget(
        workApp(
          WorkAgentChat(
            connection: env.connection,
            workId: runningWork,
            session: 'cas_He1perAAAAAAAAAAAAAAAA',
            hub: env.hub,
          ),
        ),
      );
      await settle(tester);
      expect(find.byType(WorkAgentScreen), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      await endWork(tester);
      expect(WorkThreadLeases.open, 0);
    });

    testWidgets('the chat\'s body: glass header and foot, reading zone', (
      tester,
    ) async {
      _view(tester, _pixel);
      final env = FakeWork();
      serve(env, [workingRow()]);
      await tester.pumpWidget(const SizedBox());
      final feed = WorkFeed.acquire(env.connection, hub: env.hub);
      addTearDown(feed.release);
      await settle(tester);
      await tester.pumpWidget(
        workApp(
          WorkAgentChat(
            connection: env.connection,
            workId: runningWork,
            session: 'cas_C0deAAAAAAAAAAAAAAAAAA',
            hub: env.hub,
          ),
        ),
      );
      await settle(tester);
      final header = tester.widget<FloatingChatHeader>(
        find.byKey(const ValueKey('work-agent-header')),
      );
      expect(header.glass, isTrue);
      expect(
        find.descendant(
          of: find.byType(WorkAgentScreen),
          matching: find.byType(HermesReadingZone),
        ),
        findsOneWidget,
      );
      expect(
        find.ancestor(
          of: find.byType(TextField),
          matching: find.byKey(const ValueKey('work-foot-glass')),
        ),
        findsOneWidget,
      );
      // The turns scroll under the floating header: the list starts at
      // the top of the screen and keeps the header's room as padding.
      final list = find.byKey(const ValueKey('work-timeline'));
      expect(tester.getTopLeft(list).dy, 0);
      final padding = tester.widget<ListView>(list).padding! as EdgeInsets;
      expect(
        padding.top,
        greaterThanOrEqualTo(FloatingChatHeader.insetFor(tester.element(list))),
      );
      await endWork(tester);
    });

    testWidgets('its live turn as T3 says it: «Trabajando» over a line and '
        '«Ejecutando npm test ⌄», no card nor spinner (v34, real-08)', (
      tester,
    ) async {
      _view(tester, _pixel);
      final turn = WorkTurn(session: 'cas_A', index: 0, live: true);
      final now = DateTime.fromMillisecondsSinceEpoch(1795800170 * 1000);
      turn.items.addAll([
        AgentStepItem(
          key: 's1',
          at: 1795800150,
          step: ActivityStep(
            id: 's1',
            kind: ActivityStepKind.tool,
            label: 'read_file',
            detail: 'README.md',
            status: ActivityStepStatus.done,
            startedAt: now.subtract(const Duration(seconds: 20)),
          ),
        ),
        AgentStepItem(
          key: 's2',
          at: 1795800160,
          step: ActivityStep(
            id: 's2',
            kind: ActivityStepKind.tool,
            label: 'terminal',
            detail: 'npm test',
            status: ActivityStepStatus.running,
            startedAt: now.subtract(const Duration(seconds: 10)),
          ),
        ),
      ]);
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: WorkTurnView(
              turn: turn,
              agent: null,
              agentLabel: 'Claude Code',
              connectionId: 'c1',
              now: now,
              expanded: false,
              onExpand: () {},
              alone: true,
            ),
          ),
        ),
      );
      await tester.pump();
      // threadExecution.ts:845-871: the step in hand in one line.
      expect(find.byType(TurnInlineActivity), findsNothing);
      expect(find.byType(LiveTurnWindow), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(LiveSpinnerRing), findsNothing);
      final head = find.byKey(const ValueKey('work-live-head'));
      expect(
        // With its start: «Trabajando 20 s», as T3's «Working for 25s».
        find.descendant(
          of: head,
          matching: find.textContaining(RegExp(r'^Trabajando \d')),
        ),
        findsOneWidget,
      );
      final running = find.byKey(const ValueKey('work-running-line'));
      expect(
        find.descendant(
          of: running,
          matching: find.text('Ejecutando npm test'),
        ),
        findsOneWidget,
      );
      expect(
        tester.getRect(head).bottom,
        lessThan(tester.getRect(running).top),
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    });
  });

  // Auditoría C3 (T3 thread-work-log): the fold of a turn lists its steps,
  // each with the icon of its kind.
  testWidgets('a turn\'s fold: each step with the icon of its kind', (
    tester,
  ) async {
    _view(tester, _pixel);
    final turn = WorkTurn(session: 'cas_A', index: 0, live: false);
    final now = DateTime.fromMillisecondsSinceEpoch(1795800170 * 1000);
    final steps = [
      ActivityStep(
        id: 's1',
        kind: ActivityStepKind.tool,
        label: 'read_file',
        detail: 'README.md',
        status: ActivityStepStatus.done,
        startedAt: now.subtract(const Duration(seconds: 20)),
      ),
      ActivityStep(
        id: 's2',
        kind: ActivityStepKind.tool,
        label: 'terminal',
        detail: 'npm test',
        status: ActivityStepStatus.done,
        startedAt: now.subtract(const Duration(seconds: 10)),
      ),
    ];
    turn.items.addAll([
      for (final (i, step) in steps.indexed)
        AgentStepItem(key: step.id, at: 1795800150.0 + i, step: step),
    ]);
    await tester.pumpWidget(
      workApp(
        Scaffold(
          body: WorkTurnView(
            turn: turn,
            agent: null,
            agentLabel: 'Claude Code',
            connectionId: 'c1',
            now: now,
            expanded: true,
            onExpand: () {},
            alone: true,
          ),
        ),
      ),
    );
    await tester.pump();
    // v61 (tramo 15): unfolded, the steps go in one block per kind; each
    // block opens its list.
    for (final kind in ['explore', 'run']) {
      await tester.tap(find.byKey(ValueKey('work-tool-block-cas_A-$kind')));
      await tester.pump();
    }
    for (final step in steps) {
      final icon = find.byKey(ValueKey('work-step-icon-${step.id}'));
      expect(icon, findsOneWidget, reason: step.label);
      expect(tester.widget<Icon>(icon).icon, turnToolIcon(step));
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });

  group('a thread outside its chat', () {
    List<Map<String, dynamic>> rows() {
      final list = FakeConsoleAgentsServer.resultOf('work.list');
      final proposed = (list['works'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((w) => w['id'] == proposedWork);
      final review = toSaveRow()..['id'] = 'wrk_Rev1ewThreadAAAAAAAAAAA';
      final done = toSaveRow()
        ..['id'] = 'wrk_D0neThreadAAAAAAAAAAAA'
        ..['title'] = 'Cambiar una palabra'
        ..['changes'] = {
          'files': 1,
          'additions': 1,
          'deletions': 1,
          'dirty': 0,
          'ahead': 0,
        };
      final mine = workingRow()
        ..['id'] = 'wrk_H4ndMadeAAAAAAAAAAAAAA'
        ..['title'] = 'Exportar pedidos a Excel'
        ..['origin'] = {'kind': 'none'}
        ..['created_by'] = {'kind': 'owner'};
      // What waits for the owner is a permission now: a proposal starts by
      // itself (29 nov) and is listed among the working ones.
      final asking = workingRow()
        ..['id'] = 'wrk_AskingAAAAAAAAAAAAAAAA'
        ..['title'] = 'Pide permiso'
        ..['attention'] = {'kind': 'approval'};
      return [proposed, asking, workingRow(), mine, review, done];
    }

    // There is no list of Hilos of its own (the threads live in their
    // chat), but each still falls in one of the four groups.
    test('every thread falls in one of four groups', () {
      final groups = {
        for (final row in rows())
          row['id'] as String: workGroupOf(Work.fromJson(row)!),
      };
      expect(groups, {
        proposedWork: WorkGroup.running,
        'wrk_AskingAAAAAAAAAAAAAAAA': WorkGroup.needsYou,
        runningWork: WorkGroup.running,
        'wrk_H4ndMadeAAAAAAAAAAAAAA': WorkGroup.running,
        'wrk_Rev1ewThreadAAAAAAAAAAA': WorkGroup.review,
        'wrk_D0neThreadAAAAAAAAAAAA': WorkGroup.done,
      });
    });

    // What opens a thread from outside its chat (Home, a bot's amber
    // number, a row in «Todo»): its chat when it was born from one, else
    // its page.
    testWidgets('a thread born from a chat opens that chat; others its page', (
      tester,
    ) async {
      _view(tester, _pixel);
      final opened = <(String, String?)>[];
      debugWorkBotChatOpener =
          (_, _, {required profile, session, prompt}) async =>
              opened.add((profile, session));
      final env = FakeWork();
      serve(env, rows());
      final feed = WorkFeed.acquire(env.connection, hub: env.hub);
      addTearDown(feed.release);
      await settle(tester);
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  for (final id in const [
                    runningWork,
                    'wrk_H4ndMadeAAAAAAAAAAAAAA',
                  ])
                    TextButton(
                      key: ValueKey('open-$id'),
                      onPressed: () => openWorkOrChat(
                        context,
                        env.connection,
                        feed.work(id)!,
                        hub: env.hub,
                      ),
                      child: Text(id),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open-$runningWork')));
      await settle(tester);
      expect(opened, [('atlas', chatSession)]);
      expect(find.byType(WorkScreen), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('open-wrk_H4ndMadeAAAAAAAAAAAAAA')),
      );
      await settle(tester);
      expect(find.byType(WorkScreen), findsOneWidget);
      expect(opened, hasLength(1));
      await endWork(tester);
    });
  });

  group('the proposal card (Fold: «no me deja empezar»)', () {
    Map<String, dynamic> proposed() {
      final list = FakeConsoleAgentsServer.resultOf('work.list');
      return (list['works'] as List).cast<Map<String, dynamic>>().firstWhere(
        (w) => w['id'] == proposedWork,
      );
    }

    final longBrief = List.filled(
      30,
      'OBJETIVO: estudiar cómo integrar en Console el efecto cristal.',
    ).join(' ');

    Future<FakeWork> card(
      WidgetTester tester,
      Size size, {
      String? folder,
      String brief = '',
    }) async {
      _view(tester, size);
      final row = proposed();
      if (folder != null) row['folder'] = folder;
      final env = FakeWork();
      serve(env, [row]);
      env.client.answers['work.get'] = (_) => {
        'work': {...row, 'brief': brief.isEmpty ? longBrief : brief},
        'sessions': <Object>[],
      };
      env.client.answers['work.confirm'] = (_) => {
        'work': {...row, 'state': 'running'},
      };
      await tester.pumpWidget(const SizedBox());
      final feed = WorkFeed.acquire(env.connection, hub: env.hub);
      addTearDown(feed.release);
      await settle(tester);
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: size.height * 0.85,
                    maxWidth: 560,
                  ),
                  child: RepaintBoundary(
                    child: WorkPlanCard(
                      connection: env.connection,
                      feed: feed,
                      work: feed.work(proposedWork)!,
                      hub: env.hub,
                      botName: 'xPeta',
                      fixedActions: true,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await settle(tester);
      return env;
    }

    for (final (name, size) in const [
      ('phone', Size(412, 915)),
      ('open Fold', Size(933, 704)),
    ]) {
      testWidgets('$name: «Leer y empezar» opens the brief, then starts', (
        tester,
      ) async {
        final env = await card(tester, size);
        final start = find.byKey(const ValueKey('work-plan-start'));
        // Never grey without a reason: it reads first.
        expect(find.text('Leer y empezar'), findsOneWidget);
        expect(tester.widget<FilledButton>(start).onPressed, isNotNull);
        expect(find.text('Creado por xPeta', findRichText: true), findsNothing);
        expect(find.textContaining('xPeta'), findsWidgets);
        // The buttons are in view without scrolling.
        expect(tester.getRect(start).bottom, lessThanOrEqualTo(size.height));
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await shoot(
          tester,
          find.byType(WorkPlanCard),
          'propuesta-${name.replaceAll(' ', '-')}-1',
        );
        await tester.tap(start);
        await settle(tester);
        expect(env.client.sent('work.confirm'), isEmpty);
        expect(find.text('Empezar'), findsOneWidget);
        await shoot(
          tester,
          find.byType(WorkPlanCard),
          'propuesta-${name.replaceAll(' ', '-')}-2',
        );
        await tester.tap(start);
        await settle(tester);
        expect(env.client.sent('work.confirm'), hasLength(1));
        expect(tester.takeException(), isNull);
        await endWork(tester);
      });
    }

    testWidgets('no folder: the reason beside a grey «Empezar»', (
      tester,
    ) async {
      await card(tester, const Size(412, 915), folder: '', brief: 'Corto.');
      expect(
        find.byKey(const ValueKey('work-plan-start-reason')),
        findsOneWidget,
      );
      expect(find.text('Elige una carpeta para empezar.'), findsOneWidget);
      await endWork(tester);
    });
  });

  group('the profile page asks nothing before a thread starts', () {
    testWidgets('no «Preguntar antes de empezar un hilo»; its permissions '
        'stay', (tester) async {
      _view(tester, _pixel);
      final env = FakeWork();
      serve(env, [workingRow()]);
      env.client.answers['bots.status'] = (_) => {
        'bots': [
          {
            ...(FakeConsoleAgentsServer.resultOf('bots.status')['bots'] as List)
                .cast<Map<String, dynamic>>()
                .first,
            'thread_permissions': 'full',
          },
        ],
      };
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: WorkAskBeforeStartTile(
              connection: env.connection,
              profile: 'atlas',
              hub: env.hub,
            ),
          ),
        ),
      );
      await settle(tester);
      expect(find.text('Preguntar antes de empezar un hilo'), findsNothing);
      expect(find.byKey(const ValueKey('work-ask-before-start')), findsNothing);
      expect(
        find.byKey(const ValueKey('work-thread-permissions')),
        findsOneWidget,
      );
      await endWork(tester);
    });
  });

  testWidgets('«Permisos de los hilos»: «Todo» is set without a warning, '
      'sent with confirm_full', (tester) async {
    _view(tester, _pixel);
    final env = FakeWork();
    serve(env, [workingRow()]);
    Map<String, dynamic> bot([Map<String, dynamic> extra = const {}]) => {
      ...(FakeConsoleAgentsServer.resultOf('bots.status')['bots'] as List)
          .cast<Map<String, dynamic>>()
          .first,
      'autonomy': 'auto',
      'autonomy_explicit': false,
      'thread_permissions': 'ask',
      ...extra,
    };
    env.client.answers['bots.status'] = (_) => {
      'bots': [bot()],
    };
    env.client.answers['bots.set'] = (params) => {
      'bot': bot({'thread_permissions': params['thread_permissions']}),
    };
    await tester.pumpWidget(
      workApp(
        Scaffold(
          body: WorkAskBeforeStartTile(
            connection: env.connection,
            profile: 'atlas',
            hub: env.hub,
          ),
        ),
      ),
    );
    await settle(tester);
    await tester.tap(
      find.byKey(const ValueKey('work-thread-permissions-full')),
    );
    await settle(tester);
    // Nothing asked (owner, 1.5.0): threads are born with everything.
    expect(
      find.text(lookupStrings(const Locale('es')).hilFullTitle),
      findsNothing,
    );
    final sent = env.client.sent('bots.set').single;
    expect(sent['thread_permissions'], 'full');
    expect(sent['confirm_full'], isTrue);
    await endWork(tester);
  });

  test('a replaced attempt is folded; the card counts the rest', () {
    final working = Work.fromJson(workingRow())!;
    final failed = Work.fromJson(
      workingRow()
        ..['id'] = 'wrk_F41ledAttemptAAAAAAAAAA'
        ..['state'] = 'failed'
        ..['created_at'] = 1795799000.0,
    )!;
    expect(workSuperseded([working, failed]), {failed.id});
    // Only a stopped or failed older attempt is replaced.
    final doneBefore = Work.fromJson(
      workingRow()
        ..['id'] = 'wrk_D0neAttemptAAAAAAAAAAAA'
        ..['state'] = 'done'
        ..['created_at'] = 1795799000.0,
    )!;
    expect(workSuperseded([working, doneBefore]), isEmpty);
    final s = lookupStrings(const Locale('es'));
    final card = workCardSummary([working, failed])!;
    expect(card.works, [working]);
    expect(card.state, WorkCardState.working);
    expect(workCardCount(s, card), '1 hilo · trabajando');
  });

  test('a thread without its chat is not one', () {
    expect(
      workHasChat(
        const Work(
          id: 'w',
          title: '',
          state: WorkState.running,
          origin: WorkOrigin(kind: 'issue'),
        ),
      ),
      isFalse,
    );
    expect(workGroupOf(Work.fromJson(toSaveRow())!), WorkGroup.review);
    expect(
      SavedConnection(id: 'x', label: '', host: 'h', port: 1, apiKey: '').id,
      'x',
    );
  });
}
