// Team settings of a hosted room (`groups.context`) and the paused
// discussions `groups.continue` reopens.
//
// Wire: `tui_gateway/contracts/groups_bot_relay.py` (`RoomContext`,
// `GroupsContextParams`, `GroupsContinueParams`) in Hermes Agent 0.23.4.
// Rules: `session_rules/hosted_rooms.py::validate_context`, which is what the
// server enforces; ccode copies them in `src/hermes/rooms.ts`
// (`contextProblem`).
import 'dart:convert';

import 'hosted_groups.dart';

/// Who answers a message that names no member
/// (`session_rules/hosted_rooms.py` `ROUTING_MODES`).
enum RoomRouting {
  /// Every member answers (the default).
  everyone('everyone'),

  /// The lead reads each new message and hands it on
  /// (`gateway/hosted_room_lead.py`).
  lead('lead'),

  /// One router call picks who answers (`room.routed`); 0.23+ only.
  auto('auto');

  const RoomRouting(this.wire);

  final String wire;

  static RoomRouting? fromWire(Object? value) {
    for (final routing in values) {
      if (routing.wire == value) return routing;
    }
    return null;
  }
}

/// Server limits (`session_rules/hosted_rooms.py`).
const int roomPurposeMaxChars = 500;
const int roomNotesMaxBytes = 4 * 1024;

/// Why a team-settings edit would be refused, or why it cannot be sent.
enum RoomContextProblem {
  /// More than [roomPurposeMaxChars] characters once whitespace is collapsed.
  purposeTooLong,

  /// More than [roomNotesMaxBytes] UTF-8 bytes once trimmed.
  notesTooLong,

  /// Lead routing without a seated member as lead.
  leadMissing,

  /// The gateway does not list this routing in `routing_modes`.
  routingUnsupported,
}

/// The purpose as the server stores it: runs of whitespace collapsed to one
/// space and trimmed (`" ".join(purpose.split())`).
String normalizeRoomPurpose(String purpose) =>
    purpose.split(RegExp(r'\s+')).where((word) => word.isNotEmpty).join(' ');

/// The notes as the server stores them (`notes.strip()`).
String normalizeRoomNotes(String notes) => notes.trim();

/// The server's own checks, in its order, before anything is sent.
/// [seatedMemberIds] are the room's members; [acceptedRoutings] is
/// `driver_status.routing_modes` when the gateway sends it.
RoomContextProblem? roomContextProblem({
  required String purpose,
  required String notes,
  RoomRouting? routing,
  String? leadMemberId,
  Iterable<String> seatedMemberIds = const [],
  Iterable<String>? acceptedRoutings,
}) {
  // Python counts code points, not UTF-16 units.
  if (normalizeRoomPurpose(purpose).runes.length > roomPurposeMaxChars) {
    return RoomContextProblem.purposeTooLong;
  }
  if (utf8.encode(normalizeRoomNotes(notes)).length > roomNotesMaxBytes) {
    return RoomContextProblem.notesTooLong;
  }
  if (routing == null) return null;
  final accepted = acceptedRoutings ?? const ['everyone', 'lead'];
  if (!accepted.contains(routing.wire)) {
    return RoomContextProblem.routingUnsupported;
  }
  if (routing == RoomRouting.lead) {
    final lead = leadMemberId?.trim() ?? '';
    if (lead.isEmpty || !seatedMemberIds.contains(lead)) {
      return RoomContextProblem.leadMissing;
    }
  }
  return null;
}

/// `groups.state.context` / `groups.context` `context`: what every member's
/// turn carries. A room without a settings event reads as the empty record.
final class RoomContext {
  final String purpose;
  final String notes;

  /// Null when the gateway sent a routing Console does not know.
  final RoomRouting? routing;

  /// The raw routing as sent (kept so an unknown value is never rewritten).
  final String routingWire;

  /// Empty unless [routing] is [RoomRouting.lead].
  final String leadMemberId;

  const RoomContext({
    required this.purpose,
    required this.notes,
    this.routing = RoomRouting.everyone,
    this.routingWire = 'everyone',
    this.leadMemberId = '',
  });

  static const empty = RoomContext(purpose: '', notes: '');

  bool get isEmpty =>
      purpose.isEmpty &&
      notes.isEmpty &&
      routing == RoomRouting.everyone &&
      leadMemberId.isEmpty;

  /// Tolerant reader: `purpose` and `notes` are required strings (the
  /// contract's `required`); `routing` defaults to `everyone` and
  /// `lead_member_id` to empty, as the contract defaults them. Anything else
  /// yields null so a caller can tell "no settings support" from "empty".
  static RoomContext? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final purpose = raw['purpose'];
    final notes = raw['notes'];
    if (purpose is! String || notes is! String) return null;
    final rawRouting = raw['routing'];
    final routingWire = rawRouting is String && rawRouting.isNotEmpty
        ? rawRouting
        : 'everyone';
    final lead = raw['lead_member_id'];
    return RoomContext(
      purpose: purpose,
      notes: notes,
      routing: RoomRouting.fromWire(routingWire),
      routingWire: routingWire,
      leadMemberId: lead is String ? lead : '',
    );
  }

  @override
  bool operator ==(Object other) =>
      other is RoomContext &&
      other.purpose == purpose &&
      other.notes == notes &&
      other.routingWire == routingWire &&
      other.leadMemberId == leadMemberId;

  @override
  int get hashCode => Object.hash(purpose, notes, routingWire, leadMemberId);
}

/// One discussion paused at its message cap (`room.activity` with status
/// `bounded`), as Hermes Desktop lists them
/// (`canonical-group-routed.tsx::pausedDiscussions`) and ccode copies
/// (`src/hermes/rooms.ts::pausedDiscussions`). Deriving them from the log is
/// the room screen's job; this is the value it hands to `groups.continue`.
final class PausedDiscussion {
  /// Sequence of the `bounded` event that paused it.
  final int pausedAtSeq;

  /// The user message that opened the discussion: the
  /// `discussion_event_id` `groups.continue` takes.
  final String discussionEventId;

  /// The thread the discussion lives in, when the log names one.
  final String? threadId;

  /// Member messages the discussion produced before it paused.
  final int messageCount;

  /// Continue still means something: no Stop, no newer user message in its
  /// thread, no later pause or Continue of it, and continues left.
  final bool actionable;

  const PausedDiscussion({
    required this.pausedAtSeq,
    required this.discussionEventId,
    required this.messageCount,
    required this.actionable,
    this.threadId,
  });

  @override
  bool operator ==(Object other) =>
      other is PausedDiscussion &&
      other.pausedAtSeq == pausedAtSeq &&
      other.discussionEventId == discussionEventId &&
      other.threadId == threadId &&
      other.messageCount == messageCount &&
      other.actionable == actionable;

  @override
  int get hashCode => Object.hash(
    pausedAtSeq,
    discussionEventId,
    threadId,
    messageCount,
    actionable,
  );
}

/// A `groups.state` read with the room's team settings.
/// [context] is null when the gateway sends none (no `groups.context`
/// support, or a room it keeps no settings for); never invented.
final class HostedGroupStateRead {
  final HostedGroupRoom room;
  final RoomDriverStatus? driverStatus;
  final RoomContext? context;
  final bool changeEvents;

  const HostedGroupStateRead({
    required this.room,
    required this.driverStatus,
    required this.context,
    required this.changeEvents,
  });
}
