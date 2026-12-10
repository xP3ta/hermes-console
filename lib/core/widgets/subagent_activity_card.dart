import 'package:hermes_android/core/design/hicons.dart';

import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoSlidingSegmentedControl;
import 'package:flutter/material.dart';

import 'hermes_stop_circle.dart';

import '../../l10n/app_localizations.dart';
import '../design/hermes_design.dart';
import '../models/subagent_activity.dart';
import '../models/agent_task_list.dart';
import 'agent_task_widgets.dart';
import '../models/activity_snapshot.dart';
import '../models/subagent_steps.dart';
import '../screens/subagent_detail_screen.dart';
import '../services/subagent_child_session.dart'
    show SubagentChildMessagesReader, SubagentChildSessionResolver;
import '../services/subagent_finished_record.dart';
import '../services/subagent_live_watch.dart';
import '../services/delegation_control.dart';
import '../theme/app_theme.dart';
import '../utils/plain_preview.dart';
import 'activity_pill.dart' show ActivityTicker, formatTurnElapsed;
import 'chat_status_pill.dart' show ChatStatusPill;
import 'delegation_pause_menu.dart';
import 'subagent_work_pill.dart';
import 'chat/delegated_child_cards.dart' show delegatedChildState;
import 'chat/delegated_icons.dart';
import 'chat/chat_live_work.dart';
import 'chat/delegated_work_pill.dart';
import 'chat/chat_turn_agents.dart';
import 'chat/console_work_pill.dart';
import 'chat/work_provider_logos.dart' show workProviderOf;

/// Display-safe result returned by the owner-scoped tail callback.
final class SubagentTailView {
  final bool available;
  final String content;
  final bool truncated;

  const SubagentTailView({
    required this.available,
    required this.content,
    required this.truncated,
  });
}

/// Display-safe disposition for a steering request.
final class SubagentSteerView {
  final String status;

  const SubagentSteerView({required this.status});

  bool get queued => status == 'queued';
}

typedef SubagentTailLoader =
    Future<SubagentTailView> Function(SubagentActivity activity);
typedef SubagentSteerSender =
    Future<SubagentSteerView> Function(SubagentActivity activity, String text);
typedef SubagentStopRequester =
    Future<bool> Function(SubagentActivity activity);
typedef SubagentTailScheduler =
    VoidCallback Function(Duration delay, VoidCallback callback);

/// Opens a live watch of the child, or null when none can be offered (no
/// child session, no watch-capable gateway). The detail page owns the result
/// and closes it when it is covered or left.
typedef SubagentLiveWatchOpener =
    SubagentLiveWatch? Function(SubagentActivity activity);

/// Lets the unified activity panel open a subagent (detail page, or the
/// floating list when several and none is preselected).
class SubagentActivityController {
  void Function(SubagentActivity? selected)? _opener;

  void open([SubagentActivity? activity]) => _opener?.call(activity);

  /// What opens a subagent while this controller's card is mounted; null
  /// while there is none, so a surface offers no «›» that would do nothing
  /// (L9: the subagent cards in the chat's turn).
  void Function(SubagentActivity activity)? get opener =>
      _opener == null ? null : open;

  /// Finished / total subagents of the card this controller serves, kept up
  /// to date (after the frame, never during a build) whether the card is
  /// shown or hidden. The live pill reads it for «n/N agentes». «Finished»
  /// includes failed and stopped children; the total counts a roster that
  /// is only known by number as 0/N.
  final ValueNotifier<SubagentGroupCount> counts = ValueNotifier(
    SubagentGroupCount.none,
  );
}

/// Owns the roster, detail lease and controls; its sole chat surface is the
/// compact work pill. The sheet and open detail follow this same roster.
///
/// Given [live] (a chat, since the owner's «una sola píldora», 29 nov) it
/// draws nothing of its own: the one pill above the input counts its work
/// and shows [liveSection] in its sheet.
class SubagentActivityCard extends StatefulWidget {
  final List<SubagentActivity> activities;
  final String? headerName;

  /// The chat's live work, fed by this card: its counts after each frame and
  /// its part of the one pill's sheet (agent › subagents, the processes).
  final ChatLiveWork? live;

  /// Opens the chat's queue (the one pill's «N en cola»).
  final VoidCallback? onOpenQueue;

  /// The turn each agent appeared in, the running turn (null: none runs)
  /// and the last started one: the one pill counts the agents of the turn.
  final int? Function(SubagentActivity agent)? turnOf;
  final int? activeTurn;
  final int? latestTurn;

  /// The agent the subagents hang from in that sheet («xPeta»).
  final String? liveName;

  /// Design B: this card is the capsule above the composer, not the header's
  /// pill. The header stays identity only; this one draws nothing at rest and
  /// opens the same anchored sheet over itself.
  final bool capsule;

  /// The capsule's outside margin (the composer's side insets).
  final EdgeInsetsGeometry capsulePadding;
  final Widget? headerIdle;
  final bool headerPriority;
  final bool Function(SubagentActivity activity)? canInterrupt;
  final bool Function(SubagentActivity activity)? canSteer;
  final bool Function(SubagentActivity activity)? canTail;
  final bool Function(SubagentActivity activity)? isInterruptPending;
  final bool Function(SubagentActivity activity)? isOpenPending;
  final ValueChanged<SubagentActivity>? onOpenConversation;

  /// Puts a failed delegation's goal back into the composer to send again.
  final ValueChanged<String>? onRetryGoal;

  /// Legacy immediate stop (no confirmation); prefer [onStopRequested].
  final ValueChanged<SubagentActivity>? onInterrupt;
  final SubagentStopRequester? onStopRequested;
  final SubagentSteerSender? onSteer;
  final SubagentTailLoader? onTail;
  final SubagentTailScheduler? scheduleTailPoll;
  final SubagentLiveWatchOpener? openLiveWatch;

  /// Reads what a finished agent did, for its detail page (owner only).
  final SubagentFinishedRecordLoader? loadFinishedRecord;

  /// Reads a running child's stored session for its detail page (owner
  /// only), and finds its id when its events did not carry it.
  final SubagentChildMessagesReader? readChildMessages;
  final SubagentChildSessionResolver? resolveChildSession;

  /// Server-wide pause switch, handed to the detail's overflow.
  final HermesDelegationGateway? delegationControl;

  /// The same live snapshot used by the transcript, including provisional
  /// state on re-entry. The pill only complements ordinary transcript work.
  final ActivitySnapshot? turnSnapshot;
  final bool turnWorking;
  final DateTime? turnStartedAt;
  final DateTime Function()? clock;
  final DateTime? now;
  final bool background;
  final bool unconfirmed;

  /// S1: rows confirmed not active (see `ActiveChat.subagentAbsentConfirmedKeys`).
  final Set<SubagentActivityKey> absentConfirmed;
  final bool appForeground;
  final int safeChildCount;
  final VoidCallback? onDismiss;

  /// Title of the delegating chat for the detail's "Belongs to" row.
  final String parentTitle;

  /// Keeps the chat's subagent presentation lease while a detail is open.
  final VoidCallback Function()? acquirePresentation;

  /// The group is hidden from the chat (the person closed it): render
  /// nothing, but keep following the agents and serve [controller], so the
  /// list and every detail can still be reopened.
  final bool hidden;
  final VoidCallback? onStop;
  final int queuedCount;
  final bool queuePaused;
  final VoidCallback? onResumeQueue;
  final bool interactionsLocked;

  /// Queue contents/capabilities that changed without changing their count.
  final Object? sectionSignature;
  final WidgetBuilder? queueSectionBuilder;
  final Widget Function(BuildContext, VoidCallback)? backgroundSectionBuilder;
  final SubagentActivityController? controller;

