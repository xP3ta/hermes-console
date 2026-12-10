// The turns of a thread (all agents, or one), built lazily. It follows the
// end while the reader is there and stays put while they read further up.
// Under each team agent's last turn, the tree of its helpers (mock f20); a
// helper's own turns are only in its own conversation.
library;


import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/tokens.dart' show HermesSpace, HermesType;
import '../../../theme/app_theme.dart';
import '../../../widgets/workspace/chat_workspace.dart'
    show ChatWorkspaceController;
import '../../../widgets/workspace/chat_workspace_host.dart'
    show ChatReadingWidth, ChatWorkspaceScope;
import '../../agent_timeline.dart';
import '../../console_agents_work_models.dart';
import '../agent_timeline_views.dart';
import 'work_actions.dart';
import 'work_clock.dart';
import 'work_helpers_view.dart';
import 'work_resume_after_restart.dart';
import 'work_scope.dart';
import 'work_texts.dart';
import 'work_turn_view.dart';
import 'work_turns.dart';

/// The way to the end (↓) of a [WorkTimeline] (console 1.5): its list's
/// controller and the way back to the end, which the list follows again.
/// The screen owns it and gives it to the timeline and to [WorkChatBody]'s
/// ↓; a timeline without one keeps its own controller. Since vivo-1458 there
/// is no side column of marks (the owner: «quitar las barritas»).
class WorkScrub {
  /// The turns' list's controller while this is given to a timeline.
  final ScrollController controller = ScrollController();

  _WorkTimelineState? _host;

  /// Back to the end, which the list follows again.
  void toEnd() => _host?._toEnd();

  void dispose() => controller.dispose();
}

class WorkTimeline extends StatefulWidget {
  const WorkTimeline({
    required this.scope,
    this.only,
    this.leading = const [],
    this.trailing = const [],
    this.padding = defaultPadding,
    this.scrub,
    super.key,
  });

  /// The ↓'s link: its controller drives the list. Null: the list keeps its
  /// own controller.
  final WorkScrub? scrub;

  /// Around the turns when nothing floats over them.
  static const EdgeInsets defaultPadding = EdgeInsets.fromLTRB(
    HermesSpace.x3,
    HermesSpace.x1,
    HermesSpace.x3,
    HermesSpace.x4,
  );

  /// Around the turns: a screen whose header floats over them adds its
  /// room on top, so the turns scroll under it.
  final EdgeInsets padding;

  final WorkScope scope;

  /// Only the turns of this session.
  final String? only;

  /// Shown above the first turn, and under the last.
  final List<Widget> leading;
  final List<Widget> trailing;

  @override
  State<WorkTimeline> createState() => _WorkTimelineState();
}

class _WorkTimelineState extends State<WorkTimeline> {
  ScrollController? _ownScroll;
  ScrollController get _scroll =>
      widget.scrub?.controller ?? (_ownScroll ??= ScrollController());
  final Set<String> _expanded = {};
  bool _follow = true;
  bool _jumpQueued = false;

  Work? _projectedWork;
  int _projectedStructure = -1;
  String? _projectedOnly;
  List<WorkTurn> _projectedTurns = const [];
  Map<String, List<({WorkSubagent sub, int level})>> _projectedTrees = const {};

  /// The key of each session's last turn (where a cut turn offers to go
  /// on, L5).
  Set<String> _projectedLast = const {};

  /// How close to the end still counts as «at the end».
  static const double _nearEnd = 80;

