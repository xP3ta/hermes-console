// barra-1463 tramo 16 (el propietario): los botones de las cápsulas de la cabecera
// se dibujan a 44 dp y el mínimo de toque es 48. El dibujo queda igual (la
// cápsula de 44 de alto, su margen, su radio, su color; la tinta del botón
// de 44) y solo crece el área de toque, por fuera del dibujo, en las
// cápsulas de un botón (atrás/menú, «2 cambios», ⋯ del hilo).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/floating_chat_header.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

const _back = ValueKey('atras');
const _changes = ValueKey('cambios');
const _start = ValueKey('floating-header-capsule-start');
const _end = ValueKey('floating-header-capsule-end');

Widget _app({required ValueChanged<String> onTap}) => MaterialApp(
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: AppTheme.fromId('console'),
  home: Scaffold(
    body: Align(
      alignment: Alignment.topCenter,
      child: ChatHeaderTitleRow(
        title: 'Arreglar el inicio de sesión',
        onTap: () {},
        leading: FloatingHeaderButton(
          key: _back,
          icon: HIcons.arrow_back_rounded,
          tooltip: 'Atrás',
          onPressed: () => onTap('atras'),
        ),
        trailing: [
          FloatingHeaderButton(
            key: _changes,
            icon: HIcons.more_horiz_rounded,
            tooltip: '2 cambios',
            onPressed: () => onTap('cambios'),
            onLongPress: () {},
          ),
        ],
      ),
    ),
  ),
);

Rect _target(WidgetTester tester, Key key) => tester.getRect(
  find.descendant(of: find.byKey(key), matching: find.byType(IconButton)),
);

/// The button's drawn face: the ink of its IconButton.
Rect _ink(WidgetTester tester, Key key) => tester.getRect(
  find
      .descendant(
        of: find.descendant(
          of: find.byKey(key),
          matching: find.byType(IconButton),
        ),
        matching: find.byType(InkWell),
      )
      .first,
);

void main() {
  for (final width in const [360.0, 933.0]) {
    testWidgets('a ${width.toInt()} dp: atrás y «2 cambios» se tocan en '
        '48×48; el dibujo sigue a 44', (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = Size(width, 800);
      addTearDown(tester.view.reset);
      final semantics = tester.ensureSemantics();
      final taps = <String>[];
      await tester.pumpWidget(_app(onTap: taps.add));

      // El área de toque: 48×48, dentro de la fila de 64.
      for (final key in [_back, _changes]) {
        final target = _target(tester, key);
        expect(target.width, greaterThanOrEqualTo(48), reason: '$key');
        expect(target.height, greaterThanOrEqualTo(48), reason: '$key');
        expect(target.top, greaterThanOrEqualTo(0), reason: '$key');
        expect(
          target.bottom,
          lessThanOrEqualTo(FloatingChatHeader.rowHeight),
          reason: '$key',
        );
      }
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      // Negativa: las áreas no se pisan entre sí ni con el título.
      final back = _target(tester, _back);
      final changes = _target(tester, _changes);
      final title = tester.getRect(
        find.byKey(const ValueKey('chat-header-title-tap')),
      );
      expect(back.overlaps(changes), isFalse);
      expect(back.overlaps(title), isFalse);
      expect(changes.overlaps(title), isFalse);

      // El dibujo, igual: cápsulas de 44 de alto a 10 dp del borde y del
      // techo de la fila, 48 de ancho (44 + 2 + 2), y la tinta de 44.
      final start = tester.getRect(find.byKey(_start));
      final end = tester.getRect(find.byKey(_end));
      expect(start, const Rect.fromLTWH(10, 10, 48, 44));
      expect(end, Rect.fromLTWH(width - 10 - 48, 10, 48, 44));
      for (final (key, capsule) in [(_back, start), (_changes, end)]) {
        final ink = _ink(tester, key);
        expect(ink.size, const Size.square(44), reason: '$key');
        expect(ink.center, capsule.center, reason: '$key');
        final icon = tester.getRect(
          find
              .descendant(of: find.byKey(key), matching: find.byType(Icon))
              .first,
        );
        expect(icon.center, capsule.center, reason: '$key');
      }
      // El chevron de la pulsación larga, en su sitio de siempre (8 dp del
      // borde de la celda de 44).
      final more = tester.getRect(
        find.byKey(const ValueKey('floating-header-button-more')),
      );
      expect(more.right, closeTo(end.right - 2 - 8, 0.01));
      expect(more.bottom, closeTo(end.bottom - 8, 0.01));

      // Un toque en el borde de 2 dp de fuera del dibujo cuenta.
      await tester.tapAt(Offset(start.center.dx, start.top - 1.5));
      await tester.tapAt(Offset(end.center.dx, end.bottom + 1.5));
      expect(taps, ['atras', 'cambios']);
      semantics.dispose();
    });
  }
}
