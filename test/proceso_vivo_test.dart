// el propietario en el Fold (14060): un proceso en segundo plano corría y la píldora
// de abajo decía «5 terminados», y la hoja «Esperando a los agentes ·
// 0 activos». Lo vivo en segundo plano cuenta como activo: la píldora lo
// dice («1 en segundo plano») y solo dice «N terminados» cuando no hay
// nada vivo; la cabecera de la hoja lo suma a «N activos»; y el proceso
// se nombra por su comando legible, no por «for».
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_agents_sheet.dart';
import 'package:hermes_android/core/models/activity_snapshot.dart';
import 'package:hermes_android/core/models/session_activity.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/console_work_pill.dart';
import 'package:hermes_android/core/widgets/running_work.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

Widget _host(Widget child) => MaterialApp(
  locale: const Locale('es'),
  localizationsDelegates: const [
    Strings.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  supportedLocales: Strings.supportedLocales,
  theme: AppTheme.hermesRedDark,
  home: Scaffold(body: Center(child: child)),
);

/// Five agents (or threads) that ended, none alive: what the pill had.
const _ended = ConsoleWorkPillAgents(
  providers: [],
  live: 0,
  total: 5,
  settled: 5,
  turnActive: true,
  latestTurn: true,
);

void main() {
  group('la píldora', () {
    testWidgets('1 proceso vivo y 0 agentes: no dice «terminados», dice '
        '«1 en segundo plano»', (tester) async {
      await tester.pumpWidget(
        _host(const ConsoleWorkPill(agents: _ended, processes: 1)),
      );
      expect(find.textContaining('terminados'), findsNothing);
      expect(find.byKey(const ValueKey('work-pill-background')), findsOne);
      expect(find.text('1 en segundo plano'), findsOneWidget);
    });

    testWidgets('sin nada vivo sigue diciendo «5 terminados»', (tester) async {
      await tester.pumpWidget(_host(const ConsoleWorkPill(agents: _ended)));
      expect(find.text('5 terminados'), findsOneWidget);
      expect(find.byKey(const ValueKey('work-pill-background')), findsNothing);
    });

    testWidgets('con agentes vivos, cuenta los agentes y lo de segundo plano', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const ConsoleWorkPill(
            agents: ConsoleWorkPillAgents(
              providers: [],
              live: 1,
              total: 3,
              settled: 2,
              turnActive: true,
              latestTurn: true,
            ),
            processes: 2,
          ),
        ),
      );
      expect(find.text('1/3'), findsOneWidget);
      expect(find.text('2 en segundo plano'), findsOneWidget);
    });
  });

  group('la cabecera de la hoja', () {
    test('«N activos» suma lo vivo en segundo plano y lo da por en marcha', () {
      const agents = (active: 0, total: 5, working: 0, ended: 5);
      final head = workAgentCountWithBackground(agents, background: 1);
      expect(head.active, 1);
      expect(head.working, 1);
      expect(head.ended, 5);
      expect(head.total, 6);
      // Nada vivo: tal cual.
      expect(workAgentCountWithBackground(agents, background: 0), agents);
    });
  });

  group('el nombre del proceso', () {
    Future<void> pump(WidgetTester tester, String command) async {
      final snapshot = ValueNotifier(
        ActivitySnapshot(
          processes: [
            SessionActivityProcess(
              id: 'p1',
              command: command,
              notifyOnComplete: false,
              startedAt: DateTime(2026, 12, 3, 1),
            ),
          ],
        ),
      );
      addTearDown(snapshot.dispose);
      await tester.pumpWidget(
        _host(
          SingleChildScrollView(
            child: RunningWork(
              snapshot: snapshot,
              title: false,
              showSubagents: false,
              actions: const RunningWorkActions(),
              clock: () => DateTime(2026, 12, 3, 1, 1, 24),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    Text title(WidgetTester tester) => tester.widget<Text>(
      find
          .descendant(
            of: find.byKey(const ValueKey('running-process-p1')),
            matching: find.byType(Text),
          )
          .first,
    );

    testWidgets('un bucle en varias líneas se lee entero, en una línea', (
      tester,
    ) async {
      await pump(tester, 'for f in a b c\ndo\n  echo "\$f"\ndone');
      final name = title(tester);
      expect(name.data, 'for f in a b c; do echo "\$f"; done');
      expect(name.maxLines, 1);
      expect(name.overflow, TextOverflow.ellipsis);
    });

    testWidgets('el envoltorio de la shell no cuenta: su orden sí', (
      tester,
    ) async {
      await pump(tester, "bash -lc 'npm run build && npm test'");
      expect(title(tester).data, 'npm run build && npm test');
    });

    testWidgets('una construcción de shell suelta no es un nombre', (
      tester,
    ) async {
      await pump(tester, 'for');
      // Hoja v58 (a8fec152): sin comando legible, «Proceso N».
      expect(title(tester).data, 'Proceso 1');
      expect(find.text('for'), findsNothing);
    });
  });
}
