// Vistas v3 (QA 9709, the owner): the chat's header with [Vistas] [Ajustes],
// two round buttons apart, and «Vistas» a switch that shows its state. The
// header was of the same glass as the composer (Navegador's strip: one blur
// for all its pieces, the composer's veil, the soft fade); solido-1459 (the owner:
// solid surfaces like the official app, the same on every phone) makes it
// today's solid header everywhere: no blur, the chrome's solid fill, no
// shadow, and the page colour solid down to the header's extent.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/glass_strip.dart';
import 'package:hermes_android/core/design/tokens.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/floating_chat_header.dart';
import 'package:hermes_android/core/widgets/frosted_backdrop.dart';
import 'package:hermes_android/core/widgets/hermes_app_bar.dart';
import 'package:hermes_android/core/widgets/island.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/core/design/hicons.dart';

const _menu = ValueKey('test-menu');
const _views = ValueKey('test-views');
const _settings = ValueKey('test-settings');

Widget _app(
  Widget home, {
  ThemeData? theme,
  double textScale = 1,
  bool reduceMotion = false,
  bool highContrast = false,
  TextDirection? textDirection,
}) => MaterialApp(
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: theme ?? AppTheme.fromId('classic-dark'),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      textScaler: TextScaler.linear(textScale),
      disableAnimations: reduceMotion,
      highContrast: highContrast,
    ),
    child: textDirection == null
        ? child!
        : Directionality(textDirection: textDirection, child: child!),
  ),
  home: home,
);

void _size(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.view.padding = const FakeViewPadding(top: 24);
  tester.view.viewPadding = const FakeViewPadding(top: 24);
  addTearDown(tester.view.reset);
}

/// A chat's header over lines of text, as the transcript under it.
Widget _chat({
  bool glass = true,
  bool viewsOn = false,
  VoidCallback? onPickPanel,
  int glassPriority = FloatingChatHeader.chatGlassPriority,
}) => Scaffold(
  body: Stack(
    children: [
      Positioned.fill(
        child: ListView(
          children: [
            for (var i = 0; i < 40; i++)
              Text('Línea $i de la conversación que pasa por detrás'),
          ],
        ),
      ),
      Positioned(
        top: 0,
        left: 0,
        right: 0,
        child: FloatingChatHeader(
          glass: glass,
          glassPriority: glassPriority,
          faces: const SizedBox.square(dimension: FloatingChatHeader.faceSize),
          leading: FloatingHeaderButton(
            key: _menu,
            icon: HIcons.menu_rounded,
            tooltip: 'Menú',
            onPressed: () {},
          ),
          trailingSecondary: FloatingHeaderButton(
            key: _views,
            icon: HIcons.view_sidebar_outlined,
            selectedIcon: HIcons.view_sidebar,
            toggled: viewsOn,
            tooltip: viewsOn ? 'Cerrar el panel' : 'Abrir el panel',
            onPressed: () {},
            longPressLabel: 'Elegir panel',
            onLongPress: onPickPanel ?? () {},
          ),
          trailing: FloatingHeaderButton(
            key: _settings,
            icon: HIcons.more_horiz_rounded,
            tooltip: 'Esta conversación',
            onPressed: () {},
          ),
          pill: const ChatIsland(
            name: 'Hermes · 2 en marcha',
            status: IslandStatus.working,
          ),
        ),
      ),
    ],
  ),
);

List<BackdropFilterLayer> _filters(WidgetTester tester) =>
    tester.layers.whereType<BackdropFilterLayer>().toList();

/// barra-1463 (the owner, v46 A): the header's buttons are bare icons, as T3's;
/// the circles do not come back. The icon of the button [key].
Rect _glyph(WidgetTester tester, Key key) => tester.getRect(
  find.descendant(of: find.byKey(key), matching: find.byType(Icon)).first,
);

/// The button [key] is a bare icon in the chrome's [ink], on the header's
/// solid band; negative: no circle under it.
void _expectBare(WidgetTester tester, Key key, Color ink) {
  expect(
    find.descendant(
      of: find.byKey(key),
      matching: find.byKey(const ValueKey('floating-header-button-face')),
    ),
    findsNothing,
    reason: '$key: no circle',
  );
  final icon = tester.widget<Icon>(
    find.descendant(of: find.byKey(key), matching: find.byType(Icon)).first,
  );
  expect(icon.color, ink, reason: '$key');
}

/// The shadows under the island's surface.
List<BoxShadow>? _islandShadows(WidgetTester tester) =>
    (tester
                .widget<DecoratedBox>(
                  find
                      .descendant(
                        of: find.byType(IslandSurface),
                        matching: find.byType(DecoratedBox),
                      )
                      .first,
                )
                .decoration
            as ShapeDecoration)
        .shadows;

