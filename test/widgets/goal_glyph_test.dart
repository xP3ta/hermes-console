import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/widgets/goal_glyph.dart';
import 'package:hermes_android/core/widgets/provider_logo.dart'
    show parseSvgPathData;

// The goal's mark (Tabler target-arrow and its states): the size asked,
// ink inside it, and every path within Tabler's 24 × 24 box.
void main() {
  for (final state in GoalGlyphState.values) {
    test('$state: every path fits the 24 box', () {
      for (final d in GoalGlyph.paths[state]!) {
        final bounds = parseSvgPathData(d).getBounds();
        // Arcs are bounded by their control points, a hair past the
        // stroke: within the box and its stroke's half width.
        expect(bounds.left, greaterThanOrEqualTo(-1), reason: d);
        expect(bounds.top, greaterThanOrEqualTo(-1), reason: d);
        expect(bounds.right, lessThanOrEqualTo(25), reason: d);
        expect(bounds.bottom, lessThanOrEqualTo(25), reason: d);
      }
    });

    testWidgets('$state: 20 dp and it paints ink', (tester) async {
      final boundary = GlobalKey();
      await tester.pumpWidget(
        Center(
          child: RepaintBoundary(
            key: boundary,
            child: GoalGlyph(
              state: state,
              size: 20,
              color: const Color(0xFF000000),
            ),
          ),
        ),
      );
      expect(tester.getSize(find.byType(GoalGlyph)), const Size(20, 20));
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final inked = await tester.runAsync(() async {
        final image = await render.toImage();
        final bytes = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        var count = 0;
        for (var i = 3; i < bytes!.lengthInBytes; i += 4) {
          if (bytes.getUint8(i) > 0) count++;
        }
        image.dispose();
        return count;
      });
      expect(inked, greaterThan(20));
    });
  }
}
