// Lista de Conversaciones v3 (maqueta aprobada, 09-dic): estilo T3 con una
// sola cajita tonal por chat, sin barra ni borde de color; un chat, un sitio
// (fijado gana a trabajando y a sin leer: no salta de bloque al cambiar de
// estado); cabeceras pequeñas con línea fina y contador; el estado a la
// derecha (Trabajando · Nuevo · Leído) en cifras de ancho fijo; el alto de
// la fila no depende del estado; sin el botón ■ en la fila (Detener vive en
// el chat y en «Gestionar»); filtros Todos · Sin leer · Trabajando.
//
// Antes (lo que este test deja de admitir): un bloque EN VIVO arriba con
// fondo verde, un bloque SIN LEER, la fijada con tinte, borde y franja de
// acento, la etiqueta NUEVO pegada al título y el ■ en la fila.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/ambient_backdrop.dart';
import 'package:hermes_android/core/design/box_edge.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_clock.dart';
import 'package:hermes_android/core/models/session.dart';
import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/models/session_live_status.dart';
import 'package:hermes_android/core/services/session_archive.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'console_agents/support/hilos_redesign_support.dart' show loadAppFonts;
import 'support/a11y_main_screen_harness.dart'
    show A11yApiClient, a11yConnection;
import 'support/l11_hilo_support.dart';

Finder _key(String key) => find.byKey(ValueKey(key));

const _fijadaViva = 'Crear juego';
const _fijadaNueva = 'Crear panel Home';
const _nueva = 'Texto sobre las mareas';
const _leida = 'QA de seis líneas';
const _sinDato = 'Notas de cocina';
const _viva = 'Revisar y corregir issues';

/// The rows of the maqueta: two pinned (one at work, one unread), one
/// unread, one read on the server, one with no read datum (an older
/// server) and one at work, all of today.
List<Session> _sessions() => [
  l11Row('v3-pin-live', _fijadaViva, const Duration(minutes: 2)),
  l11Row('v3-pin-new', _fijadaNueva, const Duration(minutes: 20), unread: true),
  l11Row('v3-new', _nueva, const Duration(minutes: 3), unread: true),
  l11Row(
    'v3-read',
    _leida,
    const Duration(minutes: 18),
    unread: false,
  ).copyWith(lastReadAt: l11Ago(const Duration(minutes: 10))),
  l11Row('v3-none', _sinDato, const Duration(minutes: 25)),
  l11Row('v3-live', _viva, const Duration(minutes: 30), unread: false),
];

/// The tappable row that carries [title].
Finder _rowOf(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(InkWell)).first;

/// A [Semantics] widget that says [label].
Finder _semantics(String label) => find.byWidgetPredicate(
  (w) => w is Semantics && w.properties.label == label,
);

/// A section's header, whatever case it is drawn in.
Finder _header(String label) => find.byWidgetPredicate(
  (w) => w is Text && (w.data ?? '').toLowerCase() == label.toLowerCase(),
);

/// The box around [title]'s row: the decorations between the row and the
/// list's sliver.
List<BoxDecoration> _boxesOf(WidgetTester tester, String title) {
  final out = <BoxDecoration>[];
  tester.element(find.text(title)).visitAncestorElements((ancestor) {
    final widget = ancestor.widget;
    if (widget is SliverMultiBoxAdaptorWidget) return false;
    if (widget is DecoratedBox && widget.decoration is BoxDecoration) {
      final box = widget.decoration as BoxDecoration;
      if (box.color != null) out.add(box);
    }
    return true;
  });
  return out;
}

/// The row's whole card: the last element above [title] before the list's
/// sliver.
Element _cardOf(WidgetTester tester, String title) {
  late Element card;
  tester.element(find.text(title)).visitAncestorElements((ancestor) {
    if (ancestor.widget is SliverMultiBoxAdaptorWidget) return false;
    card = ancestor;
    return true;
  });
  return card;
}

