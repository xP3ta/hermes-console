import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../design/hicons.dart';
import '../../models/activity_snapshot.dart' show maskedGoalLine;
import '../../models/subagent_activity.dart';
import '../../screens/subagent_detail_screen.dart'
    show subagentElapsed, subagentHumanStatus, subagentIsLive;
import '../../theme/app_theme.dart';
import '../../theme/hermes_tokens.dart';
import '../activity_pill.dart' show ActivityTicker, formatTurnElapsed;
import 'delegated_child_cards.dart'
    show delegatedChildState, delegatedChildStatusLine;
import 'delegated_icons.dart' show DelegatedIconState;

// L9 · la tarjeta de subagente de T3 en el turno del chat de un perfil
// (el propietario, 04-dic: se añade lo de T3 sin quitar nada). Lo que T3 pinta en el
// Fold (vídeo del 04-dic 17:43): una tarjeta con borde y sin relleno; arriba
// el punto de estado, el título en negrita, «· Completed» en su color y, a la
// derecha, el tiempo y «›»; debajo el modelo y una línea de resultado.
//
// En vivo, bajo la línea «Trabajando»; al terminar, dentro del pliegue
// «Trabajó ›» (como T3). La píldora de abajo sigue igual.

/// Una tarjeta por subagente del turno en vivo, bajo la línea «Trabajando».
class TurnSubagentCards extends StatelessWidget {
  const TurnSubagentCards({
    required this.subagents,
    required this.clock,
    this.onOpen,
    this.ticking = true,
    super.key,
  });

  final List<SubagentActivity> subagents;
  final DateTime Function() clock;

  /// False in a finished turn: the times stay as they were.
  final bool ticking;

  /// Abre el subagente como lo abre su fila en la hoja «Agentes».
  final void Function(SubagentActivity activity)? onOpen;

  @override
  Widget build(BuildContext context) {
    if (subagents.isEmpty) return const SizedBox.shrink();
    return ActivityTicker(
      active: ticking && subagents.any(subagentIsLive),
      clock: clock,
      builder: (context, now) => Column(
        key: const ValueKey('turn-subagent-cards'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (index, activity) in subagents.indexed)
            TurnSubagentCard(
              key: ValueKey('turn-subagent-card-${activity.key.stableId}'),
              activity: activity,
              ordinal: index + 1,
              now: now,
              onTap: onOpen == null ? null : () => onOpen!(activity),
            ),
        ],
      ),
    );
  }
}

/// Un subagente como lo pinta T3: punto, título · estado, tiempo ›, modelo
/// y su línea (lo que hace ahora o lo que devolvió).
class TurnSubagentCard extends StatelessWidget {
  const TurnSubagentCard({
    required this.activity,
    required this.ordinal,
    required this.now,
    this.onTap,
    super.key,
  });

  final SubagentActivity activity;
  final int ordinal;
  final DateTime now;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final state = delegatedChildState(activity);
    final tone = switch (state) {
      DelegatedIconState.done => colors.success,
      DelegatedIconState.failed => colors.error,
      DelegatedIconState.unknown => colors.textTertiary,
      DelegatedIconState.running => colors.accent,
    };
    final title =
        maskedGoalLine(activity.goalPreview, max: 90) ??
        '${s.subagentUiRowTitle} $ordinal';
    final status = subagentIsLive(activity)
        ? s.subagentPillWorking
        : subagentHumanStatus(s, activity).label;
    final elapsed = subagentElapsed(activity, now);
    final clock = elapsed == null ? null : formatTurnElapsed(elapsed);
    final model = activity.details.model?.trim();
    // Trabajando: la herramienta en la mano, si la hay (nunca «sin datos»).
    // Terminado: lo que devolvió. Fallido: su error público.
    final line = switch (state) {
      DelegatedIconState.running =>
        (activity.details.activeToolName?.trim().isNotEmpty ?? false)
            ? delegatedChildStatusLine(s, activity)
            : null,
      DelegatedIconState.done => maskedGoalLine(
        activity.resultPreview,
        max: 120,
      ),
      DelegatedIconState.failed => maskedGoalLine(
        activity.details.summaryPreview ?? activity.details.detailPreview,
        max: 120,
      ),
      DelegatedIconState.unknown => null,
    };
    final quiet = HermesType.support.copyWith(color: colors.textSecondary);
    final indent = HermesSpace.x2 + HermesSpace.x2;
    final radius = BorderRadius.circular(HermesRadius.control);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: HermesSpace.x1),
      child: Semantics(
        container: true,
        button: onTap != null,
        label: [
          '$title, $status',
          ?clock,
          if (model != null && model.isNotEmpty) model,
          ?line,
        ].join(', '),
        excludeSemantics: true,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            borderRadius: radius,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: radius,
                border: Border.all(color: colors.divider),
              ),
              // 48 dp only when it opens something: a card nobody can tap
              // keeps its natural height (rule 5: never inflate the drawing).
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: onTap == null ? 0 : HermesSpace.tap,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: HermesSpace.x3,
                    vertical: HermesSpace.x2,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          SizedBox.square(
                            dimension: HermesSpace.x2,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: tone,
                                shape: BoxShape.circle,
                              ),
                            ),
                          ),
                          const SizedBox(width: HermesSpace.x2),
                          // The title gives way first; the state is read
                          // whole, and only cut when it alone does not fit
                          // (360 dp, large text).
                          Expanded(
                            child: LayoutBuilder(
                              builder: (context, box) => Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: HermesType.value.copyWith(
                                        fontWeight: FontWeight.w600,
                                        color: colors.textPrimary,
                                      ),
                                    ),
                                  ),
                                  ConstrainedBox(
                                    constraints: BoxConstraints(
                                      maxWidth: box.maxWidth,
                                    ),
                                    child: Text(
                                      ' · $status',
                                      key: const ValueKey(
                                        'turn-subagent-card-status',
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: HermesType.value.copyWith(
                                        color: tone,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          if (clock != null) ...[
                            const SizedBox(width: HermesSpace.x2),
                            Text(clock, style: quiet),
                          ],
                          if (onTap != null)
                            Icon(
                              HIcons.chevron_right_rounded,
                              size: HermesSpace.x4,
                              color: colors.textSecondary,
                            ),
                        ],
                      ),
                      if (model != null && model.isNotEmpty)
                        Padding(
                          padding: EdgeInsetsDirectional.only(start: indent),
                          child: Text(
                            model,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: quiet,
                          ),
                        ),
                      if (line != null)
                        Padding(
                          padding: EdgeInsetsDirectional.only(start: indent),
                          child: Text(
                            line,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: state == DelegatedIconState.failed
                                ? quiet.copyWith(color: colors.error)
                                : quiet,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
