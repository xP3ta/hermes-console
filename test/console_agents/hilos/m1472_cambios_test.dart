// m1472 · «Cambios» (mock approved by the owner, 6 Dec): one screen with the
// filter «Este hilo | Todos los hilos» instead of a chip per agent; the
// files with what was added and removed, their totals, a file's diff
// opened in its own row (read only); «Pedir cambios al agente» and no
// «Guardar» or «Descartar»; the two empty states in a person's words.
// Out: «0 archivos · Sin confirmar ⌄», «Todo al día», the line «Lo guarda
// el agente…» and the threads' internal names as headers.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_changes_panel.dart';
import 'package:hermes_android/core/screens/git_cambios_view.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart'
    show Work;
import 'package:hermes_android/core/console_agents/ui/work/work_chat_band.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_scope.dart'
    show WorkPane;
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/models/git_review.dart';
import 'package:hermes_android/core/screens/git_hub_screen.dart';
import 'package:hermes_android/core/screens/git_review_screen.dart'
    show GitDiffScreen;
import 'package:hermes_android/core/services/git_review_controller.dart';
import 'package:hermes_android/core/work_hermes/work_git_copy.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_git_hub_gateway.dart';
import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';
import 'r2_panes_support.dart';
import 't_agents_scenario.dart';

final Strings _s = StringsEs();

const _repo = '/home/me/tienda';
const _copy = '/home/me/tienda/.worktrees/arreglar-sesion-4f2a';
const _copy2 = '/home/me/tienda/.worktrees/probar-arranque-9c1d';
const _branch = 'hermes/arreglar-sesion';
const _home = '/home/me/.hermes';

Finder _key(String key) => find.byKey(ValueKey(key));

/// One folder as the fake server's Git reads it.
typedef _Repo = ({
  GitRepoStatus? status,
  List<GitReviewFile> files,
  List<GitReviewFile> committed,
});

/// A server's Git that answers each folder apart: its status, what is
/// not saved yet and what its branch saved against its base.
class _Repos extends FakeGitHubGateway {
  _Repos(this.repos);

  final Map<String, _Repo> repos;

  /// `folder|path|scope` → the diff of that file.
  final Map<String, GitReviewDiff> diffsOf = {};

  @override
  Future<GitRepoStatus?> gitRepoStatus(String repoPath) async =>
      repos[repoPath]?.status;

  @override
  Future<GitReviewList> gitReviewList(
    String repoPath, {
    GitReviewScope scope = GitReviewScope.uncommitted,
  }) async {
    final repo = repos[repoPath];
    if (repo == null) return const GitReviewList();
    return GitReviewList(
      files: scope == GitReviewScope.uncommitted ? repo.files : repo.committed,
      base: scope == GitReviewScope.uncommitted ? null : 'abc123',
    );
  }

  @override
  Future<GitReviewDiff> gitReviewDiff(
    String repoPath,
    GitReviewFile file, {
    GitReviewScope scope = GitReviewScope.uncommitted,
  }) async =>
      diffsOf['$repoPath|${file.path}|${scope.wire}'] ?? const GitReviewDiff();
}

_Repos _server({
  List<GitReviewFile> files = const [
    GitReviewFile(path: 'lib/sesion.dart', added: 3, removed: 1),
  ],
  List<GitReviewFile> committed = const [
    GitReviewFile(path: 'test/sesion_test.dart', added: 11),
  ],
}) =>
    _Repos({
        // The chat works in a folder that is no repository (the owner's
        // capture: ~/.hermes); its threads in copies of their own.
        _repo: (status: null, files: const [], committed: const []),
        _copy: (
          status: const GitRepoStatus(branch: _branch, changed: 1),
          files: files,
          committed: committed,
        ),
        _copy2: (
          status: const GitRepoStatus(branch: 'hermes/probar', changed: 1),
          files: const [GitReviewFile(path: 'README.md', added: 2)],
          committed: const [],
        ),
        _home: (status: null, files: const [], committed: const []),
      })
      ..diffsOf['$_copy|lib/sesion.dart|uncommitted'] = parseGitDiff(
        '@@ -1,2 +1,4 @@\n'
        ' class Sesion {\n'
        '-  final token = null;\n'
        '+  final token = leer();\n'
        '+  final fecha = ahora();\n',
      );

