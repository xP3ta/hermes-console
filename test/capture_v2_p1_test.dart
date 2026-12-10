// Barrido visual de la familia P1 (solo captura): el chat del perfil con un
// proceso en segundo plano, dos subagentes de Hermes y un hilo trabajando, en
// un móvil de 412×915. SEGUNDO_NIVEL_DIR=<carpeta> escribe PNG;
// SEGUNDO_NIVEL_THEME=light, en claro.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'console_agents/hilos/p1_one_pill_support.dart';
import 'console_agents/support/hilos_redesign_support.dart' show loadAppFonts;

final _dir = Platform.environment['SEGUNDO_NIVEL_DIR'];
final _light = Platform.environment['SEGUNDO_NIVEL_THEME'] == 'light';

Future<void> _shot(WidgetTester tester, String name) async {
  if (_dir == null) return;
  await tester.pump(const Duration(milliseconds: 400));
  await tester.runAsync(() async {
    var object = tester.renderObject(find.byType(Navigator).first);
    while (object is! RenderRepaintBoundary) {
      object = object.parent!;
    }
    final image = await object.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('$_dir/${_light ? 'claro' : 'oscuro'}/$name.png')
      ..createSync(recursive: true);
    file.writeAsBytesSync(data!.buffer.asUint8List());
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    if (_dir != null) await loadAppFonts();
  });

  testWidgets('P1: el chat del perfil con proceso, subagentes y un hilo', (
    tester,
  ) async {
    p1Channels();
    final fixture = await mountP1Chat(tester, light: _light);
    await _shot(tester, 'P1-chat-perfil');
    // Lo que se abre al tocar la píldora (o la cápsula, antes).
    final pill = p1WorkPills.evaluate().isNotEmpty ? p1WorkPills : p1OldCapsule;
    if (pill.evaluate().isNotEmpty) {
      await tester.tap(pill.first);
      await p1Settle(tester, 6);
      await _shot(tester, 'P1-chat-perfil-hoja');
      await tester.tapAt(const Offset(200, 60));
      await p1Settle(tester, 4);
    }
    if (p1OldCapsule.evaluate().isNotEmpty) {
      await tester.tap(p1OldCapsule);
      await p1Settle(tester, 6);
      await _shot(tester, 'P1-chat-perfil-hoja-capsula');
      await tester.tapAt(const Offset(200, 60));
      await p1Settle(tester, 4);
    }
    // Sin hilos: solo lo de Hermes.
    await unmountP1Chat(tester, fixture);
  });

  testWidgets('P1: sin hilos, solo proceso y subagentes', (tester) async {
    p1Channels();
    final fixture = await mountP1Chat(tester, light: _light, hilos: false);
    await _shot(tester, 'P1-chat-perfil-sin-hilos');
    await unmountP1Chat(tester, fixture);
  });
}
