// v31 (owner, 30 nov, option A): one «Cambios». The chat's own repository
// and the separate copies of the threads made in its folder, in one panel
// with a filter by agent; a thread's ⋯ opens the same panel on its copy;
// no repository at all is said, never an empty list.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_changes_panel.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_chat_band.dart'
    show WorkChatCambios;
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/screens/git_hub_screen.dart';
import 'package:hermes_android/core/work_hermes/work_git_copy.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_git_hub_gateway.dart';
import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';
import 't_agents_scenario.dart';

const _folder = '/home/me/tienda';
const _copy = '/home/me/tienda/.worktrees/arreglar-sesion-4f2a';

Map<String, dynamic> _inFolder(Map<String, dynamic> row) => row
  ..['folder'] = _folder
  ..['worktree'] = {
    'path': _copy,
    'branch': 'hermes/arreglar-sesion',
    'base': 'main',
    'repo_root': _folder,
  };

Future<WorkFeed> _feed(WidgetTester tester, FakeWork env) async {
  final feed = WorkFeed.acquire(env.connection, hub: env.hub);
  addTearDown(feed.release);
  await settle(tester);
  return feed;
}

Finder _gitAt(String path) =>
    find.byWidgetPredicate((w) => w is GitHubScreen && w.repoPath == path);

/// G2 (owner, 1 Dec): one chip per agent, keyed by the agent.
Finder _agentChip(WorkFeed feed, String work) =>
    find.byKey(ValueKey('work-changes-chip-${feed.work(work)!.coder!.agent}'));

