// Tanda 1 · L1 (the owner): «a veces el mensaje sale SIN la imagen adjunta; a veces
// la cola queda pintada aunque ya se envió». Cada caso mide la cola real
// (`queuedEntries`, `queueOrder`, `queueChanged`) contra un gateway Desktop
// falso y deja la traza en el motivo del fallo.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/attachment_draft.dart';
import 'package:hermes_android/core/models/desktop_active_session.dart';
import 'package:hermes_android/core/models/desktop_session_snapshot.dart';
import 'package:hermes_android/core/models/prepared_turn.dart';
import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/desktop_gateway_capabilities.dart';
import 'package:hermes_android/core/services/turn_outbox_store.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';

import 'support/in_memory_compression_restore_storage.dart';

const _runtime = 'runtime-l1';

SavedConnection _connection(String id) => SavedConnection(
  id: id,
  label: 'L1',
  host: 'hermes.local',
  port: 8642,
  apiKey: 'test-key',
);

/// Gateway Desktop con cola, ACK idempotente, adjuntos y redirect. Cada
/// llamada queda en [calls] en orden, que es lo que el servidor vería.
class _L1Gateway
    implements
        HermesDesktopGateway,
        HermesDesktopQueuedPromptGateway,
        HermesDesktopSessionLifecycleGateway,
        HermesDesktopIdempotentGateway,
        HermesDesktopAttachmentGateway,
        HermesDesktopRedirectGateway {
  final controller = StreamController<TuiGatewayEvent>.broadcast();
  final calls = <String>[];

  /// Imágenes en `attached_images` del runtime: las consume el siguiente
  /// `prompt.submit` aceptado (tui_gateway/prompt_turn.py:150).
  final staged = <String>[];

  /// Lo que cada submit aceptado se llevó: texto + imágenes consumidas.
  final delivered = <String>[];

  /// Respuestas forzadas para los próximos submits en cola (null = aceptar).
  final queuedSubmitErrors = <Object?>[];
  DesktopRedirectDisposition redirectDisposition =
      DesktopRedirectDisposition.redirected;
  var _images = 0;

  void emit(String type, [Map<String, dynamic> payload = const {}]) =>
      controller.add(
        TuiGatewayEvent(type: type, sessionId: _runtime, payload: payload),
      );

  DesktopTurnAck _accept(String text, String clientTurnId) {
    delivered.add(
      staged.isEmpty ? text : '$text +${staged.join('+')}',
    );
    staged.clear();
    return DesktopTurnAck(
      accepted: true,
      clientTurnId: clientTurnId,
      serverTurnId: 'server-$clientTurnId',
      state: DesktopTurnState.accepted,
      duplicate: false,
    );
  }

  @override
  Stream<TuiGatewayEvent> get events => controller.stream;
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
    runtimeSessionId: _runtime,
    storedSessionId: storedSessionId,
    created: false,
  );
  @override
  Future<DesktopSessionBinding> resumeExisting(
    String storedSessionId, {
    String profile = '',
    bool omitMessages = false,
    bool deferHistory = false,
  }) => resumeSession(storedSessionId, profile: profile);
  @override
  Future<DesktopSessionBinding> createForFirstSubmit({
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) => resumeSession('session-l1', profile: profile);
  @override
  Future<void> submitPrompt(String runtimeSessionId, String text) async {
    calls.add('submit:$text');
    _accept(text, '');
  }

  @override
  Future<void> submitQueuedPrompt(String runtimeSessionId, String text) async {
    calls.add('queued:$text');
    _refuseIfAsked();
    _accept(text, '');
  }

  void _refuseIfAsked() {
    if (queuedSubmitErrors.isEmpty) return;
    final error = queuedSubmitErrors.removeAt(0);
    if (error == null) return;
    // RT-37 (methods_prompt.py:756-760): an image cannot join the owner's
    // FIFO, so the server drops what was staged and refuses.
    if (error is TuiGatewayRpcError && error.reason == 'SESSION_OWNER_BUSY') {
      staged.clear();
    }
    throw error;
  }

  @override
  Future<DesktopTurnAck> submitPromptIdempotent(
    String runtimeSessionId,
    String text,
    String clientTurnId,
  ) async {
    calls.add('submit:$text');
    return _accept(text, clientTurnId);
  }

  @override
  Future<DesktopTurnAck> submitQueuedPromptIdempotent(
    String runtimeSessionId,
    String text,
    String clientTurnId,
  ) async {
    calls.add('queued:$text');
    _refuseIfAsked();
    return _accept(text, clientTurnId);
  }

  @override
  Future<DesktopTurnStatus> getTurnStatus(
    String runtimeSessionId,
    String clientTurnId,
  ) async => DesktopTurnStatus(
    known: true,
    clientTurnId: clientTurnId,
    serverTurnId: 'server-$clientTurnId',
    state: DesktopTurnState.running,
  );

  @override
  Future<DesktopAttachmentResult> attachImageBytes(
    String runtimeSessionId, {
    required String filename,
    required String contentBase64,
  }) async {
    final path = 'img-${++_images}';
    calls.add('attach:$filename');
    staged.add(path);
    return DesktopAttachmentResult(path: path);
  }

  @override
  Future<DesktopAttachmentResult> attachFileBytes(
    String runtimeSessionId, {
    required String filename,
    required String mimeType,
    required String contentBase64,
  }) async => const DesktopAttachmentResult(refText: '@file:x');

  @override
  Future<void> detachImage(String runtimeSessionId, String path) async {
    calls.add('detach:$path');
    staged.remove(path);
  }

  @override
  Future<DesktopRedirectDisposition> redirect(
    String runtimeSessionId,
    String text,
  ) async {
    calls.add('redirect:$text');
    return redirectDisposition;
  }

  @override
  Future<void> steer(String runtimeSessionId, String text) async {
    calls.add('steer:$text');
  }

  @override
  Future<void> interrupt(String runtimeSessionId) async {
    calls.add('interrupt');
    scheduleMicrotask(() => emit('message.complete', {'text': 'parado'}));
  }

  @override
  Future<void> resolveApproval(
    String runtimeSessionId,
    String choice, {
    bool resolveAll = false,
    String? requestId,
  }) async {}
  @override
  Future<void> close() => controller.close();
}

