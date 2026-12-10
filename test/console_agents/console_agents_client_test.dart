// Console Agents client against a fake service on a real loopback socket
// (plan §3.2 lane A tests): ticket, refresh-once, 4401, backoff, rate
// limits, protocol version, no Origin, text limit, and the sentinel that a
// known token and every minted ticket stay out of logs, errors and state.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agents_bearer.dart';
import 'package:hermes_android/core/console_agents/console_agents_client.dart';
import 'package:hermes_android/core/console_agents/console_agents_endpoint.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_models.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart'
    show GatewayReconnectBackoff;

import 'support/fake_console_agents_server.dart';
import 'support/wait.dart';

const _token = 'tok_SENTINEL_9f3c2a7b1e5d4c6a8b0f';
const _fresh = 'tok_FRESH_SENTINEL_77aa11bb22cc33dd';

class BearerLog {
  BearerLog(this.first, [this.refreshed]);
  String? first;
  String? refreshed;
  int calls = 0;
  int forced = 0;

  Future<String?> call({bool forceRefresh = false}) async {
    calls++;
    if (forceRefresh) {
      forced++;
      return refreshed;
    }
    return first;
  }
}

ConsoleAgentsClient newClient(
  FakeConsoleAgentsServer server,
  AgentsBearerProvider bearer,
) => ConsoleAgentsClient(
  endpoint: ConsoleAgentsEndpoint.parse(server.baseUrl),
  bearer: bearer,
  backoff: GatewayReconnectBackoff(
    base: const Duration(milliseconds: 5),
    random: () => 1,
  ),
  rateLimitDelays: const [
    Duration(milliseconds: 10),
    Duration(milliseconds: 10),
  ],
  requestTimeout: const Duration(seconds: 5),
  readyTimeout: const Duration(seconds: 5),
);