  /// Agents (by id) closed from the collapsed group. They remain reachable
  /// in Activity; closing them cannot hide the parent's other work.
  final Set<String> closedIds;

  /// Agents that are not in [activities] any more (closed in an earlier
  /// turn) but that [controller] still opens, in the list and in the detail.
  final List<SubagentActivity> reopenable;

  const SubagentActivityCard({
    required this.activities,
    this.headerName,
    this.live,
    this.liveName,
    this.onOpenQueue,
    this.turnOf,
    this.activeTurn,
    this.latestTurn,
    this.headerIdle,
    this.headerPriority = false,
    this.capsule = false,
    this.capsulePadding = EdgeInsets.zero,
    this.canInterrupt,
    this.canSteer,
    this.canTail,
    this.isInterruptPending,
    this.isOpenPending,
    this.onOpenConversation,
    this.onRetryGoal,
    this.onInterrupt,
    this.onStopRequested,
    this.onSteer,
    this.onTail,
    this.scheduleTailPoll,
    this.openLiveWatch,
    this.loadFinishedRecord,
    this.readChildMessages,
    this.resolveChildSession,
    this.delegationControl,
    this.turnSnapshot,
    this.turnWorking = false,
    this.turnStartedAt,
    this.clock,
    this.now,
    this.background = false,
    this.unconfirmed = false,
    this.absentConfirmed = const {},
    this.appForeground = true,
    this.safeChildCount = 0,
    this.onDismiss,
    this.parentTitle = '',
    this.acquirePresentation,
    this.hidden = false,
    this.onStop,
    this.queuedCount = 0,
    this.queuePaused = false,
    this.onResumeQueue,
    this.interactionsLocked = false,
    this.sectionSignature,
    this.queueSectionBuilder,
    this.backgroundSectionBuilder,
    this.controller,
    this.closedIds = const <String>{},
    this.reopenable = const <SubagentActivity>[],
    this.tasks,
    super.key,
  });

  /// The agent's task list while the capsule carries it.
  final AgentTaskList? tasks;

  @override
  State<SubagentActivityCard> createState() => _SubagentActivityCardState();
}

class _SubagentActivityCardState extends State<SubagentActivityCard> {
  late List<SubagentActivity> _reachable;
  late ActivitySnapshot _agentsSignature;
  late ActivitySnapshot _reopenableSignature;
  late Object _sheetSignature;
  final ValueNotifier<int> _sheetRevision = ValueNotifier(0);
  bool _publicationScheduled = false;
  bool _rosterDirty = false;
  bool _sheetDirty = false;

  // The sheet's sections as tabs: 0 tasks, 1 agents, 2 processes.
  int? _sheetTab;
  bool get _hasTasks => widget.tasks != null && widget.tasks!.isNotEmpty;
  bool get _hasAgents => _presentation.isNotEmpty || _genericRowCount > 0;
  bool get _hasBackground {
    final turn = widget.turnSnapshot;
    // What rests (a goal paused or ended, a loop ended) is listed there too,
    // to be resumed or cleared, though it is not counted.
    return widget.backgroundSectionBuilder != null &&
        turn != null &&
        (turn.backgroundCount > 0 || turn.hasRestingWork);
  }

  /// Opened from the pill's «N de M tareas»: the tasks alone, as the
  /// maqueta of 08-dic (no tabs repeating the count). The agents keep their
  /// own segment of the pill.
  bool _tasksOnly = false;

  List<int> get _sheetTabs => _tasksOnly && _hasTasks
      ? const [0]
      : [if (_hasTasks) 0, if (_hasAgents) 1, if (_hasBackground) 2];
  bool get _tabbed => _sheetTabs.length > 1;
  int get _activeTab {
    final tabs = _sheetTabs;
    if (tabs.contains(_sheetTab)) return _sheetTab!;
    return _hasAgents ? 1 : tabs.firstOrNull ?? 1;
  }

  bool get _showTasks => _hasTasks && (!_tabbed || _activeTab == 0);
  bool get _showAgents => !_tasksOnly && (!_tabbed || _activeTab == 1);
  bool get _showBackground =>
      !_tasksOnly &&
      (!_tabbed || _activeTab == (_hasBackground ? 2 : _sheetTabs.last));
  String _tabLabel(Strings s, int tab) => switch (tab) {
    0 => s.agentTasksPillTitle(widget.tasks!.done, widget.tasks!.total),
    1 => s.subagentPillAgents,
    _ => s.activityProcessCount(
      (widget.turnSnapshot?.backgroundCount ?? 0) +
          (widget.turnSnapshot?.restingCount ?? 0),
    ),
  };
  late final ValueNotifier<List<SubagentActivity>> _roster = ValueNotifier(
    _reachable,
  );

  /// What the controller can open: the agents of the turn and the closed
  /// ones of earlier turns.
  List<SubagentActivity> _collectReachable() => [
    ...widget.activities,
    for (final a in widget.reopenable)
      if (!widget.activities.any((current) => current.key == a.key)) a,
  ];

  // A closed child remains reachable even after the parent starts another
  // turn. Count exactly the identities that the activity sheet can list.
  List<SubagentActivity> get _presentation => _reachable;

  int get _genericRowCount =>
      (widget.safeChildCount.clamp(0, 6) - _presentation.length).clamp(0, 6);

  Object _activitySheetSignature() {
    final turn = widget.turnSnapshot;
    return (
      _agentsSignature,
      _reopenableSignature,
      ActivitySnapshot(
        processes: turn?.processes ?? const [],
        schedules: turn?.schedules ?? const [],
        goal: turn?.goal,
        processesStale: turn?.processesStale ?? false,
        subagentsStale: turn?.subagentsStale ?? false,
      ),
      widget.sectionSignature,
      widget.queuedCount,
      widget.queuePaused,
      widget.safeChildCount,
      widget.interactionsLocked,
      widget.appForeground,
      widget.onDismiss != null,
      widget.now,
    );
  }

