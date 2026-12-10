import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../utils/byte_bounded_lru_cache.dart' show PrivateRenderCaches;
import 'active_profile_scope.dart' show ProfileReadTicket;
import 'app_error_log.dart';
import 'chat_content_extractor.dart';
import 'connection_manager.dart';
import 'screen_snapshots.dart';

/// What «Artefactos» reads across conversations, as Hermes Desktop's
/// Artifacts page does (`app/artifacts/index.tsx`, `refreshArtifacts`, and
/// `artifact-utils.ts`, `loadArtifactsForSessions`).
abstract interface class GlobalArtifactsSource {
  /// Desktop `listAllProfileSessions(limit, 1)`: the most recent
  /// conversations of every profile with at least one message.
  Future<List<Session>> recentSessions(int limit);

  /// Desktop `getSessionMessages(id, profile, {limit, offset,
  /// order: 'oldest', includeCompacted: true})`: one page of a transcript.
  Future<SessionMessagesPage> page(
    Session session, {
    required int offset,
    required int limit,
  });
}

/// [GlobalArtifactsSource] over the Dashboard of one connection.
final class DashboardGlobalArtifactsSource implements GlobalArtifactsSource {
  DashboardGlobalArtifactsSource(
    this.client, {
    this.maxPageBytes = defaultMaxPageBytes,
  });

  /// A page is read only up to this many bytes; a larger one skips its
  /// conversation, like Desktop's safe-load limit (32M characters there,
  /// far less here: a phone, and pages come without inline images).
  static const int defaultMaxPageBytes = 4 * 1024 * 1024;

  final DashboardClient client;
  final int maxPageBytes;

  @override
  Future<List<Session>> recentSessions(int limit) async {
    final query = Uri(
      queryParameters: {
        'limit': '$limit',
        'offset': '0',
        'min_messages': '1',
        'archived': 'exclude',
        'order': 'recent',
        'profile': 'all',
      },
    ).query;
    final data = await client.apiGet('profiles/sessions?$query');
    final raw = data['sessions'] ?? data['data'];
    if (raw is! List) {
      throw const FormatException('Malformed aggregate session response');
    }
    // A row must say its owner profile, as Mission Control requires of the
    // same list: the chat opens in that profile, never the active one by
    // default (REVIEW-R4 P2-B6). A row without one is left out.
    return [
      for (final value in raw)
        if (Session.tryParse(value) case final session?)
          if (!session.id.startsWith('mob-aux-') &&
              (session.profile?.trim() ?? '').isNotEmpty)
            session,
    ];
  }

  @override
  Future<SessionMessagesPage> page(
    Session session, {
    required int offset,
    required int limit,
  }) => client.getSessionMessagesPage(
    session.id,
    profile: Session.profileOwner(session.profile),
    limit: limit,
    offset: offset,
    oldestFirst: true,
    // Kilobytes instead of every stored image's bytes; an image the agent
    // delivered is still listed by its path or URL.
    inlineImages: false,
    maxBodyBytes: maxPageBytes,
  );
}

/// One item of the view across conversations and the conversation it came
/// from (Desktop's `ArtifactRecord.sessionId/sessionTitle`).
@immutable
class GlobalArtifact {
  const GlobalArtifact({required this.item, required this.session});

  final ChatContentItem item;
  final Session session;

  /// Unique in the view: one file can come from two conversations.
  String get key => '${session.id}:${item.value}';
}

enum GlobalArtifactsPhase { idle, listing, indexing, ready, failed }

/// What the view shows. Immutable; the controller replaces it.
@immutable
class GlobalArtifactsState {
  const GlobalArtifactsState({
    this.phase = GlobalArtifactsPhase.idle,
    this.artifacts = const [],
    this.listed = 0,
    this.indexed = 0,
    this.batchEnd = 0,
    this.skipped = 0,
    this.skippedTooLarge = 0,
    this.skippedTimedOut = 0,
    this.truncated = 0,
    this.capped = false,
    this.budgetReached = false,
  });

  final GlobalArtifactsPhase phase;

  /// Newest first (Desktop sorts by timestamp; equal times keep the order
  /// they were found in).
  final List<GlobalArtifact> artifacts;

  /// Recent conversations in the window.
  final int listed;

