import '../services/screen_read_timing.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../l10n/app_localizations.dart';
import '../../main.dart';
import '../models/agent_profile.dart';
import '../models/room_mirror.dart';
import '../widgets/form_page.dart';
import '../widgets/hermes_notice.dart';
import '../widgets/instance_kind_picker.dart';
import '../widgets/room_mirror_avatar.dart';
import '../models/hosted_group_context.dart';
import '../models/hosted_groups.dart';
import '../models/room_member_status.dart';
import '../models/kanban.dart';
import '../models/mission_control.dart';
import '../navigation/chat_route.dart';
import '../navigation/enclosing_route.dart';
import '../services/active_chat_service.dart';
import '../services/active_profile_scope.dart';
import '../services/cold_start_store.dart';
import '../services/chat_draft_store.dart';
import '../services/connection_manager.dart';
import '../bots/data/room_member_live.dart';
import '../console_agents/ui/work/work_nesting.dart' show WorkBotNeeds;
import '../bots/data/room_member_prompts.dart';
import '../bots/state/attention.dart';
import '../bots/ui/room/room_dictation.dart';
import '../bots/ui/room/room_gateway.dart';
import '../bots/ui/room/room_create_roster.dart';
import '../bots/ui/room/room_team_settings_sheet.dart'
    show newRoomContextEventId;
import '../bots/ui/room/room_launcher.dart';
import '../bots/ui/room/room_prefs.dart';
import '../bots/ui/room/room_screen.dart';
import '../bots/ui/room/room_sheets.dart' show showRoomMembersSheet;
import '../bots/state/bot_presence.dart';
import '../bots/state/mission_live_chats.dart';
import '../bots/state/bot_roster_meta.dart';
import '../bots/ui/profile/bot_profile_screen.dart';
import '../bots/ui/profile/profile_hub_screen.dart';
import '../bots/ui/roster/dots_home_view.dart';
import '../bots/ui/bot_screen_access.dart';
import '../bots/ui/roster/roster_actions.dart';
import '../bots/ui/roster/roster_model.dart';
import '../bots/state/bot_birth.dart';
import '../bots/state/bot_chat_registry.dart';
import '../bots/state/bot_chat_target.dart';
import '../services/shared_gateway_pool.dart';
import '../services/mission_control_repository.dart';
import '../services/mission_snapshot_cache.dart';
import '../services/screen_snapshots.dart';
import '../services/mission_snapshot_prewarm.dart';
import '../services/mission_bot_chat_store.dart';
import '../services/mission_organization_store.dart';
import '../services/open_hosted_room_reads.dart';
import '../services/notifications/background_listener.dart';
import '../services/tui_gateway_client.dart';
import 'screen_peek_screen.dart' show pushBotScreen;
import '../theme/app_theme.dart';
import '../theme/hermes_tokens.dart';
import '../widgets/hermes_app_bar.dart';
import '../widgets/hermes_drawer.dart';
import '../widgets/hermes_premium_ui.dart';
import '../widgets/dock.dart';
import '../config/feature_flags.dart';
import '../shell/dock_mode.dart';
import '../shell/dock_screen.dart';
import '../shell/gesture_dock.dart' show gestureDockFootprint;
import '../widgets/dock_style.dart' show dockShowsBack;
import '../widgets/chat_surface_coordinator.dart';
import '../widgets/dock_shortcuts.dart';
import '../widgets/mission_profile_avatar.dart';
import 'bot_profile_settings_screen.dart';
import 'bot_sections_editor.dart';
import '../services/bot_profile_client.dart';
import '../services/bot_roster_store.dart';
import '../services/bot_section_service.dart';
import '../services/bot_room_link.dart';
import 'chat_screen.dart';
import 'cron_screen.dart';
import 'memory_screen.dart';
import 'mission_control_copy.dart';
import 'profile_editor_screen.dart';
import 'profile_flows.dart';
import 'profiles_screen.dart';
import 'soul_screen.dart';
import 'tasks_screen.dart';
import '../widgets/console_loader.dart';
import '../design/modal.dart' show showHermesDialogRoute;
import '../design/hermes_design.dart'
    show
        HermesAction,
        HermesBottomFade,
        HermesDialogAction,
        HermesDialogActionStyle,
        HermesMenuButton,
        HermesOpenTopClip,
        HermesOption,
        HermesSelectField,
        showHermesDialog;
import '../navigation/unsaved_work_guard.dart';

/// Mobile composition surface over Hermes profiles, sessions and native Kanban.
///
/// This screen never dispatches agents itself. It projects server state and
/// sends the user to the existing authoritative surfaces for chat, approvals,
/// profile management and task mutations.
enum MissionControlOwnedSurface { bot, room }

/// Bot Chat is a normal writable chat destination, backed by the same
/// canonical history as any other session. It reuses ChatScreen with the
/// caller's own connection, so composer, dictation and voice submission are
/// available exactly as they are for any other chat — the connection is only
/// forced read-only when the underlying instance itself is marked read-only
/// (see [SavedConnection.readOnly] in Instance Settings), never as a
/// Bot-Chat-specific restriction.
@visibleForTesting
ChatScreen buildBotChatDestination({
  required SavedConnection connection,
  required Session session,
  required String? initialStoredSessionId,
  required AgentProfile profile,
  MissionProfileAvatarCache? avatarCache,
}) => ChatScreen(
  connection: connection,
  session: session,
  initialStoredSessionId: initialStoredSessionId,
  missionBotProfile: profile,
  missionAvatarCache: avatarCache,
);

/// Canonical Bot Chat target (spec 070 T206). Desktop's invariant: the only
/// identity is the profile's session titled exactly "Bot Chat", reported as
/// `canonical_session` (or found by `session.list {title}`). Legacy
/// `ui_meta['hermes-bots'].chat` pins and Console-local pins are ignored.
@visibleForTesting
({String? sessionId, String source, bool valid}) resolveBotChatTarget(
  AgentProfile profile, {
  AgentProfileSessionSummary? titleLookup,
}) {
  final target = BotChatTarget.resolve(profile, titleLookup: titleLookup);
  return (sessionId: target.sessionId, source: target.chatSource, valid: true);
}

final class MissionControlOpenTarget {
  final MissionControlOwnedSurface surface;
  final String sessionId;
  final String? profile;
  final String? roomId;

  const MissionControlOpenTarget.bot({
    required this.sessionId,
    required this.profile,
  }) : surface = MissionControlOwnedSurface.bot,
       roomId = null;

  // La sala local ya no existe: un aviso de tipo "room" siempre apunta a una
  // sala compartida real (`HostedGroupRoom`, identificada por `roomId`), la
  // única sala que sigue existiendo en la app.
  const MissionControlOpenTarget.room({
    required this.sessionId,
    required this.roomId,
    this.profile,
  }) : surface = MissionControlOwnedSurface.room;
}

/// Mission Control route for app-level entries (notifications, widgets) that
/// already know their destination: it appears without its own slide so the
/// destination pushed on top is the only visible transition. Back still
/// animates normally.
class MissionControlOwnerRoute<T> extends MaterialPageRoute<T> {
  MissionControlOwnerRoute({required super.builder, super.settings});

  @override
  Duration get transitionDuration => Duration.zero;

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 300);
}

class MissionControlScreen extends StatefulWidget {
  /// Opens [target] in a Mission Control of [connectionId] that is already
  /// in [navigator]'s stack. Returns false when none is alive (the caller
  /// then pushes a new one). If the target is already the visible route
  /// nothing is pushed, so a repeated tap never stacks a second copy.
  static bool openInExisting(
    NavigatorState navigator,
    String connectionId,
    MissionControlOpenTarget target,
  ) {
    for (final state in _MissionControlScreenState._live.reversed) {
      if (!state.mounted || state.widget.connection.id != connectionId) {
        continue;
      }
      final route = state._ownRoute;
      if (route == null ||
          !route.isActive ||
          !identical(route.navigator, navigator)) {
        continue;
      }
      final shown = state._targetRoute;
      if (shown != null &&
          shown.isCurrent &&
          state._targetKey == _targetKeyOf(target)) {
        return true;
      }
      UnsavedWorkGuard.leave(navigator, () {
        navigator.popUntil((candidate) => identical(candidate, route));
        state._requestTarget(target);
      });
      return true;
    }
    return false;
  }

  static String _targetKeyOf(MissionControlOpenTarget target) =>
      switch (target.surface) {
        MissionControlOwnedSurface.bot => 'bot:${target.profile ?? ''}',
        MissionControlOwnedSurface.room => 'room:${target.roomId ?? ''}',
      };

  final SavedConnection connection;
  final ConnectionManager connManager;
  final MissionControlDataSource? dataSource;
  final MissionOrganizationStoreContract? organizationStore;
  @visibleForTesting
  final MissionBotChatStore? botChatStore;

  /// Bot Chat registry lookup override (tests); defaults to the gateway.
  final BotChatTitleLookup? botChatTitleLookup;
  @visibleForTesting
  @visibleForTesting
  final ActiveChatService? activeChats;

  /// Roster shared with every other screen; [BotRosterRegistry.shared] by
  /// default.
  final BotRosterRegistry? rosterRegistry;
  final MissionControlOpenTarget? initialOpenTarget;
  @visibleForTesting
  final ValueChanged<Session>? botChatOpenObserver;
  @visibleForTesting
  final HermesDesktopBotCreationGateway? botCreateGateway;

  /// Stands in for the Dashboard profile delete in tests.
  final Future<void> Function(String name)? profileDeleteOverride;
  @visibleForTesting
  final HermesDesktopProfileAssetsGateway? profileAssetsGateway;
  final BotProfileGateway? botProfileGateway;

  /// Last-snapshot cache; defaults to the shared one for the real repository
  /// (injected data sources opt in explicitly).
  @visibleForTesting
  final MissionSnapshotCache? snapshotCache;

  /// Background first read to reuse; defaults to the shared one for the real
  /// repository (injected data sources opt in explicitly).
  @visibleForTesting
  final MissionSnapshotPrewarm? prewarm;

  /// Per-bot model catalog/reasoning (tests); defaults to the gateway.
  final BotModelGateway? botModelGateway;
  @visibleForTesting
  final Future<List<ModelProvider>> Function(String profile)?
  modelOptionsLoader;

  const MissionControlScreen({
    required this.connection,
    required this.connManager,
    this.dataSource,
    this.organizationStore,
    this.botChatStore,
    this.botChatTitleLookup,
    this.activeChats,
    this.rosterRegistry,
    this.initialOpenTarget,
    this.botChatOpenObserver,
    this.botCreateGateway,
    @visibleForTesting this.profileDeleteOverride,
    this.profileAssetsGateway,
    this.botProfileGateway,
    this.botModelGateway,
    this.modelOptionsLoader,
    this.snapshotCache,
    this.prewarm,
    super.key,
  });

  @override
  State<MissionControlScreen> createState() => _MissionControlScreenState();
}

