// The one «Cambios» (v29-v31 and the Git section of v34; owner's
// decisions of 1 Dec), as m1472 (the owner, 6 Dec) redrew it: the agent saves,
// so no «Guardar» (G9); Commits and Ramas are gone from it (G3); a clean
// thread says «Este hilo no ha cambiado archivos», not «Todo al día»
// (G4); a folder without git says so and can still become a repository
// or be changed (G5, G6, G7); the filter «Este hilo | Todos los hilos»
// replaces the chip per agent (G2) and the ⋯ count adds the threads'
// copies (G8).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_changes_panel.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_scope.dart'
    show WorkPane;
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/models/desktop_control_center.dart'
    show ProjectGitBranch;
import 'package:hermes_android/core/models/git_hub.dart';
import 'package:hermes_android/core/models/git_review.dart';
import 'package:hermes_android/core/screens/git_hub_screen.dart';
import 'package:hermes_android/core/services/git_review_controller.dart';
import 'package:hermes_android/core/services/session_pull_requests.dart'
    show PullRequestInfo, PullRequestList;
import 'package:hermes_android/core/work_hermes/work_git_copy.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_git_hub_gateway.dart';
import '../support/fake_console_agents_server.dart';
import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';
import 'r2_panes_support.dart';
import 't_agents_scenario.dart';

final Strings _s = StringsEs();

const _repo = '/home/me/tienda';
const _copy = '/home/me/tienda/.worktrees/arreglar-sesion-4f2a';
const _branch = 'hermes/arreglar-boton-enviar';

Finder _key(String key) => find.byKey(ValueKey(key));

FakeGitHubGateway _gateway({
  GitRepoStatus? status = const GitRepoStatus(branch: _branch, changed: 1),
  List<GitReviewFile> files = const [
    GitReviewFile(path: 'lib/work_composer.dart', added: 3, removed: 1),
  ],
}) =>
    FakeGitHubGateway(
        status: status,
        files: files,
        branches: const [
          ProjectGitBranch(name: _branch, checkedOut: true),
          ProjectGitBranch(name: 'main', isDefault: true),
          ProjectGitBranch(name: 'origin/main', isRemote: true),
        ],
      )
      ..commitContext = const GitCommitContext(
        recentSubjects: [
          'Recalcula _canSend al acabar la grabación',
          'Prueba de envío tras un audio',
          'README: Console 1.4.4',
        ],
      )
      ..pullRequests = const PullRequestList(
        ghReady: true,
        prs: [
          PullRequestInfo(
            branch: _branch,
            number: 12,
            state: 'open',
            draft: false,
            title: 'Arreglar el botón enviar',
            url: 'https://github.com/o/r/pull/12',
          ),
        ],
      );

Future<void> _pump(
  WidgetTester tester,
  FakeGitHubGateway gateway, {
  bool agentSaves = true,
  VoidCallback? onChooseFolder,
  List<String>? inits,
}) async {
  tester.view.physicalSize = const Size(412, 892);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    workApp(
      GitHubScreen(
        gateway: gateway,
        connectionId: 'c1',
        repoPath: _repo,
        agentSaves: agentSaves,
        onChooseFolder: onChooseFolder,
        findGitInit: inits == null
            ? null
            : () async => (path) async {
                inits.add(path);
              },
      ),
    ),
  );
  await settle(tester);
}