  /// Conversations read so far (indexed or skipped).
  final int indexed;

  /// Where the running batch stops.
  final int batchEnd;

  /// Conversations that could not be read (Desktop «Skipped N of M»), of
  /// which [skippedTooLarge] had a page past the safe-load limit and
  /// [skippedTimedOut] a page that did not arrive in time.
  final int skipped;
  final int skippedTooLarge;
  final int skippedTimedOut;

  /// Conversations read only up to the page cap.
  final int truncated;

  /// The view hit its item cap; older items were not kept.
  final bool capped;

  /// The last batch stopped at its byte budget; the next batch goes on.
  final bool budgetReached;

  bool get busy =>
      phase == GlobalArtifactsPhase.listing ||
      phase == GlobalArtifactsPhase.indexing;

  /// More recent conversations remain to read, on request.
  bool get hasMore => !busy && indexed < listed;

  GlobalArtifactsState copyWith({
    GlobalArtifactsPhase? phase,
    List<GlobalArtifact>? artifacts,
    int? listed,
    int? indexed,
    int? batchEnd,
    int? skipped,
    int? skippedTooLarge,
    int? skippedTimedOut,
    int? truncated,
    bool? capped,
    bool? budgetReached,
  }) => GlobalArtifactsState(
    phase: phase ?? this.phase,
    artifacts: artifacts ?? this.artifacts,
    listed: listed ?? this.listed,
    indexed: indexed ?? this.indexed,
    batchEnd: batchEnd ?? this.batchEnd,
    skipped: skipped ?? this.skipped,
    skippedTooLarge: skippedTooLarge ?? this.skippedTooLarge,
    skippedTimedOut: skippedTimedOut ?? this.skippedTimedOut,
    truncated: truncated ?? this.truncated,
    capped: capped ?? this.capped,
    budgetReached: budgetReached ?? this.budgetReached,
  );
}

/// Where a view keeps its last list on the phone ([ScreenSnapshots]): the
/// connection and the profile active when it was opened. The read itself
/// spans every profile (Desktop `listAllProfileSessions`), but what is kept
/// belongs to that profile, like every other screen's: another profile, or
/// another instance, never paints it.
@immutable
final class GlobalArtifactsKept {
  const GlobalArtifactsKept(this.connection, this.profile);

  final SavedConnection connection;

  /// Voided by a profile switch: nothing is painted or kept for it after.
  final ProfileReadTicket profile;
}

/// What one connection's view had read, kept in memory so reopening it
/// shows the same list without reading again.
class _Snapshot {
  _Snapshot(this.sessions, this.read, this.state);

  final List<Session> sessions;

  /// The conversations of [sessions] read so far, by position.
  final Set<int> read;

  /// Holds the view's items: already capped at
  /// [GlobalArtifactsController.maxArtifacts].
  final GlobalArtifactsState state;
}

/// Indexes the artifacts of the recent conversations, Desktop's way: each
/// transcript in pages of [pageSize] oldest first, one page after another.
///
/// Desktop reads one conversation after another, one page in memory at a
/// time (`loadArtifactsForSessions`), and the server has no index of them.
/// On a phone that was ~37 pages in a row, ~7 s (APK 14079): here
/// [parallel] (4) conversations are read at a time, so at most that many
/// pages are in memory, and each conversation is shown as soon as it is
/// read, whatever the order they arrive in.
///
/// Bounded for a phone's data and battery, where Desktop reads its 30 most
/// recent sessions in one go:
/// - the window is the same [sessionWindow] (30) conversations, read
///   [batchSize] (10) at a time; the next batch only on request
///   ([loadMore]);
/// - a conversation is read up to [maxPagesPerSession] pages (2000 messages
///   by default) and [maxItemsPerSession] items; past that it counts as
///   [GlobalArtifactsState.truncated];
/// - a batch reads at most [batchByteBudget] bytes of transcript (32 MiB);
///   past that the conversations in hand stop after their page in flight,
///   no other starts ([GlobalArtifactsState.budgetReached]) and the next
///   batch goes on;
/// - the view, and what is kept in memory after leaving it, hold at most
///   [maxArtifacts] items;
/// - [cancel] (leaving the view) stops after the pages in flight and drops
///   the half-read conversations; [loadMore] reads them again, and only
///   them and the ones not read yet.
class GlobalArtifactsController extends ChangeNotifier {
  GlobalArtifactsController({
    required this.source,
    required this.cacheKey,
    this.sessionWindow = 30,
    this.batchSize = 10,
    this.pageSize = 100,
    this.maxPagesPerSession = 20,
    this.maxItemsPerSession = 500,
    this.batchByteBudget = 32 * 1024 * 1024,
    this.maxArtifacts = 3000,
    this.parallel = 4,
    this.kept,
  }) : assert(parallel > 0) {
    final snapshot = _memory[cacheKey];
    // A view still listing has read nothing yet: this one shows what was
    // kept and reads.
    if (snapshot != null &&
        snapshot.state.phase != GlobalArtifactsPhase.listing) {
      _sessions = snapshot.sessions;
      _read.addAll(snapshot.read);
      _state = snapshot.state.busy
          ? snapshot.state.copyWith(phase: GlobalArtifactsPhase.ready)
          : snapshot.state;
    }
    if (!hasRead) _showKept();
  }

