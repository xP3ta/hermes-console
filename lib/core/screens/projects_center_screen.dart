import '../services/screen_read_timing.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable, setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_localizations.dart';
import '../../main.dart' show HermesAppState;
import '../models/desktop_control_center.dart';
import '../navigation/chat_route.dart';
import '../design/modal.dart' show HermesAction, showHermesMenu;
import '../services/active_profile_scope.dart';
import '../services/connection_manager.dart';
import '../services/desktop_control_gateway.dart';
import '../services/global_activity_aggregate.dart';
import '../services/tui_gateway_client.dart' show HermesDesktopGateway;
import '../services/screen_snapshots.dart';
import '../services/new_session_factory.dart';
import '../theme/app_theme.dart';
import '../utils/byte_bounded_lru_cache.dart';
import '../utils/short_server_path.dart';
import '../utils/server_path.dart';
import '../widgets/adaptive_list_detail.dart';
import '../shell/gesture_dock_state.dart' show GestureDockTab;
import '../widgets/general_dock_shell.dart';
import '../widgets/dock_scroll_clearance.dart';
import '../widgets/hermes_app_bar.dart';
import '../widgets/hermes_notice.dart';
import '../widgets/hermes_premium_ui.dart'
    show HermesSearchField, showHermesFloatingSurface;
import '../widgets/hermes_ui.dart' show HermesSoftLight;
import '../widgets/projects/project_actions.dart';
import '../widgets/projects/project_create_sheet.dart';
import '../widgets/projects/project_files_browser.dart';
import '../widgets/projects/project_folder_widgets.dart';
import '../widgets/projects/project_new_thread_sheet.dart';
import '../widgets/projects/projects_all_bots.dart';
import '../widgets/session_status_tone.dart';
import 'chat_screen.dart';
import '../widgets/console_loader.dart';
import '../design/tokens.dart'
    show HermesChrome, HermesRadius, HermesSpace, HermesType;

/// What a project surface asks to open: an existing conversation, or a new
/// chat anchored to a server folder (null workspace = no folder, the Home
/// bucket's "+").
final class ProjectChatRequest {
  final ProjectSessionPreview? existing;
  final String? workspace;

  /// The profile owner of the surface that asked (review P2): a project
  /// opened under profile A opens its chats under A even after the active
  /// profile changed. Null until the screen stamps it.
  final String? profile;

  /// Offer the bot choice before starting (a worktree just created: "start a
  /// thread here with the bot"), even outside the all-bots scope.
  final bool pickBot;

  const ProjectChatRequest.existing(ProjectSessionPreview session, {this.profile})
    : existing = session,
      workspace = null,
      pickBot = false;

  const ProjectChatRequest.newChat(
    this.workspace, {
    this.profile,
    this.pickBot = false,
  }) : existing = null;

  bool get isNewChat => existing == null;

  /// This request under [owner] unless it already names a profile.
  ProjectChatRequest inProfile(String owner) {
    if (profile != null) return this;
    final session = existing;
    if (session != null) {
      // A thread names its own bot (all-bots scope); the server stamps it.
      final own = session.profile.trim();
      return ProjectChatRequest.existing(
        session,
        profile: own.isEmpty ? owner : own,
      );
    }
    return ProjectChatRequest.newChat(workspace, profile: owner);
  }
}

typedef ProjectChatLauncher =
    void Function(BuildContext context, ProjectChatRequest request);

/// Opens a folder picker on the Hermes host at [startPath]; null = cancel.
typedef ServerFolderPickerLauncher =
    Future<String?> Function(BuildContext context, String? startPath);

/// Mobile projection of Hermes Desktop's Projects sidebar.
///
/// The phone never scans host paths or invents project membership: the list
/// and grouping come from `projects.tree` / `projects.project_sessions`, and
/// every write uses the same RPC or Dashboard route Desktop uses. Writes are
/// offered only when the gateway exposes them; otherwise they are shown
/// disabled with the reason.
class ProjectsCenterScreen extends StatefulWidget {
  final SavedConnection connection;
  final ConnectionManager connectionManager;
  final HermesDesktopControlGateway gateway;
  final Future<void> Function()? disposeGateway;

  /// Replaces chat navigation in widget tests.
  @visibleForTesting
  final ProjectChatLauncher? chatLauncher;

  /// Replaces the system file picker for project uploads in widget tests.
  @visibleForTesting
  final ProjectUploadPicker? projectUploadPicker;

  /// Replaces the server folder picker in widget tests.
  @visibleForTesting
  final ServerFolderPickerLauncher? folderPicker;

  /// The bots of this Hermes, offered when a new worktree starts a thread
  /// («Empezar hilo aquí con…»). The list itself is the active profile's
  /// only (v57): nothing else is read from this source. Null builds the live
  /// source when the gateway has a socket (the real client); a gateway
  /// without one (tests, legacy fakes) simply offers no bot choice.
  final ProjectsAllBotsSource? allBotsSource;

  /// No longer painted: v57 took the «Agentes del servidor» row out of
  /// Projects. Kept so the caller that still passes it
  /// (`projects_center_with_agents.dart`, another lane) keeps compiling.
  final Widget? serverAgentsSection;

  /// Slot of lane A: ACP threads of one project, after its own threads.
  final List<Widget> Function(BuildContext context, ProjectNode project)?
  projectAgentThreads;

  /// Replaces the app's activity aggregate (the green «working» dot) in
  /// widget tests.
  @visibleForTesting
  final GlobalActivityAggregate? activityOverride;

  const ProjectsCenterScreen({
    required this.connection,
    required this.connectionManager,
    required this.gateway,
    this.disposeGateway,
    this.chatLauncher,
    this.projectUploadPicker,
    this.folderPicker,
    this.allBotsSource,
    this.serverAgentsSection,
    this.projectAgentThreads,
    this.activityOverride,
    super.key,
  });

  /// Conexiones con árbol de proyectos cacheado en memoria (proceso).
  @visibleForTesting
  static int get memoryCacheLengthForTesting =>
      _ProjectsCenterScreenState._memoryCache.length;

  @override
  State<ProjectsCenterScreen> createState() => _ProjectsCenterScreenState();
}

/// Shared write/capability state between the list and the entered project,
/// for ONE profile: every `projects.*` call made through it (reads of the
/// entered project included) goes to [pinned]'s profile. A detail, a menu or
/// a dialog keeps the context it was opened with, so a profile switch never
/// redirects its writes to the new profile (review B2).
class _ProjectWriteContext {
  final HermesDesktopControlGateway gateway;
  final SavedConnection connection;

  /// The gateway's projects pinned to the profile this context belongs to;
  /// null for a gateway without profile scoping (legacy fakes and servers).
  final HermesPinnedProjects? pinned;
  bool writesUnsupported = false;
  bool gitUnsupported = false;

  /// Server folder picker (set by the screen); null without one.
  Future<String?> Function(BuildContext context)? pickFolder;

  /// The profile owner this context belongs to (`default` included).
  final String profileOwner;

  _ProjectWriteContext(
    this.gateway,
    this.connection, {
    this.pinned,
    this.profileOwner = 'default',
  });

  HermesProjectManagementGateway? get management =>
      pinned ??
      (gateway is HermesProjectManagementGateway
          ? gateway as HermesProjectManagementGateway
          : null);

  HermesProjectCreationGateway? get creation =>
      pinned ??
      (gateway is HermesProjectCreationGateway
          ? gateway as HermesProjectCreationGateway
          : null);

  /// `projects.tree` of this context's profile.
  Future<ProjectTreeSnapshot> tree() =>
      pinned?.projectTree() ?? gateway.projectTree();

  /// `projects.project_sessions` of this context's profile.
  Future<ProjectNode?> sessions(String projectId) =>
      pinned?.projectSessions(projectId) ?? gateway.projectSessions(projectId);

  HermesProjectFilesGateway? get files => gateway is HermesProjectFilesGateway
      ? gateway as HermesProjectFilesGateway
      : null;

  HermesProjectFileWritesGateway? get fileWrites =>
      gateway is HermesProjectFileWritesGateway
      ? gateway as HermesProjectFileWritesGateway
      : null;

  /// Creating projects and adding folders (Desktop project dialog) needs
  /// `projects.create`/`projects.add_folder` and the server folder listing
  /// for the picker; read-only connections never get it.
  ProjectWriteBlock? get createBlock {
    final creation = this.creation;
    final files = this.files;
    if (creation == null ||
        files == null ||
        writesUnsupported ||
        creation.projectCreationKnownUnsupported ||
        files.projectFilesKnownUnsupported) {
      return ProjectWriteBlock.unsupportedServer;
    }
    if (connection.readOnly || !creation.projectWritesAllowed) {
      return ProjectWriteBlock.readOnly;
    }
    return null;
  }

  ProjectWriteBlock? get writeBlock {
    final management = this.management;
    if (management == null || writesUnsupported) {
      return ProjectWriteBlock.unsupportedServer;
    }
    if (connection.readOnly || !management.projectWritesAllowed) {
      return ProjectWriteBlock.readOnly;
    }
    return null;
  }

  ProjectGitBlock? get gitBlock {
    final management = this.management;
    if (management == null || gitUnsupported) {
      return ProjectGitBlock.unsupportedServer;
    }
    if (connection.readOnly || !management.projectWritesAllowed) {
      return ProjectGitBlock.readOnly;
    }
    return null;
  }
}

