import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/tokens.dart'
    show HermesSpace, HermesType;
import 'package:hermes_android/core/models/activity_snapshot.dart';
import 'package:hermes_android/core/models/session_activity.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/theme/hermes_tokens.dart' show HermesSize;
import 'package:hermes_android/core/widgets/chat/chat_live_work.dart';
import 'package:hermes_android/core/widgets/chat_status_pill.dart';
import 'package:hermes_android/core/widgets/running_work.dart';
import 'package:hermes_android/core/widgets/subagent_activity_card.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import 'support/inter_font.dart';

Widget _host(Widget child, {Size size = const Size(390, 844)}) => MaterialApp(
  locale: const Locale('es'),
  theme: AppTheme.fromId('dark'),
  localizationsDelegates: const [
    Strings.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  supportedLocales: Strings.supportedLocales,
  home: MediaQuery(
    data: MediaQueryData(size: size),
    child: Scaffold(
      body: Align(
        alignment: Alignment.topCenter,
        child: SizedBox(width: size.width, child: child),
      ),
    ),
  ),
);

/// Finds the painted stadium capsule inside [stop], regardless of whether it
/// is drawn by a [Material] or a [DecoratedBox].
Finder _drawnPillSurface(Finder stop) => find.descendant(
  of: stop,
  matching: find.byWidgetPredicate((widget) {
    if (widget is Material) {
      final color = widget.color;
      return widget.shape is StadiumBorder && color != null && color.a > 0;
    }
    if (widget is DecoratedBox) {
      final decoration = widget.decoration;
      return decoration is ShapeDecoration &&
          decoration.shape is StadiumBorder &&
          (decoration.color?.a ?? 0) > 0;
    }
    return false;
  }),
);

/// Finds the outer painted card box of the first background process row.
Finder _firstCardSurface(Finder row) => find
    .descendant(
      of: find.descendant(
        of: row,
        matching: find.byKey(const ValueKey('running-row-card')),
      ),
      matching: find.byType(DecoratedBox),
    )
    .first;

Future<({int Function() stops, VoidCallback dispose})> _pumpSheetSection(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  bool withStop = true,
}) async {
  await loadInterFont();
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final now = DateTime.utc(2026, 12, 4, 11, 14, 3);
  final started = now.subtract(const Duration(minutes: 11, seconds: 3));
  final live = ChatLiveWork();
  final showSection = ValueNotifier<bool>(false);
  final processes = ValueNotifier<ActivitySnapshot>(
    ActivitySnapshot(
      processes: [
        for (var i = 1; i <= 4; i++)
          SessionActivityProcess(
            id: 'p$i',
            command: 'cd /tmp',
            notifyOnComplete: true,
            startedAt: started,
          ),
      ],
    ),
  );
  var stops = 0;

  await tester.pumpWidget(
    _host(
      SingleChildScrollView(
        child: Column(
          children: [
            SubagentActivityCard(
              activities: const [],
              turnWorking: true,
              capsule: true,
              live: live,
              liveName: 'xPeta',
              clock: () => now,
              onStop: withStop ? () => stops++ : null,
              turnSnapshot: processes.value,
              backgroundSectionBuilder: (context, close) => RunningWork(
                snapshot: processes,
                clock: () => now,
                showSubagents: false,
                title: false,
                actions: RunningWorkActions(stopProcess: (_) {}),
              ),
            ),
            ValueListenableBuilder<bool>(
              valueListenable: showSection,
              builder: (context, show, _) {
                final section = live.section;
                if (!show || section == null) return const SizedBox();
                return section(context, () {});
              },
            ),
          ],
        ),
      ),
      size: size,
    ),
  );
  await tester.pump();
  await tester.pump();
  expect(live.section, isNotNull);
  showSection.value = true;
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));

  return (
    stops: () => stops,
    dispose: () {
      live.dispose();
      showSection.dispose();
      processes.dispose();
    },
  );
}

