// The agents of a profile's chat as the owner approved them (T3's structure
// in the app's look, mock v6, 29 nov): one row per agent and helper
// ([workAgentEntries]) for the «Agentes» sheet (work_agents_sheet.dart) and
// the pill above the box (`workAgentCount`: the team's agents only);
// where the profile delegated, only a quiet line ([WorkChatAgentLine]).
// Only what the plugin publishes is said: a team agent has no model in
// `Work.agents`, so its second line names the agent alone; times come from
// the steps, `current.since` and the helpers' own clocks, never guessed.
library;

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/tokens.dart' show HermesType;
import '../../../models/activity_snapshot.dart' show ActivityStepStatus;
import '../../../models/connection.dart';
import '../../../theme/app_theme.dart';
import '../../../theme/work_band_tokens.dart';
import '../../agent_timeline.dart';
import '../../console_agents_hub.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import 'work_clock.dart';
import 'work_helpers_view.dart';
import 'work_texts.dart';
import 'work_thread_controller.dart';

/// Where an agent is, in the dot's and the state's words.
enum WorkAgentPhase { working, asking, waiting, done, failed, stopped }

/// One agent or helper of a thread, as a card or a row says it.
final class WorkAgentEntry {
  const WorkAgentEntry({
    required this.work,
    required this.phase,
    required this.title,
    required this.agentId,
    required this.agentName,
    this.agent,
    this.helper,
    this.level = 0,
    this.mark = '',
    this.model,
    this.effort,
    this.now,
    this.since,
    this.until,
    this.seconds,
  });

  final Work work;

  /// A team agent, or null for a helper.
  final WorkAgent? agent;
  final WorkSubagent? helper;

  /// 0 for the team; 1 and more for helpers, by who asked for whom.
  final int level;
  final WorkAgentPhase phase;

  /// Its task: the part it was given, else the thread's title.
  final String title;
  final String agentId;
  final String agentName;
  final String mark;

  /// What the plugin publishes of its model and reasoning effort.
  final String? model;
  final String? effort;

  /// What it does now, in words; null when nothing is published.
  final String? now;

  /// Its clock: from [since] to [until] (or now), epoch seconds.
  final double? since;
  final double? until;

  /// A length the plugin gave (a helper that ended).
  final int? seconds;

  String get id => helper?.id ?? agent?.session ?? agentId;

  /// Its own conversation (a team agent, a helper with a session).
  String? get session => agent?.session ?? helper?.childSession;

  bool get live =>
      phase == WorkAgentPhase.working || phase == WorkAgentPhase.asking;

  int? secondsAt(DateTime now) =>
      seconds ?? WorkTexts.elapsed(since, end: until, now: now);
}

/// The last step of [session] in progress, from its open stream (the sheet
/// or an agent's chat holds one), as `(tool, detail)`.
(String, String?)? _liveStep(WorkThreadController? controller, String? id) {
  final thread = controller?.threadFor(id);
  if (thread == null || !thread.running) return null;
  for (final item in thread.items.reversed) {
    if (item is AgentStepItem) {
      if (item.step.status != ActivityStepStatus.running) return null;
      return (item.step.label, item.step.detail);
    }
  }
  return null;
}

/// The stage [agent] works in: the newest of its role's kind.
WorkStage? _stageOf(Work work, WorkAgent agent) {
  final kind = agent.role == WorkAgentRole.review
      ? WorkStageKind.review
      : WorkStageKind.code;
  WorkStage? found;
  for (final stage in work.stages) {
    if (stage.kind != kind) continue;
    if (stage.byId != null &&
        stage.byId != agent.agent &&
        stage.byId != agent.session) {
      continue;
    }
    found = stage;
  }
  return found;
}

