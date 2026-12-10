import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/bots/state/bot_birth.dart';
import 'package:hermes_android/core/models/desktop_session_config.dart';
import 'package:hermes_android/core/models/desktop_session_snapshot.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';

import 'support/bot_intro_fake.dart';
import 'support/canonical_authority_server.dart';
import 'support/rpc_frame_helpers.dart';

const _intro = 'Hey, tell me about yourself!';

class _TicketDashboardClient extends DashboardClient {
  _TicketDashboardClient()
    : super(host: '127.0.0.1', port: 1, manualToken: 'unused');

  @override
  Future<DashboardWebSocketAuth> webSocketAuth() async =>
      const DashboardWebSocketAuth(
        queryName: 'ticket',
        credential: 'ticket-bot-intro',
      );
}

/// Create and send through the real client; the rest is not part of the
/// authority double.
class _CanonicalSends extends FakeBotIntro {
  _CanonicalSends(this.client);

  final TuiGatewayClient client;

  @override
  Future<DesktopSessionSnapshot> createForFirstSubmitConfigured({
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    required DesktopSessionCreateConfig config,
  }) => client.createForFirstSubmitConfigured(profile: profile, config: config);

  @override
  Future<void> submitPrompt(String runtimeSessionId, String text) =>
      client.submitPrompt(runtimeSessionId, text);
}

TuiGatewayClient _clientFor(int port) => TuiGatewayClient(
  SavedConnection(
    id: 'conn-bot-intro',
    label: 'Bot intro',
    host: '127.0.0.1',
    port: 8642,
    apiKey: 'gateway-key',
    dashboardUrl: 'http://127.0.0.1:$port',
  ),
  dashboard: _TicketDashboardClient(),
);

Future<String?> _introduce(FakeBotIntro gateway, {bool kickoff = true}) =>
    introduceNewBot(
      gateway,
      profile: 'research',
      kickoff: kickoff,
      intro: _intro,
      openAfter: const Duration(milliseconds: 50),
    );

const _create = 'create research Bot Chat hidden=true follow=true';

