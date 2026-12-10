import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/semantics.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/widgets/hermes_stop_circle.dart';
import 'package:hermes_android/core/models/activity_snapshot.dart';
import 'package:hermes_android/core/models/session_activity.dart';
import 'package:hermes_android/core/models/subagent_activity.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/goal_glyph.dart';
import 'package:hermes_android/core/widgets/running_work.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';

import 'support/design_shots.dart' show loadDesignFonts;
import 'package:hermes_android/core/design/hicons.dart';

// «En marcha»: what a conversation still has alive outside its turn
// (background processes, subagents, loops, the goal), as ONE widget that
// knows nothing of where it is shown.

final DateTime _t0 = DateTime(2026, 10, 12, 9);

final SubagentActivityScope _scope = SubagentActivityScope(
  connectionId: 'c',
  parentSessionId: 'p',
  runtimeSessionId: 'r',
  turnEpoch: 1,
);

SubagentActivity _sub(
  String id, {
  SubagentActivityPhase phase = SubagentActivityPhase.running,
  String goal = 'Revisar las copias del servidor',
  String? tool,
  String? toolArguments,
}) => SubagentActivity(
  key: SubagentActivityKey(
    scope: _scope,
    identityKind: SubagentIdentityKind.subagent,
    stableId: id,
  ),
  source: SubagentActivitySource.native,
  phase: phase,
  subagentId: id,
  details: SubagentActivityDetails(
    goalPreview: goal,
    activeToolName: tool,
    activeToolPreview: toolArguments,
  ),
);

SessionActivityProcess _process(
  String id, {
  String command = 'flutter test --coverage',
  List<String> watch = const [],
}) => SessionActivityProcess(
  id: id,
  command: command,
  notifyOnComplete: true,
  startedAt: _t0,
  watchPatterns: watch,
);

final _loop = SessionActivitySchedule(
  kind: SessionActivityScheduleKind.loop,
  status: 'active',
  interval: const Duration(minutes: 15),
  lastRunAt: _t0.subtract(const Duration(minutes: 5)),
  nextDueAt: _t0.add(const Duration(minutes: 10)),
  runCount: 3,
);

const _goal = SessionActivityGoal(
  title: 'Dejar la versión lista para publicar',
  status: 'active',
);

ActivitySnapshot _everything() => ActivitySnapshot(
  subagents: [_sub('a')],
  processes: [_process('p1')],
  schedules: [_loop],
  goal: _goal,
);

