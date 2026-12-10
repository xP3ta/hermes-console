// Audit R3 (v28 «Deslizar como un chicle»): a row slides and reveals its
// action; past 96 letting go acts, anywhere else nothing does, and it comes
// back on a spring (k 170). Nothing is removed by a drag. the owner (Fold, video
// of 07-dic): the stretched drop with its ragged edge and the spring that
// overshot looked broken; the action is a round button whole inside the
// gap and the spring is critically damped.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/gum_swipe.dart';

final _row = find.text('Arreglar el botón enviar');
final _drop = find.byKey(const ValueKey('gum-swipe-drop'));

Future<List<String>> _pump(
  WidgetTester tester, {
  bool reduceMotion = false,
}) async {
  final done = <String>[];
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.fromId('console'),
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 360,
            height: 72,
            child: GumSwipe(
              reduceMotion: reduceMotion,
              toEnd: GumSwipeAction(
                icon: Icons.push_pin,
                label: 'Fijar',
                onTriggered: () => done.add('pin'),
              ),
              toStart: GumSwipeAction(
                icon: Icons.tune,
                label: 'Gestionar',
                onTriggered: () => done.add('manage'),
              ),
              child: InkWell(
                onLongPress: () => done.add('long'),
                child: const Align(
                  alignment: Alignment.centerLeft,
                  child: Text('Arreglar el botón enviar'),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  return done;
}

double _offset(WidgetTester tester) => tester
    .widget<Transform>(
      find.ancestor(of: _row, matching: find.byType(Transform)).first,
    )
    .transform
    .getTranslation()
    .x;

void main() {
  testWidgets('a short drag shows the drop and comes back, acting on '
      'nothing', (tester) async {
    final done = await _pump(tester);
    final gesture = await tester.startGesture(tester.getCenter(_row));
    await gesture.moveBy(const Offset(20, 0));
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump();
    expect(_drop, findsOneWidget);
    expect(_offset(tester), greaterThan(30));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(_offset(tester), 0);
    expect(_drop, findsNothing);
    expect(done, isEmpty);
  });

  testWidgets('past 96 to the end it pins; to the start it opens the menu', (
    tester,
  ) async {
    final done = await _pump(tester);
    await tester.drag(_row, const Offset(200, 0));
    await tester.pumpAndSettle();
    expect(done, ['pin']);
    // It never leaves: back in its place.
    expect(_offset(tester), 0);
    expect(_row, findsOneWidget);
    await tester.drag(_row, const Offset(-200, 0));
    await tester.pumpAndSettle();
    expect(done, ['pin', 'manage']);
  });

  testWidgets('it comes back on v28\'s stiffness, critically damped, and '
      'settles', (tester) async {
    expect(GumSwipe.spring.stiffness, 170);
    // Critically damped: c = 2·√(k·m), no overshoot.
    expect(
      GumSwipe.spring.damping,
      moreOrLessEquals(2 * 13.0384, epsilon: 0.01),
    );
    expect(GumSwipe.threshold, 96);
    await _pump(tester);
    final gesture = await tester.startGesture(tester.getCenter(_row));
    await gesture.moveBy(const Offset(20, 0));
    await gesture.moveBy(const Offset(60, 0));
    await gesture.up();
    // Still on its way back a frame later.
    await tester.pump(const Duration(milliseconds: 16));
    expect(_offset(tester), greaterThan(0));
    await tester.pumpAndSettle();
    expect(_offset(tester), 0);
  });

  // el propietario (Fold, vídeo del 07-dic): al soltar, la fila volvía con un salto:
  // el muelle pasaba de largo y, al cruzar su sitio, asomaba la acción del
  // otro lado. Ahora vuelve sin pasarse, también tras un gesto rápido.
  for (final (name, move) in const [
    ('past the threshold to the start', Offset(-200, 0)),
    ('short of it to the end', Offset(70, 0)),
  ]) {
    testWidgets('$name: it comes back without overshooting and never shows '
        'the other side\'s action', (tester) async {
      await _pump(tester);
      final side = move.dx.sign;
      final gesture = await tester.startGesture(tester.getCenter(_row));
      for (var i = 0; i < 10; i++) {
        await gesture.moveBy(move / 10);
        await tester.pump(const Duration(milliseconds: 8));
      }
      await gesture.up();
      final wrong = side < 0 ? Icons.push_pin : Icons.tune;
      for (var i = 0; i < 90; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        final dx = _offset(tester);
        expect(dx * side, greaterThanOrEqualTo(0), reason: 'frame $i: $dx');
        expect(find.byIcon(wrong), findsNothing, reason: 'frame $i');
      }
      expect(_offset(tester), 0);
    });
  }

  testWidgets('flung back towards home, it eases into its place: no stop '
      'dead at home, never past it', (tester) async {
    await _pump(tester);
    final gesture = await tester.startGesture(tester.getCenter(_row));
    await gesture.moveBy(const Offset(20, 0)); // the drag's slop
    for (var i = 0; i < 8; i++) {
      await gesture.moveBy(const Offset(10, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    // A fast flick back towards home, then let go mid-way.
    for (var i = 0; i < 4; i++) {
      await gesture.moveBy(const Offset(-12, 0));
      await tester.pump(const Duration(milliseconds: 4));
    }
    await gesture.up();
    var last = _offset(tester);
    expect(last, greaterThan(0));
    for (var i = 0; i < 90; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final dx = _offset(tester);
      expect(dx, greaterThanOrEqualTo(0), reason: 'frame $i: past home');
      if (dx == 0 && last > 0) {
        // Arrived: the last step in was a small one, not a slam.
        expect(last, lessThan(1.5), reason: 'frame $i: stopped dead at $last');
      }
      last = dx;
    }
    expect(_offset(tester), 0);
  });

  testWidgets('the action is drawn whole inside the gap the row leaves, '
      'never cut by the edge', (tester) async {
    await _pump(tester);
    final row = tester.getRect(find.byType(GumSwipe));
    final gesture = await tester.startGesture(tester.getCenter(_row));
    await gesture.moveBy(const Offset(20, 0)); // the drag's slop
    var dx = 0.0;
    for (var i = 0; i < 30; i++) {
      await gesture.moveBy(const Offset(4, 0));
      await tester.pump();
      dx = _offset(tester);
      final gap = Rect.fromLTRB(row.left, row.top, row.left + dx, row.bottom);
      for (final key in const ['gum-swipe-drop', 'gum-swipe-icon']) {
        final found = find.byKey(ValueKey(key));
        if (found.evaluate().isEmpty) continue;
        final box = tester.getRect(found);
        expect(
          box.left >= gap.left - 0.5 && box.right <= gap.right + 0.5,
          isTrue,
          reason: '$key $box outside the gap $gap',
        );
      }
    }
    // Far enough, it is there, whole.
    expect(dx, greaterThan(GumSwipe.threshold));
    expect(_drop, findsOneWidget);
    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('reduced motion: back at once', (tester) async {
    await _pump(tester, reduceMotion: true);
    final gesture = await tester.startGesture(tester.getCenter(_row));
    await gesture.moveBy(const Offset(20, 0));
    await gesture.moveBy(const Offset(60, 0));
    await gesture.up();
    await tester.pump();
    expect(_offset(tester), 0);
  });

  testWidgets('the button grows with the gap, from nothing to whole', (
    tester,
  ) async {
    expect(revealedActionScale(4), 0);
    expect(revealedActionScale(40), greaterThan(revealedActionScale(24)));
    expect(
      revealedActionScale(GumSwipe.buttonSize + 2 * GumSwipe.buttonMargin),
      1,
    );
    expect(revealedActionScale(400), 1);
  });

  testWidgets('a long press still reaches the row; TalkBack has both '
      'actions', (tester) async {
    final handle = tester.ensureSemantics();
    final done = await _pump(tester);
    await tester.longPress(_row);
    await tester.pumpAndSettle();
    expect(done, ['long']);
    final data = tester
        .getSemantics(find.byKey(const ValueKey('gum-swipe')))
        .getSemanticsData();
    expect(data.customSemanticsActionIds, hasLength(2));
    handle.dispose();
  });
}
