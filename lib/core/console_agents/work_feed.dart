// The Hilos of one server as the app shows them: the threads (`work.list` with
// `watch`), what waits for the owner (`needs.list` with `watch`) and the
// agents' names. One feed per connection, shared by every screen (list, Home,
// Bots badge, chat, thread screen) over the hub's one client: the same lease
// and linger pattern as [AgentChatsFeed].
//
// Hidden unless the server announces `work` (PROTOCOL §10.1). Once seen, a
// server that stops answering shows what was read, marked offline.
//
// After a reconnect: `work.list {after_rev}` brings what changed and
// `needs.list` is read whole (§10.15). Live updates are applied at once and
// told to the screens at most once per [WorkFeed.notifyEvery], so a busy
// agent cannot make the lists rebuild on every frame.
//
// A thread that arrives `proposed` (a bot's thread the plugin holds for the
// owner, §10.25 `confirm_reason`) is started here with the same
// `work.confirm` the old «Empezar» sent (owner, 29 nov: «ningún hilo pide
// confirmación en la UI»): once per thread, never on a read-only connection,
// only while the proposal is recent.
//
// Nothing is stored on the phone.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/connection.dart';
import '../theme/pacing.dart';
import 'console_agents_client.dart';
import 'console_agents_errors.dart';
import 'console_agents_hub.dart';
import 'console_agents_models.dart';
import 'console_agents_work_client.dart';
import 'console_agents_work_models.dart';
import 'work_proposals.dart' show workProposalMaxAge;

enum WorkFeedState {
  /// Nothing known yet.
  loading,

  /// The server has no Hilos (or cannot be asked): nothing is shown.
  hidden,

  /// Read and live.
  ready,

  /// Read before, not reachable now.
  offline,
}

class WorkFeed extends ChangeNotifier {
  WorkFeed._(
    this.connection, {
    required this.hub,
    required this.pageSize,
    required this.linger,
    required this.notifyEvery,
  });

  /// A feed that is not shared, for tests.
  @visibleForTesting
  factory WorkFeed.standalone(
    SavedConnection connection, {
    required ConsoleAgentsHub hub,
    int pageSize = 100,
    Duration linger = Duration.zero,
    required Duration notifyEvery,
  }) => WorkFeed._(
    connection,
    hub: hub,
    pageSize: pageSize,
    linger: linger,
    notifyEvery: notifyEvery,
  ).._holders = 1;

  static final Map<(ConsoleAgentsHub, String), WorkFeed> _shared = {};

  /// Told whenever the needs of a server are read or change; the app turns
  /// them into local notices.
  static void Function(WorkFeed feed)? onNeeds;

  /// The shared feed of [connection]; give it back with [release]. The first
  /// holder starts it.
  static WorkFeed acquire(
    SavedConnection connection, {
    ConsoleAgentsHub? hub,
    int pageSize = 100,
    Duration linger = const Duration(seconds: 60),
    Duration notifyEvery = HermesPacing.liveList,
  }) {
    final h = hub ?? ConsoleAgentsHub.instance;
    final key = (h, ConsoleAgentsHub.keyOf(connection));
    final feed = _shared.putIfAbsent(
      key,
      () => WorkFeed._(
        connection,
        hub: h,
        pageSize: pageSize,
        linger: linger,
        notifyEvery: notifyEvery,
      ),
    );
    feed._holders++;
    feed._lingerTimer?.cancel();
    feed._lingerTimer = null;
    if (feed._lease == null) unawaited(feed.refresh(force: false));
    return feed;
  }

  /// The shared feed of [connection] if one is open; starts nothing.
  static WorkFeed? peek(SavedConnection connection, {ConsoleAgentsHub? hub}) =>
      _shared[(
        hub ?? ConsoleAgentsHub.instance,
        ConsoleAgentsHub.keyOf(connection),
      )];

  /// Closes every shared feed (tests).
  @visibleForTesting
  static void disposeShared() {
    for (final feed in _shared.values.toList()) {
      feed._close();
    }
    _shared.clear();
  }

  final SavedConnection connection;
  final ConsoleAgentsHub hub;
  final int pageSize;
  final Duration linger;

