// Wire models of Hilos (`work`), console-agents `docs/PROTOCOL.md` §10 at
// harness-plugin 1b7e167 (plugin 1.2.0, through §10.25 / 1.2.0-c50). Fixtures pinned to
// that commit: `test/console_agents/fixtures/work/`.
//
// Parsed defensively like `console_agents_models.dart`: a field of the wrong
// type falls back instead of throwing, except identities without which a row
// cannot be addressed (a `Work.id`, a `Need.id`). Nulls the contract allows
// (a proposed thread's `agents[].session`, the missing `brief` and tasks of
// lists and `work.changed`) are kept as null, never invented.
//
// Nothing here is persisted (plan D6: no agent history on the phone).
library;

import 'console_agents_models.dart';

String _str(Object? v) => AgentWire.str(v);
String? _strOrNull(Object? v) => AgentWire.strOrNull(v);
bool _bool(Object? v) => AgentWire.boolean(v);
int _int(Object? v) => AgentWire.integer(v);
Map<String, dynamic> _map(Object? v) => AgentWire.map(v);
List<Object?> _list(Object? v) => AgentWire.list(v);

double? _numOrNull(Object? v) => v is num ? v.toDouble() : null;
int? _intOrNull(Object? v) => v is num ? v.toInt() : null;
List<String> _strings(Object? v) => [
  for (final item in _list(v))
    if (item is String && item.isNotEmpty) item,
];

T _of<T extends Enum>(
  List<T> values,
  Object? raw,
  T fallback,
  String Function(T) wire,
) {
  for (final value in values) {
    if (wire(value) == raw) return value;
  }
  return fallback;
}

/// The words of `features` (PROTOCOL §10.1). A client only calls a method of
/// §10 when its word is announced.
abstract final class WorkFeature {
  static const String work = 'work';
  static const String needs = 'needs';
  static const String bots = 'bots';
  static const String hosts = 'hosts';
  static const String issues = 'issues';
  static const String forges = 'forges';
  static const String usage = 'usage';
  static const String external = 'external';
  static const String sessionPermissions = 'session_permissions';

  /// §10.17: helpers in a tree, `subagent.*`, `work.stop {target}`.
  static const String helpers = 'helpers';

  /// §10.4 (1.2.0-c9): `work.add_agent`.
  static const String workAddAgent = 'work_add_agent';

  /// §10.9 (1.2.0-c10): `work.files` for threads on SSH computers.
  static const String hostFiles = 'host_files';

  /// §10.9 (1.2.0-c11): `work.shell` for threads on SSH computers.
  static const String hostShell = 'host_shell';

  /// §10.19: `attachments.*` and `attachments` in `work.send`/`work.create`.
  static const String workAttachments = 'work_attachments';

  /// §10.19: `repos.clone` and `repos.clone.status`.
  static const String clone = 'clone';

  /// §10.19: `work.terminal` and its socket (only where Hermes has a PTY).
  static const String workTerminal = 'work_terminal';

  /// §10.19: `webhooks.update` (edit keeping the secret).
  static const String webhooksUpdate = 'webhooks_update';

  /// §10.19: `subscription` in `session.resume`, `session.detach`.
  static const String subscriptions = 'subscriptions';

  /// §10.19: `changes.upstream` and `ahead` without a remote branch.
  static const String changesUpstream = 'changes_upstream';

  /// §10.20: Console Code accounts per agent (`agents.list[].accounts`,
  /// `account` on create/add/confirm/session.create, `usage.get.accounts`).
  static const String accounts = 'accounts';

  /// §10.21: `tool.end.tests` and `Work.tests`.
  static const String testTally = 'test_tally';

  /// §10.22: `issues.list {filter: "closed"}`.
  static const String issuesClosed = 'issues_closed';

  /// §10.22: `prs.files` and `prs.diff` for any pull request.
  static const String prFiles = 'pr_files';

  /// §10.22: `work` instead of `folder` in the forge calls, SSH threads too.
  static const String forgesWork = 'forges_work';

  /// §10.23: `work.retry`, a failed thread again by the brief's own path
  /// (external-content markers, each coder's part, attachments). Without it
  /// the app offers no «Reintentar».
  static const String workRetry = 'work_retry';

  /// §10.25: permission cards carry the whole command (`command_full`) and
  /// say when even that is cut (`command_truncated`, `command_chars`); a
  /// helper's card carries its whole `goal` and `context`. Without it a
  /// 2000-character command ending in «…» may have been cut silently.
  static const String cardsFull = 'cards_full';

  /// The owner's repositories (`repos.list`) and `repo` (`owner/name`) in
  /// the forge calls instead of a folder or a thread. Placeholder word until
  /// the plugin announces it.
  static const String repos = 'repos';

  /// §10.26: a card to change files lists them (`files`, `files_total`,
  /// `diff_incomplete`) with each one's diff; without `files` on such a card
  /// the app says it cannot show the change.
  static const String cardsDiff = 'cards_diff';

  /// §10.27: `hosts.rescan` reads a computer's key again without removing
  /// it, for `fingerprint_mismatch` and `host_untrusted`.
  static const String hostsRescan = 'hosts_rescan';
}

enum WorkState {
  proposed('proposed'),
  queued('queued'),
  running('running'),
  reviewing('reviewing'),
  done('done'),
  failed('failed'),
  stopped('stopped'),
  undone('undone'),
  unknown('');

  const WorkState(this.wire);
  final String wire;

  static WorkState of(Object? raw) => _of(values, raw, unknown, (v) => v.wire);

  /// An agent may still run (so Stop is offered).
  bool get live => this == queued || this == running || this == reviewing;

  /// Work is happening now.
  bool get working => this == running || this == reviewing;
}

/// `attention.kind` and `Need.kind` (§10.3, §10.7).
enum WorkNeedKind {
  approval('approval'),
  signedOut('signed_out'),
  proposal('proposal'),
  hostKey('host_key'),
  limit('limit'),
  unknown('');

  const WorkNeedKind(this.wire);
  final String wire;

  static WorkNeedKind of(Object? raw) =>
      _of(values, raw, unknown, (v) => v.wire);
}

final class WorkAttention {
  const WorkAttention({
    required this.kind,
    this.session,
    this.requestId,
    this.since,
  });

  final WorkNeedKind kind;
  final String? session;
  final String? requestId;
  final double? since;

  static WorkAttention? fromJson(Object? raw) {
    final json = _map(raw);
    if (json.isEmpty) return null;
    return WorkAttention(
      kind: WorkNeedKind.of(json['kind']),
      session: _strOrNull(json['session']),
      requestId: _strOrNull(json['request_id']),
      since: _numOrNull(json['since']),
    );
  }
}

/// Who created a thread (`created_by`).
final class WorkCreatedBy {
  const WorkCreatedBy({
    this.kind = 'owner',
    this.profile,
    this.label,
    this.session,
    this.client,
  });

  final String kind;
  final String? profile;
  final String? label;
  final String? session;
  final String? client;

  bool get isBot => kind == 'bot';

  static WorkCreatedBy fromJson(Object? raw) {
    final json = _map(raw);
    return WorkCreatedBy(
      kind: _str(json['kind']),
      profile: _strOrNull(json['profile']),
      label: _strOrNull(json['label']),
      session: _strOrNull(json['session']),
      client: _strOrNull(json['client']),
    );
  }
}

/// Where a thread came from (`origin`).
final class WorkOrigin {
  const WorkOrigin({
    this.kind = 'none',
    this.session,
    this.url,
    this.ref,
    this.title,
  });

  /// `chat`, `issue`, `sentry`, `linear`, `external` or `none`.
  final String kind;

  /// The Hermes chat it hangs from, if any.
  final String? session;
  final String? url;
  final String? ref;
  final String? title;

  static WorkOrigin fromJson(Object? raw) {
    final json = _map(raw);
    return WorkOrigin(
      kind: _strOrNull(json['kind']) ?? 'none',
      session: _strOrNull(json['session']),
      url: _strOrNull(json['url']),
      ref: _strOrNull(json['ref']),
      title: _strOrNull(json['title']),
    );
  }

  Map<String, dynamic> toJson() => {
    'kind': kind,
    'session': ?session,
    'url': ?url,
    'ref': ?ref,
    'title': ?title,
  };
}

final class WorkHostRef {
  const WorkHostRef({this.id = 'local', this.kind = 'local', this.label = ''});

  final String id;
  final String kind;
  final String label;

  bool get isSsh => kind == 'ssh';

  static WorkHostRef fromJson(Object? raw) {
    final json = _map(raw);
    return WorkHostRef(
      id: _strOrNull(json['id']) ?? 'local',
      kind: _strOrNull(json['kind']) ?? 'local',
      label: _str(json['label']),
    );
  }
}

final class WorkTreeRef {
  const WorkTreeRef({
    required this.path,
    this.branch = '',
    this.base = '',
    this.repoRoot = '',
    this.created,
  });

  final String path;
  final String branch;
  final String base;
  final String repoRoot;

  /// §10.25: true when the thread made [branch], false when it was already
  /// there (the owner's own, or one of that name Hermes reused); null on a
  /// thread stored before. Undoing deletes the branch only when true.
  final bool? created;

