// «Cambios» as the owner approved it on 6 Dec (mock m1472, section 2): one
// screen, opened from the ⋯ menu, with the filter «Este hilo | Todos los
// hilos» (no chip per agent); the files with what was added and removed
// and their totals; a tap opens a file's diff in its own row, read only;
// «Pedir cambios al agente» and nothing that saves or discards (the agent
// saves). Its two empty states say, in a person's words, that the thread
// changed nothing or that the folder does not use git.
//
// Its changes are what is not saved yet (`git status`): the header, the
// list and the chat's badge count those and nothing else, without what
// git lists but holds no change ([isGitReviewNoise]: unfollowed
// `.hermes/`, `.worktrees/`). What the branch saved against its base is another
// thing and is said apart, under its own name, never added to them. Both
// are read from the server's Git (`/api/git/*`); a copy on another
// computer through the plugin's `work.git`, which only knows what is not
// saved yet: there, that is all it shows.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../design/hicons.dart';
import '../design/page.dart' show HermesActionButton;
import '../design/tokens.dart';
import '../feedback/feedback_policy.dart';
import '../models/connection.dart';
import '../models/git_review.dart';
import '../services/desktop_control_gateway.dart';
import '../services/git_review_controller.dart'
    show GitReviewPhase, GitStatusCache;
import '../services/git_review_gateway.dart';
import '../services/screen_snapshots.dart';
import '../theme/app_theme.dart';
import '../theme/hermes_tokens.dart' show HermesIcon;
import '../utils/server_path.dart' show serverPathBaseName;
import '../widgets/console_loader.dart';
import '../widgets/hermes_premium_ui.dart'
    show HermesSegment, HermesSegmentedControl, showHermesConfirmDialog;
import '../work_hermes/work_git_init.dart'
    show WorkGitInit, WorkGitInitNoGit, WorkGitInitNoShell, sshWorkGitInit;
import 'git_cambios_parts.dart'
    show GitRepoSection, GitRepoSections, gitInHermesHome;
import 'git_review_screen.dart'
    show GitConflictLine, GitStateMessage, gitFailureText;

/// One place whose changes «Cambios» lists: a thread's copy, or the
/// chat's own folder.
final class GitCambiosSource {
  const GitCambiosSource({
    required this.id,
    required this.repoPath,
    this.gateway,
    this.thread = false,
    this.label = '',
    this.branch,
    this.committed = true,
    this.onAsk,
    this.sections = const [],
    this.onChooseFolder,
    this.findGitInit,
    this.createRepo = false,
    this.statusKey,
  });

  /// The thread's id (or the chat's own key): the rows' keys.
  final String id;
  final String repoPath;

  /// Who reads it; null: the view's own [GitCambiosView.git].
  final HermesGitReviewGateway? gateway;

  /// A thread's copy; false: the chat's own folder. Its title is never
  /// shown: the server names threads with internal names («1468 L16…»),
  /// which m1472 takes out of the screen.
  final bool thread;

  /// Who made it (its agent): under each of its files in «Todos los
  /// hilos».
  final String label;

  /// The branch as the thread says; null: the one its Git reads.
  final String? branch;

  /// Also reads what the branch saved against its base (the `branch`
  /// scope). `work.git` cannot.
  final bool committed;

  /// «Pedir cambios al agente»: where the owner asks the thread's agent.
  final VoidCallback? onAsk;

  /// Rows of its repository under the files (its pull requests and
  /// issues, which open to be reviewed).
  final List<GitRepoSection> sections;

  /// No repository: the chat's folder sheet.
  final VoidCallback? onChooseFolder;

  /// No repository: how this server makes [repoPath] one (its SSH
  /// profile); null asks for this server's own.
  final Future<WorkGitInit?> Function()? findGitInit;

  /// The folder may become a repository from here (never Hermes's own
  /// home, nor a read-only session or server).
  final bool createRepo;

  /// Where [GitStatusCache] keeps what is read of it, for the chat's
  /// badge; null: [repoPath] (a copy on another computer has a key of its
  /// own, never this server's folder of the same path).
  final String? statusKey;
}

