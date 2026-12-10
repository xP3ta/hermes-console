// New agent thread: which agent and in which server folder (plan §3.2 lane
// A, `agent_picker_sheet.dart`). `agents.list` (installed or not),
// `roots.list` and `dirs.list`; the project's folder is the default when
// the sheet opens from a project.
library;

import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';

import '../../design/hicons.dart';
import '../../design/modal.dart';
import '../../theme/app_theme.dart';
import '../console_agents_client.dart';
import '../console_agents_models.dart';
import 'agent_command_box.dart';
import 'agents_texts.dart';
import '../../design/tokens.dart' show HermesSpace, HermesType;
import '../../widgets/console_loader.dart';

/// What the person chose.
/// [account]: a Console Code account the owner chose (§10.20); null = the
/// dashboard's own sign-in.
typedef AgentPick = ({String agent, String folder, String? account});

/// Shows the sheet. [agents] comes from `agents.list` (the list controller
/// already has it); [defaultFolder] is the project folder, if any.
///
/// A signed-out agent may be chosen (the server creates the thread, whose
/// turn says it again) and is listed with what to do and «Check again». Its
/// sign-in command is shown only on a server that is not shared
/// ([sharedServer] false): on a shared one it runs inside the setup steps.
Future<AgentPick?> showAgentPickerSheet(
  BuildContext context, {
  required ConsoleAgentsClient client,
  required List<ConsoleAgent> agents,
  String? defaultFolder,
  bool offerHermes = false,
  bool sharedServer = true,
  String? blocked,
}) => showHermesSurface<AgentPick>(
  context: context,
  surfaceKey: const ValueKey('agent-picker-surface'),
  builder: (context) => AgentPickerSheet(
    client: client,
    agents: agents,
    defaultFolder: defaultFolder,
    offerHermes: offerHermes,
    sharedServer: sharedServer,
    blocked: blocked,
  ),
);

/// The server's folder browser on its own; completes with the folder chosen.
Future<String?> showAgentFolderBrowser(
  BuildContext context, {
  required ConsoleAgentsClient client,
  String? start,
}) => showHermesSurface<String>(
  context: context,
  surfaceKey: const ValueKey('agent-folder-surface'),
  builder: (context) => _FolderBrowser(
    client: client,
    start: start,
    onPicked: (folder) => Navigator.of(context).pop(folder),
  ),
);

class AgentPickerSheet extends StatefulWidget {
  const AgentPickerSheet({
    required this.client,
    required this.agents,
    this.defaultFolder,
    this.offerHermes = false,
    this.sharedServer = true,
    this.blocked,
    super.key,
  });

  final ConsoleAgentsClient client;
  final List<ConsoleAgent> agents;
  final String? defaultFolder;

  /// Lists Hermes first (a new chat's «Talk to»): choosing it only closes the
  /// sheet, and no agent is preselected.
  final bool offerHermes;

  /// The server's agents belong to a shared service.
  final bool sharedServer;

  /// Why a thread cannot be started now; the button stays off.
  final String? blocked;

  @override
  State<AgentPickerSheet> createState() => _AgentPickerSheetState();
}

class _AgentPickerSheetState extends State<AgentPickerSheet> {
  ConsoleAgent? _agent;
  String? _folder;

  /// The account chosen for [_agent]; null = the dashboard's own sign-in.
  String? _account;

  /// The accounts [_agent] can run with here (`default` first), or none when
  /// the server does not offer `accounts` or there is a single option. An
  /// agent session always runs on this server, never on an SSH computer.
  List<String> get _accountOptions {
    final agent = _agent;
    if (agent == null || !widget.client.supports('accounts')) return const [];
    final options = [
      'default',
      for (final id in agent.accounts)
        if (id != 'default') id,
    ];
    return options.length > 1 ? options : const [];
  }

  Future<void> _pickAccount() async {
    final agent = _agent;
    if (agent == null) return;
    final s = Strings.of(context);
    final chosen = await showHermesOptions<String>(
      context: context,
      title: s.hilAPickTitle(agent.displayName),
      subtitle: s.hilAHelp,
      selected: _account ?? 'default',
      surfaceKey: const ValueKey('agent-pick-account-options'),
      options: [
        for (final id in _accountOptions)
          HermesOption(
            key: ValueKey('agent-pick-account-$id'),
            value: id,
            label: id == 'default' ? s.hilAPanelSession : id,
            subtitle: id == 'default' ? s.hilAPanelSessionHelp : null,
            icon: id == 'default'
                ? HIcons.dns_outlined
                : HIcons.person_outline_rounded,
          ),
      ],
    );
    if (chosen == null || !mounted) return;
    setState(() => _account = chosen == 'default' ? null : chosen);
  }

  bool _browsing = false;
  late List<ConsoleAgent> _agents = widget.agents;
  bool _checking = false;
  Object? _checkError;

  @override
  void initState() {
    super.initState();
    final folder = widget.defaultFolder?.trim();
    _folder = folder == null || folder.isEmpty ? null : folder;
    final usable = _agents.where((a) => a.usable).toList();
    if (usable.length == 1 && !widget.offerHermes) _agent = usable.single;
  }

