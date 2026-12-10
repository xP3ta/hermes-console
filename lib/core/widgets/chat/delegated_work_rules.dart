// The delegated work's visibility rules (owner's v30): when its pill shows
// and what it says — the 3 s «done» notice when the work ends, failures that
// wait to be acknowledged, unconfirmed (stale) rosters, rows confirmed not
// active. No widget: [DelegatedWorkPill] and the one work pill read it.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show VoidCallback;

import '../../models/activity_snapshot.dart';
import '../../models/subagent_activity.dart';

/// The rules, fed each new [ActivitySnapshot] with [sync]. [onChange] is
/// told when the «done» notice ends on its own (its timer).
class DelegatedWorkRules {
  DelegatedWorkRules({this.onChange});

  final VoidCallback? onChange;

  /// The snapshot of the last [sync].
  ActivitySnapshot snapshot = const ActivitySnapshot();

  Timer? _hold;
  bool _done = false;
  bool _hadWork = false;
  int _lastTotal = 0;
  // F1: the exact children (stable keys) this group counted while it worked,
  // and how many of them the end credits. «terminaron» needs server terminal
  // evidence for EACH of them; absence, or terminal rows of another batch,
  // credit nothing.
  final Set<String> _countedIds = {};
  // Terminal evidence (and its completion time) of counted children, kept
  // when seen: a finished child may leave the roster (a new turn retires it)
  // while its siblings still work.
  final Map<String, DateTime?> _countedTerminal = {};
  int _lastBackground = 0;
  bool _countedSubagentWork = false;
  int _creditedTotal = 0;
  DateTime? _started;
  Duration? _elapsedAtDone;
  final Set<String> _acknowledged = {};
  final Set<String> _failures = {};
  final Set<String> _cancelled = {};

  /// Every child of the roster has its outcome from the server (completed,
  /// failed or stopped) and none is known only by its number. A stale roster
  /// flag (a reconnect, a cold resume) cannot put that outcome in doubt: the
  /// group is «✓ N subagentes terminados», never «Sin confirmar».
  bool get _childrenSettled {
    return snapshot.subagents.isNotEmpty &&
        !snapshot.passiveRemote &&
        snapshot.subagentGenericCount <= snapshot.subagents.length &&
        snapshot.subagents.every((a) => a.isTerminal);
  }

  /// A stale roster whose children all ended and none failed: it says so for
  /// as long as «Sin confirmar» would have stayed, instead of the doubt. A
  /// failure keeps its own «Falló» until it is seen.
  bool get _settledStale =>
      snapshot.subagentsStale &&
      _childrenSettled &&
      snapshot.backgroundCount == 0 &&
      !snapshot.subagents.any((a) => a.phase == SubagentActivityPhase.failed);

  /// S1: confirmed not active by this binding's fenced roster (the row stays,
  /// its outcome is unknown); never counted as occupation.
  bool _absent(SubagentActivity a) =>
      snapshot.subagentsAbsentConfirmed.contains(a.key);
  int get _absentCount => snapshot.subagents.where(_absent).length;

  bool get _unknown =>
      (snapshot.subagentsStale && snapshot.hasSubagents && !_childrenSettled) ||
      (snapshot.processesStale && snapshot.backgroundCount > 0) ||
      snapshot.subagents.any(
        (a) => a.phase == SubagentActivityPhase.unknown && !_absent(a),
      );
  bool get _working =>
      !_unknown &&
      (snapshot.subagentGroupCount.finished <
              snapshot.subagentCount - _absentCount ||
          snapshot.backgroundCount > 0);

  /// S1: nothing live, nothing unconfirmed, and some rows confirmed not
  /// active: «N subagentes · No activos · Resultado final no disponible».
  /// Not busy, no clock, no outcome.
  bool get _absentOnly =>
      !_unknown &&
      !_working &&
      _absentCount > 0 &&
      snapshot.backgroundCount == 0 &&
      snapshot.subagents.every((a) => a.isTerminal || _absent(a));

