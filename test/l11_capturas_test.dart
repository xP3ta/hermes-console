// L11 · capturas (solo evidencia, sin afirmaciones de diseño): la lista de
// Conversaciones como hilos de T3 (con «Terminados» plegado y abierto) y la
// cabecera del chat en un repositorio, a 390 y 630 dp, en Console oscuro y
// claro. L11_SHOTS_DIR=<carpeta> escribe los PNG; sin ella es una prueba
// de maquetación (sin excepciones). Datos sintéticos, con fechas
// relativas a ahora.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/git_review_controller.dart';

import 'console_agents/support/hilos_redesign_support.dart' show loadAppFonts;
import 'support/l11_hilo_support.dart';

final _dir = Platform.environment['L11_SHOTS_DIR'];
const _themes = {'console': 'oscuro', 'console-light': 'claro'};
const _widths = [390.0, 630.0];

Future<void> _save(WidgetTester tester, String name) async {
  expect(tester.takeException(), isNull);
  final dir = _dir;
  if (dir == null || dir.isEmpty) return;
  // Images (the profile's sprite) decode outside the fake clock: let them
  // arrive before the shot.
  for (var i = 0; i < 3; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 150)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
  final boundary =
      tester.renderObject(find.byKey(l11Shot).first) as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    Directory(dir).createSync(recursive: true);
    File('$dir/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadAppFonts);
  tearDown(GitStatusCache.instance.clear);

  for (final width in _widths) {
    for (final MapEntry(key: themeId, value: tema) in _themes.entries) {
      final tag = '${width.toInt()}-$tema';

      testWidgets('conversaciones $tag', (tester) async {
        await l11PumpList(
          tester,
          sessions: l11Sessions(),
          width: width,
          themeId: themeId,
        );
        await _save(tester, 'conversaciones-$tag');
        // «Terminados» opened, where it exists.
        final shelf = find.byKey(const ValueKey('session-settled-shelf'));
        if (shelf.evaluate().isNotEmpty) {
          await tester.tap(shelf);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          await _save(tester, 'conversaciones-terminados-$tag');
        }
        await l11Unmount(tester);
      });

      testWidgets('chat en un repositorio $tag', (tester) async {
        await l11PumpChat(
          tester,
          gateway: L11GitGateway(status: l11RepoStatus),
          width: width,
          themeId: themeId,
        );
        await _save(tester, 'chat-repo-$tag');
        await l11Unmount(tester);
      });
    }
  }
}
