// One turn of a Hilo (mock f14, f17): who asked what («Atlas → Claude
// Code»), then the agent's answer. A finished turn folds its steps under
// «Trabajó · …»; the one in progress shows its last steps live, with the
// command's output when the agent publishes it.
library;

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/tokens.dart' show HermesRadius, HermesSpace, HermesType;
import '../../../models/activity_snapshot.dart';
import '../../../models/tool_label.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/chat/chat_message_frame.dart' show ChatMessageHeader;
import '../../../widgets/chat/tool_output_cards.dart' show TerminalOutputCard;
import '../../../widgets/chat_turn_activity.dart' show turnToolIcon;
import '../../agent_timeline.dart';
import '../../console_agents_work_models.dart';
import '../agent_startup_banner.dart';
import '../agent_timeline_views.dart';
import '../agents_texts.dart';
import 'work_clock.dart';
import 'work_live_line.dart';
import 'work_texts.dart';
import 'work_widgets.dart';
import 'work_turns.dart';

/// Steps a live turn shows in full; the earlier ones fold.
const int workLiveSteps = 3;

class WorkTurnView extends StatelessWidget {
  const WorkTurnView({
    required this.turn,
    required this.agent,
    required this.agentLabel,
    required this.connectionId,
    required this.now,
    required this.expanded,
    required this.onExpand,
    this.waiting = false,
    this.outputOf,
    this.onStop,
    this.onOpenAgent,
    this.onRetry,
    this.onCheckSignIn,
    this.alone = false,
    this.helperCount = 0,
    this.liveHelpers = 0,
    this.onStopAll,
    this.helpers,
    this.edge = EdgeInsets.zero,
    super.key,
  });

  final WorkTurn turn;

  /// The agent whose turn it is; null for a session the thread no longer
  /// lists.
  final WorkAgent? agent;
  final String agentLabel;
  final String connectionId;
  final DateTime now;
  final bool expanded;
  final VoidCallback onExpand;

  /// The agent waits for an answer.
  final bool waiting;
  final String? Function(String stepKey)? outputOf;

  /// Null hides «Parar».
  final VoidCallback? onStop;

  /// Tapping the agent's name opens its own conversation.
  final VoidCallback? onOpenAgent;
  final ValueChanged<AgentUserItem>? onRetry;
  final VoidCallback? onCheckSignIn;

  /// In the agent's own conversation: «Atlas le pidió».
  final bool alone;

  /// Helpers of this agent (all, and those still at work), said on the
  /// header («· 3 ayudantes», mock f20).
  final int helperCount;
  final int liveHelpers;

  /// «Parar todos»: the agent and its helpers; shown instead of «Parar»
  /// while helpers work. Null hides it.
  final VoidCallback? onStopAll;

  /// The helper tree under this block (the agent's last turn only).
  final Widget? helpers;

  /// The room already around the turn at its sides (the list's padding):
  /// the chat's row margins ([AgentChatLook]) count it as theirs.
  final EdgeInsets edge;

  /// [insets] less what [edge] already leaves at each side.
  EdgeInsets _beyondEdge(EdgeInsets insets) => EdgeInsets.only(
    left: (insets.left - edge.left).clamp(0.0, insets.left),
    right: (insets.right - edge.right).clamp(0.0, insets.right),
  );

