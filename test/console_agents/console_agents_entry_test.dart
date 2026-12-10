// Where Console Agents appears (plan D5 (a)): the «Agentes del servidor»
// row of the projects center and a project's agent threads. No network: the
// hub's health probe is injected and the client has no Bearer (it fails at
// once, no socket).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_thread_controller.dart';
import 'package:hermes_android/core/console_agents/console_agents_auth.dart';
import 'package:hermes_android/core/console_agents/console_agents_bridge.dart';
import 'package:hermes_android/core/console_agents/console_agents_bridge_contract.dart';
import 'package:hermes_android/core/console_agents/console_agents_client.dart';
import 'package:hermes_android/core/console_agents/console_agents_hub.dart';
import 'package:hermes_android/core/console_agents/console_agents_models.dart';
import 'package:hermes_android/core/console_agents/own_address.dart';
import 'package:hermes_android/core/console_agents/ui/console_agents_entry.dart';
import 'package:hermes_android/core/console_agents/ui/agent_thread_screen.dart';
import 'package:hermes_android/core/console_agents/ui/agents_settings_screen.dart';
import 'package:hermes_android/core/console_agents/ui/remote_access_setup_screen.dart';
import 'package:hermes_android/core/console_agents/ui/server_agents_screen.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/utils/vpn_interface.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _app(Widget home) => MaterialApp(
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  locale: const Locale('es'),
  theme: AppTheme.hermesRedDark,
  home: Scaffold(body: ListView(children: [home])),
);

// A typed loopback agents URL: since review 2 (finding A) none is derived
// towards loopback.
final _conn = SavedConnection(
  id: 'c1',
  label: 'c1',
  host: '127.0.0.1',
  port: 8642,
  apiKey: '',
  agentsUrl: 'http://127.0.0.1:9131',
);

const _sessionJson = {
  'id': 'cas_AAAAAAAAAAAAAAAAAAAAAA',
  'agent': 'opencode',
  'cwd': '/srv/app',
  'title': 'Arreglar tests',
  'agent_session': 'ses_1',
  'model': 'Big Pickle',
  'state': 'idle',
  'created_at': 1700000000.0,
  'updated_at': 1700000001.0,
  'last_seq': 0,
};

