// Rich, interactive notifications for Bot Mode (spec 070 Phase 6).
//
// Dart owns every decision: plain-text copy, which actions exist, lock-screen
// redaction, and every server call. Kotlin (`HermesRichNotifications.kt`) only
// renders the Android templates and records button taps in a durable inbox.
import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import '../app_lock_sensitive_read_fence.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../utils/plain_preview.dart';
import 'notification_service.dart';
import 'notification_strings.dart';

/// Short, human, plain text: no Markdown symbols, one line, bounded.
String plainNotificationText(String? raw, {int max = 180}) {
  if (raw == null) return '';
  var text = plainPreview(raw);
  // Residual inline markers some previews keep after flattening.
  text = text
      .replaceAll(RegExp(r'[`*_~]{1,3}'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  final runes = text.runes.toList(growable: false);
  if (runes.length <= max) return text;
  final cut = String.fromCharCodes(runes.take(max - 1));
  final space = cut.lastIndexOf(' ');
  return '${(space > max * 0.6 ? cut.substring(0, space) : cut).trimRight()}…';
}

/// First line of a reply, plain.
String firstLinePlain(String? raw, {int max = 120}) {
  if (raw == null) return '';
  for (final line in raw.split('\n')) {
    final plain = plainNotificationText(line, max: max);
    if (plain.isNotEmpty) return plain;
  }
  return '';
}

/// The words of the notice the background check posts when it finds a chat
/// turn over: «xPeta · terminó» over the chat's title; with content hidden
/// (or no title) over the generic «Nueva actividad en Hermes». The agent's
/// name is what the live row already showed on the lock screen; the chat's
/// title is shown only where the user allowed content.
({String title, String body, String who}) liveTurnFinishedCopy(
  NotifL10n t, {
  required String who,
  required String chatTitle,
  required bool hideSensitive,
}) {
  final name = plainNotificationText(who, max: 40);
  final shown = name.isEmpty ? t.brand : name;
  final chat = hideSensitive ? '' : plainNotificationText(chatTitle, max: 80);
  return (
    title: t.liveFinishedTitle(shown),
    body: chat.isEmpty ? t.privateTitle : chat,
    who: shown,
  );
}

/// Bot Mode copy from the language catalogs, resolved without BuildContext like [NotifL10n].
extension BotNotificationCopy on NotifL10n {
  String approvalNeedsOk(String? command, String? description) {
    final cmd = plainNotificationText(command, max: 90);
    if (cmd.isNotEmpty) {
      return message('approvalNeedsOk', {'cmd': cmd});
    }
    final what = plainNotificationText(description, max: 90);
    if (what.isNotEmpty) {
      return message('approvalNeedsOk2', {'what': what});
    }
    return message('approvalNeedsOk3');
  }

  /// A question the agent stopped to ask, when its text cannot be shown.
  String get asksYou => message('asksYou');

  String needsYou(String who) => message('needsYou', {'who': who});
  String get newActivity => message('newActivity');
  String roundDone(List<String> replied) {
    if (replied.isEmpty) {
      return message('roundDone');
    }
    final names = _joinNames(replied);
    return replied.length == 1
        ? message('roundDone2', {'names': names})
        : message('roundDone3', {'names': names});
  }

  String _joinNames(List<String> names) {
    final unique = names.toSet().toList();
    if (unique.length == 1) return unique.first;
    final and = message('_joinNames');
    if (unique.length == 2) {
      return message('joinNamesPair', {
        'first': unique[0], 'conjunction': and, 'second': unique[1],
      });
    }
    final head = unique.length < 2
        ? unique.join()
        : message('joinNamesHead', {'first': unique[0], 'second': unique[1]});
    final rest = unique.length - 2;
    return message('_joinNames2', {'head': head, 'rest': rest});
  }

  String memberFailed(String who) =>
      message('memberFailed', {'who': who});
  // Console has no room retry (the card only offers Dismiss), so this copy
  // must not promise one.
  String get roomBlocked => message('roomBlocked');
  String isWorking(String who) =>
      message('isWorking', {'who': who});
  String isThinking(String who) =>
      message('isThinking', {'who': who});
  String roundReplied(int done, int total) =>
      message('roundReplied', {'done': done, 'total': total});
  String get roomWorking => message('roomWorking');
  String get thinking => message('thinking');
  String roundWorking(int round, int working, int total) => message('roundWorking', {'round': round, 'total': total, 'working': working});
  String botFinished(String bot, String firstLine) => firstLine.isEmpty
      ? message('botFinished', {'bot': bot})
      : message('botFinished2', {'bot': bot, 'firstLine': firstLine});
  String get you => message('you');

  String get actApprove => message('actApprove');
  String get actDeny => message('actDeny');
  String get actAlways => message('actAlways');
  String get actReply => message('actReply');
  String get actStop => message('actStop');
  String get actStopAll => message('actStopAll');

  /// Stop on a room's own Live Update: acts on that room only.
  String get actStopRoom => message('actStopRoom');
  String replyHint(String who) => message('replyHint', {'who': who});

  String get confirmApproved => message('confirmApproved');
  String get confirmDenied => message('confirmDenied');
  String get confirmStopping => message('confirmStopping');
  String get confirmRetrying => message('confirmRetrying');
  String get actRetry => message('actRetry');
  String get confirmSent => message('confirmSent');

  /// On an automation row: no more notices of that job or task. Its switch
  /// in the job / task screen turns them back on.
  String get actMute => message('actMute');
  String get confirmMuted => message('confirmMuted');

  /// Where a goal's row comes from.
  String get senderGoals => message('senderGoals');

  /// State of a standing goal, said under the goal's own text.
  String goalHead(String status) => switch (status) {
    'done' => message('goalHead'),
    'paused' => message('goalHead2'),
    'waiting' => message('goalHead3'),
    _ => message('goalHead4'),
  };
  String get confirmAlreadyAnswered =>
      message('confirmAlreadyAnswered');

  /// Stop on the live row of a chat turn, and its answer when the turn had
  /// already ended.
  String get actStopTurn => message('actStopTurn');
  String get confirmAlreadyFinished =>
      message('confirmAlreadyFinished');

  /// On a chat's finished reply: the card goes and the chat stops showing
  /// as unread.
  String get actMarkRead => message('actMarkRead');

  /// State of a chat's result, next to the app name on its card.
  String get resultDone => message('resultDone');

  /// The line of a chat turn that failed. The reason stays in the chat.
  String get resultFailedLine => message('resultFailedLine');

  /// An approval that left the pending list: answered here, on another
  /// device, or withdrawn by a stop. The watcher cannot tell which.
  String get confirmNoLongerPending =>
      message('confirmNoLongerPending');
  String get confirmFailed => message('confirmFailed');

  /// A reply that could not be delivered; the text waits in the composer.
  String get confirmReplyFailed => message('confirmReplyFailed');

  /// The server may have accepted the message but did not confirm it.
  String get confirmMaybeSent => message('confirmMaybeSent');

  /// Lock-screen / hidden-content Live Update copy.
  String get liveWorkingPublic => message('liveWorkingPublic');

  // ── Widgets / multi-room ────────────────────────────────────────────────
  String stepReplied(String who) => message('stepReplied', {'who': who});
  String stepWorking(String who) => message('stepWorking', {'who': who});
  String get working => message('working');

  /// Group summary suffix: "Atlas · 3 avisos".
  String get alertsLabel => message('alertsLabel');

  String routineDone(String routine, String line) => line.isEmpty
      ? message('routineDone', {'routine': routine})
      : message('routineDone2', {'line': line, 'routine': routine});
  String routineFailed(String routine) => message('routineFailed', {'routine': routine});

  // Generic Hermes cards (cron / kanban / runs / chats without a Bot).
  String get actViewResult => message('actViewResult');
  String get actViewReason => message('actViewReason');
  String get actOpenTask => message('actOpenTask');

  /// Sender of task-board cards (neutral ">_" face).
  String get senderTasks => message('senderTasks');

  /// Sender of scheduled-job cards (neutral ">_" face).
  String get senderScheduled => message('senderScheduled');

  /// State of a board task, said under the task's own title (the name is
  /// never repeated). [eventKinds] are the events read with the status and
  /// say why it stopped; [retry] is the event of a task that will run again.
  String kanbanHead(
    String status, {
    Set<String> eventKinds = const <String>{},
    String? retry,
  }) {
    if (retry != null) {
      return retry == 'crashed'
          ? message('kanbanHead')
          : message('kanbanHead2');
    }
    return switch (status) {
      'done' => message('kanbanHead3'),
      'blocked' when eventKinds.contains('gave_up') => message('kanbanHead4'),
      'blocked' => message('kanbanHead5'),
      'triage' when eventKinds.contains('block_loop_detected') => message('kanbanHead6'),
      'triage' => message('kanbanHead7'),
      _ => message('kanbanHead8'),
    };
  }

  /// State of a scheduled job's run, said under the job's own name.
  String cronHead(bool ok) =>
      ok ? message('cronHead') : message('cronHead2');

  // Lock-screen lines: the state, never names, commands or messages.
  String get publicDone => message('publicDone');
  String get publicFailed => message('publicFailed');
  String get publicNeedsYou => message('publicNeedsYou');

  /// Ongoing summary when more rooms work than Live Updates are shown.
  String roomsWorking(int n) => message('roomsWorking', {'n': n});

  // ── Room Live Update polish (1.2.14) ────────────────────────────────────
  /// Stops the room's current round (same call as the room's Stop).
  String get actStopRound => message('actStopRound');

  /// Opens that room.
  String get actOpenRoom => message('actOpenRoom');

  /// Expanded per-member row state ("Respondió · 00:41").
  String rowReplied(String? after) => after == null
      ? message('rowReplied')
      : message('rowReplied2', {'after': after});
  String get rowTyping => message('rowTyping');
  String get rowWaiting => message('rowWaiting');
  String get rowNeedsYou => message('rowNeedsYou');
  String get rowFailed => message('rowFailed');

  /// Inline member state after the speaker ("Atlas respondió · 00:41").
  String inlineReplied(String who, String? after) => after == null
      ? message('inlineReplied', {'who': who})
      : message('inlineReplied2', {'after': after, 'who': who});
  String inlineTyping(String who) => message('inlineTyping', {'who': who});
  String inlineWaiting(String who) => message('inlineWaiting', {'who': who});
  String inlineNeedsYou(String who) =>
      message('inlineNeedsYou', {'who': who});
  String inlineFailed(String who) =>
      message('inlineFailed', {'who': who});

  /// Lock-safe state word of a quiet card in the grouped summary line.
  String summaryState(int accent) => switch (accent) {
    RichAccent.done => message('summaryState'),
    RichAccent.failed => message('summaryState2'),
    RichAccent.needsYou => message('summaryState3'),
    _ => message('summaryState4'),
  };
}

/// "mm:ss" of a reply offset (minutes are not capped at 59).
String roundClock(int ms) {
  final total = ms < 0 ? 0 : ms ~/ 1000;
  final m = (total ~/ 60).toString().padLeft(2, '0');
  final sec = (total % 60).toString().padLeft(2, '0');
  return '$m:$sec';
}

/// Notification accent colours per state (ARGB). The small icon and
/// actions take this tint via `setColor` (never colorized).
abstract final class RichAccent {
  static const int working = 0xFF2F7CF6;
  static const int done = 0xFF32D74B;
  static const int needsYou = 0xFFF5A623;
  static const int failed = 0xFFEF4D4D;
  static const int brand = 0xFFE8821C;
}

/// Which executor handles an action.
enum NotificationActionRoute {
  /// Hosted room: `groups.approve` / `groups.stop` / `groups.send`.
  room,

  /// Old notifications of a REST run: decoded, answered by opening the app.
  run,

  /// Live chat approval owned by the UI `ActiveChatService`.
  chat,

  /// Bot Chat inline reply: `session.resume` + `prompt.submit`.
  botChat,

  /// Scheduled job: `POST /api/cron/jobs/{id}/trigger` (Retry on a failed
  /// run), the same call as the Cron screen's "Run now".
  cron,

  /// A chat session by its stored id: stop its running turn (the chat's own
  /// Stop when the UI holds it, `session.interrupt` otherwise), answer its
  /// open question, reply to it (`session.resume` + `prompt.submit`) or mark
  /// it read.
  session,

  /// A board task by its id (mute its notices). Local: no server call.
  kanban,
}

/// Secret-free action payload carried by notification/widget buttons.
///
/// It only holds opaque identifiers the server already validates; tokens and
/// URLs with credentials never enter it.
@immutable
class NotificationActionPayload {
  static const int version = 1;

  final NotificationActionRoute route;
  final String connId;
  final String? profile;
  final String? roomId;
  final String? requestId;
  final String? taskId;
  final String? memberId;
  final int? executionGeneration;
  final List<String> choices;
  final String? runId;
  final String? sessionId;
  final String? threadId;
  final String? title;

  /// Room authority gateway (only used to address the room draft when a
  /// reply has to wait in the composer).
  final String? authorityId;

  const NotificationActionPayload({
    required this.route,
    required this.connId,
    this.profile,
    this.roomId,
    this.requestId,
    this.taskId,
    this.memberId,
    this.executionGeneration,
    this.choices = const [],
    this.runId,
    this.sessionId,
    this.threadId,
    this.title,
    this.authorityId,
  });

  static final RegExp _opaque = RegExp(
    r'^[A-Za-z0-9][A-Za-z0-9._:@+-]{0,255}$',
  );

  String encode() => jsonEncode({
    'v': version,
    'route': route.name,
    'conn': connId,
    'profile': ?profile,
    'room': ?roomId,
    'rid': ?requestId,
    'task': ?taskId,
    'member': ?memberId,
    'gen': ?executionGeneration,
    if (choices.isNotEmpty) 'choices': choices,
    'run': ?runId,
    'sid': ?sessionId,
    'thread': ?threadId,
    'title': ?title,
    'auth': ?authorityId,
  });

  static NotificationActionPayload? tryParse(String? raw) {
    if (raw == null || raw.isEmpty || raw.length > 8000) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded['v'] != version) return null;
      final route = NotificationActionRoute.values
          .where((r) => r.name == decoded['route'])
          .firstOrNull;
      final conn = decoded['conn'];
      if (route == null || conn is! String || !_opaque.hasMatch(conn)) {
        return null;
      }
      String? id(String key) {
        final value = decoded[key];
        if (value == null) return null;
        if (value is! String || !_opaque.hasMatch(value)) {
          throw const FormatException('invalid id');
        }
        return value;
      }

      final gen = decoded['gen'];
      if (gen != null && (gen is! int || gen < 0)) return null;
      final rawChoices = decoded['choices'];
      final choices = <String>[
        if (rawChoices is List)
          for (final c in rawChoices)
            if (c is String &&
                const {'once', 'session', 'always', 'deny'}.contains(c))
              c,
      ];
      final title = decoded['title'];
      final payload = NotificationActionPayload(
        route: route,
        connId: conn,
        profile: id('profile'),
        roomId: id('room'),
        requestId: id('rid'),
        taskId: id('task'),
        memberId: id('member'),
        executionGeneration: gen as int?,
        choices: List.unmodifiable(choices),
        runId: id('run'),
        sessionId: id('sid'),
        threadId: id('thread'),
        title: title is String && title.length <= 120 ? title : null,
        authorityId: id('auth'),
      );
      return payload._valid ? payload : null;
    } catch (_) {
      return null;
    }
  }

  bool get _valid => switch (route) {
    NotificationActionRoute.room => roomId != null,
    NotificationActionRoute.run => runId != null,
    NotificationActionRoute.chat => sessionId != null && requestId != null,
    NotificationActionRoute.botChat => sessionId != null && profile != null,
    NotificationActionRoute.cron => taskId != null,
    NotificationActionRoute.session => sessionId != null,
    NotificationActionRoute.kanban => taskId != null,
  };

  bool get isRoomApproval =>
      route == NotificationActionRoute.room &&
      requestId != null &&
      taskId != null &&
      memberId != null &&
      executionGeneration != null;
}

