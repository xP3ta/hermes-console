// The clients' review r2 (A-1, A-3, A-4, A-7) on the screens: Home keeps every
// Hermes chat for «Ahora» and the widgets; Conversations dates a thread among
// the Hermes pages read, counts it, keeps it while selecting, shows it only
// under the main bot and says why it cannot be opened. No socket: the hub's
// probe is injected and the client is a fake.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_bridge.dart';
import 'package:hermes_android/core/console_agents/console_agents_bridge_contract.dart';
import 'package:hermes_android/core/console_agents/console_agents_client.dart';
import 'package:hermes_android/core/console_agents/console_agents_directory.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_hub.dart';
import 'package:hermes_android/core/console_agents/console_agents_models.dart';
import 'package:hermes_android/core/home/board/home_board_model.dart';
import 'package:hermes_android/core/home/board/home_board_sheets.dart';
import 'package:hermes_android/core/home/board/home_board_view.dart';
import 'package:hermes_android/core/screens/home_dashboard_screen.dart';
import 'package:hermes_android/core/screens/session_list_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/global_activity_aggregate.dart';
import 'package:hermes_android/core/services/session_repository.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/home_chat_finders.dart';
import '../support/test_api_client.dart';

double _secondsAgo(num seconds) =>
    DateTime.now().millisecondsSinceEpoch / 1000 - seconds;

AgentSession _thread(String name, double updatedAt) => AgentSession.fromJson({
  'id': 'cas_${name.padRight(22, 'A')}',
  'agent': 'claude',
  'cwd': '/srv/projects/app',
  'title': 'Hilo $name',
  'agent_session': 'ses_1',
  'model': '',
  'state': 'idle',
  'created_at': updatedAt,
  'updated_at': updatedAt,
  'last_seq': 0,
})!;

String _rowKey(String name) => 'agent-chat-cas_${name.padRight(22, 'A')}';

class _Agents extends ConsoleAgentsClient {
  _Agents(
    this.threads, {
    required super.resolveEndpoint,
    required super.bearer,
    required super.readOnly,
  });

  final List<AgentSession> threads;

  @override
  void start() {}

  @override
  Future<List<ConsoleAgent>> listAgents({bool refresh = false}) async => [];

  @override
  Future<List<AgentSession>> listSessions({
    String? agent,
    String? cwd,
    double? before,
    int? limit,
  }) async => threads;
}

class _Hub extends ConsoleAgentsHub {
  _Hub(List<AgentSession> threads)
    : super(
        bearerSource: (_) =>
            (bearer: ({bool forceRefresh = false}) async => null, close: () {}),
        healthProbe: (_) async => false,
        overlayProbe: () async => false,
        bridgeProbe: (_, _, _) async => const ConsoleAgentsBridgeStatus(
          ConsoleAgentsBridgeState.ready,
          service: ConsoleAgentsBridgeService.ready,
          mode: ConsoleAgentsMode.personal,
        ),
        clientFactory: (endpoint, bearer, readOnly) => _Agents(
          threads,
          resolveEndpoint: endpoint,
          bearer: bearer,
          readOnly: readOnly,
        ),
      );

  /// The connection can no longer have a client.
  bool refuse = false;

  @override
  ConsoleAgentsLease acquire(SavedConnection connection) {
    if (refuse) {
      throw const ConsoleAgentsException(ConsoleAgentsFailureKind.badEndpoint);
    }
    return super.acquire(connection);
  }
}

class _HomeClient extends ApiClient {
  _HomeClient(this.sessions)
    : super(
        baseUrl: 'https://hermes.example.org',
        apiKey: 'test-key',
        httpClient: MockClient((_) async => http.Response('{}', 404)),
        profileDashboard: testDashboardClient(
          baseUrl: 'https://hermes.example.org',
          httpClient: MockClient((_) async => http.Response('{}', 404)),
        ),
      );

