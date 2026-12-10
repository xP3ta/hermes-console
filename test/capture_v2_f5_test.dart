// Barrido visual F5 (solo captura): «Nuevo hilo», «Traer un repositorio»,
// «¿Dónde trabaja?», la huella y «Añadir equipo». SEGUNDO_NIVEL_DIR=<carpeta>
// escribe PNG; SEGUNDO_NIVEL_THEME=light para el tema claro.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_actions.dart'
    show workFullWarnedKey;
import 'package:hermes_android/core/console_agents/ui/work/work_add_host_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_clone_sheet.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_hosts_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_new_sheet.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

/// The hosts of the mock: the server, a confirmed laptop and a test server
/// not confirmed yet.
Map<String, dynamic> _hosts() {
  final hosts = FakeConsoleAgentsServer.resultOf('hosts.list');
  final list = hosts['hosts'] as List<dynamic>;
  list.add({
    'id': 'ssh_Pruebas0AAAAAAAAAAAAA',
    'kind': 'ssh',
    'label': 'Servidor de pruebas',
    'host': 'pruebas.example',
    'user': 'me',
    'port': 22,
    'fingerprint': 'SHA256:7Jq3xK9pVw2mT0aYc4Hn8LbRd5eFg1uZs6oXi3QkN+A',
    'trusted': false,
    'last_ok_at': null,
  });
  return hosts;
}

Widget _newThread(FakeWork env) => WorkNewScreen(
  connection: env.connection,
  feed: WorkFeed.acquire(env.connection, hub: env.hub),
  hub: env.hub,
  folder: '/home/me/proyectos/tienda',
);

void main() {
  setUpAll(loadAppFonts);
  setUp(
    () => SharedPreferences.setMockInitialValues({workFullWarnedKey: true}),
  );
  tearDown(() => WorkFeed.disposeShared());

  for (final (name, size) in const [
    ('', Size(412, 915)),
    ('-fold', Size(770, 1020)),
  ]) {
    testWidgets('F5 hilo nuevo$name', (tester) async {
      await _view(tester, size);
      final env = FakeWork();
      await tester.pumpWidget(_frame(_newThread(env)));
      await settle(tester);
      await _shot(tester, 'F5-01-hilo-nuevo$name');
      await endWork(tester);
    });
  }

  testWidgets('F5 clonar', (tester) async {
    await _view(tester, const Size(412, 915));
    final env = FakeWork();
    await tester.pumpWidget(
      _frame(
        WorkCloneScreen(
          feed: WorkFeed.acquire(env.connection, hub: env.hub),
          url: 'https://github.com/acme/tienda.git',
          parent: '/proyectos',
        ),
      ),
    );
    await settle(tester);
    await _shot(tester, 'F5-02-clonar');
    await endWork(tester);
  });

  testWidgets('F5 dónde trabaja y huella', (tester) async {
    await _view(tester, const Size(412, 915));
    final env = FakeWork();
    env.client.answers['hosts.list'] = (_) => _hosts();
    await tester.pumpWidget(
      _frame(WorkHostsSheet(connection: env.connection, hub: env.hub)),
    );
    await settle(tester);
    await _shot(tester, 'F5-03-donde');
    await tester.tap(
      find.byKey(const ValueKey('work-host-confirm-ssh_Pruebas0AAAAAAAAAAAAA')),
    );
    await settle(tester);
    await _shot(tester, 'F5-04-huella');
    await endWork(tester);
  });

  testWidgets('F5 añadir equipo', (tester) async {
    await _view(tester, const Size(412, 915));
    final env = FakeWork();
    await tester.pumpWidget(
      _frame(
        WorkAddHostScreen(feed: WorkFeed.acquire(env.connection, hub: env.hub)),
      ),
    );
    await settle(tester);
    await tester.enterText(
      find.byKey(const ValueKey('work-add-host-label')),
      'Portátil del taller',
    );
    await settle(tester);
    await _shot(tester, 'F5-05-anadir-equipo');
    await tester.tap(find.byKey(const ValueKey('work-add-host-key-path')));
    await settle(tester);
    await _shot(tester, 'F5-06-anadir-equipo-ruta');
    await endWork(tester);
  });

  testWidgets('F5 equipos (desde el menú)', (tester) async {
    await _view(tester, const Size(412, 915));
    final env = FakeWork();
    env.client.answers['hosts.list'] = (_) => _hosts();
    await tester.pumpWidget(
      _frame(
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () =>
                    openWorkHosts(context, env.connection, hub: env.hub),
                child: const Text('equipos'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('equipos'));
    await settle(tester);
    await _shot(tester, 'F5-07-equipos');
    await endWork(tester);
  });
}
