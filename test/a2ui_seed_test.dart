// SPDX-License-Identifier: GPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 Hermes Console contributors
//
// A2UI prototype: with FeatureFlags.a2uiCards on, a new session is created
// with the A2UI instruction as a hidden system row (`session.create`
// `messages`, `tui_gateway/session_history.py` `_coerce_seed_history`). Off,
// nothing is seeded. A session authority's create has a closed key set and
// takes no rows: nothing is sent there, and the chat is still created. The
// hidden row never reaches the chat.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/config/feature_flags.dart';
import 'package:hermes_android/core/config/flavor.dart';
import 'package:hermes_android/core/models/desktop_session_config.dart';
import 'package:hermes_android/core/services/a2ui_seed.dart';
import 'package:hermes_android/core/services/active_chat_service.dart'
    show normalizeTranscriptMessageForDisplay;
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';
import 'package:hermes_android/core/widgets/chat/a2ui/console_a2ui_catalog.dart';

import 'support/canonical_authority_server.dart';
import 'support/rpc_frame_helpers.dart';

class _TicketDashboardClient extends DashboardClient {
  _TicketDashboardClient()
    : super(host: '127.0.0.1', port: 1, manualToken: 'unused');

  @override
  Future<DashboardWebSocketAuth> webSocketAuth() async =>
      const DashboardWebSocketAuth(
        queryName: 'ticket',
        credential: 'ticket-a2ui-seed',
      );
}

TuiGatewayClient _clientFor(int port) => TuiGatewayClient(
  SavedConnection(
    id: 'conn-a2ui-seed',
    label: 'A2UI seed',
    host: '127.0.0.1',
    port: 8642,
    apiKey: 'gateway-key',
    dashboardUrl: 'http://127.0.0.1:$port',
  ),
  dashboard: _TicketDashboardClient(),
);

/// A standalone (legacy) gateway: no `session_authority` in its ready
/// event. Records the params of every `session.create`.
Future<(HttpServer, List<Map<String, dynamic>>)> _legacyServer() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final creates = <Map<String, dynamic>>[];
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
      if (method == 'session.create') {
        creates.add(frame['params'] as Map<String, dynamic>);
      }
      final result = switch (method) {
        'gateway.capabilities' => {'per_session_exclusive_submit': true},
        'session.create' => {
          'session_id': 'runtime-a2ui',
          'stored_session_id': 'stored-a2ui',
        },
        _ => <String, dynamic>{},
      };
      socket.add(
        jsonEncode({'jsonrpc': '2.0', 'id': frame['id'], 'result': result}),
      );
    }
  });
  return (server, creates);
}

const _history = <Map<String, dynamic>>[
  {'role': 'user', 'content': 'hola'},
  {'role': 'assistant', 'content': 'buenas'},
];

// A user row, never a system one: Hermes puts its own system prompt before
// the history and the Anthropic converter keeps only the LAST system message
// (agent/anthropic_message_convert.py), so a seeded system row would replace
// Hermes's prompt.
const _seedRow = {
  'role': 'user',
  'content': kA2uiSeedInstruction,
  'display_kind': 'hidden',
};

// The hidden assistant acknowledgement after it. Without it, Hermes's
// repair_message_sequence (session_rules/turns.py) merges the hidden user
// seed into the next user row, drops `hidden` and stores the merge: the
// instruction would show in the user's first bubble. Measured with the real
// repair: artifacts/console-a2ui/convertidor/check_seed_repair.py.
const _ackRow = {
  'role': 'assistant',
  'content': kA2uiSeedAcknowledgement,
  'display_kind': 'hidden',
};

