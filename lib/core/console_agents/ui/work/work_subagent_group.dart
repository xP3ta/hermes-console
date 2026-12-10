// The subagents of an agent's turn, in its own chat, grouped as T3 does
// (v34, screen «3 avatares +N y estado claro»; thread-subagent-group.tsx,
// SubagentRow.tsx, subagentDisplay.ts):
//
//   (◉)(◉)(◉)(+1)  4 subagentes                         1m 05s  ⌄
//                  1 trabajando · 1 esperando · 2 terminados
//   ┌───────────────────────────────────────────────────────────┐
//   │ ● Arreglar work_composer.dart · Trabajando        1m 05s ›│
//   │   <mark> Claude · Sonnet 5.5                               │
//   │   Editando work_composer.dart                              │
//   └───────────────────────────────────────────────────────────┘
//
// With one subagent there is no head, only its row
// (thread-subagent-group.tsx:155, 200). A row opens that subagent to be
// read only: no box to write to it, no steer (C4 of the 14054 audit).
library;

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/tokens.dart' show HermesSpace, HermesType;
import '../../../theme/app_theme.dart';
import '../../console_agents_work_models.dart';
import 'work_helpers_view.dart' show workHelperTitle;
import 'work_scope.dart';
import 'work_texts.dart';
import 'work_widgets.dart';

/// T3's sizes (NativeWind): the avatar `h-7 w-7` with a 15 icon and a −7
/// overlap (:84, :98, :165), the head `min-h-14 gap-3 py-2` (:161), the
/// box `rounded-xl p-1` (:201) and each row `px-3 py-3` (:254) with a dot
/// in a `h-5` box (SubagentRow.tsx:57).
abstract final class WorkSubagentGroupSizes {
  static const double avatar = 28;
  static const double avatarIcon = 15;
  static const double avatarOverlap = 7;
  static const int avatarsShown = 3;
  static const double headMinHeight = 56;
  static const double headGap = HermesSpace.x3;
  static const double boxRadius = 12;
  static const double boxPadding = HermesSpace.x1;
  static const double rowRadius = 8;
  static const EdgeInsets rowPadding = EdgeInsets.all(HermesSpace.x3);
  static const double dot = 8;
  static const double dotBox = 20;
  static const double chevron = 12;
  static const double headChevron = 11;
  static const double mark = 14;
}

/// How a subagent is going, in the group's words and colours.
enum WorkSubagentTone { working, waiting, done, failed, stopped, unknown }

WorkSubagentTone workSubagentTone(WorkSubagent sub, {bool waiting = false}) {
  if (sub.status.live) {
    return waiting ? WorkSubagentTone.waiting : WorkSubagentTone.working;
  }
  return switch (sub.status) {
    WorkSubagentStatus.completed => WorkSubagentTone.done,
    WorkSubagentStatus.interrupted => WorkSubagentTone.stopped,
    WorkSubagentStatus.unknown => WorkSubagentTone.unknown,
    _ => WorkSubagentTone.failed,
  };
}

Color workSubagentToneColor(HermesThemeColors colors, WorkSubagentTone t) =>
    switch (t) {
      WorkSubagentTone.working => colors.accentText,
      WorkSubagentTone.waiting => colors.warning,
      WorkSubagentTone.done => colors.success,
      WorkSubagentTone.failed => colors.error,
      _ => colors.textSecondary,
    };

String workSubagentToneLabel(Strings s, WorkSubagentTone t) => switch (t) {
  WorkSubagentTone.working => s.hilPWorking,
  WorkSubagentTone.waiting => s.hilStatusPermission,
  WorkSubagentTone.done => s.hilStatusDone,
  WorkSubagentTone.failed => s.hilStatusFailed,
  WorkSubagentTone.stopped => s.hilStatusStopped,
  WorkSubagentTone.unknown => s.hilHStateUnknown,
};

/// «1 trabajando · 1 esperando · 2 terminados» (subagentDisplay.ts:50-66),
/// each count in its colour; the order is T3's.
List<(String, WorkSubagentTone)> workSubagentSummary(
  Strings s,
  Iterable<WorkSubagentTone> tones,
) {
  final counts = <WorkSubagentTone, int>{};
  for (final tone in tones) {
    counts[tone] = (counts[tone] ?? 0) + 1;
  }
  String text(WorkSubagentTone tone, int n) => switch (tone) {
    WorkSubagentTone.working => s.hilHSumWorking(n),
    WorkSubagentTone.waiting => s.hilHSumWaiting(n),
    WorkSubagentTone.done => s.hilHSumDone(n),
    WorkSubagentTone.failed => s.hilHSumFailed(n),
    WorkSubagentTone.stopped => s.hilHSumStopped(n),
    WorkSubagentTone.unknown => '',
  };
  return [
    for (final tone in const [
      WorkSubagentTone.working,
      WorkSubagentTone.waiting,
      WorkSubagentTone.done,
      WorkSubagentTone.failed,
      WorkSubagentTone.stopped,
    ])
      if ((counts[tone] ?? 0) > 0) (text(tone, counts[tone]!), tone),
  ];
}

