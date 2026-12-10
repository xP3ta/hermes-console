// vivo-1458 · pieza 1: el propietario, «cerrado y si le doy que pueda leerlo» y
// «¿por qué no lo hacemos como T3?». T3 no tiene ajuste: el pensamiento nace
// cerrado siempre y se abre al tocar. Fuera «Colapsar pensamiento» y su
// almacén (ReasoningDisclosurePrefs); que no vuelva por otra puerta.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('no queda el almacén del ajuste ni su interruptor en Ajustes', () {
    expect(
      File('lib/core/services/reasoning_disclosure_prefs.dart').existsSync(),
      isFalse,
    );
    final offenders = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final source = entity.readAsStringSync();
      if (source.contains('ReasoningDisclosurePrefs') ||
          source.contains('settings-reasoning-collapsed')) {
        offenders.add(entity.path);
      }
    }
    expect(offenders, isEmpty);
  });
}
