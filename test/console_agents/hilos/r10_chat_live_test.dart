// The thread IS the profile's chat (plan points 7, 8, 11): the real
// ChatScreen with the Hilos layer mounted. The profile's own live turn
// («Trabajando» card, its window of tools with the connector) shows exactly
// as in any chat while its agents work, with one quiet line (family T: no
// card any more) where it delegated and the tiny pill above the composer —
// also with a permission pill, with the keyboard up and on a wide window. A turn the
// server starts by itself (a wake line) streams live the same way.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hermes_android/core/console_agents/console_agents_directory.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_agent_chat.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_chat_band.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_clock.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/design/ambient_backdrop.dart';
import 'package:hermes_android/core/models/desktop_session_snapshot.dart';
import 'package:hermes_android/core/screens/chat_screen.dart';
import 'package:hermes_android/core/widgets/workspace/chat_workspace.dart';
import 'package:hermes_android/core/widgets/workspace/chat_workspace_host.dart';
import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/services/app_lock.dart';
import 'package:hermes_android/core/services/approval_policy.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/font_size_service.dart';
import 'package:hermes_android/core/services/notifications/notification_service.dart';
import 'package:hermes_android/core/services/secure_storage.dart';
import 'package:hermes_android/core/services/sftp_transfer_service.dart';
import 'package:hermes_android/core/services/ssh_manager.dart';
import 'package:hermes_android/core/services/ssh_session_service.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';
import 'package:hermes_android/core/services/turn_outbox_store.dart';
import 'package:hermes_android/core/widgets/chat/live_turn_window.dart';
import 'package:hermes_android/main.dart';

import '../../support/test_api_client.dart';
import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';

const _runtime = 'runtime-hilos-r10';

