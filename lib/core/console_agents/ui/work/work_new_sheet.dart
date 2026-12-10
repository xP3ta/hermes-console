// «Nuevo hilo»: what to do, who does it (any number of agents, each coder
// after the first with its own part), where (a folder that exists or a new
// clone). Also what «Trabajar» on an issue or a pasted Sentry or Linear link
// opens, already filled in. Laid out as mock v2 04: the brief in a box with
// its count, «Quién trabaja» as chips (the coders marked, «+ Agente»),
// «Dónde» as one group (computer, folder, copy) and «Crear hilo» at the
// foot, which creates the thread and sets it going at once: no second step
// and no «Empezar». A create that answers an error may still have left the
// thread, `failed` (66f676b): it is shown, never made twice.
//
// Every thread is born with «Todo» (`full`, `confirm_full`), with nothing to
// choose and nothing asked (owner, 1.5.0): the Hermes profile already governs
// what its agents may do. A running thread's permissions still change from
// its menu.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/modal.dart';
import '../../../design/content.dart' show HermesToggleRow;
import '../../../design/list.dart'
    show HermesListGroup, HermesListRow, HermesSectionHeader;
import '../../../design/tokens.dart'
    show HermesPaneScale, HermesRadius, HermesSpace, HermesType;
import '../../../models/connection.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/console_loader.dart';
import '../../../widgets/hermes_premium_ui.dart'
    hide HermesListRow, HermesListSection;
import '../../console_agents_hub.dart';
import '../../console_agents_models.dart';
import '../../console_agents_work_client.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import '../agents_texts.dart';
import 'work_accounts.dart';
import 'work_actions.dart';
import '../../../work_hermes/work_hermes.dart';
import 'work_chrome.dart';
import 'work_clone_sheet.dart';
import 'work_form_fields.dart';
import 'work_navigation.dart';
import 'work_sub_chip_font.dart';
import 'work_texts.dart';
import 'work_widgets.dart';

/// Where a pasted link came from: its origin, or null when it is not a web
/// address. Sentry and Linear are only kept as a link.
WorkOrigin? workOriginFromLink(String text) {
  final link = text.trim();
  final uri = Uri.tryParse(link);
  if (uri == null ||
      (uri.scheme != 'https' && uri.scheme != 'http') ||
      uri.host.isEmpty) {
    return null;
  }
  final host = uri.host.toLowerCase();
  final parts = uri.pathSegments.where((p) => p.isNotEmpty).toList();
  if (host == 'sentry.io' || host.endsWith('.sentry.io')) {
    return WorkOrigin(kind: 'sentry', url: link, ref: parts.lastOrNull);
  }
  if (host == 'linear.app') {
    final ref = parts
        .where((p) => RegExp(r'^[A-Za-z][A-Za-z0-9]*-\d+$').hasMatch(p))
        .firstOrNull;
    return WorkOrigin(kind: 'linear', url: link, ref: ref);
  }
  const kinds = {'issues', 'pull', 'merge_requests'};
  for (var i = 0; i + 1 < parts.length; i++) {
    if (kinds.contains(parts[i]) && int.tryParse(parts[i + 1]) != null) {
      return WorkOrigin(kind: 'issue', url: link, ref: '#${parts[i + 1]}');
    }
  }
  return WorkOrigin(url: link);
}

/// The title of a thread nobody named: the first line of what it must do.
String workTitleFromBrief(String brief) {
  final line = brief.trim().split('\n').first.trim();
  if (line.length <= 80) return line;
  return '${String.fromCharCodes(line.runes.take(79)).trimRight()}…';
}

/// Opens the sheet; completes with the new thread's id, or null.
Future<String?> showNewWork(
  BuildContext context,
  SavedConnection connection,
  WorkFeed feed, {
  ConsoleAgentsHub? hub,
  String? agent,
  String? folder,
  String? host,
  String? title,
  String? brief,
  WorkOrigin? origin,
  ExternalConversation? adopt,
  bool open = true,
}) async {
  final id = await Navigator.of(context).push<String>(
    MaterialPageRoute<String>(
      fullscreenDialog: true,
      builder: (_) => WorkNewScreen(
        connection: connection,
        feed: feed,
        hub: hub,
        agent: agent,
        folder: folder,
        host: host,
        title: title,
        brief: brief,
        origin: origin,
        adopt: adopt,
      ),
    ),
  );
  if (id != null && open && context.mounted) {
    await openWork(context, connection, id, hub: hub);
  }
  return id;
}

