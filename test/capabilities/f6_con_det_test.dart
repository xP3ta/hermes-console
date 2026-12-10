// F6 (mock v2 07): the connector's tools by the server's own facet, the MCP
// server page and its log with the «Todo | Errores» chips.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/capabilities/capability_detail_screen.dart';
import 'package:hermes_android/core/capabilities/capability_models.dart';
import 'package:hermes_android/core/capabilities/connector_detail_screen.dart';
import 'package:hermes_android/core/capabilities/mcp_log_filter.dart';
import 'package:hermes_android/core/capabilities/mcp_logs_screen.dart';
import 'package:hermes_android/core/capabilities/spp_safety.dart';
import 'package:hermes_android/core/design/hermes_design.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';

import '../support/inter_font.dart';
import 'capabilities_fakes.dart';

final _s = StringsEs();

Future<Map<String, dynamic>> Function(String, Map<String, dynamic>) _gateway(
  List<Map<String, dynamic>> tools,
) =>
    (method, _) async => switch (method) {
      'connectors.policy.get' => {
        'layers': [
          {
            'kind': 'member',
            'revision': '01HZX0000000000000000000R1',
            'body': {
              'mode': 'deny',
              'disabled_connectors': <String>[],
              'tools': {
                'github': ['delete_repo'],
              },
            },
          },
        ],
      },
      'connectors.tools' => {'connector': 'github', 'tools': tools},
      _ => throw StateError(method),
    };

