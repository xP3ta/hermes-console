// Table B of v30: an agent's chat inside a Hilo draws the owner's bubble,
// the answer and the margins as Hermes's own chat does (chat_screen.dart),
// while the agent's thread screen keeps its look (the default style).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_timeline.dart';
import 'package:hermes_android/core/console_agents/ui/agent_timeline_views.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_agent_chat.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_turn_view.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_turns.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/design/ambient_backdrop.dart'
    show HermesGlassLook;
import 'package:hermes_android/core/design/tokens.dart'
    show HermesRadius, HermesSpace;
import 'package:hermes_android/core/models/activity_snapshot.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/utils/responsive.dart';
import 'package:hermes_android/core/widgets/chat/chat_message_frame.dart';
import 'package:hermes_android/core/widgets/chat/reply_bubble.dart';
import 'package:hermes_android/core/widgets/chat/tool_output_cards.dart';
import 'package:hermes_android/core/widgets/chat/user_message_text.dart';
import 'package:hermes_android/core/widgets/workspace/chat_workspace_host.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_console_agents_server.dart';
import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';

const double _width = 400;

void _phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(_width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

const _long =
    'Revisa el módulo de pagos, corrige los tests que fallan y explícame '
    'qué cambiaste en cada fichero antes de abrir la PR.';

AgentUserItem _user(String text) => AgentUserItem(
  key: 'u',
  clientId: 'c-u',
  text: text,
  state: AgentSendState.sent,
);

late BuildContext _ctx;

Widget _host(Widget child) => workApp(
  Scaffold(
    body: Builder(
      builder: (context) {
        _ctx = context;
        return Align(alignment: Alignment.topLeft, child: child);
      },
    ),
  ),
);

Widget _turn(String asked) => _host(
  SizedBox(
    width: _width,
    child: WorkTurnView(
      turn: WorkTurn(session: 's', index: 0, asked: _user(asked))
        ..items.add(const AgentAssistantItem(key: 'a', text: 'Hecho.')),
      agent: null,
      agentLabel: 'Claude Code',
      connectionId: 'c1',
      now: DateTime(2026, 11, 30),
      expanded: false,
      onExpand: () {},
      alone: true,
    ),
  ),
);

/// A turn with a running command whose output the agent publishes; with
/// [alone] false, as the thread shows it (the agent's name on top).
Widget _working({bool alone = true}) {
  final now = DateTime(2026, 11, 30, 12);
  final turn = WorkTurn(session: 's', index: 0, asked: _user('Pasa los tests'))
    ..live = true
    ..items.add(
      AgentStepItem(
        key: 'run',
        at: 1795800160,
        step: ActivityStep(
          id: 'run',
          kind: ActivityStepKind.tool,
          label: 'terminal',
          detail: 'npm test',
          status: ActivityStepStatus.running,
          startedAt: now.subtract(const Duration(seconds: 3)),
        ),
      ),
    );
  return _host(
    SizedBox(
      width: _width,
      child: WorkTurnView(
        turn: turn,
        agent: null,
        agentLabel: 'Claude Code',
        connectionId: 'c1',
        now: now,
        expanded: false,
        onExpand: () {},
        alone: alone,
        outputOf: (key) => key == 'run' ? 'PASS a.test\nPASS b.test' : null,
      ),
    ),
  );
}

const _coder = 'cas_C0deAAAAAAAAAAAAAAAAAA';

/// The thread's server: its coder has one turn to show.
FakeWork _server() {
  final env = FakeWork();
  serve(env, [workingRow()]);
  env.client.answers['session.resume'] = (params) => {
    'session': {
      'id': params['session'],
      'agent': 'claude',
      'cwd': '/home/me/work/tienda',
      'state': 'idle',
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
    'running': false,
  };
  env.client.answers['session.detach'] = (_) => <String, dynamic>{};
  return env;
}

/// One agent's chat on a window [width] wide; returns its turn's width.
Future<double> _chatTurnWidth(WidgetTester tester, double width) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final env = _server();
  await tester.pumpWidget(const SizedBox());
  final feed = WorkFeed.acquire(env.connection, hub: env.hub);
  addTearDown(feed.release);
  await settle(tester);
  await tester.pumpWidget(
    workApp(
      WorkAgentChat(
        connection: env.connection,
        workId: runningWork,
        session: _coder,
        hub: env.hub,
      ),
    ),
  );
  await settle(tester);
  final turn = find.byType(WorkTurnView);
  expect(turn, findsOneWidget);
  expect(
    find.ancestor(of: turn, matching: find.byType(ChatReadingWidth)),
    findsOneWidget,
  );
  return tester.getSize(turn).width;
}

Finder get _userBubble => find
    .ancestor(
      of: find.byType(UserMessageText),
      matching: find.byType(Container),
    )
    .first;

BoxDecoration _decoration(WidgetTester tester) =>
    tester.widget<Container>(_userBubble).decoration! as BoxDecoration;

void main() {
  group('an agent chat in a Hilo looks like the chat', () {
    testWidgets('the owner bubble: neutral, radius 20, 16/11', (tester) async {
      _phone(tester);
      await tester.pumpWidget(_turn('Arregla el login'));
      final colors = Theme.of(_ctx).hermes;
      final decoration = _decoration(tester);
      expect(
        decoration.color,
        Color.alphaBlend(
          colors.textPrimary.withValues(alpha: 0.07),
          HermesGlassLook.bubbleFill(_ctx, colors.surfaceVariant),
        ),
      );
      expect(decoration.borderRadius, BorderRadius.circular(20));
      expect(decoration.border, isNull);
      expect(
        tester.widget<Container>(_userBubble).padding,
        const EdgeInsets.symmetric(horizontal: HermesSpace.x4, vertical: 11),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('the answer: the chat bubble fill at 0.5', (tester) async {
      _phone(tester);
      await tester.pumpWidget(_turn('Arregla el login'));
      final colors = Theme.of(_ctx).hermes;
      final bubble = tester.widget<ReplyBubble>(find.byType(ReplyBubble));
      expect(
        bubble.fill,
        HermesGlassLook.bubbleFill(
          _ctx,
          colors.surfaceVariant,
        ).withValues(alpha: 0.5),
      );
    });

    testWidgets('margins: owner 56/12, answer 12 from the start', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(_turn(_long));
      final user = tester.getRect(_userBubble);
      expect(user.right, _width - HermesSpace.x3);
      expect(user.left, 56);
      final reply = tester.getRect(find.byType(ReplyBubble));
      expect(reply.left, HermesSpace.x3);
      expect(reply.right, lessThanOrEqualTo(_width - HermesSpace.x4));
    });

    testWidgets('reading width: the chat\'s, alone on a wide window', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final wide = await _chatTurnWidth(tester, 1400);
      expect(wide, Responsive.chatReadingWidth);
      await endWork(tester);
    });

    testWidgets('reading width: all the room below an expanded window', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final narrow = await _chatTurnWidth(tester, _width);
      expect(narrow, _width - 2 * HermesSpace.x3);
      await endWork(tester);
    });

    testWidgets('the agent\'s name: the chat\'s header, face of 24', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(_working(alone: false));
      final header = tester.widget<ChatMessageHeader>(
        find.byType(ChatMessageHeader),
      );
      expect(header.name, 'Claude Code');
      expect(header.avatarSize, HermesSpace.x6);
      expect(header.avatar, isNotNull);
      expect(
        find.ancestor(
          of: find.byType(ChatMessageHeader),
          matching: find.byKey(const ValueKey('work-agent-s/u')),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('a command\'s output: the chat\'s terminal card', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(_working());
      expect(find.byType(TerminalOutputCard), findsOneWidget);
      expect(find.textContaining('PASS b.test'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    });
  });

  group('the default style keeps the agent thread look', () {
    testWidgets('owner bubble: accent 0.16, card radius', (tester) async {
      _phone(tester);
      await tester.pumpWidget(_host(AgentItemView(item: _user('Hola'))));
      final colors = Theme.of(_ctx).hermes;
      final decoration = _decoration(tester);
      expect(decoration.color, colors.accent.withValues(alpha: 0.16));
      expect(decoration.borderRadius, BorderRadius.circular(HermesRadius.card));
      expect(
        tester.widget<Container>(_userBubble).padding,
        const EdgeInsets.symmetric(
          horizontal: HermesSpace.rowH,
          vertical: HermesSpace.x2,
        ),
      );
    });

    testWidgets('answer: solid surfaceVariant', (tester) async {
      _phone(tester);
      await tester.pumpWidget(
        _host(const AgentAssistantBubble(text: 'Hecho.', live: false)),
      );
      final colors = Theme.of(_ctx).hermes;
      final bubble = tester.widget<ReplyBubble>(find.byType(ReplyBubble));
      expect(bubble.fill, colors.surfaceVariant);
    });

    testWidgets('an answer item keeps it too', (tester) async {
      _phone(tester);
      await tester.pumpWidget(
        _host(
          const AgentItemView(
            item: AgentAssistantItem(key: 'a', text: 'Hecho.'),
          ),
        ),
      );
      final colors = Theme.of(_ctx).hermes;
      final bubble = tester.widget<ReplyBubble>(find.byType(ReplyBubble));
      expect(bubble.fill, colors.surfaceVariant);
    });

    testWidgets('a step: no chat header, no terminal card', (tester) async {
      _phone(tester);
      await tester.pumpWidget(
        _host(
          AgentItemView(
            item: AgentStepItem(
              key: 'run',
              at: 1795800160,
              step: ActivityStep(
                id: 'run',
                kind: ActivityStepKind.tool,
                label: 'terminal',
                detail: 'npm test',
                status: ActivityStepStatus.done,
              ),
            ),
            agentLabel: 'Claude Code',
          ),
        ),
      );
      expect(find.byType(ChatMessageHeader), findsNothing);
      expect(find.byType(TerminalOutputCard), findsNothing);
    });
  });
}
