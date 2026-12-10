import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/capabilities/capabilities_repository.dart';
import 'package:hermes_android/core/capabilities/capabilities_screen.dart';
import 'package:hermes_android/core/capabilities/capability_detail_screen.dart';
import 'package:hermes_android/core/capabilities/connector_detail_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart'
    show DashboardHttpException;
import 'package:hermes_android/core/services/tui_gateway_client.dart'
    show TuiGatewayRpcError, TuiGatewayRpcFailureKind;

import '../support/inter_font.dart';
import 'capabilities_fakes.dart';
import '../support/quiet_feedback.dart';

Future<void> _pumpHub(
  WidgetTester tester,
  ScriptedRest rest, {
  bool readOnly = false,
  WidgetBuilder? tools,
  CapabilitiesRpc? rpc,
  ExtensionsTab? tab,
  CapabilitiesSegment segment = CapabilitiesSegment.installed,
  bool connectors = false,
  bool settle = true,
}) async {
  await setPhone(tester);
  await tester.pumpWidget(
    spanishApp(
      CapabilitiesScreen(
        repository: repoOf(rest, rpc: rpc),
        readOnly: readOnly,
        toolsBuilder: tools,
        initialTab: tab,
        initialSegment: segment,
        connectorsOnly: connectors,
        searchDebounce: Duration.zero,
      ),
    ),
  );
  if (settle) await tester.pumpAndSettle();
}

