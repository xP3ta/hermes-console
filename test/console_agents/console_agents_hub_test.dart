// One Console Agents client per connection, held by leases (1.5.0
// integration part 1).
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_sessions_controller.dart';
import 'package:hermes_android/core/console_agents/agents_bearer.dart';
import 'package:hermes_android/core/console_agents/console_agents_auth.dart';
import 'package:hermes_android/core/console_agents/console_agents_bridge.dart';
import 'package:hermes_android/core/console_agents/console_agents_bridge_contract.dart';
import 'package:hermes_android/core/console_agents/console_agents_client.dart';
import 'package:hermes_android/core/console_agents/console_agents_endpoint.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_hub.dart';
import 'package:hermes_android/core/console_agents/own_address.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/utils/vpn_interface.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

SavedConnection _conn({
  String id = 'c1',
  String? agentsUrl,
  String? dashboardUrl,
}) => SavedConnection(
  id: id,
  label: id,
  host: '100.93.10.20',
  port: 8642,
  apiKey: '',
  agentsUrl: agentsUrl,
  dashboardUrl: dashboardUrl,
);

/// No plugin on the Dashboard (Hermes' 404): the derived port is tried, as
/// these tests did before the bridge.
Future<ConsoleAgentsBridgeStatus> _noPlugin(
  ConsoleAgentsEndpoint bridge,
  AgentsBearerProvider bearer,
  Future<bool> Function() mayCarry,
) async => const ConsoleAgentsBridgeStatus(ConsoleAgentsBridgeState.absent);

