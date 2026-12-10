// Evidencia visual de L7 (es, oscuro) a 390 y 630 dp: Ajustes entero, la
// pantalla que abre cada fila de Aspecto, Chat y voz, Datos y el recorrido,
// Temas, y las subpantallas que se abren desde Aspecto (Mascotas, Dock y
// Personajes), tocando su fila como en la app. Las filas se leen de Ajustes,
// así que la misma prueba sirve para el antes y el después. Escribe los PNG
// solo con L7_SHOTS_DIR; si no, es una prueba de maquetación (sin
// excepciones). Datos sintéticos.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/app_settings_screen.dart';
import 'package:hermes_android/core/screens/themes_screen.dart';
import 'package:hermes_android/core/screens/tools_hub_screen.dart';
import 'package:hermes_android/core/services/ssh_profile_presence.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import 'support/design_shots.dart' show loadDesignFonts;
import 'support/nav_harness.dart';

const _shotKey = ValueKey('l7-shot');

/// The rows whose screens are shot, besides Ajustes itself: every row of
/// Aspecto (four before L7, one after) and the ones L7 moved.
bool _shot(HermesToolDestination row, Strings s) =>
    row.group == s.navGroupLook ||
    const {'chat', 'voice-app', 'data', 'cache', 'tour'}.contains(row.id);

Future<void> _pump(WidgetTester tester, Widget home, Size size) async {
  navView(tester, size: size);
  await tester.pumpWidget(
    RepaintBoundary(
      key: _shotKey,
      child: KeyedSubtree(key: UniqueKey(), child: navApp(home)),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _save(WidgetTester tester, String name) async {
  final dir = Platform.environment['L7_SHOTS_DIR'];
  if (dir == null || dir.isEmpty) return;
  final boundary =
      tester.renderObject(find.byKey(_shotKey)) as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    Directory(dir).createSync(recursive: true);
    File('$dir/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
  });
}

void main() {
  setUpAll(loadDesignFonts);
  setUp(() => SshProfilePresence.instance.value = true);
  tearDown(() => SshProfilePresence.instance.value = false);

  for (final width in [390.0, 630.0]) {
    final dp = width.round();

    testWidgets('$dp dp: Ajustes y la pantalla de cada fila de Aspecto, '
        'Chat y voz, Datos y Ayuda', (tester) async {
      final manager = await navManager();
      await _pump(
        tester,
        AppSettingsScreen(connection: navConnection(), connManager: manager),
        Size(width, 1900),
      );
      expect(tester.takeException(), isNull);
      await _save(tester, 'ajustes-$dp');

      final hub = find.byType(ToolsHubScreen);
      final s = Strings.of(tester.element(hub));
      final rows = [
        for (final row in tester.widget<ToolsHubScreen>(hub).destinations)
          if (_shot(row, s)) row,
      ];
      final screens = {
        for (final row in rows) row.id: row.builder(tester.element(hub)),
      };
      for (final MapEntry(key: id, value: screen) in screens.entries) {
        await _pump(tester, screen, Size(width, 3600));
        expect(tester.takeException(), isNull, reason: id);
        await _save(tester, 'fila-$id-$dp');
      }

      await _pump(tester, const ThemesScreen(), Size(width, 2400));
      expect(tester.takeException(), isNull);
      await _save(tester, 'temas-$dp');

      // What Aspecto opens, reached by tapping its row. A row the tree does
      // not have (the one before L7 has no `lfl-pets`) is skipped.
      final aspecto = screens['appearance']!;
      for (final MapEntry(key: name, value: key) in const {
        'mascotas': 'lfl-pets',
        'dock': 'settings-dock',
        'personajes': 'settings-characters',
      }.entries) {
        await _pump(tester, aspecto, Size(width, 3600));
        final row = find.byKey(ValueKey(key));
        if (row.evaluate().isEmpty) continue;
        await tester.tap(row);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull, reason: name);
        await _save(tester, 'aspecto-$name-$dp');
      }
    });
  }
}