/// El gateway de Hermes corre un turno en este chat (la vuelta de un hilo de
/// trabajo) mientras [ownerBusy]: cada envío con imagen recibe el 4090
/// SESSION_OWNER_BUSY de RT-37 y `session.active_list` lo da por ocupado.
class _OwnerTurnGateway extends _L1Gateway
    implements HermesDesktopSessionActivityGateway {
  _OwnerTurnGateway(this.storedSessionId);

  final String storedSessionId;
  bool ownerBusy = false;

  /// A roster that says idle while the owner still refuses.
  bool rosterSaysIdle = false;
  var rosterReads = 0;

  @override
  void _refuseIfAsked() {
    if (!ownerBusy) return super._refuseIfAsked();
    staged.clear();
    throw const TuiGatewayRpcError(
      'prompt.submit',
      'The gateway is running a turn in this chat and an image cannot join '
          'its queue, so it was removed from this message.',
      code: 4090,
      data: {'reason': 'SESSION_OWNER_BUSY'},
    );
  }

  @override
  DesktopGatewayCapabilityState capabilityState(
    DesktopGatewayCapability capability,
  ) => DesktopGatewayCapabilityState.supported;

  @override
  Future<DesktopSessionSnapshot> activateSession(
    String runtimeSessionId, {
    required String storedSessionId,
  }) => throw UnimplementedError();

  @override
  Future<DesktopActiveSessionList> listActiveSessions({
    String currentRuntimeSessionId = '',
  }) async {
    rosterReads++;
    calls.add('roster:${ownerBusy ? 'busy' : 'idle'}');
    return DesktopActiveSessionList(
      sessions: [
        DesktopActiveSession(
          runtimeSessionId: _runtime,
          storedSessionId: storedSessionId,
          status: ownerBusy && !rosterSaysIdle ? 'running' : 'idle',
        ),
      ],
    );
  }
}

class _MemoryOutbox implements TurnOutboxPersistence {
  final deletes = <String>[];
  bool failDelete = false;

  @override
  Future<void> save(PreparedTurn turn) async {}