Future<void> _tab(WidgetTester tester, ExtensionsTab tab) async {
  await tester.tap(find.byKey(ValueKey('exu-tab-${tab.name}')));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadInterFont);

  testWidgets('catalog groups rows by kind with inline status', (tester) async {
    await _pumpHub(
      tester,
      populatedServer(),
      segment: CapabilitiesSegment.catalog,
    );

    expect(find.text('Capacidades'), findsOneWidget);
    expect(find.text('SKILLS'), findsOneWidget);
    expect(find.text('PLUGINS'), findsOneWidget);
    expect(find.text('arxiv'), findsOneWidget);
    expect(find.text('docker'), findsOneWidget);
    expect(find.text('Weather'), findsOneWidget);
    // Installed skill → "Instalada"; plugin with update → "Actualizable";
    // not installed → no status at all.
    expect(
      find.descendant(
        of: find.byKey(
          const ValueKey('cph-row-skill:official:official/research/arxiv'),
        ),
        matching: find.text('Instalada'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('cph-row-plugin:community:weather')),
        matching: find.text('Actualizable'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(
          const ValueKey('cph-row-skill:official:official/devops/docker'),
        ),
        matching: find.text('Instalada'),
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('search filters locally and the filter menu narrows by kind', (
    tester,
  ) async {
    await _pumpHub(
      tester,
      populatedServer(),
      segment: CapabilitiesSegment.catalog,
    );

    await tester.enterText(find.byKey(const ValueKey('cph-search')), 'dock');
    await tester.pumpAndSettle();
    expect(find.text('docker'), findsOneWidget);
    expect(find.text('arxiv'), findsNothing);

    await tester.enterText(find.byKey(const ValueKey('cph-search')), '');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Filtrar'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cph-filter-kind-plugin')));
    await tester.pumpAndSettle();
    expect(find.text('Weather'), findsOneWidget);
    expect(find.text('docker'), findsNothing);

    await tester.tap(find.byTooltip('Filtrar'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cph-filter-kind-all')));
    await tester.pumpAndSettle();
    expect(find.text('docker'), findsOneWidget);
  });

  testWidgets('each tab lists only the installed items of its kind', (
    tester,
  ) async {
    await _pumpHub(tester, populatedServer());

    expect(find.text('arxiv'), findsOneWidget);
    expect(find.text('notes'), findsOneWidget);
    expect(find.text('weather'), findsNothing);
    expect(find.text('docker'), findsNothing);
    // The state is the switch: the hand-made skill is off.
    expect(
      tester
          .widget<Switch>(
            find.byKey(const ValueKey('spp-switch-skill:installed:notes')),
          )
          .value,
      isFalse,
    );
    await _tab(tester, ExtensionsTab.plugins);
    expect(find.text('weather'), findsOneWidget);
    expect(find.text('arxiv'), findsNothing);
  });

  testWidgets('the MCP tab shows the servers, and no accounts', (tester) async {
    await _pumpHub(tester, populatedServer());
    await _tab(tester, ExtensionsTab.mcp);

    expect(find.text('MCP'), findsOneWidget);
    expect(find.text('docs'), findsOneWidget);
    expect(
      find.text('0 herramientas · Activa · https://mcp.example.com/docs'),
      findsOneWidget,
    );
    // The accounts are «Conectores», a page of its own (official app).
    expect(find.byKey(const ValueKey('cph-accounts-note')), findsNothing);
    expect(find.text('Conectores'), findsNothing);
    // The tabs search what is installed: the facet filter is for the hubs.
    expect(find.byTooltip('Filtrar'), findsNothing);
  });

  testWidgets('MCP rows show the runtime status and tool count, asked once', (
    tester,
  ) async {
    final methods = <String>[];
    await _pumpHub(
      tester,
      populatedServer(),
      rpc: (method, params) async {
        methods.add(method);
        if (method == 'mcp.servers.status') {
          return {
            'servers': [
              {
                'name': 'docs',
                'transport': 'http',
                'tools': 4,
                'connected': true,
                'disabled': false,
                'status': 'connected',
                'source': 'config',
              },
            ],
            'checked_at': 1,
          };
        }
        throw TuiGatewayRpcError(method, 'nope', code: -32601);
      },
    );
    await _tab(tester, ExtensionsTab.mcp);

    final row = find.byKey(const ValueKey('cph-row-mcp:server:docs'));
    expect(
      find.descendant(of: row, matching: find.textContaining('Conectado')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: row, matching: find.textContaining('4 herramientas')),
      findsOneWidget,
    );
    expect(find.textContaining('Activa'), findsNothing);
    expect(methods.where((m) => m == 'mcp.servers.status'), hasLength(1));
  });

  testWidgets('a server without mcp.servers.status keeps the static row', (
    tester,
  ) async {
    await _pumpHub(
      tester,
      populatedServer(),
      rpc: (method, params) async =>
          throw TuiGatewayRpcError(method, 'nope', code: -32601),
    );
    await _tab(tester, ExtensionsTab.mcp);

    expect(find.textContaining('Activa ·'), findsOneWidget);
    expect(find.textContaining('0 herramientas · Activa ·'), findsOneWidget);
  });

  // The Nous apps live in «Conectores», apart from the MCP tab.
  group('hosted connector rows on «Conectores»', () {
    Future<Map<String, dynamic>> hosted(
      String method,
      Map<String, dynamic> params, {
      required bool policy,
    }) async {
      switch (method) {
        case 'connectors.list':
          return {
            'available': true,
            'connectors': [
              {'connector': 'github', 'connected': true, 'enabled': true},
            ],
          };
        case 'connectors.catalog':
          return {
            'connectors': [
              {'slug': 'github', 'name': 'GitHub', 'description': 'Code'},
            ],
          };
        case 'connectors.accounts':
          return {'accounts': <Object>[]};
        case 'connectors.policy.get':
          if (policy) {
            return {
              'layers': [
                {
                  'kind': 'member',
                  'revision': 'R1',
                  'body': {'mode': 'unrestricted'},
                },
              ],
            };
          }
      }
      throw TuiGatewayRpcError(method, 'nope', code: -32601);
    }

    testWidgets('open the detail when the policy is readable', (tester) async {
      await _pumpHub(
        tester,
        populatedServer(),
        rpc: (m, p) => hosted(m, p, policy: true),
        connectors: true,
      );
      expect(find.byKey(const ValueKey('exu-tab-mcp')), findsNothing);
      // No MCP server is a card here.
      expect(find.text('docs'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('cph-account-github')));
      await tester.pumpAndSettle();

      expect(find.byType(ConnectorDetailScreen), findsOneWidget);
    });

    testWidgets('stay read-only rows without connectors.policy.get', (
      tester,
    ) async {
      await _pumpHub(
        tester,
        populatedServer(),
        rpc: (m, p) => hosted(m, p, policy: false),
        connectors: true,
      );
      expect(find.byKey(const ValueKey('cph-account-github')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('cph-account-github')));
      await tester.pumpAndSettle();

      expect(find.byType(ConnectorDetailScreen), findsNothing);
    });
  });

  group('plugins and MCP lists (owner, 28 nov: «no me salen las listas»)', () {
    setUp(
      () => CapabilitiesSnapshot.enrichmentWait = const Duration(seconds: 2),
    );
    tearDown(
      () => CapabilitiesSnapshot.enrichmentWait = const Duration(seconds: 15),
    );

    testWidgets('they paint when REST answers, while the gateway never does', (
      tester,
    ) async {
      final asked = <String>[];
      // `plugins.manage`, `mcp.servers.status`: never answered.
      await _pumpHub(
        tester,
        populatedServer(),
        rpc: (method, params) {
          asked.add(method);
          return Completer<Map<String, dynamic>>().future;
        },
        settle: false,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byKey(const ValueKey('exu-tab-plugins')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('weather'), findsOneWidget);
      expect(find.byKey(const ValueKey('cph-loading-installed')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('exu-tab-mcp')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('docs'), findsOneWidget);
      expect(find.byKey(const ValueKey('cph-loading-installed')), findsNothing);
      // The page still says it is refining them.
      expect(find.byKey(const ValueKey('cph-loading-more')), findsOneWidget);
      expect(asked, contains('plugins.manage'));

      // Each gateway read gives up after its bound: the page completes.
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(seconds: 2));
      }
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('cph-loading-more')), findsNothing);
      expect(find.text('docs'), findsOneWidget);
    });

    testWidgets('a failed list says why and retries, never «nothing»', (
      tester,
    ) async {
      final rest = populatedServer()
        ..gets['dashboard/plugins/catalog'] = {'entries': <Object>[]}
        ..gets['dashboard/plugins/hub'] = const DashboardHttpException(503)
        ..gets['mcp/servers'] = const DashboardHttpException(
          404,
          body: '{"detail":"Profile \'trabajo\' does not exist."}',
        );
      await _pumpHub(tester, rest);

      await _tab(tester, ExtensionsTab.plugins);
      expect(
        find.byKey(const ValueKey('cph-list-failed-plugins')),
        findsOneWidget,
      );
      expect(find.text('No se pudo cargar esta lista'), findsOneWidget);
      expect(
        find.text(
          'El servidor no respondió. Revisa la conexión y vuelve a intentarlo.',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('cph-empty-installed')), findsNothing);

      await _tab(tester, ExtensionsTab.mcp);
      expect(find.byKey(const ValueKey('cph-list-failed-mcp')), findsOneWidget);
      expect(
        find.text("El servidor respondió: Profile 'trabajo' does not exist."),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('cph-no-mcp')), findsNothing);

      // The server answers again: the retry brings the list.
      rest.gets['mcp/servers'] = populatedServer().gets['mcp/servers']!;
      await tester.tap(find.byKey(const ValueKey('cph-list-retry-mcp')));
      await tester.pumpAndSettle();
      expect(find.text('docs'), findsOneWidget);
      expect(find.byKey(const ValueKey('cph-list-failed-mcp')), findsNothing);
    });
  });

  testWidgets('empty server: honest empty installed state', (tester) async {
    final rest = ScriptedRest()
      ..gets['skills'] = <Object>[]
      ..gets['skills/hub/official'] = {'skills': <Object>[]};
    await _pumpHub(tester, rest);

    expect(find.text('Aún no hay nada instalado'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await _pumpHub(tester, rest, segment: CapabilitiesSegment.catalog);
    expect(find.byKey(const ValueKey('cph-empty-catalog')), findsOneWidget);
  });

  testWidgets('offline server: error state with a working retry', (
    tester,
  ) async {
    final rest = ScriptedRest();
    for (final path in const [
      'skills',
      'skills/hub/official',
      'dashboard/plugins/catalog',
      'dashboard/plugins/hub',
      'mcp/catalog',
      'mcp/servers',
    ]) {
      rest.gets[path] = const DashboardHttpException(503);
    }
    await _pumpHub(tester, rest);

    expect(find.byKey(const ValueKey('cph-error')), findsOneWidget);
    expect(find.text('No se pueden cargar las capacidades'), findsOneWidget);
    expect(
      find.text(
        'El servidor no respondió. Revisa la conexión y vuelve a intentarlo.',
      ),
      findsOneWidget,
    );

    final populated = populatedServer();
    rest.gets
      ..clear()
      ..addAll(populated.gets);
    await tester.tap(find.byKey(const ValueKey('cph-retry')));
    await tester.pumpAndSettle();
    expect(find.text('arxiv'), findsOneWidget);
  });

  testWidgets('a failing source shows a partial notice, not an error', (
    tester,
  ) async {
    final rest = populatedServer()
      ..gets['dashboard/plugins/catalog'] = const DashboardHttpException(500);
    await _pumpHub(tester, rest);
    expect(find.byKey(const ValueKey('cph-partial')), findsOneWidget);
    expect(find.text('arxiv'), findsOneWidget);
  });

  testWidgets('read-only: notice, no write entries, detail fenced', (
    tester,
  ) async {
    final rest = populatedServer();
    await _pumpHub(
      tester,
      rest,
      readOnly: true,
      tools: (_) => const Scaffold(body: Text('tools-screen')),
    );

    expect(find.byKey(const ValueKey('cph-readonly')), findsOneWidget);
    // The hub is only navigation: it stays; creating and updating do not.
    await tester.tap(find.byKey(const ValueKey('exu-add')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('exu-add-skill-hub')), findsOneWidget);
    expect(find.byKey(const ValueKey('cph-menu-update-skills')), findsNothing);
    expect(find.byKey(const ValueKey('spp-menu-new-skill')), findsNothing);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Más opciones'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('exu-more-tools')));
    await tester.pumpAndSettle();
    expect(find.text('tools-screen'), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();

    await tester.tap(find.text('arxiv'));
    await tester.pumpAndSettle();
    expect(find.byType(CapabilityDetailScreen), findsOneWidget);
    expect(find.byKey(const ValueKey('cph-primary')), findsNothing);
    expect(find.byKey(const ValueKey('cph-detail-readonly')), findsOneWidget);
    expect(rest.mutations, isEmpty);
  });

  testWidgets('the Skills «+» has no bridge-only classic skills entry', (
    tester,
  ) async {
    await _pumpHub(tester, populatedServer());
    await tester.tap(find.byKey(const ValueKey('exu-add')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('cph-menu-update-skills')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('cph-menu-classic')), findsNothing);
  });

  testWidgets('update skills runs the server action and reloads', (
    tester,
  ) async {
    final rest = populatedServer()
      ..posts['skills/hub/update'] = {'ok': true, 'name': 'skills-update'}
      ..statusQueue.addAll([
        {
          'name': 'skills-update',
          'running': true,
          'lines': ['checking'],
        },
        {'name': 'skills-update', 'running': false, 'exit_code': 0},
      ]);
    await _pumpHub(tester, rest);
    await tester.tap(find.byKey(const ValueKey('exu-add')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cph-menu-update-skills')));
    await tester.pumpAndSettle();

    expect(rest.mutations, ['POST skills/hub/update']);
    expectRoutineFeedback(tester, 'Skills actualizadas');
    expect(find.byKey(const ValueKey('cph-progress')), findsNothing);
  });

  test('installed state of a plugin comes from the hub profile', () async {
    // The REST catalog flags `installed` for the server's launch profile; the
    // hub is on `work`, where plugins.manage list says nothing is installed.
    final rest = populatedServer();
    final repo = CapabilitiesRepository(
      rest: rest,
      profile: 'work',
      rpc: (method, params) async => {'plugins': <Object>[]},
    );
    final snapshot = await CapabilitiesSnapshot.load(repo);
    final weather = snapshot.catalog.firstWhere(
      (i) => i.installId == 'weather',
    );
    expect(weather.installed, isFalse);
    expect(weather.updateAvailable, isFalse);
    expect(snapshot.installed.where((i) => i.installId == 'weather'), isEmpty);
  });

  test(
    'plugins.manage list matches by catalog_name and carries the update',
    () async {
      final repo = CapabilitiesRepository(
        rest: populatedServer(),
        profile: 'work',
        rpc: (method, params) async => {
          'plugins': [
            {
              'name': 'wx',
              'catalog_name': 'weather',
              'status': 'disabled',
              'update_available': true,
            },
          ],
        },
      );
      final snapshot = await CapabilitiesSnapshot.load(repo);
      final weather = snapshot.catalog.firstWhere(
        (i) => i.installId == 'weather',
      );
      expect(weather.installed, isTrue);
      expect(weather.enabled, isFalse);
      expect(weather.updateAvailable, isTrue);
      expect(weather.installedName, 'wx');
    },
  );

  group('a named profile never borrows the launch profile flags', () {
    // REST says Weather is installed (server launch profile); the hub is on
    // `work` and plugins.manage list is down or missing.
    for (final failure in <String, Object>{
      'timeout': const TuiGatewayRpcError(
        'plugins.manage',
        'timed out',
        failureKind: TuiGatewayRpcFailureKind.timeout,
      ),
      'forbidden': const TuiGatewayRpcError('plugins.manage', 'denied'),
      'unsupported': const TuiGatewayRpcError(
        'plugins.manage',
        'nope',
        code: -32601,
      ),
    }.entries) {
      test('${failure.key}: not installed, and the hub says so', () async {
        final repo = CapabilitiesRepository(
          rest: populatedServer(),
          profile: 'work',
          rpc: (method, params) async => throw failure.value,
        );
        final snapshot = await CapabilitiesSnapshot.load(repo);
        final weather = snapshot.catalog.firstWhere(
          (i) => i.installId == 'weather',
        );
        // Unknown, not "not installed": nothing may offer an install.
        expect(weather.stateUnknown, isTrue);
        expect(weather.installed, isFalse);
        expect(weather.updateAvailable, isFalse);
        expect(snapshot.partial, isTrue);
        expect(capabilityActions(weather, readOnly: false), isEmpty);
      });
    }

    test('the default profile keeps the REST flags without a notice', () async {
      final repo = CapabilitiesRepository(
        rest: populatedServer(),
        rpc: (method, params) async =>
            throw const TuiGatewayRpcError('plugins.manage', 'x', code: -32601),
      );
      final snapshot = await CapabilitiesSnapshot.load(repo);
      final weather = snapshot.catalog.firstWhere(
        (i) => i.installId == 'weather',
      );
      expect(weather.installed, isTrue);
      expect(weather.stateUnknown, isFalse);
      expect(snapshot.partial, isFalse);
    });
  });

  test('plugin rows keep the canonical key through the snapshot', () async {
    final rest = populatedServer();
    rest.gets['dashboard/plugins/catalog'] = {
      'entries': [
        {'name': 'fal', 'tier': 'official'},
      ],
    };
    final repo = CapabilitiesRepository(
      rest: rest,
      profile: 'work',
      rpc: (method, params) async => {
        'plugins': [
          {'name': 'fal', 'key': 'image_gen/fal', 'catalog_name': 'fal'},
        ],
      },
    );
    final snapshot = await CapabilitiesSnapshot.load(repo);
    final fal = snapshot.catalog.firstWhere((i) => i.installId == 'fal');
    expect(fal.installedKey, 'image_gen/fal');
  });
}