/// «Cambios» over [sources]: [hereId] is «Este hilo», all of them «Todos
/// los hilos».
class GitCambiosView extends StatefulWidget {
  const GitCambiosView({
    required this.connectionId,
    required this.sources,
    required this.hereId,
    this.git,
    this.onOpenTerminal,
    this.snapshotConnection,
    this.snapshotProfile = '',
    super.key,
  });

  final String connectionId;
  final List<GitCambiosSource> sources;
  final String hereId;

  /// Where what each source reads is kept on this phone, so the next
  /// opening (after a relaunch too) paints it at once and reads behind
  /// ([ScreenSnapshots]); null keeps nothing.
  final SavedConnection? snapshotConnection;

  /// The chat's profile: what is kept under one profile is never painted
  /// under another.
  final String snapshotProfile;

  /// The client of the sources without their own.
  final HermesGitReviewGateway? git;

  /// Opens the terminal over the chat when a file has unresolved conflicts
  /// (the conflicts' line, which the former screen already had).
  final VoidCallback? onOpenTerminal;

  @override
  State<GitCambiosView> createState() => _GitCambiosViewState();
}

/// One file: not saved yet, or saved on its branch against its base.
final class _Change {
  _Change(this.source, this.scope, this.file);

  final GitCambiosSource source;
  final GitReviewScope scope;
  final GitReviewFile file;

  String get path => file.path;
  int get added => file.added;
  int get removed => file.removed;

  /// Its row's key: the same path saved on the branch is another row.
  String get key => scope == GitReviewScope.branch
      ? '${source.id}-$path\nsaved'
      : '${source.id}-$path';
}

/// What was read of one source.
final class _Read {
  _Read(this.source);

  GitCambiosSource source;
  GitReviewPhase phase = GitReviewPhase.loading;
  GitRepoStatus? status;

  /// What is not saved yet: the changes.
  List<_Change> changes = const [];

  /// What the branch saved against its base, said apart.
  List<_Change> saved = const [];
  Object? failure;
  int seq = 0;

  /// What is shown came from the phone ([GitCambiosView.snapshotConnection])
  /// and no read of this opening has confirmed it yet.
  bool fromKept = false;

  /// A read after a confirmed one failed: what is shown stays, with a line
  /// that says so.
  Object? refreshFailure;
}

/// What «Cambios» keeps of one source: its status (null: not a
/// repository) and the files of both lists. Paths and counts only.
final class _Kept {
  const _Kept(this.status, this.changes, this.saved);

  final GitRepoStatus? status;
  final List<GitReviewFile> changes;
  final List<GitReviewFile> saved;
}

const _keptKind = ScreenSnapshotKind<_Kept>(
  'git_changes',
  encode: _encodeKept,
  decode: _decodeKept,
);

Object? _encodeKept(_Kept kept) {
  final status = kept.status;
  List<Object?> files(List<GitReviewFile> rows) => [
    for (final file in rows)
      {
        'path': file.path,
        'added': file.added,
        'removed': file.removed,
        'status': file.status,
        'staged': file.staged,
      },
  ];
  return {
    'status': status == null
        ? null
        : {
            'branch': status.branch,
            'defaultBranch': status.defaultBranch,
            'detached': status.detached,
            'ahead': status.ahead,
            'behind': status.behind,
            'staged': status.staged,
            'unstaged': status.unstaged,
            'untracked': status.untracked,
            'conflicted': status.conflicted,
            'changed': status.changed,
            'dirty': status.dirty,
            'added': status.added,
            'removed': status.removed,
          },
    'changes': files(kept.changes),
    'saved': files(kept.saved),
  };
}

_Kept? _decodeKept(Object? json) {
  if (json is! Map) return null;
  final raw = json['status'];
  int n(String key) => raw is Map && raw[key] is int ? raw[key] as int : 0;
  String? text(String key) =>
      raw is Map && raw[key] is String ? raw[key] as String : null;
  List<GitReviewFile> files(Object? rows) => [
    if (rows is List)
      for (final row in rows) ?GitReviewFile.tryParse(row),
  ];
  return _Kept(
    raw is Map
        ? GitRepoStatus(
            branch: text('branch'),
            defaultBranch: text('defaultBranch'),
            detached: raw['detached'] == true,
            ahead: n('ahead'),
            behind: n('behind'),
            staged: n('staged'),
            unstaged: n('unstaged'),
            untracked: n('untracked'),
            conflicted: n('conflicted'),
            changed: n('changed'),
            dirty: n('dirty'),
            added: n('added'),
            removed: n('removed'),
          )
        : null,
    files(json['changes']),
    files(json['saved']),
  );
}

