// Lista de Conversaciones, maqueta aprobada por el propietario (09-dic 01:32 UTC):
// una cajita por chat con aire entre ellas, las fijadas a simple vista
// (alfiler + borde y tinte de acento + franja a la izquierda) y las sin leer
// distinguibles (punto con halo, título más grueso y etiqueta NUEVO).
//
// Antes (lo que este test deja de admitir): L11 «calcar T3» pintaba las
// filas planas con una línea fina debajo, el alfiler gris y pequeño a la
// derecha y la sin leer solo con un punto de 7 dp.
//
// v3 (09-dic, maqueta aprobada, estilo T3): la cajita es la misma para
// todas (tonal, sin borde de color, sin franja ni tinte); la fijada se ve
// por su alfiler y la sin leer por «● Nuevo» a la derecha, su título en
// negrita y su caja un tono distinta. Sin bloques «EN VIVO» ni «SIN LEER».
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/box_edge.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/design/tokens.dart';
import 'package:hermes_android/core/models/session.dart';
import 'package:hermes_android/core/services/session_archive.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'console_agents/support/hilos_redesign_support.dart' show loadAppFonts;
import 'support/a11y_main_screen_harness.dart' show a11yConnection;
import 'support/l11_hilo_support.dart';

Finder _key(String key) => find.byKey(ValueKey(key));

const _uno = 'Acknowledgment message';
const _dos = 'Vómitos tras pollo y plátano';
const _fijada = 'Crear panel Home';
const _nueva = 'Receta con robot de cocina';
const _vivo = 'Crear juego';
const _ambas = 'Noticias de hoy número tres';

List<Session> _sessions() => [
  l11Row('cj-live', _vivo, const Duration(minutes: 2)),
  l11Row('cj-1', _uno, const Duration(minutes: 10), unread: false),
  l11Row('cj-2', _dos, const Duration(minutes: 20), unread: false),
  l11Row('cj-pin', _fijada, const Duration(minutes: 30), unread: false),
  l11Row('cj-new', _nueva, const Duration(minutes: 40), unread: true),
];

/// The tappable row that carries [title].
Finder _rowOf(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(InkWell)).first;

/// The box drawn around [title]'s row, up to the list's sliver: its fill,
/// its rim (a solid [Border] or the glass edge, [HermesBoxEdge]; null when
/// it has none) and its corners; null when the row has no box (flat).
typedef _Card = ({Color? rim, Color? fill, BorderRadiusGeometry? corners});

_Card? _cardOf(WidgetTester tester, String title) {
  Color? rim;
  Color? fill;
  BorderRadiusGeometry? corners;
  tester.element(find.text(title)).visitAncestorElements((ancestor) {
    final widget = ancestor.widget;
    if (widget is SliverMultiBoxAdaptorWidget) return false;
    if (widget is CustomPaint && widget.foregroundPainter is HermesBoxEdge) {
      final edge = widget.foregroundPainter! as HermesBoxEdge;
      rim = edge.top;
      corners = edge.radius;
      return false;
    }
    if (widget is DecoratedBox && widget.decoration is BoxDecoration) {
      final box = widget.decoration as BoxDecoration;
      if (box.color != null && box.shape == BoxShape.rectangle) {
        fill = box.color;
      }
      if (box.borderRadius != null && box.color != null) {
        rim = (box.border as Border?)?.top.color;
        corners = box.borderRadius;
        return false;
      }
    }
    return true;
  });
  return corners == null ? null : (rim: rim, fill: fill, corners: corners);
}