  @override
  Widget build(BuildContext context) {
    final steps = turn.steps;
    // The thread says how it ended itself: a normal end of a session would
    // only repeat it.
    final items = [
      for (final item in turn.items)
        if (!AgentsTexts.normalEnd(item)) item,
    ];
    // v61: the text and the last reasoning always show; the tools fold.
    final thought = _lastReasoning(steps);
    // L5: Pi's start-up text is not work of the turn: it goes right under
    // the owner's message, before «Trabajó».
    final startup = [
      for (final item in items)
        if (item is AgentAssistantItem &&
            !item.partial &&
            parseAgentStartupBanner(item.text) != null)
          item,
    ];
    final said = [
      for (final item in items)
        if ((item is! AgentStepItem ||
                (item == thought &&
                    item.step.status != ActivityStepStatus.running)) &&
            !startup.contains(item))
          item,
    ];
    final tools = [
      for (final step in steps)
        if (step.step.kind != ActivityStepKind.reasoning) step,
    ];
    // L5: the reasonings before the last one, a block of their own once
    // unfolded (they were in no place at all).
    final earlier = [
      for (final step in steps)
        if (step.step.kind == ActivityStepKind.reasoning &&
            step != thought &&
            (step.step.text?.trim().isNotEmpty ?? false))
          step,
    ];
    final unfoldable = tools.isNotEmpty || earlier.isNotEmpty;
    // v61 («1 · En vivo»): live, the blocks by kind show without a tap (the
    // live line hides them); finished, they fold under «Trabajó».
    final blocks = turn.live ? !expanded : expanded;
    final answered = items.isNotEmpty || turn.live;
    final recent = turn.live && steps.isNotEmpty
        ? steps.sublist(steps.length - 1)
        : const <AgentStepItem>[];
    final last = recent.isEmpty ? null : recent.last;
    // The step in hand as a command («Ejecutando flutter test»), else the
    // live line says what the agent is at (v61: never empty).
    final command =
        last != null &&
            last.step.status == ActivityStepStatus.running &&
            last.step.kind == ActivityStepKind.tool &&
            toolRunCategory(withoutRunPrefix(last.step.label)) ==
                ToolRunCategory.run
        ? last.step.commandLine ?? last.step.detail
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (turn.asked case final asked?)
          Padding(
            padding: _beyondEdge(
              _Asked.owners(asked)
                  ? AgentChatLook.userInsets
                  : AgentChatLook.replyInsets,
            ),
            child: _Asked(
              asked: asked,
              to: agentLabel,
              connectionId: connectionId,
              onRetry: onRetry,
              alone: alone,
            ),
          ),
        if (answered) ...[
          for (final item in startup)
            Padding(
              padding: _beyondEdge(AgentChatLook.replyInsets),
              child: _item(item),
            ),
          // In the agent's own chat its name is the header's and its stop the
          // box's: a live turn is only the «Trabajando» card below.
          if (!(alone && turn.live))
            Padding(
              padding: _beyondEdge(AgentChatLook.replyInsets),
              child: _header(context, steps, unfoldable: unfoldable),
            ),
          // The agent's rows start where the chat's answers do.
          Padding(
            padding: _beyondEdge(AgentChatLook.replyInsets),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // v34 (T3 real-08, threadExecution.ts:845-871): «Trabajando
                // 25 s» over a line, the text, then the step in hand in one
                // line; no card nor spinner.
                if (turn.live)
                  Padding(
                    key: ValueKey('work-live-card-${turn.session}'),
                    // v34: the feed's 12 of air under the head's line
                    // before the text or the step in hand.
                    padding: const EdgeInsets.only(
                      top: HermesSpace.x1,
                      bottom: HermesSpace.x3,
                    ),
                    child: WorkLiveHead(
                      label: waiting
                          ? Strings.of(context).hilAgentWaiting
                          : Strings.of(context).hilPWorking,
                      waiting: waiting,
                      startedAt: turn.startedAt > 0
                          ? DateTime.fromMillisecondsSinceEpoch(
                              (turn.startedAt * 1000).round(),
                            )
                          : null,
                      clock: debugWorkNow,
                    ),
                  ),
                // v61: unfolded, the tools in one block per kind, each
                // opening its own list; then the earlier reasonings.
                if (blocks && unfoldable)
                  _ToolBlocks(
                    key: ValueKey('work-tool-blocks-${turn.session}'),
                    session: turn.session,
                    tools: tools,
                    reasonings: earlier,
                    row: _item,
                  ),
                for (final item in said) _item(item),
                if (turn.live) ...[
                  if (last != null)
                    KeyedSubtree(
                      key: ValueKey('work-live-line-${turn.session}'),
                      child: Builder(
                        builder: (context) => WorkRunningLine(
                          key: ValueKey('work-running-${last.key}'),
                          // The command in full, masked, as the live row
                          // says it (v34: «Ejecutando flutter test»).
                          command: command ?? '',
                          said: command == null
                              ? _liveSaid(context, steps)
                              : null,
                          icon: last.step.kind == ActivityStepKind.reasoning
                              ? turnToolIcon(last.step)
                              : HIcons.terminal_rounded,
                          open: blocks && unfoldable,
                          onTap: onExpand,
                        ),
                      ),
                    ),
                  for (final item in recent)
                    if (item.step.status == ActivityStepStatus.running)
                      if (outputOf?.call(item.key) case final output?)
                        _Output(
                          // Its fold is the step's own.
                          key: ValueKey('work-output-${item.key}'),
                          output: output,
                        ),
                ],
                // Pi's start-up text streams as its first «answer» (L5).
                if (parseAgentStartupBanner(turn.streaming) case final banner?)
                  AgentStartupBannerView(
                    key: ValueKey('work-streaming-${turn.session}'),
                    banner: banner,
                  )
                else if (turn.streaming.isNotEmpty)
                  AgentAssistantBubble(
                    key: ValueKey('work-streaming-${turn.session}'),
                    text: _reviewer
                        ? withoutWorkVerdict(turn.streaming)
                        : turn.streaming,
                    live: true,
                    style: AgentBubbleStyle.chat,
                  ),
              ],
            ),
          ),
        ],
        ?helpers,
      ],
    );
  }

  /// The turn's last reasoning, shown open (v61).
  static AgentStepItem? _lastReasoning(List<AgentStepItem> steps) {
    for (final step in steps.reversed) {
      if (step.step.kind == ActivityStepKind.reasoning &&
          (step.step.text?.trim().isNotEmpty ?? false)) {
        return step;
      }
    }
    return null;
  }

  /// v61: what the live line says when no command runs: «Pensando · its
  /// first line», or the block of tools in hand and how many («Leyendo
  /// ficheros · 4»).
  String _liveSaid(BuildContext context, List<AgentStepItem> steps) {
    final s = Strings.of(context);
    final last = steps.last.step;
    if (last.kind == ActivityStepKind.reasoning) {
      final first = (last.text ?? '').trim().split('\n').first.trim();
      return first.isEmpty
          ? s.hilLiveThinking
          : '${s.hilLiveThinking} · $first';
    }
    final category = toolRunCategory(withoutRunPrefix(last.label));
    var count = 0;
    for (final item in steps.reversed) {
      if (item.step.kind == ActivityStepKind.reasoning) continue;
      if (toolRunCategory(withoutRunPrefix(item.step.label)) != category) {
        break;
      }
      count++;
    }
    final block = switch (category) {
      ToolRunCategory.explore || ToolRunCategory.read => s.hilLiveReading,
      ToolRunCategory.run => s.hilLiveRunning,
      ToolRunCategory.search => s.hilLiveSearching,
      ToolRunCategory.edit => s.hilLiveEditing,
      _ => s.hilLiveTools,
    };
    return '$block · $count';
  }

  Widget _item(AgentTimelineItem item) {
    if (item is AgentStepItem &&
        item.step.kind == ActivityStepKind.reasoning &&
        item == _lastReasoning(turn.steps)) {
      return _Reasoning(
        key: ValueKey('work-item-${turn.session}-${item.key}'),
        session: turn.session,
        text: item.step.text!.trim(),
      );
    }
    final view = AgentItemView(
      item: _reviewed(item),
      agentLabel: agentLabel,
      onCheckSignIn: onCheckSignIn,
      style: AgentBubbleStyle.chat,
    );
    return KeyedSubtree(
      key: ValueKey('work-item-${turn.session}-${item.key}'),
      // Auditoría C3 (T3 thread-work-log): a step with the icon of its
      // kind before it; L5: it opens to what it ran and what it printed.
      child:
          item is AgentStepItem && item.step.kind != ActivityStepKind.reasoning
          ? _ToolRow(item: item, view: view, output: outputOf?.call(item.key))
          : view,
    );
  }

  /// A reviewer ends its answer with the plugin's `VERDICT:` line (§10.5);
  /// it is for the plugin (the verdict shows as the review's state), never
  /// for the owner (§10.24).
  bool get _reviewer => agent?.role == WorkAgentRole.review;

  AgentTimelineItem _reviewed(AgentTimelineItem item) =>
      _reviewer && item is AgentAssistantItem
      ? AgentAssistantItem(
          key: item.key,
          text: withoutWorkVerdict(item.text),
          partial: item.partial,
          at: item.at,
        )
      : item;

  /// [unfoldable]: the turn has something under «Trabajó» (tools, earlier
  /// reasonings); else it says how it went with no chevron.
  Widget _header(
    BuildContext context,
    List<AgentStepItem> steps, {
    required bool unfoldable,
  }) {
    final s = Strings.of(context);
    final t = WorkTexts.of(context);
    final colors = Theme.of(context).hermes;
    final String base;
    if (waiting) {
      base = s.hilAgentWaiting;
    } else if (turn.live) {
      // The «Trabajando» card under it keeps the clock.
      base = s.hilLiveNoTime;
    } else {
      // v61: «Trabajó 5 min · 2 comandos»: the time and the tools by kind
      // (the reasoning is not a step).
      final seconds = turn.seconds;
      base = [
        if (seconds != null && seconds > 0)
          '${s.hilWorked} ${t.duration(seconds)}'
        else
          s.hilWorked,
        ...toolRunSummary(s, [
          for (final step in steps)
            if (step.step.kind != ActivityStepKind.reasoning)
              withoutRunPrefix(step.step.label),
        ]),
      ].join(' · ');
    }
    final state = helperCount > 0
        ? '$base · ${s.hilHHelpers(helperCount)}'
        : base;
    final stopAll = liveHelpers > 0 ? onStopAll : null;
    final foldable = !turn.live && unfoldable;
    if (alone) {
      // Only how the turn went («Trabajó · 3 pasos · 45 s»), as the chat
      // says it under an answer.
      return Padding(
        padding: const EdgeInsets.only(top: HermesSpace.x1),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: foldable
              ? _Fold(
                  toggleKey: ValueKey('work-fold-${turn.key}'),
                  label: state,
                  open: expanded,
                  onTap: onExpand,
                )
              : Text(
                  state,
                  style: HermesType.support.copyWith(
                    color: waiting ? colors.warning : colors.textSecondary,
                  ),
                ),
        ),
      );
    }
    // A narrow block (a folded phone with large text) keeps «Parar todos»
    // as its icon, so the agent's name still fits.
    final narrow =
        MediaQuery.sizeOf(context).width /
            MediaQuery.textScalerOf(context).scale(1) <
        340;
    return Padding(
      padding: const EdgeInsets.only(top: HermesSpace.x1),
      child: Row(
        children: [
          Flexible(
            child: InkWell(
              key: ValueKey('work-agent-${turn.key}'),
              onTap: onOpenAgent,
              borderRadius: BorderRadius.circular(HermesRadius.control),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: HermesSpace.tap),
                child: Align(
                  widthFactor: 1,
                  alignment: AlignmentDirectional.centerStart,
                  // The chat's header of an answer (its face of 24 and its
                  // name in the accent), as wide as the name.
                  child: IntrinsicWidth(
                    child: ChatMessageHeader(
                      name: agentLabel,
                      avatar: AgentMark(
                        agent: agent?.agent ?? '',
                        mark: agent?.mark ?? '',
                        label: agentLabel,
                        size: HermesSpace.x6,
                      ),
                      avatarSize: HermesSpace.x6,
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: HermesSpace.x2),
          Expanded(
            child: foldable
                ? Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: _Fold(
                      toggleKey: ValueKey('work-fold-${turn.key}'),
                      label: state,
                      open: expanded,
                      onTap: onExpand,
                    ),
                  )
                : Text(
                    state,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: HermesType.support.copyWith(
                      color: waiting ? colors.warning : colors.textSecondary,
                    ),
                  ),
          ),
          if (stopAll != null && narrow)
            IconButton(
              key: ValueKey('work-stop-all-${turn.session}'),
              tooltip: s.hilHStopAll,
              constraints: const BoxConstraints(
                minWidth: HermesSpace.tap,
                minHeight: HermesSpace.tap,
              ),
              onPressed: stopAll,
              icon: const Icon(HIcons.stop_circle_outlined, size: 20),
            )
          else if (stopAll != null)
            OutlinedButton.icon(
              key: ValueKey('work-stop-all-${turn.session}'),
              style: const ButtonStyle(
                minimumSize: WidgetStatePropertyAll(
                  Size(HermesSpace.tap, HermesSpace.tap),
                ),
              ),
              onPressed: stopAll,
              icon: const Icon(HIcons.stop_rounded, size: 16),
              label: Text(s.hilHStopAll),
            )
          else if (turn.live && onStop != null)
            OutlinedButton.icon(
              key: ValueKey('work-stop-${turn.session}'),
              style: const ButtonStyle(
                minimumSize: WidgetStatePropertyAll(
                  Size(HermesSpace.tap, HermesSpace.tap),
                ),
              ),
              onPressed: onStop,
              icon: const Icon(HIcons.stop_rounded, size: 16),
              label: Text(AgentsTexts.of(context).stop),
            ),
        ],
      ),
    );
  }
}

