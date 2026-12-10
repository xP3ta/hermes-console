// The helpers of a thread's agents, in a tree under each agent (mock f20,
// PROTOCOL §10.17): the ones an agent's own CLI made (`native`) and the ones
// an agent asked for (`requested`, with their own session). Each row says
// who it helps, what it does and how it is going; a requested helper opens
// its own conversation, a native one the app's subagent page
// ([SubagentDetailScreen], the same one the chat opens), fed with the
// thread's row and `subagent.tail`.
//
// Only what the plugin says is drawn: a helper the agent does not let stop or
// write to says so and points at the agent that asked for it.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/modal.dart';
import '../../../design/tokens.dart' show HermesRadius, HermesSpace, HermesType;
import '../../../models/subagent_activity.dart';
import '../../../screens/subagent_detail_screen.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/chat/live_turn_window.dart'
    show LiveTurnRow, LiveTurnRowPill;
import '../../../widgets/console_loader.dart';
import '../../../widgets/hermes_premium_ui.dart' show showHermesConfirmDialog;
import '../../../widgets/subagent_activity_card.dart'
    show SubagentSteerView, SubagentTailView;
import '../../console_agents_errors.dart';
import '../../console_agents_work_client.dart';
import '../../console_agents_work_models.dart';
import 'work_actions.dart';
import 'work_agent_chat.dart' show workAgentChatRoute;
import 'work_clock.dart';
import 'work_scope.dart';
import 'work_subagent_group.dart';
import 'work_texts.dart';
import 'work_widgets.dart';

/// The helpers of [work] as the thread knows them, each row updated by what
/// its agent's stream said since ([live], `subagent.*`). The thread's own row
/// (`work.get`/`work.changed`) wins once it says the helper has ended.
List<WorkSubagent> workHelperRows(Work work, Map<String, WorkSubagent> live) {
  final rows = <String, WorkSubagent>{
    for (final sub in work.subagents) sub.id: sub,
  };
  for (final MapEntry(key: id, value: seen) in live.entries) {
    final known = rows[id];
    if (known == null) {
      rows[id] = seen;
      continue;
    }
    final knownEnded =
        !known.status.live && known.status != WorkSubagentStatus.unknown;
    if (knownEnded) continue;
    rows[id] = WorkSubagent(
      id: id,
      parentId: known.parentId ?? seen.parentId,
      depth: known.depth,
      goal: known.goal.isNotEmpty ? known.goal : seen.goal,
      delegationId: known.delegationId ?? seen.delegationId,
      model: known.model ?? seen.model,
      startedAt: known.startedAt ?? seen.startedAt,
      status: seen.status == WorkSubagentStatus.unknown
          ? known.status
          : seen.status,
      toolCount: seen.toolCount > known.toolCount
          ? seen.toolCount
          : known.toolCount,
      lastTool: seen.lastTool ?? known.lastTool,
      acceptingSteer: seen.acceptingSteer,
      childSession: known.childSession ?? seen.childSession,
      rootSession: known.rootSession ?? seen.rootSession,
      origin: known.origin,
      agent: known.agent.isNotEmpty ? known.agent : seen.agent,
      name: known.name.isNotEmpty ? known.name : seen.name,
      canStop: seen.canStop || known.canStop,
      durationSeconds: seen.durationSeconds ?? known.durationSeconds,
      summary: seen.summary ?? known.summary,
      inputTokens: seen.inputTokens ?? known.inputTokens,
      outputTokens: seen.outputTokens ?? known.outputTokens,
      totalTokens: seen.totalTokens ?? known.totalTokens,
      costUsd: seen.costUsd ?? known.costUsd,
    );
  }
  return rows.values.toList();
}

