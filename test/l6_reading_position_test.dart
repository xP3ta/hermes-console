// E3 (L6·4, tanda 3): al volver a un chat que se dejó leyendo atrás, la
// lectura sigue donde estaba (fila + desplazamiento), como ChatGPT
// (`ReadingPosition`: rowId + topOffset). Si hay mensajes nuevos manda el
// divisor «nuevo desde que te fuiste»; si la fila ya no está, el fondo.
//
// (Arnés copiado de kbp9494_long_chat_keyboard_test.dart.)
import 'dart:async';

import 'package:flutter/material.dart';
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
import 'package:hermes_android/core/utils/chat_read_marker.dart';
import 'package:hermes_android/core/utils/unread_rules.dart';
import 'package:hermes_android/main.dart';
import 'support/perf150_media_corpus.dart';
import 'support/test_api_client.dart';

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

List<Map<String, dynamic>> _transcript(int turns) {
  final messages = <Map<String, dynamic>>[];
  for (var turn = turns - 1; turn >= 0; turn--) {
    messages.add({
      'id': 'kb-answer-$turn',
      'role': 'assistant',
      'content':
          '## Resultado $turn\n\nHe revisado **el fichero** y `main.dart`.\n\n'
          '- primer punto\n- segundo punto con [enlace](https://example.com)\n\n'
          '```dart\nvoid main() {\n  print("hola $turn");\n}\n```\n\n'
          '| a | b |\n|---|---|\n| 1 | 2 |\n',
    });
    messages.add({
      'id': 'kb-tool-$turn',
      'role': 'tool',
      'tool_call_id': 'kb-call-$turn',
      'content': 'línea de salida\n' * 30,
    });
    messages.add({
      'id': 'kb-call-row-$turn',
      'role': 'assistant',
      'content': 'Voy a mirar.',
      'tool_calls': [
        {
          'id': 'kb-call-$turn',
          'type': 'function',
          'function': {'name': 'terminal', 'arguments': '{"command":"ls"}'},
        },
      ],
    });
    messages.add({
      'id': 'kb-user-$turn',
      'role': 'user',
      'content': 'Pregunta $turn: ¿qué hay en el repositorio?',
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
  });

  void usePhoneView(WidgetTester tester) {
    tester.view
      ..physicalSize = const Size(1280, 2856)
      ..devicePixelRatio = 3.0
      ..padding = const FakeViewPadding(top: 120, bottom: 72)
      ..viewPadding = const FakeViewPadding(top: 120, bottom: 72);
    addTearDown(tester.view.reset);
  }

  late SharedPreferences savedPrefs;

  Future<void> openChat(WidgetTester tester) async {
    Navigator.of(tester.element(find.byType(Navigator).first)).push(
      MaterialPageRoute(
        builder: (_) =>
            ChatScreen(connection: _connection(), session: _session()),
      ),
    );
    await tester.pump();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> leaveChat(WidgetTester tester) async {
    Navigator.of(tester.element(find.byType(ChatScreen))).pop();
    await tester.pump();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(ChatScreen), findsNothing);
  }

  Future<ChatPerformanceProbe> pumpChat(
    WidgetTester tester,
    _StreamingGateway gateway, {
    int turns = 60,
    Map<String, Object> initialPrefs = const {},
    List<Map<String, dynamic>>? pages,
    http.Client? pagesClient,
    bool preload = true,
    Future<void> Function(ActiveChat chat, SharedPreferences prefs)?
    beforeOpen,
  }) async {
    tester.platformDispatcher.localesTestValue = [const Locale('es')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    SharedPreferences.setMockInitialValues({
      'onboarding_done': true,
      ...initialPrefs,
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
      api: pages == null
          ? _safeApi()
          : testApiClient(
              baseUrl: 'http://127.0.0.1:8642',
              httpClient: pagesClient ?? perf150DashboardClient(pages),
            ),
      desktopGateway: gateway,
      disableForegroundKeepAlive: true,
    );
    if (pages == null) {
      chat
        ..internalMessagesForTesting = _transcript(turns)
        ..messagesLoaded = true;
    } else if (preload) {
      await tester.runAsync(
        () => chat.loadMessages(expectedMessageCount: pages.length),
      );
    }
    await beforeOpen?.call(chat, prefs);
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
    savedPrefs = prefs;
    await openChat(tester);
    return ChatPerformanceProbe();
  }

  Finder transcript() => find.descendant(
    of: find.byType(ChatScrollInteractionGuard),
    matching: find.byType(ListView),
  );

  Future<void> tearDownChat(WidgetTester tester, _StreamingGateway g) async {
    debugOnRebuildDirtyWidget = null;
    tester.view.resetViewInsets();
    await g.close();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 20));
  }

  /// A row's own text on screen: «Resultado n» (a reply's heading) or
  /// «Pregunta n: …» (the reader's turn).
  Finder rowText(String text) => find.byWidgetPredicate(
    (widget) => widget is RichText && widget.text.toPlainText() == text,
  );

  /// The row text highest on screen below the header, and where it sits.
  ({String text, double top}) topRowText(WidgetTester tester) {
    ({String text, double top})? best;
    for (final element in find.byType(RichText).evaluate()) {
      final text = (element.widget as RichText).text.toPlainText();
      if (!RegExp(r'^(Resultado \d+|Pregunta \d+: .*)$').hasMatch(text)) {
        continue;
      }
      final top = tester.getRect(rowText(text).first).top;
      if (top < 100 || top > 860) continue;
      if (best == null || top < best.top) best = (text: text, top: top);
    }
    expect(best, isNotNull, reason: 'no row text on screen');
    return best!;
  }

  Future<void> readBack(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await tester.drag(transcript(), const Offset(0, 900));
      for (var f = 0; f < 10; f++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }
    await tester.pump(const Duration(seconds: 1));
    final position = tester
        .state<ScrollableState>(
          find
              .descendant(of: transcript(), matching: find.byType(Scrollable))
              .first,
        )
        .position;
    expect(position.pixels, greaterThan(position.minScrollExtent + 1000));
  }

  ScrollPosition transcriptPosition(WidgetTester tester) => tester
      .state<ScrollableState>(
        find
            .descendant(of: transcript(), matching: find.byType(Scrollable))
            .first,
      )
      .position;

  testWidgets('back in a chat left reading back: the same row, same place', (
    tester,
  ) async {
    usePhoneView(tester);
    final gateway = _StreamingGateway();
    await pumpChat(tester, gateway);
    await readBack(tester);
    final left = topRowText(tester);

    await leaveChat(tester);
    await openChat(tester);

    expect(
      rowText(left.text),
      findsOneWidget,
      reason: 'the chat reopened somewhere else (the bottom)',
    );
    final at = tester.getRect(rowText(left.text).first).top;
    // ignore: avoid_print
    print('L6 E3 posición: «${left.text}» en ${left.top} → $at');
    expect(at, closeTo(left.top, 1));
    expect(tester.takeException(), isNull);
    await tearDownChat(tester, gateway);
  });

  const lastReadKey = 'chat_last_read_v1.conn-scroll-stress.sess-scroll-stress';
  const readingKey =
      'chat_reading_position_v1.conn-scroll-stress.sess-scroll-stress';

  testWidgets('news while away: the «new since you left» landing wins', (
    tester,
  ) async {
    usePhoneView(tester);
    final gateway = _StreamingGateway();
    await pumpChat(
      tester,
      gateway,
      initialPrefs: {
        // Read up to «Resultado 50»; the reader had left at «Resultado 30».
        lastReadKey: 'message:kb-answer-50',
        readingKey: '{"row":"message:kb-answer-30","dy":300.0}',
      },
    );

    expect(
      find.byKey(const ValueKey('chat-new-since-divider')),
      findsOneWidget,
    );
    expect(rowText('Resultado 30'), findsNothing);
    expect(tester.takeException(), isNull);
    await tearDownChat(tester, gateway);
  });

  testWidgets('the saved row is gone: the chat opens at the bottom and '
      'forgets it', (tester) async {
    usePhoneView(tester);
    final gateway = _StreamingGateway();
    await pumpChat(
      tester,
      gateway,
      initialPrefs: {
        lastReadKey: 'message:kb-answer-59',
        // Compacted or rewound away.
        readingKey: '{"row":"message:kb-answer-gone","dy":300.0}',
      },
    );

    final position = transcriptPosition(tester);
    expect(position.pixels, closeTo(position.minScrollExtent, 1));
    expect(savedPrefs.getString(readingKey), isNull);
    expect(tester.takeException(), isNull);
    await tearDownChat(tester, gateway);
  });

  testWidgets('a saved place is restored on the first open too', (
    tester,
  ) async {
    usePhoneView(tester);
    final gateway = _StreamingGateway();
    await pumpChat(
      tester,
      gateway,
      initialPrefs: {
        lastReadKey: 'message:kb-answer-59',
        readingKey: '{"row":"message:kb-answer-55","dy":300.0}',
      },
    );
    expect(rowText('Resultado 55'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tearDownChat(tester, gateway);
  });

  testWidgets('back at the bottom when leaving: nothing is kept', (
    tester,
  ) async {
    usePhoneView(tester);
    final gateway = _StreamingGateway();
    await pumpChat(tester, gateway);
    await readBack(tester);
    await tester.drag(transcript(), const Offset(0, -20000));
    for (var f = 0; f < 20; f++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(
      savedPrefs.getKeys().where(
        (k) => k.startsWith('chat_reading_position_v1.'),
      ),
      isEmpty,
    );
    await tearDownChat(tester, gateway);
  });

  // A long chat is the case E3 is for: the place is usually older than the
  // opening page (120 rows, ~20 turns). The saved row is looked for in
  // older pages, as deep as the divider looks for its marker.
  testWidgets('a saved row older than the opening page is paged in and '
      'landed on', (tester) async {
    usePhoneView(tester);
    final gateway = _StreamingGateway();
    final rows = perf150MediaRows(turns: 120);
    // «pregunta p150-90»: the second page (the first holds turns 100–119).
    final target = rows.firstWhere(
      (row) => row['content'] == 'pregunta p150-90',
    );
    await pumpChat(
      tester,
      gateway,
      pages: rows,
      beforeOpen: (chat, prefs) async {
        expect(
          chat.messages.any((m) => m['content'] == 'pregunta p150-90'),
          isFalse,
          reason: 'the row must not be in the opening page',
        );
        await prefs.setString(
          lastReadKey,
          chatReadMarkerForLeaving(chat.messages)!,
        );
        await prefs.setString(
          readingKey,
          '{"row":"${chatReadMarkerKey(target)}","dy":300.0}',
        );
      },
    );
    // The fake Dashboard answers in microtasks: plain frames page it in.
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(rowText('pregunta p150-90'), findsOneWidget);
    expect(savedPrefs.getString(readingKey), isNotNull);
    expect(tester.takeException(), isNull);
    await tearDownChat(tester, gateway);
  });

  // The divider is resolved again after a long absence (App Lock, another
  // app) with the reader at the bottom. A saved place belongs to the entry
  // only: it must never pull a reader at the bottom up later.
  testWidgets('back from a long absence at the bottom: a saved place does '
      'not pull the reader up', (tester) async {
    usePhoneView(tester);
    var now = DateTime(2026, 12, 5, 12);
    UnreadPresence.debugClock = () => now;
    addTearDown(() => UnreadPresence.debugClock = null);
    final gateway = _StreamingGateway();
    await pumpChat(
      tester,
      gateway,
      initialPrefs: {lastReadKey: 'message:kb-answer-59'},
    );
    final position = transcriptPosition(tester);
    expect(position.pixels, closeTo(position.minScrollExtent, 1));
    // A place left behind (e.g. a scroll that never ended where it was).
    await savedPrefs.setString(
      readingKey,
      '{"row":"message:kb-answer-55","dy":300.0}',
    );

    Navigator.of(tester.element(find.byType(ChatScreen))).push(
      MaterialPageRoute<void>(builder: (_) => const Scaffold()),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    now = now.add(const Duration(minutes: 2));
    Navigator.of(tester.element(find.byType(Scaffold).last)).pop();
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(
      transcriptPosition(tester).pixels,
      closeTo(transcriptPosition(tester).minScrollExtent, 1),
    );
    expect(tester.takeException(), isNull);
    await tearDownChat(tester, gateway);
  });

  /// The fake Dashboard, holding every older page (offset > 0) until
  /// [release]; [fail] answers them 503.
  ({http.Client client, void Function() release}) gatedPages(
    List<Map<String, dynamic>> rows, {
    bool fail = false,
  }) {
    final gate = Completer<void>();
    return (
      client: MockClient((request) async {
        final offset = int.parse(request.url.queryParameters['offset'] ?? '0');
        if (offset > 0) {
          await gate.future;
          if (fail) return http.Response('unavailable', 503);
        }
        return perf150DashboardPage(rows, request.url);
      }),
      release: () {
        if (!gate.isCompleted) gate.complete();
      },
    );
  }

  Future<void> openOnOlderSavedRow(
    WidgetTester tester,
    _StreamingGateway gateway,
    List<Map<String, dynamic>> rows,
    http.Client client,
  ) async {
    final target = rows.firstWhere(
      (row) => row['content'] == 'pregunta p150-90',
    );
    await pumpChat(
      tester,
      gateway,
      pages: rows,
      pagesClient: client,
      beforeOpen: (chat, prefs) async {
        await prefs.setString(
          lastReadKey,
          chatReadMarkerForLeaving(chat.messages)!,
        );
        await prefs.setString(
          readingKey,
          '{"row":"${chatReadMarkerKey(target)}","dy":300.0}',
        );
      },
    );
  }

  // Revisión L6 (3): looking for the saved row may take network round trips;
  // the chat must not stay blank meanwhile (the divider's page-back hides
  // nothing either). The newest rows stay on screen until the landing.
  testWidgets('while an older page is fetched for the saved place, the '
      'chat stays painted', (tester) async {
    usePhoneView(tester);
    final gateway = _StreamingGateway();
    final rows = perf150MediaRows(turns: 120);
    final pages = gatedPages(rows);
    await openOnOlderSavedRow(tester, gateway, rows, pages.client);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(
      rowText('respuesta p150-119').hitTestable(),
      findsOneWidget,
      reason: 'the transcript is hidden while the page is fetched',
    );
    pages.release();
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(rowText('pregunta p150-90'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tearDownChat(tester, gateway);
  });

  // Revisión L6 (3): a page that fails (network, 503) is not proof the row
  // is gone: the saved place is kept for the next entry.
  testWidgets('an older page that fails to load keeps the saved place', (
    tester,
  ) async {
    usePhoneView(tester);
    final gateway = _StreamingGateway();
    final rows = perf150MediaRows(turns: 120);
    final pages = gatedPages(rows, fail: true);
    await openOnOlderSavedRow(tester, gateway, rows, pages.client);
    pages.release();
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final position = transcriptPosition(tester);
    expect(position.pixels, closeTo(position.minScrollExtent, 1));
    expect(savedPrefs.getString(readingKey), isNotNull);
    expect(tester.takeException(), isNull);
    await tearDownChat(tester, gateway);
  });

  // Revisión L6 (6): with no read marker yet, the first resolution can run
  // before the transcript arrives; the saved place must still be restored
  // once it does.
  testWidgets('no read marker and the transcript arriving after the screen: '
      'the saved place is still restored', (tester) async {
    usePhoneView(tester);
    final gateway = _StreamingGateway();
    final rows = perf150MediaRows(turns: 120);
    final target = rows.firstWhere(
      (row) => row['content'] == 'pregunta p150-105',
    );
    await pumpChat(
      tester,
      gateway,
      pages: rows,
      preload: false,
      initialPrefs: {
        readingKey: '{"row":"${chatReadMarkerKey(target)}","dy":300.0}',
      },
    );
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(rowText('pregunta p150-105'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tearDownChat(tester, gateway);
  });
}