class WorkNewScreen extends StatefulWidget {
  const WorkNewScreen({
    required this.connection,
    required this.feed,
    this.hub,
    this.agent,
    this.folder,
    this.host,
    this.title,
    this.brief,
    this.origin,
    this.adopt,
    super.key,
  });

  final SavedConnection connection;
  final WorkFeed feed;
  final ConsoleAgentsHub? hub;
  final String? agent;
  final String? folder;
  final String? host;
  final String? title;
  final String? brief;
  final WorkOrigin? origin;

  /// A conversation started outside Console that this thread continues: its
  /// agent writes the code, in the folder it was in.
  final ExternalConversation? adopt;

  @override
  State<WorkNewScreen> createState() => _WorkNewScreenState();
}

class _WorkNewScreenState extends State<WorkNewScreen> {
  late final TextEditingController _brief = TextEditingController(
    text: widget.brief ?? '',
  );
  late final TextEditingController _link = TextEditingController(
    text: widget.origin?.url ?? '',
  );

  /// «Añadir enlace» was tapped, or the thread comes from a link.
  late bool _linkShown = (widget.origin?.url ?? '').isNotEmpty;

  /// Repeating a create returns the same thread, so a retry never makes two.
  /// Only «Crear otro», which the owner confirms, takes a new one.
  String _requestId = const Uuid().v4();

  late final WorkHermes _hermes = WorkHermes(widget.connection);

  /// The team: the first `code` is the main one; any other coder needs its
  /// own part ([_NewMember.task]).
  final List<_NewMember> _team = [];
  String? _folder;

  /// A thread the server left `failed` after an error (66f676b).
  Work? _failed;
  WorkComputer? _computer;

  /// Null: the server's default (a copy of its own when the folder uses Git).
  bool? _inCopy;

  List<String>? _apps;
  final Set<String> _chosenApps = {};
  bool _creating = false;
  Object? _error;

  List<ConsoleAgent> get _usable => [
    for (final agent in widget.feed.agents)
      if (agent.usable) agent,
  ];

  bool get _remote => _computer?.isSsh ?? false;

  @override
  void initState() {
    super.initState();
    _folder = widget.folder;
    final usable = _usable;
    final wanted = widget.adopt?.agent ?? widget.agent;
    final coder = wanted != null && usable.any((a) => a.id == wanted)
        ? wanted
        : usable.firstOrNull?.id;
    final reviewer = usable.where((a) => a.id != coder).firstOrNull?.id;
    if (coder != null) _team.add(_NewMember(coder, WorkAgentRole.code));
    if (reviewer != null) {
      _team.add(_NewMember(reviewer, WorkAgentRole.review));
    }
    if (widget.host != null) unawaited(_readComputer(widget.host!));
    unawaited(_readApps());
  }

  @override
  void dispose() {
    _brief.dispose();
    _link.dispose();
    _hermes.dispose();
    super.dispose();
  }

  /// Accounts can be chosen: `accounts`, this server itself (not an SSH
  /// computer), not a conversation from outside (§10.20).
  bool get _accountsOffered => workAccountsOffered(
    widget.feed,
    local: !_remote,
    adopt: widget.adopt != null,
  );

  List<String> _accountsOf(String agent) =>
      _accountsOffered ? workAccountOptions(widget.feed, agent) : const [];

  String? get _coder =>
      _team.where((m) => m.role == WorkAgentRole.code).firstOrNull?.agent;

  Future<void> _readComputer(String id) async {
    if (!widget.feed.supports(WorkFeature.hosts)) return;
    try {
      final hosts = await widget.feed.run((client) => client.listHosts());
      final found = hosts.where((h) => h.id == id).firstOrNull;
      if (mounted && found != null) setState(() => _computer = found);
    } on Object {
      // The server's own folder stays chosen.
    }
  }

