import 'package:flutter_test/flutter_test.dart';

import 'support/a11y_main_screen_harness.dart';

List<String> traversalLabels(WidgetTester tester) => tester.semantics
    .simulatedAccessibilityTraversal()
    .map((node) => node.label)
    .where((label) => label.isNotEmpty)
    .toList();

void expectLabelsInOrder(List<String> labels, List<Pattern> expected) {
  final readingOrder = labels.join('\n');
  var cursor = 0;
  for (final pattern in expected) {
    final next = readingOrder.indexOf(pattern, cursor);
    expect(next, greaterThanOrEqualTo(cursor), reason: readingOrder);
    cursor = next + pattern.toString().length;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(installA11yPlatformMocks);
  tearDown(clearA11yPlatformMocks);

  testWidgets('profiles traversal follows app bar, content, primary action', (
    tester,
  ) async {
    useA11yPhoneView(tester);
    final semantics = tester.ensureSemantics();
    try {
      await pumpA11yProfiles(tester, textScale: 1);
      expectLabelsInOrder(traversalLabels(tester), [
        'profiles',
        'default',
        'release',
        'Create',
      ]);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('chat traversal follows app bar, transcript, composer', (
    tester,
  ) async {
    useA11yPhoneView(tester);
    final semantics = tester.ensureSemantics();
    try {
      await pumpA11yChat(tester, textScale: 1);
      // Tramo 11: the header leads, its title and then its capsule's
      // Vistas; a reply is signed with the profile's name. Carril J
      // (ae85a029): the title is the chat's own, not the profile's. L2
      // (the owner, 04-dic): the title is its own header node, then the
      // connection under it, then Vistas.
      final title = a11ySession().title;
      final labels = traversalLabels(tester);
      expect(labels.first, title, reason: 'the header title leads');
      expectLabelsInOrder(labels, [
        title,
        'Online',
        'Views: Chat',
        'Hermes',
        'The release is ready.',
        'Ask Hermes…',
      ]);
    } finally {
      semantics.dispose();
    }
  });
}
