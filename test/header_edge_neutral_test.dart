// el propietario (Fold, 08-dic): «La línea esta finita de color no se podría quitar el
// color? Se ve en toda la app y no me mola». Es el filo de 1 dp que rodea
// el borde redondeado de la tarjeta del contenido justo bajo la cabecera
// (L2): lo pinta ChatHeaderBandPainter con FloatingChatHeader.edgeColor, y
// lo piden las dos cabeceras de la app (HermesAppBar, en todas las
// pantallas, y FloatingChatHeader, en el chat, la sala y el trabajo).
//
// Ahora el filo es neutro: el mismo tono sutil que los separadores
// (`colors.divider`), con el mismo grosor y el mismo radio; nunca el acento.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/floating_chat_header.dart';
import 'package:hermes_android/core/widgets/hermes_app_bar.dart';
import 'package:hermes_android/core/widgets/island.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

/// Whether [edge] is the accent at some alpha (its RGB is the accent's).
bool _isAccent(Color edge, Color accent) =>
    edge.withValues(alpha: 1).toARGB32() ==
    accent.withValues(alpha: 1).toARGB32();

Widget _host(
  String themeId, {
  required PreferredSizeWidget? bar,
  Widget? body,
}) => MaterialApp(
  theme: AppTheme.fromId(themeId),
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  home: Scaffold(appBar: bar, body: body),
);

Widget _chatHeader() => Stack(
  children: [
    Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: FloatingChatHeader(
        title: 'Nuevo chat',
        faces: const SizedBox.shrink(),
        pill: const ChatIsland(
          name: 'xPeta',
          status: IslandStatus.idle,
          restHidden: true,
        ),
        leading: FloatingHeaderButton(
          icon: HIcons.menu_rounded,
          tooltip: 'Menú',
          onPressed: () {},
        ),
      ),
    ),
  ],
);

ChatHeaderBandPainter _painterAt(WidgetTester tester, Key key) =>
    tester.widget<CustomPaint>(find.byKey(key)).painter!
        as ChatHeaderBandPainter;

void main() {
  test('en todos los temas el filo es el tono de los separadores, '
      'nunca el acento', () {
    final wrong = <String>[];
    for (final preset in AppTheme.presets) {
      final colors = AppTheme.fromId(preset.id).hermes;
      final edge = FloatingChatHeader.edgeColor(colors);
      if (_isAccent(edge, colors.accent) || edge != colors.divider) {
        wrong.add(
          '${preset.id}: filo ${edge.toARGB32().toRadixString(16)}, '
          'acento ${colors.accent.toARGB32().toRadixString(16)}, '
          'separador ${colors.divider.toARGB32().toRadixString(16)}',
        );
      }
    }
    expect(wrong, isEmpty);
  });

  for (final themeId in const ['console', 'catppuccin-dark', 'console-light']) {
    testWidgets('$themeId: la cabecera de cualquier pantalla (HermesAppBar) '
        'pinta el filo neutro, con su grosor y su radio', (tester) async {
      await tester.pumpWidget(
        _host(themeId, bar: HermesAppBar(title: const Text('Ajustes'))),
      );
      final colors = AppTheme.fromId(themeId).hermes;
      final painter = _painterAt(
        tester,
        const ValueKey('hermes-app-bar-frame'),
      );
      expect(painter.edge, isNotNull, reason: 'el borde sigue, sin color');
      expect(_isAccent(painter.edge!, colors.accent), isFalse);
      expect(painter.edge, colors.divider);
      expect(FloatingChatHeader.edgeWidth, 1);
      expect(FloatingChatHeader.panelRadius, 28);
    });

    testWidgets('$themeId: la cabecera del chat (FloatingChatHeader) pinta '
        'el filo neutro', (tester) async {
      await tester.pumpWidget(_host(themeId, bar: null, body: _chatHeader()));
      final colors = AppTheme.fromId(themeId).hermes;
      final painter = _painterAt(
        tester,
        const ValueKey('floating-header-scrim'),
      );
      expect(painter.edge, isNotNull);
      expect(_isAccent(painter.edge!, colors.accent), isFalse);
      expect(painter.edge, colors.divider);
    });
  }
}
