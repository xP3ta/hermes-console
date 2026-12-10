// «Actualizar las herramientas de este bot» (PROTOCOL §10.12, 1.2.0-c2): a
// Bot Chat that existed before the plugin was switched on keeps its old list
// of tools. Hermes' own RPC `reload.mcp {session_id, confirm: true}` makes the
// live chats of the dashboard read them again. It is the same call the
// «Extensiones» screen already makes ([TuiGatewayClient.reloadMcp]); here it
// only runs behind an explicit button, because it restarts the dashboard's MCP
// servers and the next message re-sends the whole prompt (no cache).
//
// It talks to Hermes, so it lives outside `console_agents/` (a project test
// keeps that folder off the gateway).
library;

import 'package:flutter/foundation.dart';

import '../models/connection.dart';
import '../services/shared_gateway_pool.dart';

typedef WorkBotToolsReload =
    Future<void> Function(SavedConnection connection, {String? session});

/// Test seam: what the button would call.
@visibleForTesting
WorkBotToolsReload? debugWorkReloadBotTools;

/// Asks the dashboard of [connection] to load its MCP tools again, for the
/// chat [session] of the bot (Hermes uses it only to reach a chat that runs
/// on a compute host; every live chat is refreshed anyway). The caller has
/// already asked the owner.
Future<void> reloadWorkBotTools(
  SavedConnection connection, {
  String? session,
}) async {
  final override = debugWorkReloadBotTools;
  if (override != null) return override(connection, session: session);
  final lease = SharedGatewayPool.instance.acquire(connection);
  try {
    await lease.client.reloadMcp(
      runtimeSessionId: session ?? '',
      confirmed: true,
    );
  } finally {
    lease.release();
  }
}
