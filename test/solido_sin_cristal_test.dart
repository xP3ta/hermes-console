// solido-1459 (el propietario, v39 móvil 3, «SÓLIDO · como la oficial»): sin
// cristal. Las superficies que flotan (cabecera, compositor, dock, hojas)
// son sólidas con borde fino e iguales en todo móvil: ningún
// BackdropFilter en el árbol ni capa de filtro en el compositor, y el
// mismo aspecto con ahorro de batería, transparencia reducida, blur del
// sistema apagado, poca RAM o gama media que sin ellos.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/glass_strip.dart';
import 'package:hermes_android/core/design/tokens.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/floating_chat_header.dart';
import 'package:hermes_android/core/widgets/frosted_backdrop.dart';
import 'package:hermes_android/core/widgets/hermes_app_bar.dart';

/// Una pieza de cabecera: pinta el velo del cristal si lo hay, si no el
/// relleno del chrome (como las píldoras reales).
class _Piece extends StatelessWidget {
  const _Piece({required this.width});

  final double width;

  @override
  Widget build(BuildContext context) {
    final chrome = HermesChrome.ofContext(context);
    final glass = HermesGlassStrip.of(context);
    return HermesGlassPiece(
      shape: const StadiumBorder(),
      child: Material(
        key: const ValueKey('pieza'),
        color: glass?.veil ?? chrome.fill,
        shape: StadiumBorder(side: BorderSide(color: chrome.line)),
        child: SizedBox(width: width, height: 44),
      ),
    );
  }
}

