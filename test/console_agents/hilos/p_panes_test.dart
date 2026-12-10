// Family P: the thread's panes (Cambios, Uso) at one
// scale (S2 g–j, fold-01, fold-02), on one screen with tabs since 29 nov
// (F7): the thread's name in the header, one segmented control, «Cambios»
// as the one panel on the thread's copy (v31, G1) with its «Guardar»,
// «Uso» that says its windows in words and an agent that publishes
// nothing once.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_changes_panel.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_panes.dart'
    show WorkPaneBody;
import 'package:hermes_android/core/console_agents/ui/work/work_scope.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_usage_view.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/design/tokens.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/hermes_premium_ui.dart'
    show HermesSegmentedControl;
import 'package:hermes_android/core/widgets/pill_morph.dart'
    show PillMorphSurface;
import 'package:hermes_android/core/work_hermes/work_git_copy.dart'
    show debugWorkChangesGateway;
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_console_agents_server.dart';
import '../support/hilos_redesign_support.dart' show loadAppFonts;
import '../support/work_fake_client.dart';
import 'p_panes_support.dart';

final Strings _s = StringsEs();

const _phone = Size(412, 915);
const _fold = Size(1020, 770);

/// The fixture's window resets at this second (27 Nov 2026 19:50 UTC).
const _resetsAt = 1795809000;

