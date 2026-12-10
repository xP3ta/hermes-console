import 'dart:async';

import 'package:flutter/foundation.dart';

import 'git_review_gateway.dart';
import 'global_activity_aggregate.dart';

/// The HEAD of a folder when its last turn began: the base of the «último
/// turno» review scope (Desktop `store/review.ts`: `$reviewTurnBase`,
/// `recordTurnBase`, and the `$sessionStates` subscription).
///
/// Desktop captures it once per turn, on the idle→busy edge of every
/// session (not only the one in front), with `rev-parse HEAD` in the
/// session's cwd, before the turn commits anything. Best effort, same as
/// Desktop: a phone that was not listening when a turn began has no base
/// for it and the scope shows empty with an explanation, never a guessed
/// diff.
///
/// Memory only. Keys are the connection plus the trimmed cwd; a cwd that
/// differs in any byte (trailing slash, symlink) simply misses.
class GitTurnBaselines extends ChangeNotifier {
  GitTurnBaselines({this.maxEntries = 8});

  static final GitTurnBaselines instance = GitTurnBaselines();

  /// Desktop's `MAX_TURN_BASES`: beyond it the least recently captured
  /// folder is dropped.
  final int maxEntries;

  /// Oldest capture first (a re-captured folder moves to the end).
  final Map<String, String> _bySlot = {};

  /// Busy flag last seen per session, for the idle→busy edge.
  final Map<String, bool> _busyBySession = {};

  /// Sessions the chat in front feeds itself (`ForegroundGitTurnFeed`),
  /// by connection and durable id, with a count per claimer.
  final Map<String, int> _claims = {};

  /// Sessions whose chat closed with a turn still running (same keys as
  /// [_claims]). The aggregate may not have heard that turn yet (a late
  /// roster): its first sight of it would look like an idle→busy edge and
  /// read a HEAD that already holds the turn's commits. Held like a claim
  /// until the aggregate sees the session idle or drops it.
  final Set<String> _releasedMidTurn = {};

  /// Capture order: each idle→busy edge (and each direct [record]) takes the
  /// next number, and a slot keeps the number of the capture its base came
  /// from. A slow HEAD read that comes back after a newer turn's read of the
  /// same folder is dropped instead of replacing the newer base.
  int _captureSeq = 0;
  final Map<String, int> _slotSeq = {};

  static String _slot(String connectionId, String cwd) =>
      '$connectionId\n${cwd.trim()}';

  static String _claimKey(String connectionId, String durableId) =>
      '$connectionId\n${durableId.trim()}';

  /// The chat in front captures the turns of [durableIds] itself, from its
  /// own socket. While claimed, [follow] keeps their busy flag without a
  /// capture: the aggregate can hear the same turn later (a roster refresh
  /// from the list under the chat) and its own idle→busy edge would replace
  /// the base with a HEAD that already holds the turn's commits.
  void claimSessions(String connectionId, Iterable<String> durableIds) {
    for (final id in durableIds) {
      if (id.trim().isEmpty) continue;
      final key = _claimKey(connectionId, id);
      _claims[key] = (_claims[key] ?? 0) + 1;
    }
  }

  /// Undoes one [claimSessions] of the same ids. [midTurn]: the claimer goes
  /// while their turn is still running; see [_releasedMidTurn]. The last
  /// claimer going idle lifts an earlier mid-turn hold: whoever closed now
  /// saw that session at rest, so the turn the hold was for is over (1.5.0
  /// review 2, finding D; the aggregate never lists an idle session, so it
  /// would not lift it itself).
  void releaseSessions(
    String connectionId,
    Iterable<String> durableIds, {
    bool midTurn = false,
  }) {
    for (final id in durableIds) {
      if (id.trim().isEmpty) continue;
      final key = _claimKey(connectionId, id);
      final count = (_claims[key] ?? 0) - 1;
      if (count > 0) {
        _claims[key] = count;
      } else {
        _claims.remove(key);
        if (midTurn) {
          _releasedMidTurn.add(key);
        } else {
          _releasedMidTurn.remove(key);
        }
      }
    }
  }

  bool _claimed(String connectionId, String durableId) {
    final key = _claimKey(connectionId, durableId);
    return _claims.containsKey(key) || _releasedMidTurn.contains(key);
  }

  /// The base sha for [cwd], or null when no turn began while listening.
  String? baseFor(String connectionId, String cwd) {
    final trimmed = cwd.trim();
    if (trimmed.isEmpty) return null;
    return _bySlot[_slot(connectionId, trimmed)];
  }

  /// Stores [sha] as the base of [cwd]; ignores anything that is not a
  /// commit sha. Re-recording the same sha changes nothing.
  void record(String connectionId, String cwd, String sha) =>
      _record(connectionId, cwd, sha, ++_captureSeq);

