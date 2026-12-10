// L15 · E2 y E4 (estudio ChatGPT, tanda 3): medidas NUEVAS, que pueden
// fallar, después de que L6 midiera el ancla al anteponer (0,2 px) y el coste
// por delta (no crece con el historial).
//
// E2 «alturas estimadas»: ChatGPT reserva una altura estimada por fila para
// que nada salte al construirla. Aquí se arrastra el dedo, fotograma a
// fotograma, por filas aún no construidas de alturas muy distintas (respuesta
// con código y tabla, herramienta, pregunta corta) y se mide si lo que se ve
// sigue al dedo y cuánto cambia la extensión estimada.
//
// E4 «streaming asentado»: lo ya pintado no se mueve mientras llega texto y la
// respuesta no salta al terminar (vivo → terminada).
//
// (Arnés copiado de l6_chat_measures_test.dart.)
import 'dart:async';
import 'dart:math' as math;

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


  ScrollPosition transcriptPosition(WidgetTester tester) => tester
      .state<ScrollableState>(
        find.descendant(of: transcript(), matching: find.byType(Scrollable))
            .first,
      )
      .position;

  /// The top of every row label on screen: «Pregunta n:» and «Resultado n».
  Map<String, double> visibleRowTops(WidgetTester tester) {
    final tops = <String, double>{};
    for (final element in find.byType(RichText).evaluate()) {
      final text = (element.widget as RichText).text.toPlainText();
      final match = RegExp(
        r'^(Pregunta \d+:|Resultado \d+$)',
      ).firstMatch(text);
      if (match == null) continue;
      final box = element.renderObject as RenderBox?;
      if (box == null || !box.attached || !box.hasSize) continue;
      final top = box.localToGlobal(Offset.zero).dy;
      if (top < 200 || top > 800) continue;
      tops[match.group(1)!] = top;
    }
    return tops;
  }

  testWidgets('E2 · arrastrar por filas sin construir: lo visible sigue al dedo', (
    tester,
  ) async {
    usePhoneView(tester);
    final gateway = _StreamingGateway();
    await pumpChat(tester, gateway, turns: 60);
    final position = transcriptPosition(tester);
    const step = 40.0;
    const frames = 150;
    final gesture = await tester.startGesture(
      tester.getCenter(transcript()),
    );
    // Past the touch slop before measuring.
    await gesture.moveBy(const Offset(0, 30));
    await tester.pump(const Duration(milliseconds: 16));

    var worst = 0.0;
    // The first frames of the gesture, on the newest reply (rows already
    // built): measured apart, the drag start is not an estimated height.
    var startWorst = 0.0;
    const startFrames = 10;
    var starting = true;
    var jumps = 0;
    var compared = 0;
    var extentChanges = 0;
    var extentDrift = 0.0;
    var pixelsOff = 0.0;
    Future<void> drag(double dy) async {
      for (var f = 0; f < frames; f++) {
        final before = visibleRowTops(tester);
        final extentBefore = position.maxScrollExtent;
        final pixelsBefore = position.pixels;
        await gesture.moveBy(Offset(0, dy));
        await tester.pump(const Duration(milliseconds: 16));
        final after = visibleRowTops(tester);
        if (position.maxScrollExtent != extentBefore) {
          extentChanges++;
          extentDrift += (position.maxScrollExtent - extentBefore).abs();
        }
        final moved = (position.pixels - pixelsBefore).abs();
        // At either end the list stops: nothing to compare.
        if ((moved - step).abs() > 0.5 &&
            (position.pixels <= position.minScrollExtent ||
                position.pixels >= position.maxScrollExtent)) {
          continue;
        }
        pixelsOff = pixelsOff > (moved - step).abs()
            ? pixelsOff
            : (moved - step).abs();
        for (final key in before.keys) {
          final now = after[key];
          if (now == null) continue;
          final off = ((now - before[key]!) - dy).abs();
          if (starting && f < startFrames) {
            startWorst = math.max(startWorst, off);
            continue;
          }
          compared++;
          if (off > 0.5) {
            jumps++;
            // ignore: avoid_print
            print(
              'L15 E2 salto: «$key» ${off.toStringAsFixed(2)} px · '
              '${dy > 0 ? 'subiendo' : 'bajando'} · fotograma $f · filas '
              'en pantalla ${before.keys.join(', ')}',
            );
          }
          if (off > worst) worst = off;
        }
      }
    }

    final extentStart = position.maxScrollExtent;
    // Finger down: older rows come in from the top (the list is reversed).
    await drag(step);
    starting = false;
    final extentTop = position.maxScrollExtent;
    await drag(-step);
    await gesture.up();
    await tester.pump(const Duration(seconds: 1));
    // ignore: avoid_print
    print(
      'L15 E2 arrastre: ${frames * 2} fotogramas de ${step.round()} px · '
      'arranque del gesto (primeros $startFrames) peor '
      '${startWorst.toStringAsFixed(2)} px · después: filas comparadas '
      '$compared · saltos >0,5 px $jumps · peor '
      '${worst.toStringAsFixed(2)} px · desvío del desplazamiento '
      '${pixelsOff.toStringAsFixed(2)} px · extensión estimada '
      '${extentStart.round()} → ${extentTop.round()} → '
      '${position.maxScrollExtent.round()} (cambia en $extentChanges '
      'fotogramas, ${extentDrift.round()} px en total)',
    );
    expect(compared, greaterThan(100));
    // Rows built while dragging never move against the finger.
    expect(worst, lessThanOrEqualTo(0.5));
    // The drag start settles within a couple of pixels (1,58 px measured).
    expect(startWorst, lessThanOrEqualTo(2));
    expect(tester.takeException(), isNull);
    await tearDownChat(tester, gateway);
  });

  /// Streams [deltas], three frames each, lets the reveal settle, completes
  /// the turn and returns how the reply's own paragraphs moved.
  Future<Map<String, double>> streamAndFinish(
    WidgetTester tester,
    List<String> deltas, {
    required RegExp first,
    required RegExp last,
  }) async {
    final gateway = _StreamingGateway();
    await pumpChat(tester, gateway, turns: 6);
    final active = activeChatsUnderTest!;
    await active.send(
      fullText: 'Respuesta larga',
      model: 'hermes-agent',
      history: active.buildHistory(),
    );
    gateway.emit('message.start');
    await tester.pump(const Duration(milliseconds: 33));
    double? topOf(RegExp pattern) {
      for (final element in find.byType(RichText).evaluate()) {
        final text = (element.widget as RichText).text.toPlainText();
        if (!pattern.hasMatch(text)) continue;
        final box = element.renderObject as RenderBox?;
        if (box == null || !box.attached || !box.hasSize) continue;
        return box.localToGlobal(Offset.zero).dy;
      }
      return null;
    }

    for (final delta in deltas) {
      gateway.emit('message.delta', {'text': delta});
      for (var f = 0; f < 3; f++) {
        await tester.pump(const Duration(milliseconds: 33));
      }
    }
    // A stalled stream finishes its fade.
    for (var f = 0; f < 60; f++) {
      await tester.pump(const Duration(milliseconds: 33));
    }
    // The first paragraph against the last one: the reply's own layout.
    final liveFirst = topOf(first);
    final liveLast = topOf(last);
    final liveGap = liveFirst == null || liveLast == null
        ? null
        : liveLast - liveFirst;
    gateway.emit('message.complete', {'text': active.assistantContent});
    var worstGap = 0.0;
    var worstTop = 0.0;
    for (var f = 0; f < 90; f++) {
      await tester.pump(const Duration(milliseconds: 33));
      final a = topOf(first);
      final b = topOf(last);
      if (a == null || b == null || liveGap == null) continue;
      worstGap = math.max(worstGap, ((b - a) - liveGap).abs());
      worstTop = math.max(worstTop, (a - liveFirst!).abs());
    }
    final cards = find
        .byKey(const ValueKey('chat-news-card'))
        .evaluate()
        .length;
    await tester.pump(const Duration(seconds: 5));
    await tearDownChat(tester, gateway);
    return {
      'gapLive': liveGap ?? -1,
      'gapJump': worstGap,
      'firstTopJump': worstTop,
      'cards': cards.toDouble(),
    };
  }

  testWidgets('E4 · la respuesta no se re-maqueta al terminar', (tester) async {
    usePhoneView(tester);
    final plain = await streamAndFinish(
      tester,
      [
        for (var p = 0; p < 6; p++) ...[
          'Párrafo $p: el agente explica con calma ',
          'lo que ha encontrado en el repositorio ',
          'y por qué importa.\n\n',
        ],
      ],
      first: RegExp(r'^Párrafo 0:'),
      last: RegExp(r'^Párrafo 5:'),
    );
    // ignore: avoid_print
    print(
      'L15 E4 texto: distancia párrafo 0 → 5 en vivo '
      '${plain['gapLive']!.toStringAsFixed(1)} px · cambio al terminar '
      '${plain['gapJump']!.toStringAsFixed(2)} px · movimiento del párrafo 0 '
      '${plain['firstTopJump']!.toStringAsFixed(1)} px',
    );
    expect(plain['gapLive'], greaterThan(0));
    expect(plain['gapJump'], lessThanOrEqualTo(1));
    expect(plain['cards'], 0);

    // La tarjeta de noticia (L15) solo existe en la respuesta terminada,
    // como la de enlace: aquí se mide su salto, no se exige cero.
    final news = await streamAndFinish(
      tester,
      [
        'Resumen de hoy, **viernes 4 de diciembre de 2026**.\n\n',
        '## España\n\n',
        '- **PP y Vox cierran el Gobierno de coalición.** Acuerdan un mando '
            'político único de comunicación [2][3].\n',
        '- **Kyiv, tercer día consecutivo de ataques.** Un misil impactó '
            'el centro comercial Oasis [16].\n',
        '- **Al menos 5 muertos en el centro nuclear de Sarov (Rusia)**, '
            'según Emergencias [26].\n\n',
        '## Sources\n\n',
        '[2] https://www.rtve.es/noticias/20261204/ultima-hora/17343770.shtml\n',
        '[3] https://elpais.com/ultimas-noticias\n',
        '[16] https://apnews.com/article/c46876006df0b3579938a48d934652c6\n',
        '[26] https://efe.com/mundo/2026-12-04/centro-nuclear-rusia/\n',
      ],
      first: RegExp(r'^Resumen de hoy'),
      last: RegExp(r'^Al menos 5 muertos'),
    );
    // ignore: avoid_print
    print(
      'L15 E4 noticias: distancia resumen → última noticia en vivo '
      '${news['gapLive']!.toStringAsFixed(1)} px · cambio al terminar '
      '(tarjetas) ${news['gapJump']!.toStringAsFixed(2)} px · tarjetas '
      'en ChatScreen ${news['cards']!.round()}',
    );
    expect(news['gapLive'], greaterThan(0));
    // Por el camino real del chat (proyección terminal y bloques).
    expect(news['cards'], 3);
    expect(tester.takeException(), isNull);
  });
}
