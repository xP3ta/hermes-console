// barra-1463 tramo 11: dónde va el título de la cabecera del chat es UN solo
// parámetro (centrado | tras la cápsula del menú | oculto), con un único
// punto de cambio (FloatingChatHeader.defaultTitlePlacement). L2 (el propietario,
// 04-dic, T3 en el Fold): por defecto, tras la cápsula del menú.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/floating_chat_header.dart';
import 'package:hermes_android/core/widgets/island.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

const _menu = ValueKey('menu');
const _title = ValueKey('chat-header-title');

Widget _app(ChatHeaderTitlePlacement? placement) => MaterialApp(
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: AppTheme.fromId('console'),
  home: Scaffold(
    body: Stack(
      children: [
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: FloatingChatHeader(
            title: 'xPeta',
            titlePlacement: placement,
            faces: const SizedBox.shrink(),
            leading: FloatingHeaderButton(
              key: _menu,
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

void _view(WidgetTester tester, double width) {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = Size(width, 800)
    ..padding = const FakeViewPadding(top: 24)
    ..viewPadding = const FakeViewPadding(top: 24);
  addTearDown(tester.view.reset);
}

Rect _capsule(WidgetTester tester, String end) =>
    tester.getRect(find.byKey(ValueKey('floating-header-capsule-$end')));

void main() {
  test('one point of change, after the menu by default (L2)', () {
    expect(
      FloatingChatHeader.defaultTitlePlacement,
      ChatHeaderTitlePlacement.afterMenu,
    );
  });

  for (final width in const [280.0, 340.0, 390.0]) {
    testWidgets('centred (asked for) at ${width.toInt()} dp', (tester) async {
      _view(tester, width);
      await tester.pumpWidget(_app(ChatHeaderTitlePlacement.centered));
      final title = tester.getRect(find.byKey(_title));
      expect(title.center.dx, closeTo(width / 2, 1));
      // Negative: never on a capsule.
      expect(title.overlaps(_capsule(tester, 'start')), isFalse);
      expect(title.overlaps(_capsule(tester, 'end')), isFalse);
    });

    testWidgets('after the menu capsule (the default) at ${width.toInt()} dp', (
      tester,
    ) async {
      _view(tester, width);
      await tester.pumpWidget(_app(null));
      final title = tester.getRect(find.byKey(_title));
      final start = _capsule(tester, 'start');
      expect(
        title.left - start.right,
        closeTo(FloatingChatHeader.titleGap, 0.5),
      );
      final text = tester.widget<Text>(find.byKey(_title));
      expect(text.textAlign, TextAlign.start);
      // Negative: not centred, and never on the right capsule.
      expect((title.center.dx - width / 2).abs(), greaterThan(1));
      expect(title.overlaps(_capsule(tester, 'end')), isFalse);
    });

    testWidgets('hidden at ${width.toInt()} dp: no title drawn, the header '
        'still says the name to a screen reader', (tester) async {
      final semantics = tester.ensureSemantics();
      _view(tester, width);
      await tester.pumpWidget(_app(ChatHeaderTitlePlacement.hidden));
      // Negative: no title drawn.
      expect(find.byKey(_title), findsNothing);
      expect(find.text('xPeta'), findsNothing);
      expect(find.bySemanticsLabel('xPeta'), findsOneWidget);
      // The capsules stay where they were.
      expect(_capsule(tester, 'start').left, closeTo(10, 0.01));
      expect(_capsule(tester, 'end').right, closeTo(width - 10, 0.01));
      semantics.dispose();
    });
  }
}
