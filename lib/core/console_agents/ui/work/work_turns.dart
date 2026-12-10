// The turns of a Hilo: each agent's session cut at every message it was
// given, then all put in one order. A finished turn is shown folded; the one
// in progress, live.
library;

import '../../agent_timeline.dart';

/// What one agent's session holds.
typedef WorkSessionView = ({
  String session,
  List<AgentTimelineItem> items,
  bool running,
  String streaming,
});

final class WorkTurn {
  WorkTurn({
    required this.session,
    required this.index,
    this.asked,
    this.live = false,
    this.streaming = '',
  });

  final String session;

  /// Position of the turn inside its session.
  final int index;

  /// The message that started it; null for what came before any.
  final AgentUserItem? asked;

  /// Everything the agent did and said after [asked].
  final List<AgentTimelineItem> items = [];

  /// In progress.
  bool live;

  /// The answer being written.
  String streaming;

  /// Shallow copy with updated live [nextStreaming] text so a live card can
  /// repaint on streaming deltas without mutating cached structural turns.
  WorkTurn withStreaming(String nextStreaming) {
    if (nextStreaming == streaming) return this;
    final copy = WorkTurn(
      session: session,
      index: index,
      asked: asked,
      live: live,
      streaming: nextStreaming,
    );
    copy.items.addAll(items);
    return copy;
  }

  /// Stable across rebuilds.
  String get key => '$session/${asked?.key ?? 'start'}';

  double get startedAt => asked?.at ?? (items.isEmpty ? 0 : items.first.at);

  List<AgentStepItem> get steps => [
    for (final item in items)
      if (item is AgentStepItem) item,
  ];

  /// Seconds it took, when the events carry times.
  int? get seconds {
    final start = startedAt;
    if (start <= 0) return null;
    var end = start;
    for (final item in items) {
      var at = item.at;
      if (item is AgentStepItem) {
        at += (item.step.duration?.inMilliseconds ?? 0) / 1000;
      }
      if (at > end) end = at;
    }
    return (end - start).round();
  }
}

/// Every session's turns, ordered by when they began. A session in progress
/// has its last turn live (an empty one when nothing was read yet).
List<WorkTurn> buildTurns(Iterable<WorkSessionView> sessions) =>
    orderTurns([for (final view in sessions) sessionTurns(view)]);

/// One session's turns, oldest first; the last is live while it runs.
List<WorkTurn> sessionTurns(WorkSessionView view) {
  final turns = <WorkTurn>[];
  for (final item in view.items) {
    if (item is AgentUserItem) {
      turns.add(
        WorkTurn(session: view.session, index: turns.length, asked: item),
      );
      continue;
    }
    if (turns.isEmpty) {
      turns.add(WorkTurn(session: view.session, index: 0));
    }
    turns.last.items.add(item);
  }
  if (view.running || view.streaming.isNotEmpty) {
    if (turns.isEmpty) {
      turns.add(WorkTurn(session: view.session, index: 0));
    }
    turns.last
      ..live = true
      ..streaming = view.streaming;
  }
  return turns;
}

/// The turns of several sessions in one order: by when each began, a live
/// one without a time yet last, ties in the sessions' order.
List<WorkTurn> orderTurns(List<List<WorkTurn>> sessions) {
  final all = <({WorkTurn turn, int order})>[];
  var order = 0;
  for (final turns in sessions) {
    for (final turn in turns) {
      all.add((turn: turn, order: order++));
    }
  }
  all.sort((a, b) {
    // A live turn without a time yet is the newest.
    double time(WorkTurn t) =>
        t.startedAt <= 0 && t.live ? double.infinity : t.startedAt;
    final byTime = time(a.turn).compareTo(time(b.turn));
    return byTime != 0 ? byTime : a.order.compareTo(b.order);
  });
  return [for (final entry in all) entry.turn];
}

/// One session as [WorkTurnsCache] reads it: its [items] are asked for only
/// when it changed.
typedef WorkSessionSource = ({
  String session,
  int revision,
  bool running,
  String streaming,
  List<AgentTimelineItem> Function() items,
});

/// The turns of a thread while its agents stream (security review finding
/// 13): a session's turns are cut again only when that session changed
/// ([WorkSessionSource.revision], what it is writing or whether it runs);
/// the others keep theirs, the same objects, and their items are not read.
final class WorkTurnsCache {
  final Map<String, _CutSession> _bySession = {};

  /// Sessions whose turns were cut again, all told (for tests).
  int rebuilt = 0;

  List<WorkTurn> turnsOf(Iterable<WorkSessionSource> sessions) {
    final seen = <String>{};
    final lists = <List<WorkTurn>>[];
    for (final source in sessions) {
      seen.add(source.session);
      final kept = _bySession[source.session];
      if (kept != null &&
          kept.revision == source.revision &&
          kept.running == source.running &&
          kept.streaming == source.streaming) {
        lists.add(kept.turns);
        continue;
      }
      final turns = sessionTurns((
        session: source.session,
        items: source.items(),
        running: source.running,
        streaming: source.streaming,
      ));
      rebuilt++;
      _bySession[source.session] = _CutSession(
        source.revision,
        source.running,
        source.streaming,
        turns,
      );
      lists.add(turns);
    }
    _bySession.removeWhere((session, _) => !seen.contains(session));
    return orderTurns(lists);
  }
}

final class _CutSession {
  const _CutSession(this.revision, this.running, this.streaming, this.turns);

  final int revision;
  final bool running;
  final String streaming;
  final List<WorkTurn> turns;
}
