// #233: notices carry the message itself — expandable, without code or
// credentials — when the person allowed content, and fall back to a generic
// line when nothing readable is left. Silent replies announce nothing, and
// App Lock hides content in the background whatever the switch says.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/notifications/bot_face_bitmap.dart';
import 'package:hermes_android/core/services/notifications/bot_notification_presenter.dart';
import 'package:hermes_android/core/services/notifications/notification_preview.dart';
import 'package:hermes_android/core/services/notifications/notification_service.dart';
import 'package:hermes_android/core/services/notifications/notification_strings.dart';
import 'package:hermes_android/core/services/notifications/rich_notifications.dart';
import 'package:hermes_android/core/services/notifications/room_watcher.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../bots/room/room_fixtures.dart';
import '../support/remove_test_dir.dart';

const en = NotifL10n(false);

const _reply =
    '**Fixed.** The fallback model is Sonnet now.\n'
    '\n'
    '- The second line says why.\n'
    '```bash\nexport OPENAI_API_KEY=sk-live-abcdefghijkl\n```\n'
    'Use token=abc123secret to retry, or Bearer eyJhbGciOi.payload.sig\n'
    'Last line.';

void main() {
  group('notificationExpandedText', () {
    test('keeps every readable line, plain', () {
      final text = notificationExpandedText(_reply);
      expect(
        text.split('\n').first,
        'Fixed. The fallback model is Sonnet now.',
      );
      expect(text, contains('The second line says why.'));
      expect(text, contains('Last line.'));
      expect(text, isNot(contains('**')));
      expect(text, isNot(contains('- The')));
    });

    test('never carries code or credentials', () {
      final text = notificationExpandedText(_reply);
      expect(text, isNot(contains('sk-live')));
      expect(text, isNot(contains('OPENAI_API_KEY')));
      expect(text, isNot(contains('abc123secret')));
      expect(text, isNot(contains('eyJhbGciOi')));
      expect(text, contains('[redacted]'));
    });

    test('is bounded in characters and lines, cut with an ellipsis', () {
      final long = notificationExpandedText('word ' * 600);
      expect(long.runes.length, notificationExpandedTextMax);
      expect(long.endsWith('…'), isTrue);
      final many = notificationExpandedText(
        [for (var i = 0; i < 60; i++) 'line $i'].join('\n'),
      );
      expect(many.split('\n'), hasLength(notificationExpandedLinesMax));
    });

    test('empty when nothing readable is left', () {
      expect(notificationExpandedText(null), '');
      expect(notificationExpandedText('\n  \n'), '');
      expect(notificationExpandedText('```\nonly code\n```'), '');
    });
  });

  test('the reply handed to the notices keeps far more than one line', () {
    final reply = 'a' * 5000;
    final source = NotificationService.replyPreviewSource(reply);
    expect(source.runes.length, NotificationService.replyPreviewSourceMax + 1);
    expect(source.endsWith('…'), isTrue);
    expect(NotificationService.replyPreviewSource('short'), 'short');
  });

  test('a scheduled job row carries its whole result, without secrets', () {
    final spec = NotificationService.cronRichSpec(
      t: en,
      title: 'Nightly backup',
      ok: true,
      jobId: 'job-1',
      preview: 'Backup done.\nCopied 12 files.\npassword: hunter2',
    );
    expect(spec.line.split('\n').first, 'Finished · Backup done.');
    expect(spec.line, contains('Copied 12 files.'));
    expect(spec.line, isNot(contains('hunter2')));
  });

  group('cards', () {
    late Directory dir;
    late _Sink sink;

    setUp(() async {
      SharedPreferences.setMockInitialValues({
        'app_locale': 'en',
        'notif_hide_sensitive_content': false,
      });
      dir = await Directory.systemTemp.createTemp('notif-233-');
      sink = _Sink();
      BotFaceBitmapCache.debugRenderTimeout = const Duration(minutes: 2);
    });
    tearDown(() {
      BotFaceBitmapCache.debugRenderTimeout =
          BotFaceBitmapCache.defaultRenderTimeout;
      return removeTestDir(dir);
    });

    BotChatRichNotifications bots() => BotChatRichNotifications(
      sink: sink,
      faces: BotFaceBitmapCache(directory: () async => dir),
    );

    Future<void> botReply(String preview) => bots().replyReady(
      t: en,
      connId: 'c1',
      profile: 'builder',
      botName: 'Builder',
      sessionId: 's1',
      preview: preview,
    );

    String onlyText(Map<String, Object?> card) =>
        ((card['messages']! as List).single as Map)['text']! as String;

    test('a Bot reply shows all of it, without secrets', () async {
      await botReply(_reply);
      final text = onlyText(sink.posts.single);
      expect(text, contains('The second line says why.'));
      expect(text, contains('Last line.'));
      expect(text, isNot(contains('abc123secret')));
    });

    test('a Bot reply with nothing readable still says it is ready', () async {
      await botReply('```\nonly code\n```');
      expect(onlyText(sink.posts.single), en.replyReadyBody);
    });

    RichRoomNoticePresenter rooms(SharedPreferences prefs) =>
        RichRoomNoticePresenter(
          sink: sink,
          prefs: prefs,
          faces: BotFaceBitmapCache(directory: () async => dir),
        );

    RoomRoundFinishedNotice round(List<String> texts) =>
        RoomRoundFinishedNotice(
          const ['m-radar', 'm-builder'],
          6,
          lastMemberId: 'm-builder',
          discussionId: 'user:d1',
          replies: [
            for (var i = 0; i < texts.length; i++)
              RoomRoundReply(
                memberId: i == 0 ? 'm-radar' : 'm-builder',
                text: texts[i],
                timeMs: i + 1,
                eventId: 'e$i',
              ),
          ],
        );

    test('a room drops a silent reply and redacts the others', () async {
      final prefs = await SharedPreferences.getInstance();
      await rooms(prefs).present('c1', buildRoom(), [
        round(['[SILENT]', 'token: abc123secret']),
      ]);
      final messages = (sink.posts.single['messages']! as List).cast<Map>();
      expect(messages.map((m) => m['senderName']), ['Builder']);
      expect(messages.single['text'], isNot(contains('abc123secret')));
    });

    // #233 for rooms, as for chats and Bots: each Bot's reply line by line,
    // all of it when the card is expanded, not a 240-character excerpt.
    test('a room round shows each reply whole, without secrets', () async {
      final prefs = await SharedPreferences.getInstance();
      final long = List.filled(12, 'A sentence of the verdict.').join(' ');
      expect(long.length, greaterThan(300));
      await rooms(prefs).present('c1', buildRoom(), [
        round(['$long\nSecond line.', _reply]),
      ]);
      final messages = (sink.posts.single['messages']! as List).cast<Map>();
      final radar = messages.first['text']! as String;
      expect(radar, '$long\nSecond line.');
      final builder = messages.last['text']! as String;
      expect(
        builder.split('\n').first,
        'Fixed. The fallback model is Sonnet now.',
      );
      expect(builder, contains('The second line says why.'));
      expect(builder, contains('Last line.'));
      expect(builder, isNot(contains('abc123secret')));
      expect(builder, isNot(contains('sk-live')));
    });

    test('a room mention shows the message whole, without secrets', () async {
      final prefs = await SharedPreferences.getInstance();
      final seq = EventSeq();
      final mention = buildLog([
        seq.member('m-builder', 'builder', _reply, 'd1'),
      ]).events.single;
      await rooms(
        prefs,
      ).present('c1', buildRoom(), [RoomMentionNotice(mention)]);
      final messages = (sink.posts.single['messages']! as List).cast<Map>();
      final text = messages.single['text']! as String;
      // Line by line, as the chat's and the Bot's cards.
      expect(
        text.split('\n').first,
        'Fixed. The fallback model is Sonnet now.',
      );
      expect(text, contains('The second line says why.'));
      expect(text, contains('Last line.'));
      expect(text, isNot(contains('abc123secret')));
    });

    test('a silent mention posts nothing', () async {
      final prefs = await SharedPreferences.getInstance();
      final seq = EventSeq();
      final mention = buildLog([
        seq.member('m-builder', 'builder', 'NO_REPLY', 'd1'),
      ]).events.single;
      await rooms(
        prefs,
      ).present('c1', buildRoom(), [RoomMentionNotice(mention)]);
      expect(sink.posts, isEmpty);
    });

    test('App Lock hides a room card even with content allowed', () async {
      SharedPreferences.setMockInitialValues({
        'app_locale': 'en',
        'notif_hide_sensitive_content': false,
        'app_lock_enabled': true,
      });
      final prefs = await SharedPreferences.getInstance();
      await rooms(prefs).present('c1', buildRoom(), [
        round(['the verses', 'the summary']),
      ]);
      final card = sink.posts.single;
      expect(card.toString(), isNot(contains('the verses')));
      expect(card['text'], en.newActivity);
    });
  });
}

final class _Sink implements RichNotificationSink {
  final posts = <Map<String, Object?>>[];
  @override
  Future<void> cancel({required int id, String? tag}) async {}
  @override
  Future<void> confirm({
    required int id,
    String? tag,
    String? title,
    required String text,
    int timeoutMs = 4000,
    bool onlyIfActive = false,
  }) async {}
  @override
  Future<bool> postConversation(Map<String, Object?> args) async {
    posts.add(args);
    return true;
  }

  @override
  Future<void> postLiveUpdate(Map<String, Object?> args) async {}
}
