import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:hermes_android/core/widgets/dock.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/chat_screen.dart';
import 'package:hermes_android/core/screens/home_dashboard_screen.dart';
import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/services/app_lock.dart';
import 'package:hermes_android/core/services/approval_policy.dart';
import 'package:hermes_android/core/services/cold_start_store.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/font_size_service.dart';
import 'package:hermes_android/core/services/notifications/notification_service.dart';
import 'package:hermes_android/core/services/secure_storage.dart';
import 'package:hermes_android/core/services/sftp_transfer_service.dart';
import 'package:hermes_android/core/services/ssh_manager.dart';
import 'package:hermes_android/core/services/ssh_session_service.dart';
import 'package:hermes_android/core/widgets/floating_chat_header.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/main.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cs1215_cold_start_store_test.dart' show MemoryColdStartStorage;
import 'support/in_memory_compression_restore_storage.dart';
import 'support/design_shots.dart' show loadDesignFonts;
import 'support/test_api_client.dart';

/// Records every tail file read (each one a decryption in production) and
/// optionally charges [readLatency] per read.
class _RecordingColdStartStorage extends MemoryColdStartStorage {
  _RecordingColdStartStorage(MemoryColdStartStorage from, {this.readLatency}) {
    values.addAll(from.values);
    files.addAll(from.files);
  }

  final Duration? readLatency;
  final List<String> tailReads = [];

  @override
  Future<String?> read(String key) async {
    final latency = readLatency;
    if (latency != null) await Future<void>.delayed(latency);
    return super.read(key);
  }

  @override
  Future<Uint8List?> readFile(String name) async {
    tailReads.add(name);
    final latency = readLatency;
    if (latency != null) await Future<void>.delayed(latency);
    return super.readFile(name);
  }
}

const _connId = 'cold-conn';
const _sessionId = 'stored-last';
const _networkLatency = Duration(milliseconds: 1200);

