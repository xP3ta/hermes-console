// Q9-CRISTAL (the owner, 29 Oct): the composer's glass at the top of every
// screen, the mechanism (lib/core/design/glass_strip.dart). solido-1459
// (the owner: solid surfaces like the official app, the same on every phone):
// no strip blurs any more, whatever the device, the zone or the policy.
// The pieces wear the chrome's opaque fill, no filter layer is pushed, and
// the strip keeps its geometry, its repaint boundary (the list behind never
// repaints it) and the state of what sits on a piece. The fade stays soft,
// never a solid band, with the header's 32 dp tail; the pieces' ink reads
// at AA over any page, in every theme.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/glass_strip.dart';
import 'package:hermes_android/core/design/tokens.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/theme/theme_contrast.dart';
import 'package:hermes_android/core/widgets/frosted_backdrop.dart';

/// A floating piece as a header builds one: its outline joins the strip,
/// its fill is the strip's glass, or the chrome of before.
class _Piece extends StatelessWidget {
  const _Piece({required this.width, this.child, super.key});

  final double width;
  final Widget? child;

  static const double height = 44;

  @override
  Widget build(BuildContext context) {
    final chrome = HermesChrome.ofContext(context);
    final glass = HermesGlassStrip.of(context);
    return HermesGlassPiece(
      shape: const StadiumBorder(),
      child: Material(
        color: glass?.veil ?? chrome.fill,
        shape: StadiumBorder(side: BorderSide(color: chrome.line)),
        child: SizedBox(width: width, height: height, child: child),
      ),
    );
  }
}

const _left = ValueKey('left');
const _middle = ValueKey('middle');
const _right = ValueKey('right');

