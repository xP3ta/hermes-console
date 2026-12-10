// Wire models of Console Agents, protocol 1 (console-agents
// `docs/PROTOCOL.md` §3 and §4, pinned at c69e487). Plain values parsed
// defensively: a field of the wrong type falls back to empty instead of
// throwing, except identities (`Session.id`, `request_id`) without which a
// row cannot be addressed; those rows are dropped by the caller.
//
// Nothing here is persisted (plan D6: no agent history on the phone).
library;

/// The only protocol this client speaks (`gateway.ready.protocol`).
const int consoleAgentsProtocol = 1;

/// PROTOCOL §3 `hello.limits.max_text_bytes` when the server does not say:
/// 256 KiB, the service default.
const int consoleAgentsDefaultMaxTextBytes = 256 * 1024;

String _str(Object? v) => v is String ? v : '';
String? _strOrNull(Object? v) => v is String && v.isNotEmpty ? v : null;
bool _bool(Object? v) => v == true;
bool? _boolOrNull(Object? v) => v is bool ? v : null;
int _int(Object? v) => v is int ? v : (v is double ? v.toInt() : 0);
double _num(Object? v) => v is num ? v.toDouble() : 0;
Map<String, dynamic> _map(Object? v) =>
    v is Map<String, dynamic> ? v : const <String, dynamic>{};
List<Object?> _list(Object? v) => v is List ? v : const <Object?>[];

/// `hello` result.
final class ConsoleAgentsHello {
  const ConsoleAgentsHello({
    required this.service,
    required this.protocol,
    required this.version,
    required this.userId,
    required this.provider,
    required this.maxTextBytes,
    required this.maxFrameBytes,
    this.features = const [],
  });

  final String service;
  final int protocol;
  final String version;
  final String userId;
  final String provider;
  final int maxTextBytes;
  final int maxFrameBytes;

  /// `features` (PROTOCOL §10.1); empty on a plugin that only knows §9.
  final List<String> features;

  factory ConsoleAgentsHello.fromJson(Map<String, dynamic> json) {
    final user = _map(json['user']);
    final limits = _map(json['limits']);
    final text = _int(limits['max_text_bytes']);
    return ConsoleAgentsHello(
      service: _str(json['service']),
      protocol: _int(json['protocol']),
      version: _str(json['version']),
      userId: _str(user['id']),
      provider: _str(user['provider']),
      maxTextBytes: text > 0 ? text : consoleAgentsDefaultMaxTextBytes,
      maxFrameBytes: _int(limits['max_frame_bytes']),
      features: [
        for (final f in _list(json['features']))
          if (f is String && f.isNotEmpty) f,
      ],
    );
  }
}

/// What agents may do without asking (`settings.permissions`).
enum AgentPermissions {
  /// Commands and file changes ask first. The default.
  ask('ask'),

  /// File changes go through; commands ask.
  edits('edits'),

  /// Nothing asks.
  full('full');

  const AgentPermissions(this.wire);
  final String wire;

  static AgentPermissions? of(Object? raw) {
    for (final p in values) {
      if (p.wire == raw) return p;
    }
    return null;
  }

  static List<AgentPermissions> listOf(Object? raw) => [
    for (final v in _list(raw)) ?of(v),
  ];
}

/// `Agent.reason`. [other] for a code this app does not know.
enum AgentUnavailableReason {
  notInstalled('not_installed'),
  missingDependency('missing_dependency'),
  unsupportedVersion('unsupported_version'),
  signedOut('signed_out'),
  disabled('disabled'),
  other('');

  const AgentUnavailableReason(this.wire);
  final String wire;

  static AgentUnavailableReason? of(Object? raw) {
    if (raw is! String || raw.isEmpty) return null;
    for (final r in values) {
      if (r != other && r.wire == raw) return r;
    }
    return other;
  }
}

/// `settings.get` / `settings.set` result.
final class ConsoleAgentsSettings {
  const ConsoleAgentsSettings({
    required this.permissions,
    this.defaultCwd,
    this.threadPermissions,
    this.permissionsSaved,
  });

  /// The mode of an agent chat outside a work thread. Null when the server
  /// answers a mode this app does not know: shown as none selected, never as
  /// a stricter one than the server applies.
  final AgentPermissions? permissions;

  /// `thread_permissions` (plugin 1.2.1): the mode a work thread is born
  /// in, «full» until a mode is saved. Null from a plugin that does not say.
  final AgentPermissions? threadPermissions;

  /// `permissions_saved`: whether [permissions] was ever saved. Sending it
  /// saves it, and threads then follow it, so the app sends it only when the
  /// person picks a mode. Null from a plugin that does not say.
  final bool? permissionsSaved;

