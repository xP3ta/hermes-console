// Coordinación (8 dic, punto 3): `openChatWithParent` monta la lista de
// Conversaciones DEBAJO de cada chat abierto desde Inicio o el cajón. Con su
// marca de `[lecturas]`, las lecturas del chat salían como `sessions` y
// falseaban la fila de Conversaciones. La lista solo marca su apertura cuando
// es la pantalla que se ve; abrir un chat empieza su propia carga, `chat`.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/navigation/chat_route.dart';
import 'package:hermes_android/core/screens/session_list_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/global_activity_aggregate.dart';
import 'package:hermes_android/core/services/screen_read_timing.dart';
import 'package:hermes_android/core/services/session_repository.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/main.dart' show hermesRouteObserver;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/test_api_client.dart';

const _connectionId = 'conn-read-timing-list';

SavedConnection _connection() => SavedConnection(
  id: _connectionId,
  label: 'read timing list',
  host: '127.0.0.1',
  port: 8642,
  apiKey: 'key',
  dashboardUrl: 'http://127.0.0.1:9119',
  kind: InstanceKind.vps,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const secureChannel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    final secureValues = <String, String>{};
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, (call) async {
          final args = call.arguments is Map
              ? Map<Object?, Object?>.from(call.arguments as Map)
              : const <Object?, Object?>{};
          switch (call.method) {
            case 'write':
              secureValues[args['key'] as String] = args['value'] as String;
              return null;
            case 'read':
              return secureValues[args['key']];
            case 'readAll':
              return Map<String, String>.of(secureValues);
            case 'delete':
              secureValues.remove(args['key']);
              return null;
          }
          return null;
        });
  });

  tearDown(() {
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, null);
  });

  Future<void> settle(WidgetTester tester) async {
    for (var attempt = 0; attempt < 30; attempt++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }


  Future<SessionListScreen Function()> listOf(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final gateway = testApiClient(
      baseUrl: 'http://127.0.0.1:8642',
      connectionId: _connectionId,
      httpClient: MockClient((request) async => http.Response('{}', 200)),
    );
    final dashboard = DashboardClient(
      host: '127.0.0.1',
      port: 9119,
      manualToken: 'dashboard-token',
      httpClientOverride: MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/api/sessions') {
          return http.Response(
            jsonEncode({
              'sessions': <Object>[],
              'total': 0,
              'limit': 50,
              'offset': 0,
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      }),
    );
    final repository = SessionRepository(dashboard, gateway);
    addTearDown(() {
      repository.close();
      dashboard.close();
    });
    final manager = await ConnectionManager.create(
      await SharedPreferences.getInstance(),
    );
    final aggregate = GlobalActivityAggregate.inMemory();
    addTearDown(aggregate.dispose);
    return () => SessionListScreen(
      connection: _connection(),
      connManager: manager,
      clientOverride: gateway,
      repositoryOverride: repository,
      globalActivityOverride: aggregate,
    );
  }

  Widget app(Widget home) => MaterialApp(
    locale: const Locale('es'),
    theme: AppTheme.fromId('dark'),
    localizationsDelegates: Strings.localizationsDelegates,
    supportedLocales: Strings.supportedLocales,
    navigatorObservers: [hermesRouteObserver],
    home: home,
  );

  List<String> capture() {
    ScreenReadTiming.reset();
    final lines = <String>[];
    ScreenReadTiming.log = lines.add;
    addTearDown(ScreenReadTiming.reset);
    return lines;
  }

  Iterable<String> opened(List<String> lines) =>
      lines.where((l) => l.contains(' abierta '));

  testWidgets('la lista que se ve empieza su carga «sessions»', (tester) async {
    final list = await listOf(tester);
    final lines = capture();
    await tester.pumpWidget(app(list()));
    await settle(tester);
    expect(opened(lines), hasLength(1));
    expect(opened(lines).single, contains(' sessions abierta '));
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  testWidgets('la lista montada debajo de un chat no marca «sessions»: el '
      'chat empieza su propia carga', (tester) async {
    final list = await listOf(tester);
    await tester.pumpWidget(
      app(
        Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => openChatWithParent<void>(
                context,
                parentBuilder: (_) => list(),
                builder: (_) => const Scaffold(body: Text('a chat')),
              ),
              child: const Text('open chat'),
            ),
          ),
        ),
      ),
    );
    await settle(tester);
    final lines = capture();
    await tester.tap(find.text('open chat'));
    await settle(tester);
    expect(find.text('a chat'), findsOneWidget);
    expect(opened(lines).where((l) => l.contains(' sessions ')), isEmpty);
    expect(opened(lines).single, contains(' chat abierta '));
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  // Coordinación (01:54, punto 4): back from that chat the list is the
  // screen shown; its return refresh is its own load, not the chat's.
  testWidgets('volver del chat a la lista empieza la carga «sessions»', (
    tester,
  ) async {
    final list = await listOf(tester);
    await tester.pumpWidget(
      app(
        Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => openChatWithParent<void>(
                context,
                parentBuilder: (_) => list(),
                builder: (_) => const Scaffold(body: Text('a chat')),
              ),
              child: const Text('open chat'),
            ),
          ),
        ),
      ),
    );
    await settle(tester);
    await tester.tap(find.text('open chat'));
    await settle(tester);
    final lines = capture();
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await settle(tester);
    expect(find.text('a chat'), findsNothing);
    expect(opened(lines), hasLength(1), reason: '$lines');
    expect(opened(lines).single, contains(' sessions abierta '));
    final fetch = lines.where((l) => l.contains('GET /api/sessions pedida'));
    expect(fetch, isNotEmpty, reason: '$lines');
    expect(fetch, everyElement(contains(' sessions GET /api/sessions ')));
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });
}
