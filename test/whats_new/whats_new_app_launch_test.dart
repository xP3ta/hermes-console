// «Novedades de esta versión» en el arranque real de la app: sale una vez
// tras actualizar, encima de Home y nunca del bloqueo ni de la intro; no sale
// en una instalación nueva ni al arrancar dos veces seguidas.
//
// Mismo arnés que `ns1215_open_straight_into_app_test.dart`.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/home_dashboard_screen.dart';
import 'package:hermes_android/core/screens/lock_screen.dart';
import 'package:hermes_android/core/screens/onboarding_screen.dart';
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
import 'package:hermes_android/core/whats_new/whats_new_gate.dart';
import 'package:hermes_android/core/whats_new/whats_new_sheet.dart' show WhatsNewView;
import 'package:hermes_android/main.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../cs1215_cold_start_store_test.dart' show MemoryColdStartStorage;
import '../support/in_memory_compression_restore_storage.dart';
import '../support/test_api_client.dart';

const _connId = 'wn-conn';
/// La ventana, sea página entera (móvil) u hoja ancha (800 dp de las pruebas).
final _page = find.byType(WhatsNewView);

Map<String, Object> _configuredPrefs({String? seen}) => {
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
  kWhatsNewSeenVersionKey: ?seen,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    WhatsNewGate.resetForTesting();
    PackageInfo.setMockInitialValues(
      appName: 'Console',
      packageName: 'dev.xpetalab.hermes',
      version: '1.5.0',
      buildNumber: '14050',
      buildSignature: '',
    );
    final secure = <String, String>{'api_key_$_connId': 'key'};
    final messenger = TestWidgetsFlutterBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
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
      'hermes/new_session_launch',
    ]) {
      messenger.setMockMethodCallHandler(
        MethodChannel(name),
        (_) async => null,
      );
    }
    messenger.setMockMethodCallHandler(
      const MethodChannel('flutter_foreground_task/methods'),
      (call) async => call.method == 'isRunningService' ? false : null,
    );
  });

  Future<({ActiveChatService chats, AppLockService lock})> pumpApp(
    WidgetTester tester, {
    required SharedPreferences prefs,
    bool locked = false,
  }) async {
    if (locked) await prefs.setBool('app_lock_enabled', true);
    final manager = (await tester.runAsync(
      () => ConnectionManager.create(prefs),
    ))!;
    await tester.runAsync(manager.applyDefaultOnLaunch);
    final activeChats = ActiveChatService(
      attachDesktopRuntimeOnLoad: false,
      compressionRestoreStore: testCompressionRestoreStore(),
      coldStartStore: ColdStartStore(storage: MemoryColdStartStorage()),
      defaultApiForTesting: (connection) => testApiClient(
        baseUrl: connection.baseUrl,
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      ),
      defaultStoredMessageLoaderForTesting: (_, _) =>
          Completer<List<Map<String, dynamic>>>().future,
    );
    final secure = SecureStorage();
    final lock = AppLockService(prefs);
    final notifications = NotificationService(prefs);
    await tester.pumpWidget(
      HermesApp(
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
      ),
    );
    return (chats: activeChats, lock: lock);
  }

  Future<void> tearDownApp(WidgetTester tester, ActiveChatService chats) async {
    await tester.pumpWidget(const SizedBox.shrink());
    chats.dispose();
    await tester.pump(const Duration(minutes: 5));
  }

  /// Pumps until [finder] shows or [frames] pass; real async work (the
  /// PackageInfo read) gets a turn between frames.
  Future<bool> pumpFor(
    WidgetTester tester,
    Finder finder, {
    int frames = 60,
  }) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (finder.evaluate().isNotEmpty) return true;
    }
    return false;
  }

  final home = find.byType(HomeDashboardScreen, skipOffstage: false);

  testWidgets('tras actualizar sale una vez sobre Home; arrancar otra vez '
      'no la repite', (tester) async {
    SharedPreferences.setMockInitialValues(_configuredPrefs(seen: '1.4.4'));
    final prefs = await SharedPreferences.getInstance();
    var app = await pumpApp(tester, prefs: prefs);
    expect(await pumpFor(tester, _page), isTrue);
    expect(home, findsOneWidget, reason: 'Home sigue debajo');
    expect(prefs.getString(kWhatsNewSeenVersionKey), '1.5.0');
    await tester.tap(find.byKey(const ValueKey('whats-new-done')));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(_page, findsNothing);
    await tearDownApp(tester, app.chats);

    // Segundo arranque en el mismo proceso, mismas prefs.
    app = await pumpApp(tester, prefs: prefs);
    expect(await pumpFor(tester, _page), isFalse);
    await tearDownApp(tester, app.chats);

    // Y un proceso nuevo: la marca manda.
    WhatsNewGate.resetForTesting();
    app = await pumpApp(tester, prefs: prefs);
    expect(await pumpFor(tester, _page), isFalse);
    await tearDownApp(tester, app.chats);
  });

  testWidgets('quien llega desde 1.4.x sin marca también la ve', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(_configuredPrefs());
    final prefs = await SharedPreferences.getInstance();
    final app = await pumpApp(tester, prefs: prefs);
    expect(await pumpFor(tester, _page), isTrue);
    await tearDownApp(tester, app.chats);
  });

  testWidgets('instalación nueva: la intro, sin novedades, y la versión queda '
      'guardada', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final app = await pumpApp(tester, prefs: prefs);
    expect(await pumpFor(tester, _page), isFalse);
    expect(find.byType(OnboardingScreen), findsOneWidget);
    expect(prefs.getString(kWhatsNewSeenVersionKey), '1.5.0');
    await tearDownApp(tester, app.chats);
  });

  testWidgets('con la app bloqueada espera al desbloqueo', (tester) async {
    SharedPreferences.setMockInitialValues(_configuredPrefs(seen: '1.4.4'));
    final prefs = await SharedPreferences.getInstance();
    final app = await pumpApp(tester, prefs: prefs, locked: true);
    expect(await pumpFor(tester, _page), isFalse);
    expect(find.byType(LockScreen), findsOneWidget);
    expect(prefs.getString(kWhatsNewSeenVersionKey), '1.4.4');
    app.lock.unlock();
    expect(await pumpFor(tester, _page), isTrue);
    expect(find.byType(LockScreen), findsNothing);
    await tearDownApp(tester, app.chats);
  });
}
