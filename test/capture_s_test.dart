// Family S captures (only pictures, no assertions): the second-level screens
// that open from Hilos and Conectores, at 412 dp and on an unfolded Fold
// (770×1020 dp upright: an estimate, density ≈2.4). SEGUNDO_NIVEL_DIR=<dir>
// writes PNG; SEGUNDO_NIVEL_THEME=light uses the light theme.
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
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'capabilities/capabilities_fakes.dart' show ScriptedRest, repoOf;
import 'console_agents/support/fake_console_agents_server.dart';
import 'console_agents/support/hilos_redesign_support.dart' show loadAppFonts;
import 'console_agents/support/work_fake_client.dart';

final _dir = Platform.environment['SEGUNDO_NIVEL_DIR'];
final _light = Platform.environment['SEGUNDO_NIVEL_THEME'] == 'light';
final _key = GlobalKey();

const _sizes = <String, Size>{'412': Size(412, 915), 'fold': Size(770, 1020)};

Widget _frame(Widget home) => RepaintBoundary(
  key: _key,
  child: workApp(home, theme: _light ? AppTheme.hermesRedLight : null),
);

void _view(WidgetTester tester, Size size) {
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
    final file = File('$_dir/${_light ? 'claro' : 'oscuro'}/S-$name.png')
      ..createSync(recursive: true);
    file.writeAsBytesSync(data!.buffer.asUint8List());
  });
}

/// The gateway as the coordinator's sweep fakes it: a top-level `kind`
/// (not the contract's `layers`) and tools with `write`, not `facet`.
Future<Map<String, dynamic>> _sweepGateway(
  String m,
  Map<String, dynamic> p,
) async => switch (m) {
  'connectors.policy.get' => {
    'kind': 'user',
    'revision': 'r1',
    'body': {
      'mode': 'allow',
      'disabled_connectors': <String>[],
      'tools': <String, dynamic>{},
    },
  },
  'connectors.tools' => {
    'tools': [
      {'slug': 'list_repos', 'name': 'Listar repositorios', 'write': false},
      {'slug': 'create_issue', 'name': 'Crear incidencia', 'write': true},
      {'slug': 'delete_repo', 'name': 'Borrar repositorio', 'write': true},
      {'slug': 'merge_pr', 'name': 'Fusionar pull request', 'write': true},
    ],
  },
  _ => throw StateError('sin respuesta para $m'),
};

/// The gateway as the contract says (`gateway-contract.openrpc.json`): a
/// member layer the user can edit, tools by facet.
Future<Map<String, dynamic>> _contractGateway(
  String m,
  Map<String, dynamic> p,
) async => switch (m) {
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
  'connectors.tools' => {
    'connector': 'github',
    'tools': [
      {'slug': 'list_repos', 'name': 'Listar repositorios', 'facet': 'read'},
      {'slug': 'get_issue', 'name': 'Leer una incidencia', 'facet': 'read'},
      {'slug': 'create_issue', 'name': 'Crear incidencia', 'facet': 'write'},
      {'slug': 'merge_pr', 'name': 'Fusionar pull request', 'facet': 'write'},
      {
        'slug': 'delete_repo',
        'name': 'Borrar repositorio',
        'facet': 'destructive',
      },
      {'slug': 'misc', 'name': 'Consultar la API', 'facet': 'unclassified'},
    ],
  },
  _ => throw StateError('sin respuesta para $m'),
};

void main() {
  setUpAll(loadAppFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => WorkFeed.disposeShared());

  for (final MapEntry(key: size, value: dp) in _sizes.entries) {
    testWidgets('conector: detalle con el fake del barrido ($size)', (
      tester,
    ) async {
      _view(tester, dp);
      await tester.pumpWidget(
        _frame(
          ConnectorDetailScreen(
            connector: const HostedConnector(
              slug: 'github',
              name: 'GitHub',
              connected: true,
            ),
            repository: repoOf(ScriptedRest(), rpc: _sweepGateway),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _shot(tester, '01-conector-fake-barrido-$size');
    });

    testWidgets('conector: detalle editable ($size)', (tester) async {
      _view(tester, dp);
      await tester.pumpWidget(
        _frame(
          ConnectorDetailScreen(
            connector: const HostedConnector(
              slug: 'github',
              name: 'GitHub',
              connected: true,
            ),
            repository: repoOf(ScriptedRest(), rpc: _contractGateway),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _shot(tester, '01b-conector-editable-$size');
    });

    testWidgets('mcp: registro ($size)', (tester) async {
      _view(tester, dp);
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
      await _shot(tester, '02-mcp-registro-$size');
    });

    testWidgets('mcp: registro vacío ($size)', (tester) async {
      _view(tester, dp);
      final rest = ScriptedRest()..gets['logs'] = {'lines': <String>[]};
      await tester.pumpWidget(
        _frame(
          McpLogsScreen(repository: repoOf(rest), server: 'docs', stdio: false),
        ),
      );
      await tester.pumpAndSettle();
      await _shot(tester, '02b-mcp-vacio-$size');
    });

    testWidgets('hilo nuevo ($size)', (tester) async {
      _view(tester, dp);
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
      await _shot(tester, '03-hilo-nuevo-$size');
      await endWork(tester);
    });

    testWidgets('clonar ($size)', (tester) async {
      _view(tester, dp);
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
      await _shot(tester, '04-clonar-$size');
      await endWork(tester);
    });

    testWidgets('dónde se trabaja ($size)', (tester) async {
      _view(tester, dp);
      final env = FakeWork();
      env.client.answers['hosts.list'] = (_) {
        final result = FakeConsoleAgentsServer.resultOf('hosts.list');
        (result['hosts'] as List).add({
          'id': 'ssh_NuevoAAAAAAAAAAAAAAAAA',
          'kind': 'ssh',
          'label': 'Equipo nuevo',
          'host': 'nuevo.example',
          'user': 'me',
          'port': 22,
          'fingerprint': 'SHA256:bnVldm8gZXF1aXBvIGRlIHBydWViYQ',
          'trusted': false,
        });
        return result;
      };
      await tester.pumpWidget(
        _frame(WorkHostsSheet(connection: env.connection, hub: env.hub)),
      );
      await settle(tester);
      await _shot(tester, '05-donde-$size');
      await endWork(tester);
    });
  }
}
