// The way to the end beside the capsule (v34, T3
// floating-working-control.tsx:336-395, 554-564): a circle with the
// capsule's ground, 16 dp from it, or alone and centred with no capsule.
// Ronda 1 (the owner, captura 02): capsule and circle 32 dp as in 1.4.4
// (8f87e2c2e), the circle's target still 48.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_pill.dart'
    show workPillChip;
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/console_capsule.dart';
import 'package:hermes_android/core/widgets/chat/console_work_pill.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

final _arrow = find.byKey(const ValueKey('console-scroll-to-end'));
final _pill = find.byKey(const ValueKey('work-pill'));

Widget _host(Widget child) => MaterialApp(
  locale: const Locale('es'),
  theme: AppTheme.fromId('dark'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  home: Scaffold(body: child),
);

const _agents = ConsoleWorkPillAgents(
  providers: [],
  live: 2,
  total: 4,
  settled: 2,
  turnActive: true,
  latestTurn: true,
);

/// A chat: the capsule (if [capsule]) over the bottom, the lone arrow
/// laid where it would ride.
Widget _chat(ValueNotifier<bool> away, VoidCallback onTap, bool capsule) =>
    _host(
      ConsoleScrollToEndScope(
        away: away,
        onTap: onTap,
        child: Stack(
          children: [
            Positioned(
              left: 0,
              right: 0,
              bottom: 100,
              child: Center(
                child: capsule
                    ? const ConsoleWorkPill(agents: _agents, queued: 1)
                    : const SizedBox.shrink(),
              ),
            ),
            const Positioned(
              left: 0,
              right: 0,
              bottom: 102,
              child: ConsoleLoneScrollToEnd(),
            ),
          ],
        ),
      ),
    );

void main() {
  testWidgets('at the end: no arrow', (tester) async {
    final away = ValueNotifier(false);
    addTearDown(away.dispose);
    await tester.pumpWidget(_chat(away, () {}, true));
    await tester.pump();
    expect(_pill, findsOneWidget);
    expect(_arrow, findsNothing);
  });

  testWidgets('away with a capsule: one 32 dp circle, 16 dp from it, with '
      'its ground, centred on it, the pair centred (:345, :362)', (
    tester,
  ) async {
    final away = ValueNotifier(false);
    addTearDown(away.dispose);
    var taps = 0;
    await tester.pumpWidget(_chat(away, () => taps++, true));
    await tester.pump();
    away.value = true;
    await tester.pump();
    await tester.pump();
    expect(_arrow, findsOneWidget);
    final pill = tester.getRect(_pill);
    final arrow = tester.getRect(_arrow);
    expect(pill.height, 32);
    expect(arrow.size, const Size(32, 32));
    expect(arrow.left - pill.right, closeTo(16, 0.5));
    expect(arrow.center.dy, closeTo(pill.center.dy, 0.5));
    final width = tester.getSize(find.byType(Scaffold)).width;
    // The pair is centred by its layout: the capsule and the arrow's 48 dp
    // target (8 dp past the circle).
    final target = tester.getRect(
      find.ancestor(of: _arrow, matching: find.byType(GestureDetector)).first,
    );
    expect((pill.left + target.right) / 2, closeTo(width / 2, 0.5));
    final ground = tester.widget<Container>(_arrow).decoration!;
    final capsule = tester.widget<Container>(_pill).decoration!;
    expect(ground, capsule);
    await tester.tap(_arrow);
    expect(taps, 1);
  });

  testWidgets('away with no capsule: the arrow alone, centred', (tester) async {
    final away = ValueNotifier(true);
    addTearDown(away.dispose);
    await tester.pumpWidget(_chat(away, () {}, false));
    await tester.pump();
    expect(_arrow, findsOneWidget);
    final width = tester.getSize(find.byType(Scaffold)).width;
    expect(tester.getCenter(_arrow).dx, closeTo(width / 2, 0.5));
    expect(tester.getSize(_arrow), const Size(32, 32));
    // The touch is every control's 48 around the circle.
    final target = find.ancestor(
      of: _arrow,
      matching: find.byType(GestureDetector),
    );
    expect(tester.getSize(target.first), const Size(48, 48));
  });

  testWidgets('said to a screen reader as a button to the end', (tester) async {
    final handle = tester.ensureSemantics();
    final away = ValueNotifier(true);
    addTearDown(away.dispose);
    await tester.pumpWidget(_chat(away, () {}, false));
    await tester.pump();
    expect(
      tester.getSemantics(_arrow),
      matchesSemantics(
        label: 'Ir al final de la conversación',
        isButton: true,
        hasTapAction: true,
      ),
    );
    handle.dispose();
  });

  testWidgets('the thread\'s pill: the same 32 dp capsule, no dot, the '
      'arrow beside it', (tester) async {
    final away = ValueNotifier(true);
    addTearDown(away.dispose);
    final face = GlobalKey();
    await tester.pumpWidget(
      _host(
        ConsoleScrollToEndScope(
          away: away,
          onTap: () {},
          child: Stack(
            children: [
              Positioned(
                left: 0,
                right: 0,
                bottom: 100,
                child: Builder(
                  builder: (context) => workPillChip(
                    context,
                    active: 2,
                    total: 4,
                    working: true,
                    faceKey: face,
                    onTap: () {},
                  ),
                ),
              ),
              const Positioned(
                left: 0,
                right: 0,
                bottom: 102,
                child: ConsoleLoneScrollToEnd(),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    final chip = tester.getRect(find.byKey(face));
    expect(chip.height, ConsoleCapsule.height);
    expect(find.text('2/4'), findsOneWidget);
    final text = tester.widget<Text>(find.text('2/4')).style!;
    expect(text.fontSize, 12);
    expect(text.fontWeight, FontWeight.w500);
    expect(_arrow, findsOneWidget);
    final arrow = tester.getRect(_arrow);
    expect(arrow.left - chip.right, closeTo(16, 0.5));
    expect(arrow.center.dy, closeTo(chip.center.dy, 0.5));
  });

  group('away from the end', () {
    testWidgets('more than 100 dp from the newest row', (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final away = ScrollAwayFromEnd(controller);
      addTearDown(away.dispose);
      await tester.pumpWidget(
        _host(
          ListView(
            controller: controller,
            children: [for (var i = 0; i < 50; i++) const SizedBox(height: 50)],
          ),
        ),
      );
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pump();
      expect(away.value, isFalse);
      controller.jumpTo(controller.position.maxScrollExtent - 150);
      await tester.pump();
      expect(away.value, isTrue);
      controller.jumpTo(controller.position.maxScrollExtent - 50);
      await tester.pump();
      expect(away.value, isFalse);
    });

    testWidgets('a reversed list counts from its start', (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final away = ScrollAwayFromEnd(controller);
      addTearDown(away.dispose);
      await tester.pumpWidget(
        _host(
          ListView(
            reverse: true,
            controller: controller,
            children: [for (var i = 0; i < 50; i++) const SizedBox(height: 50)],
          ),
        ),
      );
      controller.jumpTo(150);
      await tester.pump();
      expect(away.value, isTrue);
      controller.jumpTo(0);
      await tester.pump();
      expect(away.value, isFalse);
    });
  });
}
