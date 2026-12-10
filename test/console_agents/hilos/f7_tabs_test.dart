// F7 (owner, 29 nov; mocks 08, 09, 10 and rediseno-v17-limites): the
// thread's panes on ONE screen with tabs «Cambios | Uso» (no «Vista
// previa» nor «Equipo» since the owner's 30 nov) under the thread's name;
// «Cambios» without «Nota al guardar» nor PR/Issues, the one panel on the
// thread's copy (v31, G1) with its «Guardar» (owner, 30 nov) and each
// file's diff on its own screen; «Uso» with «Límites» (what is left) and
// «Tokens».
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_changes_panel.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_panes.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_scope.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_thread_controller.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_usage_view.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/design/tokens.dart';
import 'package:hermes_android/core/models/git_review.dart';
import 'package:hermes_android/core/usage/usage_analytics.dart'
    show formatCompactCount;
import 'package:hermes_android/core/widgets/hermes_premium_ui.dart'
    show HermesSegmentedControl;
import 'package:hermes_android/core/work_hermes/work_git_copy.dart'
    show debugWorkChangesGateway;
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_git_hub_gateway.dart';
import '../support/fake_console_agents_server.dart';
import '../support/hilos_redesign_support.dart' show loadAppFonts;
import '../support/work_fake_client.dart';
import 'p_panes_support.dart';

final Strings _s = StringsEs();

/// The fixture's window resets at this second (27 Nov 2026 19:50 UTC).
const _resetsAt = 1795809000;

Finder _key(String key) => find.byKey(ValueKey(key));

void _phone(WidgetTester tester, {Size size = const Size(412, 915)}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// The panes' screen of the fixtures' running thread, remembering which
/// pane its ⋯ asked for.
class _Host extends StatefulWidget {
  const _Host({required this.env, required this.pane, required this.opened});

  final FakeWork env;
  final WorkPane pane;
  final List<WorkPane> opened;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late final WorkFeed _feed = WorkFeed.acquire(
    widget.env.connection,
    hub: widget.env.hub,
  );
  late final WorkThreadController _controller = WorkThreadController(
    feed: _feed,
    workId: pWorkId,
  );
  late final WorkScope _scope = WorkScope(
    connection: widget.env.connection,
    controller: _controller,
    hub: widget.env.hub,
    openPane: (_, pane) => widget.opened.add(pane),
    openAgent: (_, _) {},
  );

  @override
  void dispose() {
    _controller.dispose();
    _feed.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_feed, _controller]),
    builder: (context, _) =>
        _feed.state != WorkFeedState.ready || _controller.work == null
        ? const SizedBox.shrink()
        : WorkPaneScreen(scope: _scope, pane: widget.pane),
  );
}

Future<(FakeWork, List<WorkPane>)> _open(
  WidgetTester tester,
  WorkPane pane, {
  void Function(FakeWork env)? prepare,
  Size size = const Size(412, 915),
  bool readOnly = false,
  double textScale = 1,
}) async {
  _phone(tester, size: size);
  final env = FakeWork(readOnly: readOnly);
  prepare?.call(env);
  final opened = <WorkPane>[];
  await tester.pumpWidget(
    workApp(
      _Host(env: env, pane: pane, opened: opened),
      textScale: textScale,
    ),
  );
  await settle(tester);
  await settle(tester);
  return (env, opened);
}

