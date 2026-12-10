// barra-1463 (el propietario, 2026-12-03, tras abrir T3 en su Pixel): la parte de
// arriba del chat CALCA T3, no la banda con fundido de la maqueta v45.
// T3 (apps/mobile/src/components/ui/ScreenContent.tsx, Android): un
// contenedor `bg-header` y, dentro, la tarjeta del contenido con
// `overflow-hidden rounded-t-[28px]` y `marginHorizontal: 4` solo cuando el
// workspace está dividido (`layout.usesSplitView`: ancho >= 600). La
// cabecera es opaca, el texto se corta contra el borde redondeado de la
// tarjeta, sin fundido ni velo.
//
// Un caso por tipo de chat que monta FloatingChatHeader (principal, perfil,
// agente, hilo, sala), con la configuración de cada llamada. Lo de detrás es
// un color vivo a sangre: cualquier fuga, fundido o velo cambia el píxel.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/design/tokens.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/theme/theme_contrast.dart';
import 'package:hermes_android/core/widgets/floating_chat_header.dart';
import 'package:hermes_android/core/widgets/island.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

const _shot = ValueKey('captura');
const _menu = ValueKey('menu');
const _more = ValueKey('mas');

/// Lo que pasa por detrás: un color que ningún tema usa.
const _vivid = Colors.lime;

class _Kind {
  const _Kind(
    this.name, {
    this.faces = const SizedBox.square(dimension: FloatingChatHeader.faceSize),
    this.overlap = FloatingChatHeader.faceOverlap,
    this.secondary = true,
  });

  final String name;
  final Widget faces;
  final double overlap;
  final bool secondary;
}

/// Cada llamada a FloatingChatHeader: chat_screen.dart (principal, perfil,
/// agente), work_screen.dart (hilo y su agente) y room_header.dart (sala).
const _kinds = <_Kind>[
  _Kind('principal'),
  _Kind('perfil'),
  _Kind('agente'),
  _Kind('hilo', faces: SizedBox.shrink(), secondary: false),
  _Kind('sala', overlap: FloatingChatHeader.roomFaceOverlap, secondary: false),
];

