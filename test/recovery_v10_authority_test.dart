import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/desktop_session_snapshot.dart';
import 'package:hermes_android/core/models/interactive_prompt.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/json_rpc_wire.dart';
import 'package:hermes_android/core/services/recovery_proof.dart';
import 'package:hermes_android/core/services/replay_coordinator.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';

final Object _recoveryChannel = Object();

class _LeakingAuthDashboard extends DashboardClient {
  _LeakingAuthDashboard(this.marker)
    : super(host: '127.0.0.1', port: 1, manualToken: 'unused');

  final String marker;

  @override
  Future<DashboardWebSocketAuth> webSocketAuth() async {
    throw StateError('auth failed with $marker');
  }
}

TuiGatewayClient _authFailingClient(String marker) => TuiGatewayClient(
  SavedConnection(
    id: 'conn-sensitive-auth',
    label: 'Sensitive auth',
    host: '127.0.0.1',
    port: 8642,
    apiKey: 'unused',
    dashboardUrl: 'http://127.0.0.1:1',
  ),
  dashboard: _LeakingAuthDashboard(marker),
);

void main() {
  test(
    'minted recovery without an exact snapshot cursor remains quarantined',
    () {
      final coordinator = ReplayCoordinator();
      coordinator.quarantine('runtime-a');
      final proof = coordinator.mintRecoveryProof(
        connectionId: 'conn-a',
        durableSessionId: 'stored-a',
        runtimeSessionId: 'runtime-a',
        profile: 'profile-a',
        socketGeneration: 7,
        channel: _recoveryChannel,
        bindGeneration: 8,
        sessionGeneration: 9,
        turnGeneration: 10,
        replayEpoch: 'epoch-a',
        created: false,
        durableIdentityExplicit: true,
        identityAliasesConsistent: true,
        coverage: RecoveryDomain.values.toSet(),
        postSnapshotSequence: null,
      );

      expect(
        coordinator.commitRecovery(
          proof,
          socketGeneration: 7,
          channel: _recoveryChannel,
          replayEpoch: 'epoch-a',
        ),
        isFalse,
      );
      expect(coordinator.isQuarantined('runtime-a'), isTrue);
    },
  );

  test(
    'quarantined snapshot window retains frames without projecting them',
    () {
      final coordinator = ReplayCoordinator();
      coordinator.quarantine('runtime-a');

      expect(
        coordinator.acceptLive(
          const SessionGatewayEvent('message.delta', 'runtime-a', 2, {
            'text': 'between',
          }),
        ),
        ReplayLiveDisposition.held,
      );
      final proof = coordinator.mintRecoveryProof(
        connectionId: 'conn-a',
        durableSessionId: 'stored-a',
        runtimeSessionId: 'runtime-a',
        profile: 'profile-a',
        socketGeneration: 7,
        channel: _recoveryChannel,
        bindGeneration: 8,
        sessionGeneration: 9,
        turnGeneration: 10,
        replayEpoch: 'epoch-a',
        created: false,
        durableIdentityExplicit: true,
        identityAliasesConsistent: true,
        coverage: RecoveryDomain.values.toSet(),
        postSnapshotSequence: null,
      );
      expect(
        coordinator.commitRecovery(
          proof,
          socketGeneration: 7,
          channel: _recoveryChannel,
          replayEpoch: 'epoch-a',
        ),
        isFalse,
      );
      expect(
        coordinator.acceptLive(
          const SessionGatewayEvent('message.delta', 'runtime-a', 3, {
            'text': 'after',
          }),
        ),
        ReplayLiveDisposition.held,
      );
      expect(coordinator.watermarks, isEmpty);
      expect(coordinator.isQuarantined('runtime-a'), isTrue);
    },
  );

  test('exact snapshot cut releases only a contiguous held tail once', () {
    final coordinator = ReplayCoordinator();
    coordinator.quarantine('runtime-a');
    expect(
      coordinator.acceptLive(
        const SessionGatewayEvent('message.delta', 'runtime-a', 13, {
          'text': 'between',
        }),
      ),
      ReplayLiveDisposition.held,
    );
    expect(
      coordinator.acceptLive(
        const SessionGatewayEvent('message.delta', 'runtime-a', 14, {
          'text': 'after',
        }),
      ),
      ReplayLiveDisposition.held,
    );
    final proof = coordinator.mintRecoveryProof(
      connectionId: 'conn-a',
      durableSessionId: 'stored-a',
      runtimeSessionId: 'runtime-a',
      profile: 'profile-a',
      socketGeneration: 7,
      channel: _recoveryChannel,
      bindGeneration: 8,
      sessionGeneration: 9,
      turnGeneration: 10,
      replayEpoch: 'epoch-a',
      created: false,
      durableIdentityExplicit: true,
      identityAliasesConsistent: true,
      coverage: RecoveryDomain.values.toSet(),
      postSnapshotSequence: 12,
    );

    expect(
      coordinator.commitRecovery(
        proof,
        socketGeneration: 7,
        channel: _recoveryChannel,
        replayEpoch: 'epoch-a',
      ),
      isTrue,
    );
    expect(coordinator.watermarks['runtime-a'], 14);
    expect(
      coordinator.commitRecovery(
        proof,
        socketGeneration: 7,
        channel: _recoveryChannel,
        replayEpoch: 'epoch-a',
      ),
      isFalse,
    );
  });

  test('exact snapshot cut rejects a non-contiguous held tail', () {
    final coordinator = ReplayCoordinator();
    coordinator.quarantine('runtime-a');
    coordinator.acceptLive(
      const SessionGatewayEvent('message.delta', 'runtime-a', 14, {
        'text': 'gap',
      }),
    );
    final proof = coordinator.mintRecoveryProof(
      connectionId: 'conn-a',
      durableSessionId: 'stored-a',
      runtimeSessionId: 'runtime-a',
      profile: 'profile-a',
      socketGeneration: 7,
      channel: _recoveryChannel,
      bindGeneration: 8,
      sessionGeneration: 9,
      turnGeneration: 10,
      replayEpoch: 'epoch-a',
      created: false,
      durableIdentityExplicit: true,
      identityAliasesConsistent: true,
      coverage: RecoveryDomain.values.toSet(),
      postSnapshotSequence: 12,
    );

    expect(
      coordinator.commitRecovery(
        proof,
        socketGeneration: 7,
        channel: _recoveryChannel,
        replayEpoch: 'epoch-a',
      ),
      isFalse,
    );
    expect(coordinator.isQuarantined('runtime-a'), isTrue);
  });

  test('snapshot producer boundary rejects whitespace runtime identity', () {
    expect(
      () => DesktopSessionSnapshot.fromJson(
        const {'session_id': ' runtime-a ', 'stored_session_id': 'stored-a'},
        requestedStoredSessionId: 'stored-a',
        created: false,
        method: 'session.resume',
      ),
      throwsFormatException,
    );
  });

  test('snapshot producer boundary rejects whitespace durable identity', () {
    expect(
      () => DesktopSessionSnapshot.fromJson(
        const {'session_id': 'runtime-a', 'stored_session_id': ' stored-a '},
        requestedStoredSessionId: 'stored-a',
        created: false,
        method: 'session.resume',
      ),
      throwsFormatException,
    );
  });

  test(
    'held frames from an older socket generation cannot be released by a newer proof',
    () {
      final coordinator = ReplayCoordinator();
      coordinator.quarantine('runtime-a');
      expect(
        coordinator.acceptLive(
          const SessionGatewayEvent('message.delta', 'runtime-a', 13, {
            'text': 'old-generation',
          }),
        ),
        ReplayLiveDisposition.held,
      );
      coordinator.mintRecoveryProof(
        connectionId: 'conn-a',
        durableSessionId: 'stored-a',
        runtimeSessionId: 'runtime-a',
        profile: 'profile-a',
        socketGeneration: 7,
        channel: _recoveryChannel,
        bindGeneration: 8,
        sessionGeneration: 9,
        turnGeneration: 10,
        replayEpoch: 'epoch-a',
        created: false,
        durableIdentityExplicit: true,
        identityAliasesConsistent: true,
        coverage: RecoveryDomain.values.toSet(),
        postSnapshotSequence: 12,
      );
      final newer = coordinator.mintRecoveryProof(
        connectionId: 'conn-a',
        durableSessionId: 'stored-a',
        runtimeSessionId: 'runtime-a',
        profile: 'profile-a',
        socketGeneration: 8,
        channel: _recoveryChannel,
        bindGeneration: 8,
        sessionGeneration: 9,
        turnGeneration: 10,
        replayEpoch: 'epoch-a',
        created: false,
        durableIdentityExplicit: true,
        identityAliasesConsistent: true,
        coverage: RecoveryDomain.values.toSet(),
        postSnapshotSequence: 12,
      );

      expect(
        coordinator.commitRecovery(
          newer,
          socketGeneration: 8,
          channel: _recoveryChannel,
          replayEpoch: 'epoch-a',
        ),
        isFalse,
      );
      expect(coordinator.takeCommittedRecoveryEvents('runtime-a'), isEmpty);
      expect(coordinator.isQuarantined('runtime-a'), isTrue);
    },
  );

  RecoveryProof mintAt(ReplayCoordinator coordinator, String runtime) =>
      coordinator.mintRecoveryProof(
        connectionId: 'conn-a',
        durableSessionId: 'stored-$runtime',
        runtimeSessionId: runtime,
        profile: 'profile-a',
        socketGeneration: 7,
        channel: _recoveryChannel,
        bindGeneration: 8,
        sessionGeneration: 9,
        turnGeneration: 10,
        replayEpoch: 'epoch-a',
        created: false,
        durableIdentityExplicit: true,
        identityAliasesConsistent: true,
        coverage: RecoveryDomain.values.toSet(),
        postSnapshotSequence: 1,
      );

  bool commitAt(ReplayCoordinator coordinator, RecoveryProof proof) =>
      coordinator.commitRecovery(
        proof,
        socketGeneration: 7,
        channel: _recoveryChannel,
        replayEpoch: 'epoch-a',
      );

  test('held overflow poisons the exact attempt and blocks later commit', () {
    // CHAT-02 (82d320fe): the per-session hold cap is 512 frames.
    expect(ReplayCoordinator.maxHeldEvents, 512);
    const cap = ReplayCoordinator.maxHeldEvents;
    final coordinator = ReplayCoordinator();
    coordinator.quarantine('runtime-a');
    coordinator.quarantine('runtime-b');
    expect(
      coordinator.acceptLive(
        const SessionGatewayEvent('message.delta', 'runtime-b', 2, {}),
      ),
      ReplayLiveDisposition.held,
    );
    for (var sequence = 2; sequence <= cap + 1; sequence++) {
      expect(
        coordinator.acceptLive(
          SessionGatewayEvent('message.delta', 'runtime-a', sequence, const {}),
        ),
        ReplayLiveDisposition.held,
      );
    }
    expect(
      coordinator.acceptLive(
        const SessionGatewayEvent('message.delta', 'runtime-a', cap + 2, {}),
      ),
      ReplayLiveDisposition.quarantined,
    );
    // The poisoned attempt stays closed for every later frame.
    expect(
      coordinator.acceptLive(
        const SessionGatewayEvent('message.delta', 'runtime-a', cap + 3, {}),
      ),
      ReplayLiveDisposition.quarantined,
    );
    final proof = mintAt(coordinator, 'runtime-a');

    expect(commitAt(coordinator, proof), isFalse);
    expect(coordinator.takeCommittedRecoveryEvents('runtime-a'), isEmpty);
    expect(coordinator.isQuarantined('runtime-a'), isTrue);

    // The overflow of runtime-a does not reach runtime-b: it keeps holding
    // and its own exact proof still commits its contiguous tail.
    expect(
      coordinator.acceptLive(
        const SessionGatewayEvent('message.delta', 'runtime-b', 3, {}),
      ),
      ReplayLiveDisposition.held,
    );
    expect(commitAt(coordinator, mintAt(coordinator, 'runtime-b')), isTrue);
    expect(
      coordinator
          .takeCommittedRecoveryEvents('runtime-b')
          .map((event) => event.sequence),
      [2, 3],
    );
    expect(coordinator.isQuarantined('runtime-b'), isFalse);
  });

  test('recovery runtime cap evicts only the least recent held attempt and '
      'fails it closed', () {
    // CHAT-02 (82d320fe): past 256 tracked runtimes the least recent one is
    // evicted and told (replayHistoryGaps) instead of poisoning everyone.
    expect(ReplayCoordinator.maxTrackedRuntimes, 256);
    const cap = ReplayCoordinator.maxTrackedRuntimes;
    final evicted = <String>[];
    final coordinator = ReplayCoordinator(onRuntimeEvicted: evicted.add);
    for (var index = 0; index < cap; index++) {
      final runtime = 'runtime-$index';
      coordinator.quarantine(runtime);
      expect(
        coordinator.acceptLive(
          SessionGatewayEvent('message.delta', runtime, 2, const {}),
        ),
        ReplayLiveDisposition.held,
      );
    }
    final oldestProof = mintAt(coordinator, 'runtime-0');
    final neighbourProof = mintAt(coordinator, 'runtime-1');
    expect(evicted, isEmpty);

    coordinator.quarantine('runtime-overflow');
    expect(
      coordinator.acceptLive(
        const SessionGatewayEvent('message.delta', 'runtime-overflow', 2, {}),
      ),
      ReplayLiveDisposition.held,
    );

    expect(evicted, ['runtime-0']);
    // Fail closed: the evicted attempt can never release its held frames.
    expect(commitAt(coordinator, oldestProof), isFalse);
    expect(coordinator.takeCommittedRecoveryEvents('runtime-0'), isEmpty);
    // Every other runtime keeps its quarantine and its held frame.
    for (var index = 1; index < cap; index++) {
      final runtime = 'runtime-$index';
      expect(coordinator.isQuarantined(runtime), isTrue, reason: runtime);
      expect(
        coordinator.acceptLive(
          SessionGatewayEvent('message.delta', runtime, 2, const {}),
        ),
        ReplayLiveDisposition.ignored,
        reason: '$runtime still holds its frame',
      );
    }
    expect(coordinator.isQuarantined('runtime-overflow'), isTrue);
    expect(commitAt(coordinator, neighbourProof), isTrue);
    expect(
      coordinator
          .takeCommittedRecoveryEvents('runtime-1')
          .map((event) => event.sequence),
      [2],
    );
    expect(evicted, ['runtime-0']);
  });

  test('legitimately minted proof becomes stale after epoch rotation', () {
    final coordinator = ReplayCoordinator();
    coordinator.quarantine('runtime-a');
    final proof = coordinator.mintRecoveryProof(
      connectionId: 'conn-a',
      durableSessionId: 'stored-a',
      runtimeSessionId: 'runtime-a',
      profile: 'profile-a',
      socketGeneration: 7,
      channel: _recoveryChannel,
      bindGeneration: 8,
      sessionGeneration: 9,
      turnGeneration: 10,
      replayEpoch: 'epoch-a',
      created: false,
      durableIdentityExplicit: true,
      identityAliasesConsistent: true,
      coverage: RecoveryDomain.values.toSet(),
      postSnapshotSequence: 12,
    );
    coordinator.rotateEpoch();

    expect(
      coordinator.commitRecovery(
        proof,
        socketGeneration: 7,
        channel: _recoveryChannel,
        replayEpoch: 'epoch-a',
      ),
      isFalse,
    );
  });

  test('snapshot copy preserves every identity and evidence field', () {
    const snapshot = DesktopSessionSnapshot(
      runtimeSessionId: 'runtime-copy',
      storedSessionId: 'stored-copy',
      storedSessionIdProvenance:
          DesktopStoredSessionIdProvenance.storedSessionId,
      created: false,
      lineageRootId: 'lineage-copy',
      identityAliasesConsistent: false,
      storedSessionIdentityExplicit: true,
      messagesProvided: true,
      messagesFullyParsed: false,
      messageCount: 7,
      hydrating: true,
      running: true,
      status: 'running',
      pendingClarifyProvided: true,
      raw: {'evidence': 'kept'},
    );

    final copy = snapshot.withoutPersistedMessages();

    expect(copy.runtimeSessionId, snapshot.runtimeSessionId);
    expect(copy.storedSessionId, snapshot.storedSessionId);
    expect(copy.storedSessionIdProvenance, snapshot.storedSessionIdProvenance);
    expect(copy.created, snapshot.created);
    expect(copy.lineageRootId, snapshot.lineageRootId);
    expect(copy.identityAliasesConsistent, snapshot.identityAliasesConsistent);
    expect(
      copy.storedSessionIdentityExplicit,
      snapshot.storedSessionIdentityExplicit,
    );
    expect(copy.messagesProvided, isFalse);
    expect(copy.messagesFullyParsed, snapshot.messagesFullyParsed);
    expect(copy.messageCount, snapshot.messageCount);
    expect(copy.hydrating, snapshot.hydrating);
    expect(copy.running, snapshot.running);
    expect(copy.status, snapshot.status);
    expect(copy.pendingClarifyProvided, snapshot.pendingClarifyProvided);
    expect(copy.raw, same(snapshot.raw));
  });

  for (final operation
      in <
            String,
            Future<DesktopPromptResponse> Function(
              TuiGatewayClient,
              EphemeralSensitiveValue,
            )
          >{
            'sudo.respond': (client, value) =>
                client.respondToSudo('sudo-a', value),
            'secret.respond': (client, value) =>
                client.respondToSecret('secret-a', value),
          }
          .entries) {
    test(
      '${operation.key} sanitizes connect/auth failures end to end',
      () async {
        const marker = 'PRIVATE_CONNECT_AUTH_MARKER';
        final client = _authFailingClient(marker);
        addTearDown(client.close);
        final value = EphemeralSensitiveValue('PRIVATE_VALUE_MARKER');

        Object? failure;
        StackTrace? failureStack;
        try {
          await operation.value(client, value);
        } catch (error, stackTrace) {
          failure = error;
          failureStack = stackTrace;
        }

        expect(
          failure,
          isA<TuiGatewayRpcError>()
              .having((error) => error.method, 'method', operation.key)
              .having(
                (error) => error.message,
                'message',
                'Sensitive response transport failed',
              )
              .having((error) => error.data, 'data', isEmpty),
        );
        expect(failure.toString(), isNot(contains(marker)));
        expect(failure.toString(), isNot(contains('PRIVATE_VALUE_MARKER')));
        expect(failureStack.toString(), isNot(contains(marker)));
        expect(
          failureStack.toString(),
          isNot(contains('PRIVATE_VALUE_MARKER')),
        );
        expect(value.isDisposed, isTrue);
        expect(value.hasValue, isFalse);
        expect(value.disposeAttempts, 1);
      },
    );
  }
}
