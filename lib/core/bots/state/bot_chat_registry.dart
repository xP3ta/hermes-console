// How a bot's one «Bot Chat» is found before it is opened, so that no open
// path ever makes a second one. A port of Desktop's
// `apps/desktop/src/plugins/hermes-bots/canonical-chat.ts` (MIT):
// `findExistingCanonicalChat` (lines 323-408) and the probe helpers
// `isMissingSessionError` / `isLiveHiddenBotChatProbe` (lines 214-246).
//
// - The exact title lookup is the identity. A lookup that fails never reads
//   as «no chat»: it fails closed («try again», never mint).
// - The roster's `canonical_session` pointer is probed with `session.info`:
//   archived, missing or titled otherwise → stale (#139779), the lookup
//   decides and a new one may be made; a failed probe fails closed. (See
//   [resolveCanonicalBotChat] for the one place this differs from Desktop.)
//
// One addition for gateways that cannot title a session at all (no eager
// `session.title`, -32601): there the chat this app made keeps no title, so
// the registry never finds it and every open would make another one. The app
// already keeps a local pin for exactly those gateways (chat_screen
// `_persistBotChatPinBeforePrompt`, legacy fallback). It counts only when the
// registry has nothing and `session.info` shows a live chat at that id,
// untitled (or «Bot Chat»); in every other case it is retired, as spec 070
// T206 made local pins (never an identity).
library;

import '../../models/agent_profile.dart';
import 'bot_chat_target.dart';

/// `session.info {session_id}` of a pointer: what Desktop's probe reads.
abstract interface class BotChatRegistryProbe {
  /// Throws [BotChatProbeMissing] when Hermes says the id is gone, and
  /// [BotChatProbeUnsupported] when the gateway has no `session.info`.
  Future<BotChatProbe> probeBotChat(String sessionId);
}

final class BotChatProbe {
  const BotChatProbe({this.title, this.archived = false});

  final String? title;
  final bool archived;

  /// Desktop `isLiveHiddenBotChatProbe`.
  bool get liveBotChat => !archived && (title ?? '').trim() == botChatTitle;

  /// Live and without a title: what a gateway that cannot title leaves.
  bool get liveUntitled => !archived && (title ?? '').trim().isEmpty;
}

/// Definitive «this id is gone» (Desktop `isMissingSessionError`).
final class BotChatProbeMissing implements Exception {
  const BotChatProbeMissing();
}

/// The gateway does not know `session.info` (-32601).
final class BotChatProbeUnsupported implements Exception {
  const BotChatProbeUnsupported();
}

/// The registry could not be confirmed: nothing is opened and nothing is made
/// («try again»). Desktop `confirmRegistryError`.
final class BotChatRegistryUnconfirmed implements Exception {
  const BotChatRegistryUnconfirmed([this.cause]);

  final Object? cause;

  @override
  String toString() => 'BotChatRegistryUnconfirmed';
}

/// What to open for [profile], and what the caller does with the local pin.
final class BotChatResolution {
  const BotChatResolution(this.target, {this.retirePin = false});

  final BotChatTarget target;

  /// The local pin is stale (the registry answers, or the probe says it is
  /// gone or renamed): the caller removes it.
  final bool retirePin;
}

/// Resolves the Bot Chat of [profile] without ever forking it.
///
/// [lookup] null: a gateway without the exact title lookup; the roster's
/// pointer (or a draft) is all there is, as before, and the local pin is
/// retired. [legacyPin] reads the local pin of this connection and profile.
///
/// Order. The roster's `canonical_session` comes from the server's own
/// registry, so it is opened without a second lookup, as Android always did
/// (tests: «canonical_session suffices»), but first probed like Desktop
/// probes it: a pointer that is archived, gone or renamed is a stale one
/// (Desktop #139779) and the exact lookup decides. Where Desktop, after an
/// empty lookup, refuses a live pointer («the lookup lied»), this opens it:
/// it is the live Bot Chat, and refusing would block a bot's chat for good on
/// a gateway whose `session.list` ignores `title`/`include_hidden`.
Future<BotChatResolution> resolveCanonicalBotChat(
  AgentProfile profile, {
  BotChatTitleLookup? lookup,
  BotChatRegistryProbe? probe,
  Future<String?> Function()? legacyPin,
  DateTime? now,
}) async {
  if (lookup == null) {
    return BotChatResolution(
      BotChatTarget.resolve(profile, now: now),
      retirePin: legacyPin != null,
    );
  }
  final pointer = BotChatTarget.pointerOf(profile);
  if (pointer != null) {
    if (probe == null) {
      return BotChatResolution(BotChatTarget.resolve(profile, now: now));
    }
    BotChatProbe? info;
    try {
      info = await probe.probeBotChat(pointer);
    } on BotChatProbeMissing {
      info = null;
    } on BotChatProbeUnsupported {
      // Nothing can confirm absence: the pointer, never a new chat.
      return BotChatResolution(BotChatTarget.resolve(profile, now: now));
    } on Object catch (error) {
      // Desktop canonical-chat.ts:392-398: a failed probe is not absence.
      throw BotChatRegistryUnconfirmed(error);
    }
    if (info != null && info.liveBotChat) {
      return BotChatResolution(BotChatTarget.resolve(profile, now: now));
    }
  }

  // No pointer, or a stale one: the exact title lookup is the identity.
  final AgentProfileSessionSummary? found;
  try {
    found = await lookup.findBotChatByTitle(profile.name);
  } on Object catch (error) {
    // Desktop canonical-chat.ts:355-362: never mint on a failed lookup.
    throw BotChatRegistryUnconfirmed(error);
  }
  if (found != null) {
    final target = BotChatTarget.resolve(profile, titleLookup: found, now: now);
    if (target.exists) {
      // A gateway that answers the registry does not need the local pin.
      return BotChatResolution(target, retirePin: legacyPin != null);
    }
  }

  // Absent in the registry. A gateway that cannot title keeps its chat only
  // in the local pin, and the pin counts only when the server itself shows a
  // live chat at that id without another title. Otherwise local pins stay
  // what spec 070 T206 made them: never an identity (retired).
  final pin = legacyPin == null ? null : await legacyPin();
  if (pin != null && pin.isNotEmpty && pin != pointer && probe != null) {
    try {
      final info = await probe.probeBotChat(pin);
      if (info.liveBotChat || info.liveUntitled) {
        return BotChatResolution(BotChatTarget.pinned(pin));
      }
    } on BotChatProbeMissing {
      // Gone: a new one, and the pin goes.
    } on BotChatProbeUnsupported {
      // Nothing can show it is that chat.
    } on Object catch (error) {
      throw BotChatRegistryUnconfirmed(error);
    }
  }
  return BotChatResolution(BotChatTarget.create(), retirePin: pin != null);
}
