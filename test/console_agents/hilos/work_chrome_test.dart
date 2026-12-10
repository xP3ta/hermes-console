// The one format of the second-level screens (owner, 29 nov): one-line
// header, one segmented control at the pane scale, chips that never leave
// the screen.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_chrome.dart';
import 'package:hermes_android/core/design/tokens.dart';
import 'package:hermes_android/core/widgets/hermes_premium_ui.dart'
    show HermesSegment;

import '../support/work_fake_client.dart' show workApp;

void main() {
  testWidgets('one header line; chips scroll instead of overflowing; one '
      'segmented at the pane scale', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    String? picked;
    await tester.pumpWidget(
      workApp(
        WorkSubpage(
          title: 'Continuar algo de fuera',
          children: [
            WorkSegmented<int>(
              value: 0,
              onChanged: (_) {},
              segments: const [
                HermesSegment(value: 0, label: 'Cambios'),
                HermesSegment(value: 1, label: 'PR'),
                HermesSegment(value: 2, label: 'Issues'),
              ],
            ),
            WorkChips<String>(
              selected: 'a',
              onSelected: (value) => picked = value,
              chips: [
                for (final id in ['a', 'b', 'c', 'd', 'e'])
                  WorkChip(
                    value: id,
                    label: 'Una etiqueta bastante larga $id',
                    key: ValueKey('chip-$id'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    final title = tester.widget<Text>(find.text('Continuar algo de fuera'));
    expect(title.maxLines, 1);
    // One segmented, each segment at the touch minimum and no taller.
    final segment = tester.getSize(find.text('Cambios').first);
    expect(segment.height, lessThan(HermesPaneScale.segment));
    final bar = tester.getRect(
      find.ancestor(
        of: find.text('PR'),
        matching: find.byType(WorkSegmented<int>),
      ),
    );
    expect(bar.height, lessThanOrEqualTo(HermesSpace.tap + HermesSpace.x2));
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('chip-e')),
      100,
      scrollable: find.descendant(
        of: find.byType(WorkChips<String>),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.ensureVisible(find.byKey(const ValueKey('chip-e')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chip-e')));
    await tester.pump();
    expect(picked, 'e');
  });

  testWidgets('chips: the theme\'s family, and 48 dp targets at 160 % text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      workApp(
        WorkSubpage(
          title: 'Filtros',
          children: [
            WorkChips<int>(
              selected: 0,
              onSelected: (_) {},
              chips: const [
                WorkChip(value: 0, label: 'Todas'),
                WorkChip(value: 1, label: 'Claude Code'),
                WorkChip(value: 2, label: 'Codex'),
              ],
            ),
          ],
        ),
        textScale: 1.6,
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    final context = tester.element(find.text('Todas'));
    final family = Theme.of(context).textTheme.labelLarge?.fontFamily;
    expect(family, isNotNull);
    expect(tester.widget<Text>(find.text('Todas')).style?.fontFamily, family);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    semantics.dispose();
  });
}
