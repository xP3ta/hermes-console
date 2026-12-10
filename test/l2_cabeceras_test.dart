// L2 · Cabeceras (tanda 2, decisiones del propietario del 04-dic viendo T3 en el
// Fold). Rojo estructural antes del arreglo:
//
//  1. Marco redondo en TODAS las pantallas: el chat y las de primer y segundo
//     nivel (HermesAppBar) pintan la misma banda con la tarjeta del contenido
//     redondeada debajo; ninguna pinta la banda plana con degradado de antes
//     (`hermes-app-bar-scrim/veil/veil-tail`). El borde del chat sube a la
//     fila (no a la franja de avisos) y lleva un filo. the owner (08-dic): ese
//     filo, neutro (el tono de los separadores), sin el color del tema
//     (test/header_edge_neutral_test.dart).
//  2. Título pegado a la izquierda (tras la cápsula del menú), no centrado.
//  3. Sin punto verde en la fila «Bots» del cajón.
//  4. Input: enviar algo más grande y más cerca del micro, con 48 dp de toque
//     y sin que los toques se pisen.
//  5. Logo oficial de Claude (no la A\ de Anthropic) para los modelos Claude.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/design/tokens.dart' show HermesSpace;
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/console_composer.dart';
import 'package:hermes_android/core/widgets/dock.dart' show dockRailFootprint;
import 'package:hermes_android/core/widgets/floating_chat_header.dart';
import 'package:hermes_android/core/widgets/general_dock_shell.dart'
    show GeneralDockShell;
import 'package:hermes_android/core/widgets/hermes_drawer.dart';
import 'package:hermes_android/core/widgets/island.dart';
import 'package:hermes_android/core/widgets/provider_logo.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/a11y_main_screen_harness.dart';
import 'support/header_sweep.dart';
import 'support/header_sweep_screens.dart';

/// Los dos anchos del encargo: el móvil y el Fold abierto.
const _widths = [390.0, 630.0];

/// Oscuro y claro de la familia por defecto.
const _themes = ['console', 'console-light'];

/// Pantallas de primer y segundo nivel con [HermesAppBar] del barrido.
const _screens = ['conversaciones', 'ajustes', 'look-and-feel', 'temas'];

/// El filo pintado por el marco bajo [finder], o null si no hay ninguno.
Color? _edgeColor(WidgetTester tester, Finder finder) {
  Color? found;
  final box = tester.renderObject(finder);
  expect(
    box,
    paints..something((method, args) {
      if (method != #drawPath &&
          method != #drawRRect &&
          method != #drawDRRect) {
        return false;
      }
      final paint = args.last as Paint;
      if (paint.style != PaintingStyle.stroke) return false;
      found = paint.color;
      return true;
    }),
    reason: 'el marco no pinta ningún filo (trazo) en el borde de la tarjeta',
  );
  return found;
}

Widget _chatHeaderApp(String themeId) => MaterialApp(
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: AppTheme.fromId(themeId),
  home: Scaffold(
    body: Stack(
      children: [
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: FloatingChatHeader(
            title: 'Nuevo chat',
            faces: const SizedBox.shrink(),
            leading: FloatingHeaderButton(
              icon: HIcons.menu_rounded,
              tooltip: 'Menú',
              onPressed: () {},
            ),
            trailingSecondary: FloatingHeaderButton(
              icon: HIcons.view_sidebar_outlined,
              tooltip: 'Panel',
              onPressed: () {},
            ),
            trailing: FloatingHeaderButton(
              icon: HIcons.more_horiz_rounded,
              tooltip: 'Más',
              onPressed: () {},
            ),
            pill: const ChatIsland(
              name: 'xPeta',
              status: IslandStatus.idle,
              restHidden: true,
            ),
          ),
        ),
      ],
    ),
  ),
);

