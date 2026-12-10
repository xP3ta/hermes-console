// Review 4 of 1.5.0: what a notice may show.
// - I-1: with App Lock on and the app away, no notice carries a reply or the
//   name of a chat, whichever path posts it; in front, or without the lock,
//   nothing changes.
// - M-1: the redaction is linear, so a long run of odd characters costs
//   little.
// - M-2: common credential shapes are left out, and the reply is redacted
//   before it is cut, so a cut never leaves part of a key readable.
// - M-3: the lock-screen version of a chat's card names who, never the chat.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/notifications/bot_face_bitmap.dart';
import 'package:hermes_android/core/services/notifications/notification_delivery_store.dart';
import 'package:hermes_android/core/services/notifications/notification_preview.dart';
import 'package:hermes_android/core/services/notifications/notification_service.dart';
import 'package:hermes_android/core/services/notifications/notification_strings.dart';
import 'package:hermes_android/core/services/notifications/rich_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart' as sqflite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/remove_test_dir.dart';

const es = NotifL10n(true);

const _chat = 'Chat privado';
const _reply =
    'Primera línea.\nSegunda línea privada.\nTercera: el diagnóstico médico.';

/// Everything a card or a plain notice puts on screen. The open/action
/// payloads are data handed back on a tap, never shown, so they stay out.
String _shown(Map<String, Object?> card) {
  final parts = <Object?>[
    card['title'],
    card['text'],
    card['subText'],
    card['conversationTitle'],
    card['publicTitle'],
    card['publicText'],
    card['publicConversationTitle'],
    card['summaryLine'],
    for (final m in (card['messages'] as List?) ?? const []) ...[
      (m as Map)['text'],
      m['senderName'],
    ],
    for (final a in (card['actions'] as List?) ?? const []) ...[
      (a as Map)['label'],
      a['hint'],
      ...?(a['choices'] as List?),
    ],
  ];
  return parts.whereType<Object>().join(' | ');
}

