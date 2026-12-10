// The work pill's provider marks (owner's v30): each one paints something
// and stays inside its 15 dp box; the stack keeps a 5 dp gap.
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/work_provider_logos.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

Widget _host(Widget child, {bool light = false}) => MaterialApp(
  theme: light
      ? AppTheme.fromMode(AppThemeMode.light)
      : AppTheme.fromId('dark'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  home: Scaffold(body: Center(child: child)),
);

void main() {
  for (final provider in WorkProvider.values) {
    testWidgets('$provider: a 15 dp mark that paints something', (
      tester,
    ) async {
      final key = GlobalKey();
      await tester.pumpWidget(
        _host(RepaintBoundary(key: key, child: WorkProviderLogo(provider))),
      );
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.byType(WorkProviderLogo)), const Size(15, 15));
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final painted = await tester.runAsync(() async {
        final image = await boundary.toImage();
        final bytes = await image.toByteData();
        image.dispose();
        var inked = 0;
        for (var i = 3; i < bytes!.lengthInBytes; i += 4) {
          if (bytes.getUint8(i) > 0) inked++;
        }
        return inked;
      });
      expect(painted, greaterThan(10), reason: '$provider paints nothing');
    });
  }

  testWidgets('on a light theme the marks take their light fills', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(const WorkProviderLogo(WorkProvider.cursor), light: true),
    );
    final paint = tester.widget<CustomPaint>(
      find.descendant(
        of: find.byType(WorkProviderLogo),
        matching: find.byType(CustomPaint),
      ),
    );
    expect((paint.painter! as WorkLogoPainter).dark, isFalse);
  });

  test('every path-drawn mark fits its 15 dp box', () {
    for (final MapEntry(key: provider, value: logo)
        in workProviderLogos.entries) {
      final box = logo.viewBox;
      final scale = 15 / (box.width > box.height ? box.width : box.height);
      for (final layer in logo.layers) {
        final bounds = WorkLogoPainter.layerBounds(layer).shift(-box.topLeft);
        final inPx = Rect.fromLTRB(
          bounds.left * scale,
          bounds.top * scale,
          bounds.right * scale,
          bounds.bottom * scale,
        );
        expect(inPx.isEmpty, isFalse, reason: '$provider: empty path');
        expect(inPx.left, greaterThanOrEqualTo(-0.5), reason: '$provider');
        expect(inPx.top, greaterThanOrEqualTo(-0.5), reason: '$provider');
        expect(inPx.right, lessThanOrEqualTo(15.5), reason: '$provider');
        expect(inPx.bottom, lessThanOrEqualTo(15.5), reason: '$provider');
      }
    }
  });

  testWidgets('the stack keeps 5 dp between marks', (tester) async {
    await tester.pumpWidget(
      _host(
        const WorkProviderLogos([WorkProvider.claude, WorkProvider.cursor]),
      ),
    );
    final marks = find.byType(WorkProviderLogo);
    expect(
      tester.getTopLeft(marks.at(1)).dx - tester.getTopRight(marks.at(0)).dx,
      WorkProviderLogos.gap,
    );
    expect(WorkProviderLogos.gap, 5);
  });
}
