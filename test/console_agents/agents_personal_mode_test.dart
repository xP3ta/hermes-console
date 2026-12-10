// 1.5.0 «agents like T3»: the Dashboard bridge reached with the connection's
// ordinary sign-in (a user name and password: a session cookie), the personal
// mode of the frozen contract and «Activate». Real loopback sockets against
// the fake bridge, and a MockClient Dashboard.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_thread_controller.dart';
import 'package:hermes_android/core/console_agents/agent_timeline.dart';
import 'package:hermes_android/core/console_agents/console_agents_bridge.dart';
import 'package:hermes_android/core/console_agents/console_agents_directory.dart';
import 'package:hermes_android/core/console_agents/console_agents_endpoint.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_hub.dart';
import 'package:hermes_android/core/console_agents/console_agents_install.dart';
import 'package:hermes_android/core/console_agents/console_agents_models.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/services/connection_manager.dart'
    show DashboardClient;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_console_agents_server.dart';
import 'support/wait.dart';

const _cookie = 'hermes_session_at=SENTINEL_COOKIE_4d1f';
const _sha = '0123456789abcdef0123456789abcdef01234567';

SavedConnection _connection(String dashboard, {bool readOnly = false}) =>
    SavedConnection(
      id: 'p1',
      label: 'p1',
      host: Uri.parse(dashboard).host,
      port: 8642,
      apiKey: '',
      dashboardUrl: dashboard,
      readOnly: readOnly,
    );

DashboardClient _passwordDashboard(Uri base, {http.Client? httpClient}) =>
    DashboardClient(
      host: base.host,
      port: base.port,
      useHttps: base.scheme == 'https',
      basicUser: 'ana',
      basicPass: 'synthetic-pass',
      httpClientOverride: httpClient,
    );

ConsoleAgentsHub _hub(Uri base) => ConsoleAgentsHub(
  dashboardSource: (_) {
    final dashboard = _passwordDashboard(base);
    return (
      bearer: dashboard.consoleAgentsBearer,
      request: dashboard.consoleAgentsRequest,
      close: dashboard.close,
    );
  },
);

/// The agents of the frozen contract.
Map<String, dynamic> _agent(
  String id, {
  bool enabled = true,
  bool available = true,
  String? reason,
}) => {
  'id': id,
  'label': id,
  'kind': 'builtin',
  'custom': false,
  'program': id,
  'installed': true,
  'login': '$id login',
  'install': 'install $id',
  'mark': id,
  'continues': true,
  'asks_checked': true,
  'enabled': enabled,
  'detected': true,
  'version': '1.2.3',
  'signed_in': null,
  'available': available,
  'reason': reason,
  'permissions_supported': ['ask', 'full'],
};

Matcher _rpc(int code, ConsoleAgentsRpcReason reason) => throwsA(
  isA<ConsoleAgentsRpcException>()
      .having((e) => e.code, 'code', code)
      .having((e) => e.reason, 'reason', reason),
);