String projectFailureText(Object failure, Strings strings) {
  if (failure is DesktopControlFailure) {
    return switch (failure.kind) {
      DesktopControlFailureKind.unsupported =>
        strings.projectsCenterFailureUnsupported,
      DesktopControlFailureKind.forbidden =>
        strings.projectsCenterFailureForbidden,
      DesktopControlFailureKind.invalidResponse =>
        strings.projectsCenterFailureInvalidResponse,
      DesktopControlFailureKind.unavailable =>
        strings.projectsCenterFailureUnavailable,
      DesktopControlFailureKind.rejected => strings.pj1215ActionRejected,
    };
  }
  return strings.projectsCenterFailureUnknown;
}

bool _isUnsupported(Object error) =>
    error is DesktopControlFailure &&
    error.kind == DesktopControlFailureKind.unsupported;

void _defaultChatLauncher(
  BuildContext context,
  SavedConnection connection,
  ProjectChatRequest request,
) {
  final existing = request.existing;
  if (existing != null) {
    openChatFromHome<void>(
      context,
      builder: (_) => ChatScreen(
        connection: connection,
        session: Session(
          id: existing.id,
          title: existing.title,
          model: '',
          source: 'desktop',
          profile: existing.profile.trim().isNotEmpty
              ? existing.profile
              : request.profile,
          messageCount: existing.messageCount,
          isActive: false,
          preview: existing.preview,
          startedAt: existing.lastActive,
          updatedAt: existing.lastActive,
        ),
      ),
    );
    return;
  }
  final created = NewSessionFactory().create(
    title: Strings.of(context).drawerNewChat,
  );
  final owner = request.profile;
  final draft = owner == null ? created : created.copyWith(profile: owner);
  openChatFromHome<void>(
    context,
    builder: (_) => ChatScreen(
      connection: connection,
      session: draft,
      requestComposerFocus: true,
      newChatWorkspace: request.workspace,
    ),
  );
}

/// Auto projects hidden on this phone, per connection AND profile (review
/// P1): an auto project's id is its folder path, the same in every profile,
/// so one shared list hid a folder in every profile at once. The default
/// profile keeps the original key (what was hidden before stays hidden).
String _hiddenKey(String connectionId, String profileOwner) =>
    profileOwner == 'default'
    ? 'pj1215.hiddenAutoProjects.$connectionId'
    : 'pj1215.hiddenAutoProjects.$connectionId.profile.$profileOwner';

class _ProjectsCenterScreenState extends State<ProjectsCenterScreen> {
  static const int _cacheLimit = 8;
  // Nombres/rutas de proyectos de una autoridad concreta: se vacía con los
  // cambios de autoridad igual que las cachés de render del chat.
  static final Map<String, ProjectTreeSnapshot> _memoryCache =
      _createMemoryCache();

  static Map<String, ProjectTreeSnapshot> _createMemoryCache() {
    final cache = <String, ProjectTreeSnapshot>{};
    PrivateRenderCaches.register(cache.clear);
    return cache;
  }

  ProjectTreeSnapshot? _snapshot;

  /// [_snapshot] came from the phone ([ScreenSnapshots]) and no read of
  /// this opening has confirmed it yet.
  bool _snapshotFromKept = false;
  Object? _failure;
  bool _loading = true;
  bool _showHidden = false;
  late _ProjectWriteContext _writes;
  Set<String> _hidden = {};

  /// The profile whose projects this screen shows: the active one. Hermes
  /// keeps one projects.db per profile (`projects.*` are `profile_scoped`).
  late ActiveProfileScope _profileScope;

  /// Bumped by every load; only the newest one may paint. Also the
  /// generation of `projects.changed` re-reads (Desktop's
  /// `projectTreeRefreshGeneration`): a slow older answer never overwrites a
  /// newer one.
  int _loadEpoch = 0;

  // ── Bots (carril P) ────────────────────────────────────────────────────
  // v57: the list is the active profile's only, as 1.4.4 was; the roster is
  // read just to offer the bot when a new worktree starts a thread.
  ProjectsAllBotsSource? _allSource;
  List<ProjectBot> _bots = const [];
  bool _botsLoaded = false;
  bool _botsLoading = false;

  /// Projects of the active profile of one connection.
  String get _cacheKey => '${widget.connection.id}|${_profileScope.owner}';

  ProjectsAllBotsSource? _makeAllSource() =>
      widget.allBotsSource ??
      (widget.gateway is HermesDesktopGateway
          ? ProjectsAllBotsSource.live(widget.connection, widget.gateway)
          : null);

  void _bindBots() {
    _allSource = _makeAllSource();
    _botsLoaded = false;
    _bots = const [];
  }

  Future<void> _loadBots() async {
    final source = _allSource;
    if (source == null || _botsLoading) return;
    _botsLoading = true;
    try {
      final bots = await source.bots();
      if (!mounted || source != _allSource) return;
      setState(() {
        _bots = List.unmodifiable(bots);
        _botsLoaded = true;
      });
    } catch (_) {
      // No roster: a new worktree just starts with the active bot. Tried
      // again on the next read.
    } finally {
      _botsLoading = false;
    }
  }

  // ── Working chats (the green dot) ──────────────────────────────────────
  /// The same aggregate Conversations reads its live rows from.
  GlobalActivityAggregate? _activity;

  /// The chats of this connection working now ([_workingKey]). The aggregate
  /// notifies on every event of a turn in progress; the list and an open
  /// folder repaint only when this set changes.
  final ValueNotifier<Set<String>> _workingIds = ValueNotifier(const {});

  Set<String> _readWorkingIds() {
    final activity = _activity;
    if (activity == null) return const {};
    return {
      for (final entry in activity.activities)
        if (entry.scope.connectionId == widget.connection.id &&
            activity.isActive(
              entry.scope.connectionId,
              entry.scope.profile,
              entry.scope.durableSessionId,
            ))
          _workingKey(entry.scope.profile, entry.scope.durableSessionId),
    };
  }

  void _onActivity() {
    final ids = _readWorkingIds();
    if (!mounted || setEquals(ids, _workingIds.value)) return;
    _workingIds.value = ids;
    setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final activity =
        widget.activityOverride ??
        context.findAncestorStateOfType<HermesAppState>()?.activeChats
            .globalActivity;
    if (identical(activity, _activity)) return;
    _activity?.removeListener(_onActivity);
    _activity = activity?..addListener(_onActivity);
    _workingIds.value = _readWorkingIds();
  }

  _WorkingChats _working(_ProjectWriteContext writes) =>
      _WorkingChats(_workingIds, writes.profileOwner);

  @override
  void initState() {
    super.initState();
    // `[lecturas]`: every way in (menu, Home cards, dock, notifications,
    // a restored tab) starts this screen's load; the menu's mark is reused.
    ScreenReadTiming.opened('projects', owner: this);
    _bindProfile();
    _bindBots();
    _writes = _newWriteContext();
    _showLastTree();
    _hidden = _readHidden();
    unawaited(_load());
  }

  /// What this profile showed last: this process's tree, or else the one
  /// kept on the phone (after a relaunch too), at once when this process
  /// already holds it, else as soon as the phone gives it while nothing
  /// else is shown. The read refreshes it behind (the owner, 8 dic: «abrir todo
  /// al toque»).
  void _showLastTree() {
    _snapshot = _memoryCache[_cacheKey];
    _snapshotFromKept = false;
    if (_snapshot != null) return;
    final owner = _profileScope.owner;
    final kept = ScreenSnapshots.peek(_keptTree, widget.connection, owner);
    if (kept != null) {
      _snapshot = kept;
      _snapshotFromKept = true;
      return;
    }
    final epoch = _loadEpoch;
    final ticket = _profileScope.capture();
    unawaited(
      ScreenSnapshots.load(_keptTree, widget.connection, owner).then((kept) {
        if (kept == null ||
            !mounted ||
            !ticket.isCurrent ||
            _snapshot != null ||
            !_loading ||
            _loadEpoch > epoch + 1) {
          return;
        }
        setState(() {
          _snapshot = kept;
          _snapshotFromKept = true;
        });
      }),
    );
  }

  void _bindProfile() {
    _profileScope = ActiveProfileScope.of(
      widget.connectionManager,
      widget.connection.id,
    )..addListener(_onProfileChanged);
  }

  void _onProfileChanged() {
    if (!mounted) return;
    // A new context for the new profile; whatever was opened under the
    // previous one keeps its own (and writes there).
    _writes = _newWriteContext(from: _writes);
    setState(() {
      // Never another profile's projects, not even while the read runs.
      _showLastTree();
      _failure = null;
      _hidden = _readHidden();
    });
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant ProjectsCenterScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.connectionManager != widget.connectionManager ||
        oldWidget.connection.id != widget.connection.id) {
      _profileScope.removeListener(_onProfileChanged);
      _bindProfile();
    }
    if (oldWidget.gateway != widget.gateway ||
        oldWidget.connection.id != widget.connection.id ||
        oldWidget.allBotsSource != widget.allBotsSource) {
      _bindBots();
      _writes = _newWriteContext();
      _showLastTree();
      _failure = null;
      _hidden = _readHidden();
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _profileScope.removeListener(_onProfileChanged);
    _activity?.removeListener(_onActivity);
    _workingIds.dispose();
    _search.dispose();
    final close = widget.disposeGateway;
    if (close != null) unawaited(close());
    super.dispose();
  }

  /// Every `projects.*` call, reads and writes, goes to the active profile
  /// (explicit, `default` included: without it the server would answer for
  /// its launch profile). [from] carries what this connection already
  /// proved (unsupported writes or git) over a profile switch.
  _ProjectWriteContext _newWriteContext({_ProjectWriteContext? from}) {
    final gateway = widget.gateway;
    return _ProjectWriteContext(
        gateway,
        widget.connection,
        pinned: gateway is HermesProjectProfileScope
            ? (gateway as HermesProjectProfileScope).pinProjectProfile(
                _profileScope.owner,
              )
            : null,
        profileOwner: _profileScope.owner,
      )
      ..pickFolder = _pickServerFolder
      ..writesUnsupported = from?.writesUnsupported ?? false
      ..gitUnsupported = from?.gitUnsupported ?? false;
  }

