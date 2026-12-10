// State of one Console Agents thread (plan §3.2 lane A,
// `agent_thread_controller.dart`; PROTOCOL §4 and §5).
//
// Ordering rules:
// - Events apply in `seq` order; one with `seq ≤` the last applied is
//   dropped (resume results and live frames overlap, §5).
// - While `session.resume` / `session.history` / `session.create` is in
//   flight, live events of the session are buffered and applied after the
//   result. Otherwise a live frame would move the last `seq` past the rows
//   the result is about to bring, and those rows would be dropped.
// - `session.gap` never moves the last `seq`: it asks `session.history`
//   from the last applied one, looping on `more`.
// - Every new socket (client generation) → `session.resume {after_seq}`;
//   `open_approvals` then replaces the open cards, because only that
//   snapshot knows about answers given while this phone was away.
// - `delta` builds [streamingText] live only (deltas are not stored); a
//   `message` replaces it. After a reconnect the partial text is dropped:
//   the deltas in between are lost and the final `message` brings it all.
// - `tool.end` comes with `name:""`: the step keeps the name of its
//   `tool.start`, found by `tool_id`.
//
// Sends:
// - Each bubble gets an id (`session.send.id`) that comes back in
//   `user.message`. A socket lost mid-send makes the bubble [uncertain]; no
//   automatic resend. The next resume settles it: echo seen → sent, else
//   → not sent, and the person may retry.
// - `rate_limited` is retried by the client (not executed); what still fails
//   is not sent.
//
// Approvals only offer «once» and «deny» ([AgentApprovalChoice]). The socket
// that answers gets `{}`, not `approval.answered` (that goes to the others),
// so the card closes on the answer.
//
// Nothing is persisted (D6): the thread lives in this object only.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../models/activity_snapshot.dart';
import '../theme/pacing.dart';
import 'agent_timeline.dart';
import 'console_agents_client.dart';
import 'console_agents_errors.dart';
import 'console_agents_models.dart';
import 'console_agents_work_models.dart';

class AgentThreadController extends ChangeNotifier {
  AgentThreadController._(this._client, AgentSession session)
    : _session = session;

  /// Opens an existing thread: subscribes this socket and loads it with
  /// `session.resume {after_seq: 0}` (then `session.history` while `more`).
  /// On a read-only client, `session.history` only (see [_syncOnce]).
  ///
  /// [historyOnly]: only the stored history is read (`session.history`), no
  /// `session.resume`, which starts an agent that is not running: viewing a
  /// finished thread must not fill the server's live slots. [follow] (or a
  /// send) subscribes when the agent becomes active.
  factory AgentThreadController.open(
    ConsoleAgentsClient client,
    AgentSession session, {
    bool historyOnly = false,
  }) {
    final controller = AgentThreadController._(client, session);
    controller._historyOnly = historyOnly;
    controller._attach();
    controller._loading = true;
    controller._onStatus();
    return controller;
  }

  /// `session.create`, then the same state as [open]. Live events of the new
  /// session that arrive before the answer are kept and merged by `seq`.
  static Future<AgentThreadController> create(
    ConsoleAgentsClient client, {
    required String agent,
    required String cwd,
    String? title,
    String? account,
  }) async {
    final early = <AgentEvent>[];
    // Live frames have no `ts`: they are stamped when they arrive (see
    // [_apply]).
    final earlySub = client.events.listen(
      (e) => early.add(
        e.ts > 0 ? e : e.at(DateTime.now().millisecondsSinceEpoch / 1000),
      ),
    );
    final ({AgentSession session, List<AgentEvent> events}) created;
    try {
      created = await client.createSession(
        agent: agent,
        cwd: cwd,
        title: title,
        account: account,
      );
    } catch (_) {
      await earlySub.cancel();
      rethrow;
    }
    final controller = AgentThreadController._(client, created.session);
    // Creating it was this screen's follow (§10.19): detach only that one.
    controller._subscription = client.takeCreatedFollow(created.session.id);
    // Buffer from now on, then stop the early listener: no frame can fall
    // between the two.
    controller._syncDepth++;
    controller._attach();
    await earlySub.cancel();
    controller._syncedGeneration = client.status.value.generation;
    controller._applyBatch(created.events);
    controller._applyBatch([
      for (final e in early)
        if (e.sessionId == created.session.id) e,
    ]);
    controller._syncDepth--;
    controller._flushBuffer();
    controller.notifyListeners();
    unawaited(controller._readRules());
    return controller;
  }

  final ConsoleAgentsClient _client;
  AgentSession _session;
  StreamSubscription<AgentEvent>? _eventsSub;
  bool _disposed = false;

  /// Upper bound of `session.history` pages read in one go. A page may carry
  /// fewer rows than asked, with `more:true` (the server keeps it under about
  /// 4 MiB), so this counts pages generously: a thread holds at most 20 000
  /// rows and every page followed must bring at least one new row.
  static const int maxHistoryPages = 20000;

  // ------------------------------------------------------------------ state

  final List<AgentTimelineItem> _items = [];
  final Map<String, int> _toolIndex = {};
  final LinkedHashMap<String, AgentApprovalRequest> _approvals =
      LinkedHashMap();
  final Set<String> _answering = {};
  List<AgentModelOption> _models = const [];
  List<AgentSlashCommand> _commands = const [];
  String _streaming = '';
  String? _thinkingKey;
  bool _running = false;

  /// L5 «Continuar tras reinicio»: the `seq` of the `turn.start` in hand
  /// ([_openTurn]), whether an approval of it expired, and the turn that
  /// ended with nobody stopping it ([cutTurn]).
  int? _openTurn;
  bool _expiredInTurn = false;
  int? _cutTurn;
  bool _loading = false;
  Object? _loadError;
  Object? _lastError;
  int _lastSeq = 0;
  double _lastTs = 0;
  int _seqLessCounter = 0;
  List<WorkTask> _plan = const [];
  final Map<String, String> _toolOutput = {};

