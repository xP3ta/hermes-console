// Abrir al instante (el propietario, 8 dic: «deberías abrir todo al toque perfecto, no
// las cargas esas»). Tareas programadas pintaba lo que Inicio había leído
// en este proceso (HomeFeedCache, solo memoria), así que la primera apertura
// tras arrancar enseñaba el cargador hasta `GET /api/cron/jobs`. Ahora pinta
// la última lista de esa instancia y ese perfil guardada en el teléfono
// (ScreenSnapshots, sellado) y la lectura refresca detrás. Desktop pinta su
// átomo `$cronJobs` de memoria y su `loading` solo tapa el primer pintado
// (apps/desktop/src/app/cron/index.tsx:320-321).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/home/home_feed_cache.dart';
import 'package:hermes_android/core/screens/cron_detail_page.dart';
import 'package:hermes_android/core/screens/cron_screen.dart';
import 'package:hermes_android/core/services/cold_start_store.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/screen_snapshots.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/hermes_pill.dart' show TuiLoader;
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'cs1215_cold_start_store_test.dart' show MemoryColdStartStorage;

SavedConnection _connection(String id) => SavedConnection(
  id: id,
  label: 'Demo',
  host: 'hermes.local',
  port: 8642,
  apiKey: 'gateway-key',
  useHttps: true,
);

Map<String, Object?> _job(String id, String name) => {
  'id': id,
  'name': name,
  'schedule': '0 9 * * *',
  'prompt': 'Summarize the day',
  'enabled': true,
};

/// The cron list, answered when [answer] completes ([held]) or at once; a
/// 503 while [down].
final class _Server {
  _Server({this.held = false});

  final bool held;
  bool down = false;
  final answer = Completer<void>();
  List<Map<String, Object?>> jobs = [_job('daily', 'Daily demo summary')];

  DashboardClient client() => DashboardClient(
    host: 'hermes.local',
    port: 9119,
    manualToken: 'dashboard-token',
    httpClientOverride: MockClient((request) async {
      if (request.method == 'GET' && request.url.path == '/api/cron/jobs') {
        if (held) await answer.future;
        if (down) return http.Response('{"detail":"down"}', 503);
        return http.Response(jsonEncode(jobs), 200);
      }
      return http.Response('not found', 404);
    }),
  );
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  late MemoryColdStartStorage disk;

  setUp(() {
    disk = MemoryColdStartStorage();
    HomeFeedCache.shared.clear();
  });
  tearDown(() {
    ScreenSnapshots.store = null;
    HomeFeedCache.shared.clear();
  });

  // Made inside each test, so its queue runs in the test's (fake) zone.
  void launch() => ScreenSnapshots.store = ColdStartStore(storage: disk);

  Future<void> open(
    WidgetTester tester,
    _Server server, {
    String connection = 'demo',
    String? profile,
  }) => tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: Strings.localizationsDelegates,
      supportedLocales: Strings.supportedLocales,
      theme: AppTheme.fromId('dark'),
      home: CronScreen(
        connection: _connection(connection),
        clientOverride: server.client(),
        profileOverride: profile,
        eventStreamOverride: const Stream<TuiGatewayEvent>.empty(),
      ),
    ),
  );

  /// One opening whose read landed, then a relaunch: nothing in memory,
  /// the phone's snapshots warmed as launch does.
  Future<void> readThenRelaunch(
    WidgetTester tester, {
    String? profile,
    bool warm = true,
  }) async {
    launch();
    await open(tester, _Server(), profile: profile);
    await _settle(tester);
    expect(find.text('Daily demo summary'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester);
    HomeFeedCache.shared.clear();
    launch();
    if (warm) {
      unawaited(
        ScreenSnapshots.store!.warmScreens(
          connectionId: 'demo',
          profile: profile ?? 'default',
        ),
      );
    }
    await _settle(tester);
  }

  testWidgets('la primera vez tras arrancar, el primer frame enseña la '
      'última lista, sin cargador, con la lectura pendiente', (tester) async {
    await readThenRelaunch(tester);
    final server = _Server(held: true)
      ..jobs = [_job('daily', 'Daily demo summary'), _job('new', 'New')];
    await open(tester, server);
    expect(find.text('Daily demo summary'), findsOneWidget);
    expect(find.byType(TuiLoader), findsNothing);
    server.answer.complete();
    await _settle(tester);
    expect(find.text('New'), findsOneWidget);
  });

  testWidgets('sin calentar, la lista guardada llega en cuanto el teléfono '
      'la da, antes que la lectura', (tester) async {
    await readThenRelaunch(tester, warm: false);
    final server = _Server(held: true);
    await open(tester, server);
    await _settle(tester);
    expect(find.text('Daily demo summary'), findsOneWidget);
    expect(find.byType(TuiLoader), findsNothing);
    server.answer.complete();
    await _settle(tester);
  });

  testWidgets('una fila guardada no abre nada hasta que la lectura la '
      'confirma: solo lleva lo que pinta', (tester) async {
    await readThenRelaunch(tester);
    final server = _Server(held: true);
    await open(tester, server);
    await tester.tap(find.text('Daily demo summary'));
    await _settle(tester);
    expect(find.byType(CronJobDetailPage), findsNothing);
    server.answer.complete();
    await _settle(tester);
    await tester.tap(find.text('Daily demo summary'));
    await _settle(tester);
    expect(find.byType(CronJobDetailPage), findsOneWidget);
  });

  testWidgets('si la primera lectura falla, se ve su aviso como antes: lo '
      'guardado no prueba que el servidor responda', (tester) async {
    await readThenRelaunch(tester);
    await open(tester, _Server()..down = true);
    expect(find.text('Daily demo summary'), findsOneWidget);
    await _settle(tester);
    expect(find.text('Daily demo summary'), findsNothing);
    expect(find.byType(TuiLoader), findsNothing);
  });

  testWidgets('un refresco que falla tras una lectura buena conserva la '
      'lista y lo dice', (tester) async {
    launch();
    final server = _Server();
    await open(tester, server);
    await _settle(tester);
    expect(find.byKey(const ValueKey('cron-stale')), findsNothing);
    server.down = true;
    await tester.fling(
      find.byKey(const ValueKey('cron-list')),
      const Offset(0, 400),
      1000,
    );
    await _settle(tester);
    await _settle(tester);
    expect(find.text('Daily demo summary'), findsOneWidget);
    expect(find.byKey(const ValueKey('cron-stale')), findsOneWidget);
  });

  testWidgets('no cruza: la lista guardada de otro perfil o de otra '
      'instancia no se pinta', (tester) async {
    await readThenRelaunch(tester, profile: 'research');
    final mine = _Server(held: true);
    await open(tester, mine);
    await _settle(tester);
    expect(find.text('Daily demo summary'), findsNothing);
    expect(find.byType(TuiLoader), findsOneWidget);
    mine.answer.complete();
    await _settle(tester);

    await tester.pumpWidget(const SizedBox.shrink());
    final other = _Server(held: true);
    await open(tester, other, connection: 'other', profile: 'research');
    await _settle(tester);
    expect(find.text('Daily demo summary'), findsNothing);
    expect(find.byType(TuiLoader), findsOneWidget);
    other.answer.complete();
    await _settle(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester);
  });
}