  /// The thread works in the repository's own folder (a branch that was
  /// already checked out there): there is no copy of its own to undo, and
  /// the plugin refuses `work.undo` (§10.25).
  bool get inRepoRoot => repoRoot.isNotEmpty && path == repoRoot;

  static WorkTreeRef? fromJson(Object? raw) {
    final json = _map(raw);
    final path = _str(json['path']);
    if (path.isEmpty) return null;
    return WorkTreeRef(
      path: path,
      branch: _str(json['branch']),
      base: _str(json['base']),
      repoRoot: _str(json['repo_root']),
      created: json['created'] is bool ? json['created'] as bool : null,
    );
  }
}

/// How an agent takes a correction while it works (`steer`, §10.4).
enum WorkSteer {
  /// Injected into the running turn.
  native('native'),

  /// Stop, and the message goes when the turn ends.
  restart('restart'),

  /// Only queued for the end of the turn.
  afterOnly('after_only');

  const WorkSteer(this.wire);
  final String wire;

  static WorkSteer of(Object? raw) => _of(values, raw, restart, (v) => v.wire);
}

enum WorkAgentRole {
  code('code'),
  review('review'),

  /// Asked for by another agent of the thread (§10.17).
  helper('helper'),
  other('');

  const WorkAgentRole(this.wire);
  final String wire;

  static WorkAgentRole of(Object? raw) =>
      _of(values, raw, other, (v) => v.wire);
}

/// One agent of a thread. [session] and [state] are null while the thread is
/// only proposed.
final class WorkAgent {
  const WorkAgent({
    required this.agent,
    required this.role,
    this.session,
    this.label = '',
    this.mark = '',
    this.state,
    this.turn = 'idle',
    this.steer = WorkSteer.restart,
    this.apps = 'none',
    this.parent,
    this.subagentId,
    this.depth,
    this.permissions,
    this.preapprovedRules = false,
    this.helpersRequest = 'unavailable',
    this.helpersNative = 'none',
    this.account,
    this.task,
    this.model,
    this.effort,
  });

  final String? session;
  final String agent;
  final String label;
  final String mark;
  final WorkAgentRole role;
  final AgentSessionState? state;

  /// `idle`, `running` or `waiting` (an open card).
  final String turn;
  final WorkSteer steer;

  /// `passed`, `unsupported` or `none`.
  final String apps;

  /// A helper's parent session (`cas_…`), its id in `Work.subagents` and its
  /// level (0 = asked for by an agent of the team); null in the team.
  final String? parent;
  final String? subagentId;
  final int? depth;

  /// The mode it runs in (a helper's may be lower than the thread's); null
  /// while proposed.
  final AgentPermissions? permissions;

  /// `permission_notes` has `preapproved_rules` (§9.8): its own rules let some
  /// commands run without a card.
  final bool preapprovedRules;

  /// `helpers.request`: `on`, `pending`, `unavailable` or `off` (§10.17;
  /// `pending` counts as unavailable until it changes, 1.2.0-c5).
  final String helpersRequest;

  /// `helpers.native`: `activity`, `calls` or `none`.
  final String helpersNative;

  /// The Console Code account it runs with (§10.20); null = the dashboard's
  /// own sign-in.
  final String? account;

  /// Its own part, what it receives after the brief (§10.25); null when it
  /// has none (the first coder, the reviewer, a helper).
  final String? task;

  /// The model its session runs and its reasoning effort, when the plugin
  /// knows them (optional: harness-plugin 924ccd6 sends `model`; none
  /// sends `effort` yet, and an older plugin neither).
  final String? model;
  final String? effort;

  /// It can ask for other agents now.
  bool get canRequestHelpers => helpersRequest == 'on';

  bool get isHelper => role == WorkAgentRole.helper;

  String get displayName => label.isNotEmpty ? label : agent;
  bool get running => turn == 'running';
  bool get waiting => turn == 'waiting';

  static WorkAgent? fromJson(Object? raw) {
    final json = _map(raw);
    final agent = _str(json['agent']);
    final session = _strOrNull(json['session']);
    if (agent.isEmpty && session == null) return null;
    return WorkAgent(
      agent: agent,
      session: session,
      label: _str(json['label']),
      mark: _str(json['mark']),
      role: WorkAgentRole.of(json['role']),
      state: json['state'] == null ? null : agentSessionStateOf(json['state']),
      turn: _strOrNull(json['turn']) ?? 'idle',
      steer: WorkSteer.of(json['steer']),
      apps: _strOrNull(json['apps']) ?? 'none',
      parent: _strOrNull(json['parent']),
      subagentId: _strOrNull(json['subagent_id']),
      depth: _intOrNull(json['depth']),
      permissions: AgentPermissions.of(json['permissions']),
      preapprovedRules: _strings(
        json['permission_notes'],
      ).contains('preapproved_rules'),
      helpersRequest:
          _strOrNull(_map(json['helpers'])['request']) ?? 'unavailable',
      helpersNative: _strOrNull(_map(json['helpers'])['native']) ?? 'none',
      account: _strOrNull(json['account']),
      task: switch (_strOrNull(json['task'])?.trim()) {
        final String part when part.isNotEmpty => part,
        _ => null,
      },
      model: switch (_strOrNull(json['model'])?.trim()) {
        final String model when model.isNotEmpty => model,
        _ => null,
      },
      effort: switch (_strOrNull(json['effort'])?.trim()) {
        final String effort when effort.isNotEmpty => effort,
        _ => null,
      },
    );
  }
}

enum WorkStageKind {
  plan('plan'),
  code('code'),
  review('review'),
  save('save'),
  unknown('');

  const WorkStageKind(this.wire);
  final String wire;

  static WorkStageKind of(Object? raw) =>
      _of(values, raw, unknown, (v) => v.wire);
}

enum WorkStageState {
  done('done'),
  now('now'),
  waiting('waiting'),
  next('next'),
  skipped('skipped'),

  /// The step in which the thread failed (1.2.0-c37).
  failed('failed'),

  /// The step that was running when the thread was stopped (1.2.0-c37).
  stopped('stopped'),

  /// A state this app does not know: a finished step, without the check of
  /// [done] (§10.5).
  ended('');

  const WorkStageState(this.wire);
  final String wire;

  static WorkStageState of(Object? raw) {
    for (final v in values) {
      if (v != ended && v.wire == raw) return v;
    }
    return raw is String && raw.isNotEmpty ? ended : next;
  }
}

/// One entry of the agent's own plan (`plan` event, §10.15), with the times
/// the plugin saw it change.
final class WorkTask {
  const WorkTask({
    required this.text,
    required this.status,
    this.startedAt,
    this.endedAt,
  });

  final String text;

  /// `pending`, `in_progress` or `completed`.
  final String status;
  final double? startedAt;
  final double? endedAt;

  bool get done => status == 'completed';
  bool get active => status == 'in_progress';

  static WorkTask? fromJson(Object? raw) {
    final json = _map(raw);
    final text = _str(json['text']);
    if (text.isEmpty) return null;
    return WorkTask(
      text: text,
      status: _strOrNull(json['status']) ?? 'pending',
      startedAt: _numOrNull(json['started_at']),
      endedAt: _numOrNull(json['ended_at']),
    );
  }

  static List<WorkTask> listOf(Object? raw) => [
    for (final row in _list(raw)) ?fromJson(row),
  ];
}

final class WorkStage {
  const WorkStage({
    required this.kind,
    required this.state,
    this.byKind = '',
    this.byId,
    this.byLabel,
    this.round = 1,
    this.startedAt,
    this.endedAt,
    this.text,
    this.tasks,
  });

  final WorkStageKind kind;
  final WorkStageState state;

  /// `bot`, `agent` or `owner`.
  final String byKind;
  final String? byId;
  final String? byLabel;
  final int round;
  final double? startedAt;
  final double? endedAt;
  final String? text;

  /// Null when the answer does not carry them (lists, `work.changed`);
  /// empty when the agent published no plan.
  final List<WorkTask>? tasks;

  static WorkStage? fromJson(Object? raw) {
    final json = _map(raw);
    final kind = WorkStageKind.of(json['kind']);
    if (kind == WorkStageKind.unknown) return null;
    final by = _map(json['by']);
    return WorkStage(
      kind: kind,
      state: WorkStageState.of(json['state']),
      byKind: _str(by['kind']),
      byId: _strOrNull(by['id']),
      byLabel: _strOrNull(by['label']),
      round: _intOrNull(json['round']) ?? 1,
      startedAt: _numOrNull(json['started_at']),
      endedAt: _numOrNull(json['ended_at']),
      text: _strOrNull(json['text']),
      tasks: json.containsKey('tasks') ? WorkTask.listOf(json['tasks']) : null,
    );
  }

  WorkStage withState(WorkStageState state) => WorkStage(
    kind: kind,
    state: state,
    byKind: byKind,
    byId: byId,
    byLabel: byLabel,
    round: round,
    startedAt: startedAt,
    endedAt: endedAt,
    text: text,
    tasks: tasks,
  );

