// The app root registers the `hermes/memory` handler (Android's
// onTrimMemory levels); when the root goes, the handler goes with it
// instead of keeping the disposed state (and its voice service) reachable.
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
import 'package:hermes_android/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _notifications = MethodChannel(
  'dexterous.com/flutter/local_notifications',
);
const _memory = MethodChannel('hermes/memory');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    messenger.setMockMethodCallHandler(_notifications, (call) async {
      return switch (call.method) {
        'initialize' || 'areNotificationsEnabled' => true,
        'getNotificationAppLaunchDetails' => {
          'notificationLaunchedApp': false,
          'notificationResponse': null,
        },
        'getActiveNotifications' => const <Object?>[],
        _ => null,
      };
    });
  });

  tearDown(() => messenger.setMockMethodCallHandler(_notifications, null));

  /// What the platform gets back for a trimMemory call: null when nobody
  /// in Dart listens on the channel any more.
  Future<ByteData?> trimMemory() async {
    ByteData? reply;
    await messenger.handlePlatformMessage(
      _memory.name,
      _memory.codec.encodeMethodCall(const MethodCall('trimMemory')),
      (data) => reply = data,
    );
    return reply;
  }

  testWidgets('the memory handler goes with the app root', (tester) async {
    SharedPreferences.setMockInitialValues({
      'onboarding_done': true,
      'notif_perm_requested': true,
    });
    final prefs = await SharedPreferences.getInstance();
    final manager = await ConnectionManager.create(prefs);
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
      ),
    );
    await tester.pump();
    expect(await trimMemory(), isNotNull, reason: 'the app listens');

    await tester.pump(const Duration(seconds: 6));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));

    expect(
      await trimMemory(),
      isNull,
      reason: 'the disposed app root still handles hermes/memory',
    );
  });
}
