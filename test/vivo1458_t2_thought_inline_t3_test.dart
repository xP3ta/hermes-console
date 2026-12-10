// vivo-1458 tramo 2 · pieza 3: el pensamiento abierto va EN LÍNEA como T3
// (thread-work-log.tsx). Fila suelta (:1277-1316): ml-7 py-1, scroll propio
// max-h-60 (240 dp), paddingRight 8, sin difuminado. Grupo de solo
// pensamientos (ThreadReasoningGroup, :567-610): max-h-96 (384 dp) y
// difuminado inferior de WORK_GROUP_EDGE_FADE_HEIGHT mientras queda texto.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/thought_panel.dart';

Widget _host(Widget child) => MaterialApp(
  theme: AppTheme.hermesRedDark,
  home: Scaffold(
    body: SingleChildScrollView(child: SizedBox(width: 360, child: child)),
  ),
);

final _long = Text(List.filled(200, 'Pienso en cómo probarlo bien.').join(' '));

void main() {
  testWidgets('suelto: 240 dp, scroll propio, sin difuminado', (tester) async {
    await tester.pumpWidget(
      _host(ThoughtPanel(background: Colors.black, child: _long)),
    );
    await tester.pump();
    final scroll = find.byKey(const ValueKey('thought-panel-scroll'));
    expect(tester.getSize(scroll).height, 240);
    // py-1 around it.
    expect(tester.getSize(find.byType(ThoughtPanel)).height, 248);
    expect(find.byKey(const ValueKey('thought-panel-fade')), findsNothing);
  });

  testWidgets('grupo: 384 dp con difuminado mientras queda texto', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        ThoughtPanel(background: Colors.black, grouped: true, child: _long),
      ),
    );
    await tester.pump();
    expect(tester.getSize(find.byType(ThoughtPanel)).height, 384);
    final fade = tester.widget<Opacity>(
      find.byKey(const ValueKey('thought-panel-fade')),
    );
    expect(fade.opacity, 1);
  });
}
