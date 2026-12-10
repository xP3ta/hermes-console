// The look of «Conectores», copied from Hermes Desktop
// (`app/capabilities/connectors/connectors-directory.tsx` and
// `connector-row-card.tsx`) with the app's theme: a group heading with its
// count, the segmented filter with counts, and one card per app: logo, name,
// kind word, catalog mark, account, twin pill, the description or the
// reason on the second line, and a lane with the state (dot and word), the
// server's switch and the verb.
library;

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../design/hicons.dart';
import '../design/tokens.dart' show HermesRadius, HermesSpace, HermesType;
import '../theme/app_theme.dart';
import '../theme/connectors_tokens.dart';
import '../widgets/hermes_row_switch.dart';
import 'connector_logo.dart';
import 'connectors_model.dart';

String connectorStateText(Strings s, ConnectorStateWord word) => switch (word) {
  ConnectorStateWord.accessExpired => s.connStateAccessExpired,
  ConnectorStateWord.available => s.connStateAvailable,
  ConnectorStateWord.connected => s.connStateConnected,
  ConnectorStateWord.connecting => s.connStateConnecting,
  ConnectorStateWord.connectionUnknown => s.connStateConnectionUnknown,
  ConnectorStateWord.couldNotConnect => s.connStateCouldNotConnect,
  ConnectorStateWord.offByYourOrganisation => s.connStateOffByYourOrganisation,
  ConnectorStateWord.offForYou => s.connStateOffForYou,
  ConnectorStateWord.serverConnecting => s.connStateServerConnecting,
  ConnectorStateWord.serverError => s.connStateServerError,
  ConnectorStateWord.serverNeedsAuth => s.connStateServerNeedsAuth,
  ConnectorStateWord.serverOff => s.connStateServerOff,
  ConnectorStateWord.serverOn => s.connStateServerOn,
  ConnectorStateWord.serverOnUnused => s.connStateServerOnUnused,
};

String connectorVerbText(Strings s, ConnectorVerb verb) => switch (verb) {
  ConnectorVerb.authenticate => s.connVerbAuthenticate,
  ConnectorVerb.connect => s.connVerbConnect,
  ConnectorVerb.install => s.connVerbInstall,
  ConnectorVerb.openLogs => s.connVerbOpenLogs,
  ConnectorVerb.reconnect => s.connVerbReconnect,
  ConnectorVerb.stopWaiting => s.connVerbStopWaiting,
  ConnectorVerb.tryAgain => s.connVerbTryAgain,
  ConnectorVerb.turnBackOn => s.connVerbTurnBackOn,
};

String connectorReasonText(Strings s, ConnectorReason reason) =>
    reason.text ??
    switch (reason.key) {
      ConnectorReasonKey.finishSignIn => s.connReasonFinishSignIn,
      ConnectorReasonKey.reconnect => s.connReasonReconnect,
      ConnectorReasonKey.serverError => s.connReasonServerError,
      ConnectorReasonKey.serverNeedsAuth => s.connReasonServerNeedsAuth,
    };

String connectorFactText(Strings s, ConnectorFact fact) => switch (fact.key) {
  ConnectorFactKey.tools => s.connFactTools(fact.count),
  ConnectorFactKey.toolsOff => s.connFactToolsOff(fact.count),
  ConnectorFactKey.toolsOn => s.connFactToolsOn(fact.count),
  ConnectorFactKey.toolsSomeOn => s.connFactToolsSomeOn(
    fact.count,
    fact.on ?? 0,
  ),
};

String connectorKindText(Strings s, ConnectorCard card) =>
    switch (connectorKindOf(card)) {
      ConnectorKind.managed => s.connKindManaged,
      ConnectorKind.forge => s.connKindForge,
      ConnectorKind.plugin => s.connKindPlugin(card.plugin ?? ''),
      ConnectorKind.catalog => s.connKindCatalog,
      ConnectorKind.custom => s.connKindCustom,
    };

String connectorSegmentLabel(Strings s, ConnectorSegmentId id) => switch (id) {
  ConnectorSegmentId.all => s.connSegAll,
  ConnectorSegmentId.connected => s.connSegConnected,
  ConnectorSegmentId.local => s.connResidencyLocal,
  ConnectorSegmentId.available => s.connSegAvailable,
  ConnectorSegmentId.off => s.connSegOff,
};

