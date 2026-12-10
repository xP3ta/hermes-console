// Review 3 F1-1: outside Bot Chat a real reply is never hidden. Only the exact,
// unambiguous markers are: `[SILENT]`, `NO_REPLY` or `NO REPLY` as the whole
// reply, and `[SILENT]` or `NO_REPLY` on their own closing line. Hermes 0.23.4
// applies its full rules (case folding, punctuation, CJK words) only to Bot
// Chat (`tui_gateway/prompt_turn.py` `_is_bot_mode_session`); Desktop filters
// nothing in its chats.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/notifications/notification_service.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';
import 'package:hermes_android/core/utils/reply_display.dart';
import 'package:hermes_android/core/utils/silent_reply.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/in_memory_compression_restore_storage.dart';
import 'support/test_api_client.dart';

/// Real replies a normal chat must show as written.
const _realReplies = [
  'Silent.',
  'SILENT',
  'silent',
  'Silent',
  'no_reply',
  'No Reply',
  '.NO_REPLY',
  '*NO_REPLY*',
  'NO   REPLY',
  '沉默',
  '审核',
  '静默。',
  '【静默】',
  '[审核]',
  '[ silent ]',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('normal chat: only exact markers are silent', () {
    test('real replies that look like a marker are shown', () {
      for (final reply in _realReplies) {
        expect(completedVisibleReply(reply), reply, reason: reply);
        expect(isSilentReply(reply), isFalse, reason: reply);
      }
    });

    test('the exact markers are still silent', () {
      for (final reply in [
        '[SILENT]',
        'NO_REPLY',
        'NO REPLY',
        '  NO_REPLY\n',
      ]) {
        expect(completedVisibleReply(reply), '', reason: reply);
      }
    });

    test('a closing line is dropped only when it is [SILENT] or NO_REPLY', () {
      expect(completedVisibleReply('a\nb\n[SILENT]'), 'a\nb');
      expect(completedVisibleReply('Paris.\n\nNO_REPLY\n'), 'Paris.');
      for (final reply in [
        'Antónimos de ruidoso:\nSilent.',
        'Poema\nSILENT',
        'Lista\nNO REPLY',
        'Lista\nno_reply',
        '诗\n沉默',
      ]) {
        expect(completedVisibleReply(reply), reply, reason: reply);
      }
    });

    test('the stream holds only what may become an exact marker', () {
      expect(streamingVisibleReply('Si'), 'Si');
      expect(streamingVisibleReply('Sil'), 'Sil');
      expect(streamingVisibleReply('No'), 'No');
      expect(streamingVisibleReply('沉'), '沉');
      expect(streamingVisibleReply('Lista\nSil'), 'Lista\nSil');
      expect(streamingVisibleReply('NO'), '');
      expect(streamingVisibleReply('[SIL'), '');
      expect(streamingVisibleReply('Paris.\n\nNO_RE'), 'Paris.\n\n');
    });

    test('the transcript keeps a real «Silent.» reply', () {
      final rows = [
        {'role': 'assistant', 'content': 'Silent.', 'id': 7},
        {'role': 'user', 'content': '¿Antónimo de loud en una palabra?'},
      ];
      final shown = ReplyDisplayProjector().project(
        rows,
        streaming: false,
        bodyKeys: const ['reasoning'],
      );
      expect(shown, hasLength(2));
      expect(shown.first['content'], 'Silent.');
      // Bot Chat keeps the server's full rules.
      final bot = ReplyDisplayProjector().project(
        rows,
        streaming: false,
        bodyKeys: const ['reasoning'],
        botChat: true,
      );
      expect(bot, [rows.last]);
    });
  });

  group('notifications follow the chat surface', () {
    late List<MethodCall> calls;
    late NotificationService service;

    setUp(() async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      SharedPreferences.setMockInitialValues({
        'app_locale': 'es',
        'notif_hide_sensitive_content': false,
        'notif_perm_requested': true,
      });
      calls = <MethodCall>[];
      const channel = MethodChannel(
        'dexterous.com/flutter/local_notifications',
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'initialize' ||
                call.method == 'areNotificationsEnabled') {
              return true;
            }
            return null;
          });
      service = NotificationService(await SharedPreferences.getInstance())
        ..appInForeground = false;
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('dexterous.com/flutter/local_notifications'),
            null,
          );
    });

    int shows() => calls.where((call) => call.method == 'show').length;

    test('a normal chat announces a real «Silent.» reply', () async {
      await service.replyReady(preview: 'Silent.', session: 'Antónimos');
      expect(shows(), 1);
    });

    test('a normal chat stays quiet on an exact marker', () async {
      await service.replyReady(preview: 'NO_REPLY', session: 'Antónimos');
      expect(shows(), 0);
    });

    test('Bot Chat stays quiet on the server\'s wider markers', () async {
      await service.replyReady(
        preview: 'Silent.',
        session: 'Bot Chat',
        surface: NotificationChatSurface.bot,
      );
      expect(shows(), 0);
    });
  });

  group('ActiveChat in a normal chat', () {
    test('a completed «Silent.» reply is shown, notified and spoken', () async {
      final fixture = await _startChat();
      addTearDown(fixture.dispose);
      await fixture.complete({'text': 'Silent.'});
      final assistant = fixture.chat.messages
          .where((row) => row['role'] == 'assistant')
          .toList();
      expect(assistant, hasLength(1));
      expect(assistant.single['content'], 'Silent.');
      expect(fixture.chat.deliveredAssistantContent, 'Silent.');
      expect(fixture.chat.visibleAssistantContent, 'Silent.');
    });

    test('a Bot Chat hides «Silent.» as the server does', () async {
      final fixture = await _startChat();
      addTearDown(fixture.dispose);
      fixture.chat.bindNotificationTarget(NotificationChatSurface.bot);
      await fixture.complete({'text': 'Silent.'});
      expect(
        fixture.chat.messages.where((row) => row['role'] == 'assistant'),
        isEmpty,
      );
      expect(fixture.chat.deliveredAssistantContent, '');
      expect(fixture.chat.assistantNarrationContent, '');
    });

    test('an exact marker is still hidden', () async {
      final fixture = await _startChat();
      addTearDown(fixture.dispose);
      await fixture.complete({'text': '[SILENT]'});
      expect(
        fixture.chat.messages.where((row) => row['role'] == 'assistant'),
        isEmpty,
      );
      expect(fixture.chat.deliveredAssistantContent, '');
    });
  });
}

