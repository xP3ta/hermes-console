// The calls of Hilos (PROTOCOL §10, harness-plugin 1b7e167) on the shared
// [ConsoleAgentsClient]. Gating lives in the client itself: without the
// method's word in `features` nothing is sent, and a read-only connection
// sends only reads.
//
// Every method marked «owner confirmed» sends the contract's confirmation
// flag; the caller shows its dialog first.
library;

import 'dart:convert';

import 'console_agents_client.dart';
import 'console_agents_errors.dart';
import 'console_agents_models.dart';
import 'console_agents_work_models.dart';

/// `work.get`: the thread with its brief and tasks, and its sessions.
final class WorkDetail {
  const WorkDetail(this.work, this.sessions);

  final Work work;
  final List<AgentSession> sessions;
}

/// `work.undo`'s answer: the thread, and whether its branch was deleted
/// (`deleted`) or stayed (`kept`: the owner's own, one that was already
/// there, or a thread stored before §10.25); null from an older plugin.
final class WorkUndone {
  const WorkUndone(this.work, {this.branch});

  final Work work;
  final String? branch;

  bool get branchKept => branch == 'kept';
}

/// The params of `work.create`.
final class WorkDraft {
  const WorkDraft({
    required this.title,
    required this.brief,
    required this.clientRequestId,
    this.plan,
    this.agents,
    this.folder,
    this.worktreeMode,
    this.branch,
    this.base,
    this.existingBranch,
    this.host,
    this.permissions,
    this.confirmFull = false,
    this.mcpApps,
    this.origin,
    this.adoptAgent,
    this.adoptSession,
    this.start = true,
    this.maxRounds,
    this.createdByProfile,
    this.createdBySession,
    this.createdByToolCall,
    this.client = 'android',
    this.attachments,
  });

  final String title;
  final String brief;

  /// Repeating it returns the same thread (24 h), so a retry never makes two.
  final String clientRequestId;
  final String? plan;
  final List<WorkAgentChoice>? agents;
  final String? folder;

  /// `new`, `existing` or `none`; null leaves the server's default.
  final String? worktreeMode;
  final String? branch;
  final String? base;
  final String? existingBranch;
  final String? host;
  final AgentPermissions? permissions;
  final bool confirmFull;
  final List<String>? mcpApps;
  final WorkOrigin? origin;
  final String? adoptAgent;
  final String? adoptSession;
  final bool start;
  final int? maxRounds;

  /// The `work_create` tool call this materializes (§10.12 fallback).
  final String? createdByProfile;
  final String? createdBySession;
  final String? createdByToolCall;

  /// `created_by.client` (1.2.0-c8): which app the owner used. Not sent for
  /// a bot's thread, which the bot created.
  final String? client;

  /// Ids from `attachments.prepare`, uploaded already (≤ 10, §10.19).
  final List<String>? attachments;

  Map<String, dynamic> toJson() => {
    'title': title,
    'brief': brief,
    'plan': ?plan,
    if (agents != null) 'agents': [for (final a in agents!) a.toJson()],
    'folder': ?folder,
    if (worktreeMode != null)
      'worktree': {
        'mode': worktreeMode,
        'branch': ?branch,
        'base': ?base,
        'existing_branch': ?existingBranch,
      },
    'host': ?host,
    'permissions': ?permissions?.wire,
    if (confirmFull) 'confirm_full': true,
    if (mcpApps != null) 'apps': {'mcp': mcpApps},
    if (origin != null) 'origin': origin!.toJson(),
    if (adoptAgent != null && adoptSession != null)
      'adopt': {'agent': adoptAgent, 'agent_session': adoptSession},
    'start': start,
    if (maxRounds != null) 'review': {'max_rounds': maxRounds},
    if (createdByToolCall != null)
      'created_by_tool': {
        'profile': createdByProfile,
        'session': createdBySession,
        'tool_call_id': createdByToolCall,
      },
    if (createdByToolCall == null && client != null) 'client': client,
    if (attachments != null && attachments!.isNotEmpty)
      'attachments': attachments,
    'client_request_id': clientRequestId,
  };
}

/// The part of `work.git` this app uses (same shapes as Hermes'
/// `/api/git/review/*`).
enum WorkGitOp {
  list,
  diff,
  commit,
  push,
  revert;

  bool get write => this == commit || this == push || this == revert;
}