  final List<Session> sessions;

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
  }) async => List<Session>.of(sessions);

  @override
  void close() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const secureChannel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );
  final es = StringsEs();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, (call) async {
          if (call.method == 'readAll') return <String, String>{};
          return null;
        });
  });

  tearDown(() {
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, null);
  });

  Widget app(Widget home) => MaterialApp(
    locale: const Locale('es'),
    theme: AppTheme.fromId('dark'),
    localizationsDelegates: Strings.localizationsDelegates,
    supportedLocales: Strings.supportedLocales,
    home: home,
  );

  void size(WidgetTester tester, double height) {
    tester.view.physicalSize = Size(400, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Future<void> settle(WidgetTester tester, [int frames = 40]) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 25));
    }
  }

  group('Home', () {
    useRecentsHomeBoard();

    testWidgets('newer threads never push a Hermes chat out of «Ahora», the '
        'summary or the single-chat widget', (tester) async {
      size(tester, 1200);
      final manager = await ConnectionManager.create(
        await SharedPreferences.getInstance(),
      );
      await manager.saveConnection(
        'QA',
        'https://hermes.example.org',
        443,
        'test-key',
        kind: InstanceKind.vps,
      );
      await manager.setActiveConnection(manager.getConnections().single.id);
      final chats = [
        for (var i = 0; i < 40; i++)
          Session(
            id: 'h$i',
            title: 'Chat $i',
            model: 'm',
            source: 'mobile',
            messageCount: 2,
            isActive: false,
            preview: 'Preview $i',
            startedAt: _secondsAgo(40000 + i * 600),
          ),
      ];
      final threads = [
        for (var i = 0; i < 30; i++) _thread('t$i', _secondsAgo(60 + i)),
      ];
      await tester.pumpWidget(
        app(
          HomeDashboardScreen(
            connManager: manager,
            clientFactory: (_) => _HomeClient(chats),
            agentsDirectory: ConsoleAgentsDirectory(hub: _Hub(threads)),
          ),
        ),
      );
      HomeBoardView? board() => find
          .byType(HomeBoardView)
          .evaluate()
          .map((e) => e.widget as HomeBoardView)
          .firstOrNull;
      for (
        var i = 0;
        i < 80 &&
            !(board()?.data.recents.any((c) => c.serverAgent != null) ?? false);
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      final data = board()!.data;
      final hermes = [for (var i = 0; i < 40; i++) 'h$i'];
      expect(data.chats.map((c) => c.key), hermes);
      expect(data.chat('h15'), isNotNull);
      expect(
        homeWidgetTargets(HomeWidgetKind.chat, data).map((t) => t.$1),
        hermes,
      );
      // The recents rows: the newest threads among the first rows, and every
      // Hermes chat still there, in order.
      expect(
        data.recents.where((c) => c.serverAgent == null).map((c) => c.key),
        hermes,
      );
      expect(data.recents.first.serverAgent, isNotNull);
      expect(
        data.recents.where((c) => c.serverAgent != null).length,
        lessThanOrEqualTo(8),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 90));
    });
  });

  group('Conversations', () {
    // 20 Hermes chats of the last minutes, then 20 of long ago on a second
    // page.
    Map<String, Object?> row(String id, double at) => {
      'id': id,
      '_lineage_root_id': id,
      'title': 'Hermes $id',
      'preview': '',
      'model': 'm',
      'source': 'cli',
      'message_count': 4,
      'is_active': false,
      'started_at': at,
      'ended_at': at,
      'last_active': at,
      'archived': false,
      'profile': 'default',
    };

    final first = [
      for (var i = 0; i < 20; i++) row('new$i', _secondsAgo(90000 + i * 60)),
    ];
    final second = [
      for (var i = 0; i < 20; i++) row('old$i', _secondsAgo(900000 + i * 60)),
    ];
    final threads = [
      _thread('now', _secondsAgo(1)),
      // Between the two pages.
      _thread('mid', _secondsAgo(500000)),
      // Older than every Hermes chat.
      _thread('last', _secondsAgo(2000000)),
    ];
    var secondAsked = 0;

    Future<ConnectionManager> pump(WidgetTester tester, _Hub hub) async {
      secondAsked = 0;
      final manager = await ConnectionManager.create(
        await SharedPreferences.getInstance(),
      );
      final aggregate = GlobalActivityAggregate.inMemory();
      addTearDown(aggregate.dispose);
      final dashboard = DashboardClient(
        host: 'hermes.example.org',
        useHttps: true,
        manualToken: 'dashboard-token',
        httpClientOverride: MockClient((request) async {
          if (request.url.path != '/api/sessions') {
            return http.Response('{}', 404);
          }
          final offset = int.parse(
            request.url.queryParameters['offset'] ?? '0',
          );
          if (offset > 0) secondAsked++;
          return http.Response(
            jsonEncode({
              'sessions': offset == 0 ? first : second,
              'total': 40,
              'limit': 20,
              'offset': offset,
            }),
            200,
          );
        }),
      );
      final gateway = testApiClient(
        baseUrl: 'http://127.0.0.1:8642',
        connectionId: 'agents-r2',
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );
      final repository = SessionRepository(dashboard, gateway);
      addTearDown(() {
        repository.close();
        dashboard.close();
      });
      await tester.pumpWidget(
        app(
          SessionListScreen(
            connection: SavedConnection(
              id: 'agents-r2',
              label: 'r2',
              host: 'hermes.example.org',
              port: 443,
              apiKey: '',
              useHttps: true,
            ),
            connManager: manager,
            clientOverride: gateway,
            repositoryOverride: repository,
            globalActivityOverride: aggregate,
            agentsDirectory: ConsoleAgentsDirectory(hub: hub),
          ),
        ),
      );
      await settle(tester, 80);
      return manager;
    }

    Finder thread(String name) =>
        find.byKey(ValueKey(_rowKey(name)), skipOffstage: false);

    testWidgets('a thread older than the Hermes chats read waits for their '
        'page', (tester) async {
      // Tall enough to build every row.
      size(tester, 6000);
      await pump(tester, _Hub(threads));
      expect(find.text('Hermes new19'), findsOneWidget);
      expect(thread('now'), findsOneWidget);
      expect(thread('mid'), findsNothing);
      expect(thread('last'), findsNothing);
      expect(secondAsked, 0);

      size(tester, 700);
      await settle(tester, 10);
      for (var i = 0; i < 12 && secondAsked == 0; i++) {
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
        await settle(tester, 10);
      }
      expect(secondAsked, 1);
      size(tester, 9000);
      await settle(tester, 60);
      // L11: the Hermes chats closed over a week ago fold into «Terminados»
      // at the foot; opened, the second page's are there.
      await tester.tap(find.byKey(const ValueKey('session-settled-shelf')));
      await settle(tester, 10);
      expect(find.text('Hermes old19'), findsOneWidget);
      // The list is complete: every thread is dated in it.
      expect(thread('mid'), findsOneWidget);
      expect(thread('last'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 90));
    });

    testWidgets('the header counts it, selecting keeps it in place without '
        'picking it, and the merge is not redone on every build', (
      tester,
    ) async {
      size(tester, 2400);
      await pump(tester, _Hub(threads));
      expect(find.textContaining(es.screenChatsSubtitleToday(1)), findsOne);

      final merges = SessionListScreen.debugAgentMerges;
      for (var i = 0; i < 5; i++) {
        tester.element(find.byType(SessionListScreen)).markNeedsBuild();
        (tester.state(find.byType(SessionListScreen)) as dynamic).setState(
          () {},
        );
        await tester.pump();
      }
      expect(SessionListScreen.debugAgentMerges, merges);

      final before = tester.getTopLeft(find.text('Hermes new0'));
      await tester.tap(find.byTooltip(es.slMoreOptions));
      await settle(tester, 20);
      await tester.tap(find.text(es.slSelectMany));
      await settle(tester, 20);
      expect(thread('now'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Hermes new0')).dy,
        closeTo(before.dy, 8),
      );
      await tester.tap(thread('now'), warnIfMissed: false);
      await settle(tester, 10);
      await tester.tap(find.byKey(const ValueKey('session-selection-all')));
      await settle(tester, 10);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('session-selection-count')),
          matching: find.textContaining('20'),
          matchRoot: true,
        ),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 90));
    });

    // A conversation with an agent belongs to no bot: since the 1.5.0 harness
    // (pending polish «hilos solo bajo el bot principal») it is under every one.
    testWidgets('under another bot the threads are listed too', (tester) async {
      size(tester, 2400);
      final manager = await pump(tester, _Hub(threads));
      expect(thread('now'), findsOneWidget);
      await manager.setActiveProfile('agents-r2', 'leo');
      await settle(tester, 80);
      expect(thread('now'), findsOneWidget);
      await manager.setActiveProfile('agents-r2', '');
      await settle(tester, 80);
      expect(thread('now'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 90));
    });

    testWidgets('a thread that cannot be opened says why', (tester) async {
      size(tester, 2400);
      final hub = _Hub(threads);
      await pump(tester, hub);
      hub.refuse = true;
      await tester.tap(thread('now'));
      await settle(tester, 20);
      expect(find.byType(SnackBar), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 90));
    });
  });
}
