// Choosing a chat's project, folder and branch, as Hermes Desktop does: the
// projects tree and the server folder picker (`use-change-workspace.ts`), and
// the composer's coding row for the branch (`coding-row.tsx`, the "convert a
// branch" list of `worktree-dialog.tsx`). The server runs git; nothing here
// forces a checkout.
import 'dart:async';

import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../../main.dart' show HermesAppState;
import '../../design/hicons.dart';
import '../../design/modal.dart'
    show
        HermesDialogAction,
        HermesDialogActionStyle,
        HermesOption,
        showHermesFormDialog,
        showHermesOptions;
import '../../models/desktop_control_center.dart'
    show ProjectGitBranch, ProjectTreeSnapshot;
import '../../models/git_review.dart';
import '../../models/project_move_targets.dart';
import '../../screens/git_review_screen.dart' show gitFailureText;
import '../../screens/lock_screen.dart';
import '../../screens/projects_center_screen.dart' show projectFailureText;
import '../../services/chat_folder_controller.dart';
import '../../theme/hermes_tokens.dart' show HermesSpace;
import '../../utils/short_server_path.dart';
import 'chat_empty_greeting.dart' show ChatDraftChip;
import '../hermes_notice.dart';
import '../projects/project_files_browser.dart' show showServerFolderPicker;

const _otherChoice = 'other';
const _defaultChoice = 'default';
const _branchChoice = 'branch';
const _folderPrefix = 'folder:';

String _branchName(Strings strings, GitRepoStatus status) => status.detached
    ? strings.gitDetached
    : (status.branch ?? strings.gitDetached);

void _say(BuildContext context, String text, {bool error = false}) {
  if (!context.mounted) return;
  HermesNotice.of(context).showSnackBar(
    SnackBar(content: Text(text)),
    kind: error ? HermesNoticeKind.error : HermesNoticeKind.info,
  );
}

void _sayOutcome(BuildContext context, ChatFolderOutcome outcome) {
  if (!context.mounted) return;
  final strings = Strings.of(context);
  final text = switch (outcome) {
    ChatFolderOutcome.applied => null,
    ChatFolderOutcome.busy => strings.cwf150Busy,
    ChatFolderOutcome.missingFolder => strings.cwf150MissingFolder,
    ChatFolderOutcome.failed => strings.cwf150Failed,
    ChatFolderOutcome.unsupported => strings.cwf150Unsupported,
    ChatFolderOutcome.alreadyStarted => strings.cwf150AlreadyStarted,
  };
  if (text != null) _say(context, text, error: true);
}

Future<bool> _apply(
  BuildContext context,
  ChatFolderController controller,
  String folder,
) async {
  final outcome = await controller.apply(folder);
  if (!context.mounted) return false;
  _sayOutcome(context, outcome);
  if (outcome != ChatFolderOutcome.applied) return false;
  // A live or stored session gets a confirmation; a draft shows its pick.
  if (!controller.session.draft) {
    _say(context, Strings.of(context).cwf150Changed(shortServerPath(folder)));
  }
  return true;
}

/// The folder sheet: projects, another server folder, and the branch of
/// [folder] when it is a repository. [folder] is null for "the server's
/// default folder".
Future<void> showChatFolderSheet(
  BuildContext context, {
  required ChatFolderController controller,
  required String? folder,
}) async {
  final strings = Strings.of(context);
  await controller.probe(refresh: true);
  if (!context.mounted) return;
  if (!controller.available) {
    _say(context, strings.cwf150Unsupported, error: true);
    return;
  }
  final status = folder == null ? null : await controller.readStatus(folder);
  if (!context.mounted) return;
  final session = controller.session;
  final idle = !session.busy;
  final targets = projectMoveTargets(
    // The tree was just read; the folder in use is not offered again.
    ProjectTreeSnapshot(projects: controller.projects),
    sessionCwd: folder,
  );
  final choice = await showHermesOptions<String>(
    context: context,
    title: strings.cwf150Title,
    subtitle: !idle
        ? strings.cwf150Busy
        : folder ?? strings.cwf150ServerDefault,
    surfaceKey: const ValueKey('cwf150-folder-sheet'),
    options: [
      if (status != null)
        HermesOption(
          key: const ValueKey('cwf150-branch-row'),
          value: _branchChoice,
          label: strings.cwf150Branch(_branchName(strings, status)),
          icon: HIcons.call_split_rounded,
          enabled: idle,
        ),
      for (final target in targets)
        HermesOption(
          key: ValueKey('cwf150-project-${target.id}'),
          value: '$_folderPrefix${target.cwd}',
          label: target.label,
          subtitle: target.cwd,
          group: strings.cwf150Projects,
          icon: HIcons.folder_outlined,
          enabled: idle,
        ),
      HermesOption(
        key: const ValueKey('cwf150-other-folder'),
        value: _otherChoice,
        label: strings.cwf150OtherFolder,
        icon: HIcons.folder_outlined,
        enabled: idle,
      ),
      if (session.draft && session.runtimeId == null && folder != null)
        HermesOption(
          key: const ValueKey('cwf150-default-folder'),
          value: _defaultChoice,
          label: strings.cwf150ServerDefault,
          icon: HIcons.close_rounded,
          enabled: idle,
        ),
    ],
  );
  if (choice == null || !context.mounted) return;
  switch (choice) {
    case _branchChoice:
      await showChatBranchSheet(
        context,
        controller: controller,
        folder: folder!,
      );
    case _defaultChoice:
      _sayOutcome(context, controller.clearDraftFolder());
    case _otherChoice:
      final picked = await _pickServerFolder(context, controller, folder);
      if (picked != null && context.mounted) {
        await _apply(context, controller, picked);
      }
    default:
      await _apply(context, controller, choice.substring(_folderPrefix.length));
  }
}

