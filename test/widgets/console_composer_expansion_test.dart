import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/widgets/chat/composer_expansion.dart';

/// 1462: T3's `useCompactComposerEditor` (ComposerSurface.tsx) decides when
/// the one-row box opens: a draft that needs a second line, or one line
/// wider than the compact slot. Empty never opens.
void main() {
  group('consoleComposerExpands (the rule)', () {
    test('empty never opens, whatever its size', () {
      expect(
        consoleComposerExpands(
          text: '',
          contentHeight: 200,
          lineHeight: 20,
          contentWidth: 900,
          compactWidth: 100,
        ),
        isFalse,
      );
    });

    test('one line that fits stays in the row', () {
      expect(
        consoleComposerExpands(
          text: 'hola',
          contentHeight: 20,
          lineHeight: 20,
          contentWidth: 40,
          compactWidth: 100,
        ),
        isFalse,
      );
    });

    test('over 1.5 lines opens', () {
      expect(
        consoleComposerExpands(
          text: 'a\nb',
          contentHeight: 40,
          lineHeight: 20,
          contentWidth: 10,
          compactWidth: 100,
        ),
        isTrue,
      );
    });

    test('one line wider than the compact slot opens (anti-loop width)', () {
      expect(
        consoleComposerExpands(
          text: 'larga',
          contentHeight: 20,
          lineHeight: 20,
          contentWidth: 101,
          compactWidth: 100,
        ),
        isTrue,
      );
    });

    test('an unknown compact slot (0) never opens on width alone', () {
      expect(
        consoleComposerExpands(
          text: 'larga',
          contentHeight: 20,
          lineHeight: 20,
          contentWidth: 500,
          compactWidth: 0,
        ),
        isFalse,
      );
    });
  });

  group('consoleComposerTextExpands (measured)', () {
    bool measure(String text, double width) => consoleComposerTextExpands(
      text,
      style: const TextStyle(fontSize: 14, height: 1.2),
      textScaler: TextScaler.noScaling,
      textDirection: TextDirection.ltr,
      compactWidth: width,
    );

    test('a short word in a wide slot stays', () {
      expect(measure('hola', 200), isFalse);
    });

    test('a newline opens', () {
      expect(measure('hola\nadiós', 200), isTrue);
    });

    test('a line past the slot opens, and the same line in a wider slot '
        'stays (measured at the compact width, never the open one)', () {
      const line = 'Revisa también la hoja de abajo y dime si';
      expect(measure(line, 80), isTrue);
      expect(measure(line, 2000), isFalse);
    });
  });
}
