// vivo-1458 tramo 2: la fila cerrada en vivo es solo «Pensando…» con su
// brillo (v37 A, v38 panel 1, T3): ni la última frase ni ningún fragmento
// del pensamiento hasta que se toca.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat_turn_activity.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

final _start = DateTime(2026, 12, 2, 21, 20);

void main() {
  testWidgets('ThinkingLine en vivo y cerrada: «Pensando…», sin fragmento', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        theme: AppTheme.hermesRedDark,
        home: Scaffold(
          body: SizedBox(
            width: 360,
            child: ThinkingLine(
              text: 'Primero miro el log. Luego busco el conector.',
              live: true,
              startedAt: _start,
              clock: () => _start.add(const Duration(seconds: 4)),
            ),
          ),
        ),
      ),
    );
    expect(find.text('Pensando…'), findsOneWidget);
    expect(find.byKey(const ValueKey('turn-thought-snippet')), findsNothing);
    expect(find.textContaining('busco el conector'), findsNothing);
    expect(find.byKey(const ValueKey('turn-reasoning')), findsNothing);
  });
}
