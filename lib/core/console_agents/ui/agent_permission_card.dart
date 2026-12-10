// The card an agent's `approval.request` opens, used by the agent's own thread
// and by a Hilo. The headline is said in the app's language: the service
// writes its `title` in English (`personal/claude.py`, `codex.py`, `acp.py`:
// «Allow {agent} to change {path}?», «… to use {what}: {detail}?»), so only
// the names it carries are kept. A title it does not recognise is shown as
// detail, never dropped. Answered with the existing `approval.respond`.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../design/hicons.dart';
import '../../design/tokens.dart' show HermesRadius, HermesSpace, HermesType;
import '../../theme/app_theme.dart';
import '../console_agents_models.dart';
import 'agent_file_changes.dart';
import 'agents_texts.dart';

/// What the card says: the translated [title] and, if any, the [detail] the
/// service gave (a command is shown apart, in its own box).
({String title, String? detail}) agentPermissionHeadline(
  Strings s,
  AgentApprovalRequest request,
  String agent,
) {
  // The plugin's card to start a helper (§10.24): its `title` is English.
  final by = request.helperBy;
  final helper = request.helperAgent;
  if (by != null && helper != null) {
    return (title: s.hilPermHelper(by, helper), detail: null);
  }
  if (request.command.isNotEmpty) {
    return (title: s.hilPermRun(agent), detail: null);
  }
  final change = _change.firstMatch(request.title);
  if (change != null) {
    final what = change.group(1)!;
    return (
      title: what == 'files'
          ? s.hilPermChangeFiles(agent)
          : s.hilPermChange(agent, what),
      detail: null,
    );
  }
  final use = _use.firstMatch(request.title);
  if (use != null) {
    return (title: s.hilPermUse(agent, use.group(1)!), detail: use.group(2));
  }
  return (
    title: s.hilPermGeneric(agent),
    detail: request.title.isEmpty || _bare.hasMatch(request.title)
        ? null
        : request.title,
  );
}

/// Who asks, as the card names it: the agent, or a helper and whom it helps
/// («general-purpose (ayudante de Claude Code)»). [helperOf] names the agent
/// that asked for the session's own helper; a card of a native helper comes
/// on its parent's session with `subagent`, so [agentName] is the parent.
String agentPermissionAsker(
  Strings s,
  AgentApprovalRequest request,
  String agentName, {
  String? helperOf,
}) {
  final helper =
      request.subagentName ?? (request.subagentId == null ? null : '');
  if (helper == null) {
    return helperOf == null
        ? agentName
        : s.hilHHelperNamed(agentName, helperOf);
  }
  final name = helper.isEmpty ? agentName : helper;
  final parent = helperOf ?? (name == agentName ? null : agentName);
  return parent == null
      ? s.hilHHelperAlone(name)
      : s.hilHHelperNamed(name, parent);
}

/// The file(s) a card to change files names, relative to [AgentApprovalRequest.cwd]
/// as the plugin writes them (`personal/claude.py` `rel`, `codex.py`,
/// `acp.py`: «Allow {agent} to change {path}?»), or null. The plugin sends
/// no diff with the card (§3 `approval.request`), so the path is what there
/// is to see before allowing it.
String? agentPermissionFile(AgentApprovalRequest request) {
  if (request.command.isNotEmpty || request.helperBy != null) return null;
  final what = _change.firstMatch(request.title)?.group(1);
  return what == null || what == 'files' ? null : what;
}

final RegExp _change = RegExp(r'^Allow [^:?]+? to change (.+)\?$');
final RegExp _use = RegExp(r'^Allow [^:?]+? to use ([^:]+?)(?:: (.+))?\?$');
final RegExp _bare = RegExp(r'^Allow [^:?]+\?$');

class AgentPermissionCard extends StatefulWidget {
  const AgentPermissionCard({
    required this.request,
    required this.agentName,
    required this.answering,
    required this.onAnswer,
    this.helperOf,
    this.cardsFull = false,
    this.cardsDiff = false,
    this.margin = const EdgeInsets.fromLTRB(
      HermesSpace.x3,
      HermesSpace.x1,
      HermesSpace.x3,
      HermesSpace.x1,
    ),
    super.key,
  });

  final AgentApprovalRequest request;
  final String agentName;
  final bool answering;

  /// Null on a read-only connection: the card is shown without buttons.
  final ValueChanged<AgentApprovalChoice>? onAnswer;

