// The one «Cambios» (m1472, approved by the owner on 6 Dec): opened from the
// chat's ⋯ (or a thread's), one screen with the filter «Este hilo | Todos
// los hilos» over the files the thread changed, each with its diff in its
// row ([GitCambiosView]). «Este hilo» is the thread at work now (L10),
// else the chat's own folder; «Todos los hilos» adds the copies of every
// thread made in the chat's folder or born in it. No chip per agent and
// nothing that saves: the agent saves.
//
// [WorkChangesPanel] is what a thread's own «Cambios» tab still draws (its
// «Guardar», owner 30 Nov), and the older chat panel with a chip per agent
// that only [WorkChatCambios] (work_chat_band.dart) still builds.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/tokens.dart'
    show HermesPaneScale, HermesSpace, HermesType;
import '../../../models/connection.dart';
import '../../../models/git_hub.dart' show gitSafeText;
import '../../../screens/git_cambios_parts.dart'
    show GitAgentSavesNote, GitRemoteCopy, GitRepoSection;
import '../../../screens/git_cambios_view.dart'
    show GitCambiosSource, GitCambiosView;
import '../../../screens/git_hub_screen.dart';
import '../../../services/git_review_controller.dart' show GitStatusCache;
import '../../../services/screen_snapshots.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/hermes_premium_ui.dart'
    show HermesSegment, HermesSegmentedControl;
import '../../console_agents_errors.dart';
import '../../console_agents_hub.dart';
import '../../console_agents_work_client.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import '../agents_texts.dart';
import 'work_actions.dart' show showWorkNotice;
import 'work_chat_forge.dart';
import 'work_chrome.dart' show WorkChip, WorkChips, WorkEmpty;
import 'work_connections_screen.dart' show openWorkConnections;
import 'work_navigation.dart' show openWork;
import 'work_forge_view.dart'
    show WorkForgeDetailScreen, WorkForgeList, workForgeName, workForgePlace;
import 'work_review_card.dart';
import 'work_widgets.dart' show AgentMark;

/// What draws one thread's copy in the panel (its Git, read-only or not).
/// The screen that shows the panel gives it: Console Agents' folder never
/// reaches the gateway itself (see work_hermes/work_git_copy.dart).
typedef WorkCopyBuilder = Widget Function(Work work, {required bool readOnly});

/// A thread whose separate copy belongs in the «Cambios» of the chat
/// working in [folder]: still alive, in a copy of its own, and made in
/// that folder or born in the chat ([sessions], its band's) wherever it
/// works (L10, the owner 5 Dec: a chat in ~/.hermes whose agents work in
/// other clones follows them).
bool workCopyIn(Work work, String? folder, {Set<String> sessions = const {}}) {
  if (work.state == WorkState.proposed || work.state == WorkState.undone) {
    return false;
  }
  // Working in the chat's own folder: the chat's files already.
  if (folder != null && work.gitPath == folder) return false;
  if (folder != null && work.folder == folder) return true;
  final born = work.origin.session;
  return born != null && sessions.contains(born);
}

/// The thread [threads] follow now: the one working, else the one alive,
/// else the last one touched (L10: «Cambios» opens on it when the chat's
/// own folder is no repository).
Work? workActive(Iterable<Work> threads) {
  Work? best;
  int rank(Work work) => work.state.working
      ? 2
      : work.state.live
      ? 1
      : 0;
  double when(Work work) =>
      work.updatedAt > 0 ? work.updatedAt : work.createdAt;
  for (final work in threads) {
    if (best == null ||
        rank(work) > rank(best) ||
        (rank(work) == rank(best) && when(work) > when(best))) {
      best = work;
    }
  }
  return best;
}

/// Where [GitStatusCache] keeps what is read of [work]'s copy: its folder
/// on this server; on another computer, a key of its own (this server's
/// folder of the same path is another folder).
String workCopyStatusKey(Work work) =>
    work.host.isSsh ? 'ssh:${work.host.id}:${work.gitPath}' : work.gitPath;

/// The count of «Cambios» in the chat's ⋯ (owner, 1 Dec, G8): the chat's
/// own changed files ([chat], null when not read yet) plus those of its
/// threads' copies, the same files «Todo el chat» lists: the copy's own
/// Git status once read ([statusOf] by [workCopyStatusKey], the count the
/// panel shows), else the plugin's count of its files not saved (raw
/// `git status`, which may count what the list hides: `.hermes/`).
int? workCambiosCount(
  int? chat,
  Iterable<Work> threads,
  String? folder, {
  int? Function(String key)? statusOf,
  Set<String> sessions = const {},
}) {
  var total = chat;
  for (final work in threads) {
    if (!workCopyIn(work, folder, sessions: sessions)) continue;
    final read = statusOf?.call(workCopyStatusKey(work));
    final files = read ?? work.changes?.dirty ?? 0;
    if (files > 0) total = (total ?? 0) + files;
  }
  return total;
}

/// Who made [work]'s copy, as the panel names it: its agent, and the
/// thread's title when [threads] hold two of that agent.
String workCopyLabel(WorkFeed feed, Work work, List<Work> threads) {
  final agent = workAgentKey(work);
  if (agent.startsWith('thread:')) {
    return work.title.isEmpty ? work.projectName : work.title;
  }
  final name = feed.agentLabel(agent);
  final twice = threads.where((w) => workAgentKey(w) == agent).length > 1;
  return twice && work.title.isNotEmpty ? '$name · ${work.title}' : name;
}

