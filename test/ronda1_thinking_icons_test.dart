// Ronda 1 of the owner's test of APK 14055 (capturas 01 and 02):
// - thinking has the brain, as every reasoning row in T3
//   (thread-work-log.tsx:1105, :1547), never the terminal nor the tree of
//   nodes;
// - T3's shimmer over the words while it works (work-shimmer-steps.ts),
//   none with reduced motion;
// - the thinking stays hidden by default: the finished thoughts of a turn
//   are one closed line, never a «Pensó» row per thought.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/chat_live_icon.dart';
import 'package:hermes_android/core/widgets/chat/live_motion.dart';
import 'package:hermes_android/core/widgets/chat/thought_panel.dart';
import 'package:hermes_android/core/widgets/chat/tool_steps_summary.dart'
    show StepsBarMemory;
import 'package:hermes_android/core/widgets/chat/turn_activity_pill.dart';
import 'package:hermes_android/core/widgets/chat/turn_step_cards.dart';
import 'package:hermes_android/core/widgets/chat/work_shimmer.dart';
import 'package:hermes_android/core/widgets/chat_event_cards.dart';
import 'package:hermes_android/core/widgets/chat_turn_activity.dart'
    show turnToolIconFor;
import 'package:hermes_android/l10n/app_localizations.dart';

final _start = DateTime(2026, 12, 2, 8, 50);

Widget _host(Widget child, {bool reduced = false}) => MaterialApp(
  builder: (context, body) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
    child: body!,
  ),
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: AppTheme.fromMode(AppThemeMode.dark),
  home: Scaffold(body: child),
);

Widget _running(ChatLiveGlyph glyph, String action, {bool reduced = false}) =>
    _host(
      reduced: reduced,
      TurnInlineActivity(
        label: 'Trabajando',
        spokenLabel: action,
        live: true,
        steps: 1,
        open: false,
        onTap: () {},
        glyph: glyph,
        startedAt: _start,
        clock: () => _start.add(const Duration(seconds: 13)),
      ),
    );

IconData? _actionIcon(WidgetTester tester) => tester
    .widget<Icon>(
      find
          .descendant(
            of: find.byKey(const ValueKey('live-turn-running')),
            matching: find.byType(Icon),
          )
          .first,
    )
    .icon;

TurnStepCardEntry _tool(String id) => TurnStepCardEntry(
  id: id,
  kind: TurnStepCardKind.tool,
  title: 'Ejecutó',
  detail: 'cd',
  toolName: 'terminal',
  semanticsLabel: id,
);

