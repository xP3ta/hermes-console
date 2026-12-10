import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/floating.dart';
import 'package:hermes_android/core/models/agent_task_list.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/theme/hermes_tokens.dart';
import 'package:hermes_android/core/theme/live_turn_tokens.dart';
import 'package:hermes_android/core/widgets/chat/live_turn_window.dart';
import 'package:hermes_android/core/widgets/chat/turn_activity_pill.dart';
import 'package:hermes_android/core/widgets/chat/turn_receipt_pill.dart';
import 'package:hermes_android/core/widgets/chat/turn_step_cards.dart';
import 'package:hermes_android/core/widgets/chat_event_cards.dart';
import 'package:hermes_android/core/widgets/chat_turn_activity.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/core/design/hicons.dart';

// The live turn's look approved on 9 nov 2026 (mock turno3.html, with
// the reinforced connector): the «Trabajando» card, a window of at most four
// actions hanging from it, the reasoning fragment, the tasks card. Only the
// look is pinned here: nothing about what a step is or when a turn ends.

final _start = DateTime(2026, 11, 9);
final _now = _start.add(const Duration(seconds: 75));

const _names = ['terminal', 'read_file', 'skill_view', 'web_search'];

Widget _host(
  Widget child, {
  bool reduced = true,
  double scale = 1,
  double width = 380,
}) => MaterialApp(
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: AppTheme.fromMode(AppThemeMode.dark),
  builder: (context, body) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      disableAnimations: reduced,
      textScaler: TextScaler.linear(scale),
    ),
    child: body!,
  ),
  home: Scaffold(
    body: Align(
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: width,
        child: SingleChildScrollView(child: child),
      ),
    ),
  ),
);

/// [done] finished tools of alternating names (never two alike in a row, so
/// nothing folds) and, when [running], one more in hand.
List<ChatTraceEvent> _events(int done, {bool running = true}) => [
  for (var i = 0; i < done; i++)
    ChatTraceEvent(
      id: 't$i',
      label: _names[i % _names.length],
      status: 'completed',
      detail: 'objetivo $i',
      duration: const Duration(milliseconds: 1500),
    ),
  if (running)
    ChatTraceEvent(
      id: 't$done',
      label: _names[done % _names.length],
      status: 'running',
      detail: 'en curso',
      startedAt: _start.add(const Duration(seconds: 70)),
    ),
];

Widget _turn(List<ChatTraceEvent> events, {AgentTaskList? tasks}) =>
    LiveTurnScope(
      inlineActivity: true,
      status: LiveTurnStatus(
        active: true,
        startedAt: _start,
        headline: 'Pensando…',
        tasks: tasks,
      ),
      clock: () => _now,
      child: ThinkingTraceCard(
        active: true,
        stepCards: true,
        events: events,
        headerBuilder: (_, summary, details) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [summary, details],
        ),
      ),
    );

Finder _keyed(String prefix) => find.byWidgetPredicate(
  (widget) =>
      widget.key is ValueKey<String> &&
      (widget.key! as ValueKey<String>).value.startsWith(prefix),
);

AgentTaskList _plan(int done, int total, {bool current = true}) =>
    AgentTaskList(
      revision: 1,
      items: [
        for (var i = 0; i < total; i++)
          AgentTaskItem(
            id: '${i + 1}',
            content: 'Tarea ${i + 1}',
            status: i < done
                ? AgentTaskStatus.completed
                : i == done && current
                ? AgentTaskStatus.inProgress
                : AgentTaskStatus.pending,
          ),
      ],
    );