Widget _scene(_Kind kind, ThemeData theme, {required VoidCallback onMenu}) =>
    MaterialApp(
      locale: const Locale('es'),
      localizationsDelegates: Strings.localizationsDelegates,
      supportedLocales: Strings.supportedLocales,
      theme: theme,
      home: RepaintBoundary(
        key: _shot,
        child: Scaffold(
          body: Stack(
            children: [
              const Positioned.fill(child: ColoredBox(color: _vivid)),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: FloatingChatHeader(
                  glass: true,
                  overlap: kind.overlap,
                  faces: kind.faces,
                  leading: FloatingHeaderButton(
                    key: _menu,
                    icon: HIcons.menu_rounded,
                    tooltip: 'Menú',
                    onPressed: onMenu,
                  ),
                  trailingSecondary: kind.secondary
                      ? FloatingHeaderButton(
                          icon: HIcons.view_sidebar_outlined,
                          tooltip: 'Panel',
                          onPressed: () {},
                        )
                      : null,
                  trailing: FloatingHeaderButton(
                    key: _more,
                    icon: HIcons.more_horiz_rounded,
                    tooltip: 'Más',
                    onPressed: () {},
                  ),
                  pill: const ChatIsland(
                    name: 'xPeta',
                    status: IslandStatus.idle,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

void _size(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.view.padding = const FakeViewPadding(top: 24);
  tester.view.viewPadding = const FakeViewPadding(top: 24);
  addTearDown(tester.view.reset);
}

class _Pixels {
  _Pixels(this.bytes, this.width);
  final ByteData bytes;
  final int width;

  Color at(double x, double y) {
    final i = (y.floor() * width + x.floor()) * 4;
    return Color.fromARGB(
      bytes.getUint8(i + 3),
      bytes.getUint8(i),
      bytes.getUint8(i + 1),
      bytes.getUint8(i + 2),
    );
  }
}

Future<_Pixels> _capture(WidgetTester tester) async {
  final boundary =
      tester.renderObject(find.byKey(_shot)) as RenderRepaintBoundary;
  final image = (await tester.runAsync(() => boundary.toImage()))!;
  final bytes = (await tester.runAsync(
    () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
  ))!;
  final pixels = _Pixels(bytes, image.width);
  image.dispose();
  return pixels;
}

Matcher _same(Color expected) => predicate<Color>(
  (c) =>
      (c.r - expected.r).abs() < 2 / 255 &&
      (c.g - expected.g).abs() < 2 / 255 &&
      (c.b - expected.b).abs() < 2 / 255 &&
      c.a == 1,
  'el color $expected',
);

void main() {
  for (final id in ['console', 'classic-dark', 'console-light']) {
    final theme = AppTheme.fromId(id);
    // bg-header de T3: la superficie del tema, opaca sobre la página.
    final band = ThemeContrast.composite(
      theme.hermes.surface,
      theme.hermes.background,
    );
    // rounded-t-[28px] y marginHorizontal 4 de ScreenContent.tsx.
    const radius = HermesRadius.pane;
    const splitInset = HermesSpace.x1;

    for (final kind in _kinds) {
      for (final (label, size, split) in [
        ('móvil', const Size(412, 900), false),
        ('Fold abierto', const Size(933, 900), true),
      ]) {
        testWidgets('$id · ${kind.name} · $label: banda opaca, tarjeta con '
            'esquinas de 28 dp${split ? ' y margen 4' : ''}, sin fundido', (
          tester,
        ) async {
          _size(tester, size);
          var menuTaps = 0;
          await tester.pumpWidget(
            _scene(kind, theme, onMenu: () => menuTaps++),
          );
          await tester.pump();
          // L2 (the owner, 04-dic): the band ends under the row; the notice lane
          // below it is the card's.
          final extent =
              MediaQuery.viewPaddingOf(tester.element(find.byKey(_menu))).top +
              FloatingChatHeader.rowHeight;
          final px = await _capture(tester);
          final w = size.width;

          // La banda: nada de lo de detrás se ve, ni sobre la barra de
          // estado ni entre los botones y la píldora.
          for (final y in [1.0, 12.0, extent / 2, extent - 1]) {
            expect(px.at(2, y), _same(band), reason: 'izquierda y=$y');
            expect(px.at(w - 3, y), _same(band), reason: 'derecha y=$y');
          }
          final menu = tester.getRect(find.byKey(_menu));
          expect(
            px.at(menu.right + 4, menu.center.dy),
            _same(band),
            reason: 'entre el botón y la píldora',
          );

          // Justo bajo la banda, en el centro: la tarjeta, sin fundido.
          expect(px.at(w / 2, extent + 1), _same(_vivid));
          expect(px.at(w / 2, extent + 10), _same(_vivid));

          // Las esquinas superiores de la tarjeta, redondeadas 28 dp.
          final inset = split ? splitInset : 0.0;
          expect(px.at(inset + 1, extent + 1), _same(band));
          expect(px.at(w - inset - 2, extent + 1), _same(band));
          expect(px.at(inset + radius, extent + radius), _same(_vivid));

          // El margen lateral: 4 dp en modo dividido, 0 en móvil, a lo
          // largo de toda la tarjeta.
          for (final y in [extent + 200, size.height - 10]) {
            expect(
              px.at(1, y),
              _same(split ? band : _vivid),
              reason: 'borde izquierdo y=$y',
            );
            expect(
              px.at(w - 2, y),
              _same(split ? band : _vivid),
              reason: 'borde derecho y=$y',
            );
            expect(px.at(inset + 1, y), _same(_vivid));
          }

          // Los botones y la píldora siguen pulsables.
          await tester.tap(find.byKey(_menu));
          expect(menuTaps, 1);
          expect(tester.getRect(find.byKey(_more)).bottom, lessThan(extent));
          expect(
            tester.getRect(find.byType(ChatIsland)).bottom,
            lessThanOrEqualTo(extent),
          );
        });
      }
    }
  }
}