/// One tapped button delivered by the native inbox.
@immutable
class PendingNotificationAction {
  final String uid;
  final String? claimToken;
  final String phase;
  final String action;
  final NotificationActionPayload payload;
  final String? text;
  final int notificationId;
  final String? tag;
  final String source;

  /// A previous executor claimed this tap but never acknowledged it (its
  /// isolate died mid-flight). Idempotent routes run again; others must not.
  final bool reclaimed;

  /// Nobody executed the tap in time and the user was already told it
  /// failed. It is never executed; a reply's text moves to the composer.
  final bool expired;

  const PendingNotificationAction({
    required this.uid,
    this.claimToken,
    this.phase = 'prepared',
    required this.action,
    required this.payload,
    required this.notificationId,
    this.text,
    this.tag,
    this.source = 'notification',
    this.reclaimed = false,
    this.expired = false,
  });

  static PendingNotificationAction? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final payload = NotificationActionPayload.tryParse(
      raw['payload'] as String?,
    );
    final uid = raw['uid'];
    final action = raw['action'];
    if (payload == null || uid is! String || action is! String) return null;
    final id = raw['notificationId'];
    return PendingNotificationAction(
      uid: uid,
      claimToken: raw['claimToken'] as String?,
      phase: raw['phase'] as String? ?? 'uncertain',
      action: action,
      payload: payload,
      text: raw['text'] as String?,
      notificationId: id is int ? id : 0,
      tag: raw['tag'] as String?,
      source: raw['source'] as String? ?? 'notification',
      reclaimed: raw['reclaimed'] == true,
      expired: raw['expired'] == true,
    );
  }
}