  void _schedulePublication() {
    if (_publicationScheduled) return;
    _publicationScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _publicationScheduled = false;
      if (!mounted) return;
      if (_rosterDirty) _roster.value = _reachable;
      if (_sheetDirty && _surfaceOpen) _sheetRevision.value++;
      _rosterDirty = _sheetDirty = false;
    });
  }

  bool _surfaceOpen = false;

  /// What finished children did, read back for the rows that reached the
  /// chat bare (no goal, no model): the parent's dispatch and completion
  /// say both. Read once per child, only for the owner-wired sheet.
  final Map<String, SubagentFinishedRecord> _records = {};
  final Set<String> _recordsInFlight = {};

  bool _needsRecord(SubagentActivity activity) =>
      activity.isTerminal &&
      ((activity.goalPreview?.trim().isEmpty ?? true) ||
          (activity.details.model?.trim().isEmpty ?? true));

  void _readFinishedRecords() {
    final load = widget.loadFinishedRecord;
    if (load == null || !_ownerWired) return;
    for (final activity in _presentation) {
      final id = activity.key.stableId;
      if (!_needsRecord(activity) ||
          _records.containsKey(id) ||
          !_recordsInFlight.add(id)) {
        continue;
      }
      unawaited(() async {
        SubagentFinishedRecord record;
        try {
          record = await load(activity);
        } catch (_) {
          record = SubagentFinishedRecord.empty;
        }
        _recordsInFlight.remove(id);
        if (!mounted) return;
        _records[id] = record;
        if (_surfaceOpen) _sheetRevision.value++;
      }());
    }
  }

  /// Something in the sheet can still be stopped: a child that has not
  /// ended (or is not known to have), one known only by its number, or a
  /// background process. Once every child ended, «Parar» has nothing to do.
  bool get _sheetCanStop =>
      _presentation.any((a) => !a.isTerminal) ||
      _genericRowCount > 0 ||
      (widget.turnSnapshot?.backgroundCount ?? 0) > 0;

  /// What each agent was seen doing, for the detail page's «Pasos».
  final SubagentStepLog _steps = SubagentStepLog();

  @override
  void initState() {
    super.initState();
    _reachable = _collectReachable();
    _agentsSignature = ActivitySnapshot(subagents: widget.activities);
    _reopenableSignature = ActivitySnapshot(subagents: widget.reopenable);
    _sheetSignature = _activitySheetSignature();
    widget.controller?._opener = _openFromController;
    widget.live?.addListener(_onLiveThreads);
    _observeSteps();
    _publishCounts();
    _publishLive();
  }

  void _observeSteps() {
    final changed = _steps.observeAll(
      widget.activities,
      widget.now ?? DateTime.now(),
    );
    if (!changed) return;
    // Listeners (an open detail page) must not rebuild mid-build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _steps.publish();
    });
  }

  @override
  void didUpdateWidget(covariant SubagentActivityCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      if (oldWidget.controller?._opener == _openFromController) {
        oldWidget.controller?._opener = null;
      }
      widget.controller?._opener = _openFromController;
    }
    final agents = ActivitySnapshot(subagents: widget.activities);
    final reopenable = ActivitySnapshot(subagents: widget.reopenable);
    if (agents != _agentsSignature || reopenable != _reopenableSignature) {
      _agentsSignature = agents;
      _reopenableSignature = reopenable;
      _reachable = _collectReachable();
      _rosterDirty = true;
      _observeSteps();
    }
    _publishCounts();
    if (oldWidget.live != widget.live) {
      oldWidget.live?.detach(_liveSection);
      oldWidget.live?.removeListener(_onLiveThreads);
      widget.live?.addListener(_onLiveThreads);
    }
    _publishLive();
    final signature = _activitySheetSignature();
    if (signature != _sheetSignature) {
      _sheetSignature = signature;
      _sheetDirty = true;
    }
    if (!identical(oldWidget.tasks, widget.tasks)) _sheetDirty = true;
    if (_rosterDirty || (_sheetDirty && _surfaceOpen)) _schedulePublication();
    if (_surfaceOpen) _readFinishedRecords();
  }

  @override
  void dispose() {
    if (widget.controller?._opener == _openFromController) {
      widget.controller?._opener = null;
    }
    widget.live?.removeListener(_onLiveThreads);
    widget.live?.detach(_liveSection);
    _roster.dispose();
    _sheetRevision.dispose();
    _steps.dispose();
    super.dispose();
  }

  void _publishCounts() {
    final controller = widget.controller;
    if (controller == null) return;
    final next = SubagentGroupCount.of(
      _presentation,
      genericTotal: widget.safeChildCount.clamp(0, 6),
    );
    if (controller.counts.value == next) return;
    // Listeners may sit above this card: never notify mid-build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.controller == controller) {
        controller.counts.value = next;
      }
    });
  }

  /// The one pill's drawn face: «Agentes» grows from it.
  final GlobalKey _chipFace = GlobalKey(debugLabel: 'chat-work-chip-face');

  /// The one pill: this chat's work (and its threads', told by the band)
  /// as the T3 chip. Its tap opens the threads' sheet when there are
  /// threads, else this chat's own sheet (tabs, pause, stops).
  Widget _chip(
    BuildContext context,
    String label,
    VoidCallback open, {
    required bool failed,
  }) {
    final live = widget.live!;
    final own = _liveState();
    final threads = _drawnThreads = live.threads;
    // The threads' band shows what waits for the owner: it takes the place
    // — but the queue keeps its entry (its only one): the pill then shows
    // its queue alone. A group the person closed keeps queue and threads.
    final bandBusy = live.bandBusy;
    final queueOnly = bandBusy || _groupHidden;
    if (bandBusy && widget.queuedCount == 0) return const SizedBox.shrink();
    final threadsShown = !bandBusy && threads.active > 0;
    // Only ended threads (v30): the pill stays, to reopen them in
    // «Agentes»; those removed from «Terminados» are not counted.
    final threadsEnded = !bandBusy && threads.active == 0 && threads.ended > 0;
    final turnOf = widget.turnOf;
    final latest = widget.latestTurn;
    final mine = queueOnly
        ? null
        : chatTurnAgents(
            [
              for (final a in widget.activities)
                if (!widget.closedIds.contains(a.key.stableId)) a,
            ],
            activeEpoch: widget.activeTurn,
            latestEpoch: latest,
            // Never seen by this chat (hydrated): an earlier turn.
            turnOf: (a) => turnOf?.call(a) ?? -1,
          );
    // Threads at work count; ended ones only while nothing is at work and
    // until they are removed from «Terminados» (the band tells that count).
    final counted = mine == null && !threadsShown
        ? null
        : ConsoleWorkPillAgents(
            providers: [
              ...?mine?.providers,
              if (threadsShown)
                for (final id in threads.agents)
                  if (!(mine?.providers.contains(workProviderOf(id)) ?? false))
                    workProviderOf(id),
            ],
            live: (mine?.live ?? 0) + (threadsShown ? threads.active : 0),
            total: (mine?.total ?? 0) + (threadsShown ? threads.total : 0),
            settled:
                (mine?.settled ?? 0) +
                (threadsShown ? threads.total - threads.active : 0),
            turnActive: (mine?.turnActive ?? false) || threadsShown,
            latestTurn: mine?.latestTurn ?? true,
          );
    // The ended threads say «N terminados» only where nothing else of the
    // agents was said: what the pill showed otherwise stays as it was.
    final agents = threadsEnded && counted?.segment == null
        ? ConsoleWorkPillAgents(
            providers: const [],
            live: 0,
            total: threads.ended,
            settled: threads.ended,
            turnActive: true,
            latestTurn: true,
          )
        : counted;
    final locked = widget.interactionsLocked;
    return Padding(
      key: const ValueKey('chat-work-chip'),
      padding: widget.capsulePadding,
      child: Center(
        child: KeyedSubtree(
          key: _chipFace,
          child: ConsoleWorkPill(
            working:
                (!queueOnly && own.working) ||
                (threadsShown && threads.working > 0),
            agents: agents,
            queued: widget.queuedCount,
            // What the capsule showed (owner: nothing is lost): processes
            // at work, the unfinished plan, and its words for a reader.
            // Alive in the background: counted as active (the owner, 14060).
            processes: queueOnly
                ? 0
                : widget.turnSnapshot?.backgroundCount ?? 0,
            tasksDone: queueOnly ? null : widget.tasks?.done,
            tasksTotal: queueOnly ? null : widget.tasks?.total,
            detail: queueOnly ? null : label,
            failed: !queueOnly && failed,
            onTap: locked ? null : open,
            onQueueTap: locked ? null : widget.onOpenQueue,
            // «1 de 7 tareas» opens this chat's own sheet on its tasks: the
            // threads' sheet has none, and the own one opens on its agents.
            onTasksTap: locked || queueOnly || !_hasTasks
                ? null
                : () => unawaited(_openList(tab: 0, tasksOnly: true)),
          ),
        ),
      ),
    );
  }

  /// The person closed the group (or it has nothing left): its agents
  /// are hidden; the chat's queue and threads at work keep the pill.
  bool _groupHidden = false;

  /// The threads' counts (told by the band) the chip last drew.
  ChatThreadsCount _drawnThreads = ChatThreadsCount.none;

  bool _drawnBusy = false;

  /// Whether the band had heard this chip claim the place when it drew.
  bool _drawnClaimed = false;

  void _onLiveThreads() {
    final live = widget.live;
    final threads = live?.threads ?? ChatThreadsCount.none;
    final busy = live?.bandBusy ?? false;
    final claimed = live?.state.shown ?? false;
    if ((threads != _drawnThreads ||
            busy != _drawnBusy ||
            claimed != _drawnClaimed) &&
        mounted) {
      final busyChanged = busy != _drawnBusy;
      setState(() {
        _drawnThreads = threads;
        _drawnBusy = busy;
        _drawnClaimed = claimed;
      });
      // The band's strip came or went: the chip's place changes with it
      // even if the capsule's own rules did not.
      if (busyChanged) {
        _liveShown = _chipShown && !busy;
        _publishLive(now: true);
      }
    }
  }

  Future<void> _openFromChip() async {
    if (widget.live?.openThreads(_chipFace) ?? false) return;
    await _openList();
  }

  bool _livePublishScheduled = false;

  /// Whether the capsule, by its rules, would show now.
  bool _chipShown = false;

  /// Whether the chip is drawn now: the capsule's rules, unless the band's
  /// strip (a permission, a key…) takes its place.
  bool _liveShown = false;

  /// Tells the one pill what is alive. [now] only from a listener or a
  /// post-frame callback (never inside a build): from there a callback
  /// registered for after the frame would wait for a frame nobody asked
  /// for. initState, didUpdateWidget and build always defer (they run
  /// inside a build, where telling the band would rebuild it mid-build).
  void _publishLive({bool now = false}) {
    final live = widget.live;
    if (live == null) return;
    if (now) {
      if (!mounted) return;
      live.publish(
        _liveState(),
        section: _liveSection,
        openOwn: () => unawaited(_openList()),
      );
      return;
    }
    if (_livePublishScheduled) return;
    _livePublishScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _livePublishScheduled = false;
      final live = widget.live;
      if (!mounted || live == null) return;
      live.publish(
        _liveState(),
        section: _liveSection,
        openOwn: () => unawaited(_openList()),
      );
    });
  }

  /// The pill's count, as the capsule read it: the agents not closed from
  /// the chat and the processes. One confirmed not active is counted but
  /// never active; one of unknown state is active but never «working».
  ChatLiveWorkState _liveState() {
    final turn = widget.turnSnapshot;
    final shown = [
      for (final a in widget.activities)
        if (!widget.closedIds.contains(a.key.stableId)) a,
    ];
    bool absent(SubagentActivity a) => widget.absentConfirmed.contains(a.key);
    final count = SubagentGroupCount.of(
      shown,
      genericTotal: widget.safeChildCount.clamp(0, 6),
    );
    final generic = (count.total - shown.length).clamp(0, 6);
    final agents =
        shown.where((a) => !a.isTerminal && !absent(a)).length + generic;
    final stale = widget.unconfirmed || (turn?.subagentsStale ?? false);
    final sure = !stale && shown.any((a) => subagentIsLive(a) && !absent(a));
    final processes = turn?.backgroundCount ?? 0;
    final processesSure = processes > 0 && !(turn?.processesStale ?? false);
    // What rests is in the total, never active: «0/1», and it does not spin.
    final resting = turn?.restingCount ?? 0;
    return ChatLiveWorkState(
      active: agents + processes,
      total: count.total + processes + resting,
      working: sure || processesSure,
      locked: widget.interactionsLocked,
      shown: _liveShown,
      background: processes,
    );
  }

  /// The chat's part of the one pill's sheet.
  Widget _liveSection(BuildContext context, VoidCallback close) =>
      _LiveWorkSection(owner: this, close: close);

  /// The sheet shows [_liveSection]: what changes reaches it, the detail
  /// lease is held and the finished rows are read, as for the old list.
  VoidCallback _attachLive() {
    _surfaceOpen = true;
    _sheetDirty = false;
    VoidCallback? release;
    var attached = true;
    // The lease may tell the chat at once: never mid-build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !attached) return;
      release = widget.acquirePresentation?.call();
      _readFinishedRecords();
    });
    return () {
      attached = false;
      _surfaceOpen = false;
      release?.call();
    };
  }

  void _openFromController(SubagentActivity? activity) {
    if (!mounted || widget.interactionsLocked) return;
    final reachable = _reachable;
    if (activity != null &&
        reachable.any((candidate) => candidate.key == activity.key)) {
      unawaited(_openDetail(activity));
    } else if (_liveShown && (widget.live?.openThreads(_chipFace) ?? false)) {
      // The one pill shows threads too: their sheet, with this chat's part.
    } else if (widget.live?.open() ?? false) {
      // The band's pill shows this work: its sheet.
    } else {
      unawaited(_openList());
    }
  }

  SubagentStopRequester? get _stopRequester {
    if (widget.onStopRequested != null) return widget.onStopRequested;
    final legacy = widget.onInterrupt;
    if (legacy == null) return null;
    return (activity) async {
      legacy(activity);
      return true;
    };
  }

  /// Goals are bounded public-display metadata, but only the owner-wired live
  /// surface (the chat that holds the lease) may reveal them.
  bool get _ownerWired => widget.canSteer != null;

  Future<void> _openDetail(SubagentActivity activity) async {
    if (!mounted) return;
    final releasePresentation = widget.acquirePresentation?.call();
    _roster.value = _reachable;
    try {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => SubagentDetailScreen(
            roster: _roster,
            activityKey: activity.key,
            parentTitle: widget.parentTitle,
            canInterrupt: widget.canInterrupt,
            isInterruptPending: widget.isInterruptPending,
            onStopRequested: _stopRequester,
            canSteer: widget.canSteer,
            onSteer: widget.onSteer,
            canTail: widget.canTail,
            onTail: widget.onTail,
            onOpenConversation: widget.onOpenConversation,
            onRetryGoal: widget.onRetryGoal,
            isOpenPending: widget.isOpenPending,
            acquirePresentation: widget.acquirePresentation,
            scheduleTailPoll: widget.scheduleTailPoll,
            openLiveWatch: widget.openLiveWatch,
            delegationControl: widget.delegationControl,
            clock: widget.now == null ? null : () => widget.now!,
            hideGoal: !_ownerWired,
            steps: _steps,
            loadFinishedRecord: _ownerWired ? widget.loadFinishedRecord : null,
            readChildMessages: _ownerWired ? widget.readChildMessages : null,
            resolveChildSession: _ownerWired
                ? widget.resolveChildSession
                : null,
          ),
        ),
      );
    } finally {
      releasePresentation?.call();
    }
  }

  /// The header's sheet says what it holds and for how long, like the
  /// approved video: «En segundo plano · 0:04» while work runs, «Delegado ·
  /// 0:06» once it ended. Other surfaces keep the plain «Actividad».
  String _sheetTitle(Strings s, DateTime now) {
    if (widget.headerName == null && !widget.capsule && widget.live == null) {
      return s.activitySheetTitle;
    }
    Duration? longest;
    for (final activity in _presentation) {
      final elapsed = subagentElapsed(activity, now);
      if (elapsed != null && (longest == null || elapsed > longest)) {
        longest = elapsed;
      }
    }
    if (longest == null) return s.activitySheetTitle;
    final clock = formatTurnElapsed(longest);
    return _presentation.any(subagentIsLive)
        ? s.chatDelegatesSheetLive(clock)
        : s.chatDelegatesSheetDone(clock);
  }

  /// Where the sheet hangs from: the pill's face when it is drawn, else
  /// this card.
  Rect? _sheetOrigin() {
    final face = _chipFace.currentContext;
    return (face == null ? null : hermesOriginOf(face)) ??
        hermesOriginOf(context);
  }

  /// [tab]: the section to open on (0 tasks, 1 agents, 2 processes); null,
  /// the usual one.
  Future<void> _openList({int? tab, bool tasksOnly = false}) async {
    if (_surfaceOpen || !mounted || widget.interactionsLocked) return;
    _surfaceOpen = true;
    _sheetDirty = false;
    _sheetTab = tab;
    _tasksOnly = tasksOnly;
    final releasePresentation = widget.acquirePresentation?.call();
    final s = Strings.of(context);
    _roster.value = _reachable;
    _readFinishedRecords();
    try {
      releaseTextFocusIfKeyboardHidden(context);
      Widget panel(BuildContext surfaceContext) => SafeArea(
        top: false,
        child: ConstrainedBox(
          key: const ValueKey('subagent-panel'),
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(surfaceContext).height * .7,
          ),
          child: ValueListenableBuilder(
            valueListenable: _sheetRevision,
            builder: (context, _, child) => IgnorePointer(
              ignoring: widget.interactionsLocked,
              child: ExcludeSemantics(
                excluding: widget.interactionsLocked,
                child: ActivityTicker(
                  active:
                      widget.appForeground && _presentation.any(subagentIsLive),
                  clock:
                      widget.clock ??
                      (widget.now == null ? null : () => widget.now!),
                  builder: (context, now) => Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      HermesSurfaceHeader(
                        // The tasks (maqueta of 08-dic): «Tareas · 1 de 5».
                        title: _tasksOnly
                            ? agentTaskSheetTitle(s, widget.tasks!)
                            : _sheetTitle(s, now),
                        actions: [
                          // The agents' marks and their «⋯» are not the
                          // tasks': the tasks' own sheet has none of them.
                          if (_presentation.isNotEmpty && !_tasksOnly)
                            ExcludeSemantics(
                              child: delegatedSheetIcon(
                                context,
                                _presentation.any(subagentIsLive)
                                    ? DelegatedIconState.running
                                    : _presentation.any(
                                        (a) =>
                                            delegatedChildState(a) ==
                                            DelegatedIconState.failed,
                                      )
                                    ? DelegatedIconState.failed
                                    : DelegatedIconState.done,
                                color: Theme.of(context).hermes.textSecondary,
                              ),
                            ),
                          if ((widget.headerName != null || widget.capsule) &&
                              widget.onStop != null &&
                              _sheetCanStop)
                            TextButton(
                              key: const ValueKey('delegates-stop'),
                              onPressed: widget.onStop,
                              style: TextButton.styleFrom(
                                minimumSize: const Size(48, 48),
                              ),
                              child: Text(s.activityStop),
                            ),
                          if (widget.delegationControl != null &&
                              !_delegationUnsupported &&
                              !_tasksOnly)
                            IconButton(
                              key: _listMoreKey,
                              tooltip: s.cphMore,
                              constraints: const BoxConstraints(
                                minWidth: HermesSpace.tap,
                                minHeight: HermesSpace.tap,
                              ),
                              icon: const Icon(HIcons.more_horiz_rounded),
                              onPressed: _delegationBusy
                                  ? null
                                  : () => unawaited(
                                      _openListDelegationMenu(surfaceContext),
                                    ),
                            ),
                          if (widget.onDismiss != null &&
                              _presentation.isNotEmpty &&
                              !_tasksOnly)
                            IconButton(
                              key: const ValueKey('subagent-group-dismiss'),
                              tooltip: s.sv2CloseHint,
                              constraints: const BoxConstraints(
                                minWidth: HermesSpace.tap,
                                minHeight: HermesSpace.tap,
                              ),
                              icon: const Icon(HIcons.visibility_off_outlined),
                              onPressed: () {
                                widget.onDismiss?.call();
                                Navigator.of(surfaceContext).pop();
                              },
                            ),
                        ],
                      ),
                      if (_tabbed)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                          child: CupertinoSlidingSegmentedControl<int>(
                            key: const ValueKey('delegates-tabs'),
                            groupValue: _activeTab,
                            backgroundColor: Theme.of(
                              context,
                            ).hermes.textPrimary.withValues(alpha: 0.07),
                            thumbColor: Theme.of(
                              context,
                            ).hermes.textPrimary.withValues(alpha: 0.16),
                            children: {
                              for (final tab in _sheetTabs)
                                tab: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 6,
                                    horizontal: 4,
                                  ),
                                  child: Text(
                                    _tabLabel(s, tab),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: Theme.of(
                                        context,
                                      ).hermes.textPrimary,
                                    ),
                                  ),
                                ),
                            },
                            onValueChanged: (tab) {
                              if (tab == null) return;
                              _sheetTab = tab;
                              _sheetRevision.value++;
                            },
                          ),
                        ),
                      // The tasks' bar stays under the title while the
                      // list scrolls (20 tasks scroll inside the sheet).
                      if (_showTasks)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                          child: AgentTaskSheetProgress(tasks: widget.tasks!),
                        ),
                      Flexible(
                        child: ListView(
                          shrinkWrap: true,
                          padding: const EdgeInsets.only(
                            bottom: HermesSpace.x2,
                          ),
                          children: [
                            if (_showTasks)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  14,
                                  0,
                                  14,
                                  8,
                                ),
                                child: AgentTaskSheetList(tasks: widget.tasks!),
                              ),
                            if (_hasAgents && !_tabbed && !_tasksOnly)
                              HermesSurfaceHeader(title: s.subagentPillAgents),
                            if (_showAgents)
                              ..._agentRows(
                                context,
                                now,
                                onPick: (activity) =>
                                    Navigator.of(surfaceContext).pop(activity),
                              ),
                            // Hoja A (the owner, v41): the processes under the
                            // one small label, here as in the pill's sheet.
                            if (_showBackground &&
                                widget.backgroundSectionBuilder != null &&
                                _hasBackground)
                              _BackgroundLabel(
                                key: const ValueKey(
                                  'activity-background-label',
                                ),
                                label: s.activityBackgroundLabel,
                                count: widget.turnSnapshot?.backgroundCount,
                                actions: const [],
                              ),
                            if (_showBackground)
                              if (widget.backgroundSectionBuilder
                                  case final builder?)
                                builder(
                                  context,
                                  () => Navigator.of(surfaceContext).pop(),
                                ),
                            if (widget.headerName == null &&
                                !widget.capsule &&
                                widget.queuedCount > 0 &&
                                widget.queueSectionBuilder != null)
                              widget.queueSectionBuilder!(context),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final picked = widget.headerName != null || widget.capsule
          ? await showHermesSurface<SubagentActivity>(
              context: context,
              coversPage: false,
              // Anchored on the pill itself, centred over it: the card's own
              // box spans the whole width, and a surface anchored on it
              // hung from its left edge (the owner, Fold, 08-dic).
              originRect: _sheetOrigin(),
              surfaceKey: const ValueKey('delegates-sheet'),
              maxWidth: 480,
              builder: panel,
            )
          : await showModalBottomSheet<SubagentActivity>(
              context: context,
              isScrollControlled: true,
              useSafeArea: true,
              showDragHandle: true,
              backgroundColor: HermesChrome.of(Theme.of(context).hermes).opaque,
              constraints: const BoxConstraints(maxWidth: 480),
              builder: panel,
            );
      if (picked != null && mounted) await _openDetail(picked);
    } finally {
      releasePresentation?.call();
      _surfaceOpen = false;
      _tasksOnly = false;
    }
  }

  /// The rows of the agents: those known only by their number, then one
  /// per child, [indent] levels in; a tap [onPick]s it (its detail).
  List<Widget> _agentRows(
    BuildContext context,
    DateTime now, {
    required ValueChanged<SubagentActivity> onPick,
    int indent = 0,
  }) {
    final s = Strings.of(context);
    final levels = subagentNestingLevels(_presentation);
    return [
      if (_genericRowCount > 0)
        Padding(
          padding: const EdgeInsets.all(HermesSpace.x4),
          child: Text(
            '${s.activityAgentCount(_genericRowCount)} · ${s.subagentUiStatusUnconfirmed}',
            style: HermesType.support.copyWith(
              color: Theme.of(context).hermes.textSecondary,
            ),
          ),
        ),
      for (final (index, activity) in _presentation.indexed)
        _SubagentListRow(
          key: ValueKey(activity.key),
          activity: activity,
          absentConfirmed: widget.absentConfirmed.contains(activity.key),
          level: (levels[activity.key] ?? 0) + indent,
          ordinal: _presentation.length > 1 ? index + 1 : null,
          now: now,
          showGoal: _ownerWired,
          record: _records[activity.key.stableId],
          stopping:
              (widget.isInterruptPending?.call(activity) ?? false) ||
              _stopping.contains(activity.key),
          onStop:
              subagentIsLive(activity) &&
                  (widget.canInterrupt?.call(activity) ?? false) &&
                  _stopRequester != null
              ? () => _stopFromList(activity)
              : null,
          onTap: () => onPick(activity),
        ),
    ];
  }

  /// The chat's part of the one pill's sheet (owner, 29 nov): the agent
  /// with «Parar todo», its subagents hanging from it, then «Procesos en
  /// segundo plano» with their own actions. A subagent's row opens its
  /// detail over the chat (the sheet closes first).
  Widget _buildLiveSection(
    BuildContext context,
    VoidCallback close,
  ) => ValueListenableBuilder<int>(
    valueListenable: _sheetRevision,
    builder: (context, _, _) {
      final background = _hasBackground
          ? widget.backgroundSectionBuilder
          : null;
      if (!_hasAgents && background == null) {
        return const SizedBox.shrink();
      }
      final s = Strings.of(context);
      final stop = widget.onStop;
      return IgnorePointer(
        ignoring: widget.interactionsLocked,
        child: ExcludeSemantics(
          excluding: widget.interactionsLocked,
          child: ActivityTicker(
            active: widget.appForeground && _presentation.any(subagentIsLive),
            clock:
                widget.clock ?? (widget.now == null ? null : () => widget.now!),
            builder: (context, now) => Column(
              key: const ValueKey('subagent-panel'),
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ..._agentRows(
                  context,
                  now,
                  indent: 1,
                  onPick: (activity) {
                    close();
                    unawaited(_openDetail(activity));
                  },
                ),
                // Hoja A (el propietario, v41): one small label, «EN SEGUNDO PLANO»,
                // after the agents' cards, with «Parar todo» beside it,
                // instead of the agent's name and a second title.
                _BackgroundLabel(
                  key: const ValueKey('activity-background-label'),
                  label: s.activityBackgroundLabel,
                  count: widget.turnSnapshot?.backgroundCount,
                  actions: [
                    if (stop != null && _sheetCanStop)
                      _StopAllPill(
                        key: const ValueKey('delegates-stop'),
                        label: s.hilOneStopAll,
                        onPressed: stop,
                      ),
                    if (widget.delegationControl != null &&
                        !_delegationUnsupported &&
                        _hasAgents)
                      IconButton(
                        key: _listMoreKey,
                        tooltip: s.cphMore,
                        constraints: const BoxConstraints(
                          minWidth: HermesSpace.tap,
                          minHeight: HermesSpace.tap,
                        ),
                        icon: const Icon(HIcons.more_horiz_rounded),
                        onPressed: _delegationBusy
                            ? null
                            : () => unawaited(_openListDelegationMenu(context)),
                      ),
                    if (widget.onDismiss != null && _presentation.isNotEmpty)
                      IconButton(
                        key: const ValueKey('subagent-group-dismiss'),
                        tooltip: s.sv2CloseHint,
                        constraints: const BoxConstraints(
                          minWidth: HermesSpace.tap,
                          minHeight: HermesSpace.tap,
                        ),
                        icon: const Icon(HIcons.visibility_off_outlined),
                        onPressed: () {
                          widget.onDismiss?.call();
                          close();
                        },
                      ),
                  ],
                ),
                ?background?.call(context, close),
              ],
            ),
          ),
        ),
      );
    },
  );

  final Set<SubagentActivityKey> _stopping = {};

  final GlobalKey _listMoreKey = GlobalKey(debugLabel: 'delegates-more');
  bool _delegationUnsupported = false;
  bool _delegationBusy = false;

  /// «…» of the list, as in the official Background Work sheet: pause or
  /// resume NEW subagents for the whole server.
  Future<void> _openListDelegationMenu(BuildContext surfaceContext) async {
    final control = widget.delegationControl;
    if (control == null || _delegationBusy) return;
    _delegationBusy = true;
    _sheetRevision.value++;
    final outcome = await showDelegationPauseMenu(
      context: surfaceContext,
      anchorKey: _listMoreKey,
      control: control,
      actionKey: const ValueKey('delegates-pause'),
    );
    _delegationBusy = false;
    if (outcome == DelegationPauseOutcome.unsupported) {
      _delegationUnsupported = true;
    }
    if (mounted) _sheetRevision.value++;
  }

  Future<void> _stopFromList(SubagentActivity activity) async {
    if (!_stopping.add(activity.key)) return;
    _sheetRevision.value++;
    try {
      await _stopRequester?.call(activity);
    } finally {
      _stopping.remove(activity.key);
      if (mounted) _sheetRevision.value++;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.live != null) _publishLive();
    final count = SubagentGroupCount.of(
      _presentation,
      genericTotal: widget.safeChildCount.clamp(0, 6),
    );
    final unknown =
        widget.unconfirmed ||
        _presentation.any(
          (a) =>
              a.phase == SubagentActivityPhase.unknown &&
              !widget.absentConfirmed.contains(a.key),
        );
    final starts =
        widget.activities
            .map((a) => a.details.startedAt)
            .whereType<DateTime>()
            .toList()
          ..sort();
    final turn = widget.turnSnapshot;
    final s = Strings.of(context);
    final pending = count.total - count.finished;
    final processes = turn?.backgroundCount ?? 0;
    final waiting = turn?.waitingForUser ?? false;
    final agentsClosed =
        _presentation.isNotEmpty &&
        !widget.activities.any(
          (a) => !widget.closedIds.contains(a.key.stableId),
        );
    _groupHidden =
        widget.hidden ||
        (agentsClosed &&
            processes == 0 &&
            !(turn?.hasRestingWork ?? false) &&
            widget.tasks == null);
    // Threads at work, or only ended ones (to reopen them), keep it too.
    final threads = widget.live?.threads ?? ChatThreadsCount.none;
    final keepsPill =
        widget.queuedCount > 0 || threads.active > 0 || threads.ended > 0;
    final supplemental =
        pending > 0 || processes > 0 || widget.queuedCount > 0 || waiting;
    final label = waiting
        ? s.liveWaitingForUser
        : pending > 0
        ? (widget.queuedCount > 0 || processes > 0
              ? s.activityAgentCount(pending)
              : s.activityWaitingAgents(pending))
        : processes > 0
        ? s.activityProcessCount(processes)
        : s.queuePillCount(widget.queuedCount);
    if (widget.capsule || widget.headerName != null) {
      return DelegatedWorkPill(
        // Over the input it is the one pill (owner, 29 nov): drawn here, by
        // the capsule's rules, in the same frame; never the capsule's face.
        chip: widget.live == null ? null : _chip,
        alsoShown: keepsPill,
        onChipShown: widget.live == null
            ? null
            : (shown) {
                _chipShown = shown;
                _liveShown = shown && !(widget.live?.bandBusy ?? false);
                _publishLive(now: true);
              },
        name: widget.headerName ?? '',
        capsule: widget.capsule && widget.live == null,
        parentTurnEnded: turn != null && !turn.turnActive,
        padding: widget.capsulePadding,
        idle: widget.headerIdle,
        showIdle: widget.headerPriority,
        // A closed group hides its agents, never the chat's queue or its
        // threads at work (the pill then keeps those).
        hidden: _groupHidden && !(widget.live != null && keepsPill),
        tasks: widget.capsule ? widget.tasks : null,
        clock: widget.clock ?? (widget.now == null ? null : () => widget.now!),
        // From the one pill: the threads' sheet when it has threads (with
        // this chat's part), else this chat's own.
        onOpen: widget.live == null ? _openList : _openFromChip,
        snapshot: ActivitySnapshot(
          subagents: widget.activities
              .where((a) => !widget.closedIds.contains(a.key.stableId))
              .toList(),
          subagentGenericCount: widget.safeChildCount,
          subagentsStale: widget.unconfirmed || (turn?.subagentsStale ?? false),
          processes: turn?.processes ?? const [],
          schedules: turn?.schedules ?? const [],
          goal: turn?.goal,
          backgroundStartedAt: turn?.backgroundStartedAt,
          subagentsAbsentConfirmed: widget.absentConfirmed,
          processesStale: turn?.processesStale ?? false,
        ),
      );
    }
    return KeyedSubtree(
      key: const ValueKey('chat-activity-toggle'),
      child: SubagentWorkPill(
        queuedCount: widget.queuedCount,
        processCount: processes,
        agentIcon: true,
        waitingForUser: waiting,
        onStop: widget.onStop,
        showCompletion: false,
        queuePaused: widget.queuePaused,
        onResumeQueue: widget.onResumeQueue,
        statusLabel: label,
        working: pending > 0 || processes > 0 || waiting,
        unconfirmed: unknown && pending > 0,
        count: count,
        showCount: pending > 0,
        startedAt: widget.turnStartedAt ?? starts.firstOrNull,
        clock: widget.clock ?? (widget.now == null ? null : () => widget.now!),
        active: widget.appForeground,
        hidden:
            !supplemental ||
            widget.hidden ||
            (agentsClosed &&
                processes == 0 &&
                widget.queuedCount == 0 &&
                !waiting),
        onTap: () => unawaited(_openList()),
      ),
    );
  }
}

