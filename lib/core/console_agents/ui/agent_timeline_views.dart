// How an agent's timeline items are drawn, shared by the agent's own thread
// and by a Hilo: the same answer bubble, user text and step row as the chat.
library;

import 'dart:io';

import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../design/ambient_backdrop.dart' show HermesGlassLook;
import '../../design/hicons.dart';
import '../../design/tokens.dart' show HermesRadius, HermesSpace, HermesType;
import '../../models/activity_snapshot.dart';
import '../../theme/app_theme.dart';
import '../../widgets/activity_sections.dart' show ActivityStepRow;
import '../../widgets/chat/chat_markdown_body.dart';
import '../../widgets/chat/reply_bubble.dart';
import '../../widgets/chat/user_message_text.dart';
import '../../widgets/hermes_ui.dart';
import '../agent_timeline.dart';
import '../console_agents_client.dart';
import '../console_agents_work_models.dart'
    show WorkMessageAttachment, WorkMessageFrom, WorkTestCount;
import 'agent_command_box.dart';
import 'agent_startup_banner.dart';
import 'agents_texts.dart';
import 'remote_access_setup_screen.dart';
import 'work/work_helpers_service.dart';
import 'work/work_sent_attachments.dart';
import 'work/work_test_tally.dart' show WorkTestTally;
import 'work/work_widgets.dart' show ServiceMark, workTestsText;

/// Asks the server for [agentId]'s state now and says it in words (the
/// «Check again» of a signed-out agent).
Future<String> agentSignInState(
  BuildContext context,
  ConsoleAgentsClient client,
  String agentId,
) async {
  final t = AgentsTexts.of(context);
  try {
    final agents = await client.listAgents(refresh: true);
    final agent = agents.where((a) => a.id == agentId).firstOrNull;
    if (agent == null) return t.s.agtUnavailable;
    if (agent.signedOut || agent.signedIn == false) {
      return t.s.agtStillSignedOut;
    }
    if (!agent.usable) return t.agentState(agent);
    return agent.signedIn == true
        ? t.s.agtSignedInAgain
        : t.s.agtSignInUnverified;
  } on Object catch (error) {
    return t.error(error);
  }
}

/// Who wrote a message (`user.message.from`, §10.15) in words: its label,
/// «El hilo» for the thread itself (never the wire word `work`).
String agentFromLabel(Strings s, WorkMessageFrom from) {
  final label = from.label?.trim() ?? '';
  if (label.isNotEmpty) return label;
  return from.kind == 'work' ? s.hilFromThread : '';
}

/// What a user message shows (PROTOCOL §10.24): with a `note`, never its
/// `text` (what the agent got, in English, fenced) but the note in the
/// app's words. [body] is the bubble (empty: none), [lines] small lines of
/// the thread under it, [caption] who it is from when the note says it.
/// [agent] names the session's agent.
({String body, List<String> lines, String? caption}) agentUserMessageView(
  Strings s,
  AgentUserItem item, {
  String agent = '',
}) {
  final note = item.note;
  if (note == null) return (body: item.text, lines: const [], caption: null);
  final from = item.from;
  final label = from == null ? '' : agentFromLabel(s, from);
  final task = note.task;
  final part = [if (task != null) s.hilNoteTask(task)];
  switch (note.kind) {
    case 'brief':
      return (
        body: note.text ?? '',
        lines: part,
        caption: from?.kind == 'bot' && label.isNotEmpty
            ? s.hilNoteBriefFrom(label)
            : s.hilNoteBrief,
      );
    case 'review_ask':
      return (
        body: '',
        lines: [s.hilNoteReviewAsk(agent), ...part],
        caption: null,
      );
    case 'review_changes':
      return (
        body: note.text ?? '',
        lines: const [],
        caption: label.isEmpty ? null : s.hilNoteReviewChanges(label),
      );
    case 'helper_results':
      return (
        body: '',
        lines: [
          from?.kind == 'agent' && label.isNotEmpty
              ? s.hilNoteHelperResult(label)
              : s.hilNoteHelperResults(note.count ?? 1),
        ],
        caption: null,
      );
    default:
      // `files` and any kind this app does not know: what the owner wrote.
      return (body: note.text ?? '', lines: const [], caption: null);
  }
}

