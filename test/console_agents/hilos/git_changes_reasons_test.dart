// A thread's «Cambios» never says «No hay cambios» without a reason (git
// mock s2/s4/s8), in the one panel (v31, G1): a folder that is not a
// repository says so, work already saved on the thread's branch is one
// scope away («Rama», `scope=branch`), and a server without the Git
// routes is a state. «Crear repositorio» is offered by the thread's copy
// in agent mode (its ⋯): the chat's Git panel, embedded, as WorkGitCopy
// draws it, here with its SSH run given.
//
// What the thread's own view did and the panel does not (carril cambios
// r2, 2 Dec; for the owner to decide): a status that cannot be read hides
// the list; «not a repository» hides files the server listed; no «Todo
// guardado» nor «Ver lo guardado» (the scope menu instead); «Sin soporte»
// has neither «Reintentar» nor pull to refresh; without SSH no line says
// why there is no «Crear repositorio»; that button is not disabled while
// it runs; a `git init` failing for no known reason reads again instead
// of saying it failed; no branch pill in the header; and the thread's own
// «Cambios» tab (with «Guardar») offers no «Crear repositorio» at all.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_scope.dart'
    show WorkPane;
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/models/git_review.dart';
import 'package:hermes_android/core/screens/git_hub_screen.dart';
import 'package:hermes_android/core/screens/git_review_screen.dart'
    show GitDiffScreen;
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/desktop_control_gateway.dart';
import 'package:hermes_android/core/services/git_review_controller.dart'
    show GitStatusCache;
import 'package:hermes_android/core/services/git_review_gateway.dart'
    show HermesGitReviewGateway;
import 'package:hermes_android/core/services/tui_gateway_client.dart';
import 'package:hermes_android/core/work_hermes/work_git_copy.dart';
import 'package:hermes_android/core/work_hermes/work_git_init.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_git_hub_gateway.dart';
import '../support/hilos_redesign_support.dart' show loadAppFonts;
import '../support/work_fake_client.dart';
import 'r2_panes_support.dart';

final Strings _s = StringsEs();

/// Where the fixture's thread runs its git (its worktree).
const _threadPath =
    '/home/me/work/tienda/.worktrees/arreglar-el-inicio-de-sesion';

/// The server's Git routes over HTTP, for the real client: missing (404).
final class _GitHttp extends DashboardClient {
  _GitHttp() : super(host: '127.0.0.1', port: 1, manualToken: 'unused');

  @override
  Future<Map<String, dynamic>> apiGetWithin(
    String endpoint, {
    required Duration timeout,
    bool retried = false,
  }) async {
    throw const DashboardHttpException(404, body: '{"detail":"Not Found"}');
  }
}

/// A file saved on the thread's branch.
const _saved = GitReviewFile(path: 'lib/tienda.dart', added: 31);

Finder _key(String key) => find.byKey(ValueKey(key));

/// The local thread's «Cambios» tab, its copy read with [git].
Future<void> _open(WidgetTester tester, HermesGitReviewGateway git) async {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  debugWorkChangesGateway = (_) => git;
  final env = FakeWork();
  env.client.answers['work.get'] = (_) => localWorkAnswer();
  await tester.pumpWidget(
    workApp(PaneHarness(env: env, workId: workLocalId, pane: WorkPane.changes)),
  );
  await settle(tester);
  await settle(tester);
}

/// The scope menu of the thread's copy, to [scope] (`branch`, ...).
Future<void> _scope(WidgetTester tester, String scope) async {
  await tester.tap(_key('ght-scope'));
  await settle(tester);
  await tester.tap(_key('ght-scope-$scope'));
  await settle(tester);
}

/// The thread's copy in agent mode (its ⋯), with [init] as its SSH run.
Future<void> _openCopy(
  WidgetTester tester,
  FakeGitHubGateway git, {
  WorkGitInit? init,
  Listenable? refreshSignal,
}) async {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    workApp(
      GitHubScreen(
        gateway: git,
        connectionId: 'c1',
        repoPath: _threadPath,
        embedded: true,
        agentSaves: true,
        refreshSignal: refreshSignal,
        findGitInit: () async => init,
      ),
    ),
  );
  await settle(tester);
  await settle(tester);
}

/// «Crear repositorio», confirmed.
Future<void> _create(WidgetTester tester) async {
  await tester.tap(_key('git-no-repo-create'));
  await settle(tester);
  await tester.tap(_key('hermes-confirm-dialog-confirm'));
}

