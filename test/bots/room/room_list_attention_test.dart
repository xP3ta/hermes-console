import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/bots/state/attention.dart';
import 'package:hermes_android/core/bots/ui/roster/dots_home_view.dart';
import 'package:hermes_android/core/bots/ui/roster/roster_model.dart';
import 'package:hermes_android/core/models/hosted_groups.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import 'room_fixtures.dart';

/// Unread and "needs you" on the room list: the same marker the room's
/// "new since you left" divider reads (`lastSeenSeq`, replies from others
/// only) and the attention the room derives, as ccode `roomAttention`
/// (`src/hermes/rooms.ts`) counts it with `seenSeq`.
void main() {
  final seq = EventSeq();
  final u = seq.user('@builder @review mirad esto'); // 1
  final d = u['event_id'] as String;
  final log = buildLog([
    u,
    seq.member('m-builder', 'builder', 'hecho', d), // 2
    seq.user('gracias'), // 3
    seq.member('m-review', 'review', 'visto', d), // 4
    seq.member('m-lead', 'lead', 'listo', d), // 5
  ]);
  final room = buildRoom(latestSeq: log.latestSeq);

  RoomRosterEntry row({
    int? seen,
    List<HostedGroupLogPage?>? logs,
    RoomDriverStatus? status,
  }) {
    final hosted = HostedGroupsSnapshot(
      rooms: [room],
      logs: logs ?? [log],
      driverStatuses: {roomId: ?status},
    );
    return RoomRosterEntry.build(
      hosted: hosted,
      attention: AttentionSummary.fromSnapshot(hosted),
      seenSeqFor: (_) => seen,
    ).single;
  }

  test('members\' messages after the marker, never the owner\'s own', () {
    expect(row(seen: 2).unread, 2);
    expect(row(seen: 4).unread, 1);
    expect(row(seen: 5).unread, 0);
  });

  test('no marker (never opened here) or no log read: no number', () {
    expect(row(seen: null).unread, 0);
    expect(row(seen: 0).unread, 0);
    expect(row(seen: 1, logs: [null]).unread, 0);
  });

  for (final locale in const [Locale('es'), Locale('de')]) {
    testWidgets('the unread label fits a narrow card at large text '
        '(${locale.languageCode})', (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final search = ValueNotifier(false);
      addTearDown(search.dispose);
      final entry = row(seen: 1);
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          localizationsDelegates: Strings.localizationsDelegates,
          supportedLocales: Strings.supportedLocales,
          theme: AppTheme.hermesRedDark,
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 640),
              textScaler: TextScaler.linear(1.5),
              disableAnimations: true,
            ),
            child: Scaffold(
              body: DotsHomeView(
                bots: const [],
                rooms: [
                  RoomRosterEntry(
                    roomKey: entry.roomKey,
                    title: entry.title,
                    members: entry.members,
                    hostedRoomId: entry.hostedRoomId,
                    attentionCount: 3,
                    unread: 12,
                  ),
                ],
                avatarCache: null,
                searchOpen: search,
                onOpenBot: (_) {},
                onBotActions: (_) {},
                onOpenRoom: (_) {},
                now: DateTime.fromMillisecondsSinceEpoch(1790000000 * 1000),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final id = RoomRosterEntry(
        roomKey: entry.roomKey,
        title: entry.title,
        members: entry.members,
      ).publicKey;
      expect(find.byKey(ValueKey('roster-room-unread-$id')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  test('a turn to discard makes the row need the user', () {
    final entry = row(
      seen: 5,
      status: driver(
        pending: [
          {
            'kind': 'discard',
            'task_id': 't-lost',
            'member_id': 'm-builder',
            'execution_generation': 2,
          },
        ],
      ),
    );
    expect(entry.needsYou, isTrue);
    expect(entry.attentionCount, 1);
  });
}
