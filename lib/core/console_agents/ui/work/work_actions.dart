// What can be done to a whole thread, from its row or its screen: rename,
// permissions, stop, archive and undo. Everything that loses something asks
// first; the write itself goes only after that. Also what «Nuevo hilo» and
// the plan card share: the agents that only run with «Todo» on a computer
// and what to do when a create answers an error but the thread may exist
// (66f676b).
library;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/modal.dart';
import '../../../utils/short_server_path.dart';
import '../../../widgets/hermes_premium_ui.dart'
    show DisposeControllersOnUnmount, showHermesConfirmDialog;
import '../../console_agents_errors.dart';
import '../../console_agents_models.dart';
import '../../console_agents_work_client.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import '../agent_rename_dialog.dart';
import '../agents_texts.dart';
import 'work_texts.dart';

/// Says why a write did not happen, in the app's language.
void showWorkError(BuildContext context, Object error) {
  if (!context.mounted) return;
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
    SnackBar(content: Text(AgentsTexts.of(context).error(error))),
  );
}

void showWorkNotice(BuildContext context, String text) {
  if (!context.mounted) return;
  ScaffoldMessenger.maybeOf(
    context,
  )?.showSnackBar(SnackBar(content: Text(text)));
}

/// «Everything» is confirmed every time it is chosen.
/// Remembered once «Todo» was explained on this phone.
const String workFullWarnedKey = 'hilos.full_access_warned';

/// «Todo»: one sentence of warning the first time it is chosen on this
/// phone (owner, 28 nov: «una frase de aviso, una sola vez»); afterwards it
/// is taken as said. The protocol's `confirm_full` is still sent.
Future<bool> confirmFullAccess(BuildContext context) async {
  final s = Strings.of(context);
  final prefs = await SharedPreferences.getInstance();
  if (prefs.getBool(workFullWarnedKey) ?? false) return true;
  if (!context.mounted) return false;
  final sure = await showHermesConfirmDialog(
    context: context,
    title: s.hilFullTitle,
    message: s.hilFullBody,
    confirmLabel: s.hilFullConfirm,
    cancelLabel: s.commonCancel,
    destructive: true,
  );
  if (sure) await prefs.setBool(workFullWarnedKey, true);
  return sure;
}

/// The three modes, with what each does. [fullOnly] names the agent that
/// cannot be made to ask, so only «Everything» is offered. [place] (L14)
/// says where the thread works, first. Returns null when nothing was chosen
/// (or «Everything» was not confirmed).
Future<AgentPermissions?> pickPermissions(
  BuildContext context, {
  required AgentPermissions? current,
  String? fullOnly,
  String? note,
  String? place,
}) async {
  final s = Strings.of(context);
  final t = WorkTexts.of(context);
  final subtitle = [
    ?place,
    ?(fullOnly != null ? s.hilFullOnly(fullOnly) : note),
  ].join('\n');
  final chosen = await showHermesOptions<AgentPermissions>(
    context: context,
    title: s.hilPermissions,
    subtitle: subtitle.isEmpty ? null : subtitle,
    selected: current,
    surfaceKey: const ValueKey('work-permissions'),
    options: [
      for (final value in AgentPermissions.values)
        HermesOption(
          key: ValueKey('work-permission-${value.wire}'),
          value: value,
          label: t.permissions(value),
          subtitle: t.permissionsHelp(value),
          enabled: fullOnly == null || value == AgentPermissions.full,
        ),
    ],
  );
  if (chosen == null || chosen == current || !context.mounted) return null;
  if (chosen == AgentPermissions.full && !await confirmFullAccess(context)) {
    return null;
  }
  return chosen;
}

/// The agent of [work] that only works with «Everything», if any.
String? fullOnlyAgent(WorkFeed feed, Work work) {
  for (final agent in work.agents) {
    if (feed.agentOf(agent.agent)?.onlyFullPermissions ?? false) {
      return feed.agentLabel(agent.agent);
    }
  }
  return null;
}

Future<void> changeWorkPermissions(
  BuildContext context,
  WorkFeed feed,
  Work work,
) async {
  final s = Strings.of(context);
  // L14 (the owner, 05-dic): where the thread works (its own copy, else its
  // folder), above what the modes say; the mode is the one marked.
  final place = work.gitPath.isEmpty
      ? null
      : s.permWorksIn(shortServerPath(work.gitPath));
  final chosen = await pickPermissions(
    context,
    current: work.permissions,
    fullOnly: fullOnlyAgent(feed, work),
    note: work.state.live ? s.hilPermChangeNote : null,
    place: place,
  );
  if (chosen == null || !context.mounted) return;
  try {
    await feed.run(
      (client) => client.setWork(
        work.id,
        permissions: chosen,
        confirmFull: chosen == AgentPermissions.full,
      ),
    );
  } on Object catch (error) {
    if (context.mounted) showWorkError(context, error);
  }
}