/// The helpers hanging from agent [session], depth first, each with its
/// level under the agent (0 = asked for by the agent itself). For a helper's
/// own session (a requested one), the helpers it asked for: the plugin gives
/// them the team agent's `root_session` and the helper's `parent_id`.
List<({WorkSubagent sub, int level})> workHelperTree(
  List<WorkSubagent> rows,
  String session,
) {
  final byParent = <String?, List<WorkSubagent>>{};
  final ids = {for (final sub in rows) sub.id};
  final owners = [
    for (final sub in rows)
      if (sub.childSession == session) sub.id,
  ];
  for (final sub in rows) {
    // A child whose parent row is not listed (older than the 50 kept) hangs
    // from the agent, so it is never lost.
    final parent = sub.parentId != null && ids.contains(sub.parentId)
        ? sub.parentId
        : null;
    if (parent == null && sub.rootSession != session) continue;
    byParent.putIfAbsent(parent, () => []).add(sub);
  }
  for (final list in byParent.values) {
    list.sort((a, b) => (a.startedAt ?? 0).compareTo(b.startedAt ?? 0));
  }
  final out = <({WorkSubagent sub, int level})>[];
  final seen = <String>{};
  void walk(String? parent, int level) {
    for (final sub in byParent[parent] ?? const <WorkSubagent>[]) {
      if (!seen.add(sub.id)) continue;
      out.add((sub: sub, level: level));
      walk(sub.id, level + 1);
    }
  }

  walk(null, 0);
  for (final owner in owners) {
    walk(owner, 0);
  }
  return out;
}

/// [tree] (one agent's, [workHelperTree]) split by the turn each helper the
/// agent asked for began in: the last of [starts] (the agent's turns' start
/// times, oldest first; 0 when unknown) at or before the helper started. Its
/// own helpers go with it; one without a time goes to the newest turn. A
/// helper stays under the turn that asked for it, live and when the thread is
/// read again (Android integration: «Buscar usos del login» moved to each new
/// turn).
List<List<({WorkSubagent sub, int level})>> workHelperTreesByTurn(
  List<({WorkSubagent sub, int level})> tree,
  List<double> starts,
) {
  final out = [for (final _ in starts) <({WorkSubagent sub, int level})>[]];
  if (starts.isEmpty) return out;
  var index = starts.length - 1;
  for (final entry in tree) {
    if (entry.level == 0) {
      index = starts.length - 1;
      final at = entry.sub.startedAt;
      if (at != null && at > 0) {
        index = 0;
        for (var i = 0; i < starts.length; i++) {
          if (starts[i] > 0 && starts[i] <= at) index = i;
        }
      }
    }
    out[index].add(entry);
  }
  return out;
}

/// Helpers of [session]'s branch still at work.
int workLiveHelpers(List<({WorkSubagent sub, int level})> tree) =>
    tree.where((e) => e.sub.status.live).length;

/// «Claude y 2 ayudantes trabajando» (§10.5): the agent the thread waits on
/// and its helpers at work. Null when no helper works.
String? workHelpersLine(Strings s, Work work, {AgentNameOf? nameOf}) {
  final running = work.helpers.running > 0
      ? work.helpers.running
      : work.subagents.where((sub) => sub.status.live).length;
  if (running <= 0) return null;
  final t = WorkTexts(s);
  final current = work.current;
  final agent =
      work.agentForSession(current?.session) ?? work.busyAgent ?? work.coder;
  final name = t.agentName(agent, nameOf);
  if (name.isEmpty) return s.hilHHelpers(running);
  return s.hilHWorkingWith(name, running);
}

/// The time to show for a helper: its clock while it works, its length once
/// it ended. Null when the plugin did not say.
int? workHelperSeconds(WorkSubagent sub, DateTime now) {
  if (sub.status.live) return WorkTexts.elapsed(sub.startedAt, now: now);
  return sub.durationSeconds?.round();
}

String workHelperState(Strings s, WorkSubagent sub, {bool waiting = false}) {
  if (waiting && sub.status.live) return s.hilHStateWaiting;
  return switch (sub.status) {
    WorkSubagentStatus.queued => s.hilHStateQueued,
    WorkSubagentStatus.running => s.hilHStateRunning,
    WorkSubagentStatus.completed => s.hilHStateDone,
    WorkSubagentStatus.failed || WorkSubagentStatus.error => s.hilHStateFailed,
    WorkSubagentStatus.timeout => s.hilHStateTimeout,
    WorkSubagentStatus.interrupted => s.hilHStateStopped,
    WorkSubagentStatus.unknown => s.hilHStateUnknown,
  };
}

