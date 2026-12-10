// Wire of the three room methods 1.5.0 adds (Hermes Agent 0.23.4 contract):
// `groups.context`, `groups.continue` and `groups.discard`. Each is sent on
// the captured group lease, with exactly the contract's parameter names, and
// the room is read back with `groups.state` on that same lease.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/hosted_group_context.dart';
import 'package:hermes_android/core/models/hosted_groups.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';

import 'support/contract/gateway_contract.dart';
import 'support/rpc_frame_helpers.dart';

class _TicketDashboardClient extends DashboardClient {
  _TicketDashboardClient()
    : super(host: '127.0.0.1', port: 1, manualToken: 'unused');

  @override
  Future<DashboardWebSocketAuth> webSocketAuth() async =>
      const DashboardWebSocketAuth(
        queryName: 'ticket',
        credential: 'ticket-qa',
      );
}

const _baseMethods = [
  'groups.capabilities',
  'groups.list',
  'groups.state',
  'groups.log',
  'groups.send',
  'groups.stop',
  'groups.retry',
  'groups.approve',
  'groups.context',
  'groups.continue',
];

Map<String, Object?> _capabilities({
  List<String> methods = _baseMethods,
  bool driver = true,
  Object? seatable,
}) => {
  'protocol_version': 2,
  'driver': driver,
  'persistent_process': false,
  'authority_gateway_id': 'fixture-gateway',
  'room_link': {'enabled': false, 'reason': 'fixture'},
  'features': const ['authority_epoch'],
  'methods': methods,
  'max_log_limit': 500,
  'seatable_profiles': ?seatable,
};

Map<String, dynamic> _room(String roomId) => {
  'room_id': roomId,
  'name': 'Team',
  'members': [
    {
      'member_id': 'm1',
      'profile': 'research',
      'handle': 'research',
      'target': {'kind': 'local', 'profile': 'research'},
    },
    {
      'member_id': 'm2',
      'profile': 'coder',
      'handle': 'coder',
      'target': {'kind': 'local', 'profile': 'coder'},
    },
  ],
  'authority_gateway_id': 'fixture-gateway',
  'authority_epoch': 1,
  'revision': 3,
  'created_at': 1.0,
  'updated_at': 2.0,
  'latest_seq': 4,
  'idempotent': false,
};

typedef _Answer = Object? Function(String method, Map<String, dynamic> params);

final class _Harness {
  final HttpServer server;
  final TuiGatewayClient client;
  final List<({String method, Map<String, dynamic> params, int socket})> calls;
  final int generation;

  _Harness._(this.server, this.client, this.calls, this.generation);

  /// [answer] returns the `result`; [closeAfter] closes the socket right
  /// after answering that method.
  static Future<_Harness> start(
    _Answer answer, {
    Map<String, Object?>? capabilities,
    String? closeAfter,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final calls = <({String method, Map<String, dynamic> params, int socket})>[];
    var sockets = 0;
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      final socketNumber = ++sockets;
      socket.add(
        jsonEncode({
          'jsonrpc': '2.0',
          'method': 'event',
          'params': {
            'type': 'gateway.ready',
            'payload': {'replay_epoch': 'context-wire-$socketNumber'},
          },
        }),
      );
      socket.listen((raw) {
        final rpc = Map<String, dynamic>.from(jsonDecode(raw as String) as Map);
        final method = rpc['method'] as String;
        if (method == 'gateway.ping') return;
        if (isClientCapabilitiesFrame(rpc)) {
          socket.add(jsonEncode(clientCapabilitiesResponse(rpc)));
          return;
        }
        final params = Map<String, dynamic>.from(rpc['params'] as Map? ?? {});
        calls.add((method: method, params: params, socket: socketNumber));
        final result = method == 'groups.capabilities'
            ? (capabilities ?? _capabilities())
            : answer(method, params);
        socket.add(
          jsonEncode({'jsonrpc': '2.0', 'id': rpc['id'], 'result': result}),
        );
        if (method == closeAfter) unawaited(socket.close());
      });
    });
    final client = TuiGatewayClient(
      SavedConnection(
        id: 'context-wire',
        label: 'Context wire',
        host: '127.0.0.1',
        port: 8642,
        dashboardUrl: 'http://127.0.0.1:${server.port}',
        apiKey: String.fromCharCodes(const [113, 97]),
      ),
      dashboard: _TicketDashboardClient(),
    );
    final caps = await client.groupCapabilities();
    return _Harness._(server, client, calls, caps.generation);
  }

  List<String> get methods => [for (final call in calls) call.method];

  Map<String, dynamic> paramsOf(String method) =>
      calls.lastWhere((call) => call.method == method).params;

  Future<void> close() async {
    await client.close();
    await server.close(force: true);
  }
}