  /// The server's MCP servers, offered to the agents (§10.11). A server that
  /// cannot list them just shows none.
  Future<void> _readApps() async {
    try {
      final servers = await _hermes.capabilities.mcpServers();
      if (!mounted) return;
      setState(
        () => _apps = [
          for (final server in servers)
            if (server.enabled != false) server.name,
        ],
      );
    } on Object {
      // Optional.
    }
  }

  Future<String?> _chooseAgent({String? selected, required String title}) {
    final texts = AgentsTexts.of(context);
    final s = Strings.of(context);
    return showHermesOptions<String>(
      context: context,
      title: title,
      selected: selected,
      surfaceKey: const ValueKey('work-new-agents'),
      options: [
        for (final agent in widget.feed.agents)
          HermesOption(
            key: ValueKey('work-new-agent-${agent.id}'),
            value: agent.id,
            label: agent.displayName,
            subtitle: !agent.usable
                ? texts.agentState(agent)
                : _remote && agent.id == 'opencode'
                ? s.hilTOnlyFullOnSsh(agent.displayName)
                : null,
            enabled: agent.usable,
          ),
      ],
    );
  }

  Future<String?> _askTask(String agent, String initial) {
    final s = Strings.of(context);
    return showWorkTextDialog(
      context,
      title: s.hilTTaskFor(widget.feed.agentLabel(agent)),
      message: s.hilTTaskHelp,
      confirmLabel: s.commonSave,
      initial: initial,
      maxLength: 2000,
    );
  }

  /// A member: change its agent, its role or its part, or take it out. The
  /// main coder of a continued conversation stays.
  Future<void> _editMember(int index) async {
    final s = Strings.of(context);
    final t = WorkTexts.of(context);
    final member = _team[index];
    final main = index == _team.indexWhere((m) => m.role == WorkAgentRole.code);
    final fixed = main && widget.adopt != null;
    final other = member.role == WorkAgentRole.code
        ? WorkAgentRole.review
        : WorkAgentRole.code;
    final choice = await showHermesOptions<String>(
      context: context,
      title: widget.feed.agentLabel(member.agent),
      surfaceKey: const ValueKey('work-new-member'),
      options: [
        if (!fixed)
          HermesOption(
            key: const ValueKey('work-new-member-agent'),
            value: 'agent',
            label: s.hilTChangeAgent,
            icon: HIcons.swap_horiz_rounded,
          ),
        if (!fixed)
          HermesOption(
            key: const ValueKey('work-new-member-role'),
            value: 'role',
            label: s.hilTMakeRole(t.role(other)),
            icon: HIcons.sync_alt_rounded,
          ),
        if (_accountsOf(member.agent).isNotEmpty)
          HermesOption(
            key: const ValueKey('work-new-member-account'),
            value: 'account',
            label: s.hilAChoose,
            subtitle: workAccountLabel(s, member.account),
            icon: HIcons.person_outline_rounded,
          ),
        if (member.role == WorkAgentRole.code && !main)
          HermesOption(
            key: const ValueKey('work-new-member-task'),
            value: 'task',
            label: s.hilTTask,
            subtitle: member.task.isEmpty ? null : member.task,
            icon: HIcons.edit_outlined,
          ),
        if (!fixed && _team.length > 1)
          HermesOption(
            key: const ValueKey('work-new-member-remove'),
            value: 'remove',
            label: s.hilRemove,
            icon: HIcons.delete_outline_rounded,
          ),
      ],
    );
    if (choice == null || !mounted) return;
    switch (choice) {
      case 'agent':
        final agent = await _chooseAgent(
          selected: member.agent,
          title: t.role(member.role),
        );
        if (agent == null || !mounted) return;
        setState(() {
          // Accounts belong to one CLI: another agent starts on the panel's.
          if (agent != member.agent) member.account = null;
          member.agent = agent;
        });
      case 'account':
        final account = await pickWorkAccount(
          context,
          widget.feed,
          member.agent,
          current: member.account,
        );
        if (account == null || !mounted) return;
        setState(() => member.account = workAccountToSend(account));
      case 'role':
        var task = member.task;
        final extra =
            other == WorkAgentRole.code &&
            _team.any((m) => m.role == WorkAgentRole.code);
        if (extra && task.isEmpty) {
          final given = await _askTask(member.agent, '');
          if (given == null || !mounted) return;
          task = given;
        }
        setState(() {
          member
            ..role = other
            ..task = task;
        });
      case 'task':
        final given = await _askTask(member.agent, member.task);
        if (given == null || !mounted) return;
        setState(() => member.task = given);
      case 'remove':
        setState(() => _team.removeAt(index));
    }
  }