Future<String?> _pickServerFolder(
  BuildContext context,
  ChatFolderController controller,
  String? folder,
) async {
  final gateway = controller.gateway;
  if (gateway == null) return null;
  var start = folder;
  if (start == null) {
    try {
      start = await gateway.projectDefaultFolder();
    } catch (_) {
      // The picker starts at the filesystem root.
    }
  }
  if (!context.mounted) return null;
  final strings = Strings.of(context);
  final files = gateway.workspaceFiles(
    controller.profile.isEmpty ? 'default' : controller.profile,
  );
  return showServerFolderPicker(
    context,
    files: files,
    writes: files,
    startPath: start,
    failureText: (error) => projectFailureText(error, strings),
  );
}

/// The branches of [folder]'s repository. A branch another worktree holds is
/// opened there (no checkout moves); any other asks before switching the
/// server's checkout, or takes a new worktree instead.
Future<void> showChatBranchSheet(
  BuildContext context, {
  required ChatFolderController controller,
  required String folder,
}) async {
  final git = controller.git;
  if (git == null) return;
  final strings = Strings.of(context);
  if (controller.session.busy) {
    _say(context, strings.cwf150Busy, error: true);
    return;
  }
  final List<ProjectGitBranch> branches;
  try {
    branches = await git.gitBranches(folder);
  } catch (error) {
    if (context.mounted) {
      _say(context, gitFailureText(error, strings), error: true);
    }
    return;
  }
  final status = await controller.readStatus(folder);
  if (!context.mounted) return;
  final current = status?.branch;
  final name = await showHermesOptions<String>(
    context: context,
    title: strings.ghtBranchesTitle,
    selected: current,
    surfaceKey: const ValueKey('cwf150-branch-sheet'),
    options: [
      for (final branch in branches)
        HermesOption(
          key: ValueKey('cwf150-branch-${branch.name}'),
          value: branch.name,
          label: branch.name,
          icon: branch.isRemote
              ? HIcons.cloud_outlined
              : HIcons.call_split_rounded,
          subtitle: branch.name == current
              ? strings.ghtBranchCurrent
              : branch.worktreePath.isNotEmpty
              ? strings.ghtBranchInWorktree(branch.worktreePath)
              : branch.isRemote
              ? strings.ghtBranchRemote
              : null,
          enabled: branch.name != current,
        ),
      if (branches.isEmpty)
        HermesOption(value: '', label: strings.ghtBranchNone, enabled: false),
    ],
  );
  if (name == null || name.isEmpty || !context.mounted) return;
  final branch = branches.where((row) => row.name == name).firstOrNull;
  if (branch == null) return;
  if (branch.worktreePath.isNotEmpty) {
    await _apply(context, controller, branch.worktreePath);
    return;
  }
  await _switchBranch(context, controller, folder, branch);
}

enum _SwitchChoice { cancel, worktree, switchHere }

