// barra-1463 ronda 2 (el propietario, variante A de v46): la cabecera del chat es UNA
// fila de 56 dp (64 desde el tramo 10), calcando AndroidScreenHeader.android.tsx de T3: el botón de
// menú a la izquierda, el sprite DENTRO de la fila a la izquierda del
// nombre, y a la derecha panel y ⋯, todos sin círculo. Y el sprite se mueve
// como en la app oficial de Hermes («Bot characters breathe while idle and
// move about while an agent is working»): respira en reposo, se mueve al
// trabajar, y queda quieto con movimiento reducido.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/floating_chat_header.dart';
import 'package:hermes_android/core/widgets/island.dart';
import 'package:hermes_android/core/widgets/mascot/header_mascot.dart';
import 'package:hermes_android/core/widgets/mascot/mascot_sprite.dart';
import 'package:hermes_android/core/widgets/mascot/mascot_state.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

const _menu = ValueKey('menu');
const _views = ValueKey('panel');
const _more = ValueKey('mas');
const _face = ValueKey('cara');

Widget _app(Widget home, {bool reduceMotion = false}) => MaterialApp(
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: AppTheme.fromId('console'),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
    child: child!,
  ),
  home: home,
);

void _phone(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(412, 900);
  tester.view.padding = const FakeViewPadding(top: 24);
  tester.view.viewPadding = const FakeViewPadding(top: 24);
  addTearDown(tester.view.reset);
}

Widget _header({Widget? faces, VoidCallback? onIsland}) => Scaffold(
  body: Stack(
    children: [
      Positioned(
        top: 0,
        left: 0,
        right: 0,
        child: FloatingChatHeader(
          glass: true,
          faces:
              faces ??
              const SizedBox.square(
                key: _face,
                dimension: FloatingChatHeader.faceSize,
              ),
          leading: FloatingHeaderButton(
            key: _menu,
            icon: HIcons.menu_rounded,
            tooltip: 'Menú',
            onPressed: () {},
          ),
          trailingSecondary: FloatingHeaderButton(
            key: _views,
            icon: HIcons.view_sidebar_outlined,
            tooltip: 'Panel',
            onPressed: () {},
          ),
          trailing: FloatingHeaderButton(
            key: _more,
            icon: HIcons.more_horiz_rounded,
            tooltip: 'Más',
            onPressed: () {},
          ),
          pill: ChatIsland(
            name: 'xPeta',
            status: IslandStatus.idle,
            onTap: onIsland,
          ),
        ),
      ),
    ],
  ),
);

MascotSpriteDebugView _sprite(WidgetTester tester) =>
    tester.state(find.byType(MascotSprite)) as MascotSpriteDebugView;

Widget _engine(HeaderMascotState state) => Builder(
  builder: (context) => buildHeaderMascot(
    context,
    HeaderMascotRequest(identity: 'hermes', state: state, name: 'Hermes'),
  ),
);

