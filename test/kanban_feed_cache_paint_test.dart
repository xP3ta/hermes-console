// Auditoría de lecturas (el propietario, 8 dic): Kanban enseñaba el spinner en cada
// apertura hasta que llegaba `GET /api/plugins/kanban/board`, aunque Inicio
// ya había leído ese mismo tablero (HomeFeedCache, el tablero vigilado).
// Desktop pinta la caché de react-query, que su píldora de la barra de estado
// mantiene caliente con la misma clave (apps/desktop/src/plugins/kanban/
// plugin.tsx:41-51), y solo enseña el cargador sin datos del tablero
// (plugins/kanban/board.tsx:1394-1397). Ahora la pantalla pinta lo último
// leído de ese tablero y refresca detrás; lo que lee queda para la próxima.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/home/home_feed_cache.dart';
import 'package:hermes_android/core/models/kanban.dart';
import 'package:hermes_android/core/screens/tasks_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/kanban_client.dart';
import 'package:hermes_android/core/services/screen_read_timing.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/console_loader.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _connection = SavedConnection(
  id: 'feed-cache',
  label: 'Test',
  host: 'example.test',
  port: 443,
  apiKey: 'fixture-key',
  useHttps: true,
);

final _scope = HomeFeedCache.scopeOf(_connection.id, 'default');

Map<String, Object?> _boardJson(String title) => {
  'columns': [
    {
      'name': 'todo',
      'tasks': [
        {'id': title, 'title': '$title todo', 'status': 'todo'},
      ],
    },
  ],
};

Future<void> _mount(
  WidgetTester tester,
  Future<http.Response> Function() board,
) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = const Size(900, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final manager = await ConnectionManager.create(
    await SharedPreferences.getInstance(),
  );
  final events = StreamController<KanbanEvent>.broadcast();
  addTearDown(events.close);
  final client = KanbanClient(
    _connection,
    dashboardClient: DashboardClient(
      host: 'example.test',
      manualToken: 'fixture-token',
      httpClientOverride: MockClient((request) async {
        if (request.url.path.endsWith('/kanban/board')) return board();
        if (request.url.path.endsWith('/kanban/profiles')) {
          return http.Response('{"profiles":[]}', 200);
        }
        return http.Response('{}', 404);
      }),
    ),
  );
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: Strings.localizationsDelegates,
      supportedLocales: Strings.supportedLocales,
      theme: AppTheme.fromId('github'),
      home: TasksScreen(
        connection: _connection,
        connManager: manager,
        clientOverride: client,
        eventStreamOverride: events.stream,
      ),
    ),
  );
}

void main() {
  setUp(HomeFeedCache.shared.clear);
  tearDown(HomeFeedCache.shared.clear);

  testWidgets('con el tablero que ya leyó Inicio se pinta al abrir, sin '
      'spinner, mientras se refresca detrás', (tester) async {
    HomeFeedCache.shared.putTasks(
      _scope,
      KanbanBoard.fromJson(_boardJson('Cached')),
    );
    final answer = Completer<http.Response>();
    await _mount(tester, () => answer.future);
    await tester.pump();
    expect(find.text('Cached todo'), findsOneWidget);
    expect(find.byType(ConsoleLoader), findsNothing);
    answer.complete(http.Response(jsonEncode(_boardJson('Fresh')), 200));
    await tester.pumpAndSettle();
    expect(find.text('Fresh todo'), findsOneWidget);
  });

  testWidgets('si la primera lectura falla, se ve su error como antes: lo '
      'guardado no prueba que el servidor responda', (tester) async {
    HomeFeedCache.shared.putTasks(
      _scope,
      KanbanBoard.fromJson(_boardJson('Cached')),
    );
    await _mount(tester, () async => http.Response('{}', 500));
    await tester.pumpAndSettle();
    expect(find.text('Cached todo'), findsNothing);
    expect(find.byType(ConsoleLoader), findsNothing);
  });

  testWidgets('el tablero guardado de otro tablero no se pinta', (
    tester,
  ) async {
    HomeFeedCache.shared.putTasks(
      _scope,
      KanbanBoard.fromJson(_boardJson('Other'), boardId: 'ops'),
    );
    final answer = Completer<http.Response>();
    await _mount(tester, () => answer.future);
    await tester.pump();
    expect(find.text('Other todo'), findsNothing);
    answer.complete(http.Response(jsonEncode(_boardJson('Fresh')), 200));
    await tester.pumpAndSettle();
    expect(find.text('Fresh todo'), findsOneWidget);
  });

  testWidgets('abierta sin el menú, empieza igualmente su carga de '
      '`[lecturas]`', (tester) async {
    // An earlier test's screen left its load open: start from none.
    ScreenReadTiming.reset();
    final lines = <String>[];
    ScreenReadTiming.log = lines.add;
    addTearDown(ScreenReadTiming.reset);
    await _mount(
      tester,
      () async => http.Response(jsonEncode(_boardJson('Fresh')), 200),
    );
    await tester.pumpAndSettle();
    expect(
      lines.first,
      matches(RegExp(r'^\[lecturas\] #\d+ kanban abierta')),
    );
  });

  testWidgets('lo que lee queda para la próxima apertura', (tester) async {
    await _mount(
      tester,
      () async => http.Response(jsonEncode(_boardJson('Fresh')), 200),
    );
    await tester.pumpAndSettle();
    expect(find.text('Fresh todo'), findsOneWidget);
    final cached = HomeFeedCache.shared.tasks(_scope);
    expect(cached?.columns.single.tasks.single.title, 'Fresh todo');
  });
}
