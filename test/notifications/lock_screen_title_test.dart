// The lock-screen (public) version of a notice never carries the title of
// the chat it is about. Review 4 M-3 did it for a chat's reply and «finished»
// cards; approvals and questions still let Android fall back to the private
// conversation title (HermesRichNotifications.kt public MessagingStyle) and
// pointed their public version at the chat's shortcut, whose label is the
// chat's title. Scheduled jobs, goals and tasks named their job/goal/task the
// same way. Each builder is called with a sentinel title and every value the
// public version is built from is checked.
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/notifications/notification_service.dart';
import 'package:hermes_android/core/services/notifications/notification_strings.dart';
import 'package:hermes_android/core/services/notifications/rich_notifications.dart';

const es = NotifL10n(true);
const _title = 'SENTINEL-chat-title';
const _open = NotificationOpen(connId: 'c1', sessionId: 's1', title: _title);
const _chatAction = NotificationActionPayload(
  route: NotificationActionRoute.chat,
  connId: 'c1',
  sessionId: 's1',
  requestId: 'r1',
  choices: ['once', 'deny'],
);
const _roomAction = NotificationActionPayload(
  route: NotificationActionRoute.room,
  connId: 'c1',
  roomId: 'room-1',
  requestId: 'apr-1',
  memberId: 'm-atlas',
  executionGeneration: 1,
);

/// What the public version is built from (Kotlin `post…`: `publicTitle`,
/// `publicText`, the public conversation title, which falls back to
/// `publicTitle`, and the lock-safe summary line).
Map<String, Object?> _public(Map<String, Object?> card) => {
  for (final key in const [
    'publicTitle',
    'publicText',
    'publicConversationTitle',
    'summaryLine',
  ])
    if (card[key] != null) key: card[key],
};

/// The name Android shows as the lock-screen conversation, mirroring the
/// Kotlin public MessagingStyle: null when the public card is not a group.
String? _lockConversationName(Map<String, Object?> card) {
  final group = (card['publicIsGroup'] as bool?) ?? (card['isGroup'] == true);
  if (!group) return null;
  return (card['publicConversationTitle'] as String?) ??
      (card['publicTitle'] as String?);
}

void _expectNoTitle(Map<String, Object?> card, String what) {
  expect(card['publicTitle'], isNotNull, reason: '$what has a public version');
  for (final entry in _public(card).entries) {
    expect(
      '${entry.value}',
      isNot(contains(_title)),
      reason: '$what ${entry.key}',
    );
  }
  expect(
    _lockConversationName(card) ?? '',
    isNot(contains(_title)),
    reason: '$what lock-screen conversation name',
  );
}