extension ConsoleAgentsWork on ConsoleAgentsClient {
  Future<Map<String, dynamic>> _call(
    String method, [
    Map<String, dynamic>? params,
  ]) async => AgentWire.map(await request(method, params));

  Work _work(String method, Map<String, dynamic> result) {
    final work = Work.fromJson(result['work']);
    if (work == null) {
      throw ConsoleAgentsRpcException(
        method: method,
        code: -32000,
        reason: ConsoleAgentsRpcReason.internal,
        message: '',
      );
    }
    return work;
  }

  // ------------------------------------------------------------------ threads

  Future<WorkPage> listWorks({
    List<WorkState>? states,
    bool archived = false,
    String? bot,
    String? originSession,
    double? before,
    int? limit,
    int? afterRev,
    bool watch = false,
  }) async => WorkPage.fromJson(
    await _call('work.list', {
      if (states != null) 'state': [for (final s in states) s.wire],
      'archived': archived,
      'bot': ?bot,
      'origin_session': ?originSession,
      'before': ?before,
      'limit': ?limit,
      'after_rev': ?afterRev,
      if (watch) 'watch': true,
    }),
  );

  Future<WorkDetail> getWork(String work, {bool refreshChanges = false}) async {
    final result = await _call('work.get', {
      'work': work,
      if (refreshChanges) 'refresh_changes': true,
    });
    return WorkDetail(_work('work.get', result), [
      for (final row in AgentWire.list(result['sessions']))
        ?AgentSession.fromJson(row),
    ]);
  }

  /// Owner confirmed when [WorkDraft.confirmFull].
  Future<Work> createWork(WorkDraft draft) async =>
      _work('work.create', await _call('work.create', draft.toJson()));

  /// Starts a proposed thread, with [edits] from «Cambiar».
  Future<Work> confirmWork(String work, {WorkDraftEdits? edits}) async {
    final changes = edits?.toJson();
    return _work(
      'work.confirm',
      await _call('work.confirm', {
        'work': work,
        if (changes != null && changes.isNotEmpty) 'edits': changes,
      }),
    );
  }

  /// [to] is `code`, `review`, a session id or a helper's `subagent_id`;
  /// [now] corrects the running turn, otherwise it waits for its end.
  /// [attachments] are ids already uploaded (`work_attachments`, ≤ 10); the
  /// text may then be empty.
  Future<({String session, String? subagentId, WorkDelivery delivered})>
  sendToWork(
    String work,
    String text, {
    String? to,
    bool now = false,
    String? clientId,
    List<String>? attachments,
  }) async {
    final bytes = utf8.encode(text).length;
    if (bytes > maxTextBytes) {
      throw ConsoleAgentsTextTooLarge(bytes, maxTextBytes);
    }
    final result = await _call('work.send', {
      'work': work,
      'text': text,
      'to': ?to,
      if (attachments != null && attachments.isNotEmpty)
        'attachments': attachments,
      'when': now ? 'now' : 'after',
      'id': ?clientId,
    });
    return (
      session: AgentWire.str(result['session']),
      subagentId: AgentWire.strOrNull(result['subagent_id']),
      delivered: WorkDelivery.of(result['delivered']),
    );
  }

  /// Without [target] the whole thread stops; with one (a `cas_…` or a
  /// helper's `subagent_id`, word `helpers`) that agent and what hangs from
  /// it. A helper that cannot be stopped alone answers `unsupported_child`
  /// with the parent to stop instead.
  Future<Work> stopWork(String work, {String? target}) async => _work(
    'work.stop',
    await _call('work.stop', {'work': work, 'target': ?target}),
  );

  /// `work.add_agent` [owner only] (1.2.0-c9): one more agent in a started
  /// thread. A `code` agent needs [task]; [permissions] at most the
  /// thread's. Repeating [clientRequestId] returns the same session.
  Future<({Work work, String session})> addWorkAgent(
    String work, {
    required String agent,
    required WorkAgentRole role,
    required String clientRequestId,
    String? task,
    AgentPermissions? permissions,
    bool confirmFull = false,
    String? account,
  }) async {
    final result = await _call('work.add_agent', {
      'work': work,
      'agent': agent,
      'role': role.wire,
      if (task != null && task.trim().isNotEmpty) 'task': task.trim(),
      'permissions': ?permissions?.wire,
      if (confirmFull) 'confirm_full': true,
      if (account != null && account.isNotEmpty && account != 'default')
        'account': account,
      'client_request_id': clientRequestId,
    });
    return (
      work: _work('work.add_agent', result),
      session: AgentWire.str(result['session']),
    );
  }

