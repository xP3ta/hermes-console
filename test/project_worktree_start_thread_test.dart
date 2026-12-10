// Carril P (1.5.0): after a worktree is created, «Empezar hilo aquí con
// <bot>» (Desktop `worktree-dialog.tsx` → `requestStartWorkSession(path)`).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/pj1215_fake_projects_gateway.dart';
import 'support/proj150_all_bots_support.dart';

Future<void> _createWorktree(WidgetTester tester, String projectId) async {
  await tester.longPress(find.byKey(ValueKey('pj1215-card-$projectId')));
  await tester.pumpAndSettle();
  final item = find.byKey(const ValueKey('pj1215-menu-new-worktree'));
  await tester.ensureVisible(item);
  await tester.pumpAndSettle();
  await tester.tap(item);
  await tester.pumpAndSettle();
  await tester.enterText(
    find.byKey(const ValueKey('pj1215-worktree-name')),
    'arreglar-login',
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('pj1215-worktree-create')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the new worktree offers every bot and starts with the pick', (
    tester,
  ) async {
    final fake = Proj150Source();
    final harness = await proj150Pump(
      tester,
      gateway: Pj1215FakeProjectsGateway.sample(),
      source: fake.source,
    );
    await _createWorktree(tester, 'p_console');

    expect(find.byKey(const ValueKey('proj-new-thread-sheet')), findsOneWidget);
    expect(harness.launched, isEmpty);
    await tester.tap(find.byKey(const ValueKey('proj-new-thread-bot-bob')));
    await tester.pumpAndSettle();

    final request = harness.launched.single;
    expect(request.isNewChat, isTrue);
    expect(request.workspace, endsWith('/arreglar-login'));
    expect(request.profile, 'bob');
  });

  testWidgets('with a single bot the chat just starts', (tester) async {
    final fake = Proj150Source()..bots = const [];
    final harness = await proj150Pump(
      tester,
      gateway: Pj1215FakeProjectsGateway.sample(),
      source: fake.source,
    );
    await _createWorktree(tester, 'p_console');

    expect(find.byKey(const ValueKey('proj-new-thread-sheet')), findsNothing);
    expect(harness.launched.single.workspace, endsWith('/arreglar-login'));
  });
}
