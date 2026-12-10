// Review 1, finding 1: the Hermes Bearer never leaves the phone in cleartext
// unless the path is one nobody on the local network can read (TLS,
// loopback, or a Tailscale address with the tunnel up). Written against the
// seams the code already had (injected hub, bearer and HTTP client), so the
// same file shows the leak on the code before the fix. The tunnel cases are
// in console_agents_hub_test.dart.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_auth.dart';
import 'package:hermes_android/core/console_agents/console_agents_bridge.dart';
import 'package:hermes_android/core/console_agents/console_agents_client.dart';
import 'package:hermes_android/core/console_agents/console_agents_endpoint.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_hub.dart';
import 'package:hermes_android/core/console_agents/ui/console_agents_entry.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Widget _app(Widget home) => MaterialApp(
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  locale: const Locale('es'),
  theme: AppTheme.hermesRedDark,
  home: Scaffold(body: ListView(children: [home])),
);

SavedConnection _conn({
  String host = '192.168.1.10',
  String? dashboardUrl,
  String? agentsUrl,
}) => SavedConnection(
  id: 'c1',
  label: 'c1',
  host: host,
  port: 8642,
  apiKey: '',
  dashboardUrl: dashboardUrl,
  agentsUrl: agentsUrl,
);

void main() {
  late int bearerAsked;
  late List<http.BaseRequest> tickets;
  late List<http.BaseRequest> statuses;

  setUp(() {
    bearerAsked = 0;
    tickets = [];
    statuses = [];
  });

  // Hermes 0.23.4 without the plugin (answer recorded from the isolated
  // Dashboard): 404 {"detail":"Plugin not found"}, no `via`.
  final noPluginDashboard = MockClient((request) async {
    statuses.add(request);
    return http.Response(jsonEncode({'detail': 'Plugin not found'}), 404);
  });

  Future<String?> bearer({bool forceRefresh = false}) async {
    bearerAsked++;
    return 'synthetic-hermes-token';
  }

  MockClient ticketServer({bool grant = false}) => MockClient((request) async {
    tickets.add(request);
    return grant
        ? http.Response(jsonEncode({'ticket': 'synthetic-ticket'}), 200)
        : http.Response(jsonEncode({'error': 'unauthenticated'}), 401);
  });

  group('the ticket issuer', () {
    ConsoleAgentsTicketIssuer issuer(String url, {bool grant = false}) {
      final issuer = ConsoleAgentsTicketIssuer(
        endpoint: ConsoleAgentsEndpoint.parse(url),
        bearer: bearer,
        httpClient: ticketServer(grant: grant),
      );
      addTearDown(issuer.close);
      return issuer;
    }

    for (final url in const [
      'http://192.168.1.10:9131',
      'http://10.0.0.7:9131',
      'http://hermes.local:9131',
      'http://servidor:9131',
    ]) {
      test('cleartext to $url: the Bearer is not even asked for', () async {
        await expectLater(
          issuer(url).issue(),
          throwsA(
            isA<ConsoleAgentsException>().having(
              (e) => e.kind,
              'kind',
              ConsoleAgentsFailureKind.insecurePath,
            ),
          ),
        );
        expect(bearerAsked, 0);
        expect(tickets, isEmpty);
      });
    }

    for (final url in const [
      'http://127.0.0.1:9131',
      'http://localhost:9131',
      'https://agents.example.org',
    ]) {
      test('$url (loopback or TLS) gets its ticket', () async {
        expect(await issuer(url, grant: true).issue(), 'synthetic-ticket');
        expect(bearerAsked, 1);
        expect(tickets, hasLength(1));
        expect(
          tickets.single.headers['Authorization'],
          'Bearer synthetic-hermes-token',
        );
      });
    }

    test('an explicit public http URL is refused before any client', () {
      expect(
        () => ConsoleAgentsEndpoint.parse('http://agents.example.org:9131'),
        throwsA(isA<ConsoleAgentsException>()),
      );
    });
  });

  group("a project's agent threads (the automatic path)", () {
    ConsoleAgentsHub hub() => ConsoleAgentsHub(
      healthProbe: (_) async => true,
      bearerSource: (_) => (bearer: bearer, close: () {}),
      clientFactory: (endpoint, bearer, readOnly) => ConsoleAgentsClient(
        resolveEndpoint: endpoint,
        bearer: bearer,
        httpClient: ticketServer(),
        readOnly: readOnly,
      ),
      bridgeProbe: (bridge, bearer, mayCarry) => probeConsoleAgentsBridge(
        endpoint: bridge,
        bearer: bearer,
        mayCarry: mayCarry,
        httpClient: noPluginDashboard,
      ),
    );

    /// The only Bearer that left went to [origin]'s bridge status, the
    /// Dashboard's own origin; no ticket, nothing towards port 9131.
    void onlyTheDashboardBridge(String origin) {
      expect(tickets, isEmpty);
      expect(statuses, isNotEmpty);
      for (final r in statuses) {
        expect(
          r.url.toString(),
          '$origin/api/plugins/console-agents/v1/status',
        );
        expect(r.headers['Authorization'], 'Bearer synthetic-hermes-token');
      }
    }

    Future<void> open(WidgetTester tester, SavedConnection connection) async {
      final h = hub();
      await tester.pumpWidget(
        _app(
          ProjectAgentThreadsSection(
            connection: connection,
            folder: '/srv/app',
            hub: h,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(h.liveClientCount, 0);
    }

    // An https Dashboard derives no port 9131 (review 1, finding 1); since
    // the bridge, its plugin is asked for over the Dashboard's own TLS, with
    // the Bearer the Dashboard already gets.
    final overTls = <String, (SavedConnection, String)>{
      'https Dashboard on a LAN IP, no agents URL': (
        _conn(dashboardUrl: 'https://192.168.1.10:9119'),
        'https://192.168.1.10:9119',
      ),
      'https Dashboard on a .local name, no agents URL': (
        _conn(host: 'hermes.local', dashboardUrl: 'https://hermes.local'),
        'https://hermes.local',
      ),
      'https Dashboard on a bare name, no agents URL': (
        _conn(host: 'servidor', dashboardUrl: 'https://servidor:8443'),
        'https://servidor:8443',
      ),
    };
    overTls.forEach((name, c) {
      testWidgets('$name: only the Dashboard bridge, over its TLS', (
        tester,
      ) async {
        await open(tester, c.$1);
        onlyTheDashboardBridge(c.$2);
      });
    });

    final refused = <String, SavedConnection>{
      'http Dashboard on a LAN IP, no agents URL': _conn(
        dashboardUrl: 'http://192.168.1.10:9119',
      ),
      'explicit http agents URL on a LAN IP': _conn(
        dashboardUrl: 'https://hermes.example.org',
        agentsUrl: 'http://192.168.1.10:9131',
      ),
      'explicit public http agents URL': _conn(
        agentsUrl: 'http://agents.example.org:9131',
      ),
    };
    refused.forEach((name, connection) {
      testWidgets('$name: no Bearer, no ticket', (tester) async {
        await open(tester, connection);
        expect(bearerAsked, 0);
        expect(tickets, isEmpty);
        expect(statuses, isEmpty);
      });
    });

    // Review 2, finding A: a URL derived towards the phone's own loopback
    // (the SSH tunnel stores `http://127.0.0.1:<port>` as the Dashboard)
    // reaches whatever app listens on port 9131 of the phone, and loopback
    // counts as an encrypted path. It is never derived. The bridge goes
    // through the tunnel itself: the Dashboard's own origin, where its
    // Bearer already goes.
    final loopback = <String, (SavedConnection, String)>{
      'http gateway on 127.0.0.1, no Dashboard URL': (
        _conn(host: '127.0.0.1'),
        'http://127.0.0.1:9119',
      ),
      'SSH tunnel: Dashboard on http://127.0.0.1:<port>': (
        _conn(host: '127.0.0.1', dashboardUrl: 'http://127.0.0.1:43127'),
        'http://127.0.0.1:43127',
      ),
      'Dashboard on http://localhost': (
        _conn(host: 'localhost', dashboardUrl: 'http://localhost:9119'),
        'http://localhost:9119',
      ),
    };
    loopback.forEach((name, c) {
      testWidgets('$name, no agents URL: never port 9131, only the '
          'Dashboard bridge', (tester) async {
        expect(c.$1.effectiveAgentsUrl, isNull);
        await open(tester, c.$1);
        onlyTheDashboardBridge(c.$2);
      });
    });

    testWidgets('Dashboard on http://[::1], no agents URL: no usable origin, '
        'nothing sent', (tester) async {
      final connection = _conn(
        host: '::1',
        dashboardUrl: 'http://[::1]:9119',
      );
      expect(connection.effectiveAgentsUrl, isNull);
      await open(tester, connection);
      expect(bearerAsked, 0);
      expect(tickets, isEmpty);
      expect(statuses, isEmpty);
    });

    testWidgets('a typed loopback agents URL is still the person\'s choice', (
      tester,
    ) async {
      await open(
        tester,
        _conn(
          host: '127.0.0.1',
          dashboardUrl: 'http://127.0.0.1:43127',
          agentsUrl: 'http://127.0.0.1:9131',
        ),
      );
      expect(bearerAsked, greaterThan(0));
      expect(tickets, isNotEmpty);
      expect(
        tickets.first.url.toString(),
        'http://127.0.0.1:9131/v1/ws-ticket',
      );
      // A typed URL wins: the Dashboard bridge is not even asked.
      expect(statuses, isEmpty);
    });
  });
}
