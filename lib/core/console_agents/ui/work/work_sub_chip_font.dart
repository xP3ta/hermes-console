// The theme's chips set a label style with a colour and nothing else
// (`app_theme.dart` chipTheme), and a chip draws its label with that style
// alone: no family, so the device draws it in the platform's font (Roboto),
// not the app's (and a test, in boxes). Until the theme carries the family,
// the chips of these screens take it from the theme's text.
library;

import 'package:flutter/material.dart';

/// [child]'s chips with the labels in the family of the theme's text.
Widget workChipFont(BuildContext context, Widget child) {
  final theme = Theme.of(context);
  final base = theme.textTheme.labelLarge ?? const TextStyle();
  final chips = theme.chipTheme;
  return Theme(
    data: theme.copyWith(
      chipTheme: chips.copyWith(
        labelStyle: base.merge(chips.labelStyle),
        secondaryLabelStyle: base.merge(chips.secondaryLabelStyle),
      ),
    ),
    child: child,
  );
}
