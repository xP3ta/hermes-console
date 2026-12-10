// One Hilo on screen: its `Work` (the feed's row, completed with `work.get`
// for the brief and each step's tasks) and an [AgentThreadController] for each
// of its agents, over the same client. Writes go through the feed, so every
// list sees them.
//
// Sessions are opened lazily (PROTOCOL §10.19, «Concurrencia»: a socket has at
// most 32 requests in flight and `session.resume` runs two at a time): the
// agents of the team are opened, at most [WorkThreadController.maxResuming]
// loading at once and the rest queued; a helper only when the owner opens it
// or when it waits for an answer. Live changes of the agents reach the screen
// batched ([live]).
library;

import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../../agent_thread_controller.dart';
import '../../console_agents_client.dart';
import '../../console_agents_errors.dart';
import '../../console_agents_models.dart';
import '../../console_agents_work_client.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import '../../../theme/pacing.dart';
import 'work_turns.dart';

class WorkThreadController extends ChangeNotifier {
  WorkThreadController({required this.feed, required this.workId}) {
    feed.addListener(_onFeed);
    _onFeed();
  }

  final WorkFeed feed;
  final String workId;

  /// The least time between two `work.get` asked by live changes.
  static const Duration detailGap = Duration(seconds: 2);

  /// Sessions that may be loading (`session.resume` + history) at once; the
  /// others wait their turn (the plugin asks for ~8 at most).
  static const int maxResuming = 8;

  /// The most often [live] is bumped while agents stream.
  static const Duration liveEvery = HermesPacing.liveText;

  Work? _detail;
  final Map<String, AgentThreadController> _threads = {};
  final Map<String, AgentSession> _infos = {};
  bool _loading = false;
  bool _asked = false;
  bool _gone = false;
  Object? _error;
  int _detailRev = -1;
  Timer? _detailTimer;
  bool _wantTasks = false;
  bool _disposed = false;

  /// Sessions to open, in order; [ensureThread] puts one first.
  final ListQueue<String> _queue = ListQueue<String>();
  Timer? _liveTimer;
  bool _liveDirty = false;

  /// Bumped by anything an agent's session says; live-scroll followers listen
  /// to it while streaming.
  final ValueNotifier<int> live = ValueNotifier<int>(0);

  /// Bumped only on structural changes (work updates, sessions opened, new
  /// items/steps/helpers/turn transitions) so [WorkTimeline] does not rebuild
  /// the full list or recompute helper trees on streaming deltas (PERF-03).
  final ValueNotifier<int> structure = ValueNotifier<int>(0);

  /// The thread as known now; null until it has been read.
  Work? get work {
    final row = feed.work(workId);
    final detail = _detail;
    if (row == null) return detail;
    if (detail != null && detail.rev > row.rev) return detail;
    return row.keepingDetail(detail);
  }

  bool get loading => _loading && work == null;
  bool get gone => _gone && work == null;
  Object? get error => _error;
  bool get readOnly => feed.readOnly;

  AgentThreadController? threadFor(String? session) =>
      session == null ? null : _threads[session];

  Iterable<MapEntry<String, AgentThreadController>> get threads =>
      _threads.entries;

  /// Each agent's turns as last cut: only the agent that changed is cut
  /// again while they stream (security review finding 13).
  final WorkTurnsCache _turns = WorkTurnsCache();
  int _turnsStructureVersion = -1;
  int _turnsLiveVersion = -1;
  List<WorkTurn> _cachedTurns = const [];

  /// The turns of every agent, in one order (memoized per structural/live
  /// revision).
  List<WorkTurn> get turns {
    final structVer = structure.value;
    final liveVer = live.value;
    if (_turnsStructureVersion == structVer && _turnsLiveVersion == liveVer) {
      return _cachedTurns;
    }
    _turnsStructureVersion = structVer;
    _turnsLiveVersion = liveVer;
    return _cachedTurns = List<WorkTurn>.unmodifiable(
      _turns.turnsOf([
        for (final MapEntry(key: session, value: thread) in _threads.entries)
          (
            session: session,
            revision: thread.revision,
            running: thread.running,
            streaming: thread.streamingText,
            items: () => thread.items,
          ),
      ]),
    );
  }

