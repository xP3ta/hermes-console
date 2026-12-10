// The «Hilos» widget of Home with threads in it (Android integration run,
// 28 Nov): its rows are measured with the app's row styles, which set no
// line height; the tile drew Flutter's red error box instead of the list.
// And the Pixel 9 Pro run of the same day (61.png, 80.png): the rows were
// stretched over the whole cell.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/home/board/home_board_data.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_widgets.dart';
import 'package:hermes_android/core/home/board/home_board_kit.dart';
import 'package:hermes_android/core/home/board/home_board_model.dart';
import 'package:hermes_android/core/home/board/home_board_view.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import '../console_agents/support/fake_console_agents_server.dart';
import '../support/home_board_fixtures.dart';

void main() {
  Work work() =>
      Work.fromJson(FakeConsoleAgentsServer.resultOf('work.get')['work'])!;

  for (final size in HomeWidgetSize.values) {
    testWidgets('a thread is listed, ${size.name}', (tester) async {
      final w = work();
      await pumpHomeTile(
        tester,
        kind: HomeWidgetKind.threads,
        size: size,
        data: homeData(
          threads: HomeThreads(connectionId: 'c1', works: [w]),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.byKey(ValueKey('home-thread-${w.id}')), findsOneWidget);
    });
  }

  /// The real board: «Ahora», Hilos at [size] and Bots under it.
  Future<GlobalKey<HomeBoardViewState>> board(
    WidgetTester tester, {
    required int threads,
    required Size screen,
    HomeWidgetSize size = HomeWidgetSize.large,
    List<String>? changes,
  }) async {
    tester.view.physicalSize = screen;
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final json =
        FakeConsoleAgentsServer.resultOf('work.get')['work']
            as Map<String, dynamic>;
    final key = GlobalKey<HomeBoardViewState>();
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        theme: AppTheme.fromId('console'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        home: Scaffold(
          body: HomeBoardView(
            key: key,
            layout: HomeBoardLayout([
              const HomeWidgetInstance(
                id: 'now',
                kind: HomeWidgetKind.now,
                size: HomeWidgetSize.wide,
              ),
              HomeWidgetInstance(
                id: 'threads',
                kind: HomeWidgetKind.threads,
                size: size,
              ),
              const HomeWidgetInstance(
                id: 'bots',
                kind: HomeWidgetKind.team,
                size: HomeWidgetSize.wide,
              ),
            ]),
            data: homeData(
              bots: homeBots(),
              threads: HomeThreads(
                connectionId: 'c1',
                works: [
                  for (var i = 0; i < threads; i++)
                    Work.fromJson(<String, dynamic>{...json, 'id': 'w$i'})!,
                ],
              ),
            ),
            actions: HomeCalls().actions,
            onChanged: (next) =>
                changes?.add(next.items.map((i) => i.id).join()),
            newId: () => 'new',
            clock: () => homeFixtureNow,
            bottomPadding: 82,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    return key;
  }

  Rect card(WidgetTester tester, String id) => tester.getRect(
    find.descendant(
      of: find.byKey(ValueKey('home-widget-$id')),
      matching: find.byType(HomeCard),
    ),
  );

  /// The Pixel 9 Pro, the open Fold (823 dp: still two columns) and a wide
  /// board of four.
  for (final (screenName, screen, columns) in const [
    ('Pixel 9 Pro', Size(960, 2142), 2),
    ('Fold open', Size(2160, 1856), 2),
    ('wide', Size(2400, 2142), 4),
  ]) {
    for (final (count, size) in const [
      (1, HomeWidgetSize.large),
      (2, HomeWidgetSize.large),
      (3, HomeWidgetSize.large),
      (1, HomeWidgetSize.wide),
    ]) {
      testWidgets('compact rows and a card of their height: $screenName, '
          '$count, ${size.name}', (tester) async {
        final key = await board(
          tester,
          threads: count,
          screen: screen,
          size: size,
        );
        expect(tester.takeException(), isNull);
        final geometry = key.currentState!.geometry!;
        expect(geometry.columns, columns);
        final rows = [
          for (var i = 0; i < count; i++)
            tester.getRect(find.byKey(ValueKey('home-thread-w$i'))),
        ];
        expect(find.byType(WorkRow), findsNWidgets(count));
        for (final (i, row) in rows.indexed) {
          expect(row.height, lessThanOrEqualTo(60));
          if (i > 0) expect(row.top, closeTo(rows[i - 1].bottom, 1));
        }
        final threads = card(tester, 'threads');
        final cell = geometry.rect('threads')!;
        expect(threads.height, lessThan(cell.height));
        // Nothing but the card's own padding under the last row.
        expect(
          threads.bottom - rows.last.bottom,
          inInclusiveRange(0, HomeCard.contentPadding.bottom + 1),
        );
        // The card under it moved up to it; no card lies over another.
        final under = geometry.plan.slotOf('bots')!;
        if (under.col == geometry.plan.slotOf('threads')!.col) {
          expect(
            card(tester, 'bots').top,
            closeTo(threads.bottom + HomeBoardMetrics.gap, 0.5),
          );
        }
        expect(card(tester, 'now').overlaps(threads), isFalse);
        expect(card(tester, 'bots').overlaps(threads), isFalse);

        // The editor shows the whole cell, to drag and resize it.
        key.currentState!.setEditing(true);
        // One frame starts the cards moving, the next one lands them.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        // (The edit bar takes some height, so the cells are measured again.)
        expect(
          tester
              .getSize(
                find.descendant(
                  of: find.byKey(const ValueKey('home-widget-threads')),
                  matching: find.byType(HomeCard),
                ),
              )
              .height,
          closeTo(key.currentState!.geometry!.rect('threads')!.height, 0.5),
        );
        expect(tester.takeException(), isNull);
        key.currentState!.setEditing(false);
        // One frame starts the cards moving, the next one lands them.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(card(tester, 'threads').height, closeTo(threads.height, 0.5));
      });
    }
  }

  for (final (name, by, order) in const [
    ('a nudge down keeps the order', Offset(0, 30), null),
    ('dragged up it swaps', Offset(0, -80), 'nowbotsthreads'),
  ]) {
    testWidgets('a card that moved up is lifted from where it is: $name', (
      tester,
    ) async {
      final changes = <String>[];
      final key = await board(
        tester,
        threads: 2,
        screen: const Size(960, 2142),
        changes: changes,
      );
      final from = card(tester, 'bots').center;
      final gesture = await tester.startGesture(from);
      await tester.pump(
        HomeBoardMotion.hold + const Duration(milliseconds: 20),
      );
      expect(key.currentState!.editing, isTrue);
      for (var step = 1; step <= 5; step++) {
        await gesture.moveTo(from + by * (step / 5));
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 400));
      // The edit bar may move the board; the card stays with the finger.
      expect(card(tester, 'bots').inflate(2).contains(from + by), isTrue);
      await gesture.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(changes, order == null ? isEmpty : [order]);
      expect(tester.takeException(), isNull);
      key.currentState!.setEditing(false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    });
  }

  test('a card moves up only by what every column above it left', () {
    HomeWidgetInstance w(String id, HomeWidgetSize size) =>
        HomeWidgetInstance(id: id, kind: HomeWidgetKind.now, size: size);
    // Two columns: «a» short, «b» and «c» side by side under it, «d» under
    // both.
    final plan = HomeBoardPlan.of([
      w('a', HomeWidgetSize.wide),
      w('b', HomeWidgetSize.small),
      w('c', HomeWidgetSize.small),
      w('d', HomeWidgetSize.wide),
    ], 3);
    final geometry = HomeBoardGeometry(
      plan: plan,
      rowHeight: 100,
      cellWidth: 100,
    );
    double top(Map<String, double> shorter, String id) => geometry
        .compacted(shorter)[plan.placed.indexWhere((i) => i.id == id)]
        .top;
    for (final id in ['b', 'c', 'd']) {
      expect(top({'a': 60}, id), geometry.rect(id)!.top - 40, reason: id);
    }
    // Only one of the two above «d» is short: it stays.
    expect(top({'b': 60}, 'd'), geometry.rect('d')!.top);
    expect(top({'b': 60}, 'c'), geometry.rect('c')!.top);
  });

  testWidgets('large text still measures the rows', (tester) async {
    final w = work();
    await pumpHomeTile(
      tester,
      kind: HomeWidgetKind.threads,
      size: HomeWidgetSize.large,
      textScale: 1.6,
      data: homeData(
        threads: HomeThreads(connectionId: 'c1', works: [w]),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.byKey(ValueKey('home-thread-${w.id}')), findsOneWidget);
  });
}
