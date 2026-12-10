// SPDX-License-Identifier: MIT
//
// M1: a turn the canonical authority lost when its owner restarted mid-turn
// (admission `unknown`). The authority pauses the session's FIFO behind it
// until a client acknowledges it with `prompt.resolve_unknown`; the lost
// input is never requeued (Hermes 0.23.4 `contracts/canonical.py:72-81`).
// Desktop offers the same acknowledgement as Discard on the lost queue row
// (`apps/desktop/src/app/chat/composer/queue-panel.tsx`, `queueLostNote`,
// `queueLostDiscardTip`). Here: one sticky island with Discard behind a
// confirmation. There is no resend action, by design.
import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../services/session_authority.dart' show CanonicalLostTurn;
import 'hermes_notice.dart';
import 'hermes_premium_ui.dart';
import 'island.dart';

/// The island event for the first of [turns] (the head of the paused FIFO).
/// Without [onDiscard] (a read-only connection) the card only says what
/// happened: no Discard, and no text asking for one.
IslandEvent lostTurnIslandEvent({
  required Strings str,
  required List<CanonicalLostTurn> turns,
  required VoidCallback? onDiscard,
}) {
  final head = turns.first;
  final preview = head.text.trim().split('\n').first;
  return IslandEvent(
    id: 'lost-turn',
    // A new lost turn is said again even after the previous one was
    // dismissed.
    revision: head.admissionId.hashCode,
    key: const ValueKey('chat-lost-turn'),
    tone: IslandTone.warning,
    weight: IslandTone.needsYou.rank + 1,
    sticky: true,
    line: str.rc150LostTurnLine,
    detail: preview.isEmpty
        ? null
        : preview.length > 60
        ? '${preview.substring(0, 60)}…'
        : preview,
    more: onDiscard == null ? null : str.rc150LostTurnMore,
    action: onDiscard == null
        ? null
        : IslandAction(
            key: const ValueKey('chat-lost-turn-discard'),
            label: str.rc150LostTurnDiscard,
            closes: false,
            onPressed: onDiscard,
          ),
  );
}

final Set<String> _discarding = <String>{};

/// Asks first; on confirmation acknowledges [turn] through [discard] and says
/// how it went. A second tap while one is in flight does nothing.
Future<void> confirmAndDiscardLostTurn(
  BuildContext context, {
  required CanonicalLostTurn turn,
  required Future<void> Function(String admissionId) discard,
}) async {
  if (_discarding.contains(turn.admissionId)) return;
  final str = Strings.of(context);
  final confirmed = await showHermesConfirmDialog(
    context: context,
    title: str.rc150LostTurnConfirmTitle,
    message: str.rc150LostTurnConfirmBody,
    confirmLabel: str.rc150LostTurnDiscard,
    cancelLabel: str.commonCancel,
    destructive: true,
  );
  if (!confirmed || !context.mounted) return;
  if (!_discarding.add(turn.admissionId)) return;
  final notice = HermesNotice.of(context);
  var ok = false;
  try {
    await discard(turn.admissionId);
    ok = true;
  } catch (_) {
    ok = false;
  } finally {
    _discarding.remove(turn.admissionId);
  }
  notice.showSnackBar(
    SnackBar(
      content: Text(
        ok ? str.rc150LostTurnDiscarded : str.rc150LostTurnDiscardFailed,
      ),
    ),
  );
}
