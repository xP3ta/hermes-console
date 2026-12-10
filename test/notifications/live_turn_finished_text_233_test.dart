// #233, the notice the background check posts when it finds a chat turn over
// («xPeta · terminó»): it carries the reply like every other chat notice
// (abe35cd), from the durable rows all the way to the posted card — same
// content switch (hidden by default), App Lock, code and credentials left
// out, the silence rules of fix3, the lock-screen version, the length bound
// and a fallback when nothing readable is left.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/notifications/bot_face_bitmap.dart';
import 'package:hermes_android/core/services/notifications/live_turn_check.dart';
import 'package:hermes_android/core/services/notifications/followed_reply.dart';
import 'package:hermes_android/core/services/notifications/live_turn_notifications.dart';
import 'package:hermes_android/core/services/notifications/notification_delivery_store.dart';
import 'package:hermes_android/core/services/notifications/notification_preview.dart';
import 'package:hermes_android/core/services/notifications/notification_service.dart';
import 'package:hermes_android/core/services/notifications/rich_notifications.dart';
import 'package:hermes_android/core/services/notifications/session_attention.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart' as sqflite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/remove_test_dir.dart';

const started = 1800000000000;

double at(int ms) => ms / 1000;

LiveTurnSnapshot turn({
  ReplyNoticeTurn? identity,
  NotificationChatSurface surface = NotificationChatSurface.normal,
}) => LiveTurnSnapshot(
  turn: identity,
  connId: 'conn-a',
  profile: 'default',
  sessionId: 'sess-1',
  title: 'Informe de ventas',
  phase: LiveTurnPhase.working,
  tools: 1,
  startedAtMs: started,
  surface: surface,
);

