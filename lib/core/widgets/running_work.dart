import 'package:hermes_android/core/design/hicons.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import 'hermes_stop_circle.dart';

import '../../l10n/app_localizations.dart';
import '../design/list.dart' show HermesSectionHeader;
import '../design/tokens.dart';
import '../models/activity_snapshot.dart';
import '../models/session_activity.dart';
import '../models/subagent_activity.dart';
import '../screens/subagent_detail_screen.dart'
    show subagentElapsed, subagentHumanStatus, subagentTitle;
import '../theme/app_theme.dart';
import 'activity_pill.dart' show ActivityTicker, formatTurnElapsed;
import 'chat/chat_markdown_body.dart' show chatCodeTextStyle;
import 'goal_glyph.dart';

// ─────────────────────────────────────────────────────────────────────────────
// «En marcha» · what a conversation still has alive outside its turn
//
// Subagents, background processes, loops and the goal. One widget, with its
// rows, their actions and its own clock; it knows nothing of where it is
// shown and draws nothing while nothing is alive. What the TURN does is told
// in the transcript, never here.
// ─────────────────────────────────────────────────────────────────────────────

/// What can be done from a row of [RunningWork]. A null action is not
/// offered. Steering a turn is typing in the composer while it runs.
class RunningWorkActions {
  const RunningWorkActions({
    this.goalDetails,
    this.pauseGoal,
    this.resumeGoal,
    this.openSubagent,
    this.dismissSubagents,
    this.stopProcess,
    this.stopAllProcesses,
    this.clearGoal,
    this.clearSchedule,
    this.clearEnded,
  });

  static const RunningWorkActions none = RunningWorkActions();

  /// Opens the goal: what it is, and where it is cleared.
  final VoidCallback? goalDetails;
  final VoidCallback? pauseGoal;
  final VoidCallback? resumeGoal;

  /// Opens the subagent's detail page; `null` = the first one.
  final void Function(SubagentActivity? activity)? openSubagent;

  /// Clears the subagents that ended.
  final VoidCallback? dismissSubagents;

  /// Stops one background process.
  final void Function(SessionActivityProcess process)? stopProcess;

  /// Stops every background process of the conversation at once; offered
  /// only while two or more are alive (one has its own «Stop»).
  final VoidCallback? stopAllProcesses;

  /// Clears on the server the goal that ended (`goal.clear`).
  final VoidCallback? clearGoal;

  /// Clears on the server a loop or heartbeat that ended.
  final void Function(SessionActivitySchedule schedule)? clearSchedule;

  /// Clears on the server everything that ended; offered while two or
  /// more wait to be cleared (one has its own «Limpiar»).
  final VoidCallback? clearEnded;
}

/// Type and room of a row: read at the size of a reply, never a footnote.
abstract final class _Run {
  static const double title = 15;
  static const double mono = 13.5;
  static const double meta = 13.5;
  static const double icon = 20;
  static const double iconBox = 36;
  static const double minHeight = 66;
}

/// «En marcha»: the background processes, subagents, loops and goal of a
/// conversation, one roomy row each: an icon anyone recognises, what it is
/// in full, its kind in words with how it is going, and the one thing that
/// can be done to it ([actions]). What is running comes first.
///
/// It follows [snapshot] on its own and ticks its own timers, so its host
/// only places it. While nothing is alive it is an empty box.
class RunningWork extends StatelessWidget {
  const RunningWork({
    required this.snapshot,
    this.actions = RunningWorkActions.none,
    this.clock,
    this.padding = EdgeInsets.zero,
    this.title = true,
    this.showSubagents = true,
    super.key,
  });

  final ValueListenable<ActivitySnapshot> snapshot;
  final RunningWorkActions actions;

  /// The clock the conversation measures its work with.
  final DateTime Function()? clock;

  /// Around the section; not applied while it is empty.
  final EdgeInsetsGeometry padding;

  /// Whether it says «En marcha» above its rows (a host that already says
  /// it leaves it out).
  final bool title;

  /// Whether it lists the subagents, one row each. A host whose chat already
  /// shows them in their group says no: the group is the one place an agent
  /// is listed (and where its detail opens), and this card keeps what is NOT
  /// a subagent (processes, loops, the goal).
  final bool showSubagents;

  /// Whether [snapshot] has anything this section shows ([subagents]: the
  /// subagents count as content).
  static bool hasContent(ActivitySnapshot snapshot, {bool subagents = true}) =>
      snapshot.backgroundCount > 0 ||
      snapshot.hasRestingWork ||
      (subagents && snapshot.hasSubagents);