  /// The helpers of this agent seen in its stream (`subagent.*`, §10.17), by
  /// id, in the order they appeared. A thread's own list (`Work.subagents`)
  /// is the reference; this keeps a live row between two `work.changed`.
  final LinkedHashMap<String, WorkSubagent> _subagents = LinkedHashMap();

  /// The tools each helper used (`subagent.tool`), by helper id, oldest
  /// first; at most [maxSubagentSteps] each (the oldest go first).
  final Map<String, List<WorkSubagentStep>> _subagentSteps = {};

  /// This controller's own follow of the session (§10.19), from its last
  /// `session.resume`; null when it joined another screen's.
  String? _subscription;

  /// This controller's last `session.resume`, to tell it from another
  /// screen's in [ConsoleAgentsClient.followOf].
  Future<AgentResumeResult>? _ownResume;
  AgentSessionUsage? _usage;

  AgentSession get session => _session;
  List<AgentTimelineItem> get items => List.unmodifiable(_items);
  List<AgentApprovalRequest> get openApprovals =>
      List.unmodifiable(_approvals.values);
  bool isAnswering(String requestId) => _answering.contains(requestId);
  List<AgentModelOption> get models => _models;
  List<AgentSlashCommand> get commands => _commands;

  /// Text of the answer being written (from `delta`), empty when none.
  String get streamingText => _streaming;

  final ValueNotifier<String> _streamingNotifier = ValueNotifier('');

  /// Live streaming text of the active answer, updated on throttled `delta`
  /// ticks without triggering full-screen [notifyListeners] rebuilds (PERF-02).
  ValueListenable<String> get streamingListenable => _streamingNotifier;

  final ValueNotifier<int> _liveOutputRevision = ValueNotifier(0);

  /// Bumped on throttled `delta` and `tool.output` ticks for live observers
  /// that do not need structural list rebuilds (PERF-02).
  ValueListenable<int> get liveListenable => _liveOutputRevision;

  /// The agent's own plan, from its last `plan` event; empty when it
  /// publishes none.
  List<WorkTask> get plan => _plan;

  /// The live output of a tool step (`tool.output`, not stored on the
  /// server), by [AgentStepItem.key]; its last [maxToolOutput] characters.
  String? toolOutput(String stepKey) => _toolOutput[stepKey];

  /// The last `usage` the agent published for this session.
  AgentSessionUsage? get usage => _usage;

  /// Helpers seen live in this agent's stream, oldest first.
  List<WorkSubagent> get subagents => List.unmodifiable(_subagents.values);

  /// The tools helper [id] was seen using in this agent's stream (live, or
  /// read back with its history), oldest first. Empty when none was seen.
  List<WorkSubagentStep> subagentSteps(String id) =>
      List.unmodifiable(_subagentSteps[id] ?? const <WorkSubagentStep>[]);

  static const int maxSubagentSteps = 200;

  /// The follow this controller holds, if the server gives one.
  String? get subscription => _subscription;

  static const int maxToolOutput = 6000;

  /// Live text arrives many times a second; the screen is told at most once
  /// per [liveNotifyInterval] (the first chunk at once).
  static const Duration liveNotifyInterval = HermesPacing.liveText;
  Timer? _liveTimer;
  bool _liveDirty = false;

  int _revision = 0;

  /// Grows with every change of what this controller shows (its items,
  /// what is being written, whether it runs): a view that cut its turns at
  /// one revision can keep them while it is the same (Hilos, security
  /// review finding 13).
  int get revision => _revision;

  @override
  void notifyListeners() {
    _revision++;
    if (!_disposed && _streamingNotifier.value != _streaming) {
      _streamingNotifier.value = _streaming;
    }
    super.notifyListeners();
  }

  void _notifyLive() {
    if (_liveTimer != null) {
      _liveDirty = true;
      return;
    }
    if (!_disposed) {
      _revision++;
      if (_streamingNotifier.value != _streaming) {
        _streamingNotifier.value = _streaming;
      }
      _liveOutputRevision.value++;
    }
    _liveTimer = Timer(liveNotifyInterval, () {
      _liveTimer = null;
      if (_liveDirty && !_disposed) {
        _liveDirty = false;
        _notifyLive();
      }
    });
  }

  /// A turn is in progress (`turn.start` … `turn.end`, or `running` in the
  /// resume result).
  bool get running => _running;

  /// The `seq` of the last turn's `turn.start` when that turn was cut with
  /// nobody stopping it: still open with no agent running (the service
  /// restarted under it and only marked the session stopped), or ended
  /// `interrupted` without `stopped` and with no approval left to expire.
  /// Null when it ended otherwise, the owner stopped it, or the owner
  /// wrote since (L5).
  int? get cutTurn => _running ? null : _cutTurn;

  /// First load in progress.
  bool get loading => _loading;

  /// Why the last load/resume failed (cleared by the next success).
  Object? get loadError => _loadError;

  /// The server runs as many agents as it allows and none could be stopped to
  /// make room (PROTOCOL §9.7): closing or deleting a session frees one.
  bool get limitReached => _limitReached;

  /// What the agent's own rules allow runs without a card (PROTOCOL §9.8),
  /// and the permission mode is not «Everything», where nothing asks anyway.
  bool get preapprovedRules => _preapprovedRules;

  /// The last action that failed (stop, model, approval, rename…); the
  /// screen shows it once and calls [clearError].
  Object? get lastError => _lastError;

  int get lastSeq => _lastSeq;
  ConsoleAgentsClient get client => _client;

  void clearError() {
    if (_lastError == null) return;
    _lastError = null;
    notifyListeners();
  }

  // ------------------------------------------------------- events and sync

  int _syncDepth = 0;
  bool _syncRunning = false;
  bool _resyncWanted = false;
  bool _gapWanted = false;
  int _syncedGeneration = -1;