void main() {
  group('a user name and password, personal mode', () {
    late FakeConsoleAgentsServer server;
    late ConsoleAgentsHub hub;
    late ConsoleAgentsLease lease;

    setUp(() async {
      server = await FakeConsoleAgentsServer.start(bridge: true)
        ..mode = 'personal'
        ..loginCookie = _cookie
        ..agents = [
          _agent('claude'),
          _agent('codex', enabled: false, reason: 'disabled'),
        ];
      hub = _hub(Uri.parse(server.baseUrl));
      lease = hub.acquire(_connection(server.baseUrl));
    });

    tearDown(() async {
      lease.release();
      await server.close();
    });

    test('the ticket is bought with the session cookie; the socket carries '
        'only the ticket', () async {
      final detection = await lease.detect();
      expect(detection.route, ConsoleAgentsRoute.bridge);
      expect(detection.bridge!.mode, ConsoleAgentsMode.personal);
      final client = lease.client..start();
      final agents = await client.listAgents();
      expect(agents.map((a) => a.usable), [true, false]);
      expect(agents.first.version, '1.2.3');
      expect(agents.first.signedIn, isNull);
      expect(agents.first.permissionsSupported, [
        AgentPermissions.ask,
        AgentPermissions.full,
      ]);
      expect(agents.last.reason, AgentUnavailableReason.disabled);

      expect(server.logins, 1);
      expect(server.ticketPosts, 1);
      expect(server.ticketRequestHeaders.single['cookie'], contains(_cookie));
      expect(
        server.ticketRequestHeaders.single.containsKey('authorization'),
        isFalse,
      );
      final upgrade = server.upgradeRequestHeaders.single;
      expect(upgrade['x-console-agents-ticket'], server.issuedTickets.single);
      expect(upgrade.containsKey('cookie'), isFalse);
      expect(upgrade.containsKey('authorization'), isFalse);
      // The cookie went nowhere but the plugin.
      for (final seen in server.cookiesSeen) {
        expect(seen.path, startsWith('/api/plugins/console-agents/'));
      }
    });

    test('switches, settings and their refusals', () async {
      await lease.detect();
      final client = lease.client..start();

      final on = await client.setAgentEnabled('codex', true);
      expect(on!.enabled, isTrue);
      expect(server.framesOf('agents.set').single['params'], {
        'agent': 'codex',
        'enabled': true,
      });

      var settings = await client.getSettings();
      expect(settings.permissions, AgentPermissions.ask);
      expect(settings.defaultCwd, isNull);
      settings = await client.setSettings(permissions: AgentPermissions.edits);
      expect(settings.permissions, AgentPermissions.edits);
      expect(server.framesOf('settings.set').last['params'], {
        'permissions': 'edits',
      });
      settings = await client.setSettings(defaultCwd: '/srv/projects/app');
      expect(settings.defaultCwd, '/srv/projects/app');
      settings = await client.setSettings(clearDefaultCwd: true);
      expect(settings.defaultCwd, isNull);
      expect(server.framesOf('settings.set').last['params'], {
        'default_cwd': null,
      });
      await expectLater(
        client.setSettings(defaultCwd: '/etc'),
        _rpc(-32000, ConsoleAgentsRpcReason.forbiddenCwd),
      );

      await client.setAgentEnabled('codex', false);
      await expectLater(
        client.createSession(agent: 'codex', cwd: '/srv/projects/app'),
        _rpc(-32000, ConsoleAgentsRpcReason.refused),
      );
    });

    // Plugin 1.2.1 answers `permissions: ask` (a session outside a thread)
    // with `thread_permissions: full` and `permissions_saved: false`. Sending
    // the `ask` read back would save it and move threads to «ask»: a change
    // of folder sends only the folder.
    test('the threads\' mode is read apart; a folder change never sends the '
        'mode read', () async {
      await lease.detect();
      final client = lease.client..start();
      var settings = await client.getSettings();
      expect(settings.permissions, AgentPermissions.ask);
      expect(settings.threadPermissions, AgentPermissions.full);
      expect(settings.permissionsSaved, isFalse);

      settings = await client.setSettings(defaultCwd: '/srv/projects/app');
      settings = await client.setSettings(clearDefaultCwd: true);
      expect([
        for (final frame in server.framesOf('settings.set')) frame['params'],
      ], [
        {'default_cwd': '/srv/projects/app'},
        {'default_cwd': null},
      ]);
      expect(settings.threadPermissions, AgentPermissions.full);
      expect(settings.permissionsSaved, isFalse);

      settings = await client.setSettings(permissions: AgentPermissions.edits);
      expect(settings.threadPermissions, AgentPermissions.edits);
      expect(settings.permissionsSaved, isTrue);
    });

    test('a switched off agent’s thread still reads its history', () async {
      await lease.detect();
      final client = lease.client..start();
      await client.listAgents();
      final off = server.seedSession(agent: 'codex', title: 'Antes');
      server.emit(off.id, 'user.message', {'id': 'm1', 'text': 'Hola'});
      final thread = AgentThreadController.open(
        client,
        (await client.listSessions()).single,
      );
      addTearDown(thread.dispose);
      await waitFor(() => !thread.loading);
      expect(thread.loadError, isNull);
      expect(thread.items.whereType<AgentUserItem>().map((i) => i.text), [
        'Hola',
      ]);
      expect(server.framesOf('session.history'), isNotEmpty);
    });

    test('the status says what is installed and that a restart is due; an '
        'agent says the version it needs', () async {
      server
        ..installedVersion = '1.1.0'
        ..restartRequired = true
        ..agents = [
          {
            ..._agent(
              'claude',
              available: false,
              reason: 'unsupported_version',
            ),
            'min_version': '2.0.0',
          },
        ];
      final bridge = (await lease.detect()).bridge!;
      expect(bridge.pluginVersion, '1.0.0');
      expect(bridge.installedVersion, '1.1.0');
      expect(bridge.restartRequired, isTrue);
      final agent = (await (lease.client..start()).listAgents()).single;
      expect(agent.minVersion, '2.0.0');
      expect(agent.offered, isFalse);
    });

    test('signed out at the start, expired mid-turn and recovered: the thread '
        'starts, says it once per message and continues', () async {
      Map<String, dynamic> out() => {
        ..._agent('claude', available: false, reason: 'signed_out'),
        'signed_in': false,
      };
      server.agents = [out()];
      await lease.detect();
      final client = lease.client..start();

      // Signed out before the first message: listed, and not blocked.
      final offer = await ConsoleAgentsDirectory(
        hub: hub,
      ).look(_connection(server.baseUrl));
      expect(offer.agents.single.signedOut, isTrue);
      final thread = await AgentThreadController.create(
        client,
        agent: 'claude',
        cwd: '/srv/projects/app',
      );
      addTearDown(thread.dispose);
      await waitFor(() => !thread.loading);
      final id = thread.session.id;

      Iterable<AgentNoticeItem> notices() => thread.items
          .whereType<AgentNoticeItem>()
          .where((n) => n.kind == AgentNoticeKind.signedOut);
      Future<void> expires(String text) async {
        await thread.send(text);
        server
          ..emit(id, 'turn.start', {})
          ..emit(id, 'delta', {'text': 'a medias'})
          ..emit(id, 'session.error', {
            'kind': 'signed_out',
            'message': 'signed out',
            'login': 'claude auth login',
          })
          ..emit(id, 'turn.end', {
            'outcome': 'error',
            'signed_out': true,
            'login': 'claude auth login',
          });
        await waitFor(() => !thread.running);
      }

      await expires('Hola');
      await waitFor(() => notices().isNotEmpty);
      expect(notices().single.login, 'claude auth login');
      // The same again for the next message: one more, not two.
      await expires('¿Y ahora?');
      await waitFor(() => notices().length == 2);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(notices(), hasLength(2));

      // Signed in on the server: «Check again» asks the agent anew.
      server.agents = [
        {..._agent('claude'), 'signed_in': true},
      ];
      final after = (await client.listAgents(refresh: true)).single;
      expect(after.usable, isTrue);
      expect(after.signedIn, isTrue);
      expect(
        server.framesOf('agents.list').last['params'],
        containsPair('refresh', true),
      );
      await thread.send('Sigue');
      server
        ..emit(id, 'turn.start', {})
        ..emit(id, 'message', {'id': 'a1', 'text': 'Listo'})
        ..emit(id, 'turn.end', {'outcome': 'done'});
      await waitFor(
        () => thread.items.whereType<AgentAssistantItem>().any(
          (i) => i.text == 'Listo',
        ),
      );
      expect(thread.items.whereType<AgentUserItem>().map((i) => i.text), [
        'Hola',
        '¿Y ahora?',
        'Sigue',
      ]);
      expect(thread.session.id, id);
      expect(server.framesOf('session.create'), hasLength(1));
    });

    test('«New chat» is offered the agents that can start, and the usual '
        'folder', () async {
      server.defaultCwd = '/srv/projects/site';
      final directory = ConsoleAgentsDirectory(hub: hub);
      final offer = await directory.look(_connection(server.baseUrl));
      expect(offer.agents.map((a) => a.id), ['claude']);
      expect(offer.defaultCwd, '/srv/projects/site');
      expect(
        (await directory.look(
          _connection(server.baseUrl, readOnly: true),
        )).isEmpty,
        isTrue,
      );
    });
  });

  test('service mode refuses a cookie sign-in with bearer_required: «this '
      'connection cannot», without signing in again', () async {
    final server = await FakeConsoleAgentsServer.start(bridge: true)
      ..mode = 'service'
      ..loginCookie = _cookie;
    final hub = _hub(Uri.parse(server.baseUrl));
    final lease = hub.acquire(_connection(server.baseUrl));
    addTearDown(() async {
      lease.release();
      await server.close();
    });
    final detection = await lease.detect();
    expect(detection.bridge!.mode, ConsoleAgentsMode.service);
    await expectLater(
      (lease.client..start()).listAgents(),
      throwsA(
        isA<ConsoleAgentsException>().having(
          (e) => e.kind,
          'kind',
          ConsoleAgentsFailureKind.authUnsupported,
        ),
      ),
    );
    expect(server.ticketPosts, 1);
    expect(server.logins, 1);
    expect(server.upgrades, 0);
  });

  group('DashboardClient.consoleAgentsRequest', () {
    final base = Uri.parse('https://hermes.example.org');
    final status = Uri.parse(
      'https://hermes.example.org/api/plugins/console-agents/v1/status',
    );
    late List<http.BaseRequest> seen;
    late http.Response Function(http.BaseRequest) answer;

    DashboardClient client() {
      final dashboard = _passwordDashboard(
        base,
        httpClient: MockClient((request) async {
          seen.add(request);
          if (request.url.path == '/auth/password-login') {
            return http.Response(
              '{}',
              200,
              headers: {'set-cookie': '$_cookie; Path=/'},
            );
          }
          return answer(request);
        }),
      );
      addTearDown(dashboard.close);
      return dashboard;
    }

    setUp(() {
      seen = [];
      answer = (_) => http.Response('{}', 200);
    });

    test('a closed path sends nothing, not even the password', () async {
      final response = await client().consoleAgentsRequest(
        'GET',
        status,
        mayCarry: () async => false,
      );
      expect(response, isNull);
      expect(seen, isEmpty);
    });

    test('a path that closes after the sign-in stops the request', () async {
      var asked = 0;
      final response = await client().consoleAgentsRequest(
        'GET',
        status,
        mayCarry: () async => ++asked == 1,
      );
      expect(response, isNull);
      expect(seen.map((r) => r.url.path), isNot(contains(status.path)));
    });

    for (final other in const [
      'https://evil.example.org/api/plugins/console-agents/v1/status',
      'http://hermes.example.org:9119/api/plugins/console-agents/v1/status',
      'https://hermes.example.org/api/config',
      'https://hermes.example.org/api/plugins/other/v1/status',
    ]) {
      test('refuses «$other» before any sign-in', () async {
        await expectLater(
          client().consoleAgentsRequest(
            'GET',
            Uri.parse(other),
            mayCarry: () async => true,
          ),
          throwsArgumentError,
        );
        expect(seen, isEmpty);
      });
    }

    test('a redirect is handed back, never followed', () async {
      answer = (_) => http.Response(
        '',
        302,
        headers: {'location': 'https://evil.example.org/steal'},
      );
      final response = await client().consoleAgentsRequest(
        'GET',
        status,
        mayCarry: () async => true,
      );
      expect(response!.statusCode, 302);
      final sent = seen.where((r) => r.url.path == status.path).single;
      expect(sent.followRedirects, isFalse);
      expect(sent.headers['Cookie'], contains(_cookie));
      expect(seen.map((r) => r.url.host).toSet(), {'hermes.example.org'});
    });

    test('bearer_required is final: no second sign-in, no resend', () async {
      answer = (_) => http.Response(
        jsonEncode({
          'error': 'bearer_required',
          'via': 'console-agents-bridge',
        }),
        401,
      );
      final response = await client().consoleAgentsRequest(
        'POST',
        status.resolve('ws-ticket'),
        mayCarry: () async => true,
      );
      expect(response!.statusCode, 401);
      // The password session is shared between clients: at most one login,
      // and the request itself exactly once.
      final logins = seen.where((r) => r.url.path == '/auth/password-login');
      expect(logins.length, lessThanOrEqualTo(1));
      expect(seen.length - logins.length, 1);
    });

    test('the probe reads Hermes’ own 401 as a refused sign-in and the '
        'plugin’s bearer_required as «no sign-in»', () async {
      final endpoint = ConsoleAgentsEndpoint.bridge(base.origin);
      for (final (body, state) in [
        ({'detail': 'Unauthorized'}, ConsoleAgentsBridgeState.signInRejected),
        (
          {'error': 'bearer_required', 'via': 'console-agents-bridge'},
          ConsoleAgentsBridgeState.noSignIn,
        ),
      ]) {
        answer = (_) => http.Response(jsonEncode(body), 401);
        final dashboard = client();
        final result = await probeConsoleAgentsBridge(
          endpoint: endpoint,
          bearer: dashboard.consoleAgentsBearer,
          dashboard: dashboard.consoleAgentsRequest,
          mayCarry: () async => true,
        );
        expect(result.state, state);
      }
    });
  });

  group('«Activate»', () {
    const source = 'https://forge.invalid/agents.git#plugin/console-agents';
    late List<http.Request> seen;
    // A response, or how Hermes answers one request.
    late Map<String, Object> answers;

    ConsoleAgentsInstaller installer(Uri base) => ConsoleAgentsInstaller(
      dashboard: (_) => _passwordDashboard(
        base,
        httpClient: MockClient((request) async {
          if (request.url.path == '/auth/password-login') {
            return http.Response(
              '{}',
              200,
              headers: {'set-cookie': '$_cookie; Path=/'},
            );
          }
          seen.add(request);
          return switch (answers[request.url.path]) {
            final http.Response Function(http.Request) answer => answer(
              request,
            ),
            final http.Response response => response,
            _ => http.Response('{}', 404),
          };
        }),
      ),
      overlayProbe: () async => false,
    );

    const hub = '/api/dashboard/plugins/hub';
    const install = '/api/dashboard/agent-plugins/install';
    const enable = '/api/dashboard/agent-plugins/console-agents/enable';
    final base = Uri.parse('https://hermes.example.org');
    final connection = _connection(base.toString());

    // Hermes 0.23.6 on an isolated Dashboard: its scan finds the plugin
    // «caution» (it starts processes and agents) before it looks at what is
    // installed, so without `force` nothing is installed, installed or not.
    http.Response hermesInstall(http.Request request) {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      if (body['force'] != true) {
        return http.Response(
          jsonEncode({
            'detail':
                'Security scan blocked plugin install: Requires '
                'confirmation\n\nScan: plugin (community)  Verdict: CAUTION '
                '(59 findings)',
          }),
          400,
        );
      }
      return http.Response(
        jsonEncode({'ok': true, 'plugin_name': 'console-agents'}),
        200,
      );
    }

    Map<String, Object?> row(String name) => {
      'name': name,
      'version': '1.2.0',
      'source': 'git',
      'runtime_status': 'inactive',
    };

    setUp(() {
      seen = [];
      answers = {
        hub: http.Response(
          jsonEncode({
            'plugins': [row('another-plugin')],
          }),
          200,
        ),
        install: hermesInstall,
        enable: http.Response(jsonEncode({'ok': true}), 200),
      };
    });

    test('a plugin that is not there is installed with the confirmation '
        'Hermes asks for, pinned and switched off, then enabled', () async {
      final result = await installer(
        base,
      ).activate(connection, ConsoleAgentsPluginSource(source, _sha));
      expect(result.ok, isTrue, reason: '${result.failure} ${result.detail}');
      expect(result.alreadyInstalled, isFalse);
      expect(seen.map((r) => '${r.method} ${r.url.path}'), [
        'GET $hub',
        'POST $install',
        'POST $enable',
      ]);
      expect(jsonDecode(seen[1].body), {
        'identifier': source,
        'ref': _sha,
        'enable': false,
        'force': true,
      });
    });

    test('«Update» forces the new commit over the installed one', () async {
      answers[hub] = http.Response(
        jsonEncode({
          'plugins': [row('console-agents')],
        }),
        200,
      );
      final result = await installer(
        base,
      ).update(connection, ConsoleAgentsPluginSource(source, _sha));
      expect(result.ok, isTrue);
      expect(jsonDecode(seen.first.body), containsPair('force', true));
      expect(seen.map((r) => r.url.path), [install, enable]);

      // A refusal is not read as «already there».
      seen.clear();
      answers[install] = http.Response(
        jsonEncode({'detail': "Plugin 'console-agents' already exists."}),
        400,
      );
      final refused = await installer(
        base,
      ).update(connection, ConsoleAgentsPluginSource(source, _sha));
      expect(refused.failure, ConsoleAgentsActivationFailure.refused);
      expect(refused.detail, contains('already exists'));
      expect(seen, hasLength(1));
    });

    test('an installed plugin is only enabled: nothing forced, nothing '
        'replaced', () async {
      answers[hub] = http.Response(
        jsonEncode({
          'plugins': [row('another-plugin'), row('console-agents')],
        }),
        200,
      );
      final result = await installer(
        base,
      ).activate(connection, ConsoleAgentsPluginSource(source, _sha));
      expect(result.ok, isTrue);
      expect(result.alreadyInstalled, isTrue);
      expect(result.restartRequired, isFalse);
      expect(seen.map((r) => '${r.method} ${r.url.path}'), [
        'GET $hub',
        'POST $enable',
      ]);
    });

    test('without the list of plugins nothing is forced: the scan block is '
        'Hermes’ refusal, and «already exists» is still only enabled', () async {
      answers[hub] = http.Response('{"detail": "Not Found"}', 500);
      final blocked = await installer(
        base,
      ).activate(connection, ConsoleAgentsPluginSource(source, _sha));
      // Said as what it is, not as Hermes' raw scan report.
      expect(blocked.failure, ConsoleAgentsActivationFailure.scanUnconfirmed);
      expect(jsonDecode(seen[1].body), containsPair('force', false));
      expect(seen.map((r) => r.url.path), isNot(contains(enable)));

      seen.clear();
      answers[install] = http.Response(
        jsonEncode({'detail': "Plugin 'console-agents' already exists."}),
        400,
      );
      final already = await installer(
        base,
      ).activate(connection, ConsoleAgentsPluginSource(source, _sha));
      expect(already.ok, isTrue);
      expect(already.alreadyInstalled, isTrue);
      expect(seen.map((r) => r.url.path), [hub, install, enable]);
    });

    test('a refused sign-in on the list of plugins installs nothing', () async {
      answers[hub] = http.Response('{}', 401);
      final result = await installer(
        base,
      ).activate(connection, ConsoleAgentsPluginSource(source, _sha));
      expect(result.failure, ConsoleAgentsActivationFailure.signIn);
      expect(seen.map((r) => r.url.path), isNot(contains(install)));
    });

    // The answers below are the ones Hermes 0.23.4 gave on an isolated
    // dashboard with no messaging gateway (2026-11-27).
    Map<String, Object?> enabled([
      Map<String, Object?> activation = const {},
    ]) => {
      'ok': true,
      'name': 'console-agents',
      'unchanged': false,
      'gateway_reloaded': false,
      'activation': {
        'name': 'console-agents',
        'key': 'console-agents',
        'activated_now': <String, Object?>{},
        'deferred': <String, Object?>{},
        'live_now': {'mcp_servers': <String>[], 'skills': <String>[]},
        ...activation,
      },
      'restart_required': true,
    };

    for (final (what, answer, restart)
        in <(String, Map<String, Object?>, bool)>[
          ('no gateway answered', enabled(), false),
          (
            'only the gateway misses a dependency',
            enabled({
              'missing_in': ['gateway'],
            }),
            false,
          ),
          (
            'the Dashboard misses a dependency',
            enabled({
              'missing_in': ['gateway', 'backend'],
            }),
            true,
          ),
          ('it did not load', enabled({'load_error': 'ImportError: x'}), true),
        ]) {
      test(
        'a restart is asked for only when the Dashboard needs one: $what',
        () async {
          answers[enable] = http.Response(jsonEncode(answer), 200);
          final result = await installer(
            base,
          ).activate(connection, ConsoleAgentsPluginSource(source, _sha));
          expect(result.ok, isTrue);
          expect(result.restartRequired, restart);
        },
      );
    }

    test('«Update» over an enabled plugin: install forced and switched off, '
        'then an enable Hermes answers «unchanged»', () async {
      answers[install] = http.Response(
        jsonEncode({
          'ok': true,
          'plugin_name': 'console-agents',
          'warnings': [
            'Custom (unreviewed) source - not from the Hermes catalog.',
          ],
          'python_dependencies': <String>[],
          'missing_env': <String>[],
          'enabled': false,
          'gateway_reloaded': false,
          'activation': null,
          'restart_required': false,
          'known_issues': <String>[],
        }),
        200,
      );
      answers[enable] = http.Response(
        jsonEncode({
          'ok': true,
          'name': 'console-agents',
          'unchanged': true,
          'restart_required': false,
        }),
        200,
      );
      final result = await installer(
        base,
      ).update(connection, ConsoleAgentsPluginSource(source, _sha));
      expect(result.ok, isTrue);
      // The installer cannot tell: `/v1/status` does (see Settings).
      expect(result.restartRequired, isFalse);
      expect(result.warnings, hasLength(1));
      expect(jsonDecode(seen.first.body), {
        'identifier': source,
        'ref': _sha,
        'enable': false,
        'force': true,
      });
      expect(seen.map((r) => r.url.path), [install, enable]);
    });

    test('another plugin is left switched off', () async {
      answers[install] = http.Response(
        jsonEncode({'ok': true, 'plugin_name': 'something-else'}),
        200,
      );
      final result = await installer(
        base,
      ).activate(connection, ConsoleAgentsPluginSource(source, _sha));
      expect(result.failure, ConsoleAgentsActivationFailure.wrongPlugin);
      expect(seen.map((r) => r.url.path), [hub, install]);
    });

    test(
      'a refusal carries Hermes’ reason; no sign-in, no plugin API',
      () async {
        for (final (response, failure) in [
          (
            http.Response(jsonEncode({'detail': 'git failed'}), 400),
            ConsoleAgentsActivationFailure.refused,
          ),
          (
            http.Response(
              jsonEncode({'ok': false, 'error': 'git failed'}),
              200,
            ),
            ConsoleAgentsActivationFailure.refused,
          ),
          (http.Response('{}', 403), ConsoleAgentsActivationFailure.signIn),
          (
            http.Response('{}', 404),
            ConsoleAgentsActivationFailure.unsupported,
          ),
        ]) {
          seen = [];
          answers[install] = response;
          final result = await installer(
            base,
          ).activate(connection, ConsoleAgentsPluginSource(source, _sha));
          expect(result.failure, failure, reason: '${response.statusCode}');
          expect(seen.map((r) => r.url.path), isNot(contains(enable)));
          if (failure == ConsoleAgentsActivationFailure.refused) {
            expect(result.detail, 'git failed');
          }
        }
      },
    );

    test('nothing is sent over a path the sign-in may not travel, for a '
        'read-only connection or an unpinned source', () async {
      final lan = Uri.parse('http://192.168.1.20:9119');
      var result = await installer(lan).activate(
        _connection(lan.toString()),
        ConsoleAgentsPluginSource(source, _sha),
      );
      expect(result.failure, ConsoleAgentsActivationFailure.insecurePath);
      result = await installer(base).activate(
        _connection(base.toString(), readOnly: true),
        ConsoleAgentsPluginSource(source, _sha),
      );
      expect(result.failure, ConsoleAgentsActivationFailure.readOnly);
      for (final bad in [
        ConsoleAgentsPluginSource('', _sha),
        ConsoleAgentsPluginSource(source, 'main'),
        ConsoleAgentsPluginSource(source, _sha.substring(0, 12)),
        ConsoleAgentsPluginSource('two words', _sha),
      ]) {
        expect(bad.valid, isFalse);
        expect((await installer(base).activate(connection, bad)).ok, isFalse);
      }
      expect(seen, isEmpty);
    });

    test('without build values the source starts empty; what is typed is '
        'kept per connection', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = ConsoleAgentsPluginSourceStore(prefs, 'p1');
      expect(store.read().identifier, isEmpty);
      expect(store.read().ref, isEmpty);
      await store.write(ConsoleAgentsPluginSource(source, _sha));
      expect(store.read().identifier, source);
      expect(
        ConsoleAgentsPluginSourceStore(prefs, 'p2').read().identifier,
        isEmpty,
      );
    });

    // 1.5.0: «Update» opened with both fields empty on a build that has
    // them. A field stored empty must not hide the build's value.
    test('with build values, an empty or blank stored field is the build\'s; '
        'an empty field is never stored', () async {
      final built = ConsoleAgentsPluginSource(source, _sha);
      SharedPreferences.setMockInitialValues({
        '${ConsoleAgentsPluginSourceStore.keyPrefix}source_p1': '',
        '${ConsoleAgentsPluginSourceStore.keyPrefix}ref_p1': '  ',
      });
      final prefs = await SharedPreferences.getInstance();
      final store = ConsoleAgentsPluginSourceStore(
        prefs,
        'p1',
        givenBuild: built,
      );
      expect(store.read().identifier, source);
      expect(store.read().ref, _sha);
      expect(store.read().valid, isTrue);

      await store.write(ConsoleAgentsPluginSource('', ''));
      expect(
        prefs.getKeys().where(
          (k) => k.startsWith(ConsoleAgentsPluginSourceStore.keyPrefix),
        ),
        isEmpty,
      );
      expect(store.read().identifier, source);
      // One's own, kept; the build's again, nothing stored.
      const other = 'fedcba9876543210fedcba9876543210fedcba98';
      await store.write(ConsoleAgentsPluginSource(source, other));
      expect(store.read().ref, other);
      await store.write(built);
      expect(store.read().ref, _sha);
      expect(
        prefs.getKeys().where(
          (k) => k.startsWith(ConsoleAgentsPluginSourceStore.keyPrefix),
        ),
        isEmpty,
      );
    });
  });

  // Hermes 0.23.x says no installed commit anywhere the app can read (the
  // plugin list and `/v1/status` carry the plugin's `version`), so the
  // build's plugin version stands for its commit, and a commit installed
  // from this phone is remembered.
  group('one button: what the installed plugin offers', () {
    const repo = 'https://forge.invalid/agents.git';
    const other = 'fedcba9876543210fedcba9876543210fedcba98';
    final build = ConsoleAgentsPluginSource(repo, _sha);

    ConsoleAgentsPluginOffer offer({
      String? server = '1.2.0',
      bool statesMode = true,
      ConsoleAgentsPluginSource? wanted,
      String buildVersion = '1.2.0',
      String? installedFromHere,
    }) => consoleAgentsPluginOffer(
      serverVersion: server,
      statesMode: statesMode,
      wanted: wanted ?? build,
      build: build,
      buildVersion: buildVersion,
      installedFromHere: installedFromHere,
    );

    test('the build’s version against the server’s', () {
      expect(offer(), ConsoleAgentsPluginOffer.current);
      expect(offer(server: '1.1.9'), ConsoleAgentsPluginOffer.update);
      expect(offer(server: '1.10.0'), ConsoleAgentsPluginOffer.current);
      expect(offer(buildVersion: '1.10.0'), ConsoleAgentsPluginOffer.update);
      // Newer on the server than in the app: nothing to offer.
      expect(offer(server: '2.0.0'), ConsoleAgentsPluginOffer.current);
    });

    test(
      'what cannot be compared offers nothing and is not called current',
      () {
        expect(offer(buildVersion: ''), ConsoleAgentsPluginOffer.unknown);
        expect(offer(server: null), ConsoleAgentsPluginOffer.unknown);
        expect(offer(server: 'dev'), ConsoleAgentsPluginOffer.unknown);
      },
    );

    test('a plugin from before the personal mode is always updated', () {
      expect(offer(statesMode: false), ConsoleAgentsPluginOffer.update);
      expect(
        offer(statesMode: false, wanted: ConsoleAgentsPluginSource('', '')),
        ConsoleAgentsPluginOffer.update,
      );
    });

    test('another commit written in Advanced is offered until it is the one '
        'installed from here', () {
      final typed = ConsoleAgentsPluginSource(repo, other);
      expect(offer(wanted: typed), ConsoleAgentsPluginOffer.update);
      expect(
        offer(wanted: typed, installedFromHere: other),
        ConsoleAgentsPluginOffer.current,
      );
      // An unpinned one is not offered.
      expect(
        offer(wanted: ConsoleAgentsPluginSource(repo, 'main')),
        ConsoleAgentsPluginOffer.unknown,
      );
      // The build's commit, installed from here: current whatever versions.
      expect(
        offer(server: '1.0.0', installedFromHere: _sha),
        ConsoleAgentsPluginOffer.current,
      );
    });

    test('the commit installed from here is kept per connection', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = ConsoleAgentsPluginSourceStore(prefs, 'p1');
      expect(store.installedRef(), isNull);
      await store.writeInstalledRef(_sha);
      expect(store.installedRef(), _sha);
      expect(
        ConsoleAgentsPluginSourceStore(prefs, 'p2').installedRef(),
        isNull,
      );
      expect(
        prefs.getKeys().every(
          (k) => k.startsWith(ConsoleAgentsPluginSourceStore.keyPrefix),
        ),
        isTrue,
      );
    });
  });
}
