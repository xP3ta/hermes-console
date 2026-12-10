// barra-1463 tramo 15 (el propietario): el área de toque del título de la cabecera
// (hilo, sala, agente) medía 21 dp de alto; el mínimo es 48. El área crece
// sin mover nada de lo que se ve: el texto queda donde estaba, en el centro
// de la fila de 64.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/floating_chat_header.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

const _tap = ValueKey('chat-header-title-tap');
const _title = ValueKey('chat-header-title');

Widget _app(
  ChatHeaderTitlePlacement placement, {
  Widget? logo,
  required VoidCallback onTap,
}) => MaterialApp(
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: AppTheme.fromId('console'),
  home: Scaffold(
    body: Align(
      alignment: Alignment.topCenter,
      child: ChatHeaderTitleRow(
        title: 'Arreglar el inicio de sesión',
        logo: logo,
        placement: placement,
        onTap: onTap,
        onLongPress: () {},
        leading: FloatingHeaderButton(
          icon: HIcons.menu_rounded,
          tooltip: 'Menú',
          onPressed: () {},
        ),
        trailing: [
          FloatingHeaderButton(
            icon: HIcons.more_horiz_rounded,
            tooltip: 'Más',
            onPressed: () {},
          ),
        ],
      ),
    ),
  ),
);

void main() {
  for (final placement in const [
    ChatHeaderTitlePlacement.centered,
    ChatHeaderTitlePlacement.afterMenu,
  ]) {
    for (final withLogo in const [false, true]) {
      testWidgets('${placement.name}${withLogo ? ' con logo' : ''}: el '
          'título se toca en 48 dp de alto; el texto no se mueve', (
        tester,
      ) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(360, 800);
        addTearDown(tester.view.reset);
        final semantics = tester.ensureSemantics();
        var taps = 0;
        await tester.pumpWidget(
          _app(
            placement,
            logo: withLogo ? const SizedBox.square(dimension: 20) : null,
            onTap: () => taps++,
          ),
        );
        final target = tester.getRect(find.byKey(_tap));
        expect(target.height, greaterThanOrEqualTo(48));
        expect(target.width, greaterThanOrEqualTo(48));

        // Lo que se ve, igual: el texto centrado en la fila de 64, y en
        // horizontal donde iba (centrado, o tras la cápsula del menú).
        final text = tester.getRect(find.byKey(_title));
        expect(text.center.dy, closeTo(FloatingChatHeader.rowHeight / 2, 0.5));
        expect(text.height, lessThan(48), reason: 'el texto no crece');
        if (placement == ChatHeaderTitlePlacement.centered && !withLogo) {
          expect(text.center.dx, closeTo(360 / 2, 1));
        }
        if (placement == ChatHeaderTitlePlacement.afterMenu) {
          final start = tester.getRect(
            find.byKey(const ValueKey('floating-header-capsule-start')),
          );
          final line = withLogo
              ? tester.getRect(
                  find.byKey(const ValueKey('chat-header-title-logo')),
                )
              : text;
          expect(
            line.left - start.right,
            closeTo(FloatingChatHeader.titleGap, 0.5),
          );
        }
        // Negativa: el área no pisa las cápsulas ni sale de la fila.
        expect(target.top, greaterThanOrEqualTo(0));
        expect(target.bottom, lessThanOrEqualTo(FloatingChatHeader.rowHeight));
        // Un toque en el borde de arriba del área (fuera del texto) cuenta.
        await tester.tapAt(Offset(text.center.dx, target.top + 2));
        expect(taps, 1);
        semantics.dispose();
      });
    }
  }
}