  /// The last `session.resume` was refused (or answered `limit`): this socket
  /// is not subscribed to the thread (only `session.create` and
  /// `session.resume` subscribe it).
  bool _resumeRefused = false;

  /// The last resume or send was answered `limit`.
  bool _limitReached = false;

  /// Reads the stored history and does not resume until [follow].
  bool _historyOnly = false;

  /// Whether this controller resumes (follows live) rather than only reading
  /// the stored history.
  bool get following => !_historyOnly;

  /// The agent became active (or the owner writes to it): resume, so what
  /// it does from now on arrives here; what came meanwhile is read by seq.
  void follow() {
    if (!_historyOnly || _disposed) return;
    _historyOnly = false;
    if (_client.status.value.ready) unawaited(_sync(resume: true));
  }

  bool _preapprovedRules = false;
  int _rulesAsked = 0;

  /// Read after a sync and whenever the agent starts or stops (a change of
  /// mode stops it). A server that cannot say leaves what is shown.
  Future<void> _readRules() async {
    if (_disposed || !_client.status.value.ready) return;
    final asked = ++_rulesAsked;
    try {
      final agents = await _client.listAgents();
      var rules = agents.any(
        (a) => a.id == _session.agent && a.preapprovedRules,
      );
      if (rules) {
        final settings = await _client.getSettings();
        rules = settings.permissions != AgentPermissions.full;
      }
      if (_disposed || asked != _rulesAsked || rules == _preapprovedRules) {
        return;
      }
      _preapprovedRules = rules;
      notifyListeners();
    } on Object {
      // Nobody asked for it: the thread works without.
    }
  }

  /// Completes when the sync in progress ends.
  Completer<void>? _synced;
  final List<AgentEvent> _buffer = [];

  void _attach() {
    _client.retainSession(_session.id);
    _eventsSub = _client.events.listen(_onEvent);
    _client.status.addListener(_onStatus);
  }

  void _onStatus() {
    if (_disposed) return;
    final status = _client.status.value;
    if (!status.ready) {
      if (status.state == ConsoleAgentsConnectionState.idle) _client.start();
      if (status.state == ConsoleAgentsConnectionState.failed && _loading) {
        _loading = false;
        _loadError = ConsoleAgentsException(
          status.failure ?? ConsoleAgentsFailureKind.unreachable,
        );
      }
      notifyListeners();
      return;
    }
    if (status.generation == _syncedGeneration) return;
    _syncedGeneration = status.generation;
    unawaited(_sync(resume: true));
  }

  void _onEvent(AgentEvent event) {
    if (_disposed || event.sessionId != _session.id) return;
    if (_syncDepth > 0) {
      _buffer.add(event);
      return;
    }
    if (event.type == 'session.gap') {
      unawaited(_sync(resume: false));
      return;
    }
    final hadStreaming = _streaming.isNotEmpty;
    _apply(event, live: true);
    // Changed now, even when the screen is told a little later.
    _revision++;
    if (event.type == 'delta') {
      if (!hadStreaming && _streaming.isNotEmpty) {
        notifyListeners();
      } else {
        _notifyLive();
      }
    } else if (event.type == 'tool.output') {
      _notifyLive();
    } else {
      notifyListeners();
    }
  }

  /// `resume: true` → `session.resume` (new socket); false → only
  /// `session.history` (a `session.gap` on a live socket).
  Future<void> _sync({required bool resume}) async {
    if (_syncRunning) {
      if (resume) {
        _resyncWanted = true;
      } else {
        _gapWanted = true;
      }
      return;
    }
    _syncRunning = true;
    _synced = Completer<void>();
    _syncDepth++;
    var doResume = resume;
    try {
      while (true) {
        _resyncWanted = false;
        _gapWanted = false;
        await _syncOnce(resume: doResume);
        if (_disposed) return;
        // A gap or a new socket noticed while this ran: go again.
        final gapInBuffer = _buffer.any((e) => e.type == 'session.gap');
        if (_resyncWanted) {
          doResume = true;
          continue;
        }
        if (_gapWanted || gapInBuffer) {
          _buffer.removeWhere((e) => e.type == 'session.gap');
          doResume = false;
          continue;
        }
        break;
      }
      _syncDepth--;
      _flushBuffer();
      unawaited(_readRules());
    } on Object catch (error) {
      // Rows of the buffer would leave a hole after the last applied seq:
      // drop them; the next socket resumes from the last applied one.
      _syncDepth--;
      _buffer.clear();
      if (!_disposed) {
        _loadError = error;
        _loading = false;
        if (error is ConsoleAgentsRpcException &&
            error.reason == ConsoleAgentsRpcReason.notFound) {
          // Deleted (or not ours): nothing more will come (CHAT-10).
          _endTurnQuietly();
          _session = _session.copyWith(state: AgentSessionState.stopped);
        }
      }
    } finally {
      _syncRunning = false;
      _synced?.complete();
      _synced = null;
      if (!_disposed) notifyListeners();
    }
  }

  /// Asks for the resume refused before (the agent may have been switched on
  /// since), so that what a send produces arrives on this socket. A refusal
  /// stays one: the send then says why.
  Future<void> _resubscribe() async {
    while (_synced != null) {
      await _synced!.future;
    }
    if (_historyOnly && !_disposed) {
      _historyOnly = false;
      _resumeRefused = true;
    }
    if (_resumeRefused && !_disposed && _client.status.value.ready) {
      await _sync(resume: true);
    }
  }

