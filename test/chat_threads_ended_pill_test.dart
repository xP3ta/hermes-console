// The one pill over Hermes' chat input with only ended threads (v30): it
// stays, says «N terminados» and a tap opens «Agentes» through the band's
// opener; with none ended, or all of them removed, there is no pill. With
// threads at work it looks as it did («activos/total»). With agents of the
// chat's own in the pill, the ended threads are not counted twice.
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/subagent_activity.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/chat_live_work.dart';
import 'package:hermes_android/core/widgets/subagent_activity_card.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import 'support/inter_font.dart';

final _pill = find.byKey(const ValueKey('work-pill'));

Widget _host(Widget child) => MaterialApp(
  locale: const Locale('es'),
  theme: AppTheme.fromId('dark'),
  localizationsDelegates: const [
    Strings.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  supportedLocales: Strings.supportedLocales,
  home: Scaffold(body: SafeArea(child: child)),
);

/// One agent of the chat's own turn, in [phase].
SubagentActivity _own(SubagentActivityPhase phase) => SubagentActivity(
  key: SubagentActivityKey(
    scope: SubagentActivityScope(
      connectionId: 'conn-ended',
      parentSessionId: 'chat-ended',
      runtimeSessionId: 'runtime-ended',
      turnEpoch: 1,
    ),
    identityKind: SubagentIdentityKind.subagent,
    stableId: 'own-child',
  ),
  source: SubagentActivitySource.native,
  phase: phase,
  subagentId: 'own-child',
  details: const SubagentActivityDetails(goalPreview: 'Revisar el proyecto'),
);

/// The chat's card with [activities] of its own (none by default), its band
/// telling [threads]; the count of times the band's opener was asked.
Future<ValueNotifier<int>> _pump(
  WidgetTester tester,
  ChatThreadsCount threads, {
  List<SubagentActivity> activities = const [],
}) async {
  final live = ChatLiveWork();
  addTearDown(live.dispose);
  final opened = ValueNotifier(0);
  addTearDown(opened.dispose);
  live.attachThreadsOpener((anchor) {
    opened.value++;
    return true;
  });
  live.publishThreads(threads);
  await tester.pumpWidget(
    _host(
      SubagentActivityCard(
        activities: activities,
        turnWorking: false,
        capsule: true,
        live: live,
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return opened;
}

void main() {
  setUpAll(loadInterFont);

  testWidgets('only ended threads: the pill stays, says «2 terminados» '
      'and a tap opens «Agentes»', (tester) async {
    final semantics = tester.ensureSemantics();
    final opened = await _pump(
      tester,
      const ChatThreadsCount(total: 2, ended: 2),
    );
    expect(_pill.hitTestable(), findsOneWidget);
    expect(
      find.descendant(of: _pill, matching: find.text('2 terminados')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('work-pill-status')), findsNothing);
    // A screen reader hears what it shows, and that it can be tapped.
    expect(find.bySemanticsLabel(RegExp('2 terminados')), findsOneWidget);
    expect(
      tester.getSemantics(_pill),
      isSemantics(isButton: true, hasTapAction: true),
    );
    await tester.tap(_pill);
    await tester.pump();
    expect(opened.value, 1);
    semantics.dispose();
  });

  testWidgets('no thread ended nor active: no pill', (tester) async {
    await _pump(tester, ChatThreadsCount.none);
    expect(_pill, findsNothing);
  });

  testWidgets('every ended thread removed from «Terminados»: no pill', (
    tester,
  ) async {
    // What the band tells once they are hidden: two threads, none at work
    // and nothing ended that still counts.
    await _pump(tester, const ChatThreadsCount(total: 2, ended: 0));
    expect(_pill, findsNothing);
  });

  testWidgets('with a thread at work it looks as before: «1/2», '
      'working', (tester) async {
    await _pump(
      tester,
      const ChatThreadsCount(
        active: 1,
        total: 2,
        working: 1,
        ended: 1,
        agents: ['claude'],
      ),
    );
    expect(_pill.hitTestable(), findsOneWidget);
    expect(
      find.descendant(of: _pill, matching: find.text('1/2')),
      findsOneWidget,
    );
    expect(find.textContaining('terminado'), findsNothing);
    // v34 (T3): the work is said in the chat, never «Trabajando» here.
    expect(find.byKey(const ValueKey('work-pill-status')), findsNothing);
  });

  for (final (phase, own) in [
    (SubagentActivityPhase.completed, '1 terminado'),
    (SubagentActivityPhase.running, '1/1'),
  ]) {
    testWidgets('the chat\'s own agents ($own) and only ended threads: its '
        'segment once, the threads\' never added', (tester) async {
      final semantics = tester.ensureSemantics();
      await _pump(
        tester,
        const ChatThreadsCount(total: 2, ended: 2),
        activities: [_own(phase)],
      );
      expect(_pill, findsOneWidget);
      final agents = find.byKey(const ValueKey('work-pill-agents'));
      expect(agents, findsOneWidget);
      expect(
        find.descendant(of: agents, matching: find.text(own)),
        findsOneWidget,
      );
      expect(find.textContaining('2 terminados'), findsNothing);
      expect(find.textContaining('3 terminados'), findsNothing);
      final label = tester.getSemantics(_pill).label;
      expect(label, isNot(contains('2 terminados')));
      expect(label, isNot(contains('3 terminados')));
      semantics.dispose();
    });
  }
}