  /// How many things are alive: processes, subagents still working, loops
  /// and the goal. Subagents that ended wait to be cleared and are content,
  /// but none of them is running.
  static int aliveCount(ActivitySnapshot snapshot) {
    final subagents = snapshot.subagents.isEmpty
        ? (snapshot.subagentCount > 0
              ? snapshot.subagentCount
              : (snapshot.passiveRemote ? 1 : 0))
        : snapshot.subagentLive;
    return snapshot.processes.length +
        subagents +
        snapshot.liveSchedules.length +
        (snapshot.liveGoal == null ? 0 : 1);
  }

  /// How many subagents ended and wait to be cleared: still to be seen
  /// when nothing is alive any more.
  static int endedCount(ActivitySnapshot snapshot) => snapshot.subagentEnded;

  /// What the island says it has to open (QA 9709: the subagents live in
  /// the pill). Only subagents alive: how many of them («3 subagentes»);
  /// anything else alive too: how many things («4 en marcha»). Once none
  /// is: how the subagents still there ended («2 completados · 1 falló»),
  /// or how many ended when one of them was stopped. Null: only the name.
  static String? islandMark(Strings s, ActivitySnapshot snapshot) {
    final alive = aliveCount(snapshot);
    if (alive > 0) {
      final others =
          snapshot.processes.length +
          snapshot.liveSchedules.length +
          (snapshot.liveGoal == null ? 0 : 1);
      // The durable remote tail shares the generic counter without
      // identifying children. Only its roster confirms subagents.
      final knownSubagents =
          snapshot.subagents.isNotEmpty ||
          (!snapshot.passiveRemote && snapshot.subagentCount > 0);
      return others == 0 && knownSubagents
          ? s.subagentUiGroupTitle(alive)
          : s.runCount(alive);
    }
    final ended = endedCount(snapshot);
    if (ended == 0) return null;
    var completed = 0;
    var failed = 0;
    for (final a in snapshot.subagents) {
      if (a.phase == SubagentActivityPhase.completed) completed++;
      if (a.phase == SubagentActivityPhase.failed) failed++;
    }
    if (completed + failed < ended) return s.runEnded(ended);
    return [
      if (completed > 0) s.subagentActivityAggregateCompleted(completed),
      if (failed > 0) s.subagentActivityAggregateFailed(failed),
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<ActivitySnapshot>(
        valueListenable: snapshot,
        builder: (context, value, _) {
          if (!hasContent(value, subagents: showSubagents)) {
            return const SizedBox.shrink(key: ValueKey('running-work-empty'));
          }
          return Semantics(
            container: true,
            explicitChildNodes: true,
            child: Padding(
              key: const ValueKey('running-work'),
              padding: padding,
              child: ActivityTicker(
                active: true,
                clock: clock,
                builder: (context, now) => _rows(context, value, now),
              ),
            ),
          );
        },
      );

  Widget _rows(BuildContext context, ActivitySnapshot value, DateTime now) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final ended = [
      if (showSubagents)
        for (final a in value.subagents)
          if (a.isTerminal) a,
    ];
    // What could not be read again says so on its own rows: a stale count
    // of subagents does not put in doubt a process just confirmed alive.
    final staleWork = value.processesStale
        ? s.chaBackgroundActivityStale
        : null;
    final staleAgents = value.subagentsStale
        ? s.chaBackgroundActivityStale
        : null;
    final dismiss = ended.isNotEmpty && value.subagentLive == 0
        ? actions.dismissSubagents
        : null;
    final stopAll = value.processes.length >= 2
        ? actions.stopAllProcesses
        : null;
    final rows = [
      for (final (index, process) in value.processes.indexed)
        _process(s, process, index, now, staleWork),
      if (showSubagents)
        for (final activity in value.subagents)
          if (!activity.isTerminal &&
              !value.subagentsAbsentConfirmed.contains(activity.key))
            _subagent(s, colors, activity, now, staleAgents),
      // Subagents known only by their number.
      if (showSubagents && value.subagents.isEmpty && value.hasSubagents)
        _RunningRow(
          key: const ValueKey('running-subagents-count'),
          icon: HIcons.smart_toy_outlined,
          kind: s.runKindSubagent,
          live: !value.subagentsStale,
          title: value.subagentsStale
              ? s.subagentUiStatusUnconfirmed
              : value.subagentCount == 0
              ? s.chaBackgroundWorkTitle
              : s.liveSubagentsWorking(value.subagentCount),
          meta: s.runKindSubagent,
          stale: staleAgents,
        ),
      for (final (index, schedule) in value.liveSchedules.indexed)
        _schedule(context, s, schedule, index, staleWork),
      if (value.liveGoal ?? value.pausedGoal case final goal?)
        _goal(s, goal, staleWork, idle: value.goalOutlivedStop),
      for (final activity in ended) _subagent(s, colors, activity, now, null),
    ];
    // What ended on the server and waits there to be cleared: listed apart,
    // not counted, and cleared on the server (never only hidden here).
    final endedWork = [
      for (final (index, schedule) in value.endedSchedules.indexed)
        _endedSchedule(s, schedule, index),
      if (value.endedGoal case final goal?) _endedGoal(s, goal),
    ];
    final clearEnded = endedWork.length >= 2 ? actions.clearEnded : null;
    final line = Divider(
      height: 1,
      thickness: 1,
      color: colors.divider.withValues(alpha: 0.5),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (title)
          HermesSectionHeader(
            s.runTitle,
            key: const ValueKey('running-work-title'),
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 4),
          ),
        for (final (index, row) in rows.indexed) ...[if (index > 0) line, row],
        if (endedWork.isNotEmpty) ...[
          if (rows.isNotEmpty) line,
          Padding(
            key: const ValueKey('running-ended-header'),
            padding: const EdgeInsetsDirectional.fromSTEB(14, 8, 12, 2),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    s.runEndedGroup,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                ),
                if (clearEnded != null)
                  _RowAction(
                    key: const ValueKey('running-clear-ended'),
                    label: s.runClearEnded,
                    onPressed: clearEnded,
                  ),
              ],
            ),
          ),
          for (final (index, row) in endedWork.indexed) ...[
            if (index > 0) line,
            row,
          ],
        ],
        if (dismiss != null || stopAll != null)
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(end: 12, bottom: 4),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                alignment: WrapAlignment.end,
                children: [
                  if (stopAll != null)
                    _RowAction(
                      key: const ValueKey('running-processes-stop-all'),
                      label: s.chatRetouchProcessesStopAll,
                      about: s.runKindProcess,
                      onPressed: stopAll,
                    ),
                  if (dismiss != null)
                    _RowAction(
                      key: const ValueKey('running-subagents-dismiss'),
                      label: s.inAppDismiss,
                      onPressed: dismiss,
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _process(
    Strings s,
    SessionActivityProcess process,
    int index,
    DateTime now,
    String? stale,
  ) {
    final started = process.startedAt;
    final since = started == null
        ? null
        : now.toUtc().difference(started.toUtc());
    final stop = actions.stopProcess;
    // A readable name (the owner, Fold 14060: the row said «for»).
    final command = processDisplayName(process.command) ?? '';
    final more = [
      if (process.watchHit) s.chaBackgroundWatchHit,
      if (process.watchPatterns.isNotEmpty)
        '${s.chaBackgroundWatchPatterns}: ${process.watchPatterns.join(', ')}',
    ];
    // Hoja v58 (the owner): its real command, else «Proceso N» (never «cd»).
    final title = command.isEmpty ? s.runProcessNumbered(index + 1) : command;
    final notifies = s.runProcessNotifiesShort;
    return _RunningRow(
      key: ValueKey('running-process-${process.id}'),
      // The icon the transcript gives a command that runs.
      icon: HIcons.terminal_rounded,
      kind: s.runKindProcess,
      live: true,
      title: title,
      titleKey: ValueKey('running-process-title-${process.id}'),
      mono: command.isNotEmpty,
      // Hoja A (the owner, v41): a card like the agents', its name on one line.
      card: true,
      titleLines: 1,
      // v58: the grey detail says what it does for you; how long it has
      // been at it goes on the right, as on every row.
      meta: process.notifyOnComplete
          ? notifies.substring(0, 1).toUpperCase() + notifies.substring(1)
          : s.runKindProcess,
      more: more.isEmpty ? null : more.join(' · '),
      stale: stale,
      trailing: since == null
          ? null
          : formatTurnElapsed(since.isNegative ? Duration.zero : since),
      trailingKey: ValueKey('running-process-elapsed-${process.id}'),
      action: stop == null
          ? null
          : HermesStopCircle(
              key: ValueKey('running-process-stop-${process.id}'),
              label: s.chaBackgroundActionStop,
              about: title,
              onPressed: () => stop(process),
            ),
    );
  }

  Widget _subagent(
    Strings s,
    HermesThemeColors colors,
    SubagentActivity activity,
    DateTime now,
    String? stale,
  ) {
    final status = subagentHumanStatus(s, activity);
    // Using a tool: which one, by its public name (never its arguments).
    final tool = activity.phase == SubagentActivityPhase.tool
        ? activity.details.activeToolName?.trim()
        : null;
    final elapsed = subagentElapsed(activity, now);
    final ended = activity.isTerminal;
    final open = actions.openSubagent;
    return _RunningRow(
      key: ValueKey('running-subagent-${activity.key.stableId}'),
      // The app's icon for an agent (the Bots tab, Mission Control).
      icon: HIcons.smart_toy_outlined,
      kind: s.runKindSubagent,
      live: !ended,
      muted: ended,
      title: subagentTitle(s, activity, maxChars: 120),
      meta: [
        s.runKindSubagent,
        tool == null || tool.isEmpty
            ? status.label
            : s.subagentUiStepTool(tool),
        if (elapsed != null) formatTurnElapsed(elapsed),
        if (activity.progress case final progress?)
          s.subagentActivityProgress(
            progress.displayTaskIndex,
            progress.taskCount,
          ),
      ].join(' · '),
      metaColor: status.tone == HermesStatusTone.error ? colors.error : null,
      stale: stale,
      onTap: open == null ? null : () => open(activity),
      action: open == null
          ? null
          : _RowAction(
              key: ValueKey('running-subagent-open-${activity.key.stableId}'),
              label: s.islandSee,
              about: s.runKindSubagent,
              onPressed: () => open(activity),
            ),
    );
  }

  Widget _schedule(
    BuildContext context,
    Strings s,
    SessionActivitySchedule schedule,
    int index,
    String? stale,
  ) {
    final loc = MaterialLocalizations.of(context);
    String time(DateTime value) =>
        loc.formatTimeOfDay(TimeOfDay.fromDateTime(value.toLocal()));
    final isLoop = schedule.kind == SessionActivityScheduleKind.loop;
    final name = isLoop ? s.chaBackgroundLoop : s.chaBackgroundHeartbeat;
    // Only what explains why it is not simply running.
    final more = [
      if (schedule.status != 'active') _statusWord(s, schedule.status),
      if (schedule.awaitingResponse) s.chaBackgroundAwaitingResponse,
      if (schedule.deferredByGoal) s.chaBackgroundDeferredByGoal,
    ];
    return _RunningRow(
      key: ValueKey('running-${isLoop ? 'loop' : 'heartbeat'}-$index'),
      // The clock of everything scheduled (Cron, the drawer, the dock).
      icon: HIcons.schedule_rounded,
      kind: name,
      title: name,
      meta: [
        s.chaBackgroundInterval(_every(schedule.interval)),
        if (schedule.nextDueAt case final next?) s.runNextDue(time(next)),
      ].join(' · '),
      more: more.isEmpty ? null : more.join(' · '),
      stale: stale,
    );
  }

  /// [idle]: only the turn was stopped and no turn runs since. The active
  /// goal then does nothing until the next message, and its row says so.
  Widget _goal(
    Strings s,
    SessionActivityGoal goal,
    String? stale, {
    bool idle = false,
  }) {
    final details = actions.goalDetails;
    final (label, act) = switch (goal.status) {
      'paused' when actions.resumeGoal != null => (
        s.chaGoalActionResume,
        actions.resumeGoal,
      ),
      'active' when actions.pauseGoal != null => (
        s.chaGoalActionPause,
        actions.pauseGoal,
      ),
      _ => (s.islandSee, details),
    };
    return _RunningRow(
      key: const ValueKey('running-goal'),
      icon: HIcons.flag_outlined,
      glyph: GoalGlyph(
        key: const ValueKey('running-goal-glyph'),
        state: goal.status == 'paused'
            ? GoalGlyphState.paused
            : GoalGlyphState.active,
        size: _Run.icon,
      ),
      kind: s.runKindGoal,
      title: goal.title.trim().isEmpty ? s.chaGoalSheetTitle : goal.title,
      meta: '${s.runKindGoal} · ${_goalWord(s, goal.status).toLowerCase()}',
      more: idle && goal.status == 'active' ? s.runGoalIdleWarning : null,
      stale: stale,
      onTap: details,
      action: act == null
          ? null
          : _RowAction(
              key: const ValueKey('running-goal-action'),
              label: label,
              about: s.runKindGoal,
              onPressed: act,
            ),
    );
  }

  Widget _endedGoal(Strings s, SessionActivityGoal goal) {
    final clear = actions.clearGoal;
    return _RunningRow(
      key: const ValueKey('running-goal-ended'),
      icon: HIcons.check_circle_outline,
      glyph: const GoalGlyph(
        key: ValueKey('running-goal-glyph'),
        state: GoalGlyphState.ended,
        size: _Run.icon,
      ),
      kind: s.runKindGoal,
      muted: true,
      title: goal.title.trim().isEmpty ? s.chaGoalSheetTitle : goal.title,
      meta: '${s.runKindGoal} · ${s.chaBackgroundStatusDone.toLowerCase()}',
      onTap: actions.goalDetails,
      action: clear == null
          ? null
          : _RowAction(
              key: const ValueKey('running-goal-clear'),
              label: s.runClear,
              about: s.runKindGoal,
              onPressed: clear,
            ),
    );
  }

  Widget _endedSchedule(
    Strings s,
    SessionActivitySchedule schedule,
    int index,
  ) {
    final isLoop = schedule.kind == SessionActivityScheduleKind.loop;
    final name = isLoop ? s.chaBackgroundLoop : s.chaBackgroundHeartbeat;
    final id = '${isLoop ? 'loop' : 'heartbeat'}-$index';
    final clear = actions.clearSchedule;
    return _RunningRow(
      key: ValueKey('running-ended-$id'),
      icon: HIcons.check_circle_outline,
      kind: name,
      muted: true,
      title: name,
      meta: '$name · ${s.chaBackgroundStatusDone.toLowerCase()}',
      action: clear == null
          ? null
          : _RowAction(
              key: ValueKey('running-clear-$id'),
              label: s.runClear,
              about: name,
              onPressed: () => clear(schedule),
            ),
    );
  }

  /// A paused goal is «En espera»: it waits for Reanudar.
  static String _goalWord(Strings s, String value) =>
      value == 'paused' ? s.runGoalOnHold : _statusWord(s, value);

  static String _statusWord(Strings s, String value) => switch (value) {
    'active' => s.chaBackgroundStatusActive,
    'paused' => s.chaBackgroundStatusPaused,
    'waiting' => s.chaBackgroundStatusWaiting,
    'done' => s.chaBackgroundStatusDone,
    _ => value,
  };

  static String _every(Duration value) {
    if (value.inHours > 0 && value.inMinutes % 60 == 0) {
      return '${value.inHours} h';
    }
    if (value.inMinutes > 0) return '${value.inMinutes} min';
    return '${value.inSeconds} s';
  }
}

/// One thing that is alive: an icon in its own square, what it is in full,
/// its kind in words with how it is going and, at the end, the one thing
/// that can be done to it. Nothing is cut at a phone's width: words wrap.
class _RunningRow extends StatelessWidget {
  const _RunningRow({
    required this.icon,
    required this.kind,
    required this.title,
    required this.meta,
    this.glyph,
    this.live = false,
    this.muted = false,
    this.mono = false,
    this.metaColor,
    this.more,
    this.stale,
    this.action,
    this.onTap,
    this.card = false,
    this.titleLines = 6,
    this.titleKey,
    this.trailing,
    this.trailingKey,
    super.key,
  });

  /// Painted as a card (the chrome's raised fill and hairline) with its icon
  /// on a tile, like the agents' cards of the sheet (hoja A, v41).
  final bool card;

  /// Lines the name may take; past them it ends in an ellipsis.
  final int titleLines;

  /// The title's key (hoja v58: a process is found by its name).
  final Key? titleKey;

  /// How long it has been at it, on the right (hoja v58): a duration,
  /// never a time of the clock.
  final String? trailing;
  final Key? trailingKey;

  final IconData icon;

  /// A drawn mark instead of [icon] (the goal's), in the same box and ink.
  final Widget? glyph;

  /// What the icon stands for, in words (read by a screen reader).
  final String kind;

  /// It is running now. The meta line says so in words; the icon keeps the
  /// one quiet ink of the chat's step rows (no tinted tile, no dot).
  final bool live;

  /// It ended: its name steps back.
  final bool muted;
  final String title;

  /// A command: set in the code face.
  final bool mono;

  /// The kind in words and how it is going.
  final String meta;
  final Color? metaColor;

  /// What else is known of it, on a line of its own.
  final String? more;

  /// Said when this is only the last state known of it.
  final String? stale;

  final Widget? action;

  /// The whole row opens what there is to see of it.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final quiet = TextStyle(
      fontSize: _Run.meta,
      height: 1.35,
      color: colors.textSecondary,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    // With large text the action goes under the words instead of
    // squeezing them into a sliver beside it.
    final stacked =
        action != null && MediaQuery.textScalerOf(context).scale(10) >= 14;
    final tap = onTap;
    final said = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: _Run.minHeight - 20),
      child: Row(
        children: [
          // The icon alone, in the quiet ink: no coloured tile behind it.
          Container(
            width: _Run.iconBox,
            height: _Run.iconBox,
            decoration: card
                ? BoxDecoration(
                    color: HermesChrome.of(colors).opaque,
                    borderRadius: BorderRadius.circular(HermesRadius.control),
                  )
                : null,
            child: glyph == null
                ? Icon(
                    icon,
                    size: _Run.icon,
                    color: colors.textSecondary,
                    semanticLabel: kind,
                  )
                : Semantics(
                    label: kind,
                    child: IconTheme.merge(
                      data: IconThemeData(color: colors.textSecondary),
                      child: Center(child: glyph),
                    ),
                  ),
          ),
          const SizedBox(width: 13),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  key: titleKey,
                  maxLines: titleLines,
                  overflow: TextOverflow.ellipsis,
                  style: mono
                      // The code face of the transcript.
                      ? chatCodeTextStyle(
                          colors.textPrimary,
                          fontSize: _Run.mono,
                        ).copyWith(height: 1.35, fontWeight: FontWeight.w600)
                      : TextStyle(
                          fontSize: _Run.title,
                          height: 1.3,
                          fontWeight: FontWeight.w600,
                          color: muted
                              ? colors.textSecondary
                              : colors.textPrimary,
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Text.rich(
                    TextSpan(text: meta),
                    style: quiet.copyWith(color: metaColor),
                  ),
                ),
                if (more != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Text(more!, style: quiet.copyWith(fontSize: 13)),
                  ),
                if (stale != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Text(
                      stale!,
                      style: quiet.copyWith(
                        fontSize: 13,
                        color: colors.warning,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    // What the row says is ONE node for a screen reader (its kind, its
    // name, how it is going); its action is a button of its own beside it.
    final words = MergeSemantics(
      child: tap == null
          ? said
          : InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: tap,
              child: said,
            ),
    );
    final row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: _Run.minHeight),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(14, 10, 12, 10),
        child: stacked
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  words,
                  Padding(
                    padding: const EdgeInsetsDirectional.only(
                      start: _Run.iconBox + 13,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (trailing != null)
                          Padding(
                            padding: const EdgeInsetsDirectional.only(
                              end: HermesSpace.x2,
                            ),
                            child: Text(
                              trailing!,
                              key: trailingKey,
                              maxLines: 1,
                              style: quiet,
                            ),
                          ),
                        ?action,
                      ],
                    ),
                  ),
                ],
              )
            : Row(
                children: [
                  Expanded(child: words),
                  if (trailing != null)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(
                        start: HermesSpace.x2,
                      ),
                      child: Text(
                        trailing!,
                        key: trailingKey,
                        maxLines: 1,
                        style: quiet,
                      ),
                    ),
                  if (action != null)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(start: 8),
                      child: action,
                    ),
                ],
              ),
      ),
    );
    if (!card) return row;
    final chrome = HermesChrome.of(colors);
    return Padding(
      key: const ValueKey('running-row-card'),
      padding: const EdgeInsets.symmetric(
        horizontal: HermesSpace.x4,
        vertical: HermesSpace.x1,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: chrome.raised,
          borderRadius: BorderRadius.circular(HermesRadius.row),
          border: Border.all(color: chrome.line),
        ),
        child: row,
      ),
    );
  }
}