/// A file's diff in its row.
final class _Diff {
  GitReviewDiff? diff;
  Object? failure;
}

class _GitCambiosViewState extends State<GitCambiosView> {
  final Map<String, _Read> _reads = {};
  final Set<String> _open = {};
  final Map<String, _Diff> _diffs = {};
  bool _all = false;

  /// [GitCambiosSource.findGitInit] answered for a folder (null: it
  /// cannot be made a repository from here).
  final Map<String, WorkGitInit?> _inits = {};

  static String _readKey(GitCambiosSource source) =>
      '${source.id}\n${source.repoPath}';

  HermesGitReviewGateway? _gitOf(GitCambiosSource source) =>
      source.gateway ?? widget.git;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(GitCambiosView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  /// A read for each new source, the newest description for each known
  /// one, and none for those gone.
  void _sync() {
    final keys = <String>{};
    for (final source in widget.sources) {
      final key = _readKey(source);
      keys.add(key);
      final known = _reads[key];
      if (known != null) {
        known.source = source;
        continue;
      }
      final read = _reads[key] = _Read(source);
      _paintKept(read);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(_reads[key], read)) unawaited(_load(read));
      });
    }
    _reads.removeWhere((key, _) => !keys.contains(key));
  }

  /// Where [source]'s kept read lives within the chat's connection and
  /// profile: its folder, or its copy's own key.
  static String _keptScope(GitCambiosSource source) =>
      source.statusKey ?? source.repoPath;

  /// The source's kept read, on this very frame when this process holds
  /// it, else as soon as the phone gives it (while nothing else is shown).
  /// Desktop paints its review atoms the same way and shows its skeleton
  /// only with no files (app/right-sidebar/review/index.tsx:73).
  void _paintKept(_Read read) {
    final connection = widget.snapshotConnection;
    if (connection == null) return;
    final profile = widget.snapshotProfile;
    final scope = _keptScope(read.source);
    final kept = ScreenSnapshots.peek(
      _keptKind,
      connection,
      profile,
      scope: scope,
    );
    if (kept != null) {
      _applyKept(read, kept);
      return;
    }
    unawaited(
      ScreenSnapshots.load(_keptKind, connection, profile, scope: scope).then((
        kept,
      ) {
        if (kept == null ||
            !mounted ||
            !identical(_reads[_readKey(read.source)], read) ||
            read.phase != GitReviewPhase.loading) {
          return;
        }
        setState(() => _applyKept(read, kept));
      }),
    );
  }

  void _applyKept(_Read read, _Kept kept) {
    List<_Change> of(GitReviewScope scope, List<GitReviewFile> files) => [
      for (final file in files)
        if (!file.noise) _Change(read.source, scope, file),
    ]..sort((a, b) => a.path.compareTo(b.path));
    read
      ..status = kept.status
      ..changes = of(GitReviewScope.uncommitted, kept.changes)
      ..saved = of(GitReviewScope.branch, kept.saved)
      ..phase = kept.status == null
          ? GitReviewPhase.notRepo
          : GitReviewPhase.ready
      ..fromKept = true;
  }

  void _keep(GitCambiosSource source, _Kept kept) {
    final connection = widget.snapshotConnection;
    if (connection == null) return;
    ScreenSnapshots.save(
      _keptKind,
      connection,
      widget.snapshotProfile,
      kept,
      scope: _keptScope(source),
    );
  }

  /// A failed read: the first of this opening shows its failure as before
  /// (what was kept is no proof the server answers); after a confirmed
  /// read, what is shown stays and a line says the refresh failed.
  void _failed(_Read read, Object failure, GitReviewPhase phase) {
    final confirmed =
        !read.fromKept &&
        (read.phase == GitReviewPhase.ready ||
            read.phase == GitReviewPhase.notRepo) &&
        phase == GitReviewPhase.failed;
    if (confirmed) {
      read.refreshFailure = failure;
      return;
    }
    if (read.fromKept) {
      // Nothing of what was kept is shown as read: not even its branch.
      read
        ..status = null
        ..changes = const []
        ..saved = const [];
    }
    read
      ..fromKept = false
      ..refreshFailure = null
      ..failure = failure
      ..phase = phase;
  }

  Future<void> _load(_Read read) async {
    final seq = ++read.seq;
    final source = read.source;
    final git = _gitOf(source);
    bool stale() => !mounted || seq != read.seq;
    if (git == null || git.gitReviewKnownUnsupported) {
      setState(() => read.phase = GitReviewPhase.unsupported);
      return;
    }
    // The chat's badge, its header and the panels follow this read.
    final cache = GitStatusCache.instance;
    final cacheKey = source.statusKey ?? source.repoPath;
    final ticket = cache.beginRead(widget.connectionId, cacheKey);
    // The status and both lists are asked at once (the owner, 8 dic: they were
    // two trips in series before a file showed). Desktop opens its review
    // with `review.list` alone (store/review.ts:233); the server answers a
    // folder that is not a repository with an empty list (web_git.py:288).
    final unsaved = git.gitReviewList(source.repoPath);
    // A server or a copy without the branch scope has nothing saved to
    // say: only what is not saved yet.
    final saved = source.committed
        ? git
              .gitReviewList(source.repoPath, scope: GitReviewScope.branch)
              .then<GitReviewList?>((list) => list, onError: (_) => null)
        : Future<GitReviewList?>.value();
    final lists = Future.wait<GitReviewList?>([saved, unsaved]);
    // Read only when the status says it is a repository; otherwise their
    // failure is nobody's.
    lists.ignore();
    try {
      final status = await git.gitRepoStatus(source.repoPath);
      if (stale()) return;
      cache.recordRead(ticket, widget.connectionId, cacheKey, status);
      if (status == null) {
        read
          ..status = null
          ..changes = const []
          ..saved = const []
          ..fromKept = false
          ..refreshFailure = null
          ..phase = GitReviewPhase.notRepo;
        _keep(source, const _Kept(null, [], []));
        if (source.createRepo) unawaited(_askGitInit(source));
        return;
      }
      final listed = await lists;
      if (stale()) return;
      List<_Change> of(GitReviewScope scope, GitReviewList? list) => [
        for (final file in list?.files ?? const <GitReviewFile>[])
          if (!file.noise) _Change(source, scope, file),
      ]..sort((a, b) => a.path.compareTo(b.path));
      read
        ..status = status
        ..changes = of(GitReviewScope.uncommitted, listed[1])
        ..saved = of(GitReviewScope.branch, listed[0])
        ..failure = null
        ..fromKept = false
        ..refreshFailure = null
        ..phase = GitReviewPhase.ready;
      _keep(
        source,
        _Kept(
          status,
          [for (final change in read.changes) change.file],
          [for (final change in read.saved) change.file],
        ),
      );
      // A diff read before shows the files as they are now.
      _diffs.removeWhere((key, _) => key.startsWith('${source.id}-'));
      for (final change in [...read.changes, ...read.saved]) {
        if (_open.contains(change.key)) unawaited(_loadDiff(change));
      }
    } on DesktopControlFailure catch (failure) {
      if (stale()) return;
      _failed(
        read,
        failure,
        failure.kind == DesktopControlFailureKind.unsupported
            ? GitReviewPhase.unsupported
            : GitReviewPhase.failed,
      );
    } on Object catch (error) {
      if (stale()) return;
      _failed(read, error, GitReviewPhase.failed);
    } finally {
      if (!stale()) setState(() {});
    }
  }

  Future<void> _refresh() =>
      Future.wait([for (final read in _reads.values) _load(read)]);

  Future<void> _askGitInit(GitCambiosSource source) async {
    if (_inits.containsKey(source.repoPath)) return;
    _inits[source.repoPath] = null;
    final find =
        source.findGitInit ??
        () => sshWorkGitInit(context, widget.connectionId);
    WorkGitInit? init;
    try {
      init = await find();
    } on Object {
      init = null;
    }
    if (mounted) setState(() => _inits[source.repoPath] = init);
  }

  /// «Crear repositorio»: one sentence of what is made, then `git init`
  /// over SSH and the folder read again (work_git_init.dart).
  Future<void> _createRepo(_Read read, WorkGitInit init) async {
    final s = Strings.of(context);
    final path = read.source.repoPath;
    final sure = await showHermesConfirmDialog(
      context: context,
      title: s.hilGitCreateRepo,
      message: s.hilGitCreateRepoBody(path),
      confirmLabel: s.hilGitCreateRepo,
      cancelLabel: s.commonCancel,
    );
    if (!sure || !mounted) return;
    final sink = AppFeedback.of(context);
    String? failed;
    try {
      await init(path);
    } on WorkGitInitNoGit {
      failed = '${s.hilGitCreateRepoFailed}\n${s.hilGitCreateRepoNoGit}';
    } on WorkGitInitNoShell {
      failed = '${s.hilGitCreateRepoFailed}\n${s.hilGitCreateRepoNoSh}';
    } on Object {
      // A run that timed out may have made it all the same: read again.
    }
    if (failed != null) {
      sink.notify(FeedbackKind.error, failed);
      return;
    }
    if (!mounted) return;
    await _load(read);
    if (mounted && read.phase == GitReviewPhase.notRepo) {
      sink.notify(FeedbackKind.error, s.hilGitCreateRepoNotSeen);
    }
  }

  void _toggle(_Change change) {
    setState(() {
      if (!_open.remove(change.key)) _open.add(change.key);
    });
    if (_open.contains(change.key) && !_diffs.containsKey(change.key)) {
      unawaited(_loadDiff(change));
    }
  }

  /// [change]'s diff, in its own scope.
  Future<void> _loadDiff(_Change change) async {
    final shown = _diffs[change.key] = _Diff();
    final git = _gitOf(change.source);
    try {
      if (git == null) throw StateError('no git');
      shown.diff = await git.gitReviewDiff(
        change.source.repoPath,
        change.file,
        scope: change.scope,
      );
    } on Object catch (error) {
      shown.failure = error;
    }
    if (mounted && identical(_diffs[change.key], shown)) setState(() {});
  }

  _Read? get _here {
    for (final read in _reads.values) {
      if (read.source.id == widget.hereId) return read;
    }
    return _reads.values.firstOrNull;
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final here = _here;
    if (here == null) return const SizedBox.shrink();
    final noGit = here.phase == GitReviewPhase.notRepo;
    // With other threads, «Todos los hilos» stays reachable even when this
    // one's folder does not use git. By design (m1472) the filter is only
    // there with a thread: the chat's own folder alone (no thread copy in
    // it, or a server without Hilos) has nothing to filter, and «Pedir
    // cambios al agente» is a thread's ([GitCambiosSource.onAsk]: it opens
    // that thread), never the folder's.
    final filter = here.source.thread || widget.sources.length > 1;
    final all = filter && _all;
    final reads = all ? _reads.values.toList() : [here];
    final ready = [
      for (final read in reads)
        if (read.phase == GitReviewPhase.ready) read,
    ];
    final changes = [for (final read in ready) ...read.changes];
    final saved = [for (final read in ready) ...read.saved];
    // The base the branch is read against, when its sources agree on one.
    final bases = {
      for (final read in ready)
        if (read.saved.isNotEmpty) read.status?.defaultBranch,
    };
    final base = bases.length == 1 ? bases.single : null;
    final loading =
        changes.isEmpty &&
        saved.isEmpty &&
        reads.any((read) => read.phase == GitReviewPhase.loading);
    final failed = !all && here.phase == GitReviewPhase.failed;
    final unsupported = !all && here.phase == GitReviewPhase.unsupported;
    final conflicts = here.status?.conflicted ?? 0;
    Widget card(_Change change) => _FileCard(
      key: ValueKey('cambios-file-${change.key}'),
      change: change,
      who: all && widget.sources.length > 1 ? change.source.label : '',
      open: _open.contains(change.key),
      diff: _diffs[change.key],
      onTap: () => _toggle(change),
    );
    final refreshFailure = all ? null : here.refreshFailure;
    final children = <Widget>[
      _place(context, here),
      if (refreshFailure != null)
        Padding(
          key: const ValueKey('cambios-stale'),
          padding: const EdgeInsets.only(bottom: HermesSpace.x2),
          child: Text(
            s.projectsCenterStaleView(gitFailureText(refreshFailure, s)),
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: Theme.of(context).hermes.textSecondary),
          ),
        ),
      if (!all && conflicts > 0)
        Padding(
          padding: const EdgeInsets.only(top: HermesSpace.x2),
          child: GitConflictLine(
            count: conflicts,
            onOpenTerminal: widget.onOpenTerminal,
          ),
        ),
      if (filter)
        Padding(
          key: const ValueKey('cambios-filter'),
          padding: const EdgeInsets.only(bottom: HermesSpace.x2),
          child: HermesSegmentedControl<bool>(
            value: _all,
            semanticLabel: s.ghtPanelTitle,
            onChanged: (value) => setState(() => _all = value),
            segments: [
              HermesSegment(
                key: const ValueKey('cambios-filter-here'),
                value: false,
                label: s.cmbThisThread,
              ),
              HermesSegment(
                key: const ValueKey('cambios-filter-all'),
                value: true,
                label: s.cmbAllThreads,
              ),
            ],
          ),
        ),
      if (noGit && !all)
        _noGit(context, here)
      else if (loading)
        const Padding(
          padding: EdgeInsets.only(top: HermesSpace.x8),
          child: Center(child: ConsoleLoader.medium()),
        )
      else if (failed)
        GitStateMessage(
          key: const ValueKey('cambios-failed'),
          text: gitFailureText(here.failure ?? Object(), s),
          onRetry: () => _load(here),
        )
      else if (unsupported)
        GitStateMessage(
          key: const ValueKey('cambios-unsupported'),
          icon: HIcons.cloud_off_outlined,
          title: s.gitFailureUnsupported,
          text: s.ghtUnsupportedBody,
        )
      else if (changes.isEmpty && saved.isEmpty)
        _Empty(
          key: ValueKey(all ? 'cambios-all-clean' : 'cambios-thread-clean'),
          icon: HIcons.check_rounded,
          title: all ? s.cmbAllClean : s.cmbThreadClean,
          body: s.cmbThreadCleanBody,
        )
      else ...[
        if (changes.isNotEmpty) ...[
          _Totals(
            name: 'cambios-total',
            label: s.cmbFilesChanged(changes.length),
            changes: changes,
          ),
          for (final change in changes) card(change),
        ],
        if (saved.isNotEmpty) ...[
          _Totals(
            name: 'cambios-saved',
            label: base == null
                ? s.cmbSavedFilesNoBase(saved.length)
                : s.cmbSavedFiles(saved.length, base),
            changes: saved,
          ),
          for (final change in saved) card(change),
        ],
      ],
      if (!noGit && !all && here.source.onAsk != null)
        Padding(
          padding: const EdgeInsets.only(top: HermesSpace.x3),
          child: HermesActionButton(
            key: const ValueKey('cambios-ask'),
            label: s.cmbAskAgent,
            onPressed: here.source.onAsk,
          ),
        ),
      if (!noGit && !all && here.source.sections.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: HermesSpace.x3),
          child: GitRepoSections(sections: here.source.sections),
        ),
    ];
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        key: const ValueKey('cambios-view'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(
          HermesSpace.inset,
          HermesSpace.x2,
          HermesSpace.inset,
          HermesSpace.x6,
        ),
        children: children,
      ),
    );
  }

  /// A thread's «Rama …» (never its internal name), or «Carpeta «…» ·
  /// rama …» for the chat's own folder.
  Widget _place(BuildContext context, _Read here) {
    final s = Strings.of(context);
    final source = here.source;
    final status = here.status;
    final raw =
        source.branch ??
        (status == null || status.detached ? null : status.branch);
    final branch = raw == null || raw.isEmpty ? null : raw;
    final String text;
    if (source.thread) {
      if (branch == null) return const SizedBox(height: HermesSpace.x2);
      text = s.hilBranchUnsaved(branch, 0);
    } else {
      final place = s.cmbPlaceFolder(serverPathBaseName(source.repoPath));
      text = branch == null ? place : '$place · ${s.cmbPlaceBranch(branch)}';
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        HermesSpace.x1,
        0,
        HermesSpace.x1,
        HermesSpace.x2,
      ),
      child: Text(
        text,
        key: const ValueKey('cambios-place'),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: HermesType.support.copyWith(
          color: Theme.of(context).hermes.textSecondary,
        ),
      ),
    );
  }

  Widget _noGit(BuildContext context, _Read here) {
    final s = Strings.of(context);
    final source = here.source;
    final git = _gitOf(source);
    final init = _inits[source.repoPath];
    final create =
        init != null &&
            source.createRepo &&
            (git?.gitWritesAllowed ?? false) &&
            !gitInHermesHome(source.repoPath)
        ? () => unawaited(_createRepo(here, init))
        : null;
    final choose = source.onChooseFolder;
    return _Empty(
      key: const ValueKey('cambios-no-git'),
      icon: HIcons.folder_off_outlined,
      title: s.cmbNoGit,
      body: s.cmbNoGitBody,
      actions: [
        if (create != null)
          HermesActionButton(
            key: const ValueKey('git-no-repo-create'),
            primary: true,
            label: s.hilGitCreateRepo,
            onPressed: create,
          ),
        if (choose != null)
          HermesActionButton(
            key: const ValueKey('git-no-repo-folder-pick'),
            label: s.cmbChooseFolder,
            onPressed: choose,
          ),
      ],
    );
  }
}

