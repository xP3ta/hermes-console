// «Historial», a panel of the chat (v30), opened from ⋯: the threads born
// from this chat and their helpers, by day, newest first.
//
//   ═══
//   ◷ Historial                                         este chat   ⌄
//   ( Buscar en el historial… )
//   (Todo) (Claude Code) (Codex)
//   Hoy
//   [mark] <thread's title>                                   10:02
//          ● Hilo · Terminado · 2 min · +32 −2
//          │─ [mark] <helper> · Terminado                         ›
//   Ayer
//   …
//
// Only what the phone already has (`WorkFeed.worksOfChat`): the title, the
// agents, the state, the time from its stages, its +/− and its helpers.
// Commits, pull requests, branches by date and past approvals need the
// server and are not shown. A tap on a row closes the panel and opens it
// (the caller opens it read-only, with «Seguir aquí»).
library;

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/tokens.dart' show HermesSpace, HermesType;
import '../../../models/connection.dart' show SavedConnection;
import '../../../theme/app_theme.dart';
import '../../../theme/work_band_tokens.dart';
import '../../../widgets/hermes_premium_ui.dart' show HermesSearchField;
import '../../../widgets/hermes_ui.dart' show HermesPanel;
import '../../../widgets/pill_morph.dart' show PillMorphSurface;
import '../../console_agents_hub.dart' show ConsoleAgentsHub;
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import 'work_chrome.dart' show WorkChip, WorkChips;
import 'work_pill.dart';
import 'work_screen.dart' show WorkScreen;
import 'work_texts.dart';
import 'work_widgets.dart' show AgentMark;

/// «Historial» of chat [chatSession] over [feed], growing from the pill at
/// [anchorKey] into its place, as wide as [boundsKey]. A tap on a thread
/// calls [onOpen] with it; on an agent or a helper with a session, with
/// that session too. The panel closes first. When the chat has no threads
/// of its own (no [chatSession], or none born from it), [current] (the
/// thread open) is shown, with its agents and helpers.
Future<void> showWorkHistoryPanel(
  BuildContext context, {
  required WorkFeed feed,
  required String? chatSession,
  required void Function(Work work, {String? session}) onOpen,
  Work? current,
  GlobalKey? anchorKey,
  GlobalKey? boundsKey,
}) => showWorkPillSheet<void>(
  context,
  anchorKey: anchorKey,
  boundsKey: boundsKey,
  sheetKey: const ValueKey('work-history-panel'),
  child: _WorkHistoryPanel(
    feed: feed,
    chatSession: chatSession,
    current: current,
    onOpen: onOpen,
  ),
);

/// «Historial» from the ⋯ of a chat of Hermes (v30, audit G10): the threads
/// born from [chatSession], over a feed of [connection] held while the
/// panel is open. A thread opens read-only (with «Seguir aquí»), on that
/// agent's chat when one was tapped.
Future<void> showChatWorkHistory(
  BuildContext context, {
  required SavedConnection connection,
  required ConsoleAgentsHub hub,
  required String? chatSession,
}) async {
  final feed = WorkFeed.acquire(connection, hub: hub);
  try {
    await showWorkHistoryPanel(
      context,
      feed: feed,
      chatSession: chatSession,
      onOpen: (opened, {session}) {
        if (!context.mounted) return;
        unawaited(
          Navigator.of(context).push<void>(
            MaterialPageRoute<void>(
              builder: (_) => WorkScreen(
                connection: connection,
                workId: opened.id,
                hub: hub,
                reading: true,
                openSession: session,
              ),
            ),
          ),
        );
      },
    );
  } finally {
    feed.release();
  }
}

typedef _OnOpen = void Function(Work work, {String? session});

/// When [at] (epoch seconds) happened, on this phone's clock.
DateTime _local(double at) =>
    DateTime.fromMillisecondsSinceEpoch((at * 1000).round());

String _dayKey(DateTime at) =>
    '${at.year.toString().padLeft(4, '0')}-'
    '${at.month.toString().padLeft(2, '0')}-'
    '${at.day.toString().padLeft(2, '0')}';

/// The words of a thread's [state]; empty when it has none.
String _stateText(Strings s, WorkState state) => switch (state) {
  WorkState.proposed => s.hilStatusProposal,
  WorkState.queued => s.hilStatusQueued,
  WorkState.running => s.hilStatusCoding,
  WorkState.reviewing => s.hilStatusReviewing,
  WorkState.done => s.hilStatusDone,
  WorkState.failed => s.hilStatusFailed,
  WorkState.stopped => s.hilStatusStopped,
  WorkState.undone => s.hilStatusUndone,
  WorkState.unknown => '',
};