Map<String, dynamic> _inCopy(Map<String, dynamic> row, String copy) => row
  ..['folder'] = _repo
  ..['changes'] = {'files': 1, 'dirty': 1}
  ..['worktree'] = {
    'path': copy,
    'branch': copy == _copy ? _branch : 'hermes/probar',
    'base': 'main',
    'repo_root': _repo,
  };

Future<FakeWork> _chatPanel(
  WidgetTester tester,
  _Repos server, {
  bool threads = true,
  String folder = _repo,
}) async {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final env = FakeWork();
  serve(env, [
    if (threads) ...[
      _inCopy(
        tThread(tWorking, tWorkingTitle, tWorkingSession, 'working'),
        _copy,
      ),
      _inCopy(
        tThread(tStopped, tStoppedTitle, tStoppedSession, 'stopped'),
        _copy2,
      ),
    ],
  ]);
  await tester.pumpWidget(
    workApp(
      Scaffold(
        body: WorkChatCambiosPanel(
          connection: env.connection,
          hub: env.hub,
          folder: folder,
          changes: GitHubScreen(
            gateway: server,
            connectionId: env.connection.id,
            repoPath: folder,
            agentSaves: true,
          ),
        ),
      ),
    ),
  );
  await settle(tester);
  return env;
}

/// None of the old surfaces of «Cambios» is on screen.
void _noOldSurfaces() {
  expect(_key('work-changes-chips'), findsNothing);
  expect(
    find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          ((w.key! as ValueKey<String>).value.startsWith('work-changes-chip') ||
              (w.key! as ValueKey<String>).value.startsWith(
                'work-changes-copy-title',
              )),
    ),
    findsNothing,
  );
  expect(find.text(_s.cmbWholeChat), findsNothing);
  expect(find.text(_s.cmbAgentSaves), findsNothing);
  expect(_key('git-agent-saves'), findsNothing);
  expect(find.text(_s.cmbUpToDate), findsNothing);
  expect(_key('git-up-to-date'), findsNothing);
  expect(find.textContaining(_s.ghtScopeUncommitted), findsNothing);
  expect(find.textContaining(_s.ghtFileCount(0)), findsNothing);
  expect(_key('git-commit-bar'), findsNothing);
  expect(find.textContaining('Guardar'), findsNothing);
  expect(find.textContaining('Descartar'), findsNothing);
  expect(find.text(_s.gitNotRepo), findsNothing);
  expect(find.text(_s.cmbNoRepoTitle), findsNothing);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    GitStatusCache.instance.clear();
  });
  tearDown(() => debugWorkChangesGateway = null);

  group('the chat\'s ⋯ «Cambios»', () {
    testWidgets('con cambios: the filter, the thread and its branch, the '
        'files with +/− and their totals, the diff in its row and the '
        'one button', (tester) async {
      final server = _server();
      await _chatPanel(tester, server);
      _noOldSurfaces();
      // «Este hilo» is the thread at work now (L10).
      expect(_key('cambios-filter'), findsOneWidget);
      expect(find.text(_s.cmbThisThread), findsOneWidget);
      expect(find.text(_s.cmbAllThreads), findsOneWidget);
      // Its branch, never its internal name (point 6 of the brief).
      expect(find.text(_s.hilBranchUnsaved(_branch, 0)), findsOneWidget);
      expect(find.textContaining(tWorkingTitle), findsNothing);
      // What it left unsaved are its changes; what it saved on its branch
      // is said apart, under its own name, never added to them.
      expect(find.text(_s.cmbFilesChanged(1)), findsOneWidget);
      expect(tester.widget<Text>(_key('cambios-total-added')).data, '+3');
      expect(tester.widget<Text>(_key('cambios-total-removed')).data, '−1');
      expect(find.text(_s.cmbSavedFilesNoBase(1)), findsOneWidget);
      expect(tester.widget<Text>(_key('cambios-saved-added')).data, '+11');
      expect(tester.widget<Text>(_key('cambios-saved-removed')).data, '−0');
      expect(find.text('lib/sesion.dart'), findsOneWidget);
      expect(find.text('test/sesion_test.dart'), findsOneWidget);
      expect(find.text('README.md'), findsNothing);
      // A tap opens the diff in the same row, read only.
      expect(find.textContaining('final fecha = ahora();'), findsNothing);
      await tester.tap(find.text('lib/sesion.dart'));
      await settle(tester);
      expect(find.byType(GitDiffScreen), findsNothing);
      expect(
        find.descendant(
          of: _key('cambios-file-$tWorking-lib/sesion.dart'),
          matching: find.textContaining('final fecha = ahora();'),
        ),
        findsOneWidget,
      );
      expect(find.text(_s.cmbAskAgent), findsOneWidget);
      // Closed again with another tap.
      await tester.tap(find.text('lib/sesion.dart'));
      await settle(tester);
      expect(find.textContaining('final fecha = ahora();'), findsNothing);
      await endWork(tester);
    });

    testWidgets('«Todos los hilos» lists every thread\'s files', (
      tester,
    ) async {
      await _chatPanel(tester, _server());
      await tester.tap(find.text(_s.cmbAllThreads));
      await settle(tester);
      expect(find.text('lib/sesion.dart'), findsOneWidget);
      expect(find.text('README.md'), findsOneWidget);
      expect(find.text(_s.cmbFilesChanged(2)), findsOneWidget);
      expect(find.text(_s.cmbSavedFilesNoBase(1)), findsOneWidget);
      _noOldSurfaces();
      await endWork(tester);
    });

    testWidgets('vacío del hilo: «Este hilo no ha cambiado archivos»', (
      tester,
    ) async {
      await _chatPanel(tester, _server(files: const [], committed: const []));
      expect(_key('cambios-thread-clean'), findsOneWidget);
      expect(find.text(_s.cmbThreadClean), findsOneWidget);
      expect(find.text(_s.cmbThreadCleanBody), findsOneWidget);
      expect(_key('cambios-filter'), findsOneWidget);
      _noOldSurfaces();
      await endWork(tester);
    });

    testWidgets('vacío de carpeta sin git: «Esta carpeta no usa git», no '
        'filter', (tester) async {
      await _chatPanel(tester, _server(), threads: false, folder: _home);
      expect(_key('cambios-no-git'), findsOneWidget);
      expect(find.text(_s.cmbNoGit), findsOneWidget);
      expect(find.text(_s.cmbNoGitBody), findsOneWidget);
      expect(find.text(_s.cmbPlaceFolder('.hermes')), findsOneWidget);
      expect(_key('cambios-filter'), findsNothing);
      expect(find.text(_s.cmbAskAgent), findsNothing);
      _noOldSurfaces();
      await endWork(tester);
    });
  });

  group('a thread whose folder does not use git', () {
    testWidgets('says so under «Este hilo», and «Todos los hilos» still '
        'shows the others', (tester) async {
      final server = _server();
      server.repos[_copy] = (
        status: null,
        files: const [],
        committed: const [],
      );
      await _chatPanel(tester, server);
      expect(_key('cambios-no-git'), findsOneWidget);
      expect(_key('cambios-filter'), findsOneWidget);
      await tester.tap(find.text(_s.cmbAllThreads));
      await settle(tester);
      expect(_key('cambios-no-git'), findsNothing);
      expect(find.text('README.md'), findsOneWidget);
      _noOldSurfaces();
      await endWork(tester);
    });
  });

  group('the chat\'s Git without Hilos (agent mode)', () {
    testWidgets('the same screen: files, totals, no «Todo al día» when '
        'clean', (tester) async {
      tester.view.physicalSize = const Size(412, 892);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final server = _Repos({
        _repo: (
          status: const GitRepoStatus(branch: 'main', changed: 0),
          files: const [],
          committed: const [],
        ),
      });
      await tester.pumpWidget(
        workApp(
          GitHubScreen(
            gateway: server,
            connectionId: 'c1',
            repoPath: _repo,
            agentSaves: true,
          ),
        ),
      );
      await settle(tester);
      expect(find.text(_s.cmbThreadClean), findsOneWidget);
      expect(
        find.text(
          '${_s.cmbPlaceFolder('tienda')} · ${_s.cmbPlaceBranch('main')}',
        ),
        findsOneWidget,
      );
      _noOldSurfaces();
    });
  });

  // Pixel, APK 14075: hermes-console on backup/turn-recovery-wip-20260914.
  // `git status --short` = `?? .hermes/`, `?? .worktrees/`;
  // `git diff --shortstat main` = 28 files, +2208 −567. The screen said
  // «30 archivos cambiados +2208 −5670», listed the two folders as +0 −0
  // and the tab said «2 cambios»: three counts of two different things.
  group('one count: what is not saved yet (Pixel, APK 14075)', () {
    const folder = '/home/user/proyectos/hermes-console';
    const branch = 'backup/turn-recovery-wip-20260914';

    // 28 files saved on the branch against main: +2208 −567 in all.
    final committed = [
      for (var i = 0; i < 27; i++)
        GitReviewFile(
          path: 'lib/f${i.toString().padLeft(2, '0')}.dart',
          added: 80,
          removed: 20,
        ),
      const GitReviewFile(path: 'test/z_test.dart', added: 48, removed: 27),
    ];
    const noise = [
      GitReviewFile(path: '.hermes/', status: '?'),
      GitReviewFile(path: '.worktrees/', status: '?'),
    ];
    // The server's status as it arrives (its rows carry the folders).
    GitRepoStatus status({List<Map<String, Object>> more = const []}) =>
        GitRepoStatus.tryParse({
          'branch': branch,
          'defaultBranch': 'main',
          'untracked': 2,
          'unstaged': 2 + more.length,
          'changed': 2 + more.length,
          'files': [
            {'path': '.hermes/', 'untracked': true},
            {'path': '.worktrees/', 'untracked': true},
            ...more,
          ],
        })!;

    /// The tab's badge as the chat computes it (`_workspaceTabBadge`, no
    /// thread copies here); null: the folder was never read.
    int? badgeOf(FakeWork env, _Repos server) => workCambiosCount(
      gitNotchEntry(
        gateway: server,
        repoPath: folder,
        connectionId: env.connection.id,
      ).badge,
      const [],
      folder,
    );

    testWidgets('the measured folder: no «30 archivos», no folders, the '
        'branch against main named apart, the badge as the header', (
      tester,
    ) async {
      final server = _Repos({
        folder: (status: status(), files: noise, committed: committed),
      });
      final env = await _chatPanel(
        tester,
        server,
        threads: false,
        folder: folder,
      );
      expect(find.text(_s.cmbFilesChanged(30)), findsNothing);
      expect(find.text(_s.cmbFilesChanged(28)), findsNothing);
      expect(find.text('.hermes/'), findsNothing);
      expect(find.text('.worktrees/'), findsNothing);
      // Nothing unsaved: no header of «cambiados», and the badge says so.
      expect(_key('cambios-total'), findsNothing);
      expect(badgeOf(env, server), 0);
      // What the branch saved against main: its own block, its own name.
      expect(
        find.text('28 archivos guardados en la rama frente a main'),
        findsOneWidget,
      );
      expect(tester.widget<Text>(_key('cambios-saved-added')).data, '+2208');
      expect(tester.widget<Text>(_key('cambios-saved-removed')).data, '−567');
      expect(find.text('lib/f00.dart'), findsOneWidget);
      // Not «Este hilo no ha cambiado archivos»: the branch did.
      expect(find.text(_s.cmbThreadClean), findsNothing);
      await endWork(tester);
    });

    testWidgets('a real unsaved edit beside the folders: header, list and '
        'badge say 1', (tester) async {
      final server = _Repos({
        folder: (
          status: status(
            more: [
              {'path': 'lib/main.dart', 'untracked': false},
            ],
          ),
          files: [
            ...noise,
            const GitReviewFile(path: 'lib/main.dart', added: 3, removed: 1),
          ],
          committed: committed,
        ),
      });
      final env = await _chatPanel(
        tester,
        server,
        threads: false,
        folder: folder,
      );
      expect(find.text(_s.cmbFilesChanged(1)), findsOneWidget);
      expect(tester.widget<Text>(_key('cambios-total-added')).data, '+3');
      expect(tester.widget<Text>(_key('cambios-total-removed')).data, '−1');
      expect(find.text('.hermes/'), findsNothing);
      expect(badgeOf(env, server), 1);
      expect(
        find.text('28 archivos guardados en la rama frente a main'),
        findsOneWidget,
      );
      await endWork(tester);
    });

    testWidgets('a new folder of the agent is a change: listed and '
        'counted; the tools\' folders are not', (tester) async {
      final server = _Repos({
        folder: (
          status: status(
            more: [
              {'path': 'lib/feature/', 'untracked': true},
            ],
          ),
          files: [
            ...noise,
            const GitReviewFile(path: 'lib/feature/', status: '?'),
          ],
          committed: const [],
        ),
      });
      final env = await _chatPanel(
        tester,
        server,
        threads: false,
        folder: folder,
      );
      expect(find.text('lib/feature/'), findsOneWidget);
      expect(find.text('.hermes/'), findsNothing);
      expect(find.text(_s.cmbFilesChanged(1)), findsOneWidget);
      expect(badgeOf(env, server), 1);
      await endWork(tester);
    });

    // The plugin's count of a copy (`work.changes.dirty`) is raw
    // `git status`: with `--untracked-files=all` on this server, each file
    // under `.hermes/` apart. The badge counts what the copy's list shows.
    GitRepoStatus copyStatus(List<String> edited) => GitRepoStatus.tryParse({
      'branch': _branch,
      'changed': 1 + edited.length,
      'untracked': 1,
      'files': [
        {'path': '.hermes/', 'untracked': true},
        for (final path in edited) {'path': path, 'untracked': false},
      ],
    })!;
    const chat = 'chat-1';
    Map<String, dynamic> copyRow(int dirty, {bool ssh = false}) {
      final row =
          _inCopy(
              tThread(tWorking, tWorkingTitle, tWorkingSession, 'working'),
              _copy,
            )
            ..['changes'] = {'files': dirty, 'dirty': dirty}
            ..['origin'] = {'kind': 'chat', 'session': chat};
      if (ssh) {
        row['host'] = {
          'id': 'ssh_CasaAAAAAAAAAAAAAAAAAA',
          'kind': 'ssh',
          'label': 'casa',
        };
      }
      return row;
    }

    /// The chat's band, telling the chat its threads as chat_screen does
    /// (`onWorks` → `workWarmCopies`); what it was told last.
    Future<List<List<Work>>> band(
      WidgetTester tester,
      FakeWork env,
      _Repos server,
    ) async {
      final told = <List<Work>>[];
      final turns = ValueNotifier(0);
      addTearDown(turns.dispose);
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: Column(
              children: [
                const Spacer(),
                WorkChatBand(
                  connection: env.connection,
                  hub: env.hub,
                  sessions: const {chat},
                  session: chat,
                  profile: 'atlas',
                  finishedTurns: turns,
                  onWorks: (works) {
                    told.add(works);
                    workWarmCopies(
                      server,
                      env.connection.id,
                      works,
                      _repo,
                      sessions: const {chat},
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      );
      await settle(tester);
      return told;
    }

    int? copiesBadge(FakeWork env, List<Work> works) => workCambiosCount(
      null,
      works,
      _repo,
      sessions: const {chat},
      statusOf: (key) =>
          GitStatusCache.instance.statusOf(env.connection.id, key)?.changed,
    );

    /// The server's Hilos list [row] now, and the feed reads it again.
    Future<void> moved(
      WidgetTester tester,
      FakeWork env,
      Map<String, dynamic> row,
    ) async {
      serve(env, [row]);
      final feed = WorkFeed.acquire(env.connection, hub: env.hub);
      addTearDown(feed.release);
      await feed.refresh();
      await settle(tester);
    }

    testWidgets('a thread copy of this server: the badge counts its list, '
        'read before «Cambios» opens and again when the plugin says it '
        'moved', (tester) async {
      final env = FakeWork();
      serve(env, [copyRow(5)]);
      final server = _Repos({
        _copy: (
          status: copyStatus(['lib/sesion.dart']),
          files: const [],
          committed: const [],
        ),
      });
      final told = await band(tester, env, server);
      expect(told, hasLength(1));
      // The plugin said 5 (each file of `.hermes/`); its list shows 1.
      expect(copiesBadge(env, told.last), 1);
      // The agent edits one more file: the plugin's count moves, the band
      // tells the chat again and the copy is read again.
      server.repos[_copy] = (
        status: copyStatus(['lib/sesion.dart', 'lib/otro.dart']),
        files: const [],
        committed: const [],
      );
      await moved(tester, env, copyRow(6));
      expect(told, hasLength(2));
      expect(copiesBadge(env, told.last), 2);
      await endWork(tester);
    });

    testWidgets('a copy on another computer: «Cambios» keeps what it read '
        'under its own key, the badge counts it, and forgets it when the '
        'plugin says it moved', (tester) async {
      final env = FakeWork();
      serve(env, [copyRow(2, ssh: true)]);
      final server = _Repos({
        _copy: (
          status: copyStatus(['lib/sesion.dart']),
          files: const [],
          committed: const [],
        ),
      });
      final told = await band(tester, env, server);
      final work = told.last.single;
      expect(work.host.isSsh, isTrue);
      // Never read with this server's Git: the plugin's count.
      expect(GitStatusCache.instance.knows(env.connection.id, _copy), isFalse);
      expect(copiesBadge(env, told.last), 2);
      // Its «Cambios» reads it (here through a fake `work.git`) and keeps
      // it under its own key, not this server's folder of that path.
      final feed = WorkFeed.acquire(env.connection, hub: env.hub);
      addTearDown(feed.release);
      final source = workCambiosSource(feed, work, readOnly: true);
      expect(source.statusKey, workCopyStatusKey(work));
      expect(source.statusKey, isNot(_copy));
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: GitCambiosView(
              connectionId: env.connection.id,
              hereId: work.id,
              sources: [
                GitCambiosSource(
                  id: work.id,
                  repoPath: _copy,
                  thread: true,
                  gateway: server,
                  statusKey: source.statusKey,
                ),
              ],
            ),
          ),
        ),
      );
      await settle(tester);
      expect(GitStatusCache.instance.knows(env.connection.id, _copy), isFalse);
      expect(copiesBadge(env, told.last), 1);
      // The plugin's count moves: what was read is forgotten, and the
      // badge says the plugin's count until «Cambios» reads it again.
      final again = await band(tester, env, server);
      expect(copiesBadge(env, again.last), 1);
      await moved(tester, env, copyRow(3, ssh: true));
      expect(copiesBadge(env, again.last), 3);
      await endWork(tester);
    });
  });

  group('a thread\'s ⋯ «Cambios»', () {
    testWidgets('the same screen on its copy: filter, files, no agent '
        'line', (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      debugWorkChangesGateway = (_) => FakeGitHubGateway(
        files: const [
          GitReviewFile(path: 'lib/work_composer.dart', added: 3, removed: 1),
        ],
      );
      final env = FakeWork();
      env.client.answers['work.get'] = (_) => localWorkAnswer();
      await tester.pumpWidget(
        workApp(PaneHarness(env: env, workId: workLocalId, pane: WorkPane.git)),
      );
      await settle(tester);
      expect(_key('cambios-filter'), findsOneWidget);
      expect(find.text('lib/work_composer.dart'), findsOneWidget);
      expect(find.text(_s.cmbAskAgent), findsOneWidget);
      _noOldSurfaces();
      await endWork(tester);
    });
  });
}
