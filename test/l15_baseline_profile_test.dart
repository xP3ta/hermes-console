// L15 · E8 perfil de arranque (estudio ChatGPT, H5: su APK lleva un
// `baseline.prof` de 73.247 B). El release 1.4.0 de Console lleva 2.523 B y
// el 1.4.3, 2.136 B: solo las reglas que traen las librerías androidx
// (`profileinstaller` llega por `androidx.activity`). Ninguna regla es de
// Console: ni su `Application`, ni su actividad, ni el arranque del motor de
// Flutter que ambas recorren antes del primer fotograma.
//
// AGP compila `src/main/baseline-prof.txt` dentro de
// `assets/dexopt/baseline.prof` en las variantes con R8 (reescribe los
// nombres ofuscados). El Dart ya va en AOT (`libapp.so`): esto solo toca dex.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const String _profile = 'android/app/src/main/baseline-prof.txt';

// HRF (human readable format): `[HSP]*L<clase>;` o `…;->método(args)ret`, con
// `**` como comodín de métodos y firmas.
final RegExp _rule = RegExp(
  r'^(?:[HSP]{1,3})?L[A-Za-z0-9_$/]+;(?:->[A-Za-z0-9_$<>*]+\([^)\s]*\)\S+)?$',
);

List<String> _rules() => File(_profile)
    .readAsLinesSync()
    .map((l) => l.trim())
    .where((l) => l.isNotEmpty && !l.startsWith('#'))
    .toList();

void main() {
  test('Console lleva su propio perfil de arranque', () {
    expect(File(_profile).existsSync(), isTrue, reason: _profile);
  });

  test('cada regla es válida para el compilador de perfiles', () {
    final bad = _rules().where((r) => !_rule.hasMatch(r)).toList();
    expect(bad, isEmpty);
  });

  test('cubre la aplicación, la actividad y el arranque del motor', () {
    final manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();
    final namespace = RegExp(
      r'namespace\s*=\s*"([^"]+)"',
    ).firstMatch(File('android/app/build.gradle.kts').readAsStringSync())!
        .group(1)!
        .replaceAll('.', '/');
    // Las clases que el sistema arranca, sacadas del manifiesto.
    final entry = [
      for (final name in [
        RegExp(r'<application[^>]*android:name="\.([A-Za-z]+)"'),
        RegExp(r'<activity\s+android:name="\.(MainActivity)"'),
      ])
        'L$namespace/${name.firstMatch(manifest)!.group(1)};',
    ];
    // La base de la actividad (hoy FlutterFragmentActivity), del Kotlin.
    final activity = File(
      'android/app/src/main/kotlin/$namespace/MainActivity.kt',
    ).readAsStringSync();
    final base = RegExp(
      r'class MainActivity\s*:\s*([A-Za-z]+)\(',
    ).firstMatch(activity)!.group(1)!;
    final baseImport = RegExp(
      'import ([a-z.]+)\\.$base\n',
    ).firstMatch(activity)!.group(1)!.replaceAll('.', '/');
    final engine = [
      'L$baseImport/$base;',
      'Lio/flutter/embedding/android/FlutterFragment;',
      'Lio/flutter/embedding/android/FlutterActivityAndFragmentDelegate;',
      'Lio/flutter/embedding/engine/FlutterEngine;',
      'Lio/flutter/embedding/engine/FlutterJNI;',
      'Lio/flutter/embedding/engine/loader/FlutterLoader;',
      'Lio/flutter/plugins/GeneratedPluginRegistrant;',
    ];
    final rules = _rules();
    for (final klass in [...entry, ...engine]) {
      // La clase y todos sus métodos, en caliente y de arranque.
      expect(rules, contains(klass), reason: klass);
      expect(
        rules.any((r) => r.startsWith('HS') && r.contains('$klass->**(**)**')),
        isTrue,
        reason: '$klass->**(**)**',
      );
    }
  });
}
