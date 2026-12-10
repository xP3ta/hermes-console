// What an agent thread shows, built from PROTOCOL §4 events. Tool, skill and
// reasoning steps reuse the chat's own model ([ActivityStep]) so the screen
// draws them with the chat's step row and titles (`toolStepTitle`: the ACP
// adapter emits Hermes tool names such as `terminal` or `read_file`).
//
// In memory only (plan D6).
library;

import '../models/activity_snapshot.dart';
import 'console_agents_work_models.dart'
    show WorkMessageAttachment, WorkMessageFrom, WorkMessageNote, WorkTestCount;

sealed class AgentTimelineItem {
  const AgentTimelineItem(this.key, {this.at = 0});

  /// Stable identity for the list (and for widget keys).
  final String key;

  /// When it happened, in epoch seconds; 0 when unknown. A Hilo uses it to
  /// put the turns of its agents in one order.
  final double at;
}

enum AgentSendState {
  /// `session.send` in flight.
  sending,

  /// The service answered `{}` or echoed it as `user.message`.
  sent,

  /// The socket dropped before the answer: it may have run. Resolved by the
  /// next `session.resume` (echo seen → [sent], else → [notSent]).
  uncertain,

  /// Not executed (refused, rate limited, or no echo after reconnecting).
  notSent,
}

final class AgentUserItem extends AgentTimelineItem {
  const AgentUserItem({
    required String key,
    required this.clientId,
    required this.text,
    required this.state,
    this.failure,
    this.from,
    this.attachments = const [],
    this.note,
    super.at,
  }) : super(key);

  /// The bubble id sent as `session.send.id`; null for a message another
  /// device sent (only seen through `user.message`).
  final String? clientId;
  final String text;
  final AgentSendState state;

  /// Why it was not sent: an exception from `console_agents_errors.dart`.
  final Object? failure;

  /// `user.message.from` (PROTOCOL §10.15): the bot, the thread or another
  /// agent that sent it; null for the owner's own.
  final WorkMessageFrom? from;

  /// `user.message.attachments` (PROTOCOL §10.19): what was attached, never
  /// the bytes. The text then carries the paths the agent received.
  final List<WorkMessageAttachment> attachments;

  /// `user.message.note` (§10.24): when set, [text] is what the agent got
  /// and is never shown; the note says what the owner reads.
  final WorkMessageNote? note;

  AgentUserItem withState(AgentSendState state, {Object? failure}) =>
      AgentUserItem(
        key: key,
        clientId: clientId,
        text: text,
        state: state,
        failure: failure,
        from: from,
        attachments: attachments,
        note: note,
        at: at,
      );
}

final class AgentAssistantItem extends AgentTimelineItem {
  const AgentAssistantItem({
    required String key,
    required this.text,
    this.partial = false,
    super.at,
  }) : super(key);

  final String text;

  /// The turn ended (stopped, error, lost) before the final `message`: this
  /// is what had streamed.
  final bool partial;
}

/// A tool call, skill load or reasoning block, as the chat models it.
final class AgentStepItem extends AgentTimelineItem {
  const AgentStepItem({
    required String key,
    required this.step,
    this.tests,
    super.at,
  }) : super(key);
  final ActivityStep step;

  /// `tool.end.tests` (PROTOCOL §10.21, word `test_tally`): what the server
  /// counted in a test command's final output; null when it was not one or
  /// printed no known summary.
  final WorkTestCount? tests;
}

enum AgentNoticeKind {
  /// `session.error kind:"signed_out"` or `turn.end signed_out`: [login] is
  /// the command to run on the server.
  signedOut,

  /// `session.error kind:"no_chat_mode"`.
  noChatMode,

  /// `session.error kind:"resume_failed"`: the earlier conversation could
  /// not be opened; the next message tries again.
  resumeFailed,

  /// `session.error kind:"mode_unsupported"`: the agent cannot keep the
  /// permission mode; nothing was sent to it.
  modeUnsupported,

  /// `session.error kind:"start_refused"`: the agent refused to start.
  startRefused,

  /// `session.error kind:"too_long"`: the rest of an answer is not shown.
  tooLong,

  /// Any other `session.error` ([code] when the agent gave a number).
  sessionError,

  /// `turn.end outcome:"error"`.
  turnError,

  /// `turn.end outcome:"interrupted"`.
  interrupted,

  /// `status`: a limit stopped the turn.
  status,

  /// `exit`: the agent process ended.
  exit,

  /// `prompt.expired`: an approval was cancelled.
  approvalExpired,
}

final class AgentNoticeItem extends AgentTimelineItem {
  const AgentNoticeItem({
    required String key,
    required this.kind,
    this.text = '',
    this.login = '',
    this.code,
    this.error = '',
    this.reason = '',
    this.account = '',
    super.at,
  }) : super(key);

  final AgentNoticeKind kind;

  /// `session.error.kind` as the wire says it (§4, §10.24), for
  /// [AgentNoticeKind.sessionError]: the app words the ones it knows.
  final String error;

  /// `session.error.reason` (`not_delivered`, §10.16; `start_failed`,
  /// 1.2.0-c40).
  final String reason;

  /// `session.error.account` of `start_failed` / `account_missing`: the
  /// Console Code account that is gone.
  final String account;

  /// The service's text (English, from the adapter) or the agent's useful
  /// stderr line for [AgentNoticeKind.exit]. Server paths outside the roots
  /// already come as `<path>` (PROTOCOL §8).
  final String text;
  final String login;
  final int? code;
}
