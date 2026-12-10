import 'package:flutter/widgets.dart';

/// When the composer's one thin row opens into text above and controls
/// below (1462, el propietario: «sería calcarlo»).
///
/// Same rule as T3's compact editor (`useCompactComposerEditor` in
/// ComposerSurface.tsx), written anew: the box opens when the draft is not
/// empty and needs more than one line ([contentHeight] over 1.5 ×
/// [lineHeight]) or its one line is wider than the compact slot
/// ([contentWidth] over [compactWidth]). The width is always compared with
/// the compact slot, never the open one, so opening cannot close it again.
/// An unknown slot ([compactWidth] 0) never opens on width alone.
bool consoleComposerExpands({
  required String text,
  required double contentHeight,
  required double lineHeight,
  double contentWidth = 0,
  double compactWidth = 0,
}) =>
    text.isNotEmpty &&
    (contentHeight > lineHeight * 1.5 ||
        (compactWidth > 0 && contentWidth > compactWidth));

/// [consoleComposerExpands] for [text] as the field draws it in [style]:
/// laid out without wrapping, so its height counts only the lines the
/// writer broke and its width is the longest line's.
bool consoleComposerTextExpands(
  String text, {
  required TextStyle style,
  required TextScaler textScaler,
  required TextDirection textDirection,
  required double compactWidth,
}) {
  if (text.isEmpty) return false;
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: textDirection,
    textScaler: textScaler,
  )..layout();
  final lineHeight = painter.preferredLineHeight;
  final expands = consoleComposerExpands(
    text: text,
    contentHeight: painter.height,
    lineHeight: lineHeight,
    contentWidth: painter.width,
    compactWidth: compactWidth,
  );
  painter.dispose();
  return expands;
}