  /// `work.files {op: list}` of a thread on an SSH computer (`host_files`).
  /// [path] relative to the thread's folder; `""` is the folder.
  Future<WorkFileList> listWorkFiles(String work, String path) async =>
      WorkFileList.fromJson(
        await _call('work.files', {'work': work, 'op': 'list', 'path': path}),
      );

  /// `work.files {op: read}` (preview ≤ 512 KiB).
  Future<WorkFileRead> readWorkFile(String work, String path) async =>
      WorkFileRead.fromJson(
        await _call('work.files', {'work': work, 'op': 'read', 'path': path}),
      );

  /// `work.shell` (`host_shell`): how to open the terminal of a thread on an
  /// SSH computer with the app's own SSH.
  Future<WorkShell> workShell(String work) async =>
      WorkShell.fromJson(await _call('work.shell', {'work': work}));

  /// `work.terminal` (`work_terminal`): a one-use ticket for the terminal
  /// socket at the dashboard's address.
  Future<WorkTerminalTicket> workTerminal(String work) async {
    final ticket = WorkTerminalTicket.fromJson(
      await _call('work.terminal', {'work': work}),
    );
    if (ticket == null) {
      throw const ConsoleAgentsRpcException(
        method: 'work.terminal',
        code: -32000,
        reason: ConsoleAgentsRpcReason.internal,
        message: '',
      );
    }
    return ticket;
  }

  // -------------------------------------------------------------- §10.19

  /// `repos.clone` (`clone`): starts a clone of [url] into [parent] on
  /// [host] (`local` or an SSH computer's id).
  Future<WorkClone> cloneRepository({
    required String host,
    required String url,
    required String parent,
    String? name,
  }) async {
    final clone = WorkClone.fromJson(
      await _call('repos.clone', {
        'host': host,
        'url': url,
        'parent': parent,
        if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
      }),
    );
    if (clone == null) {
      throw const ConsoleAgentsRpcException(
        method: 'repos.clone',
        code: -32000,
        reason: ConsoleAgentsRpcReason.internal,
        message: '',
      );
    }
    return clone;
  }

  Future<WorkClone> cloneStatus(String op) async {
    final clone = WorkClone.fromJson(
      await _call('repos.clone.status', {'op': op}),
    );
    if (clone == null) {
      throw const ConsoleAgentsRpcException(
        method: 'repos.clone.status',
        code: -32000,
        reason: ConsoleAgentsRpcReason.notFound,
        message: '',
      );
    }
    return clone;
  }

  /// `attachments.prepare` (`work_attachments`): an id and where to upload.
  Future<WorkAttachmentSlot> prepareAttachment(String name, int size) async {
    final slot = WorkAttachmentSlot.fromJson(
      await _call('attachments.prepare', {'name': name, 'size': size}),
    );
    if (slot == null) {
      throw const ConsoleAgentsRpcException(
        method: 'attachments.prepare',
        code: -32000,
        reason: ConsoleAgentsRpcReason.internal,
        message: '',
      );
    }
    return slot;
  }

  /// A chip removed before sending.
  Future<void> dropAttachment(String attachment) async {
    await request('attachments.drop', {'attachment': attachment});
  }

  /// `webhooks.update` (`webhooks_update`): edits keeping the secret. Returns
  /// the webhook as Hermes lists it (never with the secret).
  Future<Map<String, dynamic>> updateWebhook({
    required String name,
    required Map<String, dynamic> changes,
    String? profile,
  }) async {
    final result = await _call('webhooks.update', {
      'profile': ?profile,
      'name': name,
      'changes': changes,
    });
    return AgentWire.map(result['webhook']);
  }

  // ------------------------------------------------------------- §10.17

  /// `subagent.list {session_id}`: the helpers of one agent's branch.
  Future<List<WorkSubagent>> listSubagents(String session) async {
    final result = await _call('subagent.list', {'session_id': session});
    return WorkSubagent.listOf(result['subagents']);
  }

