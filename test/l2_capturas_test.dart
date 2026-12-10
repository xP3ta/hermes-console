// L2 · capturas (solo evidencia, sin afirmaciones de diseño): chat, chat
// vacío, Conversaciones, Proyectos, Ajustes, cajón e hilo, a 390 y 630 dp,
// en Console oscuro y claro. L2_SHOTS_DIR=<carpeta> escribe los PNG; sin
// ella es una prueba de maquetación (sin excepciones). Datos sintéticos.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_screen.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/models/desktop_control_center.dart'
    show ProjectTreeSnapshot;
import 'package:hermes_android/core/models/desktop_session_snapshot.dart';
import 'package:hermes_android/core/screens/chat_screen.dart';
import 'package:hermes_android/core/screens/projects_center_screen.dart';
import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/services/app_lock.dart';
import 'package:hermes_android/core/services/approval_policy.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/desktop_control_gateway.dart'
    show HermesDesktopControlGateway;
import 'package:hermes_android/core/services/session_workspace_gateway.dart';
import 'package:hermes_android/core/services/font_size_service.dart';
import 'package:hermes_android/core/services/notifications/notification_service.dart';
import 'package:hermes_android/core/services/secure_storage.dart';
import 'package:hermes_android/core/services/sftp_transfer_service.dart';
import 'package:hermes_android/core/services/ssh_manager.dart';
import 'package:hermes_android/core/services/ssh_session_service.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';
import 'package:hermes_android/core/services/turn_outbox_store.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/hermes_notice.dart';
import 'package:hermes_android/core/work_hermes/work_git_copy.dart'
    show debugWorkChangesGateway;
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/main.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'console_agents/support/hilos_redesign_support.dart'
    show loadAppFonts, runningWork;
import 'console_agents/support/work_fake_client.dart';
import 'support/a11y_main_screen_harness.dart' show clearA11yPlatformMocks;
import 'support/fake_git_hub_gateway.dart';
import 'support/header_sweep.dart' show sweepApp;
import 'support/header_sweep_screens.dart' show sweepScreens;
import 'support/pj1215_fake_projects_gateway.dart';
import 'support/test_api_client.dart';