/// What [title]'s card paints with a colour edge: any bordered decoration
/// (above or inside the row) and any thin coloured strip down its side.
List<String> _colourEdges(WidgetTester tester, String title) {
  final out = <String>[];
  bool coloured(Color? color) => color != null && color.a > 0;
  void decoration(Decoration? d, String where) {
    if (d is BoxDecoration) {
      final border = d.border;
      if (border is Border) {
        for (final side in [
          border.left,
          border.top,
          border.right,
          border.bottom,
        ]) {
          if (side.style != BorderStyle.none && coloured(side.color)) {
            out.add('$where: borde ${side.color}');
          }
        }
      } else if (border != null) {
        out.add('$where: borde $border');
      }
    } else if (d is ShapeDecoration) {
      final shape = d.shape;
      if (shape is OutlinedBorder && shape.side.style != BorderStyle.none) {
        out.add('$where: borde ${shape.side.color}');
      }
    }
  }

  tester.element(find.text(title)).visitAncestorElements((ancestor) {
    final widget = ancestor.widget;
    if (widget is SliverMultiBoxAdaptorWidget) return false;
    if (widget is DecoratedBox) decoration(widget.decoration, 'caja');
    // The glass body's contour: neutral unless a colour line is asked.
    if (widget is HermesBoxEdges && widget.line != null) {
      out.add('filo de cristal ${widget.line}');
    }
    return true;
  });
  void visit(Element element) {
    final widget = element.widget;
    Color? paint;
    if (widget is DecoratedBox) {
      decoration(widget.decoration, 'dentro');
      final d = widget.decoration;
      paint = d is BoxDecoration ? d.color : null;
    } else if (widget is ColoredBox) {
      paint = widget.color;
    }
    final box = element.renderObject;
    if (coloured(paint) && box is RenderBox && box.hasSize) {
      final size = box.size;
      if (size.width <= 6 && size.height >= 20) {
        out.add('barra ${size.width}x${size.height} $paint');
      }
    }
    element.visitChildren(visit);
  }

  _cardOf(tester, title).visitChildren(visit);
  return out;
}