  WorkStage withTasks(List<WorkTask>? tasks) => WorkStage(
    kind: kind,
    state: state,
    byKind: byKind,
    byId: byId,
    byLabel: byLabel,
    round: round,
    startedAt: startedAt,
    endedAt: endedAt,
    text: text,
    tasks: tasks,
  );
}

enum WorkCurrentKind {
  /// The agent waits for its helpers (§10.17).
  helpers('helpers'),
  starting('starting'),
  task('task'),
  tool('tool'),
  thinking('thinking'),
  waitingApproval('waiting_approval'),
  waitingOwner('waiting_owner'),
  idle('idle'),
  queued('queued'),
  unknown('');

  const WorkCurrentKind(this.wire);
  final String wire;

  static WorkCurrentKind of(Object? raw) =>
      _of(values, raw, unknown, (v) => v.wire);
}

/// `Current`: what is happening now, from which the app composes «Paso N de
/// M · …» (§10.5).
final class WorkCurrent {
  const WorkCurrent({
    required this.stage,
    required this.kind,
    this.session,
    this.task,
    this.toolName,
    this.toolDetail,
    this.since,
  });

  /// Index into `Work.stages`.
  final int stage;
  final WorkCurrentKind kind;
  final String? session;
  final String? task;
  final String? toolName;
  final String? toolDetail;
  final double? since;

  static WorkCurrent? fromJson(Object? raw) {
    final json = _map(raw);
    if (json.isEmpty) return null;
    final tool = _map(json['tool']);
    return WorkCurrent(
      stage: _int(json['stage']),
      kind: WorkCurrentKind.of(json['kind']),
      session: _strOrNull(json['session']),
      task: _strOrNull(json['task']),
      toolName: _strOrNull(tool['name']),
      toolDetail: _strOrNull(tool['detail']),
      since: _numOrNull(json['since']),
    );
  }
}

final class WorkReview {
  const WorkReview({this.round = 1, this.maxRounds = 2, this.verdict});

  final int round;
  final int maxRounds;

  /// `ok`, `changes`, `unclear` or null while there is none.
  final String? verdict;

  static WorkReview? fromJson(Object? raw) {
    final json = _map(raw);
    if (json.isEmpty) return null;
    return WorkReview(
      round: _intOrNull(json['round']) ?? 1,
      maxRounds: _intOrNull(json['max_rounds']) ?? 2,
      verdict: _strOrNull(json['verdict']),
    );
  }
}

final class WorkChanges {
  const WorkChanges({
    this.files = 0,
    this.additions = 0,
    this.deletions = 0,
    this.dirty = 0,
    this.ahead = 0,
    this.upstream,
    this.checkedAt,
  });

  final int files;
  final int additions;
  final int deletions;
  final int dirty;

  /// Commits a push would send: with a remote branch, `git status`'s count;
  /// without one ([upstream] false), those of HEAD on no remote branch
  /// (§10.19, `changes_upstream`).
  final int ahead;

  /// `true` the branch has a remote branch, `false` it has none, null
  /// unknown or a repository without any remote (nowhere to push).
  final bool? upstream;
  final double? checkedAt;

  /// «Sin guardar» (§10.3).
  bool get unsaved => dirty > 0 || ahead > 0;

  /// «Subir» makes sense: there are commits to send and somewhere to send
  /// them. A server without `changes_upstream` never says `upstream`; there
  /// `ahead` only counts on a branch that already has a remote one.
  bool get canPush => ahead > 0;

  static WorkChanges? fromJson(Object? raw) {
    final json = _map(raw);
    if (json.isEmpty) return null;
    return WorkChanges(
      files: _int(json['files']),
      additions: _int(json['additions']),
      deletions: _int(json['deletions']),
      dirty: _int(json['dirty']),
      ahead: _int(json['ahead']),
      upstream: json['upstream'] is bool ? json['upstream'] as bool : null,
      checkedAt: _numOrNull(json['checked_at']),
    );
  }
}

final class WorkSummary {
  const WorkSummary({required this.text, this.by = '', this.at});

  final String text;
  final String by;
  final double? at;

  static WorkSummary? fromJson(Object? raw) {
    final json = _map(raw);
    final by = _str(json['by']);
    // A reviewer's summary ends with the plugin's VERDICT line (§10.24).
    final written = _str(json['text']);
    final text = by == 'review' ? withoutWorkVerdict(written) : written;
    if (text.isEmpty) return null;
    return WorkSummary(text: text, by: by, at: _numOrNull(json['at']));
  }
}

/// A count of tests (`tool.end.tests`, §10.21): only what the server read in
/// a test command's final output. `total = passed + failed` (skipped ones do
/// not count); anything else is dropped, never shown.
final class WorkTestCount {
  const WorkTestCount({
    required this.passed,
    required this.failed,
    required this.total,
  });

  final int passed;
  final int failed;
  final int total;

  bool get allPassed => failed == 0;

  static WorkTestCount? fromJson(Object? raw) {
    final json = _map(raw);
    final passed = _intOrNull(json['passed']);
    final failed = _intOrNull(json['failed']);
    final total = _intOrNull(json['total']);
    if (passed == null || failed == null || total == null) return null;
    if (passed < 0 || failed < 0 || total <= 0 || passed + failed != total) {
      return null;
    }
    return WorkTestCount(passed: passed, failed: failed, total: total);
  }
}

/// `Work.tests` (§10.21): the thread's last count, from any of its agents or
/// helpers, with the step it came from.
final class WorkLastTests {
  const WorkLastTests({
    required this.count,
    this.session,
    this.toolId,
    this.at,
  });

  final WorkTestCount count;
  final String? session;
  final String? toolId;
  final double? at;

  static WorkLastTests? fromJson(Object? raw) {
    final count = WorkTestCount.fromJson(raw);
    if (count == null) return null;
    final json = _map(raw);
    return WorkLastTests(
      count: count,
      session: _strOrNull(json['session']),
      toolId: _strOrNull(json['tool_id']),
      at: _numOrNull(json['at']),
    );
  }
}

/// The vocabulary of a helper's `status` (Hermes' own, §10.17).
enum WorkSubagentStatus {
  queued('queued'),
  running('running'),
  completed('completed'),
  failed('failed'),
  error('error'),
  timeout('timeout'),
  interrupted('interrupted'),
  unknown('');

  const WorkSubagentStatus(this.wire);
  final String wire;

  static WorkSubagentStatus of(Object? raw) =>
      _of(values, raw, unknown, (v) => v.wire);

  bool get live => this == queued || this == running;

  /// Ended without its work: `failed`, `error`, `timeout`, `interrupted`.
  bool get isFailure =>
      this == WorkSubagentStatus.failed ||
      this == WorkSubagentStatus.error ||
      this == WorkSubagentStatus.timeout ||
      this == WorkSubagentStatus.interrupted;
}

/// A helper inside a thread (`Work.subagents`, `subagent.*`, §10.17): one an
/// agent's own CLI made (`native`) or one an agent asked for (`requested`,
/// with its own session in [childSession]). The shape is Hermes' subagent
/// row plus the fields the plugin adds.
final class WorkSubagent {
  const WorkSubagent({
    required this.id,
    this.parentId,
    this.depth = 0,
    this.goal = '',
    this.delegationId,
    this.model,
    this.startedAt,
    this.status = WorkSubagentStatus.unknown,
    this.toolCount = 0,
    this.lastTool,
    this.acceptingSteer = false,
    this.childSession,
    this.rootSession,
    this.origin = 'native',
    this.agent = '',
    this.name = '',
    this.canStop = false,
    this.durationSeconds,
    this.summary,
    this.inputTokens,
    this.outputTokens,
    this.totalTokens,
    this.costUsd,
  });

  final String id;

  /// The helper that asked for it, null when its parent is an agent of the
  /// team ([rootSession]).
  final String? parentId;
  final int depth;
  final String goal;
  final String? delegationId;
  final String? model;
  final double? startedAt;
  final WorkSubagentStatus status;
  final int toolCount;
  final String? lastTool;
  final bool acceptingSteer;
  final String? childSession;
  final String? rootSession;

  /// `native` or `requested`.
  final String origin;
  final String agent;
  final String name;
  final bool canStop;
  final double? durationSeconds;
  final String? summary;
  final int? inputTokens;
  final int? outputTokens;
  final int? totalTokens;
  final double? costUsd;

  bool get requested => origin == 'requested';

  static WorkSubagent? fromJson(Object? raw) {
    final json = _map(raw);
    final id = _str(json['subagent_id']);
    if (id.isEmpty) return null;
    return WorkSubagent(
      id: id,
      parentId: _strOrNull(json['parent_id']),
      depth: _intOrNull(json['depth']) ?? 0,
      goal: _str(json['goal']),
      delegationId: _strOrNull(json['delegation_id']),
      model: _strOrNull(json['model']),
      startedAt: _numOrNull(json['started_at']),
      status: WorkSubagentStatus.of(json['status']),
      toolCount: _int(json['tool_count']),
      lastTool: _strOrNull(json['last_tool']) ?? _strOrNull(json['tool_name']),
      acceptingSteer: _bool(json['accepting_steer']),
      childSession: _strOrNull(json['child_session_id']),
      rootSession: _strOrNull(json['root_session']),
      origin: _strOrNull(json['origin']) ?? 'native',
      agent: _str(json['agent']),
      name: _str(json['name']),
      canStop: _bool(json['can_stop']),
      durationSeconds: _numOrNull(json['duration_seconds']),
      summary: _strOrNull(json['summary']),
      inputTokens: _intOrNull(json['input_tokens']),
      outputTokens: _intOrNull(json['output_tokens']),
      totalTokens: _intOrNull(json['total_tokens']),
      costUsd: _numOrNull(json['cost_usd']),
    );
  }