  /// Desktop `pickProjectFolder`: the remote picker seeded at the server's
  /// default folder (`/api/fs/default-cwd`).
  Future<String?> _pickServerFolder(BuildContext context) async {
    final files = _writes.files;
    if (files == null) return null;
    final start = await _writes.creation?.projectDefaultFolder();
    if (!context.mounted) return null;
    final override = widget.folderPicker;
    if (override != null) return override(context, start);
    final strings = Strings.of(context);
    return showServerFolderPicker(
      context,
      files: files,
      writes: _writes.fileWrites,
      readOnlyConnection: widget.connection.readOnly,
      startPath: start,
      failureText: (error) => projectFailureText(error, strings),
    );
  }

  /// Owner of [folder] on a fresh tree (Desktop refreshes first so a repo
  /// cloned since the last scan enters its project instead of duplicating).
  Future<ProjectNode?> _ownerOf(String folder) async {
    await _load();
    return projectOwningFolder(_snapshot?.projects ?? const [], folder);
  }

  /// Opens the project [id] from the latest tree, if it is there.
  Future<void> _enter(String id) async {
    for (final project in _snapshot?.projects ?? const <ProjectNode>[]) {
      if (project.id == id) {
        await _openProject(project);
        return;
      }
    }
  }

  void _toast(String text) => HermesNotice.of(context).showSnackBar(
    SnackBar(content: Text(text), duration: const Duration(seconds: 3)),
  );

  Future<void> _createProject() async {
    final creation = _writes.creation;
    if (creation == null || _writes.createBlock != null) return;
    final strings = Strings.of(context);
    final outcome = await showProjectCreateSheet(
      context,
      creation: creation,
      pickFolder: () => _pickServerFolder(context),
      ownerOf: _ownerOf,
      failureText: (error) => projectFailureText(error, strings),
      ideaWriter: _writes.fileWrites,
      ideaFolderReader: _writes.files,
    );
    if (!mounted || outcome == null) return;
    switch (outcome) {
      case ProjectOpenExistingOutcome(:final project):
        await _enter(project.id);
      case ProjectCreatedOutcome(:final project, :final ideaNotWritten):
        switch (ideaNotWritten) {
          case ProjectIdeaNotWritten.exists:
            _toast(strings.pc1215IdeaExists);
          case ProjectIdeaNotWritten.unverified:
            _toast(strings.pc1215IdeaUnverified);
          case null:
            break;
        }
        await _load();
        if (!mounted) return;
        await _enter(project.id);
    }
  }

  /// Desktop "Open folder…": a folder covered by a project enters it, any
  /// other becomes a project named after it; either way a new chat starts
  /// in the folder.
  Future<void> _openFolder() async {
    final creation = _writes.creation;
    if (creation == null || _writes.createBlock != null) return;
    final strings = Strings.of(context);
    final picked = await _pickServerFolder(context);
    if (!mounted || picked == null) return;
    final target = normalizeServerFolder(picked);
    if (!isAbsoluteServerPath(target)) return;
    final existing = await _ownerOf(target);
    if (!mounted) return;
    if (existing != null) {
      unawaited(_enter(existing.id));
    } else {
      try {
        final created = await creation.createProjectFromFolders(
          name: projectFolderBaseName(target),
          folders: [target],
          primaryPath: target,
        );
        await _load();
        if (!mounted) return;
        unawaited(_enter(created.id));
      } catch (error) {
        if (!mounted) return;
        if (_isUnsupported(error)) {
          setState(() => _writes.writesUnsupported = true);
        }
        _toast(strings.pc1215OpenFolderFailed);
      }
    }
    if (!mounted) return;
    _launch(context, ProjectChatRequest.newChat(target));
  }

  Future<void> _openAddMenu() async {
    final strings = Strings.of(context);
    final action = await showHermesMenu<String>(
      context: context,
      anchorKey: _addAnchor,
      surfaceKey: const ValueKey('pc1215-add-menu'),
      actions: [
        HermesAction(
          key: const ValueKey('pc1215-add-create'),
          value: 'create',
          icon: HIcons.create_new_folder_outlined,
          label: strings.pc1215NewProject,
        ),
        HermesAction(
          key: const ValueKey('pc1215-add-open-folder'),
          value: 'open',
          icon: HIcons.folder_open_outlined,
          label: strings.pc1215OpenFolder,
        ),
      ],
    );
    if (!mounted) return;
    switch (action) {
      case 'create':
        await _createProject();
      case 'open':
        await _openFolder();
    }
  }

  /// Manual refresh: like Desktop on a remote backend, ask the host to scan
  /// its discovery roots first so repositories without chats show up.
  Future<void> _refresh() async {
    final creation = _writes.creation;
    if (creation != null && _writes.createBlock == null) {
      await creation.scanProjectRepos();
      if (!mounted) return;
    }
    await _load();
  }

  final GlobalKey _addAnchor = GlobalKey();

  Set<String> _readHidden() =>
      (widget.connectionManager.prefs.getStringList(
                _hiddenKey(widget.connection.id, _profileScope.owner),
              ) ??
              const <String>[])
          .toSet();

  Future<void> _writeHidden(Set<String> hidden) async {
    setState(() => _hidden = hidden);
    await widget.connectionManager.prefs.setStringList(
      _hiddenKey(widget.connection.id, _profileScope.owner),
      hidden.toList()..sort(),
    );
  }

  Future<void> _load() async {
    final epoch = ++_loadEpoch;
    final ticket = _profileScope.capture();
    final writes = _writes;
    // A read for a profile that is no longer active (or overtaken by a newer
    // read) never paints: its rows belong to another projects.db.
    bool current() => mounted && epoch == _loadEpoch && ticket.isCurrent;
    if (mounted) {
      setState(() {
        _loading = true;
        _failure = null;
      });
    }
    try {
      if (_allSource != null && !_botsLoaded) unawaited(_loadBots());
      final snapshot = await writes.tree();
      if (!current()) return;
      final key = _cacheKey;
      _memoryCache.remove(key);
      _memoryCache[key] = snapshot;
      while (_memoryCache.length > _cacheLimit) {
        _memoryCache.remove(_memoryCache.keys.first);
      }
      // The next opening, after a relaunch too, paints it at once.
      ScreenSnapshots.save(
        _keptTree,
        widget.connection,
        writes.profileOwner,
        snapshot,
      );
      setState(() {
        _snapshot = snapshot;
        _snapshotFromKept = false;
      });
    } catch (error) {
      if (!current()) return;
      setState(() {
        // A tree kept on the phone is no proof the server answers: a
        // failed first read shows its failure as before. A tree this
        // process read stays, with its stale-view line.
        if (_snapshotFromKept) {
          _snapshot = null;
          _snapshotFromKept = false;
        }
        _failure = error;
      });
    } finally {
      if (current()) setState(() => _loading = false);
    }
  }

  /// [writes] is the context the surface was opened with (review B2); a new
  /// chat is started with the bot the user picks when a worktree was just
  /// made, else with that context's bot.
  void _launch(
    BuildContext context,
    ProjectChatRequest request, [
    _ProjectWriteContext? writes,
  ]) {
    // From the screen's own context: on a tablet the project may sit in the
    // detail pane, but a chat still opens on the app navigator exactly as it
    // does on a phone.
    final host = mounted ? this.context : context;
    final owner = (writes ?? _writes).profileOwner;
    if (request.isNewChat &&
        request.profile == null &&
        request.pickBot &&
        _bots.length > 1) {
      unawaited(_launchPickingBot(host, request, owner, writes));
      return;
    }
    request = request.inProfile(owner);
    final launcher = widget.chatLauncher;
    if (launcher != null) {
      launcher(host, request);
    } else {
      _defaultChatLauncher(host, widget.connection, request);
    }
  }

  Future<void> _launchPickingBot(
    BuildContext host,
    ProjectChatRequest request,
    String owner,
    _ProjectWriteContext? writes,
  ) async {
    final workspace = request.workspace?.trim() ?? '';
    final bot = await showProjectNewThreadSheet(
      host,
      folderLabel: workspace.isEmpty
          ? Strings.of(host).pb1215OtherChats
          : projectFolderBaseName(workspace),
      bots: _bots,
      preselected: owner,
    );
    if (bot == null || !mounted) return;
    _launch(
      context,
      ProjectChatRequest.newChat(request.workspace, profile: bot),
      writes,
    );
  }

  final GlobalKey<AdaptiveListDetailState> _panes =
      GlobalKey<AdaptiveListDetailState>(debugLabel: 'projects-panes');

  /// The project open in the tablet pane (single source of truth for the
  /// selection; rotation keeps it because the pane's navigator moves).
  String? _paneProjectId;

  Future<void> _openProject(ProjectNode project) async {
    // A kept tree is no proof the project is still there as shown: its
    // detail (menu, new chat) waits for the read.
    if (_snapshotFromKept) return;
    final panes = _panes.currentState;
    final inPane = panes != null && panes.active;
    if (inPane && _paneProjectId == project.id && panes.hasDetail) return;
    // Captured now: the route's builder runs again on every rebuild, and
    // must not pick up the context of a profile selected later (review B2).
    final writes = _writes;
    final working = _working(writes);
    final route = MaterialPageRoute<void>(
      settings: RouteSettings(name: 'project-pane:${project.id}'),
      builder: (_) => _ProjectDetailScreen(
        project: project,
        connection: widget.connection,
        gateway: widget.gateway,
        writes: writes,
        isActive: () => _snapshot?.activeId == project.id,
        // Its chats open under the profile it was opened with (review P2).
        launch: (context, request) => _launch(context, request, writes),
        working: working,
        agentThreads: widget.projectAgentThreads,
        onChanged: _load,
        onHide: (id) => _writeHidden({..._hidden, id}),
        uploadPicker: widget.projectUploadPicker,
      ),
    );
    if (inPane) {
      _paneProjectId = project.id;
      await panes.show<void>(route);
      if (_paneProjectId == project.id) _paneProjectId = null;
    } else {
      await Navigator.of(context).push<void>(route);
    }
    if (mounted) setState(() {});
  }

