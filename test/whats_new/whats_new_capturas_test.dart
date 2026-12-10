// Capturas de «Novedades de esta versión» a 390 y 630 dp con las fuentes
// reales y el tema ambiente de la app. Sin `NOV_SHOTS` solo comprueba que se
// pinta sin errores; con `NOV_SHOTS=<dir>` deja los PNG allí.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/ambient_backdrop.dart';
import 'package:hermes_android/core/screens/about_screen.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/theme/glass_look.dart';
import 'package:hermes_android/core/whats_new/whats_new_entries.dart';
import 'package:hermes_android/core/whats_new/whats_new_sheet.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/design_shots.dart' show loadDesignFonts;

const _shotKey = ValueKey('whats-new-shot');
const _openKey = ValueKey('open-whats-new');

String _dir() {
  const defined = String.fromEnvironment('NOV_SHOTS');
  return defined.isNotEmpty
      ? defined
      : (Platform.environment['NOV_SHOTS'] ?? '');
}

bool _symbolsLoaded = false;

Future<void> _loadFonts() async {
  await loadDesignFonts();
  if (_symbolsLoaded) return;
  for (final family in const ['HermesSymbols', 'HermesSymbolsFilled']) {
    final loader = FontLoader(family)
      ..addFont(rootBundle.load('assets/fonts/$family.ttf'));
    await loader.load();
  }
  _symbolsLoaded = true;
}

Future<void> _settle(WidgetTester tester, [int times = 3]) async {
  for (var i = 0; i < times; i++) {
    await tester.pump(const Duration(milliseconds: 400));
  }
}

Future<void> _pump(
  WidgetTester tester,
  Size size,
  Widget home, {
  double textScale = 1,
}) async {
  await _loadFonts();
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.view.padding = const FakeViewPadding(top: 36, bottom: 24);
  tester.view.viewPadding = const FakeViewPadding(top: 36, bottom: 24);
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    RepaintBoundary(
      key: _shotKey,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: const Locale('es'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        theme: hermesAmbientTheme(AppTheme.fromId('console')),
        builder: (context, child) => GlassLookScope(
          prefs: GlassLookPrefs.shared,
          child: HermesAmbientBackdrop(child: child!),
        ),
        home: home,
      ),
    ),
  );
  await _settle(tester);
}

Future<void> _shot(WidgetTester tester, String name) async {
  expect(tester.takeException(), isNull, reason: name);
  final dir = _dir();
  if (dir.isEmpty) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_shotKey),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    Directory(dir).createSync(recursive: true);
    File('$dir/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
  });
}

Widget _opener() => Builder(
  builder: (context) => Scaffold(
    body: Center(
      child: TextButton(
        key: _openKey,
        onPressed: () => showWhatsNew(
          context,
          release: whatsNewLatest,
          openLink: (_, _) {},
        ),
        child: const SizedBox.square(dimension: 48),
      ),
    ),
  ),
);

ScrollPosition _listPosition(WidgetTester tester) {
  final scrollable = find
      .descendant(
        of: find.byKey(const ValueKey('whats-new-list')),
        matching: find.byType(Scrollable),
      )
      .first;
  return tester.state<ScrollableState>(scrollable).position;
}

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'Console',
      packageName: 'dev.xpetalab.hermes',
      version: '1.5.0',
      buildNumber: '14050',
      buildSignature: '',
    );
  });

  for (final (width, height) in const [(390.0, 844.0), (630.0, 900.0)]) {
    for (final scale in const [1.0, 2.0]) {
      final tag = '${width.toInt()}${scale == 1 ? '' : '-texto200'}';
      testWidgets('captura $tag', (tester) async {
        await _pump(tester, Size(width, height), _opener(), textScale: scale);
        await tester.tap(find.byKey(_openKey));
        await _settle(tester);
        // Página a página, con solape, hasta el final: toda sección sale
        // en alguna captura por larga que sea la lista.
        var page = 1;
        await _shot(tester, 'novedades-$tag-p$page');
        final position = _listPosition(tester);
        while (position.pixels < position.maxScrollExtent) {
          position.jumpTo(
            (position.pixels + position.viewportDimension * 0.75)
                .clamp(0, position.maxScrollExtent)
                .toDouble(),
          );
          await _settle(tester, 2);
          page++;
          await _shot(tester, 'novedades-$tag-p$page');
        }
      });
    }
  }

  testWidgets('captura Acerca de 390', (tester) async {
    await _pump(tester, const Size(390, 844), const AboutScreen());
    await _shot(tester, 'acerca-de-390');
  });
}
