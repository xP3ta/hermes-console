// A turn Hermes lost track of (`pending_actions` row of kind `discard`) and
// the way to drop it with `groups.discard`.
//
// Hermes Desktop 0.23.4 `canonical-group-details.tsx` (`CanonicalPendingCard`:
// a Discard button only when the gateway lists `groups.discard`, behind a
// confirmation that warns the work may already have happened); ccode
// `src/hermes/client.ts::roomDiscard` sends the exact attempt (member, task,
// execution generation) as listed.
import 'package:flutter/material.dart';
import 'package:hermes_android/core/design/hicons.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../models/agent_profile.dart';
import '../../../models/hosted_groups.dart';
import '../../../services/tui_gateway_client.dart' show TuiGatewayRpcError;
import '../../../theme/app_theme.dart';
import '../../../theme/hermes_tokens.dart';
import '../../../widgets/hermes_premium_ui.dart' show showHermesConfirmDialog;
import 'room_widgets.dart' show roomSpeakerName;

/// Asks before a discard: it cannot be undone and the turn's side effects
/// may already have happened.
Future<bool> confirmRoomDiscard(BuildContext context) {
  final s = Strings.of(context);
  return showHermesConfirmDialog(
    context: context,
    title: s.roomDiscardTitle,
    message: s.roomDiscardBody,
    confirmLabel: s.roomDiscard,
    cancelLabel: s.roomCancel,
    destructive: true,
  );
}

/// Why Hermes kept a turn the user asked to discard (Desktop
/// `canonical-group-workspace.tsx` `act`: `data.reason`, and the detail an
/// older member gateway puts on `peer_unreachable`).
enum RoomDiscardRefusal { stopPending, peerUnreachable, peerUpdateRequired }

/// The refusal [error] carries, or null for any other failure.
RoomDiscardRefusal? roomDiscardRefusalOf(Object error) {
  if (error is! TuiGatewayRpcError) return null;
  return switch (error.reason) {
    'session_busy' => RoomDiscardRefusal.stopPending,
    'peer_unreachable' => switch (error.data['detail']) {
      final String detail
          when detail.contains(
            'gateway is too old to confirm this turn never started',
          ) =>
        RoomDiscardRefusal.peerUpdateRequired,
      _ => RoomDiscardRefusal.peerUnreachable,
    },
    _ => null,
  };
}

/// The sentence for [refusal], naming the member ([name]).
String roomDiscardRefusalText(
  Strings s,
  RoomDiscardRefusal refusal,
  String name,
) => switch (refusal) {
  RoomDiscardRefusal.stopPending => s.roomDiscardStopPending(name),
  RoomDiscardRefusal.peerUnreachable => s.roomDiscardPeerUnreachable(name),
  RoomDiscardRefusal.peerUpdateRequired => s.roomDiscardPeerUpdateRequired(
    name,
  ),
};

/// «{name} tiene un turno sin terminar» with Discard. [onDiscard] null: the
/// gateway does not list `groups.discard`, so the card only says the turn
/// is pending (never a dead button).
class RoomTaskRecoveryCard extends StatelessWidget {
  final RoomDiscardAction action;
  final HostedGroupMember? member;
  final AgentProfile? profile;
  final bool busy;
  final VoidCallback? onDiscard;

  const RoomTaskRecoveryCard({
    super.key,
    required this.action,
    required this.member,
    this.profile,
    required this.busy,
    required this.onDiscard,
  });

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final name = member == null
        ? s.roomRetryUnknownMember
        : roomSpeakerName(member, null, profile);
    return Container(
      key: ValueKey('room-discard-${action.taskId}'),
      margin: const EdgeInsets.fromLTRB(
        HermesSpace.x3,
        HermesSpace.x2,
        HermesSpace.x3,
        HermesSpace.x1,
      ),
      padding: const EdgeInsets.fromLTRB(
        HermesSpace.x3,
        HermesSpace.x2,
        HermesSpace.x2,
        HermesSpace.x2,
      ),
      decoration: BoxDecoration(
        color: colors.warning.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(HermesRadius.control),
        border: Border.all(color: colors.warning.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          Icon(HIcons.help_outline_rounded, size: 18, color: colors.warning),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              s.roomDiscardPending(name),
              style: TextStyle(
                fontSize: HermesType.supportSize,
                color: colors.textPrimary,
              ),
            ),
          ),
          if (onDiscard != null)
            TextButton(
              key: ValueKey('room-discard-${action.taskId}-action'),
              onPressed: busy ? null : onDiscard,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 40),
                foregroundColor: colors.error,
              ),
              child: Text(s.roomDiscard),
            ),
        ],
      ),
    );
  }
}