/// What a helper is called: its task, else the name its CLI gave it.
String workHelperTitle(Strings s, WorkSubagent sub) {
  if (sub.goal.trim().isNotEmpty) return sub.goal.trim();
  if (sub.name.trim().isNotEmpty) return sub.name.trim();
  return s.hilHNoGoal;
}

/// «Ayudante de Claude», or «Codex, pedido por Claude» when it is another
/// agent than the one that asked.
String workHelperWho(
  Strings s,
  WorkSubagent sub, {
  required String parentAgent,
  required String parentName,
  required AgentNameOf nameOf,
}) {
  if (sub.agent.isEmpty || sub.agent == parentAgent) {
    return s.hilHHelperOf(parentName);
  }
  return s.hilHAskedFor(nameOf(sub.agent), parentName);
}

/// The phase the app's subagent views use for a helper's status.
SubagentActivityPhase workHelperPhase(WorkSubagent sub) {
  if (sub.status == WorkSubagentStatus.running && sub.lastTool != null) {
    return SubagentActivityPhase.tool;
  }
  return subagentPhaseFromStatus(sub.status.wire) ??
      SubagentActivityPhase.unknown;
}

/// A helper as the app's subagent page reads it (the chat's own model), so
/// the thread opens the same page the chat does.
SubagentActivity workSubagentActivity(
  WorkSubagent sub, {
  required String connectionId,
  required String workId,
}) {
  final scope = SubagentActivityScope(
    connectionId: connectionId.isEmpty ? 'work' : connectionId,
    parentSessionId: workId.isEmpty ? 'work' : workId,
    runtimeSessionId: sub.rootSession ?? workId,
    turnEpoch: 0,
  );
  final started = sub.startedAt;
  final duration = sub.durationSeconds;
  return SubagentActivity(
    key: SubagentActivityKey(
      scope: scope,
      identityKind: SubagentIdentityKind.subagent,
      stableId: sub.id,
    ),
    source: SubagentActivitySource.native,
    phase: workHelperPhase(sub),
    subagentId: sub.id,
    delegationId: sub.delegationId,
    childSessionId: sub.childSession,
    details: SubagentActivityDetails(
      goalPreview: sub.goal.isEmpty ? null : sub.goal,
      summaryPreview: sub.summary,
      parentId: sub.parentId,
      depth: sub.depth,
      model: sub.model,
      toolCount: sub.toolCount,
      activeToolName: sub.status.live ? sub.lastTool : null,
      acceptingSteer: sub.acceptingSteer,
      usage:
          sub.inputTokens == null &&
              sub.outputTokens == null &&
              sub.costUsd == null
          ? null
          : SubagentUsage(
              inputTokens: sub.inputTokens,
              outputTokens: sub.outputTokens,
              costUsd: sub.costUsd,
            ),
      durationSeconds: duration,
      startedAt: started == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(
              (started * 1000).round(),
              isUtc: true,
            ),
      completedAt: started == null || duration == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(
              ((started + duration) * 1000).round(),
              isUtc: true,
            ),
    ),
  );
}

/// Test seam: what opening a native helper would push.
@visibleForTesting
void Function(WorkSubagent sub)? debugWorkHelperDetailOpener;

