// The two cards of a thread that its chat shows too: the plan a bot proposes
// before anything runs (mock f1: who does it — any number of agents — and
// where; «Cambiar» and «Empezar») and the result when it
// finishes (mock f7: the review, the size of the change and «Ver y guardar»).
//
// What every coder receives is on the card before «Empezar» (security review
// finding 5): the plan, the whole brief (`work.get`, folded with «Ver todo»)
// and each agent's own part (`agents[].task`, §10.25). «Empezar» stays off
// until `work.get` of this very thread has answered.
//
// `work.confirm` can change the team, the folder and the permissions, but not
// the computer (§10.4): the computer is Hermes' choice at work_create, with
// no picker here (owner, 30 nov). The permissions are not chosen here and
// nothing is asked (owner, 1.5.0: the Hermes profile already governs what
// its agents may do): «Empezar» keeps the ones the server gave the bot's
// thread, «Todo» from plugin 1.2.1 unless the owner chose less for that
// bot. A plugin before 1.2.1 refuses `full` for a bot's thread here.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/modal.dart';
import '../../../design/tokens.dart' show HermesRadius, HermesSpace, HermesType;
import '../../../models/connection.dart';
import '../../../theme/app_theme.dart';
import '../../../theme/hermes_tokens.dart' show HermesMotion;
import '../../../theme/work_band_tokens.dart';
import '../../../widgets/compact_markdown.dart';
import '../../../widgets/console_loader.dart';
import '../../../widgets/hermes_premium_ui.dart';
import '../../../widgets/hermes_ui.dart' show HermesSwitchTile;
import '../../console_agents_errors.dart';
import '../../console_agents_hub.dart';
import '../../console_agents_models.dart';
import '../../console_agents_work_client.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import '../agents_texts.dart';
import 'work_accounts.dart';
import 'work_actions.dart';
import 'work_clone_sheet.dart';
import 'work_texts.dart';
import 'work_widgets.dart';

class WorkPlanCard extends StatefulWidget {
  const WorkPlanCard({
    required this.connection,
    required this.feed,
    required this.work,
    this.hub,
    this.onOpen,
    this.confirmReason,
    this.botName,
    this.fixedActions = false,
    super.key,
  });

  final SavedConnection connection;
  final WorkFeed feed;
  final Work work;
  final ConsoleAgentsHub? hub;

  /// The name the bot wears where the card is shown (the chat's profile as
  /// that chat names it: «xPeta», never the plugin's «Hermes»).
  final String? botName;

  /// In a sheet: the buttons stay at the bottom, always in view, and the
  /// rest scrolls above them.
  final bool fixedActions;

  /// Why a bot's thread waits for the owner, from its `work_create` answer
  /// in the chat's transcript (§10.25: `no_worktree`): only a fallback for a
  /// plugin whose thread row does not say it (`Work.confirm_reason`, c50).
  final String? confirmReason;

  /// «Abrir el hilo», where the card is shown outside it.
  final VoidCallback? onOpen;

  @override
  State<WorkPlanCard> createState() => _WorkPlanCardState();
}

/// One agent of the plan as the owner leaves it.
final class _Member {
  _Member(this.agent, this.role, [this.task = '', this.account]);

  String agent;
  WorkAgentRole role;

  /// Its own part: required for every `code` after the first (§10.4).
  String task;

  /// A Console Code account (§10.20); null = the dashboard's own sign-in.
  String? account;
}

class _WorkPlanCardState extends State<WorkPlanCard> {
  // Only what the owner changed is sent.
  String? _title;
  String? _brief;

  /// The team as edited; null while it is the proposed one.
  List<_Member>? _team;
  String? _folder;
  bool? _inCopy;
  bool _starting = false;

  /// This thread as `work.get` gave it: the whole brief and each part.
  Work? _loaded;
  bool _loading = false;
  Object? _loadError;

  /// The `rev` of [widget.work] the last `work.get` was asked for.
  int _askedRev = -1;

  /// The brief is shown whole.
  bool _briefOpen = false;