  /// Open permission cards of every agent, with the session that asked.
  List<({String session, AgentApprovalRequest request})> get approvals => [
    for (final entry in _threads.entries)
      for (final request in entry.value.openApprovals)
        (session: entry.key, request: request),
  ];

  /// Nothing of the thread has been read yet. An agent that is still loading
  /// (one just added, one waiting its turn) never hides what the others said.
  bool get historyLoading =>
      _threads.isNotEmpty &&
      _threads.values.every((t) => t.items.isEmpty) &&
      _threads.values.any((t) => t.loading);

  /// Sessions opened and loading now.
  int get resuming => _threads.values.where((t) => t.loading).length;

  /// Sessions waiting to be opened.
  int get queued => _queue.length;

  int _liveSubagentsVersion = -1;
  Map<String, WorkSubagent> _cachedLiveSubagents = const {};

  /// Helpers of every agent seen live, by id (memoized per structural
  /// revision — PERF-03).
  Map<String, WorkSubagent> get liveSubagents {
    final version = structure.value;
    if (_liveSubagentsVersion == version) return _cachedLiveSubagents;
    _liveSubagentsVersion = version;
    return _cachedLiveSubagents = Map<String, WorkSubagent>.unmodifiable({
      for (final thread in _threads.values)
        for (final sub in thread.subagents) sub.id: sub,
    });
  }

  /// Opens [session] now if it is an agent or helper of the thread (the
  /// owner opened its conversation). It goes ahead of the queue; an owner's
  /// tap is never kept waiting.
  AgentThreadController? ensureThread(String session) {
    final known = _threads[session];
    if (known != null) return known;
    final work = this.work;
    final client = feed.client;
    if (work == null || client == null || _disposed) return null;
    _queue.remove(session);
    final opened = _openOne(client, work, session);
    if (opened != null) {
      notifyListeners();
      structure.value++;
      live.value++;
    }
    return opened;
  }

  /// The step detail is open: keep the tasks fresh.
  set wantTasks(bool value) {
    if (_wantTasks == value) return;
    _wantTasks = value;
    if (value) _scheduleDetail(Duration.zero);
  }

  void _onFeed() {
    if (_disposed) return;
    if (!_asked && feed.client != null && feed.state == WorkFeedState.ready) {
      _asked = true;
      unawaited(load());
    }
    final row = feed.work(workId);
    if (row != null) {
      _openSessions(row);
      _followActive(row);
      final newAgent = row.agents.any(
        (a) => a.session != null && !_infos.containsKey(a.session),
      );
      if (_detailRev >= 0 && row.rev > _detailRev && (_wantTasks || newAgent)) {
        _scheduleDetail(detailGap);
      }
    }
    structure.value++;
    notifyListeners();
  }

  void _scheduleDetail(Duration after) {
    if (_detailTimer != null || !_asked) return;
    _detailTimer = Timer(after, () {
      _detailTimer = null;
      unawaited(load());
    });
  }

  /// `work.get`: the brief, each step's tasks and the agents' sessions.
  /// [refreshChanges] asks the server to count the changes again.
  Future<void> load({bool refreshChanges = false}) async {
    final client = feed.client;
    if (client == null || _disposed) {
      _asked = false;
      return;
    }
    _loading = true;
    _error = null;
    notifyListeners();
    try {
      final answer = await client.getWork(
        workId,
        refreshChanges: refreshChanges,
      );
      if (_disposed) return;
      _detail = answer.work;
      _detailRev = answer.work.rev;
      _gone = false;
      for (final session in answer.sessions) {
        _infos[session.id] = session;
      }
      feed.apply(answer.work);
      _openSessions(answer.work);
      _followActive(answer.work);
    } on ConsoleAgentsRpcException catch (error) {
      if (_disposed) return;
      if (error.reason == ConsoleAgentsRpcReason.notFound) {
        _gone = true;
        _detail = null;
      } else {
        _error = error;
      }
    } on Object catch (error) {
      if (_disposed) return;
      _error = error;
    }
    _loading = false;
    structure.value++;
    notifyListeners();
  }

  /// Queues the sessions the thread shows by itself: the team, and a helper
  /// only while it waits for the owner (its card must be answerable here).
  void _openSessions(Work work) {
    for (final agent in work.agents) {
      final id = agent.session;
      if (id == null || _threads.containsKey(id) || _queue.contains(id)) {
        continue;
      }
      if (agent.isHelper && !agent.waiting) continue;
      _queue.add(id);
    }
    _pump(work);
  }

