import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../models/desktop_session_config.dart';
import '../../services/tui_gateway_client.dart';
import 'bot_chat_target.dart';

/// What a newly created bot needs to introduce itself in its «Bot Chat».
/// Optional, like the rest of the Desktop capabilities: a gateway without it
/// creates the bot and sends nothing.
abstract class HermesBotIntroGateway
    implements
        BotChatTitleLookup,
        HermesDesktopConfiguredSessionLifecycleGateway,
        HermesDesktopSessionTitleGateway {
  /// `setup.runtime_check {profile}`: true only on an explicit `ok: false`.
  Future<bool> botNeedsModel(String profile);

  Future<void> submitPrompt(String runtimeSessionId, String text);
}

/// Desktop's New Agent readiness probe (`hermes-bots/create-dialog.tsx`): the
/// intro is a real model call, so a bot without a usable model skips it. A
/// failed probe or an older gateway counts as ready, as Desktop does.
Future<bool> newBotNeedsModel(
  HermesBotIntroGateway gateway,
  String profile,
) async {
  try {
    return await gateway.botNeedsModel(profile);
  } catch (error) {
    debugPrint('New bot: model check unavailable for $profile: $error');
    return false;
  }
}

/// Desktop's `createCanonicalChat(slug, {kickoff})` as New Agent calls it
/// (`hermes-bots/canonical-chat.ts`), and only New Agent: opening a bot's chat
/// never sends the intro.
///
/// Returns the stored id of the «Bot Chat» created here, or null when the
/// caller must resolve the chat as for any bot (one already existed, or nothing
/// that can be opened was made). [intro] is sent at most once and never again,
/// whatever happens to it. The bot stays created in every case.
///
/// Desktop opens the chat and then submits. Here the submit goes first: Hermes
/// does not echo a prompt to the other sockets of a session, while a chat that
/// resumes a running turn reads the prompt from it. The chat waits for the
/// answer at most [openAfter].
Future<String?> introduceNewBot(
  HermesBotIntroGateway gateway, {
  required String profile,
  required bool kickoff,
  required String intro,
  Duration openAfter = const Duration(seconds: 10),
  Future<void> Function(String storedSessionId)? untitled,
}) async {
  try {
    // A "Bot Chat" that already exists is adopted, without an intro; a lookup
    // that fails creates nothing (it could fork the forever chat).
    if (await gateway.findBotChatByTitle(profile) != null) return null;
    final session = await gateway.createForFirstSubmitConfigured(
      profile: profile,
      config: const DesktopSessionCreateConfig(
        title: botChatTitle,
        hidden: true,
        followProfileConfig: true,
      ),
    );
    var titled = false;
    try {
      // Writes the row now, so the registry has its "Bot Chat" before the turn.
      await gateway.setSessionTitle(session.runtimeSessionId, botChatTitle);
      titled = true;
    } catch (error) {
      // Another writer took the title: theirs is the chat, nothing is sent.
      if ('$error'.toLowerCase().contains('already in use') &&
          await gateway.findBotChatByTitle(profile) != null) {
        return null;
      }
      // An older gateway: the intro is what persists the empty session.
      debugPrint('New bot: Bot Chat title not written for $profile: $error');
    }
    if (!kickoff && titled) return session.storedSessionId;
    final accepted = await gateway
        .submitPrompt(session.runtimeSessionId, intro)
        .then(
          (_) => true,
          onError: (Object error) {
            debugPrint('New bot: intro not confirmed for $profile: $error');
            return false;
          },
        )
        .timeout(openAfter, onTimeout: () => false);
    if (!titled && accepted && untitled != null) {
      // Desktop's compat path ends here (the kickoff persisted the row). A
      // gateway that cannot title keeps it without the name the registry
      // looks for: [untitled] keeps its id where the next opening finds it.
      try {
        await untitled(session.storedSessionId);
      } catch (error) {
        debugPrint('New bot: Bot Chat pin not kept for $profile: $error');
      }
    }
    return titled || accepted ? session.storedSessionId : null;
  } catch (error) {
    debugPrint('New bot: Bot Chat not prepared for $profile: $error');
    return null;
  }
}