  static List<WorkSubagent> listOf(Object? raw) => [
    for (final row in _list(raw)) ?fromJson(row),
  ];

  /// This row updated by a `subagent.*` event payload of the same helper:
  /// only the fields the event carries change (§10.17: a field without data
  /// is omitted).
  WorkSubagent merged(Map<String, dynamic> p, {String? root}) {
    T keep<T>(String key, T current, T Function(Object?) read) =>
        p.containsKey(key) ? read(p[key]) : current;
    return WorkSubagent(
      id: id,
      parentId: keep('parent_id', parentId, _strOrNull),
      depth: keep('depth', depth, (v) => _intOrNull(v) ?? depth),
      goal: keep('goal', goal, (v) => _strOrNull(v) ?? goal),
      delegationId: keep('delegation_id', delegationId, _strOrNull),
      model: keep('model', model, _strOrNull),
      startedAt: startedAt,
      status: keep('status', status, WorkSubagentStatus.of),
      toolCount: keep('tool_count', toolCount, (v) => _intOrNull(v) ?? 0),
      lastTool: keep('tool_name', lastTool, (v) => _strOrNull(v) ?? lastTool),
      acceptingSteer: keep('accepting_steer', acceptingSteer, _bool),
      childSession: keep('child_session_id', childSession, _strOrNull),
      rootSession: rootSession ?? root,
      origin: keep('origin', origin, (v) => _strOrNull(v) ?? origin),
      agent: keep('agent', agent, (v) => _strOrNull(v) ?? agent),
      name: keep('name', name, (v) => _strOrNull(v) ?? name),
      canStop: keep('can_stop', canStop, _bool),
      durationSeconds: keep('duration_seconds', durationSeconds, _numOrNull),
      summary: keep('summary', summary, _strOrNull),
      inputTokens: keep('input_tokens', inputTokens, _intOrNull),
      outputTokens: keep('output_tokens', outputTokens, _intOrNull),
      totalTokens: keep('total_tokens', totalTokens, _intOrNull),
      costUsd: keep('cost_usd', costUsd, _numOrNull),
    );
  }

  /// A row from a `subagent.*` event of [root]'s stream.
  static WorkSubagent? fromEvent(Map<String, dynamic> p, {String? root}) {
    final id = _str(p['subagent_id']);
    if (id.isEmpty) return null;
    return WorkSubagent(id: id, rootSession: root).merged(p, root: root);
  }
}

/// One tool a helper used, as its root agent's stream told it
/// (`subagent.tool`, §10.17): the tool's name and the plugin's one-line
/// preview of what it works on. The stream sends no end of a tool, so a step
/// is closed by the next one or by `subagent.complete` ([endedAt]).
final class WorkSubagentStep {
  const WorkSubagentStep({
    required this.tool,
    required this.at,
    this.preview,
    this.endedAt,
  });

  final String tool;
  final String? preview;

  /// When it was seen (epoch seconds).
  final double at;
  final double? endedAt;

  bool get open => endedAt == null;

  WorkSubagentStep closedAt(double when) => WorkSubagentStep(
    tool: tool,
    preview: preview,
    at: at,
    endedAt: when < at ? at : when,
  );
}

/// `Work.helpers`: counted from all the helpers (`running` includes those
/// waiting; `failed` includes `error`, `timeout` and `interrupted`).
final class WorkHelperCounts {
  const WorkHelperCounts({
    this.running = 0,
    this.waiting = 0,
    this.done = 0,
    this.failed = 0,
    this.total = 0,
  });

  static const WorkHelperCounts none = WorkHelperCounts();

  final int running;
  final int waiting;
  final int done;
  final int failed;
  final int total;

  static WorkHelperCounts fromJson(Object? raw) {
    final json = _map(raw);
    if (json.isEmpty) return none;
    return WorkHelperCounts(
      running: _int(json['running']),
      waiting: _int(json['waiting']),
      done: _int(json['done']),
      failed: _int(json['failed']),
      total: _int(json['total']),
    );
  }
}

/// `Work` (§10.3): one task with its agents, folder, permissions and steps.
final class Work {
  const Work({
    required this.id,
    required this.title,
    required this.state,
    this.brief,
    this.plan,
    this.attention,
    this.needsCount = 0,
    this.archived = false,
    this.createdBy = const WorkCreatedBy(),
    this.origin = const WorkOrigin(),
    this.host = const WorkHostRef(),
    this.folder = '',
    this.worktree,
    this.confirmReason,
    this.permissions,
    this.mcpApps = const [],
    this.agents = const [],
    this.subagents = const [],
    this.helpers = WorkHelperCounts.none,
    this.tests,
    this.stages = const [],
    this.current,
    this.review,
    this.changes,
    this.summary,
    this.createdAt = 0,
    this.updatedAt = 0,
    this.rev = 0,
  });

  final String id;
  final String title;
  final WorkState state;

  /// Only in `work.get`, `work.create` and `work.confirm`.
  final String? brief;
  final String? plan;
  final WorkAttention? attention;
  final int needsCount;
  final bool archived;
  final WorkCreatedBy createdBy;
  final WorkOrigin origin;
  final WorkHostRef host;
  final String folder;
  final WorkTreeRef? worktree;

  /// Why a bot's `auto` thread waits for the owner anyway, while it is
  /// `proposed` (§10.25, 1.2.0-c50): `no_worktree`; null otherwise.
  final String? confirmReason;
  final AgentPermissions? permissions;
  final List<String> mcpApps;
  final List<WorkAgent> agents;

  /// Every helper in the thread, native and requested (§10.17): the live ones
  /// and the 50 newest ended ones.
  final List<WorkSubagent> subagents;
  final WorkHelperCounts helpers;

  /// The thread's last test count (§10.21, `test_tally`), or null.
  final WorkLastTests? tests;
  final List<WorkStage> stages;
  final WorkCurrent? current;
  final WorkReview? review;
  final WorkChanges? changes;
  final WorkSummary? summary;
  final double createdAt;
  final double updatedAt;
  final int rev;

  /// Waiting for the owner: amber everywhere. A proposed thread does not:
  /// the app starts it by itself (owner, 29 nov).
  bool get needsYou =>
      attention != null && attention!.kind != WorkNeedKind.proposal;

  /// Where its git runs: the worktree, else the folder (§10.2).
  String get gitPath => worktree?.path ?? folder;

  /// «Deshacer» is offered: a copy of its own (never the repository's own
  /// folder, §10.25) that was not undone yet.
  /// Not on another computer: `work.undo` is only of this server (§10.25),
  /// the plugin refuses it there.
  bool get canUndo =>
      worktree != null &&
      !worktree!.inRepoRoot &&
      !host.isSsh &&
      state != WorkState.undone;

  /// Archiving it now lets go of its attachments (§10.25, 1.2.0-c47): it is
  /// finished and no agent is busy.
  bool get archiveDropsAttachments =>
      !archived &&
      state != WorkState.proposed &&
      state != WorkState.queued &&
      state != WorkState.running &&
      state != WorkState.reviewing &&
      busyAgent == null;

  /// The folder's last segment, for subtitles.
  String get projectName {
    final root = worktree?.repoRoot.isNotEmpty == true
        ? worktree!.repoRoot
        : folder;
    final parts = root.split('/').where((p) => p.isNotEmpty).toList();
    return parts.isEmpty ? root : parts.last;
  }

  WorkAgent? agentForSession(String? session) {
    if (session == null) return null;
    for (final agent in agents) {
      if (agent.session == session) return agent;
    }
    return null;
  }

  /// The agents of the team (`code` and `review`), without helpers.
  List<WorkAgent> get team => [
    for (final agent in agents)
      if (!agent.isHelper) agent,
  ];

  /// The helpers that hang from [session] (a team agent) or from helper
  /// [parentId], oldest first.
  List<WorkSubagent> helpersOf({String? session, String? parentId}) => [
    for (final sub in subagents)
      if (parentId != null
          ? sub.parentId == parentId
          : sub.parentId == null && sub.rootSession == session)
        sub,
  ];

  WorkAgent? get coder {
    for (final agent in agents) {
      if (agent.role == WorkAgentRole.code) return agent;
    }
    return agents.isEmpty ? null : agents.first;
  }

  WorkAgent? get reviewer {
    for (final agent in agents) {
      if (agent.role == WorkAgentRole.review) return agent;
    }
    return null;
  }

  /// The agent whose turn is in progress (or waiting for an answer).
  WorkAgent? get busyAgent {
    for (final agent in agents) {
      if (agent.running || agent.waiting) return agent;
    }
    return null;
  }

