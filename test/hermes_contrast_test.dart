// r150-contraste (the owner, 2026-12-06): the app looks THE SAME on every phone,
// whatever the system's contrast setting says.
//
// Measured on a Pixel 9 Pro and a Fold with the same APK (14069): with
// Android's contrast slider at a moderate value (`settings secure
// contrast_level=0.5`) Flutter hands the app `MediaQuery.highContrast ==
// true`, and the app drew itself flat: the effort bar of «Modelo y sesión»
// became a plain track instead of the squares with the orb, the ambient page
// light and the glass look of the surfaces went away, and the dock turned
// opaque. With `contrast_level=0.0` the Pixel painted exactly like the Fold.
//
// Every test here pumps the same piece twice, with high contrast off and on,
// and asserts the SAME result: high contrast must not change the look.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/config/feature_flags.dart';
import 'package:hermes_android/core/design/ambient_backdrop.dart';
import 'package:hermes_android/core/design/hermes_contrast.dart';
import 'package:hermes_android/core/services/ssh_profile_presence.dart';
import 'package:hermes_android/core/shell/dock_geometry.dart';
import 'package:hermes_android/core/shell/gesture_dock.dart';
import 'package:hermes_android/core/shell/gesture_dock_state.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/theme/glass_look.dart';
import 'package:hermes_android/core/widgets/hermes_reasoning_pill.dart';
import 'package:hermes_android/core/widgets/hermes_ui.dart';
import 'package:hermes_android/core/widgets/reasoning_squares_track.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _levels = [
  HermesReasoningLevel('none', 'Off'),
  HermesReasoningLevel('low', 'Low'),
  HermesReasoningLevel('medium', 'Medium'),
  HermesReasoningLevel('high', 'High'),
];

/// [child] under a MediaQuery that says [highContrast]. Null leaves the
/// MediaQuery the view gives (the platform's accessibility features).
Widget _app(Widget child, {bool? highContrast, ThemeData? theme}) =>
    MaterialApp(
      theme: theme ?? AppTheme.fromId('console'),
      locale: const Locale('es'),
      localizationsDelegates: Strings.localizationsDelegates,
      supportedLocales: Strings.supportedLocales,
      builder: highContrast == null
          ? null
          : (context, home) => MediaQuery(
              data: MediaQuery.of(context).copyWith(highContrast: highContrast),
              child: home!,
            ),
      home: Scaffold(body: child),
    );

Widget _pill() => Center(
  child: SizedBox(
    width: 360,
    child: HermesReasoningPill(
      levels: _levels,
      value: 'medium',
      title: 'Razonamiento',
      defaultLabel: 'Por defecto',
      onChanged: (_) {},
    ),
  ),
);

/// What the look depends on, read under the pumped MediaQuery.
({bool glass, bool soft}) _look(WidgetTester tester) {
  final context = tester.element(find.byKey(const ValueKey('probe')));
  return (
    glass: HermesGlassLook.of(context) != null,
    soft: HermesSoftLight.applies(context),
  );
}

final _ambientPaint = find
    .descendant(
      of: find.byType(HermesAmbientBackdrop),
      matching: find.byType(CustomPaint),
    )
    .first;

GestureDockController get _dockController => GestureDockController.instance;

void _phone(WidgetTester tester) {
  tester.view.devicePixelRatio = 3;
  tester.view.physicalSize = const Size(1080, 2340);
  tester.view.viewPadding = const FakeViewPadding(bottom: 72);
  tester.view.padding = const FakeViewPadding(bottom: 72);
  addTearDown(tester.view.reset);
}

Widget _dock() => Stack(
  fit: StackFit.expand,
  children: [
    GestureDock(
      current: GestureDockTab.home,
      onTab: {
        GestureDockTab.home: null,
        GestureDockTab.create: () {},
        GestureDockTab.projects: () {},
        GestureDockTab.settings: () {},
      },
      onActivity: () {},
      onEdit: () {},
      needsYou: () => false,
    ),
  ],
);

