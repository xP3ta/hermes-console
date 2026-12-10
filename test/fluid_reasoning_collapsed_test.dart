// CHAT-FLUIDO 3: Hermes Desktop's «Collapse thinking by default»
// (store/reasoning-disclosure.ts).
//
// Mock 137 A (the owner, 1.4.0): the thought being written is one thin line,
// «Pensando… · 7 s» with its last sentence, that the reader opens to six
// lines. Since vivo-1458 there is no setting: always closed, as T3.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat_event_cards.dart';
import 'package:hermes_android/core/widgets/chat_turn_activity.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

final _start = DateTime(2026, 10, 26, 12);

Widget _live() => MaterialApp(
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: AppTheme.hermesRedDark,
  home: Scaffold(
    body: SingleChildScrollView(
      child: LiveTurnScope(
        status: LiveTurnStatus(active: true, startedAt: _start),
        clock: () => _start.add(const Duration(seconds: 7)),
        child: ThinkingTraceCard(
          events: [
            ChatTraceEvent(
              id: 'r1',
              label: 'Razonamiento',
              status: 'running',
              kind: ChatTraceEventKind.reasoning,
              preview: 'Primero miro el log reciente.',
              startedAt: _start,
            ),
          ],
          active: true,
          liveInPill: true,
          headerBuilder: (context, summary, details) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [summary, details],
          ),
        ),
      ),
    ),
  ),
);

final _toggle = find.byKey(const ValueKey('turn-thought-toggle'));
final _quote = find.byKey(const ValueKey('turn-reasoning'));

void main() {
  testWidgets(
    'closed (always): one line with its time and last sentence; a tap '
    'opens six lines, and they stay open',
    (tester) async {
      await tester.pumpWidget(_live());
      expect(_toggle, findsOneWidget);
      expect(
        find.descendant(of: _toggle, matching: find.text('Pensando…')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: _toggle, matching: find.text('7 s')),
        findsOneWidget,
      );
      // vivo-1458: closed, only «Pensando…» and its time, no sentence.
      expect(find.byKey(const ValueKey('turn-thought-snippet')), findsNothing);
      expect(find.text('Primero miro el log reciente.'), findsNothing);
      expect(_quote, findsNothing);
      // The line is a 48 dp target of fixed height.
      expect(tester.getSize(_toggle).height, 48);
      await tester.tap(_toggle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(_quote, findsOneWidget);
      expect(find.byKey(const ValueKey('turn-thought-snippet')), findsNothing);
      // A new reasoning delta does not close what the reader opened.
      await tester.pumpWidget(_live());
      expect(_quote, findsOneWidget);
    },
  );
}