  static Work? fromJson(Object? raw) {
    final json = _map(raw);
    final id = _str(json['id']);
    if (id.isEmpty) return null;
    final state = WorkState.of(json['state']);
    final host = WorkHostRef.fromJson(json['host']);
    final changes = WorkChanges.fromJson(json['changes']);
    // The plugin never sees a save (the app commits through Hermes, §10.9):
    // its `save` step stays `now` once the thread is `done` (§10.5). With
    // nothing left to save (the server's own count; a folder here without
    // git has nothing to save) the step is done, as the summary card says
    // «Terminado» (Pixel smoke test 28 Nov, 22.png). A thread on another
    // computer not counted yet stays as the plugin says.
    final saved =
        state == WorkState.done &&
        (changes != null ? !changes.unsaved : !host.isSsh);
    return Work(
      id: id,
      title: _str(json['title']),
      state: state,
      brief: _strOrNull(json['brief']),
      plan: _strOrNull(json['plan']),
      attention: WorkAttention.fromJson(json['attention']),
      needsCount: _int(json['needs_count']),
      archived: _bool(json['archived']),
      createdBy: WorkCreatedBy.fromJson(json['created_by']),
      origin: WorkOrigin.fromJson(json['origin']),
      host: host,
      folder: _str(json['folder']),
      worktree: WorkTreeRef.fromJson(json['worktree']),
      confirmReason: _strOrNull(json['confirm_reason']),
      permissions: AgentPermissions.of(json['permissions']),
      mcpApps: _strings(_map(json['apps'])['mcp']),
      agents: [
        for (final row in _list(json['agents'])) ?WorkAgent.fromJson(row),
      ],
      subagents: WorkSubagent.listOf(json['subagents']),
      helpers: WorkHelperCounts.fromJson(json['helpers']),
      tests: WorkLastTests.fromJson(json['tests']),
      stages: [
        for (final row in _list(json['stages']))
          if (WorkStage.fromJson(row) case final stage?)
            saved &&
                    stage.kind == WorkStageKind.save &&
                    stage.state == WorkStageState.now
                ? stage.withState(WorkStageState.done)
                : stage,
      ],
      current: WorkCurrent.fromJson(json['current']),
      review: WorkReview.fromJson(json['review']),
      changes: changes,
      summary: WorkSummary.fromJson(json['summary']),
      createdAt: _numOrNull(json['created_at']) ?? 0,
      updatedAt: _numOrNull(json['updated_at']) ?? 0,
      rev: _int(json['rev']),
    );
  }

  /// This newer row of a list or `work.changed`, keeping the parts only a
  /// detail answer carries ([brief], each step's tasks) from [detail].
  Work keepingDetail(Work? detail) {
    if (detail == null || detail.id != id) return this;
    final merged = <WorkStage>[
      for (var i = 0; i < stages.length; i++)
        stages[i].tasks != null
            ? stages[i]
            : stages[i].withTasks(
                i < detail.stages.length &&
                        detail.stages[i].kind == stages[i].kind
                    ? detail.stages[i].tasks
                    : null,
              ),
    ];
    return Work(
      id: id,
      title: title,
      state: state,
      brief: brief ?? detail.brief,
      plan: plan,
      attention: attention,
      needsCount: needsCount,
      archived: archived,
      createdBy: createdBy,
      origin: origin,
      host: host,
      folder: folder,
      worktree: worktree,
      confirmReason: confirmReason,
      permissions: permissions,
      mcpApps: mcpApps,
      agents: agents,
      subagents: subagents,
      helpers: helpers,
      tests: tests,
      stages: merged,
      current: current,
      review: review,
      changes: changes,
      summary: summary,
      createdAt: createdAt,
      updatedAt: updatedAt,
      rev: rev,
    );
  }
}

/// `needs.list` row (§10.7).
final class WorkNeed {
  const WorkNeed({
    required this.id,
    required this.kind,
    this.work,
    this.session,
    this.agent = '',
    this.title = '',
    this.since,
    this.approval,
    this.login,
    this.subagentId,
    this.subagentName,
    this.host,
  });

  final String id;
  final WorkNeedKind kind;

  /// The computer of a `host_key` need (`host.label`, else `host.host`).
  final String? host;

  /// The helper whose card it is (§10.17), null for the team.
  final String? subagentId;
  final String? subagentName;

  /// Null for a card of a session that belongs to no thread.
  final String? work;
  final String? session;
  final String agent;
  final String title;
  final double? since;

  /// The `approval.request` payload of an `approval` need.
  final AgentApprovalRequest? approval;

  /// The command to run on the server, of a `signed_out` need.
  final String? login;

  static WorkNeed? fromJson(Object? raw) {
    final json = _map(raw);
    final id = _str(json['id']);
    if (id.isEmpty) return null;
    return WorkNeed(
      id: id,
      kind: WorkNeedKind.of(json['kind']),
      work: _strOrNull(json['work']),
      session: _strOrNull(json['session']),
      agent: _str(json['agent']),
      title: _str(json['title']),
      since: _numOrNull(json['since']),
      approval: json['approval'] == null
          ? null
          : AgentApprovalRequest.fromJson(json['approval']),
      login: _strOrNull(json['login']),
      subagentId: _strOrNull(_map(json['subagent'])['id']),
      subagentName: _strOrNull(_map(json['subagent'])['name']),
      host:
          _strOrNull(_map(json['host'])['label']) ??
          _strOrNull(_map(json['host'])['host']),
    );
  }

  /// What names it where no thread does: `title` is English for
  /// `signed_out` and `host_key` (§10.24), so the agent or the computer.
  String subject(String Function(String agent) nameOf) => switch (kind) {
    WorkNeedKind.signedOut => agent.isEmpty ? '' : nameOf(agent),
    WorkNeedKind.hostKey => host ?? '',
    _ => title,
  };
}

/// `needs.list` result and `needs.changed` payload. [count] is the one amber
/// number the app shows everywhere.
final class WorkNeeds {
  const WorkNeeds({this.needs = const [], this.count = 0});

  static const WorkNeeds none = WorkNeeds();

  final List<WorkNeed> needs;
  final int count;

  static WorkNeeds fromJson(Map<String, dynamic> json) {
    final needs = [
      for (final row in _list(json['needs'])) ?WorkNeed.fromJson(row),
    ];
    final count = _intOrNull(json['count']);
    return WorkNeeds(needs: needs, count: count ?? needs.length);
  }

  /// Without the `proposal` needs: the app starts a proposed thread itself
  /// (owner, 29 nov), so it never waits for the owner nor counts in amber.
  WorkNeeds withoutProposals() {
    final kept = [
      for (final need in needs)
        if (need.kind != WorkNeedKind.proposal) need,
    ];
    if (kept.length == needs.length) return this;
    final dropped = needs.length - kept.length;
    return WorkNeeds(
      needs: kept,
      count: count - dropped < 0 ? 0 : count - dropped,
    );
  }
}

/// `work.list` result.
final class WorkPage {
  const WorkPage({this.works = const [], this.rev = 0, this.more = false});

  final List<Work> works;
  final int rev;
  final bool more;

  static WorkPage fromJson(Map<String, dynamic> json) => WorkPage(
    works: [for (final row in _list(json['works'])) ?Work.fromJson(row)],
    rev: _int(json['rev']),
    more: _bool(json['more']),
  );
}

/// How `work.send` delivered a message.
enum WorkDelivery {
  now('now'),
  restart('restart'),
  queued('queued'),
  unknown('');

  const WorkDelivery(this.wire);
  final String wire;

  static WorkDelivery of(Object? raw) =>
      _of(values, raw, unknown, (v) => v.wire);
}

/// An agent chosen for a new thread.
final class WorkAgentChoice {
  const WorkAgentChoice(this.agent, this.role, {this.task, this.account});

  final String agent;
  final WorkAgentRole role;

  /// A Console Code account (§10.20): only for a thread on this server, and
  /// only with `accounts`; null or `default` = the dashboard's own sign-in.
  final String? account;

  /// Its part of the brief: required for every `code` agent after the main
  /// one (§10.4, `task_required`), ≤ 2000 characters.
  final String? task;

  Map<String, dynamic> toJson() => {
    'agent': agent,
    'role': role.wire,
    if (task != null && task!.trim().isNotEmpty) 'task': task!.trim(),
    if (account != null && account!.isNotEmpty && account != 'default')
      'account': account,
  };
}

/// A computer a thread can run on (`hosts.*`, §10.8).
final class WorkComputer {
  const WorkComputer({
    required this.id,
    required this.kind,
    this.label = '',
    this.host,
    this.user,
    this.port,
    this.fingerprint,
    this.trusted = false,
    this.lastOkAt,
  });

  final String id;
  final String kind;
  final String label;
  final String? host;
  final String? user;
  final int? port;
  final String? fingerprint;
  final bool trusted;
  final double? lastOkAt;

  bool get isSsh => kind == 'ssh';