Finder _chips() => find.byWidgetPredicate(
  (w) =>
      w.key is ValueKey<String> &&
      (w.key! as ValueKey<String>).value.startsWith('work-changes-chip-'),
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugWorkChangesGateway = (_) => FakeGitHubGateway();
  });
  tearDown(() => debugWorkChangesGateway = null);

  testWidgets('the chat\'s repository and its threads\' copies, by agent', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final env = FakeWork();
    serve(env, [
      _inFolder(tThread(tWorking, tWorkingTitle, tWorkingSession, 'working')),
    ]);
    await tester.pumpWidget(const SizedBox());
    final feed = await _feed(tester, env);
    await tester.pumpWidget(
      workApp(
        Scaffold(
          body: WorkChangesPanel(
            connection: env.connection,
            feed: feed,
            copy: workGitCopies(env.connection),
            chatFolder: _folder,
            chatChanges: const Text('chat', key: ValueKey('chat-repo')),
          ),
        ),
      ),
    );
    await settle(tester);
    // «Todo el chat» first: the chat's own repository.
    expect(find.byKey(const ValueKey('chat-repo')), findsOneWidget);
    expect(find.text(StringsEs().cmbWholeChat), findsOneWidget);
    final thread = _agentChip(feed, tWorking);
    expect(thread, findsOneWidget);
    await tester.tap(thread);
    await settle(tester);
    expect(find.byKey(const ValueKey('chat-repo')), findsNothing);
    expect(_gitAt(_copy), findsOneWidget);
    await endWork(tester);
  });

  testWidgets('a thread\'s ⋯: the same panel, on its copy only', (
    tester,
  ) async {
    final env = FakeWork();
    serve(env, [
      _inFolder(tThread(tWorking, tWorkingTitle, tWorkingSession, 'working')),
    ]);
    await tester.pumpWidget(const SizedBox());
    final feed = await _feed(tester, env);
    await tester.pumpWidget(
      workApp(
        Scaffold(
          body: WorkChangesPanel(
            connection: env.connection,
            feed: feed,
            copy: workGitCopies(env.connection),
            only: tWorking,
          ),
        ),
      ),
    );
    await settle(tester);
    expect(_gitAt(_copy), findsOneWidget);
    expect(find.byKey(const ValueKey('work-changes-chips')), findsNothing);
    await endWork(tester);
  });

  testWidgets('no repository anywhere is said, not an empty list', (
    tester,
  ) async {
    final env = FakeWork();
    serve(env, const []);
    await tester.pumpWidget(const SizedBox());
    final feed = await _feed(tester, env);
    await tester.pumpWidget(
      workApp(
        Scaffold(
          body: WorkChangesPanel(
            connection: env.connection,
            feed: feed,
            copy: workGitCopies(env.connection),
          ),
        ),
      ),
    );
    await settle(tester);
    expect(find.byKey(const ValueKey('work-changes-no-repo')), findsOneWidget);
    expect(find.byType(GitHubScreen), findsNothing);
    await endWork(tester);
  });

  testWidgets('the chat\'s «Cambios» is this panel, with its threads', (
    tester,
  ) async {
    final env = FakeWork();
    serve(env, [
      _inFolder(tThread(tWorking, tWorkingTitle, tWorkingSession, 'working')),
    ]);
    await tester.pumpWidget(
      workApp(
        Scaffold(
          body: WorkChatCambios(
            connection: env.connection,
            hub: env.hub,
            folder: _folder,
            changes: const Text('chat', key: ValueKey('chat-repo')),
          ),
        ),
      ),
    );
    await settle(tester);
    expect(find.byType(WorkChangesPanel), findsOneWidget);
    // «Todo el chat» and the thread's agent.
    expect(_chips(), findsNWidgets(2));
    await endWork(tester);
  });

  // G2 (owner, 1 Dec): the filter groups by agent, never by thread.
  testWidgets('two threads of one agent: one chip, both copies', (
    tester,
  ) async {
    final env = FakeWork();
    serve(env, [
      _inFolder(tThread(tWorking, tWorkingTitle, tWorkingSession, 'working')),
      _inFolder(tThread(tAsking, tAskingTitle, tAskingSession, 'asking'))
        ..['worktree'] = {
          'path': '$_folder/.worktrees/otra',
          'branch': 'hermes/otra',
          'base': 'main',
          'repo_root': _folder,
        },
    ]);
    await tester.pumpWidget(const SizedBox());
    final feed = await _feed(tester, env);
    await tester.pumpWidget(
      workApp(
        Scaffold(
          body: WorkChangesPanel(
            connection: env.connection,
            feed: feed,
            copy: workGitCopies(env.connection),
            chatFolder: _folder,
            chatChanges: const Text('chat', key: ValueKey('chat-repo')),
          ),
        ),
      ),
    );
    await settle(tester);
    expect(_chips(), findsNWidgets(2));
    await tester.tap(_agentChip(feed, tWorking));
    await settle(tester);
    expect(_gitAt(_copy), findsOneWidget);
    expect(_gitAt('$_folder/.worktrees/otra'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('work-changes-copy-title-$tAsking')),
      findsOneWidget,
    );
    await endWork(tester);
  });

  // An undone thread's copy is gone: no chip for it, never its folder.
  testWidgets('an undone thread\'s copy is never opened', (tester) async {
    final env = FakeWork();
    serve(env, [
      _inFolder(tThread(tWorking, tWorkingTitle, tWorkingSession, 'done'))
        ..['state'] = 'undone',
    ]);
    await tester.pumpWidget(const SizedBox());
    final feed = await _feed(tester, env);
    for (final only in [null, tWorking]) {
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: WorkChangesPanel(
              key: ValueKey('panel-$only'),
              connection: env.connection,
              feed: feed,
              copy: workGitCopies(env.connection),
              chatFolder: only == null ? _folder : null,
              chatChanges: only == null
                  ? const Text('chat', key: ValueKey('chat-repo'))
                  : null,
              only: only,
            ),
          ),
        ),
      );
      await settle(tester);
      expect(_gitAt(_copy), findsNothing);
      expect(_chips(), findsNothing);
    }
    expect(find.byKey(const ValueKey('work-changes-no-repo')), findsOneWidget);
    await endWork(tester);
  });

  // The chat's own Git client reads its threads' copies too.
  testWidgets('the chat\'s Git client is shared with the copies', (
    tester,
  ) async {
    final chatGit = FakeGitHubGateway();
    final env = FakeWork();
    serve(env, [
      _inFolder(tThread(tWorking, tWorkingTitle, tWorkingSession, 'working')),
    ]);
    await tester.pumpWidget(
      workApp(
        Scaffold(
          body: WorkChatCambios(
            connection: env.connection,
            hub: env.hub,
            folder: _folder,
            changes: GitHubScreen(
              gateway: chatGit,
              connectionId: env.connection.id,
              repoPath: _folder,
            ),
          ),
        ),
      ),
    );
    await settle(tester);
    final feed = WorkFeed.acquire(env.connection, hub: env.hub);
    addTearDown(feed.release);
    await tester.tap(_agentChip(feed, tWorking));
    await settle(tester);
    expect(tester.widget<GitHubScreen>(_gitAt(_copy)).gateway, same(chatGit));
    await endWork(tester);
  });
}
