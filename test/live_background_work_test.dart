import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/activity_snapshot.dart';
import 'package:hermes_android/core/models/session_activity.dart';
import 'package:hermes_android/core/widgets/running_work.dart';

// One rule for «alive» in the chat (ActivitySnapshot) and in the session
// (SessionActivity: Home, Conversations, keeping the chat). The server keeps
// a goal «done» and a loop «done» until someone clears them, and pauses a
// goal on its own when its budget runs out: none of them is working.

SessionActivity _session({
  SessionActivityGoal? goal,
  List<SessionActivitySchedule> schedules = const [],
}) => SessionActivity(
  foregroundTurn: false,
  rosterTurn: false,
  subagentCount: 0,
  processes: const [],
  foregroundKind: SessionActivityKind.idle,
  observedAt: null,
  goal: goal,
  schedules: schedules,
);

SessionActivityGoal _goal(String status) =>
    SessionActivityGoal(title: 'vale te dejo', status: status);

SessionActivitySchedule _loop(String status) => SessionActivitySchedule(
  kind: SessionActivityScheduleKind.loop,
  status: status,
  interval: const Duration(minutes: 5),
  lastRunAt: null,
  nextDueAt: null,
  runCount: 3,
);

void main() {
  for (final status in ['done', 'completed', 'cancelled', 'failed', 'paused']) {
    test('a goal $status keeps neither the chat nor the session busy', () {
      final goal = _goal(status);
      final snapshot = ActivitySnapshot(goal: goal);
      expect(snapshot.backgroundCount, 0);
      expect(RunningWork.aliveCount(snapshot), 0);
      final activity = _session(goal: goal);
      expect(activity.backgroundItemCount, 0);
      expect(activity.active, isFalse);
      expect(activity.showsActivity, isFalse);
      expect(activity.kind, SessionActivityKind.idle);
    });
  }

  for (final status in ['done', 'completed', 'stopped', 'cleared']) {
    test('a loop $status is not background work', () {
      final snapshot = ActivitySnapshot(schedules: [_loop(status)]);
      expect(snapshot.backgroundCount, 0);
      expect(RunningWork.aliveCount(snapshot), 0);
      final activity = _session(schedules: [_loop(status)]);
      expect(activity.backgroundItemCount, 0);
      expect(activity.active, isFalse);
    });
  }

  test('a goal that lasts and a loop that runs still count', () {
    for (final status in ['active', 'waiting']) {
      final goal = _goal(status);
      expect(ActivitySnapshot(goal: goal).backgroundCount, 1, reason: status);
      final activity = _session(goal: goal);
      expect(activity.backgroundItemCount, 1, reason: status);
      expect(activity.active, isTrue, reason: status);
    }
    final loop = _loop('active');
    expect(ActivitySnapshot(schedules: [loop]).backgroundCount, 1);
    expect(_session(schedules: [loop]).active, isTrue);
  });
}
