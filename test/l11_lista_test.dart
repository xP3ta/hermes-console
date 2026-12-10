// L11 · 1 (el propietario, 05-dic: calcar T3, v73 móvil 2): la lista de
// Conversaciones, plana como la de T3, sin tarjeta con avatar. m1472
// (06-dic): cada fila, título en negrita y debajo carpeta (si la hay) y
// edad, o «Trabajando» en verde; sin icono del agente. Al pie,
// «Terminados (N)» plegado.
//
// v3 (09-dic, maqueta aprobada): la edad pasa a la derecha, bajo el estado;
// el título en peso medio (la negrita queda para la sin leer); lo que
// trabaja dice su estado en la línea gris, con la carpeta detrás, y su aro
// a la derecha.
//
// «Terminados» no es un dato nuevo: son las conversaciones que el servidor
// dio por cerradas (`ended_at`) y que el modelo ya llama antiguas
// (`SessionState.stale`, más de 7 días). Nunca entran las fijadas, las
// vivas, las que esperan respuesta, las no leídas ni las que tienen
// borrador.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/theme/app_theme.dart';

import 'console_agents/support/hilos_redesign_support.dart' show loadAppFonts;
import 'support/l11_hilo_support.dart';

const _shelf = ValueKey('session-settled-shelf');

Finder _key(String key) => find.byKey(ValueKey(key));

/// Bordered boxes from [element] up to the list's sliver: a card's rim.
int _bordersUpToList(Element element) {
  var borders = 0;
  element.visitAncestorElements((ancestor) {
    final widget = ancestor.widget;
    if (widget is SliverMultiBoxAdaptorWidget) return false;
    if (widget is DecoratedBox &&
        widget.decoration is BoxDecoration &&
        (widget.decoration as BoxDecoration).border != null) {
      borders++;
    }
    return true;
  });
  return borders;
}

String _text(WidgetTester tester, Finder finder) =>
    tester.widget<Text>(finder).data ??
    tester.widget<Text>(finder).textSpan!.toPlainText();