void main() {
  const b = RichNotificationBuilder(es);

  test('approval of a normal chat: who, never the chat', () {
    final card = b.approval(
      tag: 't',
      conversationId: 'chat-1',
      conversationTitle: _title,
      isGroup: true,
      botKey: 'hermes:default',
      botName: 'xPeta',
      command: 'rm -rf build',
      action: _chatAction,
      open: _open,
      offered: const ['once', 'deny'],
      nowMs: 1,
    );
    _expectNoTitle(card, 'approval');
    expect(card['publicTitle'], 'xPeta');
    expect(card['publicConversationTitle'], 'xPeta');
    expect(card['publicIsGroup'], isFalse);
    // Not pointed at the chat's shortcut (its label is the chat's title).
    expect(card['publicShortcut'], isFalse);
    // The private card is unchanged: it still names the chat.
    expect(card['conversationTitle'], _title);
    expect(card['title'], _title);
  });

  test('approval in a room: the member, never the room', () {
    final card = b.approval(
      tag: 't',
      conversationId: 'room-1',
      conversationTitle: _title,
      isGroup: true,
      botKey: 'm-atlas',
      botName: 'Atlas',
      command: 'deploy',
      action: _roomAction,
      open: _open,
      offered: const ['once', 'deny'],
      nowMs: 1,
    );
    _expectNoTitle(card, 'room approval');
    expect(card['publicTitle'], 'Atlas');
  });

  test('approval with content hidden: still no title in public', () {
    final card = b.approval(
      tag: 't',
      conversationId: 'chat-1',
      conversationTitle: _title,
      isGroup: true,
      botKey: 'hermes:default',
      botName: 'xPeta',
      command: 'rm -rf build',
      action: _chatAction,
      open: _open,
      offered: const ['once', 'deny'],
      nowMs: 1,
      hideSensitive: true,
    );
    _expectNoTitle(card, 'hidden approval');
  });

  test('question of a chat: who, never the chat nor the question', () {
    final card = b.question(
      tag: 't',
      conversationId: 'chat-1',
      conversationTitle: _title,
      isGroup: true,
      botKey: 'hermes:default',
      botName: 'xPeta',
      requestId: 'q1',
      question: 'Which branch of $_title?',
      choices: const ['main', 'dev'],
      answerAction: _chatAction,
      open: _open,
      nowMs: 1,
    );
    _expectNoTitle(card, 'question');
    expect(card['publicIsGroup'], isFalse);
    expect(card['publicShortcut'], isFalse);
    expect('${card['publicText']}', isNot(contains('branch')));
  });

  test('a chat reply card with its public name keeps the chat off', () {
    final card = b.conversation(
      tag: 't',
      conversationId: 'chat-1',
      conversationTitle: _title,
      isGroup: true,
      messages: const [
        RichMessage(
          senderKey: 'hermes:default',
          senderName: 'xPeta',
          text: 'done',
          timeMs: 1,
        ),
      ],
      open: _open,
      publicTitle: 'xPeta',
    );
    _expectNoTitle(card, 'chat reply');
  });

  test('a room card keeps its room name on purpose (review 4 M-3)', () {
    final card = b.conversation(
      tag: 't',
      conversationId: 'room-1',
      conversationTitle: 'Release room',
      isGroup: true,
      messages: const [
        RichMessage(
          senderKey: 'm-atlas',
          senderName: 'Atlas',
          text: 'hi',
          timeMs: 1,
        ),
      ],
      open: _open,
    );
    expect(card['publicConversationTitle'], 'Release room');
  });

  test('the «finished» card names who', () {
    final card = b.turnFinished(
      tag: 't',
      id: 7,
      conversationId: 'chat-1',
      ownerKey: 'default',
      who: 'xPeta',
      chatTitle: _title,
      hideSensitive: false,
      open: _open,
      nowMs: 1,
      line: 'All good.',
    );
    _expectNoTitle(card, 'finished');
  });

  test('job, goal and task cards: only who and the state', () {
    for (final accent in const [
      RichAccent.done,
      RichAccent.failed,
      RichAccent.needsYou,
      RichAccent.brand,
    ]) {
      final card = b.hermesCard(
        tag: 't',
        id: 3,
        identityKey: 'hermes-job-1',
        senderName: 'Scheduled tasks',
        line: 'ran',
        open: _open,
        accent: accent,
        conversationTitle: _title,
        nowMs: 1,
      );
      _expectNoTitle(card, 'hermesCard $accent');
      expect(card['publicConversationTitle'], 'Scheduled tasks');
    }
  });

  test('automation rows and the live update name no chat', () {
    final row = b.automationRow(
      tag: 't',
      id: 4,
      title: _title,
      line: 'ran',
      source: 'Scheduled tasks',
      open: _open,
      accent: RichAccent.done,
    );
    _expectNoTitle(row, 'automation row');
    final live = b.liveUpdate(
      tag: 't',
      conversationId: 'room-1',
      title: _title,
      members: const [(name: 'Atlas', state: 'working')],
      open: _open,
      stopAction: null,
    );
    _expectNoTitle(live, 'live update');
  });
}