void main() {
  test('a new bot gets one titled Bot Chat and one intro', () async {
    final gateway = FakeBotIntro();
    expect(await _introduce(gateway), 'stored-born');
    expect(gateway.calls, [
      'lookup research',
      _create,
      'title runtime-born Bot Chat',
      'submit runtime-born $_intro',
    ]);
  });

  test('an existing Bot Chat is adopted without creating or sending', () async {
    final gateway = FakeBotIntro()..existing = 'already-there';
    expect(await _introduce(gateway), isNull);
    expect(gateway.calls, ['lookup research']);
  });

  test('a failed registry lookup creates and sends nothing', () async {
    final gateway = FakeBotIntro()..lookupError = TimeoutException('lookup');
    expect(await _introduce(gateway), isNull);
    expect(gateway.calls, ['lookup research']);
  });

  test('a failed create sends nothing', () async {
    final gateway = FakeBotIntro()..createError = StateError('create');
    expect(await _introduce(gateway), isNull);
    expect(gateway.calls, ['lookup research', _create]);
  });

  test('a title already in use adopts the other chat, without intro', () async {
    final gateway = FakeBotIntro()
      ..titleError = const TuiGatewayRpcError(
        'session.title',
        "Title 'Bot Chat' is already in use by session other",
        code: 4022,
      )
      ..winner = 'winner';
    expect(await _introduce(gateway), isNull);
    expect(gateway.calls, [
      'lookup research',
      _create,
      'title runtime-born Bot Chat',
      'lookup research',
    ]);
  });

  test('without a model the chat is made and nothing is sent', () async {
    final gateway = FakeBotIntro();
    expect(await _introduce(gateway, kickoff: false), 'stored-born');
    expect(gateway.submits, isEmpty);
  });

  // Desktop's compat persistence: an old gateway prunes an empty session.
  for (final kickoff in [true, false]) {
    test('an unwritten title sends the intro that keeps the chat '
        '(kickoff: $kickoff)', () async {
      final gateway = FakeBotIntro()
        ..titleError = const TuiGatewayRpcError(
          'session.title',
          'Method not found',
          code: -32601,
        );
      expect(await _introduce(gateway, kickoff: kickoff), 'stored-born');
      expect(gateway.submits, ['submit runtime-born $_intro']);
    });
  }

  test('a refused intro is not sent again and the chat still opens', () async {
    final gateway = FakeBotIntro()..submitError = TimeoutException('submit');
    expect(await _introduce(gateway), 'stored-born');
    expect(gateway.submits, hasLength(1));
  });

  test('an unanswered intro does not hold the chat back, nor repeat', () async {
    final gateway = FakeBotIntro()..submitGate = Completer<void>();
    expect(await _introduce(gateway), 'stored-born');
    gateway.submitGate!.completeError(StateError('late'));
    await pumpEventQueue();
    expect(gateway.submits, hasLength(1));
  });

  test('an untitled chat whose intro failed is not opened by id', () async {
    final gateway = FakeBotIntro()
      ..titleError = StateError('title')
      ..submitError = StateError('submit');
    expect(await _introduce(gateway), isNull);
    expect(gateway.submits, hasLength(1));
  });

  test('only an explicit ok:false means the bot needs a model', () async {
    expect(
      await newBotNeedsModel(FakeBotIntro()..needsModel = true, 'research'),
      isTrue,
    );
    expect(await newBotNeedsModel(FakeBotIntro(), 'research'), isFalse);
    expect(
      await newBotNeedsModel(
        FakeBotIntro()..checkError = StateError('old gateway'),
        'research',
      ),
      isFalse,
    );
  });

  for (final ok in [true, false]) {
    test('on the wire: the readiness probe and Desktop\'s frames '
        '(ok: $ok)', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final frames = <(String, Map<String, dynamic>)>[];
      server.listen((request) async {
        final socket = await WebSocketTransformer.upgrade(request);
        socket.add(
          jsonEncode({
            'jsonrpc': '2.0',
            'method': 'event',
            'params': {'type': 'gateway.ready', 'payload': <String, dynamic>{}},
          }),
        );
        await for (final raw in socket) {
          final frame = jsonDecode(raw as String) as Map<String, dynamic>;
          if (isClientCapabilitiesFrame(frame)) {
            socket.add(jsonEncode(clientCapabilitiesResponse(frame)));
            continue;
          }
          final method = frame['method'] as String;
          if (method != 'gateway.capabilities') {
            frames.add((method, frame['params'] as Map<String, dynamic>));
          }
          final result = switch (method) {
            'gateway.capabilities' => {'per_session_exclusive_submit': true},
            'setup.runtime_check' => {'ok': ok},
            'session.list' => {'sessions': <Object>[]},
            'session.create' => {
              'session_id': 'runtime-bot',
              'stored_session_id': 'stored-bot',
            },
            'session.title' => {'title': 'Bot Chat', 'pending': false},
            'prompt.submit' => {'status': 'streaming'},
            _ => <String, dynamic>{},
          };
          socket.add(
            jsonEncode({'jsonrpc': '2.0', 'id': frame['id'], 'result': result}),
          );
        }
      });
      final client = _clientFor(server.port);
      addTearDown(client.close);

      final needsModel = await newBotNeedsModel(client, 'research');
      final opened = await introduceNewBot(
        client,
        profile: 'research',
        kickoff: !needsModel,
        intro: _intro,
      );

      expect(needsModel, !ok);
      expect(opened, 'stored-bot');
      expect(
        [for (final frame in frames) frame.$1],
        [
          'setup.runtime_check',
          'session.list',
          'session.create',
          'session.title',
          if (ok) 'prompt.submit',
        ],
      );
      expect(frames[0].$2, {'profile': 'research'});
      expect(frames[1].$2, {
        'title': 'Bot Chat',
        'include_hidden': true,
        'profile': 'research',
      });
      expect(frames[2].$2, {
        'source': 'desktop',
        'profile': 'research',
        'title': 'Bot Chat',
        'hidden': true,
        'follow_profile_config': true,
        'close_on_disconnect': false,
      });
      expect(frames[3].$2, {'session_id': 'runtime-bot', 'title': 'Bot Chat'});
      if (ok) {
        expect(frames[4].$2, {'session_id': 'runtime-bot', 'text': _intro});
      }
    });
  }

  for (final lost in [false, true]) {
    test('on a session authority the intro is admitted once'
        '${lost ? ', and a lost answer is not sent again' : ''}', () async {
      final server = await CanonicalAuthorityServer.start();
      addTearDown(server.close);
      var drop = lost;
      server.loseReply = (frame) {
        if (!drop || frame['method'] != 'prompt.submit') return false;
        drop = false;
        return true;
      };
      final client = _clientFor(server.server.port);
      addTearDown(client.close);

      expect(await _introduce(_CanonicalSends(client)), isNotNull);
      // Long enough for a reconnect to replay anything it kept.
      await client.connect();
      await Future<void>.delayed(const Duration(seconds: 2));

      expect(server.framesOf('session.create'), hasLength(1));
      final submits = server.framesOf('prompt.submit');
      expect(submits, hasLength(1));
      expect((submits.single['params'] as Map)['text'], _intro);
      expect(server.unmodelled, isEmpty);
    });
  }
}
