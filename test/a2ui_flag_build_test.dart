// SPDX-License-Identifier: GPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 Hermes Console contributors
//
// A2UI prototype: the cards can be turned on only in a QA build
// (`--dart-define=HERMES_FLAVOR=qa --dart-define=HERMES_A2UI_CARDS=true`).
// Release builds define HERMES_FLAVOR=full or play only, so the flag is a
// compile-time false there and the whole feature is tree-shaken.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/config/feature_flags.dart';
import 'package:hermes_android/core/config/flavor.dart';

void main() {
  test('only a QA build that asks for it may turn the cards on', () {
    expect(a2uiCardsBuildAllowed(flavor: 'qa', requested: true), isTrue);
    expect(a2uiCardsBuildAllowed(flavor: 'qa', requested: false), isFalse);
    for (final release in ['full', 'play']) {
      expect(
        a2uiCardsBuildAllowed(flavor: release, requested: true),
        isFalse,
        reason: release,
      );
    }
  });

  test('a build without the defines has them off', () {
    expect(kA2uiCardsBuildEnabled, isFalse);
  });

  test('the app starts with the build\'s answer', () {
    // flutter_test_config leaves this flag alone; suites turn it on locally.
    expect(FeatureFlags.instance.a2uiCards, kA2uiCardsBuildEnabled);
  });

  test('no release build script asks for QA or for the cards', () {
    for (final path in [
      'tool/release/double_build.sh',
      'tool/release/public_build_binding.py',
      'tool/release/play_build_binding.py',
      'tool/release/double_build_manifest.py',
      '.github/workflows/build-apk.yml',
    ]) {
      final source = File(path).readAsStringSync();
      expect(source, isNot(contains('HERMES_FLAVOR=qa')), reason: path);
      expect(source, isNot(contains('HERMES_A2UI_CARDS')), reason: path);
    }
  });

  test('the flag is a compile-time constant, not a runtime switch', () {
    // A runtime initializer would keep the feature in release (TFA could
    // not prove it false): +640 KiB of AOT measured with it on.
    // Whitespace-insensitive: a reflow by `dart format` must not break it.
    String flat(String path) =>
        File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), '');
    expect(
      flat('lib/core/config/feature_flags.dart'),
      contains('boola2uiCards=kA2uiCardsBuildEnabled;'),
    );
    expect(
      flat('lib/core/config/flavor.dart'),
      contains(
        "constboolkA2uiCardsBuildEnabled=kHermesFlavor=='qa'&&"
        "bool.fromEnvironment('HERMES_A2UI_CARDS',defaultValue:false);",
      ),
    );
    // Nothing in the app writes it: only suites turn it on.
    final writers = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .where((f) => RegExp(r'\.a2uiCards\s*=').hasMatch(f.readAsStringSync()))
        .map((f) => f.path)
        .toList();
    expect(writers, isEmpty);
  });
}
