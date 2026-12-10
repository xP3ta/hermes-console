// The pieces of a thread's box (mock v2/01-compositor-steer, v8-1, v8-2):
// the recipient's mark inside the box (with a chevron when there is someone
// else to write to), its anchored list, and the «En cola» strip over the box.
library;

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/modal.dart' show HermesScrim, showHermesSurface;
import '../../../design/tokens.dart' show HermesRadius, HermesSpace, HermesType;
import '../../../theme/app_theme.dart';
import '../../../widgets/mission_profile_avatar.dart';
import '../../console_agents_work_models.dart';
import 'work_widgets.dart' show AgentMark;

/// The mark of whoever a message goes to: an agent's official mark, or the
/// bot's own face.
class WorkRecipientMark extends StatelessWidget {
  const WorkRecipientMark({
    required this.agent,
    required this.botProfile,
    required this.label,
    required this.connectionId,
    this.size = 18,
    super.key,
  });

  /// The agent, or null for the bot ([botProfile]).
  final WorkAgent? agent;
  final String? botProfile;
  final String label;
  final String connectionId;
  final double size;

  @override
  Widget build(BuildContext context) {
    final agent = this.agent;
    if (agent != null) {
      return AgentMark(
        agent: agent.agent,
        mark: agent.mark,
        label: label,
        size: size,
      );
    }
    return MissionProfileAvatar(
      profileName: botProfile ?? '',
      hasAvatar: false,
      cache: null,
      connectionId: connectionId,
      size: size,
    );
  }
}

/// The recipient inside the box, after «+»: its mark, and a chevron when
/// [onPick] lets the owner choose someone else. A 48 dp target around a
/// 32 dp pill.
class WorkRecipientChip extends StatelessWidget {
  const WorkRecipientChip({
    required this.mark,
    required this.name,
    required this.onPick,
    this.anchorKey,
    super.key,
  });

  final Widget mark;
  final String name;
  final VoidCallback? onPick;
  final GlobalKey? anchorKey;

  /// Height of the pill drawn inside the 48 dp target.
  static const double pillHeight = 32;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final s = Strings.of(context);
    final pick = onPick;
    final pill = Container(
      key: anchorKey,
      height: pillHeight,
      padding: EdgeInsetsDirectional.only(
        start: HermesSpace.x2,
        end: pick == null ? HermesSpace.x2 : HermesSpace.x1,
      ),
      decoration: BoxDecoration(
        color: colors.surfaceVariant,
        borderRadius: BorderRadius.circular(HermesRadius.tag),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ExcludeSemantics(child: mark),
          if (pick != null) ...[
            const SizedBox(width: 2),
            Icon(
              HIcons.expand_more_rounded,
              key: const ValueKey('work-recipient-chevron'),
              size: 16,
              color: colors.textSecondary,
            ),
          ],
        ],
      ),
    );
    return Semantics(
      button: pick != null,
      label: s.hilCmpRecipient(name),
      excludeSemantics: true,
      child: InkResponse(
        onTap: pick,
        radius: HermesSpace.tap / 2,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: HermesSpace.tap,
            minHeight: HermesSpace.tap,
          ),
          child: Center(widthFactor: 1, child: pill),
        ),
      ),
    );
  }
}

/// One row of [showWorkTargetList].
class WorkTargetRow<T> {
  const WorkTargetRow({
    required this.value,
    required this.key,
    required this.mark,
    required this.name,
    required this.subtitle,
  });

  final T value;
  final Key key;
  final Widget mark;
  final String name;
  final String subtitle;
}

