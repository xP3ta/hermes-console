// F4 · ronda v2 (aprobado/v2/02-conectores.png, 03-github-issues.png):
// «Conectores» is one list grouped by state (NECESITAN ATENCIÓN, CONECTADOS,
// DISPONIBLES), one line per app with a dot and a word in the state's
// colour, ONE button style (an accent outline) or a chevron, and no section
// of coding agents; GitHub shows its account in one row; a repository has
// ONE segmented control «Issues N | PR N», chips that never overflow, rows
// with «Trabajar», and «+ Nueva issue» pinned at the bottom.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/capabilities/capabilities_screen.dart';
import 'package:hermes_android/core/capabilities/connector_forge_screen.dart';
import 'package:hermes_android/core/capabilities/connector_vendor_icon.dart';
import 'package:hermes_android/core/capabilities/connectors_model.dart';
import 'package:hermes_android/core/capabilities/connectors_status_list.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_repos_view.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart'
    show TuiGatewayRpcError;
import 'package:hermes_android/core/widgets/hermes_premium_ui.dart'
    show HermesSegmentedControl;

import '../console_agents/support/fake_console_agents_server.dart';
import '../console_agents/support/hilos_redesign_support.dart'
    show loadAppFonts;
import '../console_agents/support/work_fake_client.dart';
import 'capabilities_fakes.dart';

Future<Map<String, dynamic>> _hosted(
  String method,
  Map<String, dynamic> p,
) async {
  switch (method) {
    case 'connectors.list':
      return {
        'available': true,
        'connectors': [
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
      return {'connectors': <Object>[]};
    case 'connectors.accounts':
      return {'accounts': <Object>[]};
  }
  throw TuiGatewayRpcError(method, 'nope', code: -32601);
}

Map<String, dynamic> _issue(int n, String title, String author) => {
  'number': n,
  'title': title,
  'state': 'open',
  'url': 'https://github.com/acme/tienda/issues/$n',
  'author': author,
  'labels': [
    {'name': 'bug', 'color': 'd73a4a'},
  ],
};

FakeWork _env({bool readOnly = false, int issues = 3}) {
  final env = FakeWork(
    features: [...FakeConsoleAgentsServer.allFeatures, 'repos'],
    readOnly: readOnly,
  );
  env.client.answers['forges.status'] = (p) => p['source'] == 'github'
      ? {'installed': true, 'signed_in': true, 'user': 'ana'}
      : {'installed': false, 'signed_in': false, 'user': null};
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
        'forge': 'github',
        'url': 'https://github.com/acme/web',
      },
    ],
    'more': false,
  };
  env.client.answers['issues.list'] = (p) => {
    'items': p['kind'] == 'prs'
        ? [_issue(42, 'Arreglar el inicio de sesión', 'luis')]
        : [
            for (var i = 0; i < issues; i++)
              _issue(41 - i, 'Issue número ${41 - i}', i == 0 ? 'ana' : 'luis'),
          ],
    'more': false,
  };
  return env;
}

Finder _key(String key) => find.byKey(ValueKey(key));

