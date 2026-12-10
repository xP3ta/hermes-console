// «The agents of the turn» of Hermes' chat (owner's v30, T3's
// deriveThreadTurnSubagents): the pill counts the agents of the open chat's
// running or latest turn, not every agent of the profile.
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/subagent_activity.dart';
import 'package:hermes_android/core/widgets/chat/chat_turn_agents.dart';
import 'package:hermes_android/core/widgets/chat/work_provider_logos.dart';

final _turns = <String, int>{};

int _turnOf(SubagentActivity a) => _turns[a.key.stableId]!;

SubagentActivity _agent(
  String id, {
  required int epoch,
  SubagentActivityPhase phase = SubagentActivityPhase.running,
}) {
  _turns[id] = epoch;
  return SubagentActivity(
    key: SubagentActivityKey(
      scope: SubagentActivityScope(
        connectionId: 'c1',
        parentSessionId: 's1',
        runtimeSessionId: 'r1',
        // As Console keys its roster: per session, epoch 0.
        turnEpoch: 0,
      ),
      identityKind: SubagentIdentityKind.subagent,
      stableId: id,
    ),
    source: SubagentActivitySource.native,
    phase: phase,
    subagentId: id,
    details: const SubagentActivityDetails(),
  );
}

const _done = SubagentActivityPhase.completed;

void main() {
  test('no agents: nothing', () {
    expect(
      chatTurnAgents(const [], activeEpoch: 3, latestEpoch: 3, turnOf: _turnOf),
      isNull,
    );
  });

  test(
    'the running turn: its agents only, not an older turn\'s ended ones',
    () {
      final turn = chatTurnAgents(
        [
          _agent('old-1', epoch: 1, phase: _done),
          _agent('old-2', epoch: 1, phase: _done),
          _agent('a', epoch: 2),
          _agent('b', epoch: 2, phase: _done),
          _agent('c', epoch: 2),
        ],
        activeEpoch: 2,
        latestEpoch: 2,
        turnOf: _turnOf,
      )!;
      expect(turn.total, 3);
      expect(turn.live, 2);
      expect(turn.settled, 1);
      expect(turn.turnActive, isTrue);
      expect(turn.segment, (live: true, count: 2, total: 3));
    },
  );

  test('an older turn\'s agent still running stays counted', () {
    final turn = chatTurnAgents(
      [_agent('slow', epoch: 1), _agent('a', epoch: 2, phase: _done)],
      activeEpoch: 2,
      latestEpoch: 2,
      turnOf: _turnOf,
    )!;
    expect(turn.total, 2);
    expect(turn.live, 1);
  });

  test('turn ended: «N done» until another turn', () {
    final agents = [
      _agent('a', epoch: 2, phase: _done),
      _agent('b', epoch: 2, phase: SubagentActivityPhase.failed),
    ];
    final ended = chatTurnAgents(
      agents,
      activeEpoch: null,
      latestEpoch: 2,
      turnOf: _turnOf,
    )!;
    expect(ended.segment, (live: false, count: 2, total: 2));
    // A later turn started without agents of its own: they are replaced.
    final replaced = chatTurnAgents(
      agents,
      activeEpoch: 3,
      latestEpoch: 3,
      turnOf: _turnOf,
    );
    expect(replaced?.segment, isNull);
  });

  test('a later turn with no agents yet keeps showing none of the old', () {
    final turn = chatTurnAgents(
      [_agent('a', epoch: 1, phase: _done)],
      activeEpoch: null,
      latestEpoch: 2,
      turnOf: _turnOf,
    );
    expect(turn?.segment, isNull);
  });

  test('providers: the caller names them, once each, in order', () {
    final turn = chatTurnAgents(
      [_agent('a', epoch: 2), _agent('b', epoch: 2), _agent('c', epoch: 2)],
      activeEpoch: 2,
      latestEpoch: 2,
      turnOf: _turnOf,
      providerOf: (a) =>
          a.key.stableId == 'b' ? WorkProvider.claude : WorkProvider.hermes,
    )!;
    expect(turn.providers, [WorkProvider.hermes, WorkProvider.claude]);
  });
}