Future<ValueNotifier<ActivitySnapshot>> _pump(
  WidgetTester tester,
  ActivitySnapshot snapshot, {
  RunningWorkActions actions = RunningWorkActions.none,
  Size size = const Size(390, 844),
  double textScale = 1,
  ThemeData? theme,
  bool title = true,
  bool showSubagents = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final notifier = ValueNotifier(snapshot);
  addTearDown(notifier.dispose);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('es'),
      localizationsDelegates: const [
        Strings.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: Strings.supportedLocales,
      theme: theme ?? AppTheme.hermesRedDark,
      builder: (context, home) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: home!,
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          child: RunningWork(
            snapshot: notifier,
            actions: actions,
            title: title,
            showSubagents: showSubagents,
            clock: () => _t0.add(const Duration(seconds: 75)),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return notifier;
}

Finder _key(String name) => find.byKey(ValueKey(name));

Finder _in(String row, String text) => find.descendant(
  of: _key(row),
  matching: find.textContaining(text, findRichText: true),
);

Iterable<RenderParagraph> _paragraphs(WidgetTester tester) => find
    .descendant(of: find.byType(RunningWork), matching: find.byType(RichText))
    .evaluate()
    .map((element) => element.renderObject! as RenderParagraph);

void main() {
  testWidgets('unconfirmed count keeps its total without claiming live work', (
    tester,
  ) async {
    await _pump(
      tester,
      const ActivitySnapshot(subagentGenericCount: 2, subagentsStale: true),
    );
    expect(find.text('Sin confirmar'), findsOneWidget);
    expect(find.text(StringsEs().liveSubagentsWorking(2)), findsNothing);
    expect(_key('running-subagents-count'), findsOneWidget);
  });

  testWidgets('without subagent rows: the group lists them, this card keeps '
      'what is not a subagent', (tester) async {
    // While the chat shows the subagents in their group, repeating each one
    // here (task and «Ver») is the duplicate; processes, loops and the goal
    // stay.
    await _pump(tester, _everything(), showSubagents: false);
    expect(_key('running-subagent-a'), findsNothing);
    expect(_key('running-subagent-open-a'), findsNothing);
    expect(_key('running-process-p1'), findsOneWidget);
    expect(RunningWork.hasContent(_everything(), subagents: false), isTrue);
    // Only subagents: nothing of this card is left to show.
    final only = ActivitySnapshot(subagents: [_sub('a')]);
    expect(RunningWork.hasContent(only), isTrue);
    expect(RunningWork.hasContent(only, subagents: false), isFalse);
    await _pump(tester, only, showSubagents: false);
    expect(_key('running-work-empty'), findsOneWidget);
    // A roster known only by its number is not listed either.
    await _pump(
      tester,
      const ActivitySnapshot(subagentGenericCount: 2),
      showSubagents: false,
    );
    expect(_key('running-subagents-count'), findsNothing);
  });

  testWidgets('with nothing alive it draws nothing', (tester) async {
    final snapshot = await _pump(tester, ActivitySnapshot.idle);
    expect(_key('running-work'), findsNothing);
    expect(tester.getSize(find.byType(RunningWork)), Size.zero);
    // A turn on its own is the transcript's to tell, not this section's.
    snapshot.value = ActivitySnapshot(turnActive: true, turnStartedAt: _t0);
    await tester.pump();
    expect(_key('running-work'), findsNothing);
    expect(_key('running-work-title'), findsNothing);
  });

  testWidgets('one row for each thing alive: its icon, its kind in words and '
      'its one action', (tester) async {
    final opened = <SubagentActivity?>[];
    final stopped = <String>[];
    var goalOpened = 0;
    var goalPaused = 0;
    await _pump(
      tester,
      _everything(),
      actions: RunningWorkActions(
        openSubagent: opened.add,
        stopProcess: (process) => stopped.add(process.id),
        goalDetails: () => goalOpened++,
        pauseGoal: () => goalPaused++,
        resumeGoal: () => fail('an active goal is not resumed'),
      ),
    );
    expect(_key('running-work-title'), findsOneWidget);
    // What runs comes first: processes, subagents, then loops and the goal.
    const rows = [
      'running-process-p1',
      'running-subagent-a',
      'running-loop-0',
      'running-goal',
    ];
    final tops = [for (final row in rows) tester.getTopLeft(_key(row)).dy];
    expect(tops, [...tops]..sort());

    // Each says what it is, in words, with how it is going.
    expect(find.text('flutter test --coverage'), findsOneWidget);
    // Hoja v58 (the owner): the process says that it will tell when done, in
    // grey, and how long it has been at it on the right; its kind stays in
    // its icon's label (below).
    expect(_in('running-process-p1', 'Avisa al terminar'), findsOneWidget);
    expect(
      tester.widget<Text>(_key('running-process-elapsed-p1')).data,
      '1:15',
    );
    // Negative: the time is not in the grey line any more.
    expect(_in('running-process-p1', '1:15 · '), findsNothing);
    expect(find.text('Revisar las copias del servidor'), findsOneWidget);
    expect(_in('running-subagent-a', 'Subagente · '), findsOneWidget);
    expect(find.text('Bucle recurrente'), findsOneWidget);
    expect(_in('running-loop-0', 'Cada 15 min'), findsOneWidget);
    expect(find.text('Dejar la versión lista para publicar'), findsOneWidget);
    expect(_in('running-goal', 'Objetivo · activo'), findsOneWidget);

    // Icons anyone recognises, the ones these things have elsewhere in the
    // app, each with its kind as its label.
    // The row's own icon: the first (a process also has its ■ stop).
    Icon icon(String row) => tester.widget<Icon>(
      find.descendant(of: _key(row), matching: find.byType(Icon)).first,
    );
    expect(icon('running-process-p1').icon, HIcons.terminal_rounded);
    expect(icon('running-process-p1').semanticLabel, 'Segundo plano');
    expect(icon('running-subagent-a').icon, HIcons.smart_toy_outlined);
    expect(icon('running-subagent-a').semanticLabel, 'Subagente');
    expect(icon('running-loop-0').icon, HIcons.schedule_rounded);
    expect(icon('running-loop-0').semanticLabel, 'Bucle recurrente');
    // The goal carries its own mark (Tabler's target-arrow), labelled too.
    final goalMark = find.descendant(
      of: _key('running-goal'),
      matching: find.byType(GoalGlyph),
    );
    expect(tester.widget<GoalGlyph>(goalMark).state, GoalGlyphState.active);
    expect(
      find.descendant(
        of: _key('running-goal'),
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == 'Objetivo',
        ),
      ),
      findsOneWidget,
    );

    // One named action per row, and it does what it says.
    // Hoja A (the owner, v41): a process's action is the red ■ circle, named
    // «Detener» to a screen reader and in its tooltip.
    expect(
      find.descendant(
        of: _key('running-process-stop-p1'),
        matching: find.byIcon(HIcons.stop_rounded),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: _key('running-process-p1'),
        matching: find.byWidgetPredicate(
          (w) =>
              w is Semantics &&
              (w.properties.label ?? '').startsWith('Detener'),
        ),
      ),
      findsOneWidget,
    );
    await tester.tap(_key('running-process-stop-p1'));
    expect(stopped, ['p1']);
    expect(_in('running-subagent-a', 'Ver'), findsOneWidget);
    await tester.tap(_key('running-subagent-open-a'));
    expect(opened.single?.subagentId, 'a');
    // The whole row opens it too.
    await tester.tap(find.text('Revisar las copias del servidor'));
    expect(opened, hasLength(2));
    expect(_in('running-goal', 'Pausar'), findsOneWidget);
    await tester.tap(_key('running-goal-action'));
    expect(goalPaused, 1);
    expect(goalOpened, 0);
    // The goal's row opens the goal, where it is cleared.
    await tester.tap(find.text('Dejar la versión lista para publicar'));
    expect(goalOpened, 1);
    // One action per row: a named pill, or a process's ■ circle (hoja v58).
    for (final row in rows) {
      final pills = find.descendant(
        of: _key(row),
        matching: find.byType(TextButton),
      );
      // Hoja v58: a process's stop is the sheet's one HermesStopCircle.
      final circles = find.descendant(
        of: _key(row),
        matching: find.byType(HermesStopCircle),
      );
      expect(
        pills.evaluate().length + circles.evaluate().length,
        row == 'running-loop-0' ? 0 : 1,
        reason: row,
      );
    }
    expect(
      find.descendant(
        of: _key('running-process-p1'),
        matching: find.byType(HermesStopCircle),
      ),
      findsOneWidget,
    );
    // A loop has nothing to open: no button.
    expect(
      find.descendant(
        of: _key('running-loop-0'),
        matching: find.byType(TextButton),
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('two or more processes offer to stop them all at once', (
    tester,
  ) async {
    var all = 0;
    final one = <String>[];
    await _pump(
      tester,
      ActivitySnapshot(processes: [_process('p1'), _process('p2')]),
      actions: RunningWorkActions(
        stopProcess: (process) => one.add(process.id),
        stopAllProcesses: () => all++,
      ),
    );
    expect(_key('running-process-stop-p1'), findsOneWidget);
    expect(_key('running-process-stop-p2'), findsOneWidget);
    expect(find.text('Detener todos'), findsOneWidget);
    await tester.tap(_key('running-processes-stop-all'));
    await tester.pump();
    expect(all, 1);
    expect(one, isEmpty);
    await tester.tap(_key('running-process-stop-p2'));
    await tester.pump();
    expect(one, ['p2']);
    expect(all, 1);
  });

  testWidgets('stop all is not offered for one process or without the '
      'action', (tester) async {
    final snapshot = await _pump(
      tester,
      ActivitySnapshot(processes: [_process('p1')]),
      actions: RunningWorkActions(stopAllProcesses: () => fail('not offered')),
    );
    expect(_key('running-processes-stop-all'), findsNothing);
    snapshot.value = ActivitySnapshot(
      processes: [_process('p1'), _process('p2')],
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await _pump(
      tester,
      snapshot.value,
      actions: RunningWorkActions(stopProcess: (_) {}),
    );
    expect(_key('running-processes-stop-all'), findsNothing);
  });

  testWidgets('a paused goal offers to resume it', (tester) async {
    var resumed = 0;
    await _pump(
      tester,
      const ActivitySnapshot(
        goal: SessionActivityGoal(title: 'Publicar', status: 'paused'),
      ),
      actions: RunningWorkActions(
        pauseGoal: () => fail('a paused goal is not paused'),
        resumeGoal: () => resumed++,
      ),
    );
    expect(_in('running-goal', 'Objetivo · en espera'), findsOneWidget);
    expect(_in('running-goal', 'Reanudar'), findsOneWidget);
    await tester.tap(_key('running-goal-action'));
    expect(resumed, 1);
  });

  testWidgets('an action that is not possible is not offered', (tester) async {
    await _pump(tester, _everything());
    expect(find.byType(TextButton), findsNothing);
    for (final label in ['Detener', 'Ver', 'Pausar', 'Reanudar']) {
      expect(find.text(label), findsNothing);
    }
  });

  testWidgets('subagents that ended go last, until they are cleared', (
    tester,
  ) async {
    var cleared = 0;
    final snapshot = await _pump(
      tester,
      ActivitySnapshot(
        subagents: [
          _sub('b', phase: SubagentActivityPhase.completed),
          _sub('a'),
        ],
        goal: _goal,
      ),
      actions: RunningWorkActions(dismissSubagents: () => cleared++),
    );
    final tops = [
      for (final row in [
        'running-subagent-a',
        'running-goal',
        'running-subagent-b',
      ])
        tester.getTopLeft(_key(row)).dy,
    ];
    expect(tops, [...tops]..sort());
    // Nothing to clear while one still works.
    expect(_key('running-subagents-dismiss'), findsNothing);
    snapshot.value = ActivitySnapshot(
      subagents: [
        _sub('a', phase: SubagentActivityPhase.failed),
        _sub('b', phase: SubagentActivityPhase.completed),
      ],
    );
    await tester.pump();
    await tester.tap(_key('running-subagents-dismiss'));
    expect(cleared, 1);
  });

  testWidgets('what could not be read again says so on its own rows', (
    tester,
  ) async {
    await _pump(
      tester,
      ActivitySnapshot(
        processes: [_process('p1')],
        subagents: [_sub('a')],
        subagentsStale: true,
      ),
    );
    // A stale roster of subagents does not put the process in doubt.
    expect(_in('running-subagent-a', 'Último estado conocido'), findsOneWidget);
    expect(_in('running-process-p1', 'Último estado conocido'), findsNothing);
  });

  testWidgets('it follows what is alive and leaves when nothing is', (
    tester,
  ) async {
    final snapshot = await _pump(
      tester,
      ActivitySnapshot(processes: [_process('p1')]),
    );
    expect(_key('running-process-p1'), findsOneWidget);
    snapshot.value = ActivitySnapshot(
      processes: [
        _process('p1'),
        _process('p2', command: 'npm run build'),
      ],
    );
    await tester.pump();
    expect(_key('running-process-p2'), findsOneWidget);
    snapshot.value = ActivitySnapshot.idle;
    await tester.pump();
    expect(_key('running-work'), findsNothing);
    expect(tester.getSize(find.byType(RunningWork)), Size.zero);
  });

  testWidgets('subagents known only by their number have their row', (
    tester,
  ) async {
    await _pump(tester, const ActivitySnapshot(subagentGenericCount: 2));
    expect(_key('running-subagents-count'), findsOneWidget);
    expect(find.textContaining('2 subagentes'), findsOneWidget);
  });

  test('how many are alive', () {
    expect(RunningWork.aliveCount(ActivitySnapshot.idle), 0);
    expect(
      RunningWork.aliveCount(
        ActivitySnapshot(turnActive: true, turnStartedAt: _t0),
      ),
      0,
    );
    expect(RunningWork.aliveCount(_everything()), 4);
    // Subagents that ended are not running; those known by number are.
    expect(
      RunningWork.aliveCount(
        ActivitySnapshot(
          subagents: [
            _sub('a'),
            _sub('b', phase: SubagentActivityPhase.completed),
          ],
        ),
      ),
      1,
    );
    expect(
      RunningWork.aliveCount(const ActivitySnapshot(subagentGenericCount: 3)),
      3,
    );
  });

  // QA 9709: the subagents live in the pill. The island says how many of
  // them work when nothing else is alive, and how they ended once none is.
  test('what the island says it has to open', () {
    final s = StringsEs();
    String? mark(ActivitySnapshot snapshot) =>
        RunningWork.islandMark(s, snapshot);
    const completed = SubagentActivityPhase.completed;
    const failed = SubagentActivityPhase.failed;
    expect(mark(ActivitySnapshot.idle), isNull);
    // Only subagents alive: how many of them.
    expect(
      mark(ActivitySnapshot(subagents: [_sub('a'), _sub('b')])),
      '2 subagentes',
    );
    expect(
      mark(const ActivitySnapshot(subagentGenericCount: 1)),
      '1 subagente',
    );
    // Unidentified remote work is not a confirmed subagent.
    expect(mark(const ActivitySnapshot(passiveRemote: true)), '1 en marcha');
    // One that ended does not count while another works.
    expect(
      mark(
        ActivitySnapshot(
          subagents: [
            _sub('a'),
            _sub('b', phase: failed),
          ],
        ),
      ),
      '1 subagente',
    );
    // Anything else alive too: how many things.
    expect(mark(_everything()), '4 en marcha');
    expect(
      mark(
        ActivitySnapshot(subagents: [_sub('a')], processes: [_process('p1')]),
      ),
      '2 en marcha',
    );
    // None alive: how the ones still there ended.
    expect(
      mark(
        ActivitySnapshot(
          subagents: [
            _sub('a', phase: completed),
            _sub('b', phase: completed),
            _sub('c', phase: failed),
          ],
        ),
      ),
      '2 completados · 1 falló',
    );
    expect(
      mark(ActivitySnapshot(subagents: [_sub('a', phase: completed)])),
      '1 completado',
    );
    expect(
      mark(
        ActivitySnapshot(
          subagents: [
            _sub('a', phase: failed),
            _sub('b', phase: failed),
          ],
        ),
      ),
      '2 fallaron',
    );
    // One was stopped: how many ended, as before.
    expect(
      mark(
        ActivitySnapshot(
          subagents: [
            _sub('a', phase: completed),
            _sub('b', phase: SubagentActivityPhase.cancelled),
          ],
        ),
      ),
      '2 terminados',
    );
  });

  test('passive remote counts stay generic without a confirmed roster', () {
    final s = StringsEs();
    for (final count in const [1, 3]) {
      final snapshot = ActivitySnapshot(
        subagentGenericCount: count,
        passiveRemote: true,
      );
      expect(RunningWork.aliveCount(snapshot), count);
      expect(RunningWork.islandMark(s, snapshot), '$count en marcha');
    }
    // A process still contributes to the same generic total.
    expect(
      RunningWork.islandMark(
        s,
        ActivitySnapshot(
          subagentGenericCount: 2,
          passiveRemote: true,
          processes: [_process('p1')],
        ),
      ),
      '3 en marcha',
    );
  });

  test('a remote roster still identifies living subagents', () {
    expect(
      RunningWork.islandMark(
        StringsEs(),
        ActivitySnapshot(
          subagentGenericCount: 9,
          passiveRemote: true,
          subagents: [
            _sub('a'),
            _sub('b'),
            _sub('c', phase: SubagentActivityPhase.failed),
          ],
        ),
      ),
      '2 subagentes',
    );
  });

  testWidgets('a subagent using a tool says which, never its arguments', (
    tester,
  ) async {
    await _pump(
      tester,
      ActivitySnapshot(
        subagents: [
          _sub(
            't',
            phase: SubagentActivityPhase.tool,
            tool: 'read_file',
            toolArguments: 'notas-privadas.txt',
          ),
          _sub('g', phase: SubagentActivityPhase.tool),
        ],
      ),
    );
    expect(
      _in('running-subagent-t', 'Subagente · Usando read_file'),
      findsOneWidget,
    );
    expect(find.textContaining('notas-privadas.txt'), findsNothing);
    // Without its name, the words of before.
    expect(
      _in('running-subagent-g', 'Subagente · Usando una herramienta'),
      findsOneWidget,
    );
  });

  testWidgets('320 dp at twice the text size: no overflow, the action stays', (
    tester,
  ) async {
    await _pump(
      tester,
      _everything(),
      size: const Size(320, 640),
      textScale: 2,
      actions: RunningWorkActions(
        openSubagent: (_) {},
        stopProcess: (_) {},
        goalDetails: () {},
        pauseGoal: () {},
      ),
    );
    expect(tester.takeException(), isNull);
    final stop = _key('running-process-stop-p1');
    await tester.ensureVisible(stop);
    await tester.pump();
    final rect = tester.getRect(stop);
    expect(rect.left, greaterThanOrEqualTo(0));
    expect(rect.right, lessThanOrEqualTo(320));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a screen reader hears each row once, with what it does', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await _pump(
      tester,
      _everything(),
      actions: RunningWorkActions(
        openSubagent: (_) {},
        stopProcess: (_) {},
        goalDetails: () {},
        pauseGoal: () {},
      ),
    );
    SemanticsData words(String row) => tester
        .getSemantics(
          find.descendant(of: _key(row), matching: find.byType(MergeSemantics)),
        )
        .getSemanticsData();
    // What a row says is one node: its kind, its name, how it is going.
    final process = words('running-process-p1');
    expect(process.label, contains('Segundo plano'));
    expect(process.label, contains('flutter test --coverage'));
    expect(process.label, isNot(contains('Detener')));
    expect(process.hasAction(SemanticsAction.tap), isFalse);
    // Its action is a button of its own, named with what it stops.
    final stop = tester.getSemantics(_key('running-process-stop-p1'));
    expect(stop.label, 'Detener, flutter test --coverage');
    expect(stop.flagsCollection.isButton, isTrue);
    expect(stop.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    // A row that opens something says so; its button is still its own.
    final goal = words('running-goal');
    expect(goal.label, contains('Dejar la versión lista para publicar'));
    expect(goal.label, contains('Objetivo'));
    expect(goal.hasAction(SemanticsAction.tap), isTrue);
    expect(
      tester.getSemantics(_key('running-goal-action')).label,
      'Pausar, Objetivo',
    );
    handle.dispose();
  });

  testWidgets('every theme draws it', (tester) async {
    for (final preset in AppTheme.presets) {
      await _pump(tester, _everything(), theme: AppTheme.fromId(preset.id));
      expect(_key('running-work'), findsOneWidget, reason: preset.id);
      expect(tester.takeException(), isNull, reason: preset.id);
    }
  });

  group('what changed in it', () {
    final s = StringsEs();
    RunningWorkChange? change(
      ActivitySnapshot? before,
      ActivitySnapshot after,
    ) => RunningWorkChange.between(before, after, s);

    test('the first look at a conversation is not news', () {
      expect(change(null, ActivitySnapshot.idle), isNull);
      expect(change(null, _everything()), isNull);
    });

    test('a process starts and ends', () {
      final running = ActivitySnapshot(processes: [_process('p')]);
      final started = change(ActivitySnapshot.idle, running)!;
      expect(started.line(s), 'Proceso empezó');
      expect(started.name, 'flutter test --coverage');
      final ended = change(running, ActivitySnapshot.idle)!;
      expect(ended.line(s), 'Proceso terminó');
      expect(ended.name, 'flutter test --coverage');
      expect(change(running, running), isNull);
    });

    test('a subagent starts, ends and fails', () {
      final working = ActivitySnapshot(subagents: [_sub('a')]);
      expect(
        change(ActivitySnapshot.idle, working)!.line(s),
        'Subagente empezó',
      );
      expect(
        change(
          working,
          ActivitySnapshot(
            subagents: [_sub('a', phase: SubagentActivityPhase.completed)],
          ),
        )!.line(s),
        'Subagente terminó',
      );
      final failed = change(
        working,
        ActivitySnapshot(
          subagents: [_sub('a', phase: SubagentActivityPhase.failed)],
        ),
      )!;
      expect(failed.event, RunningWorkEvent.failed);
      expect(failed.line(s), 'Subagente falló');
      expect(failed.name, 'Revisar las copias del servidor');
      // A step of its work is not news.
      expect(
        change(
          working,
          ActivitySnapshot(
            subagents: [_sub('a', phase: SubagentActivityPhase.tool)],
          ),
        ),
        isNull,
      );
      // Known only by their number.
      expect(
        change(
          ActivitySnapshot.idle,
          const ActivitySnapshot(subagentGenericCount: 1),
        )!.line(s),
        'Subagente empezó',
      );
    });

    test('a loop and the goal start and end', () {
      final looping = ActivitySnapshot(schedules: [_loop]);
      expect(change(ActivitySnapshot.idle, looping)!.line(s), 'Bucle empezó');
      expect(change(looping, ActivitySnapshot.idle)!.line(s), 'Bucle terminó');
      const withGoal = ActivitySnapshot(goal: _goal);
      final set = change(ActivitySnapshot.idle, withGoal)!;
      expect(set.line(s), 'Objetivo empezó');
      expect(set.name, 'Dejar la versión lista para publicar');
      expect(
        change(withGoal, ActivitySnapshot.idle)!.line(s),
        'Objetivo terminó',
      );
    });

    test('a failure is said before an end, an end before a start', () {
      final before = ActivitySnapshot(
        subagents: [_sub('a')],
        processes: [_process('p')],
      );
      final after = ActivitySnapshot(
        subagents: [
          _sub('a', phase: SubagentActivityPhase.failed),
          _sub('b'),
        ],
      );
      expect(change(before, after)!.event, RunningWorkEvent.failed);
      final ended = change(
        before,
        ActivitySnapshot(subagents: [_sub('a'), _sub('b')]),
      )!;
      expect(ended.line(s), 'Proceso terminó');
    });
  });

  // Last: it loads the app's real fonts, which stay loaded.
  testWidgets('rows are read at body size, with room, and nothing is cut at '
      '390 dp', (tester) async {
    await loadDesignFonts();
    await _pump(
      tester,
      title: false,
      ActivitySnapshot(
        subagents: [
          _sub(
            'a',
            goal:
                'Revisar las copias de seguridad del servidor de casa y decir '
                'cuáles fallaron esta semana',
          ),
        ],
        processes: [
          _process(
            'p1',
            command: 'restic backup /srv --verbose --exclude-caches',
            watch: ['error', 'fatal'],
          ),
        ],
        schedules: [_loop],
        goal: _goal,
      ),
      actions: RunningWorkActions(
        openSubagent: (_) {},
        stopProcess: (_) {},
        goalDetails: () {},
        pauseGoal: () {},
      ),
    );
    const command = 'restic backup /srv --verbose --exclude-caches';
    for (final paragraph in _paragraphs(tester)) {
      // Hoja A (the owner, v41): a process's name keeps to ONE line and ends in
      // an ellipsis; nothing else is cut.
      if (paragraph.text.toPlainText() == command) {
        expect(paragraph.maxLines, 1);
        expect(paragraph.overflow, TextOverflow.ellipsis);
      } else {
        expect(
          paragraph.didExceedMaxLines,
          isFalse,
          reason: paragraph.text.toPlainText(),
        );
      }
      // Nothing smaller than a footnote of the reply.
      expect(
        paragraph.text.style!.fontSize,
        greaterThanOrEqualTo(13),
        reason: paragraph.text.toPlainText(),
      );
    }
    final title = tester.renderObject<RenderParagraph>(
      find.text('Dejar la versión lista para publicar'),
    );
    expect(title.text.style!.fontSize, greaterThanOrEqualTo(15));
    for (final row in [
      'running-process-p1',
      'running-subagent-a',
      'running-loop-0',
      'running-goal',
    ]) {
      final rect = tester.getRect(_key(row));
      expect(rect.height, greaterThanOrEqualTo(66), reason: row);
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(390));
      // Its icon (the goal's mark) is drawn large enough to be told apart.
      final size = row == 'running-goal'
          ? tester.widget<GoalGlyph>(find.byType(GoalGlyph)).size
          : tester
                .widget<Icon>(
                  // The row's own icon, before a process's ■ stop.
                  find
                      .descendant(of: _key(row), matching: find.byType(Icon))
                      .first,
                )
                .size;
      expect(size, inInclusiveRange(20, 24));
    }
    for (final action in [
      'running-subagent-open-a',
      'running-process-stop-p1',
      'running-goal-action',
    ]) {
      final size = tester.getSize(_key(action));
      expect(size.height, greaterThanOrEqualTo(48), reason: action);
      expect(size.width, greaterThanOrEqualTo(48), reason: action);
    }
    expect(tester.takeException(), isNull);
  });

  // Owner, Fold 29 nov (APK 14051): «Procesos en segundo plano» listed his
  // own message as «Objetivo · completado» and the pill counted it as the
  // one active. A goal that ended is neither alive nor in the background.
  for (final status in ['done', 'completed', 'cancelled', 'failed']) {
    test('a goal $status is not background work nor alive', () {
      final ended = ActivitySnapshot(
        goal: SessionActivityGoal(title: 'vale te dejo', status: status),
      );
      expect(ended.backgroundCount, 0);
      expect(RunningWork.aliveCount(ended), 0);
      // It is still there to be cleared, under «Terminados».
      expect(RunningWork.hasContent(ended), isTrue);
    });
  }

  testWidgets('a goal that ended is not listed with what runs', (tester) async {
    await _pump(
      tester,
      ActivitySnapshot(
        processes: [_process('p1')],
        goal: const SessionActivityGoal(title: 'vale te dejo', status: 'done'),
      ),
    );
    expect(_key('running-process-p1'), findsOneWidget);
    expect(_key('running-goal'), findsNothing);
    expect(_in('running-goal-ended', 'vale te dejo'), findsOneWidget);
  });

  // Owner, 29 nov: a goal that ended could not be closed or cleaned. It is
  // listed under «Terminados», below what runs, and cleared on the server.
  testWidgets('an ended goal is cleared from «Terminados»', (tester) async {
    var cleared = 0;
    await _pump(
      tester,
      ActivitySnapshot(
        processes: [_process('p1')],
        goal: const SessionActivityGoal(title: 'vale te dejo', status: 'done'),
      ),
      actions: RunningWorkActions(clearGoal: () => cleared++),
    );
    expect(_key('running-ended-header'), findsOneWidget);
    expect(find.text('Terminados'), findsOneWidget);
    expect(_in('running-goal-ended', 'Objetivo · completado'), findsOneWidget);
    expect(
      tester.getTopLeft(_key('running-process-p1')).dy,
      lessThan(tester.getTopLeft(_key('running-goal-ended')).dy),
    );
    // One thing ended: its own «Limpiar», no «Limpiar terminados».
    expect(_key('running-clear-ended'), findsNothing);
    await tester.tap(_key('running-goal-clear'));
    expect(cleared, 1);
  });

  testWidgets('a loop that ended is cleared, and both at once', (tester) async {
    final clearedLoops = <SessionActivitySchedule>[];
    var clearedAll = 0;
    final loop = SessionActivitySchedule(
      kind: SessionActivityScheduleKind.loop,
      status: 'done',
      interval: const Duration(minutes: 5),
      lastRunAt: null,
      nextDueAt: null,
      runCount: 9,
    );
    await _pump(
      tester,
      ActivitySnapshot(
        schedules: [loop],
        goal: const SessionActivityGoal(title: 'vale te dejo', status: 'done'),
      ),
      actions: RunningWorkActions(
        clearGoal: () {},
        clearSchedule: clearedLoops.add,
        clearEnded: () => clearedAll++,
      ),
    );
    expect(_key('running-loop-0'), findsNothing, reason: 'it does not run');
    expect(_key('running-ended-loop-0'), findsOneWidget);
    await tester.tap(_key('running-clear-loop-0'));
    expect(clearedLoops, [loop]);
    await tester.tap(_key('running-clear-ended'));
    expect(clearedAll, 1);
  });

  testWidgets('with nothing to clear with, nothing is offered', (tester) async {
    await _pump(
      tester,
      const ActivitySnapshot(
        goal: SessionActivityGoal(title: 'vale te dejo', status: 'done'),
      ),
    );
    expect(_key('running-goal-ended'), findsOneWidget);
    expect(_key('running-goal-clear'), findsNothing);
    expect(find.text('Limpiar'), findsNothing);
  });

  testWidgets('a paused goal waits «en espera», not counted', (tester) async {
    const paused = ActivitySnapshot(
      goal: SessionActivityGoal(title: 'Publicar', status: 'paused'),
    );
    expect(paused.backgroundCount, 0);
    expect(RunningWork.hasContent(paused), isTrue);
    await _pump(tester, paused);
    expect(_in('running-goal', 'Objetivo · en espera'), findsOneWidget);
  });

  // An active goal with no turn running does nothing until the next
  // message (a stopped turn does not stop it): its row says so.
  testWidgets('a goal whose turn alone was stopped says it waits', (
    tester,
  ) async {
    const goal = SessionActivityGoal(title: 'Publicar', status: 'active');
    await _pump(
      tester,
      const ActivitySnapshot(goal: goal, goalOutlivedStop: true),
    );
    expect(_in('running-goal', 'Sin turno en curso'), findsOneWidget);
    // Between two turns of a goal at work: nothing to warn about.
    await _pump(tester, const ActivitySnapshot(goal: goal));
    expect(find.textContaining('Sin turno en curso'), findsNothing);
  });

  // Owner: the goal's mark is Tabler's target-arrow (paused: player-pause,
  // ended: circle-check), not the notices' flag.
  testWidgets('the goal row carries the goal mark', (tester) async {
    await _pump(
      tester,
      const ActivitySnapshot(
        goal: SessionActivityGoal(title: 'Publicar', status: 'active'),
      ),
    );
    final glyph = find.byKey(const ValueKey('running-goal-glyph'));
    expect(
      find.descendant(of: _key('running-goal'), matching: glyph),
      findsOne,
    );
    expect(tester.widget<GoalGlyph>(glyph).state, GoalGlyphState.active);
    expect(
      find.descendant(
        of: _key('running-goal'),
        matching: find.byIcon(HIcons.flag_outlined),
      ),
      findsNothing,
    );
  });
}