String _shownPlain(MethodCall call) {
  final args = call.arguments as Map;
  final specifics = args['platformSpecifics'] as Map?;
  final style = specifics?['styleInformation'] as Map?;
  return [
    args['title'],
    args['body'],
    style?['bigText'],
    style?['contentTitle'],
    style?['summaryText'],
  ].whereType<Object>().join(' | ');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  sqflite.databaseFactory = databaseFactoryFfi;

  group('I-1 App Lock and the notices of the running app', () {
    const plugin = MethodChannel('dexterous.com/flutter/local_notifications');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late Directory dir;
    late _Sink sink;
    late NotificationService service;
    late List<MethodCall> shows;

    Future<void> setUpService({
      required bool lock,
      bool foreground = false,
    }) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      shows = [];
      messenger.setMockMethodCallHandler(plugin, (call) async {
        if (call.method == 'show') shows.add(call);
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
      SharedPreferences.setMockInitialValues({
        'app_locale': 'es',
        'notif_perm_requested': true,
        // The person allowed content (#233)…
        'notif_hide_sensitive_content': false,
        // …and locked the app.
        'app_lock_enabled': lock,
      });
      dir = await Directory.systemTemp.createTemp('notif-rev4-');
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
            ..appInForeground = foreground;
      if (foreground) {
        // In front, about another chat, with foreground alerts asked for:
        // the one case a system card is posted while the app is unlocked.
        await service.setEvenInForeground(true);
        service.visibleSessionId = 'another-chat';
      }
    }

    tearDown(() async {
      await service.closeDelivery();
      messenger.setMockMethodCallHandler(plugin, null);
      debugDefaultTargetPlatformOverride = null;
      await removeTestDir(dir);
    });

    String everything() => [
      for (final p in sink.posts) _shown(p),
      for (final c in shows) _shownPlain(c),
    ].join('\n');

    Future<void> chatReply() => service.replyReady(
      preview: _reply,
      session: _chat,
      connId: 'conn-a',
      sessionId: 'sess-1',
      replyable: true,
    );

    Future<void> botReply() => service.replyReady(
      preview: _reply,
      session: 'Bot Chat',
      connId: 'conn-a',
      sessionId: 'sess-2',
      profile: 'builder',
      surface: NotificationChatSurface.bot,
    );

    Future<void> failure() => service.replyFailed(
      session: _chat,
      detail: 'diagnóstico médico',
      connId: 'conn-a',
      sessionId: 'sess-3',
    );

    Future<void> approval() => service.approvalPending(
      tool: 'cat informe-medico.txt',
      command: 'cat informe-medico.txt',
      connId: 'conn-a',
      sessionId: 'sess-4',
      sessionTitle: _chat,
      runId: 'runtime-1',
      approvalId: 'req-1',
      approvalChoices: const ['once', 'session', 'always', 'deny'],
    );

    Future<void> question() => service.questionPending(
      connId: 'conn-a',
      sessionId: 'sess-5',
      requestId: 'srq-1',
      sessionTitle: _chat,
      question: '¿Envío el diagnóstico médico?',
      choices: const ['Sí', 'No'],
    );

    test(
      'locked, app away: no reply text and no chat name, any path',
      () async {
        await setUpService(lock: true);
        await chatReply();
        await botReply();
        await failure();
        await approval();
        await question();
        final shown = everything();
        expect(sink.posts.length + shows.length, greaterThanOrEqualTo(5));
        expect(shown, isNot(contains('diagnóstico')));
        expect(shown, isNot(contains('Segunda línea')));
        expect(shown, isNot(contains('Primera línea')));
        expect(shown, isNot(contains('informe-medico')));
        expect(shown, isNot(contains(_chat)));
        // Nothing is approved or answered from a locked tray.
        for (final card in sink.posts) {
          final ids = [
            for (final a in (card['actions'] as List?) ?? const [])
              (a as Map)['id'],
          ];
          expect(ids, isNot(contains('approve')));
          expect(ids, isNot(contains('answer')));
          expect(ids, isNot(contains('reply')));
        }
      },
    );

    test('no lock, app away: the content stays (unchanged)', () async {
      await setUpService(lock: false);
      await chatReply();
      await botReply();
      await approval();
      await question();
      final shown = everything();
      expect(shown, contains('Tercera: el diagnóstico médico.'));
      expect(shown, contains(_chat));
      expect(shown, contains('cat informe-medico.txt'));
      expect(shown, contains('¿Envío el diagnóstico médico?'));
    });

    test('locked, app in front: the content stays (unchanged)', () async {
      await setUpService(lock: true, foreground: true);
      await chatReply();
      await approval();
      final shown = everything();
      expect(shown, contains('Tercera: el diagnóstico médico.'));
      expect(shown, contains(_chat));
      expect(shown, contains('cat informe-medico.txt'));
    });

    test('the lock follows the app: away hides, back in front shows', () async {
      await setUpService(lock: true);
      expect(service.hideSensitiveContent, isTrue);
      service
        ..appInForeground = true
        ..visibleSessionId = 'another-chat';
      expect(service.hideSensitiveContent, isFalse);
    });

    test('M-3: the lock-screen version of a chat result names who', () async {
      await setUpService(lock: false);
      await chatReply();
      final card = sink.posts.single;
      expect(card['conversationTitle'], _chat);
      expect(card['publicTitle'], 'Hermes');
      expect(card['publicConversationTitle'], 'Hermes');
    });
  });

  group('M-3 public conversation title', () {
    RichMessage message() => const RichMessage(
      senderKey: 'hermes:default',
      senderName: 'Hermes',
      text: 'Hola',
      timeMs: 0,
    );

    test('a chat with a private title shows who on the lock screen', () {
      final args = const RichNotificationBuilder(es).conversation(
        tag: 't',
        conversationId: 'c',
        conversationTitle: _chat,
        isGroup: true,
        messages: [message()],
        open: const NotificationOpen(connId: 'conn-a'),
        publicTitle: 'Hermes',
      );
      expect(args['publicConversationTitle'], 'Hermes');
      expect(args['summaryLine'], isNot(contains(_chat)));
    });

    test('a room keeps its name, as before', () {
      final args = const RichNotificationBuilder(es).conversation(
        tag: 't',
        conversationId: 'c',
        conversationTitle: 'Sala de diseño',
        isGroup: true,
        messages: [message()],
        open: const NotificationOpen(connId: 'conn-a'),
      );
      expect(args['publicConversationTitle'], 'Sala de diseño');
    });
  });

  group('M-2 credential shapes', () {
    final leaks = <String, ({String input, String secret})>{
      'postgres userinfo': (
        input:
            'Listo.\nDATABASE_URL=postgres://admin:S3cr3tPw@db.internal:5432/app',
        secret: 'S3cr3tPw',
      ),
      'redis userinfo, no user': (
        input: 'Listo.\nredis://:hunter2pass@cache:6379/0',
        secret: 'hunter2pass',
      ),
      'amqp userinfo in prose': (
        input: 'Listo.\nConéctate a amqp://bus:Rabb1tPw@mq.local/vhost ahora.',
        secret: 'Rabb1tPw',
      ),
      'AWS_SECRET_ACCESS_KEY': (
        input:
            'Listo.\nAWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY',
        secret: 'wJalrXUtnFEMI',
      ),
      'aws ini style': (
        input:
            'Listo.\naws_secret_access_key = wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY',
        secret: 'wJalrXUtnFEMI',
      ),
      'PRIVATE_KEY': (
        input:
            'Listo.\nPRIVATE_KEY=0x4c0883a69102937d6231471b5dbb6204fe5129617082792ae468d01a3f362318',
        secret: '4c0883a691',
      ),
      'Telegram bot token': (
        input:
            'Listo.\nTELEGRAM_BOT=123456789:AAHdqTcvCH1vGWJxfSeofSAs0K5PALDsaw',
        secret: 'AAHdqTcvCH1v',
      ),
      'Telegram bot token in its API URL': (
        input:
            'Listo.\nPrueba https://api.telegram.org/bot123456789:AAHdqTcvCH1vGWJxfSeofSAs0K5PALDsaw/getMe',
        secret: 'AAHdqTcvCH1v',
      ),
      'Telegram bot token alone': (
        input:
            'Listo.\nEl token es 7123456789:AAHdqTcvCH1vGWJxfSeofSAs0K5PALDsaw.',
        secret: 'AAHdqTcvCH1v',
      ),
      'a PEM block in prose': (
        input:
            'Listo.\nAquí va:\n-----BEGIN OPENSSH PRIVATE KEY-----\n'
            'b3BlbnNzaC1rZXktdjEAAAAABG5vbmU\n'
            '-----END OPENSSH PRIVATE KEY-----\nFin.',
        secret: 'b3BlbnNzaC1rZXkt',
      ),
      'a PEM block with no end': (
        input:
            'Listo.\n-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEAu1SU1LfVLPHCozMxH2Mo',
        secret: 'MIIEowIBAAKCAQEA',
      ),
      'a key name longer than forty characters': (
        input:
            'Listo.\nXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX_API_KEY=v4lueS3cret',
        secret: 'v4lueS3cret',
      ),
    };
    for (final e in leaks.entries) {
      test('${e.key} is left out', () {
        final out = notificationExpandedText(e.value.input);
        expect(out, startsWith('Listo.'));
        expect(out, isNot(contains(e.value.secret)));
      });
    }

    // Normal text keeps every word.
    const plain = <String>[
      'Tokens: 1200 de entrada y 300 de salida.',
      'Passwords: cámbialas cada trimestre.',
      'Secrets of the trade: paciencia.',
      'Clona ssh://git@github.com/acme/app.git y listo.',
      'Quedamos a las 12:30 o a las 18:45.',
      'Mira https://example.com/a@b y https://example.com/x?y=1.',
      'La private key: está en el gestor, no aquí.',
      'El pedido 123456789:entregado sigue en curso.',
      'Ratio 1:2 y versión 3.4.5:alpha.',
      'Más info en mailto:ana@example.com o en http://localhost:8080/.',
    ];
    for (final line in plain) {
      test('keeps «$line»', () {
        expect(notificationExpandedText(line), line);
      });
    }

    test('a key cut by the 4,000 bound is never left readable', () {
      // A closed code fence fills most of the old window, so the reply's
      // own text starts just before the cut, and a key straddles it.
      final code = '```\n${'x' * 3900}\n```\n';
      final head = '$code${'Listo, la clave es '}';
      final pad =
          'y' * (NotificationService.replyPreviewSourceMax - head.length - 15);
      final reply = '$head$pad AKIAIOSFODNN7EXAMPLE y sigue el texto.';
      final out = notificationExpandedText(
        NotificationService.replyPreviewSource(reply),
      );
      expect(out, isNot(contains('AKIAIOSF')));
      expect(out, isNot(contains('IOSFODNN')));
    });

    test('a key cut where the redaction stops is never left readable', () {
      // Code is left out of the notice, so text far past 4,000 characters
      // can still reach it: wherever the bound on what is redacted falls,
      // the key across it never shows.
      for (var fill = 15900; fill <= 16100; fill += 3) {
        final reply =
            '```\n${'x' * fill}\n```\nListo, la clave AKIAIOSFODNN7EXAMPLE y más.';
        final out = notificationExpandedText(
          NotificationService.replyPreviewSource(reply),
        );
        expect(out, isNot(contains('AKIA')), reason: 'fill $fill');
      }
    });
  });

  group('M-1 the redaction is linear', () {
    final bad = <String, String>{
      'one long word': 'a' * 65536,
      'one long word with dashes': 'a-' * 32768,
      'many <': '<' * 65536,
      'a long digit run and a colon': '${'1' * 65535}:',
      'token_ repeated': 'token_' * 10923,
      'a long scheme-like run': '${'a' * 65530}://',
    };
    for (final e in bad.entries) {
      test(e.key, () {
        final watch = Stopwatch()..start();
        notificationRedactedSource(e.value);
        notificationExpandedText(e.value);
        watch.stop();
        // The quadratic form took one to three minutes here; the linear one
        // a few hundred milliseconds. Wide bound for slow machines.
        expect(watch.elapsedMilliseconds, lessThan(3000));
      });
    }

    test('the reply handed to the notices bounds what it redacts', () {
      final watch = Stopwatch()..start();
      for (final reply in ['a' * 262144, '<' * 262144, '1' * 262144]) {
        // What the main isolate does with it when a turn ends.
        final source = NotificationService.replyPreviewSource(reply);
        notificationExpandedText(source);
        notificationPreview(source);
      }
      watch.stop();
      expect(watch.elapsedMilliseconds, lessThan(3000));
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
