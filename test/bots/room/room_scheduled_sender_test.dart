// Issue #238: Hermes writes the posts a cron job delivers to a room as
// `message.user` events whose actor is the job, `{kind: user, id:
// cron:<job_id> | cron-notice:<job_id>, display_name: <job name>}`.
// Console decided "mine" by `actor.kind == 'user'` alone, so a scheduled
// post was painted as the owner's own bubble on the right. A scheduled
// sender is someone else: left, named after the job, with a "Scheduled"
// badge; a `cron-notice:` post reads as a notice. It is never the owner's
// for unread, reply labels, quotes or the room row preview.
//
// New API is read dynamically so the run against the base fails per test,
// not at compile time.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/bots/state/attention.dart';
import 'package:hermes_android/core/bots/ui/room/room_models.dart';
import 'package:hermes_android/core/bots/ui/room/room_widgets.dart';
import 'package:hermes_android/core/bots/ui/roster/roster_model.dart';
import 'package:hermes_android/core/models/hosted_groups.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/core/utils/unread_rules.dart';
import 'package:hermes_android/core/widgets/chat/chat_message_frame.dart';

import '../../support/inter_font.dart';
import 'room_fixtures.dart';

Widget _host(Widget child) => MaterialApp(
  locale: const Locale('en'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: AppTheme.fromId('dark'),
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

const _idle = RoomDriverStatus(running: false, working: false, blocked: false);

List<RoomMessageEntry> _entries(List<Map<String, dynamic>> raw) =>
    buildRoomTranscript(
      events: buildLog(raw).events,
      members: buildRoom().members,
    ).whereType<RoomMessageEntry>().toList();

void main() {
  setUpAll(loadInterFont);

  group('model', () {
    test('[RED] a post from cron:abc is not the owner\'s', () {
      final seq = EventSeq();
      final entry = _entries([
        seq.cron('Buenos días: 3 tareas', job: 'abc'),
      ]).single;
      expect(entry.isUser, isFalse);
      expect(entry.member, isNull, reason: 'a job never borrows a Bot face');
      expect((entry as dynamic).isScheduled, isTrue);
      expect((entry as dynamic).isScheduledNotice, isFalse);
    });

    test('[RED] a post from cron-notice:abc is a scheduled notice', () {
      final seq = EventSeq();
      final entry = _entries([
        seq.cron('El trabajo falló', job: 'abc', notice: true),
      ]).single;
      expect(entry.isUser, isFalse);
      expect(entry.member, isNull);
      expect((entry as dynamic).isScheduled, isTrue);
      expect((entry as dynamic).isScheduledNotice, isTrue);
    });

    test('[CONTROL] the owner (any device) is still the owner', () {
      final seq = EventSeq();
      final entry = _entries([seq.user('hola')]).single;
      expect(entry.isUser, isTrue);
    });

    test('[RED] the actor tells it by id prefix, only for kind user', () {
      HostedGroupActor actor(String kind, String id) =>
          HostedGroupActor.fromJson({'kind': kind, 'id': id});
      bool scheduled(HostedGroupActor a) => (a as dynamic).isScheduled as bool;
      bool notice(HostedGroupActor a) =>
          (a as dynamic).isScheduledNotice as bool;
      bool owner(HostedGroupActor a) => (a as dynamic).isOwner as bool;
      expect(scheduled(actor('user', 'cron:abc')), isTrue);
      expect(scheduled(actor('user', 'cron-notice:abc')), isTrue);
      expect(notice(actor('user', 'cron-notice:abc')), isTrue);
      expect(notice(actor('user', 'cron:abc')), isFalse);
      expect(owner(actor('user', 'cron:abc')), isFalse);
      expect(owner(actor('user', 'desktop')), isTrue);
      expect(owner(actor('user', 'cronista')), isTrue);
      expect(scheduled(actor('member', 'cron:abc')), isFalse);
      expect(owner(actor('member', 'm-builder')), isFalse);
    });

    test('[RED] a scheduled post is news for unread, never own', () {
      final seq = EventSeq();
      final events = buildLog([
        seq.user('visto'),
        seq.cron('Resumen nuevo'),
      ]).events;
      expect(roomEventUnreadKind(events.first), UnreadRowKind.own);
      expect(roomEventUnreadKind(events.last), UnreadRowKind.news);
      final entries = buildRoomTranscript(
        events: events,
        members: buildRoom().members,
        lastSeenSeq: events.first.sequence,
      );
      final divider = entries.indexWhere((e) => e is RoomNewSinceDivider);
      expect(divider, isNonNegative, reason: 'the cron post arrived unseen');
      expect(
        (entries[divider + 1] as RoomMessageEntry).event.publicText,
        'Resumen nuevo',
      );
    });

    test('[RED] a member reply to a scheduled post quotes the job, not '
        '"You"', () {
      final seq = EventSeq();
      final post = seq.cron('¿Alguien revisa el informe?', name: 'Informe');
      final events = buildLog([
        post,
        seq.member('m-builder', 'builder', 'Yo lo miro', post['event_id']),
      ]).events;
      final reply = buildRoomTranscript(
        events: events,
        members: buildRoom().members,
      ).whereType<RoomMessageEntry>().last;
      expect(reply.quote, isNotNull);
      expect(reply.quote!.speaker, 'Informe');
    });

    test('[CONTROL] a member reply to the owner still quotes "You"', () {
      final seq = EventSeq();
      final mine = seq.user('¿Alguien?');
      final events = buildLog([
        mine,
        seq.member('m-builder', 'builder', 'Yo', mine['event_id']),
      ]).events;
      final reply = buildRoomTranscript(
        events: events,
        members: buildRoom().members,
      ).whereType<RoomMessageEntry>().last;
      expect(reply.quote!.speaker, isNull);
    });
  });

  group('room row (roster) and attention', () {
    HostedGroupsSnapshot snapshot(List<Map<String, dynamic>> raw) =>
        HostedGroupsSnapshot(rooms: [buildRoom()], logs: [buildLog(raw)]);

    test('[RED] the row preview names the job, never "You"', () {
      final seq = EventSeq();
      final hosted = snapshot([
        seq.user('hola'),
        seq.cron('Resumen nuevo', name: 'Resumen diario'),
      ]);
      final row = RoomRosterEntry.build(
        hosted: hosted,
        attention: AttentionSummary.fromSnapshot(hosted),
        seenSeqFor: (_) => 1,
      ).single;
      expect(row.previewFromUser, isFalse);
      expect(row.previewAuthor, 'Resumen diario');
      expect(row.unread, 1, reason: 'same rule as the room divider');
    });

    test('[CONTROL] the owner\'s own last message is still "You"', () {
      final seq = EventSeq();
      final hosted = snapshot([seq.user('hola')]);
      final row = RoomRosterEntry.build(
        hosted: hosted,
        attention: AttentionSummary.fromSnapshot(hosted),
        seenSeqFor: (_) => 0,
      ).single;
      expect(row.previewFromUser, isTrue);
      expect(row.previewAuthor, isNull);
    });

    test('[RED] a scheduled post does not answer a mention for the owner', () {
      final seq = EventSeq();
      final mine = seq.user('¿Qué opináis?');
      final log = buildLog([
        mine,
        seq.member(
          'm-builder',
          'builder',
          '@user ¿confirmas?',
          mine['event_id'],
        ),
        seq.cron('Resumen diario'),
      ]);
      final attention = RoomAttention.derive(
        room: buildRoom(),
        driverStatus: _idle,
        log: log,
        acks: RoomAttentionAcks.none,
      );
      expect(attention.ofKind(AttentionKind.mention), hasLength(1));
    });

    test('[CONTROL] the owner\'s own reply still answers it', () {
      final seq = EventSeq();
      final mine = seq.user('¿Qué opináis?');
      final log = buildLog([
        mine,
        seq.member(
          'm-builder',
          'builder',
          '@user ¿confirmas?',
          mine['event_id'],
        ),
        seq.user('Sí'),
      ]);
      final attention = RoomAttention.derive(
        room: buildRoom(),
        driverStatus: _idle,
        log: log,
        acks: RoomAttentionAcks.none,
      );
      expect(attention.ofKind(AttentionKind.mention), isEmpty);
    });
  });

  group('tile', () {
    Future<void> pumpTile(
      WidgetTester tester,
      RoomMessageEntry entry, {
      bool highlighted = false,
    }) async {
      await tester.pumpWidget(
        _host(
          RoomMessageTile(
            entry: entry,
            profile: null,
            avatarCache: null,
            mentionHandles: const [],
            onReplyInThread: () {},
            highlighted: highlighted,
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('[RED] a scheduled post sits on the left, named after the job '
        'with a Scheduled badge', (tester) async {
      final seq = EventSeq();
      final entry = _entries([
        seq.cron('Buenos días', job: 'abc', name: 'Resumen diario'),
      ]).single;
      final id = entry.event.eventId;
      await pumpTile(tester, entry);
      expect(find.byKey(ValueKey('room-user-bubble-$id')), findsNothing);
      expect(find.byKey(ValueKey('room-member-card-$id')), findsOneWidget);
      expect(find.text('Resumen diario'), findsOneWidget);
      expect(find.byKey(ValueKey('room-scheduled-badge-$id')), findsOneWidget);
      expect(find.text('Scheduled'), findsOneWidget);
      final reply = tester.widget<ChatMessageActionButton>(
        find.byKey(ValueKey('room-reply-$id')),
      );
      // A job is no member: no `@mention` reply label (it cannot be
      // mentioned), the thread reply as for any post.
      expect(reply.label, 'Reply in thread');
      expect(find.byKey(ValueKey('room-scheduled-notice-$id')), findsNothing);
      // Left aligned: the card starts at the left margin.
      final card = tester.getRect(find.byKey(ValueKey('room-member-card-$id')));
      expect(card.left, lessThan(40));
    });

    testWidgets('[RED] a cron-notice post reads as a notice', (tester) async {
      final seq = EventSeq();
      final entry = _entries([
        seq.cron('El trabajo falló', job: 'abc', name: 'Copia', notice: true),
      ]).single;
      final id = entry.event.eventId;
      await pumpTile(tester, entry);
      expect(find.byKey(ValueKey('room-user-bubble-$id')), findsNothing);
      expect(find.byKey(ValueKey('room-scheduled-notice-$id')), findsOneWidget);
      expect(find.text('Copia'), findsOneWidget);
      expect(find.text('Scheduled'), findsOneWidget);
    });

    testWidgets('[RED] a quote chip that opens a scheduled post highlights '
        'it', (tester) async {
      final seq = EventSeq();
      final entry = _entries([seq.cron('Buenos días', job: 'abc')]).single;
      final id = entry.event.eventId;
      await pumpTile(tester, entry, highlighted: true);
      await tester.pumpAndSettle();
      final wash = tester.widget<AnimatedContainer>(
        find.byKey(ValueKey('room-highlight-$id')),
      );
      // Painted over the (nearly opaque) card, never hidden behind it.
      final decoration = wash.foregroundDecoration as BoxDecoration?;
      expect(decoration?.color?.a, greaterThan(0));
    });

    testWidgets('[CONTROL] the owner\'s message is still the right bubble', (
      tester,
    ) async {
      final seq = EventSeq();
      final entry = _entries([seq.user('hola')]).single;
      final id = entry.event.eventId;
      await pumpTile(tester, entry);
      expect(find.byKey(ValueKey('room-user-bubble-$id')), findsOneWidget);
      expect(find.byKey(ValueKey('room-scheduled-badge-$id')), findsNothing);
    });

    testWidgets('[RED] a thread whose last word is a job does not say "You"', (
      tester,
    ) async {
      final seq = EventSeq();
      final events = buildLog([seq.user('hola')]).events;
      final cronActor = buildLog([
        EventSeq().cron('x', name: 'Resumen diario'),
      ]).events.single.actor;
      final base = buildRoomTranscript(
        events: events,
        members: buildRoom().members,
      ).whereType<RoomMessageEntry>().single;
      final entry = RoomMessageEntry(
        event: base.event,
        body: base.body,
        member: null,
        firstOfRun: true,
        thread: RoomThreadSummary(
          threadId: 'thread-9',
          replies: 2,
          lastActor: cronActor,
        ),
      );
      await pumpTile(tester, entry);
      final summary = tester.widget<Text>(
        find.descendant(
          of: find.byKey(const ValueKey('room-thread-summary-thread-9')),
          matching: find.byType(Text),
        ),
      );
      final text = summary.textSpan!.toPlainText();
      expect(text, contains('Resumen diario'));
      expect(text, isNot(contains('You')));
    });
  });
}
