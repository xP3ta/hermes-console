// «Agentes» as the owner approved it (mock v6, 29 nov) and keeps it (his
// Fold capture of 1 dic, REFERENCIA-capsula-jose.jpg: «quedan guapas»),
// opened from the one pill above the input. As T3 opens its sheet (v34,
// ThreadDetailScreen.tsx:1711, route-options.ts:115-124) the keyboard goes
// first and it rises at half the screen's height in the pill's place, as
// wide as the input; it no longer grows from the pill ([showWorkHalfSheet]).
// It closes with its arrow, a tap anywhere outside or a drag down on its
// header.
//
//   ● Trabajando  2 activos · 9 terminados                       ⌄
//   <its task>                                       2:22 ›   (◯)
//   <mark> Claude Code · Opus 5.5 · high · Trabajando
//   <what it does now, in words>
//   Terminados · 2                                 Quitar todos
//
// One card per agent, never its helpers (owner, 1 dic: they go in the
// agent's own chat, grouped as T3 does). Stopped and ended agents fold
// into «Terminados» at the end, and a tap opens one again; sliding one
// away, or «Quitar todos», only hides it on this phone (nothing is archived
// or deleted on the server), and an active agent is never hidden. A thread
// that starts while it is open is followed too.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/tokens.dart' show HermesSpace, HermesType;
import '../../../models/connection.dart';
import '../../../theme/app_theme.dart';
import '../../../theme/work_band_tokens.dart';
import '../../../widgets/hermes_stop_circle.dart';
import '../../../widgets/hermes_ui.dart' show HermesPanel;
import '../../../widgets/pill_morph.dart' show PillMorphSurface;
import '../../console_agents_hub.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import 'work_agent_chat.dart';
import 'work_agent_rows.dart';
import 'work_clock.dart';
import 'work_half_sheet.dart';
import 'work_helpers_view.dart' show stopWorkBranch, stopWorkHelper;
import 'work_navigation.dart';
import 'work_pill.dart';
import 'work_screen.dart' show WorkScreen;
import 'work_texts.dart';
import 'work_thread_controller.dart';
import 'work_widgets.dart';
import '../../../widgets/chat/chat_live_work.dart';

/// «Agentes» for [workIds], at half height in the place of the pill at
/// [anchorKey], as wide as [boundsKey] (the input). [controllers] are the
/// screen's own, used instead of opening the same sessions again.
Future<void> showWorkAgentsSheet(
  BuildContext context, {
  required SavedConnection connection,
  required List<String> workIds,
  ConsoleAgentsHub? hub,
  GlobalKey? anchorKey,
  GlobalKey? boundsKey,
  Map<String, WorkThreadController> controllers = const {},
  ChatLiveWorkSection? extra,
  ChatLiveWork? liveWork,
  bool reading = false,
}) => showWorkHalfSheet<void>(
  context,
  anchorKey: anchorKey,
  boundsKey: boundsKey,
  sheetKey: const ValueKey('work-agents-sheet'),
  child: _WorkAgentsSheet(
    connection: connection,
    workIds: workIds,
    hub: hub,
    borrowed: controllers,
    extra: extra,
    liveWork: liveWork,
    reading: reading,
  ),
);

/// The ids hidden from «Agentes» on this phone, by connection. Only the
/// list forgets them: nothing is archived or deleted on the server.
abstract final class WorkAgentsHidden {
  static String _key(String connection) => 'work_agents_hidden_v1:$connection';

  /// Told when what is hidden changes, so the pill counts again.
  static final ValueNotifier<int> changes = ValueNotifier(0);

  static final Map<String, Set<String>> _known = {};

  /// What is known to be hidden on [connection] now; [load] reads it.
  static Set<String> of(String connection) => _known[connection] ?? const {};

  /// Bumped by each [save]: a [load] that started before one does not
  /// bring back what was there before it.
  static final Map<String, int> _saves = {};

  static Future<Set<String>> load(String connection) async {
    final before = _saves[connection] ?? 0;
    final prefs = await SharedPreferences.getInstance();
    if ((_saves[connection] ?? 0) != before) return of(connection);
    final ids = {...?prefs.getStringList(_key(connection))};
    _remember(connection, ids);
    return ids;
  }