/// The one action of a row: a named pill, 36 dp tall in a 48 dp target.
class _RowAction extends StatelessWidget {
  const _RowAction({
    required this.label,
    required this.onPressed,
    this.about,
    super.key,
  });

  final String label;
  final VoidCallback onPressed;

  /// What it acts on, said after [label] to a screen reader («Detener,
  /// npm run dev»).
  final String? about;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Semantics(
      container: true,
      button: true,
      label: [label, ?about].join(', '),
      onTap: onPressed,
      excludeSemantics: true,
      child: _button(context, colors),
    );
  }

  Widget _button(BuildContext context, HermesThemeColors colors) {
    return TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        minimumSize: const Size(64, 36),
        tapTargetSize: MaterialTapTargetSize.padded,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        shape: const StadiumBorder(),
        backgroundColor: colors.textPrimary.withValues(alpha: 0.08),
        foregroundColor: colors.textPrimary,
        // The app's own face (a bare TextStyle would drop it).
        textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
          fontSize: 13.5,
          fontWeight: FontWeight.w600,
        ),
      ),
      child: Text(label),
    );
  }
}

/// The shell keywords that are no name by themselves («for», «do»…).
const Set<String> _shellConstructs = {
  'for',
  'while',
  'until',
  'if',
  'case',
  'select',
  'do',
  'then',
  'else',
  'elif',
  'done',
  'fi',
  'esac',
  'function',
  '{',
  '}',
  '(',
  ')',
  ';',
  '&&',
  '||',
  '|',
  '!',
};