Future<void> _dockGone(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  _dockController.resetForTesting(
    settings: const GestureDockSettings(
      tabs: GestureDockTab.legacyDefaultLayout,
    ),
  );
  await tester.pump(const Duration(seconds: 20));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    GlassLookPrefs.debugUse(GlassLookPrefs.inMemory(GlassLevel.full));
    HermesAmbient.enabled = true;
  });

  tearDown(() {
    GlassLookPrefs.debugUse(null);
    HermesAmbient.enabled = true;
  });

  group('one decision', () {
    for (final highContrast in [false, true]) {
      testWidgets('HermesContrast.isHigh is false with the system\'s high '
          'contrast $highContrast', (tester) async {
        await tester.pumpWidget(
          _app(
            const SizedBox(key: ValueKey('probe')),
            highContrast: highContrast,
          ),
        );
        final context = tester.element(find.byKey(const ValueKey('probe')));
        expect(MediaQuery.highContrastOf(context), highContrast);
        expect(HermesContrast.isHigh(context), isFalse);
      });
    }

    test('no piece of lib/ reads the platform\'s high contrast on its own', () {
      final reads = RegExp(
        r'[Hh]ighContrastOf\(|\.highContrast\b|accessibilityFeatures',
      );
      final stray = <String>[];
      for (final file in Directory('lib').listSync(recursive: true)) {
        if (file is! File || !file.path.endsWith('.dart')) continue;
        if (file.path.endsWith('hermes_contrast.dart')) continue;
        final lines = file.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final line = lines[i].trimLeft();
          if (line.startsWith('//')) continue;
          if (reads.hasMatch(line)) stray.add('${file.path}:${i + 1}: $line');
        }
      }
      expect(stray, isEmpty, reason: 'ask HermesContrast.isHigh instead');
    });
  });

  group('«Modelo y sesión»: the effort bar', () {
    for (final highContrast in [false, true]) {
      testWidgets('high contrast $highContrast: the squares with the orb, '
          'never the plain track', (tester) async {
        await tester.pumpWidget(_app(_pill(), highContrast: highContrast));
        // The squares animate: pump, never settle.
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(ReasoningSquaresTrack), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('the platform\'s own high contrast (Android contrast_level '
        '0.5 on the Pixel) leaves the squares too', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(highContrast: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await tester.pumpWidget(_app(_pill()));
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        MediaQuery.highContrastOf(tester.element(find.byType(Scaffold))),
        isTrue,
        reason: 'the platform does report high contrast',
      );
      expect(find.byType(ReasoningSquaresTrack), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('the glass look and the ambient light', () {
    testWidgets('the surfaces wear the same glass with high contrast', (
      tester,
    ) async {
      const probe = SizedBox(key: ValueKey('probe'));
      await tester.pumpWidget(_app(probe, highContrast: false));
      final normal = _look(tester);
      // Otherwise the comparison below proves nothing.
      expect(normal.glass, isTrue, reason: 'console at the full level');
      expect(normal.soft, isTrue);
      await tester.pumpWidget(_app(probe, highContrast: true));
      expect(_look(tester), normal);
    });

    testWidgets('a light theme keeps its soft light with high contrast', (
      tester,
    ) async {
      GlassLookPrefs.debugUse(GlassLookPrefs.inMemory(GlassLevel.off));
      const probe = SizedBox(key: ValueKey('probe'));
      final theme = AppTheme.fromId('classic');
      await tester.pumpWidget(_app(probe, highContrast: false, theme: theme));
      final normal = _look(tester);
      expect(normal.soft, isTrue, reason: 'classic is a light page');
      await tester.pumpWidget(_app(probe, highContrast: true, theme: theme));
      expect(_look(tester), normal);
    });

    testWidgets('the platform\'s own high contrast keeps the glass', (
      tester,
    ) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(highContrast: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await tester.pumpWidget(_app(const SizedBox(key: ValueKey('probe'))));
      expect(_look(tester), (glass: true, soft: true));
    });

    for (final highContrast in [false, true]) {
      testWidgets('high contrast $highContrast: the page keeps its light '
          '(the page colour and its glow)', (tester) async {
        await tester.pumpWidget(
          _app(
            const HermesAmbientBackdrop(child: SizedBox.expand()),
            highContrast: highContrast,
          ),
        );
        // Two rects: the page colour, then the glow over it. A flat page
        // paints only the first.
        expect(
          tester.renderObject(_ambientPaint),
          paintsExactlyCountTimes(#drawRect, 2),
        );
      });
    }
  });

  group('the dock', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      _dockController.resetForTesting(
        settings: const GestureDockSettings(
          tabs: GestureDockTab.legacyDefaultLayout,
        ),
      );
      DockGeometry.instance.resetForTesting();
      FeatureFlags.instance.resetForTesting();
      SshProfilePresence.instance.value = true;
    });

    tearDown(() => SshProfilePresence.instance.value = false);

    for (final highContrast in [false, true]) {
      testWidgets('high contrast $highContrast: the dock keeps its glass '
          'band, it does not turn opaque', (tester) async {
        _phone(tester);
        await tester.pumpWidget(
          _app(
            _dock(),
            highContrast: highContrast,
            theme: AppTheme.fromId('dark'),
          ),
        );
        await tester.pump();
        expect(_dockController.value.opaque, isFalse);
        expect(
          find.byKey(const ValueKey('gesture-dock-glass')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('gesture-dock-opaque')), findsNothing);
        expect(
          find.byKey(const ValueKey('gesture-dock-create-glass')),
          findsOneWidget,
        );
        await _dockGone(tester);
      });
    }
  });
}
