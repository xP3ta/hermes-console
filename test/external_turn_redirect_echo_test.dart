// Fold 14071 (capturas 18:18 y 20:59): una corrección enviada mientras
// corría un turno que el teléfono no abrió (el aviso `[console-work]` de un
// hilo lo arranca el servidor) se pintaba al FINAL del chat, debajo de la
// última respuesta y de cada turno nuevo, y la siguiente corrección del mismo
// tipo se le colgaba como «Añadido mientras… trabajaba». En el servidor cada
// texto es UNA fila (`session.redirect` la guarda como fila `user` normal tras
// un placeholder oculto).
//
// Textos sintéticos con la misma estructura que el caso real.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/desktop_session_snapshot.dart';
import 'package:hermes_android/core/screens/chat_render_projection.dart';
import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/in_memory_compression_restore_storage.dart';
import 'support/test_api_client.dart';

const _runtime = 'runtime-external';
const _firstPrompt = 'prompt sintético uno';
const _firstReply = 'respuesta sintética uno';
const _wake =
    '[console-work] wrk_AAAAAAAAAAAAAAAAAAAAAA: queued, needs:limit '
    'verdict=none round=1/3';
const _correction =
    'corrección sintética enviada con el turno externo en marcha';
const _wakeReply = 'respuesta sintética al aviso';
const _laterPrompt = 'prompt sintético posterior';
const _laterReply = 'respuesta sintética posterior';

class _Gateway
    implements
        HermesDesktopGateway,
        HermesDesktopSessionLifecycleGateway,
        HermesDesktopRedirectGateway {
  final _events = StreamController<TuiGatewayEvent>.broadcast();
  late DesktopSessionSnapshot snapshot;
  final redirects = <String>[];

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
  }) async => snapshot;

  @override
  Future<DesktopSessionSnapshot> createForFirstSubmit({
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) async => throw StateError('no create');

  @override
  Future<DesktopSessionBinding> resumeSession(
    String storedSessionId, {
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) async => throw StateError('no legacy resume');

  @override
  Future<void> submitPrompt(String runtimeSessionId, String text) async {}
  @override
  Future<void> steer(String runtimeSessionId, String text) async {}
  @override
  Future<DesktopRedirectDisposition> redirect(
    String runtimeSessionId,
    String text,
  ) async {
    redirects.add(text);
    return DesktopRedirectDisposition.redirected;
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

  void emit(String type, [Map<String, dynamic> payload = const {}]) => _events
      .add(TuiGatewayEvent(type: type, sessionId: _runtime, payload: payload));

  @override
  Future<void> close() async => _events.close();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

DesktopSessionSnapshot _snapshot(
  List<Map<String, dynamic>> messages, {
  bool running = false,
}) => DesktopSessionSnapshot.fromJson(
  {
    'session_id': _runtime,
    'session_key': 'stored-chat',
    'messages': messages,
    'running': running,
  },
  requestedStoredSessionId: 'stored-chat',
  created: false,
  method: 'session.resume',
);

Map<String, dynamic> _row(
  int id,
  String role,
  String content, [
  String? kind,
]) => {'role': role, 'content': content, 'row_id': id, 'display_kind': ?kind};

/// Filas durables del turno del aviso, como las guarda Hermes: el aviso es la
/// entrada del turno; la corrección (`session.redirect`) es un placeholder
/// oculto más una fila `user` normal, sin `display_kind=steer`.
List<Map<String, dynamic>> _storedAfterExternalTurn() => [
  _row(10, 'user', _firstPrompt),
  _row(11, 'assistant', _firstReply),
  _row(12, 'user', _wake),
  _row(13, 'assistant', '', 'hidden'),
  _row(14, 'user', _correction),
  _row(15, 'assistant', _wakeReply),
];

int _shown(ActiveChat chat, String text) =>
    chat.messages.where((m) => m['content'] == text).length;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('una corrección enviada durante un turno abierto por el servidor queda '
      'como su única fila durable, también tras los turnos siguientes', () async {
    final gateway = _Gateway()
      ..snapshot = _snapshot([
        _row(10, 'user', _firstPrompt),
        _row(11, 'assistant', _firstReply),
      ]);
    final chat = ActiveChat(
      connection: SavedConnection(
        id: 'external-turn-redirect',
        label: 'external-turn-redirect',
        host: '127.0.0.1',
        port: 8642,
        apiKey: 'synthetic-key',
        kind: InstanceKind.vps,
      ),
      sessionId: 'stored-chat',
      sessionTitle: 'sintético',
      notifications: null,
      onTerminal: () {},
      api: testApiClient(
        baseUrl: 'http://127.0.0.1:8642',
        httpClient: MockClient(
          (_) async => http.Response('unexpected REST', 500),
        ),
      ),
      desktopGateway: gateway,
      compressionRestoreStore: testCompressionRestoreStore(),
      allowUnownedDesktopSnapshotForTesting: true,
    );
    addTearDown(chat.dispose);
    await chat.loadMessages();
    expect(_shown(chat, _firstReply), 1);

    // El servidor arranca el turno del aviso: el teléfono solo ve el
    // stream, nunca el prompt.
    gateway.emit('message.start');
    gateway.emit('message.delta', {'text': 'trabajando'});
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(chat.isStreaming, isTrue);

    expect(
      await chat.steer(_correction, clientTurnId: 'redirect-1'),
      DesktopRedirectDisposition.redirected,
    );
    expect(gateway.redirects, [_correction]);
    expect(_shown(chat, _correction), 1);

    // Termina el turno y el teléfono relee lo guardado.
    gateway.snapshot = _snapshot(_storedAfterExternalTurn());
    gateway.emit('message.complete', {'text': _wakeReply});
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await chat.loadMessages();
    await Future<void>.delayed(const Duration(milliseconds: 30));

    String dump() => chat.messages
        .map(
          (m) =>
              '${m['role']}:${m['content']}:${m['row_id'] ?? m['_desktopRowId'] ?? '-'}:${m['_steer'] == true ? 'steer' : ''}',
        )
        .join(' | ');
    expect(_shown(chat, _correction), 1, reason: dump());
    expect(
      chat.messages.where((m) => m['_steer'] == true),
      isEmpty,
      reason: 'la fila durable 14 es la corrección: ${dump()}',
    );
    expect(chat.steerProjections, isEmpty, reason: dump());

    // Un turno posterior no puede arrastrar la corrección al final.
    gateway.snapshot = _snapshot([
      ..._storedAfterExternalTurn(),
      _row(16, 'user', _laterPrompt),
      _row(17, 'assistant', _laterReply),
    ]);
    await chat.loadMessages();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(_shown(chat, _correction), 1, reason: dump());
    final projection = ChatRenderProjection.build(chat.messages);
    final newest = projection.units.first;
    expect(newest, isA<ChatMessageUnitPlan>(), reason: dump());
    expect(
      chat.messages[(newest as ChatMessageUnitPlan).messageIndex]['content'],
      _laterReply,
      reason: dump(),
    );
  });
}
