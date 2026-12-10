// #235: the system navigation bar follows the app's theme on every screen.
//
// Below Android 15 the bar is opaque and Android paints it from the window
// (the native theme follows the system, not the app's theme): unless the app
// says otherwise it stays light under a dark Console theme. From Android 15
// the app is edge-to-edge and the bar colour is ignored, but the icon
// brightness still comes from the app, and Android's 3-button scrim is turned
// off so the page itself shows under the buttons. So every screen must give
// the bar the theme's page colour and icons that read on it.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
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
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/theme/theme_profile_store.dart';
import 'package:hermes_android/core/widgets/hermes_app_bar.dart';
import 'package:hermes_android/core/widgets/themed_system_bars.dart';
import 'package:hermes_android/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

String _presetId(Brightness brightness) =>
    AppTheme.presets.firstWhere((p) => p.brightness == brightness).id;

ThemeProfileStoreSnapshot _snapshot(String id, {bool followSystem = false}) =>
    ThemeProfileStoreSnapshot(
      customProfiles: const [],
      activeProfileId: id,
      activeComponentProfileId: 'minimal',
      followSystem: followSystem,
    );

Future<HermesAppState> _pumpApp(
  WidgetTester tester,
  ThemeProfileStoreSnapshot themes,
) async {
  final connection = SavedConnection(
    id: 'system-bars-connection',
    label: 'System bars fixture',
    host: '192.168.255.254',
    port: 8642,
    apiKey: 'test-key',
    kind: InstanceKind.vps,
    onDeviceLoopback: true,
  );
  SharedPreferences.setMockInitialValues({
    'onboarding_done': true,
    'app_lock_enabled': false,
  });
  final prefs = await SharedPreferences.getInstance();
  final manager = await ConnectionManager.create(prefs);
  await prefs.setStringList('saved_connections', [
    jsonEncode(connection.toMap()),
  ]);
  manager.activeConnectionId.value = connection.id;
  final notifications = NotificationService(prefs);
  final activeChats = ActiveChatService(
    notifications: notifications,
    policy: ApprovalPolicyService(prefs),
    prefs: prefs,
  );
  addTearDown(activeChats.dispose);
  final secure = SecureStorage();
  await tester.pumpWidget(
    HermesApp(
      connManager: manager,
      appLock: AppLockService(prefs),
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
      initialThemeProfiles: themes,
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  return tester.state<HermesAppState>(find.byType(HermesApp));
}

ThemeData _appTheme(WidgetTester tester) =>
    Theme.of(tester.element(find.byType(Navigator).first));

/// The bar Android is told to paint matches the theme in force.
void _expectBarsFollow(WidgetTester tester, Brightness brightness) {
  final theme = _appTheme(tester);
  expect(theme.brightness, brightness, reason: 'fixture theme');
  final style = SystemChrome.latestStyle;
  expect(style, isNotNull);
  final page = theme.hermes.background.withAlpha(0xFF);
  final icons = brightness == Brightness.dark
      ? Brightness.light
      : Brightness.dark;
  expect(style!.systemNavigationBarColor, page);
  expect(style.systemNavigationBarDividerColor, page);
  expect(style.systemNavigationBarIconBrightness, icons);
  // Android's own contrast scrim (3-button navigation, Android 15+) is off:
  // the app's page shows under the buttons (Ronda 150, the owner's 14066 on its
  // side: the scrim was a light strip over a dark chat).
  expect(style.systemNavigationBarContrastEnforced, isFalse);
  expect(style.statusBarIconBrightness, icons);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final brightness in Brightness.values) {
    testWidgets('${brightness.name} theme: home, a pushed screen with an app '
        'bar and a sheet all keep the bar in the theme', (tester) async {
      final state = await _pumpApp(tester, _snapshot(_presetId(brightness)));
      await tester.pump();
      _expectBarsFollow(tester, brightness);

      final navigator = tester.state<NavigatorState>(
        find.byType(Navigator).first,
      );
      navigator.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(
            appBar: HermesAppBar(title: Text('Probe')),
            body: SizedBox.expand(),
          ),
        ),
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      _expectBarsFollow(tester, brightness);

      showModalBottomSheet<void>(
        context: navigator.context,
        builder: (_) => const SizedBox(height: 120, child: Text('Sheet')),
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      _expectBarsFollow(tester, brightness);
      expect(state.mounted, isTrue);
    });
  }

  testWidgets('switching the theme at runtime repaints the bar', (
    tester,
  ) async {
    final state = await _pumpApp(tester, _snapshot(_presetId(Brightness.dark)));
    await tester.pump();
    _expectBarsFollow(tester, Brightness.dark);

    state.themeProfiles.value = _snapshot(_presetId(Brightness.light));
    await tester.pump();
    await tester.pump();
    _expectBarsFollow(tester, Brightness.light);

    state.themeProfiles.value = _snapshot(_presetId(Brightness.dark));
    await tester.pump();
    await tester.pump();
    _expectBarsFollow(tester, Brightness.dark);
  });

  testWidgets('Auto follows a dark system appearance', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await _pumpApp(
      tester,
      _snapshot(AppTheme.defaultThemeId, followSystem: true),
    );
    await tester.pump();
    _expectBarsFollow(tester, Brightness.dark);
  });

  testWidgets('a black viewer keeps a black bar in a light theme', (
    tester,
  ) async {
    final light = AppTheme.fromId(_presetId(Brightness.light));
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        theme: light,
        navigatorKey: navigatorKey,
        builder: (context, child) => ThemedSystemBars(child: child!),
        home: const Scaffold(body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    expect(
      SystemChrome.latestStyle?.systemNavigationBarColor,
      light.hermes.background.withAlpha(0xFF),
    );

    navigatorKey.currentState!.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => SystemBarsOverDark(
          child: Scaffold(
            backgroundColor: Colors.black,
            appBar: AppBar(backgroundColor: Colors.black),
            body: const SizedBox.expand(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final style = SystemChrome.latestStyle!;
    expect(style.systemNavigationBarColor, Colors.black);
    expect(style.systemNavigationBarIconBrightness, Brightness.light);
    expect(style.systemNavigationBarContrastEnforced, isFalse);

    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(
      SystemChrome.latestStyle?.systemNavigationBarColor,
      light.hermes.background.withAlpha(0xFF),
    );
  });
}
