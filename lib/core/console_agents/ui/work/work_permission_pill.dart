// A permission waiting for the owner, as a small centred pill above the
// input (mock v8-2): the asking agent's mark, «Claude Code pide permiso»,
// what about (a file, a command) and ✕ ✓. A tap on it opens, in its place,
// what it asks whole (the card with its diff). Its rules:
//   - ✓ answers at once only when the pill itself names the change (a
//     file, whose diff is behind the tap) and that name shows whole; any
//     other ✓ opens the card, whose own rules still apply;
//   - ✕ only when the request offers «deny»;
//   - read-only: neither ✕ nor ✓.
library;

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/tokens.dart' show HermesSpace, HermesType;
import '../../../theme/app_theme.dart';
import '../../../theme/work_band_tokens.dart';
import '../../../widgets/pill_morph.dart' show PillMorphSurface;
import '../../console_agents_models.dart';
import '../agent_permission_card.dart';
import '../agents_texts.dart';
import 'work_pill.dart' show WorkPillSlot;
import 'work_widgets.dart' show AgentMark;

/// What a permission pill says about [request]: the file it changes
/// («README.md +1»: an ellipsis never hides how many), else its command or
/// a helper's goal; and whether ✓ may answer it at once.
({String? what, bool direct}) workPermissionSubject(
  AgentApprovalRequest request,
) {
  final files = request.files;
  final total = request.filesTotal ?? files?.length ?? 0;
  final named = files == null || files.isEmpty
      ? agentPermissionFile(request)
      : total > 1
      ? '${files.first.path} +${total - 1}'
      : files.first.path;
  final what =
      named ??
      (request.command.isNotEmpty ? request.command : null) ??
      request.helperBy;
  // «Permitir» right here only when the pill itself names the change (a
  // file, with its diff behind a tap). Anything else — a command, a
  // helper's goal, a tool to use, a title the app does not know, files it
  // does not name — opens the card, whose own rules (see it whole, a cut
  // command arms first, «it does not say which files») still apply.
  // With more than one file the pill shows one of them: ✓ opens the card
  // so every change is seen before it is allowed (review v2).
  final direct =
      named != null &&
      total <= 1 &&
      request.command.isEmpty &&
      request.helperBy == null &&
      request.grantRoot == null &&
      !request.diffIncomplete;
  return (what: what, direct: direct);
}

class WorkPermissionPill extends StatelessWidget {
  const WorkPermissionPill({
    required this.request,
    required this.asker,
    required this.agent,
    required this.mark,
    required this.count,
    required this.answering,
    required this.readOnly,
    required this.onAnswer,
    required this.onOpen,
    this.faceKey,
    super.key,
  });

  final AgentApprovalRequest request;

  /// Who asks, as the card names it.
  final String asker;

  /// The asking agent's id and mark, for its logo (empty: none).
  final String agent;
  final String mark;

  /// Open permissions: «· 1 de 3» when more than one waits.
  final int count;
  final bool answering;
  final bool readOnly;
  final ValueChanged<AgentApprovalChoice> onAnswer;

  /// What it asks, whole, in the pill's place.
  final VoidCallback onOpen;