  static Future<void> save(String connection, Set<String> ids) async {
    _saves[connection] = (_saves[connection] ?? 0) + 1;
    _remember(connection, ids);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_key(connection), ids.toList()..sort());
  }

  static void _remember(String connection, Set<String> ids) {
    final before = _known[connection] ?? const <String>{};
    _known[connection] = ids;
    if (before.length != ids.length || !before.containsAll(ids)) {
      changes.value++;
    }
  }
}

/// An agent of the team with the helpers that hang from it.
typedef _Group = ({WorkAgentEntry agent, List<WorkAgentEntry> helpers});

/// Done, stopped or failed: what «Terminados» holds.
bool workAgentEnded(WorkAgentPhase phase) =>
    phase == WorkAgentPhase.done ||
    phase == WorkAgentPhase.stopped ||
    phase == WorkAgentPhase.failed;

/// What the pill says and what «Agentes» heads with: one count for both.
typedef WorkAgentCount = ({int active, int total, int working, int ended});

/// The one count of the pill and of «Agentes» (14053), over [entries] in
/// [workAgentEntries]' order: the team's agents only. A helper hangs from
/// its agent and adds nothing: its agent is active while it or one of its
/// helpers is, at work while one of them works. An ended agent removed from
/// «Terminados» ([hidden]) counts for nothing.
WorkAgentCount workAgentCount(
  Iterable<WorkAgentEntry> entries, {
  Set<String> hidden = const {},
}) {
  var active = 0;
  var working = 0;
  var ended = 0;
  var total = 0;
  WorkAgentEntry? head;
  var live = false;
  var works = false;
  void close() {
    final agent = head;
    if (agent == null) return;
    if (live) {
      active++;
      total++;
      if (works) working++;
    } else if (!hidden.contains(workAgentHideKey(agent))) {
      total++;
      if (workAgentEnded(agent.phase)) ended++;
    }
  }

  for (final entry in entries) {
    final atWork = entry.phase == WorkAgentPhase.working;
    if (entry.helper == null || head == null) {
      close();
      head = entry;
      live = entry.live;
      works = atWork;
    } else {
      live = live || entry.live;
      works = works || atWork;
    }
  }
  close();
  return (active: active, total: total, working: working, ended: ended);
}

/// [count] with what the chat has alive in the background ([background]:
/// processes, loops, a goal at work) counted as active and at work (the owner,
/// Fold 14060: «Esperando a los agentes · 0 activos» while a process ran).
WorkAgentCount workAgentCountWithBackground(
  WorkAgentCount count, {
  required int background,
}) => background <= 0
    ? count
    : (
        active: count.active + background,
        total: count.total + background,
        working: count.working + background,
        ended: count.ended,
      );

/// How an ended agent removed from «Terminados» is remembered.
String workAgentHideKey(WorkAgentEntry entry) => '${entry.work.id}:${entry.id}';

class _WorkAgentsSheet extends StatefulWidget {
  const _WorkAgentsSheet({
    this.extra,
    this.liveWork,
    required this.connection,
    required this.workIds,
    this.hub,
    this.borrowed = const {},
    this.reading = false,
  });

  /// The chat's own live work (Hermes' subagents and background
  /// processes, owner 29 nov: «una sola píldora»), shown after the threads.
  final ChatLiveWorkSection? extra;

  /// The chat's live work, whose background part the head counts.
  final ChatLiveWork? liveWork;

  final SavedConnection connection;
  final List<String> workIds;
  final ConsoleAgentsHub? hub;

  /// The screen's own controllers, by thread: used, never released here.
  final Map<String, WorkThreadController> borrowed;

  /// Reopened from the history: no stop, and an agent entered from here
  /// is read-only too.
  final bool reading;

  @override
  State<_WorkAgentsSheet> createState() => _WorkAgentsSheetState();
}

class _WorkAgentsSheetState extends State<_WorkAgentsSheet> {
  late final WorkFeed _feed = WorkFeed.acquire(
    widget.connection,
    hub: widget.hub,
  );

  /// The controllers this sheet leased, by thread. A thread that was still
  /// a proposal when it opened gets one as soon as it starts (the feed
  /// says so): its stop and its helpers' steps work like the rest.
  final Map<String, WorkThreadController> _leased = {};