Future<Set<String>> _pump(
  WidgetTester tester, {
  String themeId = 'console',
  double width = 390,
  double textScale = 1,
  Set<String>? working,
  List<Session> extra = const [],
  ActiveChatService? activeChats,
}) async {
  final live = working ?? {'v3-pin-live', 'v3-live'};
  await l11PumpList(
    tester,
    activeChats: activeChats,
    sessions: [..._sessions(), ...extra],
    working: live,
    themeId: themeId,
    width: width,
    textScale: textScale,
    height: 1200,
  );
  final archive = SessionArchive.loadSync(
    await SharedPreferences.getInstance(),
    a11yConnection.id,
  );
  await archive.pin('v3-pin-live');
  await archive.pin('v3-pin-new');
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  return live;
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('un chat fijado y trabajando está una sola vez, en Fijadas, y '
      'no salta de sitio al terminar', (tester) async {
    final working = await _pump(tester);

    expect(find.text(_fijadaViva), findsOneWidget);
    expect(_header('En vivo'), findsNothing, reason: 'sin bloque EN VIVO');
    final pinned = _header('Fijadas');
    expect(pinned, findsOneWidget);
    final today = _header('Hoy');
    expect(today, findsOneWidget);
    double top() => tester.getRect(_rowOf(_fijadaViva)).top;
    final before = top();
    expect(before, greaterThan(tester.getRect(pinned).bottom));
    expect(before, lessThan(tester.getRect(today).top));
    // Lo que trabaja se ve por su indicador, no por moverse.
    expect(_key('session-status-working-v3-pin-live'), findsOneWidget);
    // Opción C: el aro ocupa delante el sitio del icono de mensaje.
    expect(
      find.descendant(
        of: _key('session-lead-v3-pin-live'),
        matching: _key('session-working-ring-v3-pin-live'),
      ),
      findsOneWidget,
    );
    final titleBefore = tester.getRect(find.text(_fijadaViva));
    // El otro chat que trabaja sigue en su fecha (Hoy), no en un bloque.
    expect(
      tester.getRect(_rowOf(_viva)).top,
      greaterThan(tester.getRect(today).bottom),
    );

    // Termina en el servidor: la siguiente lectura del roster la deja en
    // reposo; la fila sigue exactamente donde estaba.
    working.remove('v3-pin-live');
    await tester.pump(const Duration(seconds: 31));
    await tester.pump(const Duration(milliseconds: 300));
    expect(_key('session-status-working-v3-pin-live'), findsNothing);
    expect(find.text(_fijadaViva), findsOneWidget);
    expect(top(), before);
    // Al terminar el aro deja su sitio al icono: el título no se mueve.
    expect(_key('session-working-ring-v3-pin-live'), findsNothing);
    expect(
      find.descendant(
        of: _key('session-lead-v3-pin-live'),
        matching: _key('session-message-icon-v3-pin-live'),
      ),
      findsOneWidget,
    );
    expect(tester.getRect(find.text(_fijadaViva)), titleBefore);
    await l11Unmount(tester);
  });

  testWidgets('una fijada sin leer se queda en Fijadas: no hay bloque Sin '
      'leer y la sin leer de hoy sigue en Hoy', (tester) async {
    await _pump(tester);
    expect(find.text(_fijadaNueva), findsOneWidget);
    final pinned = tester.getRect(_header('Fijadas'));
    final today = tester.getRect(_header('Hoy'));
    final row = tester.getRect(_rowOf(_fijadaNueva));
    expect(row.top, greaterThan(pinned.bottom));
    expect(row.top, lessThan(today.top));
    expect(
      tester.getRect(_rowOf(_nueva)).top,
      greaterThan(today.bottom),
      reason: 'la sin leer no sube a un bloque propio',
    );
    await l11Unmount(tester);
  });

  testWidgets('cabecera estilo T3: texto pequeño y apagado, línea fina y '
      'contador', (tester) async {
    await _pump(tester);
    final colors = Theme.of(tester.element(find.text(_nueva))).hermes;
    final label = tester.widget<Text>(_header('Fijadas'));
    expect(label.data, 'Fijadas', reason: 'en minúsculas, como T3');
    expect(label.style?.color, colors.textTertiary);
    final header = find
        .ancestor(of: _header('Fijadas'), matching: find.byType(Row))
        .first;
    final line = find.descendant(
      of: header,
      matching: find.byKey(const ValueKey('session-section-line')),
    );
    expect(line, findsOneWidget);
    expect(tester.getSize(line).height, lessThanOrEqualTo(1));
    expect(
      find.descendant(of: header, matching: find.text('2')),
      findsOneWidget,
    );
    await l11Unmount(tester);
  });

  for (final themeId in ['console', 'console-light']) {
    testWidgets('[$themeId] una sola cajita: misma forma para todas, fondo '
        'tonal, radio 14, sin borde ni franja ni tinte; la nueva un tono '
        'distinta', (tester) async {
      await _pump(tester, themeId: themeId);
      final shapes = <String, BoxDecoration>{};
      for (final title in [_fijadaViva, _fijadaNueva, _nueva, _leida, _viva]) {
        final boxes = _boxesOf(tester, title);
        expect(boxes, isNotEmpty, reason: '$title: sin caja');
        final box = boxes.last;
        expect(box.border, isNull, reason: '$title: sin borde');
        expect(
          box.borderRadius,
          BorderRadius.circular(14),
          reason: '$title: radio 14',
        );
        shapes[title] = box;
      }
      // Fijada, trabajando y leída: el mismo fondo.
      expect(shapes[_fijadaViva]!.color, shapes[_leida]!.color);
      expect(shapes[_viva]!.color, shapes[_leida]!.color);
      // La nueva, un tono distinto (más clara en oscuro).
      expect(shapes[_nueva]!.color, isNot(shapes[_leida]!.color));
      expect(
        find.byKey(const ValueKey('session-pin-strip-v3-pin-live')),
        findsNothing,
      );
      expect(_key('session-live-ground-v3-live'), findsNothing);
      await l11Unmount(tester);
    });
  }

  for (final (themeId, glass) in [
    ('console', true),
    ('console-light', true),
    ('console', false),
    ('console-light', false),
  ]) {
    testWidgets(
      '[$themeId${glass ? ' cristal' : ' sólido'}] ni barra de color en el borde izquierdo ni borde '
      'de color en ningún estado: Trabajando, Nuevo, Leído y sin dato '
      '(Falló no existe)',
      (tester) async {
        HermesAmbient.enabled = glass;
        addTearDown(() => HermesAmbient.enabled = true);
        await _pump(tester, themeId: themeId);
        for (final (title, state) in [
          (_viva, 'session-status-working-v3-live'),
          (_fijadaViva, 'session-status-working-v3-pin-live'),
          (_nueva, 'session-status-new-v3-new'),
          (_fijadaNueva, 'session-status-new-v3-pin-new'),
          (_leida, 'session-status-read-v3-read'),
          (_sinDato, null),
        ]) {
          if (state != null) expect(_key(state), findsOneWidget, reason: title);
          expect(_colourEdges(tester, title), isEmpty, reason: title);
        }
        expect(find.text('Falló'), findsNothing);
        await l11Unmount(tester);
      },
    );
  }

  testWidgets('Trabajando: una vuelta que espera tu respuesta lleva el aro '
      'en color de aviso y un estado caducado en gris; ninguno cuenta '
      'tiempo', (tester) async {
    final now = DateTime(2026, 12, 9, 12);
    debugWorkNow = () => now;
    addTearDown(() => debugWorkNow = DateTime.now);
    final chats = ActiveChatService();
    for (final (id, status) in [
      (
        'v3-live',
        const SessionLiveStatus(phase: SessionLivePhase.waitingForUser),
      ),
      (
        'v3-pin-live',
        const SessionLiveStatus(phase: SessionLivePhase.working, stale: true),
      ),
    ]) {
      chats
          .attach(
            connection: a11yConnection,
            sessionId: id,
            sessionTitle: id,
            api: A11yApiClient(sessions: const []),
          )
          .seedProvisionalLiveStatus(
            status,
            turnStartedAt: now.subtract(const Duration(minutes: 3)),
          );
    }
    await _pump(tester, activeChats: chats);
    final colors = Theme.of(tester.element(find.text(_viva))).hermes;
    Text stateText(String id) => tester.widget<Text>(
      find.descendant(
        of: _key('session-status-working-$id'),
        matching: find.byType(Text),
      ),
    );
    expect(stateText('v3-live').style?.color, colors.warning);
    expect(stateText('v3-live').data, isEmpty);
    expect(stateText('v3-pin-live').style?.color, colors.textTertiary);
    expect(stateText('v3-pin-live').data, isEmpty);
    await l11Unmount(tester);
  });

  testWidgets('una cabecera larga se lee entera si cabe en la mayor parte de '
      'su línea; la línea fina sigue detrás', (tester) async {
    await l11PumpList(
      tester,
      sessions: [
        l11Row('v3-old', _leida, const Duration(days: 200), unread: false),
      ],
      working: const {},
      width: 200,
      textScale: 2,
    );
    // «Fijadas» at large text takes more than half of a narrow line.
    final archive = SessionArchive.loadSync(
      await SharedPreferences.getInstance(),
      a11yConnection.id,
    );
    await archive.pin('v3-old');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final line = _key('session-section-line');
    expect(line, findsWidgets);
    var checked = 0;
    final seen = <String>[];
    for (final element in line.evaluate()) {
      final row = element.findAncestorWidgetOfExactType<Row>()!;
      final label =
          row.children.whereType<ConstrainedBox>().first.child! as Text;
      final shown = tester.getRect(find.byWidget(label));
      final paragraph = tester.renderObject<RenderParagraph>(
        find.byWidget(label),
      );
      final whole = Size(paragraph.getMaxIntrinsicWidth(double.infinity), 0);
      final room = tester.getRect(find.byWidget(row)).width;
      seen.add('${label.data} ${whole.width.round()}/${room.round()}');
      if (whole.width > room * 0.5 && whole.width <= room * 0.75) {
        checked++;
        expect(
          shown.width,
          greaterThanOrEqualTo(whole.width - 0.5),
          reason: label.data,
        );
      }
      expect(
        tester.getRect(find.byWidget(element.widget)).width,
        greaterThan(0),
      );
    }
    expect(checked, greaterThan(0), reason: 'ninguna cabecera larga: $seen');
    await l11Unmount(tester);
  });

  testWidgets('estado a la derecha: Trabajando con su aro, Nuevo en verde y '
      'título en negrita, Leído apagado; sin dato, nada', (tester) async {
    await _pump(tester);
    final colors = Theme.of(tester.element(find.text(_nueva))).hermes;

    for (final (id, title) in [
      ('v3-pin-live', _fijadaViva),
      ('v3-live', _viva),
    ]) {
      final status = _key('session-status-working-$id');
      expect(status, findsOneWidget, reason: title);
      expect(
        tester.getRect(status).left,
        greaterThan(tester.getRect(find.text(title)).right),
        reason: '$title: el estado va a la derecha',
      );
    }
    final ring = _key('session-working-ring-v3-live');
    expect(ring, findsOneWidget);

    final fresh = _key('session-status-new-v3-new');
    expect(fresh, findsOneWidget);
    expect(
      tester.getRect(fresh).left,
      greaterThan(tester.getRect(find.text(_nueva)).right),
    );
    final freshText = find.descendant(
      of: fresh,
      matching: find.textContaining('Nuevo'),
    );
    expect(freshText, findsOneWidget);
    expect(tester.widget<Text>(freshText).style?.color, colors.success);
    expect(
      tester.widget<Text>(find.text(_nueva)).style?.fontWeight,
      FontWeight.w700,
    );
    expect(
      tester.widget<Text>(find.text(_leida)).style?.fontWeight,
      isNot(FontWeight.w700),
    );
    // A screen reader still hears «No leído».
    expect(_semantics('No leído'), findsNWidgets(2));

    final read = _key('session-status-read-v3-read');
    expect(read, findsOneWidget);
    final readText = find.descendant(
      of: read,
      matching: find.textContaining('Leído'),
    );
    expect(readText, findsOneWidget);
    expect(tester.widget<Text>(readText).style?.color, colors.textTertiary);
    expect(
      find.descendant(of: read, matching: find.byIcon(HIcons.check_rounded)),
      findsOneWidget,
    );

    // Sin `last_read_at` del servidor no se dice «Leído».
    expect(_key('session-status-read-v3-none'), findsNothing);
    expect(_key('session-status-new-v3-none'), findsNothing);

    // Solo cuatro estados; «Falló» no tiene dato por chat y no se pinta.
    expect(find.textContaining('Falló'), findsNothing);
    await l11Unmount(tester);
  });

  testWidgets('la hora va en cifras de ancho fijo debajo del estado', (
    tester,
  ) async {
    await _pump(tester);
    final time = _key('session-time-v3-read');
    expect(time, findsOneWidget);
    final style = tester.widget<Text>(time).style;
    expect(style?.fontFeatures, contains(const FontFeature.tabularFigures()));
    final status = tester.getRect(_key('session-status-read-v3-read'));
    final at = tester.getRect(time);
    expect(at.top, greaterThanOrEqualTo(status.bottom - 0.5));
    expect(at.right, moreOrLessEquals(status.right, epsilon: 0.5));
    await l11Unmount(tester);
  });

  testWidgets('Trabajando lleva su tiempo en un chat sin hilos: el inicio '
      'del turno del chat, como en Inicio; sin cliente aquí, el aro solo', (
    tester,
  ) async {
    final now = DateTime(2026, 12, 9, 12);
    var clock = now;
    debugWorkNow = () => clock;
    addTearDown(() => debugWorkNow = DateTime.now);
    final chats = ActiveChatService();
    final chat = chats.attach(
      connection: a11yConnection,
      sessionId: 'v3-live',
      sessionTitle: _viva,
      api: A11yApiClient(sessions: const []),
    );
    chat.seedProvisionalLiveStatus(
      const SessionLiveStatus(phase: SessionLivePhase.working),
      turnStartedAt: now.subtract(const Duration(minutes: 2, seconds: 14)),
    );
    await _pump(tester, activeChats: chats);
    final status = _key('session-status-working-v3-live');
    expect(
      find.descendant(of: status, matching: find.text('2:14')),
      findsOneWidget,
    );
    clock = now.add(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(
      find.descendant(of: status, matching: find.text('2:15')),
      findsOneWidget,
    );
    // Working on another surface (no chat client on this device): no turn
    // start to count from, the ring alone.
    final elsewhere = _key('session-status-working-v3-pin-live');
    expect(elsewhere, findsOneWidget);
    expect(
      find.descendant(
        of: elsewhere,
        matching: find.textContaining(RegExp(r'\d')),
      ),
      findsNothing,
    );
    await l11Unmount(tester);
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('texto x$scale: el estado no cambia el alto de la fila', (
      tester,
    ) async {
      await _pump(tester, textScale: scale);
      expect(tester.takeException(), isNull);
      final heights = {
        for (final title in [
          _fijadaViva,
          _fijadaNueva,
          _nueva,
          _leida,
          _sinDato,
          _viva,
        ])
          title: tester.getRect(_rowOf(title)).height,
      };
      final reference = heights[_leida]!;
      for (final entry in heights.entries) {
        expect(
          entry.value,
          moreOrLessEquals(reference, epsilon: 0.5),
          reason: '${entry.key}: $heights',
        );
      }
      expect(reference, greaterThanOrEqualTo(44));
      await l11Unmount(tester);
    });
  }

  // Opción C (el propietario, 09-dic): fuera el cuadradito de iniciales; delante, un
  // icono de mensaje de línea (21 dp en una columna fija de 22 dp) que
  // cambia con el estado: blanco si es nuevo, gris si no, y el aro si
  // trabaja. Sin caja ni fondo tras él; el estado lo dice el texto.
  const rows = {
    'v3-pin-live': _fijadaViva,
    'v3-pin-new': _fijadaNueva,
    'v3-new': _nueva,
    'v3-read': _leida,
    'v3-none': _sinDato,
    'v3-live': _viva,
  };

  testWidgets('fila: sin iniciales; cada fila lleva delante su icono en '
      'una columna fija y chincheta de 11 dp de acento delante del título '
      'de la fijada', (tester) async {
    await _pump(tester);
    final colors = Theme.of(tester.element(find.text(_nueva))).hermes;
    // (a) Ningún widget de iniciales.
    expect(
      find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith('session-initials'),
      ),
      findsNothing,
    );
    expect(find.text('TS'), findsNothing);
    // (b) Cada fila, su columna delante del título, del mismo ancho y en
    // el mismo sitio en todas.
    final leads = <String, Rect>{};
    for (final MapEntry(key: id, value: title) in rows.entries) {
      final lead = _key('session-lead-$id');
      expect(lead, findsOneWidget, reason: title);
      final rect = tester.getRect(lead);
      expect(rect.width, 22, reason: title);
      expect(
        rect.right,
        lessThan(tester.getRect(find.text(title)).left),
        reason: title,
      );
      expect(
        tester.getRect(_rowOf(title)).contains(rect.center),
        isTrue,
        reason: title,
      );
      // Dentro de ExcludeSemantics: el estado ya lo dice el texto.
      final parent = <Widget>[];
      tester.element(lead).visitAncestorElements((a) {
        parent.add(a.widget);
        return false;
      });
      expect(parent.single, isA<ExcludeSemantics>(), reason: title);
      expect((parent.single as ExcludeSemantics).excluding, isTrue);
      leads[id] = rect;
    }
    for (final rect in leads.values) {
      expect(rect.left, leads['v3-read']!.left);
    }
    // Las que no trabajan llevan el icono de mensaje de línea, 21 dp.
    for (final id in ['v3-pin-new', 'v3-new', 'v3-read', 'v3-none']) {
      final icon = find.descendant(
        of: _key('session-lead-$id'),
        matching: _key('session-message-icon-$id'),
      );
      expect(icon, findsOneWidget, reason: id);
      expect(tester.widget<Icon>(icon).icon, HIcons.message_outlined);
      expect(tester.widget<Icon>(icon).size, 21);
    }
    // Las que no son fijadas empiezan el título en el mismo sitio, trabaje
    // o no (la fila no se reajusta con el estado).
    final lefts = {
      for (final title in [_nueva, _leida, _sinDato, _viva])
        title: tester.getRect(find.text(title)).left,
    };
    for (final left in lefts.values) {
      expect(left, lefts[_leida], reason: '$lefts');
    }

    final pin = find.descendant(
      of: _rowOf(_fijadaNueva),
      matching: find.byIcon(HIcons.push_pin),
    );
    expect(pin, findsOneWidget);
    expect(tester.widget<Icon>(pin).size, 11);
    expect(tester.widget<Icon>(pin).color, colors.accent);
    expect(
      tester.getRect(pin).right,
      lessThanOrEqualTo(tester.getRect(find.text(_fijadaNueva)).left),
    );
    expect(_semantics('Fijada'), findsNWidgets(2));
    await l11Unmount(tester);
  });

  testWidgets('trabajando: el aro va delante, en el sitio del icono y de su '
      'tamaño; a la derecha ya no hay aro, solo el tiempo', (tester) async {
    final now = DateTime(2026, 12, 9, 12);
    debugWorkNow = () => now;
    addTearDown(() => debugWorkNow = DateTime.now);
    final chats = ActiveChatService();
    chats
        .attach(
          connection: a11yConnection,
          sessionId: 'v3-live',
          sessionTitle: _viva,
          api: A11yApiClient(sessions: const []),
        )
        .seedProvisionalLiveStatus(
          const SessionLiveStatus(phase: SessionLivePhase.working),
          turnStartedAt: now.subtract(const Duration(minutes: 2, seconds: 14)),
        );
    await _pump(tester, activeChats: chats);
    final colors = Theme.of(tester.element(find.text(_viva))).hermes;
    for (final (id, title) in [
      ('v3-pin-live', _fijadaViva),
      ('v3-live', _viva),
    ]) {
      final ring = _key('session-working-ring-$id');
      expect(ring, findsOneWidget, reason: id);
      expect(
        find.descendant(of: _key('session-lead-$id'), matching: ring),
        findsOneWidget,
        reason: '$id: el aro, delante',
      );
      expect(tester.getSize(ring), const Size.square(21), reason: id);
      expect(
        tester.getRect(ring).right,
        lessThan(tester.getRect(find.text(title)).left),
        reason: id,
      );
      expect(_key('session-message-icon-$id'), findsNothing, reason: id);
      // (c) A la derecha, ni aro ni ningún otro dibujo: solo el tiempo.
      final status = _key('session-status-working-$id');
      expect(status, findsOneWidget, reason: id);
      expect(
        find.descendant(of: status, matching: find.byType(CustomPaint)),
        findsNothing,
        reason: '$id: sin aro a la derecha',
      );
    }
    final clock = find.descendant(
      of: _key('session-status-working-v3-live'),
      matching: find.text('2:14'),
    );
    expect(clock, findsOneWidget);
    expect(tester.widget<Text>(clock).style?.color, colors.accentText);
    await l11Unmount(tester);
  });

  testWidgets('el icono: blanco (textPrimary) en la nueva, gris '
      '(textSecondary) en la leída y en el resto; ni acento ni verde', (
    tester,
  ) async {
    await _pump(tester);
    final colors = Theme.of(tester.element(find.text(_nueva))).hermes;
    Color? ink(String id) =>
        tester.widget<Icon>(_key('session-message-icon-$id')).color;
    // (d)
    expect(ink('v3-new'), colors.textPrimary);
    expect(ink('v3-pin-new'), colors.textPrimary);
    expect(ink('v3-read'), colors.textSecondary);
    expect(ink('v3-none'), colors.textSecondary);
    expect(colors.textPrimary, isNot(colors.textSecondary));
    for (final id in ['v3-new', 'v3-pin-new', 'v3-read', 'v3-none']) {
      expect(ink(id), isNot(colors.accent), reason: id);
      expect(ink(id), isNot(colors.success), reason: id);
    }
    await l11Unmount(tester);
  });

  testWidgets('sin caja ni fondo tras el icono ni tras el aro', (tester) async {
    await _pump(tester);
    for (final MapEntry(key: id, value: title) in rows.entries) {
      final lead = _key('session-lead-$id');
      expect(lead, findsOneWidget, reason: title);
      // (e) Dentro de la columna...
      for (final type in [DecoratedBox, ColoredBox]) {
        expect(
          find.descendant(of: lead, matching: find.byType(type)),
          findsNothing,
          reason: '$title: $type',
        );
      }
      // ...y entre la columna y la fila (la cajita de la fila va por
      // fuera, más arriba).
      final boxes = <Widget>[];
      tester.element(lead).visitAncestorElements((ancestor) {
        final widget = ancestor.widget;
        if (widget is InkWell) return false;
        if (widget is DecoratedBox || widget is ColoredBox) boxes.add(widget);
        return true;
      });
      expect(boxes, isEmpty, reason: title);
    }
    await l11Unmount(tester);
  });

  testWidgets('fila estrecha con texto ×2: la columna del icono se va, como '
      'las iniciales, y el aro de la que trabaja vuelve a la derecha (nunca '
      'dos aros)', (tester) async {
    await _pump(tester, width: 280, textScale: 2);
    expect(tester.takeException(), isNull);
    bool keyed(Widget w, String prefix) =>
        w.key is ValueKey<String> &&
        (w.key! as ValueKey<String>).value.startsWith(prefix);
    expect(
      find.byWidgetPredicate((w) => keyed(w, 'session-lead-')),
      findsNothing,
    );
    expect(
      find.byWidgetPredicate((w) => keyed(w, 'session-message-icon-')),
      findsNothing,
    );
    for (final id in ['v3-pin-live', 'v3-live']) {
      final ring = _key('session-working-ring-$id');
      expect(ring, findsOneWidget, reason: id);
      expect(
        find.descendant(of: _key('session-status-working-$id'), matching: ring),
        findsOneWidget,
        reason: id,
      );
      expect(tester.getRect(ring).right, lessThanOrEqualTo(280), reason: id);
    }
    await l11Unmount(tester);
  });

  testWidgets('sin el botón ■ en la fila; «Detener» en Gestionar mientras '
      'trabaja', (tester) async {
    await _pump(tester);
    expect(find.byKey(const ValueKey('session-row-stop')), findsNothing);
    await tester.longPress(_rowOf(_viva));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(_key('session-menu-stop'), findsOneWidget);
    await tester.tapAt(const Offset(4, 4));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.longPress(_rowOf(_leida));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(_key('session-menu-stop'), findsNothing);
    await l11Unmount(tester);
  });

  testWidgets('filtros Todos · Sin leer · Trabajando con su contador', (
    tester,
  ) async {
    await _pump(tester);
    final all = _key('session-quick-all');
    final unread = _key('session-quick-unread');
    final working = _key('session-quick-working');
    for (final chip in [all, unread, working]) {
      expect(chip, findsOneWidget);
      expect(tester.getSize(chip).height, greaterThanOrEqualTo(44));
    }
    expect(
      find.descendant(of: unread, matching: find.text('Sin leer · 2')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: working, matching: find.text('Trabajando · 2')),
      findsOneWidget,
    );

    await tester.tap(unread);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(_nueva), findsOneWidget);
    expect(find.text(_fijadaNueva), findsOneWidget);
    expect(find.text(_leida), findsNothing);
    expect(find.text(_viva), findsNothing);

    await tester.tap(working);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(_viva), findsOneWidget);
    expect(find.text(_fijadaViva), findsOneWidget);
    expect(find.text(_nueva), findsNothing);
    expect(find.text(_leida), findsNothing);

    await tester.tap(all);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(_leida), findsOneWidget);
    expect(find.text(_nueva), findsOneWidget);
    await l11Unmount(tester);
  });

  testWidgets('el toque de una píldora se queda dentro de la píldora; el '
      'blanco sigue siendo de 48 dp', (tester) async {
    await _pump(tester);
    for (final key in [
      'session-quick-all',
      'session-quick-unread',
      'session-quick-working',
    ]) {
      final chip = _key(key);
      expect(tester.getSize(chip).height, greaterThanOrEqualTo(44));
      final pill = tester.getRect(
        find.descendant(of: chip, matching: find.byType(DecoratedBox)).first,
      );
      final ink = find.descendant(of: chip, matching: find.byType(InkWell));
      expect(ink, findsOneWidget, reason: key);
      expect(tester.getRect(ink), pill, reason: key);
      expect(tester.widget<InkWell>(ink).customBorder, isA<StadiumBorder>());
    }
    // The whole 48 dp target still chooses it: a tap above the pill.
    final unread = tester.getRect(_key('session-quick-unread'));
    await tester.tapAt(Offset(unread.center.dx, unread.top + 2));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(_leida), findsNothing);
    await l11Unmount(tester);
  });

  testWidgets('el filtro elegido no se cuela en Archivo: allí no hay chips '
      'y se ve todo el archivo', (tester) async {
    await _pump(
      tester,
      extra: [
        l11Row(
          'v3-arch',
          'Notas archivadas',
          const Duration(minutes: 40),
        ).copyWith(archived: true),
      ],
    );
    await tester.tap(_key('session-quick-working'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(_key('session-filter-archived'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(_key('session-quick-all'), findsNothing);
    expect(find.text('Notas archivadas'), findsOneWidget);
    // Back from the archive, the filter is «Todos» again.
    await tester.tap(_key('session-filter-archived'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text(_leida), findsOneWidget);
    await l11Unmount(tester);
  });

  testWidgets('un filtro que no deja nada lo dice («Sin resultados») en vez '
      'de una lista en blanco', (tester) async {
    await _pump(tester, working: <String>{});
    await tester.tap(_key('session-quick-working'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(_leida), findsNothing);
    final empty = _key('session-quick-empty');
    expect(empty, findsOneWidget);
    expect(
      find.descendant(of: empty, matching: find.text('Sin resultados')),
      findsOneWidget,
    );
    await l11Unmount(tester);
  });

  testWidgets('«Sin leer · N» cuenta las filas que dicen «Nuevo»: una sin '
      'leer que trabaja cuenta en «Trabajando», no en las dos', (tester) async {
    await _pump(tester, working: {'v3-pin-live', 'v3-live', 'v3-new'});
    expect(_key('session-status-new-v3-new'), findsNothing);
    expect(
      find.descendant(
        of: _key('session-quick-unread'),
        matching: find.text('Sin leer · 1'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: _key('session-quick-working'),
        matching: find.text('Trabajando · 3'),
      ),
      findsOneWidget,
    );
    await tester.tap(_key('session-quick-unread'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(_fijadaNueva), findsOneWidget);
    expect(find.text(_nueva), findsNothing);
    await l11Unmount(tester);
  });
}
