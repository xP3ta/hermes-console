// What the pane tests share: a channel that plays the terminal socket, and
// a harness that shows one pane of one thread.
import 'package:flutter/material.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_panes.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_scope.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_thread_controller.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';

import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';

export 'r2_panes_channel.dart';

/// A local thread on this server, and one on an SSH computer.
const workLocalId = 'wrk_Lg1nF1xAAAAAAAAAAAAAAA';
const workSshId = 'wrk_SshW0rkAAAAAAAAAAAAAAA';

/// `work.get` of a thread on the SSH computer «casa», with [changes].
Map<String, dynamic> sshWorkAnswer({Map<String, dynamic>? changes}) {
  final result = FakeConsoleAgentsServer.resultOf('work.get');
  final work = result['work'] as Map<String, dynamic>;
  work['id'] = workSshId;
  work['host'] = {
    'id': 'ssh_CasaAAAAAAAAAAAAAAAAAA',
    'kind': 'ssh',
    'label': 'casa',
  };
  work['folder'] = '/home/me/tienda';
  work['worktree'] = {
    'path': '/home/me/tienda/.worktrees/arreglar-sesion-4f2a',
    'branch': 'hermes/arreglar-sesion',
    'base': 'main',
    'repo_root': '/home/me/tienda',
  };
  if (changes != null) work['changes'] = changes;
  return result;
}

/// `work.get` of the local thread with [changes].
Map<String, dynamic> localWorkAnswer({Map<String, dynamic>? changes}) {
  final result = FakeConsoleAgentsServer.resultOf('work.get');
  final work = result['work'] as Map<String, dynamic>;
  // Newer than the list's row, so this is the thread shown.
  work['rev'] = (work['rev'] as int) + 1000;
  if (changes != null) work['changes'] = changes;
  return result;
}

/// One pane of [workId], as it sits beside or over the thread.
class PaneHarness extends StatefulWidget {
  const PaneHarness({
    required this.env,
    required this.workId,
    required this.pane,
    this.opened,
    super.key,
  });

  final FakeWork env;
  final String workId;
  final WorkPane pane;
  final List<WorkPane>? opened;

  @override
  State<PaneHarness> createState() => _PaneHarnessState();
}

class _PaneHarnessState extends State<PaneHarness> {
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
    openPane: (_, pane) => widget.opened?.add(pane),
    openAgent: (_, _) {},
  );

  @override
  void dispose() {
    _controller.dispose();
    _feed.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: WorkPaneContent(scope: _scope, pane: widget.pane),
    ),
  );
}
