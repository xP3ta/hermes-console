// L2 · punto 2 (the owner, 04-dic, T3 en el Fold): el título del chat va pegado a
// la izquierda con el estado debajo: «Reconectando…», «En línea» o «Sin
// conexión». Sustituye el título centrado (tramo 11).
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/floating_chat_header.dart';
import 'package:hermes_android/core/widgets/island.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

const _title = ValueKey('chat-header-title');
const _status = ValueKey('chat-header-status');

Widget _app(ChatHeaderConnection? connection, {double scale = 1}) =>
    MaterialApp(
      locale: const Locale('es'),
      localizationsDelegates: Strings.localizationsDelegates,
      supportedLocales: Strings.supportedLocales,
      theme: AppTheme.fromId('console'),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: Stack(
          children: [
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: FloatingChatHeader(
                title: 'Revisión de la versión 1.5.0 del instalador',
                titleStatus: connection,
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

void _view(WidgetTester tester, double width) {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = Size(width, 800)
    ..padding = const FakeViewPadding(top: 24)
    ..viewPadding = const FakeViewPadding(top: 24);
  addTearDown(tester.view.reset);
}

void main() {
  const words = {
    ChatHeaderConnection.online: 'En línea',
    ChatHeaderConnection.reconnecting: 'Reconectando…',
    ChatHeaderConnection.offline: 'Sin conexión',
  };

  for (final width in const [390.0, 630.0]) {
    for (final entry in words.entries) {
      testWidgets('@${width.toInt()} «${entry.value}» bajo el título, a su '
          'izquierda y dentro de la fila', (tester) async {
        _view(tester, width);
        await tester.pumpWidget(_app(entry.key));
        final title = tester.getRect(find.byKey(_title));
        final status = tester.getRect(find.byKey(_status));
        final row = tester.getRect(
          find.byKey(const ValueKey('floating-header-row')),
        );
        final menu = tester.getRect(
          find.byKey(const ValueKey('floating-header-capsule-start')),
        );
        expect(tester.widget<Text>(find.byKey(_status)).data, entry.value);
        expect(status.top, greaterThanOrEqualTo(title.bottom - 0.5));
        expect(status.left, closeTo(title.left, 0.5));
        expect(
          title.left - menu.right,
          closeTo(FloatingChatHeader.titleGap, 0.5),
        );
        expect(title.top, greaterThanOrEqualTo(row.top));
        expect(status.bottom, lessThanOrEqualTo(row.bottom));
        // Ni el título ni el estado se cortan de alto.
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: find.byKey(_status),
            matching: find.byType(RichText),
          ),
        );
        expect(paragraph.didExceedMaxLines, isFalse);
      });
    }
  }

  testWidgets('sin estado, solo el título (salas, hilos)', (tester) async {
    _view(tester, 390);
    await tester.pumpWidget(_app(null));
    expect(find.byKey(_status), findsNothing);
    expect(find.byKey(_title), findsOneWidget);
  });

  testWidgets('con texto ×1,34 (el tope de la cabecera) no desborda', (
    tester,
  ) async {
    _view(tester, 390);
    await tester.pumpWidget(_app(ChatHeaderConnection.reconnecting, scale: 2));
    expect(tester.takeException(), isNull);
    final status = tester.getRect(find.byKey(_status));
    final row = tester.getRect(
      find.byKey(const ValueKey('floating-header-row')),
    );
    expect(status.bottom, lessThanOrEqualTo(row.bottom));
  });

  testWidgets('el lector oye el título y el estado', (tester) async {
    final semantics = tester.ensureSemantics();
    _view(tester, 390);
    await tester.pumpWidget(_app(ChatHeaderConnection.offline));
    expect(find.bySemanticsLabel(RegExp('Sin conexión')), findsWidgets);
    semantics.dispose();
  });
}