/// A message in a conversation notification.
@immutable
class RichMessage {
  final String? senderKey;
  final String senderName;
  final String text;
  final String? iconPath;
  final int timeMs;

  const RichMessage({
    required this.senderKey,
    required this.senderName,
    required this.text,
    required this.timeMs,
    this.iconPath,
  });

  Map<String, Object?> toMap() => {
    'senderKey': senderKey ?? 'hermes-user',
    'senderName': senderName,
    'text': text,
    'iconPath': ?iconPath,
    'timeMs': timeMs,
  };
}

@immutable
class RichAction {
  final String id;
  final String label;
  final bool remoteInput;
  final String? hint;
  final bool smartReplies;

  /// Answers the request itself offers (an inline reply shows them as
  /// one-tap choices).
  final List<String> choices;

  const RichAction(
    this.id,
    this.label, {
    this.remoteInput = false,
    this.hint,
    this.smartReplies = false,
    this.choices = const [],
  });

  Map<String, Object?> toMap() => {
    'id': id,
    'label': label,
    if (remoteInput) 'remoteInput': true,
    'hint': ?hint,
    if (smartReplies) 'smartReplies': true,
    if (choices.isNotEmpty) 'choices': choices,
  };
}

/// Stable notification addresses (tag + id) per Bot/room.
abstract final class RichNotificationIds {
  static const int conversation = 1;
  static const int live = 2;
  static String roomTag(String connId, String roomId) =>
      'hermes.room.${_short('$connId/$roomId')}';
  static String botTag(String connId, String profile) =>
      'hermes.bot.${_short('$connId/$profile')}';

  /// One address per chat of a profile: its live row and its result.
  static String chatTag(String connId, String profile, String sessionId) =>
      'hermes.chat.${_short('$connId/$profile/$sessionId')}';
  static int approval(String requestId) => 1000 + (_fnv(requestId) & 0x7FFF);

  static String _short(String value) =>
      _fnv(value).toRadixString(16).padLeft(8, '0');

  static int _fnv(String value) {
    var hash = 0x811C9DC5;
    for (final unit in utf8.encode(value)) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash;
  }
}

/// Pure builders for the `hermes/rich_notifications` channel arguments.
class RichNotificationBuilder {
  const RichNotificationBuilder(this.t);

  final NotifL10n t;

  /// Approval: time-sensitive conversation card with the offered choices.
  /// The public (lock-screen) version hides the command.
  Map<String, Object?> approval({
    required String tag,
    required String conversationId,
    required String conversationTitle,
    required bool isGroup,
    required String botKey,
    required String botName,
    String? botIconPath,
    String? command,
    String? description,
    required NotificationActionPayload action,
    required NotificationOpen open,
    required List<String> offered,
    required int nowMs,
    bool hideSensitive = false,
    bool allowAlways = true,
    String? shortcutIconPath,
  }) {
    final text = t.approvalNeedsOk(command, description);
    // A card that hides the command («X te necesita») never offers to
    // approve it: Deny and Open only; approving happens in the app.
    final actions = <RichAction>[
      if (!hideSensitive && offered.contains('once'))
        RichAction('approve', t.actApprove),
      if (offered.contains('deny')) RichAction('deny', t.actDeny),
      if (!hideSensitive &&
          allowAlways &&
          offered.contains('always') &&
          !offered.contains('once'))
        RichAction('always', t.actAlways),
      RichAction('open', t.actOpen),
    ].take(3).toList();
    final visibleText = hideSensitive ? t.needsYou(botName) : text;
    return {
      'id': RichNotificationIds.approval(action.requestId ?? ''),
      'tag': tag,
      'channel': 'approvals',
      'title': isGroup ? conversationTitle : botName,
      'text': visibleText,
      'selfName': t.you,
      'isGroup': isGroup,
      'conversationId': conversationId,
      'conversationTitle': conversationTitle,
      'groupKey': conversationId,
      'alert': true,
      // Re-posting the same pending request never re-sounds.
      'onlyAlertOnce': true,
      'messages': [
        RichMessage(
          senderKey: botKey,
          senderName: botName,
          text: visibleText,
          iconPath: botIconPath,
          timeMs: nowMs,
        ).toMap(),
      ],
      'actions': [for (final a in actions) a.toMap()],
      // Lock screen: who, and that it waits. Never the command, nor the
      // chat's or room's title: a plain card from [botName], with no
      // conversation (its title and its shortcut's label are the chat's).
      'publicTitle': botName,
      'publicConversationTitle': botName,
      'publicIsGroup': false,
      'publicShortcut': false,
      'publicText': t.publicNeedsYou,
      'openPayload': open.toPayload(),
      'actionPayload': action.encode(),
      'shortcutIconPath': ?(shortcutIconPath ?? botIconPath),
      'accent': RichAccent.needsYou,
      'summaryLabel': t.alertsLabel,
    };
  }

