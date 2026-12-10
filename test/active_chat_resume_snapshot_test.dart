import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/command_descriptor.dart';
import 'package:hermes_android/core/models/core_read.dart';
import 'package:hermes_android/core/models/desktop_active_session.dart';
import 'package:hermes_android/core/models/desktop_compression_result.dart';
import 'package:hermes_android/core/models/desktop_context_breakdown.dart';
import 'package:hermes_android/core/models/desktop_session_snapshot.dart';
import 'package:hermes_android/core/models/interactive_prompt.dart';
import 'package:hermes_android/core/models/prepared_turn.dart';
import 'package:hermes_android/core/models/session_activity.dart';
import 'package:hermes_android/core/models/subagent_activity.dart';
import 'package:hermes_android/core/screens/chat_render_projection.dart';
import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/services/compression_restore_store.dart';
import 'package:hermes_android/core/services/desktop_gateway_capabilities.dart';
import 'package:hermes_android/core/services/session_reconciler.dart';
import 'package:hermes_android/core/services/subagent_transcript_projection.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';
import 'package:hermes_android/core/services/turn_outbox_store.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/test_api_client.dart';

class _MergeOutbox implements TurnOutboxPersistence {
  final Map<String, PreparedTurn> pending = {};
  @override
  Future<void> save(PreparedTurn turn) async {
    pending[turn.clientTurnId] = turn;
  }
  @override
  Future<void> delete(PreparedTurn turn) async {
    pending.remove(turn.clientTurnId);
  }
}

class _MemoryCompressionFenceStorage implements CompressionRestoreStorage {
  String? value;
  int readCalls = 0;
  Completer<void>? firstReadGate;
  int? gatedReadCall;
  Completer<void>? readEntered;
  Completer<void>? readGate;
  int writeCalls = 0;
  Completer<void>? writeGate;
  Completer<void>? writeEntered;
  Set<int> failingWrites = <int>{};
  Object? readError;
  bool failAfterWrite = false;
  void Function()? onRead;

  @override
  Future<String?> read() async {
    readCalls += 1;
    onRead?.call();
    if (readError case final error?) throw error;
    if (readCalls == gatedReadCall) {
      if (readEntered?.isCompleted == false) readEntered!.complete();
      await readGate?.future;
    }
    if (readCalls == 1) await firstReadGate?.future;
    return value;
  }

  @override
  Future<void> write(String value) async {
    writeCalls += 1;
    if (writeEntered?.isCompleted == false) writeEntered!.complete();
    await writeGate?.future;
    if (failingWrites.contains(writeCalls)) {
      throw StateError('secure write unavailable');
    }
    this.value = value;
    if (failAfterWrite) throw StateError('uncertain write');
  }
}