  Future<void> _syncOnce({required bool resume}) async {
    // A read-only connection never resumes: `session.resume` starts the
    // agent when it is not running. It reads the stored history instead and
    // gets no live events (not subscribed); a reload reads what came since.
    AgentResumeResult? resumed;
    var joined = false;
    if (resume && !_client.readOnly && !_historyOnly) {
      try {
        // Another screen of this client follows it on this socket already
        // (or is asking to): join that follow. Resuming again would replace
        // it (one per session and socket, §10.19).
        final shared = _client.followOf(_session.id);
        if (shared != null && !identical(shared, _ownResume)) {
          resumed = await shared;
          joined = true;
        } else {
          final own = _ownResume = _client.resumeSession(
            _session.id,
            afterSeq: _lastSeq,
          );
          resumed = await own;
          _subscription = resumed.subscription;
        }
        _resumeRefused = false;
        _limitReached = false;
      } on ConsoleAgentsRpcException catch (error) {
        // A switched off agent is not resumed (PROTOCOL §9.2), nor one the
        // server has no room for (§9.7): the stored history still reads, and
        // the next send asks again.
        // An undone thread's folder is gone (`forbidden_cwd`, `no_worktree`):
        // its conversation is still read.
        final limit = isAgentLimit(error);
        final gone =
            error.reason == ConsoleAgentsRpcReason.forbiddenCwd ||
            error.reason == ConsoleAgentsRpcReason.noWorktree;
        if (!limit && !gone && error.reason != ConsoleAgentsRpcReason.refused) {
          rethrow;
        }
        _resumeRefused = true;
        _limitReached = limit;
      }
    }
    final result = resumed;
    if (result != null && joined) {
      if (_disposed) return;
      _session = result.session;
      _streaming = '';
      // The shared answer starts where the other screen had read: this one
      // reads its own rows from the history (what it replays comes after
      // the answer's cards and running flag, so it wins).
      _adoptSnapshot(result);
      await _readHistory();
      if (_disposed) return;
      _settleUncertainSends();
    } else if (result != null) {
      if (_disposed) return;
      _session = result.session;
      // Deltas between the last one seen and now are lost.
      _streaming = '';
      _applyBatch(result.events);
      final more = result.more;
      if (!more) _adoptSnapshot(result);
      if (more) await _readHistory();
      if (_disposed) return;
      if (result.more) _adoptSnapshot(result);
      _settleUncertainSends();
    } else {
      await _readHistory();
      if (_disposed) return;
      if (_historyOnly || _resumeRefused) {
        // Not followed because it is not running (or it cannot run): a card
        // the history left unanswered can no longer be answered here
        // (Android integration, 28 Nov: «Permitir una vez» on a stopped
        // thread). Following it again brings the open ones back.
        _approvals.clear();
        _answering.clear();
      }
      // Read without following because its agent is not active: a turn the
      // stored history leaves open is run by nobody any more; the service
      // restarted under it and only marked the session stopped (L5).
      if (_historyOnly && _openTurn != null) {
        _endTurnQuietly();
        _cutTurn = _openTurn;
      }
    }
    _loading = false;
    _loadError = null;
  }

  /// `session.history` from the last applied row until the server says there
  /// is no more.
  Future<void> _readHistory() async {
    var pages = 0;
    var more = true;
    while (more && pages++ < maxHistoryPages) {
      final from = _lastSeq;
      final page = await _client.history(_session.id, afterSeq: from);
      if (_disposed) return;
      _applyBatch(page.events);
      // No new row: asking again would bring the same page.
      more = page.more && _lastSeq > from;
    }
  }

  /// The open cards and the running flag of the resume answer replace what
  /// the replayed events left: answers given elsewhere are only in it.
  void _adoptSnapshot(AgentResumeResult result) {
    _approvals
      ..clear()
      ..addEntries(result.openApprovals.map((a) => MapEntry(a.requestId, a)));
    _answering.removeWhere((id) => !_approvals.containsKey(id));
    _running = result.running;
    // A turn the history leaves open with no agent running was cut (L5).
    if (!_running && _openTurn != null) _cutTurn = _openTurn;
  }

  void _settleUncertainSends() {
    for (var i = 0; i < _items.length; i++) {
      final item = _items[i];
      if (item is AgentUserItem && item.state == AgentSendState.uncertain) {
        _items[i] = item.withState(AgentSendState.notSent);
      }
    }
  }

  void _flushBuffer() {
    if (_buffer.isEmpty) return;
    final pending = List.of(_buffer);
    _buffer.clear();
    var gap = false;
    final ordered = pending.where((e) => e.type != 'session.gap').toList()
      ..sort((a, b) => a.seq.compareTo(b.seq));
    gap = pending.length != ordered.length;
    for (final e in ordered) {
      _apply(e, live: true);
    }
    if (gap) unawaited(_sync(resume: false));
  }

  void _applyBatch(List<AgentEvent> events) {
    final ordered = List.of(events)..sort((a, b) => a.seq.compareTo(b.seq));
    for (final e in ordered) {
      if (e.type == 'session.gap') continue;
      _apply(e, live: false);
    }
  }

  static const Set<String> _idempotent = {
    'session.state',
    'session.info',
    'session.models',
    'session.commands',
  };

