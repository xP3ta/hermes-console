// L14 · 2 (el propietario, 05-dic): la banda de 40 dp. Desde v71 C (2b218b6f) la
// cabecera del chat declara 104 dp bajo la barra de estado: la fila (64) y,
// debajo, la franja de avisos (40 más), haya aviso o no. Sin aviso, el
// transcript dejaba esos 40 dp vacíos sobre su primera fila. Ahora los
// reserva solo mientras la franja dice algo, y lo que la franja dice nunca
// tapa la primera fila ni se traga su toque: en ningún fotograma.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_directory.dart';
import 'package:hermes_android/core/console_agents/console_agents_models.dart'
    show AgentPermissions;
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/models/desktop_session_snapshot.dart';
import 'package:hermes_android/core/screens/chat_screen.dart';
import 'package:hermes_android/core/screens/permissions_screen.dart';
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
import 'package:hermes_android/core/widgets/floating_chat_header.dart';
import 'package:hermes_android/core/widgets/hermes_notice.dart';
import 'package:hermes_android/core/widgets/hermes_premium_ui.dart'
    show HermesSegmentedControl;
import 'package:hermes_android/main.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'console_agents/support/fake_console_agents_server.dart';
import 'console_agents/support/hilos_redesign_support.dart'
    show serve, workingRow;
import 'console_agents/support/work_fake_client.dart' show FakeWork;
import 'support/test_api_client.dart';

