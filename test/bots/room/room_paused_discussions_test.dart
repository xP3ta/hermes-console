import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/bots/ui/room/room_gateway.dart';
import 'package:hermes_android/core/bots/ui/room/room_paused_discussions.dart';
import 'package:hermes_android/core/bots/ui/room/room_prefs.dart';
import 'package:hermes_android/core/bots/ui/room/room_screen.dart';
import 'package:hermes_android/core/models/hosted_group_context.dart';
import 'package:hermes_android/core/models/hosted_groups.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import 'room_fixtures.dart';

/// The cases of Hermes Desktop 0.23.4 `canonical-group-routed.test.tsx`
/// (`pausedDiscussions`, `CanonicalGroupPausedRow`), on Console's events.
const _d = 'evt-user-1';
const _t = 'thread-1';

Map<String, dynamic> _ev(
  int seq,
  String kind,
  Map<String, dynamic> payload, {
  Map<String, dynamic>? actor,
  String? id,
}) => {
  'room_id': roomId,
  'seq': seq,
  'event_id': id ?? 'e$seq',
  'kind': kind,
  'actor': actor ?? {'kind': 'gateway', 'id': gatewayId},
  'authority_epoch': 2,
  'payload': payload,
  'created_at': 1790000100.0 + seq,
  'idempotent': false,
};

Map<String, dynamic> _user(int seq, {String thread = _t, String? id}) => _ev(
  seq,
  'message.user',
  {'text': 'hi', 'thread_id': thread},
  actor: {'kind': 'user', 'id': 'desktop'},
  id: id,
);

Map<String, dynamic> _member(int seq, {String discussion = _d}) => _ev(
  seq,
  'message.member',
  {'text': 'reply $seq', 'discussion_event_id': discussion, 'thread_id': _t},
  actor: {'kind': 'member', 'id': 'm-ada', 'profile': 'ada'},
);

Map<String, dynamic> _bounded(
  int seq, {
  String thread = _t,
  String discussion = _d,
}) => _ev(seq, 'room.activity', {
  'status': 'bounded',
  'reason_code': 'max_messages',
  'thread_id': thread,
  'discussion_event_id': discussion,
});

Map<String, dynamic> _continued(int seq, {int grant = 1}) => _ev(
  seq,
  'room.continued',
  {'discussion_event_id': _d, 'thread_id': _t, 'grant': grant},
);

Map<String, dynamic> _stop(int seq) => _ev(seq, 'room.stop_requested', {});

List<HostedGroupEvent> _events(List<Map<String, dynamic>> raw) => [
  for (final e in raw) HostedGroupEvent.fromJson(e, roomId: roomId),
];

final _pausedLog = [
  _user(1),
  _member(2),
  _member(3),
  _member(4, discussion: 'other'),
  _bounded(5),
];

({int count, bool actionable}) _read(RoomPause pause) =>
    (count: pause.paused.messageCount, actionable: pause.paused.actionable);