  WorkThreadController? _controllerOf(String id) =>
      widget.borrowed[id] ?? _leased[id];

  Iterable<WorkThreadController> get _controllers => [
    for (final id in widget.workIds) ?_controllerOf(id),
  ];

  /// Hidden on this phone (ended agents only).
  // What is already known hidden (a removal before the read ends keeps
  // it).
  late Set<String> _hidden = WorkAgentsHidden.of(widget.connection.id);

  bool _endedOpen = false;
  double _drag = 0;

  @override
  void initState() {
    super.initState();
    _lease();
    _feed.addListener(_lease);
    unawaited(_loadHidden());
  }

  /// Leases a controller for every thread of the sheet that has started.
  void _lease() {
    var added = false;
    for (final id in widget.workIds) {
      if (widget.borrowed.containsKey(id) || _leased.containsKey(id)) continue;
      final work = _feed.work(id);
      if (work == null || work.state == WorkState.proposed) continue;
      _leased[id] = WorkThreadLeases.acquire(_feed, id);
      added = true;
    }
    if (added && mounted) setState(() {});
  }

  Future<void> _loadHidden() async {
    final hidden = await WorkAgentsHidden.load(widget.connection.id);
    if (mounted) setState(() => _hidden = hidden);
  }

  @override
  void dispose() {
    _feed.removeListener(_lease);
    _leased.values.forEach(WorkThreadLeases.release);
    _leased.clear();
    _feed.release();
    super.dispose();
  }

  Future<void> _stop(WorkAgentEntry entry) async {
    final controller = _controllerOf(entry.work.id);
    if (controller == null) return;
    final scope = workLeasedScope(
      widget.connection,
      controller,
      hub: widget.hub,
    );
    final helper = entry.helper;
    if (helper != null) {
      await stopWorkHelper(context, scope, helper);
    } else if (entry.session case final session?) {
      await stopWorkBranch(context, scope, session);
    }
  }

  bool get _readOnly => widget.connection.readOnly || widget.reading;

  /// That agent's chat; one that has not started yet has none, so its
  /// thread (read-only too while reading).
  void _enter(WorkAgentEntry entry) {
    if (entry.session == null) {
      unawaited(
        widget.reading
            ? Navigator.of(context).push<void>(
                MaterialPageRoute<void>(
                  builder: (_) => WorkScreen(
                    connection: widget.connection,
                    workId: entry.work.id,
                    hub: widget.hub,
                    reading: true,
                  ),
                ),
              )
            : openWork(
                context,
                widget.connection,
                entry.work.id,
                hub: widget.hub,
              ),
      );
      return;
    }
    unawaited(
      openWorkAgentChat(
        context,
        widget.connection,
        entry.work.id,
        session: entry.session,
        hub: widget.hub,
        reading: widget.reading,
      ),
    );
  }

  void _hide(Iterable<WorkAgentEntry> entries) {
    final ids = {
      for (final e in entries)
        if (!e.live) workAgentHideKey(e),
    };
    if (ids.isEmpty) return;
    setState(() => _hidden = {..._hidden, ...ids});
    unawaited(WorkAgentsHidden.save(widget.connection.id, _hidden));
  }

