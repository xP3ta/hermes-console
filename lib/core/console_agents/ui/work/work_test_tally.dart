// «3 de 3 pruebas» (mock f7), only from numbers a server or a test command
// really gave.
//
// A server with `test_tally` (PROTOCOL §10.21) counts itself, for every agent,
// from the final output of each test step: `tool.end.tests` on the step
// ([AgentStepItem.tests]) and the thread's last count in `Work.tests`, also in
// a reopened thread. There the app shows only those numbers and never parses
// anything.
//
// Only for a server without the word the old way remains: `tool.end` carries
// `{ok, ms}` alone (§4) and the live output of a command is `tool.output`
// (§10.15), which only Codex publishes and the server never stores; so a count
// exists only for a Codex test run that this app watched live
// ([parseWorkTestOutput]). Never an invented number.
//
// Parsed formats (that fallback only): Jest, Vitest, pytest, cargo test,
// go test -v, mocha, flutter/dart test and node --test (TAP).
library;

import '../../../models/activity_snapshot.dart';
import '../../agent_thread_controller.dart';
import '../../agent_timeline.dart';
import '../../console_agents_work_models.dart';

/// Passed tests out of those that ran (skipped ones not counted).
final class WorkTestTally {
  const WorkTestTally({required this.passed, required this.total});

  /// The server's own count (§10.21), already checked by the model.
  factory WorkTestTally.fromCount(WorkTestCount count) =>
      WorkTestTally(passed: count.passed, total: count.total);

  final int passed;
  final int total;

  int get failed => total - passed;

  bool get allPassed => passed == total;

  @override
  bool operator ==(Object other) =>
      other is WorkTestTally && other.passed == passed && other.total == total;

  @override
  int get hashCode => Object.hash(passed, total);

  @override
  String toString() => 'WorkTestTally($passed/$total)';
}

final RegExp _runner = RegExp(
  r'(^|[\s;&|(])('
  r'(npm|pnpm|yarn|bun)\s+(run\s+)?test'
  r'|npx\s+(jest|vitest|mocha)'
  r'|jest|vitest|mocha'
  r'|pytest|python3?\s+-m\s+pytest'
  r'|cargo\s+(nextest\s+run|test)'
  r'|go\s+test'
  r'|flutter\s+test|dart\s+test'
  r'|node\s+--test'
  r')(\s|$)',
);

/// [command] runs a known test runner.
bool isWorkTestCommand(String command) => _runner.hasMatch(command.trim());

int _n(String? v) => v == null ? 0 : int.tryParse(v) ?? 0;

/// The count printed in [output], or null when no known format says it.
WorkTestTally? parseWorkTestOutput(String output) {
  if (output.trim().isEmpty) return null;
  final text = output.replaceAll(RegExp(r'\x1b\[[0-9;]*[A-Za-z]'), '');
  WorkTestTally? of(int passed, int failed) {
    final total = passed + failed;
    return total > 0 ? WorkTestTally(passed: passed, total: total) : null;
  }

  // Jest: "Tests:       1 failed, 2 passed, 3 total".
  final jest = RegExp(r'Tests:\s+([^\n]*?)\b(\d+) total').allMatches(text);
  if (jest.isNotEmpty) {
    final line = jest.last.group(1)!;
    return of(
      _n(RegExp(r'(\d+) passed').firstMatch(line)?.group(1)),
      _n(RegExp(r'(\d+) failed').firstMatch(line)?.group(1)),
    );
  }
  // Vitest: " Tests  1 failed | 2 passed (3)".
  final vitest = RegExp(
    r'^\s*Tests\s+([^\n]*?)\((\d+)\)',
    multiLine: true,
  ).allMatches(text);
  if (vitest.isNotEmpty) {
    final line = vitest.last.group(1)!;
    return of(
      _n(RegExp(r'(\d+) passed').firstMatch(line)?.group(1)),
      _n(RegExp(r'(\d+) failed').firstMatch(line)?.group(1)),
    );
  }
  // cargo test: "test result: ok. 3 passed; 0 failed; …" once per target.
  final cargo = RegExp(
    r'test result: \w+\. (\d+) passed; (\d+) failed',
  ).allMatches(text);
  if (cargo.isNotEmpty) {
    var passed = 0;
    var failed = 0;
    for (final m in cargo) {
      passed += _n(m.group(1));
      failed += _n(m.group(2));
    }
    return of(passed, failed);
  }
  // pytest: "==== 3 passed, 1 failed in 0.12s ====" or "3 passed in 0.5s".
  final pytest = RegExp(
    r'^[=\s]*((?:\d+ \w+(?:, )?)+) in [\d.]+s',
    multiLine: true,
  ).allMatches(text);
  if (pytest.isNotEmpty) {
    final line = pytest.last.group(1)!;
    return of(
      _n(RegExp(r'(\d+) passed').firstMatch(line)?.group(1)),
      _n(RegExp(r'(\d+) failed').firstMatch(line)?.group(1)) +
          _n(RegExp(r'(\d+) errors?').firstMatch(line)?.group(1)),
    );
  }
  // mocha: "  3 passing (12ms)" / "  1 failing".
  final passing = RegExp(
    r'^\s*(\d+) passing',
    multiLine: true,
  ).allMatches(text);
  if (passing.isNotEmpty) {
    final failing = RegExp(
      r'^\s*(\d+) failing',
      multiLine: true,
    ).allMatches(text);
    return of(
      _n(passing.last.group(1)),
      failing.isEmpty ? 0 : _n(failing.last.group(1)),
    );
  }
  // node --test (TAP): "# pass 3" / "# fail 0".
  final tapPass = RegExp(r'^# pass (\d+)', multiLine: true).allMatches(text);
  if (tapPass.isNotEmpty) {
    final tapFail = RegExp(r'^# fail (\d+)', multiLine: true).allMatches(text);
    return of(
      _n(tapPass.last.group(1)),
      tapFail.isEmpty ? 0 : _n(tapFail.last.group(1)),
    );
  }
  // flutter / dart test: "00:02 +3 -1: Some tests failed." (last counter).
  final dart = RegExp(r'\+(\d+)(?: ~\d+)?(?: -(\d+))?: ').allMatches(text);
  if (dart.isNotEmpty) {
    final m = dart.last;
    return of(_n(m.group(1)), _n(m.group(2)));
  }
  // go test -v: one "--- PASS:" / "--- FAIL:" line per test.
  final goPass = RegExp(r'^\s*--- PASS: ', multiLine: true).allMatches(text);
  final goFail = RegExp(r'^\s*--- FAIL: ', multiLine: true).allMatches(text);
  if (goPass.isNotEmpty || goFail.isNotEmpty) {
    return of(goPass.length, goFail.length);
  }
  return null;
}