  /// The window became phone-sized with a project open in the pane: continue
  /// with the phone flow instead of dropping back to the list.
  void _reopenPaneProjectFullScreen() {
    final id = _paneProjectId;
    _paneProjectId = null;
    if (id == null || !mounted) return;
    unawaited(_enter(id));
  }

  Future<void> _menu(ProjectNode project) async {
    // A kept tree is no proof the project is still there as shown.
    if (_snapshotFromKept) return;
    final writes = _writes;
    await _runProjectMenu(
      context,
      project: project,
      repositories: project.repositories,
      writes: writes,
      isActive: _snapshot?.activeId == project.id,
      launch: (context, request) => _launch(context, request, writes),
      reload: _load,
      hide: (id) => _writeHidden({..._hidden, id}),
      onRemoved: () {},
    );
    if (mounted) setState(() {});
  }

  void _showExplainer() {
    showHermesFloatingSurface<void>(
      context: context,
      builder: (sheetContext) => const _ProjectsExplainer(),
    );
  }

  final TextEditingController _search = TextEditingController();
  String _query = '';

  String _projectTitle(Strings strings, ProjectNode project) =>
      project.noProject
      ? strings.pb1215OtherChats
      : project.label.isEmpty
      ? strings.projectsCenterUnnamedProject
      : project.label;

  /// The grey line of a folder (v57): its latest chat and when; a folder
  /// without chats says so. The count sits on the right, not here.
  String _projectSummary(Strings strings, ProjectNode project) {
    if (project.sessionCount <= 0) return strings.pb1215ChatCount(0);
    final latest = _latestChat(project);
    final line = [
      if (latest != null) _chatTitle(strings, latest),
      projectAgo(strings, project.lastActive),
    ].where((part) => part.isNotEmpty).join(' · ');
    return line.isEmpty ? strings.pb1215ChatCount(project.sessionCount) : line;
  }

  Widget _folderRow(
    Strings strings,
    ProjectNode project,
    _WorkingChats working,
  ) => _FolderCard(
    rowKey: ValueKey('pj1215-card-${project.id}'),
    title: _projectTitle(strings, project),
    summary: _projectSummary(strings, project),
    count: project.sessionCount,
    working: working.folder(project),
    dimmed: _hidden.contains(project.id),
    glyph: _ProjectFolderIcon(project: project),
    onTap: () => _openProject(project),
    onOptions: project.noProject ? null : () => _menu(project),
  );

  bool _matches(Strings strings, ProjectNode project, String query) =>
      projectSearchFold(_projectTitle(strings, project)).contains(query) ||
      projectSearchFold(projectRootPath(project)).contains(query);

  bool _chatMatches(ProjectSessionPreview session, String query) =>
      projectSearchFold(session.title).contains(query) ||
      projectSearchFold(session.preview).contains(query);

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final strings = Strings.of(context);
    final snapshot = _snapshot;
    final all = snapshot?.projects ?? const <ProjectNode>[];
    final visible = <ProjectNode>[
      for (final project in all)
        if (!project.noProject &&
            (_showHidden || !_hidden.contains(project.id)))
          project,
      // Chats without a folder close the list, like a Files "Other" folder.
      for (final project in all)
        if (project.noProject && project.sessionCount > 0) project,
    ];
    final hiddenCount = all.where((p) => _hidden.contains(p.id)).length;
    final hasRealProjects = all.any((p) => !p.noProject);
    final createBlock = _writes.createBlock;
    final canCreate = createBlock == null;
    final query = projectSearchFold(_query.trim());
    final searching = query.isNotEmpty;
    final working = _working(_writes);