  /// The folder a new thread starts in; null when none is set.
  final String? defaultCwd;

  static ConsoleAgentsSettings fromJson(Map<String, dynamic> json) =>
      ConsoleAgentsSettings(
        permissions: AgentPermissions.of(json['permissions']),
        defaultCwd: _strOrNull(json['default_cwd']),
        threadPermissions: AgentPermissions.of(json['thread_permissions']),
        permissionsSaved: switch (json['permissions_saved']) {
          final bool saved => saved,
          _ => null,
        },
      );
}

/// `agents.list` row (PROTOCOL §3 `Agent`).
final class ConsoleAgent {
  const ConsoleAgent({
    required this.id,
    required this.label,
    required this.kind,
    required this.custom,
    required this.program,
    required this.installed,
    required this.login,
    required this.install,
    required this.mark,
    required this.continues,
    required this.asksChecked,
    bool? enabled,
    bool? detected,
    bool? available,
    this.version,
    this.minVersion,
    this.signedIn,
    this.reason,
    this.permissionsSupported = const [],
    this.preapprovedRules = false,
    this.accounts = const [],
  }) : enabled = enabled ?? true,
       detected = detected ?? installed,
       available = available ?? installed;

  /// Switched on for this server (`agents.set`). A server that does not say
  /// (service mode) has every listed agent on.
  final bool enabled;

  /// Found on the server (= [installed]).
  final bool detected;

  /// Can start a thread now, apart from [enabled].
  final bool available;

  /// The program's version, when the server could tell.
  final String? version;

  /// The oldest version the server can run, when it has one.
  final String? minVersion;

  /// Null when it cannot be told.
  final bool? signedIn;

  /// Why it is not available, as a code; null when it is.
  final AgentUnavailableReason? reason;

  /// The permission modes the server can make true for this agent; empty
  /// when it does not say.
  final List<AgentPermissions> permissionsSupported;

  /// `permission_notes: ["preapproved_rules"]` (PROTOCOL §9.8): what the
  /// agent's own rules already allow runs without a card, also outside
  /// «Everything». Any other note is ignored.
  final bool preapprovedRules;

  /// The Console Code accounts it can run with on this server (PROTOCOL
  /// §10.20, word `accounts`): `default` (the dashboard's own sign-in) and
  /// each account id. Empty for an agent without accounts.
  final List<String> accounts;

  /// The server lists the modes it can make true and «Ask» is not among
  /// them (PROTOCOL §9.5: the ACP agents the plugin cannot check).
  bool get onlyFullPermissions =>
      permissionsSupported.isNotEmpty &&
      !permissionsSupported.contains(AgentPermissions.ask);

  /// A new thread may be started with it.
  bool get usable => enabled && available;

  /// Switched on and installed, and the server says it is not signed in.
  bool get signedOut =>
      enabled && detected && reason == AgentUnavailableReason.signedOut;

  /// A thread may be started: it can start now, or only waits to be signed
  /// in (the server lets it be created; its turn says how to sign in).
  bool get offered => usable || signedOut;

  final String id;
  final String label;

  /// `builtin` or `custom`.
  final String kind;
  final bool custom;

  /// Program name only, never a server path.
  final String program;
  final bool installed;

  /// Command someone runs **on the server** to sign the agent in. Shown,
  /// never executed.
  final String login;

  /// Command to install it on the server. Shown, never executed.
  final String install;

  /// Icon name in ccode's `src/assets/agents`; empty for custom agents.
  final String mark;
  final bool continues;

  /// True when the service checks before every start that the agent asks
  /// before running commands or editing files (today only OpenCode). False:
  /// the administrator accepted it unchecked and the client warns.
  final bool asksChecked;

  String get displayName => label.isNotEmpty ? label : id;

  static ConsoleAgent? fromJson(Object? raw) {
    final json = _map(raw);
    final id = _str(json['id']);
    if (id.isEmpty) return null;
    return ConsoleAgent(
      id: id,
      label: _str(json['label']),
      kind: _str(json['kind']),
      custom: _bool(json['custom']),
      program: _str(json['program']),
      installed: _bool(json['installed']),
      login: _str(json['login']),
      install: _str(json['install']),
      mark: _str(json['mark']),
      continues: _bool(json['continues']),
      asksChecked: _bool(json['asks_checked']),
      enabled: _boolOrNull(json['enabled']),
      detected: _boolOrNull(json['detected']),
      available: _boolOrNull(json['available']),
      version: _strOrNull(json['version']),
      minVersion: _strOrNull(json['min_version']),
      signedIn: _boolOrNull(json['signed_in']),
      reason: AgentUnavailableReason.of(json['reason']),
      preapprovedRules: _list(
        json['permission_notes'],
      ).contains('preapproved_rules'),
      permissionsSupported: AgentPermissions.listOf(
        json['permissions_supported'],
      ),
      accounts: [
        for (final a in _list(json['accounts']))
          if (a is String && a.isNotEmpty) a,
      ],
    );
  }
}