Future<void> renameWork(BuildContext context, WorkFeed feed, Work work) async {
  final title = await showAgentRenameDialog(context, current: work.title);
  if (title == null || !context.mounted) return;
  try {
    await feed.run((client) => client.setWork(work.id, title: title));
  } on Object catch (error) {
    if (context.mounted) showWorkError(context, error);
  }
}

/// Asks for one text: a note, a comment, what to change. Returns it
/// trimmed, or null when cancelled. With [required] false an empty answer is
/// accepted.
Future<String?> showWorkTextDialog(
  BuildContext context, {
  required String title,
  required String confirmLabel,
  String? message,
  String? hint,
  String initial = '',
  int maxLength = 4000,
  bool multiline = true,
  bool required = true,
}) async {
  final s = Strings.of(context);
  final field = TextEditingController(text: initial);
  final saved = await showHermesFormDialog<bool>(
    context: context,
    title: title,
    message: message,
    useRootNavigator: true,
    surfaceKey: const ValueKey('work-text-dialog'),
    body: (dialogContext, setState) => DisposeControllersOnUnmount(
      controllers: [field],
      child: TextField(
        key: const ValueKey('work-text-field'),
        controller: field,
        autofocus: true,
        maxLength: maxLength,
        minLines: multiline ? 3 : 1,
        maxLines: multiline ? 8 : 1,
        decoration: InputDecoration(hintText: hint),
        onChanged: (_) => setState(() {}),
      ),
    ),
    enabled: (save) => !save || !required || field.text.trim().isNotEmpty,
    actions: [
      HermesDialogAction(
        label: s.commonCancel,
        value: false,
        style: HermesDialogActionStyle.cancel,
      ),
      HermesDialogAction(
        key: const ValueKey('work-text-confirm'),
        label: confirmLabel,
        value: true,
      ),
    ],
  );
  return saved == true ? field.text.trim() : null;
}

/// «Parar todo el hilo». True when it was sent.
Future<bool> stopWork(BuildContext context, WorkFeed feed, Work work) async {
  final s = Strings.of(context);
  final sure = await showHermesConfirmDialog(
    context: context,
    title: s.hilStopAll,
    message: s.hilStopAllBody,
    confirmLabel: s.hilStop,
    cancelLabel: s.commonCancel,
    destructive: true,
  );
  if (!sure || !context.mounted) return false;
  try {
    await feed.run((client) => client.stopWork(work.id));
    return true;
  } on Object catch (error) {
    if (context.mounted) showWorkError(context, error);
    return false;
  }
}

/// Archives (or brings back) [work]. Archiving a finished thread lets go of
/// its attachments on the server (§10.25, 1.2.0-c47), so it asks first.
Future<bool> archiveWork(
  BuildContext context,
  WorkFeed feed,
  Work work, {
  bool archived = true,
}) async {
  if (archived && work.archiveDropsAttachments) {
    final s = Strings.of(context);
    final sure = await showHermesConfirmDialog(
      context: context,
      title: s.hilArchiveTitle,
      message: s.hilArchiveBody,
      confirmLabel: s.hilArchive,
      cancelLabel: s.commonCancel,
    );
    if (!sure || !context.mounted) return false;
  }
  try {
    await feed.run((client) => client.archiveWork(work.id, archived: archived));
    return true;
  } on Object catch (error) {
    if (context.mounted) showWorkError(context, error);
    return false;
  }
}

/// Only a thread with its own copy can be undone: the original folder is
/// never touched. A branch the thread did not make stays (§10.25), and the
/// dialog and the notice say so.
Future<bool> undoWork(BuildContext context, WorkFeed feed, Work work) async {
  final s = Strings.of(context);
  final tree = work.worktree;
  if (tree == null || tree.inRepoRoot) {
    showWorkNotice(context, s.hilErrNoWorktree);
    return false;
  }
  final sure = await showHermesConfirmDialog(
    context: context,
    title: s.hilUndoTitle,
    // What `work.undo` does to the branch (§10.4, §10.25): it deletes it,
    // with whatever was saved on it, only when the thread made it
    // (`created` true); an older thread without the field keeps it.
    message: switch (tree.created) {
      false => s.hilUndoBodyKept(tree.branch),
      true => s.hilUndoBody(tree.branch),
      null => s.hilUndoBodyBranchStays(tree.branch),
    },
    confirmLabel: s.hilUndoAction,
    cancelLabel: s.commonCancel,
    destructive: true,
  );
  if (!sure || !context.mounted) return false;
  try {
    final undone = await feed.run((client) => client.undoWork(work.id));
    if (context.mounted) {
      showWorkNotice(
        context,
        undone.branchKept && tree.branch.isNotEmpty
            ? s.hilUndoneKept(tree.branch)
            : s.hilUndone,
      );
    }
    return true;
  } on Object catch (error) {
    if (context.mounted) showWorkError(context, error);
    return false;
  }
}

