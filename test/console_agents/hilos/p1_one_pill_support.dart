// Family P1 (owner, 29 nov: «una sola píldora»): the real ChatScreen of a
// profile with what used to stack two chips above its input — a background
// process and delegated subagents of Hermes, and a thread of Hilos at work.
// The gateway is the one of subagent_process_adaptive_refresh_test (it
// answers subagent.list, process.list and the stops, and records them).
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_directory.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_chat_band.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_clock.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/design/ambient_backdrop.dart';
import 'package:hermes_android/core/models/desktop_control_center.dart';
import 'package:hermes_android/core/models/desktop_session_snapshot.dart';
import 'package:hermes_android/core/screens/chat_screen.dart';
import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/services/app_lock.dart';
import 'package:hermes_android/core/services/approval_policy.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/desktop_control_gateway.dart';
import 'package:hermes_android/core/services/desktop_gateway_capabilities.dart';
import 'package:hermes_android/core/services/font_size_service.dart';
import 'package:hermes_android/core/services/notifications/notification_service.dart';
import 'package:hermes_android/core/services/secure_storage.dart';
import 'package:hermes_android/core/services/sftp_transfer_service.dart';
import 'package:hermes_android/core/services/ssh_manager.dart';
import 'package:hermes_android/core/services/ssh_session_service.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';
import 'package:hermes_android/core/services/turn_outbox_store.dart';
import 'package:hermes_android/main.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/in_memory_compression_restore_storage.dart';
import '../../support/test_api_client.dart';
import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';

const p1Runtime = 'runtime-p1';

