// barra-1463 tramo 12 (the owner, with a capture of an agent's chat in a thread,
// Antigravity): the headers of threads, of a thread's agents and of agent
// threads are the chat's header of tramo 11: a capsule with back, a
// capsule with ⋯ (and the screen's actions), and the title in plain text,
// centred, one line, 15 sp; no title pill, no sprite. An agent's logo
// stays beside its name, in one line (the owner's correction). L2 (the owner,
// 04-dic): the title goes at the start, after the menu, not centred.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/agent_thread_header.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_agent_chat.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_widgets.dart'
    show AgentMark;
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/widgets/floating_chat_header.dart';
import 'package:hermes_android/core/widgets/mascot/mascot_sprite.dart';

import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';

void _view(WidgetTester tester, double width) {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = Size(width, 900)
    ..padding = const FakeViewPadding(top: 24)
    ..viewPadding = const FakeViewPadding(top: 24);
  addTearDown(tester.view.reset);
}

/// The title of the header [header]: plain text at the start (L2), one line,
/// 15 sp semibold, never on a capsule; no title pill, no face, no logo.
void _expectTitleHeader(
  WidgetTester tester,
  Finder header,
  double width, {
  String? text,
  bool logo = false,
}) {
  final title = find.descendant(
    of: header,
    matching: find.byKey(const ValueKey('chat-header-title')),
  );
  expect(title, findsOneWidget);
  final widget = tester.widget<Text>(title);
  if (text != null) expect(widget.data, text);
  expect(widget.maxLines, 1);
  expect(widget.overflow, TextOverflow.ellipsis);
  expect(widget.style!.fontSize, 15);
  final rect = tester.getRect(title);
  final logoFinder = find.descendant(
    of: header,
    matching: find.byKey(const ValueKey('chat-header-title-logo')),
  );
  // Tramo 12 (the owner, correction): an agent's logo stays, in one line with
  // the title, centred as one; a thread's own header has none.
  final Rect line;
  if (logo) {
    expect(logoFinder, findsOneWidget);
    expect(
      find.descendant(of: logoFinder, matching: find.byType(AgentMark)),
      findsOneWidget,
    );
    final logoRect = tester.getRect(logoFinder);
    expect(logoRect.height, FloatingChatHeader.titleLogoSize);
    expect(logoRect.right, lessThanOrEqualTo(rect.left), reason: 'logo first');
    expect(logoRect.center.dy, closeTo(rect.center.dy, 1));
    line = tester.getRect(
      find.descendant(
        of: header,
        matching: find.byKey(const ValueKey('chat-header-title-line')),
      ),
    );
  } else {
    expect(logoFinder, findsNothing);
    expect(
      find.descendant(of: header, matching: find.byType(AgentMark)),
      findsNothing,
      reason: 'no logo of its own',
    );
    line = rect;
  }
  // L2 (the owner, 04-dic, T3 on the Fold): at the start, after the menu's
  // capsule (or its margin, with no button there), not centred.
  final startCapsule = find.descendant(
    of: header,
    matching: find.byKey(const ValueKey('floating-header-capsule-start')),
  );
  final startEdge = startCapsule.evaluate().isEmpty
      ? FloatingChatHeader.capsuleMargin + FloatingChatHeader.titleGap
      : tester.getRect(startCapsule).right + FloatingChatHeader.titleGap;
  expect(line.left, closeTo(startEdge, 1));
  for (final end in ['start', 'end']) {
    final capsule = find.descendant(
      of: header,
      matching: find.byKey(ValueKey('floating-header-capsule-$end')),
    );
    if (capsule.evaluate().isEmpty) continue;
    expect(line.overlaps(tester.getRect(capsule)), isFalse, reason: end);
  }
  // Negatives: no title pill (no island at rest: it draws nothing), no
  // face slot, no Hermes sprite.
  for (final key in ['island', 'island-rest', 'floating-header-faces']) {
    expect(
      find.descendant(of: header, matching: find.byKey(ValueKey(key))),
      findsNothing,
      reason: key,
    );
  }
  expect(
    find.descendant(of: header, matching: find.byType(MascotSprite)),
    findsNothing,
    reason: 'no Hermes sprite',
  );
  expect(
    find.byKey(const ValueKey('floating-header-button-face')),
    findsNothing,
  );
}