enum WorkAction { rename, permissions, stop, archive, unarchive, undo }

/// The actions a row or the ⋯ of a thread offers. A read-only connection has
/// none.
List<HermesOption<WorkAction>> workActionOptions(
  BuildContext context,
  WorkFeed feed,
  Work work,
) {
  if (feed.readOnly) return const [];
  final s = Strings.of(context);
  return [
    HermesOption(
      key: const ValueKey('work-action-rename'),
      value: WorkAction.rename,
      label: s.hilRename,
      icon: HIcons.edit_outlined,
    ),
    HermesOption(
      key: const ValueKey('work-action-permissions'),
      value: WorkAction.permissions,
      label: s.hilPermissions,
      icon: HIcons.lock_open_rounded,
    ),
    if (work.state.live)
      HermesOption(
        key: const ValueKey('work-action-stop'),
        value: WorkAction.stop,
        label: s.hilStopAll,
        icon: HIcons.stop_circle_outlined,
      ),
    HermesOption(
      key: ValueKey(
        work.archived ? 'work-action-unarchive' : 'work-action-archive',
      ),
      value: work.archived ? WorkAction.unarchive : WorkAction.archive,
      label: work.archived ? s.hilUnarchive : s.hilArchive,
      icon: work.archived ? HIcons.unarchive_outlined : HIcons.archive_outlined,
    ),
    if (work.canUndo)
      HermesOption(
        key: const ValueKey('work-action-undo'),
        value: WorkAction.undo,
        label: s.hilUndo,
        icon: HIcons.undo_rounded,
      ),
  ];
}

Future<bool> runWorkAction(
  BuildContext context,
  WorkFeed feed,
  Work work,
  WorkAction action,
) async {
  switch (action) {
    case WorkAction.rename:
      await renameWork(context, feed, work);
      return true;
    case WorkAction.permissions:
      await changeWorkPermissions(context, feed, work);
      return true;
    case WorkAction.stop:
      return stopWork(context, feed, work);
    case WorkAction.archive:
      return archiveWork(context, feed, work);
    case WorkAction.unarchive:
      return archiveWork(context, feed, work, archived: false);
    case WorkAction.undo:
      return undoWork(context, feed, work);
  }
}

/// Long press on a row. True when something was done.
Future<bool> showWorkActions(
  BuildContext context,
  WorkFeed feed,
  Work work,
) async {
  final options = workActionOptions(context, feed, work);
  if (options.isEmpty) return false;
  final action = await showHermesOptions<WorkAction>(
    context: context,
    title: work.title,
    surfaceKey: const ValueKey('work-actions'),
    options: options,
  );
  if (action == null || !context.mounted) return false;
  return runWorkAction(context, feed, work, action);
}

/// [agent] runs only with «Todo» there: its own rule
/// (`permissions_supported: ["full"]`), or OpenCode on an SSH computer, whose
/// permission check runs only on the server (the plugin's `catalog.py` gives
/// rules only to OpenCode; 66f676b refuses it below full on SSH).
bool workAgentOnlyFull(WorkFeed feed, String agent, {required bool ssh}) =>
    (feed.agentOf(agent)?.onlyFullPermissions ?? false) ||
    (ssh && agent == 'opencode');

/// Errors after which the server never made the thread: the owner fixes
/// what they say and tries again (with the same request id).
const Set<ConsoleAgentsRpcReason> _neverMade = {
  ConsoleAgentsRpcReason.confirmRequired,
  ConsoleAgentsRpcReason.forbiddenCwd,
  ConsoleAgentsRpcReason.notARepo,
  ConsoleAgentsRpcReason.taskRequired,
  ConsoleAgentsRpcReason.botForbidden,
  ConsoleAgentsRpcReason.hostUntrusted,
  ConsoleAgentsRpcReason.unknownAgent,
  ConsoleAgentsRpcReason.aboveParent,
  ConsoleAgentsRpcReason.notInstalled,
};

/// After `work.create` answered [error]: the thread it may have left. Since
/// 66f676b a create that could hand the brief to no coder leaves the thread
/// `failed`, and asking again with the SAME request id returns it (never a
/// second thread). Null when nothing was made.
Future<Work?> workCreatedDespite(
  WorkFeed feed,
  WorkDraft draft,
  Object error,
) async {
  if (error is ConsoleAgentsReadOnly || error is ConsoleAgentsTextTooLarge) {
    return null;
  }
  if (error is ConsoleAgentsRpcException &&
      (_neverMade.contains(error.reason) || error.code == -32602)) {
    return null;
  }
  try {
    final work = await feed.run((client) => client.createWork(draft));
    feed.apply(work);
    return work;
  } on Object {
    return null;
  }
}