void _size(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<FakeWork> _open(
  WidgetTester tester,
  WorkPane pane, {
  Size size = _phone,
  void Function(FakeWork env)? prepare,
}) async {
  _size(tester, size);
  final env = FakeWork();
  prepare?.call(env);
  if (pane == WorkPane.changes) pUseGit();
  await tester.pumpWidget(workApp(PPaneHost(env: env, pane: pane)));
  await settle(tester);
  await settle(tester);
  return env;
}

Finder _key(String key) => find.byKey(ValueKey(key));

void main() {
  // The app's own fonts: the rows are measured as the phone draws them.
  setUpAll(loadAppFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() {
    debugWorkChangesGateway = null;
    debugWorkUsageNow = null;
    WorkFeed.disposeShared();
  });

  group('the header', () {
    for (final pane in [WorkPane.changes, WorkPane.usage]) {
      // Owner, 30 nov: the thread's name, no faces; the pane is the tab of
      // the one segmented control.
      testWidgets('«${pane.name}»: the thread\'s name, its tab chosen', (
        tester,
      ) async {
        await _open(tester, pane);
        // The frame of the chat's sheets: no Material bar, a grip, the
        // name and a close button in a rounded, opaque, lined frame.
        expect(find.byType(AppBar), findsNothing);
        final head = _key('work-panes-head');
        expect(head, findsOneWidget);
        expect(
          find.descendant(of: head, matching: _key('work-panes-title')),
          findsOneWidget,
        );
        expect(tester.getSize(_key('work-panes-handle')), const Size(32, 4));
        expect(
          find.descendant(of: head, matching: _key('work-panes-close')),
          findsOneWidget,
        );
        final frame = tester.widget<Material>(_key('work-panes-frame'));
        final chrome = HermesChrome.of(Theme.of(tester.element(head)).hermes);
        expect(frame.color, chrome.opaque);
        final shape = frame.shape! as RoundedRectangleBorder;
        expect(shape.side.color, chrome.line);
        expect(
          shape.borderRadius,
          BorderRadius.circular(PillMorphSurface.sheetRadius),
        );
        expect(_key('work-faces'), findsNothing);
        final tabs = tester.widget<HermesSegmentedControl<WorkPane>>(
          find.byWidgetPredicate((w) => w is HermesSegmentedControl<WorkPane>),
        );
        expect(tabs.value, pane);
        expect(tester.takeException(), isNull);
        await endWork(tester);
      });
    }
  });

  group('«Cambios» (fold-01, mock 08)', () {
    for (final (name, size) in [('412', _phone), ('Fold', _fold)]) {
      testWidgets('one segmented control (the tabs), the files\' card, '
          '«Guardar» under it ($name)', (tester) async {
        await _open(tester, WorkPane.changes, size: size);
        expect(tester.takeException(), isNull);
        // The one panel (v31, G1) on the thread's copy.
        expect(find.byType(WorkChangesPanel), findsOneWidget);
        // The screen's tabs are its one segmented control: no «Cambios |
        // PR | Issues», no second one for the scope, no «Nota al guardar».
        expect(
          find.byWidgetPredicate((w) => w is HermesSegmentedControl),
          findsOneWidget,
        );
        expect(_key('work-cambios-tabs'), findsNothing);
        expect(_key('work-save-note'), findsNothing);
        expect(find.text(_s.hilSaveNote), findsNothing);
        // Owner, 30 Nov: the thread's «Cambios» keeps «Guardar» (its
        // commit bar), so no line says the agent saves; no other buttons.
        expect(_key('p-changes-actions'), findsNothing);
        expect(_key('git-agent-saves'), findsNothing);
        expect(find.text(_s.cmbAgentSaves), findsNothing);
        final bar = tester.getRect(_key('git-commit-bar'));
        // The card is as tall as its rows: no empty box under them.
        final card = tester.getRect(_key('git-files-card'));
        expect(card.height, lessThan(260));
        expect(card.bottom, lessThan(bar.top));
        // Its files, by name.
        expect(find.text('work_fake_client.dart'), findsOneWidget);
        expect(find.text('segundo_nivel_capture_test.dart'), findsOneWidget);
        await endWork(tester);
      });
    }

    for (final scale in [1.0, 1.6]) {
      testWidgets('meets the tap target guideline, text ×$scale', (
        tester,
      ) async {
        final handle = tester.ensureSemantics();
        _size(tester, _phone);
        final env = FakeWork();
        pUseGit();
        await tester.pumpWidget(
          workApp(
            PPaneHost(env: env, pane: WorkPane.changes),
            textScale: scale,
          ),
        );
        await settle(tester);
        await settle(tester);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        handle.dispose();
        await endWork(tester);
      });
    }
  });

  group('«Uso» (S2 j, mock 09)', () {
    testWidgets('five_hour: what is left, its countdown and its renewal', (
      tester,
    ) async {
      debugWorkUsageNow = () => DateTime.fromMillisecondsSinceEpoch(
        _resetsAt * 1000,
      ).subtract(const Duration(hours: 2));
      await _open(tester, WorkPane.usage);
      expect(tester.takeException(), isNull);
      expect(find.textContaining('five_hour'), findsNothing);
      expect(find.text(_s.hilTabWindow5h), findsOneWidget);
      // 38 % used: 62 % left.
      expect(
        find.text(_s.hilTabLeftOf(62), findRichText: true),
        findsOneWidget,
      );
      expect(find.text('↻ ${_s.hilTabResetIn('2 h')}'), findsOneWidget);
      expect(_key('p-usage-window-bar'), findsOneWidget);
      expect(
        tester
            .widget<LinearProgressIndicator>(_key('p-usage-window-bar'))
            .value,
        closeTo(0.62, 0.001),
      );
      // Under the account it ran as (§10.20), never twice.
      expect(_key('p-usage-window-claude-trabajo-five_hour'), findsOneWidget);
      await endWork(tester);
    });

    testWidgets('an agent that publishes nothing says it once', (tester) async {
      await _open(tester, WorkPane.usage);
      // Codex publishes nothing: one line, no four «sin publicar».
      expect(
        find.descendant(
          of: _key('work-usage-codex'),
          matching: find.text(_s.hilTabNoLimits),
        ),
        findsOneWidget,
      );
      expect(find.text(_s.hilUsageUnpublished), findsNothing);
      expect(find.text('0'), findsNothing);
      await endWork(tester);
    });

    testWidgets('with helpers: one line a node, never a zero', (tester) async {
      await _open(
        tester,
        WorkPane.usage,
        size: const Size(412, 2600),
        prepare: pUseUsageTree,
      );
      await tester.tap(_key('work-usage-tab-tokens'));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(_key('work-usage-tree'), findsOneWidget);
      expect(find.text('0'), findsNothing);
      // Codex's own row in the tree publishes nothing: said once.
      final codex = _key('work-usage-node-cas_Rev1ewAAAAAAAAAAAAAAAA');
      final texts = tester
          .widgetList<Text>(
            find.descendant(of: codex, matching: find.byType(Text)),
          )
          .map((t) => t.data)
          .toList();
      expect(texts, hasLength(2));
      expect(texts.last, _s.hilUsageNone);
      // Every node: a title and one line.
      for (final node in tester.widgetList<Padding>(
        find.byWidgetPredicate(
          (w) =>
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith('work-usage-node-'),
        ),
      )) {
        final lines = find.descendant(
          of: find.byWidget(node),
          matching: find.byType(Text),
        );
        expect(lines.evaluate().length, lessThanOrEqualTo(3));
      }
      await endWork(tester);
    });

    testWidgets('the tightest window first; past 80 % a warning', (
      tester,
    ) async {
      debugWorkUsageNow = () =>
          DateTime.fromMillisecondsSinceEpoch(_resetsAt * 1000);
      await _open(
        tester,
        WorkPane.usage,
        prepare: (env) => env.client.answers['usage.get'] = (_) {
          final result = FakeConsoleAgentsServer.resultOf('usage.get');
          final claude = (result['agents'] as List).first as Map;
          claude['windows'] = {
            'seven_day': {
              'used_percent': 40,
              'resets_at': _resetsAt + 86400 * 3,
            },
            'five_hour': {'used_percent': 92, 'resets_at': _resetsAt + 2700},
            'burst_limit': {'used_percent': null},
          };
          result.remove('accounts');
          return result;
        },
      );
      expect(tester.takeException(), isNull);
      final names = [_s.hilTabWindow5h, _s.hilPaneWindowWeek, 'Burst limit'];
      final tops = [
        for (final name in names) tester.getTopLeft(find.text(name)).dy,
      ];
      expect(tops[0], lessThan(tops[1]));
      expect(tops[1], lessThan(tops[2]));
      expect(find.byIcon(HIcons.warning_amber_rounded), findsOneWidget);
      expect(find.text('↻ ${_s.hilTabResetIn('45 min')}'), findsOneWidget);
      // The week: 40 % used with 4 of its 7 days gone keeps the pace.
      expect(find.text(_s.hilTabPaceGood), findsOneWidget);
      // A window with nothing published reads «sin datos», never zero.
      expect(find.text(_s.hilPaneNoData), findsOneWidget);
      await endWork(tester);
    });

    testWidgets('window keys are said in words, never raw', (tester) async {
      await tester.pumpWidget(
        workApp(
          Builder(
            builder: (context) {
              final s = Strings.of(context);
              expect(workUsageWindowName(s, 'five_hour'), 'Ventana de 5 h');
              expect(workUsageWindowName(s, 'seven_day'), 'Semana');
              expect(workUsageWindowName(s, 'seven_day_opus'), 'Semana (Opus)');
              expect(
                workUsageWindowName(s, 'seven_day_sonnet'),
                'Semana (Sonnet)',
              );
              expect(workUsageWindowName(s, 'weekly_all'), 'Semana');
              expect(workUsageWindowName(s, 'daily'), 'Día');
              expect(workUsageWindowName(s, 'monthly'), 'Mes');
              expect(workUsageWindowName(s, '8_hour'), 'Ventana de 8 h');
              expect(workUsageWindowName(s, 'burst_limit'), 'Burst limit');
              for (final key in ['five_hour', 'seven_day_opus', 'x_y_z']) {
                expect(workUsageWindowName(s, key), isNot(contains('_')));
              }
              return const SizedBox();
            },
          ),
        ),
      );
    });
  });

  group('the Fold open (≈1020×770): beside the thread', () {
    for (final pane in [WorkPane.changes, WorkPane.usage]) {
      testWidgets('«${pane.name}» fits its column', (tester) async {
        _size(tester, _fold);
        final env = FakeWork();
        if (pane == WorkPane.changes) pUseGit();
        await tester.pumpWidget(
          workApp(
            WorkScreen(
              connection: env.connection,
              workId: pWorkId,
              hub: env.hub,
              initialPane: pane,
            ),
          ),
        );
        await settle(tester);
        await settle(tester);
        expect(find.byType(WorkPaneBody), findsOneWidget);
        expect(tester.takeException(), isNull);
        await endWork(tester);
      });
    }
  });
}