  /// A question the agent stopped to ask (clarify): the question as the
  /// message, an inline answer and the choices the request offers. Without
  /// [answerAction] (a batch of questions, a password prompt, a read-only
  /// connection) the card only opens the chat. Same address space as an
  /// approval: one card per request.
  Map<String, Object?> question({
    required String tag,
    required String conversationId,
    required String conversationTitle,
    required bool isGroup,
    required String botKey,
    required String botName,
    String? botIconPath,
    required String requestId,
    String? question,
    List<String> choices = const [],
    NotificationActionPayload? answerAction,
    required NotificationOpen open,
    required int nowMs,
    bool hideSensitive = false,
    String? shortcutIconPath,
  }) {
    final asked = plainNotificationText(question, max: 240);
    final text = hideSensitive || asked.isEmpty ? t.asksYou : asked;
    return {
      'id': RichNotificationIds.approval(requestId),
      'tag': tag,
      'channel': 'approvals',
      'title': isGroup ? conversationTitle : botName,
      'text': text,
      'selfName': t.you,
      'isGroup': isGroup,
      'conversationId': conversationId,
      'conversationTitle': conversationTitle,
      'groupKey': conversationId,
      'alert': true,
      // Re-posting the same pending question never re-sounds.
      'onlyAlertOnce': true,
      'messages': [
        RichMessage(
          senderKey: botKey,
          senderName: botName,
          text: text,
          iconPath: botIconPath,
          timeMs: nowMs,
        ).toMap(),
      ],
      'actions': [
        if (answerAction != null && !hideSensitive)
          RichAction(
            'answer',
            t.actReply,
            remoteInput: true,
            hint: t.replyHint(botName),
            choices: [
              for (final c in choices.take(5))
                if (plainNotificationText(c, max: 60).isNotEmpty)
                  plainNotificationText(c, max: 60),
            ],
          ).toMap(),
        RichAction('open', t.actOpen).toMap(),
      ],
      // Lock screen: as an approval, who and that it asks; never the
      // question nor the chat's or room's title.
      'publicTitle': botName,
      'publicConversationTitle': botName,
      'publicIsGroup': false,
      'publicShortcut': false,
      'publicText': t.publicNeedsYou,
      'openPayload': open.toPayload(),
      'actionPayload': ?answerAction?.encode(),
      'shortcutIconPath': ?(shortcutIconPath ?? botIconPath),
      'accent': RichAccent.needsYou,
      'summaryLabel': t.alertsLabel,
    };
  }

  /// Conversation update (mention, round summary, failure, Bot Chat reply).
  Map<String, Object?> conversation({
    required String tag,
    required String conversationId,
    required String conversationTitle,
    required bool isGroup,
    required List<RichMessage> messages,
    required NotificationOpen open,
    NotificationActionPayload? replyAction,
    String? replyTo,
    bool alert = false,
    String? shortcutIconPath,
    bool hideSensitive = false,
    int accent = RichAccent.brand,
    String? openLabel,
    String channel = 'conversations',
    String? subText,
    String? text,
    String? alertKey,
    String? publicTitle,
    List<RichAction> extraActions = const [],
    NotificationActionPayload? action,
  }) {
    // [publicTitle]: the lock-screen name when the conversation title itself
    // is private (a chat's title). [extraActions] sit between Reply and Open
    // and carry [action] when there is no [replyAction].
    final payload = replyAction ?? action;
    final lockName = publicTitle ?? conversationTitle;
    final last = messages.isEmpty ? null : messages.last;
    final shown = hideSensitive
        ? [
            for (final m in messages.take(1))
              RichMessage(
                senderKey: m.senderKey,
                senderName: m.senderName,
                text: t.newActivity,
                iconPath: m.iconPath,
                timeMs: m.timeMs,
              ),
          ]
        : messages.length > 6
        ? messages.sublist(messages.length - 6)
        : messages;
    return {
      'id': RichNotificationIds.conversation,
      'tag': tag,
      'channel': channel,
      'title': isGroup
          ? conversationTitle
          : (last?.senderName ?? conversationTitle),
      'text': hideSensitive ? t.newActivity : (text ?? last?.text ?? ''),
      'subText': ?(hideSensitive ? null : subText),
      'selfName': t.you,
      'isGroup': isGroup,
      'conversationId': conversationId,
      'conversationTitle': conversationTitle,
      'groupKey': conversationId,
      'alert': alert,
      // Identity of the news this post carries: a re-post with the same key
      // updates in place without re-sounding; a new key alerts again even
      // on the same tag + id (a new round after a seen/dismissed card).
      'alertKey': ?alertKey,
      'messages': [for (final m in shown) m.toMap()],
      'actions': [
        if (replyAction != null && !hideSensitive)
          RichAction(
            'reply',
            t.actReply,
            remoteInput: true,
            hint: t.replyHint(replyTo ?? conversationTitle),
            smartReplies: true,
          ).toMap(),
        if (payload != null && !hideSensitive)
          for (final extra in extraActions.take(1)) extra.toMap(),
        RichAction('open', openLabel ?? t.actOpen).toMap(),
      ],
      'publicTitle': lockName,
      // The lock-screen conversation is titled the same: a chat's own title
      // stays off it (review 4 M-3); a room, with no [publicTitle], keeps
      // its name.
      'publicConversationTitle': lockName,
      'publicText': switch (accent) {
        RichAccent.done => t.publicDone,
        RichAccent.failed => t.publicFailed,
        RichAccent.needsYou => t.publicNeedsYou,
        _ => t.newActivity,
      },
      'openPayload': open.toPayload(),
      'actionPayload': ?payload?.encode(),
      'shortcutIconPath': ?shortcutIconPath,
      'accent': accent,
      'summaryLabel': t.alertsLabel,
      // Lock-safe line of the grouped "Hermes Console · N more" summary:
      // the same name the public version already shows, plus the state.
      'summaryLine': '$lockName · ${t.summaryState(accent)}',
    };
  }

  /// The end of a chat turn found by the background check (the app's socket
  /// was cut): one silent card titled «xPeta · terminó»
  /// ([liveTurnFinishedCopy]) at [tag]/[id], the address the chat's reply
  /// notice uses, so one replaces the other instead of stacking. With content
  /// shown it says [line] (the reply, already shaped by
  /// `notificationExpandedText`) under the chat's title; with no line, the
  /// chat's title. The chat's conversation keeps its own name
  /// ([conversationTitle]; the agent's when content is hidden) and the lock
  /// screen shows only who and «Terminó».
  Map<String, Object?> turnFinished({
    required String? tag,
    required int id,
    required String conversationId,
    required String ownerKey,
    required String who,
    required String chatTitle,
    required bool hideSensitive,
    required NotificationOpen open,
    required int nowMs,
    String line = '',
    NotificationActionPayload? action,
    String? iconPath,
    String? shortcutIconPath,
  }) {
    final copy = liveTurnFinishedCopy(
      t,
      who: who,
      chatTitle: chatTitle,
      hideSensitive: hideSensitive,
    );
    final named = hideSensitive ? '' : plainNotificationText(chatTitle, max: 80);
    final reply = hideSensitive ? '' : line.trim();
    final args = conversation(
      tag: tag ?? '',
      conversationId: conversationId,
      conversationTitle: named.isEmpty ? copy.who : named,
      // One to one: Android titles the card with the sender, «xPeta ·
      // terminó», and shows [body] below it.
      isGroup: false,
      messages: [
        RichMessage(
          senderKey: 'hermes:$ownerKey',
          senderName: copy.title,
          text: reply.isEmpty ? copy.body : reply,
          iconPath: iconPath,
          timeMs: nowMs,
        ),
      ],
      open: open,
      action: action,
      extraActions: [RichAction('read', t.actMarkRead)],
      accent: RichAccent.done,
      // The reply takes the body: the chat it belongs to stays named.
      subText: reply.isEmpty || named.isEmpty ? null : named,
      publicTitle: copy.who,
      shortcutIconPath: shortcutIconPath,
    );
    final out = Map<String, Object?>.of(args)..['id'] = id;
    if (tag == null) out.remove('tag');
    return out;
  }