void main() {
  group('endpoint', () {
    test('keeps http on private hosts and maps to ws with the ticket', () {
      final e = ConsoleAgentsEndpoint.parse('http://100.64.1.2:9131/');
      expect(e.ticket.toString(), 'http://100.64.1.2:9131/v1/ws-ticket');
      expect(
        e.webSocket('T').toString(),
        'ws://100.64.1.2:9131/v1/ws?ticket=T',
      );
      expect(e.secure, isFalse);
    });

    test('https keeps a path prefix and uses wss', () {
      final e = ConsoleAgentsEndpoint.parse('https://agents.example.org/ca');
      expect(e.ticket.toString(), 'https://agents.example.org/ca/v1/ws-ticket');
      expect(
        e.webSocket('T').toString(),
        'wss://agents.example.org/ca/v1/ws?ticket=T',
      );
    });

    test('refuses cleartext to a public address, odd schemes and queries', () {
      for (final bad in [
        'http://203.0.113.9:9131',
        'ws://agents.example.org',
        'ftp://10.0.0.2',
        'http://10.0.0.2:9131/?x=1',
        'http://user:pw@10.0.0.2:9131',
        '',
        null,
      ]) {
        expect(
          () => ConsoleAgentsEndpoint.parse(bad),
          throwsA(
            isA<ConsoleAgentsException>().having(
              (e) => e.kind,
              'kind',
              ConsoleAgentsFailureKind.badEndpoint,
            ),
          ),
          reason: '$bad',
        );
      }
    });

    test('schemeless LAN host reads as http; ws:// reads as http', () {
      expect(
        ConsoleAgentsEndpoint.parse('192.168.1.5:9131').display,
        'http://192.168.1.5:9131',
      );
      expect(
        ConsoleAgentsEndpoint.parse('ws://127.0.0.1:9131').display,
        'http://127.0.0.1:9131',
      );
    });

    test('a connection without explicit URL derives port 9131', () {
      final connection = SavedConnection(
        id: 'c1',
        label: 'Casa',
        host: '100.80.1.2',
        port: 8642,
        apiKey: '',
      );
      final e = ConsoleAgentsEndpoint.forConnection(connection);
      expect(e.ticket.port, 9131);
      expect(e.ticket.host, isNotEmpty);
    });
  });

  group('client', () {
    late FakeConsoleAgentsServer server;
    final clients = <ConsoleAgentsClient>[];

    setUp(() async {
      server = await FakeConsoleAgentsServer.start();
      server.validTokens.add(_token);
    });

    tearDown(() async {
      for (final c in clients) {
        await c.dispose();
      }
      clients.clear();
      await server.close();
    });

    ConsoleAgentsClient make(AgentsBearerProvider bearer) {
      final c = newClient(server, bearer);
      clients.add(c);
      return c;
    }

    test('connects with a one-use ticket, no Origin, and reads hello', () async {
      final bearer = BearerLog(_token);
      final c = make(bearer.call);
      final agents = await c.listAgents();
      expect(agents.map((a) => a.id), ['opencode', 'gemini', 'qwen']);
      expect(agents[1].asksChecked, isFalse);
      expect(agents[2].installed, isFalse);
      expect(c.status.value.ready, isTrue);
      expect(c.hello?.maxTextBytes, 256 * 1024);
      expect(server.ticketPosts, 1);
      expect(server.issuedTickets, hasLength(1));
      expect(bearer.forced, 0);
      expect(server.ticketRequestHeaders.single.containsKey('origin'), isFalse);
      expect(
        server.ticketRequestHeaders.single['authorization'],
        'Bearer $_token',
      );
      expect(server.upgradeRequestHeaders.single.containsKey('origin'), isFalse);
      expect(
        server.upgradeRequestHeaders.single.containsKey('authorization'),
        isFalse,
        reason: 'the Bearer goes to the ticket POST only',
      );
    });

    test('401 → one refresh and one retry, then connected', () async {
      final bearer = BearerLog('stale', _fresh);
      server.validTokens
        ..clear()
        ..add(_fresh);
      final c = make(bearer.call);
      await c.listRoots();
      expect(server.ticketPosts, 2);
      expect(bearer.forced, 1);
      expect(server.bearersSeen, ['stale', _fresh]);
    });

    test('401 twice is terminal: no loop', () async {
      final bearer = BearerLog('stale', 'still-stale');
      server.validTokens.clear();
      final c = make(bearer.call);
      c.start();
      await waitFor(
        () => c.status.value.state == ConsoleAgentsConnectionState.failed,
      );
      expect(c.status.value.failure, ConsoleAgentsFailureKind.authRejected);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(server.ticketPosts, 2);
      expect(bearer.forced, 1);
      await expectLater(
        c.listAgents(),
        throwsA(isA<ConsoleAgentsException>()),
      );
      expect(server.ticketPosts, 2);
    });

    test('no Bearer for this auth mode → authUnsupported, nothing sent', () async {
      final c = make(({bool forceRefresh = false}) async => null);
      c.start();
      await waitFor(
        () => c.status.value.state == ConsoleAgentsConnectionState.failed,
      );
      expect(c.status.value.failure, ConsoleAgentsFailureKind.authUnsupported);
      expect(server.ticketPosts, 0);
    });

    test('ticket 429 and 503 back off and retry', () async {
      server.ticketScript
        ..add((429, 'rate_limited'))
        ..add((503, 'identity_unavailable'));
      final seen = <ConsoleAgentsFailureKind?>[];
      final c = make(BearerLog(_token).call);
      c.status.addListener(() => seen.add(c.status.value.failure));
      await c.listRoots();
      expect(server.ticketPosts, 3);
      expect(seen, contains(ConsoleAgentsFailureKind.rateLimited));
      expect(seen, contains(ConsoleAgentsFailureKind.identityUnavailable));
    });

    test('upgrade 429 backs off; upgrade 403 is terminal', () async {
      server.upgradeScript.add((429, 'too_many_connections'));
      final seen = <ConsoleAgentsFailureKind?>[];
      final c = make(BearerLog(_token).call);
      c.status.addListener(() => seen.add(c.status.value.failure));
      await c.listRoots();
      expect(seen, contains(ConsoleAgentsFailureKind.tooManyConnections));

      server.upgradeScript.add((403, 'origin'));
      await server.closeSocket(server.lastSocket, 1011);
      await waitFor(
        () => c.status.value.state == ConsoleAgentsConnectionState.failed,
      );
      expect(c.status.value.failure, ConsoleAgentsFailureKind.originRefused);
    });

    test('a spent ticket is not reused: 4401 → new ticket, no refresh', () async {
      final bearer = BearerLog(_token);
      final c = make(bearer.call);
      await c.listRoots();
      final firstGeneration = c.status.value.generation;
      await server.closeSocket(server.lastSocket, consoleAgentsCloseExpired);
      await waitFor(() => c.status.value.generation > firstGeneration);
      expect(server.issuedTickets, hasLength(2));
      expect(server.issuedTickets.toSet(), hasLength(2));
      expect(bearer.forced, 0, reason: '4401 alone refreshes nothing');
      expect(server.upgrades, 2);
      await c.listRoots();
    });

    test('4401 with an expired token: the ticket 401 refreshes once', () async {
      final bearer = BearerLog(_token, _fresh);
      server.validTokens.add(_fresh);
      final c = make(bearer.call);
      await c.listRoots();
      server.validTokens.remove(_token);
      await server.closeSocket(server.lastSocket, consoleAgentsCloseExpired);
      await waitFor(() => c.status.value.generation == 2);
      expect(bearer.forced, 1);
      expect(server.bearersSeen.last, _fresh);
    });

    test('another protocol → unsupportedVersion, terminal', () async {
      server.protocol = 2;
      final c = make(BearerLog(_token).call);
      c.start();
      await waitFor(
        () => c.status.value.state == ConsoleAgentsConnectionState.failed,
      );
      expect(c.status.value.failure, ConsoleAgentsFailureKind.unsupportedVersion);
      expect(server.framesOf('hello'), isEmpty);
    });

    test('rate_limited answers are re-sent; then the error surfaces', () async {
      final c = make(BearerLog(_token).call);
      server.rateLimitNext['roots.list'] = 2;
      expect(await c.listRoots(), ['/srv/projects']);
      expect(server.framesOf('roots.list'), hasLength(3));

      server.rateLimitNext['dirs.list'] = 5;
      await expectLater(
        c.listDirs('/srv/projects'),
        throwsA(
          isA<ConsoleAgentsRpcException>().having(
            (e) => e.reason,
            'reason',
            ConsoleAgentsRpcReason.rateLimited,
          ),
        ),
      );
      expect(server.framesOf('dirs.list'), hasLength(3));
    });

    test('-32000 errors decode with their reason and message', () async {
      final c = make(BearerLog(_token).call);
      server.handlers['session.send'] = (_, _) =>
          throw FakeRpcError(-32000, 'OpenCode is still answering; Stop first',
              'refused');
      final s = server.seedSession();
      await expectLater(
        c.send(s.id, 'hola'),
        throwsA(
          isA<ConsoleAgentsRpcException>()
              .having((e) => e.code, 'code', -32000)
              .having((e) => e.reason, 'reason', ConsoleAgentsRpcReason.refused)
              .having((e) => e.message, 'message', contains('Stop first')),
        ),
      );
      await expectLater(
        c.request('nope.nope'),
        throwsA(
          isA<ConsoleAgentsRpcException>()
              .having((e) => e.code, 'code', -32601)
              .having((e) => e.reason, 'reason', ConsoleAgentsRpcReason.other),
        ),
      );
    });

    test('text over hello.max_text_bytes is refused on the phone', () async {
      server.maxTextBytes = 8;
      final c = make(BearerLog(_token).call);
      final s = server.seedSession();
      await c.listRoots();
      await expectLater(
        c.send(s.id, 'ñññññ'), // 10 UTF-8 bytes
        throwsA(isA<ConsoleAgentsTextTooLarge>()),
      );
      expect(server.framesOf('session.send'), isEmpty);
      await c.send(s.id, 'abcd');
      expect(server.framesOf('session.send'), hasLength(1));
    });

    test('approval answers only carry once or deny', () async {
      final c = make(BearerLog(_token).call);
      final s = server.seedSession();
      await c.resumeSession(s.id);
      server.emit(s.id, 'approval.request', {
        'request_id': 'acp-0',
        'title': 'Run this command?',
        'command': 'echo hi',
        'choices': ['deny', 'once', 'always', 'session'],
        'cwd': s.cwd,
      });
      final resumed = await c.resumeSession(s.id);
      expect(resumed.openApprovals.single.choices, [
        AgentApprovalChoice.once,
        AgentApprovalChoice.deny,
      ]);
      await c.respondApproval(s.id, 'acp-0', AgentApprovalChoice.once);
      expect(server.framesOf('approval.respond').single['params'], {
        'session': s.id,
        'request_id': 'acp-0',
        'choice': 'once',
      });
      expect(AgentApprovalChoice.values.map((c) => c.wire), ['once', 'deny']);
    });

    test('pings while heartbeat is on', () async {
      final c = ConsoleAgentsClient(
        endpoint: ConsoleAgentsEndpoint.parse(server.baseUrl),
        bearer: BearerLog(_token).call,
        pingInterval: const Duration(milliseconds: 40),
      );
      clients.add(c);
      await c.listRoots();
      await waitFor(() => server.framesOf('gateway.ping').length >= 2);
    });

    test('a ping without answer drops the socket and reconnects', () async {
      final c = ConsoleAgentsClient(
        endpoint: ConsoleAgentsEndpoint.parse(server.baseUrl),
        bearer: BearerLog(_token).call,
        pingInterval: const Duration(milliseconds: 40),
        backoff: GatewayReconnectBackoff(
          base: const Duration(milliseconds: 5),
          random: () => 1,
        ),
      );
      clients.add(c);
      await c.listRoots();
      final generation = c.status.value.generation;
      server.handlers['gateway.ping'] = (_, _) =>
          FakeConsoleAgentsServer.noAnswer;
      await waitFor(() => server.upgrades >= 2);
      server.handlers.remove('gateway.ping');
      await waitFor(
        () => c.status.value.ready && c.status.value.generation > generation,
      );
      expect(await c.listRoots(), ['/srv/projects']);
    });

    test('sentinel: the token and tickets never reach logs or errors', () async {
      final logs = <String>[];
      final errors = <String>[];
      final originalDebugPrint = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) =>
          logs.add(message ?? '');
      try {
        await runZoned(
          () async {
            // Refused upgrades (dart:io writes the URI, ticket included,
            // into its exception), a refused ticket and a JSON-RPC error.
            server.upgradeScript
              ..add((401, 'unauthenticated'))
              ..add((503, 'identity_unavailable'))
              ..add((429, 'too_many_connections'));
            final bearer = BearerLog(_token);
            final c = make(bearer.call);
            c.status.addListener(() => logs.add(c.status.value.toString()));
            await c.listRoots();
            try {
              await c.request('nope.nope');
            } on Object catch (e) {
              errors.add(e.toString());
            }
            await server.closeSocket(server.lastSocket);
            await waitFor(() => c.status.value.generation >= 2);

            final rejected = make(BearerLog('bad-$_token', 'bad2-$_token').call);
            rejected.start();
            await waitFor(
              () =>
                  rejected.status.value.state ==
                  ConsoleAgentsConnectionState.failed,
            );
            logs.add(rejected.status.value.toString());
            try {
              await rejected.listAgents();
            } on Object catch (e) {
              errors.add(e.toString());
            }
          },
          zoneSpecification: ZoneSpecification(
            print: (self, parent, zone, line) => logs.add(line),
          ),
        );
      } finally {
        debugPrint = originalDebugPrint;
      }
      expect(server.issuedTickets.length, greaterThanOrEqualTo(4));
      final everything = [...logs, ...errors].join('\n');
      expect(everything, isNot(contains(_token)));
      expect(everything, isNot(contains('ticket=')));
      for (final ticket in server.issuedTickets) {
        expect(everything, isNot(contains(ticket)));
      }
    });
  });

  // 1.5.0 detect review 1, finding 1: dart:io follows a 3xx on the upgrade
  // and copies every header but Authorization/Cookie to the Location, on
  // any origin. With the default channel (no channelFactory), the real
  // dart:io WebSocket against real loopback servers: the redirecting one
  // plays the Dashboard (or the service's own listener) behind an auth
  // proxy, the other one its login page on another origin.
  group('the default channel never follows an upgrade redirect', () {
    late FakeConsoleAgentsServer elsewhere;

    setUp(() async {
      elsewhere = await FakeConsoleAgentsServer.start();
    });

    tearDown(() async {
      await elsewhere.close();
    });

    for (final bridge in [true, false]) {
      final route = bridge ? 'bridge (ticket header)' : 'direct (?ticket=)';
      for (final code in [301, 302, 303, 307, 308]) {
        test('$route: a $code to another origin sends it nothing', () async {
          final server = await FakeConsoleAgentsServer.start(bridge: bridge);
          addTearDown(server.close);
          server.validTokens.add(_token);
          server.upgradeRedirect = (code, '${elsewhere.baseUrl}/login?rd=x');
          final c = ConsoleAgentsClient(
            endpoint: bridge
                ? ConsoleAgentsEndpoint.bridge(server.baseUrl)
                : ConsoleAgentsEndpoint.parse(server.baseUrl),
            bearer: BearerLog(_token).call,
            backoff: GatewayReconnectBackoff(
              base: const Duration(milliseconds: 5),
              random: () => 1,
            ),
            readyTimeout: const Duration(seconds: 5),
          );
          c.start();
          // Two attempts: each buys a new ticket and must not leak it.
          await waitFor(() => server.upgradeRequestHeaders.length >= 2);
          await c.dispose();

          // The upgrades did carry a live credential to the server asked.
          expect(server.issuedTickets.length, greaterThanOrEqualTo(2));
          if (bridge) {
            expect(
              server.upgradeRequestHeaders
                  .map((h) => h['x-console-agents-ticket'])
                  .take(2),
              server.issuedTickets.take(2),
            );
          } else {
            expect(
              server.requests
                  .where((r) => r.path == '/v1/ws')
                  .take(2)
                  .every((r) => r.query.startsWith('ticket=')),
              isTrue,
            );
          }
          expect(c.status.value.ready, isFalse);
          expect(
            elsewhere.requests,
            isEmpty,
            reason: 'the other origin must receive no request at all',
          );
        });
      }
    }
  });
}
