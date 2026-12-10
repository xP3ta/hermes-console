// v34 «3 avatares +N y estado claro» (thread-subagent-group.tsx:140-201,
// SubagentRow.tsx:56-110, subagentDisplay.ts:50-66) and C4 of the 14054
// audit: in an agent's own chat its subagents are one group, folded, with
// at most three faces and «+N» and a summary in colours; a subagent opens to
// be read only (no box to write, no steer).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_agent_chat.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_helpers_view.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_scope.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/screens/subagent_detail_screen.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';

const _claude = 'cas_C0deAAAAAAAAAAAAAAAAAA';

/// [workingRow] with one more helper of Claude's, done: four in all.
Map<String, dynamic> _fourHelpers() {
  final row = workingRow();
  final subs = (row['subagents'] as List).cast<Map<String, dynamic>>();
  subs.add({
    ...subs.first,
    'subagent_id': 'toolu_01LeerCompositor000003',
    'goal': 'Leer el compositor',
    'started_at': 1795800050.0,
  });
  return row;
}

/// The compact tree of Claude's helpers, as its chat draws it.
Future<WorkScope> _group(WidgetTester tester, Map<String, dynamic> row) async {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final env = FakeWork();
  serve(env, [row]);
  await tester.pumpWidget(const SizedBox());
  final feed = WorkFeed.acquire(env.connection, hub: env.hub);
  addTearDown(feed.release);
  await settle(tester);
  final controller = WorkThreadLeases.acquire(feed, runningWork);
  addTearDown(() => WorkThreadLeases.release(controller));
  final scope = workLeasedScope(env.connection, controller, hub: env.hub);
  await settle(tester);
  final work = feed.work(runningWork)!;
  final agent = work.agentForSession(_claude)!;
  final tree = workHelperTree(workHelperRows(work, const {}), _claude);
  await tester.pumpWidget(
    workApp(
      Scaffold(
        body: ListView(
          children: [
            WorkHelperTree(
              scope: scope,
              agent: agent,
              tree: tree,
              now: DateTime.fromMillisecondsSinceEpoch(1795800170 * 1000),
              compact: true,
            ),
          ],
        ),
      ),
    ),
  );
  await settle(tester);
  return scope;
}

final _head = find.byKey(const ValueKey('work-subagents-head-$_claude'));

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('a head: three faces at most and «+1», «4 subagentes», '
      'the summary in colours; folded', (tester) async {
    await _group(tester, _fourHelpers());
    expect(_head, findsOneWidget);
    expect(find.text('4 subagentes'), findsOneWidget);
    expect(find.text('+1'), findsOneWidget);
    expect(
      tester
          .getSize(find.byKey(const ValueKey('work-subagents-faces-$_claude')))
          .width,
      // Four circles of 28 that overlap by 7 (thread-subagent-group :165).
      28 + 3 * 21,
    );
    final summary = tester.widget<Text>(
      find.byKey(const ValueKey('work-subagents-summary-$_claude')),
    );
    final spans = summary.textSpan!.toPlainText();
    expect(spans, contains('2 trabajando'));
    expect(spans, contains('2 terminados'));
    final colors = Theme.of(tester.element(_head)).hermes;
    final parts = <String, Color?>{};
    summary.textSpan!.visitChildren((span) {
      if (span is TextSpan && span.text != null) {
        parts[span.text!] = span.style?.color;
      }
      return true;
    });
    expect(parts['2 trabajando'], colors.accentText);
    expect(parts['2 terminados'], colors.success);
    // Folded: no row until the head is tapped.
    expect(
      find.byKey(const ValueKey('work-helper-toolu_01EscribirPruebas0002')),
      findsNothing,
    );
    await tester.tap(_head);
    await settle(tester);
    expect(
      find.byKey(const ValueKey('work-helper-toolu_01EscribirPruebas0002')),
      findsOneWidget,
    );
    // Each row says its state in a word, in its colour.
    final state = tester.widget<Text>(
      find.byKey(
        const ValueKey('work-helper-state-toolu_01EscribirPruebas0002'),
      ),
    );
    expect(state.data, 'Trabajando');
    expect(state.style?.color, colors.accentText);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await endWork(tester);
  });

  testWidgets('a native subagent opens to be read: no steer, no stop', (
    tester,
  ) async {
    await _group(tester, workingRow());
    await tester.tap(_head);
    await settle(tester);
    await tester.tap(
      find.byKey(
        const ValueKey('work-helper-open-toolu_01EscribirPruebas0002'),
      ),
    );
    await settle(tester);
    final page = tester.widget<SubagentDetailScreen>(
      find.byType(SubagentDetailScreen),
    );
    final activity = page.roster.value.single;
    expect(page.canSteer?.call(activity) ?? false, isFalse);
    expect(page.canInterrupt?.call(activity) ?? false, isFalse);
    await endWork(tester);
  });

  testWidgets('a subagent with its own conversation opens it read only', (
    tester,
  ) async {
    final scope = await _group(tester, workingRow());
    final work = scope.work!;
    final own = workHelperRows(work, const {}).firstWhere(
      (sub) =>
          sub.childSession != null &&
          work.agentForSession(sub.childSession) != null,
    );
    await tester.tap(_head);
    await settle(tester);
    await tester.tap(find.byKey(ValueKey('work-helper-open-${own.id}')));
    await settle(tester);
    final chat = tester.widget<WorkAgentChat>(find.byType(WorkAgentChat));
    expect(chat.session, own.childSession);
    expect(chat.reading, isTrue);
    await endWork(tester);
  });
}