  final GlobalArtifactsSource source;

  /// Where the last list is kept on the phone; null keeps nothing.
  final GlobalArtifactsKept? kept;

  /// Which connection's memory this view reads and writes.
  final String cacheKey;
  final int sessionWindow;
  final int batchSize;
  final int pageSize;
  final int maxPagesPerSession;
  final int maxItemsPerSession;
  final int batchByteBudget;
  final int maxArtifacts;

  /// How many conversations are read at once.
  final int parallel;

  /// The last views read, by connection; a few at most. Emptied with the
  /// app's private caches (a connection removed, its keys revoked, the
  /// profile changed) and per connection when its credentials or authority
  /// change ([forget]). A map literal keeps insertion order: the first key
  /// is the oldest.
  static final Map<String, _Snapshot> _memory = () {
    PrivateRenderCaches.register(clearMemory);
    PrivateRenderCaches.registerConnection(forget);
    return <String, _Snapshot>{};
  }();
  static const int _memoryEntries = 2;

  /// Forgets every view read.
  static void clearMemory() => _memory.clear();

  /// Forgets what was read for [connectionId].
  static void forget(String connectionId) => _memory.remove(connectionId);

  GlobalArtifactsState _state = const GlobalArtifactsState();

  /// What the view shows: the read in progress, with [_previous]'s items
  /// in place of its own until it lands.
  GlobalArtifactsState get state {
    final previous = _previous;
    return previous == null
        ? _state
        : _state.copyWith(artifacts: previous.state.artifacts);
  }

  /// What stays on screen while a read builds the next list: the last
  /// read of this process ([_previousConfirmed]) or the list kept on the
  /// phone. A refresh never empties the view (Desktop does,
  /// `app/artifacts/index.tsx:174-175`, and shows its loader on every
  /// opening, `:118`, `:352-353`).
  _Snapshot? _previous;

  /// [_previous] was read from the server by this process, not kept on
  /// the phone: only such a list stays after a failed refresh.
  bool _previousConfirmed = false;

  /// A read of this view landed (its batch ended).
  bool _landed = false;

  bool _refreshFailed = false;

  /// The last refresh failed and the view still shows the read before it.
  bool get refreshFailed => _refreshFailed;

  /// An earlier list is on screen while a read refreshes it.
  bool get showsPrevious => _previous != null;

  List<Session> _sessions = const [];

  /// The conversations of [_sessions] read (indexed, skipped or cut short),
  /// by position.
  final Set<int> _read = {};
  int _generation = 0;
  bool _disposed = false;

  /// Something was read before, in this view or an earlier one.
  bool get hasRead => _state.phase != GlobalArtifactsPhase.idle;

  void _set(GlobalArtifactsState next) {
    _state = next;
    _remember();
    if (!_disposed) notifyListeners();
  }

  void _remember() {
    _memory.remove(cacheKey);
    // While a refresh runs, the read before it is what was read: another
    // view opened meanwhile (Galería) shows it, not a half-built list.
    final previous = _previous;
    _memory[cacheKey] = previous != null && _previousConfirmed
        ? previous
        : _Snapshot(_sessions, Set.of(_read), _state);
    while (_memory.length > _memoryEntries) {
      _memory.remove(_memory.keys.first);
    }
  }

