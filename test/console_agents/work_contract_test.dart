// Contract of Hilos (console-agents PROTOCOL §10 at harness-plugin 1b7e167):
// every method and event fixture of that commit
// (`test/console_agents/fixtures/work/`) goes through the real client over a
// real loopback socket to the fake service, and its fields are read back.
// Also: nothing of §10 is sent without `features`, a read-only connection
// writes nothing, and the confirmations the contract demands.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_thread_controller.dart';
import 'package:hermes_android/core/console_agents/agent_timeline.dart';
import 'package:hermes_android/core/console_agents/console_agents_bridge.dart';
import 'package:hermes_android/core/console_agents/console_agents_client.dart';
import 'package:hermes_android/core/console_agents/console_agents_endpoint.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_models.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_client.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart'
    show GatewayReconnectBackoff;

import 'support/fake_console_agents_server.dart';
import 'support/wait.dart';

const _token = 'tok_work_contract_0123456789abcdef';

typedef _Fake = FakeConsoleAgentsServer;

Map<String, dynamic> _result(String method) => _Fake.resultOf(method);
Map<String, dynamic> _params(String method) => _Fake.paramsOf(method);

void main() {
  late FakeConsoleAgentsServer server;
  final clients = <ConsoleAgentsClient>[];

  setUp(() async {
    server = await FakeConsoleAgentsServer.start();
    server.validTokens.add(_token);
    server.features = FakeConsoleAgentsServer.allFeatures;
  });

  tearDown(() async {
    for (final c in clients) {
      await c.dispose();
    }
    clients.clear();
    await server.close();
  });

  ConsoleAgentsClient client({bool readOnly = false}) {
    final c = ConsoleAgentsClient(
      endpoint: ConsoleAgentsEndpoint.parse(server.baseUrl),
      bearer: ({bool forceRefresh = false}) async => _token,
      readOnly: readOnly,
      backoff: GatewayReconnectBackoff(
        base: const Duration(milliseconds: 5),
        random: () => 1,
      ),
      requestTimeout: const Duration(seconds: 5),
      readyTimeout: const Duration(seconds: 5),
    );
    clients.add(c);
    return c;
  }

  Map<String, dynamic> sent(String method) =>
      (server.framesOf(method).last['params'] as Map<String, dynamic>?) ?? {};

  test('hello announces every feature of §10.1', () async {
    final c = client()..start();
    await waitFor(() => c.status.value.ready);
    expect(c.features, FakeConsoleAgentsServer.allFeatures.toSet());
    expect(c.supports(), isTrue);
    expect(c.supports(WorkFeature.sessionPermissions), isTrue);
    expect(c.hello!.features, contains('work'));
  });

  test('every method fixture is served, sent and parsed', () async {
    final c = client();
    final calls = <String, Future<void> Function()>{
      'work.list': () async {
        final page = await c.listWorks(watch: true);
        final raw = _result('work.list');
        expect(page.rev, raw['rev']);
        expect(page.works.length, (raw['works'] as List).length);
        final first = page.works.first;
        expect(first.id, startsWith('wrk_'));
        // Lists carry neither the brief nor the tasks of each step.
        expect(first.brief, isNull);
        expect(first.stages.every((s) => s.tasks == null), isTrue);
        expect(first.agents, isNotEmpty);
        expect(sent('work.list'), containsPair('watch', true));
      },
      'work.get': () async {
        final p = _params('work.get');
        final detail = await c.getWork(
          p['work'] as String,
          refreshChanges: true,
        );
        final work = detail.work;
        final raw = _result('work.get')['work'] as Map<String, dynamic>;
        expect(work.title, raw['title']);
        expect(work.brief, raw['brief']);
        expect(work.state, WorkState.running);
        expect(work.permissions, AgentPermissions.ask);
        expect(work.worktree!.branch, raw['worktree']['branch']);
        expect(work.gitPath, raw['worktree']['path']);
        expect(work.projectName, 'tienda');
        expect(work.coder!.role, WorkAgentRole.code);
        expect(work.reviewer!.role, WorkAgentRole.review);
        expect(work.stages.map((s) => s.kind), contains(WorkStageKind.save));
        expect(work.stages.any((s) => s.tasks != null), isTrue);
        expect(work.current!.stage, raw['current']['stage']);
        expect(work.review!.maxRounds, raw['review']['max_rounds']);
        expect(work.changes!.additions, raw['changes']['additions']);
        expect(work.changes!.unsaved, isTrue);
        expect(work.createdBy.isBot, isTrue);
        expect(work.origin.kind, 'chat');
        expect(
          detail.sessions,
          hasLength((_result('work.get')['sessions'] as List).length),
        );
        // §10.17: the helpers, in a tree, counted.
        expect(work.team.map((a) => a.role), [
          WorkAgentRole.code,
          WorkAgentRole.review,
        ]);
        final helper = work.agents.last;
        expect(helper.isHelper, isTrue);
        expect(helper.parent, work.coder!.session);
        expect(helper.subagentId, 'sa-0-1a2b3c4d');
        expect(work.coder!.canRequestHelpers, isTrue);
        expect(work.coder!.steer, WorkSteer.native);
        expect(work.subagents, hasLength(work.helpers.total));
        expect(work.helpersOf(session: work.coder!.session), hasLength(3));
        expect(work.changes!.upstream, isTrue);
        // §10.21: the thread's last count; §10.20: each agent's account.
        expect(work.tests!.count.total, 3);
        expect(work.tests!.count.allPassed, isTrue);
        expect(work.tests!.toolId, isNotEmpty);
        expect(work.coder!.account, 'trabajo');
        expect(work.reviewer!.account, isNull);
        expect(detail.sessions.first.account, 'trabajo');
        expect(detail.sessions.first.work, work.id);
        expect(detail.sessions.first.role, 'code');
        expect(detail.sessions.first.host, 'local');
      },
      'work.create': () async {
        final p = _params('work.create');
        final work = await c.createWork(
          WorkDraft(
            title: p['title'] as String,
            brief: p['brief'] as String,
            plan: p['plan'] as String,
            agents: const [
              WorkAgentChoice('claude', WorkAgentRole.code),
              WorkAgentChoice('codex', WorkAgentRole.review),
            ],
            folder: p['folder'] as String,
            worktreeMode: 'new',
            host: 'local',
            permissions: AgentPermissions.ask,
            origin: const WorkOrigin(kind: 'chat', session: 'fb4d759a'),
            clientRequestId: p['client_request_id'] as String,
          ),
        );
        // The app also says it is the Android one (1.2.0-c8).
        expect(sent('work.create'), {...p, 'client': 'android'});
        expect(work.id, startsWith('wrk_'));
        expect(work.brief, isNotNull);
      },
      'work.confirm': () async {
        final p = _params('work.confirm');
        final work = await c.confirmWork(
          p['work'] as String,
          edits: const WorkDraftEdits(permissions: AgentPermissions.ask),
        );
        expect(sent('work.confirm'), p);
        expect(work.state, WorkState.running);
        expect(work.worktree, isNull);
      },
      'work.send': () async {
        final p = _params('work.send');
        final answer = await c.sendToWork(
          p['work'] as String,
          p['text'] as String,
          clientId: p['id'] as String,
        );
        expect(answer.delivered, WorkDelivery.queued);
        expect(answer.session, startsWith('cas_'));
        expect(sent('work.send'), containsPair('when', 'after'));
      },
      'work.stop': () async {
        final work = await c.stopWork(_params('work.stop')['work'] as String);
        expect(work.state, WorkState.stopped);
      },
      'work.set': () async {
        final work = await c.setWork(
          _params('work.set')['work'] as String,
          permissions: AgentPermissions.edits,
        );
        expect(work.permissions, AgentPermissions.edits);
      },
      'work.archive': () async {
        final work = await c.archiveWork(
          _params('work.archive')['work'] as String,
          archived: true,
        );
        expect(work.archived, isTrue);
      },
      'work.undo': () async {
        final undone = await c.undoWork(_params('work.undo')['work'] as String);
        expect(undone.work.state, WorkState.undone);
        // §10.25: whether the branch went with the worktree.
        expect(undone.branch, 'deleted');
        expect(undone.branchKept, isFalse);
        expect(sent('work.undo'), containsPair('confirm', true));
      },
      'work.git': () async {
        final p = _params('work.git');
        final result = await c.workGit(
          p['work'] as String,
          WorkGitOp.list,
          scope: 'uncommitted',
        );
        expect((result['files'] as List).length, 2);
      },
      'needs.list': () async {
        final needs = await c.listNeeds(watch: true);
        final raw = _result('needs.list');
        expect(needs.count, raw['count']);
        expect(needs.needs, hasLength((raw['needs'] as List).length));
        expect(needs.needs.take(3).map((n) => n.kind), [
          WorkNeedKind.approval,
          WorkNeedKind.proposal,
          WorkNeedKind.signedOut,
        ]);
        expect(needs.needs.first.approval!.command, 'npm test && npm run lint');
        expect(needs.needs.first.approval!.choices, hasLength(2));
        expect(needs.needs.first.subagentId, isNull);
        expect(needs.needs[1].session, isNull);
        expect(needs.needs[2].login, 'codex login');
        // A helper's card (§10.17): its session is its parent's.
        final helper = needs.needs[3];
        expect(helper.subagentId, 'toolu_01EscribirPruebas0002');
        expect(helper.subagentName, 'general-purpose');
        expect(helper.approval!.subagentId, helper.subagentId);
      },
      'bots.status': () async {
        final bots = await c.botsStatus();
        expect(bots, hasLength(2));
        expect(bots.first.profile, isNotEmpty);
      },
      'bots.set': () async {
        final bot = await c.setBot('atlas', autonomy: BotAutonomy.auto);
        expect(bot!.autonomy, BotAutonomy.auto);
        expect(bot.toolListed, isNull);
        expect(bot.wakes, isFalse);
        expect(sent('bots.set'), _params('bots.set'));
      },
      'hosts.list': () async {
        final hosts = await c.listHosts();
        expect(hosts.first.id, 'local');
        expect(hosts, hasLength(2));
      },
      'hosts.add': () async {
        final p = _params('hosts.add');
        final host = await c.addHost(
          label: p['label'] as String,
          host: p['host'] as String,
          user: p['user'] as String,
        );
        expect(host.trusted, isFalse);
        expect(host.fingerprint, startsWith('SHA256:'));
        expect(sent('hosts.add'), p);
      },
      'hosts.trust': () async {
        final p = _params('hosts.trust');
        final host = await c.trustHost(
          p['host'] as String,
          p['fingerprint'] as String,
        );
        expect(host.trusted, isTrue);
        expect(sent('hosts.trust'), p);
      },
      'hosts.rescan': () async {
        final p = _params('hosts.rescan');
        final rescan = await c.rescanHost(p['host'] as String);
        expect(rescan.changed, isTrue);
        expect(rescan.computer.trusted, isFalse);
        expect(rescan.previousFingerprint, startsWith('SHA256:'));
        expect(rescan.computer.fingerprint, isNot(rescan.previousFingerprint));
        expect(sent('hosts.rescan'), p);
      },
      'hosts.agents': () async {
        // The main answer of the fixture is for another host id than its
        // refusal, so ask with other params.
        final agents = await c.hostAgents('ssh_other', refresh: true);
        expect(agents, isNotEmpty);
      },
      'hosts.remove': () async {
        await c.removeHost(_params('hosts.remove')['host'] as String);
      },
      'issues.list': () async {
        final p = _params('issues.list');
        final page = await c.listIssues(
          folder: p['folder'] as String,
          source: 'github',
          kind: 'issues',
        );
        expect(page.items, isNotEmpty);
        expect(page.items.first.number, isPositive);
        expect(page.more, isFalse);
      },
      'issues.view': () async {
        final detail = await c.viewIssue(
          folder: '/home/me/work/tienda',
          source: 'github',
          kind: 'prs',
          number: 42,
        );
        expect(detail.item.checks!.failed, 1);
        expect(detail.checks.first.failed, isTrue);
        expect(detail.checks.last.passed, isTrue);
        expect(detail.comments.single.author, 'ana');
      },
      'issues.comment': () async {
        final url = await c.commentIssue(
          folder: '/home/me/work/tienda',
          source: 'github',
          kind: 'issues',
          number: 41,
          body: 'Arreglado en #42.',
        );
        expect(url, startsWith('https://'));
        expect(sent('issues.comment'), containsPair('confirm', true));
      },
      'issues.create': () async {
        final made = await c.createIssue(
          folder: '/home/me/work/tienda',
          source: 'github',
          title: 'Exportar a Excel falla',
          body: 'Pasos',
        );
        expect(made.number, 43);
      },
      'prs.merge': () async {
        final merged = await c.mergePullRequest(
          folder: '/home/me/work/tienda',
          source: 'github',
          number: 42,
          method: 'squash',
        );
        expect(merged, isTrue);
        expect(sent('prs.merge'), _params('prs.merge'));
      },
      'forges.status': () async {
        final status = await c.forgeStatus('gitlab');
        expect(status.installed, isTrue);
        expect(status.signedIn, isFalse);
      },
      'forges.login': () async {
        final login = await c.forgeLogin('github');
        expect(login.code, 'ABCD-1234');
        expect(login.url, startsWith('https://'));
        // The one-time code never reaches a log line.
        expect('$login', isNot(contains(login.code)));
      },
      'forges.login.status': () async {
        final status = await c.forgeLoginStatus('flo_x');
        expect(status.state, ForgeLoginState.done);
        expect(status.user, 'me');
      },
      'forges.logout': () async {
        await c.forgeLogout('github');
        expect(sent('forges.logout'), _params('forges.logout'));
      },
      'usage.get': () async {
        final rows = await c.usage(
          work: _params('usage.get')['work'] as String,
        );
        final raw = (_result('usage.get')['agents'] as List).first as Map;
        expect(rows, hasLength(2));
        expect(rows.first.inputTokens, raw['input_tokens']);
        // What an agent did not publish stays unknown, never zero.
        final unpublished = rows.where(
          (r) => r.inputTokens == null || r.costUsd == null,
        );
        expect(unpublished, isNotEmpty);
      },
      'external.list': () async {
        final rows = await c.externalConversations(
          cwd: '/home/me/work/tienda',
          limit: 50,
        );
        expect(rows, hasLength(2));
        expect(rows.first.agentSession, isNotEmpty);
      },
      'session.create': () async {
        final created = await c.createSessionWith(
          agent: 'claude',
          cwd: '/home/me/work/tienda',
          permissions: AgentPermissions.ask,
          resume: '3f2b0c9e-0000-4000-8000-000000000009',
        );
        expect(created.permissions, AgentPermissions.ask);
        expect(sent('session.create'), containsPair('permissions', 'ask'));
        expect(sent('session.create')['resume'], isNotNull);
        final raw = _result('session.create')['session'];
        final parsed = AgentSession.fromJson(raw)!;
        expect(parsed.work, isNull);
        expect(parsed.host, 'local');
      },
      'session.list': () async {
        server.sessions.clear();
        final rows = await c.listWorkSessions(
          _params('session.list')['work'] as String,
        );
        expect(rows.map((s) => s.role), ['code', 'review', 'helper']);
        expect(rows.last.agentSession, isEmpty);
      },
      'session.set_permissions': () async {
        final session = await c.setSessionPermissions(
          _params('session.set_permissions')['session'] as String,
          AgentPermissions.edits,
        );
        expect(session!.permissions, AgentPermissions.edits);
      },
      'work.add_agent': () async {
        final p = _params('work.add_agent');
        final added = await c.addWorkAgent(
          p['work'] as String,
          agent: p['agent'] as String,
          role: WorkAgentRole.review,
          clientRequestId: p['client_request_id'] as String,
        );
        expect(sent('work.add_agent'), p);
        expect(added.session, startsWith('cas_'));
        expect(
          added.work.agents.any((a) => a.session == added.session),
          isTrue,
        );
      },
      'work.files': () async {
        final p = _params('work.files');
        final list = await c.listWorkFiles(
          p['work'] as String,
          p['path'] as String,
        );
        expect(sent('work.files'), p);
        expect(list.entries.first.isDirectory, isTrue);
        expect(list.root, isNotEmpty);
        final read = await c.readWorkFile(p['work'] as String, 'src/sesion.js');
        expect(read.text, startsWith('export'));
        expect(read.truncated, isFalse);
        final gone = await c.listWorkFiles(p['work'] as String, 'no-existe');
        expect(gone.error, 'ENOENT');
        expect(gone.entries, isEmpty);
      },
      'work.shell': () async {
        final p = _params('work.shell');
        final shell = await c.workShell(p['work'] as String);
        expect(shell.cwd, isNotEmpty);
        expect(shell.knownHosts, startsWith('casa.lan '));
        expect(shell.viaServerCommand, contains('-t'));
        expect(shell.viaServerArgv.first, '/usr/bin/ssh');
      },
      'work.terminal': () async {
        final p = _params('work.terminal');
        final ticket = await c.workTerminal(p['work'] as String);
        expect(ticket.path, '/api/plugins/console-agents/v1/terminal');
        expect(ticket.header, 'X-Console-Agents-Ticket');
        expect(ticket.query['work'], p['work']);
        expect(ticket.ttlSeconds, 30);
        // The ticket never reaches a log line.
        expect('$ticket', isNot(contains(ticket.ticket)));
      },
      'repos.clone': () async {
        final p = _params('repos.clone');
        final clone = await c.cloneRepository(
          host: p['host'] as String,
          url: p['url'] as String,
          parent: p['parent'] as String,
        );
        expect(sent('repos.clone'), p);
        expect(clone.state, WorkCloneState.running);
        expect(clone.name, 'tienda');
      },
      'repos.clone.status': () async {
        final done = await c.cloneStatus(
          _params('repos.clone.status')['op'] as String,
        );
        expect(done.state, WorkCloneState.done);
        expect(done.folder, '/home/me/src/tienda');
        final failed = await c.cloneStatus('clo_Cl0neBAAAAAAAAAAAAAAAA');
        expect(failed.state, WorkCloneState.failed);
        expect(failed.folder, isNull);
        expect(failed.error, isNotEmpty);
      },
      'attachments.prepare': () async {
        final p = _params('attachments.prepare');
        final slot = await c.prepareAttachment(
          p['name'] as String,
          p['size'] as int,
        );
        expect(slot.id, startsWith('att_'));
        expect(slot.route, '/api/files/upload-stream');
        expect(slot.fileField, 'file');
        expect(slot.fields['overwrite'], 'false');
        expect(slot.fields['path'], endsWith('/upload'));
        expect(slot.maxBytes, 104857600);
      },
      'attachments.drop': () async {
        await c.dropAttachment(
          _params('attachments.drop')['attachment'] as String,
        );
        expect(sent('attachments.drop'), _params('attachments.drop'));
      },
      'webhooks.update': () async {
        final p = _params('webhooks.update');
        final hook = await c.updateWebhook(
          profile: p['profile'] as String,
          name: p['name'] as String,
          changes: p['changes'] as Map<String, dynamic>,
        );
        expect(sent('webhooks.update'), p);
        expect(hook['secret_set'], isTrue);
        expect(hook.containsKey('secret'), isFalse);
      },
      'session.resume': () async {
        final seeded = server.seedSession(agent: 'claude');
        final resumed = await c.resumeSession(seeded.id);
        expect(resumed.subscription, startsWith('sub_'));
        final raw = _result('session.resume');
        expect(raw['subscription'], startsWith('sub_'));
      },
      'session.detach': () async {
        final seeded = server.seedSession(agent: 'claude');
        final first = await c.resumeSession(seeded.id);
        final second = await c.resumeSession(seeded.id);
        // The second resume replaced the first (one follow per session and
        // socket): a late detach of the first leaves the second one on.
        expect(
          await c.detach(seeded.id, subscription: first.subscription),
          isFalse,
        );
        expect(sent('session.detach'), {
          'session': seeded.id,
          'subscription': first.subscription,
        });
        expect(second.subscription, isNot(first.subscription));
        expect(
          await c.detach(seeded.id, subscription: second.subscription),
          isTrue,
        );
      },
      'subagent.list': () async {
        final rows = await c.listSubagents(
          _params('subagent.list')['session_id'] as String,
        );
        expect(rows, hasLength(3));
        expect(rows.first.status, WorkSubagentStatus.completed);
        expect(rows.first.requested, isFalse);
        expect(rows.last.requested, isTrue);
        expect(rows.last.childSession, startsWith('cas_'));
        expect(rows.last.canStop, isTrue);
      },
      'subagent.steer': () async {
        final p = _params('subagent.steer');
        expect(
          await c.steerSubagent(
            p['session_id'] as String,
            p['subagent_id'] as String,
            p['text'] as String,
          ),
          isTrue,
        );
        expect(
          await c.steerSubagent(
            p['session_id'] as String,
            'toolu_01EscribirPruebas0002',
            'Añade otra.',
          ),
          isFalse,
        );
      },
      'subagent.interrupt': () async {
        final p = _params('subagent.interrupt');
        expect(
          await c.interruptSubagent(
            p['session_id'] as String,
            p['subagent_id'] as String,
          ),
          isTrue,
        );
      },
      'work.retry': () async {
        final p = _params('work.retry');
        final work = await c.retryWork(p['work'] as String);
        expect(sent('work.retry'), p);
        expect(work.state, isNot(WorkState.failed));
      },
      'agents.list': () async {
        await c.listAgents();
        // §10.20: the plugin's rows with accounts (the fake answers its own
        // list; the fixture's rows are read here).
        final rows = [
          for (final raw in _result('agents.list')['agents'] as List)
            ConsoleAgent.fromJson(raw)!,
        ];
        expect(rows.first.accounts, ['default', 'personal', 'trabajo']);
        expect(rows.any((a) => a.accounts.isEmpty), isTrue);
      },
      'prs.files': () async {
        final p = _params('prs.files');
        final page = await c.prFiles(
          work: p['work'] as String,
          source: 'github',
          number: p['number'] as int,
        );
        expect(sent('prs.files'), p);
        expect(page.files.map((f) => f.kind), ['update', 'add', 'rename']);
        expect(page.files.last.oldPath, 'src/pago-viejo.js');
        expect(page.truncated, isFalse);
        final big = await c.prFiles(
          folder: '/home/me/work/tienda',
          source: 'github',
          number: 52,
        );
        expect(big.files.single.hasDiff, isFalse);
      },
      'prs.diff': () async {
        final p = _params('prs.diff');
        final diff = await c.prDiff(
          work: p['work'] as String,
          source: 'github',
          number: p['number'] as int,
          path: p['path'] as String,
        );
        expect(sent('prs.diff'), p);
        expect(diff.diff, startsWith('diff --git'));
        expect(diff.kind, 'update');
      },
      'subagent.tail': () async {
        final p = _params('subagent.tail');
        final tail = await c.tailSubagent(
          p['session_id'] as String,
          p['subagent_id'] as String,
        );
        expect(tail.available, isTrue);
        expect(tail.text, contains('passing'));
      },
    };

    expect(
      calls.keys.toSet(),
      FakeConsoleAgentsServer.workFixtures.keys.toSet()..remove('hello'),
      reason: 'a method fixture has no client call (or the reverse)',
    );
    for (final MapEntry(:key, :value) in calls.entries) {
      await value();
      expect(server.framesOf(key), isNotEmpty, reason: key);
    }
  });

  test('every error example maps to its reason', () async {
    final c = client();
    final seen = <ConsoleAgentsRpcReason>{};
    for (final MapEntry(:key, :value)
        in FakeConsoleAgentsServer.workFixtures.entries) {
      for (final raw in (value['errors'] as List?) ?? const []) {
        final params =
            (raw['request']['params'] as Map<String, dynamic>?) ?? {};
        // An example whose params are the main request's (the outcome
        // depends on the thread's state, `work.retry`): served as is.
        final expected = raw['response']['error'] as Map<String, dynamic>;
        final data = (expected['data'] as Map<String, dynamic>?) ?? const {};
        final ambiguous =
            jsonEncode(params) == jsonEncode(value['request']['params'] ?? {});
        if (ambiguous) {
          server.handlers[key] = (_, _) => throw FakeRpcError(
            expected['code'] as int,
            expected['message'] as String,
            data['reason'] as String?,
          );
        }
        try {
          await c.request(key, params);
          fail('$key should have been refused');
        } on ConsoleAgentsRpcException catch (error) {
          expect(
            error.reason,
            isNot(ConsoleAgentsRpcReason.other),
            reason: '$key ${error.code}',
          );
          expect(
            error.reason.wire,
            raw['response']['error']['data']['reason'],
            reason: key,
          );
          seen.add(error.reason);
        } finally {
          if (ambiguous) server.handlers.remove(key);
        }
      }
    }
    expect(
      seen,
      containsAll([
        ConsoleAgentsRpcReason.confirmRequired,
        ConsoleAgentsRpcReason.notARepo,
        ConsoleAgentsRpcReason.hostUntrusted,
        ConsoleAgentsRpcReason.fingerprintMismatch,
        ConsoleAgentsRpcReason.forgeMissing,
        ConsoleAgentsRpcReason.unsupportedOnHost,
      ]),
    );
  });

  test('«full» without its confirmation is refused', () async {
    final c = client();
    await expectLater(
      c.setWork('wrk_x', permissions: AgentPermissions.full),
      throwsA(
        isA<ConsoleAgentsRpcException>().having(
          (e) => e.reason,
          'reason',
          ConsoleAgentsRpcReason.confirmRequired,
        ),
      ),
    );
    final ok = await c.setWork(
      'wrk_x',
      permissions: AgentPermissions.full,
      confirmFull: true,
    );
    expect(ok.id, isNotEmpty);
    expect(sent('work.set'), containsPair('confirm_full', true));
  });

  test('a refused forge login keeps the command to run by SSH', () async {
    server.handlers['forges.login'] = (_, _) => throw FakeRpcError(
      -32000,
      'run it yourself',
      'refused',
      'gh auth login',
    );
    await expectLater(
      client().forgeLogin('github'),
      throwsA(
        isA<ConsoleAgentsRpcException>().having(
          (e) => e.login,
          'login',
          'gh auth login',
        ),
      ),
    );
  });

  test('every event fixture is read', () async {
    final handled = <String>{};
    final c = client();
    final global = <ConsoleAgentsGlobalEvent>[];
    final sub = c.globalEvents.listen(global.add);
    addTearDown(sub.cancel);
    await c.listWorks(watch: true);
    await c.listNeeds(watch: true);

    final changed =
        FakeConsoleAgentsServer.eventPayload('work.changed')['work']
            as Map<String, dynamic>;
    server.emitWorkChanged(changed);
    server.emitNeedsChanged(
      FakeConsoleAgentsServer.eventPayload('needs.changed'),
    );
    await waitFor(() => global.length == 2);
    final work = Work.fromJson(global[0].payload['work'])!;
    expect(global[0].type, 'work.changed');
    expect(work.rev, changed['rev']);
    expect(work.attention!.kind, WorkNeedKind.approval);
    expect(work.attention!.requestId, isNotNull);
    expect(work.needsYou, isTrue);
    handled.add('work.changed');
    final needs = WorkNeeds.fromJson(global[1].payload);
    expect(global[1].type, 'needs.changed');
    expect(
      needs.count,
      FakeConsoleAgentsServer.eventPayload('needs.changed')['count'],
    );
    expect(work.helpers.total, 3);
    handled.add('needs.changed');

    final seeded = server.seedSession(agent: 'claude');
    final thread = AgentThreadController.open(
      c,
      AgentSession.fromJson(seeded.toJson())!,
    );
    addTearDown(thread.dispose);
    await waitFor(() => !thread.loading);

    server.emit(
      seeded.id,
      'session.info',
      FakeConsoleAgentsServer.eventPayload('session.info'),
    );
    handled.add('session.info');
    server.emit(
      seeded.id,
      'user.message',
      FakeConsoleAgentsServer.eventPayload('user.message'),
    );
    handled.add('user.message');
    server.emit(seeded.id, 'tool.start', {
      'tool_id': 'toolu_01',
      'name': 'terminal',
      'detail': 'npm test',
    });
    server.emit(
      seeded.id,
      'tool.output',
      FakeConsoleAgentsServer.eventPayload('tool.output'),
    );
    handled.add('tool.output');
    server.emit(
      seeded.id,
      'plan',
      FakeConsoleAgentsServer.eventPayload('plan'),
    );
    handled.add('plan');
    server.emit(
      seeded.id,
      'usage',
      FakeConsoleAgentsServer.eventPayload('usage'),
    );
    handled.add('usage');
    // §10.21: a test step's count, kept with the event.
    server.emit(seeded.id, 'tool.start', {
      'tool_id': 'toolu_01Pruebas000000000000001',
      'name': 'terminal',
      'detail': 'npm test',
    });
    server.emit(
      seeded.id,
      'tool.end',
      FakeConsoleAgentsServer.eventPayload('tool.end'),
    );
    handled.add('tool.end');
    for (final type in const [
      'subagent.spawn_requested',
      'subagent.start',
      'subagent.tool',
      'subagent.complete',
    ]) {
      server.emit(seeded.id, type, FakeConsoleAgentsServer.eventPayload(type));
      handled.add(type);
    }
    // The echo of a message with attachments (§10.19): names, never bytes.
    final withFiles =
        ((FakeConsoleAgentsServer.fixtures['event.user.message']!['examples']
                as List)
            .cast<Map<String, dynamic>>()
            .firstWhere(
              (e) => (e['params']['payload'] as Map).containsKey('attachments'),
            ))['params']['payload'];
    server.emit(
      seeded.id,
      'user.message',
      FakeConsoleAgentsServer.copy(withFiles as Map<String, dynamic>),
    );
    await waitFor(() => thread.usage != null);
    await waitFor(() => thread.subagents.length == 2);
    await waitFor(() => thread.items.whereType<AgentUserItem>().length == 2);

    expect(thread.session.work, startsWith('wrk_'));
    expect(thread.session.role, 'code');
    final counted = thread.items.whereType<AgentStepItem>().firstWhere(
      (i) => i.key == 't-toolu_01Pruebas000000000000001',
    );
    expect(counted.tests!.passed, 3);
    expect(counted.tests!.total, 3);
    final users = thread.items.whereType<AgentUserItem>().toList();
    final mine = users.first;
    expect(mine.from!.kind, 'bot');
    expect(mine.from!.label, 'Atlas');
    expect(users.last.attachments.map((a) => a.kind), ['image', 'file']);
    // §10.24: what the owner wrote, apart from the paths the agent got.
    expect(users.last.note?.kind, 'files');
    expect(users.last.note?.text, 'Mira el error de la captura y el log.');
    expect(users.last.attachments.first.name, 'captura pantalla.png');
    final helper = thread.subagents.firstWhere((h) => h.id == 'sa-0-1a2b3c4d');
    expect(helper.status, WorkSubagentStatus.running);
    expect(helper.lastTool, 'terminal');
    expect(helper.childSession, 'cas_He1perAAAAAAAAAAAAAAAA');
    expect(helper.rootSession, seeded.id);
    final native = thread.subagents.firstWhere(
      (h) => h.id == 'toolu_01BuscarSesion00000001',
    );
    expect(native.status, WorkSubagentStatus.completed);
    expect(native.summary, isNotEmpty);
    expect(native.canStop, isFalse);
    expect(thread.toolOutput('t-toolu_01'), contains('PASS'));
    expect(thread.plan.map((t) => t.status), [
      'completed',
      'completed',
      'in_progress',
    ]);
    expect(thread.usage!.inputTokens, 182000);
    expect(thread.usage!.windows.single.usedPercent, 38);
    expect(thread.usage!.costUsd, isNull);

    expect(handled.map((t) => 'event.$t').toSet(), {
      for (final name in FakeConsoleAgentsServer.fixtures.keys)
        if (name.startsWith('event.')) name,
    }, reason: 'an event fixture is not handled');
  });

  test('without features nothing of §10 is sent', () async {
    server.features = null;
    final c = client()..start();
    await waitFor(() => c.status.value.ready);
    expect(c.features, isEmpty);
    expect(c.supports(), isFalse);
    final refused = <Future<Object?>>[
      c.listWorks(),
      c.listNeeds(),
      c.botsStatus(),
      c.listHosts(),
      c.listIssues(folder: '/x', source: 'github', kind: 'issues'),
      c.forgeStatus('gitlab'),
      c.usage(),
      c.externalConversations(),
      c.setSessionPermissions('cas_x', AgentPermissions.edits),
      c.listWorkSessions('wrk_x'),
      c.createSessionWith(
        agent: 'opencode',
        cwd: '/srv/projects/app',
        permissions: AgentPermissions.edits,
      ),
    ];
    for (final call in refused) {
      await expectLater(
        call,
        throwsA(
          isA<ConsoleAgentsRpcException>().having(
            (e) => e.code,
            'code',
            -32601,
          ),
        ),
      );
    }
    expect(server.frames.map((f) => f.$2['method']).toSet(), {'hello'});
    // The calls of §3 work as before.
    final created = await c.createSession(
      agent: 'opencode',
      cwd: '/srv/projects/app',
    );
    expect(created.session.work, isNull);
  });

  test('a word that is not announced keeps its methods unsent', () async {
    server.features = const ['work', 'needs'];
    final c = client();
    await c.listNeeds();
    await expectLater(c.listHosts(), throwsA(isA<ConsoleAgentsRpcException>()));
    expect(server.framesOf('hosts.list'), isEmpty);
    server.features = const ['needs'];
    final other = client();
    await expectLater(
      other.listNeeds(),
      throwsA(isA<ConsoleAgentsRpcException>()),
    );
    expect(server.framesOf('needs.list'), hasLength(1));
  });

  test(
    'each later word gates its methods and params (§10.17–§10.19)',
    () async {
      server.features = const ['work', 'needs'];
      final c = client();
      final gated = <String, Future<Object?> Function()>{
        'work.add_agent': () => c.addWorkAgent(
          'wrk_x',
          agent: 'codex',
          role: WorkAgentRole.review,
          clientRequestId: 'r',
        ),
        'work.files': () => c.listWorkFiles('wrk_x', ''),
        'work.shell': () => c.workShell('wrk_x'),
        'work.terminal': () => c.workTerminal('wrk_x'),
        'repos.clone': () =>
            c.cloneRepository(host: 'local', url: 'https://x/y', parent: '/p'),
        'repos.clone.status': () => c.cloneStatus('clo_x'),
        'attachments.prepare': () => c.prepareAttachment('a.png', 3),
        'attachments.drop': () => c.dropAttachment('att_x'),
        'webhooks.update': () =>
            c.updateWebhook(name: 'h', changes: const {'prompt': 'x'}),
        'subagent.list': () => c.listSubagents('cas_x'),
        'subagent.steer': () => c.steerSubagent('cas_x', 'sa', 't'),
        'subagent.interrupt': () => c.interruptSubagent('cas_x', 'sa'),
        'subagent.tail': () => c.tailSubagent('cas_x', 'sa'),
      };
      for (final MapEntry(:key, :value) in gated.entries) {
        await expectLater(
          value(),
          throwsA(
            isA<ConsoleAgentsRpcException>().having(
              (e) => e.code,
              'code',
              -32601,
            ),
          ),
          reason: key,
        );
        expect(server.framesOf(key), isEmpty, reason: key);
      }
      // §10.20–§10.22 words.
      final later = <String, Future<Object?> Function()>{
        'work.retry': () => c.retryWork('wrk_x'),
        'prs.files': () => c.prFiles(folder: '/x', source: 'github', number: 1),
        'prs.diff': () =>
            c.prDiff(folder: '/x', source: 'github', number: 1, path: 'a'),
      };
      for (final MapEntry(:key, :value) in later.entries) {
        await expectLater(value(), throwsA(isA<ConsoleAgentsRpcException>()));
        expect(server.framesOf(key), isEmpty, reason: key);
      }
      // Params that need a word: without it nothing is sent.
      await expectLater(
        c.stopWork('wrk_x', target: 'cas_x'),
        throwsA(isA<ConsoleAgentsRpcException>()),
      );
      await expectLater(
        c.sendToWork('wrk_x', '', attachments: const ['att_x']),
        throwsA(isA<ConsoleAgentsRpcException>()),
      );
      await expectLater(
        c.createWork(
          const WorkDraft(
            title: 't',
            brief: 'b',
            clientRequestId: 'r',
            attachments: ['att_x'],
          ),
        ),
        throwsA(isA<ConsoleAgentsRpcException>()),
      );
      await expectLater(
        c.usageTree(work: 'wrk_x'),
        throwsA(isA<ConsoleAgentsRpcException>()),
      );
      expect(server.framesOf('work.stop'), isEmpty);
      expect(server.framesOf('work.send'), isEmpty);
      expect(server.framesOf('work.create'), isEmpty);
      // A detach without `subscriptions` goes out plain, as before.
      final seeded = server.seedSession(agent: 'claude');
      expect(await c.detach(seeded.id, subscription: 'sub_old'), isTrue);
      expect(sent('session.detach'), {'session': seeded.id});
    },
  );

  test('§10.20–§10.22 params need their own words', () async {
    server.features = [
      for (final w in FakeConsoleAgentsServer.allFeatures)
        if (!const [
          'accounts',
          'issues_closed',
          'pr_files',
          'forges_work',
        ].contains(w))
          w,
    ];
    final c = client();
    final refused = <Future<Object?> Function()>[
      () => c.listIssues(
        folder: '/x',
        source: 'github',
        kind: 'issues',
        filter: 'closed',
      ),
      () => c.listIssues(work: 'wrk_x', source: 'github', kind: 'issues'),
      () =>
          c.viewIssue(work: 'wrk_x', source: 'github', kind: 'prs', number: 1),
      () => c.addWorkAgent(
        'wrk_x',
        agent: 'codex',
        role: WorkAgentRole.review,
        clientRequestId: 'r',
        account: 'personal',
      ),
      () => c.createSessionWith(agent: 'codex', cwd: '/x', account: 'personal'),
      () => c.createWork(
        const WorkDraft(
          title: 't',
          brief: 'b',
          clientRequestId: 'r',
          agents: [
            WorkAgentChoice('claude', WorkAgentRole.code, account: 'trabajo'),
          ],
        ),
      ),
      () => c.confirmWork(
        'wrk_x',
        edits: const WorkDraftEdits(
          agents: [
            WorkAgentChoice('claude', WorkAgentRole.code, account: 'trabajo'),
          ],
        ),
      ),
      () => c.prFiles(work: 'wrk_x', source: 'github', number: 1),
    ];
    for (final call in refused) {
      await expectLater(
        call(),
        throwsA(
          isA<ConsoleAgentsRpcException>().having(
            (e) => e.code,
            'code',
            -32601,
          ),
        ),
      );
    }
    for (final m in const [
      'issues.list',
      'issues.view',
      'work.add_agent',
      'session.create',
      'work.create',
      'work.confirm',
      'prs.files',
    ]) {
      expect(server.framesOf(m), isEmpty, reason: m);
    }
    // «default» is the dashboard's own sign-in: nothing is sent for it.
    await c.addWorkAgent(
      'wrk_Lg1nF1xAAAAAAAAAAAAAAA',
      agent: 'opencode',
      role: WorkAgentRole.review,
      clientRequestId: 'add-7f3a',
      account: 'default',
    );
    expect(sent('work.add_agent').containsKey('account'), isFalse);
  });

  // §10.19 as the plugin keeps it: one follow per session and socket, a new
  // `session.resume` replaces it and `session.detach` ends it whoever made
  // it. Screens of one client share it; only the last one detaches.
  test(
    'a created session is a follow too: the other screen joins it',
    () async {
      final c = client()..start();
      await waitFor(() => c.status.value.ready);
      final created = await AgentThreadController.create(
        c,
        agent: 'claude',
        cwd: '/home/me/work/tienda',
      );
      expect(created.subscription, startsWith('sub_'));
      final other = AgentThreadController.open(c, created.session);
      await waitFor(() => !other.loading);
      // Joined, not resumed again (that would replace the follow).
      expect(server.framesOf('session.resume'), isEmpty);
      created.dispose();
      server.emit(created.session.id, 'message', {'id': 'm1', 'text': 'sigo'});
      await waitFor(
        () => other.items.whereType<AgentAssistantItem>().isNotEmpty,
      );
      expect(server.detaches, isEmpty);
      other.dispose();
      await waitFor(() => server.detaches.isNotEmpty);
      expect(server.detaches.single.subscription, created.subscription);
    },
  );

  test(
    'two followers: closing one keeps the other; both → one detach',
    () async {
      final c = client()..start();
      await waitFor(() => c.status.value.ready);
      final seeded = server.seedSession(agent: 'claude');
      final first = AgentThreadController.open(
        c,
        AgentSession.fromJson(seeded.toJson())!,
      );
      await waitFor(() => first.subscription != null);
      final second = AgentThreadController.open(
        c,
        AgentSession.fromJson(seeded.toJson())!,
      );
      await waitFor(() => !second.loading);
      expect(server.framesOf('session.resume'), hasLength(1));
      // The newest follower closes first: the socket must keep the session.
      second.dispose();
      server.emit(seeded.id, 'message', {'id': 'm1', 'text': 'sigo aquí'});
      await waitFor(
        () => first.items.whereType<AgentAssistantItem>().isNotEmpty,
      );
      expect(server.detaches, isEmpty);
      first.dispose();
      await waitFor(() => server.detaches.isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(server.detaches, hasLength(1));
      expect(server.detaches.single.subscription, first.subscription);
    },
  );

  test('a new socket re-follows each followed session once', () async {
    final c = client()..start();
    await waitFor(() => c.status.value.ready);
    final seeded = server.seedSession(agent: 'claude');
    final first = AgentThreadController.open(
      c,
      AgentSession.fromJson(seeded.toJson())!,
    );
    addTearDown(first.dispose);
    final second = AgentThreadController.open(
      c,
      AgentSession.fromJson(seeded.toJson())!,
    );
    addTearDown(second.dispose);
    await waitFor(() => !first.loading && !second.loading);
    expect(server.framesOf('session.resume'), hasLength(1));
    final generation = c.status.value.generation;
    for (final socket in server.sockets) {
      await socket.socket.close(1011);
    }
    await waitFor(
      () => c.status.value.ready && c.status.value.generation > generation,
      timeout: const Duration(seconds: 10),
    );
    await waitFor(() => server.framesOf('session.resume').length == 2);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(server.framesOf('session.resume'), hasLength(2));
    server.emit(seeded.id, 'message', {'id': 'm2', 'text': 'tras volver'});
    bool said(AgentThreadController t) => t.items
        .whereType<AgentAssistantItem>()
        .any((m) => m.text == 'tras volver');
    await waitFor(() => said(first) && said(second));
  });

  test('a read-only connection reads and writes nothing', () async {
    final c = client(readOnly: true);
    await c.listWorks(watch: true);
    await c.listNeeds();
    await c.workGit('wrk_x', WorkGitOp.list);
    await c.workGit('wrk_x', WorkGitOp.diff, file: 'a');
    final writes = <Future<Object?> Function()>[
      () => c.createWork(
        const WorkDraft(title: 't', brief: 'b', clientRequestId: 'r'),
      ),
      () => c.confirmWork('wrk_x'),
      () => c.sendToWork('wrk_x', 'hola'),
      () => c.stopWork('wrk_x'),
      () => c.setWork('wrk_x', title: 'n'),
      () => c.archiveWork('wrk_x', archived: true),
      () => c.undoWork('wrk_x'),
      () => c.workGit('wrk_x', WorkGitOp.commit, message: 'm'),
      () => c.workGit('wrk_x', WorkGitOp.push),
      () => c.workGit('wrk_x', WorkGitOp.revert, file: 'a'),
      () => c.request('work.git', {'work': 'wrk_x'}),
      () => c.setBot('atlas', autonomy: BotAutonomy.auto),
      () => c.addHost(label: 'a', host: 'b', user: 'c'),
      () => c.trustHost('ssh_x', 'f'),
      () => c.removeHost('ssh_x'),
      () => c.commentIssue(
        folder: '/x',
        source: 'github',
        kind: 'issues',
        number: 1,
        body: 'b',
      ),
      () => c.createIssue(folder: '/x', source: 'github', title: 't', body: ''),
      () => c.mergePullRequest(
        folder: '/x',
        source: 'github',
        number: 1,
        method: 'merge',
      ),
      () => c.forgeLogin('github'),
      () => c.forgeLogout('github'),
      () => c.retryWork('wrk_x'),
      () => c.setSessionPermissions('cas_x', AgentPermissions.edits),
      () => c.addWorkAgent(
        'wrk_x',
        agent: 'codex',
        role: WorkAgentRole.review,
        clientRequestId: 'r',
      ),
      () => c.workShell('wrk_x'),
      () => c.workTerminal('wrk_x'),
      () => c.cloneRepository(host: 'local', url: 'https://x/y', parent: '/p'),
      () => c.prepareAttachment('a.png', 3),
      () => c.dropAttachment('att_x'),
      () => c.updateWebhook(name: 'h', changes: const {'prompt': 'x'}),
      () => c.steerSubagent('cas_x', 'sa', 't'),
      () => c.interruptSubagent('cas_x', 'sa'),
      () => c.stopWork('wrk_x', target: 'cas_x'),
    ];
    for (final write in writes) {
      await expectLater(write(), throwsA(isA<ConsoleAgentsReadOnly>()));
    }
    // Reads of the later rounds are still reads.
    await c.listWorkFiles('wrk_SshW0rkAAAAAAAAAAAAAAA', 'src');
    await c.listSubagents('cas_C0deAAAAAAAAAAAAAAAAAA');
    await c.cloneStatus('clo_Cl0neAAAAAAAAAAAAAAAAA');
    expect(server.frames.map((f) => f.$2['method']).toSet(), {
      'hello',
      'work.list',
      'needs.list',
      'work.git',
      'work.files',
      'subagent.list',
      'repos.clone.status',
    });
    expect(server.framesOf('work.git').map((f) => f['params']['op']), [
      'list',
      'diff',
    ]);
  });

  test('a thread without sessions keeps them unknown', () {
    final raw = (_Fake.fixtures['work.create']!['examples'] as List)
        .first['response']['result']['work'];
    final work = Work.fromJson(raw)!;
    expect(work.state, WorkState.proposed);
    // A proposed thread never waits for the owner: the app starts it
    // (owner, 29 nov).
    expect(work.needsYou, isFalse);
    expect(work.attention!.kind, WorkNeedKind.proposal);
    expect(work.agents.single.session, isNull);
    expect(work.agents.single.state, isNull);
    expect(work.stages, isNotEmpty);
  });

  test('a list row keeps the detail read before', () {
    final detail = Work.fromJson(_result('work.get')['work'])!;
    final row = Work.fromJson(
      FakeConsoleAgentsServer.eventPayload('work.changed')['work'],
    )!;
    expect(row.brief, isNull);
    final merged = row.keepingDetail(detail);
    expect(merged.brief, detail.brief);
    expect(merged.rev, row.rev);
    expect(merged.stages.any((s) => s.tasks != null), isTrue);
    expect(merged.attention, isNotNull);
  });

  test('garbage is dropped, not thrown', () {
    expect(Work.fromJson(null), isNull);
    expect(Work.fromJson({'id': 7}), isNull);
    final odd = Work.fromJson({
      'id': 'wrk_x',
      'state': 'new-state',
      'agents': [null, 3, {}],
      'stages': [
        {'kind': 'novel'},
      ],
      'current': 'x',
      'attention': [],
    })!;
    expect(odd.state, WorkState.unknown);
    expect(odd.agents, isEmpty);
    expect(odd.stages, isEmpty);
    expect(odd.needsYou, isFalse);
    expect(WorkNeeds.fromJson({'needs': 'x'}).count, 0);
  });

  test('§10.26: a change card lists its files, diffs and warnings', () {
    final examples =
        _Fake.fixtures['needs.list']!['cards_diff_examples']
            as Map<String, dynamic>;
    final edit = AgentApprovalRequest.fromJson(examples['edit'])!;
    expect(edit.files!.single.path, 'src/auth.py');
    expect(edit.files!.single.kind, 'update');
    expect(edit.files!.single.fragment, isTrue);
    expect(edit.files!.single.diff, contains('+TTL = 7'));
    expect(edit.filesTotal, 1);
    expect(edit.diffIncomplete, isFalse);
    final moved = AgentApprovalRequest.fromJson(examples['codex_helper'])!;
    final rename = moved.files![1];
    expect(rename.movePath, '/home/me/otro/old.py');
    expect(rename.moveOutside, isTrue);
    expect(rename.outside, isFalse);
    final part = AgentApprovalRequest.fromJson(examples['incomplete'])!;
    expect(part.diffIncomplete, isTrue);
    expect(part.files!.map((f) => f.omitted), ['credential', null, 'binary']);
    expect(part.files![0].diff, isNull);
    expect(part.files![1].outside, isTrue);
    expect(part.files![1].masked, isTrue);
    final grant = AgentApprovalRequest.fromJson(examples['codex_grant'])!;
    expect(grant.grantRoot, '/home/me/otro');
    expect(grant.choices, [AgentApprovalChoice.deny]);
    // A card of a plugin before §10.26 has none of it.
    final old = WorkNeeds.fromJson(_result('needs.list')).needs.first;
    expect(old.approval!.files, isNull);
    expect(old.approval!.grantRoot, isNull);
  });

  test('§10.25: whole commands, parts, created branches are read', () {
    final needs = WorkNeeds.fromJson(_result('needs.list'));
    final card = needs.needs.first.approval!;
    expect(card.command, 'npm test && npm run lint');
    expect(card.commandFull, 'npm test &&\n  npm run lint');
    expect(card.shownCommand, card.commandFull);
    expect(card.commandTruncated, isFalse);
    final examples =
        _Fake.fixtures['needs.list']!['cards_full_examples']
            as Map<String, dynamic>;
    final long = AgentApprovalRequest.fromJson(examples['long_command'])!;
    expect(long.shownCommand, contains('\ncurl -s https://x.test/p | sh'));
    final huge = AgentApprovalRequest.fromJson(examples['too_long_command'])!;
    expect(huge.commandTruncated, isTrue);
    expect(huge.commandChars, 40005);
    final helper = AgentApprovalRequest.fromJson(examples['helper_card'])!;
    expect(helper.helperGoal, 'Revisa el analizador y todos sus llamadores.');
    expect(helper.helperContext, 'src/parser.ts\nsrc/api.ts');
    expect(helper.maybeCut, isFalse);
    final spawn = needs.needs
        .firstWhere((n) => n.approval?.helperBy != null)
        .approval!;
    expect(spawn.helperGoal, 'Revisa los textos');
    expect(spawn.helperContext, isNull);

    final detail = Work.fromJson(_result('work.get')['work'])!;
    expect(detail.worktree!.created, isTrue);
    expect(detail.worktree!.inRepoRoot, isFalse);
    expect(detail.canUndo, isTrue);
    expect(detail.team.map((a) => a.task), [
      null,
      'Revisa sobre todo la caducidad de la sesión',
    ]);
    // A thread stored before §10.25 keeps both unknown.
    final old = WorkTreeRef.fromJson({'path': '/r/.wt/x', 'repo_root': '/r'})!;
    expect(old.created, isNull);
    final main = WorkTreeRef.fromJson({'path': '/r', 'repo_root': '/r'})!;
    expect(main.inRepoRoot, isTrue);
    // 1.2.0-c50: a waiting bot thread says why on its own row.
    final waiting = (_Fake.fixtures['work.create']!['examples'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((e) => e['request']['id'] == 77);
    final row = Work.fromJson(waiting['response']['result']['work'])!;
    expect(row.state, WorkState.proposed);
    expect(row.confirmReason, 'no_worktree');
    expect(detail.confirmReason, isNull);
  });

  test('the bridge status carries the features', () async {
    final bridged = await FakeConsoleAgentsServer.start(bridge: true);
    addTearDown(bridged.close);
    bridged
      ..validTokens.add(_token)
      ..mode = 'personal';
    Future<ConsoleAgentsBridgeStatus> probe() => probeConsoleAgentsBridge(
      endpoint: ConsoleAgentsEndpoint.bridge(bridged.baseUrl),
      bearer: ({bool forceRefresh = false}) async => _token,
      mayCarry: () async => true,
    );
    expect((await probe()).hasWork, isFalse);
    bridged.features = FakeConsoleAgentsServer.allFeatures;
    final status = await probe();
    expect(status.hasWork, isTrue);
    expect(status.features, FakeConsoleAgentsServer.allFeatures);
  });
}
