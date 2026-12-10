// Barrido visual (solo captura, sin afirmaciones): las pantallas que se abren
// DESDE las de primer nivel de lo nuevo (hilos, conectores, GitHub), en un
// móvil de 412 dp y en tema oscuro. SEGUNDO_NIVEL_DIR=<carpeta> escribe PNG.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/capabilities/capability_models.dart';
import 'package:hermes_android/core/capabilities/connector_detail_screen.dart';
import 'package:hermes_android/core/capabilities/mcp_logs_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_clone_sheet.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_hosts_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_new_sheet.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_scope.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_screen.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/work_hermes/work_git_copy.dart'
    show debugWorkChangesGateway;
import 'package:shared_preferences/shared_preferences.dart';

import 'capabilities/capabilities_fakes.dart' show ScriptedRest, repoOf;
import 'console_agents/support/hilos_redesign_support.dart'
    show loadAppFonts, runningWork;
import 'console_agents/support/work_fake_client.dart';
import 'support/fake_git_hub_gateway.dart';

final _dir = Platform.environment['SEGUNDO_NIVEL_DIR'];
final _light = Platform.environment['SEGUNDO_NIVEL_THEME'] == 'light';
final _key = GlobalKey();

Widget _frame(Widget home) => RepaintBoundary(
  key: _key,
  child: workApp(home, theme: _light ? AppTheme.hermesRedLight : null),
);

Future<void> _view(WidgetTester tester) async {
  tester.view.physicalSize = const Size(412, 915);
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

class _Gw {
  Future<Map<String, dynamic>> call(String m, Map<String, dynamic> p) async {
    switch (m) {
      case 'connectors.policy.get':
        return {
          'kind': 'user',
          'revision': 'r1',
          'body': {
            'mode': 'allow',
            'disabled_connectors': <String>[],
            'tools': <String, dynamic>{},
          },
        };
      case 'connectors.tools':
        return {
          'tools': [
            {
              'slug': 'list_repos',
              'name': 'Listar repositorios',
              'facet': 'read',
            },
            {
              'slug': 'create_issue',
              'name': 'Crear incidencia',
              'facet': 'write',
            },
            {
              'slug': 'delete_repo',
              'name': 'Borrar repositorio',
              'facet': 'destructive',
            },
            {
              'slug': 'merge_pr',
              'name': 'Fusionar pull request',
              'facet': 'destructive',
            },
          ],
        };
    }
    throw StateError('sin respuesta para $m');
  }
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    // The thread's one «Cambios» reads a Git that answers, not a server.
    debugWorkChangesGateway = (_) => FakeGitHubGateway();
  });
  tearDown(() => debugWorkChangesGateway = null);
  tearDown(() => WorkFeed.disposeShared());

  testWidgets('conector: detalle (GitHub)', (tester) async {
    await _view(tester);
    await tester.pumpWidget(
      _frame(
        ConnectorDetailScreen(
          connector: const HostedConnector(
            slug: 'github',
            name: 'GitHub',
            connected: true,
          ),
          repository: repoOf(ScriptedRest(), rpc: _Gw().call),
          readOnly: false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _shot(tester, '01-conector-detalle');
  });

  testWidgets('mcp: registro del servidor', (tester) async {
    await _view(tester);
    final rest = ScriptedRest()
      ..gets['logs'] = {
        'lines': [
          'starting https://mcp.example.com/sse?…',
          'connected, 4 tools',
          'tool list_docs 0.2 s',
        ],
      };
    await tester.pumpWidget(
      _frame(
        McpLogsScreen(repository: repoOf(rest), server: 'docs', stdio: false),
      ),
    );
    await tester.pumpAndSettle();
    await _shot(tester, '02-mcp-registro');
  });

  testWidgets('hilo nuevo (a mano)', (tester) async {
    await _view(tester);
    final env = FakeWork();
    await tester.pumpWidget(
      _frame(
        WorkNewScreen(
          connection: env.connection,
          feed: WorkFeed.acquire(env.connection, hub: env.hub),
          hub: env.hub,
        ),
      ),
    );
    await settle(tester);
    await _shot(tester, '03-hilo-nuevo');
    await endWork(tester);
  });

  testWidgets('clonar un repositorio (Trabajar)', (tester) async {
    await _view(tester);
    final env = FakeWork();
    await tester.pumpWidget(
      _frame(
        WorkCloneScreen(
          feed: WorkFeed.acquire(env.connection, hub: env.hub),
          url: 'https://github.com/acme/tienda.git',
        ),
      ),
    );
    await settle(tester);
    await _shot(tester, '04-clonar');
    await endWork(tester);
  });

  testWidgets('ordenadores (servidores)', (tester) async {
    await _view(tester);
    final env = FakeWork();
    await tester.pumpWidget(
      _frame(WorkHostsSheet(connection: env.connection, hub: env.hub)),
    );
    await settle(tester);
    await _shot(tester, '05-ordenadores');
    await endWork(tester);
  });

  for (final pane in WorkPane.values) {
    if (pane == WorkPane.terminal || pane == WorkPane.files) continue;
    testWidgets('hilo abierto: panel ${pane.name}', (tester) async {
      await _view(tester);
      final env = FakeWork();
      await tester.pumpWidget(
        _frame(
          WorkScreen(
            connection: env.connection,
            workId: runningWork,
            hub: env.hub,
            initialPane: pane,
          ),
        ),
      );
      await settle(tester);
      await _shot(tester, '07-hilo-panel-${pane.name}');
      await endWork(tester);
    });
  }
}