const _durableRows = <Map<String, dynamic>>[
  {'id': 1, 'role': 'user', 'content': 'pregunta anterior'},
  {'id': 2, 'role': 'assistant', 'content': 'respuesta anterior'},
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'onboarding_done': true,
      'saved_connections': [
        jsonEncode({
          'id': _connId,
          'label': 'Server',
          'host': 'example.invalid',
          'port': 443,
          'use_https': true,
        }),
      ],
      'default_connection_id': _connId,
    });
    final secure = <String, String>{'api_key_$_connId': 'key'};
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          (call) async {
            final args = (call.arguments as Map?) ?? {};
            switch (call.method) {
              case 'read':
                return secure[args['key']];
              case 'write':
                secure[args['key'] as String] = args['value'] as String;
              case 'delete':
                secure.remove(args['key']);
              case 'readAll':
                return Map<String, String>.from(secure);
              case 'containsKey':
                return secure.containsKey(args['key']);
            }
            return null;
          },
        );
    for (final name in [
      'dexterous.com/flutter/local_notifications',
      'flutter_foreground_task/background',
    ]) {
      TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(name), (_) async => null);
    }
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('flutter_foreground_task/methods'),
          (call) async => call.method == 'isRunningService' ? false : null,
        );
  });

  /// Previous process: the user was reading [_sessionId] when Android killed
  /// the app. Its route and tail were persisted (encrypted storage fake).
  Future<MemoryColdStartStorage> previousRun({bool route = true}) async {
    final storage = MemoryColdStartStorage();
    final store = ColdStartStore(storage: storage);
    if (route) {
      await store.rememberRoute(
        const ColdStartRoute(
          kind: ColdStartRouteKind.chat,
          connectionId: _connId,
          profile: 'default',
          sessionId: _sessionId,
          source: 'api_server',
        ),
      );
    }
    await store.saveTail(
      connectionId: _connId,
      profile: 'default',
      storedSessionId: _sessionId,
      routeSessionId: _sessionId,
      aliases: {_sessionId},
      newestFirst: _durableRows.reversed.toList(),
    );
    return storage;
  }

  Future<
    ({
      ActiveChatService chats,
      AppLockService lock,
      NotificationService notifications,
      List<String> reads,
    })
  >
  pumpApp(
    WidgetTester tester, {
    ColdStartStorage? storage,
    Future<List<Map<String, dynamic>>> Function(String id)? network,
    bool locked = false,
    int sessionStatus = 200,
    GlobalKey? captureKey,
    ColdStartStore? coldStartStore,
    Map<String, Object?>? sessionRow,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    if (locked) await prefs.setBool('app_lock_enabled', true);
    final manager = (await tester.runAsync(
      () => ConnectionManager.create(prefs),
    ))!;
    await tester.runAsync(manager.applyDefaultOnLaunch);
    final reads = <String>[];
    final activeChats = ActiveChatService(
      attachDesktopRuntimeOnLoad: false,
      compressionRestoreStore: testCompressionRestoreStore(),
      coldStartStore:
          coldStartStore ??
          (storage == null ? null : ColdStartStore(storage: storage)),
      defaultApiForTesting: (connection) => testApiClient(
        baseUrl: connection.baseUrl,
        httpClient: MockClient((request) async {
          if (sessionRow != null &&
              sessionStatus == 200 &&
              request.url.path.endsWith('/api/sessions/$_sessionId')) {
            return http.Response(
              jsonEncode({'session': sessionRow}),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response(
            sessionStatus == 404 ? '{"error":"not found"}' : '{}',
            sessionStatus,
          );
        }),
      ),
      defaultStoredMessageLoaderForTesting: (id, _) {
        reads.add(id);
        return network?.call(id) ??
            Future<List<Map<String, dynamic>>>.delayed(
              _networkLatency,
              () => List.of(_durableRows),
            );
      },
    );
    final secure = SecureStorage();
    final lock = AppLockService(prefs);
    final notifications = NotificationService(prefs);
    final appWidget = HermesApp(
      connManager: manager,
      appLock: lock,
      approvalPolicy: ApprovalPolicyService(prefs),
      fontSize: FontSizeService(prefs),

      sshManager: SshManager(secure, manager),
      sftpTransfers: SftpTransferService(
        SshManager(secure, manager),
        notifications,
      ),
      sshSessions: SshSessionService(SshManager(secure, manager)),
      notifications: notifications,
      activeChats: activeChats,
    );
    await tester.pumpWidget(
      captureKey == null
          ? appWidget
          : RepaintBoundary(key: captureKey, child: appWidget),
    );
    return (
      chats: activeChats,
      lock: lock,
      notifications: notifications,
      reads: reads,
    );
  }

  /// Fake-clock ms from app start until [finder] shows, or null.
  Future<int?> msUntil(
    WidgetTester tester,
    Finder finder, {
    Duration limit = const Duration(seconds: 12),
    void Function(int elapsedMs)? onTick,
  }) async {
    const step = Duration(milliseconds: 20);
    var elapsed = 0;
    while (elapsed <= limit.inMilliseconds) {
      if (finder.evaluate().isNotEmpty) return elapsed;
      onTick?.call(elapsed);
      await tester.pump(step);
      elapsed += step.inMilliseconds;
    }
    return null;
  }

  Future<void> tearDownApp(WidgetTester tester, ActiveChatService chats) async {
    await tester.pumpWidget(const SizedBox.shrink());
    chats.dispose();
    await tester.pump(const Duration(minutes: 5));
  }

  testWidgets('Home has no residual mascot with shared companion enabled', (
    tester,
  ) async {
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('home_widget'),
          (_) async => true,
        );
    final support = Directory.systemTemp.createTempSync('home-residual-');
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => support.path,
        );
    addTearDown(() {
      TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          );
      support.deleteSync(recursive: true);
    });
    await tester.runAsync(loadDesignFonts);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = FakeViewPadding(top: 24, bottom: 24);
    addTearDown(tester.view.reset);
    final captureKey = GlobalKey();
    final app = await pumpApp(tester, captureKey: captureKey);
    final state = tester.state<HermesAppState>(find.byType(HermesApp));
    await tester.runAsync(state.companion.init);
    // The floating mascot is the app's own pet, not the profile's.
    await tester.runAsync(
      () => state.appCompanion.initAppFromProfile(state.companion),
    );
    await tester.runAsync(() => state.appCompanion.setEnabled(true));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 500));
    expect(state.companion.isInitialized, isTrue);
    expect(state.appCompanion.isInitialized, isTrue);
    expect(state.appCompanion.enabled, isTrue);
    expect(find.byType(HomeDashboardScreen), findsOneWidget);
    final home = find.byType(HomeDashboardScreen);
    expect(
      find.descendant(
        of: home,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget.runtimeType.toString() == 'CompanionRoamingOverlay' ||
              widget.runtimeType.toString() == 'CompanionHomeMascot',
        ),
      ),
      findsNothing,
    );
    expect(find.byType(Dock), findsOneWidget);
    final dock = tester.widget<Dock>(find.byType(Dock));
    expect(dock.actions[DockItemId.home]?.selected, isTrue);
    expect(dock.actions[DockItemId.create]?.onTap, isNotNull);
    // Outside chats the pet is the floating mascot, above the navigator:
    // one of it, with the presence nobody has touched ("En toda la app").
    const floatingPet = ValueKey('mascot-overlay-sprite');
    expect(find.byKey(floatingPet), findsOneWidget);
    expect(
      find.descendant(of: home, matching: find.byKey(floatingPet)),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
    final boundary =
        captureKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final root = Platform.environment['TMPDIR'];
      if (root != null) {
        await File(
          '$root/home-residual-synthetic.png',
        ).writeAsBytes(bytes!.buffer.asUint8List());
      }
      image.dispose();
    });
    // Exercise the surviving Home-owned dock callback through the real route.
    dock.actions[DockItemId.create]!.onTap!();
    expect(await msUntil(tester, find.byType(ChatScreen)), isNotNull);
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(ChatScreen), findsOneWidget);
    // In a chat the pet is on the island: nothing floats.
    expect(find.byKey(floatingPet), findsNothing);
    final navigator = Navigator.of(tester.element(find.byType(ChatScreen)));
    navigator.pop();
    await tester.pump(const Duration(seconds: 1));
    navigator.pop();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(HomeDashboardScreen).hitTestable(), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(floatingPet), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tearDownApp(tester, app.chats);
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('home_widget'), null);
  });

  final lastChatContent = find.textContaining('respuesta anterior');

  testWidgets('before: a cold start lands on Home and the last chat paints '
      'only after a tap plus the network read', (tester) async {
    // No persisted continuity: the 1.2.15 candidate behaviour.
    final app = await pumpApp(tester);
    var openedAt = -1;
    final ms = await msUntil(
      tester,
      lastChatContent,
      onTick: (elapsed) {
        // Best case for the user: they tap the chat the very frame Home
        // appears.
        if (openedAt >= 0 ||
            find.byType(HomeDashboardScreen).hitTestable().evaluate().isEmpty) {
          return;
        }
        openedAt = elapsed;
        Navigator.of(tester.element(find.byType(Navigator).first)).push(
          PageRouteBuilder<void>(
            transitionDuration: Duration.zero,
            pageBuilder: (_, _, _) => ChatScreen(
              connection: SavedConnection(
                id: _connId,
                label: 'Server',
                host: 'example.invalid',
                port: 443,
                apiKey: 'key',
                useHttps: true,
              ),
              session: const Session(
                id: _sessionId,
                title: '',
                model: '',
                source: 'api_server',
                messageCount: 2,
                isActive: false,
                preview: '',
                startedAt: 0,
              ),
            ),
          ),
        );
      },
    );
    // ignore: avoid_print
    print(
      'cs1215 before: home at ${openedAt}ms, last chat content at '
      '${ms}ms',
    );
    // Home is on screen from the first frame now (no intro in front).
    expect(openedAt, greaterThanOrEqualTo(0));
    expect(ms, greaterThanOrEqualTo(openedAt + _networkLatency.inMilliseconds));
    await tearDownApp(tester, app.chats);
  });

  testWidgets('after: a cold start reopens the last chat and paints its '
      'cached tail before the network answers, then reconciles', (
    tester,
  ) async {
    final storage = (await tester.runAsync(previousRun))!;
    final network = Completer<List<Map<String, dynamic>>>();
    final app = await pumpApp(
      tester,
      storage: storage,
      network: (_) => network.future,
    );
    final ms = await msUntil(tester, lastChatContent);
    // ignore: avoid_print
    print('cs1215 after: last chat content at ${ms}ms');
    expect(ms, isNotNull);
    expect(find.byType(ChatScreen), findsOneWidget);
    // Marked as cached and never accepted as authoritative.
    expect(
      find.byKey(const ValueKey('chat-cached-transcript')),
      findsOneWidget,
    );
    final chat = app.chats.of(_connId, _sessionId)!;
    expect(chat.showingCachedTranscript, isTrue);
    expect(chat.messagesLoaded, isFalse);
    // The server read started immediately.
    expect(app.reads, [_sessionId]);

    network.complete([
      ..._durableRows,
      {'id': 3, 'role': 'user', 'content': 'escrita en Desktop'},
      {'id': 4, 'role': 'assistant', 'content': 'respuesta del servidor'},
    ]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('respuesta del servidor'), findsWidgets);
    expect(find.textContaining('respuesta anterior'), findsWidgets);
    expect(find.byKey(const ValueKey('chat-cached-transcript')), findsNothing);
    expect(chat.showingCachedTranscript, isFalse);
    // Reconciled exactly once: no duplicated rows.
    expect(
      chat.messages.where((m) => m['content'] == 'respuesta anterior'),
      hasLength(1),
    );
    await tearDownApp(tester, app.chats);
  });

  testWidgets('with App Lock on, nothing of the chat is built before unlock', (
    tester,
  ) async {
    final storage = (await tester.runAsync(previousRun))!;
    final app = await pumpApp(tester, storage: storage, locked: true);
    // Frame by frame through the hand-off: a single long pump would
    // skip the frames where a premature push would build the chat.
    for (var i = 0; i < 16; i++) {
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(ChatScreen, skipOffstage: false), findsNothing);
    }
    expect(find.byType(ChatScreen, skipOffstage: false), findsNothing);
    expect(lastChatContent.evaluate(), isEmpty);
    expect(app.reads, isEmpty);

    app.lock.unlock();
    final ms = await msUntil(tester, lastChatContent);
    expect(ms, isNotNull);
    expect(find.byType(ChatScreen), findsOneWidget);
    await tearDownApp(tester, app.chats);
  });

  group('App Lock: no tail is decrypted before unlock', () {
    for (final latency in const [Duration.zero, Duration(milliseconds: 60)]) {
      testWidgets('locked cold start, read latency ${latency.inMilliseconds} '
          'ms', (tester) async {
        final storage = _RecordingColdStartStorage(
          (await tester.runAsync(previousRun))!,
          readLatency: latency,
        );
        final app = await pumpApp(tester, storage: storage, locked: true);
        // Frame by frame through the hand-off and the lock screen.
        for (var i = 0; i < 160; i++) {
          await tester.pump(const Duration(milliseconds: 50));
          expect(storage.tailReads, isEmpty, reason: 'frame $i');
          expect(find.byType(ChatScreen, skipOffstage: false), findsNothing);
        }
        expect(app.reads, isEmpty);

        app.lock.unlock();
        final ms = await msUntil(tester, lastChatContent);
        // ignore: avoid_print
        print(
          'cs1215 app-lock latency=${latency.inMilliseconds}ms: unlock to '
          'cached chat painted in ${ms}ms',
        );
        expect(ms, isNotNull);
        expect(storage.tailReads, isNotEmpty);
        // Painted from the cache, before the network answers.
        expect(
          find.byKey(const ValueKey('chat-cached-transcript')),
          findsOneWidget,
        );
        expect(ms, lessThan(_networkLatency.inMilliseconds));
        await tearDownApp(tester, app.chats);
      });
    }

    testWidgets('without App Lock the first chat frame paints the decrypted '
        'tail, as before', (tester) async {
      final storage = _RecordingColdStartStorage(
        (await tester.runAsync(previousRun))!,
      );
      final app = await pumpApp(tester, storage: storage);
      final ms = await msUntil(tester, lastChatContent);
      // ignore: avoid_print
      print('cs1215 no app-lock: cached chat painted at ${ms}ms');
      expect(ms, isNotNull);
      expect(storage.tailReads, isNotEmpty);
      expect(
        find.byKey(const ValueKey('chat-cached-transcript')),
        findsOneWidget,
      );
      await tearDownApp(tester, app.chats);
    });
  });

  testWidgets('unmounting the shell while App Lock waits drops the unlock '
      'listener and never opens the chat afterwards', (tester) async {
    final storage = (await tester.runAsync(previousRun))!;
    final app = await pumpApp(tester, storage: storage, locked: true);
    for (var i = 0; i < 16; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    // ignore: invalid_use_of_protected_member
    expect(app.lock.locked.hasListeners, isTrue);
    final run = tester
        .state<HermesAppState>(find.byType(HermesApp))
        .debugStartupDestinationRun;
    expect(run, isNotNull);
    var waitEnded = false;
    unawaited(run!.whenComplete(() => waitEnded = true));
    await tester.pump();
    expect(waitEnded, isFalse, reason: 'still parked on App Lock');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    // The remembered-route waiter was the only listener left behind.
    // ignore: invalid_use_of_protected_member
    expect(app.lock.locked.hasListeners, isFalse);
    // And its parked Future ends with the unmount instead of hanging
    // forever (the lock is still on: nothing else could complete it).
    expect(waitEnded, isTrue);
    app.lock.unlock();
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(app.reads, isEmpty);
    app.chats.dispose();
    await tester.pump(const Duration(minutes: 5));
  });

  testWidgets('a pending notification open wins over the remembered route', (
    tester,
  ) async {
    final storage = (await tester.runAsync(previousRun))!;
    final app = await pumpApp(tester, storage: storage);
    // Tapped on the first frames of a cold start (from the notification):
    // it wins over the remembered route.
    unawaited(
      app.notifications.deliverOpenForTesting(
        const NotificationOpen(
          connId: _connId,
          sessionId: 'from-notification',
          profile: 'default',
        ),
      ),
    );
    for (var i = 0; i < 16; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    final screens = tester
        .widgetList<ChatScreen>(find.byType(ChatScreen, skipOffstage: false))
        .map((s) => s.session.id)
        .toList();
    expect(screens, ['from-notification']);
    expect(app.reads, isNot(contains(_sessionId)));
    await tearDownApp(tester, app.chats);
  });

  testWidgets('a notification tapped while App Lock covers the cold start '
      'wins over the remembered route after unlock', (tester) async {
    final storage = (await tester.runAsync(previousRun))!;
    final app = await pumpApp(tester, storage: storage, locked: true);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    // Deferred by the lock, kept pending for delivery after unlock.
    unawaited(
      app.notifications.deliverOpenForTesting(
        const NotificationOpen(
          connId: _connId,
          sessionId: 'from-notification',
          profile: 'default',
        ),
      ),
    );
    await tester.pump();
    expect(app.notifications.hasPendingOpen, isTrue);
    app.lock.unlock();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    final screens = tester
        .widgetList<ChatScreen>(find.byType(ChatScreen, skipOffstage: false))
        .map((s) => s.session.id)
        .toList();
    expect(screens, ['from-notification']);
    expect(app.reads, isNot(contains(_sessionId)));
    await tearDownApp(tester, app.chats);
  });

  testWidgets('a remembered chat deleted elsewhere returns to Home and its '
      'cache is dropped', (tester) async {
    final storage = (await tester.runAsync(previousRun))!;
    final app = await pumpApp(
      tester,
      storage: storage,
      network: (_) => Future<List<Map<String, dynamic>>>.delayed(
        const Duration(milliseconds: 200),
        () => throw Exception('HTTP 404: session not found'),
      ),
      sessionStatus: 404,
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(find.byType(ChatScreen), findsNothing);
    expect(find.byType(HomeDashboardScreen), findsOneWidget);
    expect(lastChatContent.evaluate(), isEmpty);
    final fresh = ColdStartStore(storage: storage);
    expect((await tester.runAsync(fresh.loadTails))!, isEmpty);
    expect(await tester.runAsync(() => fresh.routeFor(_connId)), isNull);
    await tearDownApp(tester, app.chats);
  });

  // el propietario, 08-dic (APK 14083, Fold y Pixel): tras arrancar en frío, el chat
  // que la app reabre sola enseñaba en la cabecera solo «En línea», sin su
  // título, y no llegaba nunca. La ruta recordada solo guarda ids. Regla:
  // el título del chat siempre se ve; sin título, el genérico, nunca vacío.
  final headerTitle = find.byKey(const ValueKey('chat-header-title'));
  String shownTitle(WidgetTester tester) =>
      tester.widget<Text>(headerTitle).data ?? '';
  const longTitle =
      'Noticias de hoy #3: resumen de prensa internacional, economía, '
      'tecnología y deportes del lunes';

  /// The phone's width in dp: the Fold (1248 px at 2.8125) and ~600.
  void viewWidth(WidgetTester tester, double width) {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = Size(width, 900);
    addTearDown(tester.view.reset);
  }

  /// [title] is drawn: one line, between the two capsules, wide enough to
  /// read (not cropped to nothing).
  void expectTitleSeen(WidgetTester tester, String title) {
    expect(headerTitle, findsOneWidget);
    expect(shownTitle(tester), title);
    final rect = tester.getRect(headerTitle);
    final menu = tester.getRect(
      find.byKey(const ValueKey('floating-header-capsule-start')),
    );
    final end = tester.getRect(
      find.byKey(const ValueKey('floating-header-capsule-end')),
    );
    expect(rect.width, greaterThanOrEqualTo(ChatHeaderTitleRow.minTitleWidth));
    expect(rect.left, greaterThanOrEqualTo(menu.right));
    expect(rect.right, lessThanOrEqualTo(end.left));
    expect(rect.height, greaterThan(0));
  }

  /// The previous process also kept Home's recents with [title] for the
  /// remembered chat; this one decrypts them before runApp, as
  /// `primeHomeRecents` does.
  Future<ColdStartStore> primedRecents(
    WidgetTester tester,
    MemoryColdStartStorage storage,
    String title,
  ) async {
    await tester.runAsync(
      () => ColdStartStore(storage: storage).saveRecents(
        connectionId: _connId,
        profile: 'default',
        sessions: [
          Session(
            id: _sessionId,
            title: title,
            model: '',
            source: 'api_server',
            messageCount: 2,
            isActive: false,
            preview: 'pregunta anterior',
            startedAt: 0,
          ),
        ],
      ),
    );
    final primed = ColdStartStore(storage: storage);
    await primed.loadRecents(connectionId: _connId, profile: 'default');
    return primed;
  }

  for (final width in const [444.0, 600.0]) {
    testWidgets('@${width.toInt()} the reopened chat shows its title from the '
        'recents the bootstrap primed, a long one too', (tester) async {
      viewWidth(tester, width);
      final storage = (await tester.runAsync(previousRun))!;
      final app = await pumpApp(
        tester,
        storage: storage,
        coldStartStore: await primedRecents(tester, storage, longTitle),
        network: (_) => Completer<List<Map<String, dynamic>>>().future,
      );
      expect(await msUntil(tester, find.byType(ChatScreen)), isNotNull);
      await tester.pump(const Duration(milliseconds: 100));
      expectTitleSeen(tester, longTitle);
      await tearDownApp(tester, app.chats);
    });

    testWidgets('@${width.toInt()} without a saved row nor a titled server '
        'row the reopened chat says the generic title, never nothing', (
      tester,
    ) async {
      viewWidth(tester, width);
      final storage = (await tester.runAsync(previousRun))!;
      final app = await pumpApp(tester, storage: storage);
      expect(await msUntil(tester, find.byType(ChatScreen)), isNotNull);
      final generic = Strings.of(tester.element(find.byType(ChatScreen)))
          .i18n1215Conversation;
      expect(generic, isNotEmpty);
      await tester.pump(const Duration(milliseconds: 100));
      expectTitleSeen(tester, generic);
      // The transcript and the session row are read: still the generic.
      await tester.pump(_networkLatency);
      await tester.pump(const Duration(seconds: 2));
      expectTitleSeen(tester, generic);
      await tearDownApp(tester, app.chats);
    });
  }

  testWidgets('without a saved row the reopened chat takes the title the '
      'server row has (App Lock, another profile, an older chat)', (
    tester,
  ) async {
    viewWidth(tester, 444);
    final storage = (await tester.runAsync(previousRun))!;
    final app = await pumpApp(
      tester,
      storage: storage,
      sessionRow: {
        'id': _sessionId,
        'title': 'Noticias de hoy #3',
        'source': 'api_server',
        'message_count': 2,
        'started_at': 0,
      },
    );
    expect(await msUntil(tester, find.byType(ChatScreen)), isNotNull);
    final titled = await msUntil(
      tester,
      find.byWidgetPredicate(
        (widget) =>
            widget is Text &&
            widget.key == const ValueKey('chat-header-title') &&
            widget.data == 'Noticias de hoy #3',
      ),
      limit: const Duration(seconds: 6),
    );
    expect(titled, isNotNull, reason: 'header: «${shownTitle(tester)}»');
    expectTitleSeen(tester, 'Noticias de hoy #3');
    await tearDownApp(tester, app.chats);
  });
}