  Future<void> _addMember() async {
    final s = Strings.of(context);
    final t = WorkTexts.of(context);
    final agent = await _chooseAgent(title: s.hilAddAgent);
    if (agent == null || !mounted) return;
    final role = await showHermesOptions<WorkAgentRole>(
      context: context,
      title: widget.feed.agentLabel(agent),
      surfaceKey: const ValueKey('work-new-role'),
      options: [
        for (final role in const [WorkAgentRole.code, WorkAgentRole.review])
          HermesOption(
            key: ValueKey('work-new-role-${role.wire}'),
            value: role,
            label: t.role(role),
          ),
      ],
    );
    if (role == null || !mounted) return;
    var task = '';
    if (role == WorkAgentRole.code &&
        _team.any((m) => m.role == WorkAgentRole.code)) {
      final given = await _askTask(agent, '');
      if (given == null || !mounted) return;
      task = given;
    }
    setState(() => _team.add(_NewMember(agent, role, task)));
  }

  /// Why the team cannot start, or null: a coder, and every coder after the
  /// first with its own part (`task_required`).
  String? _teamProblem(Strings s) {
    final coders = _team.where((m) => m.role == WorkAgentRole.code);
    if (coders.isEmpty) return s.hilTNeedCoder;
    if (coders.skip(1).any((m) => m.task.trim().isEmpty)) {
      return s.hilErrTaskRequired;
    }
    return null;
  }

  /// A folder that exists, or a new clone (`repos.clone`), on the computer
  /// chosen.
  Future<void> _pickFolder() async {
    final folder = await chooseWorkFolder(
      context,
      feed: widget.feed,
      computer: _computer,
      current: _chosenFolder.isEmpty ? null : _chosenFolder,
    );
    if (folder == null || !mounted) return;
    setState(() => _folder = folder);
  }

  /// A folder of this server (its browser) or an absolute path on the SSH
  /// computer (typed, or browsed where a thread there allows it): both
  /// chosen with [chooseWorkFolder].
  String get _chosenFolder => _folder?.trim() ?? '';

  bool get _ready =>
      !_creating &&
      !widget.connection.readOnly &&
      _coder != null &&
      _teamProblem(Strings.of(context)) == null &&
      _brief.text.trim().isNotEmpty &&
      _chosenFolder.isNotEmpty;

  Future<void> _create() async {
    if (!_ready) return;
    final link = _link.text.trim();
    var origin = widget.origin;
    if (link != (origin?.url ?? '')) origin = workOriginFromLink(link);
    var brief = _brief.text.trim();
    if (origin?.url case final url? when !brief.contains(url)) {
      brief = '$brief\n\n$url';
    }
    final title = widget.title?.trim() ?? '';
    setState(() {
      _creating = true;
      _error = null;
      _failed = null;
    });
    final draft = WorkDraft(
      title: title.isEmpty ? workTitleFromBrief(brief) : title,
      brief: brief,
      clientRequestId: _requestId,
      agents: [
        for (final m in _team)
          WorkAgentChoice(
            m.agent,
            m.role,
            task: m.task.trim().isEmpty ? null : m.task.trim(),
            // Only on this server, and only what the server offers.
            account: _accountsOf(m.agent).contains(m.account)
                ? workAccountToSend(m.account)
                : null,
          ),
      ],
      folder: _chosenFolder,
      worktreeMode: _inCopy == null ? null : (_inCopy! ? 'new' : 'none'),
      host: _computer?.id,
      // Born with everything: the owner creates it, nothing is asked.
      permissions: AgentPermissions.full,
      confirmFull: true,
      mcpApps: _chosenApps.isEmpty ? null : _chosenApps.toList(),
      origin: widget.adopt == null
          ? origin
          : const WorkOrigin(kind: 'external'),
      adoptAgent: widget.adopt?.agent,
      adoptSession: widget.adopt?.agentSession,
    );
    try {
      final work = await widget.feed.run((client) => client.createWork(draft));
      widget.feed.apply(work);
      if (!mounted) return;
      if (work.state == WorkState.failed) {
        setState(() {
          _creating = false;
          _failed = work;
        });
        return;
      }
      Navigator.of(context).pop(work.id);
    } on Object catch (error) {
      // The thread may exist, `failed`: asking again with the same id
      // returns it and never makes a second one (66f676b).
      final left = await workCreatedDespite(widget.feed, draft, error);
      if (!mounted) return;
      if (left != null && left.state != WorkState.failed) {
        Navigator.of(context).pop(left.id);
        return;
      }
      setState(() {
        _creating = false;
        _error = error;
        _failed = left;
      });
    }
  }