  void _apply(AgentEvent event, {required bool live}) {
    // Live only (PROTOCOL §10.15): never stored, so it must not move the seq
    // past rows a history page is about to bring.
    if (event.type == 'tool.output') {
      if (live) _appendToolOutput(event.payload);
      return;
    }
    // A live frame carries no `ts` (only stored rows do, PROTOCOL §4): the
    // time it arrived stands for it, never before what was already read.
    // Without it a turn that came live had no time once it ended, and a Hilo
    // sorted it above everything else, out of sight (Android integration
    // H9: the reviewer's turn «did not appear» until the thread was reopened).
    final e = live && event.ts <= 0
        ? event.at(max(DateTime.now().millisecondsSinceEpoch / 1000, _lastTs))
        : event;
    if (e.seq <= 0) {
      // Every event the service sends is sequenced; a row without one can
      // only be applied if applying it twice changes nothing.
      if (!_idempotent.contains(e.type)) return;
      _seqLessCounter++;
    } else {
      if (e.seq <= _lastSeq) return;
      _lastSeq = e.seq;
    }
    if (e.ts > 0) _lastTs = e.ts;
    final p = e.payload;
    switch (e.type) {
      case 'session.state':
        final state = agentSessionStateOf(p['state']);
        // A stopped thread that comes alive again is a new run of the agent.
        if (_session.state == AgentSessionState.stopped &&
            state != AgentSessionState.stopped) {
          _runFailure = null;
        }
        _session = _session.copyWith(state: state);
        if (state == AgentSessionState.stopped) _endTurnQuietly();
        if (live &&
            (state == AgentSessionState.starting ||
                state == AgentSessionState.stopped)) {
          unawaited(_readRules());
        }
      case 'session.info':
        final work = AgentWire.map(p['work']);
        _session = _session.copyWith(
          agentSession: AgentWire.strOrNull(p['agent_session']),
          model: AgentWire.strOrNull(p['model']),
          title: AgentWire.strOrNull(p['title']),
          work: AgentWire.strOrNull(work['work']),
          role: AgentWire.strOrNull(work['role']),
        );
      case 'plan':
        // `items` is the same list as `entries` (1.2.0-c3); either serves.
        _plan = WorkTask.listOf(
          AgentWire.list(p['entries']).isNotEmpty ? p['entries'] : p['items'],
        );
      case 'usage':
        _usage = AgentSessionUsage.fromJson(p);
      case 'subagent.spawn_requested' ||
          'subagent.start' ||
          'subagent.tool' ||
          'subagent.complete':
        final id = AgentWire.str(p['subagent_id']);
        if (id.isEmpty) break;
        final known = _subagents[id];
        final row = known == null
            ? WorkSubagent.fromEvent(p, root: _session.id)
            : known.merged(p, root: _session.id);
        if (row != null) _subagents[id] = row;
        _recordSubagentStep(id, e.type, p, e.ts);
      case 'session.models':
        _models = [
          for (final raw in AgentWire.list(p['options']))
            ?AgentModelOption.fromJson(raw),
        ];
      case 'session.commands':
        _commands = [
          for (final raw in AgentWire.list(p['commands']))
            ?AgentSlashCommand.fromJson(raw),
        ];
      case 'session.error':
        final kind = switch (p['kind']) {
          'signed_out' => AgentNoticeKind.signedOut,
          'no_chat_mode' => AgentNoticeKind.noChatMode,
          'resume_failed' => AgentNoticeKind.resumeFailed,
          'mode_unsupported' => AgentNoticeKind.modeUnsupported,
          'start_refused' => AgentNoticeKind.startRefused,
          'too_long' => AgentNoticeKind.tooLong,
          _ => AgentNoticeKind.sessionError,
        };
        _notice(
          e,
          kind,
          text: AgentWire.str(p['message']),
          login: AgentWire.str(p['login']),
          code: p['code'] is int ? p['code'] as int : null,
          error: AgentWire.str(p['kind']),
          reason: AgentWire.str(p['reason']),
          account: AgentWire.str(p['account']),
        );
        if (_stopsAgent.contains(kind)) _runFailure = kind;
      case 'user.message':
        _runFailure = null;
        _cutTurn = null;
        _userMessage(
          e,
          AgentWire.str(p['id']),
          AgentWire.str(p['text']),
          from: WorkMessageFrom.fromJson(p['from']),
          attachments: WorkMessageAttachment.listOf(p['attachments']),
          note: WorkMessageNote.fromJson(p['note']),
        );
      case 'turn.start':
        _runFailure = null;
        _running = true;
        _openTurn = e.seq;
        _expiredInTurn = false;
        _cutTurn = null;
        _streaming = '';
        _thinkingKey = null;
      case 'delta':
        if (live) _streaming += AgentWire.str(p['text']);
      case 'message':
        _closeThinking();
        _streaming = '';
        final id = AgentWire.str(p['id']);
        final text = AgentWire.str(p['text']);
        if (text.isNotEmpty) {
          _items.add(
            AgentAssistantItem(
              key: 'm-${id.isEmpty ? e.seq : id}-${e.seq}',
              text: text,
              at: e.ts,
            ),
          );
        }
      case 'thinking':
        _thinking(e, AgentWire.str(p['text']));
      case 'tool.start':
        _closeThinking();
        _toolStart(e, p);
      case 'tool.end':
        _toolEnd(p);
      case 'skill':
        _closeThinking();
        final name = AgentWire.str(p['name']);
        if (name.isNotEmpty) {
          _items.add(
            AgentStepItem(
              key: 's-${e.seq}',
              at: e.ts,
              step: ActivityStep(
                id: 's-${e.seq}',
                kind: ActivityStepKind.skill,
                label: name,
                status: ActivityStepStatus.done,
              ),
            ),
          );
        }
      case 'approval.request':
        final request = AgentApprovalRequest.fromJson(p);
        if (request != null) _approvals[request.requestId] = request;
      case 'approval.answered':
        final id = AgentWire.str(p['request_id']);
        _approvals.remove(id);
        _answering.remove(id);
      case 'prompt.expired':
        _expiredInTurn = true;
        final id = AgentWire.str(p['request_id']);
        final had = _approvals.remove(id) != null;
        _answering.remove(id);
        if (had) _notice(e, AgentNoticeKind.approvalExpired);
      case 'status':
        _notice(e, AgentNoticeKind.status, text: AgentWire.str(p['text']));
      case 'turn.end':
        _turnEnd(e, p);
      case 'exit':
        _endTurnQuietly();
        _session = _session.copyWith(state: AgentSessionState.stopped);
        // A stop someone asked for (the owner, the bot's work_stop, a
        // permissions change; plugin c58 `stopped: true`): «interrumpido»
        // once, never an unexpected end, even with the signal's exit code.
        if (p['stopped'] == true) {
          if (!_interruptedSinceLastMessage()) {
            _notice(e, AgentNoticeKind.interrupted);
          }
          break;
        }
        // After one of [_saysTheEnd], the end of the run is already said.
        if (!_saysTheEnd.contains(_runFailure)) {
          _notice(
            e,
            AgentNoticeKind.exit,
            text: AgentWire.str(p['reason']),
            code: p['code'] is int ? p['code'] as int : null,
          );
        }
      default:
        // An event this client does not know: ignored (its seq counts).
        break;
    }
  }