void main() {
  // Ronda 1 tramo 2 (el propietario: «copia T3 tal cual»): T3's icon per kind
  // (threadActivity.ts:568, :586, :601; Android names in
  // thread-work-log.tsx:393-428).
  test('a read is the eye, the web the globe, a subagent the hammer', () {
    expect(turnToolIconFor('read_file'), HIcons.visibility_outlined);
    expect(turnToolIconFor('web_search'), HIcons.public_rounded);
    expect(turnToolIconFor('browser_navigate'), HIcons.public_rounded);
    expect(turnToolIconFor('web_extract'), HIcons.public_rounded);
    // The symbol font has no «construction»: its hammer is «handyman».
    expect(turnToolIconFor('delegate_task'), HIcons.handyman_outlined);
    // What stays: commands, edits, searches in files, memory.
    expect(turnToolIconFor('terminal'), HIcons.terminal_rounded);
    expect(turnToolIconFor('patch'), HIcons.edit_outlined);
    expect(turnToolIconFor('search_files'), HIcons.search_rounded);
  });

  group('icons of the live turn (captura 01)', () {
    testWidgets('«Pensando…» under «Trabajando» has the brain', (tester) async {
      await tester.pumpWidget(_running(ChatLiveGlyph.reasoning, 'Pensando…'));
      expect(_actionIcon(tester), HIcons.psychology_outlined);
    });

    testWidgets('a command keeps the terminal', (tester) async {
      await tester.pumpWidget(_running(ChatLiveGlyph.toolCall, 'Ejecutando'));
      expect(_actionIcon(tester), HIcons.terminal_rounded);
    });

    testWidgets('«Pensó» has the still brain, not the tree of nodes', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(const LiveBrain(seconds: null, quiet: true)),
      );
      expect(find.byIcon(HIcons.psychology_outlined), findsOneWidget);
      expect(find.byIcon(HIcons.account_tree_outlined), findsNothing);
    });
  });

  group('T3\'s shimmer while it works', () {
    testWidgets('sweeps the word in 12 steps, then rests', (tester) async {
      await tester.pumpWidget(_running(ChatLiveGlyph.toolCall, 'Ejecutando'));
      final mask = find.byKey(const ValueKey('work-shimmer'));
      expect(mask, findsNWidgets(2), reason: 'the word and the action');
      expect(
        find.descendant(
          of: mask.first,
          matching: find.byKey(const ValueKey('chat-inline-activity-text')),
        ),
        findsOneWidget,
      );
      // A step every 1350 / 12 ms, never a frame each; the timer goes with
      // the widget.
      final step = WorkShimmerSpec.sweep ~/ WorkShimmerSpec.steps;
      await tester.pump(step);
      await tester.pump(step);
      expect(mask, findsNWidgets(2));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('with reduced motion there is no sweep', (tester) async {
      await tester.pumpWidget(
        _running(ChatLiveGlyph.toolCall, 'Ejecutando', reduced: true),
      );
      expect(find.byKey(const ValueKey('work-shimmer')), findsNothing);
      expect(
        find.byKey(const ValueKey('chat-inline-activity-text')),
        findsOneWidget,
      );
    });
  });

  // Ronda 1 tramo 2 (the owner: «copia T3 tal cual»): each thought its row,
  // brain and «Pensó N s», closed; a tap opens T3's panel, ml-7 py-1, its
  // own scroll up to max-h-96 and a fade at the foot while there is more
  // (thread-work-log.tsx:567-610, :1041-1316).
  group('the thinking as T3 (captura 02)', () {
    setUp(StepsBarMemory.reset);

    final long = List.filled(80, 'Pienso en la ruta del relay.').join(' ');
    TurnStepCardEntry thought(String id, String text) => TurnStepCardEntry(
      id: id,
      kind: TurnStepCardKind.thought,
      title: 'Pensó',
      semanticsLabel: 'Pensó',
      duration: const Duration(seconds: 5),
      opened: Text(text, key: ValueKey('thought-text-$id')),
    );

    Future<void> openLine(WidgetTester tester) async {
      await tester.pumpWidget(
        _host(
          SingleChildScrollView(
            child: TurnStepCards(
              entries: [thought('r1', long), _tool('t1'), thought('r2', 'B')],
            ),
          ),
          reduced: true,
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('turn-line-label')));
      await tester.pump();
    }

    // The 3 Text of tramo 1 were the fused line's thoughts, born open by
    // the StepsBarMemory key it shared with «Trabajó» (fixed in
    // 7cd21b5e, the line gone in tramo 2): none may show now.
    testWidgets('an opened «Trabajó» of a turn shows no thought\'s words', (
      tester,
    ) async {
      ChatTraceEvent reasoning(String id) => ChatTraceEvent(
        id: id,
        label: 'Razonamiento',
        status: 'completed',
        kind: ChatTraceEventKind.reasoning,
        preview: 'Pienso en $id',
        duration: const Duration(seconds: 5),
      );
      await tester.pumpWidget(
        _host(
          SingleChildScrollView(
            child: ThinkingTraceCard(
              active: false,
              stepCards: true,
              events: [
                reasoning('r1'),
                reasoning('r2'),
                ChatTraceEvent(
                  id: 't1',
                  label: 'terminal',
                  status: 'completed',
                  detail: 'cd',
                ),
                reasoning('r3'),
              ],
              headerBuilder: (_, summary, details) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [summary, details],
              ),
            ),
          ),
          reduced: true,
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('turn-line-label')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      for (final id in ['r1', 'r2', 'r3']) {
        expect(
          find.byKey(ValueKey('turn-inner-thought-$id')),
          findsOneWidget,
          reason: id,
        );
      }
      Finder words(String text) =>
          find.textContaining(text, findRichText: true);
      expect(words('Pienso en'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('turn-inner-thought-r2')));
      await tester.pump();
      // A Text and the RichText it builds: one or more widgets.
      expect(words('Pienso en r2'), findsWidgets);
      expect(words('Pienso en r1'), findsNothing);
    });

    testWidgets('one closed row per thought, none of its words', (
      tester,
    ) async {
      await openLine(tester);
      for (final id in ['r1', 'r2']) {
        final row = find.byKey(ValueKey('turn-inner-thought-$id'));
        expect(row, findsOneWidget, reason: id);
        expect(
          find.descendant(
            of: row,
            matching: find.byIcon(HIcons.psychology_outlined),
          ),
          findsOneWidget,
        );
        expect(find.byKey(ValueKey('turn-step-opened-$id')), findsNothing);
        expect(find.byKey(ValueKey('thought-text-$id')), findsNothing);
      }
      expect(find.text('Pensó 5 s'), findsNWidgets(2));
    });

    testWidgets('a tap opens T3\'s row panel: ml-7, max-h-60, no fade '
        '(vivo-1458, thread-work-log.tsx:1277-1316)', (tester) async {
      await openLine(tester);
      await tester.tap(find.byKey(const ValueKey('turn-inner-thought-r1')));
      await tester.pump();
      await tester.pump();
      final panel = find.byType(ThoughtPanel);
      expect(panel, findsOneWidget);
      expect(find.byKey(const ValueKey('thought-text-r1')), findsOneWidget);
      // Eighty sentences: the row's own scroll stops at max-h-60.
      final scroll = find.byKey(const ValueKey('thought-panel-scroll'));
      expect(tester.getSize(scroll).height, ThoughtPanelSpec.singleMaxHeight);
      final text = tester.getRect(
        find.byKey(const ValueKey('thought-text-r1')),
      );
      final row = tester.getRect(
        find.byKey(const ValueKey('turn-inner-thought-r1')),
      );
      expect(
        text.left - row.left,
        closeTo(TurnStepCards.contentInset + ThoughtPanelSpec.start, 0.5),
      );
      // A single row has no fade in T3; only the group of thoughts does.
      expect(find.byKey(const ValueKey('thought-panel-fade')), findsNothing);
      await tester.drag(scroll, const Offset(0, -20000));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });
}