/// An empty state: its glyph, what happened and one short sentence.
class _Empty extends StatelessWidget {
  const _Empty({
    required this.icon,
    required this.title,
    required this.body,
    this.actions = const [],
    super.key,
  });

  final IconData icon;
  final String title;
  final String body;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        HermesSpace.x4,
        HermesSpace.x8 * 2,
        HermesSpace.x4,
        HermesSpace.x4,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Icon(icon, size: HermesIcon.lg, color: colors.textTertiary),
          const SizedBox(height: HermesSpace.x3),
          Semantics(
            header: true,
            child: Text(
              title,
              textAlign: TextAlign.center,
              style: HermesType.title.copyWith(color: colors.textPrimary),
            ),
          ),
          const SizedBox(height: HermesSpace.x2),
          Text(
            body,
            textAlign: TextAlign.center,
            style: HermesType.text.copyWith(color: colors.textSecondary),
          ),
          for (final action in actions) ...[
            const SizedBox(height: HermesSpace.x3),
            action,
          ],
        ],
      ),
    );
  }
}

TextStyle _mono(Color color, {double size = HermesType.valueSize}) => TextStyle(
  fontFamily: HermesType.monoFamily,
  fontSize: size,
  fontFeatures: const [FontFeature.tabularFigures()],
  color: color,
);

