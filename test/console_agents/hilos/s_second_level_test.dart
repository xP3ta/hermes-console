// Family S: the second-level screens that open from Hilos and Conectores
// share one format (owner, 29 nov): the same one-line header (WorkSubpage),
// rows in groups under an uppercase label, the screen's one action pinned at
// the foot, and the same empty / loading / error states.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/capabilities/capability_models.dart';
import 'package:hermes_android/core/capabilities/connector_detail_screen.dart';
import 'package:hermes_android/core/capabilities/mcp_logs_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_chrome.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_clone_sheet.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_hosts_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_new_sheet.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/design/content.dart' show HermesToggleRow;
import 'package:hermes_android/core/design/list.dart';
import 'package:hermes_android/core/design/tokens.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../capabilities/capabilities_fakes.dart' show ScriptedRest, repoOf;
import '../support/hilos_redesign_support.dart' show loadAppFonts;
import '../support/work_fake_client.dart';

final _s = StringsEs();

void _view(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// The screen's header: one [WorkSubpage], its title on one line.
void _oneHeader(WidgetTester tester, String title) {
  expect(find.byType(WorkSubpage), findsOneWidget);
  expect(tester.widget<WorkSubpage>(find.byType(WorkSubpage)).title, title);
  final text = tester.widget<Text>(
    find.descendant(of: find.byType(AppBar), matching: find.text(title)),
  );
  expect(text.maxLines, 1);
}

/// [key] is pinned at the foot, not in the page's scroll.
void _inFoot(WidgetTester tester, String key) {
  final finder = find.byKey(ValueKey(key));
  expect(finder, findsOneWidget);
  expect(
    find.ancestor(of: finder, matching: find.byType(ListView)),
    findsNothing,
  );
}

/// [key] is a row of a group, not a loose button.
void _rowInGroup(WidgetTester tester, String key) {
  final finder = find.byKey(ValueKey(key));
  expect(tester.widget(finder), isA<HermesListRow>(), reason: key);
  expect(
    find.ancestor(of: finder, matching: find.byType(HermesListGroup)),
    findsOneWidget,
    reason: key,
  );
}

Future<Map<String, dynamic>> _gateway(
  String method,
  Map<String, dynamic> _, {
  required bool layers,
  required List<Map<String, dynamic>> tools,
}) async => switch (method) {
  'connectors.policy.get' => {
    'layers': [
      if (layers)
        {
          'kind': 'member',
          'revision': '01HZX0000000000000000000R1',
          'body': {
            'mode': 'deny',
            'disabled_connectors': <String>[],
            'tools': <String, dynamic>{},
          },
        },
    ],
  },
  'connectors.tools' => {'connector': 'github', 'tools': tools},
  _ => throw StateError(method),
};

Widget _connector({
  required bool layers,
  List<Map<String, dynamic>> tools = const [
    {'slug': 'list_repos', 'name': 'Listar repositorios'},
    {'slug': 'merge_pr', 'name': 'Fusionar pull request'},
  ],
}) => workApp(
  ConnectorDetailScreen(
    connector: const HostedConnector(
      slug: 'github',
      name: 'GitHub',
      connected: true,
    ),
    repository: repoOf(
      ScriptedRest(),
      rpc: (m, p) => _gateway(m, p, layers: layers, tools: tools),
    ),
  ),
);

void main() {
  // The app's own fonts, so the rows measure what they measure on a phone.
  setUpAll(loadAppFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() {
    WorkFeed.disposeShared();
  });

  group('one header', () {
    testWidgets('Nuevo hilo: header, rows with the value at the right, '
        '«Crear hilo» at the foot', (tester) async {
      _view(tester, const Size(412, 915));
      final env = FakeWork();
      await tester.pumpWidget(
        workApp(
          WorkNewScreen(
            connection: env.connection,
            feed: WorkFeed.acquire(env.connection, hub: env.hub),
            hub: env.hub,
            folder: '/home/me/work/tienda',
          ),
        ),
      );
      await settle(tester);
      expect(tester.takeException(), isNull);
      _oneHeader(tester, _s.hilNewThread);
      _inFoot(tester, 'work-new-create');
      // No computer picker (owner, 30 nov): Hermes chooses where.
      expect(find.byKey(const ValueKey('work-new-computer')), findsNothing);
      for (final key in ['work-new-folder']) {
        _rowInGroup(tester, key);
        expect(tester.getSize(find.byKey(ValueKey(key))).height, 52);
      }
      // F5 (mock v2 04): the folder's name, «carpeta» at the right.
      final folder = tester.widget<HermesListRow>(
        find.byKey(const ValueKey('work-new-folder')),
      );
      expect(folder.title, 'tienda');
      expect(folder.value, _s.hilNewFolderValue);
      expect(find.text(_s.hilNewCreate), findsOneWidget);
      // Every thread is born with «Todo» (owner, 1.5.0): no row for it.
      expect(find.byKey(const ValueKey('work-new-permissions')), findsNothing);
      expect(find.text(_s.hilPermFullHelp), findsNothing);
      await endWork(tester);
    });

    testWidgets('Clonar: header, where as rows, «Clonar» at the foot', (
      tester,
    ) async {
      _view(tester, const Size(412, 915));
      final env = FakeWork();
      await tester.pumpWidget(
        workApp(
          WorkCloneScreen(
            feed: WorkFeed.acquire(env.connection, hub: env.hub),
            url: 'https://github.com/acme/tienda.git',
          ),
        ),
      );
      await settle(tester);
      expect(tester.takeException(), isNull);
      _oneHeader(tester, _s.hilTBringRepo);
      _inFoot(tester, 'work-clone-start');
      _rowInGroup(tester, 'work-clone-where');
      _rowInGroup(tester, 'work-clone-parent-local');
      expect(
        tester
            .widget<HermesListRow>(
              find.byKey(const ValueKey('work-clone-where')),
            )
            .value,
        _s.hilThisServer,
      );
      // F5 (mock v2 04): no section headers; the note under the group.
      expect(find.byType(HermesSectionHeader), findsNothing);
      expect(find.text(_s.hilTCloneCredsServer), findsOneWidget);
      await endWork(tester);
    });

    // F5 (mock v2 05): «Dónde se trabaja» is no longer a screen but the
    // «¿Dónde trabaja?» sheet: no header of a page, one row per computer,
    // what can be done with it in its menu.
    testWidgets('¿Dónde trabaja?: a sheet, one row per computer, its '
        'actions in its menu, never loose buttons', (tester) async {
      _view(tester, const Size(412, 915));
      final env = FakeWork();
      await tester.pumpWidget(
        workApp(WorkHostsSheet(connection: env.connection, hub: env.hub)),
      );
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.byType(WorkSubpage), findsNothing);
      expect(find.text(_s.hilWhere), findsOneWidget);
      const lab = 'ssh_Lab0AAAAAAAAAAAAAAAAAA';
      for (final id in ['local', lab]) {
        final height = tester
            .getSize(find.byKey(ValueKey('work-host-row-$id')))
            .height;
        expect(height, greaterThanOrEqualTo(HermesSpace.tap), reason: id);
        expect(find.byKey(ValueKey('work-host-check-$id')), findsNothing);
      }
      expect(find.byType(TextButton), findsNothing);
      await tester.tap(find.byKey(const ValueKey('work-host-row-local')));
      await settle(tester);
      expect(find.byKey(const ValueKey('work-host-check-local')), findsOne);
      expect(find.byKey(const ValueKey('work-host-clone-local')), findsOne);
      await endWork(tester);
    });

    testWidgets('Registros: header; the log is read at a row value\'s size', (
      tester,
    ) async {
      _view(tester, const Size(412, 915));
      final rest = ScriptedRest()
        ..gets['logs'] = {
          'lines': ['connected, 4 tools', 'tool list_docs 0.2 s'],
        };
      await tester.pumpWidget(
        workApp(
          McpLogsScreen(repository: repoOf(rest), server: 'docs', stdio: false),
        ),
      );
      await tester.pumpAndSettle();
      // Mock v2 07: «Registro · docs».
      _oneHeader(tester, '${_s.conDetLogsTitle} · docs');
      final text = tester.widget<SelectableText>(
        find.byKey(const ValueKey('cph-logs-text')),
      );
      expect(text.style!.fontSize, greaterThanOrEqualTo(12.5));
      expect(text.style!.fontFamily, HermesType.monoFamily);
    });

    testWidgets('Registros without lines: the shared empty state', (
      tester,
    ) async {
      _view(tester, const Size(412, 915));
      final rest = ScriptedRest()..gets['logs'] = {'lines': <String>[]};
      await tester.pumpWidget(
        workApp(
          McpLogsScreen(repository: repoOf(rest), server: 'docs', stdio: false),
        ),
      );
      await tester.pumpAndSettle();
      final empty = find.byKey(const ValueKey('cph-logs-empty'));
      expect(tester.widget(empty), isA<WorkEmpty>());
      expect(find.text(_s.cphLogsEmpty), findsOneWidget);
      expect(find.byKey(const ValueKey('cph-logs-text')), findsNothing);
    });
  });

  group('Conector', () {
    // Mock v2 07 (the owner, 29 nov) reverses 4a4c114: what the server does not
    // classify is «Sin clasificar», even alone; the app bar says «Conector».
    testWidgets('the contract\'s rules: the tools can be switched; tools '
        'without a facet are «Sin clasificar»', (tester) async {
      _view(tester, const Size(412, 915));
      await tester.pumpWidget(_connector(layers: true));
      await tester.pumpAndSettle();
      _oneHeader(tester, _s.conDetTitle);
      expect(find.text(_s.hilSubConnectorTools.toUpperCase()), findsNothing);
      expect(
        find.text(_s.cphToolFacetUnclassified.toUpperCase()),
        findsOneWidget,
      );
      for (final slug in ['list_repos', 'merge_pr']) {
        final row = tester.widget<HermesToggleRow>(
          find.byKey(ValueKey('cph-tool-$slug')),
        );
        expect(row.onChanged, isNotNull);
      }
      expect(find.text(_s.cphConnectorPolicyManaged), findsNothing);
      // A change pins «Guardar» at the foot.
      await tester.tap(find.byKey(const ValueKey('cph-tool-merge_pr')));
      await tester.pumpAndSettle();
      _inFoot(tester, 'cph-connector-save');
    });

    testWidgets('unclassified after the others is «Sin clasificar»', (
      tester,
    ) async {
      _view(tester, const Size(412, 915));
      await tester.pumpWidget(
        _connector(
          layers: true,
          tools: const [
            {'slug': 'list_repos', 'name': 'Listar', 'facet': 'read'},
            {'slug': 'misc', 'name': 'Consultar la API'},
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(_s.conDetFacetRead.toUpperCase()), findsOneWidget);
      expect(
        find.text(_s.cphToolFacetUnclassified.toUpperCase()),
        findsOneWidget,
      );
    });

    testWidgets('rules with no layers at all are not «tu organización»', (
      tester,
    ) async {
      _view(tester, const Size(412, 915));
      await tester.pumpWidget(_connector(layers: false));
      await tester.pumpAndSettle();
      expect(find.text(_s.hilSubConnectorRulesFixed), findsOneWidget);
      expect(find.text(_s.cphConnectorPolicyManaged), findsNothing);
      final row = tester.widget<HermesToggleRow>(
        find.byKey(const ValueKey('cph-tool-list_repos')),
      );
      expect(row.onChanged, isNull);
    });
  });
}
