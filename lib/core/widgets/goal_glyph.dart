// The goal's mark: Tabler Icons' `target-arrow` and, for how a goal stands,
// `circle-check` (ended), `player-pause` (paused) and `target-off`
// (abandoned). The path data is copied unchanged from @tabler/icons 3.49.0
// (outline set; MIT License, Copyright (c) 2020-2026 Paweł Kuna; see
// THIRD_PARTY_NOTICES.md) and stroked as Tabler draws it: a 24 × 24 box,
// stroke 2, round caps and joins, no fill.
library;

import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../theme/hermes_tokens.dart' show HermesInk;
import 'provider_logo.dart' show parseSvgPathData;

/// How the goal stands, for its mark.
enum GoalGlyphState { active, ended, paused, abandoned }

/// The goal's mark, [size] dp square, stroked in [color] (else the ambient
/// icon colour).
class GoalGlyph extends StatelessWidget {
  const GoalGlyph({
    this.state = GoalGlyphState.active,
    this.size = 24,
    this.color,
    this.semanticLabel,
    super.key,
  });

  final GoalGlyphState state;
  final double size;
  final Color? color;
  final String? semanticLabel;

  /// Tabler's path data, unchanged.
  static const Map<GoalGlyphState, List<String>> paths = {
    GoalGlyphState.active: [
      'M11 12a1 1 0 1 0 2 0a1 1 0 1 0 -2 0',
      'M12 7a5 5 0 1 0 5 5',
      'M13 3.055a9 9 0 1 0 7.941 7.945',
      'M15 6v3h3l3 -3h-3v-3l-3 3',
      'M15 9l-3 3',
    ],
    GoalGlyphState.ended: [
      'M3 12a9 9 0 1 0 18 0a9 9 0 1 0 -18 0',
      'M9 12l2 2l4 -4',
    ],
    GoalGlyphState.paused: [
      'M6 6a1 1 0 0 1 1 -1h2a1 1 0 0 1 1 1v12a1 1 0 0 1 -1 1h-2a1 1 0 0 1 '
          '-1 -1l0 -12',
      'M14 6a1 1 0 0 1 1 -1h2a1 1 0 0 1 1 1v12a1 1 0 0 1 -1 1h-2a1 1 0 0 1 '
          '-1 -1l0 -12',
    ],
    GoalGlyphState.abandoned: [
      'M11.286 11.3a1 1 0 0 0 1.41 1.419',
      'M8.44 8.49a5 5 0 0 0 7.098 7.044m1.377 -2.611a5 5 0 0 0 -5.846 '
          '-5.836',
      'M5.649 5.623a9 9 0 1 0 12.698 12.758m1.683 -2.313a9 9 0 0 0 '
          '-12.076 -12.11',
      'M3 3l18 18',
    ],
  };

  @override
  Widget build(BuildContext context) {
    final ink = color ?? IconTheme.of(context).color ?? HermesInk.fallback;
    final mark = SizedBox.square(
      dimension: size,
      child: CustomPaint(painter: _GoalGlyphPainter(state, ink)),
    );
    final label = semanticLabel;
    if (label == null) return ExcludeSemantics(child: mark);
    return Semantics(label: label, image: true, child: mark);
  }
}

class _GoalGlyphPainter extends CustomPainter {
  _GoalGlyphPainter(this.state, this.color);

  final GoalGlyphState state;
  final Color color;

  static final Map<GoalGlyphState, List<ui.Path>> _parsed = {};

  @override
  void paint(Canvas canvas, Size size) {
    final parsed = _parsed[state] ??= [
      for (final d in GoalGlyph.paths[state]!) parseSvgPathData(d),
    ];
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    for (final path in parsed) {
      canvas.drawPath(path, paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GoalGlyphPainter old) =>
      old.state != state || old.color != color;
}