/// barra-1463 (T3): the chat header's band, the theme's surface, opaque,
/// down to the header's extent; below it only the card's corners
/// ([FloatingChatHeader.scrimTail]), no fade.
void _expectSolidScrim(WidgetTester tester, HermesThemeColors colors) {
  final scrim = _scrim(tester);
  expect(scrim.color, FloatingChatHeader.bandColor(colors));
  expect(scrim.color.a, 1);
  final height = tester
      .getRect(find.byKey(const ValueKey('floating-header-scrim')))
      .height;
  // L2 (the owner, 04-dic): the card's edge goes up to the row; the notice lane
  // under it is the card's, not the band's.
  expect(
    scrim.extent,
    closeTo(
      height -
          FloatingChatHeader.scrimTail -
          (FloatingChatHeader.heightFor(TextScaler.noScaling) -
              FloatingChatHeader.rowHeight),
      0.001,
    ),
  );
}

Color _islandFill(WidgetTester tester) => tester
    .widget<Material>(
      find
          .descendant(
            of: find.byType(IslandSurface),
            matching: find.byType(Material),
          )
          .first,
    )
    .color!;

ChatHeaderBandPainter _scrim(WidgetTester tester) =>
    tester
            .widget<CustomPaint>(
              find.byKey(const ValueKey('floating-header-scrim')),
            )
            .painter!
        as ChatHeaderBandPainter;

