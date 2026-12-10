// Detection and use of the Hermes Dashboard bridge to Console Agents
// (plugin `console-agents`, console-agents `docs/PLUGIN.md` §2): the
// endpoint, the status probe (strict classification, the transport gate
// before every Bearer, no redirects), the Bearer only towards the
// Dashboard's own origin, and a client that connects through a fake bridge
// on a real loopback socket with the ticket in the upgrade header.
//
// The answers of the plugin and of Hermes used here (status codes, bodies,
// `via`) were recorded from the plugin on an isolated Hermes 0.23.4, gated
// and loopback, on 2026-11-26.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_sessions_controller.dart';
import 'package:hermes_android/core/console_agents/console_agents_auth.dart';
import 'package:hermes_android/core/console_agents/console_agents_bridge.dart';
import 'package:hermes_android/core/console_agents/console_agents_bridge_contract.dart';
import 'package:hermes_android/core/console_agents/console_agents_endpoint.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_hub.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/services/connection_manager.dart'
    show DashboardClient;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/fake_console_agents_server.dart';

const _token = 'tok_BRIDGE_SENTINEL_5b8e1d2c3a4f';
const _fresh = 'tok_BRIDGE_FRESH_SENTINEL_9c7d6e';

/// Recorded: Hermes 0.23.4, plugin installed and not enabled (gated and
/// loopback answer the same).
final _hermesNoPlugin = jsonEncode({'detail': 'Plugin not found'});

/// Recorded: the plugin, service ready.
final _ready = jsonEncode({
  'plugin': 'console-agents',
  'plugin_version': '1.0.0',
  'bridge': 1,
  'protocol': 1,
  'service': 'ready',
  'websocket': true,
  'ready': true,
  'detail': 'the service answers through this dashboard',
  'via': 'console-agents-bridge',
});

/// Recorded: the plugin, service not running.
final _notRunning = jsonEncode({
  'plugin': 'console-agents',
  'plugin_version': '1.0.0',
  'bridge': 1,
  'protocol': 1,
  'service': 'not_running',
  'websocket': true,
  'ready': false,
  'detail':
      'the Console Agents service is installed but not running '
      '(systemctl status console-agents)',
  'via': 'console-agents-bridge',
});

String _with(String json, Map<String, Object?> changes) =>
    jsonEncode({...jsonDecode(json) as Map<String, dynamic>, ...changes});