/// How an agent's messages are drawn: [agent] is the agent's own thread
/// screen; [chat] is Hermes's chat (an agent's chat inside a Hilo, table B
/// of v30): its neutral owner bubble, its answer fill and its margins.
enum AgentBubbleStyle { agent, chat }

/// The measures of Hermes's chat rows ([AgentBubbleStyle.chat]) that have
/// no token: the literals of `chat_screen.dart`, named once here.
abstract final class AgentChatLook {
  /// The owner's bubble corner (`chat_screen.dart`, the user bubble).
  static const double userRadius = 20;

  /// The owner's bubble vertical padding (`chat_screen.dart`).
  static const double userPadV = 11;

  /// Room the owner's row leaves at its start (`chat_screen.dart`).
  static const double userStart = 56;

  /// The owner's row: from the start and from the end.
  static const EdgeInsets userInsets = EdgeInsets.only(
    left: userStart,
    right: HermesSpace.x3,
  );

  /// The agent's rows (answer, steps, notices): start and end.
  static const EdgeInsets replyInsets = EdgeInsets.only(
    left: HermesSpace.x3,
    right: HermesSpace.x4,
  );

  /// The owner's bubble: the chat's neutral, a step over its answers'.
  static Color userFill(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Color.alphaBlend(
      colors.textPrimary.withValues(alpha: 0.07),
      HermesGlassLook.bubbleFill(context, colors.surfaceVariant),
    );
  }

  /// The answer's bubble, as the chat fills it.
  static Color replyFill(BuildContext context) => HermesGlassLook.bubbleFill(
    context,
    Theme.of(context).hermes.surfaceVariant,
  ).withValues(alpha: 0.5);
}

class AgentItemView extends StatelessWidget {
  const AgentItemView({
    required this.item,
    this.style = AgentBubbleStyle.agent,
    this.agentLabel = '',
    this.sharedServer = false,
    this.onCheckSignIn,
    this.offersNewChat = false,
    this.onNewChat,
    this.onRetry,
    super.key,
  });
  final bool offersNewChat;
  final VoidCallback? onNewChat;
  final bool sharedServer;
  final VoidCallback? onCheckSignIn;
  final AgentTimelineItem item;
  final VoidCallback? onRetry;

  /// The agent's own look, or the chat's.
  final AgentBubbleStyle style;

  /// The session's agent, named in what the plugin says about it.
  final String agentLabel;

