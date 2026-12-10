// Abrir al instante (el propietario, 8 dic: «deberías abrir todo al toque perfecto, no
// las cargas esas»). Instancias ya pintaba su lista al abrir (sale de las
// preferencias), pero cada fila decía «checking» hasta que respondía su
// `/api/status`, al reabrir también. Ahora cada fila pinta la última
// respuesta de su Dashboard guardada en el teléfono (ScreenSnapshots,
// sellado, por instancia y servidor) diciendo que es el último estado
// conocido, y la comprobación la sustituye al llegar, sea la que sea.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/gateway_manager_screen.dart';
import 'package:hermes_android/core/services/cold_start_store.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/screen_snapshots.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'cs1215_cold_start_store_test.dart' show MemoryColdStartStorage;
import 'support/onboarding_fakes.dart';

SavedConnection _connection(String id, {String? host}) => SavedConnection(
  id: id,
  label: 'Hermes $id',
  host: host ?? '$id.local',
  port: 8642,
  apiKey: '',
  dashboardAuthMode: AuthMode.sessionToken,
  dashboardUrl: 'http://${host ?? '$id.local'}:9119',
);

/// Every Dashboard answers once [gate] opens (at once without it); the
/// hosts in [down] answer 503 to `/api/status`.
http.Client _dashboards({Completer<void>? gate, Set<String> down = const {}}) =>
    MockClient((request) async {
      if (gate != null) await gate.future;
      if (request.url.path == '/api/status') {
        return http.Response(
          '{"status":"ok"}',
          down.contains(request.url.host) ? 503 : 200,
        );
      }
      if (request.url.path == '/api/sessions') {
        return http.Response('{"sessions":[]}', 200);
      }
      return http.Response('{}', 404);
    });

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// What the row of [id] says under its name.
String _row(WidgetTester tester, String id) => tester
    .widgetList<Text>(
      find.descendant(
        of: find.byKey(ValueKey('hermes-connection-$id')),
        matching: find.byType(Text),
      ),
    )
    .map((text) => text.data ?? text.textSpan?.toPlainText() ?? '')
    .join(' | ');

void main() {
  late MemoryColdStartStorage disk;

  setUp(() => disk = MemoryColdStartStorage());
  tearDown(() => ScreenSnapshots.store = null);

  // Made inside each test, so its queue runs in the test's (fake) zone.
  void launch() => ScreenSnapshots.store = ColdStartStore(storage: disk);

  Future<ConnectionManager> manager(List<SavedConnection> connections) async {
    final manager = await onboardingManager();
    for (final c in connections.reversed) {
      await manager.upsertConnection(c);
      await manager.setDashboardSecrets(c.id, sessionToken: 'synthetic');
    }
    await manager.setActiveConnection(connections.first.id);
    return manager;
  }

  Future<void> open(
    WidgetTester tester,
    ConnectionManager manager,
    http.Client dashboards,
  ) => http.runWithClient(
    () => tester.pumpWidget(
      onboardingHost(
        GatewayManagerScreen(connManager: manager),
        language: 'en',
      ),
    ),
    () => dashboards,
  );

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester);
  }

  /// One opening whose checks answered (`second` offline), then a relaunch:
  /// the phone's snapshots warmed as launch does (active instance, profile).
  Future<void> readThenRelaunch(
    WidgetTester tester,
    ConnectionManager manager,
  ) async {
    launch();
    await open(tester, manager, _dashboards(down: {'second.local'}));
    await _settle(tester);
    expect(_row(tester, 'first'), contains('Chat connected'));
    expect(_row(tester, 'second'), contains('offline'));
    await close(tester);
    launch();
    unawaited(
      ScreenSnapshots.store!.warmScreens(
        connectionId: 'first',
        profile: manager.activeProfileFor('first'),
      ),
    );
    await _settle(tester);
  }

  testWidgets('FASE 1: sin nada comprobado nunca, el primer frame ya enseña '
      'la lista y cada fila dice «checking» mientras /api/status está '
      'pendiente', (tester) async {
    final connManager = await manager([
      _connection('first'),
      _connection('second'),
    ]);
    launch();
    final gate = Completer<void>();
    await open(tester, connManager, _dashboards(gate: gate));
    expect(find.text('Hermes first'), findsOneWidget);
    expect(find.text('Hermes second'), findsOneWidget);
    expect(_row(tester, 'first'), contains('checking'));
    expect(_row(tester, 'second'), contains('checking'));
    gate.complete();
    await _settle(tester);
    expect(_row(tester, 'first'), contains('Chat connected'));
    expect(_row(tester, 'first'), isNot(contains('last known')));
  });

  testWidgets('la primera vez tras arrancar, el primer frame enseña el '
      'último estado de la instancia activa como último conocido, y el de '
      'las demás llega antes que /api/status', (tester) async {
    final connManager = await manager([
      _connection('first'),
      _connection('second'),
    ]);
    await readThenRelaunch(tester, connManager);
    final gate = Completer<void>();
    await open(tester, connManager, _dashboards(gate: gate));
    expect(_row(tester, 'first'), contains('Chat connected · last known'));
    expect(_row(tester, 'first'), isNot(contains('checking')));
    // Not warmed at launch: read from the phone, still before the check.
    await _settle(tester);
    expect(_row(tester, 'second'), contains('offline · last known'));
    // The check's answer replaces it, whatever it says.
    gate.complete();
    await _settle(tester);
    expect(_row(tester, 'first'), contains('Chat connected'));
    expect(_row(tester, 'first'), isNot(contains('last known')));
    expect(_row(tester, 'second'), contains('Chat connected'));
    expect(_row(tester, 'second'), isNot(contains('last known')));
  });

  testWidgets('al reabrir sin reiniciar, el primer frame enseña el último '
      'estado de cada fila como último conocido', (tester) async {
    final connManager = await manager([
      _connection('first'),
      _connection('second'),
    ]);
    launch();
    await open(tester, connManager, _dashboards(down: {'second.local'}));
    await _settle(tester);
    await close(tester);
    final gate = Completer<void>();
    await open(tester, connManager, _dashboards(gate: gate));
    expect(_row(tester, 'first'), contains('Chat connected · last known'));
    expect(_row(tester, 'second'), contains('offline · last known'));
    gate.complete();
    await _settle(tester);
    expect(_row(tester, 'second'), contains('Chat connected'));
    expect(_row(tester, 'second'), isNot(contains('last known')));
  });

  testWidgets('no cruza: el estado guardado de una instancia no se pinta en '
      'otra ni en la misma con otra dirección', (tester) async {
    final connManager = await manager([
      _connection('first'),
      _connection('second'),
    ]);
    launch();
    await open(tester, connManager, _dashboards());
    await _settle(tester);
    await close(tester);
    // A third instance, and `second` moved to another address.
    await connManager.upsertConnection(_connection('third'));
    await connManager.upsertConnection(
      _connection('second', host: 'second-moved.local'),
    );
    final gate = Completer<void>();
    await open(tester, connManager, _dashboards(gate: gate));
    await _settle(tester);
    expect(_row(tester, 'first'), contains('Chat connected · last known'));
    expect(_row(tester, 'second'), contains('checking'));
    expect(_row(tester, 'second'), isNot(contains('last known')));
    expect(_row(tester, 'third'), contains('checking'));
    expect(_row(tester, 'third'), isNot(contains('last known')));
    gate.complete();
    await _settle(tester);
  });
}
