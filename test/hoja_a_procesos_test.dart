// Hoja A (el propietario, v41, columna A): en la hoja de «Trabajando · N activos» cada
// proceso en segundo plano es una tarjeta como las de los agentes: icono en
// su baldosa, el nombre en UNA línea con elipsis, «tiempo · avisa al
// terminar» y un círculo ■ rojo en vez del botón «Detener». Mismas
// tipografías que hoy: nada gigante.
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/models/activity_snapshot.dart';
import 'package:hermes_android/core/models/session_activity.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/running_work.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

final DateTime _t0 = DateTime(2026, 10, 12, 9);

Finder _key(String name) => find.byKey(ValueKey(name));

Future<List<String>> _pump(WidgetTester tester) async {
  final stopped = <String>[];
  final notifier = ValueNotifier(
    ActivitySnapshot(
      processes: [
        SessionActivityProcess(
          id: 'p1',
          command:
              'python3 supervise_work.py --watch --interval 30 --retries 5 '
              '--log /var/log/hermes/supervise_work.log',
          notifyOnComplete: true,
          startedAt: _t0,
        ),
      ],
    ),
  );
  addTearDown(notifier.dispose);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('es'),
      localizationsDelegates: const [
        Strings.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: Strings.supportedLocales,
      theme: AppTheme.hermesRedDark,
      home: Scaffold(
        body: SingleChildScrollView(
          child: RunningWork(
            snapshot: notifier,
            actions: RunningWorkActions(
              stopProcess: (process) => stopped.add(process.id),
            ),
            title: false,
            showSubagents: false,
            clock: () => _t0.add(const Duration(seconds: 67)),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return stopped;
}

void main() {
  testWidgets('el proceso va en tarjeta, con su icono en baldosa', (
    tester,
  ) async {
    await _pump(tester);
    expect(
      find.descendant(
        of: _key('running-process-p1'),
        matching: _key('running-row-card'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('el nombre ocupa una línea y acaba en elipsis', (tester) async {
    await _pump(tester);
    final name = tester.widget<Text>(
      find.descendant(
        of: _key('running-process-p1'),
        matching: find.textContaining('supervise_work.py'),
      ),
    );
    expect(name.maxLines, 1);
    expect(name.overflow, TextOverflow.ellipsis);
    // Mismo tamaño que hoy: el código del transcript a 13,5.
    expect(name.style?.fontSize, 13.5);
  });

  // Hoja v58 (the owner): «Avisa al terminar» en gris y, a la derecha, cuánto
  // lleva (duración, nunca la hora); un solo parar: círculo relleno de 32 dp.
  testWidgets('«Avisa al terminar» en gris y el tiempo a la derecha', (
    tester,
  ) async {
    await _pump(tester);
    expect(
      find.descendant(
        of: _key('running-process-p1'),
        matching: find.text('Avisa al terminar', findRichText: true),
      ),
      findsOneWidget,
    );
    expect(
      tester.widget<Text>(_key('running-process-elapsed-p1')).data,
      '1:07',
    );
    expect(find.textContaining('Te avisaré al terminar'), findsNothing);
    // Negativa: el tiempo ya no va en la línea gris.
    expect(
      find.text('1:07 · avisa al terminar', findRichText: true),
      findsNothing,
    );
  });

  testWidgets('círculo ■ rojo relleno de 32 dp en vez de «Detener»', (
    tester,
  ) async {
    final stopped = await _pump(tester);
    expect(find.text('Detener'), findsNothing);
    final stop = _key('running-process-stop-p1');
    expect(stop, findsOneWidget);
    final icon = tester.widget<Icon>(
      find.descendant(of: stop, matching: find.byType(Icon)),
    );
    expect(icon.icon, HIcons.stop_rounded);
    final colors = AppTheme.hermesRedDark.hermes;
    expect(icon.color, colors.error);
    final circle = find.descendant(
      of: stop,
      matching: _key('hermes-stop-circle'),
    );
    expect(tester.getSize(circle), const Size.square(32));
    expect(tester.widget<Material>(circle).color!.a, greaterThan(0));
    expect(tester.getSize(stop), const Size.square(48));
    await tester.tap(stop);
    await tester.pump();
    expect(stopped, ['p1']);
  });
}
