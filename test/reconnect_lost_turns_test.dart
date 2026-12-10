// SPDX-License-Identifier: MIT
//
// Reconnection and lost turns (M1–M5 of official49-reconnect.md): the real
// ActiveChat and the real TuiGatewayClient against fake `/api/ws` servers.
//
// M1: an owner restart leaves a started admission `unknown`; the authority
// pauses its FIFO behind it until a client acknowledges it with
// `prompt.resolve_unknown` (Hermes 0.23.4 `contracts/canonical.py:72-81`,
// `tests/gateway/test_authority_unknown_resolution.py`). Desktop offers the
// acknowledgement as Discard on the lost queue row
// (`apps/desktop/src/app/chat/composer/discard-lost-prompt.ts`,
// `api/canonical-protocol.ts:428-433`).
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hermes_android/core/models/prepared_turn.dart';
import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/session_deletion.dart';
import 'package:hermes_android/core/services/turn_outbox_store.dart';

import 'support/canonical_authority_server.dart';
import 'support/legacy_tui_gateway_server.dart';
import 'support/in_memory_compression_restore_storage.dart';
import 'support/memory_sealed_files.dart';

class _RealHttp extends HttpOverrides {}

SavedConnection _connection(CanonicalAuthorityServer server) =>
    SavedConnection(
      kind: InstanceKind.localhost,
      id: 'c',
      label: 'fixture',
      host: '127.0.0.1',
      port: server.server.port,
      dashboardUrl: 'http://127.0.0.1:${server.server.port}',
      apiKey: 'fixture',
    );

String _dump(ActiveChat chat) =>
    'state=${chat.state} streaming=${chat.isStreaming} '
    'lost=${[for (final t in chat.lostTurns) t.admissionId]} '
    'rows=${[for (final m in chat.messages) '${m['role']}:${m['content'] ?? m['text']}']}';