class _MissionControlScreenState extends State<MissionControlScreen>
    with WidgetsBindingObserver {
  late final MissionControlDataSource _dataSource;
  MissionSnapshotCache? _snapshotCache;
  late final MissionProfileAvatarCache? _profileAvatarCache;
  late final MissionOrganizationStoreContract _organizationStore;
  late final MissionBotChatStore _botChatStore;

  /// The bot whose Bot Chat is being created right now.
  String? _bornBot;
  SharedGatewayLease? _profileAssetsLease;

  /// Which bots have a desktop (null with an injected gateway).
  BotScreenAccess? _screenAccess;
  late final HermesDesktopProfileAssetsGateway _profileAssetsGateway;
  MissionBackendSnapshot? _snapshot;
  late final BotRosterRegistry _roster;
  late final BotRosterStore _rosterStore;
  List<MissionOrganization> _organizations = const [];
  String? _selectedOrganizationId;
  Object? _loadFailure;
  bool _loading = true;
  bool _refreshing = false;

  /// The names of the last roster read on this instance and profile, kept
  /// on the phone ([ScreenSnapshots]): painted while the first read of a
  /// relaunched process is pending. Names only: what each bot is doing,
  /// its rooms and approvals stay memory only ([MissionSnapshotCache]).
  List<_KeptBot>? _keptBots;

  String get _keptProfile =>
      widget.connManager.activeProfileFor(widget.connection.id);

  /// The running refresh is a quiet revalidation (see [_load]).
  bool _quietRefresh = false;
  ActiveChatService? _activeChats;
  final Map<ActiveChat, StreamSubscription<ActiveChatEvent>>
  _liveSubscriptions = {};
  Timer? _liveRefreshDebounce;
  StreamSubscription<KanbanEvent>? _kanbanSubscription;
  Timer? _kanbanRefreshDebounce;
  Timer? _kanbanReconnectTimer;
  Duration _kanbanReconnectDelay = const Duration(seconds: 3);
  int _kanbanEventCursor = 0;
  int _loadGeneration = 0;

  /// The connection's one active-profile source (no copy is kept here). A
  /// switch starts a new read, whose generation voids any read still on the
  /// wire for the previous profile, so a late answer never paints.
  late final ActiveProfileScope _profileScope;
  bool _lifecyclePaused = false;
  bool _disposed = false;
  MissionControlOpenTarget? _pendingTarget;

  /// Every mounted Mission Control, so app-level entries reuse one.
  static final List<_MissionControlScreenState> _live = [];
  ModalRoute<dynamic>? _ownRoute;

  /// Route this screen pushed for the last opened room/Bot Chat target.
  Route<dynamic>? _targetRoute;
  String? _targetKey;
  late final ChatSurfaceCoordinator _surfaceCoordinator;

  MissionOrganization? get _selectedOrganization {
    final id = _selectedOrganizationId;
    if (id == null) return null;
    for (final organization in _organizations) {
      if (organization.id == id) return organization;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    // `[lecturas]`: every way in (menu, Home cards, dock, notifications,
    // a restored tab) starts this screen's load; the menu's mark is reused.
    ScreenReadTiming.opened('missionControl', owner: this);
    _live.add(this);
    _pendingTarget = widget.initialOpenTarget;
    _surfaceCoordinator = ChatSurfaceCoordinator(routeOwner: widget);
    _dataSource =
        widget.dataSource ??
        MissionControlRepository.forConnection(widget.connection);
    final avatarSource = _dataSource;
    _profileAvatarCache = avatarSource is MissionProfileAvatarDataSource
        ? MissionProfileAvatarCache(
            connectionId: widget.connection.id,
            loader: (avatarSource as MissionProfileAvatarDataSource)
                .loadProfileAvatar,
          )
        : null;
    _organizationStore =
        widget.organizationStore ??
        MissionOrganizationStore(widget.connManager.prefs);
    _botChatStore =
        widget.botChatStore ?? MissionBotChatStore(widget.connManager.prefs);
    final injectedAssets = widget.profileAssetsGateway;
    if (injectedAssets != null) {
      _profileAssetsGateway = injectedAssets;
    } else {
      final lease = SharedGatewayPool.instance.acquire(widget.connection);
      _profileAssetsLease = lease;
      _profileAssetsGateway = lease.client;
      // Which bots have a desktop, asked on demand over the same socket.
      _screenAccess = BotScreenAccess.overRpc(lease.client.displayRequest);
    }
    _organizations = _organizationStore.load(widget.connection.id);
    _profileScope = ActiveProfileScope.of(
      widget.connManager,
      widget.connection.id,
    )..addListener(_onActiveProfileChanged);
    WidgetsBinding.instance.addObserver(this);
    _scheduleRosterRefresh();
    _scheduleRoomsRefresh();
    _watchRoomsLink();
    _watchLiveChanges();
    final roster = _roster = widget.rosterRegistry ?? BotRosterRegistry.shared;
    roster.hydrate(widget.connection);
    _rosterStore = roster.store(widget.connection.id)
      ..addListener(_onSharedRoster);
    _snapshotCache =
        widget.snapshotCache ??
        (widget.dataSource == null ? MissionSnapshotCache.shared : null);
    final cached = _snapshotCache?.read(widget.connection);
    if (cached != null) {
      // Paint what the user saw last time; the read below refreshes it.
      _snapshot = _withSharedRoster(cached);
      _loading = false;
      final source = _dataSource;
      if (source is MissionControlRepository) {
        source.seedHostedLogs(cached.hostedGroups);
      }
      // Open the target from the cached snapshot on the first frame instead
      // of showing Mission Control while the refresh is in flight.
      _scheduleInitialOpen(cached);
    } else {
      _showKeptBots();
    }
    unawaited(
      MissionSnapshotPrewarm.markOpened(
        widget.connManager.prefs,
        widget.connection.id,
      ),
    );
    final prewarm =
        widget.prewarm ??
        (widget.dataSource == null ? MissionSnapshotPrewarm.shared : null);
    // A background read started from Home is still in flight: wait for it
    // instead of asking the server twice. It is a fresh read, so no extra
    // refresh follows.
    final inFlight = prewarm?.claim(widget.connection);
    // A warm open revalidates quietly, like Desktop: the snapshot is the
    // first frame and no header spinner announces the background read.
    unawaited(
      _load(
        refresh: cached != null,
        quiet: cached != null,
        reuse: cached == null ? inFlight : null,
      ),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // `_ownRoute` arrives through [EnclosingRoute] (see `build`):
    // `ModalRoute.of(context)` here made the whole screen rebuild in the
    // first frame of every push over it and every pop back to it.
    final service =
        widget.activeChats ??
        context.findAncestorStateOfType<HermesAppState>()?.activeChats;
    if (identical(service, _activeChats)) return;
    _activeChats?.activeIds.removeListener(_onActiveIdsChanged);
    _cancelLiveSubscriptions();
    _liveRefreshDebounce?.cancel();
    _activeChats = service;
    _activeChats?.activeIds.addListener(_onActiveIdsChanged);
    _syncLiveSubscriptions();
    if (_pendingTarget == null) {
      _rememberColdStartRoute(ColdStartRouteKind.missionControl);
    }
  }

  /// The bot roster shown is the connection's shared one: a bot created,
  /// renamed or deleted on another screen shows here at once, and a load
  /// that started before that change cannot bring the old roster back.
  /// Until a live read lands, the edits confirmed so far are replayed on
  /// the roster this screen already shows (its cached snapshot).
  MissionBackendSnapshot _withSharedRoster(MissionBackendSnapshot snapshot) {
    final store = _rosterStore;
    final profiles = store.isLive
        ? store.profiles
        : _roster.withPendingMutations(widget.connection.id, snapshot.profiles);
    if (identical(profiles, snapshot.profiles)) return snapshot;
    return MissionBackendSnapshot(
      profiles: profiles,
      sessions: snapshot.sessions,
      board: snapshot.board,
      profilesCapability: snapshot.profilesCapability,
      sessionsCapability: snapshot.sessionsCapability,
      kanbanCapability: snapshot.kanbanCapability,
      hostedGroups: snapshot.hostedGroups,
      hostedGroupsCapability: snapshot.hostedGroupsCapability,
      failures: snapshot.failures,
      loadedAt: snapshot.loadedAt,
      activeSessions: snapshot.activeSessions,
      activeSessionsObservedAt: snapshot.activeSessionsObservedAt,
      activeSessionsAuthoritative: snapshot.activeSessionsAuthoritative,
    );
  }

  void _onSharedRoster() {
    final current = _snapshot;
    if (_disposed || !mounted || current == null) return;
    final next = _withSharedRoster(current);
    if (!identical(next, current)) setState(() => _snapshot = next);
  }

  void _onActiveProfileChanged() {
    if (_disposed || !mounted) return;
    unawaited(_load(refresh: _snapshot != null, quiet: true));
  }

  @override
  void dispose() {
    _profileScope.removeListener(_onActiveProfileChanged);
    _rosterStore.removeListener(_onSharedRoster);
    _disposed = true;
    _live.remove(this);
    _rosterTimer?.cancel();
    _roomsTimer?.cancel();
    _roomsLink?.removeListener(_onRoomsLink);
    _eventRefreshTimer?.cancel();
    unawaited(_liveChangeSubscription?.cancel());
    _liveChangeSubscription = null;
    _rosterSearchOpen.dispose();
    _statusRevision.dispose();
    _screenAccess?.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _activeChats?.activeIds.removeListener(_onActiveIdsChanged);
    _cancelLiveSubscriptions();
    _kanbanRefreshDebounce?.cancel();
    _kanbanReconnectTimer?.cancel();
    unawaited(_kanbanSubscription?.cancel());
    _kanbanSubscription = null;
    final last = _snapshot;
    if (last != null) _snapshotCache?.write(widget.connection, last);
    _profileAvatarCache?.clear();
    _profileAssetsLease?.release();
    if (widget.dataSource == null) _dataSource.close();
    _surfaceCoordinator.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _surfaceCoordinator.handleLifecycle(state);
    switch (state) {
      case AppLifecycleState.resumed:
        // The roster tick sleeps in background; the resume load below is the
        // refresh, so the next tick comes a full interval later.
        if (_rosterTimer == null) _scheduleRosterRefresh();
        if (_roomsTimer == null) _scheduleRoomsRefresh();
        if (!_lifecyclePaused) return;
        _lifecyclePaused = false;
        _kanbanReconnectDelay = const Duration(seconds: 3);
        unawaited(_load(refresh: true));
      case AppLifecycleState.inactive:
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        if (state != AppLifecycleState.inactive) {
          _rosterTimer?.cancel();
          _rosterTimer = null;
          _roomsTimer?.cancel();
          _roomsTimer = null;
        }
        _lifecyclePaused = true;
        _kanbanRefreshDebounce?.cancel();
        _kanbanReconnectTimer?.cancel();
        unawaited(_kanbanSubscription?.cancel());
        _kanbanSubscription = null;
    }
  }

  final _statusRevision = ValueNotifier<int>(0);

  /// Header search toggle of the Bots roster.
  final _rosterSearchOpen = ValueNotifier<bool>(false);

  /// Roster refresh while visible (spec 070 plan: roster every 30 s).
  ///
  /// Without healthy live change events every tick is a full reload, as
  /// before. With them (see [MissionLiveRefreshDataSource]) a tick only
  /// refreshes the roster and the rooms that moved while something is shown
  /// as active, and a full reload runs every [liveBackstopInterval].
  static const rosterRefreshInterval = Duration(seconds: 30);

  /// Full reload backstop while change events are healthy.
  static const liveBackstopInterval = Duration(seconds: 120);

  /// Minimum gap between event-driven partial refreshes: `sessions.changed`
  /// fires every 2 s during a turn, and a refresh per event would cost more
  /// than the old 30 s reload. The first event after a quiet gap refreshes
  /// at once; later ones coalesce into one trailing refresh.
  static const liveEventRefreshGap = Duration(seconds: 30);
  Timer? _rosterTimer;

  /// The room list is read again this often while it is on screen, as
  /// Hermes Desktop re-reads it (`canonical-group-registry.tsx`
  /// `useGatewayGroupRooms`: `refetchInterval: 10_000`, `retry: false`):
  /// `groups.list` only, never a room's state or log.
  static const roomsRefreshInterval = Duration(seconds: 10);
  Timer? _roomsTimer;
  bool _roomsInFlight = false;

  /// Moves whenever a room action starts or ends: a list read that started
  /// before it may predate what the action changed, so it is not shown.
  int _roomsEpoch = 0;
  int _hostedMutations = 0;

  /// Rooms disbanded from this screen. A list read that started before the
  /// disband never shows them again; each is forgotten once a list read no
  /// longer has it (`canonical-group-registry.tsx`
  /// `$disbandedGatewayRooms`).
  final Set<String> _disbandedRooms = {};

  MissionHostedRoomsLinkSource? _roomsLinkSource;
  Listenable? _roomsLink;
  bool _roomsLinkWasUp = false;

  void _scheduleRoomsRefresh() {
    _roomsTimer?.cancel();
    _roomsTimer = Timer.periodic(roomsRefreshInterval, (_) {
      if (_refreshAllowed) unawaited(_refreshRooms());
    });
  }

  /// The socket coming back up reads the list at once, as Desktop's rooms
  /// query does when its gateway reopens (always stale, enabled only while
  /// the gateway is open).
  void _watchRoomsLink() {
    final source = _dataSource;
    if (source is! MissionHostedRoomsLinkSource) return;
    final link = source as MissionHostedRoomsLinkSource;
    _roomsLinkSource = link;
    _roomsLinkWasUp = link.roomsLinkUp;
    _roomsLink = link.roomsLink..addListener(_onRoomsLink);
  }

  void _onRoomsLink() {
    final up = _roomsLinkSource?.roomsLinkUp ?? false;
    final cameUp = up && !_roomsLinkWasUp;
    _roomsLinkWasUp = up;
    if (cameUp && _refreshAllowed) unawaited(_refreshRooms());
  }

  /// `groups.capabilities` + `groups.list` again, shown in place of the
  /// rooms on screen. A failed read keeps the last good list and says
  /// nothing: «the roster shows rooms, never a transport error»
  /// (`canonical-group-registry.tsx`). A read that started before a full
  /// load or a room action is dropped; the next one shows what it missed.
  Future<void> _refreshRooms() async {
    final source = _liveSource;
    final previous = _snapshot;
    if (!mounted ||
        _disposed ||
        source == null ||
        previous == null ||
        previous.hostedGroups.capabilities == null ||
        previous.hostedGroupsCapability == MissionCapabilityState.unsupported ||
        _roomsInFlight ||
        _loading ||
        _refreshing ||
        _partialInFlight ||
        _hostedMutations > 0) {
      return;
    }
    _roomsInFlight = true;
    final generation = _loadGeneration;
    final epoch = _roomsEpoch;
    try {
      final rooms = await source.refreshHostedGroups(previous.hostedGroups);
      final current = _snapshot;
      if (!mounted ||
          _disposed ||
          current == null ||
          generation != _loadGeneration ||
          epoch != _roomsEpoch ||
          _hostedMutations > 0) {
        return;
      }
      final next = _withHostedGroups(
        current,
        _hidingDisbanded(rooms),
        listed: true,
      );
      setState(() => _snapshot = next);
      _snapshotCache?.write(widget.connection, next);
      _statusRevision.value++;
    } catch (_) {
      // Kept as shown; the next tick reads again.
    } finally {
      _roomsInFlight = false;
    }
  }

  /// [snapshot] with [hosted] as its rooms. [listed]: [hosted] is a list
  /// read that answered, so the rooms are available again.
  MissionBackendSnapshot _withHostedGroups(
    MissionBackendSnapshot snapshot,
    HostedGroupsSnapshot hosted, {
    bool listed = false,
  }) => MissionBackendSnapshot(
    profiles: snapshot.profiles,
    sessions: snapshot.sessions,
    board: snapshot.board,
    profilesCapability: snapshot.profilesCapability,
    sessionsCapability: snapshot.sessionsCapability,
    kanbanCapability: snapshot.kanbanCapability,
    hostedGroups: hosted,
    hostedGroupsCapability: listed
        ? MissionCapabilityState.available
        : snapshot.hostedGroupsCapability,
    failures: listed
        ? ({...snapshot.failures}..remove('hostedGroups'))
        : snapshot.failures,
    loadedAt: snapshot.loadedAt,
    activeSessions: snapshot.activeSessions,
    activeSessionsObservedAt: snapshot.activeSessionsObservedAt,
    activeSessionsAuthoritative: snapshot.activeSessionsAuthoritative,
  );

  /// [listed] (a list read that answered) without the rooms disbanded from
  /// this screen; a room the list no longer has is forgotten here.
  HostedGroupsSnapshot _hidingDisbanded(HostedGroupsSnapshot listed) {
    if (_disbandedRooms.isEmpty) return listed;
    final ids = {for (final room in listed.rooms) room.roomId};
    _disbandedRooms.removeWhere((id) => !ids.contains(id));
    if (_disbandedRooms.isEmpty) return listed;
    final rooms = <HostedGroupRoom>[];
    final logs = <HostedGroupLogPage?>[];
    for (var i = 0; i < listed.rooms.length; i++) {
      final room = listed.rooms[i];
      if (_disbandedRooms.contains(room.roomId)) continue;
      rooms.add(room);
      logs.add(listed.logAt(i));
    }
    return HostedGroupsSnapshot(
      capabilities: listed.capabilities,
      rooms: List.unmodifiable(rooms),
      logs: List.unmodifiable(logs),
      driverStatuses: Map.unmodifiable({
        for (final entry in listed.driverStatuses.entries)
          if (!_disbandedRooms.contains(entry.key)) entry.key: entry.value,
      }),
      driverReadAt: Map.unmodifiable({
        for (final entry in listed.driverReadAt.entries)
          if (!_disbandedRooms.contains(entry.key)) entry.key: entry.value,
      }),
      unreadableRooms: listed.unreadableRooms,
    );
  }

  /// The connection's global events for an open room (`groups.changed`),
  /// or null without a live channel.
  Stream<TuiGatewayEvent>? _roomPushes() {
    try {
      return _liveSource?.watchLiveChanges();
    } catch (_) {
      return null;
    }
  }

  /// Back on the room list from a room: its row shows what the room's view
  /// read meanwhile (see [MissionControlRepository.withPublishedReads]).
  void _showPublishedRoomReads() {
    final source = _dataSource;
    final current = _snapshot;
    if (source is! MissionControlRepository ||
        current == null ||
        !mounted ||
        _disposed) {
      return;
    }
    final hosted = source.withPublishedReads(current.hostedGroups);
    if (identical(hosted, current.hostedGroups)) return;
    final next = _withHostedGroups(current, hosted);
    setState(() => _snapshot = next);
    _snapshotCache?.write(widget.connection, next);
    _statusRevision.value++;
  }

  StreamSubscription<TuiGatewayEvent>? _liveChangeSubscription;

  /// The live channel delivered no error since the last full reload. A
  /// dropped socket loses events, so the screen polls until a full reload
  /// (which reconnects) proves the stream again.
  bool _liveChangesOk = false;
  bool _partialInFlight = false;

  /// A change event arrived while the screen was covered, paused or within
  /// [liveEventRefreshGap] of the last partial refresh.
  bool _liveChangeDirty = false;

  /// The last applied snapshot showed activity ([_showsActivity]).
  bool _activityPainted = false;

  /// Roster ticks since the last full reload (the backstop counts these).
  int _ticksSinceFullLoad = 0;

  /// A change event arrived while a full read was in flight.
  bool _changeDuringLoad = false;

  /// Running for [liveEventRefreshGap] after each partial refresh.
  Timer? _eventRefreshTimer;

  MissionLiveRefreshDataSource? get _liveSource {
    final source = _dataSource;
    return source is MissionLiveRefreshDataSource
        ? source as MissionLiveRefreshDataSource
        : null;
  }

  /// Kanban has its own stream; while it is reconnecting the board (and a
  /// "running" task) is only refreshed by the full reload.
  bool get _liveChangesHealthy =>
      _liveChangesOk &&
      _liveChangeSubscription != null &&
      !(_kanbanReconnectTimer?.isActive ?? false) &&
      (_liveSource?.liveChangesHealthy ?? false);

  bool get _refreshAllowed =>
      !_disposed &&
      mounted &&
      !_lifecyclePaused &&
      _ownRoute?.isCurrent != false;

  void _scheduleRosterRefresh() {
    _rosterTimer?.cancel();
    _rosterTimer = Timer.periodic(rosterRefreshInterval, (_) {
      if (!_refreshAllowed) return;
      if (_loading || _refreshing || _partialInFlight) return;
      if (!_liveChangesHealthy) {
        unawaited(_load(refresh: true));
        return;
      }
      _ticksSinceFullLoad++;
      if (_ticksSinceFullLoad * rosterRefreshInterval.inSeconds >=
          liveBackstopInterval.inSeconds) {
        unawaited(_load(refresh: true));
        return;
      }
      // Also once more after activity was last painted: a worker that
      // just went stale must repaint as idle, never stay "working".
      if (_liveChangeDirty || _activityPainted || _showsActivity()) {
        unawaited(_refreshPartial());
      }
    });
  }

  void _watchLiveChanges() {
    final source = _liveSource;
    if (source == null) return;
    final Stream<TuiGatewayEvent>? events;
    try {
      events = source.watchLiveChanges();
    } catch (_) {
      return;
    }
    if (events == null) return;
    _liveChangeSubscription = events.listen(
      _onLiveChange,
      onError: (Object _) {
        _liveChangesOk = false;
        _eventRefreshTimer?.cancel();
        _eventRefreshTimer = null;
      },
    );
  }

  void _onLiveChange(TuiGatewayEvent event) {
    if (event.type != 'sessions.changed') return;
    if (_loading || _refreshing) {
      // The full read on the wire may predate this change: read the roster
      // again once it lands instead of waiting for the backstop.
      _changeDuringLoad = true;
      return;
    }
    if (!_liveChangesOk) {
      // First event after a dropped socket: the stream is back but events
      // were lost meanwhile, so reload everything now. Without
      // `change_events` the 30 s tick stays in charge (no reload storm).
      if (_refreshAllowed &&
          !_loading &&
          !_refreshing &&
          (_liveSource?.liveChangesHealthy ?? false)) {
        unawaited(_load(refresh: true));
      }
      return;
    }
    if (!_refreshAllowed ||
        _eventRefreshTimer != null ||
        _partialInFlight ||
        _loading ||
        _refreshing) {
      // Read once the gap closes (or by the next tick / resume).
      _liveChangeDirty = true;
      return;
    }
    unawaited(_refreshPartial());
  }

  void _armEventRefreshGap() {
    _eventRefreshTimer?.cancel();
    _eventRefreshTimer = Timer(liveEventRefreshGap, () {
      _eventRefreshTimer = null;
      if (_refreshAllowed && _liveChangeDirty && _liveChangesHealthy) {
        unawaited(_refreshPartial());
      }
    });
  }

  /// Anything on screen that a later server read could turn idle: such a
  /// state must keep refreshing so it never stays stale.
  bool _showsActivity() {
    final snapshot = _snapshot;
    if (snapshot == null) return false;
    for (final status in snapshot.hostedGroups.driverStatuses.values) {
      if (status.running || status.working || status.blocked) return true;
      if (status.needsUser) return true;
    }
    final now = DateTime.now();
    for (final profile in snapshot.profiles) {
      if (BotPresence.workerIsFresh(profile.workerSession, now)) return true;
    }
    return false;
  }

  /// Roster (`profiles.list` + sessions) and only the rooms that moved,
  /// merged into the shown snapshot. Kanban keeps its own event stream.
  Future<void> _refreshPartial() async {
    final source = _liveSource;
    final previous = _snapshot;
    if (source == null || previous == null || _partialInFlight) return;
    if (_loading || _refreshing) return;
    _partialInFlight = true;
    _liveChangeDirty = false;
    _armEventRefreshGap();
    final generation = ++_loadGeneration;
    final refreshRooms =
        previous.hostedGroupsCapability == MissionCapabilityState.available &&
        previous.hostedGroups.capabilities != null;
    try {
      final roomsFuture = refreshRooms
          ? source.refreshHostedGroups(previous.hostedGroups)
          : Future.value(previous.hostedGroups);
      // Settle both before awaiting either, so a failed room read never
      // surfaces as an unhandled error while the roster is pending.
      final roomsResult = roomsFuture.then<Object>(
        (value) => value,
        onError: (Object error) => _PartialRoomsFailure(error),
      );
      final roster = await source.loadRoster();
      final rooms = await roomsResult;
      if (!mounted || generation != _loadGeneration) return;
      if (rooms is _PartialRoomsFailure) {
        // Capability generation, authority or coherence moved: only a full
        // reload may decide what the rooms show now.
        _partialInFlight = false;
        unawaited(_load(refresh: true));
        return;
      }
      final failures = {...previous.failures}
        ..remove('profiles')
        ..remove('sessions');
      if (roster.profilesError case final error?) failures['profiles'] = error;
      if (roster.sessionsError case final error?) failures['sessions'] = error;
      final snapshot = _withSharedRoster(
        _retainLastGoodSources(
          MissionBackendSnapshot(
            profiles: roster.profiles,
            sessions: roster.sessions,
            board: previous.board,
            profilesCapability: roster.profilesCapability,
            sessionsCapability: roster.sessionsCapability,
            kanbanCapability: previous.kanbanCapability,
            hostedGroups: rooms as HostedGroupsSnapshot,
            hostedGroupsCapability: previous.hostedGroupsCapability,
            failures: failures,
            loadedAt: DateTime.now(),
            activeSessions: roster.activeSessions,
            activeSessionsObservedAt: roster.activeSessionsObservedAt,
            activeSessionsAuthoritative: roster.activeSessionsAuthoritative,
          ),
        ),
      );
      setState(() => _snapshot = snapshot);
      _activityPainted = _showsActivity();
      _snapshotCache?.write(widget.connection, snapshot);
      _statusRevision.value++;
      _syncLiveSubscriptions();
    } catch (_) {
      // A failed partial read keeps what is shown; the next tick (or the
      // backstop) retries with a full reload if the stream is unhealthy.
    } finally {
      _partialInFlight = false;
    }
  }

  /// The full read on the wire, if any (see [_pullRefresh]).
  Future<void>? _inFlightLoad;

  /// Pull-to-refresh joins a full read already on the wire instead of
  /// starting a second one whose answer could land in either order. The
  /// pull ends when that read lands; a change seen meanwhile is still read
  /// once afterwards through [_changeDuringLoad].
  Future<void> _pullRefresh() {
    final profiles = _snapshot?.profiles;
    if (profiles != null) {
      _screenAccess?.refresh([for (final p in profiles) botScreenProfile(p)]);
    }
    final source = _dataSource;
    if (source is MissionControlRepository) source.retryConnection();
    final inFlight = _inFlightLoad;
    if (inFlight == null) return _load(refresh: true);
    if (_quietRefresh && mounted) setState(() => _quietRefresh = false);
    return inFlight;
  }

  /// [quiet] keeps the header spinner off for a background revalidation of
  /// what is already on screen; [_refreshing] still blocks overlapping reads.
  /// [_keptBots] at once when this process holds them, else from storage
  /// while nothing was read yet.
  void _showKeptBots() {
    final kept = ScreenSnapshots.peek(
      _keptRoster,
      widget.connection,
      _keptProfile,
    );
    if (kept != null) {
      _keptBots = kept;
      return;
    }
    final profile = _keptProfile;
    unawaited(
      ScreenSnapshots.load(_keptRoster, widget.connection, profile).then((
        kept,
      ) {
        if (kept == null ||
            !mounted ||
            _snapshot != null ||
            !_loading ||
            profile != _keptProfile) {
          return;
        }
        setState(() => _keptBots = kept);
      }),
    );
  }

  /// Keeps the names of [snapshot]'s roster, when it read one.
  void _keepBots(MissionBackendSnapshot snapshot) {
    if (snapshot.profilesCapability != MissionCapabilityState.available) {
      return;
    }
    ScreenSnapshots.save(_keptRoster, widget.connection, _keptProfile, [
      for (final profile in snapshot.profiles)
        (name: profile.name, label: profile.visibleName),
    ]);
  }

  Future<void> _load({
    bool refresh = false,
    bool quiet = false,
    Future<MissionBackendSnapshot>? reuse,
  }) {
    final run = _runLoad(refresh: refresh, quiet: quiet, reuse: reuse);
    _inFlightLoad = run;
    return run.whenComplete(() {
      if (identical(_inFlightLoad, run)) _inFlightLoad = null;
    });
  }

  Future<void> _runLoad({
    required bool refresh,
    required bool quiet,
    Future<MissionBackendSnapshot>? reuse,
  }) async {
    final generation = ++_loadGeneration;
    _quietRefresh = quiet && refresh && _snapshot != null;
    _changeDuringLoad = false;
    if (mounted) {
      setState(() {
        if (refresh && _snapshot != null) {
          _refreshing = true;
        } else {
          _loading = true;
        }
        _loadFailure = null;
      });
    }
    try {
      final incoming = reuse == null
          ? await _dataSource.load()
          : await reuse.catchError((Object _) => _dataSource.load());
      if (!mounted || generation != _loadGeneration) return;
      final source = _dataSource;
      if (reuse != null && source is MissionControlRepository) {
        // The prewarm read used its own repository: resume room logs here.
        source.seedHostedLogs(incoming.hostedGroups);
      }
      final snapshot = _withSharedRoster(_retainLastGoodSources(incoming));
      setState(() {
        _snapshot = snapshot;
        _loading = false;
        _refreshing = false;
        _keptBots = null;
      });
      _keepBots(incoming);
      _ticksSinceFullLoad = 0;
      _liveChangeDirty = false;
      _activityPainted = _showsActivity();
      // A reload over a healthy live socket makes the event stream whole
      // again; over a dropped one the screen keeps polling.
      _liveChangesOk =
          _liveChangeSubscription != null &&
          (_liveSource?.liveChangesHealthy ?? false);
      _snapshotCache?.write(widget.connection, snapshot);
      _statusRevision.value++;
      _kanbanEventCursor = incoming.board?.latestEventId ?? _kanbanEventCursor;
      _syncLiveSubscriptions();
      _subscribeKanban(incoming);
      _scheduleInitialOpen(snapshot);
      if (_changeDuringLoad) {
        _changeDuringLoad = false;
        if (_liveChangesHealthy &&
            _refreshAllowed &&
            _eventRefreshTimer == null) {
          unawaited(_refreshPartial());
        } else {
          _liveChangeDirty = true;
        }
      }
    } catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      // The failed read reflects nothing: a change seen meanwhile is still
      // owed to the roster, by the next tick or gap.
      if (_changeDuringLoad) {
        _changeDuringLoad = false;
        _liveChangeDirty = true;
      }
      setState(() {
        _loadFailure = error;
        _loading = false;
        _refreshing = false;
        // Kept names are no proof the server answers: the failure shows
        // as before.
        _keptBots = null;
      });
    }
  }

  void _scheduleInitialOpen(MissionBackendSnapshot snapshot) {
    final target = _pendingTarget;
    if (target == null) return;
    _pendingTarget = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_openInitialTarget(target, snapshot));
    });
  }

  /// A later app-level entry for this live screen (see
  /// [MissionControlScreen.openInExisting]).
  void _requestTarget(MissionControlOpenTarget target) {
    _pendingTarget = target;
    final snapshot = _snapshot;
    if (snapshot != null) _scheduleInitialOpen(snapshot);
  }

  Future<void> _pushTarget(
    MissionControlOpenTarget target,
    Route<void> route,
  ) async {
    _targetRoute = route;
    _targetKey = MissionControlScreen._targetKeyOf(target);
    final roomId = target.roomId;
    if (target.surface == MissionControlOwnedSurface.room &&
        roomId != null &&
        roomId.isNotEmpty) {
      _rememberColdStartRoute(
        ColdStartRouteKind.room,
        roomId: roomId,
        profile: target.profile,
      );
    }
    try {
      await Navigator.of(context).push(route);
    } finally {
      if (identical(_targetRoute, route)) {
        _targetRoute = null;
        _targetKey = null;
      }
      // Back on Bot Mode itself.
      if (!_disposed) {
        _rememberColdStartRoute(ColdStartRouteKind.missionControl);
      }
    }
  }

  /// cs1215: Bot Mode (or the room opened in it) is the connection's last
  /// foreground route; a cold start reopens it. Identifiers only.
  void _rememberColdStartRoute(
    ColdStartRouteKind kind, {
    String? roomId,
    String? profile,
  }) {
    final store = _activeChats?.coldStartStore;
    if (store == null) return;
    unawaited(
      store
          .rememberRoute(
            ColdStartRoute(
              kind: kind,
              connectionId: widget.connection.id,
              profile: profile ?? '',
              sessionId: '',
              roomId: roomId,
            ),
          )
          .catchError((Object _) {}),
    );
  }

  Future<void> _openInitialTarget(
    MissionControlOpenTarget target,
    MissionBackendSnapshot snapshot,
  ) async {
    switch (target.surface) {
      case MissionControlOwnedSurface.bot:
        final profile = target.profile;
        if (profile == null || profile.isEmpty) return;
        MissionAgent? agent;
        for (final candidate in _projection(snapshot).agents) {
          if (candidate.profile.name == profile) {
            agent = candidate;
            break;
          }
        }
        if (agent != null) await _openChat(agent, openTarget: target);
        return;
      case MissionControlOwnedSurface.room:
        final roomId = target.roomId;
        if (roomId == null || roomId.isEmpty) return;
        final rooms = snapshot.hostedGroups.rooms;
        final index = rooms.indexWhere((room) => room.roomId == roomId);
        if (index == -1) return;
        final capabilities = snapshot.hostedGroups.capabilities;
        final enabled = !widget.connection.readOnly;
        if (!mounted) return;
        await _pushTarget(
          target,
          MaterialPageRoute<void>(
            builder: (_) => _HostedRoomWorkspace(
              draftScope: (
                store: ChatDraftStore(widget.connManager.prefs),
                connectionId: widget.connection.id,
                profile: widget.connManager.activeProfileFor(
                  widget.connection.id,
                ),
              ),
              agents: _roomAgents,
              board: () => _snapshot?.board,
              refreshPresence: () => _load(refresh: true),
              identityFor: (room) => _snapshot?.roomIdentity(room),
              room: rooms[index],
              onRead:
                  _dataSource is MissionHostedGroupsReadDataSource &&
                      capabilities != null
                  ? _roomReads.read
                  : null,
              // Null for a room no view read in this session: the room shows
              // it loading until its first read, never as empty.
              log: snapshot.hostedGroups.logAt(index),
              copy: MissionControlCopy.of(context),
              avatarCache: _profileAvatarCache,
              changes: _roomPushes(),
              pushesLive: () => _liveSource?.liveChangesHealthy ?? false,
              localProfiles: {
                for (final profile in snapshot.profiles) profile.name: profile,
              },
              onOpenMember: _openRoomMember,
              onOpenMemberSession: _openRoomMemberSession,
              onDownloadAttachment: _roomAttachmentDownload(
                rooms[index],
                capabilities,
              ),
              fileStore: enabled
                  ? _roomFileStore(rooms[index], capabilities)
                  : null,
              canSend:
                  enabled &&
                  (capabilities?.supports(GroupMethod.send) ?? false),
              canRename:
                  enabled &&
                  (capabilities?.supports(GroupMethod.rename) ?? false),
              canStop:
                  enabled &&
                  (capabilities?.supports(GroupMethod.stop) ?? false),
              canDisband:
                  enabled &&
                  (capabilities?.supports(GroupMethod.disband) ?? false),
              canEditTeam:
                  enabled &&
                  (capabilities?.supports(GroupMethod.context) ?? false),
              canContinue:
                  enabled &&
                  (capabilities?.supports(GroupMethod.continueDiscussion) ??
                      false),
              canDiscard:
                  enabled &&
                  (capabilities?.supports(GroupMethod.discard) ?? false),
              onSend: (text, attempt) => _kickRoomWatchAfter(
                _mutateHostedGroup(
                  rooms[index],
                  (source, room, generation) => source.sendHostedGroupText(
                    room,
                    text: text,
                    attempt: attempt,
                    generation: generation,
                  ),
                ),
              ),
              onRename: (name) => _mutateHostedGroup(
                rooms[index],
                (source, room, generation) => source.renameHostedGroup(
                  room,
                  name: name,
                  generation: generation,
                ),
              ),
              onStop: () => _mutateHostedGroup(
                rooms[index],
                (source, room, generation) =>
                    source.stopHostedGroup(room, generation: generation),
              ),
              onDisband: () => _mutateHostedGroup(
                rooms[index],
                (source, room, generation) =>
                    source.disbandHostedGroup(room, generation: generation),
              ),
            ),
          ),
        );
        // Back on the room list: the room's row shows what its view read,
        // and the list itself is read again now that it is on screen.
        _showPublishedRoomReads();
        unawaited(_refreshRooms());
        return;
    }
  }

  MissionBackendSnapshot _retainLastGoodSources(
    MissionBackendSnapshot incoming,
  ) {
    final previous = _snapshot;
    if (previous == null) return incoming;
    final profilesFailed =
        incoming.failures.containsKey('profiles') &&
        incoming.profilesCapability == MissionCapabilityState.unavailable;
    final sessionsFailed =
        incoming.failures.containsKey('sessions') &&
        incoming.sessionsCapability == MissionCapabilityState.unavailable;
    final kanbanFailed =
        incoming.failures.containsKey('kanban') &&
        incoming.kanbanCapability == MissionCapabilityState.unavailable;
    final activeFailed = !incoming.activeSessionsAuthoritative;
    final hostedGroupsFailed =
        incoming.failures.containsKey('hostedGroups') &&
        incoming.hostedGroupsCapability == MissionCapabilityState.unavailable;
    return MissionBackendSnapshot(
      profiles: profilesFailed ? previous.profiles : incoming.profiles,
      sessions: sessionsFailed ? previous.sessions : incoming.sessions,
      board: kanbanFailed ? previous.board : incoming.board,
      profilesCapability: incoming.profilesCapability,
      sessionsCapability: incoming.sessionsCapability,
      kanbanCapability: incoming.kanbanCapability,
      hostedGroups: hostedGroupsFailed
          ? previous.hostedGroups
          : _hidingDisbanded(incoming.hostedGroups),
      hostedGroupsCapability: incoming.hostedGroupsCapability,
      failures: incoming.failures,
      loadedAt: incoming.loadedAt,
      // An answer without a row is authoritative about its absence and
      // replaces the rows. A failed read proves nothing: keep the last ones.
      activeSessions: activeFailed
          ? previous.activeSessions
          : incoming.activeSessions,
      activeSessionsObservedAt: activeFailed
          ? previous.activeSessionsObservedAt
          : incoming.activeSessionsObservedAt,
      activeSessionsAuthoritative: activeFailed
          ? previous.activeSessionsAuthoritative
          : incoming.activeSessionsAuthoritative,
    );
  }

  void _subscribeKanban(MissionBackendSnapshot snapshot) {
    if (_disposed ||
        _lifecyclePaused ||
        _kanbanSubscription != null ||
        snapshot.kanbanCapability != MissionCapabilityState.available) {
      return;
    }
    final events = _dataSource.watchKanban(since: _kanbanEventCursor);
    if (events == null) return;
    _kanbanSubscription = events.listen(
      (event) {
        if (event.id > _kanbanEventCursor) _kanbanEventCursor = event.id;
        _kanbanReconnectDelay = const Duration(seconds: 3);
        _kanbanRefreshDebounce?.cancel();
        _kanbanRefreshDebounce = Timer(const Duration(milliseconds: 350), () {
          if (!_disposed && !_lifecyclePaused) unawaited(_load(refresh: true));
        });
      },
      onError: (_) => _scheduleKanbanReconnect(),
      onDone: _scheduleKanbanReconnect,
      cancelOnError: true,
    );
  }

  void _scheduleKanbanReconnect() {
    if (_disposed || _lifecyclePaused) return;
    _kanbanSubscription = null;
    if (_kanbanReconnectTimer?.isActive ?? false) return;
    final delay = _kanbanReconnectDelay;
    final nextSeconds = (delay.inSeconds * 2).clamp(3, 60);
    _kanbanReconnectDelay = Duration(seconds: nextSeconds);
    _kanbanReconnectTimer = Timer(delay, () {
      _kanbanReconnectTimer = null;
      final snapshot = _snapshot;
      if (snapshot != null) _subscribeKanban(snapshot);
    });
  }

  void _onActiveIdsChanged() {
    _syncLiveSubscriptions();
    _scheduleLiveRefresh();
  }

  void _syncLiveSubscriptions() {
    final service = _activeChats;
    if (service == null) return;
    final current = _resolveActiveChats(service).toSet();
    for (final entry in _liveSubscriptions.entries.toList()) {
      if (current.contains(entry.key)) continue;
      unawaited(entry.value.cancel());
      _liveSubscriptions.remove(entry.key);
    }
    for (final chat in current) {
      if (_liveSubscriptions.containsKey(chat)) continue;
      _liveSubscriptions[chat] = chat.changes.listen(
        (_) => _scheduleLiveRefresh(),
      );
    }
  }

  // Huella de todo lo que el build lee de los chats vivos (ver `_liveChats`,
  // `_missionPhase` y `_approvalRoute`), capturada en el último build.
  //
  // `chat.changes` emite en cada token del stream; con el debounce de 80 ms
  // eso eran ~12 reconstrucciones por segundo de TODO Mission Control
  // (proyección, ordenación del roster, las dos pestañas del IndexedStack)
  // mientras cualquier bot escribía, aunque en pantalla no cambiara nada: la
  // fase, la aprobación pendiente o el título solo cambian en transiciones.
  // Se repinta únicamente cuando alguno de esos campos, o el conjunto de
  // chats vivos, difiere de lo ya pintado.
  List<Object?>? _renderedLiveFingerprint;

  List<Object?> _liveFingerprint() {
    final service = _activeChats;
    if (service == null) return const [];
    return [
      for (final chat in _resolveActiveChats(service)) ...[
        chat,
        chat.state,
        chat.activityKind,
        chat.pendingApproval,
        chat.sessionTitle,
        chat.sessionId,
        chat.storedSessionId,
        chat.sessionProfile,
        chat.safeActiveSubagentCount,
      ],
    ];
  }

  void _scheduleLiveRefresh() {
    if (_disposed || !mounted) return;
    _liveRefreshDebounce?.cancel();
    _liveRefreshDebounce = Timer(const Duration(milliseconds: 80), () {
      if (_disposed || !mounted) return;
      if (listEquals(_liveFingerprint(), _renderedLiveFingerprint)) return;
      setState(() {});
      _statusRevision.value++;
    });
  }

  void _cancelLiveSubscriptions() {
    for (final subscription in _liveSubscriptions.values) {
      unawaited(subscription.cancel());
    }
    _liveSubscriptions.clear();
  }

  Iterable<ActiveChat> _resolveActiveChats(ActiveChatService service) =>
      missionActiveChats(
        service,
        widget.connection.id,
        _snapshot?.sessions ?? const <Session>[],
      );

  List<MissionLiveChat> _liveChats() {
    final service = _activeChats;
    if (service == null) return const [];
    return missionLiveChats(
      service,
      widget.connection.id,
      _snapshot?.sessions ?? const <Session>[],
    );
  }

  MissionLivePhase _missionPhase(ActiveChat chat) => missionPhaseOf(chat);

  MissionProjection _projection(MissionBackendSnapshot snapshot) =>
      MissionProjector.build(
        snapshot: snapshot,
        liveChats: _liveChats(),
        organization: _selectedOrganization,
      );

  List<MissionAgent> _roomAgents() => _snapshot == null
      ? const []
      : MissionProjector.build(
          snapshot: _snapshot!,
          liveChats: _liveChats(),
        ).agents;

  Future<void> _saveBotRosterMeta(
    MissionAgent agent, {
    bool? hidden,
    bool? pinned,
  }) async {
    if (widget.connection.readOnly) return;
    final copy = MissionControlCopy.of(context);
    try {
      // ui_meta['hermes-bots'] read-modify-write, Desktop keys (T208).
      final gateway = _botProfileGateway;
      if (gateway != null) {
        final writer = BotRosterMetaWriter(gateway);
        if (pinned != null) await writer.setPinned(agent.profile.name, pinned);
        if (hidden != null) await writer.setHidden(agent.profile.name, hidden);
      } else {
        await _profileAssetsGateway.saveProfileBotMeta(
          profile: agent.profile.name,
          hidden: hidden,
          pinned: pinned,
        );
      }
      // Confirmed by the server: every screen shows it now, and a read that
      // was already on the wire cannot bring the old flag back.
      _roster.profileMetaChanged(widget.connection.id, agent.profile.name, {
        'hidden': ?hidden,
        'pinned': ?pinned,
      });
      if (!mounted) return;
      await _load(refresh: true);
    } catch (error) {
      debugPrint(
        'Mission Control: could not update Bot roster metadata for '
        '${agent.profile.name}: $error',
      );
      if (!mounted) return;
      HermesNotice.of(context).showSnackBar(
        SnackBar(content: Text(copy.botRosterUpdateFailed)),
        kind: HermesNoticeKind.error,
      );
    }
  }

  BotProfileGateway? get _botProfileGateway =>
      widget.botProfileGateway ??
      (_profileAssetsGateway is BotProfileGateway
          ? _profileAssetsGateway as BotProfileGateway
          : null);
  bool _sectionBusy = false;

  Future<void> _applySections(
    Map<String, BotSectionChange> changes, {
    bool deletion = false,
    Map<String, BotSectionChange>? undo,
  }) async {
    final gateway = _botProfileGateway;
    if (gateway == null || widget.connection.readOnly || _sectionBusy) return;
    setState(() => _sectionBusy = true);
    // Sections live in ui_meta (sectionId/sectionName) like Desktop's
    // user-sections.ts; every write drops the legacy `chat` pointer.
    final writer = BotRosterMetaWriter(gateway);
    final failed = <String, BotSectionChange>{};
    for (final entry in changes.entries) {
      try {
        await writer.setSection(
          entry.key,
          id: entry.value.id,
          name: entry.value.name,
        );
      } catch (_) {
        failed[entry.key] = entry.value;
      }
    }
    final result = (failed: failed);
    if (!mounted) return;
    setState(() => _sectionBusy = false);
    await _load(refresh: true);
    if (!mounted) return;
    final strings = Strings.of(context);
    if (result.failed.isNotEmpty) {
      HermesNotice.of(context).showSnackBar(
        SnackBar(
          content: Text(
            strings.botSectionPartial(result.failed.keys.join(', ')),
          ),
          action: SnackBarAction(
            label: strings.botRetry,
            onPressed: () =>
                _applySections(result.failed, deletion: deletion, undo: undo),
          ),
        ),
        kind: HermesNoticeKind.warning,
      );
    } else if (deletion && undo != null) {
      HermesNotice.of(context).showSnackBar(
        SnackBar(
          content: Text(strings.botSectionDeleted),
          action: SnackBarAction(
            label: strings.botUndo,
            onPressed: () => _applySections(undo),
          ),
        ),
        kind: HermesNoticeKind.success,
      );
    }
  }

  Future<void> _moveBotToSection([AgentProfile? profile]) async {
    if (_sectionBusy ||
        _botProfileGateway == null ||
        widget.connection.readOnly) {
      return;
    }
    final profiles = _snapshot?.profiles ?? const <AgentProfile>[];
    if (profile != null && !profiles.any((p) => identical(p, profile))) return;
    final changes = await chooseBotSection(context, profiles, bot: profile);
    if (changes != null && mounted) await _applySections(changes);
  }

  Future<void> _sectionMenu(String sectionId, String sectionName) async {
    if (_sectionBusy || widget.connection.readOnly) return;
    final action = await showHermesFloatingSurface<String>(
      context: context,
      builder: (context) {
        final s = Strings.of(context);
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(s.botSectionRename),
              leading: const Icon(HIcons.edit_outlined),
              onTap: () => Navigator.pop(context, 'rename'),
            ),
            ListTile(
              title: Text(s.botSectionDelete),
              leading: const Icon(HIcons.delete_outline),
              onTap: () => Navigator.pop(context, 'delete'),
            ),
          ],
        );
      },
    );
    if (action == null || !mounted) return;
    final profiles = _snapshot?.profiles ?? const <AgentProfile>[];
    if (action == 'rename') {
      final name = await botSectionNameDialog(context, initial: sectionName);
      if (name == null || !mounted) return;
      await _applySections(
        BotSectionService.members(
          profiles,
          sectionId,
          BotSectionChange(sectionId, name),
        ),
      );
    } else {
      final undo = <String, BotSectionChange>{
        for (final profile in profiles)
          if (profile.botSectionId == sectionId)
            profile.name: BotSectionChange(
              sectionId,
              profile.botSectionName ?? sectionName,
            ),
      };
      await _applySections(
        BotSectionService.members(
          profiles,
          sectionId,
          const BotSectionChange(null, null),
        ),
        deletion: true,
        undo: undo,
      );
    }
  }

  Future<void> _openRecentSession(MissionAgent agent) async {
    final recent = agent.profile.lastSession;
    if (recent == null) {
      await _openChat(agent);
      return;
    }
    final session = Session(
      id: recent.id,
      title: recent.title,
      profile: agent.profile.name,
      isDefaultProfile: agent.profile.isDefault,
      model: agent.profile.model,
      source: 'desktop',
      messageCount: recent.messageCount,
      isActive: true,
      preview: recent.preview,
      startedAt: recent.startedAt ?? 0,
    );
    final observer = widget.botChatOpenObserver;
    if (observer != null) {
      observer(session);
      return;
    }
    await openChatFromSection<void>(
      context,
      builder: (_) => ChatScreen(
        connection: widget.connection,
        session: session,
        initialStoredSessionId: recent.id,
      ),
    );
  }

  Future<void> _duplicateBot(MissionAgent agent) async {
    final gateway = _botProfileGateway;
    if (gateway == null || widget.connection.readOnly || _sectionBusy) return;
    setState(() => _sectionBusy = true);
    try {
      final name = await gateway.duplicateBotProfile(agent.profile.name);
      if (!mounted) return;
      HermesNotice.of(context).showSnackBar(
        SnackBar(content: Text(Strings.of(context).botDuplicated(name))),
        kind: HermesNoticeKind.success,
      );
    } on BotDuplicateIncomplete catch (error) {
      if (mounted) {
        final strings = Strings.of(context);
        HermesNotice.of(context).showSnackBar(
          SnackBar(
            content: Text(strings.botDuplicateIncomplete(error.name)),
            action: SnackBarAction(
              label: strings.botRetry,
              onPressed: () => _duplicateBot(agent),
            ),
          ),
          kind: HermesNoticeKind.warning,
        );
      }
    } catch (_) {
      if (mounted) {
        HermesNotice.of(context).showSnackBar(
          SnackBar(content: Text(Strings.of(context).botProfileFailed)),
          kind: HermesNoticeKind.error,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _sectionBusy = false);
        await _load(refresh: true);
      }
    }
  }

  Future<void> _editOrganization([MissionOrganization? existing]) async {
    if (widget.connection.readOnly) return;
    final result = await showHermesFloatingSurface<_OrganizationDraft>(
      context: context,
      surfaceKey: const ValueKey('mission-organization-editor'),
      maxWidth: 540,
      maxHeightFactor: 0.9,
      builder: (context) => _OrganizationEditor(
        copy: MissionControlCopy.of(context),
        profiles: _snapshot?.profiles ?? const [],
        existing: existing,
      ),
    );
    if (result == null) return;
    final saved = await _organizationStore.save(
      connectionId: widget.connection.id,
      name: result.name,
      profileNames: result.profileNames,
      managerProfile: result.managerProfile,
      existing: existing,
    );
    if (!mounted) return;
    setState(() {
      _organizations = _organizationStore.load(widget.connection.id);
      _selectedOrganizationId = saved.id;
    });
  }

  Future<void> _deleteOrganization(MissionOrganization organization) async {
    if (widget.connection.readOnly) return;
    final copy = MissionControlCopy.of(context);
    final confirmed = await showHermesDialog<bool>(
      context: context,
      title: copy.deleteOrganizationTitle,
      message: copy.deleteOrganizationBody,
      actions: [
        HermesDialogAction(
          label: copy.cancel,
          value: false,
          style: HermesDialogActionStyle.cancel,
        ),
        HermesDialogAction(
          label: copy.delete,
          value: true,
          style: HermesDialogActionStyle.destructive,
        ),
      ],
    );
    if (confirmed != true) return;
    await _organizationStore.delete(widget.connection.id, organization.id);
    if (!mounted) return;
    setState(() {
      _organizations = _organizationStore.load(widget.connection.id);
      if (_selectedOrganizationId == organization.id) {
        _selectedOrganizationId = null;
      }
    });
  }

  /// Opens the agent's canonical Bot Chat, writable like any other chat.
  /// [bornChatId] is the one just created with a new bot.
  Future<void> _openChat(
    MissionAgent agent, {
    MissionControlOpenTarget? openTarget,
    String? bornChatId,
  }) async {
    if (_bornBot == agent.profile.name) return;
    // Desktop's resolution (`canonical-chat.ts` findExistingCanonicalChat):
    // the exact title lookup, a probe of the roster's pointer when it comes
    // back empty, and never a new chat when the registry cannot be confirmed.
    // The local pin counts only on a gateway that cannot title a session.
    var target = BotChatTarget.create();
    if (bornChatId == null) {
      final lookup =
          widget.botChatTitleLookup ??
          (_profileAssetsGateway is BotChatTitleLookup
              ? _profileAssetsGateway as BotChatTitleLookup
              : null);
      final probe = switch (lookup) {
        final BotChatRegistryProbe p => p,
        _ => null,
      };
      final readOnly = widget.connection.readOnly;
      final BotChatResolution resolved;
      try {
        resolved = await resolveCanonicalBotChat(
          agent.profile,
          lookup: lookup,
          probe: probe,
          legacyPin: readOnly
              ? null
              : () => _botChatStore.load(
                  widget.connection.id,
                  agent.profile.name,
                ),
        );
      } on BotChatRegistryUnconfirmed catch (error) {
        // Fail closed: creating now could fork an existing canonical row.
        debugPrint(
          'Mission Control: Bot Chat registry not confirmed for '
          '${agent.profile.name}: ${error.cause}',
        );
        _showBotChatPinUnavailable();
        return;
      }
      target = resolved.target;
      if (resolved.retirePin && !readOnly) {
        try {
          await _botChatStore.clear(
            connectionId: widget.connection.id,
            profile: agent.profile.name,
          );
        } catch (error) {
          debugPrint(
            'Mission Control: could not retire the local Bot Chat pin '
            'for ${agent.profile.name}: $error',
          );
        }
      }
    }
    if (!mounted) return;
    final pinnedId = bornChatId ?? target.sessionId;
    final source = bornChatId == null
        ? target.chatSource
        : 'bot-mode-canonical';
    final session = Session(
      id: 'mob-bot-${agent.profile.name}',
      lineageRootId: pinnedId,
      title: 'Bot Chat',
      model: agent.profile.model.isEmpty ? 'hermes-agent' : agent.profile.model,
      source: source,
      messageCount: pinnedId == null ? 0 : 1,
      isActive: true,
      preview: '',
      startedAt: pinnedId == null
          ? DateTime.now().millisecondsSinceEpoch.toDouble() / 1000
          : 0,
      profile: agent.profile.name,
      isDefaultProfile: agent.profile.isDefault,
    );
    final observer = widget.botChatOpenObserver;
    if (observer != null) {
      observer(session);
    } else {
      await _pushTarget(
        openTarget ??
            MissionControlOpenTarget.bot(
              sessionId: pinnedId ?? '',
              profile: agent.profile.name,
            ),
        MaterialPageRoute<void>(
          builder: (_) => buildBotChatDestination(
            connection: widget.connection,
            session: session,
            initialStoredSessionId: pinnedId,
            profile: agent.profile,
            avatarCache: _profileAvatarCache,
          ),
        ),
      );
    }
    // Refresh after the route closes so the next read uses current metadata.
    if (mounted) await _load(refresh: true);
  }

  void _showBotChatPinUnavailable() {
    if (!mounted) return;
    HermesNotice.of(context).showSnackBar(
      SnackBar(
        content: Text(Strings.of(context).missionBotChatMetadataUnavailable),
      ),
      kind: HermesNoticeKind.warning,
    );
  }

  MissionAgent _currentAgent(MissionAgent agent) =>
      _roomAgents()
          .where((a) => a.profile.name == agent.profile.name)
          .firstOrNull ??
      agent;

  BotModelGateway? get _botModelGateway =>
      widget.botModelGateway ??
      (_profileAssetsGateway is BotModelGateway
          ? _profileAssetsGateway as BotModelGateway
          : null);

  /// Live **Now** items of a bot (spec 070 S4), server evidence only:
  /// fresh worker session, the bot's live chats, and hosted rooms where its
  /// seat works or needs the user. Stop is offered where the server allows
  /// it (`session.interrupt` via the live chat, `groups.stop`).
  BotProfileData _profileData(MissionAgent original) {
    final agent = _currentAgent(original);
    final profile = agent.profile;
    final snapshot = _snapshot;
    final groups = snapshot?.hostedGroups ?? HostedGroupsSnapshot.empty;
    final now = DateTime.now();
    final strings = Strings.of(context);
    final items = <BotNowItem>[];
    final worker = profile.workerSession;
    if (worker != null &&
        BotPresence.workerIsFresh(worker, now) &&
        worker.title.trim().isNotEmpty) {
      items.add(
        BotNowItem(label: strings.botProfileWorkingOn(worker.title.trim())),
      );
    }
    final service = _activeChats;
    if (service != null) {
      for (final chat in _resolveActiveChats(service)) {
        if (Session.profileOwner(chat.sessionProfile) != profile.name) continue;
        final phase = _missionPhase(chat);
        final label = switch (phase) {
          MissionLivePhase.thinking => strings.botProfileLiveThinking,
          MissionLivePhase.working => strings.botProfileLiveWorking,
          MissionLivePhase.responding => strings.botProfileLiveReplying,
          MissionLivePhase.approvalRequired => strings.botProfileLiveApproval,
          _ => null,
        };
        if (label == null) continue;
        items.add(
          BotNowItem(
            label: label,
            detail: chat.sessionTitle,
            attention: phase == MissionLivePhase.approvalRequired,
            onStop: widget.connection.readOnly
                ? null
                : () async {
                    await chat.stopSessionWork();
                  },
          ),
        );
      }
    }
    final attention = AttentionSummary.fromSnapshot(
      groups,
      acks: SharedPreferencesRoomPrefs(widget.connManager.prefs).acksFor,
    );
    final canStop =
        !widget.connection.readOnly &&
        (groups.capabilities?.supports(GroupMethod.stop) ?? false);
    var roomCount = 0;
    for (final room in groups.rooms) {
      if (room.disbanded) continue;
      final seats = {
        for (final member in room.members)
          if (member.owner.connectionId == room.authorityGatewayId &&
              member.owner.profile == profile.name)
            member.memberId,
      };
      if (seats.isEmpty) continue;
      roomCount++;
      final needs = (attention.room(room.roomId)?.items ?? const []).any(
        (item) => seats.contains(item.memberId),
      );
      final seatWorking = BotRoomSeat.forProfile(
        profile.name,
        groups,
      ).any((seat) => seat.roomId == room.roomId && seat.running);
      if (needs) {
        items.add(
          BotNowItem(
            label: strings.botProfileNeedsYouInRoom(room.name),
            attention: true,
          ),
        );
      } else if (seatWorking) {
        items.add(
          BotNowItem(
            label: strings.botProfileWorkingInRoom(room.name),
            onStop: canStop
                ? () async {
                    await _mutateHostedGroup(
                      room,
                      (source, current, generation) => source.stopHostedGroup(
                        current,
                        generation: generation,
                      ),
                    );
                  }
                : null,
          ),
        );
      }
    }
    final live = BotLiveStatus.forAgent(agent: agent, now: now, rooms: groups);
    return BotProfileData(
      profile: profile,
      signal: BotRosterEntry.from(
        agent: agent,
        live: live,
        hasAttention: attention.forProfile(profile.name, groups).isNotEmpty,
        now: now,
      ).signal,
      now: items,
      roomCount: roomCount,
      taskCount: [
        for (final column in snapshot?.board?.columns ?? const <KanbanColumn>[])
          for (final task in column.tasks)
            if (task.assignee?.trim() == profile.name) task,
      ].length,
    );
  }

  /// The bot's profile (1.4.0): everything that is of that bot in one page.
  /// Tapping a bot opens it; Chat is a pill in its header and the card below
  /// (what the bot is doing now, rooms, duplicate, delete) is its Advanced ›
  /// «Ficha del bot» row.
  Future<void> _openProfileHub(MissionAgent agent) async {
    final name = agent.profile.name;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ProfileHubScreen(
          key: ValueKey('profile-hub-$name'),
          connection: widget.connection,
          connManager: widget.connManager,
          profile: name,
          modelGateway: _botModelGateway,
          profileGateway: _botProfileGateway,
          onChat: () => unawaited(_openChat(_currentAgent(agent))),
          onOpenBotCard: () => unawaited(_openBotProfile(agent)),
          onChanged: () => unawaited(_load(refresh: true)),
          // The editor saved: forget the cached avatar and read the roster.
          onEdited: () {
            _profileAvatarCache?.clear();
            unawaited(_load(refresh: true));
          },
        ),
      ),
    );
  }

  /// Bot profile (spec 070 S4) as a full route: the bot's card.
  Future<void> _openBotProfile(MissionAgent agent) async {
    final name = agent.profile.name;
    final readOnly = widget.connection.readOnly;
    final gateway = _botProfileGateway;
    final strings = Strings.of(context);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BotProfileScreen(
          key: ValueKey('bot-profile-$name'),
          data: () => _profileData(agent),
          refresh: _statusRevision,
          avatarCache: _profileAvatarCache,
          modelGateway: _botModelGateway,
          profileGateway: gateway,
          catalogScope: widget.connection.id,
          readOnly: readOnly,
          machineLabel: widget.connection.label,
          onChat: () => unawaited(_openChat(_currentAgent(agent))),
          onRooms: () => unawaited(_manageBotRooms(_currentAgent(agent))),
          onRoutines: () => _openRoutines(profile: name),
          // a7: without the advanced editor, still this bot's SOUL.
          onSoul: gateway == null || readOnly
              ? () => _openSoul(profile: name)
              : () => _openAdvancedSettings(name),
          onSkills: () => _openSkills(profile: name),
          onMemory: () => _openMemory(profile: name),
          onTasks: () => unawaited(_openTasks(assignee: name)),
          onEditIdentity: readOnly
              ? null
              : () =>
                    unawaited(_openProfileEditor(_currentAgent(agent).profile)),
          onScreen: _screenAccess == null
              ? null
              : () => unawaited(_openBotScreen(_currentAgent(agent).profile)),
          screenAccess: _screenAccess,
          onChanged: () => unawaited(_load(refresh: true)),
          moreActions: [
            BotProfileAction(
              key: const ValueKey('bot-profile-recent'),
              icon: HIcons.history,
              label: strings.botRecentSession,
              onTap: () => unawaited(_openRecentSession(_currentAgent(agent))),
            ),
            if (!readOnly && gateway != null) ...[
              BotProfileAction(
                key: const ValueKey('bot-profile-advanced'),
                icon: HIcons.tune,
                label: strings.botAdvanced,
                onTap: () => _openAdvancedSettings(name),
              ),
              BotProfileAction(
                key: const ValueKey('bot-profile-duplicate'),
                icon: HIcons.copy_outlined,
                label: strings.botDuplicate,
                onTap: () => unawaited(_duplicateBot(_currentAgent(agent))),
              ),
            ],
            if (!readOnly && !agent.profile.isDefault && name != 'default')
              BotProfileAction(
                key: const ValueKey('bot-profile-delete'),
                icon: HIcons.delete_outline,
                label: strings.prfDeleteTitle,
                onTap: () => unawaited(_deleteBot(name)),
              ),
          ],
        ),
      ),
    );
    if (mounted) await _load(refresh: true);
  }

  void _openAdvancedSettings(String profile) {
    final gateway = _botProfileGateway;
    if (gateway == null) return;
    unawaited(
      Navigator.of(context)
          .push<bool>(
            MaterialPageRoute(
              builder: (_) =>
                  BotProfileSettingsScreen(
                    profile: profile,
                    gateway: gateway,
                    connection: widget.connection,
                  ),
            ),
          )
          .then((saved) {
            if (saved == true && mounted) unawaited(_load(refresh: true));
          }),
    );
  }

  /// Deleting a bot deletes its profile (Desktop: "Delete bot and
  /// profile?"), with the same confirmation as Profiles and in place.
  Future<void> _deleteBot(String profile) async {
    if (widget.connection.readOnly || profile == 'default') return;
    final missionRoute = _ownRoute;
    final deleted = await deleteProfileFlow(
      context,
      connection: widget.connection,
      connManager: widget.connManager,
      profile: profile,
      rosterRegistry: _roster,
      deleteRemote: widget.profileDeleteOverride,
    );
    if (!deleted || !mounted) return;
    // Leave the deleted bot's card.
    final navigator = Navigator.of(context);
    UnsavedWorkGuard.leave(
      navigator,
      () => navigator.popUntil((route) => route == missionRoute),
    );
    await _load(refresh: true);
  }

  /// Long-press actions on a roster row (spec 070 T402): pin, section,
  /// hide and open profile, written to `ui_meta` like Desktop.
  Future<void> _openRosterActions(BotRosterEntry entry) async {
    _surfaceCoordinator.setRouteActive(false);
    final action =
        await showHermesFloatingSurface<RosterBotAction>(
          context: context,
          surfaceKey: ValueKey('roster-bot-actions-${entry.profile.name}'),
          maxWidth: 420,
          maxHeightFactor: 0.6,
          builder: (_) => RosterBotActionsSheet(
            entry: entry,
            avatarCache: _profileAvatarCache,
            canMutate: !widget.connection.readOnly,
            canSection: _botProfileGateway != null,
            screen: _screenAccess?.stateOf(botScreenProfile(entry.profile)),
          ),
        ).whenComplete(() {
          if (mounted) _surfaceCoordinator.setRouteActive(true);
        });
    if (!mounted || action == null) return;
    final agent = _currentAgent(entry.agent);
    switch (action) {
      case RosterBotAction.chat:
        await _openChat(agent);
      case RosterBotAction.togglePin:
        await _saveBotRosterMeta(agent, pinned: !agent.profile.botPinned);
      case RosterBotAction.toggleHidden:
        await _saveBotRosterMeta(agent, hidden: !agent.profile.botHidden);
      case RosterBotAction.section:
        await _moveBotToSection(agent.profile);
      case RosterBotAction.profile:
        await _openProfileHub(agent);
      case RosterBotAction.screen:
        await _openBotScreen(agent.profile);
    }
  }

  /// The bot's desktop, from the bot list and the bot's profile.
  Future<void> _openBotScreen(AgentProfile profile) => pushBotScreen(
    context,
    connection: widget.connection,
    profile: botScreenProfile(profile),
    botName: profile.botListName,
  );

  Future<void> _openRosterRoom(RoomRosterEntry entry) async {
    final snapshot = _snapshot;
    if (snapshot == null) return;
    final roomId = entry.hostedRoomId;
    if (roomId == null) return;
    await _openInitialTarget(
      MissionControlOpenTarget.room(sessionId: '', roomId: roomId),
      snapshot,
    );
  }

  Future<void> _manageBotRooms([MissionAgent? agent]) async {
    final snapshot = _snapshot;
    if (snapshot == null) return;
    final rooms = snapshot.hostedGroups.rooms
        .where(
          (r) =>
              !r.disbanded &&
              (agent == null ||
                  r.members.any(
                    (m) =>
                        m.owner.connectionId == r.authorityGatewayId &&
                        m.owner.profile == agent.profile.name,
                  )),
        )
        .toList();
    final selected = await showHermesFloatingSurface<String>(
      context: context,
      builder: (context) => ListView(
        shrinkWrap: true,
        children: [
          for (final room in rooms)
            ListTile(
              title: Text(room.name),
              leading: const Icon(HIcons.forum_outlined),
              trailing:
                  !widget.connection.readOnly &&
                      _profileAssetsGateway is BotRoomLinkGateway &&
                      room.members.any(
                        (m) => m.owner.connectionId != room.authorityGatewayId,
                      )
                  ? IconButton(
                      icon: const Icon(HIcons.link),
                      tooltip: Strings.of(context).botReconnectRoom,
                      onPressed: () =>
                          Navigator.pop(context, 'link:${room.roomId}'),
                    )
                  : null,
              onTap: () => Navigator.pop(context, room.roomId),
            ),
          if (_canCreateHostedRoom)
            ListTile(
              title: Text(MissionControlCopy.of(context).createSharedRoom),
              leading: const Icon(HIcons.add),
              onTap: () => Navigator.pop(context, 'new'),
            ),
          Padding(
            padding: const EdgeInsets.all(HermesSpace.x5),
            child: Text(Strings.of(context).botRoomMembersUnavailable),
          ),
        ],
      ),
    );
    if (!mounted || selected == null) return;
    if (selected == 'new') {
      await _createHostedRoom(initialProfile: agent?.profile.name);
    } else if (selected.startsWith('link:')) {
      try {
        final peers = await _loadRoomPeers();
        final room = _snapshot!.hostedGroups.rooms.singleWhere(
          (r) => r.roomId == selected.substring(5) && !r.disbanded,
        );
        final matches = peers
            .where(
              (p) => room.members.any(
                (m) =>
                    m.owner.connectionId == p.catalog['installation_id'] &&
                    m.owner.profile == p.profile.name,
              ),
            )
            .toList();
        if (matches.isEmpty) throw StateError('No reachable room peers');
        await _attachRoomPeers(room, matches);
      } catch (_) {
        if (mounted) {
          HermesNotice.of(context).showSnackBar(
            SnackBar(content: Text(Strings.of(context).botRoomLinkUnavailable)),
            kind: HermesNoticeKind.warning,
          );
        }
      }
    } else if (_snapshot case final current?) {
      await _openInitialTarget(
        MissionControlOpenTarget.room(sessionId: '', roomId: selected),
        current,
      );
    }
  }

  /// Opens a hosted room member's own room session (`Group: <room_id>`)
  /// as a chat, where Console renders its pending question or approval.
  Future<void> _openRoomMemberSession(
    String profileName,
    String storedSessionId,
  ) async {
    final snapshot = _snapshot;
    final profile = snapshot?.profiles
        .where((p) => p.name == profileName)
        .firstOrNull;
    final session = Session(
      id: storedSessionId,
      title: profileName,
      profile: profileName,
      isDefaultProfile: profile?.isDefault ?? false,
      model: profile?.model ?? '',
      source: 'bot_room',
      messageCount: 1,
      isActive: true,
      preview: '',
      startedAt: 0,
    );
    final observer = widget.botChatOpenObserver;
    if (observer != null) {
      observer(session);
      return;
    }
    await openChatFromSection<void>(
      context,
      builder: (_) => ChatScreen(
        connection: widget.connection,
        session: session,
        initialStoredSessionId: storedSessionId,
      ),
    );
  }

  void _openRoomMember(String profileName) {
    final snapshot = _snapshot;
    if (snapshot == null) return;
    for (final agent in _projection(snapshot).agents) {
      if (agent.profile.name == profileName) {
        unawaited(_openBotProfile(agent));
        return;
      }
    }
    for (final profile in snapshot.profiles) {
      if (profile.name == profileName) {
        unawaited(
          _openChat(
            MissionAgent(
              profile: profile,
              status: MissionAgentStatus.idle,
              statusEvidence: '',
              usage: const MissionUsage(),
            ),
          ),
        );
        return;
      }
    }
  }

  Future<void> _openTasks({String? assignee}) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TasksScreen(
          connection: widget.connection,
          initialAssignee: assignee,
        ),
      ),
    );
  }

  void _openRoutines({String? profile}) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => CronScreen(
        connection: widget.connection,
        profileOverride: profile,
        botRoutines: profile != null,
      ),
    ),
  );

  void _openMemory({String? profile}) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) =>
          MemoryScreen(connection: widget.connection, profileOverride: profile),
    ),
  );

  void _openSkills({String? profile}) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => buildCapabilitiesHub(
        connection: widget.connection,
        connManager: widget.connManager,
        capabilities: widget.connManager.loadCapabilities(widget.connection.id),
        profileOverride: profile,
      ),
    ),
  );

  void _openSoul({required String profile}) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) =>
          SoulScreen(connection: widget.connection, profileOverride: profile),
    ),
  );

  /// Edición de la identidad visible del bot (nombre, cara, sprite). Al
  /// guardar se invalida el caché de avatares y se relee el roster para que
  /// la ficha y las listas pinten el sprite nuevo al volver.
  Future<void> _openProfileEditor(AgentProfile profile) async {
    if (widget.connection.readOnly) return;
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => ProfileEditorScreen(
          connection: widget.connection,
          profile: profile,
          onOpenSkills: () => _openSkills(profile: profile.name),
          onChanged: () => unawaited(_load(refresh: true)),
        ),
      ),
    );
    if (saved == true && mounted) {
      _profileAvatarCache?.clear();
      await _load(refresh: true);
    }
  }

  /// Creates the profile and opens its empty, writable Bot Chat history.
  Future<void> _createAgentFromMission() async {
    if (widget.connection.readOnly) return;
    final snapshot = _snapshot;
    if (snapshot == null) return;
    var target = widget.connection;
    final connections = widget.connManager
        .getConnections()
        .where((c) => !c.readOnly)
        .toList();
    if (connections.length > 1) {
      final selected = await showHermesFloatingSurface<SavedConnection>(
        context: context,
        builder: (context) => ListView(
          shrinkWrap: true,
          children: [
            ListTile(title: Text(Strings.of(context).botCreateOn)),
            for (final connection in connections)
              ListTile(
                title: Text(connection.label),
                leading: Icon(instanceKindIcon(connection.kind)),
                onTap: () => Navigator.pop(context, connection),
              ),
          ],
        ),
      );
      if (selected == null || !mounted) return;
      target = selected;
    }
    SharedGatewayLease? remoteLease;
    try {
      var profiles = snapshot.profiles;
      TuiGatewayClient? remote;
      if (target.id != widget.connection.id) {
        remoteLease = SharedGatewayPool.instance.acquire(target);
        remote = remoteLease.client;
        profiles = await remote.listProfiles();
      }
      if (!mounted) return;
      var legacy = false;
      // Same create flow as Profiles: a bot is a profile.
      final created = await openCreateProfile(
        context,
        connection: target,
        existing: profiles.map((profile) => profile.name).toSet(),
        gateway: target.id == widget.connection.id
            ? widget.botCreateGateway
            : null,
        modelOptionsLoader: target.id == widget.connection.id
            ? widget.modelOptionsLoader
            : null,
        onLegacyCreate: () => legacy = true,
      );
      if (!mounted || created == null) return;
      if (remote != null) {
        final profile = (await remote.listProfiles())
            .where((p) => p.name == created)
            .single;
        if (!mounted) return;
        final session = Session(
          id: 'mob-bot-$created',
          title: 'Bot Chat',
          model: profile.model,
          source: 'mobile-bot',
          messageCount: 0,
          isActive: true,
          preview: '',
          startedAt: DateTime.now().millisecondsSinceEpoch / 1000,
          profile: created,
          isDefaultProfile: false,
        );
        await openChatFromSection<void>(
          context,
          builder: (_) => buildBotChatDestination(
            connection: target,
            session: session,
            initialStoredSessionId: null,
            profile: profile,
          ),
        );
        return;
      }
      // Desktop's New Agent only: a new bot of this server introduces itself
      // in its Bot Chat. Not one made on another server or via the Dashboard.
      final Object gateway = widget.botCreateGateway ?? _profileAssetsGateway;
      var needsModel = false;
      String? bornChatId;
      if (!legacy && gateway is HermesBotIntroGateway) {
        final intro = Strings.of(context).botIntroKickoff;
        // A tap on the new row meanwhile must not open a second Bot Chat.
        _bornBot = created;
        // The check and the intro take seconds: say what is happening.
        final preparing = HermesNotice.of(context).show(
          message: Strings.of(context).botIntroPreparing(created),
          noticeKey: const ValueKey('bot-birth-progress'),
          priority: HermesNoticePriority.high,
          sticky: true,
        );
        try {
          needsModel = await newBotNeedsModel(gateway, created);
          bornChatId = await introduceNewBot(
            gateway,
            profile: created,
            kickoff: !needsModel,
            intro: intro,
            // A gateway that could not title it: the local pin is the only
            // way the next opening finds this chat (bot_chat_registry).
            untitled: widget.connection.readOnly
                ? null
                : (stored) => _botChatStore.save(
                    connectionId: widget.connection.id,
                    profile: created,
                    sessionId: stored,
                  ),
          );
        } finally {
          _bornBot = null;
          preparing?.dismiss();
        }
        if (!mounted) return;
      }
      await _load(refresh: true);
      if (!mounted) return;
      final createdText = MissionControlCopy.of(context).agentCreated(created);
      if (needsModel) {
        // As Desktop's: it stays over the chat that opens next.
        HermesNotice.of(context).show(
          title: createdText,
          message: Strings.of(context).botIntroNeedsModel,
          kind: HermesNoticeKind.warning,
          priority: HermesNoticePriority.high,
          sticky: true,
          showDismiss: true,
        );
      } else {
        HermesNotice.of(context).showSnackBar(
          SnackBar(content: Text(createdText)),
          kind: HermesNoticeKind.success,
        );
      }
      final freshSnapshot = _snapshot;
      if (freshSnapshot == null) return;
      for (final agent in _projection(freshSnapshot).agents) {
        if (agent.profile.name == created) {
          await _openChat(agent, bornChatId: bornChatId);
          return;
        }
      }
    } catch (_) {
      if (mounted) {
        HermesNotice.of(context).showSnackBar(
          SnackBar(content: Text(Strings.of(context).botProfileFailed)),
          kind: HermesNoticeKind.error,
        );
      }
    } finally {
      remoteLease?.release();
    }
  }

  Future<void> _showWorkspaceSelector() async {
    final copy = MissionControlCopy.of(context);
    final action = await showHermesFloatingSurface<_WorkspaceAction>(
      context: context,
      surfaceKey: const ValueKey('mission-workspace-selector'),
      maxWidth: 520,
      maxHeightFactor: 0.84,
      builder: (sheetContext) => _WorkspaceSheet(
        copy: copy,
        organizations: _organizations,
        selectedId: _selectedOrganizationId,
        readOnly: widget.connection.readOnly,
      ),
    );
    if (!mounted || action == null) return;
    switch (action.kind) {
      case _WorkspaceActionKind.select:
        setState(() => _selectedOrganizationId = action.organization?.id);
      case _WorkspaceActionKind.create:
        await _editOrganization();
      case _WorkspaceActionKind.edit:
        final organization = action.organization;
        if (organization != null) await _editOrganization(organization);
      case _WorkspaceActionKind.delete:
        final organization = action.organization;
        if (organization != null) await _deleteOrganization(organization);
    }
  }

  /// "Needs you" summary row: with one pending approval it opens that
  /// Bot's chat directly; otherwise a small chooser lists the approvals
  /// (each opens its Bot's chat) and the shared task board for blocked work.
  Future<void> _openAttention() async {
    final snapshot = _snapshot;
    if (snapshot == null) return;
    final projection = _projection(snapshot);
    final approvals = projection.approvals;
    Future<void> openApproval(MissionApproval approval) async {
      for (final agent in projection.agents) {
        if (agent.profile.name == approval.profileName) {
          await _openChat(agent);
          return;
        }
      }
    }

    if (approvals.length == 1 && projection.blockedCount == 0) {
      await openApproval(approvals.single);
      return;
    }
    final strings = Strings.of(context);
    final choice = await showHermesFloatingSurface<Object>(
      context: context,
      surfaceKey: const ValueKey('mission-attention-sheet'),
      maxWidth: 420,
      builder: (sheetContext) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: HermesSpace.x2),
        children: [
          for (final approval in approvals)
            ListTile(
              key: ValueKey(
                'mission-attention-approval-${approval.profileName}',
              ),
              leading: const Icon(HIcons.approval_outlined),
              title: Text(strings.missionApprovalPending),
              subtitle: Text('@${approval.profileName}'),
              onTap: () => Navigator.pop(sheetContext, approval),
            ),
          if (projection.blockedCount > 0)
            ListTile(
              key: const ValueKey('mission-attention-board'),
              leading: const Icon(HIcons.view_kanban_outlined),
              title: Text(strings.missionTaskBoardLabel),
              onTap: () => Navigator.pop(sheetContext, 'board'),
            ),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    if (choice is MissionApproval) {
      await openApproval(choice);
    } else if (choice == 'board') {
      await _openTasks();
    }
  }

  /// Long-press actions on a room row: open, members, rename, stop and
  /// disband, with the same authority checks the room screen uses.
  Future<void> _openRoomActions(RoomRosterEntry entry) async {
    final snapshot = _snapshot;
    final roomId = entry.hostedRoomId;
    if (snapshot == null || roomId == null) return;
    final room = snapshot.hostedGroups.rooms
        .where((r) => r.roomId == roomId && !r.disbanded)
        .firstOrNull;
    if (room == null) return;
    final capabilities = snapshot.hostedGroups.capabilities;
    final enabled =
        !widget.connection.readOnly &&
        _hostedGroupsDataSource != null &&
        snapshot.hostedGroupsCapability == MissionCapabilityState.available;
    bool can(GroupMethod method) =>
        enabled && (capabilities?.supports(method) ?? false);
    final copy = MissionControlCopy.of(context);
    final strings = Strings.of(context);
    _surfaceCoordinator.setRouteActive(false);
    final action =
        await showHermesFloatingSurface<String>(
          context: context,
          surfaceKey: ValueKey('roster-room-actions-${entry.publicKey}'),
          maxWidth: 420,
          maxHeightFactor: 0.6,
          builder: (sheetContext) {
            Widget item(
              String value,
              IconData icon,
              String label, {
              bool destructive = false,
            }) => ListTile(
              key: ValueKey('roster-room-action-$value'),
              leading: Icon(
                icon,
                color: destructive ? Theme.of(sheetContext).hermes.error : null,
              ),
              title: Text(
                label,
                style: destructive
                    ? TextStyle(color: Theme.of(sheetContext).hermes.error)
                    : null,
              ),
              onTap: () => Navigator.pop(sheetContext, value),
            );
            return SafeArea(
              top: false,
              child: ListView(
                key: const ValueKey('roster-room-actions'),
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(
                  HermesSpace.x1,
                  HermesSpace.x2,
                  HermesSpace.x1,
                  HermesSpace.x3,
                ),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      HermesSpace.x4,
                      HermesSpace.x1,
                      HermesSpace.x4,
                      10,
                    ),
                    child: Text(
                      entry.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  item('open', HIcons.forum_outlined, strings.missionOpenRoom),
                  item(
                    'members',
                    HIcons.group_outlined,
                    strings.roomMenuMembers,
                  ),
                  if (can(GroupMethod.rename))
                    item('rename', HIcons.edit_outlined, copy.renameSharedRoom),
                  if (can(GroupMethod.stop))
                    item(
                      'stop',
                      HIcons.stop_circle_outlined,
                      copy.stopSharedRoomAction,
                    ),
                  if (can(GroupMethod.disband))
                    item(
                      'disband',
                      HIcons.block_rounded,
                      copy.disbandSharedRoomAction,
                      destructive: true,
                    ),
                ],
              ),
            );
          },
        ).whenComplete(() {
          if (mounted) _surfaceCoordinator.setRouteActive(true);
        });
    if (!mounted || action == null) return;
    Future<void> mutate(
      Future<HostedGroupWorkspaceReadback> Function(
        MissionHostedGroupsDataSource source,
        HostedGroupRoom room,
        int generation,
      )
      run,
    ) async {
      try {
        await _mutateHostedGroup(room, run);
      } catch (_) {
        // _mutateHostedGroup already showed the localized failure notice.
      }
    }

    switch (action) {
      case 'open':
        await _openRosterRoom(entry);
      case 'members':
        final profiles = {for (final p in snapshot.profiles) p.name: p};
        await showRoomMembersSheet(
          context,
          room: room,
          unavailable: const {},
          round: null,
          profileFor: (member) =>
              member.owner.connectionId == room.authorityGatewayId
              ? profiles[member.owner.profile]
              : null,
          avatarCache: _profileAvatarCache,
          onOpenMember: (member) => _openRoomMember(member.owner.profile),
        );
      case 'rename':
        final name = await _promptRoomName(room.name);
        if (name == null || !mounted) return;
        await mutate(
          (source, room, generation) => source.renameHostedGroup(
            room,
            name: name,
            generation: generation,
          ),
        );
      case 'stop':
        if (!await _confirmRoomAction(copy.stopSharedRoom)) return;
        await mutate(
          (source, room, generation) =>
              source.stopHostedGroup(room, generation: generation),
        );
      case 'disband':
        if (!await _confirmRoomAction(copy.disbandSharedRoom)) return;
        await mutate(
          (source, room, generation) =>
              source.disbandHostedGroup(room, generation: generation),
        );
    }
  }

  Future<String?> _promptRoomName(String initial) async {
    final copy = MissionControlCopy.of(context);
    var value = initial;
    return showHermesDialogRoute<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const ValueKey('roster-room-rename-dialog'),
        title: Text(copy.renameSharedRoom),
        content: TextFormField(
          key: const ValueKey('roster-room-rename-field'),
          initialValue: initial,
          autofocus: true,
          maxLength: 200,
          onChanged: (next) => value = next,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(copy.cancel),
          ),
          TextButton(
            key: const ValueKey('roster-room-rename-save'),
            onPressed: () {
              final result = value.trim();
              if (result.isNotEmpty) Navigator.pop(dialogContext, result);
            },
            child: Text(copy.save),
          ),
        ],
      ),
    );
  }

  Future<bool> _confirmRoomAction(String title) async {
    final copy = MissionControlCopy.of(context);
    final confirmed = await showHermesDialog<bool>(
      context: context,
      title: title,
      actions: [
        HermesDialogAction(
          label: copy.cancel,
          value: false,
          style: HermesDialogActionStyle.cancel,
        ),
        HermesDialogAction(
          key: const ValueKey('roster-room-confirm'),
          label: copy.confirm,
          value: true,
        ),
      ],
    );
    return mounted && confirmed == true;
  }

  /// `groups.attachment.download` for [room] when the server lists it, as
  /// Desktop gates it (`offersGroupMethod(methods,
  /// 'groups.attachment.download')`). Null keeps the room's stored files as
  /// named chips, opened on Desktop, and nothing is ever requested.
  RoomStoredFileDownload? _roomAttachmentDownload(
    HostedGroupRoom room,
    GroupsCapabilities? capabilities,
  ) {
    final source = _dataSource;
    if (source is! MissionHostedGroupsAttachmentDataSource ||
        !(capabilities?.supports(GroupMethod.attachmentDownload) ?? false)) {
      return null;
    }
    final files = source as MissionHostedGroupsAttachmentDataSource;
    return (eventId, attachment) => files.downloadHostedGroupAttachment(
      room,
      eventId: eventId,
      attachment: attachment,
    );
  }

  /// The room's own file store when the server lists
  /// `groups.attachment.upload`, as Desktop gates it (`offersGroupMethod(
  /// methods, 'groups.attachment.upload')`). Null keeps the Dashboard path.
  RoomFileStore? _roomFileStore(
    HostedGroupRoom room,
    GroupsCapabilities? capabilities,
  ) {
    final source = _dataSource;
    if (source is! MissionHostedGroupsUploadDataSource ||
        !(capabilities?.supports(GroupMethod.attachmentUpload) ?? false)) {
      return null;
    }
    final files = source as MissionHostedGroupsUploadDataSource;
    return CallbackRoomFileStore(
      onUpload: (uploadId, kind, name, mime, bytes) =>
          files.uploadHostedGroupAttachment(
            room,
            uploadId: uploadId,
            kind: kind,
            name: name,
            mime: mime,
            bytes: bytes,
          ),
      onSend: (text, attachments, attempt) => _kickRoomWatchAfter(
        _mutateHostedGroup(
          room,
          (_, current, generation) => files.sendHostedGroupMessage(
            current,
            text: text,
            attachments: attachments,
            attempt: attempt,
            generation: generation,
          ),
        ),
      ),
    );
  }

  MissionHostedGroupsDataSource? get _hostedGroupsDataSource {
    final source = _dataSource;
    return source is MissionHostedGroupsDataSource
        ? source as MissionHostedGroupsDataSource
        : null;
  }

  /// Reads of the open room, each under the generation live at that read:
  /// a reconnect never leaves the room bound to the closed socket.
  late final OpenHostedRoomReads _roomReads = OpenHostedRoomReads(
    capabilities: _liveHostedCapabilities,
    readUnder: (room, generation) =>
        (_dataSource as MissionHostedGroupsReadDataSource).readHostedGroup(
          room,
          generation: generation,
        ),
    onProven: _adoptHostedCapabilities,
  );

  Future<GroupsCapabilities> _liveHostedCapabilities() async {
    final source = _dataSource;
    if (source is MissionHostedGroupsCapabilitySource) {
      return (source as MissionHostedGroupsCapabilitySource)
          .hostedGroupCapabilities();
    }
    final known = _snapshot?.hostedGroups.capabilities;
    if (known == null) throw StateError('hosted group capability unavailable');
    return known;
  }

  /// A room read proved [proven] live on the current socket: actions from
  /// the open room (send, rename, stop, disband) use that generation from
  /// now on instead of the closed socket's. Rooms keep their own authority
  /// and are re-checked on every result.
  void _adoptHostedCapabilities(GroupsCapabilities proven) {
    final snapshot = _snapshot;
    final current = snapshot?.hostedGroups.capabilities;
    if (!mounted ||
        snapshot == null ||
        current == null ||
        current.generation == proven.generation ||
        current.connectionId != proven.connectionId) {
      return;
    }
    final hosted = snapshot.hostedGroups;
    setState(() {
      _snapshot = MissionBackendSnapshot(
        profiles: snapshot.profiles,
        sessions: snapshot.sessions,
        board: snapshot.board,
        profilesCapability: snapshot.profilesCapability,
        sessionsCapability: snapshot.sessionsCapability,
        kanbanCapability: snapshot.kanbanCapability,
        hostedGroups: hosted.withCapabilities(proven),
        hostedGroupsCapability: snapshot.hostedGroupsCapability,
        failures: snapshot.failures,
        loadedAt: snapshot.loadedAt,
      );
    });
  }

  /// What the server proved it can do, not whether its rooms could be read
  /// just now: rooms that fail to load (one, all, or the list itself) never
  /// take «New ▸ room» away (review B1).
  bool get _canCreateHostedRoom {
    final snapshot = _snapshot;
    final capabilities = snapshot?.hostedGroups.capabilities;
    return !widget.connection.readOnly &&
        _hostedGroupsDataSource != null &&
        snapshot != null &&
        snapshot.hostedGroupsCapability != MissionCapabilityState.unsupported &&
        capabilities?.supports(GroupMethod.create) == true;
  }

  Future<List<_RoomPeerCandidate>> _loadRoomPeers() async {
    final home = _profileAssetsGateway;
    if (home is! BotRoomLinkGateway || widget.connection.readOnly) return [];
    final capabilities = await (home as BotRoomLinkGateway).roomLinkRequest(
      'groups.capabilities',
      {},
    );
    if (capabilities['driver'] != true ||
        capabilities['methods'] is! List ||
        !(capabilities['methods'] as List).contains('groups.peer.register')) {
      return [];
    }
    final connections = widget.connManager.getConnections().where(
      (c) => c.id != widget.connection.id && !c.readOnly,
    );
    return gatherRoomPeerCandidates<SavedConnection, _RoomPeerCandidate>(
      connections: connections,
      probeConnection: (connection) async {
        final lease = SharedGatewayPool.instance.acquire(connection);
        final client = lease.client;
        try {
          final profiles = await client.listProfiles(includeSessions: false);
          // One socket per connection: its per-profile probes share it.
          final probes = await Future.wait(
            profiles.map((profile) async {
              try {
                final caps = await client.roomLinkRequest(
                  'groups.capabilities',
                  {'profile': profile.name},
                );
                final catalog = BotRoomLink.catalog(caps, profile.name);
                if (catalog != null &&
                    catalog['installation_id'] !=
                        capabilities['authority_gateway_id'] &&
                    caps['methods'] is List &&
                    (caps['methods'] as List).contains('groups.peer.invite')) {
                  return _RoomPeerCandidate(connection, profile, catalog);
                }
              } catch (_) {
                /* That profile never becomes a selectable peer. */
              }
              return null;
            }),
          );
          return probes.whereType<_RoomPeerCandidate>().toList();
        } finally {
          lease.release();
        }
      },
      keyOf: (candidate) => candidate.key,
    );
  }

  Future<void> _attachRoomPeers(
    HostedGroupRoom room,
    List<_RoomPeerCandidate> peers,
  ) async {
    final home = _profileAssetsGateway;
    if (home is! BotRoomLinkGateway || widget.connection.readOnly) return;
    final failed = <_RoomPeerCandidate>[];
    for (final peer in peers) {
      final lease = SharedGatewayPool.instance.acquire(peer.connection);
      final client = lease.client;
      try {
        if (!widget.connManager.getConnections().any(
          (c) =>
              c.id == peer.connection.id &&
              !c.readOnly &&
              c.gatewayUrl == peer.connection.gatewayUrl &&
              c.apiKey == peer.connection.apiKey,
        )) {
          throw StateError('Room connection changed');
        }
        final member = room.members.singleWhere(
          (m) =>
              m.owner.connectionId == peer.catalog['installation_id'] &&
              m.owner.profile == peer.profile.name,
        );
        await BotRoomLink((home as BotRoomLinkGateway).roomLinkRequest).attach(
          room: room,
          memberId: member.memberId,
          profile: peer.profile.name,
          target: client.roomLinkRequest,
          expectedCatalog: peer.catalog,
        );
      } catch (_) {
        failed.add(peer);
      } finally {
        lease.release();
      }
    }
    if (mounted && failed.isNotEmpty) {
      final s = Strings.of(context);
      HermesNotice.of(context).showSnackBar(
        SnackBar(
          content: Text(
            s.botRoomLinkFailed(
              failed
                  .map((p) => '${p.profile.name} · ${p.connection.label}')
                  .join(', '),
            ),
          ),
          action: SnackBarAction(
            label: s.botRetry,
            onPressed: () => _attachRoomPeers(room, failed),
          ),
        ),
        kind: HermesNoticeKind.error,
      );
    }
  }

  Future<void> _createHostedRoom({String? initialProfile}) async {
    final snapshot = _snapshot;
    final source = _hostedGroupsDataSource;
    final capabilities = snapshot?.hostedGroups.capabilities;
    if (!_canCreateHostedRoom ||
        snapshot == null ||
        source == null ||
        capabilities == null ||
        !mounted) {
      return;
    }
    final draft = await pushHermesFormPage<_HostedGroupDraft>(
      context,
      name: 'mission-hosted-create',
      builder: (dialogContext) => _HostedGroupCreateDialog(
        copy: MissionControlCopy.of(dialogContext),
        connectionId: widget.connection.id,
        // Only the bots Hermes says may sit in a room (`seatable_profiles`,
        // 0.23.4), else every bot (ccode `seatableBots`).
        profiles: seatableRoomProfiles(snapshot.profiles, capabilities),
        withTeam: capabilities.supports(GroupMethod.context),
        initialProfile: initialProfile,
        loadPeers:
            _profileAssetsGateway is BotRoomLinkGateway &&
                widget.connManager.getConnections().any(
                  (c) => c.id != widget.connection.id && !c.readOnly,
                )
            ? _loadRoomPeers
            : null,
        avatarCache: _profileAvatarCache,
      ),
    );
    if (draft == null || !mounted) return;
    final current = _snapshot;
    final currentCapabilities = current?.hostedGroups.capabilities;
    if (current == null ||
        currentCapabilities == null ||
        currentCapabilities.generation != capabilities.generation ||
        !currentCapabilities.supports(GroupMethod.create)) {
      return;
    }
    try {
      final created = await source.createHostedGroup(
        name: draft.name,
        members: draft.members,
        generation: currentCapabilities.generation,
      );
      if (created.disbanded) return;
      if (draft.peers.isNotEmpty) await _attachRoomPeers(created, draft.peers);
      if (!mounted) return;
      await _applyCreatedRoomTeam(created, draft.team);
      if (!mounted) return;
      // The create response acknowledges the mutation, but groups.list/state is
      // the authority for membership, revision, and lifecycle. Never project an
      // optimistic local Room as though it were the shared hosted Room.
      await _load(refresh: true);
    } catch (error) {
      debugPrint(
        'Mission Control: hosted-room action failed (${error.runtimeType})',
      );
      if (!mounted) return;
      HermesNotice.of(context).showSnackBar(
        SnackBar(
          content: Text(MissionControlCopy.of(context).hostedActionFailed),
        ),
        kind: HermesNoticeKind.error,
      );
    }
  }

  /// The team settings asked for in the create form, right after
  /// `groups.create` (ccode `client.ts::roomCreate`): only when a purpose or
  /// a lead was asked for. The room stays made whatever happens here; a
  /// refusal, a Hermes without `groups.context` or a lead it cannot keep is
  /// said, never undone.
  Future<void> _applyCreatedRoomTeam(
    HostedGroupRoom created,
    RoomCreateTeam team,
  ) async {
    if (!team.wanted) return;
    final s = Strings.of(context);
    void notKept() => HermesNotice.of(context).showSnackBar(
      SnackBar(content: Text(s.roomCtxCreatedWithoutSettings)),
      kind: HermesNoticeKind.warning,
    );
    final capabilities = _snapshot?.hostedGroups.capabilities;
    if (widget.connection.readOnly ||
        capabilities == null ||
        !capabilities.supports(GroupMethod.context)) {
      notKept();
      return;
    }
    final plan = roomCreateContextPlan(team, created);
    if (plan == null) return;
    if (!plan.empty) {
      try {
        await pooledRoomSetTeam(
          widget.connection,
          roomId: created.roomId,
          edit: (
            eventId: newRoomContextEventId(),
            purpose: plan.purpose,
            notes: '',
            routing: plan.routing,
            leadMemberId: plan.leadMemberId,
          ),
        );
      } catch (error) {
        debugPrint(
          'Mission Control: room settings after create failed '
          '(${error.runtimeType})',
        );
        if (mounted) notKept();
        return;
      }
    }
    // ccode `roomCreate`: a lead asked for where Hermes cannot route is
    // said, not dropped silently.
    if (plan.leadDropped && mounted) {
      HermesNotice.of(context).showSnackBar(
        SnackBar(content: Text(s.roomCtxErrNoRouting)),
        kind: HermesNoticeKind.warning,
      );
    }
  }

  Future<HostedGroupWorkspaceReadback> _mutateHostedGroup(
    HostedGroupRoom expectedRoom,
    Future<HostedGroupWorkspaceReadback> Function(
      MissionHostedGroupsDataSource source,
      HostedGroupRoom room,
      int generation,
    )
    action,
  ) async {
    final snapshot = _snapshot;
    final source = _hostedGroupsDataSource;
    final capabilities = snapshot?.hostedGroups.capabilities;
    final index =
        snapshot?.hostedGroups.rooms.indexWhere(
          (room) =>
              room.roomId == expectedRoom.roomId &&
              room.authorityGatewayId == expectedRoom.authorityGatewayId &&
              room.authorityEpoch == expectedRoom.authorityEpoch &&
              !room.disbanded,
        ) ??
        -1;
    if (!mounted ||
        widget.connection.readOnly ||
        snapshot == null ||
        source == null ||
        capabilities == null ||
        index < 0 ||
        index >= snapshot.hostedGroups.rooms.length ||
        // A room read already started on a newer socket: this generation
        // belongs to a closed one and nothing is sent under it.
        _roomReads.supersedes(capabilities.generation)) {
      throw StateError('hosted room authority unavailable');
    }
    _hostedMutations++;
    _roomsEpoch++;
    var disbanded = false;
    try {
      final result = await action(
        source,
        snapshot.hostedGroups.rooms[index],
        capabilities.generation,
      );
      if (!mounted ||
          !identical(snapshot, _snapshot) ||
          result.capabilityGeneration != capabilities.generation ||
          result.room.roomId != snapshot.hostedGroups.rooms[index].roomId ||
          result.room.authorityEpoch !=
              snapshot.hostedGroups.rooms[index].authorityEpoch ||
          result.room.revision < snapshot.hostedGroups.rooms[index].revision) {
        throw StateError('hosted room authority changed');
      }
      disbanded = result.room.disbanded;
      if (disbanded) _disbandedRooms.add(result.room.roomId);
      // Only the mutated room's log and driver evidence may change: every
      // other room keeps its approvals and working state.
      final hosted = snapshot.hostedGroups.withRoomRead(
        index,
        room: result.room,
        log: result.log,
        driverStatus: result.driverStatus,
        readAt: result.driverStatus == null ? null : DateTime.now(),
      );
      setState(() {
        _snapshot = MissionBackendSnapshot(
          profiles: snapshot.profiles,
          sessions: snapshot.sessions,
          board: snapshot.board,
          profilesCapability: snapshot.profilesCapability,
          sessionsCapability: snapshot.sessionsCapability,
          kanbanCapability: snapshot.kanbanCapability,
          hostedGroups: hosted,
          hostedGroupsCapability: snapshot.hostedGroupsCapability,
          failures: snapshot.failures,
          loadedAt: snapshot.loadedAt,
          activeSessions: snapshot.activeSessions,
          activeSessionsObservedAt: snapshot.activeSessionsObservedAt,
          activeSessionsAuthoritative: snapshot.activeSessionsAuthoritative,
        );
      });
      return HostedGroupWorkspaceReadback(
        room: result.room,
        log: result.log,
        capabilityGeneration: result.capabilityGeneration,
        driverStatus: result.driverStatus,
      );
    } catch (error) {
      debugPrint(
        'Mission Control: hosted-room action failed (${error.runtimeType})',
      );
      if (mounted) {
        HermesNotice.of(context).showSnackBar(
          SnackBar(
            content: Text(MissionControlCopy.of(context).hostedActionFailed),
          ),
          kind: HermesNoticeKind.error,
        );
      }
      rethrow;
    } finally {
      _hostedMutations--;
      _roomsEpoch++;
      // A disband reads the list again, as Desktop's does
      // (`canonical-group-registry.tsx` `forgetCanonicalGroup`).
      if (disbanded) unawaited(_refreshRooms());
    }
  }

  @override
  Widget build(BuildContext context) => EnclosingRoute(
    onRoute: (route) => _ownRoute = route,
    // This route is the Bots home: the dock's Bots item leads back here
    // from any screen opened above it.
    child: BotsHomeAnchor(child: _buildScreen(context)),
  );

  Widget _buildScreen(BuildContext context) {
    _renderedLiveFingerprint = _liveFingerprint();
    final copy = MissionControlCopy.of(context);
    final snapshot = _snapshot;
    final connected =
        snapshot?.profilesCapability == MissionCapabilityState.available ||
        snapshot?.sessionsCapability == MissionCapabilityState.available ||
        snapshot?.kanbanCapability == MissionCapabilityState.available;
    return Scaffold(
      drawerEnableOpenDragGesture: HermesDrawer.openDragEnabled(context),
      drawerEdgeDragWidth: HermesDrawer.edgeDragWidth(context),
      drawer: HermesDrawer(
        connection: widget.connection,
        connManager: widget.connManager,
        current: DrawerSection.missionControl,
        connected: connected,
        checking: _loading,
        onSectionReturn: () => _load(refresh: true),
      ),
      appBar: HermesAppBar(
        titleSpacing: 0,
        // One line: the page's name. The roster's summary lives in the roster.
        title: Text(
          copy.title,
          key: const ValueKey('mission-title'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        // The organisation the list is limited to, when there is one.
        titleBadge: switch (_selectedOrganization) {
          final organization? => HermesTitleBadge(
            organization.name,
            key: const ValueKey('mission-title-organization'),
          ),
          null => null,
        },
        actions: _headerActions(copy),
      ),
      // The Bots home carries the dock even while the bar is not mounted
      // (the route covered, the app in the background).
      body: DockScreen(
        child: LayoutBuilder(
          builder: (context, constraints) {
            // Aspect reads only: a full MediaQuery.of would rebuild the whole
            // Bots body on any MediaQuery change.
            _surfaceCoordinator.updateViewport(
              postLayoutSize: constraints.biggest,
              safePadding: MediaQuery.paddingOf(context),
              viewInsets: MediaQuery.viewInsetsOf(context),
              textScale: MediaQuery.textScalerOf(context).scale(1),
              reducedMotion: MediaQuery.disableAnimationsOf(context),
            );
            final body = _buildBody(copy);
            return Stack(
              fit: StackFit.expand,
              children: [
                // With the gesture dock flag on, the body keeps the unified
                // dock's footprint instead of the Bots bar's reservation.
                ValueListenableBuilder<bool>(
                  valueListenable: FeatureFlags.instance.gestureDock,
                  builder: (context, gestureDock, child) => Padding(
                    padding: EdgeInsets.only(
                      bottom: gestureDock
                          ? gestureDockFootprint(context)
                          : _surfaceCoordinator.scrollReservation,
                    ),
                    child: child,
                  ),
                  // Nothing passes behind the dock: the roster dissolves into
                  // the page just before it, and stays open upwards so it
                  // scrolls under the floating header.
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      HermesOpenTopClip(child: body),
                      const Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: HermesBottomFade(
                          key: ValueKey('dock-body-fade'),
                        ),
                      ),
                    ],
                  ),
                ),
                AnimatedBuilder(
                  animation: _surfaceCoordinator,
                  builder: (context, _) => _surfaceCoordinator.dockVisible
                      ? Dock(
                          profileId: DockProfileId.bots,
                          // This is the Bots home: Bots is the item it is
                          // (`_botDockActions` marks it selected), Inicio
                          // leaves for the General Home, and Nuevo opens a
                          // chat with the active profile.
                          connection: widget.connection,
                          connManager: widget.connManager,
                          coordinator: _surfaceCoordinator,
                          // Mismo inset que reserva el cuerpo de esta pantalla
                          // (`scrollReservation`), para que dock y contenido no
                          // discrepen.
                          bottomInset: _surfaceCoordinator.bottomInset,
                          showBackContext: dockShowsBack(context),
                          onBack: () => Navigator.of(context).maybePop(),
                          // El "+" de Bots no ejecuta una acción única: abre la
                          // bandeja con estas dos órbitas de creación (capa
                          // opcional del dock; el perfil General no la usa).
                          createOrbits: _botDockCreateOrbits(copy),
                          actions: _botDockActions(),
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// Header actions (spec 070 S1): round search and round "New" button
  /// (New bot / New room / task board + roster management) — no floating
  /// action button, so nothing competes with the dock.
  List<Widget> _headerActions(MissionControlCopy copy) {
    final strings = Strings.of(context);
    return [
      if (_refreshing && !_quietRefresh)
        const Padding(
          padding: EdgeInsets.all(14),
          child: SizedBox.square(
            dimension: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      // Plain icon buttons: the header puts them together in its pill.
      IconButton(
        key: const ValueKey('roster-search'),
        tooltip: strings.rosterSearch,
        icon: ValueListenableBuilder<bool>(
          valueListenable: _rosterSearchOpen,
          builder: (context, open, _) =>
              Icon(open ? HIcons.close_rounded : HIcons.search_rounded, size: 21),
        ),
        onPressed: () => _rosterSearchOpen.value = !_rosterSearchOpen.value,
      ),
      IconButton(
        key: const ValueKey('mission-create-agent'),
        tooltip: strings.rosterNew,
        icon: const Icon(HIcons.add_rounded, size: 22),
        onPressed: _hasNewMenu ? () => unawaited(_showNewMenu()) : null,
      ),
    ];
  }

  bool get _canCreateBot =>
      !widget.connection.readOnly &&
      _snapshot?.profilesCapability == MissionCapabilityState.available;

  bool get _canManageSections =>
      !widget.connection.readOnly && _botProfileGateway != null;

  bool get _hasNewMenu =>
      _canCreateBot ||
      _canCreateHostedRoom ||
      _canManageSections ||
      _snapshot != null;

  Future<void> _showNewMenu() async {
    final strings = Strings.of(context);
    final profiles = _snapshot?.profiles ?? const <AgentProfile>[];
    final sections = <String, String>{};
    for (final profile in profiles) {
      final id = profile.botSectionId;
      final name = profile.botSectionName;
      if (id != null && name != null) sections.putIfAbsent(id, () => name);
    }
    final choice = await showHermesFloatingSurface<String>(
      context: context,
      surfaceKey: const ValueKey('mission-create-chooser'),
      maxWidth: 420,
      builder: (sheetContext) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: HermesSpace.x2),
        children: [
          if (_canCreateBot)
            ListTile(
              key: const ValueKey('mission-create-chooser-bot'),
              leading: const Icon(HIcons.account_circle_outlined),
              title: Text(strings.missionCreateBotLabel),
              onTap: () => Navigator.pop(sheetContext, 'bot'),
            ),
          if (_canCreateHostedRoom)
            ListTile(
              key: const ValueKey('mission-create-chooser-room'),
              leading: const Icon(HIcons.groups_2_outlined),
              title: Text(strings.missionCreateRoomLabel),
              onTap: () => Navigator.pop(sheetContext, 'room'),
            ),
          if (_canManageSections) ...[
            const Divider(height: 1),
            ListTile(
              key: const ValueKey('mission-create-chooser-section'),
              leading: const Icon(HIcons.create_new_folder_outlined),
              title: Text(strings.botSectionNew),
              onTap: () => Navigator.pop(sheetContext, 'section'),
            ),
            for (final entry in sections.entries)
              ListTile(
                leading: const Icon(HIcons.folder_outlined),
                title: Text(entry.value),
                trailing: const Icon(HIcons.more_horiz),
                onTap: () =>
                    Navigator.pop(sheetContext, 'section:${entry.key}'),
              ),
          ],
          ListTile(
            leading: const Icon(HIcons.forum_outlined),
            title: Text(strings.botManageRooms),
            onTap: () => Navigator.pop(sheetContext, 'rooms'),
          ),
          ListTile(
            key: const ValueKey('mission-create-chooser-board'),
            leading: const Icon(HIcons.view_kanban_outlined),
            title: Text(strings.missionTaskBoardLabel),
            onTap: () => Navigator.pop(sheetContext, 'board'),
          ),
          ListTile(
            key: const ValueKey('mission-create-chooser-workspaces'),
            leading: const Icon(HIcons.hub_outlined),
            title: Text(MissionControlCopy.of(sheetContext).workspaces),
            subtitle: _selectedOrganization == null
                ? null
                : Text(_selectedOrganization!.name),
            onTap: () => Navigator.pop(sheetContext, 'workspaces'),
          ),
          // The server's profiles (create, clone, rename, delete): the one
          // screen of Ajustes, not a second list here.
          ListTile(
            key: const ValueKey('mission-create-chooser-profiles'),
            leading: const Icon(HIcons.account_tree_outlined),
            title: Text(strings.pfuManageProfiles),
            onTap: () => Navigator.pop(sheetContext, 'profiles'),
          ),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'bot':
        await _createAgentFromMission();
      case 'room':
        await _createHostedRoom();
      case 'section':
        await _moveBotToSection();
      case 'rooms':
        await _manageBotRooms();
      case 'profiles':
        await Navigator.of(context).push<void>(
          MaterialPageRoute<void>(
            builder: (_) => ProfilesScreen(
              connection: widget.connection,
              connManager: widget.connManager,
            ),
          ),
        );
        if (mounted) unawaited(_load(refresh: true));
      case 'board':
        await _openTasks();
      case 'workspaces':
        await _showWorkspaceSelector();
      default:
        if (choice.startsWith('section:')) {
          final id = choice.substring(8);
          await _sectionMenu(id, sections[id] ?? '');
        }
    }
  }

  /// Qué sabe hacer cada elemento del catálogo del dock DESDE Mission
  /// Control. El dock (`widgets/dock.dart`) es genérico y no conoce ninguna
  /// pantalla: estas son las acciones que le da esta.
  ///
  /// `settings` no está en el mapa a propósito: el perfil Bots no ofrece un
  /// destino de Ajustes propio, así que ese elemento ni se pinta ni ocupa un
  /// hueco en la barra aunque una configuración antigua/corrupta lo traiga
  /// visible.
  Map<DockItemId, DockItemAction> _botDockActions() {
    return {
      // "Inicio" saca de Bots al dashboard general: el catálogo de Bots lo
      // incluye por defecto (antes no había forma de volver a Inicio desde
      // aquí, bug confirmado en dispositivo real).
      DockItemId.home: DockItemAction(
        onTap: () => UnsavedWorkGuard.popToFirst(Navigator.of(context)),
      ),
      DockItemId.bots: DockItemAction(
        onTap: () {},
        selected: true,
        semanticsKey: const ValueKey('mission-destination-bots'),
      ),
      // El "+" lo gobierna el propio dock mientras tenga órbitas (abre y
      // cierra la bandeja); aquí solo se declara que el elemento existe en
      // esta pantalla.
      DockItemId.create: const DockItemAction(),
      // Accesos directos opcionales (ocultos de fábrica); mismas
      // pantallas/criterios que ya usa HermesDrawer.
      DockItemId.cron: DockItemAction(
        onTap: () =>
            openDockCron(context, widget.connection, widget.connManager),
      ),
      DockItemId.tasks: DockItemAction(
        onTap: () =>
            openDockTasks(context, widget.connection, widget.connManager),
      ),
      DockItemId.sessions: DockItemAction(
        onTap: () =>
            openDockSessions(context, widget.connection, widget.connManager),
      ),
      DockItemId.agents: DockItemAction(
        onTap: () =>
            openDockAgents(context, widget.connection, widget.connManager),
      ),
    };
  }

  /// Las dos órbitas de creación del perfil Bots. `onTap: null` deja la
  /// órbita visible pero deshabilitada (sin permisos o sin capacidad en el
  /// gateway), igual que antes.
  List<DockCreateOrbit> _botDockCreateOrbits(MissionControlCopy copy) {
    final strings = Strings.of(context);
    final snapshot = _snapshot;
    return [
      DockCreateOrbit(
        controlKey: const ValueKey('bot-mode-create-bot'),
        label: strings.missionCreateBotLabel,
        icon: HIcons.account_circle_outlined,
        onTap:
            widget.connection.readOnly ||
                snapshot?.profilesCapability != MissionCapabilityState.available
            ? null
            : () => unawaited(_createAgentFromMission()),
      ),
      // Antes, sin la capacidad `hosted_groups`, este mismo botón creaba una
      // "sala local" (un chat de 1 bot con una lista de colaboradores
      // habituales, sin interacción de equipo real) haciéndose pasar por
      // sala. Eso ya no ocurre: una sala de verdad necesita la
      // infraestructura de turnos multi-bot que solo el servidor tiene
      // (igual que Desktop). Sin esa capacidad, el botón simplemente se
      // deshabilita en vez de fingir un sustituto.
      DockCreateOrbit(
        controlKey: const ValueKey('bot-mode-create-room'),
        label: strings.missionCreateRoomLabel,
        icon: HIcons.groups_2_outlined,
        onTap: _canCreateHostedRoom
            ? () => unawaited(_createHostedRoom())
            : null,
      ),
    ];
  }

  Widget _buildBody(MissionControlCopy copy) {
    final keptBots = _keptBots;
    if (_loading &&
        _snapshot == null &&
        keptBots != null &&
        keptBots.isNotEmpty) {
      return _KeptBotsList(bots: keptBots);
    }
    if (_loading && _snapshot == null) {
      return _CenteredState(
        icon: HIcons.hub_outlined,
        text: copy.loading,
        loading: true,
      );
    }
    if (_loadFailure != null && _snapshot == null) {
      return _CenteredState(
        icon: HIcons.cloud_off_outlined,
        text: copy.offline,
        actionLabel: copy.retry,
        onAction: _load,
      );
    }
    final snapshot = _snapshot;
    if (snapshot == null) return const SizedBox.shrink();
    final projection = _projection(snapshot);
    final unavailableSources = [
      if (snapshot.failures.containsKey('profiles') &&
          snapshot.profilesCapability == MissionCapabilityState.unavailable)
        'profiles',
      if (snapshot.failures.containsKey('sessions') &&
          snapshot.sessionsCapability == MissionCapabilityState.unavailable)
        'sessions',
      if (snapshot.failures.containsKey('kanban') &&
          snapshot.kanbanCapability == MissionCapabilityState.unavailable)
        'kanban',
    ];
    return Column(
      children: [
        if (_loadFailure != null || unavailableSources.length == 3)
          _InlineNotice(icon: HIcons.cloud_off_outlined, text: copy.offline)
        else if (unavailableSources.isNotEmpty)
          _InlineNotice(
            icon: HIcons.history_toggle_off_outlined,
            text: copy.staleData,
          ),
        if (projection.missingProfileCount > 0)
          _InlineNotice(
            icon: HIcons.person_off_outlined,
            text: copy.staleProfiles,
          ),
        if (projection.unattributedSessionCount > 0)
          _InlineNotice(
            icon: HIcons.link_off_outlined,
            text: copy.unattributedSessions(
              projection.unattributedSessionCount,
            ),
          ),
        Expanded(
          child: WorkBotNeeds(
            connection: widget.connection,
            builder: (context, threadNeeds, openThreads) => _BotsTab(
              threadNeeds: threadNeeds,
              onThreadNeeds: (entry) =>
                  openThreads(Session.profileOwner(entry.profile.name)),
              // With a notice above it the roster ends at its own edge.
              underHeader:
                  _loadFailure == null &&
                  unavailableSources.isEmpty &&
                  projection.missingProfileCount == 0 &&
                  projection.unattributedSessionCount == 0,
              prefs: widget.connManager.prefs,
              connectionId: widget.connection.id,
              snapshot: snapshot,
              projection: projection,
              copy: copy,
              avatarCache: _profileAvatarCache,
              searchOpen: _rosterSearchOpen,
              onOpenChat: (agent) => unawaited(_openProfileHub(agent)),
              onBotActions: (entry) => unawaited(_openRosterActions(entry)),
              screenAccess: _screenAccess,
              onOpenScreen: _screenAccess == null
                  ? null
                  : (entry) => unawaited(_openBotScreen(entry.profile)),
              onOpenRoom: (entry) => unawaited(_openRosterRoom(entry)),
              onRoomActions: (entry) => unawaited(_openRoomActions(entry)),
              onAttention:
                  projection.approvals.isNotEmpty || projection.blockedCount > 0
                  ? () => unawaited(_openAttention())
                  : null,
              attentionSummary: copy.attentionSummary(
                projection.approvals.length,
                projection.blockedCount,
              ),
              onCreateAgent: _canCreateBot ? _createAgentFromMission : null,
              onRefresh: _pullRefresh,
            ),
          ),
        ),
      ],
    );
  }
}

/// Probes every connection at once and returns their candidates in
/// connection order, first key wins. A connection whose probe throws
/// contributes nothing: unavailable connections never become peers.
@visibleForTesting
Future<List<R>> gatherRoomPeerCandidates<C, R>({
  required Iterable<C> connections,
  required Future<List<R>> Function(C connection) probeConnection,
  required String Function(R candidate) keyOf,
}) async {
  final perConnection = await Future.wait(
    connections.map((connection) async {
      try {
        return await probeConnection(connection);
      } catch (_) {
        return <R>[];
      }
    }),
  );
  final seen = <String>{};
  return [
    for (final candidates in perConnection)
      for (final candidate in candidates)
        if (seen.add(keyOf(candidate))) candidate,
  ];
}

final class _RoomPeerCandidate {
  final SavedConnection connection;
  final AgentProfile profile;
  final Map<String, dynamic> catalog;
  const _RoomPeerCandidate(this.connection, this.profile, this.catalog);
  String get key => '${catalog['installation_id']}::${profile.name}';
}

final class _HostedGroupDraft {
  final String name;
  final List<HostedGroupCreateMember> members;

  final List<_RoomPeerCandidate> peers;

  /// Lead and purpose asked for, sent after `groups.create`.
  final RoomCreateTeam team;
  const _HostedGroupDraft({
    required this.name,
    required this.members,
    this.peers = const [],
    this.team = RoomCreateTeam.none,
  });
}

class _HostedGroupCreateDialog extends StatefulWidget {
  final MissionControlCopy copy;
  final String connectionId;
  final String? initialProfile;
  final List<AgentProfile> profiles;
  final MissionProfileAvatarCache? avatarCache;
  final Future<List<_RoomPeerCandidate>> Function()? loadPeers;

  /// The gateway lists `groups.context`: who leads and what the room is for
  /// can be asked for here (ccode `NewRoomDialog`).
  final bool withTeam;

  const _HostedGroupCreateDialog({
    required this.copy,
    required this.connectionId,
    required this.profiles,
    required this.avatarCache,
    this.loadPeers,
    this.initialProfile,
    this.withTeam = false,
  });

  @override
  State<_HostedGroupCreateDialog> createState() =>
      _HostedGroupCreateDialogState();
}

class _HostedGroupCreateDialogState extends State<_HostedGroupCreateDialog> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _filter = TextEditingController();
  final Set<String> _selected = {};
  List<_RoomPeerCandidate>? _peers;
  final Set<String> _selectedPeers = {};
  final TextEditingController _purpose = TextEditingController();

  /// Profile of the picked lead; null: everyone answers.
  String? _lead;
  bool _peersLoading = false;
  Future<void> _readPeers() async {
    setState(() => _peersLoading = true);
    try {
      final peers = await widget.loadPeers!();
      if (mounted) {
        setState(() {
          _peers = peers;
          _selectedPeers.retainAll(peers.map((p) => p.key));
        });
      }
    } catch (_) {
      if (mounted) setState(() => _peers = []);
    } finally {
      if (mounted) setState(() => _peersLoading = false);
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.initialProfile != null &&
        widget.profiles.any((p) => p.name == widget.initialProfile)) {
      _selected.add(widget.initialProfile!);
    }
  }

  /// Umbral a partir del cual la lista de bots deja de caber de un vistazo y
  /// el buscador deja de ser adorno. Por debajo, un campo más solo añade
  /// ruido a un diálogo que ya tiene nombre + lista + botones.
  static const int _filterThreshold = 8;

  bool get _canFilter => widget.profiles.length > _filterThreshold;

  @override
  void dispose() {
    _name.dispose();
    _filter.dispose();
    _purpose.dispose();
    super.dispose();
  }

  int get _seatCount => _selected.length + _selectedPeers.length;

  /// The name a room left unnamed gets: its members' names (Desktop
  /// `create-dialog.tsx` placeholder, ccode `defaultRoomName`).
  String get _fallbackName => defaultRoomName([
    for (final profile in widget.profiles)
      if (_selected.contains(profile.name)) profile.botListName,
    for (final peer in _peers ?? <_RoomPeerCandidate>[])
      if (_selectedPeers.contains(peer.key)) peer.profile.botListName,
  ]);

  bool get _purposeTooLong =>
      normalizeRoomPurpose(_purpose.text).runes.length > roomPurposeMaxChars;

  /// Solo filtra lo que se PINTA. `_submit` sigue recorriendo
  /// `widget.profiles`, así que un bot ya elegido que el filtro esconda sigue
  /// entrando en la sala: el filtro no puede perder selección.
  List<AgentProfile> get _visibleProfiles {
    final query = _filter.text.trim().toLowerCase();
    if (!_canFilter || query.isEmpty) return widget.profiles;
    return widget.profiles
        .where(
          (profile) =>
              profile.name.toLowerCase().contains(query) ||
              (profile.botTitle ?? '').toLowerCase().contains(query),
        )
        .toList(growable: false);
  }

  void _submit() {
    final typed = _name.text.trim();
    final name = typed.isEmpty ? _fallbackName : typed;
    if (name.isEmpty || !roomMemberCountOk(_seatCount) || _purposeTooLong) {
      return;
    }
    final members = <HostedGroupCreateMember>[
      for (final profile in widget.profiles)
        if (_selected.contains(profile.name))
          HostedGroupCreateMember.localProfile(
            profile: profile.name,
            handle: profile.name,
          ),
    ];
    final peers = [
      for (final peer in _peers ?? <_RoomPeerCandidate>[])
        if (_selectedPeers.contains(peer.key)) peer,
    ];
    final handles = members.map((m) => m.handle).toSet();
    for (final peer in peers) {
      var suffix = 1;
      var handle = peer.profile.name;
      while (!handles.add(handle)) {
        handle = '${peer.profile.name}-${suffix++}';
      }
      members.add(
        HostedGroupCreateMember.peer(
          profile: peer.profile.name,
          handle: handle,
          peerId: peer.catalog['installation_id'] as String,
          installationId: peer.catalog['installation_id'] as String,
          capabilityDigest: peer.catalog['catalog_digest'] as String,
        ),
      );
    }
    Navigator.pop(
      context,
      _HostedGroupDraft(
        name: name,
        members: List.unmodifiable(members),
        peers: peers,
        team: widget.withTeam
            ? RoomCreateTeam(
                leadProfile: _selected.contains(_lead) ? _lead : null,
                purpose: _purpose.text,
              )
            : RoomCreateTeam.none,
      ),
    );
  }

  void _toggle(String profileName) => setState(() {
    if (_selected.contains(profileName)) {
      _selected.remove(profileName);
      // A lead who is no longer in the room is no lead.
      if (_lead == profileName) _lead = null;
    } else if (_seatCount < roomCreateMaxMembers) {
      _selected.add(profileName);
    }
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final extra = _RoomsAreaCopy.of(context);
    final visibleProfiles = _visibleProfiles;
    final s = Strings.of(context);
    final fallbackName = _fallbackName;
    final canSubmit =
        (_name.text.trim().isNotEmpty || fallbackName.isNotEmpty) &&
        roomMemberCountOk(_seatCount) &&
        !_purposeTooLong;
    // A full-screen page (owner: create windows were tiny with a mini
    // scroll). The Scaffold takes the keyboard inset once and the member
    // list shares the single page scroll, so nothing is squashed when the
    // keyboard opens; Save stays in the top bar.
    return HermesFormPage(
      bodyKey: const ValueKey('mission-hosted-create-dialog'),
      title: widget.copy.createSharedRoom,
      submitLabel: widget.copy.save,
      submitKey: const ValueKey('mission-hosted-create-confirm'),
      onSubmit: canSubmit ? _submit : null,
      dirty:
          _name.text.trim().isNotEmpty ||
          _selected.isNotEmpty ||
          _selectedPeers.isNotEmpty,
      children: [
        const SizedBox(height: 4),
        TextField(
          key: const ValueKey('mission-hosted-create-name'),
          controller: _name,
          // El `autofocus` abría el teclado nada más entrar, y con
          // el diálogo ya sin margen vertical (ver el comentario de
          // `build()` sobre el inset del surface flotante) eso
          // dejaba la lista de bots reducida a una rendija de
          // media fila — "se ve todo cortito" / "cuando se abre el
          // teclado es terrible", confirmado en dispositivo real.
          // Sin autofocus el diálogo nace con el teclado cerrado y
          // la lista entera visible; el teclado solo aparece si el
          // usuario toca el campo a propósito.
          maxLength: 200,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => FocusScope.of(context).unfocus(),
          decoration: InputDecoration(
            labelText: widget.copy.sharedRoomName,
            // Left empty, the room takes its members' names.
            hintText: fallbackName.isEmpty ? null : fallbackName,
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 18),
        // Cabecera de la selección: instrucción + cuántos van
        // elegidos ahora mismo. Sin este recuento la única señal de
        // que la lista es multi-selección era el propio estado de
        // las filas, y no se leía como algo que haya que completar
        // antes de poder guardar.
        Row(
          children: [
            Expanded(
              child: Text(
                widget.copy.chooseSharedMembers,
                style: TextStyle(
                  fontSize: HermesType.valueSize,
                  fontWeight: FontWeight.w600,
                  color: colors.textSecondary,
                ),
              ),
            ),
            if (_selected.isNotEmpty || _selectedPeers.isNotEmpty)
              Text(
                widget.copy.roomMemberCount(
                  _selected.length + _selectedPeers.length,
                ),
                key: const ValueKey('mission-hosted-create-selected-count'),
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: colors.accentText,
                ),
              ),
          ],
        ),
        // Los elegidos suben arriba como pills quitables. Es la
        // respuesta directa al "todos aparecen apilados en un
        // montón": lo que llevas hecho deja de estar escondido
        // dentro de N filas casi idénticas y se ve como una lista
        // corta, propia y editable.
        const SizedBox(height: 10),
        _HostedGroupChosenStrip(
          profiles: widget.profiles,
          selected: _selected,
          avatarCache: widget.avatarCache,
          extra: extra,
          onRemove: _toggle,
        ),
        // ccode `rooms.new.fewBots`: fewer than two bots may sit in a room
        // and no other connection can lend one.
        if (widget.profiles.length < roomCreateMinMembers &&
            widget.loadPeers == null) ...[
          const SizedBox(height: 8),
          Text(
            s.roomCreateFewBots,
            key: const ValueKey('mission-hosted-create-few-bots'),
            style: TextStyle(
              fontSize: HermesType.supportSize,
              color: colors.warning,
            ),
          ),
        ] else if (_seatCount > 0 && !roomMemberCountOk(_seatCount)) ...[
          const SizedBox(height: 8),
          Text(
            s.roomCreateMembersRange,
            key: const ValueKey('mission-hosted-create-members-range'),
            style: TextStyle(
              fontSize: HermesType.supportSize,
              color: colors.textSecondary,
            ),
          ),
        ],
        if (_canFilter) ...[
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('mission-hosted-create-filter'),
            controller: _filter,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              isDense: true,
              prefixIcon: const Icon(HIcons.search_rounded, size: 19),
              hintText: widget.copy.searchAgents,
              suffixIcon: _filter.text.isEmpty
                  ? null
                  : IconButton(
                      key: const ValueKey('mission-hosted-create-filter-clear'),
                      tooltip: widget.copy.clearSearch,
                      onPressed: () => setState(() => _filter.clear()),
                      icon: const Icon(HIcons.close_rounded, size: 18),
                    ),
            ),
            onChanged: (_) => setState(() {}),
          ),
        ],
        const SizedBox(height: 10),
        if (visibleProfiles.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Text(
              widget.copy.noMatchingAgents,
              style: TextStyle(
                fontSize: HermesType.valueSize,
                color: colors.textSecondary,
              ),
            ),
          )
        else
          for (final profile in visibleProfiles)
            _HostedGroupMemberOption(
              key: ValueKey('mission-hosted-create-member-${profile.name}'),
              profile: profile,
              avatarCache: widget.avatarCache,
              selected: _selected.contains(profile.name),
              onTap: () => _toggle(profile.name),
            ),
        if (widget.loadPeers != null) ...[
          TextButton.icon(
            onPressed: _peersLoading ? null : _readPeers,
            icon: const Icon(HIcons.public),
            label: Text(Strings.of(context).botOtherConnections),
          ),
          if (_peersLoading) const LinearProgressIndicator(),
          if (_peers != null && _peers!.isEmpty)
            Text(Strings.of(context).botRoomLinkUnavailable),
          for (final peer in _peers ?? <_RoomPeerCandidate>[])
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(peer.profile.botListName),
              subtitle: Text(peer.connection.label),
              value: _selectedPeers.contains(peer.key),
              onChanged: (v) => setState(() {
                if (v == true) {
                  if (_seatCount < roomCreateMaxMembers) {
                    _selectedPeers.add(peer.key);
                  }
                } else {
                  _selectedPeers.remove(peer.key);
                }
              }),
            ),
        ],
        if (widget.withTeam) ..._teamFields(s, colors),
      ],
    );
  }

  /// Who answers (everyone or a picked bot as lead; ccode offers no `auto`
  /// at creation) and what the room is for, sent after `groups.create`.
  List<Widget> _teamFields(Strings s, HermesThemeColors colors) {
    final chosen = [
      for (final profile in widget.profiles)
        if (_selected.contains(profile.name)) profile,
    ];
    final lead = _selected.contains(_lead) ? _lead : null;
    Widget option(String? value, String label) => RadioListTile<String?>(
      key: ValueKey('mission-hosted-create-route-${value ?? 'everyone'}'),
      value: value,
      // ignore: deprecated_member_use
      groupValue: lead,
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text(label),
      // ignore: deprecated_member_use
      onChanged: (next) => setState(() => _lead = next),
    );
    return [
      const SizedBox(height: 18),
      Text(
        s.roomCtxRouting,
        style: TextStyle(
          fontSize: HermesType.valueSize,
          fontWeight: FontWeight.w600,
          color: colors.textSecondary,
        ),
      ),
      option(null, s.roomCtxRoutingEveryone),
      for (final profile in chosen)
        option(profile.name, s.roomCtxRoutingLead(profile.botListName)),
      Text(
        lead == null ? s.roomCtxEveryoneHint : s.roomCtxLeadHint,
        style: TextStyle(
          fontSize: HermesType.supportSize,
          color: colors.textSecondary,
        ),
      ),
      const SizedBox(height: 12),
      TextField(
        key: const ValueKey('mission-hosted-create-purpose'),
        controller: _purpose,
        minLines: 1,
        maxLines: 3,
        maxLength: roomPurposeMaxChars,
        decoration: InputDecoration(
          labelText: s.roomCtxPurpose,
          hintText: s.roomCtxPurposeHint,
          errorText: _purposeTooLong ? s.roomCtxErrPurpose : null,
        ),
        onChanged: (_) => setState(() {}),
      ),
    ];
  }
}

/// Pills de los bots ya elegidos para la sala compartida.
///
/// Sube arriba, junto al recuento, lo que ya llevas hecho. Sin esto la única
/// forma de saber a quién habías elegido era volver a recorrer la lista
/// entera buscando círculos marcados, que es exactamente la sensación de
/// "montón" que se reportó en dispositivo real. Cada pill se puede tocar
/// para quitar a ese bot, así que corregir un toque mal dado no obliga a
/// buscar su fila.
class _HostedGroupChosenStrip extends StatelessWidget {
  final List<AgentProfile> profiles;
  final Set<String> selected;
  final MissionProfileAvatarCache? avatarCache;
  final _RoomsAreaCopy extra;
  final ValueChanged<String> onRemove;

  const _HostedGroupChosenStrip({
    required this.profiles,
    required this.selected,
    required this.avatarCache,
    required this.extra,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final chosen = profiles
        .where((profile) => selected.contains(profile.name))
        .toList(growable: false);
    if (chosen.isEmpty) {
      return Text(
        extra.noMembersChosen,
        key: const ValueKey('mission-hosted-create-chosen-empty'),
        style: TextStyle(
          fontSize: HermesType.supportSize,
          color: colors.textTertiary,
        ),
      );
    }
    return Wrap(
      key: const ValueKey('mission-hosted-create-chosen'),
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final profile in chosen)
          Semantics(
            button: true,
            label: '${extra.removeMember} @${profile.name}',
            excludeSemantics: true,
            child: Material(
              key: ValueKey('mission-hosted-create-chosen-${profile.name}'),
              color: colors.accent.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(20),
              child: InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => onRemove(profile.name),
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(
                    HermesSpace.x1,
                    HermesSpace.x1,
                    9,
                    HermesSpace.x1,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      MissionProfileAvatar(
                        profileName: profile.name,
                        hasAvatar: profile.hasAvatar,
                        cache: avatarCache,
                        size: 22,
                        shape: profile.botShape,
                        colorHex: profile.botFaceColorHex,
                        imageKind: profile.botImageKind,
                      ),
                      const SizedBox(width: 7),
                      Text(
                        profile.botListName,
                        style: TextStyle(
                          fontSize: HermesType.supportSize,
                          fontWeight: FontWeight.w600,
                          color: colors.accentText,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Icon(
                        HIcons.close_rounded,
                        size: 14,
                        color: colors.accentText,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Fila de elección de un bot para la sala compartida.
///
/// Cada fila es su propia tarjeta separada, no un renglón de una lista
/// continua: fondo propio, esquinas redondeadas y 8 px de aire entre filas.
/// La versión anterior las apilaba con 2 px y sin fondo, así que N bots se
/// leían como un solo bloque gris indistinguible — el "montón" reportado en
/// dispositivo real.
///
/// El estado elegido no se juega a un detalle: tinte de acento en todo el
/// fondo, borde de acento, nombre en negrita y círculo relleno con check.
/// Sin elegir, el círculo queda vacío sobre un fondo neutro.
class _HostedGroupMemberOption extends StatelessWidget {
  final AgentProfile profile;
  final MissionProfileAvatarCache? avatarCache;
  final bool selected;
  final VoidCallback onTap;

  const _HostedGroupMemberOption({
    required this.profile,
    required this.avatarCache,
    required this.selected,
    required this.onTap,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final title = profile.botListName;
    final radius = BorderRadius.circular(18);
    return Padding(
      padding: const EdgeInsets.only(bottom: HermesSpace.x2),
      child: Semantics(
        selected: selected,
        child: Material(
          color: selected
              ? colors.accent.withValues(alpha: 0.16)
              : colors.surfaceVariant.withValues(alpha: 0.5),
          borderRadius: radius,
          child: InkWell(
            borderRadius: radius,
            onTap: onTap,
            child: Container(
              decoration: BoxDecoration(
                borderRadius: radius,
                border: Border.all(
                  color: selected ? colors.accent : Colors.transparent,
                  width: 1.5,
                ),
              ),
              constraints: const BoxConstraints(minHeight: 56),
              padding: const EdgeInsets.symmetric(
                horizontal: 11,
                vertical: HermesSpace.x2,
              ),
              child: Row(
                children: [
                  MissionProfileAvatar(
                    profileName: profile.name,
                    hasAvatar: profile.hasAvatar,
                    cache: avatarCache,
                    size: 38,
                    shape: profile.botShape,
                    colorHex: profile.botFaceColorHex,
                    imageKind: profile.botImageKind,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: HermesType.bodySize,
                            fontWeight: selected
                                ? FontWeight.w700
                                : FontWeight.w600,
                            color: selected
                                ? colors.accentText
                                : colors.textPrimary,
                          ),
                        ),
                        if (title != profile.name)
                          Text(
                            '@${profile.name}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.textSecondary,
                              fontSize: 12,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Container(
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      color: selected ? colors.accent : Colors.transparent,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: selected
                            ? colors.accent
                            : colors.divider.withValues(alpha: 0.9),
                        width: 1.6,
                      ),
                    ),
                    child: selected
                        ? Icon(
                            HIcons.check_rounded,
                            size: 15,
                            color: colors.accentText,
                          )
                        : null,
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

enum _WorkspaceActionKind { select, create, edit, delete }

final class _WorkspaceAction {
  final _WorkspaceActionKind kind;
  final MissionOrganization? organization;

  const _WorkspaceAction(this.kind, [this.organization]);
}

class _WorkspaceSheet extends StatelessWidget {
  final MissionControlCopy copy;
  final List<MissionOrganization> organizations;
  final String? selectedId;
  final bool readOnly;

  const _WorkspaceSheet({
    required this.copy,
    required this.organizations,
    required this.selectedId,
    required this.readOnly,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return SafeArea(
      top: false,
      child: ListView(
        key: const ValueKey('mission-workspace-sheet'),
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(
          HermesSpace.x3,
          0,
          HermesSpace.x3,
          18,
        ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              HermesSpace.x2,
              0,
              HermesSpace.x2,
              14,
            ),
            child: Text(
              copy.workspaces,
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w700,
                letterSpacing: -0.25,
              ),
            ),
          ),
          Material(
            color: selectedId == null
                ? colors.accent.withValues(alpha: 0.08)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
            child: ListTile(
              key: const ValueKey('mission-workspace-all'),
              leading: const Icon(HIcons.hub_outlined),
              title: Text(copy.allAgents),
              subtitle: Text(copy.title),
              trailing: selectedId == null
                  ? Icon(HIcons.check_rounded, color: colors.accentText)
                  : null,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              onTap: () => Navigator.pop(
                context,
                const _WorkspaceAction(_WorkspaceActionKind.select),
              ),
            ),
          ),
          for (final organization in organizations)
            Builder(
              builder: (context) {
                final manager = organization.managerProfile?.trim();
                final agentCount = copy.workspaceAgentCount(
                  organization.profileNames.length,
                );
                final subtitle = manager == null || manager.isEmpty
                    ? agentCount
                    : '@$manager · $agentCount';
                return Material(
                  color: organization.id == selectedId
                      ? colors.accent.withValues(alpha: 0.08)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(14),
                  child: ListTile(
                    key: ValueKey('mission-workspace-${organization.id}'),
                    leading: CircleAvatar(
                      backgroundColor: colors.surfaceVariant,
                      child: Text(
                        organization.name.characters.first.toUpperCase(),
                      ),
                    ),
                    title: Text(organization.name),
                    subtitle: Text(subtitle),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (organization.id == selectedId)
                          Icon(HIcons.check_rounded, color: colors.accentText),
                        if (!readOnly)
                          HermesMenuButton<_WorkspaceActionKind>(
                            key: ValueKey(
                              'mission-workspace-menu-${organization.id}',
                            ),
                            icon: const Icon(HIcons.more_horiz_rounded),
                            onSelected: (kind) => Navigator.pop(
                              context,
                              _WorkspaceAction(kind, organization),
                            ),
                            actions: (_) => [
                              HermesAction(
                                value: _WorkspaceActionKind.edit,
                                label: copy.editOrganization,
                              ),
                              HermesAction(
                                value: _WorkspaceActionKind.delete,
                                label: copy.delete,
                                destructive: true,
                              ),
                            ],
                          ),
                      ],
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    onTap: () => Navigator.pop(
                      context,
                      _WorkspaceAction(
                        _WorkspaceActionKind.select,
                        organization,
                      ),
                    ),
                  ),
                );
              },
            ),
          if (!readOnly) ...[
            const SizedBox(height: 8),
            Divider(color: colors.divider.withValues(alpha: 0.55)),
            ListTile(
              key: const ValueKey('mission-workspace-create'),
              leading: const Icon(HIcons.add_rounded),
              title: Text(copy.createOrganization),
              onTap: () => Navigator.pop(
                context,
                const _WorkspaceAction(_WorkspaceActionKind.create),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Bots home (Dots style, owner variant C) over [DotsHomeView]: the main
/// bot on top, the team grid and the room cards, all derived from this
/// screen's one snapshot (presence from each canonical Bot Chat, canonical
/// preview/time, `ui_meta` pins/hidden) plus the hosted `groups.*` rooms.
class _BotsTab extends StatefulWidget {
  /// The roster is the first thing in the page: it may scroll under the
  /// floating header.
  final bool underHeader;
  final SharedPreferences prefs;
  final String connectionId;
  final MissionBackendSnapshot snapshot;
  final MissionProjection projection;
  final MissionControlCopy copy;
  final MissionProfileAvatarCache? avatarCache;
  final ValueNotifier<bool> searchOpen;
  final ValueChanged<MissionAgent> onOpenChat;
  final ValueChanged<BotRosterEntry> onBotActions;
  final ValueChanged<BotRosterEntry>? onOpenScreen;
  final BotScreenAccess? screenAccess;
  final ValueChanged<RoomRosterEntry> onOpenRoom;
  final ValueChanged<RoomRosterEntry>? onRoomActions;
  final VoidCallback? onAttention;
  final String? attentionSummary;
  final VoidCallback? onCreateAgent;
  final Future<void> Function() onRefresh;
  final Map<String, int> threadNeeds;
  final ValueChanged<BotRosterEntry>? onThreadNeeds;

  const _BotsTab({
    this.threadNeeds = const {},
    this.onThreadNeeds,
    this.underHeader = false,
    required this.prefs,
    required this.connectionId,
    required this.snapshot,
    required this.projection,
    required this.copy,
    required this.avatarCache,
    required this.searchOpen,
    required this.onOpenChat,
    required this.onBotActions,
    this.onOpenScreen,
    this.screenAccess,
    required this.onOpenRoom,
    this.onRoomActions,
    required this.onRefresh,
    this.onAttention,
    this.attentionSummary,
    this.onCreateAgent,
  });

  @override
  State<_BotsTab> createState() => _BotsTabState();
}

class _BotsTabState extends State<_BotsTab> {
  (HostedGroupsSnapshot, int, AttentionSummary)? _attentionCache;

  @override
  void initState() {
    super.initState();
    RoomLocalPrefs.changes.addListener(_onAcksChanged);
  }

  @override
  void dispose() {
    RoomLocalPrefs.changes.removeListener(_onAcksChanged);
    super.dispose();
  }

  // Opening a room or dismissing a card there acknowledges it: the amber
  // "needs you" on its row and on its bots goes out right away.
  void _onAcksChanged() {
    if (mounted) setState(() {});
  }

  AttentionSummary get _attention {
    final groups = widget.snapshot.hostedGroups;
    final revision = RoomLocalPrefs.changes.value;
    final cached = _attentionCache;
    if (cached != null &&
        identical(cached.$1, groups) &&
        cached.$2 == revision) {
      return cached.$3;
    }
    final prefs = SharedPreferencesRoomPrefs(widget.prefs);
    final summary = AttentionSummary.fromSnapshot(groups, acks: prefs.acksFor);
    _attentionCache = (groups, revision, summary);
    return summary;
  }

  List<BotRosterEntry> _bots() {
    final groups = widget.snapshot.hostedGroups;
    final attention = _attention;
    final now = DateTime.now();
    return [
      for (final agent in widget.projection.agents)
        BotRosterEntry.from(
          agent: agent,
          live: BotLiveStatus.forAgent(agent: agent, now: now, rooms: groups),
          hasAttention: attention
              .forProfile(agent.profile.name, groups)
              .isNotEmpty,
          now: now,
        ),
    ];
  }

  List<RoomRosterEntry> _rooms() {
    final snapshot = widget.snapshot;
    final hosted = snapshot.hostedGroups;
    final prefs = SharedPreferencesRoomPrefs(widget.prefs);
    return RoomRosterEntry.build(
      hosted: hosted,
      attention: _attention,
      localProfiles: {for (final p in snapshot.profiles) p.name: p},
      identityFor: snapshot.roomIdentity,
      seenSeqFor: (room) => prefs.acksFor(room).seenSeq,
    );
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    final unsupported =
        widget.snapshot.profilesCapability ==
        MissionCapabilityState.unsupported;
    return DotsHomeView(
      bots: unsupported ? const [] : _bots(),
      threadNeeds: widget.threadNeeds,
      onThreadNeeds: widget.onThreadNeeds,
      rooms: _rooms(),
      avatarCache: widget.avatarCache,
      searchOpen: widget.searchOpen,
      onOpenBot: (entry) => widget.onOpenChat(entry.agent),
      onBotActions: widget.onBotActions,
      onOpenScreen: widget.onOpenScreen,
      screenAccess: widget.screenAccess,
      onOpenRoom: widget.onOpenRoom,
      onRoomActions: widget.onRoomActions,
      onAttention: widget.onAttention,
      attentionSummary: widget.attentionSummary,
      onRefresh: widget.onRefresh,
      clipBehavior: widget.underHeader ? hermesUnderHeader : Clip.hardEdge,
      roomsNotice: _UnreadableRoomsNotice.of(
        widget.snapshot,
        onRetry: widget.onRefresh,
      ),
      header: [if (unsupported) _MessageCard(text: copy.profilesUnavailable)],
      emptyState: _LoungeEmptyState(
        icon: HIcons.smart_toy_outlined,
        message: copy.noBots,
        actionLabel: copy.newAgent,
        onAction: widget.onCreateAgent,
      ),
    );
  }
}

typedef _RoomDraftScope = ({
  ChatDraftStore store,
  String connectionId,
  String profile,
});

/// Hosted room workspace: delegates to the spec 070 [RoomScreen] (group
/// layout, round panel, approvals, activity, shared composer). Mission
/// Control keeps owning the authority checks for mutations (`onSend`,
/// `onRename`, `onStop`, `onDisband`) and the incremental room read
/// (`onRead`: `groups.state` + driver status + `RoomLogCursor`).
class _HostedRoomWorkspace extends StatefulWidget {
  final RoomMirrorIdentity? Function(HostedGroupRoom) identityFor;
  final _RoomDraftScope draftScope;
  final List<MissionAgent> Function() agents;
  final KanbanBoard? Function() board;
  final Future<void> Function() refreshPresence;
  final HostedGroupRoom room;
  final Future<HostedGroupWorkspaceReadback> Function(HostedGroupRoom)? onRead;
  final HostedGroupLogPage? log;
  final MissionControlCopy copy;
  final MissionProfileAvatarCache? avatarCache;

  /// See [RoomScreen.changes] and [RoomScreen.pushesLive].
  final Stream<TuiGatewayEvent>? changes;
  final bool Function()? pushesLive;

  /// Local profiles of this connection by name: a member owned by the
  /// room's authority that matches one is one of your own Bots (real face,
  /// profile link). Federated members never resolve here.
  final Map<String, AgentProfile> localProfiles;

  /// See `_RoomsTab.onOpenMember`.
  final ValueChanged<String> onOpenMember;

  /// Opens a member's room session chat (profile, durable session id).
  final Future<void> Function(String profile, String storedSessionId)?
  onOpenMemberSession;
  final bool canSend;
  final bool canRename;
  final bool canStop;
  final bool canDisband;

  /// `groups.context`, `groups.continue` and `groups.discard` are listed
  /// (Hermes 0.23.4). They go over the pooled socket, as approvals do.
  final bool canEditTeam;
  final bool canContinue;
  final bool canDiscard;

  final Future<HostedGroupWorkspaceReadback> Function(
    String text,
    HostedGroupSendAttempt attempt,
  )
  onSend;
  final Future<HostedGroupWorkspaceReadback> Function(String name) onRename;
  final Future<HostedGroupWorkspaceReadback> Function() onStop;
  final Future<HostedGroupWorkspaceReadback> Function() onDisband;

  /// Reads a file of the room's own store; null when the server does not
  /// list `groups.attachment.download`.
  final RoomStoredFileDownload? onDownloadAttachment;

  /// Sends files through the room's own store; null when the server does
  /// not list `groups.attachment.upload`.
  final RoomFileStore? fileStore;

  const _HostedRoomWorkspace({
    required this.identityFor,
    required this.draftScope,
    required this.room,
    required this.agents,
    required this.board,
    required this.refreshPresence,
    this.onRead,
    required this.log,
    required this.copy,
    required this.avatarCache,
    this.changes,
    this.pushesLive,
    required this.localProfiles,
    required this.onOpenMember,
    this.onOpenMemberSession,
    this.onDownloadAttachment,
    this.fileStore,
    required this.canSend,
    required this.canRename,
    required this.canStop,
    required this.canDisband,
    this.canEditTeam = false,
    this.canContinue = false,
    this.canDiscard = false,
    required this.onSend,
    required this.onRename,
    required this.onStop,
    required this.onDisband,
  });

  @override
  State<_HostedRoomWorkspace> createState() => _HostedRoomWorkspaceState();
}

class _HostedRoomWorkspaceState extends State<_HostedRoomWorkspace> {
  SavedConnection? _connection;
  VoiceRoomDictation? _dictation;
  RoomLocalPrefs? _prefs;
  bool _resolved = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_resolved) return;
    _resolved = true;
    // The room route lives under the app Navigator, not under Mission
    // Control: resolve the connection and voice engine from the app.
    final app = context.findAncestorStateOfType<HermesAppState>();
    if (app != null) {
      for (final connection in app.connManager.getConnections()) {
        if (connection.id == widget.draftScope.connectionId) {
          _connection = connection;
          break;
        }
      }
      _prefs = SharedPreferencesRoomPrefs(app.connManager.prefs);
      final connection = _connection;
      if (connection != null && !connection.readOnly && widget.canSend) {
        _dictation = VoiceRoomDictation(
          voice: app.voice,
          connection: connection,
          profile: widget.draftScope.profile,
        );
      }
    }
  }

  @override
  void dispose() {
    _dictation?.dispose();
    super.dispose();
  }

  /// Path attachments through the Dashboard; with
  /// `groups.attachment.download`, the room's stored files as well.
  RoomAttachmentActions? _attachmentActions(
    SavedConnection? connection,
    _RoomDraftScope scope,
  ) {
    final files = connection == null
        ? null
        : DashboardRoomAttachmentActions(
            connection: connection,
            profile: scope.profile,
          );
    final download = widget.onDownloadAttachment;
    if (download == null) return files;
    return StoreRoomAttachmentActions(
      files: files,
      scope: '${scope.connectionId}\u0000${scope.profile}',
      roomId: widget.room.roomId,
      download: download,
    );
  }

  AgentProfile? _profileFor(HostedGroupMember member) =>
      member.owner.connectionId == widget.room.authorityGatewayId
      ? widget.localProfiles[member.owner.profile]
      : null;

  @override
  Widget build(BuildContext context) {
    final connection = _connection;
    final read = widget.onRead;
    final identity = widget.identityFor(widget.room);
    final scope = widget.draftScope;
    final writable = connection != null && !connection.readOnly;
    return RoomScreen(
      key: const ValueKey('mission-hosted-room-workspace'),
      room: widget.room,
      log: widget.log,
      changes: widget.changes,
      pushesLive: widget.pushesLive,
      gateway: CallbackRoomGateway(
        onRead:
            read ?? (_) => Future.error(StateError('room refresh unavailable')),
        onSend: widget.onSend,
        onRename: widget.onRename,
        onStop: widget.onStop,
        onDisband: widget.onDisband,
        onApprove: writable
            ? (action, choice) => pooledRoomApprove(
                connection,
                roomId: widget.room.roomId,
                action: action,
                choice: choice,
              )
            : null,
        onReadTeam: connection == null
            ? null
            : () => pooledRoomTeamRead(
                connection,
                roomId: widget.room.roomId,
              ),
        onSetTeam: writable && widget.canEditTeam
            ? (edit) => pooledRoomSetTeam(
                connection,
                roomId: widget.room.roomId,
                edit: edit,
              )
            : null,
        onContinue: writable && widget.canContinue
            ? (discussion) => pooledRoomContinue(
                connection,
                roomId: widget.room.roomId,
                discussionEventId: discussion,
              )
            : null,
        onDiscard: writable && widget.canDiscard
            ? (attempt) => pooledRoomDiscard(
                connection,
                roomId: widget.room.roomId,
                attempt: attempt,
              )
            : null,
      ),
      capabilities: RoomCapabilities(
        canSend: widget.canSend,
        canRename: widget.canRename,
        canStop: widget.canStop,
        canDisband: widget.canDisband,
        // `groups.approve` is checked against live capabilities on the
        // pooled socket; the server matches the exact `request_id`.
        canApprove: writable && widget.canSend,
        // `groups.retry` stays retired in Console until upstream binds it
        // to revision/log position (docs/hosted_identity_transition_matrix).
        canRetry: false,
        canAnswerPrompts: writable && widget.canSend,
        // No capability RPC declares `session.compress` yet, so the room
        // Compress history row stays hidden until the server publishes one.
        canCompressMembers: false,
        canEditTeam: writable && widget.canEditTeam,
        canContinue: writable && widget.canContinue,
        canDiscard: writable && widget.canDiscard,
      ),
      // Member questions/approvals the room projection does not carry, read
      // from each member's own session on the pooled socket.
      memberPrompts: connection == null
          ? null
          : GatewayRoomMemberPrompts(
              (method, params) =>
                  pooledRoomPromptRequest(connection, method, params),
            ),
      memberCompressor: connection == null || connection.readOnly
          ? null
          : GatewayRoomMemberCompressor(
              (method, params) =>
                  pooledRoomPromptRequest(connection, method, params),
            ),
      // Live steps of working local members, read-only (replay ring tail).
      memberLive: connection == null
          ? null
          : GatewayRoomMemberLive(
              (method, params) =>
                  pooledRoomPromptRequest(connection, method, params),
            ),
      onOpenMemberChat: switch (widget.onOpenMemberSession) {
        final open? => (member, stored) {
          if (_profileFor(member) != null) {
            unawaited(open(member.owner.profile, stored));
          }
        },
        null => null,
      },
      profileFor: _profileFor,
      avatarCache: widget.avatarCache,
      prefs: _prefs ?? MemoryRoomPrefs(),
      drafts: ChatDraftRoomStore(
        store: scope.store,
        connectionId: scope.connectionId,
        profile: scope.profile,
        sessionId:
            'mob-room-${base64Url.encode(utf8.encode(jsonEncode([widget.room.authorityGatewayId, widget.room.roomId])))}',
      ),
      uploader: writable ? DashboardRoomAttachmentUploader(connection) : null,
      fileStore: writable ? widget.fileStore : null,
      attachmentActions: _attachmentActions(connection, scope),
      dictation: _dictation,
      displayName: identity?.name,
      roomAvatar: identity?.image == null
          ? null
          : RoomMirrorAvatar(
              image: identity!.image!,
              size: 28,
              fallback: const Icon(HIcons.groups_outlined, size: 28),
            ),
      onOpenMember: (member) {
        if (_profileFor(member) != null) {
          widget.onOpenMember(member.owner.profile);
        }
      },
    );
  }
}

final class _RoomsAreaCopy {
  final Strings _strings;

  const _RoomsAreaCopy._(this._strings);

  factory _RoomsAreaCopy.of(BuildContext context) =>
      _RoomsAreaCopy._(Strings.of(context));

  String get removeMember => _strings.i18n131RoomsRemoveMember;
  String get noMembersChosen => _strings.i18n131RoomsNoMembersChosen;
}

class _LoungeEmptyState extends StatelessWidget {
  final IconData icon;
  final String message;
  final String actionLabel;
  final VoidCallback? onAction;

  const _LoungeEmptyState({
    required this.icon,
    required this.message,
    required this.actionLabel,
    required this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 21, color: colors.textDisabled),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  message,
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 13.5,
                    height: 1.35,
                  ),
                ),
                if (onAction != null) ...[
                  const SizedBox(height: 6),
                  TextButton(
                    onPressed: onAction,
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(48, 48),
                      alignment: AlignmentDirectional.centerStart,
                    ),
                    child: Text(actionLabel),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Fila única de bot para todo Mission Control: tap abre la ficha del bot
/// (`_AgentDetail`) y mantener pulsado/el overflow abre la hoja de acciones
/// rápidas (fijar, ocultar, abrir chat, ver detalles). Cuando el snapshot ya
/// contiene la sesión pineada oficialmente, la fila muestra su preview y hora
/// como en Bot Mode.
class _OrganizationDraft {
  final String name;
  final Set<String> profileNames;
  final String? managerProfile;

  const _OrganizationDraft({
    required this.name,
    required this.profileNames,
    this.managerProfile,
  });
}

class _OrganizationEditor extends StatefulWidget {
  final MissionControlCopy copy;
  final List<AgentProfile> profiles;
  final MissionOrganization? existing;

  const _OrganizationEditor({
    required this.copy,
    required this.profiles,
    this.existing,
  });

  @override
  State<_OrganizationEditor> createState() => _OrganizationEditorState();
}

class _OrganizationEditorState extends State<_OrganizationEditor> {
  late final TextEditingController _name;
  late final Set<String> _selected;
  String? _manager;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.existing?.name ?? '');
    _selected = {...?widget.existing?.profileNames};
    _manager = widget.existing?.managerProfile;
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isEmpty || name.runes.length > 64) return;
    Navigator.pop(
      context,
      _OrganizationDraft(
        name: name,
        profileNames: Set.unmodifiable(_selected),
        managerProfile: _selected.contains(_manager) ? _manager : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Sin `+ viewInsets.bottom`: ver el comentario largo en
    // `_HostedGroupCreateDialogState.build`. La superficie flotante ya
    // descuenta el teclado dos veces (desplazamiento + `maxHeight`), y
    // sumarlo aquí dentro dejaba el formulario sin altura útil con el
    // teclado abierto.
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        HermesSpace.x5,
        HermesSpace.x5,
        HermesSpace.x5,
        HermesSpace.x5,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.existing == null
                  ? widget.copy.createOrganization
                  : widget.copy.editOrganization,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 18),
            TextField(
              key: const ValueKey('organization-name'),
              controller: _name,
              maxLength: 64,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                labelText: widget.copy.organizationName,
                hintText: widget.copy.organizationHint,
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 10),
            Text(widget.copy.chooseProfiles),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: widget.profiles.map((profile) {
                final selected = _selected.contains(profile.name);
                return FilterChip(
                  label: Text(profile.name),
                  selected: selected,
                  onSelected: (value) => setState(() {
                    if (value) {
                      _selected.add(profile.name);
                    } else {
                      _selected.remove(profile.name);
                      if (_manager == profile.name) _manager = null;
                    }
                  }),
                );
              }).toList(),
            ),
            if (_selected.isNotEmpty) ...[
              const SizedBox(height: 12),
              HermesSelectField<String>(
                value: _manager ?? '',
                decoration: InputDecoration(
                  labelText: widget.copy.managerLabel,
                ),
                options: [
                  const HermesOption(value: '', label: '—'),
                  for (final profile in _selected)
                    HermesOption(value: profile, label: profile),
                ],
                onChanged: (value) =>
                    setState(() => _manager = value.isEmpty ? null : value),
              ),
            ],
            const SizedBox(height: 20),
            Row(
              children: [
                Expanded(
                  child: TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(widget.copy.cancel),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: _name.text.trim().isEmpty ? null : _save,
                    child: Text(widget.copy.save),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _MessageCard extends StatelessWidget {
  final String text;

  const _MessageCard({required this.text});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(
      horizontal: 2,
      vertical: HermesSpace.x3,
    ),
    child: Text(text),
  );
}

/// Rooms the server listed that this Console could not read: said plainly,
/// with a retry, so a partial list never passes for the whole one. Only
/// names of rows that did parse are shown; nothing of a rejected row is.
class _UnreadableRoomsNotice extends StatelessWidget {
  final List<HostedGroupUnreadableRoom> rooms;
  final Future<void> Function() onRetry;

  /// The room list read itself failed: what is shown, if anything, is the
  /// last good list.
  final bool loadFailed;

  const _UnreadableRoomsNotice({
    required this.rooms,
    required this.onRetry,
    this.loadFailed = false,
    this.detail,
  });

  /// Which read failed, by method and code or kind, never its text:
  /// `groups.list · timeout`, `groups.list · 5113`. Hermes Desktop shows
  /// the read error next to its room list (`canonical-group-registry.tsx`);
  /// here it is what a user can quote when rooms do not load.
  final String? detail;

  static String failureLabel(Object error) => switch (error) {
    TuiGatewayRpcError(:final method, :final failureKind?) =>
      '$method · ${failureKind.name}',
    TuiGatewayRpcError(:final method, :final code?) => '$method · $code',
    TuiGatewayRpcError(:final method) => method,
    _ => '${error.runtimeType}',
  };

  /// The notice [snapshot] calls for, or null when every room loaded.
  static _UnreadableRoomsNotice? of(
    MissionBackendSnapshot snapshot, {
    required Future<void> Function() onRetry,
  }) {
    final hosted = snapshot.hostedGroups;
    final loadFailed =
        snapshot.failures.containsKey('hostedGroups') &&
        snapshot.hostedGroupsCapability == MissionCapabilityState.unavailable;
    if (!loadFailed && hosted.unreadableRooms.isEmpty) return null;
    return _UnreadableRoomsNotice(
      rooms: hosted.unreadableRooms,
      onRetry: onRetry,
      loadFailed: loadFailed,
      detail: switch (loadFailed ? snapshot.failures['hostedGroups'] : null) {
        final error? => failureLabel(error),
        null => null,
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final names = [for (final room in rooms) ?room.name];
    final caption = TextStyle(
      fontSize: HermesType.captionSize,
      color: colors.textSecondary,
    );
    final heading = TextStyle(
      fontWeight: FontWeight.w600,
      color: colors.textPrimary,
    );
    return Container(
      key: const ValueKey('mission-rooms-unreadable'),
      margin: const EdgeInsets.symmetric(vertical: HermesSpace.x2),
      padding: const EdgeInsets.fromLTRB(
        HermesSpace.x3,
        HermesSpace.x3,
        HermesSpace.x2,
        HermesSpace.x2,
      ),
      decoration: BoxDecoration(
        color: colors.warning.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  HIcons.warning_amber_rounded,
                  size: 18,
                  color: colors.warning,
                ),
              ),
              const SizedBox(width: HermesSpace.x2),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (loadFailed)
                      Text(
                        s.roomsLoadFailedTitle,
                        key: const ValueKey('mission-rooms-load-failed'),
                        style: heading,
                      ),
                    if (rooms.isNotEmpty) ...[
                      Text(s.roomsUnreadableTitle(rooms.length), style: heading),
                      if (names.isNotEmpty)
                        Text(
                          s.roomsUnreadableNamed(
                            withoutBidiControls(names.take(3).join(', ')),
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: caption,
                        ),
                      const SizedBox(height: 2),
                      Text(
                        s.roomsUnreadableBody,
                        key: const ValueKey('mission-rooms-unreadable-body'),
                        style: caption,
                      ),
                    ],
                    if (detail case final detail?)
                      Text(
                        detail,
                        key: const ValueKey('mission-rooms-read-detail'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: caption,
                      ),
                  ],
                ),
              ),
            ],
          ),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton(
              key: const ValueKey('mission-rooms-unreadable-retry'),
              onPressed: () => unawaited(onRetry()),
              child: Text(s.commonRetry),
            ),
          ),
        ],
      ),
    );
  }
}

class _InlineNotice extends StatelessWidget {
  final IconData icon;
  final String text;

  const _InlineNotice({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
        horizontal: HermesSpace.x4,
        vertical: 9,
      ),
      color: colors.warning.withValues(alpha: 0.08),
      child: Row(
        children: [
          Icon(icon, size: 17, color: colors.warning),
          const SizedBox(width: 9),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 12))),
        ],
      ),
    );
  }
}

/// One bot of the kept roster: its name and the name it shows.
typedef _KeptBot = ({String name, String label});

/// How Bots keeps the last roster read ([ScreenSnapshots]): names only,
/// at most 200, never a status, a session or a room.
const _keptRoster = ScreenSnapshotKind<List<_KeptBot>>(
  'bots_roster',
  encode: _encodeKeptBots,
  decode: _decodeKeptBots,
  maxBytes: 32 * 1024,
);

Object? _encodeKeptBots(List<_KeptBot> bots) => [
  for (final bot in bots.take(200))
    {
      'name': bot.name.length > 64 ? bot.name.substring(0, 64) : bot.name,
      'label': bot.label.length > 120 ? bot.label.substring(0, 120) : bot.label,
    },
];

List<_KeptBot>? _decodeKeptBots(Object? json) {
  if (json is! List) return null;
  final bots = <_KeptBot>[];
  for (final row in json.take(200)) {
    if (row is! Map) return null;
    final name = row['name'];
    final label = row['label'];
    if (name is! String || label is! String || name.isEmpty) return null;
    bots.add((name: name, label: label.isEmpty ? name : label));
  }
  return bots;
}

/// The kept roster while the first read is pending: names under a thin
/// progress line, nothing to tap (no status is known yet, so none is
/// shown: an idle face would claim «free» without proof).
class _KeptBotsList extends StatelessWidget {
  const _KeptBotsList({required this.bots});

  final List<_KeptBot> bots;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Column(
      key: const ValueKey('mission-kept-roster'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const LinearProgressIndicator(minHeight: 2),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: bots.length,
            itemBuilder: (context, index) {
              final bot = bots[index];
              return ListTile(
                key: ValueKey('mission-kept-bot-${bot.name}'),
                enabled: false,
                leading: CircleAvatar(
                  radius: 16,
                  backgroundColor: colors.surfaceVariant,
                  child: Text(
                    bot.label.isEmpty
                        ? '?'
                        : bot.label.characters.first.toUpperCase(),
                    style: TextStyle(color: colors.textSecondary),
                  ),
                ),
                title: Text(
                  bot.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _CenteredState extends StatelessWidget {
  final IconData icon;
  final String text;
  final bool loading;
  final String? actionLabel;
  final VoidCallback? onAction;

  const _CenteredState({
    required this.icon,
    required this.text,
    this.loading = false,
    this.actionLabel,
    this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (loading)
              const ConsoleLoader.large(showLabel: false)
            else
              Icon(icon, size: 42, color: colors.textDisabled),
            const SizedBox(height: 14),
            Text(text, textAlign: TextAlign.center),
            if (actionLabel != null) ...[
              const SizedBox(height: 14),
              TextButton(onPressed: onAction, child: Text(actionLabel!)),
            ],
          ],
        ),
      ),
    );
  }
}

/// A room message was accepted: wake the background listener now so the
/// round's Live Update and its finished card do not wait for the idle tick.
Future<T> _kickRoomWatchAfter<T>(Future<T> send) async {
  final result = await send;
  unawaited(BackgroundListener.kickRoomWatch());
  return result;
}

/// A partial room refresh that must fall back to a full reload.
final class _PartialRoomsFailure {
  final Object error;
  const _PartialRoomsFailure(this.error);
}