/// Who made [work]'s copy: its coding agent, else its first one; a
/// thread with no agent is a group of its own.
String workAgentKey(Work work) {
  final agent = work.coder?.agent ?? work.agents.firstOrNull?.agent ?? '';
  return agent.isEmpty ? 'thread:${work.id}' : agent;
}

/// The mark of [work]'s agent (the chips and the rows of «Todo el chat»).
Widget workCopyMark(WorkFeed feed, Work work, {double size = 18}) {
  final coder = work.coder;
  return AgentMark(
    agent: coder?.agent ?? '',
    mark: coder?.mark ?? '',
    label: feed.agentLabel(coder?.agent ?? ''),
    size: size,
  );
}

/// The chat's one «Cambios» (m1472): the thread at work now as «Este
/// hilo», the chat's own folder ([changes], read with its Git client) and
/// its threads' copies as «Todos los hilos»; a thread's pull requests and
/// issues as folded rows under its files. Where the server's agents read
/// the forge and the chat's folder has a GitHub or GitLab remote, m1474
/// (the owner, 7 Dec) adds the segments «Cambios | Pull requests | Issues» of
/// that repository (or of the one chosen for this chat), with nothing that
/// commits or pushes: the agent saves.
class WorkChatCambiosPanel extends StatefulWidget {
  const WorkChatCambiosPanel({
    required this.connection,
    required this.folder,
    required this.changes,
    this.sessions = const {},
    this.hub,
    this.chatId,
    this.readRemote,
    this.askChat,
    super.key,
  });

  /// Sends [text] to this chat as the composer does (true once sent; a
  /// refusal is told by the chat): «Trabajar» asks the chat's agent to
  /// create the thread (the owner, 7 Dec).
  final Future<bool> Function(String text)? askChat;

  /// The chat: the repository chosen in «Cambiar ▾» is kept for it.
  final String? chatId;

  /// The URL of the chat's folder's remote (its `.git/config`), or null.
  final Future<String?> Function()? readRemote;

  final SavedConnection connection;
  final String folder;
  final GitHubScreen changes;
  final ConsoleAgentsHub? hub;

  /// The chat's own sessions (its band's): the threads born in it come
  /// with their copies wherever they work.
  final Set<String> sessions;

  @override
  State<WorkChatCambiosPanel> createState() => _WorkChatCambiosPanelState();
}

/// What the server's `gh` said of one thread's repository (L10).
final class _ThreadForge {
  List<ForgeItem>? prs;
  List<ForgeItem>? issues;
  bool morePrs = false;
  bool moreIssues = false;

  /// Neither could be read (signed out, `gh` missing…).
  Object? failure;
}

enum _ChatTab { changes, prs, issues }

class _WorkChatCambiosPanelState extends State<WorkChatCambiosPanel> {
  late final WorkFeed _feed;

  /// Each thread's pull requests and issues, read once (by thread id).
  final Map<String, _ThreadForge> _forges = {};

  /// The changes keep what they read when the segments appear.
  final _changesKey = GlobalKey();
  _ChatTab _tab = _ChatTab.changes;

  /// Forge tabs already opened: only those exist (and keep what they read).
  final Set<_ChatTab> _opened = {};
  bool _started = false;

  /// The chat's folder's repository: its remote, else what its items name.
  WorkForgeRemote? _remote;

  /// The forge the chat's folder was read on.
  String _chatSource = 'github';

  /// The chat's folder read (null until then) and the repository chosen
  /// for this chat, read by name.
  WorkForgeCounts? _chat;
  WorkChatRepo? _choice;
  WorkForgeCounts? _chosen;

  /// The folder has no GitHub or GitLab remote: «Cambios» alone.
  bool _noRemote = false;

  @override
  void initState() {
    super.initState();
    _feed = WorkFeed.acquire(widget.connection, hub: widget.hub);
    _showKeptHead();
  }

  /// What the folder's forge said last (its remote and how many pull
  /// requests and issues), kept on the phone under the chat's connection
  /// and profile: the segments are there on the first frame (the owner, 8 dic:
  /// «abrir todo al toque»). Only painted: [_remote], [_chatSource] and
  /// [_chat] stay unread, so the reads (and GitLab when GitHub refuses)
  /// run as without it, and the first probe's answer replaces it, a
  /// failure too (a failed first read looks as it did before).
  _KeptHead? _keptHead;

  /// The folder's forge answered this opening: a kept head read late from
  /// storage is no longer painted.
  bool _headSettled = false;

  /// A probe of the chat's folder read its items this opening: a failure
  /// of the moment afterwards keeps what is shown.
  bool _headRead = false;

  void _showKeptHead() {
    final connection = widget.changes.snapshotConnection;
    if (connection == null) return;
    final profile = widget.changes.snapshotProfile;
    final folder = widget.folder;
    final kept = ScreenSnapshots.peek(
      _keptHeadKind,
      connection,
      profile,
      scope: folder,
    );
    if (kept != null) {
      _keptHead = kept;
      return;
    }
    // Not warmed yet (or another profile's chat): read from storage, and
    // painted only if nothing of this opening came first.
    unawaited(
      ScreenSnapshots.load(
        _keptHeadKind,
        connection,
        profile,
        scope: folder,
      ).then((kept) {
        final now = widget.changes.snapshotConnection;
        if (kept == null ||
            !mounted ||
            _headSettled ||
            _chat != null ||
            widget.folder != folder ||
            widget.changes.snapshotProfile != profile ||
            now == null ||
            now.id != connection.id ||
            ScreenSnapshots.endpointOf(now) !=
                ScreenSnapshots.endpointOf(connection)) {
          return;
        }
        setState(() => _keptHead = kept);
      }),
    );
  }

