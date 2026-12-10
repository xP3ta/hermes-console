// M4 (official49-reconnect.md): a reconnect replay the server reports
// `truncated` is skipped as Desktop does (json-rpc-gateway.ts:620-631,
// 709-719), and the commit says so, so the client can ask the chat to read
// the missed window from history. A contiguous replay says nothing.
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/json_rpc_wire.dart';
import 'package:hermes_android/core/services/replay_batch_proof.dart';
import 'package:hermes_android/core/services/replay_coordinator.dart';

ReplayCoordinator _seen(Object channel) {
  final coordinator = ReplayCoordinator();
  for (var seq = 1; seq <= 4; seq++) {
    expect(
      coordinator.acceptLive(
        SessionGatewayEvent('message.delta', 'runtime-1', seq, const {}),
      ),
      ReplayLiveDisposition.dispatch,
    );
  }
  coordinator.beginReconnect(generation: 1, channel: channel, epoch: 'e');
  return coordinator;
}

void main() {
  test('truncated: committed with the window skipped and marked', () {
    final channel = Object();
    final coordinator = _seen(channel);
    final decision = coordinator.validateReplay('runtime-1', {
      'epoch': 'e',
      'truncated': true,
      'events': const <Object>[],
      'latest_seq': 9,
    });
    expect(decision, isA<ReplayBatchCommit>());
    final commit = decision as ReplayBatchCommit;
    expect(commit.skippedWindow, isTrue);
    expect(commit.replay, isEmpty);
    expect(commit.newWatermark, 9);
    expect(coordinator.isQuarantined('runtime-1'), isFalse);
  });

  test('contiguous: committed, nothing skipped', () {
    final channel = Object();
    final coordinator = _seen(channel);
    final decision = coordinator.validateReplay('runtime-1', {
      'epoch': 'e',
      'truncated': false,
      'events': [
        {
          'type': 'message.delta',
          'session_id': 'runtime-1',
          'seq': 5,
          'payload': {'text': 'x'},
        },
      ],
      'latest_seq': 5,
    });
    expect(decision, isA<ReplayBatchCommit>());
    expect((decision as ReplayBatchCommit).skippedWindow, isFalse);
  });

  test('snapshot_required is not this path (keeps its own handling)', () {
    final channel = Object();
    final coordinator = _seen(channel);
    final decision = coordinator.validateReplay('runtime-1', {
      'epoch': 'e',
      'truncated': true,
      'snapshot_required': true,
      'events': const <Object>[],
      'latest_seq': 9,
    });
    expect(
      decision is ReplayBatchCommit && decision.skippedWindow,
      isFalse,
    );
  });
}