/// The chat's part of the one pill's sheet, while it is shown: the card
/// keeps it up to date and holds the detail lease meanwhile.
class _LiveWorkSection extends StatefulWidget {
  const _LiveWorkSection({required this.owner, required this.close});

  final _SubagentActivityCardState owner;
  final VoidCallback close;

  @override
  State<_LiveWorkSection> createState() => _LiveWorkSectionState();
}

class _LiveWorkSectionState extends State<_LiveWorkSection> {
  late final VoidCallback _release;

  @override
  void initState() {
    super.initState();
    _release = widget.owner._attachLive();
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.owner.mounted
      ? widget.owner._buildLiveSection(context, widget.close)
      : const SizedBox.shrink();
}

/// How deep each child sits under another child of the same list, by
/// `parent_id` → `subagent_id` (0 = a direct child of the chat's agent).
/// Capped so a long chain stays readable; cycles and unknown parents count 0.
Map<SubagentActivityKey, int> subagentNestingLevels(
  List<SubagentActivity> activities,
) {
  final byId = <String, SubagentActivity>{
    for (final a in activities)
      if (a.subagentId != null) a.subagentId!: a,
  };
  final levels = <SubagentActivityKey, int>{};
  for (final activity in activities) {
    var level = 0;
    var parent = activity.details.parentId;
    final seen = <String>{?activity.subagentId};
    while (parent != null && level < 3 && seen.add(parent)) {
      final up = byId[parent];
      if (up == null) break;
      level++;
      parent = up.details.parentId;
    }
    if (level > 0) levels[activity.key] = level;
  }
  return levels;
}

class _SubagentListRow extends StatelessWidget {
  final SubagentActivity activity;

