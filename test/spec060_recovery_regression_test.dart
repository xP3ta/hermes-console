import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/json_rpc_wire.dart';
import 'package:hermes_android/core/services/recovery_proof.dart';
import 'package:hermes_android/core/services/replay_coordinator.dart';

void main() {
  test('recovery authority rejects anything but the exact channel', () {
    final coordinator = ReplayCoordinator()..quarantine('runtime-a');
    final channel = Object();
    final proof = coordinator.mintRecoveryProof(
      connectionId: 'connection-a',
      durableSessionId: 'durable-a',
      runtimeSessionId: 'runtime-a',
      profile: 'profile-a',
      socketGeneration: 1,
      channel: channel,
      bindGeneration: 2,
      sessionGeneration: 3,
      turnGeneration: 4,
      replayEpoch: 'epoch-a',
      created: false,
      durableIdentityExplicit: true,
      identityAliasesConsistent: true,
      coverage: RecoveryDomain.values.toSet(),
      postSnapshotSequence: 1,
    );

    expect(
      coordinator.commitRecovery(
        proof,
        socketGeneration: 1,
        channel: Object(),
        replayEpoch: 'epoch-a',
      ),
      isFalse,
    );
    expect(coordinator.isQuarantined('runtime-a'), isTrue);
  });

  test('epoch rotation permits a fresh exact-channel recovery attempt', () {
    final coordinator = ReplayCoordinator()..quarantine('runtime-a');
    final oldChannel = Object();
    coordinator.mintRecoveryProof(
      connectionId: 'connection-a',
      durableSessionId: 'durable-a',
      runtimeSessionId: 'runtime-a',
      profile: 'profile-a',
      socketGeneration: 1,
      channel: oldChannel,
      bindGeneration: 2,
      sessionGeneration: 3,
      turnGeneration: 4,
      replayEpoch: 'epoch-a',
      created: false,
      durableIdentityExplicit: true,
      identityAliasesConsistent: true,
      coverage: RecoveryDomain.values.toSet(),
      postSnapshotSequence: 1,
    );

    coordinator.rotateEpoch();
    final newChannel = Object();
    const resumedEvent = SessionGatewayEvent(
      'message.delta',
      'runtime-a',
      2,
      {'text': 'once'},
    );
    expect(
      coordinator.acceptLive(
        resumedEvent,
        socketGeneration: 2,
        channel: newChannel,
        replayEpoch: 'epoch-b',
      ),
      ReplayLiveDisposition.held,
    );
    expect(
      coordinator.acceptLive(
        resumedEvent,
        socketGeneration: 2,
        channel: newChannel,
        replayEpoch: 'epoch-b',
      ),
      ReplayLiveDisposition.ignored,
      reason: 'live/replay overlap must not apply the same event twice',
    );
  });

  test(
    'transport retirement permits a fresh exact-channel recovery attempt',
    () {
      final coordinator = ReplayCoordinator()..quarantine('runtime-a');
      final oldChannel = Object();
      coordinator.mintRecoveryProof(
        connectionId: 'connection-a',
        durableSessionId: 'durable-a',
        runtimeSessionId: 'runtime-a',
        profile: 'profile-a',
        socketGeneration: 1,
        channel: oldChannel,
        bindGeneration: 2,
        sessionGeneration: 3,
        turnGeneration: 4,
        replayEpoch: 'epoch-a',
        created: false,
        durableIdentityExplicit: true,
        identityAliasesConsistent: true,
        coverage: RecoveryDomain.values.toSet(),
        postSnapshotSequence: 1,
      );

      coordinator.retireTransport(generation: 1, channel: oldChannel);
      final newChannel = Object();
      expect(
        coordinator.acceptLive(
          const SessionGatewayEvent('message.delta', 'runtime-a', 2, {}),
          socketGeneration: 2,
          channel: newChannel,
          replayEpoch: 'epoch-b',
        ),
        ReplayLiveDisposition.held,
      );
    },
  );

  test('replay overflow abandonment keeps the global held budget balanced', () {
    // CHAT-02 (82d320fe): 512 held frames per session, 4096 in total.
    expect(ReplayCoordinator.maxHeldEvents, 512);
    expect(ReplayCoordinator.maxTotalHeldEvents, 4096);
    const perRuntime = ReplayCoordinator.maxHeldEvents;
    const total = ReplayCoordinator.maxTotalHeldEvents;
    final coordinator = ReplayCoordinator();
    final replayChannel = Object();
    expect(
      coordinator.acceptLive(
        const SessionGatewayEvent('message.delta', 'stale-runtime', 1, {}),
      ),
      ReplayLiveDisposition.dispatch,
    );
    coordinator.beginReconnect(
      generation: 1,
      channel: replayChannel,
      epoch: 'epoch-a',
    );
    for (var sequence = 2; sequence <= perRuntime + 1; sequence++) {
      expect(
        coordinator.acceptLive(
          SessionGatewayEvent(
            'message.delta',
            'stale-runtime',
            sequence,
            const {},
          ),
          socketGeneration: 1,
          channel: replayChannel,
          replayEpoch: 'epoch-a',
        ),
        ReplayLiveDisposition.held,
      );
    }
    expect(
      coordinator.acceptLive(
        const SessionGatewayEvent(
          'message.delta',
          'stale-runtime',
          perRuntime + 2,
          {},
        ),
        socketGeneration: 1,
        channel: replayChannel,
        replayEpoch: 'epoch-a',
      ),
      ReplayLiveDisposition.quarantined,
    );

    final recoveryChannel = Object();
    final proof = coordinator.mintRecoveryProof(
      connectionId: 'connection-a',
      durableSessionId: 'durable-a',
      runtimeSessionId: 'stale-runtime',
      profile: 'profile-a',
      socketGeneration: 2,
      channel: recoveryChannel,
      bindGeneration: 2,
      sessionGeneration: 3,
      turnGeneration: 4,
      replayEpoch: 'epoch-b',
      created: false,
      durableIdentityExplicit: true,
      identityAliasesConsistent: true,
      coverage: RecoveryDomain.values.toSet(),
      postSnapshotSequence: 1,
    );
    expect(
      coordinator.commitRecovery(
        proof,
        socketGeneration: 2,
        channel: recoveryChannel,
        replayEpoch: 'epoch-b',
      ),
      isTrue,
    );

    coordinator.quarantine('stale-runtime');
    for (var sequence = 1; sequence <= perRuntime; sequence++) {
      expect(
        coordinator.acceptLive(
          SessionGatewayEvent(
            'message.delta',
            'stale-runtime',
            sequence,
            const {},
          ),
        ),
        ReplayLiveDisposition.held,
      );
    }
    // Fill the rest of the global budget exactly. Had the abandoned replay
    // leaked its 512 frames, the last of these would come back quarantined.
    const fillers = total ~/ perRuntime - 1;
    for (var runtimeIndex = 0; runtimeIndex < fillers; runtimeIndex++) {
      final runtime = 'held-runtime-$runtimeIndex';
      coordinator.quarantine(runtime);
      for (var sequence = 1; sequence <= perRuntime; sequence++) {
        expect(
          coordinator.acceptLive(
            SessionGatewayEvent('message.delta', runtime, sequence, const {}),
          ),
          ReplayLiveDisposition.held,
          reason: '$runtime #$sequence',
        );
      }
    }
    // The budget is full: the next hold fails closed for its own session only.
    coordinator.quarantine('last-runtime');
    expect(
      coordinator.acceptLive(
        const SessionGatewayEvent('message.delta', 'last-runtime', 1, {}),
      ),
      ReplayLiveDisposition.quarantined,
    );
    expect(
      coordinator.acceptLive(
        const SessionGatewayEvent('message.delta', 'held-runtime-0', 1, {}),
      ),
      ReplayLiveDisposition.ignored,
      reason: 'a full budget does not drop what other sessions already hold',
    );
  });
}
