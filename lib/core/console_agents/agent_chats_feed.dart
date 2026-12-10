// The agent threads the Conversations list shows among the chats: the newest
// page of `session.list` and the agents' names. The connection's shared
// client is kept for [AgentChatsFeed.linger] after a read that worked, so a
// screen that refreshes often reuses one socket and one ticket, and let go at
// once after a failure. A server whose agents are not available shows none; a
// read that fails half way leaves the list as it was. Nothing is stored on the
// phone.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/connection.dart';
import 'agent_thread_controller.dart';
import 'console_agents_client.dart';
import 'console_agents_errors.dart';
import 'console_agents_hub.dart';
import 'console_agents_models.dart';

class AgentChatsFeed extends ChangeNotifier {
  AgentChatsFeed(
    this.connection, {
    required this.hub,
    this.pageSize = 100,
    this.linger = const Duration(seconds: 60),
  });

  final SavedConnection connection;
  final ConsoleAgentsHub hub;
  final int pageSize;

  /// How long the client is kept after its last read or write.
  final Duration linger;

  ConsoleAgentsLease? _held;
  Timer? _idle;
  int _using = 0;

  List<AgentSession> _sessions = const [];
  Map<String, ConsoleAgent> _agents = const {};
  bool _hasMore = false;
  bool _disposed = false;
  int _token = 0;
  int _revision = 0;

  List<AgentSession> get sessions => _sessions;

  /// The server has older threads than the ones read.
  bool get hasMore => _hasMore;

  /// Changes whenever [sessions] does.
  int get revision => _revision;

  bool get readOnly => connection.readOnly;

  ConsoleAgent? agentOf(AgentSession session) => _agents[session.agent];

  String labelOf(AgentSession session) =>
      agentOf(session)?.displayName ?? session.agent;

  Future<void> refresh() async {
    if (connection.sshGateway) return;
    final token = ++_token;
    try {
      final reached = await _with((lease) async {
        final detection = await lease.detect();
        if (!detection.available) {
          // No plugin, no service or no path the sign-in may travel on: the
          // threads read before are not offered.
          _publish(token, const [], const {}, false);
          return false;
        }
        final client = _awake(lease);
        final agents = await client.listAgents();
        final page = await client.listSessions(limit: pageSize);
        _publish(token, page, {
          for (final a in agents) a.id: a,
        }, page.length >= pageSize);
        return true;
      });
      if (reached == null) _publish(token, const [], const {}, false);
    } on Object {
      // Kept as it was.
    }
  }

  /// The lease's client, connecting. A kept one that is waiting to try again,
  /// or gave up, tries now.
  ConsoleAgentsClient _awake(ConsoleAgentsLease lease) {
    final client = lease.client;
    switch (client.status.value.state) {
      case ConsoleAgentsConnectionState.backingOff:
      case ConsoleAgentsConnectionState.failed:
        client.reconnect();
      default:
        client.start();
    }
    return client;
  }

  void _publish(
    int token,
    List<AgentSession> sessions,
    Map<String, ConsoleAgent> agents,
    bool hasMore,
  ) {
    if (_disposed || token != _token) return;
    if (sessions.isEmpty && _sessions.isEmpty && !hasMore) return;
    _sessions = List.unmodifiable(sessions);
    _agents = agents;
    _hasMore = hasMore;
    _revision++;
    notifyListeners();
  }

  Future<void> rename(AgentSession session, String title) =>
      _with((lease) async {
        final renamed = await _awake(lease).rename(session.id, title.trim());
        if (_disposed || renamed == null) return true;
        // A read in flight started before this write.
        _token++;
        _sessions = List.unmodifiable([
          for (final s in _sessions) s.id == renamed.id ? renamed : s,
        ]);
        _revision++;
        notifyListeners();
        return true;
      });

  Future<void> delete(AgentSession session) => _with((lease) async {
    await _awake(lease).deleteSession(session.id);
    if (_disposed) return true;
    _token++;
    _sessions = List.unmodifiable([
      for (final s in _sessions)
        if (s.id != session.id) s,
    ]);
    _revision++;
    notifyListeners();
    return true;
  });

  /// A lease for opening [session]: the caller releases it once the thread's
  /// route has taken its own.
  ({ConsoleAgentsLease lease, AgentThreadController thread}) open(
    AgentSession session,
  ) {
    final lease = hub.acquire(connection);
    _awake(lease);
    return (
      lease: lease,
      thread: AgentThreadController.open(lease.client, session),
    );
  }

  /// Runs [action] on the kept client, or a new one; null when this
  /// connection cannot have one. The client is kept only when [action] says it
  /// worked.
  Future<bool?> _with(Future<bool> Function(ConsoleAgentsLease) action) async {
    if (_disposed) return false;
    final ConsoleAgentsLease lease;
    try {
      lease = _held ??= hub.acquire(connection);
    } on ConsoleAgentsException {
      return null;
    }
    _idle?.cancel();
    _idle = null;
    _using++;
    var worked = false;
    try {
      return worked = await action(lease);
    } finally {
      if (--_using == 0) {
        if (worked && !_disposed) {
          _idle = Timer(linger, _letGo);
        } else {
          _letGo();
        }
      }
    }
  }

  void _letGo() {
    _idle?.cancel();
    _idle = null;
    _held?.release();
    _held = null;
  }

  @override
  void dispose() {
    _disposed = true;
    if (_using == 0) _letGo();
    super.dispose();
  }
}