  /// The drawn pill (what opens grows from it).
  final Key? faceKey;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final t = AgentsTexts.of(context);
    final colors = Theme.of(context).hermes;
    final tone = colors.warning;
    final subject = workPermissionSubject(request);
    final what = subject.what ?? s.hilPSee;
    final title = count > 1
        ? '${s.hilPAsks(asker)} · ${s.hilPOneOf(1, count)}'
        : s.hilPAsks(asker);
    final mayDeny =
        !readOnly && request.choices.contains(AgentApprovalChoice.deny);
    final mayAllow =
        !readOnly && request.choices.contains(AgentApprovalChoice.once);
    final titleStyle = HermesType.support.copyWith(
      color: colors.textPrimary,
      fontWeight: FontWeight.w700,
    );
    final detailStyle = HermesType.support.copyWith(
      color: Color.lerp(tone, colors.textPrimary, 0.35),
    );
    return LayoutBuilder(
      builder: (context, box) {
        final scaler = MediaQuery.textScalerOf(context);
        final direction = Directionality.of(context);
        double widthOf(String text, TextStyle style) {
          final painter = TextPainter(
            text: TextSpan(
              text: text,
              style: DefaultTextStyle.of(context).style.merge(style),
            ),
            textDirection: direction,
            textScaler: scaler,
            maxLines: 1,
          )..layout();
          final width = painter.width;
          painter.dispose();
          return width;
        }

        final buttons = (mayDeny ? 1 : 0) + (mayAllow ? 1 : 0);
        final markRoom = agent.isEmpty
            ? 0.0
            : HermesWorkBand.askMark + HermesSpace.x2;
        final endPad = buttons == 0 ? HermesSpace.x3 : HermesSpace.x1;
        // The line inside the pill, around its buttons.
        final inner =
            box.maxWidth -
            HermesWorkBand.askPadding.start -
            endPad -
            buttons * HermesSpace.tap;
        // Who asks leaves at least a tap's width to what about.
        final titleCap = (inner - markRoom - HermesSpace.x2 - HermesSpace.tap)
            .clamp(0.0, double.infinity);
        final titleWidth = widthOf(title, titleStyle).clamp(0.0, titleCap);
        final room = inner - markRoom - titleWidth - HermesSpace.x2;
        // ✓ answers at once only when what it allows shows whole.
        final whole = widthOf(what, detailStyle) <= room;
        final face = Semantics(
          button: true,
          label: '$title. $what',
          excludeSemantics: true,
          child: InkWell(
            key: const ValueKey('work-permission-open'),
            onTap: onOpen,
            customBorder: const StadiumBorder(),
            child: WorkPillSlot(
              height: HermesWorkBand.askHeight,
              child: Padding(
                padding: HermesWorkBand.askPadding.add(
                  EdgeInsetsDirectional.only(end: endPad),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (agent.isNotEmpty) ...[
                      AgentMark(
                        agent: agent,
                        mark: mark,
                        label: asker,
                        size: HermesWorkBand.askMark,
                      ),
                      const SizedBox(width: HermesSpace.x2),
                    ],
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: titleCap),
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: titleStyle,
                      ),
                    ),
                    const SizedBox(width: HermesSpace.x2),
                    Flexible(
                      child: Text(
                        what,
                        key: const ValueKey('work-strip-detail'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: detailStyle,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        return Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: box.maxWidth),
            child: Material(
              type: MaterialType.transparency,
              child: Stack(
                children: [
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: HermesWorkBand.pillGap,
                    height: HermesWorkBand.askHeight,
                    child: KeyedSubtree(
                      key: const ValueKey('work-permission-face'),
                      child: DecoratedBox(
                        key: faceKey,
                        decoration: ShapeDecoration(
                          color: Color.alphaBlend(
                            tone.withValues(alpha: 0.12),
                            colors.surface,
                          ),
                          shape: StadiumBorder(
                            side: BorderSide(
                              color: tone.withValues(alpha: 0.6),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(child: face),
                      if (mayDeny)
                        _RoundAction(
                          key: const ValueKey('work-permission-deny'),
                          // Drawn next to ✓, as the mock pairs them.
                          hug: mayAllow,
                          icon: HIcons.close_rounded,
                          tooltip: t.deny,
                          onPressed: answering
                              ? null
                              : () => onAnswer(AgentApprovalChoice.deny),
                        ),
                      if (mayAllow)
                        _RoundAction(
                          key: const ValueKey('work-permission-allow'),
                          icon: HIcons.check_rounded,
                          tooltip: t.allowOnce,
                          filled: true,
                          onPressed: answering
                              ? null
                              : subject.direct && whole
                              ? () => onAnswer(AgentApprovalChoice.once)
                              : onOpen,
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// ✕ or ✓ inside the pill: drawn small, touched at 48 dp.
class _RoundAction extends StatelessWidget {
  const _RoundAction({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.filled = false,
    this.hug = false,
    super.key,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool filled;

  /// Drawn at the end of its target, next to the button after it.
  final bool hug;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final tone = colors.warning;
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        excludeSemantics: true,
        child: InkResponse(
          onTap: onPressed,
          radius: HermesSpace.tap / 2,
          child: SizedBox(
            width: HermesSpace.tap,
            child: WorkPillSlot(
              height: HermesWorkBand.askHeight,
              drawn: HermesWorkBand.stripButton,
              child: Container(
                margin: hug
                    ? const EdgeInsetsDirectional.only(
                        start:
                            HermesSpace.tap -
                            HermesWorkBand.stripButton -
                            HermesWorkBand.askButtonGap,
                        end: HermesWorkBand.askButtonGap,
                      )
                    : null,
                width: HermesWorkBand.stripButton,
                height: HermesWorkBand.stripButton,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: filled
                      ? colors.success
                      : Color.alphaBlend(
                          tone.withValues(alpha: 0.08),
                          colors.background,
                        ),
                  border: filled
                      ? null
                      : Border.all(color: tone.withValues(alpha: 0.6)),
                ),
                child: Icon(
                  icon,
                  size: HermesWorkBand.pillGlyph,
                  color: filled
                      ? colors.background
                      : onPressed == null
                      ? colors.textSecondary
                      : colors.textPrimary,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// What a permission opens in its pill's place, framed by its sheet
/// (`showWorkPillSheet(framed: true)`): the grip of the chat's pill sheets
/// (v30, as «Agentes»), then [card], scrolling when it is long.
class WorkPermissionSheetBody extends StatelessWidget {
  const WorkPermissionSheetBody({required this.card, super.key});

  final Widget card;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: HermesSpace.x2),
          child: ExcludeSemantics(
            child: Container(
              key: const ValueKey('work-permission-handle'),
              width: PillMorphSurface.handleSize.width,
              height: PillMorphSurface.handleSize.height,
              decoration: BoxDecoration(
                color: colors.textSecondary.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(
                  PillMorphSurface.handleSize.height / 2,
                ),
              ),
            ),
          ),
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(HermesSpace.x2),
            child: card,
          ),
        ),
      ],
    );
  }
}
