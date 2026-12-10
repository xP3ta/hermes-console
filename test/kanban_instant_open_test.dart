// Abrir al instante (el propietario, 8 dic: «deberías abrir todo al toque perfecto, no
// las cargas esas»). Kanban pintaba el tablero que Inicio había leído en
// este proceso (HomeFeedCache, solo memoria), así que la primera apertura
// tras arrancar enseñaba el cargador hasta `GET /api/plugins/kanban/board`.
// Ahora pinta el último tablero vigilado de esa instancia y ese perfil
// guardado en el teléfono (ScreenSnapshots, sellado) y la lectura refresca
// detrás. Desktop pinta su caché de react-query y solo enseña el cargador
// sin datos del tablero (plugins/kanban/board.tsx:1394-1397).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/home/home_feed_cache.dart';
import 'package:hermes_android/core/models/kanban.dart';
import 'package:hermes_android/core/screens/tasks_screen.dart';
import 'package:hermes_android/core/services/cold_start_store.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/kanban_client.dart';
import 'package:hermes_android/core/services/screen_snapshots.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/console_loader.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cs1215_cold_start_store_test.dart' show MemoryColdStartStorage;

SavedConnection _connection(String id) => SavedConnection(
  id: id,
  label: 'Test',
  host: 'example.test',
  port: 443,
  apiKey: 'fixture-key',
  useHttps: true,
);

Map<String, Object?> _boardJson(String title) => {
  'columns': [
    {
      'name': 'todo',
      'tasks': [
        {'id': title, 'title': '$title todo', 'status': 'todo'},
      ],
    },
    {
      'name': 'done',
      'tasks': [
        {'id': '$title-done', 'title': '$title done', 'status': 'done'},
      ],
    },
  ],
};

/// The board, answered when [answer] completes ([held]) or at once; a 500
/// while [down].
final class _Server {
  _Server({this.held = false, this.title = 'Kept'});

  final bool held;
  final String title;
  bool down = false;
  final answer = Completer<void>();

