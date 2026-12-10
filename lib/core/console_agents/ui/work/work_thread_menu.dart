// The ⋯ of a thread's chat, and of an agent's chat in it (v30, owner's
// capture of the chat's menu): the chat's own window of glass, with its
// rows and headings ([ChatControlRow], [ChatControlHeading]). The panels
// first, then usage, permissions and the history, then what changes the
// thread. Read-only (also reopened from the history) shows nothing that
// writes. An agent's chat (audit C9, «un solo chat por agente») has the
// menu of THAT chat: its «Modelo y sesión» (R6) and no row that changes
// the whole thread.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/modal.dart';
import '../../../design/tokens.dart' show HermesSpace;
import '../../../theme/app_theme.dart';
import '../../../widgets/chat_control_sheet.dart'
    show ChatControlDivider, ChatControlHeading, ChatControlRow;
import '../../console_agents_work_models.dart';
import 'work_actions.dart';
import 'work_history_panel.dart' show showWorkHistoryPanel;
import 'work_model_session.dart' show showWorkModelSession;
import 'work_navigation.dart' show openWorkBotChat;
import 'work_scope.dart';
import 'work_screen.dart' show WorkScreen;
import 'work_texts.dart';

enum WorkMenuChoice {
  terminal,
  files,
  changes,
  usage,
  model,
  permissions,
  history,
  chat,
  rename,
  archive,
  unarchive,
  stop,
  undo,
}

/// The session «Modelo y sesión» is about: the thread's main agent (the one
/// that codes, else the first). One rule for the row and for the action.
String? workMainSession(Work work) =>
    (work.coder ?? work.agents.firstOrNull)?.session;

/// Opens the thread's ⋯ from [anchor] and does what was chosen.
/// [onArchived] runs after the thread was archived (its screen leaves).
/// With [session], the ⋯ of that agent's chat: its own «Modelo y sesión»,
/// and nothing that renames, archives, stops or undoes the whole thread.
Future<void> showWorkThreadMenu(
  BuildContext anchor,
  WorkScope scope,
  Work work, {
  VoidCallback? onArchived,
  String? session,
}) async {
  final choice = await showHermesSurface<WorkMenuChoice>(
    context: anchor,
    surfaceKey: const ValueKey('work-menu'),
    originRect: hermesOriginOf(anchor),
    maxWidth: 360,
    scrim: HermesScrim.menu,
    lifted: true,
    coversPage: false,
    // The thread as it is now while the window is open: what ended loses
    // «Parar todo» at once.
    builder: (menu) => ListenableBuilder(
      listenable: Listenable.merge([
        scope.controller,
        scope.feed,
        ?scope.reading,
      ]),
      builder: (_, _) => _WorkMenuWindow(
        scope: scope,
        work: scope.work ?? work,
        session: session,
      ),
    ),
  );
  if (choice == null || !anchor.mounted) return;
  // Acts on the thread as it is now, not as it was when the menu opened.
  await _act(
    anchor,
    scope,
    scope.work ?? work,
    choice,
    onArchived: onArchived,
    session: session,
  );
}

Future<void> _act(
  BuildContext context,
  WorkScope scope,
  Work work,
  WorkMenuChoice choice, {
  VoidCallback? onArchived,
  String? session,
}) async {
  final feed = scope.feed;
  switch (choice) {
    case WorkMenuChoice.terminal:
      scope.openPane(context, WorkPane.terminal);
    case WorkMenuChoice.files:
      scope.openPane(context, WorkPane.files);
    case WorkMenuChoice.changes:
      // v31: the chat's one «Cambios» on this thread's copy, opened as the
      // other panes are (beside the thread on a wide window).
      scope.openPane(context, WorkPane.git);
    case WorkMenuChoice.usage:
      scope.openPane(context, WorkPane.usage);
    case WorkMenuChoice.model:
      final target = session ?? workMainSession(work);
      if (target == null) return;
      await showWorkModelSession(context, scope, target);
    case WorkMenuChoice.permissions:
      await changeWorkPermissions(context, feed, work);
    case WorkMenuChoice.history:
      await showWorkHistoryPanel(
        context,
        feed: feed,
        chatSession: work.origin.session,
        current: work,
        onOpen: (opened, {session}) {
          // Its ⋯ may be gone meanwhile (the thread closed, a rotation).
          if (!context.mounted) return;
          unawaited(
            Navigator.of(context).push<void>(
              MaterialPageRoute<void>(
                builder: (_) => WorkScreen(
                  connection: scope.connection,
                  workId: opened.id,
                  hub: scope.hub,
                  reading: true,
                  openSession: session,
                ),
              ),
            ),
          );
        },
      );
    case WorkMenuChoice.chat:
      final profile = work.createdBy.profile;
      if (profile == null) return;
      await openWorkBotChat(
        context,
        scope.connection,
        profile: profile,
        session: work.createdBy.session,
      );
    case WorkMenuChoice.rename:
      await renameWork(context, feed, work);
    case WorkMenuChoice.archive:
      final done = await archiveWork(context, feed, work);
      if (done) onArchived?.call();
    case WorkMenuChoice.unarchive:
      await archiveWork(context, feed, work, archived: false);
    case WorkMenuChoice.stop:
      // Never on a thread that already ended, nor on one that is gone.
      if (scope.work == null || !work.state.live) return;
      await stopWork(context, feed, work);
    case WorkMenuChoice.undo:
      await undoWork(context, feed, work);
  }
}

