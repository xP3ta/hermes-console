// The pieces of the one «Cambios» (v31, owner's decisions of 1 Dec):
// «Repositorio» with Commits · Ramas · Pull requests · Issues folded
// with their counts (v31-c2, c5), «Todo al día» (v31-c6), the chat
// without a repository (v31-c7) and the line that says the agent saves
// (v31-c2: no «Guardar» in agent mode).
library;

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../design/hicons.dart';
import '../design/list.dart' show HermesSectionHeader;
import '../design/page.dart' show HermesActionButton;
import '../design/tokens.dart' show HermesSpace, HermesType;
import '../models/desktop_control_center.dart'
    show ProjectGitBaseBranch, ProjectGitBranch, ProjectWorktreeResult;
import '../models/git_hub.dart';
import '../models/git_review.dart';
import '../services/git_hub_gateway.dart';
import '../services/session_pull_requests.dart' show PullRequestList;
import '../theme/app_theme.dart';
import '../theme/hermes_tokens.dart' show HermesIcon;
import 'git_review_screen.dart' show GitFilesCard;

/// One folded row of «Repositorio»: its glyph, its name and its count.
/// With [items] a tap opens them in place (v31-c5); with [onOpen] a tap
/// opens their own page; with [onItem] each item opens its own (L10: a
/// pull request or an issue, to review it).
final class GitRepoSection {
  const GitRepoSection({
    required this.id,
    required this.icon,
    required this.label,
    this.count,
    this.more = false,
    this.items = const [],
    this.onOpen,
    this.onItem,
  });

  /// `commits`, `branches`, `prs` or `issues`: the row's key.
  final String id;
  final IconData icon;
  final String label;

  /// Null while it is not known.
  final int? count;

  /// There are more than [count] (one page read): «30+».
  final bool more;
  final List<String> items;
  final VoidCallback? onOpen;

  /// Opens the [items] at that index.
  final ValueChanged<int>? onItem;
}

/// A thread's separate copy whose files join the chat's own list in
/// «Todo el chat» (v31-c2), each row under its agent's [mark].
final class GitCopySource {
  const GitCopySource({
    required this.id,
    required this.repoPath,
    required this.label,
    required this.mark,
  });

  /// The thread's id: the rows' keys.
  final String id;
  final String repoPath;

  /// Who made it: the agent's name (and the thread's, with two).
  final String label;
  final Widget mark;
}

/// «Repositorio»: the folded rows in one card, under their header.
class GitRepoSections extends StatefulWidget {
  const GitRepoSections({required this.sections, super.key});

  final List<GitRepoSection> sections;

  @override
  State<GitRepoSections> createState() => _GitRepoSectionsState();
}