  static WorkComputer? fromJson(Object? raw) {
    final json = _map(raw);
    final id = _str(json['id']);
    if (id.isEmpty) return null;
    return WorkComputer(
      id: id,
      kind: _strOrNull(json['kind']) ?? 'local',
      label: _str(json['label']),
      host: _strOrNull(json['host']),
      user: _strOrNull(json['user']),
      port: _intOrNull(json['port']),
      fingerprint: _strOrNull(json['fingerprint']),
      trusted: _bool(json['trusted']),
      lastOkAt: _numOrNull(json['last_ok_at']),
    );
  }
}

/// `{passed, failed, pending, total}` of a pull request in a list.
final class ForgeChecksSummary {
  const ForgeChecksSummary({
    this.passed = 0,
    this.failed = 0,
    this.pending = 0,
    this.total = 0,
  });

  final int passed;
  final int failed;
  final int pending;
  final int total;

  static ForgeChecksSummary? fromJson(Object? raw) {
    final json = _map(raw);
    if (json.isEmpty) return null;
    return ForgeChecksSummary(
      passed: _int(json['passed']),
      failed: _int(json['failed']),
      pending: _int(json['pending']),
      total: _int(json['total']),
    );
  }
}

final class ForgeLabel {
  const ForgeLabel(this.name, this.color);

  final String name;

  /// Six hex digits as the forge says them; may be empty.
  final String color;
}

/// An issue or pull request (`Item` of ccode's `tasks.rs`, §10.10).
final class ForgeItem {
  const ForgeItem({
    required this.number,
    required this.title,
    this.state = '',
    this.url = '',
    this.labels = const [],
    this.author = '',
    this.created,
    this.updated,
    this.checks,
  });

  final int number;
  final String title;
  final String state;
  final String url;
  final List<ForgeLabel> labels;
  final String author;
  final double? created;
  final double? updated;
  final ForgeChecksSummary? checks;

  bool get open => state.toLowerCase() == 'open' || state == 'opened';

  static ForgeItem? fromJson(Object? raw) {
    final json = _map(raw);
    final number = _intOrNull(json['number']);
    if (number == null) return null;
    return ForgeItem(
      number: number,
      title: _str(json['title']),
      state: _str(json['state']),
      url: _str(json['url']),
      labels: [
        for (final row in _list(json['labels']))
          if (_str(_map(row)['name']).isNotEmpty)
            ForgeLabel(_str(_map(row)['name']), _str(_map(row)['color'])),
      ],
      author: _str(json['author']),
      created: _numOrNull(json['created']),
      updated: _numOrNull(json['updated']),
      checks: ForgeChecksSummary.fromJson(json['checks']),
    );
  }
}

final class ForgeComment {
  const ForgeComment({required this.body, this.author = '', this.created});

  final String author;
  final String body;
  final double? created;
}

final class ForgeCheck {
  const ForgeCheck({required this.name, this.state = '', this.url = ''});

  final String name;

  /// `passed`, `failed`, `pending`…
  final String state;
  final String url;

  bool get passed => state == 'passed' || state == 'success';
  bool get failed => state == 'failed' || state == 'failure';
}

final class ForgeDetail {
  const ForgeDetail({
    required this.item,
    this.body = '',
    this.comments = const [],
    this.checks = const [],
  });

  final ForgeItem item;
  final String body;
  final List<ForgeComment> comments;
  final List<ForgeCheck> checks;

  static ForgeDetail? fromJson(Map<String, dynamic> json) {
    final item = ForgeItem.fromJson(json['item']);
    if (item == null) return null;
    return ForgeDetail(
      item: item,
      body: _str(json['body']),
      comments: [
        for (final row in _list(json['comments']))
          ForgeComment(
            author: _str(_map(row)['author']),
            body: _str(_map(row)['body']),
            created: _numOrNull(_map(row)['created']),
          ),
      ],
      checks: [
        for (final row in _list(json['checks']))
          ForgeCheck(
            name: _str(_map(row)['name']),
            state: _str(_map(row)['state']),
            url: _str(_map(row)['url']),
          ),
      ],
    );
  }
}

/// `forges.status`.
final class ForgeStatus {
  const ForgeStatus({this.installed = false, this.signedIn = false, this.user});

  final bool installed;
  final bool signedIn;
  final String? user;

  static ForgeStatus fromJson(Map<String, dynamic> json) => ForgeStatus(
    installed: _bool(json['installed']),
    signedIn: _bool(json['signed_in']),
    user: _strOrNull(json['user']),
  );
}

/// `forges.login`: a one-time code to type on [url]. Never stored or logged.
final class ForgeLogin {
  const ForgeLogin({
    required this.op,
    required this.code,
    required this.url,
    this.expiresAt,
  });

  final String op;
  final String code;
  final String url;
  final double? expiresAt;

  static ForgeLogin? fromJson(Map<String, dynamic> json) {
    final op = _str(json['op']);
    final code = _str(json['code']);
    final url = _str(json['url']);
    if (op.isEmpty || code.isEmpty || url.isEmpty) return null;
    return ForgeLogin(
      op: op,
      code: code,
      url: url,
      expiresAt: _numOrNull(json['expires_at']),
    );
  }

  @override
  String toString() => 'ForgeLogin';
}

enum ForgeLoginState {
  waiting('waiting'),
  done('done'),
  failed('failed'),
  expired('expired');

  const ForgeLoginState(this.wire);
  final String wire;

  static ForgeLoginState of(Object? raw) =>
      _of(values, raw, failed, (v) => v.wire);
}

/// A usage window an agent published (`windows`).
final class AgentUsageWindow {
  const AgentUsageWindow(this.name, {this.usedPercent, this.resetsAt});

  final String name;
  final double? usedPercent;
  final double? resetsAt;

  static List<AgentUsageWindow> listOf(Object? raw) => [
    for (final MapEntry(:key, :value) in _map(raw).entries)
      AgentUsageWindow(
        key,
        usedPercent: _numOrNull(_map(value)['used_percent']),
        resetsAt: _numOrNull(_map(value)['resets_at']),
      ),
  ];
}

/// `usage.get` row. A field the agent did not publish is null, never zero.
final class AgentUsage {
  const AgentUsage({
    required this.agent,
    this.sessions = 0,
    this.inputTokens,
    this.outputTokens,
    this.cachedTokens,
    this.costUsd,
    this.windows = const [],
    this.reported = false,
    this.account,
  });

  final String agent;

  /// In `usage.get.accounts` (§10.20): the account the sums are for; null =
  /// the dashboard's own sign-in.
  final String? account;
  final int sessions;
  final int? inputTokens;
  final int? outputTokens;
  final int? cachedTokens;
  final double? costUsd;
  final List<AgentUsageWindow> windows;
  final bool reported;

  static AgentUsage? fromJson(Object? raw) {
    final json = _map(raw);
    final agent = _str(json['agent']);
    if (agent.isEmpty) return null;
    return AgentUsage(
      agent: agent,
      sessions: _int(json['sessions']),
      inputTokens: _intOrNull(json['input_tokens']),
      outputTokens: _intOrNull(json['output_tokens']),
      cachedTokens: _intOrNull(json['cached_tokens']),
      costUsd: _numOrNull(json['cost_usd']),
      windows: AgentUsageWindow.listOf(json['windows']),
      reported: _bool(json['reported']),
      account: _strOrNull(json['account']),
    );
  }
}

/// The `usage` session event (§10.15): only the fields the agent gave.
final class AgentSessionUsage {
  const AgentSessionUsage({
    this.inputTokens,
    this.outputTokens,
    this.cachedTokens,
    this.costUsd,
    this.windows = const [],
  });

  final int? inputTokens;
  final int? outputTokens;
  final int? cachedTokens;
  final double? costUsd;
  final List<AgentUsageWindow> windows;

  static AgentSessionUsage fromJson(Map<String, dynamic> json) =>
      AgentSessionUsage(
        inputTokens: _intOrNull(json['input_tokens']),
        outputTokens: _intOrNull(json['output_tokens']),
        cachedTokens: _intOrNull(json['cached_tokens']),
        costUsd: _numOrNull(json['cost_usd']),
        windows: AgentUsageWindow.listOf(json['windows']),
      );
}

/// A conversation started outside Console (`external.list`).
final class ExternalConversation {
  const ExternalConversation({
    required this.agent,
    required this.agentSession,
    this.cwd = '',
    this.title = '',
    this.updatedAt,
    this.session,
  });

  final String agent;
  final String agentSession;
  final String cwd;
  final String title;
  final double? updatedAt;

  /// The `cas_` session that already adopted it, if any.
  final String? session;

  static ExternalConversation? fromJson(Object? raw) {
    final json = _map(raw);
    final agent = _str(json['agent']);
    final agentSession = _str(json['agent_session']);
    if (agent.isEmpty || agentSession.isEmpty) return null;
    return ExternalConversation(
      agent: agent,
      agentSession: agentSession,
      cwd: _str(json['cwd']),
      title: _str(json['title']),
      updatedAt: _numOrNull(json['updated_at']),
      session: _strOrNull(json['session']),
    );
  }
}

/// How a bot directs threads (`bots.set`).
enum BotAutonomy {
  confirm('confirm'),
  auto('auto');

  const BotAutonomy(this.wire);
  final String wire;