/// The words of a helper's [status]; empty when it has none.
String _subText(Strings s, WorkSubagentStatus status) => switch (status) {
  WorkSubagentStatus.queued => s.hilStatusQueued,
  WorkSubagentStatus.running => s.hilPWorking,
  WorkSubagentStatus.completed => s.hilStatusDone,
  WorkSubagentStatus.interrupted => s.hilStatusStopped,
  WorkSubagentStatus.failed ||
  WorkSubagentStatus.error ||
  WorkSubagentStatus.timeout => s.hilStatusFailed,
  WorkSubagentStatus.unknown => '',
};

Color _stateTone(HermesThemeColors colors, WorkState state) => switch (state) {
  WorkState.queued ||
  WorkState.running ||
  WorkState.reviewing => colors.success,
  WorkState.failed => colors.error,
  _ => colors.textSecondary,
};

/// Whole seconds the thread's stages took, from the first start to the
/// last end (or now, while it is live).
int? _seconds(Work work, DateTime now) {
  double? start;
  double? end;
  for (final stage in work.stages) {
    final from = stage.startedAt;
    if (from != null && (start == null || from < start)) start = from;
    final to = stage.endedAt;
    if (to != null && (end == null || to > end)) end = to;
  }
  return WorkTexts.elapsed(start, end: work.state.live ? null : end, now: now);
}

class _WorkHistoryPanel extends StatefulWidget {
  const _WorkHistoryPanel({
    required this.feed,
    required this.chatSession,
    required this.current,
    required this.onOpen,
  });

  final WorkFeed feed;
  final String? chatSession;
  final Work? current;
  final _OnOpen onOpen;

  @override
  State<_WorkHistoryPanel> createState() => _WorkHistoryPanelState();
}

class _WorkHistoryPanelState extends State<_WorkHistoryPanel> {
  /// The agent chip chosen; empty for «Todo».
  String _agent = '';
  String _query = '';
  double _drag = 0;

  WorkFeed get _feed => widget.feed;

  /// Every agent id of [work]: its team and its helpers'.
  Iterable<String> _agentsOf(Work work) sync* {
    for (final a in work.team) {
      yield a.agent;
    }
    for (final sub in work.subagents) {
      if (sub.agent.isNotEmpty) yield sub.agent;
    }
  }

  String _subName(WorkSubagent sub) => sub.name.isNotEmpty
      ? sub.name
      : sub.goal.isNotEmpty
      ? sub.goal
      : _feed.agentLabel(sub.agent);

  bool _matches(Work work, WorkTexts t) {
    if (_agent.isNotEmpty && !_agentsOf(work).contains(_agent)) return false;
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return true;
    bool has(String text) => text.toLowerCase().contains(q);
    if (has(work.title)) return true;
    for (final a in work.team) {
      if (has(t.agentName(a, _feed.agentLabel))) return true;
      if (has(_feed.agentLabel(a.agent))) return true;
    }
    for (final sub in work.subagents) {
      if (has(sub.name) || has(sub.goal)) return true;
      if (sub.agent.isNotEmpty && has(_feed.agentLabel(sub.agent))) {
        return true;
      }
    }
    return false;
  }

  /// The chat's threads, newest first; with none, the one open (as the
  /// feed has it now), so a thread born from no chat still has its own.
  List<Work> _works() {
    final works = [
      for (final w in _feed.worksOfChat(widget.chatSession))
        if (w.state != WorkState.proposed) w,
    ]..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    if (works.isNotEmpty) return works;
    final current = widget.current;
    if (current == null) return const [];
    return [_feed.work(current.id) ?? current];
  }

  void _open(Work work, {String? session}) {
    final open = widget.onOpen;
    Navigator.of(context).maybePop();
    open(work, session: session);
  }

