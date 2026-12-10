// The rules a new hosted room follows before `groups.create` is sent, and
// the team settings that go right after it.
//
// Copied from ccode `src/hermes/rooms.ts` (`MIN_MEMBERS`/`MAX_MEMBERS`,
// `seatableBots`, `defaultRoomName`) and `src/hermes/client.ts::roomCreate`
// (create first, then `groups.context` only when something was asked for),
// which follow Hermes Desktop 0.23.4 `create-dialog.tsx` (2 to
// `GROUP_CHAT_MAX_MEMBERS` = 6 bots, peers included; an empty name is the
// members' names joined by ", ").
import '../../../models/agent_profile.dart';
import '../../../models/hosted_group_context.dart';
import '../../../models/hosted_groups.dart';

/// Desktop `create-dialog.tsx`: `selected.length >= 2`.
const int roomCreateMinMembers = 2;

/// Desktop `group-chat.ts` `GROUP_CHAT_MAX_MEMBERS`.
const int roomCreateMaxMembers = 6;

/// `session_rules/hosted_rooms.py` name limit (ccode `MAX_NAME_CHARS`).
const int roomNameMaxChars = 200;

/// The name a room gets when the person leaves it empty: its members'
/// names, cut at [roomNameMaxChars] with an ellipsis (ccode
/// `defaultRoomName`).
String defaultRoomName(Iterable<String> names) {
  final all = names
      .map((name) => name.trim())
      .where((name) => name.isNotEmpty)
      .join(', ');
  final runes = all.runes.toList();
  if (runes.length <= roomNameMaxChars) return all;
  final head = String.fromCharCodes(runes.take(roomNameMaxChars - 1));
  return '${head.replaceFirst(RegExp(r'[,\s]+$'), '')}…';
}

/// The bots a new room may seat: those Hermes lists in
/// `seatable_profiles`, or every bot when it lists none (ccode
/// `seatableBots`, Desktop `seatableGroupBots`).
List<AgentProfile> seatableRoomProfiles(
  List<AgentProfile> profiles,
  GroupsCapabilities? capabilities,
) {
  if (capabilities?.seatableProfiles == null) return profiles;
  return [
    for (final profile in profiles)
      if (capabilities!.canSeat(profile.name)) profile,
  ];
}

/// Whether [count] seats (local bots and peers together, as Desktop counts
/// them) can form a room.
bool roomMemberCountOk(int count) =>
    count >= roomCreateMinMembers && count <= roomCreateMaxMembers;

/// The team settings asked for in the create form: who answers (everyone,
/// or one picked bot as lead; ccode offers no `auto` at creation) and what
/// the room is for.
final class RoomCreateTeam {
  /// Profile of the picked lead; null: everyone answers.
  final String? leadProfile;
  final String purpose;

  const RoomCreateTeam({this.leadProfile, this.purpose = ''});

  static const none = RoomCreateTeam();

  /// Something to send after `groups.create` (ccode `roomCreate`: words or
  /// a routing other than everyone).
  bool get wanted =>
      normalizeRoomPurpose(purpose).isNotEmpty ||
      (leadProfile?.trim().isNotEmpty ?? false);
}

/// The `groups.context` call to make for the room just created, or null when
/// nothing was asked for. The lead is named by the member id Hermes gave it
/// in [created] (member ids are minted per create, never the profile): the
/// local seat whose handle is the profile, as `HostedGroupCreateMember.
/// localProfile` seats it. Null [RoomContextPlan.leadMemberId] with a lead
/// asked means the seat is not in the room Hermes answered.
final class RoomContextPlan {
  final String purpose;
  final RoomRouting? routing;
  final String? leadMemberId;

  /// A lead was asked for but this Hermes cannot route (no `lead` in
  /// `routing_modes`), or its seat was not found: purpose only is sent and
  /// the person is told the lead was not kept.
  final bool leadDropped;

  const RoomContextPlan({
    required this.purpose,
    required this.routing,
    required this.leadMemberId,
    required this.leadDropped,
  });

  /// Nothing to send at all (a dropped lead and no purpose).
  bool get empty => normalizeRoomPurpose(purpose).isEmpty && routing == null;
}

RoomContextPlan? roomCreateContextPlan(
  RoomCreateTeam team,
  HostedGroupRoom created, {
  Iterable<String>? routingModes,
}) {
  if (!team.wanted) return null;
  final lead = team.leadProfile?.trim() ?? '';
  String? leadMemberId;
  var dropped = false;
  if (lead.isNotEmpty) {
    final accepted = routingModes ?? const ['everyone', 'lead'];
    for (final member in created.members) {
      if (member.handle == lead) {
        leadMemberId = member.memberId;
        break;
      }
    }
    if (leadMemberId == null || !accepted.contains(RoomRouting.lead.wire)) {
      leadMemberId = null;
      dropped = true;
    }
  }
  return RoomContextPlan(
    purpose: normalizeRoomPurpose(team.purpose),
    routing: leadMemberId == null ? null : RoomRouting.lead,
    leadMemberId: leadMemberId,
    leadDropped: dropped,
  );
}