/// Opens [sub]: its own conversation when it has a session, else the app's
/// subagent page. [readOnly] (from the agent's chat, as T3) opens it to be
/// read: its conversation as when reopened from the history, and the page
/// without steer nor stop.
Future<void> openWorkHelper(
  BuildContext context,
  WorkScope scope,
  WorkSubagent sub, {
  bool readOnly = false,
}) async {
  final session = sub.childSession;
  if (session != null && scope.work?.agentForSession(session) != null) {
    scope.controller.ensureThread(session);
    if (readOnly) {
      await Navigator.of(context).push<void>(
        workAgentChatRoute(
          scope.connection,
          scope.controller.workId,
          session: session,
          hub: scope.hub,
          reading: true,
        ),
      );
      return;
    }
    scope.openAgent(context, session);
    return;
  }
  final opener = debugWorkHelperDetailOpener;
  if (opener != null) return opener(sub);
  final lock = readOnly || scope.readOnly;
  final work = scope.work;
  final roster = ValueNotifier<List<SubagentActivity>>([
    workSubagentActivity(
      sub,
      connectionId: scope.connection.id,
      workId: scope.controller.workId,
    ),
  ]);
  final activity = roster.value.single;
  void follow() {
    final current = scope.work;
    if (current == null) return;
    final rows = workHelperRows(current, scope.controller.liveSubagents);
    final row = rows.where((r) => r.id == sub.id).firstOrNull;
    if (row == null) return;
    roster.value = [
      workSubagentActivity(
        row,
        connectionId: scope.connection.id,
        workId: scope.controller.workId,
      ),
    ];
  }

  scope.controller.addListener(follow);
  scope.controller.live.addListener(follow);
  try {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (page) => SubagentDetailScreen(
          roster: roster,
          activityKey: activity.key,
          parentTitle: work?.title ?? '',
          canInterrupt: (a) =>
              !lock && !a.isTerminal && _canStop(scope, sub.id),
          onStopRequested: (a) =>
              stopWorkHelper(page, scope, _rowOf(scope, sub.id) ?? sub),
          canSteer: (a) =>
              !lock &&
              !a.isTerminal &&
              (_rowOf(scope, sub.id)?.acceptingSteer ?? false),
          onSteer: (a, text) => _steer(scope, sub.id, text),
          canTail: (_) => sub.rootSession != null,
          onTail: (_) => _tail(scope, sub),
        ),
      ),
    );
  } finally {
    scope.controller.removeListener(follow);
    scope.controller.live.removeListener(follow);
    roster.dispose();
  }
}

WorkSubagent? _rowOf(WorkScope scope, String id) {
  final work = scope.work;
  if (work == null) return null;
  return workHelperRows(
    work,
    scope.controller.liveSubagents,
  ).where((r) => r.id == id).firstOrNull;
}

bool _canStop(WorkScope scope, String id) =>
    _rowOf(scope, id)?.canStop ?? false;

Future<SubagentSteerView> _steer(
  WorkScope scope,
  String id,
  String text,
) async {
  final result = await scope.feed.run(
    (client) => client.sendToWork(
      scope.controller.workId,
      text,
      to: id,
      now: true,
      clientId: 'h${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}',
    ),
  );
  return SubagentSteerView(
    status: result.delivered == WorkDelivery.unknown ? 'rejected' : 'queued',
  );
}

Future<SubagentTailView> _tail(WorkScope scope, WorkSubagent sub) async {
  final root = sub.rootSession;
  if (root == null) {
    return const SubagentTailView(
      available: false,
      content: '',
      truncated: false,
    );
  }
  final tail = await scope.feed.run(
    (client) => client.tailSubagent(root, sub.id),
  );
  return SubagentTailView(
    available: tail.available,
    content: tail.text,
    truncated: tail.truncated,
  );
}

/// The name of the session [session] in [scope]'s thread.
String _nameOfSession(WorkScope scope, String? session) {
  final agent = scope.work?.agentForSession(session);
  if (agent == null) return '';
  return agent.label.isNotEmpty
      ? agent.label
      : scope.feed.agentLabel(agent.agent);
}

