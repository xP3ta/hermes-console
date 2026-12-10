// SPDX-License-Identifier: MIT
//
// A chat following another surface's running turn (attached with
// `session.activate`, not submitted here) loses its socket mid-turn on a
// legacy (non-migrated) Hermes. The reconnect resumes the session on the new
// socket, which 0.23.4 attaches alongside the others
// (tui_gateway/methods_session.py:766-783 `_resume_reuse_live_locked` ->
// session_registry.py:795-802 -> session_lifecycle.py:961-978
// `_rebind_live_transport`), and Desktop re-resumes the open chat on every
// reconnect whoever runs the turn (apps/desktop/src/app/session/hooks/
// use-route-resume.ts:200-205). The chat must follow the turn again: the
// next live delta paints and it is no longer «connecting», and the end shows
// the final once, with nothing submitted by this client.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/session_deletion.dart';
import 'package:hermes_android/core/services/turn_outbox_store.dart';

import 'support/in_memory_compression_restore_storage.dart';
import 'support/legacy_tui_gateway_server.dart';
import 'support/memory_sealed_files.dart';

class _RealHttp extends HttpOverrides {}

Future<void> _until(
  bool Function() condition, {
  required String what,
  Duration timeout = const Duration(seconds: 10),
  String Function()? dump,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('timed out waiting for $what${dump == null ? '' : ' | ${dump()}'}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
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

  for (final missed in [false, true]) {
    test(
      'a legacy viewer of a running turn follows it again after its socket '
      'drops mid-turn${missed ? ', with the delta written during the drop '
                'painted from the contiguous replay' : ''}',
      () => HttpOverrides.runZoned(() async {
        final server = await LegacyTuiGatewayServer.start();
        addTearDown(server.close);
        server.serveSubmits = false;
        final service = ActiveChatService(
          compressionRestoreStore: testCompressionRestoreStore(),
        );
        addTearDown(service.dispose);
        final chat = service.attach(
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
          sessionProfile: '',
          disableForegroundKeepAlive: true,
        );
        String dump() =>
            'state=${chat.state} streaming=${chat.isStreaming} '
            'bound=${chat.desktopRuntimeSessionId} '
            'content="${chat.assistantContent}" '
            'rpc=${[for (final f in server.frames) '${server.sockets.indexOf(f.$1)}:${f.$2['method']}']}';
        await chat.loadMessages(expectedMessageCount: 3);
        await _until(
          () => chat.desktopRuntimeSessionId != null && chat.isStreaming,
          what: 'following the running turn',
          dump: dump,
        );
        server.emit('message.delta', {'text': 'uno '});
        await _until(
          () => chat.assistantContent.contains('uno'),
          what: 'first delta',
          dump: dump,
        );
        final sockets = server.sockets.length;
        final resumes = server.calls('session.resume').length;
        await server.closeSocket(server.sockets.last);
        // Written while this client has no socket: only the reconnect replay
        // (`session.events.since`, contiguous) carries it. Desktop paints the
        // replayed frames of the session it re-resumes (store/gateway.ts:457
        // pendingSessionReplay; json-rpc-gateway.ts:620-631 when not
        // truncated).
        if (missed) server.emit('message.delta', {'text': 'medio '});
        await _until(
          () =>
              server.sockets.length > sockets &&
              server.calls('session.resume').length > resumes,
          what: 'redial and resume',
          timeout: const Duration(seconds: 45),
          dump: dump,
        );
        await Future<void>.delayed(const Duration(milliseconds: 300));
        server.emit('message.delta', {'text': 'dos'});
        await _until(
          () =>
              chat.assistantContent.contains('dos') &&
              chat.state != ChatPipelineState.connecting,
          what: 'the turn followed again after the reconnect',
          timeout: const Duration(seconds: 15),
          dump: dump,
        );
        if (missed) {
          // Before the turn ends, in order and once.
          expect(chat.assistantContent, 'uno medio dos', reason: dump());
        }
        final reply = missed ? 'uno medio dos' : 'uno dos';
        final endId = server.nextRowId();
        server.rows.add({'id': endId, 'role': 'assistant', 'content': reply});
        server.emit('message.complete', {
          'text': reply,
          'status': 'complete',
          'persisted_turn': {
            'row_ids': [endId],
            'complete': true,
            'user_row_id': 3,
            'user_row_ids': [3],
            'final_assistant_row_id': endId,
          },
        });
        await _until(
          () =>
              !chat.isStreaming &&
              chat.messages
                      .where(
                        (m) =>
                            m['role'] == 'assistant' && m['content'] == reply,
                      )
                      .length ==
                  1,
          what: 'the final once',
          timeout: const Duration(seconds: 15),
          dump: dump,
        );
        // Followed, never run: this client submitted nothing.
        expect(server.calls('prompt.submit'), isEmpty, reason: dump());
        // One re-attach for the drop, no resume churn.
        expect(
          server.calls('session.resume').length - resumes,
          1,
          reason: dump(),
        );
      }, createHttpClient: _RealHttp().createHttpClient),
      timeout: const Timeout(Duration(seconds: 120)),
    );
  }
}