class _SnapshotGateway
    implements
        HermesDesktopGateway,
        HermesDesktopSessionLifecycleGateway,
        HermesDesktopSessionActivityGateway,
        HermesDesktopCommandGateway,
        HermesDesktopContextUsageGateway,
        HermesDesktopRedirectGateway {
  final StreamController<TuiGatewayEvent> _events =
      StreamController<TuiGatewayEvent>.broadcast();
  DesktopSessionSnapshot? snapshot;
  DesktopSessionSnapshot? omittedSnapshot;
  DesktopSessionSnapshot? deferredSnapshot;
  DesktopActiveSessionList? activeSessionList;
  Object? resumeExistingError;
  Completer<DesktopSessionSnapshot>? resumeGate;
  Completer<void>? resumeEntered;
  final List<Completer<DesktopSessionSnapshot>> resumeGates = [];
  DesktopSessionSnapshot? createSnapshot;
  int resumeExistingCalls = 0;
  int resumeLegacyCalls = 0;
  int createCalls = 0;
  bool activitySupported = false;
  int activateCalls = 0;
  int listActiveCalls = 0;
  int slashExecCalls = 0;
  int commandDispatchCalls = 0;
  int submitPromptCalls = 0;
  int steerCalls = 0;
  Future<void> Function()? onRedirect;
  DesktopRedirectDisposition redirectDisposition = DesktopRedirectDisposition.redirected;
  int contextBreakdownCalls = 0;
  String? slashRuntimeId;
  String? slashCommand;
  Object? slashError;
  Object? commandDispatchError;
  DesktopSessionSnapshot? snapshotAfterCommand;
  Completer<DesktopCommandRpcResult>? compressionGate;
  String? lastResumeProfile;
  bool? lastResumeOmitMessages;
  bool? lastResumeDeferHistory;
  String? lastCreateProfile;

  @override
  Stream<TuiGatewayEvent> get events => _events.stream;

  @override
  bool get isConnected => true;

  @override
  Future<void> connect() async {}

  @override
  Future<DesktopSessionSnapshot> resumeExisting(
    String storedSessionId, {
    String profile = '',
    bool omitMessages = false,
    bool deferHistory = false,
  }) async {
    resumeExistingCalls++;
    if (resumeEntered?.isCompleted == false) resumeEntered!.complete();
    lastResumeProfile = profile;
    lastResumeOmitMessages = omitMessages;
    lastResumeDeferHistory = deferHistory;
    if (resumeExistingError case final error?) throw error;
    if (resumeGates.isNotEmpty) return resumeGates.removeAt(0).future;
    final gate = resumeGate;
    if (gate != null) return gate.future;
    if (deferHistory && deferredSnapshot != null) return deferredSnapshot!;
    if (omitMessages && omittedSnapshot != null) return omittedSnapshot!;
    return snapshot!;
  }

  @override
  Future<DesktopSessionSnapshot> createForFirstSubmit({
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) async {
    createCalls++;
    lastCreateProfile = profile;
    return createSnapshot ??
        (throw StateError('must not create while loading'));
  }

  @override
  Future<DesktopSessionBinding> resumeSession(
    String storedSessionId, {
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) async {
    resumeLegacyCalls++;
    throw StateError('legacy resume must not run while loading');
  }

  @override
  DesktopGatewayCapabilityState capabilityState(
    DesktopGatewayCapability capability,
  ) => activitySupported
      ? DesktopGatewayCapabilityState.supported
      : DesktopGatewayCapabilityState.unsupported;

  @override
  Future<DesktopSessionSnapshot> activateSession(
    String runtimeSessionId, {
    required String storedSessionId,
  }) async {
    activateCalls += 1;
    return snapshot!;
  }

  @override
  Future<DesktopActiveSessionList> listActiveSessions({
    String currentRuntimeSessionId = '',
  }) async {
    listActiveCalls += 1;
    final result = activeSessionList;
    if (result != null) return result;
    throw StateError('must not list active sessions while fenced');
  }

  @override
  Future<void> submitPrompt(String runtimeSessionId, String text) async {
    submitPromptCalls += 1;
  }

  @override
  Future<DesktopContextBreakdown> contextBreakdown(
    String runtimeSessionId,
  ) async {
    contextBreakdownCalls += 1;
    return const DesktopContextBreakdown(
      contextUsed: 42,
      contextMax: 100,
      contextPercent: 42,
    );
  }

  @override
  Future<DesktopCommandCatalog> commandsCatalog() async =>
      DesktopCommandCatalog.fromJson(const {'commands': <Object>[]});

  @override
  Future<SlashCompletionBatch> completeSlash(String text) async =>
      SlashCompletionBatch.fromJson(const {'items': <Object>[]}, input: text);

  @override
  Future<DesktopCommandRpcResult> slashExec(
    String runtimeSessionId,
    String command,
  ) async {
    slashExecCalls += 1;
    slashRuntimeId = runtimeSessionId;
    slashCommand = command;
    if (slashError case final error?) throw error;
    final gate = compressionGate;
    final result = gate == null
        ? const DesktopCommandRpcResult(
            kind: DesktopCommandDispatchKind.none,
            accepted: DesktopCommandAcceptance.accepted,
          )
        : await gate.future;
    final next = snapshotAfterCommand;
    if (next != null) snapshot = next;
    return result;
  }

  @override
  Future<DesktopCommandRpcResult> commandDispatch(
    String runtimeSessionId, {
    required String name,
    String arg = '',
  }) async {
    commandDispatchCalls += 1;
    if (commandDispatchError case final error?) throw error;
    return const DesktopCommandRpcResult(
      kind: DesktopCommandDispatchKind.none,
      accepted: DesktopCommandAcceptance.accepted,
    );
  }

  @override
  Future<void> steer(String runtimeSessionId, String text) async {
    steerCalls += 1;
  }

  @override
  Future<DesktopRedirectDisposition> redirect(
    String runtimeSessionId,
    String text,
  ) async {
    steerCalls++;
    await onRedirect?.call();
    return redirectDisposition;
  }

  @override
  Future<void> interrupt(String runtimeSessionId) async {}

  @override
  Future<void> resolveApproval(
    String runtimeSessionId,
    String choice, {
    bool resolveAll = false,
    String? requestId,
  }) async {}

  void emit(
    String type, [
    Map<String, dynamic> payload = const {},
    int? sequence,
    int? transportGeneration,
    Object? producerChannel,
  ]) {
    emitForRuntime(
      snapshot!.runtimeSessionId,
      type,
      payload,
      sequence,
      transportGeneration,
      producerChannel,
    );
  }

  void emitForRuntime(
    String runtimeId,
    String type, [
    Map<String, dynamic> payload = const {},
    int? sequence,
    int? transportGeneration,
    Object? producerChannel,
  ]) {
    _events.add(
      TuiGatewayEvent(
        type: type,
        sessionId: runtimeId,
        sequence: sequence,
        transportGeneration: transportGeneration,
        producerChannel: producerChannel,
        payload: payload,
      ),
    );
  }

  @override
  Future<void> close() async {
    await _events.close();
  }
}

/// Models Hermes `_handle_busy_submit` with server busy mode steer: a plain
/// submit that lands on a running turn becomes a correction of that turn;
/// a `queued` one waits for the next turn.
class _BusyServerGateway extends _SnapshotGateway
    implements HermesDesktopQueuedPromptGateway {
  final submits = <({String text, bool queued})>[];
  final corrections = <String>[];
  bool serverRunning = true;

  @override
  Future<void> submitPrompt(String runtimeSessionId, String text) async {
    submitPromptCalls += 1;
    submits.add((text: text, queued: false));
    if (serverRunning) corrections.add(text);
  }

  @override
  Future<void> submitQueuedPrompt(String runtimeSessionId, String text) async {
    submits.add((text: text, queued: true));
  }

  @override
  Future<DesktopTurnAck> submitQueuedPromptIdempotent(
    String runtimeSessionId,
    String text,
    String clientTurnId,
  ) => throw UnimplementedError();
}

class _NativeCompressionGateway extends _SnapshotGateway
    implements HermesDesktopCompressionGateway {
  int compressSessionCalls = 0;
  String? compressRuntimeId;
  String? compressFocusTopic;
  Object? compressError;
  Completer<DesktopCompressionResult>? nativeCompressionGate;
  Map<String, dynamic>? compressionWireResult;
  late DesktopCompressionResult compressionResult;
  final compressionEntered = Completer<void>();

  @override
  Future<DesktopCompressionResult> compressSession(
    String runtimeSessionId, {
    String focusTopic = '',
  }) async {
    compressSessionCalls += 1;
    if (!compressionEntered.isCompleted) compressionEntered.complete();
    compressRuntimeId = runtimeSessionId;
    compressFocusTopic = focusTopic;
    if (compressError case final error?) throw error;
    final wire = compressionWireResult;
    return nativeCompressionGate?.future ??
        (wire == null
            ? compressionResult
            : DesktopCompressionResult.fromJson(wire));
  }
}

class _ReplayProbeGateway extends _SnapshotGateway
    implements HermesDesktopCompressionStatusGateway {
  _ReplayProbeGateway(this.replay);

  Map<String, dynamic> Function() replay;
  final replayRuntimeIds = <String>[];

  @override
  Future<Map<String, dynamic>> compressionEventReplay(
    String runtimeSessionId,
  ) async {
    replayRuntimeIds.add(runtimeSessionId);
    return replay();
  }
}

SavedConnection _connection(String id, {bool readOnly = false}) =>
    SavedConnection(
      id: id,
      label: id,
      host: '127.0.0.1',
      port: 8642,
      apiKey: 'test-key',
      kind: InstanceKind.vps,
      readOnly: readOnly,
    );

/// `session.history` devuelve el almacén durable con `display_metadata`.
class _DurableHistorySnapshotGateway extends _SnapshotGateway
    implements HermesDesktopSessionHistoryGateway {
  _DurableHistorySnapshotGateway(this.rows, {this.historyLatency});

  final List<Map<String, dynamic>> Function() rows;
  final Duration? historyLatency;
  int historyCalls = 0;

  /// Número de lecturas siguientes que fallan por transporte.
  int failNextHistoryReads = 0;

  /// El servidor no soporta `session.history` (error RPC permanente).
  bool historyAlwaysUnsupported = false;

  @override
  Future<SessionMessagesPage> sessionHistory({
    required String sessionId,
    String? profile,
  }) async {
    historyCalls += 1;
    if (historyAlwaysUnsupported) {
      throw const TuiGatewayRpcError(
        'session.history',
        'Method not found',
        code: -32601,
      );
    }
    if (failNextHistoryReads > 0) {
      failNextHistoryReads -= 1;
      throw const TuiGatewayRpcError(
        'session.history',
        'Hermes Desktop connection lost',
        failureKind: TuiGatewayRpcFailureKind.connectionLost,
      );
    }
    final latency = historyLatency;
    if (latency != null) await Future<void>.delayed(latency);
    return SessionMessagesPage.fromRaw(
      rawMessages: rows(),
      pagination: null,
      paginationProvided: false,
    );
  }
}

DesktopSessionSnapshot _snapshot(Map<String, dynamic> json) =>
    DesktopSessionSnapshot.fromJson(
      json,
      requestedStoredSessionId: 'stored-chat',
      created: false,
      method: 'session.resume',
    );

DesktopSessionSnapshot _compressedSnapshot() => _snapshot({
  'session_id': 'runtime-compress',
  'session_key': 'stored-compressed',
  'info': {
    'stored_session_id': 'stored-compressed',
    'model': 'openai/gpt-5.5-codex',
    'usage': {'context_used': 3500, 'context_max': 200000},
  },
  'messages': [
    {'role': 'user', 'content': 'Resumen durable'},
    {'role': 'assistant', 'content': 'Contexto listo'},
  ],
});

DesktopCompressionResult _nativeCompressionResult() =>
    DesktopCompressionResult.fromJson({
      'status': 'compressed',
      'removed': 2,
      'before_messages': 4,
      'after_messages': 2,
      'before_tokens': 96022,
      'after_tokens': 4821,
      'summary': {
        'noop': false,
        'headline': 'Compressed: 4 → 2 messages',
        'token_line': 'Approx request size: ~96,022 → ~4,821 tokens',
      },
      'usage': {'context_used': 4821, 'context_max': 200000},
      'info': {
        'stored_session_id': 'stored-native-compressed',
        'model': 'openai/gpt-5.5-codex',
        'usage': {'context_used': 4821, 'context_max': 200000},
      },
      'messages': [
        {'role': 'user', 'content': 'Resumen nativo durable'},
        {'role': 'assistant', 'content': 'Contexto nativo listo'},
      ],
    });

DesktopCompressionResult _nativeAbortedCompressionResult() =>
    DesktopCompressionResult.fromJson({
      'status': 'aborted',
      'removed': 0,
      'before_messages': 4,
      'after_messages': 4,
      'before_tokens': 96022,
      'after_tokens': 96022,
      'summary': {
        'aborted': true,
        'headline': 'Compression aborted: authoritative transcript preserved',
      },
      'info': {'stored_session_id': 'stored-native-aborted'},
      'messages': [
        {'role': 'user', 'content': 'Resumen previo'},
        {'role': 'assistant', 'content': 'Estado abortado autoritativo'},
        {'role': 'user', 'content': 'Pregunta conservada'},
        {'role': 'assistant', 'content': 'Respuesta conservada'},
      ],
    });

DesktopCompressionResult _nativePendingCompressionResult() =>
    DesktopCompressionResult.fromJson({
      'status': 'pending',
      'turn_isolation': true,
      'message': 'compression still running in the background',
    });

DesktopCompressionResult _nativeLockHeldCompressionResult() =>
    DesktopCompressionResult.fromJson({
      'compressed': false,
      'lock_held': true,
      'message': 'private holder metadata must not reach Console',
    });

CompressionRestoreStore _lockHeldFenceStore(
  _MemoryCompressionFenceStorage storage,
  String attemptId,
) => CompressionRestoreStore(storage: storage);

_NativeCompressionGateway _lockHeldGateway(String runtimeId) =>
    _NativeCompressionGateway()
      ..snapshot = _snapshot({
        'session_id': runtimeId,
        'session_key': 'stored-chat',
        'messages': <Object>[],
      })
      ..compressionResult = _nativeLockHeldCompressionResult();

ActiveChat _chat(
  String id,
  _SnapshotGateway gateway, {
  http.Client? client,
  String? logicalSessionId,
  String sessionId = 'stored-chat',
  StoredSessionMessageLoader? storedMessageLoader,
  bool allowUnownedDesktopSnapshotForTesting = true,
  Duration compressionRestoreProbeInterval = const Duration(seconds: 5),
  List<SteerProjection> initialSteerProjections = const [],
  List<CancelledTurnTombstone> initialCancelledTurnTombstones = const [],
  Future<void> Function(CancelledTurnTombstone)? onCancelledTurn,
  CompressionRestoreStore? compressionRestoreStore,
  int Function()? wallClockMs,
  void Function(ActiveChatEvent)? onEvent,
  bool readOnly = false,
  Future<void> Function()? onForegroundKeepAlive,
}) => ActiveChat(
  connection: _connection(id, readOnly: readOnly),
  sessionId: sessionId,
  logicalSessionId: logicalSessionId,
  sessionTitle: 'Snapshot',
  notifications: null,
  onTerminal: () {},
  api: testApiClient(
    baseUrl: 'http://127.0.0.1:8642',
    httpClient:
        client ??
        MockClient((_) async => http.Response('unexpected REST', 500)),
  ),
  desktopGateway: gateway,
  compressionRestoreStore:
      compressionRestoreStore ??
      CompressionRestoreStore(storage: _MemoryCompressionFenceStorage()),
  wallClockMs: wallClockMs,
  storedMessageLoader: storedMessageLoader,
  allowUnownedDesktopSnapshotForTesting: allowUnownedDesktopSnapshotForTesting,
  compressionRestoreProbeInterval: compressionRestoreProbeInterval,
  initialSteerProjections: initialSteerProjections,
  initialCancelledTurnTombstones: initialCancelledTurnTombstones,
  onCancelledTurn: onCancelledTurn,
  onEvent: onEvent,
  onForegroundKeepAlive: onForegroundKeepAlive,
);

List<Map<String, dynamic>> _generatedImageRefs(Map<String, dynamic> message) {
  final raw = message['_generatedImages'];
  if (raw is! List) return const [];
  return raw
      .whereType<Map>()
      .map((item) => Map<String, dynamic>.from(item))
      .toList(growable: false);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'snapshot publica solo narración y tarjetas públicas allowlisted',
    () async {
      const reasoningMarker = 'DURABLE_SNAPSHOT_REASONING';
      const privateMarker = 'PRIVATE_SNAPSHOT_OWNER_PID_991_/home/private';
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-private-snapshot',
          'session_key': 'stored-chat',
          'messages': [
            {'role': 'user', 'content': 'Pregunta pública', 'row_id': 1},
            {
              'role': 'assistant',
              'content': '<think>$privateMarker</think>Respuesta pública.',
              'reasoning': reasoningMarker,
              'reasoning_content': 'IGNORED_REASONING_FALLBACK',
              'reasoning_details': [
                {'text': privateMarker},
              ],
              'trace': privateMarker,
              'owner_pid': 991,
              'path': '/home/private',
              'tool_calls': [
                {
                  'id': 'call-private',
                  'function': {
                    'name': 'shell',
                    'arguments': '{"command":"$privateMarker"}',
                  },
                },
              ],
            },
            {
              'role': 'tool',
              'tool_call_id': 'call-private',
              'tool_name': 'shell',
              'content': '{"output":"$privateMarker"}',
            },
            {'role': 'analysis', 'content': privateMarker},
            {
              'role': 'user',
              'content': '[ASYNC DELEGATION BATCH COMPLETE — deleg_deadbeef]',
              'display_kind': 'async_delegation_complete',
              'display_metadata': {
                'delegation_id': 'deleg_deadbeef',
                'task_count': 1,
                'completed_count': 1,
                'failed_count': 0,
                'subagent_ids': ['sa-safe'],
                'goal': privateMarker,
                'owner_pid': 991,
                'path': '/home/private',
              },
            },
          ],
        });
      final chat = _chat('private-snapshot', gateway);
      addTearDown(chat.dispose);

      await chat.loadMessages();

      expect(chat.messages.map((message) => message['content']), [
        '[ASYNC DELEGATION BATCH COMPLETE — deleg_deadbeef]',
        'Respuesta pública.',
        'Pregunta pública',
      ]);
      final assistant = chat.messages.singleWhere(
        (message) => message['role'] == 'assistant',
      );
      expect(assistant['reasoning'], reasoningMarker);
      expect(chat.messages.toString(), isNot(contains(privateMarker)));
      expect(chat.messages.toString(), isNot(contains('/home/private')));
      expect(
        chat.messages.toString(),
        isNot(contains('IGNORED_REASONING_FALLBACK')),
      );
      expect(
        chat.messages.where((message) => message['role'] == 'tool'),
        isEmpty,
      );
      for (final message in chat.messages) {
        expect(message['content'].toString(), isNot(contains(reasoningMarker)));
        for (final entry in message.entries) {
          if (identical(message, assistant) &&
              (entry.key == 'reasoning' ||
                  entry.key == assistantActivityTraceKey)) {
            continue;
          }
          expect(
            entry.value.toString(),
            isNot(contains(reasoningMarker)),
            reason: entry.key,
          );
        }
      }
      for (final forbidden in const [
        'reasoning_content',
        'reasoning_details',
        'tool_calls',
        'tool_name',
        'tool_call_id',
        'analysis',
        'trace',
        'owner_pid',
        'path',
      ]) {
        expect(
          chat.messages.any((message) => message.containsKey(forbidden)),
          isFalse,
          reason: forbidden,
        );
      }
      expect(chat.messages.first['display_metadata'], {
        'delegation_id': 'deleg_deadbeef',
        'task_count': 1,
        'completed_count': 1,
        'failed_count': 0,
        'subagent_ids': ['sa-safe'],
      });
    },
  );

  test('REST publica narración sin roles ni metadata privados', () async {
    const reasoningMarker = 'DURABLE_REST_REASONING';
    const privateMarker = 'PRIVATE_REST_TRACE_/srv/hermes/session.jsonl';
    final gateway = _SnapshotGateway()
      ..resumeExistingError = const TuiGatewayRpcError(
        'session.resume',
        'not found',
        code: 4007,
      );
    final chat = _chat(
      'private-rest',
      gateway,
      client: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'data': [
              {'id': 1, 'role': 'user', 'content': 'Pregunta REST pública'},
              {
                'id': 2,
                'role': 'assistant',
                'content':
                    '<think>$privateMarker</think>Respuesta REST pública.',
                'reasoning': reasoningMarker,
                'reasoning_details': [
                  {'text': privateMarker},
                ],
                'analysis': privateMarker,
                'trace': privateMarker,
                'owner_pid': 744,
                'tool_calls': [
                  {
                    'id': 'rest-call-private',
                    'function': {
                      'name': 'terminal',
                      'arguments': '{"path":"$privateMarker"}',
                    },
                  },
                ],
              },
              {
                'id': 3,
                'role': 'tool',
                'tool_call_id': 'rest-call-private',
                'content': privateMarker,
              },
              {'id': 4, 'role': 'analysis', 'content': privateMarker},
            ],
          }),
          200,
        ),
      ),
    );
    addTearDown(chat.dispose);

    await chat.loadMessages();

    expect(chat.messages.map((message) => message['content']), [
      'Respuesta REST pública.',
      'Pregunta REST pública',
    ]);
    final assistant = chat.messages.singleWhere(
      (message) => message['role'] == 'assistant',
    );
    expect(assistant['reasoning'], reasoningMarker);
    expect(chat.messages.toString(), isNot(contains(privateMarker)));
    expect(
      chat.messages.any(
        (message) =>
            message['role'] == 'tool' || message.containsKey('tool_calls'),
      ),
      isFalse,
    );
    for (final message in chat.messages) {
      expect(message['content'].toString(), isNot(contains(reasoningMarker)));
      for (final entry in message.entries) {
        if (identical(message, assistant) &&
            (entry.key == 'reasoning' ||
                entry.key == assistantActivityTraceKey)) {
          continue;
        }
        expect(
          entry.value.toString(),
          isNot(contains(reasoningMarker)),
          reason: entry.key,
        );
      }
    }
    for (final forbidden in const [
      'reasoning_content',
      'reasoning_details',
      'tool_calls',
      'tool_name',
      'tool_call_id',
      'analysis',
      'trace',
      'owner_pid',
    ]) {
      expect(
        chat.messages.any((message) => message.containsKey(forbidden)),
        isFalse,
        reason: forbidden,
      );
    }
  });

  test(
    'visible service cold open attaches the exact durable session by default',
    () async {
      final gateway = _SnapshotGateway()
        ..activeSessionList = const DesktopActiveSessionList(
          sessions: [
            DesktopActiveSession(
              runtimeSessionId: 'runtime-advertised',
              storedSessionId: 'stored-chat',
            ),
          ],
        )
        ..snapshot = _snapshot({
          'session_id': 'runtime-advertised',
          'session_key': 'stored-chat',
          'messages': const <Map<String, dynamic>>[
            {'role': 'user', 'content': 'pregunta durable'},
            {'role': 'assistant', 'content': 'respuesta durable'},
          ],
        });
      final service = ActiveChatService(
        compressionRestoreStore: CompressionRestoreStore(
          storage: _MemoryCompressionFenceStorage(),
        ),
      );
      addTearDown(service.dispose);
      final chat = service.attach(
        connection: _connection('native-cold-open'),
        sessionId: 'stored-chat',
        sessionTitle: 'Sesión compartida',
        desktopGateway: gateway,
        storedMessageLoader: (_, _) async => const <Map<String, dynamic>>[
          {'role': 'user', 'content': 'pregunta durable'},
          {'role': 'assistant', 'content': 'respuesta durable'},
        ],
        disableForegroundKeepAlive: true,
      );

      await chat.loadMessages(profile: 'default');

      expect(gateway.listActiveCalls, 1);
      expect(gateway.activateCalls, 1);
      expect(gateway.resumeExistingCalls, 0);
      expect(gateway.createCalls, 0);
      expect(chat.desktopRuntimeSessionId, 'runtime-advertised');
      expect(chat.storedSessionId, 'stored-chat');
    },
  );

  test(
    'visible cold open rejects a mismatched runtime before projection',
    () async {
      const privateMarker = 'FOREIGN_RUNTIME_PRIVATE_MARKER';
      final gateway = _SnapshotGateway()
        ..activeSessionList = const DesktopActiveSessionList(
          sessions: [
            DesktopActiveSession(
              runtimeSessionId: 'runtime-advertised',
              storedSessionId: 'stored-chat',
            ),
          ],
        )
        ..snapshot = _snapshot({
          'session_id': 'runtime-foreign',
          'session_key': 'stored-chat',
          'messages': const <Map<String, dynamic>>[
            {'role': 'assistant', 'content': privateMarker},
          ],
        });
      final service = ActiveChatService(
        compressionRestoreStore: CompressionRestoreStore(
          storage: _MemoryCompressionFenceStorage(),
        ),
      );
      addTearDown(service.dispose);
      final chat = service.attach(
        connection: _connection('native-runtime-mismatch'),
        sessionId: 'stored-chat',
        sessionTitle: 'Sesión compartida',
        desktopGateway: gateway,
        storedMessageLoader: (_, _) async => const <Map<String, dynamic>>[
          {'role': 'assistant', 'content': 'historial durable correcto'},
        ],
        disableForegroundKeepAlive: true,
      );

      await chat.loadMessages(profile: 'default');

      expect(gateway.listActiveCalls, 1);
      expect(gateway.activateCalls, 1);
      expect(gateway.resumeExistingCalls, 0);
      expect(chat.desktopRuntimeSessionId, isNull);
      expect(chat.messages.toString(), isNot(contains(privateMarker)));
      expect(chat.messages.single['content'], 'historial durable correcto');
      expect(gateway.submitPromptCalls, 0);
      expect(gateway.createCalls, 0);
    },
  );

  test(
    'visible cold open rejects a mismatched durable snapshot before projection',
    () async {
      const privateMarker = 'FOREIGN_SESSION_PRIVATE_MARKER';
      final gateway = _SnapshotGateway()
        ..activeSessionList = const DesktopActiveSessionList(
          sessions: [
            DesktopActiveSession(
              runtimeSessionId: 'runtime-advertised',
              storedSessionId: 'stored-chat',
            ),
          ],
        )
        ..snapshot = _snapshot({
          'session_id': 'runtime-foreign',
          'session_key': 'different-stored-session',
          'messages': const <Map<String, dynamic>>[
            {'role': 'assistant', 'content': privateMarker},
          ],
        });
      final service = ActiveChatService(
        compressionRestoreStore: CompressionRestoreStore(
          storage: _MemoryCompressionFenceStorage(),
        ),
      );
      addTearDown(service.dispose);
      final chat = service.attach(
        connection: _connection('native-mismatch'),
        sessionId: 'stored-chat',
        sessionTitle: 'Sesión compartida',
        desktopGateway: gateway,
        storedMessageLoader: (_, _) async => const <Map<String, dynamic>>[
          {'role': 'assistant', 'content': 'historial durable correcto'},
        ],
        disableForegroundKeepAlive: true,
      );

      await chat.loadMessages(profile: 'default');

      expect(gateway.listActiveCalls, 1);
      expect(gateway.activateCalls, 1);
      expect(gateway.resumeExistingCalls, 0);
      expect(chat.desktopRuntimeSessionId, isNull);
      expect(chat.storedSessionId, isNot('different-stored-session'));
      expect(chat.messages.toString(), isNot(contains(privateMarker)));
      expect(chat.messages.single['content'], 'historial durable correcto');
      expect(gateway.submitPromptCalls, 0);
      expect(gateway.createCalls, 0);
    },
  );

  test(
    'visible cold open rejects untrusted resume identity evidence',
    () async {
      final cases = <String, DesktopSessionSnapshot>{
        'created': DesktopSessionSnapshot.fromJson(
          const {
            'session_id': 'runtime-created',
            'session_key': 'stored-chat',
            'messages': <Object>[],
          },
          requestedStoredSessionId: 'stored-chat',
          created: true,
          method: 'session.resume',
        ),
        'contradictory aliases': DesktopSessionSnapshot.fromJson(
          const {
            'session_id': 'runtime-aliases',
            'stored_session_id': 'stored-chat',
            'session_key': 'different-stored-session',
            'messages': <Object>[],
          },
          requestedStoredSessionId: 'stored-chat',
          created: false,
          method: 'session.resume',
        ),
        'foreign lineage': DesktopSessionSnapshot.fromJson(
          const {
            'session_id': 'runtime-lineage',
            'session_key': 'stored-chat',
            'lineage_root_id': 'foreign-root',
            'messages': <Object>[],
          },
          requestedStoredSessionId: 'stored-chat',
          created: false,
          method: 'session.resume',
        ),
      };

      for (final entry in cases.entries) {
        final gateway = _SnapshotGateway()..snapshot = entry.value;
        final service = ActiveChatService(
          compressionRestoreStore: CompressionRestoreStore(
            storage: _MemoryCompressionFenceStorage(),
          ),
        );
        final chat = service.attach(
          connection: _connection('native-untrusted-${entry.key}'),
          sessionId: 'stored-chat',
          logicalSessionId: 'stored-chat',
          sessionTitle: 'Sesión compartida',
          desktopGateway: gateway,
          storedMessageLoader: (_, _) async => const <Map<String, dynamic>>[
            {'role': 'assistant', 'content': 'historial durable correcto'},
          ],
          disableForegroundKeepAlive: true,
        );

        await chat.loadMessages(profile: 'default');

        expect(chat.desktopRuntimeSessionId, isNull, reason: entry.key);
        expect(chat.messages.single['content'], 'historial durable correcto');
        expect(gateway.submitPromptCalls, 0, reason: entry.key);
        expect(gateway.createCalls, 0, reason: entry.key);
        service.dispose();
      }
    },
  );

  test(
    'explicit passive cold open publishes REST without acquiring a runtime',
    () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-must-not-bind',
          'session_key': 'stored-chat',
          'messages': const <Map<String, dynamic>>[
            {'role': 'user', 'content': 'pregunta durable'},
            {'role': 'assistant', 'content': 'respuesta durable'},
          ],
        });
      final chat = _chat(
        'passive-cold-open',
        gateway,
        storedMessageLoader: (_, _) async => const <Map<String, dynamic>>[
          {'role': 'user', 'content': 'pregunta durable'},
          {'role': 'assistant', 'content': 'respuesta durable'},
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(passiveOnly: true);

      expect(gateway.resumeExistingCalls, 0);
      expect(gateway.resumeLegacyCalls, 0);
      expect(gateway.createCalls, 0);
      expect(chat.desktopRuntimeSessionId, isNull);
      expect(chat.coreReadIdentity.logicalRootId, 'stored-chat');
      expect(chat.coreReadIdentity.storedId, 'stored-chat');
      expect(chat.coreReadIdentity.runtimeId, isNull);
      expect(chat.messagesLoaded, isTrue);
      expect(chat.messages.map((message) => message['content']), [
        'respuesta durable',
        'pregunta durable',
      ]);
    },
  );

  test(
    'passiveOnly publica REST aunque el bypass de snapshot este habilitado',
    () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-must-not-bind',
          'session_key': 'stored-chat',
          'inflight': {'user': 'no debe proyectarse', 'streaming': true},
          'running': true,
        });
      final chat = _chat(
        'passive-rest-only',
        gateway,
        storedMessageLoader: (_, _) async => const [
          {
            'id': 41,
            'message_id': 'rest-only-user',
            'role': 'user',
            'content': 'historial REST',
          },
        ],
        allowUnownedDesktopSnapshotForTesting: true,
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(passiveOnly: true);

      expect(gateway.resumeExistingCalls, 0);
      expect(gateway.resumeLegacyCalls, 0);
      expect(gateway.createCalls, 0);
      expect(chat.desktopRuntimeSessionId, isNull);
      expect(chat.messages.single['content'], 'historial REST');
    },
  );

  test('invalidar una lectura pasiva descarta su respuesta tardia', () async {
    final lateRead = Completer<List<Map<String, dynamic>>>();
    var loads = 0;
    final chat = _chat(
      'passive-late-result',
      _SnapshotGateway(),
      storedMessageLoader: (_, _) {
        loads += 1;
        if (loads == 1) {
          return Future.value(const [
            {
              'id': 51,
              'message_id': 'visible-before-background',
              'role': 'user',
              'content': 'visible antes de background',
            },
          ]);
        }
        return lateRead.future;
      },
      allowUnownedDesktopSnapshotForTesting: false,
    );
    addTearDown(chat.dispose);
    await chat.loadMessages();

    final pending = chat.loadMessages(passiveOnly: true);
    await Future<void>.delayed(Duration.zero);
    expect(loads, 2);
    chat.invalidatePassiveRead();
    lateRead.complete(const [
      {
        'id': 52,
        'message_id': 'late-after-background',
        'role': 'assistant',
        'content': 'no debe publicarse',
      },
    ]);
    await pending;

    expect(chat.messages.map((message) => message['content']), [
      'visible antes de background',
    ]);
    expect(chat.hasRecentPassiveRemoteActivity, isFalse);
  });

  test(
    'cold open structurally suppresses the first inflight user twin',
    () async {
      const prompt = 'prompt actual repetido';
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-live-user',
          'session_key': 'stored-chat',
          'turn_started_at': 100.0,
          'inflight': {
            'user': prompt,
            'assistant': 'parcial vivo',
            'streaming': true,
          },
          'running': true,
          'status': 'working',
        });
      final chat = _chat(
        'rest-inflight-same-turn',
        gateway,
        storedMessageLoader: (_, _) async => const [
          {
            'id': 298292,
            'message_id': 'durable-current-user',
            'role': 'user',
            'content': prompt,
            'timestamp': 101.0,
          },
          {
            'id': 298293,
            'message_id': 'durable-current-reasoning',
            'role': 'assistant',
            'content': '',
            'reasoning': 'Voy a consultar el estado.',
            'tool_calls': [
              {
                'id': 'durable-current-tool-call',
                'function': {'name': 'shell', 'arguments': '{}'},
              },
            ],
          },
          {
            'id': 298294,
            'message_id': 'durable-current-tool-result',
            'role': 'tool',
            'tool_call_id': 'durable-current-tool-call',
            'content': 'todavía trabajando',
          },
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();

      final users = chat.messages
          .where((message) => message['role'] == 'user')
          .toList(growable: false);
      expect(users, hasLength(1));
      expect(users.single['content'], prompt);
      expect(users.single['id'], 298292);
      expect(
        chat.messages.where((message) => message['role'] == 'assistant'),
        contains(
          predicate<Map<String, dynamic>>(
            (message) => message['content'] == 'parcial vivo',
          ),
        ),
      );
    },
  );

  test(
    'cold open suppresses the inflight user twin when the REST assistant row has no identity',
    () async {
      // Shape measured on a real device: `session.history` returns the user
      // row with only a numeric id and the tool-call assistant row with no id
      // and no message_id at all.
      const prompt = 'prompt actual sin identidad en el asistente';
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-live-noid',
          'session_key': 'stored-chat',
          'turn_started_at': 100.0,
          'inflight': {'user': prompt, 'streaming': true},
          'running': true,
          'status': 'working',
        });
      final chat = _chat(
        'rest-inflight-assistant-without-identity',
        gateway,
        storedMessageLoader: (_, _) async => const [
          {'id': 401, 'role': 'user', 'content': prompt, 'timestamp': 101.0},
          {
            'role': 'assistant',
            'content': '',
            'tool_calls': [
              {
                'id': 'call-without-row-identity',
                'function': {'name': 'terminal', 'arguments': '{}'},
              },
            ],
          },
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();

      final users = chat.messages
          .where((message) => message['role'] == 'user')
          .toList(growable: false);
      expect(users, hasLength(1), reason: 'one bubble for the open first turn');
      expect(users.single['content'], prompt);
    },
  );

  test('warm REST suffix uses the exact previous anchor once', () async {
    const prompt = 'prompt actual con anchor';
    var includeCurrent = false;
    final gateway = _SnapshotGateway()
      ..snapshot = _snapshot({
        'session_id': 'runtime-warm-anchor',
        'session_key': 'stored-chat',
        'messages_omitted': true,
        'running': false,
        'status': 'idle',
      });
    final chat = _chat(
      'rest-inflight-warm-anchor',
      gateway,
      storedMessageLoader: (_, _) async {
        return [
          const {
            'id': 101,
            'message_id': 'previous-user',
            'role': 'user',
            'content': 'pregunta previa',
            'timestamp': 98.0,
          },
          const {
            'id': 102,
            'message_id': 'previous-final',
            'role': 'assistant',
            'content': 'respuesta previa',
            'timestamp': 99.0,
          },
          if (includeCurrent)
            const {
              'id': 103,
              'message_id': 'durable-current-user',
              'role': 'user',
              'content': prompt,
              'timestamp': 101.0,
            },
        ];
      },
    );
    addTearDown(chat.dispose);

    await chat.loadMessages();
    includeCurrent = true;
    gateway.snapshot = _snapshot({
      'session_id': 'runtime-warm-anchor',
      'session_key': 'stored-chat',
      'turn_started_at': 100.0,
      'inflight': {
        'user': prompt,
        'assistant': 'parcial vivo',
        'streaming': true,
      },
      'running': true,
      'status': 'working',
    });

    await chat.loadMessages();

    final currentUsers = chat.messages
        .where(
          (message) =>
              message['role'] == 'user' && message['content'] == prompt,
        )
        .toList(growable: false);
    expect(currentUsers, hasLength(1));
    expect(currentUsers.single['id'], 103);
    expect(currentUsers.single['_desktopSnapshotKind'], isNot('inflight'));
  });

  test('loadMessages aplica resume 0.19 con inflight, queued e info', () async {
    final gateway = _SnapshotGateway()
      ..snapshot = _snapshot({
        'session_id': 'runtime-live',
        'session_key': 'stored-chat',
        'messages': [
          {'role': 'user', 'text': 'anterior'},
          {'role': 'assistant', 'text': 'hecho'},
        ],
        'inflight': {
          'user': 'actual',
          'assistant': 'parcial',
          'streaming': true,
        },
        'queued': {'user': 'después'},
        'running': true,
        'status': 'working',
        'started_at': 1784542500,
        'info': {
          'title': 'Título autoritativo',
          'model': 'gpt-5.5',
          'provider': 'openai-codex',
          'usage': {'context_used': 500, 'context_max': 1000},
        },
      });
    final chat = _chat('resume-live', gateway);
    addTearDown(chat.dispose);

    await chat.loadMessages();

    expect(gateway.resumeExistingCalls, 1);
    expect(gateway.resumeLegacyCalls, 0);
    expect(gateway.createCalls, 0);
    expect(chat.messagesLoaded, isTrue);
    expect(chat.messages.first['content'], 'parcial');
    expect(chat.queuedMessages, isEmpty);
    expect(
      chat.messages.where(
        (row) =>
            row['content'] == 'después' &&
            row['_desktopAcceptedQueued'] == true,
      ),
      hasLength(1),
    );
    expect(chat.state, ChatPipelineState.streaming);
    expect(chat.storedSessionId, 'stored-chat');
    expect(chat.serverSessionId, 'stored-chat');
    expect(chat.sessionTitle, 'Título autoritativo');
    expect(chat.desktopRuntimeInfo.model, 'gpt-5.5');
    expect(chat.desktopLiveStatus, 'working');
    expect(chat.desktopStartedAt, isNotNull);
    // `snapshot.started_at` pertenece al runtime y no debe falsear el reloj
    // del turno si el inflight no trae un inicio propio.
    expect(chat.desktopTurnStartedAt, isNull);
  });

  // QA 14038 (Pixel): the legacy producer stores a queued prompt as a row
  // marked `display_metadata: {"_queued_prompt": true}` BEFORE the live reply
  // (state.db: user, user(queued, active=0), assistant, user, assistant) and
  // also reports it in `queued`. Wire shape captured from a real v0.23.4
  // `session.resume` of a live chat (hermes serve, FakeLLM).
  Map<String, dynamic> legacyQueueResume({
    Object? queuedRowMetadata = const {'_queued_prompt': true},
    String queuedRowText = 'PXQ-SECOND LEGACY',
    String? queuedUser = 'PXQ-SECOND LEGACY',
  }) => {
    'session_id': 'runtime-live',
    'session_key': 'stored-chat',
    'messages': [
      {
        'role': 'user',
        'text': 'PXQ-FIRST LEGACY',
        'row_id': 1,
        'timestamp': 1795563130.2295258,
      },
      {
        'role': 'user',
        'text': queuedRowText,
        'row_id': 2,
        'timestamp': 1795563134.5550513,
        'display_metadata': ?queuedRowMetadata,
      },
    ],
    'inflight': {
      'user': 'PXQ-FIRST LEGACY',
      'assistant': 'respuesta viva',
      'streaming': true,
    },
    'queued': queuedUser == null ? null : {'user': queuedUser},
    'running': true,
    // Real v0.23.4: the opener row is stamped ~49 ms AFTER the turn start.
    'turn_started_at': 1795563130.18,
    'status': 'working',
  };

  int userRows(ActiveChat chat, String text) => chat.messages
      .where((row) => row['role'] == 'user' && row['content'] == text)
      .length;

  test('legacy reopen: the producer queue placeholder row and `queued` '
      'draw the prompt once', () async {
    final gateway = _SnapshotGateway()
      ..snapshot = _snapshot(legacyQueueResume());
    final chat = _chat('legacy-queue-once', gateway);
    addTearDown(chat.dispose);

    await chat.loadMessages();

    expect(userRows(chat, 'PXQ-SECOND LEGACY'), 1);
    expect(
      chat.messages.where(
        (row) =>
            row['content'] == 'PXQ-SECOND LEGACY' &&
            row['_desktopAcceptedQueued'] == true,
      ),
      hasLength(1),
      reason: 'the one row left is the server-queued one',
    );
    expect(userRows(chat, 'PXQ-FIRST LEGACY'), 1, reason: 'opener not repeated');
    expect(chat.messages.first['content'], 'respuesta viva');
  });

  test('legacy reopen through the REST prefetch (rows carry the placeholder '
      'marker) draws the prompt once', () async {
    final gateway = _SnapshotGateway()
      ..snapshot = _snapshot(legacyQueueResume())
      ..omittedSnapshot = _snapshot({
        ...legacyQueueResume(),
        'message_count': 2,
        'messages': <Object>[],
        'messages_omitted': true,
      });
    final chat = _chat(
      'legacy-queue-rest',
      gateway,
      // Rows exactly as GET /api/sessions/{id}/messages answered mid-queue.
      storedMessageLoader: (_, _) async => [
        {
          'id': 1,
          'session_id': '20261125_000649_5a6554',
          'role': 'user',
          'content': 'PXQ-FIRST LEGACY',
          'timestamp': 1795563130.2295258,
          'observed': 0,
          'active': 1,
          'compacted': 0,
          'message_uid': '99f3f470216d4292989f078ce5c855aa',
        },
        {
          'id': 2,
          'session_id': '20261125_000649_5a6554',
          'role': 'user',
          'content': 'PXQ-SECOND LEGACY',
          'timestamp': 1795563134.5550513,
          'observed': 0,
          'active': 1,
          'compacted': 0,
          'display_metadata': {'_queued_prompt': true},
          'message_uid': '9627f31547ae4991836cb5add30223bb',
        },
      ],
    );
    addTearDown(chat.dispose);

    await chat.loadMessages(expectedMessageCount: 2);

    expect(userRows(chat, 'PXQ-SECOND LEGACY'), 1);
    expect(userRows(chat, 'PXQ-FIRST LEGACY'), 1);
  });

  Map<String, dynamic> restRow(int id, String role, String content) => {
    'id': id,
    'session_id': '20261125_000649_5a6554',
    'role': role,
    'content': content,
    'timestamp': 1795563130.0 + id, // turn began at ...130.0
    'observed': 0,
    'active': 1,
    'compacted': 0,
    'message_uid': 'uid-$id',
  };

  Future<ActiveChat> reopenWithRest(
    String id,
    List<Map<String, dynamic>> rest, {
    required String inflightUser,
    double turnStartedAt = 1795563130.0,
  }) async {
    final gateway = _SnapshotGateway()
      ..snapshot = _snapshot({
        'session_id': 'runtime-live',
        'session_key': 'stored-chat',
        'messages': [
          for (final row in rest)
            {
              'role': row['role'],
              'text': row['content'],
              'row_id': row['id'],
              'timestamp': row['timestamp'],
            },
        ],
        'inflight': {
          'user': inflightUser,
          'assistant': 'viva',
          'streaming': true,
        },
        'running': true,
        'turn_started_at': turnStartedAt,
        'status': 'working',
      });
    final chat = _chat(id, gateway, storedMessageLoader: (_, _) async => rest);
    addTearDown(chat.dispose);
    await chat.loadMessages(expectedMessageCount: rest.length);
    return chat;
  }

  test('live reopen over REST rows: the stored opener of a text-only first '
      'turn is not painted again for `inflight.user`', () async {
    final chat = await reopenWithRest('rest-opener-once', [
      restRow(1, 'user', 'PXQ-FIRST LEGACY'),
    ], inflightUser: 'PXQ-FIRST LEGACY');
    expect(userRows(chat, 'PXQ-FIRST LEGACY'), 1);
    expect(chat.messages.first['content'], 'viva');
  });

  test('live reopen over REST rows controls: a different live prompt, an '
      'earlier identical completed turn '
      'keep their rows', () async {
    final different = await reopenWithRest('rest-opener-diff', [
      restRow(1, 'user', 'PXQ-FIRST LEGACY'),
    ], inflightUser: 'otro');
    expect(userRows(different, 'PXQ-FIRST LEGACY'), 1);
    expect(userRows(different, 'otro'), 1, reason: 'not stored yet: painted');

    final repeated = await reopenWithRest('rest-opener-repeat', [
      restRow(1, 'user', 'ok'),
      restRow(2, 'assistant', 'hecho'),
      restRow(3, 'user', 'ok'),
    ], inflightUser: 'ok');
    expect(userRows(repeated, 'ok'), 2, reason: 'earlier turn + current one');

    // Stored BEFORE the turn began: equal text proves nothing, fail closed.
    final older = await reopenWithRest('rest-opener-older', [
      restRow(1, 'user', 'PXQ-FIRST LEGACY'),
    ], inflightUser: 'PXQ-FIRST LEGACY', turnStartedAt: 1795563200.0);
    expect(userRows(older, 'PXQ-FIRST LEGACY'), 2);
  });

  test('legacy reopen: the placeholder metadata also arrives as a JSON string '
      '(REST/db shape)', () async {
    final gateway = _SnapshotGateway()
      ..snapshot = _snapshot(
        legacyQueueResume(queuedRowMetadata: '{"_queued_prompt": true}'),
      );
    final chat = _chat('legacy-queue-json', gateway);
    addTearDown(chat.dispose);

    await chat.loadMessages();

    expect(userRows(chat, 'PXQ-SECOND LEGACY'), 1);
  });

  test('legacy reopen controls: unmarked identical history and marker/queue '
      'text mismatches are never dropped', () async {
    // 1) A real earlier prompt with the same text as the queued one.
    final same = _SnapshotGateway()
      ..snapshot = _snapshot({
        'session_id': 'runtime-live',
        'session_key': 'stored-chat',
        'messages': [
          {'role': 'user', 'text': 'ok', 'row_id': '1'},
          {'role': 'assistant', 'text': 'hecho', 'row_id': '2'},
          {'role': 'user', 'text': 'seguir', 'row_id': '3'},
        ],
        'inflight': {'user': 'seguir', 'assistant': 'parcial', 'streaming': true},
        'queued': {'user': 'ok'},
        'running': true,
        'status': 'working',
      });
    final a = _chat('legacy-queue-ctl-history', same);
    addTearDown(a.dispose);
    await a.loadMessages();
    expect(userRows(a, 'ok'), 2, reason: 'history row + server-queued row');

    // 2) Marked row whose text is not what `queued` reports.
    final other = _SnapshotGateway()
      ..snapshot = _snapshot(legacyQueueResume(queuedUser: 'otro texto'));
    final b = _chat('legacy-queue-ctl-mismatch', other);
    addTearDown(b.dispose);
    await b.loadMessages();
    expect(userRows(b, 'PXQ-SECOND LEGACY'), 1, reason: 'kept: not what queued says');
    expect(userRows(b, 'otro texto'), 1);

    // 3) Marker row but no `queued` snapshot: nothing proves it is pending.
    final none = _SnapshotGateway()
      ..snapshot = _snapshot(legacyQueueResume(queuedUser: null));
    final c = _chat('legacy-queue-ctl-noqueued', none);
    addTearDown(c.dispose);
    await c.loadMessages();
    expect(userRows(c, 'PXQ-SECOND LEGACY'), 1);

    // 4) Same marked text queued twice: one placeholder is the queued row,
    //    the other stays a historical prompt.
    final twice = _SnapshotGateway()
      ..snapshot = _snapshot({
        ...legacyQueueResume(),
        'messages': [
          {'role': 'user', 'text': 'PXQ-FIRST LEGACY', 'row_id': 1},
          for (final id in [2, 3])
            {
              'role': 'user',
              'text': 'PXQ-SECOND LEGACY',
              'row_id': id,
              'display_metadata': {'_queued_prompt': true},
            },
        ],
      });
    final d = _chat('legacy-queue-ctl-twice', twice);
    addTearDown(d.dispose);
    await d.loadMessages();
    expect(userRows(d, 'PXQ-SECOND LEGACY'), 2);
  });

  // 1.5.0 pending (inherited from 1.4.5): MIXED queue and reopen DURING the
  // queue drain. Wire captured from a real hermes serve v0.23.4 (FakeLLM,
  // `busy_input_mode: queue`, isolated temp home). The capture receipt and
  // its fixture script are kept outside the repository:
  // - an external client queues EXT-SECOND, then a second client attached to
  //   the same live runtime queues CONSOLE-THIRD: the producer merges
  //   text-only envelopes (tui_gateway/session_auto_continue.py:166-172) and
  //   rewrites the marked row in place (:310-340), so `queued.user` and the
  //   marked row both carry "EXT-SECOND queued\n\nCONSOLE-THIRD queued";
  // - on drain the accept-time row is deactivated and an UNMARKED copy is
  //   appended BEFORE the turn starts (`_replace_queued_user_row_for_turn`
  //   :355-395, then `_run_prompt_submit` -> `_start_inflight_turn`): row 4 at
  //   ...024.103095, `turn_started_at` ...024.1285875 (25 ms later). REST
  //   (view ACTIVE) no longer returns the deactivated row;
  // - final state: U/A/U/A, two provider requests (one per turn).
  group('queue pending 1.5.0: mixed queue and reopen during the drain', () {
    const first = 'LONGRUN first';
    const ext = 'EXT-SECOND queued';
    const own = 'CONSOLE-THIRD queued';
    const merged = '$ext\n\n$own';
    const reply1 = 'LIVE-REPLY END';
    const turn1Start = 1795654008.3885891;
    const firstAt = 1795654008.430588;
    const queuedAt = 1795654010.9839163;
    const reply1At = 1795654023.9841824;
    const drainedAt = 1795654024.103095;
    const turn2Start = 1795654024.1285875;

    // Visible user rows whose text holds [text] (a merged row holds both).
    int shown(ActiveChat chat, String text) => chat.messages
        .where(
          (row) =>
              row['role'] == 'user' &&
              (row['content']?.toString() ?? '').contains(text),
        )
        .length;

    Map<String, dynamic> queuedRow(String text) => {
      'role': 'user',
      'text': text,
      'timestamp': queuedAt,
      'row_id': 2,
      'display_metadata': {'_queued_prompt': true},
    };

    Map<String, dynamic> liveWithQueue(String queuedText) => {
      'session_id': 'runtime-live',
      'session_key': 'stored-chat',
      'messages': [
        {'role': 'user', 'text': first, 'timestamp': firstAt, 'row_id': 1},
        queuedRow(queuedText),
      ],
      'inflight': {'user': first, 'assistant': 'LIVE-REPLY', 'streaming': true},
      'queued': {'user': queuedText},
      'running': true,
      'turn_started_at': turn1Start,
      'status': 'working',
    };

    // `resume_during_drain` of the receipt.
    final duringDrainRows = <Map<String, dynamic>>[
      {'role': 'user', 'text': first, 'timestamp': firstAt, 'row_id': 1},
      {'role': 'assistant', 'text': reply1, 'timestamp': reply1At, 'row_id': 3},
      {'role': 'user', 'text': merged, 'timestamp': drainedAt, 'row_id': 4},
    ];
    Map<String, dynamic> duringDrain() => {
      'session_id': 'runtime-live',
      'session_key': 'stored-chat',
      'messages': duringDrainRows,
      'inflight': {'user': merged, 'assistant': '', 'streaming': true},
      'queued': null,
      'running': true,
      'turn_started_at': turn2Start,
      'status': 'working',
    };
    // `rest_during_drain` of the receipt (GET /api/sessions/{id}/messages).
    final duringDrainRest = <Map<String, dynamic>>[
      for (final row in duringDrainRows)
        {
          'id': row['row_id'],
          'session_id': '20261126_000000_abcdef',
          'role': row['role'],
          'content': row['text'],
          'timestamp': row['timestamp'],
          'active': 1,
          'display_kind': null,
          'display_metadata': null,
          'message_uid': 'uid-${row['row_id']}',
        },
    ];

    test('mixed queue: Console queues behind an external queued prompt; '
        'both texts stay visible once, and once more after a re-projection '
        'of the merged producer queue', () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot(liveWithQueue(ext))
        ..redirectDisposition = DesktopRedirectDisposition.queued;
      final chat = _chat('queue-pending-mixed', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();
      expect(shown(chat, ext), 1, reason: 'external queued prompt, once');

      expect(
        await chat.steer(own, clientTurnId: 'console-third'),
        DesktopRedirectDisposition.queued,
      );
      expect(shown(chat, ext), 1, reason: 'external text not lost by own send');
      expect(shown(chat, own), 1, reason: 'own queued prompt, once');

      // The producer merged both into one envelope; the open screen
      // re-projects it with the same ActiveChat (chat_screen.dart
      // `_chat.loadMessages`, message refresh).
      final resumesBefore = gateway.resumeExistingCalls;
      gateway.snapshot = _snapshot(liveWithQueue(merged));
      await chat.loadMessages();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        gateway.resumeExistingCalls,
        greaterThan(resumesBefore),
        reason: 'the merged snapshot was really projected',
      );

      expect(shown(chat, ext), 1, reason: 'external text never hidden');
      expect(shown(chat, own), 1, reason: 'own text never duplicated');
      expect(shown(chat, first), 1);
      expect(gateway.submitPromptCalls, 0, reason: 'never resubmitted');
      expect(gateway.steerCalls, 1);
    });

    test('mixed queue through the live drain: turn 1 ends, the server runs '
        'the merged prompt, turn 2 ends; every text once, in order, nothing '
        'resubmitted', () async {
      SharedPreferences.setMockInitialValues({});
      final producer = Object();
      var seq = 100;
      var durable = <Map<String, dynamic>>[];
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot(liveWithQueue(ext))
        ..redirectDisposition = DesktopRedirectDisposition.queued;
      final chat = _chat(
        'queue-pending-mixed-live',
        gateway,
        storedMessageLoader: (_, _) async => durable,
      );
      addTearDown(chat.dispose);
      await chat.loadMessages();
      expect(
        await chat.steer(own, clientTurnId: 'console-third'),
        DesktopRedirectDisposition.queued,
      );

      // Turn 1 ends; by the time Console reads back, the producer already
      // dispatched the merged prompt (receipt `rest_during_drain`).
      durable = duringDrainRest;
      gateway.snapshot = _snapshot(duringDrain());
      gateway.emit('message.complete', const {'text': reply1}, seq++, 1, producer);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(shown(chat, ext), 1, reason: 'after turn 1: external text kept');
      expect(shown(chat, own), 1, reason: 'after turn 1: own text once');

      gateway.emit('message.start', const {}, seq++, 1, producer);
      gateway.emit('message.delta', const {'text': 'DRAIN-REPLY'}, seq++, 1, producer);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(shown(chat, ext), 1, reason: 'drained turn live: once');
      expect(shown(chat, own), 1, reason: 'drained turn live: once');

      durable = [
        ...duringDrainRest,
        {
          ...duringDrainRest[1],
          'id': 5,
          'content': 'DRAIN-REPLY END',
          'timestamp': turn2Start + 5,
          'message_uid': 'uid-5',
        },
      ];
      gateway.snapshot = _snapshot({
        'session_id': 'runtime-live',
        'session_key': 'stored-chat',
        'messages': [
          ...duringDrainRows,
          {
            'role': 'assistant',
            'text': 'DRAIN-REPLY END',
            'timestamp': turn2Start + 5,
            'row_id': 5,
          },
        ],
        'running': false,
      });
      gateway.emit(
        'message.complete',
        const {'text': 'DRAIN-REPLY END'},
        seq++,
        1,
        producer,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(shown(chat, ext), 1);
      expect(shown(chat, own), 1);
      expect(shown(chat, first), 1);
      // Chronological order: opener, its reply, the queued texts, the reply
      // of the drained turn. (The producer stores the two queued texts as ONE
      // row; the open chat keeps them as the two bubbles it already drew, see
      // console-150-queue-pending.md. A cold reopen shows the merged row.)
      final chronological = chat.messages.reversed.toList();
      int at(String text) => chronological.indexWhere(
        (row) => (row['content']?.toString() ?? '').contains(text),
      );
      expect(at(first), lessThan(at(reply1)));
      expect(at(reply1), lessThan(at(ext)));
      expect(at(ext), lessThanOrEqualTo(at(own)));
      expect(at(own), lessThan(at('DRAIN-REPLY END')));
      expect(
        chat.messages.where((row) => row['content'] == 'DRAIN-REPLY END'),
        hasLength(1),
      );
      expect(gateway.submitPromptCalls, 0, reason: 'server owns the drain');
      expect(gateway.steerCalls, 1);
    });

    test('mixed queue, cold reopen: the merged marked row and `queued` draw '
        'each text once', () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot(liveWithQueue(merged));
      final chat = _chat('queue-pending-mixed-cold', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();
      expect(shown(chat, ext), 1);
      expect(shown(chat, own), 1);
      expect(shown(chat, first), 1);
    });

    test('reopen during the drain (session.resume with messages): the '
        'drained prompt is drawn once', () async {
      final gateway = _SnapshotGateway()..snapshot = _snapshot(duringDrain());
      final chat = _chat('queue-pending-drain-resume', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();
      expect(chat.isStreaming, isTrue, reason: 'the drained turn is live');
      expect(shown(chat, ext), 1);
      expect(shown(chat, own), 1);
      expect(shown(chat, first), 1);
      expect(chat.messages.where((row) => row['content'] == reply1), hasLength(1));
      expect(gateway.submitPromptCalls, 0);
    });

    // Console's cold open calls `session.resume` with `defer_history: true`;
    // for a LIVE session v0.23.4 answers `messages: []`, `hydrating: false`,
    // `message_count: 3` (tui_gateway/methods_session.py:783-786, receipt3
    // `resume_defer_during_drain`), so the rows come from the REST prefetch.
    // `session.activate` (advertised runtime) answers the rows as well.
    // `activate`: the production open (ActiveChatService.attach,
    // attachDesktopRuntimeOnLoad) of a runtime advertised by active_list.
    for (final shape in ['defer_history', 'rows+rest', 'activate']) {
      test('reopen during the drain through the REST prefetch ($shape): the '
          'drained prompt is drawn once', () async {
        final gateway = _SnapshotGateway()
          ..snapshot = _snapshot(duringDrain())
          ..deferredSnapshot = shape == 'defer_history'
              ? _snapshot({
                  ...duringDrain(),
                  'messages': <Object>[],
                  'messages_omitted': false,
                  'hydrating': false,
                  'message_count': 3,
                })
              : null;
        late final ActiveChat chat;
        if (shape == 'activate') {
          gateway.activeSessionList = const DesktopActiveSessionList(
            sessions: [
              DesktopActiveSession(
                runtimeSessionId: 'runtime-live',
                storedSessionId: 'stored-chat',
              ),
            ],
          );
          final service = ActiveChatService(
            compressionRestoreStore: CompressionRestoreStore(
              storage: _MemoryCompressionFenceStorage(),
            ),
          );
          addTearDown(service.dispose);
          chat = service.attach(
            connection: _connection('queue-pending-drain-activate'),
            sessionId: 'stored-chat',
            sessionTitle: 'Snapshot',
            desktopGateway: gateway,
            storedMessageLoader: (_, _) async => duringDrainRest,
            disableForegroundKeepAlive: true,
          );
        } else {
          chat = _chat(
            'queue-pending-drain-rest-$shape',
            gateway,
            storedMessageLoader: (_, _) async => duringDrainRest,
          );
          addTearDown(chat.dispose);
        }
        await chat.loadMessages(expectedMessageCount: 3);
        if (shape == 'activate') {
          expect(gateway.activateCalls, 1);
          expect(gateway.resumeExistingCalls, 0);
        }
        expect(chat.isStreaming, isTrue, reason: 'the drained turn is live');
        expect(shown(chat, first), 1);
        expect(
          chat.messages.where((row) => row['content'] == reply1),
          hasLength(1),
        );
        expect(shown(chat, ext), 1);
        expect(shown(chat, own), 1);
        expect(gateway.submitPromptCalls, 0);
      },
      // RED on d9f7cb8 (9c87e9a): drawn twice until the next refresh or the
      // end of the drained turn. Only a product decision can close it: the
      // rows path already follows Desktop (newest stored row holds the live
      // prompt), the REST path fails closed by contract
      // (live_tail_authority_matrix) and the producer gives no other proof
      // than a row stamped ~25 ms BEFORE turn_started_at.
      // Option A (the rows-path rule on the REST rows) turns these green but
      // hides a resent unanswered prompt until the live turn ends (guard
      // test below), so it was not applied. v0.23.4 gives no identity that
      // tells the drained row from that resend: `inflight` carries neither
      // the row id nor the message uid, and the only other difference is
      // time (console-150-known-issues.md).
      skip:
          'Needs Hermes to name the running turn\'s stored row; option A '
          'hides a resend. See Known issues in CHANGELOG.md.',
      );
    }

    test('chat open with the queued row, refreshed during the drain: the '
        'queued row becomes the drained prompt, once', () async {
      // REST before the drain (`rest_mixed`): opener + marked merged row.
      var rest = <Map<String, dynamic>>[
        {...duringDrainRest.first},
        {
          ...duringDrainRest.last,
          'id': 2,
          'timestamp': queuedAt,
          'display_metadata': {'_queued_prompt': true},
          'message_uid': 'uid-2',
        },
      ];
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot(liveWithQueue(merged));
      final chat = _chat(
        'queue-pending-drain-warm',
        gateway,
        storedMessageLoader: (_, _) async => rest,
      );
      addTearDown(chat.dispose);
      await chat.loadMessages();
      expect(shown(chat, ext), 1);

      rest = duringDrainRest;
      final resumesBefore = gateway.resumeExistingCalls;
      gateway.snapshot = _snapshot(duringDrain());
      await chat.loadMessages();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(gateway.resumeExistingCalls, greaterThan(resumesBefore));

      expect(
        chat.messages.where((row) => row['content'] == reply1),
        hasLength(1),
        reason: 'the drain snapshot was applied (turn 1 reply stored)',
      );
      expect(chat.isStreaming, isTrue, reason: 'the drained turn is live');
      final holder = chat.internalMessagesForTesting.singleWhere(
        (row) => (row['content']?.toString() ?? '').contains(ext),
      );
      expect(
        holder['_desktopSnapshotKind'],
        isNot('queued'),
        reason: 'no longer drawn as queued: $holder',
      );
      expect(holder['_desktopAcceptedQueued'], isNot(true), reason: '$holder');
      expect(shown(chat, ext), 1);
      expect(shown(chat, own), 1);
      expect(shown(chat, first), 1);
      expect(gateway.submitPromptCalls, 0);
    });

    // Guard of case 2, option A (console-150-queue-fix.md): the reopen that
    // case 2 wants to fix is indistinguishable, without a time window, from
    // this one. A prompt that never got a reply is stored; another surface
    // sends the same text again. Console opens: the REST tail goes on the
    // wire at t0 (co1215), before resume, and reads the stored rows before
    // the new turn's own row exists (prompt.submit stores it ~49 ms after
    // `turn_started_at`). The resume then reports that turn live. Both sends
    // must be drawn. With a live turn the screen does not read the
    // transcript again (chat_screen.dart, `_canPassivelyRefreshTranscript`
    // / 'live-turn'), so a bubble hidden here stays hidden until the turn
    // ends, not ~49 ms.
    for (final shape in ['defer_history', 'rows+rest']) {
      test('resend of an unanswered prompt, REST read before the new turn '
          'stored its row ($shape): both sends stay drawn', () async {
        const unanswered = 'RETRY same text';
        const olderAt = 1795654000.0;
        const unansweredAt = 1795654001.0;
        const resendStart = 1795654031.0;
        final producer = Object();
        var seq = 200;
        final storedBefore = <Map<String, dynamic>>[
          for (final (id, role, text, at) in [
            (1, 'user', 'older question', olderAt),
            (2, 'assistant', 'older answer', olderAt + 1),
            (3, 'user', unanswered, unansweredAt),
          ])
            {
              'id': id,
              'session_id': '20261126_000000_abcdef',
              'role': role,
              'content': text,
              'timestamp': at,
              'active': 1,
              'display_kind': null,
              'display_metadata': null,
              'message_uid': 'uid-$id',
            },
        ];
        var rest = storedBefore;
        Map<String, dynamic> live() => {
          'session_id': 'runtime-live',
          'session_key': 'stored-chat',
          'messages': [
            for (final row in storedBefore)
              {
                'role': row['role'],
                'text': row['content'],
                'timestamp': row['timestamp'],
                'row_id': row['id'],
              },
          ],
          'inflight': {
            'user': unanswered,
            'assistant': '',
            'streaming': true,
          },
          'queued': null,
          'running': true,
          'turn_started_at': resendStart,
          'status': 'working',
        };
        final gateway = _SnapshotGateway()
          ..snapshot = _snapshot(live())
          ..deferredSnapshot = shape == 'defer_history'
              ? _snapshot({
                  ...live(),
                  'messages': <Object>[],
                  'messages_omitted': false,
                  'hydrating': false,
                  'message_count': 3,
                })
              : null;
        final chat = _chat(
          'queue-guard-resend-$shape',
          gateway,
          storedMessageLoader: (_, _) async => rest,
        );
        addTearDown(chat.dispose);
        await chat.loadMessages(expectedMessageCount: 3);
        expect(chat.isStreaming, isTrue, reason: 'the resent turn is live');

        // The producer stores the resent row; the live turn streams on.
        rest = [
          ...storedBefore,
          {
            ...storedBefore.last,
            'id': 4,
            'timestamp': resendStart + 0.049,
            'message_uid': 'uid-4',
          },
        ];
        gateway.emit(
          'message.delta',
          const {'text': 'RESEND-REPLY'},
          seq++,
          1,
          producer,
        );
        await Future<void>.delayed(const Duration(milliseconds: 200));

        expect(chat.isStreaming, isTrue);
        expect(
          shown(chat, unanswered),
          2,
          reason: 'the unanswered row and the live resend are two sends',
        );
        expect(gateway.submitPromptCalls, 0);
      });
    }
  });

  test(
    'loadMessages adopta turn_started_at top-level del Gateway real',
    () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-top-level-turn',
          'session_key': 'stored-chat',
          'messages': <Object>[],
          'running': true,
          'turn_started_at': 100.25,
          'inflight': {
            'user': 'turno vivo',
            'assistant': '',
            'streaming': true,
          },
        });
      final chat = _chat('resume-top-level-turn', gateway);
      addTearDown(chat.dispose);

      await chat.loadMessages();

      expect(
        chat.desktopTurnStartedAt,
        DateTime.fromMillisecondsSinceEpoch(100250, isUtc: true),
      );
    },
  );

  test('default runtime warmup never resumes a stored session', () async {
    final gateway = _SnapshotGateway()
      ..snapshot = _snapshot({
        'session_id': 'runtime-must-not-warm',
        'session_key': 'stored-chat',
        'messages': <Object>[],
      });
    final chat = _chat(
      'passive-runtime-warmup',
      gateway,
      allowUnownedDesktopSnapshotForTesting: false,
    );
    addTearDown(chat.dispose);

    expect(await chat.ensureDesktopRuntime(), isFalse);
    expect(gateway.resumeExistingCalls, 0);
    expect(gateway.resumeLegacyCalls, 0);
    expect(gateway.createCalls, 0);
    expect(chat.desktopRuntimeSessionId, isNull);
  });

  test(
    'compacted transcript rehydrates completion card on every reopen',
    () async {
      MockClient client() => MockClient(
        (_) async => http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'data': [
                {
                  'message_id': 'compacted-marker',
                  'role': 'user',
                  'content':
                      '[ASYNC DELEGATION BATCH COMPLETE — deleg_c0ffee12]',
                  'display_kind': 'async_delegation_complete',
                  'display_metadata': {
                    'delegation_id': 'deleg_c0ffee12',
                    'task_count': 1,
                    'completed_count': 1,
                    'failed_count': 0,
                    'subagent_ids': ['sa-compacted-one'],
                  },
                },
              ],
            }),
          ),
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        ),
      );

      for (var reopen = 0; reopen < 2; reopen++) {
        final chat = _chat(
          'compacted-reopen-$reopen',
          _SnapshotGateway(),
          allowUnownedDesktopSnapshotForTesting: false,
          client: client(),
        );
        await chat.loadMessages();

        final cards = chat.messages
            .map(historicalSubagentCompletionOf)
            .whereType<SubagentCompletionCardData>()
            .toList(growable: false);
        expect(cards, hasLength(1));
        expect(cards.single.subagentIds, ['sa-compacted-one']);
        expect(chat.subagentActivities, isEmpty);
        chat.dispose();
      }
    },
  );

  test(
    'warm loadMessages stays passive after an explicitly acquired runtime',
    () async {
      final gateway = _SnapshotGateway()
        ..createSnapshot = DesktopSessionSnapshot.fromJson(
          const {
            'session_id': 'runtime-warm-passive',
            'session_key': 'stored-warm-passive',
            'messages': <Object>[],
          },
          requestedStoredSessionId: '',
          created: true,
          method: 'session.create',
        )
        ..snapshot = DesktopSessionSnapshot.fromJson(
          const {
            'session_id': 'runtime-warm-passive',
            'session_key': 'stored-warm-passive',
            'messages': <Object>[],
          },
          requestedStoredSessionId: 'stored-warm-passive',
          created: false,
          method: 'session.resume',
        );
      final chat = _chat(
        'warm-passive-refresh',
        gateway,
        sessionId: 'mob-warm-passive',
        allowUnownedDesktopSnapshotForTesting: false,
        storedMessageLoader: (_, _) async => const [
          {'id': 1, 'role': 'user', 'content': 'durable'},
        ],
      );
      addTearDown(chat.dispose);
      chat.markStoredSessionMissing();

      expect(
        await chat.send(
          fullText: 'turno explícito',
          model: 'hermes-agent',
          history: const [],
        ),
        isTrue,
      );
      final resumesAfterExplicitSubmit = gateway.resumeExistingCalls;

      await chat.loadMessages(expectedMessageCount: 1);

      expect(gateway.resumeExistingCalls, resumesAfterExplicitSubmit);
      expect(
        chat.messages.where((message) => message['content'] == 'durable'),
        hasLength(1),
      );
    },
  );

  test(
    'test-only snapshot seam never authorizes passive runtime acquisition',
    () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-test-seam-must-not-bind',
          'session_key': 'stored-chat',
          'messages': <Object>[],
        });
      final chat = _chat('passive-test-seam', gateway);
      addTearDown(chat.dispose);

      expect(await chat.ensureDesktopRuntime(), isFalse);
      expect(gateway.resumeExistingCalls, 0);
      expect(gateway.resumeLegacyCalls, 0);
      expect(gateway.createCalls, 0);
      expect(chat.desktopRuntimeSessionId, isNull);
    },
  );

  test('ensureDesktopRuntime adopta turn_started_at top-level', () async {
    final gateway = _SnapshotGateway()
      ..snapshot = _snapshot({
        'session_id': 'runtime-ensure-top-level-turn',
        'session_key': 'stored-chat',
        'messages': <Object>[],
        'running': true,
        'turn_started_at': 200.5,
        'inflight': {'user': 'turno vivo', 'assistant': '', 'streaming': true},
      });
    final chat = _chat('ensure-top-level-turn', gateway);
    addTearDown(chat.dispose);

    expect(
      await chat.ensureDesktopRuntime(acquireForExplicitAction: true),
      isTrue,
    );
    expect(
      chat.desktopTurnStartedAt,
      DateTime.fromMillisecondsSinceEpoch(200500, isUtc: true),
    );
  });

  test('explicit cold-open compression acquires one runtime', () async {
    final gateway = _NativeCompressionGateway()
      ..snapshot = _snapshot({
        'session_id': 'runtime-explicit-compress',
        'session_key': 'stored-chat',
        'messages': <Object>[],
      })
      ..compressionResult = _nativeCompressionResult();
    final chat = _chat(
      'explicit-cold-compress',
      gateway,
      allowUnownedDesktopSnapshotForTesting: false,
      storedMessageLoader: (_, _) async => const <Map<String, dynamic>>[],
    );
    addTearDown(chat.dispose);

    final result = await chat.compressDesktopSession();

    expect(result.accepted, DesktopCommandAcceptance.accepted);
    expect(gateway.resumeExistingCalls, 1);
    expect(gateway.createCalls, 0);
    expect(gateway.compressSessionCalls, 1);
    expect(gateway.compressRuntimeId, 'runtime-explicit-compress');
  });

  test(
    'resume conserva un inflight nuevo que repite texto histórico',
    () async {
      const history = [
        {
          'id': 203187,
          'role': 'user',
          'content': 'continue',
          'timestamp': 1789167000.0,
        },
        {
          'id': 203188,
          'role': 'assistant',
          'content': 'turn finished',
          'finish_reason': 'stop',
        },
      ];
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-repeated-inflight',
          'session_key': 'stored-chat',
          'message_count': history.length,
          'messages': history,
          'inflight': {'user': 'continue', 'assistant': '', 'streaming': true},
          'running': true,
          'status': 'working',
        });
      final chat = _chat(
        'repeated-inflight',
        gateway,
        storedMessageLoader: (_, _) async => history,
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(expectedMessageCount: history.length);

      expect(
        chat.messages.where(
          (message) =>
              message['role'] == 'user' && message['content'] == 'continue',
        ),
        hasLength(2),
      );
    },
  );

  test(
    'messages_omitted vacío sin contador conserva completitud desconocida',
    () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-omitted-empty',
          'session_key': 'stored-chat',
          'messages': <Object>[],
          'messages_omitted': true,
        });
      final chat = _chat('resume-omitted-empty', gateway);
      addTearDown(chat.dispose);

      await chat.loadMessages();

      expect(chat.messages, isEmpty);
      expect(chat.hasEarlierMessages, isTrue);
    },
  );

  test(
    'fallo real al cargar página anterior queda marcado para recuperación UI',
    () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-omitted-failure',
          'session_key': 'stored-chat',
          'messages': <Object>[],
          'messages_omitted': true,
        });
      final chat = _chat('resume-omitted-failure', gateway);
      addTearDown(chat.dispose);

      await chat.loadMessages();
      expect(chat.hasEarlierMessages, isTrue);
      expect(chat.earlierMessagesLoadFailed, isFalse);

      expect(await chat.loadEarlierMessages(), isFalse);
      expect(chat.earlierMessagesLoadFailed, isTrue);
    },
  );

  test(
    'recovery rechaza inicios de turno contradictorios sin fallback previo',
    () async {
      const toolTail = <Map<String, dynamic>>[
        {
          'message_id': 'conflicting-turn-user',
          'role': 'user',
          'content': 'continúa el trabajo',
        },
        {
          'message_id': 'conflicting-turn-call',
          'role': 'assistant',
          'content': '',
          'tool_calls': [
            {
              'id': 'conflicting-turn-tool-call',
              'function': {'name': 'status', 'arguments': '{}'},
            },
          ],
        },
        {
          'message_id': 'conflicting-turn-result',
          'role': 'tool',
          'tool_call_id': 'conflicting-turn-tool-call',
          'content': 'trabajo parcial',
        },
      ];
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-conflicting-recovery-turn',
          'session_key': 'stored-chat',
          'messages': toolTail,
          'running': true,
          'turn_started_at': 300,
          'inflight': {
            'user': 'continúa el trabajo',
            'assistant': '',
            'streaming': true,
            'started_at': 301,
          },
        });
      final chat = _chat(
        'recovery-conflicting-turn',
        gateway,
        storedMessageLoader: (_, _) async => toolTail,
      );
      addTearDown(chat.dispose);
      chat.internalMessagesForTesting = toolTail.reversed
          .map(Map<String, dynamic>.of)
          .toList(growable: false);
      chat.messagesLoaded = true;
      chat.state = ChatPipelineState.completed;

      expect(await chat.reconcileAfterResume(), isTrue);
      expect(chat.desktopTurnStartedAt, isNull);
    },
  );

  test(
    'reconexión conserva redirected y queued sin pérdida ni duplicado',
    () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-reconnect-corrections',
          'session_key': 'stored-chat',
          // Desktop mantiene el turno vivo en `inflight`; no publica además
          // una fila durable sin ID para que Console la fusione por texto.
          'messages': <Map<String, dynamic>>[],
          'inflight': {
            'user': 'haz la auditoría',
            'corrections': ['y documéntala'],
            'assistant': 'trabajando',
            'streaming': true,
          },
          'queued': {'user': 'después publícala'},
          'running': true,
        });
      final chat = _chat(
        'resume-corrections',
        gateway,
        initialSteerProjections: const [
          (
            anchorUserOrdinal: 0,
            content: 'y documéntala',
            anchorUserContent: null,
          ),
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();
      final firstProjection = chat.messages
          .map(Map<String, dynamic>.from)
          .toList(growable: false);
      await chat.loadMessages();

      expect(chat.messages, firstProjection);
      expect(chat.messages.reversed.map((message) => message['content']), [
        'haz la auditoría',
        'trabajando',
        'y documéntala',
        'después publícala',
      ]);
      expect(
        chat.messages.where((message) => message['_steer'] == true),
        hasLength(1),
      );
      expect(chat.queuedMessages, isEmpty);
      expect(
        chat.messages.where((row) => row['content'] == 'después publícala'),
        hasLength(1),
      );
    },
  );

  test(
    'merge local conserva el offset autoritativo de la corrección',
    () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-correction-offset-merge',
          'session_key': 'stored-chat',
          'messages': <Map<String, dynamic>>[],
          'inflight': {
            'user': 'avanza',
            'assistant': 'Moving.Still.',
            'streaming': true,
            'corrections': ['más rápido'],
            'correction_offsets': [7],
          },
          'running': true,
        });
      final chat = _chat(
        'resume-correction-offset-merge',
        gateway,
        initialSteerProjections: const [
          (
            anchorUserOrdinal: 0,
            content: 'más rápido',
            anchorUserContent: null,
          ),
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();

      expect(chat.messages.reversed.map((message) => message['content']), [
        'avanza',
        'Moving.',
        'más rápido',
        'Still.',
      ]);
      expect(
        chat.messages.where((message) => message['content'] == 'más rápido'),
        hasLength(1),
      );
    },
  );

  test(
    'deduplicación de corrección autoritativa respeta el turno ancla',
    () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-correction-scope',
          'session_key': 'stored-chat',
          'message_count': 7,
          'messages': [
            {'role': 'user', 'content': 'primer turno'},
            {'role': 'assistant', 'content': 'Cerrado.'},
            {'role': 'user', 'content': 'segundo turno'},
            {
              'role': 'user',
              'content': 'cambio interno',
              'display_kind': 'model_switch',
            },
          ],
          'inflight': {
            'assistant': 'Moving.Still.',
            'streaming': true,
            'corrections': ['igual'],
            'correction_offsets': [7],
          },
          'running': true,
        });
      final chat = _chat(
        'resume-correction-scope',
        gateway,
        initialSteerProjections: const [
          (anchorUserOrdinal: 0, content: 'igual', anchorUserContent: null),
          (anchorUserOrdinal: 1, content: 'igual', anchorUserContent: null),
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();

      expect(chat.messages.reversed.map((message) => message['content']), [
        'primer turno',
        'igual',
        'Cerrado.',
        'segundo turno',
        'cambio interno',
        'Moving.',
        'igual',
        'Still.',
      ]);
      expect(
        chat.messages.where((message) => message['content'] == 'igual'),
        hasLength(2),
      );
    },
  );

  test(
    'prefetch REST pinta antes de resume y un snapshot vacío no lo borra',
    () async {
      final resumeGate = Completer<DesktopSessionSnapshot>();
      final gateway = _SnapshotGateway()..resumeGate = resumeGate;
      final chat = _chat(
        'resume-prefetch',
        gateway,
        client: MockClient(
          (_) async => http.Response(
            '{"data":[{"role":"user","content":"hola"},'
            '{"role":"assistant","content":"historial REST"}]}',
            200,
          ),
        ),
      );
      addTearDown(chat.dispose);
      final events = <ActiveChatEvent>[];
      final subscription = chat.changes.listen(events.add);
      addTearDown(subscription.cancel);
      var finished = false;

      final loading = chat
          .loadMessages(expectedMessageCount: 2)
          .whenComplete(() => finished = true);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(finished, isFalse);
      expect(chat.messagesLoaded, isTrue);
      expect(chat.assistantContent, 'historial REST');
      expect(events, contains(ActiveChatEvent.messagesHydrated));
      // El owner RPC es explícito, pero el perfil principal conserva el
      // transporte Gateway en vez de depender de credenciales Dashboard.
      expect(gateway.lastResumeProfile, 'default');
      // REST carga antes el contenido, pero no conserva metadata editorial;
      // una sesión no vacía debe pedir el transcript completo al Gateway.
      expect(gateway.lastResumeOmitMessages, isFalse);

      resumeGate.complete(
        _snapshot({
          'session_id': 'runtime-prefetch',
          'session_key': 'stored-chat',
          'message_count': 2,
          'messages': <Object>[],
          'messages_omitted': true,
        }),
      );
      await loading;

      expect(chat.assistantContent, 'historial REST');
      expect(chat.messages, hasLength(2));
      expect(chat.hasDesktopRuntime, isTrue);
      expect(gateway.lastResumeOmitMessages, isFalse);
    },
  );

  test('sesión no vacía rechaza REST y resume vacíos', () async {
    final gateway = _SnapshotGateway()
      ..snapshot = _snapshot({
        'session_id': 'runtime-empty',
        'session_key': 'stored-chat',
        'message_count': 2,
        'messages': <Object>[],
      });
    final chat = _chat(
      'resume-empty-guard',
      gateway,
      client: MockClient((_) async => http.Response('{"data":[]}', 200)),
    );
    addTearDown(chat.dispose);

    await expectLater(
      chat.loadMessages(expectedMessageCount: 2),
      throwsA(isA<StateError>()),
    );

    expect(chat.messages, isEmpty);
    expect(chat.messagesLoaded, isFalse);
    expect(gateway.lastResumeOmitMessages, isFalse);
  });

  test(
    'resume rápido pinta sin esperar a REST y REST conserva precedencia final',
    () async {
      final restGate = Completer<List<Map<String, dynamic>>>();
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-fast-resume',
          'session_key': 'stored-chat',
          'message_count': 2,
          'messages': [
            {'role': 'user', 'content': 'hola desde resume'},
            {'role': 'assistant', 'content': 'snapshot rápido'},
          ],
        });
      final chat = _chat(
        'resume-first',
        gateway,
        storedMessageLoader: (_, _) => restGate.future,
      );
      addTearDown(chat.dispose);
      final hydrated = chat.changes.firstWhere(
        (event) => event == ActiveChatEvent.messagesHydrated,
      );
      var finished = false;

      final loading = chat
          .loadMessages(expectedMessageCount: 2)
          .whenComplete(() => finished = true);
      await hydrated.timeout(const Duration(seconds: 1));

      expect(finished, isFalse);
      expect(chat.assistantContent, 'snapshot rápido');
      expect(gateway.lastResumeOmitMessages, isFalse);

      restGate.complete([
        {'role': 'user', 'content': 'hola desde REST'},
        {'role': 'assistant', 'content': 'REST autoritativo'},
      ]);
      await loading;

      expect(chat.assistantContent, 'REST autoritativo');
      expect(chat.messages, hasLength(2));
      expect(gateway.resumeExistingCalls, 1);
    },
  );

  test(
    'REST conserva su contenido y resume aporta metadata editorial durable',
    () async {
      const raw = '[ASYNC DELEGATION BATCH COMPLETE — deleg_real]';
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-display-metadata',
          'session_key': 'stored-chat',
          'message_count': 2,
          'messages': [
            {
              'message_id': 'deleg-real-user',
              'role': 'user',
              'content': raw,
              'display_kind': 'async_delegation_complete',
              'display_metadata': {
                'task_count': 2,
                'completed_count': 2,
                'failed_count': 0,
                'duration_seconds': 18,
              },
            },
            {
              'message_id': 'deleg-real-answer',
              'role': 'assistant',
              'content': 'Respuesta snapshot',
            },
          ],
        })
        // El Gateway real cumple omit_messages: no devuelve precisamente la
        // metadata editorial que REST omite. El fake debe respetar el contrato
        // para que la prueba pueda detectar el muro ASYNC DELEGATION.
        ..omittedSnapshot = _snapshot({
          'session_id': 'runtime-display-metadata',
          'session_key': 'stored-chat',
          'message_count': 2,
          'messages': <Object>[],
          'messages_omitted': true,
        });
      final chat = _chat(
        'resume-display-metadata',
        gateway,
        storedMessageLoader: (_, _) async => [
          {'message_id': 'deleg-real-user', 'role': 'user', 'content': raw},
          {
            'message_id': 'deleg-real-answer',
            'role': 'assistant',
            'content': 'Respuesta REST autoritativa',
          },
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(expectedMessageCount: 2);

      expect(
        gateway.lastResumeOmitMessages,
        isFalse,
        reason:
            'REST no conserva display_kind/display_metadata; session.resume debe '
            'entregar el transcript editorial aunque el prefetch ya haya acabado',
      );
      expect(chat.assistantContent, 'Respuesta REST autoritativa');
      final event = chat.messages.singleWhere(
        (message) => message['content'] == raw,
      );
      expect(event['display_kind'], 'async_delegation_complete');
      expect(event['display_metadata'], {
        'task_count': 2,
        'completed_count': 2,
        'failed_count': 0,
        'duration_seconds': 18,
      });
      final projection = ChatRenderProjection.build(chat.messages);
      expect(projection.visibleUserCount, 0);
      expect(projection.units.last, isA<ChatMessageUnitPlan>());
    },
  );

  test(
    'sesión existente con contador desconocido no omite historial',
    () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-unknown-count',
          'session_key': 'stored-chat',
          'message_count': 2,
          'messages': [
            {'role': 'user', 'content': 'Pregunta recuperada'},
            {'role': 'assistant', 'content': 'Respuesta recuperada'},
          ],
        })
        ..omittedSnapshot = _snapshot({
          'session_id': 'runtime-unknown-count',
          'session_key': 'stored-chat',
          'message_count': 2,
          'messages': <Object>[],
          'messages_omitted': true,
        });
      final chat = _chat(
        'resume-unknown-count',
        gateway,
        storedMessageLoader: (_, _) async => <Map<String, dynamic>>[],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(expectedMessageCount: 0);

      expect(gateway.lastResumeOmitMessages, isFalse);
      expect(gateway.lastResumeDeferHistory, isTrue);
      expect(
        chat.messages.map((message) => message['content']),
        containsAll(['Pregunta recuperada', 'Respuesta recuperada']),
      );
    },
  );

  test(
    'cold open hydrating coalesces the identical REST transcript read',
    () async {
      var restGets = 0;
      final firstGetEntered = Completer<void>();
      final firstGetRelease = Completer<void>();
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-heavy-open',
          'session_key': 'stored-chat',
          'message_count': 2,
          'messages': <Object>[],
        })
        ..deferredSnapshot = _snapshot({
          'session_id': 'runtime-heavy-open',
          'session_key': 'stored-chat',
          'message_count': 2,
          'hydrating': true,
          'messages': <Object>[],
        });
      final chat = _chat(
        'heavy-open-dedup',
        gateway,
        client: MockClient((request) async {
          expect(request.method, 'GET');
          expect(request.url.path, '/api/sessions/stored-chat/messages');
          expect(request.url.queryParameters, {
            'limit': '${ActiveChat.authoritativeTranscriptPageSize}',
            'order': 'latest',
            'offset': '0',
            'include_compacted': 'true',
          });
          restGets += 1;
          if (restGets == 1) {
            firstGetEntered.complete();
            await firstGetRelease.future;
          }
          return http.Response(
            '{"data":[{"role":"user","content":"pregunta pesada"},'
            '{"role":"assistant","content":"respuesta pesada"}]}',
            200,
          );
        }),
      );
      addTearDown(chat.dispose);

      final loading = chat.loadMessages(expectedMessageCount: 2);
      await firstGetEntered.future;
      for (
        var attempt = 0;
        attempt < 20 && !chat.isHydratingDesktopHistory;
        attempt++
      ) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(chat.isHydratingDesktopHistory, isTrue);
      gateway.emit('session.resume_progress', const {
        'status': 'complete',
        'message_count': 2,
      });
      for (var attempt = 0; attempt < 20 && restGets == 1; attempt++) {
        await Future<void>.delayed(Duration.zero);
      }

      expect(restGets, 1);
      firstGetRelease.complete();
      await loading;

      expect(restGets, 1);
      expect(chat.messages.map((message) => message['content']), [
        'respuesta pesada',
        'pregunta pesada',
      ]);
      expect(ChatRenderProjection.build(chat.messages).units, hasLength(2));
    },
  );

  test('REST repara marker editorial mientras resume 0.20 hidrata', () async {
    const raw = '[ASYNC DELEGATION BATCH COMPLETE — deleg_0d84d484]';
    final gateway = _SnapshotGateway()
      ..snapshot = _snapshot({
        'session_id': 'runtime-display-deferred',
        'session_key': 'stored-chat',
        'message_count': 2,
        'messages': [
          {
            'role': 'user',
            'content': raw,
            'display_kind': 'async_delegation_complete',
          },
          {'role': 'assistant', 'content': 'Respuesta snapshot'},
        ],
      })
      ..deferredSnapshot = _snapshot({
        'session_id': 'runtime-display-deferred',
        'session_key': 'stored-chat',
        'message_count': 2,
        'hydrating': true,
        'messages': <Object>[],
      });
    final chat = _chat(
      'resume-display-deferred',
      gateway,
      storedMessageLoader: (_, _) async => [
        {'role': 'user', 'content': raw},
        {'role': 'assistant', 'content': 'Respuesta REST autoritativa'},
      ],
    );
    addTearDown(chat.dispose);

    await chat.loadMessages(expectedMessageCount: 2);

    expect(gateway.lastResumeDeferHistory, isTrue);
    final event = chat.messages.singleWhere(
      (message) => message['content'] == raw,
    );
    expect(event['display_kind'], 'async_delegation_complete');
    expect(event['display_metadata'], isNull);
    final projection = ChatRenderProjection.build(chat.messages);
    expect(projection.visibleUserCount, 0);
    expect(projection.units.last, isA<ChatMessageUnitPlan>());
  });

  test('perfil llega tanto a Dashboard REST como a session.resume', () async {
    final requestedProfiles = <String>[];
    final gateway = _SnapshotGateway()
      ..snapshot = _snapshot({
        'session_id': 'runtime-profile',
        'session_key': 'stored-chat',
        'message_count': 2,
        'messages': <Object>[],
      });
    final chat = _chat(
      'resume-profile',
      gateway,
      storedMessageLoader: (sessionId, profile) async {
        expect(sessionId, 'stored-chat');
        requestedProfiles.add(profile);
        return [
          {'role': 'user', 'content': 'perfil'},
          {'role': 'assistant', 'content': 'aislado'},
        ];
      },
    );
    addTearDown(chat.dispose);

    await chat.loadMessages(expectedMessageCount: 2, profile: 'research');

    expect(gateway.lastResumeProfile, 'research');
    expect(requestedProfiles, ['research']);

    chat.internalMessagesForTesting = [
      {'role': 'assistant', 'content': '', '_pipeline': true},
      {'role': 'user', 'content': 'perfil'},
    ];
    expect(await chat.reconcileAfterResume(), isTrue);
    expect(requestedProfiles, ['research', 'research']);
  });

  test('storedSessionId no cruza perfiles por un alias coincidente', () async {
    final service = ActiveChatService();
    final connection = _connection('profile-alias');
    final firstGateway = _SnapshotGateway()
      ..snapshot = _snapshot({
        'session_id': 'runtime-profile-a',
        'session_key': 'shared-stored-id',
        'info': {'lineage_root_id': 'mobile-profile-a'},
        'messages': <Object>[],
      });
    final first = service.attach(
      connection: connection,
      sessionId: 'mobile-profile-a',
      sessionTitle: 'Perfil A',
      sessionProfile: 'profile-a',
      desktopGateway: firstGateway,
      storedMessageLoader: (_, _) async => <Map<String, dynamic>>[],
    );

    expect(
      await first.ensureDesktopRuntime(acquireForExplicitAction: true),
      isTrue,
    );
    await first.loadMessages(profile: 'profile-a');
    expect(first.storedSessionId, 'shared-stored-id');

    final second = service.attach(
      connection: connection,
      sessionId: 'shared-stored-id',
      sessionTitle: 'Perfil B',
      sessionProfile: 'profile-b',
      desktopGateway: _SnapshotGateway(),
      storedMessageLoader: (_, _) async => <Map<String, dynamic>>[],
    );

    expect(second, isNot(same(first)));
    expect(second.sessionProfile, 'profile-b');
    expect(
      service.of(connection.id, 'shared-stored-id', profile: 'profile-a'),
      same(first),
    );
    expect(
      service.of(connection.id, 'shared-stored-id', profile: 'profile-b'),
      same(second),
    );
    expect(service.of(connection.id, 'shared-stored-id'), isNull);
    service.dispose();
  });

  test(
    'borrador móvil no hace lecturas y el primer submit crea sin resume',
    () async {
      var restReads = 0;
      final gateway = _SnapshotGateway()
        ..createSnapshot = DesktopSessionSnapshot.fromJson(
          const {
            'session_id': 'runtime-created',
            'session_key': 'stored-created',
            'messages': <Object>[],
          },
          requestedStoredSessionId: '',
          created: true,
          method: 'session.create',
        );
      final chat = _chat(
        'mobile-draft',
        gateway,
        sessionId: 'mob-123-test',
        storedMessageLoader: (_, _) async {
          restReads += 1;
          return const [];
        },
      );
      addTearDown(chat.dispose);

      chat.markStoredSessionMissing();
      await chat.loadMessages();

      expect(restReads, 0);
      expect(gateway.resumeExistingCalls, 0);
      expect(gateway.resumeLegacyCalls, 0);

      final accepted = await chat.send(
        fullText: 'primer mensaje',
        model: 'hermes-agent',
        history: const [],
      );

      expect(accepted, isTrue);
      expect(gateway.createCalls, 1);
      expect(gateway.resumeExistingCalls, 0);
      expect(gateway.resumeLegacyCalls, 0);
      expect(chat.storedSessionId, 'stored-created');
      expect(chat.storedSessionKnownMissing, isFalse);
    },
  );

  test('dos cargas fuera de orden no dejan aterrizar la más antigua', () async {
    final resumeFirst = Completer<DesktopSessionSnapshot>();
    final resumeSecond = Completer<DesktopSessionSnapshot>();
    final restFirst = Completer<List<Map<String, dynamic>>>();
    final restSecond = Completer<List<Map<String, dynamic>>>();
    var restCalls = 0;
    final gateway = _SnapshotGateway()
      ..resumeGates.addAll([resumeFirst, resumeSecond])
      ..resumeEntered = Completer<void>();
    final chat = _chat(
      'resume-epoch',
      gateway,
      storedMessageLoader: (_, _) {
        restCalls += 1;
        return restCalls == 1 ? restFirst.future : restSecond.future;
      },
    );
    addTearDown(chat.dispose);

    final oldLoad = chat.loadMessages(expectedMessageCount: 2);
    await gateway.resumeEntered!.future;
    gateway.resumeEntered = Completer<void>();
    final newLoad = chat.loadMessages(expectedMessageCount: 2);
    await gateway.resumeEntered!.future;

    resumeSecond.complete(
      _snapshot({
        'session_id': 'runtime-new',
        'session_key': 'stored-chat',
        'message_count': 2,
        'messages': <Object>[],
      }),
    );
    restSecond.complete([
      {'role': 'user', 'content': 'nuevo prompt'},
      {'role': 'assistant', 'content': 'nuevo resultado'},
    ]);
    await newLoad;

    resumeFirst.complete(
      _snapshot({
        'session_id': 'runtime-old',
        'session_key': 'stored-chat',
        'message_count': 2,
        'messages': <Object>[],
      }),
    );
    restFirst.complete([
      {'role': 'user', 'content': 'viejo prompt'},
      {'role': 'assistant', 'content': 'viejo resultado'},
    ]);
    await oldLoad;

    expect(chat.assistantContent, 'nuevo resultado');
    expect(chat.messages, hasLength(2));
  });

  test(
    'la reparación local conserva junta la pareja usuario y error',
    () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-error-pair',
          'session_key': 'stored-chat',
          'message_count': 2,
          'messages': <Object>[],
        });
      final chat = _chat(
        'resume-error-pair',
        gateway,
        storedMessageLoader: (_, _) async => [
          {'role': 'user', 'content': 'turno anterior'},
          {'role': 'assistant', 'content': 'respuesta anterior'},
        ],
      );
      addTearDown(chat.dispose);
      chat.internalMessagesForTesting = [
        {
          'role': 'assistant_error',
          'content': 'sin conexión',
          '_prompt': 'mensaje sin persistir',
        },
        {'role': 'user', 'content': 'mensaje sin persistir'},
      ];

      await chat.loadMessages(expectedMessageCount: 2);

      expect(chat.messages[0]['role'], 'assistant_error');
      expect(chat.messages[1]['role'], 'user');
      expect(chat.messages[1]['content'], 'mensaje sin persistir');
      expect(
        chat.messages.where(
          (message) => message['content'] == 'mensaje sin persistir',
        ),
        hasLength(1),
      );
    },
  );

  group('rec-error: fallo retenido tras un final durable', () {
    // Hermes keeps a failed inflight until the next turn starts. Raised after
    // the final reply was persisted (post-turn exception: inflight already
    // cleared, so `user` is empty) or by a failed runtime-event turn, it is
    // reported on every resume and every device below the durable final.
    List<Map<String, dynamic>> durableTurn() => [
      {
        'id': 1,
        'role': 'user',
        'content': 'revisa el parche',
        'timestamp': 1000,
      },
      {
        'id': 2,
        'role': 'assistant',
        'content': 'He comprobado el parche.',
        'timestamp': 1001,
      },
    ];

    DesktopSessionSnapshot retainedFailure(
      String runtime, {
      String user = '',
      bool withMessages = true,
      num? startedAt,
      String error = 'AttributeError: post-turn bookkeeping failed',
    }) => _snapshot({
      'session_id': runtime,
      'session_key': 'stored-chat',
      if (withMessages) 'messages': durableTurn(),
      'running': false,
      'status': 'idle',
      'inflight': {
        'user': user,
        'assistant': '',
        'streaming': false,
        'error': error,
        'status': 'error',
        'recoverable': true,
        'started_at': ?startedAt,
      },
    });

    void expectSettled(ActiveChat chat) {
      expect(
        chat.messages.where((row) => row['role'] == 'assistant_error'),
        isEmpty,
      );
      expect(
        chat.messages.where(
          (row) => row['content'] == 'He comprobado el parche.',
        ),
        hasLength(1),
      );
      expect(chat.messages.first['content'], 'He comprobado el parche.');
      expect(chat.state, isNot(ChatPipelineState.failed));
      expect(chat.isStreaming, isFalse);
    }

    for (final (label, user, startedAt) in [
      ('sin prompt (excepción tras el final)', '', null),
      // Same prompt: settled only because it began before the saved final.
      ('con el mismo prompt', 'revisa el parche', 1000),
    ]) {
      test('(a/c) abrir en frío o en otro cliente: $label', () async {
        final gateway = _SnapshotGateway()
          ..snapshot = retainedFailure(
            'runtime-settled-cold',
            user: user,
            startedAt: startedAt,
          );
        final chat = _chat(
          'settled-cold-${user.length}',
          gateway,
          storedMessageLoader: (_, _) async => durableTurn(),
        );
        addTearDown(chat.dispose);

        await chat.loadMessages(expectedMessageCount: 2);

        expectSettled(chat);
      });
    }

    test('(a) historial diferido (defer_history): sin Error al hidratar',
        () async {
      final deferred = _snapshot({
        'session_id': 'runtime-settled-deferred',
        'session_key': 'stored-chat',
        'messages': <Object>[],
        'message_count': 2,
        'hydrating': true,
        'running': false,
        'status': 'idle',
        'inflight': {
          'user': '',
          'assistant': '',
          'streaming': false,
          'error': 'AttributeError: post-turn bookkeeping failed',
          'status': 'error',
          'recoverable': true,
        },
      });
      final gateway = _SnapshotGateway()
        ..snapshot = deferred
        ..deferredSnapshot = deferred;
      final chat = _chat(
        'settled-deferred',
        gateway,
        storedMessageLoader: (_, _) async => durableTurn(),
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(expectedMessageCount: 2);

      expectSettled(chat);
    });

    test('(a) un Error retenido de una versión anterior se retira al reabrir',
        () async {
      final gateway = _SnapshotGateway()
        ..snapshot = retainedFailure('runtime-settled-legacy-card');
      final chat = _chat(
        'settled-legacy-card',
        gateway,
        storedMessageLoader: (_, _) async => durableTurn(),
      );
      addTearDown(chat.dispose);
      chat.internalMessagesForTesting = [
        {
          'role': 'assistant_error',
          'content': 'No se pudo recuperar el turno. Inténtalo de nuevo.',
          '_prompt': 'revisa el parche',
        },
        ...durableTurn().reversed,
      ];

      await chat.loadMessages(expectedMessageCount: 2);

      expectSettled(chat);
    });

    test('(b) volver de segundo plano reconcilia sin Error', () async {
      final gateway = _SnapshotGateway()
        ..snapshot = retainedFailure('runtime-settled-resume');
      final chat = _chat(
        'settled-resume',
        gateway,
        storedMessageLoader: (_, _) async => durableTurn(),
      );
      addTearDown(chat.dispose);
      await chat.loadMessages(expectedMessageCount: 2);
      gateway.snapshot = retainedFailure(
        'runtime-settled-resume-2',
        withMessages: false,
      );

      await chat.reconcileAfterResume();

      expectSettled(chat);
    });

    test('(d) el turno de evento de 3 subagentes asíncronos que falla no '
        'deja Error', () async {
      const marker = '[ASYNC DELEGATION COMPLETE — deleg_0a1b2c3d]';
      final rows = [
        ...durableTurn().take(1),
        {
          'id': 10,
          'role': 'assistant',
          'content': '',
          'tool_calls': [
            {
              'id': 'call-rec',
              'type': 'function',
              'function': {'name': 'delegate_task', 'arguments': '{}'},
            },
          ],
        },
        {
          'id': 11,
          'role': 'tool',
          'tool_call_id': 'call-rec',
          'tool_name': 'delegate_task',
          'content': jsonEncode({
            'status': 'dispatched',
            'delegation_id': 'deleg_0a1b2c3d',
            'subagent_ids': ['sa-rec-1', 'sa-rec-2', 'sa-rec-3'],
          }),
        },
        {...durableTurn()[1], 'id': 12},
        {
          'id': 13,
          'role': 'user',
          'content': '$marker\n3 tareas terminadas',
          'display_kind': 'async_delegation_complete',
          'display_metadata': {
            'delegation_id': 'deleg_0a1b2c3d',
            'task_count': 3,
            'completed_count': 3,
            'failed_count': 0,
          },
        },
      ];
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-settled-async',
          'session_key': 'stored-chat',
          'messages': rows,
          'running': false,
          'status': 'idle',
          'inflight': {
            'user': '$marker\n3 tareas terminadas',
            'assistant': '',
            'streaming': false,
            'error': 'provider error',
            'status': 'error',
            'recoverable': true,
          },
        });
      final chat = _chat(
        'settled-async',
        gateway,
        storedMessageLoader: (_, _) async => rows,
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(expectedMessageCount: rows.length);

      expect(
        chat.messages.where((row) => row['role'] == 'assistant_error'),
        isEmpty,
      );
      expect(chat.state, isNot(ChatPipelineState.failed));
      expect(
        chat.messages.where(
          (row) => row['content'] == 'He comprobado el parche.',
        ),
        hasLength(1),
      );
    });

    // Two identical «sí»: the second was never saved (busy session, a
    // dispatcher exception, a failed start). Its failure names the text of
    // the saved one; on a device that did not send it (another phone, a new
    // install) only its start time tells them apart.
    group('dos «sí» iguales, el segundo nunca se guardó', () {
      List<Map<String, dynamic>> yesTurn() => [
        {'id': 1, 'role': 'user', 'content': 'sí', 'timestamp': 1000},
        {'id': 2, 'role': 'assistant', 'content': 'Hecho.', 'timestamp': 1001},
      ];

      DesktopSessionSnapshot failedSecondYes(
        String runtime, {
        num? startedAt,
        bool withMessages = true,
      }) => _snapshot({
        'session_id': runtime,
        'session_key': 'stored-chat',
        if (withMessages) 'messages': yesTurn(),
        'running': false,
        'status': 'idle',
        'inflight': {
          'user': 'sí',
          'assistant': '',
          'streaming': false,
          'error': 'Your message was not processed',
          'status': 'error',
          'recoverable': true,
          'started_at': ?startedAt,
        },
      });

      void expectRetryable(ActiveChat chat) {
        expect(chat.state, ChatPipelineState.failed);
        expect(chat.messages.first['role'], 'assistant_error');
        expect(chat.messages.first['recoverable'], isTrue);
        expect(
          chat.messages.where(
            (row) => row['role'] == 'user' && row['content'] == 'sí',
          ),
          hasLength(2),
          reason: 'the unsaved «sí» stays visible above its Error',
        );
        expect(
          chat.messages.where((row) => row['content'] == 'Hecho.'),
          hasLength(1),
        );
      }

      for (final (label, startedAt) in [
        ('empezó después del final guardado', 1005),
        ('sin hora de inicio', null),
      ]) {
        test('abrir en frío: $label', () async {
          final gateway = _SnapshotGateway()
            ..snapshot = failedSecondYes(
              'runtime-yes-cold-${startedAt ?? 0}',
              startedAt: startedAt,
            );
          final chat = _chat(
            'yes-cold-${startedAt ?? 0}',
            gateway,
            storedMessageLoader: (_, _) async => yesTurn(),
          );
          addTearDown(chat.dispose);

          await chat.loadMessages(expectedMessageCount: 2);

          expectRetryable(chat);
        });
      }

      test('el mismo «sí» que empezó antes de su final sigue resuelto',
          () async {
        final gateway = _SnapshotGateway()
          ..snapshot = failedSecondYes('runtime-yes-settled', startedAt: 1000);
        final chat = _chat(
          'yes-settled',
          gateway,
          storedMessageLoader: (_, _) async => yesTurn(),
        );
        addTearDown(chat.dispose);

        await chat.loadMessages(expectedMessageCount: 2);

        expect(
          chat.messages.where((row) => row['role'] == 'assistant_error'),
          isEmpty,
        );
        expect(chat.state, isNot(ChatPipelineState.failed));
        expect(chat.messages.first['content'], 'Hecho.');
      });
    });

    test('un fallo real sin final durable conserva Error y Reintentar',
        () async {
      final rows = [
        ...durableTurn(),
        {'id': 3, 'role': 'user', 'content': 'revisa el parche', 'timestamp': 1002},
      ];
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-genuine-failure',
          'session_key': 'stored-chat',
          'messages': rows,
          'running': false,
          'status': 'idle',
          'inflight': {
            'user': 'revisa el parche',
            'assistant': '',
            'streaming': false,
            'error': 'Rate limited by the provider',
            'status': 'error',
            'recoverable': true,
          },
        });
      final chat = _chat(
        'genuine-failure',
        gateway,
        storedMessageLoader: (_, _) async => rows,
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(expectedMessageCount: rows.length);

      expect(chat.state, ChatPipelineState.failed);
      expect(chat.messages.first['role'], 'assistant_error');
      expect(
        chat.messages.first['content'],
        'No se pudo recuperar el turno. Inténtalo de nuevo.',
      );
      expect(chat.messages.first['recoverable'], isTrue);
    });
  });

  test('resume retenido fallido deja el chat terminal y recuperable', () async {
    final gateway = _SnapshotGateway()
      ..snapshot = _snapshot({
        'session_id': 'runtime-retained-failure',
        'session_key': 'stored-chat',
        'messages': <Object>[],
        'running': false,
        'status': 'idle',
        'inflight': {
          'user': 'haz la tarea',
          'assistant': 'respuesta parcial',
          'streaming': false,
          'error': 'StateError: /home/private-user/secret failed: 500',
          'status': 'error',
          'recoverable': true,
        },
      });
    final chat = _chat(
      'resume-retained-failure',
      gateway,
      client: MockClient((_) async => http.Response('{"data":[]}', 200)),
    );
    addTearDown(chat.dispose);

    await chat.loadMessages();

    expect(chat.state, ChatPipelineState.failed);
    expect(chat.isStreaming, isFalse);
    expect(chat.messages.map((message) => message['role']), [
      'assistant_error',
      'assistant',
      'user',
    ]);
    expect(
      chat.messages.first['content'],
      'No se pudo recuperar el turno. Inténtalo de nuevo.',
    );
    expect(
      chat.messages.first['content'],
      isNot(contains('/home/private-user')),
    );
    expect(chat.messages.first['error'], isNot(contains('/home/private-user')));
    expect(chat.messages.first['recoverable'], isTrue);
    expect(chat.messages[1]['content'], 'respuesta parcial');
    expect(chat.messages[1]['_cancelled'], isTrue);
  });

  test(
    'resume retenido fallido conserva el error_surface con su restablecimiento',
    () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-retained-surface',
          'session_key': 'stored-chat',
          'messages': <Object>[],
          'running': false,
          'status': 'idle',
          'inflight': {
            'user': 'haz la tarea',
            'assistant': '',
            'streaming': false,
            'error': 'Rate limited by the provider',
            'status': 'error',
            'recoverable': true,
            'error_surface': {
              'layer': 'provider',
              'code': 'rate_limit',
              'retryable': true,
              'resets_at': 1790000000.5,
              'message': 'Try again later',
            },
          },
        });
      final chat = _chat(
        'resume-retained-surface',
        gateway,
        client: MockClient((_) async => http.Response('{"data":[]}', 200)),
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();

      expect(chat.messages.first['role'], 'assistant_error');
      expect(chat.messages.first['_errorSurface'], {
        'layer': 'provider',
        'code': 'rate_limit',
        'retryable': true,
        'message': 'Try again later',
        'resets_at': 1790000000.5,
      });
    },
  );

  test(
    'reanudación recupera un turno durable tras agotar la ventana offline',
    () async {
      final gateway = _SnapshotGateway();
      final chat = _chat(
        'resume-after-offline-budget',
        gateway,
        storedMessageLoader: (_, _) async => [
          {'role': 'user', 'content': 'espera y responde'},
          {'role': 'assistant', 'content': 'respuesta durable final'},
        ],
      );
      addTearDown(chat.dispose);
      chat.internalMessagesForTesting = [
        {
          'role': 'assistant_error',
          'content': 'No se pudo recuperar el turno. Inténtalo de nuevo.',
          '_prompt': 'espera y responde',
          '_awaitingDurableTurnRecovery': true,
        },
        {'role': 'user', 'content': 'espera y responde'},
      ];
      chat.messagesLoaded = true;
      chat.state = ChatPipelineState.failed;

      final changed = await chat.reconcileAfterResume();

      expect(changed, isTrue);
      expect(chat.state, ChatPipelineState.completed);
      expect(chat.messages.first['role'], 'assistant');
      expect(chat.messages.first['content'], 'respuesta durable final');
      expect(
        chat.messages.where((message) => message['role'] == 'assistant_error'),
        isEmpty,
      );
    },
  );

  test(
    'reanudación de app no sustituye el turno local por REST vacío',
    () async {
      final gateway = _SnapshotGateway();
      final chat = _chat(
        'resume-app-empty',
        gateway,
        client: MockClient((_) async => http.Response('{"data":[]}', 200)),
      );
      addTearDown(chat.dispose);
      chat.internalMessagesForTesting = [
        {'role': 'assistant', 'content': '', '_pipeline': true},
        {'role': 'user', 'content': 'conservar esta conversación'},
      ];
      final before = chat.messages;

      final changed = await chat.reconcileAfterResume();

      expect(changed, isFalse);
      expect(chat.messages, same(before));
      expect(chat.messages, hasLength(2));
    },
  );

  test(
    'cold open converges from roster absence to one durable final refresh',
    () async {
      const toolTail = <Map<String, dynamic>>[
        {
          'message_id': 'roster-final-user',
          'role': 'user',
          'content': 'espera el resultado',
        },
        {
          'message_id': 'roster-final-reasoning',
          'role': 'assistant',
          'content': '',
          'reasoning': 'Esperando el proceso.',
          'tool_calls': [
            {
              'id': 'roster-final-call',
              'function': {'name': 'shell', 'arguments': '{}'},
            },
          ],
        },
        {
          'message_id': 'roster-final-tool',
          'role': 'tool',
          'tool_call_id': 'roster-final-call',
          'content': 'proceso iniciado',
        },
      ];
      var durableTranscript = toolTail;
      var transcriptReads = 0;
      final gateway = _SnapshotGateway()
        ..activitySupported = true
        ..activeSessionList = const DesktopActiveSessionList(
          sessions: [
            DesktopActiveSession(
              runtimeSessionId: 'runtime-roster-final',
              storedSessionId: 'stored-chat',
              status: 'working',
            ),
          ],
        )
        ..snapshot = _snapshot({
          'session_id': 'runtime-roster-final',
          'session_key': 'stored-chat',
          'messages': toolTail,
          'turn_started_at': 100.0,
          'inflight': {
            'user': 'espera el resultado',
            'assistant': '',
            'streaming': true,
          },
          'running': true,
          'status': 'working',
        });
      final chat = _chat(
        'roster-final-refresh',
        gateway,
        storedMessageLoader: (_, _) async {
          transcriptReads += 1;
          return durableTranscript;
        },
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();
      expect(chat.isStreaming, isTrue);
      await chat.refreshPassiveRemoteActivity();

      durableTranscript = const [
        ...toolTail,
        {
          'message_id': 'roster-final-assistant',
          'role': 'assistant',
          'content': 'resultado durable final',
        },
      ];
      gateway.activeSessionList = const DesktopActiveSessionList();
      await chat.refreshPassiveRemoteActivity();
      expect(chat.isStreaming, isTrue);
      await chat.refreshPassiveRemoteActivity();

      expect(chat.state, ChatPipelineState.completed);
      expect(chat.isStreaming, isFalse);
      expect(chat.assistantContent, 'resultado durable final');
      expect(transcriptReads, 2);
    },
  );

  test(
    'failed cold resume settles from durable final and authoritative absence',
    () async {
      const toolTail = <Map<String, dynamic>>[
        {
          'message_id': 'unbound-final-user',
          'role': 'user',
          'content': 'continúa aunque cierre la app',
        },
        {
          'message_id': 'unbound-final-reasoning',
          'role': 'assistant',
          'content': '',
          'reasoning': 'Trabajo en curso.',
          'tool_calls': [
            {
              'id': 'unbound-final-call',
              'function': {'name': 'shell', 'arguments': '{}'},
            },
          ],
        },
        {
          'message_id': 'unbound-final-tool',
          'role': 'tool',
          'tool_call_id': 'unbound-final-call',
          'content': 'proceso iniciado',
        },
      ];
      var durableTranscript = toolTail;
      var transcriptReads = 0;
      final gateway = _SnapshotGateway()
        ..activitySupported = true
        ..activeSessionList = const DesktopActiveSessionList()
        ..resumeExistingError = StateError('core read unavailable');
      final chat = _chat(
        'unbound-final-refresh',
        gateway,
        storedMessageLoader: (_, _) async {
          transcriptReads += 1;
          return durableTranscript;
        },
      );
      addTearDown(chat.dispose);
      chat.state = ChatPipelineState.connecting;

      await chat.loadMessages();
      expect(chat.desktopRuntimeSessionId, isNull);
      expect(chat.isStreaming, isTrue);

      durableTranscript = const [
        ...toolTail,
        {
          'message_id': 'unbound-final-assistant',
          'role': 'assistant',
          'content': 'la app volvió y el turno terminó',
        },
      ];
      await chat.refreshPassiveRemoteActivity();
      expect(chat.isStreaming, isTrue);
      await chat.refreshPassiveRemoteActivity();

      expect(chat.state, ChatPipelineState.completed);
      expect(chat.isStreaming, isFalse);
      expect(chat.assistantContent, 'la app volvió y el turno terminó');
      expect(transcriptReads, 2);
      expect(gateway.listActiveCalls, 2);
    },
  );

  test(
    'reapertura tras tools reatacha el runtime y recibe el assistant final',
    () async {
      const toolTail = <Map<String, dynamic>>[
        {
          'message_id': 'reopen-tools-user',
          'role': 'user',
          'content': 'busca las noticias',
        },
        {
          'message_id': 'reopen-tools-call',
          'role': 'assistant',
          'content': '',
          'tool_calls': [
            {
              'id': 'reopen-search-call',
              'function': {'name': 'web_search', 'arguments': '{}'},
            },
          ],
        },
        {
          'message_id': 'reopen-tools-result',
          'role': 'tool',
          'tool_call_id': 'reopen-search-call',
          'content': 'resultados encontrados',
        },
      ];
      var canonicalTranscript = toolTail;
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-reopen-tools',
          'session_key': 'stored-chat',
          'messages': toolTail,
          'inflight': {
            'user': 'busca las noticias',
            'assistant': '',
            'streaming': true,
          },
          'running': true,
          'status': 'working',
        });
      final chat = _chat(
        'resume-tools-live',
        gateway,
        storedMessageLoader: (_, _) async => canonicalTranscript,
      );
      addTearDown(chat.dispose);
      chat.internalMessagesForTesting = toolTail.reversed
          .map(Map<String, dynamic>.of)
          .toList(growable: false);
      chat.messagesLoaded = true;
      chat.state = ChatPipelineState.completed;

      final changed = await chat.reconcileAfterResume();

      expect(changed, isTrue);
      expect(gateway.resumeExistingCalls, 1);
      expect(chat.isStreaming, isTrue);

      canonicalTranscript = const <Map<String, dynamic>>[
        ...toolTail,
        {
          'message_id': 'reopen-tools-final',
          'role': 'assistant',
          'content': 'Aquí tienes las noticias completas.',
        },
      ];
      final done = chat.changes.firstWhere(
        (event) => event == ActiveChatEvent.done,
      );
      gateway.emit('message.complete', {
        'text': 'Aquí tienes las noticias completas.',
      });
      await done.timeout(const Duration(seconds: 1));

      expect(chat.assistantContent, 'Aquí tienes las noticias completas.');
      expect(chat.state, ChatPipelineState.completed);
    },
  );

  test(
    'reapertura con assistant call y tool sin call id sigue esperando final',
    () async {
      const toolTail = <Map<String, dynamic>>[
        {
          'message_id': 'reopen-unlinked-user',
          'role': 'user',
          'content': 'busca sin linkage',
        },
        {
          'message_id': 'reopen-unlinked-call',
          'role': 'assistant',
          'content': '',
          'tool_calls': [
            {
              'id': 'A',
              'function': {'name': 'web_search', 'arguments': '{}'},
            },
          ],
        },
        {
          'message_id': 'reopen-unlinked-result',
          'role': 'tool',
          'name': 'web_search',
          'content': 'resultado todavía intermedio',
        },
      ];
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-reopen-unlinked',
          'session_key': 'stored-chat',
          'messages': toolTail,
          'inflight': {
            'user': 'busca sin linkage',
            'assistant': '',
            'streaming': true,
          },
          'running': true,
          'status': 'working',
        });
      final chat = _chat(
        'resume-tools-unlinked-live',
        gateway,
        storedMessageLoader: (_, _) async => toolTail,
      );
      addTearDown(chat.dispose);
      chat.internalMessagesForTesting = toolTail.reversed
          .map(Map<String, dynamic>.of)
          .toList(growable: false);
      chat.messagesLoaded = true;
      chat.state = ChatPipelineState.completed;

      final changed = await chat.reconcileAfterResume();

      expect(changed, isTrue);
      expect(gateway.resumeExistingCalls, 1);
      expect(chat.isStreaming, isTrue);
      expect(
        chat.internalMessagesForTesting.any(
          (message) => message['role'] == 'tool',
        ),
        isFalse,
      );
      final assistant = chat.internalMessagesForTesting.singleWhere(
        (message) => message['role'] == 'assistant',
      );
      final activity = assistant[assistantActivityTraceKey] as List<dynamic>;
      expect(activity, hasLength(1));
      expect(activity.single['status'], 'running');
    },
  );

  test(
    'reapertura Desktop no consulta un terminal canónico tool-only',
    () async {
      const toolOnly = <Map<String, dynamic>>[
        {
          'message_id': 'tool-only-user',
          'role': 'user',
          'content': 'consulta el estado',
        },
        {
          'message_id': 'tool-only-result',
          'role': 'tool',
          'name': 'status',
          'content': 'ok',
        },
      ];
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-tool-only',
          'session_key': 'stored-chat',
          'messages': toolOnly,
          'running': false,
        });
      final chat = _chat(
        'resume-tool-only',
        gateway,
        storedMessageLoader: (_, _) async => toolOnly,
      );
      addTearDown(chat.dispose);
      chat.internalMessagesForTesting = toolOnly.reversed
          .map(Map<String, dynamic>.of)
          .toList(growable: false);
      chat.messagesLoaded = true;
      chat.state = ChatPipelineState.completed;

      final changed = await chat.reconcileAfterResume();

      expect(changed, isTrue);
      expect(gateway.resumeExistingCalls, 0);
      expect(chat.state, ChatPipelineState.completed);
      expect(chat.internalMessagesForTesting.first['role'], 'assistant');
      final activity =
          chat.internalMessagesForTesting.first[assistantActivityTraceKey]
              as List<dynamic>;
      expect(activity, hasLength(1));
      expect(activity.single['status'], 'completed');
    },
  );

  test(
    'Stop asentado no reatacha un snapshot running obsoleto tras tools',
    () async {
      const toolTail = <Map<String, dynamic>>[
        {
          'message_id': 'cancelled-tool-user',
          'role': 'user',
          'content': 'busca las noticias',
        },
        {
          'message_id': 'cancelled-tool-call',
          'role': 'assistant',
          'content': '',
          'tool_calls': [
            {
              'id': 'cancelled-search-call',
              'function': {'name': 'web_search', 'arguments': '{}'},
            },
          ],
        },
        {
          'message_id': 'cancelled-tool-result',
          'role': 'tool',
          'tool_call_id': 'cancelled-search-call',
          'content': 'resultado parcial',
        },
      ];
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-cancelled-tools',
          'session_key': 'stored-chat',
          'messages': toolTail,
          'inflight': {
            'user': 'busca las noticias',
            'assistant': '',
            'streaming': true,
          },
          'running': true,
        });
      final chat = _chat(
        'resume-cancelled-tools',
        gateway,
        storedMessageLoader: (_, _) async => toolTail,
      );
      addTearDown(chat.dispose);
      chat.internalMessagesForTesting = toolTail.reversed
          .map(Map<String, dynamic>.of)
          .toList(growable: false);
      chat.messagesLoaded = true;
      chat.state = ChatPipelineState.completed;
      await chat.cancel();
      expect(chat.state, ChatPipelineState.cancelled);
      expect(
        chat.messages.singleWhere(
          (message) => message['message_id'] == 'cancelled-tool-user',
        )['_cancelledUser'],
        isTrue,
      );

      final changed = await chat.reconcileAfterResume();

      expect(changed, isFalse);
      expect(gateway.resumeExistingCalls, 0);
      expect(chat.state, ChatPipelineState.cancelled);
    },
  );

  test('Stop invalida el reconcile lifecycle pendiente tras tools', () async {
    const toolTail = <Map<String, dynamic>>[
      {
        'message_id': 'race-tool-user',
        'role': 'user',
        'content': 'busca las noticias',
      },
      {
        'message_id': 'race-tool-call',
        'role': 'assistant',
        'content': '',
        'tool_calls': [
          {
            'id': 'race-search-call',
            'function': {'name': 'web_search', 'arguments': '{}'},
          },
        ],
      },
      {
        'message_id': 'race-tool-result',
        'role': 'tool',
        'tool_call_id': 'race-search-call',
        'content': 'resultado parcial',
      },
    ];
    final resumeGate = Completer<DesktopSessionSnapshot>();
    final gateway = _SnapshotGateway()..resumeGate = resumeGate;
    final chat = _chat(
      'resume-stop-race',
      gateway,
      storedMessageLoader: (_, _) async => toolTail,
    );
    addTearDown(chat.dispose);
    chat.internalMessagesForTesting = toolTail.reversed
        .map(Map<String, dynamic>.of)
        .toList(growable: false);
    chat.messagesLoaded = true;
    chat.state = ChatPipelineState.completed;

    final staleReconcile = chat.reconcileAfterResume();
    while (gateway.resumeExistingCalls == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    await chat.cancel();
    resumeGate.complete(
      _snapshot({
        'session_id': 'runtime-stop-race',
        'session_key': 'stored-chat',
        'messages': toolTail,
        'running': false,
      }),
    );

    expect(await staleReconcile, isFalse);
    expect(gateway.resumeExistingCalls, 1);
    expect(chat.state, ChatPipelineState.cancelled);
    expect(
      chat.messages.singleWhere(
        (message) => message['message_id'] == 'race-tool-user',
      )['_cancelledUser'],
      isTrue,
    );
  });

  test(
    'message.start gobierna el reloj de turno y terminal lo limpia',
    () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-timer',
          'session_key': 'stored-chat',
          'running': true,
          'started_at': 1700000000,
          'inflight': {'assistant': '', 'streaming': true},
        });
      final chat = _chat('resume-timer', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();

      expect(chat.desktopStartedAt, isNotNull);
      expect(chat.desktopTurnStartedAt, isNull);

      gateway.emit('message.start');
      await Future<void>.delayed(Duration.zero);
      expect(chat.desktopTurnStartedAt, isNotNull);

      gateway.emit('error', {'message': 'test terminal'});
      await Future<void>.delayed(Duration.zero);
      expect(chat.desktopTurnStartedAt, isNull);
      expect(chat.state, ChatPipelineState.failed);
    },
  );

  test(
    'message.start tardío sin corte causal conserva el terminal y herramientas',
    () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-late-start',
          'session_key': 'stored-chat',
          'running': true,
          'inflight': {'assistant': '', 'streaming': true},
        });
      final chat = _chat('resume-late-start', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();

      gateway.emit('tool.start', const {
        'tool_id': 'terminal-tool',
        'name': 'terminal',
        'preview': 'resultado conservado',
      });
      gateway.emit('message.complete', const {'text': 'terminal estable'});
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final terminalTrace = List.of(chat.trace);

      gateway.emit('message.start');
      await Future<void>.delayed(Duration.zero);

      expect(chat.state, ChatPipelineState.completed);
      expect(chat.isStreaming, isFalse);
      expect(chat.assistantContent, 'terminal estable');
      expect(chat.trace, terminalTrace);
    },
  );

  test(
    'message.start secuenciado posterior del mismo productor abre turno externo',
    () async {
      final producer = Object();
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-causal-start',
          'session_key': 'stored-chat',
          'running': true,
          'inflight': {'assistant': '', 'streaming': true},
        });
      final chat = _chat('resume-causal-start', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();

      gateway.emit(
        'message.complete',
        const {'text': 'terminal anterior'},
        40,
        7,
        producer,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      gateway.emit('message.start', const {}, 41, 7, producer);
      await Future<void>.delayed(Duration.zero);

      expect(chat.state, ChatPipelineState.waiting);
      expect(chat.isStreaming, isTrue);
      expect(chat.desktopTurnStartedAt, isNotNull);
    },
  );

  test(
    'backend-started turn appends after process completion and converges',
    () async {
      SharedPreferences.setMockInitialValues({});
      const processPayload =
          '[IMPORTANT: Background process proc_0123456789ab exited '
          '(exit code 0).]';
      var durable = <Map<String, dynamic>>[
        {
          'message_id': 'turn-1-user',
          'role': 'user',
          'content': 'Lanza el proceso',
          'timestamp': 100,
        },
        {
          'message_id': 'turn-1-assistant',
          'role': 'assistant',
          'content': 'Lanzado en segundo plano con aviso al terminar.',
          'timestamp': 101,
        },
      ];
      final producer = Object();
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-backend-turn',
          'session_key': 'stored-chat',
          'messages': durable,
          'inflight': {'assistant': '', 'streaming': true},
          'running': true,
          'status': 'working',
        });
      final chat = _chat(
        'resume-backend-turn',
        gateway,
        storedMessageLoader: (_, _) async => durable,
      )..smoothStreaming = false;
      addTearDown(chat.dispose);
      await chat.loadMessages();
      final turnOneDone = chat.changes.firstWhere(
        (event) => event == ActiveChatEvent.done,
      );
      gateway.emit(
        'message.complete',
        const {'text': 'Lanzado en segundo plano con aviso al terminar.'},
        40,
        7,
        producer,
      );
      await turnOneDone.timeout(const Duration(seconds: 1));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      durable = <Map<String, dynamic>>[
        ...durable,
        {
          'message_id': 'process-complete',
          'role': 'user',
          'content': processPayload,
          'display_kind': 'process_complete',
          'display_metadata': {'display_text': 'Background Process Finished'},
          'timestamp': 118,
        },
      ];
      chat.internalMessagesForTesting = durable.reversed
          .map(Map<String, dynamic>.of)
          .toList(growable: false);
      gateway.emit('message.start', const {}, 41, 7, producer);
      gateway.emit(
        'message.delta',
        const {'text': 'Terminó correctamente: HECHO-BG.'},
        42,
        7,
        producer,
      );
      await Future<void>.delayed(Duration.zero);

      final liveChronological = chat.messages.reversed.toList(growable: false);
      expect(liveChronological.map((message) => message['content']), const [
        'Lanza el proceso',
        'Lanzado en segundo plano con aviso al terminar.',
        processPayload,
        'Terminó correctamente: HECHO-BG.',
      ]);
      expect(liveChronological[1]['message_id'], 'turn-1-assistant');
      expect(liveChronological[1]['timestamp'], 101);
      expect(liveChronological[2]['display_kind'], 'process_complete');
      expect(liveChronological[3]['message_id'], isNull);
      expect(liveChronological[3]['timestamp'], isNull);

      durable = <Map<String, dynamic>>[
        ...durable,
        {
          'message_id': 'turn-2-assistant',
          'role': 'assistant',
          'content': 'Terminó correctamente: HECHO-BG.',
          'timestamp': 124,
        },
      ];
      final done = chat.changes.firstWhere(
        (event) => event == ActiveChatEvent.done,
      );
      gateway.emit(
        'message.complete',
        const {'text': 'Terminó correctamente: HECHO-BG.'},
        43,
        7,
        producer,
      );
      await done.timeout(const Duration(seconds: 1));
      await Future<void>.delayed(Duration.zero);
      await chat.loadMessages(passiveOnly: true);

      expect(
        chat.messages.reversed.map((message) => message['message_id']),
        durable.map((message) => message['message_id']),
      );
      expect(
        chat.messages.reversed.map((message) => message['content']),
        durable.map((message) => message['content']),
      );
      expect(
        chat.messages.reversed.map((message) => message['timestamp']),
        durable.map((message) => message['timestamp']),
      );
    },
  );

  test('tarjeta de subagentes en vivo conserva los conteos durables', () async {
    SharedPreferences.setMockInitialValues({});
    const marker =
        '[ASYNC DELEGATION BATCH COMPLETE — deleg_0a1b2c3d]\n'
        'A background fan-out unit you dispatched earlier has finished.';
    const metadata = <String, dynamic>{
      'display_text': 'Subagent finished',
      'delegation_id': 'deleg_0a1b2c3d',
      'task_count': 1,
      'completed_count': 1,
      'failed_count': 0,
      'duration_seconds': 45.7,
    };
    var durable = <Map<String, dynamic>>[
      {
        'message_id': 'turn-1-user',
        'role': 'user',
        'content': 'delega y responde HECHO',
        'timestamp': 100,
      },
      {
        'message_id': 'turn-1-assistant',
        'role': 'assistant',
        'content': 'HECHO',
        'timestamp': 101,
      },
    ];
    // REST 8642 (`_message_response`, api_server.py:2784) omite
    // display_metadata; `session.history` (almacén durable, como la
    // hidratación de Desktop) sí la conserva.
    List<Map<String, dynamic>> restRows() => [
      for (final row in durable)
        {
          for (final entry in row.entries)
            if (entry.key != 'display_metadata') entry.key: entry.value,
        },
    ];
    final producer = Object();
    final gateway = _DurableHistorySnapshotGateway(() => durable)
      ..snapshot = _snapshot({
        'session_id': 'runtime-subagent-live',
        'session_key': 'stored-chat',
        'messages': durable,
        'inflight': {'assistant': '', 'streaming': true},
        'running': true,
        'status': 'working',
      });
    final chat = _chat(
      'resume-subagent-live',
      gateway,
      storedMessageLoader: (_, _) async => restRows(),
    )..smoothStreaming = false;
    addTearDown(chat.dispose);
    await chat.loadMessages();
    final turnOneDone = chat.changes.firstWhere(
      (event) => event == ActiveChatEvent.done,
    );
    gateway.emit('message.complete', const {'text': 'HECHO'}, 40, 7, producer);
    await turnOneDone.timeout(const Duration(seconds: 1));
    await Future<void>.delayed(const Duration(milliseconds: 20));

    // El hijo termina: el gateway persiste la fila sintética y arranca el
    // turno de notificación (message.start sin payload).
    durable = <Map<String, dynamic>>[
      ...durable,
      {
        'message_id': 'delegation-complete',
        'role': 'user',
        'content': marker,
        'display_kind': 'async_delegation_complete',
        'display_metadata': metadata,
        'timestamp': 150,
      },
      {
        'message_id': 'turn-2-assistant',
        'role': 'assistant',
        'content': 'HECHO',
        'timestamp': 160,
      },
    ];
    gateway.snapshot = _snapshot({
      'session_id': 'runtime-subagent-live',
      'session_key': 'stored-chat',
      'messages': durable,
      'running': false,
      'status': 'idle',
    });
    gateway.emit('message.start', const {}, 41, 7, producer);
    gateway.emit('message.delta', const {'text': 'HECHO'}, 42, 7, producer);
    await Future<void>.delayed(Duration.zero);
    final done = chat.changes.firstWhere(
      (event) => event == ActiveChatEvent.done,
    );
    gateway.emit('message.complete', const {'text': 'HECHO'}, 43, 7, producer);
    await done.timeout(const Duration(seconds: 1));
    await Future<void>.delayed(const Duration(milliseconds: 50));

    List<SubagentCompletionCardData> cards() => chat.messages
        .map(historicalSubagentCompletionOf)
        .whereType<SubagentCompletionCardData>()
        .toList(growable: false);

    // En vivo, tras el terminal: exactamente una tarjeta con los conteos.
    expect(cards(), hasLength(1), reason: 'live: la tarjeta no aparece');
    expect(
      gateway.historyCalls,
      greaterThanOrEqualTo(1),
      reason: 'la tarjeta live se hidrata desde session.history durable',
    );
    expect(cards().single.completedCount, 1);
    expect(cards().single.failedCount, 0);
    expect(cards().single.taskCount, 1);

    // Un refresco REST posterior (sin display_metadata) no degrada la
    // tarjeta a "estado desconocido".
    await chat.loadMessages(passiveOnly: true);
    await chat.reconcileAfterResume();
    expect(cards(), hasLength(1));
    expect(cards().single.completedCount, 1);
    expect(cards().single.failedCount, 0);
    expect(cards().single.durationSeconds, 45.7);

    // Otro turno terminal (cola/refresco) leído desde REST sin metadata.
    durable = <Map<String, dynamic>>[
      ...durable,
      {
        'message_id': 'turn-3-user',
        'role': 'user',
        'content': 'otra',
        'timestamp': 170,
      },
      {
        'message_id': 'turn-3-assistant',
        'role': 'assistant',
        'content': 'OK',
        'timestamp': 171,
      },
    ];
    final turnThreeDone = chat.changes.firstWhere(
      (event) => event == ActiveChatEvent.done,
    );
    gateway.emit('message.start', const {}, 44, 7, producer);
    gateway.emit('message.delta', const {'text': 'OK'}, 45, 7, producer);
    await Future<void>.delayed(Duration.zero);
    gateway.emit('message.complete', const {'text': 'OK'}, 46, 7, producer);
    await turnThreeDone.timeout(const Duration(seconds: 1));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    // El terminal de un turno posterior adopta el transcript REST 8642 sin
    // display_metadata: la tarjeta debe conservar los conteos durables.
    expect(cards(), hasLength(1));
    expect(cards().single.completedCount, 1, reason: 'estado desconocido');
    expect(cards().single.failedCount, 0);
  });

  test(
    'tarjeta de subagente live con payloads reales (REST id / '
    'session.history row_id) muestra conteos tras el terminal sintético',
    () async {
      SharedPreferences.setMockInitialValues({});
      const marker =
          '[ASYNC DELEGATION BATCH COMPLETE — deleg_059692bc]\n'
          'A background fan-out unit you dispatched earlier has finished.';
      const metadata = <String, dynamic>{
        'display_text': 'Subagent Task Completed: Ejecuta exactamente sleep 30',
        'delegation_id': 'deleg_059692bc',
        'task_count': 1,
        'completed_count': 1,
        'failed_count': 0,
        'duration_seconds': 37.52,
      };
      // Filas del almacén (state.db) tal cual; cada lector las proyecta con
      // su forma real.
      final store = <Map<String, dynamic>>[
        {
          'id': 421600,
          'role': 'user',
          'content': 'QA9342: lanza UN subagente',
          'timestamp': 1790294068.019716,
        },
        {
          'id': 421605,
          'role': 'assistant',
          'content': '',
          'timestamp': 1790294072.794395,
          'tool_calls': [
            {
              'id': 'call_1',
              'type': 'function',
              'function': {'name': 'delegate_task', 'arguments': '{}'},
            },
          ],
        },
        {
          'id': 421606,
          'role': 'tool',
          'content': '{"status": "dispatched", "mode": "background"}',
          'tool_call_id': 'call_1',
          'tool_name': 'delegate_task',
          'timestamp': 1790294072.8562357,
        },
        {
          'id': 421609,
          'role': 'assistant',
          'content': 'HECHO',
          'timestamp': 1790294080.8552423,
        },
      ];
      // REST 8642 `_message_response`: `id` int, sin display_metadata.
      List<Map<String, dynamic>> restRows() => [
        for (final row in store)
          {
            for (final entry in row.entries)
              if (entry.key != 'display_metadata') entry.key: entry.value,
          },
      ];
      // tui_gateway/session_history.py:240-259: `text`, `row_id`, sin `id`;
      // tools como {role, name, context} sin identidad.
      List<Map<String, dynamic>> historyRows() => [
        for (final row in store)
          if (row['role'] == 'tool')
            {'role': 'tool', 'name': row['tool_name'], 'context': 'dispatch'}
          else if ((row['content'] as String).isNotEmpty)
            {
              'role': row['role'],
              'text': row['content'],
              'timestamp': row['timestamp'],
              'row_id': row['id'],
              if (row['display_kind'] != null)
                'display_kind': row['display_kind'],
              if (row['display_metadata'] != null)
                'display_metadata': row['display_metadata'],
            },
      ];
      final producer = Object();
      // session.history es un RPC real: tarda más que el refresco REST que
      // la pantalla dispara en `done` (_syncPassiveTranscriptRefresh).
      final gateway =
          _DurableHistorySnapshotGateway(
              historyRows,
              historyLatency: const Duration(milliseconds: 30),
            )
            ..snapshot = _snapshot({
              'session_id': 'runtime-subagent-real',
              'session_key': 'stored-chat',
              'messages': historyRows(),
              'inflight': {'assistant': '', 'streaming': true},
              'running': true,
              'status': 'working',
            });
      final chat = _chat(
        'resume-subagent-real',
        gateway,
        storedMessageLoader: (_, _) async => restRows(),
      )..smoothStreaming = false;
      addTearDown(chat.dispose);
      // Igual que ChatScreen._onChatEvent: cada terminal dispara un refresco
      // pasivo del transcript (REST 8642, sin display_metadata).
      final screenRefresh = chat.changes.listen((event) {
        if (event == ActiveChatEvent.done) {
          unawaited(chat.loadMessages(passiveOnly: true));
        }
      });
      addTearDown(screenRefresh.cancel);
      await chat.loadMessages();
      final turnOneDone = chat.changes.firstWhere(
        (event) => event == ActiveChatEvent.done,
      );
      gateway.emit(
        'message.complete',
        const {'text': 'HECHO'},
        40,
        7,
        producer,
      );
      await turnOneDone.timeout(const Duration(seconds: 1));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // El hijo termina: `_notif_submit` emite message.start (sin payload) y
      // `_run_prompt_submit` persiste la fila sintética con metadata.
      store.add({
        'id': 421618,
        'role': 'user',
        'content': marker,
        'display_kind': 'async_delegation_complete',
        'display_metadata': metadata,
        'timestamp': 1790294110.390943,
      });
      gateway.emit('message.start', const {}, 41, 7, producer);
      gateway.emit('message.delta', const {'text': 'HECHO'}, 42, 7, producer);
      await Future<void>.delayed(Duration.zero);
      store.add({
        'id': 421621,
        'role': 'assistant',
        'content': 'HECHO',
        'timestamp': 1790294114.3165755,
      });
      final done = chat.changes.firstWhere(
        (event) => event == ActiveChatEvent.done,
      );
      gateway.emit(
        'message.complete',
        const {'text': 'HECHO'},
        43,
        7,
        producer,
      );
      await done.timeout(const Duration(seconds: 1));
      await Future<void>.delayed(const Duration(milliseconds: 100));

      final cards = chat.messages
          .map(historicalSubagentCompletionOf)
          .whereType<SubagentCompletionCardData>()
          .toList(growable: false);
      expect(cards, hasLength(1), reason: 'live: la tarjeta no aparece');
      expect(
        cards.single.completedCount,
        1,
        reason: 'estado desconocido tras el terminal del turno sintético',
      );
      expect(cards.single.failedCount, 0);
      expect(cards.single.taskCount, 1);
      expect(cards.single.durationSeconds, 37.52);
    },
  );

  test(
    'primer turno: subagent_ids inyectados por la proyección no '
    'cuentan como metadata; session.history aporta los conteos (1 lectura)',
    () async {
      SharedPreferences.setMockInitialValues({});
      const marker =
          '[ASYNC DELEGATION BATCH COMPLETE — deleg_0a1b2c3d]\n'
          'A background fan-out unit you dispatched earlier has finished.';
      const durableMetadata = <String, dynamic>{
        'display_text': 'Subagent Task Completed: sleep 30',
        'delegation_id': 'deleg_0a1b2c3d',
        'task_count': 1,
        'completed_count': 1,
        'failed_count': 0,
        'duration_seconds': 37.52,
      };
      final store = <Map<String, dynamic>>[
        {
          'id': 500600,
          'role': 'user',
          'content': 'lanza UN subagente',
          'timestamp': 1790294068.0,
        },
        {
          'id': 500605,
          'role': 'assistant',
          'content': '',
          'timestamp': 1790294072.7,
          'tool_calls': [
            {
              'id': 'call_1',
              'type': 'function',
              'function': {'name': 'delegate_task', 'arguments': '{}'},
            },
          ],
        },
        {
          'id': 500606,
          'role': 'tool',
          // El dispatch sí trae ids: la proyección pública los inyecta.
          'content':
              '{"status": "dispatched", "mode": "background", '
              '"delegation_id": "deleg_0a1b2c3d", '
              '"subagent_ids": ["sa-0-p0first"]}',
          'tool_call_id': 'call_1',
          'tool_name': 'delegate_task',
          'timestamp': 1790294072.8,
        },
        {
          'id': 500609,
          'role': 'assistant',
          'content': 'HECHO',
          'timestamp': 1790294080.8,
        },
      ];
      List<Map<String, dynamic>> restRows() => [
        for (final row in store)
          {
            for (final entry in row.entries)
              if (entry.key != 'display_metadata') entry.key: entry.value,
          },
      ];
      List<Map<String, dynamic>> historyRows() => [
        for (final row in store)
          if (row['role'] == 'tool')
            {'role': 'tool', 'name': row['tool_name'], 'context': 'dispatch'}
          else if ((row['content'] as String).isNotEmpty)
            {
              'role': row['role'],
              'text': row['content'],
              'timestamp': row['timestamp'],
              'row_id': row['id'],
              if (row['display_kind'] != null)
                'display_kind': row['display_kind'],
              if (row['display_metadata'] != null)
                'display_metadata': row['display_metadata'],
            },
      ];

      // Forma exacta de la sonda del Pixel: fila editorial REST sin dm →
      // proyección pública → dm={subagent_ids:[…]}, tarjeta c/f/t=null.
      final probe = projectHistoricalSubagentCompletions(
        messagesNewestFirst: [
          {
            'id': 500618,
            'role': 'user',
            'content': marker,
            'display_kind': 'async_delegation_complete',
          },
          for (final row in restRows().reversed) row,
        ],
      );
      final probeRow = normalizeTranscriptMessageForDisplay(
        probe.first,
        retainMediaEvidence: true,
        retainUserMentionNote: true,
        retainProjectionState: true,
      )!;
      expect(probeRow['display_metadata'], {
        'subagent_ids': ['sa-0-p0first'],
      });
      final probeCard = historicalSubagentCompletionOf(probeRow)!;
      expect(probeCard.completedCount, isNull);
      expect(probeCard.failedCount, isNull);
      expect(probeCard.taskCount, isNull);

      final producer = Object();
      final gateway =
          _DurableHistorySnapshotGateway(
              historyRows,
              historyLatency: const Duration(milliseconds: 30),
            )
            ..snapshot = _snapshot({
              'session_id': 'runtime-subagent-p0',
              'session_key': 'stored-chat',
              'messages': historyRows(),
              'inflight': {'assistant': '', 'streaming': true},
              'running': true,
              'status': 'working',
            });
      final chat = _chat(
        'resume-subagent-p0',
        gateway,
        storedMessageLoader: (_, _) async => restRows(),
      )..smoothStreaming = false;
      addTearDown(chat.dispose);
      final screenRefresh = chat.changes.listen((event) {
        if (event == ActiveChatEvent.done) {
          unawaited(chat.loadMessages(passiveOnly: true));
        }
      });
      addTearDown(screenRefresh.cancel);
      await chat.loadMessages();
      final turnOneDone = chat.changes.firstWhere(
        (event) => event == ActiveChatEvent.done,
      );
      gateway.emit(
        'message.complete',
        const {'text': 'HECHO'},
        40,
        7,
        producer,
      );
      await turnOneDone.timeout(const Duration(seconds: 1));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      store.add({
        'id': 500618,
        'role': 'user',
        'content': marker,
        'display_kind': 'async_delegation_complete',
        'display_metadata': durableMetadata,
        'timestamp': 1790294110.3,
      });
      gateway.emit('message.start', const {}, 41, 7, producer);
      gateway.emit('message.delta', const {'text': 'LISTO'}, 42, 7, producer);
      await Future<void>.delayed(Duration.zero);
      store.add({
        'id': 500621,
        'role': 'assistant',
        'content': 'LISTO',
        'timestamp': 1790294114.3,
      });
      final done = chat.changes.firstWhere(
        (event) => event == ActiveChatEvent.done,
      );
      gateway.emit(
        'message.complete',
        const {'text': 'LISTO'},
        43,
        7,
        producer,
      );
      await done.timeout(const Duration(seconds: 1));
      await Future<void>.delayed(const Duration(milliseconds: 150));
      // Más refrescos/terminales no releen: la metadata ya es sustantiva.
      await chat.loadMessages(passiveOnly: true);
      await Future<void>.delayed(const Duration(milliseconds: 80));

      final cards = chat.messages
          .map(historicalSubagentCompletionOf)
          .whereType<SubagentCompletionCardData>()
          .toList(growable: false);
      expect(cards, hasLength(1));
      expect(
        cards.single.completedCount,
        1,
        reason: 'estado desconocido: dm solo con subagent_ids',
      );
      expect(cards.single.failedCount, 0);
      expect(cards.single.taskCount, 1);
      expect(cards.single.durationSeconds, 37.52);
      expect(cards.single.subagentIds, ['sa-0-p0first']);
      final row = chat.messages.singleWhere(
        (m) => m['display_kind'] == 'async_delegation_complete',
      );
      expect((row['display_metadata'] as Map)['subagent_ids'], [
        'sa-0-p0first',
      ], reason: 'la fusión conserva subagent_ids');
      expect(gateway.historyCalls, 1, reason: 'una sola lectura');
    },
  );

  test('sonda del revisor: 404 del id provisional no prueba '
      '«no entregado»', () async {
    PreparedTurn ambiguous(PreparedTurnRetryBoundary boundary) => PreparedTurn(
      connectionId: 'conn-rv-a5',
      sessionId: 'mob-rv-a5',
      clientTurnId: 'turn-rv-a5',
      createdAtMs: 1,
      updatedAtMs: 1,
      text: 'primer mensaje',
      attachments: const [],
      model: 'hermes-agent',
      profile: '',
      state: PreparedTurnState.ambiguous,
      retryBoundary: boundary,
    );
    final reads = <String>[];
    final chat = _chat(
      'rv-a5',
      _SnapshotGateway(),
      sessionId: 'mob-rv-a5',
      storedMessageLoader: (sessionId, _) async {
        reads.add(sessionId);
        throw const CoreReadException(
          CoreReadErrorKind.notFound,
          statusCode: 404,
        );
      },
    );
    addTearDown(chat.dispose);
    chat.markStoredSessionMissing();

    // Process death: la clave creada no llegó al lote.
    expect(
      await chat.resolveAmbiguousRetryFromTranscript(
        ambiguous(const PreparedTurnRetryBoundary.knownMissing()),
      ),
      AmbiguousRetryEvidence.unknown,
    );
    // Clave creada conocida, pero la lectura fue contra el id provisional.
    expect(
      await chat.resolveAmbiguousRetryFromTranscript(
        ambiguous(
          const PreparedTurnRetryBoundary.knownMissing().withCreatedSessionId(
            'stored-rv-a5',
          ),
        ),
      ),
      AmbiguousRetryEvidence.unknown,
    );
    expect(reads, ['mob-rv-a5', 'mob-rv-a5']);
  });

  test('fila editorial sin metadata en el almacén hidrata session.history '
      'como mucho una vez por fila', () async {
    SharedPreferences.setMockInitialValues({});
    const marker =
        '[ASYNC DELEGATION BATCH COMPLETE — deleg_legacy]\n'
        'A background fan-out unit you dispatched earlier has finished.';
    final store = <Map<String, dynamic>>[
      {'id': 10, 'role': 'user', 'content': 'hola', 'timestamp': 1.0},
      {'id': 11, 'role': 'assistant', 'content': 'ok', 'timestamp': 2.0},
      // Fila legada: el almacén tampoco tiene display_metadata.
      {
        'id': 12,
        'role': 'user',
        'content': marker,
        'display_kind': 'async_delegation_complete',
        'timestamp': 3.0,
      },
      {'id': 13, 'role': 'assistant', 'content': 'HECHO', 'timestamp': 4.0},
    ];
    List<Map<String, dynamic>> historyRows() => [
      for (final row in store)
        {
          'role': row['role'],
          'text': row['content'],
          'row_id': row['id'],
          if (row['display_kind'] != null) 'display_kind': row['display_kind'],
        },
    ];
    final producer = Object();
    final gateway = _DurableHistorySnapshotGateway(historyRows)
      ..snapshot = _snapshot({
        'session_id': 'runtime-legacy-editorial',
        'session_key': 'stored-chat',
        'messages': historyRows(),
        'inflight': {'assistant': '', 'streaming': true},
        'running': true,
        'status': 'working',
      });
    final chat = _chat(
      'resume-legacy-editorial',
      gateway,
      storedMessageLoader: (_, _) async => [
        for (final row in store) Map<String, dynamic>.of(row),
      ],
    )..smoothStreaming = false;
    addTearDown(chat.dispose);
    await chat.loadMessages();
    var seq = 40;
    for (var turn = 0; turn < 3; turn++) {
      final done = chat.changes.firstWhere(
        (event) => event == ActiveChatEvent.done,
      );
      if (turn > 0) {
        store.addAll([
          {
            'id': 20 + turn * 2,
            'role': 'user',
            'content': 'turno $turn',
            'timestamp': 10.0 + turn,
          },
          {
            'id': 21 + turn * 2,
            'role': 'assistant',
            'content': 'R$turn',
            'timestamp': 10.5 + turn,
          },
        ]);
        gateway.emit('message.start', const {}, seq++, 7, producer);
      }
      gateway.emit(
        'message.complete',
        {'text': turn == 0 ? 'HECHO' : 'R$turn'},
        seq++,
        7,
        producer,
      );
      await done.timeout(const Duration(seconds: 1));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await chat.loadMessages(passiveOnly: true);
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(
      chat.messages.where(
        (m) => m['display_kind'] == 'async_delegation_complete',
      ),
      hasLength(1),
    );
    expect(
      gateway.historyCalls,
      1,
      reason:
          'una fila sin metadata no puede releer session.history '
          'en cada terminal/refresco',
    );
  });

  test(
    'un fallo transitorio de session.history se reintenta en el '
    'siguiente terminal; una lectura completa sigue siendo la única',
    () async {
      SharedPreferences.setMockInitialValues({});
      const marker =
          '[ASYNC DELEGATION BATCH COMPLETE — deleg_retry]\n'
          'A background fan-out unit you dispatched earlier has finished.';
      final store = <Map<String, dynamic>>[
        {'id': 10, 'role': 'user', 'content': 'hola', 'timestamp': 1.0},
        {'id': 11, 'role': 'assistant', 'content': 'ok', 'timestamp': 2.0},
        {
          'id': 12,
          'role': 'user',
          'content': marker,
          'display_kind': 'async_delegation_complete',
          'timestamp': 3.0,
        },
        {'id': 13, 'role': 'assistant', 'content': 'HECHO', 'timestamp': 4.0},
      ];
      List<Map<String, dynamic>> historyRows() => [
        for (final row in store)
          {
            'role': row['role'],
            'text': row['content'],
            'row_id': row['id'],
            if (row['display_kind'] != null)
              'display_kind': row['display_kind'],
          },
      ];
      final producer = Object();
      final gateway = _DurableHistorySnapshotGateway(historyRows)
        ..failNextHistoryReads = 1
        ..snapshot = _snapshot({
          'session_id': 'runtime-retry-editorial',
          'session_key': 'stored-chat',
          'messages': historyRows(),
          'inflight': {'assistant': '', 'streaming': true},
          'running': true,
          'status': 'working',
        });
      final chat = _chat(
        'resume-retry-editorial',
        gateway,
        storedMessageLoader: (_, _) async => [
          for (final row in store) Map<String, dynamic>.of(row),
        ],
      )..smoothStreaming = false;
      addTearDown(chat.dispose);
      await chat.loadMessages();
      var seq = 40;
      final callsAfterTurn = <int>[];
      for (var turn = 0; turn < 3; turn++) {
        final done = chat.changes.firstWhere(
          (event) => event == ActiveChatEvent.done,
        );
        if (turn > 0) {
          store.addAll([
            {
              'id': 20 + turn * 2,
              'role': 'user',
              'content': 'turno $turn',
              'timestamp': 10.0 + turn,
            },
            {
              'id': 21 + turn * 2,
              'role': 'assistant',
              'content': 'R$turn',
              'timestamp': 10.5 + turn,
            },
          ]);
          gateway.emit('message.start', const {}, seq++, 7, producer);
        }
        gateway.emit(
          'message.complete',
          {'text': turn == 0 ? 'HECHO' : 'R$turn'},
          seq++,
          7,
          producer,
        );
        await done.timeout(const Duration(seconds: 1));
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await chat.loadMessages(passiveOnly: true);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        callsAfterTurn.add(gateway.historyCalls);
      }
      // 1 lectura fallida + 1 completada; después ya no se relee.
      expect(
        gateway.historyCalls,
        2,
        reason:
            'el fallo transitorio debe poder reintentarse (y solo una '
            'lectura completada cuenta como tope): $callsAfterTurn',
      );
      expect(callsAfterTurn.last, callsAfterTurn[callsAfterTurn.length - 2]);
    },
  );

  test(
    'message.start stale o de otro transporte no cruza el terminal causal',
    () async {
      for (final candidate in <(int, int, Object)>[
        (40, 7, Object()),
        (39, 7, Object()),
        (41, 8, Object()),
      ]) {
        final terminalProducer = candidate.$3;
        final startProducer = candidate.$1 == 40 ? Object() : terminalProducer;
        final gateway = _SnapshotGateway()
          ..snapshot = _snapshot({
            'session_id': 'runtime-stale-${candidate.$1}-${candidate.$2}',
            'session_key': 'stored-chat',
            'running': true,
            'inflight': {'assistant': '', 'streaming': true},
          });
        final chat = _chat(
          'resume-stale-${candidate.$1}-${candidate.$2}',
          gateway,
        );
        addTearDown(chat.dispose);
        await chat.loadMessages();

        gateway.emit(
          'message.complete',
          const {'text': 'terminal estable'},
          40,
          7,
          terminalProducer,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        gateway.emit(
          'message.start',
          const {},
          candidate.$1,
          candidate.$2,
          startProducer,
        );
        await Future<void>.delayed(Duration.zero);

        expect(chat.state, ChatPipelineState.completed);
        expect(chat.assistantContent, 'terminal estable');
      }
    },
  );

  test(
    'auto compaction protege el transcript vivo frente a hidratación REST obsoleta',
    () async {
      var restReads = 0;
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-auto-compact',
          'session_key': 'stored-chat',
          'messages': [
            {'role': 'user', 'content': 'turno anterior'},
          ],
          'inflight': {
            'user': 'turno actual',
            'assistant': '',
            'streaming': true,
          },
          'running': true,
          'status': 'working',
        });
      // The REST read that races the resume, in the Dashboard's shape
      // (sessions.py get_session_messages): the store as it was before the
      // live turn, so it holds neither the in-flight user turn nor the live
      // reply. The live transcript must survive it.
      final client = MockClient((request) async {
        restReads += 1;
        final query = request.url.queryParameters;
        return http.Response(
          jsonEncode({
            'session_id': 'stored-chat',
            'profile': 'default',
            'messages': [
              {
                'id': 1,
                'session_id': 'stored-chat',
                'role': 'user',
                'content': 'turno anterior',
                'timestamp': 1790000000.0,
              },
            ],
            'pagination': {
              'limit': int.parse(query['limit'] ?? '500'),
              'offset': int.parse(query['offset'] ?? '0'),
              'order': 'latest',
              'returned': 1,
            },
          }),
          200,
        );
      });
      final chat = _chat('auto-compact', gateway, client: client);
      addTearDown(chat.dispose);
      await chat.loadMessages();

      gateway.emit('status.update', {
        'kind': 'compacting',
        '_lineage_root_id': 'lineage-rotated',
      });
      gateway.emit('status.update', {
        'kind': 'compacting',
        '_lineage_root_id': 'lineage-rotated',
      });
      gateway.emit('status.update', {
        'kind': 'compacting',
        '_lineage_root_id': 'lineage-rotated',
      });
      await Future<void>.delayed(Duration.zero);
      expect(chat.desktopAutoCompacting, isTrue);
      expect(chat.desktopCompressionInFlight, isTrue);
      expect(chat.desktopCompactionLineageId, 'lineage-rotated');

      await expectLater(
        chat.steer('no inyectar durante compactacion'),
        throwsA(
          isA<TuiGatewayRpcError>().having((error) => error.code, 'code', 4009),
        ),
      );
      expect(gateway.steerCalls, 0);

      gateway.emit('message.start');
      gateway.emit('message.complete', {'text': 'respuesta viva'});
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(chat.desktopAutoCompacting, isFalse);
      expect(chat.assistantContent, 'respuesta viva');
      expect(
        chat.messages.any((message) => message['content'] == 'turno anterior'),
        isTrue,
      );
      expect(
        chat.messages.any((message) => message['content'] == 'turno actual'),
        isTrue,
      );
      // Una lectura pertenece al prefetch inicial, en paralelo a resume. La
      // compactación no debe lanzar otra hidratación REST obsoleta.
      expect(restReads, 1);
    },
  );

  test(
    'auto compaction bloquea nuevos turnos antes de mutar el transcript',
    () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-auto-send',
          'session_key': 'stored-chat',
          'messages': [
            {'role': 'assistant', 'content': 'estado estable'},
          ],
        });
      final chat = _chat('auto-send-busy', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();
      final before = List<Map<String, dynamic>>.from(chat.messages);

      gateway.emit('status.update', const {
        'kind': 'compacting',
        '_lineage_root_id': 'lineage-auto-send',
      });
      await Future<void>.delayed(Duration.zero);

      await expectLater(
        chat.send(
          fullText: 'no enviar',
          model: 'hermes-agent',
          history: const [],
        ),
        throwsA(
          isA<TuiGatewayRpcError>().having((error) => error.code, 'code', 4009),
        ),
      );
      expect(chat.messages, before);
      expect(chat.desktopCompactionLineageId, 'lineage-auto-send');
    },
  );

  test('auto compaction bloquea compresion manual sin despachar RPC', () async {
    final gateway = _SnapshotGateway()
      ..snapshot = _snapshot({
        'session_id': 'runtime-auto-manual',
        'session_key': 'stored-chat',
        'messages': [
          {'role': 'user', 'content': 'uno'},
          {'role': 'assistant', 'content': 'dos'},
          {'role': 'user', 'content': 'tres'},
          {'role': 'assistant', 'content': 'cuatro'},
        ],
      });
    final chat = _chat('auto-manual-busy', gateway);
    addTearDown(chat.dispose);
    await chat.loadMessages();

    gateway.emit('status.update', const {
      'kind': 'compacting',
      '_lineage_root_id': 'lineage-auto-manual',
    });
    await Future<void>.delayed(Duration.zero);

    await expectLater(
      chat.compressDesktopSession(),
      throwsA(
        isA<TuiGatewayRpcError>().having((error) => error.code, 'code', 4009),
      ),
    );
    expect(gateway.slashExecCalls, 0);
    expect(gateway.commandDispatchCalls, 0);
    expect(chat.desktopCompactionLineageId, 'lineage-auto-manual');
  });

  test('cancelar limpia autocompactacion pero conserva lineage', () async {
    final gateway = _SnapshotGateway()
      ..snapshot = _snapshot({
        'session_id': 'runtime-auto-cancel',
        'session_key': 'stored-chat',
        'inflight': {
          'user': 'turno actual',
          'assistant': '',
          'streaming': true,
        },
        'running': true,
      });
    final chat = _chat('auto-cancel', gateway);
    addTearDown(chat.dispose);
    await chat.loadMessages();

    gateway.emit('status.update', const {
      'kind': 'compacting',
      '_lineage_root_id': 'lineage-after-cancel',
    });
    await Future<void>.delayed(Duration.zero);
    expect(chat.desktopAutoCompacting, isTrue);

    await chat.cancel();

    expect(chat.desktopAutoCompacting, isFalse);
    expect(chat.desktopCompactionLineageId, 'lineage-after-cancel');
  });

  test(
    'session.info idle limpia autocompactacion sin esperar otro terminal',
    () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-auto-idle',
          'session_key': 'stored-chat',
          'running': true,
        });
      final chat = _chat('auto-idle', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();

      gateway.emit('status.update', const {
        'kind': 'compacting',
        '_lineage_root_id': 'lineage-auto-idle',
      });
      await Future<void>.delayed(Duration.zero);
      expect(chat.desktopAutoCompacting, isTrue);

      gateway.emit('session.info', const {
        'info': {'running': false},
      });
      await Future<void>.delayed(Duration.zero);

      expect(chat.desktopAutoCompacting, isFalse);
      expect(chat.desktopCompressionInFlight, isFalse);
      expect(chat.desktopCompactionLineageId, 'lineage-auto-idle');
    },
  );

  test(
    'session.info running opens the turn of a chat at rest that saw no start',
    () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-info-open',
          'session_key': 'stored-chat',
        });
      final chat = _chat('info-open', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();
      expect(chat.isStreaming, isFalse);

      gateway.emit('session.info', const {
        'running': true,
        'turn_started_at': 1700000100,
      });
      await Future<void>.delayed(Duration.zero);

      expect(chat.isStreaming, isTrue);
      expect(chat.state, ChatPipelineState.waiting);
      expect(
        chat.desktopTurnStartedAt,
        DateTime.fromMillisecondsSinceEpoch(1700000100 * 1000, isUtc: true),
      );

      gateway.emit('message.delta', const {'text': 'reply seen live'});
      gateway.emit('message.complete', const {'text': 'reply seen live'});
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(chat.isStreaming, isFalse);
      expect(chat.assistantContent, 'reply seen live');
    },
  );

  test(
    'session.info running ordered after the terminal opens the next turn',
    () async {
      final producer = Object();
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-info-next',
          'session_key': 'stored-chat',
          'running': true,
          'inflight': {'assistant': '', 'streaming': true},
        });
      final chat = _chat('info-next', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();

      gateway.emit(
        'message.complete',
        const {'text': 'previous reply'},
        40,
        7,
        producer,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(chat.state, ChatPipelineState.completed);

      gateway.emit('session.info', const {'running': true}, 41, 7, producer);
      await Future<void>.delayed(Duration.zero);

      expect(chat.state, ChatPipelineState.waiting);
      expect(chat.isStreaming, isTrue);
      expect(chat.desktopTurnStartedAt, isNotNull);
    },
  );

  test(
    'session.info running that no order places after the terminal keeps it',
    () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-info-stale',
          'session_key': 'stored-chat',
          'running': true,
          'inflight': {'assistant': '', 'streaming': true},
        });
      final chat = _chat('info-stale', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();

      gateway.emit('message.complete', const {'text': 'settled reply'});
      await Future<void>.delayed(const Duration(milliseconds: 20));

      gateway.emit('session.info', const {'running': true});
      await Future<void>.delayed(Duration.zero);

      expect(chat.state, ChatPipelineState.completed);
      expect(chat.isStreaming, isFalse);
      expect(chat.assistantContent, 'settled reply');
    },
  );

  test(
    'desglose de contexto usa el runtime adoptado sin crear sesión',
    () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-context',
          'session_key': 'stored-chat',
        });
      final chat = _chat('resume-context', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();

      final breakdown = await chat.loadDesktopContextBreakdown();

      expect(breakdown?.contextUsed, 42);
      expect(gateway.contextBreakdownCalls, 1);
      expect(gateway.createCalls, 0);
    },
  );

  test(
    'compresión usa session.compress y adopta su respuesta autoritativa',
    () async {
      final gateway = _NativeCompressionGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-native-compress',
          'session_key': 'stored-chat',
          'messages': [
            {'role': 'user', 'content': 'uno'},
            {'role': 'assistant', 'content': 'dos'},
            {'role': 'user', 'content': 'tres'},
            {'role': 'assistant', 'content': 'cuatro'},
          ],
        })
        ..compressionResult = _nativeCompressionResult();
      final chat = _chat('native-compression-success', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();

      final result = await chat.compressDesktopSession(
        focusTopic: 'decisiones de release',
      );

      expect(result.accepted, DesktopCommandAcceptance.accepted);
      expect(result.attemptedRoute, DesktopCommandRoute.sessionCompress);
      expect(result.fallbackUsed, isFalse);
      expect(gateway.compressSessionCalls, 1);
      expect(gateway.compressRuntimeId, 'runtime-native-compress');
      expect(gateway.compressFocusTopic, 'decisiones de release');
      expect(gateway.slashExecCalls, 0);
      expect(gateway.commandDispatchCalls, 0);
      expect(chat.storedSessionId, 'stored-native-compressed');
      expect(chat.desktopRuntimeInfo.usage?.contextUsed, 4821);
      // Exact, complete terminal authority replaces the stale display transcript
      // immediately and appends one bounded editorial result for this runtime.
      expect(chat.messages.map((message) => message['content']), [
        'Compressed: 4 → 2 messages\nApprox request size: ~96,022 → ~4,821 tokens',
        'Contexto nativo listo',
        'Resumen nativo durable',
      ]);
      expect(chat.messages.first['display_kind'], 'compression_result');
      expect(chat.buildHistory(), [
        {'role': 'user', 'content': 'Resumen nativo durable'},
        {'role': 'assistant', 'content': 'Contexto nativo listo'},
      ]);
      expect(chat.desktopCompressionInFlight, isFalse);
    },
  );

  test(
    'aborted nativo reconcilia autoridad pero nunca comunica éxito',
    () async {
      final gateway = _NativeCompressionGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-native-aborted',
          'session_key': 'stored-chat',
          'messages': [
            {'role': 'user', 'content': 'uno'},
            {'role': 'assistant', 'content': 'dos'},
            {'role': 'user', 'content': 'tres'},
            {'role': 'assistant', 'content': 'cuatro'},
          ],
        })
        ..compressionResult = _nativeAbortedCompressionResult();
      final chat = _chat('native-compression-aborted', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();

      final result = await chat.compressDesktopSession();

      expect(result.compressionStatus, DesktopCompressionStatus.aborted);
      expect(result.accepted, DesktopCommandAcceptance.rejected);
      expect(result.output, isNull);
      expect(result.failure?.kind, CommandFailureKind.remote);
      expect(chat.storedSessionId, 'stored-native-aborted');
      expect(chat.messages.map((message) => message['content']), [
        'cuatro',
        'tres',
        'dos',
        'uno',
      ]);
      expect(gateway.slashExecCalls, 0);
      expect(gateway.commandDispatchCalls, 0);
      expect(chat.desktopCompressionInFlight, isFalse);
    },
  );

  test('lock_held nativo es busy/deferred y no toca el transcript', () async {
    final gateway = _NativeCompressionGateway()
      ..snapshot = _snapshot({
        'session_id': 'runtime-native-lock-held',
        'session_key': 'stored-chat',
        'messages': [
          {'role': 'user', 'content': 'uno'},
          {'role': 'assistant', 'content': 'dos'},
        ],
      })
      ..compressionResult = _nativeLockHeldCompressionResult();
    final chat = _chat('native-compression-lock-held', gateway);
    addTearDown(chat.dispose);
    await chat.loadMessages();
    final before = List<Map<String, dynamic>>.from(chat.messages);

    final result = await chat.compressDesktopSession();

    expect(result.compressionStatus, DesktopCompressionStatus.lockHeld);
    expect(result.accepted, DesktopCommandAcceptance.rejected);
    expect(result.failure?.kind, CommandFailureKind.conflict);
    expect(result.output, isNull);
    expect(chat.messages, before);
    expect(chat.storedSessionId, 'stored-chat');
    expect(gateway.slashExecCalls, 0);
    expect(gateway.commandDispatchCalls, 0);
    expect(chat.desktopCompressionInFlight, isFalse);
  });

  test(
    'REGRESSION_COMP_TYPED_ARM_ABORT claimed undispatched is cleaned',
    () async {
      final storage = _MemoryCompressionFenceStorage();
      final gateway = _lockHeldGateway('runtime-arm');
      final chat = _chat(
        'typed-arm',
        gateway,
        compressionRestoreStore: _lockHeldFenceStore(storage, 'arm-attempt'),
      );
      addTearDown(chat.dispose);
      await chat.loadMessages();
      storage.writeGate = Completer<void>();
      storage.writeEntered = Completer<void>();
      final pending = expectLater(
        chat.compressDesktopSession(),
        throwsA(isA<TuiGatewayRpcError>()),
      );
      await storage.writeEntered!.future;
      await chat.loadMessages();
      storage.writeGate!.complete();
      await pending;
      expect(storage.value, isNot(contains('arm-attempt')));
      expect(chat.desktopCompressionInFlight, isFalse);
      expect(gateway.compressSessionCalls, 0);
      expect(gateway.slashExecCalls + gateway.commandDispatchCalls, 0);
    },
  );

  for (final withContextProjection in [true, false]) {
    test(
      'REGRESSION_COMP_FIX3_REENTRANT_HYDRATION_NEVER_RECAPTURES_LOAD context=$withContextProjection',
      () async {
        final storage = _MemoryCompressionFenceStorage();
        final gateway = _lockHeldGateway('runtime-fix3-reentrant')
          ..compressionResult = withContextProjection
              ? _nativeCompressionResult()
              : DesktopCompressionResult.fromJson({
                  'status': 'compressed',
                  'info': {'stored_session_id': 'stored-native-compressed'},
                });
        var armed = false;
        var callbacks = 0;
        Future<void>? refresh;
        late final ActiveChat chat;
        chat = _chat(
          'fix3-reentrant',
          gateway,
          compressionRestoreStore: _lockHeldFenceStore(storage, 'fix3-attempt'),
          onEvent: (emitted) {
            if (!armed ||
                emitted != ActiveChatEvent.sessionInfo ||
                chat.storedSessionId != 'stored-native-compressed') {
              return;
            }
            armed = false;
            callbacks++;
            storage
              ..gatedReadCall = storage.readCalls + 1
              ..readEntered = Completer<void>()
              ..readGate = Completer<void>();
            refresh = chat.loadMessages();
          },
        );
        addTearDown(chat.dispose);
        await chat.loadMessages();
        armed = true;
        final presentation = await chat.compressDesktopSessionForPresentation();
        await storage.readEntered!.future;
        try {
          expect(callbacks, 1);
          expect(gateway.compressSessionCalls, 1);
          expect(
            presentation.command?.compressionStatus,
            DesktopCompressionStatus.compressed,
          );
          expect(presentation.failure, isNull);
          expect(
            storage.value,
            isNot(contains('fix3-attempt')),
            reason: 'durable settlement does not depend on presentation',
          );
          expect(
            presentation.projection.isCurrent,
            isFalse,
            reason:
                'external load epoch must not be recaptured while lookup waits',
          );
          expect(presentation.projection.isCurrent, isFalse);
        } finally {
          storage.readGate!.complete();
          await refresh;
        }
        expect(
          presentation.projection.isCurrent,
          isFalse,
          reason: 'finishing the refresh cannot revive A',
        );
        await chat.loadMessages();
        expect(presentation.projection.isCurrent, isFalse);
        chat.dispose();
        expect(presentation.projection.isCurrent, isFalse);
      },
    );
  }

  test(
    'REGRESSION_COMP_FIX2_CURRENT_RUNTIME_ACQUISITION_ERROR_IS_PRESENTABLE',
    () async {
      final gateway = _lockHeldGateway('runtime-fix2-acquisition-error')
        ..resumeExistingError = const TuiGatewayRpcError(
          'session.resume',
          'typed acquisition failure',
          code: 5555,
        );
      final chat = _chat(
        'fix2-current-acquisition-error',
        gateway,
        allowUnownedDesktopSnapshotForTesting: false,
      );
      addTearDown(chat.dispose);

      final presentation = await chat.compressDesktopSessionForPresentation();

      expect(
        presentation.failure,
        isA<TuiGatewayRpcError>().having((error) => error.code, 'code', 5555),
      );
      expect(presentation.command, isNull);
      expect(presentation.projection.isCurrent, isTrue);
      expect(presentation.projection.isCurrent, isTrue);
      expect(gateway.compressSessionCalls, 0);
      expect(gateway.slashExecCalls + gateway.commandDispatchCalls, 0);
    },
  );

  test(
    'REGRESSION_COMP_FIX2_OVERLAPPED_RUNTIME_ACQUISITION_STAYS_STALE',
    () async {
      final acquisitionA = Completer<DesktopSessionSnapshot>();
      final acquisitionB = Completer<DesktopSessionSnapshot>()
        ..complete(
          _snapshot({
            'session_id': 'runtime-fix2-external-B',
            'session_key': 'stored-chat',
            'messages': <Object>[],
          }),
        );
      final gateway = _lockHeldGateway('runtime-fix2-default')
        ..compressionResult = _nativeCompressionResult()
        ..resumeEntered = Completer<void>()
        ..resumeGates.addAll([acquisitionA, acquisitionB]);
      final chat = _chat(
        'fix2-overlapped-acquisition',
        gateway,
        allowUnownedDesktopSnapshotForTesting: false,
      );
      addTearDown(chat.dispose);

      final pending = chat.compressDesktopSessionForPresentation();
      await gateway.resumeEntered!.future;
      expect(
        await chat.ensureDesktopRuntime(acquireForExplicitAction: true),
        isTrue,
      );
      expect(chat.desktopRuntimeSessionId, 'runtime-fix2-external-B');

      acquisitionA.complete(
        _snapshot({
          'session_id': 'runtime-fix2-acquisition-A',
          'session_key': 'stored-chat',
          'messages': <Object>[],
        }),
      );
      final presentation = await pending;

      expect(gateway.compressRuntimeId, 'runtime-fix2-external-B');
      expect(
        presentation.command?.compressionStatus,
        DesktopCompressionStatus.compressed,
      );
      expect(presentation.failure, isNull);
      expect(presentation.projection.isCurrent, isFalse);
      expect(
        presentation.projection.isCurrent,
        isFalse,
        reason: 'A cannot adopt the external acquisition B as its own delta',
      );
      expect(chat.desktopCompressionInFlight, isFalse);
    },
  );

  test('REGRESSION_COMP_LOCK_HELD recreation with same store is unfenced after '
      'cleanup', () async {
    final storage = _MemoryCompressionFenceStorage();
    final gateway = _lockHeldGateway('runtime-lock-held-recreated');
    final first = _chat(
      'lock-held-recreated',
      gateway,
      compressionRestoreStore: _lockHeldFenceStore(storage, 'first-attempt'),
    );
    await first.loadMessages();
    await first.compressDesktopSession();
    expect(storage.value, isNot(contains('first-attempt')));
    first.dispose();

    final recreated = _chat(
      'lock-held-recreated',
      gateway,
      compressionRestoreStore: _lockHeldFenceStore(storage, 'second-attempt'),
    );
    addTearDown(recreated.dispose);
    await Future<void>.delayed(Duration.zero);

    final result = await recreated.compressDesktopSession();

    expect(result.compressionStatus, DesktopCompressionStatus.lockHeld);
    expect(gateway.compressSessionCalls, 2);
    expect(storage.value, isNot(contains('second-attempt')));
  });

  test(
    'stop-parked gateway-accepted prompt can be deleted from the local queue',
    () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-parked-accepted',
          'session_key': 'stored-chat',
          'messages': <Object>[],
          'inflight': {
            'user': 'actual',
            'assistant': 'parcial',
            'streaming': true,
          },
          'queued': {'user': 'después'},
          'running': true,
          'status': 'working',
        });
      final chat = _chat('parked-accepted-delete', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();
      expect(chat.queuedEntries, isEmpty);
      expect(chat.messages.any((row) => row['content'] == 'después'), isTrue);

      await chat.cancel();

      expect(chat.queueParked, isTrue);
      final parked = chat.queuedEntries.single;
      expect(parked.text, 'después');
      expect(parked.kind, QueuedEntryKind.text);
      expect(await chat.cancelQueuedByIdentity(parked.id), isTrue);
      expect(chat.queuedEntries, isEmpty);
      expect(chat.queuedMessages, isEmpty);
    },
  );

  group('fail-open compression restore (Hermes Desktop has no fence)', () {
    Map<String, dynamic> ring(String state, {String runtime = 'runtime-a'}) {
      if (state == 'gone') {
        return {'events': <Object>[], 'latest_seq': 0, 'truncated': false};
      }
      return {
        'events': [
          {
            'type': 'status.update',
            'session_id': runtime,
            'seq': 1,
            'payload': {
              'kind': 'compressing',
              'text': 'compressing 38 messages (~32,200 tok)',
            },
          },
          if (state == 'done')
            {
              'type': 'status.update',
              'session_id': runtime,
              'seq': 2,
              'payload': {'kind': 'status', 'text': 'ready'},
            },
        ],
        'latest_seq': state == 'done' ? 2 : 1,
        'truncated': false,
        'epoch': 'epoch-a',
      };
    }

    Future<CompressionRestoreStore> recorded(
      _MemoryCompressionFenceStorage storage, {
      required String connectionId,
      String stored = 'stored-chat',
      int? startedAtMs,
    }) async {
      final store = CompressionRestoreStore(storage: storage);
      await store.save(
        CompressionRestoreRecord(
          connectionId: connectionId,
          profile: 'default',
          storedSessionId: stored,
          runtimeId: 'runtime-a',
          startedAtMs:
              startedAtMs ?? DateTime.now().millisecondsSinceEpoch - 42000,
        ),
      );
      return store;
    }

    http.Client rowClient(int messageCount) => MockClient(
      (_) async => http.Response(
        jsonEncode({
          'session': {'id': 'stored-chat', 'message_count': messageCount},
        }),
        200,
      ),
    );

    test('positive evidence restores display-only progress with the real '
        'start, never a lock, and settles with the outcome once', () async {
      final storage = _MemoryCompressionFenceStorage();
      final startedAtMs = DateTime.now().millisecondsSinceEpoch - 42000;
      await recorded(
        storage,
        connectionId: 'restore-positive',
        startedAtMs: startedAtMs,
      );
      var state = 'running';
      final gateway = _ReplayProbeGateway(() => ring(state));
      final events = <ActiveChatEvent>[];
      final chat = _chat(
        'restore-positive',
        gateway,
        compressionRestoreStore: CompressionRestoreStore(storage: storage),
        compressionRestoreProbeInterval: const Duration(milliseconds: 5),
        client: rowClient(38),
        storedMessageLoader: (_, _) async => const [
          {'id': 'row-1', 'role': 'user', 'content': 'Hola'},
        ],
        onEvent: events.add,
      );
      addTearDown(chat.dispose);
      await Future<void>.delayed(const Duration(milliseconds: 60));

      expect(gateway.replayRuntimeIds, contains('runtime-a'));
      expect(chat.desktopRestoredCompressionRunning, isTrue);
      expect(chat.desktopManualCompressionInFlight, isFalse);
      expect(chat.desktopCompressionInFlight, isFalse);
      expect(chat.sessionActivity.compacting, isTrue);
      expect(chat.sessionActivity.active, isFalse);
      expect(
        chat.desktopCompactionStartedAt,
        DateTime.fromMillisecondsSinceEpoch(startedAtMs),
      );
      expect(chat.desktopCompactionMessagesBefore, 38);
      // Many probes ran; the running state was announced exactly once, so
      // the chat's passive reader is not re-armed on every probe.
      expect(gateway.replayRuntimeIds.length, greaterThan(3));
      expect(
        events.where((event) => event == ActiveChatEvent.sessionInfo),
        hasLength(1),
      );

      // Fail-open: sending is never blocked locally by restored state.
      gateway.createSnapshot = null;
      gateway.snapshot = _snapshot({
        'session_id': 'runtime-b',
        'session_key': 'stored-chat',
      });
      expect(
        await chat.send(
          fullText: 'sigo escribiendo',
          model: 'hermes-agent',
          history: const [],
        ),
        isTrue,
      );
      expect(gateway.submitPromptCalls, 1);

      state = 'done';
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(chat.desktopRestoredCompressionRunning, isFalse);
      expect(chat.sessionActivity.compacting, isFalse);
      // Only THAT it finished is known after a restart: one signal, no facts.
      expect(chat.takeRestoredCompressionFinished(), isTrue);
      expect(chat.takeRestoredCompressionFinished(), isFalse);
      expect(
        await CompressionRestoreStore(storage: storage).lookup(
          connectionId: 'restore-positive',
          profile: 'default',
          storedSessionId: 'stored-chat',
        ),
        isNull,
      );
    });

    for (final state in ['done', 'gone']) {
      test('no positive evidence ($state) shows nothing and drops the '
          'record', () async {
        final storage = _MemoryCompressionFenceStorage();
        await recorded(storage, connectionId: 'restore-none-$state');
        final gateway = _ReplayProbeGateway(() => ring(state));
        final chat = _chat(
          'restore-none-$state',
          gateway,
          compressionRestoreStore: CompressionRestoreStore(storage: storage),
          client: rowClient(38),
        );
        addTearDown(chat.dispose);
        await Future<void>.delayed(const Duration(milliseconds: 40));

        expect(chat.desktopRestoredCompressionRunning, isFalse);
        expect(chat.sessionActivity.compacting, isFalse);
        expect(chat.desktopCompactionStartedAt, isNull);
        expect(chat.takeRestoredCompressionFinished(), isFalse);
        expect(
          await CompressionRestoreStore(storage: storage).lookup(
            connectionId: 'restore-none-$state',
            profile: 'default',
            storedSessionId: 'stored-chat',
          ),
          isNull,
        );
      });
    }

    test('a gateway without the replay probe (or an unreadable store) never '
        'shows or blocks anything', () async {
      final storage = _MemoryCompressionFenceStorage()
        ..readError = StateError('keystore');
      final chat = _chat(
        'restore-unreadable',
        _SnapshotGateway()
          ..snapshot = _snapshot({
            'session_id': 'runtime-u',
            'session_key': 'stored-chat',
          }),
        compressionRestoreStore: CompressionRestoreStore(storage: storage),
      );
      addTearDown(chat.dispose);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(chat.desktopCompactionVisible, isFalse);
      expect(chat.sessionActivity.compacting, isFalse);
    });

    test('a live /compress records the stored id + runtime and clears it on '
        'the RPC outcome', () async {
      final storage = _MemoryCompressionFenceStorage();
      final gate = Completer<DesktopCompressionResult>();
      final gateway = _NativeCompressionGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-live',
          'session_key': 'stored-chat',
          'messages': const <Map<String, dynamic>>[],
        })
        ..compressionResult = _nativeCompressionResult()
        ..nativeCompressionGate = gate;
      final chat = _chat(
        'restore-live',
        gateway,
        compressionRestoreStore: CompressionRestoreStore(storage: storage),
      );
      addTearDown(chat.dispose);
      await chat.loadMessages();

      final compression = chat.compressDesktopSession();
      while (gateway.compressSessionCalls == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      // Live path unchanged: the composer lock and the dock state.
      expect(chat.desktopManualCompressionInFlight, isTrue);
      final record = await CompressionRestoreStore(storage: storage).lookup(
        connectionId: 'restore-live',
        profile: 'default',
        storedSessionId: 'stored-chat',
      );
      expect(record?.runtimeId, 'runtime-live');

      gate.complete(gateway.compressionResult);
      await compression;
      expect(chat.desktopManualCompressionInFlight, isFalse);
      expect(
        await CompressionRestoreStore(storage: storage).lookup(
          connectionId: 'restore-live',
          profile: 'default',
          storedSessionId: 'stored-chat',
        ),
        isNull,
      );
    });

    test('a chat created in this process is recorded by its stored id and '
        'restored when reopened by that id', () async {
      final storage = _MemoryCompressionFenceStorage();
      final gate = Completer<DesktopCompressionResult>();
      final gateway = _NativeCompressionGateway()
        ..createSnapshot = DesktopSessionSnapshot.fromJson(
          const {
            'session_id': 'runtime-created',
            'session_key': 'stored-created',
            'messages': <Object>[],
          },
          requestedStoredSessionId: '',
          created: true,
          method: 'session.create',
        )
        ..snapshot = DesktopSessionSnapshot.fromJson(
          const {
            'session_id': 'runtime-created',
            'session_key': 'stored-created',
            'messages': <Object>[],
          },
          requestedStoredSessionId: 'stored-created',
          created: false,
          method: 'session.resume',
        )
        ..compressionResult = _nativeCompressionResult()
        ..nativeCompressionGate = gate;
      final first = _chat(
        'restore-created',
        gateway,
        sessionId: 'mob-created',
        allowUnownedDesktopSnapshotForTesting: false,
        compressionRestoreStore: CompressionRestoreStore(storage: storage),
      );
      addTearDown(first.dispose);
      first.markStoredSessionMissing();
      expect(
        await first.send(
          fullText: 'primer turno',
          model: 'hermes-agent',
          history: const [],
        ),
        isTrue,
      );
      gateway.emit('message.complete', const {'text': 'hecho'});
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final compression = first.compressDesktopSession();
      while (gateway.compressSessionCalls == 0) {
        await Future<void>.delayed(Duration.zero);
      }

      // "Kill": a new process reopens the chat from the list by stored id.
      final probe = _ReplayProbeGateway(
        () => ring('running', runtime: 'runtime-created'),
      );
      final reopened = _chat(
        'restore-created',
        probe,
        sessionId: 'stored-created',
        compressionRestoreStore: CompressionRestoreStore(storage: storage),
      );
      addTearDown(reopened.dispose);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(probe.replayRuntimeIds, contains('runtime-created'));
      expect(reopened.desktopRestoredCompressionRunning, isTrue);
      expect(reopened.desktopManualCompressionInFlight, isFalse);

      gate.complete(gateway.compressionResult);
      await compression;
    });

    test('a pending (compute host) /compress stays live until the gateway\'s '
        'terminal status', () async {
      final gateway = _NativeCompressionGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-pending',
          'session_key': 'stored-chat',
        })
        ..compressionResult = _nativePendingCompressionResult();
      final chat = _chat('restore-pending', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();
      await chat.compressDesktopSession();
      expect(chat.desktopManualCompressionInFlight, isTrue);

      gateway.emit('status.update', const {'kind': 'status', 'text': 'ready'});
      await Future<void>.delayed(Duration.zero);
      expect(chat.desktopManualCompressionInFlight, isFalse);
      expect(chat.sessionActivity.compacting, isFalse);
    });

    test('a lost /compress reply never keeps a lock; only the replay ring '
        'can show it as still running', () async {
      final gateway = _NativeCompressionGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-lost',
          'session_key': 'stored-chat',
        })
        ..compressError = TimeoutException('lost reply');
      final chat = _chat('restore-lost', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();
      await expectLater(chat.compressDesktopSession(), throwsA(anything));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(chat.desktopManualCompressionInFlight, isFalse);
      expect(chat.desktopCompressionInFlight, isFalse);
    });
  });

  test('REGRESSION_COMP_SESSION_ACTIVITY a manual /compress in flight surfaces '
      'as compacting in sessionActivity, and clears when it settles', () async {
    final compressionGate = Completer<DesktopCompressionResult>();
    final gateway = _NativeCompressionGateway()
      ..snapshot = _snapshot({
        'session_id': 'runtime-activity-manual',
        'session_key': 'stored-chat',
        'messages': const <Map<String, dynamic>>[],
      })
      ..compressionResult = _nativeCompressionResult()
      ..nativeCompressionGate = compressionGate;
    final chat = _chat('activity-manual', gateway);
    addTearDown(chat.dispose);
    await chat.loadMessages();
    expect(chat.sessionActivity.compacting, isFalse);
    expect(chat.sessionActivity.kind, SessionActivityKind.idle);

    final compression = chat.compressDesktopSession();
    while (gateway.compressSessionCalls == 0) {
      await Future<void>.delayed(Duration.zero);
    }

    // Manual /compress never opens a turn, so foregroundTurn stays false:
    // the old `_desktopAutoCompacting`-only check could not see it at all.
    expect(chat.isStreaming, isFalse);
    expect(chat.desktopAutoCompacting, isFalse);
    expect(chat.sessionActivity.foregroundTurn, isFalse);
    expect(chat.sessionActivity.kind, SessionActivityKind.compacting);
    expect(chat.sessionActivity.showsActivity, isTrue);
    expect(chat.sessionActivity.active, isFalse);

    compressionGate.complete(gateway.compressionResult);
    await compression;

    expect(chat.desktopCompressionInFlight, isFalse);
    expect(chat.sessionActivity.compacting, isFalse);
    expect(chat.sessionActivity.kind, SessionActivityKind.idle);
  });

  test(
    'resultado nativo de otro root falla antes de cambiar autoridad',
    () async {
      final gateway = _NativeCompressionGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-native-foreign-root',
          'session_key': 'stored-chat',
          'messages': [
            {'role': 'user', 'content': 'mantener'},
            {'role': 'assistant', 'content': 'sin cambio'},
          ],
        })
        ..compressionResult = DesktopCompressionResult.fromJson({
          'status': 'compressed',
          'turn_isolation': true,
          'info': {
            'stored_session_id': 'foreign-tip',
            '_lineage_root_id': 'foreign-root',
          },
          'messages': [
            {'role': 'assistant', 'content': 'no debe aplicarse'},
          ],
        });
      final chat = _chat(
        'native-compression-foreign-root',
        gateway,
        logicalSessionId: 'expected-root',
      );
      addTearDown(chat.dispose);
      await chat.loadMessages();
      final before = List<Map<String, dynamic>>.from(chat.messages);

      await expectLater(
        chat.compressDesktopSession(),
        throwsA(
          isA<TuiGatewayRpcError>().having((error) => error.code, 'code', 4004),
        ),
      );

      expect(chat.messages, before);
      expect(chat.storedSessionId, 'stored-chat');
      expect(gateway.slashExecCalls, 0);
      expect(gateway.commandDispatchCalls, 0);
    },
  );

  test(
    'compresión espera y reintenta la migración durable del tombstone',
    () async {
      final gateway = _NativeCompressionGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-compress-durable-tombstone',
          'session_key': 'stored-chat',
          'messages': [
            {
              'message_id': 'cancelled-user-id',
              'role': 'user',
              'content': 'turno cancelado',
            },
            {
              'message_id': 'cancelled-answer-id',
              'role': 'assistant',
              'content': 'respuesta que Stop oculta',
            },
          ],
        })
        ..compressionResult = _nativeCompressionResult();
      final retryGate = Completer<void>();
      final persisted = <CancelledTurnTombstone>[];
      var persistCalls = 0;
      final chat = _chat(
        'compression-durable-tombstone',
        gateway,
        initialCancelledTurnTombstones: const [
          CancelledTurnTombstone(content: 'turno cancelado', firstUser: true),
        ],
        onCancelledTurn: (tombstone) async {
          persistCalls++;
          persisted.add(tombstone);
          if (persistCalls == 1) {
            throw StateError('secure storage temporarily unavailable');
          }
          await retryGate.future;
        },
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();
      while (persistCalls < 1) {
        await Future<void>.delayed(Duration.zero);
      }
      await Future<void>.delayed(Duration.zero);

      final compression = chat.compressDesktopSession();
      while (persistCalls < 2) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(gateway.compressSessionCalls, 0);
      retryGate.complete();

      final result = await compression;
      expect(result.accepted, DesktopCommandAcceptance.accepted);
      expect(gateway.compressSessionCalls, 1);
      expect(persisted.last.cancelledMessageId, 'cancelled-user-id');
    },
  );

  test('compresión acepta un Stop durable ligado solo por row id', () async {
    final gateway = _NativeCompressionGateway()
      ..snapshot = _snapshot({
        'session_id': 'runtime-compress-row-tombstone',
        'session_key': 'stored-chat',
        'messages': [
          {'row_id': 73, 'role': 'user', 'content': 'turno detenido'},
          {'row_id': 74, 'role': 'assistant', 'content': 'respuesta cancelada'},
        ],
      })
      ..compressionResult = _nativeCompressionResult();
    final chat = _chat(
      'compression-row-tombstone',
      gateway,
      initialCancelledTurnTombstones: const [
        CancelledTurnTombstone(content: 'turno detenido', cancelledRowId: 73),
      ],
    );
    addTearDown(chat.dispose);

    await chat.loadMessages();
    final result = await chat.compressDesktopSession();

    expect(result.accepted, DesktopCommandAcceptance.accepted);
    expect(gateway.compressSessionCalls, 1);
  });

  test(
    'resultado de compresión no pisa un refresh nuevo mientras persiste metadata',
    () async {
      const initialRows = <Map<String, dynamic>>[
        {'role': 'user', 'content': 'uno'},
        {'role': 'assistant', 'content': 'dos'},
      ];
      const refreshedRows = <Map<String, dynamic>>[
        {
          'message_id': 'refresh-user',
          'role': 'user',
          'content': 'estado posterior al refresh',
        },
        {
          'message_id': 'refresh-answer',
          'role': 'assistant',
          'content': 'respuesta posterior al refresh',
        },
      ];
      var storedRows = initialRows;
      final compressionGate = Completer<DesktopCompressionResult>();
      final persisted = <CancelledTurnTombstone>[];
      final gateway = _NativeCompressionGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-compression-refresh-race',
          'session_key': 'stored-chat',
          'messages': initialRows,
        })
        ..compressionResult = _nativeCompressionResult()
        ..nativeCompressionGate = compressionGate;
      final chat = _chat(
        'compression-refresh-race',
        gateway,
        storedMessageLoader: (_, _) async => storedRows,
        onCancelledTurn: (tombstone) async => persisted.add(tombstone),
      );
      addTearDown(chat.dispose);
      await chat.loadMessages(expectedMessageCount: initialRows.length);

      final compression = chat.compressDesktopSession();
      while (gateway.compressSessionCalls == 0) {
        await Future<void>.delayed(Duration.zero);
      }

      // Simula un tombstone creado mientras el RPC remoto ya está en curso.
      // El resultado viejo no puede invalidarlo ni publicarse por encima de un
      // Refresh que ya ganó el epoch mientras el RPC seguía pendiente.
      await chat.cancel();
      expect(persisted, hasLength(1));
      expect(persisted.single.invalidated, isFalse);

      storedRows = refreshedRows;
      gateway.snapshot = _snapshot({
        'session_id': 'runtime-compression-refresh-race',
        'session_key': 'stored-chat',
        'messages': refreshedRows,
      });
      await chat.loadMessages(expectedMessageCount: refreshedRows.length);
      expect(
        chat.messages.map((message) => message['content']),
        contains('respuesta posterior al refresh'),
      );

      compressionGate.complete(gateway.compressionResult);
      await compression;

      expect(
        chat.messages.map((message) => message['content']),
        containsAll(const [
          'respuesta posterior al refresh',
          'estado posterior al refresh',
        ]),
      );
      expect(chat.storedSessionId, 'stored-chat');
      expect(persisted, hasLength(1));
      expect(persisted.single.invalidated, isFalse);
      expect(persisted.single.cancelledMessageId, isNull);
    },
  );

  test(
    'method not found de session.compress usa compatibilidad antigua una vez',
    () async {
      final gateway = _NativeCompressionGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-native-legacy',
          'session_key': 'stored-chat',
          'messages': [
            {'role': 'user', 'content': 'uno'},
            {'role': 'assistant', 'content': 'dos'},
          ],
        })
        ..snapshotAfterCommand = _compressedSnapshot()
        ..compressionResult = _nativeCompressionResult()
        ..compressError = const TuiGatewayRpcError(
          'session.compress',
          'Method not found',
          code: -32601,
        );
      final chat = _chat('native-compression-legacy', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();

      final result = await chat.compressDesktopSession();

      expect(result.attemptedRoute, DesktopCommandRoute.slashExec);
      expect(gateway.compressSessionCalls, 1);
      expect(gateway.slashExecCalls, 1);
      expect(gateway.commandDispatchCalls, 0);
    },
  );

  test(
    'reconciliación legacy de compresión sanea error inflight remoto',
    () async {
      final gateway = _NativeCompressionGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-compression-private-error',
          'session_key': 'stored-chat',
          'messages': [
            {'role': 'user', 'content': 'historial público'},
          ],
        })
        ..snapshotAfterCommand = _snapshot({
          'session_id': 'runtime-compression-private-error',
          'session_key': 'stored-chat',
          'messages': [
            {'role': 'user', 'content': 'historial público'},
          ],
          'inflight': {
            'user': 'continúa',
            'assistant': '',
            'streaming': false,
            'error': 'PRIVATE_COMPRESSION_SNAPSHOT_ERROR',
            'status': 'error',
            'recoverable': true,
          },
        })
        ..compressionResult = _nativeCompressionResult()
        ..compressError = const TuiGatewayRpcError(
          'session.compress',
          'Method not found',
          code: -32601,
        );
      final chat = _chat('compression-private-snapshot', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();

      final result = await chat.compressDesktopSession();

      expect(result.accepted, DesktopCommandAcceptance.accepted);
      expect(gateway.compressSessionCalls, 1);
      expect(gateway.slashExecCalls, 1);
      final serialized = chat.messages.toString();
      expect(serialized, isNot(contains('PRIVATE_COMPRESSION_SNAPSHOT_ERROR')));
      expect(serialized, contains('historial público'));
      expect(
        chat.messages.where((m) => m['role'] == 'assistant_error'),
        isEmpty,
      );
      expect(chat.desktopCompressionInFlight, isFalse);
    },
  );

  test(
    'refresh durante method-not-found nativo cancela el fallback remoto',
    () async {
      const initialRows = <Map<String, dynamic>>[
        {'message_id': 'initial-user', 'role': 'user', 'content': 'uno'},
        {'message_id': 'initial-answer', 'role': 'assistant', 'content': 'dos'},
      ];
      const refreshedRows = <Map<String, dynamic>>[
        {
          'message_id': 'refreshed-user',
          'role': 'user',
          'content': 'estado nuevo',
        },
        {
          'message_id': 'refreshed-answer',
          'role': 'assistant',
          'content': 'respuesta nueva',
        },
      ];
      var storedRows = initialRows;
      final nativeGate = Completer<DesktopCompressionResult>();
      final gateway = _NativeCompressionGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-native-fallback-race',
          'session_key': 'stored-chat',
          'messages': initialRows,
        })
        ..compressionResult = _nativeCompressionResult()
        ..nativeCompressionGate = nativeGate;
      final chat = _chat(
        'native-fallback-race',
        gateway,
        storedMessageLoader: (_, _) async => storedRows,
      );
      addTearDown(chat.dispose);
      await chat.loadMessages(expectedMessageCount: initialRows.length);

      final compression = chat.compressDesktopSession();
      while (gateway.compressSessionCalls == 0) {
        await Future<void>.delayed(Duration.zero);
      }

      storedRows = refreshedRows;
      gateway.snapshot = _snapshot({
        'session_id': 'runtime-native-fallback-race',
        'session_key': 'stored-chat',
        'messages': refreshedRows,
      });
      await chat.loadMessages(expectedMessageCount: refreshedRows.length);

      nativeGate.completeError(
        const TuiGatewayRpcError(
          'session.compress',
          'Method not found',
          code: -32601,
        ),
      );
      await expectLater(
        compression,
        throwsA(
          isA<TuiGatewayRpcError>().having((error) => error.code, 'code', 4009),
        ),
      );

      expect(gateway.slashExecCalls, 0);
      expect(gateway.commandDispatchCalls, 0);
      expect(
        chat.messages.map((message) => message['content']),
        containsAll(const ['estado nuevo', 'respuesta nueva']),
      );
    },
  );

  test('legacy acceptance does not project an uncorrelated snapshot', () async {
    final gateway = _SnapshotGateway()
      ..snapshot = _snapshot({
        'session_id': 'runtime-compress',
        'session_key': 'stored-chat',
        'messages': [
          {'role': 'user', 'content': 'uno'},
          {'role': 'assistant', 'content': 'dos'},
          {'role': 'user', 'content': 'tres'},
          {'role': 'assistant', 'content': 'cuatro'},
        ],
      })
      ..snapshotAfterCommand = _compressedSnapshot();
    final chat = _chat('compression-success', gateway);
    addTearDown(chat.dispose);
    await chat.loadMessages();

    final result = await chat.compressDesktopSession(
      focusTopic: 'decisiones de release',
    );

    expect(result.accepted, DesktopCommandAcceptance.accepted);
    expect(result.attemptedRoute, DesktopCommandRoute.slashExec);
    expect(result.fallbackUsed, isFalse);
    expect(gateway.slashExecCalls, 1);
    expect(gateway.commandDispatchCalls, 0);
    expect(gateway.slashRuntimeId, 'runtime-compress');
    expect(gateway.slashCommand, 'compress decisiones de release');
    expect(chat.storedSessionId, 'stored-chat');
    expect(chat.messages, hasLength(4));
    expect(chat.messages.first['content'], 'cuatro');
    expect(chat.messages.last['content'], 'uno');
    expect(chat.desktopCompressionInFlight, isFalse);
  });

  group('slash commands as on Desktop (ORDEN-COMANDOS)', () {
    // the owner, APK 9708, a new empty chat: a ~900-character /goal answered
    // «Hermes no pudo ejecutar ese comando». Console refused any argument
    // past 500 (code 4004) before reaching Hermes; neither Hermes nor
    // Desktop have such a limit.
    const freeText = [
      'goal',
      'plan',
      'queue',
      'steer',
      'subgoal',
      'loop',
      'heartbeat',
    ];
    final args = <String, String>{
      'short': 'revisar la app',
      '600': List<String>.filled(600, 'a').join(),
      '5000': List<String>.filled(5000, 'b').join(),
      'multiline': 'Primera línea\nSegunda línea\n\n  tercera, sangrada',
      'unicode': 'Objetivo «sí» — "comillas", \'simples\', áéíóú ñ, 🚀👩🏽‍💻',
    };

    DesktopSessionSnapshot created() => DesktopSessionSnapshot.fromJson(
      const {
        'session_id': 'runtime-created',
        'session_key': 'stored-created',
        'messages': <Object>[],
      },
      requestedStoredSessionId: '',
      created: true,
      method: 'session.create',
    );

    test('a session that is stopped: every free-text command, every '
        'argument, reaches Hermes as typed', () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-stopped',
          'session_key': 'stored-chat',
        });
      final chat = _chat('commands-stopped', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();

      for (final name in freeText) {
        for (final MapEntry(key: shape, value: arg) in args.entries) {
          await chat.executeDesktopSlash(name, arg: arg);
          expect(gateway.slashRuntimeId, 'runtime-stopped');
          expect(gateway.slashCommand, '$name $arg', reason: '$name $shape');
        }
      }
      expect(gateway.slashExecCalls, freeText.length * args.length);
      expect(gateway.createCalls, 0);
    });

    test('a turn running: the command still reaches Hermes', () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-live',
          'session_key': 'stored-chat',
          'running': true,
          'status': 'working',
        });
      final chat = _chat('commands-live', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();
      // A turn in flight on the server (nothing streamed yet: executing).
      expect(
        chat.state,
        anyOf(ChatPipelineState.executing, ChatPipelineState.streaming),
      );

      await chat.executeDesktopSlash('goal', arg: args['5000']!);

      expect(gateway.slashExecCalls, 1);
      expect(gateway.slashCommand, 'goal ${args['5000']}');
    });

    for (final markedMissing in [true, false]) {
      test('a new empty chat (${markedMissing ? 'known' : 'not yet known'} '
          'to be missing): Hermes creates the session first, as Desktop '
          'does, then runs the command in it', () async {
        final gateway = _SnapshotGateway()
          ..createSnapshot = created()
          ..resumeExistingError = const TuiGatewayRpcError(
            'session.resume',
            'session not found',
            code: 4007,
          );
        final chat = _chat(
          'commands-empty-$markedMissing',
          gateway,
          sessionId: 'mob-empty-$markedMissing',
        );
        addTearDown(chat.dispose);
        if (markedMissing) chat.markStoredSessionMissing();

        await chat.executeDesktopSlash('goal', arg: args['multiline']!);

        expect(gateway.createCalls, 1);
        expect(gateway.resumeExistingCalls, 0);
        expect(gateway.slashExecCalls, 1);
        expect(gateway.slashRuntimeId, 'runtime-created');
        expect(gateway.slashCommand, 'goal ${args['multiline']}');
        expect(chat.storedSessionId, 'stored-created');
        expect(chat.createdDraftSessionId, 'stored-created');
        expect(chat.storedSessionKnownMissing, isFalse);

        // A second command uses that same session.
        await chat.executeDesktopSlash('goal', arg: 'status');
        expect(gateway.createCalls, 1);
        expect(gateway.slashRuntimeId, 'runtime-created');
      });
    }

    test(
      'a new empty chat whose create Hermes refuses: its reason, as is',
      () async {
        final gateway = _SnapshotGateway()
          ..createSnapshot = null
          ..resumeExistingError = const TuiGatewayRpcError(
            'session.resume',
            'session not found',
            code: 4007,
          );
        final chat = _chat(
          'commands-create-fails',
          gateway,
          sessionId: 'mob-x',
        );
        addTearDown(chat.dispose);

        await expectLater(
          chat.executeDesktopSlash('goal', arg: 'algo'),
          throwsA(isA<StateError>()),
        );
        expect(gateway.createCalls, 1);
        expect(gateway.slashExecCalls, 0);
      },
    );

    test('read-only: refused with 403 before anything runs', () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-ro',
          'session_key': 'stored-chat',
        });
      final chat = _chat('commands-ro', gateway, readOnly: true);
      addTearDown(chat.dispose);
      await chat.loadMessages();

      await expectLater(
        chat.executeDesktopSlash('goal', arg: 'algo'),
        throwsA(
          isA<TuiGatewayRpcError>().having((error) => error.code, 'code', 403),
        ),
      );
      expect(gateway.slashExecCalls, 0);
      expect(gateway.createCalls, 0);
    });

    test('only past the safety bound is an argument refused before the RPC',
        () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-command-limit',
          'session_key': 'stored-chat',
        });
      final chat = _chat('command-limit', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();

        // 501, the old limit plus one, and the bound itself go through.
        for (final length in [501, commandArgumentMaxLength]) {
          await chat.executeDesktopSlash(
            'usage',
            arg: List<String>.filled(length, 'x').join(),
          );
        }
        expect(gateway.slashExecCalls, 2);

        await expectLater(
          chat.executeDesktopSlash(
            'usage',
            arg: List<String>.filled(commandArgumentMaxLength + 1, 'x').join(),
          ),
          throwsA(
            isA<TuiGatewayRpcError>().having(
              (error) => error.code,
              'code',
              4004,
            ),
          ),
        );
        expect(gateway.slashExecCalls, 2);
      },
    );
  });

  test('compresión bloquea otra compresión y nuevos turnos', () async {
    final gate = Completer<DesktopCommandRpcResult>();
    final gateway = _SnapshotGateway()
      ..snapshot = _snapshot({
        'session_id': 'runtime-compress-busy',
        'session_key': 'stored-chat',
        'messages': [
          {'role': 'user', 'content': 'uno'},
          {'role': 'assistant', 'content': 'dos'},
          {'role': 'user', 'content': 'tres'},
          {'role': 'assistant', 'content': 'cuatro'},
        ],
      })
      ..snapshotAfterCommand = _compressedSnapshot()
      ..compressionGate = gate;
    final chat = _chat('compression-busy', gateway);
    addTearDown(chat.dispose);
    await chat.loadMessages();

    final running = chat.compressDesktopSession();
    await Future<void>.delayed(Duration.zero);
    expect(chat.desktopCompressionInFlight, isTrue);

    await expectLater(
      chat.compressDesktopSession(),
      throwsA(
        isA<TuiGatewayRpcError>().having((error) => error.code, 'code', 4009),
      ),
    );
    await expectLater(
      chat.send(
        fullText: 'no enviar',
        model: 'hermes-agent',
        history: const [],
      ),
      throwsA(
        isA<TuiGatewayRpcError>().having((error) => error.code, 'code', 4009),
      ),
    );
    await expectLater(
      chat.steer('no steering durante compresion manual'),
      throwsA(
        isA<TuiGatewayRpcError>().having((error) => error.code, 'code', 4009),
      ),
    );
    expect(gateway.steerCalls, 0);

    gate.complete(
      const DesktopCommandRpcResult(
        kind: DesktopCommandDispatchKind.none,
        accepted: DesktopCommandAcceptance.accepted,
      ),
    );
    await running;
    // Fail-open: an uncorrelated legacy acceptance no longer holds a lock;
    // only the gateway's replay ring could show it as still running.
    expect(chat.desktopCompressionInFlight, isFalse);
  });

  test(
    'un mensaje estructurado guarda su id interno sin publicarlo ni releer',
    () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-artifacts',
          'session_key': 'stored-chat',
          'messages': [
            {
              'role': 'user',
              'message_id': 'message-text',
              'content': 'solo texto',
            },
            {
              'role': 'assistant',
              'message_id': 'message-artifact',
              'content': [
                {'type': 'text', 'text': 'resultado'},
                {
                  'type': 'document',
                  'artifact_id': 'artifact-1',
                  'name': 'resultado.pdf',
                },
              ],
            },
          ],
        });
      final chat = _chat(
        'resume-artifacts',
        gateway,
        logicalSessionId: 'lineage-root',
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();

      expect(gateway.resumeExistingCalls, 1);
      expect(
        chat.internalMessagesForTesting.first['_desktopMessageId'],
        'message-artifact',
      );
      expect(chat.messages.first.containsKey('_desktopMessageId'), isFalse);
      await chat.loadMessages();
      expect(gateway.resumeExistingCalls, 2);
    },
  );

  test('4007 al cargar usa REST pero nunca crea', () async {
    final gateway = _SnapshotGateway()
      ..resumeExistingError = const TuiGatewayRpcError(
        'session.resume',
        'not found',
        code: 4007,
      );
    final chat = _chat(
      'resume-fallback',
      gateway,
      client: MockClient(
        (_) async => http.Response(
          '{"data":[{"role":"assistant","content":"REST"}]}',
          200,
        ),
      ),
    );
    addTearDown(chat.dispose);

    await chat.loadMessages();

    expect(chat.assistantContent, 'REST');
    expect(gateway.resumeExistingCalls, 1);
    expect(gateway.resumeLegacyCalls, 0);
    expect(gateway.createCalls, 0);
  });

  test(
    'fallback REST deja solo el texto renderizable de un mensaje estructurado',
    () async {
      final gateway = _SnapshotGateway()
        ..resumeExistingError = const TuiGatewayRpcError(
          'session.resume',
          'not found',
          code: 4007,
        );
      final chat = _chat(
        'resume-rest-artifact',
        gateway,
        logicalSessionId: 'lineage-rest',
        client: MockClient(
          (_) async => http.Response(
            '''{"data":[{"role":"assistant","message_id":"message-rest","content":[{"type":"text","text":"resultado"},{"type":"file","artifact_id":"artifact-rest","name":"resultado.pdf"}]}]}''',
            200,
          ),
        ),
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();

      expect(chat.messages.single['content'], 'resultado');
      expect(
        chat.messages.every((message) => message['content'] is String),
        isTrue,
      );
      expect(ChatRenderProjection.build(chat.messages).units, hasLength(1));
      expect(gateway.createCalls, 0);
    },
  );

  test(
    'REST asocia image_generate por tool_call_id con el asistente final',
    () async {
      final gateway = _SnapshotGateway()
        ..resumeExistingError = const TuiGatewayRpcError(
          'session.resume',
          'not found',
          code: 4007,
        );
      final chat = _chat(
        'resume-generated-image-rest',
        gateway,
        client: MockClient(
          (_) async => http.Response(
            '''{"data":[{"id":1,"role":"user","content":"genera un pavo real"},{"id":2,"role":"assistant","content":"","tool_calls":[{"id":"call-image-1","type":"function","function":{"name":"image_generate","arguments":"{\\"prompt\\":\\"peacock\\"}"}}]},{"id":3,"role":"tool","tool_call_id":"call-image-1","tool_name":"image_generate","content":"{\\"success\\":true,\\"host_image\\":\\"/home/hermes/.hermes/cache/images/peacock.png\\",\\"image\\":\\"/home/hermes/.hermes/cache/images/peacock.png\\",\\"agent_visible_image\\":\\"/sandbox/cache/peacock.png\\"}"},{"id":4,"role":"assistant","content":"Aquí tienes la imagen."}]}''',
            200,
          ),
        ),
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();

      final finalAssistant = chat.messages.singleWhere(
        (message) => message['id'] == 4,
      );
      final refs = _generatedImageRefs(finalAssistant);
      expect(refs, hasLength(1));
      // The producer's exact host path is the reference's identity: the
      // authenticated read checks it against the profile root. The basename
      // is presentation only.
      expect(refs.single['kind'], 'serverCache');
      expect(
        refs.single['source'],
        '/home/hermes/.hermes/cache/images/peacock.png',
      );
      expect(refs.single['basename'], 'peacock.png');
      expect(refs.single['tool_call_id'], 'call-image-1');
      // That structured reference is the only place the host path lives; the
      // sandbox-only path is kept nowhere.
      final outsideReferences = [
        for (final message in chat.messages)
          Map<String, dynamic>.of(message)..remove('_generatedImages'),
      ];
      expect(outsideReferences.toString(), isNot(contains('/home/hermes')));
      expect(outsideReferences.toString(), isNot(contains('peacock.png')));
      expect(chat.messages.toString(), isNot(contains('/sandbox/cache')));
      expect(finalAssistant['content'], 'Aquí tienes la imagen.');
      expect(
        chat.messages
            .where((message) => message['id'] != 4)
            .expand(_generatedImageRefs),
        isEmpty,
      );
    },
  );

  test(
    'REST lleva MEDIA de un tool result de texto al asistente final',
    () async {
      final gateway = _SnapshotGateway()
        ..resumeExistingError = const TuiGatewayRpcError(
          'session.resume',
          'not found',
          code: 4007,
        );
      final chat = _chat(
        'resume-tool-media-rest',
        gateway,
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'data': [
                {'id': 1, 'role': 'user', 'content': 'haz el informe'},
                {
                  'id': 2,
                  'role': 'assistant',
                  'content': '',
                  'tool_calls': [
                    {
                      'id': 'call-report-1',
                      'type': 'function',
                      'function': {
                        'name': 'mcp_docs_render',
                        'arguments': '{}',
                      },
                    },
                  ],
                },
                {
                  'id': 3,
                  'role': 'tool',
                  'tool_call_id': 'call-report-1',
                  'tool_name': 'mcp_docs_render',
                  'content':
                      'Informe generado.\nMEDIA:/home/hermes/work/informe.pdf',
                },
                {'id': 4, 'role': 'assistant', 'content': 'Ya está listo.'},
              ],
            }),
            200,
          ),
        ),
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();

      final finalAssistant = chat.messages.singleWhere(
        (message) => message['id'] == 4,
      );
      final refs = _generatedImageRefs(finalAssistant);
      expect(refs, hasLength(1));
      expect(refs.single['source'], '/home/hermes/work/informe.pdf');
      expect(refs.single['kind'], 'serverPath');
      expect(refs.single['tool_call_id'], 'call-report-1');
      expect(finalAssistant['content'], 'Ya está listo.');
      expect(
        chat.messages
            .where((message) => message['id'] != 4)
            .expand(_generatedImageRefs),
        isEmpty,
      );
    },
  );

  test(
    'REST asocia video_generate por tool_call_id con el asistente final',
    () async {
      final gateway = _SnapshotGateway()
        ..resumeExistingError = const TuiGatewayRpcError(
          'session.resume',
          'not found',
          code: 4007,
        );
      final chat = _chat(
        'resume-generated-video-rest',
        gateway,
        client: MockClient(
          (_) async => http.Response(
            '''{"data":[{"id":1,"role":"user","content":"genera un vídeo"},{"id":2,"role":"assistant","content":"","tool_calls":[{"id":"call-video-1","type":"function","function":{"name":"video_generate","arguments":"{}"}}]},{"id":3,"role":"tool","tool_call_id":"call-video-1","tool_name":"video_generate","content":"{\\"success\\":true,\\"video\\":\\"/home/hermes/.hermes/cache/videos/generated.mp4\\"}"},{"id":4,"role":"assistant","content":"Aquí está el vídeo."}]}''',
            200,
          ),
        ),
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();

      final finalAssistant = chat.messages.singleWhere(
        (message) => message['id'] == 4,
      );
      final refs = _generatedImageRefs(finalAssistant);
      expect(refs, hasLength(1));
      expect(refs.single['media_kind'], 'video');
      expect(refs.single['kind'], 'serverPath');
      expect(refs.single['source'], endsWith('/cache/videos/generated.mp4'));
      expect(refs.single['tool_call_id'], 'call-video-1');
      expect(finalAssistant['content'], 'Aquí está el vídeo.');
      expect(
        chat.messages
            .where((message) => message['id'] != 4)
            .expand(_generatedImageRefs),
        isEmpty,
      );
    },
  );

  test('REST rehidrata image_generate con fuente HTTPS', () async {
    final gateway = _SnapshotGateway()
      ..resumeExistingError = const TuiGatewayRpcError(
        'session.resume',
        'not found',
        code: 4007,
      );
    final chat = _chat(
      'resume-generated-image-https',
      gateway,
      client: MockClient(
        (_) async => http.Response(
          '''{"data":[{"id":1,"role":"user","content":"genera una imagen"},{"id":2,"role":"assistant","content":"","tool_calls":[{"id":"call-image-https","type":"function","function":{"name":"image_generate","arguments":"{}"}}]},{"id":3,"role":"tool","tool_call_id":"call-image-https","tool_name":"image_generate","content":"{\\"success\\":true,\\"image\\":\\"https://cdn.example/generated.png?sig=private#preview\\"}"},{"id":4,"role":"assistant","content":"Aquí está."}]}''',
          200,
        ),
      ),
    );
    addTearDown(chat.dispose);

    await chat.loadMessages();

    final refs = _generatedImageRefs(
      chat.messages.singleWhere((message) => message['id'] == 4),
    );
    expect(refs, hasLength(1));
    expect(refs.single['kind'], 'https');
    expect(
      refs.single['source'],
      'https://cdn.example/generated.png?sig=private',
    );
    expect(refs.single['tool_call_id'], 'call-image-https');
  });

  test(
    'REST no hereda un resultado image_generate huerfano al turno siguiente',
    () async {
      final gateway = _SnapshotGateway()
        ..resumeExistingError = const TuiGatewayRpcError(
          'session.resume',
          'not found',
          code: 4007,
        );
      final chat = _chat(
        'resume-generated-image-orphan',
        gateway,
        client: MockClient(
          (_) async => http.Response(
            '''{"data":[{"id":1,"role":"user","content":"genera una imagen"},{"id":2,"role":"assistant","content":"","tool_calls":[{"id":"call-image-orphan","type":"function","function":{"name":"image_generate","arguments":"{\\"prompt\\":\\"orphan\\"}"}}]},{"id":3,"role":"tool","tool_call_id":"call-image-orphan","tool_name":"image_generate","content":"{\\"success\\":true,\\"host_image\\":\\"/home/hermes/.hermes/cache/images/orphan.png\\"}"},{"id":4,"role":"user","content":"explica el estado"},{"id":5,"role":"assistant","content":"No hay una imagen final para el turno anterior."}]}''',
            200,
          ),
        ),
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();

      final nextAssistant = chat.messages.singleWhere(
        (message) => message['id'] == 5,
      );
      expect(
        nextAssistant['content'],
        'No hay una imagen final para el turno anterior.',
      );
      expect(_generatedImageRefs(nextAssistant), isEmpty);
      expect(chat.messages.expand(_generatedImageRefs), isEmpty);
    },
  );

  test('snapshot con image_generate pendiente no inventa una imagen', () async {
    final gateway = _SnapshotGateway()
      ..snapshot = _snapshot({
        'session_id': 'runtime-image-pending',
        'session_key': 'stored-chat',
        'messages': [
          {'role': 'user', 'content': 'genera una imagen'},
          {
            'role': 'assistant',
            'content': '',
            'tool_calls': [
              {
                'id': 'call-image-pending',
                'type': 'function',
                'function': {
                  'name': 'image_generate',
                  'arguments': '{"prompt":"pending"}',
                },
              },
            ],
          },
        ],
      });
    final chat = _chat('resume-generated-image-pending', gateway);
    addTearDown(chat.dispose);

    await chat.loadMessages();

    expect(chat.messages.expand(_generatedImageRefs), isEmpty);
    expect(
      chat.messages.any((message) => message['tool_calls'] is List),
      isFalse,
    );
  });

  test('snapshot tardío tras dispose no muta mensajes', () async {
    final gate = Completer<DesktopSessionSnapshot>();
    final gateway = _SnapshotGateway()..resumeGate = gate;
    final chat = _chat('resume-dispose', gateway);
    chat.internalMessagesForTesting = [
      {'role': 'assistant', 'content': 'conservar'},
    ];

    final loading = chat.loadMessages();
    await Future<void>.delayed(Duration.zero);
    chat.dispose();
    gate.complete(
      _snapshot({
        'session_id': 'runtime-late',
        'session_key': 'stored-chat',
        'messages': [
          {'role': 'assistant', 'text': 'tardío'},
        ],
      }),
    );
    await loading;

    expect(chat.assistantContent, 'conservar');
    expect(chat.messagesLoaded, isFalse);
  });

  test('resume restores pending batch clarify from snapshot', () async {
    final gateway = _SnapshotGateway()
      ..snapshot = _snapshot({
        'session_id': 'runtime-clarify',
        'session_key': 'stored-chat',
        'messages': [
          {'role': 'user', 'content': 'hola'},
        ],
        'pending_clarify': {
          'request_id': 'batch-resume',
          'questions': [
            {
              'qid': 'q0',
              'question': '¿Bebida?',
              'choices': ['Coffee', 'Tea'],
            },
          ],
        },
      });
    final chat = _chat('resume-clarify', gateway);
    addTearDown(chat.dispose);

    await chat.loadMessages();

    expect(chat.pendingInteractivePrompt, isNotNull);
    final request =
        chat.pendingInteractivePrompt!.request! as ClarifyPromptRequest;
    expect(request.isBatch, isTrue);
    expect(request.questions.single.qid, 'q0');
    expect(request.questions.single.question, '¿Bebida?');
  });

  test('resume restores locked answers inside pending clarify', () async {
    final gateway = _SnapshotGateway()
      ..snapshot = _snapshot({
        'session_id': 'runtime-locked',
        'session_key': 'stored-chat',
        'messages': [
          {'role': 'user', 'content': 'hola'},
        ],
        'pending_clarify': {
          'request_id': 'batch-locked',
          'questions': [
            {
              'qid': 'q0',
              'question': '¿Bebida?',
              'choices': ['Coffee', 'Tea'],
            },
          ],
          'answers': {'q0': 'Coffee'},
        },
      });
    final chat = _chat('resume-locked', gateway);
    addTearDown(chat.dispose);

    await chat.loadMessages();

    final request =
        chat.pendingInteractivePrompt!.request! as ClarifyPromptRequest;
    expect(request.lockedAnswers, {'q0': 'Coffee'});
  });

  test(
    'authoritative snapshot replaces a different pending request in its runtime',
    () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-authoritative',
          'session_key': 'stored-chat',
          'messages': const <Object>[],
          'pending_clarify': {
            'request_id': 'old-request',
            'questions': [
              {
                'qid': 'old-q',
                'question': 'Old?',
                'choices': ['A', 'B'],
              },
            ],
          },
        });
      final chat = _chat('resume-authoritative', gateway);
      addTearDown(chat.dispose);

      await chat.loadMessages();
      expect(chat.pendingInteractivePrompt?.key.requestId, 'old-request');

      gateway.snapshot = _snapshot({
        'session_id': 'runtime-authoritative',
        'session_key': 'stored-chat',
        'messages': const <Object>[],
        'pending_clarify': {
          'request_id': 'new-request',
          'questions': [
            {
              'qid': 'new-q',
              'question': 'New?',
              'choices': ['C', 'D'],
            },
          ],
        },
      });
      await chat.loadMessages();

      expect(chat.pendingInteractivePrompt?.key.requestId, 'new-request');
      expect(
        chat.interactivePrompts.entries.entries
            .where(
              (entry) =>
                  entry.key.runtimeSessionId == 'runtime-authoritative' &&
                  entry.value.status == InteractivePromptStatus.pending,
            )
            .map((entry) => entry.key.requestId),
        ['new-request'],
      );
    },
  );

  test('authoritative conflicting definition fails closed', () async {
    final gateway = _SnapshotGateway()
      ..snapshot = _snapshot({
        'session_id': 'runtime-conflict',
        'session_key': 'stored-chat',
        'messages': const <Object>[],
        'pending_clarify': {
          'request_id': 'same-request',
          'questions': [
            {
              'qid': 'q0',
              'question': 'Original?',
              'choices': ['A', 'B'],
            },
          ],
        },
      });
    final chat = _chat('resume-conflict', gateway);
    addTearDown(chat.dispose);

    await chat.loadMessages();
    expect(chat.pendingInteractivePrompt, isNotNull);

    gateway.snapshot = _snapshot({
      'session_id': 'runtime-conflict',
      'session_key': 'stored-chat',
      'messages': const <Object>[],
      'pending_clarify': {
        'request_id': 'same-request',
        'questions': [
          {
            'qid': 'q0',
            'question': 'Changed?',
            'choices': ['A', 'B'],
          },
        ],
      },
    });
    await chat.loadMessages();

    expect(chat.pendingInteractivePrompt, isNull);
  });

  test('explicit empty pending_clarify clears the local request', () async {
    final gateway = _SnapshotGateway()
      ..snapshot = _snapshot({
        'session_id': 'runtime-cleared',
        'session_key': 'stored-chat',
        'messages': const <Object>[],
        'pending_clarify': {
          'request_id': 'request-to-clear',
          'questions': [
            {
              'qid': 'q0',
              'question': 'Pending?',
              'choices': ['A', 'B'],
            },
          ],
        },
      });
    final chat = _chat('resume-cleared', gateway);
    addTearDown(chat.dispose);

    await chat.loadMessages();
    expect(chat.pendingInteractivePrompt, isNotNull);

    gateway.snapshot = _snapshot({
      'session_id': 'runtime-cleared',
      'session_key': 'stored-chat',
      'messages': const <Object>[],
      'pending_clarify': null,
    });
    await chat.loadMessages();

    expect(chat.pendingInteractivePrompt, isNull);
  });

  test(
    'malformed authoritative pending_clarify expires the local clarify',
    () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-malformed-authority',
          'stored_session_id': 'stored-malformed-authority',
          'created': false,
          'pending_clarify': {
            'request_id': 'clarify-old',
            'question': '¿Pregunta anterior?',
          },
        });
      final chat = _chat(
        'conn-malformed-authority',
        gateway,
        sessionId: 'stored-malformed-authority',
      );
      addTearDown(chat.dispose);
      await chat.loadMessages();
      final oldKey = chat.pendingInteractivePrompt!.key;

      gateway.snapshot = _snapshot({
        'session_id': 'runtime-malformed-authority',
        'stored_session_id': 'stored-malformed-authority',
        'created': false,
        'pending_clarify': {
          'request_id': 'clarify-old',
          'questions': 'not-a-list',
        },
      });
      await chat.loadMessages();

      expect(chat.pendingInteractivePrompt, isNull);
      expect(
        chat.interactivePrompts[oldKey]?.status,
        InteractivePromptStatus.expired,
      );
    },
  );

  test(
    'snapshot without pending_clarify does not erase a restored clarify',
    () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-no-clarify',
          'session_key': 'stored-chat',
          'messages': [
            {'role': 'user', 'content': 'hola'},
          ],
          'pending_clarify': {
            'request_id': 'restored-batch',
            'questions': [
              {
                'qid': 'q0',
                'question': '¿Bebida?',
                'choices': ['Coffee', 'Tea'],
              },
            ],
          },
        });
      final chat = _chat('resume-no-clarify', gateway);
      addTearDown(chat.dispose);

      await chat.loadMessages();
      expect(chat.pendingInteractivePrompt, isNotNull);

      gateway.snapshot = _snapshot({
        'session_id': 'runtime-no-clarify',
        'session_key': 'stored-chat',
        'messages': [
          {'role': 'user', 'content': 'hola'},
        ],
      });
      await chat.loadMessages();

      expect(chat.pendingInteractivePrompt, isNotNull);
      final request =
          chat.pendingInteractivePrompt!.request! as ClarifyPromptRequest;
      expect(request.questions.single.qid, 'q0');
    },
  );

  test(
    'un error RPC permanente de session.history no reintenta sin tope',
    () async {
      SharedPreferences.setMockInitialValues({});
      const marker =
          '[ASYNC DELEGATION BATCH COMPLETE — deleg_retry]\n'
          'A background fan-out unit you dispatched earlier has finished.';
      final store = <Map<String, dynamic>>[
        {'id': 10, 'role': 'user', 'content': 'hola', 'timestamp': 1.0},
        {'id': 11, 'role': 'assistant', 'content': 'ok', 'timestamp': 2.0},
        {
          'id': 12,
          'role': 'user',
          'content': marker,
          'display_kind': 'async_delegation_complete',
          'timestamp': 3.0,
        },
        {'id': 13, 'role': 'assistant', 'content': 'HECHO', 'timestamp': 4.0},
      ];
      List<Map<String, dynamic>> historyRows() => [
        for (final row in store)
          {
            'role': row['role'],
            'text': row['content'],
            'row_id': row['id'],
            if (row['display_kind'] != null)
              'display_kind': row['display_kind'],
          },
      ];
      final producer = Object();
      final gateway = _DurableHistorySnapshotGateway(historyRows)
        ..historyAlwaysUnsupported = true
        ..snapshot = _snapshot({
          'session_id': 'runtime-retry-editorial',
          'session_key': 'stored-chat',
          'messages': historyRows(),
          'inflight': {'assistant': '', 'streaming': true},
          'running': true,
          'status': 'working',
        });
      final chat = _chat(
        'resume-retry-editorial',
        gateway,
        storedMessageLoader: (_, _) async => [
          for (final row in store) Map<String, dynamic>.of(row),
        ],
      )..smoothStreaming = false;
      addTearDown(chat.dispose);
      await chat.loadMessages();
      var seq = 40;
      final callsAfterTurn = <int>[];
      for (var turn = 0; turn < 3; turn++) {
        final done = chat.changes.firstWhere(
          (event) => event == ActiveChatEvent.done,
        );
        if (turn > 0) {
          store.addAll([
            {
              'id': 20 + turn * 2,
              'role': 'user',
              'content': 'turno $turn',
              'timestamp': 10.0 + turn,
            },
            {
              'id': 21 + turn * 2,
              'role': 'assistant',
              'content': 'R$turn',
              'timestamp': 10.5 + turn,
            },
          ]);
          gateway.emit('message.start', const {}, seq++, 7, producer);
        }
        gateway.emit(
          'message.complete',
          {'text': turn == 0 ? 'HECHO' : 'R$turn'},
          seq++,
          7,
          producer,
        );
        await done.timeout(const Duration(seconds: 1));
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await chat.loadMessages(passiveOnly: true);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        callsAfterTurn.add(gateway.historyCalls);
      }
      for (var k = 0; k < 5; k++) {
        await chat.loadMessages(passiveOnly: true);
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      // Un error permanente (-32601) consume el intento: una sola lectura
      // para la fila editorial, por muchos turnos y refrescos que sigan.
      expect(gateway.historyCalls, 1, reason: 'afterTurns=$callsAfterTurn');
    },
  );
  testWidgets('connected state is visible before foreground keep-alive completes', (tester) async {
    final gateway = _SnapshotGateway()..snapshot = _snapshot({
      'session_id': 'runtime-foreground', 'session_key': 'stored-chat',
      'messages': <Object>[],
    });
    final gate = Completer<void>();
    final events = <ActiveChatEvent>[];
    final chat = _chat('foreground-status', gateway,
      onForegroundKeepAlive: () => gate.future, onEvent: events.add);
    addTearDown(chat.dispose);
    final sent = chat.send(fullText: 'synthetic prompt', model: 'hermes-agent', history: const []);
    await tester.pump();
    expect(chat.state, ChatPipelineState.waiting);
    expect(events, contains(ActiveChatEvent.connected));
    expect(gateway.submitPromptCalls, 0, reason: 'foreground protection still gates network');
    expect(chat.messages.where((m) => m['content'] == 'synthetic prompt'), hasLength(1));
    gate.complete();
    expect(await sent, isTrue);
    chat.dispose();
    await tester.pump();
  });

  for (final recovery in ['terminal', 'resume']) {
    test(
      'terminal authority ignores accepted queued user, recovery=$recovery',
      () async {
        const prompt = 'Finish the current request';
        const next = 'Accepted next request';
        const user = {'role': 'user', 'content': prompt, '_desktopRowId': 10};
        var durable = <Map<String, dynamic>>[];
        final gateway = _SnapshotGateway()
          ..snapshot = _snapshot({
            'session_id': 'runtime-terminal-queued',
            'session_key': 'stored-chat',
            'messages': [
              {'role': 'user', 'content': prompt, 'row_id': 10},
              {
                'role': 'tool',
                'name': 'terminal',
                'content': 'Current lookup',
                'row_id': 11,
              },
            ],
            'running': true,
            'inflight': {'user': prompt, 'assistant': '', 'streaming': true},
          })
          ..redirectDisposition = DesktopRedirectDisposition.queued;
        final chat = _chat(
          'terminal-accepted-$recovery',
          gateway,
          storedMessageLoader: (_, _) async => durable,
        );
        addTearDown(chat.dispose);
        await chat.loadMessages();
        expect(await chat.steer(next), DesktopRedirectDisposition.queued);
        expect(
          chat.internalMessagesForTesting.where(
            (m) => m['_desktopAcceptedQueued'] == true,
          ),
          hasLength(1),
        );
        expect(
          chat.internalMessagesForTesting.where(
            (m) =>
                m['role'] == 'user' &&
                m['_steer'] != true &&
                m['_desktopAcceptedQueued'] != true,
          ),
          hasLength(1),
        );
        durable = [
          user,
          {
            'role': 'assistant',
            'content': 'Authoritative current final',
            '_desktopRowId': 11,
          },
        ];
        gateway.snapshot = _snapshot({
          'session_id': 'runtime-terminal-queued',
          'session_key': 'stored-chat',
          'messages': durable,
          'running': false,
        });
        if (recovery == 'terminal') {
          final done = chat.changes.firstWhere(
            (e) => e == ActiveChatEvent.done,
          );
          gateway.emit('message.complete', {'text': ''});
          await done.timeout(const Duration(seconds: 2));
        } else {
          chat.state = ChatPipelineState.completed;
          final changed = await chat.reconcileAfterResume();
          expect(changed, isTrue);
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final finalRow = chat.messages.singleWhere(
          (m) => m['content'] == 'Authoritative current final',
        );
        expect(finalRow['role'], 'assistant');
        expect(
          chat.messages.where((m) => m['content'] == prompt),
          hasLength(1),
        );
        expect(chat.messages.where((m) => m['content'] == next), hasLength(1));
        expect(gateway.submitPromptCalls, 0);
      },
    );
  }

  test(
    'separate queued intents with identical text both survive Stop',
    () async {
      const next = 'Same text, independent intent';
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-distinct-queued',
          'session_key': 'stored-chat',
          'messages': [
            {'role': 'user', 'content': 'Current request', 'row_id': 10},
          ],
          'running': true,
          'inflight': {
            'user': 'Current request',
            'assistant': 'working',
            'streaming': true,
          },
        })
        ..redirectDisposition = DesktopRedirectDisposition.queued;
      final chat = _chat('distinct-queued', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();
      for (final id in ['queued-one', 'queued-two']) {
        expect(
          await chat.steer(next, clientTurnId: id),
          DesktopRedirectDisposition.queued,
        );
      }
      expect(
        chat.messages.where((row) => row['content'] == next),
        hasLength(2),
      );
      expect(
        chat.internalMessagesForTesting
            .where((row) => row['content'] == next)
            .map((row) => row['_clientTurnId']),
        containsAll(['queued-one', 'queued-two']),
      );
      await chat.cancel();
      expect(chat.queuedEntries.single.text, '$next\n\n$next');
    },
  );

  for (final prepared in [false, true]) {
    test(
      'queued snapshot during pending redirect stays one bubble and one parked input, prepared=$prepared',
      () async {
        const prompt = 'Current request';
        const next = 'Como va?';
        DesktopSessionSnapshot snapshot({bool queued = false}) => _snapshot({
          'session_id': 'runtime-pending-queued',
          'session_key': 'stored-chat',
          'messages': [
            {'role': 'user', 'content': prompt, 'row_id': 10},
            {
              'role': 'tool',
              'name': 'terminal',
              'content': 'Current lookup',
              'row_id': 11,
            },
          ],
          'running': true,
          'inflight': {
            'user': prompt,
            'assistant': 'working',
            'streaming': true,
          },
          if (queued) 'queued': {'user': next},
        });
        final gateway = _SnapshotGateway()
          ..snapshot = snapshot()
          ..redirectDisposition = DesktopRedirectDisposition.queued;
        final chat = _chat('pending-queued-$prepared', gateway);
        addTearDown(chat.dispose);
        await chat.loadMessages();
        ActiveTurnDelivery? delivery;
        if (prepared) {
          final now = DateTime.now().millisecondsSinceEpoch;
          delivery = ActiveTurnDelivery(
            prepared: PreparedTurn(
              connectionId: chat.connection.id,
              sessionId: chat.sessionId,
              clientTurnId: 'pending-queued-intent',
              createdAtMs: now,
              updatedAtMs: now,
              text: next,
              fullText: next,
              desktopText: next,
              attachments: const [],
              model: 'hermes-agent',
              profile: chat.sessionProfile,
              queued: true,
            ),
            store: _MergeOutbox(),
          );
          expect(await chat.enqueuePreparedTurn(delivery), isTrue);
        } else {
          expect(chat.enqueue(next), isTrue);
        }
        expect(chat.enqueue('Local tail'), isTrue);
        final ids = chat.queuedEntries.map((row) => row.id).toList();
        Object? callbackError;
        StackTrace? callbackStack;
        String? clientId;
        gateway.onRedirect = () async {
          try {
            final before = chat.internalMessagesForTesting.singleWhere(
              (m) => m['content'] == next,
            );
            clientId = before['_clientTurnId'] as String;
            expect(before['_steer'], isTrue);
            expect(before['_optimistic'], isTrue);
            gateway.snapshot = snapshot(queued: true);
            await chat.loadMessages();
            expect(
              chat.messages.where((m) => m['content'] == next),
              hasLength(1),
            );
            expect(chat.queuedEntries.map((row) => row.id), ids);
          } catch (error, stack) {
            callbackError = error;
            callbackStack = stack;
            rethrow;
          }
        };
        final outcome = await chat.steerQueuedTurnWithOutcome(ids.first);
        if (callbackError != null) {
          Error.throwWithStackTrace(callbackError!, callbackStack!);
        }
        expect(outcome, QueuedSteerOutcome.accepted);
        final accepted = chat.internalMessagesForTesting.singleWhere(
          (m) => m['content'] == next,
        );
        expect(accepted['_clientTurnId'], clientId);
        expect(accepted['_desktopAcceptedQueued'], isTrue);
        expect(chat.steerProjections, isEmpty);
        expect(chat.queuedEntries.map((row) => row.id), [ids.last]);
        // The snapshot and ACK describe the same input. Stop must park T,
        // never concatenate it to T\n\nT or displace the unsent local tail.
        await chat.cancel();
        expect(chat.queueParked, isTrue);
        expect(chat.queuedEntries.map((row) => row.text), [next, 'Local tail']);
        expect(chat.queuedEntries.last.id, ids.last);
        expect(gateway.steerCalls, 1);
        expect(gateway.submitPromptCalls, 0);
      },
    );
  }

  group('queue and chat-sync integration', () {
    const prompt = 'Dame la lista exacta de reglas WAF';
    const correction = 'Como va?';
    const next = 'Server accepted follow up';
    for (final prepared in [false, true]) {
      for (final identified in [false, true]) {
        for (final disposition in [
          DesktopRedirectDisposition.redirected,
          DesktopRedirectDisposition.queued,
        ]) {
          test(
            'queued row echo before ACK and two snapshots: prepared=$prepared identified=$identified disposition=${disposition.name}',
            () async {
              DesktopSessionSnapshot snapshot({
                bool echo = false,
                String? queued,
              }) => _snapshot({
                'session_id': 'runtime-queue-sync',
                'session_key': 'stored-chat',
                'messages': [
                  {'role': 'user', 'content': prompt, 'row_id': 10},
                  {
                    'role': 'tool',
                    'content': 'Synthetic lookup',
                    'name': 'terminal',
                    'row_id': 11,
                  },
                  if (echo && identified)
                    {
                      'role': 'user',
                      'content': correction,
                      'display_kind': 'steer',
                      'row_id': 20,
                    },
                ],
                'messages_omitted': echo && !identified,
                'running': true,
                'inflight': {
                  'user': prompt,
                  'assistant': 'working',
                  'streaming': true,
                  if (echo) 'corrections': [correction],
                },
                if (queued != null) 'queued': {'user': queued},
              });
              final gateway = _SnapshotGateway()
                ..snapshot = snapshot()
                ..redirectDisposition = disposition;
              final chat = _chat(
                'queue-sync-$prepared-$identified-${disposition.name}',
                gateway,
              );
              addTearDown(chat.dispose);
              await chat.loadMessages();
              final outbox = _MergeOutbox();
              ActiveTurnDelivery? delivery;
              if (prepared) {
                final now = DateTime.now().millisecondsSinceEpoch;
                delivery = ActiveTurnDelivery(
                  prepared: PreparedTurn(
                    connectionId: chat.connection.id,
                    sessionId: chat.sessionId,
                    clientTurnId: 'queue-sync-intent',
                    createdAtMs: now,
                    updatedAtMs: now,
                    text: correction,
                    fullText: correction,
                    desktopText: correction,
                    attachments: const [],
                    model: 'hermes-agent',
                    profile: chat.sessionProfile,
                    queued: true,
                  ),
                  store: outbox,
                );
                expect(await chat.enqueuePreparedTurn(delivery), isTrue);
              } else {
                expect(chat.enqueue(correction), isTrue);
              }
              expect(chat.enqueue('Unsent local tail'), isTrue);
              final ids = chat.queuedEntries.map((row) => row.id).toList();
              String? clientId;
              Object? callbackError;
              StackTrace? callbackStack;
              gateway.onRedirect = () async {
                try {
                  final row = chat.internalMessagesForTesting.singleWhere(
                    (row) => row['content'] == correction,
                  );
                  clientId = row['_clientTurnId'] as String;
                  if (prepared) {
                    expect(clientId, delivery!.current.clientTurnId);
                  }
                  expect(row['_steer'], isTrue);
                  expect(row['_optimistic'], isTrue);
                  expect(chat.queuedEntries.first.sending, isTrue);
                  gateway.snapshot = snapshot(echo: true);
                  await chat.loadMessages();
                  expect(
                    chat.messages.where((row) => row['content'] == correction),
                    hasLength(1),
                  );
                  expect(
                    chat.internalMessagesForTesting.singleWhere(
                      (row) => row['content'] == correction,
                    )['_clientTurnId'],
                    clientId,
                  );
                  expect(chat.queuedEntries.map((row) => row.id), ids);
                } catch (error, stack) {
                  callbackError = error;
                  callbackStack = stack;
                  rethrow;
                }
              };
              final outcome = await chat.steerQueuedTurnWithOutcome(ids.first);
              if (callbackError != null) {
                Error.throwWithStackTrace(callbackError!, callbackStack!);
              }
              expect(outcome, QueuedSteerOutcome.accepted);
              final accepted = chat.internalMessagesForTesting.singleWhere(
                (row) => row['content'] == correction,
              );
              expect(accepted['_clientTurnId'], clientId);
              if (disposition == DesktopRedirectDisposition.queued) {
                expect(accepted['_desktopAcceptedQueued'], isTrue);
                expect(accepted['_steer'], isNot(true));
                expect(accepted['_optimistic'], isNot(true));
                expect(accepted['_desktopSnapshotKind'], isNot('inflight'));
                expect(chat.steerProjections, isEmpty);
              }
              if (delivery != null) {
                expect(delivery.acknowledged, isTrue);
                expect(delivery.current.state, PreparedTurnState.terminal);
                expect(outbox.pending, isEmpty);
              }
              gateway.snapshot = snapshot(
                echo: disposition == DesktopRedirectDisposition.redirected,
                queued: disposition == DesktopRedirectDisposition.queued
                    ? correction
                    : next,
              );
              await chat.loadMessages();
              final first = chat.messages
                  .map(Map<String, dynamic>.from)
                  .toList();
              await chat.loadMessages();
              expect(
                chat.messages,
                first,
                reason: 'the accepted next-turn row cannot shift correction anchors',
              );
              expect(
                chat.messages.where((row) => row['content'] == correction),
                hasLength(1),
              );
              expect(
                chat.messages.where((row) => row['content'] == prompt),
                hasLength(1),
              );
              expect(
                chat.internalMessagesForTesting.singleWhere(
                  (row) => row['content'] == correction,
                )['_clientTurnId'],
                clientId,
              );
              expect(chat.queuedEntries.map((row) => row.id), [ids.last]);
              expect(chat.queuedEntries.single.text, 'Unsent local tail');
              expect(chat.queuedEntries.single.deliveryUnknown, isFalse);
              expect(
                chat.queuedEntries.any((row) => row.id == 'desktop-accepted'),
                isFalse,
              );
              expect(gateway.steerCalls, 1);
              expect(gateway.submitPromptCalls, 0);
            },
          );
        }
      }
    }
  });

  group('chat sync review', () {
    const prompt = 'Review prompt';
    const correction = 'Review correction';
    const clientId = 'review-intent';
    DesktopSessionSnapshot snapshot({
      bool echo = false,
      bool durable = false,
    }) => _snapshot({
      'session_id': 'runtime-review',
      'session_key': 'stored-chat',
      'messages': [
        {'role': 'user', 'content': prompt, 'row_id': 10},
        {
          'role': 'tool',
          'content': 'Synthetic lookup',
          'name': 'terminal',
          'row_id': 11,
        },
        if (durable)
          {
            'role': 'user',
            'content': correction,
            'display_kind': 'steer',
            'row_id': 20,
          },
      ],
      'messages_omitted': echo && !durable,
      'running': true,
      'inflight': {
        'user': prompt,
        'assistant': '',
        'streaming': true,
        if (echo) 'corrections': [correction],
      },
    });

    for (final inflightEcho in [false, true]) {
      test(
        'queued ACK updates the current row after merge (echo: $inflightEcho)',
        () async {
          final gateway = _SnapshotGateway()
            ..snapshot = snapshot()
            ..redirectDisposition = DesktopRedirectDisposition.queued;
          final chat = _chat('review-queued-$inflightEcho', gateway);
          addTearDown(chat.dispose);
          await chat.loadMessages();
          Map<String, dynamic>? replacement;
          gateway.onRedirect = () async {
            final original = chat.internalMessagesForTesting.singleWhere(
              (m) => m['_clientTurnId'] == clientId,
            );
            gateway.snapshot = snapshot(echo: inflightEcho)
                .withoutPersistedMessages();
            await chat.loadMessages();
            replacement = chat.internalMessagesForTesting.singleWhere(
              (m) => m['_clientTurnId'] == clientId,
            );
            expect(replacement, isNot(same(original)));
          };
          expect(
            await chat.steer(correction, clientTurnId: clientId),
            DesktopRedirectDisposition.queued,
          );
          final row = chat.internalMessagesForTesting.singleWhere(
            (m) => m['_clientTurnId'] == clientId,
          );
          expect(row, same(replacement));
          expect(row['_steer'], isNot(true));
          expect(row['_desktopAcceptedQueued'], isTrue);
          expect(row['_optimistic'], isNot(true));
          expect(row['_desktopSnapshotKind'], isNot('inflight'));
          expect(chat.steerProjections, isEmpty);
          expect(chat.queuedMessages, isEmpty);
          expect(chat.messages.where((m) => m['content'] == correction), hasLength(1));
        },
      );
    }

    for (final path in ['rollback', 'inflight echo', 'durable echo']) {
      test('$path preserves assistant_error with the same client ID', () async {
        final gateway = _SnapshotGateway()..snapshot = snapshot();
        final chat = _chat('review-error-$path', gateway);
        addTearDown(chat.dispose);
        await chat.loadMessages();
        gateway.onRedirect = () async {
          chat.internalMessagesForTesting.insert(0, {
            'role': 'assistant_error',
            'content': 'Synthetic failure',
            '_prompt': correction,
            '_clientTurnId': clientId,
          });
          if (path == 'rollback') {
            throw StateError('synthetic redirect failure');
          }
          gateway.snapshot = snapshot(
            echo: true,
            durable: path == 'durable echo',
          );
          await chat.loadMessages();
        };
        final redirected = chat.steer(correction, clientTurnId: clientId);
        if (path == 'rollback') {
          await expectLater(redirected, throwsStateError);
          expect(
            chat.messages.where(
              (m) => m['role'] == 'user' && m['content'] == correction,
            ),
            isEmpty,
          );
        } else {
          await redirected;
          expect(
            chat.messages.where(
              (m) => m['role'] == 'user' && m['content'] == correction,
            ),
            hasLength(1),
          );
        }
        expect(
          chat.internalMessagesForTesting.where(
            (m) =>
                m['role'] == 'assistant_error' &&
                m['_clientTurnId'] == clientId,
          ),
          hasLength(1),
        );
      });
    }

    test(
      'later merges preserve the Map of an already identified durable echo',
      () async {
        final gateway = _SnapshotGateway()..snapshot = snapshot();
        final chat = _chat('review-map-identity', gateway);
        addTearDown(chat.dispose);
        await chat.loadMessages();
        gateway.onRedirect = () async {
          gateway.snapshot = snapshot(echo: true, durable: true);
          await chat.loadMessages();
        };
        await chat.steer(correction, clientTurnId: clientId);
        final durable = chat.internalMessagesForTesting.singleWhere(
          (m) => m['_desktopRowId'] == 20,
        );
        expect(durable['_clientTurnId'], clientId);
        gateway.onRedirect = null;
        for (final text in ['Another correction', 'Third correction']) {
          await chat.steer(text);
          expect(
            chat.internalMessagesForTesting.singleWhere(
              (m) => m['_desktopRowId'] == 20,
            ),
            same(durable),
          );
        }
      },
    );
  });

  for (final identified in [false, true]) {
    test('live redirect echo before ACK stays single (row ID: $identified)', () async {
      const prompt = 'Dame la lista exacta de reglas WAF';
      const correction = 'Como va?';
      final rows = <Map<String, dynamic>>[
        {'role': 'user', 'content': prompt, 'row_id': 10},
        {
          'role': 'tool',
          'content': 'Synthetic lookup',
          'name': 'terminal',
          'row_id': 11,
        },
      ];
      DesktopSessionSnapshot snapshot({bool echo = false}) => _snapshot({
        'session_id': 'runtime-live-echo',
        'session_key': 'stored-chat',
        'messages': [
          ...rows,
          if (echo)
            {
              'role': 'user',
              'content': correction,
              'display_kind': 'steer',
              if (identified) 'row_id': 20,
            },
        ],
        'running': true,
        'messages_omitted': echo && !identified,
        'inflight': {
          'user': prompt,
          'assistant': '',
          'streaming': true,
          if (echo) 'corrections': [correction],
        },
      });
      final gateway = _SnapshotGateway()..snapshot = snapshot();
      final chat = _chat('live-echo-$identified', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();
      gateway.onRedirect = () async {
        expect(
          chat.messages.where((m) => m['content'] == correction),
          hasLength(1),
        );
        gateway.snapshot = snapshot(echo: true);
        await chat.loadMessages();
        expect(
          chat.messages.where((m) => m['content'] == correction),
          hasLength(1),
          reason:
              'server echo before redirect ACK: ${chat.internalMessagesForTesting}',
        );
      };
      await chat.steer(correction, interrupt: true);
      await chat.loadMessages();
      await chat.reconcileAfterResume();
      expect(gateway.steerCalls, 1);
      expect(
        chat.messages.where((m) => m['content'] == correction),
        hasLength(1),
      );
    });
  }

  // Seen on a foldable: one message sent while the agent
  // worked was shown as its own bubble and again, several times, under
  // «Añadido mientras … trabajaba» until the turn ended. Hermes keeps an
  // accepted correction in `inflight.corrections` for the rest of the turn
  // AND stores it as a row of the transcript as soon as it reaches the
  // model (a redirect: a plain user row). Each was painted.
  group('a correction Hermes already stored is painted once', () {
    const prompt = 'Dame la lista exacta de reglas WAF';
    const correction = 'ahora cuando puedas mira esto';

    DesktopSessionSnapshot snapshot({
      required int progress,
      int accepted = 1,
      int stored = 1,
      bool steerKind = false,
      bool offsets = false,
    }) => _snapshot({
      'session_id': 'runtime-stored-correction',
      'session_key': 'stored-chat',
      'messages': [
        {'role': 'user', 'content': prompt, 'row_id': 10},
        {'role': 'tool', 'content': 'lookup', 'name': 'terminal', 'row_id': 11},
        for (var i = 0; i < stored; i++)
          {
            'role': 'user',
            'content': correction,
            'row_id': 20 + i,
            if (steerKind) 'display_kind': 'steer',
          },
        for (var i = 0; i < progress; i++)
          {
            'role': 'tool',
            'content': 'step $i',
            'name': 'terminal',
            'row_id': 40 + i,
          },
      ],
      'running': true,
      'inflight': {
        'user': prompt,
        'assistant': offsets ? 'hola ' * (progress + 1) : '',
        'streaming': true,
        'corrections': [for (var i = 0; i < accepted; i++) correction],
        if (offsets) 'correction_offsets': [for (var i = 0; i < accepted; i++) 5],
      },
    });

    Iterable<Map<String, dynamic>> copies(ActiveChat chat) =>
        chat.internalMessagesForTesting.where(
          (m) => m['role'] == 'user' && m['content'] == correction,
        );

    /// What the transcript paints under «Añadido mientras…».
    Iterable<Map<String, dynamic>> supplements(ActiveChat chat) =>
        copies(chat).where((m) => m['_steer'] == true);

    for (final offsets in [false, true]) {
      test('a redirect from the queue: its stored row, nothing under it '
          '(stream offsets: $offsets)', () async {
        final gateway = _SnapshotGateway()
          ..snapshot = snapshot(progress: 0, accepted: 0, stored: 0);
        final chat = _chat('stored-correction-redirect-$offsets', gateway);
        addTearDown(chat.dispose);
        await chat.loadMessages();
        gateway.onRedirect = () async {
          gateway.snapshot = snapshot(progress: 0, offsets: offsets);
        };
        // The queued turn's own id, as the queue's «steer» sends it.
        await chat.steer(correction, interrupt: true, clientTurnId: 'q-1');
        expect(gateway.steerCalls, 1);
        // The turn goes on for a while: tools, refreshes, a resume.
        for (var round = 1; round <= 5; round++) {
          gateway.snapshot = snapshot(progress: round, offsets: offsets);
          await chat.loadMessages();
          expect(copies(chat), hasLength(1), reason: 'refresh $round');
          await chat.reconcileAfterResume();
          expect(copies(chat), hasLength(1), reason: 'resume $round');
          expect(supplements(chat), isEmpty, reason: 'round $round');
        }
      });
    }

    test('a normal message the Gateway redirected because the turn was '
        'busy: one row before it is stored and one after', () async {
      final gateway = _SnapshotGateway()
        ..snapshot = snapshot(progress: 0, accepted: 0, stored: 0);
      final chat = _chat('stored-correction-busy-submit', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();
      expect(
        await chat.send(
          fullText: correction,
          model: 'hermes-agent',
          history: const [],
        ),
        isTrue,
      );
      expect(copies(chat), hasLength(1));
      // Accepted into the live turn, not yet a row of the transcript.
      for (var round = 0; round < 3; round++) {
        gateway.snapshot = snapshot(progress: round, stored: 0);
        await chat.loadMessages();
        await chat.reconcileAfterResume();
        expect(copies(chat), hasLength(1), reason: 'live round $round');
      }
      // Stored: the live entry stays in the snapshot until the turn ends.
      for (var round = 3; round < 6; round++) {
        gateway.snapshot = snapshot(progress: round);
        await chat.loadMessages();
        await chat.reconcileAfterResume();
        expect(copies(chat), hasLength(1), reason: 'stored round $round');
        expect(supplements(chat), isEmpty);
      }
    });

    test('a steer stored as its own display_kind=steer row is that one '
        'row', () async {
      final gateway = _SnapshotGateway()
        ..snapshot = snapshot(progress: 2, steerKind: true);
      final chat = _chat('stored-correction-steer-kind', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();
      await chat.reconcileAfterResume();
      expect(copies(chat), hasLength(1));
      expect(supplements(chat), hasLength(1));
    });

    test('two real identical corrections stay two: one stored so far, the '
        'other still live', () async {
      final gateway = _SnapshotGateway()
        ..snapshot = snapshot(progress: 1, accepted: 2, stored: 1);
      final chat = _chat('stored-correction-two', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();
      await chat.reconcileAfterResume();
      expect(copies(chat), hasLength(2));
      expect(supplements(chat), hasLength(1));

      gateway.snapshot = snapshot(progress: 2, accepted: 2, stored: 2);
      await chat.loadMessages();
      expect(copies(chat), hasLength(2));
      expect(supplements(chat), isEmpty);
    });

    test('the same text as the prompt of an earlier, finished turn hides '
        'nothing', () async {
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-stored-correction',
          'session_key': 'stored-chat',
          'messages': [
            {'role': 'user', 'content': correction, 'row_id': 1},
            {'role': 'assistant', 'content': 'hecho', 'row_id': 2},
            {'role': 'user', 'content': prompt, 'row_id': 10},
            {'role': 'tool', 'content': 'lookup', 'name': 'terminal', 'row_id': 11},
          ],
          'running': true,
          'inflight': {
            'user': prompt,
            'assistant': '',
            'streaming': true,
            'corrections': [correction],
          },
        });
      final chat = _chat('stored-correction-old-turn', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();
      expect(copies(chat), hasLength(2));
      expect(supplements(chat), hasLength(1));
    });

    test('one send is one row while its correction is only live, across '
        'refreshes and resumes', () async {
      final gateway = _SnapshotGateway()
        ..snapshot = snapshot(progress: 0, accepted: 0, stored: 0);
      final chat = _chat('stored-correction-live-only', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();
      gateway.onRedirect = () async {
        gateway.snapshot = snapshot(progress: 0, stored: 0);
      };
      await chat.steer(correction, interrupt: true, clientTurnId: 'q-1');
      for (var round = 1; round <= 5; round++) {
        gateway.snapshot = snapshot(progress: round, stored: 0);
        await chat.loadMessages();
        await chat.reconcileAfterResume();
        expect(copies(chat), hasLength(1), reason: 'round $round');
        expect(copies(chat).single['_clientTurnId'], 'q-1');
      }
    });
  });

  test(
    'equal real steers keep distinct IDs across inflight and durable refresh',
    () async {
      const prompt = 'WAF rules';
      const correction = 'Como va?';
      DesktopSessionSnapshot snapshot(int count, {bool durable = false}) =>
          _snapshot({
            'session_id': 'runtime-equal-echo',
            'session_key': 'stored-chat',
            'messages': [
              {'role': 'user', 'content': prompt, 'row_id': 10},
              {
                'role': 'tool',
                'content': 'Synthetic lookup',
                'name': 'terminal',
                'row_id': 11,
              },
              if (durable)
                for (var i = 0; i < count; i++)
                  {
                    'role': 'user',
                    'content': correction,
                    'display_kind': 'steer',
                    'row_id': 20 + i,
                  },
            ],
            'messages_omitted': !durable && count > 0,
            'running': true,
            'inflight': {
              'user': prompt,
              'assistant': '',
              'streaming': true,
              'corrections': List.filled(count, correction),
            },
          });
      final gateway = _SnapshotGateway()..snapshot = snapshot(0);
      final chat = _chat('equal-live-echo', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();
      await chat.steer(correction);
      await chat.steer(correction);
      List<Map<String, dynamic>> steers() => chat
          .internalMessagesForTesting
          .reversed
          .where((m) => m['content'] == correction)
          .toList();
      final ids = steers().map((m) => m['_clientTurnId']).toList();
      expect(ids, everyElement(isA<String>()));
      expect(ids.toSet(), hasLength(2));
      gateway.snapshot = snapshot(2);
      await chat.loadMessages();
      await chat.loadMessages();
      expect(steers().map((m) => m['_clientTurnId']), ids);
      gateway.snapshot = snapshot(2, durable: true);
      await chat.loadMessages();
      await chat.loadMessages();
      expect(steers().map((m) => m['_clientTurnId']), ids);
      expect(steers().map((m) => m['_desktopRowId']), [20, 21]);
      expect(chat.steerProjections, isEmpty);
      expect(gateway.steerCalls, 2);

      // An already persisted identical steer cannot consume a new intent.
      await chat.steer(correction);
      final thirdId = steers().last['_clientTurnId'];
      expect(ids, isNot(contains(thirdId)));
      expect(steers(), hasLength(3));
      expect(chat.steerProjections, hasLength(1));
      gateway.snapshot = snapshot(3, durable: true);
      await chat.loadMessages();
      expect(steers().map((m) => m['_clientTurnId']), [...ids, thirdId]);
      expect(chat.steerProjections, isEmpty);
    },
  );

  group('tg1215 una corrección durable aparece una sola vez', () {
    const steer = 'Lo quité ese modelo, puse otro';
    const toolCall = {
      'id': 'call-tg1215',
      'type': 'function',
      'function': {'name': 'terminal', 'arguments': '{}'},
    };

    List<String> visibleSteers(ActiveChat chat) => [
      for (final message in chat.messages)
        if (message['content'] == steer) message['content'] as String,
    ];

    /// Texto del bubble de usuario al que cuelga cada aparición de [steer].
    List<String> steerOwners(ActiveChat chat) {
      final messages = chat.messages;
      final projection = ChatRenderProjection.build(messages);
      return [
        for (final unit in projection.units.reversed)
          if (unit is ChatUserTurnUnitPlan)
            for (final index in [
              unit.primaryMessageIndex,
              ...unit.supplementMessageIndexes,
            ])
              if (messages[index]['content'] == steer)
                messages[unit.primaryMessageIndex]['content'] as String,
      ];
    }

    for (final variant in const ['tras herramientas', 'ventana ampliada']) {
      test(
        'la proyección local no duplica la fila durable ($variant)',
        () async {
          final rows = <Map<String, dynamic>>[
            if (variant == 'ventana ampliada') ...[
              {'role': 'user', 'content': 'turno antiguo', 'row_id': 8},
              {'role': 'assistant', 'content': 'antiguo listo', 'row_id': 9},
            ],
            {'role': 'user', 'content': 'cambia el modelo', 'row_id': 10},
            {
              'role': 'assistant',
              'content': '',
              'row_id': 11,
              'tool_calls': [toolCall],
            },
            {
              'role': 'tool',
              'name': 'terminal',
              'context': 'ls',
              'tool_call_id': 'call-tg1215',
            },
            {
              'role': 'user',
              'content': steer,
              'display_kind': 'steer',
              'row_id': 12,
            },
            {'role': 'assistant', 'content': 'Hecho.', 'row_id': 13},
            {'role': 'user', 'content': 'siguiente turno', 'row_id': 14},
            {'role': 'assistant', 'content': 'ok', 'row_id': 15},
          ];
          final gateway = _SnapshotGateway()
            ..snapshot = _snapshot({
              'session_id': 'runtime-tg1215-steer',
              'session_key': 'stored-chat',
              'message_count': rows.length,
              'messages': rows,
            });
          final chat = _chat(
            'tg1215-steer-$variant',
            gateway,
            // Proyección local guardada al enviar la corrección: el ordinal 0
            // era «cambia el modelo» en la ventana de entonces.
            initialSteerProjections: const [
              (anchorUserOrdinal: 0, content: steer, anchorUserContent: null),
            ],
          );
          addTearDown(chat.dispose);

          await chat.loadMessages();
          await chat.loadMessages();

          expect(visibleSteers(chat), [steer]);
          expect(steerOwners(chat), isNot(contains('turno antiguo')));
          expect(steerOwners(chat), isNot(contains('siguiente turno')));
          // La fila durable ya es la autoridad: la proyección local se retira.
          expect(chat.steerProjections, isEmpty);
        },
      );
    }

    test('dos correcciones idénticas reales se conservan las dos', () async {
      final rows = <Map<String, dynamic>>[
        {'role': 'user', 'content': 'primero', 'row_id': 20},
        {
          'role': 'user',
          'content': steer,
          'display_kind': 'steer',
          'row_id': 21,
        },
        {'role': 'assistant', 'content': 'uno', 'row_id': 22},
        {'role': 'user', 'content': 'segundo', 'row_id': 23},
        {'role': 'assistant', 'content': 'dos', 'row_id': 24},
      ];
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-tg1215-twins',
          'session_key': 'stored-chat',
          'message_count': rows.length,
          'messages': rows,
        });
      final chat = _chat(
        'tg1215-steer-twins',
        gateway,
        // La segunda corrección, idéntica, aún no se ha persistido.
        initialSteerProjections: const [
          (anchorUserOrdinal: 0, content: steer, anchorUserContent: null),
          (anchorUserOrdinal: 1, content: steer, anchorUserContent: null),
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();

      expect(visibleSteers(chat), [steer, steer]);
      expect(steerOwners(chat), ['primero', 'segundo']);
      expect(chat.steerProjections, [
        (anchorUserOrdinal: 1, content: steer, anchorUserContent: null),
      ]);
    });

    test('la corrección en vuelo ya persistida no se repite', () async {
      final rows = <Map<String, dynamic>>[
        {'role': 'user', 'content': 'turno cerrado', 'row_id': 30},
        {'role': 'assistant', 'content': 'cerrado', 'row_id': 31},
        {'role': 'user', 'content': 'cambia el modelo', 'row_id': 32},
        {
          'role': 'assistant',
          'content': '',
          'row_id': 33,
          'tool_calls': [toolCall],
        },
        {
          'role': 'tool',
          'name': 'terminal',
          'context': 'ls',
          'tool_call_id': 'call-tg1215',
        },
        {
          'role': 'user',
          'content': steer,
          'display_kind': 'steer',
          'row_id': 34,
        },
      ];
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-tg1215-inflight',
          'session_key': 'stored-chat',
          'message_count': rows.length,
          'messages': rows,
          'inflight': {
            'user': 'cambia el modelo',
            'corrections': [steer],
            'assistant': 'Sigo con ello',
            'streaming': true,
          },
          'running': true,
        });
      final chat = _chat('tg1215-steer-inflight', gateway);
      addTearDown(chat.dispose);

      await chat.loadMessages();
      await chat.loadMessages();

      expect(visibleSteers(chat), [steer]);
      expect(
        chat.messages.where((m) => m['content'] == 'cambia el modelo'),
        hasLength(1),
      );
    });
    test(
      'una corrección en vuelo distinta de la durable sí se muestra',
      () async {
        final rows = <Map<String, dynamic>>[
          {'role': 'user', 'content': 'turno cerrado', 'row_id': 40},
          {'role': 'assistant', 'content': 'cerrado', 'row_id': 41},
          {'role': 'user', 'content': 'cambia el modelo', 'row_id': 42},
          {
            'role': 'assistant',
            'content': '',
            'row_id': 43,
            'tool_calls': [toolCall],
          },
          {
            'role': 'tool',
            'name': 'terminal',
            'context': 'ls',
            'tool_call_id': 'call-tg1215',
          },
          {
            'role': 'user',
            'content': steer,
            'display_kind': 'steer',
            'row_id': 44,
          },
        ];
        final gateway = _SnapshotGateway()
          ..snapshot = _snapshot({
            'session_id': 'runtime-tg1215-other',
            'session_key': 'stored-chat',
            'message_count': rows.length,
            'messages': rows,
            'inflight': {
              'user': 'cambia el modelo',
              'corrections': [steer, 'y otra cosa nueva'],
              'assistant': 'Sigo con ello',
              'streaming': true,
            },
            'running': true,
          });
        final chat = _chat('tg1215-steer-other', gateway);
        addTearDown(chat.dispose);

        await chat.loadMessages();
        await chat.loadMessages();

        expect(visibleSteers(chat), [steer]);
        expect(
          chat.messages.where((m) => m['content'] == 'y otra cosa nueva'),
          hasLength(1),
        );
        expect(
          chat.messages.where((m) => m['content'] == 'cambia el modelo'),
          hasLength(1),
        );
      },
    );
    Future<ActiveChat> openTurn(
      String id, {
      required List<String> corrections,
      String inflightUser = 'cambia el modelo',
      String? durableSteer = steer,
    }) async {
      final rows = <Map<String, dynamic>>[
        {'role': 'user', 'content': 'turno cerrado', 'row_id': 50},
        {'role': 'assistant', 'content': 'cerrado', 'row_id': 51},
        {'role': 'user', 'content': 'cambia el modelo', 'row_id': 52},
        {
          'role': 'assistant',
          'content': '',
          'row_id': 53,
          'tool_calls': [toolCall],
        },
        {
          'role': 'tool',
          'name': 'terminal',
          'context': 'ls',
          'tool_call_id': 'call-tg1215',
        },
        if (durableSteer != null)
          {
            'role': 'user',
            'content': durableSteer,
            'display_kind': 'steer',
            'row_id': 54,
          },
      ];
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-$id',
          'session_key': 'stored-chat',
          'message_count': rows.length,
          'messages': rows,
          'inflight': {
            'user': inflightUser,
            'corrections': corrections,
            'assistant': 'Sigo con ello',
            'streaming': true,
          },
          'running': true,
        });
      final chat = _chat(id, gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();
      await chat.loadMessages();
      return chat;
    }

    test('una corrección viva con otro texto nunca se oculta', () async {
      final chat = await openTurn(
        'tg1215-steer-mismatch',
        corrections: const ['otra corrección distinta'],
      );
      expect(visibleSteers(chat), [steer]);
      expect(
        chat.messages.where((m) => m['content'] == 'otra corrección distinta'),
        hasLength(1),
      );
    });

    test('un prompt vivo distinto del durable nunca se oculta', () async {
      final chat = await openTurn(
        'tg1215-prompt-mismatch',
        corrections: const [],
        inflightUser: 'otro prompt real',
        durableSteer: null,
      );
      expect(
        chat.messages.where((m) => m['content'] == 'otro prompt real'),
        hasLength(1),
      );
    });

    Future<ActiveChat> closedTurns(
      String id,
      List<SteerProjection> projections,
    ) async {
      final rows = <Map<String, dynamic>>[
        {'role': 'user', 'content': 'primero', 'row_id': 60},
        {
          'role': 'user',
          'content': steer,
          'display_kind': 'steer',
          'row_id': 61,
        },
        {'role': 'assistant', 'content': 'uno', 'row_id': 62},
        {'role': 'user', 'content': 'segundo', 'row_id': 63},
        {'role': 'assistant', 'content': 'dos', 'row_id': 64},
      ];
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-$id',
          'session_key': 'stored-chat',
          'message_count': rows.length,
          'messages': rows,
        });
      final chat = _chat(id, gateway, initialSteerProjections: projections);
      addTearDown(chat.dispose);
      await chat.loadMessages();
      return chat;
    }

    test(
      'una fila durable de un turno anterior no retira otra proyección',
      () async {
        final chat = await closedTurns('tg1215-steer-earlier', const [
          (anchorUserOrdinal: 1, content: steer, anchorUserContent: null),
        ]);
        expect(visibleSteers(chat), [steer, steer]);
        expect(steerOwners(chat), ['primero', 'segundo']);
        expect(chat.steerProjections, [
          (anchorUserOrdinal: 1, content: steer, anchorUserContent: null),
        ]);
      },
    );

    test('una fila durable solo retira una proyección idéntica', () async {
      final chat = await closedTurns('tg1215-steer-one-claim', const [
        (anchorUserOrdinal: 0, content: steer, anchorUserContent: null),
        (anchorUserOrdinal: 0, content: steer, anchorUserContent: null),
      ]);
      expect(visibleSteers(chat), [steer, steer]);
      expect(steerOwners(chat), ['primero', 'primero']);
      expect(chat.steerProjections, [
        (anchorUserOrdinal: 0, content: steer, anchorUserContent: null),
      ]);
    });

    // Eco de A ausente: la corrección A del turno «primero» nunca llegó al
    // transcript, y un turno posterior trae una corrección B real con el mismo
    // texto. B pertenece a su turno; no puede reclamar la proyección A.
    Future<ActiveChat> echoMissingThenLaterTwin(
      String id,
      List<SteerProjection> projections,
    ) async {
      final rows = <Map<String, dynamic>>[
        {'role': 'user', 'content': 'primero', 'row_id': 70},
        {'role': 'assistant', 'content': 'uno', 'row_id': 71},
        {'role': 'user', 'content': 'segundo', 'row_id': 72},
        {
          'role': 'user',
          'content': steer,
          'display_kind': 'steer',
          'row_id': 73,
        },
        {'role': 'assistant', 'content': 'dos', 'row_id': 74},
      ];
      final gateway = _SnapshotGateway()
        ..snapshot = _snapshot({
          'session_id': 'runtime-$id',
          'session_key': 'stored-chat',
          'message_count': rows.length,
          'messages': rows,
        });
      final chat = _chat(id, gateway, initialSteerProjections: projections);
      addTearDown(chat.dispose);
      await chat.loadMessages();
      await chat.loadMessages();
      return chat;
    }

    test(
      'xr2 sin eco de A, una corrección idéntica posterior no la retira',
      () async {
        const projectionA = (
          anchorUserOrdinal: 0,
          content: steer,
          anchorUserContent: 'primero',
        );
        final chat = await echoMissingThenLaterTwin('xr2-steer-a-only', const [
          projectionA,
        ]);
        expect(visibleSteers(chat), [steer, steer]);
        expect(steerOwners(chat), ['primero', 'segundo']);
        expect(chat.steerProjections, [projectionA]);
      },
    );

    test(
      'xr2 sin eco de A, la fila de B retira solo la proyección de B',
      () async {
        const projectionA = (
          anchorUserOrdinal: 0,
          content: steer,
          anchorUserContent: 'primero',
        );
        final chat = await echoMissingThenLaterTwin('xr2-steer-a-and-b', const [
          projectionA,
          (anchorUserOrdinal: 1, content: steer, anchorUserContent: 'segundo'),
        ]);
        expect(visibleSteers(chat), [steer, steer]);
        expect(steerOwners(chat), ['primero', 'segundo']);
        expect(chat.steerProjections, [projectionA]);
      },
    );

    test(
      'xr2 sin texto de ancla, la fila de B retira la proyección más cercana',
      () async {
        // Proyecciones anteriores a esta versión no recuerdan su turno: la
        // fila de «segundo» retira la anclada en «segundo», no la de A.
        final chat = await echoMissingThenLaterTwin('xr2-steer-legacy', const [
          (anchorUserOrdinal: 0, content: steer, anchorUserContent: null),
          (anchorUserOrdinal: 1, content: steer, anchorUserContent: null),
        ]);
        expect(visibleSteers(chat), [steer, steer]);
        expect(steerOwners(chat), ['primero', 'segundo']);
        expect(chat.steerProjections, const [
          (anchorUserOrdinal: 0, content: steer, anchorUserContent: null),
        ]);
      },
    );

    test(
      'xr2 un turno guardado con otro texto sigue retirando su eco',
      () async {
        // Si el prompt durable no coincide con el texto recordado, la
        // proyección no se ancla a ningún turno visible y se retira por
        // ordinal, como antes: nunca se pinta dos veces.
        final chat =
            await echoMissingThenLaterTwin('xr2-steer-rewritten', const [
              (
                anchorUserOrdinal: 1,
                content: steer,
                anchorUserContent: 'segundo con adjunto',
              ),
            ]);
        expect(visibleSteers(chat), [steer]);
        expect(steerOwners(chat), ['segundo']);
        expect(chat.steerProjections, isEmpty);
      },
    );

    test(
      'xr2 la ventana ampliada sigue retirando el eco del propio turno',
      () async {
        // Al enviar, «segundo» era el ordinal 0 de la ventana; tras ampliar
        // es el 1 y su eco durable sigue retirando la proyección.
        final chat = await echoMissingThenLaterTwin('xr2-steer-shifted', const [
          (anchorUserOrdinal: 0, content: steer, anchorUserContent: 'segundo'),
        ]);
        expect(visibleSteers(chat), [steer]);
        expect(steerOwners(chat), ['segundo']);
        expect(chat.steerProjections, isEmpty);
      },
    );
  });

  // scrub150 (APK 14053): two inputs sent while the agent worked showed up
  // repeated under «Añadido mientras … trabajaba». The live snapshot moved
  // `inflight.user` past the stored prompt the corrections were sent under;
  // each reload then painted them from the snapshot AND reinserted the local
  // projection under the stored prompt.
  group('scrub150 una corrección viva aparece una sola vez', () {
    const first = 'Como hace los steer y todo eso el.mismo funcionamiento';
    const second = 'Navegador y eso se quedaría como esta ya';
    const toolCall = {
      'id': 'call-scrub150',
      'type': 'function',
      'function': {'name': 'terminal', 'arguments': '{}'},
    };
    final stored = <Map<String, dynamic>>[
      {'role': 'user', 'content': 'turno cerrado', 'row_id': 1},
      {'role': 'assistant', 'content': 'cerrado', 'row_id': 2},
      {'role': 'user', 'content': 'prompt vivo', 'row_id': 3},
      {
        'role': 'assistant',
        'content': '',
        'row_id': 4,
        'tool_calls': [toolCall],
      },
      {'role': 'tool', 'name': 'terminal', 'tool_call_id': 'call-scrub150'},
    ];
    DesktopSessionSnapshot live(
      String id,
      int reload, {
      String inflightUser = 'prompt vivo',
      List<String> corrections = const [],
    }) => _snapshot({
      // A reconnection may land on another runtime id.
      'session_id': 'runtime-$id-$reload',
      'session_key': 'stored-chat',
      'message_count': stored.length,
      'messages': stored,
      'inflight': {
        'user': inflightUser,
        'corrections': corrections,
        'assistant': 'Sigo',
        'streaming': true,
      },
      'running': true,
    });

    int steers(ActiveChat chat, String text) => chat.messages
        .where((row) => row['_steer'] == true && row['content'] == text)
        .length;
    int rows(ActiveChat chat, String text) =>
        chat.messages.where((row) => row['content'] == text).length;

    for (final interrupt in [false, true]) {
      test('enviadas con ${interrupt ? 'redirect' : 'steer'} y recargadas '
          'tras mover inflight.user', () async {
        final id = 'scrub150-${interrupt ? 'redirect' : 'steer'}';
        final gateway = _SnapshotGateway()..snapshot = live(id, 0);
        final chat = _chat(id, gateway);
        addTearDown(chat.dispose);
        await chat.loadMessages();
        expect(chat.isStreaming, isTrue);
        await chat.steer(first, interrupt: interrupt, clientTurnId: 'c-1');
        await chat.steer(second, interrupt: interrupt, clientTurnId: 'c-2');
        expect(steers(chat, first), 1);
        expect(steers(chat, second), 1);

        for (var reload = 1; reload <= 4; reload++) {
          gateway.snapshot = live(
            id,
            reload,
            inflightUser: second,
            corrections: const [first, second],
          );
          await chat.loadMessages();
          expect(steers(chat, first), 1, reason: 'reload $reload');
          expect(steers(chat, second), 1, reason: 'reload $reload');
          expect(rows(chat, first), 1, reason: 'reload $reload');
          // Once as the live prompt the snapshot reports, once as its
          // correction: never a third copy under the stored prompt.
          expect(rows(chat, second), 2, reason: 'reload $reload');
          expect(
            chat.messages.where((row) => row['_optimistic'] == true),
            isEmpty,
            reason: 'reload $reload',
          );
        }
      });
    }

    test(
      'proyecciones restauradas de disco tras mover inflight.user',
      () async {
        const id = 'scrub150-restored';
        final gateway = _SnapshotGateway()
          ..snapshot = live(
            id,
            0,
            inflightUser: second,
            corrections: const [first, second],
          );
        final chat = _chat(
          id,
          gateway,
          initialSteerProjections: const [
            (
              anchorUserOrdinal: 1,
              content: first,
              anchorUserContent: 'prompt vivo',
            ),
            (
              anchorUserOrdinal: 1,
              content: second,
              anchorUserContent: 'prompt vivo',
            ),
          ],
        );
        addTearDown(chat.dispose);
        for (var reload = 0; reload <= 4; reload++) {
          gateway.snapshot = live(
            id,
            reload,
            inflightUser: second,
            corrections: const [first, second],
          );
          await chat.loadMessages();
          expect(steers(chat, first), 1, reason: 'reload $reload');
          expect(steers(chat, second), 1, reason: 'reload $reload');
          expect(rows(chat, first), 1, reason: 'reload $reload');
          expect(
            chat.messages.where((row) => row['_optimistic'] == true),
            isEmpty,
            reason: 'reload $reload',
          );
        }
      },
    );
  });

  // scrub150 (APK 14053), busy mode `queue`: the two inputs were queued,
  // not steered. Reconnections reload a live snapshot whose
  // `inflight.corrections` holds those texts; each must stay one row and
  // nothing may be sent again while the turn runs.
  group('scrub150 cola: recargas con correcciones vivas', () {
    const first = 'Como hace los steer y todo eso el.mismo funcionamiento';
    const second = 'Navegador y eso se quedaría como esta ya';
    final stored = <Map<String, dynamic>>[
      {'role': 'user', 'content': 'turno cerrado', 'row_id': 1},
      {'role': 'assistant', 'content': 'cerrado', 'row_id': 2},
      {'role': 'user', 'content': 'prompt vivo', 'row_id': 3},
    ];
    DesktopSessionSnapshot live(
      String runtime, {
      String inflightUser = 'prompt vivo',
      List<String> corrections = const [first, second],
      Map<String, dynamic>? queued,
    }) => _snapshot({
      'session_id': runtime,
      'session_key': 'stored-chat',
      'message_count': stored.length,
      'messages': stored,
      'inflight': {
        'user': inflightUser,
        'corrections': corrections,
        'assistant': 'Sigo',
        'streaming': true,
      },
      'queued': ?queued,
      'running': true,
    });
    int steers(ActiveChat chat, String text) => chat.messages
        .where((row) => row['_steer'] == true && row['content'] == text)
        .length;

    for (final movedUser in [false, true]) {
      for (final newRuntime in [false, true]) {
        test('inflight.user ${movedUser ? 'movido' : 'fijo'}, runtime '
            '${newRuntime ? 'nuevo' : 'igual'} en cada recarga', () async {
          final id = 'scrub150q-$movedUser-$newRuntime';
          final gateway = _SnapshotGateway()..snapshot = live('rt-0');
          final chat = _chat(id, gateway);
          addTearDown(chat.dispose);
          await chat.loadMessages();
          expect(chat.isStreaming, isTrue);
          expect(chat.enqueue(first), isTrue);
          expect(chat.enqueue(second), isTrue);
          for (var reload = 1; reload <= 8; reload++) {
            gateway.snapshot = live(
              newRuntime ? 'rt-$reload' : 'rt-0',
              inflightUser: movedUser ? second : 'prompt vivo',
            );
            await chat.loadMessages();
            await Future<void>.delayed(Duration.zero);
            expect(steers(chat, first), 1, reason: 'reload $reload');
            expect(steers(chat, second), 1, reason: 'reload $reload');
          }
          expect(gateway.submitPromptCalls, 0, reason: 'nothing resent');
          expect(gateway.steerCalls, 0);
        });
      }
    }

    test('la cola aceptada por el gateway no se repite al recargar', () async {
      const id = 'scrub150q-accepted';
      final gateway = _SnapshotGateway()
        ..snapshot = live('rt-0', corrections: const [])
        ..redirectDisposition = DesktopRedirectDisposition.queued;
      final chat = _chat(id, gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();
      expect(
        await chat.steer(first, interrupt: true, clientTurnId: 'q-1'),
        DesktopRedirectDisposition.queued,
      );
      for (var reload = 1; reload <= 6; reload++) {
        gateway.snapshot = live(
          'rt-$reload',
          corrections: const [],
          queued: const {'user': first},
        );
        await chat.loadMessages();
        await Future<void>.delayed(Duration.zero);
        final shown = chat.messages
            .where((row) => row['role'] == 'user' && row['content'] == first)
            .length;
        expect(shown, 1, reason: 'reload $reload');
      }
      expect(gateway.submitPromptCalls, 0, reason: 'nothing resent');
      expect(gateway.steerCalls, 1);
    });

    test('el drenaje tras una reconexión que ve el turno cerrado no reenvía '
        'ni convierte la cola en correcciones', () async {
      const id = 'scrub150q-drain';
      final gateway = _BusyServerGateway();
      DesktopSessionSnapshot serverView(int cycle) => gateway.serverRunning
          ? live(
              'rt-$cycle',
              inflightUser: 'prompt vivo',
              corrections: List.of(gateway.corrections),
            )
          : _snapshot({
              'session_id': 'rt-$cycle',
              'session_key': 'stored-chat',
              'message_count': stored.length,
              'messages': stored,
              'running': false,
            });
      gateway.snapshot = serverView(0);
      final chat = _chat(id, gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();
      expect(chat.isStreaming, isTrue);
      expect(chat.enqueue(first), isTrue);
      expect(chat.enqueue(second), isTrue);
      for (var cycle = 1; cycle <= 6; cycle++) {
        // A reconnection reads a stale idle view: the drain may start.
        gateway
          ..serverRunning = false
          ..snapshot = serverView(cycle);
        await chat.loadMessages();
        await Future<void>.delayed(const Duration(milliseconds: 60));
        // The server turn is still running.
        gateway
          ..serverRunning = true
          ..snapshot = serverView(cycle);
        await chat.loadMessages();
        await Future<void>.delayed(const Duration(milliseconds: 60));
        for (final text in [first, second]) {
          expect(
            gateway.submits.where((s) => s.text == text).length,
            lessThanOrEqualTo(1),
            reason: 'cycle $cycle: $text resent',
          );
          expect(steers(chat, text), lessThanOrEqualTo(1));
        }
      }
      expect(
        gateway.submits.where((s) => !s.queued),
        isEmpty,
        reason: 'a queue drain always submits with queued:true',
      );
      expect(gateway.corrections, isEmpty);
    });
  });

  // scrub150 review: the second claim of `_mergeSteerRecords` matched by
  // text alone. A projection of a closed turn (no durable echo) must not
  // take the live correction of another turn that has the same text.
  group('scrub150 una proyección vieja no roba la corrección viva', () {
    const text = 'Repite el último paso';
    final stored = <Map<String, dynamic>>[
      {'role': 'user', 'content': 'turno viejo', 'row_id': 1},
      {'role': 'assistant', 'content': 'hecho', 'row_id': 2},
    ];
    DesktopSessionSnapshot live(int reload) => _snapshot({
      'session_id': 'runtime-stolen-$reload',
      'session_key': 'stored-chat',
      'message_count': stored.length,
      'messages': stored,
      'inflight': {
        'user': 'prompt nuevo',
        'corrections': const [text],
        'assistant': 'Sigo',
        'streaming': true,
      },
      'running': true,
    });

    test('cada turno conserva su corrección', () async {
      final gateway = _SnapshotGateway()..snapshot = live(0);
      final chat = _chat(
        'scrub150-stolen',
        gateway,
        initialSteerProjections: const [
          (
            anchorUserOrdinal: 0,
            content: text,
            anchorUserContent: 'turno viejo',
          ),
        ],
      );
      addTearDown(chat.dispose);
      for (var reload = 0; reload <= 3; reload++) {
        gateway.snapshot = live(reload);
        await chat.loadMessages();
        final owners = <String>[];
        String? owner;
        for (final row in chat.messages.reversed) {
          if (row['role'] != 'user') continue;
          if (row['_steer'] == true) {
            if (row['content'] == text) owners.add(owner ?? '');
          } else {
            owner = row['content']?.toString();
          }
        }
        expect(
          owners,
          ['turno viejo', 'prompt nuevo'],
          reason: 'reload $reload',
        );
      }
    });
  });


  // Tanda 1 · L1 (el propietario): «Añadido mientras xPeta trabajaba» salía ~10 veces;
  // en `state.db` el mensaje está dos veces, la segunda una copia de la
  // compactación con el mismo `message_uid` y otro `row_id`. Forma real del
  // servidor (`session_history.py`): la identidad es solo `row_id`, el steer se
  // guarda como fila de usuario normal tras un assistant oculto, y después
  // llegan los turnos que despiertan al agente (procesos en segundo plano,
  // hilos de trabajo). Rescatado de la exploración r150x de
  // `hermes/ronda-150-steer-repetido`, que solo imprimía conteos.
  group('steer repetido (tanda 1 · L1)', () {
    const x = 'Codex no lo uses que no tengo sub...';
    const wake = '[console-work] wrk_K6IOKEsbVuhQH6lN37Kfhg: failed';
    const toolCall = {
      'id': 'call-l1',
      'type': 'function',
      'function': {'name': 'terminal', 'arguments': '{}'},
    };

    /// El transcript que sirve el servidor en el ciclo [cycle]: el turno del
    /// steer y [cycle] despertares posteriores; con [compacted] cada fila
    /// tiene el `row_id` de su copia compactada; con [window] solo las
    /// últimas filas.
    List<Map<String, dynamic>> served(
      int cycle, {
      required bool compacted,
      int? window,
    }) {
      var next = compacted ? 100 : 1;
      Map<String, dynamic> row(Map<String, dynamic> fields) => {
        ...fields,
        'row_id': next++,
      };
      final rows = <Map<String, dynamic>>[
        row({'role': 'user', 'text': 'turno cerrado'}),
        row({'role': 'assistant', 'text': 'cerrado'}),
        row({'role': 'user', 'text': wake}),
        row({'role': 'assistant', 'text': '', 'tool_calls': [toolCall]}),
        row({
          'role': 'tool',
          'name': 'terminal',
          'tool_call_id': 'call-l1',
        }),
        row({'role': 'assistant', 'text': '', 'display_kind': 'hidden'}),
        row({'role': 'user', 'text': x}),
        row({'role': 'assistant', 'text': 'vale, sin codex'}),
        for (var wakeUp = 1; wakeUp < cycle; wakeUp++) ...[
          row({'role': 'user', 'text': '[IMPORTANT: proceso $wakeUp acabó]'}),
          row({'role': 'assistant', 'text': 'visto $wakeUp'}),
        ],
      ];
      return window == null || rows.length <= window
          ? rows
          : rows.sublist(rows.length - window);
    }

    int copies(ActiveChat chat) => chat.messages
        .where((row) => row['role'] == 'user' && row['content'] == x)
        .length;

    String users(ActiveChat chat) => chat.messages.reversed
        .where((row) => row['role'] == 'user')
        .map(
          (row) =>
              '${row['_steer'] == true ? '*' : ''}'
              '${row['_desktopSnapshotKind'] == 'inflight' ? 'i' : ''}'
              '[${row['row_id'] ?? ''}|${row['_clientTurnId'] ?? ''}]'
              '${row['content'].toString().padRight(8).substring(0, 8)}',
        )
        .join(' ');

    // r150x midió ×2 cuando el snapshot vivo pinta el propio steer como
    // `inflight.user` sin él en `inflight.corrections`. Hermes nunca escribe
    // una corrección sobre `user` (`session_history.py:425`): esa forma es la
    // de un steer que no pudo entrar en vivo (compactación en curso,
    // `_queue_correction`) y que Hermes corre como el prompt siguiente. Fue
    // el caso de the owner: el turno se compactó a la vez (fila 578888).
    test('un steer que Hermes corre como el prompt siguiente se ve una vez, '
        'no también como «Añadido mientras…»', () async {
      final gateway = _SnapshotGateway();
      DesktopSessionSnapshot live(int cycle) {
        final rows = served(0, compacted: false).sublist(0, 5);
        return _snapshot({
          'session_id': 'rt-$cycle',
          'session_key': 'stored-chat',
          'message_count': rows.length,
          'messages': rows,
          'inflight': {
            'user': cycle == 0 ? wake : x,
            'corrections': const <String>[],
            'assistant': 'Sigo',
            'streaming': true,
          },
          'running': true,
        });
      }

      gateway.snapshot = live(0);
      final chat = _chat('l1-steer-run-as-prompt', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();
      await chat.steer(x, interrupt: true, clientTurnId: 'c-1');
      final seen = <int>[copies(chat)];
      final trace = <String>['0: ${users(chat)}'];
      for (var cycle = 1; cycle <= 10; cycle++) {
        gateway.snapshot = live(cycle);
        await chat.loadMessages();
        await Future<void>.delayed(Duration.zero);
        seen.add(copies(chat));
        trace.add('$cycle: ${users(chat)}');
      }
      expect(
        seen,
        everyElement(1),
        reason:
            'copias del steer por lectura: $seen; proyecciones vivas: '
            '${chat.steerProjections.length}\n${trace.join('\n')}',
      );
    });

    for (final reopen in [false, true]) {
      for (final compactAt in [null, 4]) {
        for (final window in [null, 12]) {
          test('reopen=$reopen compactación=${compactAt ?? 'no'} '
              'ventana=${window ?? 'entera'}: el steer se ve una vez en '
              'diez lecturas (o ninguna fuera de la ventana)', () async {
            final id = 'l1-steer-$reopen-$compactAt-$window';
            final gateway = _SnapshotGateway()
              ..snapshot = _snapshot({
                'session_id': 'rt-0',
                'session_key': 'stored-chat',
                'message_count': 5,
                'messages': served(0, compacted: false).sublist(0, 5),
                'inflight': {
                  'user': wake,
                  'corrections': const <String>[],
                  'assistant': 'Sigo',
                  'streaming': true,
                },
                'running': true,
              });
            var chat = _chat(id, gateway);
            addTearDown(() => chat.dispose());
            await chat.loadMessages();
            await chat.steer(x, interrupt: true, clientTurnId: 'c-1');
            final seen = <int>[copies(chat)];
            // Una copia mientras el servidor sirve la fila del steer; ninguna
            // cuando la ventana ya la dejó atrás.
            final expected = <int>[1];
            final trace = <String>['0: ${users(chat)}'];
            for (var cycle = 1; cycle <= 10; cycle++) {
              final rows = served(
                cycle,
                compacted: compactAt != null && cycle >= compactAt,
                window: window,
              );
              final running = cycle.isOdd;
              gateway.snapshot = _snapshot({
                'session_id': 'rt-$cycle',
                'session_key': 'stored-chat',
                'message_count': rows.length,
                'messages': rows,
                if (running)
                  'inflight': {
                    'user': '[IMPORTANT: proceso $cycle acabó]',
                    'corrections': const <String>[],
                    'assistant': 'Sigo',
                    'streaming': true,
                  },
                'running': running,
              });
              if (reopen) {
                final projections = chat.steerProjections;
                chat.dispose();
                chat = _chat(
                  '$id-$cycle',
                  gateway,
                  initialSteerProjections: projections,
                );
              }
              await chat.loadMessages();
              await Future<void>.delayed(Duration.zero);
              seen.add(copies(chat));
              expected.add(rows.any((row) => row['text'] == x) ? 1 : 0);
              trace.add('$cycle: ${users(chat)}');
            }
            expect(
              seen,
              expected,
              reason:
                  'copias del steer por lectura: $seen; proyecciones vivas: '
                  '${chat.steerProjections.length}\n${trace.join('\n')}',
            );
          });
        }
      }
    }
  });
}
