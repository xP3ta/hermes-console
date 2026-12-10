// The band under the floating header. 1.4.0 made it a band of glass like
// the dock; solido-1459 (the owner: solid surfaces like the official app, the
// same on every phone) made it SOLID again, the page colour over the
// measured header with a fading scrim and tail. L2 (the owner, 04-dic: «marco
// redondo en TODAS las pantallas», T3 on the Fold): it is the chat's frame,
// the band of the theme's surface opaque over the header and, below it, the
// content card's rounded top outlined in the separators' neutral tone (the owner,
// 08-dic: never the accent). The title reads
// at AA over that band in every theme. No veil, scrim or tail; the old glass
// band is never built. Measured, not painted.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/tokens.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/theme/glass_look.dart';
import 'package:hermes_android/core/theme/theme_contrast.dart';
import 'package:hermes_android/core/widgets/dock.dart'
    show dockRailFootprint, dockRailMargin;
import 'package:hermes_android/core/widgets/dock_style.dart' show DockBar;
import 'package:hermes_android/core/widgets/floating_chat_header.dart'
    show ChatHeaderBandPainter, FloatingChatHeader;
import 'package:hermes_android/core/widgets/frosted_backdrop.dart';
import 'package:hermes_android/core/widgets/hermes_app_bar.dart';
import 'package:hermes_android/core/widgets/hermes_notice.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

const _band = ValueKey('hermes-app-bar-glass');
const _frame = ValueKey('hermes-app-bar-frame');
const _flat = [
  ValueKey('hermes-app-bar-veil'),
  ValueKey('hermes-app-bar-scrim'),
  ValueKey('hermes-app-bar-veil-tail'),
];
const _title = ValueKey('hermes-app-bar-plain-title');

Widget _app(
  String themeId, {
  bool scrim = true,
  bool highContrast = false,
  Widget? body,
  PreferredSizeWidget? bar,
  EdgeInsets padding = const EdgeInsets.only(top: 24),
}) => MaterialApp(
  theme: AppTheme.fromId(themeId),
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context)
        .copyWith(padding: padding, highContrast: highContrast),
    child: child!,
  ),
  home: Scaffold(
    appBar: bar ?? HermesAppBar(title: const Text('Ajustes'), scrim: scrim),
    body:
        body ??
        ListView(
          clipBehavior: hermesUnderHeader,
          children: [
            for (var i = 0; i < 40; i++)
              SizedBox(
                height: 72,
                child: ColoredBox(
                  key: ValueKey('row-$i'),
                  color: Colors.transparent,
                ),
              ),
          ],
        ),
  ),
);

List<BackdropFilterLayer> _filters(WidgetTester tester) =>
    tester.layers.whereType<BackdropFilterLayer>().toList();

ChatHeaderBandPainter _painter(WidgetTester tester) =>
    tester.widget<CustomPaint>(find.byKey(_frame)).painter!
        as ChatHeaderBandPainter;

/// Where the frame's band is opaque: from the frame's top to its extent.
Rect _bandRect(WidgetTester tester) {
  final box = tester.getRect(find.byKey(_frame));
  return Rect.fromLTWH(box.left, box.top, box.width, _painter(tester).extent);
}

