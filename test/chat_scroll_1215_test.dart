import 'support/live_chat_v4.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:hermes_android/core/widgets/chat/chat_message_frame.dart'
    show ChatMessageTimestampReserve;
import 'package:hermes_android/core/widgets/chat/console_composer.dart';
import 'package:hermes_android/core/widgets/chat/live_reply_reveal.dart';
import 'package:hermes_android/core/widgets/chat/message_reaction_bar.dart';
import 'package:hermes_android/core/widgets/frosted_backdrop.dart'
    show FrostedBackdropPolicy;
import 'package:hermes_android/core/models/desktop_session_snapshot.dart';
import 'package:hermes_android/core/models/message_reaction.dart';
import 'package:hermes_android/core/screens/chat_screen.dart';
import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/services/app_lock.dart';
import 'package:hermes_android/core/services/approval_policy.dart';
import 'package:hermes_android/core/services/chat_draft_store.dart';
import 'package:hermes_android/core/services/chat_stream_trace.dart';
import 'package:hermes_android/core/models/attachment_draft.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/font_size_service.dart';
import 'package:hermes_android/core/services/notifications/notification_service.dart';
import 'package:hermes_android/core/services/message_reaction_prefs.dart';
import 'package:hermes_android/core/widgets/generated_image_card.dart';
import 'package:hermes_android/core/services/secure_storage.dart';
import 'package:hermes_android/core/services/sftp_transfer_service.dart';
import 'package:hermes_android/core/services/ssh_manager.dart';
import 'package:hermes_android/core/services/ssh_session_service.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';
import 'package:hermes_android/core/services/turn_outbox_store.dart';
import 'package:hermes_android/core/utils/unread_rules.dart';
import 'package:hermes_android/main.dart';
import 'package:hermes_android/core/widgets/floating_chat_header.dart';
import 'package:hermes_android/core/theme/app_theme.dart';

import 'support/bottom_transparency.dart';
import 'support/test_api_client.dart';

// ignore: unused_element
ScrollPosition _primaryVerticalScrollPosition(
  WidgetTester tester,
  Finder candidates,
) {
  final states = tester
      .stateList<ScrollableState>(candidates)
      .where((state) => state.position.axis == Axis.vertical)
      .toList(growable: false);
  expect(states, isNotEmpty);
  final primary = states.reduce(
    (current, candidate) =>
        candidate.position.maxScrollExtent > current.position.maxScrollExtent
        ? candidate
        : current,
  );
  return primary.position;
}

class _StreamingGateway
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
    runtimeSessionId: 'runtime-scroll-stress',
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
    runtimeSessionId: 'runtime-scroll-stress',
    storedSessionId: storedSessionId,
    created: false,
  );

  @override
  Future<DesktopSessionSnapshot> createForFirstSubmit({
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) async => const DesktopSessionSnapshot(
    runtimeSessionId: 'runtime-scroll-stress',
    storedSessionId: 'sess-scroll-stress',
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
        sessionId: 'runtime-scroll-stress',
        payload: payload,
      ),
    );
  }

  @override
  Future<void> close() async {
    if (!_events.isClosed) await _events.close();
  }
}

/// QA 14039: a legacy viewer (hermes serve v0.23.4 shape) of a live reply with
/// the next prompt queued behind it. Snapshots follow the real wire: marked
/// stand-in row + `queued`; once drained the second prompt is a stored row.
class _ViewerGateway extends _StreamingGateway {
  /// 0: first turn live, second queued. 1: first sealed, second running.
  /// 2: both sealed (the successor's end, QA 14047 done2).
  int phase = 0;
  bool queuedAtOpen = true;

  /// A new chat: no earlier turns above the first prompt.
  bool fresh = false;

  static String reply() => [
    for (var i = 0; i < 12; i++)
      'PXQ-LIVE-${i.toString().padLeft(2, '0')} ${List.filled(12, 'texto de lectura').join(' ')}.',
  ].join('\n\n');

  /// The queued turn's reply: two short paragraphs, about 500 dp with its
  /// header at the Pixel's geometry (QA 14046 trace on the Pixel: h=410).
  static String successorReply() => [
    for (var i = 0; i < 2; i++)
      'PXQ-NEXT-${i.toString().padLeft(2, '0')} ${List.filled(6, 'segunda respuesta').join(' ')}.',
  ].join('\n\n');

  List<Map<String, dynamic>> old() => [
    for (var turn = 0; turn < (fresh ? 0 : 30); turn++) ...[
      {
        'role': 'user',
        'text': 'Pregunta histórica $turn con contexto adicional.',
        'row_id': 100 + turn * 2,
        'timestamp': 1795000000.0 + turn,
      },
      {
        'role': 'assistant',
        'text':
            'Respuesta histórica $turn. Este texto ocupa varias líneas para que '
            'el historial tenga suficiente recorrido y el lector pueda quedarse a mitad.',
        'row_id': 101 + turn * 2,
        'timestamp': 1795000000.5 + turn,
      },
    ],
  ];

  @override
  Future<DesktopSessionSnapshot> resumeExisting(
    String storedSessionId, {
    String profile = '',
    bool omitMessages = false,
    bool deferHistory = false,
  }) async {
    final drained = phase >= 1;
    final sealed = phase == 2;
    return DesktopSessionSnapshot.fromJson(
      {
        'session_id': 'runtime-scroll-stress',
        'session_key': storedSessionId,
        'messages': [
          ...old(),
          {
            'role': 'user',
            'text': 'PXQ-FIRST LEGACY',
            'row_id': 1,
            'timestamp': 1795563130.2,
          },
          if (!drained && queuedAtOpen)
            {
              'role': 'user',
              'text': 'PXQ-SECOND LEGACY',
              'row_id': 2,
              'timestamp': 1795563134.5,
              'display_metadata': {'_queued_prompt': true},
            },
          if (drained) ...[
            {
              'role': 'assistant',
              'text': reply(),
              'row_id': 3,
              'timestamp': 1795563150.0,
            },
            {
              'role': 'user',
              'text': 'PXQ-SECOND LEGACY',
              'row_id': 4,
              'timestamp': 1795563150.5,
            },
            if (sealed)
              {
                'role': 'assistant',
                'text': successorReply(),
                'row_id': 5,
                'timestamp': 1795563170.0,
              },
          ],
        ],
        if (!sealed)
          'inflight': drained
              ? {
                  'user': 'PXQ-SECOND LEGACY',
                  'assistant': '',
                  'streaming': true,
                }
              : {
                  'user': 'PXQ-FIRST LEGACY',
                  'assistant': reply(),
                  'streaming': true,
                },
        if (!drained && queuedAtOpen) 'queued': {'user': 'PXQ-SECOND LEGACY'},
        if (!sealed) 'turn_started_at': drained ? 1795563150.4 : 1795563130.15,
        'running': !sealed,
        'status': sealed ? 'idle' : 'working',
      },
      requestedStoredSessionId: storedSessionId,
      created: false,
      method: 'session.resume',
    );
  }
}

/// A server that stores reactions (`message.react` confirmed): with the
/// setting on, every row with a transcript id shows its reaction bar.
mixin _Reacts on _StreamingGateway implements HermesMessageReactionGateway {
  @override
  bool get messageReactionsAvailable => true;

  @override
  Future<bool> confirmMessageReactions(String runtimeSessionId) async => true;

  @override
  Future<({int rowId, List<MessageReaction> reactions})> reactToMessage(
    String runtimeSessionId, {
    int? rowId,
    String? newestRole,
    String? emoji,
    String? profile,
  }) async => (rowId: rowId ?? 0, reactions: const <MessageReaction>[]);
}

class _ReactingViewerGateway extends _ViewerGateway with _Reacts {}

class _ReactingStreamingGateway extends _StreamingGateway with _Reacts {}

/// A draft store that always restores [draft]: the composer opens with it.
class _OneDraftStore extends ChatDraftStore {
  _OneDraftStore(super.prefs, this.draft);

  final ChatDraft draft;

  @override
  Future<ChatDraft> load(
    String connectionId,
    String sessionId, {
    String profile = 'default',
    bool claimUnscopedLegacy = false,
  }) async => draft;
}

/// A 1x1 PNG, for an image attachment staged in the composer.
final _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGA'
  'WjR9awAAAABJRU5ErkJggg==',
);

SavedConnection _connection() => SavedConnection(
  id: 'conn-scroll-stress',
  label: 'Scroll stress',
  host: 'example.test',
  port: 8642,
  apiKey: 'test-key',
);

Session _session() => Session(
  id: 'sess-scroll-stress',
  title: 'Prueba de scroll',
  model: 'hermes-agent',
  source: 'mobile',
  messageCount: 0,
  isActive: true,
  preview: '',
  startedAt: 0,
);

ApiClient _safeApi() => testApiClient(
  baseUrl: 'https://example.test',
  httpClient: MockClient((_) async => http.Response('not found', 404)),
);