enum AgentSessionState { starting, idle, running, stopped, unknown }

AgentSessionState agentSessionStateOf(Object? raw) => switch (raw) {
  'starting' => AgentSessionState.starting,
  'idle' => AgentSessionState.idle,
  'running' => AgentSessionState.running,
  'stopped' => AgentSessionState.stopped,
  _ => AgentSessionState.unknown,
};

/// PROTOCOL §3 `Session`: an agent thread on the server.
final class AgentSession {
  const AgentSession({
    required this.id,
    required this.agent,
    required this.cwd,
    required this.title,
    required this.agentSession,
    required this.model,
    required this.state,
    required this.createdAt,
    required this.updatedAt,
    required this.lastSeq,
    this.work,
    this.role,
    this.permissions,
    this.host,
    this.account,
  });

  /// `cas_` + 22 base64url, minted by the service.
  final String id;
  final String agent;
  final String cwd;
  final String title;
  final String agentSession;
  final String model;
  final AgentSessionState state;

  /// Unix seconds (float), as the server sends them. [updatedAt] is also the
  /// `before` cursor of `session.list`.
  final double createdAt;
  final double updatedAt;
  final int lastSeq;

  /// The thread (`wrk_…`) this session belongs to (§10.4); null for a loose
  /// session.
  final String? work;

  /// `code` or `review` inside [work].
  final String? role;

  /// This session's own permissions (`session_permissions`); null when the
  /// server does not say.
  final AgentPermissions? permissions;

  /// The computer it runs on (`local` or a `hst_…` id).
  final String? host;

  /// The Console Code account it runs with (§10.20); null = the dashboard's
  /// own sign-in.
  final String? account;

  static AgentSession? fromJson(Object? raw) {
    final json = _map(raw);
    final id = _str(json['id']);
    if (id.isEmpty) return null;
    return AgentSession(
      id: id,
      agent: _str(json['agent']),
      cwd: _str(json['cwd']),
      title: _str(json['title']),
      agentSession: _str(json['agent_session']),
      model: _str(json['model']),
      state: agentSessionStateOf(json['state']),
      createdAt: _num(json['created_at']),
      updatedAt: _num(json['updated_at']),
      lastSeq: _int(json['last_seq']),
      work: _strOrNull(json['work']),
      role: _strOrNull(json['role']),
      permissions: AgentPermissions.of(json['permissions']),
      host: _strOrNull(json['host']),
      account: _strOrNull(json['account']),
    );
  }

  AgentSession copyWith({
    String? title,
    String? model,
    AgentSessionState? state,
    String? agentSession,
    String? work,
    String? role,
    AgentPermissions? permissions,
  }) => AgentSession(
    id: id,
    agent: agent,
    cwd: cwd,
    title: title ?? this.title,
    agentSession: agentSession ?? this.agentSession,
    model: model ?? this.model,
    state: state ?? this.state,
    createdAt: createdAt,
    updatedAt: updatedAt,
    lastSeq: lastSeq,
    work: work ?? this.work,
    role: role ?? this.role,
    permissions: permissions ?? this.permissions,
    host: host,
    account: account,
  );
}

/// One event of a session, live (`method:"event"`) or stored
/// (`StoredEvent` in `session.create/resume/history`): the same shape.
final class AgentEvent {
  const AgentEvent({
    required this.sessionId,
    required this.seq,
    required this.type,
    required this.payload,
    this.ts = 0,
  });

  final String sessionId;

  /// Per session, from 1, never repeated. 0 only for a malformed row, which
  /// the thread controller ignores.
  final int seq;
  final String type;
  final Map<String, dynamic> payload;
  final double ts;

  /// The same event at [time] (epoch seconds).
  AgentEvent at(double time) => AgentEvent(
    sessionId: sessionId,
    seq: seq,
    type: type,
    payload: payload,
    ts: time,
  );

  static AgentEvent? stored(String sessionId, Object? raw) {
    final json = _map(raw);
    final type = _str(json['type']);
    final seq = _int(json['seq']);
    if (type.isEmpty || seq <= 0) return null;
    return AgentEvent(
      sessionId: sessionId,
      seq: seq,
      type: type,
      payload: _map(json['payload']),
      ts: _num(json['ts']),
    );
  }

