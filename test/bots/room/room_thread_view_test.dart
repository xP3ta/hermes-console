import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/bots/ui/room/room_gateway.dart';
import 'package:hermes_android/core/bots/ui/room/room_prefs.dart';
import 'package:hermes_android/core/bots/ui/room/room_screen.dart';
import 'package:hermes_android/core/bots/ui/room/room_thread_drafts.dart';
import 'package:hermes_android/core/models/attachment_draft.dart';
import 'package:hermes_android/core/models/hosted_groups.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/console_composer.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import 'room_fixtures.dart';

/// Threads as ccode shows them (`RoomThreads.tsx`: «Hilos (N)», the thread
/// view with «N respuestas» and «Volver a la sala») and the words per
/// thread of `roomLocal.ts` (`withReply`): the box keeps each place's words.
void main() {
  group('roomBoxMove (ccode withReply)', () {
    test('words typed here go along when the place has none', () {
      expect(roomBoxMove(here: 'hola', there: ''), (box: 'hola', parkedHere: ''));
    });

    test('each place keeps its own words otherwise', () {
      expect(roomBoxMove(here: 'hola', there: 'adiós'), (
        box: 'adiós',
        parkedHere: 'hola',
      ));
      expect(roomBoxMove(here: '', there: 'adiós'), (
        box: 'adiós',
        parkedHere: '',
      ));
      expect(roomBoxMove(here: '  ', there: ''), (box: '', parkedHere: ''));
    });
  });

  testWidgets('the menu says «Hilos (N)»; the thread page says how many '
      'replies and where back goes', (tester) async {
    await _pumpRoom(tester);
    // The island at rest is hidden (no size); a long press on the title
    // does what one on it did (tramo 12). Ronda 150 (9b3e93c0) moved the
    // island's lane under the row, off the title.
    await tester.longPress(
      find.descendant(
        of: find.byKey(const ValueKey('room-header-bar')),
        matching: find.byKey(const ValueKey('chat-header-title-tap')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Hilos (1)'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('room-menu-threads')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('room-thread-thread-1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('room-thread-page')), findsOneWidget);
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('room-thread-replies')))
          .data,
      '1 respuesta',
    );
    expect(
      tester
          .widget<IconButton>(find.byKey(const ValueKey('room-thread-back')))
          .tooltip,
      'Volver a la sala',
    );
    await tester.tap(find.byKey(const ValueKey('room-thread-back')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('room-thread-page')), findsNothing);
  });

  testWidgets('words typed in the room are parked while the box answers a '
      'thread that has its own, and come back on leaving it', (tester) async {
    final drafts = _ThreadDrafts(parked: {'thread-1': 'borrador del hilo'});
    await _pumpRoom(tester, drafts: drafts);
    await tester.enterText(_field, 'texto de la sala');
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('room-reply-message.member-2')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('room-thread-banner')), findsOneWidget);
    // The thread's own words, with the @mention of whom it answers.
    expect(_text(tester), '@builder borrador del hilo');
    expect(drafts.parked[null], 'texto de la sala');
    expect(drafts.parked.containsKey('thread-1'), isFalse);

    await tester.tap(find.byKey(const ValueKey('room-thread-leave')));
    await tester.pumpAndSettle();
    expect(_text(tester), 'texto de la sala');
    expect(drafts.parked['thread-1'], '@builder borrador del hilo');
    expect(drafts.parked.containsKey(null), isFalse);
  });

  testWidgets('a box restored in a thread never overwrites what that thread '
      'had parked', (tester) async {
    // The composer's own slot reopens answering thread-1, while words of
    // thread-1 are still parked (the box arrived without a move).
    final drafts = _ThreadDrafts(
      parked: {'thread-1': 'aparcado'},
      text: 'en la caja',
      threadId: 'thread-1',
    );
    await _pumpRoom(tester, drafts: drafts);
    expect(find.byKey(const ValueKey('room-thread-banner')), findsOneWidget);
    expect(_text(tester), 'en la caja');
    await tester.tap(find.byKey(const ValueKey('room-thread-leave')));
    await tester.pumpAndSettle();
    // The box's words go along to the room (nothing parked there); the
    // thread keeps what it had.
    expect(_text(tester), 'en la caja');
    expect(drafts.parked['thread-1'], 'aparcado');
  });

  testWidgets('words typed go along to a thread with nothing parked', (
    tester,
  ) async {
    final drafts = _ThreadDrafts();
    await _pumpRoom(tester, drafts: drafts);
    await tester.enterText(_field, 'sigue');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('room-reply-message.member-2')));
    await tester.pumpAndSettle();
    expect(_text(tester), '@builder sigue');
    expect(drafts.parked, isEmpty);
    expect(drafts.threadId, 'thread-1');
  });
}

Finder get _field => find.descendant(
  of: find.byType(ConsoleComposer),
  matching: find.byType(TextField),
);

String _text(WidgetTester tester) =>
    tester.widget<TextField>(_field).controller!.text;

final class _ThreadDrafts implements RoomDraftStore, RoomThreadDraftStore {
  final Map<String?, String> parked;
  String text;
  String? threadId;

  _ThreadDrafts({Map<String?, String>? parked, this.text = '', this.threadId})
    : parked = {...?parked};

  @override
  Future<RoomDraft> load() async => (
    text: text,
    threadId: threadId,
    preparedId: null,
    preparedText: null,
    files: const <AttachmentDraft>[],
    missingFiles: const <String>[],
  );

  @override
  Future<void> save(
    String text, {
    String? threadId,
    String? preparedId,
    String? preparedText,
    List<AttachmentDraft> files = const [],
  }) async {
    this.text = text;
    this.threadId = threadId;
  }

  @override
  Future<void> clear({required String preparedId}) async {}

  @override
  Future<void> retire(List<AttachmentDraft> files) async {}

  @override
  Future<String> loadParked(String? threadId) async => parked[threadId] ?? '';

  @override
  Future<void> saveParked(String? threadId, String text) async {
    if (text.trim().isEmpty) {
      parked.remove(threadId);
    } else {
      parked[threadId] = text;
    }
  }
}

final class _FakeTimer implements Timer {
  @override
  void cancel() {}
  @override
  bool get isActive => true;
  @override
  int get tick => 0;
}

final class _Gateway implements RoomGateway {
  final HostedGroupRoom room;
  final HostedGroupLogPage log;
  _Gateway(this.room, this.log);

  @override
  Future<HostedGroupWorkspaceReadback> read(HostedGroupRoom room) async =>
      HostedGroupWorkspaceReadback(
        room: this.room,
        log: log,
        capabilityGeneration: 1,
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _pumpRoom(WidgetTester tester, {RoomDraftStore? drafts}) async {
  final seq = EventSeq();
  final u = seq.user('¿quién mira esto?');
  final log = buildLog([
    u,
    seq.member('m-builder', 'builder', 'yo', u['event_id'] as String),
  ]);
  final room = buildRoom(latestSeq: log.latestSeq);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: Strings.localizationsDelegates,
      supportedLocales: Strings.supportedLocales,
      locale: const Locale('es'),
      theme: AppTheme.hermesRedDark,
      home: RoomScreen(
        room: room,
        log: log,
        gateway: _Gateway(room, log),
        capabilities: const RoomCapabilities(canSend: true),
        profileFor: (_) => null,
        prefs: MemoryRoomPrefs(),
        drafts: drafts,
        pollTimer: (_, _) => _FakeTimer(),
        clock: () => DateTime.fromMillisecondsSinceEpoch(1790000400 * 1000),
      ),
    ),
  );
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}