void main() {
  tearDown(() {
    FrostedBackdropPolicy.blurAllowed.value = true;
    FrostedBackdropPolicy.reducedPerformance.value = false;
  });

  group('the header of glass', () {
    for (final id in ['classic-dark', 'console-light']) {
      testWidgets('$id: solido-1459: no blur for the whole header; every '
          'piece in the chrome\'s solid fill, with no shadow; the solid '
          'band', (tester) async {
        _size(tester, const Size(390, 844));
        final theme = AppTheme.fromId(id);
        await tester.pumpWidget(_app(_chat(), theme: theme));
        await tester.pump();
        expect(tester.takeException(), isNull);
        // No layer for hamburger, island, «Vistas» and «Ajustes».
        expect(_filters(tester), isEmpty);
        expect(find.byType(BackdropFilter), findsNothing);
        final colors = theme.hermes;
        final chrome = HermesChrome.of(colors);
        expect(chrome.fill.a, 1);
        // v46 A: the buttons are bare icons in the chrome's ink, on the
        // solid band; the island keeps the solid fill.
        for (final key in [_menu, _views, _settings]) {
          _expectBare(tester, key, chrome.ink);
        }
        expect(_islandFill(tester), chrome.opaque);
        expect(_islandFill(tester).a, 1);
        expect(_islandShadows(tester), HermesChrome.floatingShadow);
        expect(_islandShadows(tester), isEmpty);
        // A solid band: the page colour, opaque, down to the header's
        // extent; gone below.
        _expectSolidScrim(tester, colors);
      });
    }

    // r150-contraste (the owner): the system's high contrast no longer changes the
    // look (HermesContrast.isHigh is always false). The no-filter result of the
    // high contrast case below still holds because every surface is solid
    // anyway (solido-1459), not because of high contrast.
    for (final (name, reduceMotion, highContrast, blurAllowed) in const [
      ('reduced motion', true, false, true),
      ('high contrast (ignored: solid anyway)', false, true, true),
      ('a device that does not blur', false, false, false),
    ]) {
      testWidgets('$name: no blur, today\'s header (solid pieces, solid '
          'band)', (tester) async {
        FrostedBackdropPolicy.blurAllowed.value = blurAllowed;
        _size(tester, const Size(390, 844));
        await tester.pumpWidget(
          _app(_chat(), reduceMotion: reduceMotion, highContrast: highContrast),
        );
        await tester.pump();
        expect(_filters(tester), isEmpty);
        final colors = AppTheme.fromId('classic-dark').hermes;
        final chrome = HermesChrome.of(colors);
        for (final key in [_menu, _views, _settings]) {
          _expectBare(tester, key, chrome.ink);
        }
        expect(_islandFill(tester), chrome.opaque);
        final scrim = _scrim(tester);
        expect(scrim.color.a, 1, reason: 'solid down to the extent');
      });
    }

    // Navegador's API: the chat may put the header and its pinned chip in
    // one strip; the header then joins it instead of opening its own.
    // solido-1459: the strip blurs nothing; the pieces stay solid.
    testWidgets('inside a strip of the screen: no blur, the chip and the '
        'header together, solid', (tester) async {
      _size(tester, const Size(390, 844));
      await tester.pumpWidget(
        _app(
          HermesGlassStrip(
            child: Stack(
              children: [
                _chat(),
                const Positioned(
                  top: 140,
                  left: 60,
                  child: HermesGlassPiece(
                    shape: StadiumBorder(),
                    child: SizedBox(
                      key: ValueKey('test-chip'),
                      width: 120,
                      height: 32,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(_filters(tester), isEmpty);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(
        find.ancestor(
          of: find.byKey(_menu),
          matching: find.byType(HermesGlassStrip),
        ),
        findsOneWidget,
        reason: 'the header joined the screen\'s strip',
      );
      final colors = AppTheme.fromId('classic-dark').hermes;
      final chrome = HermesChrome.of(colors);
      _expectBare(tester, _menu, chrome.ink);
      expect(_islandFill(tester), chrome.opaque);
      _expectSolidScrim(tester, colors);
    });

    testWidgets('without glass (the default): no blur, as before', (
      tester,
    ) async {
      _size(tester, const Size(390, 844));
      await tester.pumpWidget(_app(_chat(glass: false)));
      await tester.pump();
      expect(_filters(tester), isEmpty);
      expect(_scrim(tester).color.a, 1);
    });
  });

  // REVIEW-Q9-VISTAS3 P2: on the open Fold the Chats screen shows the
  // list's header (a HermesAppBar strip, 0) beside the chat's. It was one
  // blur for the zone, the chat's. solido-1459: no blur for either; both
  // headers solid, whatever their rank.
  group('the open Fold: the list and the chat side by side', () {
    Widget fold({int priority = FloatingChatHeader.chatGlassPriority}) => Row(
      children: [
        SizedBox(
          width: 360,
          child: Scaffold(
            appBar: HermesAppBar(
              title: const Text('Conversaciones'),
              actions: [
                IconButton(
                  icon: const Icon(HIcons.edit_outlined),
                  tooltip: 'Nuevo',
                  onPressed: () {},
                ),
              ],
            ),
            body: ListView(
              children: [for (var i = 0; i < 40; i++) Text('Fila $i')],
            ),
          ),
        ),
        Expanded(child: _chat(glassPriority: priority)),
      ],
    );

    void expectSolidFold(WidgetTester tester) {
      expect(tester.takeException(), isNull);
      expect(_filters(tester), isEmpty);
      expect(find.byType(BackdropFilter), findsNothing);
      final colors = AppTheme.fromId('classic-dark').hermes;
      final chrome = HermesChrome.of(colors);
      for (final key in [_menu, _views, _settings]) {
        _expectBare(tester, key, chrome.ink);
      }
      expect(_islandFill(tester), chrome.opaque);
      _expectSolidScrim(tester, colors);
      // The list's header: the chat's frame (L2, the owner 04-dic: «marco
      // redondo en TODAS las pantallas»), opaque; no veil, no glass band.
      final frame = find.byKey(const ValueKey('hermes-app-bar-frame'));
      expect(frame, findsOneWidget);
      final painter =
          tester.widget<CustomPaint>(frame).painter! as ChatHeaderBandPainter;
      expect(painter.color.a, 1);
      expect(find.byKey(const ValueKey('hermes-app-bar-veil')), findsNothing);
      expect(find.byKey(const ValueKey('hermes-app-bar-glass')), findsNothing);
      expect(tester.getRect(frame).right, lessThanOrEqualTo(360 + 0.5));
    }

    testWidgets('solido-1459: NO backdrop filter, neither the chat header\'s '
        'nor the list\'s; both solid', (tester) async {
      _size(tester, const Size(884, 1000));
      await tester.pumpWidget(_app(fold()));
      // Who would blur was told after the frame.
      await tester.pump();
      await tester.pump();
      expectSolidFold(tester);
    });

    // The control: the rank used to decide who blurs (gint72, C2). With
    // solido-1459 nobody does: below the list's (0), the chat's header is
    // the same solid header, and the list's takes no blur either.
    testWidgets('solido-1459: ranked below the list, the chat\'s header is '
        'the same solid header: the rank changes nothing', (tester) async {
      _size(tester, const Size(884, 1000));
      await tester.pumpWidget(_app(fold(priority: -1)));
      await tester.pump();
      await tester.pump();
      expectSolidFold(tester);
    });
  });

  group('[Vistas] [Ajustes]', () {
    for (final width in const [320.0, 360.0, 390.0, 773.0, 884.0]) {
      for (final scale in const [1.0, 1.3, 2.0]) {
        // barra-1463 (the owner, v46 A): bare icons, as T3's; the circles do
        // not come back.
        testWidgets('${width.toInt()} dp, text ${scale}x: two whole bare '
            'icons apart, 48 dp targets, the island between and touching '
            'nothing', (tester) async {
          _size(tester, Size(width, 900));
          await tester.pumpWidget(_app(_chat(), textScale: scale));
          await tester.pump();
          expect(tester.takeException(), isNull);
          for (final key in [_menu, _views, _settings]) {
            final target = tester.getRect(find.byKey(key));
            expect(target.width, greaterThanOrEqualTo(48));
            expect(target.height, greaterThanOrEqualTo(48));
            // Whole: the icon inside its target.
            expect(target.contains(_glyph(tester, key).center), isTrue);
          }
          // Negative: no circle under any of them.
          expect(
            find.byKey(const ValueKey('floating-header-button-face')),
            findsNothing,
          );
          final views = tester.getRect(find.byKey(_views));
          final settings = tester.getRect(find.byKey(_settings));
          // Apart: the two targets never overlap; the pair stays on screen.
          expect(settings.left, greaterThanOrEqualTo(views.right));
          expect(settings.right, lessThanOrEqualTo(width));
          final island = tester.getRect(find.byKey(const ValueKey('island')));
          expect(
            island.left,
            greaterThan(tester.getRect(find.byKey(_menu)).right),
          );
          expect(island.right, lessThan(views.left));
        });
      }
    }

    testWidgets('right to left: nothing overlaps', (tester) async {
      _size(tester, const Size(360, 800));
      await tester.pumpWidget(_app(_chat(), textDirection: TextDirection.rtl));
      await tester.pump();
      expect(tester.takeException(), isNull);
      final island = tester.getRect(find.byKey(const ValueKey('island')));
      for (final key in [_menu, _views, _settings]) {
        // v46 A: the whole 48 dp target, not only a circle.
        expect(
          tester.getRect(find.byKey(key)).overlaps(island),
          isFalse,
          reason: '$key',
        );
      }
      // The menu still leads the row, mirrored: on the right in RTL.
      expect(tester.getRect(find.byKey(_menu)).left, greaterThan(island.right));
    });

    testWidgets('«Vistas» is a switch: TalkBack hears its name, its state '
        'and «Elegir panel»; a long press opens more', (tester) async {
      final semantics = tester.ensureSemantics();
      var picks = 0;
      _size(tester, const Size(390, 844));
      await tester.pumpWidget(_app(_chat(onPickPanel: () => picks++)));
      await tester.pump();
      final node = tester.getSemantics(
        find.descendant(
          of: find.byKey(_views),
          matching: find.byType(MergeSemantics),
        ),
      );
      expect(
        node,
        isSemantics(
          label: 'Abrir el panel',
          isButton: true,
          hasToggledState: true,
          isToggled: false,
          hasLongPressAction: true,
          hasTapAction: true,
        ),
      );
      // The chevron says there is more; a plain button has none.
      expect(
        find.descendant(
          of: find.byKey(_views),
          matching: find.byKey(const ValueKey('floating-header-button-more')),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(_settings),
          matching: find.byKey(const ValueKey('floating-header-button-more')),
        ),
        findsNothing,
      );
      await tester.longPress(find.byKey(_views));
      await tester.pump();
      expect(picks, 1);
      semantics.dispose();
    });

    testWidgets('a button that cannot be used looks it: the muted ink', (
      tester,
    ) async {
      _size(tester, const Size(390, 844));
      await tester.pumpWidget(
        _app(
          const Scaffold(
            body: Center(
              child: FloatingHeaderButton(
                key: _views,
                icon: HIcons.view_sidebar_outlined,
                tooltip: 'Vistas',
                onPressed: null,
              ),
            ),
          ),
        ),
      );
      final chrome = HermesChrome.of(AppTheme.fromId('classic-dark').hermes);
      final icon = tester.widget<Icon>(
        find.descendant(
          of: find.byKey(_views),
          matching: find.byIcon(HIcons.view_sidebar_outlined),
        ),
      );
      expect(icon.color, chrome.mutedInk);
    });

    // barra-1463 (the owner, v46 A): bare icons; «on» is said by the filled icon
    // in the accent ink, with no face of its own.
    testWidgets('on: the filled icon in the accent ink, the others in the '
        'chrome\'s (no face, v46 A)', (tester) async {
      _size(tester, const Size(390, 844));
      await tester.pumpWidget(_app(_chat(viewsOn: true)));
      await tester.pump();
      final colors = AppTheme.fromId('classic-dark').hermes;
      final chrome = HermesChrome.of(colors);
      final on = find.descendant(
        of: find.byKey(_views),
        matching: find.byIcon(HIcons.view_sidebar),
      );
      expect(on, findsOneWidget);
      expect(tester.widget<Icon>(on).color, colors.accentText);
      expect(colors.accentText, isNot(chrome.ink));
      // Negative: no face, on or off; the off button keeps the chrome's ink.
      _expectBare(tester, _settings, chrome.ink);
      expect(
        find.byKey(const ValueKey('floating-header-button-face')),
        findsNothing,
      );
    });
  });
}