Map<String, dynamic> _inFolder(Map<String, dynamic> row, {int dirty = 0}) => row
  ..['folder'] = _repo
  ..['changes'] = {'files': dirty, 'dirty': dirty}
  ..['worktree'] = {
    'path': _copy,
    'branch': 'hermes/arreglar-sesion',
    'base': 'main',
    'repo_root': _repo,
  };

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    GitStatusCache.instance.clear();
    debugWorkChangesGateway = (_) => FakeGitHubGateway();
  });
  tearDown(() => debugWorkChangesGateway = null);

  group('G9 · no «Guardar» in agent mode (v31-c2)', () {
    testWidgets('no commit bar, ship row nor write; no line about who '
        'saves (m1472)', (tester) async {
      await _pump(tester, _gateway());
      expect(find.text('lib/work_composer.dart'), findsOneWidget);
      expect(_key('git-commit-bar'), findsNothing);
      expect(_key('git-commit-message'), findsNothing);
      expect(_key('ght-ship-row'), findsNothing);
      expect(_key('ght-stage-all'), findsNothing);
      expect(_key('ght-file-menu-lib/work_composer.dart'), findsNothing);
      // Not «Solo lectura»: the server may write, the agent does it.
      expect(_key('ght-read-only'), findsNothing);
      expect(_key('git-agent-saves'), findsNothing);
      expect(find.text(_s.cmbAgentSaves), findsNothing);
    });

    testWidgets('outside agent mode the commit bar stays', (tester) async {
      await _pump(tester, _gateway(), agentSaves: false);
      expect(_key('git-commit-bar'), findsOneWidget);
      expect(_key('git-agent-saves'), findsNothing);
      expect(_key('git-repo-sections'), findsNothing);
    });
  });

  group('G3 · G4 · m1472', () {
    testWidgets('no Commits nor Ramas; nothing changed is «Este hilo no ha '
        'cambiado archivos», never «Todo al día»', (tester) async {
      await _pump(tester, _gateway(files: const []));
      expect(_key('git-repo-commits'), findsNothing);
      expect(_key('git-repo-branches'), findsNothing);
      expect(_key('cambios-thread-clean'), findsOneWidget);
      expect(find.text(_s.cmbThreadClean), findsOneWidget);
      expect(_key('git-up-to-date'), findsNothing);
      expect(find.text(_s.cmbUpToDate), findsNothing);
      expect(
        find.text(
          '${_s.cmbPlaceFolder('tienda')} · ${_s.cmbPlaceBranch(_branch)}',
        ),
        findsOneWidget,
      );
    });
  });

  group('G5 · G6 · G7 · no repository (v31-c7)', () {
    testWidgets('says what the panel is for, names the folder; choose a '
        'folder and create the repository from here', (tester) async {
      final inits = <String>[];
      var chosen = 0;
      await _pump(
        tester,
        _gateway(status: null),
        onChooseFolder: () => chosen++,
        inits: inits,
      );
      expect(_key('cambios-no-git'), findsOneWidget);
      expect(find.text(_s.cmbNoGit), findsOneWidget);
      expect(find.text(_s.cmbNoGitBody), findsOneWidget);
      expect(find.text(_s.cmbPlaceFolder('tienda')), findsOneWidget);
      expect(find.text(_s.cmbNoRepoTitle), findsNothing);
      await tester.tap(_key('git-no-repo-folder-pick'));
      await settle(tester);
      expect(chosen, 1);
      await tester.tap(_key('git-no-repo-create'));
      await settle(tester);
      expect(_key('hermes-confirm-dialog'), findsOneWidget);
      expect(inits, isEmpty);
      await tester.tap(_key('hermes-confirm-dialog-confirm'));
      await settle(tester);
      expect(inits, [_repo]);
    });

    testWidgets('without a way to make it (no SSH), no create button', (
      tester,
    ) async {
      await _pump(tester, _gateway(status: null), onChooseFolder: () {});
      expect(_key('cambios-no-git'), findsOneWidget);
      expect(_key('git-no-repo-create'), findsNothing);
      expect(_key('git-no-repo-folder-pick'), findsOneWidget);
    });
  });

  group('G2 · m1472: the filter, not a chip per agent', () {
    testWidgets('«Este hilo» is the thread\'s copy; «Todos los hilos» adds '
        'the chat\'s own files, each under who made it', (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final env = FakeWork();
      serve(env, [
        _inFolder(tThread(tWorking, tWorkingTitle, tWorkingSession, 'working')),
      ]);
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: WorkChatCambiosPanel(
              connection: env.connection,
              hub: env.hub,
              folder: _repo,
              changes: GitHubScreen(
                gateway: _gateway(),
                connectionId: env.connection.id,
                repoPath: _repo,
                agentSaves: true,
              ),
            ),
          ),
        ),
      );
      await settle(tester);
      expect(find.text(_s.cmbWholeChat), findsNothing);
      expect(_key('work-changes-chips'), findsNothing);
      expect(_key('cambios-filter'), findsOneWidget);
      expect(
        find.text(_s.hilBranchUnsaved('hermes/arreglar-sesion', 0)),
        findsOneWidget,
      );
      expect(find.textContaining(tWorkingTitle), findsNothing);
      // The fake answers the same file for every folder.
      expect(
        _key('cambios-file-$tWorking-lib/work_composer.dart'),
        findsOneWidget,
      );
      expect(_key('cambios-file-chat-lib/work_composer.dart'), findsNothing);
      await tester.tap(find.text(_s.cmbAllThreads));
      await settle(tester);
      expect(
        _key('cambios-file-$tWorking-lib/work_composer.dart'),
        findsOneWidget,
      );
      expect(_key('cambios-file-chat-lib/work_composer.dart'), findsOneWidget);
      final feed = WorkFeed.acquire(env.connection, hub: env.hub);
      addTearDown(feed.release);
      final agent = feed.agentLabel(feed.work(tWorking)!.coder!.agent);
      expect(
        find.descendant(
          of: _key('cambios-file-$tWorking-lib/work_composer.dart'),
          matching: find.text(agent),
        ),
        findsOneWidget,
      );
      expect(_key('git-agent-saves'), findsNothing);
      await endWork(tester);
    });
  });

  group('G8 · the ⋯ count adds the threads', () {
    testWidgets('the chat\'s files plus its copies\' unsaved ones', (
      tester,
    ) async {
      final env = FakeWork();
      serve(env, [
        _inFolder(
          tThread(tWorking, tWorkingTitle, tWorkingSession, 'working'),
          dirty: 2,
        ),
        // Working in the chat's folder itself: already in the chat's count.
        _inFolder(
          tThread(tAsking, tAskingTitle, tAskingSession, 'asking'),
          dirty: 5,
        )..['worktree'] = null,
      ]);
      await tester.pumpWidget(const SizedBox());
      final feed = WorkFeed.acquire(env.connection, hub: env.hub);
      addTearDown(feed.release);
      await settle(tester);
      expect(feed.works, hasLength(2));
      expect(workCambiosCount(3, feed.works, _repo), 5);
      expect(workCambiosCount(null, feed.works, _repo), 2);
      expect(workCambiosCount(3, feed.works, '/otra'), 3);
      // Once the panel read the copy, its Git status counts: the same
      // files «Todo el chat» lists.
      expect(
        workCambiosCount(
          3,
          feed.works,
          _repo,
          statusOf: (path) => path == _copy ? 4 : null,
        ),
        7,
      );
      await endWork(tester);
    });
  });

  group('G1 · the thread\'s «Cambios» tab is the same panel', () {
    // Owner, 30 Nov (carril cambios r2, point 4): the thread's «Cambios»
    // keeps its «Guardar». The chat's «Todo el chat» stays read-only (G9).
    testWidgets('a thread of this server: the one panel, with «Guardar»', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      debugWorkChangesGateway = (_) => _gateway();
      final env = FakeWork();
      env.client.answers['work.get'] = (_) => localWorkAnswer();
      await tester.pumpWidget(
        workApp(
          PaneHarness(env: env, workId: workLocalId, pane: WorkPane.changes),
        ),
      );
      await settle(tester);
      expect(find.byType(WorkChangesPanel), findsOneWidget);
      // The thread's copy is the chat's Git panel, inside the one panel.
      expect(
        find.descendant(
          of: find.byType(WorkChangesPanel),
          matching: find.byType(GitHubScreen),
        ),
        findsOneWidget,
      );
      expect(find.text('work_composer.dart'), findsOneWidget);
      expect(_key('git-commit-bar'), findsOneWidget);
      // The thread saves: no line saying the agent does.
      expect(find.text(_s.cmbAgentSaves), findsNothing);
      for (final key in [
        'p-changes-actions',
        'work-ask-changes',
        'work-push',
      ]) {
        expect(_key(key), findsNothing, reason: key);
      }
      await endWork(tester);
    });

    testWidgets('a read-only thread: the one panel, no «Guardar»', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      debugWorkChangesGateway = (_) => _gateway()..writes = false;
      final env = FakeWork();
      env.client.answers['work.get'] = (_) => localWorkAnswer();
      await tester.pumpWidget(
        workApp(
          PaneHarness(env: env, workId: workLocalId, pane: WorkPane.changes),
        ),
      );
      await settle(tester);
      expect(find.text('work_composer.dart'), findsOneWidget);
      expect(_key('git-commit-bar'), findsNothing);
      await endWork(tester);
    });

    testWidgets('a thread on an SSH computer: the same panel, read through '
        'work.git', (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final env = FakeWork();
      env.client.answers['work.get'] = (_) => sshWorkAnswer();
      // The plugin lists the copy's files; nothing else is asked here.
      env.client.answers['work.git'] = (p) => p['op'] == 'list'
          ? FakeConsoleAgentsServer.resultOf('work.git')
          : <String, dynamic>{};
      await tester.pumpWidget(
        workApp(
          PaneHarness(env: env, workId: workSshId, pane: WorkPane.changes),
        ),
      );
      await settle(tester);
      expect(find.byType(WorkChangesPanel), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(WorkChangesPanel),
          matching: find.byType(GitHubScreen),
        ),
        findsOneWidget,
      );
      // The files of the plugin's answer, with the thread's «Guardar».
      expect(find.text('ajustes.js'), findsOneWidget);
      expect(find.text('sesion.js'), findsOneWidget);
      expect(_key('git-commit-bar'), findsOneWidget);
      expect(_key('git-state-failed'), findsNothing);
      expect(_key('p-changes-actions'), findsNothing);
      final asked = env.client.sent('work.git');
      expect(
        asked.any((p) => p['op'] == 'list' && p['work'] == workSshId),
        isTrue,
      );
      expect(tester.takeException(), isNull);
      await endWork(tester);
    });

    testWidgets('a thread\'s folder that is no repository can become one', (
      tester,
    ) async {
      final inits = <String>[];
      await tester.pumpWidget(
        workApp(
          GitHubScreen(
            gateway: _gateway(status: null),
            connectionId: 'c1',
            repoPath: _copy,
            embedded: true,
            agentSaves: true,
            findGitInit: () async =>
                (path) async => inits.add(path),
          ),
        ),
      );
      await settle(tester);
      expect(find.text(_s.cmbNoGit), findsOneWidget);
      expect(find.text(_s.cmbNoRepoTitle), findsNothing);
      await tester.tap(_key('git-no-repo-create'));
      await settle(tester);
      await tester.tap(_key('hermes-confirm-dialog-confirm'));
      await settle(tester);
      expect(inits, [_copy]);
    });
  });
}