class P1Gateway
    implements
        HermesDesktopGateway,
        HermesDesktopSessionLifecycleGateway,
        HermesDesktopSubagentGateway,
        HermesDesktopProcessStopGateway,
        HermesDesktopControlGateway,
        HermesDesktopSessionControlGateway {
  final StreamController<TuiGatewayEvent> _events =
      StreamController<TuiGatewayEvent>.broadcast();
  bool connected = true;
  List<DesktopSubagentSnapshot> subagents = const [];
  AgentCenterSnapshot processSnapshot = const AgentCenterSnapshot(
    snapshots: [],
    processes: [],
  );
  final List<String> killedProcesses = [];
  final List<String> interruptedSubagents = [];
  final List<String> processStopRuntimeIds = [];

  void emit(String type, [Map<String, dynamic> payload = const {}]) => _events
      .add(TuiGatewayEvent(type: type, sessionId: p1Runtime, payload: payload));

  @override
  Stream<TuiGatewayEvent> get events => _events.stream;

  @override
  bool get isConnected => connected;

  @override
  Future<void> connect() async => connected = true;

  @override
  Future<DesktopSessionSnapshot> resumeExisting(
    String storedSessionId, {
    String profile = '',
    bool omitMessages = false,
    bool deferHistory = false,
  }) async => DesktopSessionSnapshot(
    runtimeSessionId: p1Runtime,
    storedSessionId: storedSessionId,
    created: false,
    running: true,
    status: 'working',
  );

  @override
  Future<DesktopSessionSnapshot> createForFirstSubmit({
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) async => const DesktopSessionSnapshot(
    runtimeSessionId: p1Runtime,
    storedSessionId: chatSession,
    created: true,
  );

  @override
  Future<DesktopSessionBinding> resumeSession(
    String storedSessionId, {
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) async => DesktopSessionBinding(
    runtimeSessionId: p1Runtime,
    storedSessionId: storedSessionId,
    created: false,
  );

  @override
  DesktopGatewayCapabilityState capabilityState(
    DesktopGatewayCapability capability,
  ) => DesktopGatewayCapabilityState.supported;

  @override
  Future<List<DesktopSubagentSnapshot>> listSubagents(
    String runtimeSessionId,
  ) async => subagents;

  @override
  Future<DesktopSubagentInterruptResult> interruptSubagent(
    String runtimeSessionId,
    String subagentId,
  ) async {
    interruptedSubagents.add(subagentId);
    return DesktopSubagentInterruptResult(found: true, subagentId: subagentId);
  }

  @override
  Future<AgentCenterSnapshot> agentCenterSnapshot({
    String runtimeSessionId = '',
  }) async => processSnapshot;

  @override
  Future<void> killBackgroundProcess(
    String runtimeSessionId,
    String processId,
  ) async {
    killedProcesses.add(processId);
  }

  @override
  Future<void> stopBackgroundProcesses(String runtimeSessionId) async {
    processStopRuntimeIds.add(runtimeSessionId);
  }

  @override
  Future<SessionControlSnapshot> readSessionControl(
    String runtimeSessionId,
  ) async => const SessionControlSnapshot(
    goal: null,
    loop: null,
    heartbeat: null,
    revision: '',
    updatedAt: null,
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

  @override
  Future<void> close() async {
    connected = false;
    if (!_events.isClosed) await _events.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// One process at work: «flutter test», the one the owner saw.
const p1Process = AgentCenterSnapshot(
  snapshots: [],
  processes: [
    BackgroundProcessEntry(
      opaqueId: 'proc-p1',
      status: AgentCenterStatus.running,
      uptimeSeconds: 42,
      command: 'flutter test test/console_agents',
      notifyOnComplete: true,
    ),
  ],
);

/// Two helpers the profile delegated, both at work.
const p1Subagents = [
  DesktopSubagentSnapshot(
    subagentId: 'child-a',
    status: 'running',
    goal: 'Revisar el diff de la píldora',
    model: 'opus',
  ),
  DesktopSubagentSnapshot(
    subagentId: 'child-b',
    status: 'running',
    goal: 'Leer los tests de la cápsula',
    model: 'sonnet',
  ),
];

SavedConnection p1Connection({bool readOnly = false}) => SavedConnection(
  id: 'p1-one-pill',
  label: 'Mi servidor',
  host: '192.168.255.254',
  port: 8642,
  apiKey: 'test-key',
  agentsUrl: 'http://127.0.0.1:9',
  kind: InstanceKind.vps,
  readOnly: readOnly,
);

const p1Session = Session(
  id: chatSession,
  title: 'Una sola píldora',
  model: 'hermes-agent',
  source: 'mobile',
  messageCount: 0,
  isActive: true,
  preview: '',
  startedAt: 0,
);

typedef P1Chat = ({
  P1Gateway gateway,
  ActiveChat chat,
  ActiveChatService chats,
  FakeWork? env,
});

/// The platform channels the app touches, answered in memory.
void p1Channels() {
  final store = <String, String>{};
  final messenger = TestWidgetsFlutterBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
    (call) async {
      final args = (call.arguments as Map?)?.cast<String, dynamic>() ?? {};
      switch (call.method) {
        case 'write':
          store[args['key'] as String] = args['value'] as String;
          return null;
        case 'read':
          return store[args['key'] as String];
        case 'delete':
          store.remove(args['key'] as String);
          return null;
        case 'readAll':
          return Map<String, String>.from(store);
        case 'containsKey':
          return store.containsKey(args['key'] as String);
      }
      return null;
    },
  );
  for (final name in [
    'dexterous.com/flutter/local_notifications',
    'flutter_foreground_task/background',
  ]) {
    messenger.setMockMethodCallHandler(MethodChannel(name), (_) async => null);
  }
  messenger.setMockMethodCallHandler(
    const MethodChannel('flutter_foreground_task/methods'),
    (call) async => call.method == 'isRunningService' ? false : null,
  );
  final support = Directory.systemTemp.createTempSync('p1-one-pill-');
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  messenger.setMockMethodCallHandler(pathProvider, (_) async => support.path);
  addTearDown(() {
    messenger.setMockMethodCallHandler(pathProvider, null);
    if (support.existsSync()) support.deleteSync(recursive: true);
  });
}

/// The profile's chat on a 412×915 phone, with [processes] and [subagents]
/// of Hermes and, when [hilos], a thread of this chat at work.
Future<P1Chat> mountP1Chat(
  WidgetTester tester, {
  bool hilos = true,
  List<Map<String, dynamic>> needs = const [],
  AgentCenterSnapshot processes = p1Process,
  List<DesktopSubagentSnapshot> subagents = p1Subagents,
  bool light = false,
  bool readOnly = false,
  Size size = const Size(412, 915),
}) async {
  HermesAmbient.enabled = false;
  addTearDown(() => HermesAmbient.enabled = true);
  TurnOutboxStore.resetSerializationForTesting();
  tester.platformDispatcher.localesTestValue = [const Locale('es')];
  addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  debugWorkNow = () => DateTime.fromMillisecondsSinceEpoch(1795800170 * 1000);
  addTearDown(() => debugWorkNow = DateTime.now);

  FakeWork? env;
  if (hilos) {
    env = FakeWork(readOnly: readOnly);
    serve(env, [workingRow()], needs: needs);
    ConsoleAgentsDirectory.instance = ConsoleAgentsDirectory(hub: env.hub);
    debugWorkTurnReader = (_, _, _) async => const [];
  }
  addTearDown(() {
    ConsoleAgentsDirectory.instance = null;
    debugWorkTurnReader = null;
  });

  SharedPreferences.setMockInitialValues({
    'onboarding_done': true,
    if (light) 'theme_mode': 'light',
  });
  final prefs = await SharedPreferences.getInstance();
  final manager = await ConnectionManager.create(prefs);
  final secure = SecureStorage();
  final gateway = P1Gateway()
    ..subagents = subagents
    ..processSnapshot = processes;
  final connection = p1Connection(readOnly: readOnly);
  final chats = ActiveChatService(
    attachDesktopRuntimeOnLoad: false,
    compressionRestoreStore: testCompressionRestoreStore(),
  );
  final chat = chats.attach(
    connection: connection,
    sessionId: p1Session.id,
    sessionTitle: p1Session.title,
    initialStoredSessionId: p1Session.id,
    api: testApiClient(
      baseUrl: 'http://192.168.255.254:8642',
      httpClient: MockClient((_) async => http.Response('not found', 404)),
    ),
    desktopGateway: gateway,
    attachDesktopRuntimeOnLoad: false,
    allowUnownedDesktopSnapshotForTesting: true,
    disableForegroundKeepAlive: true,
  )..messagesLoaded = true;
  expect(
    await chat.ensureDesktopRuntime(acquireForExplicitAction: true),
    isTrue,
  );
  await tester.pump();

  await tester.pumpWidget(
    HermesApp(
      connManager: manager,
      appLock: AppLockService(prefs),
      approvalPolicy: ApprovalPolicyService(prefs),
      fontSize: FontSizeService(prefs),
      sshManager: SshManager(secure, manager),
      sftpTransfers: SftpTransferService(
        SshManager(secure, manager),
        NotificationService(prefs),
      ),
      sshSessions: SshSessionService(SshManager(secure, manager)),
      notifications: NotificationService(prefs),
      activeChats: chats,
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(seconds: 4));
  Navigator.of(tester.element(find.byType(Navigator).first)).push(
    PageRouteBuilder<void>(
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, _, _) => ChatScreen(
        connection: connection,
        session: p1Session,
        initialStoredSessionId: p1Session.id,
      ),
    ),
  );
  await p1Settle(tester);
  await chat.refreshBackgroundProcessesForTesting();
  await chat.refreshSubagentsForTesting();
  await p1Settle(tester);
  return (gateway: gateway, chat: chat, chats: chats, env: env);
}

/// Lets the feed, the roster and the process reads land.
Future<void> p1Settle(WidgetTester tester, [int frames = 16]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 150));
  }
}

Future<void> unmountP1Chat(WidgetTester tester, P1Chat fixture) async {
  await tester.pumpWidget(const SizedBox.shrink());
  WorkFeed.disposeShared();
  await tester.pump(const Duration(seconds: 5));
  fixture.chats.dispose();
  await fixture.gateway.close();
}

/// The one pill over Hermes' chat box (owner's v30): the flat work pill.
final p1WorkPills = find.byKey(const ValueKey('work-pill'));

/// The pills it replaced (the chat's old chip, the band's pill, the old
/// capsule): any of them drawn beside the one pill makes two.
final p1OldChip = find.byKey(const ValueKey('work-agents-pill'));
final p1OldCapsule = find.byKey(const ValueKey('delegates-capsule'));

/// Every pill that could sit over the input: never more than one.
int p1PillCount() =>
    p1WorkPills.evaluate().length +
    p1OldChip.evaluate().length +
    p1OldCapsule.evaluate().length;
Finder get p1Band => find.byType(WorkChatBand);
