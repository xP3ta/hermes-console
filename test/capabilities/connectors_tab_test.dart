// «Conectores» (owner, 28 nov: «replica la app oficial», «que me detecte el
// GitHub, que me deje seleccionar un repo y ver sus PR y sus Issues»; then
// «conectores debe ir separado como hace la app oficial»): its own page,
// apart from Extensions' MCP tab, with Desktop's grouping, filter and
// search; one GitHub card with the server's `gh` and the Nous app; the
// one-time-code sign-in; the repositories and their Issues and pull
// requests; an older plugin's one line; no MCP server; and every entry
// (the menu, Ajustes, Hilos ⋯ → Conexiones) landing on the same page.
//
// HILOS_SHOTS=1 writes /var/tmp/hilos-impl-android/conectores-*.png and
// sep-*.png (the menu entry, «Conectores», the MCP tab).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/screen_read_timing.dart';
import 'package:hermes_android/core/capabilities/capabilities_screen.dart';
import 'package:hermes_android/core/capabilities/connector_forge_screen.dart';
import 'package:hermes_android/core/capabilities/connector_logo.dart';
import 'package:hermes_android/core/capabilities/connector_vendor_icon.dart';
import 'package:hermes_android/core/capabilities/connectors_model.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_connections_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_repos_view.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/screens/settings_screen.dart';
import 'package:hermes_android/core/services/shared_gateway_pool.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart'
    show TuiGatewayClient, TuiGatewayRpcError;
import 'package:hermes_android/core/settings/settings_sections.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/connector_brand_glyphs.dart';
import 'package:hermes_android/core/widgets/hermes_drawer.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/core/widgets/provider_logo.dart'
    show parseSvgPathData;

import '../console_agents/support/fake_console_agents_server.dart';
import '../console_agents/support/hilos_redesign_support.dart'
    show loadAppFonts, shoot, shotsWanted;
import '../console_agents/support/work_fake_client.dart';
import '../support/nav_harness.dart';
import 'capabilities_fakes.dart';

// ── fixtures ────────────────────────────────────────────────────────────────

/// The Nous apps of the server: GitHub (not connected), Notion (connected),
/// Linear (expired), Slack (turned off by the owner).
final List<(String, Map<String, dynamic>)> _rpcCalls = [];

Future<Map<String, dynamic>> _hosted(
  String method,
  Map<String, dynamic> params,
) async {
  _rpcCalls.add((method, params));
  switch (method) {
    case 'connectors.connect':
      return {'op_id': 'op1', 'seq': 1, 'settled': true};
    case 'connectors.list':
      return {
        'available': true,
        'connectors': [
          {'connector': 'github', 'connected': false, 'enabled': true},
          {'connector': 'notion', 'connected': true, 'enabled': true},
          {
            'connector': 'linear',
            'connected': true,
            'enabled': true,
            'connection_status': 'expired',
          },
          {'connector': 'slack', 'connected': false, 'enabled': false},
          {'connector': 'gmail', 'connected': false, 'enabled': true},
        ],
      };
    case 'connectors.catalog':
      return {
        'connectors': [
          {'slug': 'github', 'name': 'GitHub', 'description': 'Code'},
          {'slug': 'notion', 'name': 'Notion', 'description': 'Docs'},
          {'slug': 'linear', 'name': 'Linear', 'description': 'Issues'},
          {'slug': 'slack', 'name': 'Slack', 'description': 'Chat'},
          {'slug': 'gmail', 'name': 'Gmail', 'description': 'Mail'},
        ],
      };
    case 'connectors.accounts':
      return {'accounts': <Object>[]};
  }
  throw TuiGatewayRpcError(method, 'nope', code: -32601);
}

ScriptedRest _server() => populatedServer()
  ..gets['mcp/catalog'] = {
    'entries': [
      {
        'name': 'filesystem',
        'description': 'Files of a folder',
        'transport': 'stdio',
        'command': 'npx',
      },
    ],
  };

List<String> _features({bool repos = true}) => [
  ...FakeConsoleAgentsServer.allFeatures,
  if (repos) 'repos',
];