class _GitRepoSectionsState extends State<GitRepoSections> {
  final Set<String> _open = {};

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final rows = <Widget>[];
    for (final section in widget.sections) {
      final open = _open.contains(section.id);
      final count = section.count;
      final canFold = section.items.isNotEmpty;
      final tap =
          section.onOpen ??
          (canFold
              ? () => setState(() {
                  if (!_open.remove(section.id)) _open.add(section.id);
                })
              : null);
      if (rows.isNotEmpty) {
        rows.add(Divider(height: 1, color: colors.divider));
      }
      rows.add(
        InkWell(
          key: ValueKey('git-repo-${section.id}'),
          onTap: tap,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: HermesSpace.x4,
              vertical: HermesSpace.x3,
            ),
            child: Row(
              children: [
                Icon(
                  section.icon,
                  size: HermesIcon.sm,
                  color: colors.textTertiary,
                ),
                const SizedBox(width: HermesSpace.x4),
                Expanded(
                  child: Text(
                    section.label,
                    style: HermesType.body.copyWith(color: colors.textPrimary),
                  ),
                ),
                if (count != null)
                  Text(
                    section.more ? '$count+' : '$count',
                    key: ValueKey('git-repo-${section.id}-count'),
                    style: HermesType.support.copyWith(
                      color: colors.textTertiary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                const SizedBox(width: HermesSpace.x2),
                Icon(
                  open ? HIcons.expand_more_rounded : HIcons.chevron_right,
                  size: HermesIcon.sm,
                  color: colors.textTertiary,
                ),
              ],
            ),
          ),
        ),
      );
      if (open) {
        final onItem = section.onItem;
        for (final (index, item) in section.items.indexed) {
          rows.add(Divider(height: 1, color: colors.divider));
          final text = Text(
            item,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: HermesType.text.copyWith(color: colors.textSecondary),
          );
          const padding = EdgeInsets.fromLTRB(
            HermesSpace.x4 * 2 + HermesIcon.sm,
            HermesSpace.x3,
            HermesSpace.x4,
            HermesSpace.x3,
          );
          rows.add(
            onItem == null
                ? Padding(
                    key: ValueKey('git-repo-${section.id}-$index'),
                    padding: padding,
                    child: text,
                  )
                : InkWell(
                    key: ValueKey('git-repo-${section.id}-$index'),
                    onTap: () => onItem(index),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: HermesSpace.tap,
                      ),
                      child: Padding(
                        padding: padding.copyWith(right: HermesSpace.x2),
                        child: Row(
                          children: [
                            Expanded(child: text),
                            const SizedBox(width: HermesSpace.x2),
                            Icon(
                              HIcons.chevron_right,
                              size: HermesIcon.sm,
                              color: colors.textTertiary,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
          );
        }
      }
    }
    return Column(
      key: const ValueKey('git-repo-sections'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        HermesSectionHeader(
          Strings.of(context).cmbRepository,
          padding: const EdgeInsets.fromLTRB(
            HermesSpace.inset + HermesSpace.x2,
            HermesSpace.x3,
            HermesSpace.inset,
            HermesSpace.x1,
          ),
        ),
        GitFilesCard(
          child: Column(mainAxisSize: MainAxisSize.min, children: rows),
        ),
      ],
    );
  }
}

/// «Lo guarda el agente y lo cuenta en el chat; aquí solo se mira.»
class GitAgentSavesNote extends StatelessWidget {
  const GitAgentSavesNote({super.key});

  @override
  Widget build(BuildContext context) => Padding(
    key: const ValueKey('git-agent-saves'),
    padding: const EdgeInsets.fromLTRB(
      HermesSpace.inset + HermesSpace.x2,
      HermesSpace.x2,
      HermesSpace.inset,
      HermesSpace.x4,
    ),
    child: Text(
      Strings.of(context).cmbAgentSaves,
      style: HermesType.support.copyWith(
        color: Theme.of(context).hermes.textTertiary,
      ),
    ),
  );
}

/// «Todo al día» (v31-c6): nothing left to save, in a card.
class GitUpToDate extends StatelessWidget {
  const GitUpToDate({this.branch, super.key});

  /// Where the last save went; null when not known.
  final String? branch;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final branch = this.branch;
    return GitFilesCard(
      child: Padding(
        key: const ValueKey('git-up-to-date'),
        padding: const EdgeInsets.all(HermesSpace.x5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              HIcons.check_rounded,
              size: HermesIcon.md,
              color: colors.textTertiary,
            ),
            const SizedBox(height: HermesSpace.x3),
            Text(
              s.cmbUpToDate,
              textAlign: TextAlign.center,
              style: HermesType.title.copyWith(color: colors.textPrimary),
            ),
            const SizedBox(height: HermesSpace.x1),
            Text(
              branch == null ? s.cmbUpToDateBody : s.cmbUpToDateOn(branch),
              textAlign: TextAlign.center,
              style: HermesType.text.copyWith(color: colors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}

/// [path] is Hermes's own home (`~/.hermes`) or inside it: its state,
/// never a project, so «Cambios» never offers to make it a repository
/// (L10, el propietario 5 Dec).
bool gitInHermesHome(String path) =>
    path.split('/').any((segment) => segment == '.hermes');

/// The chat works in no repository (v31-c7): what the panel will show,
/// the chat's folder when it has one, and what can be done from here:
/// make that folder a repository (over SSH) or choose another folder.
class GitNoRepoView extends StatelessWidget {
  const GitNoRepoView({
    this.folder,
    this.onCreateRepo,
    this.onChooseFolder,
    this.thread = false,
    super.key,
  });

  final String? folder;

  /// A thread's folder, not the chat's: «Esta carpeta no usa git» (m1472)
  /// and the path, as the thread's own view said.
  final bool thread;
  final VoidCallback? onCreateRepo;
  final VoidCallback? onChooseFolder;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final folder = this.folder;
    final create = onCreateRepo;
    final choose = onChooseFolder;
    return SingleChildScrollView(
      key: const ValueKey('git-no-repo'),
      padding: const EdgeInsets.fromLTRB(
        HermesSpace.x6,
        HermesSpace.x8,
        HermesSpace.x6,
        HermesSpace.x6,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Icon(
            HIcons.menu_book_outlined,
            size: HermesIcon.lg,
            color: colors.textTertiary,
          ),
          const SizedBox(height: HermesSpace.x3),
          Semantics(
            header: true,
            child: Text(
              thread ? s.cmbNoGit : s.cmbNoRepoTitle,
              textAlign: TextAlign.center,
              style: HermesType.title.copyWith(color: colors.textPrimary),
            ),
          ),
          const SizedBox(height: HermesSpace.x1),
          Text(
            thread ? s.cmbNoGitBody : s.cmbNoRepoBody,
            textAlign: TextAlign.center,
            style: HermesType.text.copyWith(color: colors.textSecondary),
          ),
          if (folder != null) ...[
            const SizedBox(height: HermesSpace.x4),
            Text(
              thread ? folder : s.cmbNoRepoFolder(folder),
              key: const ValueKey('git-no-repo-folder'),
              textAlign: TextAlign.center,
              style: HermesType.text.copyWith(color: colors.textSecondary),
            ),
          ],
          if (create != null || choose != null) ...[
            const SizedBox(height: HermesSpace.x5),
            if (create != null)
              HermesActionButton(
                key: const ValueKey('git-no-repo-create'),
                primary: true,
                label: s.hilGitCreateRepo,
                onPressed: create,
              ),
            if (create != null && choose != null)
              const SizedBox(height: HermesSpace.x2),
            if (choose != null)
              HermesActionButton(
                key: const ValueKey('git-no-repo-folder-pick'),
                label: s.cmbChooseFolder,
                onPressed: choose,
              ),
          ],
        ],
      ),
    );
  }
}

/// One call of the plugin's `work.git` for a thread on another computer
/// (§10.9): [op] is `list`, `diff`, `commit`, `push` or `revert`.
typedef GitRemoteRun =
    Future<Map<String, dynamic>> Function(
      String op, {
      String? file,
      String? message,
      String? scope,
    });

/// A thread's copy on an SSH computer, read and written through the
/// plugin's `work.git` (carril cambios r2, G1): the one «Cambios» panel
/// ([GitHubScreen]) draws it as a copy of this server. The plugin lists
/// only the changes not saved yet and does not stage a file on its own
/// (its commit adds everything when nothing is staged); what it cannot
/// ask fails with [UnsupportedError], never an invented answer.
final class GitRemoteCopy implements HermesGitHubGateway {
  GitRemoteCopy(this.run, {this.branch, this.writes = true});

  final GitRemoteRun run;

  /// The thread's branch, as the thread says (`work.git` has no status).
  final String? branch;

  final bool writes;

  Never _no(String what) => throw UnsupportedError('work.git: $what');

  @override
  bool get gitWritesAllowed => writes;

  @override
  bool get gitReviewKnownUnsupported => false;

  /// What `work.git` can say of the folder: its branch and its changes.
  @override
  Future<GitRepoStatus?> gitRepoStatus(String repoPath) async {
    final files = (await gitReviewList(repoPath)).files;
    return GitRepoStatus(
      branch: branch,
      changed: files.where((file) => !file.noise).length,
      dirty: files.length,
    );
  }

  @override
  Future<GitReviewList> gitReviewList(
    String repoPath, {
    GitReviewScope scope = GitReviewScope.uncommitted,
  }) async {
    if (scope != GitReviewScope.uncommitted) _no('scope ${scope.wire}');
    return GitReviewList.fromJson(await run('list', scope: scope.wire));
  }

  @override
  Future<GitReviewDiff> gitReviewDiff(
    String repoPath,
    GitReviewFile file, {
    GitReviewScope scope = GitReviewScope.uncommitted,
  }) async {
    if (scope != GitReviewScope.uncommitted) _no('scope ${scope.wire}');
    final json = await run('diff', file: file.path, scope: scope.wire);
    final diff = json['diff'];
    return parseGitDiff(diff is String ? diff : '');
  }

  @override
  Future<void> gitCommit(String repoPath, String message) =>
      run('commit', message: message);

  @override
  Future<void> gitCommitAndPush(String repoPath, String message) async {
    await run('commit', message: message);
    await run('push');
  }

  @override
  Future<void> gitPush(String repoPath) => run('push');

  @override
  Future<void> gitRevert(String repoPath, {String? file}) =>
      run('revert', file: file);

  @override
  Future<GitGhAuth> gitGhAuth({bool refresh = false}) async =>
      const GitGhAuth(available: false, authenticated: false);

  @override
  Future<GitShipInfo> gitShipInfo(String repoPath) async =>
      const GitShipInfo(ghReady: false);

  @override
  Future<GitCommitContext> gitCommitContext(String repoPath) async =>
      const GitCommitContext();

  @override
  Future<void> gitStage(String repoPath, String file) => _no('stage');

  @override
  Future<void> gitUnstage(String repoPath, String file) => _no('unstage');

  @override
  Future<void> gitStageAll(String repoPath) => _no('stage');

  @override
  Future<void> gitUnstageAll(String repoPath) => _no('unstage');

  @override
  Future<List<GitWorktree>> gitWorktrees(String repoPath) => _no('worktrees');

  @override
  Future<List<ProjectGitBranch>> gitBranches(String repoPath) =>
      _no('branches');

  @override
  Future<List<ProjectGitBaseBranch>> gitBaseBranches(String repoPath) =>
      _no('branches');

  @override
  Future<PullRequestList> gitPullRequests(
    String repoPath, {
    required List<String> branches,
  }) => _no('pull requests');

  @override
  Future<GitCreatedPullRequest> gitCreatePullRequest(String repoPath) =>
      _no('pull requests');

  @override
  Future<ProjectWorktreeResult> gitWorktreeAdd(
    String repoPath, {
    String? branch,
    String? base,
    String? existingBranch,
  }) => _no('worktrees');

  @override
  Future<void> gitWorktreeRemove(
    String repoPath,
    String worktreePath, {
    bool force = false,
  }) => _no('worktrees');

  @override
  Future<void> gitBranchSwitch(String repoPath, String branch) =>
      _no('branches');
}