void main() {
  late List<Uri> probes;
  late bool healthy;
  late int bearersClosed;
  late DateTime now;

  ConsoleAgentsHub hub() => ConsoleAgentsHub(
    healthProbe: (uri) async {
      probes.add(uri);
      return healthy;
    },
    bearerSource: (_) => (
      bearer: ({bool forceRefresh = false}) async => null,
      close: () => bearersClosed++,
    ),
    now: () => now,
    // 100.93.10.20 is a Tailscale address: as if the tunnel were up.
    overlayProbe: () async => true,
    bridgeProbe: _noPlugin,
  );

  // The phone's own addresses (N1). None by default: these tests name a
  // server's tailnet address, never the phone's.
  late Set<String> ownHosts;
  late List<String> ownAsked;

  setUp(() {
    probes = [];
    healthy = true;
    bearersClosed = 0;
    now = DateTime(2026, 11, 25, 12);
    ownHosts = {};
    ownAsked = [];
    OwnAddress.probe = (host) async {
      ownAsked.add(host);
      return ownHosts.contains(host);
    };
  });
  tearDown(() => OwnAddress.probe = OwnAddress.namesThisDevice);

  bool disposed(ConsoleAgentsClient client) =>
      client.status.value.state == ConsoleAgentsConnectionState.disposed;

  test('screens of one connection share one client; the last lease closes '
      'it and its bearer', () async {
    final h = hub();
    final a = h.acquire(_conn());
    final b = h.acquire(_conn());
    expect(identical(a.client, b.client), isTrue);
    expect(h.liveClientCount, 1);

    a.release();
    a.release(); // twice is once
    expect(disposed(b.client), isFalse);
    expect(bearersClosed, 0);

    b.release();
    await pumpEventQueue();
    expect(disposed(b.client), isTrue);
    expect(bearersClosed, 1);
    expect(h.liveClientCount, 0);

    // A new screen gets a new client.
    final c = h.acquire(_conn());
    expect(identical(c.client, b.client), isFalse);
    c.release();
  });

  test(
    'an edited URL is another client; the old one goes with its leases',
    () async {
      final h = hub();
      final old = h.acquire(_conn());
      final edited = h.acquire(_conn(agentsUrl: 'http://100.93.10.20:9200'));
      expect(identical(old.client, edited.client), isFalse);
      expect(
        (await edited.detect()).endpoint!.display,
        'http://100.93.10.20:9200',
      );
      old.release();
      await pumpEventQueue();
      expect(disposed(old.client), isTrue);
      expect(disposed(edited.client), isFalse);
      edited.release();
    },
  );

  test('a thread screen keeps the client after the list that opened it '
      'goes', () async {
    final h = hub();
    final list = h.acquire(_conn());
    final thread = h.retain(list.client)!;
    list.release();
    await pumpEventQueue();
    expect(disposed(thread.client), isFalse);
    thread.release();
    await pumpEventQueue();
    expect(disposed(thread.client), isTrue);
    // A client the hub does not own is not retained.
    expect(h.retain(thread.client), isNull);
  });

  test('a public cleartext URL is refused before any client exists', () {
    final h = hub();
    expect(
      () => h.acquire(_conn(agentsUrl: 'http://agents.example.org')),
      throwsA(
        isA<ConsoleAgentsException>().having(
          (e) => e.kind,
          'kind',
          ConsoleAgentsFailureKind.badEndpoint,
        ),
      ),
    );
    expect(h.liveClientCount, 0);
  });

  test('health is asked once per client; a failure is asked again after a '
      'minute', () async {
    final h = hub();
    final lease = h.acquire(_conn());
    healthy = false;
    expect(await lease.reachable(), isFalse);
    expect(await lease.reachable(), isFalse);
    expect(probes, hasLength(1));
    expect(probes.single.toString(), 'http://100.93.10.20:9131/v1/health');

    healthy = true;
    now = now.add(const Duration(seconds: 61));
    expect(await lease.reachable(), isTrue);
    expect(await lease.reachable(), isTrue);
    expect(probes, hasLength(2));
    lease.release();
  });

  // Review 1, finding 6: the Bearer comes from the Dashboard; another
  // Dashboard (another token, another identity) is another client.
  test(
    'another Dashboard URL with the same agents URL is another client',
    () async {
      final h = hub();
      final a = h.acquire(
        _conn(
          agentsUrl: 'http://100.93.10.20:9131',
          dashboardUrl: 'http://100.93.10.20:9119',
        ),
      );
      final b = h.acquire(
        _conn(
          agentsUrl: 'http://100.93.10.20:9131',
          dashboardUrl: 'http://100.93.10.21:9119',
        ),
      );
      expect(identical(a.client, b.client), isFalse);
      expect(h.liveClientCount, 2);
      a.release();
      b.release();
      await pumpEventQueue();
      expect(bearersClosed, 2);
    },
  );

  group('availability (review 1, findings 1 and 2)', () {
    test('a Tailscale address with the tunnel down asks nothing', () async {
      var tunnel = false;
      final h = ConsoleAgentsHub(
        healthProbe: (uri) async {
          probes.add(uri);
          return true;
        },
        bearerSource: (_) =>
            (bearer: ({bool forceRefresh = false}) async => null, close: () {}),
        overlayProbe: () async => tunnel,
        bridgeProbe: _noPlugin,
      );
      final lease = h.acquire(_conn());
      expect(
        await lease.availability(),
        ConsoleAgentsAvailability.insecurePath,
      );
      expect(await lease.reachable(), isFalse);
      expect(probes, isEmpty);

      tunnel = true;
      expect(await lease.availability(), ConsoleAgentsAvailability.available);
      expect(probes, hasLength(1));
      lease.release();
    });

    test('a LAN, .local or bare-name cleartext URL is never probed', () async {
      final h = ConsoleAgentsHub(
        healthProbe: (uri) async {
          probes.add(uri);
          return true;
        },
        bearerSource: (_) =>
            (bearer: ({bool forceRefresh = false}) async => null, close: () {}),
        overlayProbe: () async => true,
      );
      for (final url in const [
        'http://192.168.1.5:9131',
        'http://hermes.local:9131',
        'http://servidor:9131',
      ]) {
        final lease = h.acquire(_conn(agentsUrl: url));
        expect(
          await lease.availability(),
          ConsoleAgentsAvailability.insecurePath,
          reason: url,
        );
        lease.release();
      }
      expect(probes, isEmpty);
    });

    test('loopback and https are available when the service answers', () async {
      final h = hub();
      for (final url in const [
        'http://127.0.0.1:9131',
        'http://localhost:9131',
        'https://agents.example.org',
      ]) {
        final lease = h.acquire(_conn(agentsUrl: url));
        expect(
          await lease.availability(),
          ConsoleAgentsAvailability.available,
          reason: url,
        );
        lease.release();
      }
      healthy = false;
      final absent = h.acquire(_conn(agentsUrl: 'http://127.0.0.1:9200'));
      expect(await absent.availability(), ConsoleAgentsAvailability.absent);
      absent.release();
    });
  });

  group('a ticket over a Tailscale address (review 1, finding 1)', () {
    late bool tunnel;
    late List<bool> asked;
    late int posts;

    setUp(() {
      tunnel = false;
      asked = [];
      posts = 0;
      ConsoleAgentsTicketIssuer.overlayProbe = () async => tunnel;
    });
    tearDown(() => ConsoleAgentsTicketIssuer.overlayProbe = vpnInterfaceActive);

    ConsoleAgentsTicketIssuer issuer({required bool grant}) {
      final issuer = ConsoleAgentsTicketIssuer(
        endpoint: ConsoleAgentsEndpoint.parse('http://100.93.10.20:9131'),
        bearer: ({bool forceRefresh = false}) async {
          asked.add(forceRefresh);
          if (forceRefresh) tunnel = false;
          return 'synthetic-hermes-token';
        },
        httpClient: MockClient((request) async {
          posts++;
          return grant
              ? http.Response(jsonEncode({'ticket': 'synthetic-ticket'}), 200)
              : http.Response(jsonEncode({'error': 'unauthenticated'}), 401);
        }),
      );
      addTearDown(issuer.close);
      return issuer;
    }

    Matcher refused() => throwsA(
      isA<ConsoleAgentsException>().having(
        (e) => e.kind,
        'kind',
        ConsoleAgentsFailureKind.insecurePath,
      ),
    );

    test('tunnel down: the Bearer is not asked for', () async {
      await expectLater(issuer(grant: true).issue(), refused());
      expect(asked, isEmpty);
      expect(posts, 0);
    });

    test('tunnel up: the ticket', () async {
      tunnel = true;
      expect(await issuer(grant: true).issue(), 'synthetic-ticket');
      expect(asked, [false]);
      expect(posts, 1);
    });

    test('a 401 after the tunnel dropped: no renewal goes out', () async {
      final ticket = issuer(grant: false);
      // Up for the first Bearer and its POST (two checks); down after.
      var checks = 0;
      ConsoleAgentsTicketIssuer.overlayProbe = () async => ++checks <= 2;
      await expectLater(ticket.issue(), refused());
      expect(asked, [false], reason: 'forceRefresh never asked');
      expect(posts, 1);
    });

    // Review 2, finding B: asking for a Bearer can take seconds (a native
    // renewal); the path is checked again right before each POST.
    test('the tunnel drops while the renewal is fetched: the renewed Bearer '
        'is not sent', () async {
      tunnel = true;
      // issuer(): the forced renewal brings the tunnel down as it returns.
      await expectLater(issuer(grant: false).issue(), refused());
      expect(asked, [false, true]);
      expect(posts, 1, reason: 'only the first Bearer went out');
    });

    test('the tunnel drops while the first Bearer is fetched: nothing is '
        'sent', () async {
      tunnel = true;
      final issuer = ConsoleAgentsTicketIssuer(
        endpoint: ConsoleAgentsEndpoint.parse('http://100.93.10.20:9131'),
        bearer: ({bool forceRefresh = false}) async {
          asked.add(forceRefresh);
          tunnel = false;
          return 'synthetic-hermes-token';
        },
        httpClient: MockClient((request) async {
          posts++;
          return http.Response(jsonEncode({'ticket': 'synthetic-ticket'}), 200);
        }),
      );
      addTearDown(issuer.close);
      await expectLater(issuer.issue(), refused());
      expect(asked, [false]);
      expect(posts, 0);
    });

    test('the tunnel drops once the ticket is bought: the socket is not '
        'opened', () async {
      tunnel = true;
      var channels = 0;
      final client = ConsoleAgentsClient(
        endpoint: ConsoleAgentsEndpoint.parse('http://100.93.10.20:9131'),
        bearer: ({bool forceRefresh = false}) async => 'synthetic-hermes-token',
        httpClient: MockClient((request) async {
          posts++;
          tunnel = false;
          return http.Response(jsonEncode({'ticket': 'synthetic-ticket'}), 200);
        }),
        channelFactory: (uri, headers) {
          channels++;
          throw StateError('no socket in this test');
        },
      );
      addTearDown(client.dispose);
      client.start();
      await pumpEventQueue();
      expect(posts, 1);
      expect(channels, 0);
      expect(client.status.value.state, ConsoleAgentsConnectionState.failed);
      expect(
        client.status.value.failure,
        ConsoleAgentsFailureKind.insecurePath,
      );
    });

    // Review 2, finding C: a client stopped because Tailscale was off
    // connects again on a refresh (button or pull) once it is back; any
    // other terminal failure still waits for «Reintentar».
    test('Tailscale back on: a refresh connects again', () async {
      var bearers = 0;
      final client = ConsoleAgentsClient(
        endpoint: ConsoleAgentsEndpoint.parse('http://100.93.10.20:9131'),
        bearer: ({bool forceRefresh = false}) async {
          bearers++;
          return null;
        },
        httpClient: MockClient((request) async {
          posts++;
          return http.Response('', 500);
        }),
      );
      final sessions = AgentSessionsController(client);
      addTearDown(() async {
        sessions.dispose();
        await client.dispose();
      });

      await sessions.refresh();
      expect(client.status.value.state, ConsoleAgentsConnectionState.failed);
      expect(sessions.error, isNotNull);
      expect(bearers, 0);

      tunnel = true;
      await sessions.refresh();
      expect(bearers, 1, reason: 'it tried again once the path was open');
      expect(
        client.status.value.failure,
        ConsoleAgentsFailureKind.authUnsupported,
      );

      await sessions.refresh();
      expect(bearers, 1, reason: 'authUnsupported waits for «Reintentar»');
      expect(posts, 0);
    });
  });

  // The bridge (PLUGIN.md §2.5): port 9131 only after Hermes' «no such
  // plugin»; never after an answer from the plugin, an unknown one, or no
  // sign-in.
  group('the Dashboard bridge and the derived port', () {
    ConsoleAgentsHub bridged(ConsoleAgentsBridgeStatus status) =>
        ConsoleAgentsHub(
          healthProbe: (uri) async {
            probes.add(uri);
            return healthy;
          },
          bearerSource: (_) => (
            bearer: ({bool forceRefresh = false}) async => null,
            close: () {},
          ),
          now: () => now,
          overlayProbe: () async => true,
          bridgeProbe: (_, _, _) async => status,
        );

    for (final (status, expected) in const [
      (
        ConsoleAgentsBridgeStatus(
          ConsoleAgentsBridgeState.noService,
          service: ConsoleAgentsBridgeService.untrusted,
        ),
        ConsoleAgentsAvailability.serviceUnavailable,
      ),
      (
        ConsoleAgentsBridgeStatus(ConsoleAgentsBridgeState.unknown),
        ConsoleAgentsAvailability.absent,
      ),
      (
        ConsoleAgentsBridgeStatus(ConsoleAgentsBridgeState.noSignIn),
        ConsoleAgentsAvailability.noSignIn,
      ),
      (
        ConsoleAgentsBridgeStatus(ConsoleAgentsBridgeState.unsupported),
        ConsoleAgentsAvailability.unsupported,
      ),
    ]) {
      test('${status.state.name}: ${expected.name}, port 9131 untouched',
          () async {
        final lease = bridged(status).acquire(_conn());
        final detection = await lease.detect();
        expect(detection.availability, expected);
        expect(probes, isEmpty);
        // The client is told why, and goes nowhere.
        lease.client.start();
        await pumpEventQueue();
        expect(lease.client.endpoint, isNull);
        lease.release();
      });
    }

    test('absent: the derived port of a Tailscale http Dashboard; neither '
        'answers: the plugin is missing', () async {
      final h = bridged(
        const ConsoleAgentsBridgeStatus(ConsoleAgentsBridgeState.absent),
      );
      final lease = h.acquire(_conn());
      final found = await lease.detect();
      expect(found.route, ConsoleAgentsRoute.derived);
      expect(found.endpoint!.display, 'http://100.93.10.20:9131');
      expect(probes.single.toString(), 'http://100.93.10.20:9131/v1/health');
      lease.release();

      healthy = false;
      final none = h.acquire(_conn(id: 'c2'));
      expect(
        (await none.detect()).availability,
        ConsoleAgentsAvailability.pluginMissing,
      );
      none.release();
    });

    test('ready: the bridge, on the Dashboard origin', () async {
      final h = bridged(
        const ConsoleAgentsBridgeStatus(
          ConsoleAgentsBridgeState.ready,
          service: ConsoleAgentsBridgeService.ready,
        ),
      );
      final lease = h.acquire(_conn());
      final detection = await lease.detect();
      expect(detection.route, ConsoleAgentsRoute.bridge);
      expect(
        detection.endpoint!.display,
        'http://100.93.10.20:9119/api/plugins/console-agents',
      );
      expect(probes, isEmpty);
      lease.release();
    });
  });

  // N1 (ccode fd3a091): a Dashboard at one of the phone's own addresses is
  // a Hermes on this phone; port 9131 beside it is whatever local app took
  // it, as on loopback.
  group('a Dashboard at the phone\'s own address', () {
    ConsoleAgentsHub absent() => ConsoleAgentsHub(
      healthProbe: (uri) async {
        probes.add(uri);
        return healthy;
      },
      bearerSource: (_) => (
        bearer: ({bool forceRefresh = false}) async => 'synthetic-bearer',
        close: () {},
      ),
      now: () => now,
      overlayProbe: () async => true,
      bridgeProbe: _noPlugin,
    );

    test('its own tailnet address never derives 9131: nothing is asked '
        'there, the plugin is missing', () async {
      ownHosts = {'100.93.10.20'};
      final lease = absent().acquire(_conn());
      final detection = await lease.detect();
      expect(detection.availability, ConsoleAgentsAvailability.pluginMissing);
      expect(detection.endpoint, isNull);
      expect(probes, isEmpty, reason: 'the local app on 9131 heard nothing');
      lease.client.start();
      await pumpEventQueue();
      expect(lease.client.endpoint, isNull, reason: 'no ticket went out');
      lease.release();
    });

    test('a name that resolves to it is the same', () async {
      ownHosts = {'phone.tail1234.ts.net'};
      final lease = absent().acquire(
        _conn().copyWith(dashboardUrl: 'http://phone.tail1234.ts.net:9119'),
      );
      expect(
        (await lease.detect()).availability,
        ConsoleAgentsAvailability.pluginMissing,
      );
      expect(probes, isEmpty);
      lease.release();
    });

    test('another tailnet address still derives (and asks only with the '
        'tunnel up)', () async {
      ownHosts = {'100.93.10.99'};
      final lease = absent().acquire(_conn());
      final found = await lease.detect();
      expect(found.route, ConsoleAgentsRoute.derived);
      expect(probes.single.toString(), 'http://100.93.10.20:9131/v1/health');
      expect(ownAsked, contains('100.93.10.20'));
      lease.release();
    });

    test('a typed URL to the phone\'s own address keeps its rule (the '
        'person\'s choice)', () async {
      ownHosts = {'100.93.10.20'};
      final lease = absent().acquire(
        _conn(agentsUrl: 'http://100.93.10.20:9131'),
      );
      final found = await lease.detect();
      expect(found.route, ConsoleAgentsRoute.typed);
      expect(found.available, isTrue);
      expect(ownAsked, isEmpty, reason: 'a typed URL is not checked');
      lease.release();
    });

    test('the ticket issuer refuses a derived own address on every send; '
        'the same address typed is not refused', () async {
      ConsoleAgentsTicketIssuer.overlayProbe = () async => true;
      addTearDown(
        () => ConsoleAgentsTicketIssuer.overlayProbe = vpnInterfaceActive,
      );
      var posts = 0;
      ConsoleAgentsTicketIssuer issuerFor(ConsoleAgentsEndpoint e) {
        final issuer = ConsoleAgentsTicketIssuer(
          endpoint: e,
          bearer: ({bool forceRefresh = false}) async => 'synthetic-bearer',
          httpClient: MockClient((request) async {
            posts++;
            return http.Response(jsonEncode({'ticket': 'synthetic'}), 200);
          }),
        );
        addTearDown(issuer.close);
        return issuer;
      }

      final derived = ConsoleAgentsEndpoint.derivedFor(_conn());
      expect(derived.derived, isTrue);
      // Not the phone's when it was derived, the phone's when it sends.
      final first = issuerFor(derived);
      expect(await first.issue(), 'synthetic');
      ownHosts = {'100.93.10.20'};
      await expectLater(
        first.issue(),
        throwsA(
          isA<ConsoleAgentsException>().having(
            (e) => e.kind,
            'kind',
            ConsoleAgentsFailureKind.insecurePath,
          ),
        ),
      );
      await expectLater(
        first.requireCredentialPath(),
        throwsA(isA<ConsoleAgentsException>()),
      );
      expect(posts, 1);
      final typed = ConsoleAgentsEndpoint.parse('http://100.93.10.20:9131');
      expect(typed.derived, isFalse);
      expect(await issuerFor(typed).issue(), 'synthetic');
      expect(posts, 2);
      expect(
        () => ConsoleAgentsEndpoint.derivedFor(
          _conn(agentsUrl: 'http://100.93.10.20:9131'),
        ),
        throwsA(isA<ConsoleAgentsException>()),
      );
    });

    test('the real check fails closed', () async {
      Future<List<InternetAddress>> own() async => [
        InternetAddress('100.93.10.20'),
        InternetAddress('fd7a:115c:a1e0::1'),
        InternetAddress('192.168.1.5'),
      ];
      Future<bool> check(
        String host, {
        Future<List<InternetAddress>> Function()? interfaces,
        Future<List<InternetAddress>> Function(String)? resolve,
      }) => OwnAddress.namesThisDevice(
        host,
        interfaces: interfaces ?? own,
        resolve: resolve ?? (_) async => [InternetAddress('100.93.10.20')],
      );

      expect(await check('100.93.10.20'), isTrue);
      expect(await check('[fd7a:115c:a1e0::1]'), isTrue);
      expect(await check('fd7a:115c:a1e0::1'), isTrue);
      expect(await check('100.93.10.21'), isFalse);
      expect(await check('fd7a:115c:a1e0::2'), isFalse);
      for (final always in ['127.0.0.1', '0.0.0.0', '::1', '::']) {
        expect(await check(always), isTrue, reason: always);
      }
      // A name: through the resolver.
      expect(await check('phone.tail1234.ts.net'), isTrue);
      expect(
        await check(
          'box.tail1234.ts.net',
          resolve: (_) async => [InternetAddress('100.93.10.21')],
        ),
        isFalse,
      );
      // Fail closed: no answer, an empty one, an unreadable interface list.
      expect(
        await check('x.ts.net', resolve: (_) async => throw Exception('dns')),
        isTrue,
      );
      expect(await check('x.ts.net', resolve: (_) async => []), isTrue);
      expect(
        await check(
          '100.93.10.21',
          interfaces: () async => throw Exception('no list'),
        ),
        isTrue,
      );
    });
  });

  group('a read-only connection (review 1, finding 3)', () {
    test('gets a read-only client; made read-only, another client', () async {
      final h = hub();
      final rw = h.acquire(_conn());
      final ro = h.acquire(_conn().copyWith(readOnly: true));
      expect(identical(rw.client, ro.client), isFalse);
      expect(rw.client.readOnly, isFalse);
      expect(ro.client.readOnly, isTrue);
      expect(h.liveClientCount, 2);
      rw.release();
      ro.release();
      await pumpEventQueue();
      expect(h.liveClientCount, 0);
    });

    test('a client factory that drops the flag is refused', () async {
      var closed = 0;
      final h = ConsoleAgentsHub(
        healthProbe: (_) async => true,
        bearerSource: (_) => (
          bearer: ({bool forceRefresh = false}) async => null,
          close: () => closed++,
        ),
        overlayProbe: () async => true,
        clientFactory: (endpoint, bearer, readOnly) =>
            ConsoleAgentsClient(resolveEndpoint: endpoint, bearer: bearer),
      );
      expect(
        () => h.acquire(_conn().copyWith(readOnly: true)),
        throwsStateError,
      );
      expect(h.liveClientCount, 0);
      expect(closed, 1);
    });
  });

  // The /v1/health probe carries no credential, and still follows no
  // redirect (fix-3: «no Console Agents request follows a redirect»).
  test('the default /v1/health probe never follows a redirect', () async {
    var elsewhereRequests = 0;
    final elsewhere = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => elsewhere.close(force: true));
    elsewhere.listen((request) async {
      elsewhereRequests++;
      await request.drain<void>();
      await request.response.close();
    });
    final redirecting = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => redirecting.close(force: true));
    redirecting.listen((request) async {
      await request.drain<void>();
      request.response
        ..statusCode = HttpStatus.found
        ..headers.set(
          'Location',
          'http://127.0.0.1:${elsewhere.port}/v1/health',
        );
      await request.response.close();
    });
    final ok = await ConsoleAgentsHub.defaultHealthProbe(
      Uri.parse('http://127.0.0.1:${redirecting.port}/v1/health'),
    );
    expect(ok, isFalse);
    expect(elsewhereRequests, 0);
  });
}