  static List<AgentEvent> storedList(String sessionId, Object? raw) => [
    for (final row in _list(raw)) ?AgentEvent.stored(sessionId, row),
  ];
}

/// The two answers an approval card offers (PROTOCOL §3 `approval.respond`).
/// There is deliberately no «always» or «session»: the service never offers
/// them and this type cannot express them.
enum AgentApprovalChoice {
  once('once'),
  deny('deny');

  const AgentApprovalChoice(this.wire);
  final String wire;
}

/// `approval.request` payload, also each row of `open_approvals`.
final class AgentApprovalRequest {
  const AgentApprovalRequest({
    required this.requestId,
    required this.title,
    required this.command,
    required this.choices,
    required this.cwd,
    this.subagentId,
    this.subagentName,
    this.helperBy,
    this.helperAgent,
    this.commandFull,
    this.commandTruncated = false,
    this.commandChars,
    this.helperGoal,
    this.helperContext,
    this.files,
    this.filesTotal,
    this.diffIncomplete = false,
    this.grantRoot,
    this.grantRootTruncated = false,
  });

  final String requestId;
  final String title;

  /// One line, at most 2000 characters, spaces folded (PROTOCOL §3).
  final String command;

  /// §10.25 (`cards_full`): the exact command the agent will run, lines
  /// kept, when [command] is not all of it (≤ 32 768 characters).
  final String? commandFull;

  /// §10.25: even [commandFull] is cut; [commandChars] is the whole length.
  final bool commandTruncated;
  final int? commandChars;

  /// §10.25: what a helper's card gives the helper, whole: its goal and its
  /// context (null when none).
  final String? helperGoal;
  final String? helperContext;

  /// What the card shows as the command: the whole one when it came.
  String get shownCommand => commandFull ?? command;

  /// A plugin without `cards_full` cut a command at 2000 characters (ACP's
  /// at 160) and ended it in «…» without saying so: such a line may not be
  /// all of it.
  bool get maybeCut =>
      commandFull == null &&
      !commandTruncated &&
      command.endsWith('…') &&
      const {160, 2000}.contains(command.runes.length);

  /// `approval.request.helper` (§10.24): the plugin's card to let [helperBy]
  /// start [helperAgent] as its helper; null on any other card.
  final String? helperBy;
  final String? helperAgent;

  /// `approval.request.subagent` (PROTOCOL §10.17): the helper that asks (or
  /// that is asked for), null for the agent itself.
  final String? subagentId;
  final String? subagentName;

  /// The server's `choices` intersected with [AgentApprovalChoice]: a
  /// `["deny"]` card shows no «Allow once». Any other value is dropped.
  final List<AgentApprovalChoice> choices;
  final String cwd;

  /// §10.26 (`cards_diff`): the files a change card is about, with their
  /// diffs (at most 50; [filesTotal] counts them all). Null when the card
  /// does not say. All of it is the agent's text: shown as plain text only.
  final List<AgentFileChange>? files;
  final int? filesTotal;

  /// §10.26: some file is missing, cut or not shown.
  final bool diffIncomplete;

  /// §10.26 (1.2.0-c53): Codex asks to write under this folder for the rest
  /// of the session; such a card can only be denied.
  final String? grantRoot;
  final bool grantRootTruncated;

  static AgentApprovalRequest? fromJson(Object? raw) {
    final json = _map(raw);
    final id = _str(json['request_id']);
    if (id.isEmpty) return null;
    final offered = {for (final c in _list(json['choices'])) _str(c)};
    return AgentApprovalRequest(
      requestId: id,
      title: _str(json['title']),
      command: _str(json['command']),
      choices: [
        for (final c in AgentApprovalChoice.values)
          if (offered.contains(c.wire)) c,
      ],
      cwd: _str(json['cwd']),
      subagentId: _strOrNull(_map(json['subagent'])['id']),
      subagentName: _strOrNull(_map(json['subagent'])['name']),
      helperBy: _strOrNull(_map(json['helper'])['by']),
      helperAgent: _strOrNull(_map(json['helper'])['agent']),
      commandFull: _strOrNull(json['command_full']),
      commandTruncated: json['command_truncated'] == true,
      commandChars: json['command_chars'] is num
          ? (json['command_chars'] as num).toInt()
          : null,
      helperGoal: _strOrNull(_map(json['helper'])['goal']),
      helperContext: _strOrNull(_map(json['helper'])['context']),
      files: json['files'] is List
          ? [for (final f in _list(json['files'])) ?AgentFileChange.fromJson(f)]
          : null,
      filesTotal: json['files_total'] is num
          ? (json['files_total'] as num).toInt()
          : null,
      diffIncomplete: json['diff_incomplete'] == true,
      grantRoot: _strOrNull(json['grant_root']),
      grantRootTruncated: json['grant_root_truncated'] == true,
    );
  }
}

