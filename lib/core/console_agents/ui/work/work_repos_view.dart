// The owner's repositories on «Conectores» (owner, 28 nov: «que me deje
// seleccionar un repo y ver sus PR y sus Issues»): what the server's
// `gh`/`glab` reads for its signed-in account (`repos.list`, word `repos`),
// searched on the phone; a repository opens its Issues and pull requests,
// read by name (`repo`) instead of a folder (PROTOCOL §10.28).
//
// As the approved mock draws them (aprobado/v2/03-github-issues.png): the
// repositories in one group (name, description, a lock when private, its
// age, a chevron); a repository with ONE segmented control «Issues N | PR
// N», the filters as chips («Abiertas», «Mías», «Asignadas»: the server's
// own `open`, `created` and `assigned`, `forges.py` list_argv), two-line
// rows (title; #n · author · when · label) with «Trabajar» at the right,
// and «+ Nueva issue» as the primary action pinned at the bottom.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../capabilities/connectors_status_list.dart'
    show connectorButtonStyle;
import '../../../design/hicons.dart';
import '../../../design/list.dart' show HermesListGroup;
import '../../../design/modal.dart';
import '../../../design/tokens.dart'
    show HermesPaneScale, HermesRadius, HermesSpace, HermesType;
import '../../../models/connection.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/hermes_premium_ui.dart'
    show DisposeControllersOnUnmount, HermesSegment;
import '../../console_agents_hub.dart';
import '../../console_agents_work_client.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import 'work_actions.dart';
import 'work_chrome.dart';
import 'work_forge_view.dart'
    show
        WorkForgeDetailScreen,
        WorkForgeFailure,
        startWorkFromForgeItem,
        workForgeName,
        workForgeNoRemote;
import 'work_texts.dart';

/// The searchable list of the owner's repositories on [source].
class WorkReposList extends StatefulWidget {
  const WorkReposList({
    required this.connection,
    required this.feed,
    this.source = 'github',
    this.hub,
    this.viewer,
    this.header = const [],
    super.key,
  });

  final SavedConnection connection;
  final WorkFeed feed;
  final String source;
  final ConsoleAgentsHub? hub;

  /// The signed-in account (`forges.status` `user`): its items say «tú».
  final String? viewer;

  /// What goes above the search in the same scroll (the account's row).
  final List<Widget> header;

  @override
  State<WorkReposList> createState() => _WorkReposListState();
}

class _WorkReposListState extends State<WorkReposList> {
  final TextEditingController _query = TextEditingController();
  final List<WorkRepo> _repos = [];
  bool _loading = true;
  Object? _error;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  /// `repos.list` gives up to 100 at once, with no next page: the search
  /// is over what it gave.
  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await widget.feed.run(
        (client) => client.listRepos(source: widget.source),
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _repos
          ..clear()
          ..addAll(result.repos);
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  void _open(WorkRepo repo) => Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => WorkRepoScreen(
        connection: widget.connection,
        feed: widget.feed,
        hub: widget.hub,
        repo: repo,
        viewer: widget.viewer,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final needle = _query.text.trim().toLowerCase();
    final shown = [
      for (final repo in _repos)
        if (needle.isEmpty ||
            repo.nameWithOwner.toLowerCase().contains(needle) ||
            repo.description.toLowerCase().contains(needle))
          repo,
    ];
    final error = _error;
    final Widget content;
    if (error != null && _repos.isEmpty) {
      content = WorkForgeFailure(
        error: error,
        onRetry: _load,
        onConnections: () => Navigator.of(context).maybePop(),
      );
    } else if (_repos.isEmpty && _loading) {
      content = const WorkLoading();
    } else if (shown.isEmpty) {
      content = KeyedSubtree(
        key: const ValueKey('conn-repos-empty'),
        child: WorkEmpty(
          title: _repos.isEmpty ? s.connReposEmpty : s.slEmptySearchTitle,
        ),
      );
    } else {
      content = HermesListGroup(
        key: const ValueKey('conn-repos-list'),
        children: [
          for (final repo in shown)
            _RepoRow(repo: repo, onOpen: () => _open(repo)),
        ],
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        key: const ValueKey('conn-repos'),
        padding: HermesPaneScale.page,
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          ...widget.header,
          TextField(
            key: const ValueKey('conn-repos-search'),
            controller: _query,
            onChanged: (_) => setState(() {}),
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              isDense: true,
              hintText: s.connReposSearch(_repos.length),
              prefixIcon: const Icon(HIcons.search_rounded, size: 20),
              filled: true,
              fillColor: colors.surfaceVariant.withValues(alpha: .6),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(HermesRadius.tag),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          const SizedBox(height: HermesPaneScale.gap),
          content,
        ],
      ),
    );
  }
}

class _RepoRow extends StatelessWidget {
  const _RepoRow({required this.repo, required this.onOpen});