  Future<http.Response> board() async {
    if (held) await answer.future;
    if (down) return http.Response('{}', 500);
    return http.Response(jsonEncode(_boardJson(title)), 200);
  }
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
    SharedPreferences.setMockInitialValues({});
    HomeFeedCache.shared.clear();
  });
  tearDown(() {
    ScreenSnapshots.store = null;
    HomeFeedCache.shared.clear();
  });

  // Made inside each test, so its queue runs in the test's (fake) zone.
  void launch() => ScreenSnapshots.store = ColdStartStore(storage: disk);

  Future<ConnectionManager> manager(String profile) async {
    final manager = await ConnectionManager.create(
      await SharedPreferences.getInstance(),
    );
    for (final id in const ['feed-cache', 'other']) {
      await manager.setActiveProfile(id, profile);
    }
    return manager;
  }

  Future<void> open(
    WidgetTester tester,
    ConnectionManager manager,
    _Server server, {
    String connection = 'feed-cache',
  }) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final events = StreamController<KanbanEvent>.broadcast();
    addTearDown(events.close);
    final client = KanbanClient(
      _connection(connection),
      dashboardClient: DashboardClient(
        host: 'example.test',
        manualToken: 'fixture-token',
        httpClientOverride: MockClient((request) async {
          if (request.url.path.endsWith('/kanban/board')) return server.board();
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
          key: UniqueKey(),
          connection: _connection(connection),
          connManager: manager,
          clientOverride: client,
          eventStreamOverride: events.stream,
        ),
      ),
    );
  }

  /// One opening whose read landed, then a relaunch: nothing in memory,
  /// the phone's snapshots warmed as launch does.
  Future<void> readThenRelaunch(
    WidgetTester tester,
    ConnectionManager manager, {
    String profile = 'default',
    bool warm = true,
  }) async {
    launch();
    await open(tester, manager, _Server());
    await _settle(tester);
    expect(find.text('Kept todo'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester);
    HomeFeedCache.shared.clear();
    launch();
    if (warm) {
      unawaited(
        ScreenSnapshots.store!.warmScreens(
          connectionId: 'feed-cache',
          profile: profile,
        ),
      );
    }
    await _settle(tester);
  }

  testWidgets('la primera vez tras arrancar, el primer frame enseña el '
      'último tablero, sin cargador, con la lectura pendiente', (tester) async {
    final connManager = await manager('default');
    await readThenRelaunch(tester, connManager);
    final server = _Server(held: true, title: 'Fresh');
    await open(tester, connManager, server);
    expect(find.text('Kept todo'), findsOneWidget);
    expect(find.byType(ConsoleLoader), findsNothing);
    server.answer.complete();
    await _settle(tester);
    expect(find.text('Fresh todo'), findsOneWidget);
    expect(find.text('Kept todo'), findsNothing);
  });

  testWidgets('sin calentar, el tablero guardado llega en cuanto el '
      'teléfono lo da, antes que la lectura', (tester) async {
    final connManager = await manager('default');
    await readThenRelaunch(tester, connManager, warm: false);
    final server = _Server(held: true, title: 'Fresh');
    await open(tester, connManager, server);
    await _settle(tester);
    expect(find.text('Kept todo'), findsOneWidget);
    expect(find.byType(ConsoleLoader), findsNothing);
    server.answer.complete();
    await _settle(tester);
    expect(find.text('Fresh todo'), findsOneWidget);
  });

  testWidgets('si la primera lectura falla, se ve su error como antes: lo '
      'guardado no prueba que el servidor responda', (tester) async {
    final connManager = await manager('default');
    await readThenRelaunch(tester, connManager);
    await open(tester, connManager, _Server()..down = true);
    expect(find.text('Kept todo'), findsOneWidget);
    await _settle(tester);
    expect(find.text('Kept todo'), findsNothing);
    expect(find.byType(ConsoleLoader), findsNothing);
  });

  testWidgets('no cruza: el tablero guardado de otro perfil o de otra '
      'instancia no se pinta', (tester) async {
    final connManager = await manager('research');
    await readThenRelaunch(tester, connManager, profile: 'research');
    await connManager.setActiveProfile('feed-cache', 'default');
    final mine = _Server(held: true);
    await open(tester, connManager, mine);
    await _settle(tester);
    expect(find.text('Kept todo'), findsNothing);
    expect(find.byType(ConsoleLoader), findsOneWidget);
    mine.answer.complete();
    await _settle(tester);

    await tester.pumpWidget(const SizedBox.shrink());
    await connManager.setActiveProfile('feed-cache', 'research');
    final other = _Server(held: true);
    await open(tester, connManager, other, connection: 'other');
    await _settle(tester);
    expect(find.text('Kept todo'), findsNothing);
    expect(find.byType(ConsoleLoader), findsOneWidget);
    other.answer.complete();
    await _settle(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester);
  });

  testWidgets('un tablero guardado no deja arrastrar, limpiar las hechas ni '
      'seleccionar en bloque hasta que la lectura lo confirma: pueden haber '
      'cambiado de columna', (tester) async {
    final connManager = await manager('default');
    await readThenRelaunch(tester, connManager);
    final server = _Server(held: true, title: 'Fresh');
    await open(tester, connManager, server);
    expect(find.text('Kept todo'), findsOneWidget);
    // The list: no clearing the done ones.
    expect(find.byKey(const ValueKey('kanban-clear-done')), findsNothing);
    // The board: no dragging, no selecting in bulk.
    await tester.tap(find.byKey(const ValueKey('kanban-view-board')));
    await tester.pump();
    expect(find.text('Kept todo'), findsOneWidget);
    expect(find.byType(LongPressDraggable<KanbanTask>), findsNothing);
    expect(find.byKey(const ValueKey('kanban-select-toggle')), findsNothing);

    server.answer.complete();
    await _settle(tester);
    expect(find.text('Fresh todo'), findsOneWidget);
    expect(find.byType(LongPressDraggable<KanbanTask>), findsWidgets);
    expect(find.byKey(const ValueKey('kanban-select-toggle')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('kanban-view-list')));
    await tester.pump();
    expect(find.byKey(const ValueKey('kanban-clear-done')), findsOneWidget);
  });
}