  @override
  Widget build(BuildContext context) {
    final t = AgentsTexts.of(context);
    final colors = Theme.of(context).hermes;
    return switch (item) {
      final AgentUserItem user => _user(context, t, colors, user),
      // Pi's start-up text is not its answer (L5): folded, with a title.
      AgentAssistantItem(:final text, :final partial) =>
        switch (partial ? null : parseAgentStartupBanner(text)) {
          final banner? => AgentStartupBannerView(banner: banner),
          null => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AgentAssistantBubble(text: text, live: false, style: style),
              if (partial) _caption(t.partialAnswer, colors.textSecondary),
            ],
          ),
        },
      AgentStepItem(:final step, :final tests) =>
        step.kind == ActivityStepKind.reasoning
            ? AgentReasoningView(step: step)
            : AgentToolStepRow(step: step, now: DateTime.now(), tests: tests),
      final AgentNoticeItem notice =>
        !sharedServer && notice.kind == AgentNoticeKind.signedOut
            ? AgentSignedOutCard(login: notice.login, onCheck: onCheckSignIn)
            : AgentNoticeView(
                notice: notice,
                agentLabel: agentLabel,
                sharedServer: sharedServer,
                offersNewChat: offersNewChat,
                onNewChat: onNewChat,
              ),
    };
  }

  Widget _user(
    BuildContext context,
    AgentsTexts t,
    HermesThemeColors colors,
    AgentUserItem item,
  ) {
    final AgentUserItem(:state, :clientId, :from, :attachments, :note) = item;
    final view = agentUserMessageView(t.s, item, agent: agentLabel);
    final text = view.body;
    final caption = view.caption;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: HermesSpace.x2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (text.trim().isNotEmpty)
            if (style == AgentBubbleStyle.chat)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: HermesSpace.x4,
                  vertical: AgentChatLook.userPadV,
                ),
                decoration: BoxDecoration(
                  color: AgentChatLook.userFill(context),
                  borderRadius: BorderRadius.circular(AgentChatLook.userRadius),
                ),
                child: UserMessageText(data: text),
              )
            else
              Container(
                constraints: const BoxConstraints(maxWidth: 520),
                padding: const EdgeInsets.symmetric(
                  horizontal: HermesSpace.rowH,
                  vertical: HermesSpace.x2,
                ),
                decoration: BoxDecoration(
                  color: colors.accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(HermesRadius.card),
                ),
                child: UserMessageText(data: text),
              ),
          for (final line in view.lines) _caption(line, colors.textSecondary),
          if (attachments.isNotEmpty)
            AgentAttachmentChips(attachments: attachments),
          // What the note says it is (the brief is the brief, never «from
          // another device»: it has no bubble id).
          if (caption != null)
            _caption(caption, colors.textSecondary)
          else if (note != null && note.kind != 'files')
            const SizedBox.shrink()
          // A bot or another agent wrote it: say who.
          else if (from != null && from.kind != 'owner')
            _caption(
              t.s.hilAskedBy(agentFromLabel(t.s, from)),
              colors.textSecondary,
            )
          else if (clientId == null)
            _caption(t.otherDevice, colors.textSecondary)
          else
            switch (state) {
              AgentSendState.sending => _caption(
                t.sending,
                colors.textSecondary,
              ),
              AgentSendState.uncertain => _caption(t.uncertain, colors.warning),
              AgentSendState.notSent => Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _caption(t.notSent, colors.error),
                  TextButton(
                    key: const ValueKey('agent-retry-send'),
                    onPressed: onRetry,
                    child: Text(t.retry),
                  ),
                ],
              ),
              AgentSendState.sent => const SizedBox.shrink(),
            },
        ],
      ),
    );
  }

  static Widget _caption(String text, Color color) => Padding(
    padding: const EdgeInsets.only(
      top: HermesSpace.x1,
      left: HermesSpace.x1,
      right: HermesSpace.x1,
    ),
    child: Text(text, style: TextStyle(fontSize: 11.5, color: color)),
  );
}

/// A tool step as the chat draws it; one that used a known service (its MCP
/// server or its CLI, [workStepService]) carries the service's mark and name,
/// as in mock f2. A test step the server counted (`tool.end.tests`, §10.21)
/// says «3 de 3 pruebas» under it.
class AgentToolStepRow extends StatelessWidget {
  const AgentToolStepRow({
    required this.step,
    required this.now,
    this.tests,
    super.key,
  });

  final ActivityStep step;
  final DateTime now;

  /// The server's count of this step, or null (never a guess).
  final WorkTestCount? tests;

  @override
  Widget build(BuildContext context) {
    final row = _row(context);
    final count = tests;
    if (count == null) return row;
    final colors = Theme.of(context).hermes;
    final tally = WorkTestTally.fromCount(count);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row,
        Padding(
          key: ValueKey('agent-step-tests-${step.id}'),
          padding: const EdgeInsets.only(
            left: HermesSpace.x6,
            bottom: HermesSpace.x1,
          ),
          child: Text(
            workTestsText(Strings.of(context), tally),
            style: HermesType.support.copyWith(
              // The failure colour only when something failed.
              color: count.failed > 0 ? colors.warning : colors.textSecondary,
            ),
          ),
        ),
      ],
    );
  }

  Widget _row(BuildContext context) {
    final row = ActivityStepRow(step: step, now: now);
    final service = workStepService(step);
    if (service == null) return row;
    final colors = Theme.of(context).hermes;
    return Row(
      key: ValueKey('agent-step-service-${service.slug}'),
      children: [
        ServiceMark(slug: service.slug, label: service.label, size: 26),
        const SizedBox(width: HermesSpace.x2),
        Expanded(child: row),
        const SizedBox(width: HermesSpace.x2),
        Text(
          service.label,
          style: HermesType.support.copyWith(color: colors.textSecondary),
        ),
      ],
    );
  }
}

