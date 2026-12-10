// Discussions paused at their message cap and the «Continuar» band.
//
// The rules are Hermes Desktop 0.23.4 `canonical-group-routed.tsx`
// (`pausedDiscussions`, `CanonicalGroupPausedRow`), which ccode copies in
// `src/hermes/rooms.ts::pausedDiscussions`: a `room.activity` event with
// status `bounded` is a pause; a Stop, a later Continue or pause of the same
// discussion, or a newer message of the person in its thread retires it; a
// discussion that used `max_continues` grants has no Continue left.
import 'package:flutter/material.dart';
import 'package:hermes_android/core/design/hicons.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../models/hosted_group_context.dart';
import '../../../models/hosted_groups.dart';
import '../../../theme/app_theme.dart';
import '../../../theme/hermes_tokens.dart';

const _continued = 'room.continued';
const _stopRequested = 'room.stop_requested';

bool _isBounded(HostedGroupEvent e) =>
    e.kind == 'room.activity' && e.activity.status == 'bounded';

/// `payload.discussion_event_id`; empty when the event names none.
String _discussionOf(HostedGroupEvent e) => e.activity.discussionId ?? '';

/// `payload.thread_id` of any kind (messages keep it on [HostedGroupEvent.
/// threadId], gateway events on their payload).
String _threadOf(HostedGroupEvent e) =>
    e.threadId ?? e.activity.threadId ?? '';

/// One pause as the room shows it: Desktop's [PausedDiscussion] plus
/// whether nothing moved it on except running out of Continues ([spent]:
/// the band says so instead of offering a dead button).
final class RoomPause {
  final PausedDiscussion paused;
  final bool spent;

  const RoomPause(this.paused, {required this.spent});
}

/// Every `bounded` pause in [events], keyed by its seq (two linear passes,
/// as Desktop does).
Map<int, RoomPause> roomPausedDiscussions(
  List<HostedGroupEvent> events,
  int maxContinues,
) {
  final ordered = [...events]..sort((a, b) => a.sequence - b.sequence);
  // Forward: each pause's message count before it, and each discussion's
  // Continue total.
  final said = <String, int>{};
  final grants = <String, int>{};
  final counts = <int, int>{};
  for (final e in ordered) {
    final d = _discussionOf(e);
    if (d.isEmpty) continue;
    if (e.kind == 'message.member') said[d] = (said[d] ?? 0) + 1;
    if (e.kind == _continued) grants[d] = (grants[d] ?? 0) + 1;
    if (_isBounded(e)) counts[e.sequence] = said[d] ?? 0;
  }
  // Backward: the pauses something later moved on.
  final moved = <int>{};
  final laterDiscussions = <String>{};
  final laterThreads = <String>{};
  var laterStop = false;
  for (var i = ordered.length - 1; i >= 0; i--) {
    final e = ordered[i];
    final d = _discussionOf(e);
    final thread = _threadOf(e);
    if (_isBounded(e) &&
        (laterStop ||
            laterDiscussions.contains(d) ||
            (thread.isNotEmpty && laterThreads.contains(thread)))) {
      moved.add(e.sequence);
    }
    if (e.kind == _stopRequested) laterStop = true;
    if (d.isNotEmpty && (e.kind == _continued || _isBounded(e))) {
      laterDiscussions.add(d);
    }
    if (e.kind == 'message.user' && thread.isNotEmpty) {
      laterThreads.add(thread);
    }
  }
  // A Stop, or a newer user message in its thread, after the discussion's
  // own message fences it for good (the gateway refuses that Continue).
  var lastStop = 0;
  final sourceSeq = <String, int>{};
  final lastUserInThread = <String, int>{};
  for (final e in ordered) {
    if (e.kind == _stopRequested) lastStop = e.sequence;
    if (e.kind == 'message.user') {
      sourceSeq[e.eventId] = e.sequence;
      final thread = _threadOf(e);
      if (thread.isNotEmpty) lastUserInThread[thread] = e.sequence;
    }
  }
  final out = <int, RoomPause>{};
  for (final e in ordered) {
    if (!_isBounded(e)) continue;
    final d = _discussionOf(e);
    final thread = _threadOf(e);
    final source = sourceSeq[d] ?? e.sequence;
    final fenced =
        lastStop > source ||
        (thread.isNotEmpty && (lastUserInThread[thread] ?? 0) > source);
    final live = d.isNotEmpty && !fenced && !moved.contains(e.sequence);
    final left = (grants[d] ?? 0) < maxContinues;
    out[e.sequence] = RoomPause(
      PausedDiscussion(
        pausedAtSeq: e.sequence,
        discussionEventId: d,
        threadId: thread.isEmpty ? null : thread,
        messageCount: counts[e.sequence] ?? 0,
        actionable: live && left,
      ),
      spent: live && !left,
    );
  }
  return out;
}