/// From the first start to the last end, or to [now] while one works
/// (subagent-card-presentation.ts). Null when no time is known.
int? workSubagentGroupSeconds(Iterable<WorkSubagent> subs, DateTime now) {
  double? start;
  double? end;
  var live = false;
  for (final sub in subs) {
    final at = sub.startedAt;
    if (at == null || at <= 0) continue;
    if (start == null || at < start) start = at;
    if (sub.status.live) {
      live = true;
    } else if (sub.durationSeconds case final d?) {
      final until = at + d;
      if (end == null || until > end) end = until;
    }
  }
  if (start == null) return null;
  return WorkTexts.elapsed(start, end: live ? null : end, now: now);
}

/// The group of [tree] (one turn's helpers of one agent). [onOpen] opens a
/// subagent to be read; [waiting] are the ones that wait for an answer.
class WorkSubagentGroup extends StatefulWidget {
  const WorkSubagentGroup({
    required this.scope,
    required this.agent,
    required this.tree,
    required this.waiting,
    required this.now,
    required this.onOpen,
    super.key,
  });

  final WorkScope scope;
  final WorkAgent agent;
  final List<({WorkSubagent sub, int level})> tree;
  final Set<String> waiting;
  final DateTime now;
  final void Function(BuildContext context, WorkSubagent sub) onOpen;

  @override
  State<WorkSubagentGroup> createState() => _WorkSubagentGroupState();
}

class _WorkSubagentGroupState extends State<WorkSubagentGroup> {
  /// Folded at first, as T3's (`expandedRows[anchor] ?? false`).
  bool _open = false;