void main() {
  testWidgets(
    '«Parar todo» se dibuja a 30 dp (como la píldora de estado) con toque de 48 dp',
    (tester) async {
      final rig = await _pumpSheetSection(tester);
      addTearDown(rig.dispose);

      final stop = find.byKey(const ValueKey('delegates-stop'));
      expect(stop, findsOneWidget);

      final surface = _drawnPillSurface(stop);
      expect(surface, findsOneWidget);

      // Drawn height matches ChatStatusPill (30 dp), not a 48 dp slab.
      final drawnRect = tester.getRect(surface);
      expect(
        drawnRect.height,
        ChatStatusPill.capsuleHeight,
        reason: 'El dibujo de «Parar todo» debe medir 30 dp, no 48.',
      );

      // Typography: support step of the scale, in error ink.
      final colors = AppTheme.fromId('dark').hermes;
      final labelFinder = find.descendant(
        of: stop,
        matching: find.text('Parar todo'),
      );
      expect(labelFinder, findsOneWidget);
      final effectiveStyle = DefaultTextStyle.of(tester.element(labelFinder))
          .style
          .merge(tester.widget<Text>(labelFinder).style);
      expect(effectiveStyle.fontSize, HermesType.support.fontSize);
      expect(effectiveStyle.color, colors.error);

      // Touch target stays at least 48x48 and responds in its transparent overhang.
      final tapRect = tester.getRect(stop);
      expect(tapRect.height, greaterThanOrEqualTo(HermesSize.tap));
      expect(tapRect.width, greaterThanOrEqualTo(HermesSize.tap));
      expect(drawnRect.top, greaterThan(tapRect.top));
      expect(drawnRect.bottom, lessThan(tapRect.bottom));

      await tester.tapAt(Offset(tapRect.center.dx, tapRect.top + 2));
      await tester.pump();
      expect(rig.stops(), 1);

      await tester.tapAt(Offset(tapRect.center.dx, tapRect.bottom - 2));
      await tester.pump();
      expect(rig.stops(), 2);

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'la fila del rótulo deja aire (~12 dp) antes de la primera tarjeta y alinea la píldora',
    (tester) async {
      for (final width in const [390.0, 630.0]) {
        final rig = await _pumpSheetSection(tester, size: Size(width, 844));
        try {
          final label = find.byKey(const ValueKey('activity-background-label'));
          final stop = find.byKey(const ValueKey('delegates-stop'));
          final surface = _drawnPillSurface(stop);
          final firstRow = find.byKey(const ValueKey('running-process-p1'));
          final firstCard = _firstCardSurface(firstRow);
          final words = find.descendant(
            of: label,
            matching: find.text('EN SEGUNDO PLANO · 4'),
          );

          expect(label, findsOneWidget);
          expect(surface, findsOneWidget);
          expect(firstRow, findsOneWidget);
          expect(firstCard, findsOneWidget);
          expect(words, findsOneWidget);

          final pillRect = tester.getRect(surface);
          final rowRect = tester.getRect(firstRow);
          final cardRect = tester.getRect(firstCard);
          final labelRect = tester.getRect(label);
          final wordsRect = tester.getRect(words);

          final gapToList = rowRect.top - pillRect.bottom;
          final gapToCard = cardRect.top - pillRect.bottom;

          expect(
            gapToList,
            greaterThanOrEqualTo(HermesSpace.x3),
            reason:
                'width=$width: separación píldora→lista=${gapToList.toStringAsFixed(1)} dp '
                '(píldora→tarjeta=${gapToCard.toStringAsFixed(1)} dp), '
                'debe dejar ~12 dp antes de la lista.',
          );
          expect(
            gapToCard,
            greaterThanOrEqualTo(HermesSpace.x3),
            reason:
                'width=$width: separación píldora→tarjeta=${gapToCard.toStringAsFixed(1)} dp.',
          );
          // Aligned on the label line, without inflating the label row.
          expect(
            (pillRect.center.dy - wordsRect.center.dy).abs(),
            lessThanOrEqualTo(1.0),
          );
          expect(labelRect.height, lessThanOrEqualTo(56.0));
          expect(tester.takeException(), isNull);
        } finally {
          rig.dispose();
          await tester.pumpWidget(const SizedBox());
        }
      }
    },
  );

  testWidgets(
    'sin botón de parar, el rótulo también deja 12 dp antes de la lista',
    (tester) async {
      final rig = await _pumpSheetSection(tester, withStop: false);
      addTearDown(rig.dispose);

      final label = find.byKey(const ValueKey('activity-background-label'));
      final words = find.descendant(
        of: label,
        matching: find.text('EN SEGUNDO PLANO · 4'),
      );
      final firstRow = find.byKey(const ValueKey('running-process-p1'));

      final gap = tester.getRect(firstRow).top - tester.getRect(words).bottom;
      expect(
        gap,
        greaterThanOrEqualTo(HermesSpace.x3),
        reason: 'Sin acciones, el rótulo debe dejar 12 dp antes de la lista.',
      );

      await tester.pumpWidget(const SizedBox());
    },
  );
}