  Future<void> _checkAgain() async {
    if (_checking) return;
    setState(() {
      _checking = true;
      _checkError = null;
    });
    try {
      final agents = await widget.client.listAgents(refresh: true);
      if (!mounted) return;
      final chosen = _agent?.id;
      setState(() {
        // The same rows as before, in their new state, and any that became
        // worth offering.
        final listed = {for (final a in widget.agents) a.id};
        _agents = [
          for (final a in agents)
            if (a.offered || listed.contains(a.id)) a,
        ];
        _agent = _agents.where((a) => a.id == chosen && a.offered).firstOrNull;
        _checking = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _checkError = error;
        _checking = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AgentsTexts.of(context);
    final colors = Theme.of(context).hermes;
    if (_browsing) {
      return _FolderBrowser(
        client: widget.client,
        start: _folder,
        onPicked: (folder) => setState(() {
          _folder = folder;
          _browsing = false;
        }),
      );
    }
    final ready = _agent != null && _folder != null && widget.blocked == null;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(HermesSpace.x4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.offerHermes ? t.s.agtTalkTo : t.newSession,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            if (!widget.offerHermes)
              Text(t.pickAgent, style: TextStyle(color: colors.textSecondary)),
            if (_agents.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: HermesSpace.x3),
                child: Text(t.noAgents),
              ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  if (widget.offerHermes)
                    ListTile(
                      key: const ValueKey('agent-pick-hermes'),
                      selected: _agent == null,
                      leading: Icon(
                        _agent == null
                            ? HIcons.check_rounded
                            : HIcons.chat_bubble_outline_rounded,
                      ),
                      title: Text(t.s.agtHermes),
                      // The chat on screen is already Hermes'.
                      onTap: () => Navigator.of(context).pop(),
                    ),
                  for (final agent in _agents) ...[
                    ListTile(
                      key: ValueKey('agent-pick-${agent.id}'),
                      selected: _agent?.id == agent.id,
                      enabled: agent.offered,
                      leading: Icon(
                        _agent?.id == agent.id
                            ? HIcons.check_rounded
                            : HIcons.smart_toy_outlined,
                      ),
                      onTap: agent.offered
                          ? () => setState(() {
                              // Another agent: its own accounts.
                              if (_agent?.id != agent.id) _account = null;
                              _agent = agent;
                            })
                          : null,
                      title: Text(agent.displayName),
                      subtitle: agent.usable && agent.asksChecked
                          ? null
                          : Text(
                              [
                                if (!agent.usable) t.agentState(agent),
                                if (agent.offered && !agent.asksChecked)
                                  t.askWarning(agent),
                              ].join(' · '),
                              style: TextStyle(
                                fontSize: HermesType.sectionSize,
                                color: agent.offered
                                    ? colors.warning
                                    : colors.textSecondary,
                              ),
                            ),
                    ),
                    if (agent.signedOut)
                      if (!widget.sharedServer && agent.login.isNotEmpty)
                        AgentCommandBox(
                          key: ValueKey('agent-pick-login-${agent.id}'),
                          title: t.s.agtNextSignIn,
                          command: agent.login,
                          warning: true,
                          copyKey: ValueKey(
                            'agent-pick-copy-login-${agent.id}',
                          ),
                          padding: const EdgeInsets.fromLTRB(
                            HermesSpace.x4,
                            0,
                            HermesSpace.x4,
                            HermesSpace.x2,
                          ),
                        )
                      else
                        Padding(
                          padding: const EdgeInsets.fromLTRB(
                            HermesSpace.x4,
                            0,
                            HermesSpace.x4,
                            HermesSpace.x2,
                          ),
                          child: Text(
                            t.nextStep(agent, personal: !widget.sharedServer)!,
                            style: TextStyle(
                              fontSize: HermesType.sectionSize,
                              color: colors.warning,
                            ),
                          ),
                        ),
                  ],
                ],
              ),
            ),
            if (_agents.any((a) => a.signedOut) || _checkError != null) ...[
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: const ValueKey('agent-pick-check-again'),
                  onPressed: _checking ? null : _checkAgain,
                  icon: _checking
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(HIcons.refresh_rounded, size: 18),
                  label: Text(t.setupCheckAgain),
                ),
              ),
              if (_checkError != null)
                Text(
                  t.error(_checkError!),
                  style: TextStyle(
                    fontSize: HermesType.sectionSize,
                    color: colors.warning,
                  ),
                ),
            ],
            const SizedBox(height: 8),
            ListTile(
              key: const ValueKey('agent-pick-folder'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(HIcons.folder_outlined),
              title: Text(_folder ?? t.pickFolder),
              subtitle: _folder == null ? null : Text(t.pickFolder),
              trailing: const Icon(HIcons.chevron_right_rounded),
              onTap: () => setState(() => _browsing = true),
            ),
            if (_accountOptions.isNotEmpty)
              ListTile(
                key: const ValueKey('agent-pick-account'),
                contentPadding: EdgeInsets.zero,
                minTileHeight: HermesSpace.tap,
                leading: const Icon(HIcons.person_outline_rounded),
                title: Text(_account ?? Strings.of(context).hilAPanelSession),
                subtitle: Text(Strings.of(context).hilAChoose),
                trailing: const Icon(HIcons.chevron_right_rounded),
                onTap: _pickAccount,
              ),
            if (widget.blocked != null && _agent != null)
              Padding(
                padding: const EdgeInsets.only(top: HermesSpace.x2),
                child: Text(
                  widget.blocked!,
                  key: const ValueKey('agent-pick-blocked'),
                  style: TextStyle(
                    fontSize: HermesType.sectionSize,
                    color: colors.warning,
                  ),
                ),
              ),
            const SizedBox(height: 12),
            FilledButton(
              key: const ValueKey('agent-pick-start'),
              onPressed: ready
                  ? () => Navigator.of(context).pop((
                      agent: _agent!.id,
                      folder: _folder!,
                      account: _accountOptions.isEmpty ? null : _account,
                    ))
                  : null,
              child: Text(t.newSession),
            ),
          ],
        ),
      ),
    );
  }
}