  /// Every non-Bot Hermes event (Cron, Kanban, runs, normal chats, goals)
  /// in the same conversation-card style as Bot events: a "Hermes" (or
  /// owner) sender with the resolved face, one plain line, the state accent
  /// and verbs. [identityKey] is the per-source conversation (one shortcut
  /// per job/task/chat); the lock-screen version keeps only the state.
  Map<String, Object?> hermesCard({
    required String? tag,
    required int id,
    required String identityKey,
    required String senderName,
    required String line,
    required NotificationOpen open,
    required int accent,
    String? iconPath,
    String? subText,
    List<RichAction> actions = const [],
    NotificationActionPayload? action,
    bool alert = false,
    bool hideSensitive = false,
    String channel = 'conversations',
    String? conversationTitle,
    required int nowMs,
  }) => {
    'id': id,
    'tag': ?tag,
    'channel': channel,
    // A task/job card is its own conversation titled by the task/job name;
    // the sender ("Tareas", a Bot) speaks inside it.
    'title': (hideSensitive ? null : conversationTitle) ?? senderName,
    'text': hideSensitive ? t.newActivity : line,
    'selfName': t.you,
    'isGroup': conversationTitle != null && !hideSensitive,
    'conversationId': identityKey,
    'conversationTitle':
        (hideSensitive ? null : conversationTitle) ?? senderName,
    'groupKey': identityKey,
    'alert': alert,
    'onlyAlertOnce': true,
    'messages': [
      RichMessage(
        senderKey: 'hermes:$identityKey',
        senderName: senderName,
        text: hideSensitive ? t.newActivity : line,
        iconPath: iconPath,
        timeMs: nowMs,
      ).toMap(),
    ],
    'actions': [
      for (final a in actions.take(3))
        if (!hideSensitive || a.id == 'open') a.toMap(),
    ],
    'subText': ?subText,
    // Lock screen: only who and the state, never the job's, goal's or
    // task's name (the conversation title of the private card).
    'publicTitle': senderName,
    'publicConversationTitle': senderName,
    'publicText': switch (accent) {
      RichAccent.done => t.publicDone,
      RichAccent.failed => t.publicFailed,
      RichAccent.needsYou => t.publicNeedsYou,
      _ => t.newActivity,
    },
    'openPayload': open.toPayload(),
    'actionPayload': ?action?.encode(),
    'shortcutIconPath': ?iconPath,
    'accent': accent,
    'summaryLabel': t.alertsLabel,
    'summaryLine': '$senderName · ${t.summaryState(accent)}',
  };

  /// An automation result (a scheduled job, a board task, a goal) as a
  /// plain row Android folds with its siblings: [title] is the item's own
  /// name, [line] the state and the first line of the result, [source] where
  /// it comes from. It is not a conversation and gets no shortcut. The lock
  /// screen shows only [source] and the state.
  Map<String, Object?> automationRow({
    required String? tag,
    required int id,
    required String title,
    required String line,
    required String source,
    required NotificationOpen open,
    required int accent,
    List<RichAction> actions = const [],
    NotificationActionPayload? action,
    bool alert = false,
    bool hideSensitive = false,
    String? largeIconPath,
  }) => {
    'style': 'row',
    'id': id,
    'tag': ?tag,
    'channel': 'conversations',
    'title': hideSensitive ? source : title,
    'text': hideSensitive ? t.newActivity : line,
    'subText': ?(hideSensitive || title == source ? null : source),
    'alert': alert,
    'actions': [
      for (final a in actions.take(3))
        if (a.id == 'open' || (!hideSensitive && action != null)) a.toMap(),
    ],
    'publicTitle': source,
    'publicText': switch (accent) {
      RichAccent.done => t.publicDone,
      RichAccent.failed => t.publicFailed,
      RichAccent.needsYou => t.publicNeedsYou,
      _ => t.newActivity,
    },
    'openPayload': open.toPayload(),
    'actionPayload': ?action?.encode(),
    'largeIconPath': ?largeIconPath,
    'accent': accent,
    'summaryLine': '$source · ${t.summaryState(accent)}',
  };

  /// Default Live Update lifetime: two 30 s working ticks plus margin. Every
  /// tick re-posts (and so renews) it; a listener that stops ticking lets it
  /// expire instead of claiming work without server evidence.
  static const Duration liveTimeout = Duration(seconds: 90);

  /// Live Update: one segment per round member; tracker = working Bot face.
  /// [stopAction] is null on read-only connections (no Stop button).
  Map<String, Object?> liveUpdate({
    required String tag,
    required String conversationId,
    required String title,
    required List<({String name, String state})> members,
    required NotificationOpen open,
    required NotificationActionPayload? stopAction,
    String? workingName,
    bool thinking = false,
    String? trackerIconPath,
    String? largeIconPath,
    int? startedAtMs,
    int? round,
    Duration timeout = liveTimeout,
    Map<String, int> repliedAfterMs = const {},
    int accent = RichAccent.working,
  }) {
    final working = members.where((m) => m.state == 'working').length;
    final done = members.where((m) => m.state == 'done').length;
    final named = workingName != null && workingName.isNotEmpty;
    final needing = members.where((m) => m.state == 'needs_you').toList();
    // One headline that says who does what: someone needing you wins, then
    // the working Bot by name, else the room. Never a bare "Thinking…".
    final head = needing.isNotEmpty
        ? t.needsYou(needing.first.name)
        : named
        ? (thinking ? t.isThinking(workingName) : t.isWorking(workingName))
        : t.roomWorking;
    final headName = needing.isNotEmpty
        ? needing.first.name
        : (named ? workingName : null);
    // Replied members first, then the working one.
    int rank(String s) => switch (s) {
      'done' => 0,
      'working' => 1,
      'needs_you' => 2,
      _ => 3,
    };
    final ordered = [...members]
      ..sort((a, b) => rank(a.state).compareTo(rank(b.state)));
    String? after(String name) {
      final ms = repliedAfterMs[name];
      return ms == null ? null : roundClock(ms);
    }

    // One row per member (face + name + state + time) for the expanded
    // card. Android 16's ProgressStyle cannot host rows, so the promoted
    // card carries them inline in its 2-line expanded text, the speaker
    // first; the non-promoted fallback shows them one per line.
    final rows = [
      for (final m in ordered.take(12))
        {
          'name': m.name,
          'state': m.state,
          'line': switch (m.state) {
            'done' => t.rowReplied(after(m.name)),
            'working' => t.rowTyping,
            'needs_you' => t.rowNeedsYou,
            'failed' => t.rowFailed,
            _ => t.rowWaiting,
          },
        },
    ];
    final others = [
      for (final m in ordered.take(12))
        if (m.name != headName)
          switch (m.state) {
            'done' => t.inlineReplied(m.name, after(m.name)),
            'working' => t.inlineTyping(m.name),
            'needs_you' => t.inlineNeedsYou(m.name),
            'failed' => t.inlineFailed(m.name),
            _ => t.inlineWaiting(m.name),
          },
    ];
    final text = [head, ...others].join(' · ');
    return {
      'id': RichNotificationIds.live,
      'tag': tag,
      'title': title,
      'text': text,
      'rows': rows,
      'bigText': rows.isEmpty
          ? head
          : [for (final r in rows) '${r['name']} · ${r['line']}'].join('\n'),
      'subText': members.isEmpty
          ? null
          : round != null
          ? t.roundWorking(round, working, members.length)
          : t.roundReplied(done, members.length),
      // No progress bar: "2 of 4 replied" is not a percentage, and a bar
      // that moves without measuring anything only confuses. State is text.
      'trackerIconPath': ?trackerIconPath,
      'largeIconPath': ?(largeIconPath ?? trackerIconPath),
      'startedAtMs': ?startedAtMs,
      // Status-bar chip: a name, never an ambiguous "x/y" count.
      'shortText': ?(headName == null
          ? null
          : (headName.length > 7 ? headName.substring(0, 7) : headName)),
      'stopLabel': ?(stopAction == null ? null : t.actStopRound),
      'openLabel': t.actOpenRoom,
      'conversationId': conversationId,
      'openPayload': open.toPayload(),
      'actionPayload': ?stopAction?.encode(),
      'timeoutMs': timeout.inMilliseconds,
      'accent': accent,
      // Lock screen: no room, Bot or command names; counts only.
      'publicTitle': t.liveWorkingPublic,
      'publicText': round != null && members.isNotEmpty
          ? t.roundWorking(round, working, members.length)
          : t.newActivity,
    };
  }