  /// `subagent.steer`: `queued` or `rejected` (it does not take messages).
  Future<bool> steerSubagent(
    String session,
    String subagentId,
    String text,
  ) async {
    final result = await _call('subagent.steer', {
      'session_id': session,
      'subagent_id': subagentId,
      'text': text,
    });
    return AgentWire.str(result['status']) == 'queued';
  }

  /// `subagent.interrupt`: false when it is not its own, has ended or cannot
  /// be stopped alone.
  Future<bool> interruptSubagent(String session, String subagentId) async {
    final result = await _call('subagent.interrupt', {
      'session_id': session,
      'subagent_id': subagentId,
    });
    return AgentWire.boolean(result['found']);
  }

  /// `subagent.tail`: the last 16 KiB of a helper's text and steps.
  Future<({bool available, String text, bool truncated})> tailSubagent(
    String session,
    String subagentId,
  ) async {
    final result = await _call('subagent.tail', {
      'session_id': session,
      'subagent_id': subagentId,
    });
    return (
      available: AgentWire.boolean(result['available']),
      text: AgentWire.str(result['text']),
      truncated: AgentWire.boolean(result['truncated']),
    );
  }

  /// Owner confirmed when [confirmFull].
  Future<Work> setWork(
    String work, {
    String? title,
    AgentPermissions? permissions,
    bool confirmFull = false,
  }) async => _work(
    'work.set',
    await _call('work.set', {
      'work': work,
      'title': ?title,
      'permissions': ?permissions?.wire,
      if (confirmFull) 'confirm_full': true,
    }),
  );

  Future<Work> archiveWork(String work, {required bool archived}) async =>
      _work(
        'work.archive',
        await _call('work.archive', {'work': work, 'archived': archived}),
      );

  /// `work.retry` (`work_retry`, §10.23) [owner only]: a `failed` thread
  /// starts again by the same path as `work.create` (the brief with its
  /// external-content marker, each coder's part, the brief's attachments).
  /// Never re-send the brief with `work.send`.
  Future<Work> retryWork(String work) async =>
      _work('work.retry', await _call('work.retry', {'work': work}));

  /// Owner confirmed: removes the thread's own copy, and its branch only
  /// when the thread made it (§10.25: `branch` says which).
  Future<WorkUndone> undoWork(String work) async {
    final result = await _call('work.undo', {'work': work, 'confirm': true});
    return WorkUndone(
      _work('work.undo', result),
      branch: AgentWire.strOrNull(result['branch']),
    );
  }

  /// Git of a thread on an SSH computer. Writes are owner confirmed.
  Future<Map<String, dynamic>> workGit(
    String work,
    WorkGitOp op, {
    String? file,
    String? message,
    String? scope,
  }) => _call('work.git', {
    'work': work,
    'op': op.name,
    'file': ?file,
    'message': ?message,
    'scope': ?scope,
  });

  // ----------------------------------------------------------------- sessions

  /// `session.list {work}`: one thread's sessions.
  Future<List<AgentSession>> listWorkSessions(String work) async {
    final result = await _call('session.list', {'work': work});
    return [
      for (final row in AgentWire.list(result['sessions']))
        ?AgentSession.fromJson(row),
    ];
  }

  /// `session.create` with the §10.6 and §10.14 params: its own permissions
  /// (`full` owner confirmed) or [resume], the id of a conversation started
  /// outside Console.
  Future<AgentSession> createSessionWith({
    required String agent,
    required String cwd,
    String? title,
    AgentPermissions? permissions,
    bool confirmFull = false,
    String? resume,
    String? account,
  }) async {
    final result = await _call('session.create', {
      'agent': agent,
      'cwd': cwd,
      if (title != null && title.trim().isNotEmpty) 'title': title.trim(),
      'permissions': ?permissions?.wire,
      if (confirmFull) 'confirm_full': true,
      'resume': ?resume,
      if (account != null && account.isNotEmpty && account != 'default')
        'account': account,
    });
    final session = AgentSession.fromJson(result['session']);
    if (session == null) {
      throw const ConsoleAgentsRpcException(
        method: 'session.create',
        code: -32000,
        reason: ConsoleAgentsRpcReason.internal,
        message: '',
      );
    }
    return session;
  }

  /// `session.set_permissions`: this session only. `full` needs
  /// [confirmFull].
  Future<AgentSession?> setSessionPermissions(
    String session,
    AgentPermissions permissions, {
    bool confirmFull = false,
  }) async {
    final result = await _call('session.set_permissions', {
      'session': session,
      'permissions': permissions.wire,
      if (confirmFull) 'confirm_full': true,
    });
    return AgentSession.fromJson(result['session']);
  }

