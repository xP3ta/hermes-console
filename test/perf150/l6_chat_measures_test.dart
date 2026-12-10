// E4 (L6·5, tanda 3), medida antes de tocar el streaming: lo que cuesta
// cada delta de una respuesta en vivo con 120 filas de historial y con
// 1.200. ChatGPT solo re-maqueta la cola (texto asentado + palabra nueva);
// si en Console el trabajo por delta no crece con el historial, la medida
// no justifica tocarlo (CARRIL-L6 paso 5). PERF-150 (c) quedó sin correr.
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
import 'package:hermes_android/main.dart';
import '../support/perf150_media_corpus.dart';
import '../support/test_api_client.dart';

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

// QA 9494 (Pixel 9 Pro): opening and closing the keyboard in a LONG normal
// chat dropped 7.5–14.6 % of frames over 25 ms (a short chat: 0–1.2 %).
// Over a 20-frame open and a 20-frame close the transcript rows must be
// built once (no rebuild, no remount) and the floating chrome over the
// transcript (header, notch) must not be re-recorded on every frame: it
// shared the transcript's paint layer, so each inset frame repainted it.
//
// (Harness copied from kb1215_keyboard_inset_rebuild_test.dart.)
//
// QA 1215 (Pixel 9 Pro): abrir y cerrar el teclado en el chat «se traba».
// Android anima `viewInsets.bottom` frame a frame. Cualquier lectura de
// `MediaQuery.of(context)` en el State de la pantalla la suscribe a TODOS los
// campos del MediaQuery, así que cada frame de la animación del IME
// reconstruía la pantalla entera: transcript (markdown, código, tablas,
// tarjetas de herramienta), composer y cabecera. Estas pruebas recorren la
// animación como lo hace Android y exigen que ni la pantalla ni el transcript
// se reconstruyan, que el composer conserve el foco y que la lectura no se
// mueva mientras el teclado entra o sale.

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

  ActiveChat? activeChatsUnderTest;

  void usePhoneView(WidgetTester tester) {
    tester.view
      ..physicalSize = const Size(1280, 2856)
      ..devicePixelRatio = 3.0
      ..padding = const FakeViewPadding(top: 120, bottom: 72)
      ..viewPadding = const FakeViewPadding(top: 120, bottom: 72);
    addTearDown(tester.view.reset);
  }

  Future<ChatPerformanceProbe> pumpChat(
    WidgetTester tester,
    _StreamingGateway gateway, {
    int turns = 60,
    List<Map<String, dynamic>>? pages,
  }) async {
    tester.platformDispatcher.localesTestValue = [const Locale('es')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    SharedPreferences.setMockInitialValues({'onboarding_done': true});
    final prefs = await SharedPreferences.getInstance();
    final connectionManager = await ConnectionManager.create(prefs);
    final secureStorage = SecureStorage();
    final activeChats = ActiveChatService();
    activeChatsUnderTest = null;
    final connection = _connection();
    final chat = activeChats.attach(
      connection: connection,
      sessionId: 'sess-scroll-stress',
      sessionTitle: 'Prueba de scroll',
      api: pages == null
          ? _safeApi()
          : testApiClient(
              baseUrl: 'http://127.0.0.1:8642',
              httpClient: perf150DashboardClient(pages),
            ),
      desktopGateway: gateway,
      disableForegroundKeepAlive: true,
    );
    activeChatsUnderTest = chat;
    if (pages == null) {
      chat
        ..internalMessagesForTesting = _transcript(turns)
        ..messagesLoaded = true;
    } else {
      await tester.runAsync(
        () => chat.loadMessages(expectedMessageCount: pages.length),
      );
    }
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
    final probe = ChatPerformanceProbe();
    Navigator.of(tester.element(find.byType(Navigator).first)).push(
      MaterialPageRoute(
        builder: (_) => ChatScreen(
          connection: connection,
          session: _session(),
          performanceProbe: probe,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    return probe;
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

  Future<Map<String, num>> streamCost(WidgetTester tester, int turns) async {
    final gateway = _StreamingGateway();
    final probe = await pumpChat(tester, gateway, turns: turns);
    final active = activeChatsUnderTest!;
    await active.send(
      fullText: 'Respuesta larga',
      model: 'hermes-agent',
      history: active.buildHistory(),
    );
    gateway.emit('message.start');
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 33));
    }
    probe.reset();
    var rebuilt = 0;
    debugOnRebuildDirtyWidget = (_, _) => rebuilt++;
    const deltas = 40;
    final watch = Stopwatch()..start();
    for (var d = 0; d < deltas; d++) {
      gateway.emit('message.delta', {'text': 'Palabra $d con algo de texto. '});
      await tester.pump(const Duration(milliseconds: 33));
    }
    watch.stop();
    debugOnRebuildDirtyWidget = null;
    final cost = <String, num>{
      'renderProjectionBuilds': probe.renderProjectionBuilds / deltas,
      'listEntryProjections': probe.listEntryProjections / deltas,
      'terminalAssistantBuilds': probe.terminalAssistantBuilds / deltas,
      'liveAssistantBuilds': probe.liveAssistantBuilds / deltas,
      'terminalProjectionComputations':
          probe.terminalProjectionComputations / deltas,
      'liveStableProjectionComputations':
          probe.liveStableProjectionComputations / deltas,
      'assistantRenderPlanComputations':
          probe.assistantRenderPlanComputations / deltas,
      'publicTranscriptReads': probe.publicTranscriptReads / deltas,
      'elementosReconstruidos': rebuilt / deltas,
      'msPorDelta': watch.elapsedMicroseconds / deltas / 1000,
    };
    // Close the turn so no timer outlives the test.
    gateway.emit('message.complete', {'text': active.assistantContent});
    for (var f = 0; f < 120 && active.isStreaming; f++) {
      await tester.pump(const Duration(milliseconds: 33));
    }
    await tester.pump(const Duration(seconds: 5));
    await tearDownChat(tester, gateway);
    return cost;
  }

  testWidgets('cada delta cuesta lo mismo con 120 filas que con 1.200', (
    tester,
  ) async {
    usePhoneView(tester);
    final short = await streamCost(tester, 30);
    final long = await streamCost(tester, 300);
    for (final key in short.keys) {
      // ignore: avoid_print
      print('L6 E4 por delta · $key: 120 filas=${short[key]!.toStringAsFixed(2)}'
          ' · 1.200 filas=${long[key]!.toStringAsFixed(2)}');
    }
    // Lo que se reconstruye y se proyecta por delta no depende del largo.
    for (final key in short.keys.where((k) => k != 'msPorDelta')) {
      expect(long[key], short[key], reason: key);
    }
  });

  // E3 (ancla al anteponer) y E2 (alturas estimadas, «solo si la medida lo
  // justifica»): una página antigua real que llega mientras se lee no debe
  // mover la fila que el lector tiene en pantalla.
  testWidgets('una página antigua que llega no mueve la lectura', (
    tester,
  ) async {
    usePhoneView(tester);
    final gateway = _StreamingGateway();
    final rows = perf150MediaRows(turns: 120);
    await pumpChat(tester, gateway, pages: rows);
    final active = activeChatsUnderTest!;
    expect(active.hasEarlierMessages, isTrue);
    final list = transcript();
    final position = tester
        .state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)).first,
        )
        .position;
    // Read back near the oldest loaded rows.
    position.jumpTo(position.maxScrollExtent - 600);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    ({String text, double top})? reference;
    for (final element in find.byType(RichText).evaluate()) {
      final text = (element.widget as RichText).text.toPlainText();
      if (!RegExp(r'^(respuesta|pregunta) p150-\d+$').hasMatch(text)) continue;
      final top = tester.getRect(find.byWidget(element.widget)).top;
      if (top < 150 || top > 850) continue;
      if (reference == null || top < reference.top) {
        reference = (text: text, top: top);
      }
    }
    expect(reference, isNotNull);
    Finder rowText() => find.byWidgetPredicate(
      (w) => w is RichText && w.text.toPlainText() == reference!.text,
    );
    final rowsBefore = active.messages.length;
    final extentBefore = position.maxScrollExtent;

    await tester.runAsync(
      () => active.loadEarlierMessages(continuePastInvisible: true),
    );
    final tops = <double>[];
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      tops.add(tester.getRect(rowText().first).top);
    }
    final worst = tops
        .map((top) => (top - reference!.top).abs())
        .reduce((a, b) => a > b ? a : b);
    // ignore: avoid_print
    print(
      'L6 E3/E2 anteponer: filas $rowsBefore → ${active.messages.length} · '
      'extensión ${extentBefore.round()} → ${position.maxScrollExtent.round()} '
      '· «${reference!.text}» en ${reference.top} · desvío máximo en 30 '
      'fotogramas ${worst.toStringAsFixed(1)} px',
    );
    expect(active.messages.length, greaterThan(rowsBefore));
    expect(worst, lessThanOrEqualTo(1));
    expect(tester.takeException(), isNull);
    await tearDownChat(tester, gateway);
  });

  // E5 «bloques tipados, solo cliente: clasificar una vez y cachear». Los
  // medios ya pasan por ToolResultScanMemo (E1); aquí se mide el resto de
  // la clasificación por fila: recorrer de nuevo un chat ya recorrido no
  // debe recalcular planes de troceado ni proyecciones de respuestas.
  testWidgets('un segundo recorrido del chat no reclasifica ninguna fila', (
    tester,
  ) async {
    usePhoneView(tester);
    final gateway = _StreamingGateway();
    final probe = await pumpChat(tester, gateway, turns: 60);
    final list = transcript();
    final position = tester
        .state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)).first,
        )
        .position;
    Future<void> sweep() async {
      for (final to in [position.maxScrollExtent, position.minScrollExtent]) {
        final from = position.pixels;
        for (var step = 1; step <= 40; step++) {
          position.jumpTo(from + (to - from) * step / 40);
          await tester.pump(const Duration(milliseconds: 16));
        }
      }
    }

    probe.reset();
    await sweep();
    final first = (
      plans: probe.assistantRenderPlanComputations,
      terminal: probe.terminalProjectionComputations,
      projections: probe.renderProjectionBuilds,
    );
    probe.reset();
    await sweep();
    final second = (
      plans: probe.assistantRenderPlanComputations,
      terminal: probe.terminalProjectionComputations,
      projections: probe.renderProjectionBuilds,
    );
    // ignore: avoid_print
    print('L6 E5 recorrido 1: $first · recorrido 2: $second');
    expect(second.plans, 0);
    expect(second.terminal, 0);
    expect(second.projections, 0);
    expect(tester.takeException(), isNull);
    await tearDownChat(tester, gateway);
  });
}

