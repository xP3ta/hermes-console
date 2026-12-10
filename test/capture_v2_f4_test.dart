// Barrido visual F4 (solo captura, sin afirmaciones): «Conectores», la
// pantalla de GitHub (cuenta y repositorios) y un repositorio (Issues | PR),
// contra aprobado/v2/02-conectores.png y 03-github-issues.png. Un móvil de
// 412 dp; SEGUNDO_NIVEL_DIR=<carpeta> escribe PNG, SEGUNDO_NIVEL_THEME=light
// el tema claro.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/capabilities/capabilities_screen.dart';
import 'package:hermes_android/core/capabilities/connector_vendor_icon.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_repos_view.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart'
    show TuiGatewayRpcError;
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'capabilities/capabilities_fakes.dart' show populatedServer, repoOf;
import 'console_agents/support/fake_console_agents_server.dart';
import 'console_agents/support/hilos_redesign_support.dart' show loadAppFonts;
import 'console_agents/support/work_fake_client.dart';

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

/// The mock's apps: Linear expired, Notion connected, Gmail to connect,
/// Slack turned off, and GitHub through the server's `gh` (ana).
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
      return {
        'connectors': [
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

FakeWork _env() {
  final env = FakeWork(
    features: [...FakeConsoleAgentsServer.allFeatures, 'repos'],
  );
  env.client.answers['forges.status'] = (p) => p['source'] == 'github'
      ? {'installed': true, 'signed_in': true, 'user': 'ana'}
      : {'installed': false, 'signed_in': false, 'user': null};
  final now = DateTime.now().millisecondsSinceEpoch / 1000;
  env.client.answers['repos.list'] = (_) => {
    'repos': [
      {
        'name_with_owner': 'acme/tienda',
        'description': 'La tienda en línea',
        'private': true,
        'updated_at': now - 86400,
        'forge': 'github',
        'url': 'https://github.com/acme/tienda',
      },
      {
        'name_with_owner': 'acme/web',
        'description': 'La web pública',
        'private': false,
        'updated_at': now - 2 * 86400,
        'forge': 'github',
        'url': 'https://github.com/acme/web',
      },
    ],
    'more': false,
  };
  env.client.answers['issues.list'] = (p) => {
    'items': p['kind'] == 'prs'
        ? [
            {
              'number': 42,
              'title': 'Arreglar el inicio de sesión',
              'state': 'open',
              'url': 'https://github.com/acme/tienda/pull/42',
              'author': 'ana',
              'updated': now - 3600,
              'labels': <Object>[],
            },
          ]
        : [
            {
              'number': 41,
              'title': 'Sesión caduca a las 2 horas',
              'state': 'open',
              'url': 'https://github.com/acme/tienda/issues/41',
              'author': 'ana',
              'updated': now - 86400,
              'labels': [
                {'name': 'bug', 'color': 'd73a4a'},
              ],
            },
            {
              'number': 38,
              'title': 'Exportar pedidos a Excel',
              'state': 'open',
              'url': 'https://github.com/acme/tienda/issues/38',
              'author': 'pepe',
              'updated': now - 3 * 86400,
              'labels': <Object>[],
            },
            {
              'number': 36,
              'title': 'Botón de ayuda sin etiqueta',
              'state': 'open',
              'url': 'https://github.com/acme/tienda/issues/36',
              'author': 'luis',
              'updated': now - 5 * 86400,
              'labels': [
                {'name': 'a11y', 'color': '0e8a16'},
              ],
            },
          ],
    'more': false,
  };
  return env;
}

Widget _connectors(FakeWork env) => CapabilitiesScreen(
  repository: repoOf(populatedServer(), rpc: _hosted),
  readOnly: false,
  connectorsOnly: true,
  searchDebounce: Duration.zero,
  connection: env.connection,
  workHub: env.hub,
);

void main() {
  setUpAll(loadAppFonts);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugForgetVendorIcons();
    debugConnectorIconFetch = (_) async => null;
  });
  tearDown(() {
    debugConnectorIconFetch = null;
    WorkFeed.disposeShared();
  });

  testWidgets('F4 conectores (lista)', (tester) async {
    await _view(tester);
    final env = _env();
    await tester.pumpWidget(_frame(_connectors(env)));
    await settle(tester);
    await settle(tester);
    await _shot(tester, 'F4-01-conectores');
    await endWork(tester);
  });

  testWidgets('F4 GitHub (cuenta y repositorios)', (tester) async {
    await _view(tester);
    final env = _env();
    await tester.pumpWidget(_frame(_connectors(env)));
    await settle(tester);
    await settle(tester);
    final card = find.byKey(const ValueKey('conn-card-github'));
    await tester.ensureVisible(card);
    await tester.tap(card);
    await settle(tester);
    await _shot(tester, 'F4-02-github');
    await endWork(tester);
  });

  for (final prs in [false, true]) {
    testWidgets('F4 repositorio (${prs ? 'PR' : 'Issues'})', (tester) async {
      await _view(tester);
      final env = _env();
      await tester.pumpWidget(
        _frame(
          WorkRepoScreen(
            connection: env.connection,
            feed: WorkFeed.acquire(env.connection, hub: env.hub),
            hub: env.hub,
            viewer: 'ana',
            repo: const WorkRepo(
              nameWithOwner: 'acme/tienda',
              private: true,
              url: 'https://github.com/acme/tienda',
            ),
          ),
        ),
      );
      await settle(tester);
      if (prs) {
        await tester.tap(find.byKey(const ValueKey('conn-repo-tab-prs')));
        await settle(tester);
      }
      await _shot(tester, prs ? 'F4-04-repo-pr' : 'F4-03-repo-issues');
      await endWork(tester);
    });
  }
}