void _gh(FakeWork env, {required bool signedIn, String user = 'ana'}) {
  env.client.answers['forges.status'] = (p) => p['source'] == 'github'
      ? {
          'installed': true,
          'signed_in': signedIn,
          'user': signedIn ? user : null,
        }
      : {'installed': false, 'signed_in': false, 'user': null};
}

void _repos(FakeWork env) {
  env.client.answers['repos.list'] = (_) => {
    'repos': [
      {
        'name_with_owner': 'acme/tienda',
        'description': 'La tienda en línea',
        'private': true,
        'updated_at': 1795790000,
        'forge': 'github',
        'url': 'https://github.com/acme/tienda',
      },
      {
        'name_with_owner': 'acme/web',
        'description': 'La web pública',
        'private': false,
        'updated_at': 1795700000,
        'forge': 'github',
        'url': 'https://github.com/acme/web',
      },
    ],
    'more': false,
  };
}

const String _testSvg =
    '<svg viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg">'
    '<rect width="24" height="24" rx="4" fill="#4A154B"/>'
    '<path d="M6 6h12v12H6z" fill="#ffffff"/></svg>';

Future<String?> _fetchIcon(Uri uri) async {
  final slug = uri.pathSegments.last;
  // Screenshots use the vendor marks fetched beforehand, when there are.
  final real = File('/tmp/cmpz/$slug.svg');
  if (shotsWanted && real.existsSync()) return real.readAsStringSync();
  return slug == 'slack' ? _testSvg : null;
}

Future<FakeWork> _pump(
  WidgetTester tester, {
  bool signedIn = true,
  bool repos = true,
  bool readOnly = false,
  Size size = const Size(390, 1600),
}) async {
  tester.view.physicalSize = size * 3;
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final env = FakeWork(
    features: _features(repos: repos),
    readOnly: readOnly,
  );
  _gh(env, signedIn: signedIn);
  _repos(env);
  await tester.pumpWidget(
    _app(
      RepaintBoundary(
        child: CapabilitiesScreen(
          repository: repoOf(_server(), rpc: _hosted),
          readOnly: readOnly,
          connectorsOnly: true,
          searchDebounce: Duration.zero,
          connection: env.connection,
          workHub: env.hub,
        ),
      ),
    ),
  );
  await settle(tester);
  await settle(tester);
  return env;
}

Finder _card(String key) => find.byKey(ValueKey(key));

/// [workApp]; for screenshots the chips' label (a theme style with no
/// family: the phone's system font on a device, boxes in a test) is drawn
/// in the app's Inter.
Widget _app(Widget home) {
  if (!shotsWanted) return workApp(home);
  final base = AppTheme.hermesRedDark;
  final chips = base.chipTheme;
  return MaterialApp(
    localizationsDelegates: Strings.localizationsDelegates,
    supportedLocales: Strings.supportedLocales,
    locale: const Locale('es'),
    theme: base.copyWith(
      chipTheme: chips.copyWith(
        labelStyle: chips.labelStyle?.copyWith(fontFamily: 'Inter'),
        secondaryLabelStyle: chips.secondaryLabelStyle?.copyWith(
          fontFamily: 'Inter',
        ),
      ),
    ),
    home: home,
  );
}

