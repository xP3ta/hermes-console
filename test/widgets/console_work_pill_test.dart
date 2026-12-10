// The one work pill over the chat box: T3's capsule (v34,
// floating-working-control.tsx:217-298, 348), 32 dp tall as in 1.4.4
// (ronda 1, el propietario; adc35d34), [agents] | [queue],
// each segment only when it has something to show; nothing, no pill.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/console_work_pill.dart';
import 'package:hermes_android/core/widgets/chat/work_provider_logos.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

Widget _host(Widget child) => MaterialApp(
  locale: const Locale('es'),
  theme: AppTheme.fromId('dark'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  home: Scaffold(body: Center(child: child)),
);

final _pill = find.byKey(const ValueKey('work-pill'));
final _separators = find.byKey(const ValueKey('work-pill-separator'));

ConsoleWorkPillAgents _agents({
  int live = 0,
  int total = 3,
  int settled = 0,
  bool turnActive = true,
  bool latestTurn = true,
  bool workflow = false,
}) => ConsoleWorkPillAgents(
  providers: const [WorkProvider.claude, WorkProvider.cursor],
  live: live,
  total: total,
  settled: settled,
  turnActive: turnActive,
  latestTurn: latestTurn,
  hasWorkflow: workflow,
);

void main() {
  testWidgets('nothing to show: no pill at all', (tester) async {
    await tester.pumpWidget(_host(const ConsoleWorkPill()));
    expect(_pill, findsNothing);
  });

  // v34 (T3 floating-working-control.tsx): what runs now is said in the
  // chat, never in the capsule.
  testWidgets('working alone: no pill (the chat says what runs)', (
    tester,
  ) async {
    await tester.pumpWidget(_host(const ConsoleWorkPill(working: true)));
    expect(_pill, findsNothing);
    expect(find.text('Trabajando'), findsNothing);
  });

  testWidgets('T3 capsule: 32 dp (1.4.4), round, a 1 dp line and a soft shadow '
      '(:348)', (tester) async {
    await tester.pumpWidget(
      _host(ConsoleWorkPill(working: true, agents: _agents(live: 2))),
    );
    expect(tester.getSize(_pill).height, 32);
    final shape = tester.widget<Container>(_pill).decoration!;
    expect(shape, isA<ShapeDecoration>());
    final decoration = shape as ShapeDecoration;
    expect((decoration.shape as StadiumBorder).side.width, 1);
    expect(decoration.shadows, isNotEmpty);
    expect(decoration.gradient, isNull);
    expect(find.text('Trabajando'), findsNothing);
  });

  testWidgets('«👥 1/3 | 2 en cola»: 12 dp each side of a segment, a 16×1 '
      'line between, 12/500 text and 13 dp icons (:217-298)', (tester) async {
    await tester.pumpWidget(
      _host(
        ConsoleWorkPill(working: true, agents: _agents(live: 1), queued: 2),
      ),
    );
    expect(find.text('1/3'), findsOneWidget);
    expect(find.text('2 en cola'), findsOneWidget);
    expect(find.text('Trabajando'), findsNothing);
    // The agents' mark is T3's person.2, not the providers' logos.
    expect(find.byType(WorkProviderLogo), findsNothing);
    expect(_separators, findsOneWidget);
    expect(tester.getSize(_separators), const Size(1, 16));
    final agents = find.byKey(const ValueKey('work-pill-agents'));
    final queue = find.byKey(const ValueKey('work-pill-queue'));
    final count = tester.getRect(find.text('1/3'));
    expect(count.left - tester.getRect(agents).left, greaterThan(12));
    expect(tester.getRect(agents).right - count.right, closeTo(12, 0.5));
    // Inside its 1 dp line (the capsule's border box, as RN's).
    expect(
      tester.getRect(agents).left - tester.getRect(_pill).left,
      closeTo(1, 0.5),
    );
    expect(
      tester.getRect(_pill).right - tester.getRect(queue).right,
      closeTo(1, 0.5),
    );
    final text = tester.widget<Text>(find.text('1/3')).style!;
    expect(text.fontSize, 12);
    expect(text.fontWeight, FontWeight.w500);
    for (final icon in tester.widgetList<Icon>(
      find.descendant(of: _pill, matching: find.byType(Icon)),
    )) {
      expect(icon.size, 13);
    }
    expect(tester.getSize(_pill).height, 32);
  });

  // The owner, Fold 14060 (f60bd807): what is alive in the background is
  // counted as active, so a process alone keeps the pill with that one
  // segment, «1 en segundo plano»; a failure still draws nothing.
  testWidgets('a process alone: «1 en segundo plano», its one segment', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(const ConsoleWorkPill(processes: 1, failed: true)),
    );
    expect(_pill, findsOneWidget);
    expect(find.byKey(const ValueKey('work-pill-background')), findsOneWidget);
    expect(find.text('1 en segundo plano'), findsOneWidget);
    expect(_separators, findsNothing);
    expect(find.byKey(const ValueKey('work-pill-failed')), findsNothing);
  });

  // The open plan is shown only here (the turn keeps no task line while
  // the pill carries it): it stays, as a segment with T3's measures.
  testWidgets('an unfinished plan: «0 de 3 tareas», a segment of its own', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(const ConsoleWorkPill(tasksDone: 0, tasksTotal: 3, queued: 1)),
    );
    final tasks = find.byKey(const ValueKey('work-pill-tasks'));
    expect(
      find.descendant(of: tasks, matching: find.text('0 de 3 tareas')),
      findsOneWidget,
    );
    expect(tester.getSize(_pill).height, 32);
    expect(_separators, findsOneWidget);
    final text = tester.widget<Text>(find.text('0 de 3 tareas')).style!;
    expect(text.fontSize, 12);
    expect(text.fontWeight, FontWeight.w500);
  });

  testWidgets('a finished plan says nothing', (tester) async {
    await tester.pumpWidget(
      _host(const ConsoleWorkPill(tasksDone: 3, tasksTotal: 3)),
    );
    expect(_pill, findsNothing);
  });

  testWidgets('nothing to count but the capsule\'s words (a goal that '
      'rests): they are its one state segment, as T3\'s status', (
    tester,
  ) async {
    var sheet = 0;
    await tester.pumpWidget(
      _host(
        ConsoleWorkPill(detail: 'Objetivo · en espera', onTap: () => sheet++),
      ),
    );
    final words = find.byKey(const ValueKey('work-pill-detail'));
    expect(
      find.descendant(of: words, matching: find.text('Objetivo · en espera')),
      findsOneWidget,
    );
    expect(tester.getSize(_pill).height, 32);
    await tester.tap(words);
    expect(sheet, 1);
  });

  testWidgets('agents done in the latest turn: «3 terminados», no state', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(ConsoleWorkPill(agents: _agents(settled: 3, turnActive: false))),
    );
    expect(find.text('3 terminados'), findsOneWidget);
    expect(find.text('Trabajando'), findsNothing);
    expect(_separators, findsNothing);
  });

  testWidgets('a later turn replaced them: the agents segment goes', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        ConsoleWorkPill(
          agents: _agents(settled: 3, turnActive: false, latestTurn: false),
        ),
      ),
    );
    expect(_pill, findsNothing);
  });

  testWidgets('9 agents, text asked at 2× (drawn at most 1.3×) on a '
      '320 dp phone: one 32 dp capsule, the count whole, no overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        theme: AppTheme.fromId('dark'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: const Scaffold(
          body: Center(
            child: ConsoleWorkPill(
              working: true,
              agents: ConsoleWorkPillAgents(
                providers: WorkProvider.values,
                live: 4,
                total: 9,
                settled: 5,
                turnActive: true,
                latestTurn: true,
              ),
              queued: 12,
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(tester.getSize(_pill).height, 32);
    expect(tester.getSize(_pill).width, lessThanOrEqualTo(320));
    // What is drawn: 2× asked, 1.3× at most in the capsule.
    final count = tester.widget<Text>(find.text('4/9'));
    expect(count.textScaler!.scale(10), 13);
    final paragraph = tester.renderObject<RenderParagraph>(find.text('4/9'));
    expect(paragraph.didExceedMaxLines, isFalse);
  });

  testWidgets('«12 terminados | 12 en cola» at 2× on 320 dp: no overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        theme: AppTheme.fromId('dark'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: Scaffold(
          body: Center(
            child: ConsoleWorkPill(
              working: true,
              agents: _agents(total: 12, settled: 12, turnActive: false),
              queued: 12,
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(tester.getSize(_pill).width, lessThanOrEqualTo(320));
  });

  testWidgets('it says all it shows to a screen reader, as one button', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      _host(
        ConsoleWorkPill(
          working: true,
          agents: _agents(live: 1),
          queued: 2,
          onTap: () {},
        ),
      ),
    );
    expect(
      tester.getSemantics(_pill),
      matchesSemantics(
        label: '1 de 3 agentes activos. 2 en cola',
        isButton: true,
        isLiveRegion: true,
        hasTapAction: true,
      ),
    );
    handle.dispose();
  });

  testWidgets('a tap opens what it shows', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      _host(ConsoleWorkPill(agents: _agents(live: 1), onTap: () => taps++)),
    );
    await tester.tap(_pill);
    expect(taps, 1);
  });

  group('agents segment (T3 resolveSubagentPillSegment)', () {
    test('alive: live/total', () {
      expect(_agents(live: 2).segment?.live, isTrue);
    });
    test('none alive, latest turn: done', () {
      expect(_agents(settled: 3, turnActive: false).segment?.live, isFalse);
    });
    test('none alive, replaced, no workflow: hidden', () {
      expect(
        _agents(settled: 3, turnActive: false, latestTurn: false).segment,
        isNull,
      );
    });
    test('a workflow stays reachable', () {
      expect(
        _agents(
          settled: 3,
          turnActive: false,
          latestTurn: false,
          workflow: true,
        ).segment,
        isNotNull,
      );
    });
    test('none alive nor ended (owner): hidden, never «0 terminados»', () {
      expect(_agents(turnActive: false).segment, isNull);
      expect(_agents().segment, isNull);
    });
    test('no agents at all: hidden', () {
      expect(_agents(total: 0).segment, isNull);
    });
  });

  // v34: the capsule draws the agents and the queue; what else it knew
  // (a process, the plan, a failure) is still said to a screen reader.
  group('what the capsule knew', () {
    testWidgets('the queue: its own tap; the rest opens the sheet', (
      tester,
    ) async {
      var queue = 0;
      var sheet = 0;
      await tester.pumpWidget(
        _host(
          ConsoleWorkPill(
            agents: _agents(live: 1),
            queued: 1,
            detail: 'Objetivo · en espera',
            onTap: () => sheet++,
            onQueueTap: () => queue++,
          ),
        ),
      );
      expect(find.text('Objetivo · en espera'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('work-pill-agents')));
      expect((sheet, queue), (1, 0));
      await tester.tap(find.byKey(const ValueKey('work-pill-queue-tap')));
      expect((sheet, queue), (1, 1));
    });

    // The owner (Fold, 0:21): «1 de 7 tareas» opened the agents; it opens the
    // task list now, as the queue opens its own.
    testWidgets('the plan: its own tap, also 1 dp over the capsule; the rest '
        'opens the sheet', (tester) async {
      var tasks = 0;
      var queue = 0;
      var sheet = 0;
      await tester.pumpWidget(
        _host(
          ConsoleWorkPill(
            agents: _agents(total: 4, settled: 4),
            tasksDone: 1,
            tasksTotal: 7,
            queued: 1,
            onTap: () => sheet++,
            onQueueTap: () => queue++,
            onTasksTap: () => tasks++,
          ),
        ),
      );
      final segment = find.byKey(const ValueKey('work-pill-tasks-tap'));
      expect(
        find.descendant(of: segment, matching: find.text('1 de 7 tareas')),
        findsOneWidget,
      );
      await tester.tap(segment);
      expect((tasks, queue, sheet), (1, 0, 0));
      await tester.tapAt(
        Offset(tester.getCenter(segment).dx, tester.getRect(_pill).top - 1),
      );
      expect((tasks, queue, sheet), (2, 0, 0));
      await tester.tap(find.byKey(const ValueKey('work-pill-agents')));
      expect((tasks, queue, sheet), (2, 0, 1));
      await tester.tap(find.byKey(const ValueKey('work-pill-queue-tap')));
      expect((tasks, queue, sheet), (2, 1, 1));
    });

    testWidgets('touch zones reach 48 dp around the 32 dp capsule', (
      tester,
    ) async {
      var queue = 0;
      var sheet = 0;
      await tester.pumpWidget(
        _host(
          ConsoleWorkPill(
            agents: _agents(live: 1),
            queued: 2,
            onTap: () => sheet++,
            onQueueTap: () => queue++,
          ),
        ),
      );
      expect(tester.getSize(_pill).height, 32);
      final queueZone = find.byKey(const ValueKey('work-pill-queue-tap'));
      final zone = find.byKey(const ValueKey('work-pill-tap'));
      expect(tester.getSize(zone).height, greaterThanOrEqualTo(48));
      // 1 dp over the capsule's top edge still opens what it shows.
      final top = tester.getRect(_pill).top;
      await tester.tapAt(Offset(tester.getCenter(queueZone).dx, top - 1));
      expect(queue, 1);
      await tester.tapAt(
        Offset(
          tester.getCenter(find.byKey(const ValueKey('work-pill-agents'))).dx,
          top - 1,
        ),
      );
      expect(sheet, 1);
    });

    testWidgets('a live region that says what it knew, nothing twice', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _host(
          ConsoleWorkPill(
            queued: 1,
            processes: 1,
            tasksDone: 0,
            tasksTotal: 3,
            detail: '0 de 3 tareas completadas, 1 proceso, Falló',
            onTap: () {},
          ),
        ),
      );
      final data = tester.getSemantics(_pill).getSemanticsData();
      expect(data.flagsCollection.isLiveRegion, isTrue);
      // The process is said once, in the pill's words («1 en segundo
      // plano», the owner 14060): the capsule's «1 proceso» is the same one.
      expect(data.label, '1 en segundo plano. 0 de 3 tareas. 1 en cola. Falló');
      expect(find.byKey(const ValueKey('work-pill-failed')), findsNothing);

      // As the chat hands it (subagent_activity_card): a process alone,
      // its capsule words «1 proceso». The pill still draws its segment.
      await tester.pumpWidget(
        _host(ConsoleWorkPill(processes: 1, detail: '1 proceso', onTap: () {})),
      );
      expect(
        find.byKey(const ValueKey('work-pill-background')),
        findsOneWidget,
      );
      expect(tester.getSize(_pill).height, 32);
      expect(
        tester.getSemantics(_pill).getSemanticsData().label,
        '1 en segundo plano',
      );
      handle.dispose();
    });
  });
}