/// The list of whom the box can write to, as a popover over the chip
/// (mock v8-2 A): each one's mark, name and what it does, a check on the one
/// chosen.
Future<T?> showWorkTargetList<T>({
  required BuildContext context,
  required GlobalKey anchorKey,
  required List<WorkTargetRow<T>> rows,
  required T? selected,
}) => showHermesSurface<T>(
  context: context,
  surfaceKey: const ValueKey('work-targets'),
  anchorKey: anchorKey,
  maxWidth: 260,
  scrim: HermesScrim.menu,
  coversPage: false,
  builder: (context) {
    final colors = Theme.of(context).hermes;
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(vertical: HermesSpace.x1),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final row in rows)
            Semantics(
              selected: row.value == selected,
              button: true,
              child: InkWell(
                key: row.key,
                onTap: () => Navigator.of(context).pop(row.value),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: HermesSpace.tap),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: HermesSpace.x4,
                      vertical: HermesSpace.rowV,
                    ),
                    child: Row(
                      children: [
                        ExcludeSemantics(child: row.mark),
                        const SizedBox(width: HermesSpace.x3),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                row.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: HermesType.text.copyWith(
                                  fontWeight: FontWeight.w700,
                                  color: colors.textPrimary,
                                ),
                              ),
                              Text(
                                row.subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: HermesType.caption.copyWith(
                                  color: colors.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (row.value == selected) ...[
                          const SizedBox(width: HermesSpace.x2),
                          Icon(
                            HIcons.check_rounded,
                            size: 18,
                            color: colors.accentText,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  },
);

/// «En cola · the text» over the box: «→ Steer» sends it now as a correction
/// (only when the agent takes one), ✕ drops it.
class WorkQueuedStrip extends StatelessWidget {
  const WorkQueuedStrip({
    required this.text,
    required this.onSteer,
    required this.onRemove,
    super.key,
  });

  final String text;
  final VoidCallback? onSteer;
  final VoidCallback onRemove;

  /// Height of the pill drawn inside the strip's 48 dp row.
  static const double pillHeight = 36;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final steer = onSteer;
    const inset = (HermesSpace.tap - pillHeight) / 2;
    return SizedBox(
      height: HermesSpace.tap,
      child: Stack(
        children: [
          Positioned.fill(
            top: inset,
            bottom: inset,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.surface,
                borderRadius: BorderRadius.circular(HermesRadius.tag),
                border: Border.all(color: colors.divider),
              ),
            ),
          ),
          Row(
            children: [
              const SizedBox(width: HermesSpace.x3),
              Text(
                s.hilCmpQueued,
                style: HermesType.support.copyWith(
                  fontWeight: FontWeight.w700,
                  color: colors.textPrimary,
                ),
              ),
              const SizedBox(width: HermesSpace.x2),
              Expanded(
                child: Text(
                  text,
                  key: const ValueKey('work-queued-text'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: HermesType.support.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
              ),
              if (steer != null)
                Semantics(
                  button: true,
                  label: s.hilCmpSteerNow,
                  excludeSemantics: true,
                  child: InkResponse(
                    key: const ValueKey('work-queued-steer'),
                    onTap: steer,
                    radius: HermesSpace.tap / 2,
                    child: SizedBox(
                      height: HermesSpace.tap,
                      child: Center(
                        widthFactor: 1,
                        child: Container(
                          height: 28,
                          padding: const EdgeInsets.symmetric(
                            horizontal: HermesSpace.x3,
                          ),
                          decoration: BoxDecoration(
                            color: colors.accent.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(
                              HermesRadius.tag,
                            ),
                            border: Border.all(
                              color: colors.accent.withValues(alpha: 0.5),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                HIcons.arrow_forward_rounded,
                                size: 14,
                                color: colors.accentText,
                              ),
                              const SizedBox(width: HermesSpace.x1),
                              Text(
                                s.hilCmpSteer,
                                style: HermesType.support.copyWith(
                                  fontWeight: FontWeight.w700,
                                  color: colors.accentText,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              IconButton(
                key: const ValueKey('work-queued-remove'),
                tooltip: s.hilCmpUnqueue,
                onPressed: onRemove,
                iconSize: 16,
                color: colors.textSecondary,
                style: const ButtonStyle(
                  minimumSize: WidgetStatePropertyAll(
                    Size.square(HermesSpace.tap),
                  ),
                ),
                icon: const Icon(HIcons.close_rounded),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