  /// «Reintentar» on a thread left `failed`: `work.retry` (§10.23), the
  /// brief again by its own path (an issue's text stays marked as external,
  /// each coder's part and the attachments go too). Never the brief as an
  /// owner's message: without `work_retry` there is no «Reintentar».
  bool get _canRetry =>
      !widget.connection.readOnly &&
      widget.feed.supports(WorkFeature.workRetry);

  Future<void> _retryFailed(Work work) async {
    setState(() => _creating = true);
    try {
      final again = await widget.feed.run(
        (client) => client.retryWork(work.id),
      );
      widget.feed.apply(again);
      if (mounted) Navigator.of(context).pop(work.id);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _creating = false;
        _error = error;
      });
    }
  }

  /// «Crear otro»: only with the owner's yes, a new request id and so a new
  /// thread (the failed one stays, to be archived or read).
  Future<void> _createAnother() async {
    final s = Strings.of(context);
    final sure = await showHermesConfirmDialog(
      context: context,
      title: s.hilTCreateAnother,
      message: s.hilTCreateAnotherBody,
      confirmLabel: s.hilTCreateAnother,
      cancelLabel: s.commonCancel,
    );
    if (!sure || !mounted) return;
    setState(() {
      _requestId = const Uuid().v4();
      _failed = null;
    });
    await _create();
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final feed = widget.feed;
    final error = _error;
    final apps = _apps;
    final note = HermesType.support.copyWith(color: colors.textSecondary);
    // The notes under a group start where its rows' text does.
    const under = EdgeInsets.fromLTRB(
      HermesSpace.x1,
      HermesSpace.x2,
      HermesSpace.x1,
      0,
    );
    final t = WorkTexts.of(context);
    final problem = _teamProblem(s);
    final failed = _failed;
    final folder = _chosenFolder;
    var firstCode = true;
    var firstReview = true;
    Widget memberChip(int index) {
      final member = _team[index];
      final agent = feed.agentOf(member.agent);
      final String key;
      if (member.role == WorkAgentRole.code && firstCode) {
        firstCode = false;
        key = 'work-new-code';
      } else if (member.role == WorkAgentRole.review && firstReview) {
        firstReview = false;
        key = 'work-new-review';
      } else {
        key = 'work-new-member-$index';
      }
      final name = feed.agentLabel(member.agent);
      // An account other than the panel's own is said on the chip.
      final account = _accountsOf(member.agent).contains(member.account)
          ? workAccountNote(s, member.account)
          : null;
      final label = [name, ?account].join(' · ');
      // What the chip does not show: its role and its own part.
      final said = [
        label,
        t.role(member.role),
        if (member.task.trim().isNotEmpty) member.task.trim(),
      ].join(' · ');
      return WorkTeamChip(
        key: ValueKey(key),
        label: label,
        tooltip: said,
        // The coders are the ones marked (mock 04: «Claude Code» marked,
        // «Codex» reviewing beside it).
        marked: member.role == WorkAgentRole.code,
        leading: AgentMark(
          agent: member.agent,
          mark: agent?.mark ?? '',
          label: name,
          size: 18,
        ),
        onTap: () => _editMember(index),
      );
    }

    final folderLeaf = folder.isEmpty
        ? null
        : folder.split('/').where((p) => p.isNotEmpty).lastOrNull ?? folder;

    return WorkSubpage(
      pill: true,
      key: const ValueKey('work-new'),
      title: s.hilNewThread,
      bottom: FilledButton(
        key: const ValueKey('work-new-create'),
        style: const ButtonStyle(
          minimumSize: WidgetStatePropertyAll(Size.fromHeight(HermesSpace.tap)),
        ),
        onPressed: _ready && failed == null ? _create : null,
        child: _creating ? const ConsoleLoader.small() : Text(s.hilNewCreate),
      ),
      children: [
        WorkBriefBox(
          fieldKey: const ValueKey('work-new-brief'),
          controller: _brief,
          hint: s.hilNewWhatToDo,
          maxLength: 8000,
          onChanged: (_) => setState(() {}),
        ),
        HermesSectionHeader(s.hilNewWho),
        if (feed.agents.isEmpty || _usable.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x1),
            child: Text(
              s.hilNoAgents,
              key: const ValueKey('work-new-no-agents'),
              style: note,
            ),
          )
        else
          Wrap(
            key: const ValueKey('work-new-team'),
            spacing: HermesSpace.x2,
            children: [
              for (var i = 0; i < _team.length; i++) memberChip(i),
              WorkTeamChip(
                key: const ValueKey('work-new-add-agent'),
                label: s.hilNewAgentChip,
                tooltip: s.hilAddAgent,
                leading: const Icon(HIcons.add_rounded),
                onTap: _addMember,
              ),
            ],
          ),
        if (problem != null && _team.isNotEmpty)
          Padding(
            padding: under,
            child: Text(
              problem,
              key: const ValueKey('work-new-team-problem'),
              style: note.copyWith(color: colors.warning),
            ),
          ),
        HermesSectionHeader(s.hilNewWhere),
        HermesListGroup(
          children: [
            HermesListRow(
              key: const ValueKey('work-new-folder'),
              icon: HIcons.folder_outlined,
              title: folderLeaf ?? s.hilNewPickFolder,
              value: folderLeaf == null ? null : s.hilNewFolderValue,
              semanticLabel: folder.isEmpty
                  ? s.hilNewPickFolder
                  : '${s.hilSubFolder}: $folder',
              onTap: _pickFolder,
            ),
            HermesToggleRow(
              switchKey: const ValueKey('work-new-copy'),
              title: s.hilInCopy,
              value: _inCopy ?? true,
              onChanged: (value) => setState(() => _inCopy = value),
            ),
          ],
        ),
        if (apps != null && apps.isNotEmpty) ...[
          HermesSectionHeader(s.hilApps),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x1),
            child: Text(
              s.hilTNousNotForAgents,
              key: const ValueKey('work-new-apps-note'),
              style: note,
            ),
          ),
          const SizedBox(height: HermesSpace.x2),
          workChipFont(
            context,
            Wrap(
              spacing: HermesSpace.x2,
              children: [
                for (final app in apps)
                  FilterChip(
                    key: ValueKey('work-new-app-$app'),
                    materialTapTargetSize: MaterialTapTargetSize.padded,
                    visualDensity: VisualDensity.compact,
                    label: Text(app),
                    selected: _chosenApps.contains(app),
                    onSelected: (on) => setState(
                      () => on ? _chosenApps.add(app) : _chosenApps.remove(app),
                    ),
                  ),
              ],
            ),
          ),
        ],
        const SizedBox(height: HermesSpace.x3),
        // Optional, so discreet: a quiet line until it is wanted.
        if (_linkShown)
          TextField(
            key: const ValueKey('work-new-link'),
            controller: _link,
            keyboardType: TextInputType.url,
            autocorrect: false,
            autofocus: widget.origin == null,
            decoration: workPillDecoration(
              context,
              hint: s.hilLink,
              icon: HIcons.link_rounded,
            ),
          )
        else
          InkWell(
            key: const ValueKey('work-new-add-link'),
            borderRadius: BorderRadius.circular(HermesRadius.row),
            onTap: () => setState(() => _linkShown = true),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: HermesSpace.tap),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x2),
                child: Row(
                  children: [
                    Icon(
                      HIcons.link_rounded,
                      size: 18,
                      color: colors.textSecondary,
                    ),
                    const SizedBox(width: HermesSpace.x3),
                    Expanded(
                      child: Text(
                        s.hilNewAddLink,
                        style: HermesType.body.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        if (error != null) ...[
          const SizedBox(height: HermesPaneScale.gap),
          WorkErrorLine(
            key: const ValueKey('work-new-error'),
            message: workAccountErrorText(
              context,
              error,
              askedAccount: _team.any(
                (m) => workAccountToSend(m.account) != null,
              ),
            ),
          ),
        ],
        if (failed != null) ...[
          const SizedBox(height: HermesPaneScale.gap),
          Column(
            key: const ValueKey('work-new-failed'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              WorkErrorLine(message: s.hilTCreatedFailed(failed.title)),
              const SizedBox(height: HermesSpace.x2),
              Wrap(
                spacing: HermesSpace.x2,
                runSpacing: HermesSpace.x1,
                children: [
                  OutlinedButton(
                    key: const ValueKey('work-new-failed-open'),
                    style: _tap,
                    onPressed: () => Navigator.of(context).pop(failed.id),
                    child: Text(s.hilOpenThread),
                  ),
                  if (_canRetry)
                    FilledButton(
                      key: const ValueKey('work-new-failed-retry'),
                      style: _tap,
                      onPressed: _creating ? null : () => _retryFailed(failed),
                      child: Text(s.commonRetry),
                    ),
                  TextButton(
                    key: const ValueKey('work-new-failed-another'),
                    style: _tap,
                    onPressed: _creating ? null : _createAnother,
                    child: Text(s.hilTCreateAnother),
                  ),
                ],
              ),
            ],
          ),
        ],
      ],
    );
  }
}

