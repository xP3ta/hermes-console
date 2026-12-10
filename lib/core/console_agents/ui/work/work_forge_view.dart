// «Pull requests» and «Issues» beside «Cambios» (mock f9, f10): the server's
// own `gh`/`glab`, through the plugin (§10.10). Reading is free; every write
// says where it goes and waits for a yes, and merging asks for the app lock
// too. «Trabajar» turns an item into a thread.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../../main.dart' show HermesAppState;
import '../../../design/hicons.dart';
import '../../../design/modal.dart';
import '../../../design/tokens.dart'
    show HermesPaneScale, HermesRadius, HermesSpace, HermesType;
import '../../../models/connection.dart';
import '../../../models/git_review.dart';
import '../../../screens/git_review_screen.dart' show GitDiffCount, GitDiffView;
import '../../../screens/lock_screen.dart';
import '../../../services/app_lock.dart';
import '../../../services/screen_snapshots.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/console_loader.dart';
import '../../../widgets/hermes_app_bar.dart' show HermesAppBar;
import '../../../widgets/hermes_premium_ui.dart';
import '../../console_agents_errors.dart';
import '../../console_agents_hub.dart';
import '../../console_agents_work_client.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import '../agents_texts.dart';
import 'work_actions.dart';
import 'work_clone_sheet.dart';
import 'work_connections_screen.dart';
import 'work_new_sheet.dart';
import 'work_texts.dart';

/// Test seam: the app lock asked before a merge.
@visibleForTesting
AppLockService? debugWorkAppLock;

/// Brand names, written the same in every language.
const Map<String, String> workForgeNames = {
  'github': 'GitHub',
  'gitlab': 'GitLab',
};

String workForgeName(String source) => workForgeNames[source] ?? source;

/// Where a forge call reads its repository (§10.22): the thread itself
/// ([work], word `forges_work`: its worktree or folder, also on an SSH
/// computer) when the server says it can, else the server [folder].
({String? folder, String? work}) workForgePlace(
  WorkFeed feed, {
  required String folder,
  String? work,
}) => work != null && feed.supports(WorkFeature.forgesWork)
    ? (folder: null, work: work)
    : (folder: folder, work: null);

/// The files of the thread's own pull request (mock f10, «Archivos»), read
/// from the server's git, for a server without `pr_files` (§10.22): there the
/// plugin does not give a pull request's files, so only the one whose branch
/// is the thread's can be listed: its branch against its base, as «Cambios»
/// does. With `pr_files` every pull request lists its files ([WorkPrFilesView]).
abstract interface class WorkPrFiles {
  /// The number of the pull request of the thread's branch, or null.
  Future<int?> ownNumber();

  /// The branch's files against its base.
  Future<List<GitReviewFile>> files();

  Future<GitReviewDiff> diff(GitReviewFile file);
}

/// «Trabajar» in the chat's «Cambios» (the owner, 7 Dec): asks the chat's agent
/// to create the thread for [item], with [note] (e.g. the failed checks)
/// added. No agent is chosen here and no «Nuevo hilo» opens.
typedef WorkInChat = Future<void> Function(ForgeItem item, {String? note});

enum _CambiosTab { changes, prs, issues }

/// [changes] alone, or with the «Pull requests» and «Issues» tabs when the
/// server offers them.
class WorkCambios extends StatefulWidget {
  const WorkCambios({
    required this.changes,
    required this.connection,
    required this.feed,
    required this.folder,
    this.hub,
    this.work,
    this.prFiles,
    this.onShowingChanges,
    super.key,
  });

  final Widget changes;
  final SavedConnection connection;
  final WorkFeed feed;
  final String folder;
  final ConsoleAgentsHub? hub;

  /// The thread these changes belong to, if any.
  final Work? work;

  /// The files of the thread's own pull request, when they can be read.
  final WorkPrFiles? prFiles;

  /// Told when the tab changes: true while the changes are the one shown
  /// (the thread's save row belongs to them, not to PR or Issues).
  final ValueChanged<bool>? onShowingChanges;

  @override
  State<WorkCambios> createState() => _WorkCambiosState();
}

class _WorkCambiosState extends State<WorkCambios> {
  _CambiosTab _tab = _CambiosTab.changes;

  /// The changes keep what they read when the other tabs appear.
  final _changesKey = GlobalKey();

  /// Tabs already opened: only those exist (and keep what they read).
  final Set<_CambiosTab> _opened = {_CambiosTab.changes};
  int? _issues;
  bool _moreIssues = false;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.feed,
    builder: (context, _) {
      final changes = KeyedSubtree(key: _changesKey, child: widget.changes);
      if (!widget.feed.supports(WorkFeature.issues)) return changes;
      final s = Strings.of(context);
      final count = _issues;
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              HermesSpace.x3,
              0,
              HermesSpace.x3,
              HermesSpace.x1,
            ),
            child: HermesSegmentedControl<_CambiosTab>(
              key: const ValueKey('work-cambios-tabs'),
              // The pane's one segmented control, at the common scale.
              minSegmentHeight: HermesPaneScale.segment,
              // Each label whole, «Issues · 12+» too (m1474).
              fitLabels: true,
              value: _tab,
              onChanged: (tab) {
                setState(() {
                  _tab = tab;
                  _opened.add(tab);
                });
                widget.onShowingChanges?.call(tab == _CambiosTab.changes);
              },
              segments: [
                HermesSegment(
                  key: const ValueKey('work-tab-changes'),
                  value: _CambiosTab.changes,
                  label: s.hilChanges,
                ),
                HermesSegment(
                  key: const ValueKey('work-tab-prs'),
                  value: _CambiosTab.prs,
                  label: s.hilTabPrs,
                ),
                HermesSegment(
                  key: const ValueKey('work-tab-issues'),
                  value: _CambiosTab.issues,
                  label: count == null
                      ? s.hilTabIssues
                      : s.hilTabIssuesCount(_moreIssues ? '$count+' : '$count'),
                  compactLabel: s.hilTabIssues,
                ),
              ],
            ),
          ),
          Expanded(
            child: IndexedStack(
              index: _tab.index,
              sizing: StackFit.expand,
              children: [
                changes,
                for (final tab in [_CambiosTab.prs, _CambiosTab.issues])
                  if (_opened.contains(tab))
                    WorkForgeList(
                      key: ValueKey(
                        'work-forge-${tab.name}-${widget.connection.id}-'
                        '${widget.work?.host.id ?? 'local'}-${widget.folder}',
                      ),
                      connection: widget.connection,
                      feed: widget.feed,
                      folder: widget.folder,
                      workId: widget.work?.id,
                      host: widget.work?.host.isSsh == true
                          ? widget.work!.host.id
                          : null,
                      hub: widget.hub,
                      prFiles: widget.prFiles,
                      kind: tab == _CambiosTab.prs ? 'prs' : 'issues',
                      onCount: tab == _CambiosTab.issues
                          ? (count, more) {
                              if (!mounted) return;
                              setState(() {
                                _issues = count;
                                _moreIssues = more;
                              });
                            }
                          : null,
                    )
                  else
                    const SizedBox.shrink(),
              ],
            ),
          ),
        ],
      );
    },
  );
}

