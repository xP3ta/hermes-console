// The delegated work's visibility rules, without a widget (owner's v30):
// the 3 s «done» notice, failures waiting to be acknowledged, unconfirmed
// rosters.
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/activity_snapshot.dart';
import 'package:hermes_android/core/models/subagent_activity.dart';
import 'package:hermes_android/core/widgets/chat/delegated_work_rules.dart';

SubagentActivity _child(String id, SubagentActivityPhase phase) =>
    SubagentActivity(
      key: SubagentActivityKey(
        scope: SubagentActivityScope(
          connectionId: 'c1',
          parentSessionId: 's1',
          runtimeSessionId: 'r1',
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

ActivitySnapshot _snap(List<SubagentActivity> children, {bool stale = false}) =>
    ActivitySnapshot(subagents: children, subagentsStale: stale);

const _hold = Duration(seconds: 3);

void main() {
  testWidgets('work that ends shows «done» for 3 s, then says so', (
    tester,
  ) async {
    var changes = 0;
    final rules = DelegatedWorkRules(onChange: () => changes++);
    addTearDown(rules.dispose);
    rules.sync(
      _snap([_child('a', SubagentActivityPhase.running)]),
      hidden: false,
      hold: _hold,
    );
    expect(rules.working, isTrue);
    expect(rules.done, isFalse);
    rules.sync(
      _snap([_child('a', SubagentActivityPhase.completed)]),
      hidden: false,
      hold: _hold,
    );
    expect(rules.working, isFalse);
    expect(rules.done, isTrue);
    expect(rules.creditedTotal, 1);
    await tester.pump(const Duration(seconds: 2));
    expect(rules.done, isTrue);
    await tester.pump(const Duration(seconds: 2));
    expect(rules.done, isFalse);
    expect(changes, 1);
  });

  test('a failure waits until it is acknowledged', () {
    final rules = DelegatedWorkRules();
    addTearDown(rules.dispose);
    rules.sync(
      _snap([_child('a', SubagentActivityPhase.failed)]),
      hidden: false,
      hold: _hold,
    );
    expect(rules.failures, {'a'});
    rules.acknowledge({'a'});
    expect(rules.failures, isEmpty);
    rules.sync(
      _snap([_child('a', SubagentActivityPhase.failed)]),
      hidden: false,
      hold: _hold,
    );
    expect(rules.failures, isEmpty, reason: 'acknowledged once is enough');
  });

  test('an unconfirmed roster with a child of unknown state is unknown', () {
    final rules = DelegatedWorkRules();
    addTearDown(rules.dispose);
    rules.sync(
      _snap([_child('a', SubagentActivityPhase.unknown)], stale: true),
      hidden: false,
      hold: _hold,
    );
    expect(rules.unknown, isTrue);
    expect(rules.working, isFalse);
  });

  test('a stale roster whose children all completed is settled, not doubt', () {
    final rules = DelegatedWorkRules();
    addTearDown(rules.dispose);
    rules.sync(
      _snap([_child('a', SubagentActivityPhase.completed)], stale: true),
      hidden: false,
      hold: _hold,
    );
    expect(rules.unknown, isFalse);
    expect(rules.settledStale, isTrue);
  });
}
