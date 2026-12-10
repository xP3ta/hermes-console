// Abrir al instante (el propietario, 8 dic: «deberías abrir todo al toque perfecto, no
// las cargas esas»). Las tarjetas «Cron» y «Tareas» de Inicio pintaban lo
// leído en este proceso (HomeFeedCache, solo memoria), así que la primera
// apertura tras arrancar enseñaba su esqueleto hasta que llegaban la lista
// de cron y el tablero. Ahora pintan lo último de esa instancia y ese
// perfil guardado en el teléfono (ScreenSnapshots, sellado) y las lecturas
// refrescan detrás; un primer fallo se ve como antes y nunca se pinta lo
// de otro perfil u otra instancia.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/home/board/home_board_model.dart';
import 'package:hermes_android/core/home/board/home_board_store.dart';
import 'package:hermes_android/core/home/home_feed_cache.dart';
import 'package:hermes_android/core/models/cron_job.dart';
import 'package:hermes_android/core/models/desktop_active_session.dart';
import 'package:hermes_android/core/models/kanban.dart';
import 'package:hermes_android/core/screens/home_dashboard_screen.dart';
import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/services/cold_start_store.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/global_activity_aggregate.dart';
import 'package:hermes_android/core/services/screen_snapshots.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/instance_status_panel.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cs1215_cold_start_store_test.dart' show MemoryColdStartStorage;
import 'support/in_memory_compression_restore_storage.dart';
import 'support/test_api_client.dart';

final _clock = DateTime(2026, 10, 6, 16, 30);

List<CronJob> _jobs() => [
  CronJob.fromJson({
    'id': 'j1',
    'name': 'Copia de seguridad',
    'next_run_at': _clock.add(const Duration(hours: 5)).toIso8601String(),
  }),
];

KanbanBoard _board() => KanbanBoard.fromJson({
  'columns': [
    {
      'name': 'running',
      'tasks': [
        {
          'id': 'k1',
          'title': 'Publicar 1.2.15',
          'status': 'running',
          'assignee': 'astra',
        },
      ],
    },
  ],
});

const _skeleton = ValueKey('home-widget-skeleton');

/// A server that is up and has no chats.
class _HomeClient extends ApiClient {
  _HomeClient()
    : super(
        baseUrl: 'http://127.0.0.1:8642',
        apiKey: 'k',
        httpClient: MockClient((_) async => http.Response('{}', 404)),
        profileDashboard: testDashboardClient(
          baseUrl: 'http://127.0.0.1:8642',
          httpClient: MockClient((_) async => http.Response('{}', 404)),
        ),
      );

  @override
  Future<bool> healthCheck() async => true;

  @override
  Future<bool> healthReachable() => healthCheck();

  @override
  Future<List<Session>> getSessions({
    bool includeChildren = false,
    String? profile,
    int pageSize = 200,
    bool Function(List<Session> sessions)? enough,
    int? maxPages,
  }) async => <Session>[];

  @override
  void close() {}
}

/// The cron and Kanban reads: held until [answer] completes ([held]), and
/// failing while [down].
final class _Feeds {
  _Feeds({this.held = false});

  final bool held;
  bool down = false;
  final answer = Completer<void>();
  int reads = 0;

  Future<T> read<T>(T value) async {
    reads++;
    if (held) await answer.future;
    if (down) throw StateError('synthetic: feed down');
    return value;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const secureChannel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );
  late MemoryColdStartStorage disk;