/// The issues or pull requests of a folder's repository.
class WorkForgeList extends StatefulWidget {
  const WorkForgeList({
    required this.connection,
    required this.feed,
    required this.folder,
    required this.kind,
    this.hub,
    this.onCount,
    this.prFiles,
    this.workId,
    this.host,
    this.repo,
    this.repoUrl = '',
    this.source = 'github',
    this.inChat = false,
    this.workInChat,
    this.snapshotProfile,
    super.key,
  });

  final SavedConnection connection;
  final WorkFeed feed;
  final String folder;

  /// The chat's profile: its open items are kept on the phone under it
  /// ([ScreenSnapshots]), so the next opening, after a relaunch too,
  /// paints them at once and reads behind. Null keeps nothing.
  final String? snapshotProfile;

  /// The chat's «Cambios» (m1474): the repository and its forge come from
  /// the selector above (no «GitHub ▾» here), the filter is one «Abiertas
  /// ▾», and «Trabajar», also on a pull request, is [workInChat].
  final bool inChat;

  /// «Trabajar» in the chat: its agent creates the thread. Without it the
  /// chat's rows have no «Trabajar».
  final WorkInChat? workInChat;

  /// The repository by name (`owner/name`, word `repos`), from «Conectores»:
  /// sent instead of [folder] and [workId], and the forge is [source].
  final String? repo;

  /// [repo]'s `https` address (`repos.list` `url`): «Trabajar» clones it.
  final String repoUrl;

  /// The forge read first (`github` or `gitlab`); with [repo], the only one.
  final String source;

  /// The thread whose repository this is: sent instead of [folder] when the
  /// server reads forges by thread (`forges_work`, §10.22).
  final String? workId;

  /// The SSH computer of that thread ([folder] is there), or null for this
  /// server: «Trabajar» then starts the new thread on that computer.
  final String? host;

  /// `issues` or `prs`.
  final String kind;
  final ConsoleAgentsHub? hub;

  /// The thread's own pull request's files ([WorkPrFiles]).
  final WorkPrFiles? prFiles;

  /// The open items read, and whether there are more.
  final void Function(int count, bool more)? onCount;

  @override
  State<WorkForgeList> createState() => _WorkForgeListState();
}

class _WorkForgeListState extends State<WorkForgeList> {
  static const List<String> _baseFilters = [
    'open',
    'assigned',
    'created',
    'mentioned',
  ];

  /// «Cerradas» only where the server reads them (`issues_closed`, §10.22;
  /// for pull requests: closed or merged).
  List<String> get _filters => [
    ..._baseFilters,
    if (widget.feed.supports(WorkFeature.issuesClosed)) 'closed',
  ];

  ({String? folder, String? work}) get _place => widget.repo != null
      ? (folder: null, work: null)
      : workForgePlace(widget.feed, folder: widget.folder, work: widget.workId);

  late String _source = widget.source;
  String _filter = 'open';
  final List<ForgeItem> _items = [];
  int _page = 0;
  bool _more = false;
  bool _loading = true;
  bool _opening = false;
  Object? _error;
  int _generation = 0;

  /// [_items] came from the phone and no read of this opening has
  /// confirmed them yet.
  bool _fromKept = false;

  /// A refresh after a confirmed read failed: the items stay, a line says
  /// so.
  Object? _refreshFailure;

  bool get _prs => widget.kind == 'prs';

  /// Where its open items are kept: the list, its forge and repository,
  /// and the folder or thread it reads.
  String get _keptScope =>
      '${widget.kind}|$_source|${widget.repo ?? ''}|'
      '${widget.folder}|${widget.workId ?? ''}';

  @override
  void initState() {
    super.initState();
    final profile = widget.snapshotProfile;
    final kept = profile == null
        ? null
        : ScreenSnapshots.peek(
            _keptItems,
            widget.connection,
            profile,
            scope: _keptScope,
          );
    if (kept != null) _showKept(kept);
    unawaited(_load(reset: true, keepShown: kept != null));
    if (kept == null && profile != null) {
      final generation = _generation;
      unawaited(
        ScreenSnapshots.load(
          _keptItems,
          widget.connection,
          profile,
          scope: _keptScope,
        ).then((kept) {
          if (kept == null ||
              !mounted ||
              generation != _generation ||
              !_loading ||
              _items.isNotEmpty ||
              _error != null) {
            return;
          }
          setState(() => _showKept(kept));
        }),
      );
    }
  }

  void _showKept(_KeptItems kept) {
    _items.addAll(kept.items);
    _more = kept.more;
    _fromKept = true;
  }

