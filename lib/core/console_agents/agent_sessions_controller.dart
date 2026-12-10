// The agents of a server and their threads (plan D5 (a)): the
// «Agentes del servidor» list when [cwd] is null, and the threads of one
// project folder when it is set (`session.list {cwd}`, PROTOCOL §7, to show
// them next to the project's Hermes threads; lane P / the integrator wires
// that into the projects center).
//
// Paging: `session.list` is ordered by `updated_at` desc and `before` is the
// `updated_at` of the last row (PROTOCOL §3). Nothing is stored (D6).
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'agent_thread_controller.dart';
import 'console_agents_client.dart';
import 'console_agents_errors.dart';
import 'console_agents_models.dart';

class AgentSessionsController extends ChangeNotifier {
  AgentSessionsController(this.client, {this.cwd, this.pageSize = 50}) {
    client.status.addListener(_onStatus);
  }

  final ConsoleAgentsClient client;

  /// Project folder on the server; null lists every thread of the user.
  final String? cwd;
  final int pageSize;

  bool _disposed = false;
  bool _loading = false;
  bool _loadingMore = false;
  bool _hasMore = false;
  Object? _error;
  Object? _actionError;
  List<ConsoleAgent> _agents = const [];
  final List<AgentSession> _sessions = [];
  int _loadToken = 0;
  int _loadedGeneration = -1;

  List<ConsoleAgent> get agents => _agents;
  List<AgentSession> get sessions => List.unmodifiable(_sessions);
  bool get loading => _loading;
  bool get loadingMore => _loadingMore;
  bool get hasMore => _hasMore;

  /// Why the last load failed: a [ConsoleAgentsException] (connection) or a
  /// [ConsoleAgentsRpcException].
  Object? get error => _error;

  /// The last rename/close/delete/create that failed; cleared by
  /// [clearActionError].
  Object? get actionError => _actionError;

  ConsoleAgent? agentById(String id) {
    for (final a in _agents) {
      if (a.id == id) return a;
    }
    return null;
  }

  void clearActionError() {
    if (_actionError == null) return;
    _actionError = null;
    notifyListeners();
  }

  void _onStatus() {
    if (_disposed) return;
    final status = client.status.value;
    if (status.state == ConsoleAgentsConnectionState.failed) {
      _loading = false;
      _error = ConsoleAgentsException(
        status.failure ?? ConsoleAgentsFailureKind.unreachable,
      );
      notifyListeners();
      return;
    }
    // A new socket after a failed first load: try again by itself.
    if (status.ready &&
        _error != null &&
        status.generation != _loadedGeneration) {
      unawaited(refresh());
    }
    notifyListeners();
  }

  /// Loads the agents and the first page of threads.
  ///
  /// A client that stopped because the Bearer could not travel
  /// ([ConsoleAgentsFailureKind.insecurePath]: Tailscale was off) is asked to
  /// connect again: the path is checked again before anything is sent, so
  /// this is free when it is still closed (1.5.0 review 2, finding C). Any
  /// other terminal failure stays until «Reintentar»: `authRejected` in
  /// particular would feed the service's per-address failure bucket.
  ///
  /// With [states] the server asks each agent for its state again (a screen
  /// opened or refreshed by the person), not only what it remembers.
  Future<void> refresh({bool states = false}) async {
    final token = ++_loadToken;
    _loading = true;
    _error = null;
    notifyListeners();
    final status = client.status.value;
    if (status.state == ConsoleAgentsConnectionState.failed &&
        status.failure == ConsoleAgentsFailureKind.insecurePath) {
      client.reconnect();
    } else {
      client.start();
    }
    try {
      final agents = await client.listAgents(refresh: states);
      final page = await client.listSessions(cwd: cwd, limit: pageSize);
      if (_disposed || token != _loadToken) return;
      _agents = agents;
      _sessions
        ..clear()
        ..addAll(page);
      _hasMore = page.length >= pageSize;
      _loadedGeneration = client.status.value.generation;
    } on Object catch (error) {
      if (_disposed || token != _loadToken) return;
      _error = error;
    } finally {
      if (!_disposed && token == _loadToken) {
        _loading = false;
        notifyListeners();
      }
    }
  }

  Future<void> loadMore() async {
    if (_loadingMore || !_hasMore || _sessions.isEmpty) return;
    _loadingMore = true;
    notifyListeners();
    final token = _loadToken;
    try {
      final page = await client.listSessions(
        cwd: cwd,
        before: _sessions.last.updatedAt,
        limit: pageSize,
      );
      if (_disposed || token != _loadToken) return;
      final known = {for (final s in _sessions) s.id};
      _sessions.addAll(page.where((s) => !known.contains(s.id)));
      _hasMore = page.length >= pageSize;
    } on Object catch (error) {
      if (_disposed) return;
      _actionError = error;
    } finally {
      if (!_disposed) {
        _loadingMore = false;
        notifyListeners();
      }
    }
  }

  /// Starts a thread with [agent] in [folder] (`session.create`). Returns
  /// its controller (the caller owns and disposes it), or null on failure
  /// ([actionError]).
  Future<AgentThreadController?> createThread({
    required String agent,
    required String folder,
    String? title,
    String? account,
  }) async {
    try {
      final thread = await AgentThreadController.create(
        client,
        agent: agent,
        cwd: folder,
        title: title,
        account: account,
      );
      if (!_disposed) {
        _sessions.removeWhere((s) => s.id == thread.session.id);
        if (cwd == null || cwd == thread.session.cwd) {
          _sessions.insert(0, thread.session);
        }
        notifyListeners();
      }
      return thread;
    } on Object catch (error) {
      if (!_disposed) {
        _actionError = error;
        notifyListeners();
      }
      return null;
    }
  }

  Future<bool> rename(AgentSession session, String title) => _act(() async {
    final renamed = await client.rename(session.id, title.trim());
    if (renamed != null) _replace(renamed);
  });

  /// `session.close`: stops the agent; the thread and its history stay.
  Future<bool> close(AgentSession session) => _act(() async {
    await client.closeSession(session.id);
    _replace(session.copyWith(state: AgentSessionState.stopped));
  });

  /// `session.delete`: stops the agent and deletes the history on the server
  /// for good. The screen confirms first.
  Future<bool> delete(AgentSession session) => _act(() async {
    await client.deleteSession(session.id);
    _sessions.removeWhere((s) => s.id == session.id);
  });

  void _replace(AgentSession session) {
    final index = _sessions.indexWhere((s) => s.id == session.id);
    if (index >= 0) _sessions[index] = session;
  }

  Future<bool> _act(Future<void> Function() action) async {
    try {
      await action();
      if (!_disposed) notifyListeners();
      return true;
    } on Object catch (error) {
      if (!_disposed) {
        _actionError = error;
        notifyListeners();
      }
      return false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    client.status.removeListener(_onStatus);
    super.dispose();
  }
}