/// The team of [work] and their helpers, in order: each agent, then the
/// helpers that hang from it, depth first. [controller], when one is open,
/// adds what the agents' streams said since the last row.
List<WorkAgentEntry> workAgentEntries(
  Work work, {
  required WorkTexts t,
  required AgentNameOf nameOf,
  required String Function(String agent) markOf,
  List<WorkNeed> needs = const [],
  WorkThreadController? controller,
  bool helpers = true,
}) {
  final s = t.s;
  final asking = <String>{
    for (final need in needs)
      if (need.work == work.id && need.kind == WorkNeedKind.approval)
        need.subagentId ?? need.session ?? '',
  };
  final current = work.current;
  final rows = workHelperRows(work, controller?.liveSubagents ?? const {});
  final out = <WorkAgentEntry>[];
  for (final agent in work.team) {
    final session = agent.session;
    final stage = _stageOf(work, agent);
    final busy = current != null && current.session == session;
    final WorkAgentPhase phase;
    if (agent.waiting || (session != null && asking.contains(session))) {
      phase = WorkAgentPhase.asking;
    } else if (agent.running) {
      phase = WorkAgentPhase.working;
    } else if (work.state == WorkState.failed &&
        stage?.state == WorkStageState.failed) {
      phase = WorkAgentPhase.failed;
    } else if (work.state == WorkState.stopped ||
        stage?.state == WorkStageState.stopped) {
      phase = WorkAgentPhase.stopped;
    } else if (stage?.state == WorkStageState.done ||
        stage?.state == WorkStageState.ended ||
        (!work.state.live && session != null)) {
      phase = WorkAgentPhase.done;
    } else {
      phase = WorkAgentPhase.waiting;
    }
    final live = _liveStep(controller, session);
    final name = t.agentName(agent, nameOf);
    // What it does now, in WorkTexts' words («Claude Code está leyendo
    // README.md»), never the raw command.
    String? now;
    if (live != null) {
      now = t.toolText(name, live.$1, live.$2);
    } else if (busy && current.kind == WorkCurrentKind.tool) {
      now = t.toolText(name, current.toolName, current.toolDetail);
    } else if (busy && current.kind == WorkCurrentKind.task) {
      final task = current.task;
      now = task == null || task.trim().isEmpty
          ? null
          : s.hilNowTask(name, task);
    } else if (phase == WorkAgentPhase.asking) {
      now = s.hilStatusPermission;
    } else if (phase == WorkAgentPhase.working) {
      now = s.hilNowThinking(name);
    } else if (phase == WorkAgentPhase.waiting) {
      now = s.hilPNotStarted;
    }
    out.add(
      WorkAgentEntry(
        work: work,
        agent: agent,
        phase: phase,
        title: _teamTitle(t, work, agent),
        agentId: agent.agent,
        agentName: name,
        mark: agent.mark.isNotEmpty ? agent.mark : markOf(agent.agent),
        model: agent.model,
        effort: agent.effort,
        now: now == null || now.isEmpty ? null : now,
        since: busy && current.since != null
            ? (stage?.state == WorkStageState.now
                  ? stage?.startedAt ?? current.since
                  : current.since)
            : stage?.startedAt,
        until: phase == WorkAgentPhase.working || phase == WorkAgentPhase.asking
            ? null
            : stage?.endedAt,
      ),
    );
    if (!helpers || session == null) continue;
    for (final entry in workHelperTree(rows, session)) {
      final sub = entry.sub;
      final hPhase = asking.contains(sub.id) && sub.status.live
          ? WorkAgentPhase.asking
          : sub.status.live
          ? WorkAgentPhase.working
          : sub.status == WorkSubagentStatus.interrupted
          ? WorkAgentPhase.stopped
          : sub.status.isFailure
          ? WorkAgentPhase.failed
          : WorkAgentPhase.done;
      final helperAgent = sub.agent.isEmpty ? agent.agent : sub.agent;
      final tool = sub.lastTool;
      out.add(
        WorkAgentEntry(
          work: work,
          helper: sub,
          level: entry.level + 1,
          phase: hPhase,
          title: workHelperTitle(s, sub),
          agentId: helperAgent,
          agentName: sub.agent.isEmpty || sub.agent == agent.agent
              ? s.hilHHelperOf(name)
              : s.hilHAskedFor(nameOf(sub.agent), name),
          mark: markOf(helperAgent),
          model: sub.model,
          now: hPhase == WorkAgentPhase.working && tool != null
              ? s.hilPNow(t.activity(tool, null))
              : (sub.summary?.split('\n').first.trim().isNotEmpty ?? false)
              ? sub.summary!.split('\n').first.trim()
              : null,
          since: sub.status.live ? sub.startedAt : null,
          seconds: sub.status.live ? null : sub.durationSeconds?.round(),
        ),
      );
    }
  }
  return out;
}

/// The title of a team agent's card: its task, else the thread's title,
/// else its project. L5 (the owner, 04-dic): a reviewer has no task from the
/// plugin, so its card says which thread it reviews. L14 (the owner, 05-dic):
/// the reviewer's role goes in front of it («Revisa · L2: cabeceras»), so
/// an ellipsis cuts the thread and never the role, and the second line
/// keeps its room for the model. The coder, the thread's usual agent, says
/// no role.
String _teamTitle(WorkTexts t, Work work, WorkAgent agent) {
  final what =
      agent.task ??
      (work.title.isNotEmpty ? work.title : work.projectName);
  if (agent.role != WorkAgentRole.review) return what;
  final role = t.role(WorkAgentRole.review);
  return what.isEmpty ? role : '$role · $what';
}