  /// Keeps [counts] as the folder's head; a folder its forge says is not
  /// one (or whose forge is signed out) forgets it, so it is not painted
  /// next time. A failure of the moment keeps the last one.
  void _keepHead(WorkForgeCounts counts, {required bool gone}) {
    final connection = widget.changes.snapshotConnection;
    if (connection == null || (!gone && _unread(counts))) return;
    ScreenSnapshots.save(
      _keptHeadKind,
      connection,
      widget.changes.snapshotProfile,
      gone
          ? null
          : _KeptHead(
              remote: _remote,
              source: _chatSource,
              prs: counts.prs,
              issues: counts.issues,
              morePrs: counts.morePrs,
              moreIssues: counts.moreIssues,
            ),
      scope: widget.folder,
    );
  }

  /// The chat's earlier ids in this panel (a new chat gets its stored
  /// session once saved; voice or compression may change it again).
  final List<String> _formerKeys = [];

  /// The repository chosen for this chat: under its id, else under an
  /// earlier one (then copied to this id; the earlier is kept, the chat may
  /// be reopened by it).
  Future<WorkChatRepo?> _recall() async {
    final connection = widget.connection.id;
    final key = _chatKey;
    final here = await WorkChatRepoMemory.read(connection, key);
    if (here != null) return here;
    for (final former in _formerKeys.reversed.toList()) {
      final there = await WorkChatRepoMemory.read(connection, former);
      if (there == null) continue;
      await WorkChatRepoMemory.write(connection, key, there);
      return there;
    }
    return null;
  }

  /// [_start] has read the choice: until then it reads it itself, under
  /// the chat's id of that moment.
  bool _recalled = false;

  /// A new id for the chat: what was already chosen under it wins (it is
  /// newer); else what is shown now goes with it.
  @override
  void didUpdateWidget(WorkChatCambiosPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = oldWidget.chatId ?? oldWidget.folder;
    if (before == _chatKey) return;
    _formerKeys
      ..remove(before)
      ..add(before);
    if (!_recalled) return;
    final connection = widget.connection.id;
    final key = _chatKey;
    unawaited(() async {
      final mine = await WorkChatRepoMemory.read(connection, key);
      if (!mounted || _chatKey != key) return;
      if (mine != null) {
        if (mine == _choice) return;
        setState(() {
          _choice = mine;
          _chosen = null;
        });
        await _probeChoice();
        return;
      }
      final choice = _choice;
      if (choice != null) {
        await WorkChatRepoMemory.write(connection, key, choice);
      }
    }());
  }

  @override
  void dispose() {
    _feed.release();
    super.dispose();
  }

  String get _chatKey => widget.chatId ?? widget.folder;

  /// The folder's remote shown: the one read, else the kept one until the
  /// first probe answers.
  WorkForgeRemote? get _shownRemote => _remote ?? _keptHead?.remote;

  /// The forge the chat's folder is shown on.
  String get _shownSource =>
      (_remote == null ? _keptHead?.source : null) ?? _chatSource;

  String get _forgeSource => _choice?.source ?? _shownSource;

  WorkForgeCounts? get _counts =>
      _choice == null ? _chat ?? _keptCounts : _chosen;

  /// The kept head's counts, painted until the first probe answers.
  WorkForgeCounts? get _keptCounts {
    final kept = _keptHead;
    if (kept == null) return null;
    return WorkForgeCounts()
      ..prs = kept.prs
      ..issues = kept.issues
      ..morePrs = kept.morePrs
      ..moreIssues = kept.moreIssues;
  }

  String get _chatName {
    final remote = _shownRemote;
    if (remote != null) return remote.repo;
    final parts = widget.folder.split('/').where((p) => p.isNotEmpty);
    return parts.isEmpty ? widget.folder : parts.last;
  }

  /// Once the server says it reads forges: the chat's choice, its folder's
  /// remote, then what the forge says of it (m1474).
  void _start() {
    if (_started || !_feed.supports(WorkFeature.issues)) return;
    _started = true;
    unawaited(() async {
      String? url;
      try {
        // A slow file route never holds the segments back for long.
        url = await widget.readRemote?.call().timeout(
          const Duration(seconds: 5),
        );
      } on Object {
        // Read from its items instead.
      }
      if (!mounted) return;
      // Read once the remote is, under the chat's id of now (again if it
      // changed while reading).
      WorkChatRepo? saved;
      String key;
      do {
        key = _chatKey;
        saved = await _recall();
        if (!mounted) return;
      } while (key != _chatKey);
      _recalled = true;
      final remote = url == null ? null : workForgeRemote(url);
      setState(() {
        _choice ??= saved;
        _remote = remote;
        if (remote != null) _chatSource = remote.source;
      });
      await _probeChat();
      if (_choice != null) await _probeChoice();
    }());
  }