  /// The list kept on the phone for this connection and profile, shown
  /// at once when this process holds it, else as soon as the phone gives
  /// it while no read of this view has landed or failed. Never remembered
  /// in memory or kept again: it is not a read.
  void _showKept() {
    final keep = kept;
    if (keep == null || !keep.profile.isCurrent) return;
    final now = ScreenSnapshots.peek(
      keptArtifacts,
      keep.connection,
      keep.profile.owner,
    );
    if (now != null) {
      if (now.isNotEmpty) _keepShown(now);
      return;
    }
    unawaited(
      ScreenSnapshots.load(
        keptArtifacts,
        keep.connection,
        keep.profile.owner,
      ).then((list) {
        if (list == null ||
            list.isEmpty ||
            _disposed ||
            !keep.profile.isCurrent ||
            _previous != null ||
            _landed ||
            _state.artifacts.isNotEmpty ||
            _state.phase == GlobalArtifactsPhase.failed ||
            _state.phase == GlobalArtifactsPhase.ready) {
          return;
        }
        _keepShown(list);
        notifyListeners();
      }),
    );
  }

  void _keepShown(List<GlobalArtifact> list) {
    _previous = _Snapshot(
      const [],
      const {},
      GlobalArtifactsState(artifacts: List.unmodifiable(list)),
    );
    _previousConfirmed = false;
  }

  /// The list this view now holds becomes the one kept on the phone.
  void _keepRead() {
    final keep = kept;
    if (keep == null || !keep.profile.isCurrent) return;
    ScreenSnapshots.save(
      keptArtifacts,
      keep.connection,
      keep.profile.owner,
      _state.artifacts,
    );
  }

  /// Lists the recent conversations again and reads the first batch
  /// (Desktop's refresh button). What is on screen stays until the batch
  /// lands.
  Future<void> refresh() async {
    final generation = ++_generation;
    _refreshFailed = false;
    if (_previous == null && _state.phase == GlobalArtifactsPhase.ready) {
      _previous = _Snapshot(_sessions, Set.of(_read), _state);
      _previousConfirmed = true;
    }
    _set(const GlobalArtifactsState(phase: GlobalArtifactsPhase.listing));
    final List<Session> sessions;
    try {
      sessions = await source.recentSessions(sessionWindow);
    } catch (_) {
      if (generation != _generation) return;
      final previous = _previous;
      _previous = null;
      if (previous != null && _previousConfirmed) {
        // A read this process made stays, with a notice. A list kept on
        // the phone is no proof the server answers: the first failure of
        // an opening shows as it always did.
        _restore(previous);
        _refreshFailed = true;
        _set(previous.state);
      } else {
        _set(const GlobalArtifactsState(phase: GlobalArtifactsPhase.failed));
      }
      return;
    }
    if (generation != _generation) return;
    _sessions = sessions.take(sessionWindow).toList(growable: false);
    _read.clear();
    _set(
      GlobalArtifactsState(
        phase: GlobalArtifactsPhase.ready,
        listed: _sessions.length,
      ),
    );
    await _readBatch(generation);
  }

  /// Reads the next batch of conversations of the window.
  Future<void> loadMore() async {
    if (!_state.hasMore) return;
    await _readBatch(++_generation);
  }

  void _restore(_Snapshot previous) {
    _sessions = previous.sessions;
    _read
      ..clear()
      ..addAll(previous.read);
  }

  /// Stops reading after the page in flight (the view was left).
  void cancel() {
    _generation++;
    final previous = _previous;
    if (previous != null && _previousConfirmed && _state.busy) {
      // Left before the refresh landed: the read before it is still the
      // last whole one, and what reopening shows.
      _previous = null;
      _restore(previous);
      _set(previous.state);
      return;
    }
    if (_state.busy) {
      _set(
        _state.copyWith(
          phase: _state.phase == GlobalArtifactsPhase.listing
              ? GlobalArtifactsPhase.idle
              : GlobalArtifactsPhase.ready,
        ),
      );
    }
  }