  @override
  void initState() {
    super.initState();
    widget.scrub?._host = this;
    widget.scope.controller.live.addListener(_onLiveTick);
    // One agent's (or helper's) conversation: its session is opened even if
    // the thread had not opened it yet (a helper is opened only on demand).
    final only = widget.only;
    if (only != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.scope.controller.ensureThread(only);
      });
    }
  }

  /// The views the chat reads its width from ([ChatReadingWidth]): the
  /// screen's when there is one (the Chats screen), else this list's own
  /// (the chat alone), as the chat finds its own.
  ChatWorkspaceController? _views;
  ChatWorkspaceController? _ownViews;

  ChatWorkspaceController _viewsFor(BuildContext context) => _views ??=
      ChatWorkspaceScope.maybeOf(context) ??
      (_ownViews = ChatWorkspaceController());

  @override
  void didUpdateWidget(WorkTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scrub != widget.scrub) {
      if (oldWidget.scrub?._host == this) oldWidget.scrub?._host = null;
      widget.scrub?._host = this;
    }
    if (oldWidget.scope.controller != widget.scope.controller) {
      oldWidget.scope.controller.live.removeListener(_onLiveTick);
      widget.scope.controller.live.addListener(_onLiveTick);
      _projectedStructure = -1;
    }
  }

  @override
  void dispose() {
    widget.scope.controller.live.removeListener(_onLiveTick);
    if (widget.scrub?._host == this) widget.scrub?._host = null;
    _ownViews?.dispose();
    _ownScroll?.dispose();
    super.dispose();
  }

  void _onLiveTick() {
    if (mounted) _stick();
  }

  void _toEnd() {
    _follow = true;
    if (_scroll.hasClients) {
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    }
    _stick();
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification is ScrollUpdateNotification &&
        notification.dragDetails != null) {
      final metrics = notification.metrics;
      _follow = metrics.maxScrollExtent - metrics.pixels < _nearEnd;
    } else if (notification is ScrollEndNotification) {
      final metrics = notification.metrics;
      if (metrics.maxScrollExtent - metrics.pixels < _nearEnd) _follow = true;
    }
    return false;
  }

  void _stick() {
    if (!_follow || _jumpQueued) return;
    _jumpQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _jumpQueued = false;
      if (!mounted || !_scroll.hasClients || !_follow) return;
      final end = _scroll.position.maxScrollExtent;
      if ((end - _scroll.position.pixels).abs() < 1) return;
      _scroll.jumpTo(end);
      // A lazy list only estimates the end until it is built.
      _stick();
    });
  }

  void _ensureProjection(
    Work work,
    int structureVersion,
    String? only,
  ) {
    if (identical(_projectedWork, work) &&
        _projectedStructure == structureVersion &&
        _projectedOnly == only) {
      return;
    }
    final controller = widget.scope.controller;
    final turns = [
      for (final turn in controller.turns)
        if (only == null
            ? !(work.agentForSession(turn.session)?.isHelper ?? false)
            : turn.session == only)
          turn,
    ];
    // Each helper hangs under the turn of its agent that asked for it.
    final helpers = workHelperRows(work, controller.liveSubagents);
    final ofSession = <String, List<WorkTurn>>{};
    for (final turn in turns) {
      ofSession.putIfAbsent(turn.session, () => []).add(turn);
    }
    final trees = <String, List<({WorkSubagent sub, int level})>>{};
    for (final MapEntry(key: session, value: own) in ofSession.entries) {
      final split = workHelperTreesByTurn(
        workHelperTree(helpers, session),
        [for (final turn in own) turn.startedAt],
      );
      for (var i = 0; i < own.length; i++) {
        trees[own[i].key] = split[i];
      }
    }
    _projectedWork = work;
    _projectedStructure = structureVersion;
    _projectedOnly = only;
    _projectedTurns = turns;
    _projectedTrees = trees;
    _projectedLast = {for (final own in ofSession.values) own.last.key};
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.scope.controller;
    return ValueListenableBuilder<int>(
      valueListenable: controller.structure,
      builder: (context, structureVersion, _) {
        final work = controller.work;
        if (work == null) return const SizedBox.shrink();
        final only = widget.only;
        _ensureProjection(work, structureVersion, only);
        final turns = _projectedTurns;
        final trees = _projectedTrees;
        _stick();
        final note = only == null ? null : _capability(context, work, only);
        final leading = [...widget.leading, ?note];
        final count = leading.length + turns.length + widget.trailing.length;
        return NotificationListener<ScrollNotification>(
            onNotification: _onScroll,
            child: ListView.builder(
              key: const ValueKey('work-timeline'),
              controller: _scroll,
              padding: widget.padding,
              itemCount: count,
              itemBuilder: (context, index) {
                if (index < leading.length) return leading[index];
                final i = index - leading.length;
                if (i >= turns.length) return widget.trailing[i - turns.length];
                final turn = turns[i];
                // As wide as the chat reads (table B of v30).
                final row = ChatReadingWidth(
                  views: _viewsFor(context),
                  child: _turn(
                    context,
                    work,
                    turn,
                    tree: trees[turn.key] ?? const [],
                  ),
                );
                return Align(
                  key: ValueKey('work-turn-${turn.key}'),
                  alignment: Alignment.topCenter,
                  child: row,
                );
              },
            ),
        );
      },
    );
  }

  /// What a tap on [turn]'s fold is kept under. Live it hides the blocks
  /// that show by default (v61); finished it opens them: two keys, so
  /// hiding them live never leaves the finished turn unfolded (L5).
  static String _foldKey(WorkTurn turn) =>
      turn.live ? 'live:${turn.key}' : turn.key;

  /// In one agent's conversation: why it cannot ask for helpers, if so.
  Widget? _capability(BuildContext context, Work work, String session) {
    final agent = work.agentForSession(session);
    if (agent == null || agent.isHelper) return null;
    final text = workHelpersCapability(Strings.of(context), agent);
    if (text == null) return null;
    return Padding(
      key: const ValueKey('work-helpers-capability'),
      padding: const EdgeInsets.symmetric(vertical: HermesSpace.x1),
      child: Text(
        text,
        style: HermesType.support.copyWith(
          color: Theme.of(context).hermes.textSecondary,
        ),
      ),
    );
  }

  Widget _turn(
    BuildContext context,
    Work work,
    WorkTurn turn, {
    required List<({WorkSubagent sub, int level})> tree,
  }) {
    final controller = widget.scope.controller;
    final feed = widget.scope.feed;
    final agent = work.agentForSession(turn.session);
    final thread = controller.threadFor(turn.session);
    final label = agent == null
        ? feed.agentLabel(thread?.session.agent ?? '')
        : WorkTexts.of(context).agentName(agent, feed.agentLabel);
    final readOnly = widget.scope.readOnly;
    final waiting = turn.live && (thread?.openApprovals.isNotEmpty ?? false);
    final liveHelpers = workLiveHelpers(tree);
    Widget buildCard(WorkTurn currentTurn) => WorkClock(
      active: currentTurn.live || liveHelpers > 0,
      builder: (context, now) => WorkTurnView(
        // The list's sides count toward the chat's row margins.
        edge: EdgeInsets.only(
          left: widget.padding.left,
          right: widget.padding.right,
        ),
        helperCount: tree.length,
        liveHelpers: liveHelpers,
        onStopAll: readOnly || !widget.scope.feed.supports(WorkFeature.helpers)
            ? null
            : () => stopWorkBranch(context, widget.scope, currentTurn.session),
        helpers: tree.isEmpty || agent == null
            ? null
            : WorkHelperTree(
                scope: widget.scope,
                agent: agent,
                tree: tree,
                now: now,
                compact: widget.only != null,
              ),
        turn: currentTurn,
        agent: agent,
        agentLabel: label,
        connectionId: widget.scope.connection.id,
        now: now,
        waiting: waiting,
        expanded: _expanded.contains(_foldKey(currentTurn)),
        onExpand: () => setState(() {
          final key = _foldKey(currentTurn);
          if (!_expanded.remove(key)) _expanded.add(key);
        }),
        outputOf: thread?.toolOutput,
        onStop: !currentTurn.live || readOnly || thread == null
            ? null
            : () async {
                await thread.stop();
                final error = thread.lastError;
                if (error != null && context.mounted) {
                  thread.clearError();
                  showWorkError(context, error);
                }
              },
        alone: widget.only != null,
        onOpenAgent: widget.only != null
            ? null
            : () => widget.scope.openAgent(context, currentTurn.session),
        onRetry: readOnly || thread == null
            ? null
            : (AgentUserItem item) => thread.retry(item),
        onCheckSignIn: thread == null
            ? null
            : () async {
                final text = await agentSignInState(
                  context,
                  thread.client,
                  thread.session.agent,
                );
                if (context.mounted) showWorkNotice(context, text);
              },
      ),
    );
    if (turn.live && thread != null) {
      return ValueListenableBuilder<int>(
        valueListenable: thread.liveListenable,
        builder: (context, _, _) =>
            buildCard(turn.withStreaming(thread.streamingText)),
      );
    }
    // L5: under an agent's last turn, when it was cut, the way on; never
    // while the thread says the agent works or waits (its history may lag
    // behind: someone already took it up).
    final cut = thread?.cutTurn;
    final busy = (agent?.running ?? false) || (agent?.waiting ?? false);
    if (cut != null &&
        !busy &&
        _projectedLast.contains(turn.key) &&
        !readOnly) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          buildCard(turn),
          KeyedSubtree(
            key: ValueKey('work-resume-${turn.session}'),
            child: WorkResumeRow(
              key: ValueKey('work-resume-${turn.session}-$cut'),
              scope: widget.scope,
              session: turn.session,
              seq: cut,
            ),
          ),
        ],
      );
    }
    return buildCard(turn);
  }
}
