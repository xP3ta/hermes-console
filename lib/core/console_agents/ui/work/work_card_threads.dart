// The threads of a chat on its card in Conversations (v34, screen «Una
// sola línea "N hilos"»): one line, never opened, with no agents' marks;
// the threads are seen inside the chat. A dashed circle and the time while
// one works, as on T3's list (real-04-lista; T3
// thread-list-v2-items.tsx:156-160 «circle.dashed»), a dot when one asks
// or failed, the count alone when all ended.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/tokens.dart' show HermesSpace, HermesType;
import '../../../theme/app_theme.dart';
import '../../console_agents_work_models.dart';
import 'work_clock.dart';
import 'work_list_view.dart';
import 'work_texts.dart';
import 'work_widgets.dart';

/// What the count of a card says after «N hilos», most urgent first.
enum WorkCardState {
  approval,
  needsYou,
  working,
  failed,
  unsaved,

  /// Stopped or undone: not finished, told apart from «terminados».
  stopped,
  done,
}

/// The threads of one chat as its card tells them.
final class WorkCardSummary {
  const WorkCardSummary({
    required this.works,
    required this.state,
    required this.working,
    required this.stopped,
    required this.agents,
  });

  /// The threads shown, newest first; older attempts a newer one replaced
  /// are left out ([workSuperseded]).
  final List<Work> works;
  final WorkCardState state;

  /// Threads with an agent at work (or about to start).
  final int working;

  /// Threads stopped or undone before they finished.
  final int stopped;

  /// The team agents of [works], once each, in the order they first show.
  final List<WorkAgent> agents;

  WorkTone get tone => switch (state) {
    WorkCardState.approval || WorkCardState.needsYou => WorkTone.attention,
    WorkCardState.working => WorkTone.live,
    WorkCardState.failed => WorkTone.error,
    WorkCardState.unsaved => WorkTone.ready,
    WorkCardState.stopped || WorkCardState.done => WorkTone.plain,
  };
}

/// The summary of a chat's [works]; null when it has none, so a card
/// without threads stays as it was.
WorkCardSummary? workCardSummary(List<Work> works) {
  final hidden = workSuperseded(works);
  final shown = [
    for (final work in works)
      if (!hidden.contains(work.id)) work,
  ];
  if (shown.isEmpty) return null;
  final groups = shown.map(workGroupOf).toList();
  final working = groups.where((g) => g == WorkGroup.running).length;
  final stopped = shown
      .where((w) => w.state == WorkState.stopped || w.state == WorkState.undone)
      .length;
  final state =
      shown.any((w) => w.needsYou && w.attention?.kind == WorkNeedKind.approval)
      ? WorkCardState.approval
      : groups.contains(WorkGroup.needsYou)
      ? WorkCardState.needsYou
      : working > 0
      ? WorkCardState.working
      : shown.any((w) => w.state == WorkState.failed)
      ? WorkCardState.failed
      : groups.contains(WorkGroup.review)
      ? WorkCardState.unsaved
      : stopped > 0
      ? WorkCardState.stopped
      : WorkCardState.done;
  final seen = <String>{};
  final agents = [
    for (final work in shown)
      for (final agent in work.team)
        if (seen.add(agent.agent)) agent,
  ];
  return WorkCardSummary(
    works: shown,
    state: state,
    working: working,
    stopped: stopped,
    agents: agents,
  );
}

/// The line of a card: «3 hilos · trabajando 3 min», «1 hilo · pide
/// aprobación», «1 hilo · falló», «2 hilos» (v34). While threads work, the
/// time is the longest one's at [now]; without [now], none.
String workCardCount(Strings s, WorkCardSummary summary, {DateTime? now}) {
  final count = s.hilThreadsCount(summary.works.length);
  final String? state = switch (summary.state) {
    WorkCardState.approval => s.wctApproval,
    WorkCardState.needsYou => s.wctNeedsYou,
    WorkCardState.working => _working(s, summary, now),
    WorkCardState.failed => s.wctFailed,
    WorkCardState.unsaved => s.wctUnsaved,
    WorkCardState.stopped => s.wctStopped(summary.stopped),
    // All ended: the count alone.
    WorkCardState.done => null,
  };
  return state == null ? count : '$count · ${state.trim()}';
}