  final WorkRepo repo;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final t = WorkTexts.of(context);
    final colors = Theme.of(context).hermes;
    final updated = repo.updated;
    return InkWell(
      key: ValueKey('conn-repo-${repo.nameWithOwner}'),
      onTap: onOpen,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: HermesSpace.rowMin),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: HermesSpace.rowH,
            vertical: HermesSpace.rowV,
          ),
          child: Row(
            children: [
              Icon(
                HIcons.menu_book_outlined,
                size: 18,
                color: colors.textSecondary,
              ),
              const SizedBox(width: HermesSpace.x3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      repo.nameWithOwner,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: HermesType.body.copyWith(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (repo.description.isNotEmpty)
                      Text(
                        repo.description,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: HermesType.support.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                  ],
                ),
              ),
              if (repo.private) ...[
                const SizedBox(width: HermesSpace.x2),
                Icon(
                  HIcons.lock_outline_rounded,
                  key: ValueKey('conn-repo-lock-${repo.nameWithOwner}'),
                  size: 14,
                  semanticLabel: s.connRepoPrivate,
                  color: colors.textTertiary,
                ),
              ],
              if (updated != null) ...[
                const SizedBox(width: HermesSpace.x1 + 2),
                Text(
                  t.ago(updated, DateTime.now()),
                  maxLines: 1,
                  style: HermesType.value.copyWith(color: colors.textTertiary),
                ),
              ],
              const SizedBox(width: HermesSpace.x1),
              Icon(
                HIcons.chevron_right_rounded,
                size: 18,
                color: colors.textTertiary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

enum _RepoTab { issues, prs }

/// One list of a repository (its Issues or its pull requests), read page by
/// page.
class _RepoItems {
  _RepoItems(this.kind);

  final String kind;
  final List<ForgeItem> items = [];
  int page = 0;
  bool more = false;
  bool loading = true;
  Object? error;
  int generation = 0;
}

/// One repository: its Issues and its pull requests.
class WorkRepoScreen extends StatefulWidget {
  const WorkRepoScreen({
    required this.connection,
    required this.feed,
    required this.repo,
    this.hub,
    this.viewer,
    super.key,
  });

  final SavedConnection connection;
  final WorkFeed feed;
  final WorkRepo repo;
  final ConsoleAgentsHub? hub;

  /// The signed-in account: its items say «tú».
  final String? viewer;

  @override
  State<WorkRepoScreen> createState() => _WorkRepoScreenState();
}

class _WorkRepoScreenState extends State<WorkRepoScreen> {
  _RepoTab _tab = _RepoTab.issues;

  /// The server's one `filter` (§10.22): `open`, `closed` (only where the
  /// server reads them, `issues_closed`), `created` («Mías») or `assigned`.
  String _filter = 'open';
  bool _opening = false;
  final Map<_RepoTab, _RepoItems> _lists = {
    _RepoTab.issues: _RepoItems('issues'),
    _RepoTab.prs: _RepoItems('prs'),
  };

  String get _source => widget.repo.forge;
  bool get _closedReadable => widget.feed.supports(WorkFeature.issuesClosed);

  @override
  void initState() {
    super.initState();
    // Both now: the segmented control says how many there are of each.
    unawaited(_load(_lists[_RepoTab.issues]!, reset: true));
    unawaited(_load(_lists[_RepoTab.prs]!, reset: true));
  }

  Future<void> _load(_RepoItems list, {bool reset = false}) async {
    final generation = reset ? ++list.generation : list.generation;
    final page = reset ? 0 : list.page + 1;
    final filter = _filter;
    setState(() {
      list.loading = true;
      list.error = null;
      if (reset) list.items.clear();
    });
    try {
      final result = await widget.feed.run(
        (client) => client.listIssues(
          repo: widget.repo.nameWithOwner,
          source: _source,
          kind: list.kind,
          filter: filter,
          page: page,
        ),
      );
      if (!mounted || generation != list.generation) return;
      setState(() {
        list
          ..page = page
          ..more = result.more
          ..loading = false;
        list.items.addAll(result.items);
      });
    } on Object catch (error) {
      if (!mounted || generation != list.generation) return;
      setState(() {
        list
          ..error = error
          ..loading = false;
      });
    }
  }

  void _setFilter(String filter) {
    if (filter == _filter) return;
    _filter = filter;
    for (final list in _lists.values) {
      unawaited(_load(list, reset: true));
    }
  }

  /// «Abiertas ▾»: open or closed, where the server reads closed ones.
  Future<void> _pickState() async {
    final s = Strings.of(context);
    final picked = await showHermesOptions<String>(
      context: context,
      title: _tab == _RepoTab.prs ? s.hilTabPrs : s.hilTabIssues,
      selected: _filter,
      surfaceKey: const ValueKey('conn-repo-state'),
      options: [
        HermesOption(
          key: const ValueKey('conn-repo-state-open'),
          value: 'open',
          label: s.hilFilterOpen,
        ),
        HermesOption(
          key: const ValueKey('conn-repo-state-closed'),
          value: 'closed',
          label: s.hilGFilterClosed,
        ),
      ],
    );
    if (picked != null && mounted) _setFilter(picked);
  }

  Future<void> _work(ForgeItem item) async {
    if (_opening) return;
    _opening = true;
    try {
      final detail = await widget.feed.run(
        (client) => client.viewIssue(
          repo: widget.repo.nameWithOwner,
          source: _source,
          kind: 'issues',
          number: item.number,
        ),
      );
      if (!mounted) return;
      await startWorkFromForgeItem(
        context,
        connection: widget.connection,
        feed: widget.feed,
        hub: widget.hub,
        folder: '',
        item: item,
        brief: detail.body,
        cloneUrl: widget.repo.url,
      );
    } on Object catch (error) {
      if (mounted) showWorkError(context, error);
    } finally {
      _opening = false;
    }
  }

  /// The same dialog as «Cambios»' (`work_forge_view.dart`): says where it
  /// is published and waits for «Crear»; the client sends `confirm`.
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
          repo: widget.repo.nameWithOwner,
          source: _source,
          title: newTitle,
          body: newBody,
        ),
      );
      if (!mounted) return;
      showWorkNotice(context, s.hilPublished);
      await _load(_lists[_RepoTab.issues]!, reset: true);
    } on Object catch (error) {
      if (mounted) showWorkError(context, error);
    }
  }