/// Stops one helper (and what it asked for). A helper its CLI does not let
/// stop alone (`can_stop: false`, or `unsupported_child`) offers to stop the
/// agent it hangs from instead. True when something was stopped.
Future<bool> stopWorkHelper(
  BuildContext context,
  WorkScope scope,
  WorkSubagent sub,
) async {
  final s = Strings.of(context);
  if (!sub.canStop) {
    return stopWorkParentOf(context, scope, sub);
  }
  final sure = await showHermesConfirmDialog(
    context: context,
    title: s.hilHStopHelperTitle,
    message: s.hilHStopHelperBody,
    confirmLabel: s.hilStop,
    cancelLabel: s.commonCancel,
    destructive: true,
  );
  if (!sure || !context.mounted) return false;
  try {
    await scope.feed.run(
      (client) => client.stopWork(scope.controller.workId, target: sub.id),
    );
    return true;
  } on ConsoleAgentsRpcException catch (error) {
    if (error.reason == ConsoleAgentsRpcReason.unsupportedChild &&
        context.mounted) {
      return stopWorkParentOf(context, scope, sub, parent: error.parent);
    }
    if (context.mounted) showWorkError(context, error);
    return false;
  } on Object catch (error) {
    if (context.mounted) showWorkError(context, error);
    return false;
  }
}

/// «Para pararlo, para a Claude»: stops the agent (or helper) [sub] hangs
/// from, with all it asked for. [parent] is the session the plugin named.
Future<bool> stopWorkParentOf(
  BuildContext context,
  WorkScope scope,
  WorkSubagent sub, {
  String? parent,
}) async {
  final s = Strings.of(context);
  final target = parent ?? sub.parentId ?? sub.rootSession;
  if (target == null) return false;
  final parentName = _parentName(s, scope, sub, parent: parent);
  final sure = await showHermesConfirmDialog(
    context: context,
    title: s.hilHStopParent(parentName),
    message: s.hilHCannotStop(parentName),
    confirmLabel: s.hilHStopParent(parentName),
    cancelLabel: s.commonCancel,
    destructive: true,
  );
  if (!sure || !context.mounted) return false;
  try {
    await scope.feed.run(
      (client) => client.stopWork(scope.controller.workId, target: target),
    );
    return true;
  } on Object catch (error) {
    if (context.mounted) showWorkError(context, error);
    return false;
  }
}

/// «Parar todos» of an agent's block: the agent and every helper it asked
/// for (`work.stop {target}`).
Future<bool> stopWorkBranch(
  BuildContext context,
  WorkScope scope,
  String session,
) async {
  final s = Strings.of(context);
  final name = _nameOfSession(scope, session);
  final sure = await showHermesConfirmDialog(
    context: context,
    title: s.hilHStopBranchTitle(name),
    message: s.hilHStopBranchBody(name),
    confirmLabel: s.hilHStopAll,
    cancelLabel: s.commonCancel,
    destructive: true,
  );
  if (!sure || !context.mounted) return false;
  try {
    await scope.feed.run(
      (client) => client.stopWork(scope.controller.workId, target: session),
    );
    return true;
  } on Object catch (error) {
    if (context.mounted) showWorkError(context, error);
    return false;
  }
}

String _parentName(
  Strings s,
  WorkScope scope,
  WorkSubagent sub, {
  String? parent,
}) {
  final work = scope.work;
  if (parent != null && work?.agentForSession(parent) != null) {
    return _nameOfSession(scope, parent);
  }
  final parentId = sub.parentId;
  if (parentId != null && work != null) {
    final row = work.subagents.where((r) => r.id == parentId).firstOrNull;
    if (row != null) return workHelperTitle(s, row);
  }
  return _nameOfSession(scope, sub.rootSession);
}

/// Writes to a helper (`work.send {to: subagent_id}`), or says why it cannot.
Future<void> writeToWorkHelper(
  BuildContext context,
  WorkScope scope,
  WorkSubagent sub,
) async {
  final s = Strings.of(context);
  final parentName = _parentName(s, scope, sub);
  if (!sub.acceptingSteer) {
    showWorkNotice(context, s.hilHCannotWrite(parentName));
    return;
  }
  final text = await showWorkTextDialog(
    context,
    title: s.hilHWriteTitle(workHelperTitle(s, sub)),
    confirmLabel: s.hilHSend,
    hint: s.hilHWriteHint,
  );
  if (text == null || text.isEmpty || !context.mounted) return;
  try {
    final result = await scope.feed.run(
      (client) => client.sendToWork(
        scope.controller.workId,
        text,
        to: sub.id,
        now: true,
        clientId: 'h${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}',
      ),
    );
    if (!context.mounted) return;
    showWorkNotice(context, switch (result.delivered) {
      WorkDelivery.queued => s.hilSentQueued,
      WorkDelivery.restart => s.hilSentRestart,
      _ => s.hilSentNow,
    });
  } on ConsoleAgentsRpcException catch (error) {
    if (!context.mounted) return;
    if (error.reason == ConsoleAgentsRpcReason.unsupportedChild) {
      showWorkNotice(context, s.hilHCannotWrite(parentName));
    } else {
      showWorkError(context, error);
    }
  } on Object catch (error) {
    if (context.mounted) showWorkError(context, error);
  }
}

