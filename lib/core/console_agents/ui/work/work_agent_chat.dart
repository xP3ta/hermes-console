// The way into one agent's (or helper's) own chat from a profile's chat:
// its card in the transcript, or its row in «Agentes». It is the existing
// view of an agent of a thread ([WorkAgentScreen]: its turns live, its
// permission cards, a box that writes only to it) or, for a helper its CLI
// made, the app's subagent page ([openWorkHelper]). Back returns to the
// profile's chat.
//
// The agents' sessions are opened only while someone looks: a
// [WorkThreadController] is leased per thread while the «Agentes» sheet or
// an agent's chat is open, and shared between them, so entering an agent
// from the sheet does not open its sessions twice.
library;

import 'package:flutter/material.dart';

import '../../../models/connection.dart';
import '../../console_agents_hub.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import 'work_helpers_view.dart';
import 'work_panes.dart';
import 'work_scope.dart';
import 'work_screen.dart';
import 'work_thread_controller.dart';

/// The controllers of the threads someone looks at, shared and counted.
abstract final class WorkThreadLeases {
  static final Map<(WorkFeed, String), ({WorkThreadController c, int n})>
  _held = {};

  /// The controller of [workId] on [feed]; give it back with [release].
  static WorkThreadController acquire(WorkFeed feed, String workId) {
    final key = (feed, workId);
    final held = _held[key];
    if (held != null) {
      _held[key] = (c: held.c, n: held.n + 1);
      return held.c;
    }
    final controller = WorkThreadController(feed: feed, workId: workId);
    _held[key] = (c: controller, n: 1);
    return controller;
  }

  /// The controller of [workId] on [feed] while someone holds it; never
  /// opens one (the chat's band counts with it).
  static WorkThreadController? peek(WorkFeed feed, String workId) =>
      _held[(feed, workId)]?.c;

  static void release(WorkThreadController controller) {
    final key = (controller.feed, controller.workId);
    final held = _held[key];
    if (held == null || !identical(held.c, controller)) return;
    if (held.n > 1) {
      _held[key] = (c: held.c, n: held.n - 1);
      return;
    }
    _held.remove(key);
    controller.dispose();
  }

  /// Sessions open now (tests).
  @visibleForTesting
  static int get open => _held.length;
}

/// A [WorkScope] over a leased controller: panes and other agents open as
/// pages over the profile's chat.
WorkScope workLeasedScope(
  SavedConnection connection,
  WorkThreadController controller, {
  ConsoleAgentsHub? hub,
  ValueNotifier<bool>? reading,
}) {
  late final WorkScope scope;
  scope = WorkScope(
    connection: connection,
    controller: controller,
    hub: hub,
    reading: reading,
    openPane: (context, pane) => Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => WorkPaneScreen(scope: scope, pane: pane),
      ),
    ),
    openAgent: (context, session) => Navigator.of(context).push<void>(
      workAgentChatRoute(
        connection,
        controller.workId,
        session: session,
        hub: hub,
        reading: reading?.value ?? false,
      ),
    ),
  );
  return scope;
}

Route<void> workAgentChatRoute(
  SavedConnection connection,
  String workId, {
  required String session,
  ConsoleAgentsHub? hub,
  bool reading = false,
}) => MaterialPageRoute<void>(
  settings: RouteSettings(name: 'work-agent:$workId:$session'),
  builder: (_) => WorkAgentChat(
    connection: connection,
    workId: workId,
    session: session,
    hub: hub,
    reading: reading,
  ),
);

/// Test seam: what entering an agent would open.
@visibleForTesting
void Function(String workId, String? session, WorkSubagent? helper)?
debugWorkAgentChatOpener;

/// Enters the chat of [session] (an agent of thread [workId]) or of
/// [helper]: its own conversation when it has one, else the app's subagent
/// page.
Future<void> openWorkAgentChat(
  BuildContext context,
  SavedConnection connection,
  String workId, {
  String? session,
  WorkSubagent? helper,
  ConsoleAgentsHub? hub,
  bool reading = false,
}) async {
  final override = debugWorkAgentChatOpener;
  if (override != null) return override(workId, session, helper);
  final feed = WorkFeed.acquire(connection, hub: hub);
  try {
    final work = feed.work(workId);
    final child = helper?.childSession;
    final own = child != null && work?.agentForSession(child) != null
        ? child
        : session;
    if (helper == null || (own != null && own == child)) {
      if (own == null) return;
      await Navigator.of(context).push<void>(
        workAgentChatRoute(
          connection,
          workId,
          session: own,
          hub: hub,
          reading: reading,
        ),
      );
      return;
    }
    // A helper its CLI made: the subagent page the chat opens too.
    final controller = WorkThreadLeases.acquire(feed, workId);
    final read = ValueNotifier(reading);
    try {
      await openWorkHelper(
        context,
        workLeasedScope(connection, controller, hub: hub, reading: read),
        helper,
      );
    } finally {
      WorkThreadLeases.release(controller);
      read.dispose();
    }
  } finally {
    feed.release();
  }
}

/// One agent's chat, full screen, over the profile's chat.
class WorkAgentChat extends StatefulWidget {
  const WorkAgentChat({
    required this.connection,
    required this.workId,
    required this.session,
    this.hub,
    this.reading = false,
    super.key,
  });

  final SavedConnection connection;
  final String workId;
  final String session;
  final ConsoleAgentsHub? hub;

  /// Reopened from the history: read-only until «Seguir aquí».
  final bool reading;

  @override
  State<WorkAgentChat> createState() => _WorkAgentChatState();
}

class _WorkAgentChatState extends State<WorkAgentChat> {
  late final WorkFeed _feed = WorkFeed.acquire(
    widget.connection,
    hub: widget.hub,
  );
  late final WorkThreadController _controller = WorkThreadLeases.acquire(
    _feed,
    widget.workId,
  );
  late final ValueNotifier<bool> _reading = ValueNotifier(widget.reading);
  late final WorkScope _scope = workLeasedScope(
    widget.connection,
    _controller,
    hub: widget.hub,
    reading: _reading,
  );

  @override
  void initState() {
    super.initState();
    _controller.addListener(_open);
    _open();
  }

  /// Its session is opened now (a helper's only when someone looks).
  void _open() {
    if (_controller.threadFor(widget.session) != null) {
      _controller.removeListener(_open);
      return;
    }
    _controller.ensureThread(widget.session);
  }

  @override
  void dispose() {
    _controller.removeListener(_open);
    WorkThreadLeases.release(_controller);
    _feed.release();
    _reading.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      WorkAgentScreen(scope: _scope, session: widget.session);
}
