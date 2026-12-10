// The Pixel 9 Pro smoke test of «Hilos» (28 Nov, screenshots 11–27 in
// /var/tmp/pixel-hilos): the thread's «Cambios» had no room left for its
// files, said nothing about where a save went, called a folder without a
// GitHub remote «not a git repository», showed raw backticks, and the add
// host dialog's fields touched. Each at that phone's size (960×2142 px at
// 2.625), and the Fold's wide layout too.
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_models.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/agent_file_changes.dart';
import 'package:hermes_android/core/console_agents/ui/agent_permission_card.dart';
import 'package:hermes_android/core/console_agents/ui/agents_texts.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_actions.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_changes_panel.dart'
    show WorkChangesPanel;
import 'package:hermes_android/core/console_agents/ui/work/work_forge_view.dart'
    show WorkForgeList;
import 'package:hermes_android/core/console_agents/ui/work/work_hosts_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_plan_card.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_scope.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/models/git_review.dart';
import 'package:hermes_android/core/screens/git_review_screen.dart'
    show GitDiffScreen, GitDiffView;
import 'package:hermes_android/core/work_hermes/work_git_copy.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_git_hub_gateway.dart';
import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';
import 'r2_panes_support.dart';

final Strings _s = StringsEs();

const _branch = 'hermes/arreglar-el-inicio-de-sesion';

/// The Pixel 9 Pro of the smoke test, and the Fold open.
void _pixel(WidgetTester tester) {
  tester.view.physicalSize = const Size(960, 2142);
  tester.view.devicePixelRatio = 2.625;
  tester.view.padding = const FakeViewPadding(top: 63, bottom: 63);
  addTearDown(tester.view.reset);
}

void _fold(WidgetTester tester) {
  tester.view.physicalSize = const Size(2160, 1856);
  tester.view.devicePixelRatio = 2.625;
  addTearDown(tester.view.reset);
}

/// The thread as in 18.png: one unsaved file, Codex's review approved with
/// a summary in Markdown.
Map<String, dynamic> _answer({int dirty = 1, String? summary}) {
  final result = localWorkAnswer(
    changes: {
      'files': 1,
      'additions': 1,
      'deletions': 0,
      'dirty': dirty,
      'ahead': 0,
      'upstream': null,
      'checked_at': 1795800109.0 + dirty,
    },
  );
  final work = result['work'] as Map<String, dynamic>;
  work['state'] = 'done';
  work['review'] = {'round': 1, 'max_rounds': 2, 'verdict': 'ok'};
  work['summary'] = {
    'text':
        summary ??
        'No hay problemas. El único cambio añade al final de `README.md` '
            'la línea exacta `Hilos funciona.`',
    'by': 'review',
  };
  return result;
}

/// The pane under the thread's own bar, as the app shows it.
Widget _pane(FakeWork env, {double textScale = 1}) => workApp(
  Scaffold(
    appBar: AppBar(title: const Text('Cambios')),
    body: PaneHarness(env: env, workId: workLocalId, pane: WorkPane.changes),
  ),
  textScale: textScale,
);

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
  await tester.pump();
  await tester.tap(finder);
  await settle(tester);
}

/// Every text painted under [of], as read.
List<String> _texts(WidgetTester tester, Finder of) => [
  for (final text in tester.widgetList<RichText>(
    find.descendant(of: of, matching: find.byType(RichText)),
  ))
    text.text.toPlainText(),
];

