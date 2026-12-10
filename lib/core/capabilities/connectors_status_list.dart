// «Conectores» as the approved mock draws it (aprobado/v2/02-conectores.png):
// one list grouped by what the owner has to do: «NECESITAN ATENCIÓN»
// (expired or failing), «CONECTADOS» and «DISPONIBLES» (to connect, or
// turned off). Each app is one line: its bare logo, its name, a dot and a
// short word in the state's colour at the right, and then ONE kind of
// button (an accent outline: Reconectar, Conectar, Activar…) or the
// chevron when the row opens a page. No section of coding agents (owner,
// 29 nov). The cards are still Desktop's ([deriveCards]); only the grouping
// and the row are this screen's.
library;

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../design/hicons.dart';
import '../design/tokens.dart' show HermesSpace, HermesType;
import '../theme/app_theme.dart';
import 'connector_logo.dart';
import 'connectors_directory.dart' show connectorStateColor, connectorVerbText;
import 'connectors_model.dart';

/// The groups of the list, in the order they are shown.
enum ConnectorStatusGroup { attention, connected, available }

/// The chips over the list: «Todos», «Conectados», «En este equipo».
enum ConnectorChipFilter { all, connected, local }

ConnectorStatusGroup connectorStatusGroupOf(ConnectorCard card) =>
    switch (card.state) {
      ConnectorState.broken ||
      ConnectorState.expired => ConnectorStatusGroup.attention,
      ConnectorState.connected ||
      ConnectorState.connecting ||
      ConnectorState.unknown => ConnectorStatusGroup.connected,
      ConnectorState.available ||
      ConnectorState.off => ConnectorStatusGroup.available,
    };

/// «Conectados» keeps the ones that need attention (they are connected,
/// and failing); «En este equipo» is what runs on the server itself (its
/// `gh`/`glab`).
bool connectorChipMatches(ConnectorChipFilter filter, ConnectorCard card) =>
    switch (filter) {
      ConnectorChipFilter.all => true,
      ConnectorChipFilter.connected =>
        connectorStatusGroupOf(card) != ConnectorStatusGroup.available,
      ConnectorChipFilter.local => card.residency == ConnectorResidency.local,
    };

const Map<ConnectorState, int> _rank = {
  ConnectorState.broken: 0,
  ConnectorState.expired: 1,
  ConnectorState.connected: 2,
  ConnectorState.connecting: 3,
  ConnectorState.unknown: 4,
  ConnectorState.available: 5,
  ConnectorState.off: 6,
};

/// [cards] in their groups (only the groups with cards), each sorted by
/// state and then by name.
List<(ConnectorStatusGroup, List<ConnectorCard>)> groupConnectorsByStatus(
  Iterable<ConnectorCard> cards,
) {
  final buckets = <ConnectorStatusGroup, List<ConnectorCard>>{};
  for (final card in cards) {
    buckets.putIfAbsent(connectorStatusGroupOf(card), () => []).add(card);
  }
  int order(ConnectorCard a, ConnectorCard b) {
    final rank = _rank[a.state]! - _rank[b.state]!;
    return rank != 0
        ? rank
        : a.name.toLowerCase().compareTo(b.name.toLowerCase());
  }

  return [
    for (final group in ConnectorStatusGroup.values)
      if (buckets[group] case final list? when list.isNotEmpty)
        (group, list..sort(order)),
  ];
}

String connectorStatusGroupTitle(Strings s, ConnectorStatusGroup group) =>
    switch (group) {
      ConnectorStatusGroup.attention => s.conV2GroupAttention,
      ConnectorStatusGroup.connected => s.connSegConnected,
      ConnectorStatusGroup.available => s.connSegAvailable,
    };

String connectorChipLabel(Strings s, ConnectorChipFilter filter) =>
    switch (filter) {
      ConnectorChipFilter.all => s.connSegAll,
      ConnectorChipFilter.connected => s.connSegConnected,
      ConnectorChipFilter.local => s.conV2ChipLocal,
    };

/// The short word at the right of a row, or null for an app that is only
/// available (its «Conectar» says it). The server's signed-in `gh` says
/// whose it is: «ana · servidor».
String? connectorStatusWord(Strings s, ConnectorCard card) {
  final forge = card.forge;
  if (card.residency == ConnectorResidency.local &&
      forge != null &&
      forge.signedIn) {
    final user = forge.user;
    return user == null || user.isEmpty
        ? s.connStateConnected
        : s.conV2OnServer(user);
  }
  return switch (card.state) {
    ConnectorState.expired => s.conV2StateExpired,
    ConnectorState.broken => s.connStateServerError,
    ConnectorState.connected => s.connStateConnected,
    ConnectorState.connecting => s.connStateConnecting,
    ConnectorState.unknown => s.connStateConnectionUnknown,
    ConnectorState.off =>
      card.offByOrg ? s.connStateOffByYourOrganisation : s.connStateServerOff,
    ConnectorState.available => null,
  };
}

/// The button's word: the mock's short ones where it has them.
String connectorButtonText(Strings s, ConnectorVerb verb) => switch (verb) {
  ConnectorVerb.reconnect => s.conV2VerbReconnect,
  ConnectorVerb.turnBackOn => s.conV2VerbTurnOn,
  _ => connectorVerbText(s, verb),
};