List<Map<String, Object?>> rowsWith(String answer) => [
  {'role': 'user', 'content': 'hazlo', 'timestamp': at(started + 100)},
  {'role': 'assistant', 'content': answer, 'timestamp': at(started + 41000)},
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  sqflite.databaseFactory = databaseFactoryFfi;

  const plugin = MethodChannel('dexterous.com/flutter/local_notifications');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory dir;
  late _Sink sink;
  late NotificationService service;
  late List<MethodCall> plainShows;

  Future<void> setUpService(Map<String, Object> prefs) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    plainShows = [];
    messenger.setMockMethodCallHandler(plugin, (call) async {
      if (call.method == 'show') plainShows.add(call);
      return switch (call.method) {
        'initialize' || 'areNotificationsEnabled' => true,
        'getNotificationAppLaunchDetails' => {
          'notificationLaunchedApp': false,
          'notificationResponse': null,
        },
        'getActiveNotifications' => const <Object?>[],
        _ => null,
      };
    });
    PhoneSubmissions.resetForTest();
    SharedPreferences.setMockInitialValues({
      'app_locale': 'es',
      'notif_perm_requested': true,
      ...prefs,
    });
    dir = await Directory.systemTemp.createTemp('live-finished-233-');
    sink = _Sink();
    service =
        NotificationService(
            await SharedPreferences.getInstance(),
            deliveryStore: NotificationDeliveryStore(
              databasePath: '${dir.path}/delivery.db',
            ),
          )
          ..setRichForTesting(
            sink,
            faces: BotFaceBitmapCache(directory: () async => dir),
          )
          ..appInForeground = false;
  }

  tearDown(() async {
    await service.closeDelivery();
    messenger.setMockMethodCallHandler(plugin, null);
    debugDefaultTargetPlatformOverride = null;
    await removeTestDir(dir);
  });

  /// The live row is in the tray, then one background check reads [answer]
  /// as the turn's final row and delivers what it found. The new card, or
  /// null when nothing was posted.
  Future<Map<String, Object?>?> finish(
    String answer, {
    ReplyNoticeTurn? identity,
    String? submission,
    NotificationChatSurface surface = NotificationChatSurface.normal,
  }) async {
    final snapshot = turn(surface: surface, identity: identity);
    service.liveTurnChanged('k', snapshot);
    for (var i = 0; i < 200 && sink.live.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(sink.live, isNotEmpty);
    final before = sink.conversations.length;
    final pass = await LiveTurnBackgroundCheck(
      read: (_) async {
        final rows = rowsWith(answer);
        if (submission != null) {
          rows.first['display_metadata'] = jsonEncode({
            'submission_id': submission,
          });
        }
        return rows;
      },
      appLocked: () => false,
      deliver: NotificationSessionAttentionSink(service).deliver,
    ).run([snapshot]);
    expect(pass.ended, ['sess-1']);
    if (sink.conversations.length == before) return null;
    expect(sink.conversations, hasLength(before + 1));
    return sink.conversations.last;
  }

  const longReply =
      'Primera línea del informe con bastante detalle para pasar de largo '
      'los ciento veinte caracteres que antes cortaban el aviso aquí mismo.\n'
      'Segunda línea: ventas +12 %.';

  /// What the card shows (not the payload it opens): no reply, no chat name.
  void expectPrivate(Map<String, Object?> card) {
    final shown = jsonEncode({
      for (final entry in card.entries)
        if (!entry.key.toLowerCase().contains('payload'))
          entry.key: entry.value,
    });
    expect(shown, isNot(contains('private reply')));
    expect(shown, isNot(contains('private conversation')));
  }

  Future<void> socketReply(
    String id, {
    String conn = 'conn-a',
    String profile = 'default',
    String session = 'sess-1',
    String preview = 'private reply',
  }) => service.turnReplyReady(
    turn: ReplyNoticeTurn()..submissionId = id,
    preview: preview,
    connId: conn,
    profile: profile,
    sessionId: session,
    session: 'private conversation',
  );

  test(
    'Away is the default: an update from 1.4.4 keeps its reply notices',
    () async {
      // 1.4.4 announced a reply in a followed chat whoever sent its message,
      // unless that chat was the one on screen. No stored choice is that.
      await setUpService({'notif_hide_sensitive_content': false});
      expect(service.followedReplyMode, FollowedReplyMode.away);
      final banners = <InAppNotice>[];
      final sub = service.inAppNotices.listen(banners.add);
      addTearDown(sub.cancel);

      // Console in the background: one notice per reply, sent here or not.
      await socketReply('from-desktop');
      expect(sink.conversations, hasLength(1));
      final key = PhoneSubmissions.key(
        'conn-a',
        '',
        'sess-1',
        'from-this-phone',
      );
      await PhoneSubmissions.remember(key);
      await socketReply('from-this-phone');
      expect(sink.conversations, hasLength(2));
      // The same reply again (a recovery of the same turn): once.
      await socketReply('from-desktop');
      expect(sink.conversations, hasLength(2));

      // In front, reading that chat: nothing, as in 1.4.4.
      service.appInForeground = true;
      service.markVisibleChat(Object(), 'conn-a', 'default', 'sess-1');
      await socketReply('while-reading');
      await Future<void>.delayed(Duration.zero);
      expect(banners, isEmpty);
      // In front, in another chat: the in-app banner.
      service.markVisibleChat(Object(), 'conn-a', 'default', 'sess-9');
      await socketReply('other-chat');
      await Future<void>.delayed(Duration.zero);
      expect(banners.map((notice) => notice.open.sessionId), ['sess-1']);
      expect(sink.conversations, hasLength(2));
      expect(plainShows, isEmpty);
    },
  );

  test('a canonical reply with no submission id, not started here, follows '
      'the setting like any reply sent elsewhere', () async {
    await setUpService({'notif_hide_sensitive_content': false});
    Future<void> unattributed() => service.turnReplyReady(
      turn: ReplyNoticeTurn()..canonical = true,
      preview: 'private reply',
      connId: 'conn-a',
      profile: 'default',
      sessionId: 'sess-1',
      session: 'private conversation',
    );
    // Default («away»), in the background: announced, as 1.4.4 did.
    await unattributed();
    expect(sink.conversations, hasLength(1));
    // A second producer on a new turn object (a recovery after a
    // reattach): with no id there is no durable claim, so it posts again,
    // at the same per-chat address 1.4.4 used, replacing the first.
    await unattributed();
    expect(sink.conversations, hasLength(2));
    expect(sink.conversations[1]['id'], sink.conversations[0]['id']);
    expect(sink.conversations[1]['tag'], sink.conversations[0]['tag']);
    // In front and reading it: nothing.
    service.appInForeground = true;
    service.markVisibleChat(Object(), 'conn-a', 'default', 'sess-1');
    await unattributed();
    expect(sink.conversations, hasLength(2));
    expect(plainShows, isEmpty);
    // «Never», when chosen: nothing in the background either.
    service.appInForeground = false;
    await service.setFollowedReplyMode(FollowedReplyMode.never);
    await unattributed();
    expect(sink.conversations, hasLength(2));
    // A turn this chat started keeps the ordinary rules under «Never».
    await service.turnReplyReady(
      turn: ReplyNoticeTurn()
        ..canonical = true
        ..locallyStarted = true,
      preview: 'private reply',
      connId: 'conn-a',
      profile: 'default',
      sessionId: 'sess-1',
      session: 'private conversation',
    );
    expect(sink.conversations, hasLength(3));
  });

  test('Never, once chosen, silences replies sent elsewhere only', () async {
    await setUpService({'notif_hide_sensitive_content': false});
    await service.setFollowedReplyMode(FollowedReplyMode.never);
    expect(service.followedReplyMode, FollowedReplyMode.never);
    await socketReply('external');
    expect(sink.conversations, isEmpty);
    final key = PhoneSubmissions.key('conn-a', '', 'sess-1', 'from-this-phone');
    await PhoneSubmissions.remember(key);
    await socketReply('from-this-phone', conn: 'conn-b');
    await socketReply('from-this-phone', profile: 'other');
    expect(sink.conversations, isEmpty);
    await socketReply('from-this-phone');
    expect(sink.conversations, hasLength(1));
  });

  test(
    'Away uses the foreground route including connection and profile',
    () async {
      await setUpService({});
      await service.setFollowedReplyMode(FollowedReplyMode.away);
      service.appInForeground = true;
      final old = Object();
      service.markVisibleChat(old, 'old', '', 'sess-1');
      service.markVisibleChat(Object(), 'conn-a', 'default', 'sess-1');
      service.clearVisibleChat(old);
      final banners = <InAppNotice>[];
      final sub = service.inAppNotices.listen(banners.add);
      addTearDown(sub.cancel);
      await socketReply('visible');
      await socketReply('different-connection', conn: 'conn-b');
      await socketReply('different-profile', profile: 'bot');
      await socketReply('different-session', session: 'sess-2');
      await Future<void>.delayed(Duration.zero);
      expect(banners.map((notice) => notice.open.sessionId), [
        'sess-1',
        'sess-1',
        'sess-2',
      ]);
      expect(
        banners.map((notice) => notice.body),
        everyElement(isNot(contains('private reply'))),
      );
      service.appInForeground = false;
      await socketReply('home-button');
      // Every notice is a rich card while the renderer is there (b06240f).
      expect(sink.conversations, hasLength(1));
      expect(plainShows, isEmpty);
    },
  );

  test(
    'Always in the visible chat respects system foreground choice, hide details, '
    'master, reply switch, active voice and silence markers',
    () async {
      await setUpService({});
      service.appInForeground = true;
      service.markVisibleChat(Object(), 'conn-a', 'default', 'sess-1');
      await service.setEvenInForeground(true);
      await service.setFollowedReplyMode(FollowedReplyMode.always);
      final locked = ValueNotifier(true);
      service.enableChatReadSync(locked: locked);
      await socketReply('while-locked');
      expect(sink.conversations, isEmpty);
      locked.value = false;
      await socketReply('shown');
      expect(sink.conversations, hasLength(1));
      expectPrivate(sink.conversations.single);
      await service.setEnabled(false);
      await socketReply('master-off');
      await service.setEnabled(true);
      await service.setNotifyReplies(false);
      await socketReply('replies-off');
      await service.setNotifyReplies(true);
      service.activeVoiceSessionId = 'sess-1';
      await socketReply('active-voice');
      service.activeVoiceSessionId = null;
      await socketReply('silent', preview: 'NO_REPLY');
      expect(sink.conversations, hasLength(1));
      expect(plainShows, isEmpty);
    },
  );

  test(
    'background read and socket replay share one notice for the submission',
    () async {
      await setUpService({'notif_hide_sensitive_content': false});
      await service.setFollowedReplyMode(FollowedReplyMode.away);
      final identity = ReplyNoticeTurn()..canonical = true;
      expect(
        await finish(
          'other answer',
          identity: identity,
          submission: 'external-race',
        ),
        isNotNull,
      );
      expect(identity.submissionId, 'external-race');
      // Even a new chat object (e.g. after a reconnect) sees the durable claim.
      await socketReply('external-race');
      expect(sink.conversations, hasLength(1));
    },
  );

  test(
    'Never also suppresses an identified completion from the background check',
    () async {
      await setUpService({'notif_hide_sensitive_content': false});
      await service.setFollowedReplyMode(FollowedReplyMode.never);
      expect(
        await finish(
          'other answer',
          identity: ReplyNoticeTurn()..canonical = true,
          submission: 'external-never',
        ),
        isNull,
      );
      expect(plainShows, isEmpty);
    },
  );

  test('App Lock keeps an external reply private in the background', () async {
    await setUpService({
      'notif_hide_sensitive_content': false,
      'app_lock_enabled': true,
    });
    await service.setFollowedReplyMode(FollowedReplyMode.always);
    await socketReply('locked');
    expect(sink.conversations, hasLength(1));
    expectPrivate(sink.conversations.single);
    expect(plainShows, isEmpty);
  });

  group('content shown', () {
    setUp(() => setUpService({'notif_hide_sensitive_content': false}));

    test('the reply, line by line, past 120 characters', () async {
      final card = (await finish(longReply))!;
      final text = '${card['text']}';
      expect(text, contains('Segunda línea: ventas +12 %.'));
      expect(text, contains('aquí mismo.'));
      expect(text, contains('\n'));
      final message = (card['messages']! as List).single as Map;
      expect(message['text'], text);
      // Who finished and which chat stay named.
      expect(jsonEncode(card), contains('terminó'));
      expect(jsonEncode(card), contains('Informe de ventas'));
      // The lock screen: who and the state, never the reply or the chat.
      expect(card['publicTitle'], 'Hermes');
      expect(card['publicText'], 'Terminó');
      expect('${card['summaryLine']}', isNot(contains('Primera')));
      expect('${card['summaryLine']}', isNot(contains('Informe')));
    });

    test('credentials and code are left out', () async {
      final card = (await finish(
        'Hecho. La clave es sk-abcdefghijklmnopqrstu\n'
        '```\nrm -rf /tmp/secreto\n```\n'
        'Fin.',
      ))!;
      final json = jsonEncode(card);
      expect(json, contains('Hecho.'));
      expect(json, contains('Fin.'));
      expect(json, isNot(contains('sk-abcdefghijklmnopqrstu')));
      expect(json, isNot(contains('rm -rf')));
    });

    test('bounded: at most 24 lines and 1,000 characters', () async {
      final lines = [
        for (var i = 0; i < 40; i++) 'Línea $i ${'x' * 150}',
      ].join('\n');
      final card = (await finish(lines))!;
      final text = '${card['text']}';
      expect(text.split('\n').length, lessThanOrEqualTo(24));
      expect(text.runes.length, lessThanOrEqualTo(notificationExpandedTextMax));
      expect(text, endsWith('…'));
    });

    test('nothing readable (only code): never an empty card', () async {
      final card = (await finish('```\nprint(1)\n```'))!;
      expect('${card['text']}'.trim(), isNotEmpty);
      expect(jsonEncode(card), isNot(contains('print(1)')));
    });

    test('a closing silence marker is dropped, the reply shown', () async {
      final card = (await finish('Hecho\n[SILENT]'))!;
      expect('${card['text']}', contains('Hecho'));
      expect(jsonEncode(card), isNot(contains('SILENT')));
    });

    test('an exact marker: nothing announced', () async {
      expect(await finish('[SILENT]'), isNull);
      expect(plainShows, isEmpty);
    });

    test('«Silent.» outside Bot Chat is a reply (fix3 narrow rule)', () async {
      final card = (await finish('Silent.'))!;
      expect('${card['text']}', contains('Silent.'));
    });
  });

  group('content hidden', () {
    test('by default (never chosen): no reply text anywhere', () async {
      await setUpService({});
      final card = (await finish(longReply))!;
      final json = jsonEncode(card);
      expect(json, isNot(contains('Primera línea')));
      expect(json, isNot(contains('Informe de ventas')));
      expect(card['text'], 'Nueva actividad en Hermes');
    });

    test('App Lock on hides it even with the switch off', () async {
      await setUpService({
        'notif_hide_sensitive_content': false,
        'app_lock_enabled': true,
      });
      final card = (await finish(longReply))!;
      final json = jsonEncode(card);
      expect(json, isNot(contains('Primera línea')));
      expect(json, isNot(contains('Informe de ventas')));
    });
  });

  test(
    'Bot Chat: «SILENT» follows the server rules, nothing announced',
    () async {
      await setUpService({'notif_hide_sensitive_content': false});
      expect(
        await finish('SILENT', surface: NotificationChatSurface.bot),
        isNull,
      );
      expect(plainShows, isEmpty);
    },
  );

  test('the check keeps the reply\'s lines (no 120-character cut) and '
      'redacts credentials at the source', () {
    final outcome = liveTurnOutcomeOf(
      rowsWith('$longReply\nclave sk-abcdefghijklmnopqrstu'),
      startedAtMs: started,
    );
    expect(outcome.state, LiveTurnRemoteState.finished);
    expect(outcome.preview, contains('\n'));
    expect(outcome.preview, contains('Segunda línea'));
    expect(outcome.preview, isNot(contains('sk-abcdefghijklmnopqrstu')));
  });
}

final class _Sink implements RichNotificationSink {
  final live = <Map<String, Object?>>[];
  final conversations = <Map<String, Object?>>[];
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
    conversations.add(args);
    return true;
  }

  @override
  Future<void> postLiveUpdate(Map<String, Object?> args) async =>
      live.add(args);
}