    final List<Widget> content;
    if (searching) {
      final projects = [
        for (final project in visible)
          if (_matches(strings, project, query)) project,
      ];
      final chats = [
        for (final project in visible)
          for (final session in project.previewSessions)
            if (_chatMatches(session, query)) (project, session),
      ];
      content = [
        if (projects.isNotEmpty) ...[
          _SectionLabel(strings.pb1215ProjectsSection),
          for (final project in projects)
            _folderRow(strings, project, working),
        ],
        if (chats.isNotEmpty) ...[
          _SectionLabel(strings.pb1215ChatsSection),
          for (final (project, session) in chats)
            _ChatCard(
              session: session,
              where: _projectTitle(strings, project),
              working: working.chat(session),
              onTap: () =>
                  _launch(context, ProjectChatRequest.existing(session)),
            ),
        ],
        if (projects.isEmpty && chats.isEmpty) _NoResults(query: _query.trim()),
      ];
    } else {
      content = [
        if (!hasRealProjects)
          ProjectEmptyState(
            stateKey: const ValueKey('pj1215-empty'),
            icon: HIcons.folder_open_rounded,
            title: strings.projectsCenterEmptyTitle,
            body: canCreate
                ? strings.pb1215EmptyBody
                : strings.pb1215EmptyBodyReadOnly,
            action: canCreate
                ? FilledButton.icon(
                    key: const ValueKey('pc1215-empty-create'),
                    onPressed: _createProject,
                    icon: const Icon(HIcons.create_new_folder_outlined),
                    label: Text(strings.pc1215NewProject),
                  )
                : null,
          ),
        for (final project in visible) ...[
          // «Otros chats» closes the list a little apart (v57).
          if (project.noProject && hasRealProjects)
            const SizedBox(height: HermesSpace.x2),
          _folderRow(strings, project, working),
        ],
        if (hiddenCount > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: const ValueKey('pj1215-toggle-hidden'),
                onPressed: () => setState(() => _showHidden = !_showHidden),
                child: Text(
                  _showHidden
                      ? strings.pj1215HideHidden
                      : strings.pj1215ShowHidden(hiddenCount),
                ),
              ),
            ),
          ),
      ];
    }

    return Scaffold(
      appBar: HermesAppBar(
        title: Text(strings.projectsCenterTitle),
        actions: [
          IconButton(
            key: const ValueKey('pj1215-help'),
            tooltip: strings.pj1215WhatIsThis,
            onPressed: _showExplainer,
            icon: const Icon(HIcons.help_outline_rounded),
          ),
          if (canCreate)
            IconButton(
              key: const ValueKey('pc1215-add'),
              tooltip: strings.pb1215NewProjectTooltip,
              onPressed: _openAddMenu,
              icon: KeyedSubtree(
                key: _addAnchor,
                child: const Icon(HIcons.add_rounded),
              ),
            ),
        ],
      ),
      body: GeneralDockShell(
        connection: widget.connection,
        connManager: widget.connectionManager,
        gestureTab: GestureDockTab.projects,
        // Tablets: the open project lives beside the list (expanded) or in
        // place of it (medium) instead of on a route of its own.
        paneLayout: true,
        bodyBuilder: (_, bottomClearance) => AdaptiveListDetail(
          key: _panes,
          placeholder: const _ProjectPanePlaceholder(),
          onCollapsedWithDetail: _reopenPaneProjectFullScreen,
          list: SafeArea(
            child: _loading && snapshot == null
                // Centred; with a large text size on a short window the
                // loading message scrolls instead of overflowing.
                ? LayoutBuilder(
                    builder: (context, constraints) => SingleChildScrollView(
                      primary: false,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: constraints.maxHeight,
                        ),
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(28),
                            child: ConsoleLoader.large(
                              label: strings.projectsCenterLoading,
                            ),
                          ),
                        ),
                      ),
                    ),
                  )
                : _failure != null && snapshot == null
                ? _CenterFailure(
                    message: projectFailureText(_failure!, strings),
                    onRetry: _load,
                  )
                : RefreshIndicator(
                    onRefresh: _refresh,
                    // Pull-to-refresh has no TalkBack gesture: the same
                    // refresh is a custom action on the list.
                    child: Semantics(
                      customSemanticsActions: {
                        CustomSemanticsAction(
                          label: strings.projectsCenterRefreshTooltip,
                        ): () =>
                            unawaited(_refresh()),
                      },
                      child: ListView(
                        clipBehavior: hermesUnderHeader,
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: EdgeInsets.fromLTRB(0, 4, 0, 28 + bottomClearance),
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                            child: HermesSearchField(
                              key: const ValueKey('pb1215-search'),
                              controller: _search,
                              hintText: strings.pb1215SearchHint,
                              clearTooltip: strings.pb1215SearchClear,
                              onChanged: (value) =>
                                  setState(() => _query = value),
                            ),
                          ),
                          if (_loading && snapshot != null)
                            const Padding(
                              padding: EdgeInsets.fromLTRB(16, 0, 16, 6),
                              child: LinearProgressIndicator(minHeight: 2),
                            ),
                          ...content,
                          if (_failure != null && snapshot != null)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                              child: Text(
                                strings.projectsCenterStaleView(
                                  projectFailureText(_failure!, strings),
                                ),
                                style: TextStyle(
                                  color: colors.warning,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

/// Runs the Desktop project menu for [project] and performs the chosen
/// action with the same RPCs Desktop uses. Shared by the list and the
/// entered project so both offer exactly the same actions.
Future<void> _runProjectMenu(
  BuildContext context, {
  required ProjectNode project,
  required List<ProjectRepositoryNode> repositories,
  required _ProjectWriteContext writes,
  required bool isActive,
  required void Function(BuildContext, ProjectChatRequest) launch,
  required Future<void> Function() reload,
  required Future<void> Function(String id) hide,
  required VoidCallback onRemoved,
}) async {
  final action = await showProjectMenu(
    context,
    project: project,
    isActive: isActive,
    writeBlock: writes.writeBlock,
    gitBlock: writes.gitBlock,
    addFolderBlock: writes.createBlock,
  );
  if (action == null || !context.mounted) return;
  await _performProjectAction(
    context,
    action,
    project: project,
    repositories: repositories,
    writes: writes,
    launch: launch,
    reload: reload,
    hide: hide,
    onRemoved: onRemoved,
  );
}

Future<void> _performProjectAction(
  BuildContext context,
  ProjectMenuAction action, {
  required ProjectNode project,
  required List<ProjectRepositoryNode> repositories,
  required _ProjectWriteContext writes,
  required void Function(BuildContext, ProjectChatRequest) launch,
  required Future<void> Function() reload,
  required Future<void> Function(String id) hide,
  required VoidCallback onRemoved,
}) async {
  final strings = Strings.of(context);
  final notice = HermesNotice.of(context);
  final root = projectRootPath(project);
  final label = project.label.isEmpty
      ? strings.projectsCenterUnnamedProject
      : project.label;
  void toast(String text) => notice.showSnackBar(
    SnackBar(content: Text(text), duration: const Duration(seconds: 3)),
  );
  void fail(Object error) {
    if (_isUnsupported(error)) {
      writes.writesUnsupported = true;
      toast(strings.pj1215NeedsNewerHermes);
      return;
    }
    toast(projectFailureText(error, strings));
  }

  void gitFail(Object error) {
    if (_isUnsupported(error)) {
      writes.gitUnsupported = true;
      toast(strings.pj1215WorktreeStaleBackend);
      return;
    }
    toast(projectFailureText(error, strings));
  }

  final management = writes.management;
  switch (action) {
    case ProjectMenuAction.newChat:
      launch(context, ProjectChatRequest.newChat(root.isEmpty ? null : root));
    case ProjectMenuAction.copyPath:
      if (root.isEmpty) return;
      await Clipboard.setData(ClipboardData(text: root));
      toast(strings.pj1215PathCopied);
    case ProjectMenuAction.hide:
      await hide(project.id);
      toast(strings.pj1215HiddenNotice(label));
      onRemoved();
    case ProjectMenuAction.rename:
      if (management == null) return;
      final name = await showProjectRenameDialog(context, current: label);
      if (name == null || name == label || !context.mounted) return;
      try {
        await management.updateProject(project.id, name: name);
        toast(strings.pj1215Renamed(name));
        await reload();
      } catch (error) {
        fail(error);
      }
    case ProjectMenuAction.appearance:
      if (management == null) return;
      final patch = await showProjectAppearanceSheet(context, project: project);
      if (patch == null || !context.mounted) return;
      try {
        if (isSavedProject(project)) {
          await management.updateProject(
            project.id,
            color: patch.color,
            icon: patch.icon,
          );
        } else {
          // Desktop adopts an auto repo as a saved project on its first
          // appearance change, carrying any look it already had.
          final color = patch.color ?? project.color;
          final icon = patch.icon ?? project.icon;
          await management.createProject(
            name: label,
            primaryPath: root,
            color: color.isEmpty ? null : color,
            icon: icon.isEmpty ? null : icon,
          );
        }
        await reload();
      } catch (error) {
        fail(error);
      }
    case ProjectMenuAction.addFolder:
      final creation = writes.creation;
      final pick = writes.pickFolder;
      if (creation == null || pick == null) return;
      final folder = await pick(context);
      if (folder == null || !context.mounted) return;
      try {
        await creation.addProjectFolder(
          project.id,
          normalizeServerFolder(folder),
        );
        toast(strings.pc1215FolderAdded(label));
        await reload();
      } catch (error) {
        fail(error);
      }
    case ProjectMenuAction.setActive:
      if (management == null) return;
      try {
        await management.setActiveProject(project.id);
        toast(strings.pj1215ActiveNotice(label));
        await reload();
      } catch (error) {
        fail(error);
      }
    case ProjectMenuAction.delete:
      if (management == null) return;
      if (!await confirmProjectDelete(context, label)) return;
      try {
        await management.deleteProject(project.id);
        toast(strings.pj1215Deleted(label));
        onRemoved();
        await reload();
      } catch (error) {
        fail(error);
      }
    case ProjectMenuAction.newWorktree:
    case ProjectMenuAction.openBranch:
      if (management == null) return;
      final path = await showWorktreeSheet(
        context,
        gateway: management,
        repositories: repositories,
        fallbackRepoPath: root,
        startInConvertMode: action == ProjectMenuAction.openBranch,
        onFailure: gitFail,
      );
      if (path == null || !context.mounted) return;
      unawaited(reload());
      launch(context, ProjectChatRequest.newChat(path, pickBot: true));
  }
}

class _ProjectsExplainer extends StatelessWidget {
  const _ProjectsExplainer();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final strings = Strings.of(context);
    Widget point(IconData icon, String title, String body) => Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: colors.accent),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  body,
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 12.5,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
      child: Column(
        key: const ValueKey('pj1215-explainer'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            strings.pj1215ExplainTitle,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 17,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 14),
          point(
            HIcons.folder_outlined,
            strings.pj1215ExplainFolderTitle,
            strings.pj1215ExplainFolderBody,
          ),
          point(
            HIcons.auto_awesome_outlined,
            strings.pj1215ExplainAutoTitle,
            strings.pj1215ExplainAutoBody,
          ),
          point(
            HIcons.call_split_rounded,
            strings.pj1215ExplainWorktreeTitle,
            strings.pj1215ExplainWorktreeBody,
          ),
          point(
            HIcons.add_comment_outlined,
            strings.pj1215ExplainNewChatTitle,
            strings.pj1215ExplainNewChatBody,
          ),
          point(
            HIcons.lock_outline_rounded,
            strings.pj1215ExplainSafeTitle,
            strings.pj1215ExplainSafeBody,
          ),
        ],
      ),
    );
  }
}

/// One folder of the browser: the chats that live directly in it and its
/// subfolders (worktrees, kanban lane, extra project folders).
final class _FolderModel {
  final List<ProjectSessionPreview> chats;
  final List<_SubfolderModel> subfolders;

  const _FolderModel(this.chats, this.subfolders);

  static const empty = _FolderModel([], []);
}

final class _SubfolderModel {
  final String id;
  final String label;
  final String path;
  final int count;
  final String tag;

  /// Kanban lanes are managed by the board: no "+" there (Desktop too).
  final bool canStartChat;
  final _FolderModel content;

  /// The owning project's folder tint, so subfolders read as its children.
  final Color? tint;

  const _SubfolderModel({
    required this.id,
    required this.label,
    required this.path,
    required this.count,
    required this.tag,
    required this.canStartChat,
    required this.content,
    required this.tint,
  });
}

String _pathKey(String path) => serverPathKey(path);

List<ProjectSessionPreview> _newestFirst(
  Iterable<ProjectSessionPreview> sessions,
) => sessions.toList()..sort((a, b) => b.lastActive.compareTo(a.lastActive));

/// A repository as a folder: its trunk chats directly inside, every linked
/// worktree / kanban lane as a subfolder.
_FolderModel _repoFolder(
  ProjectRepositoryNode repo,
  Strings strings,
  Color? tint,
) {
  final chats = <ProjectSessionPreview>[];
  final subfolders = <_SubfolderModel>[];
  // Older servers may not flag the trunk; its lane is the repo's own path.
  final flagged = repo.lanes.any((lane) => lane.isMain);
  for (final lane in repo.lanes) {
    final trunk =
        lane.isMain || (!flagged && _pathKey(lane.path) == _pathKey(repo.path));
    if (trunk) {
      chats.addAll(lane.sessions);
      continue;
    }
    subfolders.add(
      _SubfolderModel(
        id: lane.id,
        label: lane.label.isEmpty
            ? strings.projectsCenterBranchFallback
            : lane.label,
        path: lane.path,
        count: lane.sessions.length > lane.totalCount
            ? lane.sessions.length
            : lane.totalCount,
        tag: lane.isKanban
            ? strings.pj1215KanbanTag
            : strings.pj1215WorktreeTag,
        canStartChat: !lane.isKanban && lane.path.trim().isNotEmpty,
        content: _FolderModel(_newestFirst(lane.sessions), const []),
        tint: tint,
      ),
    );
  }
  return _FolderModel(_newestFirst(chats), subfolders);
}

/// The project as a folder (same grouping the server sent, never re-derived
/// from paths on the phone).
_FolderModel _projectFolder(ProjectNode project, Strings strings) {
  final tint = projectFolderTint(project);
  if (project.noProject) {
    return _FolderModel(
      _newestFirst([
        for (final repo in project.repositories)
          for (final lane in repo.lanes) ...lane.sessions,
      ]),
      const [],
    );
  }
  final repos = project.repositories;
  if (repos.isEmpty) return _FolderModel.empty;
  final root = _pathKey(projectRootPath(project));
  final primary = repos.firstWhere(
    (repo) => _pathKey(repo.path) == root,
    orElse: () => repos.first,
  );
  final base = _repoFolder(primary, strings, tint);
  return _FolderModel(base.chats, [
    ...base.subfolders,
    for (final repo in repos)
      if (!identical(repo, primary))
        _SubfolderModel(
          id: repo.id,
          label: repo.label.isEmpty ? shortServerPath(repo.path) : repo.label,
          path: repo.path,
          count: repo.sessionCount,
          tag: '',
          canStartChat: repo.path.trim().isNotEmpty,
          content: _repoFolder(repo, strings, tint),
          tint: tint,
        ),
  ]);
}