  /// The errors after which the server stops the agent (`no_chat_mode` too).
  static const Set<AgentNoticeKind> _stopsAgent = {
    AgentNoticeKind.signedOut,
    AgentNoticeKind.noChatMode,
    AgentNoticeKind.resumeFailed,
    AgentNoticeKind.modeUnsupported,
    AgentNoticeKind.startRefused,
  };

  /// Those of [_stopsAgent] whose text also covers the `exit` that follows.
  static const Set<AgentNoticeKind> _saysTheEnd = {
    AgentNoticeKind.resumeFailed,
    AgentNoticeKind.modeUnsupported,
    AgentNoticeKind.startRefused,
  };

  /// The one of [_stopsAgent] said about the run in progress, if any.
  AgentNoticeKind? _runFailure;

  void _notice(
    AgentEvent e,
    AgentNoticeKind kind, {
    String text = '',
    String login = '',
    int? code,
    String error = '',
    String reason = '',
    String account = '',
  }) {
    // One notice per message of each error that stops the agent: the server
    // says it as an error of the session (a sign-in one again at the end of
    // the turn), and reopening the thread may say it again.
    if (_stopsAgent.contains(kind)) {
      for (final item in _items.reversed) {
        if (item is AgentUserItem) break;
        if (item is AgentNoticeItem && item.kind == kind) return;
      }
    }
    _items.add(
      AgentNoticeItem(
        key: 'n-${e.seq > 0 ? e.seq : 'x$_seqLessCounter'}',
        kind: kind,
        text: text,
        login: login,
        code: code,
        error: error,
        reason: reason,
        account: account,
        at: e.ts,
      ),
    );
  }

  void _userMessage(
    AgentEvent e,
    String id,
    String text, {
    WorkMessageFrom? from,
    List<WorkMessageAttachment> attachments = const [],
    WorkMessageNote? note,
  }) {
    if (id.isNotEmpty) {
      for (var i = _items.length - 1; i >= 0; i--) {
        final item = _items[i];
        if (item is AgentUserItem && item.clientId == id) {
          _items[i] = item.withState(AgentSendState.sent);
          return;
        }
      }
    }
    _items.add(
      AgentUserItem(
        key: 'u-${e.seq}',
        clientId: id.isEmpty ? null : id,
        text: text,
        state: AgentSendState.sent,
        from: from,
        attachments: attachments,
        note: note,
        at: e.ts,
      ),
    );
  }

  /// A helper's tool (`subagent.tool`) closes the one before it and opens
  /// its own; its end (`subagent.complete`) closes the last one.
  void _recordSubagentStep(
    String id,
    String type,
    Map<String, dynamic> p,
    double ts,
  ) {
    if (type != 'subagent.tool' && type != 'subagent.complete') return;
    final steps = _subagentSteps[id];
    if (steps != null && steps.isNotEmpty && steps.last.open) {
      steps[steps.length - 1] = steps.last.closedAt(ts);
    }
    if (type != 'subagent.tool') return;
    final tool = AgentWire.str(p['tool_name']);
    if (tool.isEmpty) return;
    final preview = AgentWire.strOrNull(p['tool_preview']);
    final list = _subagentSteps.putIfAbsent(id, () => <WorkSubagentStep>[]);
    list.add(
      WorkSubagentStep(
        tool: tool,
        preview: preview == null || preview.trim().isEmpty ? null : preview,
        at: ts,
      ),
    );
    if (list.length > maxSubagentSteps) {
      list.removeRange(0, list.length - maxSubagentSteps);
    }
  }

  void _appendToolOutput(Map<String, dynamic> p) {
    final toolId = AgentWire.str(p['tool_id']);
    final text = AgentWire.str(p['text']);
    if (toolId.isEmpty || text.isEmpty) return;
    final key = 't-$toolId';
    final joined = '${_toolOutput[key] ?? ''}$text';
    _toolOutput[key] = joined.length > maxToolOutput
        ? joined.substring(joined.length - maxToolOutput)
        : joined;
  }

  void _thinking(AgentEvent e, String text) {
    final key = _thinkingKey;
    if (key != null) {
      final index = _items.indexWhere((i) => i.key == key);
      if (index >= 0) {
        final step = (_items[index] as AgentStepItem).step;
        _items[index] = AgentStepItem(
          key: key,
          at: _items[index].at,
          step: ActivityStep(
            id: step.id,
            kind: ActivityStepKind.reasoning,
            label: '',
            status: ActivityStepStatus.running,
            startedAt: step.startedAt,
            text: '${step.text ?? ''}$text',
          ),
        );
        return;
      }
    }
    final newKey = 'r-${e.seq}';
    _thinkingKey = newKey;
    _items.add(
      AgentStepItem(
        key: newKey,
        at: e.ts,
        step: ActivityStep(
          id: newKey,
          kind: ActivityStepKind.reasoning,
          label: '',
          status: ActivityStepStatus.running,
          startedAt: _instant(e),
          text: text,
        ),
      ),
    );
  }

  void _closeThinking() {
    final key = _thinkingKey;
    _thinkingKey = null;
    if (key == null) return;
    final index = _items.indexWhere((i) => i.key == key);
    if (index < 0) return;
    final step = (_items[index] as AgentStepItem).step;
    _items[index] = AgentStepItem(
      key: key,
      at: _items[index].at,
      step: ActivityStep(
        id: step.id,
        kind: ActivityStepKind.reasoning,
        label: '',
        status: ActivityStepStatus.done,
        startedAt: step.startedAt,
        text: step.text,
      ),
    );
  }