void _expectNoFlatBand(WidgetTester tester) {
  for (final key in _flat) {
    expect(find.byKey(key), findsNothing, reason: '$key');
  }
  expect(find.byKey(_band), findsNothing, reason: 'no glass band');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  void phone(WidgetTester tester, [Size size = const Size(400, 800)]) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  tearDown(() {
    FrostedBackdropPolicy.blurAllowed.value = true;
    FrostedBackdropPolicy.reducedPerformance.value = false;
  });

  group('the chat\'s frame (L2)', () {
    for (final preset in AppTheme.presets) {
      testWidgets('${preset.id}: the band of the theme\'s surface, opaque, '
          'over the whole header; the card\'s edge in the separators\' tone; '
          'the title reads at AA over the band', (tester) async {
        phone(tester);
        // The policy at its most generous (the defaults: blur allowed, the
        // liquid ceiling): still no glass band.
        await tester.pumpWidget(_app(preset.id));
        final colors = AppTheme.fromId(preset.id).hermes;
        final chrome = HermesChrome.of(colors);
        final bar = tester.getRect(find.byType(AppBar));
        final band = _bandRect(tester);
        final title = tester.getRect(find.byKey(_title));

        expect(band, bar, reason: 'the measured header, status included');
        expect(bar.height, kToolbarHeight + 24, reason: 'it counts the status');
        expect(band.contains(title.topLeft), isTrue);
        expect(band.contains(title.bottomRight), isTrue);
        _expectNoFlatBand(tester);
        expect(find.byType(BackdropFilter), findsNothing);
        expect(_filters(tester), isEmpty);

        final painter = _painter(tester);
        final solid = painter.color;
        expect(solid.a, 1.0, reason: 'opaque: nothing shows through');
        expect(solid, FloatingChatHeader.bandColor(colors));
        expect(painter.edge, FloatingChatHeader.edgeColor(colors));
        expect(painter.edge, colors.divider, reason: 'neutral, no accent');

        // Nothing passes through the band: the title and its badge sit on
        // the band's colour itself.
        expect(
          ThemeContrast.ratio(chrome.ink, solid),
          greaterThanOrEqualTo(4.5),
          reason: '${preset.id}: the title over the band',
        );
        final badgeOn = ThemeContrast.composite(
          chrome.ink.withValues(alpha: HermesTitleBadge.tintOpacity),
          solid,
        );
        expect(
          ThemeContrast.ratio(HermesTitleBadge.inkOnBand(colors), badgeOn),
          greaterThanOrEqualTo(4.5),
          reason: '${preset.id}: the badge over the band',
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('no blur at all; the band is as big as the measured header '
        'and no bigger, the page between the pieces included', (tester) async {
      phone(tester);
      await tester.pumpWidget(_app('classic-dark'));
      final bar = tester.getRect(find.byType(AppBar));
      expect(_filters(tester), isEmpty, reason: 'no filter layer');
      expect(
        tester.layers.whereType<ClipPathLayer>().where(
          (layer) => layer.firstChild is BackdropFilterLayer,
        ),
        isEmpty,
      );
      expect(find.byType(BackdropFilter), findsNothing);
      _expectNoFlatBand(tester);
      final band = _bandRect(tester);
      expect(band, bar);
      final title = tester.getRect(find.byKey(_title));
      expect(band.contains(title.center), isTrue);
      expect(band.contains(Offset(200, bar.bottom + 1)), isFalse);
      expect(_painter(tester).color.a, 1.0);
    });

    testWidgets('a row scrolled under the header is behind the opaque band, '
        'which hides it', (tester) async {
      phone(tester);
      await tester.pumpWidget(_app('classic-dark'));
      final bar = tester.getRect(find.byType(AppBar));
      await tester.drag(find.byType(ListView), Offset(0, -(bar.bottom + 40)));
      await tester.pump();
      final title = tester.getRect(find.byKey(_title));
      final under = [
        for (var i = 0; i < 40; i++)
          if (find.byKey(ValueKey('row-$i')).evaluate().isNotEmpty)
            tester.getRect(find.byKey(ValueKey('row-$i'))),
      ].where((row) => row.overlaps(title)).toList();
      expect(under, isNotEmpty, reason: 'a row is behind the title');
      final band = _bandRect(tester);
      for (final row in under) {
        expect(band.intersect(row).height, greaterThan(0));
      }
      expect(_painter(tester).color.a, 1.0, reason: 'opaque over the row');
      _expectNoFlatBand(tester);
      expect(_filters(tester), isEmpty, reason: 'no blur, not even one');
    });

    testWidgets('below the header only the card\'s rounded corners: no fade '
        'into the page', (tester) async {
      phone(tester);
      await tester.pumpWidget(_app('classic-dark'));
      final bar = tester.getRect(find.byType(AppBar));
      final box = tester.getRect(find.byKey(_frame));
      expect(box.top, bar.top);
      expect(box.bottom, bar.bottom + FloatingChatHeader.panelRadius);
      expect(box.left, 0, reason: 'no rail in a phone window');
      final painter = _painter(tester);
      expect(painter.extent, bar.height);
      expect(painter.start, 0);
      expect(painter.inset, 0);
    });
  });

  group('without glass the header is the same frame', () {
    for (final id in const ['classic-dark', 'classic']) {
      // r150-contraste (the owner): the system's high contrast no longer changes the
      // look (HermesContrast.isHigh is always false). The solid band below
      // still holds because every surface is solid anyway (solido-1459), not
      // because of high contrast.
      testWidgets('$id: high contrast changes nothing, the band SOLID, '
          'no blur', (tester) async {
        phone(tester);
        await tester.pumpWidget(_app(id, highContrast: true));
        final colors = AppTheme.fromId(id).hermes;
        final bar = tester.getRect(find.byType(AppBar));
        expect(_bandRect(tester), bar);
        final solid = _painter(tester).color;
        expect(solid.a, 1.0, reason: 'opaque');
        expect(solid, FloatingChatHeader.bandColor(colors));
        _expectNoFlatBand(tester);
        expect(_filters(tester), isEmpty);
      });

      testWidgets('$id: the glass level off is the frame too', (tester) async {
        phone(tester);
        await tester.pumpWidget(
          GlassLookScope(
            prefs: GlassLookPrefs.inMemory(GlassLevel.off),
            child: _app(id),
          ),
        );
        expect(find.byKey(_frame), findsOneWidget);
        _expectNoFlatBand(tester);
        expect(_filters(tester), isEmpty);
      });

      testWidgets('$id: no blur on this device, the same frame', (
        tester,
      ) async {
        phone(tester);
        FrostedBackdropPolicy.blurAllowed.value = false;
        await tester.pumpWidget(_app(id));
        expect(find.byKey(_frame), findsOneWidget);
        _expectNoFlatBand(tester);
        expect(_filters(tester), isEmpty);
      });
    }
  });

  testWidgets('the frame costs no filter and does not take touches', (
    tester,
  ) async {
    phone(tester);
    await tester.pumpWidget(_app('classic-dark'));
    _expectNoFlatBand(tester);
    expect(
      find.ancestor(
        of: find.byKey(_frame),
        matching: find.byType(IgnorePointer),
      ),
      findsWidgets,
    );
    expect(
      find.descendant(
        of: find.byKey(_frame),
        matching: find.byType(BackdropFilter),
      ),
      findsNothing,
    );
    expect(find.byType(BackdropFilter), findsNothing, reason: 'no widget');
    expect(_filters(tester), isEmpty, reason: 'no layer');
  });

  testWidgets('L2: «TODAS las pantallas»: a page that opts out of the scrim '
      'still has the frame', (tester) async {
    phone(tester);
    await tester.pumpWidget(_app('classic-dark', scrim: false));
    expect(find.byKey(_frame), findsOneWidget);
    _expectNoFlatBand(tester);
    expect(_filters(tester), isEmpty);
  });

  group('the side rail', () {
    Widget railPage({required bool rail}) {
      final railTop = kToolbarHeight + 24 + 4;
      final page = Stack(
        children: [
          Positioned(
            key: const ValueKey('rail-first'),
            left: dockRailMargin,
            top: railTop - kToolbarHeight - 24,
            width: DockBar.railWidth,
            height: 48,
            child: const SizedBox(),
          ),
        ],
      );
      return _app(
        'classic-dark',
        // As a dock shell lays its rail beside the body (L2): it marks the
        // Scaffold so its header knows.
        body: rail
            ? Builder(
                builder: (context) => HermesRailBesideMark(
                  footprint: dockRailFootprint(context),
                  child: page,
                ),
              )
            : page,
      );
    }

    testWidgets('below the header the frame leaves the rail column alone and '
        'the first rail control is not covered', (tester) async {
      phone(tester, const Size(900, 800));
      await tester.pumpWidget(railPage(rail: true));
      // The shell tells the header after its frame.
      await tester.pump();
      final rail = tester.getRect(find.byKey(const ValueKey('rail-first')));
      final band = _bandRect(tester);
      // The header itself is edge to edge; below it the card starts at the
      // rail's column, so its corners never paint over the rail.
      expect(band.left, 0, reason: 'the header itself is edge to edge');
      expect(band.right, 900);
      expect(band.overlaps(rail), isFalse, reason: 'the rail is below it');
      expect(
        _painter(tester).start,
        dockRailFootprint(tester.element(find.byType(Scaffold))),
      );
      expect(
        _painter(tester).start,
        greaterThanOrEqualTo(rail.right),
        reason: 'the corners stay right of the rail',
      );
    });

    testWidgets('L2: a wide window with no rail beside the body: the card '
        'starts at the edge, no notch of band', (tester) async {
      phone(tester, const Size(900, 800));
      await tester.pumpWidget(_app('classic-dark'));
      await tester.pump();
      expect(_painter(tester).start, 0);
    });

    testWidgets('L2: the rail gone (a narrower window), the card goes back '
        'to the edge', (tester) async {
      phone(tester, const Size(900, 800));
      await tester.pumpWidget(railPage(rail: true));
      await tester.pump();
      expect(_painter(tester).start, greaterThan(0));
      await tester.pumpWidget(railPage(rail: false));
      await tester.pump();
      expect(_painter(tester).start, 0);
    });
  });

  testWidgets('a notice is above the header and its band', (tester) async {
    phone(tester);
    await tester.pumpWidget(_app('classic-dark'));
    final context = tester.element(find.byType(Scaffold));
    HermesNotice.show(
      context,
      message: 'Guardado',
      kind: HermesNoticeKind.success,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Guardado'), findsOneWidget);
    // It lives in the overlay, not in the page: the page (header and band
    // included) is painted under it.
    expect(
      find.ancestor(of: find.text('Guardado'), matching: find.byType(Scaffold)),
      findsNothing,
    );
    expect(
      find.ancestor(of: find.text('Guardado'), matching: find.byType(Overlay)),
      findsWidgets,
    );
    await tester.pump(const Duration(seconds: 12));
  });
}