/// The one button style of the list: an outline in the accent; [neutral]
/// for the one that undoes («Desconectar»). The label takes the family of
/// the theme's text (a bare [HermesType] style has none: the platform's
/// font on a device, boxes in a test).
ButtonStyle connectorButtonStyle(BuildContext context, {bool neutral = false}) {
  final theme = Theme.of(context);
  final colors = theme.hermes;
  final base = (theme.textTheme.labelLarge ?? const TextStyle()).merge(
    HermesType.value,
  );
  return OutlinedButton.styleFrom(
    foregroundColor: neutral ? colors.textPrimary : colors.accentText,
    side: BorderSide(
      color: neutral ? colors.divider : colors.accent.withValues(alpha: 0.55),
    ),
    shape: const StadiumBorder(),
    minimumSize: const Size(0, 34),
    padding: const EdgeInsets.symmetric(horizontal: HermesSpace.rowH),
    tapTargetSize: MaterialTapTargetSize.padded,
    textStyle: base.copyWith(fontWeight: FontWeight.w600),
  );
}

/// One line of «Conectores» and of a forge's account: the mark, the name
/// (bold), a dot and a short word in [tone] at the right, then [trailing]
/// (the button or the chevron). The word takes what it needs, up to 60 % of
/// what is left beside the mark and the button; the name has the rest and
/// ends in an ellipsis first.
class ConnectorStatusLine extends StatelessWidget {
  const ConnectorStatusLine({
    required this.leading,
    required this.title,
    required this.tone,
    this.word,
    this.wordKey,
    this.dotKey,
    this.note,
    this.titleSemantics,
    this.trailing,
    super.key,
  });

  final Widget leading;
  final String title;
  final String? titleSemantics;
  final Color tone;
  final String? word;
  final Key? wordKey;
  final Key? dotKey;

  /// A line under the name (why it cannot connect).
  final String? note;
  final Widget? trailing;

  static const double dot = 6;
  static const double dotGap = HermesSpace.x1 + 2;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final word = this.word;
    final note = this.note;
    final wordStyle = HermesType.value.copyWith(color: tone);
    final name = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          semanticsLabel: titleSemantics,
          style: HermesType.body.copyWith(
            color: colors.textPrimary,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (note != null && note.isNotEmpty)
          Text(
            note,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: HermesType.support.copyWith(color: colors.textSecondary),
          ),
      ],
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: HermesSpace.rowMin),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: HermesSpace.rowH,
          vertical: HermesSpace.x1,
        ),
        child: Row(
          children: [
            leading,
            const SizedBox(width: HermesSpace.x3),
            Expanded(
              child: word == null
                  ? name
                  : LayoutBuilder(
                      builder: (context, area) {
                        final painter = TextPainter(
                          text: TextSpan(
                            text: word,
                            style: DefaultTextStyle.of(
                              context,
                            ).style.merge(wordStyle),
                          ),
                          textDirection: Directionality.of(context),
                          textScaler: MediaQuery.textScalerOf(context),
                          maxLines: 1,
                        )..layout();
                        final needed =
                            painter.width.ceilToDouble() + dot + dotGap + 1;
                        painter.dispose();
                        final room = area.maxWidth - HermesSpace.x2;
                        final width = needed < room * 0.6 ? needed : room * 0.6;
                        return Row(
                          children: [
                            Expanded(child: name),
                            const SizedBox(width: HermesSpace.x2),
                            SizedBox(
                              width: width,
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.end,
                                children: [
                                  Container(
                                    key: dotKey,
                                    width: dot,
                                    height: dot,
                                    decoration: BoxDecoration(
                                      color: tone,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: dotGap),
                                  Flexible(
                                    child: Text(
                                      word,
                                      key: wordKey,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: wordStyle,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        );
                      },
                    ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: HermesSpace.x2),
              trailing!,
            ],
          ],
        ),
      ),
    );
  }
}

/// One app of «Conectores» in one line.
class ConnectorStatusRow extends StatelessWidget {
  const ConnectorStatusRow({
    required this.card,
    required this.onOpen,
    this.cardKey,
    this.onVerb,
    this.busy = false,
    this.note,
    super.key,
  });

  final ConnectorCard card;

  /// Opens the app's page; null when it has none (then no chevron).
  final VoidCallback? onOpen;

  /// The key of the tappable row (tests and deep links).
  final Key? cardKey;

  /// Runs the card's verb; null hides the button (read-only, or no verb).
  final VoidCallback? onVerb;
  final bool busy;

  /// Why it cannot connect (a forge whose CLI is missing), under the name.
  final String? note;

  static const double logo = 24;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final verb = card.verb;
    return InkWell(
      key: cardKey,
      onTap: onOpen,
      child: ConnectorStatusLine(
        leading: ConnectorLogo(
          name: card.slug,
          title: card.name,
          managed: card.residency == ConnectorResidency.hosted,
          size: logo,
        ),
        title: card.name,
        titleSemantics: s.connOpen(card.name),
        note: note,
        word: connectorStatusWord(s, card),
        wordKey: ValueKey('conn-state-${card.slug}'),
        dotKey: ValueKey('conn-dot-${card.state.name}'),
        tone: connectorStateColor(colors, card.state),
        trailing: verb != null && onVerb != null
            ? OutlinedButton(
                key: ValueKey('conn-verb-${card.slug}'),
                style: connectorButtonStyle(context),
                onPressed: busy ? null : onVerb,
                child: Text(
                  connectorButtonText(s, verb),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              )
            : onOpen != null
            ? Icon(
                HIcons.chevron_right_rounded,
                size: 18,
                color: colors.textTertiary,
              )
            : null,
      ),
    );
  }
}