class _Gateway implements HermesDesktopGateway {
  final StreamController<TuiGatewayEvent> _events =
      StreamController<TuiGatewayEvent>.broadcast();
  bool _connected = false;

  @override
  Stream<TuiGatewayEvent> get events => _events.stream;

  @override
  bool get isConnected => _connected;

  @override
  Future<void> connect() async => _connected = true;

  @override
  Future<DesktopSessionBinding> resumeSession(
    String storedSessionId, {
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) async => DesktopSessionBinding(
    runtimeSessionId: 'runtime-silent',
    storedSessionId: storedSessionId,
    created: false,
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

  void emit(String type, Map<String, dynamic> payload) => _events.add(
    TuiGatewayEvent(type: type, sessionId: 'runtime-silent', payload: payload),
  );

  @override
  Future<void> close() async {
    _connected = false;
    if (!_events.isClosed) await _events.close();
  }
}

class _Fixture {
  _Fixture(this.chat, this.gateway);

  final ActiveChat chat;
  final _Gateway gateway;

  Future<void> complete(Map<String, dynamic> payload) async {
    final done = chat.changes.firstWhere(
      (event) => event == ActiveChatEvent.done,
    );
    gateway.emit('message.complete', payload);
    await done.timeout(const Duration(seconds: 1));
  }

  Future<void> dispose() async {
    chat.dispose();
    await Future<void>.delayed(Duration.zero);
  }
}

Future<_Fixture> _startChat() async {
  final gateway = _Gateway();
  final chat = ActiveChat(
    compressionRestoreStore: testCompressionRestoreStore(),
    connection: SavedConnection(
      id: 'conn-silent',
      label: 'Silent scope',
      host: 'example.invalid',
      port: 443,
      apiKey: 'test-only',
      useHttps: true,
      kind: InstanceKind.vps,
    ),
    sessionId: 'stored-silent',
    sessionTitle: 'Silent scope',
    notifications: null,
    onTerminal: () {},
    api: testApiClient(
      baseUrl: 'https://example.invalid',
      httpClient: MockClient((_) async => http.Response('unused', 500)),
    ),
    desktopGateway: gateway,
    terminalReconcileBudget: Duration.zero,
  );
  final accepted = await chat.send(
    fullText: '¿Antónimo de loud en una palabra?',
    model: 'hermes-agent',
    history: const [],
  );
  expect(accepted, isTrue);
  return _Fixture(chat, gateway);
}