final _dir = Platform.environment['L2_SHOTS_DIR'];
const _shot = ValueKey('l2-shot');
const _themes = {'console': 'oscuro', 'console-light': 'claro'};
const _widths = [390.0, 630.0];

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
    runtimeSessionId: 'rt-l2',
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
    runtimeSessionId: 'rt-l2',
    storedSessionId: storedSessionId,
    created: false,
  );

  @override
  Future<DesktopSessionSnapshot> createForFirstSubmit({
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) async => const DesktopSessionSnapshot(
    runtimeSessionId: 'rt-l2',
    storedSessionId: 'sess-l2',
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

/// Also the chat's folder gateway (as `_FolderUiGateway` in
/// chat_screen_test): with it a new chat offers its folder chip.
class _FolderGateway extends _IdleGateway
    implements HermesDesktopControlGateway, HermesSessionWorkspaceGateway {
  @override
  Future<ProjectTreeSnapshot> projectTree({String? profile}) async =>
      ProjectTreeSnapshot.fromJson(const {
        'projects': [
          {
            'id': 'p_console',
            'label': 'hermes-console',
            'path': '/home/demo/code/hermes-console',
          },
        ],
      });

  @override
  Future<SessionFolderInfo> projectFolderInfo(
    String cwd, {
    String? profile,
  }) async => SessionFolderInfo(cwd: cwd);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

SavedConnection _connection() => SavedConnection(
  id: 'conn-l2',
  label: 'Mi servidor',
  host: '192.168.255.254',
  port: 8642,
  apiKey: 'test-key',
);

Session _session({required bool empty}) => Session(
  // A new chat of this phone (`mob-`), as the app opens it: a draft.
  id: empty ? 'mob-l2-empty' : 'sess-l2',
  title: empty ? 'Nuevo chat' : 'Revisión de la versión 1.5.0',
  model: 'hermes-agent',
  source: 'mobile',
  messageCount: empty ? 0 : 2,
  isActive: true,
  preview: '',
  startedAt: 0,
);

List<Map<String, dynamic>> _history() => [
  {
    'role': 'user',
    'content': '¿Qué falta para publicar la 1.5.0?',
    'created_at': 1699999990,
  },
  {
    'role': 'assistant',
    'content':
        'Quedan dos cosas: revisar las cabeceras de Ajustes y Proyectos, '
        'que ya llevan el marco del chat, y probar el instalador en el '
        'Fold abierto. Lo demás está en verde.',
    'created_at': 1700000000,
  },
];

Future<void> _save(WidgetTester tester, String name) async {
  expect(tester.takeException(), isNull);
  final dir = _dir;
  if (dir == null || dir.isEmpty) return;
  // Images (the profile's sprite) decode outside the fake clock: let them
  // arrive before the shot.
  for (var i = 0; i < 3; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 150)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
  final boundary =
      tester.renderObject(find.byKey(_shot).first) as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    Directory(dir).createSync(recursive: true);
    File('$dir/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
  });
}

void _view(WidgetTester tester, double width) {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = Size(width, 844)
    ..padding = const FakeViewPadding(top: 24, bottom: 16)
    ..viewPadding = const FakeViewPadding(top: 24, bottom: 16);
  addTearDown(tester.view.reset);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadAppFonts);
  final secureStore = <String, String>{};

  void mockChannel(String name) {
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MethodChannel(name), (_) async => null);
  }

  void chatMocks() {
    secureStore.clear();
    TurnOutboxStore.resetSerializationForTesting();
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
    final support = Directory.systemTemp.createTempSync('l2-shots-');
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (_) async => support.path);
    addTearDown(() {
      TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProvider, null);
      if (support.existsSync()) support.deleteSync(recursive: true);
    });
  }

  Future<void> pumpChat(
    WidgetTester tester, {
    required double width,
    required String themeId,
    required bool empty,
  }) async {
    chatMocks();
    tester.platformDispatcher.localesTestValue = [const Locale('es')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    _view(tester, width);
    SharedPreferences.setMockInitialValues({
      'onboarding_done': true,
      'theme_mode': themeId,
    });
    final prefs = await SharedPreferences.getInstance();
    final connectionManager = await ConnectionManager.create(prefs);
    final secureStorage = SecureStorage();
    final activeChats = ActiveChatService();
    final connection = _connection();
    final session = _session(empty: empty);
    final chat = activeChats.attach(
      connection: connection,
      sessionId: session.id,
      sessionTitle: session.title,
      api: testApiClient(
        baseUrl: 'http://192.168.255.254:8642',
        httpClient: MockClient((_) async => http.Response('not found', 404)),
      ),
      desktopGateway: empty ? _FolderGateway() : _IdleGateway(),
      disableForegroundKeepAlive: true,
    );
    chat
      ..internalMessagesForTesting = empty ? [] : _history()
      ..messagesLoaded = true;
    await tester.pumpWidget(
      RepaintBoundary(
        key: _shot,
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
          builder: (_) => ChatScreen(
            connection: connection,
            session: session,
            newChatWorkspace: empty ? '/home/demo/code/hermes-console' : null,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  }

  for (final width in _widths) {
    for (final MapEntry(key: themeId, value: tema) in _themes.entries) {
      final tag = '${width.toInt()}-$tema';

      testWidgets('chat y cajón $tag', (tester) async {
        await pumpChat(tester, width: width, themeId: themeId, empty: false);
        await _save(tester, 'chat-$tag');
        // A notice in the header's lane (the 40 dp under the row that the
        // transcript keeps clear: decision pending for the owner, INFORME 7.d).
        final notice = HermesNotice.show(
          tester.element(find.byType(ChatScreen)),
          message: 'Copiado',
          kind: HermesNoticeKind.success,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await _save(tester, 'chat-aviso-$tag');
        notice?.dismiss();
        await tester.pump(const Duration(milliseconds: 600));
        final menu = find.byKey(const ValueKey('chat-menu-button'));
        if (menu.evaluate().isNotEmpty) {
          await tester.tap(menu);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 600));
          await _save(tester, 'cajon-$tag');
        }
        await unmount(tester);
      });

      testWidgets('chat vacío $tag', (tester) async {
        await pumpChat(tester, width: width, themeId: themeId, empty: true);
        await _save(tester, 'chat-vacio-$tag');
        await unmount(tester);
      });

      for (final (id, name) in const [
        ('conversaciones', 'conversaciones'),
        ('ajustes', 'ajustes'),
      ]) {
        testWidgets('$name $tag', (tester) async {
          addTearDown(clearA11yPlatformMocks);
          _view(tester, width);
          final screen = sweepScreens.firstWhere((s) => s.id == id);
          final home = await screen.build(tester);
          await tester.pumpWidget(
            RepaintBoundary(
              key: _shot,
              child: sweepApp(home, themeId: themeId, scale: 1),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          await tester.pump(const Duration(milliseconds: 600));
          await _save(tester, '$name-$tag');
          await unmount(tester);
        });
      }

      testWidgets('proyectos $tag', (tester) async {
        _view(tester, width);
        SharedPreferences.setMockInitialValues({});
        final manager = await ConnectionManager.create(
          await SharedPreferences.getInstance(),
        );
        await tester.pumpWidget(
          RepaintBoundary(
            key: _shot,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              locale: const Locale('es'),
              localizationsDelegates: Strings.localizationsDelegates,
              supportedLocales: Strings.supportedLocales,
              theme: AppTheme.fromId(themeId),
              home: ProjectsCenterScreen(
                connection: SavedConnection(
                  id: 'l2-proyectos',
                  label: 'Mi servidor',
                  host: '127.0.0.1',
                  port: 8642,
                  apiKey: 'k',
                ),
                connectionManager: manager,
                gateway: Pc1215CreatingProjectsGateway(
                  tree: ProjectTreeSnapshot.fromJson(pj1215SampleTreeJson()),
                ),
                chatLauncher: (_, _) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await _save(tester, 'proyectos-$tag');
        await unmount(tester);
      });

      testWidgets('hilo $tag', (tester) async {
        SharedPreferences.setMockInitialValues({});
        debugWorkChangesGateway = (_) => FakeGitHubGateway();
        addTearDown(() => debugWorkChangesGateway = null);
        _view(tester, width);
        final env = FakeWork();
        await tester.pumpWidget(
          RepaintBoundary(
            key: _shot,
            // workApp without its debug banner (the shot is the app's).
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              localizationsDelegates: Strings.localizationsDelegates,
              supportedLocales: Strings.supportedLocales,
              locale: const Locale('es'),
              theme: AppTheme.fromId(themeId),
              home: WorkScreen(
                connection: env.connection,
                workId: runningWork,
                hub: env.hub,
              ),
            ),
          ),
        );
        await settle(tester);
        await _save(tester, 'hilo-$tag');
        await endWork(tester);
        WorkFeed.disposeShared();
      });
    }
  }
}
