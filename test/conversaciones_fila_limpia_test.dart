// m1472 · 1 (aprobado por el propietario, 06-dic): la lista de Conversaciones con la
// fila limpia y el bloque «EN VIVO».
//
// Hoy (lo que este test deja de admitir): cada fila lleva el sprite pequeño
// del perfil a la derecha del título y, sin carpeta, «Sin carpeta» en su
// primera línea; la que trabaja se queda entre las demás de su día.
//
// Nuevo: título primero, en negrita y en una línea; debajo, una línea gris
// con la hora (y la carpeta solo si existe). (el propietario, 09-dic, maqueta
// aprobada: el separador fino entre filas de L11 deja paso a una cajita por
// chat; lo prueba session_list_cajas_test.)
// Lo que trabaja sube a su propio bloque «EN VIVO», con cabecera y
// contador: punto verde, título, estado y parada en una sola fila. En
// «Todo», el perfil como texto gris delante de la hora, sin caras.
//
// v3 (09-dic, maqueta aprobada, estilo T3): ya no hay bloque «EN VIVO»: lo
// que trabaja se queda en su día y lo dice su aro a la derecha y su estado
// en la línea gris (entero; la carpeta detrás, solo si cabe). Sin ■ en la
// fila. La hora va a la derecha, bajo el estado; el título en peso medio.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/agent_profile.dart';
import 'package:hermes_android/core/services/bot_roster_store.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/profile_face.dart';

import 'console_agents/support/hilos_redesign_support.dart' show loadAppFonts;
import 'support/a11y_main_screen_harness.dart' show a11yConnection;
import 'support/box_edge_probe.dart' show boxEdgesAround;
import 'support/l11_hilo_support.dart';

Finder _key(String key) => find.byKey(ValueKey(key));

/// The paragraph [finder] paints, with its real font and width.
RenderParagraph _paragraph(WidgetTester tester, Finder finder) =>
    tester.renderObject<RenderParagraph>(
      find.descendant(of: finder, matching: find.byType(RichText)).first,
    );

String _text(WidgetTester tester, Finder finder) =>
    tester.widget<Text>(finder).data ??
    tester.widget<Text>(finder).textSpan!.toPlainText();

/// The tappable row that carries [title].
Finder _rowOf(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(InkWell)).first;

/// The section header «[label]» (its words are drawn in capitals).
Finder _header(String label) => find.ancestor(
  of: find.text(label),
  matching: find.byWidgetPredicate(
    (w) => w is Semantics && w.properties.header == true,
  ),
);

const _liveTitle = 'Console 1.5.0 · cierre de versión';
const _folderTitle = 'Completar lo que quedó pendiente';
const _noFolderTitle = 'Continuar desarrollo de Console';