  Future<void> _readBatch(int generation) async {
    // The next [batchSize] conversations not read yet, in the window's
    // order (a cancel may have left later ones read and an earlier not).
    final queue = <int>[
      for (var index = 0; index < _sessions.length; index++)
        if (!_read.contains(index)) index,
    ].take(batchSize).toList();
    if (queue.isEmpty) {
      // Nothing to read (an empty window): this read has landed.
      _landRead();
      return;
    }
    _set(
      _state.copyWith(
        phase: GlobalArtifactsPhase.indexing,
        batchEnd: queue.last + 1,
        budgetReached: false,
      ),
    );
    final budget = _Budget(batchByteBudget);
    var dealt = 0;
    bool stale() => generation != _generation || _disposed;

    Future<void> worker() async {
      while (dealt < queue.length && !budget.spent && !stale()) {
        final index = queue[dealt++];
        final read = await _readSession(index, generation, budget);
        if (read == null || stale()) return;
        _read.add(index);
        final (artifacts, dropped) = _merged(read.items, index);
        _set(
          _state.copyWith(
            artifacts: artifacts,
            indexed: _read.length,
            skipped: _state.skipped + (read.skipped ? 1 : 0),
            skippedTooLarge: _state.skippedTooLarge + (read.tooLarge ? 1 : 0),
            skippedTimedOut: _state.skippedTimedOut + (read.timedOut ? 1 : 0),
            truncated:
                _state.truncated + (read.truncated || read.overBudget ? 1 : 0),
            capped: _state.capped || dropped,
            budgetReached: _state.budgetReached || read.overBudget,
          ),
        );
      }
    }

    await Future.wait([
      for (var i = 0; i < parallel && i < queue.length; i++) worker(),
    ]);
    if (stale()) return;
    _landRead(_state.copyWith(phase: GlobalArtifactsPhase.ready));
  }

  /// A batch ended: its list replaces what was shown and is kept on the
  /// phone (once per batch, never a half-read one).
  void _landRead([GlobalArtifactsState? next]) {
    _previous = null;
    _landed = true;
    _set(next ?? _state);
    _keepRead();
  }

  /// Reads the conversation at [index] page by page. Null: the view was
  /// left or read again meanwhile, and the half-read conversation is
  /// dropped.
  Future<_SessionRead?> _readSession(
    int index,
    int generation,
    _Budget budget,
  ) async {
    final session = _sessions[index];
    final items = <String, GlobalArtifact>{};
    final read = _SessionRead();
    var offset = 0;
    for (var pages = 0; ; pages++) {
      if (pages >= maxPagesPerSession) {
        read.truncated = true;
        break;
      }
      final SessionMessagesPage page;
      try {
        page = await source.page(session, offset: offset, limit: pageSize);
      } on SessionTranscriptTooLargeException {
        read.skipped = read.tooLarge = true;
        break;
      } on TimeoutException {
        read.skipped = read.timedOut = true;
        break;
      } catch (_) {
        read.skipped = true;
        break;
      }
      if (generation != _generation || _disposed) return null;
      try {
        budget.used += _bytesOf(page);
        // The page is read oldest first; the extractor takes newest first.
        for (final item in collectChatContentChronological(
          page.messages.reversed.toList(growable: false),
        )) {
          if (items.length >= maxItemsPerSession &&
              !items.containsKey(item.value)) {
            read.truncated = true;
            break;
          }
          items.putIfAbsent(
            item.value,
            () => GlobalArtifact(item: item, session: session),
          );
        }
      } catch (error) {
        // Desktop `loadArtifactsForSessions`: a conversation that cannot
        // be read is a failure and is left out; the others still list.
        AppErrorLog.record('artifacts', error);
        read.skipped = true;
        break;
      }
      if (read.truncated) break;
      if (budget.spent) {
        read.overBudget = true;
        break;
      }
      final returned = page.rawMessageCount;
      final limit = page.limit;
      // Desktop stops on a legacy reply, an empty page or a short page.
      if (!page.paginationProvided ||
          returned == 0 ||
          limit == null ||
          returned < limit) {
        break;
      }
      offset += returned;
    }
    if (!read.skipped) read.items = items.values.toList();
    return read;
  }

  /// What a page cost on the wire, near enough: its rows as JSON (pages
  /// come without inline images, so the rows are the body).
  static int _bytesOf(SessionMessagesPage page) =>
      utf8.encode(jsonEncode(page.messages)).length;

