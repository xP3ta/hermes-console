import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/desktop_compression_outcome.dart';
import 'package:hermes_android/core/models/desktop_session_snapshot.dart';
import 'package:hermes_android/core/models/prepared_turn.dart';
import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';
import 'package:hermes_android/core/services/turn_outbox_store.dart';

import 'support/in_memory_compression_restore_storage.dart';

SavedConnection _connection(String id) => SavedConnection(
  id: id,
  label: 'Prompt failure test',
  host: 'hermes.local',
  port: 8642,
  apiKey: 'test-key',
);

ActiveChat _chat(String id, {required HermesDesktopGateway gateway}) =>
    ActiveChat(
      compressionRestoreStore: testCompressionRestoreStore(),
      connection: _connection(id),
      sessionId: 'session-$id',
      sessionTitle: 'xPeta',
      notifications: null,
      onTerminal: () {},
      desktopGateway: gateway,
      initialStoredSessionId: 'session-$id',
    )..state = ChatPipelineState.idle;

class _MemoryOutbox implements TurnOutboxPersistence {
  @override
  Future<void> save(PreparedTurn turn) async {}

  @override
  Future<void> delete(PreparedTurn turn) async {}
}

class _BusySteerGateway
    implements
        HermesDesktopGateway,
        HermesDesktopRedirectGateway,
        HermesDesktopSessionLifecycleGateway {
  final StreamController<TuiGatewayEvent> controller =
      StreamController<TuiGatewayEvent>.broadcast();
  final List<String> redirects = [];
  final List<String> interrupts = [];
  final List<String> submissions = [];
  DesktopRedirectDisposition redirectDisposition =
      DesktopRedirectDisposition.rejected;
  Object? redirectError;
  Object? nextSubmitError;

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
    runtimeSessionId: 'runtime-xpeta',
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
    runtimeSessionId: 'runtime-xpeta',
    storedSessionId: storedSessionId,
    created: false,
  );

  @override
  Future<DesktopSessionSnapshot> createForFirstSubmit({
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) async => DesktopSessionSnapshot(
    runtimeSessionId: 'runtime-xpeta',
    storedSessionId: 'session-created',
    created: true,
  );

  @override
  Future<void> submitPrompt(String runtimeSessionId, String text) async {
    submissions.add(text);
    final error = nextSubmitError;
    if (error != null) {
      nextSubmitError = null;
      throw error;
    }
  }

  @override
  Future<DesktopRedirectDisposition> redirect(
    String runtimeSessionId,
    String text,
  ) async {
    redirects.add(text);
    final error = redirectError;
    if (error != null) throw error;
    return redirectDisposition;
  }

  @override
  Future<void> steer(String runtimeSessionId, String text) async {}

  @override
  Future<void> interrupt(String runtimeSessionId) async {
    interrupts.add(runtimeSessionId);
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

void main() {
  group('activeChatPromptFailureUiMessage — busy / closing turn classification', () {
    const busyEs =
        'Hermes está ocupado (por ejemplo, compactando la conversación). '
        'Tu mensaje sigue en el composer: inténtalo en un momento.';
    const busyEn =
        'Hermes is busy (for example, compacting this conversation). '
        'Your message is still in the composer; try again in a moment.';
    const sendFailedEs = 'No se pudo enviar el mensaje. Inténtalo de nuevo.';

    test('prompt.submit 4009 with structured reason maps to busy, not send failed', () {
      const errorWithReason = TuiGatewayRpcError(
        'prompt.submit',
        'session busy',
        code: 4009,
        data: {'reason': 'session_busy'},
      );
      const settlingError = TuiGatewayRpcError(
        'prompt.submit',
        'session disconnect interrupt settling',
        code: 4009,
        data: {'reason': 'disconnect_settling'},
      );

      expect(
        activeChatPromptFailureUiMessage(errorWithReason, languageCode: 'es'),
        busyEs,
      );
      expect(
        activeChatPromptFailureUiMessage(errorWithReason, languageCode: 'en'),
        busyEn,
      );
      expect(
        activeChatPromptFailureUiMessage(settlingError, languageCode: 'es'),
        busyEs,
      );
      expect(
        activeChatPromptFailureUiMessage(errorWithReason, languageCode: 'es'),
        isNot(sendFailedEs),
      );
    });

    test('canonical prompt.submit 4001 with reason session_busy maps to busy', () {
      const canonicalBusy = TuiGatewayRpcError(
        'prompt.submit',
        'session busy',
        code: 4001,
        data: {'reason': 'session_busy'},
      );

      expect(
        activeChatPromptFailureUiMessage(canonicalBusy, languageCode: 'es'),
        busyEs,
      );
      expect(
        activeChatPromptFailureUiMessage(canonicalBusy, languageCode: 'en'),
        busyEn,
      );
    });

    test(
      'steer/interrupt fallback hitting prompt.submit 4001 session_busy paints busy card instead of send-failed',
      () async {
        final gateway = _BusySteerGateway();
        final chat = _chat('steer-busy-card', gateway: gateway);
        addTearDown(chat.dispose);
        addTearDown(gateway.close);

        expect(
          await chat.send(
            fullText: 'primer turno en marcha',
            model: 'hermes-agent',
            history: const [],
          ),
          isTrue,
        );
        expect(chat.isStreaming, isTrue);

        final now = DateTime.now().millisecondsSinceEpoch;
        final prepared = PreparedTurn(
          connectionId: 'steer-busy-card',
          sessionId: 'session-steer-busy-card',
          clientTurnId: 'steer-turn-busy-1',
          createdAtMs: now,
          updatedAtMs: now,
          text: 'interrumpe y haz esto',
          fullText: 'interrumpe y haz esto',
          desktopText: 'interrumpe y haz esto',
          attachments: const [],
          model: 'hermes-agent',
          profile: '',
          state: PreparedTurnState.prepared,
          queued: true,
        );
        final delivery = ActiveTurnDelivery(
          prepared: prepared,
          store: _MemoryOutbox(),
        );

        // 1. Live interrupt-redirect is rejected (e.g. turn already closing).
        final disposition = await chat.redirectPreparedComposerTurn(delivery);
        expect(disposition, DesktopRedirectDisposition.rejected);

        // 2. Fallback enqueues and calls sendQueuedNow, which interrupts and
        //    drains into prompt.submit; server rejects as busy (canonical 4001
        //    reason=session_busy).
        gateway.nextSubmitError = const TuiGatewayRpcError(
          'prompt.submit',
          'session busy',
          code: 4001,
          data: {'reason': 'session_busy'},
        );
        expect(await chat.enqueuePreparedTurn(delivery), isTrue);
        await chat.sendQueuedNow(
          'prepared:${prepared.clientTurnId}',
          queueIfInterruptUnsupported: true,
        );

        final errorBubble = chat.messages.firstWhere(
          (row) => row['role'] == 'assistant_error',
        );
        expect(errorBubble['content'], busyEs);
        expect(errorBubble['content'], isNot(sendFailedEs));
      },
    );
  });

  group('activeChatPromptFailureDiagnostic — debug instrumentation', () {
    test('formats RPC method, code, reason, runtimeType, and mode without leaking message', () {
      const rpcError = TuiGatewayRpcError(
        'prompt.submit',
        'secret user prompt or path /home/alice/secret',
        code: 4001,
        data: {'reason': 'session_not_hydrated'},
        origin: CompressionFailureOrigin.localPreflight,
      );

      final steerLine = activeChatPromptFailureDiagnostic(
        rpcError,
        steer: true,
        queued: true,
        submissionAttempted: true,
      );
      expect(steerLine, contains('[active-chat] prompt_failure_card'));
      expect(steerLine, contains('mode=steer'));
      expect(steerLine, contains('queued=true'));
      expect(steerLine, contains('submitted=true'));
      expect(steerLine, contains('card=send_failed'));
      expect(steerLine, contains('method=prompt.submit'));
      expect(steerLine, contains('code=4001'));
      expect(steerLine, contains('reason=session_not_hydrated'));
      expect(steerLine, contains('type=TuiGatewayRpcError'));
      expect(steerLine, contains('origin=localPreflight'));
      expect(steerLine, isNot(contains('secret')));
      expect(steerLine, isNot(contains('/home/alice')));

      final nonRpcLine = activeChatPromptFailureDiagnostic(
        StateError('private socket detail'),
        steer: false,
      );
      expect(nonRpcLine, contains('mode=normal'));
      expect(nonRpcLine, contains('card=send_failed'));
      expect(nonRpcLine, contains('method=none'));
      expect(nonRpcLine, contains('code=none'));
      expect(nonRpcLine, contains('reason=none'));
      expect(nonRpcLine, contains('type=StateError'));
      expect(nonRpcLine, isNot(contains('private socket detail')));
    });

    test('normal send failure emits prompt_failure_card log with mode=normal in debug', () async {
      final logs = <String>[];
      final originalDebugPrint = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message != null) logs.add(message);
      };
      addTearDown(() => debugPrint = originalDebugPrint);

      final gateway = _BusySteerGateway()
        ..nextSubmitError = const TuiGatewayRpcError(
          'prompt.submit',
          'unclassified refusal',
          code: 5001,
          data: {'reason': 'custom_refusal'},
        );
      final chat = _chat('diag-normal', gateway: gateway);
      addTearDown(chat.dispose);
      addTearDown(gateway.close);

      expect(
        await chat.send(
          fullText: 'hola normal',
          model: 'hermes-agent',
          history: const [],
        ),
        isFalse,
      );

      final diag = logs.where((line) => line.contains('prompt_failure_card'));
      expect(diag, hasLength(1));
      expect(diag.single, contains('mode=normal'));
      expect(diag.single, contains('queued=false'));
      expect(diag.single, contains('card=send_failed'));
      expect(diag.single, contains('method=prompt.submit'));
      expect(diag.single, contains('code=5001'));
      expect(diag.single, contains('reason=custom_refusal'));
      expect(diag.single, contains('type=TuiGatewayRpcError'));
    });

    test('steer/interrupt send failure emits prompt_failure_card log with mode=steer in debug', () async {
      final logs = <String>[];
      final originalDebugPrint = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message != null) logs.add(message);
      };
      addTearDown(() => debugPrint = originalDebugPrint);

      final gateway = _BusySteerGateway();
      final chat = _chat('diag-steer', gateway: gateway);
      addTearDown(chat.dispose);
      addTearDown(gateway.close);

      expect(
        await chat.send(
          fullText: 'turno en marcha',
          model: 'hermes-agent',
          history: const [],
        ),
        isTrue,
      );

      final now = DateTime.now().millisecondsSinceEpoch;
      final prepared = PreparedTurn(
        connectionId: 'diag-steer',
        sessionId: 'session-diag-steer',
        clientTurnId: 'steer-diag-1',
        createdAtMs: now,
        updatedAtMs: now,
        text: 'cambia el rumbo',
        fullText: 'cambia el rumbo',
        desktopText: 'cambia el rumbo',
        attachments: const [],
        model: 'hermes-agent',
        profile: '',
        state: PreparedTurnState.prepared,
        queued: true,
      );
      final delivery = ActiveTurnDelivery(
        prepared: prepared,
        store: _MemoryOutbox(),
      );

      expect(
        await chat.redirectPreparedComposerTurn(delivery),
        DesktopRedirectDisposition.rejected,
      );
      gateway.nextSubmitError = const TuiGatewayRpcError(
        'prompt.submit',
        'unclassified refusal',
        code: 4001,
        data: {'reason': 'stale_generation'},
      );
      expect(await chat.enqueuePreparedTurn(delivery), isTrue);
      await chat.sendQueuedNow(
        'prepared:${prepared.clientTurnId}',
        queueIfInterruptUnsupported: true,
      );

      final diag = logs.where((line) => line.contains('prompt_failure_card'));
      expect(diag, hasLength(1));
      expect(diag.single, contains('mode=steer'));
      expect(diag.single, contains('queued=true'));
      expect(diag.single, contains('card=send_failed'));
      expect(diag.single, contains('method=prompt.submit'));
      expect(diag.single, contains('code=4001'));
      expect(diag.single, contains('reason=stale_generation'));
      expect(diag.single, contains('type=TuiGatewayRpcError'));
    });

    test('non-RPC exception on normal send logs runtimeType with method/code/reason=none', () async {
      final logs = <String>[];
      final originalDebugPrint = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message != null) logs.add(message);
      };
      addTearDown(() => debugPrint = originalDebugPrint);

      final gateway = _BusySteerGateway()
        ..nextSubmitError = StateError('boom');
      final chat = _chat('diag-nonrpc', gateway: gateway);
      addTearDown(chat.dispose);
      addTearDown(gateway.close);

      expect(
        await chat.send(
          fullText: 'hola excepcion',
          model: 'hermes-agent',
          history: const [],
        ),
        isFalse,
      );

      final diag = logs.where((line) => line.contains('prompt_failure_card'));
      expect(diag, hasLength(1));
      expect(diag.single, contains('mode=normal'));
      expect(diag.single, contains('card=send_failed'));
      expect(diag.single, contains('method=none'));
      expect(diag.single, contains('code=none'));
      expect(diag.single, contains('reason=none'));
      expect(diag.single, contains('type=StateError'));
      expect(diag.single, isNot(contains('boom')));
    });
  });
}