List<Map<String, dynamic>> _history({int turns = 30, String prefix = 'h'}) {
  final messages = <Map<String, dynamic>>[];
  for (var turn = turns - 1; turn >= 0; turn--) {
    messages.add({
      'id': '$prefix-a-$turn',
      'role': 'assistant',
      'content':
          'Respuesta histórica $turn. '
          'Este texto ocupa varias líneas para que el historial tenga '
          'suficiente recorrido y el lector pueda quedarse a mitad.',
    });
    messages.add({
      'id': '$prefix-u-$turn',
      'role': 'user',
      'content': 'Pregunta histórica $turn con contexto adicional.',
    });
  }
  return messages;
}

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
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => Directory.systemTemp.path,
        );
  });

  Future<ActiveChat> pumpChat(
    WidgetTester tester,
    _StreamingGateway gateway, {
    List<Map<String, dynamic>>? history,
    Map<String, Object> initialPrefs = const {},
    int Function()? wallClockMs,
    bool earlierAvailable = false,
    Future<void> Function(ActiveChat chat)? beforeOpen,
    ChatDraftStore Function(SharedPreferences prefs)? draftStore,
  }) async {
    tester.platformDispatcher.localesTestValue = [const Locale('es')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);

    SharedPreferences.setMockInitialValues({
      ...initialPrefs,
      'onboarding_done': true,
    });
    final prefs = await SharedPreferences.getInstance();
    final connectionManager = await ConnectionManager.create(prefs);
    final secureStorage = SecureStorage();
    final activeChats = ActiveChatService();
    final connection = _connection();
    final chat = activeChats.attach(
      connection: connection,
      sessionId: 'sess-scroll-stress',
      sessionTitle: 'Prueba de scroll',
      api: _safeApi(),
      desktopGateway: gateway,
      disableForegroundKeepAlive: true,
      wallClockMsForTesting: wallClockMs,
    );
    chat
      ..internalMessagesForTesting = history ?? _history()
      ..messagesLoaded = true;
    if (earlierAvailable) chat.earlierMessagesAvailableForTesting = true;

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
    if (beforeOpen != null) await beforeOpen(chat);

    final navigatorContext = tester.element(find.byType(Navigator).first);
    Navigator.of(navigatorContext).push(
      MaterialPageRoute(
        builder: (_) => ChatScreen(
          connection: connection,
          session: _session(),
          draftStoreOverride: draftStore?.call(prefs),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    return chat;
  }

  Finder transcript() => find.descendant(
    of: find.byType(ChatScrollInteractionGuard),
    matching: find.byType(ListView),
  );

  /// fh1215: the transcript runs under the floating header; what the reader
  /// can see starts where the transcript keeps clear above its first row.
  /// L14 (the owner, 05-dic): that is the header's row at rest, and the row and
  /// its notice lane only while the lane says something; it was always
  /// [FloatingChatHeader.insetFor] (the lane kept even when empty).
  double readableTop(WidgetTester tester) =>
      tester.getRect(transcript()).top +
      (tester.widget<ListView>(transcript()).padding! as EdgeInsets).top;

  ScrollController controllerOf(WidgetTester tester) =>
      tester.widget<ListView>(transcript()).controller!;

  /// First historical answer painted inside the visible viewport: the text
  /// the reader is looking at.
  Finder visibleMarker(WidgetTester tester) {
    final viewport = tester.getRect(transcript());
    for (var turn = 0; turn < 60; turn++) {
      final f = find.textContaining('Respuesta histórica $turn.');
      if (f.evaluate().isEmpty) continue;
      final dy = tester.getTopLeft(f.first).dy;
      if (dy >= viewport.top && dy < viewport.bottom - 60) {
        return find.textContaining('Respuesta histórica $turn.');
      }
    }
    throw StateError('no visible historical marker');
  }

  Future<void> scrollUp(WidgetTester tester, double distance) async {
    final gesture = await tester.startGesture(tester.getCenter(transcript()));
    await gesture.moveBy(const Offset(0, 20));
    await tester.pump();
    await gesture.moveBy(Offset(0, distance));
    await tester.pump();
    await gesture.up();
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 33));
    }
  }

  Future<void> tearDownChat(WidgetTester tester, _StreamingGateway g) async {
    await g.close();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 20));
  }

  // The side column of ticks (ChatScrubber) is gone from the chat.
  Finder scrubber() => find.byKey(const ValueKey('chat-scrubber'));

  /// The messages counted while the reader is away from the end.
  int newCount(WidgetTester tester) =>
      (tester.state(find.byType(ChatScreen)) as dynamic).debugNewWhileAway.value
          as int;

  /// The way to the end: a tap on the ↓.
  Future<void> tapScrollToEnd(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey('console-scroll-to-end')));
  }

  List<Map<String, dynamic>> remoteTurn(String id) => [
    {
      'id': '$id-a',
      'role': 'assistant',
      'content': List.filled(
        30,
        'Respuesta llegada desde otra superficie.',
      ).join(' '),
    },
    {
      'id': '$id-u',
      'role': 'user',
      'content': 'Pregunta desde otra superficie',
    },
  ];

  group('#1215 viewport stability', () {
    testWidgets('idle transcript hydration keeps the reader anchored', (
      tester,
    ) async {
      final gateway = _StreamingGateway();
      final chat = await pumpChat(tester, gateway, history: _history());
      await tester.pump(const Duration(seconds: 1));
      await scrollUp(tester, 300);
      final controller = controllerOf(tester);
      expect(controller.position.pixels, greaterThan(150));
      final marker = visibleMarker(tester);
      final before = tester.getTopLeft(marker).dy;

      // Another surface finished a turn: the durable read prepends two rows
      // while the reader sits in the middle of the history.
      chat.internalMessagesForTesting = [
        ...remoteTurn('remote-1'),
        ...chat.internalMessagesForTesting,
      ];
      chat.debugEmitMessagesHydrated();
      await settle(tester);

      expect(
        controller.position.pixels,
        greaterThan(150),
        reason: 'a service hydration must not pull a reader to the bottom',
      );
      expect(marker, findsOneWidget);
      expect(
        tester.getTopLeft(marker).dy,
        closeTo(before, 1.5),
        reason: 'the text being read must not move when rows arrive below it',
      );
      expect(controller.position.pixels, greaterThan(150));
      expect(tester.takeException(), isNull);
      await tearDownChat(tester, gateway);
    });

    testWidgets('idle hydration at the bottom still follows new rows', (
      tester,
    ) async {
      final gateway = _StreamingGateway();
      final chat = await pumpChat(tester, gateway, history: _history());
      await tester.pump(const Duration(seconds: 1));
      final controller = controllerOf(tester);
      expect(controller.position.pixels, 0);
      chat.internalMessagesForTesting = [
        ...remoteTurn('remote-2'),
        ...chat.internalMessagesForTesting,
      ];
      chat.debugEmitMessagesHydrated();
      await settle(tester);
      expect(controller.position.pixels, closeTo(0, 0.5));
      expect(
        find.textContaining('Respuesta llegada desde otra superficie'),
        findsOneWidget,
      );
      await tearDownChat(tester, gateway);
    });
  });

  // scroll-follow (Desktop parity: use-stick-to-bottom in
  // apps/desktop/src/components/assistant-ui/thread/list.tsx follows while
  // locked to the bottom, escapes on user scroll-up, re-locks at the bottom).
  // The chat follows only a reader who is pegado al final: one who went up is
  // never carried back by anything but his own «ir al final» or his own send.
  group('scroll-follow: only a reader at the bottom is followed', () {
    Future<void> finishTurn(
      WidgetTester tester,
      _StreamingGateway gateway,
      ActiveChat chat,
    ) async {
      gateway.emit('message.complete', {'text': chat.assistantContent});
      for (var frame = 0; frame < 60 && chat.isStreaming; frame++) {
        await tester.pump(const Duration(milliseconds: 33));
      }
      await settle(tester);
    }

    Future<void> bounceSettle(WidgetTester tester) async {
      for (var frame = 0; frame < 90; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    Future<ActiveChat> startLongTurn(
      WidgetTester tester,
      _StreamingGateway gateway,
    ) async {
      final chat = await pumpChat(tester, gateway, history: _history());
      await tester.pump(const Duration(seconds: 1));
      await chat.send(
        fullText: 'Cuéntame algo largo',
        model: 'hermes-agent',
        history: chat.buildHistory(),
      );
      gateway.emit('message.start');
      gateway.emit('message.delta', {'text': 'Primera línea de la respuesta.'});
      await settle(tester);
      return chat;
    }

    testWidgets('idle: activity that arrives later does not carry a reader '
        'who went up within one screen', (tester) async {
      final gateway = _StreamingGateway();
      final chat = await startLongTurn(tester, gateway);
      await finishTurn(tester, gateway, chat);
      await scrollUp(tester, 300);
      final controller = controllerOf(tester);
      final before = controller.position.pixels;
      expect(before, greaterThan(150));
      for (var i = 0; i < 3; i++) {
        gateway.emit('subagent.start', {
          'subagent_id': 'bg-$i',
          'status': 'running',
          'goal': 'Tarea en segundo plano $i',
          'event_id': 'e-$i',
          'event_revision': 1,
        });
        await tester.pump(const Duration(seconds: 2));
        gateway.emit('subagent.progress', {
          'subagent_id': 'bg-$i',
          'status': 'running',
          'text': 'Avanzando $i',
          'event_id': 'e-$i-p',
          'event_revision': 2,
        });
        await tester.pump(const Duration(seconds: 2));
      }
      await settle(tester);
      // A row may land under the reader (that moves the offset away from the
      // tail, never towards it): what must not happen is being carried down.
      expect(controller.position.pixels, greaterThan(before - 1.5));
      expect(
        controller.position.pixels,
        greaterThan(150),
        reason: 'the reader is still far from the end',
      );
      await tearDownChat(tester, gateway);
    });

    testWidgets('a reader who went up is not moved by the end of the turn '
        'and the jump button shows', (tester) async {
      final gateway = _StreamingGateway();
      final chat = await startLongTurn(tester, gateway);
      await scrollUp(tester, 300);
      final controller = controllerOf(tester);
      final marker = visibleMarker(tester);
      final markerTop = tester.getTopLeft(marker).dy;
      for (var i = 0; i < 4; i++) {
        gateway.emit('message.delta', {
          'text': '\n\n${List.filled(20, 'Más texto del turno.').join(' ')}',
        });
        await tester.pump(const Duration(seconds: 3));
        expect(tester.getTopLeft(marker).dy, closeTo(markerTop, 1.5));
      }
      await finishTurn(tester, gateway, chat);
      await tester.pump(const Duration(seconds: 6));
      expect(tester.getTopLeft(marker).dy, closeTo(markerTop, 1.5));
      expect(controller.position.pixels, greaterThan(150));
      // The way back down is on offer: the ↓ takes the reader back to the
      // end.
      await tapScrollToEnd(tester);
      for (
        var frame = 0;
        frame < 60 && controller.position.pixels > 0;
        frame++
      ) {
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(controller.position.pixels, closeTo(0, 0.5));
      await tearDownChat(tester, gateway);
    });

    testWidgets('during the turn: the reader who comes back to the bottom by '
        'himself is followed again', (tester) async {
      final gateway = _StreamingGateway();
      final chat = await startLongTurn(tester, gateway);
      await scrollUp(tester, 300);
      final controller = controllerOf(tester);
      expect(controller.position.pixels, greaterThan(150));
      await tester.drag(transcript(), const Offset(0, -900));
      await bounceSettle(tester);
      expect(controller.position.pixels, closeTo(0, 1.5));
      for (var i = 0; i < 3; i++) {
        gateway.emit('message.delta', {
          'text': '\n\n${List.filled(30, 'Texto nuevo del turno.').join(' ')}',
        });
        await settle(tester);
        expect(
          controller.position.pixels,
          closeTo(0, 1.5),
          reason: 'back at the bottom the turn is followed again',
        );
      }
      expect(newCount(tester), 0, reason: 'at the end nothing is new');
      await finishTurn(tester, gateway, chat);
      expect(controller.position.pixels, closeTo(0, 1.5));
      await tearDownChat(tester, gateway);
    });

    testWidgets('idle: a reader who comes back to the bottom by himself is '
        'followed, and the jump button follows him', (tester) async {
      final gateway = _StreamingGateway();
      final chat = await startLongTurn(tester, gateway);
      await finishTurn(tester, gateway, chat);
      await scrollUp(tester, 300);
      await tester.drag(transcript(), const Offset(0, -900));
      await bounceSettle(tester);
      final controller = controllerOf(tester);
      expect(controller.position.pixels, closeTo(0, 1.5));
      expect(newCount(tester), 0, reason: 'at the end nothing is new');
      await chat.send(
        fullText: 'Otro turno',
        model: 'hermes-agent',
        history: chat.buildHistory(),
      );
      gateway.emit('message.start');
      gateway.emit('message.delta', {
        'text': List.filled(60, 'Respuesta nueva que crece.').join(' '),
      });
      await settle(tester);
      expect(controller.position.pixels, closeTo(0, 1.5));
      await finishTurn(tester, gateway, chat);
      await tearDownChat(tester, gateway);
    });
    testWidgets('the jump button brings a reader down and resumes the '
        'follow', (tester) async {
      final gateway = _StreamingGateway();
      final chat = await startLongTurn(tester, gateway);
      await scrollUp(tester, 300);
      final controller = controllerOf(tester);
      expect(controller.position.pixels, greaterThan(150));
      await tapScrollToEnd(tester);
      for (var frame = 0; frame < 30; frame++) {
        await tester.pump(const Duration(milliseconds: 33));
      }
      expect(controller.position.pixels, closeTo(0, 0.5));
      gateway.emit('message.delta', {
        'text': '\n\n${List.filled(30, 'Texto tras el botón.').join(' ')}',
      });
      await settle(tester);
      expect(controller.position.pixels, closeTo(0, 0.5));
      await finishTurn(tester, gateway, chat);
      await tearDownChat(tester, gateway);
    });
  });

  group('#1215 edge overscroll', () {
    Future<TestGesture> pullPastBottom(WidgetTester tester) async {
      final gesture = await tester.startGesture(tester.getCenter(transcript()));
      for (var step = 0; step < 8; step++) {
        await gesture.moveBy(const Offset(0, -20));
        await tester.pump();
      }
      return gesture;
    }

    Future<List<double>> releaseAndTrace(
      WidgetTester tester,
      TestGesture gesture,
      ScrollController controller,
    ) async {
      await gesture.up();
      final trace = <double>[controller.position.pixels];
      for (var frame = 0; frame < 60; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        trace.add(controller.position.pixels);
      }
      return trace;
    }

    void expectSpringSettle(List<double> trace) {
      for (var i = 1; i < trace.length; i++) {
        expect(
          trace[i],
          greaterThanOrEqualTo(trace[i - 1] - 0.01),
          reason: 'the bounce returns towards the edge without reversing',
        );
      }
      expect(trace.last, closeTo(0, 0.5));
      expect(
        trace.where((pixels) => pixels < -0.5).length,
        greaterThan(2),
        reason: 'the overscroll settles over several frames, not in one snap',
      );
    }

    testWidgets('a row arriving mid-bounce does not snap the edge', (
      tester,
    ) async {
      final gateway = _StreamingGateway();
      final chat = await pumpChat(tester, gateway, history: _history());
      await tester.pump(const Duration(seconds: 1));
      final controller = controllerOf(tester);
      final gesture = await pullPastBottom(tester);
      final pulled = controller.position.pixels;
      expect(pulled, lessThan(-30), reason: 'precondition: overscrolled');

      chat.internalMessagesForTesting = [
        ...remoteTurn('bounce'),
        ...chat.internalMessagesForTesting,
      ];
      chat.debugEmitMessagesHydrated();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));

      expect(
        controller.position.pixels,
        closeTo(pulled, 1),
        reason: 'the finger still holds the overscroll after a relayout',
      );
      expectSpringSettle(await releaseAndTrace(tester, gesture, controller));
      expect(tester.takeException(), isNull);
      await tearDownChat(tester, gateway);
    });

    testWidgets('streaming growth mid-bounce keeps the overscroll', (
      tester,
    ) async {
      final gateway = _StreamingGateway();
      final chat = await pumpChat(tester, gateway, history: _history());
      await tester.pump(const Duration(seconds: 1));
      final controller = controllerOf(tester);
      await chat.send(
        fullText: 'Respuesta larga',
        model: 'hermes-agent',
        history: chat.buildHistory(),
      );
      gateway.emit('message.start');
      gateway.emit('message.delta', {'text': 'Inicio de la respuesta.'});
      for (var frame = 0; frame < 20; frame++) {
        await tester.pump(const Duration(milliseconds: 33));
      }
      final gesture = await pullPastBottom(tester);
      final pulled = controller.position.pixels;
      expect(pulled, lessThan(-30), reason: 'precondition: overscrolled');

      gateway.emit('message.delta', {
        'text': '\n\n${List.filled(20, 'Texto que crece.').join(' ')}',
      });
      for (var frame = 0; frame < 3; frame++) {
        await tester.pump(const Duration(milliseconds: 33));
        expect(
          controller.position.pixels,
          closeTo(pulled, 1),
          reason: 'frame $frame: growth must not throw the held edge away',
        );
      }
      expectSpringSettle(await releaseAndTrace(tester, gesture, controller));
      gateway.emit('message.complete', {'text': chat.assistantContent});
      for (var frame = 0; frame < 60 && chat.isStreaming; frame++) {
        await tester.pump(const Duration(milliseconds: 33));
      }
      expect(tester.takeException(), isNull);
      await tearDownChat(tester, gateway);
    });
  });

  // ct1215: the live turn tells itself in the transcript (status, thought,
  // tool in hand, plan), so its row grows before the reply has any text.
  group('ct1215 the live turn grows without moving the reader', () {
    // Mock 137 A, and since vivo-1458 always (no setting): the thought is
    // one 48 dp line; the turn still grows by its tools and plan.

    Map<String, dynamic> plan() => {
      'revision': 1,
      'todos': [
        for (final (index, status) in const [
          'completed',
          'completed',
          'in_progress',
          'pending',
          'pending',
        ].indexed)
          {
            'id': '${index + 1}',
            'content': 'Tarea ${index + 1} del plan',
            'status': status,
          },
      ],
    };

    /// The steps of a working turn, each one making its row taller.
    List<void Function()> work(_StreamingGateway gateway) => [
      () => gateway.emit('reasoning.delta', {
        'text': List.filled(40, 'Pienso en cómo probarlo.').join(' '),
      }),
      () => gateway.emit('tool.start', const {
        'tool_id': 'call-1',
        'name': 'terminal',
        'args': {'command': 'df -h'},
      }),
      () => gateway.emit('tool.start', const {
        'tool_id': 'call-todo',
        'name': 'todo',
      }),
      () => gateway.emit('todo.updated', plan()),
      () => gateway.emit('tool.complete', const {
        'tool_id': 'call-1',
        'name': 'terminal',
      }),
    ];

    Finder liveLines() =>
        find.byKey(const ValueKey('chat-inline-activity'), skipOffstage: false);

    Future<ActiveChat> startTurn(
      WidgetTester tester,
      _StreamingGateway gateway, {
      int turns = 30,
    }) async {
      final chat = await pumpChat(
        tester,
        gateway,
        history: _history(turns: turns),
      );
      await tester.pump(const Duration(seconds: 1));
      await chat.send(
        fullText: 'Prueba también la lista de tareas',
        model: 'hermes-agent',
        history: chat.buildHistory(),
      );
      gateway.emit('message.start');
      await settle(tester);
      return chat;
    }

    testWidgets('a reader scrolled up stays put from the first line to the '
        'folded turn', (tester) async {
      final gateway = _StreamingGateway();
      final chat = await startTurn(tester, gateway);
      work(gateway).first();
      await settle(tester);
      await openInlineDetails(tester);
      await scrollUp(tester, 180);
      final controller = controllerOf(tester);
      expect(controller.position.pixels, greaterThan(150));
      final marker = visibleMarker(tester);
      final before = tester.getTopLeft(marker).dy;

      await openInlineDetails(tester);
      final steps = work(gateway).skip(1).toList();
      for (var index = 0; index < steps.length; index++) {
        steps[index]();
        await settle(tester);
        expect(
          tester.getTopLeft(marker).dy,
          closeTo(before, 1.5),
          reason: 'step $index moved the text being read',
        );
      }
      // Q9-CHAT5 v2: the turn grows by step cards (48 dp each) and its
      // plan; before, by the whole thought (137 A).
      // Keep the >80 dp stimulus independent of the capsule's painted height.
      expect(
        tester.getSize(find.byKey(const ValueKey('turn-step-cards'))).height,
        greaterThan(80),
        reason: 'precondition: the live turn really grew under the reader',
      );

      // First token: the live host takes the place of the row.
      gateway.emit('message.delta', {'text': 'Las tres partes funcionan.'});
      await settle(tester);
      expect(
        tester.getTopLeft(marker).dy,
        closeTo(before, 1.5),
        reason: 'the first token moved the text being read',
      );
      gateway.emit('message.delta', {
        'text': '\n\n${List.filled(30, 'Texto que crece.').join(' ')}',
      });
      await settle(tester);
      expect(tester.getTopLeft(marker).dy, closeTo(before, 1.5));

      // The turn ends and its lines fold.
      gateway.emit('message.complete', {'text': chat.assistantContent});
      for (var frame = 0; frame < 60 && chat.isStreaming; frame++) {
        await tester.pump(const Duration(milliseconds: 33));
      }
      await settle(tester);
      expect(
        tester.getTopLeft(marker).dy,
        closeTo(before, 1.5),
        reason: 'folding the turn moved the text being read',
      );
      expect(controller.position.pixels, greaterThan(150));
      expect(tester.takeException(), isNull);
      await tearDownChat(tester, gateway);
    });

    testWidgets('a reader scrolled up is not moved by a turn that ends '
        'without text', (tester) async {
      final gateway = _StreamingGateway();
      final chat = await startTurn(tester, gateway);
      work(gateway).first();
      await settle(tester);
      await openInlineDetails(tester);
      await scrollUp(tester, 300);
      final marker = visibleMarker(tester);
      final before = tester.getTopLeft(marker).dy;
      await openInlineDetails(tester);
      for (final step in work(gateway).skip(1)) {
        step();
        await settle(tester);
      }
      expect(tester.getTopLeft(marker).dy, closeTo(before, 1.5));
      final pixels = controllerOf(tester).position.pixels;
      gateway.emit('error', {'message': 'Boom'});
      for (var frame = 0; frame < 60 && chat.isStreaming; frame++) {
        await tester.pump(const Duration(milliseconds: 33));
      }
      await settle(tester);
      expect(
        controllerOf(tester).position.pixels,
        lessThan(pixels - 50),
        reason: 'precondition: the live row folded under the reader',
      );
      expect(chat.isStreaming, isFalse);
      expect(
        tester.getTopLeft(marker).dy,
        closeTo(before, 1.5),
        reason: 'the failed turn folding moved the text being read',
      );
      expect(tester.takeException(), isNull);
      await tearDownChat(tester, gateway);
    });

    /// Scrolls up in short pulls until an older answer is in the view; that
    /// line is the text being read.
    Future<Finder> scrollToHistory(WidgetTester tester) async {
      for (var pull = 0; pull < 30; pull++) {
        await scrollUp(tester, 260);
        try {
          final marker = visibleMarker(tester);
          if (tester.getTopLeft(marker).dy > readableTop(tester) + 40) {
            return marker;
          }
        } on StateError {
          // Not there yet.
        }
      }
      return visibleMarker(tester);
    }

    /// The durable rows Hermes 0.23.4 names for a turn this device sent
    /// (`message.complete.persisted_turn`, QA 14044 fixture shape).
    Map<String, dynamic> persistedTurn(int user, int reply) => {
      'row_ids': [user, reply],
      'complete': true,
      'user_row_id': user,
      'user_row_ids': [user],
      'final_assistant_row_id': reply,
    };

    // Known issue (b) of 1.5.0, a turn sent from this device: with reactions
    // on, the reply's bar appears when the turn ends (its sealed copy gets
    // the row id from `persisted_turn`), under the reply. A reader scrolled
    // up to older rows saw them go up by the bar's height.
    testWidgets(
      'known issue (b): with reactions on, the bar that appears under the ended reply does not move a reader scrolled up',
      (tester) async {
        final store = MessageReactionPrefs.forTesting(null);
        await store.setEnabled(true);
        MessageReactionPrefs.debugUse(store);
        addTearDown(() => MessageReactionPrefs.debugUse(null));
        final gateway = _ReactingStreamingGateway();
        final chat = await startTurn(tester, gateway);
        gateway.emit('message.delta', {
          'text': List.filled(12, 'Respuesta que crece.').join(' '),
        });
        await settle(tester);
        final marker = await scrollToHistory(tester);
        final controller = controllerOf(tester);
        expect(controller.position.pixels, greaterThan(150));
        final before = tester.getTopLeft(marker).dy;
        final bars = find.byType(MessageReactionBar, skipOffstage: false);
        final barsBefore = bars.evaluate().length;

        gateway.emit('message.complete', {
          'text': chat.assistantContent,
          'status': 'complete',
          'persisted_turn': persistedTurn(901, 902),
        });
        for (var frame = 0; frame < 60 && chat.isStreaming; frame++) {
          await tester.pump(const Duration(milliseconds: 33));
        }
        await settle(tester);
        final log =
            'bars=$barsBefore->${bars.evaluate().length} '
            'moved=${(tester.getTopLeft(marker).dy - before).round()} '
            'px=${controller.position.pixels.round()}';
        expect(chat.isStreaming, isFalse, reason: log);
        expect(
          bars.evaluate().length,
          greaterThan(barsBefore),
          reason: 'precondition: the ended reply shows its bar: $log',
        );
        expect(
          tester.getTopLeft(marker).dy,
          closeTo(before, 1.5),
          reason: 'the reaction bar moved the text being read: $log',
        );
        expect(tester.takeException(), isNull);
        await tearDownChat(tester, gateway);
      },
    );

    // Known issue (b), the reader on the reply itself: the turn end holds
    // the reply's body (QA 14042) in the same frame the bar reports its
    // height. The bar's growth must not be applied on top of the hold, then
    // or in a later frame.
    testWidgets(
      'known issue (b): with reactions on, a reader on the ended reply keeps its line while the bar appears and after',
      (tester) async {
        tester.view.physicalSize = const Size(960, 2142);
        tester.view.devicePixelRatio = 2.25;
        addTearDown(tester.view.reset);
        final store = MessageReactionPrefs.forTesting(null);
        await store.setEnabled(true);
        MessageReactionPrefs.debugUse(store);
        addTearDown(() => MessageReactionPrefs.debugUse(null));
        final gateway = _ReactingStreamingGateway();
        final chat = await startTurn(tester, gateway);
        gateway.emit('message.delta', {
          'text': [
            for (var i = 0; i < 10; i++)
              'BODY-$i ${List.filled(16, 'texto de la respuesta').join(' ')}.',
          ].join('\n\n'),
        });
        await settle(tester);
        // The reader goes up into the reply: one of its paragraphs on the
        // view's centre line, its body starting above it.
        final controller = controllerOf(tester);
        final view = tester.getRect(transcript());
        final centre = view.top + view.height / 2;
        final line = find.textContaining('BODY-3', findRichText: true);
        for (var pull = 0; pull < 8; pull++) {
          if (line.evaluate().isNotEmpty &&
              tester.getTopLeft(line.first).dy > readableTop(tester)) {
            break;
          }
          await scrollUp(tester, 300);
        }
        expect(line, findsWidgets);
        await scrollUp(tester, centre - tester.getTopLeft(line.first).dy - 20);
        await settle(tester);
        final top = find.textContaining('BODY-0', findRichText: true);
        expect(
          top.evaluate().isEmpty || tester.getTopLeft(top.first).dy < centre,
          isTrue,
          reason: 'precondition: the reply body starts above the centre',
        );
        expect(controller.position.pixels, greaterThan(150));
        final before = tester.getTopLeft(line.first).dy;
        final bars = find.byType(MessageReactionBar, skipOffstage: false);
        final barsBefore = bars.evaluate().length;

        gateway.emit('message.complete', {
          'text': chat.assistantContent,
          'status': 'complete',
          'persisted_turn': persistedTurn(901, 902),
        });
        final trace = <int>[];
        for (var frame = 0; frame < 40; frame++) {
          await tester.pump(const Duration(milliseconds: 33));
          final dy = (tester.getTopLeft(line.first).dy - before).round();
          if (trace.isEmpty || trace.last != dy) trace.add(dy);
        }
        // Something else that changes the extents afterwards (a pill, the
        // next layout): a growth left pending would be applied here.
        gateway.emit('session.info', const {});
        await settle(tester);
        final moved = tester.getTopLeft(line.first).dy - before;
        final log =
            'bars=$barsBefore->${bars.evaluate().length} trace=$trace '
            'moved=${moved.round()} px=${controller.position.pixels.round()}';
        expect(chat.isStreaming, isFalse, reason: log);
        expect(
          bars.evaluate().length,
          greaterThan(barsBefore),
          reason: 'precondition: the ended reply shows its bar: $log',
        );
        for (final dy in trace) {
          expect(dy.abs(), lessThan(6), reason: log);
        }
        expect(moved.abs(), lessThan(6), reason: log);
        expect(tester.takeException(), isNull);
        await tearDownChat(tester, gateway);
      },
    );

    // Known issue (c) of 1.5.0: the reply switches between text and tool
    // steps more than once in one turn (text, tool, text, tool, text; the
    // producer seals each text before its tool with `message.interim`). The
    // reader is scrolled up when the turn ends.
    for (final (readsReply, readTag) in [
      (false, ''),
      (true, 'SEG-UNO-1'),
      (true, 'SEG-DOS-1'),
    ]) {
      testWidgets(
        readsReply
            ? 'known issue (c): text and tools alternating twice, the turn end does not move $readTag of the reply being read'
            : 'known issue (c): text and tools alternating twice, the turn end does not move older rows being read',
        (tester) async {
          tester.view.physicalSize = const Size(960, 2142);
          tester.view.devicePixelRatio = 2.25;
          addTearDown(tester.view.reset);
          final gateway = _StreamingGateway();
          final chat = await startTurn(tester, gateway);
          String segment(String tag) => [
            for (var i = 0; i < 3; i++)
              '$tag-$i ${List.filled(14, 'tramo de respuesta').join(' ')}.',
          ].join('\n\n');
          final one = segment('SEG-UNO');
          final two = segment('SEG-DOS');
          final three = segment('SEG-TRES');
          Future<void> tool(String id, String command) async {
            gateway.emit('tool.start', {
              'tool_id': id,
              'name': 'terminal',
              'args': {'command': command},
            });
            await settle(tester);
            gateway.emit('tool.complete', {'tool_id': id, 'name': 'terminal'});
            await settle(tester);
          }

          gateway.emit('message.delta', {'text': one});
          await settle(tester);
          gateway.emit('message.interim', {'text': one});
          await tool('call-a', 'ls');
          gateway.emit('message.delta', {'text': two});
          await settle(tester);
          gateway.emit('message.interim', {'text': two});
          await tool('call-b', 'df -h');
          gateway.emit('message.delta', {'text': three});
          await settle(tester);

          final controller = controllerOf(tester);
          Finder marker;
          if (readsReply) {
            // The reader goes up to the reply's first text, a little under
            // the top of the view.
            final first = find.textContaining(readTag, findRichText: true);
            for (var pull = 0; pull < 6; pull++) {
              if (first.evaluate().isNotEmpty &&
                  tester.getTopLeft(first.first).dy > readableTop(tester)) {
                break;
              }
              await scrollUp(tester, 250);
            }
            expect(first, findsWidgets);
            final target = readableTop(tester) + 120;
            await scrollUp(
              tester,
              target - tester.getTopLeft(first.first).dy - 20,
            );
            marker = find.textContaining(readTag, findRichText: true);
          } else {
            marker = await scrollToHistory(tester);
          }
          await settle(tester);
          expect(marker, findsWidgets);
          expect(controller.position.pixels, greaterThan(150));
          final before = tester.getTopLeft(marker.first).dy;
          final viewport = tester.getRect(transcript());
          expect(before, greaterThan(readableTop(tester)));
          expect(before, lessThan(viewport.bottom - 60));

          gateway.emit('message.complete', {
            'text': three,
            'status': 'complete',
            'persisted_turn': persistedTurn(901, 906),
          });
          final trace = <String>[];
          for (var frame = 0; frame < 60; frame++) {
            await tester.pump(const Duration(milliseconds: 33));
            final dy = tester.getTopLeft(marker.first).dy - before;
            if (trace.isEmpty || trace.last != dy.round().toString()) {
              trace.add(dy.round().toString());
            }
          }
          await settle(tester);
          final moved = tester.getTopLeft(marker.first).dy - before;
          final log =
              'moved=${moved.round()} trace=$trace '
              'px=${controller.position.pixels.round()} '
              'streaming=${chat.isStreaming}';
          expect(chat.isStreaming, isFalse, reason: log);
          expect(
            find.textContaining(
              'SEG-TRES-0',
              findRichText: true,
              skipOffstage: false,
            ),
            findsWidgets,
            reason: 'precondition: the last text is in the reply: $log',
          );
          expect(moved.abs(), lessThan(6), reason: log);
          for (final step in trace) {
            expect(
              double.parse(step).abs(),
              lessThan(6),
              reason: 'the text read moved during the end: $log',
            );
          }
          expect(tester.takeException(), isNull);
          await tearDownChat(tester, gateway);
        },
      );
    }

    // QA 14039: a legacy viewer reads a long live reply scrolled up; the
    // first turn seals and the server drains the queued prompt (complete ->
    // session.info -> message.start, no echo). The text being read must not
    // leave the screen.
    for (final readerUp in [true, false]) {
      testWidgets(
        readerUp
            ? 'QA 14039: a queued prompt draining behind a sealed turn keeps '
                  'the text the reader is on'
            : 'QA 14039 control: at the bottom the drained turn is followed',
        (tester) async {
          tester.view.physicalSize = const Size(960, 2142);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);
          final gateway = _ViewerGateway();
          final chat = await pumpChat(
            tester,
            gateway,
            beforeOpen: (chat) async {
              chat.messagesLoaded = false;
              await chat.loadMessages();
            },
          );
          for (var i = 0; i < 40; i++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
          final controller = controllerOf(tester);
          expect(chat.isStreaming, isTrue);
          Finder? marker;
          var before = 0.0;
          if (readerUp) {
            await scrollUp(tester, 700);
            for (var i = 0; i < 20; i++) {
              await tester.pump(const Duration(milliseconds: 100));
            }
            final all = find.textContaining('PXQ-LIVE-', findRichText: true);
            final viewport = tester.getRect(transcript());
            for (var i = 0; i < all.evaluate().length; i++) {
              final dy = tester.getTopLeft(all.at(i)).dy;
              if (dy > readableTop(tester) + 150 &&
                  dy < viewport.bottom - 400) {
                marker = all.at(i);
                break;
              }
            }
            expect(marker, isNotNull, reason: 'a reply paragraph is on screen');
            expect(controller.position.pixels, greaterThan(400));
            before = tester.getTopLeft(marker!).dy;
          }
          final trace = <String>[];
          Future<void> step(String name, void Function() act) async {
            act();
            for (var i = 0; i < 14; i++) {
              await tester.pump(const Duration(milliseconds: 50));
            }
            final dy = marker == null
                ? 0.0
                : tester.getTopLeft(marker).dy - before;
            trace.add(
              '$name delta=${dy.round()} pixels=${controller.position.pixels.round()} '
              'max=${controller.position.maxScrollExtent.round()}',
            );
            if (readerUp) {
              expect(
                dy.abs(),
                lessThan(64),
                reason: 'the read text moved at "$name": $trace',
              );
              expect(controller.position.pixels, greaterThan(400));
            }
          }

          gateway.phase = 1;
          await step(
            'complete',
            () => gateway.emit('message.complete', {
              'text': _ViewerGateway.reply(),
            }),
          );
          await step(
            'session.info',
            () => gateway.emit('session.info', const {}),
          );
          await step(
            'message.start',
            () => gateway.emit('message.start', const {'turn_id': 't2'}),
          );
          await step(
            'delta',
            () => gateway.emit('message.delta', const {
              'text': 'Segunda respuesta en curso.',
            }),
          );
          await step('settled', () {});
          // ignore: avoid_print
          print('QA14039 readerUp=$readerUp ${trace.join(' | ')}');
          if (!readerUp) {
            expect(controller.position.pixels, lessThan(100));
          }
          await tearDownChat(tester, gateway);
          // A resumed session stays a lifecycle observer (and keeps its
          // probe timers) until released: later lifecycle tests must not
          // wake it.
          chat.dispose();
          await tester.pump(const Duration(milliseconds: 20));
        },
      );
    }

    // QA 14041 (Pixel trace): the same text is measured before the first turn
    // ends, after the successor starts, after the successor ends (retained
    // host) and after the final hydration replaced the rows with their
    // durable copies. No jump to the end, no virtual max. Durable assistant
    // rows carry the stored time the sealed local ones lack: without a
    // reserved footer each grew +19 and the text read moved -38.
    Future<({List<double> deltas, List<int> reserves, String log})> qa14041(
      WidgetTester tester, {
      required bool durableTime,
    }) async {
      tester.view.physicalSize = const Size(960, 2142);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final gateway = _ViewerGateway();
      final chat = await pumpChat(
        tester,
        gateway,
        beforeOpen: (chat) async {
          chat.messagesLoaded = false;
          await chat.loadMessages();
        },
      );
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final controller = controllerOf(tester);
      // The Pixel run received tokens on this screen after attaching: the
      // live host is materialized and is retained when the turn ends.
      gateway.emit('message.delta', const {'text': ' Continúa.'});
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await scrollUp(tester, 700);
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final all = find.textContaining('PXQ-LIVE-', findRichText: true);
      final viewport = tester.getRect(transcript());
      Finder? marker;
      for (var i = 0; i < all.evaluate().length; i++) {
        final dy = tester.getTopLeft(all.at(i)).dy;
        if (dy > readableTop(tester) + 150 && dy < viewport.bottom - 400) {
          marker = all.at(i);
          break;
        }
      }
      expect(marker, isNotNull);
      final reserve = find.byType(ChatMessageTimestampReserve);
      final reserves = <int>[reserve.evaluate().length];
      final before = tester.getTopLeft(marker!).dy;
      final out = <String>[];
      final deltas = <double>[];
      Future<void> step(String name, void Function() act) async {
        act();
        for (var i = 0; i < 30; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        final dy = tester.getTopLeft(marker!).dy - before;
        deltas.add(dy);
        reserves.add(reserve.evaluate().length);
        out.add(
          '$name delta=${dy.round()} px=${controller.position.pixels.round()} '
          'max=${controller.position.maxScrollExtent.round()} '
          'reserved=${reserves.last}',
        );
      }

      gateway.phase = 1;
      await step(
        'done1',
        () =>
            gateway.emit('message.complete', {'text': _ViewerGateway.reply()}),
      );
      await step(
        'started2',
        () => gateway.emit('message.start', const {'turn_id': 't2'}),
      );
      await step(
        'delta2',
        () =>
            gateway.emit('message.delta', const {'text': 'Segunda respuesta.'}),
      );
      await step(
        'done2',
        () => gateway.emit('message.complete', const {
          'text': 'Segunda respuesta.',
        }),
      );
      await step('hydrated-copies', () {
        chat.internalMessagesForTesting = [
          // New instances of every row. With [durableTime] an assistant row
          // now carries the stored timestamp that a sealed local row lacks
          // (and loses the local pipeline marker, like the server's copy).
          for (final m in chat.internalMessagesForTesting)
            if (durableTime &&
                m['role'] == 'assistant' &&
                m['timestamp'] == null)
              {
                for (final e in m.entries)
                  if (e.key != '_pipeline') e.key: e.value,
                'timestamp': 1795563200.0,
              }
            else
              {...m},
        ];
        chat.debugEmitMessagesHydrated();
      });
      final log = out.join(' | ');
      // ignore: avoid_print
      print('QA14041 durableTime=$durableTime reserves=$reserves $log');
      await tearDownChat(tester, gateway);
      chat.dispose();
      await tester.pump(const Duration(milliseconds: 20));
      return (deltas: deltas, reserves: reserves, log: log);
    }

    void expectReadTextHeld(List<double> deltas, String log) {
      // done1 keeps the known residual of 6a54101 (QA 14039: +58, the live
      // row entering under the reader); it must not change, or the footer
      // growth only moved from the hydration to the turn's end. Every later
      // step, the hydration included, holds the text where done1 left it.
      expect((deltas.first - 58).abs(), lessThan(6), reason: log);
      for (var i = 1; i < deltas.length; i++) {
        expect(
          (deltas[i] - deltas.first).abs(),
          lessThan(6),
          reason: 'step $i moved the text read: $log',
        );
      }
    }

    testWidgets(
      'QA 14041: hydrating the sealed rows does not move the text read',
      (tester) async {
        final run = await qa14041(tester, durableTime: true);
        expectReadTextHeld(run.deltas, run.log);
        // The local replies reserve the footer from their first text, while
        // they stream, until the stored copy brings the time: none is left.
        expect(run.reserves.first, greaterThan(0), reason: run.log);
        expect(run.reserves[4], greaterThan(0), reason: run.log);
        expect(run.reserves.last, 0, reason: run.log);
      },
    );

    testWidgets(
      'QA 14041 control: new row instances without a stored time move nothing',
      (tester) async {
        final run = await qa14041(tester, durableTime: false);
        expectReadTextHeld(run.deltas, run.log);
      },
    );

    // QA 14042 (Pixel, fotogramas 330/331 y traza QA 14044): al asentarse el
    // turno, la tarjeta «Escribiendo» (69 dp) se pliega fuera de la cabecera
    // de la respuesta, encima del texto que se lee. El bloqueo compensaba solo
    // el crecimiento reportado (+3 dp: cabeza fija) y el texto subía 45 dp
    // (−101 px a dpr 2,25) con la fila de encima quieta. En el Pixel la
    // pantalla se monta ANTES de que el resume informe del turno vivo (abrir
    // el chat desde la lista mientras corre): no hay `_beginSurfaceTurn` y la
    // fila se remonta bajo la copia sellada en ese mismo fotograma, así que la
    // caja leída antes ya no está. [preloaded] repite el arnés anterior (chat
    // ya en streaming al montar), [drain] cierra el turno y arranca el de la
    // cola en el mismo fotograma (como los emite el servidor al drenar) y
    // [readAbove] deja el centro de la vista encima del cuerpo: ahí se
    // conserva la cabeza, como antes.
    //
    // [pixel]: the Pixel 9 Pro's geometry (960x2142 at dpr 2.25, a 952 dp
    // view): the reply is far taller than the view and the short request
    // above it is the bubble whose centre is nearest the view's (QA 14045:
    // the hold must follow the row under the centre line, not that one).
    //
    // [successorEnd] (QA 14047 done2, needs [drain]): the reader stays on the
    // first reply while the queued turn streams its reply under it and ends.
    // The successor's whole height was reported as growth at its end
    // (QA 14046 trace: reported:410 = its h) and the text read went down
    // +407 dp (+916 px on the Pixel).
    Future<
      ({
        double? movedLeavingTop,
        double? scrolledLeavingTop,
        double? userBackAtTop,
        double? userBefore,
        int barsBefore,
        int barsAtEnd,
        int barsAfter,
        double moved,
        double? userMoved,
        double? movedAtSuccessorEnd,
        double? movedAfterSuccessorSettled,
        String log,
      })
    >
    qa14042CardFold(
      WidgetTester tester, {
      bool preloaded = false,
      bool drain = false,
      bool readAbove = false,
      bool pixel = true,
      bool successorEnd = false,
      bool fresh = false,
      bool topEdge = false,
      bool reactions = false,
      bool alternate = false,
    }) async {
      tester.view.physicalSize = const Size(960, 2142);
      tester.view.devicePixelRatio = pixel ? 2.25 : 1.0;
      addTearDown(tester.view.reset);
      if (reactions) {
        // The setting is off by default; the person turned it on.
        final store = MessageReactionPrefs.forTesting(null);
        await store.setEnabled(true);
        MessageReactionPrefs.debugUse(store);
        addTearDown(() => MessageReactionPrefs.debugUse(null));
      }
      final gateway = (reactions ? _ReactingViewerGateway() : _ViewerGateway())
        ..queuedAtOpen = drain
        ..fresh = fresh;
      final chat = await pumpChat(
        tester,
        gateway,
        beforeOpen: (chat) async {
          chat.messagesLoaded = false;
          if (preloaded) await chat.loadMessages();
        },
      );
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(chat.isStreaming, isTrue);
      gateway.emit('message.delta', const {'text': ' Continúa.'});
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      if (alternate) {
        Future<void> pumpABit() async {
          for (var i = 0; i < 6; i++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
        }

        Future<void> tool(String id) async {
          gateway.emit('tool.start', {
            'tool_id': id,
            'name': 'terminal',
            'args': const {'command': 'ls'},
          });
          await pumpABit();
          gateway.emit('tool.complete', {'tool_id': id, 'name': 'terminal'});
          await pumpABit();
        }

        gateway.emit('message.interim', {
          'text': '${_ViewerGateway.reply()} Continúa.',
        });
        await tool('alt-1');
        gateway.emit('message.delta', const {
          'text': 'ALT-DOS segundo tramo de texto tras la herramienta.',
        });
        await pumpABit();
        gateway.emit('message.interim', const {
          'text': 'ALT-DOS segundo tramo de texto tras la herramienta.',
        });
        await tool('alt-2');
        gateway.emit('message.delta', const {
          'text': 'ALT-TRES tercer tramo de texto tras la segunda herramienta.',
        });
        await pumpABit();
      }
      final card = find.byKey(const ValueKey('assistant-activity-trace'));
      final view = tester.getRect(transcript());
      // The card a little under the header (the body above the view's
      // centre), or at 60 % of the view with [readAbove] (the body below).
      final cardTarget = readAbove
          ? view.top + view.height * 0.6
          : readableTop(tester) + 40;
      final cardNow = card.evaluate().isEmpty
          ? null
          : tester.getTopLeft(card.first).dy;
      // While following, the card may be above the cache: one long pull
      // first, then the measured one.
      for (var pull = 0; cardNow == null && pull < 6; pull++) {
        if (card.evaluate().isNotEmpty) break;
        await scrollUp(tester, view.height * 0.7);
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }
      expect(card, findsWidgets);
      if (topEdge) {
        // The reader went up to the very top of the chat: nothing is left
        // above to scroll to.
        final position = controllerOf(tester).position;
        for (
          var pull = 0;
          pull < 8 && position.pixels < position.maxScrollExtent - 0.5;
          pull++
        ) {
          await scrollUp(tester, view.height);
          for (var i = 0; i < 10; i++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
        }
      } else {
        final cardFrom = tester.getTopLeft(card.first).dy;
        // scrollUp drags 20 more before the move.
        await scrollUp(tester, cardTarget - cardFrom - 20);
      }
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final atTopEdge =
          controllerOf(tester).position.pixels >=
          controllerOf(tester).position.maxScrollExtent - 0.5;
      // The bars under rows with a transcript id (the prompt's, row 1): the
      // reply's own appears when its turn ends with its durable id.
      final reactionBars = find.byType(MessageReactionBar, skipOffstage: false);
      final barsBefore = reactionBars.evaluate().length;
      final cardHeight = card.evaluate().isEmpty
          ? null
          : tester.getSize(card.first).height;
      final cardTop = card.evaluate().isEmpty
          ? null
          : tester.getTopLeft(card.first).dy;
      final viewport = tester.getRect(transcript());
      final user = find.text('PXQ-FIRST LEGACY', findRichText: true);
      double? userY() =>
          user.evaluate().isEmpty ? null : tester.getTopLeft(user.first).dy;
      // The text read: the first reply line inside the view, under the card.
      final all = find.textContaining('PXQ-LIVE-', findRichText: true);
      Finder? marker;
      for (var i = 0; i < all.evaluate().length; i++) {
        final dy = tester.getTopLeft(all.at(i)).dy;
        if (dy > (cardTop ?? readableTop(tester)) &&
            dy > readableTop(tester) &&
            dy < viewport.bottom - 200) {
          marker = all.at(i);
          break;
        }
      }
      String plain(Widget w) => w is RichText
          ? w.text.toPlainText()
          : w is Text
          ? (w.data ?? w.textSpan?.toPlainText() ?? '')
          : '';
      // The paragraph's own tag (PXQ-LIVE-NN), unique in the reply.
      final markerText = marker == null
          ? null
          : RegExp(
              r'PXQ-LIVE-\d\d ',
            ).firstMatch(plain(tester.widget(marker)))?[0];
      final before = marker == null ? null : tester.getTopLeft(marker).dy;
      final userBefore = userY();
      gateway.phase = 1;
      // The shape Hermes 0.23.4 sends (QA 14044 fixture): status, usage and
      // the rows it stored for the turn (the prompt is row 1, the reply 3).
      gateway.emit('message.complete', {
        'text': _ViewerGateway.reply(),
        'status': 'complete',
        'usage': const {'input': 100, 'output': 20, 'total': 120, 'calls': 1},
        'persisted_turn': const {
          'row_ids': [1, 3],
          'complete': true,
          'user_row_id': 1,
          'user_row_ids': [1],
          'final_assistant_row_id': 3,
        },
      });
      if (drain) {
        gateway.emit('message.start', const {'turn_id': 't2'});
      }
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      // The same line, found again by its text (the row may be rebuilt).
      double? after;
      if (markerText != null) {
        final again = find.textContaining(markerText, findRichText: true);
        if (again.evaluate().isNotEmpty) {
          after = tester.getTopLeft(again.first).dy;
        }
      }
      final userAfter = userY();
      final moved = before == null || after == null
          ? double.nan
          : after - before;
      final userMoved = userBefore == null || userAfter == null
          ? null
          : userAfter - userBefore;
      final folded = card.evaluate().isEmpty;
      final barsAtEnd = reactionBars.evaluate().length;
      // [topEdge]: the room kept above the top goes once the reader leaves
      // it, without moving the text, and the top is the chat's top again.
      var topEdgeLog = '';
      double? movedLeavingTop;
      double? scrolledLeavingTop;
      double? userBackAtTop;
      if (topEdge && markerText != null && after != null) {
        final position = controllerOf(tester).position;
        final maxHeld = position.maxScrollExtent;
        final line = find.textContaining(markerText, findRichText: true);
        final lineBefore = tester.getTopLeft(line.first).dy;
        final pixelsBefore = position.pixels;
        final drag = await tester.startGesture(tester.getCenter(transcript()));
        for (var step = 0; step < 10; step++) {
          await drag.moveBy(const Offset(0, -20));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pump(const Duration(milliseconds: 400));
        await drag.up();
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        // On screen the text follows the scroll exactly: what the reader's
        // drag moved, and nothing more when the room above goes.
        scrolledLeavingTop = pixelsBefore - position.pixels;
        movedLeavingTop = tester.getTopLeft(line.first).dy - lineBefore;
        final maxAfterLeaving = position.maxScrollExtent;
        for (
          var pull = 0;
          pull < 6 && position.pixels < position.maxScrollExtent - 0.5;
          pull++
        ) {
          await scrollUp(tester, view.height);
          for (var i = 0; i < 10; i++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
        }
        userBackAtTop = userY();
        topEdgeLog =
            ' maxHeld=${maxHeld.round()} maxLeft=${maxAfterLeaving.round()} '
            'movedLeaving=${movedLeavingTop.round()} '
            'scrolledLeaving=${scrolledLeavingTop.round()} '
            'userBackAtTop=${userBackAtTop?.round()}';
      }
      double? movedAtSuccessorEnd;
      double? movedAfterSuccessorSettled;
      var successorLog = '';
      String? marker2Text;
      double? line2Y() {
        final text = marker2Text;
        if (text == null) return null;
        final again = find.textContaining(text, findRichText: true);
        return again.evaluate().isEmpty
            ? null
            : tester.getTopLeft(again.first).dy;
      }

      if (successorEnd) {
        expect(drain, isTrue);
        // As on the Pixel (QA 14046 trace at the successor's start: px 480,
        // its row 300 dp under the view): the reader reads the end of the
        // first reply, so the successor's row is laid out in the cache under
        // the view while it streams. A slow drag, no fling.
        final position = controllerOf(tester).position;
        final drag = await tester.startGesture(tester.getCenter(transcript()));
        var remaining = position.pixels - 480;
        while (remaining.abs() > 1) {
          final step = remaining.clamp(-60.0, 60.0);
          await drag.moveBy(Offset(0, -step));
          await tester.pump(const Duration(milliseconds: 16));
          remaining -= step;
        }
        await tester.pump(const Duration(milliseconds: 400));
        await drag.up();
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        // The line read now: the first line of the first reply in the view.
        final lines = find.textContaining('PXQ-LIVE-', findRichText: true);
        final view2 = tester.getRect(transcript());
        for (var i = 0; i < lines.evaluate().length; i++) {
          final dy = tester.getTopLeft(lines.at(i)).dy;
          if (dy > readableTop(tester) && dy < view2.bottom - 200) {
            marker2Text = RegExp(
              r'PXQ-LIVE-\d\d ',
            ).firstMatch(plain(tester.widget(lines.at(i))))?[0];
            break;
          }
        }
        // The queued turn streams its reply under the one being read.
        final text = _ViewerGateway.successorReply();
        const parts = 10;
        for (var p = 0; p < parts; p++) {
          final from = text.length * p ~/ parts;
          final to = text.length * (p + 1) ~/ parts;
          gateway.emit('message.delta', {'text': text.substring(from, to)});
          for (var i = 0; i < 3; i++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
        }
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        // The successor's row is built (in the cache under the view): without
        // it its end would lay nothing out and the case would hold nothing.
        final next = find.textContaining(
          'PXQ-NEXT-00',
          findRichText: true,
          skipOffstage: false,
        );
        final nextShown = next.evaluate().isNotEmpty;
        expect(nextShown, isTrue, reason: 'successor row not built');
        final before2 = line2Y();
        final userBefore2 = userY();
        gateway.phase = 2;
        gateway.emit('message.complete', {
          'text': text,
          'status': 'complete',
          'usage': const {'input': 120, 'output': 30, 'total': 150, 'calls': 1},
          'persisted_turn': const {
            'row_ids': [4, 5],
            'complete': true,
            'user_row_id': 4,
            'user_row_ids': [4],
            'final_assistant_row_id': 5,
          },
        });
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        final atEnd = line2Y();
        for (var i = 0; i < 40; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        final settled = line2Y();
        final userSettled = userY();
        movedAtSuccessorEnd = before2 == null || atEnd == null
            ? null
            : atEnd - before2;
        movedAfterSuccessorSettled = before2 == null || settled == null
            ? null
            : settled - before2;
        successorLog =
            ' next=$nextShown line2=$marker2Text ${before2?.round()}'
            '->${atEnd?.round()}->${settled?.round()} '
            'user2=${userBefore2?.round()}->${userSettled?.round()} '
            'streaming2=${chat.isStreaming}';
      }
      final log =
          'card=${cardHeight?.round()} cardTop=${cardTop?.round()} '
          'viewport=${viewport.height.round()} marker=${before?.round()} '
          'moved=${moved.isNaN ? 'lost' : moved.round()} '
          'user=${userBefore?.round()}->${userAfter?.round()} '
          'cardAfter=${card.evaluate().length} streaming=${chat.isStreaming} '
          'topEdge=$atTopEdge bars=$barsBefore->$barsAtEnd->'
          '${reactionBars.evaluate().length}'
          '$topEdgeLog$successorLog';
      // ignore: avoid_print
      print(
        'QA14042 pixel=$pixel preloaded=$preloaded drain=$drain '
        'readAbove=$readAbove successorEnd=$successorEnd fresh=$fresh '
        'reactions=$reactions $log',
      );
      final barsAfter = reactionBars.evaluate().length;
      await tearDownChat(tester, gateway);
      chat.dispose();
      await tester.pump(const Duration(milliseconds: 20));
      // The card stood above the text and folded: without it the case would
      // hold nothing.
      expect(cardHeight, isNotNull, reason: log);
      expect(folded, isTrue, reason: log);
      expect(marker, isNotNull, reason: log);
      expect(cardTop!, lessThan(before!), reason: log);
      expect(moved.isNaN, isFalse, reason: log);
      if (topEdge) expect(atTopEdge, isTrue, reason: log);
      return (
        movedLeavingTop: movedLeavingTop,
        scrolledLeavingTop: scrolledLeavingTop,
        userBackAtTop: userBackAtTop,
        userBefore: userBefore,
        barsBefore: barsBefore,
        barsAtEnd: barsAtEnd,
        barsAfter: barsAfter,
        moved: moved,
        userMoved: userMoved,
        movedAtSuccessorEnd: movedAtSuccessorEnd,
        movedAfterSuccessorSettled: movedAfterSuccessorSettled,
        log: log,
      );
    }

    testWidgets(
      'QA 14042: opened before the resume reports the turn, the card folding at its end does not move the text read',
      (tester) async {
        final run = await qa14042CardFold(tester);
        expect(run.moved.abs(), lessThan(6), reason: run.log);
      },
    );

    testWidgets(
      'QA 14042: the queued turn starting in the frame of the end holds the text read',
      (tester) async {
        final run = await qa14042CardFold(tester, drain: true);
        expect(run.moved.abs(), lessThan(6), reason: run.log);
      },
    );

    testWidgets(
      'QA 14047: the queued turn ending under the reply being read does not move the text read',
      (tester) async {
        final run = await qa14042CardFold(
          tester,
          drain: true,
          successorEnd: true,
        );
        expect(run.moved.abs(), lessThan(6), reason: run.log);
        expect(run.movedAtSuccessorEnd, isNotNull, reason: run.log);
        expect(run.movedAtSuccessorEnd!.abs(), lessThan(6), reason: run.log);
        expect(run.movedAfterSuccessorSettled, isNotNull, reason: run.log);
        expect(
          run.movedAfterSuccessorSettled!.abs(),
          lessThan(6),
          reason: run.log,
        );
      },
    );

    testWidgets(
      'QA 14042: a chat already streaming when opened holds the text read at the turn end',
      (tester) async {
        final run = await qa14042CardFold(
          tester,
          preloaded: true,
          pixel: false,
        );
        expect(run.moved.abs(), lessThan(6), reason: run.log);
      },
    );

    testWidgets(
      'QA 14042: a reply shorter than the view (dpr 1) holds the text read at the turn end',
      (tester) async {
        final run = await qa14042CardFold(tester, pixel: false);
        expect(run.moved.abs(), lessThan(6), reason: run.log);
      },
    );

    testWidgets(
      'QA 14042 control: a reader looking above the reply body keeps the row above in place',
      (tester) async {
        final run = await qa14042CardFold(tester, readAbove: true);
        expect(run.userMoved, isNotNull, reason: run.log);
        expect(run.userMoved!.abs(), lessThan(6), reason: run.log);
      },
    );

    // Known issue (c) on a chat opened while the turn ran (legacy viewer):
    // the reply alternates text and tools twice before it ends.
    testWidgets(
      'known issue (c): a chat opened mid-turn, text and tools alternating twice, the turn end does not move the text read',
      (tester) async {
        final run = await qa14042CardFold(tester, alternate: true);
        expect(run.moved.abs(), lessThan(6), reason: run.log);
      },
    );

    // Known issue (a) of 1.5.0: a new chat read from its very top. The card
    // folds above the text read and the lock has no room above to scroll
    // the body back (the list is at its top edge): the text went up by the
    // card's fold (-101 px on the Pixel, drain-scroll-3 «guion original»).
    testWidgets(
      'known issue (a): a new chat read from its very top keeps the text read when the card folds',
      (tester) async {
        final run = await qa14042CardFold(tester, fresh: true, topEdge: true);
        expect(run.moved.abs(), lessThan(6), reason: run.log);
        // Leaving the top moves the text by what the drag scrolled, not by
        // the room that goes, and back at the top the prompt is where it was
        // before the turn ended: no band is left above it.
        expect(run.movedLeavingTop, isNotNull, reason: run.log);
        expect(run.scrolledLeavingTop!, greaterThan(100), reason: run.log);
        expect(
          (run.movedLeavingTop! + run.scrolledLeavingTop!).abs(),
          lessThan(1.5),
          reason: run.log,
        );
        expect(run.userBackAtTop, isNotNull, reason: run.log);
        expect(
          (run.userBackAtTop! - run.userBefore!).abs(),
          lessThan(1.5),
          reason: run.log,
        );
      },
    );

    // Known issue (b) of 1.5.0: with reactions on (off by default), the bar
    // under a reply appears when its turn ends: the sealed copy brings the
    // row id (`persisted_turn`). The bar is outside the live host's
    // reporter, so the lock did not count it and the text read above moved
    // up by its height. Here: the queued turn ends under the first reply,
    // which the reader is on (QA 14047 done2 with reactions).
    testWidgets(
      'known issue (b): with reactions on, the bar of the queued reply ending under the reader does not move the text read',
      (tester) async {
        final run = await qa14042CardFold(
          tester,
          reactions: true,
          drain: true,
          successorEnd: true,
        );
        expect(
          run.barsAfter,
          greaterThan(run.barsBefore),
          reason: 'precondition: a reply bar appeared: ${run.log}',
        );
        expect(run.moved.abs(), lessThan(6), reason: run.log);
        expect(run.movedAtSuccessorEnd, isNotNull, reason: run.log);
        expect(run.movedAtSuccessorEnd!.abs(), lessThan(6), reason: run.log);
        expect(run.movedAfterSuccessorSettled, isNotNull, reason: run.log);
        expect(
          run.movedAfterSuccessorSettled!.abs(),
          lessThan(6),
          reason: run.log,
        );
      },
    );

    testWidgets('at the bottom the growing turn stays in view and followed', (
      tester,
    ) async {
      final gateway = _StreamingGateway();
      final chat = await startTurn(tester, gateway);
      final controller = controllerOf(tester);
      expect(controller.position.pixels, closeTo(0, 0.5));
      await openInlineDetails(tester);
      for (final step in work(gateway)) {
        step();
        await settle(tester);
        expect(controller.position.pixels, closeTo(0, 0.5));
      }
      // The tools are an open timeline while the turn lives; it grows by its rows.
      final rows = find.byWidgetPredicate(
        (w) => w is Semantics && '${w.key}'.contains('turn-step-card-'),
      );
      final fold = inlineLabel;
      final inner = find.byWidgetPredicate(
        (w) => '${w.key}'.contains('turn-inner-thought-'),
      );
      if (inner.evaluate().isEmpty && fold.evaluate().isNotEmpty) {
        await tester.tap(fold);
        await settle(tester);
      }
      expect(rows, findsWidgets);
      expect(controller.position.pixels, closeTo(0, 0.5));
      final viewport = tester.getRect(transcript());
      final lines = tester.getRect(
        find.byKey(const ValueKey('turn-step-cards')),
      );
      // Q9-CHAT5 v2: the turn grew by its step rows and its plan; what is
      // newest stays in view.
      // This functional threshold stays >80 dp as the capsule gets slimmer.
      expect(lines.height, greaterThan(80));
      expect(lines.bottom, lessThanOrEqualTo(viewport.bottom));
      // …above the composer and what floats on it, never under them.
      final bars = tester.getRect(
        find.byKey(const ValueKey('chat-bottom-bars')),
      );
      expect(lines.bottom, lessThanOrEqualTo(bars.top));
      // A thought followed by a tool is over: ITS row is on screen, and it
      // opens the thought (not any step's row).
      final thoughtCard = find.byWidgetPredicate(
        (w) =>
            w is Semantics &&
            ('${w.key}'.contains('turn-thought-card-') ||
                '${w.key}'.contains('turn-inner-thought-')) &&
            (w.properties.label ?? '').startsWith('Pens'),
      );
      expect(thoughtCard, findsOneWidget, reason: 'the thought\'s card');
      final thought = tester.getSemantics(thoughtCard);
      expect(thought.label, startsWith('Pens'));
      expect(thought.flagsCollection.isButton, isTrue);
      expect(
        controllerOf(tester).position.pixels,
        closeTo(0, 1.5),
        reason: 'the reader never left the bottom',
      );
      // The reply that grows under it is followed too, and each of its
      // lines lands above the composer.
      for (var line = 1; line <= 12; line++) {
        gateway.emit('message.delta', {
          'text': 'Línea $line de la respuesta, que sigue creciendo.\n\n',
        });
        await settle(tester);
        expect(controller.position.pixels, closeTo(0, 0.5));
        final newest = tester.getRect(
          find.textContaining('Línea $line de la respuesta').last,
        );
        expect(
          newest.bottom,
          lessThanOrEqualTo(bars.top),
          reason: 'line $line of the reply is above the composer',
        );
      }
      gateway.emit('message.complete', {'text': chat.assistantContent});
      for (var frame = 0; frame < 60 && chat.isStreaming; frame++) {
        await tester.pump(const Duration(milliseconds: 33));
      }
      await settle(tester);
      expect(controller.position.pixels, closeTo(0, 0.5));
      expect(tester.takeException(), isNull);
      await tearDownChat(tester, gateway);
    });

    testWidgets('a short chat: the turn that outgrows the screen is followed, '
        'and its newest line is never under the composer', (tester) async {
      final gateway = _StreamingGateway();
      final chat = await startTurn(tester, gateway, turns: 1);
      final controller = controllerOf(tester);
      final bars = tester.getRect(
        find.byKey(const ValueKey('chat-bottom-bars')),
      );
      await openInlineDetails(tester);
      for (final step in work(gateway)) {
        step();
        await settle(tester);
        expect(controller.position.pixels, closeTo(0, 0.5));
        expect(tester.getRect(liveLines()).bottom, lessThanOrEqualTo(bars.top));
      }
      for (var line = 1; line <= 14; line++) {
        gateway.emit('message.delta', {
          'text': 'Línea $line de la respuesta, que sigue creciendo.\n\n',
        });
        await settle(tester);
        expect(
          controller.position.pixels,
          closeTo(0, 0.5),
          reason: 'line $line: the reader is kept at the bottom',
        );
        final newest = tester.getRect(
          find.textContaining('Línea $line de la respuesta').last,
        );
        expect(
          newest.bottom,
          lessThanOrEqualTo(bars.top),
          reason: 'line $line of the reply is above the composer',
        );
      }
      expect(
        controller.position.maxScrollExtent,
        greaterThan(0),
        reason: 'the turn outgrew the screen',
      );
      gateway.emit('message.complete', {'text': chat.assistantContent});
      for (var frame = 0; frame < 60 && chat.isStreaming; frame++) {
        await tester.pump(const Duration(milliseconds: 33));
      }
      await settle(tester);
      expect(controller.position.pixels, closeTo(0, 0.5));
      expect(tester.takeException(), isNull);
      await tearDownChat(tester, gateway);
    });

    testWidgets('the jump button brings a reader back to the growing turn', (
      tester,
    ) async {
      final gateway = _StreamingGateway();
      final chat = await startTurn(tester, gateway);
      await scrollUp(tester, 300);
      await openInlineDetails(tester);
      for (final step in work(gateway)) {
        step();
        await settle(tester);
      }
      expect(controllerOf(tester).position.pixels, greaterThan(150));
      await tapScrollToEnd(tester);
      for (var frame = 0; frame < 30; frame++) {
        await tester.pump(const Duration(milliseconds: 33));
      }
      final controller = controllerOf(tester);
      expect(controller.position.pixels, closeTo(0, 0.5));
      expect(newCount(tester), 0);
      // Back at the bottom the turn is followed again as it grows.
      gateway.emit('reasoning.delta', {
        'text': '\n\n${List.filled(40, 'Sigo pensando.').join(' ')}',
      });
      await settle(tester);
      expect(controller.position.pixels, closeTo(0, 0.5));
      gateway.emit('message.complete', {'text': 'Hecho.'});
      for (var frame = 0; frame < 60 && chat.isStreaming; frame++) {
        await tester.pump(const Duration(milliseconds: 33));
      }
      expect(tester.takeException(), isNull);
      await tearDownChat(tester, gateway);
    });

    // REVIEW-T3-B C2: F5 makes heights change over ~200 ms instead of one
    // frame. The reader is held in every one of those frames.
    Future<void> endLiveTurn(
      WidgetTester tester,
      _StreamingGateway gateway,
      ActiveChat chat,
    ) async {
      gateway.emit('message.complete', {'text': chat.assistantContent});
      for (var frame = 0; frame < 60 && chat.isStreaming; frame++) {
        await tester.pump(const Duration(milliseconds: 33));
      }
    }

    testWidgets('F5: an image of the live turn changes size, a reader '
        'scrolled up stays put frame by frame', (tester) async {
      final gateway = _StreamingGateway();
      final chat = await startTurn(tester, gateway);
      await scrollUp(tester, 300);
      final marker = visibleMarker(tester);
      final before = tester.getTopLeft(marker).dy;
      gateway.emit('message.delta', {
        'text':
            'Aquí la tienes:\n\n~/.hermes/cache/images/f5-lector.png\n\n'
            'Y el texto sigue debajo.',
      });
      // Its 16:9 hole, then (no Dashboard here) the error card: another
      // height, eased over HermesMotion.base. The download is real I/O.
      final card = find.byType(GeneratedImageCard, skipOffstage: false);
      final controller = controllerOf(tester);
      var sawImage = false;
      var framesAfter = 0;
      // gint56 moved 5.5 dp in frame 17: each frame's reader, scroll and
      // card, so a failure says which change was not held (measured, not
      // guessed).
      final trace = <String>[];
      for (var frame = 0; frame < 300 && framesAfter < 20; frame++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2)),
        );
        await tester.pump(const Duration(milliseconds: 16));
        final shown = card.evaluate().isNotEmpty;
        final cardState = shown
            ? '${tester.widget<GeneratedImageCard>(card).status.name}/'
                  '${tester.getSize(card).height.toStringAsFixed(1)}'
            : '-';
        final position = controller.position;
        trace.add(
          'f$frame dy=${tester.getTopLeft(marker).dy.toStringAsFixed(2)} '
          'px=${position.pixels.toStringAsFixed(2)} '
          'max=${position.maxScrollExtent.toStringAsFixed(2)} '
          'card=$cardState',
        );
        final recent = trace.skip(math.max(0, trace.length - 24));
        expect(
          tester.getTopLeft(marker).dy,
          closeTo(before, 1.5),
          reason:
              'frame $frame moved the text being read\n${recent.join('\n')}',
        );
        if (!shown) continue;
        sawImage = true;
        if (tester.widget<GeneratedImageCard>(card).status !=
            GeneratedImageStatus.downloading) {
          framesAfter++;
        }
      }
      expect(sawImage, isTrue, reason: 'precondition: the image came');
      expect(framesAfter, 20, reason: 'precondition: it changed size');
      await endLiveTurn(tester, gateway, chat);
      expect(tester.takeException(), isNull);
      await tearDownChat(tester, gateway);
    });

    for (final readerUp in const [false, true]) {
      final reader = readerUp
          ? 'scrolled up stays put'
          : 'at the bottom stays there';
      testWidgets('F5: an approval rises over the composer and the reader '
          '$reader, frame by frame', (tester) async {
        final gateway = _StreamingGateway();
        final chat = await startTurn(tester, gateway);
        gateway.emit('message.delta', {
          'text': List.filled(30, 'Texto del turno en marcha.').join(' '),
        });
        await settle(tester);
        final controller = controllerOf(tester);
        // The lower pill reserves more room than the retired header capsule.
        // Read a historical row beyond this long live reply before testing
        // the approval's frame-by-frame anchor contract.
        if (readerUp) await scrollUp(tester, 600);
        final marker = readerUp ? visibleMarker(tester) : null;
        final before = marker == null ? 0.0 : tester.getTopLeft(marker).dy;
        gateway.emit('approval.request', const {
          'request_id': 'approval-reader',
          'command': 'rm -rf build',
          'pattern_key': 'rm',
        });
        for (var frame = 0; frame < 30; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          if (marker == null) {
            expect(
              controller.position.pixels,
              closeTo(0, 0.5),
              reason: 'frame $frame: the reader left the bottom',
            );
          } else {
            final bars = find.byKey(const ValueKey('chat-bottom-bars'));
            expect(
              tester.getTopLeft(marker).dy,
              closeTo(before, 1.5),
              reason:
                  'frame $frame moved the text being read '
                  '(px=${controller.position.pixels.toStringAsFixed(2)}, '
                  'bars top=${tester.getTopLeft(bars).dy.toStringAsFixed(2)})',
            );
          }
        }
        expect(chat.pendingApproval, isNotNull, reason: 'precondition');
        await endLiveTurn(tester, gateway, chat);
        expect(tester.takeException(), isNull);
        await tearDownChat(tester, gateway);
      });
    }

    testWidgets('its timers and its tokens rebuild no older row', (
      tester,
    ) async {
      final gateway = _StreamingGateway();
      final chat = await startTurn(tester, gateway);
      for (final step in work(gateway).take(4)) {
        step();
      }
      await settle(tester);
      // The sent message's entrance (a spring of its own) lands first: this
      // test is about what the timers and the tokens rebuild.
      await tester.pump(const Duration(seconds: 1));

      // Every element of every row except the live turn's.
      Set<Element> olderRows() {
        final list = tester.element(
          find.descendant(of: transcript(), matching: find.byType(SliverList)),
        );
        // Q9-CHAT5 v2: the live turn's lines (no status line under the name
        // any more: the pills above the composer say it).
        final live = find
            .byKey(const ValueKey('chat-inline-activity'))
            .evaluate()
            .single;
        final found = <Element>{};
        void collect(Element element) {
          found.add(element);
          element.visitChildren(collect);
        }

        list.visitChildren((row) {
          var holdsLive = false;
          live.visitAncestorElements((ancestor) {
            holdsLive = identical(ancestor, row);
            return !holdsLive;
          });
          if (!holdsLive) collect(row);
        });
        return found;
      }

      var older = olderRows();
      expect(older, isNotEmpty);
      var olderRebuilds = 0;
      var liveRebuilds = 0;
      debugOnRebuildDirtyWidget = (element, _) {
        if (older.contains(element)) {
          olderRebuilds++;
        } else {
          liveRebuilds++;
        }
      };
      addTearDown(() => debugOnRebuildDirtyWidget = null);

      // Three seconds of a running tool: the status line and the tool row
      // count them, and nothing else is rebuilt for it.
      for (var second = 0; second < 3; second++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(liveRebuilds, greaterThan(0), reason: 'the timers ticked');
      expect(olderRebuilds, 0, reason: 'a timer tick rebuilt older rows');

      // The first token swaps the row for the live host (one structural
      // rebuild); from there on each token touches the live host only.
      debugOnRebuildDirtyWidget = null;
      gateway.emit('message.delta', {'text': 'Las tres partes funcionan.'});
      await settle(tester);
      // The reply's bubble opens on a spring: let it land first.
      await tester.pump(const Duration(seconds: 1));
      older = olderRows();
      olderRebuilds = 0;
      debugOnRebuildDirtyWidget = (element, _) {
        if (older.contains(element)) olderRebuilds++;
      };
      for (var token = 0; token < 6; token++) {
        gateway.emit('message.delta', {'text': ' Más texto $token.'});
        await tester.pump(const Duration(milliseconds: 40));
      }
      await settle(tester);
      debugOnRebuildDirtyWidget = null;
      expect(olderRebuilds, 0, reason: 'a token rebuilt older rows');

      gateway.emit('message.complete', {'text': chat.assistantContent});
      for (var frame = 0; frame < 60 && chat.isStreaming; frame++) {
        await tester.pump(const Duration(milliseconds: 33));
      }
      expect(tester.takeException(), isNull);
      await tearDownChat(tester, gateway);
    });
  });

  // F0 of the fluidity plan: the streaming
  // path is measured before it changes. A reply streams while the reader
  // follows the bottom, with an open code fence, then the turn ends. The
  // counts are printed as the reference baseline (work, not milliseconds); the
  // assertions only pin that every point is wired. F1-F3 tighten them.
  testWidgets('F0: every point of the stream is measured (baseline)', (
    tester,
  ) async {
    final gateway = _StreamingGateway();
    final chat = await pumpChat(tester, gateway, history: _history(turns: 3));
    await tester.pump(const Duration(seconds: 1));
    ChatStreamTrace.debugReset();
    await chat.send(
      fullText: 'Mide el flujo',
      model: 'hermes-agent',
      history: chat.buildHistory(),
    );
    gateway.emit('message.start');
    for (var i = 0; i < 20; i++) {
      gateway.emit('message.delta', {
        'text': 'Palabra $i de una respuesta que fluye poco a poco. ',
      });
      await tester.pump(const Duration(milliseconds: 40));
    }
    gateway.emit('message.delta', {'text': '\n\n```dart\nvoid main() {\n'});
    await tester.pump(const Duration(milliseconds: 40));
    final highlightsBefore = ChatStreamTrace.debugCount(
      ChatStreamPoint.highlight,
    );
    for (var i = 0; i < 6; i++) {
      gateway.emit('message.delta', {'text': '  print($i);\n'});
      await tester.pump(const Duration(milliseconds: 40));
    }
    final highlightsWhileOpen =
        ChatStreamTrace.debugCount(ChatStreamPoint.highlight) -
        highlightsBefore;
    gateway.emit('message.delta', {'text': '}\n```\n\nFin.'});
    await tester.pump(const Duration(milliseconds: 40));
    gateway.emit('message.complete', {'text': chat.assistantContent});
    for (var frame = 0; frame < 60 && chat.isStreaming; frame++) {
      await tester.pump(const Duration(milliseconds: 33));
    }
    await settle(tester);

    int count(ChatStreamPoint point) => ChatStreamTrace.debugCount(point);
    int chars(ChatStreamPoint point) => ChatStreamTrace.debugChars(point);
    // ignore: avoid_print
    print(
      '[F0] flush=${count(ChatStreamPoint.flush)}/'
      '${chars(ChatStreamPoint.flush)}c '
      'reveal=${count(ChatStreamPoint.reveal)}/'
      '${chars(ChatStreamPoint.reveal)}c '
      'tailBuild=${count(ChatStreamPoint.tailBuild)} '
      'highlightWhileOpen=$highlightsWhileOpen '
      'turnEnd=${count(ChatStreamPoint.turnEnd)} '
      'turnEndJump=${ChatStreamTrace.debugLastTurnEndChars}c',
    );
    expect(count(ChatStreamPoint.flush), greaterThan(0));
    expect(chars(ChatStreamPoint.flush), greaterThan(0));
    expect(count(ChatStreamPoint.reveal), greaterThan(0));
    expect(count(ChatStreamPoint.tailBuild), greaterThan(0));
    expect(count(ChatStreamPoint.turnEnd), 1);
    expect(tester.takeException(), isNull);
    await tearDownChat(tester, gateway);
  });

  group('#1215 new messages while away', () {
    testWidgets('counts messages that arrive while the reader is away', (
      tester,
    ) async {
      final gateway = _StreamingGateway();
      final chat = await pumpChat(tester, gateway, history: _history());
      await tester.pump(const Duration(seconds: 1));
      await scrollUp(tester, 300);
      expect(controllerOf(tester).position.pixels, greaterThan(150));
      expect(newCount(tester), 0, reason: 'nothing arrived yet');
      expect(scrubber(), findsNothing);

      chat.internalMessagesForTesting = [
        ...remoteTurn('away-1'),
        ...chat.internalMessagesForTesting,
      ];
      chat.debugEmitMessagesHydrated();
      await settle(tester);
      // QA 9489: the owner's own question (from another surface) is not
      // news; only the reply counts.
      expect(newCount(tester), 1);

      chat.internalMessagesForTesting = [
        {'id': 'away-2-a', 'role': 'assistant', 'content': 'Otra respuesta.'},
        ...chat.internalMessagesForTesting,
      ];
      chat.debugEmitMessagesHydrated();
      await settle(tester);
      expect(newCount(tester), 2);

      await tapScrollToEnd(tester);
      for (var frame = 0; frame < 30; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(controllerOf(tester).position.pixels, closeTo(0, 0.5));
      expect(
        newCount(tester),
        0,
        reason: 'reaching the bottom reads everything',
      );

      // Back up: only what arrives from now on is new.
      await scrollUp(tester, 300);
      chat.internalMessagesForTesting = [
        {'id': 'away-3-a', 'role': 'assistant', 'content': 'Una más.'},
        ...chat.internalMessagesForTesting,
      ];
      chat.debugEmitMessagesHydrated();
      await settle(tester);
      expect(newCount(tester), 1);
      expect(tester.takeException(), isNull);
      await tearDownChat(tester, gateway);
    });

    testWidgets('a streamed reply counts once, not per token', (tester) async {
      final gateway = _StreamingGateway();
      final chat = await pumpChat(tester, gateway, history: _history());
      await tester.pump(const Duration(seconds: 1));
      await chat.send(
        fullText: 'Respuesta larga',
        model: 'hermes-agent',
        history: chat.buildHistory(),
      );
      gateway.emit('message.start');
      await settle(tester);
      await scrollUp(tester, 300);
      for (var delta = 0; delta < 5; delta++) {
        gateway.emit('message.delta', {'text': 'Fragmento $delta. '});
        await settle(tester);
      }
      expect(newCount(tester), 1);
      gateway.emit('message.complete', {'text': chat.assistantContent});
      for (var frame = 0; frame < 60 && chat.isStreaming; frame++) {
        await tester.pump(const Duration(milliseconds: 33));
      }
      await settle(tester);
      expect(newCount(tester), 1);
      expect(tester.takeException(), isNull);
      await tearDownChat(tester, gateway);
    });
  });

  group('#1215 new since you left', () {
    const lastReadKey =
        'chat_last_read_v1.conn-scroll-stress.sess-scroll-stress';
    Finder divider() => find.byKey(const ValueKey('chat-new-since-divider'));

    testWidgets('lands on the first unread message below a divider', (
      tester,
    ) async {
      final gateway = _StreamingGateway();
      await pumpChat(
        tester,
        gateway,
        history: _history(),
        initialPrefs: const {lastReadKey: 'message:h-a-24'},
      );
      // One landing, then stillness: no second correction frames later.
      final landed = tester.getTopLeft(divider()).dy;
      for (var frame = 0; frame < 20; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          tester.getTopLeft(divider()).dy,
          landed,
          reason: 'frame $frame: the landing moved after it settled',
        );
      }
      expect(divider(), findsOneWidget);
      expect(
        find.descendant(
          of: divider(),
          matching: find.text('Nuevo desde que saliste'),
        ),
        findsOneWidget,
      );
      final dividerTop = tester.getTopLeft(divider()).dy;
      expect(
        dividerTop,
        closeTo(readableTop(tester) + 48, 1),
        reason:
            'the divider lands at the top of the transcript, under '
            '~1 row (48 dp) of context',
      );
      // fh1215: below the floating header's pill, never under it.
      expect(
        dividerTop,
        greaterThan(
          tester
              .getRect(find.byKey(const ValueKey('chat-activity-pill')))
              .bottom,
        ),
      );
      // QA 9489: the first news is the reply (the owner's own question
      // sits above the divider), and landing shows no count: the pill is
      // only for what arrives while reading.
      final firstUnread = find.textContaining('Respuesta histórica 25.');
      expect(firstUnread, findsOneWidget);
      expect(tester.getTopLeft(firstUnread).dy, greaterThan(dividerTop));
      expect(controllerOf(tester).position.pixels, greaterThan(0));
      expect(
        newCount(tester),
        0,
        reason: 'no pill count for news from while away',
      );
      expect(tester.takeException(), isNull);
      await tearDownChat(tester, gateway);
    });

    /// Whether the transcript list is actually painted: no concealing
    /// Visibility/Opacity/Offstage between it and the chat screen.
    bool transcriptPainted() {
      final lists = transcript().evaluate();
      if (lists.isEmpty) return false;
      var painted = true;
      lists.first.visitAncestorElements((element) {
        final widget = element.widget;
        if (widget is ChatScreen) return false;
        if ((widget is Visibility && !widget.visible) ||
            (widget is Opacity && widget.opacity == 0) ||
            (widget is Offstage && widget.offstage)) {
          painted = false;
        }
        return true;
      });
      return painted;
    }

    /// Records, after every painted frame, the transcript offset and whether
    /// the reader could see it. Stops recording when the test ends.
    List<({double pixels, bool painted})> recordFrames(WidgetTester tester) {
      final frames = <({double pixels, bool painted})>[];
      var recording = true;
      addTearDown(() => recording = false);
      tester.binding.addPersistentFrameCallback((_) {
        if (!recording || transcript().evaluate().isEmpty) return;
        final controller = controllerOf(tester);
        if (!controller.hasClients) return;
        frames.add((
          pixels: controller.position.pixels,
          painted: transcriptPainted(),
        ));
      });
      return frames;
    }

    /// Pumps until [done] or a generous frame cap. Frame counts are not a
    /// schedule: the landing ends when its condition holds, not at frame N.
    Future<void> pumpUntil(WidgetTester tester, bool Function() done) async {
      for (var frame = 0; frame < 240 && !done(); frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    testWidgets(
      'lands on a first unread row that the lazy list has not built',
      (tester) async {
        final gateway = _StreamingGateway();
        await pumpChat(
          tester,
          gateway,
          history: _history(),
          initialPrefs: const {lastReadKey: 'message:h-a-4'},
        );
        // Wait for the landing itself, not for a fixed number of frames: the
        // walk length depends on row extents, not on a schedule.
        await pumpUntil(
          tester,
          () =>
              divider().evaluate().isNotEmpty &&
              transcriptPainted() &&
              (tester.getTopLeft(divider()).dy - (readableTop(tester) + 48))
                      .abs() <=
                  1,
        );
        expect(
          divider(),
          findsOneWidget,
          reason: 'the chat opens on the divider, far above the bottom',
        );
        expect(
          tester.getTopLeft(divider()).dy,
          closeTo(readableTop(tester) + 48, 1),
        );
        expect(find.textContaining('Respuesta histórica 5.'), findsOneWidget);
        expect(
          newCount(tester),
          0,
          reason: 'QA 9489: no pill count for news from while away',
        );
        // Stillness after landing.
        final landed = tester.getTopLeft(divider()).dy;
        await settle(tester);
        expect(tester.getTopLeft(divider()).dy, landed);
        expect(tester.takeException(), isNull);
        await tearDownChat(tester, gateway);
      },
    );

    testWidgets('landing on an unbuilt first unread row is one visible move', (
      tester,
    ) async {
      final gateway = _StreamingGateway();
      late final List<({double pixels, bool painted})> frames;
      frames = recordFrames(tester);
      await pumpChat(
        tester,
        gateway,
        history: _history(),
        initialPrefs: const {lastReadKey: 'message:h-a-4'},
      );
      await pumpUntil(
        tester,
        () =>
            divider().evaluate().isNotEmpty &&
            transcriptPainted() &&
            (tester.getTopLeft(divider()).dy - (readableTop(tester) + 48))
                    .abs() <=
                1,
      );
      await settle(tester);
      expect(divider(), findsOneWidget);
      expect(
        tester.getTopLeft(divider()).dy,
        closeTo(readableTop(tester) + 48, 1),
      );
      // Precondition: the lazy list really had to walk up through several
      // offsets to build the first unread row.
      final offsets = frames.map((f) => f.pixels).toSet();
      expect(offsets.length, greaterThan(3), reason: '$frames');
      // The reader sees the bottom (or nothing) and then the landing: no
      // intermediate screen of the walk is ever painted.
      final landed = frames.last.pixels;
      final seen = [
        for (final frame in frames)
          if (frame.painted) frame.pixels,
      ];
      final firstLanded = seen.indexOf(landed);
      expect(firstLanded, greaterThanOrEqualTo(0));
      expect(
        seen.sublist(0, firstLanded).every((p) => p == seen.first),
        isTrue,
        reason: 'painted offsets before landing: $seen',
      );
      expect(
        seen.sublist(firstLanded).every((p) => p == landed),
        isTrue,
        reason: 'painted offsets after landing: $seen',
      );
      // The transcript is hidden only briefly while it walks.
      expect(
        frames.where((f) => !f.painted).length,
        lessThanOrEqualTo(24),
        reason: 'concealed frames: $frames',
      );
      expect(tester.takeException(), isNull);
      await tearDownChat(tester, gateway);
    });

    testWidgets('a first unread row out of the walk budget shows the bottom', (
      tester,
    ) async {
      final gateway = _StreamingGateway();
      late final List<({double pixels, bool painted})> frames;
      frames = recordFrames(tester);
      await pumpChat(
        tester,
        gateway,
        history: _history(turns: 400),
        initialPrefs: const {lastReadKey: 'message:h-a-1'},
      );
      await pumpUntil(tester, () => frames.length > 60);
      await settle(tester);
      // The walk gave up: the reader is at the newest message, not left
      // halfway up the history or behind a blank transcript.
      expect(transcriptPainted(), isTrue);
      expect(controllerOf(tester).position.pixels, 0);
      expect(find.textContaining('Respuesta histórica 399.'), findsOneWidget);
      final seen = [
        for (final frame in frames)
          if (frame.painted) frame.pixels,
      ];
      expect(
        seen.every((p) => p == 0),
        isTrue,
        reason: 'painted offsets: $seen',
      );
      expect(
        frames.where((f) => !f.painted).length,
        lessThanOrEqualTo(24),
        reason: 'concealed frames: $frames',
      );
      expect(tester.takeException(), isNull);
      await tearDownChat(tester, gateway);
    });

    /// Divider top relative to the transcript top.
    double dividerFromTop(WidgetTester tester) =>
        tester.getTopLeft(divider()).dy - readableTop(tester);

    testWidgets('QA 9491: rows reflowing after the landing keep the divider '
        'at the top', (tester) async {
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final gateway = _StreamingGateway();
      await pumpChat(
        tester,
        gateway,
        history: _history(),
        initialPrefs: const {lastReadKey: 'message:h-a-24'},
      );
      await settle(tester);
      expect(dividerFromTop(tester), closeTo(48, 2));
      // Rows above AND below the divider change height after the first
      // frame (previews, markdown): bigger, then smaller than at landing.
      for (final scale in [1.6, 0.8]) {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        await settle(tester);
        expect(
          dividerFromTop(tester),
          closeTo(48, 2),
          reason: 'text scale $scale moved the divider',
        );
        expect(
          find.textContaining('Respuesta histórica 25.'),
          findsOneWidget,
          reason: 'the first new reply stays right below the divider',
        );
      }
      expect(tester.takeException(), isNull);
      await tearDownChat(tester, gateway);
    });

    testWidgets('QA 9491: a reply streaming at the bottom never overrides '
        'the landing', (tester) async {
      final gateway = _StreamingGateway();
      final chat = await pumpChat(
        tester,
        gateway,
        history: _history(),
        initialPrefs: const {lastReadKey: 'message:h-a-24'},
        // The reply is already being written when the chat opens.
        beforeOpen: (chat) async {
          await chat.send(
            fullText: 'Sigue escribiendo',
            model: 'hermes-agent',
            history: chat.buildHistory(),
          );
          gateway.emit('message.start');
          gateway.emit('message.delta', {'text': 'Empieza la respuesta. '});
          await tester.pump(const Duration(milliseconds: 33));
        },
      );
      await settle(tester);
      expect(chat.isStreaming, isTrue, reason: 'precondition: a live reply');
      expect(divider(), findsOneWidget);
      expect(dividerFromTop(tester), closeTo(48, 2));
      for (var delta = 0; delta < 12; delta++) {
        gateway.emit('message.delta', {
          'text': '${List.filled(12, 'Texto en vivo $delta.').join(' ')}\n\n',
        });
        await tester.pump(const Duration(milliseconds: 33));
        expect(
          dividerFromTop(tester),
          closeTo(48, 2),
          reason: 'delta $delta moved the divider',
        );
      }
      gateway.emit('message.complete', {'text': chat.assistantContent});
      for (var frame = 0; frame < 60 && chat.isStreaming; frame++) {
        await tester.pump(const Duration(milliseconds: 33));
      }
      await settle(tester);
      expect(dividerFromTop(tester), closeTo(48, 2));
      expect(tester.takeException(), isNull);
      await tearDownChat(tester, gateway);
    });

    testWidgets('QA 9491: the landing lets go once the reader scrolls', (
      tester,
    ) async {
      final gateway = _StreamingGateway();
      await pumpChat(
        tester,
        gateway,
        history: _history(),
        initialPrefs: const {lastReadKey: 'message:h-a-24'},
      );
      await settle(tester);
      expect(dividerFromTop(tester), closeTo(48, 2));
      await scrollUp(tester, 200);
      final moved = dividerFromTop(tester);
      expect(moved, greaterThan(48 + 150), reason: 'the drag moved the list');
      await settle(tester);
      expect(
        dividerFromTop(tester),
        closeTo(moved, 1),
        reason: 'no snap back to the landing after a scroll',
      );
      expect(tester.takeException(), isNull);
      await tearDownChat(tester, gateway);
    });

    testWidgets('stays at the bottom when the unread rows are on screen', (
      tester,
    ) async {
      final gateway = _StreamingGateway();
      await pumpChat(
        tester,
        gateway,
        history: _history(),
        initialPrefs: const {lastReadKey: 'message:h-a-28'},
      );
      await settle(tester);
      expect(divider(), findsOneWidget);
      expect(controllerOf(tester).position.pixels, 0);
      expect(
        tester.getTopLeft(divider()).dy,
        greaterThanOrEqualTo(tester.getRect(transcript()).top),
      );
      await tearDownChat(tester, gateway);
    });

    testWidgets('no divider without a marker, or when all is read', (
      tester,
    ) async {
      final gateway = _StreamingGateway();
      await pumpChat(tester, gateway, history: _history());
      await settle(tester);
      expect(divider(), findsNothing);
      expect(controllerOf(tester).position.pixels, 0);
      await tearDownChat(tester, gateway);

      final second = _StreamingGateway();
      await pumpChat(
        tester,
        second,
        history: _history(),
        initialPrefs: const {lastReadKey: 'message:h-a-29'},
      );
      await settle(tester);
      expect(divider(), findsNothing);
      expect(controllerOf(tester).position.pixels, 0);
      await tearDownChat(tester, second);
    });

    Future<Map<String, Object>> streamReplyAndLeave(
      WidgetTester tester, {
      required String initialMarker,
    }) async {
      final gateway = _StreamingGateway();
      final chat = await pumpChat(
        tester,
        gateway,
        history: _history(),
        initialPrefs: {lastReadKey: initialMarker},
      );
      await settle(tester);
      await chat.send(
        fullText: 'Pregunta enviada ahora',
        model: 'hermes-agent',
        history: chat.buildHistory(),
      );
      gateway.emit('message.start');
      gateway.emit('message.delta', {'text': 'Respuesta vista en vivo.'});
      await settle(tester);
      gateway.emit('message.complete', {'text': chat.assistantContent});
      for (var frame = 0; frame < 60 && chat.isStreaming; frame++) {
        await tester.pump(const Duration(milliseconds: 33));
      }
      await settle(tester);
      Navigator.of(tester.element(transcript())).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final prefs = await SharedPreferences.getInstance();
      final stored = <String, Object>{
        for (final key in prefs.getKeys())
          if (key.startsWith(lastReadKey)) key: prefs.get(key)!,
      };
      await tearDownChat(tester, gateway);
      return stored;
    }

    // The turn the reader just watched, as Hermes stores it (durable ids).
    List<Map<String, dynamic>> watchedTurn() => [
      {
        'id': 'live-a',
        'role': 'assistant',
        'content': 'Respuesta vista en vivo.',
      },
      {'id': 'live-u', 'role': 'user', 'content': 'Pregunta enviada ahora'},
    ];

    testWidgets('a reply watched live is read on the next entry', (
      tester,
    ) async {
      final stored = await streamReplyAndLeave(
        tester,
        initialMarker: 'message:h-a-24',
      );
      final gateway = _StreamingGateway();
      await pumpChat(
        tester,
        gateway,
        history: [...watchedTurn(), ..._history()],
        initialPrefs: stored,
      );
      await settle(tester);
      expect(
        divider(),
        findsNothing,
        reason: 'the prompt and the reply seen live are not news',
      );
      expect(controllerOf(tester).position.pixels, 0);
      await tearDownChat(tester, gateway);
    });

    testWidgets('only rows after a reply watched live are new', (tester) async {
      final stored = await streamReplyAndLeave(
        tester,
        initialMarker: 'message:h-a-24',
      );
      final gateway = _StreamingGateway();
      await pumpChat(
        tester,
        gateway,
        history: [...remoteTurn('later'), ...watchedTurn(), ..._history()],
        initialPrefs: stored,
      );
      await settle(tester);
      expect(divider(), findsOneWidget);
      expect(
        newCount(tester),
        0,
        reason: 'QA 9489: no pill count for news from while away',
      );
      final dividerTop = tester.getTopLeft(divider()).dy;
      // The first news is the reply; the owner's own question from another
      // surface is not news and stays above the divider.
      final firstUnread = find.textContaining(
        'Respuesta llegada desde otra superficie',
      );
      expect(firstUnread, findsOneWidget);
      expect(tester.getTopLeft(firstUnread).dy, greaterThan(dividerTop));
      // The prompt sent before leaving sits above the divider (possibly
      // scrolled out of the built range).
      final sent = find.text('Pregunta enviada ahora', skipOffstage: false);
      if (sent.evaluate().isNotEmpty) {
        expect(tester.getTopLeft(sent).dy, lessThan(dividerTop));
      }
      await tearDownChat(tester, gateway);
    });

    testWidgets('leaving the chat stores the newest message as read', (
      tester,
    ) async {
      final gateway = _StreamingGateway();
      await pumpChat(
        tester,
        gateway,
        history: _history(),
        initialPrefs: const {lastReadKey: 'message:h-a-24'},
      );
      await settle(tester);
      Navigator.of(tester.element(transcript())).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(lastReadKey), 'message:h-a-29');
      await tearDownChat(tester, gateway);
    });
  });

  // the owner, Fold horizontal (APK 9708), the split Samsung keyboard: the
  // composer with an attachment rose up to the header and no message was
  // left between them («no se puede trabajar»). With the keyboard up the
  // header is one thin row and the attachment a chip in the input row.
  group('open Fold with the keyboard up (APK 9708)', () {
    for (final withAttachment in [false, true]) {
      final label = withAttachment ? 'with an attachment' : 'no attachment';
      testWidgets('2448x1848, 800 px keyboard, $label: four transcript '
          'lines, nothing overlaps', (tester) async {
        tester.view.physicalSize = const Size(2448, 1848);
        tester.view.devicePixelRatio = 2.625;
        addTearDown(tester.view.reset);
        final temp = Directory.systemTemp.createTempSync('fold-keyboard-');
        addTearDown(() {
          if (temp.existsSync()) temp.deleteSync(recursive: true);
        });
        final image = File('${temp.path}/captura.png')
          ..writeAsBytesSync(_tinyPng);
        final gateway = _StreamingGateway();
        await pumpChat(
          tester,
          gateway,
          draftStore: withAttachment
              ? (prefs) => _OneDraftStore(
                  prefs,
                  ChatDraft(
                    text: '',
                    attachments: [
                      AttachmentDraft(
                        localId: 'shot',
                        type: AttachmentType.image,
                        name: 'captura.png',
                        mimeType: 'image/png',
                        sizeBytes: image.lengthSync(),
                        localPath: image.path,
                      ),
                    ],
                  ),
                )
              : null,
        );
        await settle(tester);
        tester.view.viewInsets = const FakeViewPadding(bottom: 800);
        await settle(tester);
        await settle(tester);

        if (withAttachment) {
          expect(
            find.byKey(const ValueKey('composer-attachment-chips')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('composer-attachment-preview')),
            findsNothing,
          );
        }
        final header = tester.widget<FloatingChatHeader>(
          find.byType(FloatingChatHeader),
        );
        expect(header.compact, isTrue, reason: 'one thin row');
        final headerBottom = FloatingChatHeader.insetFor(
          tester.element(transcript()),
          compact: true,
        );
        final composer = tester.getRect(
          find.byKey(const ValueKey('chat-composer-host')),
        );
        // Vistas v3: nothing on the composer's top edge (no notch).
        final bottomTop = composer.top;
        // Tramo 11 (the owner): no island at rest; the header is the title
        // between two capsules. All of it stays in the thin row.
        expect(
          find.byKey(const ValueKey('chat-header-title-hidden')),
          findsNothing,
          reason: 'the title is drawn',
        );
        for (final key in const [
          'chat-header-title',
          'chat-header-title-target',
          'floating-header-capsule-end',
          'chat-views-button',
          'chat-settings-button',
        ]) {
          final piece = find.byKey(ValueKey(key));
          expect(piece, findsOneWidget, reason: key);
          expect(
            tester.getRect(piece).bottom,
            lessThanOrEqualTo(headerBottom),
            reason: '$key stays in the header',
          );
        }
        // The left capsule, when the width gives it a button.
        final start = find.byKey(
          const ValueKey('floating-header-capsule-start'),
        );
        if (start.evaluate().isNotEmpty) {
          expect(tester.getRect(start).bottom, lessThanOrEqualTo(headerBottom));
        }
        expect(
          bottomTop,
          greaterThan(headerBottom),
          reason: 'the header and the composer overlap',
        );
        final lineFinder = find.textContaining('Pregunta histórica 0');
        final measured = lineFinder.evaluate().isEmpty
            ? 0.0
            : tester.getSize(lineFinder.first).height;
        final line = measured > 0 && measured < 40 ? measured : 24.0;
        final lines = (bottomTop - headerBottom) / line;
        debugPrint(
          '[nav-a] transcript lines with the keyboard ($label): '
          '${lines.toStringAsFixed(1)}',
        );
        expect(lines, greaterThanOrEqualTo(4));
        // And some of the conversation is really painted there.
        final visible = find
            .descendant(of: transcript(), matching: find.byType(RichText))
            .evaluate()
            .map((e) {
              final box = e.renderObject! as RenderBox;
              return box.localToGlobal(Offset.zero) & box.size;
            })
            .where((r) => r.top >= headerBottom && r.bottom <= bottomTop);
        expect(visible, isNotEmpty);
        expect(tester.takeException(), isNull);
        await tearDownChat(tester, gateway);
      });
    }
  });

  group('#114 prompts and sticky prompt', () {
    // Vistas v3: the header and the pinned chip are one strip of glass.
    // These tests guard the solid band, which is the glass' fallback
    // (reduced motion, high contrast, a device that does not blur): they run
    // without blur. The glass case: «the pinned chip is a piece of the
    // header's glass» below.
    setUp(() => FrostedBackdropPolicy.blurAllowed.value = false);
    tearDown(() => FrostedBackdropPolicy.blurAllowed.value = true);

    Future<void> openPrompts(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('chat-settings-button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      // The workspace row and Search sit above the grid, so Prompts may
      // start below the fold of the lazily built sheet list: drag the sheet
      // until it shows.
      final row = find.byKey(const ValueKey('chat-control-prompts'));
      final list = find.byKey(const ValueKey('chat-control-sheet'));
      for (var i = 0; i < 20; i++) {
        if (row.evaluate().isNotEmpty &&
            tester.getRect(list).contains(tester.getCenter(row))) {
          break;
        }
        await tester.drag(list, const Offset(0, -80));
        await tester.pump();
      }
      await tester.tap(row);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
    }

    // The sheet list builds rows lazily and `scrollUntilVisible` judges
    // visibility against the whole screen, so drag until the row is inside
    // the sheet itself.
    Future<void> scrollSheetTo(WidgetTester tester, Finder target) async {
      final sheet = find.byKey(const ValueKey('chat-prompt-sheet'));
      final list = find.descendant(of: sheet, matching: find.byType(ListView));
      for (var i = 0; i < 40; i++) {
        if (target.evaluate().isNotEmpty) {
          final y = tester.getCenter(target.last).dy;
          final box = tester.getRect(sheet);
          if (y > box.top + 60 && y < box.bottom - 30) return;
        }
        await tester.drag(list, const Offset(0, -80));
        await tester.pump();
      }
    }

    testWidgets('Prompts lists the loaded prompts and reveals the chosen one', (
      tester,
    ) async {
      final gateway = _StreamingGateway();
      await pumpChat(tester, gateway, history: _history());
      await settle(tester);
      await openPrompts(tester);
      final sheet = find.byKey(const ValueKey('chat-prompt-sheet'));
      expect(sheet, findsOneWidget);
      expect(
        find.descendant(
          of: sheet,
          matching: find.text('Pregunta histórica 29 con contexto adicional.'),
        ),
        findsOneWidget,
      );
      final target = find.descendant(
        of: sheet,
        matching: find.text('Pregunta histórica 20 con contexto adicional.'),
      );
      await scrollSheetTo(tester, target);
      await tester.tap(target);
      for (var frame = 0; frame < 80; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(sheet, findsNothing);
      expect(
        find.descendant(
          of: transcript(),
          matching: find.text('Pregunta histórica 20 con contexto adicional.'),
        ),
        findsOneWidget,
      );
      await tearDownChat(tester, gateway);
    });

    testWidgets('Prompts does not list a process-notification carrier', (
      tester,
    ) async {
      final gateway = _StreamingGateway();
      final history = _history()
        ..insert(1, {
          'id': 'carrier-u',
          'role': 'user',
          'content':
              '[IMPORTANT: Background process proc_0b5fab8a4839 exited '
              '(exit code 1).\nCommand: echo hi\nOutput:\nhi\n]',
        });
      await pumpChat(tester, gateway, history: history);
      await settle(tester);
      await openPrompts(tester);
      final sheet = find.byKey(const ValueKey('chat-prompt-sheet'));
      expect(sheet, findsOneWidget);
      expect(
        find.descendant(
          of: sheet,
          matching: find.textContaining('Background process'),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: sheet,
          matching: find.text('Pregunta histórica 29 con contexto adicional.'),
        ),
        findsOneWidget,
      );
      await tearDownChat(tester, gateway);
    });

    testWidgets('a jump starts an away period with no new messages', (
      tester,
    ) async {
      final gateway = _StreamingGateway();
      final chat = await pumpChat(tester, gateway, history: _history());
      await settle(tester);
      await openPrompts(tester);
      final target = find.text('Pregunta histórica 20 con contexto adicional.');
      await scrollSheetTo(tester, target);
      await tester.tap(target.last);
      for (var frame = 0; frame < 80; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(controllerOf(tester).position.pixels, greaterThan(150));
      expect(newCount(tester), 0);

      chat.internalMessagesForTesting = [
        {'id': 'after-jump', 'role': 'assistant', 'content': 'Llega ahora.'},
        ...chat.internalMessagesForTesting,
      ];
      chat.debugEmitMessagesHydrated();
      await settle(tester);
      expect(newCount(tester), 1);
      await tearDownChat(tester, gateway);
    });
  });

  group('QA 9489 one unread model', () {
    Finder divider() => find.byKey(const ValueKey('chat-new-since-divider'));
    var now = DateTime(2026, 10, 6, 12);
    setUp(() {
      now = DateTime(2026, 10, 6, 12);
      UnreadPresence.debugClock = () => now;
    });
    tearDown(() => UnreadPresence.debugClock = null);

    Future<void> background(WidgetTester tester) async {
      for (final s in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(s);
        await tester.pump();
      }
    }

    Future<void> foreground(WidgetTester tester) async {
      for (final s in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(s);
        await tester.pump();
      }
    }

    List<Map<String, dynamic>> replies(String id, int n) => [
      for (var i = n - 1; i >= 0; i--)
        {
          'id': '$id-$i',
          'role': 'assistant',
          'content': List.filled(
            25,
            'Respuesta $id $i en segundo plano.',
          ).join(' '),
        },
    ];

    testWidgets('backgrounded long enough: lands on the first reply that '
        'arrived meanwhile, divider and no pill', (tester) async {
      final gateway = _StreamingGateway();
      final chat = await pumpChat(tester, gateway, history: _history());
      await settle(tester);
      expect(divider(), findsNothing);
      await background(tester);
      chat.internalMessagesForTesting = [
        ...replies('away', 3),
        ...chat.internalMessagesForTesting,
      ];
      chat.debugEmitMessagesHydrated();
      await settle(tester);
      expect(divider(), findsNothing, reason: 'nothing decided while hidden');
      now = now.add(const Duration(minutes: 5));
      await foreground(tester);
      for (var f = 0; f < 120 && divider().evaluate().isEmpty; f++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await settle(tester);
      expect(divider(), findsOneWidget);
      final first = find.textContaining('Respuesta away 0 en');
      expect(first, findsOneWidget);
      expect(
        tester.getTopLeft(first).dy,
        greaterThan(tester.getTopLeft(divider()).dy),
      );
      expect(
        controllerOf(tester).position.pixels,
        greaterThan(0),
        reason: 'opens at the first new reply, not at the last',
      );
      expect(newCount(tester), 0);
      await tearDownChat(tester, gateway);
    });

    testWidgets('a short trip to another app is not leaving: no divider', (
      tester,
    ) async {
      final gateway = _StreamingGateway();
      final chat = await pumpChat(tester, gateway, history: _history());
      await settle(tester);
      await background(tester);
      chat.internalMessagesForTesting = [
        ...replies('blip', 2),
        ...chat.internalMessagesForTesting,
      ];
      chat.debugEmitMessagesHydrated();
      now = now.add(const Duration(seconds: 5));
      await foreground(tester);
      await settle(tester);
      expect(divider(), findsNothing);
      await tearDownChat(tester, gateway);
    });

    testWidgets('reading back: what arrives while hidden is not counted, '
        'what arrives while reading is', (tester) async {
      final gateway = _StreamingGateway();
      final chat = await pumpChat(tester, gateway, history: _history());
      await tester.pump(const Duration(seconds: 1));
      await scrollUp(tester, 300);
      await background(tester);
      chat.internalMessagesForTesting = [
        ...replies('hidden', 2),
        ...chat.internalMessagesForTesting,
      ];
      chat.debugEmitMessagesHydrated();
      await settle(tester);
      now = now.add(const Duration(seconds: 5));
      await foreground(tester);
      await settle(tester);
      expect(
        newCount(tester),
        0,
        reason: 'the pill only counts while the reader is in the chat',
      );
      chat.internalMessagesForTesting = [
        ...replies('live', 1),
        ...chat.internalMessagesForTesting,
      ];
      chat.debugEmitMessagesHydrated();
      await settle(tester);
      expect(newCount(tester), 1);
      await tearDownChat(tester, gateway);
    });
  });

  // Owner (QA): the transcript ended at an opaque band above the composer.
  // The bottom group (notices, strips, composer) now floats: the list runs
  // to the bottom under it and reserves its measured height. pm1215 (QA
  // 9494): and nothing is painted above or around it (no fade, no band),
  // exactly like under the floating header.
  testWidgets('bottom group floats: the transcript runs under it to the '
      'bottom and reserves its height; nothing above the composer, the foot '
      'behind the bars is dimmed', (tester) async {
    tester.view
      ..physicalSize = const Size(1080, 2400)
      ..devicePixelRatio = 3
      ..padding = const FakeViewPadding(bottom: 63)
      ..viewPadding = const FakeViewPadding(bottom: 63);
    addTearDown(tester.view.reset);
    final gateway = _StreamingGateway();
    await pumpChat(tester, gateway, history: _history(turns: 30));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final list = find.descendant(
      of: find.byType(ChatScrollInteractionGuard),
      matching: find.byType(ListView),
    );
    final bars = tester.getRect(find.byKey(const ValueKey('chat-bottom-bars')));
    final listRect = tester.getRect(list);
    // The viewport reaches the bottom: the composer floats over it.
    expect(listRect.bottom, closeTo(bars.bottom, 0.5));
    expect(listRect.bottom, closeTo(800, 0.5));
    expect(bars.top, lessThan(listRect.bottom - 40));
    // The newest row can always rest above the composer (Vistas v3: no
    // notch on it any more).
    final padding = tester.widget<ListView>(list).padding! as EdgeInsets;
    expect(padding.bottom, greaterThan(bars.height));
    // At rest the newest row ends above the composer, close to it.
    final controller = tester.widget<ListView>(list).controller!;
    expect(controller.position.pixels, 0);
    expect(find.byKey(const ValueKey('chat-bottom-scrim')), findsNothing);
    // The foot's scrim (owner, QA 9529) covers the bars and not a pixel more.
    final foot = tester.getRect(find.byKey(const ValueKey('chat-foot-scrim')));
    expect(foot.top, closeTo(bars.top, 0.5));
    expect(foot.bottom, closeTo(bars.bottom, 0.5));
    final composerHost = tester.widget<Container>(
      find.byKey(const ValueKey('chat-composer-host')),
    );
    expect(
      composerHost.color,
      isNull,
      reason: 'only the rounded composer pill may paint a surface',
    );
    // Reading back moves rows under the floating composer.
    await tester.drag(list, const Offset(0, 40));
    await tester.drag(list, const Offset(0, 160));
    await tester.pump(const Duration(milliseconds: 100));
    expect(controller.position.pixels, greaterThan(100));
    var under = false;
    for (final e
        in find
            .descendant(of: list, matching: find.byType(RichText))
            .evaluate()) {
      final box = e.renderObject;
      if (box is! RenderBox || !box.hasSize || !box.attached) continue;
      final r = box.localToGlobal(Offset.zero) & box.size;
      if (r.bottom > bars.top + 1 && r.top < bars.bottom) under = true;
    }
    expect(under, isTrue, reason: 'text passes under the composer');

    // Pixel-level: immediately above the composer there is actual transcript
    // ink, not a uniformly painted fade/band. Geometry above proves this
    // RichText sits below the composer; the pixel assertion proves it remains
    // visible at the paint layer.
    final bg = Theme.of(tester.element(list)).hermes.background;
    final pixels = await ViewPixels.capture(tester);
    final overlap = find
        .descendant(of: list, matching: find.byType(RichText))
        .evaluate()
        .map((e) => e.renderObject)
        .whereType<RenderBox>()
        .map((b) => b.localToGlobal(Offset.zero) & b.size)
        .map(
          (r) => r.intersect(
            Rect.fromLTRB(0, bars.top - 12, listRect.right, bars.top - 1),
          ),
        )
        .firstWhere((r) => !r.isEmpty);
    expect(
      pixels.maxInk(overlap, bg),
      greaterThan(60),
      reason: 'transcript pixels remain visible beside the composer',
    );
    // The host spans the full width behind the rounded composer. This is the
    // regression guard for an opaque host Container: the same transcript
    // glyphs must still be paint-visible inside that host, outside the pill.
    final host = tester.getRect(
      find.byKey(const ValueKey('chat-composer-host')),
    );
    final underHost = find
        .descendant(of: list, matching: find.byType(RichText))
        .evaluate()
        .map((e) => e.renderObject)
        .whereType<RenderBox>()
        .map((b) => b.localToGlobal(Offset.zero) & b.size)
        .map((r) => r.intersect(host))
        .firstWhere((r) => !r.isEmpty);
    expect(
      pixels.maxInk(underHost, bg),
      greaterThan(60),
      reason: 'no opaque host masks transcript beneath the composer',
    );
    await tearDownChat(tester, gateway);
  });

  // REVIEW-T2-A C3: the F3 reveal clock inside the chat. It runs only while
  // there is text to reveal, it is not used with reduced motion (the whole
  // text at once), and closing the chat in the middle of a burst leaves no
  // clock behind. Counted with [debugActiveChatRevealClocks]: a check on
  // `hasScheduledFrame` would also see the turn's own once-a-second timer
  // and the status line's beat, which are not the reveal.
  group('F3 reveal clock in the chat', () {
    // Q9SUAVE paints a composed reply; Text finders also see its hidden tail.
    // Keep the visibility assertions on the renderer, including the last
    // letters' opacity/height, instead of treating source presence as paint.
    Finder painted(String phrase) => find.byElementPredicate((element) {
      if (element.widget is! LiveReplyReveal) return false;
      final render = element.renderObject;
      return render is RenderLiveReplyReveal &&
          render.visibleText.contains(phrase) &&
          render.settled;
    });

    Future<ActiveChat> start(
      WidgetTester tester,
      _StreamingGateway gateway,
    ) async {
      final chat = await pumpChat(tester, gateway, history: _history(turns: 3));
      await tester.pump(const Duration(seconds: 1));
      await chat.send(
        fullText: 'Cuéntame algo largo',
        model: 'hermes-agent',
        history: chat.buildHistory(),
      );
      gateway.emit('message.start');
      await settle(tester);
      return chat;
    }

    /// The service's turn ends as a real one does: its token flush and its
    /// activity watchdog belong to the turn, which outlives the screen
    /// (gint48: left streaming, they were the pending timers).
    Future<void> endTurn(
      WidgetTester tester,
      _StreamingGateway gateway,
      ActiveChat chat,
    ) async {
      gateway.emit('message.complete', {'text': chat.assistantContent});
      for (var frame = 0; frame < 60 && chat.isStreaming; frame++) {
        await tester.pump(const Duration(milliseconds: 33));
      }
      expect(chat.isStreaming, isFalse);
    }

    final burst = [
      ...List.filled(60, 'Una frase que se revela palabra a palabra.'),
      'FIN-DE-RAFAGA.',
    ].join(' ');

    testWidgets('it runs while there is text to reveal, then stops', (
      tester,
    ) async {
      final gateway = _StreamingGateway();
      final chat = await start(tester, gateway);
      expect(debugActiveChatRevealClocks, 0);
      gateway.emit('message.delta', {'text': burst});
      var ran = false;
      for (
        var frame = 0;
        frame < 120 && painted('FIN-DE-RAFAGA').evaluate().isEmpty;
        frame++
      ) {
        await tester.pump(const Duration(milliseconds: 33));
        ran |= debugActiveChatRevealClocks == 1;
      }
      expect(painted('FIN-DE-RAFAGA'), findsOneWidget);
      expect(ran, isTrue, reason: 'a burst is revealed by the clock');
      // Everything shown, the turn still streaming: the clock has stopped.
      await tester.pump(const Duration(milliseconds: 33));
      expect(chat.isStreaming, isTrue);
      expect(debugActiveChatRevealClocks, 0);
      await endTurn(tester, gateway, chat);
      await tearDownChat(tester, gateway);
    });

    testWidgets('reduced motion: the whole burst in the frame it arrives', (
      tester,
    ) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      final gateway = _StreamingGateway();
      final chat = await start(tester, gateway);
      gateway.emit('message.delta', {'text': burst});
      // The event reaches the service through the test gateway's stream;
      // as the other reduced-motion tests do, wait until it has the text
      // (gint48: one bare pump was not enough for the delta to arrive).
      for (
        var frame = 0;
        frame < 100 && !chat.assistantContent.contains('FIN-DE-RAFAGA');
        frame++
      ) {
        await tester.pump(const Duration(milliseconds: 33));
        expect(debugActiveChatRevealClocks, 0, reason: 'no reveal clock');
      }
      // One frame with no time passing: with motion a step shows about an
      // eighth of a burst, here the whole of it is already there.
      await tester.pump();
      expect(find.textContaining('FIN-DE-RAFAGA'), findsOneWidget);
      expect(debugActiveChatRevealClocks, 0);
      await endTurn(tester, gateway, chat);
      await tearDownChat(tester, gateway);
    });

    testWidgets('closing the chat in the middle of a burst leaves no clock', (
      tester,
    ) async {
      final gateway = _StreamingGateway();
      final chat = await start(tester, gateway);
      gateway.emit('message.delta', {'text': burst});
      for (
        var frame = 0;
        frame < 30 && debugActiveChatRevealClocks == 0;
        frame++
      ) {
        await tester.pump(const Duration(milliseconds: 33));
      }
      expect(debugActiveChatRevealClocks, 1, reason: 'mid-burst');
      expect(painted('FIN-DE-RAFAGA'), findsNothing);
      // The chat screen goes away mid-burst: its clock goes with it…
      await tester.pumpWidget(const SizedBox.shrink());
      expect(debugActiveChatRevealClocks, 0);
      // …and frames go on with none left (a leaked clock would tick here).
      await tester.pump(const Duration(milliseconds: 100));
      expect(debugActiveChatRevealClocks, 0);
      // The turn itself lives in the service, past the screen; it ends.
      await endTurn(tester, gateway, chat);
      await gateway.close();
    });
  });

  // Last in the file: the composer send crosses real async work (outbox,
  // storage) and its leftovers must not reach the tests above.
  group('scroll-follow: his own message goes down', () {
    testWidgets('sending from the composer while reading goes down, always', (
      tester,
    ) async {
      final gateway = _StreamingGateway();
      await pumpChat(tester, gateway, history: _history());
      await tester.pump(const Duration(seconds: 1));
      await scrollUp(tester, 300);
      final controller = controllerOf(tester);
      expect(controller.position.pixels, greaterThan(150));
      await tester.enterText(
        find.descendant(
          of: find.byType(ConsoleComposer),
          matching: find.byType(TextField),
        ),
        'Mensaje propio',
      );
      // The primary action lives in the control row that opens (200 ms) while
      // the field has focus; since v30's flat send it settles one frame
      // later (same final height).
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const ValueKey('send')));
      // The ACK crosses real async work (outbox, storage): give it real time.
      for (var frame = 0; frame < 40; frame++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 33));
      }
      expect(find.text('Mensaje propio'), findsWidgets);
      expect(
        controller.position.pixels,
        closeTo(0, 0.5),
        reason: 'sending his own message goes down, always',
      );
      // End the turn the send started, then let its own timers run out.
      gateway.emit('message.start');
      gateway.emit('message.complete', {'text': 'Hecho.'});
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(seconds: 40));
      await tearDownChat(tester, gateway);
    });
  });
}