  // -------------------------------------------------------------------- needs

  Future<WorkNeeds> listNeeds({bool watch = false}) async =>
      WorkNeeds.fromJson(await _call('needs.list', {if (watch) 'watch': true}));

  // --------------------------------------------------------------------- bots

  Future<List<BotWorkStatus>> botsStatus() async {
    final result = await _call('bots.status', const {});
    return [
      for (final row in AgentWire.list(result['bots']))
        ?BotWorkStatus.fromJson(row),
    ];
  }

  Future<BotWorkStatus?> setBot(
    String profile, {
    BotAutonomy? autonomy,
    List<String>? appsAllowed,
    AgentPermissions? threadPermissions,
  }) async {
    final result = await _call('bots.set', {
      'profile': profile,
      'autonomy': ?autonomy?.wire,
      'apps_allowed': ?appsAllowed,
      'thread_permissions': ?threadPermissions?.wire,
      // «Todo» is the owner's, said with the protocol's word (c58).
      if (threadPermissions == AgentPermissions.full) 'confirm_full': true,
    });
    return BotWorkStatus.fromJson(result['bot']);
  }

  // -------------------------------------------------------------------- hosts

  Future<List<WorkComputer>> listHosts() async {
    final result = await _call('hosts.list', const {});
    return [
      for (final row in AgentWire.list(result['hosts']))
        ?WorkComputer.fromJson(row),
    ];
  }

  Future<WorkComputer> addHost({
    required String label,
    required String host,
    required String user,
    int port = 22,
    String? key,
  }) async {
    final result = await _call('hosts.add', {
      'label': label,
      'host': host,
      'user': user,
      'port': port,
      'key': ?key,
    });
    return _computer('hosts.add', result);
  }

  /// Owner confirmed: [fingerprint] must be exactly the one shown.
  Future<WorkComputer> trustHost(String host, String fingerprint) async =>
      _computer(
        'hosts.trust',
        await _call('hosts.trust', {'host': host, 'fingerprint': fingerprint}),
      );

  /// §10.27 (`hosts_rescan`): reads the computer's key again. The same
  /// confirmed key changes nothing; another one (or an unconfirmed computer)
  /// leaves it `trusted: false` with the key seen now, to be confirmed with
  /// [trustHost]. Never trusts anything by itself.
  Future<WorkHostRescan> rescanHost(String host) async {
    final result = await _call('hosts.rescan', {'host': host});
    final previous = result['previous_fingerprint'];
    return WorkHostRescan(
      computer: _computer('hosts.rescan', result),
      changed: result['changed'] == true,
      previousFingerprint: previous is String && previous.isNotEmpty
          ? previous
          : null,
    );
  }

  WorkComputer _computer(String method, Map<String, dynamic> result) {
    final computer = WorkComputer.fromJson(result['host']);
    if (computer == null) {
      throw ConsoleAgentsRpcException(
        method: method,
        code: -32000,
        reason: ConsoleAgentsRpcReason.internal,
        message: '',
      );
    }
    return computer;
  }

  Future<List<ConsoleAgent>> hostAgents(
    String host, {
    bool refresh = false,
  }) async {
    final result = await _call('hosts.agents', {
      'host': host,
      if (refresh) 'refresh': true,
    });
    return [
      for (final row in AgentWire.list(result['agents']))
        ?ConsoleAgent.fromJson(row),
    ];
  }

  /// Owner confirmed.
  Future<void> removeHost(String host) async {
    await request('hosts.remove', {'host': host});
  }

  // --------------------------------------------------------- GitHub / GitLab

  Future<({List<ForgeItem> items, bool more})> listIssues({
    String? folder,
    String? work,
    String? repo,
    required String source,
    required String kind,
    String filter = 'open',
    int page = 0,
  }) async {
    final result = await _call('issues.list', {
      ..._forgePlace(folder, work, repo),
      'source': source,
      'kind': kind,
      'filter': filter,
      'page': page,
    });
    return (
      items: [
        for (final row in AgentWire.list(result['items']))
          ?ForgeItem.fromJson(row),
      ],
      more: AgentWire.boolean(result['more']),
    );
  }