  /// The open pull requests and issues of [source]: the chat's folder, or
  /// [repo] by name.
  Future<WorkForgeCounts> _probe(String source, {WorkChatRepo? repo}) async {
    final counts = WorkForgeCounts();
    await Future.wait([
      for (final kind in const ['prs', 'issues'])
        () async {
          try {
            final result = await workForgeProbe(
              _feed,
              source: source,
              kind: kind,
              folder: widget.folder,
              repo: repo,
            );
            if (kind == 'prs') {
              counts
                ..prs = result.items.length
                ..morePrs = result.more;
            } else {
              counts
                ..issues = result.items.length
                ..moreIssues = result.more;
            }
            for (final item in result.items) {
              counts.named ??= workForgeRemoteOfItem(item.url);
            }
          } on Object catch (error) {
            counts.error ??= error;
          }
        }(),
    ]);
    return counts;
  }

  static bool _unread(WorkForgeCounts counts) =>
      counts.prs == null && counts.issues == null;

  static bool _is(Object? error, ConsoleAgentsRpcReason reason) =>
      error is ConsoleAgentsRpcException && error.reason == reason;

  /// The plugin's refusal because the folder's remote is on [source].
  static bool _remoteOn(Object? error, String source) =>
      _is(error, ConsoleAgentsRpcReason.refused) &&
      (error! as ConsoleAgentsRpcException).message.contains(
        'remote is on $source',
      );

  Future<void> _probeChat() async {
    var source = _remote?.source ?? 'github';
    var counts = await _probe(source);
    // A remote not read: the plugin refuses GitHub for a GitLab folder
    // («this folder's remote is on gitlab», `forges.py` `repo_of`). But
    // `refused` is also the CLI failing or timing out: then GitLab is
    // tried, and kept unless it says the folder is GitHub's or refuses as
    // well.
    if (_remote == null &&
        _unread(counts) &&
        _is(counts.error, ConsoleAgentsRpcReason.refused)) {
      final gitlab = await _probe('gitlab');
      final onGitlab = _remoteOn(counts.error, 'gitlab');
      final onGithub = _remoteOn(gitlab.error, 'github');
      final bothFail =
          _unread(gitlab) && _is(gitlab.error, ConsoleAgentsRpcReason.refused);
      if (onGitlab || (!onGithub && !bothFail)) {
        source = 'gitlab';
        counts = gitlab;
      }
    }
    if (!mounted) return;
    final unread = _unread(counts);
    // No forge remote, or a folder the plugin does not read (outside its
    // roots, on a computer it cannot reach): «Cambios» alone.
    final noRemote =
        unread &&
        const {
          ConsoleAgentsRpcReason.notARepo,
          ConsoleAgentsRpcReason.forbiddenCwd,
          ConsoleAgentsRpcReason.outsideFolder,
          ConsoleAgentsRpcReason.unsupportedOnHost,
        }.any((reason) => _is(counts.error, reason));
    final gone = noRemote || (unread && workForgeNeedsConnection(counts.error));
    // A failure of the moment after a read of this opening keeps what it
    // read on screen.
    if (unread && !gone && _headRead) return;
    if (!unread) _headRead = true;
    setState(() {
      _headSettled = true;
      // The first answer replaces what was kept, a failure too: as before.
      _keptHead = null;
      _chat = counts;
      _chatSource = source;
      _noRemote = noRemote;
      // What the server read wins over a `.git` found by climbing (a
      // folder above may be another repository, e.g. a home's dotfiles).
      _remote = counts.named ?? _remote;
    });
    _keepHead(counts, gone: gone);
  }

  Future<void> _probeChoice() async {
    final choice = _choice;
    if (choice == null) return;
    final counts = await _probe(choice.source, repo: choice);
    if (!mounted || _choice != choice) return;
    setState(() => _chosen = counts);
  }

  /// «Abrir Conectores», and the forge read again once back.
  Future<void> _connect() async {
    await openWorkConnections(context, widget.connection, hub: widget.hub);
    if (!mounted) return;
    await _probeChat();
    await _probeChoice();
  }

  /// «Cambiar ▾»: «Elegir repositorio», kept for this chat.
  Future<void> _pick() async {
    final pick = await showWorkRepoPicker(
      context,
      feed: _feed,
      chat: _shownRemote,
      chatSource: _shownSource,
      chatName: _chatName,
      chosen: _choice,
      snapshotConnection: widget.changes.snapshotConnection,
      snapshotProfile: widget.changes.snapshotProfile,
    );
    if (pick == null || !mounted || pick.repo == _choice) return;
    setState(() {
      _choice = pick.repo;
      _chosen = null;
    });
    final connection = widget.connection.id;
    unawaited(() async {
      await WorkChatRepoMemory.write(connection, _chatKey, pick.repo);
      // Back to the chat's own: no earlier id of this chat brings the old
      // choice back.
      if (pick.repo == null) {
        for (final former in _formerKeys.toList()) {
          await WorkChatRepoMemory.write(connection, former, null);
        }
      }
    }());
    unawaited(_probeChoice());
  }

  /// The segments show once the folder is known to have a forge remote
  /// (or could not be told apart from one).
  bool get _tabs =>
      _feed.supports(WorkFeature.issues) &&
      !_noRemote &&
      (_shownRemote != null || _chat != null || _keptHead != null);