String _working(Strings s, WorkCardSummary summary, DateTime? now) {
  final seconds = now == null ? null : workCardWorkingSeconds(summary, now);
  return seconds == null
      ? s.wctWorking
      : s.wctWorkingFor(WorkTexts(s).duration(seconds));
}

/// How long the longest of [summary]'s working threads has run at [now];
/// null when none tells.
int? workCardWorkingSeconds(WorkCardSummary summary, DateTime now) {
  int? longest;
  for (final work in summary.works) {
    if (workGroupOf(work) != WorkGroup.running) continue;
    final seconds = workCardSeconds(work, now: now);
    if (seconds == null) continue;
    longest = longest == null ? seconds : math.max(longest, seconds);
  }
  return longest;
}

/// How long [work] has run: from its first stage's start to its last
/// stage event (an end, else the latest start), or to [now] while an agent
/// may still run. Never its last change: archiving or renaming it later
/// does not make it longer. Null when no stage started.
int? workCardSeconds(Work work, {required DateTime now}) {
  double? start;
  double? last;
  for (final stage in work.stages) {
    for (final at in [stage.startedAt, stage.endedAt]) {
      if (at == null) continue;
      if (last == null || at > last) last = at;
    }
    final from = stage.startedAt;
    if (from != null && (start == null || from < start)) start = from;
  }
  if (start == null) return null;
  // Ended with one event only: nothing tells how long it ran.
  if (!work.state.live && last == start) return null;
  final until = work.state.live ? null : last;
  return WorkTexts.elapsed(start, end: until, now: now);
}

/// The threads line of a chat's card (v34): what its threads do, in one
/// line under the preview. It never opens: a tap on the card opens the
/// chat, where the threads are.
class WorkCardThreads extends StatelessWidget {
  const WorkCardThreads({required this.summary, this.muted = false, super.key});

  final WorkCardSummary summary;

  /// An archived chat's card: its threads in its muted ink.
  final bool muted;

  /// The circle and the dot, as the mockup's line (13 px).
  static const double markSize = 13;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    // An archived chat's threads: read-only text, quieter but legible.
    final ink = muted ? colors.textTertiary : colors.textSecondary;
    final tone = muted ? null : workToneColor(colors, summary.tone);
    final key = summary.works.first.origin.session ?? summary.works.first.id;
    final working = summary.state == WorkCardState.working;
    final Widget? mark = switch (summary.tone) {
      WorkTone.plain => null,
      WorkTone.live => _DashedCircle(color: tone ?? ink),
      _ => _Dot(color: tone ?? ink),
    };
    Widget line(DateTime? now) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (mark != null) ...[
          SizedBox.square(
            dimension: markSize,
            child: Center(child: mark),
          ),
          const SizedBox(width: HermesSpace.x1 + 2),
        ],
        Flexible(
          child: Text(
            workCardCount(s, summary, now: now),
            key: ValueKey('work-card-count-text-$key'),
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: HermesType.support.copyWith(color: ink),
          ),
        ),
      ],
    );
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: working
          // Only the line ticks while a thread works, not the card.
          ? WorkClock(builder: (context, now) => line(now))
          : line(null),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot({required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    key: const ValueKey('work-card-dot'),
    width: HermesSpace.x2,
    height: HermesSpace.x2,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

/// T3's «circle.dashed» (thread-list-v2-items.tsx:158): a ring of dashes
/// while a thread works.
class _DashedCircle extends StatelessWidget {
  const _DashedCircle({required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) => CustomPaint(
    key: const ValueKey('work-card-working'),
    size: const Size.square(WorkCardThreads.markSize),
    painter: _DashedCirclePainter(color),
  );
}

class _DashedCirclePainter extends CustomPainter {
  _DashedCirclePainter(this.color);
  final Color color;

  /// Dashes around the ring, each as long as the gap after it.
  static const int _dashes = 8;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = size.width * 2.2 / 24;
    final radius = size.width * 8 / 24;
    final rect = Rect.fromCircle(
      center: size.center(Offset.zero),
      radius: radius,
    );
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke;
    const sweep = math.pi / _dashes;
    for (var i = 0; i < _dashes; i++) {
      canvas.drawArc(rect, i * 2 * sweep, sweep, false, paint);
    }
  }

  @override
  bool shouldRepaint(_DashedCirclePainter old) => old.color != color;
}