/// A chip of «Quién trabaja» (an agent of the team, or «+ Agente») and of
/// «Permisos» (with its ▾): the pane's chip height to the eye, 48 dp to the
/// touch. [marked] draws it in the accent.
class WorkTeamChip extends StatelessWidget {
  const WorkTeamChip({
    required this.label,
    required this.onTap,
    this.leading,
    this.tooltip,
    this.marked = false,
    this.dropdown = false,
    super.key,
  });

  final String label;
  final Widget? leading;
  final String? tooltip;
  final bool marked;
  final bool dropdown;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.hermes;
    final ink = marked ? colors.accent : colors.textPrimary;
    final base = (theme.textTheme.labelLarge ?? const TextStyle()).merge(
      HermesType.support,
    );
    final chip = Semantics(
      button: true,
      label: tooltip ?? label,
      // The label says more than the text drawn; the tap stays reachable.
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        customBorder: const StadiumBorder(),
        child: SizedBox(
          height: HermesSpace.tap,
          child: Align(
            widthFactor: 1,
            child: Container(
              height: HermesPaneScale.chip,
              padding: EdgeInsets.fromLTRB(
                leading == null ? HermesSpace.x3 : HermesSpace.x2,
                0,
                dropdown ? HermesSpace.x2 : HermesSpace.x3,
                0,
              ),
              decoration: ShapeDecoration(
                shape: StadiumBorder(
                  side: BorderSide(
                    color: marked
                        ? colors.accent.withValues(alpha: 0.5)
                        : colors.divider,
                  ),
                ),
                color: marked
                    ? colors.accent.withValues(alpha: 0.14)
                    : colors.surfaceVariant,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (leading != null) ...[
                    IconTheme.merge(
                      data: IconThemeData(size: 18, color: ink),
                      child: leading!,
                    ),
                    const SizedBox(width: 6),
                  ],
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: base.copyWith(
                        color: ink,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (dropdown)
                    Icon(HIcons.arrow_drop_down_rounded, size: 18, color: ink),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return tooltip == null ? chip : Tooltip(message: tooltip, child: chip);
  }
}

/// One agent of the new thread's team.
final class _NewMember {
  _NewMember(this.agent, this.role, [this.task = '']);

  String agent;
  WorkAgentRole role;
  String task;

  /// A Console Code account (§10.20); null = the dashboard's own sign-in.
  String? account;
}

const ButtonStyle _tap = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(HermesSpace.tap, HermesSpace.tap)),
);