/// What a change card says of one file (`FileChange`, PROTOCOL §10.26).
final class AgentFileChange {
  const AgentFileChange({
    required this.path,
    required this.kind,
    this.outside = false,
    this.realPath,
    this.movePath,
    this.moveOutside = false,
    this.diff,
    this.fragment = false,
    this.replaceAll = false,
    this.masked = false,
    this.truncated = false,
    this.pathTruncated = false,
    this.omitted,
  });

  /// Relative to the thread's folder, or absolute (or `~/…`) outside it.
  final String path;

  /// `add`, `update`, `delete`, `rename`, `write` (or what a newer plugin
  /// says).
  final String kind;
  final bool outside;

  /// Where a symbolic link really takes the change (absolute).
  final String? realPath;
  final String? movePath;
  final bool moveOutside;

  /// A unified diff, mostly without `---`/`+++` headers; `""` when no line
  /// changes; null with [omitted].
  final String? diff;

  /// Line numbers count inside the replaced piece, not the file.
  final bool fragment;
  final bool replaceAll;

  /// Secrets were hidden (`••••`).
  final bool masked;
  final bool truncated;
  final bool pathTruncated;

  /// `credential`, `binary`, `too_large`, `unavailable`.
  final String? omitted;

  static AgentFileChange? fromJson(Object? raw) {
    final json = _map(raw);
    final path = _str(json['path']);
    if (path.isEmpty) return null;
    return AgentFileChange(
      path: path,
      kind: _str(json['kind']),
      outside: json['outside'] == true,
      realPath: _strOrNull(json['real_path']),
      movePath: _strOrNull(json['move_path']),
      moveOutside: json['move_outside'] == true,
      diff: json['diff'] is String ? json['diff'] as String : null,
      fragment: json['fragment'] == true,
      replaceAll: json['replace_all'] == true,
      masked: json['masked'] == true,
      truncated: json['truncated'] == true,
      pathTruncated: json['path_truncated'] == true,
      omitted: _strOrNull(json['omitted']),
    );
  }
}

/// `session.models` option.
final class AgentModelOption {
  const AgentModelOption({
    required this.id,
    required this.label,
    required this.detail,
  });
  final String id;
  final String label;
  final String detail;

  static AgentModelOption? fromJson(Object? raw) {
    final json = _map(raw);
    final id = _str(json['id']);
    if (id.isEmpty) return null;
    return AgentModelOption(
      id: id,
      label: _str(json['label']),
      detail: _str(json['detail']),
    );
  }
}

/// `session.commands` row: a `/command` the agent understands.
final class AgentSlashCommand {
  const AgentSlashCommand({
    required this.name,
    required this.description,
    required this.hint,
  });
  final String name;
  final String description;
  final String hint;

  static AgentSlashCommand? fromJson(Object? raw) {
    final json = _map(raw);
    final name = _str(json['name']);
    if (name.isEmpty) return null;
    return AgentSlashCommand(
      name: name,
      description: _str(json['description']),
      hint: _str(json['hint']),
    );
  }
}

/// `session.resume` result.
final class AgentResumeResult {
  const AgentResumeResult({
    required this.session,
    required this.events,
    required this.more,
    required this.openApprovals,
    required this.running,
    this.subscription,
  });
  final AgentSession session;
  final List<AgentEvent> events;
  final bool more;
  final List<AgentApprovalRequest> openApprovals;
  final bool running;

  /// This follow of the session (PROTOCOL §10.19, word `subscriptions`): sent
  /// back in `session.detach` so that only this follow ends. Null on a server
  /// without the word.
  final String? subscription;
}

/// `session.history` page.
final class AgentHistoryPage {
  const AgentHistoryPage({required this.events, required this.more});
  final List<AgentEvent> events;
  final bool more;
}

/// Helpers shared by the parsers of results.
abstract final class AgentWire {
  static String str(Object? v) => _str(v);
  static String? strOrNull(Object? v) => _strOrNull(v);
  static bool boolean(Object? v) => _bool(v);
  static int integer(Object? v) => _int(v);
  static Map<String, dynamic> map(Object? v) => _map(v);
  static List<Object?> list(Object? v) => _list(v);
}
