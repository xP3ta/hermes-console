// Family T (mock v6, approved 29 nov; the T3 chip of v22): the pill says
// «activos/total» and is gone with nothing active nor to save; «Agentes»
// grows from it into its place, as wide as the input; one row per agent, its title once; helpers nested without a stop, a
// tap unfolds their steps (`subagent.tool`); the stop is a 28 dp ring with
// no fill; ended agents fold into «Terminados», faded, never filled, and can
// be hidden on this phone only (no RPC), never an active one; the chat keeps
// one quiet line, no card.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_client.dart'
    show ConsoleAgentsGlobalEvent;
import 'package:hermes_android/core/console_agents/ui/work/work_agent_chat.dart'
    show debugWorkAgentChatOpener;
import 'package:hermes_android/core/console_agents/ui/work/work_agent_rows.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_chat_band.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_clock.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_pill.dart'
    show workPillMargin;
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/design/tokens.dart' show HermesChrome;
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/hermes_ui.dart' show HermesPanel;
import 'package:hermes_android/core/widgets/pill_morph.dart'
    show PillMorphSurface;
import 'package:shared_preferences/shared_preferences.dart';

import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';
import 't_agents_scenario.dart';

const _phone = Size(412, 915);

void _view(WidgetTester tester, [Size size = _phone]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// The band over a spacer, as the chat mounts it.
Future<FakeWork> _band(
  WidgetTester tester,
  List<Map<String, dynamic>> works, {
  List<Map<String, dynamic>> needs = const [],
  bool readOnly = false,
  bool reduceMotion = false,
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

final _pill = find.byKey(const ValueKey('work-agents-pill'));
final _sheet = find.byKey(const ValueKey('work-agents-sheet'));

/// The sheet's head as read: «Trabajando  2 activos · 2 terminados».
String _head(WidgetTester tester) => tester
    .widget<Text>(find.byKey(const ValueKey('work-agents-active')))
    .textSpan!
    .toPlainText();

Future<void> _open(WidgetTester tester) async {
  await tester.tap(_pill);
  await settle(tester);
}

/// Every painted fill under [row] wider than a dot or a glyph.
List<Color> _fills(WidgetTester tester, Finder row) {
  final out = <Color>[];
  bool wide(Element e) =>
      (e.renderObject as RenderBox?)?.size.width.let((w) => w > 24) ?? false;
  for (final e
      in find
          .descendant(of: row, matching: find.byType(ColoredBox))
          .evaluate()) {
    final color = (e.widget as ColoredBox).color;
    if (wide(e) && color.a > 0) out.add(color);
  }
  for (final e
      in find
          .descendant(of: row, matching: find.byType(DecoratedBox))
          .evaluate()) {
    final d = (e.widget as DecoratedBox).decoration;
    if (d is BoxDecoration && wide(e) && (d.color?.a ?? 0) > 0) {
      out.add(d.color!);
    }
  }
  for (final e
      in find.descendant(of: row, matching: find.byType(Material)).evaluate()) {
    final m = e.widget as Material;
    if (m.type != MaterialType.transparency &&
        wide(e) &&
        (m.color?.a ?? 0) > 0) {
      out.add(m.color!);
    }
  }
  return out;
}

extension<T> on T {
  R let<R>(R Function(T) f) => f(this);
}

void main() {
  setUpAll(() async {
    if (shotsWanted) await loadAppFonts();
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugWorkNow = () => DateTime.fromMillisecondsSinceEpoch(1795800170 * 1000);
  });
  tearDown(() => debugWorkNow = DateTime.now);

  group('the pill', () {
    // 14053 (owner, 1 dec): «10/86» with three threads. The pill and
    // «Agentes» count the team's agents (level 0) by one rule; helpers hang
    // from their agent and add nothing, an old history adds nothing.
    testWidgets('three threads count three, whatever their helpers', (
      tester,
    ) async {
      _view(tester);
      Map<String, dynamic> helper(String id, String session, String status) => {
        'subagent_id': id,
        'root_session': session,
        'status': status,
        'goal': 'Ayudante $id',
        'name': 'Ayudante $id',
        'agent': 'claude',
        'origin': 'native',
        'started_at': 1795800050.0,
      };
      final working =
          tThread(tWorking, tWorkingTitle, tWorkingSession, 'working')
            ..['subagents'] = [
              helper('h-live', tWorkingSession, 'running'),
              helper('h-done', tWorkingSession, 'completed'),
            ];
      final old =
          tThread(
              tAsking,
              tAskingTitle,
              tAskingSession,
              'asking',
              createdAt: 1795800010,
            )
            ..['subagents'] = [
              for (var i = 0; i < 6; i++)
                helper('h-old-$i', tAskingSession, 'completed'),
            ];
      final done = tThread(
        tDone,
        tDoneTitle,
        tDoneSession,
        'done',
        createdAt: 1795798000,
      );
      await _band(tester, [working, old, done]);
      expect(find.text('2/3'), findsOneWidget);
      await _open(tester);
      expect(_head(tester), contains('2 activos · 1 terminado'));
      await endWork(tester);
    });

    // T3 (v22, owner 29 nov): «activos/total» (family T said «at work /
    // active», «1/2»). One at work and one waiting for the owner are
    // active; the stopped and the ended one count only in the total.
    testWidgets('«activos/total»: the active agents of all of them', (
      tester,
    ) async {
      _view(tester);
      await _band(tester, tFour());
      expect(find.text('2/4'), findsOneWidget);
      expect(find.text('1/2'), findsNothing);
      expect(tester.getSize(_pill).height, 48);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await endWork(tester);
    });

    // v30 (owner, 30 nov): ended threads can be reopened. With nothing
    // active the pill stays while there are ended ones, «N terminados»,
    // and opens «Agentes» on its «Terminados» section.
    testWidgets('with only ended threads the pill says «N terminados» and '
        'opens them', (tester) async {
      _view(tester);
      final works = tEnded();
      for (final w in works) {
        w['changes'] = null;
      }
      await _band(tester, works);
      expect(_pill, findsOneWidget);
      expect(find.text('2 terminados'), findsOneWidget);
      await _open(tester);
      expect(_sheet, findsOneWidget);
      expect(find.byKey(const ValueKey('work-agents-ended')), findsOneWidget);
      await endWork(tester);
    });

    // v30: what the owner removed from «Terminados» is not counted; with
    // all of them removed and nothing active, the pill goes.
    testWidgets('with every ended one removed the pill goes', (tester) async {
      _view(tester);
      final works = tEnded();
      for (final w in works) {
        w['changes'] = null;
      }
      await _band(tester, works);
      await _open(tester);
      await tester.ensureVisible(
        find.byKey(const ValueKey('work-agents-remove-all')),
      );
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('work-agents-remove-all')));
      await settle(tester);
      await tester.tapAt(const Offset(20, 20));
      await settle(tester);
      expect(_sheet, findsNothing);
      expect(_pill, findsNothing);
      expect(find.textContaining('terminado'), findsNothing);
      await endWork(tester);
    });
  });

  group('«Agentes»', () {
    // v34 «Tocar agentes» and the owner's Fold capture (1 dic): it stands
    // in the chip's place, as wide as the input, at half the screen's
    // height (T3's formSheet detent 0.5, route-options.ts:115-124), and
    // it slides up into place: it no longer grows from the chip.
    testWidgets('opens at half height in the chip\'s place, as wide as the '
        'input, without growing from it; a tap outside closes it', (
      tester,
    ) async {
      _view(tester);
      await _band(tester, tFour());
      final face = tester.getRect(
        find.byKey(const ValueKey('work-agents-pill-face')),
      );
      final band = tester.getRect(find.byKey(const ValueKey('work-chat-band')));
      await tester.tap(_pill);
      await tester.pump();
      // Halfway in: never scaled from the chip.
      await tester.pump(const Duration(milliseconds: 120));
      expect(_sheet, findsOneWidget);
      expect(
        find.ancestor(of: _sheet, matching: find.byType(Transform)),
        findsNothing,
      );
      await settle(tester);
      final sheet = tester.getRect(_sheet);
      expect(sheet.bottom, closeTo(face.bottom, 0.5));
      expect(sheet.height, closeTo(_phone.height * 0.5, 0.5));
      // The band keeps the input's own inset (unfocused, its narrowest).
      final inset = workPillMargin.left;
      expect(sheet.left, greaterThanOrEqualTo(band.left + inset - 0.5));
      expect(sheet.right, lessThanOrEqualTo(band.right - inset + 0.5));
      expect(sheet.width, closeTo(band.width - 2 * inset, 0.5));
      await tester.tapAt(const Offset(20, 20));
      await settle(tester);
      expect(_sheet, findsNothing);
      expect(_pill, findsOneWidget);
      await endWork(tester);
    });

    // ThreadDetailScreen.tsx:1711-1712: Keyboard.dismiss before the sheet.
    testWidgets('the keyboard goes before the sheet opens', (tester) async {
      _view(tester);
      final env = FakeWork();
      serve(env, tFour());
      final turns = ValueNotifier(0);
      addTearDown(turns.dispose);
      final field = FocusNode();
      addTearDown(field.dispose);
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: Column(
              children: [
                TextField(key: const ValueKey('t-field'), focusNode: field),
                const Spacer(),
                WorkChatBand(
                  connection: env.connection,
                  hub: env.hub,
                  sessions: const {chatSession},
                  session: chatSession,
                  profile: 'atlas',
                  finishedTurns: turns,
                ),
              ],
            ),
          ),
        ),
      );
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('t-field')));
      await tester.pump();
      expect(field.hasFocus, isTrue);
      await _open(tester);
      expect(_sheet, findsOneWidget);
      expect(field.hasFocus, isFalse);
      await endWork(tester);
    });

    // v30, table A: the island of the chat's own pill sheet (radius 24,
    // its chrome and line, the 32×4 handle) with card rows, no rules.
    testWidgets('the island of the chat\'s sheets, rows as cards', (
      tester,
    ) async {
      _view(tester);
      await _band(tester, tFour());
      await _open(tester);
      final chrome = HermesChrome.of(Theme.of(tester.element(_sheet)).hermes);
      final material = tester.widget<Material>(_sheet);
      final shape = material.shape! as RoundedRectangleBorder;
      expect(
        shape.borderRadius,
        BorderRadius.circular(PillMorphSurface.sheetRadius),
      );
      expect(PillMorphSurface.sheetRadius, 24);
      expect(material.color, chrome.opaque);
      expect(shape.side.color, chrome.line);
      expect(
        tester.getSize(find.byKey(const ValueKey('work-agents-handle'))),
        PillMorphSurface.handleSize,
      );
      expect(
        find.descendant(of: _sheet, matching: find.byType(Divider)),
        findsNothing,
      );
      final row = find.byKey(ValueKey('work-agents-row-$tWorkingSession'));
      expect(
        find.ancestor(of: row, matching: find.byType(HermesPanel)),
        findsOneWidget,
      );
      await endWork(tester);
    });

    testWidgets('its head follows the count', (tester) async {
      _view(tester);
      final env = await _band(tester, tFour());
      await _open(tester);
      expect(_head(tester), 'Trabajando  2 activos · 2 terminados');
      // The working one stops while the sheet is open.
      env.client.fakeEvents.add(
        ConsoleAgentsGlobalEvent('work.changed', {
          'work': tThread(tWorking, tWorkingTitle, tWorkingSession, 'stopped'),
        }),
      );
      await settle(tester);
      expect(_head(tester), 'Pide permiso  1 activo · 3 terminados');
      await endWork(tester);
    });

    testWidgets('closes with ✕ and with a drag down on its header', (
      tester,
    ) async {
      _view(tester);
      await _band(tester, tFour());
      await _open(tester);
      await tester.tap(find.byKey(const ValueKey('work-agents-close')));
      await settle(tester);
      expect(_sheet, findsNothing);
      await _open(tester);
      // Its head is the chip opened: «● Trabajando 2 activos …» (v22; it
      // said «Agentes», which screen readers still hear).
      await tester.drag(
        find.byKey(const ValueKey('work-agents-head')),
        const Offset(0, 120),
      );
      await settle(tester);
      expect(_sheet, findsNothing);
      await endWork(tester);
    });

    testWidgets('reduced motion: there at once, no scale', (tester) async {
      _view(tester);
      await _band(tester, tFour(), reduceMotion: true);
      await tester.tap(_pill);
      await tester.pump();
      await tester.pump();
      expect(_sheet, findsOneWidget);
      expect(
        find.ancestor(of: _sheet, matching: find.byType(Transform)),
        findsNothing,
      );
      await endWork(tester);
    });

    // Hoja v58 (the owner): one stop for the whole sheet, a filled 32 dp circle
    // (it was a 28 dp ring with no fill).
    testWidgets('«N activos»; one row per agent, its title once; no '
        '«Abrir el hilo»; the stop a filled 32 dp circle', (tester) async {
      _view(tester);
      await _band(tester, tFour());
      await _open(tester);
      // v22: the counts are on the head's one line.
      expect(_head(tester), contains('2 activos'));
      expect(find.text(tWorkingTitle), findsOneWidget);
      expect(find.text(tAskingTitle), findsOneWidget);
      expect(find.text('Abrir el hilo'), findsNothing);
      // Model, effort and state on the second line. L14 (the owner, 05-dic): at
      // a narrow width the effort and the agent's name give way so the
      // model is never cut; a reader always hears the whole line.
      expect(
        find.byWidgetPredicate(
          (w) => w is Text && w.semanticsLabel == 'Claude Code · Opus 5.5 · high',
        ),
        findsWidgets,
      );
      expect(find.textContaining('Opus 5.5 · '), findsWidgets);
      expect(find.text('Trabajando'), findsOneWidget);
      // What it does, in words, never the raw tool.
      expect(
        find.text('Claude Code está leyendo work_agent_rows.dart'),
        findsOneWidget,
      );
      final circle = find.descendant(
        of: find.byKey(const ValueKey('work-agents-stop-$tWorkingSession')),
        matching: find.byKey(const ValueKey('hermes-stop-circle')),
      );
      expect(tester.getSize(circle), const Size(32, 32));
      expect(tester.widget<Material>(circle).color!.a, greaterThan(0));
      // Negative: no ring with no fill any more.
      expect(find.byKey(const ValueKey('work-agents-stop-ring')), findsNothing);
      // Touched at 48 dp.
      expect(
        tester.getSize(
          find.byKey(const ValueKey('work-agents-stop-$tWorkingSession')),
        ),
        const Size(48, 48),
      );
      // The stop never narrows another row: every agent row is as wide.
      final widths = {
        for (final id in [tWorkingSession, tAskingSession])
          tester.getSize(find.byKey(ValueKey('work-agents-row-$id'))).width,
      };
      expect(widths, hasLength(1));
      await endWork(tester);
    });

    testWidgets('read-only: no stop', (tester) async {
      _view(tester);
      await _band(tester, tFour(), readOnly: true);
      await _open(tester);
      expect(
        find.byKey(const ValueKey('work-agents-stop-$tWorkingSession')),
        findsNothing,
      );
      await endWork(tester);
    });

    // The owner (1 dic, capture of 14054 and REFERENCIA-capsula-jose.jpg):
    // one card per agent; its helpers are not in the sheet any more
    // (work_agents_sheet.dart:523-526 drew them as a tree), they are in
    // the agent's own chat, grouped as T3 does.
    testWidgets('one card per agent: its helpers are not in the sheet', (
      tester,
    ) async {
      _view(tester);
      final env = await _band(tester, [workingRow()]);
      env.client.answers['session.resume'] = tResumeWithSteps;
      await _open(tester);
      expect(
        find.byKey(
          const ValueKey('work-agents-row-cas_C0deAAAAAAAAAAAAAAAAAA'),
        ),
        findsOneWidget,
      );
      for (final id in const [
        'toolu_01BuscarSesion00000001',
        tHelper,
        'sa-0-1a2b3c4d',
      ]) {
        expect(
          find.byKey(ValueKey('work-agents-row-$id')),
          findsNothing,
          reason: id,
        );
      }
      expect(find.text('Listo'), findsNothing);
      // Still the agent's card, with its stop.
      expect(
        find.ancestor(
          of: find.byKey(
            const ValueKey('work-agents-row-cas_C0deAAAAAAAAAAAAAAAAAA'),
          ),
          matching: find.byType(HermesPanel),
        ),
        findsOneWidget,
      );
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await endWork(tester);
    });

    // R2: an ended agent is reopened from «Terminados».
    testWidgets('an ended agent opens its chat from «Terminados»', (
      tester,
    ) async {
      _view(tester);
      final entered = <(String, String?)>[];
      debugWorkAgentChatOpener = (work, session, helper) =>
          entered.add((work, session));
      addTearDown(() => debugWorkAgentChatOpener = null);
      await _band(tester, tFour());
      await _open(tester);
      await tester.tap(find.byKey(const ValueKey('work-agents-ended')));
      await settle(tester);
      final row = find.byKey(const ValueKey('work-agents-row-$tDoneSession'));
      await tester.ensureVisible(row);
      await settle(tester);
      await tester.tap(row);
      await settle(tester);
      expect(entered, [(tDone, tDoneSession)]);
      await endWork(tester);
    });

    testWidgets('ended: folded into «Terminados», faded, never filled', (
      tester,
    ) async {
      _view(tester);
      await _band(tester, tFour());
      await _open(tester);
      expect(find.text('Terminados · 2'), findsOneWidget);
      expect(find.text(tStoppedTitle), findsNothing);
      await tester.tap(find.byKey(const ValueKey('work-agents-ended')));
      await settle(tester);
      for (final (id, title) in const [
        (tStoppedSession, tStoppedTitle),
        (tDoneSession, tDoneTitle),
      ]) {
        expect(find.text(title), findsOneWidget);
        final row = find.byKey(ValueKey('work-agents-row-$id'));
        expect(_fills(tester, row), isEmpty, reason: title);
        expect(
          tester
              .widget<Opacity>(find.byKey(ValueKey('work-agents-info-$id')))
              .opacity,
          lessThan(1),
        );
        expect(find.byKey(ValueKey('work-agents-stop-$id')), findsNothing);
      }
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      // An active one is not faded.
      expect(
        tester
            .widget<Opacity>(
              find.byKey(const ValueKey('work-agents-info-$tWorkingSession')),
            )
            .opacity,
        1,
      );
      await endWork(tester);
    });

    testWidgets('«Quitar» hides an ended one here, kept after reopening, '
        'with no RPC; an active one cannot be hidden', (tester) async {
      _view(tester);
      final env = await _band(tester, tFour());
      await _open(tester);
      await tester.tap(find.byKey(const ValueKey('work-agents-ended')));
      await settle(tester);
      final before = env.client.calls.map((c) => c.$1).toSet();
      // The active rows cannot slide away.
      for (final id in [tWorkingSession, tAskingSession]) {
        expect(
          find.ancestor(
            of: find.byKey(ValueKey('work-agents-row-$id')),
            matching: find.byType(Dismissible),
          ),
          findsNothing,
        );
      }
      // The sheet is half the screen: the list scrolls to the row.
      await tester.ensureVisible(
        find.byKey(const ValueKey('work-agents-row-$tStoppedSession')),
      );
      await settle(tester);
      await tester.drag(
        find.byKey(const ValueKey('work-agents-row-$tStoppedSession')),
        const Offset(-500, 0),
      );
      await settle(tester);
      expect(find.text(tStoppedTitle), findsNothing);
      expect(find.text('Terminados · 1'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('work_agents_hidden_v1:c1'), [
        '$tStopped:$tStoppedSession',
      ]);
      // «Quitar todos»: the rest of the ended ones; the active stay.
      await tester.ensureVisible(
        find.byKey(const ValueKey('work-agents-remove-all')),
      );
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('work-agents-remove-all')));
      await settle(tester);
      expect(find.byKey(const ValueKey('work-agents-ended')), findsNothing);
      expect(find.text(tWorkingTitle), findsOneWidget);
      expect(find.text(tAskingTitle), findsOneWidget);
      expect(prefs.getStringList('work_agents_hidden_v1:c1'), hasLength(2));
      // Nothing was asked of the server: no archive, no delete, no stop.
      final after = env.client.calls.map((c) => c.$1).toSet();
      expect(after.difference(before), isEmpty);
      expect(env.client.sent('work.archive'), isEmpty);
      // Reopened: still hidden.
      await tester.tap(find.byKey(const ValueKey('work-agents-close')));
      await settle(tester);
      await _open(tester);
      expect(find.byKey(const ValueKey('work-agents-ended')), findsNothing);
      await endWork(tester);
    });
  });

  group('the chat where the profile delegated', () {
    Future<void> line(
      WidgetTester tester,
      List<Map<String, dynamic>> works,
    ) async {
      final env = FakeWork();
      serve(env, works);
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
              workIds: [for (final w in works) w['id'] as String],
            ),
          ),
        ),
      );
      await settle(tester);
    }

    testWidgets('one quiet line «Trabajando N», no card', (tester) async {
      _view(tester);
      await line(tester, tFour());
      expect(find.byKey(const ValueKey('work-chat-line')), findsOneWidget);
      expect(find.text('Trabajando 2 min'), findsOneWidget);
      expect(find.text(tWorkingTitle), findsNothing);
      expect(find.byKey(const ValueKey('work-agents-sheet')), findsNothing);
      await endWork(tester);
    });

    testWidgets('only waiting: «Esperando a los agentes»', (tester) async {
      _view(tester);
      await line(tester, [
        tThread(tAsking, tAskingTitle, tAskingSession, 'asking'),
      ]);
      expect(find.text('Esperando a los agentes'), findsOneWidget);
      await endWork(tester);
    });

    testWidgets('all ended: nothing', (tester) async {
      _view(tester);
      await line(tester, tEnded());
      expect(find.byKey(const ValueKey('work-chat-line')), findsNothing);
      await endWork(tester);
    });
  });
}
