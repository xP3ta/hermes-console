// Abrir al instante (el propietario, 8 dic: «deberías abrir todo al toque perfecto, no
// las cargas esas»). Conversaciones, con la lectura del servidor aún sin
// llegar, pinta en su PRIMER frame la última lista leída de esa instancia y
// ese perfil (ColdStartStore, sellada en disco), y refresca detrás:
//  * al reabrirla en el mismo proceso (antes: el esqueleto mientras se
//    esperaba a SharedPreferences);
//  * la primera vez tras arrancar (antes: «Conectando…» mientras se
//    descifraba la lista; ahora el arranque la deja lista con los recientes);
//  * al cambiar de perfil (antes: el esqueleto hasta leer el perfil nuevo).
// Nunca pinta la lista de otro perfil ni de otra instancia. La app oficial
// guarda el listado en disco por instalación y perfil (DataStore
// `hermes.session-cache`); Desktop solo en memoria (store/session.ts:982) y
// enseña su esqueleto solo con la lista vacía
// (app/chat/sidebar/index.tsx:1453).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/session_list_screen.dart';
import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/services/cold_start_store.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/main.dart' show primeHomeRecents;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cs1215_cold_start_store_test.dart' show MemoryColdStartStorage;
import 'support/in_memory_compression_restore_storage.dart';
import 'support/test_api_client.dart';

/// A server that answers at once, never ([hang]) or always fails ([down]).
final class _Server {
  _Server({
    this.hang = false,
    this.down = false,
    this.titles = const ['Plan de la semana'],
  });

  final bool hang;
  final bool down;
  final List<String> titles;

  http.Client client() => MockClient((request) async {
    if (hang) return Completer<http.Response>().future;
    if (down) return http.Response('{"detail":"down"}', 503);
    switch (request.url.path) {
      case '/api/status':
        return http.Response('{"status":"ok"}', 200);
      case '/api/sessions':
        return http.Response(
          jsonEncode({
            'sessions': [for (var i = 0; i < titles.length; i++) _row(i, titles[i])],
            'total': titles.length,
          }),
          200,
        );
    }
    return http.Response('{}', 404);
  });
}

