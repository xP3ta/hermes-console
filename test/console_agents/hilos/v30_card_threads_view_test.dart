// v34 («Una sola línea "N hilos"», 03.png; T3 real-04-lista): the threads
// line of a chat's card. One line, never opened, no agents' marks; a dashed
// circle and the time while one works, a dot when one asks or failed, the
// count alone when all ended. It keeps to one line in the 300 px list
// beside a chat.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_card_threads.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_clock.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_widgets.dart'
    show AgentMark;
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import '../support/fake_console_agents_server.dart';

const _clean = {
  'files': 0,
  'additions': 0,
  'deletions': 0,
  'dirty': 0,
  'ahead': 0,
};

Work _work(String id, {String state = 'running', String? need}) {
  final json =
      FakeConsoleAgentsServer.resultOf('work.get')['work']
          as Map<String, dynamic>;
  json['id'] = 'wrk_${id.padRight(22, 'A')}';
  json['title'] = 'Hilo $id';
  json['state'] = state;
  json['attention'] = need == null ? null : {'kind': need};
  // Finished and saved: «terminado», not «sin guardar».
  if (state == 'done') json['changes'] = _clean;
  return Work.fromJson(json)!;
}

Future<void> _pump(
  WidgetTester tester,
  List<Work> works, {
  double width = 360,
  bool muted = false,
  String locale = 'es',
}) => tester.pumpWidget(
  MaterialApp(
    locale: Locale(locale),
    theme: AppTheme.fromId('console'),
    localizationsDelegates: Strings.localizationsDelegates,
    supportedLocales: Strings.supportedLocales,
    home: Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: width,
          child: WorkCardThreads(
            summary: workCardSummary(works)!,
            muted: muted,
          ),
        ),
      ),
    ),
  ),
);

Finder _count() => find.byWidgetPredicate(
  (w) =>
      w.key is ValueKey<String> &&
      (w.key! as ValueKey<String>).value.startsWith('work-card-count-text-'),
);

const _working = ValueKey('work-card-working');
const _dot = ValueKey('work-card-dot');

void main() {
  tearDown(() => debugWorkNow = DateTime.now);

  final states = <String, (List<Work>, String, Key?)>{
    'one working': ([_work('a')], '1 hilo · trabajando', _working),
    'several, some finished': (
      [_work('a'), _work('b', state: 'done'), _work('c', state: 'done')],
      '3 hilos · trabajando',
      _working,
    ),
    'with an error': ([_work('a', state: 'failed')], '1 hilo · falló', _dot),
    'an approval waits': (
      [_work('a', need: 'approval')],
      '1 hilo · pide aprobación',
      _dot,
    ),
    'every one finished': (
      [_work('a', state: 'done'), _work('b', state: 'done')],
      '2 hilos',
      null,
    ),
  };

  for (final MapEntry(key: name, value: (works, text, mark))
      in states.entries) {
    testWidgets('$name: «$text», one line that never opens', (tester) async {
      // Before every stage started: no time to tell.
      debugWorkNow = () => DateTime.fromMillisecondsSinceEpoch(0);
      await _pump(tester, works);
      expect(tester.widget<Text>(_count()).data, startsWith(text));
      for (final key in [_working, _dot]) {
        expect(find.byKey(key), key == mark ? findsOne : findsNothing);
      }
      // No agents' marks, no chip to open, no line per thread.
      expect(find.byType(AgentMark), findsNothing);
      expect(find.byType(InkWell), findsNothing);
      for (final work in works) {
        expect(
          find.byKey(ValueKey('work-card-thread-${work.id}')),
          findsNothing,
        );
      }
    });
  }

  testWidgets('while one works its time goes on, in the line alone', (
    tester,
  ) async {
    final work = _work('a');
    final first = work.stages
        .map((stage) => stage.startedAt)
        .whereType<double>()
        .reduce((a, b) => a < b ? a : b);
    var now = DateTime.fromMillisecondsSinceEpoch(
      ((first + 35) * 1000).round(),
    );
    debugWorkNow = () => now;
    await _pump(tester, [work]);
    expect(tester.widget<Text>(_count()).data, '1 hilo · trabajando 35 s');
    now = now.add(const Duration(minutes: 3));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.widget<Text>(_count()).data, '1 hilo · trabajando 3 min');
    expect(find.byType(WorkClock), findsOneWidget);
  });

  testWidgets('ended threads tick no clock', (tester) async {
    await _pump(tester, [_work('a', state: 'done')]);
    expect(find.byType(WorkClock), findsNothing);
  });

  testWidgets('an archived chat\'s card is muted, its threads still there', (
    tester,
  ) async {
    await _pump(tester, [_work('a', state: 'done')], muted: true);
    final colors = Theme.of(tester.element(_count())).hermes;
    // Muted read-only text: the tertiary ink, never the disabled one
    // (rt1215).
    expect(tester.widget<Text>(_count()).style?.color, colors.textTertiary);
    expect(colors.textTertiary, isNot(colors.textSecondary));
    expect(tester.widget<Text>(_count()).data, '1 hilo');
  });

  for (final locale in ['es', 'en']) {
    testWidgets('the line keeps to one line in a 300 px list ($locale)', (
      tester,
    ) async {
      // The list beside a chat is 300 px; the card's text column is less.
      await _pump(
        tester,
        [_work('a'), _work('b', need: 'approval'), _work('c')],
        width: 300 - 2 * 16 - 36 - 12,
        locale: locale,
      );
      expect(tester.takeException(), isNull);
      final text = tester.widget<Text>(_count());
      expect(text.maxLines, 1);
      expect(text.softWrap, isFalse);
      final line = tester.getSize(_count()).height;
      final style = DefaultTextStyle.of(
        tester.element(_count()),
      ).style.merge(text.style);
      expect(line, lessThan(style.fontSize! * 2));
    });
  }
}
