// Family P (the thread's panes): one pane of one thread as the phone opens
// it, over the thread with its own header (`WorkPaneScreen`), with the data
// the panes need to show something real (the Git fake answers the files).
import 'package:flutter/material.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_panes.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_scope.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_thread_controller.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/models/git_review.dart';
import 'package:hermes_android/core/work_hermes/work_git_copy.dart'
    show debugWorkChangesGateway;

import '../../support/fake_git_hub_gateway.dart';
import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';

/// The thread every pane of family P shows (the fixtures' running one).
const pWorkId = 'wrk_Lg1nF1xAAAAAAAAAAAAAAA';

/// The files of fold-01: one modified, one new.
const pFiles = [
  GitReviewFile(
    path: 'test/console_agents/support/work_fake_client.dart',
    added: 3,
    removed: 2,
  ),
  GitReviewFile(
    path: 'test/segundo_nivel_capture_test.dart',
    added: 206,
    status: '?',
  ),
];

/// Gives «Cambios» (the one panel, on the thread's copy) a Git that
/// answers: without it the pane waits forever.
FakeGitHubGateway pUseGit({List<GitReviewFile> files = pFiles}) {
  final git = FakeGitHubGateway(files: files);
  debugWorkChangesGateway = (_) => git;
  return git;
}

/// `usage.get` with helpers (`tree: true`, the fixture's example): each
/// agent and helper of the thread, nested, some unpublished.
void pUseUsageTree(FakeWork env) {
  final example =
      (FakeConsoleAgentsServer.fixtures['usage.get']!['examples'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((e) => e['request']['params']['tree'] == true);
  env.client.answers['usage.get'] = (_) => FakeConsoleAgentsServer.copy(
    example['response']['result'] as Map<String, dynamic>,
  );
}

/// [pane] of [workId] over the thread, as on a phone.
class PPaneHost extends StatefulWidget {
  const PPaneHost({
    required this.env,
    required this.pane,
    this.workId = pWorkId,
    super.key,
  });

  final FakeWork env;
  final WorkPane pane;
  final String workId;

  @override
  State<PPaneHost> createState() => _PPaneHostState();
}

class _PPaneHostState extends State<PPaneHost> {
  late final WorkFeed _feed = WorkFeed.acquire(
    widget.env.connection,
    hub: widget.env.hub,
  );
  late final WorkThreadController _controller = WorkThreadController(
    feed: _feed,
    workId: widget.workId,
  );
  late final WorkScope _scope = WorkScope(
    connection: widget.env.connection,
    controller: _controller,
    hub: widget.env.hub,
    openPane: (_, _) {},
    openAgent: (_, _) {},
  );

  @override
  void dispose() {
    _controller.dispose();
    _feed.release();
    super.dispose();
  }

  /// As in the app: the pane opens over a thread already read, so the feed
  /// is ready when the pane asks it something.
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_feed, _controller]),
    builder: (context, _) =>
        _feed.state != WorkFeedState.ready || _controller.work == null
        ? const SizedBox.shrink()
        : WorkPaneScreen(scope: _scope, pane: widget.pane),
  );
}

/// [PPaneHost] pushed over an empty page, so its header has the back arrow
/// it has in the app.
class PPanePushed extends StatefulWidget {
  const PPanePushed({required this.env, required this.pane, super.key});

  final FakeWork env;
  final WorkPane pane;

  @override
  State<PPanePushed> createState() => _PPanePushedState();
}

class _PPanePushedState extends State<PPanePushed> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Navigator.of(context).push<void>(
        PageRouteBuilder<void>(
          pageBuilder: (_, _, _) =>
              PPaneHost(env: widget.env, pane: widget.pane),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => const Scaffold();
}
