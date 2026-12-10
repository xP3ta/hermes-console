// L11 (Conversaciones como hilos de T3): the shared harness of its tests and
// shots. The list of the maqueta (v73, móvil 2) and a chat in a git
// repository whose gateway has the Dashboard's git routes, as on a real
// server. Synthetic data, dated relative to now.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/desktop_active_session.dart';
import 'package:hermes_android/core/models/desktop_control_center.dart';
import 'package:hermes_android/core/models/desktop_session_snapshot.dart';
import 'package:hermes_android/core/models/git_review.dart';
import 'package:hermes_android/core/screens/chat_screen.dart';
import 'package:hermes_android/core/screens/session_list_screen.dart';
import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/services/app_lock.dart';
import 'package:hermes_android/core/services/approval_policy.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/desktop_control_gateway.dart'
    show HermesDesktopControlGateway;
import 'package:hermes_android/core/services/font_size_service.dart';
import 'package:hermes_android/core/services/git_review_gateway.dart';
import 'package:hermes_android/core/services/global_activity_aggregate.dart';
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

import 'a11y_main_screen_harness.dart'
    show
        A11yApiClient,
        a11yConnection,
        clearA11yPlatformMocks,
        createA11yManager,
        installA11yPlatformMocks;
import 'fake_git_review_gateway.dart';
import 'header_sweep.dart' show sweepApp;
import 'test_api_client.dart';

const l11Repo = '/home/demo/hermes-console-wt/console-150';
const l11Branch = 'hermes/integ3';

/// Wraps what is pumped: the shots read this boundary.
const l11Shot = ValueKey('l11-shot');

double l11Ago(Duration d) =>
    DateTime.now().subtract(d).millisecondsSinceEpoch / 1000;

Session l11Row(
  String id,
  String title,
  Duration age, {
  String? cwd,
  String? gitRepoRoot,
  String preview = '',
  bool ended = false,
  bool? unread,
}) => Session(
  id: id,
  title: title,
  model: 'hermes-agent',
  source: 'mobile',
  messageCount: 6,
  isActive: !ended,
  preview: preview,
  startedAt: l11Ago(age + const Duration(minutes: 20)),
  updatedAt: l11Ago(age),
  endedAt: ended ? l11Ago(age) : null,
  cwd: cwd,
  gitRepoRoot: gitRepoRoot ?? cwd,
  unread: unread,
);

/// The old titles, closed more than a week ago.
const l11OldTitles = [
  'Notas',
  'Comprar ático',
  'Revisión de la versión',
  'Huerto',
];

/// The maqueta's list: one at work (`l11-a`), three recent in a folder or
/// none, one open nine days ago, and four closed more than a week ago.
List<Session> l11Sessions() => [
  l11Row(
    'l11-a',
    'Console 1.5.0 · cierre de versión',
    const Duration(minutes: 4),
    cwd: l11Repo,
    preview: 'Verifico L9 en CI-01 y lo integro.',
  ),
  l11Row(
    'l11-b',
    'Completar lo que quedó pendiente',
    const Duration(hours: 1),
    cwd: '/home/demo/code/tabernas-web',
    preview: 'Queda el formulario de reservas.',
  ),
  l11Row(
    'l11-c',
    'Continuar desarrollo de Console',
    const Duration(days: 1),
    preview: 'Sigo con la cabecera.',
  ),
  l11Row(
    'l11-d',
    'Web restaurante Tabernas',
    const Duration(days: 9),
    preview: 'Carta y horarios.',
  ),
  for (var i = 0; i < l11OldTitles.length; i++)
    l11Row(
      'l11-old-$i',
      l11OldTitles[i],
      Duration(days: 12 + i * 5),
      preview: 'Hecho',
      ended: true,
    ),
];

void l11View(WidgetTester tester, double width, {double height = 844}) {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = Size(width, height)
    ..padding = const FakeViewPadding(top: 24, bottom: 16)
    ..viewPadding = const FakeViewPadding(top: 24, bottom: 16);
  addTearDown(tester.view.reset);
}