  Future<ForgeDetail> viewIssue({
    String? folder,
    String? work,
    String? repo,
    required String source,
    required String kind,
    required int number,
  }) async {
    final detail = ForgeDetail.fromJson(
      await _call('issues.view', {
        ..._forgePlace(folder, work, repo),
        'source': source,
        'kind': kind,
        'number': number,
      }),
    );
    if (detail == null) {
      throw const ConsoleAgentsRpcException(
        method: 'issues.view',
        code: -32000,
        reason: ConsoleAgentsRpcReason.notFound,
        message: '',
      );
    }
    return detail;
  }

  /// Owner confirmed. Returns the comment's URL.
  Future<String> commentIssue({
    String? folder,
    String? work,
    String? repo,
    required String source,
    required String kind,
    required int number,
    required String body,
  }) async {
    final result = await _call('issues.comment', {
      ..._forgePlace(folder, work, repo),
      'source': source,
      'kind': kind,
      'number': number,
      'body': body,
      'confirm': true,
    });
    return AgentWire.str(result['url']);
  }

  /// Owner confirmed.
  Future<({int number, String url})> createIssue({
    String? folder,
    String? work,
    String? repo,
    required String source,
    required String title,
    required String body,
  }) async {
    final result = await _call('issues.create', {
      ..._forgePlace(folder, work, repo),
      'source': source,
      'title': title,
      'body': body,
      'confirm': true,
    });
    return (
      number: AgentWire.integer(result['number']),
      url: AgentWire.str(result['url']),
    );
  }

  /// Owner confirmed. [method] is `merge`, `squash` or `rebase`.
  Future<bool> mergePullRequest({
    String? folder,
    String? work,
    String? repo,
    required String source,
    required int number,
    required String method,
  }) async {
    final result = await _call('prs.merge', {
      ..._forgePlace(folder, work, repo),
      'source': source,
      'number': number,
      'method': method,
      'confirm': true,
    });
    return AgentWire.boolean(result['merged']);
  }

  /// Owner confirmed. `prs.review` (plugin `forges.review`): [event] is
  /// `approve`, `request_changes` or `comment`; [body] is required except
  /// to approve. GitLab refuses `request_changes`. A plugin without the
  /// method answers -32601 (no feature word announces it).
  Future<void> reviewPullRequest({
    String? folder,
    String? work,
    String? repo,
    required String source,
    required int number,
    required String event,
    String body = '',
  }) async {
    await _call('prs.review', {
      ..._forgePlace(folder, work, repo),
      'source': source,
      'number': number,
      'event': event,
      if (body.isNotEmpty) 'body': body,
      'confirm': true,
    });
  }

  /// Where a forge call reads its repository: [repo] (`owner/name`, word
  /// `repos`), [work] (`forges_work`, §10.22: the thread's folder, also on
  /// an SSH computer) or a server [folder].
  static Map<String, dynamic> _forgePlace(
    String? folder,
    String? work, [
    String? repo,
  ]) {
    assert(
      folder != null || work != null || repo != null,
      'a folder, a thread or a repository',
    );
    if (repo != null) return {'repo': repo};
    return work != null ? {'work': work} : {'folder': folder};
  }

  /// `repos.list` (word `repos`, PROTOCOL §10.28, 1.2.0-c55): the signed-in
  /// account's own repositories on the server's `gh`/`glab` (up to 100;
  /// `more` says there may be others, with no next page). [host] is another
  /// GitHub/GitLab than github.com/gitlab.com, sent again with each `repo`.
  Future<({List<WorkRepo> repos, bool more})> listRepos({
    String source = 'github',
    String? host,
  }) async {
    final result = await _call('repos.list', {'source': source, 'host': ?host});
    return (
      repos: [
        for (final row in AgentWire.list(result['repos']))
          ?WorkRepo.fromJson(row),
      ],
      more: AgentWire.boolean(result['more']),
    );
  }

  /// `prs.files` (`pr_files`, §10.22): the files of any pull request.
  Future<({List<ForgePrFile> files, bool truncated})> prFiles({
    String? folder,
    String? work,
    String? repo,
    required String source,
    required int number,
  }) async {
    final result = await _call('prs.files', {
      ..._forgePlace(folder, work, repo),
      'source': source,
      'number': number,
    });
    return (
      files: [
        for (final row in AgentWire.list(result['files']))
          ?ForgePrFile.fromJson(row),
      ],
      truncated: AgentWire.boolean(result['truncated']),
    );
  }

