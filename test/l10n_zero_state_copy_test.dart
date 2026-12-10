// «Zero» has its own words: «just now», «all caught up», «no conversations»,
// «no tasks». Chinese, Japanese and Korean catalogues may only use the
// `other` plural branch (tool/l10n/translate_check.py), so an `=0` branch
// cannot carry them: the code asks for a message of its own.
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/home/launcher/launcher_widget_painter.dart';
import 'package:hermes_android/core/home/launcher/launcher_widget_scene.dart';
import 'package:hermes_android/core/home/launcher/launcher_widget_words.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/kanban_header_row.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import 'launcher_widget_fixtures.dart';

LwFrame _chats(String locale, LwChatsScene scene) => paintLauncherWidget(
  LwPaintRequest(
    subject: LwSubject.chats,
    scene: scene,
    sizeDp: const ui.Size(420, 230),
    palette: lwThemes.first.palette,
    words: lwWords(locale),
    fontScale: 1,
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(lwLoadFonts);

  test('a moment under a minute old, or ahead of the clock, is «just now»', () {
    for (final locale in Strings.supportedLocales) {
      final s = lookupStrings(locale);
      final words = LwWords(s, locale: locale, use24h: true, nowMs: lwNow);
      for (final at in [lwNow, lwNow - 59000, lwNow + 60000]) {
        expect(words.ago(at), s.lwpAgoNow, reason: locale.languageCode);
      }
      expect(words.ago(lwMinutesAgo(1)), s.lwpAgoMinutes(1));
    }
  });

  for (final locale in lwLocales) {
    test('$locale: a chats widget with no rows says there are none', () {
      final frame = _chats(locale, const LwChatsScene(mood: LwMood.empty));
      addTearDown(frame.dispose);
      expect(frame.description, lwWords(locale).s.lwpA11yChatsNone);
    });

    test('$locale: nothing waiting or running reads «all caught up»', () {
      final frame = _chats(
        locale,
        const LwChatsScene(
          mood: LwMood.calm,
          rows: [
            LwChatRow(title: 'Lisboa', profile: 'nova', open: LwOpen.app()),
          ],
        ),
      );
      addTearDown(frame.dispose);
      expect(
        frame.log.texts.map((t) => t.text),
        contains(lwWords(locale).s.lwpChatsCaughtUp),
      );
    });
  }

  testWidgets('a board with no tasks says so in the nine languages', (
    tester,
  ) async {
    for (final locale in Strings.supportedLocales) {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: Strings.localizationsDelegates,
          supportedLocales: Strings.supportedLocales,
          locale: locale,
          theme: AppTheme.hermesRedDark,
          home: Scaffold(
            body: KanbanHeaderRow(
              count: 0,
              query: '',
              onQueryChanged: (_) {},
              filtersActive: false,
              onFilter: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final count = tester.widget<Text>(
        find.byKey(const ValueKey('kanban-skin-count')),
      );
      expect(
        count.data,
        lookupStrings(locale).kanbanSkinCountNone,
        reason: locale.languageCode,
      );
    }
  });
}
