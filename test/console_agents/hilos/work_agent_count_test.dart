// `workAgentCount`, the one count of the pill and of «Agentes» (14053):
// the team's agents only; a helper, at any depth, adds nothing and keeps
// its agent active; an agent not yet started is in the total only; an
// ended agent removed from «Terminados» counts for nothing.
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_agent_chat.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_agent_rows.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_agents_sheet.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';

const _work = Work(id: 'wrk_1', title: 'Tarea', state: WorkState.running);

WorkAgentEntry _agent(String session, WorkAgentPhase phase) => WorkAgentEntry(
  work: _work,
  agent: WorkAgent(agent: 'claude', role: WorkAgentRole.code, session: session),
  phase: phase,
  title: session,
  agentId: 'claude',
  agentName: 'Claude Code',
);

WorkAgentEntry _helper(String id, WorkAgentPhase phase, {int level = 1}) =>
    WorkAgentEntry(
      work: _work,
      helper: WorkSubagent(id: id),
      level: level,
      phase: phase,
      title: id,
      agentId: 'claude',
      agentName: 'Claude Code',
    );

void main() {
  test('a helper of a helper (level 2) adds nothing; at work, its agent '
      'is active and at work', () {
    final count = workAgentCount([
      _agent('a', WorkAgentPhase.done),
      _helper('h1', WorkAgentPhase.done),
      _helper('h2', WorkAgentPhase.working, level: 2),
      _agent('b', WorkAgentPhase.done),
    ]);
    expect(count, (active: 1, total: 2, working: 1, ended: 1));
  });

  test('hidden: an ended agent removed counts for nothing; an active one '
      'is never hidden', () {
    final entries = [
      _agent('a', WorkAgentPhase.done),
      _agent('b', WorkAgentPhase.working),
      _agent('c', WorkAgentPhase.stopped),
    ];
    final hidden = {workAgentHideKey(entries[0]), workAgentHideKey(entries[1])};
    expect(hidden, {'wrk_1:a', 'wrk_1:b'});
    expect(workAgentCount(entries, hidden: hidden), (
      active: 1,
      total: 2,
      working: 1,
      ended: 1,
    ));
  });

  test('waiting (not started): in the total, neither active nor ended', () {
    final count = workAgentCount([
      _agent('a', WorkAgentPhase.working),
      _helper('h1', WorkAgentPhase.working),
      _agent('review', WorkAgentPhase.waiting),
    ]);
    expect(count, (active: 1, total: 2, working: 1, ended: 0));
    // Nor removed from «Terminados»: it is not there.
    expect(
      workAgentCount(
        [_agent('review', WorkAgentPhase.waiting)],
        hidden: {'wrk_1:review'},
      ),
      (active: 0, total: 0, working: 0, ended: 0),
    );
  });

  test('ended with a helper alive: active, not ended, never hidden', () {
    final entries = [
      _agent('a', WorkAgentPhase.done),
      _helper('h1', WorkAgentPhase.asking),
    ];
    final hidden = {workAgentHideKey(entries.first)};
    expect(workAgentCount(entries, hidden: hidden), (
      active: 1,
      total: 1,
      working: 0,
      ended: 0,
    ));
  });

  test('a helper with no agent before it heads its own group', () {
    expect(workAgentCount([_helper('h1', WorkAgentPhase.working)]), (
      active: 1,
      total: 1,
      working: 1,
      ended: 0,
    ));
  });

  // The chat band counts with the controllers already open (while
  // «Agentes» is), never opening one itself: peek finds them, only
  // acquire opens one.
  testWidgets('peek finds a leased controller, opens none', (tester) async {
    final env = FakeWork();
    final feed = WorkFeed.acquire(env.connection, hub: env.hub);
    addTearDown(feed.release);
    expect(WorkThreadLeases.peek(feed, runningWork), isNull);
    expect(WorkThreadLeases.open, 0);
    final controller = WorkThreadLeases.acquire(feed, runningWork);
    expect(WorkThreadLeases.peek(feed, runningWork), same(controller));
    WorkThreadLeases.release(controller);
    expect(WorkThreadLeases.peek(feed, runningWork), isNull);
    await endWork(tester);
  });

  // A load still reading when the owner removes something never brings
  // back what was there before.
  test('a save during a load is kept', () async {
    SharedPreferences.setMockInitialValues({});
    const connection = 'conn-hidden-race';
    final reading = WorkAgentsHidden.load(connection);
    await WorkAgentsHidden.save(connection, {'w:a'});
    await reading;
    expect(WorkAgentsHidden.of(connection), {'w:a'});
  });
}