  /// [keepShown]: the same list read again (opening on what was kept, or
  /// pulled down): what is shown stays until the answer replaces it.
  Future<void> _load({bool reset = false, bool keepShown = false}) async {
    final generation = reset ? ++_generation : _generation;
    final page = reset ? 0 : _page + 1;
    setState(() {
      _loading = true;
      _error = null;
      if (reset && !keepShown) {
        _items.clear();
        _fromKept = false;
        _refreshFailure = null;
      }
    });
    try {
      final result = await widget.feed.run(
        (client) => client.listIssues(
          folder: _place.folder,
          work: _place.work,
          repo: widget.repo,
          source: _source,
          kind: widget.kind,
          filter: _filter,
          page: page,
        ),
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _page = page;
        if (reset) _items.clear();
        _items.addAll(result.items);
        _more = result.more;
        _loading = false;
        _fromKept = false;
        _refreshFailure = null;
      });
      if (_filter == 'open') widget.onCount?.call(_items.length, _more);
      final profile = widget.snapshotProfile;
      if (reset && _filter == 'open' && profile != null) {
        ScreenSnapshots.save(
          _keptItems,
          widget.connection,
          profile,
          _KeptItems(List.of(_items), _more),
          scope: _keptScope,
        );
      }
    } on Object catch (error) {
      if (!mounted || generation != _generation) return;
      // Items this opening read stay on a failed refresh, with a line;
      // kept ones are no proof the forge answers: a failed first read
      // shows its failure as before.
      if (keepShown && !_fromKept && _items.isNotEmpty) {
        setState(() {
          _refreshFailure = error;
          _loading = false;
        });
        return;
      }
      setState(() {
        if (_fromKept) {
          _items.clear();
          _fromKept = false;
        }
        _error = error;
        _loading = false;
      });
    }
  }

  Future<void> _pickSource() async {
    final source = await showHermesOptions<String>(
      context: context,
      title: Strings.of(context).hilForgeSource,
      selected: _source,
      surfaceKey: const ValueKey('work-forge-sources'),
      options: [
        for (final source in workForgeNames.keys)
          HermesOption(
            key: ValueKey('work-forge-source-$source'),
            value: source,
            label: workForgeName(source),
          ),
      ],
    );
    if (source == null || source == _source || !mounted) return;
    _source = source;
    unawaited(_load(reset: true));
  }

  void _setFilter(String filter) {
    if (filter == _filter) return;
    _filter = filter;
    unawaited(_load(reset: true));
  }

  Future<void> _work(ForgeItem item) async {
    if (_opening) return;
    _opening = true;
    try {
      if (widget.workInChat case final ask?) {
        await ask(item);
        return;
      }
      final detail = await widget.feed.run(
        (client) => client.viewIssue(
          folder: _place.folder,
          work: _place.work,
          repo: widget.repo,
          source: _source,
          kind: widget.kind,
          number: item.number,
        ),
      );
      if (!mounted) return;
      await startWorkFromForgeItem(
        context,
        connection: widget.connection,
        feed: widget.feed,
        hub: widget.hub,
        folder: widget.folder,
        host: widget.host,
        item: item,
        brief: detail.body,
        cloneUrl: widget.repo == null ? null : widget.repoUrl,
      );
    } on Object catch (error) {
      if (mounted) showWorkError(context, error);
    } finally {
      _opening = false;
    }
  }

  /// «Abiertas ▾» (m1474): the filters as one menu.
  Future<void> _pickFilter() async {
    final s = Strings.of(context);
    final filter = await showHermesOptions<String>(
      context: context,
      title: _filterLabel(s, _filter),
      selected: _filter,
      surfaceKey: const ValueKey('work-forge-filters'),
      options: [
        for (final filter in _filters)
          HermesOption(
            key: ValueKey('work-forge-filter-$filter'),
            value: filter,
            label: _filterLabel(s, filter),
          ),
      ],
    );
    if (filter != null && mounted) _setFilter(filter);
  }

  Future<void> _newIssue() async {
    final s = Strings.of(context);
    final title = TextEditingController();
    final body = TextEditingController();
    final saved = await showHermesFormDialog<bool>(
      context: context,
      title: s.hilNewIssue,
      message: s.hilPublishNote(workForgeName(_source)),
      useRootNavigator: true,
      surfaceKey: const ValueKey('work-new-issue'),
      body: (context, setState) => DisposeControllersOnUnmount(
        controllers: [title, body],
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const ValueKey('work-new-issue-title'),
              controller: title,
              autofocus: true,
              maxLength: 256,
              decoration: InputDecoration(labelText: s.hilIssueTitle),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: HermesSpace.x2),
            TextField(
              key: const ValueKey('work-new-issue-body'),
              controller: body,
              maxLength: 8000,
              minLines: 3,
              maxLines: 6,
              decoration: InputDecoration(labelText: s.hilIssueBody),
            ),
          ],
        ),
      ),
      enabled: (save) => !save || title.text.trim().isNotEmpty,
      actions: [
        HermesDialogAction(
          label: s.commonCancel,
          value: false,
          style: HermesDialogActionStyle.cancel,
        ),
        HermesDialogAction(
          key: const ValueKey('work-new-issue-create'),
          label: s.hilCreate,
          value: true,
        ),
      ],
    );
    if (saved != true || !mounted) return;
    final newTitle = title.text.trim();
    final newBody = body.text.trim();
    try {
      await widget.feed.run(
        (client) => client.createIssue(
          folder: _place.folder,
          work: _place.work,
          repo: widget.repo,
          source: _source,
          title: newTitle,
          body: newBody,
        ),
      );
      if (!mounted) return;
      showWorkNotice(context, s.hilPublished);
      await _load(reset: true);
    } on Object catch (error) {
      if (mounted) showWorkError(context, error);
    }
  }

  String _filterLabel(Strings s, String filter) => switch (filter) {
    'assigned' => s.hilFilterAssigned,
    'created' => s.hilFilterCreated,
    'mentioned' => s.hilFilterMentioned,
    'closed' => s.hilGFilterClosed,
    _ => s.hilFilterOpen,
  };

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final write = !widget.connection.readOnly;
    // No GitHub or GitLab remote (28 Nov smoke test, 21.png): nothing to
    // filter, retry or publish to.
    final noRemote = _items.isEmpty && workForgeNoRemote(_error);
    return Column(
      children: [
        if (!noRemote && widget.inChat)
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton(
              key: const ValueKey('work-forge-filter'),
              style: const ButtonStyle(
                minimumSize: WidgetStatePropertyAll(
                  Size(HermesSpace.tap, HermesSpace.tap),
                ),
              ),
              onPressed: _pickFilter,
              child: Text('${_filterLabel(s, _filter)} ▾'),
            ),
          )
        else if (!noRemote)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x3),
            child: Row(
              children: [
                if (widget.repo == null)
                  TextButton(
                    key: const ValueKey('work-forge-source'),
                    style: const ButtonStyle(
                      minimumSize: WidgetStatePropertyAll(
                        Size(HermesSpace.tap, HermesSpace.tap),
                      ),
                    ),
                    onPressed: _pickSource,
                    child: Text('${workForgeName(_source)} ▾'),
                  ),
                for (final filter in _filters)
                  Padding(
                    padding: const EdgeInsets.only(left: HermesSpace.x2),
                    child: ChoiceChip(
                      key: ValueKey('work-forge-filter-$filter'),
                      materialTapTargetSize: MaterialTapTargetSize.padded,
                      label: Text(_filterLabel(s, filter)),
                      selected: _filter == filter,
                      onSelected: (_) => _setFilter(filter),
                    ),
                  ),
              ],
            ),
          ),
        Expanded(child: _body(context)),
        if (!_prs && write && !noRemote)
          Padding(
            padding: const EdgeInsets.all(HermesSpace.x2),
            child: OutlinedButton.icon(
              key: const ValueKey('work-new-issue-open'),
              style: const ButtonStyle(
                minimumSize: WidgetStatePropertyAll(
                  Size.fromHeight(HermesSpace.tap),
                ),
              ),
              onPressed: _newIssue,
              icon: const Icon(HIcons.add_rounded, size: 18),
              label: Text(s.hilNewIssue),
            ),
          ),
      ],
    );
  }

  Widget _body(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final error = _error;
    if (error != null && _items.isEmpty) {
      return WorkForgeFailure(
        error: error,
        onRetry: () => _load(reset: true),
        onConnections: () =>
            openWorkConnections(context, widget.connection, hub: widget.hub),
      );
    }
    if (_items.isEmpty) {
      if (_loading) return const Center(child: ConsoleLoader.medium());
      return Center(
        key: const ValueKey('work-forge-empty'),
        child: Text(
          s.hilNoItems,
          style: HermesType.text.copyWith(color: colors.textSecondary),
        ),
      );
    }
    final stale = _refreshFailure;
    final list = RefreshIndicator(
      onRefresh: () => _load(reset: true, keepShown: true),
      child: ListView.builder(
        key: ValueKey('work-forge-list-${widget.kind}'),
        itemCount: _items.length + (_more ? 1 : 0),
        itemBuilder: (context, index) {
          if (index == _items.length) {
            return TextButton(
              key: const ValueKey('work-forge-more'),
              onPressed: _loading ? null : () => _load(),
              child: Text(s.hilLoadMore),
            );
          }
          final item = _items[index];
          return _ForgeRow(
            item: item,
            onOpen: () async {
              await Navigator.of(context).push<void>(
                MaterialPageRoute<void>(
                  builder: (_) => WorkForgeDetailScreen(
                    connection: widget.connection,
                    feed: widget.feed,
                    hub: widget.hub,
                    folder: widget.folder,
                    workId: widget.workId,
                    host: widget.host,
                    repo: widget.repo,
                    repoUrl: widget.repoUrl,
                    source: _source,
                    kind: widget.kind,
                    item: item,
                    prFiles: widget.prFiles,
                    inChat: widget.inChat,
                    workInChat: widget.workInChat,
                  ),
                ),
              );
            },
            dot: widget.inChat,
            // A kept row may be closed by now: no work on it until read.
            onWork:
                (_prs && !widget.inChat) ||
                    (widget.inChat && widget.workInChat == null) ||
                    widget.connection.readOnly ||
                    _fromKept
                ? null
                : () => _work(item),
          );
        },
      ),
    );
    if (stale == null) return list;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          key: const ValueKey('work-forge-stale'),
          padding: const EdgeInsets.fromLTRB(
            HermesSpace.x3,
            HermesSpace.x1,
            HermesSpace.x3,
            HermesSpace.x1,
          ),
          child: Text(
            s.projectsCenterStaleView(AgentsTexts.of(context).error(stale)),
            style: HermesType.text.copyWith(color: colors.textSecondary),
          ),
        ),
        Expanded(child: list),
      ],
    );
  }
}

