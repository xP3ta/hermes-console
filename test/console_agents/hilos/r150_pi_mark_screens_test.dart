// Ronda 150 (owner): his threads run by Pi showed the neutral terminal glyph
// in the list of threads and in the agent's header. Pi wears the mark the
// app already ships for it (the work pill's), bare; Claude keeps its own.
// The rows are shaped as the plugin stores Pi's threads: `agent='pi'`,
// `label='pi'`, no mark file, led by the main profile's bot.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_agent_chat.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_widgets.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/widgets/chat/work_provider_logos.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';

const _coder = 'cas_C0deAAAAAAAAAAAAAAAAAA';
const _claudeWork = 'wrk_C1aud3AAAAAAAAAAAAAAAA';

/// The fixture's running thread with Pi alone as its coder.
Map<String, dynamic> _piRow() => workingRow()
  ..['title'] = 'Prueba pi con Inkling local'
  ..['created_by'] = {
    'kind': 'bot',
    'profile': 'default',
    'label': 'Hermes',
    'session': chatSession,
    'client': null,
  }
  ..['agents'] = [
    for (final agent
        in (workingRow()['agents'] as List).cast<Map<String, dynamic>>())
      if (agent['session'] == _coder)
        {...agent, 'agent': 'pi', 'label': 'pi', 'mark': ''},
  ];

/// The fixture's thread as it is: Claude Code codes.
Map<String, dynamic> _claudeRow() => workingRow()
  ..['id'] = _claudeWork
  ..['title'] = 'Arreglar el inicio de sesión';

void _view(WidgetTester tester, double width) {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = Size(width, 900);
  addTearDown(tester.view.reset);
}

/// [of]'s mark of Pi: the pill's, bare, never the neutral glyph.
void _expectPiMark(WidgetTester tester, Finder of) {
  expect(
    find.descendant(
      of: of,
      matching: find.byKey(const ValueKey('agent-neutral-pi')),
    ),
    findsNothing,
  );
  final mark = find.descendant(
    of: of,
    matching: find.byKey(const ValueKey('agent-mark-pi')),
  );
  expect(mark, findsOneWidget);
  final painter = tester
      .widget<CustomPaint>(
        find.descendant(of: mark, matching: find.byType(CustomPaint)),
      )
      .painter;
  expect(painter, isA<WorkLogoPainter>());
  expect(
    (painter! as WorkLogoPainter).logo,
    same(workProviderLogos[WorkProvider.pi]),
  );
  expect(find.descendant(of: mark, matching: find.byType(Icon)), findsNothing);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final width in const [360.0, 630.0]) {
    testWidgets('the list of threads at ${width.toInt()} dp: Pi with its '
        'mark, Claude with its own', (tester) async {
      _view(tester, width);
      final env = FakeWork();
      final works = [Work.fromJson(_piRow())!, Work.fromJson(_claudeRow())!];
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: ListView(
              children: [
                for (final work in works)
                  WorkRow(
                    key: ValueKey('row-${work.id}'),
                    work: work,
                    connectionId: env.connection.id,
                    onTap: () {},
                  ),
              ],
            ),
          ),
        ),
      );
      await settle(tester);
      expect(tester.takeException(), isNull);
      final piRow = find.byKey(const ValueKey('row-$runningWork'));
      _expectPiMark(tester, piRow);
      expect(
        find.descendant(
          of: piRow,
          matching: find.byKey(const ValueKey('agent-mark-claude')),
        ),
        findsNothing,
      );
      final claudeRow = find.byKey(const ValueKey('row-$_claudeWork'));
      expect(
        find.descendant(
          of: claudeRow,
          matching: find.byKey(const ValueKey('agent-mark-claude')),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: claudeRow,
          matching: find.byWidgetPredicate(
            (w) => w is CustomPaint && w.painter is WorkLogoPainter,
          ),
        ),
        findsNothing,
      );
      // Nothing in the list falls back to the neutral glyph.
      expect(
        find.byWidgetPredicate(
          (w) =>
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith('agent-neutral-'),
        ),
        findsNothing,
      );
      await endWork(tester);
    });

    testWidgets('Pi\'s header at ${width.toInt()} dp: its mark beside its '
        'name, not the neutral glyph', (tester) async {
      _view(tester, width);
      final env = FakeWork();
      serve(env, [_piRow()]);
      await tester.pumpWidget(const SizedBox());
      final feed = WorkFeed.acquire(env.connection, hub: env.hub);
      addTearDown(feed.release);
      await settle(tester);
      await tester.pumpWidget(
        workApp(
          WorkAgentChat(
            connection: env.connection,
            workId: runningWork,
            session: _coder,
            hub: env.hub,
          ),
        ),
      );
      await settle(tester);
      expect(tester.takeException(), isNull);
      final logo = find.descendant(
        of: find.byKey(const ValueKey('work-agent-header')),
        matching: find.byKey(const ValueKey('chat-header-title-logo')),
      );
      expect(logo, findsOneWidget);
      _expectPiMark(tester, logo);
      await endWork(tester);
    });
  }
}
