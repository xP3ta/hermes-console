// L2 · punto 6: chat vacío v60-B (aprobada por el propietario el 04-dic): el logo de
// Console en blanco (la tinta del tema) y «¿En qué trabajamos?» en el
// centro; los chips de carpeta y de perfil (con su sprite) justo encima del
// input. Fuera «Hablar con: Hermes», «Escríbeme para empezar» y el texto
// cortado «Carpeta predeterminada del se…».
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/design/tokens.dart' show HermesSpace;
import 'package:hermes_android/core/screens/onboarding/onboarding_motion.dart'
    show ConsoleMarkPainter;
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/chat_empty_greeting.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import 'support/inter_font.dart';

const double _composerRoom = 120;

Widget _app(String themeId, double width) => MaterialApp(
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: AppTheme.fromId(themeId),
  home: Scaffold(
    body: SizedBox(
      width: width,
      height: 700,
      child: Builder(
        builder: (context) => ChatEmptyGreeting(
          bottomGap: _composerRoom,
          chips: [
            ChatDraftChip(
              key: const ValueKey('folder'),
              leading: const Icon(HIcons.folder_outlined),
              label: Strings.of(context).chatEmptyDefaultFolder,
              semanticsLabel: Strings.of(context).cwf150ServerDefault,
              onTap: () {},
            ),
            ChatDraftChip(
              key: const ValueKey('profile'),
              leading: const SizedBox.square(
                key: ValueKey('sprite'),
                dimension: 20,
              ),
              label: 'Hermes',
              chevron: true,
              onTap: () {},
            ),
          ],
        ),
      ),
    ),
  ),
);

void main() {
  // Whether a label is cut is measured with the font the app ships, not
  // the test's fixed-width one.
  setUpAll(loadInterFont);

  for (final width in const [390.0, 630.0]) {
    for (final themeId in const ['console', 'console-light']) {
      testWidgets('v60-B @${width.toInt()} $themeId', (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = Size(width, 700);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(_app(themeId, width));
        await tester.pumpAndSettle();
        final colors = AppTheme.fromId(themeId).hermes;

        // El logo de Console, en la tinta del tema (blanco en oscuro).
        final logo = find.byKey(const ValueKey('chat-empty-logo'));
        expect(logo, findsOneWidget);
        final painter = tester
            .widgetList<CustomPaint>(
              find.descendant(of: logo, matching: find.byType(CustomPaint)),
            )
            .map((p) => p.painter)
            .whereType<ConsoleMarkPainter>()
            .single;
        expect(painter.color, colors.textPrimary);

        // El saludo, y nada de lo de antes.
        expect(find.text('¿En qué trabajamos?'), findsOneWidget);
        expect(find.textContaining('Hablar con'), findsNothing);
        expect(find.textContaining('Escríbeme'), findsNothing);

        // Los chips, justo encima del input.
        final chips = tester.getRect(
          find.byKey(const ValueKey('chat-empty-chips')),
        );
        expect(chips.bottom, closeTo(700 - _composerRoom, 0.5));
        final greeting = tester.getRect(find.text('¿En qué trabajamos?'));
        expect(greeting.bottom, lessThan(chips.top));
        expect(tester.getRect(logo).bottom, lessThan(greeting.top));

        for (final key in const ['folder', 'profile']) {
          final chip = find.byKey(ValueKey(key));
          // 48 dp de toque; el dibujo, más bajo.
          expect(
            tester.getSize(chip).height,
            greaterThanOrEqualTo(HermesSpace.tap),
          );
          final face = tester.getRect(
            find.descendant(
              of: chip,
              matching: find.byKey(const ValueKey('chat-draft-chip-face')),
            ),
          );
          expect(face.height, lessThan(HermesSpace.tap));
          // Ningún texto cortado.
          for (final paragraph in tester.renderObjectList<RenderParagraph>(
            find.descendant(of: chip, matching: find.byType(RichText)),
          )) {
            expect(paragraph.didExceedMaxLines, isFalse);
          }
        }
        // El chip de perfil lleva su sprite.
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('profile')),
            matching: find.byKey(const ValueKey('sprite')),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      });
    }
  }
}