class _WorkMenuWindow extends StatelessWidget {
  const _WorkMenuWindow({
    required this.scope,
    required this.work,
    this.session,
  });

  final WorkScope scope;
  final Work work;

  /// The agent whose chat it is; null: the thread's own ⋯.
  final String? session;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final feed = scope.feed;
    final write = !scope.readOnly;
    // An agent's chat: no row that changes the whole thread.
    final whole = session == null;
    final files = work.changes?.files ?? 0;
    Widget row(
      WorkMenuChoice choice,
      String label,
      IconData icon, {
      Color? color,
      int? badge,
      String? badgeLabel,
    }) => ChatControlRow(
      key: ValueKey('work-menu-${choice.name}'),
      icon: icon,
      label: label,
      color: color,
      badgeCount: badge,
      badgeSemanticLabel: badgeLabel,
      onTap: () => Navigator.of(context).pop(choice),
    );
    return SafeArea(
      top: false,
      child: ListView(
        key: const ValueKey('work-menu-window'),
        shrinkWrap: true,
        padding: const EdgeInsets.all(HermesSpace.x3),
        children: [
          ChatControlHeading(s.chaControlPanels),
          row(
            WorkMenuChoice.terminal,
            s.hilTerminalTab,
            HIcons.terminal_rounded,
          ),
          row(WorkMenuChoice.files, s.hilFiles, HIcons.folder_outlined),
          // The chat's git badge: how many files changed. An undone
          // thread has no copy left to show.
          if (work.state != WorkState.undone)
            row(
              WorkMenuChoice.changes,
              s.hilChanges,
              HIcons.difference_outlined,
              badge: files > 0 ? files : null,
              badgeLabel: files > 0 ? s.gitChanged(files) : null,
            ),
          const ChatControlDivider(),
          if (feed.supports(WorkFeature.usage))
            row(WorkMenuChoice.usage, s.hilUsage, HIcons.data_usage_rounded),
          if ((session ?? workMainSession(work)) != null)
            row(
              WorkMenuChoice.model,
              s.chaModelSheetTitle,
              HIcons.tune_rounded,
            ),
          if (write && whole)
            row(
              WorkMenuChoice.permissions,
              s.hilPermissions,
              HIcons.lock_open_rounded,
            ),
          row(WorkMenuChoice.history, s.hilHistory, HIcons.history_rounded),
          if (whole && work.createdBy.isBot && work.createdBy.profile != null)
            row(
              WorkMenuChoice.chat,
              s.hilTalkTo(WorkTexts.botName(work)),
              HIcons.chat_bubble_outline_rounded,
            ),
          if (write && whole) ...[
            const ChatControlDivider(),
            row(WorkMenuChoice.rename, s.hilRename, HIcons.edit_outlined),
            if (work.archived)
              row(
                WorkMenuChoice.unarchive,
                s.hilUnarchive,
                HIcons.unarchive_outlined,
              )
            else
              row(
                WorkMenuChoice.archive,
                s.hilArchive,
                HIcons.archive_outlined,
              ),
            if (work.state.live)
              row(
                WorkMenuChoice.stop,
                s.hilStopAll,
                HIcons.stop_circle_outlined,
                color: colors.error,
              ),
            if (work.canUndo)
              row(
                WorkMenuChoice.undo,
                s.hilUndo,
                HIcons.undo_rounded,
                color: colors.error,
              ),
          ],
        ],
      ),
    );
  }
}
