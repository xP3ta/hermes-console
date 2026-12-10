// The bot's one «Bot Chat», for a thread that does not know which chat of the
// bot it came from (`created_by.session` null). Opened exactly as Mission
// Control and the teammate strip open a bot ([resolveTeammateChat]: Desktop's
// registry rules, `bot_chat_registry.dart`), so it never starts a second
// «Bot Chat» nor a plain new chat. It talks to Hermes, so it lives outside
// `console_agents/` (a project test keeps that folder off the gateway).
library;

import 'package:flutter/widgets.dart';

import '../bots/data/bot_mode_repository.dart' show TuiBotModeGateway;
import '../bots/ui/teammate_chat_route.dart';
import '../models/connection.dart';
import '../services/shared_gateway_pool.dart';

/// The route of [profile]'s Bot Chat on [connection], sending [prompt] once
/// it is open. Null when [profile] is not on that server's roster. Throws
/// `BotChatRegistryUnconfirmed` when the registry cannot be confirmed: then
/// nothing is opened («try again»), never a new chat.
Future<Route<void>?> workBotChatRoute(
  SavedConnection connection, {
  required String profile,
  String? prompt,
}) async {
  final lease = SharedGatewayPool.instance.acquire(connection);
  try {
    final found = await resolveTeammateChat(
      TuiBotModeGateway(lease.client),
      profile,
    );
    if (found == null) return null;
    return teammateChatRoute(
      connection: connection,
      profile: found.profile,
      target: found.target,
      initialPrompt: prompt,
    );
  } finally {
    lease.release();
  }
}
