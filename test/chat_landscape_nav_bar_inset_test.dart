// Ronda 150 (the owner, build 14066): with the phone on its side and 3-button
// navigation, Android puts the navigation bar on a side edge (the right one,
// or the left one turned the other way). The window still runs under it
// (targetSdk 36, edge-to-edge) and Flutter reports it as
// MediaQuery.padding.right/left; with gestures there is no side bar and that
// padding is 0, which is why only 3-button navigation shows it.
//
// Two things went wrong there:
// - the chat took the whole window: the header's capsules, the transcript
//   and the composer were laid out under the bar, the text cut off by it;
// - Android drew its own contrast scrim behind the buttons (a light strip on
//   a dark chat, the icons white on it): the bar must show the app's own
//   page, with icons that read on that page.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hermes_android/core/models/desktop_session_snapshot.dart';
import 'package:hermes_android/core/screens/chat_screen.dart';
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
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/console_composer.dart';
import 'package:hermes_android/main.dart';
import 'support/test_api_client.dart';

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
    runtimeSessionId: 'runtime-landscape-inset',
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
    runtimeSessionId: 'runtime-landscape-inset',
    storedSessionId: storedSessionId,
    created: false,
  );

  @override
  Future<DesktopSessionSnapshot> createForFirstSubmit({
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) async => const DesktopSessionSnapshot(
    runtimeSessionId: 'runtime-landscape-inset',
    storedSessionId: 'sess-landscape-inset',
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
      TuiGatewayEvent(
        type: type,
        sessionId: 'runtime-landscape-inset',
        payload: payload,
      ),
    );
  }

  @override
  Future<void> close() async {
    if (!_events.isClosed) await _events.close();
  }
}

SavedConnection _connection() => SavedConnection(
  id: 'conn-landscape-inset',
  label: 'Landscape inset',
  host: '192.168.255.254',
  port: 8642,
  apiKey: 'test-key',
);

Session _session() => Session(
  id: 'sess-landscape-inset',
  title: 'Landscape inset',
  model: 'hermes-agent',
  source: 'mobile',
  messageCount: 0,
  isActive: true,
  preview: '',
  startedAt: 0,
);

ApiClient _safeApi() => testApiClient(
  baseUrl: 'http://192.168.255.254:8642',
  httpClient: MockClient((_) async => http.Response('not found', 404)),
);

/// The navigation bar on a side edge, in logical pixels (a phone's 3-button
/// bar on its side).
const double _bar = 48;

/// Which edge the bar is on: right (turned left), left (turned right).
enum _Side { right, left }

/// A reply long enough to wrap: its lines run to the transcript's edge.
const String _longReply =
    'Las tres recetas de la semana salen por debajo del presupuesto previsto '
    'y el total de la compra queda en el mismo orden que la semana pasada, '
    'con la diferencia de las verduras de temporada que suben un poco '
    '(ver la tabla del mercado, referencia 168,499).';