  /// The agent the asking session helps, when that session is itself a
  /// helper a thread's agent asked for (PROTOCOL §10.17).
  final String? helperOf;

  /// The server announces `cards_full` (§10.25): a command it cut says so.
  /// Without it, a 2000-character line ending in «…» may be cut silently.
  final bool cardsFull;

  /// The server announces `cards_diff` (§10.26): a card to change files
  /// lists them with their diffs; one that does not says it cannot.
  final bool cardsDiff;
  final EdgeInsetsGeometry margin;

  @override
  State<AgentPermissionCard> createState() => _AgentPermissionCardState();
}

class _AgentPermissionCardState extends State<AgentPermissionCard> {
  /// Boxes the owner opened whole (security review finding 7): «Permitir»
  /// stays off while a box that does not fit was never opened.
  final Set<String> _seen = {};

  /// Boxes shown whole now.
  final Set<String> _open = {};

  /// A command longer than what the card carries: the first tap on
  /// «Permitir» only arms it.
  bool _armed = false;

  @override
  void didUpdateWidget(AgentPermissionCard old) {
    super.didUpdateWidget(old);
    if (old.request.requestId != widget.request.requestId) {
      _seen.clear();
      _open.clear();
      _armed = false;
    }
  }

  /// What the card shows in boxes: a helper's goal and context (§10.25), or
  /// the whole command.
  List<({String id, String text, String? label})> _boxes(Strings s) {
    final request = widget.request;
    final goal = request.helperGoal;
    if (request.helperBy != null && goal != null) {
      return [
        (id: 'goal', text: goal, label: null),
        if (request.helperContext case final context?)
          (id: 'context', text: context, label: s.hilPermHelperContext),
      ];
    }
    final command = request.shownCommand;
    if (command.isEmpty) return const [];
    return [(id: 'command', text: command, label: null)];
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final t = AgentsTexts.of(context);
    final colors = Theme.of(context).hermes;
    final request = widget.request;
    final asker = agentPermissionAsker(
      s,
      request,
      widget.agentName,
      helperOf: widget.helperOf,
    );
    final headline = agentPermissionHeadline(s, request, asker);
    final boxes = _boxes(s);
    // A file to change: its path in its own box, so it is not lost in the
    // headline next to the long folder (smoke test 28 Nov, 11.png).
    final files = request.files;
    final file = files == null ? agentPermissionFile(request) : null;
    final total = files == null ? null : request.filesTotal ?? files.length;
    final title = total != null
        ? (total == 1 ? s.hilPermChangeOne(asker) : s.hilPermChangeFiles(asker))
        : file == null
        ? headline.title
        : file.contains(', ')
        ? s.hilPermChangeFiles(asker)
        : s.hilPermChangeOne(asker);
    // A change card without the files (§10.26: the agent did not say which).
    final noFiles =
        widget.cardsDiff &&
        files == null &&
        request.command.isEmpty &&
        request.helperBy == null &&
        _change.hasMatch(request.title);
    final grantRoot = request.grantRoot;
    final cut = request.commandTruncated;
    final maybeCut = !widget.cardsFull && request.maybeCut;
    return Semantics(
      container: true,
      liveRegion: true,
      child: Container(
        margin: widget.margin,
        padding: const EdgeInsets.all(HermesSpace.x3),
        decoration: BoxDecoration(
          color: colors.surfaceVariant,
          borderRadius: BorderRadius.circular(HermesRadius.row),
          border: Border.all(color: colors.warning.withValues(alpha: 0.7)),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final unseen = [
              for (final box in boxes)
                if (!_seen.contains(box.id) &&
                    AgentCommandLine.overflows(
                      context,
                      box.text,
                      constraints.maxWidth,
                    ))
                  box.id,
            ];
            final mayAllow = unseen.isEmpty;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Icon(
                        HIcons.pan_tool_rounded,
                        size: 18,
                        color: colors.warning,
                      ),
                    ),
                    const SizedBox(width: HermesSpace.x2),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: HermesType.body.copyWith(
                              color: colors.textPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            s.hilPermNeeded,
                            style: HermesType.support.copyWith(
                              color: colors.warning,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                for (final box in boxes) ...[
                  if (box.label case final label?)
                    Padding(
                      padding: const EdgeInsets.only(top: HermesSpace.x2),
                      child: Text(
                        label,
                        style: HermesType.support.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ),
                  AgentCommandLine(
                    key: ValueKey('agent-approval-line-${box.id}'),
                    boxKey: ValueKey('agent-approval-${box.id}'),
                    command: box.text,
                    open: _open.contains(box.id),
                    onTap: () => setState(() {
                      if (!_open.remove(box.id)) {
                        _open.add(box.id);
                        _seen.add(box.id);
                      }
                    }),
                  ),
                  if (unseen.contains(box.id))
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton(
                        key: ValueKey('agent-approval-see-all-${box.id}'),
                        style: _tall,
                        onPressed: () => setState(() {
                          _open.add(box.id);
                          _seen.add(box.id);
                        }),
                        child: Text(s.designShowAll),
                      ),
                    ),
                ],
                if (cut || maybeCut)
                  Padding(
                    padding: const EdgeInsets.only(top: HermesSpace.x2),
                    child: Text(
                      cut
                          ? s.hilPermTruncated(
                              request.commandChars ??
                                  request.shownCommand.runes.length,
                            )
                          : s.hilPermMaybeCut,
                      key: const ValueKey('agent-approval-cut'),
                      style: HermesType.support.copyWith(color: colors.warning),
                    ),
                  ),
                if (files != null)
                  AgentFileChanges(
                    key: const ValueKey('agent-approval-files'),
                    request: request,
                  ),
                if (noFiles)
                  Padding(
                    padding: const EdgeInsets.only(top: HermesSpace.x2),
                    child: Text(
                      s.hilPermNoFiles,
                      key: const ValueKey('agent-approval-no-files'),
                      style: HermesType.support.copyWith(color: colors.warning),
                    ),
                  ),
                if (grantRoot != null)
                  _warningBox(
                    colors,
                    key: const ValueKey('agent-approval-grant-root'),
                    text: s.hilPermGrantRoot(asker),
                    path: grantRoot,
                    cut: request.grantRootTruncated
                        ? s.hilPermPathTruncated
                        : null,
                  ),
                if (file != null)
                  Padding(
                    key: const ValueKey('agent-approval-file'),
                    padding: const EdgeInsets.only(top: HermesSpace.x2),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: HermesSpace.x2,
                        vertical: HermesSpace.x2,
                      ),
                      decoration: BoxDecoration(
                        color: colors.background,
                        borderRadius: BorderRadius.circular(
                          HermesRadius.control,
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: EdgeInsets.zero,
                            child: Icon(
                              HIcons.description_outlined,
                              size: 16,
                              color: colors.textSecondary,
                            ),
                          ),
                          const SizedBox(width: HermesSpace.x2),
                          Expanded(
                            child: SelectableText(
                              file,
                              style: HermesType.mono.copyWith(
                                fontSize: HermesType.supportSize,
                                color: colors.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (headline.detail case final detail?) _mono(colors, detail),
                if (request.cwd.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: HermesSpace.x1),
                    child: Text(
                      request.cwd,
                      style: HermesType.support.copyWith(
                        color: colors.textSecondary,
                      ),
                    ),
                  ),
                if (request.diffIncomplete)
                  Padding(
                    padding: const EdgeInsets.only(top: HermesSpace.x2),
                    child: Text(
                      s.hilPermDiffIncomplete,
                      key: const ValueKey('agent-approval-diff-incomplete'),
                      style: HermesType.support.copyWith(color: colors.warning),
                    ),
                  ),
                if (widget.onAnswer case final answer?) ...[
                  if (!mayAllow &&
                      request.choices.contains(AgentApprovalChoice.once))
                    Padding(
                      padding: const EdgeInsets.only(top: HermesSpace.x2),
                      child: Text(
                        s.hilPermSeeAllFirst,
                        key: const ValueKey('agent-approval-see-first'),
                        style: HermesType.support.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ),
                  const SizedBox(height: HermesSpace.x2),
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: HermesSpace.x2,
                    runSpacing: HermesSpace.x1,
                    children: [
                      if (request.choices.contains(AgentApprovalChoice.deny))
                        OutlinedButton(
                          key: const ValueKey('agent-approval-deny'),
                          style: _tall,
                          onPressed: widget.answering
                              ? null
                              : () => answer(AgentApprovalChoice.deny),
                          child: Text(t.deny),
                        ),
                      if (request.choices.contains(AgentApprovalChoice.once))
                        FilledButton(
                          key: const ValueKey('agent-approval-once'),
                          style: _tall,
                          onPressed: widget.answering || !mayAllow
                              ? null
                              : () {
                                  if (cut && !_armed) {
                                    setState(() => _armed = true);
                                    return;
                                  }
                                  answer(AgentApprovalChoice.once);
                                },
                          child: Text(
                            cut && _armed ? s.hilPermAllowAnyway : t.allowOnce,
                          ),
                        ),
                    ],
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  static const ButtonStyle _tall = ButtonStyle(
    minimumSize: WidgetStatePropertyAll(Size(64, HermesSpace.tap)),
  );

  /// A warning with the agent's path under it, as plain text.
  Widget _warningBox(
    HermesThemeColors colors, {
    required Key key,
    required String text,
    required String path,
    String? cut,
  }) => Padding(
    key: key,
    padding: const EdgeInsets.only(top: HermesSpace.x2),
    child: Container(
      padding: const EdgeInsets.all(HermesSpace.x2),
      decoration: BoxDecoration(
        color: colors.warning.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(HermesRadius.control),
        border: Border.all(color: colors.warning.withValues(alpha: 0.7)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: EdgeInsets.zero,
                child: Icon(
                  HIcons.warning_amber_rounded,
                  size: 16,
                  color: colors.warning,
                ),
              ),
              const SizedBox(width: HermesSpace.x2),
              Expanded(
                child: Text(
                  text,
                  style: HermesType.support.copyWith(color: colors.textPrimary),
                ),
              ),
            ],
          ),
          const SizedBox(height: HermesSpace.x1),
          SelectableText(
            path,
            style: HermesType.mono.copyWith(
              fontSize: HermesType.supportSize,
              color: colors.textPrimary,
            ),
          ),
          if (cut != null)
            Text(
              cut,
              style: HermesType.support.copyWith(color: colors.warning),
            ),
        ],
      ),
    ),
  );

  Widget _mono(HermesThemeColors colors, String text) => Padding(
    padding: const EdgeInsets.only(top: HermesSpace.x2),
    child: SelectableText(
      text,
      maxLines: 8,
      minLines: 1,
      style: HermesType.mono.copyWith(
        fontSize: HermesType.supportSize,
        color: colors.textPrimary,
      ),
    ),
  );
}

/// The command a card asks to run, compact as in mock f18: [foldedLines] in
/// its box (a `SelectableText` with `maxLines` kept the room of eight,
/// Android integration screenshot 08). A longer one is cut; [open] shows it
/// all, line breaks kept, and shown whole it can be selected. A tap on the
/// box calls [onTap].
class AgentCommandLine extends StatelessWidget {
  const AgentCommandLine({
    required this.command,
    required this.open,
    required this.onTap,
    this.boxKey = const ValueKey('agent-approval-command'),
    super.key,
  });

  final String command;
  final bool open;
  final VoidCallback onTap;

  /// The key of the tappable box.
  final Key boxKey;

  /// Lines shown before the tap.
  static const int foldedLines = 2;

  static const EdgeInsets _padding = EdgeInsets.symmetric(
    horizontal: HermesSpace.x2,
    vertical: HermesSpace.x1,
  );

  static TextStyle _style(BuildContext context) => HermesType.mono.copyWith(
    fontSize: HermesType.supportSize,
    color: Theme.of(context).hermes.textPrimary,
  );

  /// [command] does not fit in [foldedLines] of a box [width] wide: part of
  /// it is hidden until the box is opened.
  static bool overflows(BuildContext context, String command, double width) {
    if (command.isEmpty || !width.isFinite) return false;
    final painter = TextPainter(
      text: TextSpan(
        text: command,
        style: DefaultTextStyle.of(context).style.merge(_style(context)),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: foldedLines,
      ellipsis: '…',
    )..layout(maxWidth: math.max(1.0, width - _padding.horizontal));
    final over = painter.didExceedMaxLines;
    painter.dispose();
    return over;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final style = _style(context);
    return Padding(
      padding: const EdgeInsets.only(top: HermesSpace.x2),
      child: Material(
        color: colors.background,
        borderRadius: BorderRadius.circular(HermesRadius.control),
        child: InkWell(
          key: boxKey,
          borderRadius: BorderRadius.circular(HermesRadius.control),
          onTap: onTap,
          child: Padding(
            padding: _padding,
            child: SizedBox(
              width: double.infinity,
              child: open
                  ? SelectableText(command, style: style)
                  : Text(
                      command,
                      maxLines: foldedLines,
                      overflow: TextOverflow.ellipsis,
                      style: style,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