class _ProjectDetailScreen extends StatefulWidget {
  final ProjectNode project;
  final SavedConnection connection;
  final HermesDesktopControlGateway gateway;
  final _ProjectWriteContext writes;
  final bool Function() isActive;
  final void Function(BuildContext, ProjectChatRequest) launch;
  final Future<void> Function() onChanged;
  final Future<void> Function(String id) onHide;
  final ProjectUploadPicker? uploadPicker;

  /// Which of its chats are working (the green dot).
  final _WorkingChats working;

  /// Slot of lane A: ACP threads of this project.
  final List<Widget> Function(BuildContext, ProjectNode)? agentThreads;

  const _ProjectDetailScreen({
    required this.project,
    required this.connection,
    required this.gateway,
    required this.writes,
    required this.isActive,
    required this.launch,
    required this.onChanged,
    required this.onHide,
    required this.working,
    this.uploadPicker,
    this.agentThreads,
  });

  @override
  State<_ProjectDetailScreen> createState() => _ProjectDetailScreenState();
}

class _ProjectDetailScreenState extends State<_ProjectDetailScreen> {
  ProjectNode? _detail;

  /// The drill-in (`projects.project_sessions`) did not return this project
  /// although the overview counts chats in it: Hermes 0.23.1 counts every
  /// session cwd in its discovery tier (one-shot and scheduled runs too)
  /// but its tree never lists those sources (E7). Then the folder is not
  /// «empty»: its chats are just not listed here.
  bool _notInDrillIn = false;
  Object? _failure;
  bool _showFiles = false;
  String _query = '';
  late final ProjectFilesController? _files;

  ProjectNode get _project => _detail ?? widget.project;

  @override
  void initState() {
    super.initState();
    final root = projectRootPath(widget.project);
    final gateway = widget.gateway;
    _files = root.isEmpty || widget.project.noProject
        ? null
        : ProjectFilesController(
            root: root,
            gateway: gateway is HermesProjectFilesGateway
                ? gateway as HermesProjectFilesGateway
                : null,
            writes: gateway is HermesProjectFileWritesGateway
                ? gateway as HermesProjectFileWritesGateway
                : null,
            readOnlyConnection: widget.connection.readOnly,
          );
    unawaited(_load());
  }

  @override
  void dispose() {
    _files?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      // The project's own profile, even after a switch (review B2).
      final detail = await widget.writes.sessions(widget.project.id);
      if (!mounted) return;
      setState(() {
        _failure = null;
        _notInDrillIn = detail == null;
        _detail = detail == null
            ? widget.project
            : _project.withHydrated(detail);
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _failure = error;
        _detail ??= widget.project;
      });
    }
  }

  Future<void> _reloadAll() async {
    await widget.onChanged();
    await _load();
  }

  Future<void> _menu() =>
      _runProjectMenu(
        context,
        project: _project,
        repositories: _project.repositories,
        writes: widget.writes,
        isActive: widget.isActive(),
        launch: widget.launch,
        reload: _reloadAll,
        hide: widget.onHide,
        onRemoved: () {
          if (mounted) Navigator.of(context).maybePop();
        },
      ).whenComplete(() {
        if (mounted) setState(() {});
      });

  void _newChat([String? path]) {
    final root = projectRootPath(_project);
    final target = (path ?? root).trim();
    widget.launch(
      context,
      ProjectChatRequest.newChat(target.isEmpty ? null : target),
    );
  }

  void _openSubfolder(_SubfolderModel folder) {
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          settings: RouteSettings(name: 'project-folder:${folder.id}'),
          builder: (_) => _SubfolderScreen(
            folder: folder,
            launch: widget.launch,
            onRefresh: _reloadAll,
            working: widget.working,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context);
    final project = _project;
    final loading = _detail == null;
    final title = project.noProject
        ? strings.pb1215OtherChats
        : project.label.isEmpty
        ? strings.projectsCenterUnnamedProject
        : project.label;
    final root = projectRootPath(project);
    final files = _files;
    final showFiles = files != null && _showFiles;
    final folder = loading
        ? _FolderModel.empty
        : _projectFolder(project, strings);
    final scaffold = Scaffold(
      appBar: HermesAppBar(
        titleSpacing: 0,
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (!showFiles)
            IconButton(
              key: const ValueKey('pj1215-detail-new-chat'),
              tooltip: root.isEmpty
                  ? strings.pj1215NewChatNoFolder
                  : strings.pb1215NewChatTooltip,
              onPressed: () => _newChat(),
              icon: const Icon(HIcons.add_rounded),
            ),
          if (!project.noProject)
            IconButton(
              key: const ValueKey('pj1215-detail-menu'),
              tooltip: strings.pj1215MenuTooltip,
              onPressed: _menu,
              icon: const Icon(HIcons.more_horiz_rounded),
            ),
        ],
      ),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: showFiles ? files.refresh : _reloadAll,
          // A chat that starts or stops working lights or clears its dot.
          child: ListenableBuilder(
            listenable: widget.working.changes,
            builder: (context, _) => ListView(
              clipBehavior: hermesUnderHeader,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                0, 0, 0, 28 + (DockScrollClearance.maybeOf(context) ?? 0),
              ),
              children: [
                if (showFiles) ...[
                  _FilesCrumb(projectTitle: title, onBack: _closeFiles),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: ProjectFilesBrowser(
                      key: const ValueKey('pf1215-files'),
                      controller: files,
                      failureText: (error) =>
                          projectFailureText(error, strings),
                      uploadPicker: widget.uploadPicker,
                    ),
                  ),
                ] else
                  ..._FolderBody(
                    folder: folder,
                    query: _query,
                    onQuery: (value) => setState(() => _query = value),
                    loading: loading,
                    stale: _failure != null,
                    canStartChat: true,
                    // Only an automatic folder can be counted without being
                    // listable (the discovery tier); a saved project is
                    // always in the drill-in, even with no chats.
                    unlistedCount:
                        _notInDrillIn && project.automatic && !project.noProject
                        ? project.sessionCount
                        : 0,
                    leading: [
                      if (files != null)
                        _FolderCard(
                          rowKey: const ValueKey('pf1215-tab-files'),
                          glyph: ProjectFolderGlyph(
                            tint: projectFolderTint(project),
                            width: 36,
                          ),
                          title: strings.pb1215FilesFolder,
                          summary: strings.pb1215FilesFolderSubtitle,
                          onTap: () => setState(() => _showFiles = true),
                        ),
                    ],
                    working: widget.working,
                    onOpenChat: (session) => widget.launch(
                      context,
                      ProjectChatRequest.existing(session),
                    ),
                    onOpenSubfolder: _openSubfolder,
                  ).children(context),
                if (!showFiles) ...?widget.agentThreads?.call(context, project),
                // Where the folder lives, small under its chats (v57).
                _FolderHeader(
                  path: root,
                  body: project.noProject ? strings.pj1215HomeBucketBody : null,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (files == null) return scaffold;
    // Inside the files, back climbs one folder, then returns to the project.
    return ListenableBuilder(
      listenable: files,
      builder: (context, child) => PopScope(
        canPop: !showFiles,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop || !showFiles) return;
          if (files.atRoot) {
            _closeFiles();
          } else {
            files.up();
          }
        },
        child: child!,
      ),
      child: scaffold,
    );
  }

  void _closeFiles() => setState(() => _showFiles = false);
}

/// A subfolder (worktree, kanban lane or extra project folder) pushed like
/// a folder in a Files app: its chats, its own subfolders, and "+" to start
/// a chat right there.
class _SubfolderScreen extends StatefulWidget {
  final _SubfolderModel folder;
  final void Function(BuildContext, ProjectChatRequest) launch;
  final Future<void> Function() onRefresh;
  final _WorkingChats working;

  const _SubfolderScreen({
    required this.folder,
    required this.launch,
    required this.onRefresh,
    required this.working,
  });

  @override
  State<_SubfolderScreen> createState() => _SubfolderScreenState();
}

class _SubfolderScreenState extends State<_SubfolderScreen> {
  String _query = '';

  void _open(_SubfolderModel folder) {
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          settings: RouteSettings(name: 'project-folder:${folder.id}'),
          builder: (_) => _SubfolderScreen(
            folder: folder,
            launch: widget.launch,
            onRefresh: widget.onRefresh,
            working: widget.working,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context);
    final folder = widget.folder;
    return Scaffold(
      appBar: HermesAppBar(
        titleSpacing: 0,
        title: Text(folder.label, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (folder.canStartChat)
            IconButton(
              key: const ValueKey('pj1215-detail-new-chat'),
              tooltip: strings.pb1215NewChatTooltip,
              onPressed: () => widget.launch(
                context,
                ProjectChatRequest.newChat(folder.path.trim()),
              ),
              icon: const Icon(HIcons.add_rounded),
            ),
        ],
      ),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: widget.onRefresh,
          child: ListenableBuilder(
            listenable: widget.working.changes,
            builder: (context, _) => ListView(
              clipBehavior: hermesUnderHeader,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                0, 0, 0, 28 + (DockScrollClearance.maybeOf(context) ?? 0),
              ),
              children: [
                ..._FolderBody(
                  folder: folder.content,
                  query: _query,
                  onQuery: (value) => setState(() => _query = value),
                  loading: false,
                  stale: false,
                  canStartChat: folder.canStartChat,
                  leading: const [],
                  working: widget.working,
                  onOpenChat: (session) => widget.launch(
                    context,
                    ProjectChatRequest.existing(session),
                  ),
                  onOpenSubfolder: _open,
                ).children(context),
                _FolderHeader(path: folder.path),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Where the folder lives on the server, in its short `~/…` form, small,
/// muted and centred under the chats (v57; the full path is in the project
/// menu's Copy path).
class _FolderHeader extends StatelessWidget {
  final String path;
  final String? body;

  const _FolderHeader({required this.path, this.body});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final strings = Strings.of(context);
    final text = path.isNotEmpty ? shortServerPath(path) : body;
    if (text == null || text.isEmpty) return const SizedBox(height: 4);
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: HermesSpace.x5,
        vertical: HermesSpace.x2,
      ),
      child: Semantics(
        label: path.isNotEmpty
            ? strings.projectsCenterServerPathReadOnly
            : null,
        child: Text(
          text,
          key: path.isNotEmpty ? const ValueKey('pj1215-detail-path') : null,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: colors.textSecondary.withValues(alpha: 0.8),
            fontSize: 12,
          ),
        ),
      ),
    );
  }
}

/// "Project › Files" crumb above the file browser; the first crumb goes
/// back to the project's chats without losing the folder you were in.
class _FilesCrumb extends StatelessWidget {
  final String projectTitle;
  final VoidCallback onBack;

