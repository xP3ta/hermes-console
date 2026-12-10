// Console Code accounts per agent (PROTOCOL §10.20, word `accounts`): the
// agents of a thread on this server may each run with one of the accounts the
// owner added in Console Code on the dashboard's computer (Claude Code, Codex,
// Gemini CLI). `default` is the dashboard's own sign-in, and nothing is sent
// for it. Only the owner chooses (the bot and the helpers cannot), only for a
// thread on this server (never an SSH computer) and never when it continues a
// conversation from outside (`adopt`).
//
// The phone cannot read `~/.ccode` to name an account by its e-mail as the
// desktop app does: an account is shown by its id, and the picker says so.
library;

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/modal.dart';
import '../../console_agents_errors.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import '../agents_texts.dart';

/// The dashboard's own sign-in: what an agent uses without an account.
const String workDefaultAccount = 'default';

/// The accounts [agent] can run with on [feed]'s server, `default` first; empty
/// when there is nothing to choose (no `accounts`, or a single option).
List<String> workAccountOptions(WorkFeed feed, String agent) {
  if (!feed.supports(WorkFeature.accounts)) return const [];
  final listed = feed.agentOf(agent)?.accounts ?? const <String>[];
  final options = [
    workDefaultAccount,
    for (final id in listed)
      if (id != workDefaultAccount) id,
  ];
  return options.length > 1 ? options : const [];
}

/// Whether a thread may choose accounts at all: [feed]'s server announces
/// `accounts`, the thread runs on that server itself ([local], not an SSH
/// computer) and it does not continue a conversation from outside.
bool workAccountsOffered(
  WorkFeed feed, {
  required bool local,
  bool adopt = false,
}) => feed.supports(WorkFeature.accounts) && local && !adopt;

/// The account to send: null for the dashboard's own sign-in.
String? workAccountToSend(String? account) =>
    account == null || account.isEmpty || account == workDefaultAccount
    ? null
    : account;

/// How an account is named on the phone: «Sesión del panel» or its id.
String workAccountLabel(Strings s, String? account) =>
    workAccountToSend(account) == null ? s.hilAPanelSession : account!;

/// `· cuenta <id>` for a row, or null for the dashboard's own sign-in.
String? workAccountNote(Strings s, String? account) {
  final id = workAccountToSend(account);
  return id == null ? null : s.hilAAccountRow(id);
}

/// The picker of [agent]'s account. Returns the chosen one (`default` for the
/// dashboard's sign-in), or null when dismissed.
Future<String?> pickWorkAccount(
  BuildContext context,
  WorkFeed feed,
  String agent, {
  String? current,
}) {
  final s = Strings.of(context);
  final options = workAccountOptions(feed, agent);
  return showHermesOptions<String>(
    context: context,
    title: s.hilAPickTitle(feed.agentLabel(agent)),
    subtitle: s.hilAHelp,
    selected: workAccountToSend(current) ?? workDefaultAccount,
    surfaceKey: const ValueKey('work-account-pick'),
    options: [
      for (final id in options)
        HermesOption(
          key: ValueKey('work-account-option-$id'),
          value: id,
          label: workAccountLabel(s, id),
          subtitle: id == workDefaultAccount ? s.hilAPanelSessionHelp : null,
          icon: id == workDefaultAccount
              ? HIcons.dns_outlined
              : HIcons.person_outline_rounded,
        ),
    ],
  );
}

/// What to say after a call that carried an account failed: the account's
/// own reasons in the app's language (never the plugin's English as the main
/// message); anything else as every Hilos error.
String workAccountErrorText(
  BuildContext context,
  Object error, {
  required bool askedAccount,
}) {
  if (askedAccount && error is ConsoleAgentsRpcException) {
    final s = Strings.of(context);
    switch (error.reason) {
      case ConsoleAgentsRpcReason.notFound:
        return s.hilAAccountGone;
      case ConsoleAgentsRpcReason.refused:
        return s.hilAAccountRefused;
      default:
        break;
    }
  }
  return AgentsTexts.of(context).error(error);
}
