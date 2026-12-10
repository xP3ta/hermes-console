import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/chat_markdown_body.dart';
import 'package:hermes_android/core/widgets/chat/embeds/embed_consent_store.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

// PERF-07: a consent change must not rebuild (nor re-scan) the Markdown body
// of every finished block on screen; only the embed cards depend on it.
void main() {
  late EmbedConsentStore consent;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    consent = EmbedConsentStore.forTesting(
      await SharedPreferences.getInstance(),
    );
    EmbedConsentStore.debugUse(consent);
  });

  tearDown(() => EmbedConsentStore.debugUse(null));

  testWidgets('consent change keeps the same MarkdownBody instance', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.fromId('dark'),
        locale: const Locale('en'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        home: const Scaffold(
          body: SingleChildScrollView(
            child: ChatMarkdownBlock(data: 'Hola **mundo**', embeds: true),
          ),
        ),
      ),
    );
    await tester.pump();
    final before = tester.widget<MarkdownBody>(find.byType(MarkdownBody));

    await consent.setAutoShowCards(false);
    await tester.pump();

    final after = tester.widget<MarkdownBody>(find.byType(MarkdownBody));
    expect(identical(before, after), isTrue);
  });
}
