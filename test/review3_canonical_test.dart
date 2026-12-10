// SPDX-License-Identifier: MIT
//
// Review 3 (1249926) fixes on the canonical wire, against the authority fake:
// - F1-2: a read-only connection never acknowledges a lost turn.
// - F1-6: changing the folder of a created chat is `session.mutate
//   operation=workspace`, as Desktop sends it
//   (`apps/desktop/src/api/canonical-protocol.ts:228-246`); the authority
//   refuses `session.cwd.set` / `session.workspace.move` with -32601
//   (`tui_gateway/ws_legacy_fallback.py:25-36`), and that refusal must not
//   take the projects center down.
// - F1-3: only `admission_conflict` with `field: request_id` proves the send
//   was delivered (Desktop `use-prompt-actions/utils.ts:308-315`).
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/prepared_turn.dart';
import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/desktop_control_gateway.dart';
import 'package:hermes_android/core/services/session_deletion.dart';
import 'package:hermes_android/core/services/session_workspace_gateway.dart';
import 'package:hermes_android/core/services/turn_outbox_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/canonical_authority_server.dart';
import 'support/in_memory_compression_restore_storage.dart';
import 'support/memory_sealed_files.dart';

class _RealHttp extends HttpOverrides {}

SavedConnection _connection(
  CanonicalAuthorityServer server, {
  bool readOnly = false,
}) => SavedConnection(
  kind: InstanceKind.localhost,
  id: 'c',
  label: 'fixture',
  host: '127.0.0.1',
  port: server.server.port,
  dashboardUrl: 'http://127.0.0.1:${server.server.port}',
  apiKey: 'fixture',
  readOnly: readOnly,
);

Future<void> _until(
  bool Function() condition, {
  String what = 'condition',
  Duration timeout = const Duration(seconds: 6),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('timed out waiting for $what');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 150));

Future<ActiveChat> _attach(
  CanonicalAuthorityServer server, {
  bool readOnly = false,
  LocalConversationLifecycle? lifecycle,
}) async {
  final service = ActiveChatService(
    compressionRestoreStore: testCompressionRestoreStore(),
  );
  addTearDown(service.dispose);
  final chat = service.attach(
    connection: _connection(server, readOnly: readOnly),
    sessionId: 's',
    sessionTitle: 'fixture',
    sessionProfile: lifecycle == null ? '' : 'default',
    localConversationLifecycle: lifecycle,
    disableForegroundKeepAlive: true,
  );
  await chat.loadMessages(expectedMessageCount: server.history.length);
  await _until(
    () => chat.desktopRuntimeSessionId != null,
    what: 'viewer attached',
  );
  await _settle();
  return chat;
}

PreparedTurn _prepared(String text, String turnId) {
  final now = DateTime.now().millisecondsSinceEpoch;
  return PreparedTurn(
    connectionId: 'c',
    sessionId: 's',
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

  test(
    'F1-2: a read-only connection never sends prompt.resolve_unknown',
    () => withServer((server) async {
      final lost = server.seedUnknown(text: 'lost A', gen: 4);
      final chat = await _attach(server, readOnly: true);
      await expectLater(chat.discardLostTurn(lost), throwsA(isA<Object>()));
      await _settle();
      expect(server.framesOf('prompt.resolve_unknown'), isEmpty);
      expect(server.pending.single['status'], 'unknown');
    }),
  );

  test(
    'F1-6: the folder of a created chat moves with session.mutate, twice, '
    'and projects keep working',
    () => withServer((server) async {
      final chat = await _attach(server);
      final gateway =
          chat.desktopControlGateway! as HermesSessionWorkspaceGateway;
      final runtime = chat.desktopRuntimeSessionId!;
      await gateway.setSessionWorkingDirectory(runtime, '/srv/app');
      expect(server.framesOf('session.cwd.set'), isEmpty);
      final first = server.framesOf('session.mutate');
      expect(first, hasLength(1));
      final params = Map<String, dynamic>.from(first.single['params'] as Map)
        ..remove('profile');
      expect(params['request_id'], isA<String>());
      expect(params..remove('request_id'), {
        'session_id': 's',
        'expected_revision': 11,
        'expected_generation': 3,
        'operation': 'workspace',
        'payload': {'cwd': '/srv/app'},
      });
      expect(server.workspace, '/srv/app');
      // The committed revision is adopted: a second move is not refused.
      await gateway.setSessionWorkingDirectory(runtime, '/srv/other');
      expect(server.workspace, '/srv/other');
      final second = server.framesOf('session.mutate').last['params'] as Map;
      expect(second['expected_revision'], 12);
      expect(second['request_id'], isNot(params['request_id']));
      // Projects were never marked unsupported.
      final trees = server.framesOf('projects.tree').length;
      await (gateway as HermesDesktopControlGateway).projectTree();
      expect(server.framesOf('projects.tree').length, trees + 1);
    }),
  );

  test(
    'F1-6: a move refused mid-turn is busy and names no stale fence',
    () => withServer((server) async {
      final chat = await _attach(server);
      final gateway =
          chat.desktopControlGateway! as HermesSessionWorkspaceGateway;
      server.running = true;
      await expectLater(
        gateway.setSessionWorkingDirectory(
          chat.desktopRuntimeSessionId!,
          '/srv/app',
        ),
        throwsA(
          isA<DesktopControlFailure>().having((f) => f.code, 'code', 4009),
        ),
      );
      expect(server.workspace, isNull);
    }),
  );

  test(
    'F1-3: an admission_conflict that names no request_id is not a delivery',
    () => withServer((server) async {
      final lifecycle = LocalConversationCleanupFence.beginLifecycle(
        connectionId: 'c',
        profile: 'default',
        sessionId: 's',
      );
      expect(LocalConversationCleanupFence.rehydrate(lifecycle), isTrue);
      final chat = await _attach(server, lifecycle: lifecycle);
      final outbox = TurnOutboxStore(lifecycle: lifecycle);
      server.afterReply = (f, result) {
        if (f['method'] != 'prompt.submit' || result == null) return;
        Timer.run(() {
          server.startTurn(admission: result['admission_id'] as String);
          server.completeTurn(text: 'answer A');
        });
      };
      final turn = _prepared('A', 'turn-a');
      await outbox.save(turn);
      expect(
        await chat.send(
          fullText: 'A',
          model: 'm',
          history: const [],
          profile: 'default',
          delivery: ActiveTurnDelivery(prepared: turn, store: outbox),
        ),
        isTrue,
      );
      await _until(() => !chat.isStreaming, what: 'A done');
      server.afterReply = null;
      server.admissionConflictField = null;
      final edited = _prepared('A edited', 'turn-a');
      await outbox.save(edited);
      await chat.send(
        fullText: 'A edited',
        model: 'm',
        history: const [],
        profile: 'default',
        delivery: ActiveTurnDelivery(prepared: edited, store: outbox),
      );
      await _until(() => !chat.isStreaming, what: 'conflict settled');
      await _settle();
      expect(chat.state, ChatPipelineState.failed);
    }),
  );
}
