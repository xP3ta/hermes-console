import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/bots/ui/room/room_team_settings_sheet.dart';
import 'package:hermes_android/core/models/hosted_group_context.dart';
import 'package:hermes_android/core/models/hosted_groups.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import 'room_fixtures.dart';

/// Team settings (`groups.context`), as ccode `RoomSettings.tsx::TeamDialog`
/// and Hermes Desktop 0.23.4 `canonical-group-room-settings.tsx` show them.
final _room = buildRoom(
  members: [
    memberJson('m-ada', 'ada', displayName: 'Ada'),
    memberJson('m-linus', 'linus', displayName: 'Linus'),
  ],
);

HostedGroupStateRead _read({
  RoomContext? context = const RoomContext(purpose: 'Ship', notes: 'Rules'),
  List<String>? routingModes,
}) => HostedGroupStateRead(
  room: _room,
  driverStatus: RoomDriverStatus.tryParse({
    'running': true,
    'working': false,
    'blocked': false,
    'counts': const <String, int>{},
    'pending_actions': const <Object>[],
    'routing_modes': ?routingModes,
  }),
  context: context,
  changeEvents: false,
);

Future<List<RoomTeamSave>> _open(
  WidgetTester tester, {
  HostedGroupStateRead? read,
  bool canSave = true,
  bool failFirst = false,
  List<bool>? results,
}) async {
  final saves = <RoomTeamSave>[];
  var failures = failFirst ? 1 : 0;
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: Strings.localizationsDelegates,
      supportedLocales: Strings.supportedLocales,
      locale: const Locale('es'),
      theme: AppTheme.hermesRedDark,
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            key: const ValueKey('open'),
            onPressed: () async {
              final saved = await showRoomTeamSettingsSheet(
                context,
                room: _room,
                load: () async => read ?? _read(),
                profileFor: (_) => null,
                onSave: canSave
                    ? (save) async {
                        saves.add(save);
                        if (failures > 0) {
                          failures--;
                          throw StateError('timeout');
                        }
                      }
                    : null,
              );
              results?.add(saved);
            },
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const ValueKey('open')));
  await tester.pumpAndSettle();
  return saves;
}

void main() {
  test('routing picker values (ccode routingValue)', () {
    expect(roomRoutingValue(RoomRouting.everyone, ''), 'everyone');
    expect(roomRoutingValue(RoomRouting.auto, ''), 'auto');
    expect(roomRoutingValue(RoomRouting.lead, 'auto'), 'member:auto');
    expect(roomRoutingFromValue('member:auto'), (
      routing: RoomRouting.lead,
      lead: 'auto',
    ));
    expect(roomRoutingFromValue('auto').routing, RoomRouting.auto);
    expect(roomRoutingFromValue('everyone').routing, RoomRouting.everyone);
  });

  test('event ids are valid hosted-room identifiers', () {
    final id = newRoomContextEventId();
    expect(RegExp(r'^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$').hasMatch(id), isTrue);
    expect(newRoomContextEventId(), isNot(id));
  });

  testWidgets('shows the room settings and saves a lead by member id', (
    tester,
  ) async {
    final results = <bool>[];
    final saves = await _open(tester, results: results);
    expect(find.byKey(const ValueKey('room-team-settings')), findsOneWidget);
    expect(find.text('Ship'), findsOneWidget);
    expect(find.text('Rules'), findsOneWidget);
    // Everyone and one lead per member; no `auto` without routing_modes.
    expect(find.byKey(const ValueKey('room-team-route-everyone')), findsOneWidget);
    expect(find.byKey(const ValueKey('room-team-route-auto')), findsNothing);
    expect(find.text('Dirige Ada'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('room-team-route-member:m-ada')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('room-team-save')));
    await tester.pumpAndSettle();
    expect(saves, hasLength(1));
    expect(saves.single.routing, RoomRouting.lead);
    expect(saves.single.leadMemberId, 'm-ada');
    expect(saves.single.purpose, 'Ship');
    expect(saves.single.notes, 'Rules');
    expect(results, [true]);
  });

  testWidgets('auto is offered only when the runtime lists it', (tester) async {
    await _open(tester, read: _read(routingModes: ['everyone', 'lead', 'auto']));
    expect(find.byKey(const ValueKey('room-team-route-auto')), findsOneWidget);
  });

  testWidgets('notes over 4096 bytes block the save and say why', (
    tester,
  ) async {
    final saves = await _open(tester);
    await tester.enterText(
      find.byKey(const ValueKey('room-team-notes')),
      'ñ' * 2049,
    );
    await tester.pump();
    expect(find.text('Las notas superan los 4096 bytes'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('room-team-save')));
    await tester.pumpAndSettle();
    expect(saves, isEmpty);
  });

  testWidgets('the same save retried keeps its event id; an edit makes a '
      'new one', (tester) async {
    final saves = await _open(tester, failFirst: true);
    await tester.enterText(find.byKey(const ValueKey('room-team-purpose')), 'A');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('room-team-save')));
    await tester.pumpAndSettle();
    // Refused: still on the page, with what was typed.
    expect(find.byKey(const ValueKey('room-team-save-failed')), findsOneWidget);
    expect(find.text('A'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('room-team-save')));
    await tester.pumpAndSettle();
    expect(saves, hasLength(2));
    expect(saves[1].eventId, saves[0].eventId);

    await tester.tap(find.byKey(const ValueKey('open')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('room-team-purpose')), 'B');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('room-team-save')));
    await tester.pumpAndSettle();
    expect(saves, hasLength(3));
    expect(saves[2].eventId, isNot(saves[0].eventId));
  });

  testWidgets('a routing Console does not know is kept: none is sent', (
    tester,
  ) async {
    final saves = await _open(
      tester,
      read: _read(
        context: RoomContext.tryParse({
          'purpose': '',
          'notes': '',
          'routing': 'round-robin',
        }),
      ),
    );
    await tester.enterText(find.byKey(const ValueKey('room-team-purpose')), 'P');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('room-team-save')));
    await tester.pumpAndSettle();
    expect(saves.single.routing, isNull);
    expect(saves.single.leadMemberId, isNull);
  });

  testWidgets('an untouched routing picker sends no routing (the room keeps '
      'its own)', (tester) async {
    final saves = await _open(
      tester,
      read: _read(
        context: const RoomContext(
          purpose: 'Ship',
          notes: '',
          routing: RoomRouting.lead,
          routingWire: 'lead',
          leadMemberId: 'm-linus',
        ),
      ),
    );
    expect(find.text('Dirige Linus'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('room-team-purpose')), 'P');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('room-team-save')));
    await tester.pumpAndSettle();
    expect(saves.single.purpose, 'P');
    expect(saves.single.routing, isNull);
    expect(saves.single.leadMemberId, isNull);
  });

  testWidgets('a Hermes that keeps no settings says so, nothing to save', (
    tester,
  ) async {
    await _open(tester, read: _read(context: null));
    expect(find.byKey(const ValueKey('room-team-unavailable')), findsOneWidget);
    expect(find.byKey(const ValueKey('room-team-purpose')), findsNothing);
  });
}