  void sync(
    ActivitySnapshot next, {
    required bool hidden,
    required Duration hold,
    DateTime Function()? clock,
  }) {
    snapshot = next;
    // Closing the group is a presentation choice, never terminal evidence.
    if (hidden) {
      _hold?.cancel();
      _countedIds.clear();
      _countedTerminal.clear();
      _countedSubagentWork = false;
      _hadWork = _done = false;
      _started = null;
      _acknowledged.addAll(_failures);
      _failures.clear();
      return;
    }
    // Server truth that a child completed retires its latched stop/failure.
    final completed = snapshot.subagents
        .where((a) => a.phase == SubagentActivityPhase.completed)
        .map((a) => a.key.stableId)
        .toSet();
    _failures.removeAll(completed);
    _cancelled.removeAll(completed);
    _cancelled.addAll(
      snapshot.subagents
          .where((a) => a.phase == SubagentActivityPhase.cancelled)
          .map((a) => a.key.stableId),
    );
    _failures.addAll(
      snapshot.subagents
          .where(
            (a) =>
                a.phase == SubagentActivityPhase.failed ||
                a.phase == SubagentActivityPhase.cancelled,
          )
          .map((a) => a.key.stableId)
          .where((id) => !_acknowledged.contains(id)),
    );
    if (_working) {
      _lastTotal = snapshot.subagentCount + snapshot.backgroundCount;
      _lastBackground = snapshot.backgroundCount;
      // Only live subagent work (or a number-only roster) is subagent work;
      // terminal rows of an earlier batch are not.
      _countedSubagentWork =
          _countedSubagentWork ||
          snapshot.subagents.any((a) => !a.isTerminal) ||
          snapshot.subagentGenericCount > snapshot.subagents.length;
      for (final a in snapshot.subagents) {
        final id = a.key.stableId;
        if (!a.isTerminal) {
          _countedIds.add(id);
          _countedTerminal.remove(id);
        } else if (_countedIds.contains(id)) {
          _countedTerminal[id] = a.details.completedAt ?? _countedTerminal[id];
        }
      }
      _started ??=
          snapshot.backgroundStartedAt ??
          snapshot.subagents
              .map((a) => a.details.startedAt)
              .whereType<DateTime>()
              .fold<DateTime?>(
                null,
                (first, at) => first == null || at.isBefore(first) ? at : first,
              ) ??
          (clock ?? DateTime.now)();
      _hadWork = true;
      _done = false;
      _hold?.cancel();
    } else if (_hadWork && !_unknown) {
      _hadWork = false;
      final began = _started;
      _started = null;
      final counted = {..._countedIds};
      final seenTerminal = {..._countedTerminal};
      final subagentWork = _countedSubagentWork;
      _countedIds.clear();
      _countedTerminal.clear();
      _countedSubagentWork = false;
      var credited = true;
      if (subagentWork) {
        // Each counted child needs terminal evidence: a terminal row in this
        // snapshot, or one seen earlier while the group worked.
        final byId = {for (final a in snapshot.subagents) a.key.stableId: a};
        final settled = <String, DateTime?>{
          for (final id in counted)
            if (byId[id] case final a? when a.isTerminal)
              id: a.details.completedAt ?? seenTerminal[id]
            else if (seenTerminal.containsKey(id))
              id: seenTerminal[id],
        };
        credited = counted.isNotEmpty && settled.length == counted.length;
        final ends = [for (final end in settled.values) ?end];
        // The clock runs to the latest server completion, never to «now»;
        // without a completion time for every child there is no clock.
        if (!credited || began == null || ends.length != settled.length) {
          _elapsedAtDone = null;
        } else {
          final last = ends.reduce((a, b) => a.isAfter(b) ? a : b);
          final span = last.difference(began);
          _elapsedAtDone = span.isNegative ? Duration.zero : span;
        }
        _creditedTotal = credited ? counted.length + _lastBackground : 0;
      } else {
        // Background processes only: unchanged.
        _elapsedAtDone = began == null
            ? null
            : (clock ?? DateTime.now)().difference(began);
        _creditedTotal = _lastTotal;
      }
      if (!credited) {
        _done = false;
        _hold?.cancel();
      }
      if (_failures.isEmpty && credited) {
        _done = true;
        _hold?.cancel();
        _hold = Timer(hold, () {
          _done = false;
          onChange?.call();
        });
      }
    }
  }

  /// The owner opened the work: the failures shown then are acknowledged.
  void acknowledge(Set<String> seen) {
    _acknowledged.addAll(seen);
    _failures.removeAll(seen);
  }

  /// Children whose failure or stop waits to be acknowledged.
  Set<String> get failures => Set.unmodifiable(_failures);

  /// Children stopped (not failed).
  Set<String> get cancelled => Set.unmodifiable(_cancelled);

  /// The work just ended: the «done» notice shows.
  bool get done => _done;

  /// The work runs.
  bool get working => _working;

  /// The roster or processes are unconfirmed.
  bool get unknown => _unknown;

  /// A stale roster whose children all ended, none failed.
  bool get settledStale => _settledStale;

  /// Only rows confirmed not active remain.
  bool get absentOnly => _absentOnly;

  /// Rows confirmed not active.
  int get absentCount => _absentCount;

  /// When the work started; null at rest.
  DateTime? get started => _started;

  /// How long the work took, when [done]; null without a clock.
  Duration? get elapsedAtDone => _elapsedAtDone;

  /// How many children and processes the «done» notice credits.
  int get creditedTotal => _creditedTotal;

  /// Stops the «done» timer.
  void dispose() => _hold?.cancel();
}