void main() {
  group('the bridge endpoint', () {
    test('lives on the Dashboard origin; the ticket goes in a header', () {
      final e = ConsoleAgentsEndpoint.bridge('https://hermes.example.org:8443');
      expect(e.bridge, isTrue);
      expect(e.origin, 'https://hermes.example.org:8443');
      expect(
        e.status.toString(),
        'https://hermes.example.org:8443/api/plugins/console-agents/v1/status',
      );
      expect(
        e.ticket.toString(),
        'https://hermes.example.org:8443/api/plugins/console-agents/v1/ws-ticket',
      );
      final ws = e.webSocket('T' * 43);
      expect(
        ws.toString(),
        'wss://hermes.example.org:8443/api/plugins/console-agents/v1/ws',
      );
      expect(ws.hasQuery, isFalse);
      expect(e.upgradeHeaders('T' * 43), {
        ConsoleAgentsBridgeContract.ticketHeader: 'T' * 43,
      });
      expect(() => e.health, throwsStateError);

      final tunnel = ConsoleAgentsEndpoint.bridge('http://127.0.0.1:43127');
      expect(
        tunnel.webSocket('x').toString(),
        'ws://127.0.0.1:43127/api/plugins/console-agents/v1/ws',
      );
    });

    test(
      'the service listener keeps the ticket in the query and no header',
      () {
        final e = ConsoleAgentsEndpoint.parse('http://127.0.0.1:9131');
        expect(e.bridge, isFalse);
        expect(e.webSocket('abc').queryParameters, {'ticket': 'abc'});
        expect(e.upgradeHeaders('abc'), isEmpty);
        expect(() => e.status, throwsStateError);
      },
    );

    for (final bad in const [
      'https://hermes.example.org/prefix',
      'https://hermes.example.org/?a=1',
      'https://user@hermes.example.org',
      'ftp://hermes.example.org',
      'http://hermes.example.org:9119',
      '',
    ]) {
      test('refuses «$bad»', () {
        expect(
          () => ConsoleAgentsEndpoint.bridge(bad),
          throwsA(
            isA<ConsoleAgentsException>().having(
              (x) => x.kind,
              'kind',
              ConsoleAgentsFailureKind.badEndpoint,
            ),
          ),
        );
      });
    }
  });

  // The bridge must be exactly where the Dashboard client sends the Bearer:
  // same expression, no path, no emulator rewrite.
  group('the Bearer goes only to the Dashboard origin', () {
    final connections = <String, SavedConnection>{
      'https with a custom port': SavedConnection(
        id: 'a',
        label: 'a',
        host: 'hermes.example.org',
        port: 8642,
        apiKey: '',
        dashboardUrl: 'https://hermes.example.org:8443/ignored/path',
      ),
      'SSH tunnel': SavedConnection(
        id: 'b',
        label: 'b',
        host: '127.0.0.1',
        port: 8642,
        apiKey: '',
        dashboardUrl: 'http://127.0.0.1:43127',
      ),
      'Tailscale http Dashboard': SavedConnection(
        id: 'c',
        label: 'c',
        host: '100.93.10.20',
        port: 8642,
        apiKey: '',
        dashboardUrl: 'http://100.93.10.20:9119',
      ),
      'no Dashboard URL': SavedConnection(
        id: 'd',
        label: 'd',
        host: '100.93.10.20',
        port: 8642,
        apiKey: '',
      ),
    };
    connections.forEach((name, connection) {
      test(name, () {
        final dashboard = DashboardClient.lazy(connection);
        addTearDown(dashboard.close);
        expect(
          ConsoleAgentsHub.dashboardOriginOf(connection),
          dashboard.baseUrl,
        );
        expect(
          ConsoleAgentsEndpoint.bridge(
            ConsoleAgentsHub.dashboardOriginOf(connection),
          ).origin,
          Uri.parse(dashboard.baseUrl).origin,
        );
      });
    });
  });

  group('the status probe', () {
    late List<http.Request> gets;
    late List<bool> asked;
    late bool path;

    setUp(() {
      gets = [];
      asked = [];
      path = true;
    });

    final bridge = ConsoleAgentsEndpoint.bridge('https://hermes.example.org');

    Future<ConsoleAgentsBridgeStatus> probe(
      List<http.Response> answers, {
      String? Function(bool forced)? bearer,
      Future<bool> Function()? mayCarry,
    }) {
      final queue = [...answers];
      return probeConsoleAgentsBridge(
        endpoint: bridge,
        bearer: ({bool forceRefresh = false}) async {
          asked.add(forceRefresh);
          return bearer == null
              ? (forceRefresh ? _fresh : _token)
              : bearer(forceRefresh);
        },
        mayCarry: mayCarry ?? () async => path,
        httpClient: MockClient((request) async {
          gets.add(request);
          return queue.removeAt(0);
        }),
      );
    }

    test('Hermes 404 without the marker: absent', () async {
      for (final body in [
        _hermesNoPlugin,
        jsonEncode({'detail': 'Not Found'}),
      ]) {
        final s = await probe([http.Response(body, 404)]);
        expect(s.state, ConsoleAgentsBridgeState.absent);
      }
      expect(gets, hasLength(2));
      expect(gets.first.method, 'GET');
      expect(
        gets.first.url.toString(),
        'https://hermes.example.org/api/plugins/console-agents/v1/status',
      );
      expect(gets.first.headers['Authorization'], 'Bearer $_token');
      expect(gets.first.followRedirects, isFalse);
    });

    test('ready, not running, isolated, unknown state', () async {
      expect(
        (await probe([http.Response(_ready, 200)])).state,
        ConsoleAgentsBridgeState.ready,
      );
      final down = await probe([http.Response(_notRunning, 200)]);
      expect(down.state, ConsoleAgentsBridgeState.noService);
      expect(down.service, ConsoleAgentsBridgeService.notRunning);
      final isolated = await probe([
        http.Response(_with(_ready, {'websocket': false, 'ready': false}), 200),
      ]);
      expect(isolated.state, ConsoleAgentsBridgeState.noService);
      expect(isolated.service, ConsoleAgentsBridgeService.ready);
      expect(isolated.websocket, isFalse);
      // `ready:true` with `websocket:false` is still not usable.
      final contradictory = await probe([
        http.Response(_with(_ready, {'websocket': false}), 200),
      ]);
      expect(contradictory.state, ConsoleAgentsBridgeState.noService);
      final odd = await probe([
        http.Response(_with(_notRunning, {'service': 'something_new'}), 200),
      ]);
      expect(odd.state, ConsoleAgentsBridgeState.noService);
      expect(odd.service, ConsoleAgentsBridgeService.unknown);
    });

    test('another bridge contract or protocol: unsupported', () async {
      for (final body in [
        _with(_ready, {'bridge': 2}),
        _with(_ready, {'protocol': 2}),
      ]) {
        expect(
          (await probe([http.Response(body, 200)])).state,
          ConsoleAgentsBridgeState.unsupported,
        );
      }
    });

    test(
      'anything that is not the plugin speaking: unknown, never absent',
      () async {
        for (final answer in [
          http.Response(_with(_ready, {'via': null}), 200),
          http.Response('<html>Dashboard</html>', 200),
          http.Response(
            jsonEncode({'detail': 'x', 'via': 'console-agents-bridge'}),
            404,
          ),
          http.Response('', 500),
          http.Response('', 502),
          http.Response(
            '',
            302,
            headers: {'location': 'https://elsewhere.example.org/v1/status'},
          ),
        ]) {
          expect(
            (await probe([answer])).state,
            ConsoleAgentsBridgeState.unknown,
            reason: '${answer.statusCode} ${answer.body}',
          );
        }
        expect(gets.map((r) => r.url.host).toSet(), {
          'hermes.example.org',
        }, reason: 'a redirect is never followed');
      },
    );

    test(
      'a 401 refreshes the Bearer once; a second one is a refusal',
      () async {
        final ok = await probe([
          http.Response(jsonEncode({'detail': 'Unauthorized'}), 401),
          http.Response(_ready, 200),
        ]);
        expect(ok.state, ConsoleAgentsBridgeState.ready);
        expect(asked, [false, true]);
        expect(gets.map((r) => r.headers['Authorization']), [
          'Bearer $_token',
          'Bearer $_fresh',
        ]);

        gets.clear();
        asked.clear();
        final refused = await probe([
          http.Response(jsonEncode({'error': 'session_expired'}), 401),
          http.Response(jsonEncode({'error': 'session_expired'}), 401),
        ]);
        expect(refused.state, ConsoleAgentsBridgeState.signInRejected);
        expect(gets, hasLength(2));
      },
    );

    test('no Bearer for this connection: nothing is sent', () async {
      final s = await probe([], bearer: (_) => null);
      expect(s.state, ConsoleAgentsBridgeState.noSignIn);
      expect(gets, isEmpty);
    });

    test(
      'the path is checked before the Bearer and before every GET',
      () async {
        path = false;
        expect((await probe([])).state, ConsoleAgentsBridgeState.insecurePath);
        expect(asked, isEmpty, reason: 'the Bearer is not even asked for');
        expect(gets, isEmpty);

        // The tunnel drops while the Bearer is fetched.
        var checks = 0;
        expect(
          (await probe([], mayCarry: () async => ++checks <= 1)).state,
          ConsoleAgentsBridgeState.insecurePath,
        );
        expect(asked, [false]);
        expect(gets, isEmpty);

        // The tunnel drops while the renewal is fetched.
        asked.clear();
        checks = 0;
        expect(
          (await probe([
            http.Response(jsonEncode({'detail': 'Unauthorized'}), 401),
          ], mayCarry: () async => ++checks <= 3)).state,
          ConsoleAgentsBridgeState.insecurePath,
        );
        expect(asked, [false, true]);
        expect(gets, hasLength(1), reason: 'the renewed Bearer stayed home');
      },
    );

    test('a transport error is unknown and holds no secret', () async {
      final s = await probeConsoleAgentsBridge(
        endpoint: bridge,
        bearer: ({bool forceRefresh = false}) async => _token,
        mayCarry: () async => true,
        httpClient: MockClient(
          (request) async => throw http.ClientException(
            'failed ${request.headers['Authorization']}',
          ),
        ),
      );
      expect(s.state, ConsoleAgentsBridgeState.unknown);
      expect(s.toString(), isNot(contains(_token)));
    });
  });

  test('on the bridge a ticket is only believed from the plugin', () async {
    for (final (body, ok) in [
      (
        jsonEncode({
          'ticket': 'T' * 43,
          'ttl_seconds': 30,
          'via': 'console-agents-bridge',
        }),
        true,
      ),
      (jsonEncode({'ticket': 'T' * 43, 'ttl_seconds': 30}), false),
    ]) {
      final issuer = ConsoleAgentsTicketIssuer(
        endpoint: ConsoleAgentsEndpoint.bridge('https://hermes.example.org'),
        bearer: ({bool forceRefresh = false}) async => _token,
        httpClient: MockClient((_) async => http.Response(body, 200)),
      );
      addTearDown(issuer.close);
      if (ok) {
        expect(await issuer.issue(), 'T' * 43);
      } else {
        await expectLater(
          issuer.issue(),
          throwsA(
            isA<ConsoleAgentsException>().having(
              (e) => e.kind,
              'kind',
              ConsoleAgentsFailureKind.unreachable,
            ),
          ),
        );
      }
    }
  });

  test('a ticket POST never follows a redirect', () async {
    final seen = <Uri>[];
    final issuer = ConsoleAgentsTicketIssuer(
      endpoint: ConsoleAgentsEndpoint.bridge('https://hermes.example.org'),
      bearer: ({bool forceRefresh = false}) async => _token,
      httpClient: MockClient((request) async {
        seen.add(request.url);
        expect(request.followRedirects, isFalse);
        return http.Response(
          '',
          307,
          headers: {'location': 'https://elsewhere.example.org/v1/ws-ticket'},
        );
      }),
    );
    addTearDown(issuer.close);
    await expectLater(issuer.issue(), throwsA(isA<ConsoleAgentsException>()));
    expect(seen.map((u) => u.host), ['hermes.example.org']);
  });

  group('against a fake bridge on a real loopback socket', () {
    late FakeConsoleAgentsServer dashboard;
    late FakeConsoleAgentsServer elsewhere;
    late List<Uri> healthProbes;
    late ConsoleAgentsHub hub;

    setUp(() async {
      dashboard = await FakeConsoleAgentsServer.start(bridge: true);
      dashboard.validTokens.add(_token);
      elsewhere = await FakeConsoleAgentsServer.start();
      healthProbes = [];
      hub = ConsoleAgentsHub(
        healthProbe: (uri) async {
          healthProbes.add(uri);
          return true;
        },
        bearerSource: (_) => (
          bearer: ({bool forceRefresh = false}) async => _token,
          close: () {},
        ),
        overlayProbe: () async => true,
      );
    });

    tearDown(() async {
      await dashboard.close();
      await elsewhere.close();
    });

    // The Dashboard as an SSH tunnel would store it: loopback, its own port.
    SavedConnection conn({bool readOnly = false}) => SavedConnection(
      id: 'bridge',
      label: 'bridge',
      host: '127.0.0.1',
      port: 8642,
      apiKey: '',
      dashboardUrl: dashboard.baseUrl,
      readOnly: readOnly,
    );

    test('ready: the client goes through the bridge, ticket in the header, '
        'never port 9131', () async {
      final lease = hub.acquire(conn());
      addTearDown(lease.release);
      final detection = await lease.detect();
      expect(detection.availability, ConsoleAgentsAvailability.available);
      expect(detection.route, ConsoleAgentsRoute.bridge);

      final sessions = AgentSessionsController(lease.client);
      addTearDown(sessions.dispose);
      await sessions.refresh();
      expect(sessions.error, isNull);
      expect(lease.client.status.value.ready, isTrue);

      const prefix = '/api/plugins/console-agents';
      expect(dashboard.statusGets, 1);
      expect(dashboard.ticketPosts, 1);
      expect(dashboard.upgrades, 1);
      for (final r in dashboard.requests) {
        expect(r.path, startsWith('$prefix/v1/'), reason: r.path);
        expect(r.query, isNot(contains('ticket')), reason: r.path);
      }
      final upgrade = dashboard.requests.singleWhere(
        (r) => r.path == '$prefix/v1/ws',
      );
      expect(upgrade.query, isEmpty);
      expect(
        upgrade.auth,
        isNull,
        reason: 'the Bearer never rides the upgrade',
      );
      expect(
        dashboard.upgradeRequestHeaders.single['x-console-agents-ticket'],
        dashboard.issuedTickets.single,
      );
      expect(
        dashboard.upgradeRequestHeaders.single.containsKey('origin'),
        isFalse,
      );
      expect(
        dashboard.requests
            .where((r) => r.auth != null)
            .map((r) => r.auth)
            .toSet(),
        {'Bearer $_token'},
      );
      expect(healthProbes, isEmpty, reason: 'no /v1/health, no 9131');
      expect(elsewhere.requests, isEmpty);
    });

    test('read-only through the bridge: reads go, a write never reaches the '
        'wire', () async {
      final lease = hub.acquire(conn(readOnly: true));
      addTearDown(lease.release);
      expect((await lease.detect()).route, ConsoleAgentsRoute.bridge);
      final sessions = AgentSessionsController(lease.client);
      addTearDown(sessions.dispose);
      await sessions.refresh();
      expect(sessions.error, isNull);
      await expectLater(
        lease.client.createSession(agent: 'opencode', cwd: '/srv/projects'),
        throwsA(isA<ConsoleAgentsReadOnly>()),
      );
      expect(dashboard.framesOf('session.create'), isEmpty);
    });

    test('no plugin: pluginMissing, nothing past Hermes', () async {
      dashboard.pluginPresent = false;
      final lease = hub.acquire(conn());
      addTearDown(lease.release);
      final detection = await lease.detect();
      expect(detection.availability, ConsoleAgentsAvailability.pluginMissing);
      expect(detection.bridge?.state, ConsoleAgentsBridgeState.absent);
      expect(dashboard.requests, hasLength(1));
      expect(dashboard.ticketPosts, 0);
      expect(dashboard.upgrades, 0);
      expect(healthProbes, isEmpty, reason: 'loopback derives no 9131');

      // Remembered: asking again sends nothing until «Check again».
      await lease.detect();
      expect(dashboard.requests, hasLength(1));
      dashboard.pluginPresent = true;
      expect(
        (await lease.detect(force: true)).availability,
        ConsoleAgentsAvailability.available,
      );
      expect(dashboard.requests, hasLength(2));
    });

    test('plugin without its service: serviceUnavailable; the client asks '
        'for no ticket', () async {
      dashboard.bridgeService = 'not_running';
      final lease = hub.acquire(conn());
      addTearDown(lease.release);
      final detection = await lease.detect();
      expect(
        detection.availability,
        ConsoleAgentsAvailability.serviceUnavailable,
      );
      expect(detection.bridge?.service, ConsoleAgentsBridgeService.notRunning);
      lease.client.start();
      await pumpEventQueue();
      expect(dashboard.ticketPosts, 0);
      expect(
        lease.client.status.value.failure,
        ConsoleAgentsFailureKind.serviceUnavailable,
      );
      expect(healthProbes, isEmpty);
    });

    test('a redirect is not followed: the other origin gets nothing', () async {
      dashboard.statusRedirect =
          '${elsewhere.baseUrl}/api/plugins/console-agents/v1/status';
      final lease = hub.acquire(conn());
      addTearDown(lease.release);
      final detection = await lease.detect();
      expect(detection.availability, ConsoleAgentsAvailability.absent);
      expect(detection.bridge?.state, ConsoleAgentsBridgeState.unknown);
      expect(elsewhere.requests, isEmpty);
    });

    test('a ticket refused for the service maps to a transient '
        'serviceUnavailable', () async {
      dashboard.bridgeService = 'untrusted';
      final issuer = ConsoleAgentsTicketIssuer(
        endpoint: ConsoleAgentsEndpoint.bridge(dashboard.baseUrl),
        bearer: ({bool forceRefresh = false}) async => _token,
      );
      addTearDown(issuer.close);
      ConsoleAgentsException? error;
      try {
        await issuer.issue();
      } on ConsoleAgentsException catch (e) {
        error = e;
      }
      expect(error?.kind, ConsoleAgentsFailureKind.serviceUnavailable);
      expect(error!.transient, isTrue);
      expect(error.toString(), isNot(contains(_token)));
    });
  });
}
