// A «Te necesita» row on Home opens the chat of its thread, on its own
// server: never a list of threads (there is none any more). Mounted on the
// real HomeDashboardScreen, so the tap goes through its own opener.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_directory.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_navigation.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_screen.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/console_agents/work_servers_watch.dart';
import 'package:hermes_android/core/screens/home_dashboard_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../console_agents/support/hilos_redesign_support.dart';
import '../console_agents/support/work_fake_client.dart';
import '../support/test_api_client.dart';

class _NoChatsClient extends ApiClient {
  _NoChatsClient()
    : super(
        baseUrl: 'https://hermes.example.org',
        apiKey: 'test-key',
        httpClient: MockClient((_) async => http.Response('{}', 404)),
        profileDashboard: testDashboardClient(
          baseUrl: 'https://hermes.example.org',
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

/// Every route pushed over Home.
class _Pushed extends NavigatorObserver {
  final List<Route<dynamic>> routes = [];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null) routes.add(route);
  }
}

final _other = SavedConnection(
  id: 'c2',
  label: 'Casa',
  host: '127.0.0.2',
  port: 8642,
  apiKey: '',
  agentsUrl: 'http://127.0.0.2:9',
);

void main() {
  const secureChannel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );

  /// What the chat opener was asked: (server, profile, session).
  late List<(String, String, String?)> opened;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, (call) async {
          if (call.method == 'readAll') return <String, String>{};
          return null;
        });
    opened = [];
    debugWorkBotChatOpener =
        (_, connection, {required profile, session, prompt}) async =>
            opened.add((connection.id, profile, session));
  });

  tearDown(() {
    debugWorkBotChatOpener = null;
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, null);
  });

  /// The device with [connection] saved and active.
  Future<ConnectionManager> manager(SavedConnection connection) async {
    SharedPreferences.setMockInitialValues({
      'saved_connections': [jsonEncode(connection.toMap())],
    });
    final manager = await ConnectionManager.create(
      await SharedPreferences.getInstance(),
    );
    await manager.setActiveConnection(connection.id);
    return manager;
  }

  /// Home over [manager], its thread asks fed by [directory] (this server)
  /// and [WorkServersWatch.instance] (the others).
  Future<_Pushed> pumpHome(
    WidgetTester tester,
    ConnectionManager manager, {
    ConsoleAgentsDirectory? directory,
  }) async {
    tester.view.physicalSize = const Size(400, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final pushed = _Pushed();
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        theme: AppTheme.fromId('dark'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        navigatorObservers: [pushed],
        home: HomeDashboardScreen(
          connManager: manager,
          clientFactory: (_) => _NoChatsClient(),
          agentsDirectory: directory,
        ),
      ),
    );
    return pushed;
  }

  /// Taps the «Te necesita» row [key] once Home shows it.
  Future<void> tapAsk(WidgetTester tester, String key) async {
    final row = find.byKey(ValueKey('home-now-ask-$key'));
    for (var i = 0; i < 60 && row.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(row, findsOneWidget);
    final open = find.byKey(ValueKey('home-now-open-$key'));
    await tester.tap(open.evaluate().isEmpty ? row : open);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  void expectNoListOfThreads(_Pushed pushed) {
    // The opener is the only way out: nothing else was pushed over Home,
    // no thread page and no «Hilos» list.
    expect(pushed.routes, isEmpty);
    expect(find.byType(WorkScreen), findsNothing);
    expect(find.text('Hilos'), findsNothing);
  }

  testWidgets('a need of another server opens its thread\'s chat there', (
    tester,
  ) async {
    final fake = FakeWork();
    serve(fake, [runningRow()], needs: [fileNeed()]);
    final watch = WorkServersWatch.instance = WorkServersWatch(
      connections: () => [_other],
      hub: () => fake.hub,
    )..sync();
    addTearDown(() {
      watch.dispose();
      WorkServersWatch.instance = null;
    });
    final pushed = await pumpHome(tester, await manager(fake.connection));
    await tapAsk(tester, 'thread:c2/need_apr_file');
    expect(opened, [('c2', 'atlas', chatSession)]);
    expectNoListOfThreads(pushed);
    await endWork(tester);
  });

  testWidgets('a need of this server opens its thread\'s chat', (tester) async {
    final fake = FakeWork();
    serve(fake, [runningRow()], needs: [fileNeed()]);
    final pushed = await pumpHome(
      tester,
      await manager(fake.connection),
      directory: ConsoleAgentsDirectory(hub: fake.hub),
    );
    await tapAsk(tester, 'thread:need_apr_file');
    expect(opened, [('c1', 'atlas', chatSession)]);
    expectNoListOfThreads(pushed);
    await endWork(tester);
    WorkFeed.disposeShared();
  });
}