  /// The most often listeners are told of live changes.
  final Duration notifyEvery;

  int _holders = 0;
  Timer? _lingerTimer;

  /// A detection that failed for a reason that passes (the server or its
  /// tunnel not up yet, the plugin's service starting) is asked again after
  /// these waits, then left to a pull or a new screen: without it a list
  /// opened while the app came back kept Hilos hidden (Android integration
  /// run, SSH tunnel reconnecting).
  static const List<Duration> retryEvery = [
    Duration(seconds: 2),
    Duration(seconds: 5),
    Duration(seconds: 15),
    Duration(seconds: 30),
    Duration(seconds: 60),
  ];
  Timer? _retryTimer;
  int _retries = 0;

  static bool _passing(ConsoleAgentsAvailability availability) =>
      availability == ConsoleAgentsAvailability.absent ||
      availability == ConsoleAgentsAvailability.serviceUnavailable;

  void _retryLater() {
    if (_closed || _holders == 0 || _retryTimer != null) return;
    if (_retries >= retryEvery.length) return;
    _retryTimer = Timer(retryEvery[_retries++], () {
      _retryTimer = null;
      if (!_closed && _holders > 0) unawaited(refresh());
    });
  }

  void _retried() {
    _retries = 0;
    _retryTimer?.cancel();
    _retryTimer = null;
  }

  ConsoleAgentsLease? _lease;
  StreamSubscription<ConsoleAgentsGlobalEvent>? _events;
  ConsoleAgentsClient? _listening;
  Timer? _notifyTimer;
  bool _closed = false;

  /// A `needs.changed` not yet passed to [onNeeds].
  bool _needsTold = true;
  int _syncedGeneration = -1;
  Future<void>? _syncing;
  bool _syncAgain = false;
  int _token = 0;

  WorkFeedState _state = WorkFeedState.loading;
  final Map<String, Work> _works = {};
  List<Work>? _sorted;
  WorkNeeds _needs = WorkNeeds.none;
  Map<String, ConsoleAgent> _agents = const {};

  /// Hidden because the server has no agents plugin (or one with no
  /// threads), not because it did not answer.
  bool get pluginMissing => _pluginMissing;
  bool _pluginMissing = false;

  /// Why the plugin's connection was refused, when hidden for it.
  ConsoleAgentsException? get hiddenWhy => _hiddenWhy;
  ConsoleAgentsException? _hiddenWhy;
  Set<String> _features = const {};
  int _rev = 0;
  bool _hasMore = false;
  bool _loadingMore = false;
  Object? _error;
  bool _seen = false;

  /// Changes whenever anything shown does.
  int get revision => _revision;
  int _revision = 0;

  WorkFeedState get state => _state;

  /// Hilos exist on this server (so its entry points are shown).
  bool get visible =>
      _state == WorkFeedState.ready || _state == WorkFeedState.offline;

  bool get readOnly => connection.readOnly;

  /// Why the last read failed, while what was read before stays.
  Object? get error => _error;

  Set<String> get features => _features;
  bool supports(String word) =>
      _features.contains(WorkFeature.work) && _features.contains(word);

  /// Newest first; archived threads are not listed.
  List<Work> get works => _sorted ??= List.unmodifiable(
    _works.values.toList()..sort((a, b) {
      final byTime = b.updatedAt.compareTo(a.updatedAt);
      return byTime != 0 ? byTime : a.id.compareTo(b.id);
    }),
  );

  bool get hasMore => _hasMore;
  bool get loadingMore => _loadingMore;

  Work? work(String? id) => id == null ? null : _works[id];

  /// The threads born from chat [sessionId] (`origin.session`).
  List<Work> worksOfChat(String? sessionId) => sessionId == null
      ? const []
      : [
          for (final w in works)
            if (w.origin.session == sessionId) w,
        ];

  WorkNeeds get needs => _needs;

  /// The one amber number, as the server counts it (§10.7).
  int get needsCount => _needs.count;

  /// Needs of a bot's threads (the badge on its face).
  int needsOfBot(String profile) {
    var count = 0;
    for (final need in _needs.needs) {
      final work = _works[need.work];
      if (work != null && work.createdBy.profile == profile) count++;
    }
    return count;
  }

