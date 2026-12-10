import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/bots/state/attention.dart';
import 'package:hermes_android/core/bots/ui/room/room_gateway.dart';
import 'package:hermes_android/core/bots/ui/room/room_prefs.dart';
import 'package:hermes_android/core/bots/ui/room/room_screen.dart';
import 'package:hermes_android/core/models/hosted_group_context.dart';
import 'package:hermes_android/core/models/hosted_groups.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import 'room_fixtures.dart';

/// A turn Hermes lost track of (`pending_actions` kind `discard`): Hermes
/// Desktop 0.23.4 `canonical-group-details.tsx` (`CanonicalPendingCard`)
/// offers Discard only when `groups.discard` is listed, behind a
/// confirmation, and sends the exact attempt (`canonical-group-methods.
/// test.tsx`; ccode `client.ts::roomDiscard`).
Map<String, dynamic> _discardRow({
  String task = 't-lost',
  String member = 'm-builder',
  int generation = 3,
}) => {
  'kind': 'discard',
  'task_id': task,
  'member_id': member,
  'execution_generation': generation,
};

void main() {
  test('a discard row without its whole attempt is not offered', () {
    final status = driver(
      pending: [
        _discardRow(),
        {'kind': 'discard', 'task_id': 't-half', 'member_id': 'm-review'},
      ],
    );
    expect([for (final d in status.discards) d.taskId], ['t-lost']);
  });

  test('a turn to discard waits on the user like a retry, never acked', () {
    final attention = RoomAttention.derive(
      room: buildRoom(),
      driverStatus: driver(pending: [_discardRow()]),
      log: buildLog([EventSeq().user('hi')]),
      acks: const RoomAttentionAcks(seenSeq: 99, dismissedTasks: {'t-lost'}),
    );
    expect(
      [for (final i in attention.ofKind(AttentionKind.retry)) i.taskId],
      ['t-lost'],
    );
  });

  testWidgets('Discard asks first, then sends the exact attempt', (
    tester,
  ) async {
    final gateway = await _pumpRoom(tester, canDiscard: true);
    final card = find.byKey(const ValueKey('room-discard-t-lost'));
    expect(card, findsOneWidget);
    expect(
      find.text('console-builder tiene un turno sin terminar'),
      findsOneWidget,
    );

    // Cancel: nothing is sent.
    await tester.tap(find.byKey(const ValueKey('room-discard-t-lost-action')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('hermes-confirm-dialog')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('hermes-confirm-dialog-cancel')));
    await tester.pumpAndSettle();
    expect(gateway.discarded, isEmpty);

    await tester.tap(find.byKey(const ValueKey('room-discard-t-lost-action')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('hermes-confirm-dialog-confirm')),
    );
    await tester.pumpAndSettle();
    expect(gateway.discarded, [
      const RoomDiscardAction(
        taskId: 't-lost',
        memberId: 'm-builder',
        executionGeneration: 3,
      ),
    ]);
  });

  testWidgets('without groups.discard the card names the turn, no button', (
    tester,
  ) async {
    await _pumpRoom(tester, canDiscard: false);
    expect(find.byKey(const ValueKey('room-discard-t-lost')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('room-discard-t-lost-action')),
      findsNothing,
    );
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
  final List<RoomDiscardAction> discarded = [];

  _Gateway(this.room, this.log, this.status);

  @override
  Future<HostedGroupWorkspaceReadback> read(HostedGroupRoom room) async =>
      HostedGroupWorkspaceReadback(
        room: this.room,
        log: log,
        capabilityGeneration: 1,
        driverStatus: status,
      );

  @override
  Future<HostedGroupStateRead> discard(
    HostedGroupRoom room, {
    required RoomDiscardAction attempt,
  }) async {
    discarded.add(attempt);
    return HostedGroupStateRead(
      room: this.room,
      driverStatus: status,
      context: RoomContext.empty,
      changeEvents: false,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<_Gateway> _pumpRoom(
  WidgetTester tester, {
  required bool canDiscard,
}) async {
  final seq = EventSeq();
  final log = buildLog([seq.user('@builder mira esto')]);
  final room = buildRoom(latestSeq: log.latestSeq);
  final status = driver(blocked: true, pending: [_discardRow()]);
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
        capabilities: RoomCapabilities(canSend: true, canDiscard: canDiscard),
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