  /// Opens queued sessions while fewer than [maxResuming] are loading.
  void _pump([Work? known]) {
    if (_disposed || _queue.isEmpty) return;
    final work = known ?? this.work;
    final client = feed.client;
    if (work == null || client == null) return;
    var loading = resuming;
    while (_queue.isNotEmpty && loading < maxResuming) {
      final id = _queue.removeFirst();
      if (_threads.containsKey(id)) continue;
      if (_openOne(client, work, id) != null) loading++;
    }
  }

  AgentThreadController? _openOne(
    ConsoleAgentsClient client,
    Work work,
    String id,
  ) {
    final agent = work.agentForSession(id);
    final info =
        _infos[id] ??
        (agent == null
            ? null
            : AgentSession.fromJson({
                'id': id,
                'agent': agent.agent,
                'cwd': work.gitPath,
                'state': 'idle',
              }));
    if (info == null) return null;
    final thread = _open(client, info);
    _threads[id] = thread;
    return thread;
  }

  AgentThreadController _open(ConsoleAgentsClient client, AgentSession info) =>
      AgentThreadController.open(
          client,
          info,
          historyOnly: !_active(work, info.id),
        )
        ..addListener(_onThread)
        ..liveListenable.addListener(_onThreadLive);

  /// An agent of [work] working or waiting now, or whose process is up.
  /// Only those are resumed: `session.resume` starts an agent that is not
  /// running, so viewing a finished, stopped or undone thread reads the
  /// stored history instead (desktop integration, plugin 7b0c5d3). Resuming
  /// one whose process is up starts nothing (it only follows it), and an
  /// agent that joins later (the reviewer) is followed from its start: its
  /// turn may begin and end between two batched notices of the feed, which
  /// then never shows it `running` (Android integration H9).
  static bool _active(Work? work, String session) {
    final agent = work?.agentForSession(session);
    if (agent == null) return false;
    return agent.running ||
        agent.waiting ||
        switch (agent.state) {
          AgentSessionState.starting ||
          AgentSessionState.idle ||
          AgentSessionState.running => true,
          _ => false,
        };
  }

  /// Resumes the opened sessions whose agent became active.
  void _followActive(Work work) {
    for (final entry in _threads.entries) {
      if (!entry.value.following && _active(work, entry.key)) {
        entry.value.follow();
      }
    }
  }

  void _onThread() {
    if (_disposed) return;
    // A session that finished loading frees a place for the next.
    if (_queue.isNotEmpty) _pump();
    structure.value++;
    _bumpLive();
  }

  void _onThreadLive() {
    if (_disposed) return;
    _bumpLive();
  }

  /// [live] at once, then at most once per [liveEvery] while it streams.
  void _bumpLive() {
    if (_liveTimer != null) {
      _liveDirty = true;
      return;
    }
    live.value++;
    _liveTimer = Timer(liveEvery, () {
      _liveTimer = null;
      if (_liveDirty && !_disposed) {
        _liveDirty = false;
        _bumpLive();
      }
    });
  }

  /// Sends to [session] (an agent of the thread, or a helper's
  /// `subagent_id`). [now] asks to correct the turn in progress; the answer
  /// says how it was delivered. [attachments] are ids already uploaded
  /// (§10.19); the text may then be empty.
  Future<WorkDelivery> send(
    String text, {
    required String session,
    required bool now,
    List<String>? attachments,
  }) async {
    final id = 'w${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
    // What the agent answers must arrive here: the owner writing is when a
    // finished thread's agent starts again.
    _threads[session]?.follow();
    final result = await feed.run(
      (client) => client.sendToWork(
        workId,
        text,
        to: session,
        now: now,
        clientId: id,
        attachments: attachments,
      ),
    );
    return result.delivered;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _detailTimer?.cancel();
    _liveTimer?.cancel();
    _queue.clear();
    feed.removeListener(_onFeed);
    for (final thread in _threads.values) {
      thread.removeListener(_onThread);
      thread.liveListenable.removeListener(_onThreadLive);
      thread.dispose();
    }
    _threads.clear();
    structure.dispose();
    live.dispose();
    super.dispose();
  }
}