void main() {
  setUpAll(loadAppFonts);

  testWidgets('fila en reposo: título en negrita arriba y una línea gris con '
      'la hora; sin sprite ni «Sin carpeta»; sin separador', (tester) async {
    await l11PumpList(tester, sessions: l11Sessions());
    final colors = Theme.of(tester.element(_key('session-time-l11-b'))).hermes;

    // Sin sprite: ni el hueco del icono ni ninguna cara en las filas.
    for (final id in ['l11-a', 'l11-b', 'l11-c', 'l11-d']) {
      expect(_key('session-agent-icon-$id'), findsNothing, reason: id);
    }
    for (final title in [_liveTitle, _folderTitle, _noFolderTitle]) {
      expect(
        find.descendant(of: _rowOf(title), matching: find.byType(ProfileFace)),
        findsNothing,
        reason: title,
      );
    }

    // «Sin carpeta» desaparece: la carpeta solo se escribe cuando existe.
    expect(find.text('Sin carpeta'), findsNothing);
    expect(_key('session-folder-l11-c'), findsNothing);
    expect(_text(tester, _key('session-folder-l11-b')), 'tabernas-web');

    // Título primero, en negrita, una línea con puntos suspensivos, en la
    // tinta del título (ya no gris).
    final title = find.text(_folderTitle);
    final titleText = tester.widget<Text>(title);
    expect(titleText.maxLines, 1);
    expect(titleText.overflow, TextOverflow.ellipsis);
    expect(titleText.style?.fontWeight, FontWeight.w500);
    expect(titleText.style?.color, colors.textPrimary);

    // Debajo, la línea de apoyo: carpeta y hora en la misma línea, grises.
    final titleRect = tester.getRect(title);
    final folder = tester.getRect(_key('session-folder-l11-b'));
    final time = tester.getRect(_key('session-time-l11-b'));
    expect(time.top, greaterThanOrEqualTo(titleRect.bottom));
    expect(folder.top, greaterThanOrEqualTo(titleRect.bottom));
    expect(time.center.dy, moreOrLessEquals(folder.center.dy, epsilon: 4));
    expect(time.left, greaterThan(folder.right));
    expect(
      tester.widget<Text>(_key('session-time-l11-b')).style?.color,
      colors.textTertiary,
    );
    // Sin carpeta, la hora sola, también bajo el título.
    expect(
      tester.getRect(_key('session-time-l11-c')).top,
      greaterThanOrEqualTo(tester.getRect(find.text(_noFolderTitle)).bottom),
    );

    // el propietario, 09-dic: sin la línea fina de T3 bajo la fila: cada chat va en
    // su cajita (el contorno de caja alrededor del título).
    expect(_key('session-separator-l11-b'), findsNothing);
    expect(boxEdgesAround(find.text(_folderTitle)), findsOneWidget);
    await l11Unmount(tester);
  });

  testWidgets('v3: la que trabaja se queda en su día (sin «EN VIVO»): aro '
      'delante, estado en la línea gris y sin ■', (tester) async {
    await l11PumpList(tester, sessions: l11Sessions());

    expect(_header('EN VIVO'), findsNothing);
    expect(_header('En vivo'), findsNothing);
    final today = _header('Hoy');
    expect(today, findsOneWidget);
    final liveTitle = tester.getRect(find.text(_liveTitle));
    expect(liveTitle.top, greaterThan(tester.getRect(today).bottom));

    final row = tester.getRect(_rowOf(_liveTitle));
    final ring = tester.getRect(_key('session-working-ring-l11-a'));
    final status = tester.getRect(_key('session-running-l11-a'));
    for (final part in [ring, status, liveTitle]) {
      expect(row.contains(part.center), isTrue, reason: '$part in $row');
    }
    // Opción C: el aro, delante, en el sitio del icono de mensaje.
    expect(ring.right, lessThanOrEqualTo(liveTitle.left));
    expect(status.top, greaterThanOrEqualTo(liveTitle.bottom));
    expect(find.byKey(const ValueKey('session-row-stop')), findsNothing);
    expect(_key('session-live-dot-l11-a'), findsNothing);
    final colors = Theme.of(tester.element(_key('session-time-l11-b'))).hermes;
    expect(
      tester.widget<Text>(_key('session-running-l11-a')).style?.color,
      colors.textSecondary,
    );
    // La hora sigue a la derecha, bajo el estado.
    expect(
      tester.getRect(_key('session-time-l11-a')).top,
      greaterThanOrEqualTo(
        tester.getRect(_key('session-status-working-l11-a')).bottom - 0.5,
      ),
    );
    await l11Unmount(tester);
  });

  testWidgets('«Todo»: el perfil como texto gris delante de la hora, sin '
      'caras; en «Chats» no se escribe', (tester) async {
    await l11PumpList(tester, sessions: l11Sessions());
    BotRosterRegistry.shared.publish(a11yConnection.id, 'QA', const [
      AgentProfile(name: 'default', isDefault: true, displayName: 'xPeta'),
      AgentProfile(name: 'oficina', displayName: 'oficina'),
    ]);
    addTearDown(() => BotRosterRegistry.shared.forget(a11yConnection.id));
    await tester.pump();
    expect(_key('session-profile-l11-b'), findsNothing);

    await tester.tap(_key('session-filter-everything'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    final colors = Theme.of(tester.element(_key('session-time-l11-b'))).hermes;
    final who = _key('session-profile-l11-b');
    expect(_text(tester, who), 'xPeta');
    expect(tester.widget<Text>(who).style?.color, colors.textTertiary);
    final whoRect = tester.getRect(who);
    final time = tester.getRect(_key('session-time-l11-b'));
    expect(whoRect.right, lessThan(time.left));
    expect(whoRect.center.dy, moreOrLessEquals(time.center.dy, epsilon: 4));
    expect(
      find.descendant(
        of: _rowOf(_folderTitle),
        matching: find.byType(ProfileFace),
      ),
      findsNothing,
    );
    await l11Unmount(tester);
  });

  testWidgets('«Todo» a 280 dp y texto ×2: sin desbordes, la hora cabe y el '
      'perfil, si se ve, va delante', (tester) async {
    await l11PumpList(
      tester,
      sessions: l11Sessions(),
      width: 280,
      textScale: 2,
    );
    BotRosterRegistry.shared.publish(a11yConnection.id, 'QA', const [
      AgentProfile(name: 'default', isDefault: true, displayName: 'xPeta'),
      AgentProfile(name: 'oficina', displayName: 'oficina'),
    ]);
    addTearDown(() => BotRosterRegistry.shared.forget(a11yConnection.id));
    await tester.pump();
    // A texto ×2 los segmentos se desplazan en horizontal: «Todo» queda
    // fuera de los 280 dp hasta que se trae a la vista.
    await tester.ensureVisible(_key('session-filter-everything'));
    await tester.pump();
    await tester.tap(_key('session-filter-everything'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.takeException(), isNull);
    // v3: one grey line; its state is read whole first, the profile and
    // the folder follow only if the line has room (here it may not).
    final time = tester.getRect(_key('session-time-l11-b'));
    expect(time.right, lessThanOrEqualTo(280));
    final whoKey = _key('session-profile-l11-b');
    if (whoKey.evaluate().isNotEmpty) {
      expect(tester.getRect(whoKey).right, lessThan(time.left));
    }
    await l11Unmount(tester);
  });

  for (final width in [280.0, 390.0]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('a $width dp y texto ×$scale la fila nueva y la que '
          'trabaja caben', (tester) async {
        await l11PumpList(
          tester,
          sessions: l11Sessions(),
          width: width,
          textScale: scale,
        );
        expect(tester.takeException(), isNull);
        final ring = tester.getRect(_key('session-working-ring-l11-a'));
        expect(ring.right, lessThanOrEqualTo(width));
        expect(find.byKey(const ValueKey('session-row-stop')), findsNothing);
        expect(find.text('Sin carpeta'), findsNothing);
        await l11Unmount(tester);
      });
    }
  }

  // El estado de la fila en vivo se lee entero: la carpeta cede su sitio,
  // no el estado (antes cada uno recibía como mucho la mitad de la línea).
  for (final width in [280.0, 390.0]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('a $width dp y texto ×$scale el estado de la fila en vivo '
          'no se corta; la carpeta, solo si sobra sitio', (tester) async {
        await l11PumpList(
          tester,
          sessions: l11Sessions(),
          width: width,
          textScale: scale,
        );
        expect(tester.takeException(), isNull);
        final state = _key('session-running-l11-a');
        expect(_text(tester, state), 'Trabajando…');
        // v3 (encargo: una línea fija con elipsis, el alto no cambia): entero
        // salvo en el extremo de 280 dp con texto ×2, donde la línea no da
        // para tanto y cede con «…»; aun así se ve su comienzo.
        if (width == 280 && scale == 2) {
          expect(tester.getSize(state).width, greaterThan(0));
        } else {
          expect(
            _paragraph(tester, state).didExceedMaxLines,
            isFalse,
            reason: 'el estado se corta a $width dp ×$scale',
          );
        }
        final folder = _key('session-folder-l11-a');
        if (width == 390 && scale == 1) {
          expect(_text(tester, folder), 'console-150');
          expect(_paragraph(tester, folder).didExceedMaxLines, isFalse);
        }
        // v3: the state first, the folder after it.
        if (folder.evaluate().isNotEmpty) {
          expect(
            tester.getRect(folder).left,
            greaterThanOrEqualTo(tester.getRect(state).right),
          );
        }
        await l11Unmount(tester);
      });
    }
  }
}
