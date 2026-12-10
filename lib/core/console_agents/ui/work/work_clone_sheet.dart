// «Traer un repositorio» (mock f13, PROTOCOL §10.19 `repos.clone`): clone an
// https address into a folder of this server or of one of its SSH computers,
// then work there. The address is checked as the server checks it (the rule
// of Console Code's `git_review.rs::clone_source`, which the plugin ports), so
// a wrong one is said while typing. The clone runs on the server: «Cancelar»
// only stops watching it here.
//
// Also the one place that chooses a thread's folder: an existing one (the
// folder browser of the server, or a path typed for an SSH computer, browsed
// with `work.files` when a thread there allows it) or a new clone.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/modal.dart';
import '../../../design/list.dart' show HermesListGroup, HermesListRow;
import '../../../design/tokens.dart'
    show HermesPaneScale, HermesSpace, HermesType;
import '../../../theme/app_theme.dart';
import '../../../widgets/console_loader.dart';
import '../../../widgets/hermes_premium_ui.dart'
    hide HermesListRow, HermesListSection;
import '../../console_agents_errors.dart';
import '../../console_agents_work_client.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import '../agent_picker_sheet.dart' show showAgentFolderBrowser;
import '../agents_texts.dart';
import 'work_chrome.dart';
import 'work_form_fields.dart';
import '../../../theme/pacing.dart';

/// How often a running clone is asked about (§10.19: every 1–2 s).
@visibleForTesting
Duration workClonePoll = HermesPacing.clonePoll;

/// Why an address or a folder name cannot be cloned, before asking.
enum WorkCloneProblem { url, name }

/// The folder a clone of [url] makes ([name] when given), or why it cannot
/// be cloned. The rule of Console Code's `clone_source` (and the plugin's
/// `repos.clone`): only `https://` with a host, no user, password, query or
/// fragment; the folder is letters, digits, `.`, `_` or `-`, not starting with
/// `.` or `-`, at most 128.
({String? folder, WorkCloneProblem? problem}) workCloneCheck(
  String url, [
  String? name,
]) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      uri.host.isEmpty) {
    return (folder: null, problem: WorkCloneProblem.url);
  }
  final wanted = name?.trim() ?? '';
  if (wanted.isNotEmpty) {
    return _safeName(wanted)
        ? (folder: wanted, problem: null)
        : (folder: null, problem: WorkCloneProblem.name);
  }
  // The encoded path, as the server reads it: `%2Db` is not a name.
  final path = uri.path.replaceFirst(RegExp(r'/+$'), '');
  final leaf = path.split('/').last;
  final derived = leaf.endsWith('.git')
      ? leaf.substring(0, leaf.length - 4)
      : leaf;
  return _safeName(derived)
      ? (folder: derived, problem: null)
      : (folder: null, problem: WorkCloneProblem.url);
}

bool _safeName(String name) =>
    name.isNotEmpty &&
    name.length <= 128 &&
    !name.startsWith('.') &&
    !name.startsWith('-') &&
    RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(name);

/// What a refused or failed clone says, in the app's language (desktop review
/// finding 9: the plugin speaks English). [detail] is git's own last line,
/// shown under it, never the plugin's sentence as the main text.
({String text, String? detail}) workCloneErrorText(
  Strings s, {
  String? reason,
  String? message,
}) {
  final said = (message ?? '').trim();
  final key = said.toLowerCase().replaceFirst(RegExp(r'\.$'), '');
  String? known = switch (key) {
    'only an https:// address of a repository can be cloned' ||
    'only an https:// address without a user, password, query or fragment' =>
      s.hilTCloneBadUrl,
    'that address does not end in a repository name' => s.hilTCloneNoName,
    _ when key.startsWith("the new folder's name must be") =>
      s.hilTCloneBadName,
    'a file or folder of that name is already there' => s.hilTCloneExists,
    'the new folder could not be made there' => s.hilTCloneCannotMake,
    'the folder must be an absolute path on that host' => s.hilTCloneAbsolute,
    'git is not installed on the server' => s.hilTCloneNoGit,
    'the clone took too long' => s.hilTCloneTimeout,
    'no such folder on that host' => s.hilTCloneNoFolder,
    'no such host' => s.hilTCloneNoHost,
    _ => null,
  };
  known ??= switch (reason) {
    'limit' => s.hilTCloneLimit,
    'forbidden_cwd' => s.hilErrForbiddenFolder,
    'host_untrusted' => s.hilErrHostUntrusted,
    'host_unreachable' => s.hilErrHostUnreachable,
    'not_found' => s.hilTCloneNoFolder,
    _ => null,
  };
  if (known != null) return (text: known, detail: null);
  return (text: s.hilTCloneFailed, detail: said.isEmpty ? null : said);
}