  const _FilesCrumb({required this.projectTitle, required this.onBack});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final strings = Strings.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 16, 4),
      child: Row(
        children: [
          Flexible(
            child: TextButton.icon(
              key: const ValueKey('pf1215-tab-chats'),
              onPressed: onBack,
              icon: const Icon(HIcons.chevron_left_rounded, size: 20),
              label: Text(
                projectTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          Icon(
            HIcons.chevron_right_rounded,
            size: 18,
            color: colors.textDisabled,
          ),
          const SizedBox(width: 4),
          Text(
            strings.pb1215FilesFolder,
            key: const ValueKey('pf1215-tab-files'),
            style: TextStyle(
              color: colors.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

/// The shared body of a folder: search, subfolders, chats, empty states.
final class _FolderBody {
  final _FolderModel folder;
  final String query;
  final ValueChanged<String> onQuery;
  final bool loading;
  final bool stale;
  final bool canStartChat;
  final List<Widget> leading;
  final ValueChanged<ProjectSessionPreview> onOpenChat;
  final ValueChanged<_SubfolderModel> onOpenSubfolder;

  /// Which chats are working (the green dot).
  final _WorkingChats working;

  /// Chats the server counts in this folder but does not list (see
  /// `_notInDrillIn`); 0 when every counted chat can be listed.
  final int unlistedCount;

  const _FolderBody({
    required this.folder,
    required this.query,
    required this.onQuery,
    required this.loading,
    required this.stale,
    required this.canStartChat,
    required this.leading,
    required this.onOpenChat,
    required this.onOpenSubfolder,
    required this.working,
    this.unlistedCount = 0,
  });

  List<Widget> children(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final strings = Strings.of(context);
    final needle = projectSearchFold(query.trim());
    final searching = needle.isNotEmpty;
    final chats = [
      for (final session in folder.chats)
        if (!searching ||
            projectSearchFold(session.title).contains(needle) ||
            projectSearchFold(session.preview).contains(needle))
          session,
    ];
    final tells = _chatTells(context, chats);
    final subfolders = [
      for (final sub in folder.subfolders)
        if (!searching || projectSearchFold(sub.label).contains(needle)) sub,
    ];
    final folderRows = <Widget>[
      if (!searching) ...leading,
      for (final sub in subfolders)
        _FolderCard(
          rowKey: ValueKey('pb1215-subfolder-${sub.id}'),
          glyph: ProjectFolderGlyph(tint: sub.tint, width: 36),
          title: sub.label,
          summary: [
            strings.pb1215ChatCount(sub.count),
            if (sub.tag.isNotEmpty) sub.tag,
          ].join(' · '),
          working: sub.content.chats.any(working.chat),
          onTap: () => onOpenSubfolder(sub),
        ),
    ];
    final hasSearch = folder.chats.length + folder.subfolders.length > 3;
    return [
      if (hasSearch || searching)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
          child: HermesSearchField(
            key: const ValueKey('pb1215-search'),
            hintText: strings.pb1215SearchInProjectHint,
            clearTooltip: strings.pb1215SearchClear,
            onChanged: onQuery,
          ),
        ),
      if (stale)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
          child: Text(
            strings.projectsCenterDetailStale,
            style: TextStyle(color: colors.warning, fontSize: 12),
          ),
        ),
      if (folderRows.isNotEmpty) ...[
        _SectionLabel(strings.pb1215FoldersSection),
        ...folderRows,
      ],
      if (loading)
        const Padding(
          padding: EdgeInsets.only(top: 32),
          child: Center(child: ConsoleLoader.medium(showLabel: true)),
        )
      else if (chats.isNotEmpty) ...[
        // A folder of chats only is just its chats, as in Conversations.
        if (folderRows.isNotEmpty) _SectionLabel(strings.pb1215ChatsSection),
        for (final session in chats)
          _ChatCard(
            session: session,
            tell: tells[session.id],
            working: working.chat(session),
            onTap: () => onOpenChat(session),
          ),
      ] else if (searching) ...[
        if (subfolders.isEmpty) _NoResults(query: query.trim()),
      ] else if (unlistedCount > 0 && subfolders.isEmpty)
        ProjectEmptyState(
          stateKey: const ValueKey('pb1215-unlisted-folder'),
          icon: HIcons.history_toggle_off_outlined,
          title: strings.pb1215UnlistedChatsTitle(unlistedCount),
          body: strings.pb1215UnlistedChatsBody,
        )
      else
        ProjectEmptyState(
          stateKey: const ValueKey('pb1215-empty-folder'),
          icon: HIcons.forum_outlined,
          title: strings.pb1215EmptyFolderTitle,
          body: canStartChat
              ? strings.pb1215EmptyFolderBody
              : strings.pb1215EmptyFolderReadOnly,
        ),
    ];
  }
}

class _CenterFailure extends StatelessWidget {
  final String message;
  final Future<void> Function() onRetry;

  const _CenterFailure({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(HIcons.cloud_off_outlined, size: 36),
          const SizedBox(height: 12),
          Text(message, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: onRetry,
            icon: const Icon(HIcons.refresh_rounded),
            label: Text(Strings.of(context).commonRetry),
          ),
        ],
      ),
    ),
  );
}

/// Detail pane of an expanded window before any project is opened.
class _ProjectPanePlaceholder extends StatelessWidget {
  const _ProjectPanePlaceholder();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    // Centred in the pane; with a large text size on a short window (the
    // Fold cover in landscape) the pane scrolls instead of overflowing.
    return ColoredBox(
      color: Theme.of(context).hermes.background,
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          // The list beside it owns the primary scroll controller.
          primary: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      HIcons.folder_open_rounded,
                      size: 40,
                      color: colors.textSecondary,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      Strings.of(context).tabletPickProject,
                      key: const ValueKey('projects-pane-placeholder'),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: colors.textSecondary),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String label;

  const _SectionLabel(this.label);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
    child: Semantics(
      header: true,
      child: Text(
        label,
        style: TextStyle(
          color: Theme.of(context).hermes.textSecondary,
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
  );
}

class _NoResults extends StatelessWidget {
  final String query;

  const _NoResults({required this.query});

  @override
  Widget build(BuildContext context) => ProjectEmptyState(
    stateKey: const ValueKey('pb1215-no-results'),
    icon: HIcons.search_off_rounded,
    title: Strings.of(context).pb1215NoResults(query),
    body: '',
  );
}

/// The project's plain folder: its soft colour, graphite for the chats
/// without a project.
class _ProjectFolderIcon extends StatelessWidget {
  final ProjectNode project;

  const _ProjectFolderIcon({required this.project});

  @override
  Widget build(BuildContext context) => ProjectFolderGlyph(
    tint: projectFolderTint(project),
    neutral: project.noProject,
  );
}

// ── v57 rows ──────────────────────────────────────────────────────────────

/// A working chat's key in the screen's set: its profile and its id.
String _workingKey(String profile, String sessionId) =>
    '$profile\u0000$sessionId';

/// Which chats are working now (v57's green dot), from the activity
/// aggregate Conversations lights its rows from, for one profile.
final class _WorkingChats {
  /// The connection's working chats ([_workingKey]); empty without the
  /// app's aggregate (a bare screen).
  final ValueListenable<Set<String>> ids;
  final String profile;

  const _WorkingChats(this.ids, this.profile);

  /// Fires when a chat starts or stops working.
  Listenable get changes => ids;

  bool chat(ProjectSessionPreview session) => ids.value.contains(
    _workingKey(
      Session.profileOwner(session.profile, fallback: profile),
      session.id,
    ),
  );

  /// A folder works while a chat the tree lists in it does. The overview
  /// lists the newest few chats per folder, and a working chat is one of
  /// the newest.
  bool folder(ProjectNode project) =>
      project.previewSessions.any(chat) ||
      project.repositories.any(
        (repo) => repo.lanes.any((lane) => lane.sessions.any(chat)),
      );
}

/// The newest chat the tree shows for [project], if any.
ProjectSessionPreview? _latestChat(ProjectNode project) {
  ProjectSessionPreview? latest;
  for (final session in project.previewSessions) {
    if (latest == null || session.lastActive > latest.lastActive) {
      latest = session;
    }
  }
  return latest;
}

/// A chat's title; its preview, or the generic name, when it has none.
String _chatTitle(Strings strings, ProjectSessionPreview session) =>
    session.title.isNotEmpty
    ? session.title
    : session.preview.isNotEmpty
    ? session.preview
    : strings.projectsCenterConversationFallback;

/// The grey line of a chat's row: where it lives (search results) and its
/// preview, when the title is not already the preview.
String _chatSecond(ProjectSessionPreview session, {String? where}) => [
  ?where,
  if (session.title.isNotEmpty && session.preview.isNotEmpty) session.preview,
].join(' · ');

/// How a chat's row tells itself apart from another of the same list that
/// would read the same.
typedef _ChatTell = ({String when, int ordinal});

/// Two chats of one folder may read the same: same title, same grey line,
/// same «hace 2 h» (two threads started with one request). They are two
/// chats, so neither is hidden or merged into the other: those rows give
/// their exact time instead of the relative one and, if even that matches,
/// a number after the title («… (2)»), as a Files app does. Rows that read
/// differently keep the Conversations format untouched.
Map<String, _ChatTell> _chatTells(
  BuildContext context,
  List<ProjectSessionPreview> chats,
) {
  final strings = Strings.of(context);
  String reads(ProjectSessionPreview session, String when) =>
      '${_chatTitle(strings, session)}\n${_chatSecond(session)}\n$when';
  final alike = <String, List<ProjectSessionPreview>>{};
  for (final session in chats) {
    alike
        .putIfAbsent(
          reads(session, projectAgo(strings, session.lastActive)),
          () => [],
        )
        .add(session);
  }
  final tells = <String, _ChatTell>{};
  for (final group in alike.values) {
    if (group.length < 2) continue;
    final seen = <String, int>{};
    for (final session in group) {
      final when = _exactWhen(context, session.lastActive);
      final key = reads(session, when);
      final ordinal = seen[key] = (seen[key] ?? 0) + 1;
      tells[session.id] = (when: when, ordinal: ordinal);
    }
  }
  return tells;
}

/// Day and time of [epochSeconds] in the app's language («4 dic 17:06»);
/// '' when unknown.
String _exactWhen(BuildContext context, double epochSeconds) {
  if (epochSeconds <= 0) return '';
  final seconds = epochSeconds > 1e12 ? epochSeconds / 1000 : epochSeconds;
  final at = DateTime.fromMillisecondsSinceEpoch((seconds * 1000).round());
  final material = MaterialLocalizations.of(context);
  final time = material.formatTimeOfDay(
    TimeOfDay.fromDateTime(at),
    alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
  );
  return '${material.formatShortMonthDay(at)} $time';
}

/// One card of a Projects list, as Conversations draws each chat: its own
/// solid body, a hairline and air below; never a divider between rows.
class _Card extends StatelessWidget {
  /// Conversations' `_SessionCardRow._cardGlass`: how much of the card is
  /// its surface where the style has no solid card body.
  static const double _cardGlass = 0.58;

  final Widget child;

  const _Card({required this.child});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        HermesSpace.x4,
        0,
        HermesSpace.x4,
        HermesSpace.x2,
      ),
      child: Material(
        color: HermesSoftLight.solid(context)
            ? HermesSoftLight.cardFill(context, colors)
            : colors.surface.withValues(alpha: _cardGlass),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(HermesRadius.card),
          side: BorderSide(color: HermesChrome.of(colors).line),
        ),
        clipBehavior: Clip.antiAlias,
        child: child,
      ),
    );
  }
}

/// Title over a grey line, both on one line each.
class _TwoLines extends StatelessWidget {
  final String title;
  final String second;

  const _TwoLines({required this.title, required this.second});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: HermesType.body.copyWith(
            fontWeight: FontWeight.w600,
            letterSpacing: -0.2,
            color: colors.textPrimary,
          ),
        ),
        if (second.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            second,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: HermesType.support.copyWith(color: colors.textSecondary),
          ),
        ],
      ],
    );
  }
}

