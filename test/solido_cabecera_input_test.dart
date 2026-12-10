// solido-1459, tramo 2 (el propietario, tras probar en el Fold: «el input sigue
// igual, el cristal igual»; v39 móvil 3): los botones de la cabecera, el
// compositor y las píldoras sobre el input son un relleno plano y opaco con
// borde fino. Sin brillo ni degradado ni halo del gel, y sin sombra (la app
// oficial no la tiene). Igual en todo móvil.
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/gel_surface.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/design/tokens.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/floating_chat_header.dart';
import 'package:hermes_android/core/widgets/frosted_backdrop.dart';
import 'package:hermes_android/core/widgets/hermes_premium_ui.dart';

const _size = 96.0;

Widget _boundary(String id, Widget child) => RepaintBoundary(
  key: ValueKey(id),
  child: SizedBox.square(
    dimension: _size,
    child: Center(child: child),
  ),
);

Widget _scene(ThemeData theme) => MaterialApp(
  theme: theme,
  home: Scaffold(
    body: Wrap(
      children: [
        _boundary(
          'boton',
          FloatingHeaderButton(
            icon: HIcons.menu_rounded,
            tooltip: 'Lista',
            onPressed: () {},
          ),
        ),
        _boundary(
          'boton-activo',
          FloatingHeaderButton(
            icon: HIcons.menu_rounded,
            tooltip: 'Vistas',
            toggled: true,
            onPressed: () {},
          ),
        ),
        _boundary(
          'compositor',
          const SizedBox(
            width: 80,
            child: HermesComposerSurface(child: SizedBox(height: 48)),
          ),
        ),
        _boundary(
          'pildora',
          SizedBox(
            width: 80,
            height: 40,
            child: FrostedBackdrop.glass(
              zone: FrostedZone.bottom,
              borderRadius: BorderRadius.circular(20),
              child: const SizedBox.expand(),
            ),
          ),
        ),
        _boundary(
          'gel-acento',
          const SizedBox.square(
            dimension: 48,
            child: HermesGelSurface(
              tone: HermesGelTone.accent,
              pressable: false,
              child: SizedBox.expand(),
            ),
          ),
        ),
      ],
    ),
  ),
);

/// Sombras que pinta cualquier caja de la escena.
List<String> _shadows(WidgetTester tester) => [
  for (final box in tester.widgetList<DecoratedBox>(
    find.descendant(
      of: find.byType(Scaffold),
      matching: find.byType(DecoratedBox),
    ),
  ))
    switch (box.decoration) {
      BoxDecoration(:final boxShadow?) when boxShadow.isNotEmpty =>
        '$boxShadow',
      ShapeDecoration(:final shadows?) when shadows.isNotEmpty => '$shadows',
      _ => null,
    },
].nonNulls.toList();

/// Los colores distintos del interior de la pieza (lejos del borde y del
/// icono): uno solo si el relleno es plano.
Future<Set<int>> _interior(WidgetTester tester, String id) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(ValueKey(id)),
  );
  final colors = await tester.runAsync(() async {
    final image = await boundary.toImage();
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    final bytes = data!.buffer.asUint32List();
    final width = boundary.size.width.toInt();
    final found = <int>{};
    const c = _size / 2;
    // Un anillo de puntos a 13-16 dp del centro: dentro de una pieza de
    // 40-48 dp y lejos de su borde antialiasado (20-22 dp), fuera del
    // icono (un glifo de 24 dp no pasa de 9 dp en horizontal ni de 6 en
    // vertical).
    for (final (dx, dy) in [
      (-11.0, -11.0),
      (11.0, -11.0),
      (-11.0, 11.0),
      (11.0, 11.0),
      (-13.0, 0.0),
      (13.0, 0.0),
    ]) {
      final x = (c + dx).toInt();
      final y = (c + dy * (id == 'pildora' ? 0.6 : 1)).toInt();
      found.add(bytes[y * width + x]);
    }
    return found;
  });
  return colors!;
}

void main() {
  for (final id in ['classic-dark', 'console-light']) {
    group('cabecera e input sólidos ($id)', () {
      final theme = AppTheme.fromId(id);

      testWidgets('sin sombra en cabecera, compositor y píldoras', (
        tester,
      ) async {
        await tester.pumpWidget(_scene(theme));
        await tester.pump();
        expect(_shadows(tester), isEmpty);
        expect(HermesChrome.floatingShadow, isEmpty);
      });

      for (final piece in [
        'boton',
        'boton-activo',
        'compositor',
        'pildora',
        'gel-acento',
      ]) {
        testWidgets('$piece: relleno plano, sin brillo ni degradado', (
          tester,
        ) async {
          await tester.pumpWidget(_scene(theme));
          await tester.pump();
          expect(await _interior(tester, piece), hasLength(1));
        });
      }
    });
  }

  test('el gel es plano por token: sin brillo, bordes de luz ni halo', () {
    expect(HermesGel.solid, isTrue);
  });
}