void main() {
  group('una fila (v46 A)', () {
    // Tramo 8 (el propietario): en filas de menos de 340 dp la cara se oculta, para
    // que la isla no encoja su texto; el menú deja solo 4 dp hasta lo que
    // sigue. Negativa: a 390 dp la cara está.
    for (final (width, faceShows) in const [(330.0, false), (390.0, true)]) {
      testWidgets('a ${width.toInt()} dp la cara '
          '${faceShows ? 'está' : 'se oculta'}; 4 dp tras el menú', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 900);
        tester.view.padding = const FakeViewPadding(top: 24);
        tester.view.viewPadding = const FakeViewPadding(top: 24);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(_app(_header()));
        await tester.pump();
        final menu = tester.getRect(find.byKey(_menu));
        final pill = tester.getRect(find.byType(ChatIsland));
        expect(
          find.byKey(const ValueKey('floating-header-faces')),
          faceShows ? findsOneWidget : findsNothing,
        );
        expect(find.byKey(_face), faceShows ? findsOneWidget : findsNothing);
        final next = faceShows
            ? tester.getRect(
                find.byKey(const ValueKey('floating-header-faces')),
              )
            : pill;
        expect(next.left - menu.right, closeTo(4, 0.01));
        expect(find.byType(FloatingChatHeader), findsOneWidget);
      });
    }

    // Tramo 10 (el propietario, la 14065 en su móvil: «se ve pequeña»): la fila mide
    // 64 dp y los iconos de menú, panel y ⋯ 26 dp en un área de 48, sin
    // círculo. La cara y la píldora del nombre no cambian (las rediseña el propietario).
    testWidgets('tramo 10: fila de 64, iconos de 26 en un área de 48', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(_app(_header()));
      await tester.pump();
      // Ronda 150 (v71 C): the header is the 64 dp row and, under it, the
      // notice lane, inside its extent: 104 dp.
      expect(FloatingChatHeader.heightFor(TextScaler.noScaling), 104);
      final extent = FloatingChatHeader.insetFor(
        tester.element(find.byKey(_menu)),
      );
      expect(extent, 24 + 104);
      final island = tester.getRect(find.byType(ChatIsland));
      for (final key in [_menu, _views, _more]) {
        final target = tester.getRect(find.byKey(key));
        expect(target.size, const Size.square(48), reason: '$key');
        final icon = find.descendant(
          of: find.byKey(key),
          matching: find.byType(Icon),
        );
        expect(tester.widget<Icon>(icon).size, 26, reason: '$key');
        expect(tester.getSize(icon), const Size.square(26), reason: '$key');
        // On the row's line, inside the row.
        expect(target.center.dy, closeTo(island.center.dy, 0.5));
        expect(target.top, greaterThanOrEqualTo(24));
        expect(target.bottom, lessThanOrEqualTo(extent));
      }
      // Negative: no circle, and nothing of the old 56 dp row.
      expect(
        find.byKey(const ValueKey('floating-header-button-face')),
        findsNothing,
      );
      expect(extent, isNot(24 + 56));
    });

    // Tramo 5 (el propietario): la cara de la fila mide 26 dp, como la maqueta v46 A,
    // con un hueco de 6 dp hasta el nombre.
    testWidgets('la cara mide 26 dp y deja 6 dp hasta el nombre', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(_app(_header()));
      await tester.pump();
      final slot = tester.getRect(
        find.byKey(const ValueKey('floating-header-faces')),
      );
      final pill = tester.getRect(find.byType(ChatIsland));
      expect(slot.size, const Size.square(26));
      expect(pill.left - slot.right, closeTo(6, 0.01));
    });

    // Tramo 5 (el propietario): tocar la cara hace lo mismo que tocar el nombre; antes
    // la cara estaba encima de la isla y su toque caía en ella.
    testWidgets('tocar la cara hace lo mismo que tocar el nombre; una sola '
        'cabecera', (tester) async {
      _phone(tester);
      var taps = 0;
      await tester.pumpWidget(_app(_header(onIsland: () => taps++)));
      await tester.pump();
      expect(find.byType(FloatingChatHeader), findsOneWidget);
      await tester.tap(find.byType(ChatIsland));
      expect(taps, 1);
      await tester.tapAt(tester.getCenter(find.byKey(_face)));
      expect(taps, 2, reason: 'la cara abre lo mismo que el nombre');
      // Negativa: el menú no lo hace.
      await tester.tap(find.byKey(_menu));
      expect(taps, 2);
    });

    // Tramo 10 (el propietario): 64 dp, no longer 56.
    test('la fila mide 64 dp bajo la barra de estado', () {
      // Ronda 150 (v71 C): the header is the 64 dp row and, under it, the
      // notice lane, inside its extent: 104 dp.
      expect(FloatingChatHeader.heightFor(TextScaler.noScaling), 104);
      expect(FloatingChatHeader.rowHeight, 64);
      // Negative: never the old 56 dp row.
      expect(FloatingChatHeader.rowHeight, isNot(56));
    });

    testWidgets('una sola cabecera; el sprite dentro de la fila, a la '
        'izquierda del nombre y tras el menú', (tester) async {
      _phone(tester);
      await tester.pumpWidget(_app(_header()));
      await tester.pump();
      expect(find.byType(FloatingChatHeader), findsOneWidget);
      final extent = FloatingChatHeader.insetFor(
        tester.element(find.byKey(_menu)),
      );
      // Ronda 150 (v71 C): the 64 dp row and the notice lane under it.
      expect(extent, 24 + 104);
      final face = tester.getRect(find.byKey(_face));
      final pill = tester.getRect(find.byType(ChatIsland));
      final menu = tester.getRect(find.byKey(_menu));
      final more = tester.getRect(find.byKey(_more));
      // Todo en la misma fila, por debajo de la barra de estado.
      for (final (name, r) in [
        ('cara', face),
        ('nombre', pill),
        ('menú', menu),
        ('⋯', more),
      ]) {
        expect(r.top, greaterThanOrEqualTo(24), reason: name);
        expect(r.bottom, lessThanOrEqualTo(extent), reason: name);
      }
      expect(face.center.dy, closeTo(pill.center.dy, 1));
      expect(face.center.dy, closeTo(menu.center.dy, 1));
      // El sprite a la izquierda del nombre, tras el menú (título a la
      // izquierda, como T3), no encima de la píldora.
      expect(face.left, greaterThanOrEqualTo(menu.right));
      expect(face.right, lessThanOrEqualTo(pill.left));
      expect(pill.right, lessThanOrEqualTo(more.left));
    });

    testWidgets('los botones sin círculo (iconos de T3)', (tester) async {
      _phone(tester);
      await tester.pumpWidget(_app(_header()));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('floating-header-button-face')),
        findsNothing,
      );
      for (final key in [_menu, _views, _more]) {
        expect(
          find.descendant(of: find.byKey(key), matching: find.byType(Icon)),
          findsOneWidget,
          reason: '$key',
        );
      }
    });
  });

  group('el sprite se mueve como en la app oficial', () {
    setUp(() => debugMascotSpritesStill = false);
    tearDown(() => debugMascotSpritesStill = true);

    testWidgets('en reposo respira: se mueve y toca idle', (tester) async {
      await tester.pumpWidget(_app(_engine(HeaderMascotState.idle)));
      await tester.pump();
      expect(_sprite(tester).debugMoving, isTrue);
      expect(_sprite(tester).debugPlaying, MascotState.idle);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('trabajando se mueve con un estado distinto de idle', (
      tester,
    ) async {
      await tester.pumpWidget(_app(_engine(HeaderMascotState.working)));
      await tester.pump();
      expect(_sprite(tester).debugMoving, isTrue);
      expect(_sprite(tester).debugPlaying, isNot(MascotState.idle));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('con movimiento reducido, quieto y sin temporizadores', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(_engine(HeaderMascotState.working), reduceMotion: true),
      );
      await tester.pump();
      expect(_sprite(tester).debugMoving, isFalse);
      expect(debugMascotActiveTimers, 0);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
