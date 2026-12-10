// «Abrir los enlaces fuera»: one switch for the device. On (the default) a
// web link the person taps goes to the phone's browser, where his sessions
// are; off, it opens in Console's own browser, with the chat around it. The
// switch lives in Settings → Chat and the choice is kept on the device.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/settings_screen.dart';
import 'package:hermes_android/core/services/link_opening_prefs.dart';
import 'package:hermes_android/core/settings/settings_sections.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/nav_harness.dart';

Future<void> _pumpChatSection(WidgetTester tester) async {
  navView(tester, size: const Size(390, 4000));
  final manager = await navManager();
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('es'),
      localizationsDelegates: Strings.localizationsDelegates,
      supportedLocales: Strings.supportedLocales,
      theme: AppTheme.hermesRedDark,
      home: SettingsSectionScreen(
        section: SettingsSection.chat,
        connection: navConnection(),
        connManager: manager,
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

final _toggle = find.byKey(const ValueKey('settings-links-outside'));

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await LinkOpeningPrefs.load();
  });

  tearDown(() => LinkOpeningPrefs.debugUse(null));

  group('preference', () {
    test('in the app browser by default, as before the switch', () {
      expect(LinkOpeningPrefs.openOutside, isFalse);
    });

    test('kept on the device both ways', () async {
      final prefs = await SharedPreferences.getInstance();
      await LinkOpeningPrefs.shared.setOpenOutside(true);
      expect(prefs.getBool(LinkOpeningPrefs.key), isTrue);
      final reloaded = await LinkOpeningPrefs.load(prefs);
      expect(reloaded.opensOutside, isTrue);

      await reloaded.setOpenOutside(false);
      expect(prefs.getBool(LinkOpeningPrefs.key), isFalse);
      expect((await LinkOpeningPrefs.load(prefs)).opensOutside, isFalse);
    });
  });

  testWidgets('the switch is in Settings → Chat and flips the preference', (
    tester,
  ) async {
    await _pumpChatSection(tester);
    expect(_toggle, findsOneWidget);
    expect(
      find.descendant(
        of: _toggle,
        matching: find.text('Abrir los enlaces fuera'),
      ),
      findsOneWidget,
    );

    await tester.tap(_toggle);
    await tester.pump();
    expect(LinkOpeningPrefs.shared.opensOutside, isTrue);

    await tester.tap(_toggle);
    await tester.pump();
    expect(LinkOpeningPrefs.shared.opensOutside, isFalse);
  });
}
