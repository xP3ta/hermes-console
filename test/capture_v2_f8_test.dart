// Barrido visual F8 (solo captura): ajustes de agentes y «Nuevo hilo». La
// hoja «Continuar una conversación» y la pantalla «Agentes» suelta se
// quitaron (30 nov). SEGUNDO_NIVEL_DIR=<carpeta> escribe PNG;
// SEGUNDO_NIVEL_THEME=light para el tema claro.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/agents_settings_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_actions.dart'
    show workFullWarnedKey;
import 'package:hermes_android/core/console_agents/ui/work/work_new_sheet.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

void main() {
  setUpAll(loadAppFonts);
  setUp(
    () => SharedPreferences.setMockInitialValues({workFullWarnedKey: true}),
  );
  tearDown(() => WorkFeed.disposeShared());

  testWidgets('F8 ajustes de agentes (lo de hoy)', (tester) async {
    await _view(tester, const Size(412, 915));
    final env = FakeWork();
    await tester.pumpWidget(
      _frame(AgentsSettingsScreen(connection: env.connection, hub: env.hub)),
    );
    await settle(tester);
    await _shot(tester, 'F8-00-ajustes-agentes');
    await endWork(tester);
  });

  testWidgets('F8 hilo nuevo', (tester) async {
    await _view(tester, const Size(412, 915));
    final env = FakeWork();
    await tester.pumpWidget(
      _frame(
        WorkNewScreen(
          connection: env.connection,
          feed: WorkFeed.acquire(env.connection, hub: env.hub),
          hub: env.hub,
          folder: '/home/me/work/tienda',
        ),
      ),
    );
    await settle(tester);
    await _shot(tester, 'F8-00-hilo-nuevo');
    await endWork(tester);
  });
}