Future<void> _pump(
  WidgetTester tester, {
  String themeId = 'console',
  double width = 390,
  double textScale = 1,
  double height = 844,
  bool extra = false,
}) async {
  await l11PumpList(
    tester,
    sessions: [
      ..._sessions(),
      if (extra)
        l11Row('cj-both', _ambas, const Duration(minutes: 50), unread: true),
    ],
    working: const {'cj-live'},
    themeId: themeId,
    width: width,
    height: height,
    textScale: textScale,
  );
  final archive = SessionArchive.loadSync(
    await SharedPreferences.getInstance(),
    a11yConnection.id,
  );
  await archive.pin('cj-pin');
  if (extra) await archive.pin('cj-both');
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('cada chat es su propia cajita: esquinas redondeadas y aire '
      'entre ellas, sin la línea de T3; la que trabaja, en la misma caja', (
    tester,
  ) async {
    await _pump(tester);

    for (final title in [_uno, _dos, _fijada, _nueva, _vivo]) {
      final card = _cardOf(tester, title);
      expect(card, isNotNull, reason: '$title: sin caja propia');
      expect(card!.corners, isNotNull, reason: title);
    }
    // Aire entre dos cajitas seguidas del mismo bloque (HOY), no una línea.
    final a = tester.getRect(_rowOf(_uno));
    final b = tester.getRect(_rowOf(_dos));
    expect(b.top - a.bottom, greaterThanOrEqualTo(HermesSpace.x1));
    // v3: sin el fondo verde de «EN VIVO»: la misma caja que las demás.
    expect(_key('session-live-ground-cj-live'), findsNothing);
    expect(_cardOf(tester, _vivo)!.fill, _cardOf(tester, _uno)!.fill);
    await l11Unmount(tester);
  });

  for (final themeId in ['console', 'console-light']) {
    testWidgets('[$themeId] una fijada se ve a simple vista por su alfiler '
        'de acento delante del título; su caja es la de las demás', (
      tester,
    ) async {
      await _pump(tester, themeId: themeId);
      final colors = Theme.of(tester.element(find.text(_fijada))).hermes;

      final pin = find.descendant(
        of: _rowOf(_fijada),
        matching: find.byIcon(HIcons.push_pin),
      );
      expect(pin, findsOneWidget);
      expect(tester.widget<Icon>(pin).color, colors.accent);
      expect(
        tester.getRect(pin).right,
        lessThanOrEqualTo(tester.getRect(find.text(_fijada)).left),
        reason: 'el alfiler va delante del título',
      );
      expect(
        find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == 'Fijada',
        ),
        findsOneWidget,
      );

      final pinned = _cardOf(tester, _fijada)!;
      final plain = _cardOf(tester, _uno)!;
      expect(pinned.rim, isNull, reason: 'sin borde de color');
      expect(pinned.fill, plain.fill, reason: 'sin tinte');
      expect(_key('session-pin-strip-cj-pin'), findsNothing);
      await l11Unmount(tester);
    });

    testWidgets('[$themeId] una sin leer se distingue en su sitio: título en '
        'negrita, «● Nuevo» a la derecha y su caja un tono distinta', (
      tester,
    ) async {
      await _pump(tester, themeId: themeId);
      final colors = Theme.of(tester.element(find.text(_nueva))).hermes;

      expect(find.text('SIN LEER'), findsNothing);
      expect(find.text('Sin leer'), findsNothing, reason: 'ni un bloque');

      final weight = tester.widget<Text>(find.text(_nueva)).style?.fontWeight;
      final restWeight = tester.widget<Text>(find.text(_uno)).style?.fontWeight;
      expect(weight, FontWeight.w700);
      expect(restWeight, FontWeight.w500);

      final state = find.descendant(
        of: _rowOf(_nueva),
        matching: find.text('Nuevo'),
      );
      expect(state, findsOneWidget);
      expect(find.text('Nuevo'), findsOneWidget, reason: 'solo la sin leer');
      expect(tester.widget<Text>(state).style?.color, colors.success);
      expect(
        tester.getRect(state).left,
        greaterThan(tester.getRect(find.text(_nueva)).right),
      );
      final dot = tester.widget<Container>(_key('session-unread-cj-new'));
      expect((dot.decoration! as BoxDecoration).color, colors.success);

      final unread = _cardOf(tester, _nueva)!;
      final plain = _cardOf(tester, _uno)!;
      expect(unread.rim, isNull);
      expect(unread.fill, isNot(plain.fill));
      await l11Unmount(tester);
    });
  }

  testWidgets('texto grande (x2) en 320 dp: sin desbordes, «Nuevo» y el '
      'alfiler caben, también juntos, y el título conserva ancho', (
    tester,
  ) async {
    // Tall enough for every row to be built (the list is lazy).
    await _pump(tester, width: 320, textScale: 2, extra: true, height: 1600);
    expect(tester.takeException(), isNull);
    expect(find.text('Nuevo'), findsNWidgets(2));
    // Fijada y sin leer a la vez: alfiler, título y «Nuevo» en una línea,
    // el título con ancho para leerse.
    final both = _rowOf(_ambas);
    expect(
      find.descendant(of: both, matching: find.byIcon(HIcons.push_pin)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: both, matching: find.text('Nuevo')),
      findsOneWidget,
    );
    expect(tester.getSize(find.text(_ambas)).width, greaterThan(48));
    expect(
      find.descendant(
        of: _rowOf(_fijada),
        matching: find.byIcon(HIcons.push_pin),
      ),
      findsOneWidget,
    );
    // The rows on screen (the list builds lazily) keep a full target.
    for (final title in [_ambas, _fijada, _nueva]) {
      expect(
        tester.getRect(_rowOf(title)).height,
        greaterThanOrEqualTo(44),
        reason: title,
      );
    }
    await l11Unmount(tester);
  });
}