List<Map<String, dynamic>> _history() => [
  {'role': 'user', 'content': 'Resumen de la compra', 'created_at': 1699999990},
  {'role': 'assistant', 'content': _longReply, 'created_at': 1700000000},
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final secureStore = <String, String>{};

  void mockChannel(String name) {
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MethodChannel(name), (_) async => null);
  }

  setUp(() {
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
    final support = Directory.systemTemp.createTempSync('landscape-inset-');
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (_) async => support.path);
    addTearDown(() {
      TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProvider, null);
      if (support.existsSync()) support.deleteSync(recursive: true);
    });
  });

  Future<void> pumpChat(WidgetTester tester, Size window, _Side side) async {
    tester.platformDispatcher.localesTestValue = [const Locale('es')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = window;
    // Landscape, 3-button navigation: the status bar on top, the
    // navigation bar on one side, nothing at the bottom.
    final padding = switch (side) {
      _Side.right => const FakeViewPadding(top: 24, right: _bar),
      _Side.left => const FakeViewPadding(top: 24, left: _bar),
    };
    tester.view.padding = padding;
    tester.view.viewPadding = padding;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({'onboarding_done': true});
    final prefs = await SharedPreferences.getInstance();
    final connectionManager = await ConnectionManager.create(prefs);
    final secureStorage = SecureStorage();
    final activeChats = ActiveChatService();
    final connection = _connection();
    final gateway = _IdleGateway();
    final chat = activeChats.attach(
      connection: connection,
      sessionId: 'sess-landscape-inset',
      sessionTitle: 'Landscape inset',
      api: _safeApi(),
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
        builder: (_) => ChatScreen(connection: connection, session: _session()),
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

  Rect globalRect(RenderBox box) => MatrixUtils.transformRect(
    box.getTransformTo(null),
    Offset.zero & box.size,
  );

  // 800: a phone on its side below the expanded breakpoint (the transcript
  // takes the width). 915: at or above it (the transcript reads at its
  // centred width; the header still spans the window).
  const cases = [
    (Size(800, 412), _Side.right),
    (Size(915, 412), _Side.right),
    (Size(800, 412), _Side.left),
  ];
  for (final (window, side) in cases) {
    testWidgets('landscape ${window.width.toInt()} dp, 3-button bar on the '
        '${side.name}: nothing of the chat is laid out under the bar, the '
        'background still runs to the edge and the bar shows it', (
      tester,
    ) async {
      await pumpChat(tester, window, side);
      // The span of the window the bar leaves free.
      final clearLeft = side == _Side.left ? _bar : 0.0;
      final clearRight = side == _Side.right
          ? window.width - _bar
          : window.width;
      void expectClear(Rect rect, String what) {
        expect(
          rect.left,
          greaterThanOrEqualTo(clearLeft),
          reason: '$what is under the navigation bar',
        );
        expect(
          rect.right,
          lessThanOrEqualTo(clearRight),
          reason: '$what is under the navigation bar',
        );
      }

      // The header's row (the menu on its left, the capsules on its right)
      // and its capsules (Ajustes, Vistas): touchable, so never under the
      // system's buttons.
      expectClear(
        tester.getRect(find.byKey(const ValueKey('floating-header-row')).first),
        'the header row',
      );
      for (final key in const ['chat-settings-button', 'chat-views-button']) {
        final finder = find.byKey(ValueKey(key));
        expect(finder, findsOneWidget, reason: key);
        expectClear(tester.getRect(finder), key);
      }

      // The transcript: the reply's lines end before the bar.
      final reply = tester
          .renderObjectList<RenderParagraph>(find.byType(RichText))
          .where((p) => p.text.toPlainText().contains('168,499'))
          .toList();
      expect(reply, isNotEmpty, reason: 'the reply is on screen');
      for (final line in reply) {
        expectClear(globalRect(line), 'the reply');
      }

      // The composer.
      final composer = find.byType(ConsoleComposer);
      expect(composer, findsOneWidget);
      expectClear(tester.getRect(composer), 'the composer');

      // The screen itself still fills the window: under the bar there is
      // the chat's background, not a gap.
      expect(tester.getRect(find.byType(ChatScreen)), Offset.zero & window);

      // The bar itself: no scrim of Android's own over that background,
      // the page's colour where the bar is still painted (below Android
      // 15), and icons that read on that page.
      final page = Theme.of(
        tester.element(find.byType(ChatScreen)),
      ).hermes.background.withAlpha(0xFF);
      final style = SystemChrome.latestStyle;
      expect(style, isNotNull);
      expect(
        style!.systemNavigationBarContrastEnforced,
        isFalse,
        reason: "Android's scrim covers the app's page under the buttons",
      );
      expect(style.systemNavigationBarColor, page);
      expect(
        style.systemNavigationBarIconBrightness,
        ThemeData.estimateBrightnessForColor(page) == Brightness.dark
            ? Brightness.light
            : Brightness.dark,
        reason: 'the buttons must read on the page under them ($page)',
      );

      await unmount(tester);
    });
  }
}