  String _dayLabel(BuildContext context, DateTime day, DateTime now) {
    final s = Strings.of(context);
    final today = DateTime(now.year, now.month, now.day);
    final date = DateTime(day.year, day.month, day.day);
    if (date == today) return s.hilHistToday;
    if (date == DateTime(today.year, today.month, today.day - 1)) {
      return s.hilHistYesterday;
    }
    return MaterialLocalizations.of(context).formatMediumDate(date);
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    return ListenableBuilder(
      listenable: _feed,
      builder: (context, _) {
        final t = WorkTexts.of(context);
        final now = clock.now();
        final works = _works();
        final agents = <String>{for (final w in works) ..._agentsOf(w)};
        final shown = [
          for (final w in works)
            if (_matches(w, t)) w,
        ];
        final days = <String, List<Work>>{};
        for (final w in shown) {
          days.putIfAbsent(_dayKey(_local(w.createdAt)), () => []).add(w);
        }
        final muted = HermesType.support.copyWith(color: colors.textSecondary);
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Head(
              onDrag: (dy) => _drag = (_drag + dy).clamp(0, double.infinity),
              onDragEnd: (velocity) {
                final close = _drag > HermesSpace.tap || velocity > 700;
                _drag = 0;
                if (close) Navigator.of(context).maybePop();
              },
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x3),
              child: HermesSearchField(
                key: const ValueKey('work-history-search'),
                hintText: s.hilHistSearch,
                clearTooltip: s.commonClose,
                onChanged: (q) => setState(() => _query = q),
              ),
            ),
            if (agents.length > 1)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  HermesSpace.x3,
                  HermesSpace.x2,
                  HermesSpace.x3,
                  0,
                ),
                child: WorkChips<String>(
                  chips: [
                    WorkChip(
                      value: '',
                      label: s.hilHistAll,
                      key: const ValueKey('work-history-chip-'),
                    ),
                    for (final a in agents)
                      WorkChip(
                        value: a,
                        label: _feed.agentLabel(a),
                        key: ValueKey('work-history-chip-$a'),
                      ),
                  ],
                  selected: _agent,
                  onSelected: (a) => setState(() => _agent = a),
                ),
              ),
            Flexible(
              child: ListView(
                key: const ValueKey('work-history-list'),
                shrinkWrap: true,
                padding: HermesWorkBand.sheetListMargin,
                children: [
                  if (shown.isEmpty)
                    Padding(
                      key: const ValueKey('work-history-empty'),
                      padding: const EdgeInsets.all(HermesSpace.x4),
                      child: Text(
                        works.isEmpty ? s.hilHistEmpty : s.hilHistNoMatch,
                        style: muted,
                      ),
                    ),
                  for (final MapEntry(key: day, value: list)
                      in days.entries) ...[
                    _DayHead(
                      key: ValueKey('work-history-day-$day'),
                      label: _dayLabel(
                        context,
                        _local(list.first.createdAt),
                        now,
                      ),
                    ),
                    for (final w in list)
                      _WorkCard(
                        work: w,
                        now: now,
                        feed: _feed,
                        subName: _subName,
                        onOpen: _open,
                      ),
                  ],
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// The grip, «Historial» and «este chat», and the arrow that folds it.
class _Head extends StatelessWidget {
  const _Head({required this.onDrag, required this.onDragEnd});

  final ValueChanged<double> onDrag;
  final ValueChanged<double> onDragEnd;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    return GestureDetector(
      key: const ValueKey('work-history-head'),
      behavior: HitTestBehavior.opaque,
      onVerticalDragUpdate: (d) => onDrag(d.delta.dy),
      onVerticalDragEnd: (d) => onDragEnd(d.primaryVelocity ?? 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // The grip of the chat's pill sheets (v30).
          Padding(
            padding: const EdgeInsets.only(top: HermesSpace.x2),
            child: ExcludeSemantics(
              child: Container(
                key: const ValueKey('work-history-handle'),
                width: PillMorphSurface.handleSize.width,
                height: PillMorphSurface.handleSize.height,
                decoration: BoxDecoration(
                  color: colors.textSecondary.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(
                    PillMorphSurface.handleSize.height / 2,
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: HermesWorkBand.sheetHeadPadding,
            child: Row(
              children: [
                Icon(
                  HIcons.history_rounded,
                  size: HermesWorkBand.pillIcon + 2,
                  color: colors.textPrimary,
                ),
                const SizedBox(width: HermesSpace.x2),
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      s.hilHistory,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: HermesType.title.copyWith(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                Text(
                  s.hilHistThisChat,
                  style: HermesType.support.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
                IconButton(
                  key: const ValueKey('work-history-close'),
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  onPressed: () => Navigator.of(context).maybePop(),
                  icon: Icon(
                    HIcons.expand_more_rounded,
                    size: HermesWorkBand.pillIcon + 2,
                    color: colors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// «Hoy», «Ayer» or the date, over that day's threads.
class _DayHead extends StatelessWidget {
  const _DayHead({required this.label, super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        HermesSpace.x2,
        HermesSpace.x3,
        HermesSpace.x2,
        HermesSpace.x1,
      ),
      child: Semantics(
        header: true,
        child: Text(
          label,
          style: HermesType.caption.copyWith(
            color: colors.textSecondary,
            fontWeight: FontWeight.w600,
            letterSpacing: HermesType.sectionTracking,
          ),
        ),
      ),
    );
  }
}

/// One thread as a card: its row, then its agents (when it has more than
/// one) and its helpers, each to be opened on its own session.
class _WorkCard extends StatelessWidget {
  const _WorkCard({
    required this.work,
    required this.now,
    required this.feed,
    required this.subName,
    required this.onOpen,
  });

  final Work work;
  final DateTime now;
  final WorkFeed feed;
  final String Function(WorkSubagent sub) subName;
  final _OnOpen onOpen;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final t = WorkTexts.of(context);
    final colors = Theme.of(context).hermes;
    final team = work.team;
    final lead = team.firstOrNull;
    final seconds = _seconds(work, now);
    final changes = work.changes;
    final line = [
      s.hilHistThread,
      _stateText(s, work.state),
      if (seconds != null) t.duration(seconds),
      if (changes != null && (changes.additions > 0 || changes.deletions > 0))
        '+${changes.additions} −${changes.deletions}',
    ].where((p) => p.isNotEmpty).join(' · ');
    final muted = HermesType.support.copyWith(color: colors.textSecondary);
    final time = MaterialLocalizations.of(
      context,
    ).formatTimeOfDay(TimeOfDay.fromDateTime(_local(work.createdAt)));
    return HermesPanel(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: ValueKey('work-history-row-${work.id}'),
            onTap: () => onOpen(work),
            child: Padding(
              padding: HermesWorkBand.rowPadding,
              child: Row(
                children: [
                  if (lead != null) ...[
                    AgentMark(
                      agent: lead.agent,
                      mark: lead.mark,
                      label: t.agentName(lead, feed.agentLabel),
                      size: HermesWorkBand.helperTile - HermesSpace.x3,
                    ),
                    const SizedBox(width: HermesSpace.x3),
                  ],
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          work.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: HermesType.body.copyWith(
                            color: work.state == WorkState.failed
                                ? colors.error
                                : colors.textPrimary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: HermesWorkBand.lineGap),
                        Row(
                          children: [
                            Container(
                              width: HermesWorkBand.pillDot,
                              height: HermesWorkBand.pillDot,
                              decoration: BoxDecoration(
                                color: _stateTone(colors, work.state),
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: HermesWorkBand.logoGap),
                            Expanded(
                              child: Text(
                                line,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: muted,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: HermesSpace.x2),
                  Text(
                    time,
                    style: muted.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(width: HermesSpace.x2),
                ],
              ),
            ),
          ),
          if (team.length > 1)
            for (final a in team)
              _SubRow(
                key: ValueKey('work-history-agent-${a.session ?? a.agent}'),
                agent: a.agent,
                mark: a.mark,
                name: t.agentName(a, feed.agentLabel),
                state: '',
                onTap: a.session == null
                    ? null
                    : () => onOpen(work, session: a.session),
              ),
          for (final sub in work.subagents)
            _SubRow(
              key: ValueKey('work-history-sub-${sub.id}'),
              agent: sub.agent,
              mark: '',
              name: subName(sub),
              state: _subText(s, sub.status),
              onTap: sub.childSession == null
                  ? null
                  : () => onOpen(work, session: sub.childSession),
            ),
        ],
      ),
    );
  }
}

/// An agent or a helper of a thread, under its row; it opens on its own
/// session when it has one.
class _SubRow extends StatelessWidget {
  const _SubRow({
    required this.agent,
    required this.mark,
    required this.name,
    required this.state,
    required this.onTap,
    super.key,
  });

  final String agent;
  final String mark;
  final String name;
  final String state;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final muted = HermesType.support.copyWith(color: colors.textSecondary);
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: HermesSpace.tap),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(
            start: HermesWorkBand.treeInset,
            end: HermesSpace.x2,
          ),
          child: Row(
            children: [
              if (agent.isNotEmpty) ...[
                AgentMark(
                  agent: agent,
                  mark: mark,
                  label: name,
                  size: HermesWorkBand.logo,
                ),
                const SizedBox(width: HermesWorkBand.logoGap),
              ],
              Expanded(
                child: Text(
                  [name, if (state.isNotEmpty) state].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: muted,
                ),
              ),
              if (onTap != null)
                Icon(
                  HIcons.chevron_right_rounded,
                  size: HermesWorkBand.pillIcon,
                  color: colors.textSecondary,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