  String _agentOf(WorkSubagent sub) =>
      sub.agent.isNotEmpty ? sub.agent : widget.agent.agent;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final subs = [for (final e in widget.tree) e.sub];
    final grouped = subs.length > 1;
    return Column(
      key: ValueKey('work-subagents-${widget.agent.session}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (grouped) _head(context, s, subs),
        if (!grouped || _open) _box(context),
      ],
    );
  }

  Widget _avatar(BuildContext context, WorkSubagent sub) {
    final colors = Theme.of(context).hermes;
    final feed = widget.scope.feed;
    final agent = _agentOf(sub);
    return Container(
      width: WorkSubagentGroupSizes.avatar,
      height: WorkSubagentGroupSizes.avatar,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: colors.surface,
        border: Border.all(color: colors.divider),
      ),
      child: AgentMark(
        agent: agent,
        mark: feed.agentOf(agent)?.mark ?? '',
        label: feed.agentLabel(agent),
        size: WorkSubagentGroupSizes.avatarIcon,
      ),
    );
  }

  Widget _head(BuildContext context, Strings s, List<WorkSubagent> subs) {
    final colors = Theme.of(context).hermes;
    final t = WorkTexts.of(context);
    final shown = subs.take(WorkSubagentGroupSizes.avatarsShown).toList();
    final more = subs.length - shown.length;
    final summary = workSubagentSummary(s, [
      for (final sub in subs)
        workSubagentTone(sub, waiting: widget.waiting.contains(sub.id)),
    ]);
    final seconds = workSubagentGroupSeconds(subs, widget.now);
    final muted = HermesType.support.copyWith(color: colors.textSecondary);
    final label = s.hilHSubagents(subs.length);
    final plain = summary.map((e) => e.$1).join(' · ');
    const step =
        WorkSubagentGroupSizes.avatar - WorkSubagentGroupSizes.avatarOverlap;
    final faces = shown.length + (more > 0 ? 1 : 0);
    return Semantics(
      button: true,
      expanded: _open,
      label: '$label, $plain',
      excludeSemantics: true,
      child: InkWell(
        key: ValueKey('work-subagents-head-${widget.agent.session}'),
        borderRadius: BorderRadius.circular(WorkSubagentGroupSizes.rowRadius),
        onTap: () => setState(() => _open = !_open),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: WorkSubagentGroupSizes.headMinHeight,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: HermesSpace.x2),
            child: Row(
              children: [
                SizedBox(
                  key: ValueKey('work-subagents-faces-${widget.agent.session}'),
                  width: step * (faces - 1) + WorkSubagentGroupSizes.avatar,
                  height: WorkSubagentGroupSizes.avatar,
                  child: Stack(
                    children: [
                      for (final (i, sub) in shown.indexed)
                        Positioned(
                          left: step * i,
                          child: _avatar(context, sub),
                        ),
                      if (more > 0)
                        Positioned(
                          left: step * shown.length,
                          child: Container(
                            key: ValueKey(
                              'work-subagents-more-${widget.agent.session}',
                            ),
                            width: WorkSubagentGroupSizes.avatar,
                            height: WorkSubagentGroupSizes.avatar,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: colors.surface,
                              border: Border.all(color: colors.divider),
                            ),
                            child: Text('+$more', style: muted),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: WorkSubagentGroupSizes.headGap),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: HermesType.body.copyWith(
                          color: colors.textPrimary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      Text.rich(
                        key: ValueKey(
                          'work-subagents-summary-${widget.agent.session}',
                        ),
                        TextSpan(
                          children: [
                            for (final (i, part) in summary.indexed) ...[
                              if (i > 0) TextSpan(text: ' · ', style: muted),
                              TextSpan(
                                text: part.$1,
                                style: muted.copyWith(
                                  color: workSubagentToneColor(colors, part.$2),
                                ),
                              ),
                            ],
                          ],
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                if (seconds != null) ...[
                  const SizedBox(width: HermesSpace.x2),
                  Text(
                    t.duration(seconds),
                    style: muted.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
                const SizedBox(width: HermesSpace.x2),
                Icon(
                  _open
                      ? HIcons.expand_less_rounded
                      : HIcons.expand_more_rounded,
                  size: WorkSubagentGroupSizes.headChevron + 5,
                  color: colors.textSecondary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _box(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Container(
      key: ValueKey('work-subagents-box-${widget.agent.session}'),
      margin: const EdgeInsets.only(bottom: HermesSpace.x1),
      padding: const EdgeInsets.all(WorkSubagentGroupSizes.boxPadding),
      decoration: BoxDecoration(
        color: colors.surface.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(WorkSubagentGroupSizes.boxRadius),
        border: Border.all(color: colors.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final entry in widget.tree)
            Padding(
              padding: EdgeInsetsDirectional.only(
                start: HermesSpace.x4 * entry.level,
              ),
              child: _row(context, entry.sub),
            ),
        ],
      ),
    );
  }

  Widget _row(BuildContext context, WorkSubagent sub) {
    final s = Strings.of(context);
    final t = WorkTexts.of(context);
    final colors = Theme.of(context).hermes;
    final feed = widget.scope.feed;
    final tone = workSubagentTone(
      sub,
      waiting: widget.waiting.contains(sub.id),
    );
    final toneColor = workSubagentToneColor(colors, tone);
    final state = workSubagentToneLabel(s, tone);
    final title = workHelperTitle(s, sub);
    final seconds = sub.status.live
        ? WorkTexts.elapsed(sub.startedAt, now: widget.now)
        : sub.durationSeconds?.round();
    final agent = _agentOf(sub);
    final meta = [feed.agentLabel(agent), ?sub.model].join(' · ');
    final detail = sub.status.live
        ? sub.lastTool
        : (sub.summary?.trim().isEmpty ?? true)
        ? null
        : sub.summary!.trim().replaceAll('\n', ' ');
    final small = HermesType.support.copyWith(color: colors.textSecondary);
    return Semantics(
      link: true,
      label: '$title. $state. $meta',
      excludeSemantics: true,
      child: Material(
        key: ValueKey('work-helper-${sub.id}'),
        type: MaterialType.transparency,
        child: InkWell(
          key: ValueKey('work-helper-open-${sub.id}'),
          borderRadius: BorderRadius.circular(WorkSubagentGroupSizes.rowRadius),
          onTap: () => widget.onOpen(context, sub),
          child: Padding(
            padding: WorkSubagentGroupSizes.rowPadding,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  height: WorkSubagentGroupSizes.dotBox,
                  child: Center(
                    child: Container(
                      key: ValueKey('work-helper-dot-${sub.id}'),
                      width: WorkSubagentGroupSizes.dot,
                      height: WorkSubagentGroupSizes.dot,
                      decoration: BoxDecoration(
                        color: toneColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: HermesSpace.x3),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: HermesType.body.copyWith(
                                      color: colors.textPrimary,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                                Text(' · ', style: small),
                                // The state gives way too on a narrow row
                                // (c150_scrubber_test: 26 dp over).
                                Flexible(
                                  child: Text(
                                    state,
                                    key: ValueKey(
                                      'work-helper-state-${sub.id}',
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: small.copyWith(
                                      color: toneColor,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (seconds != null) ...[
                            const SizedBox(width: HermesSpace.x2),
                            Text(
                              t.duration(seconds),
                              style: small.copyWith(
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                          const SizedBox(width: HermesSpace.x1),
                          Icon(
                            HIcons.chevron_right_rounded,
                            size: WorkSubagentGroupSizes.chevron + 4,
                            color: colors.textSecondary,
                          ),
                        ],
                      ),
                      const SizedBox(height: HermesSpace.x1),
                      Row(
                        children: [
                          AgentMark(
                            agent: agent,
                            mark: feed.agentOf(agent)?.mark ?? '',
                            label: feed.agentLabel(agent),
                            size: WorkSubagentGroupSizes.mark,
                          ),
                          const SizedBox(width: HermesSpace.x1),
                          Expanded(
                            child: Text(
                              meta,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: small,
                            ),
                          ),
                        ],
                      ),
                      if (detail != null && detail.isNotEmpty) ...[
                        const SizedBox(height: HermesSpace.x1),
                        Text(
                          detail,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: small.copyWith(
                            color: tone == WorkSubagentTone.failed
                                ? colors.error
                                : colors.textSecondary,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
