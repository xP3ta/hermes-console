// vivo-1458 tramo 2: la L es blanca en oscuro (0xCCFFFFFF); en claro usa la
// tinta del tema al mismo 80 %, para que se vea sobre fondo blanco.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/theme/live_turn_tokens.dart';
import 'package:hermes_android/core/widgets/chat/live_turn_window.dart';

Future<Color> _connectorIn(WidgetTester tester, ThemeData theme) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: const Scaffold(
        body: LiveTurnBranch(
          last: false,
          paintKey: ValueKey('branch'),
          child: SizedBox(height: 40, width: 200),
        ),
      ),
    ),
  );
  final paint = tester.widget<CustomPaint>(
    find.byKey(const ValueKey('branch')),
  );
  return (paint.painter! as dynamic).color as Color;
}

void main() {
  testWidgets('oscuro: blanco al 80 %', (tester) async {
    final color = await _connectorIn(tester, AppTheme.hermesRedDark);
    expect(color.toARGB32(), 0xCCFFFFFF);
  });

  testWidgets('claro: la tinta del tema al 80 %, nunca blanco', (tester) async {
    final theme = AppTheme.hermesRedLight;
    final color = await _connectorIn(tester, theme);
    final ink = theme.hermes.textPrimary;
    expect(color.toARGB32(), isNot(0xCCFFFFFF));
    expect(color.a, closeTo(HermesLiveTurn.connector.a, 0.01));
    expect(color.r, closeTo(ink.r, 0.01));
    expect(color.g, closeTo(ink.g, 0.01));
    expect(color.b, closeTo(ink.b, 0.01));
  });
}
