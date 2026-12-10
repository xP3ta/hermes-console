// L2 · «marco redondo en TODAS las pantallas» (el propietario, 04-dic): toda cabecera
// de pantalla es la del chat (FloatingChatHeader) o HermesAppBar, que pinta
// su marco. Un AppBar de Material sin envolver pinta la banda plana de su
// tema, así que no queda ninguno fuera de estas excepciones, cada una con
// su motivo.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Dónde sí puede quedar un AppBar de Material, y por qué.
const Map<String, String> _allowed = {
  // La propia HermesAppBar construye uno por dentro.
  'lib/core/widgets/hermes_app_bar.dart': 'es HermesAppBar',
  // Visores a pantalla completa sobre negro o la cámara: no son páginas.
  'lib/core/widgets/artifact_viewer/pdf_document_view.dart': 'visor de PDF',
  'lib/core/scan/document_scan_screen.dart': 'escáner (cámara)',
};

void main() {
  test('ninguna pantalla pinta la banda plana de un AppBar de Material', () {
    final raw = RegExp(r'(?<![A-Za-z_])AppBar\(');
    final found = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final path = entity.path.replaceAll(r'\', '/');
      if (_allowed.containsKey(path)) continue;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i].trimLeft();
        if (line.startsWith('//')) continue;
        if (raw.hasMatch(line)) found.add('$path:${i + 1}');
      }
    }
    // ignore: avoid_print
    print(
      'AppBar de Material sin envolver: ${found.length}\n${found.join('\n')}',
    );
    expect(found, isEmpty, reason: 'esperado 0, actual ${found.length}');
  });
}