/// The words a line may end in and still go on in the next one.
final RegExp _continues = RegExp(r'(\bdo|\bthen|\belse|\{|\||&&|\|\||\\)$');

/// A shell's own wrapper: `bash -lc '…'`, `sh -c "…"`.
final RegExp _shellWrapper = RegExp(
  r"""^(?:/\S*/)?(?:ba|z|da)?sh\s+-[a-z]*c\s+(['"])([\s\S]*)\1$""",
);

/// A background process's command as one readable line (el propietario, Fold 14060:
/// a loop over several lines was shown as «for»): its lines joined (with
/// «; » where one ends a command), its spaces collapsed, a shell's
/// wrapper taken off. Null when what is left is no name (empty, or a shell
/// construct by itself): its row then says what it is in words.
String? processDisplayName(String command) {
  var text = command.trim();
  final wrapped = _shellWrapper.firstMatch(text);
  if (wrapped != null) text = wrapped.group(2)!.trim();
  final out = StringBuffer();
  for (final raw in text.split('\n')) {
    final line = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (line.isEmpty) continue;
    if (out.isEmpty) {
      out.write(line);
      continue;
    }
    final before = out.toString();
    if (_continues.hasMatch(before) || before.endsWith(';')) {
      final kept = before.endsWith('\\')
          ? before.substring(0, before.length - 1).trimRight()
          : before;
      out
        ..clear()
        ..write('$kept $line');
    } else {
      out.write('; $line');
    }
  }
  var name = out.toString().trim();
  // Hoja v58 (the owner): the real command, never the «cd» that leads to it nor
  // the variables set for it: «cd /app && flutter test» is «flutter test».
  for (;;) {
    final lead = _leadingCdOrEnv.firstMatch(name);
    if (lead == null) break;
    name = name.substring(lead.end).trim();
  }
  if (name.isEmpty ||
      _shellConstructs.contains(name) ||
      _bareCd.hasMatch(name)) {
    return null;
  }
  return name;
}