/// The green dot of a working chat, in the colour Conversations uses.
class _WorkingDot extends StatelessWidget {
  const _WorkingDot();

  @override
  Widget build(BuildContext context) => Container(
    key: const ValueKey('proj-working-dot'),
    width: 8,
    height: 8,
    decoration: BoxDecoration(
      color: sessionStatusColor(
        Theme.of(context).hermes,
        SessionStatusTone.working,
      ),
      shape: BoxShape.circle,
    ),
  );
}

/// A folder in ONE row (v57): glyph, name, a grey line, the green dot while
/// a chat inside works and how many chats it holds. Long-press (and a
/// TalkBack custom action) opens its actions; it opens with a tap.
class _FolderCard extends StatelessWidget {
  final Key rowKey;
  final Widget glyph;
  final String title;
  final String summary;

  /// Chats in the folder; 0 paints no number.
  final int count;
  final bool working;
  final bool dimmed;
  final VoidCallback onTap;
  final VoidCallback? onOptions;

  const _FolderCard({
    required this.rowKey,
    required this.glyph,
    required this.title,
    required this.summary,
    required this.onTap,
    this.count = 0,
    this.working = false,
    this.dimmed = false,
    this.onOptions,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final strings = Strings.of(context);
    final options = onOptions;
    final spoken = [
      summary,
      if (count > 0) strings.pb1215ChatCount(count),
      if (working) strings.slRunningBadge,
    ].join(', ');
    return Semantics(
      key: rowKey,
      container: true,
      button: true,
      label: strings.pb1215FolderSemantics(title, spoken),
      customSemanticsActions: options == null
          ? null
          : {
              CustomSemanticsAction(label: strings.pb1215FolderOptions):
                  options,
            },
      child: ExcludeSemantics(
        child: Opacity(
          opacity: dimmed ? 0.55 : 1,
          child: _Card(
            child: InkWell(
              onTap: onTap,
              onLongPress: options,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: HermesSpace.tap),
                child: Padding(
                  padding: const EdgeInsets.all(HermesSpace.x3),
                  child: Row(
                    children: [
                      glyph,
                      const SizedBox(width: HermesSpace.x3),
                      Expanded(child: _TwoLines(title: title, second: summary)),
                      if (working) ...[
                        const SizedBox(width: HermesSpace.x2),
                        const _WorkingDot(),
                      ],
                      if (count > 0) ...[
                        const SizedBox(width: HermesSpace.x2),
                        Text(
                          '$count',
                          style: HermesType.support.copyWith(
                            color: colors.textSecondary,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A chat of a folder in the format of Conversations (v57): title, its
/// preview in grey, the green dot while it works and when, on the right.
class _ChatCard extends StatelessWidget {
  final ProjectSessionPreview session;

  /// The project it lives in, before the preview (search results).
  final String? where;

  /// Set when another row of the list would read the same ([_chatTells]).
  final _ChatTell? tell;
  final bool working;
  final VoidCallback onTap;

  const _ChatCard({
    required this.session,
    required this.onTap,
    this.where,
    this.tell,
    this.working = false,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final strings = Strings.of(context);
    final second = _chatSecond(session, where: where);
    final tell = this.tell;
    final when = tell?.when ?? projectAgo(strings, session.lastActive);
    final title = _chatTitle(strings, session);
    return _Card(
      child: InkWell(
        key: ValueKey('pb1215-chat-${session.id}'),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: HermesSpace.tap),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: HermesSpace.x4,
              vertical: HermesSpace.x3,
            ),
            child: Row(
              children: [
                Expanded(
                  child: _TwoLines(
                    title: tell == null || tell.ordinal < 2
                        ? title
                        : '$title (${tell.ordinal})',
                    second: second,
                  ),
                ),
                if (working) ...[
                  const SizedBox(width: HermesSpace.x2),
                  Semantics(
                    label: strings.slRunningBadge,
                    child: const _WorkingDot(),
                  ),
                ],
                if (when.isNotEmpty) ...[
                  const SizedBox(width: HermesSpace.x2),
                  // As Conversations' time: support size, w500, tertiary.
                  Text(
                    when,
                    style: HermesType.support.copyWith(
                      fontWeight: FontWeight.w500,
                      color: colors.textTertiary,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// How Proyectos keeps its last tree on the phone ([ScreenSnapshots]): the
/// fields [ProjectTreeSnapshot.fromJson] reads back, nothing else.
const _keptTree = ScreenSnapshotKind<ProjectTreeSnapshot>(
  'projects',
  encode: _encodeTree,
  decode: _decodeTree,
);

ProjectTreeSnapshot? _decodeTree(Object? json) => json is Map<String, dynamic>
    ? ProjectTreeSnapshot.fromJson(json)
    : null;

Object? _encodeTree(ProjectTreeSnapshot tree) {
  Map<String, Object?> session(ProjectSessionPreview row) => {
    'id': row.id,
    'title': row.title,
    'preview': row.preview,
    'last_active': row.lastActive,
    'message_count': row.messageCount,
    'profile': row.profile,
  };
  Map<String, Object?> lane(ProjectLane lane) => {
    'id': lane.id,
    'label': lane.label,
    'path': lane.path,
    'totalCount': lane.totalCount,
    'sessions': [for (final row in lane.sessions) session(row)],
    'isMain': lane.isMain,
    'isKanban': lane.isKanban,
  };
  Map<String, Object?> repo(ProjectRepositoryNode repo) => {
    'id': repo.id,
    'label': repo.label,
    'path': repo.path,
    'sessionCount': repo.sessionCount,
    'groups': [for (final group in repo.lanes) lane(group)],
  };
  return {
    'active_id': tree.activeId,
    'projects': [
      for (final project in tree.projects)
        {
          'id': project.id,
          'label': project.label,
          'path': project.path,
          'color': project.color,
          'icon': project.icon,
          'archived': project.archived,
          'isAuto': project.automatic,
          'isNoProject': project.noProject,
          'sessionCount': project.sessionCount,
          'lastActive': project.lastActive,
          'previewSessions': [
            for (final row in project.previewSessions) session(row),
          ],
          'repos': [for (final node in project.repositories) repo(node)],
        },
    ],
  };
}