void main() {
  late int probes;
  late bool healthy;
  late List<ConsoleAgentsClient> clients;
  late int bearerAsked;
  late bool tunnel;
  late ConsoleAgentsBridgeStatus bridge;
  late int bridgeProbes;

  ConsoleAgentsHub hub() => ConsoleAgentsHub(
    healthProbe: (_) async {
      probes++;
      return healthy;
    },
    bearerSource: (_) => (
      bearer: ({bool forceRefresh = false}) async {
        bearerAsked++;
        return null;
      },
      close: () {},
    ),
    clientFactory: (endpoint, bearer, readOnly) {
      final client = ConsoleAgentsClient(
        resolveEndpoint: endpoint,
        bearer: bearer,
        readOnly: readOnly,
      );
      clients.add(client);
      return client;
    },
    overlayProbe: () async => tunnel,
    // The Dashboard bridge's answer; the probe itself (Bearer, transport,
    // redirects) is console_agents_bridge_test.dart's.
    bridgeProbe: (_, _, mayCarry) async {
      if (!await mayCarry()) {
        return const ConsoleAgentsBridgeStatus(
          ConsoleAgentsBridgeState.insecurePath,
        );
      }
      bridgeProbes++;
      return bridge;
    },
  );

  setUp(() {
    probes = 0;
    healthy = false;
    clients = [];
    bearerAsked = 0;
    tunnel = false;
    bridge = const ConsoleAgentsBridgeStatus(ConsoleAgentsBridgeState.absent);
    bridgeProbes = 0;
    // No interface list or DNS under a widget test's fake clock: these
    // servers are never the phone (N1 has its own tests in the hub's).
    OwnAddress.probe = (_) async => false;
  });
  tearDown(() => OwnAddress.probe = OwnAddress.namesThisDevice);

  testWidgets('a project without a reachable service shows nothing and '
      'never dials the socket', (tester) async {
    final h = hub();
    await tester.pumpWidget(
      _app(
        ProjectAgentThreadsSection(
          connection: _conn,
          folder: '/srv/app',
          hub: h,
        ),
      ),
    );
    await tester.pump();
    expect(probes, 1);
    expect(find.byKey(const ValueKey('project-agent-threads')), findsNothing);
    expect(
      clients.single.status.value.state,
      ConsoleAgentsConnectionState.idle,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    expect(h.liveClientCount, 0);
  });

  testWidgets('a reachable service this connection cannot sign in to stays '
      'quiet in the project', (tester) async {
    healthy = true;
    final h = hub();
    await tester.pumpWidget(
      _app(
        ProjectAgentThreadsSection(
          connection: _conn,
          folder: '/srv/app',
          hub: h,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('project-agent-threads')), findsNothing);
    expect(find.text(StringsEs().acpAuthUnsupported), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(h.liveClientCount, 0);
  });

  // Review 1, finding 2: «Agentes del servidor» used to sign in without
  // asking `/v1/health` first.
  testWidgets('«Agentes del servidor» without a service says so quietly and '
      'never asks for a ticket', (tester) async {
    final h = hub();
    await tester.pumpWidget(
      _app(ServerAgentsEntryTile(connection: _conn, hub: h)),
    );
    final es = StringsEs();
    await tester.pumpAndSettle();
    expect(probes, 1, reason: 'the row asked on its own');
    expect(h.liveClientCount, 0, reason: 'the row holds no client');
    await tester.tap(find.byKey(const ValueKey('projects-server-agents')));
    await tester.pumpAndSettle();
    expect(find.byType(ServerAgentsScreen), findsOneWidget);
    expect(probes, 2);
    expect(bearerAsked, 0);
    expect(bridgeProbes, 0, reason: 'a typed URL wins over the bridge');
    expect(clients.last.status.value.state, ConsoleAgentsConnectionState.idle);
    expect(find.text(es.acpAuthUnsupported), findsNothing);
    expect(find.byKey(const ValueKey('agents-service-absent')), findsOneWidget);
    expect(find.text(es.acpServiceUnreachable), findsOneWidget);

    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    expect(h.liveClientCount, 0);
  });

  testWidgets('the projects row opens «Agentes del servidor», which explains '
      'the failure and lets the client go on the way out', (tester) async {
    healthy = true;
    final h = hub();
    await tester.pumpWidget(
      _app(ServerAgentsEntryTile(connection: _conn, hub: h)),
    );
    final es = StringsEs();
    expect(find.text(es.acpServerAgents), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('projects-server-agents')));
    await tester.pumpAndSettle();
    expect(find.byType(ServerAgentsScreen), findsOneWidget);
    expect(find.text(es.acpAuthUnsupported), findsOneWidget);
    expect(h.liveClientCount, 1);

    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    expect(h.liveClientCount, 0);
    expect(
      clients.last.status.value.state,
      ConsoleAgentsConnectionState.disposed,
    );
  });

  testWidgets('a connection without a usable agents URL says so', (
    tester,
  ) async {
    final h = hub();
    await tester.pumpWidget(
      _app(
        ServerAgentsEntryTile(
          connection: _conn.copyWith(agentsUrl: 'http://agents.example.org'),
          hub: h,
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('projects-server-agents')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('agents-no-endpoint')), findsOneWidget);
    expect(find.text(StringsEs().acpBadEndpoint), findsOneWidget);
    expect(h.liveClientCount, 0);
  });

  // Review 1, finding 6.
  testWidgets('an edited connection under an open screen takes its own '
      'client; the old one goes', (tester) async {
    final h = hub();
    final seen = <ConsoleAgentsLease?>[];
    Widget host(SavedConnection connection) => _app(
      ConsoleAgentsLeaseHost(
        connection: connection,
        hub: h,
        builder: (context, lease) {
          seen.add(lease);
          return Text(lease?.typedEndpoint?.display ?? 'none');
        },
      ),
    );
    final first = _conn.copyWith(agentsUrl: 'http://127.0.0.1:9131');
    await tester.pumpWidget(host(first));
    final old = seen.last!.client;
    expect(find.text('http://127.0.0.1:9131'), findsOneWidget);

    // The same connection again: same client.
    await tester.pumpWidget(host(first.copyWith(label: 'renamed')));
    expect(identical(seen.last!.client, old), isTrue);

    await tester.pumpWidget(
      host(first.copyWith(agentsUrl: 'http://127.0.0.1:9200')),
    );
    await tester.pump();
    expect(find.text('http://127.0.0.1:9200'), findsOneWidget);
    expect(identical(seen.last!.client, old), isFalse);
    expect(old.status.value.state, ConsoleAgentsConnectionState.disposed);
    expect(h.liveClientCount, 1);

    // Another Dashboard (another Bearer) with the same agents URL, too.
    final before = seen.last!.client;
    await tester.pumpWidget(
      host(
        first
            .copyWith(agentsUrl: 'http://127.0.0.1:9200')
            .copyWith(dashboardUrl: 'http://127.0.0.1:9120'),
      ),
    );
    await tester.pump();
    expect(identical(seen.last!.client, before), isFalse);
    expect(h.liveClientCount, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(h.liveClientCount, 0);
  });

  // Review 1, finding 7.
  testWidgets('a thread opened as its list lets go keeps a live client', (
    tester,
  ) async {
    final h = hub();
    final previous = ConsoleAgentsHub.instance;
    ConsoleAgentsHub.instance = h;
    addTearDown(() => ConsoleAgentsHub.instance = previous);

    late BuildContext context;
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (c) {
            context = c;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    final list = h.acquire(_conn);
    final client = list.client;
    final thread = AgentThreadController.open(
      client,
      AgentSession.fromJson(_sessionJson)!,
    );
    // The push and the list's last release in the same frame (a dock tab
    // swap): the route builds only after it.
    final pushed = openAgentThread(context, thread);
    list.release();
    await tester.pump();
    await tester.pump();
    expect(
      client.status.value.state,
      isNot(ConsoleAgentsConnectionState.disposed),
    );
    expect(h.liveClientCount, 1);

    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    await pushed;
    expect(h.liveClientCount, 0);
    expect(client.status.value.state, ConsoleAgentsConnectionState.disposed);
  });

  // Review 1, finding 2, with the finding 1 fix: a connection that never
  // typed an agents URL is not told that «the URL» is wrong. Since the
  // bridge: a Dashboard the Bearer may reach and that has no agents plugin
  // offers the setup; one the Bearer may not reach only says no service
  // answers, and nothing is asked.
  testWidgets('without a typed agents URL, «Agentes del servidor» never '
      'says the URL is wrong', (tester) async {
    healthy = true;
    final es = StringsEs();
    final cases = <(SavedConnection, String)>[
      // https Dashboard: the bridge over its TLS; no plugin there.
      (
        _conn.copyWith(
          clearAgentsUrl: true,
          dashboardUrl: 'https://192.168.1.10:9119',
        ),
        'agents-plugin-missing',
      ),
      // http LAN Dashboard: the Bearer may not go there at all.
      (
        _conn.copyWith(
          clearAgentsUrl: true,
          dashboardUrl: 'http://192.168.1.10:9119',
        ),
        'agents-service-absent',
      ),
      // Loopback (an SSH tunnel's local port): the bridge through the
      // tunnel; nothing derived to 9131 (review 2, finding A).
      (
        _conn.copyWith(
          clearAgentsUrl: true,
          dashboardUrl: 'http://127.0.0.1:43127',
        ),
        'agents-plugin-missing',
      ),
      // A Tailscale http Dashboard with the tunnel down: not usable now,
      // and not the person's typing either.
      (
        _conn.copyWith(
          clearAgentsUrl: true,
          dashboardUrl: 'http://100.93.10.20:9119',
        ),
        'agents-service-absent',
      ),
    ];
    for (final (connection, key) in cases) {
      final h = hub();
      await tester.pumpWidget(
        _app(ServerAgentsEntryTile(connection: connection, hub: h)),
      );
      await tester.tap(find.byKey(const ValueKey('projects-server-agents')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(ValueKey(key)),
        findsOneWidget,
        reason: connection.dashboardUrl,
      );
      expect(find.text(es.acpBadEndpoint), findsNothing);
      expect(find.text(es.acpInsecurePath), findsNothing);
      expect(
        find.byKey(const ValueKey('agents-new-thread')),
        findsNothing,
        reason: 'no service: nothing to start',
      );
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      expect(h.liveClientCount, 0);
    }
    expect(bearerAsked, 0);
    expect(probes, 0, reason: 'no /v1/health: no derived port answered');
  });

  // Review 2, findings C and F: a typed URL the Bearer may not travel to now
  // (Tailscale off; or a LAN one saved before the editor refused them) says
  // that the agents are not available on this network, never that the URL
  // is wrong.
  testWidgets('a typed agents URL off the encrypted path says it is not '
      'available here, without a Bearer', (tester) async {
    healthy = true;
    final es = StringsEs();
    for (final url in const [
      'http://192.168.1.10:9131',
      'http://100.93.10.20:9131',
    ]) {
      final h = hub();
      await tester.pumpWidget(
        _app(
          ServerAgentsEntryTile(
            connection: _conn.copyWith(agentsUrl: url),
            hub: h,
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('projects-server-agents')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('agents-insecure-path')),
        findsOneWidget,
        reason: url,
      );
      expect(find.text(es.acpInsecurePath), findsOneWidget);
      expect(find.text(es.acpBadEndpoint), findsNothing);
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
    }
    expect(bearerAsked, 0);
    expect(probes, 0);
  });

  testWidgets('Tailscale back on: a pull to refresh reaches the service', (
    tester,
  ) async {
    // The ticket issuer asks the same question as the hub, right before
    // the Bearer.
    ConsoleAgentsTicketIssuer.overlayProbe = () async => tunnel;
    addTearDown(
      () => ConsoleAgentsTicketIssuer.overlayProbe = vpnInterfaceActive,
    );
    healthy = true;
    final h = hub();
    await tester.pumpWidget(
      _app(
        ServerAgentsEntryTile(
          connection: _conn.copyWith(agentsUrl: 'http://100.93.10.20:9131'),
          hub: h,
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('projects-server-agents')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('agents-insecure-path')), findsOneWidget);
    expect(probes, 0);

    tunnel = true;
    await tester.fling(
      find.byKey(const ValueKey('agents-insecure-path')),
      const Offset(0, 400),
      1000,
    );
    await tester.pumpAndSettle();
    expect(probes, 1);
    expect(bearerAsked, greaterThan(0), reason: 'it connected again');
    expect(find.byKey(const ValueKey('agents-insecure-path')), findsNothing);
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    expect(h.liveClientCount, 0);
  });

  // Review 2, finding E: a thread route disposed before it ever built (here
  // `removeRoute` in the frame of the push) never mounts the widget that
  // releases its lease.
  testWidgets('a thread route removed before its first frame still lets the '
      'client go', (tester) async {
    final h = hub();
    final previous = ConsoleAgentsHub.instance;
    ConsoleAgentsHub.instance = h;
    addTearDown(() => ConsoleAgentsHub.instance = previous);

    final pushedRoutes = <Route<dynamic>>[];
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        locale: const Locale('es'),
        theme: AppTheme.hermesRedDark,
        navigatorObservers: [_PushRecorder(pushedRoutes)],
        home: Builder(
          builder: (c) {
            context = c;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    final list = h.acquire(_conn);
    final client = list.client;
    final thread = AgentThreadController.open(
      client,
      AgentSession.fromJson(_sessionJson)!,
    );
    final pushed = openAgentThread(context, thread);
    final route = pushedRoutes.last;
    Navigator.of(context).removeRoute(route);
    list.release();
    await tester.pumpAndSettle();
    await pushed;
    expect(find.byType(AgentThreadScreen), findsNothing);
    expect(h.liveClientCount, 0);
    expect(client.status.value.state, ConsoleAgentsConnectionState.disposed);
  });

  // The same frame with `pushAndRemoveUntil`: the removed route is still
  // built once (it waits for the new route's transition), and lets go then.
  testWidgets('a thread route reset away in its first frame lets the client '
      'go once', (tester) async {
    final h = hub();
    final previous = ConsoleAgentsHub.instance;
    ConsoleAgentsHub.instance = h;
    addTearDown(() => ConsoleAgentsHub.instance = previous);

    late BuildContext context;
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (c) {
            context = c;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    final list = h.acquire(_conn);
    final client = list.client;
    final thread = AgentThreadController.open(
      client,
      AgentSession.fromJson(_sessionJson)!,
    );
    final pushed = openAgentThread(context, thread);
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute<void>(builder: (_) => const SizedBox.shrink()),
      (_) => false,
    );
    list.release();
    await tester.pumpAndSettle();
    await pushed;
    expect(tester.takeException(), isNull);
    expect(find.byType(AgentThreadScreen), findsNothing);
    expect(h.liveClientCount, 0);
    expect(client.status.value.state, ConsoleAgentsConnectionState.disposed);
  });

  testWidgets('a thread popped with its list gone: the client outlives the '
      'thread screen', (tester) async {
    final h = hub();
    final previous = ConsoleAgentsHub.instance;
    ConsoleAgentsHub.instance = h;
    addTearDown(() => ConsoleAgentsHub.instance = previous);

    late BuildContext context;
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (c) {
            context = c;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    final list = h.acquire(_conn);
    final client = list.client;
    final thread = AgentThreadController.open(
      client,
      AgentSession.fromJson(_sessionJson)!,
    );
    final pushed = openAgentThread(context, thread);
    await tester.pumpAndSettle();
    list.release();
    await tester.pump();
    expect(find.byType(AgentThreadScreen), findsOneWidget);

    // The pop has begun (`popped` completes now) and the screen animates
    // out: the client must still be there.
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byType(AgentThreadScreen), findsOneWidget);
    expect(
      client.status.value.state,
      isNot(ConsoleAgentsConnectionState.disposed),
    );
    await tester.pumpAndSettle();
    await pushed;
    expect(h.liveClientCount, 0);
    expect(client.status.value.state, ConsoleAgentsConnectionState.disposed);
  });

  // Review 1, finding 3: a read-only connection reads; it never starts an
  // agent session.
  testWidgets('read-only: «Agentes del servidor» and a project offer no new '
      'session', (tester) async {
    healthy = true;
    final h = hub();
    final readOnly = _conn.copyWith(readOnly: true);
    await tester.pumpWidget(
      _app(ServerAgentsEntryTile(connection: readOnly, hub: h)),
    );
    await tester.tap(find.byKey(const ValueKey('projects-server-agents')));
    await tester.pumpAndSettle();
    expect(find.byType(ServerAgentsScreen), findsOneWidget);
    expect(clients.last.readOnly, isTrue);
    expect(find.byKey(const ValueKey('agents-new-thread')), findsNothing);
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();

    final rw = hub();
    await tester.pumpWidget(
      _app(ServerAgentsEntryTile(connection: _conn, hub: rw)),
    );
    await tester.tap(find.byKey(const ValueKey('projects-server-agents')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('agents-new-thread')), findsOneWidget);
    // The app theme makes buttons round; the labelled one must hold its label.
    expect(
      tester
          .widget<FloatingActionButton>(
            find.byKey(const ValueKey('agents-new-thread')),
          )
          .shape,
      isA<StadiumBorder>(),
    );
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
  });

  group('the Dashboard bridge (plugin console-agents)', () {
    // An https Dashboard: no port 9131 is derived, the bridge is the only
    // way, over the Dashboard's own TLS.
    final dashboardOnly = _conn.copyWith(
      clearAgentsUrl: true,
      dashboardUrl: 'https://hermes.example.org',
    );

    testWidgets('no plugin: the row and the screen lead to Settings › Agents, '
        'which offers «Activar» and none of the sudo steps', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final h = hub();
      final es = StringsEs();
      await tester.pumpWidget(
        _app(ServerAgentsEntryTile(connection: dashboardOnly, hub: h)),
      );
      await tester.pumpAndSettle();
      expect(bridgeProbes, 1, reason: 'detected on its own');
      expect(find.text(es.agtActivateHint), findsOneWidget);
      expect(h.liveClientCount, 0);

      await tester.tap(find.byKey(const ValueKey('projects-server-agents')));
      await tester.pumpAndSettle();
      expect(bridgeProbes, 1, reason: 'the row’s answer serves the screen');
      expect(
        find.byKey(const ValueKey('agents-plugin-missing')),
        findsOneWidget,
      );
      expect(find.text(es.acpPluginMissing), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('agents-open-settings')));
      await tester.pumpAndSettle();
      expect(find.byType(AgentsSettingsScreen), findsOneWidget);
      expect(
        find.byKey(const ValueKey('agents-activate-card')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('agents-shared-server')), findsNothing);
      expect(find.byType(RemoteAccessSetupScreen), findsNothing);
      // No source was typed or built in: nothing can be installed.
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('agents-activate')))
            .onPressed,
        isNull,
      );
      expect(find.text(es.agtSourceMissing), findsOneWidget);
      expect(bearerAsked, 0);
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      expect(h.liveClientCount, 0);
    });

    testWidgets('a shared server without its service: Settings › Agents shows '
        'the exact setup steps and sends nothing', (tester) async {
      SharedPreferences.setMockInitialValues({});
      bridge = const ConsoleAgentsBridgeStatus(
        ConsoleAgentsBridgeState.noService,
        service: ConsoleAgentsBridgeService.notInstalled,
      );
      final h = hub();
      final es = StringsEs();
      await tester.pumpWidget(
        _app(ServerAgentsEntryTile(connection: dashboardOnly, hub: h)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('projects-server-agents')));
      await tester.pumpAndSettle();
      expect(bridgeProbes, 1, reason: 'the row’s answer serves the screen');

      await tester.tap(find.byKey(const ValueKey('agents-open-settings')));
      await tester.pumpAndSettle();
      expect(find.byType(AgentsSettingsScreen), findsOneWidget);
      expect(bridgeProbes, 1);
      await tester.tap(find.byKey(const ValueKey('agents-shared-server')));
      await tester.pumpAndSettle();
      expect(find.byType(RemoteAccessSetupScreen), findsOneWidget);
      expect(find.text(es.acpSetupRiskCode), findsOneWidget);
      expect(find.text(es.acpSetupRiskNoAuto), findsOneWidget);
      // The steps that need sudo are there, verbatim, one block per step in
      // ccode's order (bridgeContract.json at 68e52a2, DESPLIEGUE.md).
      Finder command(bool Function(String) test) => find.byWidgetPredicate(
        (w) => w is SelectableText && w.data != null && test(w.data!),
      );
      final blocks = <String, String>{
        'agents-setup-ptrace': ConsoleAgentsSetupCommands.ptrace,
        'agents-setup-service': ConsoleAgentsSetupCommands.service,
        'agents-setup-service-config': ConsoleAgentsSetupCommands.serviceConfig,
        'agents-setup-login': ConsoleAgentsSetupCommands.login,
        'agents-setup-unit': ConsoleAgentsSetupCommands.unit,
        'agents-setup-check': ConsoleAgentsSetupCommands.check,
        'agents-setup-plugin': ConsoleAgentsSetupCommands.plugin(),
        'agents-setup-update-service': ConsoleAgentsSetupCommands.updateService,
        'agents-setup-update': ConsoleAgentsSetupCommands.update(),
        'agents-setup-projects': ConsoleAgentsSetupCommands.project,
        'agents-setup-remove': ConsoleAgentsSetupCommands.remove,
      };
      var above = double.negativeInfinity;
      for (final MapEntry(key: key, value: text) in blocks.entries) {
        final block = find.byKey(ValueKey(key));
        expect(block, findsOneWidget, reason: key);
        expect(
          find.descendant(of: block, matching: command((c) => c == text)),
          findsOneWidget,
          reason: key,
        );
        final top = tester.getTopLeft(block).dy;
        expect(top, greaterThan(above), reason: '$key in order');
        above = top;
      }
      for (final note in [
        es.acpSetupStepPtraceNote,
        es.acpSetupStepServiceConfigNote,
        es.acpSetupStepLoginNote,
        es.acpSetupStepUnitNote,
        es.acpSetupStepCheckNote,
        es.acpSetupStepUpdateNote,
        es.acpSetupStepUpdatePlugin,
        es.acpSetupStepUpdateAfter,
        es.acpSetupRiskOutsideUnit,
      ]) {
        expect(find.text(note), findsOneWidget, reason: note);
      }
      const service = ConsoleAgentsSetupCommands.service;
      expect(service, contains('sudo useradd'));
      // DESPLIEGUE step 3: the unit runs the binary as root, so it is
      // installed only in a chain that checks its whole path first.
      const installBinary =
          'sh deploy/check-root-path.sh -d /usr/local/bin &&\n'
          '  sudo install -T -o root -g root -m 0755 target/release/console-agents '
          '/usr/local/bin/console-agents &&\n'
          '  sh deploy/check-root-path.sh -f /usr/local/bin/console-agents\n';
      expect(service, contains('\n$installBinary'));
      expect(
        '/usr/local/bin/console-agents'.allMatches(service),
        hasLength(2),
        reason: 'no install outside the chain',
      );
      expect(
        ConsoleAgentsSetupCommands.unit,
        endsWith('sudo systemctl enable --now console-agents'),
      );
      // DESPLIEGUE step 0: ptrace_scope is written only below 1 and only
      // when no sysctl file sets it; pasting the whole block never lowers a
      // stricter server and never reloads the other files. After the `fi`,
      // the files are listed again and the value read again.
      const ptraceGuard = r'''
if [ "$(cat /proc/sys/kernel/yama/ptrace_scope)" -lt 1 ]; then
  if grep -rs ptrace_scope /etc/sysctl.conf /etc/sysctl.d /run/sysctl.d /usr/local/lib/sysctl.d /usr/lib/sysctl.d | grep .; then
    echo 'The files above mention ptrace_scope: set 1 there (docs/DESPLIEGUE.md, step 0).'
  else
    echo 'kernel.yama.ptrace_scope = 1' | sudo tee /etc/sysctl.d/60-ptrace-scope.conf
    sudo sysctl -p /etc/sysctl.d/60-ptrace-scope.conf
  fi
fi
''';
      const ptrace = ConsoleAgentsSetupCommands.ptrace;
      expect(ptrace, startsWith(ptraceGuard));
      expect(
        ptrace.substring(ptraceGuard.length),
        'grep -rs ptrace_scope /etc/sysctl.conf /etc/sysctl.d /run/sysctl.d '
        '/usr/local/lib/sysctl.d /usr/lib/sysctl.d\n'
        'cat /proc/sys/kernel/yama/ptrace_scope',
      );
      // Writes and reloads exist only inside that guard.
      expect(ptrace, isNot(contains('sysctl --system')));
      for (final MapEntry(key: key, value: text) in blocks.entries) {
        if (key == 'agents-setup-ptrace') continue;
        expect(text, isNot(contains('sysctl')), reason: key);
        expect(text, isNot(contains('tee ')), reason: key);
      }
      // DESPLIEGUE condition 7, over every block: nothing runs as the
      // service account with the HOME the agents write, except the
      // root-owned `check`; always `env -i`, and from `/` in a subshell
      // where the block also uses paths relative to the checkout.
      for (final MapEntry(key: key, value: text) in blocks.entries) {
        expect(text, isNot(contains('-u console-agents -H')), reason: key);
        for (final line in text.replaceAll('\\\n', ' ').split('\n')) {
          if (!line.contains('sudo -u console-agents')) continue;
          expect(line, contains('env -i '), reason: line);
          if (line.contains('HOME=/var/lib/console-agents ')) {
            expect(
              line,
              contains('console-agents check --config'),
              reason: line,
            );
          }
        }
      }
      expect(service, isNot(contains('cd ')));
      const unit = ConsoleAgentsSetupCommands.unit;
      expect('cd /'.allMatches(unit), hasLength(1));
      expect(unit, startsWith('(cd / && sudo -u console-agents env -i '));
      expect(
        unit.indexOf('console-agents check --config'),
        lessThan(unit.indexOf('deploy/console-agents.service')),
      );
      // The sign-in: an empty HOME, made anew, from `/` in a subshell, and
      // only the credential file is copied.
      const login = ConsoleAgentsSetupCommands.login;
      expect(login, startsWith('(\n  cd /\n'));
      expect(
        login,
        endsWith('\n  sudo rm -r /var/lib/console-agents-login\n)'),
      );
      expect(
        login,
        contains(
          'sudo rm -rf /var/lib/console-agents-login\n'
          '  sudo install -d -o console-agents -g console-agents -m 0700 '
          '/var/lib/console-agents-login\n',
        ),
      );
      expect(
        login,
        contains('HOME=/var/lib/console-agents-login opencode auth login'),
      );
      expect(login, contains('/opencode/auth.json /var/lib/console-agents/'));
      // The checks the plugin's own trust depends on.
      for (final expected in [
        'cat /proc/sys/kernel/yama/ptrace_scope',
        "stat -c '%U %G %a' /run/console-agents   # root root 755",
        '/run/console-agents/main.pid   # root 644',
        'systemctl show -p MainPID --value console-agents',
        "the unix socket is this process' own",
        'SocketBindDeny=tcp:\$P',
      ]) {
        expect(ConsoleAgentsSetupCommands.check, contains(expected));
      }
      // DESPLIEGUE step 8: the health check through the bridge's own socket,
      // with its expected answer. Its URL is only the Host header curl sends
      // over the socket: the one URL the steps show, admitted here once and
      // nowhere else (ccode's bridge.test.ts does the same).
      const healthUrl = 'http://console-agents/v1/health';
      // With the person's own account (console-agents 2dc4561), and only
      // after the ownership checks: a health answer does not authenticate
      // the service.
      expect(
        ConsoleAgentsSetupCommands.healthCheck,
        'curl -s --unix-socket /run/console-agents/agents.sock '
        '$healthUrl',
      );
      const check = ConsoleAgentsSetupCommands.check;
      expect(
        check,
        contains(
          '\n${ConsoleAgentsSetupCommands.healthCheck}   # '
          '{"ok":true,"service":"console-agents"}\n',
        ),
      );
      expect(check, isNot(contains('sudo curl')));
      final health = check.indexOf(ConsoleAgentsSetupCommands.healthCheck);
      for (final before in [
        "stat -c '%U %G %a' /run/console-agents ",
        '/run/console-agents/main.pid   # root 644',
        'systemctl show -p MainPID --value console-agents',
        'systemctl show -p ExecStartPost,ExecReload,ExecStop,ExecStopPost '
            'console-agents   # only publish-main-pid',
        'systemctl show -p ExecStartPre console-agents   '
            '# /bin/sh first, then check',
        'sh deploy/check-root-path.sh -f /usr/local/bin/console-agents && '
            "echo 'root-only path'   # root-only path",
      ]) {
        expect(
          check.indexOf(before),
          allOf(greaterThan(0), lessThan(health)),
          reason: before,
        );
      }
      // DESPLIEGUE step 2: the service makes its own state folder; no root
      // command names a path inside its HOME.
      expect(service, isNot(contains('/var/lib/console-agents/state')));
      expect(
        service,
        contains(
          'sudo install -d -o console-agents -g console-agents -m 0700 '
          '/var/lib/console-agents\n',
        ),
      );
      // DESPLIEGUE step 7: systemd makes the socket folder; no step makes or
      // removes it by hand.
      for (final never in ['/run/console-agents', 'ActiveState', 'rm -']) {
        expect(unit, isNot(contains(never)), reason: never);
      }
      for (final MapEntry(key: key, value: text) in blocks.entries) {
        for (final line in text.split('\n')) {
          if (!RegExp(r'\b(install|rm|mkdir|chown|chmod) ').hasMatch(line)) {
            continue;
          }
          expect(
            RegExp(r'/run/console-agents(\s|$)').hasMatch(line),
            isFalse,
            reason: '$key: $line',
          );
        }
      }
      final everyBlock = blocks.values.join('\n');
      expect(healthUrl.allMatches(everyBlock), hasLength(1));
      expect(everyBlock.replaceAll(healthUrl, ''), isNot(contains('http')));
      // A project is cloned with neither the service HOME nor git settings.
      expect(find.text(es.acpSetupStepProjectsNote), findsOneWidget);
      for (final expected in [
        'cd /\n',
        'sudo -u console-agents env -i ',
        'HOME=/nonexistent GIT_CONFIG_GLOBAL=/dev/null',
        'git -c core.hooksPath=/dev/null clone --template= ',
        '<repo-url> /srv/console-agents/projects/',
      ]) {
        expect(ConsoleAgentsSetupCommands.project, contains(expected));
      }
      // The service update is its own block (never step 1 again: it
      // overwrites config.toml; step 3's `enable --now` restarts nothing).
      // DESPLIEGUE «Actualizar una instalación»: one chain from stop to
      // start, then the running process is compared with the new binary.
      const updateService = ConsoleAgentsSetupCommands.updateService;
      expect(
        updateService,
        'cargo build --release &&\n'
        '  sudo systemctl stop console-agents &&\n'
        '  sh deploy/check-root-path.sh -d /usr/local/bin &&\n'
        '  sudo install -T -o root -g root -m 0755 target/release/console-agents '
        '/usr/local/bin/console-agents &&\n'
        '  sh deploy/check-root-path.sh -f /usr/local/bin/console-agents &&\n'
        '  sudo install -T -o root -g root -m 0644 deploy/console-agents.service '
        '/etc/systemd/system/console-agents.service &&\n'
        '  sudo systemctl daemon-reload &&\n'
        '  sudo systemctl start console-agents\n'
        'pid=\$(systemctl show -p MainPID --value console-agents)\n'
        'sudo cmp "/proc/\$pid/exe" target/release/console-agents && '
        'echo "process \$pid runs the new binary"',
      );
      // A root copy never writes inside a folder left at its destination.
      for (final line in blocks.values.expand((b) => b.split('\n'))) {
        if (!RegExp(r'\bsudo install\b').hasMatch(line)) continue;
        if (line.contains(' -d ')) continue;
        expect(line, contains(' -T '), reason: line);
      }
      // Its install lines are the ones of steps 1 and 3.
      expect(updateService, contains(installBinary.trimRight()));
      expect(
        updateService,
        contains(
          unit
              .split('\n')
              .singleWhere((l) => l.contains('deploy/console-agents.service')),
        ),
      );
      for (final never in [
        'config',
        '/run/console-agents',
        'useradd',
        'install -d',
        'enable',
        'restart',
      ]) {
        expect(updateService, isNot(contains(never)), reason: never);
      }
      // No block leaves the pasting shell in `/`: the checkout-relative
      // paths of the other blocks would stop working.
      for (final MapEntry(key: key, value: text) in blocks.entries) {
        expect(
          text.split('\n').where((l) => l.startsWith('cd ')),
          isEmpty,
          reason: key,
        );
      }
      const project = ConsoleAgentsSetupCommands.project;
      expect(project, startsWith('(\n  cd /\n'));
      expect(project, endsWith('\n)'));
      // `listen = []` is a top-level key: above `[auth]`.
      const config = ConsoleAgentsSetupCommands.serviceConfig;
      expect(
        config.indexOf('\nlisten = []\n'),
        allOf(greaterThan(0), lessThan(config.indexOf('\n[auth]\n'))),
      );
      // The journal is read with sudo: other accounts may see nothing.
      expect(
        ConsoleAgentsSetupCommands.check,
        contains('\nsudo journalctl -u console-agents '),
      );
      // No published release: placeholders, and no install action. The
      // update pins the plugin with --force (PLUGIN.md §3.2).
      expect(consoleAgentsPluginRelease, isNull);
      expect(
        ConsoleAgentsSetupCommands.plugin(),
        'hermes plugins install "<repo-git-url>#plugin/console-agents" '
        '--ref <40-hex-commit> --no-enable\n'
        'hermes plugins enable console-agents',
      );
      expect(
        ConsoleAgentsSetupCommands.update(),
        'hermes plugins install "<repo-git-url>#plugin/console-agents" '
        '--ref <40-hex-commit> --force',
      );
      final release = ConsoleAgentsPluginRelease(
        gitUrl: 'https://forge.invalid/console-agents.git',
        subdirectory: 'plugin/console-agents',
        commit: 'a' * 40,
      );
      expect(
        ConsoleAgentsSetupCommands.update(release),
        'hermes plugins install '
        '"https://forge.invalid/console-agents.git#plugin/console-agents" '
        '--ref ${'a' * 40} --force',
      );
      expect(
        find.byKey(const ValueKey('agents-setup-no-install')),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate(
          (w) => w is Text && (w.data ?? '').contains('http'),
        ),
        findsNothing,
        reason: 'no URL is made up',
      );
      expect(command((c) => c.contains('http')), findsOneWidget);
      expect(
        command((c) => c.replaceAll(healthUrl, '').contains('http')),
        findsNothing,
      );
      expect(bridgeProbes, 1, reason: 'reading the steps asks nothing');
      expect(bearerAsked, 0);

      // The service is up meanwhile; «Check again» asks once more.
      bridge = const ConsoleAgentsBridgeStatus(
        ConsoleAgentsBridgeState.ready,
        service: ConsoleAgentsBridgeService.ready,
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('agents-setup-check-again')),
      );
      await tester.tap(find.byKey(const ValueKey('agents-setup-check-again')));
      await tester.pumpAndSettle();
      expect(bridgeProbes, 2);
      expect(find.byType(RemoteAccessSetupScreen), findsNothing);
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      expect(find.byType(AgentsSettingsScreen), findsNothing);
      expect(
        find.byKey(const ValueKey('agents-service-unavailable')),
        findsNothing,
      );
      expect(find.byType(AgentSessionsList), findsOneWidget);
      // The client went for its ticket through the bridge, and stopped at
      // the missing Bearer this test gives it.
      expect(bearerAsked, greaterThan(0));
      expect(
        clients.last.endpoint?.display,
        'https://hermes.example.org/api/plugins/console-agents',
      );
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      expect(h.liveClientCount, 0);
    });

    testWidgets('plugin without its service: which state, translated; the '
        'plugin’s English detail never shows', (tester) async {
      final es = StringsEs();
      for (final (status, text) in [
        (
          const ConsoleAgentsBridgeStatus(
            ConsoleAgentsBridgeState.noService,
            service: ConsoleAgentsBridgeService.notRunning,
          ),
          es.acpBridgeNotRunning,
        ),
        (
          const ConsoleAgentsBridgeStatus(
            ConsoleAgentsBridgeState.noService,
            service: ConsoleAgentsBridgeService.untrusted,
          ),
          es.acpBridgeUntrusted,
        ),
        (
          const ConsoleAgentsBridgeStatus(
            ConsoleAgentsBridgeState.noService,
            service: ConsoleAgentsBridgeService.ready,
            websocket: false,
          ),
          es.acpBridgeNoWebSocket,
        ),
        (
          const ConsoleAgentsBridgeStatus(
            ConsoleAgentsBridgeState.noService,
            service: ConsoleAgentsBridgeService.unknown,
          ),
          es.acpBridgeServiceUnknown,
        ),
      ]) {
        bridge = status;
        final h = hub();
        await tester.pumpWidget(
          _app(ServerAgentsEntryTile(connection: dashboardOnly, hub: h)),
        );
        await tester.pumpAndSettle();
        expect(find.text(text), findsOneWidget, reason: 'row: $status');
        await tester.tap(find.byKey(const ValueKey('projects-server-agents')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('agents-service-unavailable')),
          findsOneWidget,
        );
        expect(find.text(text), findsOneWidget, reason: 'screen: $status');
        expect(find.textContaining('detail'), findsNothing);
        tester.state<NavigatorState>(find.byType(Navigator)).pop();
        await tester.pumpAndSettle();
      }
      expect(probes, 0, reason: 'never the derived port after ready:false');
      expect(
        clients.every((c) => c.endpoint == null),
        isTrue,
        reason: 'no client went for a ticket',
      );
    });

    testWidgets('ready: the row says it goes through the Dashboard', (
      tester,
    ) async {
      bridge = const ConsoleAgentsBridgeStatus(
        ConsoleAgentsBridgeState.ready,
        service: ConsoleAgentsBridgeService.ready,
      );
      final h = hub();
      await tester.pumpWidget(
        _app(ServerAgentsEntryTile(connection: dashboardOnly, hub: h)),
      );
      await tester.pumpAndSettle();
      expect(find.text(StringsEs().acpViaDashboard), findsOneWidget);
      expect(h.liveClientCount, 0);
    });

    test('the bridge and setup texts exist in every language and keep the '
        'placeholders the commands use', () {
      expect(Strings.supportedLocales, hasLength(9));
      for (final locale in Strings.supportedLocales) {
        final s = lookupStrings(locale);
        final all = [
          s.acpServiceUnavailable,
          s.acpPluginMissing,
          s.acpBridgeNotInstalled,
          s.acpBridgeNotRunning,
          s.acpBridgeUntrusted,
          s.acpBridgeUnhealthy,
          s.acpBridgeTimeout,
          s.acpBridgeUnsupportedPlatform,
          s.acpBridgeNoWebSocket,
          s.acpBridgeServiceUnknown,
          s.acpSetupTitle,
          s.acpSetupWhat,
          s.acpSetupRisksTitle,
          s.acpSetupRiskCode,
          s.acpSetupRiskIdentity,
          s.acpSetupRiskSudo,
          s.acpSetupRiskNoAuto,
          s.acpSetupStepService,
          s.acpSetupStepServiceNote,
          s.acpSetupStepServiceConfig,
          s.acpSetupStepPlugin,
          s.acpSetupStepPluginNote,
          s.acpSetupStepCheck,
          s.acpSetupStepProjects,
          s.acpSetupStepProjectsNote,
          s.acpSetupRemove,
          s.acpSetupNoInstall,
          s.acpSetupCheckAgain,
          s.acpSetupCopied,
          s.acpViaDashboard,
          s.acpSetupRiskOutsideUnit,
          s.acpSetupStepPtrace,
          s.acpSetupStepPtraceNote,
          s.acpSetupStepServiceConfigNote,
          s.acpSetupStepLogin,
          s.acpSetupStepLoginNote,
          s.acpSetupStepUnit,
          s.acpSetupStepUnitNote,
          s.acpSetupStepCheckNote,
          s.acpSetupStepUpdate,
          s.acpSetupStepUpdateNote,
          s.acpSetupStepUpdatePlugin,
          s.acpSetupStepUpdateAfter,
        ];
        expect(
          all.every((t) => t.trim().isNotEmpty),
          isTrue,
          reason: '$locale',
        );
        expect(s.acpPluginMissing, contains('console-agents'));
        expect(s.acpSetupRiskSudo, contains('sudo'));
        expect(s.acpSetupStepService, contains('sudo'));
        expect(
          s.acpSetupStepServiceConfig,
          contains('/etc/console-agents/config.toml'),
        );
        expect(ConsoleAgentsSetupCommands.plugin(), contains('<repo-git-url>'));
        expect(s.acpSetupStepPluginNote, contains('<repo-git-url>'));
        expect(s.acpSetupStepPluginNote, contains('<40-hex-commit>'));
        expect(s.acpBridgeNoWebSocket, contains('plugins.isolation: host'));
        expect(s.acpSetupStepProjectsNote, contains('<repo-url>'));
        expect(s.acpSetupStepProjectsNote, isNot(contains('http')));
        expect(s.acpBridgeUntrusted, contains('main.pid'));
        // The technical tokens stay literal in every language (DESPLIEGUE
        // §0, condition 7, PLUGIN.md §3.1–§3.2).
        expect(
          all.where((t) => t.contains('http')),
          isEmpty,
          reason: '$locale: no URL in a text',
        );
        for (final (text, tokens) in [
          (
            s.acpSetupStepPtraceNote,
            ['60-ptrace-scope.conf', 'sudo sysctl -p', '/etc/sysctl.d'],
          ),
          (s.acpSetupStepLoginNote, ['env -i', 'sudo -u console-agents -H']),
          (s.acpSetupRiskOutsideUnit, ['sudo -u console-agents -H', 'git']),
          (
            s.acpSetupStepServiceConfigNote,
            ['hermes_url', 'hermes_user', 'localhost', 'listen = []'],
          ),
          (
            s.acpSetupStepUnitNote,
            [
              'main.pid',
              'PrivatePIDs=',
              'untrusted',
              '/usr/local/bin/console-agents',
              '/run/console-agents',
              'docs/DESPLIEGUE.md',
              'no es solo de root',
            ],
          ),
          (s.acpSetupStepCheckNote, ['is served by another process', '#']),
          (
            s.acpSetupStepUpdateNote,
            [
              '/etc/console-agents/config.toml',
              'NO es solo de root',
              'sudo systemctl disable console-agents',
              'sudo systemctl enable console-agents',
              'enable --now',
              'SocketBindDeny=',
              'deploy/console-agents.service',
            ],
          ),
          (s.acpSetupStepUpdatePlugin, ['hermes plugins update']),
          (s.acpSetupStepUpdateAfter, ['main.pid']),
          (s.acpSetupStepPluginNote, ['6']),
          (s.acpBridgeUntrusted, ['deploy/', 'PrivatePIDs=']),
        ]) {
          for (final token in tokens) {
            expect(text, contains(token), reason: '$locale: $token');
          }
        }
      }
    });

    testWidgets('a typed agents URL wins: the bridge is never asked', (
      tester,
    ) async {
      healthy = true;
      bridge = const ConsoleAgentsBridgeStatus(
        ConsoleAgentsBridgeState.ready,
        service: ConsoleAgentsBridgeService.ready,
      );
      final h = hub();
      await tester.pumpWidget(
        _app(
          ServerAgentsEntryTile(
            connection: dashboardOnly.copyWith(
              agentsUrl: 'http://127.0.0.1:9131',
            ),
            hub: h,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('projects-server-agents')));
      await tester.pumpAndSettle();
      expect(bridgeProbes, 0);
      expect(probes, greaterThan(0));
      expect(find.text(StringsEs().acpViaDashboard), findsNothing);
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
    });
  });
}

class _PushRecorder extends NavigatorObserver {
  _PushRecorder(this.routes);
  final List<Route<dynamic>> routes;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      routes.add(route);
}