  ConsoleAgent? agentOf(String agent) => _agents[agent];

  Iterable<ConsoleAgent> get agents => _agents.values;

  String agentLabel(String agent) => _agents[agent]?.displayName ?? agent;

  /// The client for writes and detail reads; null before the first read.
  ConsoleAgentsClient? get client => _listening;

  void release() {
    if (_closed || _holders == 0) return;
    _holders--;
    if (_holders > 0) return;
    // Only a server with Hilos is worth keeping between screens.
    if (linger == Duration.zero || !visible) {
      _close();
      return;
    }
    _lingerTimer?.cancel();
    _lingerTimer = Timer(linger, _close);
  }

  /// Reads again from scratch (first holder, pull to refresh, «Retry»).
  /// [force] forgets what the hub remembers of the server; opening a screen
  /// does not.
  Future<void> refresh({bool force = true}) async {
    if (_closed || connection.sshGateway) {
      _hide();
      return;
    }
    final token = ++_token;
    try {
      final lease = _lease ??= hub.acquire(connection);
      final detection = await lease.detect(
        force: force && _state != WorkFeedState.ready,
      );
      if (_stale(token)) return;
      final bridge = detection.bridge;
      if (!detection.available) {
        if (_passing(detection.availability)) _retryLater();
        // Only a server that had Hilos is shown as offline; the rest have
        // nothing to show.
        if (_seen && !_gone(detection.availability)) {
          _set(WorkFeedState.offline);
        } else {
          _hide(
            missing: _gone(detection.availability),
            why: ConsoleAgentsException(detection.failure),
          );
        }
        return;
      }
      if (bridge != null && !bridge.hasWork) {
        _hide(missing: true);
        return;
      }
      _retried();
      final client = lease.client;
      _listen(client);
      _syncedGeneration = -1;
      _rev = 0;
      switch (client.status.value.state) {
        case ConsoleAgentsConnectionState.backingOff:
        case ConsoleAgentsConnectionState.failed:
          client.reconnect();
        default:
          client.start();
      }
      _onStatus();
      await _syncing;
    } on ConsoleAgentsException catch (error) {
      if (_stale(token)) return;
      _retryLater();
      _seen ? _set(WorkFeedState.offline) : _hide(why: error);
    }
  }

  static bool _gone(ConsoleAgentsAvailability availability) =>
      availability == ConsoleAgentsAvailability.pluginMissing ||
      availability == ConsoleAgentsAvailability.unsupported;

  bool _stale(int token) => _closed || token != _token;

  void _listen(ConsoleAgentsClient client) {
    if (identical(_listening, client)) return;
    _listening?.status.removeListener(_onStatus);
    unawaited(_events?.cancel());
    _listening = client;
    client.status.addListener(_onStatus);
    _events = client.globalEvents.listen(_onEvent);
  }

  void _onStatus() {
    final client = _listening;
    if (_closed || client == null) return;
    final status = client.status.value;
    if (!status.ready) {
      if (status.state == ConsoleAgentsConnectionState.failed ||
          status.state == ConsoleAgentsConnectionState.backingOff) {
        if (_seen) {
          _set(WorkFeedState.offline);
        } else if (status.state == ConsoleAgentsConnectionState.failed) {
          _hide();
        }
      }
      return;
    }
    if (status.generation == _syncedGeneration) return;
    _syncedGeneration = status.generation;
    unawaited(_sync());
  }

  /// One read at a time; a new socket meanwhile reads again.
  Future<void> _sync() {
    final running = _syncing;
    if (running != null) {
      _syncAgain = true;
      return running;
    }
    final done = _runSync();
    _syncing = done;
    return done.whenComplete(() => _syncing = null);
  }