/// «2,3 MB», «840 KB», «12 B»: a file's size in the units a person reads.
String agentByteSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
}

/// What went with a message (`user.message.attachments`, PROTOCOL §10.19):
/// name, size and kind; an image this app sent shows itself small, from the
/// copy the app kept ([WorkSentAttachments]). The bytes never come back.
class AgentAttachmentChips extends StatelessWidget {
  const AgentAttachmentChips({required this.attachments, super.key});

  final List<WorkMessageAttachment> attachments;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    return Padding(
      padding: const EdgeInsets.only(top: HermesSpace.x1),
      child: Wrap(
        alignment: WrapAlignment.end,
        spacing: HermesSpace.x2,
        runSpacing: HermesSpace.x1,
        children: [
          for (final file in attachments)
            Semantics(
              label: s.hilHAttachment(
                file.isImage ? s.hilHAttachmentImage : s.hilHAttachmentFile,
                file.name,
                agentByteSize(file.size),
              ),
              excludeSemantics: true,
              child: Container(
                key: ValueKey('agent-attachment-${file.id}'),
                constraints: const BoxConstraints(
                  maxWidth: 260,
                  minHeight: HermesSpace.tap,
                ),
                padding: const EdgeInsets.all(HermesSpace.x1),
                decoration: BoxDecoration(
                  color: colors.surfaceVariant,
                  borderRadius: BorderRadius.circular(HermesRadius.control),
                  border: Border.all(color: colors.divider),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _AttachmentThumb(file: file),
                    const SizedBox(width: HermesSpace.x2),
                    Flexible(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            file.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: HermesType.support.copyWith(
                              color: colors.textPrimary,
                            ),
                          ),
                          Text(
                            agentByteSize(file.size),
                            style: HermesType.support.copyWith(
                              color: colors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: HermesSpace.x1),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _AttachmentThumb extends StatelessWidget {
  const _AttachmentThumb({required this.file});

  final WorkMessageAttachment file;

  static const double size = 40;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final icon = Icon(
      file.isImage ? HIcons.image_outlined : HIcons.insert_drive_file_outlined,
      size: 20,
      color: colors.textSecondary,
    );
    final path = file.isImage
        ? WorkSentAttachments.instance.localPathOf(file.id)
        : null;
    return ClipRRect(
      borderRadius: BorderRadius.circular(HermesRadius.control),
      child: SizedBox.square(
        dimension: size,
        child: path == null
            ? Center(child: icon)
            : Image.file(
                File(path),
                key: ValueKey('agent-attachment-thumb-${file.id}'),
                fit: BoxFit.cover,
                cacheWidth: 120,
                errorBuilder: (_, _, _) => Center(child: icon),
              ),
      ),
    );
  }
}

class AgentAssistantBubble extends StatelessWidget {
  const AgentAssistantBubble({
    required this.text,
    required this.live,
    this.style = AgentBubbleStyle.agent,
    super.key,
  });
  final String text;
  final bool live;

  /// The agent's own look, or the chat's.
  final AgentBubbleStyle style;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: HermesSpace.x2),
      child: Align(
        alignment: Alignment.centerLeft,
        child: ReplyBubble(
          fill: style == AgentBubbleStyle.chat
              ? AgentChatLook.replyFill(context)
              : colors.surfaceVariant,
          live: live,
          children: [
            ChatMarkdownBody(data: text, isStreaming: live, selectable: !live),
          ],
        ),
      ),
    );
  }
}

class AgentReasoningView extends StatelessWidget {
  const AgentReasoningView({required this.step, super.key});
  final ActivityStep step;

  @override
  Widget build(BuildContext context) {
    final t = AgentsTexts.of(context);
    final colors = Theme.of(context).hermes;
    final text = step.text ?? '';
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        dense: true,
        tilePadding: EdgeInsets.zero,
        initiallyExpanded: false,
        title: Text(
          t.thinking,
          style: TextStyle(fontSize: 12.5, color: colors.textSecondary),
        ),
        children: [
          if (text.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                text,
                style: TextStyle(fontSize: 12.5, color: colors.textSecondary),
              ),
            ),
        ],
      ),
    );
  }
}

class AgentNoticeView extends StatelessWidget {
  const AgentNoticeView({
    required this.notice,
    this.agentLabel = '',
    this.sharedServer = false,
    this.offersNewChat = false,
    this.onNewChat,
    super.key,
  });
  final AgentNoticeItem notice;
  final bool sharedServer;
  final bool offersNewChat;

