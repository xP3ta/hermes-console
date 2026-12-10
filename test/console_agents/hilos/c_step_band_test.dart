// Familia C: a brief from a bot or another agent keeps only its line
// «Hermes → Claude Code» (owner, 30 nov: no body, no band of steps).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_timeline.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_turn_view.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_turns.dart';

import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';

const _code = 'cas_C0deAAAAAAAAAAAAAAAAAA';

final _now = DateTime.fromMillisecondsSinceEpoch(1795800195 * 1000);

void main() {
  // The app's fonts: whether a line fits is measured as on the phone.
  setUpAll(loadAppFonts);

  group('a brief from a bot or another agent', () {
    final brief = [
      for (var i = 1; i <= 40; i++) 'Línea $i del encargo: revisa la pantalla.',
    ].join('\n');

    WorkTurn turnFrom(String? kind, {String? text}) => WorkTurn(
      session: _code,
      index: 0,
      asked: AgentUserItem(
        key: text == null ? 'u1' : 'u0',
        clientId: null,
        text: text ?? brief,
        state: AgentSendState.sent,
        from: kind == null
            ? null
            : WorkMessageFrom(kind: kind, label: 'Hermes'),
        at: 1795800121,
      ),
    );

    Future<void> pump(WidgetTester tester, WorkTurn turn) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: SingleChildScrollView(
              child: WorkTurnView(
                turn: turn,
                agent: null,
                agentLabel: 'Claude Code',
                connectionId: 'c1',
                now: _now,
                expanded: false,
                onExpand: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
    }

    // Owner, 30 nov: a brief from a bot or another agent keeps only its
    // line «Hermes → Claude Code»; its body is not drawn.
    testWidgets('a brief from Hermes: its line, never its body', (
      tester,
    ) async {
      await pump(tester, turnFrom('bot'));
      expect(find.textContaining('Claude Code'), findsWidgets);
      expect(find.textContaining('Línea 1 del encargo'), findsNothing);
      expect(find.byKey(const ValueKey('work-brief-body')), findsNothing);
      expect(find.byKey(const ValueKey('work-brief-toggle')), findsNothing);
      expect(
        find.byKey(const ValueKey('work-message-bot-face')),
        findsNothing,
      );
    });

    testWidgets('the owner\'s own message is never folded', (tester) async {
      await pump(tester, turnFrom(null));
      expect(find.byKey(const ValueKey('work-brief-body')), findsNothing);
      expect(find.byKey(const ValueKey('work-brief-toggle')), findsNothing);
    });
  });
}
