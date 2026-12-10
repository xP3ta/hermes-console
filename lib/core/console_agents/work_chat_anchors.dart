// Where, in a profile's chat, it delegated each of its threads: the row of
// the turn whose steps include the `work_create` call that made it (the
// chat's own activity trace, `_activity_trace`), matched by time. The card
// of each delegated agent is drawn under that row (owner's design, 28 nov).
//
// Pure: transcript rows and threads in, anchors out. A thread whose call is
// not in the rows read (an older page, a turn still streaming, a thread made
// by hand from this chat) is «loose»: the chat shows it under its newest
// row, so it is never lost.
library;

import '../models/activity_snapshot.dart' show activityInstant;

/// How long after its `work_create` call a thread may have been made (the
/// plugin answers within the call; a bot's proposal is made when the turn
/// ends, §10.12).
const Duration workAnchorSlack = Duration(minutes: 10);

typedef WorkChatAnchors = ({
  Map<Map<String, dynamic>, List<String>> anchored,
  List<String> loose,
});

/// The anchors of [works] (id, `created_at` in epoch seconds) among
/// [messages] (newest first or oldest first: order does not matter).
/// [traceKey] is the key of the steps of an assistant row.
WorkChatAnchors workChatAnchors(
  List<Map<String, dynamic>> messages,
  List<({String id, double createdAt})> works, {
  required String traceKey,
}) {
  final calls = <({Map<String, dynamic> row, double at})>[];
  for (final row in messages) {
    if (row['role'] != 'assistant') continue;
    final trace = row[traceKey];
    if (trace is! List) continue;
    for (final step in trace) {
      if (step is! Map) continue;
      final label = step['label'];
      if (label is! String || !label.trim().endsWith('work_create')) continue;
      final at =
          activityInstant(step['timestamp']) ??
          activityInstant(row['timestamp']);
      calls.add((
        row: row,
        at: at == null ? 0 : at.millisecondsSinceEpoch / 1000,
      ));
    }
  }
  final anchored = Map<Map<String, dynamic>, List<String>>.identity();
  final loose = <String>[];
  final used = <int>{};
  for (final work in works) {
    var best = -1;
    var bestGap = double.infinity;
    for (var i = 0; i < calls.length; i++) {
      if (used.contains(i)) continue;
      final at = calls[i].at;
      if (at <= 0) continue;
      final gap = work.createdAt - at;
      if (gap < -60 || gap > workAnchorSlack.inSeconds) continue;
      if (gap.abs() < bestGap) {
        bestGap = gap.abs();
        best = i;
      }
    }
    if (best < 0) {
      loose.add(work.id);
      continue;
    }
    used.add(best);
    anchored.putIfAbsent(calls[best].row, () => []).add(work.id);
  }
  return (anchored: anchored, loose: loose);
}
