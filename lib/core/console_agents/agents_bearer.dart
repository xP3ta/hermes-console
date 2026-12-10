// The Bearer Console Agents accepts: the same token Hermes' Dashboard
// answers `GET /api/auth/me` for (console-agents `docs/PROTOCOL.md` §1.1,
// `POST /v1/ws-ticket` with `Authorization: Bearer <token de Hermes>`).
//
// 1.5.0 plan F4a: lane A (the ACP client) is written against this injected
// type only. The real provider (F4b) is
// `DashboardClient.consoleAgentsBearer` in `connection_manager.dart`, wired
// by `ConsoleAgentsHub`. It answers:
// - native login (browser OAuth or native password): the native envelope's
//   access token (`DashboardClient._nativeAccess()`);
// - loopback/standalone Dashboard with a page token: that token, sent as a
//   Bearer (`hermes_cli/web_server.py::_has_valid_session_token` accepts
//   both headers);
// - every other mode (cookie Webapp login, proxy Basic Auth, no auth): null,
//   which the client shows as "this connection cannot reach server agents".
//
// That Bearer is only what the service's own listener (a typed URL, the
// derived port) accepts. The Dashboard bridge is reached with the
// connection's ordinary Dashboard sign-in instead ([AgentsDashboardRequest]),
// cookie included.
//
// The token is a secret: it is never logged, put in an error, a URL or a
// diagnostic.
library;

import 'package:http/http.dart' as http;

/// Returns the current Bearer for Console Agents, or null when this
/// connection's auth mode cannot reach it. [forceRefresh] asks for a fresh
/// token after a 401 or a 4401 close (PROTOCOL §1.1: refresh once, then
/// retry once).
typedef AgentsBearerProvider = Future<String?> Function({bool forceRefresh});

/// One request to the Dashboard bridge, signed with the connection's own
/// Dashboard sign-in (native bearer, session cookie, page token or proxy
/// Basic Auth: whatever its other `/api` calls use), sent only to the
/// Dashboard's origin under `/api/plugins/console-agents`, without
/// following redirects. A 401 renews the sign-in and resends once.
///
/// [mayCarry] is asked before the sign-in is obtained (that can itself send
/// a password) and again right before every send; null means it said no and
/// nothing was sent. Implemented by `DashboardClient.consoleAgentsRequest`;
/// it may throw (dead sign-in, network).
typedef AgentsDashboardRequest =
    Future<http.Response?> Function(
      String method,
      Uri url, {
      required Future<bool> Function() mayCarry,
    });