/// The second line of a card: the agent's name, then what the plugin
/// publishes of its model and effort. The reviewer's role is in its title
/// ([_teamTitle]).
String workAgentMeta(WorkAgentEntry entry) => workAgentMetaFits(entry).first;

/// [workAgentMeta] and, after it, shorter ways to say it, in the order a
/// narrow card falls back to them (L14, the owner: «que el modelo no se corte a
/// 390 dp»): the effort gives way first, then the agent's name (its logo
/// still says it), and the model last of all.
List<String> workAgentMetaFits(WorkAgentEntry entry) {
  final name = entry.agentName;
  final model = entry.model;
  final effort = entry.effort;
  String line(List<String?> parts) => [
    for (final part in parts)
      if (part != null && part.isNotEmpty) part,
  ].join(' · ');
  final fits = <String>[
    line([name, model, effort]),
    line([name, model]),
    line([model]),
  ];
  final out = [
    for (final (i, fit) in fits.indexed)
      if (fit.isNotEmpty && !fits.take(i).contains(fit)) fit,
  ];
  return out.isEmpty ? const [''] : out;
}

/// The words of [phase] on the first line.
String workAgentPhaseText(Strings s, WorkAgentPhase phase) => switch (phase) {
  WorkAgentPhase.working => s.hilPWorking,
  WorkAgentPhase.asking => s.hilStatusPermission,
  WorkAgentPhase.waiting => s.hilPWaiting,
  WorkAgentPhase.done => s.hilStatusDone,
  WorkAgentPhase.failed => s.hilStatusFailed,
  WorkAgentPhase.stopped => s.hilStatusStopped,
};

Color workAgentPhaseColor(HermesThemeColors colors, WorkAgentPhase phase) =>
    switch (phase) {
      WorkAgentPhase.working => colors.success,
      WorkAgentPhase.asking => colors.warning,
      WorkAgentPhase.waiting => colors.textSecondary,
      WorkAgentPhase.done => colors.success,
      WorkAgentPhase.failed => colors.error,
      WorkAgentPhase.stopped => colors.textSecondary,
    };

/// Where the profile's chat delegated: one quiet line while its agents are
/// active — «Trabajando 55 s» while one works, «Esperando a los agentes»
/// while they only wait — and nothing once they stopped or ended. Who they
/// are and what each does is in «Agentes», from the pill above the box.
/// Reads the shared feed only (no agent stream is opened for it).
class WorkChatAgentLine extends StatefulWidget {
  const WorkChatAgentLine({
    required this.connection,
    required this.workIds,
    this.hub,
    super.key,
  });

  final SavedConnection connection;
  final List<String> workIds;
  final ConsoleAgentsHub? hub;

  @override
  State<WorkChatAgentLine> createState() => _WorkChatAgentLineState();
}

class _WorkChatAgentLineState extends State<WorkChatAgentLine> {
  late WorkFeed _feed = WorkFeed.acquire(widget.connection, hub: widget.hub);

  @override
  void didUpdateWidget(WorkChatAgentLine old) {
    super.didUpdateWidget(old);
    if (old.connection.id != widget.connection.id || old.hub != widget.hub) {
      _feed.release();
      _feed = WorkFeed.acquire(widget.connection, hub: widget.hub);
    }
  }

  @override
  void dispose() {
    _feed.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _feed,
    builder: (context, _) {
      final t = WorkTexts.of(context);
      final live = [
        for (final id in widget.workIds)
          if (_feed.work(id) case final work?
              when work.state != WorkState.proposed)
            ...workAgentEntries(
              work,
              t: t,
              nameOf: _feed.agentLabel,
              markOf: (a) => _feed.agentOf(a)?.mark ?? '',
              needs: _feed.needs.needs,
            ).where((e) => e.live),
      ];
      if (live.isEmpty) return const SizedBox.shrink();
      final working = [
        for (final e in live)
          if (e.phase == WorkAgentPhase.working) e,
      ];
      return WorkClock(
        active: working.isNotEmpty,
        builder: (context, now) {
          final s = Strings.of(context);
          final colors = Theme.of(context).hermes;
          int? longest;
          for (final entry in working) {
            final seconds = entry.secondsAt(now);
            if (seconds != null && (longest == null || seconds > longest)) {
              longest = seconds;
            }
          }
          final text = working.isEmpty
              ? s.hilAgtWaitingAgents
              : longest == null
              ? s.hilPWorking
              : s.hilAgtWorkingFor(t.duration(longest));
          return Padding(
            key: const ValueKey('work-chat-line'),
            padding: HermesWorkBand.chatLinePadding,
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: HermesType.support.copyWith(
                color: colors.textSecondary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          );
        },
      );
    },
  );
}