  void _toolStart(AgentEvent e, Map<String, dynamic> p) {
    final toolId = AgentWire.str(p['tool_id']);
    final name = AgentWire.str(p['name']);
    final detail = AgentWire.str(p['detail']).trim();
    final key = 't-${toolId.isEmpty ? e.seq : toolId}';
    final step = ActivityStep(
      id: key,
      kind: ActivityStepKind.tool,
      // A nameless tool is named by its detail (never a fixed English word:
      // visible copy goes through Strings).
      label: name.isEmpty ? detail : name,
      status: ActivityStepStatus.running,
      detail: detail.isEmpty || name.isEmpty ? null : detail,
      startedAt: _instant(e),
    );
    final existing = toolId.isEmpty ? null : _toolIndex[toolId];
    if (existing != null && existing < _items.length) {
      _items[existing] = AgentStepItem(key: key, step: step, at: e.ts);
      return;
    }
    if (toolId.isNotEmpty) _toolIndex[toolId] = _items.length;
    _items.add(AgentStepItem(key: key, step: step, at: e.ts));
  }

  void _toolEnd(Map<String, dynamic> p) {
    final toolId = AgentWire.str(p['tool_id']);
    final index = _toolIndex[toolId];
    if (index == null || index >= _items.length) return;
    final item = _items[index];
    if (item is! AgentStepItem) return;
    final step = item.step;
    final ms = p['ms'];
    _items[index] = AgentStepItem(
      key: item.key,
      at: item.at,
      // Its original detail kept: the command in full stays readable (L5).
      step: step.ended(
        p['ok'] == false ? ActivityStepStatus.failed : ActivityStepStatus.done,
        duration: ms is num ? Duration(milliseconds: ms.round()) : null,
      ),
      tests: WorkTestCount.fromJson(p['tests']),
    );
  }

  void _turnEnd(AgentEvent e, Map<String, dynamic> p) {
    final outcome = AgentWire.str(p['outcome']);
    _cutTurn =
        outcome == 'interrupted' && p['stopped'] != true && !_expiredInTurn
        ? _openTurn
        : null;
    _openTurn = null;
    _endTurnQuietly(failRunningTools: outcome != 'done');
    if (p['signed_out'] == true) {
      _notice(e, AgentNoticeKind.signedOut, login: AgentWire.str(p['login']));
    } else if (outcome == 'error') {
      final error = AgentWire.str(p['error']);
      if (_runFailure == null && !_saidSinceLastMessage(error)) {
        _notice(e, AgentNoticeKind.turnError, text: error);
      }
    } else if (outcome == 'interrupted') {
      _notice(e, AgentNoticeKind.interrupted);
    }
  }

  /// This turn was already said to be interrupted.
  bool _interruptedSinceLastMessage() {
    for (final item in _items.reversed) {
      if (item is AgentUserItem) break;
      if (item is AgentNoticeItem && item.kind == AgentNoticeKind.interrupted) {
        return true;
      }
    }
    return false;
  }

  /// A `session.error` of this message already carried [error] word for word.
  bool _saidSinceLastMessage(String error) {
    if (error.isEmpty) return false;
    for (final item in _items.reversed) {
      if (item is AgentUserItem) break;
      if (item is AgentNoticeItem &&
          item.kind == AgentNoticeKind.sessionError &&
          item.text == error) {
        return true;
      }
    }
    return false;
  }

  /// Ends the turn: what streamed without a final `message` stays as a
  /// partial answer; open steps close.
  void _endTurnQuietly({bool failRunningTools = false}) {
    _closeThinking();
    if (_streaming.isNotEmpty) {
      _items.add(
        AgentAssistantItem(
          key: 'p-$_lastSeq-${_items.length}',
          text: _streaming,
          partial: true,
          at: _lastTs,
        ),
      );
      _streaming = '';
    }
    for (var i = 0; i < _items.length; i++) {
      final item = _items[i];
      if (item is AgentStepItem && item.step.isRunning) {
        final step = item.step;
        _items[i] = AgentStepItem(
          key: item.key,
          at: item.at,
          step: step.ended(
            failRunningTools && step.kind == ActivityStepKind.tool
                ? ActivityStepStatus.failed
                : ActivityStepStatus.done,
          ),
        );
      }
    }
    _running = false;
  }

  static DateTime? _instant(AgentEvent e) => e.ts > 0
      ? DateTime.fromMillisecondsSinceEpoch((e.ts * 1000).round())
      : DateTime.now();

  // ---------------------------------------------------------------- actions

  int _bubbleCounter = 0;
  final Random _random = Random();

  String _newBubbleId() {
    _bubbleCounter++;
    final salt = _random.nextInt(1 << 30).toRadixString(36);
    return 'b${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}'
        '$_bubbleCounter$salt';
  }

  /// Sends [text]. Throws [ConsoleAgentsTextTooLarge] before adding a bubble
  /// when it is over the service limit; every other failure ends up on the
  /// bubble ([AgentUserItem.state]).
  Future<void> send(String text) async {
    final body = text.trim();
    if (body.isEmpty || _disposed) return;
    if (_client.readOnly) throw const ConsoleAgentsReadOnly('session.send');
    final bytes = _utf8Length(body);
    if (bytes > _client.maxTextBytes) {
      throw ConsoleAgentsTextTooLarge(bytes, _client.maxTextBytes);
    }
    final id = _newBubbleId();
    _items.add(
      AgentUserItem(
        key: 'b-$id',
        clientId: id,
        text: body,
        state: AgentSendState.sending,
        at: DateTime.now().millisecondsSinceEpoch / 1000,
      ),
    );
    notifyListeners();
    await _deliver(id, body);
  }