  /// The session's agent, named in the sentence of an error.
  final String agentLabel;

  /// Null while a new chat is being started.
  final VoidCallback? onNewChat;

  @override
  Widget build(BuildContext context) {
    final t = AgentsTexts.of(context);
    final colors = Theme.of(context).hermes;
    // A session that ended normally is a quiet note, not an error.
    final quiet = AgentsTexts.normalEnd(notice);
    final serious = switch (notice.kind) {
      AgentNoticeKind.signedOut ||
      AgentNoticeKind.noChatMode ||
      AgentNoticeKind.resumeFailed ||
      AgentNoticeKind.modeUnsupported ||
      AgentNoticeKind.startRefused ||
      AgentNoticeKind.sessionError ||
      AgentNoticeKind.turnError ||
      AgentNoticeKind.exit => true,
      _ => false,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: HermesSpace.x2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            quiet
                ? HIcons.info_outline_rounded
                : serious
                ? HIcons.error_outline_rounded
                : HIcons.warning_amber_rounded,
            size: 16,
            color: quiet
                ? colors.textSecondary
                : serious
                ? colors.error
                : colors.warning,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // A signed-out agent: the text names the sign-in step
                // (empty HOME, env -i from /) and quotes the agent's own
                // `login` inside it, never as a block to copy: run alone as
                // the service account it would break DESPLIEGUE.md
                // condition 7.
                Text(
                  t.notice(notice, agent: agentLabel),
                  key: notice.kind == AgentNoticeKind.signedOut
                      ? const ValueKey('agent-notice-signed-out')
                      : null,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: quiet ? colors.textSecondary : null,
                  ),
                ),
                if (offersNewChat)
                  TextButton(
                    key: const ValueKey('agent-notice-new-chat'),
                    style: TextButton.styleFrom(padding: EdgeInsets.zero),
                    onPressed: onNewChat,
                    child: Text(t.s.agtStartNewChat),
                  ),
                if (sharedServer && notice.kind == AgentNoticeKind.signedOut)
                  TextButton(
                    key: const ValueKey('agent-signed-out-setup'),
                    style: TextButton.styleFrom(padding: EdgeInsets.zero),
                    onPressed: () =>
                        openRemoteAccessSetup(context, signedOut: true),
                    child: Text(t.signedOutOpenSteps),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A signed-out agent on a server of one's own: what happened, the command
/// to run there, and «Check again». The conversation is kept.
class AgentSignedOutCard extends StatelessWidget {
  const AgentSignedOutCard({
    required this.login,
    required this.onCheck,
    super.key,
  });

  /// Empty when the server did not say it.
  final String login;
  final VoidCallback? onCheck;

  @override
  Widget build(BuildContext context) {
    final t = AgentsTexts.of(context);
    final colors = Theme.of(context).hermes;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: HermesSpace.x2),
      child: HermesPanel(
        key: const ValueKey('agent-signed-out-card'),
        child: Padding(
          padding: const EdgeInsets.all(HermesSpace.x4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    HIcons.error_outline_rounded,
                    size: 18,
                    color: colors.error,
                  ),
                  const SizedBox(width: HermesSpace.x2),
                  Expanded(
                    child: Text(
                      t.s.agtSignedOut,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: HermesSpace.x2),
              Text(
                t.s.agtSignedOutBody,
                key: const ValueKey('agent-notice-signed-out'),
                style: const TextStyle(fontSize: HermesType.supportSize),
              ),
              if (login.isNotEmpty)
                AgentCommandBox(
                  key: const ValueKey('agent-signed-out-login'),
                  command: login,
                  copyKey: const ValueKey('agent-signed-out-copy'),
                  padding: const EdgeInsets.only(top: HermesSpace.x2),
                ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: const ValueKey('agent-signed-out-check'),
                  onPressed: onCheck,
                  icon: const Icon(HIcons.refresh_rounded, size: 18),
                  label: Text(t.setupCheckAgain),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