  /// `prs.diff` (`pr_files`): one file's unified diff.
  Future<ForgePrDiff> prDiff({
    String? folder,
    String? work,
    String? repo,
    required String source,
    required int number,
    required String path,
  }) async {
    final result = await _call('prs.diff', {
      ..._forgePlace(folder, work, repo),
      'source': source,
      'number': number,
      'path': path,
    });
    return ForgePrDiff(
      path: AgentWire.strOrNull(result['path']) ?? path,
      kind: AgentWire.strOrNull(result['kind']) ?? 'update',
      diff: AgentWire.str(result['diff']),
      truncated: AgentWire.boolean(result['truncated']),
    );
  }

  Future<ForgeStatus> forgeStatus(String source, {String? host}) async =>
      ForgeStatus.fromJson(
        await _call('forges.status', {'source': source, 'host': ?host}),
      );

  /// A refused answer may carry the command to run by SSH
  /// ([ConsoleAgentsRpcException.login]).
  Future<ForgeLogin> forgeLogin(String source, {String? host}) async {
    final login = ForgeLogin.fromJson(
      await _call('forges.login', {'source': source, 'host': ?host}),
    );
    if (login == null) {
      throw const ConsoleAgentsRpcException(
        method: 'forges.login',
        code: -32000,
        reason: ConsoleAgentsRpcReason.internal,
        message: '',
      );
    }
    return login;
  }

  Future<({ForgeLoginState state, String? user})> forgeLoginStatus(
    String op,
  ) async {
    final result = await _call('forges.login.status', {'op': op});
    return (
      state: ForgeLoginState.of(result['state']),
      user: AgentWire.strOrNull(result['user']),
    );
  }

  /// Owner confirmed.
  Future<void> forgeLogout(String source, {String? host}) async {
    await request('forges.logout', {
      'source': source,
      'host': ?host,
      'confirm': true,
    });
  }

  // ------------------------------------------------------- usage and external

  Future<List<AgentUsage>> usage({
    String? work,
    String? session,
    double? since,
  }) async => (await usageTree(
    work: work,
    session: session,
    since: since,
    tree: false,
  )).agents;

  /// `usage.get`, with each agent's and helper's row when [tree] (word
  /// `helpers`, §10.17).
  Future<WorkUsage> usageTree({
    String? work,
    String? session,
    double? since,
    bool tree = true,
  }) async {
    final result = await _call('usage.get', {
      'work': ?work,
      'session': ?session,
      'since': ?since,
      if (tree) 'tree': true,
    });
    return WorkUsage(
      agents: [
        for (final row in AgentWire.list(result['agents']))
          ?AgentUsage.fromJson(row),
      ],
      tree: [
        for (final row in AgentWire.list(result['tree']))
          ?AgentUsageNode.fromJson(row),
      ],
      partial: AgentWire.boolean(result['partial']),
      accounts: [
        for (final row in AgentWire.list(result['accounts']))
          ?AgentUsage.fromJson(row),
      ],
    );
  }

  Future<List<ExternalConversation>> externalConversations({
    String? agent,
    String? cwd,
    int? limit,
  }) async {
    final result = await _call('external.list', {
      'agent': ?agent,
      'cwd': ?cwd,
      'limit': ?limit,
    });
    return [
      for (final row in AgentWire.list(result['conversations']))
        ?ExternalConversation.fromJson(row),
    ];
  }
}

/// `work.confirm.edits`: only what the owner changed on the plan card.
final class WorkDraftEdits {
  const WorkDraftEdits({
    this.title,
    this.brief,
    this.plan,
    this.agents,
    this.folder,
    this.worktreeMode,
    this.permissions,
    this.confirmFull = false,
  });

  final String? title;
  final String? brief;
  final String? plan;
  final List<WorkAgentChoice>? agents;
  final String? folder;
  final String? worktreeMode;
  final AgentPermissions? permissions;
  final bool confirmFull;

  Map<String, dynamic> toJson() => {
    'title': ?title,
    'brief': ?brief,
    'plan': ?plan,
    if (agents != null) 'agents': [for (final a in agents!) a.toJson()],
    'folder': ?folder,
    if (worktreeMode != null) 'worktree': {'mode': worktreeMode},
    'permissions': ?permissions?.wire,
    if (confirmFull) 'confirm_full': true,
  };
}
