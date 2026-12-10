// Regresión (ronda 150): el carril superior de avisos vive en una entrada del
// `Overlay` raiz — por encima no hay ningún `Scaffold` ni `Material`, y sin
// ellos Flutter pinta los `Text` de la píldora con su respaldo sin estilo
// (letra monoespaciada y subrayado amarillo doble). El carril debe dar su
// propio `DefaultTextStyle` y el `Text` debe conservar el estilo explícito
// (`HermesType.support`): sin subrayado ni fuente monoespaciada.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/hermes_notice.dart';

void main() {
  testWidgets(
    'la píldora del carril superior no se pinta sin DefaultTextStyle',
    (tester) async {
      final overlayKey = GlobalKey<OverlayState>();
      // Un `Overlay` sin `Scaffold` ni `Material` por encima: la situación
      // exacta del carril superior (HermesNotice.laneTop) en la app.
      await tester.pumpWidget(
        Theme(
          data: AppTheme.fromId('dark'),
          child: MediaQuery(
            data: const MediaQueryData(),
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Overlay(key: overlayKey),
            ),
          ),
        ),
      );

      final controller = HermesNotice.ofOverlay(overlayKey.currentState)!;
      // `show` devuelve `HermesNoticeHandle?` (null si no hay Overlay vivo);
      // aquí el Overlay acaba de montarse, así que el `!` es seguro.
      final notice = controller.show(
        message: 'xPeta respondió en Hermes (Dashboard)',
        kind: HermesNoticeKind.info,
        action: HermesNoticeAction(label: 'Ir', onPressed: () {}),
      )!;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      final line = find.byKey(const ValueKey('island-event-line'));
      expect(line, findsOneWidget);

      // Por encima del Text tiene que haber un `DefaultTextStyle`: sin él,
      // Flutter pinta el texto con el respaldo de depuración (monoespaciada,
      // subrayado amarillo doble). Antes del arreglo no había ninguno en el
      // carril del `Overlay`, así que esta aserción fallaba.
      expect(
        find.ancestor(of: line, matching: find.byType(DefaultTextStyle)),
        findsWidgets,
        reason: 'el carril del Overlay no dejó la píldora sin DefaultTextStyle',
      );

      // El estilo heredado en la posición del texto es limpio: nada de
      // subrayado ni de fuente monoespaciada.
      final inherited = DefaultTextStyle.of(tester.element(line)).style;
      expect(inherited.decoration, isNot(TextDecoration.underline));
      expect(inherited.fontFamily, isNot('monospace'));

      // El `Text` conserva su estilo explícito (base `HermesType.support`):
      // tampoco subrayado ni monoespaciada.
      final text = tester.widget<Text>(line);
      expect(text.style?.decoration, isNot(TextDecoration.underline));
      expect(text.style?.fontFamily, isNot('monospace'));

      // Se retira el aviso para no dejar temporizadores pendientes al final.
      notice.dismiss();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    },
  );
}
