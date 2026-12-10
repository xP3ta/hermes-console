// Hoja v58 (el propietario aprueba la maqueta v58 de la hoja «Trabajando N activos»):
// todas las filas iguales — icono, nombre, detalle gris y a la derecha cuánto
// lleva (duración, nunca la hora) — y UN solo estilo de parar: un círculo
// relleno de 32 dp. Un proceso se llama por su comando real; si no está, por
// «Proceso N»; nunca «cd» suelto.
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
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
          command: 'cd /home/user/app && flutter test test/a_test.dart',
          notifyOnComplete: true,
          startedAt: _t0,
        ),
        SessionActivityProcess(
          id: 'p2',
          command: 'cd /tmp',
          notifyOnComplete: false,
          startedAt: _t0,
        ),
        SessionActivityProcess(
          id: 'p3',
          command: '',
          notifyOnComplete: false,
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
            clock: () => _t0.add(const Duration(minutes: 4, seconds: 7)),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return stopped;
}

void main() {
  test('el nombre de un proceso es su comando real, sin el cd de delante', () {
    expect(
      processDisplayName('cd /home/user/app && flutter test'),
      'flutter test',
    );
    expect(
      processDisplayName('cd /a; FOO=1 python3 supervise_work.py'),
      'python3 supervise_work.py',
    );
    // Negativas: un cd suelto no es un nombre.
    expect(processDisplayName('cd /tmp'), isNull);
    expect(processDisplayName('cd'), isNull);
  });

  testWidgets('cada proceso por su comando o «Proceso N»; nunca «cd»', (
    tester,
  ) async {
    await _pump(tester);
    String title(String id) =>
        tester.widget<Text>(_key('running-process-title-$id')).data!;
    expect(title('p1'), 'flutter test test/a_test.dart');
    expect(title('p2'), 'Proceso 2');
    expect(title('p3'), 'Proceso 3');
    for (final id in ['p1', 'p2', 'p3']) {
      expect(title(id), isNot(startsWith('cd')), reason: id);
    }
  });

  testWidgets('detalle gris «Avisa al terminar» y a la derecha cuánto lleva', (
    tester,
  ) async {
    await _pump(tester);
    final elapsed = _key('running-process-elapsed-p1');
    expect(tester.widget<Text>(elapsed).data, '4:07');
    final title = tester.getRect(_key('running-process-title-p1'));
    final stop = tester.getRect(_key('running-process-stop-p1'));
    final at = tester.getRect(elapsed);
    expect(at.left, greaterThan(title.right), reason: 'a la derecha');
    expect(at.right, lessThanOrEqualTo(stop.left), reason: 'antes de parar');
    expect(
      find.descendant(
        of: _key('running-process-p1'),
        matching: find.text('Avisa al terminar'),
      ),
      findsOneWidget,
    );
    // Negativa: ni la hora del reloj ni el tiempo en el detalle.
    expect(find.text('4:07 · avisa al terminar'), findsNothing);
    expect(find.textContaining('09:0'), findsNothing);
  });

  testWidgets('un solo estilo de parar: un círculo relleno de 32 dp', (
    tester,
  ) async {
    final stopped = await _pump(tester);
    final stop = _key('running-process-stop-p1');
    final circle = find.descendant(
      of: stop,
      matching: _key('hermes-stop-circle'),
    );
    expect(tester.getSize(circle), const Size.square(32));
    final fill = tester.widget<Material>(circle).color;
    expect(fill, isNotNull);
    expect(fill!.a, greaterThan(0), reason: 'relleno');
    expect(tester.getSize(stop), const Size.square(48), reason: 'área');
    await tester.tap(stop);
    await tester.pump();
    expect(stopped, ['p1']);
  });
}