/// Lets the notices' own time run out, then ends the test.
Future<void> _endCopy(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 10));
  await endWork(tester);
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    GitStatusCache.instance.clear();
  });
  tearDown(() {
    debugWorkChangesGateway = null;
    WorkFeed.disposeShared();
  });

  group('the thread\'s «Cambios» tab', () {
    testWidgets('a folder that is not a repository says so', (tester) async {
      await _open(tester, FakeGitHubGateway(status: null));
      expect(find.text(_s.hilNoChanges), findsNothing);
      expect(_key('git-state-not-repo'), findsOneWidget);
      expect(find.text(_s.gitNotRepo), findsOneWidget);
      await endWork(tester);
    });

    testWidgets('work saved on the branch: «Todo al día», then the files '
        'of the branch scope', (tester) async {
      final git = FakeGitHubGateway(
        status: const GitRepoStatus(branch: 'hermes/tienda', ahead: 2),
      )..branchFiles = const [_saved];
      await _open(tester, git);
      expect(find.text(_s.hilNoChanges), findsNothing);
      expect(_key('ght-clean'), findsOneWidget);
      expect(find.textContaining('tienda.dart'), findsNothing);

      // Opening it reads the branch again.
      git.calls.clear();
      await _scope(tester, 'branch');
      expect(git.calls, contains('list:branch'));
      expect(find.text('tienda.dart'), findsOneWidget);
      // A saved file is not thrown away here.
      expect(_key('ght-file-menu-lib/tienda.dart'), findsNothing);

      // Back to what is not saved: still all saved.
      await _scope(tester, 'uncommitted');
      expect(_key('ght-clean'), findsOneWidget);
      expect(find.textContaining('tienda.dart'), findsNothing);

      // A saved file's diff is the branch's, with nothing to discard.
      await _scope(tester, 'branch');
      await tester.tap(find.text('tienda.dart'));
      await settle(tester);
      expect(find.byType(GitDiffScreen), findsOneWidget);
      expect(git.calls, contains('diff:branch:lib/tienda.dart'));
      expect(git.calls, isNot(contains('diff:lib/tienda.dart:false')));
      expect(_key('git-diff-menu'), findsNothing);
      await endWork(tester);
    });

    testWidgets('back to the unsaved files, the same path reads its own '
        'diff', (tester) async {
      const path = 'lib/tienda.dart';
      final git = FakeGitHubGateway(
        status: const GitRepoStatus(branch: 'hermes/tienda', ahead: 2),
      )..branchFiles = const [GitReviewFile(path: path, added: 31)];
      await _open(tester, git);
      await _scope(tester, 'branch');
      await tester.tap(find.text('tienda.dart'));
      await settle(tester);
      expect(git.calls, contains('diff:branch:$path'));
      await tester.tap(_key('git-diff-back'));
      await settle(tester);

      // Saved work went away; the same path is now changed again.
      git
        ..branchFiles = const []
        ..files = [const GitReviewFile(path: path, added: 1)];
      await _scope(tester, 'uncommitted');
      expect(find.byType(GitDiffScreen), findsNothing);
      expect(find.text('tienda.dart'), findsOneWidget);
      git.calls.clear();
      await tester.tap(find.text('tienda.dart'));
      await settle(tester);
      expect(git.calls, contains('diff:$path:false'));
      expect(git.calls, isNot(contains('diff:branch:$path')));
      // Not saved: it can be thrown away again.
      expect(_key('git-diff-menu'), findsOneWidget);
      await endWork(tester);
    });

    testWidgets('a clean repository with nothing saved: «Todo al día»', (
      tester,
    ) async {
      await _open(tester, FakeGitHubGateway());
      expect(_key('ght-clean'), findsOneWidget);
      expect(find.text(_s.cmbUpToDate), findsOneWidget);
      expect(find.text(_s.cmbUpToDateOn('main')), findsOneWidget);
      expect(find.text(_s.hilGitAllSaved), findsNothing);
      await endWork(tester);
    });

    testWidgets('a server without the Git routes is a state', (tester) async {
      final git = FakeGitHubGateway()
        ..readFailure = const DesktopControlFailure(
          DesktopControlFailureKind.unsupported,
          code: 404,
        );
      await _open(tester, git);
      expect(_key('git-state-unsupported'), findsOneWidget);
      expect(find.text(_s.ghtUnsupportedBody), findsOneWidget);
      expect(find.text(_s.hilNoChanges), findsNothing);
      await endWork(tester);
    });

    testWidgets('the real client after a 404: the same state', (tester) async {
      final client = TuiGatewayClient(
        SavedConnection(
          id: 'git-404',
          label: '404',
          host: 'hermes.local',
          port: 8642,
          apiKey: 'k',
        ),
        dashboard: _GitHttp(),
        channelFactory: (_, _) => throw StateError('no socket expected'),
      );
      addTearDown(client.close);
      await _open(tester, client);
      expect(_key('git-state-unsupported'), findsOneWidget);
      expect(find.text(_s.ghtUnsupportedBody), findsOneWidget);
      await endWork(tester);
    });

    testWidgets('an older read of the branch never overwrites a reload', (
      tester,
    ) async {
      final git = FakeGitHubGateway(
        status: const GitRepoStatus(branch: 'hermes/tienda', ahead: 2),
      )..branchFiles = const [GitReviewFile(path: 'lib/viejo.dart', added: 1)];
      await _open(tester, git);
      // The branch scope's read waits, holding the old answer.
      final gate = Completer<void>();
      git.branchGate = gate;
      await _scope(tester, 'branch');
      // Meanwhile a pull reads the branch as it is now.
      git.branchFiles = const [GitReviewFile(path: 'lib/nuevo.dart', added: 2)];
      await tester.fling(
        _key('git-state-no-diffs'),
        const Offset(0, 400),
        1000,
      );
      await settle(tester);
      await settle(tester);
      expect(find.textContaining('nuevo.dart'), findsWidgets);

      gate.complete();
      await settle(tester);
      expect(find.textContaining('nuevo.dart'), findsWidgets);
      expect(find.textContaining('viejo.dart'), findsNothing);
      await endWork(tester);
    });

    testWidgets('the error\'s «Reintentar» reads again', (tester) async {
      final git = FakeGitHubGateway()..readFailure = Exception('down');
      await _open(tester, git);
      expect(_key('git-state-failed'), findsOneWidget);
      expect(find.text(_s.commonRetry), findsOneWidget);
      git
        ..readFailure = null
        ..files = [const GitReviewFile(path: 'lib/carrito.dart', added: 3)];
      await tester.tap(_key('git-retry'));
      await settle(tester);
      expect(_key('git-state-failed'), findsNothing);
      expect(find.text('carrito.dart'), findsOneWidget);
      await endWork(tester);
    });
  });

  group('«Crear repositorio» on the thread\'s copy', () {
    testWidgets('with SSH: confirmed, then read again', (tester) async {
      final made = <String>[];
      final git = FakeGitHubGateway(status: null);
      await _openCopy(
        tester,
        git,
        init: (path) async {
          made.add(path);
          git.status = const GitRepoStatus(branch: 'main');
        },
      );
      expect(_key('git-no-repo'), findsOneWidget);
      // m1472: «Esta carpeta no usa git», in a person's words.
      expect(find.text(_s.cmbNoGit), findsOneWidget);
      expect(find.text(_threadPath), findsOneWidget);
      await tester.tap(_key('git-no-repo-create'));
      await settle(tester);
      // One sentence of what is made, in the dialog, before anything runs:
      // the whole sentence with the path, not the state behind it.
      expect(find.text(_s.hilGitCreateRepoBody(_threadPath)), findsOneWidget);
      expect(made, isEmpty);
      await tester.tap(_key('hermes-confirm-dialog-confirm'));
      await settle(tester);
      await settle(tester);
      expect(made, [_threadPath]);
      expect(_key('git-no-repo'), findsNothing);
      expect(_key('ght-clean'), findsOneWidget);
      await _endCopy(tester);
    });

    testWidgets('without SSH: no button', (tester) async {
      await _openCopy(tester, FakeGitHubGateway(status: null));
      expect(_key('git-no-repo'), findsOneWidget);
      expect(_key('git-no-repo-create'), findsNothing);
      expect(find.text(_s.hilGitCreateRepo), findsNothing);
      await _endCopy(tester);
    });

    testWidgets('while it is made the button stays', (tester) async {
      final running = Completer<void>();
      var runs = 0;
      await _openCopy(
        tester,
        FakeGitHubGateway(status: null),
        init: (path) {
          runs++;
          return running.future;
        },
      );
      await _create(tester);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(runs, 1);
      expect(_key('git-no-repo-create'), findsOneWidget);
      running.complete();
      await settle(tester);
      // Still no repository: offered again.
      expect(_key('git-no-repo-create'), findsOneWidget);
      await _endCopy(tester);
    });

    testWidgets('no `git` on the server: the failure says so', (tester) async {
      await _openCopy(
        tester,
        FakeGitHubGateway(status: null),
        init: (path) async => throw const WorkGitInitNoGit(),
      );
      await _create(tester);
      await settle(tester);
      expect(
        find.text('${_s.hilGitCreateRepoFailed}\n${_s.hilGitCreateRepoNoGit}'),
        findsOneWidget,
      );
      await _endCopy(tester);
    });

    testWidgets('made, but the reread failed: no «another machine»', (
      tester,
    ) async {
      final git = FakeGitHubGateway(status: null);
      await _openCopy(
        tester,
        git,
        init: (path) async {
          git.readFailure = Exception('down');
        },
      );
      await _create(tester);
      await settle(tester);
      expect(find.text(_s.hilGitCreateRepoNotSeen), findsNothing);
      expect(_key('git-state-failed'), findsOneWidget);
      await _endCopy(tester);
    });

    testWidgets('made while another read runs: the next read decides', (
      tester,
    ) async {
      final made = Completer<void>();
      final reading = Completer<void>();
      final tick = ValueNotifier(0);
      addTearDown(tick.dispose);
      final git = FakeGitHubGateway(status: null);
      await _openCopy(
        tester,
        git,
        init: (path) => made.future,
        refreshSignal: tick,
      );
      await _create(tester);
      await tester.pump();
      // A reload starts and waits on the status while git init runs.
      git.statusGate = reading;
      tick.value++;
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      // The tick did start that reload: it took the gate and waits on it.
      expect(git.statusGate, isNull);
      made.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // The read run after git init still sees no repository: said, without
      // waiting on the older one.
      expect(find.text(_s.hilGitCreateRepoNotSeen), findsOneWidget);
      reading.complete();
      await settle(tester);
      // The older read answers late: said once, nothing else changes.
      expect(find.text(_s.hilGitCreateRepoNotSeen), findsOneWidget);
      expect(_key('git-no-repo'), findsOneWidget);
      await _endCopy(tester);
    });

    testWidgets('made but still not seen: another machine is said', (
      tester,
    ) async {
      final made = <String>[];
      await _openCopy(
        tester,
        FakeGitHubGateway(status: null),
        init: (path) async => made.add(path),
      );
      await _create(tester);
      await settle(tester);
      expect(made, hasLength(1));
      expect(_key('git-no-repo'), findsOneWidget);
      expect(find.text(_s.hilGitCreateRepoNotSeen), findsOneWidget);
      await _endCopy(tester);
    });

    testWidgets('a run that timed out but made it is no failure', (
      tester,
    ) async {
      final git = FakeGitHubGateway(status: null);
      await _openCopy(
        tester,
        git,
        init: (path) async {
          git.status = const GitRepoStatus(branch: 'main');
          throw TimeoutException('ssh');
        },
      );
      await _create(tester);
      await settle(tester);
      expect(find.textContaining(_s.hilGitCreateRepoFailed), findsNothing);
      expect(_key('git-no-repo'), findsNothing);
      await _endCopy(tester);
    });

    testWidgets('an older read says «no repo», the next fails: nothing '
        'said', (tester) async {
      final made = Completer<void>();
      final reading = Completer<void>();
      final tick = ValueNotifier(0);
      addTearDown(tick.dispose);
      final git = FakeGitHubGateway(status: null);
      await _openCopy(
        tester,
        git,
        init: (path) => made.future,
        refreshSignal: tick,
      );
      await _create(tester);
      await tester.pump();
      // An older read, started before git init ends, waits on the status.
      git.statusGate = reading;
      tick.value++;
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(git.statusGate, isNull);
      // The read after git init fails...
      git.readFailure = Exception('down');
      made.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // ...and the older one, answering late, sees no repository.
      git.readFailure = null;
      reading.complete();
      await settle(tester);
      expect(find.text(_s.hilGitCreateRepoNotSeen), findsNothing);
      expect(_key('git-state-failed'), findsOneWidget);
      await _endCopy(tester);
    });
  });

  test('with nothing to save a branch is said by its name alone', () {
    for (final strings in Strings.supportedLocales.map(lookupStrings)) {
      final zero = strings.hilBranchUnsaved('dev', 0);
      expect(zero, contains('dev'));
      expect(zero, isNot(contains('0')));
      expect(strings.hilBranchUnsaved('dev', 3), contains('3'));
    }
    expect(_s.hilBranchUnsaved('dev', 0), 'Rama dev');
  });
}
