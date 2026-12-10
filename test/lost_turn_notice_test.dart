// SPDX-License-Identifier: MIT
//
// M1: the lost-turn island asks before it acknowledges, never offers a
// resend, and says how the acknowledgement went.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/session_authority.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/lost_turn_notice.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

const _turn = CanonicalLostTurn(
  admissionId: 'adm-1',
  executionGeneration: 4,
  text: 'lost A',
);

Widget _app(void Function(BuildContext) onTap) => MaterialApp(
  theme: AppTheme.fromId('github'),
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  home: Scaffold(
    body: Builder(
      builder: (context) => TextButton(
        key: const ValueKey('open'),
        onPressed: () => onTap(context),
        child: const Text('open'),
      ),
    ),
  ),
);

void main() {
  test('the island offers Discard only, with the lost text as detail', () {
    final str = lookupStrings(const Locale('es'));
    var taps = 0;
    final event = lostTurnIslandEvent(
      str: str,
      turns: const [_turn],
      onDiscard: () => taps++,
    );
    expect(event.line, 'Turno perdido en un reinicio');
    expect(event.detail, 'lost A');
    expect(event.sticky, isTrue);
    expect(event.action!.label, 'Descartar');
    expect(event.secondary, isNull, reason: 'no resend action, by design');
    event.action!.onPressed!();
    expect(taps, 1);
  });

  test('read-only: the card says what happened and offers nothing', () {
    final event = lostTurnIslandEvent(
      str: lookupStrings(const Locale('es')),
      turns: const [_turn],
      onDiscard: null,
    );
    expect(event.line, 'Turno perdido en un reinicio');
    expect(event.action, isNull);
    expect(event.more, isNull, reason: 'its text asks for a Discard');
  });

  testWidgets('cancel acknowledges nothing', (tester) async {
    final calls = <String>[];
    await tester.pumpWidget(
      _app(
        (context) => confirmAndDiscardLostTurn(
          context,
          turn: _turn,
          discard: (id) async => calls.add(id),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open')));
    await tester.pumpAndSettle();
    expect(find.text('¿Descartar el turno perdido?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('hermes-confirm-dialog-cancel')));
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
  });

  testWidgets('confirm acknowledges once and says so', (tester) async {
    final calls = <String>[];
    await tester.pumpWidget(
      _app(
        (context) => confirmAndDiscardLostTurn(
          context,
          turn: _turn,
          discard: (id) async => calls.add(id),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('hermes-confirm-dialog-confirm')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(calls, ['adm-1']);
    expect(
      find.text(
        'Turno perdido descartado. Los mensajes en espera se ejecutan ahora.',
      ),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a refusal keeps the turn and says it failed', (tester) async {
    await tester.pumpWidget(
      _app(
        (context) => confirmAndDiscardLostTurn(
          context,
          turn: _turn,
          discard: (id) async => throw StateError('stale_generation'),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('hermes-confirm-dialog-confirm')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.text(
        'No se pudo descartar. El turno sigue en espera; inténtalo de nuevo.',
      ),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 10));
  });
}