  /// Confirmed not active by this binding's fenced roster.
  final bool absentConfirmed;
  final int level;
  final DateTime now;
  final bool showGoal;
  final int? ordinal;
  final bool stopping;
  final VoidCallback onTap;
  final VoidCallback? onStop;

  /// What the finished child did, read back when its row came bare: the
  /// goal, the model and the duration the row itself does not carry.
  final SubagentFinishedRecord? record;

  const _SubagentListRow({
    required this.activity,
    this.absentConfirmed = false,
    this.level = 0,
    required this.now,
    required this.showGoal,
    this.record,
    this.ordinal,
    required this.stopping,
    required this.onTap,
    this.onStop,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    // Confirmed not active (the phase stays unknown): the row says the same
    // as the capsule, «No activo · Resultado final no disponible».
    final status = absentConfirmed
        ? (
            label:
                '${s.subagentUiStatusNotActive(1)} · '
                '${s.subagentUiResultUnavailable}',
            tone: HermesStatusTone.neutral,
          )
        : subagentIsLive(activity) &&
              activity.phase != SubagentActivityPhase.unknown &&
              !stopping
        ? (label: s.subagentPillWorking, tone: HermesStatusTone.active)
        : subagentHumanStatus(s, activity, stopping: stopping);
    final recordSeconds = record?.durationSeconds;
    final elapsed =
        subagentElapsed(activity, now) ??
        (activity.isTerminal &&
                recordSeconds != null &&
                recordSeconds.isFinite &&
                recordSeconds >= 0 &&
                recordSeconds < const Duration(days: 1).inSeconds
            ? Duration(milliseconds: (recordSeconds * 1000).round())
            : null);
    final ownGoal = activity.goalPreview?.trim().isNotEmpty ?? false;
    // A bare finished row borrows its goal from the record: its first line,
    // as plain text (it is agent Markdown), masked and ellipsized.
    final borrowed = showGoal && !ownGoal ? record?.goal : null;
    final recordGoal = borrowed == null
        ? null
        : maskedGoalLine(plainPreview(borrowed.split('\n').first), max: 90);
    final title = showGoal
        ? recordGoal ?? subagentTitle(s, activity, maxChars: 90)
        : ordinal == null
        ? s.subagentUiRowTitle
        : '${s.subagentUiRowTitle} $ordinal';
    String? filled(String? value) =>
        value == null || value.trim().isEmpty ? null : value.trim();
    final model = filled(activity.details.model) ?? filled(record?.model);
    // A finished row is one line, as in the official sheet: «Terminado ·
    // 0:35 · modelo». A working one keeps its model above its state.
    final meta = [
      if (elapsed != null) formatTurnElapsed(elapsed),
      if (model != null && activity.isTerminal) model,
    ];
    // «Con descripción» (the approved video): the public goal's first line,
    // masked; the title is the generic name only when the goal is not it.
    final description = maskedGoalLine(activity.details.goalPreview);
    return Semantics(
      container: true,
      child: InkWell(
        key: ValueKey('subagent-row-${activity.key.stableId}'),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: HermesSpace.tap),
          child: Padding(
            padding: EdgeInsets.only(
              left: HermesSpace.rowH + level * HermesSpace.x4,
              right: HermesSpace.rowH,
              top: HermesSpace.x2,
              bottom: HermesSpace.x2,
            ),
            child: Row(
              children: [
                ExcludeSemantics(
                  child: delegatedChildIcon(
                    context,
                    delegatedChildState(activity),
                    // One quiet ink for every row; only a failure tints.
                    color: delegatedIconInk(
                      colors,
                      delegatedChildState(activity),
                    ),
                    size: 18,
                  ),
                ),
                const SizedBox(width: HermesSpace.x2),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        key: ValueKey(
                          'subagent-row-title-${activity.key.stableId}',
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: HermesType.body.copyWith(
                          color: colors.textPrimary,
                        ),
                      ),
                      if (!showGoal && description != null)
                        Text(
                          description,
                          key: ValueKey(
                            'subagent-row-description-${activity.key.stableId}',
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: HermesType.support.copyWith(
                            color: colors.textSecondary,
                          ),
                        ),
                      const SizedBox(height: HermesSpace.x1),
                      if (model != null && !activity.isTerminal)
                        Text(
                          model,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: HermesType.support.copyWith(
                            color: colors.textSecondary,
                          ),
                        ),
                      HermesStatusText(
                        key: ValueKey(
                          'subagent-row-status-${activity.key.stableId}',
                        ),
                        label: status.label,
                        tone: status.tone,
                        meta: meta.isEmpty ? null : meta.join(' · '),
                        maxLines: absentConfirmed ? 3 : 1,
                      ),
                    ],
                  ),
                ),
                if (onStop != null)
                  // Hoja v58: the sheet's one stop.
                  HermesStopCircle(
                    key: ValueKey('subagent-stop-${activity.key.stableId}'),
                    label: s.subagentUiStop,
                    onPressed: stopping ? null : onStop,
                  ),
                Icon(
                  HIcons.chevron_right_rounded,
                  size: 20,
                  color: colors.textDisabled,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Read-only projection of a durable delegation completion marker, in the
/// group's own look (the number-only mode of work pill: no faces,
/// no unfolding), so a reloaded chat shows the same «Subagentes · n/N» as a
/// live one. The chat paints it only when no live group covers the marker.
/// No callbacks, no identifiers, no payloads.
class SubagentCompletionCard extends StatelessWidget {
  final SubagentCompletionCardData data;

  /// Opens the finished subagents (list → detail). Null keeps the card plain.
  final VoidCallback? onTap;

  /// The children are being looked up after the tap.
  final bool busy;

  const SubagentCompletionCard({
    super.key,
    required this.data,
    this.onTap,
    this.busy = false,
  });

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final completed = data.completedCount ?? 0;
    final failed = data.failedCount ?? 0;
    final total =
        data.taskCount ?? (completed + failed == 0 ? 0 : completed + failed);
    final duration = data.durationSeconds;
    final meta = [
      if (duration != null &&
          duration.isFinite &&
          duration >= 0 &&
          duration < const Duration(days: 1).inSeconds)
        formatTurnElapsed(Duration(milliseconds: (duration * 1000).round())),
    ];
    final known = data.completedCount != null || data.failedCount != null;
    final what = [
      if (failed > 0) s.subagentActivityAggregateFailed(failed),
      if (data.completedCount != null && (completed > 0 || failed == 0))
        s.subagentActivityAggregateCompleted(completed),
      if (!known) s.subagentActivityUnknown,
    ];
    final colors = Theme.of(context).hermes;
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          total == 0
              ? s.subagentActivityTitle
              : s.subFTitle(completed + failed, total),
          style: HermesType.support.copyWith(color: colors.textSecondary),
        ),
        Text(
          [...what, ...meta].join(' · '),
          style: HermesType.support.copyWith(color: colors.textSecondary),
        ),
      ],
    );
    final tap = onTap;
    if (tap == null) {
      return Padding(
        key: const ValueKey('subagent-completion-group'),
        padding: const EdgeInsets.symmetric(vertical: HermesSpace.x2),
        child: text,
      );
    }
    return Padding(
      key: const ValueKey('subagent-completion-group'),
      padding: const EdgeInsets.symmetric(vertical: HermesSpace.x2),
      child: Semantics(
        button: true,
        child: Material(
          color: HermesChrome.of(colors).fill,
          shape: const StadiumBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: const ValueKey('subagent-completion-open'),
            onTap: busy ? null : tap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: HermesSpace.tap),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: HermesSpace.x4,
                  vertical: HermesSpace.x2,
                ),
                child: Row(
                  children: [
                    Expanded(child: text),
                    if (busy)
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    else
                      Icon(
                        HIcons.chevron_right_rounded,
                        size: 20,
                        color: colors.textDisabled,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The sheet's one label (hoja A, v41): small capitals in the secondary
/// ink, the same caption size as today, with its actions at the end.
class _BackgroundLabel extends StatelessWidget {
  const _BackgroundLabel({
    required this.label,
    required this.actions,
    this.count,
    super.key,
  });

  final String label;
  final List<Widget> actions;

  /// How many are in the group (hoja v58: «EN SEGUNDO PLANO · 2»).
  final int? count;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    // When actions sit in the row, their 48 dp transparent touch target
    // already wraps a 30 dp drawing with 9 dp of air above and below, so x1
    // (4 dp) below leaves 13 dp (~12 dp) before the list without inflating
    // the row. Without actions, x3 (12 dp) keeps the same air under the label.
    final hasActions = actions.isNotEmpty;
    final endsWithPill = hasActions && actions.last is _StopAllPill;
    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(
        HermesSpace.x4,
        hasActions ? 0 : HermesSpace.x2,
        endsWithPill || !hasActions ? HermesSpace.x4 : HermesSpace.x2,
        hasActions ? HermesSpace.x1 : HermesSpace.x3,
      ),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                [
                  label.toUpperCase(),
                  if ((count ?? 0) > 0) '$count',
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: HermesType.caption.copyWith(color: colors.textSecondary),
              ),
            ),
          ),
          ...actions,
        ],
      ),
    );
  }
}

/// «Parar todo» (hoja A, v41 / v71): a slim red pill (30 dp drawn, as
/// [ChatStatusPill]) inside a transparent 48 dp touch target.
class _StopAllPill extends StatelessWidget {
  const _StopAllPill({required this.label, required this.onPressed, super.key});

  final String label;
  final VoidCallback onPressed;

  /// The error ink's alpha behind the pill's words.
  static const double tint = 0.16;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final visible = ChatStatusPill.visibleHeight(
      MediaQuery.textScalerOf(context),
    );
    return TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        minimumSize: Size(HermesSpace.tap, visible),
        tapTargetSize: MaterialTapTargetSize.padded,
        visualDensity: VisualDensity.standard,
        padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x3),
        shape: const StadiumBorder(),
        backgroundColor: colors.error.withValues(alpha: tint),
        foregroundColor: colors.error,
        textStyle: (Theme.of(context).textTheme.labelLarge ?? const TextStyle())
            .merge(ChatStatusPill.labelStyle)
            .copyWith(fontWeight: FontWeight.w600, letterSpacing: 0),
      ),
      child: Text(label, maxLines: 1),
    );
  }
}