/// `not_a_repo` from a forge method: the plugin says it when the folder has
/// no GitHub or GitLab remote (`forges.py` `repo_of`, `methods.py`), a git
/// repository or not, so in the forge tabs it is never «no es un repositorio
/// git».
bool workForgeNoRemote(Object? error) =>
    error is ConsoleAgentsRpcException &&
    error.reason == ConsoleAgentsRpcReason.notARepo;

/// Why a repository could not be read, with the way to fix a missing sign-in.
/// A folder with no GitHub or GitLab remote says so, with nothing to retry.
class WorkForgeFailure extends StatelessWidget {
  const WorkForgeFailure({
    required this.error,
    required this.onRetry,
    required this.onConnections,
    super.key,
  });

  final Object error;
  final VoidCallback onRetry;
  final VoidCallback onConnections;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final noRemote = workForgeNoRemote(error);
    return Center(
      key: ValueKey(noRemote ? 'work-forge-no-remote' : 'work-forge-error'),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(HermesSpace.x6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (noRemote) ...[
              Icon(HIcons.cloud_off_outlined, color: colors.textTertiary),
              const SizedBox(height: HermesSpace.x2),
            ],
            Text(
              noRemote
                  ? s.hilForgeNoRemote
                  : AgentsTexts.of(context).error(error),
              textAlign: TextAlign.center,
              style: HermesType.text.copyWith(color: colors.textSecondary),
            ),
            if (!noRemote) ...[
              const SizedBox(height: HermesSpace.x3),
              Wrap(
                spacing: HermesSpace.x2,
                runSpacing: HermesSpace.x2,
                alignment: WrapAlignment.center,
                children: [
                  OutlinedButton(
                    onPressed: onRetry,
                    child: Text(s.commonRetry),
                  ),
                  TextButton(
                    key: const ValueKey('work-forge-connections'),
                    onPressed: onConnections,
                    child: Text(s.hilConnections),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ForgeRow extends StatelessWidget {
  const _ForgeRow({
    required this.item,
    required this.onOpen,
    this.onWork,
    this.dot = false,
  });

  final ForgeItem item;
  final VoidCallback onOpen;
  final VoidCallback? onWork;

  /// The state's dot at the left (m1474, the chat's «Cambios»).
  final bool dot;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final t = WorkTexts.of(context);
    final colors = Theme.of(context).hermes;
    final checks = item.checks;
    final detail = [
      '#${item.number}',
      if (item.author.isNotEmpty) item.author,
      if (item.updated != null) t.ago(item.updated!, DateTime.now()),
      for (final label in item.labels.take(3)) label.name,
    ].join(' · ');
    return InkWell(
      key: ValueKey('work-forge-item-${item.number}'),
      onTap: onOpen,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: HermesSpace.tap),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: HermesSpace.x4,
            vertical: HermesSpace.x2,
          ),
          child: Row(
            children: [
              // Open, failing its checks, or closed (mock m1474).
              if (dot)
                Container(
                  key: ValueKey('work-forge-dot-${item.number}'),
                  width: 9,
                  height: 9,
                  margin: const EdgeInsetsDirectional.only(end: HermesSpace.x3),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: !item.open
                        ? colors.textTertiary
                        : checks != null && checks.failed > 0
                        ? colors.error
                        : colors.success,
                  ),
                ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: HermesType.body.copyWith(
                        color: colors.textPrimary,
                      ),
                    ),
                    Text(
                      detail,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: HermesType.support.copyWith(
                        color: colors.textSecondary,
                      ),
                    ),
                    if (checks != null && checks.total > 0)
                      Text(
                        s.hilChecksSummary(
                          checks.passed,
                          checks.failed,
                          checks.pending,
                        ),
                        style: HermesType.support.copyWith(
                          color: checks.failed > 0
                              ? colors.error
                              : colors.textSecondary,
                        ),
                      ),
                  ],
                ),
              ),
              if (onWork != null)
                TextButton(
                  key: ValueKey('work-forge-work-${item.number}'),
                  style: const ButtonStyle(
                    minimumSize: WidgetStatePropertyAll(
                      Size(HermesSpace.tap, HermesSpace.tap),
                    ),
                  ),
                  onPressed: onWork,
                  child: Text(s.hilWorkOnIt),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Opens the new-thread sheet filled with an issue or pull request. With
/// [cloneUrl] (an issue of a repository read by name, PROTOCOL §10.28) the
/// repository is cloned on this server first (`repos.clone`, the clone
/// sheet) and the thread works in that folder.
Future<void> startWorkFromForgeItem(
  BuildContext context, {
  required SavedConnection connection,
  required WorkFeed feed,
  required String folder,
  required ForgeItem item,
  required String brief,
  ConsoleAgentsHub? hub,
  String? host,
  String? cloneUrl,
}) async {
  // A repository by name without its address: the sheet asks for a folder.
  if (cloneUrl != null && cloneUrl.isNotEmpty) {
    final cloned = feed.supports(WorkFeature.clone)
        ? await showWorkClone(context, feed: feed, url: cloneUrl)
        : null;
    if (!context.mounted) return;
    // Without a clone the sheet asks for the folder, as for any thread.
    if (cloned != null) folder = cloned;
    if (cloned == null && feed.supports(WorkFeature.clone)) return;
  }
  final ref = '#${item.number}';
  // An issue read from a thread on an SSH computer is worked there, in that
  // thread's folder: never a folder of this server (§10.22).
  await showNewWork(
    context,
    connection,
    feed,
    hub: hub,
    host: host,
    // A repository picked by name has no folder here yet: the sheet asks
    // for one (or a clone) as for any new thread.
    folder: folder.isEmpty ? null : folder,
    title: item.title,
    brief: brief.trim().isEmpty ? item.title : brief.trim(),
    origin: WorkOrigin(
      kind: 'issue',
      url: item.url,
      ref: ref,
      title: item.title,
    ),
  );
}

/// One issue or pull request (mock f10): what it says, its files, its
/// checks and its comments. The service does not give a pull request's
/// files: those of the thread's own one come from the server's git
/// ([WorkPrFiles]); any other is shown in the browser.
class WorkForgeDetailScreen extends StatefulWidget {
  const WorkForgeDetailScreen({
    required this.connection,
    required this.feed,
    required this.folder,
    required this.source,
    required this.kind,
    required this.item,
    this.hub,
    this.prFiles,
    this.workId,
    this.host,
    this.repo,
    this.repoUrl = '',
    this.inChat = false,
    this.workInChat,
    super.key,
  });

  final WorkPrFiles? prFiles;
  final String repoUrl;

  /// As [WorkForgeList.inChat]: «Pedir cambios», «Aprobar» and «Trabajar
  /// en esta PR» (mock m1474 3), and every «Trabajar» is [workInChat].
  final bool inChat;

  /// As [WorkForgeList.workInChat].
  final WorkInChat? workInChat;

  /// As [WorkForgeList.workId], [WorkForgeList.host] and [WorkForgeList.repo].
  final String? workId;
  final String? host;
  final String? repo;

  final SavedConnection connection;
  final WorkFeed feed;
  final ConsoleAgentsHub? hub;
  final String folder;
  final String source;
  final String kind;
  final ForgeItem item;

  @override
  State<WorkForgeDetailScreen> createState() => _WorkForgeDetailScreenState();
}

enum _DetailTab { summary, files, comments }

class _WorkForgeDetailScreenState extends State<WorkForgeDetailScreen> {
  ForgeDetail? _detail;
  Object? _error;
  _DetailTab _tab = _DetailTab.summary;
  bool _busy = false;

  /// Approved from here: «Aprobar» is not offered twice.
  bool _approved = false;

  /// The server's plugin has no `prs.review` (-32601): the review buttons
  /// go, the rest of the screen stays.
  bool _noReview = false;

  bool get _prs => widget.kind == 'prs';
  String get _forge => workForgeName(widget.source);

  ({String? folder, String? work}) get _place => widget.repo != null
      ? (folder: null, work: null)
      : workForgePlace(widget.feed, folder: widget.folder, work: widget.workId);

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final detail = await widget.feed.run(
        (client) => client.viewIssue(
          folder: _place.folder,
          work: _place.work,
          repo: widget.repo,
          source: widget.source,
          kind: widget.kind,
          number: widget.item.number,
        ),
      );
      if (mounted) setState(() => _detail = detail);
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  Future<void> _comment() async {
    final s = Strings.of(context);
    final text = await showWorkTextDialog(
      context,
      title: s.hilComment,
      confirmLabel: s.hilPublish,
      message: s.hilPublishNote(_forge),
      hint: s.hilCommentHint,
      maxLength: 8000,
    );
    if (text == null || !mounted) return;
    await _write(() async {
      await widget.feed.run(
        (client) => client.commentIssue(
          folder: _place.folder,
          work: _place.work,
          repo: widget.repo,
          source: widget.source,
          kind: widget.kind,
          number: widget.item.number,
          body: text,
        ),
      );
    }, s.hilPublished);
  }

  Future<void> _merge() async {
    final s = Strings.of(context);
    final method = await showHermesOptions<String>(
      context: context,
      title: s.hilMergeTitle(widget.item.number),
      surfaceKey: const ValueKey('work-merge-method'),
      options: [
        HermesOption(
          key: const ValueKey('work-merge-merge'),
          value: 'merge',
          label: s.hilMergeCommit,
        ),
        HermesOption(
          key: const ValueKey('work-merge-squash'),
          value: 'squash',
          label: s.hilMergeSquash,
        ),
        HermesOption(
          key: const ValueKey('work-merge-rebase'),
          value: 'rebase',
          label: s.hilMergeRebase,
        ),
      ],
    );
    if (method == null || !mounted) return;
    final sure = await showHermesConfirmDialog(
      context: context,
      title: s.hilMergeTitle(widget.item.number),
      message: s.hilMergeBody(widget.item.title, _forge),
      confirmLabel: s.hilMergeConfirm,
      cancelLabel: s.commonCancel,
      destructive: true,
    );
    if (!sure || !mounted) return;
    final lock =
        debugWorkAppLock ??
        context.findAncestorStateOfType<HermesAppState>()?.appLock;
    if (lock != null) {
      final unlocked = await LockScreen.verify(
        context,
        lock,
        reason: s.hilLockReasonMerge,
      );
      if (!unlocked || !mounted) return;
    }
    await _write(() async {
      final merged = await widget.feed.run(
        (client) => client.mergePullRequest(
          folder: _place.folder,
          work: _place.work,
          repo: widget.repo,
          source: widget.source,
          number: widget.item.number,
          method: method,
        ),
      );
      if (!mounted) return;
      showWorkNotice(context, merged ? s.hilMerged : s.hilNotMerged);
    }, null);
  }

  /// «Aprobar»: a yes first, as «Fusionar…». No app lock: it does not
  /// change the code, as «Comentar».
  Future<void> _approve() async {
    final s = Strings.of(context);
    final sure = await showHermesConfirmDialog(
      context: context,
      title: s.hilApproveTitle(widget.item.number),
      message: s.hilApproveBody(widget.item.title, _forge),
      confirmLabel: s.hilApprove,
      cancelLabel: s.commonCancel,
    );
    if (!sure || !mounted) return;
    await _review('approve', '', s.hilApproved);
  }

  /// «Pedir cambios»: what should change is required. The dialog, which
  /// says it is published with the owner's account, is the yes (as
  /// «Comentar»).
  Future<void> _askChanges() async {
    final s = Strings.of(context);
    final text = await showWorkTextDialog(
      context,
      title: s.hilAskChanges,
      confirmLabel: s.hilPublish,
      message: s.hilPublishNote(_forge),
      hint: s.hilAskChangesHint,
      maxLength: 8000,
    );
    if (text == null || !mounted) return;
    await _review('request_changes', text, s.hilChangesAsked);
  }

  /// `prs.review`, without reloading the screen: a review's text is not
  /// among `issues.view`'s comments, so a reload would show nothing new.
  Future<void> _review(String event, String body, String done) async {
    if (_busy) return;
    final s = Strings.of(context);
    setState(() => _busy = true);
    try {
      await widget.feed.run(
        (client) => client.reviewPullRequest(
          folder: _place.folder,
          work: _place.work,
          repo: widget.repo,
          source: widget.source,
          number: widget.item.number,
          event: event,
          body: body,
        ),
      );
      if (!mounted) return;
      if (event == 'approve') setState(() => _approved = true);
      showWorkNotice(context, done);
    } on ConsoleAgentsRpcException catch (error) {
      if (!mounted) return;
      if (error.code == -32601) {
        setState(() => _noReview = true);
        showWorkNotice(context, s.hilReviewUnsupported);
      } else if (error.reason == ConsoleAgentsRpcReason.refused &&
          error.message.isNotEmpty) {
        // `gh`'s own line, e.g. «Can not approve your own pull request».
        showWorkNotice(context, s.hilReviewRefused(_forge, error.message));
      } else {
        showWorkError(context, error);
      }
    } on Object catch (error) {
      if (mounted) showWorkError(context, error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _write(Future<void> Function() action, String? done) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      if (!mounted) return;
      if (done != null) showWorkNotice(context, done);
      await _load();
    } on Object catch (error) {
      if (mounted) showWorkError(context, error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// «Trabajar» with [brief] as the thread's task; in the chat its agent is
  /// asked instead, with [brief] added when it says more than the item
  /// ([extra]: the failed checks).
  Future<void> _ask(String brief, {bool extra = false}) async {
    if (widget.workInChat case final ask?) {
      if (_busy) return;
      setState(() => _busy = true);
      try {
        await ask(widget.item, note: extra ? brief : null);
      } finally {
        if (mounted) setState(() => _busy = false);
      }
      return;
    }
    await startWorkFromForgeItem(
      context,
      connection: widget.connection,
      feed: widget.feed,
      hub: widget.hub,
      folder: widget.folder,
      host: widget.host,
      item: widget.item,
      brief: brief,
      cloneUrl: widget.repo == null ? null : widget.repoUrl,
    );
  }

  Future<void> _browser(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https') return;
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final detail = _detail;
    final error = _error;
    final item = detail?.item ?? widget.item;
    return Scaffold(
      appBar: HermesAppBar(
        title: Text('#${item.number}'),
        actions: [
          if (item.url.isNotEmpty)
            IconButton(
              key: const ValueKey('work-forge-browser'),
              tooltip: s.hilOpenInBrowser,
              onPressed: () => _browser(item.url),
              icon: const Icon(HIcons.open_in_new_rounded),
            ),
        ],
      ),
      body: SafeArea(
        child: detail == null
            ? error == null
                  ? const Center(child: ConsoleLoader.medium())
                  : WorkForgeFailure(
                      error: error,
                      onRetry: _load,
                      onConnections: () => openWorkConnections(
                        context,
                        widget.connection,
                        hub: widget.hub,
                      ),
                    )
            : Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: HermesSpace.x4,
                    ),
                    child: HermesSegmentedControl<_DetailTab>(
                      minSegmentHeight: HermesSpace.tap,
                      value: _tab,
                      onChanged: (tab) => setState(() => _tab = tab),
                      segments: [
                        HermesSegment(
                          key: const ValueKey('work-forge-tab-summary'),
                          value: _DetailTab.summary,
                          label: s.hilSummary,
                        ),
                        if (_prs)
                          HermesSegment(
                            key: const ValueKey('work-forge-tab-files'),
                            value: _DetailTab.files,
                            label: s.hilPPrFilesTab,
                          ),
                        HermesSegment(
                          key: const ValueKey('work-forge-tab-comments'),
                          value: _DetailTab.comments,
                          label: s.hilCommentsTab(detail.comments.length),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: switch (_tab) {
                      _DetailTab.summary => _summary(context, detail),
                      _DetailTab.files => WorkPrFilesView(
                        key: const ValueKey('work-pr-files'),
                        prFiles: widget.prFiles,
                        number: item.number,
                        feed: widget.feed,
                        source: widget.source,
                        folder: _place.folder,
                        workId: _place.work,
                        repo: widget.repo,
                        onBrowser: item.url.isEmpty
                            ? null
                            : () => _browser(item.url),
                      ),
                      _DetailTab.comments => _comments(context, detail),
                    },
                  ),
                  if (!widget.connection.readOnly) _actions(context, detail),
                ],
              ),
      ),
    );
  }

  Widget _summary(BuildContext context, ForgeDetail detail) {
    final s = Strings.of(context);
    final t = WorkTexts.of(context);
    final colors = Theme.of(context).hermes;
    final item = detail.item;
    final failed = [
      for (final check in detail.checks)
        if (check.failed) check.name,
    ];
    return ListView(
      padding: const EdgeInsets.all(HermesSpace.x4),
      children: [
        Text(
          item.title,
          style: HermesType.title.copyWith(color: colors.textPrimary),
        ),
        const SizedBox(height: HermesSpace.x1),
        Text(
          [
            if (item.author.isNotEmpty) item.author,
            if (item.updated != null) t.ago(item.updated!, DateTime.now()),
            item.open ? s.hilStateOpen : s.hilStateClosed,
          ].join(' · '),
          style: HermesType.support.copyWith(color: colors.textSecondary),
        ),
        const SizedBox(height: HermesSpace.x3),
        if (detail.checks.isNotEmpty) ...[
          Text(
            s.hilChecks,
            style: HermesType.caption.copyWith(color: colors.textSecondary),
          ),
          for (final check in detail.checks)
            ListTile(
              key: ValueKey('work-check-${check.name}'),
              contentPadding: EdgeInsets.zero,
              dense: true,
              leading: Icon(
                check.passed
                    ? HIcons.check_circle_outline_rounded
                    : check.failed
                    ? HIcons.error_outline_rounded
                    : HIcons.schedule_rounded,
                color: check.passed
                    ? colors.success
                    : check.failed
                    ? colors.error
                    : colors.textSecondary,
              ),
              title: Text(check.name),
              subtitle: Text(
                check.passed
                    ? s.hilCheckPassed
                    : check.failed
                    ? s.hilCheckFailed
                    : s.hilCheckPending,
              ),
              onTap: check.url.isEmpty ? null : () => _browser(check.url),
            ),
          if (failed.isNotEmpty && !widget.connection.readOnly)
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton(
                key: const ValueKey('work-fix-checks'),
                onPressed: () => _ask(
                  s.hilFixBrief(item.number, failed.join(', ')),
                  extra: true,
                ),
                child: Text(s.hilFixIt),
              ),
            ),
          const SizedBox(height: HermesSpace.x3),
        ],
        Container(
          padding: const EdgeInsets.all(HermesSpace.x3),
          decoration: BoxDecoration(
            color: colors.surfaceVariant,
            borderRadius: BorderRadius.circular(HermesRadius.card),
          ),
          child: SelectableText(
            detail.body.trim().isEmpty ? s.hilNoDescription : detail.body,
            style: HermesType.text.copyWith(color: colors.textPrimary),
          ),
        ),
      ],
    );
  }

  Widget _comments(BuildContext context, ForgeDetail detail) {
    final s = Strings.of(context);
    final t = WorkTexts.of(context);
    final colors = Theme.of(context).hermes;
    if (detail.comments.isEmpty) {
      return Center(
        child: Text(
          s.hilNoComments,
          style: HermesType.text.copyWith(color: colors.textSecondary),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.all(HermesSpace.x4),
      itemCount: detail.comments.length,
      itemBuilder: (context, index) {
        final comment = detail.comments[index];
        return Padding(
          padding: const EdgeInsets.only(bottom: HermesSpace.x4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                [
                  comment.author,
                  if (comment.created != null)
                    t.ago(comment.created!, DateTime.now()),
                ].join(' · '),
                style: HermesType.support.copyWith(color: colors.textSecondary),
              ),
              SelectableText(
                comment.body,
                style: HermesType.text.copyWith(color: colors.textPrimary),
              ),
            ],
          ),
        );
      },
    );
  }

  /// m1474 3: «Pedir cambios» and «Aprobar» side by side, «Trabajar en esta
  /// PR» under them as the one primary action; «Comentar» and «Fusionar…»
  /// (which asks for the app lock) as quiet buttons above.
  Widget _chatActions(BuildContext context, ForgeDetail detail) {
    final s = Strings.of(context);
    final item = detail.item;
    const wide = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size.fromHeight(HermesSpace.tap)),
    );
    const tap = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(
        Size(HermesSpace.tap, HermesSpace.tap),
      ),
    );
    final review = _prs && item.open && !_noReview;
    final pr = widget.source == 'gitlab' ? s.cmbMrShort : s.cmbPrShort;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        HermesSpace.x3,
        0,
        HermesSpace.x3,
        HermesSpace.x3,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.end,
            spacing: HermesSpace.x2,
            children: [
              TextButton(
                key: const ValueKey('work-forge-comment'),
                style: tap,
                onPressed: _busy ? null : _comment,
                child: Text(s.hilComment),
              ),
              if (_prs && item.open)
                TextButton(
                  key: const ValueKey('work-forge-merge'),
                  style: tap,
                  onPressed: _busy ? null : _merge,
                  child: Text(s.hilMerge),
                ),
            ],
          ),
          if (review) ...[
            Row(
              children: [
                // glab has no «request changes».
                if (widget.source != 'gitlab') ...[
                  Expanded(
                    child: OutlinedButton(
                      key: const ValueKey('work-forge-request-changes'),
                      style: wide,
                      onPressed: _busy ? null : _askChanges,
                      child: Text(s.hilAskChanges),
                    ),
                  ),
                  const SizedBox(width: HermesSpace.x2),
                ],
                Expanded(
                  child: OutlinedButton(
                    key: const ValueKey('work-forge-approve'),
                    style: wide,
                    onPressed: _busy || _approved ? null : _approve,
                    child: Text(s.hilApprove),
                  ),
                ),
              ],
            ),
            const SizedBox(height: HermesSpace.x2),
          ],
          // «Trabajar» asks the chat's agent: none without a chat to ask.
          if (widget.workInChat != null)
            FilledButton(
              key: ValueKey(
                _prs ? 'work-forge-work-pr' : 'work-forge-detail-work',
              ),
              style: wide,
              onPressed: _busy ? null : () => _ask(detail.body),
              child: Text(_prs ? s.cmbWorkOnThisPr(pr) : s.hilWorkOnIt),
            ),
        ],
      ),
    );
  }

  Widget _actions(BuildContext context, ForgeDetail detail) {
    final s = Strings.of(context);
    final item = detail.item;
    const tap = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(
        Size(HermesSpace.tap, HermesSpace.tap),
      ),
    );
    if (widget.inChat) return _chatActions(context, detail);
    return Padding(
      padding: const EdgeInsets.all(HermesSpace.x2),
      child: Wrap(
        alignment: WrapAlignment.end,
        spacing: HermesSpace.x2,
        runSpacing: HermesSpace.x1,
        children: [
          TextButton(
            key: const ValueKey('work-forge-comment'),
            style: tap,
            onPressed: _busy ? null : _comment,
            child: Text(s.hilComment),
          ),
          if (_prs) ...[
            if (item.open && !_noReview) ...[
              // glab has no «request changes».
              if (widget.source != 'gitlab')
                TextButton(
                  key: const ValueKey('work-forge-request-changes'),
                  style: tap,
                  onPressed: _busy ? null : _askChanges,
                  child: Text(s.hilAskChanges),
                ),
              OutlinedButton(
                key: const ValueKey('work-forge-approve'),
                style: tap,
                onPressed: _busy || _approved ? null : _approve,
                child: Text(s.hilApprove),
              ),
            ],
            OutlinedButton(
              key: const ValueKey('work-forge-review'),
              style: tap,
              onPressed: _busy
                  ? null
                  : () => _ask(s.hilReviewBrief(item.number)),
              child: Text(s.hilReviewIt),
            ),
            if (item.open)
              FilledButton(
                key: const ValueKey('work-forge-merge'),
                style: tap,
                onPressed: _busy ? null : _merge,
                child: Text(s.hilMerge),
              ),
          ] else
            FilledButton(
              key: const ValueKey('work-forge-detail-work'),
              style: tap,
              onPressed: _busy ? null : () => _ask(detail.body),
              child: Text(s.hilWorkOnIt),
            ),
        ],
      ),
    );
  }
}