  Future<void> _runSync() async {
    do {
      _syncAgain = false;
      final client = _listening;
      if (_closed || client == null) return;
      // A refresh while this reads makes it stale; the loop then reads again.
      final token = _token;
      _features = client.features;
      if (!client.supports()) {
        _hide(missing: true);
        continue;
      }
      try {
        final after = _rev > 0 ? _rev : null;
        final page = await client.listWorks(
          watch: true,
          afterRev: after,
          limit: pageSize,
        );
        if (_stale(token)) continue;
        if (after != null && page.more) {
          // More changed than one page: read it all again.
          _rev = 0;
          _syncAgain = true;
          continue;
        }
        if (after == null) {
          _works.clear();
          _hasMore = page.more;
        }
        // The server answered: a start lost on the way may go again.
        _forgetLostStarts();
        page.works.forEach(_put);
        _sorted = null;
        _rev = page.rev;
        if (client.supports(WorkFeature.needs)) {
          final needs = await client.listNeeds(watch: true);
          if (_stale(token)) continue;
          _needs = needs.withoutProposals();
        }
        _error = null;
        _seen = true;
        _set(WorkFeedState.ready, always: true);
      } on Object catch (error) {
        if (_stale(token)) continue;
        _error = error;
        if (_seen) {
          _touch();
        } else {
          _hide();
        }
        continue;
      }
      // Names and marks come after the lists are on screen; without them the
      // agents' ids are shown.
      try {
        final agents = await client.listAgents();
        if (_stale(token)) continue;
        _agents = {for (final a in agents) a.id: a};
        _touch();
      } on Object {
        // Kept as they were.
      }
      // After the names, which a notice shows.
      if (!_stale(token) && client.supports(WorkFeature.needs)) {
        onNeeds?.call(this);
      }
    } while (_syncAgain);
  }

  /// The next page of older threads.
  Future<void> loadMore() async {
    final client = _listening;
    if (client == null || !_hasMore || _loadingMore || works.isEmpty) return;
    _loadingMore = true;
    _touch();
    final token = _token;
    try {
      final page = await client.listWorks(
        before: works.last.updatedAt,
        limit: pageSize,
      );
      if (_stale(token)) return;
      page.works.forEach(_put);
      _sorted = null;
      _hasMore = page.more && page.works.isNotEmpty;
    } on Object catch (error) {
      if (!_stale(token)) _error = error;
    } finally {
      _loadingMore = false;
      _touch();
    }
  }

  /// A thread from any answer or event: the newest `rev` wins, so an answer
  /// that arrives after a newer `work.changed` does not undo it.
  void apply(Work work) {
    if (_closed) return;
    _put(work);
    _sorted = null;
    _touch();
  }

  void _put(Work work) {
    final current = _works[work.id];
    if (current != null && work.rev < current.rev) return;
    if (work.archived) {
      _works.remove(work.id);
      return;
    }
    _works[work.id] = work.keepingDetail(current);
    if (work.state == WorkState.proposed) startProposed(work.id, fresh: true);
  }

  /// The clock the age of a proposal is read with (tests).
  @visibleForTesting
  static DateTime Function() clock = DateTime.now;

  /// The proposals this feed has already tried to start.
  final Set<String> _starting = {};

  /// Why starting a proposal failed, by thread id; cleared when it starts.
  final Map<String, Object> _startErrors = {};

  /// Proposals whose start failed on the way (no answer from the server,
  /// not a refusal): forgotten at the next good read, or when the feed
  /// hides, so the thread is tried again instead of staying stuck.
  final Set<String> _startLost = {};

  void _forgetLostStarts() {
    for (final id in _startLost) {
      _starting.remove(id);
      _startErrors.remove(id);
    }
    _startLost.clear();
  }

  /// Why [startProposed] could not start thread [id], or null.
  Object? startError(String id) => _startErrors[id];