/// Cabecera (barra de la app y tira de piezas), lista detrás, compositor y
/// dock: las costuras por las que pasan los ~29 usos.
Widget _scene(ThemeData theme) => MaterialApp(
  theme: theme,
  home: Scaffold(
    extendBodyBehindAppBar: true,
    appBar: const HermesAppBar(title: Text('xPeta')),
    body: Stack(
      children: [
        ListView(
          children: [
            for (var i = 0; i < 60; i++)
              ListTile(title: Text('Fila $i que pasa por detrás')),
          ],
        ),
        const Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: 80,
          child: HermesGlassStrip(
            child: Stack(
              children: [
                Positioned(left: 8, top: 24, child: _Piece(width: 44)),
                Positioned(right: 8, top: 24, child: _Piece(width: 96)),
              ],
            ),
          ),
        ),
        Align(
          alignment: Alignment.bottomCenter,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 300,
                height: 48,
                child: FrostedBackdrop.glass(
                  key: const ValueKey('compositor'),
                  zone: FrostedZone.bottom,
                  borderRadius: BorderRadius.circular(24),
                  child: const SizedBox.expand(),
                ),
              ),
              SizedBox(
                width: 300,
                height: 56,
                child: FrostedBackdrop(
                  key: const ValueKey('dock'),
                  sigma: 18,
                  tint: theme.hermes.surface.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(28),
                  builder: (context, fill) => DecoratedBox(
                    key: const ValueKey('dock-fill'),
                    decoration: BoxDecoration(color: fill),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  ),
);

/// Lo que se ve de las costuras: rellenos, bordes y sombras.
List<String> _look(WidgetTester tester) => [
  for (final box in tester.widgetList<DecoratedBox>(
    find.descendant(
      of: find.byType(Scaffold),
      matching: find.byType(DecoratedBox),
    ),
  ))
    '${box.decoration}',
  for (final piece in tester.widgetList<Material>(
    find.byKey(const ValueKey('pieza')),
  ))
    '${piece.color} ${piece.shape}',
];

/// Capas de filtro realmente enviadas al compositor.
Iterable<Layer> _filterLayers(WidgetTester tester) => tester.layers.where(
  (layer) => layer is BackdropFilterLayer || layer is ImageFilterLayer,
);

void _resetPolicy() {
  FrostedBackdropPolicy.reducedPerformance.value = false;
  FrostedBackdropPolicy.blurAllowed.value = true;
  FrostedBackdropPolicy.knownHighEnd.value = false;
  FrostedBackdropPolicy.liquidGpuValidated.value = false;
  FrostedBackdropPolicy.effectCeiling.value = HermesGlassTier.liquid;
}

const _highEnd = <String, Object?>{
  'mediaPerformanceClass': 34,
  'totalMemoryBytes': 12 * 1024 * 1024 * 1024,
};

void main() {
  setUp(_resetPolicy);
  tearDown(_resetPolicy);

  for (final id in ['classic-dark', 'classic-light']) {
    group('sólido ($id)', () {
      final theme = AppTheme.fromId(id);

      testWidgets('ningún BackdropFilter en el árbol ni capa de filtro', (
        tester,
      ) async {
        FrostedBackdropPolicy.apply(_highEnd);
        await tester.pumpWidget(_scene(theme));
        await tester.pump();
        expect(find.byType(BackdropFilter), findsNothing);
        expect(_filterLayers(tester), isEmpty);
      });

      testWidgets('rellenos opacos: nada nítido se ve a través', (
        tester,
      ) async {
        FrostedBackdropPolicy.apply(_highEnd);
        await tester.pumpWidget(_scene(theme));
        await tester.pump();
        final chrome = HermesChrome.of(theme.hermes);
        expect(chrome.fill.a, 1);
        expect(chrome.fill, chrome.opaque);
        final composer =
            tester
                    .widget<DecoratedBox>(
                      find.descendant(
                        of: find.byKey(const ValueKey('compositor')),
                        matching: find.byKey(const ValueKey('frosted-glass')),
                      ),
                    )
                    .decoration
                as BoxDecoration;
        expect(composer.color!.a, 1);
        expect(composer.border, isNotNull, reason: 'borde fino');
        final dock =
            tester
                    .widget<DecoratedBox>(
                      find.byKey(const ValueKey('dock-fill')),
                    )
                    .decoration
                as BoxDecoration;
        expect(dock.color!.a, 1);
        for (final piece in tester.widgetList<Material>(
          find.byKey(const ValueKey('pieza')),
        )) {
          expect(piece.color!.a, 1);
        }
      });

      const reports = <String, Map<String, Object?>>{
        'ahorro de batería': {..._highEnd, 'powerSaveMode': true},
        'transparencia reducida': {..._highEnd, 'reduceTransparency': true},
        'blur del sistema apagado': {..._highEnd, 'windowBlursDisabled': true},
        'poca RAM': {..._highEnd, 'lowRamDevice': true},
        'gama media': {
          'mediaPerformanceClass': 0,
          'totalMemoryBytes': 4 * 1024 * 1024 * 1024,
        },
      };
      for (final MapEntry(key: name, value: report) in reports.entries) {
        testWidgets('mismo aspecto con $name que sin ello', (tester) async {
          FrostedBackdropPolicy.apply(_highEnd);
          await tester.pumpWidget(_scene(theme));
          await tester.pump();
          final base = _look(tester);
          final baseLayers = _filterLayers(tester).length;

          FrostedBackdropPolicy.apply(report);
          await tester.pump();
          await tester.pump();
          expect(_look(tester), base);
          expect(_filterLayers(tester).length, baseLayers);
        });
      }
    });
  }

  test('la cabecera es opaca y se funde 32 dp por debajo', () {
    expect(HermesChrome.headerFade, 32);
    expect(HermesGlassStrip.fadeTail, HermesChrome.headerFade);
    expect(HermesAppBar.scrimTail, HermesChrome.headerFade);
    // barra-1463 (the owner, calcar T3): the chat's own header (and the rooms')
    // has no fade: under its band only the card's 28 dp corners.
    expect(FloatingChatHeader.scrimTail, FloatingChatHeader.panelRadius);
    expect(FloatingChatHeader.panelRadius, HermesRadius.pane);
  });

  testWidgets('la política nunca elige cristal: igual en todo móvil', (
    tester,
  ) async {
    FrostedBackdropPolicy.apply(_highEnd);
    FrostedBackdropPolicy.liquidGpuValidated.value = true;
    late BuildContext context;
    await tester.pumpWidget(
      Builder(
        builder: (c) {
          context = c;
          return const SizedBox();
        },
      ),
    );
    expect(FrostedBackdropPolicy.blursIn(context), isFalse);
    expect(
      FrostedBackdropPolicy.tierIn(context, shaderSupported: true),
      HermesGlassTier.chrome,
    );
  });
}