/// A real hub was built (its Dashboard and gateway point nowhere): close
/// its sockets and let every retry and linger timer run out.
Future<void> _closeHub(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  WorkFeed.disposeShared();
  SharedGatewayPool.instance.disconnectIdle();
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(seconds: 30));
    SharedGatewayPool.instance.disconnectIdle();
  }
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() {
    debugForgetVendorIcons();
    debugConnectorIconFetch = _fetchIcon;
    workLoginPoll = const Duration(seconds: 30);
  });
  tearDown(() => debugConnectorIconFetch = null);

  group('Desktop derive', () {
    List<ConnectorCard> cards() => deriveCards(
      hosted: const [
        HostedConnectorInput(slug: 'notion', connected: true, enabled: true),
        HostedConnectorInput(slug: 'gmail', connected: false, enabled: true),
        HostedConnectorInput(
          slug: 'linear',
          connected: true,
          enabled: true,
          connectionStatus: 'failed',
        ),
        HostedConnectorInput(slug: 'slack', connected: false, enabled: false),
      ],
      local: const [
        LocalServerInput(
          name: 'docs',
          enabled: true,
          status: LocalServerStatus.ok,
          toolsTotal: 4,
        ),
      ],
      bundled: const [BundledEntryInput(name: 'filesystem', needsEnv: false)],
    );

    test('groups in Desktop order, broken first, with counts', () {
      final page = derivePage(cards(), const ConnectorsFilter());
      expect(page.groups.map((g) => g.id), [
        ConnectorGroupId.connected,
        ConnectorGroupId.local,
        ConnectorGroupId.available,
        ConnectorGroupId.off,
      ]);
      // A broken connection leads its group, and the note says so.
      expect(page.groups.first.cards.map((c) => c.slug), ['linear', 'notion']);
      expect(showsAttentionFirst(page.groups.first), isTrue);
      expect(page.segments.map((s) => (s.id, s.count)), [
        (ConnectorSegmentId.all, 6),
        (ConnectorSegmentId.connected, 2),
        (ConnectorSegmentId.local, 1),
        (ConnectorSegmentId.available, 2),
        (ConnectorSegmentId.off, 1),
      ]);
      final linear = page.groups.first.cards.first;
      expect(linear.verb, ConnectorVerb.tryAgain);
      expect(linear.reason?.key, ConnectorReasonKey.reconnect);
      final slack = page.groups.last.cards.single;
      expect(slack.stateWord, ConnectorStateWord.offForYou);
      expect(slack.verb, ConnectorVerb.turnBackOn);
      final docs = page.groups[1].cards.single;
      expect(docs.fact?.key, ConnectorFactKey.tools);
      expect(connectorKindOf(docs), ConnectorKind.custom);
    });

    test('a search keeps the segment and counts what it hides', () {
      final page = derivePage(
        cards(),
        const ConnectorsFilter(
          query: 'li',
          segment: ConnectorSegmentId.available,
        ),
      );
      // «li» matches Linear only, which is not available: Desktop falls
      // back to every match.
      expect(page.segment, ConnectorSegmentId.all);
      expect(page.groups.single.cards.single.slug, 'linear');
      final narrow = derivePage(
        cards(),
        const ConnectorsFilter(query: 'a', segment: ConnectorSegmentId.off),
      );
      expect(narrow.groups.single.cards.map((c) => c.slug), ['slack']);
      expect(narrow.hiddenMatches, greaterThan(0));
    });

    test('GitHub is one card: the server\'s gh and the Nous app', () {
      ConnectorCard github({
        required bool signedIn,
        bool hostedConnected = false,
      }) => deriveCards(
        hosted: [
          HostedConnectorInput(
            slug: 'github',
            connected: hostedConnected,
            enabled: true,
          ),
        ],
        forges: [
          ForgeInput(
            source: 'github',
            installed: true,
            signedIn: signedIn,
            user: signedIn ? 'ana' : null,
          ),
        ],
      ).single;

      final local = github(signedIn: true);
      expect(local.residency, ConnectorResidency.local);
      expect(groupIdOf(local), ConnectorGroupId.local);
      expect(twinPillOf(local), ConnectorTwin.hostedTwin);
      expect(local.stateWord, ConnectorStateWord.connected);
      expect(connectorKindOf(local), ConnectorKind.forge);

      // Signed out, «Conectar» is the server's one-time code, not Nous.
      final out = github(signedIn: false);
      expect(out.residency, ConnectorResidency.local);
      expect(out.verb, ConnectorVerb.connect);
      expect(out.forge, isNotNull);

      final both = github(signedIn: true, hostedConnected: true);
      expect(both.residency, ConnectorResidency.hosted);
      expect(twinPillOf(both), ConnectorTwin.alsoLocal);
    });
  });

  group('marks', () {
    test('Desktop\'s brand table resolves every spelling', () {
      expect(connectorBrandSlug('github'), 'github');
      expect(connectorBrandSlug('Google Calendar'), 'googlecalendar');
      expect(connectorBrandSlug('unreal_engine'), 'unrealengine');
      expect(connectorBrandSlug('github-mcp'), 'github');
      expect(connectorBrandSlug('slack'), isNull);
      expect(connectorBrandSlug('docs'), isNull);
    });

    test('the added glyphs are recorded and draw inside 24×24', () {
      for (final MapEntry(key: slug, value: data)
          in connectorBrandGlyphPaths.entries) {
        final bounds = parseSvgPathData(data).getBounds();
        expect(bounds.left, greaterThanOrEqualTo(-0.5), reason: slug);
        expect(bounds.right, lessThanOrEqualTo(24.5), reason: slug);
      }
      final provenance = File('ASSET_PROVENANCE.md').readAsStringSync();
      expect(
        provenance,
        contains('lib/core/widgets/connector_brand_glyphs.dart'),
      );
      for (final slug in connectorBrandGlyphPaths.keys) {
        expect(provenance, contains('`$slug`'), reason: slug);
      }
      final reuse = File('REUSE.toml').readAsStringSync();
      expect(
        reuse,
        contains('path = "lib/core/widgets/connector_brand_glyphs.dart"'),
      );
    });

    test('the vendor icon is read only from Desktop\'s host, by slug', () {
      expect(
        connectorIconUrl('slack').toString(),
        'https://logos.composio.dev/api/slack',
      );
      expect(connectorIconUrl('../etc'), isNull);
      expect(connectorIconUrl('a b'), isNull);
      expect(VendorIcon.tryParse(_testSvg), isNotNull);
      // What it cannot draw faithfully is a monogram, never a guess.
      expect(
        VendorIcon.tryParse(
          '<svg viewBox="0 0 1 1"><image href="x.png"/></svg>',
        ),
        isNull,
      );
      expect(
        VendorIcon.tryParse(
          '<svg viewBox="0 0 1 1"><path d="M0 0h1v1z" style="fill:red"/></svg>',
        ),
        isNull,
      );
    });
  });

  group('the page', () {
    testWidgets('groups, filter with counts and search, as Desktop', (
      tester,
    ) async {
      await _pump(tester);
      expect(find.text('Conectores'), findsWidgets);
      // v2 (aprobado/v2/02): grouped by state, not by Desktop's groups.
      for (final group in ['attention', 'connected', 'available']) {
        expect(_card('conn-group-$group'), findsOneWidget, reason: group);
      }
      expect(_card('conn-seg-all'), findsOneWidget);
      // The server's own GitHub; its MCP servers and catalog are not here.
      expect(find.text('En este equipo'), findsOneWidget);
      expect(find.text('docs'), findsNothing);
      expect(find.text('filesystem'), findsNothing);
      expect(_card('exu-tab-mcp'), findsNothing);
      // «Añadir el tuyo» is MCP's (its «+»), not this page's.
      expect(_card('conn-add-own'), findsNothing);
      expect(_card('exu-add'), findsNothing);
      // Notion's own mark, Slack's vendor icon (managed, no bundled glyph),
      // a monogram for the rest.
      expect(_card('connector-brand-notion'), findsOneWidget);
      expect(_card('connector-vendor-slack'), findsOneWidget);
      // v2: the mock's short words.
      expect(find.text('Desactivado'), findsOneWidget);
      expect(find.text('Activar'), findsOneWidget);
      expect(find.text('Reconectar'), findsOneWidget);
      expect(find.text('Caducado'), findsOneWidget);
      await shoot(tester, find.byType(CapabilitiesScreen), 'conectores-lista');
      await shoot(tester, find.byType(CapabilitiesScreen), 'sep-conectores');

      final hint = tester.widget<TextField>(
        find.byKey(const ValueKey('cph-search')),
      );
      expect(hint.decoration?.hintText, startsWith('Buscar entre '));
      await tester.enterText(find.byKey(const ValueKey('cph-search')), 'noti');
      await settle(tester);
      expect(_card('cph-account-notion'), findsOneWidget);
      expect(_card('cph-account-linear'), findsNothing);

      await tester.enterText(find.byKey(const ValueKey('cph-search')), '');
      await settle(tester);
      // v2: «Conectados» instead of Desktop's «Desactivados» segment.
      await tester.ensureVisible(_card('conn-seg-connected'));
      await tester.pump();
      await tester.tap(_card('conn-seg-connected'));
      await settle(tester);
      expect(_card('cph-account-notion'), findsOneWidget);
      expect(_card('cph-account-slack'), findsNothing);
      await endWork(tester);
    });

    testWidgets('«Conectar» of a Nous app only after the owner says yes', (
      tester,
    ) async {
      _rpcCalls.clear();
      await _pump(tester);
      int connects() =>
          _rpcCalls.where((c) => c.$1 == 'connectors.connect').length;
      await tester.ensureVisible(_card('conn-verb-gmail'));
      await tester.tap(_card('conn-verb-gmail'));
      await settle(tester);
      expect(find.text('Cancelar'), findsOneWidget);
      await tester.tap(find.text('Cancelar'));
      await settle(tester);
      expect(connects(), 0);
      await tester.tap(_card('conn-verb-gmail'));
      await settle(tester);
      await tester.tap(find.text('Conectar').last);
      await settle(tester);
      expect(connects(), 1);
      final sent = _rpcCalls.firstWhere((c) => c.$1 == 'connectors.connect');
      expect(sent.$2['connectors'], ['gmail']);
      await endWork(tester);
    });

    testWidgets('GitHub detected on its own: «ana · servidor», one card', (
      tester,
    ) async {
      await _pump(tester);
      // v2: the account and where it runs; no twin pill on a one-line row.
      expect(find.text('ana · servidor'), findsOneWidget);
      expect(_card('conn-card-github'), findsOneWidget);
      expect(_card('cph-account-github'), findsNothing);
      expect(_card('conn-twin-github'), findsNothing);
      expect(_card('conn-verb-github'), findsNothing);
      await endWork(tester);
    });

    testWidgets('not signed in: «Conectar» is the one-time code', (
      tester,
    ) async {
      final env = await _pump(tester, signedIn: false);
      await tester.ensureVisible(_card('conn-verb-github'));
      await tester.tap(_card('conn-verb-github'));
      await settle(tester);
      expect(find.text('ABCD-1234'), findsOneWidget);
      expect(env.client.sent('forges.login').single['source'], 'github');
      // Nothing went to Nous.
      await tester.tap(find.byKey(const ValueKey('work-login-close')));
      await settle(tester);
      await endWork(tester);
    });

    testWidgets('repositories → a repository → its Issues and PRs', (
      tester,
    ) async {
      final env = await _pump(tester);
      await tester.ensureVisible(_card('conn-card-github'));
      await tester.tap(_card('conn-card-github'));
      await settle(tester);
      expect(find.byType(ConnectorForgeScreen), findsOneWidget);
      // v2: the account's row says «ana» and «Conectado» apart.
      expect(find.text('ana'), findsWidgets);
      expect(find.text('Conectado'), findsWidgets);
      expect(_card('conn-repo-acme/tienda'), findsOneWidget);
      expect(find.text('Buscar entre 2 repositorios'), findsOneWidget);
      expect(env.client.sent('repos.list').single, {'source': 'github'});
      await shoot(
        tester,
        find.byType(ConnectorForgeScreen),
        'conectores-repos',
      );

      await tester.enterText(_card('conn-repos-search'), 'web');
      await settle(tester);
      expect(_card('conn-repo-acme/tienda'), findsNothing);
      await tester.enterText(_card('conn-repos-search'), '');
      await settle(tester);

      await tester.tap(_card('conn-repo-acme/tienda'));
      await settle(tester);
      expect(find.byType(WorkRepoScreen), findsOneWidget);
      expect(_card('work-forge-item-41'), findsOneWidget);
      // v2: both lists are read at once (the segmented control counts them).
      final asked = env.client.sent('issues.list').first;
      expect(asked['repo'], 'acme/tienda');
      expect(asked.containsKey('folder'), isFalse);
      expect(asked['kind'], 'issues');
      await shoot(tester, find.byType(WorkRepoScreen), 'conectores-issues');

      await tester.tap(_card('conn-repo-tab-prs'));
      await settle(tester);
      expect(env.client.sent('issues.list').last['kind'], 'prs');
      expect(_card('work-forge-item-41'), findsOneWidget);
      await shoot(tester, find.byType(WorkRepoScreen), 'conectores-pr');

      await tester.tap(_card('work-forge-item-41'));
      await settle(tester);
      expect(env.client.sent('issues.view').last['repo'], 'acme/tienda');
      await endWork(tester);
    });

    testWidgets('«Trabajar» from an issue of a repository', (tester) async {
      final env = await _pump(tester);
      await tester.ensureVisible(_card('conn-card-github'));
      await tester.tap(_card('conn-card-github'));
      await settle(tester);
      await tester.tap(_card('conn-repo-acme/tienda'));
      await settle(tester);
      await tester.tap(_card('work-forge-work-41'));
      await settle(tester);
      expect(env.client.sent('issues.view').last['repo'], 'acme/tienda');
      // PROTOCOL §10.28: «Trabajar» clones the repository first (the clone
      // sheet, its address filled in), then opens the new thread there.
      final url = tester.widget<TextField>(_card('work-clone-url'));
      expect(url.controller!.text, 'https://github.com/acme/tienda');
      await endWork(tester);
    });

    testWidgets('an older plugin: detection works, one line for repositories', (
      tester,
    ) async {
      final env = await _pump(tester, repos: false);
      expect(find.text('ana · servidor'), findsOneWidget);
      await tester.ensureVisible(_card('conn-card-github'));
      await tester.tap(_card('conn-card-github'));
      await settle(tester);
      expect(_card('conn-repos-update'), findsOneWidget);
      expect(
        find.text('Actualiza el complemento para ver tus repositorios'),
        findsOneWidget,
      );
      expect(env.client.sent('repos.list'), isEmpty);
      expect(
        env.client.sent('forges.status').map((p) => p['source']),
        contains('github'),
      );
      await endWork(tester);
    });

    // v2 (owner, 29 nov): no section of coding agents, and the list alone
    // (messaging stays in Ajustes).
    testWidgets('no agents\' sign-ins and no messaging on the page', (
      tester,
    ) async {
      await _pump(tester);
      expect(_card('work-connection-agents'), findsNothing);
      expect(_card('work-connection-agent-claude'), findsNothing);
      expect(_card('work-connection-messaging'), findsNothing);
      await endWork(tester);
    });
  });

  testWidgets('Extensions keeps MCP apart: its servers and its own «+»', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1000) * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      _app(
        RepaintBoundary(
          child: CapabilitiesScreen(
            repository: repoOf(_server(), rpc: _hosted),
            initialTab: ExtensionsTab.mcp,
            searchDebounce: Duration.zero,
          ),
        ),
      ),
    );
    await settle(tester);
    await settle(tester);
    // Skills · Plugins · MCP, as before «Conectores» was merged in.
    expect(
      find.descendant(of: _card('exu-tab-mcp'), matching: find.text('MCP')),
      findsOneWidget,
    );
    expect(_card('cph-row-mcp:server:docs'), findsOneWidget);
    // No Nous app and no GitHub card here: those are «Conectores».
    expect(_card('cph-account-notion'), findsNothing);
    expect(_card('conn-card-github'), findsNothing);
    final hint = tester.widget<TextField>(_card('cph-search'));
    expect(hint.decoration?.hintText, 'Buscar servidores MCP');
    await shoot(tester, find.byType(CapabilitiesScreen), 'sep-mcp');
    // Adding your own server is MCP's add flow.
    await tester.tap(_card('exu-add'));
    await settle(tester);
    expect(_card('exu-add-mcp-catalog'), findsOneWidget);
    expect(_card('spp-menu-add-mcp'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await settle(tester);
  });

  group('entries land on the same page', () {
    setUp(
      () => SharedGatewayPool.debugDefaultLinger = const Duration(minutes: 5),
    );
    tearDown(() {
      SharedGatewayPool.instance.disconnectIdle();
      SharedGatewayPool.debugDefaultLinger = Duration.zero;
    });

    testWidgets('Ajustes → Conectores', (tester) async {
      navView(tester, size: const Size(390, 2400));
      final manager = await navManager();
      await tester.pumpWidget(
        workApp(
          SettingsSectionScreen(
            section: SettingsSection.security,
            connection: navConnection(),
            connManager: manager,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Conectores'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('settings-connectors')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final hub = tester.widget<CapabilitiesHub>(
        find.byType(CapabilitiesHub, skipOffstage: false),
      );
      expect(hub.connectors, isTrue);
      await _closeHub(tester);
    });

    testWidgets('the menu → Conectores, right after the profile', (
      tester,
    ) async {
      navView(tester, size: const Size(390, 1400));
      final manager = await navManager();
      final connection = navConnection();
      final scaffold = GlobalKey<ScaffoldState>();
      await tester.pumpWidget(
        RepaintBoundary(
          child: _app(
            Scaffold(
              key: scaffold,
              drawer: HermesDrawer(
                connection: connection,
                connManager: manager,
                current: DrawerSection.home,
                gatewayFactory: (saved) => TuiGatewayClient(
                  saved,
                  channelFactory: (_, _) =>
                      throw StateError('no socket in tests'),
                ),
              ),
              body: const SizedBox.shrink(),
            ),
          ),
        ),
      );
      scaffold.currentState!.openDrawer();
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final entry = _card('drawer-connectors');
      await tester.scrollUntilVisible(
        entry,
        80,
        scrollable: find.descendant(
          of: find.byKey(const ValueKey('drawer-scroll')),
          matching: find.byType(Scrollable),
        ),
      );
      expect(
        find.descendant(of: entry, matching: find.text('Conectores')),
        findsOneWidget,
      );
      // Beside «Perfil», where Skills · Plugins · MCP are reached.
      final profile = tester.getRect(_card('drawer-profile'));
      expect(tester.getRect(entry).top, closeTo(profile.bottom, 12));
      await shoot(tester, find.byType(HermesDrawer), 'sep-menu');

      await tester.tap(entry);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final hub = tester.widget<CapabilitiesHub>(
        find.byType(CapabilitiesHub, skipOffstage: false),
      );
      expect(hub.connectors, isTrue);
      expect(hub.connection.id, connection.id);
      await _closeHub(tester);
    });

    testWidgets('Hilos ⋯ → Conexiones', (tester) async {
      final env = FakeWork(features: _features());
      // An unreachable port: the page's own Dashboard reads go nowhere.
      final connection = SavedConnection(
        id: 'c1',
        label: 'Mi servidor',
        host: '127.0.0.1',
        port: 9,
        apiKey: '',
        agentsUrl: 'http://127.0.0.1:9',
      );
      await tester.pumpWidget(
        workApp(
          Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  openWorkConnections(context, connection, hub: env.hub),
              child: const Text('abrir'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('abrir'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final hub = tester.widget<CapabilitiesHub>(
        find.byType(CapabilitiesHub, skipOffstage: false),
      );
      expect(hub.connectors, isTrue);
      expect(hub.workHub, same(env.hub));
      await _closeHub(tester);
    });
  });

  testWidgets('large text on a phone: the card keeps its targets', (
    tester,
  ) async {
    final env = FakeWork(features: _features());
    _gh(env, signedIn: false);
    tester.view.physicalSize = const Size(390 * 3, 1800 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      workApp(
        CapabilitiesScreen(
          repository: repoOf(_server(), rpc: _hosted),
          connectorsOnly: true,
          connection: env.connection,
          workHub: env.hub,
        ),
        textScale: 1.6,
      ),
    );
    await settle(tester);
    await settle(tester);
    expect(tester.takeException(), isNull);
    final verb = find.byKey(const ValueKey('conn-verb-github'));
    expect(verb, findsOneWidget);
    expect(tester.getSize(verb).height, greaterThanOrEqualTo(48));
    await endWork(tester);
  });

  // `[lecturas]` (auditoría, 8 dic): Conectores es una sola carga con su
  // nombre, la abra el menú (que la marca antes) o no; su página no la parte
  // en «connectors» + «capabilities».
  testWidgets('Conectores abre una sola carga «connectors», con o sin la '
      'marca del menú', (tester) async {
    for (final fromMenu in [true, false]) {
      ScreenReadTiming.reset();
      final lines = <String>[];
      ScreenReadTiming.log = lines.add;
      addTearDown(ScreenReadTiming.reset);
      if (fromMenu) ScreenReadTiming.opened('connectors');
      await _pump(tester);
      final opened = lines.where((l) => l.contains(' abierta ')).toList();
      expect(opened, hasLength(1), reason: 'fromMenu=$fromMenu');
      expect(opened.single, contains(' connectors abierta '));
      await _closeHub(tester);
    }
  });
}