/// The pause the room's band shows: the newest one that still means
/// something (Continue left, or spent), or null.
RoomPause? roomOpenPause(List<HostedGroupEvent> events, int maxContinues) {
  RoomPause? newest;
  for (final pause in roomPausedDiscussions(events, maxContinues).values) {
    if (!pause.paused.actionable && !pause.spent) continue;
    if (newest == null ||
        pause.paused.pausedAtSeq > newest.paused.pausedAtSeq) {
      newest = pause;
    }
  }
  return newest;
}

/// «Paused after N messages» with Continue and Stop while the pause is the
/// discussion's latest word (Desktop `CanonicalGroupPausedRow`). [onContinue]
/// null: this Hermes offers no Continue; [busy]: a Continue is in flight.
class RoomPausedBand extends StatelessWidget {
  final RoomPause pause;
  final bool busy;
  final bool stopping;
  final VoidCallback? onContinue;
  final VoidCallback? onStop;

  const RoomPausedBand({
    super.key,
    required this.pause,
    this.busy = false,
    this.stopping = false,
    this.onContinue,
    this.onStop,
  });

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final paused = pause.paused;
    return Container(
      key: ValueKey('room-paused-${paused.pausedAtSeq}'),
      margin: const EdgeInsets.fromLTRB(
        HermesSpace.x3,
        HermesSpace.x2,
        HermesSpace.x3,
        HermesSpace.x1,
      ),
      padding: const EdgeInsets.fromLTRB(HermesSpace.x3, HermesSpace.x2, HermesSpace.x2, HermesSpace.x2),
      decoration: BoxDecoration(
        color: colors.surfaceVariant,
        borderRadius: BorderRadius.circular(HermesRadius.control),
      ),
      child: Row(
        children: [
          Icon(
            HIcons.pause_circle_outline_rounded,
            size: 18,
            color: colors.textSecondary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  s.roomPausedAfter(paused.messageCount),
                  key: const ValueKey('room-paused-text'),
                  style: TextStyle(
                    fontSize: HermesType.supportSize,
                    color: colors.textPrimary,
                  ),
                ),
                if (pause.spent)
                  Text(
                    s.roomContinueSpent,
                    key: const ValueKey('room-paused-spent'),
                    style: TextStyle(fontSize: 11, color: colors.textSecondary),
                  ),
              ],
            ),
          ),
          if (paused.actionable && onContinue != null)
            TextButton(
              key: const ValueKey('room-paused-continue'),
              onPressed: busy || stopping ? null : onContinue,
              style: TextButton.styleFrom(minimumSize: const Size(0, 40)),
              child: Text(s.roomContinue),
            ),
          if (paused.actionable && onStop != null)
            TextButton(
              key: const ValueKey('room-paused-stop'),
              onPressed: stopping ? null : onStop,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 40),
                foregroundColor: colors.textSecondary,
              ),
              child: Text(s.roomStopConfirm),
            ),
        ],
      ),
    );
  }
}
