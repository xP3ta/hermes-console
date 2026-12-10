// Failures of the Console Agents client. Every message here is built from a
// fixed kind and, at most, the server's own `error.message` of a JSON-RPC
// answer: never from a transport exception, whose text carries the upgrade
// URI (and with it `?ticket=`), nor from anything holding the Bearer.
library;

/// Why the client cannot talk to the service at all (connection level).
enum ConsoleAgentsFailureKind {
  /// This connection's auth mode has no Bearer Console Agents accepts
  /// (plan §3.4: cookie Webapp login, proxy Basic Auth, no auth).
  authUnsupported,

  /// The Bearer was refused, refreshed once and refused again (PROTOCOL
  /// §1.1). Terminal: retrying would only feed the server's per-address
  /// failure bucket, which other clients share.
  authRejected,

  /// `gateway.ready.protocol` is not [consoleAgentsProtocol].
  unsupportedVersion,

  /// The URL is not usable: no host, an unknown scheme, or cleartext
  /// `http://` towards a public address (same policy as the Dashboard,
  /// `TransportPrivacy`).
  badEndpoint,

  /// The URL is fine but the Hermes Bearer may not travel to it now: neither
  /// TLS nor loopback, and not a Tailscale address with the tunnel up
  /// (`ConsoleAgentsEndpoint.carriesCredentials`). Nothing was sent. Not
  /// the person's typing: a derived URL ends here too, and so does a
  /// Tailscale one while the tunnel is down, so a refresh tries again
  /// (`AgentSessionsController.refresh`) once the path may be back.
  insecurePath,

  /// HTTP 403 `origin`. The client never sends `Origin`; a proxy added it.
  originRefused,

  /// HTTP 429 `rate_limited` (tickets or auth failures): back off.
  rateLimited,

  /// HTTP 429 `too_many_connections`: this identity holds 8 sockets.
  tooManyConnections,

  /// HTTP 503 `identity_unavailable`: Hermes does not answer the service.
  identityUnavailable,

  /// The Dashboard bridge answers but its service does not (PLUGIN.md
  /// §2.2: `service_not_running`, `service_untrusted`, … or
  /// `isolation_host`). Transient: the service may come back; screens ask
  /// `GET /v1/status` again before reconnecting.
  serviceUnavailable,

  /// The agents plugin is switched off (WebSocket close 4403
  /// `plugin disabled`) or the Dashboard no longer has it. Only switching it
  /// on helps, so nothing retries on its own.
  pluginDisabled,

  /// Network error, timeout or unexpected answer.
  unreachable,
}

/// Connection-level failure. [toString] never contains a token, a ticket or
/// a URL.
final class ConsoleAgentsException implements Exception {
  const ConsoleAgentsException(this.kind);

  final ConsoleAgentsFailureKind kind;

  /// Whether reconnecting later can help (as opposed to a state only the
  /// person can change: sign in again, fix the URL, update the service).
  bool get transient => switch (kind) {
    ConsoleAgentsFailureKind.rateLimited ||
    ConsoleAgentsFailureKind.tooManyConnections ||
    ConsoleAgentsFailureKind.identityUnavailable ||
    ConsoleAgentsFailureKind.serviceUnavailable ||
    ConsoleAgentsFailureKind.unreachable => true,
    _ => false,
  };

  @override
  String toString() => 'ConsoleAgentsException(${kind.name})';
}

/// `error.data.reason` of a JSON-RPC answer (PROTOCOL §2).
enum ConsoleAgentsRpcReason {
  notFound('not_found'),
  forbiddenCwd('forbidden_cwd'),
  unknownAgent('unknown_agent'),
  notInstalled('not_installed'),
  limit('limit'),
  busy('busy'),
  notRunning('not_running'),
  tooLarge('too_large'),
  refused('refused'),
  rateLimited('rate_limited'),
  unauthenticated('unauthenticated'),
  internal('internal'),

  // PROTOCOL §10.16.
  confirmRequired('confirm_required'),
  botForbidden('bot_forbidden'),
  notProposed('not_proposed'),
  noWorktree('no_worktree'),
  notARepo('not_a_repo'),
  hostUntrusted('host_untrusted'),
  hostUnreachable('host_unreachable'),
  fingerprintMismatch('fingerprint_mismatch'),
  forgeMissing('forge_missing'),
  forgeSignedOut('forge_signed_out'),
  unsupportedOnHost('unsupported_on_host'),
  unavailable('unavailable'),
  taskRequired('task_required'),
  aboveParent('above_parent'),
  outsideFolder('outside_folder'),

  // PROTOCOL §10.17.
  unsupportedChild('unsupported_child'),
  helperDepth('helper_depth'),

  /// -32600/-32601/-32602/-32700 or a reason this client does not know.
  other('');

  const ConsoleAgentsRpcReason(this.wire);
  final String wire;

  static ConsoleAgentsRpcReason of(Object? raw) {
    for (final r in values) {
      if (r != other && r.wire == raw) return r;
    }
    return other;
  }
}

/// A JSON-RPC error answer. [message] is the service's own text (PROTOCOL
/// §2: `refused` explains itself, e.g. «OpenCode is still answering; Stop
/// first»); the service never puts the Bearer or the ticket in it.
final class ConsoleAgentsRpcException implements Exception {
  const ConsoleAgentsRpcException({
    required this.method,
    required this.code,
    required this.reason,
    required this.message,
    this.login,
    this.parent,
    this.data = const {},
  });

  final String method;
  final int code;
  final ConsoleAgentsRpcReason reason;
  final String message;

  /// `data.parent` of `unsupported_child` (§10.17): the session to write to
  /// (or stop) instead of a helper that does not allow it.
  final String? parent;

  /// The whole `error.data` (e.g. §10.23 `handled`, `retry`), never shown
  /// as is.
  final Map<String, dynamic> data;

  /// `data.login`: the command to run on the server, when a refusal says how
  /// to sign in by SSH (`forges.login`, §10.10). Shown, never executed.
  final String? login;

  /// The request was not executed and may be sent again later.
  bool get retryable =>
      reason == ConsoleAgentsRpcReason.rateLimited ||
      reason == ConsoleAgentsRpcReason.unauthenticated;

  @override
  String toString() =>
      'ConsoleAgentsRpcException($method, $code, ${reason.name})';
}

/// Refused on the phone before sending: the connection is read-only and
/// [method] is not a read (1.5.0 review 1, finding 3). Nothing was sent.
final class ConsoleAgentsReadOnly implements Exception {
  const ConsoleAgentsReadOnly(this.method);
  final String method;
  @override
  String toString() => 'ConsoleAgentsReadOnly($method)';
}

/// The socket went away (or was never there) while a request waited. For a
/// write such as `session.send` the outcome is unknown: it may have run.
final class ConsoleAgentsDisconnected implements Exception {
  const ConsoleAgentsDisconnected(this.method);
  final String method;
  @override
  String toString() => 'ConsoleAgentsDisconnected($method)';
}

/// Refused on the phone before sending: the text is over
/// `hello.limits.max_text_bytes` (UTF-8 bytes).
final class ConsoleAgentsTextTooLarge implements Exception {
  const ConsoleAgentsTextTooLarge(this.bytes, this.limit);
  final int bytes;
  final int limit;
  @override
  String toString() => 'ConsoleAgentsTextTooLarge($bytes > $limit)';
}

/// The server answered `limit`: too many sessions, or no room for one more
/// agent.
bool isAgentLimit(Object? error) =>
    error is ConsoleAgentsRpcException &&
    error.reason == ConsoleAgentsRpcReason.limit;