  /// Tag of the ongoing summary that stands in for rooms beyond the Live
  /// Update cap.
  static const liveSummaryTag = 'hermes.live.summary';

  /// Ongoing summary ("3 salas trabajando") listing the rooms that did not
  /// get their own Live Update. Not promoted and without Stop: each room's
  /// Stop lives only on its own card (or in the room).
  Map<String, Object?> liveSummary({
    required List<String> roomNames,
    required int total,
    NotificationOpen? open,
    Duration timeout = liveTimeout,
  }) => {
    'id': RichNotificationIds.live,
    'tag': liveSummaryTag,
    'title': t.roomsWorking(total),
    'text': roomNames.take(6).join(' · '),
    'promote': false,
    'openPayload': ?open?.toPayload(),
    'timeoutMs': timeout.inMilliseconds,
    'accent': RichAccent.working,
    'publicTitle': t.liveWorkingPublic,
    'publicText': t.newActivity,
  };
}

/// Narrow platform surface, faked in tests.
/// What Android does with this app in the background (M6).
@immutable
class BatteryOptimizationStatus {
  const BatteryOptimizationStatus({
    required this.ignoringOptimizations,
    required this.backgroundRestricted,
  });

  /// The app is on the «unrestricted» list (Doze does not batch it).
  final bool ignoringOptimizations;

  /// The person restricted it in the background (Samsung «sleeping apps»
  /// and the like end here): pushes may not arrive at all.
  final bool backgroundRestricted;
}

abstract interface class RichNotificationSink {
  /// True when the native renderer accepted the card.
  Future<bool> postConversation(Map<String, Object?> args);
  Future<void> postLiveUpdate(Map<String, Object?> args);
  Future<void> confirm({
    required int id,
    String? tag,
    String? title,
    required String text,
    int timeoutMs,
    bool onlyIfActive,
  });
  Future<void> cancel({required int id, String? tag});
}

/// `hermes/rich_notifications` wrapper. Every call is best effort: a missing
/// native side (tests, iOS, older builds) never breaks the caller.
class PlatformRichNotifications
    implements
        RichNotificationSink,
        NotificationActionInbox,
        ClaimedNotificationActionInbox {
  PlatformRichNotifications({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(channelName);

  static const channelName = 'hermes/rich_notifications';
  final MethodChannel _channel;

  Future<T?> _call<T>(String method, [Object? args]) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      if (kDebugMode) debugPrint('[hermes-rich] $method failed: ${error.code}');
      return null;
    }
  }

  Future<Map<String, Object?>> capabilities() async {
    final raw = await _call<Map<Object?, Object?>>('capabilities');
    return {for (final e in (raw ?? const {}).entries) '${e.key}': e.value};
  }

  /// Re-posts the foreground-service card with the neutral ">_" glyph as its
  /// large icon (the plugin otherwise shows the launcher portrait).
  Future<bool> decorateServiceNotification() async =>
      await _call<bool>('decorateServiceNotification') ?? false;

  Future<bool> openPromotionSettings() async =>
      await _call<bool>('openPromotionSettings') ?? false;

  /// M6: whether Android may hold the app back in the background; `null`
  /// when the native side does not say (older build, odd reply).
  Future<BatteryOptimizationStatus?> batteryStatus() async {
    final raw = await _call<Map<Object?, Object?>>('batteryStatus');
    final ignoring = raw?['ignoringOptimizations'];
    final restricted = raw?['backgroundRestricted'];
    if (ignoring is! bool || restricted is! bool) return null;
    return BatteryOptimizationStatus(
      ignoringOptimizations: ignoring,
      backgroundRestricted: restricted,
    );
  }

  /// Opens the system page where battery use of this app is changed.
  Future<bool> openBatterySettings() async =>
      await _call<bool>('openBatterySettings') ?? false;

  /// Issue #217: whether Console is the chosen digital assistant; `null`
  /// when the native side does not say.
  Future<bool?> assistantIsDefault() async {
    final raw = await _call<Map<Object?, Object?>>('assistantStatus');
    final value = raw?['isDefault'];
    return value is bool ? value : null;
  }

  /// Opens the system page where the digital assistant app is chosen.
  Future<bool> openAssistantSettings() async =>
      await _call<bool>('openAssistantSettings') ?? false;

  /// Opens Android's screen of the notification category [channelId] of this
  /// app (the app's notification settings when the system has no such
  /// screen).
  Future<bool> openChannelSettings(String channelId) async =>
      await _call<bool>('openChannelSettings', {'channel': channelId}) ?? false;

  @override
  Future<bool> postConversation(Map<String, Object?> args) async =>
      await _call<bool>('postConversation', args) ?? false;

  @override
  Future<void> postLiveUpdate(Map<String, Object?> args) =>
      _call<Object?>('postLiveUpdate', args);

  @override
  Future<void> confirm({
    required int id,
    String? tag,
    String? title,
    required String text,
    int timeoutMs = 4000,
    bool onlyIfActive = false,
  }) => _call<bool>('confirm', {
    'id': id,
    'tag': ?tag,
    'title': ?title,
    'text': text,
    'timeoutMs': timeoutMs,
    if (onlyIfActive) 'onlyIfActive': true,
  });

  @override
  Future<void> cancel({required int id, String? tag}) =>
      _call<bool>('cancel', {'id': id, 'tag': ?tag});

  @override
  Future<List<PendingNotificationAction>> takePendingActions(
    Set<NotificationActionRoute> routes,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final ticket = AppLockSensitiveReadFence.capture(prefs);
    await prefs.reload();
    ticket.ensureCurrent();
    final raw = await _call<List<Object?>>('takePendingActions', {
      'routes': [for (final r in routes) r.name],
    });
    ticket.ensureCurrent();
    return [
      for (final entry in raw ?? const <Object?>[])
        ?PendingNotificationAction.tryParse(entry),
    ];
  }

  /// Removes executed taps from the native inbox (at-least-once delivery:
  /// a tap claimed by an isolate that dies is handed out again).
  @override
  Future<void> ackActions(Iterable<String> uids) async {
    final list = uids.toList();
    if (list.isEmpty) return;
    final confirmed = await _call<bool>('ackPendingActions', {'uids': list});
    if (confirmed != true) {
      throw StateError('native ACK unconfirmed; custody retained');
    }
  }

  @override
  Future<bool> checkpoint(
    PendingNotificationAction action,
    String expected,
    String phase,
  ) async =>
      await _call<bool>('checkpointPendingAction', {
        'uid': action.uid,
        'claimToken': action.claimToken,
        'expected': expected,
        'phase': phase,
      }) ==
      true;

  @override
  Future<bool> ackClaim(PendingNotificationAction action) async =>
      await _call<bool>('ackClaimedAction', {
        'uid': action.uid,
        'claimToken': action.claimToken,
      }) ==
      true;

  @override
  Future<bool> deferClaim(PendingNotificationAction action) async =>
      await _call<bool>('deferClaimedAction', {
        'uid': action.uid,
        'claimToken': action.claimToken,
      }) ==
      true;

  /// Tells a headless drain worker this engine is done.
  Future<void> drainFinished() => _call<bool>('drainFinished');

  /// Answers `checkLiveTurns` from `HermesLiveTurnCheckWorker`: one run of
  /// the background check of this engine's live rows. Set by the UI engine
  /// (the only one that owns chat rows); unset, the worker ends its chain.
  /// The third argument lists the sessions whose row the tray still shows
  /// (null: an older native side that does not say).
  static Future<Map<String, Object?>> Function(
    int attempt,
    Duration elapsed,
    Set<String>? inTray,
  )?
  liveTurnCheck;

  /// Wakes [onActions] whenever the native inbox receives a tap.
  @override
  void listen(void Function() onActions) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'actionsAvailable') onActions();
      if (call.method == 'checkLiveTurns') {
        final check = liveTurnCheck;
        if (check == null) return const {'pending': 0};
        final args = call.arguments;
        final attempt = args is Map ? args['attempt'] : null;
        final elapsed = args is Map ? args['elapsedMs'] : null;
        final sessions = args is Map ? args['sessions'] : null;
        return check(
          attempt is int ? attempt : 0,
          Duration(milliseconds: elapsed is int ? elapsed : 0),
          sessions is List ? sessions.whereType<String>().toSet() : null,
        );
      }
      return null;
    });
  }
}