  void _record(String connectionId, String cwd, String sha, int seq) {
    final trimmed = cwd.trim();
    final value = sha.trim();
    if (trimmed.isEmpty || !RegExp(r'^[0-9a-f]{7,64}$').hasMatch(value)) {
      return;
    }
    final slot = _slot(connectionId, trimmed);
    // A newer turn already set this folder's base.
    if ((_slotSeq[slot] ?? -1) > seq) return;
    _slotSeq[slot] = seq;
    if (_bySlot[slot] == value) return;
    _bySlot.remove(slot);
    _bySlot[slot] = value;
    while (_bySlot.length > maxEntries) {
      _slotSeq.remove(_bySlot.keys.first);
      _bySlot.remove(_bySlot.keys.first);
    }
    notifyListeners();
  }

  /// Feeds one session's busy flag. On the idle→busy edge, with a [cwd]
  /// (or, when it is empty, the one [resolveCwd] finds, asked only on that
  /// edge), resolves HEAD there through [gateway] and records it. Returns the
  /// pending capture (tests await it); errors are swallowed: no base is the
  /// answer, as on Desktop.
  Future<void> observeBusy({
    required String connectionId,
    required String sessionKey,
    required bool busy,
    required String? cwd,
    required HermesGitLastTurnGateway? gateway,
    Future<String?> Function()? resolveCwd,
  }) async {
    final key = '$connectionId\n$sessionKey';
    final wasBusy = _busyBySession[key] ?? false;
    if (busy) {
      _busyBySession[key] = true;
    } else {
      _busyBySession.remove(key);
    }
    var folder = cwd?.trim() ?? '';
    if (!busy || wasBusy || gateway == null) return;
    // Numbered at the edge, before any await: the order of the turns, not
    // of the answers.
    final seq = ++_captureSeq;
    try {
      if (folder.isEmpty && resolveCwd != null) {
        folder = (await resolveCwd())?.trim() ?? '';
      }
      if (folder.isEmpty) return;
      final sha = await gateway.gitRevParse(folder);
      if (sha != null) _record(connectionId, folder, sha, seq);
    } catch (error) {
      debugPrint('[git] turn base capture failed (${error.runtimeType})');
    }
  }

  /// Follows every session [aggregate] tracks (the ones this phone listens
  /// to besides the open chat), capturing a base on each idle→busy edge.
  /// [cwdOf] gives a session's folder and [gatewayOf] the connection's
  /// gateway; either returning null skips that session. [resolveCwdOf]
  /// looks the folder up when [cwdOf] has none, only on an edge.
  ///
  /// The sessions already busy when following starts (a journal restored at
  /// launch) are taken as busy without a capture: their turn began before
  /// this phone heard it, and a HEAD read now could already hold its
  /// commits. Returns the function that stops following.
  VoidCallback follow(
    GlobalActivityAggregate aggregate, {
    required String? Function(GlobalActivityScope scope) cwdOf,
    required HermesGitLastTurnGateway? Function(String connectionId) gatewayOf,
    Future<String?> Function(GlobalActivityScope scope)? resolveCwdOf,
  }) {
    // The keys this follower owns: the chat in front feeds its own key into
    // the same memory, and a session the aggregate drops must not clear it.
    // Each followed key with its claim key, to end a mid-turn hold when the
    // aggregate drops the session.
    final followed = <String, String>{};
    for (final activity in aggregate.activities) {
      if (!activity.active) continue;
      final scope = activity.scope;
      final key = '${scope.connectionId}\n${scope.exactKey}';
      _busyBySession[key] = true;
      followed[key] = _claimKey(scope.connectionId, scope.durableSessionId);
    }
    void onChange() {
      final live = <String>{};
      for (final activity in aggregate.activities) {
        final scope = activity.scope;
        final key = '${scope.connectionId}\n${scope.exactKey}';
        final claimKey = _claimKey(scope.connectionId, scope.durableSessionId);
        final busy = activity.active;
        if (busy) live.add(key);
        followed[key] = claimKey;
        // The chat in front captures its own turns: only the flag is kept
        // (no gateway, no capture), so a turn still running when that chat
        // closes is not captured mid-way either, even when this is the
        // first time the aggregate hears of it.
        final claimed = _claimed(scope.connectionId, scope.durableSessionId);
        if (!busy) _releasedMidTurn.remove(claimKey);
        unawaited(
          observeBusy(
            connectionId: scope.connectionId,
            sessionKey: scope.exactKey,
            busy: busy,
            cwd: claimed ? null : cwdOf(scope),
            gateway: claimed ? null : gatewayOf(scope.connectionId),
            resolveCwd: claimed || resolveCwdOf == null
                ? null
                : () => resolveCwdOf(scope),
          ),
        );
      }
      // A session the aggregate dropped is idle now.
      for (final entry in followed.entries.toList()) {
        if (live.contains(entry.key)) continue;
        _busyBySession.remove(entry.key);
        _releasedMidTurn.remove(entry.value);
        followed.remove(entry.key);
      }
    }

    aggregate.addListener(onChange);
    return () => aggregate.removeListener(onChange);
  }

  @visibleForTesting
  void clear() {
    _bySlot.clear();
    _slotSeq.clear();
    _busyBySession.clear();
    _claims.clear();
    _releasedMidTurn.clear();
  }
}
