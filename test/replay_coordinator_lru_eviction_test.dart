import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/json_rpc_wire.dart';
import 'package:hermes_android/core/services/replay_coordinator.dart';

void main() {
  test(
    'evicts only the least-recently-used runtime past cap without global poison',
    () {
      final evicted = <String>[];
      final coordinator = ReplayCoordinator(onRuntimeEvicted: evicted.add);

      expect(ReplayCoordinator.maxTrackedRuntimes, 256);

      for (var i = 0; i < ReplayCoordinator.maxTrackedRuntimes; i++) {
        final disposition = coordinator.acceptLive(
          SessionGatewayEvent('text.delta', 'rt-$i', 1, const {'text': 'a'}),
        );
        expect(disposition, ReplayLiveDisposition.dispatch);
      }

      // Touch rt-0 so rt-1 becomes the least-recently-used runtime.
      expect(
        coordinator.acceptLive(
          const SessionGatewayEvent('text.delta', 'rt-0', 2, {'text': 'b'}),
        ),
        ReplayLiveDisposition.dispatch,
      );

      // Adding one more runtime evicts rt-1 and leaves every other runtime live.
      expect(
        coordinator.acceptLive(
          const SessionGatewayEvent('text.delta', 'rt-overflow', 1, {
            'text': 'c',
          }),
        ),
        ReplayLiveDisposition.dispatch,
      );

      expect(evicted, ['rt-1']);
      expect(coordinator.watermarks.containsKey('rt-1'), isFalse);
      expect(coordinator.watermarks.containsKey('rt-0'), isTrue);
      expect(coordinator.watermarks.containsKey('rt-overflow'), isTrue);
      expect(coordinator.isQuarantined('rt-0'), isFalse);
      expect(coordinator.isQuarantined('rt-overflow'), isFalse);
    },
  );

  test(
    'holds bursts above 64 live events during replay without quarantining',
    () {
      final coordinator = ReplayCoordinator();
      final channel = Object();
      expect(
        coordinator.acceptLive(
          const SessionGatewayEvent('text.delta', 'rt-stream', 1, {
            'text': 'hi',
          }),
        ),
        ReplayLiveDisposition.dispatch,
      );
      coordinator.beginReconnect(
        generation: 1,
        channel: channel,
        epoch: 'epoch-1',
      );

      for (var seq = 2; seq <= 120; seq++) {
        final disposition = coordinator.acceptLive(
          SessionGatewayEvent('text.delta', 'rt-stream', seq, const {
            'text': 'tok',
          }),
          socketGeneration: 1,
          channel: channel,
          replayEpoch: 'epoch-1',
        );
        expect(disposition, ReplayLiveDisposition.held);
      }
      expect(coordinator.isQuarantined('rt-stream'), isFalse);
    },
  );
}