void main() {
  // v31 (owner 1 Dec, G1): the thread's «Cambios» tab is the chat's one
  // panel on the thread's copy (cambios_unificado_test), with its
  // «Guardar» (owner, 30 Nov).
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });
  tearDown(() => debugWorkChangesGateway = null);

  group('«Cambios» before saving (18.png, 19.png)', () {
    // G1 (carril cambios r2): the thread's «Cambios» is the chat's Git
    // panel embedded on the thread's copy: its list of files, each opening
    // its diff, and «Guardar» under them (owner, 30 Nov).
    FakeGitHubGateway readme() => FakeGitHubGateway(
      files: const [GitReviewFile(path: 'README.md', added: 1)],
    )..diffs['README.md'] = parseGitDiff('@@ -1 +1,2 @@\n+Hilos funciona.\n');

    for (final scale in [1.0, 1.3]) {
      testWidgets('the files have room over «Guardar», text ×$scale', (
        tester,
      ) async {
        _pixel(tester);
        final env = FakeWork();
        env.client.answers['work.get'] = (_) => _answer();
        debugWorkChangesGateway = (_) => readme();
        await tester.pumpWidget(_pane(env, textScale: scale));
        await settle(tester);
        expect(tester.takeException(), isNull);
        // No second back, branch picker, GitHub strip nor ship row.
        expect(find.byKey(const ValueKey('git-back')), findsNothing);
        expect(find.byKey(const ValueKey('ght-menu')), findsNothing);
        expect(find.byKey(const ValueKey('ght-search')), findsNothing);
        expect(find.byKey(const ValueKey('ght-ship-row')), findsNothing);
        // Owner, 30 Nov: the thread's own tab keeps «Guardar».
        final bar = find.byKey(const ValueKey('git-commit-bar'));
        expect(bar, findsOneWidget);
        expect(
          find.byKey(const ValueKey('git-commit-message')),
          findsOneWidget,
        );
        // The file's row is inside the card, at the touch minimum, and
        // above «Guardar»: the bar leaves the files their room.
        final card = tester.getRect(
          find.byKey(const ValueKey('git-files-card')),
        );
        final file = find.byKey(const ValueKey('git-file-README.md'));
        final row = tester.getRect(file);
        expect(row.top, greaterThanOrEqualTo(card.top));
        expect(row.bottom, lessThanOrEqualTo(card.bottom));
        expect(row.height, greaterThanOrEqualTo(48));
        expect(row.bottom, lessThanOrEqualTo(tester.getRect(bar).top));
        // The file opens its whole diff.
        await _tap(tester, file);
        expect(find.byType(GitDiffScreen), findsOneWidget);
        expect(find.byType(GitDiffView), findsOneWidget);
        expect(find.text('Hilos funciona.'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await endWork(tester);
      });
    }

    testWidgets('the Fold open: one column, nothing beside, no overflow', (
      tester,
    ) async {
      _fold(tester);
      final env = FakeWork();
      env.client.answers['work.get'] = (_) => _answer();
      debugWorkChangesGateway = (_) => readme();
      await tester.pumpWidget(_pane(env));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('ght-wide')), findsNothing);
      // The card is as tall as its rows (family P, fold-01: a card the
      // height of the pane left an empty box); the file's row is inside it.
      final card = tester.getRect(find.byKey(const ValueKey('git-files-card')));
      final row = tester.getRect(
        find.byKey(const ValueKey('git-file-README.md')),
      );
      expect(row.top, greaterThanOrEqualTo(card.top));
      expect(row.bottom, lessThanOrEqualTo(card.bottom));
      // The row, its group's header (its batch action, 48 dp) and the
      // list's padding: never the pane's height (gate cambios2-t2 measured
      // 134 with a row of 64 on the Fold).
      expect(card.height, lessThan(row.height + 80));
      final pane = tester.getSize(find.byType(WorkChangesPanel));
      expect(card.height, lessThan(pane.height / 3));
      // Owner, 30 Nov: the thread's own tab keeps «Guardar».
      expect(find.byKey(const ValueKey('git-commit-bar')), findsOneWidget);
      await endWork(tester);
    });

    testWidgets('the review is Markdown, never raw backticks (item 4)', (
      tester,
    ) async {
      _pixel(tester);
      final env = FakeWork();
      env.client.answers['work.get'] = (_) => _answer();
      debugWorkChangesGateway = (_) => FakeGitHubGateway(
        files: const [GitReviewFile(path: 'README.md', added: 1)],
      );
      await tester.pumpWidget(_pane(env));
      await settle(tester);
      final texts = _texts(tester, find.byKey(const ValueKey('work-review')));
      expect(texts.join(' '), contains('No hay problemas'));
      expect(texts.where((t) => t.contains('`')), isEmpty);
      await endWork(tester);
    });
  });

  group('after «Guardar» (20.png)', () {
    // Owner, 30 Nov (carril cambios r2, point 4): the thread's «Cambios»
    // keeps its «Guardar»; it commits only when pressed, and then says
    // where the save went (the thread's branch).
    testWidgets('«Guardar» commits the copy and says where it went', (
      tester,
    ) async {
      _pixel(tester);
      final env = FakeWork();
      env.client.answers['work.get'] = (_) => _answer(dirty: 1);
      final git = FakeGitHubGateway(
        status: const GitRepoStatus(branch: _branch),
        files: const [GitReviewFile(path: 'README.md', added: 1)],
      );
      debugWorkChangesGateway = (_) => git;
      await tester.pumpWidget(_pane(env));
      await settle(tester);
      // Discarding is one file at a time, from its menu.
      expect(
        find.byKey(const ValueKey('ght-file-menu-README.md')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('git-commit-bar')), findsOneWidget);
      // The thread saves: no line saying the agent does.
      expect(find.byKey(const ValueKey('git-agent-saves')), findsNothing);
      expect(git.commits, isEmpty);
      await tester.enterText(
        find.byKey(const ValueKey('git-commit-message')),
        'Hilos funciona',
      );
      await settle(tester);
      await _tap(tester, find.byKey(const ValueKey('git-commit')));
      expect(git.commits, ['Hilos funciona']);
      // Nothing left to save, and on which branch it went.
      expect(find.byKey(const ValueKey('git-up-to-date')), findsOneWidget);
      expect(find.text(_s.cmbUpToDateOn(_branch)), findsOneWidget);
      expect(tester.takeException(), isNull);
      await endWork(tester);
    });

    Work tree(bool? created) {
      final raw = Map<String, dynamic>.from(
        FakeConsoleAgentsServer.resultOf('work.get')['work'] as Map,
      );
      final worktree = Map<String, dynamic>.from(raw['worktree'] as Map);
      if (created == null) {
        worktree.remove('created');
      } else {
        worktree['created'] = created;
      }
      raw['worktree'] = worktree;
      return Work.fromJson(raw)!;
    }

    for (final (created, text) in [
      (true, _s.hilUndoBody(_branch)),
      (false, _s.hilUndoBodyKept(_branch)),
      (null, _s.hilUndoBodyBranchStays(_branch)),
    ]) {
      testWidgets('«Deshacer» says what happens to the branch, '
          'created: $created', (tester) async {
        final env = FakeWork();
        final feed = WorkFeed.acquire(env.connection, hub: env.hub);
        await tester.pumpWidget(
          workApp(
            Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => undoWork(context, feed, tree(created)),
                  child: const Text('go'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('go'));
        await settle(tester);
        expect(find.text(text), findsOneWidget);
        await tester.tap(find.text(_s.commonCancel));
        await settle(tester);
        expect(env.client.sent('work.undo'), isEmpty);
        feed.release();
        await endWork(tester);
      });
    }

    test('the dialog of a branch the thread made warns about saved work', () {
      expect(_s.hilUndoBody(_branch), contains('guardado'));
      expect(_s.hilUndoBodyBranchStays(_branch), contains('se queda'));
    });
  });

  group('PR and Issues without a GitHub or GitLab remote (21.png)', () {
    // F7 (owner, 29 nov): a thread's «Cambios» has no PR and Issues tabs;
    // the forge's list (Conectores, a chat's «Cambios») keeps these words.
    Future<void> forge(WidgetTester tester, FakeWork env, String kind) async {
      await tester.pumpWidget(workApp(const SizedBox()));
      final feed = WorkFeed.acquire(env.connection, hub: env.hub);
      await settle(tester);
      addTearDown(feed.release);
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: WorkForgeList(
              connection: env.connection,
              feed: feed,
              folder: '/home/me/work/tienda',
              workId: workLocalId,
              kind: kind,
              hub: env.hub,
            ),
          ),
        ),
      );
      await settle(tester);
    }

    testWidgets('the thread\'s «Cambios» has no PR nor Issues tab', (
      tester,
    ) async {
      _pixel(tester);
      final env = FakeWork();
      env.client.answers['work.get'] = (_) => _answer();
      debugWorkChangesGateway = (_) => FakeGitHubGateway(
        files: const [GitReviewFile(path: 'README.md', added: 1)],
      );
      await tester.pumpWidget(_pane(env));
      await settle(tester);
      // Embedded, the thread's copy has no «Repositorio» (its pull
      // requests), no issues row and no ship row to a pull request.
      expect(find.byKey(const ValueKey('git-repo-sections')), findsNothing);
      expect(find.byKey(const ValueKey('git-repo-prs')), findsNothing);
      expect(find.byKey(const ValueKey('git-repo-issues')), findsNothing);
      expect(find.byKey(const ValueKey('ght-ship-row')), findsNothing);
      expect(env.client.sent('issues.list'), isEmpty);
      // Owner, 30 Nov: the thread's own tab keeps «Guardar».
      expect(find.byKey(const ValueKey('git-commit-bar')), findsOneWidget);
      await endWork(tester);
    });

    for (final tab in ['issues', 'prs']) {
      testWidgets('$tab: says so, nothing to retry or create', (tester) async {
        _pixel(tester);
        final env = FakeWork();
        env.client.answers['issues.list'] = (_) =>
            throw const ConsoleAgentsRpcException(
              method: 'issues.list',
              code: -32000,
              reason: ConsoleAgentsRpcReason.notARepo,
              message: 'this folder has no GitHub or GitLab remote',
            );
        await forge(tester, env, tab);
        expect(find.text(_s.hilForgeNoRemote), findsOneWidget);
        expect(find.text(_s.hilErrNotRepo), findsNothing);
        expect(find.text(_s.commonRetry), findsNothing);
        expect(find.byKey(const ValueKey('work-new-issue-open')), findsNothing);
        expect(
          find.byKey(const ValueKey('work-forge-connections')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('work-forge-source')), findsNothing);
        expect(tester.takeException(), isNull);
        await endWork(tester);
      });
    }

    testWidgets('another failure keeps its words and «Reintentar»', (
      tester,
    ) async {
      _pixel(tester);
      final env = FakeWork();
      env.client.answers['issues.list'] = (_) =>
          throw const ConsoleAgentsRpcException(
            method: 'issues.list',
            code: -32000,
            reason: ConsoleAgentsRpcReason.forgeSignedOut,
            message: 'gh is not signed in on the server',
          );
      await forge(tester, env, 'issues');
      expect(find.text(_s.hilForgeNoRemote), findsNothing);
      expect(find.text(_s.commonRetry), findsOneWidget);
      expect(find.byKey(const ValueKey('work-forge-source')), findsOneWidget);
      await endWork(tester);
    });
  });

  testWidgets('«Listo para guardar»: the summary as Markdown (17.png)', (
    tester,
  ) async {
    _pixel(tester);
    final work = Work.fromJson(_answer()['work'])!;
    await tester.pumpWidget(
      workApp(
        Scaffold(
          body: SingleChildScrollView(
            child: WorkSummaryCard(
              work: work,
              nameOf: (agent) => agent,
              onSee: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final card = find.byKey(ValueKey('work-summary-${work.id}'));
    final texts = _texts(tester, card);
    expect(texts.join(' '), contains('la línea exacta'));
    expect(texts.where((t) => t.contains('`')), isEmpty);
    expect(tester.takeException(), isNull);
  });

  group('a card to change a file (11.png)', () {
    AgentApprovalRequest card(String title) => AgentApprovalRequest.fromJson({
      'request_id': 'cc-1',
      'title': title,
      'command': '',
      'choices': ['deny', 'once'],
      'cwd': '/home/me/hilos-prueba/.worktrees/anade-al-final',
    })!;

    Widget app(AgentApprovalRequest request) => workApp(
      Scaffold(
        body: SingleChildScrollView(
          child: AgentPermissionCard(
            request: request,
            agentName: 'Claude Code',
            answering: false,
            cardsFull: true,
            onAnswer: (_) {},
          ),
        ),
      ),
    );

    testWidgets('its path in its own box', (tester) async {
      _pixel(tester);
      await tester.pumpWidget(
        app(card('Allow Claude Code to change docs/README.md?')),
      );
      expect(find.text(_s.hilPermChangeOne('Claude Code')), findsOneWidget);
      final box = find.byKey(const ValueKey('agent-approval-file'));
      expect(box, findsOneWidget);
      expect(
        find.descendant(of: box, matching: find.text('docs/README.md')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('several (Codex): the plural, the paths in the box', (
      tester,
    ) async {
      _pixel(tester);
      await tester.pumpWidget(app(card('Allow Codex to change a.ts, b.ts?')));
      expect(find.text(_s.hilPermChangeFiles('Claude Code')), findsOneWidget);
      expect(find.text('a.ts, b.ts'), findsOneWidget);
    });

    testWidgets('a command has no file box', (tester) async {
      _pixel(tester);
      await tester.pumpWidget(
        app(
          AgentApprovalRequest.fromJson({
            'request_id': 'cc-2',
            'title': 'Run this command?',
            'command': 'npm test',
            'choices': ['deny', 'once'],
          })!,
        ),
      );
      expect(find.byKey(const ValueKey('agent-approval-file')), findsNothing);
    });
  });

  group('an untrusted computer (plugin 76914cf)', () {
    ConsoleAgentsRpcException error(ConsoleAgentsRpcReason reason) =>
        ConsoleAgentsRpcException(
          method: 'work.shell',
          code: -32000,
          reason: reason,
          message: '',
        );
    final t = AgentsTexts.forStrings(_s);

    test('host_untrusted leads out: confirm if asked, else remove and add', () {
      final text = t.error(error(ConsoleAgentsRpcReason.hostUntrusted));
      expect(text, _s.hilErrHostUntrusted);
      expect(text, contains('quítalo y vuelve a añadirlo'));
      expect(text, isNot(_s.hilErrFingerprint));
    });

    test('«La huella ha cambiado» only for fingerprint_mismatch', () {
      for (final reason in ConsoleAgentsRpcReason.values) {
        final text = t.error(error(reason));
        expect(
          text == _s.hilErrFingerprint,
          reason == ConsoleAgentsRpcReason.fingerprintMismatch,
          reason: reason.name,
        );
      }
    });
  });

  testWidgets('«Añadir equipo»: the fields do not touch (27.png)', (
    tester,
  ) async {
    _pixel(tester);
    final env = FakeWork();
    env.client.answers['hosts.list'] = (_) => {'hosts': <Object>[]};
    await tester.pumpWidget(
      workApp(WorkHostsSheet(connection: env.connection, hub: env.hub)),
    );
    await settle(tester);
    await _tap(tester, find.text(_s.hilAddHost).first);
    // F5 (mock v2 06): user and port share a line; the key's path shows
    // once «Ruta en el servidor» is chosen.
    await _tap(tester, find.byKey(const ValueKey('work-add-host-key-path')));
    Rect at(String f) =>
        tester.getRect(find.byKey(ValueKey('work-add-host-$f')));
    final fields = [
      for (final f in ['label', 'host', 'user', 'key']) at(f),
    ];
    for (var i = 1; i < fields.length; i++) {
      expect(fields[i].top - fields[i - 1].bottom, greaterThanOrEqualTo(8));
    }
    expect(at('port').top, at('user').top);
    expect(at('port').left - at('user').right, greaterThanOrEqualTo(8));
    expect(tester.takeException(), isNull);
    await endWork(tester);
  });

  group('§10.26 cards_diff: files and their changes on the card', () {
    Map<String, dynamic> example(String name) => Map<String, dynamic>.from(
      (FakeConsoleAgentsServer.fixtures['needs.list']!['cards_diff_examples']
              as Map)[name]
          as Map,
    );

    Widget app(Map<String, dynamic> raw, {bool cardsDiff = true}) => workApp(
      Scaffold(
        body: SingleChildScrollView(
          child: AgentPermissionCard(
            request: AgentApprovalRequest.fromJson(raw)!,
            agentName: 'Codex',
            answering: false,
            cardsFull: true,
            cardsDiff: cardsDiff,
            onAnswer: (_) {},
          ),
        ),
      ),
    );

    testWidgets('one file: its path, and «Ver cambio» opens the diff', (
      tester,
    ) async {
      _pixel(tester);
      await tester.pumpWidget(app(example('edit')));
      expect(find.text(_s.hilPermChangeOne('Codex')), findsOneWidget);
      expect(find.byKey(const ValueKey('agent-approval-files')), findsOne);
      expect(find.text('src/auth.py'), findsOneWidget);
      expect(find.text(_s.hilPermKindUpdate), findsOneWidget);
      // The title's path box of a card without files is not shown too.
      expect(find.byKey(const ValueKey('agent-approval-file')), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('agent-approval-see-src/auth.py')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('agent-file-diff')), findsOneWidget);
      expect(find.text(_s.hilPermFragment), findsOneWidget);
      final texts = _texts(
        tester,
        find.byKey(const ValueKey('agent-file-diff')),
      );
      expect(texts.join('\n'), contains('TTL = 7'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('what is missing, hidden or outside is said', (tester) async {
      _pixel(tester);
      await tester.pumpWidget(app(example('incomplete')));
      expect(find.text(_s.hilPermChangeFiles('Codex')), findsOneWidget);
      expect(find.text(_s.hilPermOmittedCredential), findsOneWidget);
      expect(find.text(_s.hilPermOmittedBinary), findsOneWidget);
      expect(find.text(_s.hilPermFileOutside), findsOneWidget);
      expect(find.text(_s.hilPermMasked), findsOneWidget);
      expect(
        find.byKey(const ValueKey('agent-approval-diff-incomplete')),
        findsOneWidget,
      );
      // Nothing to open for a file whose change is not given.
      expect(
        find.byKey(const ValueKey('agent-approval-see-.env')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('agent-approval-see-/etc/hosts')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a move out of the folder is a warning', (tester) async {
      _pixel(tester);
      await tester.pumpWidget(app(example('codex_helper')));
      expect(
        find.text(_s.hilPermFileMoveOutside('/home/me/otro/old.py')),
        findsOneWidget,
      );
      expect(find.text(_s.hilPermKindRename), findsOneWidget);
    });

    testWidgets('a folder asked for the session: warned, only «Denegar»', (
      tester,
    ) async {
      _pixel(tester);
      await tester.pumpWidget(app(example('codex_grant')));
      final box = find.byKey(const ValueKey('agent-approval-grant-root'));
      expect(box, findsOneWidget);
      expect(
        find.descendant(of: box, matching: find.text('/home/me/otro')),
        findsOneWidget,
      );
      expect(find.text(_s.hilPermGrantRoot('Codex')), findsOneWidget);
      expect(find.byKey(const ValueKey('agent-approval-deny')), findsOneWidget);
      expect(find.byKey(const ValueKey('agent-approval-once')), findsNothing);
    });

    testWidgets('a change card without files says it cannot show it', (
      tester,
    ) async {
      _pixel(tester);
      final raw = example('edit')
        ..remove('files')
        ..remove('files_total');
      await tester.pumpWidget(app(raw));
      expect(find.byKey(const ValueKey('agent-approval-no-files')), findsOne);
      await tester.pumpWidget(app(raw, cardsDiff: false));
      expect(
        find.byKey(const ValueKey('agent-approval-no-files')),
        findsNothing,
      );
    });

    test('a diff line it does not know is kept as written', () {
      final diff = agentCardDiff(
        '--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\n+b\n\\ No newline at end of file',
      );
      expect(diff.lines.map((l) => l.kind), [
        GitDiffLineKind.note,
        GitDiffLineKind.note,
        GitDiffLineKind.hunk,
        GitDiffLineKind.removed,
        GitDiffLineKind.added,
        GitDiffLineKind.note,
      ]);
      expect(diff.lines.first.text, '--- a/x');
    });
  });

  group('§10.27 hosts_rescan: check the fingerprint again', () {
    const lab = 'ssh_Lab0AAAAAAAAAAAAAAAAAA';
    const now = 'SHA256:T3RyYSBjbGF2ZSBkZSBlamVtcGxvIHBhcmEgcHJvYmFy';
    const before = 'SHA256:Q2xhdmUgZGUgZWplbXBsbyBwYXJhIHByb2JhcjEyMw';

    Future<FakeWork> open(WidgetTester tester, {bool changed = true}) async {
      _pixel(tester);
      final env = FakeWork();
      env.client.answers['hosts.agents'] = (_) =>
          throw const ConsoleAgentsRpcException(
            method: 'hosts.agents',
            code: -32000,
            reason: ConsoleAgentsRpcReason.fingerprintMismatch,
            message: 'the host key changed',
          );
      if (!changed) {
        env.client.answers['hosts.rescan'] = (_) => Map<String, dynamic>.from(
          ((FakeConsoleAgentsServer.fixtures['hosts.rescan']!['examples']
                          as List)
                      .first['response']
                  as Map)['result']
              as Map,
        );
      }
      // F5: the sheet reads each confirmed computer's agents on opening
      // (its subtitle), so the refused key shows without «Comprobar».
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: WorkHostsSheet(connection: env.connection, hub: env.hub),
          ),
        ),
      );
      await settle(tester);
      expect(find.text(_s.hilErrFingerprint), findsOneWidget);
      expect(find.byKey(const ValueKey('work-host-rescan-$lab')), findsOne);
      return env;
    }

    testWidgets('a changed key shows both, trusted only when confirmed', (
      tester,
    ) async {
      final env = await open(tester);
      await _tap(tester, find.byKey(const ValueKey('work-host-rescan-$lab')));
      expect(env.client.sent('hosts.rescan'), [
        {'host': lab},
      ]);
      expect(find.byKey(const ValueKey('ssh-host-key-previous')), findsOne);
      expect(find.text(before), findsOneWidget);
      expect(find.text(now), findsOneWidget);
      expect(env.client.sent('hosts.trust'), isEmpty);
      expect(find.byKey(const ValueKey('work-trust-changed')), findsOne);
      // A changed key (review v2): how to check it on that computer, and the
      // destructive «Confiar igualmente», not the first trust's button.
      expect(find.byKey(const ValueKey('work-trust-check-command')), findsOne);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('work-trust-same')),
          matching: find.text(_s.sshTrustAnyway),
        ),
        findsOne,
      );
      await _tap(tester, find.byKey(const ValueKey('work-trust-same')));
      expect(env.client.sent('hosts.trust'), [
        {'host': lab, 'fingerprint': now},
      ]);
      expect(tester.takeException(), isNull);
      await endWork(tester);
    });

    testWidgets('cancelled: nothing is trusted', (tester) async {
      final env = await open(tester);
      await _tap(tester, find.byKey(const ValueKey('work-host-rescan-$lab')));
      await tester.tap(find.text(_s.commonCancel));
      await settle(tester);
      expect(env.client.sent('hosts.trust'), isEmpty);
      await endWork(tester);
    });

    testWidgets('the same key: says so, asks nothing', (tester) async {
      final env = await open(tester, changed: false);
      await _tap(tester, find.byKey(const ValueKey('work-host-rescan-$lab')));
      expect(find.text(_s.hilHostRescanSame), findsWidgets);
      expect(find.byKey(const ValueKey('ssh-host-key-previous')), findsNothing);
      expect(env.client.sent('hosts.trust'), isEmpty);
      expect(find.byKey(const ValueKey('work-host-rescan-$lab')), findsNothing);
      await endWork(tester);
    });

    testWidgets('without hosts_rescan, no such button', (tester) async {
      _pixel(tester);
      final env = FakeWork(
        features: [
          for (final f in FakeConsoleAgentsServer.allFeatures)
            if (f != 'hosts_rescan') f,
        ],
      );
      env.client.answers['hosts.agents'] = (_) =>
          throw const ConsoleAgentsRpcException(
            method: 'hosts.agents',
            code: -32000,
            reason: ConsoleAgentsRpcReason.hostUntrusted,
            message: '',
          );
      await tester.pumpWidget(
        workApp(WorkHostsSheet(connection: env.connection, hub: env.hub)),
      );
      await settle(tester);
      expect(find.byKey(const ValueKey('work-host-rescan-$lab')), findsNothing);
      await endWork(tester);
    });
  });

  test('a thread on another computer offers no «Deshacer»', () {
    final raw = Map<String, dynamic>.from(
      sshWorkAnswer()['work'] as Map<String, dynamic>,
    );
    final ssh = Work.fromJson(raw)!;
    expect(ssh.worktree, isNotNull);
    expect(ssh.canUndo, isFalse);
    final local = Work.fromJson(localWorkAnswer()['work'])!;
    expect(local.canUndo, isTrue);
  });

  group('the «Guardar» step once nothing is left to save (22.png)', () {
    Work done({Map<String, dynamic>? changes, bool ssh = false}) {
      final raw = Map<String, dynamic>.from(
        (ssh ? sshWorkAnswer() : localWorkAnswer())['work'] as Map,
      );
      raw['state'] = 'done';
      raw['changes'] = changes;
      raw['stages'] = [
        {
          'kind': 'code',
          'by': {'kind': 'agent', 'id': 'cas_C0de', 'label': 'Claude Code'},
          'state': 'done',
        },
        {
          'kind': 'review',
          'by': {'kind': 'agent', 'id': 'cas_Rev1', 'label': 'Codex'},
          'state': 'done',
        },
        {
          'kind': 'save',
          'by': {'kind': 'owner', 'id': null, 'label': null},
          'state': 'now',
        },
      ];
      return Work.fromJson(raw)!;
    }

    WorkStageState save(Work work) =>
        work.stages.firstWhere((s) => s.kind == WorkStageKind.save).state;

    Map<String, dynamic> counted({int dirty = 0, int ahead = 0}) => {
      'files': 1,
      'additions': 1,
      'deletions': 0,
      'dirty': dirty,
      'ahead': ahead,
      'upstream': null,
      'checked_at': 1795800109.0,
    };

    test('saved (nothing dirty): done, as the card says «Terminado»', () {
      expect(save(done(changes: counted())), WorkStageState.done);
    });

    test('still to save: the step is the owner\'s turn', () {
      expect(save(done(changes: counted(dirty: 1))), WorkStageState.now);
      expect(save(done(changes: counted(ahead: 2))), WorkStageState.now);
    });

    test('another computer not counted yet: as the plugin says', () {
      expect(save(done(ssh: true)), WorkStageState.now);
      expect(save(done(ssh: true, changes: counted())), WorkStageState.done);
    });

    test('a thread running again keeps the plugin\'s steps', () {
      final raw = Map<String, dynamic>.from(
        localWorkAnswer(changes: counted())['work'] as Map,
      );
      final work = Work.fromJson(raw)!;
      expect(work.state, isNot(WorkState.done));
      expect(
        work.stages
            .where((s) => s.kind == WorkStageKind.save)
            .map((s) => s.state),
        everyElement(isNot(WorkStageState.done)),
      );
    });
  });
}
