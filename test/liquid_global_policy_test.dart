import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/glass_strip.dart';
import 'package:hermes_android/core/design/liquid_glass.dart';
import 'package:hermes_android/core/design/tokens.dart';
import 'package:hermes_android/core/widgets/frosted_backdrop.dart';
import 'package:hermes_android/core/theme/app_theme.dart';

Widget _host(Widget child, {bool reduced = false, bool contrast = false}) =>
    MaterialApp(
      theme: AppTheme.fromId('classic-dark'),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(disableAnimations: reduced, highContrast: contrast),
        child: child!,
      ),
      home: Scaffold(body: Center(child: child)),
    );

Widget _piece({double width = 200, double height = 44, Widget? child}) =>
    Builder(
      builder: (context) => HermesGlassPiece(
        shape: const StadiumBorder(),
        child: ColoredBox(
          color: HermesGlassStrip.of(context)?.veil ?? Colors.black,
          child: SizedBox(width: width, height: height, child: child),
        ),
      ),
    );

int _layers(WidgetTester tester) =>
    tester.layers.whereType<BackdropFilterLayer>().length;

void main() {
  final originalValidated = FrostedBackdropPolicy.liquidGpuValidated.value;
  setUp(() {
    FrostedBackdropPolicy.liquidGpuValidated.value = false;
    FrostedBackdropPolicy.knownHighEnd.value = true;
    FrostedBackdropPolicy.blurAllowed.value = true;
    FrostedBackdropPolicy.reducedPerformance.value = false;
  });
  tearDown(() {
    FrostedBackdropPolicy.liquidGpuValidated.value = originalValidated;
    FrostedBackdropPolicy.knownHighEnd.value = false;
    FrostedBackdropPolicy.blurAllowed.value = true;
    FrostedBackdropPolicy.reducedPerformance.value = false;
  });

  // solido-1459: no GPU report brings the glass back. The strip still
  // holds its piece, but it neither filters, nor hands out a veil, nor
  // loads the liquid shader.
  testWidgets('unmeasured GPU: solid strip, no filter, no liquid load', (
    tester,
  ) async {
    final loads = HermesLiquidShader.loadAttempts;
    await tester.pumpWidget(
      _host(HermesGlassStrip(liquid: HermesLiquid.header, child: _piece())),
    );
    await tester.pump();
    expect(_layers(tester), 0);
    final piece = tester.element(find.byType(HermesGlassPiece));
    expect(HermesGlassStrip.contains(piece), isTrue);
    expect(HermesGlassStrip.debugShaderActive(piece), isFalse);
    expect(HermesGlassStrip.of(piece), isNull);
    expect(HermesLiquidShader.loadAttempts, loads);
  });

  // r150-contraste (the owner): the system's high contrast no longer changes the
  // look (HermesContrast.isHigh is always false). The no filter of the
  // 'contrast' case below still holds because every surface is solid anyway
  // (solido-1459), not because of high contrast.
  for (final reason in [
    'motion',
    'contrast (ignored: solid anyway)',
    'battery',
    'transparency',
  ]) {
    testWidgets('$reason veto survives liquid opt-in, with no filter/load', (
      tester,
    ) async {
      FrostedBackdropPolicy.liquidGpuValidated.value = true;
      if (reason == 'battery') {
        FrostedBackdropPolicy.reducedPerformance.value = true;
      }
      if (reason == 'transparency') {
        FrostedBackdropPolicy.blurAllowed.value = false;
      }
      final loads = HermesLiquidShader.loadAttempts;
      await tester.pumpWidget(
        _host(
          FrostedBackdrop.glass(
            liquid: HermesLiquid.pill,
            borderRadius: BorderRadius.circular(22),
            child: const SizedBox(width: 200, height: 44),
          ),
          reduced: reason == 'motion',
          contrast: reason == 'contrast (ignored: solid anyway)',
        ),
      );
      await tester.pump();
      expect(_layers(tester), 0);
      expect(HermesLiquidShader.loadAttempts, loads);
    });
  }

  // solido-1459: the legacy glass and the liquid band of one zone are both
  // solid: no filter at all, the band hands out no glass, and the legacy
  // glass is the chrome's opaque surface (solido-1464: no veil any more)
  // with the chrome's hairline.
  testWidgets('legacy glass and liquid bands of one zone are both solid', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FrostedBackdrop.glass(
              zone: FrostedZone.bottom,
              zonePriority: 1,
              borderRadius: BorderRadius.circular(22),
              child: const SizedBox(width: 200, height: 44),
            ),
            HermesGlassStrip(
              zone: FrostedZone.bottom,
              liquid: HermesLiquid.dock,
              child: _piece(),
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    expect(_layers(tester), 0);
    expect(
      HermesGlassStrip.of(tester.element(find.byType(HermesGlassPiece))),
      isNull,
    );
    final colors = AppTheme.fromId('classic-dark').hermes;
    final legacy = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('frosted-glass')),
    );
    final decoration = legacy.decoration as BoxDecoration;
    expect(decoration.color!.a, 1);
    expect(decoration.color, HermesChrome.of(colors).opaque);
    expect(decoration.border, Border.all(color: HermesChrome.of(colors).line));
  });

  testWidgets('large overlay has opaque backing and no filter', (tester) async {
    FrostedBackdropPolicy.liquidGpuValidated.value = true;
    final loads = HermesLiquidShader.loadAttempts;
    await tester.pumpWidget(
      _host(
        HermesGlassStrip(
          zone: FrostedZone.overlay,
          liquid: HermesLiquid.overlay,
          maxFilterArea: 1000,
          child: Builder(
            builder: (context) => HermesGlassPiece(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(22),
              ),
              child: ColoredBox(
                color: HermesGlassStrip.of(context)?.veil ?? Colors.black,
                child: const SizedBox(width: 300, height: 400),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(_layers(tester), 0);
    expect(HermesLiquidShader.loadAttempts, loads);
  });

  // solido-1459: whatever the legacy member's tint or sigma, nobody in the
  // zone filters and the band never hands out glass; the legacy fill is
  // its tint when opaque, the tint laid on the page (opaque) when it is
  // translucent, with a sigma or without one (solido-1464: a tint of its
  // own is laid on the page, opaque also with no sigma).
  testWidgets('opaque or zero-sigma legacy member: the zone stays solid live', (
    tester,
  ) async {
    final tint = ValueNotifier<Color>(const Color(0xFF222222));
    final sigma = ValueNotifier<double>(16);
    addTearDown(tint.dispose);
    addTearDown(sigma.dispose);
    await tester.pumpWidget(
      _host(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ValueListenableBuilder<Color>(
              valueListenable: tint,
              builder: (_, fill, _) => ValueListenableBuilder<double>(
                valueListenable: sigma,
                builder: (_, value, _) => FrostedBackdrop(
                  tint: fill,
                  sigma: value,
                  zone: FrostedZone.bottom,
                  zonePriority: 5,
                  borderRadius: BorderRadius.circular(22),
                  builder: (_, fill) => ColoredBox(
                    color: fill,
                    child: const SizedBox(width: 200, height: 44),
                  ),
                ),
              ),
            ),
            HermesGlassStrip(
              zone: FrostedZone.bottom,
              liquid: HermesLiquid.dock,
              child: _piece(),
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    final piece = tester.element(find.byType(HermesGlassPiece));
    final colors = AppTheme.fromId('classic-dark').hermes;
    Color legacyFill() => tester
        .widget<ColoredBox>(
          find.descendant(
            of: find.byType(FrostedBackdrop),
            matching: find.byType(ColoredBox),
          ),
        )
        .color;
    expect(HermesGlassStrip.of(piece), isNull);
    expect(_layers(tester), 0);
    expect(legacyFill(), const Color(0xFF222222));
    tint.value = const Color(0xCC222222);
    await tester.pump();
    expect(_layers(tester), 0, reason: 'no band filters, not even this frame');
    await tester.pump();
    expect(HermesGlassStrip.of(piece), isNull);
    expect(_layers(tester), 0);
    expect(
      legacyFill(),
      Color.alphaBlend(const Color(0xCC222222), colors.background),
    );
    expect(legacyFill().a, 1);
    sigma.value = 0;
    await tester.pump();
    expect(_layers(tester), 0);
    await tester.pump();
    expect(HermesGlassStrip.of(piece), isNull);
    expect(_layers(tester), 0);
    expect(
      legacyFill(),
      Color.alphaBlend(const Color(0xCC222222), colors.background),
    );
    expect(legacyFill().a, 1);
  });

  // solido-1459: solid before, during and after the veto; the veto still
  // keeps the field's state, its text and its geometry.
  testWidgets('live veto keeps field state, text and geometry', (tester) async {
    final text = TextEditingController(text: 'borrador');
    addTearDown(text.dispose);
    const fieldKey = ValueKey('field');
    await tester.pumpWidget(
      _host(
        HermesGlassStrip(
          liquid: HermesLiquid.header,
          child: _piece(
            child: TextField(key: fieldKey, controller: text),
          ),
        ),
      ),
    );
    final state = tester.state(find.byKey(fieldKey));
    final rect = tester.getRect(find.byKey(fieldKey));
    final piece = find.byType(HermesGlassPiece);
    expect(_layers(tester), 0);
    expect(HermesGlassStrip.of(tester.element(piece)), isNull);
    FrostedBackdropPolicy.blurAllowed.value = false;
    await tester.pump();
    expect(_layers(tester), 0);
    expect(HermesGlassStrip.of(tester.element(piece)), isNull);
    expect(tester.state(find.byKey(fieldKey)), same(state));
    expect(tester.getRect(find.byKey(fieldKey)), rect);
    expect(text.text, 'borrador');
    FrostedBackdropPolicy.blurAllowed.value = true;
    await tester.pump();
    expect(_layers(tester), 0);
    expect(HermesGlassStrip.of(tester.element(piece)), isNull);
    expect(tester.state(find.byKey(fieldKey)), same(state));
    expect(tester.getRect(find.byKey(fieldKey)), rect);
  });

  // solido-1459: a measured, known high-end GPU with the shader supported
  // used to reach liquid; now no report reaches glass or liquid.
  testWidgets(
    'no device report reaches glass or liquid: the tier is always chrome',
    (tester) async {
      late BuildContext context;
      await tester.pumpWidget(
        _host(
          Builder(
            builder: (value) {
              context = value;
              return const SizedBox();
            },
          ),
        ),
      );
      HermesGlassTier tier(bool supported) =>
          FrostedBackdropPolicy.tierIn(context, shaderSupported: supported);
      expect(FrostedBackdropPolicy.blursIn(context), isFalse);
      expect(tier(true), HermesGlassTier.chrome);
      FrostedBackdropPolicy.liquidGpuValidated.value = true;
      expect(tier(false), HermesGlassTier.chrome);
      FrostedBackdropPolicy.knownHighEnd.value = false;
      expect(tier(true), HermesGlassTier.chrome);
      FrostedBackdropPolicy.knownHighEnd.value = true;
      expect(tier(true), HermesGlassTier.chrome);
      expect(FrostedBackdropPolicy.blursIn(context), isFalse);
      FrostedBackdropPolicy.blurAllowed.value = false;
      expect(tier(true), HermesGlassTier.chrome);
      expect(FrostedBackdropPolicy.blursIn(context), isFalse);
    },
  );
}
