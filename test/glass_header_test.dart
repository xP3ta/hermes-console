// Q9-CRISTAL (the owner, 29 Oct) made every HermesAppBar a glass strip
// (lib/core/design/glass_strip.dart): one blur for its round button, title
// pill and actions pill. solido-1459 (the owner: solid surfaces like the official
// app, the same on every phone) takes the glass away: the strip still holds
// the pieces, but nothing blurs, the pieces wear the chrome's solid fill
// with their hairline and no shadow (HermesChrome.floatingShadow), and the
// header is the page colour, opaque, with its 32 dp fade below; the same
// whatever the device policy says, in the same place.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/glass_strip.dart';
import 'package:hermes_android/core/design/tokens.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/theme/theme_contrast.dart';
import 'package:hermes_android/core/widgets/frosted_backdrop.dart';
import 'package:hermes_android/core/widgets/floating_chat_header.dart'
    show ChatHeaderBandPainter, FloatingChatHeader;
import 'package:hermes_android/core/widgets/hermes_app_bar.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/core/design/hicons.dart';

const _titleKey = ValueKey('hermes-app-bar-title');
const _actionsKey = ValueKey('hermes-app-bar-actions');
const _leadingKey = ValueKey('hermes-app-bar-leading');
const _scrimKey = ValueKey('hermes-app-bar-scrim');
const _bandKey = ValueKey('hermes-app-bar-glass');
const _veilKey = ValueKey('hermes-app-bar-veil');
const _tailKey = ValueKey('hermes-app-bar-veil-tail');
// L2 (the owner, 04-dic): what replaces the veil, its scrim and its tail.
const _frameKey = ValueKey('hermes-app-bar-frame');
const _row = 'Fila 0 con un texto que pasa por detrás';

Widget _app({
  String themeId = 'classic-dark',
  bool scrim = true,
  bool glass = true,
}) => MaterialApp(
  theme: AppTheme.fromId(themeId),
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  home: Scaffold(
    drawer: const Drawer(),
    appBar: HermesAppBar(
      titleInPill: true,
      title: const Text('Conversaciones'),
      scrim: scrim,
      glass: glass,
      actions: [
        IconButton(
          icon: const Icon(HIcons.edit_square),
          tooltip: 'Nueva',
          onPressed: () {},
        ),
        IconButton(
          icon: const Icon(HIcons.more_vert),
          tooltip: 'Más',
          onPressed: () {},
        ),
      ],
    ),
    body: ListView(
      clipBehavior: hermesUnderHeader,
      children: [
        for (var i = 0; i < 40; i++)
          ListTile(
            title: Text(
              i == 0 ? _row : 'Fila $i con un texto que pasa por detrás',
            ),
          ),
      ],
    ),
  ),
);

List<BackdropFilterLayer> _filters(WidgetTester tester) =>
    tester.layers.whereType<BackdropFilterLayer>().toList();

Material _surface(WidgetTester tester, Key key) {
  final material = find.descendant(
    of: find.byKey(key),
    matching: find.byType(Material),
  );
  return tester.widget<Material>(material.first);
}

List<BoxShadow>? _shadows(WidgetTester tester, Key key) {
  final box = find.descendant(
    of: find.byKey(key),
    matching: find.byType(DecoratedBox),
  );
  final decoration = tester.widget<DecoratedBox>(box.first).decoration;
  return (decoration as ShapeDecoration).shadows;
}

Color? _leadingFill(WidgetTester tester) {
  final theme = tester.widget<IconButtonTheme>(find.byKey(_leadingKey));
  return theme.data.style?.backgroundColor?.resolve({});
}

ChatHeaderBandPainter _frame(WidgetTester tester) =>
    tester.widget<CustomPaint>(find.byKey(_frameKey)).painter!
        as ChatHeaderBandPainter;