String connectorGroupTitle(Strings s, ConnectorGroupId id) => switch (id) {
  ConnectorGroupId.connected => s.connSegConnected,
  ConnectorGroupId.local => s.connResidencyLocal,
  ConnectorGroupId.available => s.connSegAvailable,
  ConnectorGroupId.off => s.connSegOff,
};

/// The state the lane says: a local server with a tools fact says the fact;
/// the server's signed-in forge says its account.
String connectorStateLabel(Strings s, ConnectorCard card) {
  final forge = card.forge;
  if (card.residency == ConnectorResidency.local &&
      forge != null &&
      forge.signedIn) {
    final user = forge.user;
    return user == null || user.isEmpty
        ? s.connStateConnected
        : s.connConnectedAs(user);
  }
  final fact = card.fact;
  if (card.residency == ConnectorResidency.local && fact != null) {
    return connectorFactText(s, fact);
  }
  return connectorStateText(s, card.stateWord);
}

Color connectorStateColor(HermesThemeColors colors, ConnectorState state) =>
    switch (state) {
      ConnectorState.broken => colors.error,
      ConnectorState.connected => colors.success,
      ConnectorState.connecting => colors.warning,
      ConnectorState.expired => colors.warning,
      ConnectorState.available ||
      ConnectorState.off ||
      ConnectorState.unknown => colors.textTertiary,
    };

/// The heading of a group (`catalog-section-heading`): its name, its count,
/// and Desktop's note under «Conectados» and «Desactivados».
class ConnectorGroupHeading extends StatelessWidget {
  const ConnectorGroupHeading({required this.group, super.key});

  final ConnectorGroup group;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final note = switch (group.id) {
      ConnectorGroupId.connected when showsAttentionFirst(group) =>
        s.connGroupConnectedNote,
      ConnectorGroupId.off => s.connGroupOffNote,
      _ => null,
    };
    return Padding(
      key: ValueKey('conn-group-${group.id.name}'),
      padding: HermesConnectors.groupHeading,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text.rich(
              TextSpan(
                text: connectorGroupTitle(s, group.id),
                children: [
                  TextSpan(
                    text: '  ${group.cards.length}',
                    style: TextStyle(
                      color: colors.textTertiary,
                      fontWeight: FontWeight.w400,
                    ),
                  ),
                ],
              ),
              style: HermesType.body.copyWith(
                color: colors.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (note != null)
            Text(
              note,
              style: HermesType.support.copyWith(color: colors.textSecondary),
            ),
        ],
      ),
    );
  }
}

/// Desktop `ConnectorRowCard`.
class ConnectorRowCard extends StatelessWidget {
  const ConnectorRowCard({
    required this.card,
    required this.onOpen,
    this.cardKey,
    this.description,
    this.reason,
    this.onVerb,
    this.busy = false,
    this.serverOn,
    this.onServerToggle,
    this.switchKey,
    this.switchEnabled = true,
    super.key,
  });

  final ConnectorCard card;
  final VoidCallback? onOpen;
  final bool switchEnabled;

  /// The key of the tappable card (tests and deep links).
  final Key? cardKey;

  /// Overrides the card's description (a server's safe target).
  final String? description;

  /// Overrides the reason line (a forge whose CLI is missing).
  final String? reason;
  final VoidCallback? onVerb;
  final bool busy;

