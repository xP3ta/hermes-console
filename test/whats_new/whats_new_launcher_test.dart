// El lanzador de «Novedades de esta versión» espera a la primera pantalla
// estable: nada encima de la raíz (bloqueo, inicio de sesión, un chat), nada
// pendiente de abrir y ningún campo de texto con el foco.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/whats_new/whats_new_entries.dart';
import 'package:hermes_android/core/whats_new/whats_new_gate.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Harness {
  _Harness(this.prefs, {String? Function()? version})
    : _version = version ?? (() => '1.5.0');

  final SharedPreferences prefs;
  final String? Function() _version;
  final navigatorKey = GlobalKey<NavigatorState>();
  final busy = ValueNotifier<bool>(false);
  final shown = <WhatsNewRelease>[];
  late final WhatsNewLauncher launcher = WhatsNewLauncher(
    prefs: prefs,
    upgraded: true,
    navigatorKey: navigatorKey,
    busy: () => busy.value,
    retryOn: busy,
    versionName: () async {
      final v = _version();
      if (v == null) throw StateError('sin PackageInfo');
      return v;
    },
    present: (context, release) async => shown.add(release),
  );

  Widget app({Widget? home}) => MaterialApp(
    navigatorKey: navigatorKey,
    navigatorObservers: [launcher],
    home: home ?? const Scaffold(body: Text('home')),
  );
}

Future<_Harness> _harness({String? Function()? version}) async {
  WhatsNewGate.resetForTesting();
  SharedPreferences.setMockInitialValues({kWhatsNewSeenVersionKey: '1.4.4'});
  return _Harness(await SharedPreferences.getInstance(), version: version);
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void main() {
  testWidgets('con la raíz libre sale una vez y marca la versión', (
    tester,
  ) async {
    final h = await _harness();
    await tester.pumpWidget(h.app());
    h.launcher.start();
    await _frames(tester);
    expect(h.shown, [whatsNewForVersion('1.5.0')]);
    expect(h.prefs.getString(kWhatsNewSeenVersionKey), '1.5.0');
    h.launcher.start();
    await _frames(tester);
    expect(h.shown, hasLength(1));
    h.launcher.dispose();
  });

  testWidgets('bloqueo, intro o algo pendiente: espera, sin marcar, y sale '
      'al quedar libre', (tester) async {
    final h = await _harness();
    h.busy.value = true;
    await tester.pumpWidget(h.app());
    h.launcher.start();
    await _frames(tester);
    expect(h.shown, isEmpty);
    expect(h.prefs.getString(kWhatsNewSeenVersionKey), '1.4.4');
    h.busy.value = false;
    await _frames(tester);
    expect(h.shown, hasLength(1));
    h.launcher.dispose();
  });

  testWidgets('con un chat (u otra ruta) encima espera a volver a la raíz', (
    tester,
  ) async {
    final h = await _harness();
    await tester.pumpWidget(h.app());
    h.navigatorKey.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('chat'))),
    );
    await tester.pumpAndSettle();
    h.launcher.start();
    await _frames(tester);
    expect(h.shown, isEmpty);
    h.navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(h.shown, hasLength(1));
    h.launcher.dispose();
  });

  testWidgets('escribiendo (un campo con foco, como el chat en el panel de '
      'la tablet) espera a que suelte el foco', (tester) async {
    final h = await _harness();
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      h.app(
        home: Scaffold(body: TextField(focusNode: focus, autofocus: true)),
      ),
    );
    await tester.pump();
    expect(focus.hasFocus, isTrue);
    h.launcher.start();
    await _frames(tester);
    expect(h.shown, isEmpty);
    focus.unfocus();
    await _frames(tester);
    expect(h.shown, hasLength(1));
    h.launcher.dispose();
  });

  testWidgets('sin versión legible no enseña ni marca nada', (tester) async {
    final h = await _harness(version: () => null);
    await tester.pumpWidget(h.app());
    h.launcher.start();
    await _frames(tester);
    expect(h.shown, isEmpty);
    expect(h.prefs.getString(kWhatsNewSeenVersionKey), '1.4.4');
    h.launcher.dispose();
  });

  testWidgets('cerrado antes de decidir no enseña nada', (tester) async {
    final h = await _harness();
    h.busy.value = true;
    await tester.pumpWidget(h.app());
    h.launcher.start();
    await _frames(tester);
    h.launcher.dispose();
    h.busy.value = false;
    await _frames(tester);
    expect(h.shown, isEmpty);
  });
}