void main() {
  tearDown(() {
    FrostedBackdropPolicy.blurAllowed.value = true;
    FrostedBackdropPolicy.reducedPerformance.value = false;
  });

  testWidgets('solido-1459: the header has no blur: no filter layer, no '
      'BackdropFilter, its three pieces and the page between them under the '
      'solid veil of the measured header', (tester) async {
    await tester.pumpWidget(_app());
    expect(_filters(tester), isEmpty);
    expect(
      tester.layers.whereType<ClipPathLayer>().where(
        (layer) => layer.firstChild is BackdropFilterLayer,
      ),
      isEmpty,
    );
    expect(find.byType(BackdropFilter), findsNothing);
    expect(find.byKey(_bandKey), findsNothing, reason: 'no glass band');
    // L2: the chat's frame; its band is opaque down to the bar's foot.
    final bar = tester.getRect(find.byType(AppBar));
    final frame = _frame(tester);
    final veil = Rect.fromLTWH(
      tester.getRect(find.byKey(_frameKey)).left,
      bar.top,
      bar.width,
      frame.extent,
    );
    final title = tester.getRect(find.byKey(_titleKey));
    final actions = tester.getRect(find.byKey(_actionsKey));
    final leading = tester.getRect(find.byKey(_leadingKey));
    expect(veil.contains(title.center), isTrue);
    expect(veil.contains(actions.center), isTrue);
    expect(veil.contains(leading.center), isTrue);
    // The page between the pieces is under the veil too: it is a band.
    final gap = Offset((title.right + actions.left) / 2, title.center.dy);
    expect(gap.dx, greaterThan(title.right));
    expect(veil.contains(gap), isTrue);
    expect(veil, bar, reason: 'the measured header and not a pixel more');
    expect(veil.contains(Offset(title.center.dx, bar.bottom + 2)), isFalse);
    final color = frame.color;
    expect(color.a, 1, reason: 'opaque');
    expect(
      color,
      FloatingChatHeader.bandColor(AppTheme.fromId('classic-dark').hermes),
    );
  });

  for (final id in const ['classic-dark', 'classic']) {
    testWidgets('$id: solido-1459: the pieces wear the chrome\'s solid fill, '
        'their hairline, no shadow', (tester) async {
      await tester.pumpWidget(_app(themeId: id));
      final colors = AppTheme.fromId(id).hermes;
      final chrome = HermesChrome.of(colors);
      expect(chrome.fill, chrome.opaque);
      expect(chrome.fill.a, 1);
      expect(_surface(tester, _titleKey).color, chrome.fill);
      expect(_surface(tester, _actionsKey).color, chrome.fill);
      expect(_leadingFill(tester), chrome.fill);
      expect(_shadows(tester, _titleKey), isEmpty);
      expect(_shadows(tester, _actionsKey), isEmpty);
      final shape = _surface(tester, _titleKey).shape! as OutlinedBorder;
      expect(shape.side.color, chrome.line);
    });
  }

  testWidgets('L2: the band is solid, the theme\'s surface over the page; '
      'below it, the card\'s rounded top in the separators\' tone; no veil, '
      'scrim or tail', (tester) async {
    await tester.pumpWidget(_app());
    final bar = tester.getRect(find.byType(AppBar));
    expect(find.byKey(_bandKey), findsNothing, reason: 'no glass band');
    for (final flat in const [_veilKey, _scrimKey, _tailKey]) {
      expect(find.byKey(flat), findsNothing);
    }
    final colors = AppTheme.fromId('classic-dark').hermes;
    final frame = _frame(tester);
    expect(frame.color.a, 1, reason: 'solid');
    expect(frame.color, FloatingChatHeader.bandColor(colors));
    expect(frame.extent, bar.height);
    expect(frame.edge, FloatingChatHeader.edgeColor(colors));
    expect(
      tester.getRect(find.byKey(_frameKey)).bottom,
      bar.bottom + FloatingChatHeader.panelRadius,
    );
  });

  group('the header of before', () {
    void expectBefore(WidgetTester tester) {
      final chrome = HermesChrome.of(AppTheme.fromId('classic-dark').hermes);
      expect(_filters(tester), isEmpty);
      expect(_surface(tester, _titleKey).color, chrome.fill);
      expect(_surface(tester, _actionsKey).color, chrome.fill);
      expect(_leadingFill(tester), chrome.fill);
      expect(chrome.fill.a, 1, reason: 'solido-1459: the solid fill');
      // solido-1459: the floating pieces have no shadow.
      expect(_shadows(tester, _titleKey), HermesChrome.floatingShadow);
      expect(_shadows(tester, _titleKey), isEmpty);
      // L2: with or without `scrim`, the chat's frame.
      expect(_frame(tester).color.a, 1);
    }

    // solido-1459: the header of before is now the header everywhere; with
    // the policy forbidding blur it is the same.
    testWidgets('without blur (the device policy)', (tester) async {
      FrostedBackdropPolicy.blurAllowed.value = false;
      await tester.pumpWidget(_app());
      expectBefore(tester);
    });

    testWidgets('a page where nothing passes under the header '
        '(glass: false)', (tester) async {
      await tester.pumpWidget(_app(glass: false));
      expectBefore(tester);
    });

    testWidgets('a header with no scrim', (tester) async {
      await tester.pumpWidget(_app(scrim: false));
      expectBefore(tester);
      expect(find.byKey(_scrimKey), findsNothing);
    });
  });

  testWidgets('the geometry is the one of before: same header, same list, '
      'same pieces', (tester) async {
    await tester.pumpWidget(_app());
    final bar = tester.getRect(find.byType(AppBar));
    final row = tester.getRect(find.text(_row));
    final title = tester.getRect(find.byKey(_titleKey));
    FrostedBackdropPolicy.blurAllowed.value = false;
    await tester.pump();
    expect(tester.getRect(find.byType(AppBar)), bar);
    expect(tester.getRect(find.text(_row)), row);
    expect(tester.getRect(find.byKey(_titleKey)), title);
    expect(title.height, HermesAppBar.pieceSize);
  });

  // REVIEW-Q9-CRISTAL C2: two pages with a HermesAppBar (the same
  // priority), one pushed over the other. While the route animates both
  // are on screen. solido-1459: neither has glass to lose: both keep the
  // chrome's solid fill and no shadow on every frame, and nothing blurs.
  testWidgets('solido-1459: a push between two headers: both stay solid, '
      'with no blur, on every frame', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    Widget page(String name) => Scaffold(
      appBar: HermesAppBar(titleInPill: true, title: Text(name)),
      body: ListView(
        clipBehavior: hermesUnderHeader,
        children: [
          for (var i = 0; i < 30; i++) ListTile(title: Text('$name, fila $i')),
        ],
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        theme: AppTheme.fromId('classic-dark'),
        home: page('Primera'),
      ),
    );
    await tester.pump();
    final solid = HermesChrome.of(
      AppTheme.fromId('classic-dark').hermes,
    ).opaque;
    void expectSolid(String name) {
      final piece = find.ancestor(
        of: find.text(name),
        matching: find.byKey(_titleKey),
      );
      final material = find.descendant(
        of: piece,
        matching: find.byType(Material),
      );
      final color = tester.widget<Material>(material.first).color;
      expect(color, solid, reason: name);
      expect(color!.a, 1, reason: name);
      final box = find.descendant(
        of: piece,
        matching: find.byType(DecoratedBox),
      );
      final decoration = tester.widget<DecoratedBox>(box.first).decoration;
      expect((decoration as ShapeDecoration).shadows, isEmpty, reason: name);
    }

    expectSolid('Primera');
    expect(_filters(tester), isEmpty);
    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => page('Segunda')),
      ),
    );
    await tester.pump();
    for (var frame = 0; frame < 4; frame++) {
      await tester.pump(const Duration(milliseconds: 60));
      expectSolid('Primera');
      expectSolid('Segunda');
      expect(_filters(tester), isEmpty, reason: 'no blur at the top');
    }
    await tester.pumpAndSettle();
    expectSolid('Segunda');
    expect(_filters(tester), isEmpty);
  });

  // REVIEW-Q9-CRISTAL C1: what the pieces say reads at AA on every surface
  // they can sit on, in every theme: the chrome of before, and the glass
  // over the worst page (white behind a dark theme, black behind a light
  // one) and over its own. The title's badge, over its tint, included.
  test('every theme: the pieces\' ink and the title badge read at AA on '
      'glass and on the chrome of before', () {
    for (final preset in AppTheme.presets) {
      final colors = AppTheme.fromId(preset.id).hermes;
      final chrome = HermesChrome.of(colors);
      final badge = HermesTitleBadge.inkOnBand(colors);
      final tint = chrome.ink.withValues(alpha: HermesTitleBadge.tintOpacity);
      for (final (name, under) in [
        ('chrome', chrome.opaque),
        ('glass, worst page', HermesGlassStrip.worstUnder(colors)),
        ('glass, own page', HermesGlassStrip.ownUnder(colors)),
        (
          'the header band, worst page',
          HermesAppBar.bandUnder(colors, HermesAppBar.bandAlpha(colors)),
        ),
      ]) {
        expect(
          ThemeContrast.ratio(chrome.ink, under),
          greaterThanOrEqualTo(4.5),
          reason: '${preset.id}, ink, $name',
        );
        expect(
          ThemeContrast.ratio(badge, ThemeContrast.composite(tint, under)),
          greaterThanOrEqualTo(4.5),
          reason: '${preset.id}, badge, $name',
        );
      }
    }
  });

  testWidgets('the title badge wears that ink', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.fromId('classic-dark'),
        locale: const Locale('es'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        home: const Scaffold(
          appBar: HermesAppBar(
            titleInPill: true,
            title: Text('Conversaciones'),
            titleBadge: HermesTitleBadge('ana'),
          ),
        ),
      ),
    );
    final text = tester.widget<Text>(find.text('ana'));
    expect(
      text.style?.color,
      HermesTitleBadge.inkOnBand(AppTheme.fromId('classic-dark').hermes),
    );
  });
}