  /// The server's switch, for an installed local server.
  final bool? serverOn;
  final ValueChanged<bool>? onServerToggle;
  final Key? switchKey;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final twin = twinPillOf(card);
    final reasonText =
        reason ??
        (card.reason == null ? null : connectorReasonText(s, card.reason!));
    final secondLine = reasonText ?? description ?? card.description;
    final reasonColor = switch (card.state) {
      ConnectorState.broken => colors.error,
      ConnectorState.expired => colors.warning,
      _ => colors.textSecondary,
    };
    final account = card.residency == ConnectorResidency.hosted
        ? card.ways.hosted?.accountLabel
        : null;
    return Material(
      color: colors.surfaceVariant.withValues(alpha: 0.35),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(HermesConnectors.cardRadius),
        side: BorderSide(color: colors.divider.withValues(alpha: 0.7)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: cardKey,
        onTap: onOpen,
        child: Padding(
          padding: HermesConnectors.cardPadding,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              ConnectorLogo(
                name: card.slug,
                title: card.name,
                managed: card.residency == ConnectorResidency.hosted,
              ),
              const SizedBox(width: HermesConnectors.cardGap),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: HermesSpace.x2 - 2,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          card.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          semanticsLabel: s.connOpen(card.name),
                          style: HermesType.body.copyWith(
                            color: colors.textPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          connectorKindText(s, card),
                          style: HermesType.support.copyWith(
                            color: colors.textTertiary,
                          ),
                        ),
                        if (showsCatalogMark(card))
                          Tooltip(
                            message: s.connInCatalog,
                            child: Icon(
                              HIcons.verified_outlined,
                              size: 12,
                              semanticLabel: s.connInCatalog,
                              color: colors.textTertiary,
                            ),
                          ),
                        if (account != null && account.isNotEmpty)
                          Text(
                            account,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: HermesType.support.copyWith(
                              color: colors.textSecondary,
                            ),
                          ),
                        if (twin != null)
                          Container(
                            key: ValueKey('conn-twin-${card.slug}'),
                            padding: HermesConnectors.badgePadding,
                            decoration: BoxDecoration(
                              color: colors.surfaceVariant,
                              borderRadius: BorderRadius.circular(
                                HermesRadius.chip,
                              ),
                            ),
                            child: Text(
                              twin == ConnectorTwin.hostedTwin
                                  ? s.connHostedTwin
                                  : s.connAlsoLocal,
                              style: HermesType.support.copyWith(
                                color: colors.textSecondary,
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (secondLine != null && secondLine.isNotEmpty)
                      Padding(
                        padding: HermesConnectors.secondLine,
                        child: Text(
                          secondLine,
                          maxLines: reasonText != null ? 1 : 2,
                          overflow: TextOverflow.ellipsis,
                          style: HermesType.support.copyWith(
                            color: reasonText != null
                                ? reasonColor
                                : colors.textSecondary,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: HermesSpace.x2),
              _Lane(
                card: card,
                busy: busy,
                onVerb: onVerb,
                serverOn: serverOn,
                onServerToggle: onServerToggle,
                switchKey: switchKey,
                switchEnabled: switchEnabled,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Lane extends StatelessWidget {
  const _Lane({
    required this.card,
    required this.busy,
    this.onVerb,
    this.serverOn,
    this.onServerToggle,
    this.switchKey,
    this.switchEnabled = true,
  });

  final ConnectorCard card;
  final bool busy;
  final bool switchEnabled;
  final VoidCallback? onVerb;
  final bool? serverOn;
  final ValueChanged<bool>? onServerToggle;
  final Key? switchKey;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final verb = card.verb;
    final withDot = card.state != ConnectorState.available;
    final fact =
        card.residency == ConnectorResidency.hosted && card.fact != null
        ? connectorFactText(s, card.fact!)
        : null;
    final on = serverOn;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: HermesConnectors.lane),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (withDot) ...[
                Container(
                  key: ValueKey('conn-dot-${card.state.name}'),
                  width: HermesConnectors.dot,
                  height: HermesConnectors.dot,
                  decoration: BoxDecoration(
                    color: connectorStateColor(colors, card.state),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: HermesConnectors.dotGap),
              ],
              Flexible(
                child: Text(
                  connectorStateLabel(s, card),
                  key: ValueKey('conn-state-${card.slug}'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: HermesType.support.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
          if (on != null && onServerToggle != null)
            HermesRowSwitch(
              switchKey: switchKey ?? ValueKey('conn-switch-${card.slug}'),
              label: on
                  ? s.connTurnServerOff(card.name)
                  : s.connTurnServerOn(card.name),
              value: on,
              enabled: switchEnabled,
              onChanged: onServerToggle!,
            ),
          if (verb != null && onVerb != null)
            TextButton(
              key: ValueKey('conn-verb-${card.slug}'),
              style: TextButton.styleFrom(
                minimumSize: const Size(HermesSpace.tap, HermesSpace.tap),
                padding: HermesConnectors.verbPadding,
                foregroundColor: colors.accentText,
              ),
              onPressed: busy ? null : onVerb,
              child: Text(
                connectorVerbText(s, verb),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          if (verb == null && fact != null)
            Text(
              fact,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: HermesType.support.copyWith(color: colors.textTertiary),
            ),
        ],
      ),
    );
  }
}