Future<void> _until(
  bool Function() condition, {
  String what = 'condition',
  Duration timeout = const Duration(seconds: 6),
  ActiveChat? dump,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail(
        'timed out waiting for $what${dump == null ? '' : ' | ${_dump(dump)}'}',
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

int _countText(ActiveChat chat, String text) => chat.messages
    .where((m) => '${m['content'] ?? m['text']}'.trim() == text)
    .length;

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 150));

class _Rig {
  _Rig(this.server, this.service, this.chat) {
    sub = chat.changes.listen(events.add);
  }
  final Object? server;
  final ActiveChatService service;
  final ActiveChat chat;
  final List<ActiveChatEvent> events = [];
  late final StreamSubscription<ActiveChatEvent> sub;

  int get doneCount => events.where((e) => e == ActiveChatEvent.done).length;

  Future<bool> send(String text) =>
      chat.send(fullText: text, model: 'm', history: const []);

  Future<void> dispose() async {
    await sub.cancel();
    service.dispose();
  }
}

Future<_Rig> _attachedRig(CanonicalAuthorityServer server) async {
  final service = ActiveChatService(
    compressionRestoreStore: testCompressionRestoreStore(),
  );
  final chat = service.attach(
    connection: _connection(server),
    sessionId: 's',
    sessionTitle: 'fixture',
    sessionProfile: '',
    disableForegroundKeepAlive: true,
  );
  final rig = _Rig(server, service, chat);
  addTearDown(rig.dispose);
  await chat.loadMessages(expectedMessageCount: server.history.length);
  await _until(
    () => chat.desktopRuntimeSessionId != null,
    what: 'idle viewer attached',
    dump: chat,
  );
  await _settle();
  return rig;
}

/// A chat with a durable outbox, sending as ChatScreen sends a composer turn.
class _DurableRig {
  _DurableRig(this.rig, this.outbox, {this.sessionId = 's'});
  final _Rig rig;
  final TurnOutboxStore outbox;
  final String sessionId;
  ActiveChat get chat => rig.chat;

  PreparedTurn prepared(String text, String turnId) {
    final now = DateTime.now().millisecondsSinceEpoch;
    return PreparedTurn(
      connectionId: 'c',
      sessionId: sessionId,
      clientTurnId: turnId,
      createdAtMs: now,
      updatedAtMs: now,
      text: text,
      fullText: text,
      desktopText: text,
      attachments: const [],
      model: 'm',
      profile: 'default',
      state: PreparedTurnState.prepared,
    );
  }

  Future<bool> send(PreparedTurn turn) async {
    await outbox.save(turn);
    return chat.send(
      fullText: turn.fullText,
      model: 'm',
      history: const [],
      profile: 'default',
      delivery: ActiveTurnDelivery(prepared: turn, store: outbox),
    );
  }

  Future<PreparedTurn?> stored(String turnId) async {
    for (final t in await outbox.loadAllForChat(
      'c',
      sessionId,
      profile: 'default',
    )) {
      if (t.clientTurnId == turnId) return t;
    }
    return null;
  }
}

Future<_DurableRig> _durableRig(CanonicalAuthorityServer server) async {
  final service = ActiveChatService(
    compressionRestoreStore: testCompressionRestoreStore(),
  );
  final lifecycle = LocalConversationCleanupFence.beginLifecycle(
    connectionId: 'c',
    profile: 'default',
    sessionId: 's',
  );
  expect(LocalConversationCleanupFence.rehydrate(lifecycle), isTrue);
  final chat = service.attach(
    connection: _connection(server),
    sessionId: 's',
    sessionTitle: 'fixture',
    sessionProfile: 'default',
    localConversationLifecycle: lifecycle,
    disableForegroundKeepAlive: true,
  );
  final rig = _Rig(server, service, chat);
  addTearDown(rig.dispose);
  await chat.loadMessages(expectedMessageCount: server.history.length);
  await _until(
    () => chat.desktopRuntimeSessionId != null,
    what: 'idle viewer attached',
    dump: chat,
  );
  await _settle();
  return _DurableRig(rig, TurnOutboxStore(lifecycle: lifecycle));
}

/// A chat attached idle to the legacy tui_gateway fake.
Future<_Rig> _legacyRig(
  LegacyTuiGatewayServer server, {
  LocalConversationLifecycle? lifecycle,
}) async {
  server.running = false;
  server.inflightUser = '';
  final service = ActiveChatService(
    compressionRestoreStore: testCompressionRestoreStore(),
  );
  final chat = service.attach(
    localConversationLifecycle: lifecycle,
    connection: SavedConnection(
      kind: InstanceKind.localhost,
      id: 'c',
      label: 'fixture',
      host: '127.0.0.1',
      port: server.server.port,
      dashboardUrl: 'http://127.0.0.1:${server.server.port}',
      apiKey: 'fixture',
    ),
    sessionId: LegacyTuiGatewayServer.stored,
    sessionTitle: 'fixture',
    sessionProfile: lifecycle == null ? '' : 'default',
    disableForegroundKeepAlive: true,
  );
  final rig = _Rig(server, service, chat);
  addTearDown(rig.dispose);
  await chat.loadMessages(expectedMessageCount: 3);
  await _until(
    () => chat.desktopRuntimeSessionId != null,
    what: 'attached',
    dump: chat,
  );
  await _settle();
  return rig;
}

/// The legacy rig with a durable outbox, sending as ChatScreen does.
Future<_DurableRig> _legacyDurableRig(LegacyTuiGatewayServer server) async {
  final lifecycle = LocalConversationCleanupFence.beginLifecycle(
    connectionId: 'c',
    profile: 'default',
    sessionId: LegacyTuiGatewayServer.stored,
  );
  expect(LocalConversationCleanupFence.rehydrate(lifecycle), isTrue);
  final rig = await _legacyRig(server, lifecycle: lifecycle);
  return _DurableRig(
    rig,
    TurnOutboxStore(lifecycle: lifecycle),
    sessionId: LegacyTuiGatewayServer.stored,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final secure = <String, String>{};
  setUp(() {
    LocalConversationCleanupFence.resetForTesting();
    TurnOutboxStore.resetSerializationForTesting();
    SharedPreferences.setMockInitialValues({});
    secure.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          (call) async {
            final args = (call.arguments as Map).cast<String, dynamic>();
            switch (call.method) {
              case 'read':
                return secure[args['key']];
              case 'readAll':
                return Map<String, String>.of(secure);
              case 'write':
                secure[args['key']] = args['value'];
              case 'delete':
                secure.remove(args['key']);
            }
            return null;
          },
        );
  });
  tearDown(MemorySealedFileIo.install);

  Future<void> withServer(
    Future<void> Function(CanonicalAuthorityServer server) body,
  ) => HttpOverrides.runZoned(() async {
    final server = await CanonicalAuthorityServer.start();
    addTearDown(server.close);
    await body(server);
    expect(
      server.unmodelled,
      isEmpty,
      reason: 'the client sent methods the authority fake does not model',
    );
  }, createHttpClient: _RealHttp().createHttpClient);

  group('M1 turn lost in an owner restart (canonical)', () {
    test(
      'the snapshot lists it, the queue behind it waits, Discard sends '
      'prompt.resolve_unknown with the row generation and the queued turn '
      'runs once; the lost text is never resent',
      () => withServer((server) async {
        final lost = server.seedUnknown(text: 'lost A', gen: 4);
        server.generation = 6; // the live generation moved past the row
        server.onResolvedUnknown = (_) => Timer.run(() {
          server.publishPendingInfo();
          server.startTurn(admission: 'adm-2', gen: 7);
          server.completeTurn(text: 'answer B', admission: 'adm-2', gen: 7);
        });
        final rig = await _attachedRig(server);

        // Reproduction: the snapshot says idle (`running: false`), so a new
        // message is sent; the authority admits it behind the lost turn and
        // it never runs, and nothing the chat does releases it.
        expect(await rig.send('B'), isTrue);
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(server.running, isFalse);
        expect(server.pending.map((p) => p['status']), ['unknown', 'queued']);
        expect(rig.doneCount, 0);
        expect(server.framesOf('prompt.resolve_unknown'), isEmpty);

        // The chat knows the lost turn from the snapshot.
        expect(
          [for (final t in rig.chat.lostTurns) t.admissionId],
          [lost],
          reason: _dump(rig.chat),
        );
        expect(rig.chat.lostTurns.single.executionGeneration, 4);
        expect(rig.chat.lostTurns.single.text, 'lost A');

        await rig.chat.discardLostTurn(lost);
        final resolves = server.framesOf('prompt.resolve_unknown');
        expect(resolves, hasLength(1));
        // `profile` routes the request and is stripped before validation
        // (`gateway/session_controls.py:239-357`).
        expect(Map.of(resolves.single['params'] as Map)..remove('profile'), {
          'session_id': 's',
          'admission_id': lost,
          'execution_generation': 4,
        });
        await _until(
          () => rig.doneCount == 1,
          what: 'B ran after the discard',
          dump: rig.chat,
        );
        await _settle();
        expect(rig.chat.lostTurns, isEmpty, reason: _dump(rig.chat));
        expect(_countText(rig.chat, 'answer B'), 1, reason: _dump(rig.chat));
        // Golden rule: the lost text never travels again.
        expect(
          server
              .framesOf('prompt.submit')
              .map((f) => (f['params'] as Map)['text']),
          ['B'],
        );
        expect(_countText(rig.chat, 'lost A'), 1, reason: _dump(rig.chat));
      }),
    );

    test(
      'another viewer acknowledges it: the pending fanout retires the card',
      () => withServer((server) async {
        final lost = server.seedUnknown(text: 'lost A', gen: 4);
        final rig = await _attachedRig(server);
        expect(rig.chat.lostTurns, hasLength(1), reason: _dump(rig.chat));
        // The CLI (`hermes sessions discard`) resolved it.
        server.receipts[lost]!
          ..['status'] = 'terminal'
          ..['outcome'] = 'interrupted';
        server.pending.removeWhere((p) => p['admission_id'] == lost);
        server.publishPendingInfo();
        await _until(
          () => rig.chat.lostTurns.isEmpty,
          what: 'card retired by the fanout',
          dump: rig.chat,
        );
        expect(server.framesOf('prompt.resolve_unknown'), isEmpty);
      }),
    );

    test(
      'a pending fanout that reports a lost turn shows the card',
      () => withServer((server) async {
        final rig = await _attachedRig(server);
        expect(rig.chat.lostTurns, isEmpty);
        final lost = server.seedUnknown(text: 'lost A', gen: 4);
        server.publishPendingInfo();
        await _until(
          () => rig.chat.lostTurns.length == 1,
          what: 'card from the fanout',
          dump: rig.chat,
        );
        expect(rig.chat.lostTurns.single.admissionId, lost);
      }),
    );

    test(
      'stale_generation: nothing is resolved, the card is re-read from a '
      'fresh snapshot and the second Discard uses the new generation',
      () => withServer((server) async {
        final lost = server.seedUnknown(text: 'lost A', gen: 4);
        final rig = await _attachedRig(server);
        // The row moved on the server after the chat read it.
        server.receipts[lost]!['execution_generation'] = 5;
        server.pending.first['execution_generation'] = 5;
        final resumes = server.framesOf('session.resume').length;
        await expectLater(
          rig.chat.discardLostTurn(lost),
          throwsA(isA<Object>()),
        );
        expect(server.pending.first['status'], 'unknown');
        await _until(
          () =>
              server.framesOf('session.resume').length > resumes &&
              rig.chat.lostTurns.single.executionGeneration == 5,
          what: 'card refreshed',
          dump: rig.chat,
        );
        await rig.chat.discardLostTurn(lost);
        expect(
          (server.framesOf('prompt.resolve_unknown').last['params']
              as Map)['execution_generation'],
          5,
        );
        expect(server.pending, isEmpty);
        expect(rig.chat.lostTurns, isEmpty);
      }),
    );

    test(
      'a turn that is not a listed lost turn is never acknowledged',
      () => withServer((server) async {
        final rig = await _attachedRig(server);
        await expectLater(
          rig.chat.discardLostTurn('adm-99'),
          throwsA(isA<Object>()),
        );
        expect(server.framesOf('prompt.resolve_unknown'), isEmpty);
      }),
    );
  });

  group('M2 prompt.submit written, reply lost (canonical)', () {
    test(
      'the server admitted and runs it: the chat keeps the session, '
      'recovers it and shows the answer live, once, with no send failure',
      () => withServer((server) async {
        final d = await _durableRig(server);
        final rig = d.rig;
        String? admitted;
        server.loseReply = (f) => f['method'] == 'prompt.submit';
        server.afterReply = (f, result) {
          if (f['method'] != 'prompt.submit' || admitted != null) return;
          admitted = result?['admission_id'] as String?;
          // The turn runs on the server while the client is away.
          server.subscribed = false;
          server.startTurn(admission: admitted, gen: 4);
          server.publish('message.delta', {'text': 'answer'}, admitted, 4);
        };
        final sent = await d.send(d.prepared('A', 'turn-a'));
        await _until(
          () => admitted != null,
          what: 'submit admitted',
          dump: rig.chat,
        );
        // The client comes back and re-attaches the running turn.
        await _until(
          () => server.framesOf('session.resume').length >= 2,
          what: 're-attach after the lost reply',
          timeout: const Duration(seconds: 20),
          dump: rig.chat,
        );
        await _settle();
        await _settle();
        server.completeTurn(text: 'answer A', admission: admitted, gen: 4);
        await _until(
          () => _countText(rig.chat, 'answer A') == 1,
          what: 'answer shown live',
          timeout: const Duration(seconds: 20),
          dump: rig.chat,
        );
        await _settle();
        expect(sent, isTrue, reason: _dump(rig.chat));
        expect(rig.events, isNot(contains(ActiveChatEvent.error)));
        expect(rig.chat.state, isNot(ChatPipelineState.failed));
        expect(_countText(rig.chat, 'A'), 1, reason: _dump(rig.chat));
        expect(_countText(rig.chat, 'answer A'), 1, reason: _dump(rig.chat));
        // Golden rule: the turn ran once.
        expect(server.framesOf('prompt.submit'), hasLength(1));
      }),
    );

    test(
      'the canonical submission_id is the outbox turn id, so the explicit '
      'Retry of an unconfirmed send is the same admission (no second turn)',
      () => withServer((server) async {
        final d = await _durableRig(server);
        final turn = d.prepared('A', 'turn-a');
        expect(await d.send(turn), isTrue);
        final first = server.framesOf('prompt.submit').single['params'] as Map;
        expect(first['submission_id'], 'turn-a');
      }),
    );

    test(
      'lost before admission: nothing proves it, the chat says it could not '
      'confirm, resends nothing, and the explicit Retry (same id) runs once',
      () => withServer((server) async {
        final d = await _durableRig(server);
        final rig = d.rig;
        server.dropRequest = (f) => f['method'] == 'prompt.submit';
        final sent = await d.send(d.prepared('A', 'turn-a'));
        expect(sent, isFalse, reason: _dump(rig.chat));
        expect(rig.chat.state, ChatPipelineState.failed);
        final error = rig.chat.messages.firstWhere(
          (m) => m['role'] == 'assistant_error',
        );
        expect(
          '${error['content']}',
          isNot('No se pudo enviar el mensaje. Inténtalo de nuevo.'),
        );
        expect('${error['content']}', contains('confirm'));
        expect(server.framesOf('prompt.submit'), hasLength(1));
        expect(server.receipts, isEmpty, reason: 'nothing was admitted');
        expect((await d.stored('turn-a'))?.state, PreparedTurnState.ambiguous);
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(server.framesOf('prompt.submit'), hasLength(1));

        // The explicit Retry of the same composer batch keeps its id.
        server.afterReply = (f, result) {
          if (f['method'] != 'prompt.submit') return;
          Timer.run(() {
            server.startTurn(admission: result!['admission_id'] as String);
            server.completeTurn(text: 'answer A');
          });
        };
        expect(await d.send(d.prepared('A', 'turn-a')), isTrue);
        await _until(
          () => _countText(rig.chat, 'answer A') == 1,
          what: 'answer after retry',
          dump: rig.chat,
        );
        final ids = [
          for (final f in server.framesOf('prompt.submit'))
            (f['params'] as Map)['submission_id'],
        ];
        expect(ids, ['turn-a', 'turn-a']);
        expect(
          server.pending.where((p) => p['input_id'] == 'turn-a'),
          isEmpty,
        );
        expect(server.history.where((r) => r['role'] == 'user'), hasLength(1));
      }),
    );

    test(
      'lost before admission while another surface runs a turn: the foreign '
      'turn is no proof, the send stays unconfirmed',
      () => withServer((server) async {
        final d = await _durableRig(server);
        final rig = d.rig;
        server.dropRequest = (f) {
          if (f['method'] != 'prompt.submit') return false;
          // Another surface's turn starts while this client is away.
          server.subscribed = false;
          server.history.add({
            'role': 'user',
            'text': 'other',
            'content': 'other',
            'row_id': server.history.length + 1,
          });
          server.startTurn(admission: 'ext-1', text: 'other');
          return true;
        };
        final sent = await d.send(d.prepared('A', 'turn-a'));
        expect(sent, isFalse, reason: _dump(rig.chat));
        expect(server.receipts.containsKey('turn-a'), isFalse);
        expect((await d.stored('turn-a'))?.state, PreparedTurnState.ambiguous);
        expect(server.framesOf('prompt.submit'), hasLength(1));
        // The foreign turn ends: nothing settles this send as delivered.
        server.subscribed = true;
        server.completeTurn(text: 'answer other', admission: 'ext-1');
        await _until(
          () => !rig.chat.isStreaming,
          what: 'foreign turn over',
          dump: rig.chat,
        );
        await _settle();
        final stored = (await d.stored('turn-a'))!;
        expect(stored.state, PreparedTurnState.ambiguous);
        expect(
          await rig.chat.composerTurnDeliveredPerTranscript(stored),
          isFalse,
        );
        expect(
          rig.chat.messages.where(
            (m) =>
                m['role'] == 'assistant_error' &&
                '${m['content']}'.startsWith('No se pudo enviar'),
          ),
          isEmpty,
        );
      }),
    );

    test(
      'lost before admission after a turn with the same text: the old row is '
      'no proof, the send stays unconfirmed',
      () => withServer((server) async {
        final d = await _durableRig(server);
        final rig = d.rig;
        server.afterReply = (f, result) {
          if (f['method'] != 'prompt.submit' || result == null) return;
          Timer.run(() {
            server.startTurn(admission: result['admission_id'] as String);
            server.completeTurn(text: 'ok');
          });
        };
        expect(await d.send(d.prepared('sí', 'turn-1')), isTrue);
        await _until(() => rig.doneCount == 1, what: 'first done');
        server.afterReply = null;
        server.dropRequest = (f) => f['method'] == 'prompt.submit';
        final sent = await d.send(d.prepared('sí', 'turn-2'));
        expect(sent, isFalse, reason: _dump(rig.chat));
        expect(server.receipts.containsKey('turn-2'), isFalse);
        final stored = (await d.stored('turn-2'))!;
        expect(stored.state, PreparedTurnState.ambiguous);
        await Future<void>.delayed(const Duration(seconds: 6));
        expect(
          await rig.chat.composerTurnDeliveredPerTranscript(stored),
          isFalse,
          reason: 'the earlier «sí» row is no proof',
        );
      }),
    );

    test(
      'M1+M2: the explicit Retry of a send whose turn was lost in a restart '
      'gets the unknown receipt: no second turn, no «not sent», the lost-turn '
      'card offers Discard',
      () => withServer((server) async {
        final d = await _durableRig(server);
        final rig = d.rig;
        // The send was admitted and started; its reply was lost and the owner
        // restarted mid-turn, so the admission is now `unknown`.
        server.dropRequest = null;
        server.loseReply = (f) => f['method'] == 'prompt.submit';
        server.afterReply = (f, result) {
          if (f['method'] != 'prompt.submit' || result == null) return;
          final id = result['admission_id'] as String;
          server.subscribed = false;
          server.receipts[id]!['status'] = 'unknown';
          final row = server.pending.firstWhere((p) => p['admission_id'] == id);
          row['status'] = 'unknown';
          server.running = false;
          server.runningAdmission = null;
          server.afterReply = null;
        };
        await d.send(d.prepared('A', 'turn-a'));
        await _settle();
        final admissions = server.receipts.length;
        final retried = await d.send(d.prepared('A', 'turn-a'));
        await _settle();
        expect(server.receipts.length, admissions, reason: 'no new admission');
        expect(
          [for (final f in server.framesOf('prompt.submit'))
            (f['params'] as Map)['submission_id']],
          everyElement('turn-a'),
        );
        expect(
          rig.chat.messages.where(
            (m) =>
                m['role'] == 'assistant_error' &&
                '${m['content']}'.startsWith('No se pudo enviar'),
          ),
          isEmpty,
          reason: _dump(rig.chat),
        );
        expect(rig.chat.lostTurns, hasLength(1), reason: _dump(rig.chat));
        expect(retried, isTrue, reason: 'admitted (lost), never resent');
      }),
    );

    test(
      'the same id with another payload is the admission the authority '
      'already holds (admission_conflict): no second turn, no failure',
      () => withServer((server) async {
        final d = await _durableRig(server);
        final rig = d.rig;
        server.afterReply = (f, result) {
          if (f['method'] != 'prompt.submit' || result == null) return;
          Timer.run(() {
            server.startTurn(admission: result['admission_id'] as String);
            server.completeTurn(text: 'answer A');
          });
        };
        expect(await d.send(d.prepared('A', 'turn-a')), isTrue);
        await _until(() => rig.doneCount == 1, what: 'A done', dump: rig.chat);
        server.afterReply = null;
        final admissions = server.receipts.length;
        expect(await d.send(d.prepared('A edited', 'turn-a')), isTrue);
        await _settle();
        expect(server.receipts.length, admissions);
        expect(server.history.where((r) => r['role'] == 'user'), hasLength(1));
        expect(rig.chat.state, isNot(ChatPipelineState.failed));
      }),
    );
  });

  group('M2 prompt.submit written, reply lost (legacy)', () {
    test(
      'the server runs it: the chat follows the session and shows the '
      'answer once, with no send failure and no second submit',
      () => HttpOverrides.runZoned(() async {
        final server = await LegacyTuiGatewayServer.start();
        addTearDown(server.close);
        server.serveDelay = const Duration(milliseconds: 600);
        final d = await _legacyDurableRig(server);
        final chat = d.chat;
        server.loseNextSubmitReply = true;
        final sent = await d.send(d.prepared('B', 'turn-b'));
        await _until(
          () => _countText(chat, 'R:B') == 1 && !chat.isStreaming,
          what: 'answer shown',
          timeout: const Duration(seconds: 20),
          dump: chat,
        );
        await _settle();
        expect(sent, isTrue, reason: _dump(chat));
        expect(d.rig.events, isNot(contains(ActiveChatEvent.error)));
        expect(chat.state, isNot(ChatPipelineState.failed));
        expect(_countText(chat, 'B'), 1, reason: _dump(chat));
        expect(server.calls('prompt.submit'), hasLength(1));
      }, createHttpClient: _RealHttp().createHttpClient),
    );
  });

  test(
    'M2 legacy: lost before admission while another surface runs a turn '
    'stays unconfirmed',
    () => HttpOverrides.runZoned(() async {
      final server = await LegacyTuiGatewayServer.start();
      addTearDown(server.close);
      final d = await _legacyDurableRig(server);
      final rig = d.rig;
      server.serveSubmits = false;
      // The request never reaches Hermes; another surface starts a turn.
      server.dropNextSubmit = () {
        server.rows.add({
          'id': server.nextRowId(),
          'role': 'user',
          'content': 'other',
        });
        server.running = true;
        server.inflightUser = 'other';
      };
      final sent = await d.send(d.prepared('B', 'turn-b'));
      expect(sent, isFalse, reason: _dump(rig.chat));
      expect(server.submitLog, isEmpty);
      expect((await d.stored('turn-b'))?.state, PreparedTurnState.ambiguous);
      // The chat keeps showing the running turn (another surface's); the
      // send is not claimed by it.
      expect(server.calls('prompt.submit'), hasLength(1));
    }, createHttpClient: _RealHttp().createHttpClient),
  );

  group('M3 re-bind the session Hermes let go (legacy)', () {
    Future<void> withLegacy(
      Future<void> Function(LegacyTuiGatewayServer server) body,
    ) => HttpOverrides.runZoned(() async {
      final server = await LegacyTuiGatewayServer.start();
      addTearDown(server.close);
      await body(server);
    }, createHttpClient: _RealHttp().createHttpClient);

    List<Object?> submitTargets(LegacyTuiGatewayServer server) => [
      for (final call in server.calls('prompt.submit'))
        (call.$2['params'] as Map)['session_id'],
    ];

    test(
      '4001 session not found: the send re-binds the stored session and '
      'goes once',
      () => withLegacy((server) async {
        final rig = await _legacyRig(server);
        // Hermes discarded the orphaned runtime; a resume mints another.
        server.liveRuntime = 'runtime-2';
        final sent = await rig.send('B');
        expect(sent, isTrue, reason: _dump(rig.chat));
        await _until(
          () => _countText(rig.chat, 'R:B') == 1 && !rig.chat.isStreaming,
          what: 'answer after the re-bind',
          timeout: const Duration(seconds: 10),
          dump: rig.chat,
        );
        expect(submitTargets(server), [
          LegacyTuiGatewayServer.runtime,
          'runtime-2',
        ]);
        expect(server.submitLog, hasLength(1), reason: 'admitted once');
        expect(rig.events, isNot(contains(ActiveChatEvent.error)));
        expect(_countText(rig.chat, 'B'), 1, reason: _dump(rig.chat));
      }),
    );

    test(
      '4007 session no longer live: refused before admission, re-bound and '
      'sent once',
      () => withLegacy((server) async {
        final rig = await _legacyRig(server);
        server.failNextSubmit = (
          code: 4007,
          message: 'session no longer live; retry resume',
        );
        final sent = await rig.send('B');
        expect(sent, isTrue, reason: _dump(rig.chat));
        await _until(
          () => _countText(rig.chat, 'R:B') == 1 && !rig.chat.isStreaming,
          what: 'answer after the retry',
          timeout: const Duration(seconds: 10),
          dump: rig.chat,
        );
        expect(server.calls('prompt.submit'), hasLength(2));
        expect(server.submitLog, hasLength(1), reason: 'admitted once');
        expect(rig.events, isNot(contains(ActiveChatEvent.error)));
      }),
    );

    test(
      'Stop on a runtime id Hermes re-minted: re-attached through the '
      'roster and the live turn is interrupted (confirmed)',
      () => withLegacy((server) async {
        server.modelInterrupt = true;
        server.serveSubmits = false;
        final rig = await _legacyRig(server);
        expect(await rig.send('B'), isTrue);
        await _until(
          () => server.running,
          what: 'turn running',
          dump: rig.chat,
        );
        server.emit('message.delta', {'text': 'parcial'});
        await _until(
          () => rig.chat.assistantContent.contains('parcial'),
          what: 'streaming',
          dump: rig.chat,
        );
        // The running session lives on under another runtime id.
        server.liveRuntime = 'runtime-2';
        await rig.chat.stopSessionWork();
        await _until(
          () =>
              rig.chat.stopConfirmationState !=
                  StopConfirmationState.stopping &&
              rig.chat.stopConfirmationState !=
                  StopConfirmationState.retrying,
          what: 'stop settled',
          timeout: const Duration(seconds: 15),
          dump: rig.chat,
        );
        expect(server.interrupts, 1);
        expect(server.running, isFalse);
        expect(
          rig.chat.stopConfirmationState,
          isNot(StopConfirmationState.failed),
        );
      }),
    );
  });
}