/// «Archivos» of a pull request. With `pr_files` (§10.22) any pull request
/// lists its files from the server's `gh`/`glab` ([WorkForgePrFilesList]);
/// without it, only the thread's own one can ([WorkPrFiles]), and any other
/// says where to see them.
class WorkPrFilesView extends StatefulWidget {
  const WorkPrFilesView({
    required this.prFiles,
    required this.number,
    this.onBrowser,
    this.feed,
    this.source = 'github',
    this.folder,
    this.workId,
    this.repo,
    super.key,
  });

  final WorkPrFiles? prFiles;
  final int number;
  final VoidCallback? onBrowser;

  /// The server's feed: with `pr_files` it reads the files itself.
  final WorkFeed? feed;
  final String source;
  final String? folder;
  final String? workId;
  final String? repo;

  @override
  State<WorkPrFilesView> createState() => _WorkPrFilesViewState();
}

class _WorkPrFilesViewState extends State<WorkPrFilesView> {
  late final Future<List<GitReviewFile>?> _files = _read();

  bool get _fromServer =>
      widget.feed?.supports(WorkFeature.prFiles) == true &&
      (widget.folder != null || widget.workId != null || widget.repo != null);

  Future<List<GitReviewFile>?> _read() async {
    if (_fromServer) return null;
    final source = widget.prFiles;
    if (source == null) return null;
    final own = await source.ownNumber();
    if (own != widget.number) return null;
    return source.files();
  }

