// Auditoría de lecturas (el propietario, 8 dic): Tareas programadas enseñaba el
// spinner en cada apertura hasta que llegaba `GET /api/cron/jobs`, aunque
// Inicio ya había leído esa misma lista de ese perfil (HomeFeedCache).
// Desktop pinta su lista del átomo compartido `$cronJobs` y solo enseña el
// cargador con la lista vacía (apps/desktop/src/app/cron/index.tsx:319-320,
// :717; store/cron.ts:8), y refresca detrás (:391-397). Ahora la pantalla
// pinta lo último leído y refresca sin spinner; lo que lee lo deja para la
// próxima apertura.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/home/home_feed_cache.dart';
import 'package:hermes_android/core/models/cron_job.dart';
import 'package:hermes_android/core/screens/cron_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/screen_read_timing.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/hermes_pill.dart' show TuiLoader;
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

final _connection = SavedConnection(
  id: 'demo',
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

Widget _app(DashboardClient client) => MaterialApp(
  locale: const Locale('en'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: AppTheme.fromId('dark'),
  home: CronScreen(
    connection: _connection,
    clientOverride: client,
    eventStreamOverride: const Stream<TuiGatewayEvent>.empty(),
  ),
);

DashboardClient _server(Future<http.Response> Function() jobs) =>
    DashboardClient(
      host: 'hermes.local',
      port: 9119,
      manualToken: 'dashboard-token',
      httpClientOverride: MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/api/cron/jobs') {
          return jobs();
        }
        return http.Response('not found', 404);
      }),
    );

void main() {
  setUp(HomeFeedCache.shared.clear);
  tearDown(HomeFeedCache.shared.clear);

  testWidgets('con la lista que ya leyó Inicio se pinta al abrir, sin '
      'spinner, mientras se refresca detrás', (tester) async {
    HomeFeedCache.shared.putCron(
      HomeFeedCache.scopeOf(_connection.id, 'default'),
      [CronJob.fromJson(_job('daily', 'Daily demo summary'))],
    );
    final answer = Completer<http.Response>();
    await tester.pumpWidget(_app(_server(() => answer.future)));
    await tester.pump();
    expect(find.text('Daily demo summary'), findsOneWidget);
    expect(find.byType(TuiLoader), findsNothing);

    answer.complete(
      http.Response(
        jsonEncode([_job('daily', 'Daily demo summary'), _job('new', 'New')]),
        200,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('New'), findsOneWidget);
  });

  testWidgets('si la primera lectura falla, se ve su aviso como antes: lo '
      'guardado no prueba que el servidor responda', (tester) async {
    HomeFeedCache.shared.putCron(
      HomeFeedCache.scopeOf(_connection.id, 'default'),
      [CronJob.fromJson(_job('daily', 'Daily demo summary'))],
    );
    await tester.pumpWidget(
      _app(_server(() async => http.Response('{"detail":"down"}', 503))),
    );
    await tester.pumpAndSettle();
    expect(find.text('Daily demo summary'), findsNothing);
    expect(find.byType(TuiLoader), findsNothing);
  });

  testWidgets('abierta sin el menú (una tarjeta de Inicio, el dock, una '
      'notificación), empieza igualmente su carga de `[lecturas]`', (
    tester,
  ) async {
    // An earlier test's screen left its load open: start from none.
    ScreenReadTiming.reset();
    final lines = <String>[];
    ScreenReadTiming.log = lines.add;
    addTearDown(ScreenReadTiming.reset);
    await tester.pumpWidget(
      _app(_server(() async => http.Response(jsonEncode([]), 200))),
    );
    await tester.pumpAndSettle();
    expect(lines.first, matches(RegExp(r'^\[lecturas\] #\d+ cron abierta')));
  });

  testWidgets('lo que lee queda para la próxima apertura', (tester) async {
    await tester.pumpWidget(
      _app(
        _server(
          () async => http.Response(
            jsonEncode([_job('daily', 'Daily demo summary')]),
            200,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Daily demo summary'), findsOneWidget);
    final cached = HomeFeedCache.shared.cron(
      HomeFeedCache.scopeOf(_connection.id, 'default'),
    );
    expect(cached?.map((job) => job.name), ['Daily demo summary']);
  });
}