  /// The pull requests and issues of [work]'s repository, read where the
  /// thread works (its copy, also on an SSH computer: §10.22), never in
  /// the chat's folder. A folder with no GitHub remote says nothing.
  void _askForge(Work work) {
    if (_forges.containsKey(work.id) ||
        !_feed.supports(WorkFeature.issues) ||
        (work.host.isSsh && !_feed.supports(WorkFeature.forgesWork))) {
      return;
    }
    final forge = _forges[work.id] = _ThreadForge();
    final place = workForgePlace(_feed, folder: work.folder, work: work.id);
    for (final kind in const ['prs', 'issues']) {
      unawaited(() async {
        try {
          final result = await _feed.run(
            (client) => client.listIssues(
              folder: place.folder,
              work: place.work,
              source: 'github',
              kind: kind,
            ),
          );
          if (!mounted) return;
          setState(() {
            if (kind == 'prs') {
              forge
                ..prs = result.items
                ..morePrs = result.more;
            } else {
              forge
                ..issues = result.items
                ..moreIssues = result.more;
            }
          });
        } on Object catch (error) {
          // Only a missing sign-in or `gh` has a way out (Conectores); a
          // folder with no GitHub remote, or a failure of the moment,
          // leaves no row.
          if (!mounted || !workForgeNeedsConnection(error)) return;
          setState(() => forge.failure = error);
        }
      }());
    }
  }