  setUp(() {
    disk = MemoryColdStartStorage();
    SharedPreferences.setMockInitialValues({});
    final secure = <String, String>{};
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, (call) async {
          final args = (call.arguments as Map?) ?? const {};
          switch (call.method) {
            case 'read':
              return secure[args['key']];
            case 'write':
              secure[args['key'] as String] = args['value'] as String;
            case 'delete':
              secure.remove(args['key']);
            case 'readAll':
              return Map<String, String>.from(secure);
            case 'containsKey':
              return secure.containsKey(args['key']);
          }
          return null;
        });
  });

  tearDown(() {
    ScreenSnapshots.store = null;
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, null);
  });

  // Made inside each test, so its queue runs in the test's (fake) zone.
  void launch() => ScreenSnapshots.store = ColdStartStore(storage: disk);

  Future<void> frames(WidgetTester tester, [int count = 20]) async {
    for (var i = 0; i < count; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// Two saved instances, the first one active; every board shows «Cron»
  /// and «Tareas».
  Future<ConnectionManager> device(WidgetTester tester) async {
    final prefs = await SharedPreferences.getInstance();
    final manager = (await tester.runAsync(
      () => ConnectionManager.create(prefs),
    ))!;
    for (final host in const ['127.0.0.2', '127.0.0.3']) {
      await tester.runAsync(
        () => manager.saveConnection(
          'QA $host',
          host,
          8642,
          'test-key',
          kind: InstanceKind.vps,
        ),
      );
    }
    for (final connection in manager.getConnections()) {
      for (final profile in const ['default', 'research']) {
        await prefs.setString(
          HomeBoardStore.keyFor(connection.id, profile),
          HomeBoardLayout([
            for (final kind in const [
              HomeWidgetKind.cron,
              HomeWidgetKind.tasks,
            ])
              HomeWidgetInstance(
                id: kind.name,
                kind: kind,
                size: HomeWidgetSize.wide,
                options: const {},
              ),
          ]).encode(),
        );
      }
    }
    await tester.runAsync(
      () => manager.setActiveConnection(manager.getConnections().first.id),
    );
    return manager;
  }

  /// Home of a new process: nothing in memory ([HomeFeedCache] new).
  Future<void> openHome(
    WidgetTester tester,
    ConnectionManager manager,
    _Feeds feeds, {
    int count = 20,
  }) async {
    tester.view.physicalSize = const Size(390, 844) * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final chats = ActiveChatService(
      attachDesktopRuntimeOnLoad: false,
      globalActivity: GlobalActivityAggregate.inMemory(),
      compressionRestoreStore: testCompressionRestoreStore(),
    );
    addTearDown(chats.dispose);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        theme: AppTheme.fromId('amber'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        home: HomeDashboardScreen(
          key: UniqueKey(),
          connManager: manager,
          activeChatsOverride: chats,
          clientFactory: (_) => _HomeClient(),
          dashboardAuthProbe: (_) async => DashboardAuthCheck.ok,
          activeSessionListLoader: () async => const DesktopActiveSessionList(),
          eventStreamOverride: const Stream.empty(),
          cronJobsLoader: (_, _) => feeds.read(_jobs()),
          tasksLoader: (_) => feeds.read(_board()),
          feedCacheOverride: HomeFeedCache(),
          clockOverride: () => _clock,
          serverInfoLoader: (_) async => (version: null, update: null),
          limitsLoader: (_) async => null,
        ),
      ),
    );
    await frames(tester, count);
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  }

  /// One Home whose reads landed, then a relaunch: nothing in memory, the
  /// phone's snapshots of the active instance and profile warmed as launch
  /// does (unless not [warm]).
  Future<void> readThenRelaunch(
    WidgetTester tester,
    ConnectionManager manager, {
    bool warm = true,
  }) async {
    launch();
    await openHome(tester, manager, _Feeds());
    expect(find.text('Copia de seguridad'), findsOneWidget);
    expect(find.text('Publicar 1.2.15'), findsOneWidget);
    await unmount(tester);
    launch();
    if (warm) {
      final connection = manager.getConnections().first;
      unawaited(
        ScreenSnapshots.store!.warmScreens(
          connectionId: connection.id,
          profile: manager.activeProfileFor(connection.id),
        ),
      );
    }
    await frames(tester);
  }

  testWidgets('la primera vez tras arrancar, el primer frame de Inicio '
      'enseña el cron y las tareas guardados, sin esqueleto, con las '
      'lecturas pendientes', (tester) async {
    final manager = await device(tester);
    await readThenRelaunch(tester, manager);
    final feeds = _Feeds(held: true);
    await openHome(tester, manager, feeds, count: 0);
    expect(find.text('Copia de seguridad'), findsOneWidget);
    expect(find.text('Publicar 1.2.15'), findsOneWidget);
    expect(find.byKey(_skeleton), findsNothing);
    await frames(tester);
    expect(feeds.reads, 2);
    expect(find.text('Copia de seguridad'), findsOneWidget);
    feeds.answer.complete();
    await frames(tester);
    expect(find.text('Copia de seguridad'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('sin calentar, lo guardado llega en cuanto el teléfono lo '
      'da, antes que las lecturas', (tester) async {
    final manager = await device(tester);
    await readThenRelaunch(tester, manager, warm: false);
    final feeds = _Feeds(held: true);
    await openHome(tester, manager, feeds);
    expect(find.text('Copia de seguridad'), findsOneWidget);
    expect(find.text('Publicar 1.2.15'), findsOneWidget);
    expect(find.byKey(_skeleton), findsNothing);
    feeds.answer.complete();
    await frames(tester);
    await unmount(tester);
  });

  testWidgets('si la primera lectura falla, se ve como antes: lo guardado '
      'no prueba que el servidor responda', (tester) async {
    final manager = await device(tester);
    await readThenRelaunch(tester, manager);
    await openHome(tester, manager, _Feeds()..down = true, count: 0);
    expect(find.text('Copia de seguridad'), findsOneWidget);
    await frames(tester);
    expect(find.text('Copia de seguridad'), findsNothing);
    expect(find.text('Publicar 1.2.15'), findsNothing);
    expect(find.text('No se pudo leer'), findsNWidgets(2));
    await unmount(tester);
  });

  testWidgets('no cruza: lo guardado de otro perfil o de otra instancia no '
      'se pinta', (tester) async {
    final manager = await device(tester);
    await readThenRelaunch(tester, manager);
    final [first, second] = manager.getConnections();

    await tester.runAsync(() => manager.setActiveProfile(first.id, 'research'));
    unawaited(
      ScreenSnapshots.store!.warmScreens(
        connectionId: first.id,
        profile: 'research',
      ),
    );
    await frames(tester);
    var feeds = _Feeds(held: true);
    await openHome(tester, manager, feeds);
    expect(find.text('Copia de seguridad'), findsNothing);
    expect(find.text('Publicar 1.2.15'), findsNothing);
    expect(find.byKey(_skeleton), findsNWidgets(2));
    feeds.answer.complete();
    await unmount(tester);

    await tester.runAsync(() => manager.setActiveProfile(first.id, 'default'));
    await tester.runAsync(() => manager.setActiveConnection(second.id));
    unawaited(
      ScreenSnapshots.store!.warmScreens(
        connectionId: second.id,
        profile: 'default',
      ),
    );
    await frames(tester);
    feeds = _Feeds(held: true);
    await openHome(tester, manager, feeds);
    expect(find.text('Copia de seguridad'), findsNothing);
    expect(find.text('Publicar 1.2.15'), findsNothing);
    expect(find.byKey(_skeleton), findsNWidgets(2));
    feeds.answer.complete();
    await unmount(tester);
  });
}