/// A list under a strip of three pieces, like a header: a round button, a
/// title pill and an actions pill. The strip sits at the screen's top left,
/// so its space is the screen's.
Widget _scene({
  bool enabled = true,
  MediaQueryData Function(MediaQueryData)? media,
  ScrollController? scroll,
  String themeId = 'classic-dark',
}) => MaterialApp(
  theme: AppTheme.fromId(themeId),
  builder: media == null
      ? null
      : (context, child) =>
            MediaQuery(data: media(MediaQuery.of(context)), child: child!),
  home: Scaffold(
    body: Stack(
      children: [
        ListView(
          controller: scroll,
          children: [
            for (var i = 0; i < 60; i++)
              ListTile(title: Text('Fila $i que pasa por detrás')),
          ],
        ),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: 80,
          child: HermesGlassStrip(
            enabled: enabled,
            child: const Stack(
              children: [
                Positioned(
                  left: 8,
                  top: 24,
                  child: _Piece(key: _left, width: 44),
                ),
                Positioned(
                  left: 320,
                  top: 24,
                  child: _Piece(key: _middle, width: 160),
                ),
                Positioned(
                  right: 8,
                  top: 24,
                  child: _Piece(key: _right, width: 96),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  ),
);

List<BackdropFilterLayer> _filters(WidgetTester tester) =>
    tester.layers.whereType<BackdropFilterLayer>().toList();

/// The clips the strip's one blur was pushed under (solido-1459: none).
Iterable<ClipPathLayer> _blurClips(WidgetTester tester) => tester.layers
    .whereType<ClipPathLayer>()
    .where((layer) => layer.firstChild is BackdropFilterLayer);

Color _fill(WidgetTester tester, Key key) {
  final material = find.descendant(
    of: find.byKey(key),
    matching: find.byType(Material),
  );
  return tester.widget<Material>(material).color!;
}

/// solido-1459: the strip pushes no filter and no blur clip, and every
/// piece on screen wears the chrome's opaque fill, with no glass handed
/// down, inside its strip.
void _expectSolid(WidgetTester tester, {String themeId = 'classic-dark'}) {
  final chrome = HermesChrome.of(AppTheme.fromId(themeId).hermes);
  expect(_filters(tester), isEmpty);
  expect(_blurClips(tester), isEmpty);
  expect(chrome.fill, chrome.opaque);
  final pieces = find.byType(_Piece);
  expect(pieces, findsWidgets);
  for (var i = 0; i < pieces.evaluate().length; i++) {
    final piece = pieces.at(i);
    final fill = tester
        .widget<Material>(
          find.descendant(of: piece, matching: find.byType(Material)).first,
        )
        .color!;
    expect(fill, chrome.fill, reason: 'piece $i');
    expect(fill.a, 1, reason: 'piece $i');
    final context = tester.element(piece);
    expect(HermesGlassStrip.of(context), isNull, reason: 'piece $i');
    expect(HermesGlassStrip.contains(context), isTrue, reason: 'piece $i');
  }
}

void main() {
  tearDown(() {
    FrostedBackdropPolicy.blurAllowed.value = true;
    FrostedBackdropPolicy.reducedPerformance.value = false;
  });

  // solido-1459: what was ONE blur per strip is now none. The pieces are
  // solid wherever they sit, move or grow, and the strip pushes no filter.
  group('solid strip (solido-1459)', () {
    testWidgets('three pieces push no backdrop filter: each wears the '
        'chrome\'s opaque fill, where the header puts it', (tester) async {
      await tester.pumpWidget(_scene());
      _expectSolid(tester);
      final veil = FrostedBackdrop.glassVeil(
        AppTheme.fromId('classic-dark').hermes,
      );
      for (final key in const [_left, _middle, _right]) {
        expect(_fill(tester, key), isNot(veil), reason: '$key');
      }
      // The geometry of before: a 44 dp button, the title and actions pills.
      expect(
        tester.getRect(find.byKey(_left)),
        const Rect.fromLTWH(8, 24, 44, _Piece.height),
      );
      expect(
        tester.getRect(find.byKey(_middle)),
        const Rect.fromLTWH(320, 24, 160, _Piece.height),
      );
      // 8 dp from the right of the 800 dp test window: 800 - 8 - 96.
      expect(
        tester.getRect(find.byKey(_right)),
        const Rect.fromLTWH(696, 24, 96, _Piece.height),
      );
      expect(HermesGlassStrip.sigma, FrostedBackdrop.glassSigma);
    });

    testWidgets('a piece that grows stays solid', (tester) async {
      final width = ValueNotifier<double>(80);
      addTearDown(width.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.fromId('classic-dark'),
          home: Align(
            alignment: Alignment.topLeft,
            child: HermesGlassStrip(
              child: SizedBox(
                width: 400,
                height: 60,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: ValueListenableBuilder<double>(
                    valueListenable: width,
                    builder: (context, value, _) => _Piece(width: value),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.getSize(find.byType(_Piece)), const Size(80, 44));
      _expectSolid(tester);
      width.value = 220;
      await tester.pump();
      expect(tester.getSize(find.byType(_Piece)), const Size(220, 44));
      _expectSolid(tester);
    });

    testWidgets('a piece moved behind a repaint boundary of its own stays '
        'solid where it goes', (tester) async {
      final left = ValueNotifier<double>(10);
      addTearDown(left.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.fromId('classic-dark'),
          home: Align(
            alignment: Alignment.topLeft,
            child: HermesGlassStrip(
              child: SizedBox(
                width: 400,
                height: 60,
                child: RepaintBoundary(
                  child: ValueListenableBuilder<double>(
                    valueListenable: left,
                    builder: (context, value, _) => Padding(
                      padding: EdgeInsets.only(left: value),
                      child: const Align(
                        alignment: Alignment.topLeft,
                        child: _Piece(width: 60),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.getTopLeft(find.byType(_Piece)).dx, closeTo(10, 0.5));
      _expectSolid(tester);
      left.value = 150;
      await tester.pump();
      await tester.pump();
      expect(tester.getTopLeft(find.byType(_Piece)).dx, closeTo(150, 0.5));
      _expectSolid(tester);
    });

    testWidgets('scrolling the list behind never repaints the strip', (
      tester,
    ) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(_scene(scroll: scroll));
      RenderObject? strip = tester.renderObject(find.byKey(_middle));
      while (strip != null && !strip.isRepaintBoundary) {
        strip = strip.parent;
      }
      expect(strip, isNotNull);
      List<Layer> pictures() {
        final found = <Layer>[];
        void walk(Layer? layer) {
          for (; layer != null; layer = layer.nextSibling) {
            if (layer is PictureLayer) found.add(layer);
            if (layer is ContainerLayer) walk(layer.firstChild);
          }
        }

        walk(strip!.debugLayer!.firstChild);
        return found;
      }

      final before = pictures();
      expect(before, isNotEmpty);
      for (var i = 0; i < 10; i++) {
        scroll.jumpTo(scroll.offset + 30);
        await tester.pump();
      }
      final after = pictures();
      expect(after.length, before.length);
      for (var i = 0; i < after.length; i++) {
        expect(identical(after[i], before[i]), isTrue, reason: 'picture $i');
      }
      _expectSolid(tester);
    });

    testWidgets('pieces come and go, and none ever brings a filter', (
      tester,
    ) async {
      final shown = ValueNotifier<bool>(true);
      addTearDown(shown.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.fromId('classic-dark'),
          home: Align(
            alignment: Alignment.topLeft,
            child: HermesGlassStrip(
              child: SizedBox(
                width: 400,
                height: 60,
                child: ValueListenableBuilder<bool>(
                  valueListenable: shown,
                  builder: (context, value, _) => Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const _Piece(width: 44),
                      if (value) const _Piece(width: 120),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.byType(_Piece), findsNWidgets(2));
      _expectSolid(tester);
      shown.value = false;
      await tester.pump();
      expect(find.byType(_Piece), findsOneWidget);
      _expectSolid(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.fromId('classic-dark'),
          home: const HermesGlassStrip(child: SizedBox.expand()),
        ),
      );
      expect(_filters(tester), isEmpty);
      expect(_blurClips(tester), isEmpty);
    });

    testWidgets('a piece outside any strip is nothing of the kind', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.fromId('classic-dark'),
          home: const Center(child: _Piece(key: _middle, width: 120)),
        ),
      );
      expect(_filters(tester), isEmpty);
      final chrome = HermesChrome.of(AppTheme.fromId('classic-dark').hermes);
      expect(_fill(tester, _middle), chrome.fill);
    });
  });

  // the owner's rule 2 was ONE blur per zone. solido-1459: no strip of the
  // zone blurs, whoever owns it. Two headers on screen (the list's beside
  // the chat's on the open Fold), or a route over another: every piece wears
  // the chrome's opaque fill, so a route transition never flips a header
  // between two looks. Who owns the zone is told after the frame: hence the
  // second pump.
  group('FrostedZone.top', () {
    Widget two({int left = 0, int right = 1, bool rightOn = true}) =>
        MaterialApp(
          theme: AppTheme.fromId('classic-dark'),
          home: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              HermesGlassStrip(
                priority: left,
                child: const _Piece(key: _left, width: 120),
              ),
              HermesGlassStrip(
                priority: right,
                enabled: rightOn,
                child: const _Piece(key: _right, width: 120),
              ),
            ],
          ),
        );

    testWidgets('two strips on screen: no blur, both solid, whatever their '
        'priority', (tester) async {
      await tester.pumpWidget(two());
      await tester.pump();
      _expectSolid(tester);
      expect(find.byType(_Piece), findsNWidgets(2));
      // The same opaque fill on both: no veil kept by the one that lost.
      expect(_fill(tester, _left), _fill(tester, _right));
      expect(tester.getSize(find.byKey(_right)), const Size(120, 44));
    });

    testWidgets('a strip that is off and one that is on are both solid', (
      tester,
    ) async {
      await tester.pumpWidget(two(right: 5, rightOn: false));
      await tester.pump();
      _expectSolid(tester);
      expect(_fill(tester, _left), _fill(tester, _right));
    });

    testWidgets('a strip on a covered route and the one on screen are both '
        'solid', (tester) async {
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          theme: AppTheme.fromId('classic-dark'),
          home: const Align(
            alignment: Alignment.topLeft,
            child: HermesGlassStrip(
              priority: 3,
              child: _Piece(key: _left, width: 120),
            ),
          ),
        ),
      );
      unawaited(
        navigator.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => const Align(
              alignment: Alignment.topLeft,
              child: HermesGlassStrip(child: _Piece(key: _right, width: 200)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.pump();
      _expectSolid(tester);
      expect(find.byKey(_right), findsOneWidget);
      expect(tester.getSize(find.byKey(_right)), const Size(200, 44));
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      await tester.pump();
      _expectSolid(tester);
      expect(find.byKey(_left), findsOneWidget);
    });
  });

  group('the composer\'s glass', () {
    for (final id in const ['classic-dark', 'classic']) {
      testWidgets('$id: the pieces wear the chrome\'s opaque fill, not the '
          'composer\'s veil (solido-1459)', (tester) async {
        await tester.pumpWidget(_scene(themeId: id));
        _expectSolid(tester, themeId: id);
        final chrome = HermesChrome.of(AppTheme.fromId(id).hermes);
        final veil = FrostedBackdrop.glassVeil(AppTheme.fromId(id).hermes);
        for (final key in const [_left, _middle, _right]) {
          expect(_fill(tester, key), chrome.opaque, reason: '$key');
          expect(_fill(tester, key), isNot(veil), reason: '$key');
        }
      });
    }

    test('the fade is soft: never solid, denser at the top, gone below '
        'the header', () {
      const page = Color(0xFF202020);
      final gradient = HermesGlassStrip.fade(
        page: page,
        statusInset: 24,
        extent: 80,
      );
      final alphas = [for (final color in gradient.colors) color.a];
      expect(alphas.every((a) => a < 1), isTrue, reason: 'no solid band');
      for (var i = 1; i < alphas.length; i++) {
        expect(alphas[i], lessThanOrEqualTo(alphas[i - 1]));
      }
      expect(alphas.last, 0);
      expect(gradient.colors.first.withValues(alpha: 1), page);
      // solido-1459: the tail is the header's 32 dp fade, so the gradient
      // runs over 80 + 32 dp.
      expect(HermesGlassStrip.fadeTail, HermesChrome.headerFade);
      expect(HermesChrome.headerFade, 32);
      expect(gradient.stops, [0, 24 / 112, 80 / 112, 1]);
      // Lighter than the header band of before (0,62 at its pieces).
      expect(HermesGlassStrip.fadeEdge, lessThan(0.62));
      // fadeAt is the gradient, read at a height.
      double at(double y) =>
          HermesGlassStrip.fadeAt(y, statusInset: 24, extent: 80);
      expect(at(0), HermesGlassStrip.fadeTop);
      expect(at(24), closeTo(HermesGlassStrip.fadeStatus, 1e-9));
      expect(at(80), closeTo(HermesGlassStrip.fadeEdge, 1e-9));
      expect(at(90), closeTo(HermesGlassStrip.fadeEdge * 22 / 32, 1e-9));
      expect(at(96), closeTo(HermesGlassStrip.fadeEdge / 2, 1e-9));
      expect(at(100), closeTo(HermesGlassStrip.fadeEdge * 12 / 32, 1e-9));
      expect(at(112), 0);
      expect(at(120), 0);
    });

    // AA of what the pieces say: the ink over the veil, over the fade, over
    // the worst page (white behind a dark theme, black behind a light one),
    // at the foot of a header's pieces, where the fade is lightest: a
    // 56 dp toolbar under a 24 dp status bar, its 44 dp pieces centred.
    test('every theme: the pieces\' ink reads at AA over any page', () {
      const status = 24.0;
      const extent = status + kToolbarHeight;
      const foot = status + (kToolbarHeight + _Piece.height) / 2;
      final fade = HermesGlassStrip.fadeAt(
        foot,
        statusInset: status,
        extent: extent,
      );
      for (final preset in AppTheme.presets) {
        final colors = AppTheme.fromId(preset.id).hermes;
        final chrome = HermesChrome.of(colors);
        final worst = chrome.dark
            ? const Color(0xFFFFFFFF)
            : const Color(0xFF000000);
        final behind = ThemeContrast.composite(
          colors.background.withValues(alpha: fade),
          worst,
        );
        final under = ThemeContrast.composite(
          FrostedBackdrop.glassVeil(colors),
          behind,
        );
        expect(
          ThemeContrast.ratio(chrome.ink, under),
          greaterThanOrEqualTo(4.5),
          reason: preset.id,
        );
      }
    });
  });

  group('without blur: the chrome of before', () {
    void expectBefore(WidgetTester tester) {
      final chrome = HermesChrome.of(AppTheme.fromId('classic-dark').hermes);
      expect(_filters(tester), isEmpty);
      for (final key in const [_left, _middle, _right]) {
        expect(_fill(tester, key), chrome.fill, reason: '$key');
      }
      final context = tester.element(find.byKey(_middle));
      expect(HermesGlassStrip.of(context), isNull);
      expect(HermesGlassStrip.contains(context), isTrue);
    }

    testWidgets('a strip that is off', (tester) async {
      await tester.pumpWidget(_scene(enabled: false));
      expectBefore(tester);
    });

    testWidgets('the device says no (mid or low range, the system\'s '
        'switch)', (tester) async {
      FrostedBackdropPolicy.blurAllowed.value = false;
      await tester.pumpWidget(_scene());
      expectBefore(tester);
    });

    testWidgets('battery saver or low RAM', (tester) async {
      FrostedBackdropPolicy.reducedPerformance.value = true;
      await tester.pumpWidget(_scene());
      expectBefore(tester);
    });

    testWidgets('reduced motion', (tester) async {
      await tester.pumpWidget(
        _scene(media: (data) => data.copyWith(disableAnimations: true)),
      );
      expectBefore(tester);
    });

    // r150-contraste (the owner): the system's high contrast no longer changes the
    // look (HermesContrast.isHigh is always false). The chrome of before below
    // still holds because every surface is solid anyway (solido-1459), not
    // because of high contrast.
    testWidgets('high contrast (ignored: solid anyway)', (tester) async {
      await tester.pumpWidget(
        _scene(media: (data) => data.copyWith(highContrast: true)),
      );
      expectBefore(tester);
    });

    testWidgets('the policy flips live: still solid, same geometry, and '
        'what sits on a piece keeps its state (solido-1459)', (tester) async {
      final text = TextEditingController(text: 'a medio escribir');
      addTearDown(text.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.fromId('classic-dark'),
          home: Align(
            alignment: Alignment.topCenter,
            child: HermesGlassStrip(
              child: _Piece(
                key: _middle,
                width: 240,
                child: TextField(
                  key: const ValueKey('field'),
                  controller: text,
                  decoration: const InputDecoration.collapsed(hintText: ''),
                ),
              ),
            ),
          ),
        ),
      );
      final field = tester.state(find.byKey(const ValueKey('field')));
      final rect = tester.getRect(find.byKey(_middle));
      _expectSolid(tester);
      FrostedBackdropPolicy.blurAllowed.value = false;
      await tester.pump();
      _expectSolid(tester);
      expect(tester.state(find.byKey(const ValueKey('field'))), same(field));
      expect(tester.getRect(find.byKey(_middle)), rect);
      FrostedBackdropPolicy.blurAllowed.value = true;
      await tester.pump();
      // Blur allowed again: still no filter (solido-1459).
      _expectSolid(tester);
      expect(tester.state(find.byKey(const ValueKey('field'))), same(field));
      expect(text.text, 'a medio escribir');
      expect(tester.getRect(find.byKey(_middle)), rect);
    });
  });
}