Future<void> _switchBranch(
  BuildContext context,
  ChatFolderController controller,
  String folder,
  ProjectGitBranch branch,
) async {
  final git = controller.git;
  if (git == null) return;
  final strings = Strings.of(context);
  // `git switch feature` creates the tracking branch of origin/feature
  // itself; the remote prefix is not a branch git can switch to.
  final target = branch.isRemote && branch.name.contains('/')
      ? branch.name.substring(branch.name.indexOf('/') + 1)
      : branch.name;
  // Read right before asking: the confirmation states what is uncommitted.
  final status = await controller.readStatus(folder);
  if (!context.mounted) return;
  if (status == null) {
    _say(context, strings.cwf150StatusUnknown, error: true);
    return;
  }
  final changed = status.dirty;
  final choice = await showHermesFormDialog<_SwitchChoice>(
    context: context,
    title: strings.ghtBranchSwitchConfirmTitle(target),
    message: [
      strings.cwf150SwitchBody(folder, target),
      if (changed > 0) strings.ghtBranchSwitchConfirmBody(changed),
      strings.cwf150NeverForced,
    ].join('\n\n'),
    surfaceKey: const ValueKey('cwf150-switch-dialog'),
    actions: [
      HermesDialogAction(
        label: strings.commonCancel,
        value: _SwitchChoice.cancel,
        style: HermesDialogActionStyle.cancel,
      ),
      HermesDialogAction(
        key: const ValueKey('cwf150-switch-worktree'),
        label: strings.cwf150NewWorktree,
        value: _SwitchChoice.worktree,
        style: HermesDialogActionStyle.cancel,
      ),
      HermesDialogAction(
        key: const ValueKey('cwf150-switch-here'),
        label: strings.ghtSwitchAction,
        value: _SwitchChoice.switchHere,
        style: HermesDialogActionStyle.destructive,
      ),
    ],
    body: (_, _) => const SizedBox.shrink(),
  );
  if (!context.mounted || choice == null || choice == _SwitchChoice.cancel) {
    return;
  }
  // A turn may have started while the question was open.
  if (controller.session.busy) {
    _say(context, strings.cwf150Busy, error: true);
    return;
  }
  try {
    if (choice == _SwitchChoice.worktree) {
      final created = await git.gitWorktreeAdd(
        folder,
        existingBranch: branch.name,
      );
      if (context.mounted) await _apply(context, controller, created.path);
      return;
    }
    // As the Git hub: App Lock before moving uncommitted work.
    if (changed > 0) {
      final lock = context.findAncestorStateOfType<HermesAppState>()?.appLock;
      if (lock != null) {
        final ok = await LockScreen.verify(
          context,
          lock,
          reason: strings.ghtLockReasonSwitch,
        );
        if (!ok || !context.mounted) return;
      }
    }
    if (controller.session.busy) {
      _say(context, strings.cwf150Busy, error: true);
      return;
    }
    await git.gitBranchSwitch(folder, target);
    await controller.branchSwitched(folder);
    if (context.mounted) _say(context, strings.ghtBranchSwitched(target));
  } catch (error) {
    if (context.mounted) {
      _say(context, gitFailureText(error, strings), error: true);
    }
  }
}

/// The folder and branch of a chat that has sent nothing yet, as two taps
/// under the empty state. Draws [fallback] until the server proves it serves
/// projects.
class ChatFolderDraftChips extends StatefulWidget {
  const ChatFolderDraftChips({
    super.key,
    required this.controller,
    required this.folder,
    this.fallback = const SizedBox.shrink(),
  });

  final ChatFolderController controller;

  /// The folder the chat will be created in; null for the server's default.
  final String? folder;
  final Widget fallback;

  @override
  State<ChatFolderDraftChips> createState() => _ChatFolderDraftChipsState();
}

class _ChatFolderDraftChipsState extends State<ChatFolderDraftChips> {
  String? _read;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
    unawaited(widget.controller.probe());
    _readBranch();
  }

  @override
  void didUpdateWidget(ChatFolderDraftChips oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
      _read = null;
    }
    _readBranch();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() {});
    _readBranch();
  }

  /// Reads git once per folder, after the frame (never from a build).
  void _readBranch() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final folder = widget.folder;
      if (!mounted || !widget.controller.available) return;
      if (folder == null || folder == _read) return;
      _read = folder;
      unawaited(widget.controller.readStatus(folder));
    });
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    if (!controller.available) return widget.fallback;
    final strings = Strings.of(context);
    final folder = widget.folder;
    final status = controller.statusOf(folder);
    VoidCallback? live(VoidCallback onTap) =>
        controller.applying ? null : onTap;
    // L2 (v60-B): chips in one run, right above the input. The folder says
    // its own name (the full path and the server's default are heard by a
    // screen reader); never the long «Carpeta predeterminada del se…».
    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: HermesSpace.x2,
      children: [
        ChatDraftChip(
          key: const ValueKey('cwf150-folder-chip'),
          leading: const Icon(HIcons.folder_outlined),
          label: chatFolderChipLabel(strings, folder),
          semanticsLabel: folder == null
              ? strings.cwf150ServerDefault
              : strings.pj1215ChatWorkspace(shortServerPath(folder)),
          onTap: live(
            () => unawaited(
              showChatFolderSheet(
                context,
                controller: controller,
                folder: folder,
              ),
            ),
          ),
        ),
        if (folder != null && status != null)
          ChatDraftChip(
            key: const ValueKey('cwf150-branch-chip'),
            leading: const Icon(HIcons.call_split_rounded),
            label: _branchName(strings, status),
            semanticsLabel: strings.cwf150Branch(_branchName(strings, status)),
            onTap: live(
              () => unawaited(
                showChatBranchSheet(
                  context,
                  controller: controller,
                  folder: folder,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// The folder chip's words (v60-B): the folder's own name, or, for the
/// server's default, the short «Carpeta por defecto».
String chatFolderChipLabel(Strings strings, String? folder) {
  if (folder == null) return strings.chatEmptyDefaultFolder;
  final parts = folder
      .split(RegExp(r'[/\\]'))
      .where((part) => part.isNotEmpty)
      .toList();
  return parts.isEmpty ? shortServerPath(folder) : parts.last;
}