  @override
  Widget build(BuildContext context) {
    if (_fromServer) {
      return WorkForgePrFilesList(
        feed: widget.feed!,
        source: widget.source,
        number: widget.number,
        folder: widget.folder,
        workId: widget.workId,
        repo: widget.repo,
      );
    }
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    return FutureBuilder<List<GitReviewFile>?>(
      future: _files,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: ConsoleLoader.medium());
        }
        final files = snapshot.data;
        if (snapshot.hasError || files == null) {
          return Center(
            key: const ValueKey('work-pr-files-elsewhere'),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(HermesSpace.x6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    snapshot.hasError
                        ? AgentsTexts.of(context).error(snapshot.error!)
                        : s.hilPPrFilesOther,
                    textAlign: TextAlign.center,
                    style: HermesType.text.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                  if (widget.onBrowser != null) ...[
                    const SizedBox(height: HermesSpace.x3),
                    OutlinedButton.icon(
                      key: const ValueKey('work-pr-files-browser'),
                      style: const ButtonStyle(
                        minimumSize: WidgetStatePropertyAll(
                          Size(HermesSpace.tap, HermesSpace.tap),
                        ),
                      ),
                      onPressed: widget.onBrowser,
                      icon: const Icon(HIcons.open_in_new_rounded, size: 18),
                      label: Text(s.hilOpenInBrowser),
                    ),
                  ],
                ],
              ),
            ),
          );
        }
        if (files.isEmpty) {
          return Center(
            child: Text(
              s.hilNoChanges,
              style: HermesType.text.copyWith(color: colors.textSecondary),
            ),
          );
        }
        return ListView.builder(
          itemCount: files.length,
          itemBuilder: (context, index) {
            final file = files[index];
            return ListTile(
              key: ValueKey('work-pr-file-${file.path}'),
              title: Text(file.path, style: HermesType.mono),
              trailing: GitDiffCount(added: file.added, removed: file.removed),
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute<void>(
                  builder: (_) => _PrFileDiffScreen(
                    title: file.path,
                    read: () => widget.prFiles!.diff(file),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

/// The files of any pull request (`prs.files`, §10.22): its kind (added,
/// deleted, renamed from…, changed) and its +/−; a file the forge gave no
/// diff for says so instead of opening one.
class WorkForgePrFilesList extends StatefulWidget {
  const WorkForgePrFilesList({
    required this.feed,
    required this.source,
    required this.number,
    this.folder,
    this.workId,
    this.repo,
    super.key,
  });

  final WorkFeed feed;
  final String source;
  final int number;
  final String? folder;
  final String? workId;
  final String? repo;

  @override
  State<WorkForgePrFilesList> createState() => _WorkForgePrFilesListState();
}

class _WorkForgePrFilesListState extends State<WorkForgePrFilesList> {
  late Future<({List<ForgePrFile> files, bool truncated})> _files = _read();

  Future<({List<ForgePrFile> files, bool truncated})> _read() =>
      widget.feed.run(
        (client) => client.prFiles(
          folder: widget.folder,
          work: widget.workId,
          repo: widget.repo,
          source: widget.source,
          number: widget.number,
        ),
      );

  Future<GitReviewDiff> _diff(ForgePrFile file) async {
    final diff = await widget.feed.run(
      (client) => client.prDiff(
        folder: widget.folder,
        work: widget.workId,
        repo: widget.repo,
        source: widget.source,
        number: widget.number,
        path: file.path,
      ),
    );
    final parsed = parseGitDiff(diff.diff);
    // Cut by the server (≤ 256 KiB): shown, and said.
    return diff.truncated
        ? GitReviewDiff(
            lines: parsed.lines,
            binary: parsed.binary,
            tooLarge: true,
          )
        : parsed;
  }

  String _kind(Strings s, ForgePrFile file) => switch (file.kind) {
    'add' => s.hilGPrFileAdded,
    'delete' => s.hilGPrFileDeleted,
    'rename' =>
      file.oldPath == null
          ? s.hilGPrFileRenamedPlain
          : s.hilGPrFileRenamed(file.oldPath!),
    _ => s.hilGPrFileChanged,
  };

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    return FutureBuilder<({List<ForgePrFile> files, bool truncated})>(
      future: _files,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: ConsoleLoader.medium());
        }
        final error = snapshot.error;
        if (error != null) {
          return Center(
            key: const ValueKey('work-pr-files-error'),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(HermesSpace.x6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    workForgeNoRemote(error)
                        ? s.hilForgeNoRemote
                        : AgentsTexts.of(context).error(error),
                    textAlign: TextAlign.center,
                    style: HermesType.text.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                  if (!workForgeNoRemote(error)) ...[
                    const SizedBox(height: HermesSpace.x3),
                    OutlinedButton(
                      style: const ButtonStyle(
                        minimumSize: WidgetStatePropertyAll(
                          Size(HermesSpace.tap, HermesSpace.tap),
                        ),
                      ),
                      onPressed: () => setState(() => _files = _read()),
                      child: Text(s.commonRetry),
                    ),
                  ],
                ],
              ),
            ),
          );
        }
        final page = snapshot.data!;
        if (page.files.isEmpty) {
          return Center(
            child: Text(
              s.hilNoChanges,
              style: HermesType.text.copyWith(color: colors.textSecondary),
            ),
          );
        }
        return ListView.builder(
          key: const ValueKey('work-pr-files-server'),
          itemCount: page.files.length + (page.truncated ? 1 : 0),
          itemBuilder: (context, index) {
            if (index == page.files.length) {
              return Padding(
                key: const ValueKey('work-pr-files-truncated'),
                padding: const EdgeInsets.all(HermesSpace.x4),
                child: Text(
                  s.hilGPrFilesTruncated(page.files.length),
                  style: HermesType.support.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
              );
            }
            final file = page.files[index];
            final detail = [
              _kind(s, file),
              if (!file.hasDiff) s.hilGPrFileNoDiff,
            ].join(' · ');
            return ListTile(
              key: ValueKey('work-pr-file-${file.path}'),
              minTileHeight: HermesSpace.tap,
              title: Text(file.path, style: HermesType.mono),
              subtitle: Text(
                detail,
                style: HermesType.support.copyWith(color: colors.textSecondary),
              ),
              trailing: GitDiffCount(
                added: file.additions,
                removed: file.deletions,
              ),
              // A file the forge gave no diff for has nothing to open.
              onTap: file.hasDiff
                  ? () => Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(
                        builder: (_) => _PrFileDiffScreen(
                          title: file.path,
                          read: () => _diff(file),
                        ),
                      ),
                    )
                  : null,
            );
          },
        );
      },
    );
  }
}