void _chatView(WidgetTester tester, double width) {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = Size(width, 800)
    ..padding = const FakeViewPadding(top: 24)
    ..viewPadding = const FakeViewPadding(top: 24);
  addTearDown(tester.view.reset);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('1 · marco redondo', () {
    for (final width in _widths) {
      for (final themeId in _themes) {
        testWidgets('chat @${width.toInt()} $themeId: el borde sube a la fila '
            'y lleva un filo neutro, el tono de los separadores', (
          tester,
        ) async {
          _chatView(tester, width);
          await tester.pumpWidget(_chatHeaderApp(themeId));
          final frame = find.byKey(const ValueKey('floating-header-scrim'));
          final painter =
              tester.widget<CustomPaint>(frame).painter!
                  as ChatHeaderBandPainter;
          // Esperado: el borde de la tarjeta justo bajo la fila de la
          // cabecera (24 de barra de estado + la fila).
          expect(
            painter.extent,
            24 + FloatingChatHeader.rowHeight,
            reason: 'borde de la tarjeta del chat (dp desde arriba)',
          );
          final colors = AppTheme.fromId(themeId).hermes;
          final edge = _edgeColor(tester, frame);
          expect(edge, isNotNull);
          // el propietario (08-dic): sin el color del tema; el de los separadores.
          expect(edge!.toARGB32(), colors.divider.toARGB32());
        });
      }
    }

    for (final id in _screens) {
      testWidgets('$id: el marco del chat, sin la banda plana', (tester) async {
        addTearDown(tester.view.reset);
        addTearDown(clearA11yPlatformMocks);
        final screen = sweepScreens.firstWhere((s) => s.id == id);
        final report = <String>[];
        for (final width in _widths) {
          for (final themeId in _themes) {
            final where = '$id @${width.toInt()} $themeId';
            tester.view.physicalSize = Size(width, 1400);
            tester.view.devicePixelRatio = 1;
            final home = await screen.build(tester);
            await tester.pumpWidget(sweepApp(home, themeId: themeId, scale: 1));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 300));
            await tester.pump(const Duration(milliseconds: 600));
            final bars = find.byType(AppBar);
            if (bars.evaluate().isEmpty) {
              report.add('$where: sin AppBar propio (lo pinta el shell)');
            } else {
              for (final flat in const [
                'hermes-app-bar-scrim',
                'hermes-app-bar-veil',
                'hermes-app-bar-veil-tail',
              ]) {
                final n = find.byKey(ValueKey(flat)).evaluate().length;
                if (n != 0) report.add('$where: banda plana «$flat» ×$n');
              }
              final frame = find.byKey(const ValueKey('hermes-app-bar-frame'));
              final frames = frame.evaluate().length;
              if (frames != 1) {
                report.add('$where: marco esperado 1, actual $frames');
              } else {
                final painter =
                    tester.widget<CustomPaint>(frame).painter!
                        as ChatHeaderBandPainter;
                final foot = tester.getRect(bars.first).bottom;
                if ((painter.extent - foot).abs() > 0.5) {
                  report.add(
                    '$where: borde de la tarjeta en ${painter.extent}, '
                    'esperado al pie de la cabecera ($foot)',
                  );
                }
              }
              // El título, pegado a la izquierda (tras el botón inicial).
              final title = find.descendant(
                of: find.byType(AppBar),
                matching: find.byType(Text),
              );
              if (title.evaluate().isNotEmpty) {
                final left = tester.getRect(title.first).left;
                if (left > 72) {
                  report.add('$where: título a $left dp del borde (> 72)');
                }
              }
            }
            await tester.pumpWidget(const SizedBox());
          }
        }
        // ignore: avoid_print
        print('MARCO $id:\n${report.join('\n')}');
        expect(
          report.where((l) => !l.contains('sin AppBar propio')),
          isEmpty,
          reason: report.join('\n'),
        );
      });
    }
  });

  // Revisión del coordinador: a 630 dp una pantalla SIN raíl al lado
  // (Look & Feel, una ruta empujada) pintaba una muesca de banda en la
  // columna del raíl: la tarjeta se apartaba por el ancho de la ventana,
  // no porque hubiera un raíl. Con el raíl real (Ajustes, su dock), la
  // tarjeta empieza a su derecha.
  group('1b · la tarjeta se aparta solo de un raíl que existe', () {
    for (final (id, rail) in const [
      ('look-and-feel', false),
      ('ajustes', true),
    ]) {
      testWidgets(
        '$id @630: ${rail ? 'junto a su raíl' : 'sin raíl, desde el '
                  'borde'}',
        (tester) async {
          addTearDown(tester.view.reset);
          addTearDown(clearA11yPlatformMocks);
          tester.view.physicalSize = const Size(630, 1400);
          tester.view.devicePixelRatio = 1;
          final screen = sweepScreens.firstWhere((s) => s.id == id);
          final home = await screen.build(tester);
          await tester.pumpWidget(sweepApp(home, themeId: 'console', scale: 1));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          await tester.pump(const Duration(milliseconds: 600));
          // A 630 dp el shell del dock (GeneralDockShell) pone su raíl al lado
          // del cuerpo; sin shell no hay raíl.
          final railShown = find.byType(GeneralDockShell).evaluate().isNotEmpty;
          expect(railShown, rail, reason: 'el raíl en pantalla');
          final painter =
              tester
                      .widget<CustomPaint>(
                        find.byKey(const ValueKey('hermes-app-bar-frame')),
                      )
                      .painter!
                  as ChatHeaderBandPainter;
          final expected = rail
              ? dockRailFootprint(tester.element(find.byType(AppBar).first))
              : 0.0;
          // ignore: avoid_print
          print(
            'RAÍL $id @630: tarjeta desde ${painter.start} (esperado $expected)',
          );
          expect(painter.start, expected, reason: 'inicio de la tarjeta (dp)');
        },
      );
    }
  });

  group('2 · título a la izquierda', () {
    for (final width in _widths) {
      testWidgets('chat @${width.toInt()}: tras la cápsula del menú', (
        tester,
      ) async {
        _chatView(tester, width);
        await tester.pumpWidget(_chatHeaderApp('console'));
        final title = tester.getRect(
          find.byKey(const ValueKey('chat-header-title')),
        );
        final menu = tester.getRect(
          find.byKey(const ValueKey('floating-header-capsule-start')),
        );
        // ignore: avoid_print
        print(
          'TÍTULO @${width.toInt()}: izquierda ${title.left}, '
          'cápsula del menú acaba en ${menu.right}',
        );
        expect(
          title.left - menu.right,
          closeTo(FloatingChatHeader.titleGap, 0.5),
          reason: 'aire entre la cápsula del menú y el título',
        );
      });
    }
  });

  group('3 · cajón', () {
    testWidgets('la fila «Bots» no lleva punto verde', (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final manager = await ConnectionManager.create(
        await SharedPreferences.getInstance(),
      );
      final scaffold = GlobalKey<ScaffoldState>();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
          theme: AppTheme.fromId('console'),
          localizationsDelegates: Strings.localizationsDelegates,
          supportedLocales: Strings.supportedLocales,
          home: Scaffold(
            key: scaffold,
            drawer: HermesDrawer(
              connection: a11yConnection,
              connManager: manager,
              connected: true,
              current: DrawerSection.home,
            ),
          ),
        ),
      );
      scaffold.currentState!.openDrawer();
      await tester.pumpAndSettle();
      final row = find.ancestor(
        of: find.text('Bots'),
        matching: find.byWidgetPredicate(
          (w) => w.runtimeType.toString() == '_DrawerItem',
        ),
      );
      expect(row, findsOneWidget);
      final dots = find.descendant(
        of: row,
        matching: find.byWidgetPredicate(
          (w) => w.runtimeType.toString() == '_StatusDot',
        ),
      );
      expect(
        dots.evaluate().length,
        0,
        reason: 'puntos en la fila «Bots» (esperado 0)',
      );
    });
  });

  group('4 · input', () {
    testWidgets('enviar más grande y más cerca del micro, 48 dp de toque', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final controller = TextEditingController(text: 'Hola');
      final focus = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
          theme: AppTheme.fromId('console'),
          localizationsDelegates: Strings.localizationsDelegates,
          supportedLocales: Strings.supportedLocales,
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ConsoleComposer(
                controller: controller,
                focusNode: focus,
                onSend: (_, _) {},
                onAttach: (_) {},
                dictation: ConsoleComposerDictation(
                  onStart: () {},
                  onStop: () {},
                  onCancel: () {},
                  onSend: () {},
                ),
                topPadding: 0,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final face = tester.getRect(
        find.byKey(const ValueKey('composer-send-face')),
      );
      final target = tester.getRect(
        find.ancestor(
          of: find.byKey(const ValueKey('composer-send-face')),
          matching: find.byType(InkResponse),
        ),
      );
      final micGlyph = tester.getRect(
        find.descendant(
          of: find.byKey(const ValueKey('mic')),
          matching: find.byType(Icon),
        ),
      );
      final micTarget = tester.getRect(find.byKey(const ValueKey('mic')));
      final air = face.left - micGlyph.right;
      // ignore: avoid_print
      print(
        'INPUT: cara de enviar ${face.width}x${face.height}, toque '
        '${target.width}x${target.height}; aire micro→enviar $air dp; '
        'toque del micro ${micTarget.width}x${micTarget.height} '
        '(${micTarget.left}–${micTarget.right}), toque de enviar '
        '${target.left}–${target.right}',
      );
      expect(face.width, greaterThan(28), reason: 'cara de enviar (dp)');
      expect(face.width, lessThan(HermesSpace.tap), reason: 'sin inflar');
      expect(target.width, greaterThanOrEqualTo(HermesSpace.tap));
      expect(target.height, greaterThanOrEqualTo(HermesSpace.tap));
      expect(micTarget.width, greaterThanOrEqualTo(HermesSpace.tap));
      expect(air, lessThan(20), reason: 'aire entre el micro y enviar (dp)');
      // Juntos, nunca pisándose.
      expect(micTarget.right, lessThanOrEqualTo(target.left + 0.5));
    });
  });

  group('5 · logo de Claude', () {
    test('un modelo Claude lleva el logo oficial de Claude', () {
      for (final model in const [
        'claude-sonnet-5-5',
        'claude-opus-5-5',
        'anthropic/claude-sonnet-4.5',
      ]) {
        final spec = resolveProviderLogo(model: model);
        expect(spec.id, 'claude', reason: model);
        expect(spec.hasGlyph, isTrue, reason: model);
      }
      // El proveedor Anthropic sin modelo conserva su marca.
      expect(resolveProviderLogo(provider: 'anthropic').id, 'anthropic');
    });
  });
}