Map<String, Object?> _row(int i, String title, {String? profile}) => {
  'id': 's$i-${title.hashCode}',
  'title': title,
  'source': 'cli',
  'message_count': 4,
  'preview': 'vista $i',
  'started_at': 1790000000 - i,
  'last_active': 1790000100 - i,
  'profile': ?profile,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const secureChannel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );

  setUp(() {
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
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, null);
  });

  Future<ConnectionManager> manager(WidgetTester tester) async {
    final prefs = await SharedPreferences.getInstance();
    final manager = (await tester.runAsync(
      () => ConnectionManager.create(prefs),
    ))!;
    for (final host in ['127.0.0.2', '127.0.0.3']) {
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
    await tester.runAsync(
      () => manager.setActiveConnection(manager.getConnections().first.id),
    );
    return manager;
  }

  ActiveChatService process(ColdStartStore store) => ActiveChatService(
    attachDesktopRuntimeOnLoad: false,
    compressionRestoreStore: testCompressionRestoreStore(),
    coldStartStore: store,
  );

  Future<void> pumpList(
    WidgetTester tester, {
    required ConnectionManager manager,
    required ActiveChatService chats,
    required _Server server,
  }) async {
    final connection = manager.getConnections().first;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        theme: AppTheme.fromId('dark'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        home: SessionListScreen(
          connection: connection,
          connManager: manager,
          activeChatsOverride: chats,
          clientOverride: testApiClient(
            baseUrl: connection.baseUrl,
            httpClient: server.client(),
          ),
        ),
      ),
    );
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> endProcess(WidgetTester tester, ActiveChatService chats) async {
    await tester.pumpWidget(const SizedBox.shrink());
    chats.dispose();
    await tester.pump(const Duration(seconds: 15));
  }

  /// The list was read from a healthy server (and kept) in a process.
  Future<void> readOnce(
    WidgetTester tester,
    ConnectionManager manager,
    ActiveChatService chats,
  ) async {
    await pumpList(
      tester,
      manager: manager,
      chats: chats,
      server: _Server(titles: const ['Plan de la semana', 'Notas del viaje']),
    );
    await settle(tester);
    expect(find.text('Plan de la semana'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 200));
  }

  Future<void> keep(
    WidgetTester tester,
    ColdStartStore store,
    String connectionId,
    String profile,
    List<String> titles,
  ) async {
    await tester.runAsync(
      () => store.saveList(
        connectionId: connectionId,
        profile: profile,
        sessions: [
          for (var i = 0; i < titles.length; i++)
            Session.tryParse(
              _row(i, titles[i], profile: profile == 'default' ? null : profile),
            )!,
        ],
      ),
    );
  }

  testWidgets('al reabrirla en el mismo proceso, el primer frame ya enseña '
      'la última lista, con la lectura aún pendiente', (tester) async {
    final connManager = await manager(tester);
    final chats = process(ColdStartStore(storage: MemoryColdStartStorage()));
    await readOnce(tester, connManager, chats);
    await tester.pumpWidget(const SizedBox.shrink());

    await pumpList(
      tester,
      manager: connManager,
      chats: chats,
      server: _Server(hang: true),
    );
    // The first frame, nothing else pumped.
    expect(find.text('Plan de la semana'), findsOneWidget);
    expect(find.text('Notas del viaje'), findsOneWidget);
    await endProcess(tester, chats);
  });

  testWidgets('la primera vez tras arrancar, con el arranque hecho '
      '(primeHomeRecents), el primer frame ya enseña la última lista', (
    tester,
  ) async {
    final storage = MemoryColdStartStorage();
    final connManager = await manager(tester);
    final first = process(ColdStartStore(storage: storage));
    await readOnce(tester, connManager, first);
    await endProcess(tester, first);

    // A relaunch: a new store over the same disk, primed as main() does.
    final store = ColdStartStore(storage: storage);
    await tester.runAsync(() => primeHomeRecents(connManager, store));
    final chats = process(store);
    await pumpList(
      tester,
      manager: connManager,
      chats: chats,
      server: _Server(hang: true),
    );
    expect(find.text('Plan de la semana'), findsOneWidget);
    expect(find.text('Notas del viaje'), findsOneWidget);
    await endProcess(tester, chats);
  });

  testWidgets('al cambiar de perfil, el siguiente frame enseña la lista '
      'guardada del perfil nuevo y nunca la del anterior', (tester) async {
    final connManager = await manager(tester);
    final store = ColdStartStore(storage: MemoryColdStartStorage());
    final connection = connManager.getConnections().first;
    await keep(tester, store, connection.id, 'default', ['Chat de default']);
    await keep(tester, store, connection.id, 'research', ['Chat de research']);
    final chats = process(store);
    await pumpList(
      tester,
      manager: connManager,
      chats: chats,
      server: _Server(hang: true),
    );
    expect(find.text('Chat de default'), findsOneWidget);

    await tester.runAsync(
      () => connManager.setActiveProfile(connection.id, 'research'),
    );
    await tester.pump();
    expect(find.text('Chat de research'), findsOneWidget);
    expect(find.text('Chat de default'), findsNothing);
    await endProcess(tester, chats);
  });

  testWidgets('no cruza: lo guardado de otro perfil o de otra instancia no '
      'se pinta nunca', (tester) async {
    final connManager = await manager(tester);
    final store = ColdStartStore(storage: MemoryColdStartStorage());
    final [connection, other] = connManager.getConnections();
    await keep(tester, store, connection.id, 'research', ['Chat de research']);
    await keep(tester, store, other.id, 'default', ['Chat de otra instancia']);
    final chats = process(store);
    await pumpList(
      tester,
      manager: connManager,
      chats: chats,
      server: _Server(hang: true),
    );
    await settle(tester);
    expect(find.text('Chat de research'), findsNothing);
    expect(find.text('Chat de otra instancia'), findsNothing);
    await endProcess(tester, chats);
  });

  testWidgets('si la primera comprobación falla, se ve «no se llega» como '
      'antes aunque se pintara la lista guardada', (tester) async {
    final connManager = await manager(tester);
    final chats = process(ColdStartStore(storage: MemoryColdStartStorage()));
    await readOnce(tester, connManager, chats);
    await tester.pumpWidget(const SizedBox.shrink());

    await pumpList(
      tester,
      manager: connManager,
      chats: chats,
      server: _Server(down: true),
    );
    expect(find.text('Plan de la semana'), findsOneWidget);
    // Two failed probes, 3 s apart (ConnectionHealthTracker).
    for (var i = 0; i < 100; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text("Can't reach your Hermes"), findsOneWidget);
    await endProcess(tester, chats);
  });
}