  @override
  Future<void> delete(PreparedTurn turn) async {
    if (failDelete) throw StateError('delete unavailable');
    deletes.add(turn.clientTurnId);
  }
}

/// La cola vista por la UI, con su orden: «[orden]texto(+adjuntos)».
String _queue(ActiveChat chat) => chat.queuedEntries
    .map(
      (entry) =>
          '[${entry.queueOrder}]${entry.text}'
          '${entry.attachments.isEmpty ? '' : '+${entry.attachments.length}'}'
          '${entry.serverAccepted ? '(acked)' : ''}'
          '${entry.blocked ? '(blocked)' : ''}'
          '${entry.deliveryUnknown ? '(unknown)' : ''}',
    )
    .join(' ');

class _Harness {
  _Harness(String id, {_L1Gateway? gateway})
    : gateway = gateway ?? _L1Gateway() {
    chat = ActiveChat(
      compressionRestoreStore: testCompressionRestoreStore(),
      connection: _connection(id),
      sessionId: 'session-$id',
      sessionTitle: 'L1',
      notifications: null,
      onTerminal: () {},
      desktopGateway: this.gateway,
      initialStoredSessionId: 'session-$id',
      onEvent: (event) {
        if (event == ActiveChatEvent.queueChanged) {
          trace.add('queueChanged ${_queue(chat)}');
        }
      },
    );
  }

  final _L1Gateway gateway;
  late final ActiveChat chat;
  final store = _MemoryOutbox();
  final trace = <String>[];

  String get why =>
      '\ncalls: ${gateway.calls}\ndelivered: ${gateway.delivered}\n'
      'cola: ${_queue(chat)}\ntraza:\n  ${trace.join('\n  ')}';

  Future<void> startLiveTurn() async {
    expect(
      await chat.send(fullText: 'turno vivo', model: 'm', history: const []),
      isTrue,
    );
    expect(chat.isStreaming, isTrue);
  }

  Future<void> completeLiveTurn([String text = 'hecho']) async {
    gateway.emit('message.complete', {'text': text});
    await settle();
  }