Future<void> _connector(
  WidgetTester tester,
  List<Map<String, dynamic>> tools,
) async {
  await setPhone(tester);
  await tester.pumpWidget(
    spanishApp(
      ConnectorDetailScreen(
        connector: const HostedConnector(
          slug: 'github',
          name: 'GitHub',
          connected: true,
        ),
        repository: repoOf(ScriptedRest(), rpc: _gateway(tools)),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// The colour the row's title is drawn in.
Color? _titleColor(WidgetTester tester, String slug, String title) => tester
    .widget<Text>(
      find.descendant(
        of: find.byKey(ValueKey('cph-tool-$slug')),
        matching: find.text(title),
      ),
    )
    .style
    ?.color;

Color _colors(WidgetTester tester, Color Function(HermesThemeColors) pick) =>
    pick(Theme.of(tester.element(find.byType(ConnectorDetailScreen))).hermes);

Future<void> _scrollTo(WidgetTester tester, Finder finder) => tester
    .scrollUntilVisible(finder, 200, scrollable: find.byType(Scrollable).first);

void main() {
  test('an MCP row with auth «header» keeps that fact, never a value', () {
    final item = CapabilityItem.mcpServer({
      'name': 'docs',
      'url': 'https://mcp.example.com/sse',
      'transport': 'http',
      'auth': 'header',
    })!;
    expect(item.disclosure.authType, 'header');
    expect(
      CapabilityItem.mcpServer({
        'name': 'x',
        'auth': 'oauth',
      })!.disclosure.authType,
      isEmpty,
    );
  });

  setUpAll(loadInterFont);

  group('Conector', () {
    testWidgets('one section per facet the server gives; what it does not '
        'classify is «Sin clasificar»; dangerous tools in the error colour', (
      tester,
    ) async {
      await _connector(tester, const [
        {'slug': 'list_repos', 'name': 'Listar repositorios', 'facet': 'read'},
        {'slug': 'create_issue', 'name': 'Crear issue', 'facet': 'write'},
        {
          'slug': 'delete_repo',
          'name': 'Borrar repositorio',
          'facet': 'destructive',
        },
        {'slug': 'run', 'name': 'Lanzar', 'facet': 'unclassified'},
        // No facet at all: never guessed from the name.
        {'slug': 'delete_cache', 'name': 'Borrar la caché'},
      ]);
      expect(find.text(_s.conDetTitle), findsOneWidget);
      expect(find.text('GitHub'), findsOneWidget);
      expect(find.text(_s.conDetConnected), findsOneWidget);
      for (final label in [
        _s.conDetFacetRead,
        _s.conDetFacetWrite,
        _s.conDetFacetDanger,
      ]) {
        expect(find.text(label.toUpperCase()), findsOneWidget, reason: label);
      }
      await _scrollTo(tester, find.byKey(const ValueKey('cph-tool-run')));
      expect(
        find.text(_s.cphToolFacetUnclassified.toUpperCase()),
        findsOneWidget,
      );
      // Both unclassified tools sit under that one header.
      final header = tester.getTopLeft(
        find.text(_s.cphToolFacetUnclassified.toUpperCase()),
      );
      for (final slug in ['run', 'delete_cache']) {
        expect(
          tester.getTopLeft(find.byKey(ValueKey('cph-tool-$slug'))).dy,
          greaterThan(header.dy),
        );
      }

      final error = _colors(tester, (c) => c.error);
      final primary = _colors(tester, (c) => c.textPrimary);
      expect(
        _titleColor(tester, 'delete_repo', 'Borrar repositorio'),
        error,
        reason: 'a destructive tool reads in the error colour',
      );
      expect(_titleColor(tester, 'delete_cache', 'Borrar la caché'), primary);
      expect(_titleColor(tester, 'run', 'Lanzar'), primary);
      await tester.drag(find.byType(Scrollable).first, const Offset(0, 2000));
      await tester.pumpAndSettle();
      expect(_titleColor(tester, 'list_repos', 'Listar repositorios'), primary);
      expect(_titleColor(tester, 'create_issue', 'Crear issue'), primary);
      // The switch is still the shared toggle row, and stays editable.
      final row = tester.widget<HermesToggleRow>(
        find.byKey(const ValueKey('cph-tool-list_repos')),
      );
      expect(row.onChanged, isNotNull);
    });

    testWidgets('a server that classifies nothing: «Sin clasificar» alone', (
      tester,
    ) async {
      await _connector(tester, const [
        {'slug': 'a', 'name': 'Uno'},
        {'slug': 'b', 'name': 'Dos', 'facet': 'something-new'},
      ]);
      expect(
        find.text(_s.cphToolFacetUnclassified.toUpperCase()),
        findsOneWidget,
      );
      expect(find.text(_s.conDetFacetRead.toUpperCase()), findsNothing);
      expect(find.text(_s.conDetFacetDanger.toUpperCase()), findsNothing);
    });
  });

  group('Servidor MCP', () {
    CapabilityItem docs({String auth = '', String source = 'config'}) =>
        CapabilityItem.mcpServer({
          'name': 'docs',
          'transport': 'http',
          'url': 'https://u:pw-fake@mcp.example.com/sse?api_key=fake-key',
          'enabled': true,
          'source': source,
          'tools': ['list_docs', 'delete_doc'],
        })!.copyWith(disclosure: CapabilityDisclosure(authType: auth));

    Future<ScriptedRest> open(
      WidgetTester tester,
      CapabilityItem item, {
      bool readOnly = false,
    }) async {
      final rest = ScriptedRest();
      await setPhone(tester);
      await tester.pumpWidget(
        spanishApp(
          CapabilityDetailScreen(
            key: UniqueKey(),
            item: item,
            readOnly: readOnly,
            repository: repoOf(
              rest,
              rpc: (method, _) async => {
                'servers': [
                  {'name': 'docs', 'status': 'connected', 'tools': 4},
                ],
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return rest;
    }

    String allText(WidgetTester tester) => tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data ?? t.textSpan?.toPlainText() ?? '')
        .join('\n');

    testWidgets('initial, name, live state; address, type and a masked '
        'header; the tools without a switch', (tester) async {
      await open(tester, docs(auth: 'header'));
      expect(find.byKey(const ValueKey('con-det-initial')), findsOneWidget);
      expect(find.text('D'), findsOneWidget);
      expect(
        find.textContaining('${_s.cphMcpStatusConnected} · 4 herramientas'),
        findsOneWidget,
      );
      final header = tester.widget<HermesListRow>(
        find.byKey(const ValueKey('con-det-header')),
      );
      expect(header.title, _s.conDetMcpHeader);
      expect(header.value, 'Authorization $sppMask');
      final address = tester.widget<HermesListRow>(
        find.byKey(const ValueKey('con-det-address')),
      );
      expect(address.value, 'https://mcp.example.com/sse?…');
      final text = allText(tester);
      for (final secret in ['pw-fake', 'fake-key']) {
        expect(text, isNot(contains(secret)), reason: secret);
      }
      expect(
        tester
            .widget<HermesListRow>(find.byKey(const ValueKey('con-det-type')))
            .value,
        'HTTP',
      );
      // The log is a debugging aid, hidden without `dev_diagnostics`
      // (owner, 30 nov; capability_detail_screen_test covers it on).
      expect(find.text(_s.conDetMcpViewLog), findsNothing);
      for (final tool in ['list_docs', 'delete_doc']) {
        final row = find.byKey(ValueKey('con-det-tool-$tool'));
        expect(row, findsOneWidget);
        expect(
          find.descendant(of: row, matching: find.byType(Switch)),
          findsNothing,
        );
      }
      // No facet for MCP tools: none is drawn as dangerous by its name.
      final primary = Theme.of(
        tester.element(find.byKey(const ValueKey('con-det-tool-delete_doc'))),
      ).hermes.textPrimary;
      expect(
        tester
            .widget<Text>(
              find.descendant(
                of: find.byKey(const ValueKey('con-det-tool-delete_doc')),
                matching: find.text('delete_doc'),
              ),
            )
            .style
            ?.color,
        primary,
      );
    });

    testWidgets('no header row when the server does not say there is one', (
      tester,
    ) async {
      await open(tester, docs());
      expect(find.byKey(const ValueKey('con-det-header')), findsNothing);
    });

    testWidgets('«Quitar servidor» removes it on the server, and is the only '
        'way to it (not in «…» too)', (tester) async {
      final rest = await open(tester, docs());
      await tester.tap(find.byTooltip(_s.cphMore));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('cph-action-remove')), findsNothing);
      expect(find.byKey(const ValueKey('cph-action-disable')), findsOneWidget);
      await tester.tapAt(Offset.zero);
      await tester.pumpAndSettle();

      final remove = find.byKey(const ValueKey('con-det-remove'));
      await tester.ensureVisible(remove);
      await tester.pumpAndSettle();
      final button = tester.widget<OutlinedButton>(remove);
      final error = Theme.of(tester.element(remove)).hermes.error;
      expect(
        button.style!.foregroundColor!.resolve(const <WidgetState>{}),
        error,
      );
      expect(find.text(_s.conDetMcpRemove), findsOneWidget);
      await tester.tap(remove);
      await tester.pumpAndSettle();
      expect(rest.mutations, ['DELETE mcp/servers/docs']);
    });

    testWidgets('a server its plugin owns has no «Quitar servidor» and says '
        'whose it is', (tester) async {
      await open(tester, docs(source: 'plugin'));
      expect(find.byKey(const ValueKey('con-det-remove')), findsNothing);
      expect(find.byKey(const ValueKey('con-det-source')), findsOneWidget);
    });

    testWidgets('read-only: no «Quitar servidor», no «…», the lock tag', (
      tester,
    ) async {
      final rest = await open(tester, docs(), readOnly: true);
      expect(find.byKey(const ValueKey('con-det-remove')), findsNothing);
      expect(find.byTooltip(_s.cphMore), findsNothing);
      expect(find.byKey(const ValueKey('cph-detail-readonly')), findsOneWidget);
      expect(find.text(_s.cphReadOnly), findsOneWidget);
      expect(rest.mutations, isEmpty);
    });
  });

  group('Registro', () {
    const agentLines = [
      '2026-11-29 10:41:02,104 INFO tools.mcp_tool: docs: connecting to '
          'https://mcp.example.com/sse?api_key=fake-key',
      '2026-11-29 10:42:08,551 ERROR tools.mcp_tool: docs timed out, '
          'Authorization: Bearer fake-bearer-value',
      '  File "x.py", line 3, in call token=fake-trace-token',
      '2026-11-29 10:42:09,002 WARNING tools.mcp_tool: docs: retrying',
    ];

    Future<void> open(
      WidgetTester tester,
      List<String> lines, {
      bool stdio = false,
    }) async {
      final rest = ScriptedRest()..gets['logs'] = {'lines': lines};
      await setPhone(tester);
      await tester.pumpWidget(
        spanishApp(
          McpLogsScreen(repository: repoOf(rest), server: 'docs', stdio: stdio),
        ),
      );
      await tester.pumpAndSettle();
    }

    String shown(WidgetTester tester) => tester
        .widget<SelectableText>(find.byKey(const ValueKey('cph-logs-text')))
        .textSpan!
        .toPlainText();

    testWidgets('each line with the time it carries; «Errores» keeps what '
        'the server logged as ERROR, still masked', (tester) async {
      await open(tester, agentLines);
      expect(find.text('${_s.conDetLogsTitle} · docs'), findsOneWidget);
      var text = shown(tester);
      expect(text, contains('10:41:02  tools.mcp_tool: docs: connecting'));
      expect(text, contains('https://mcp.example.com/sse?…'));
      expect(text, isNot(contains('2026-11-29')));
      expect(text, isNot(contains(',104')));
      expect(find.byKey(const ValueKey('cph-logs-no-time')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('cph-logs-filter-errors')));
      await tester.pumpAndSettle();
      text = shown(tester);
      expect(text, contains('10:42:08  ERROR tools.mcp_tool: docs timed out'));
      // The traceback line under it belongs to that record.
      expect(text, contains('File "x.py"'));
      expect(text, isNot(contains('connecting')));
      expect(text, isNot(contains('retrying')));
      for (final secret in [
        'fake-key',
        'fake-bearer-value',
        'fake-trace-token',
      ]) {
        expect(text, isNot(contains(secret)), reason: secret);
      }
      // The error line in the theme's error colour.
      final error = Theme.of(
        tester.element(find.byKey(const ValueKey('cph-logs-text'))),
      ).hermes.error;
      final spans = <TextSpan>[];
      tester
          .widget<SelectableText>(find.byKey(const ValueKey('cph-logs-text')))
          .textSpan!
          .visitChildren((span) {
            if (span is TextSpan) spans.add(span);
            return true;
          });
      final errorSpan = spans.firstWhere(
        (span) => (span.text ?? '').startsWith('ERROR'),
      );
      expect(errorSpan.style?.color, error);
    });

    testWidgets('no line marked as an error: says so', (tester) async {
      await open(tester, [agentLines.first]);
      await tester.tap(find.byKey(const ValueKey('cph-logs-filter-errors')));
      await tester.pumpAndSettle();
      expect(find.text(_s.conDetLogsNoErrors), findsOneWidget);
      expect(find.byKey(const ValueKey('cph-logs-text')), findsNothing);
    });

    testWidgets('lines with no time and no level: no chips, no made-up '
        'time, and a note that says so', (tester) async {
      await open(tester, const ['connected, 4 tools', 'tool list_docs 0.2 s']);
      expect(
        find.byKey(const ValueKey('cph-logs-filter-errors')),
        findsNothing,
      );
      expect(find.text(_s.conDetLogsNoTime), findsOneWidget);
      expect(shown(tester), 'connected, 4 tools\ntool list_docs 0.2 s');
    });

    testWidgets('a stdio server\'s own stderr has no level: no «Errores»', (
      tester,
    ) async {
      await open(tester, const [
        "2026-11-29 10:00:00,100 ===== starting MCP server 'docs' =====",
        '2026-11-29 10:00:01,200 ✓ Server initialized with 4 tools',
      ], stdio: true);
      expect(
        find.byKey(const ValueKey('cph-logs-filter-errors')),
        findsNothing,
      );
      expect(shown(tester), contains('10:00:01  ✓ Server initialized'));
    });
  });

  group('parseMcpLogLines', () {
    test('masks the whole raw line before splitting it', () {
      final lines = parseMcpLogLines(const [
        '2026-11-29 10:42:08,551 ERROR x: Authorization: Bearer abcdefghijkl',
      ], mask: sppMaskLogLine);
      expect(lines.single.time, '10:42:08');
      expect(lines.single.level, 'ERROR');
      expect(lines.single.isError, isTrue);
      expect(lines.single.text, 'ERROR x: Authorization: $sppMask');
    });

    test('a line without a stamp has no time; WARNING is not an error', () {
      final lines = parseMcpLogLines(const [
        '2026-11-29 10:00:00,000 WARNING x: slow',
        'continuation',
        'error: this word is not a level',
      ], mask: (line) => line);
      expect(lines[1].time, isEmpty);
      expect(lines[1].level, 'WARNING');
      expect(lines.any((line) => line.isError), isFalse);
    });

    test('days are kept apart when the lines span more than one', () {
      final lines = parseMcpLogLines(const [
        '2026-11-28 23:59:59,000 INFO x: a',
        '2026-11-29 00:00:01,000 INFO x: b',
      ], mask: (line) => line);
      expect(lines.map((line) => line.date), ['2026-11-28', '2026-11-29']);
      expect(lines.first.text, 'x: a');
    });
  });
}