  /// Starts proposed thread [id] by itself, with the permissions the server
  /// gave it (`confirm_full` only when those are «Todo»). A proposal is a
  /// bot's thread: from plugin 1.2.1 it is born «Todo» unless the owner
  /// chose less for that bot, and a plugin before refuses `full` sent from
  /// here (`bot_forbidden`), so nothing is widened. With [fresh] (what the
  /// lists bring) only a proposal younger than [workProposalMaxAge] starts,
  /// so opening the app never sets an old one going; the thread's own screen
  /// calls it without.
  /// Another device that started it first answers `not_proposed`: nothing
  /// to say.
  /// A failed start is tried again only with [retry] (the owner's tap), so
  /// a refusal that does not pass is not asked in a loop.
  void startProposed(String id, {bool fresh = false, bool retry = false}) {
    final work = _works[id];
    if (_closed || readOnly || work == null) return;
    if (work.state != WorkState.proposed) return;
    if (fresh) {
      final born = work.createdAt;
      if (born <= 0) return;
      final age = clock().difference(
        DateTime.fromMillisecondsSinceEpoch((born * 1000).round()),
      );
      if (age > workProposalMaxAge) return;
    } else if (retry && _startErrors.containsKey(id)) {
      // Only a start that failed: one on its way is not sent twice.
      _starting.remove(id);
      _startErrors.remove(id);
      _startLost.remove(id);
    }
    if (!_starting.add(id)) return;
    scheduleMicrotask(() async {
      if (_closed || _listening == null) {
        _starting.remove(id);
        return;
      }
      try {
        await run(
          (client) => client.confirmWork(
            id,
            edits: WorkDraftEdits(
              confirmFull: work.permissions == AgentPermissions.full,
            ),
          ),
        );
        _startErrors.remove(id);
        _startLost.remove(id);
      } on ConsoleAgentsRpcException catch (error) {
        if (error.reason != ConsoleAgentsRpcReason.notProposed) {
          _startErrors[id] = error;
        }
      } on Object catch (error) {
        // The network, not the server: tried again after the next good
        // read.
        _startErrors[id] = error;
        _startLost.add(id);
      }
      _touch();
    });
  }

  void _onEvent(ConsoleAgentsGlobalEvent event) {
    if (_closed) return;
    switch (event.type) {
      case 'work.changed':
        final work = Work.fromJson(event.payload['work']);
        if (work == null) return;
        if (work.rev > _rev) _rev = work.rev;
        apply(work);
      case 'needs.changed':
        _needs = WorkNeeds.fromJson(event.payload).withoutProposals();
        // Told with the next batch, not now: the `work.changed` of the same
        // change (a bot's proposal and its row) often comes a moment later,
        // and the notice names the thread's creator from that row.
        _needsTold = false;
        _touch();
    }
  }

  /// Runs [action] (a write) on the client; a thread it returns is applied.
  Future<T> run<T>(
    Future<T> Function(ConsoleAgentsClient client) action,
  ) async {
    final client = _listening;
    if (client == null) {
      throw const ConsoleAgentsException(ConsoleAgentsFailureKind.unreachable);
    }
    final result = await action(client);
    if (result is Work) apply(result);
    return result;
  }

  void _hide({bool missing = false, ConsoleAgentsException? why}) {
    if (_closed) return;
    _forgetLostStarts();
    final had =
        _works.isNotEmpty ||
        _needs.count > 0 ||
        _pluginMissing != missing ||
        _hiddenWhy?.kind != why?.kind;
    _pluginMissing = missing;
    _hiddenWhy = why;
    _works.clear();
    _sorted = null;
    _needs = WorkNeeds.none;
    _hasMore = false;
    _seen = false;
    _set(WorkFeedState.hidden, always: had);
  }

  void _set(WorkFeedState state, {bool always = false}) {
    if (!always && _state == state) return;
    _state = state;
    _touch();
  }

  /// Tells the listeners, at most once per [notifyEvery].
  void _touch() {
    if (_closed || _notifyTimer != null) return;
    _notifyTimer = Timer(notifyEvery, () {
      _notifyTimer = null;
      if (_closed) return;
      if (!_needsTold) {
        _needsTold = true;
        onNeeds?.call(this);
      }
      _revision++;
      notifyListeners();
    });
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    _shared.removeWhere((_, feed) => identical(feed, this));
    _lingerTimer?.cancel();
    _retryTimer?.cancel();
    _retryTimer = null;
    _notifyTimer?.cancel();
    _notifyTimer = null;
    _listening?.status.removeListener(_onStatus);
    unawaited(_events?.cancel());
    _events = null;
    _listening = null;
    _lease?.release();
    _lease = null;
    super.dispose();
  }
}
