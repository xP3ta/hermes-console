import 'package:flutter/widgets.dart';

import '../design/tokens.dart' show HermesRadius, HermesSpace;
import 'motion.dart' show HermesMotion;

/// Measures of Hilos inside a profile's chat (owner's design, T3's structure
/// in the app's look, mock v6): the quiet line where the profile delegated,
/// the tiny pill above the composer that counts the active agents, the thin
/// strip that takes its place when something waits for the owner, and the
/// «Agentes» sheet that grows from the pill. They live here so the literal
/// ratchet counts them once.
abstract final class HermesWorkBand {
  /// The one pill above the input (T3, approved 29 nov, v22): a short chip
  /// [pillHeight] tall, centred, never wider than what it says, drawn
  /// [pillGap] above the input inside a 48 dp target that grows upwards.
  static const double pillHeight = 28;
  static const double pillGap = 3;
  static const double pillIcon = 16;
  static const double pillGlyph = 14;
  static const double pillDot = 7;
  static const double pillInnerGap = HermesSpace.x2 - 1;
  static const EdgeInsets pillPadding = EdgeInsets.symmetric(
    horizontal: HermesSpace.x3 - 1,
  );

  /// The dot of a pill at work beats this slowly (none with reduced motion).
  static const Duration pillBeat = HermesMotion.liveIconHold;
  static const double pillBeatLow = 0.35;

  /// The pill of a permission (mock v8-2): taller, its mark, who asks, what
  /// about, and the round ✕/✓ drawn [stripButton] wide.
  static const double askHeight = 34;
  static const double askMark = 18;

  /// ✕ drawn this far from ✓ (each still in its own 48 dp target).
  static const double askButtonGap = HermesSpace.x1;
  static const EdgeInsetsDirectional askPadding = EdgeInsetsDirectional.only(
    start: HermesSpace.x2,
  );

  /// The pill changes size and face this fast.
  static const Duration pillMorph = HermesMotion.base;

  /// The round ✕/✓ inside the permission pill.
  static const double stripButton = 26;

  /// The glance row's state dot.
  static const double dot = 8;

  /// The chat's quiet line where the profile delegated («Trabajando 55 s»).
  static const EdgeInsets chatLinePadding = EdgeInsets.fromLTRB(
    HermesSpace.x4,
    HermesSpace.x1,
    HermesSpace.x4,
    HermesSpace.x1,
  );

  /// «Agentes» (mock v6, opened from the pill as v22): it grows from the
  /// pill into its place, as wide as the input ([sheetMaxWidth] at most),
  /// and folds back into it. Its corner, its margin and its grip are those
  /// of the chat's pill sheets (`PillMorphSurface`, v30).
  static const double sheetMaxWidth = 560;
  static const Duration sheetIn = Duration(milliseconds: 320);
  static const Duration sheetOut = Duration(milliseconds: 220);

  /// The sheet's header: its dot, «Trabajando», «N activos · M terminados»
  /// and the arrow that folds it.
  static const EdgeInsetsDirectional sheetHeadPadding =
      EdgeInsetsDirectional.only(start: HermesSpace.x4, end: HermesSpace.x1);

  /// An agent's row: its three lines, the stop at the right.
  static const EdgeInsetsDirectional rowPadding =
      EdgeInsetsDirectional.fromSTEB(
        HermesSpace.x4,
        HermesSpace.x3 - 1,
        HermesSpace.x1,
        HermesSpace.x3 - 1,
      );
  static const double logo = 14;
  static const double logoGap = HermesSpace.x1 + 2;
  static const double lineGap = HermesSpace.x1 - 1;

  /// The stop of an agent's row: a ring with no fill, inside a 48 dp target.
  static const double stopSize = 28;
  static const double stopGlyph = 9;
  static const double stopCorner = 2;
  static const double stopBorder = 1;

  /// The tree of an agent's helpers and of a helper's steps: a vertical
  /// line [treeInset] in from the row's start, a short tick to each one.
  static const double treeInset = HermesSpace.x6 + 1;
  static const double treeLine = 2;
  static const double treeTick = HermesSpace.x3;
  static const double treeEnd = HermesSpace.x3;

  /// A helper: a [helperTile] tall tile in a 48 dp target.
  static const double helperTile = 40;
  static const double helperIcon = 13;
  static const double helperRadius = HermesRadius.control;
  static const EdgeInsetsDirectional helperPadding =
      EdgeInsetsDirectional.fromSTEB(HermesSpace.x3, 0, HermesSpace.x2, 0);

  /// One step of a helper: its tool, what it works on (mono), ✓ or a spin.
  static const double stepTile = 30;
  static const double stepTool = 60;
  static const double stepRadius = HermesSpace.x2 + 1;
  static const double stepGap = HermesSpace.x1;
  static const EdgeInsetsDirectional stepPadding =
      EdgeInsetsDirectional.fromSTEB(
        HermesSpace.x3 - 2,
        0,
        HermesSpace.x3 - 2,
        0,
      );

  /// A stopped or ended agent: faded, never filled.
  static const double endedOpacity = 0.55;

  /// «Terminados · N» at the end of the sheet.
  static const EdgeInsetsDirectional endedHeadPadding =
      EdgeInsetsDirectional.fromSTEB(HermesSpace.x4, 0, HermesSpace.x2, 0);

  static const EdgeInsets sheetListMargin = EdgeInsets.fromLTRB(
    HermesSpace.x2,
    0,
    HermesSpace.x2,
    HermesSpace.x2,
  );

  /// The glance row of the thread list: one line per agent under the title.
  static const EdgeInsets glancePadding = EdgeInsets.fromLTRB(
    HermesSpace.x4,
    HermesSpace.x3,
    HermesSpace.x4,
    HermesSpace.x3,
  );
  static const double glanceFace = 28;
  static const double glanceLineIndent = HermesSpace.x8 + HermesSpace.x2;

  /// The small chips of a proposal (an agent, the computer, the folder).
  static const double chipHeight = 34;
  static const double chipMark = 18;
  static const double chipMaxWidth = 240;
  static const EdgeInsets chipPadding = EdgeInsets.symmetric(
    horizontal: HermesSpace.x3,
  );
}