/// The mock's two files, the first with its diff.
FakeGitHubGateway _git() {
  final git = pUseGit(
    files: const [
      GitReviewFile(path: 'src/login.dart', added: 22, removed: 4),
      GitReviewFile(path: 'src/tema.dart', added: 9, removed: 2),
    ],
  );
  git.diffs['src/login.dart'] = parseGitDiff(
    '@@ -1,2 +1,3 @@ validar sesión\n'
    "-final t = prefs.getString('tk');\n"
    "+final t = await store.read('token');\n"
    '+if (t == null) return Login.vacio;\n',
  );
  return git;
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() {
    debugWorkChangesGateway = null;
    debugWorkUsageNow = null;
    WorkFeed.disposeShared();
  });

  group('one screen with tabs', () {
    testWidgets('two tabs in one segmented control; a pane opens its tab', (
      tester,
    ) async {
      _git();
      final (env, _) = await _open(tester, WorkPane.usage);
      expect(tester.takeException(), isNull);
      expect(
        find.byWidgetPredicate((w) => w is HermesSegmentedControl<WorkPane>),
        findsOneWidget,
      );
      for (final pane in ['changes', 'usage']) {
        expect(_key('work-pane-tab-$pane'), findsOneWidget, reason: pane);
      }
      expect(_key('work-pane-tab-preview'), findsNothing);
      expect(_key('work-pane-tab-team'), findsNothing);
      final tabs = tester.widget<HermesSegmentedControl<WorkPane>>(
        find.byWidgetPredicate((w) => w is HermesSegmentedControl<WorkPane>),
      );
      expect(tabs.value, WorkPane.usage);
      // Only the open tab is built: «Cambios» reads nothing yet.
      expect(find.byType(WorkChangesPanel), findsNothing);
      // Another tab is the same screen: nothing is pushed.
      await tester.tap(_key('work-pane-tab-changes'));
      await settle(tester);
      expect(find.byType(WorkChangesPanel), findsOneWidget);
      expect(find.byType(WorkPanesScreen), findsOneWidget);
      expect(env.client.sent('usage.get'), hasLength(1));
      // And back: «Uso» kept what it read.
      await tester.tap(_key('work-pane-tab-usage'));
      await settle(tester);
      expect(env.client.sent('usage.get'), hasLength(1));
      await endWork(tester);
    });

    testWidgets('⋯ has the terminal and the files', (tester) async {
      final (_, opened) = await _open(tester, WorkPane.usage);
      await tester.tap(_key('work-panes-more'));
      await settle(tester);
      await tester.tap(_key('work-panes-files'));
      await settle(tester);
      expect(opened, [WorkPane.files]);
      await endWork(tester);
    });

    test('the terminal and the files keep their own screens', () {
      expect(workTabbedPanes, [
        WorkPane.changes,
        WorkPane.usage,
      ]);
      expect(workTabbedPanes, isNot(contains(WorkPane.terminal)));
      expect(workTabbedPanes, isNot(contains(WorkPane.files)));
    });

    testWidgets('beside the thread (Fold): the same tabs', (tester) async {
      _phone(tester, size: const Size(1020, 770));
      final env = FakeWork();
      await tester.pumpWidget(
        workApp(
          WorkScreen(
            connection: env.connection,
            workId: pWorkId,
            hub: env.hub,
            initialPane: WorkPane.usage,
          ),
        ),
      );
      await settle(tester);
      await settle(tester);
      final side = find.byType(WorkPaneBody);
      expect(side, findsOneWidget);
      expect(
        find.descendant(of: side, matching: _key('work-pane-tabs')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: side, matching: _key('work-panes-title')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await endWork(tester);
    });
  });

  for (final scale in [1.6, 2.0]) {
    testWidgets('the two tabs fit at 360 dp, text ×$scale', (tester) async {
      final handle = tester.ensureSemantics();
      await _open(
        tester,
        WorkPane.usage,
        size: const Size(360, 780),
        textScale: scale,
      );
      expect(tester.takeException(), isNull);
      for (final pane in ['changes', 'usage']) {
        final segment = tester.getRect(_key('work-pane-tab-$pane'));
        expect(segment.height, greaterThanOrEqualTo(HermesSpace.tap));
      }
      // The control stays inside the screen (with the reader's large text
      // its segments scroll sideways, as every segmented control does).
      final control = tester.getRect(_key('work-pane-tabs'));
      expect(control.left, greaterThanOrEqualTo(0));
      expect(control.right, lessThanOrEqualTo(360));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      handle.dispose();
      await endWork(tester);
    });
  }

  group('«Cambios» (mock 08)', () {
    testWidgets('no note nor PR/Issues; «Guardar»; each file\'s diff', (
      tester,
    ) async {
      _git();
      await _open(tester, WorkPane.changes);
      expect(tester.takeException(), isNull);
      expect(find.byType(WorkChangesPanel), findsOneWidget);
      expect(find.text(_s.hilSaveNote), findsNothing);
      expect(_key('work-save-note'), findsNothing);
      expect(find.text(_s.hilTabPrs), findsNothing);
      expect(find.text(_s.hilTabIssues), findsNothing);
      // The copy's count of files.
      expect(
        tester.widget<Text>(_key('ght-file-count')).data,
        _s.ghtFileCount(2),
      );
      // Owner, 30 Nov: the thread's «Cambios» keeps «Guardar» (its
      // commit bar), so no line says the agent saves; no «Descartar» for
      // all, «Pedir cambios» nor «Subir».
      expect(_key('git-commit-bar'), findsOneWidget);
      expect(_key('git-agent-saves'), findsNothing);
      expect(find.text(_s.cmbAgentSaves), findsNothing);
      for (final key in [
        'work-save',
        'work-discard',
        'work-ask-changes',
        'work-push',
        'p-changes-actions',
        'ght-ship-row',
      ]) {
        expect(_key(key), findsNothing, reason: key);
      }
      // Each file with its counts; its diff opens on a tap.
      expect(_key('git-file-src/tema.dart'), findsOneWidget);
      expect(_key('git-diff-screen'), findsNothing);
      await tester.tap(_key('git-file-src/login.dart'));
      await settle(tester);
      expect(_key('git-diff-screen'), findsOneWidget);
      expect(find.textContaining('validar sesión'), findsOneWidget);
      expect(find.text("final t = await store.read('token');"), findsOne);
      expect(find.text("final t = prefs.getString('tk');"), findsOne);
      // Closed again with its back.
      await tester.tap(_key('git-diff-back'));
      await settle(tester);
      expect(_key('git-diff-screen'), findsNothing);
      expect(_key('git-file-src/login.dart'), findsOneWidget);
      await endWork(tester);
    });

    testWidgets('without a diff from the server: says so, draws none', (
      tester,
    ) async {
      _git();
      await _open(tester, WorkPane.changes);
      await tester.tap(_key('git-file-src/tema.dart'));
      await settle(tester);
      expect(
        find.descendant(
          of: _key('git-diff-empty'),
          matching: find.text(_s.gitNoDiff),
        ),
        findsOneWidget,
      );
      expect(_key('git-diff-lines'), findsNothing);
      await endWork(tester);
    });

    // Owner, 30 Nov: «Guardar» is offered, and nothing is saved until it
    // is used.
    testWidgets('opening it neither stages nor commits', (tester) async {
      final git = pUseGit(
        files: const [
          GitReviewFile(path: 'a.dart', added: 1, staged: true),
          GitReviewFile(path: 'b.dart', added: 2),
        ],
      );
      await _open(tester, WorkPane.changes);
      expect(_key('git-commit-bar'), findsOneWidget);
      expect(git.calls, isNot(contains('stage-all')));
      expect(git.calls, isNot(contains('commit')));
      expect(git.commits, isEmpty);
      await endWork(tester);
    });

    testWidgets('«Descartar este archivo» only after a yes', (tester) async {
      final git = _git();
      await _open(tester, WorkPane.changes);
      Future<void> discard() async {
        final menu = _key('ght-file-menu-src/login.dart');
        await tester.ensureVisible(menu);
        await tester.tap(menu);
        await settle(tester);
        await tester.tap(_key('ght-file-discard-src/login.dart'));
        await settle(tester);
      }

      await discard();
      await tester.tap(find.text(_s.commonCancel));
      await settle(tester);
      expect(git.calls.where((c) => c.startsWith('revert')), isEmpty);
      expect(_key('git-file-src/login.dart'), findsOneWidget);
      await discard();
      await tester.tap(_key('hermes-confirm-dialog-confirm'));
      await settle(tester);
      expect(git.calls, contains('revert:src/login.dart'));
      expect(_key('git-file-src/login.dart'), findsNothing);
      await endWork(tester);
    });

    testWidgets('read-only: the diff, no write', (tester) async {
      _git();
      await _open(tester, WorkPane.changes, readOnly: true);
      expect(_key('git-file-src/login.dart'), findsOneWidget);
      expect(_key('ght-file-menu-src/login.dart'), findsNothing);
      expect(_key('ght-stage-all'), findsNothing);
      expect(_key('git-commit-bar'), findsNothing);
      for (final key in ['work-save', 'work-discard', 'work-ask-changes']) {
        expect(_key(key), findsNothing, reason: key);
      }
      await tester.tap(_key('git-file-src/login.dart'));
      await settle(tester);
      expect(_key('git-diff-screen'), findsOneWidget);
      expect(find.text("final t = await store.read('token');"), findsOne);
      expect(_key('git-diff-menu'), findsNothing);
      await endWork(tester);
    });
  });

  group('«Uso» (mock 09)', () {
    void windows(FakeWork env, Map<String, dynamic> windows) =>
        env.client.answers['usage.get'] = (_) {
          final result = FakeConsoleAgentsServer.resultOf('usage.get');
          for (final list in [result['agents'], result['accounts']]) {
            ((list as List).first as Map)['windows'] = windows;
          }
          return result;
        };

    testWidgets('Límites: what is left, the countdown, the renewal', (
      tester,
    ) async {
      debugWorkUsageNow = () => DateTime.fromMillisecondsSinceEpoch(
        _resetsAt * 1000,
      ).subtract(const Duration(hours: 3, minutes: 12));
      await _open(tester, WorkPane.usage);
      expect(tester.takeException(), isNull);
      // 38 % used: «62 % te queda», the figure large.
      final left = tester.widget<Text>(_key('p-usage-window-left'));
      expect(left.textSpan!.toPlainText(), _s.hilTabLeftOf(62));
      final figure = (left.textSpan! as TextSpan).children!
          .cast<TextSpan>()
          .firstWhere((t) => t.text == _s.hilPanePercent(62));
      expect(figure.style!.fontSize, greaterThan(HermesType.titleSize));
      expect(find.text('↻ ${_s.hilTabResetIn('3 h 12 min')}'), findsOneWidget);
      final context = tester.element(find.byType(WorkUsageView));
      final at = DateTime.fromMillisecondsSinceEpoch(
        _resetsAt * 1000,
      ).toLocal();
      final time = MaterialLocalizations.of(context).formatTimeOfDay(
        TimeOfDay.fromDateTime(at),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
      );
      expect(find.text(_s.hilTabRenewsAt(time)), findsOneWidget);
      // Its account in the slot of the plan's name (not published).
      expect(
        find.descendant(
          of: _key('work-usage-limits-claude-trabajo'),
          matching: find.text('trabajo'),
        ),
        findsOneWidget,
      );
      // The server gives no context of the thread: nothing is drawn.
      expect(find.textContaining('75k'), findsNothing);
      expect(
        find.textContaining(RegExp('contexto', caseSensitive: false)),
        findsNothing,
      );
      // Codex publishes none: one line.
      expect(
        find.descendant(
          of: _key('work-usage-codex'),
          matching: find.text(_s.hilTabNoLimits),
        ),
        findsOneWidget,
      );
      await endWork(tester);
    });

    testWidgets('the pace only when it can be told', (tester) async {
      final now = DateTime.fromMillisecondsSinceEpoch(_resetsAt * 1000);
      debugWorkUsageNow = () => now;
      await _open(
        tester,
        WorkPane.usage,
        prepare: (env) => windows(env, {
          // 2 of 7 days gone, 60 % used: too fast.
          'seven_day': {'used_percent': 60, 'resets_at': _resetsAt + 86400 * 5},
          // A month has no one length: no sentence.
          'monthly': {'used_percent': 10, 'resets_at': _resetsAt + 86400 * 9},
        }),
      );
      expect(find.text(_s.hilTabPaceFast), findsOneWidget);
      expect(find.text(_s.hilTabPaceGood), findsNothing);
      expect(_key('p-usage-window-sentence'), findsOneWidget);
      // Beyond a day: the weekday and the time.
      expect(find.textContaining('↻ '), findsNWidgets(2));
      await endWork(tester);
    });

    test('workUsageOnPace', () {
      final now = DateTime.fromMillisecondsSinceEpoch(_resetsAt * 1000);
      AgentUsageWindow w(String name, double? used, double? reset) =>
          AgentUsageWindow(name, usedPercent: used, resetsAt: reset);
      final in2h = (_resetsAt + 7200).toDouble();
      // 3 of 5 hours gone.
      expect(workUsageOnPace(w('five_hour', 50, in2h), now), isTrue);
      expect(workUsageOnPace(w('five_hour', 70, in2h), now), isFalse);
      expect(workUsageOnPace(w('five_hour', null, in2h), now), isNull);
      expect(workUsageOnPace(w('five_hour', 50, null), now), isNull);
      expect(workUsageOnPace(w('burst_limit', 50, in2h), now), isNull);
      expect(
        workUsageOnPace(w('five_hour', 50, (_resetsAt - 60).toDouble()), now),
        isNull,
      );
    });

    testWidgets('Tokens: total, split, «No lo publica», Atlas and the note', (
      tester,
    ) async {
      await _open(tester, WorkPane.usage, size: const Size(412, 1400));
      await tester.tap(_key('work-usage-tab-tokens'));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(
        tester.widget<Text>(_key('work-usage-total-claude')).data,
        formatCompactCount(182000 + 9400),
      );
      expect(
        find.descendant(
          of: _key('work-usage-split-claude'),
          matching: find.text(
            [182000, 9400, 150000].map(formatCompactCount).join(' · '),
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _key('work-usage-codex'),
          matching: find.text(_s.hilTabNotPublished),
        ),
        findsOneWidget,
      );
      expect(_key('work-usage-bot'), findsOneWidget);
      expect(find.text(_s.hilUsageBot('Atlas')), findsOneWidget);
      // Claude publishes no cost: the note says it, no «0».
      expect(find.text(_s.hilTabCostNote), findsOneWidget);
      expect(find.text('0'), findsNothing);
      await endWork(tester);
    });
  });
}