/// The message a turn started with. The owner's own sits at the right; a
/// bot's or another agent's reads «Atlas → Claude Code».
class _Asked extends StatelessWidget {
  const _Asked({
    required this.asked,
    required this.to,
    required this.connectionId,
    required this.onRetry,
    required this.alone,
  });

  final bool alone;
  final AgentUserItem asked;
  final String to;
  final String connectionId;
  final ValueChanged<AgentUserItem>? onRetry;

  /// The owner wrote [asked]: it is their bubble, at the end.
  static bool owners(AgentUserItem asked) =>
      asked.from == null || asked.from!.kind == 'owner';

  @override
  Widget build(BuildContext context) {
    final from = asked.from;
    if (from == null || from.kind == 'owner') {
      return AgentItemView(
        item: asked,
        agentLabel: to,
        onRetry: onRetry == null ? null : () => onRetry!(asked),
        style: AgentBubbleStyle.chat,
      );
    }
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final view = agentUserMessageView(s, asked, agent: to);
    final label = agentFromLabel(s, from);
    final title =
        view.caption ??
        (alone && label.isNotEmpty ? s.hilAskedBy(label) : label);
    return Padding(
      padding: const EdgeInsets.only(top: HermesSpace.x2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                HIcons.call_split_rounded,
                size: 20,
                color: colors.textSecondary,
              ),
              const SizedBox(width: HermesSpace.x2),
              Flexible(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: HermesType.body.copyWith(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (!alone) ...[
                const SizedBox(width: HermesSpace.x2),
                Flexible(
                  child: Text(
                    s.hilArrowTo(to),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: HermesType.support.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                ),
              ],
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              HermesSpace.x5 + HermesSpace.gap,
              HermesSpace.x1,
              0,
              0,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final line in view.lines)
                  Text(
                    line,
                    style: HermesType.support.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Fold extends StatelessWidget {
  const _Fold({
    required this.toggleKey,
    required this.label,
    required this.open,
    required this.onTap,
  });

  final Key toggleKey;
  final String label;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Semantics(
      button: true,
      expanded: open,
      child: InkWell(
        key: toggleKey,
        onTap: onTap,
        borderRadius: BorderRadius.circular(HermesRadius.control),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: HermesSpace.tap,
            minWidth: HermesSpace.tap,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: HermesType.support.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
              ),
              Icon(
                open ? HIcons.expand_less_rounded : HIcons.expand_more_rounded,
                size: 18,
                color: colors.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A tool step (L5, the owner 04-dic: «desplegar el contenido»): the icon of its
/// kind and its row; when there is more than the row says (the command in
/// full, the output the app kept while it ran), a tap opens it. A row with
/// nothing more (a read's file, a short command) stays compact and takes no
/// tap.
class _ToolRow extends StatefulWidget {
  const _ToolRow({required this.item, required this.view, this.output});

  final AgentStepItem item;
  final Widget view;

  /// What the step printed, seen live (`tool.output` is not stored by the
  /// plugin: a step only read from the history has none).
  final String? output;

  @override
  State<_ToolRow> createState() => _ToolRowState();
}

class _ToolRowState extends State<_ToolRow> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final step = widget.item.step;
    final key = widget.item.key;
    // Only what the row does not say already: a command longer than the
    // executable it shows («flutter»), or what the step printed. A read's
    // file or a short «ls» is all there is: the row stays compact (rule 5).
    final shown = activityStepShownDetail(Strings.of(context), step) ?? '';
    final command = step.fullCommandLine?.trim() ?? '';
    final full = command.isNotEmpty && command != shown ? command : '';
    final output = widget.output;
    final printed = output != null && output.trim().isNotEmpty;
    final more = full.isNotEmpty || printed;
    final row = Row(
      children: [
        Icon(
          turnToolIcon(step),
          key: ValueKey('work-step-icon-$key'),
          size: HermesSpace.x4,
          color: colors.textSecondary,
        ),
        const SizedBox(width: HermesSpace.x2),
        Expanded(child: widget.view),
        if (more)
          Icon(
            _open ? HIcons.expand_less_rounded : HIcons.expand_more_rounded,
            size: HermesSpace.x4,
            color: colors.textSecondary,
          ),
      ],
    );
    if (!more) return row;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: _open,
          child: InkWell(
            key: ValueKey('work-tool-row-$key'),
            borderRadius: BorderRadius.circular(HermesRadius.control),
            onTap: () => setState(() => _open = !_open),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: HermesSpace.tap),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: row,
              ),
            ),
          ),
        ),
        if (_open)
          Padding(
            key: ValueKey('work-tool-content-$key'),
            padding: const EdgeInsetsDirectional.only(
              start: HermesSpace.x6,
              bottom: HermesSpace.x1,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (full.isNotEmpty)
                  SelectableText(
                    full,
                    style: HermesType.support
                        .merge(HermesType.mono)
                        .copyWith(color: colors.textSecondary),
                  ),
                if (printed)
                  Padding(
                    padding: const EdgeInsets.only(top: HermesSpace.x1),
                    child: TerminalOutputCard(output: output),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// A running command's output: the chat's card for a step's output
/// ([TerminalOutputCard]: its last lines, «Ver todo» to unfold), placed
/// under the step as the chat places it (`chat_event_cards.dart`).
class _Output extends StatelessWidget {
  const _Output({required this.output, super.key});

  final String output;

  @override
  Widget build(BuildContext context) => Padding(
    key: const ValueKey('work-tool-output'),
    padding: const EdgeInsetsDirectional.only(
      start: HermesSpace.x6,
      top: 2,
      bottom: HermesSpace.x1,
    ),
    child: TerminalOutputCard(output: output),
  );
}

/// v61: the turn's last reasoning, open: three lines and «ver más».
class _Reasoning extends StatefulWidget {
  const _Reasoning({required this.session, required this.text, super.key});

  final String session;
  final String text;

  @override
  State<_Reasoning> createState() => _ReasoningState();
}

class _ReasoningState extends State<_Reasoning> {
  static const _lines = 3;
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final style = HermesType.support.copyWith(color: colors.textSecondary);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: HermesSpace.x1),
      child: LayoutBuilder(
        builder: (context, box) {
          final painter = TextPainter(
            text: TextSpan(text: widget.text, style: style),
            maxLines: _lines,
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
          )..layout(maxWidth: box.maxWidth);
          final long = painter.didExceedMaxLines;
          painter.dispose();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Column(
                key: ValueKey('work-reasoning-${widget.session}'),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    s.chatActivityReasoning,
                    style: style.copyWith(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    widget.text,
                    maxLines: _open ? null : _lines,
                    overflow: _open ? null : TextOverflow.ellipsis,
                    style: style,
                  ),
                ],
              ),
              if (long)
                InkWell(
                  key: ValueKey('work-reasoning-more-${widget.session}'),
                  onTap: () => setState(() => _open = !_open),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minHeight: HermesSpace.tap,
                    ),
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      widthFactor: 1,
                      child: Text(
                        _open ? s.hilReasoningLess : s.hilReasoningMore,
                        style: style.copyWith(color: colors.accent),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// v61 («3 · Abierto»): a turn's tools folded by kind, one block each
/// («3 archivos explorados ⌄», in Desktop's order); a block opens its own
/// list, built lazily, so a turn of hundreds of reads stays light.
class _ToolBlocks extends StatefulWidget {
  const _ToolBlocks({
    required this.session,
    required this.tools,
    required this.row,
    this.reasonings = const [],
    super.key,
  });

  final String session;
  final List<AgentStepItem> tools;
  final Widget Function(AgentTimelineItem item) row;

  /// The turn's reasonings before its last (which shows open): one block,
  /// each in full once opened (L5).
  final List<AgentStepItem> reasonings;

  /// Room an open block takes: this many rows of [rowExtent] at most; the
  /// rest scroll inside it and are built only when seen.
  static const int visibleRows = 6;
  static const double rowExtent = HermesSpace.tap;

  /// Up to this many rows a block shows them all at their own height (a
  /// compact row is ~24 dp: twelve fill the box), so no box is left with
  /// room empty under its last row.
  static const int inlineRows = 12;

  @override
  State<_ToolBlocks> createState() => _ToolBlocksState();
}

class _ToolBlocksState extends State<_ToolBlocks> {
  final _open = <ToolRunCategory>{};
  bool _reasoningsOpen = false;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final blocks = <ToolRunCategory, List<AgentStepItem>>{};
    for (final item in widget.tools) {
      blocks
          .putIfAbsent(
            toolRunCategory(withoutRunPrefix(item.step.label)),
            () => [],
          )
          .add(item);
    }
    final style = HermesType.support.copyWith(color: colors.textSecondary);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: HermesSpace.x1),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final category in ToolRunCategory.values)
            if (blocks[category] case final items?) ...[
              _head(s, colors, style, category, items),
              // A short list takes the height of its rows; a long one
              // scrolls in a box of [visibleRows] rows, built lazily.
              if (_open.contains(category) &&
                  items.length <= _ToolBlocks.inlineRows)
                Padding(
                  key: ValueKey(
                    'work-tool-list-${widget.session}-${category.name}',
                  ),
                  padding: const EdgeInsetsDirectional.only(
                    start: HermesSpace.x6,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [for (final item in items) widget.row(item)],
                  ),
                )
              else if (_open.contains(category))
                SizedBox(
                  height: _ToolBlocks.visibleRows * _ToolBlocks.rowExtent,
                  child: ListView.builder(
                    key: ValueKey(
                      'work-tool-list-${widget.session}-${category.name}',
                    ),
                    primary: false,
                    padding: const EdgeInsetsDirectional.only(
                      start: HermesSpace.x6,
                    ),
                    itemCount: items.length,
                    itemBuilder: (context, i) => widget.row(items[i]),
                  ),
                ),
            ],
          if (widget.reasonings case final reasonings
              when reasonings.isNotEmpty) ...[
            _block(
              key: ValueKey('work-tool-block-${widget.session}-reasoning'),
              // Thinking's brain (T3), not a tool's.
              icon: HIcons.psychology_outlined,
              label: s.l5EarlierReasonings(reasonings.length),
              open: _reasoningsOpen,
              onTap: () => setState(() => _reasoningsOpen = !_reasoningsOpen),
              colors: colors,
              style: style,
            ),
            if (_reasoningsOpen)
              Padding(
                key: ValueKey('work-reasoning-list-${widget.session}'),
                padding: const EdgeInsetsDirectional.only(
                  start: HermesSpace.x6,
                  bottom: HermesSpace.x1,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final item in reasonings)
                      Padding(
                        key: ValueKey('work-earlier-reasoning-${item.key}'),
                        padding: const EdgeInsets.symmetric(
                          vertical: HermesSpace.x1,
                        ),
                        child: Text(item.step.text!.trim(), style: style),
                      ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _head(
    Strings s,
    HermesThemeColors colors,
    TextStyle style,
    ToolRunCategory category,
    List<AgentStepItem> items,
  ) {
    final open = _open.contains(category);
    final label = toolRunSummary(s, [
      for (final item in items) withoutRunPrefix(item.step.label),
    ]).join(' · ');
    return _block(
      key: ValueKey('work-tool-block-${widget.session}-${category.name}'),
      icon: turnToolIcon(items.first.step),
      label: label,
      open: open,
      onTap: () =>
          setState(() => open ? _open.remove(category) : _open.add(category)),
      colors: colors,
      style: style,
    );
  }

  /// A block's head: its kind's icon, what it holds and the chevron.
  Widget _block({
    required Key key,
    required IconData icon,
    required String label,
    required bool open,
    required VoidCallback onTap,
    required HermesThemeColors colors,
    required TextStyle style,
  }) {
    return Semantics(
      button: true,
      expanded: open,
      child: InkWell(
        key: key,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: HermesSpace.tap),
          child: Row(
            children: [
              Icon(icon, size: HermesSpace.x4, color: colors.textSecondary),
              const SizedBox(width: HermesSpace.x2),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colors.textPrimary,
                  ),
                ),
              ),
              AnimatedRotation(
                turns: open ? 0.5 : 0,
                duration: Duration.zero,
                child: Icon(
                  HIcons.expand_more_rounded,
                  size: HermesSpace.x4,
                  color: colors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