  /// «Issues 3», «PR 30+»; just the name until the count is read.
  String _tabLabel(Strings s, _RepoTab tab) {
    final list = _lists[tab]!;
    final known = !list.loading || list.items.isNotEmpty;
    final count = '${list.items.length}${list.more ? '+' : ''}';
    if (list.error != null && list.items.isEmpty || !known) {
      return tab == _RepoTab.prs ? s.hilTabPrs : s.hilTabIssues;
    }
    return tab == _RepoTab.prs ? s.conV2TabPrs(count) : s.conV2TabIssues(count);
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final write = !widget.connection.readOnly;
    final list = _lists[_tab]!;
    // No GitHub or GitLab remote: nothing to filter, retry or publish to.
    final noRemote = list.items.isEmpty && workForgeNoRemote(list.error);
    final closed = _filter == 'closed';
    final stateValue = closed ? 'closed' : 'open';
    final stateLabel = closed ? s.hilGFilterClosed : s.hilFilterOpen;
    return WorkSubpage(
      key: const ValueKey('conn-repo-screen'),
      title: widget.repo.nameWithOwner,
      bottom: _tab == _RepoTab.issues && write && !noRemote
          ? FilledButton.icon(
              key: const ValueKey('work-new-issue-open'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(HermesSpace.tap),
                shape: const StadiumBorder(),
                // The theme's family (a bare HermesType style has none).
                textStyle:
                    (Theme.of(context).textTheme.labelLarge ??
                            const TextStyle())
                        .merge(HermesType.body)
                        .copyWith(fontWeight: FontWeight.w600),
              ),
              onPressed: _newIssue,
              icon: const Icon(HIcons.add_rounded, size: 18),
              label: Text(s.hilNewIssue),
            )
          : null,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              HermesPaneScale.page.left,
              HermesPaneScale.page.top,
              HermesPaneScale.page.right,
              0,
            ),
            child: WorkSegmented<_RepoTab>(
              key: const ValueKey('conn-repo-tabs'),
              value: _tab,
              onChanged: (tab) => setState(() => _tab = tab),
              segments: [
                HermesSegment(
                  key: const ValueKey('conn-repo-tab-issues'),
                  value: _RepoTab.issues,
                  label: _tabLabel(s, _RepoTab.issues),
                ),
                HermesSegment(
                  key: const ValueKey('conn-repo-tab-prs'),
                  value: _RepoTab.prs,
                  label: _tabLabel(s, _RepoTab.prs),
                ),
              ],
            ),
          ),
          if (!noRemote)
            Padding(
              padding: EdgeInsets.fromLTRB(
                HermesPaneScale.page.left,
                HermesSpace.x2,
                HermesPaneScale.page.right,
                0,
              ),
              child: WorkChips<String>(
                key: const ValueKey('conn-repo-filters'),
                selected: _filter,
                onSelected: (value) {
                  if (value == stateValue &&
                      _filter == stateValue &&
                      _closedReadable) {
                    unawaited(_pickState());
                  } else {
                    _setFilter(value);
                  }
                },
                chips: [
                  WorkChip(
                    key: ValueKey('work-forge-filter-$stateValue'),
                    value: stateValue,
                    // The ▾ only where it opens something: closed ones.
                    label: _closedReadable ? '$stateLabel ▾' : stateLabel,
                  ),
                  WorkChip(
                    key: const ValueKey('work-forge-filter-created'),
                    value: 'created',
                    label: s.hilFilterCreated,
                  ),
                  WorkChip(
                    key: const ValueKey('work-forge-filter-assigned'),
                    value: 'assigned',
                    label: s.hilFilterAssigned,
                  ),
                ],
              ),
            ),
          Expanded(child: _body(context, list, write)),
        ],
      ),
    );
  }

  Widget _body(BuildContext context, _RepoItems list, bool write) {
    final s = Strings.of(context);
    final error = list.error;
    final prs = list.kind == 'prs';
    final Widget content;
    if (error != null && list.items.isEmpty) {
      content = WorkForgeFailure(
        error: error,
        onRetry: () => _load(list, reset: true),
        onConnections: () => Navigator.of(context).maybePop(),
      );
    } else if (list.items.isEmpty && list.loading) {
      content = const WorkLoading();
    } else if (list.items.isEmpty) {
      content = KeyedSubtree(
        key: const ValueKey('work-forge-empty'),
        child: WorkEmpty(title: s.hilNoItems),
      );
    } else {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          HermesListGroup(
            key: ValueKey('work-forge-list-${list.kind}'),
            children: [
              for (final item in list.items)
                _ItemRow(
                  item: item,
                  viewer: widget.viewer,
                  onOpen: () => _openItem(list, item),
                  onWork: prs || !write ? null : () => _work(item),
                ),
            ],
          ),
          if (list.more)
            TextButton(
              key: const ValueKey('work-forge-more'),
              style: TextButton.styleFrom(
                minimumSize: const Size.fromHeight(HermesSpace.tap),
              ),
              onPressed: list.loading ? null : () => _load(list),
              child: Text(s.hilLoadMore),
            ),
        ],
      );
    }
    return RefreshIndicator(
      onRefresh: () => _load(list, reset: true),
      child: ListView(
        key: ValueKey('conn-repo-${list.kind}'),
        padding: EdgeInsets.fromLTRB(
          HermesPaneScale.page.left,
          HermesSpace.x2,
          HermesPaneScale.page.right,
          HermesSpace.x3,
        ),
        physics: const AlwaysScrollableScrollPhysics(),
        children: [content],
      ),
    );
  }

  Future<void> _openItem(_RepoItems list, ForgeItem item) =>
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => WorkForgeDetailScreen(
            connection: widget.connection,
            feed: widget.feed,
            hub: widget.hub,
            folder: '',
            repo: widget.repo.nameWithOwner,
            repoUrl: widget.repo.url,
            source: _source,
            kind: list.kind,
            item: item,
          ),
        ),
      );
}