/// Conversations with [sessions]; [working] are at work on the server.
Future<void> l11PumpList(
  WidgetTester tester, {
  required List<Session> sessions,
  double width = 390,
  double height = 844,
  String themeId = 'console',
  Set<String> working = const {'l11-a'},
  DateTime Function()? clock,
  double textScale = 1,
  ActiveChatService? activeChats,
}) async {
  addTearDown(clearA11yPlatformMocks);
  l11View(tester, width, height: height);
  installA11yPlatformMocks();
  final manager = await createA11yManager();
  final aggregate = GlobalActivityAggregate.inMemory(
    now: () => tester.binding.clock.now(),
  );
  addTearDown(aggregate.dispose);
  await tester.pumpWidget(
    RepaintBoundary(
      key: l11Shot,
      child: sweepApp(
        SessionListScreen(
          connection: a11yConnection,
          connManager: manager,
          clientOverride: A11yApiClient(sessions: sessions),
          eventStreamOverride: const Stream.empty(),
          clockOverride: clock,
          globalActivityOverride: aggregate,
          activeChatsOverride: activeChats,
          activeSessionListLoader: () async => DesktopActiveSessionList(
            sessions: [
              for (final id in working)
                DesktopActiveSession(
                  runtimeSessionId: 'rt-$id',
                  storedSessionId: id,
                  status: 'working',
                ),
            ],
          ),
          agentCenterSnapshotLoader: (_) async =>
              const AgentCenterSnapshot(snapshots: [], processes: []),
        ),
        themeId: themeId,
        scale: textScale,
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 600));
}

class _IdleGateway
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
    runtimeSessionId: 'rt-l11',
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
    runtimeSessionId: 'rt-l11',
    storedSessionId: storedSessionId,
    created: false,
  );

  @override
  Future<DesktopSessionSnapshot> createForFirstSubmit({
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) async => const DesktopSessionSnapshot(
    runtimeSessionId: 'rt-l11',
    storedSessionId: 'sess-l11',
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

  @override
  Future<void> close() async {
    if (!_events.isClosed) await _events.close();
  }
}

/// A chat's gateway with the Dashboard's git routes: «Cambios» reads its
/// folder's status from [git] (null: not a repository).
/// Also a control gateway (as `_FolderGateway` in l2_capturas_test): the
/// chat reads git only through one.
class L11GitGateway extends _IdleGateway
    implements HermesDesktopControlGateway, HermesGitReviewGateway {
  L11GitGateway({GitRepoStatus? status})
    : git = FakeGitReviewGateway(status: status);

  final FakeGitReviewGateway git;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  @override
  bool get gitWritesAllowed => git.gitWritesAllowed;
  @override
  bool get gitReviewKnownUnsupported => git.gitReviewKnownUnsupported;
  @override
  Future<GitRepoStatus?> gitRepoStatus(String path) => git.gitRepoStatus(path);
  @override
  Future<GitReviewList> gitReviewList(
    String path, {
    GitReviewScope scope = GitReviewScope.uncommitted,
  }) => git.gitReviewList(path, scope: scope);
  @override
  Future<GitReviewDiff> gitReviewDiff(
    String path,
    GitReviewFile file, {
    GitReviewScope scope = GitReviewScope.uncommitted,
  }) => git.gitReviewDiff(path, file, scope: scope);
  @override
  Future<void> gitStage(String path, String file) => git.gitStage(path, file);
  @override
  Future<void> gitUnstage(String path, String file) =>
      git.gitUnstage(path, file);
  @override
  Future<void> gitCommit(String path, String message) =>
      git.gitCommit(path, message);
}

/// The repository of the maqueta: its branch and its +/−.
const l11RepoStatus = GitRepoStatus(
  branch: l11Branch,
  changed: 3,
  added: 412,
  removed: 37,
);

void _mockChannel(String name) {
  TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(MethodChannel(name), (_) async => null);
}

void _chatMocks() {
  final secureStore = <String, String>{};
  TurnOutboxStore.resetSerializationForTesting();
  TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (call) async {
          final args = (call.arguments as Map?)?.cast<String, dynamic>() ?? {};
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
  _mockChannel('dexterous.com/flutter/local_notifications');
  _mockChannel('flutter_foreground_task/methods');
  _mockChannel('flutter_foreground_task/background');
  final support = Directory.systemTemp.createTempSync('l11-chat-');
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(pathProvider, (_) async => support.path);
  addTearDown(() {
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, null);
    if (support.existsSync()) support.deleteSync(recursive: true);
  });
}

const l11ConnectionId = 'conn-l11';

/// The app with a chat working in [folder] open over it.
Future<void> l11PumpChat(
  WidgetTester tester, {
  required L11GitGateway gateway,
  String? folder = l11Repo,
  String? gitRepoRoot,
  double width = 390,
  String themeId = 'console',
}) async {
  _chatMocks();
  tester.platformDispatcher.localesTestValue = [const Locale('es')];
  addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  l11View(tester, width);
  SharedPreferences.setMockInitialValues({
    'onboarding_done': true,
    'theme_mode': themeId,
  });
  final prefs = await SharedPreferences.getInstance();
  final connectionManager = await ConnectionManager.create(prefs);
  final secureStorage = SecureStorage();
  final activeChats = ActiveChatService();
  final connection = SavedConnection(
    id: l11ConnectionId,
    label: 'Mi servidor',
    host: '192.168.255.254',
    port: 8642,
    apiKey: 'test-key',
  );
  final session = Session(
    id: 'sess-l11',
    title: 'Console 1.5.0 · cierre de versión',
    model: 'hermes-agent',
    source: 'mobile',
    messageCount: 2,
    isActive: true,
    preview: '',
    startedAt: l11Ago(const Duration(minutes: 10)),
    cwd: folder,
    gitRepoRoot: gitRepoRoot,
  );
  final chat = activeChats.attach(
    connection: connection,
    sessionId: session.id,
    sessionTitle: session.title,
    api: testApiClient(
      baseUrl: 'http://192.168.255.254:8642',
      httpClient: MockClient((_) async => http.Response('not found', 404)),
    ),
    desktopGateway: gateway,
    disableForegroundKeepAlive: true,
  );
  chat
    ..internalMessagesForTesting = [
      {
        'role': 'user',
        'content': 'Cierra la tanda 3 y verifícala',
        'created_at': 1699999990,
      },
      {
        'role': 'assistant',
        'content': 'Verifico L9 en CI-01 y lo integro.',
        'created_at': 1700000000,
      },
    ]
    ..messagesLoaded = true;
  await tester.pumpWidget(
    RepaintBoundary(
      key: l11Shot,
      child: HermesApp(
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
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(seconds: 4));
  final navigatorContext = tester.element(find.byType(Navigator).first);
  unawaited(
    Navigator.of(navigatorContext).push(
      MaterialPageRoute<void>(
        builder: (_) => ChatScreen(connection: connection, session: session),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump(const Duration(seconds: 1));
}

Future<void> l11Unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
}