/// The count of the thread: [work]'s own `Work.tests` when the server gives
/// it; else the last test step a server counted (`tool.end.tests`); else, only
/// on a server without `test_tally`, the last test command of [threads] whose
/// output this app saw. Null when nobody gave a number.
WorkTestTally? workTestTally(
  Iterable<AgentThreadController> threads, {
  Work? work,
}) {
  if (work?.tests case final tests?) {
    return WorkTestTally.fromCount(tests.count);
  }
  WorkTestTally? counted;
  var countedAt = double.negativeInfinity;
  var serverCounts = false;
  for (final thread in threads) {
    if (thread.client.supports(WorkFeature.testTally)) serverCounts = true;
    for (final item in thread.items) {
      if (item is! AgentStepItem) continue;
      final tests = item.tests;
      if (tests == null || item.at < countedAt) continue;
      countedAt = item.at;
      counted = WorkTestTally.fromCount(tests);
    }
  }
  if (counted != null) return counted;
  // The server counts: what it did not count has no number (no parsing).
  if (serverCounts) return null;
  WorkTestTally? found;
  var at = double.negativeInfinity;
  for (final thread in threads) {
    for (final item in thread.items) {
      if (item is! AgentStepItem) continue;
      final step = item.step;
      if (step.kind != ActivityStepKind.tool) continue;
      // `detail` is the sanitized short form ("npm"); the full command line
      // (masked) is what names the runner.
      final command = step.commandLine ?? step.detail ?? step.label;
      if (!isWorkTestCommand(command)) continue;
      final output = thread.toolOutput(item.key);
      if (output == null) continue;
      final tally = parseWorkTestOutput(output);
      if (tally == null || item.at < at) continue;
      at = item.at;
      found = tally;
    }
  }
  return found;
}

/// The counts the thread screens saw, by server and thread, so the bot's chat
/// can show them too. In memory only, while the app runs.
final class WorkTestTallies {
  WorkTestTallies._();

  static final WorkTestTallies instance = WorkTestTallies._();

  static const int capacity = 200;

  final Map<(String, String), WorkTestTally> _byWork = {};

  void put(String connectionId, String work, WorkTestTally tally) {
    final key = (connectionId, work);
    _byWork.remove(key);
    _byWork[key] = tally;
    while (_byWork.length > capacity) {
      _byWork.remove(_byWork.keys.first);
    }
  }

  WorkTestTally? of(String connectionId, String work) =>
      _byWork[(connectionId, work)];
}

/// The count shown for [work] on [connectionId] outside its screen (the
/// bot's chat): the server's `Work.tests` (kept for later), else what a thread
/// screen saw.
WorkTestTally? workTestTallyOf(String connectionId, Work work) {
  if (work.tests case final tests?) {
    final tally = WorkTestTally.fromCount(tests.count);
    WorkTestTallies.instance.put(connectionId, work.id, tally);
    return tally;
  }
  return WorkTestTallies.instance.of(connectionId, work.id);
}