/// A folder of [computer] (null: this server) for a thread: one that exists,
/// or a new clone. Null when nothing was chosen.
Future<String?> chooseWorkFolder(
  BuildContext context, {
  required WorkFeed feed,
  WorkComputer? computer,
  String? current,
}) async {
  final s = Strings.of(context);
  final client = feed.client;
  if (client == null) return null;
  final ssh = computer?.isSsh ?? false;
  final canClone =
      feed.supports(WorkFeature.clone) &&
      !feed.readOnly &&
      (!ssh || computer!.trusted);
  if (!canClone) return _pickExisting(context, feed, computer, current);
  final how = await showHermesOptions<bool>(
    context: context,
    title: s.hilTFolderTitle,
    surfaceKey: const ValueKey('work-folder-how'),
    options: [
      HermesOption(
        key: const ValueKey('work-folder-existing'),
        value: false,
        label: ssh ? s.hilTFolderTypeOrPick : s.hilTFolderExisting,
        icon: HIcons.folder_outlined,
      ),
      HermesOption(
        key: const ValueKey('work-folder-clone'),
        value: true,
        label: s.hilTCloneAction,
        subtitle: s.hilTCloneActionHelp,
        icon: HIcons.download_rounded,
      ),
    ],
  );
  if (how == null || !context.mounted) return null;
  return how
      ? showWorkClone(context, feed: feed, computer: computer, parent: current)
      : _pickExisting(context, feed, computer, current);
}

Future<String?> _pickExisting(
  BuildContext context,
  WorkFeed feed,
  WorkComputer? computer,
  String? current,
) async {
  final client = feed.client;
  if (client == null) return null;
  if (!(computer?.isSsh ?? false)) {
    return showAgentFolderBrowser(context, client: client, start: current);
  }
  return _typeRemoteFolder(context, feed, computer!, current);
}

/// A thread of [feed] on [computer], whose folder `work.files` can browse.
Work? _threadOn(WorkFeed feed, WorkComputer computer) {
  if (!feed.supports(WorkFeature.hostFiles)) return null;
  for (final work in feed.works) {
    if (work.host.id == computer.id && work.state != WorkState.undone) {
      return work;
    }
  }
  return null;
}

/// An absolute path on an SSH computer: typed, or found from a thread that
/// already works there.
Future<String?> _typeRemoteFolder(
  BuildContext context,
  WorkFeed feed,
  WorkComputer computer,
  String? current,
) async {
  final s = Strings.of(context);
  final field = TextEditingController(text: current ?? '');
  final thread = _threadOn(feed, computer);
  final label = computer.label.isNotEmpty ? computer.label : computer.id;
  final saved = await showHermesFormDialog<bool>(
    context: context,
    title: s.hilFolderOnHost(label),
    useRootNavigator: true,
    surfaceKey: const ValueKey('work-remote-folder'),
    body: (dialogContext, setState) => DisposeControllersOnUnmount(
      controllers: [field],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const ValueKey('work-remote-folder-field'),
            controller: field,
            autocorrect: false,
            decoration: InputDecoration(
              hintText: '/home/…',
              errorText:
                  field.text.trim().isEmpty || field.text.trim().startsWith('/')
                  ? null
                  : s.hilTAbsolutePath,
            ),
            onChanged: (_) => setState(() {}),
          ),
          if (thread != null)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                key: const ValueKey('work-remote-folder-browse'),
                style: const ButtonStyle(
                  minimumSize: WidgetStatePropertyAll(
                    Size(HermesSpace.tap, HermesSpace.tap),
                  ),
                ),
                onPressed: () async {
                  final picked = await showHermesSurface<String>(
                    context: dialogContext,
                    surfaceKey: const ValueKey('work-remote-browser'),
                    builder: (sheet) => _RemoteFolderBrowser(
                      feed: feed,
                      work: thread,
                      onPicked: (path) => Navigator.of(sheet).pop(path),
                    ),
                  );
                  if (picked != null) setState(() => field.text = picked);
                },
                icon: const Icon(HIcons.folder_open_outlined, size: 18),
                label: Text(s.hilTBrowseIn(thread.title)),
              ),
            ),
        ],
      ),
    ),
    enabled: (save) {
      final text = field.text.trim();
      return !save || (text.startsWith('/') && text.length > 1);
    },
    actions: [
      HermesDialogAction(
        label: s.commonCancel,
        value: false,
        style: HermesDialogActionStyle.cancel,
      ),
      HermesDialogAction(
        key: const ValueKey('work-remote-folder-use'),
        label: s.hilUseThis,
        value: true,
      ),
    ],
  );
  if (saved != true) return null;
  final path = field.text.trim();
  return path.startsWith('/') ? path : null;
}

