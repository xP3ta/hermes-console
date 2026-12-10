// The one work pill over the chat box: T3's capsule (v34,
// floating-working-control.tsx:217-298, 348), 32 dp tall as in 1.4.4
// (ronda 1), round, a 1 dp line and a soft shadow, with [agents] |
// [queue] and 16×1 lines between them.
// Each segment shows only when it has something to say; with nothing,
// there is no pill. What runs now is said in the chat, never here.
//
// Pure: it is told what to show. Which agents belong to the open chat's
// turn is decided by its caller.
library;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;

import '../../../l10n/app_localizations.dart';
import '../../design/hicons.dart';
import '../../theme/app_theme.dart';
import 'console_capsule.dart';
import 'work_provider_logos.dart';

/// The agents of the open chat's turn (T3's `ThreadTurnSubagents`).
@immutable
class ConsoleWorkPillAgents {
  const ConsoleWorkPillAgents({
    required this.providers,
    required this.live,
    required this.total,
    required this.settled,
    required this.turnActive,
    required this.latestTurn,
    this.hasWorkflow = false,
  });

  /// The providers whose agents these are, in order of appearance.
  final List<WorkProvider> providers;

  /// Agents still running.
  final int live;

  /// Every agent of the turn.
  final int total;

  /// Agents that ended (done, failed or stopped).
  final int settled;

  /// The turn that started them is still running.
  final bool turnActive;

  /// No later turn has run since theirs.
  final bool latestTurn;

  /// One of them is a workflow: always reachable.
  final bool hasWorkflow;

  /// What the agents segment says, by T3's `resolveSubagentPillSegment`:
  /// `live/total` while one runs; then «N done» until a later turn replaces
  /// them (a workflow stays); none alive nor ended, nothing. Null: no
  /// segment.
  ({bool live, int count, int total})? get segment {
    if (total == 0) return null;
    if (!turnActive && !latestTurn && live == 0 && !hasWorkflow) return null;
    if (live > 0) return (live: true, count: live, total: total);
    // Owner: none alive nor ended says nothing (never «0 terminados»).
    if (settled == 0) return null;
    return (live: false, count: settled, total: total);
  }
}

/// The pill. [working]: the chat's turn runs. [agents]: its turn's agents.
/// [queued]: messages waiting for the turn to end. [onTap] opens what it
/// shows.
class ConsoleWorkPill extends StatelessWidget {
  const ConsoleWorkPill({
    super.key,
    this.working = false,
    this.agents,
    this.queued = 0,
    this.onTap,
    this.onQueueTap,
    this.onTasksTap,
    this.processes = 0,
    this.tasksDone,
    this.tasksTotal,
    this.detail,
    this.failed = false,
  });

  /// Its height ([ConsoleCapsule.height]).
  static const double height = ConsoleCapsule.height;

  /// The line between two segments (T3's h-4, :219).
  static const double separatorHeight = ConsoleCapsule.separatorHeight;

  /// The touch zone around it: 48 dp tall, the capsule drawn in its middle.
  static const double touchHeight = 48;

  final bool working;
  final ConsoleWorkPillAgents? agents;
  final int queued;
  final VoidCallback? onTap;

  /// Opens the queue (its segment's own tap); the rest of the pill opens
  /// [onTap].
  final VoidCallback? onQueueTap;

  /// Opens the agent's task list (its segment's own tap): «1 de 7 tareas»
  /// shows which tasks and how they stand (the owner, Fold, 0:21).
  final VoidCallback? onTasksTap;

  /// What is alive in the background (processes, loops, a goal at work):
  /// «1 en segundo plano», counted as active (the owner, Fold 14060: a process
  /// ran and the pill said «5 terminados»).
  final int processes;

  /// The agent's plan: «0 de 3 tareas» while some task is not done.
  final int? tasksDone;
  final int? tasksTotal;

  /// What the capsule said (a failure, «Ejecutando N subagentes»…), for a
  /// screen reader; not drawn.
  final String? detail;