/// Native action inbox (faked in tests).
abstract interface class NotificationActionInbox {
  Future<List<PendingNotificationAction>> takePendingActions(
    Set<NotificationActionRoute> routes,
  );
  Future<void> ackActions(Iterable<String> uids);
  void listen(void Function() onActions);
}

/// Production custody must prove exact lease ownership, not a uid-only ACK.
abstract interface class ClaimedNotificationActionInbox {
  Future<bool> checkpoint(
    PendingNotificationAction action,
    String expected,
    String phase,
  );
  Future<bool> ackClaim(PendingNotificationAction action);
  Future<bool> deferClaim(PendingNotificationAction action);
}

/// Server operations an action may need. Implementations perform exactly
/// the call the in-app control makes.
abstract interface class NotificationActionOps {
  Future<void> roomApprove(NotificationActionPayload p, String choice);
  Future<void> roomStop(NotificationActionPayload p);
  Future<void> roomSend(
    NotificationActionPayload p,
    String text,
    String clientEventId,
  );
  Future<void> chatApprove(NotificationActionPayload p, String choice);
  Future<void> botChatReply(
    NotificationActionPayload p,
    String text,
    String clientTurnId,
  );

  /// Runs the scheduled job [NotificationActionPayload.taskId] now.
  Future<void> cronTrigger(NotificationActionPayload p);
}

/// Actions on a chat session ([NotificationActionRoute.session]). Kept apart
/// from [NotificationActionOps] so an executor without them answers "could
/// not send" instead of failing to build.
abstract interface class ChatSessionActionOps {
  /// Stops the turn running in the session. Throws a "not running" error
  /// when there is none.
  Future<void> sessionStop(NotificationActionPayload p);

  /// Answers the question [NotificationActionPayload.requestId] the agent
  /// asked in the session. Throws a "no longer pending" error when it was
  /// answered or withdrawn meanwhile.
  Future<void> sessionAnswer(NotificationActionPayload p, String answer);

  /// Sends [text] as the next message of the session (the composer's send):
  /// resume by stored id + submit.
  Future<void> sessionReply(
    NotificationActionPayload p,
    String text,
    String clientTurnId,
  );

  /// Clears the session's unread mark on the server (Desktop's row toggle).
  Future<void> sessionMarkRead(NotificationActionPayload p);
}

/// "Silenciar" on an automation row: the per-item switch of the job
/// ([NotificationActionRoute.cron]) or task ([NotificationActionRoute.kanban])
/// in `NotificationMuteStore`, the same one their screens show.
abstract interface class AutomationMuteOps {
  Future<void> muteAutomation(NotificationActionPayload p);
}

/// A request that the server no longer holds (answered from Desktop, the app
/// or a second tap) is the outcome the user wanted, not a failure.
bool isAlreadyAnsweredError(Object error) {
  final text = error.toString().toLowerCase();
  const markers = [
    'already',
    'not pending',
    'no longer pending',
    'no pending',
    'unknown request',
    'request not found',
    'approval not found',
    'stale',
    'superseded',
    'http 404',
    'http 409',
    'not_found',
    'conflict',
  ];
  return markers.any(text.contains);
}

/// The request left the device but no acknowledgement came back (timeout,
/// dropped socket, or an ack shape this client cannot verify). The server may
/// have accepted it: never report a retryable failure, never resend.
class AmbiguousDeliveryError implements Exception {
  const AmbiguousDeliveryError(this.cause);
  final Object cause;
  @override
  String toString() => 'AmbiguousDeliveryError(${cause.runtimeType})';
}

enum ActionOutcome { done, alreadyAnswered, maybeDone, failed, ignored }

/// Durable semantic dedupe shared by every drain of one install (UI isolate,
/// listener isolate and headless worker read the same store).
abstract interface class ActionDedupeStore {
  /// `inflight` / `done` / null, pruned by [window].
  Future<String?> stateOf(String key, DateTime now, Duration window);
  Future<void> mark(String key, String state, DateTime now);
  Future<void> forget(String key);
}

class MemoryActionDedupeStore implements ActionDedupeStore {
  final Map<String, ({String state, DateTime at})> _entries = {};

  @override
  Future<String?> stateOf(String key, DateTime now, Duration window) async {
    _entries.removeWhere((_, e) => now.difference(e.at) > window);
    return _entries[key]?.state;
  }

  @override
  Future<void> mark(String key, String state, DateTime now) async =>
      _entries[key] = (state: state, at: now);

  @override
  Future<void> forget(String key) async => _entries.remove(key);
}

/// Executes tapped actions once and updates the card in place.
///
/// Keep ONE router per isolate; its dedupe store is persistent so two taps in
/// different drains (or engines) still count once.
class NotificationActionRouter {
  NotificationActionRouter({
    required this.ops,
    required this.sink,
    required this.t,
    DateTime Function()? now,
    this.dedupeWindow = const Duration(minutes: 2),
    ActionDedupeStore? dedupe,
  }) : _now = now ?? DateTime.now,
       _dedupe = dedupe ?? MemoryActionDedupeStore();

  final NotificationActionOps ops;
  final RichNotificationSink sink;
  NotifL10n t;
  final Duration dedupeWindow;
  final DateTime Function() _now;
  final ActionDedupeStore _dedupe;

  static String semanticKey(PendingNotificationAction a) {
    final p = a.payload;
    final object =
        p.requestId ?? p.runId ?? p.roomId ?? p.taskId ?? p.sessionId ?? '';
    // Replies are never deduplicated by meaning: each uid is a new message.
    final discriminator = a.action == 'reply' ? a.uid : a.action;
    return '${p.route.name}/${p.connId}/$object/$discriminator';
  }