/// The folders under a thread's folder on its SSH computer (`work.files
/// list`, only directories). Read only; nothing outside that folder.
class _RemoteFolderBrowser extends StatefulWidget {
  const _RemoteFolderBrowser({
    required this.feed,
    required this.work,
    required this.onPicked,
  });

  final WorkFeed feed;
  final Work work;
  final ValueChanged<String> onPicked;

  @override
  State<_RemoteFolderBrowser> createState() => _RemoteFolderBrowserState();
}

class _RemoteFolderBrowserState extends State<_RemoteFolderBrowser> {
  String _path = '';
  String _root = '';
  WorkFileList? _list;
  Object? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_open(''));
  }

  Future<void> _open(String path) async {
    setState(() {
      _list = null;
      _error = null;
    });
    try {
      final list = await widget.feed.run(
        (client) => client.listWorkFiles(widget.work.id, path),
      );
      if (!mounted) return;
      setState(() {
        _list = list;
        if (list.root.isNotEmpty) _root = list.root;
        _path = path.isEmpty ? _root : path;
      });
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final list = _list;
    final error = _error;
    final folders = [
      for (final entry in list?.entries ?? const <WorkFileEntry>[])
        if (entry.isDirectory) entry,
    ];
    final up = _path.isNotEmpty && _path != _root
        ? _path.substring(0, _path.lastIndexOf('/'))
        : null;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.7,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            HermesSurfaceHeader(title: _path, showClose: true),
            Flexible(
              child: error != null
                  ? Padding(
                      padding: const EdgeInsets.all(HermesSpace.x4),
                      child: Text(
                        AgentsTexts.of(context).error(error),
                        style: HermesType.support.copyWith(color: colors.error),
                      ),
                    )
                  : list == null
                  ? const Center(child: ConsoleLoader.medium())
                  : ListView(
                      shrinkWrap: true,
                      children: [
                        if (up != null && up.length >= _root.length)
                          HermesListRow(
                            key: const ValueKey('work-remote-up'),
                            icon: HIcons.arrow_upward_rounded,
                            title: '..',
                            onTap: () => _open(up == _root ? '' : up),
                          ),
                        for (final folder in folders)
                          HermesListRow(
                            key: ValueKey('work-remote-dir-${folder.name}'),
                            icon: HIcons.folder_outlined,
                            title: folder.name,
                            trailing: const Icon(HIcons.chevron_right_rounded),
                            onTap: () => _open(folder.path),
                          ),
                        if (folders.isEmpty)
                          HermesListRow(title: s.hilTNoFolders),
                      ],
                    ),
            ),
            Padding(
              padding: const EdgeInsets.all(HermesSpace.x4),
              child: FilledButton(
                key: const ValueKey('work-remote-pick'),
                style: const ButtonStyle(
                  minimumSize: WidgetStatePropertyAll(
                    Size.fromHeight(HermesSpace.tap),
                  ),
                ),
                onPressed: _path.isEmpty ? null : () => widget.onPicked(_path),
                child: Text(s.hilUseThis),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Clones a repository on [computer] (null: this server) and completes with
/// the new folder, or null.
Future<String?> showWorkClone(
  BuildContext context, {
  required WorkFeed feed,
  WorkComputer? computer,
  String? parent,
  String? url,
}) => Navigator.of(context).push<String>(
  MaterialPageRoute<String>(
    fullscreenDialog: true,
    builder: (_) => WorkCloneScreen(
      feed: feed,
      computer: computer,
      parent: parent,
      url: url,
    ),
  ),
);

enum _Phase { typing, cloning, failed }

/// «Traer un repositorio» (mock v2 04): the address, the folder's name, where
/// it is cloned («Clonar en», «Dentro de») as rows of one group, the note on
/// private repositories, and «Clonar» at the foot.
class WorkCloneScreen extends StatefulWidget {
  const WorkCloneScreen({
    required this.feed,
    this.computer,
    this.parent,
    this.url,
    super.key,
  });

  final WorkFeed feed;
  final WorkComputer? computer;
  final String? parent;

  /// The repository to clone, filled in (a repository of «Conectores»).
  final String? url;

  @override
  State<WorkCloneScreen> createState() => _WorkCloneScreenState();
}

class _WorkCloneScreenState extends State<WorkCloneScreen> {
  late final TextEditingController _url = TextEditingController(
    text: widget.url ?? '',
  );
  final TextEditingController _name = TextEditingController();
  late String _parent = widget.parent ?? '';
  late final WorkComputer? _computer = widget.computer;
  _Phase _phase = _Phase.typing;
  String? _op;
  Timer? _poll;
  ({String text, String? detail})? _failure;
  bool _gone = false;
  bool _cancelled = false;

  bool get _ssh => _computer?.isSsh ?? false;
  String get _host => _computer?.id ?? 'local';

  @override
  void dispose() {
    _gone = true;
    _poll?.cancel();
    _url.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _pickParent() async {
    final picked = await _pickExisting(
      context,
      widget.feed,
      _computer,
      _parent.isEmpty ? null : _parent,
    );
    if (picked != null && mounted) setState(() => _parent = picked);
  }

  bool get _ready {
    final check = workCloneCheck(_url.text, _name.text);
    return check.problem == null &&
        _parent.isNotEmpty &&
        (!_ssh || _parent.startsWith('/'));
  }

  Future<void> _start() async {
    if (!_ready || _phase == _Phase.cloning) return;
    final s = Strings.of(context);
    setState(() {
      _phase = _Phase.cloning;
      _failure = null;
    });
    try {
      final clone = await widget.feed.run(
        (client) => client.cloneRepository(
          host: _host,
          url: _url.text.trim(),
          parent: _parent,
          name: _name.text.trim().isEmpty ? null : _name.text.trim(),
        ),
      );
      if (_gone || _cancelled) return;
      _op = clone.op;
      _schedule();
    } on ConsoleAgentsRpcException catch (error) {
      if (_gone) return;
      setState(() {
        _phase = _Phase.failed;
        _failure = workCloneErrorText(
          s,
          reason: error.reason.wire,
          message: error.message,
        );
      });
    } on Object catch (error) {
      if (_gone || !mounted) return;
      setState(() {
        _phase = _Phase.failed;
        _failure = (text: AgentsTexts.of(context).error(error), detail: null);
      });
    }
  }

  void _schedule() {
    _poll?.cancel();
    _poll = Timer(workClonePoll, () => unawaited(_check()));
  }

  Future<void> _check() async {
    final op = _op;
    if (op == null || _gone) return;
    final s = Strings.of(context);
    try {
      final status = await widget.feed.run((client) => client.cloneStatus(op));
      // Cancelled meanwhile: this screen no longer watches that clone.
      if (_gone || !mounted || _op != op) return;
      switch (status.state) {
        case WorkCloneState.running:
          _schedule();
        case WorkCloneState.done:
          final folder = status.folder;
          if (folder != null && folder.isNotEmpty) {
            Navigator.of(context).pop(folder);
          } else {
            setState(() {
              _phase = _Phase.failed;
              _failure = (text: s.hilTCloneFailed, detail: null);
            });
          }
        case WorkCloneState.failed:
          setState(() {
            _phase = _Phase.failed;
            _failure = workCloneErrorText(
              s,
              reason: status.reason,
              message: status.error,
            );
          });
      }
    } on Object catch (error) {
      if (_gone || !mounted) return;
      setState(() {
        _phase = _Phase.failed;
        _failure = (text: AgentsTexts.of(context).error(error), detail: null);
      });
    }
  }

  /// The clone goes on on the server; this screen only stops watching.
  void _cancel() {
    _cancelled = true;
    _poll?.cancel();
    _op = null;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final note = HermesType.support.copyWith(color: colors.textSecondary);
    final url = _url.text.trim();
    final check = workCloneCheck(_url.text, _name.text);
    final computer = _computer;
    final where = computer != null && _ssh
        ? (computer.label.isNotEmpty ? computer.label : computer.id)
        : s.hilThisServer;
    final cloning = _phase == _Phase.cloning;
    final failure = _failure;
    final parent = _parent;
    return WorkSubpage(
      pill: true,
      key: const ValueKey('work-clone'),
      title: s.hilTBringRepo,
      // The screen's one action, at the foot; while it runs, what it does
      // and «Cancelar» take its place.
      bottom: cloning
          ? Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  key: const ValueKey('work-clone-running'),
                  children: [
                    const ConsoleLoader.small(),
                    const SizedBox(width: HermesSpace.x2),
                    Expanded(child: Text(s.hilTCloning, style: note)),
                    TextButton(
                      key: const ValueKey('work-clone-cancel'),
                      style: const ButtonStyle(
                        minimumSize: WidgetStatePropertyAll(
                          Size(HermesSpace.tap, HermesSpace.tap),
                        ),
                      ),
                      onPressed: _cancel,
                      child: Text(s.commonCancel),
                    ),
                  ],
                ),
                Text(s.hilTCloneCancelNote, style: note),
              ],
            )
          : FilledButton(
              key: const ValueKey('work-clone-start'),
              style: const ButtonStyle(
                minimumSize: WidgetStatePropertyAll(
                  Size.fromHeight(HermesSpace.tap),
                ),
              ),
              onPressed: _ready ? _start : null,
              child: Text(s.hilTCloneStart),
            ),
      children: [
        TextField(
          key: const ValueKey('work-clone-url'),
          controller: _url,
          enabled: !cloning,
          keyboardType: TextInputType.url,
          autocorrect: false,
          onChanged: (_) => setState(() {}),
          decoration: workPillDecoration(
            context,
            hint: s.hilTCloneUrl,
            icon: HIcons.link_rounded,
            errorText: url.isNotEmpty && check.problem == WorkCloneProblem.url
                ? s.hilTCloneBadUrl
                : null,
          ),
        ),
        const SizedBox(height: HermesPaneScale.gap),
        TextField(
          key: const ValueKey('work-clone-name'),
          controller: _name,
          enabled: !cloning,
          autocorrect: false,
          onChanged: (_) => setState(() {}),
          decoration: workPillDecoration(
            context,
            hint: s.hilTCloneName,
            icon: HIcons.folder_outlined,
            helperText: check.folder == null
                ? null
                : s.hilTCloneFolderWillBe(check.folder!),
            errorText: check.problem == WorkCloneProblem.name
                ? s.hilTCloneBadName
                : null,
          ),
        ),
        const SizedBox(height: HermesPaneScale.gap),
        HermesListGroup(
          children: [
            HermesListRow(
              key: const ValueKey('work-clone-where'),
              icon: HIcons.dns_outlined,
              title: s.hilNewCloneOn,
              value: where,
              muted: cloning,
              showChevron: false,
            ),
            HermesListRow(
              key: ValueKey(
                _ssh ? 'work-clone-parent' : 'work-clone-parent-local',
              ),
              icon: HIcons.folder_outlined,
              title: s.hilNewCloneInside,
              value: parent.isEmpty ? s.hilSubPick : parent,
              muted: cloning,
              onTap: cloning ? null : _pickParent,
            ),
          ],
        ),
        const SizedBox(height: HermesPaneScale.gap),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x1),
          child: Text(
            _ssh ? s.hilTCloneCredsSsh : s.hilTCloneCredsServer,
            key: const ValueKey('work-clone-note'),
            style: note,
          ),
        ),
        if (failure != null) ...[
          const SizedBox(height: HermesPaneScale.gap),
          Column(
            key: const ValueKey('work-clone-error'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              WorkErrorLine(message: failure.text),
              if (failure.detail case final detail?)
                Padding(
                  padding: const EdgeInsets.only(top: HermesSpace.x2),
                  child: Text(
                    detail,
                    style: HermesType.mono.copyWith(
                      color: colors.textSecondary,
                      fontSize: HermesType.supportSize,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}