  /// The brief and the parts were opened whole since they were loaded:
  /// «Empezar» stays off while a folded one was never opened (security
  /// review r2, R2-4).
  bool _briefSeen = false;

  Work get _work => widget.work;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(WorkPlanCard old) {
    super.didUpdateWidget(old);
    if (old.work.id != widget.work.id) {
      _loaded = null;
      _loadError = null;
      _askedRev = -1;
      _briefOpen = false;
      _briefSeen = false;
      unawaited(_load());
    } else if (widget.work.rev > _askedRev &&
        widget.work.rev > (_loaded?.rev ?? -1)) {
      // The proposal changed on the server: read what the agents get again.
      unawaited(_load());
    }
  }

  /// `work.get` of this thread. An answer for another thread, or none,
  /// leaves «Empezar» off.
  Future<void> _load() async {
    if (_loading) return;
    final id = _work.id;
    _askedRev = _work.rev;
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final detail = await widget.feed.run((client) => client.getWork(id));
      if (!mounted || id != _work.id) return;
      if (detail.work.id != id) {
        throw const ConsoleAgentsRpcException(
          method: 'work.get',
          code: -32000,
          reason: ConsoleAgentsRpcReason.internal,
          message: '',
        );
      }
      setState(() {
        _loaded = detail.work;
        // What is open now is shown whole; anything else is read again.
        _briefSeen = _briefOpen;
      });
    } on Object catch (error) {
      if (!mounted || id != _work.id) return;
      setState(() => _loadError = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<_Member> get _members =>
      _team ??
      [
        for (final agent in (_loaded ?? _work).team)
          _Member(
            agent.agent,
            agent.role == WorkAgentRole.review
                ? WorkAgentRole.review
                : WorkAgentRole.code,
            // The part the bot gave it (§10.25).
            agent.task ?? '',
            // Each agent keeps the account it was proposed with.
            agent.account,
          ),
      ];

  /// The brief the agents will receive: the owner's edit, else the loaded.
  String get _briefShown => (_brief ?? _loaded?.brief ?? '').trim();

  bool get _ssh => _work.host.isSsh;

  String get _folderShown => _folder ?? _work.folder;

  /// Accounts can be chosen where the thread will run: that server announces
  /// `accounts` and it is the server itself, not an SSH computer (§10.20).
  bool get _accountsOffered => workAccountsOffered(widget.feed, local: !_ssh);

  List<String> _accountsOf(String agent) =>
      _accountsOffered ? workAccountOptions(widget.feed, agent) : const [];

  /// [m]'s account if it can be sent where the thread will run.
  String? _accountOf(_Member m) => _accountsOf(m.agent).contains(m.account)
      ? workAccountToSend(m.account)
      : null;

  /// Why the team cannot start as it is, or null.
  String? _teamProblem(Strings s) {
    final coders = _members.where((m) => m.role == WorkAgentRole.code);
    if (coders.isEmpty) return s.hilTNeedCoder;
    // A team the owner did not touch keeps the parts the bot gave; one that
    // changed, or moves (the parts are not readable), needs them again.
    if (_team == null) return null;
    if (coders.skip(1).any((m) => m.task.trim().isEmpty)) {
      return s.hilErrTaskRequired;
    }
    return null;
  }

  void _editTeam(void Function(List<_Member> team) change) {
    final team = [
      for (final m in _members) _Member(m.agent, m.role, m.task, m.account),
    ];
    change(team);
    setState(() => _team = team);
  }

  Future<String?> _chooseAgent({String? selected}) {
    final s = Strings.of(context);
    final texts = AgentsTexts.of(context);
    final feed = widget.feed;
    return showHermesOptions<String>(
      context: context,
      title: s.hilTAgent,
      selected: selected,
      surfaceKey: const ValueKey('work-plan-agents'),
      options: [
        for (final agent in feed.agents)
          HermesOption(
            key: ValueKey('work-plan-agent-${agent.id}'),
            value: agent.id,
            label: agent.displayName,
            subtitle: !agent.usable
                ? texts.agentState(agent)
                : _ssh && agent.id == 'opencode'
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

  Future<void> _addMember() async {
    final t = WorkTexts.of(context);
    final agent = await _chooseAgent();
    if (agent == null || !mounted) return;
    final role = await showHermesOptions<WorkAgentRole>(
      context: context,
      title: widget.feed.agentLabel(agent),
      surfaceKey: const ValueKey('work-plan-role'),
      options: [
        for (final role in const [WorkAgentRole.code, WorkAgentRole.review])
          HermesOption(
            key: ValueKey('work-plan-role-${role.wire}'),
            value: role,
            label: t.role(role),
          ),
      ],
    );
    if (role == null || !mounted) return;
    var task = '';
    final hasCoder = _members.any((m) => m.role == WorkAgentRole.code);
    if (role == WorkAgentRole.code && hasCoder) {
      final given = await _askTask(agent, '');
      if (given == null || !mounted) return;
      task = given;
    }
    // An agent that only runs with «Todo» turns the plan to «Todo»; «Empezar»
    // asks for it to be confirmed.
    _editTeam((team) => team.add(_Member(agent, role, task)));
  }

  Future<void> _editMember(int index) async {
    final s = Strings.of(context);
    final t = WorkTexts.of(context);
    final member = _members[index];
    final firstCoder = _members.indexWhere((m) => m.role == WorkAgentRole.code);
    final other = member.role == WorkAgentRole.code
        ? WorkAgentRole.review
        : WorkAgentRole.code;
    final choice = await showHermesOptions<String>(
      context: context,
      title: widget.feed.agentLabel(member.agent),
      surfaceKey: const ValueKey('work-plan-member'),
      options: [
        HermesOption(
          key: const ValueKey('work-plan-member-agent'),
          value: 'agent',
          label: s.hilTChangeAgent,
          icon: HIcons.swap_horiz_rounded,
        ),
        HermesOption(
          key: const ValueKey('work-plan-member-role'),
          value: 'role',
          label: s.hilTMakeRole(t.role(other)),
          icon: HIcons.sync_alt_rounded,
        ),
        if (_accountsOf(member.agent).isNotEmpty)
          HermesOption(
            key: const ValueKey('work-plan-member-account'),
            value: 'account',
            label: s.hilAChoose,
            subtitle: workAccountLabel(s, member.account),
            icon: HIcons.person_outline_rounded,
          ),
        if (member.role == WorkAgentRole.code && index != firstCoder)
          HermesOption(
            key: const ValueKey('work-plan-member-task'),
            value: 'task',
            label: s.hilTTask,
            subtitle: member.task.isEmpty ? null : member.task,
            icon: HIcons.edit_outlined,
          ),
        if (_members.length > 1)
          HermesOption(
            key: const ValueKey('work-plan-member-remove'),
            value: 'remove',
            label: s.hilRemove,
            icon: HIcons.delete_outline_rounded,
          ),
      ],
    );
    if (choice == null || !mounted) return;
    switch (choice) {
      case 'agent':
        final agent = await _chooseAgent(selected: member.agent);
        if (agent == null || !mounted) return;
        _editTeam((team) {
          // Accounts belong to one CLI: another agent starts on the panel's.
          if (agent != team[index].agent) team[index].account = null;
          team[index].agent = agent;
        });
      case 'account':
        final account = await pickWorkAccount(
          context,
          widget.feed,
          member.agent,
          current: member.account,
        );
        if (account == null || !mounted) return;
        _editTeam((team) => team[index].account = workAccountToSend(account));
      case 'role':
        var task = member.task;
        final becomesExtraCoder =
            other == WorkAgentRole.code &&
            _members.any((m) => m.role == WorkAgentRole.code);
        if (becomesExtraCoder && task.isEmpty) {
          final given = await _askTask(member.agent, '');
          if (given == null || !mounted) return;
          task = given;
        }
        _editTeam((team) {
          team[index]
            ..role = other
            ..task = task;
        });
      case 'task':
        final given = await _askTask(member.agent, member.task);
        if (given == null || !mounted) return;
        _editTeam((team) => team[index].task = given);
      case 'remove':
        _editTeam((team) => team.removeAt(index));
    }
  }

  Future<void> _pickFolder() async {
    final folder = await chooseWorkFolder(
      context,
      feed: widget.feed,
      computer: _work.host.isSsh
          ? WorkComputer(
              id: _work.host.id,
              kind: _work.host.kind,
              label: _work.host.label,
              trusted: true,
            )
          : null,
      current: _folderShown.isEmpty ? null : _folderShown,
    );
    if (folder != null && mounted) setState(() => _folder = folder);
  }

  Future<void> _change() async {
    final s = Strings.of(context);
    final title = TextEditingController(text: _title ?? _work.title);
    final brief = TextEditingController(
      text: _brief ?? _loaded?.brief ?? _work.brief ?? '',
    );
    final saved = await showHermesFormDialog<bool>(
      context: context,
      title: s.hilChange,
      useRootNavigator: true,
      surfaceKey: const ValueKey('work-plan-edit'),
      body: (context, setState) => DisposeControllersOnUnmount(
        controllers: [title, brief],
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const ValueKey('work-plan-edit-title'),
              controller: title,
              maxLength: 80,
              decoration: InputDecoration(labelText: s.hilNewTitle),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: HermesSpace.x2),
            TextField(
              key: const ValueKey('work-plan-edit-brief'),
              controller: brief,
              maxLength: 8000,
              minLines: 3,
              maxLines: 8,
              decoration: InputDecoration(labelText: s.hilNewBrief),
              onChanged: (_) => setState(() {}),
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
          key: const ValueKey('work-plan-edit-save'),
          label: s.commonSave,
          value: true,
        ),
      ],
    );
    if (saved != true || !mounted) return;
    setState(() {
      final newTitle = title.text.trim();
      final newBrief = brief.text.trim();
      if (newTitle != _work.title) _title = newTitle;
      // An empty box leaves a brief this card was not given as it is.
      if (newBrief.isNotEmpty && newBrief != (_loaded?.brief ?? _work.brief)) {
        _brief = newBrief;
      }
    });
  }

  List<WorkAgentChoice> get _choices => [
    for (final m in _members)
      WorkAgentChoice(
        m.agent,
        m.role,
        task: m.task.trim().isEmpty ? null : m.task.trim(),
        account: _accountOf(m),
      ),
  ];

  /// What the owner changed; the permissions stay the server's.
  WorkDraftEdits get _edits => WorkDraftEdits(
    title: _title,
    brief: _brief,
    agents: _team == null ? null : _choices,
    folder: _folder,
    worktreeMode: _inCopy == null ? null : (_inCopy! ? 'new' : 'none'),
    confirmFull: _work.permissions == AgentPermissions.full,
  );

  Future<void> _start() async {
    if (_starting) return;
    setState(() => _starting = true);
    try {
      final started = await widget.feed.run(
        (client) => client.confirmWork(_work.id, edits: _edits),
      );
      widget.feed.apply(started);
    } on Object catch (error) {
      if (!mounted) return;
      final asked = _team != null && _members.any((m) => _accountOf(m) != null);
      if (asked) {
        showWorkNotice(
          context,
          workAccountErrorText(context, error, askedAccount: true),
        );
      } else {
        showWorkError(context, error);
      }
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  /// Where the brief is drawn, to bring it into view once opened.
  final GlobalKey _briefKey = GlobalKey(debugLabel: 'work-plan-brief');

  /// «Leer y empezar»: opens the whole brief and each part and shows them;
  /// the next tap starts (nothing starts unseen, security review r2, R2-4).
  void _readAll() {
    setState(() {
      _briefOpen = true;
      _briefSeen = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _briefKey.currentContext;
      if (target != null && target.mounted) {
        unawaited(
          Scrollable.ensureVisible(
            target,
            duration: HermesMotion.duration(context, HermesMotion.enter),
            alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
          ),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final feed = widget.feed;
    final work = _work;
    final write = !widget.connection.readOnly;
    final bot = work.createdBy.isBot
        ? (widget.botName ?? WorkTexts.botName(work))
        : null;
    final plan = (_loaded?.plan ?? work.plan)?.trim() ?? '';
    final brief = _briefShown;
    final loaded = _loaded != null && !_loading;
    final note = HermesType.support.copyWith(color: colors.textSecondary);
    final folder = _folderShown;
    final name = folder.isEmpty
        ? AgentsTexts.of(context).pickFolder
        : folder.split('/').where((p) => p.isNotEmpty).lastOrNull ?? folder;
    final copy = _inCopy ?? true;
    final members = _members;
    final problem = _teamProblem(s);

    // Compact (owner, 28 nov): title, a short summary, the brief folded,
    // the team, computer and folder as small chips, «En copia aparte»
    // once, and the buttons always in view.
    Widget content(BoxConstraints box, bool unseen) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          [s.hilProposal, if (bot != null) s.hilCreatedBy(bot)].join(' · '),
          style: HermesType.caption.copyWith(color: colors.warning),
        ),
        const SizedBox(height: HermesSpace.x1),
        Text(
          _title ?? work.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: HermesType.title.copyWith(color: colors.textPrimary),
        ),
        if (plan.isNotEmpty)
          Text(
            plan,
            key: const ValueKey('work-plan-plan'),
            maxLines: _briefOpen ? null : 2,
            overflow: _briefOpen ? null : TextOverflow.ellipsis,
            style: HermesType.support.copyWith(color: colors.textSecondary),
          ),
        KeyedSubtree(
          key: _briefKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: _whatTheyGet(context, members, brief, note),
          ),
        ),
        if ((work.confirmReason ??
                _loaded?.confirmReason ??
                widget.confirmReason) ==
            'no_worktree')
          Padding(
            padding: const EdgeInsets.only(top: HermesSpace.x1),
            child: Text(
              s.hilProposalNoWorktree,
              key: const ValueKey('work-plan-no-worktree'),
              style: note.copyWith(color: colors.warning),
            ),
          ),
        const SizedBox(height: HermesSpace.x2),
        Wrap(
          spacing: HermesSpace.x2,
          children: [
            for (var i = 0; i < members.length; i++)
              _memberChip(context, members, i, feed, write),
            if (write)
              _PlanChip(
                key: const ValueKey('work-plan-add-agent'),
                leading: const Icon(HIcons.add_rounded),
                label: s.hilAddAgent,
                semantics: '${s.hilAddAgent}, ${s.hilTAnyNumber}',
                onTap: _addMember,
              ),
            _PlanChip(
              key: const ValueKey('work-plan-folder'),
              leading: const Icon(HIcons.folder_outlined),
              label: name,
              semantics: name,
              onTap: write ? _pickFolder : null,
              warning: folder.isEmpty,
            ),
          ],
        ),
        if (problem != null)
          Padding(
            padding: const EdgeInsets.only(top: HermesSpace.x1),
            child: Text(
              problem,
              key: const ValueKey('work-plan-team-problem'),
              style: note.copyWith(color: colors.warning),
            ),
          ),
        if (write) ...[
          HermesSwitchTile(
            controlKey: const ValueKey('work-plan-copy'),
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: s.hilInCopy,
            value: copy,
            onChanged: (value) => setState(() => _inCopy = value),
          ),
          if (work.mcpApps.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: HermesSpace.x1),
              child: Text(
                s.hilTNousNotForAgents,
                key: const ValueKey('work-plan-apps-note'),
                style: note,
              ),
            ),
        ],
      ],
    );

    // Why «Empezar» cannot start yet, said beside it; never a grey button
    // without a reason.
    String? blocked(bool unseen) {
      if (!write) return null;
      if (_loaded == null) {
        return _loadError == null
            ? s.hilPlanBriefLoading
            : s.hilPlanBriefFailed;
      }
      if (problem != null) return problem;
      if (_folderShown.isEmpty) return s.hilPPickFolderFirst;
      return null;
    }

    Widget actions(bool unseen) {
      final reason = _starting ? null : blocked(unseen);
      final canStart = !_starting && loaded && reason == null;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (reason != null)
            Padding(
              padding: const EdgeInsets.only(top: HermesSpace.x1),
              child: Text(
                reason,
                key: const ValueKey('work-plan-start-reason'),
                textAlign: TextAlign.end,
                style: note.copyWith(color: colors.warning),
              ),
            ),
          const SizedBox(height: HermesSpace.x1),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: HermesSpace.x2,
            runSpacing: HermesSpace.x1,
            children: [
              if (widget.onOpen != null)
                TextButton(
                  key: ValueKey('work-plan-open-${work.id}'),
                  style: _tap,
                  onPressed: widget.onOpen,
                  child: Text(s.hilOpenThread),
                ),
              if (write) ...[
                OutlinedButton(
                  key: const ValueKey('work-plan-change'),
                  style: _tap,
                  onPressed: _starting ? null : _change,
                  child: Text(s.hilChange),
                ),
                FilledButton(
                  key: const ValueKey('work-plan-start'),
                  style: _tap,
                  onPressed: !canStart
                      ? null
                      : unseen
                      ? _readAll
                      : _start,
                  child: _starting
                      ? const ConsoleLoader.small()
                      : Text(unseen ? s.hilPReadAndStart : s.hilStart),
                ),
              ],
            ],
          ),
        ],
      );
    }

    // A Material, so the switch and the checkbox paint on it.
    return Material(
      key: ValueKey('work-plan-${work.id}'),
      color: colors.surfaceVariant,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(HermesRadius.card),
        side: BorderSide(color: colors.warning.withValues(alpha: 0.7)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(HermesSpace.x3),
        child: LayoutBuilder(
          builder: (context, box) {
            final unseen =
                loaded && !_briefSeen && _folded(context, brief, members, box);
            if (!widget.fixedActions) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [content(box, unseen), actions(unseen)],
              );
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Flexible(
                  child: SingleChildScrollView(
                    key: const ValueKey('work-plan-scroll'),
                    child: content(box, unseen),
                  ),
                ),
                actions(unseen),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _memberChip(
    BuildContext context,
    List<_Member> members,
    int index,
    WorkFeed feed,
    bool write,
  ) {
    final s = Strings.of(context);
    final t = WorkTexts.of(context);
    final member = members[index];
    final firstOfRole =
        members.indexWhere((m) => m.role == member.role) == index;
    final key = firstOfRole
        ? (member.role == WorkAgentRole.review
              ? 'work-plan-review'
              : 'work-plan-code')
        : 'work-plan-member-$index';
    final label = feed.agentLabel(member.agent);
    final detail = [
      t.role(member.role),
      if (member.task.trim().isNotEmpty) member.task.trim(),
      if (_accountOf(member) != null) ?workAccountNote(s, member.account),
    ].join(' · ');
    return _PlanChip(
      key: ValueKey(key),
      leading: AgentMark(
        agent: member.agent,
        mark: feed.agentOf(member.agent)?.mark ?? '',
        label: label,
        size: HermesWorkBand.chipMark,
      ),
      label: [
        label,
        t.role(member.role),
        if (_accountOf(member) != null) ?workAccountNote(s, member.account),
      ].join(' · '),
      semantics: '$label, $detail',
      onTap: write ? () => _editMember(index) : null,
    );
  }

  /// The whole brief, folded (`work.get`), and each agent's own part, or
  /// what keeps them from being shown yet.
  List<Widget> _whatTheyGet(
    BuildContext context,
    List<_Member> members,
    String brief,
    TextStyle note,
  ) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final feed = widget.feed;
    if (_loaded == null) {
      final error = _loadError;
      if (error == null) {
        return [
          Padding(
            key: const ValueKey('work-plan-brief-loading'),
            padding: const EdgeInsets.only(top: HermesSpace.x1),
            child: Text(s.hilPlanBriefLoading, style: note),
          ),
        ];
      }
      return [
        Padding(
          key: const ValueKey('work-plan-brief-failed'),
          padding: const EdgeInsets.only(top: HermesSpace.x1),
          child: Text(
            s.hilPlanBriefFailed,
            style: note.copyWith(color: colors.warning),
          ),
        ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            key: const ValueKey('work-plan-brief-retry'),
            style: _tap,
            onPressed: _loading ? null : _load,
            child: Text(s.commonRetry),
          ),
        ),
      ];
    }
    final parts = [
      for (final m in members)
        if (m.task.trim().isNotEmpty)
          s.hilPartOf(feed.agentLabel(m.agent), m.task.trim()),
    ];
    final open = _briefOpen;
    return [
      if (brief.isNotEmpty) ...[
        Padding(
          padding: const EdgeInsets.only(top: HermesSpace.x2),
          child: Text(s.hilPlanBrief, style: note),
        ),
        Text(
          brief,
          key: const ValueKey('work-plan-brief'),
          maxLines: open ? null : 3,
          overflow: open ? null : TextOverflow.ellipsis,
          style: HermesType.support.copyWith(color: colors.textPrimary),
        ),
      ],
      for (var i = 0; i < parts.length; i++)
        Padding(
          padding: const EdgeInsets.only(top: HermesSpace.x1),
          child: Text(
            parts[i],
            key: ValueKey('work-plan-part-$i'),
            maxLines: open ? null : 2,
            overflow: open ? null : TextOverflow.ellipsis,
            style: note,
          ),
        ),
      if (brief.isNotEmpty || parts.isNotEmpty)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            key: const ValueKey('work-plan-brief-toggle'),
            style: _tap,
            onPressed: () => setState(() {
              _briefOpen = !open;
              if (_briefOpen) _briefSeen = true;
            }),
            child: Text(open ? s.designShowLess : s.designShowAll),
          ),
        ),
    ];
  }

  /// The brief (4 lines) or a part (2 lines) does not fit [box]'s width as
  /// [_whatTheyGet] folds it: part of it is hidden until «Ver todo».
  bool _folded(
    BuildContext context,
    String brief,
    List<_Member> members,
    BoxConstraints box,
  ) {
    if (!box.maxWidth.isFinite) return false;
    final feed = widget.feed;
    final colors = Theme.of(context).hermes;
    final base = DefaultTextStyle.of(context).style;
    bool over(String text, TextStyle style, int lines) {
      if (text.isEmpty) return false;
      final painter = TextPainter(
        text: TextSpan(text: text, style: base.merge(style)),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: lines,
        ellipsis: '…',
      )..layout(maxWidth: math.max(1.0, box.maxWidth));
      final result = painter.didExceedMaxLines;
      painter.dispose();
      return result;
    }

    final s = Strings.of(context);
    return over(
          brief,
          HermesType.support.copyWith(color: colors.textPrimary),
          3,
        ) ||
        members.any(
          (m) =>
              m.task.trim().isNotEmpty &&
              over(
                s.hilPartOf(feed.agentLabel(m.agent), m.task.trim()),
                HermesType.support.copyWith(color: colors.textSecondary),
                2,
              ),
        );
  }

  static const ButtonStyle _tap = ButtonStyle(
    minimumSize: WidgetStatePropertyAll(Size(HermesSpace.tap, HermesSpace.tap)),
  );
}

/// A small chip of the plan (an agent, the folder): drawn
/// compact, touched at 48 dp.
class _PlanChip extends StatelessWidget {
  const _PlanChip({
    required this.leading,
    required this.label,
    required this.semantics,
    this.onTap,
    this.warning = false,
    super.key,
  });

  final Widget leading;
  final String label;
  final String semantics;
  final VoidCallback? onTap;
  final bool warning;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Semantics(
      button: onTap != null,
      label: semantics,
      excludeSemantics: true,
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: HermesSpace.tap),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: Container(
              height: HermesWorkBand.chipHeight,
              constraints: const BoxConstraints(
                maxWidth: HermesWorkBand.chipMaxWidth,
              ),
              padding: HermesWorkBand.chipPadding,
              decoration: ShapeDecoration(
                color: colors.background.withValues(alpha: 0.6),
                shape: StadiumBorder(
                  side: BorderSide(
                    color: warning ? colors.warning : colors.divider,
                  ),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconTheme.merge(
                    data: IconThemeData(
                      size: HermesWorkBand.chipMark,
                      color: colors.textSecondary,
                    ),
                    child: leading,
                  ),
                  const SizedBox(width: HermesSpace.x1 + 2),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: HermesType.support.copyWith(
                        color: warning ? colors.warning : colors.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (onTap != null)
                    Icon(
                      HIcons.keyboard_arrow_down_rounded,
                      size: HermesWorkBand.chipMark,
                      color: colors.textSecondary,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// How a finished thread ended (mock f7).
class WorkSummaryCard extends StatelessWidget {
  const WorkSummaryCard({
    required this.work,
    required this.nameOf,
    required this.onSee,
    this.onOpen,
    super.key,
  });

  final Work work;
  final AgentNameOf nameOf;
  final VoidCallback onSee;

  /// «Abrir el hilo», where the card is shown outside it.
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final t = WorkTexts.of(context);
    final colors = Theme.of(context).hermes;
    final changes = work.changes;
    final unsaved = changes?.unsaved ?? false;
    final reviewer = work.reviewer;
    final verdict = switch (work.review?.verdict) {
      'ok' => s.hilVerdictOk,
      'changes' => s.hilVerdictChanges,
      'unclear' => s.hilVerdictUnclear,
      _ => null,
    };
    final summary = work.summary?.text.trim() ?? '';
    final note = HermesType.support.copyWith(color: colors.textSecondary);
    return Container(
      key: ValueKey('work-summary-${work.id}'),
      padding: const EdgeInsets.all(HermesSpace.x3),
      decoration: BoxDecoration(
        color: colors.surfaceVariant,
        borderRadius: BorderRadius.circular(HermesRadius.card),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            unsaved ? s.hilStatusReadyToSave : s.hilStatusDone,
            style: HermesType.body.copyWith(color: colors.success),
          ),
          Text(
            work.title,
            style: HermesType.support.copyWith(color: colors.textPrimary),
          ),
          if (verdict != null)
            Text(
              [
                if (reviewer != null)
                  s.hilReviewOf(t.agentName(reviewer, nameOf)),
                verdict,
              ].join(': '),
              style: note,
            ),
          if (changes != null && changes.files > 0)
            Text(
              '+${changes.additions} −${changes.deletions} · '
              '${s.hilFilesCount(changes.files)}',
              style: note,
            ),
          // Rendered as Markdown, as the chat shows it (no raw backticks;
          // smoke test 28 Nov, 17.png), folded to six lines.
          if (summary.isNotEmpty)
            Padding(
              key: ValueKey('work-summary-text-${work.id}'),
              padding: const EdgeInsets.only(top: HermesSpace.x1),
              child: FoldedFadeBox(
                maxHeight:
                    HermesType.supportSize *
                        1.45 *
                        6 *
                        MediaQuery.textScalerOf(context).scale(1) +
                    2,
                child: CompactMarkdown(
                  data: summary,
                  tone: CompactMarkdownTone.body,
                  fontSize: HermesType.supportSize,
                ),
              ),
            ),
          const SizedBox(height: HermesSpace.x2),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: HermesSpace.x2,
            runSpacing: HermesSpace.x1,
            children: [
              if (onOpen != null)
                TextButton(
                  key: ValueKey('work-summary-open-${work.id}'),
                  style: _WorkPlanCardState._tap,
                  onPressed: onOpen,
                  child: Text(s.hilOpenThread),
                ),
              if (changes != null)
                FilledButton(
                  key: ValueKey('work-summary-see-${work.id}'),
                  style: _WorkPlanCardState._tap,
                  onPressed: onSee,
                  child: Text(unsaved ? s.hilSeeAndSave : s.hilSeeChanges),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