void main() {
  setUpAll(loadAppFonts);

  testWidgets('fila (m1472): título en negrita arriba, carpeta solo si '
      'existe y edad debajo; sin tarjeta ni sprite', (tester) async {
    await l11PumpList(tester, sessions: l11Sessions());
    final colors = Theme.of(tester.element(_key('session-time-l11-b'))).hermes;

    // La carpeta donde trabaja; sin carpeta, nada (ya no «Sin carpeta»).
    expect(_text(tester, _key('session-folder-l11-b')), 'tabernas-web');
    expect(_key('session-folder-l11-c'), findsNothing);
    expect(find.text('Sin carpeta'), findsNothing);

    // El título arriba; la carpeta en la línea de debajo y la edad a la
    // derecha, a su altura (v3: bajo el estado, en su propia columna).
    final folder = tester.getRect(_key('session-folder-l11-b'));
    final age = tester.getRect(_key('session-time-l11-b'));
    final title = find.text('Completar lo que quedó pendiente');
    expect(age.center.dy, moreOrLessEquals(folder.center.dy, epsilon: 4));
    expect(age.left, greaterThan(folder.right));
    expect(folder.top, greaterThanOrEqualTo(tester.getRect(title).bottom));

    // Título en negrita y en la tinta del título, una línea; la vista
    // previa ya no se pinta.
    final titleText = tester.widget<Text>(title);
    expect(titleText.maxLines, 1);
    expect(titleText.style?.fontWeight, FontWeight.w500);
    expect(titleText.style?.color, colors.textPrimary);
    expect(find.text('Queda el formulario de reservas.'), findsNothing);

    // Sin el icono del agente.
    for (final id in ['l11-b', 'l11-c', 'l11-d']) {
      expect(_key('session-agent-icon-$id'), findsNothing, reason: id);
    }

    // Sin tarjeta: ningún borde entre la fila y la lista que la lleva.
    expect(_bordersUpToList(tester.element(title)), 0);
    await l11Unmount(tester);
  });

  testWidgets('la que trabaja dice su estado en la línea gris, delante de '
      'la carpeta, y su aro delante de la fila', (tester) async {
    await l11PumpList(tester, sessions: l11Sessions());
    final folder = tester.getRect(_key('session-folder-l11-a'));
    final running = tester.getRect(_key('session-running-l11-a'));
    expect(running.center.dy, moreOrLessEquals(folder.center.dy, epsilon: 2));
    expect(folder.left, greaterThan(running.right));
    // Opción C: el aro, en el sitio del icono de mensaje, delante.
    final ring = tester.getRect(_key('session-working-ring-l11-a'));
    expect(ring.right, lessThan(running.left));
    // Entero, sin «Trabajan…»: cabe de sobra en la fila. Lo dice el
    // párrafo que se pinta, con su letra y su ancho reales.
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(
        of: _key('session-running-l11-a'),
        matching: find.byType(RichText),
      ),
    );
    expect(paragraph.didExceedMaxLines, isFalse);
    // v3: la palabra en el gris de la línea; el color del estado lo lleva
    // el aro (el acento, como T3).
    final colors = Theme.of(tester.element(_key('session-time-l11-b'))).hermes;
    final ink = tester.widget<Text>(_key('session-running-l11-a')).style?.color;
    expect(ink, colors.textSecondary);
    await l11Unmount(tester);
  });

  testWidgets('«Terminados (4)» plegado al pie; se abre con un toque', (
    tester,
  ) async {
    // Alto de sobra para que las cuatro filas abiertas se construyan (la
    // lista es perezosa).
    await l11PumpList(tester, sessions: l11Sessions(), height: 1400);
    expect(find.byKey(_shelf), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(_shelf),
        matching: find.text('Terminados (4)'),
      ),
      findsOneWidget,
    );
    for (final title in l11OldTitles) {
      expect(find.text(title), findsNothing);
    }
    // Al pie: después de la última que sigue a la vista.
    final last = tester.getRect(find.text('Web restaurante Tabernas'));
    expect(tester.getRect(find.byKey(_shelf)).top, greaterThan(last.bottom));
    expect(tester.getSize(find.byKey(_shelf)).height, greaterThanOrEqualTo(48));

    await tester.tap(find.byKey(_shelf));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final shelf = tester.getRect(find.byKey(_shelf));
    for (final title in l11OldTitles) {
      expect(find.text(title), findsOneWidget);
      expect(tester.getRect(find.text(title)).top, greaterThan(shelf.bottom));
    }
    await l11Unmount(tester);
  });

  testWidgets('una cerrada y antigua sin leer no se pliega', (tester) async {
    final sessions = l11Sessions();
    final unread = sessions.indexWhere((s) => s.id == 'l11-old-0');
    sessions[unread] = l11Row(
      'l11-old-0',
      l11OldTitles[0],
      const Duration(days: 12),
      ended: true,
      unread: true,
    );
    await l11PumpList(tester, sessions: sessions);
    expect(find.text(l11OldTitles[0]), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(_shelf),
        matching: find.text('Terminados (3)'),
      ),
      findsOneWidget,
    );
    await l11Unmount(tester);
  });

  testWidgets('«antigua» se mide con el reloj de la lista, no con el real', (
    tester,
  ) async {
    // La lista ya fecha sus secciones con su propio reloj (`clockOverride`):
    // vista desde hace un mes, las cerradas de hace 12-27 días aún no
    // tienen una semana, y no se pliegan.
    await l11PumpList(
      tester,
      sessions: l11Sessions(),
      clock: () => DateTime.now().subtract(const Duration(days: 30)),
    );
    expect(find.byKey(_shelf), findsNothing);
    expect(find.text(l11OldTitles[0]), findsOneWidget);
    await l11Unmount(tester);
  });

  for (final width in [320.0, 390.0]) {
    testWidgets('a texto ×2 en $width dp, fila y pliegue caben', (
      tester,
    ) async {
      // Alto de sobra: a ×2 las filas crecen y la lista, perezosa, no
      // construye el pliegue fuera de la vista.
      await l11PumpList(
        tester,
        sessions: l11Sessions(),
        width: width,
        height: 1800,
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
      expect(find.byKey(_shelf), findsOneWidget);
      await l11Unmount(tester);
    });
  }

  testWidgets('sin ninguna terminada no hay pliegue', (tester) async {
    await l11PumpList(
      tester,
      sessions: l11Sessions().where((s) => s.endedAt == null).toList(),
    );
    expect(find.byKey(_shelf), findsNothing);
    await l11Unmount(tester);
  });
}
