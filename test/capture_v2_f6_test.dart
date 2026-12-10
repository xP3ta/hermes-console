// Capturas de la familia F6 (solo captura, sin afirmaciones): el detalle de
// un conector, el de un servidor MCP y su registro, contra la maqueta
// aprobado/v2/07-conector-mcp-registro.png. SEGUNDO_NIVEL_DIR=<carpeta>
// escribe PNG; SEGUNDO_NIVEL_THEME=light las hace en claro.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/capabilities/capability_detail_screen.dart';
import 'package:hermes_android/core/capabilities/capability_models.dart';
import 'package:hermes_android/core/capabilities/connector_detail_screen.dart';
import 'package:hermes_android/core/capabilities/mcp_logs_screen.dart';
import 'package:flutter/services.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'capabilities/capabilities_fakes.dart' show ScriptedRest, repoOf;

final _dir = Platform.environment['SEGUNDO_NIVEL_DIR'];
final _light = Platform.environment['SEGUNDO_NIVEL_THEME'] == 'light';
final _key = GlobalKey();

// The same app as `workApp` (support/work_fake_client.dart), here so the
// capture does not compile the whole of Hilos.
Widget _frame(Widget home) => RepaintBoundary(
  key: _key,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    localizationsDelegates: Strings.localizationsDelegates,
    supportedLocales: Strings.supportedLocales,
    locale: const Locale('es'),
    theme: _light ? AppTheme.hermesRedLight : AppTheme.hermesRedDark,
    home: home,
  ),
);

/// The app's own fonts (as `loadAppFonts` of hilos_redesign_support.dart).
Future<void> _fonts() async {
  for (final (family, asset) in const [
    ('Inter', 'assets/fonts/Inter.ttf'),
    ('JetBrainsMono', 'assets/fonts/JetBrainsMono.ttf'),
    ('HermesSymbols', 'assets/fonts/HermesSymbols.ttf'),
    ('HermesSymbolsFilled', 'assets/fonts/HermesSymbolsFilled.ttf'),
    ('Roboto', 'assets/fonts/Inter.ttf'),
  ]) {
    await (FontLoader(family)..addFont(rootBundle.load(asset))).load();
  }
}

Future<void> _view(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> _shot(WidgetTester tester, String name) async {
  if (_dir == null) return;
  await tester.pump(const Duration(milliseconds: 400));
  await tester.runAsync(() async {
    final boundary =
        _key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('$_dir/${_light ? 'claro' : 'oscuro'}/$name.png')
      ..createSync(recursive: true);
    file.writeAsBytesSync(data!.buffer.asUint8List());
  });
}

/// The gateway's answers in the shapes of the contract: a member layer the
/// user can edit, and tools with the server's own `facet`.
Future<Map<String, dynamic>> _gateway(
  String method,
  Map<String, dynamic> _,
) async => switch (method) {
  'connectors.policy.get' => {
    'layers': [
      {
        'kind': 'member',
        'revision': '01HZX0000000000000000000R1',
        'body': {
          'mode': 'deny',
          'disabled_connectors': <String>[],
          'tools': {
            'github': ['comment', 'merge_pr', 'delete_repo'],
          },
        },
      },
    ],
  },
  'connectors.tools' => {
    'connector': 'github',
    'tools': [
      {'slug': 'list_repos', 'name': 'Listar repositorios', 'facet': 'read'},
      {'slug': 'list_issues', 'name': 'Ver issues y PR', 'facet': 'read'},
      {'slug': 'create_issue', 'name': 'Crear issue', 'facet': 'write'},
      {'slug': 'comment', 'name': 'Comentar', 'facet': 'write'},
      {
        'slug': 'merge_pr',
        'name': 'Fusionar pull request',
        'facet': 'destructive',
      },
      {
        'slug': 'delete_repo',
        'name': 'Borrar repositorio',
        'facet': 'destructive',
      },
      {
        'slug': 'run_workflow',
        'name': 'Lanzar un workflow',
        'facet': 'unclassified',
      },
    ],
  },
  'mcp.servers.status' => {
    'servers': [
      {'name': 'docs', 'status': 'connected', 'tools': 4},
    ],
  },
  _ => throw StateError('sin respuesta para $method'),
};

void main() {
  setUpAll(_fonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final (size, tag) in const [
    (Size(412, 915), ''),
    (Size(770, 1020), '-fold'),
  ]) {
    testWidgets('F6 conector: detalle (GitHub)$tag', (tester) async {
      await _view(tester, size);
      await tester.pumpWidget(
        _frame(
          ConnectorDetailScreen(
            connector: const HostedConnector(
              slug: 'github',
              name: 'GitHub',
              connected: true,
            ),
            repository: repoOf(ScriptedRest(), rpc: _gateway),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _shot(tester, 'F6-01-conector$tag');
    });

    testWidgets('F6 mcp: detalle del servidor (docs)$tag', (tester) async {
      await _view(tester, size);
      await tester.pumpWidget(
        _frame(
          CapabilityDetailScreen(
            item:
                CapabilityItem.mcpServer({
                  'name': 'docs',
                  'transport': 'http',
                  'url': 'https://mcp.example.com/sse',
                  'auth': 'header',
                  'enabled': true,
                  'tools': [
                    'list_docs',
                    'read_doc',
                    'search_docs',
                    'delete_doc',
                  ],
                })!.copyWith(
                  // What `auth: header` gives once CapabilityItem.mcpServer keeps
                  // it (today it keeps only `oauth`): the header row.
                  disclosure: const CapabilityDisclosure(authType: 'header'),
                ),
            repository: repoOf(
              ScriptedRest()..gets['logs'] = {'lines': <String>[]},
              rpc: _gateway,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _shot(tester, 'F6-02-mcp$tag');
    });

    testWidgets('F6 mcp: registro del servidor$tag', (tester) async {
      await _view(tester, size);
      final rest = ScriptedRest()
        ..gets['logs'] = {
          'lines': [
            '2026-11-29 10:41:02,104 INFO tools.mcp_tool: docs: connecting to '
                'https://mcp.example.com/sse?api_key=fake-key',
            '2026-11-29 10:41:03,220 INFO tools.mcp_tool: docs: registered '
                '4 tool(s)',
            '2026-11-29 10:41:20,018 INFO tools.mcp_tool: docs list_docs 0.2 s',
            '2026-11-29 10:42:08,551 ERROR tools.mcp_tool: docs search_docs '
                'timed out (30 s), Authorization: Bearer fake-bearer-value',
            '2026-11-29 10:42:09,002 WARNING tools.mcp_tool: docs: retrying',
            '2026-11-29 10:42:11,730 INFO tools.mcp_tool: docs search_docs '
                '1.1 s',
            'docs: a line without a time of its own',
          ],
        };
      await tester.pumpWidget(
        _frame(
          McpLogsScreen(repository: repoOf(rest), server: 'docs', stdio: false),
        ),
      );
      await tester.pumpAndSettle();
      await _shot(tester, 'F6-03-registro$tag');
    });
  }
}