/// One issue or pull request in two lines: its title; «#41 · ana · hace
/// 1 d · bug». «Trabajar» at the right, in the list's one button style.
class _ItemRow extends StatelessWidget {
  const _ItemRow({
    required this.item,
    required this.onOpen,
    this.onWork,
    this.viewer,
  });

  final ForgeItem item;
  final VoidCallback onOpen;
  final VoidCallback? onWork;
  final String? viewer;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final t = WorkTexts.of(context);
    final colors = Theme.of(context).hermes;
    final checks = item.checks;
    final when = item.updated ?? item.created;
    final mine = viewer != null && viewer!.isNotEmpty && item.author == viewer;
    final detail = [
      '#${item.number}',
      if (item.author.isNotEmpty) mine ? s.conV2You : item.author,
      if (when != null) t.ago(when, DateTime.now()),
      for (final label in item.labels.take(2)) label.name,
    ].join(' · ');
    return InkWell(
      key: ValueKey('work-forge-item-${item.number}'),
      onTap: onOpen,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: HermesSpace.rowMin),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: HermesSpace.rowH,
            vertical: HermesSpace.rowV,
          ),
          child: Row(
            children: [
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
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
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
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: HermesType.support.copyWith(
                          color: checks.failed > 0
                              ? colors.error
                              : colors.textSecondary,
                        ),
                      ),
                  ],
                ),
              ),
              if (onWork != null) ...[
                const SizedBox(width: HermesSpace.x2),
                OutlinedButton(
                  key: ValueKey('work-forge-work-${item.number}'),
                  style: connectorButtonStyle(context),
                  onPressed: onWork,
                  child: Text(s.hilWorkOnIt),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
