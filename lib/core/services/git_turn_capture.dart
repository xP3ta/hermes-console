// App-wide capture of the «último turno» base (lane G, 1.5.0 plan §3.2):
// [GitTurnBaselines.follow] on the activity aggregate the app already keeps
// (`ActiveChatService.globalActivity`), without touching the chat.
//
// - The folder of a session is read only on its idle→busy edge, with the
//   same Dashboard read the session detail uses (`GET /api/sessions/{id}`).
// - HEAD is read over REST (`/api/git/review/rev-parse`) on a lease of the
//   shared observer client; no WebSocket is dialled for it.
//
// The chat in front feeds its own turns through [ForegroundGitTurnFeed]
// (integration part 2) and claims its session meanwhile, so the aggregate
// does not capture the same turn again from a later roster read.
import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/git_review.dart';
import 'connection_manager.dart';
import 'git_review_gateway.dart';
import 'git_turn_baselines.dart';
import 'global_activity_aggregate.dart';
import 'shared_gateway_pool.dart';

/// Starts following [aggregate]; returns the function that stops it.
VoidCallback startGitTurnCapture({
  required GlobalActivityAggregate aggregate,
  required ConnectionManager connManager,
  GitTurnBaselines? baselines,
  SharedGatewayPool? pool,
  Future<String?> Function(SavedConnection connection, GlobalActivityScope)?
  sessionCwd,
}) {
  final target = baselines ?? GitTurnBaselines.instance;
  final gateways = pool ?? SharedGatewayPool.instance;
  final readCwd = sessionCwd ?? _dashboardSessionCwd;
  SavedConnection? connectionOf(String id) {
    for (final connection in connManager.getConnections()) {
      if (connection.id == id) return connection;
    }
    return null;
  }

  return target.follow(
    aggregate,
    cwdOf: (_) => null,
    resolveCwdOf: (scope) async {
      final connection = connectionOf(scope.connectionId);
      return connection == null ? null : readCwd(connection, scope);
    },
    gatewayOf: (id) {
      final connection = connectionOf(id);
      return connection == null
          ? null
          : _PooledLastTurnGateway(connection, gateways);
    },
  );
}

Future<String?> _dashboardSessionCwd(
  SavedConnection connection,
  GlobalActivityScope scope,
) async {
  final api = ApiClient.forConnection(connection);
  try {
    final profile = scope.profile.trim();
    final session = await api.getSession(
      scope.durableSessionId,
      profile: profile.isEmpty || profile == 'default' ? null : profile,
    );
    return session.cwd;
  } finally {
    api.close();
  }
}

/// [HermesGitLastTurnGateway] over a short lease of the connection's shared
/// observer client.
final class _PooledLastTurnGateway implements HermesGitLastTurnGateway {
  _PooledLastTurnGateway(this._connection, this._pool);

  final SavedConnection _connection;
  final SharedGatewayPool _pool;

  Future<T> _leased<T>(
    Future<T> Function(HermesGitLastTurnGateway) read,
  ) async {
    final lease = _pool.acquire(_connection);
    try {
      return await read(lease.client);
    } finally {
      lease.release();
    }
  }

  @override
  Future<String?> gitRevParse(String repoPath, {String? ref}) =>
      _leased((git) => git.gitRevParse(repoPath, ref: ref));

  @override
  Future<GitReviewList> gitReviewListSince(String repoPath, String base) =>
      _leased((git) => git.gitReviewListSince(repoPath, base));

  @override
  Future<GitReviewDiff> gitReviewDiffSince(
    String repoPath,
    GitReviewFile file,
    String base,
  ) => _leased((git) => git.gitReviewDiffSince(repoPath, file, base));
}

/// The chat in front feeding its own turns to [GitTurnBaselines] (integration
/// part 2): Desktop records a base for the session in front as for any other
/// (`$sessionStates`), and the aggregate does not hear this chat's own socket
/// in time.
///
/// - Created already busy (a chat opened mid-turn), the turn is taken as
///   running without a capture, as [GitTurnBaselines.follow] does at launch.
/// - [observe] samples [busy] on each chat change; on the idle→busy edge it
///   reads HEAD in the chat's folder ([cwd], the folder the chat's Git tab
///   keys its review by) through [gateway], over REST. Without a folder or a
///   gateway at that edge nothing is read.
/// - Its sessions are claimed ([GitTurnBaselines.claimSessions]) until
///   [dispose].
final class ForegroundGitTurnFeed {
  ForegroundGitTurnFeed({
    required this.connectionId,
    required this.sessionKey,
    required bool Function() busy,
    required Iterable<String> Function() sessionIds,
    required String? Function() cwd,
    required HermesGitLastTurnGateway? Function() gateway,
    GitTurnBaselines? baselines,
  }) : _busyOf = busy,
       _sessionIdsOf = sessionIds,
       _cwdOf = cwd,
       _gatewayOf = gateway,
       _baselines = baselines ?? GitTurnBaselines.instance {
    _sync(capture: false);
  }

  final String connectionId;

  /// The chat's own key in [GitTurnBaselines] (its idle→busy memory).
  final String sessionKey;
  final bool Function() _busyOf;
  final Iterable<String> Function() _sessionIdsOf;
  final String? Function() _cwdOf;
  final HermesGitLastTurnGateway? Function() _gatewayOf;
  final GitTurnBaselines _baselines;

  Set<String> _claimed = const {};
  bool _disposed = false;

  /// The busy flag of the last sample: at [dispose] it says whether the chat
  /// closes mid-turn (the chat is not asked again while it goes).
  bool _lastBusy = false;

  /// The capture the last [observe] started (tests await it).
  @visibleForTesting
  Future<void> pending = Future<void>.value();

  void observe() => _sync(capture: true);

  void _sync({required bool capture}) {
    if (_disposed) return;
    final ids = {
      for (final id in _sessionIdsOf())
        if (id.trim().isNotEmpty) id.trim(),
    };
    if (!setEquals(ids, _claimed)) {
      _baselines.claimSessions(connectionId, ids);
      _baselines.releaseSessions(connectionId, _claimed);
      _claimed = ids;
    }
    final gateway = capture ? _gatewayOf() : null;
    final busy = _lastBusy = _busyOf();
    pending = _baselines.observeBusy(
      connectionId: connectionId,
      sessionKey: sessionKey,
      busy: busy,
      cwd: gateway == null ? null : _cwdOf(),
      gateway: gateway,
    );
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    // Closed mid-turn: the aggregate must not capture the rest of this turn
    // even if it hears of it only now.
    _baselines.releaseSessions(connectionId, _claimed, midTurn: _lastBusy);
    _claimed = const {};
    // Forget the busy flag: a chat reopened mid-turn starts busy again
    // without a capture.
    unawaited(
      _baselines.observeBusy(
        connectionId: connectionId,
        sessionKey: sessionKey,
        busy: false,
        cwd: null,
        gateway: null,
      ),
    );
  }
}