class _Gateway
    implements HermesDesktopGateway, HermesDesktopSessionLifecycleGateway {
  final StreamController<TuiGatewayEvent> _events =
      StreamController<TuiGatewayEvent>.broadcast();

  @override
  Stream<TuiGatewayEvent> get events => _events.stream;

  @override
  bool get isConnected => true;

  @override
  Future<void> connect() async {}

  @override
  Future<DesktopSessionBinding> resumeSession(
    String storedSessionId, {
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) async => DesktopSessionBinding(
    runtimeSessionId: _runtime,
    storedSessionId: storedSessionId,
    created: false,
  );

  @override
  Future<DesktopSessionSnapshot> resumeExisting(
    String storedSessionId, {
    String profile = '',
    bool omitMessages = false,
    bool deferHistory = false,
  }) async => DesktopSessionSnapshot(
    runtimeSessionId: _runtime,
    storedSessionId: storedSessionId,
    created: false,
  );

  @override
  Future<DesktopSessionSnapshot> createForFirstSubmit({
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) async => const DesktopSessionSnapshot(
    runtimeSessionId: _runtime,
    storedSessionId: chatSession,
    created: true,
  );

  @override
  Future<void> submitPrompt(String runtimeSessionId, String text) async {}

  @override
  Future<void> steer(String runtimeSessionId, String text) async {}

  @override
  Future<void> interrupt(String runtimeSessionId) async {}

  @override
  Future<void> resolveApproval(
    String runtimeSessionId,
    String choice, {
    bool resolveAll = false,
    String? requestId,
  }) async {}

  void emit(String type, [Map<String, dynamic> payload = const {}]) {
    _events.add(
      TuiGatewayEvent(type: type, sessionId: _runtime, payload: payload),
    );
  }

  @override
  Future<void> close() async {
    if (!_events.isClosed) await _events.close();
  }
}

/// The chat's server: no dashboard on a reserved address, so nothing real
/// is ever asked.
SavedConnection _connection({bool dashboard = false}) => SavedConnection(
  id: 'c1',
  label: 'Mi servidor',
  host: '192.168.255.254',
  port: 8642,
  apiKey: 'test-key',
  agentsUrl: 'http://127.0.0.1:9',
  // The chat list reads its rows from a dashboard (mocked here).
  dashboardUrl: dashboard ? 'http://192.168.255.254:9' : null,
  kind: InstanceKind.vps,
);

Session _session() => Session(
  id: chatSession,
  title: 'Añadir línea a README',
  model: 'hermes-agent',
  source: 'mobile',
  messageCount: 0,
  isActive: true,
  preview: '',
  startedAt: 1795799990,
);

ApiClient _api() => testApiClient(
  baseUrl: 'http://192.168.255.254:8642',
  httpClient: MockClient((_) async => http.Response('not found', 404)),
);

/// The owner asked; the profile delegated (its `work_create` step).
List<Map<String, dynamic>> _history() => [
  {
    'role': 'assistant',
    'content': 'Vale. Se lo encargo a Claude y después lo revisa Codex.',
    'created_at': 1795799996,
    '_activity_trace': [
      {
        'kind': 'tool',
        'label': 'work_create',
        'status': 'done',
        'detail': 'Arreglar el inicio de sesión',
        'timestamp': 1795799995,
        'completed_at': 1795799996,
      },
    ],
  },
  {
    'role': 'user',
    'content': 'Añade una línea al final del README y que Codex lo revise.',
    'created_at': 1795799990,
  },
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final secureStore = <String, String>{};

  void mockChannel(String name) {
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MethodChannel(name), (_) async => null);
  }

  setUpAll(() async {
    if (shotsWanted) await loadAppFonts();
  });

  setUp(() {
    secureStore.clear();
    TurnOutboxStore.resetSerializationForTesting();
    debugWorkNow = () => DateTime.fromMillisecondsSinceEpoch(1795800170 * 1000);
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          (call) async {
            final args =
                (call.arguments as Map?)?.cast<String, dynamic>() ?? {};
            switch (call.method) {
              case 'write':
                secureStore[args['key'] as String] = args['value'] as String;
                return null;
              case 'read':
                return secureStore[args['key'] as String];
              case 'delete':
                secureStore.remove(args['key'] as String);
                return null;
              case 'readAll':
                return Map<String, String>.from(secureStore);
              case 'containsKey':
                return secureStore.containsKey(args['key'] as String);
            }
            return null;
          },
        );
    mockChannel('dexterous.com/flutter/local_notifications');
    mockChannel('flutter_foreground_task/methods');
    mockChannel('flutter_foreground_task/background');
    final support = Directory.systemTemp.createTempSync('hilos-r10-');
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (_) async => support.path);
    addTearDown(() {
      TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProvider, null);
      if (support.existsSync()) support.deleteSync(recursive: true);
    });
  });

  tearDown(() {
    ConsoleAgentsDirectory.instance = null;
    debugWorkNow = DateTime.now;
    debugWorkTurnReader = null;
  });

  Future<({ActiveChat chat, _Gateway gateway, FakeWork env})> pumpChat(
    WidgetTester tester, {
    Size size = const Size(412, 915),
    List<Map<String, dynamic>>? works,
    List<Map<String, dynamic>> needs = const [],
    Widget Function(
      SavedConnection connection,
      ConnectionManager manager,
      ActiveChatService chats,
    )?
    page,
    bool dashboard = false,
  }) async {
    HermesAmbient.enabled = false;
    addTearDown(() => HermesAmbient.enabled = true);
    tester.platformDispatcher.localesTestValue = [const Locale('es')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final env = FakeWork();
    serve(env, works ?? [workingRow()], needs: needs);
    ConsoleAgentsDirectory.instance = ConsoleAgentsDirectory(hub: env.hub);
    debugWorkTurnReader = (_, _, _) async => const [];

    SharedPreferences.setMockInitialValues({'onboarding_done': true});
    final prefs = await SharedPreferences.getInstance();
    final connectionManager = await ConnectionManager.create(prefs);
    final secureStorage = SecureStorage();
    final activeChats = ActiveChatService();
    final connection = _connection(dashboard: dashboard);
    final gateway = _Gateway();
    final chat = activeChats.attach(
      connection: connection,
      sessionId: chatSession,
      sessionTitle: 'Añadir línea a README',
      api: _api(),
      desktopGateway: gateway,
      disableForegroundKeepAlive: true,
    );
    chat
      ..internalMessagesForTesting = _history()
      ..messagesLoaded = true;

    await tester.pumpWidget(
      HermesApp(
        connManager: connectionManager,
        appLock: AppLockService(prefs),
        approvalPolicy: ApprovalPolicyService(prefs),
        fontSize: FontSizeService(prefs),
        sshManager: SshManager(secureStorage, connectionManager),
        sftpTransfers: SftpTransferService(
          SshManager(secureStorage, connectionManager),
          NotificationService(prefs),
        ),
        sshSessions: SshSessionService(
          SshManager(secureStorage, connectionManager),
        ),
        notifications: NotificationService(prefs),
        activeChats: activeChats,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    final navigatorContext = tester.element(find.byType(Navigator).first);
    Navigator.of(navigatorContext).push(
      MaterialPageRoute(
        builder: (_) =>
            page?.call(connection, connectionManager, activeChats) ??
            ChatScreen(connection: connection, session: _session()),
      ),
    );
    // The feed's first read, then the chat's rows with the cards.
    for (var i = 0; i < 24; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
    return (chat: chat, gateway: gateway, env: env);
  }

  /// The profile's own turn, started by the server (a wake line): the same
  /// path as any turn this phone did not send.
  Future<void> startProfileTurn(
    WidgetTester tester,
    ActiveChat chat,
    _Gateway gateway,
  ) async {
    chat.beginExternallyObservedDesktopTurnForTesting(
      const DesktopSessionSnapshot(
        runtimeSessionId: _runtime,
        storedSessionId: chatSession,
        created: false,
        running: true,
        status: 'working',
      ),
    );
    gateway.emit('message.start');
    gateway.emit('tool.start', const {
      'tool_id': 'status-1',
      'name': 'work_status',
      'args': {'work': runningWork},
    });
    gateway.emit('tool.complete', const {
      'tool_id': 'status-1',
      'name': 'work_status',
      'result': {'ok': true},
    });
    gateway.emit('tool.start', const {
      'tool_id': 'read-1',
      'name': 'read_file',
      'args': {'path': 'README.md'},
    });
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
  }

  Future<void> unmount(WidgetTester tester, [_Gateway? gateway]) async {
    // The profile's turn ends before the chat goes.
    gateway?.emit('message.complete', const {'text': 'Hecho.'});
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(const SizedBox.shrink());
    WorkFeed.disposeShared();
    await tester.pump(const Duration(seconds: 5));
  }

  final liveTurn = find.byType(LiveTurnWindow);
  // The one work pill over Hermes' box (owner's v30): the thread's agents
  // are counted in it, the band draws none.
  final pill = find.byKey(const ValueKey('work-pill'));
  final pillAgents = find.descendant(
    of: pill,
    matching: find.byKey(const ValueKey('work-pill-agents')),
  );
  // Family T: where the profile delegated, one quiet line, no card.
  final card = find.byKey(const ValueKey('work-chat-line'));

  testWidgets('the profile\'s live turn, its agents\' cards and the pill, '
      'together (a turn the server started streams live)', (tester) async {
    final (:chat, :gateway, env: _) = await pumpChat(tester);
    expect(find.byType(WorkChatBand), findsOneWidget);
    expect(card, findsOneWidget);
    expect(pill, findsOneWidget);
    expect(pillAgents, findsOneWidget);
    await startProfileTurn(tester, chat, gateway);
    expect(chat.isStreaming, isTrue);
    expect(liveTurn, findsOneWidget, reason: 'the profile works, live');
    expect(card, findsOneWidget);
    expect(pill, findsOneWidget);
    expect(pillAgents, findsOneWidget);
    await shoot(tester, find.byType(ChatScreen), 'mobile-1-chat-live-pill');
    // The «Agentes» sheet over it.
    await tester.tap(pill);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
    expect(find.byKey(const ValueKey('work-agents-sheet')), findsOneWidget);
    await shoot(tester, find.byType(Navigator).first, 'mobile-2-agents-sheet');
    expect(tester.takeException(), isNull);
    await unmount(tester, gateway);
  });

  testWidgets('asking permission and the keyboard up hide no live turn', (
    tester,
  ) async {
    final (:chat, :gateway, env: _) = await pumpChat(
      tester,
      works: [runningRow()],
      needs: [fileNeed()],
    );
    await startProfileTurn(tester, chat, gateway);
    expect(
      find.byKey(const ValueKey('work-permission-need_apr_file')),
      findsOneWidget,
    );
    expect(liveTurn, findsOneWidget);
    expect(card, findsOneWidget);
    await shoot(tester, find.byType(ChatScreen), 'mobile-3-chat-permission');
    // The keyboard: the composer takes focus.
    await tester.tap(find.byType(EditableText).last);
    await tester.pump(const Duration(milliseconds: 300));
    expect(liveTurn, findsOneWidget);
    expect(
      find.byKey(const ValueKey('work-permission-need_apr_file')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await unmount(tester, gateway);
  });

  testWidgets('a wide window (900×560): both still there', (tester) async {
    final (:chat, :gateway, env: _) = await pumpChat(
      tester,
      size: const Size(900, 560),
    );
    await startProfileTurn(tester, chat, gateway);
    expect(liveTurn, findsOneWidget);
    expect(pill, findsOneWidget);
    expect(tester.takeException(), isNull);
    await unmount(tester, gateway);
  });

  testWidgets('entering an agent: its chat full screen, back to the profile', (
    tester,
  ) async {
    final (chat: _, gateway: _, :env) = await pumpChat(tester);
    env.client.answers['session.resume'] = (params) => {
      'session': {
        'id': params['session'],
        'agent': 'claude',
        'cwd': '/home/me/work/tienda',
        'state': 'running',
        'title': 'Arreglar el inicio de sesión',
      },
      'events': [
        for (final (i, (type, payload)) in [
          (
            'user.message',
            {
              'id': 'w-brief-1',
              'text': 'Añade una línea al final del README.',
              'from': {'kind': 'bot', 'label': 'Atlas'},
            },
          ),
          ('turn.start', <String, dynamic>{}),
          (
            'tool.start',
            {'tool_id': 't1', 'name': 'read_file', 'detail': 'README.md'},
          ),
          ('tool.end', {'tool_id': 't1', 'ok': true, 'ms': 800}),
          (
            'tool.start',
            {'tool_id': 't2', 'name': 'edit_file', 'detail': 'README.md'},
          ),
        ].indexed)
          {
            'seq': i + 1,
            'ts': 1795800121.0 + i * 8,
            'type': type,
            'payload': payload,
          },
      ],
      'more': false,
      'open_approvals': <Object>[],
      'running': true,
    };
    // Family T: the line is not a way in; the pill, then the agent's row in
    // «Agentes», is.
    await tester.tap(pill);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
    await tester.tap(
      find.byKey(const ValueKey('work-agents-row-cas_C0deAAAAAAAAAAAAAAAAAA')),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
    expect(find.byType(WorkAgentChat), findsOneWidget);
    // v34 (T3 real-08): its live turn is «Trabajando» over a line.
    expect(
      find.byKey(const ValueKey('work-live-head')),
      findsOneWidget,
      reason: 'its turn, as T3 shows one',
    );
    await shoot(tester, find.byType(WorkAgentChat), 'mobile-4-agent-chat');
    Navigator.of(tester.element(find.byType(WorkAgentChat))).pop();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
    expect(find.byType(WorkAgentChat), findsNothing);
    expect(find.byType(ChatScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
    await unmount(tester);
  });

  // The list beside the chat is Conversations' own (wide-0-conversations in
  // r10_conversations_wide_test); there is no list of Hilos to set beside it.
  testWidgets('screenshots: a wide window, the chat and its pane', (
    tester,
  ) async {
    // The chat and its pane bar (chat, terminal, files, changes, browser):
    // «Cambios» holds the branch, pull requests and issues.
    final views = ChatWorkspaceController();
    addTearDown(views.dispose);
    final second = await pumpChat(
      tester,
      size: const Size(960, 725),
      page: (connection, manager, chats) => ChatWorkspaceScope(
        controller: views,
        child: ChatScreen(connection: connection, session: _session()),
      ),
    );
    views.open(ChatWorkspaceTab.git);
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
    await shoot(tester, find.byType(ChatScreen), 'wide-2-chat-pane');
    expect(card, findsOneWidget);
    await unmount(tester, second.gateway);
  }, skip: !shotsWanted);
}