/// [button] sits in the [end] capsule: its centre on the capsule's drawing.
/// Tramo 16: a button alone in its capsule is touched on 48×48 around the
/// 44 dp drawing, so it hangs beside the drawing in the tree, not under it.
void _expectInCapsule(WidgetTester tester, String end, String button) {
  final found = find.byKey(ValueKey(button));
  expect(found, findsOneWidget, reason: button);
  final capsule = tester.getRect(
    find.byKey(ValueKey('floating-header-capsule-$end')),
  );
  expect(capsule.height, 44, reason: 'el dibujo sigue a 44');
  expect(capsule.contains(tester.getCenter(found)), isTrue, reason: button);
}

void main() {
  for (final width in const [280.0, 340.0, 390.0]) {
    testWidgets('a thread at ${width.toInt()} dp: plain title at the start, '
        'back and ⋯ in capsules, no pill', (tester) async {
      _view(tester, width);
      final env = FakeWork();
      await tester.pumpWidget(
        workApp(
          Navigator(
            onGenerateRoute: (_) =>
                MaterialPageRoute<void>(builder: (_) => const SizedBox()),
            onGenerateInitialRoutes: (navigator, _) => [
              MaterialPageRoute<void>(builder: (_) => const SizedBox()),
              MaterialPageRoute<void>(
                builder: (_) => WorkScreen(
                  connection: env.connection,
                  workId: runningWork,
                  hub: env.hub,
                ),
              ),
            ],
          ),
        ),
      );
      await settle(tester);
      final header = find.byKey(const ValueKey('work-header'));
      _expectTitleHeader(tester, header, width);
      _expectInCapsule(tester, 'start', 'work-back');
      await endWork(tester);
    });

    testWidgets('an agent in a thread at ${width.toInt()} dp: its logo and '
        'name in one plain line at the start, no pill', (tester) async {
      _view(tester, width);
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
      final header = find.byKey(const ValueKey('work-agent-header'));
      _expectTitleHeader(tester, header, width, logo: true);
      _expectInCapsule(tester, 'end', 'work-agent-thread');
      await endWork(tester);
    });

    testWidgets('an agent thread at ${width.toInt()} dp: its actions in the '
        'right capsule, the title plain, at the start', (tester) async {
      _view(tester, width);
      await tester.pumpWidget(
        workApp(
          Navigator(
            onGenerateInitialRoutes: (navigator, _) => [
              MaterialPageRoute<void>(builder: (_) => const SizedBox()),
              MaterialPageRoute<void>(
                builder: (_) => Scaffold(
                  body: Column(
                    children: [
                      AgentThreadHeader(
                        key: const ValueKey('agent-thread-header'),
                        title: 'Antigravity',
                        subtitle: 'Antigravity · ~/app · Trabajando',
                        actions: [
                          FloatingHeaderButton(
                            key: const ValueKey('agent-commands-menu'),
                            tooltip: 'Comandos',
                            icon: HIcons.terminal_rounded,
                            onPressed: () {},
                          ),
                          FloatingHeaderButton(
                            tooltip: 'Renombrar',
                            icon: HIcons.edit_outlined,
                            onPressed: () {},
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      final header = find.byKey(const ValueKey('agent-thread-header'));
      _expectTitleHeader(tester, header, width, text: 'Antigravity');
      _expectInCapsule(tester, 'end', 'agent-commands-menu');
      _expectInCapsule(tester, 'start', 'agent-thread-back');
      // Negative: the title is plain text, not in a decorated pill.
      expect(
        find.descendant(
          of: header,
          matching: find.byWidgetPredicate(
            (w) =>
                w is Container &&
                w.decoration is ShapeDecoration &&
                (w.decoration! as ShapeDecoration).shape is StadiumBorder,
          ),
        ),
        findsNothing,
      );
    });
  }
}