/// `roots.list` → `dirs.list`: walks the server folders the service allows.
class _FolderBrowser extends StatefulWidget {
  const _FolderBrowser({
    required this.client,
    required this.start,
    required this.onPicked,
  });

  final ConsoleAgentsClient client;
  final String? start;
  final ValueChanged<String> onPicked;

  @override
  State<_FolderBrowser> createState() => _FolderBrowserState();
}

class _FolderBrowserState extends State<_FolderBrowser> {
  List<String> _roots = const [];
  String? _path;
  List<String> _dirs = const [];
  bool _loading = true;
  Object? _error;
  final TextEditingController _query = TextEditingController();

  /// Above this many folders a search box appears.
  static const int _searchFrom = 8;

  @override
  void initState() {
    super.initState();
    _load(widget.start);
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  List<String> _matching(List<String> names) {
    final query = _query.text.trim().toLowerCase();
    if (query.isEmpty) return names;
    return [
      for (final name in names)
        if (name.toLowerCase().contains(query)) name,
    ];
  }

  bool _isRoot(String path) => _roots.contains(path);

  Future<void> _load(String? path) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      if (_roots.isEmpty) _roots = await widget.client.listRoots();
      final target = path ?? (_roots.length == 1 ? _roots.single : null);
      final dirs = target == null
          ? const <String>[]
          : await widget.client.listDirs(target);
      if (!mounted) return;
      setState(() {
        if (target != _path) _query.clear();
        _path = target;
        _dirs = dirs;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  String _join(String parent, String child) =>
      parent.endsWith('/') ? '$parent$child' : '$parent/$child';

  String? _parent(String path) {
    if (_isRoot(path)) return null;
    final cut = path.lastIndexOf('/');
    if (cut <= 0) return null;
    return path.substring(0, cut);
  }

  @override
  Widget build(BuildContext context) {
    final t = AgentsTexts.of(context);
    final path = _path;
    final error = _error;
    final listed = path == null ? _roots : _dirs;
    final shown = _matching(listed);
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.6,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              title: Text(path ?? t.pickFolder),
              trailing: path == null
                  ? null
                  : FilledButton(
                      key: const ValueKey('agent-folder-use'),
                      onPressed: () => widget.onPicked(path),
                      child: Text(t.useThisFolder),
                    ),
            ),
            if (listed.length > _searchFrom)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  HermesSpace.x4,
                  0,
                  HermesSpace.x4,
                  HermesSpace.x2,
                ),
                child: TextField(
                  key: const ValueKey('agent-folder-search'),
                  controller: _query,
                  autocorrect: false,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: const Icon(HIcons.search_rounded),
                    hintText: t.s.hilSearchFolders,
                  ),
                ),
              ),
            const Divider(height: 1),
            Expanded(
              child: _loading
                  ? const Center(child: ConsoleLoader.medium())
                  : error != null
                  ? Center(child: Text(t.error(error)))
                  : ListView(
                      children: [
                        if (path == null)
                          for (final root in shown)
                            ListTile(
                              leading: const Icon(HIcons.folder_outlined),
                              title: Text(root),
                              onTap: () => _load(root),
                            )
                        else ...[
                          if (_parent(path) != null)
                            ListTile(
                              leading: const Icon(
                                HIcons.keyboard_arrow_up_rounded,
                              ),
                              title: Text(t.parentFolder),
                              onTap: () => _load(_parent(path)),
                            )
                          else if (_roots.length > 1)
                            ListTile(
                              leading: const Icon(
                                HIcons.keyboard_arrow_up_rounded,
                              ),
                              title: Text(t.parentFolder),
                              onTap: () => setState(() => _path = null),
                            ),
                          for (final dir in shown)
                            ListTile(
                              leading: const Icon(HIcons.folder_outlined),
                              title: Text(dir),
                              onTap: () => _load(_join(path, dir)),
                            ),
                        ],
                        if (shown.isEmpty && listed.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.all(HermesSpace.x4),
                            child: Text(t.s.slEmptySearchTitle),
                          ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