  static String? choiceFor(String action, NotificationActionPayload p) {
    final offered = p.choices.isEmpty ? const ['once', 'deny'] : p.choices;
    final choice = switch (action) {
      'approve' => 'once',
      'deny' => 'deny',
      'always' => 'always',
      'session' => 'session',
      _ => null,
    };
    if (choice == null || !offered.contains(choice)) return null;
    // Hosted rooms only accept once|deny (`approve_room_task`).
    if (p.route == NotificationActionRoute.room &&
        choice != 'once' &&
        choice != 'deny') {
      return null;
    }
    return choice;
  }

  /// A retried tap is safe only where the server dedupes it: room approvals
  /// (`request_id`), room replies (`event_id`), runs (`request_id`), chat
  /// approvals (`request_id`). A Bot Chat or chat reply without a verified
  /// turn id could start a second turn.
  static bool _safeToReplay(PendingNotificationAction a) =>
      !(a.action == 'reply' &&
          (a.payload.route == NotificationActionRoute.botChat ||
              a.payload.route == NotificationActionRoute.session));

  Future<ActionOutcome> handle(
    PendingNotificationAction a, {
    Future<void> Function(String phase)? checkpoint,
    SensitiveReadTicket? disclosure,
  }) async {
    disclosure?.ensureCurrent();
    final now = _now();
    final key = semanticKey(a);
    final state = await _dedupe.stateOf(key, now, dedupeWindow);
    disclosure?.ensureCurrent();
    if (state == 'rescue_pending') return ActionOutcome.failed;
    if (state == 'done') return ActionOutcome.ignored;
    if (state == 'inflight' && !a.reclaimed) return ActionOutcome.ignored;
    if (a.reclaimed && !_safeToReplay(a)) {
      // The previous executor may have delivered it before dying.
      await _dedupe.mark(key, 'done', now);
      await _confirm(a, t.confirmMaybeSent);
      return ActionOutcome.maybeDone;
    }
    await _dedupe.mark(key, 'inflight', now);
    disclosure?.ensureCurrent();
    final p = a.payload;
    String confirmation;
    try {
      switch (a.action) {
        case 'approve' || 'deny' || 'always' || 'session':
          final choice = choiceFor(a.action, p);
          if (choice == null) return await _fail(a, key, checkpoint);
          switch (p.route) {
            case NotificationActionRoute.room:
              if (!p.isRoomApproval) return await _fail(a, key, checkpoint);
              await ops.roomApprove(p, choice);
            case NotificationActionRoute.chat:
              await ops.chatApprove(p, choice);
            case NotificationActionRoute.run ||
                NotificationActionRoute.botChat ||
                NotificationActionRoute.cron ||
                NotificationActionRoute.session ||
                NotificationActionRoute.kanban:
              return await _fail(a, key, checkpoint);
          }
          confirmation = choice == 'deny' ? t.confirmDenied : t.confirmApproved;
        case 'retry':
          if (p.route != NotificationActionRoute.cron) {
            return await _fail(a, key, checkpoint);
          }
          await ops.cronTrigger(p);
          confirmation = t.confirmRetrying;
        case 'mute':
          final Object muteOps = ops;
          if (muteOps is! AutomationMuteOps ||
              p.taskId == null ||
              (p.route != NotificationActionRoute.cron &&
                  p.route != NotificationActionRoute.kanban)) {
            return await _fail(a, key, checkpoint);
          }
          await muteOps.muteAutomation(p);
          confirmation = t.confirmMuted;
        case 'stop':
          final Object sessionOps = ops;
          if (p.route == NotificationActionRoute.room) {
            await ops.roomStop(p);
          } else if (p.route == NotificationActionRoute.session &&
              sessionOps is ChatSessionActionOps) {
            await sessionOps.sessionStop(p);
          } else {
            return await _fail(a, key, checkpoint);
          }
          confirmation = t.confirmStopping;
        case 'answer':
          // The answer to a question the agent asked. Unlike a reply it is
          // not a new message: the server settles it once by request id, and
          // a failed one needs no rescue (the question is still in the chat).
          final answer = a.text?.trim() ?? '';
          if (answer.isEmpty) {
            await _dedupe.forget(key);
            return ActionOutcome.ignored;
          }
          final Object answerOps = ops;
          if (p.route != NotificationActionRoute.session ||
              p.requestId == null ||
              answerOps is! ChatSessionActionOps) {
            return await _fail(a, key, checkpoint);
          }
          await answerOps.sessionAnswer(p, answer);
          confirmation = t.confirmSent;
        case 'reply':
          final text = a.text?.trim() ?? '';
          if (text.isEmpty) {
            await _dedupe.forget(key);
            return ActionOutcome.ignored;
          }
          switch (p.route) {
            case NotificationActionRoute.room:
              await ops.roomSend(p, text, 'notif-${a.uid}');
            case NotificationActionRoute.botChat:
              await ops.botChatReply(p, text, 'notif-${a.uid}');
            case NotificationActionRoute.session:
              final Object replyOps = ops;
              if (replyOps is! ChatSessionActionOps) {
                return await _fail(a, key, checkpoint);
              }
              await replyOps.sessionReply(p, text, 'notif-${a.uid}');
            default:
              return await _fail(a, key, checkpoint);
          }
          confirmation = t.confirmSent;
        case 'read':
          // The card already left the tray when it was tapped. Marking the
          // chat read on the server is best effort (opening the chat does it
          // too), so there is nothing to confirm and no failure to show on a
          // card that is gone.
          final Object readOps = ops;
          if (p.route == NotificationActionRoute.session &&
              readOps is ChatSessionActionOps) {
            try {
              await readOps.sessionMarkRead(p);
            } catch (_) {}
          }
          await checkpoint?.call('confirmed');
          // Not kept as done: the next reply of the same chat can be marked
          // read again right away.
          await _dedupe.forget(key);
          return ActionOutcome.done;
        default:
          await _dedupe.forget(key);
          return ActionOutcome.ignored;
      }
    } on AmbiguousDeliveryError {
      await checkpoint?.call('uncertain');
      // Possibly accepted: keep the dedupe mark so nothing resends it.
      await _dedupe.mark(key, 'done', _now());
      await _confirm(a, t.confirmMaybeSent);
      return ActionOutcome.maybeDone;
    } catch (error) {
      if (a.action != 'reply' && isAlreadyAnsweredError(error)) {
        await _dedupe.mark(key, 'done', _now());
        await _confirm(
          a,
          a.action == 'stop'
              ? t.confirmAlreadyFinished
              : t.confirmAlreadyAnswered,
        );
        return ActionOutcome.alreadyAnswered;
      }
      // Nothing reached the server: allow a deliberate retry.
      return _fail(a, key, checkpoint);
    }
    await checkpoint?.call('confirmed');
    await _dedupe.mark(key, 'done', _now());
    await _confirm(a, confirmation);
    return ActionOutcome.done;
  }

  Future<ActionOutcome> _fail(
    PendingNotificationAction a,
    String key,
    Future<void> Function(String)? checkpoint,
  ) async {
    await checkpoint?.call(
      a.action == 'reply' ? 'rescue_pending' : 'confirmed',
    );
    if (a.action == 'reply') {
      await _dedupe.mark(key, 'rescue_pending', _now());
    } else {
      await _dedupe.forget(key);
    }
    await _confirm(
      a,
      a.action == 'reply' ? t.confirmReplyFailed : t.confirmFailed,
      timeoutMs: a.action == 'reply' ? 0 : 15000,
    );
    return ActionOutcome.failed;
  }

  Future<void> _confirm(
    PendingNotificationAction a,
    String text, {
    int timeoutMs = 4000,
  }) async {
    if (a.source != 'notification') return;
    try {
      await sink.confirm(
        id: a.notificationId,
        tag: a.tag,
        text: text,
        timeoutMs: timeoutMs,
      );
    } catch (_) {}
  }
}