const double _statusBar = 24;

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
    runtimeSessionId: 'rt-l14',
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
    runtimeSessionId: 'rt-l14',
    storedSessionId: storedSessionId,
    created: false,
  );

  @override
  Future<DesktopSessionSnapshot> createForFirstSubmit({
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) async => const DesktopSessionSnapshot(
    runtimeSessionId: 'rt-l14',
    storedSessionId: 'sess-l14',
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
SavedConnection _connection() => SavedConnection(
  id: 'conn-l14',
  label: 'Mi servidor',
  host: '192.168.255.254',
  port: 8642,
  apiKey: 'test-key',
);

Session _session({String? cwd}) => Session(
  id: 'sess-l14',
  title: 'Revisión de la versión 1.5.0',
  model: 'hermes-agent',
  source: 'mobile',
  messageCount: 2,
  isActive: true,
  preview: '',
  startedAt: 0,
  cwd: cwd,
);

/// A long history: the reader can go up to its first message.
List<Map<String, dynamic>> _longHistory() => [
  for (var i = 0; i < 30; i++)
    {
      'role': i.isEven ? 'user' : 'assistant',
      'content': 'Mensaje $i de la conversación, con texto suficiente para '
          'ocupar un par de líneas en un móvil de 390 dp.',
      'created_at': 1699990000 + i * 10,
    },
];

List<Map<String, dynamic>> _history() => [
  {
    'role': 'user',
    'content': '¿Qué falta para publicar la 1.5.0?',
    'created_at': 1699999990,
  },
  {
    'role': 'assistant',
    'content': 'Quedan dos cosas: las cabeceras y el instalador.',
    'created_at': 1700000000,
  },
];

Finder get _transcript => find.descendant(
  of: find.byType(ChatScrollInteractionGuard),
  matching: find.byType(ListView),
);

/// What the transcript keeps clear above its first (oldest) row.
double _readTop(WidgetTester tester) =>
    (tester.widget<ListView>(_transcript).padding! as EdgeInsets).top;

/// The lane's island, only while it is drawn: the lane's gate keeps it
/// laid out but unpainted and untouchable until the chat keeps it clear.
Finder get _laneIsland {
  final island = find.descendant(
    of: find.byKey(const ValueKey('floating-header-lane')),
    matching: find.byKey(const ValueKey('island')),
  );
  final gate = find.byKey(const ValueKey('floating-header-lane-gate'));
  if (island.evaluate().isEmpty || gate.evaluate().isEmpty) return island;
  final drawn = (gate.evaluate().single.widget as Visibility).visible;
  return drawn ? island : find.byKey(const ValueKey('l14-nothing-drawn'));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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
    final support = Directory.systemTemp.createTempSync('l14-banda-');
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
    WidgetTester tester,
    double width, {
    bool long = false,
    String? cwd,
    Widget Function(SavedConnection connection)? screen,
  }) async {
    chatMocks();
    tester.platformDispatcher.localesTestValue = [const Locale('es')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = Size(width, 844)
      ..padding = const FakeViewPadding(top: _statusBar, bottom: 16)
      ..viewPadding = const FakeViewPadding(top: _statusBar, bottom: 16);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'onboarding_done': true});
    final prefs = await SharedPreferences.getInstance();
    final connectionManager = await ConnectionManager.create(prefs);
    final secureStorage = SecureStorage();
    final activeChats = ActiveChatService();
    final connection = _connection();
    final session = _session(cwd: cwd);
    final chat = activeChats.attach(
      connection: connection,
      sessionId: session.id,
      sessionTitle: session.title,
      api: testApiClient(
        baseUrl: 'http://192.168.255.254:8642',
        httpClient: MockClient((_) async => http.Response('not found', 404)),
      ),
      desktopGateway: _IdleGateway(),
      disableForegroundKeepAlive: true,
    );
    chat
      ..internalMessagesForTesting = long ? _longHistory() : _history()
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
    unawaited(
      Navigator.of(navigatorContext).push(
        MaterialPageRoute<void>(
          builder: (_) =>
              screen?.call(connection) ??
              ChatScreen(connection: connection, session: session),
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

  testWidgets('390 dp, arriba del todo del historial: la primera fila baja '
      'con el aviso y nunca queda bajo la franja', (tester) async {
    await pumpChat(tester, 390, long: true);
    final controller = tester.widget<ListView>(_transcript).controller!;
    // A lazy list learns its length as it builds: up until it stops.
    for (var i = 0; i < 12; i++) {
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 100));
    // The chat paints the newest page of the history: the first row is the
    // topmost one drawn once the list is up at its end.
    final rows = find.textContaining('Mensaje ', findRichText: true);
    expect(rows, findsWidgets);
    String? text;
    var best = double.infinity;
    for (final row in rows.evaluate()) {
      final widget = row.widget;
      final words = widget is RichText
          ? widget.text.toPlainText()
          : (widget as Text).data!;
      final y = (row.renderObject! as RenderBox).localToGlobal(Offset.zero).dy;
      if (y < best) {
        best = y;
        text = words;
      }
    }
    final first = find.text(text!, findRichText: true).first;
    final atRest = tester.getRect(first).top;
    final notice = HermesNotice.of(tester.element(find.byType(ChatScreen)))
        .show(
          title: 'Hermes te necesita',
          message: 'En cola: revisar el README',
          sticky: true,
        );
    var shown = false;
    for (var frame = 0; frame < 30; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (_laneIsland.evaluate().isEmpty) continue;
      shown = true;
      final island = tester.getRect(_laneIsland.first);
      expect(
        tester.getRect(first).top,
        greaterThanOrEqualTo(island.bottom - 0.5),
        reason: 'fotograma $frame: la franja $island tapa la primera fila',
      );
    }
    expect(shown, isTrue);
    // The first row came down the lane's 40 dp, no more: what was on
    // screen stays as it was, below the notice.
    expect(
      tester.getRect(first).top,
      closeTo(
        atRest +
            FloatingChatHeader.heightFor(TextScaler.noScaling) -
            FloatingChatHeader.rowHeight,
        1,
      ),
      reason: 'con el aviso, la primera fila baja lo que ocupa la franja',
    );
    notice?.dismiss();
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(_laneIsland, findsNothing);
    expect(
      tester.getRect(first).top,
      closeTo(atRest, 1),
      reason: 'sin aviso, la primera fila vuelve a subir a la banda',
    );
    expect(tester.takeException(), isNull);
    await unmount(tester);
  });

  for (final width in const [390.0, 630.0]) {
    testWidgets('${width.toInt()} dp: sin aviso, el chat empieza bajo la fila '
        '(64), no bajo la franja vacía (104)', (tester) async {
      await pumpChat(tester, width);
      expect(find.byType(FloatingChatHeader), findsOneWidget);
      expect(_laneIsland, findsNothing, reason: 'nada en la franja');
      expect(
        _readTop(tester),
        closeTo(_statusBar + FloatingChatHeader.rowHeight, 0.5),
        reason: 'los 40 dp de la franja vacía se devuelven a la conversación',
      );
      expect(tester.takeException(), isNull);
      await unmount(tester);
    });

    testWidgets('${width.toInt()} dp: con aviso, la franja se reserva y no '
        'tapa la primera fila en ningún fotograma; al irse, vuelve el hueco', (
      tester,
    ) async {
      await pumpChat(tester, width);
      final notice = HermesNotice.of(
        tester.element(find.byType(ChatScreen)),
      ).show(
        title: 'Hermes te necesita',
        message: 'En cola: revisar el README',
        sticky: true,
        showDismiss: true,
        dismissLabel: 'Descartar',
      );
      // Fotograma a fotograma: si la franja dibuja algo, el transcript ya lo
      // tiene reservado (su toque de 48 dp incluido).
      var shown = false;
      for (var frame = 0; frame < 30; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        if (_laneIsland.evaluate().isEmpty) continue;
        shown = true;
        final island = tester.getRect(_laneIsland.first);
        expect(
          island.bottom,
          lessThanOrEqualTo(_readTop(tester) + 0.5),
          reason: 'fotograma $frame: la franja $island tapa la primera fila '
              '(reservado ${_readTop(tester)})',
        );
      }
      expect(shown, isTrue, reason: 'el aviso se ve en la franja');
      // Con aviso, lo de siempre: la fila y la franja (v71 C).
      expect(
        _readTop(tester),
        closeTo(_statusBar + FloatingChatHeader.heightFor(TextScaler.noScaling),
            0.5),
      );
      notice?.dismiss();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 600));
      expect(_laneIsland, findsNothing);
      expect(
        _readTop(tester),
        closeTo(_statusBar + FloatingChatHeader.rowHeight, 0.5),
        reason: 'sin aviso, el hueco vuelve a la conversación',
      );
      expect(tester.takeException(), isNull);
      await unmount(tester);
    });
  }

  // L14 · 1 (el propietario, 05-dic): dónde trabaja y con qué permisos, en el sitio
  // que ya existe. En el chat, la hoja «Permisos de esta sesión» ya dice el
  // modo; ahora también la carpeta en la que trabaja.
  testWidgets('«Permisos de esta sesión» dice dónde trabaja el chat', (
    tester,
  ) async {
    await pumpChat(tester, 390, cwd: '/home/demo/code/hermes-console');
    await tester.tap(find.byKey(const ValueKey('chat-settings-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.byKey(const ValueKey('chat-control-permissions')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    final sheet = find.byKey(const ValueKey('chat-mode-dialog'));
    expect(sheet, findsOneWidget);
    final row = find.descendant(
      of: sheet,
      matching: find.byKey(const ValueKey('chat-mode-workspace')),
    );
    expect(row, findsOneWidget, reason: 'la fila de la carpeta');
    expect(
      find.descendant(
        of: row,
        matching: find.text('Trabaja en ~/code/hermes-console'),
      ),
      findsOneWidget,
    );
    // El modo sigue ahí, como estaba.
    expect(
      find.descendant(
        of: sheet,
        matching: find.byKey(const ValueKey('chat-mode-option-global')),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await unmount(tester);
  });

  testWidgets('sin carpeta conocida, la hoja no inventa ninguna', (
    tester,
  ) async {
    await pumpChat(tester, 390);
    await tester.tap(find.byKey(const ValueKey('chat-settings-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.byKey(const ValueKey('chat-control-permissions')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const ValueKey('chat-mode-dialog')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-mode-workspace')), findsNothing);
    await unmount(tester);
  });

  // Ajustes › Permisos: la fila de los hilos (sus permisos, el mismo control
  // que la página del perfil), junto a los del chat.
  testWidgets('Ajustes › Permisos lleva «Permisos de los hilos»', (
    tester,
  ) async {
    final env = FakeWork();
    serve(env, [workingRow()]);
    env.client.answers['bots.status'] = (_) => {
      'bots': [
        {
          ...(FakeConsoleAgentsServer.resultOf('bots.status')['bots'] as List)
              .cast<Map<String, dynamic>>()
              .first,
          'profile': 'default',
          'thread_permissions': 'full',
        },
      ],
    };
    final before = ConsoleAgentsDirectory.instance;
    ConsoleAgentsDirectory.instance = ConsoleAgentsDirectory(hub: env.hub);
    addTearDown(() => ConsoleAgentsDirectory.instance = before);
    await pumpChat(
      tester,
      390,
      // The fake agents server's connection: it has the agents
      // address the hub needs.
      screen: (_) => PermissionsScreen(connection: env.connection),
    );
    final control = find.byKey(const ValueKey('work-thread-permissions'));
    await tester.scrollUntilVisible(
      control,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(control, findsOneWidget);
    expect(find.text('Permisos de los hilos'), findsOneWidget);
    // Lo que hay: «Todo», el modo que el servidor guarda para este perfil.
    final segmented = tester.widget<HermesSegmentedControl<AgentPermissions>>(
      control,
    );
    expect(segmented.value, AgentPermissions.full);
    expect(tester.takeException(), isNull);
    await unmount(tester);
    WorkFeed.disposeShared();
  });
}