  /// A pull request or an issue, to review it: its detail, files and
  /// diff, comments, «Comentar» and «Fusionar» (the writes Console has).
  void _openForge(
    String kind,
    ForgeItem item, {
    required String folder,
    Work? work,
  }) => unawaited(
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => WorkForgeDetailScreen(
          connection: widget.connection,
          feed: _feed,
          hub: widget.hub,
          folder: folder,
          source: 'github',
          kind: kind,
          item: item,
          workId: work?.id,
          host: work?.host.isSsh == true ? work!.host.id : null,
        ),
      ),
    ),
  );

  /// One folded row of [items] whose items open their detail.
  GitRepoSection _forgeRow(
    String kind,
    List<ForgeItem> items, {
    required bool more,
    required String folder,
    Work? work,
  }) {
    final s = Strings.of(context);
    final prs = kind == 'prs';
    return GitRepoSection(
      id: kind,
      icon: prs
          ? HIcons.merge_type_rounded
          : HIcons.radio_button_checked_rounded,
      label: prs ? s.cmbPullRequests : s.cmbIssues,
      count: items.length,
      more: more,
      // Masked as the Dashboard's pull requests are (a title may carry a
      // credential-shaped word).
      items: [
        for (final item in items)
          '#${item.number} · ${gitSafeText(item.title)}',
      ],
      onItem: (index) =>
          _openForge(kind, items[index], folder: folder, work: work),
    );
  }

  /// [work]'s rows under its copy: its pull requests and issues, or the
  /// way to the server's connections when its forge could not be read.
  List<GitRepoSection> _forgeRows(Work work) {
    // Read when its copy is first shown, not for every thread of the chat.
    _askForge(work);
    final forge = _forges[work.id];
    if (forge == null) return const [];
    final prs = forge.prs;
    final issues = forge.issues;
    if (prs == null && issues == null && forge.failure != null) {
      return [
        GitRepoSection(
          id: 'forge',
          icon: HIcons.link_rounded,
          label:
              '${workForgeName('github')} · '
              '${Strings.of(context).hilConnections}',
          onOpen: () => unawaited(
            openWorkConnections(context, widget.connection, hub: widget.hub),
          ),
        ),
      ];
    }
    return [
      if (prs != null)
        _forgeRow(
          'prs',
          prs,
          more: forge.morePrs,
          folder: work.folder,
          work: work,
        ),
      if (issues != null)
        _forgeRow(
          'issues',
          issues,
          more: forge.moreIssues,
          folder: work.folder,
          work: work,
        ),
    ];
  }

  /// [work] in the one «Cambios»: its copy, read with the chat's own Git
  /// client (that of another computer through `work.git`, which knows
  /// only what is not saved yet), and the way to ask its agent.
  GitCambiosSource _source(Work work, {required bool here}) =>
      workCambiosSource(
        _feed,
        work,
        readOnly: widget.connection.readOnly,
        onAsk: () => unawaited(
          openWork(context, widget.connection, work.id, hub: widget.hub),
        ),
        // Read when it is «Este hilo», not for every thread of the chat.
        sections: here ? _forgeRows(work) : const [],
      );

  String _count(int? count, bool more) =>
      count == null ? '' : (more ? '$count+' : '$count');

  /// «Pull requests» or «Issues» of the repository shown: the selector
  /// above the list, or the way to sign in.
  Widget _forgeTab(String kind) {
    final s = Strings.of(context);
    final source = _forgeSource;
    final counts = _counts;
    final choice = _choice;
    // Signed out (mock 4): the empty state in the middle with «Abrir
    // Conectores», nothing above it; back from there, read again (signed
    // in, the selector comes back).
    final signedOut =
        counts != null &&
        _unread(counts) &&
        workForgeNeedsConnection(counts.error);
    // The chat's own repository signed out: nothing above it. A chosen one
    // keeps «Cambiar ▾», the way back to the chat's.
    final out = WorkForgeSignedOut(
      source: source,
      onConnections: () => unawaited(_connect()),
    );
    if (signedOut && choice == null) return out;
    final forge = workForgeName(source);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            HermesSpace.x3,
            HermesSpace.x1,
            HermesSpace.x3,
            0,
          ),
          child: WorkRepoSelector(
            source: source,
            name: choice?.repo ?? _chatName,
            subtitle: choice == null ? s.cmbRepoOfChat(forge) : forge,
            onTap: () => unawaited(_pick()),
          ),
        ),
        Expanded(
          child: signedOut
              ? out
              : WorkForgeList(
                  key: ValueKey(
                    'work-chat-forge-$kind-${widget.connection.id}-'
                    '${widget.folder}-$source-${choice?.repo ?? ''}',
                  ),
                  connection: widget.connection,
                  feed: _feed,
                  snapshotProfile: widget.changes.snapshotConnection == null
                      ? null
                      : widget.changes.snapshotProfile,
                  // A repository chosen by name is not the chat's folder: «Trabajar»
                  // clones it, or asks for its folder (as from «Conectores»).
                  folder: choice == null ? widget.folder : '',
                  hub: widget.hub,
                  source: source,
                  repo: choice?.repo,
                  repoUrl: choice?.url ?? '',
                  kind: kind,
                  inChat: true,
                  workInChat: widget.askChat == null
                      ? null
                      : (item, {note}) => _workInChat(item, kind, note: note),
                  onCount: (count, more) {
                    if (!mounted || _choice != choice) return;
                    setState(() {
                      final into = _counts ?? WorkForgeCounts();
                      if (choice == null) {
                        _chat = into;
                      } else {
                        _chosen = into;
                      }
                      into.error = null;
                      if (kind == 'prs') {
                        into
                          ..prs = count
                          ..morePrs = more;
                      } else {
                        into
                          ..issues = count
                          ..moreIssues = more;
                      }
                    });
                  },
                ),
        ),
      ],
    );
  }

  /// «Trabajar» (the owner, 7 Dec): one short message to this chat, as the
  /// composer sends it, and its agent creates the thread with its own
  /// thread tools: no agent picked here, no «Nuevo hilo». It names the
  /// repository shown above and says nothing is published on the forge
  /// until the user confirms it.
  Future<void> _workInChat(ForgeItem item, String kind, {String? note}) async {
    final ask = widget.askChat;
    if (ask == null) return;
    final s = Strings.of(context);
    final source = _forgeSource;
    final forge = workForgeName(source);
    final repo = _choice?.repo ?? _chatName;
    final ref = '#${item.number}';
    final text = [
      kind == 'prs'
          ? s.cmbWorkAskPr(
              source == 'gitlab' ? s.cmbMrShort : s.cmbPrShort,
              ref,
              repo,
              item.title,
              item.url,
            )
          : s.cmbWorkAskIssue(ref, repo, item.title, item.url),
      if (note != null && note.trim().isNotEmpty) note.trim(),
      s.cmbWorkAskNoPublish(forge),
    ].join('\n');
    // A refusal is told by the chat's own send (read-only, outbox…).
    final sent = await ask(text);
    if (!sent || !mounted) return;
    showWorkNotice(
      context,
      '${s.cmbWorkAsked} ${s.cmbWorkNothingPublished(forge)}',
    );
  }

  Widget _segments() {
    final s = Strings.of(context);
    final counts = _counts;
    final gitlab = _forgeSource == 'gitlab';
    final prs = _count(counts?.prs, counts?.morePrs ?? false);
    final issues = _count(counts?.issues, counts?.moreIssues ?? false);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        HermesSpace.x3,
        HermesSpace.x1,
        HermesSpace.x3,
        HermesSpace.x1,
      ),
      child: HermesSegmentedControl<_ChatTab>(
        key: const ValueKey('work-chat-cambios-tabs'),
        minSegmentHeight: HermesPaneScale.segment,
        // Each label whole (m1474, «Pull requests · 2» on the phone).
        fitLabels: true,
        value: _tab,
        onChanged: (tab) => setState(() {
          _tab = tab;
          if (tab != _ChatTab.changes) _opened.add(tab);
        }),
        segments: [
          HermesSegment(
            key: const ValueKey('work-chat-tab-changes'),
            value: _ChatTab.changes,
            label: s.hilChanges,
          ),
          HermesSegment(
            key: const ValueKey('work-chat-tab-prs'),
            value: _ChatTab.prs,
            label: gitlab
                ? (prs.isEmpty ? s.cmbTabMrs : s.cmbTabMrsCount(prs))
                : (prs.isEmpty ? s.cmbPullRequests : s.cmbTabPrsCount(prs)),
            compactLabel: gitlab ? s.cmbTabMrs : s.cmbPullRequests,
          ),
          HermesSegment(
            key: const ValueKey('work-chat-tab-issues'),
            value: _ChatTab.issues,
            label: issues.isEmpty ? s.cmbIssues : s.cmbTabIssuesCount(issues),
            compactLabel: s.cmbIssues,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _feed,
    builder: (context, _) {
      _start();
      final threads = [
        for (final work in _feed.works)
          if (workCopyIn(work, widget.folder, sessions: widget.sessions)) work,
      ];
      // m1472: «Este hilo» is the thread at work now (L10: «Cambios»
      // follows it); without threads, the chat's own folder.
      final here = workActive(threads);
      final changes = widget.changes;
      final view = KeyedSubtree(
        key: _changesKey,
        child: GitCambiosView(
          connectionId: widget.connection.id,
          git: changes.gateway,
          snapshotConnection: changes.snapshotConnection,
          snapshotProfile: changes.snapshotProfile,
          hereId: here?.id ?? GitHubScreen.cambiosChatId,
          sources: [
            // The chat's folder: never made a repository while its threads
            // work elsewhere (L10). Its pull requests and issues are the
            // segments (m1474), not rows here.
            changes.cambiosSource(),
            for (final work in threads)
              _source(work, here: identical(work, here)),
          ],
        ),
      );
      if (!_tabs) {
        // With the plugin, one that did not answer or refused this
        // connection: the segments (of a forge remote read) say so, with
        // «Reintentar» where reading again may help. No plugin, or one
        // that does not read forges: «Cambios» alone, as with no remote
        // (m1474).
        final unreachable =
            _feed.state == WorkFeedState.hidden && !_feed.pluginMissing;
        if (!unreachable) return view;
        final why = _feed.hiddenWhy;
        final said =
            why == null || why.kind == ConsoleAgentsFailureKind.unreachable
            ? null
            : AgentsTexts.of(context).failure(why.kind);
        final retry =
            why == null ||
            why.transient ||
            why.kind == ConsoleAgentsFailureKind.insecurePath ||
            why.kind == ConsoleAgentsFailureKind.authRejected;
        return WorkForgeUnavailableTabs(
          changes: view,
          readRemote: widget.readRemote,
          folder: widget.folder,
          message: said,
          onRetry: retry ? () => unawaited(_feed.refresh()) : null,
          tab: _tab.index,
          onTab: (tab) => setState(() {
            _tab = _ChatTab.values[tab];
            if (_tab != _ChatTab.changes) _opened.add(_tab);
          }),
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _segments(),
          Expanded(
            child: IndexedStack(
              index: _tab.index,
              sizing: StackFit.expand,
              children: [
                view,
                for (final (tab, kind) in const [
                  (_ChatTab.prs, 'prs'),
                  (_ChatTab.issues, 'issues'),
                ])
                  if (_opened.contains(tab))
                    _forgeTab(kind)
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

/// [work]'s copy as a source of the one «Cambios» (m1472): its branch as
/// the thread says it, its agent's name in «Todos los hilos» (never the
/// thread's title: internal names stay off the screen); a copy on another
/// computer read through the plugin's `work.git`.
GitCambiosSource workCambiosSource(
  WorkFeed feed,
  Work work, {
  required bool readOnly,
  VoidCallback? onAsk,
  List<GitRepoSection> sections = const [],
}) => GitCambiosSource(
  id: work.id,
  repoPath: work.gitPath,
  thread: true,
  label: workAgentKey(work).startsWith('thread:')
      ? work.projectName
      : feed.agentLabel(workAgentKey(work)),
  branch: work.worktree?.branch,
  committed: !work.host.isSsh,
  onAsk: readOnly ? null : onAsk,
  sections: sections,
  createRepo: !readOnly && !work.host.isSsh,
  statusKey: workCopyStatusKey(work),
  gateway: work.host.isSsh
      ? GitRemoteCopy(
          (op, {file, message, scope}) => feed.run(
            (client) => client.workGit(
              work.id,
              WorkGitOp.values.byName(op),
              file: file,
              message: message,
              scope: scope,
            ),
          ),
          branch: work.worktree?.branch,
          writes: false,
        )
      : null,
);

class WorkChangesPanel extends StatefulWidget {
  const WorkChangesPanel({
    required this.connection,
    required this.feed,
    this.chatFolder,
    this.sessions = const {},
    this.chatChanges,
    this.only,
    required this.copy,
    this.readOnly = false,
    this.saves = false,
    super.key,
  });

  /// A thread's own «Cambios» tab (owner, 30 Nov): its copy keeps
  /// «Guardar» ([copy] offers it), so no line says the agent saves.
  final bool saves;

  /// Draws a thread's copy (with the chat's own Git client, when it has
  /// one).
  final WorkCopyBuilder copy;

  final SavedConnection connection;
  final WorkFeed feed;

  /// The chat's own folder: the threads made in it bring their copies.
  final String? chatFolder;

  /// The chat's own sessions: the threads born in it bring theirs too,
  /// wherever they work ([workCopyIn]).
  final Set<String> sessions;

  /// The chat's own repository, as the chat draws it (its Git panel).
  final Widget? chatChanges;

  /// A thread's ⋯: only that thread's copy, no filter.
  final String? only;

  final bool readOnly;

  @override
  State<WorkChangesPanel> createState() => _WorkChangesPanelState();
}

class _WorkChangesPanelState extends State<WorkChangesPanel> {
  /// The agent chosen in the filter ([_agentKey]); '' is the whole chat.
  String _chosen = '';

  /// The threads with a copy of their own in the chat's folder (or the
  /// one of [WorkChangesPanel.only]).
  List<Work> _threads() {
    final only = widget.only;
    // An undone thread's copy is gone: never open a folder that is not
    // there any more.
    if (only != null) {
      final work = widget.feed.work(only);
      return work == null || work.state == WorkState.undone ? const [] : [work];
    }
    final folder = widget.chatFolder;
    if (folder == null) return const [];
    return [
      for (final work in widget.feed.works)
        if (workCopyIn(work, folder, sessions: widget.sessions)) work,
    ];
  }

  Widget _copyOf(Work work) => widget.copy(
    work,
    readOnly: widget.readOnly || widget.connection.readOnly,
  );

  String _agentKey(Work work) => workAgentKey(work);

  String _agentLabel(String key, List<Work> threads) {
    if (!key.startsWith('thread:')) return widget.feed.agentLabel(key);
    final work = threads.firstWhere((w) => _agentKey(w) == key);
    return work.title.isEmpty ? work.projectName : work.title;
  }

  /// The copies of one agent's threads. With more than one, each under
  /// its thread's name, sharing the height.
  Widget _copiesOf(List<Work> works) {
    if (works.length == 1) return _withNote(_copyOf(works.single));
    final colors = Theme.of(context).hermes;
    return _withNote(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final work in works)
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      HermesSpace.x4,
                      HermesSpace.x2,
                      HermesSpace.x4,
                      0,
                    ),
                    child: Text(
                      work.title.isEmpty ? work.projectName : work.title,
                      key: ValueKey('work-changes-copy-title-${work.id}'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: HermesType.support.copyWith(
                        color: colors.textSecondary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Expanded(child: _copyOf(work)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// A thread's copy with the line that says the agent saves (v31-c4).
  Widget _withNote(Widget copy) => widget.saves
      ? copy
      : Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: copy),
            const GitAgentSavesNote(),
          ],
        );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.feed,
    builder: (context, _) {
      final s = Strings.of(context);
      final threads = _threads();
      final chat = widget.chatChanges;
      if (widget.only != null) {
        if (threads.isEmpty) return _noRepo(s);
        if (!widget.saves) return _copiesOf(threads);
        // The thread's own tab: what its reviewer said over its copy, as
        // its own view showed it (moved here with G1, carril cambios r2).
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                HermesSpace.x3,
                HermesSpace.x2,
                HermesSpace.x3,
                0,
              ),
              child: WorkReviewCard(work: threads.first, feed: widget.feed),
            ),
            Expanded(child: _copiesOf(threads)),
          ],
        );
      }
      if (chat == null && threads.isEmpty) return _noRepo(s);
      final agents = <String>[
        ...{for (final work in threads) _agentKey(work)},
      ];
      // Without the chat's own repository, the agent of the thread that
      // works now (L10: «Cambios» follows it).
      final chosen = agents.contains(_chosen)
          ? _chosen
          : chat != null || agents.isEmpty
          ? ''
          : _agentKey(workActive(threads)!);
      final shown = chosen.isEmpty
          ? null
          : [
              for (final work in threads)
                if (_agentKey(work) == chosen) work,
            ];
      // The chat's own repository stays mounted (its scroll, what it
      // read) while an agent's copies are shown over it, and when the
      // first thread of the folder appears.
      final Widget body = chat == null
          ? _copiesOf(shown!)
          : Stack(
              fit: StackFit.expand,
              children: [
                Offstage(offstage: shown != null, child: chat),
                ?(shown == null ? null : _copiesOf(shown)),
              ],
            );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (threads.isNotEmpty)
            Padding(
              key: const ValueKey('work-changes-chips'),
              padding: const EdgeInsets.fromLTRB(
                HermesSpace.x3,
                HermesSpace.x2,
                HermesSpace.x3,
                HermesSpace.x1,
              ),
              child: WorkChips<String>(
                chips: [
                  if (chat != null)
                    WorkChip(
                      key: const ValueKey('work-changes-chip-'),
                      value: '',
                      label: s.cmbWholeChat,
                    ),
                  for (final agent in agents)
                    WorkChip(
                      key: ValueKey('work-changes-chip-$agent'),
                      value: agent,
                      label: _agentLabel(agent, threads),
                      // v31-c2: the agent's mark in its chip.
                      avatar: agent.startsWith('thread:')
                          ? null
                          : workCopyMark(
                              widget.feed,
                              threads.firstWhere((w) => _agentKey(w) == agent),
                              size: 16,
                            ),
                    ),
                ],
                selected: chosen,
                onSelected: (agent) => setState(() => _chosen = agent),
              ),
            ),
          Expanded(child: body),
        ],
      );
    },
  );

  Widget _noRepo(Strings s) => Center(
    key: const ValueKey('work-changes-no-repo'),
    child: WorkEmpty(
      icon: HIcons.folder_off_outlined,
      title: s.cmbNoGit,
      body: s.cmbNoGitBody,
    ),
  );
}

/// What the chat's «Cambios» keeps of its folder's forge.
final class _KeptHead {
  const _KeptHead({
    required this.remote,
    required this.source,
    required this.prs,
    required this.issues,
    required this.morePrs,
    required this.moreIssues,
  });

  final WorkForgeRemote? remote;
  final String source;
  final int? prs;
  final int? issues;
  final bool morePrs;
  final bool moreIssues;
}

/// Null is what a folder with no forge (or signed out) leaves: nothing is
/// painted from it.
const _keptHeadKind = ScreenSnapshotKind<_KeptHead?>(
  'forge_head',
  encode: _encodeHead,
  decode: _decodeHead,
  maxBytes: 4 * 1024,
);

Object? _encodeHead(_KeptHead? head) => head == null
    ? null
    : {
        'remote': switch (head.remote) {
          null => null,
          final remote => {
            'source': remote.source,
            'repo': remote.repo,
            'host': remote.host,
          },
        },
        'source': head.source,
        'prs': head.prs,
        'issues': head.issues,
        'morePrs': head.morePrs,
        'moreIssues': head.moreIssues,
      };

_KeptHead? _decodeHead(Object? json) {
  if (json is! Map || json['source'] is! String) return null;
  final remote = json['remote'];
  int? count(Object? value) => value is int && value >= 0 ? value : null;
  return _KeptHead(
    remote:
        remote is Map &&
            remote['source'] is String &&
            remote['repo'] is String &&
            remote['host'] is String
        ? (
            source: remote['source'] as String,
            repo: remote['repo'] as String,
            host: remote['host'] as String,
          )
        : null,
    source: json['source'] as String,
    prs: count(json['prs']),
    issues: count(json['issues']),
    morePrs: json['morePrs'] == true,
    moreIssues: json['moreIssues'] == true,
  );
}
