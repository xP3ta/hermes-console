// The server's own Hermes routes that the thread screens read: connected
// apps, MCP servers and the `gh` session. Never the plugin, and the same
// repository the «Capacidades» screens use. What talks to Hermes stays out
// of `console_agents/`, which only reaches the agents plugin.
library;

import 'package:flutter/foundation.dart';

import '../capabilities/capabilities_adapters.dart';
import '../capabilities/capabilities_repository.dart';
import '../models/connection.dart';
import '../models/git_hub.dart';
import '../services/connection_manager.dart' show DashboardClient;
import '../services/shared_gateway_pool.dart';

/// Test seam: the capabilities of a server.
@visibleForTesting
CapabilitiesRepository Function(SavedConnection connection)?
debugWorkCapabilities;

class WorkHermes {
  WorkHermes(this.connection);

  final SavedConnection connection;
  DashboardClient? _dashboard;
  SharedGatewayLease? _lease;
  CapabilitiesRepository? _repository;

  CapabilitiesRepository get capabilities =>
      _repository ??= debugWorkCapabilities?.call(connection) ?? _build();

  CapabilitiesRepository _build() {
    final dashboard = _dashboard = DashboardClient.lazy(connection);
    final lease = _lease = SharedGatewayPool.instance.acquire(connection);
    return CapabilitiesRepository(
      rest: DashboardCapabilitiesRest(dashboard, readOnly: connection.readOnly),
      rpc: gatewayCapabilitiesRpc(lease.client),
    );
  }

  /// `GET /api/git/gh-auth`.
  Future<GitGhAuth> githubAuth() async =>
      GitGhAuth.fromJson(await capabilities.rest.get('git/gh-auth'));

  void dispose() {
    _lease?.release();
    _dashboard?.close();
  }
}