  List<_Group> _groups(List<WorkAgentEntry> entries) {
    final out = <_Group>[];
    for (final entry in entries) {
      if (entry.helper == null || out.isEmpty) {
        out.add((agent: entry, helpers: <WorkAgentEntry>[]));
      } else {
        out.last.helpers.add(entry);
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    return ListenableBuilder(
      listenable: Listenable.merge([
        _feed,
        for (final c in _controllers) ...[c, c.live],
        ?widget.liveWork,
      ]),
      builder: (context, _) {
        final t = WorkTexts.of(context);
        final all = <WorkAgentEntry>[];
        final groups = <_Group>[];
        for (final id in widget.workIds) {
          final work = _feed.work(id);
          if (work == null || work.state == WorkState.proposed) continue;
          final entries = workAgentEntries(
            work,
            t: t,
            nameOf: _feed.agentLabel,
            markOf: (a) => _feed.agentOf(a)?.mark ?? '',
            needs: _feed.needs.needs,
            controller: _controllerOf(work.id),
          );
          all.addAll(entries);
          groups.addAll(_groups(entries));
        }
        // workAgentCount's rule: active while it or a helper of it is;
        // one not started yet is not, and waits apart, after them.
        bool live(_Group g) => g.agent.live || g.helpers.any((h) => h.live);
        final active = [
          for (final g in groups)
            if (live(g)) g,
        ];
        final waiting = [
          for (final g in groups)
            if (!live(g) && !workAgentEnded(g.agent.phase)) g,
        ];
        final ended = [
          for (final g in groups)
            if (!live(g) &&
                workAgentEnded(g.agent.phase) &&
                !_hidden.contains(workAgentHideKey(g.agent)))
              g,
        ];
        // The pill's own count (workAgentCount): the same numbers here,
        // with what the chat has alive in the background.
        final count = workAgentCountWithBackground(
          workAgentCount(all, hidden: _hidden),
          background: widget.liveWork?.state.background ?? 0,
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Head(
              working: count.working,
              active: count.active,
              ended: count.ended,
              onDrag: (dy) => _drag = (_drag + dy).clamp(0, double.infinity),
              onDragEnd: (velocity) {
                final close = _drag > HermesSpace.tap || velocity > 700;
                _drag = 0;
                if (close) Navigator.of(context).maybePop();
              },
            ),
            Flexible(
              child: WorkClock(
                active: count.active > 0,
                builder: (context, now) => ListView(
                  key: const ValueKey('work-agents-list'),
                  shrinkWrap: true,
                  padding: HermesWorkBand.sheetListMargin,
                  children: [
                    // Hoja v58 (the owner): two clear groups; this one «HILOS · N».
                    if (active.isNotEmpty || waiting.isNotEmpty)
                      _GroupLabel(
                        key: const ValueKey('work-agents-threads-label'),
                        label:
                            '${s.hojaThreadsGroup.toUpperCase()} · '
                            '${active.length + waiting.length}',
                      ),
                    // v30: each agent a card of the chat's rows, no rules.
                    for (final g in active)
                      _panel(g, 'work-agents-active-${g.agent.id}', now),
                    // Not started yet: neither active nor ended.
                    if (waiting.isNotEmpty) ...[
                      if (active.isNotEmpty)
                        const SizedBox(height: HermesSpace.x2),
                      for (final g in waiting)
                        _panel(g, 'work-agents-waiting-${g.agent.id}', now),
                    ],
                    if (ended.isNotEmpty) ...[
                      _EndedHead(
                        count: ended.length,
                        open: _endedOpen,
                        onToggle: () =>
                            setState(() => _endedOpen = !_endedOpen),
                        onRemoveAll: () =>
                            _hide([for (final g in ended) g.agent]),
                      ),
                      if (_endedOpen)
                        for (final g in ended)
                          Dismissible(
                            key: ValueKey('work-agents-ended-${g.agent.id}'),
                            direction: DismissDirection.endToStart,
                            background: _RemoveBackground(
                              label: s.hilAgtRemove,
                            ),
                            onDismissed: (_) => _hide([g.agent]),
                            child: _panel(
                              g,
                              'work-agents-over-${g.agent.id}',
                              now,
                            ),
                          ),
                    ],
                    if (widget.extra case final extra?) ...[
                      if (active.isNotEmpty ||
                          waiting.isNotEmpty ||
                          ended.isNotEmpty)
                        const SizedBox(height: HermesSpace.x2),
                      KeyedSubtree(
                        key: const ValueKey('work-agents-chat-live'),
                        child: extra(
                          context,
                          () => Navigator.of(context).maybePop(),
                        ),
                      ),
                    ],
                    if (active.isEmpty &&
                        waiting.isEmpty &&
                        ended.isEmpty &&
                        widget.extra == null)
                      Padding(
                        padding: const EdgeInsets.all(HermesSpace.x4),
                        child: Text(
                          s.hilNotFound,
                          style: HermesType.support.copyWith(
                            color: colors.textSecondary,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// [g]'s card: its row only (its helpers are in its chat). Its stop
  /// only while it is live (the row itself says so).
  Widget _panel(_Group g, String key, DateTime now) => HermesPanel(
    key: ValueKey(key),
    child: _AgentRow(
      key: ValueKey('work-agents-row-${g.agent.id}'),
      entry: g.agent,
      now: now,
      readOnly: _readOnly,
      onTap: () => _enter(g.agent),
      onStop: () => unawaited(_stop(g.agent)),
    ),
  );
}

/// The pill, opened (v22): its dot, «Trabajando», «N activos · M
/// terminados» and the arrow that folds it; a drag down on it closes the
/// sheet. Screen readers hear it as «Agentes».
class _Head extends StatelessWidget {
  const _Head({
    required this.working,
    required this.active,
    required this.ended,
    required this.onDrag,
    required this.onDragEnd,
  });

  final int working;
  final int active;
  final int ended;
  final ValueChanged<double> onDrag;
  final ValueChanged<double> onDragEnd;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final asking = active > working;
    final state = working > 0
        ? s.hilPWorking
        : asking
        ? s.hilStatusPermission
        : s.hilAgtWaitingAgents;
    final muted = HermesType.support.copyWith(color: colors.textSecondary);
    return GestureDetector(
      key: const ValueKey('work-agents-head'),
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
                key: const ValueKey('work-agents-handle'),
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
                WorkPillDot(
                  color: working > 0
                      ? colors.success
                      : asking
                      ? colors.warning
                      : colors.textSecondary,
                  beating: working > 0,
                ),
                const SizedBox(width: HermesSpace.x2),
                // One line: «Trabajando», then the counts, which give way
                // first when it does not fit.
                Expanded(
                  child: Semantics(
                    header: true,
                    label: s.hilPAgents,
                    child: Text.rich(
                      key: const ValueKey('work-agents-active'),
                      TextSpan(
                        children: [
                          TextSpan(
                            text: state,
                            style: HermesType.body.copyWith(
                              color: colors.textPrimary,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          TextSpan(
                            text: [
                              '  ${s.hilAgtActive(active)}',
                              if (ended > 0) s.hilPilEnded(ended),
                            ].join(' · '),
                            style: muted,
                          ),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                IconButton(
                  key: const ValueKey('work-agents-close'),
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

/// The tone of an agent's state: the accent while it works, amber while it
/// waits for something, red when it failed, grey otherwise.
Color _tone(HermesThemeColors colors, WorkAgentPhase phase) => switch (phase) {
  WorkAgentPhase.working => colors.accent,
  WorkAgentPhase.asking => colors.warning,
  WorkAgentPhase.failed => colors.error,
  _ => colors.textSecondary,
};

/// One agent across the whole width (T3): its task, time and arrow; its
/// mark, agent, model and effort and its state; what it does now. Its stop
/// (a ring, no fill) only while it works and never in read-only. Ended
/// agents are faded, never filled.
class _AgentRow extends StatelessWidget {
  const _AgentRow({
    required this.entry,
    required this.now,
    required this.readOnly,
    required this.onTap,
    required this.onStop,
    super.key,
  });

  final WorkAgentEntry entry;
  final DateTime now;
  final bool readOnly;
  final VoidCallback onTap;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final t = WorkTexts.of(context);
    final colors = Theme.of(context).hermes;
    final tone = _tone(colors, entry.phase);
    final seconds = entry.secondsAt(now);
    final time = seconds == null
        ? null
        : entry.live
        ? WorkTexts.clock(seconds)
        : t.duration(seconds);
    final second = HermesType.support.copyWith(color: colors.textSecondary);
    final state = workAgentPhaseText(s, entry.phase);
    final fits = workAgentMetaFits(entry);
    final doing = entry.now;
    final stop = entry.live && !readOnly;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: HermesWorkBand.rowPadding,
        child: Row(
          children: [
            Expanded(
              child: Opacity(
                key: ValueKey('work-agents-info-${entry.id}'),
                opacity: workAgentEnded(entry.phase)
                    ? HermesWorkBand.endedOpacity
                    : 1,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            entry.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: HermesType.body.copyWith(
                              color: colors.textPrimary,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (time != null) ...[
                          const SizedBox(width: HermesSpace.x2),
                          Text(
                            time,
                            style: second.copyWith(
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                        Icon(
                          HIcons.chevron_right_rounded,
                          size: HermesWorkBand.pillIcon,
                          color: colors.textSecondary,
                        ),
                      ],
                    ),
                    const SizedBox(height: HermesWorkBand.lineGap),
                    Row(
                      children: [
                        AgentMark(
                          agent: entry.agentId,
                          mark: entry.mark,
                          label: entry.agentName,
                          size: HermesWorkBand.logo,
                        ),
                        const SizedBox(width: HermesWorkBand.logoGap),
                        Flexible(
                          child: _MetaLine(fits: fits, style: second),
                        ),
                        Text(
                          state,
                          maxLines: 1,
                          style: HermesType.support.copyWith(
                            color: tone,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    if (doing != null && doing != state) ...[
                      const SizedBox(height: HermesWorkBand.lineGap),
                      Text(
                        doing,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: second,
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (stop)
              // v58: the sheet's one stop, as the processes'.
              HermesStopCircle(
                key: ValueKey('work-agents-stop-${entry.id}'),
                label: s.hilStop,
                about: entry.title,
                onPressed: onStop,
              )
            else
              const SizedBox(width: HermesSpace.x3),
          ],
        ),
      ),
    );
  }
}

/// The second line's words before the state: the first of [fits] that
/// fits whole in the room left (L14: at 390 dp, beside the stop, the effort
/// and then the agent's name give way so the model is never cut). A reader
/// always hears the whole line.
class _MetaLine extends StatelessWidget {
  const _MetaLine({required this.fits, required this.style});

  final List<String> fits;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final drawn = DefaultTextStyle.of(context).style.merge(style);
        final scaler = MediaQuery.textScalerOf(context);
        final direction = Directionality.of(context);
        var shown = '${fits.last} · ';
        for (final fit in fits) {
          final painter = TextPainter(
            text: TextSpan(text: '$fit · ', style: drawn),
            textDirection: direction,
            textScaler: scaler,
            maxLines: 1,
          )..layout();
          final width = painter.width;
          painter.dispose();
          if (width <= box.maxWidth) {
            shown = '$fit · ';
            break;
          }
        }
        return Text(
          shown,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: style,
          semanticsLabel: fits.first,
        );
      },
    );
  }
}

/// A group's label (hoja v58): small, in capitals, with its count.
class _GroupLabel extends StatelessWidget {
  const _GroupLabel({required this.label, super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(
        HermesSpace.x4,
        HermesSpace.x2,
        HermesSpace.x2,
        HermesSpace.x1,
      ),
      child: Semantics(
        header: true,
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: HermesType.caption.copyWith(color: colors.textSecondary),
        ),
      ),
    );
  }
}

/// «Terminados · N», folded at the end; «Quitar todos» hides them here.
class _EndedHead extends StatelessWidget {
  const _EndedHead({
    required this.count,
    required this.open,
    required this.onToggle,
    required this.onRemoveAll,
  });

  final int count;
  final bool open;
  final VoidCallback onToggle;
  final VoidCallback onRemoveAll;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    return Padding(
      padding: HermesWorkBand.endedHeadPadding,
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              button: true,
              expanded: open,
              child: InkWell(
                key: const ValueKey('work-agents-ended'),
                onTap: onToggle,
                child: SizedBox(
                  height: HermesSpace.tap,
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          s.hilAgtEnded(count),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: HermesType.support.copyWith(
                            color: colors.textSecondary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: HermesSpace.x1),
                      Icon(
                        open
                            ? HIcons.expand_less_rounded
                            : HIcons.expand_more_rounded,
                        size: HermesWorkBand.pillIcon,
                        color: colors.textSecondary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          TextButton(
            key: const ValueKey('work-agents-remove-all'),
            style: const ButtonStyle(
              minimumSize: WidgetStatePropertyAll(
                Size(HermesSpace.tap, HermesSpace.tap),
              ),
            ),
            onPressed: onRemoveAll,
            child: Text(s.hilAgtRemoveAll),
          ),
        ],
      ),
    );
  }
}

/// Behind an ended row sliding away: «Quitar».
class _RemoveBackground extends StatelessWidget {
  const _RemoveBackground({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Container(
      alignment: AlignmentDirectional.centerEnd,
      padding: const EdgeInsetsDirectional.only(end: HermesSpace.x4),
      color: colors.surfaceVariant,
      child: Text(
        label,
        style: HermesType.support.copyWith(
          color: colors.textPrimary,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