  Future<void> settle([int ms = 1500]) async {
    for (var waited = 0; waited < ms; waited += 20) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  ActiveTurnDelivery prepared(
    String id,
    String text, {
    List<AttachmentDraft> attachments = const [],
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    return ActiveTurnDelivery(
      prepared: PreparedTurn(
        connectionId: chat.connection.id,
        sessionId: chat.sessionId,
        clientTurnId: id,
        createdAtMs: now,
        updatedAtMs: now,
        text: text,
        fullText: text,
        desktopText: text,
        attachments: attachments,
        model: 'm',
        profile: '',
        queued: true,
      ),
      store: store,
    );
  }

  void dispose() {
    chat.dispose();
    unawaited(gateway.close());
  }
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('l1-colas-'));
  tearDown(() => tmp.deleteSync(recursive: true));

  AttachmentDraft image(String name) {
    final file = File('${tmp.path}/$name')..writeAsBytesSync([1, 2, 3]);
    return AttachmentDraft(
      localId: 'local-$name',
      type: AttachmentType.image,
      name: name,
      mimeType: 'image/jpeg',
      sizeBytes: 3,
      localPath: file.path,
    );
  }

  test('texto+imagen en cola: si el servidor descarta la imagen al rechazar '
      'el envío, el reintento la vuelve a subir y el mensaje sale con ella', () async {
    final h = _Harness('l1-image');
    addTearDown(h.dispose);
    await h.startLiveTurn();
    expect(
      await h.chat.enqueuePreparedTurn(
        h.prepared('img-turn', 'mira esto', attachments: [image('foto.jpg')]),
      ),
      isTrue,
    );
    // The gateway runs a turn in this chat (a work-thread wake): the image
    // cannot join its FIFO, so Hermes drops it and refuses the submit.
    h.gateway.queuedSubmitErrors.add(
      const TuiGatewayRpcError(
        'prompt.submit',
        'The gateway is running a turn in this chat and an image cannot '
            'join its queue, so it was removed from this message.',
        code: 4090,
        data: {'reason': 'SESSION_OWNER_BUSY'},
      ),
    );
    await h.completeLiveTurn();
    // Without any tap: the queue alone sends it again, with its image.
    expect(
      h.gateway.delivered.where((sent) => sent.startsWith('mira esto')),
      ['mira esto +img-2'],
      reason: 'el mensaje con imagen salió sin ella o no salió${h.why}',
    );
    expect(h.chat.queuedEntries, isEmpty, reason: h.why);
  });

  test('steer de un encolado aceptado: la fila sale de la cola y el texto no '
      'se envía otra vez al acabar el turno', () async {
    final h = _Harness('l1-steer');
    addTearDown(h.dispose);
    await h.startLiveTurn();
    expect(
      await h.chat.enqueuePreparedTurn(h.prepared('steer-turn', 'corrige')),
      isTrue,
    );
    final id = h.chat.queuedEntries.single.id;
    expect(
      await h.chat.steerQueuedTurnWithOutcome(id),
      QueuedSteerOutcome.accepted,
      reason: h.why,
    );
    expect(h.chat.queuedEntries, isEmpty, reason: h.why);
    await h.completeLiveTurn();
    expect(
      h.gateway.calls.where((call) => call.endsWith('corrige')),
      ['redirect:corrige'],
      reason: 'el steer aceptado volvió a salir por la cola${h.why}',
    );
    expect(h.chat.queuedEntries, isEmpty, reason: h.why);
  });

  test('steer de un encolado aceptado aunque la outbox no pueda borrarlo: la '
      'fila no se queda pintada', () async {
    final h = _Harness('l1-steer-store');
    addTearDown(h.dispose);
    await h.startLiveTurn();
    expect(
      await h.chat.enqueuePreparedTurn(h.prepared('steer-turn', 'corrige')),
      isTrue,
    );
    h.store.failDelete = true;
    final outcome = await h.chat.steerQueuedTurnWithOutcome(
      h.chat.queuedEntries.single.id,
    );
    expect(
      h.gateway.calls.where((call) => call.startsWith('redirect:')),
      ['redirect:corrige'],
    );
    expect(
      h.chat.queuedEntries,
      isEmpty,
      reason: 'el servidor aceptó el steer ($outcome)${h.why}',
    );
    await h.completeLiveTurn();
    expect(
      h.gateway.calls.where((call) => call.endsWith('corrige')),
      ['redirect:corrige'],
      reason: h.why,
    );
  });

  test('dos encolados: salen una vez cada uno, en orden, y la cola queda '
      'vacía', () async {
    final h = _Harness('l1-two');
    addTearDown(h.dispose);
    await h.startLiveTurn();
    expect(await h.chat.enqueuePreparedTurn(h.prepared('a', 'uno')), isTrue);
    expect(
      await h.chat.enqueuePreparedTurn(
        h.prepared('b', 'dos', attachments: [image('b.jpg')]),
      ),
      isTrue,
    );
    await h.completeLiveTurn('vivo hecho');
    await h.completeLiveTurn('uno hecho');
    await h.completeLiveTurn('dos hecho');
    expect(
      h.gateway.delivered,
      ['turno vivo', 'uno', 'dos +img-1'],
      reason: h.why,
    );
    expect(h.chat.queuedEntries, isEmpty, reason: h.why);
  });

  test('reconexión con la cola llena: tras volver el socket cada encolado '
      'sale una vez y la cola queda vacía', () async {
    final h = _Harness('l1-reconnect');
    addTearDown(h.dispose);
    await h.startLiveTurn();
    expect(await h.chat.enqueuePreparedTurn(h.prepared('a', 'uno')), isTrue);
    expect(
      await h.chat.enqueuePreparedTurn(
        h.prepared('b', 'dos', attachments: [image('r.jpg')]),
      ),
      isTrue,
    );
    h.gateway
      ..emit('gateway.disconnected')
      ..emit('gateway.ready');
    await h.settle(300);
    await h.completeLiveTurn('vivo hecho');
    await h.completeLiveTurn('uno hecho');
    await h.completeLiveTurn('dos hecho');
    expect(
      h.gateway.delivered,
      ['turno vivo', 'uno', 'dos +img-1'],
      reason: h.why,
    );
    expect(h.chat.queuedEntries, isEmpty, reason: h.why);
  });

  test('enviar ahora un encolado durante un turno («Añadido mientras…») que '
      'el servidor rechaza tres veces: una sola fila, no una por intento', () async {
    final h = _Harness('l1-steer-retries');
    addTearDown(h.dispose);
    await h.startLiveTurn();
    expect(
      await h.chat.enqueuePreparedTurn(h.prepared('now', 'hazlo ya')),
      isTrue,
    );
    const busy = TuiGatewayRpcError(
      'prompt.submit',
      'Hermes reached the configured active-session limit.',
      code: 4090,
      data: {'reason': 'MAX_CONCURRENT_SESSIONS'},
    );
    h.gateway.queuedSubmitErrors.addAll([busy, busy, busy]);
    final id = h.chat.queuedEntries.single.id;
    await h.chat.sendQueuedNow(id);
    await h.settle(4000);
    for (var tap = 0; tap < 3 && h.chat.queuedEntries.isNotEmpty; tap++) {
      await h.chat.sendQueuedNow(h.chat.queuedEntries.single.id);
      await h.settle(2000);
    }
    final rows = h.chat.messages
        .where((row) => row['role'] == 'user' && row['content'] == 'hazlo ya')
        .map((row) => row['_steer'] == true ? 'steer' : 'user')
        .toList();
    expect(
      h.gateway.delivered.where((sent) => sent == 'hazlo ya'),
      hasLength(1),
      reason: h.why,
    );
    final timeline = h.chat.messages.reversed
        .map(
          (row) =>
              '${row['role']}${row['_optimistic'] == true ? '(o)' : ''}'
              '${row['_clientTurnId'] == null ? '' : '#${row['_clientTurnId']}'}'
              ':${row['content']}',
        )
        .join(' | ');
    expect(rows, hasLength(1), reason: 'filas $rows\n$timeline${h.why}');
    expect(h.chat.queuedEntries, isEmpty, reason: h.why);
  });

  test('el gateway ocupa el chat más que la escalera de reintentos: el '
      'encolado con imagen espera a que acabe y sale solo, con su imagen', () async {
    final gateway = _OwnerTurnGateway('session-l1-owner')..ownerBusy = true;
    final h = _Harness('l1-owner', gateway: gateway);
    addTearDown(h.dispose);
    await h.startLiveTurn();
    expect(
      await h.chat.enqueuePreparedTurn(
        h.prepared('owner-turn', 'mira esto', attachments: [image('o.jpg')]),
      ),
      isTrue,
    );
    await h.completeLiveTurn();
    // The work thread keeps the chat busy far longer than 400+800+1600 ms.
    await h.settle(6000);
    final refusedWhileBusy = gateway.calls
        .where((call) => call == 'queued:mira esto')
        .length;
    expect(h.chat.queuedEntries, hasLength(1), reason: h.why);
    // It ends. Nobody taps «Enviar ahora».
    gateway.ownerBusy = false;
    await h.settle(17000);
    expect(
      h.gateway.delivered.where((sent) => sent.startsWith('mira esto')),
      hasLength(1),
      reason:
          'no salió solo al quedar libre el chat ($refusedWhileBusy envíos '
          'rechazados mientras estaba ocupado)${h.why}',
    );
    expect(
      h.gateway.delivered.lastWhere((sent) => sent.startsWith('mira esto')),
      startsWith('mira esto +img-'),
      reason: h.why,
    );
    expect(h.chat.queuedEntries, isEmpty, reason: h.why);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('un encolado rechazado que sigue en la cola no deja también su burbuja '
      'en el chat: la fila de la cola es su única copia', () async {
    final h = _Harness('l1-single');
    addTearDown(h.dispose);
    await h.startLiveTurn();
    expect(
      await h.chat.enqueuePreparedTurn(h.prepared('copy', 'sigue en cola')),
      isTrue,
    );
    const busy = TuiGatewayRpcError(
      'prompt.submit',
      'Hermes reached the configured active-session limit.',
      code: 4090,
      data: {'reason': 'MAX_CONCURRENT_SESSIONS'},
    );
    h.gateway.queuedSubmitErrors.addAll([busy, busy, busy, busy]);
    await h.completeLiveTurn();
    await h.settle(4000);
    expect(h.chat.queuedEntries, hasLength(1), reason: h.why);
    final bubbles = h.chat.messages
        .where(
          (row) => row['role'] == 'user' && row['content'] == 'sigue en cola',
        )
        .length;
    expect(
      bubbles,
      0,
      reason: 'el chat lo pinta como enviado mientras sigue en cola${h.why}',
    );
    // The card that says why it waits stays: the last attempt's, only one.
    expect(
      h.chat.messages.where((row) => row['role'] == 'assistant_error'),
      hasLength(1),
      reason: h.why,
    );
  });

  // Revisión de L1 (coordinador): la tarjeta que deja un intento rechazado
  // (marcada `_refusedQueuedAttempt`) pertenece a esa entrada de la cola. Si la
  // entrada se borra o sale como steer, la tarjeta ya no explica nada.
  Future<_Harness> refusedAndExhausted(String id) async {
    final h = _Harness(id);
    await h.startLiveTurn();
    expect(
      await h.chat.enqueuePreparedTurn(h.prepared('card', 'tarjeta')),
      isTrue,
    );
    const busy = TuiGatewayRpcError(
      'prompt.submit',
      'Hermes reached the configured active-session limit.',
      code: 4090,
      data: {'reason': 'MAX_CONCURRENT_SESSIONS'},
    );
    h.gateway.queuedSubmitErrors.addAll([busy, busy, busy, busy]);
    await h.completeLiveTurn();
    await h.settle(4000);
    expect(h.chat.queuedEntries, hasLength(1), reason: h.why);
    expect(
      h.chat.messages.where((row) => row['role'] == 'assistant_error'),
      hasLength(1),
      reason: h.why,
    );
    return h;
  }

  int cards(_Harness h) =>
      h.chat.messages.where((row) => row['role'] == 'assistant_error').length;

  test('borrar un encolado rechazado retira la tarjeta de su último intento',
      () async {
    final h = await refusedAndExhausted('l1-card-delete');
    addTearDown(h.dispose);
    expect(await h.chat.cancelQueuedTurn('card'), isTrue, reason: h.why);
    expect(h.chat.queuedEntries, isEmpty, reason: h.why);
    expect(
      cards(h),
      0,
      reason: 'la tarjeta quedó huérfana tras borrar el encolado${h.why}',
    );
  });

  test('un encolado rechazado que sale como steer retira la tarjeta de su '
      'último intento', () async {
    final h = await refusedAndExhausted('l1-card-steer');
    addTearDown(h.dispose);
    // Another turn runs; the queued entry is steered into it.
    expect(
      await h.chat.send(fullText: 'otro turno', model: 'm', history: const []),
      isTrue,
    );
    expect(
      await h.chat.steerQueuedTurnWithOutcome('prepared:card'),
      QueuedSteerOutcome.accepted,
      reason: h.why,
    );
    expect(h.chat.queuedEntries, isEmpty, reason: h.why);
    expect(
      cards(h),
      0,
      reason: 'la tarjeta quedó huérfana tras el steer del encolado${h.why}',
    );
  });

  test('un roster que dice idle mientras el gateway sigue rechazando no '
      'convierte la espera en un envío por segundo', () async {
    final gateway = _OwnerTurnGateway('session-l1-idle-roster')
      ..ownerBusy = true
      ..rosterSaysIdle = true;
    final h = _Harness('l1-idle-roster', gateway: gateway);
    addTearDown(h.dispose);
    await h.startLiveTurn();
    expect(
      await h.chat.enqueuePreparedTurn(
        h.prepared('idle-roster', 'mira esto', attachments: [image('i.jpg')]),
      ),
      isTrue,
    );
    await h.completeLiveTurn();
    // Fixed 20 s window from the first refusal. With the pace kept (1, 2, 4,
    // 8 s, then 15 s) the head is tried 5 times; reset on every release it
    // would be tried about once per second.
    await h.settle(20000);
    final sends = gateway.calls.where((call) => call == 'queued:mira esto');
    expect(
      sends.length,
      lessThanOrEqualTo(6),
      reason: '${sends.length} envíos en 20 s${h.why}',
    );
    expect(h.chat.queuedEntries, hasLength(1), reason: h.why);
  }, timeout: const Timeout(Duration(seconds: 60)));
}