/// A `cd DIR &&` (or `;`) or a `NAME=value` before the command.
final RegExp _leadingCdOrEnv = RegExp(
  r'^(?:cd(?:\s+\S+)?\s*(?:&&|;)\s*|[A-Za-z_][A-Za-z0-9_]*=\S*\s+)',
);

/// A «cd» alone, with its directory or not: not a name.
final RegExp _bareCd = RegExp(r'^cd(?:\s+\S+)?$');

/// What of the running work a change is about.
enum RunningWorkKind { subagent, process, loop, goal }

/// What happened to it.
enum RunningWorkEvent { started, ended, failed }

/// One thing worth saying about the running work: something started, ended
/// or failed between two snapshots.
@immutable
final class RunningWorkChange {
  const RunningWorkChange(this.event, {required this.kind, this.name});

  final RunningWorkEvent event;
  final RunningWorkKind kind;

  /// What it is called (a command, a goal's title, a subagent's task).
  final String? name;

  /// The most telling difference between what was alive [before] and what is
  /// alive [after]: a failure first, then an end, then a start. Null when
  /// nothing of it changed. [before] is null for the first look at a
  /// conversation, which is not news: its count says what is alive.
  static RunningWorkChange? between(
    ActivitySnapshot? before,
    ActivitySnapshot after,
    Strings strings,
  ) {
    if (before == null) return null;
    RunningWorkChange? started;
    RunningWorkChange? ended;

    String? named(String value) => value.trim().isEmpty ? null : value.trim();

    // Subagents, one by one where they are known.
    final known = {for (final a in before.subagents) a.key: a};
    for (final a in after.subagents) {
      final was = known[a.key];
      if (a.phase == SubagentActivityPhase.failed) {
        if (was?.phase != SubagentActivityPhase.failed) {
          return RunningWorkChange(
            RunningWorkEvent.failed,
            kind: RunningWorkKind.subagent,
            name: named(subagentTitle(strings, a, maxChars: 60)),
          );
        }
      } else if (a.isTerminal) {
        if (was == null || !was.isTerminal) {
          ended ??= RunningWorkChange(
            RunningWorkEvent.ended,
            kind: RunningWorkKind.subagent,
            name: named(subagentTitle(strings, a, maxChars: 60)),
          );
        }
      } else if (was == null && a.phase != SubagentActivityPhase.unknown) {
        started ??= RunningWorkChange(
          RunningWorkEvent.started,
          kind: RunningWorkKind.subagent,
          name: named(subagentTitle(strings, a, maxChars: 60)),
        );
      }
    }
    // Subagents known only by their number.
    if (before.subagents.isEmpty && after.subagents.isEmpty) {
      if (!before.subagentsRunning && after.subagentsRunning) {
        started ??= const RunningWorkChange(
          RunningWorkEvent.started,
          kind: RunningWorkKind.subagent,
        );
      } else if (before.subagentsRunning && !after.subagentsRunning) {
        ended ??= const RunningWorkChange(
          RunningWorkEvent.ended,
          kind: RunningWorkKind.subagent,
        );
      }
    }

    // Background processes.
    final ran = {for (final p in before.processes) p.id};
    final runs = {for (final p in after.processes) p.id};
    for (final p in before.processes) {
      if (!runs.contains(p.id)) {
        ended ??= RunningWorkChange(
          RunningWorkEvent.ended,
          kind: RunningWorkKind.process,
          name: named(p.command),
        );
      }
    }
    for (final p in after.processes) {
      if (!ran.contains(p.id)) {
        started ??= RunningWorkChange(
          RunningWorkEvent.started,
          kind: RunningWorkKind.process,
          name: named(p.command),
        );
      }
    }

    // Loops have no name of their own: their number says it.
    if (after.liveSchedules.length < before.liveSchedules.length) {
      ended ??= const RunningWorkChange(
        RunningWorkEvent.ended,
        kind: RunningWorkKind.loop,
      );
    } else if (after.liveSchedules.length > before.liveSchedules.length) {
      started ??= const RunningWorkChange(
        RunningWorkEvent.started,
        kind: RunningWorkKind.loop,
      );
    }

    // The goal.
    // A paused goal is still listed: pausing it is not its end.
    final goalBefore = before.liveGoal ?? before.pausedGoal;
    final goalAfter = after.liveGoal ?? after.pausedGoal;
    if (goalBefore != null && goalAfter == null) {
      ended ??= RunningWorkChange(
        RunningWorkEvent.ended,
        kind: RunningWorkKind.goal,
        name: named(goalBefore.title),
      );
    } else if (goalBefore == null && goalAfter != null) {
      started ??= RunningWorkChange(
        RunningWorkEvent.started,
        kind: RunningWorkKind.goal,
        name: named(goalAfter.title),
      );
    }
    return ended ?? started;
  }

  /// The change in one line.
  String line(Strings s) => switch ((kind, event)) {
    (RunningWorkKind.subagent, RunningWorkEvent.started) =>
      s.runSubagentStarted,
    (RunningWorkKind.subagent, RunningWorkEvent.ended) => s.runSubagentEnded,
    (RunningWorkKind.subagent, RunningWorkEvent.failed) => s.runSubagentFailed,
    (RunningWorkKind.process, RunningWorkEvent.started) => s.runProcessStarted,
    (RunningWorkKind.process, _) => s.runProcessEnded,
    (RunningWorkKind.loop, RunningWorkEvent.started) => s.runLoopStarted,
    (RunningWorkKind.loop, _) => s.runLoopEnded,
    (RunningWorkKind.goal, RunningWorkEvent.started) => s.runGoalStarted,
    (RunningWorkKind.goal, _) => s.runGoalEnded,
  };

  @override
  bool operator ==(Object other) =>
      other is RunningWorkChange &&
      other.event == event &&
      other.kind == kind &&
      other.name == name;

  @override
  int get hashCode => Object.hash(event, kind, name);
}
