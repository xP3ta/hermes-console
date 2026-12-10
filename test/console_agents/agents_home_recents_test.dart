// Server agents' threads among Home's recent chats: dated with them, named by
// their agent and folder, opened as threads, never in «Ahora» or in the
// single-chat widget's choices. The hub's probe is injected; no socket.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_bridge.dart';
import 'package:hermes_android/core/console_agents/console_agents_bridge_contract.dart';
import 'package:hermes_android/core/console_agents/console_agents_client.dart';
import 'package:hermes_android/core/console_agents/console_agents_directory.dart';
import 'package:hermes_android/core/console_agents/console_agents_hub.dart';
import 'package:hermes_android/core/console_agents/console_agents_models.dart';
import 'package:hermes_android/core/console_agents/ui/agent_thread_screen.dart';
import 'package:hermes_android/core/home/board/home_board_data.dart';
import 'package:hermes_android/core/home/board/home_board_model.dart';
import 'package:hermes_android/core/home/board/home_board_sheets.dart';
import 'package:hermes_android/core/home/home_now.dart';
import 'package:hermes_android/core/screens/home_dashboard_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/home_chat_finders.dart';
import '../support/test_api_client.dart';

double _minutesAgo(int minutes) =>
    DateTime.now().subtract(Duration(minutes: minutes)).millisecondsSinceEpoch /
    1000;

const _id = 'cas_AAAAAAAAAAAAAAAAAAAAAA';

Map<String, Object> _thread() => {
  'id': _id,
  'agent': 'claude',
  'cwd': '/srv/projects/app',
  'title': 'Arreglar tests',
  'agent_session': 'ses_1',
  'model': '',
  'state': 'idle',
  'created_at': _minutesAgo(900),
  'updated_at': _minutesAgo(800),
  'last_seq': 0,
};

class _Agents extends ConsoleAgentsClient {
  _Agents({
    required super.resolveEndpoint,
    required super.bearer,
    required super.readOnly,
  });

  @override
  void start() {}

  @override
  Future<List<ConsoleAgent>> listAgents({bool refresh = false}) async => [
    const ConsoleAgent(
      id: 'claude',
      label: 'Claude Code',
      kind: 'builtin',
      custom: false,
      program: 'claude',
      installed: true,
      login: 'claude auth login',
      install: 'install claude',
      mark: 'claude',
      continues: true,
      asksChecked: true,
    ),
  ];

  @override
  Future<List<AgentSession>> listSessions({
    String? agent,
    String? cwd,
    double? before,
    int? limit,
  }) async => [AgentSession.fromJson(_thread())!];
}

ConsoleAgentsHub _hub() => ConsoleAgentsHub(
  bearerSource: (_) =>
      (bearer: ({bool forceRefresh = false}) async => null, close: () {}),
  healthProbe: (_) async => false,
  overlayProbe: () async => false,
  bridgeProbe: (_, _, _) async => const ConsoleAgentsBridgeStatus(
    ConsoleAgentsBridgeState.ready,
    service: ConsoleAgentsBridgeService.ready,
    mode: ConsoleAgentsMode.personal,
  ),
  clientFactory: (endpoint, bearer, readOnly) =>
      _Agents(resolveEndpoint: endpoint, bearer: bearer, readOnly: readOnly),
);

class _ListOnlyClient extends ApiClient {
  _ListOnlyClient(this.sessions)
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

Session _chat(String id, int minutes) => Session(
  id: id,
  title: 'Chat $id',
  model: 'm',
  source: 'mobile',
  messageCount: 2,
  isActive: false,
  preview: 'Preview $id',
  startedAt: _minutesAgo(minutes),
);

void main() {
  useRecentsHomeBoard();
  TestWidgetsFlutterBinding.ensureInitialized();
  const secureChannel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );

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

  testWidgets('a thread is dated among the recents with its agent and folder, '
      'and opens as a thread', (tester) async {
    tester.view.physicalSize = const Size(400, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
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
    final hub = _hub();
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        theme: AppTheme.fromId('dark'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        home: HomeDashboardScreen(
          connManager: manager,
          clientFactory: (_) =>
              _ListOnlyClient([_chat('new', 780), _chat('old', 840)]),
          agentsDirectory: ConsoleAgentsDirectory(hub: hub),
        ),
      ),
    );
    final row = find.byKey(const ValueKey('home-continue-console-agent:$_id'));
    for (var i = 0; i < 60 && row.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(row, findsOneWidget);
    expect(
      find.descendant(
        of: row,
        matching: find.textContaining('Claude Code', findRichText: true),
      ),
      findsWidgets,
    );
    double top(String key) =>
        tester.getTopLeft(find.byKey(ValueKey('home-continue-$key'))).dy;
    expect(top('new'), lessThan(top('console-agent:$_id')));
    expect(top('console-agent:$_id'), lessThan(top('old')));

    await tester.tap(row);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(AgentThreadScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 30));
  });

  test('a server agent’s row is only in the recents: not in «Ahora» nor in the '
      'single-chat widget’s choices', () {
    final at = DateTime(2026, 11, 27);
    final chats = [
      HomeChatItem(key: 'h', title: 'Hermes', preview: '', at: at, ref: 'h'),
    ];
    final recents = [
      ...chats,
      HomeChatItem(
        key: 'console-agent:a',
        title: 'Agente',
        preview: '~/app',
        at: at,
        serverAgent: 'Claude Code',
        ref: 'a',
      ),
    ];
    final data = HomeBoardData(
      now: at,
      chats: chats,
      recents: recents,
    ).withGlance();
    expect(data.recents, recents);
    expect(HomeBoardData(now: at, chats: chats).recents, chats);
    expect(data.nowBoard.recent.map((r) => r.key), hasLength(1));
    expect(homeWidgetTargets(HomeWidgetKind.chat, data).map((t) => t.$1), [
      'h',
    ]);
  });
}