class _PrFileDiffScreen extends StatefulWidget {
  const _PrFileDiffScreen({required this.title, required this.read});

  final String title;
  final Future<GitReviewDiff> Function() read;

  @override
  State<_PrFileDiffScreen> createState() => _PrFileDiffScreenState();
}

class _PrFileDiffScreenState extends State<_PrFileDiffScreen> {
  late final Future<GitReviewDiff> _diff = widget.read();

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: HermesAppBar(title: Text(widget.title)),
    body: FutureBuilder<GitReviewDiff>(
      future: _diff,
      builder: (context, snapshot) {
        final s = Strings.of(context);
        if (snapshot.hasError) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(HermesSpace.x6),
              child: Text(AgentsTexts.of(context).error(snapshot.error!)),
            ),
          );
        }
        final diff = snapshot.data;
        if (diff == null) return const Center(child: ConsoleLoader.medium());
        if (diff.lines.isEmpty) return Center(child: Text(s.gitNoDiff));
        return GitDiffView(
          diff: diff,
          path: widget.title,
          tooLargeNote: diff.tooLarge ? s.gitDiffTooLarge : null,
        );
      },
    ),
  );
}

/// The open items a list kept on the phone, and whether there were more.
final class _KeptItems {
  const _KeptItems(this.items, this.more);

