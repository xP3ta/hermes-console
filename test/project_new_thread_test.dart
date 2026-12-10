// «Hilo nuevo» in a project starts the chat in the project's folder (ccode
// `createThread`: cwd + cwd_explicit; Desktop `goToProject(id,
// {newSession})`). v57: the list is the active bot's, so «+» starts with
// that bot and asks nothing, even when the Hermes has several bots.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/pj1215_fake_projects_gateway.dart';
import 'support/proj150_all_bots_support.dart';

void main() {
  testWidgets('«+» starts with the active bot, no sheet, with several bots', (
    tester,
  ) async {
    final fake = Proj150Source();
    expect(fake.bots.length, greaterThan(1));
    final harness = await proj150Pump(
      tester,
      gateway: Pj1215FakeProjectsGateway.sample(),
      source: fake.source,
    );
    await tester.tap(find.byKey(const ValueKey('pj1215-card-p_console')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('pj1215-detail-new-chat')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('proj-new-thread-sheet')), findsNothing);
    final request = harness.launched.single;
    expect(request.isNewChat, isTrue);
    expect(request.workspace, '/home/demo/code/hermes-console');
    expect(request.profile, 'default');
  });
}