/// Every key Console sends is one the contract declares for [schema]
/// (`additionalProperties: false` on the server), and every required key is
/// there.
void _expectContractParams(String schema, Map<String, dynamic> params) {
  final definition = GatewayContract.load().schemaNamed(schema);
  final allowed = (definition['properties'] as Map).keys.toSet();
  final required = (definition['required'] as List).cast<String>().toSet();
  expect(definition['additionalProperties'], isFalse, reason: schema);
  expect(params.keys.toSet().difference(allowed), isEmpty, reason: schema);
  expect(required.difference(params.keys.toSet()), isEmpty, reason: schema);
}

void main() {
  group('the 0.23.4 contract defines the three methods', () {
    final contract = GatewayContract.load();
    for (final method in const [
      'groups.context',
      'groups.continue',
      'groups.discard',
    ]) {
      test(method, () => expect(contract.methodNames, contains(method)));
    }
    test('GroupMethod maps them and keeps retry and promote retired', () {
      expect(GroupMethod.official('groups.context'), GroupMethod.context);
      expect(
        GroupMethod.official('groups.continue'),
        GroupMethod.continueDiscussion,
      );
      expect(GroupMethod.official('groups.discard'), GroupMethod.discard);
      expect(GroupMethod.official('groups.retry'), isNull);
      expect(GroupMethod.official('groups.promote'), isNull);
    });
  });

  group('groups.context', () {
    test('sends the contract keys on the lease and returns the readback '
        'context, not the echo', () async {
      final harness = await _Harness.start((method, params) {
        return switch (method) {
          // The echo claims other settings: Console must not trust it.
          'groups.context' => {
            'context': {'purpose': 'echo', 'notes': 'echo'},
            'event': {'room_id': 'room-1'},
          },
          'groups.state' => {
            'room': _room('room-1'),
            'context': {
              'purpose': 'Ship 1.5.0',
              'notes': 'Use the plan',
              'routing': 'lead',
              'lead_member_id': 'm1',
            },
            'change_events': true,
          },
          _ => throw StateError('unexpected $method'),
        };
      });
      addTearDown(harness.close);

      final read = await harness.client.setGroupContext(
        roomId: 'room-1',
        eventId: 'ctx-event-1',
        purpose: '  Ship   1.5.0 ',
        notes: 'Use the plan',
        routing: RoomRouting.lead,
        leadMemberId: 'm1',
        generation: harness.generation,
      );

      expect(harness.methods, [
        'groups.capabilities',
        'groups.context',
        'groups.state',
      ]);
      expect(
        harness.calls.map((call) => call.socket).toSet(),
        hasLength(1),
        reason: 'mutation and readback ride one socket',
      );
      final params = harness.paramsOf('groups.context');
      expect(params, {
        'room_id': 'room-1',
        'event_id': 'ctx-event-1',
        'purpose': '  Ship   1.5.0 ',
        'notes': 'Use the plan',
        'routing': 'lead',
        'lead_member_id': 'm1',
      });
      _expectContractParams('GroupsContextParams', params);
      expect(read.context?.purpose, 'Ship 1.5.0');
      expect(read.context?.routing, RoomRouting.lead);
      expect(read.context?.leadMemberId, 'm1');
      expect(read.changeEvents, isTrue);
      expect(read.room.roomId, 'room-1');
    });

    test('without routing sends neither routing nor lead', () async {
      final harness = await _Harness.start(
        (method, _) => method == 'groups.state'
            ? {'room': _room('room-1')}
            : <String, dynamic>{},
      );
      addTearDown(harness.close);

      final read = await harness.client.setGroupContext(
        roomId: 'room-1',
        eventId: 'ctx-event-2',
        purpose: '',
        notes: '',
        generation: harness.generation,
      );

      final params = harness.paramsOf('groups.context');
      expect(params.keys, unorderedEquals(['room_id', 'event_id', 'purpose', 'notes']));
      _expectContractParams('GroupsContextParams', params);
      // An older room state without `context` is "no settings", not empty.
      expect(read.context, isNull);
    });

    test('over the server limits nothing is sent', () async {
      final harness = await _Harness.start(
        (method, _) => method == 'groups.state'
            ? {'room': _room('room-1')}
            : <String, dynamic>{},
      );
      addTearDown(harness.close);

      Future<void> attempt({
        String purpose = '',
        String notes = '',
        RoomRouting? routing,
        String? lead,
      }) => harness.client.setGroupContext(
        roomId: 'room-1',
        eventId: 'ctx-limit',
        purpose: purpose,
        notes: notes,
        routing: routing,
        leadMemberId: lead,
        generation: harness.generation,
      );

      // 501 code points (an astral emoji is one code point, two UTF-16 units).
      await expectLater(attempt(purpose: '😀' * 501), throwsFormatException);
      await expectLater(attempt(notes: 'é' * 2049), throwsFormatException);
      await expectLater(
        attempt(routing: RoomRouting.lead),
        throwsFormatException,
      );
      expect(harness.methods, ['groups.capabilities']);

      // At the limits exactly: whitespace collapses, notes trim.
      await attempt(purpose: '${'😀' * 500}   ', notes: ' ${'é' * 2048} ');
      expect(harness.methods.last, 'groups.state');
    });

    test('a socket that closes after the write is a lost connection, '
        'never a projected readback', () async {
      final harness = await _Harness.start(
        (method, _) => method == 'groups.state'
            ? {'room': _room('room-1')}
            : <String, dynamic>{},
        closeAfter: 'groups.context',
      );
      addTearDown(harness.close);

      await expectLater(
        harness.client.setGroupContext(
          roomId: 'room-1',
          eventId: 'ctx-event-3',
          purpose: 'p',
          notes: 'n',
          generation: harness.generation,
        ),
        throwsA(
          isA<TuiGatewayRpcError>().having(
            (error) => error.failureKind,
            'failureKind',
            TuiGatewayRpcFailureKind.connectionLost,
          ),
        ),
      );
      expect(harness.methods, isNot(contains('groups.state')));
    });

    test('a gateway that does not list it is never asked', () async {
      final harness = await _Harness.start(
        (_, _) => <String, dynamic>{},
        capabilities: _capabilities(
          methods: [
            for (final m in _baseMethods)
              if (m != 'groups.context') m,
          ],
        ),
      );
      addTearDown(harness.close);

      await expectLater(
        harness.client.setGroupContext(
          roomId: 'room-1',
          eventId: 'ctx-event-4',
          purpose: '',
          notes: '',
          generation: harness.generation,
        ),
        throwsA(
          isA<TuiGatewayRpcError>().having((e) => e.code, 'code', -32601),
        ),
      );
      expect(harness.methods, ['groups.capabilities']);
    });
  });

  group('groups.continue', () {
    test('names the paused discussion and reads the room back', () async {
      final harness = await _Harness.start(
        (method, _) => switch (method) {
          'groups.continue' => {
            'continued': true,
            'event': {'room_id': 'room-1'},
          },
          'groups.state' => {'room': _room('room-1')},
          _ => throw StateError('unexpected $method'),
        },
      );
      addTearDown(harness.close);

      await harness.client.continueGroupDiscussion(
        roomId: 'room-1',
        discussionEventId: 'evt-user-7',
        generation: harness.generation,
      );

      expect(harness.methods.skip(1), ['groups.continue', 'groups.state']);
      final params = harness.paramsOf('groups.continue');
      expect(params, {
        'room_id': 'room-1',
        'discussion_event_id': 'evt-user-7',
      });
      _expectContractParams('GroupsContinueParams', params);
    });

    test('a driver that is not running offers no Continue', () async {
      final harness = await _Harness.start(
        (_, _) => <String, dynamic>{},
        capabilities: _capabilities(driver: false),
      );
      addTearDown(harness.close);
      final caps = await harness.client.groupCapabilities();
      expect(caps.supports(GroupMethod.continueDiscussion), isFalse);
      expect(caps.supports(GroupMethod.context), isFalse);
    });
  });

  group('groups.discard', () {
    const attempt = RoomDiscardAction(
      taskId: 'task-9',
      memberId: 'm2',
      executionGeneration: 3,
    );

    test('absent from capabilities: not available and nothing sent', () async {
      final harness = await _Harness.start((_, _) => <String, dynamic>{});
      addTearDown(harness.close);

      final caps = await harness.client.groupCapabilities();
      expect(caps.supports(GroupMethod.discard), isFalse);
      await expectLater(
        harness.client.discardGroupTask(
          roomId: 'room-1',
          attempt: attempt,
          generation: harness.generation,
        ),
        throwsA(
          isA<TuiGatewayRpcError>().having((e) => e.code, 'code', -32601),
        ),
      );
      expect(harness.methods.where((m) => m == 'groups.discard'), isEmpty);
    });

    test('listed: sends the exact attempt and reads the room back', () async {
      final harness = await _Harness.start(
        (method, _) => switch (method) {
          'groups.discard' => {
            'discarded': true,
            'task': {'room_id': 'room-1', 'task_id': 'task-9'},
          },
          'groups.state' => {'room': _room('room-1')},
          _ => throw StateError('unexpected $method'),
        },
        capabilities: _capabilities(
          methods: [..._baseMethods, 'groups.discard'],
        ),
      );
      addTearDown(harness.close);

      await harness.client.discardGroupTask(
        roomId: 'room-1',
        attempt: attempt,
        generation: harness.generation,
      );

      expect(harness.methods.skip(1), ['groups.discard', 'groups.state']);
      final params = harness.paramsOf('groups.discard');
      expect(params, {
        'room_id': 'room-1',
        'member_id': 'm2',
        'task_id': 'task-9',
        'execution_generation': 3,
      });
      _expectContractParams('GroupsDiscardParams', params);
    });
  });

  group('pending actions name the exact attempt', () {
    test('discard rows need member and generation; retry rows keep them', () {
      final status = RoomDriverStatus.tryParse({
        'running': true,
        'working': false,
        'blocked': true,
        'counts': const <String, int>{},
        'max_rounds': 6,
        'max_continues': 2,
        'routing_modes': ['everyone', 'lead', 'auto'],
        'pending_actions': [
          {
            'kind': 'discard',
            'member_id': 'm2',
            'task_id': 'task-9',
            'execution_generation': 3,
          },
          // No generation: cannot be fenced, dropped.
          {'kind': 'discard', 'member_id': 'm2', 'task_id': 'task-10'},
          {
            'kind': 'retry',
            'member_id': 'm1',
            'task_id': 'task-11',
            'execution_generation': 1,
          },
          // An older gateway's retry row: task only.
          {'kind': 'retry', 'task_id': 'task-12'},
        ],
      })!;

      expect(status.discards, [
        const RoomDiscardAction(
          taskId: 'task-9',
          memberId: 'm2',
          executionGeneration: 3,
        ),
      ]);
      expect(status.discardFor('task-10'), isNull);
      expect(status.retries, [
        const RoomRetryAction(
          taskId: 'task-11',
          memberId: 'm1',
          executionGeneration: 1,
        ),
        const RoomRetryAction(taskId: 'task-12'),
      ]);
      expect(status.maxRounds, 6);
      expect(status.maxContinues, 2);
      expect(status.acceptsRouting('auto'), isTrue);
    });

    test('without routing_modes only everyone and lead are known', () {
      final status = RoomDriverStatus.tryParse({
        'running': true,
        'working': false,
        'blocked': false,
      })!;
      expect(status.maxContinues, isNull);
      expect(status.acceptsRouting('lead'), isTrue);
      expect(status.acceptsRouting('auto'), isFalse);
    });
  });

  group('capabilities: seatable_profiles', () {
    GroupsCapabilities parse(Object? seatable) => GroupsCapabilities.tryParse(
      _capabilities(seatable: seatable),
      connectionId: 'c',
      generation: 1,
    )!;

    test('listed bots only', () {
      final caps = parse(['coder', 'research']);
      expect(caps.seatableProfiles, ['coder', 'research']);
      expect(caps.canSeat('coder'), isTrue);
      expect(caps.canSeat('other'), isFalse);
    });

    test('absent or malformed: every bot may sit', () {
      expect(parse(null).canSeat('anyone'), isTrue);
      final malformed = parse(['coder', 7]);
      expect(malformed.seatableProfiles, isNull);
      expect(malformed.canSeat('anyone'), isTrue);
    });
  });

  group('team settings rules match session_rules/hosted_rooms.py', () {
    test('lead routing needs a seated member', () {
      expect(
        roomContextProblem(
          purpose: '',
          notes: '',
          routing: RoomRouting.lead,
          leadMemberId: 'ghost',
          seatedMemberIds: const ['m1'],
        ),
        RoomContextProblem.leadMissing,
      );
      expect(
        roomContextProblem(
          purpose: '',
          notes: '',
          routing: RoomRouting.lead,
          leadMemberId: 'm1',
          seatedMemberIds: const ['m1'],
        ),
        isNull,
      );
    });

    test('auto only when routing_modes lists it', () {
      expect(
        roomContextProblem(purpose: '', notes: '', routing: RoomRouting.auto),
        RoomContextProblem.routingUnsupported,
      );
      expect(
        roomContextProblem(
          purpose: '',
          notes: '',
          routing: RoomRouting.auto,
          acceptedRoutings: const ['everyone', 'lead', 'auto'],
        ),
        isNull,
      );
    });

    test('unknown keys in a stored context are ignored, unknown routing kept',
        () {
      final context = RoomContext.tryParse({
        'purpose': 'p',
        'notes': 'n',
        'routing': 'x_console_future_enum',
        'x_console_future_field': true,
      })!;
      expect(context.routing, isNull);
      expect(context.routingWire, 'x_console_future_enum');
      expect(RoomContext.tryParse({'purpose': 'p'}), isNull);
    });
  });
}