void main() {
  tearDown(() => FeatureFlags.instance.a2uiCards = kA2uiCardsBuildEnabled);

  test('the instruction names Console\'s catalog and its one component', () {
    expect(kA2uiSeedInstruction, contains(kConsoleA2uiCatalogId));
    expect(kA2uiSeedInstruction, contains('NoticiaCard'));
    expect(kA2uiSeedInstruction, contains('```a2ui'));
    // Never asks the user for skills or plugins.
    expect(kA2uiSeedInstruction.toLowerCase(), isNot(contains('skill')));
    expect(kA2uiSeedInstruction.toLowerCase(), isNot(contains('plugin')));
  });

  group('legacy session.create', () {
    for (final configured in [false, true]) {
      final label = configured ? 'configured' : 'plain';

      Future<List<Map<String, dynamic>>> create() async {
        final (server, creates) = await _legacyServer();
        addTearDown(server.close);
        final client = _clientFor(server.port);
        addTearDown(client.close);
        if (configured) {
          await client.createForFirstSubmitConfigured(
            profile: 'research',
            seedMessages: _history,
            config: const DesktopSessionCreateConfig(),
          );
        } else {
          await client.createForFirstSubmit(
            profile: 'research',
            seedMessages: _history,
          );
        }
        return creates;
      }

      test('flag off: the rows are exactly the chat\'s ($label)', () async {
        final creates = await create();
        expect(creates, hasLength(1));
        expect(creates.single['messages'], _history);
      });

      test('flag on: the hidden instruction goes first ($label)', () async {
        FeatureFlags.instance.a2uiCards = true;
        final creates = await create();
        expect(creates, hasLength(1));
        final messages = creates.single['messages'] as List;
        final seed = messages.first as Map;
        expect(seed['role'], 'user');
        expect(seed['display_kind'], 'hidden');
        expect(seed['content'], kA2uiSeedInstruction);
        expect(seed.keys.toSet(), {'role', 'content', 'display_kind'});
        // The chat's rows start with a user row: the acknowledgement keeps
        // the seed from merging into it.
        expect(messages, [_seedRow, _ackRow, ..._history]);
        expect(
          messages.where((m) => (m as Map)['role'] == 'system'),
          isEmpty,
        );
      });
    }

    test('flag on, a chat with no rows still gets the seed', () async {
      FeatureFlags.instance.a2uiCards = true;
      final (server, creates) = await _legacyServer();
      addTearDown(server.close);
      final client = _clientFor(server.port);
      addTearDown(client.close);
      await client.createForFirstSubmitConfigured(
        profile: 'research',
        config: const DesktopSessionCreateConfig(),
      );
      // The first prompt comes next: acknowledged, so it is not merged.
      expect(creates.single['messages'], [_seedRow, _ackRow]);
    });

    test('flag on, rows that open with a reply get no acknowledgement', () {
      // A hidden acknowledgement before a real reply would be merged with it
      // and hide it; the seed is already followed by an assistant row.
      FeatureFlags.instance.a2uiCards = true;
      const rows = [
        {'role': 'assistant', 'content': 'respuesta'},
        {'role': 'user', 'content': 'hola'},
      ];
      expect(withA2uiSeed(rows), [_seedRow, ...rows]);
    });

    test('rows always alternate after the seed', () {
      FeatureFlags.instance.a2uiCards = true;
      for (final rows in <List<Map<String, dynamic>>>[
        const [],
        _history,
        const [
          {'role': 'assistant', 'content': 'a'},
        ],
      ]) {
        final seeded = withA2uiSeed(rows);
        for (var i = 0; i + 1 < seeded.length; i++) {
          expect(
            seeded[i]['role'],
            isNot(seeded[i + 1]['role']),
            reason: '$rows',
          );
        }
      }
    });
  });

  test('a session authority: no rows are sent and the chat is created', () async {
    FeatureFlags.instance.a2uiCards = true;
    final server = await CanonicalAuthorityServer.start();
    addTearDown(server.close);
    final client = _clientFor(server.server.port);
    addTearDown(client.close);
    final snapshot = await client.createForFirstSubmitConfigured(
      profile: 'research',
      config: const DesktopSessionCreateConfig(),
    );
    expect(snapshot, isNotNull);
    final creates = server.framesOf('session.create');
    expect(creates, hasLength(1));
    expect((creates.single['params'] as Map).containsKey('messages'), isFalse);
    expect(server.unmodelled, isEmpty);
  });

  test('the hidden seed row never reaches the chat', () {
    // A user row is painted unless it is hidden: the hidden kind is what
    // keeps the seed out of the chat.
    expect(normalizeTranscriptMessageForDisplay(Map.of(_seedRow)), isNull);
    expect(normalizeTranscriptMessageForDisplay(Map.of(_ackRow)), isNull);
    expect(
      normalizeTranscriptMessageForDisplay({
        'role': 'user',
        'content': kA2uiSeedInstruction,
      }),
      isNotNull,
    );
  });
}