/// «+A −R», both always (a file only added still says «−0»).
class _Counts extends StatelessWidget {
  const _Counts({
    required this.added,
    required this.removed,
    this.addedKey,
    this.removedKey,
  });

  final int added;
  final int removed;
  final Key? addedKey;
  final Key? removedKey;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('+$added', key: addedKey, style: _mono(colors.success)),
        const SizedBox(width: HermesSpace.x1),
        Text('−$removed', key: removedKey, style: _mono(colors.error)),
      ],
    );
  }
}

/// What a list of files is («N archivos cambiados», or what the branch
/// saved) with its totals; [name] keys it and its counts.
class _Totals extends StatelessWidget {
  const _Totals({
    required this.name,
    required this.label,
    required this.changes,
  });

  final String name;
  final String label;
  final List<_Change> changes;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final added = changes.fold<int>(0, (n, change) => n + change.added);
    final removed = changes.fold<int>(0, (n, change) => n + change.removed);
    return Padding(
      key: ValueKey(name),
      padding: const EdgeInsets.fromLTRB(
        HermesSpace.x1,
        HermesSpace.x2,
        HermesSpace.x1,
        HermesSpace.x2,
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: HermesType.support.copyWith(color: colors.textTertiary),
            ),
          ),
          _Counts(
            added: added,
            removed: removed,
            addedKey: ValueKey('$name-added'),
            removedKey: ValueKey('$name-removed'),
          ),
        ],
      ),
    );
  }
}