  /// A child failed (or was stopped) and it was not seen yet: a dot in
  /// the error colour, as the capsule's red mark.
  final bool failed;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final agents = this.agents;
    // «N terminados» only while nothing is alive: what runs in the
    // background is alive, and the pill says so instead.
    final segment = switch (agents?.segment) {
      (live: false, count: _, total: _) when processes > 0 => null,
      final segment => segment,
    };
    // The capsule keeps its height: large text grows only so far.
    final scaler = MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3);
    final style = ConsoleCapsule.text(colors.textPrimary);
    // v34 (T3): the capsule counts the agents, the open plan and the
    // queue, and says a state only when nothing else is counted. What runs
    // now is said in the chat («Ejecutando …»), never here; [working]
    // and [failed] draw nothing (their words stay for a reader). What is
    // alive in the background ([processes]) is counted (the owner, 14060).
    final segments = <Widget>[];
    final spoken = <String>[];
    Widget piece(String key, IconData icon, double gap, String label) =>
        Padding(
          key: ValueKey(key),
          padding: const EdgeInsets.symmetric(
            horizontal: ConsoleCapsule.segmentPadding,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: ConsoleCapsule.icon,
                color: colors.textSecondary,
              ),
              SizedBox(width: gap),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  textScaler: scaler,
                  style: style,
                ),
              ),
            ],
          ),
        );
    if (segment != null) {
      spoken.add(
        segment.live
            ? s.hilPilActive(segment.count, segment.total)
            : s.hilPilEnded(segment.count),
      );
      // 👥 2/4 (T3 :270-276, threadSubagents.ts:111-136).
      segments.add(
        piece(
          'work-pill-agents',
          HIcons.group_outlined,
          ConsoleCapsule.agentsGap,
          segment.live
              ? '${segment.count}/${segment.total}'
              : s.hilPilEnded(segment.count),
        ),
      );
    }
    // Alive in the background: counted as the live agents are, by its
    // count, with what it is.
    if (processes > 0) {
      final label = s.workPillBackground(processes);
      spoken.add(label);
      segments.add(
        piece(
          'work-pill-background',
          HIcons.terminal_rounded,
          ConsoleCapsule.agentsGap,
          label,
        ),
      );
    }
    // The open plan: the turn keeps no task line while the pill carries
    // it, so it stays here, a segment with T3's measures.
    final done = tasksDone ?? 0;
    final total = tasksTotal ?? 0;
    final tasksTap = onTasksTap;
    final tasksShown = total > 0 && done < total;
    if (tasksShown) {
      final label = s.workPillTasks(done, total);
      spoken.add(label);
      final tasksRow = piece(
        'work-pill-tasks',
        HIcons.checklist_rounded,
        ConsoleCapsule.agentsGap,
        label,
      );
      segments.add(
        tasksTap == null
            ? tasksRow
            : GestureDetector(
                key: const ValueKey('work-pill-tasks-tap'),
                behavior: HitTestBehavior.opaque,
                onTap: tasksTap,
                child: tasksRow,
              ),
      );
    }
    final status = detail?.trim() ?? '';
    // Nothing of its own to count (a child confirmed not active, a goal
    // that rests): the capsule's words are its state segment, as T3's
    // status (:453-469), which shows only when it has something to say.
    if (segments.isEmpty && status.isNotEmpty) {
      segments.add(
        piece(
          'work-pill-detail',
          HIcons.info_outline_rounded,
          ConsoleCapsule.agentsGap,
          status,
        ),
      );
    }
    if (queued > 0) {
      final label = s.queuePillCount(queued);
      spoken.add(label);
      // ≡ 1 en cola (T3 :280-298).
      final queueRow = piece(
        'work-pill-queue',
        HIcons.format_list_bulleted_rounded,
        ConsoleCapsule.queueGap,
        label,
      );
      final queueTap = onQueueTap;
      segments.add(
        queueTap == null
            ? queueRow
            : GestureDetector(
                key: const ValueKey('work-pill-queue-tap'),
                behavior: HitTestBehavior.opaque,
                onTap: queueTap,
                child: queueRow,
              ),
      );
    }
    if (segments.isEmpty) return const SizedBox.shrink();
    // What the capsule said (a failure, a process), for a screen reader,
    // less what the pill already said. Its «1 proceso» is what the pill
    // says as «1 en segundo plano»: the same process is not said twice.
    final words = [...?detail?.split(', ')];
    final saidProcesses = processes > 0
        ? s.activityProcessCount(processes)
        : null;
    for (final part in words) {
      final word = part.trim();
      if (word.isEmpty) continue;
      if (word == saidProcesses) continue;
      if (spoken.any((s) => word == s || word.startsWith('$s '))) continue;
      spoken.add(word);
    }
    final queueTap = onQueueTap;
    final pill = Semantics(
      // What it says changes as the work goes: read when it does.
      liveRegion: true,
      button: onTap != null,
      label: spoken.join('. '),
      // Its own tap, as the children's are hidden.
      onTap: onTap,
      customSemanticsActions:
          (queueTap == null || queued == 0) && (tasksTap == null || !tasksShown)
          ? null
          : {
              if (tasksTap != null && tasksShown)
                CustomSemanticsAction(label: s.workPillTasks(done, total)):
                    tasksTap,
              if (queueTap != null && queued > 0)
                CustomSemanticsAction(label: s.queuePillCount(queued)):
                    queueTap,
            },
      excludeSemantics: true,
      // A 48 dp touch zone around the capsule: a touch just over or
      // under it lands where it points (the queue segment, else the pill).
      child: Builder(
        builder: (zone) => GestureDetector(
          key: const ValueKey('work-pill-tap'),
          behavior: onTap == null && queueTap == null && tasksTap == null
              ? HitTestBehavior.deferToChild
              : HitTestBehavior.opaque,
          onTapUp: (details) {
            final queue = _rectOf(zone, const ValueKey('work-pill-queue-tap'));
            final tasks = _rectOf(zone, const ValueKey('work-pill-tasks-tap'));
            final x = details.globalPosition.dx;
            if (queueTap != null &&
                queue != null &&
                x >= queue.left &&
                x <= queue.right) {
              queueTap();
            } else if (tasksTap != null &&
                tasks != null &&
                x >= tasks.left &&
                x <= tasks.right) {
              tasksTap();
            } else {
              onTap?.call();
            }
          },
          child: SizedBox(
            height: touchHeight,
            child: Center(
              widthFactor: 1,
              child: GestureDetector(
                // Inside the capsule its own taps win (the queue's and the
                // tasks' segments' taps are deeper still).
                behavior: onTap == null
                    ? HitTestBehavior.deferToChild
                    : HitTestBehavior.opaque,
                onTap: onTap,
                child: Container(
                  key: const ValueKey('work-pill'),
                  height: height,
                  clipBehavior: Clip.antiAlias,
                  decoration: ConsoleCapsule.decoration(context),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final (i, piece) in segments.indexed) ...[
                        if (i > 0) const ConsoleCapsuleSeparator(),
                        // A narrow box or large text shortens a segment,
                        // never breaks the capsule.
                        Flexible(child: piece),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    // The way to the end, 16 dp beside it (T3 :336-362).
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(child: pill),
        const ConsoleCapsuleArrow(),
      ],
    );
  }
}

/// The global rect of the descendant of [context] keyed [key], if drawn.
Rect? _rectOf(BuildContext context, Key key) {
  Rect? found;
  void visit(Element element) {
    if (found != null) return;
    if (element.widget.key == key) {
      final box = element.renderObject;
      if (box is RenderBox && box.hasSize) {
        found = box.localToGlobal(Offset.zero) & box.size;
      }
      return;
    }
    element.visitChildren(visit);
  }

  context.visitChildElements(visit);
  return found;
}
