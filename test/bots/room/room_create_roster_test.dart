import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/bots/ui/room/room_create_roster.dart';
import 'package:hermes_android/core/models/agent_profile.dart';
import 'package:hermes_android/core/models/hosted_group_context.dart';
import 'package:hermes_android/core/models/hosted_groups.dart';

import 'room_fixtures.dart';

/// Rules of a new room before `groups.create` and the settings right after
/// it: ccode `src/hermes/rooms.ts` (`seatableBots`, `defaultRoomName`,
/// `MIN_MEMBERS`/`MAX_MEMBERS`) and `client.ts::roomCreate`, which follow
/// Hermes Desktop 0.23.4 `create-dialog.tsx`.
GroupsCapabilities _caps({List<String>? seatable}) =>
    GroupsCapabilities.tryParse({
      'protocol_version': 1,
      'methods': ['groups.capabilities', 'groups.create', 'groups.context'],
      'driver': true,
      'max_log_limit': 200,
      'seatable_profiles': ?seatable,
    }, connectionId: 'c1', generation: 3)!;

void main() {
  group('default room name', () {
    test("the members' names joined by a comma", () {
      expect(defaultRoomName(['Ada', ' Linus ', '']), 'Ada, Linus');
      expect(defaultRoomName(const []), '');
    });

    test('cut at 200 characters with an ellipsis, never a trailing comma', () {
      final long = defaultRoomName(List.filled(60, 'abcd'));
      expect(long.runes.length, lessThanOrEqualTo(roomNameMaxChars));
      expect(long.endsWith('…'), isTrue);
      expect(long.contains(',…'), isFalse);
    });
  });

  group('seatable profiles', () {
    const profiles = [
      AgentProfile(name: 'builder'),
      AgentProfile(name: 'reviewer'),
      AgentProfile(name: 'radar'),
    ];

    test('only those Hermes lists may sit', () {
      expect(
        [
          for (final p in seatableRoomProfiles(
            profiles,
            _caps(seatable: ['builder', 'radar']),
          ))
            p.name,
        ],
        ['builder', 'radar'],
      );
    });

    test('no list (older Hermes) or no capabilities: every bot', () {
      expect(seatableRoomProfiles(profiles, _caps()), profiles);
      expect(seatableRoomProfiles(profiles, null), profiles);
    });
  });

  test('2 to 6 seats, peers included', () {
    expect(roomMemberCountOk(1), isFalse);
    expect(roomMemberCountOk(2), isTrue);
    expect(roomMemberCountOk(6), isTrue);
    expect(roomMemberCountOk(7), isFalse);
  });

  group('settings after create', () {
    // Member ids are minted per create: the lead is found by its handle.
    final created = buildRoom(
      members: [
        memberJson('member-n1', 'builder'),
        memberJson('member-n2', 'reviewer'),
      ],
    );

    test('nothing asked: nothing sent', () {
      expect(roomCreateContextPlan(RoomCreateTeam.none, created), isNull);
      expect(
        roomCreateContextPlan(const RoomCreateTeam(purpose: '   '), created),
        isNull,
      );
    });

    test('a lead is named by the member id Hermes gave it', () {
      final plan = roomCreateContextPlan(
        const RoomCreateTeam(leadProfile: 'reviewer', purpose: ' ship  it '),
        created,
      )!;
      expect(plan.routing, RoomRouting.lead);
      expect(plan.leadMemberId, 'member-n2');
      expect(plan.purpose, 'ship it');
      expect(plan.leadDropped, isFalse);
    });

    test('purpose only: no routing sent (the room keeps everyone)', () {
      final plan = roomCreateContextPlan(
        const RoomCreateTeam(purpose: 'Release 1.5'),
        created,
      )!;
      expect(plan.routing, isNull);
      expect(plan.leadMemberId, isNull);
      expect(plan.leadDropped, isFalse);
    });

    test('a lead this Hermes cannot keep is said, purpose still sent', () {
      final noLead = roomCreateContextPlan(
        const RoomCreateTeam(leadProfile: 'builder', purpose: 'p'),
        created,
        routingModes: const ['everyone'],
      )!;
      expect(noLead.routing, isNull);
      expect(noLead.leadDropped, isTrue);
      expect(noLead.empty, isFalse);

      final gone = roomCreateContextPlan(
        const RoomCreateTeam(leadProfile: 'ghost'),
        created,
      )!;
      expect(gone.leadDropped, isTrue);
      expect(gone.empty, isTrue);
    });
  });
}