  final List<ForgeItem> items;
  final bool more;
}

/// How a list keeps its open items ([ScreenSnapshots]): what a row shows,
/// in the form [ForgeItem.fromJson] reads back. At most its first page.
const _keptItems = ScreenSnapshotKind<_KeptItems>(
  'forge_items',
  encode: _encodeItems,
  decode: _decodeItems,
  maxBytes: 128 * 1024,
);

Object? _encodeItems(_KeptItems kept) => {
  'more': kept.more || kept.items.length > 100,
  'items': [
    for (final item in kept.items.take(100))
      {
        'number': item.number,
        'title': item.title,
        'state': item.state,
        'url': item.url,
        'labels': [
          for (final label in item.labels)
            {'name': label.name, 'color': label.color},
        ],
        'author': item.author,
        'created': item.created,
        'updated': item.updated,
        'checks': switch (item.checks) {
          null => null,
          final checks => {
            'passed': checks.passed,
            'failed': checks.failed,
            'pending': checks.pending,
            'total': checks.total,
          },
        },
      },
  ],
};

_KeptItems? _decodeItems(Object? json) {
  if (json is! Map || json['items'] is! List) return null;
  return _KeptItems([
    for (final row in json['items'] as List) ?ForgeItem.fromJson(row),
  ], json['more'] == true);
}