void main() {
  group('pausedDiscussions (Desktop canonical-group-routed)', () {
    test("counts only this discussion's member messages before the pause", () {
      final pause = roomPausedDiscussions(_events(_pausedLog), 5)[5]!;
      expect(_read(pause), (count: 2, actionable: true));
      expect(pause.paused.discussionEventId, _d);
      expect(pause.paused.threadId, _t);
    });

    for (final (name, extra) in [
      ('after it was continued', _continued(6)),
      ('after a stop', _stop(6)),
      ('after a new user message in the thread', _user(6)),
    ]) {
      test('drops Continue $name', () {
        final pauses = roomPausedDiscussions(
          _events([..._pausedLog, extra]),
          5,
        );
        expect(pauses[5]!.paused.actionable, isFalse);
      });
    }

    test('only the latest pause stays actionable', () {
      final pauses = roomPausedDiscussions(
        _events([..._pausedLog, _continued(6), _member(7), _bounded(8)]),
        5,
      );
      expect(pauses[5]!.paused.actionable, isFalse);
      expect(_read(pauses[8]!), (count: 3, actionable: true));
    });

    test('no Continue once the discussion used every continue', () {
      final pauses = roomPausedDiscussions(
        _events([..._pausedLog, _continued(6), _bounded(7)]),
        1,
      );
      expect(pauses[7]!.paused.actionable, isFalse);
      expect(pauses[7]!.spent, isTrue);
    });

    test('a Stop before a late cap notice still retires the pause', () {
      final pauses = roomPausedDiscussions(
        _events([_user(1, id: _d), _member(2), _member(3), _stop(4), _bounded(5)]),
        5,
      );
      expect(pauses[5]!.paused.actionable, isFalse);
      expect(pauses[5]!.spent, isFalse);
    });

    test('a newer thread message before a late cap notice retires it', () {
      final pauses = roomPausedDiscussions(
        _events([_user(1, id: _d), _member(2), _member(3), _user(4), _bounded(5)]),
        5,
      );
      expect(pauses[5]!.paused.actionable, isFalse);
    });

    test("an unrelated thread's user message does not retire the pause", () {
      final pauses = roomPausedDiscussions(
        _events([..._pausedLog, _user(6, thread: 'thread-2')]),
        5,
      );
      expect(pauses[5]!.paused.actionable, isTrue);
    });

    test('every pause of a long log, in any order', () {
      final log = [
        ..._pausedLog,
        _continued(6),
        _member(7),
        _bounded(8),
        _user(9, thread: 'thread-2'),
        _member(10, discussion: 'evt-2'),
        _bounded(11, thread: 'thread-2', discussion: 'evt-2'),
        _continued(12, grant: 2),
        _bounded(13),
      ];
      Map<int, ({int count, bool actionable})> read(
        List<Map<String, dynamic>> raw,
        int max,
      ) => {
        for (final e in roomPausedDiscussions(_events(raw), max).entries)
          e.key: _read(e.value),
      };
      final reads = read(log, 5);
      expect(reads, {
        5: (count: 2, actionable: false),
        8: (count: 3, actionable: false),
        11: (count: 1, actionable: true),
        13: (count: 3, actionable: true),
      });
      expect(read(log.reversed.toList(), 5), reads);
      expect(read(log, 2)[13], (count: 3, actionable: false));
    });

    test('the band shows the newest pause that still means something', () {
      expect(roomOpenPause(_events(_pausedLog), 5)!.paused.pausedAtSeq, 5);
      expect(roomOpenPause(_events([..._pausedLog, _stop(6)]), 5), isNull);
    });
  });

  group('the Continue band in the room', () {
    testWidgets('Continue sends groups.continue with the paused discussion, '
        'then reads the room again', (tester) async {
      final gateway = await _pumpRoom(tester, maxContinues: 2);
      expect(find.byKey(const ValueKey('room-paused-5')), findsOneWidget);
      expect(find.text('En pausa tras 2 mensajes'), findsOneWidget);
      final reads = gateway.reads;
      await tester.tap(find.byKey(const ValueKey('room-paused-continue')));
      await tester.pump();
      await tester.pump();
      expect(gateway.continued, [_d]);
      expect(gateway.reads, greaterThan(reads));
    });

    testWidgets('no max_continues (older Hermes): no band', (tester) async {
      await _pumpRoom(tester, maxContinues: null);
      expect(find.byKey(const ValueKey('room-paused-5')), findsNothing);
    });

    testWidgets('without groups.continue the band offers no button', (
      tester,
    ) async {
      await _pumpRoom(tester, maxContinues: 2, canContinue: false);
      expect(find.byKey(const ValueKey('room-paused-5')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('room-paused-continue')),
        findsNothing,
      );
    });
  });
}

final class _FakeTimer implements Timer {
  @override
  void cancel() {}
  @override
  bool get isActive => true;
  @override
  int get tick => 0;
}

final class _Gateway implements RoomGateway, RoomTeamGateway {
  final HostedGroupRoom room;
  final HostedGroupLogPage log;
  final RoomDriverStatus status;
  final List<String> continued = [];
  int reads = 0;

  _Gateway(this.room, this.log, this.status);

  @override
  Future<HostedGroupWorkspaceReadback> read(HostedGroupRoom room) async {
    reads++;
    return HostedGroupWorkspaceReadback(
      room: this.room,
      log: log,
      capabilityGeneration: 1,
      driverStatus: status,
    );
  }

  HostedGroupStateRead get _state => HostedGroupStateRead(
    room: room,
    driverStatus: status,
    context: RoomContext.empty,
    changeEvents: false,
  );

  @override
  Future<HostedGroupStateRead> continueDiscussion(
    HostedGroupRoom room, {
    required String discussionEventId,
  }) async {
    continued.add(discussionEventId);
    return _state;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<_Gateway> _pumpRoom(
  WidgetTester tester, {
  required int? maxContinues,
  bool canContinue = true,
}) async {
  final log = buildLog(_pausedLog);
  final room = buildRoom(
    latestSeq: log.latestSeq,
    members: [memberJson('m-ada', 'ada', displayName: 'Ada')],
  );
  final status = RoomDriverStatus.tryParse({
    'running': true,
    'working': false,
    'blocked': false,
    'counts': const <String, int>{},
    'pending_actions': const <Object>[],
    'max_continues': ?maxContinues,
  })!;
  final gateway = _Gateway(room, log, status);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: Strings.localizationsDelegates,
      supportedLocales: Strings.supportedLocales,
      locale: const Locale('es'),
      theme: AppTheme.hermesRedDark,
      home: RoomScreen(
        room: room,
        log: log,
        driverStatus: status,
        gateway: gateway,
        capabilities: RoomCapabilities(
          canSend: true,
          canStop: true,
          canContinue: canContinue,
        ),
        profileFor: (_) => null,
        prefs: MemoryRoomPrefs(),
        pollTimer: (_, _) => _FakeTimer(),
        clock: () => DateTime.fromMillisecondsSinceEpoch(1790000400 * 1000),
      ),
    ),
  );
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  return gateway;
}