/// One file: its path and its counts; open, its diff under them.
class _FileCard extends StatelessWidget {
  const _FileCard({
    required this.change,
    required this.who,
    required this.open,
    required this.diff,
    required this.onTap,
    super.key,
  });

  final _Change change;

  /// Who changed it, in «Todos los hilos»; empty otherwise.
  final String who;
  final bool open;
  final _Diff? diff;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final radius = BorderRadius.circular(HermesRadius.row);
    return Padding(
      padding: const EdgeInsets.only(bottom: HermesSpace.x2 - 2),
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: radius,
          border: Border.all(color: colors.divider),
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: ColoredBox(
            color: colors.surface,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  button: true,
                  expanded: open,
                  child: InkWell(
                    onTap: onTap,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: HermesSpace.tap,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: HermesSpace.x3,
                          vertical: HermesSpace.x2,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    change.path,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: _mono(
                                      colors.textPrimary,
                                      size: HermesType.supportSize,
                                    ),
                                  ),
                                  if (who.isNotEmpty)
                                    Text(
                                      who,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: HermesType.caption.copyWith(
                                        color: colors.textTertiary,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(width: HermesSpace.x2),
                            _Counts(
                              added: change.added,
                              removed: change.removed,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                if (open) _InlineDiff(diff: diff),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A diff inside its file's row, read only: its lines in mono, what was
/// added and removed tinted, as many as the row may hold.
class _InlineDiff extends StatelessWidget {
  const _InlineDiff({required this.diff});

  final _Diff? diff;

  /// Lines drawn in a row; the rest is said, not drawn.
  static const int maxLines = 400;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final shown = diff;
    final value = shown?.diff;
    final failure = shown?.failure;
    final style = _mono(colors.textPrimary, size: HermesType.captionSize);
    Widget note(String text) => Padding(
      padding: const EdgeInsets.all(HermesSpace.x3),
      child: Text(text, style: style.copyWith(color: colors.textTertiary)),
    );
    final Widget body;
    if (failure != null) {
      body = note(gitFailureText(failure, s));
    } else if (value == null) {
      body = const Padding(
        padding: EdgeInsets.all(HermesSpace.x3),
        child: Center(child: ConsoleLoader.small()),
      );
    } else if (value.binary) {
      body = note(s.gitDiffBinary);
    } else if (value.lines.isEmpty) {
      body = note(value.tooLarge ? s.gitDiffTooLarge : s.gitNoDiff);
    } else {
      final lines = value.lines.take(maxLines);
      body = SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(vertical: HermesSpace.x2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final line in lines) _line(line, style, colors),
            if (value.lines.length > maxLines || value.tooLarge)
              note(s.gitDiffTooLarge),
          ],
        ),
      );
    }
    return DecoratedBox(
      key: const ValueKey('cambios-diff'),
      decoration: BoxDecoration(
        color: colors.surfaceVariant,
        border: Border(top: BorderSide(color: colors.divider)),
      ),
      child: body,
    );
  }

  Widget _line(GitDiffLine line, TextStyle style, HermesThemeColors colors) {
    final (background, sign, ink) = switch (line.kind) {
      GitDiffLineKind.added => (
        colors.success.withValues(alpha: 0.12),
        '+ ',
        colors.success,
      ),
      GitDiffLineKind.removed => (
        colors.error.withValues(alpha: 0.12),
        '- ',
        colors.error,
      ),
      GitDiffLineKind.hunk => (null, '', colors.textTertiary),
      GitDiffLineKind.note => (null, '', colors.textTertiary),
      GitDiffLineKind.context => (null, '  ', colors.textSecondary),
    };
    return Container(
      color: background,
      padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x3),
      child: Text(
        '$sign${line.text}',
        maxLines: 1,
        softWrap: false,
        style: style.copyWith(color: ink, height: 1.55),
      ),
    );
  }
}