  /// [found] (the conversation at [index] of the window, in the order
  /// found) merged into the view: newest first by the item's time, else its
  /// conversation's (Desktop `artifactTimestamp(message, session)`); equal
  /// times keep the order they were found in, earlier conversations of the
  /// window first, whichever was read first. Only [maxArtifacts] are kept;
  /// the second value says whether any was dropped.
  (List<GlobalArtifact>, bool) _merged(List<GlobalArtifact> found, int index) {
    double timeOf(GlobalArtifact artifact) {
      final when = artifact.item.timestamp;
      if (when != null) return when.millisecondsSinceEpoch / 1000;
      return artifact.session.updatedAt ?? artifact.session.startedAt;
    }

    final position = Map<Session, int>.identity();
    for (var i = 0; i < _sessions.length; i++) {
      position.putIfAbsent(_sessions[i], () => i);
    }
    int windowOf(GlobalArtifact artifact) =>
        position[artifact.session] ?? _sessions.length;

    final order = List<int>.generate(found.length, (index) => index)
      ..sort((a, b) {
        final byTime = timeOf(found[b]).compareTo(timeOf(found[a]));
        return byTime != 0 ? byTime : a.compareTo(b);
      });
    final current = _state.artifacts;
    final merged = <GlobalArtifact>[];
    var i = 0, j = 0;
    while (merged.length < maxArtifacts &&
        (i < current.length || j < order.length)) {
      final bool takeCurrent;
      if (j >= order.length) {
        takeCurrent = true;
      } else if (i >= current.length) {
        takeCurrent = false;
      } else {
        final byTime = timeOf(current[i]).compareTo(timeOf(found[order[j]]));
        takeCurrent = byTime != 0 ? byTime > 0 : windowOf(current[i]) < index;
      }
      merged.add(takeCurrent ? current[i++] : found[order[j++]]);
    }
    final dropped = i < current.length || j < order.length;
    return (List<GlobalArtifact>.unmodifiable(merged), dropped);
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }
}

/// The bytes a batch may still read, shared by the conversations read at
/// once.
final class _Budget {
  _Budget(this.limit);

  final int limit;
  int used = 0;

  bool get spent => used >= limit;
}

/// What reading one conversation found.
final class _SessionRead {
  List<GlobalArtifact> items = const [];
  bool skipped = false;
  bool tooLarge = false;
  bool timedOut = false;
  bool truncated = false;
  bool overBudget = false;
}

/// How «Artefactos» keeps its last list on the phone ([ScreenSnapshots]):
/// what a row paints (kind, name, path or URL, time) and the conversation
/// it came from (id, the title the row shows, profile), nothing of the
/// messages themselves. The newest [keptArtifactRows] rows, within
/// [keptArtifactBytes].
const keptArtifacts = ScreenSnapshotKind<List<GlobalArtifact>>(
  'artifacts',
  encode: encodeKeptArtifacts,
  decode: decodeKeptArtifacts,
);

/// Rows kept on the phone, newest first.
const int keptArtifactRows = 300;

/// Bytes of rows kept on the phone, under the store's per-screen cap
/// ([ScreenSnapshotKind.maxBytes]) with room for its envelope.
const int keptArtifactBytes = 200 * 1024;

/// A path or URL longer than this is not kept.
const int _keptValueChars = 2048;

/// A row whose link could carry a credential is not kept: a URL with a
/// user, a query or a fragment (signed links, `?token=`, `#access_token=`),
/// or a `data:` URI (its bytes are the content). Stripping the query
/// instead would keep a different link, one a tap or a copy could use
/// before the read lands; dropping it keeps every painted row exact, and
/// the read brings it back a moment later.
bool _keptValueSafe(String value) {
  if (value.isEmpty || value.length > _keptValueChars) return false;
  final lower = value.trimLeft().toLowerCase();
  if (lower.startsWith('data:')) return false;
  if (!lower.contains('://') || lower.startsWith('file://')) return true;
  final uri = Uri.tryParse(value);
  return uri != null &&
      uri.userInfo.isEmpty &&
      !uri.hasQuery &&
      !uri.hasFragment;
}

/// The Kanban dispatcher's prompt (`work kanban task t_<id>`), as
/// [Session.isKanbanJob] reads it.
final RegExp _kanbanWork = RegExp(
  r'^\s*work kanban task\s+t_\w+',
  caseSensitive: false,
);