enum _HelperAction { open, write, stop, stopParent }

/// The helpers under one team agent's block (mock f20): a line on the left,
/// one row each, nested by who asked for whom.
class WorkHelperTree extends StatelessWidget {
  const WorkHelperTree({
    required this.scope,
    required this.agent,
    required this.tree,
    required this.now,
    this.compact = false,
    super.key,
  });

  final WorkScope scope;

  /// In the agent's own chat: T3's group of subagents
  /// ([WorkSubagentGroup]), each opened to be read only.
  final bool compact;

  /// The team agent the tree hangs from.
  final WorkAgent agent;
  final List<({WorkSubagent sub, int level})> tree;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final needs = scope.feed.needs.needs;
    final waiting = {
      for (final need in needs)
        if (need.work == scope.controller.workId && need.subagentId != null)
          need.subagentId!,
    };
    final note = _capabilityNote(s, agent);
    if (compact) {
      // In the agent's own chat: T3's group, each subagent opened to be
      // read only (C4).
      return KeyedSubtree(
        key: ValueKey('work-helpers-${agent.session}'),
        child: WorkSubagentGroup(
          scope: scope,
          agent: agent,
          tree: tree,
          waiting: waiting,
          now: now,
          onOpen: (context, sub) =>
              openWorkHelper(context, scope, sub, readOnly: true),
        ),
      );
    }
    return Padding(
      key: ValueKey('work-helpers-${agent.session}'),
      padding: const EdgeInsets.only(
        left: HermesSpace.x2,
        top: HermesSpace.x1,
        bottom: HermesSpace.x1,
      ),
      child: Container(
        padding: const EdgeInsets.only(left: HermesSpace.x3),
        decoration: BoxDecoration(
          border: BorderDirectional(
            start: BorderSide(
              color: colors.accent.withValues(alpha: 0.5),
              width: 2,
            ),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final entry in tree)
              Padding(
                padding: EdgeInsetsDirectional.only(
                  start: HermesSpace.x4 * entry.level,
                  bottom: HermesSpace.x1,
                ),
                child: WorkHelperRow(
                  scope: scope,
                  sub: entry.sub,
                  parentAgent: entry.level == 0
                      ? agent.agent
                      : _parentRow(entry.sub)?.agent ?? agent.agent,
                  parentName: entry.level == 0
                      ? WorkTexts.of(
                          context,
                        ).agentName(agent, scope.feed.agentLabel)
                      : _parentLabel(context, entry.sub, agent),
                  waiting: waiting.contains(entry.sub.id),
                  now: now,
                ),
              ),
            if (note != null)
              Padding(
                padding: const EdgeInsets.only(bottom: HermesSpace.x1),
                child: Text(
                  note,
                  key: ValueKey('work-helpers-note-${agent.session}'),
                  style: HermesType.support.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  WorkSubagent? _parentRow(WorkSubagent sub) =>
      tree.map((e) => e.sub).where((row) => row.id == sub.parentId).firstOrNull;

  String _parentLabel(BuildContext context, WorkSubagent sub, WorkAgent agent) {
    final parent = _parentRow(sub);
    if (parent != null) return scope.feed.agentLabel(parent.agent);
    return WorkTexts.of(context).agentName(agent, scope.feed.agentLabel);
  }
}

/// Why an agent asks for no helpers (§10.17: `pending` counts as
/// unavailable until it changes), or null when it can.
String? _capabilityNote(Strings s, WorkAgent agent) =>
    switch (agent.helpersRequest) {
      'on' => null,
      'off' => s.hilHDepthLimit,
      _ => s.hilHNoHelpers,
    };

/// Says, in the agent's own conversation, when it cannot ask for helpers.
String? workHelpersCapability(Strings s, WorkAgent agent) =>
    _capabilityNote(s, agent);

class WorkHelperRow extends StatelessWidget {
  const WorkHelperRow({
    required this.scope,
    required this.sub,
    required this.parentAgent,
    required this.parentName,
    required this.waiting,
    required this.now,
    this.compact = false,
    super.key,
  });

  final WorkScope scope;
  final WorkSubagent sub;
  final String parentAgent;
  final String parentName;
  final bool waiting;
  final DateTime now;

  /// One line, as a tool row of the live turn: its task, who it is, its
  /// clock and its state ring. Tap opens it; a long press, what it allows.
  final bool compact;

  Widget _pill(BuildContext context) {
    final s = Strings.of(context);
    final who = workHelperWho(
      s,
      sub,
      parentAgent: parentAgent,
      parentName: parentName,
      nameOf: scope.feed.agentLabel,
    );
    final title = workHelperTitle(s, sub);
    final started = sub.startedAt;
    final seconds = sub.durationSeconds;
    final row = LiveTurnRow(
      id: sub.id,
      toolName: null,
      title: title,
      detail: [
        who,
        if (waiting && sub.status.live) s.hilHStateWaiting,
        if (!sub.status.live) workHelperState(s, sub),
      ].join(' · '),
      count: 1,
      running: sub.status.live,
      failed: sub.status.isFailure,
      startedAt: started == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch((started * 1000).round()),
      clock: debugWorkNow,
      duration: seconds == null
          ? null
          : Duration(milliseconds: (seconds * 1000).round()),
    );
    final shape = BorderRadius.circular(HermesRadius.tag);
    return Semantics(
      button: true,
      label: '$title. $who',
      onLongPressHint: scope.readOnly ? null : s.hilMore,
      excludeSemantics: true,
      child: Material(
        key: ValueKey('work-helper-${sub.id}'),
        type: MaterialType.transparency,
        child: InkWell(
          key: ValueKey('work-helper-open-${sub.id}'),
          borderRadius: shape,
          onTap: () => openWorkHelper(context, scope, sub),
          onLongPress: scope.readOnly ? null : () => _menu(context),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: HermesSpace.tap),
            child: Center(
              child: LiveTurnRowPill(row: row, showTime: !sub.status.live),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (compact) return _pill(context);
    final s = Strings.of(context);
    final t = WorkTexts.of(context);
    final colors = Theme.of(context).hermes;
    final seconds = workHelperSeconds(sub, now);
    final who = workHelperWho(
      s,
      sub,
      parentAgent: parentAgent,
      parentName: parentName,
      nameOf: scope.feed.agentLabel,
    );
    final state = workHelperState(s, sub, waiting: waiting);
    final time = seconds == null
        ? null
        : sub.status.live
        ? WorkTexts.clock(seconds)
        : t.duration(seconds);
    final line = [who, state, ?time].join(' · ');
    final Color tone = waiting && sub.status.live
        ? colors.warning
        : sub.status.live
        ? colors.accentText
        : sub.status.isFailure
        ? colors.error
        : colors.textSecondary;
    final Widget status = switch (sub.status) {
      WorkSubagentStatus.completed => Icon(
        HIcons.check_rounded,
        size: 18,
        color: colors.success,
      ),
      _ when waiting && sub.status.live => Icon(
        HIcons.pan_tool_rounded,
        size: 16,
        color: colors.warning,
      ),
      _ when sub.status.live =>
        MediaQuery.disableAnimationsOf(context)
            ? Icon(HIcons.more_horiz_rounded, size: 18, color: tone)
            : const ConsoleLoader.small(dimension: 16),
      _ when sub.status.isFailure => Icon(
        sub.status == WorkSubagentStatus.interrupted
            ? HIcons.stop_circle_outlined
            : HIcons.error_outline_rounded,
        size: 18,
        color: sub.status == WorkSubagentStatus.interrupted
            ? colors.textSecondary
            : colors.error,
      ),
      _ => const SizedBox.shrink(),
    };
    final title = workHelperTitle(s, sub);
    return Container(
      key: ValueKey('work-helper-${sub.id}'),
      decoration: BoxDecoration(
        color: colors.surfaceVariant.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(HermesRadius.row),
        border: Border.all(
          color: waiting && sub.status.live
              ? colors.warning.withValues(alpha: 0.6)
              : colors.divider,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              button: true,
              label: '$title. $line',
              excludeSemantics: true,
              child: InkWell(
                key: ValueKey('work-helper-open-${sub.id}'),
                borderRadius: BorderRadius.circular(HermesRadius.row),
                onTap: () => openWorkHelper(context, scope, sub),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: HermesSpace.tap),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: HermesSpace.x2,
                      vertical: HermesSpace.x1,
                    ),
                    child: Row(
                      children: [
                        AgentMark(
                          agent: sub.agent,
                          mark: scope.feed.agentOf(sub.agent)?.mark ?? '',
                          label: scope.feed.agentLabel(sub.agent),
                          size: 22,
                        ),
                        const SizedBox(width: HermesSpace.x2),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: HermesType.body.copyWith(
                                  color: colors.textPrimary,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                line,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: HermesType.support.copyWith(color: tone),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: HermesSpace.x2),
                        status,
                        Icon(
                          HIcons.chevron_right_rounded,
                          size: 18,
                          color: colors.textSecondary,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (!scope.readOnly)
            IconButton(
              key: ValueKey('work-helper-more-${sub.id}'),
              tooltip: s.hilMore,
              constraints: const BoxConstraints(
                minWidth: HermesSpace.tap,
                minHeight: HermesSpace.tap,
              ),
              icon: Icon(
                HIcons.more_vert_rounded,
                size: 18,
                color: colors.textSecondary,
              ),
              onPressed: () => _menu(context),
            ),
        ],
      ),
    );
  }

  Future<void> _menu(BuildContext context) async {
    final s = Strings.of(context);
    final live = sub.status.live;
    final choice = await showHermesOptions<_HelperAction>(
      context: context,
      title: workHelperTitle(s, sub),
      surfaceKey: ValueKey('work-helper-menu-${sub.id}'),
      options: [
        HermesOption(
          key: const ValueKey('work-helper-action-open'),
          value: _HelperAction.open,
          label: s.hilHOpen,
          icon: HIcons.chevron_right_rounded,
        ),
        if (live)
          HermesOption(
            key: const ValueKey('work-helper-action-write'),
            value: _HelperAction.write,
            label: s.hilHWrite,
            subtitle: sub.acceptingSteer ? null : s.hilHCannotWrite(parentName),
            icon: HIcons.chat_bubble_outline_rounded,
            enabled: sub.acceptingSteer,
          ),
        if (live && sub.canStop)
          HermesOption(
            key: const ValueKey('work-helper-action-stop'),
            value: _HelperAction.stop,
            label: s.hilStop,
            icon: HIcons.stop_circle_outlined,
          ),
        if (live && !sub.canStop)
          HermesOption(
            key: const ValueKey('work-helper-action-stop-parent'),
            value: _HelperAction.stopParent,
            label: s.hilHStopParent(parentName),
            subtitle: s.hilHCannotStop(parentName),
            icon: HIcons.stop_circle_outlined,
          ),
      ],
    );
    if (choice == null || !context.mounted) return;
    switch (choice) {
      case _HelperAction.open:
        await openWorkHelper(context, scope, sub);
      case _HelperAction.write:
        await writeToWorkHelper(context, scope, sub);
      case _HelperAction.stop:
        await stopWorkHelper(context, scope, sub);
      case _HelperAction.stopParent:
        await stopWorkParentOf(context, scope, sub);
    }
  }
}