void main() {
  group('the window of actions', () {
    testWidgets('ten tools show at most four rows, never a fifth', (
      tester,
    ) async {
      await tester.pumpWidget(_host(_turn(_events(10))));
      await tester.pump(const Duration(seconds: 1));
      expect(
        _keyed('live-turn-row-'),
        findsNWidgets(HermesLiveTurn.windowRows),
      );
      // The newest four: t7 (done) .. t10 (in hand); t0..t6 are gone.
      expect(find.byKey(const ValueKey('live-turn-row-t10')), findsOneWidget);
      expect(find.byKey(const ValueKey('live-turn-row-t7')), findsOneWidget);
      expect(find.byKey(const ValueKey('live-turn-row-t6')), findsNothing);
    });

    testWidgets('the window does not grow as tools keep coming', (
      tester,
    ) async {
      await tester.pumpWidget(_host(_turn(_events(2))));
      for (var n = 3; n <= 14; n++) {
        await tester.pumpWidget(_host(_turn(_events(n))));
        await tester.pump(const Duration(seconds: 1));
        expect(
          _keyed('live-turn-row-').evaluate().length,
          lessThanOrEqualTo(HermesLiveTurn.windowRows),
          reason: 'with $n tools',
        );
      }
    });

    testWidgets('with animations on, the old row leaves and the new enters', (
      tester,
    ) async {
      await tester.pumpWidget(_host(_turn(_events(3)), reduced: false));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpWidget(_host(_turn(_events(4)), reduced: false));
      await tester.pump(const Duration(milliseconds: 100));
      // Mid-flight the leaving row may still be painted; once over, not.
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        _keyed('live-turn-row-'),
        findsNWidgets(HermesLiveTurn.windowRows),
      );
      expect(find.byKey(const ValueKey('live-turn-row-t0')), findsNothing);
      expect(find.byKey(const ValueKey('live-turn-row-t4')), findsOneWidget);
    });

    testWidgets('one elbow per row, and one corner (the last row)', (
      tester,
    ) async {
      await tester.pumpWidget(_host(_turn(_events(1))));
      await tester.pump(const Duration(seconds: 1));
      expect(_keyed('live-turn-elbow-'), findsNWidgets(2));
      await tester.pumpWidget(_host(_turn(_events(8))));
      await tester.pump(const Duration(seconds: 1));
      expect(_keyed('live-turn-elbow-'), findsNWidgets(4));
      final painters = tester
          .widgetList<CustomPaint>(_keyed('live-turn-elbow-'))
          .map((paint) => paint.painter.toString())
          .toList();
      expect(painters, hasLength(4));
    });

    testWidgets('a done row is a ring with its check inside, not a disc', (
      tester,
    ) async {
      await tester.pumpWidget(_host(_turn(_events(3))));
      await tester.pump(const Duration(seconds: 1));
      // three done rows with a ring-check, the one in hand with a spinner
      expect(find.byKey(const ValueKey('live-ring-check')), findsNWidgets(3));
      expect(find.byKey(const ValueKey('live-ring-spinner')), findsWidgets);
      expect(find.byIcon(HIcons.check_circle), findsNothing);
      expect(find.byIcon(HIcons.check_circle_rounded), findsNothing);
    });

    testWidgets('each row has the glyph of its kind of tool', (tester) async {
      await tester.pumpWidget(_host(_turn(_events(3))));
      await tester.pump(const Duration(seconds: 1));
      // terminal, read_file, skill_view done; web_search in hand.
      expect(
        find.byKey(const ValueKey('live-turn-glyph-terminal')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('live-turn-glyph-file')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('live-turn-glyph-skill')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('live-turn-glyph-other')),
        findsOneWidget,
      );
    });

    // Ronda 1 (the owner, captura 01): no pill nor outline in the live turn;
    // each action is the flat line the opened «Trabajó» list draws.
    testWidgets('rows are flat lines, as the opened list draws them', (
      tester,
    ) async {
      await tester.pumpWidget(_host(_turn(_events(3))));
      await tester.pump(const Duration(seconds: 1));
      final pills = find.descendant(
        of: find.byKey(const ValueKey('live-turn-window')),
        matching: find.byType(LiveTurnRowPill),
      );
      expect(pills, findsNWidgets(4));
      for (final pill in tester.widgetList<LiveTurnRowPill>(pills)) {
        expect(pill.plain, isTrue, reason: pill.row.id);
      }
      final outlined = find.descendant(
        of: find.byKey(const ValueKey('live-turn-window')),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is DecoratedBox &&
              widget.decoration is BoxDecoration &&
              (widget.decoration as BoxDecoration).border != null,
        ),
      );
      expect(outlined, findsNothing);
    });

    test('consecutive steps of one tool fold into one row «×N»', () {
      TurnStepCardEntry step(String id, {bool running = false}) =>
          TurnStepCardEntry(
            id: id,
            kind: TurnStepCardKind.tool,
            title: 'Ejecutó',
            detail: 'cmd $id',
            toolName: 'terminal',
            running: running,
            semanticsLabel: id,
          );
      final rows = liveTurnRows([
        for (var i = 0; i < 20; i++) step('c$i'),
        TurnStepCardEntry(
          id: 'f',
          kind: TurnStepCardKind.tool,
          title: 'Leyó',
          toolName: 'read_file',
          semanticsLabel: 'f',
        ),
      ]);
      expect(rows, hasLength(2));
      expect(rows.first.count, 20);
      expect(rows.first.name, 'Ejecutó ×20');
      expect(rows.first.detail, 'cmd c19');
      expect(rows.first.id, 'c0');
    });

    test('a skill file read is not counted into a run of skill loads', () {
      TurnStepCardEntry step(String id, String title, String detail) =>
          TurnStepCardEntry(
            id: id,
            kind: TurnStepCardKind.tool,
            title: title,
            detail: detail,
            toolName: 'skill_view',
            semanticsLabel: id,
          );
      final rows = liveTurnRows([
        step('a', 'Skill loaded', 'pdf'),
        step('b', 'Skill loaded', 'docx'),
        step('c', 'Read skill file', 'pdf → references/forms.md'),
        step('d', 'Read skill file', 'pdf → scripts/fill.py'),
        step('e', 'Skill loaded', 'xlsx'),
      ]);
      expect(
        [for (final row in rows) row.name],
        ['Skill loaded ×2', 'Read skill file ×2', 'Skill loaded'],
      );
    });

    test('a failed step is never folded into a run', () {
      TurnStepCardEntry step(String id, {bool failed = false}) =>
          TurnStepCardEntry(
            id: id,
            kind: TurnStepCardKind.tool,
            title: 'Ejecutó',
            toolName: 'terminal',
            failed: failed,
            semanticsLabel: id,
          );
      final rows = liveTurnRows([
        step('a'),
        step('b', failed: true),
        step('c'),
      ]);
      expect(rows, hasLength(3));
    });
  });

  group('the «Trabajando» card', () {
    // v34 (T3 real-08, threadExecution.ts:845-871): «Trabajando 1:15» in
    // one line over a 1 dp line; no card, ring nor tool count.
    testWidgets('says «Trabajando 1:15» in one line over a line, no card, '
        'ring nor count', (tester) async {
      await tester.pumpWidget(_host(_turn(_events(4))));
      await tester.pump(const Duration(seconds: 1));
      final text = find.byKey(const ValueKey('chat-inline-activity-text'));
      final clock = find.byKey(const ValueKey('chat-inline-activity-clock'));
      expect(tester.widget<Text>(text).data, 'Trabajando');
      expect(tester.widget<Text>(clock).data, '1:15');
      expect(
        find.byKey(const ValueKey('chat-inline-activity-count')),
        findsNothing,
      );
      final head = find.byKey(const ValueKey('live-turn-card'));
      expect(head, findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('chat-inline-activity')),
          matching: find.byType(LiveSpinnerRing),
        ),
        findsNothing,
      );
      final box = tester.widget<Container>(head).decoration! as BoxDecoration;
      expect(box.color, isNull, reason: 'no card fill');
      final colors = Theme.of(tester.element(head)).hermes;
      final border = box.border! as Border;
      expect(border.bottom.color, colors.divider);
      expect(border.top, BorderSide.none);
      final word = tester.getRect(text);
      final time = tester.getRect(clock);
      expect(time.left - word.right, lessThan(12), reason: 'one line');
      expect(time.center.dy, closeTo(word.center.dy, 1));
    });

    testWidgets('a tap opens the whole list and the window steps aside', (
      tester,
    ) async {
      await tester.pumpWidget(_host(_turn(_events(8))));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const ValueKey('live-turn-window')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('chat-inline-activity')));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const ValueKey('live-turn-window')), findsNothing);
      expect(find.byKey(const ValueKey('turn-step-cards')), findsOneWidget);
    });
  });

  group('the reasoning', () {
    test('is small and quiet: 12.5 sp, a notch under the 15 sp reply', () {
      expect(TurnType.reasoning, 12.5);
    });

    test('a thought that repeats the answer being written is not shown', () {
      const said = 'Lo miro antes de contestar: dónde está el código.';
      expect(LiveReasoningSnippet.repeatsAnswer(said, said), isTrue);
      expect(LiveReasoningSnippet.repeatsAnswer('$said ', said), isTrue);
      expect(LiveReasoningSnippet.repeatsAnswer(said, '$said Y más.'), isTrue);
      expect(LiveReasoningSnippet.repeatsAnswer('$said Y más.', said), isTrue);
      expect(LiveReasoningSnippet.repeatsAnswer(said, ''), isFalse);
      expect(LiveReasoningSnippet.repeatsAnswer('', said), isFalse);
      expect(LiveReasoningSnippet.repeatsAnswer('Otra idea', said), isFalse);
    });

    test('the fragment is the tail of the last line, without Markdown', () {
      expect(
        LiveReasoningSnippet.fragment('**Plan**\n\nRevisar la `rama` actual\n'),
        'Revisar la rama actual',
      );
      final long = 'palabra ' * 40;
      final fragment = LiveReasoningSnippet.fragment('x\n$long');
      expect(fragment.startsWith('…'), isTrue);
      expect(
        fragment.length,
        lessThanOrEqualTo(HermesLiveTurn.thoughtChars + 1),
      );
    });

    // Ronda 1 (the owner): the thinking stays hidden by default. Reescrito en
    // L9 (coordinador, punto 2: razonamiento plegado como T3): el fragmento
    // en cursiva sigue sin salir; la fila plegada de T3 enseña la primera
    // línea, en gris, y nada más.
    testWidgets('by default no fragment of the thought shows; only the T3 '
        'folded row says its first line', (tester) async {
      final events = [
        ChatTraceEvent(
          id: 'r',
          label: 'Razonamiento',
          status: 'running',
          kind: ChatTraceEventKind.reasoning,
          preview: 'Miro la configuración del relay aislado',
        ),
        ..._events(1),
      ];
      await tester.pumpWidget(_host(_turn(events)));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const ValueKey('live-turn-fragment')), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('turn-thought-t3')),
          matching: find.textContaining('Miro la configuración'),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Miro la configuración'), findsOneWidget);
    });
  });

  group('the tasks card', () {
    Future<void> pumpTasks(WidgetTester tester, AgentTaskList tasks) async {
      await tester.pumpWidget(_host(TurnTasksLive(tasks: tasks)));
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('shows the last done, the one in hand and the next two', (
      tester,
    ) async {
      await pumpTasks(tester, _plan(4, 9));
      expect(find.byKey(const ValueKey('turn-task-4')), findsOneWidget);
      expect(find.byKey(const ValueKey('turn-task-5')), findsOneWidget);
      expect(find.byKey(const ValueKey('turn-task-6')), findsOneWidget);
      expect(find.byKey(const ValueKey('turn-task-7')), findsOneWidget);
      expect(find.byKey(const ValueKey('turn-task-8')), findsNothing);
      expect(find.byKey(const ValueKey('turn-task-1')), findsNothing);
      expect(find.text('Tareas 4/9'), findsOneWidget);
      expect(find.text('3 anteriores completadas'), findsOneWidget);
    });

    testWidgets('«n anteriores completadas» opens the earlier ones', (
      tester,
    ) async {
      await pumpTasks(tester, _plan(4, 9));
      await tester.tap(find.byKey(const ValueKey('turn-tasks-done-toggle')));
      await tester.pump(const Duration(seconds: 1));
      for (final id in ['1', '2', '3', '4']) {
        expect(find.byKey(ValueKey('turn-task-$id')), findsOneWidget);
      }
    });

    testWidgets('advancing the plan moves the window', (tester) async {
      await pumpTasks(tester, _plan(4, 9));
      await pumpTasks(tester, _plan(5, 9));
      expect(find.byKey(const ValueKey('turn-task-5')), findsOneWidget);
      expect(find.byKey(const ValueKey('turn-task-6')), findsOneWidget);
      expect(find.byKey(const ValueKey('turn-task-8')), findsOneWidget);
      expect(find.byKey(const ValueKey('turn-task-4')), findsNothing);
      expect(find.text('4 anteriores completadas'), findsOneWidget);
    });

    testWidgets('nothing done yet: no fold line; all done: only the last', (
      tester,
    ) async {
      await pumpTasks(tester, _plan(0, 3));
      expect(
        find.byKey(const ValueKey('turn-tasks-done-toggle')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('turn-task-1')), findsOneWidget);
      await pumpTasks(tester, _plan(3, 3, current: false));
      expect(find.byKey(const ValueKey('turn-task-3')), findsOneWidget);
      expect(find.byKey(const ValueKey('turn-task-2')), findsNothing);
      expect(find.text('2 anteriores completadas'), findsOneWidget);
    });

    testWidgets('with reduced animations the change is immediate', (
      tester,
    ) async {
      await tester.pumpWidget(_host(TurnTasksLive(tasks: _plan(4, 9))));
      await tester.pumpWidget(_host(TurnTasksLive(tasks: _plan(5, 9))));
      await tester.pump();
      expect(find.byKey(const ValueKey('turn-task-4')), findsNothing);
      expect(find.byKey(const ValueKey('turn-task-8')), findsOneWidget);
    });
  });

  testWidgets('a settled turn keeps a compact capsule with a full tap target', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        TurnInlineActivity(
          label: 'Trabajó 59 s',
          live: false,
          steps: 8,
          open: false,
          onTap: () {},
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(find.byKey(const ValueKey('live-turn-window')), findsNothing);
    expect(find.byKey(const ValueKey('live-ring-check')), findsNothing);
    final line = find.byKey(const ValueKey('chat-inline-activity'));
    expect(line, findsOneWidget);
    expect(
      find.descendant(of: line, matching: find.byIcon(HIcons.done_rounded)),
      findsOneWidget,
    );
    final surface = find.byKey(const ValueKey('chat-inline-activity-surface'));
    // A quiet receipt row, like the memory one: no capsule drawn around it
    // (the owner, 22 nov: the bordered capsule read as too loud).
    expect(find.byType(HermesFloatingSurface), findsNothing);
    expect(tester.getSize(surface).height, TurnReceiptPill.height);
    expect(tester.getSize(line).height, TurnReceiptPill.height);
    expect(tester.getSize(surface).width, lessThan(380));
    final text = tester.widget<Text>(
      find.byKey(const ValueKey('chat-inline-activity-text')),
    );
    expect(text.style?.fontSize, HermesType.supportSize);
  });

  // One row while the whole summary fits beside the actions (it is 662 wide
  // in the test font); otherwise the actions go above it. The row used to be
  // decided by a fixed width, which squeezed the summary into two lines.
  for (final (width, scale) in [(900.0, 1.0), (360.0, 2.0)]) {
    testWidgets(
      'the footer keeps summary and history aligned at $width / $scale',
      (tester) async {
        tester.view
          ..physicalSize = Size(width, 840)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          _host(
            LiveTurnScope(
              inlineActivity: true,
              status: LiveTurnStatus.idle,
              clock: () => _now,
              child: ThinkingTraceCard(
                active: false,
                stepCards: true,
                events: _events(3, running: false),
                duration: const Duration(seconds: 59),
                headerBuilder: (_, summary, details) => TurnActivityFooter(
                  summary: summary,
                  details: details,
                  actions: List.generate(
                    3,
                    (_) => const SizedBox.square(dimension: HermesSpace.tap),
                  ),
                ),
              ),
            ),
            scale: scale,
            width: width,
          ),
        );
        final summary = find.byKey(const ValueKey('chat-inline-activity'));
        final surface = find.byKey(
          const ValueKey('chat-inline-activity-surface'),
        );
        final actions = find.byKey(const ValueKey('assistant-footer-actions'));
        await tester.tap(summary);
        await tester.pump();
        final rows = find.byKey(const ValueKey('turn-line-group'));
        expect(tester.getRect(rows).left, tester.getRect(surface).left);
        // The list starts right under the footer's head: under the summary
        // itself, or under the taller actions when they share its row (the
        // quiet summary is centred beside them).
        final head = width == 900
            ? tester.getRect(actions).bottom
            : tester.getRect(summary).bottom;
        expect(tester.getRect(rows).top, closeTo(head, 0.01));
        expect(
          tester.getRect(surface).center.dy,
          closeTo(tester.getRect(summary).center.dy, 0.01),
        );
        if (width == 900) {
          expect(
            tester.getRect(surface).center.dy,
            closeTo(tester.getRect(actions).center.dy, 0.01),
          );
        }
        expect(
          tester.getSize(rows).width,
          lessThanOrEqualTo(HermesLiveTurn.historyWidth),
        );
        if (width == 900) {
          expect(
            tester.getRect(surface).right,
            lessThan(tester.getRect(actions).left),
          );
        } else {
          expect(
            tester.getRect(actions).bottom,
            lessThanOrEqualTo(tester.getRect(summary).top),
          );
        }
        expect(tester.takeException(), isNull);
      },
    );
  }
}
