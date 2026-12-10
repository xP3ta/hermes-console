// The panes of a thread, second round (mocks f3, f5, f10; PROTOCOL §10.9,
// §10.19): the terminal inside the pane from the app's SSH, from the
// server's SSH to another computer, or at the dashboard's address; the
// files of a thread on an SSH computer; «Cambios», the one panel on the
// thread's copy (v31, G1), here or read through `work.git` on an SSH
// computer; the files of the thread's own pull request.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_changes_panel.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_forge_view.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_panes.dart'
    show workTerminalLine;
import 'package:hermes_android/core/console_agents/ui/work/work_scope.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_terminal_pane.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/models/git_hub.dart';
import 'package:hermes_android/core/models/git_review.dart';
import 'package:hermes_android/core/work_hermes/work_git_copy.dart'
    show debugWorkChangesGateway;
import 'package:hermes_android/l10n/app_localizations_es.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_git_hub_gateway.dart';
import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';
import 'r2_panes_support.dart';

final _s = StringsEs();

const _sizes = <String, Size>{
  'cover': Size(360, 780),
  'fold on its side': Size(933, 704),
};

void _view(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> _checkTargets(WidgetTester tester) async {
  expect(tester.takeException(), isNull);
  await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
}

/// The thread's own pull request's files over the fake's branch scope,
/// as the thread's own view read them.
final class _BranchPrFiles implements WorkPrFiles {
  _BranchPrFiles(this.git, this.path);

  final FakeGitHubGateway git;
  final String path;

  @override
  Future<int?> ownNumber() async {
    final number = (await git.gitShipInfo(path)).pullRequest?.number ?? 0;
    return number > 0 ? number : null;
  }

  @override
  Future<List<GitReviewFile>> files() async =>
      (await git.gitReviewList(path, scope: GitReviewScope.branch)).files;

  @override
  Future<GitReviewDiff> diff(GitReviewFile file) =>
      git.gitReviewDiff(path, file, scope: GitReviewScope.branch);
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  // Centred: a row at the very edge of a scrolled pane can stay a pixel out.
  await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
  await tester.pump();
  await tester.tap(finder);
  await settle(tester);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });
  tearDown(() {
    debugWorkSshConfigured = null;
    debugWorkSshTerminal = null;
    debugWorkSshSend = null;
    debugWorkTerminalChannel = null;
    debugWorkChangesGateway = null;
  });

  group('where the terminal comes from', () {
    test('the order of the guide', () {
      WorkTerminalSource pick({
        bool sshHost = false,
        bool ssh = false,
        bool shell = false,
        bool url = false,
        bool readOnly = false,
      }) => workTerminalSourceFor(
        sshHost: sshHost,
        sshConfigured: ssh,
        hostShell: shell,
        workTerminal: url,
        readOnly: readOnly,
      );
      expect(pick(ssh: true, url: true), WorkTerminalSource.ssh);
      expect(pick(url: true), WorkTerminalSource.dashboard);
      expect(pick(), WorkTerminalSource.none);
      expect(
        pick(sshHost: true, ssh: true, shell: true, url: true),
        WorkTerminalSource.viaServer,
      );
      expect(
        pick(sshHost: true, ssh: true, url: true),
        WorkTerminalSource.dashboard,
      );
      expect(pick(sshHost: true, url: true), WorkTerminalSource.dashboard);
      expect(pick(sshHost: true, ssh: true), WorkTerminalSource.none);
      // The plugin's terminals are the owner's: not on a read-only link.
      expect(pick(url: true, readOnly: true), WorkTerminalSource.none);
    });

    testWidgets('a thread here, with the app\'s SSH: in the pane, in its '
        'folder', (tester) async {
      final env = FakeWork();
      final shown = <String?>[];
      final sent = <String>[];
      debugWorkSshConfigured = (_) async => true;
      debugWorkSshTerminal = (_, command) {
        shown.add(command);
        return const SizedBox(key: ValueKey('fake-ssh-terminal'));
      };
      debugWorkSshSend = (_, line) => sent.add(line);
      await tester.pumpWidget(
        workApp(
          PaneHarness(env: env, workId: workLocalId, pane: WorkPane.terminal),
        ),
      );
      await settle(tester);
      expect(find.byKey(const ValueKey('fake-ssh-terminal')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('work-terminal-source-ssh')),
        findsOneWidget,
      );
      const folder =
          '/home/me/work/tienda/.worktrees/arreglar-el-inicio-de-sesion';
      expect(shown.single, workTerminalLine(folder));
      expect(shown.single, startsWith('cd -- '));
      await _tap(tester, find.byKey(const ValueKey('work-quick-git status')));
      expect(sent.single, workTerminalLine(folder, 'git status'));
      expect(env.client.sent('work.terminal'), isEmpty);
      await endWork(tester);
    });

    testWidgets('a thread on another computer: the server\'s exact ssh', (
      tester,
    ) async {
      final env = FakeWork();
      env.client.answers['work.get'] = (_) => sshWorkAnswer();
      final shown = <String?>[];
      final sent = <String>[];
      debugWorkSshConfigured = (_) async => true;
      debugWorkSshTerminal = (_, command) {
        shown.add(command);
        return const SizedBox(key: ValueKey('fake-ssh-terminal'));
      };
      debugWorkSshSend = (_, line) => sent.add(line);
      await tester.pumpWidget(
        workApp(
          PaneHarness(env: env, workId: workSshId, pane: WorkPane.terminal),
        ),
      );
      await settle(tester);
      expect(env.client.sent('work.shell').single, {'work': workSshId});
      final via =
          (FakeConsoleAgentsServer.resultOf('work.shell')['via_server']
              as Map)['command'];
      expect(shown.single, via);
      expect(find.text(_s.hilPTermViaServer('casa')), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('work-quick-npm test')));
      expect(sent.single, 'npm test');
      await endWork(tester);
    });

    for (final MapEntry(key: name, value: size) in _sizes.entries) {
      for (final scale in const [1.0, 1.6]) {
        testWidgets(
          'without SSH: the dashboard terminal, $name, text × $scale',
          (tester) async {
            final semantics = tester.ensureSemantics();
            _view(tester, size);
            final env = FakeWork();
            final dials = <FakeTerminalChannel>[];
            debugWorkSshConfigured = (_) async => false;
            debugWorkTerminalChannel = (uri, headers) {
              final channel = FakeTerminalChannel(uri, headers);
              dials.add(channel);
              return channel;
            };
            await tester.pumpWidget(
              workApp(
                PaneHarness(
                  env: env,
                  workId: workLocalId,
                  pane: WorkPane.terminal,
                ),
                textScale: scale,
              ),
            );
            await settle(tester);
            expect(env.client.sent('work.terminal').single, {
              'work': workLocalId,
            });
            expect(dials, hasLength(1));
            expect(dials.single.uri.queryParameters['cols'], isNot('0'));
            dials.single.meta();
            await settle(tester);
            expect(
              find.byKey(const ValueKey('work-terminal-surface')),
              findsOneWidget,
            );
            await _tap(
              tester,
              find.byKey(const ValueKey('work-quick-git log --oneline -20')),
            );
            expect(dials.single.sent.last, 'git log --oneline -20\r');
            // The key row is the app's own terminal dock, here with 48 dp
            // keys (the other terminals keep their 44 dp).
            expect(tester.takeException(), isNull);
            await _checkTargets(tester);
            // The shell says it exited: the pane offers another.
            dials.single.close(4410, 'Process exited');
            await settle(tester);
            expect(find.text(_s.hilPTermExited), findsOneWidget);
            expect(
              find.byKey(const ValueKey('work-terminal-action')),
              findsOneWidget,
            );
            await _checkTargets(tester);
            semantics.dispose();
            await endWork(tester);
          },
        );
      }
    }

    testWidgets('neither SSH nor the dashboard terminal: says why', (
      tester,
    ) async {
      final env = FakeWork(
        features: [
          for (final f in FakeConsoleAgentsServer.allFeatures)
            if (f != WorkFeature.workTerminal) f,
        ],
      );
      debugWorkSshConfigured = (_) async => false;
      await tester.pumpWidget(
        workApp(
          PaneHarness(env: env, workId: workLocalId, pane: WorkPane.terminal),
          textScale: 1.6,
        ),
      );
      await settle(tester);
      expect(find.text(_s.hilPTermNone), findsOneWidget);
      expect(find.text(_s.hilPTermSetUpSsh), findsOneWidget);
      expect(env.client.sent('work.terminal'), isEmpty);
      await _checkTargets(tester);
      await endWork(tester);
    });
  });

  group('files of a thread on an SSH computer (§10.9 c10)', () {
    for (final MapEntry(key: name, value: size) in _sizes.entries) {
      testWidgets('listed with work.files, $name', (tester) async {
        final semantics = tester.ensureSemantics();
        _view(tester, size);
        final env = FakeWork();
        env.client.answers['work.get'] = (_) => sshWorkAnswer();
        await tester.pumpWidget(
          workApp(
            PaneHarness(env: env, workId: workSshId, pane: WorkPane.files),
            textScale: 1.6,
          ),
        );
        await settle(tester);
        final listed = env.client.sent('work.files').first;
        expect(listed['op'], 'list');
        expect(listed['work'], workSshId);
        expect(find.text('sesion.js'), findsOneWidget);
        expect(find.text('pruebas'), findsOneWidget);
        await _checkTargets(tester);
        semantics.dispose();
        await endWork(tester);
      });
    }

    testWidgets('a file is read as source; a credentials file is refused', (
      tester,
    ) async {
      final env = FakeWork();
      env.client.answers['work.get'] = (_) => sshWorkAnswer();
      await tester.pumpWidget(
        workApp(PaneHarness(env: env, workId: workSshId, pane: WorkPane.files)),
      );
      await settle(tester);
      await _tap(tester, find.text('sesion.js'));
      final read = env.client.sent('work.files').last;
      expect(read['op'], 'read');
      expect(find.text(_s.hilPFileNoPreview), findsOneWidget);
      tester.state<NavigatorState>(find.byType(Navigator).first).pop();
      await settle(tester);
      env.client.answers['work.files'] = (p) => throw ConsoleAgentsRpcException(
        method: 'work.files',
        code: -32000,
        reason: ConsoleAgentsRpcReason.outsideFolder,
        message: 'credential files are not shown',
      );
      await _tap(tester, find.text('ajustes.js'));
      expect(find.text(_s.hilErrOutsideFolder), findsOneWidget);
      await endWork(tester);
    });

    testWidgets('without host_files it says the folder is elsewhere', (
      tester,
    ) async {
      final env = FakeWork(
        features: [
          for (final f in FakeConsoleAgentsServer.allFeatures)
            if (f != WorkFeature.hostFiles) f,
        ],
      );
      env.client.answers['work.get'] = (_) => sshWorkAnswer();
      await tester.pumpWidget(
        workApp(PaneHarness(env: env, workId: workSshId, pane: WorkPane.files)),
      );
      await settle(tester);
      expect(find.byKey(const ValueKey('work-other-computer')), findsOneWidget);
      expect(env.client.sent('work.files'), isEmpty);
      await endWork(tester);
    });
  });

  group('«Cambios» (mock f3)', () {
    for (final MapEntry(key: name, value: size) in _sizes.entries) {
      // Owner, 29 nov (mock 08): no «Nota al guardar». Owner, 30 Nov: the
      // thread's «Cambios» keeps «Guardar», and nothing is committed
      // until it is used.
      testWidgets('no note; «Guardar», nothing committed on opening, '
          '$name', (tester) async {
        final semantics = tester.ensureSemantics();
        _view(tester, size);
        final env = FakeWork();
        env.client.answers['work.get'] = (_) => localWorkAnswer();
        final git = FakeGitHubGateway(
          files: const [GitReviewFile(path: 'src/sesion.js', added: 28)],
        );
        debugWorkChangesGateway = (_) => git;
        await tester.pumpWidget(
          workApp(
            PaneHarness(env: env, workId: workLocalId, pane: WorkPane.changes),
            textScale: 1.6,
          ),
        );
        await settle(tester);
        expect(find.byType(WorkChangesPanel), findsOneWidget);
        expect(find.byKey(const ValueKey('work-save-note')), findsNothing);
        expect(find.text(_s.hilSaveNote), findsNothing);
        expect(
          find.byKey(const ValueKey('git-file-src/sesion.js')),
          findsOneWidget,
        );
        await _checkTargets(tester);
        expect(find.byKey(const ValueKey('git-commit-bar')), findsOneWidget);
        expect(git.calls, isNot(contains('commit')));
        expect(git.commits, isEmpty);
        semantics.dispose();
        await endWork(tester);
      });
    }

    // G9 (owner 1 Dec, v31): the agent pushes when told in the chat; the
    // thread's «Guardar» (owner, 30 Nov) is no «Subir» of its own.
    testWidgets('no «Subir» with commits to send: nothing is pushed here', (
      tester,
    ) async {
      final env = FakeWork();
      env.client.answers['work.get'] = (_) => localWorkAnswer(
        changes: {
          'files': 2,
          'additions': 31,
          'deletions': 6,
          'dirty': 0,
          'ahead': 2,
          'upstream': false,
          'checked_at': 1795800109.0,
        },
      );
      final git = FakeGitHubGateway();
      debugWorkChangesGateway = (_) => git;
      await tester.pumpWidget(
        workApp(
          PaneHarness(env: env, workId: workLocalId, pane: WorkPane.changes),
        ),
      );
      await settle(tester);
      expect(find.byType(WorkChangesPanel), findsOneWidget);
      expect(find.byKey(const ValueKey('work-save')), findsNothing);
      expect(find.byKey(const ValueKey('work-push')), findsNothing);
      expect(find.byKey(const ValueKey('ght-ship-row')), findsNothing);
      expect(find.text(_s.hilPPushNew(2)), findsNothing);
      expect(git.calls, isNot(contains('push')));
      expect(git.calls, isNot(contains('commit+push')));
      expect(git.pushed, isEmpty);
      await endWork(tester);
    });

    testWidgets('a repository without a remote: no «Subir», no note', (
      tester,
    ) async {
      final env = FakeWork();
      env.client.answers['work.get'] = (_) => localWorkAnswer(
        changes: {
          'files': 0,
          'additions': 0,
          'deletions': 0,
          'dirty': 0,
          'ahead': 0,
          'upstream': null,
          'checked_at': 1795800109.0,
        },
      );
      debugWorkChangesGateway = (_) => FakeGitHubGateway();
      await tester.pumpWidget(
        workApp(
          PaneHarness(env: env, workId: workLocalId, pane: WorkPane.changes),
        ),
      );
      await settle(tester);
      // Nothing to save: «Todo al día».
      expect(find.byKey(const ValueKey('ght-clean')), findsOneWidget);
      expect(find.byKey(const ValueKey('work-push')), findsNothing);
      expect(find.byKey(const ValueKey('work-no-remote')), findsNothing);
      expect(find.byKey(const ValueKey('ght-ship-row')), findsNothing);
      await endWork(tester);
    });

    testWidgets('on an SSH computer: listed through work.git, no push here, '
        'the list stays when the count changes', (tester) async {
      final env = FakeWork();
      var changes = <String, dynamic>{
        'files': 1,
        'additions': 3,
        'deletions': 2,
        'dirty': 0,
        'ahead': 1,
        'upstream': true,
        'checked_at': 1.0,
      };
      env.client.answers['work.get'] = (_) => sshWorkAnswer(changes: changes);
      Completer<void>? hold;
      env.client.answers['work.git'] = (p) async {
        if (p['op'] == 'list') {
          final gate = hold;
          if (gate != null) await gate.future;
          return FakeConsoleAgentsServer.resultOf('work.git');
        }
        return <String, dynamic>{};
      };
      await tester.pumpWidget(
        workApp(
          PaneHarness(env: env, workId: workSshId, pane: WorkPane.changes),
        ),
      );
      await settle(tester);
      // The one panel (G1) on the thread's copy, read by the plugin's
      // `work.git` (§10.9): only reads, never a push nor a commit.
      expect(find.byType(WorkChangesPanel), findsOneWidget);
      final asked = env.client.sent('work.git');
      expect(
        asked.where((p) => p['op'] == 'list' && p['work'] == workSshId),
        isNotEmpty,
      );
      expect(asked.where((p) => p['op'] != 'list'), isEmpty);
      expect(find.byKey(const ValueKey('git-file-list')), findsOneWidget);
      for (final path in ['src/sesion.js', 'src/ajustes.js']) {
        expect(find.byKey(ValueKey('git-file-$path')), findsOneWidget);
      }
      expect(find.byKey(const ValueKey('work-push')), findsNothing);
      expect(find.byKey(const ValueKey('ght-ship-row')), findsNothing);
      // A new count of the changes never blanks the list.
      hold = Completer<void>();
      changes = {...changes, 'checked_at': 2.0};
      final feed = WorkFeed.acquire(env.connection, hub: env.hub);
      feed.apply(Work.fromJson(sshWorkAnswer(changes: changes)['work'])!);
      await settle(tester);
      expect(
        find.byKey(const ValueKey('git-file-src/sesion.js')),
        findsOneWidget,
      );
      hold.complete();
      await settle(tester);
      expect(
        find.byKey(const ValueKey('git-file-src/sesion.js')),
        findsOneWidget,
      );
      feed.release();
      await endWork(tester);
    });
  });

  group('a pull request\'s files (mock f10)', () {
    testWidgets('the thread\'s own: its branch against its base', (
      tester,
    ) async {
      final git = FakeGitHubGateway(
        shipInfo: const GitShipInfo(
          ghReady: true,
          pullRequest: GitShipPullRequest(
            url: 'https://github.com/me/tienda/pull/42',
            number: 42,
          ),
        ),
      )..branchFiles = const [GitReviewFile(path: 'src/sesion.js', added: 28)];
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: WorkPrFilesView(
              prFiles: _BranchPrFiles(git, '/srv/tienda'),
              number: 42,
            ),
          ),
          textScale: 1.6,
        ),
      );
      await settle(tester);
      expect(
        find.byKey(const ValueKey('work-pr-file-src/sesion.js')),
        findsOneWidget,
      );
      await _checkTargets(tester);
      await endWork(tester);
    });

    testWidgets('another one: where to see it', (tester) async {
      var opened = 0;
      final git = FakeGitHubGateway();
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: WorkPrFilesView(
              prFiles: _BranchPrFiles(git, '/srv/tienda'),
              number: 7,
              onBrowser: () => opened++,
            ),
          ),
          textScale: 1.6,
        ),
      );
      await settle(tester);
      expect(find.text(_s.hilPPrFilesOther), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('work-pr-files-browser')));
      expect(opened, 1);
      await _checkTargets(tester);
      await endWork(tester);
    });
  });
}