/// The title kept for [session]: the one its row shows, never its preview
/// (a title made from the first message is kept as that title only). A row
/// that shows a generic kind keeps a title that reads back as that kind
/// ([Session.titleWith]) and still says nothing false where a raw title is
/// shown (a chat opened from the row): the dispatcher's own
/// `work kanban task t_<id>`, the server's placeholder for a job (its id or
/// source keeps it one), an internal marker for the rest.
String _keptTitle(Session session) {
  SessionGenericTitle? generic;
  final title = session.titleWith((kind) {
    generic = kind;
    return '';
  });
  return switch (generic) {
    null => title,
    SessionGenericTitle.kanbanTask =>
      (_kanbanWork.firstMatch(session.title) ??
                  _kanbanWork.firstMatch(session.preview))
              ?.group(0)
              ?.trim() ??
          'Untitled',
    SessionGenericTitle.scheduledTask => 'Untitled',
    SessionGenericTitle.conversation => '[IMPORTANT:]',
  };
}

@visibleForTesting
Object? encodeKeptArtifacts(List<GlobalArtifact> artifacts) {
  final sessions = <Map<String, Object?>>[];
  final sessionIndex = <String, int>{};
  final rows = <Map<String, Object?>>[];
  var bytes = 0;
  int cost(Object? json) => utf8.encode(jsonEncode(json)).length;
  for (final artifact in artifacts) {
    if (rows.length >= keptArtifactRows) break;
    final item = artifact.item;
    if (!_keptValueSafe(item.value) ||
        (item.href != item.value && !_keptValueSafe(item.href)) ||
        item.label.length > _keptValueChars) {
      continue;
    }
    final session = artifact.session;
    final sessionKey = '${session.profile}\u0000${session.id}';
    var index = sessionIndex[sessionKey];
    Map<String, Object?>? newSession;
    if (index == null) {
      newSession = {
        'id': session.id,
        'title': _keptTitle(session),
        'profile': ?session.profile,
        if (session.source.isNotEmpty) 'source': session.source,
        'message_count': session.messageCount,
        'started_at': session.startedAt,
        'last_active': ?session.updatedAt,
        '_lineage_root_id': ?session.lineageRootId,
      };
    }
    final row = <String, Object?>{
      'k': item.kind.name,
      'v': item.value,
      if (item.href != item.value) 'h': item.href,
      'l': item.label,
      't': ?item.timestamp?.millisecondsSinceEpoch,
      's': index ?? sessions.length,
    };
    final add = cost(row) + (newSession == null ? 0 : cost(newSession));
    if (bytes + add > keptArtifactBytes) break;
    bytes += add;
    if (newSession != null) {
      sessionIndex[sessionKey] = sessions.length;
      sessions.add(newSession);
    }
    rows.add(row);
  }
  return {'sessions': sessions, 'rows': rows};
}

@visibleForTesting
List<GlobalArtifact>? decodeKeptArtifacts(Object? json) {
  if (json is! Map) return null;
  final rawSessions = json['sessions'];
  final rawRows = json['rows'];
  if (rawSessions is! List || rawRows is! List) return null;
  final sessions = [for (final raw in rawSessions) Session.tryParse(raw)];
  final kinds = ChatContentKind.values.asNameMap();
  final artifacts = <GlobalArtifact>[];
  for (final raw in rawRows.take(keptArtifactRows)) {
    if (raw is! Map) continue;
    final kind = kinds[raw['k']];
    final value = raw['v'];
    final label = raw['l'];
    final href = raw['h'] ?? value;
    final index = raw['s'];
    final at = raw['t'];
    if (kind == null ||
        value is! String ||
        label is! String ||
        href is! String ||
        index is! int ||
        index < 0 ||
        index >= sessions.length ||
        (at != null && at is! int) ||
        !_keptValueSafe(value)) {
      continue;
    }
    final session = sessions[index];
    if (session == null) continue;
    artifacts.add(
      GlobalArtifact(
        item: ChatContentItem(
          kind: kind,
          value: value,
          href: href,
          label: label,
          timestamp: at is int ? DateTime.fromMillisecondsSinceEpoch(at) : null,
        ),
        session: session,
      ),
    );
  }
  return List.unmodifiable(artifacts);
}