void _size(WidgetTester tester, double width, [double height = 915]) {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<FakeWork> _connectors(
  WidgetTester tester, {
  bool readOnly = false,
}) async {
  final env = _env(readOnly: readOnly);
  await tester.pumpWidget(
    workApp(
      CapabilitiesScreen(
        repository: repoOf(populatedServer(), rpc: _hosted),
        readOnly: readOnly,
        connectorsOnly: true,
        searchDebounce: Duration.zero,
        connection: env.connection,
        workHub: env.hub,
      ),
    ),
  );
  await settle(tester);
  await settle(tester);
  return env;
}

Future<FakeWork> _repo(
  WidgetTester tester, {
  bool readOnly = false,
  int issues = 3,
}) async {
  final env = _env(readOnly: readOnly, issues: issues);
  await tester.pumpWidget(
    workApp(
      WorkRepoScreen(
        connection: env.connection,
        feed: WorkFeed.acquire(env.connection, hub: env.hub),
        hub: env.hub,
        viewer: 'ana',
        repo: const WorkRepo(
          nameWithOwner: 'acme/tienda',
          url: 'https://github.com/acme/tienda',
        ),
      ),
    ),
  );
  await settle(tester);
  return env;
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() {
    debugForgetVendorIcons();
    debugConnectorIconFetch = (_) async => null;
  });
  tearDown(() => debugConnectorIconFetch = null);

  group('grouping by state', () {
    List<ConnectorCard> cards() => deriveCards(
      hosted: const [
        HostedConnectorInput(slug: 'slack', connected: false, enabled: false),
        HostedConnectorInput(slug: 'notion', connected: true, enabled: true),
        HostedConnectorInput(slug: 'gmail', connected: false, enabled: true),
        HostedConnectorInput(
          slug: 'linear',
          connected: true,
          enabled: true,
          connectionStatus: 'expired',
        ),
        HostedConnectorInput(
          slug: 'jira',
          connected: true,
          enabled: true,
          connectionStatus: 'failed',
        ),
      ],
      forges: const [
        ForgeInput(
          source: 'github',
          installed: true,
          signedIn: true,
          user: 'ana',
        ),
      ],
      titles: connectorTitles,
    );

    test('attention, connected, available; each by state, then name', () {
      final groups = groupConnectorsByStatus(cards());
      expect(groups.map((g) => g.$1), [
        ConnectorStatusGroup.attention,
        ConnectorStatusGroup.connected,
        ConnectorStatusGroup.available,
      ]);
      String names(int i) => groups[i].$2.map((c) => c.name).join(',');
      // Failing before expired; the server's GitHub sits with the rest.
      expect(names(0), 'Jira,Linear');
      expect(names(1), 'GitHub,Notion');
      // Available before turned off.
      expect(names(2), 'Gmail,Slack');
    });

    test('the chips: «Conectados» keeps the failing, «En este equipo» the '
        'server\'s own', () {
      final all = cards();
      List<String> of(ConnectorChipFilter f) => [
        for (final c in all)
          if (connectorChipMatches(f, c)) c.slug,
      ]..sort();
      expect(of(ConnectorChipFilter.all), hasLength(6));
      expect(of(ConnectorChipFilter.connected), [
        'github',
        'jira',
        'linear',
        'notion',
      ]);
      expect(of(ConnectorChipFilter.local), ['github']);
    });

    test('an empty group is not there', () {
      final groups = groupConnectorsByStatus([
        for (final c in cards())
          if (c.state == ConnectorState.connected) c,
      ]);
      expect(groups.single.$1, ConnectorStatusGroup.connected);
    });
  });

  group('«Conectores»', () {
    testWidgets('three groups in order, one line each, the mock\'s words', (
      tester,
    ) async {
      _size(tester, 412, 1400);
      await _connectors(tester);
      final attention = _key('conn-group-attention');
      final connected = _key('conn-group-connected');
      final available = _key('conn-group-available');
      expect(find.text('NECESITAN ATENCIÓN'), findsOneWidget);
      expect(find.text('CONECTADOS'), findsOneWidget);
      expect(find.text('DISPONIBLES'), findsOneWidget);
      expect(
        tester.getTopLeft(attention).dy,
        lessThan(tester.getTopLeft(connected).dy),
      );
      expect(
        tester.getTopLeft(connected).dy,
        lessThan(tester.getTopLeft(available).dy),
      );
      Finder inGroup(String group, String row) => find.descendant(
        of: _key('conn-list-$group'),
        matching: _key('conn-row-$row'),
      );
      expect(inGroup('attention', 'hosted:linear'), findsOneWidget);
      expect(inGroup('connected', 'hosted:notion'), findsOneWidget);
      expect(inGroup('connected', 'local:github'), findsOneWidget);
      expect(inGroup('available', 'hosted:gmail'), findsOneWidget);
      expect(inGroup('available', 'hosted:slack'), findsOneWidget);
      // The state's word, short, at the right.
      expect(find.text('Caducado'), findsOneWidget);
      expect(find.text('Conectado'), findsOneWidget);
      expect(find.text('ana · servidor'), findsOneWidget);
      expect(find.text('Desactivado'), findsOneWidget);
      expect(find.text('Reconectar'), findsOneWidget);
      expect(find.text('Conectar'), findsOneWidget);
      expect(find.text('Activar'), findsOneWidget);
      // No kind word, description or twin pill on the line.
      expect(find.text('Administrado'), findsNothing);
      expect(find.text('Versión administrada disponible'), findsNothing);
      // One line: the row is the list's minimum, not a card.
      final notion = tester.getSize(_key('cph-account-notion'));
      expect(notion.height, lessThan(60));
      // No «+»: «Conectores» has no add action of its own.
      expect(_key('exu-add'), findsNothing);
      await endWork(tester);
    });

    testWidgets('no section of coding agents, no messaging row', (
      tester,
    ) async {
      _size(tester, 412, 2400);
      await _connectors(tester);
      expect(_key('work-connection-agents'), findsNothing);
      expect(_key('work-connection-agent-claude'), findsNothing);
      expect(find.text('Claude Code'), findsNothing);
      expect(find.text('Codex'), findsNothing);
      expect(_key('work-connection-messaging'), findsNothing);
      await endWork(tester);
    });

    testWidgets('one button style: every verb an accent outline', (
      tester,
    ) async {
      _size(tester, 412, 1400);
      await _connectors(tester);
      final verbs = find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith('conn-verb-'),
      );
      expect(verbs, findsNWidgets(3));
      for (final element in verbs.evaluate()) {
        expect(element.widget, isA<OutlinedButton>());
      }
      for (final group in ['attention', 'connected', 'available']) {
        final list = _key('conn-list-$group');
        expect(
          find.descendant(of: list, matching: find.byType(TextButton)),
          findsNothing,
        );
        expect(
          find.descendant(of: list, matching: find.byType(FilledButton)),
          findsNothing,
        );
      }
      // A row that only opens shows the chevron, never a button.
      expect(_key('conn-verb-github'), findsNothing);
      expect(
        find.descendant(
          of: _key('conn-row-local:github'),
          matching: find.byType(Icon),
        ),
        findsOneWidget,
      );
      await endWork(tester);
    });

    testWidgets('chips: Todos, Conectados, En este equipo', (tester) async {
      _size(tester, 412, 1400);
      await _connectors(tester);
      expect(find.text('Todos'), findsOneWidget);
      expect(find.text('En este equipo'), findsOneWidget);
      // The three fit in the width of a phone (the mock's row).
      expect(tester.getRect(_key('conn-seg-local')).right, lessThan(412));
      await tester.tap(_key('conn-seg-local'));
      await settle(tester);
      expect(_key('conn-row-local:github'), findsOneWidget);
      expect(_key('conn-row-hosted:notion'), findsNothing);
      expect(_key('conn-group-attention'), findsNothing);
      await tester.tap(_key('conn-seg-connected'));
      await settle(tester);
      expect(_key('conn-row-hosted:linear'), findsOneWidget);
      expect(_key('conn-row-hosted:gmail'), findsNothing);
      await endWork(tester);
    });

    testWidgets('read-only: no verb, the rows still open', (tester) async {
      _size(tester, 412, 1400);
      await _connectors(tester, readOnly: true);
      expect(find.byType(OutlinedButton), findsNothing);
      expect(_key('conn-row-local:github'), findsOneWidget);
      await endWork(tester);
    });
  });

  group('GitHub', () {
    testWidgets('the account in one row, then the repositories', (
      tester,
    ) async {
      _size(tester, 412);
      await _connectors(tester);
      await tester.tap(_key('conn-card-github'));
      await settle(tester);
      expect(find.byType(ConnectorForgeScreen), findsOneWidget);
      final account = _key('conn-forge-account-github');
      expect(
        find.descendant(of: account, matching: find.text('ana')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: account, matching: find.text('Conectado')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: account, matching: find.text('Desconectar')),
        findsOneWidget,
      );
      expect(find.text('Buscar entre 2 repositorios'), findsOneWidget);
      // The private one carries the lock, the other does not.
      expect(_key('conn-repo-lock-acme/tienda'), findsOneWidget);
      expect(_key('conn-repo-lock-acme/web'), findsNothing);
      expect(tester.takeException(), isNull);
      await endWork(tester);
    });
  });

  group('a repository', () {
    testWidgets('one segmented control with counts, three chips', (
      tester,
    ) async {
      _size(tester, 412);
      final env = await _repo(tester);
      expect(
        find.byWidgetPredicate((w) => w is HermesSegmentedControl),
        findsOneWidget,
      );
      expect(find.text('Issues 3'), findsOneWidget);
      expect(find.text('PR 1'), findsOneWidget);
      expect(find.text('Abiertas ▾'), findsOneWidget);
      expect(find.text('Mías'), findsOneWidget);
      expect(find.text('Asignadas'), findsOneWidget);
      // «Mías» is the server's `created`, «Asignadas» its `assigned`.
      await tester.tap(_key('work-forge-filter-created'));
      await settle(tester);
      expect(env.client.sent('issues.list').last['filter'], 'created');
      await tester.tap(_key('work-forge-filter-assigned'));
      await settle(tester);
      expect(env.client.sent('issues.list').last['filter'], 'assigned');
      for (final call in env.client.sent('issues.list')) {
        expect(call['repo'], 'acme/tienda');
        expect(call.containsKey('folder'), isFalse);
      }
      await endWork(tester);
    });

    testWidgets('two-line rows, «Trabajar» outlined, «tú» for the account', (
      tester,
    ) async {
      _size(tester, 412);
      await _repo(tester);
      final work = _key('work-forge-work-41');
      expect(tester.widget(work), isA<OutlinedButton>());
      expect(find.textContaining('#41 · tú · '), findsOneWidget);
      expect(find.textContaining('#40 · luis · '), findsOneWidget);
      await tester.tap(_key('conn-repo-tab-prs'));
      await settle(tester);
      // Pull requests are read, not worked on from here.
      expect(_key('work-forge-item-42'), findsOneWidget);
      expect(_key('work-forge-work-42'), findsNothing);
      await endWork(tester);
    });

    for (final width in [360.0, 412.0]) {
      testWidgets('chips and header without overflow at ${width.toInt()} dp', (
        tester,
      ) async {
        _size(tester, width);
        await _repo(tester);
        expect(tester.takeException(), isNull);
        final chips = _key('conn-repo-filters');
        expect(tester.getRect(chips).right, lessThanOrEqualTo(width));
        // All three on screen, none cut: the row fits without scrolling.
        expect(
          tester.getRect(_key('work-forge-filter-assigned')).right,
          lessThanOrEqualTo(width),
        );
        expect(
          tester.getRect(_key('conn-repo-tabs')).right,
          lessThanOrEqualTo(width),
        );
        await endWork(tester);
      });
    }

    testWidgets('«Nueva issue» stays pinned while the list scrolls', (
      tester,
    ) async {
      _size(tester, 412, 700);
      await _repo(tester, issues: 20);
      final button = _key('work-new-issue-open');
      expect(tester.widget(button), isA<FilledButton>());
      expect(
        find.descendant(of: _key('conn-repo-issues'), matching: button),
        findsNothing,
      );
      final before = tester.getRect(button);
      await tester.drag(_key('conn-repo-issues'), const Offset(0, -400));
      await settle(tester);
      expect(tester.getRect(button), before);
      expect(before.bottom, lessThanOrEqualTo(700));
      // Only Issues publish; pull requests have no such button.
      await tester.tap(_key('conn-repo-tab-prs'));
      await settle(tester);
      expect(button, findsNothing);
      await endWork(tester);
    });

    testWidgets('«Nueva issue» asks first and sends confirm', (tester) async {
      _size(tester, 412);
      final env = await _repo(tester);
      await tester.tap(_key('work-new-issue-open'));
      await settle(tester);
      expect(_key('work-new-issue'), findsOneWidget);
      await tester.enterText(_key('work-new-issue-title'), 'Algo roto');
      await settle(tester);
      await tester.tap(_key('work-new-issue-create'));
      await settle(tester);
      final sent = env.client.sent('issues.create').single;
      expect(sent['repo'], 'acme/tienda');
      expect(sent['title'], 'Algo roto');
      expect(sent['confirm'], isTrue);
      await endWork(tester);
    });

    testWidgets('read-only: no «Nueva issue», no «Trabajar»', (tester) async {
      _size(tester, 412);
      await _repo(tester, readOnly: true);
      expect(_key('work-new-issue-open'), findsNothing);
      expect(_key('work-forge-work-41'), findsNothing);
      await endWork(tester);
    });
  });

  // Lentitud medida en la APK 14079: las dos `forges.status` se pedían
  // solo cuando la página pintaba con la lectura de conectores ya entera
  // (t≈2330 ms, tras `connectors.policy.get`), y la de GitHub llegaba a
  // t≈3970. Se piden al abrir, a la vez que `connectors.*`, una vez cada una.
  group('lentitud 14079', () {
    testWidgets('the forges are asked at once, beside connectors.*, once', (
      tester,
    ) async {
      _size(tester, 412, 1400);
      final env = _env();
      final listed = Completer<void>();
      Future<Map<String, dynamic>> held(
        String method,
        Map<String, dynamic> p,
      ) async {
        if (method == 'connectors.list') await listed.future;
        return _hosted(method, p);
      }

      await tester.pumpWidget(
        workApp(
          CapabilitiesScreen(
            repository: repoOf(populatedServer(), rpc: held),
            connectorsOnly: true,
            searchDebounce: Duration.zero,
            connection: env.connection,
            workHub: env.hub,
          ),
        ),
      );
      await settle(tester);
      // connectors.list has not answered: the page has no cards yet.
      expect(_key('conn-row-hosted:notion'), findsNothing);
      expect(
        env.client.sent('forges.status').map((p) => p['source']).toSet(),
        {'github', 'gitlab'},
      );

      listed.complete();
      await settle(tester);
      await settle(tester);
      expect(_key('conn-row-hosted:notion'), findsOneWidget);
      expect(find.text('ana · servidor'), findsOneWidget);
      expect(env.client.sent('forges.status'), hasLength(2));
      await endWork(tester);
    });
  });
}