  /// Sends again a bubble that was not sent.
  Future<void> retry(AgentUserItem item) async {
    if (item.state != AgentSendState.notSent || item.clientId == null) return;
    final index = _items.indexWhere((i) => i.key == item.key);
    if (index < 0) return;
    _items[index] = item.withState(AgentSendState.sending);
    notifyListeners();
    await _deliver(item.clientId!, item.text);
  }

  Future<void> _deliver(String id, String text) async {
    AgentSendState? outcome;
    Object? failure;
    try {
      if (_resumeRefused || _historyOnly) await _resubscribe();
      await _client.send(_session.id, text, clientId: id);
      outcome = AgentSendState.sent;
    } on ConsoleAgentsDisconnected catch (error) {
      outcome = AgentSendState.uncertain;
      failure = error;
    } on Object catch (error) {
      // Refused, rate limited after retries, too large, or no socket at all:
      // not executed.
      outcome = AgentSendState.notSent;
      failure = error;
    }
    if (_disposed) return;
    final wasLimited = _limitReached;
    if (outcome == AgentSendState.sent) {
      _limitReached = false;
    } else if (isAgentLimit(failure)) {
      _limitReached = true;
    }
    final index = _items.indexWhere(
      (i) => i is AgentUserItem && i.clientId == id,
    );
    if (index < 0) return;
    final item = _items[index] as AgentUserItem;
    // The echo may already have marked it sent.
    if (item.state == AgentSendState.sent) {
      if (wasLimited != _limitReached) notifyListeners();
      return;
    }
    _items[index] = item.withState(outcome, failure: failure);
    notifyListeners();
    if (outcome == AgentSendState.uncertain && _client.status.value.ready) {
      unawaited(_reconcileUncertainSend());
    }
  }

  /// Resolves an `uncertain` send caused by an RPC timeout on an open socket
  /// without a socket-generation bump (CHAT-10): probes socket liveness first,
  /// then reads history to either confirm the echo or flip remaining uncertain
  /// bubbles to `notSent` so retry is offered.
  Future<void> _reconcileUncertainSend() async {
    final alive = await _client.probeNow(resetBackoff: false);
    if (_disposed || !alive || !_client.status.value.ready) return;
    await _sync(resume: false);
    // A sync already running makes `_sync` return at once: wait for it to
    // read the history before deciding the echo is not coming.
    while (_synced != null) {
      await _synced!.future;
    }
    if (_disposed || _loadError != null) return;
    var changed = false;
    for (var i = 0; i < _items.length; i++) {
      final item = _items[i];
      if (item is AgentUserItem && item.state == AgentSendState.uncertain) {
        _items[i] = item.withState(AgentSendState.notSent);
        changed = true;
      }
    }
    if (changed) notifyListeners();
  }

  Future<void> stop() => _guard(() => _client.stopTurn(_session.id));

  Future<void> setModel(String modelId) =>
      _guard(() => _client.setModel(_session.id, modelId));

  /// Answers an open card. A choice the card does not offer is ignored.
  Future<void> respond(String requestId, AgentApprovalChoice choice) async {
    final request = _approvals[requestId];
    if (request == null || !request.choices.contains(choice)) return;
    if (!_answering.add(requestId)) return;
    notifyListeners();
    try {
      await _client.respondApproval(_session.id, requestId, choice);
      _approvals.remove(requestId);
    } on ConsoleAgentsRpcException catch (error) {
      if (error.reason != ConsoleAgentsRpcReason.refused) {
        _lastError = error;
      } else if (_approvals.remove(requestId) != null) {
        // The card is no longer valid (answered, withdrawn or from an
        // earlier run of the agent): nothing reached the agent.
        _items.add(
          AgentNoticeItem(
            key: 'x-$requestId',
            at: _lastTs,
            kind: AgentNoticeKind.approvalExpired,
          ),
        );
      }
    } on Object catch (error) {
      _lastError = error;
    } finally {
      _answering.remove(requestId);
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> rename(String title) => _guard(() async {
    final renamed = await _client.rename(_session.id, title);
    if (renamed != null) _session = renamed;
  });

  Future<void> _guard(Future<void> Function() action) async {
    try {
      await action();
    } on Object catch (error) {
      _lastError = error;
    }
    if (!_disposed) notifyListeners();
  }

  /// Widget tests: applies [events] as if they had arrived live, without a
  /// socket.
  @visibleForTesting
  void debugApplyLive(List<AgentEvent> events) {
    for (final e in events) {
      _apply(e, live: true);
    }
    _loading = false;
    notifyListeners();
  }

  /// Re-reads the thread after a load error (or on pull to refresh).
  Future<void> reload() async {
    if (!_client.status.value.ready) {
      _client.reconnect();
      return;
    }
    _loading = _items.isEmpty;
    _loadError = null;
    notifyListeners();
    await _sync(resume: true);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _liveTimer?.cancel();
    _liveTimer = null;
    _client.status.removeListener(_onStatus);
    unawaited(_eventsSub?.cancel());
    _buffer.clear();
    // Stop receiving this thread's events only when no other screen on this
    // client follows it: `session.detach` ends the socket's one follow of the
    // session (§10.19), whoever made it. The agent keeps running.
    final last = _client.releaseSession(_session.id);
    if (last) {
      final follow = _client.forgetFollow(_session.id);
      if (follow.followed && !_client.readOnly && _client.status.value.ready) {
        // The newest follow's id: a late detach of an older one would leave
        // it on (`detached:false`).
        unawaited(
          _client
              .detach(_session.id, subscription: follow.subscription)
              .then<void>((_) {}, onError: (Object _) {}),
        );
      }
    }
    _streamingNotifier.dispose();
    _liveOutputRevision.dispose();
    super.dispose();
  }

  static int _utf8Length(String text) {
    var bytes = 0;
    for (final rune in text.runes) {
      bytes += rune < 0x80
          ? 1
          : rune < 0x800
          ? 2
          : rune < 0x10000
          ? 3
          : 4;
    }
    return bytes;
  }
}
