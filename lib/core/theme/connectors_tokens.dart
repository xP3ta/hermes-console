import 'package:flutter/widgets.dart';

import '../design/tokens.dart' show HermesRadius, HermesSpace;

/// Measures of «Conectores», copied from Hermes Desktop's connector card
/// (`connector-row-card.tsx`: a 36 px logo with a 9 px corner, 12 px padding
/// and gaps, a 124 px lane for the state and the verb, a 5 px state dot) in
/// the app's own spacing. They live here so the literal ratchet counts them
/// once.
abstract final class HermesConnectors {
  /// The card (`rounded-lg border p-3`, `gap-3`).
  static const double cardRadius = HermesRadius.control;
  static const EdgeInsets cardPadding = EdgeInsets.all(HermesSpace.x3);
  static const double cardGap = HermesSpace.x3;

  /// Above the card's second line (`gap-0.5`).
  static const EdgeInsets secondLine = EdgeInsets.only(top: 2);

  /// Between cards of a group (`grid gap-3`).
  static const double cardSpacing = HermesSpace.x2;

  /// The logo (`size-9 rounded-[9px]`).
  static const double logo = 36;
  static const double logoRadius = 9;

  /// The glyph inside the logo tile.
  static const double logoGlyph = 22;

  /// The state lane (`w-[7.75rem]`), wider for large text.
  static const double lane = 124;

  /// The state dot (`size-[5px]`).
  static const double dot = 5;

  /// Between the dot and the state word (`gap-1.5`).
  static const double dotGap = 6;

  /// The group heading (`catalog-section-heading`).
  static const EdgeInsets groupHeading = EdgeInsets.fromLTRB(
    HermesSpace.x1,
    HermesSpace.x4,
    HermesSpace.x1,
    HermesSpace.x2,
  );

  /// The small pill of a twin card (`Badge size xs`).
  static const EdgeInsets badgePadding = EdgeInsets.symmetric(
    horizontal: HermesSpace.x2 - 2,
    vertical: 1,
  );

  /// The verb button of the lane (`Button size xs`).
  static const EdgeInsets verbPadding = EdgeInsets.symmetric(
    horizontal: HermesSpace.x3,
  );

  /// A row of the repository list.
  static const EdgeInsets repoRowPadding = EdgeInsets.symmetric(
    horizontal: HermesSpace.x4,
    vertical: HermesSpace.x2,
  );

  /// How much of a vendor icon may be read (bytes) and how long it may take.
  static const int iconMaxBytes = 64 * 1024;
  static const Duration iconTimeout = Duration(seconds: 8);
}
