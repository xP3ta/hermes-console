// The ways into Hilos: a thread, the list, and the chat of the bot that leads
// one (the existing [ChatScreen], which sends [prompt] itself once open).
library;

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../models/connection.dart';
import '../../../models/session.dart';
import '../../../navigation/chat_route.dart';
import '../../../screens/chat_screen.dart' show ChatScreen;
import '../../../widgets/hermes_notice.dart';
import '../../../work_hermes/work_bot_chat.dart';
import '../../console_agents_hub.dart';
import '../../console_agents_work_models.dart';
import 'work_screen.dart';

Future<void> openWork(
  BuildContext context,
  SavedConnection connection,
  String workId, {
  ConsoleAgentsHub? hub,
}) => Navigator.of(context).push<void>(workRoute(connection, workId, hub: hub));

Route<void> workRoute(
  SavedConnection connection,
  String workId, {
  ConsoleAgentsHub? hub,
}) => MaterialPageRoute<void>(
  settings: RouteSettings(name: 'work:$workId'),
  builder: (_) => WorkScreen(connection: connection, workId: workId, hub: hub),
);

typedef WorkBotChatOpener =
    Future<void> Function(
      BuildContext context,
      SavedConnection connection, {
      required String profile,
      String? session,
      String? prompt,
    });

/// Replaced by widget tests, which have no chat server.
@visibleForTesting
WorkBotChatOpener? debugWorkBotChatOpener;

/// The chat of [profile]: the conversation [session] when the thread knows
/// it, else the bot's own «Bot Chat» (found as Mission Control finds it: never
/// a second one, never a plain new chat). [prompt] is sent as an ordinary
/// message.
Future<void> openWorkBotChat(
  BuildContext context,
  SavedConnection connection, {
  required String profile,
  String? session,
  String? prompt,
}) {
  final override = debugWorkBotChatOpener;
  if (override != null) {
    return override(
      context,
      connection,
      profile: profile,
      session: session,
      prompt: prompt,
    );
  }
  if (session == null) {
    return _openBotChat(context, connection, profile: profile, prompt: prompt);
  }
  final Session target = Session(
    id: session,
    title: '',
    model: '',
    source: 'tui',
    profile: profile,
    messageCount: 1,
    isActive: false,
    preview: '',
    startedAt: 0,
  );
  return openChatFromSection<void>(
    context,
    builder: (_) => ChatScreen(
      connection: connection,
      session: target,
      initialPrompt: prompt,
    ),
  );
}

Future<void> _openBotChat(
  BuildContext context,
  SavedConnection connection, {
  required String profile,
  String? prompt,
}) async {
  final navigator = Navigator.of(context);
  final unavailable = Strings.of(context).missionBotChatMetadataUnavailable;
  final notice = HermesNotice.of(context);
  Route<void>? route;
  try {
    route = await workBotChatRoute(
      connection,
      profile: profile,
      prompt: prompt,
    );
  } catch (_) {
    // The registry could not be confirmed: open nothing, make nothing.
    route = null;
  }
  if (route == null) {
    notice.showSnackBar(
      SnackBar(content: Text(unavailable)),
      kind: HermesNoticeKind.warning,
    );
    return;
  }
  await navigator.push(route);
}

/// A thread is its profile's chat (owner's design, 28 nov): one born from a
/// chat opens that chat; one made from an issue, a webhook or by hand keeps
/// its own screen.
bool workHasChat(Work work) =>
    work.origin.session != null && work.createdBy.profile != null;

/// The chat [work] was born from, as the chat list opens a conversation.
Session workChatSession(Work work) => Session(
  id: work.origin.session!,
  title: work.title,
  model: '',
  source: 'tui',
  profile: work.createdBy.profile,
  messageCount: 1,
  isActive: false,
  preview: '',
  startedAt: work.createdAt,
);

/// Opens [work]: its chat when it has one, else its own screen.
Future<void> openWorkOrChat(
  BuildContext context,
  SavedConnection connection,
  Work work, {
  ConsoleAgentsHub? hub,
}) {
  if (!workHasChat(work)) {
    return openWork(context, connection, work.id, hub: hub);
  }
  return openWorkBotChat(
    context,
    connection,
    profile: work.createdBy.profile!,
    session: work.origin.session,
  );
}
