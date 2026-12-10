// The Pixel 9 Pro run of 28 Nov (62.png): a thread that finished well showed a
// red alert with «La sesión del agente terminó». A session that ended normally
// (PROTOCOL §4: code 0, or stopped by the server) is no error: a quiet note in
// an agent's chat, nothing inside a Hilo. A failed one stays red. At that
// phone's size (960×2142 px at 2.625).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_timeline.dart';
import 'package:hermes_android/core/console_agents/ui/agent_timeline_views.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_turn_view.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_turns.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';

import '../support/work_fake_client.dart';

final _s = StringsEs();

void _pixel(WidgetTester tester) {
  tester.view.physicalSize = const Size(960, 2142);
  tester.view.devicePixelRatio = 2.625;
  addTearDown(tester.view.reset);
}

AgentNoticeItem _exit(int? code, String text) => AgentNoticeItem(
  key: 'n',
  kind: AgentNoticeKind.exit,
  code: code,
  text: text,
);

final _normal = <String, AgentNoticeItem>{
  'code 0': _exit(0, ''),
  'stopped by the server': _exit(null, 'Claude Code was stopped.'),
  'no code, nothing said': _exit(null, ''),
};

final _failed = <String, AgentNoticeItem>{
  'a failing code': _exit(1, 'Claude Code stopped unexpectedly (exit code 1).'),
  'a failing code, nothing said': _exit(9, ''),
  'no code, a reason': _exit(null, 'The agent is not signed in.'),
};

Widget _turn(AgentNoticeItem item) => workApp(
  Scaffold(
    body: WorkTurnView(
      turn: WorkTurn(session: 's', index: 0)
        ..items.addAll([
          const AgentAssistantItem(key: 'a', text: 'Hecho.'),
          item,
        ]),
      agent: null,
      agentLabel: 'Claude Code',
      connectionId: 'c1',
      now: DateTime(2026, 11, 28),
      expanded: false,
      onExpand: () {},
    ),
  ),
);

void main() {
  for (final MapEntry(key: name, value: item) in _normal.entries) {
    testWidgets('an agent chat notes a normal end quietly: $name', (
      tester,
    ) async {
      _pixel(tester);
      await tester.pumpWidget(
        workApp(Scaffold(body: AgentItemView(item: item))),
      );
      final colors = AppTheme.hermesRedDark.hermes;
      expect(find.byIcon(HIcons.error_outline_rounded), findsNothing);
      final icon = tester.widget<Icon>(
        find.byIcon(HIcons.info_outline_rounded),
      );
      expect(icon.color, colors.textSecondary);
      final text = tester.widget<Text>(find.text(_s.acpSessionEnded));
      expect(text.style?.color, colors.textSecondary);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a Hilo does not repeat a normal end: $name', (tester) async {
      _pixel(tester);
      await tester.pumpWidget(_turn(item));
      await tester.pump();
      expect(find.textContaining(_s.acpSessionEnded), findsNothing);
      expect(find.byKey(const ValueKey('work-item-s-a')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final MapEntry(key: name, value: item) in _failed.entries) {
    testWidgets('a failed end stays red, in a chat and in a Hilo: $name', (
      tester,
    ) async {
      _pixel(tester);
      for (final app in [
        workApp(Scaffold(body: AgentItemView(item: item))),
        _turn(item),
      ]) {
        await tester.pumpWidget(app);
        await tester.pump();
        final icon = tester.widget<Icon>(
          find.byIcon(HIcons.error_outline_rounded),
        );
        expect(icon.color, AppTheme.hermesRedDark.hermes.error);
        expect(find.textContaining(_s.acpSessionEnded), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    });
  }
}
