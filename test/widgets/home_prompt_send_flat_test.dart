// v30 (owner, T3): Home's prompt box has the same flat send as every chat
// box — a [ConsoleSendFace.size] face in a 48 dp zone, no gel (no glow,
// shadow, gradient): light with text; with nothing written it stays the
// voice action, dim. L2 (the owner, 04-dic, 28c7b11e): the face is 34 dp, was 28.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/console_composer.dart'
    show ConsoleSendFace;
import 'package:hermes_android/core/widgets/hermes_premium_ui.dart';
import 'package:hermes_android/core/widgets/home_prompt_composer.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

void main() {
  Future<HermesThemeColors> pump(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        theme: AppTheme.fromId('dark'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        home: Scaffold(
          body: HomePromptComposer(
            hintText: 'Pregunta a Hermes…',
            attachmentTooltip: 'Adjuntar archivo',
            dictationTooltip: 'Dictar',
            voiceTooltip: 'Conversación de voz',
            sendTooltip: 'Enviar',
            onAttachmentSelected: (_) {},
            onDictationPressed: () {},
            onVoicePressed: () {},
            onSubmitted: (_) {},
          ),
        ),
      ),
    );
    return Theme.of(tester.element(find.byType(HomePromptComposer))).hermes;
  }

  BoxDecoration face(WidgetTester tester) =>
      tester
              .widget<Container>(
                find.byKey(const ValueKey('composer-send-face')),
              )
              .decoration!
          as BoxDecoration;

  testWidgets('with text: a light circle, flat, in a 48 dp zone', (
    tester,
  ) async {
    final colors = await pump(tester);
    await tester.enterText(find.byType(TextField), 'hola');
    await tester.pumpAndSettle();
    final send = find.byKey(const ValueKey('home-prompt-send'));
    expect(tester.getSize(send), const Size(48, 48));
    expect(
      tester.getSize(find.byKey(const ValueKey('composer-send-face'))),
      const Size.square(ConsoleSendFace.size),
    );
    final d = face(tester);
    expect(d.shape, BoxShape.circle);
    expect(d.boxShadow, isNull);
    expect(d.gradient, isNull);
    expect(d.color, colors.textPrimary);
    expect(
      find.descendant(of: send, matching: find.byType(HermesTactileAction)),
      findsNothing,
    );
    expect(
      find.ancestor(of: send, matching: find.byType(HermesTactileAction)),
      findsNothing,
    );
  });

  testWidgets('empty: the voice action on the same circle, dim', (
    tester,
  ) async {
    final colors = await pump(tester);
    expect(
      tester.getSize(find.byKey(const ValueKey('composer-send-face'))),
      const Size.square(ConsoleSendFace.size),
    );
    expect(face(tester).color, colors.surfaceVariant);
  });
}