  static BotAutonomy of(Object? raw) =>
      _of(values, raw, confirm, (v) => v.wire);
}

/// `bots.status` row.
final class BotWorkStatus {
  const BotWorkStatus({
    required this.profile,
    this.label = '',
    this.pluginEnabled = false,
    this.toolsLoaded = const [],
    this.restartRequired = false,
    this.toolListed,
    this.autonomy = BotAutonomy.confirm,
    this.appsAllowed = const [],
    this.wake = 'unavailable',
    this.autonomyExplicit,
    this.threadPermissions,
  });

  /// The owner chose [autonomy] himself (c56); null from an older plugin.
  final bool? autonomyExplicit;

  /// What the threads this bot opens may do (c58), the owner's choice; null
  /// from a plugin that cannot say.
  final AgentPermissions? threadPermissions;

  final String profile;
  final String label;
  final bool pluginEnabled;
  final List<String> toolsLoaded;
  final bool restartRequired;

  /// Null: the server cannot say whether this bot's chats list the tools.
  final bool? toolListed;
  final BotAutonomy autonomy;
  final List<String> appsAllowed;

  /// `on`, `off` or `unavailable`.
  final String wake;

  bool get wakes => wake == 'on';

  static BotWorkStatus? fromJson(Object? raw) {
    final json = _map(raw);
    final profile = _str(json['profile']);
    if (profile.isEmpty) return null;
    return BotWorkStatus(
      profile: profile,
      label: _str(json['label']),
      pluginEnabled: _bool(json['plugin_enabled']),
      toolsLoaded: _strings(json['tools_loaded']),
      restartRequired: _bool(json['restart_required']),
      toolListed: json['tool_listed'] is bool
          ? json['tool_listed'] as bool
          : null,
      autonomy: BotAutonomy.of(json['autonomy']),
      appsAllowed: _strings(json['apps_allowed']),
      wake: _strOrNull(json['wake']) ?? 'unavailable',
      autonomyExplicit: json['autonomy_explicit'] is bool
          ? json['autonomy_explicit'] as bool
          : null,
      threadPermissions: json['thread_permissions'] == null
          ? null
          : AgentPermissions.of(json['thread_permissions']),
    );
  }
}

/// `user.message.from` (§10.15): who sent a message into an agent session.
final class WorkMessageFrom {
  const WorkMessageFrom({required this.kind, this.label, this.session});

  /// `owner`, `bot`, `work` or `agent`.
  final String kind;
  final String? label;
  final String? session;

  static WorkMessageFrom? fromJson(Object? raw) {
    final json = _map(raw);
    final kind = _str(json['kind']);
    if (kind.isEmpty) return null;
    return WorkMessageFrom(
      kind: kind,
      label: _strOrNull(json['label']),
      session: _strOrNull(json['session']),
    );
  }
}

/// `user.message.note` (§10.24): what the owner reads instead of `text` when
/// the plugin wrote the message or added to it (the agent got `text`, in
/// English, fenced). [kind]: `brief`, `review_ask`, `review_changes`,
/// `helper_results`, `files`, or one this app does not know.
final class WorkMessageNote {
  const WorkMessageNote({required this.kind, this.text, this.task, this.count});

  final String kind;
  final String? text;

  /// This agent's part of the brief, in the owner's words.
  final String? task;

  /// How many helpers' results (`helper_results`).
  final int? count;

  static WorkMessageNote? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final json = _map(raw);
    final kind = _str(json['kind']);
    if (kind.isEmpty) return null;
    String? clean(Object? v) {
      final text = _strOrNull(v)?.trim();
      return text == null || text.isEmpty ? null : text;
    }

    return WorkMessageNote(
      kind: kind,
      text: clean(json['text']),
      task: clean(json['task']),
      count: _intOrNull(json['count']),
    );
  }
}

/// The plugin's own review line (§10.5): the last non-empty line, when it
/// matches, is for the plugin, not for the owner (`review.verdict` says it).
final RegExp _verdictLine = RegExp(
  r'^\W*verdict\W*:\W*(ok|changes)\b',
  caseSensitive: false,
);

/// [text] without a trailing `VERDICT: OK` / `VERDICT: CHANGES` line.
String withoutWorkVerdict(String text) {
  final lines = text.split('\n');
  var last = lines.length - 1;
  while (last >= 0 && lines[last].trim().isEmpty) {
    last--;
  }
  if (last < 0 || !_verdictLine.hasMatch(lines[last].trim())) return text;
  return lines.sublist(0, last).join('\n').trimRight();
}

/// One row of `user.message.attachments` (§10.19): never the bytes.
final class WorkMessageAttachment {
  const WorkMessageAttachment({
    required this.id,
    required this.name,
    this.size = 0,
    this.mime = '',
    this.kind = 'file',
  });

  final String id;
  final String name;
  final int size;
  final String mime;

  /// `image` or `file`.
  final String kind;

  bool get isImage => kind == 'image';

  static List<WorkMessageAttachment> listOf(Object? raw) => [
    for (final row in _list(raw))
      if (_str(_map(row)['id']).isNotEmpty)
        WorkMessageAttachment(
          id: _str(_map(row)['id']),
          name: _str(_map(row)['name']),
          size: _int(_map(row)['size']),
          mime: _str(_map(row)['mime']),
          kind: _strOrNull(_map(row)['kind']) ?? 'file',
        ),
  ];
}

/// `attachments.prepare` (§10.19): an id to send, and where the app uploads
/// the bytes with Hermes' own route (`upload.route`, multipart, `file_field`
/// plus exactly [fields]).
final class WorkAttachmentSlot {
  const WorkAttachmentSlot({
    required this.id,
    required this.name,
    required this.route,
    required this.fileField,
    required this.fields,
    this.maxBytes,
    this.expiresAt,
  });

  final String id;
  final String name;
  final String route;
  final String fileField;
  final Map<String, String> fields;
  final int? maxBytes;
  final double? expiresAt;

  static WorkAttachmentSlot? fromJson(Map<String, dynamic> json) {
    final attachment = _map(json['attachment']);
    final upload = _map(json['upload']);
    final id = _str(attachment['id']);
    final route = _str(upload['route']);
    if (id.isEmpty || route.isEmpty) return null;
    return WorkAttachmentSlot(
      id: id,
      name: _str(attachment['name']),
      route: route,
      fileField: _strOrNull(upload['file_field']) ?? 'file',
      fields: {
        for (final MapEntry(:key, :value) in _map(upload['fields']).entries)
          if (value is String) key: value,
      },
      maxBytes: _intOrNull(attachment['max_bytes']),
      expiresAt: _numOrNull(attachment['expires_at']),
    );
  }

  @override
  String toString() => 'WorkAttachmentSlot($id)';
}

/// `work.shell` (§10.9): how the app opens the terminal of a thread on an SSH
/// computer with what it already has.
final class WorkShell {
  const WorkShell({
    required this.cwd,
    this.directHost,
    this.directPort,
    this.directUser,
    this.fingerprint,
    this.knownHosts,
    this.viaServerCommand,
    this.viaServerArgv = const [],
  });

  final String cwd;
  final String? directHost;
  final int? directPort;
  final String? directUser;
  final String? fingerprint;

  /// The exact `known_hosts` line to pin (never accept another key).
  final String? knownHosts;

  /// The command for a shell the app already has on this server.
  final String? viaServerCommand;
  final List<String> viaServerArgv;

  static WorkShell fromJson(Map<String, dynamic> json) {
    final direct = _map(json['direct']);
    final via = _map(json['via_server']);
    return WorkShell(
      cwd: _str(json['cwd']),
      directHost: _strOrNull(direct['host']),
      directPort: _intOrNull(direct['port']),
      directUser: _strOrNull(direct['user']),
      fingerprint: _strOrNull(direct['fingerprint']),
      knownHosts: _strOrNull(direct['known_hosts']),
      viaServerCommand: _strOrNull(via['command']),
      viaServerArgv: _strings(via['argv']),
    );
  }
}

/// `work.terminal` (§10.19): a one-use ticket (30 s, only this thread) for
/// the terminal socket at the dashboard's address. Never logged.
final class WorkTerminalTicket {
  const WorkTerminalTicket({
    required this.ticket,
    required this.path,
    required this.header,
    required this.query,
    this.ttlSeconds = 30,
    this.cwd = '',
  });

  final String ticket;
  final String path;
  final String header;
  final Map<String, String> query;
  final int ttlSeconds;
  final String cwd;

  static WorkTerminalTicket? fromJson(Map<String, dynamic> json) {
    final ticket = _str(json['ticket']);
    final path = _str(json['path']);
    if (ticket.isEmpty || !path.startsWith('/')) return null;
    return WorkTerminalTicket(
      ticket: ticket,
      path: path,
      header: _strOrNull(json['header']) ?? 'X-Console-Agents-Ticket',
      query: {
        for (final MapEntry(:key, :value) in _map(json['query']).entries)
          if (value is String) key: value,
      },
      ttlSeconds: _intOrNull(json['ttl_seconds']) ?? 30,
      cwd: _str(json['cwd']),
    );
  }

  @override
  String toString() => 'WorkTerminalTicket';
}

/// A row of `work.files {op: list}`: Hermes' `/api/fs/list` shape.
final class WorkFileEntry {
  const WorkFileEntry({
    required this.name,
    required this.path,
    required this.isDirectory,
  });

  final String name;
  final String path;
  final bool isDirectory;
}

/// `work.files {op: list}`. [error] is `ENOENT` for a folder that is gone.
final class WorkFileList {
  const WorkFileList({this.entries = const [], this.error, this.root = ''});

  final List<WorkFileEntry> entries;
  final String? error;
  final String root;

  static WorkFileList fromJson(Map<String, dynamic> json) => WorkFileList(
    entries: [
      for (final row in _list(json['entries']))
        if (_str(_map(row)['path']).isNotEmpty)
          WorkFileEntry(
            name: _str(_map(row)['name']),
            path: _str(_map(row)['path']),
            isDirectory: _bool(_map(row)['isDirectory']),
          ),
    ],
    error: _strOrNull(json['error']),
    root: _str(json['root']),
  );
}

/// `work.files {op: read}`: Hermes' `/api/fs/read-text` shape.
final class WorkFileRead {
  const WorkFileRead({
    required this.path,
    this.text = '',
    this.binary = false,
    this.byteSize = 0,
    this.language,
    this.mimeType,
    this.truncated = false,
    this.root = '',
  });

  final String path;
  final String text;
  final bool binary;
  final int byteSize;
  final String? language;
  final String? mimeType;
  final bool truncated;
  final String root;

  static WorkFileRead fromJson(Map<String, dynamic> json) => WorkFileRead(
    path: _str(json['path']),
    text: _str(json['text']),
    binary: _bool(json['binary']),
    byteSize: _int(json['byteSize']),
    language: _strOrNull(json['language']),
    mimeType: _strOrNull(json['mimeType']),
    truncated: _bool(json['truncated']),
    root: _str(json['root']),
  );
}

enum WorkCloneState {
  running('running'),
  done('done'),
  failed('failed');

  const WorkCloneState(this.wire);
  final String wire;

  static WorkCloneState of(Object? raw) =>
      _of(values, raw, failed, (v) => v.wire);
}

/// `repos.clone` / `repos.clone.status` (§10.19). With [WorkCloneState.done],
/// [folder] is where the new thread works.
final class WorkClone {
  const WorkClone({
    required this.op,
    required this.state,
    this.host,
    this.name = '',
    this.folder,
    this.error,
    this.reason,
  });

  final String op;
  final WorkCloneState state;
  final String? host;
  final String name;
  final String? folder;

  /// git's last line, without secrets, on a failure.
  final String? error;
  final String? reason;

  static WorkClone? fromJson(Map<String, dynamic> json) {
    final op = _str(json['op']);
    if (op.isEmpty) return null;
    return WorkClone(
      op: op,
      state: WorkCloneState.of(json['state']),
      host: _strOrNull(json['host']),
      name: _str(json['name']),
      folder: _strOrNull(json['folder']),
      error: _strOrNull(json['error']),
      reason: _strOrNull(json['reason']),
    );
  }
}

/// A row of `usage.get {tree: true}` (§10.17): one agent or helper, with what
/// its branch adds up to. Native helpers are only shown on their own row
/// ([counted] false).
final class AgentUsageNode {
  const AgentUsageNode({
    this.subagentId,
    this.session,
    this.parentId,
    this.rootSession,
    this.agent = '',
    this.origin = 'team',
    this.inputTokens,
    this.outputTokens,
    this.cachedTokens,
    this.totalTokens,
    this.costUsd,
    this.reported = false,
    this.counted = false,
    this.subtreeInputTokens,
    this.subtreeOutputTokens,
    this.subtreeCachedTokens,
    this.subtreeCostUsd,
    this.subtreePartial = false,
    this.account,
  });

  final String? account;
  final String? subagentId;
  final String? session;
  final String? parentId;
  final String? rootSession;
  final String agent;

  /// `team`, `requested` or `native`.
  final String origin;
  final int? inputTokens;
  final int? outputTokens;
  final int? cachedTokens;
  final int? totalTokens;
  final double? costUsd;
  final bool reported;
  final bool counted;
  final int? subtreeInputTokens;
  final int? subtreeOutputTokens;
  final int? subtreeCachedTokens;
  final double? subtreeCostUsd;
  final bool subtreePartial;

  static AgentUsageNode? fromJson(Object? raw) {
    final json = _map(raw);
    if (json.isEmpty) return null;
    final sub = _map(json['subtree']);
    return AgentUsageNode(
      subagentId: _strOrNull(json['subagent_id']),
      session: _strOrNull(json['session']),
      parentId: _strOrNull(json['parent_id']),
      rootSession: _strOrNull(json['root_session']),
      agent: _str(json['agent']),
      origin: _strOrNull(json['origin']) ?? 'team',
      inputTokens: _intOrNull(json['input_tokens']),
      outputTokens: _intOrNull(json['output_tokens']),
      cachedTokens: _intOrNull(json['cached_tokens']),
      totalTokens: _intOrNull(json['total_tokens']),
      costUsd: _numOrNull(json['cost_usd']),
      reported: _bool(json['reported']),
      counted: _bool(json['counted']),
      subtreeInputTokens: _intOrNull(sub['input_tokens']),
      subtreeOutputTokens: _intOrNull(sub['output_tokens']),
      subtreeCachedTokens: _intOrNull(sub['cached_tokens']),
      subtreeCostUsd: _numOrNull(sub['cost_usd']),
      subtreePartial: _bool(sub['partial']),
      account: _strOrNull(json['account']),
    );
  }
}

/// `usage.get` with the tree when asked.
final class WorkUsage {
  const WorkUsage({
    this.agents = const [],
    this.tree = const [],
    this.partial = false,
    this.accounts = const [],
  });

  final List<AgentUsage> agents;

  /// The same sums by agent and account (§10.20, `accounts`).
  final List<AgentUsage> accounts;
  final List<AgentUsageNode> tree;
  final bool partial;
}

/// A file of a pull request (`prs.files`, §10.22).
/// One repository of `repos.list`: what the owner's `gh`/`glab` can read.
final class WorkRepo {
  const WorkRepo({
    required this.nameWithOwner,
    this.description = '',
    this.private = false,
    this.updated,
    this.forge = 'github',
    this.url = '',
  });

  /// `owner/name` (GitLab: with its subgroups), what the forge calls take
  /// as `repo`.
  final String nameWithOwner;

  /// `https://<host>/<name_with_owner>`, what `repos.clone` takes.
  final String url;
  final String description;
  final bool private;

  /// Seconds since the epoch, or null.
  final double? updated;

  /// `github` or `gitlab`.
  final String forge;

  static WorkRepo? fromJson(Object? raw) {
    final json = _map(raw);
    final name = _str(json['name_with_owner']).trim();
    if (!RegExp(r'^[^/\s]+(/[^/\s]+){1,5}$').hasMatch(name)) return null;
    final url = _str(json['url']).trim();
    final link = Uri.tryParse(url);
    final updated = json['updated_at'];
    final when = updated is String ? DateTime.tryParse(updated) : null;
    return WorkRepo(
      nameWithOwner: name,
      description: _str(json['description']),
      private: _bool(json['private']),
      updated: updated is num
          ? updated.toDouble()
          : when == null
          ? null
          : when.millisecondsSinceEpoch / 1000,
      forge: _strOrNull(json['forge']) ?? 'github',
      url: link != null && link.scheme == 'https' && link.host.isNotEmpty
          ? url
          : '',
    );
  }
}

final class ForgePrFile {
  const ForgePrFile({
    required this.path,
    this.oldPath,
    this.kind = 'update',
    this.additions = 0,
    this.deletions = 0,
    this.hasDiff = true,
  });

  final String path;
  final String? oldPath;

  /// `add`, `delete`, `rename` or `update`.
  final String kind;
  final int additions;
  final int deletions;

  /// False: the forge gave no diff for it (too large); do not ask
  /// `prs.diff`.
  final bool hasDiff;

  static ForgePrFile? fromJson(Object? raw) {
    final json = _map(raw);
    final path = _str(json['path']);
    if (path.isEmpty) return null;
    return ForgePrFile(
      path: path,
      oldPath: _strOrNull(json['old_path']),
      kind: _strOrNull(json['kind']) ?? 'update',
      additions: _int(json['additions']),
      deletions: _int(json['deletions']),
      hasDiff: json['diff'] != false,
    );
  }
}

/// `prs.diff`: one file's unified diff (≤ 256 KiB, [truncated]).
final class ForgePrDiff {
  const ForgePrDiff({
    required this.path,
    this.kind = 'update',
    this.diff = '',
    this.truncated = false,
  });

  final String path;
  final String kind;
  final String diff;
  final bool truncated;
}

/// `hosts.rescan` (§10.27): the computer as it is now, whether its key
/// changed, and the key it had before when it did.
final class WorkHostRescan {
  const WorkHostRescan({
    required this.computer,
    required this.changed,
    this.previousFingerprint,
  });

  final WorkComputer computer;
  final bool changed;
  final String? previousFingerprint;
}
