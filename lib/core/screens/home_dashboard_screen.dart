export '../widgets/session_status_tone.dart'
    show readableActivityTone, resolveActivityTone;

import 'package:hermes_android/core/design/hicons.dart';
import 'dart:async';
import '../bots/data/gateway_socket_meter.dart';
import '../services/app_lock_sensitive_read_fence.dart';
import 'dart:io';
import '../widgets/battery_optimization_prompt.dart';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:http/http.dart' as http;

import '../app_header_title.dart';
import '../bots/state/attention.dart';
import '../bots/state/mission_live_chats.dart';
import '../bots/ui/profile/profile_hub_screen.dart';
import '../bots/ui/room/room_launcher.dart';
import '../bots/ui/room/room_prefs.dart';
import '../home/home_now.dart';
import '../home/board/home_board_catalog.dart' show HomeWidgetCatalog;
import '../home/board/home_board_data.dart';
import '../home/board/home_board_kit.dart';
import '../home/board/home_board_model.dart';
import '../home/board/home_board_store.dart';
import '../home/board/home_limits.dart' show homeWidgetLimits;
import '../home/board/home_board_view.dart';
import '../home/home_feed_cache.dart';
import '../home/home_sources.dart';
import '../models/account_usage_limits.dart';
import '../models/cron_job.dart';
import '../models/hosted_groups.dart';
import '../models/kanban.dart';
import '../models/mission_control.dart';
import '../services/approval_policy.dart';
import '../services/connection_status.dart';
import '../services/cron_repository.dart';
import '../services/kanban_client.dart';
import '../services/kanban_watch_board.dart';
import '../services/screen_snapshots.dart';
import '../services/launcher_widget_chats.dart';
import '../services/launcher_widget_cron.dart';
import '../services/launcher_widget_tasks.dart';
import '../services/mission_snapshot_cache.dart';
import '../console_agents/agent_chats_feed.dart';
import '../console_agents/agent_thread_controller.dart';
import '../console_agents/console_agents_directory.dart';
import '../console_agents/console_agents_errors.dart';
import '../console_agents/console_agents_hub.dart';
import '../console_agents/console_agents_models.dart' show AgentSession;
import '../console_agents/ui/agents_texts.dart';
import '../console_agents/ui/server_agents_screen.dart' show openAgentThread;
import '../console_agents/console_agents_work_models.dart';
import '../console_agents/ui/agent_thread_title.dart';
import '../console_agents/ui/work/work_navigation.dart' show openWorkOrChat;
import '../console_agents/work_feed.dart';
import '../console_agents/work_servers_watch.dart';
import 'cron_detail_page.dart' show cronParseTime;
import 'cron_screen.dart';
import '../config/feature_flags.dart';
import '../models/core_read.dart';
import '../models/desktop_active_session.dart';
import '../models/home_widget_snapshot.dart';
import '../models/session_live_status.dart';
import '../navigation/chat_route.dart';
import '../navigation/enclosing_route.dart';
import '../services/active_profile_scope.dart';
import '../services/bot_roster_store.dart';
import '../services/active_chat_service.dart';
import '../services/app_lock.dart';
import '../services/connection_manager.dart';
import 'dashboard_sign_in.dart';
import '../services/new_session_factory.dart';
import '../services/chat_draft_store.dart';
import '../services/drawer_gesture_exclusion.dart';
import '../services/global_activity_aggregate.dart';
import '../services/home_widget_publisher.dart';
import '../services/cold_start_store.dart';
import '../services/roster_known_filter.dart';
import '../services/session_archive.dart';
import '../services/session_repository.dart';
import '../services/screen_read_timing.dart';
import '../services/session_deletion.dart';
import '../services/tui_gateway_client.dart';
import '../services/shared_gateway_pool.dart';
import '../services/mission_snapshot_prewarm.dart';
import '../services/model_picker_prewarm.dart';
import '../services/models_snapshot.dart';
import '../services/onboarding_arrival.dart';
import '../theme/app_theme.dart';
import '../utils/home_recent_sessions.dart';
import '../utils/session_title.dart';
import '../utils/short_server_path.dart';
import '../widgets/seasonal_mark.dart';
import '../widgets/onstage_gate.dart';
import '../widgets/attachment_source_sheet.dart';
import '../shell/gesture_dock.dart' show gestureDockFootprint;
import '../shell/dock_activity_sheet.dart' show DockActivityFeed;
import '../widgets/dock.dart';
import '../widgets/dock_shortcuts.dart';
import '../widgets/dock_style.dart' show dockShowsBack;
import '../widgets/hermes_drawer.dart';
import '../widgets/profile_scope.dart';
import '../widgets/profile_switcher.dart';
import '../widgets/profile_face.dart';
import 'profiles_screen.dart';
import '../widgets/hermes_notice.dart';
import '../widgets/hermes_premium_ui.dart';
import '../design/tokens.dart' show HermesSpace, HermesType;
import '../widgets/hermes_ui.dart' show HermesPrimaryButton;
import '../../main.dart';
import '../companion/models/companion_presence_level.dart';
import '../companion/render/companion_view.dart';
import '../bots/ui/roster/dots_home_model.dart' show isMainBot;
import '../widgets/action_approval.dart';
import '../widgets/read_only.dart';
import '../widgets/hermes_update_card.dart' show HermesUpdatePresentation;
import 'chat_screen.dart';
import 'gateway_manager_screen.dart';
import 'mission_control_screen.dart';
import 'onboarding/manual_setup_page.dart';
import 'onboarding_screen.dart';
import 'session_list_screen.dart';
import 'app_settings_screen.dart';
import 'tasks_screen.dart';
import '../widgets/hermes_app_bar.dart';
import '../widgets/instance_status_panel.dart';
import '../../l10n/app_localizations.dart';
import '../navigation/unsaved_work_guard.dart';

typedef HomeRoomApprove =
    Future<void> Function(
      SavedConnection connection, {
      required String roomId,
      required RoomApprovalAction action,
      required String choice,
    });

/// App home: clean dashboard around the active gateway.
///
/// Replaces the old behaviour (connection list that auto-navigated into the
/// session list). Sessions live behind the drawer / quick access; home only
/// shows the active instance, its health, and the primary actions.
class HomeDashboardScreen extends StatefulWidget {
  final ConnectionManager connManager;
  final ApiClient Function(SavedConnection connection)? clientFactory;
  final VoidCallback? onInitialLoadComplete;
  final ActiveChatService? activeChatsOverride;
  final GlobalActivityAggregate? globalActivityOverride;
  final Future<DesktopActiveSessionList> Function()? activeSessionListLoader;
  final Stream<TuiGatewayEvent>? eventStreamOverride;

  /// Saved Dashboard login check (defaults to [checkSavedDashboardLogin]).
  final DashboardAuthProbe? dashboardAuthProbe;

  /// Bot Mode background first read (defaults to the shared one).
  final MissionSnapshotPrewarm? missionPrewarm;
  final ModelsSnapshotPrewarm? modelsPrewarm;
  final ModelPickerPrewarm? pickerPrewarm;

  /// Writer of hidden/title/read state (defaults to
  /// [dashboardSessionStateWriter]).
  final SessionStateWriter Function(SavedConnection connection)?
  sessionStateWriterFactory;

  /// App Lock (defaults to the app's).
  final AppLockService? appLockOverride;

  /// Home screen widget writer (defaults to the app's publisher).
  final Future<void> Function(
    HermesHomeWidgetSnapshot Function(HermesHomeWidgetSnapshot current),
  )?
  homeWidgetUpdateOverride;

  /// Cron jobs for «Próximo» (defaults to the Dashboard's `cron/jobs` when
  /// Home builds its own clients).
  final Future<List<CronJob>> Function(
    SavedConnection connection,
    String profile,
  )?
  cronJobsLoader;

  /// Kanban board for «Tareas» (defaults to the board Tasks opens on,
  /// read from the Dashboard when Home builds its own clients).
  final Future<KanbanBoard> Function(SavedConnection connection)? tasksLoader;

  /// Last cron list and Kanban board, kept across rebuilds of Home
  /// (defaults to the shared cache).
  final HomeFeedCache? feedCacheOverride;

  /// Bots snapshot shared with Bot Mode (defaults to the shared cache).
  final MissionSnapshotCache? missionSnapshotCacheOverride;

  /// Bots roster shared with every screen (defaults to the shared one).
  final BotRosterRegistry? rosterRegistryOverride;

  /// Hosted-room approval answer (defaults to [pooledRoomApprove]).
  final HomeRoomApprove? roomApproveOverride;

  /// Opens a Bot Chat or room in Bot Mode (defaults to pushing it).
  final ValueChanged<MissionControlOpenTarget>? botsOpenOverride;

  /// Wall clock of the Home cards.
  final DateTime Function()? clockOverride;

  /// Servidor widget: server version and update check (defaults to the
  /// Dashboard's `status` and `update/check` when Home builds its clients).
  final Future<({String? version, bool? update})> Function(
    SavedConnection connection,
  )?
  serverInfoLoader;

  /// Límites widget: plan limits (defaults to an attached chat's
  /// `session.usage`).
  final Future<AccountUsageLimits?> Function(SavedConnection connection)?
  limitsLoader;

  /// Opens the board in edit mode (renders and tests).
  final bool initiallyEditingBoard;

  const HomeDashboardScreen({
    required this.connManager,
    this.clientFactory,
    this.onInitialLoadComplete,
    @visibleForTesting this.activeChatsOverride,
    @visibleForTesting this.globalActivityOverride,
    @visibleForTesting this.activeSessionListLoader,
    @visibleForTesting this.eventStreamOverride,
    @visibleForTesting this.dashboardAuthProbe,
    @visibleForTesting this.missionPrewarm,
    @visibleForTesting this.modelsPrewarm,
    @visibleForTesting this.pickerPrewarm,
    @visibleForTesting this.sessionStateWriterFactory,
    @visibleForTesting this.appLockOverride,
    @visibleForTesting this.homeWidgetUpdateOverride,
    @visibleForTesting this.cronJobsLoader,
    @visibleForTesting this.tasksLoader,
    @visibleForTesting this.feedCacheOverride,
    @visibleForTesting this.missionSnapshotCacheOverride,
    @visibleForTesting this.rosterRegistryOverride,
    @visibleForTesting this.roomApproveOverride,
    @visibleForTesting this.botsOpenOverride,
    @visibleForTesting this.clockOverride,
    @visibleForTesting this.serverInfoLoader,
    @visibleForTesting this.limitsLoader,
    @visibleForTesting this.initiallyEditingBoard = false,
    @visibleForTesting this.agentsDirectory,
    super.key,
  });

  /// Where the server's agent threads among the recents are read from
  /// (tests); the app's is [ConsoleAgentsDirectory.instance].
  final ConsoleAgentsDirectory? agentsDirectory;

  @override
  State<HomeDashboardScreen> createState() => _HomeDashboardScreenState();
}

extension on Session {
  /// The recent this local draft paints on Home ([Session.draftRowAgainst]),
  /// or null. Home keys its tiles by the logical id
  /// (`ValueKey('home-chat-<logicalId>')`): a draft kept under the root of a
  /// chat the server lists by a later id shares that id with the listed row,
  /// so it would be a second tile under one key. Home leaves that draft to
  /// Conversaciones, where it keeps its own row.
  Session? homeDraftTile(Iterable<Session> listed) {
    final row = draftRowAgainst(listed);
    if (row == null) return null;
    final key = row.logicalId;
    return listed.any((s) => s.logicalId == key) ? null : row;
  }
}

class _HomeDashboardScreenState extends State<HomeDashboardScreen>
    with WidgetsBindingObserver, RouteAware {
  static const String _activeKey = 'last_connection_id';

  List<SavedConnection> _connections = [];
  SavedConnection? _active;
  bool _healthOk = false;

  /// Connection whose last status check proved it online.
  String? _healthOkConnectionId;

  /// What the status line shows: «checking» only while nothing is known
  /// for the active connection (first check, after a failure, another
  /// connection). A background re-check of a healthy connection stays
  /// «online» until it fails (Desktop keeps its status too).
  bool get _statusChecking =>
      _checking &&
      !(_healthOk && _active != null && _healthOkConnectionId == _active!.id);
  bool _checking = false;

  /// The chat-lane socket's status (single source). While it is down Home never
  /// says «connected», whatever the REST probe answered.
  ConnectionStatus? get _link {
    final id = _active?.id;
    return id == null ? null : ConnectionStatusRegistry.instance.current(id);
  }

  bool get _socketDown => _link?.isConnected == false;

  void _onLinkChanged() {
    if (!mounted) return;
    setState(() {});
    // The chat socket of this connection just came up while Home still
    // says offline (a VPN that finished connecting): check again now
    // instead of waiting for the next retry.
    _onNetworkSignal();
    final kind = _link?.kind;
    final rose =
        kind == ConnectionStatusKind.connected &&
        _lastLinkKind != ConnectionStatusKind.connected;
    _lastLinkKind = kind;
    if (!rose || _healthOk || !_statusRetryAllowed) return;
    if (_checking || _quietProbeInFlight) {
      // That check may have started before the link came up: check once
      // more as soon as it ends instead of waiting for the backoff.
      _recheckWhenDone = true;
      return;
    }
    _cancelStatusRetry();
    unawaited(_quietStatusProbe());
  }

  ConnectionStatusKind? _lastLinkKind;

  /// Android's last network signal as Home saw it (E10).
  bool _lastNetworkLost = false;

  /// Android lost or regained the network (MainActivity's validated-network
  /// callback). Home shown online cannot keep saying so on a loss it has not
  /// checked: it checks at once (a refused dial answers fast) and says
  /// offline when it fails. Back on the network, an offline Home checks at
  /// once instead of waiting for its backoff. Never two checks at once.
  void _onNetworkSignal() {
    final lost = ConnectionStatusRegistry.instance.networkLost;
    if (lost == _lastNetworkLost) return;
    _lastNetworkLost = lost;
    if (!_statusRetryAllowed) return;
    if (lost) {
      if (!_healthOk) return;
      if (_checking || _quietProbeInFlight) {
        // H1: that check may have started before the loss and still answer
        // fine; check once more when it ends.
        _recheckAfterNetworkLoss = true;
        return;
      }
      _cancelStatusRetry(reset: true);
      unawaited(_refreshStatus());
      return;
    }
    if (_healthOk) return;
    if (_checking || _quietProbeInFlight) {
      _recheckWhenDone = true;
      return;
    }
    _cancelStatusRetry(reset: true);
    unawaited(_quietStatusProbe());
  }

  /// A cheap reachability probe of an automatic retry is on the wire.
  bool _quietProbeInFlight = false;

  /// The link came up during a check: re-check once when it ends.
  bool _recheckWhenDone = false;

  /// The network was lost during a check that may still succeed (H1):
  /// re-check once when it ends, if the network is still gone.
  bool _recheckAfterNetworkLoss = false;

  /// Re-check after a failed status check, so Home recovers by itself when
  /// the server becomes reachable a moment later (Tailscale connecting when
  /// the app opens): 1 s, 2 s, 4 s, 8 s, then every
  /// [GatewayReconnectBackoff.foregroundCap]. Only while Home is on screen
  /// and the app in the foreground; never two checks at once.
  Timer? _statusRetryTimer;
  int _statusRetryAttempt = 0;

  /// The next status refresh is an automatic retry (see [_refreshStatus]).
  bool _quietStatusRefresh = false;
  static const Duration _statusRetryBase = Duration(seconds: 1);

  bool get _statusRetryAllowed =>
      mounted && _foreground && _route?.isCurrent != false && _active != null;

  void _cancelStatusRetry({bool reset = false}) {
    _statusRetryTimer?.cancel();
    _statusRetryTimer = null;
    if (reset) _statusRetryAttempt = 0;
  }

  void _scheduleStatusRetry() {
    if (!_statusRetryAllowed || _statusRetryTimer != null) return;
    final connectionId = _active!.id;
    final exponent = _statusRetryAttempt.clamp(0, 4);
    var delay = _statusRetryBase * (1 << exponent);
    if (delay > GatewayReconnectBackoff.foregroundCap) {
      delay = GatewayReconnectBackoff.foregroundCap;
    }
    _statusRetryAttempt++;
    _statusRetryTimer = Timer(delay, () {
      _statusRetryTimer = null;
      if (!_statusRetryAllowed ||
          _active?.id != connectionId ||
          _healthOk ||
          // A check already running reschedules when it ends.
          _checking) {
        return;
      }
      // A probe still on the wire (a slow dial) may be discarded by a newer
      // check: keep the cadence instead of relying on it.
      if (_quietProbeInFlight) {
        _scheduleStatusRetry();
        return;
      }
      unawaited(_quietStatusProbe());
    });
  }

  /// After a failed check: once more right away if the link came up while
  /// it ran, else the next backoff step.
  void _afterFailedStatusCheck() {
    if (_recheckWhenDone && _statusRetryAllowed) {
      _recheckWhenDone = false;
      _cancelStatusRetry();
      unawaited(_quietStatusProbe());
      return;
    }
    _recheckWhenDone = false;
    _scheduleStatusRetry();
  }

  /// An automatic retry of a connection shown offline: only the
  /// reachability probe (no session list, no Keystore draft read, nothing
  /// published), and the full status check only once it answers. A manual
  /// or lifecycle refresh started meanwhile wins (the epoch moves on).
  Future<void> _quietStatusProbe() => GatewaySocketMeter.origin(
    'home.observer',
    _quietStatusProbeLabelled,
  );

  /// The one client Home builds for [conn]: the status check and the quiet
  /// retry probe share it (a named profile's list comes from the Dashboard,
  /// as on Desktop).
  ApiClient _statusClient(SavedConnection conn) =>
      widget.clientFactory?.call(conn) ??
      ApiClient(
        baseUrl: conn.baseUrl,
        apiKey: conn.apiKey,
        profileDashboard: DashboardClient.lazy(conn),
      );

  Future<void> _quietStatusProbeLabelled() async {
    final conn = _active;
    if (conn == null || _quietProbeInFlight || _checking) return;
    final epoch = _refreshStatusEpoch;
    _quietProbeInFlight = true;
    var ok = false;
    try {
      final client = _statusClient(conn);
      try {
        ok = await client.healthReachable();
      } finally {
        client.close();
      }
    } catch (error) {
      debugPrint('[home-dashboard] retry probe failed (${error.runtimeType})');
      ok = false;
    } finally {
      _quietProbeInFlight = false;
    }
    if (!mounted ||
        epoch != _refreshStatusEpoch ||
        _active?.id != conn.id ||
        _healthOk) {
      return;
    }
    if (!ok) {
      _afterFailedStatusCheck();
      return;
    }
    // Reachable again: the full check, publishing only its outcome.
    _quietStatusRefresh = true;
    unawaited(_refreshStatus());
  }

  /// Saved Dashboard login of a healthy remote instance; a rejected or
  /// missing login keeps the header pill from claiming the agent is online.
  DashboardAuthCheck _dashboardAuth = DashboardAuthCheck.unknown;
  List<Session> _recentSessions = [];

  /// The last read of the active profile's list failed while the connection
  /// answered: Home stays online and says so next to the list.
  bool _recentListFailed = false;
  bool _recentListLoginRefused = false;

  /// The server's agent threads shown among the recents, when the app
  /// watches the server's agents (as Conversations does).
  AgentChatsFeed? _agentChats;
  String _agentChatsKey = '';

  /// Hilos of the active connection, for «Ahora» and the Hilos widget.
  WorkFeed? _hilFeed;
  SessionArchive? _archive;
  SessionListRead? _statusListRead;
  StreamSubscription<HistoryCleanupInvalidation>? _historyCleanupSubscription;
  PageRoute<dynamic>? _route;
  bool _statusRefreshOwed = false;
  bool _reloadOwed = false;
  bool _initialLoadComplete = false;
  int _reloadEpoch = 0;
  int _refreshStatusEpoch = 0;
  ActiveProfileScope? _profileScope;
  ProfileReadTicket? _statusTicket;
  final OnstageGate _activeIdsGate = OnstageGate();

  /// ss1215: an attached chat's live status changed (tool, waiting, done):
  /// repaint the recents in the same frame instead of on the next poll.
  final OnstageGate _liveStatusGate = OnstageGate();
  GlobalActivityAggregate? _listenedGlobalActivity;
  TuiGatewayClient? _ownedActivityClient;
  SharedGatewayLease? _activityLease;
  StreamSubscription<TuiGatewayEvent>? _activityEventSubscription;
  Timer? _activityEventRefreshTimer;
  Timer? _activityReconnectTimer;
  Timer? _activityStableTimer;
  Timer? _activityStaleExpiryTimer;
  final GatewayReconnectBackoff _activityReconnectBackoff =
      GatewayReconnectBackoff();
  DateTime? _lastActivityEventRefreshAt;
  String? _activityConnectionId;
  bool _foreground = true;
  bool _activityRebuildScheduled = false;

  // Home board sources (all already held by Console; see [_boardDataFor]).
  /// Bumped by every notification Home repaints for: the derived cards are
  /// recomputed only when it (or another input identity) changes.
  int _activityRevision = 0;
  List<CronJob>? _cronJobs;
  String? _cronScope;
  DateTime? _cronReadAt;
  int _cronEpoch = 0;

  /// The last cron list read failed ([_cronJobs] keeps the read before).
  bool _cronFailed = false;

  /// [_cronJobs] / [_tasksBoard] came from the phone ([ScreenSnapshots])
  /// and no read of this process has confirmed them yet.
  bool _cronFromKept = false;
  bool _tasksFromKept = false;

  /// «Tareas»: the Kanban board Tasks opens on, read only while the
  /// widget is on the board.
  KanbanBoard? _tasksBoard;
  String? _tasksScope;
  DateTime? _tasksReadAt;
  int _tasksEpoch = 0;
  bool _tasksFailed = false;
  static const _feedMinInterval = Duration(minutes: 1);

  /// The board on screen. While it is being edited its edit bar takes the
  /// header's place ([_boardEditing]).
  final GlobalKey<HomeBoardViewState> _boardViewKey = GlobalKey(
    debugLabel: 'home-board-view',
  );

  bool get _boardEditing =>
      _boardViewKey.currentState?.editing ?? widget.initiallyEditingBoard;
  List<DesktopActiveSession> _activeRoster = const [];
  DateTime? _activeRosterAt;
  final OnstageGate _homeSourcesGate = OnstageGate();
  Listenable? _homeSources;
  BotRosterStore? _homeSourcesStore;
  List<Object?>? _boardDataKey;
  HomeBoardData? _boardData;

  /// Widget board of the active connection + profile (on this device).
  HomeBoardStore? _boardStore;
  HomeBoardLayout? _boardLayout;
  String? _boardScope;

  /// [_boardLayout] is the user's own (stored), not a default.
  bool _boardArranged = false;

  /// Servidor widget: round trip of the last health check, and the server
  /// version / update check read at most every [_serverInfoMaxAge].
  int? _latencyMs;
  ({String? version, bool? update})? _serverInfo;
  DateTime? _serverInfoAt;
  String? _serverInfoScope;
  static const _serverInfoMaxAge = Duration(minutes: 10);

  /// Límites widget: the last plan limits read through an attached chat.
  AccountUsageLimits? _limits;
  DateTime? _limitsAt;
  String? _limitsScope;
  static const _limitsMinInterval = Duration(minutes: 1);

  /// Room approvals answered from Home: hidden until a newer Bots read
  /// stops listing them (the cached snapshot does not see the answer).
  final Set<String> _answeredRoomApprovals = {};

  /// Room approvals older than this are not offered from Home: the cached
  /// Bots read could list a request already answered elsewhere.
  static const _roomApprovalMaxAge = Duration(minutes: 5);

  ActiveChatService? get _activeChats =>
      widget.activeChatsOverride ??
      context.findAncestorStateOfType<HermesAppState>()?.activeChats;

  AppLockService? get _appLock =>
      widget.appLockOverride ??
      context.findAncestorStateOfType<HermesAppState>()?.appLock;

  @override
  void dispose() {
    WorkServersWatch.instance?.removeListener(_onThreadsChanged);
    ConnectionStatusRegistry.instance.changes.removeListener(_onLinkChanged);
    AppLockSensitiveReadFence.changes.removeListener(_onDraftDisclosureChanged);
    DockActivityFeed.instance.clear(this);
    _missionPrewarm.cancel();
    _modelsPrewarm.cancel();
    _pickerPrewarm.cancel();
    hermesRouteObserver.unsubscribe(this);
    unawaited(DrawerGestureExclusion.setEnabled(false));
    _refreshStatusEpoch++;
    _cancelStatusRetry();
    _activityEventRefreshTimer?.cancel();
    _activityReconnectTimer?.cancel();
    _activityStableTimer?.cancel();
    _activityStaleExpiryTimer?.cancel();
    unawaited(_activityEventSubscription?.cancel());
    _releaseActivityClient();
    FeatureFlags.instance.gestureDock.removeListener(_onGestureDockFlag);
    unawaited(_historyCleanupSubscription?.cancel());
    WidgetsBinding.instance.removeObserver(this);
    widget.connManager.activeConnectionId.removeListener(_onActiveConnChanged);
    _profileScope?.removeListener(_onActiveProfileChanged);
    _activeIdsGate.removeListener(_onActivityChanged);
    _activeIdsGate.dispose();
    _liveStatusGate.removeListener(_onActivityChanged);
    _liveStatusGate.dispose();
    _homeSourcesGate.removeListener(_onActivityChanged);
    _homeSourcesGate.dispose();
    _cronEpoch++;
    _tasksEpoch++;
    _listenedGlobalActivity?.removeListener(_onActivityChanged);
    _archive?.removeListener(_onActivityChanged);
    _archive?.removeListener(_dropDeletedRecents);
    _detachStateWriter();
    _statusListRead?.end();
    _cancelColdStartUnlockRetry();
    _agentChats?.dispose();
    _dropThreads();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final activeChats = _activeChats;
    // `activeIds` is force-notified on every subagent event of a run. While a
    // chat covers Home, hold those notifications and deliver one on return.
    _activeIdsGate.bind(context, activeChats?.activeIds);
    _liveStatusGate.bind(context, activeChats?.liveStatusRevision);
    _bindHomeSources();
    final aggregate =
        widget.globalActivityOverride ?? activeChats?.globalActivity;
    if (!identical(_listenedGlobalActivity, aggregate)) {
      _listenedGlobalActivity?.removeListener(_onActivityChanged);
      _listenedGlobalActivity = aggregate;
      aggregate?.addListener(_onActivityChanged);
    }
  }

  /// The route arrives through [EnclosingRoute] instead of
  /// `ModalRoute.of(context)` here: that call made all of Home depend on the
  /// route status and rebuild in the first frame of every push over it and
  /// every pop back to it (the dock transitions).
  void _attachRoute(ModalRoute<Object?>? route) {
    if (route is PageRoute<dynamic> && !identical(route, _route)) {
      hermesRouteObserver.unsubscribe(this);
      _route = route;
      hermesRouteObserver.subscribe(this, route);
      if (route.isCurrent) {
        unawaited(DrawerGestureExclusion.setEnabled(true));
      }
    }
  }

  @override
  void didPush() => unawaited(DrawerGestureExclusion.setEnabled(true));

  @override
  void didPopNext() {
    // `[lecturas]`: Home is on screen again; its return refresh is its own,
    // not the reads of the section that just closed. Not when the drawer
    // only passes through Home on its way to another section.
    ScreenReadTiming.revealed(
      DrawerSection.home.name,
      owner: this,
      route: _route,
    );
    unawaited(DrawerGestureExclusion.setEnabled(true));
    // cs1215: Home is on screen again; a cold start opens Home.
    final connectionId = widget.connManager.resolveActiveConnectionId();
    if (connectionId != null) {
      unawaited(
        _activeChats?.coldStartStore
            ?.forgetRoute(connectionId)
            .catchError((Object _) {}),
      );
    }
    // Volver de cualquier pantalla empujada (Conversaciones, un chat, Bots…)
    // no refrescaba los recientes de Inicio por sí solo — solo lo hacían los
    // sitios que encadenaban `.then(() => _refreshStatus())` a su propio
    // `Navigator.push`, y el drawer (usado desde varias pantallas, no solo
    // Inicio) nunca lo encadenaba. Resultado: borrar una conversación en
    // Conversaciones no la quitaba de Inicio hasta forzar un refresco manual
    // (reportado en dispositivo real). `RouteAware.didPopNext` es justo el
    // gancho para esto — se dispara siempre que esta pantalla vuelve a ser
    // visible, sin depender de qué call site abrió la pantalla anterior.
    _cancelStatusRetry(reset: true);
    _refreshWhenUncovered();
    _scheduleActivityReconnect(immediate: true);
  }

  /// Refreshes Home once the screen above it has finished sliding away
  /// (see [runWhenUncovered]): refreshing when the pop started rebuilt all
  /// of Home inside the back transition, the stutter seen when returning
  /// through the dock. The triggers of one return (`didPopNext` and the
  /// `.then` of the push) are coalesced: one status refresh, or the full
  /// reload a screen asked for.
  void _refreshWhenUncovered({bool reload = false}) {
    if (!mounted) return;
    if (reload) {
      _reloadOwed = true;
    } else {
      _statusRefreshOwed = true;
    }
    // Being covered (another section pushed over Home right away, the
    // cover sliding in or in place): didPopNext takes what is owed when
    // Home is seen again, with or without animations (the owner, 8 dic: Home
    // reloaded under the section being opened). A cover sliding away is
    // a return: it waits below.
    final cover = _route?.secondaryAnimation?.status;
    if (cover == AnimationStatus.forward ||
        cover == AnimationStatus.completed) {
      return;
    }
    // Each trigger waits on its own; the first to run takes what is owed.
    runWhenUncovered(context, _route, () {
      if (mounted) _runOwedRefresh();
    });
  }

  void _runOwedRefresh() {
    final reload = _reloadOwed;
    final refresh = _statusRefreshOwed;
    _reloadOwed = false;
    _statusRefreshOwed = false;
    // `_reload` ends with its own status refresh.
    if (reload) {
      _reload();
    } else if (refresh) {
      unawaited(_refreshStatus());
    }
  }

  @override
  void didPushNext() {
    _cancelStatusRetry();
    _activityEventRefreshTimer?.cancel();
    _activityEventRefreshTimer = null;
    _activityReconnectTimer?.cancel();
    _activityReconnectTimer = null;
    _activityStableTimer?.cancel();
    _activityStableTimer = null;
    unawaited(DrawerGestureExclusion.setEnabled(false));
  }

  @override
  void didPop() => unawaited(DrawerGestureExclusion.setEnabled(false));

  void _onGestureDockFlag() {
    if (mounted) setState(() {});
  }

  int _draftDisclosureEpoch = 0;
  void _onDraftDisclosureChanged() {
    ++_draftDisclosureEpoch;

    if (!mounted) return;
    if (!AppLockSensitiveReadFence.capture(
      widget.connManager.prefs,
    ).isCurrent) {
      setState(() {
        _recentSessions = _recentSessions
            .where((s) => s.source != 'mobile-draft')
            .toList();
      });
    } else {
      // The lock route has not popped yet when its issuer revokes/notifies.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        runWhenUncovered(context, _route, () {
          if (_activityRefreshAllowed) unawaited(_refreshDraftsAfterUnlock());
        });
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }

  Future<void> _refreshDraftsAfterUnlock() async {
    final epoch = _draftDisclosureEpoch;
    final conn = _active;
    if (conn == null) return;
    final owner = ActiveProfileScope.of(widget.connManager, conn.id).capture();
    final ticket = AppLockSensitiveReadFence.capture(widget.connManager.prefs);
    try {
      final entries = await ChatDraftStore(
        widget.connManager.prefs,
      ).listForConnection(conn.id);

      if (!ticket.isCurrent ||
          !owner.isCurrent ||
          epoch != _draftDisclosureEpoch ||
          !_activityRefreshAllowed ||
          _active?.id != conn.id) {
        return;
      }
      if (!mounted) return;
      final merged = <String, Session>{
        for (final session in _recentSessions.where(
          (s) => s.source != 'mobile-draft',
        ))
          session.id: session,
      };
      final listed = merged.values.toList(growable: false);
      for (final entry in entries.where(
        (e) => Session.profileOwner(e.profile) == owner.owner,
      )) {
        final existing = merged[entry.sessionId];
        if (existing != null) {
          merged[entry.sessionId] = existing.copyWith(hasLocalDraft: true);
          continue;
        }
        // Un borrador solo se pinta como fila si la conversación todavía no
        // existe en el servidor: el de un chat que el servidor ya conoce
        // viaja como chip sobre su fila, y si esa fila no viene (archivada,
        // oculta) no la resucita (bug: archivar con el compositor lleno).
        final draft = entry
            .toSession(fallbackTitle: Strings.of(context).drawerNewChat)
            .homeDraftTile(listed);
        if (draft == null) continue;
        merged[entry.sessionId] = draft;
      }
      setState(() {
        _recentSessions = merged.values.toList()
          ..sort((a, b) => b.lastActivityAt.compareTo(a.lastActivityAt));
      });
    } on SensitiveReadUnavailable {
      // Retired disclosure: the next current unlock performs a fresh read.
    } catch (error) {
      debugPrint('[home-dashboard] draft recovery ${error.runtimeType}');
    }
  }

  @override
  void initState() {
    super.initState();
    // `[lecturas]`: the home's first reads (at launch) are its own.
    ScreenReadTiming.opened(DrawerSection.home.name, owner: this);
    WorkServersWatch.instance?.addListener(_onThreadsChanged);
    AppLockSensitiveReadFence.changes.addListener(_onDraftDisclosureChanged);
    ConnectionStatusRegistry.instance.changes.addListener(_onLinkChanged);
    _activeIdsGate.addListener(_onActivityChanged);
    _liveStatusGate.addListener(_onActivityChanged);
    _homeSourcesGate.addListener(_onActivityChanged);
    WidgetsBinding.instance.addObserver(this);
    // Si se activa otra instancia desde cualquier pantalla (no solo el drawer
    // del home), recargamos al instante. Antes el home se quedaba con la
    // instancia anterior hasta salir y volver a entrar.
    widget.connManager.activeConnectionId.addListener(_onActiveConnChanged);
    // The content's bottom clearance follows the dock this device uses.
    FeatureFlags.instance.gestureDock.addListener(_onGestureDockFlag);
    _historyCleanupSubscription = historyCleanupInvalidations.events.listen(
      _onHistoryCleanupInvalidation,
    );
    _primeFirstFrame();
    _reload();
  }

  /// The first frame is the real Home: the saved connections (in memory)
  /// and, when the lock is open, the recents snapshot bootstrap already
  /// decrypted. [_reload] then refreshes everything in the background.
  void _primeFirstFrame() {
    final connections = widget.connManager.getConnections();
    final lastId = widget.connManager.prefs.getString(_activeKey);
    final active =
        connections.where((c) => c.id == lastId).firstOrNull ??
        connections.firstOrNull;
    _connections = connections;
    _active = active;
    if (active == null) return;
    // The status check starts right away; say «checking», not «offline».
    _checking = true;
    // Under App Lock nothing private is painted (the caches stay unread).
    if (_appLock?.locked.value == true) return;
    _primeFeeds(active);
    final store = _activeChats?.coldStartStore;
    if (store == null) return;
    final owner = ActiveProfileScope.of(
      widget.connManager,
      active.id,
    ).capture().owner;
    final cached = store.peekRecents(connectionId: active.id, profile: owner);
    if (cached == null) return;
    final archive = SessionArchive.loadSync(
      widget.connManager.prefs,
      active.id,
    );
    final rows = cached
        .where((s) => _isHomeRecentCandidate(s, archive))
        .toList();
    if (rows.isEmpty) return;
    _recentSessions = rows;
    _showingColdStartRecents = true;
    _initialLoadComplete = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onInitialLoadComplete?.call();
    });
  }

  void _onActiveConnChanged() {
    _missionPrewarm.cancel();
    _modelsPrewarm.cancel();
    _pickerPrewarm.cancel();
    if (mounted) _reload();
  }

  /// Follows the active profile of [connection]. A switch re-scopes Home the
  /// same way a connection change does: recents, draft and activity.
  void _followProfileScope(SavedConnection? connection) {
    final next = connection == null
        ? null
        : ActiveProfileScope.of(widget.connManager, connection.id);
    if (identical(next, _profileScope)) return;
    _profileScope?.removeListener(_onActiveProfileChanged);
    _profileScope = next;
    next?.addListener(_onActiveProfileChanged);
  }

  void _onActiveProfileChanged() {
    _missionPrewarm.cancel();
    _modelsPrewarm.cancel();
    _pickerPrewarm.cancel();
    if (!mounted) return;
    // The previous profile's recents (and its list error) leave at once;
    // the new ones follow.
    setState(() {
      _recentSessions = [];
      _showingColdStartRecents = false;
      _recentListFailed = false;
      _cronJobs = null;
      _cronScope = null;
      _cronReadAt = null;
      _cronFailed = false;
      _cronFromKept = false;
      _tasksBoard = null;
      _tasksScope = null;
      _tasksReadAt = null;
      _tasksFailed = false;
      _tasksFromKept = false;
      _answeredRoomApprovals.clear();
      final conn = _active;
      if (conn != null && !_locked) {
        _primeFeeds(conn);
        _primeProfileRecents(conn);
      }
    });
    _reload();
  }

  /// Bumped when a list read lands (or the profile changes again): a kept
  /// recents read still on its way then paints nothing.
  int _recentsGeneration = 0;

  /// The new profile's recents as Home last showed them (el propietario, 8 dic:
  /// «abrir todo al toque»): at once when this process holds them, else as
  /// soon as the phone gives them, unless the list read landed first.
  /// Before, the tile said there were no chats until that read.
  void _primeProfileRecents(SavedConnection conn) {
    final store = _activeChats?.coldStartStore;
    if (store == null) return;
    final generation = ++_recentsGeneration;
    final ticket = ActiveProfileScope.of(
      widget.connManager,
      conn.id,
    ).capture();
    List<Session> rows(List<Session> kept) {
      final archive = SessionArchive.loadSync(
        widget.connManager.prefs,
        conn.id,
      );
      return kept.where((s) => _isHomeRecentCandidate(s, archive)).toList();
    }

    final kept = store.peekRecents(connectionId: conn.id, profile: ticket.owner);
    if (kept != null) {
      final shown = rows(kept);
      if (shown.isEmpty) return;
      _recentSessions = shown;
      _showingColdStartRecents = true;
      return;
    }
    unawaited(() async {
      List<Session>? loaded;
      try {
        loaded = await store.loadRecents(
          connectionId: conn.id,
          profile: ticket.owner,
        );
      } catch (error) {
        debugPrint('[home-dashboard] profile recents (${error.runtimeType})');
        return;
      }
      if (loaded == null ||
          !mounted ||
          _locked ||
          generation != _recentsGeneration ||
          !ticket.isCurrent ||
          _active?.id != conn.id ||
          _recentSessions.isNotEmpty) {
        return;
      }
      final shown = rows(loaded);
      if (shown.isEmpty) return;
      setState(() {
        _recentSessions = shown;
        _showingColdStartRecents = true;
      });
    }());
  }

  HomeFeedCache get _feedCache =>
      widget.feedCacheOverride ?? HomeFeedCache.shared;

  String _feedScope(SavedConnection conn) => HomeFeedCache.scopeOf(
    conn.id,
    Session.profileOwner(widget.connManager.activeProfileFor(conn.id)),
  );

  /// Paints the cron list and the Kanban board this process read last for
  /// [conn]'s active profile, before the read that refreshes them; else
  /// the ones kept on the phone (after a relaunch too), at once when this
  /// process already holds them, else as soon as the phone gives them
  /// while the read has not landed (the owner, 8 dic: «abrir todo al toque»).
  void _primeFeeds(SavedConnection conn) {
    final scope = _feedScope(conn);
    final ticket = ActiveProfileScope.of(widget.connManager, conn.id).capture();
    final owner = ticket.owner;
    final board = HomeFeedCache.keptTasksScope(
      KanbanWatchBoard.read(widget.connManager.prefs, conn.id),
    );
    if (_cronJobs == null) {
      final jobs = _feedCache.cron(scope);
      if (jobs != null) {
        _cronJobs = jobs;
        _cronScope = scope;
      } else {
        final kept = ScreenSnapshots.peek(HomeFeedCache.keptCron, conn, owner);
        if (kept != null) {
          _cronJobs = kept;
          _cronFromKept = true;
        } else {
          unawaited(
            ScreenSnapshots.load(HomeFeedCache.keptCron, conn, owner).then((
              kept,
            ) {
              if (kept == null ||
                  !mounted ||
                  _locked ||
                  !ticket.isCurrent ||
                  _active?.id != conn.id ||
                  // The read landed (or failed) first.
                  _cronJobs != null ||
                  _cronFailed) {
                return;
              }
              setState(() {
                _cronJobs = kept;
                _cronFromKept = true;
                _activityRevision++;
              });
            }),
          );
        }
      }
    }
    if (_tasksBoard == null) {
      final cached = _feedCache.tasks(scope);
      if (cached != null) {
        _tasksBoard = cached;
        _tasksScope = scope;
      } else if (!conn.sshGateway) {
        final kept = ScreenSnapshots.peek(
          HomeFeedCache.keptTasks,
          conn,
          owner,
          scope: board,
        );
        if (kept != null) {
          _tasksBoard = kept;
          _tasksFromKept = true;
        } else {
          unawaited(
            ScreenSnapshots.load(
              HomeFeedCache.keptTasks,
              conn,
              owner,
              scope: board,
            ).then((kept) {
              if (kept == null ||
                  !mounted ||
                  _locked ||
                  !ticket.isCurrent ||
                  _active?.id != conn.id ||
                  _tasksBoard != null ||
                  _tasksFailed) {
                return;
              }
              setState(() {
                _tasksBoard = kept;
                _tasksFromKept = true;
                _activityRevision++;
              });
            }),
          );
        }
      }
    }
  }

  MissionSnapshotPrewarm get _missionPrewarm =>
      widget.missionPrewarm ?? MissionSnapshotPrewarm.shared;

  ModelsSnapshotPrewarm get _modelsPrewarm =>
      widget.modelsPrewarm ?? ModelsSnapshotPrewarm.shared;

  ModelPickerPrewarm get _pickerPrewarm =>
      widget.pickerPrewarm ?? ModelPickerPrewarm.shared;

  /// Same idle rule for the Models catalog, which the server can take
  /// seconds to build: Desktop loads it at startup for its model menu.
  void _scheduleModelsPrewarm(SavedConnection conn, String ownerProfile) {
    _modelsPrewarm.schedule(
      prefs: widget.connManager.prefs,
      connection: conn,
      profileOwner: ownerProfile,
      stillIdle: () =>
          _activityRefreshAllowed && _healthOk && _active?.id == conn.id,
    );
    // The chat model picker reads the same catalog over the socket Home
    // already holds; its first open after a cold start then paints at once.
    final chats = _activeChats;
    if (chats != null) {
      _pickerPrewarm.schedule(
        chats: chats,
        connection: conn,
        profileOwner: ownerProfile,
        stillIdle: () =>
            _activityRefreshAllowed && _healthOk && _active?.id == conn.id,
      );
    }
  }

  /// Once Home is healthy and idle, read Bot Mode in the background if the
  /// user has used it on this connection, so its first entry is instant.
  void _scheduleMissionPrewarm(SavedConnection conn) {
    _missionPrewarm.schedule(
      prefs: widget.connManager.prefs,
      connection: conn,
      homeNeedsIt: _boardNeedsMission,
      stillIdle: () =>
          _activityRefreshAllowed && _healthOk && _active?.id == conn.id,
    );
  }

  /// The Bots, Bot and Rooms widgets paint from the Bot Mode read, and until
  /// the user arranged the board its default (team or single agent) depends
  /// on that same read, so Home reads it itself instead of waiting for the
  /// user to open Bot Mode.
  bool get _boardNeedsMission {
    final layout = _boardLayout;
    if (layout == null || !_boardArranged) return true;
    return layout.contains(HomeWidgetKind.team) ||
        layout.contains(HomeWidgetKind.bot) ||
        layout.contains(HomeWidgetKind.room);
  }

  void _onActivityChanged() {
    _activityRevision++;
    if (!mounted || _activityRebuildScheduled) return;
    // ss1215: outside a frame (a gateway event, a timer) repaint in the next
    // frame directly; only a notification raised while building is deferred.
    // The post-frame path used to wait for some unrelated frame, so Inicio
    // could keep a finished chat «working» until the user touched the screen.
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle ||
        phase == SchedulerPhase.postFrameCallbacks) {
      setState(() {});
      return;
    }
    _activityRebuildScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _activityRebuildScheduled = false;
      if (mounted) setState(() {});
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool get _activityRefreshAllowed =>
      mounted && _foreground && _route?.isCurrent != false;

  void _configureActivitySource(SavedConnection? connection) {
    if (_activityConnectionId == connection?.id) return;
    _activityConnectionId = connection?.id;
    _cancelStatusRetry(reset: true);
    _lastLinkKind = null;
    _activityEventRefreshTimer?.cancel();
    _activityEventRefreshTimer = null;
    _activityReconnectTimer?.cancel();
    _activityReconnectTimer = null;
    _activityStableTimer?.cancel();
    _activityStableTimer = null;
    _activityReconnectBackoff.markHealthy();
    _lastActivityEventRefreshAt = null;
    unawaited(_activityEventSubscription?.cancel());
    _activityEventSubscription = null;
    _releaseActivityClient();
    if (connection == null) return;

    if (widget.clientFactory == null &&
        (widget.activeSessionListLoader == null ||
            widget.eventStreamOverride == null)) {
      final lease = SharedGatewayPool.instance.acquire(connection);
      _activityLease = lease;
      _ownedActivityClient = lease.client;
    }
    final stream = widget.eventStreamOverride ?? _ownedActivityClient?.events;
    _activityEventSubscription = stream?.listen(
      _onActivityEvent,
      onError: (_) => _markActivityTransportStale(connection.id),
    );
    final client = _ownedActivityClient;
    if (client != null) {
      unawaited(_connectActivityClient(client, connection.id));
    }
  }

  void _releaseActivityClient() {
    _activityLease?.release();
    _activityLease = null;
    _ownedActivityClient = null;
  }

  Future<void> _connectActivityClient(
    TuiGatewayClient client,
    String connectionId,
  ) async {
    try {
      await client.connect();
      if (_activityConnectionId != connectionId || !_activityRefreshAllowed) {
        return;
      }
      _activityStableTimer?.cancel();
      _activityStableTimer = Timer(GatewayReconnectBackoff.stableInterval, () {
        _activityStableTimer = null;
        if (_activityConnectionId == connectionId && _activityRefreshAllowed) {
          _activityReconnectBackoff.markHealthy();
        }
      });
      final connection = _active;
      // A good read does not reset the backoff: only [_activityStableTimer]
      // (30 s connected) does, so a socket that drops after each read keeps
      // growing its delay instead of reconnecting at 0-1 s forever.
      if (connection != null) {
        await _refreshRemoteActivity(
          connection,
          Session.profileOwner(
            widget.connManager.activeProfileFor(connection.id),
          ),
        );
      }
    } catch (_) {
      _markActivityTransportStale(connectionId);
    }
  }

  void _scheduleActivityReconnect({bool immediate = false}) {
    final client = _ownedActivityClient;
    final connectionId = _activityConnectionId;
    if (!_activityRefreshAllowed ||
        client == null ||
        connectionId == null ||
        client.isConnected ||
        _activityReconnectTimer != null) {
      return;
    }
    final ownDelay = immediate
        ? Duration.zero
        : _activityReconnectBackoff.nextDelay();
    final ownerDelay = client.reconnectBackoffRemaining;
    final delay = ownerDelay > ownDelay ? ownerDelay : ownDelay;
    _activityReconnectTimer = Timer(delay, () {
      _activityReconnectTimer = null;
      if (_activityRefreshAllowed && _activityConnectionId == connectionId) {
        unawaited(_connectActivityClient(client, connectionId));
      }
    });
  }

  void _markActivityTransportStale(String connectionId) {
    if (!mounted || _activityConnectionId != connectionId) return;
    _activityStableTimer?.cancel();
    _activityStableTimer = null;
    final profile = Session.profileOwner(
      widget.connManager.activeProfileFor(connectionId),
    );
    _listenedGlobalActivity?.markTransportStale(connectionId, profile);
    _activityStaleExpiryTimer?.cancel();
    _activityStaleExpiryTimer = Timer(
      GlobalActivityAggregate.staleLivenessCeiling,
      () {
        _activityStaleExpiryTimer = null;
        if (mounted) setState(() {});
      },
    );
    _scheduleActivityReconnect();
  }

  void _onActivityEvent(TuiGatewayEvent event) {
    final connection = _active;
    if (connection == null || !_activityRefreshAllowed) return;
    final profile = Session.profileOwner(
      widget.connManager.activeProfileFor(connection.id),
    );
    final routed =
        _listenedGlobalActivity?.observeGatewayEvent(
          connectionId: connection.id,
          profile: profile,
          event: event,
        ) ??
        true;
    if (event.sessionId.isNotEmpty && !routed) {
      unawaited(_refreshRemoteActivity(connection, profile));
    }
    if (!isSessionLibraryRefreshEvent(event)) return;
    final now = DateTime.now();
    final last = _lastActivityEventRefreshAt;
    final elapsed = last == null
        ? sessionLibraryRefreshGap
        : now.difference(last);
    if (last == null || elapsed >= sessionLibraryRefreshGap) {
      _activityEventRefreshTimer?.cancel();
      _activityEventRefreshTimer = null;
      _lastActivityEventRefreshAt = now;
      unawaited(_refreshStatus());
      return;
    }
    _activityEventRefreshTimer ??= Timer(
      sessionLibraryRefreshGap - elapsed,
      () {
        _activityEventRefreshTimer = null;
        _lastActivityEventRefreshAt = DateTime.now();
        if (_activityRefreshAllowed) unawaited(_refreshStatus());
      },
    );
  }

  Future<bool> _refreshRemoteActivity(
    SavedConnection connection,
    String profile,
  ) async {
    final aggregate = _listenedGlobalActivity;
    final loader =
        widget.activeSessionListLoader ??
        (_ownedActivityClient == null
            ? null
            : () => _ownedActivityClient!.listActiveSessions());
    if (!_activityRefreshAllowed || aggregate == null || loader == null) {
      return false;
    }
    final generation = aggregate.beginRosterRequest(connection.id, profile);
    try {
      final roster = await loader();
      if (!_activityRefreshAllowed || _activityConnectionId != connection.id) {
        return false;
      }
      aggregate.applyRoster(
        connectionId: connection.id,
        profile: profile,
        replayEpoch: _ownedActivityClient?.currentReplayEpoch ?? 'current',
        requestGeneration: generation,
        // Only rows this profile knows become its activity; the team faces
        // below keep the whole roster.
        roster: filterRosterToKnown(
          roster,
          knownSessionIds(
            sessions: _recentSessions,
            pinnedIds: _archive?.pinnedIds ?? const [],
            roster: roster,
            hasLocalChat: (id) =>
                _activeChats?.of(connection.id, id, profile: profile) != null,
            trackedIds: aggregate.trackedDurableIds(connection.id, profile),
          ),
        ),
      );
      // The same read feeds the team faces (every live session of the
      // gateway process, whichever profile).
      if (!roster.hasMalformedRows && mounted) {
        setState(() {
          _activeRoster = roster.sessions;
          _activeRosterAt = DateTime.now();
          _activityRevision++;
        });
      }
      if (roster.hasMalformedRows) {
        _markActivityTransportStale(connection.id);
      } else {
        _activityStaleExpiryTimer?.cancel();
        _activityStaleExpiryTimer = null;
      }
      return true;
    } catch (_) {
      _markActivityTransportStale(connection.id);
      return false;
    }
  }

  void _onHistoryCleanupInvalidation(HistoryCleanupInvalidation event) {
    if (!mounted || event.connectionId != _active?.id) return;
    unawaited(_refreshStatus());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) {
      _cancelStatusRetry();
      _missionPrewarm.cancel();
      _modelsPrewarm.cancel();
      _pickerPrewarm.cancel();
      _activityEventRefreshTimer?.cancel();
      _activityEventRefreshTimer = null;
      _activityReconnectTimer?.cancel();
      _activityReconnectTimer = null;
      _activityStableTimer?.cancel();
      _activityStableTimer = null;
      _activityStaleExpiryTimer?.cancel();
      _activityStaleExpiryTimer = null;
      return;
    }
    // Al volver de segundo plano re-comprobamos la salud: una instancia que
    // sigue viva (p.ej. el agente local con wake-lock) vuelve a "online" sola,
    // sin obligar al usuario a reconectar a mano cada vez que reabre la app.
    // Only while Home is the screen on top: covered by a chat, its probe
    // would only compete with the chat's own resume work on a server that
    // answers in series, and `didPopNext` refreshes it when it is back. A
    // probe already running is not a reason to skip (it may be hung from
    // before the pause); the epoch discards the older one.
    _cancelStatusRetry(reset: true);
    if (_active != null && _route?.isCurrent != false) _refreshStatus();
    _scheduleActivityReconnect(immediate: true);
  }

  /// Re-resolve connections + active gateway from storage, then refresh
  /// health and recent sessions. Called on init and whenever a screen that
  /// can change the active gateway pops.
  Future<void> _reload() async {
    final epoch = ++_reloadEpoch;
    try {
      final connections = widget.connManager.getConnections();
      final lastId = widget.connManager.prefs.getString(_activeKey);
      SavedConnection? active = connections
          .where((c) => c.id == lastId)
          .firstOrNull;
      active ??= connections.firstOrNull;
      if (active != null && active.id != lastId) {
        // Vía setActiveConnection (no escritura directa de prefs) para que el
        // notifier de instancia activa no quede desincronizado (spec 028).
        await widget.connManager.setActiveConnection(active.id);
        if (!mounted || epoch != _reloadEpoch) return;
      }
      setState(() {
        _connections = connections;
        _active = active;
      });
      _followProfileScope(active);
      _configureActivitySource(active);
      _followAgentChats(active);
      _openArrivalChat(active);
      // cs1215: the last known recents paint while the network read runs;
      // neither waits for the other.
      final refresh = _refreshStatus();
      await _paintColdStartRecents(active, epoch);
      await refresh;
    } finally {
      if (epoch == _reloadEpoch) _completeInitialLoad();
    }
  }

  /// Reads [connection]'s agent threads; another connection (or the same one
  /// edited) starts empty.
  void _followAgentChats(SavedConnection? connection) {
    final directory =
        widget.agentsDirectory ?? ConsoleAgentsDirectory.instance;
    final key =
        connection == null || directory == null || connection.sshGateway
        ? ''
        : ConsoleAgentsHub.keyOf(connection);
    if (key == _agentChatsKey) return;
    _agentChats?.dispose();
    _agentChats = null;
    _dropThreads();
    _agentChatsKey = key;
    if (connection == null || directory == null || key.isEmpty) return;
    _hilFeed = WorkFeed.acquire(connection, hub: directory.effectiveHub)
      ..addListener(_onThreadsChanged);
    final feed = _agentChats = AgentChatsFeed(
      connection,
      hub: directory.effectiveHub,
    );
    feed.addListener(() {
      if (mounted && identical(feed, _agentChats)) setState(() {});
    });
  }

  void _onThreadsChanged() {
    if (mounted) setState(() {});
  }

  void _dropThreads() {
    _hilFeed
      ?..removeListener(_onThreadsChanged)
      ..release();
    _hilFeed = null;
  }

  /// What other servers' Hilos wait for (desktop review finding 5): told on
  /// this Home too, each opening on its own server.
  List<HomeThreadAsk> _otherServersAsks(SavedConnection conn) => [
    for (final (:feed, :need)
        in WorkServersWatch.instance?.needsBesides(conn.id) ??
            const <({WorkFeed feed, WorkNeed need})>[])
      if (feed.work(need.work) case final work)
        HomeThreadAsk(
          key: '${feed.connection.id}/${need.id}',
          kind: need.kind,
          title: work?.title ?? need.subject(feed.agentLabel),
          work: work,
          who: work?.createdBy.label ?? '',
          profileName: work?.createdBy.profile,
          connection: feed.connection,
          server: feed.connection.label,
        ),
  ];

  /// Hilos as the board shows them; null where no server has any.
  HomeThreads? _homeThreads(SavedConnection conn) {
    final feed = _hilFeed;
    final others = _otherServersAsks(conn);
    if (feed == null || feed.connection.id != conn.id || !feed.visible) {
      return others.isEmpty
          ? null
          : HomeThreads(connectionId: conn.id, asks: others);
    }
    final works = [
      ...feed.works.where((work) => work.needsYou),
      ...feed.works.where((work) => !work.needsYou && work.state.live),
      ...feed.works.where((work) => !work.needsYou && !work.state.live),
    ];
    return HomeThreads(
      connectionId: conn.id,
      nameOf: feed.agentLabel,
      works: List.unmodifiable(works),
      asks: [
        for (final need in feed.needs.needs)
          if (feed.work(need.work) case final work)
            HomeThreadAsk(
              key: need.id,
              kind: need.kind,
              title: work?.title ?? need.subject(feed.agentLabel),
              work: work,
              who: work?.createdBy.label ?? '',
              profileName: work?.createdBy.profile,
            ),
        ...others,
      ],
    );
  }

  /// A «Te necesita» row opens the chat of its thread, on its own server;
  /// one whose thread is not loaded yet opens that server's Conversations,
  /// where the chat's card tells its threads. Never a list of threads.
  Future<void> _openThreadAsk(HomeThreadAsk ask) async {
    final connection = ask.connection;
    if (connection == null) return _openThread(ask.work);
    final work = ask.work;
    if (work == null) {
      openDockSessions(context, connection, widget.connManager);
      return;
    }
    final hub = WorkServersWatch.instance?.feedOf(connection.id)?.hub;
    await openWorkOrChat(context, connection, work, hub: hub);
    if (mounted) _refreshWhenUncovered();
  }

  /// A thread opens its chat; the card itself (no thread) opens
  /// Conversations: «Chats con trabajo en marcha» are chats.
  Future<void> _openThread(Work? work) async {
    final feed = _hilFeed;
    if (feed == null) return;
    if (work == null) {
      openDockSessions(context, feed.connection, widget.connManager);
      return;
    }
    await openWorkOrChat(context, feed.connection, work, hub: feed.hub);
    if (mounted) _refreshWhenUncovered();
  }

  Future<void> _openAgentThread(AgentSession thread) async {
    final feed = _agentChats;
    if (feed == null) return;
    final ({ConsoleAgentsLease lease, AgentThreadController thread}) opened;
    try {
      opened = feed.open(thread);
    } on ConsoleAgentsException catch (error) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(AgentsTexts.of(context).error(error))),
      );
      return;
    }
    final Future<void> route;
    try {
      route = openAgentThread(
        context,
        opened.thread,
        agent: feed.agentOf(thread),
        hub: feed.hub,
      );
    } finally {
      // The route holds its own lease by now.
      opened.lease.release();
    }
    await route;
    if (mounted) _refreshWhenUncovered();
  }

  /// The recents rows: [chats] with the server's agent threads dated among
  /// them, newest first, none further down than the rows Home reads. No
  /// Hermes row is removed or reordered.
  List<HomeChatItem> _withAgentThreads(List<HomeChatItem> chats) {
    final feed = _agentChats;
    if (feed == null || feed.sessions.isEmpty) return chats;
    final threads = [...feed.sessions]
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final limit = _homeRecentLimit();
    final merged = [...chats];
    final grouped = _hilFeed?.visible ?? false;
    for (final thread in threads) {
      // A session of a thread (Hilos) shows as that thread.
      if (grouped && thread.work != null) continue;
      final at = DateTime.fromMillisecondsSinceEpoch(
        (thread.updatedAt * 1000).round(),
      );
      var index = merged.indexWhere((c) => c.at.isBefore(at));
      if (index < 0) index = merged.length;
      if (index >= limit) break;
      final label = feed.labelOf(thread);
      merged.insert(
        index,
        HomeChatItem(
          // A thread id and a Hermes session id cannot collide.
          key: 'console-agent:${thread.id}',
          title: agentThreadTitle(
            title: thread.title,
            agentName: label,
            cwd: thread.cwd,
          ),
          preview: thread.cwd.isEmpty ? '' : shortServerPath(thread.cwd),
          at: at,
          serverAgent: label,
          ref: thread,
        ),
      );
    }
    return merged;
  }

  /// The onboarding's «Open chat» left a one-shot request for this
  /// connection: open one new chat, once, if this Home is the screen in view.
  void _openArrivalChat(SavedConnection? active) {
    if (active == null || !OnboardingArrival.take(active.id)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? false)) return;
      _newChat();
    });
  }

  /// Ends the initial loading state once (the recents placeholder goes).
  void _completeInitialLoad() {
    if (!mounted || _initialLoadComplete) return;
    final epoch = _reloadEpoch;
    setState(() => _initialLoadComplete = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || epoch != _reloadEpoch) return;
      widget.onInitialLoadComplete?.call();
    });
  }

  /// Rows on screen came from the cold-start snapshot, not a list read yet.
  bool _showingColdStartRecents = false;

  /// cs1215: a cold start paints the recents Home last showed for the
  /// persisted connection and profile (encrypted on disk), so first paint
  /// never waits for the network. The list read then replaces them.
  Future<void> _paintColdStartRecents(
    SavedConnection? connection,
    int epoch,
  ) async {
    final store = _activeChats?.coldStartStore;
    if (connection == null || store == null || _initialLoadComplete) return;
    _cancelColdStartUnlockRetry();
    final lock = _appLock;
    // Under App Lock nothing private is decrypted before unlock, and a
    // lock engaged during the reads discards what they returned (checked
    // again after the last await, right before painting; nothing is
    // published in between). Unlocking retries from the cache only; the
    // network read already in flight is not repeated.
    bool lockedOrStale(ProfileReadTicket ticket) {
      if (!mounted ||
          _initialLoadComplete ||
          epoch != _reloadEpoch ||
          _active?.id != connection.id ||
          !ticket.isCurrent) {
        return true;
      }
      if (lock?.locked.value != true) return false;
      _retryColdStartRecentsOnUnlock(lock!, connection, epoch);
      return true;
    }

    final ticket = ActiveProfileScope.of(
      widget.connManager,
      connection.id,
    ).capture();
    if (lockedOrStale(ticket)) return;
    List<Session>? cached;
    SessionArchive archive;
    try {
      cached = await store.loadRecents(
        connectionId: connection.id,
        profile: ticket.owner,
      );
      archive = await SessionArchive.load(
        widget.connManager.prefs,
        connection.id,
      );
    } catch (error) {
      debugPrint('[home-dashboard] cold-start recents (${error.runtimeType})');
      return;
    }
    if (lockedOrStale(ticket)) return;
    final rows = (cached ?? const <Session>[])
        .where((s) => _isHomeRecentCandidate(s, archive))
        .toList();
    if (rows.isEmpty) return;
    setState(() {
      _recentSessions = rows;
      _showingColdStartRecents = true;
    });
    _completeInitialLoad();
  }

  ValueNotifier<bool>? _coldStartLockWatched;
  VoidCallback? _coldStartUnlockRetry;

  /// Tries the cold-start recents again once App Lock is lifted;
  /// [_paintColdStartRecents] skips them if the first list landed or
  /// [epoch] is over by then.
  void _retryColdStartRecentsOnUnlock(
    AppLockService lock,
    SavedConnection connection,
    int epoch,
  ) {
    _cancelColdStartUnlockRetry();
    // Registered while locked, so the first change is the unlock.
    void retry() {
      _cancelColdStartUnlockRetry();
      if (mounted) unawaited(_paintColdStartRecents(connection, epoch));
    }

    _coldStartLockWatched = lock.locked..addListener(retry);
    _coldStartUnlockRetry = retry;
  }

  void _cancelColdStartUnlockRetry() {
    final retry = _coldStartUnlockRetry;
    if (retry != null) _coldStartLockWatched?.removeListener(retry);
    _coldStartLockWatched = null;
    _coldStartUnlockRetry = null;
  }

  /// Saves what Home just read from the server for the next cold start.
  void _saveColdStartRecents(
    SavedConnection connection,
    String owner,
    List<Session> listed,
    List<Session> recents,
    SessionArchive archive,
  ) {
    final store = _activeChats?.coldStartStore;
    if (store == null) return;
    final listedIds = {for (final s in listed) s.id};
    final rows = recents
        .where(
          (s) => listedIds.contains(s.id) && _isHomeRecentCandidate(s, archive),
        )
        .take(ColdStartStore.maxRecentRows)
        .toList(growable: false);
    unawaited(
      store
          .saveRecents(
            connectionId: connection.id,
            profile: owner,
            sessions: rows,
          )
          .catchError((Object error) {
            debugPrint(
              '[home-dashboard] recents not saved (${error.runtimeType})',
            );
          }),
    );
  }

  /// A status refresh only paints while it is the newest one, for the same
  /// connection AND the same active profile: a list read for the previous
  /// profile must never land on the new one.
  bool _isCurrentStatusRefresh(int epoch, String? connectionId) =>
      mounted &&
      epoch == _refreshStatusEpoch &&
      _active?.id == connectionId &&
      (_statusTicket?.isCurrent ?? true);

  /// The list failed because the Dashboard refused the saved login: the same
  /// sign-in the chat offers, then a fresh read.
  Future<void> _signInFromList() async {
    final conn = _active;
    if (conn == null) return;
    final signedIn = await signInToDashboard(
      Navigator.of(context),
      widget.connManager,
      conn,
    );
    if (signedIn && mounted) {
      // What the refused login left as «Could not load» is read again now:
      // those reads are otherwise held back for a minute after a failure.
      _retryBoardReads();
      unawaited(_refreshStatus());
    }
  }

  /// A widget's Retry, or a sign-in that just succeeded: reads again, now,
  /// what the board's widgets paint from.
  void _retryBoardReads() {
    final conn = _active;
    if (conn == null) return;
    unawaited(_refreshCron(conn, force: true));
    if (_boardNeedsMission && !_locked) {
      // Rooms, Bots and Bot paint from the Bot Mode read: ask for it now
      // instead of waiting for the once-a-minute cadence.
      _missionPrewarm.refreshForHome(
        connection: conn,
        minAge: Duration.zero,
        userRetry: true,
      );
    }
    if (_boardLayout?.contains(HomeWidgetKind.tasks) ?? false) {
      unawaited(_refreshTasks(conn, force: true));
    }
  }

  Future<void> _refreshStatus() =>
      GatewaySocketMeter.origin('home.observer', _refreshStatusLabelled);

  Future<void> _refreshStatusLabelled() async {
    final refreshEpoch = ++_refreshStatusEpoch;
    // An automatic retry of a connection already shown offline publishes
    // nothing to the launcher widget unless it comes back online: no
    // «connecting» / «offline» flicker every few seconds.
    final quiet = _quietStatusRefresh;
    _quietStatusRefresh = false;
    // The agent threads among the recents are read alongside; Home never
    // waits on them.
    unawaited(_agentChats?.refresh());
    unawaited(_hilFeed?.refresh(force: false));
    try {
      await _refreshStatusChecked(refreshEpoch, quiet);
    } catch (error) {
      // Anything that throws outside the probe's own guard (the session
      // archive, the client factory…) must not leave Home «checking» for
      // ever with no retry (review m6).
      debugPrint('[home-dashboard] status check failed (${error.runtimeType})');
      if (!mounted || refreshEpoch != _refreshStatusEpoch) return;
      setState(() => _checking = false);
      _completeInitialLoad();
      if (!_healthOk) _afterFailedStatusCheck();
    }
  }

  Future<void> _refreshStatusChecked(int refreshEpoch, bool quiet) async {
    final conn = _active;
    final connectionId = conn?.id;
    _statusTicket = conn == null
        ? null
        : ActiveProfileScope.of(widget.connManager, conn.id).capture();
    final app = context.findAncestorStateOfType<HermesAppState>();
    final updateHomeWidget =
        widget.homeWidgetUpdateOverride ?? app?.updateHomeWidget;
    if (conn == null) {
      if (!_isCurrentStatusRefresh(refreshEpoch, connectionId)) return;
      setState(() {
        _healthOk = false;
        _healthOkConnectionId = null;
        _dashboardAuth = DashboardAuthCheck.unknown;
        _checking = false;
        _recentSessions = [];
        _recentListFailed = false;
      });
      unawaited(
        updateHomeWidget?.call(
          (current) => _isCurrentStatusRefresh(refreshEpoch, connectionId)
              ? const HermesHomeWidgetSnapshot(
                  configured: false,
                  connectionState: HomeWidgetConnectionState.unconfigured,
                  agentState: HomeWidgetAgentState.disconnected,
                )
              : current,
        ),
      );
      return;
    }

    // Leer el estado del App Lock antes de los awaits de red evita conservar
    // BuildContext a través del hueco asíncrono.

    if (!_isCurrentStatusRefresh(refreshEpoch, connectionId)) return;
    setState(() => _checking = true);
    // The launcher widget follows the status line: a re-check of a
    // connection already proven online keeps it online and writes nothing
    // until the result lands, so the widget neither blinks nor redraws.
    if (_statusChecking && !quiet) {
      unawaited(
        updateHomeWidget?.call(
          (current) => _isCurrentStatusRefresh(refreshEpoch, connectionId)
              ? mergeHomeWidgetBaseSnapshot(
                  current: current,
                  configured: true,
                  instanceId: conn.id,
                  instanceLabel: conn.label,
                  connectionState: HomeWidgetConnectionState.connecting,
                  agentState: HomeWidgetAgentState.idle,
                  theme: current.theme,
                )
              : current,
        ),
      );
    }
    final archive = await SessionArchive.load(
      widget.connManager.prefs,
      conn.id,
    );
    // Open until this refresh stores its rows, or a newer refresh or
    // dispose drops them (see SessionArchive.beginListRead).
    _statusListRead?.end();
    final listRead = _statusListRead = archive.beginListRead();
    if (!_isCurrentStatusRefresh(refreshEpoch, connectionId)) return;
    bool ok = false;
    // The Dashboard liveness answered but the paged list did not (timeout, 5xx, reset).
    // The server is reachable: keep the last known list instead of flipping
    // Home to offline on every slow refresh (#1215).
    var listReadUnavailable = false;
    var listLoginRefused = false;
    Future<DashboardAuthCheck>? dashboardAuthFuture;
    List<Session> sessions = [];
    final draftTicket = AppLockSensitiveReadFence.capture(
      widget.connManager.prefs,
    );
    List<ChatDraftEntry> drafts = [];
    // Los borradores viven en el Keystore. Un fallo puntual al desbloquearlo no
    // debe convertir un servidor sano en «offline»: son dos fuentes separadas.
    try {
      drafts = await ChatDraftStore(
        widget.connManager.prefs,
      ).listForConnection(conn.id);
    } catch (e) {
      debugPrint('[home-dashboard] no se pudieron listar borradores: $e');
    }
    if (!_isCurrentStatusRefresh(refreshEpoch, connectionId)) return;
    final client = _statusClient(conn);
    final ownerProfile =
        _statusTicket?.owner ??
        Session.profileOwner(widget.connManager.activeProfileFor(conn.id));
    try {
      // The paged session list below is an authenticated read, so it is
      // the auth proof: a rejected key throws and leaves Home offline.
      final watch = Stopwatch()..start();
      ok = await client.healthReachable();
      watch.stop();
      if (!_isCurrentStatusRefresh(refreshEpoch, connectionId)) return;
      // Servidor widget: the round trip of this very check (no extra
      // request).
      _latencyMs = ok ? watch.elapsedMilliseconds : null;
      if (ok) {
        dashboardAuthFuture =
            (widget.dashboardAuthProbe ??
                    (c) => checkSavedDashboardLogin(widget.connManager, c))
                .call(conn);
        try {
          // Home shows the newest chats only: one Desktop-sized page
          // (`listSessions(limit = 40)`), plus a bounded follow-up when
          // automation rows fill it. Deep links, notifications and Bot
          // Mode resolve their session directly, never through this list.
          final wanted = _homeRecentLimit();
          sessions = await client.getSessions(
            profile: ownerProfile,
            pageSize: homeSessionPageSize,
            maxPages: homeSessionMaxPages,
            enough: (rows) =>
                rows
                    .where((row) => _isHomeRecentCandidate(row, archive))
                    .length >=
                wanted,
          );
        } on CoreReadException catch (error) {
          // The list comes from the Dashboard, which answered: a refused
          // login is «login required», never an outage of the connection.
          final refused =
              error.kind == CoreReadErrorKind.auth ||
              error.kind == CoreReadErrorKind.forbidden;
          // The session belongs to the connection, so any profile's card
          // offers the sign-in; only the default's header is corrected.
          listLoginRefused = refused;
          if (refused && ownerProfile == 'default') {
            dashboardAuthFuture = dashboardAuthFuture
                .catchError((_) => DashboardAuthCheck.unknown)
                .then(
                  (auth) => auth == DashboardAuthCheck.invalidCredentials
                      ? auth
                      : DashboardAuthCheck.loginRequired,
                );
          }
          listReadUnavailable = true;
        } on TimeoutException {
          listReadUnavailable = true;
        } on http.ClientException {
          listReadUnavailable = true;
        } on SocketException {
          listReadUnavailable = true;
        } catch (_) {
          // Any other refusal of a named profile's list (Dashboard login,
          // malformed page) is that profile's, not the connection's.
          if (ownerProfile == 'default') rethrow;
          listReadUnavailable = true;
        }
        if (!_isCurrentStatusRefresh(refreshEpoch, connectionId)) return;
        sessions.sort((a, b) => b.lastActivityAt.compareTo(a.lastActivityAt));
      }
    } catch (e) {
      debugPrint(
        '[home-dashboard] excepción silenciada (fallback: ok = false): $e',
      );
      ok = false;
    } finally {
      client.close();
    }
    if (!_isCurrentStatusRefresh(refreshEpoch, connectionId)) return;
    if (!mounted) return;
    final merged = <String, Session>{};
    for (final session in sessions) {
      final published = session.profile?.trim();
      if (published != null && published.isNotEmpty) {
        if (published == ownerProfile) merged[session.id] = session;
        continue;
      }
      final captured = session.copyWith(profile: ownerProfile);
      merged[captured.id] = captured;
    }
    if (!draftTicket.isCurrent) drafts = [];
    final listed = merged.values.toList(growable: false);
    for (final draft in drafts.where(
      (draft) => Session.profileOwner(draft.profile) == ownerProfile,
    )) {
      final authoritativeSession = merged[draft.sessionId];
      if (authoritativeSession != null) {
        merged[draft.sessionId] = authoritativeSession.copyWith(
          hasLocalDraft: true,
        );
        continue;
      }
      // Mismo criterio que la lista: el borrador de una conversación que el
      // servidor ya conoce no se pinta como fila propia (archivarla con texto
      // en el compositor la resucitaba aquí y en Conversaciones).
      final localDraft = draft
          .toSession(fallbackTitle: Strings.of(context).drawerNewChat)
          .homeDraftTile(listed);
      if (localDraft == null) continue;
      merged[draft.sessionId] = localDraft;
    }
    final visibleSessions = merged.values.toList()
      ..sort((a, b) => b.lastActivityAt.compareTo(a.lastActivityAt));
    final recentSessions = visibleSessions
        // Los informes de cron y demás fuentes de automatización (kanban,
        // subagent, tool, acp, hermes_flow, vulcan_delegate, webhook) tienen
        // su propio apartado en Conversaciones > Automatización/Todo. Antes
        // solo se excluía `isJob` (cron), así que una tarea de Kanban o una
        // sesión de herramienta/subagente sí aparecía aquí pero no en la
        // pestaña "Chats" de Conversaciones (la que abre "Ver todas" por
        // defecto) — el "aparece en Inicio y luego no está" reportado en
        // dispositivo real. Mismo criterio que `SessionCategory.chats`.
        // Local archive/hidden state is applied when painting, from the
        // shared store, so a change made on another screen shows here at once.
        .where(_isHomeRecentKind)
        .toList();
    if (!_isCurrentStatusRefresh(refreshEpoch, connectionId)) return;
    // The login check can take seconds on a slow Dashboard: apply it when it
    // lands instead of holding the whole status refresh.
    if (ok && dashboardAuthFuture != null) {
      unawaited(
        dashboardAuthFuture.catchError((_) => DashboardAuthCheck.unknown).then((
          auth,
        ) {
          if (!_isCurrentStatusRefresh(refreshEpoch, connectionId)) return;
          setState(() => _dashboardAuth = auth);
        }),
      );
    }
    setState(() {
      _healthOk = ok;
      ConnectionStatusRegistry.instance.reportRest(conn.id, reachable: ok);
      _healthOkConnectionId = ok ? conn.id : null;
      if (!ok) _dashboardAuth = DashboardAuthCheck.unknown;
      _checking = false;
      _listenArchive(archive, conn);
      // An unreachable server keeps the cold-start rows on screen instead
      // of an empty Home; the next good read replaces them.
      if (!listReadUnavailable && (ok || !_showingColdStartRecents)) {
        _recentSessions = recentSessions
            .where((s) => !archive.isSessionDeleted(s))
            .toList();
        _showingColdStartRecents = false;
        _recentsGeneration++;
      }
      _recentListFailed = ok && listReadUnavailable;
      _recentListLoginRefused = _recentListFailed && listLoginRefused;
    });
    listRead.end(rows: listReadUnavailable ? const [] : sessions);
    if (ok) {
      _recheckWhenDone = false;
      _cancelStatusRetry(reset: true);
      if (_recheckAfterNetworkLoss) {
        _recheckAfterNetworkLoss = false;
        if (ConnectionStatusRegistry.instance.networkLost &&
            _statusRetryAllowed) {
          unawaited(_refreshStatus());
        }
      }
    } else {
      _recheckAfterNetworkLoss = false;
      _afterFailedStatusCheck();
    }
    if (ok && !listReadUnavailable) {
      _saveColdStartRecents(
        conn,
        ownerProfile,
        sessions,
        recentSessions,
        archive,
      );
      // The Chats launcher widget shows these same rows (no request of its
      // own): opening the app at Home keeps it current, not only a visit to
      // the Chats screen.
      unawaited(
        LauncherWidgetChatsPublisher.instance.offer(
          strings: Strings.of(context),
          connectionId: conn.id,
          sessions: recentSessions.where((s) => !archive.isSessionDeleted(s)),
        ),
      );
    }
    // The recents are what the placeholder stands for; the live activity
    // roster below decorates them when it lands.
    _completeInitialLoad();
    if (ok) {
      _scheduleMissionPrewarm(conn);
      _scheduleModelsPrewarm(conn, ownerProfile);
      unawaited(_refreshCron(conn));
      _layoutFor(conn);
      _refreshBoardExtras(conn);
    }
    await _refreshRemoteActivity(conn, ownerProfile);
    if (!_isCurrentStatusRefresh(refreshEpoch, connectionId)) return;
    if (quiet && !ok) return;
    unawaited(
      updateHomeWidget?.call(
        (current) => _isCurrentStatusRefresh(refreshEpoch, connectionId)
            ? current.copyWith(
                configured: true,
                instanceId: conn.id,
                instanceLabel: conn.label,
                connectionState: ok
                    ? HomeWidgetConnectionState.connected
                    : HomeWidgetConnectionState.disconnected,
                agentState: ok
                    ? current.agentState == HomeWidgetAgentState.disconnected ||
                              current.agentState == HomeWidgetAgentState.error
                          ? HomeWidgetAgentState.idle
                          : current.agentState
                    : HomeWidgetAgentState.disconnected,
              )
            : current,
      ),
    );
  }

  bool _isHomeRecentCandidate(Session s, SessionArchive archive) =>
      _isHomeRecentKind(s) &&
      !archive.isSessionDeleted(s) &&
      !archive.isSessionHidden(s) &&
      !archive.isSessionArchived(s) &&
      !archive.isHidden(s.id);

  static bool _isHomeRecentKind(Session s) =>
      !s.isAutomation && s.listsAsOwnRow;

  /// Recents as painted: the retained page filtered by the shared local
  /// archive store (archive, hidden).
  List<Session> get _visibleRecentSessions {
    final archive = _archive;
    if (archive == null) return _recentSessions;
    return _recentSessions
        .where((s) => _isHomeRecentCandidate(s, archive))
        .toList(growable: false);
  }

  SessionStateWriter? _stateWriter;

  void _detachStateWriter() {
    final writer = _stateWriter;
    _stateWriter = null;
    if (writer != null) _archive?.detachRemoteState(writer);
  }

  /// Follows the connection's shared [SessionArchive]: a rename, archive or
  /// hide made on any screen repaints the recents without a network read.
  ///
  /// Also lends it a writer, so a hide, rename or read made from Home (or a
  /// chat opened from it) reaches the server as Desktop's would.
  void _listenArchive(SessionArchive archive, SavedConnection conn) {
    if (identical(_archive, archive)) return;
    _archive?.removeListener(_onActivityChanged);
    _archive?.removeListener(_dropDeletedRecents);
    _detachStateWriter();
    if (!conn.readOnly) {
      final writer = _stateWriter =
          (widget.sessionStateWriterFactory ?? dashboardSessionStateWriter)(
            conn,
          );
      archive.attachRemoteState(writer, httpStatusOf: dashboardHttpStatusOf);
    }
    _archive = archive;
    archive.addListener(_dropDeletedRecents);
    archive.addListener(_onActivityChanged);
  }

  /// A delete made on any screen leaves the retained page itself, not only
  /// the painted recents, so it cannot return once its tombstone goes.
  void _dropDeletedRecents() {
    final archive = _archive;
    if (archive == null || !_recentSessions.any(archive.isSessionDeleted)) {
      return;
    }
    _recentSessions = _recentSessions
        .where((s) => !archive.isSessionDeleted(s))
        .toList();
  }

  int _homeRecentLimit() {
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return homeRecentSessionLimit(
      viewportHeight: MediaQuery.sizeOf(context).height,
      textScale: textScale,
    );
  }

  GlobalActivity? _globalActivityFor(
    SavedConnection connection,
    Session session,
  ) {
    final aggregate = _listenedGlobalActivity;
    if (aggregate == null) return null;
    final profile = Session.profileOwner(session.profile);
    for (final id in <String>{session.id, session.logicalId}) {
      if (aggregate.isActive(connection.id, profile, id)) {
        return aggregate.activityFor(connection.id, profile, id);
      }
    }
    return null;
  }

  void _openChat(
    Session session, {
    String? initialPrompt,
    AttachmentSourceChoice? initialAttachmentSource,
    bool initialDictation = false,
    bool initialVoiceMode = false,
  }) {
    final conn = _active;
    if (conn == null) return;
    openChatWithParent<void>(
      context,
      parentBuilder: (_) =>
          SessionListScreen(connection: conn, connManager: widget.connManager),
      builder: (_) => ChatScreen(
        connection: conn,
        session: session,
        initialPrompt: initialPrompt,
        initialAttachmentSource: initialAttachmentSource,
        initialDictation: initialDictation,
        initialVoiceMode: initialVoiceMode,
      ),
    ).then((_) => _refreshWhenUncovered());
  }

  void _newChat({
    String? initialPrompt,
    AttachmentSourceChoice? initialAttachmentSource,
    bool initialDictation = false,
    bool initialVoiceMode = false,
  }) {
    _openChat(
      Session(
        id: generateSessionId(),
        // Título inicial localizado: 'New Chat' hardcodeado se veía en inglés
        // en recientes/appbar hasta que el servidor renombraba (spec 028 A-028).
        title: Strings.of(context).drawerNewChat,
        model: 'hermes-agent',
        source: 'mobile',
        messageCount: 0,
        isActive: true,
        preview: '',
        startedAt: DateTime.now().millisecondsSinceEpoch.toDouble() / 1000,
      ),
      initialPrompt: initialPrompt,
      initialAttachmentSource: initialAttachmentSource,
      initialDictation: initialDictation,
      initialVoiceMode: initialVoiceMode,
    );
  }

  /// Abre el gestor de instancias (editar/activar otra) desde la tarjeta de
  /// instancia remota caída (spec 028 A-025).
  Future<void> _openInstances() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => GatewayManagerScreen(connManager: widget.connManager),
      ),
    );
    if (mounted) await _reload();
  }

  void _showAddDialog() {
    // Configure an existing server; Console never installs a local runtime.
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => OnboardingScreen(
          connManager: widget.connManager,
          onDone: () {
            UnsavedWorkGuard.popToFirst(Navigator.of(context));
          },
        ),
      ),
    ).then((_) async {
      if (!mounted) return;
      await _reload();
    });
  }

  /// Active profile as the chip names it (Desktop `profileLabel`), for the
  /// status line: the connection label would name the wrong profile.
  String _activeProfileLabel(BuildContext context) {
    final conn = _active;
    if (conn == null) return '';
    return activeProfileDisplayLabel(
      Strings.of(context),
      ActiveProfileScope.of(widget.connManager, conn.id).name,
      BotRosterRegistry.shared.store(conn.id).profiles,
    );
  }

  /// Rebuilds [builder] when the active profile or its roster changes.
  Widget _followsActiveProfile(WidgetBuilder builder) {
    final conn = _active;
    if (conn == null) return Builder(builder: builder);
    return ListenableBuilder(
      listenable: Listenable.merge([
        ActiveProfileScope.of(widget.connManager, conn.id),
        BotRosterRegistry.shared.store(conn.id),
      ]),
      builder: (context, _) => builder(context),
    );
  }

  DateTime _clock() => (widget.clockOverride ?? DateTime.now)();

  final _roomsReads = HomeRoomsReads();

  MissionSnapshotCache get _missionCache =>
      widget.missionSnapshotCacheOverride ?? MissionSnapshotCache.shared;

  /// The active profile's name, `default` for the main one: the page the
  /// avatar opens is the hub of this profile.
  String _activeProfileName(SavedConnection connection) {
    final name = widget.connManager.activeProfileFor(connection.id).trim();
    return name.isEmpty ? 'default' : name;
  }

  BotRosterRegistry get _rosterRegistry =>
      widget.rosterRegistryOverride ?? BotRosterRegistry.shared;

  /// Home repaints when Bot Mode publishes a read, a room is marked seen or
  /// the shared roster changes; held while Home is covered.
  void _bindHomeSources() {
    final connectionId =
        _active?.id ?? widget.connManager.activeConnectionId.value;
    final store = connectionId == null
        ? null
        : _rosterRegistry.store(connectionId);
    if (_homeSources == null || !identical(store, _homeSourcesStore)) {
      _homeSourcesStore = store;
      _homeSources = Listenable.merge([
        _missionCache.revision,
        RoomLocalPrefs.changes,
        ?store,
      ]);
    }
    _homeSourcesGate.bind(context, _homeSources);
  }

  /// One cron list read per minute at most, for «Cron». A read that fails
  /// keeps the list before it and says so.
  Future<void> _refreshCron(SavedConnection conn, {bool force = false}) async {
    final loader =
        widget.cronJobsLoader ??
        (widget.clientFactory == null ? _defaultCronLoader : null);
    if (loader == null) return;
    final profile = widget.connManager.activeProfileFor(conn.id);
    final scope = _feedScope(conn);
    final now = DateTime.now();
    final last = _cronReadAt;
    if (!force &&
        scope == _cronScope &&
        last != null &&
        now.difference(last) < _feedMinInterval) {
      return;
    }
    _cronReadAt = now;
    _cronScope = scope;
    final epoch = ++_cronEpoch;
    List<CronJob>? jobs;
    try {
      jobs = await loader(conn, profile);
    } catch (error) {
      debugPrint('[home-dashboard] cron list failed (${error.runtimeType})');
      jobs = null;
    }
    if (!mounted || epoch != _cronEpoch || _active?.id != conn.id) return;
    if (jobs != null) {
      _feedCache.putCron(scope, jobs);
      // The next opening, after a relaunch too, paints it at once.
      ScreenSnapshots.save(HomeFeedCache.keptCron, conn, profile, jobs);
      // The Cron launcher widget shows this same listing (no request of its
      // own): this profile's jobs.
      unawaited(
        LauncherWidgetCronPublisher.instance.offer(
          connectionId: conn.id,
          jobs: jobs,
          profile: profile,
        ),
      );
    }
    setState(() {
      // A list kept on the phone is no proof the server answers: a failed
      // first read shows its failure as before.
      if (jobs != null || _cronFromKept) _cronJobs = jobs;
      _cronFromKept = false;
      _cronFailed = jobs == null;
      _activityRevision++;
    });
  }

  /// The Kanban board for «Tareas», the one Tasks opens on: at most once a
  /// minute, in the background, beside the cron list. A read that fails
  /// keeps the board before it and says so.
  Future<void> _refreshTasks(SavedConnection conn, {bool force = false}) async {
    if (conn.sshGateway) return;
    final loader =
        widget.tasksLoader ??
        (widget.clientFactory == null ? _defaultTasksLoader : null);
    if (loader == null) return;
    final scope = _feedScope(conn);
    final now = DateTime.now();
    final last = _tasksReadAt;
    if (!force &&
        scope == _tasksScope &&
        last != null &&
        now.difference(last) < _feedMinInterval) {
      return;
    }
    _tasksReadAt = now;
    _tasksScope = scope;
    final epoch = ++_tasksEpoch;
    // The board and profile this read is for (the loader reads the
    // watched board).
    final profile = widget.connManager.activeProfileFor(conn.id);
    final watched = KanbanWatchBoard.read(widget.connManager.prefs, conn.id);
    KanbanBoard? board;
    try {
      board = await loader(conn);
    } catch (error) {
      debugPrint('[home-dashboard] kanban board failed (${error.runtimeType})');
      board = null;
    }
    if (!mounted || epoch != _tasksEpoch || _active?.id != conn.id) return;
    if (board != null) {
      _feedCache.putTasks(scope, board);
      // The next opening, after a relaunch too, paints it at once.
      ScreenSnapshots.save(
        HomeFeedCache.keptTasks,
        conn,
        profile,
        board,
        scope: HomeFeedCache.keptTasksScope(watched),
      );
      // The Tareas launcher widget shows this same board (no request of its
      // own).
      unawaited(
        LauncherWidgetTasksPublisher.instance.offer(
          connectionId: conn.id,
          tasks: [for (final column in board.columns) ...column.tasks],
        ),
      );
    }
    setState(() {
      if (board != null || _tasksFromKept) _tasksBoard = board;
      _tasksFromKept = false;
      _tasksFailed = board == null;
      _activityRevision++;
    });
  }

  Future<KanbanBoard> _defaultTasksLoader(SavedConnection conn) => KanbanClient(
    conn,
  ).getBoard(board: KanbanWatchBoard.read(widget.connManager.prefs, conn.id));

  static Future<List<CronJob>> _defaultCronLoader(
    SavedConnection conn,
    String profile,
  ) async {
    final client = DashboardClient.lazy(conn);
    try {
      return await CronRepository(client, profile: profile).listJobs();
    } finally {
      client.close();
    }
  }

  /// The board's data, recomputed only when one of its inputs changed
  /// (notification revision, list identities, approvals, the minute): a
  /// rebuild for anything else reuses it.
  HomeBoardData _boardDataFor(SavedConnection conn) {
    final service = _activeChats;
    final now = _clock();
    final readOnly = conn.readOnly;
    final ownerProfile = Session.profileOwner(
      widget.connManager.activeProfileFor(conn.id),
    );
    final snapshot = _missionCache.read(conn);
    final store = _rosterRegistry.store(conn.id);
    final recents = _recentSessions;
    final chats = service == null
        ? const <ActiveChat>[]
        : missionActiveChats(service, conn.id, recents).toList();
    final key = <Object?>[
      _activityRevision,
      conn.id,
      ownerProfile,
      readOnly,
      recents,
      _archive,
      _cronJobs,
      _cronFailed,
      _tasksBoard,
      _tasksFailed,
      _initialLoadComplete,
      _agentChats?.revision,
      _hilFeed?.revision,
      _hilFeed?.visible,
      _homeRecentLimit(),
      _activeProfileLabel(context),
      _activeRoster,
      snapshot,
      store.snapshot,
      _answeredRoomApprovals.length,
      service?.liveStatusRevision.value,
      service?.activeIds.value,
      RoomLocalPrefs.changes.value,
      now.millisecondsSinceEpoch ~/ Duration.millisecondsPerMinute,
      Localizations.localeOf(context),
      _healthOk,
      _link?.kind,
      _statusChecking,
      _latencyMs,
      _serverInfo,
      _limits,
      for (final chat in chats) chat.pendingApproval,
      for (final chat in chats) chat.pendingInteractivePrompt?.key,
      for (final chat in chats) chat.queueParked,
    ];
    final cached = _boardData;
    if (cached != null && _sameKey(key, _boardDataKey)) return cached;
    final derived = _deriveBoardData(
      conn,
      service: service,
      chats: chats,
      snapshot: snapshot,
      store: store,
      now: now,
      readOnly: readOnly,
    );
    _boardDataKey = key;
    _boardData = derived;
    // The dock's "Actividad" sheet shows this same summary on every screen.
    DockActivityFeed.instance.publish(
      this,
      derived.glance,
      _boardActions.openGlance,
    );
    return derived;
  }

  static bool _sameKey(List<Object?> a, List<Object?>? b) {
    if (b == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final x = a[i];
      final y = b[i];
      if (x is List || x is Map || x is Set) {
        if (!identical(x, y)) return false;
      } else if (x != y) {
        return false;
      }
    }
    return true;
  }

  HomeBoardData _deriveBoardData(
    SavedConnection conn, {
    required ActiveChatService? service,
    required List<ActiveChat> chats,
    required MissionBackendSnapshot? snapshot,
    required BotRosterStore store,
    required DateTime now,
    required bool readOnly,
  }) {
    final strings = Strings.of(context);
    final archive = _archive;
    final recents = _visibleRecentSessions;

    // Chats: the Home recents with their live status (same derivation as
    // the chat pill and Conversaciones) and the server's unread flag.
    String? botName(String profile) {
      final info = store.profile(profile);
      if (info != null ? info.isMainProfile : profile == 'default') {
        return profileVisibleNameOf(store, profile);
      }
      final title = info?.botTitle?.trim();
      if (title != null && title.isNotEmpty) return title;
      return profile;
    }

    final mainOwner = Session.profileOwner(
      widget.connManager.activeProfileFor(conn.id),
    );
    final chatItems = <HomeChatItem>[];
    final keyById = <String, String>{};
    for (final session in recents) {
      keyById[session.id] = session.logicalId;
      keyById[session.logicalId] = session.logicalId;
      final activeChat = service?.of(
        conn.id,
        session.id,
        profile: session.profile,
      );
      final status = resolveSessionLiveStatus(
        chat: activeChat?.liveStatus,
        chatAuthoritative:
            activeChat != null &&
            (activeChat.hasDesktopRuntime || activeChat.lastTerminalAt != null),
        chatSettledAt: activeChat?.lastTerminalAt,
        global: _globalActivityFor(conn, session),
      );
      // A stale roster entry (one missed read) keeps the row as it was
      // until the next read settles, so a single absence never blinks
      // the working state; the aggregate drops it on the second absence.
      final live = status.turnLive;
      final working = live && status.phase != SessionLivePhase.waitingForUser;
      final waiting = live && status.phase == SessionLivePhase.waitingForUser;
      DateTime? since;
      if (working) {
        // The roster's started_at is the session's age, never this turn's.
        // Read the same origin as the chat; unknown means no clock.
        since = status.stale
            ? null
            : activeChat?.turnClockOrigin ??
                  activeChat?.provisionalTurnStartedAt;
      }
      final preview = sessionListPreview(session);
      final owner = Session.profileOwner(session.profile);
      final ownerProfile = store.profile(owner);
      final isMainProfile =
          owner == mainOwner ||
          (ownerProfile != null && isMainBot(ownerProfile));
      final paused = activeChat != null && activeChat.queueParked
          ? activeChat.queuedEntries.length
          : 0;
      chatItems.add(
        HomeChatItem(
          key: session.logicalId,
          title:
              archive?.titleForSession(session, strings: strings) ??
              localizedSessionTitle(strings, session),
          preview: preview ?? '',
          draft: session.hasLocalDraft,
          at: DateTime.fromMillisecondsSinceEpoch(
            (session.lastActivityAt * 1000).round(),
          ),
          unread:
              !working &&
              (archive?.isSessionUnread(session) ?? session.unread == true),
          working: working,
          workingSince: since,
          step: working ? homeStepLabel(strings, status) : null,
          waitingForUser: waiting,
          queuedPaused: paused,
          // A turn that ended in an error no later prompt replaced (the
          // chat's own retry token); only attached chats know it.
          failed: !working && activeChat?.currentFailedTurnToken != null,
          profileName: owner,
          agentName: isMainProfile ? null : botName(owner),
          ref: session,
        ),
      );
    }

    // Approvals: attached chats (any profile of this connection), then the
    // hosted rooms of the Bots read when it is recent enough. Answering one
    // here goes through the chat's own path, so the chat's card clears too.
    final approvals = <HomeApprovalItem>[
      ...homeChatApprovals(
        chats,
        readOnly: readOnly,
        chatKey: (chat) =>
            keyById[chat.storedSessionId ?? chat.sessionId] ??
            keyById[chat.sessionId],
        whereOf: (chat) => _isBotChat(chat) ? '' : chat.sessionTitle,
        actorOf: (chat) => _isBotChat(chat)
            ? botName(Session.profileOwner(chat.sessionProfile))
            : null,
      ),
    ];
    final questions = homeChatQuestions(
      chats,
      readOnly: readOnly,
      chatKey: (chat) =>
          keyById[chat.storedSessionId ?? chat.sessionId] ??
          keyById[chat.sessionId],
      whereOf: (chat) => _isBotChat(chat) ? '' : chat.sessionTitle,
      actorOf: (chat) => _isBotChat(chat)
          ? botName(Session.profileOwner(chat.sessionProfile))
          : null,
    );
    final groups = snapshot?.hostedGroups ?? HostedGroupsSnapshot.empty;
    final roomsState = _roomsReads.observe(
      MissionSnapshotCache.keyOf(conn),
      snapshot,
    );
    String roomTitle(HostedGroupRoom room) =>
        snapshot?.roomIdentity(room)?.name ?? room.name;
    final roomPrefs = SharedPreferencesRoomPrefs(widget.connManager.prefs);
    // The same attention as the Bots needs-you dot (approvals, replies to
    // the user, failed turns), with this device's acks applied.
    final attention = AttentionSummary.fromSnapshot(
      groups,
      acks: roomPrefs.acksFor,
    );
    if (snapshot != null &&
        homeRoomApprovalsCurrent(snapshot, now, _roomApprovalMaxAge)) {
      approvals.addAll(
        homeRoomApprovals(
          groups,
          attention,
          titleOf: roomTitle,
          readOnly: readOnly,
          // The room list is read every few seconds, its rooms' driver
          // status only while a room is open: each room's approvals must
          // be as recent as the snapshot's used to be.
          readSince: now.subtract(_roomApprovalMaxAge),
        ).where((item) => !_answeredRoomApprovals.contains(item.key)),
      );
    }

    // A roster restored from disk (fromCache) is display data: it keeps the
    // Bots widget from sitting on a placeholder after a cold start until a
    // live read replaces it. Only a live roster counts as "known" below.
    final profiles = store.isLive
        ? store.profiles
        : (snapshot?.profiles ?? store.profiles);
    final todayRows = [
      for (final s in recents)
        (
          lastActivityAt: s.lastActivityAt,
          messages: s.messageCount,
          tools: s.toolCallCount,
        ),
    ];
    final serverInfo = _serverInfo;
    final tasksBoard = _tasksBoard;
    return HomeBoardData(
      now: now,
      profiles: profiles,
      avatarCache: ProfileFace.cacheFor(conn, rosterTicket: store.ticket),
      approvals: approvals,
      questions: questions,
      chats: chatItems,
      recents: _withAgentThreads(chatItems),
      chatsLoaded: _initialLoadComplete,
      mainName: _activeProfileLabel(context),
      threads: _homeThreads(conn),
      bots: homeBoardBots(
        titleOf: (session) =>
            localizedSessionTitle(Strings.of(context), session),
        profiles: profiles,
        sessions: snapshot?.sessions ?? const [],
        strings: strings,
        activeSessions: _activeRoster,
        observedAt: _activeRosterAt,
        turnStartedAtOf: (id, profile) =>
            service?.of(conn.id, id, profile: profile)?.turnClockOrigin,
        liveChats: service == null
            ? const []
            : missionLiveChats(service, conn.id, _recentSessions),
        now: now,
      ),
      rooms: homeBoardRooms(
        groups,
        acksFor: roomPrefs.acksFor,
        titleOf: roomTitle,
        now: now,
        attention: attention,
      ),
      botsLoaded: snapshot != null || store.snapshot != null,
      roomsState: roomsState,
      roomsFailedReads: _roomsReads.failedReads,
      botsKnown:
          store.isLive ||
          snapshot?.profilesCapability == MissionCapabilityState.available,
      automations: _cronJobs == null
          ? null
          : homeAutomations(_cronJobs!, parseTime: cronParseTime),
      automationsFailed: _cronFailed,
      tasks: tasksBoard == null ? null : homeTasks(tasksBoard),
      tasksFailed: _tasksFailed,
      sshGateway: conn.sshGateway,
      limits: _limits,
      server: HomeBoardServer(
        label: conn.label,
        online: _healthOk,
        link: _link?.kind,
        checking: _statusChecking,
        latencyMs: _healthOk && !_socketDown ? _latencyMs : null,
        version: serverInfo?.version,
        updateAvailable: serverInfo?.update,
      ),
      today: _initialLoadComplete
          ? HomeBoardToday.fromSessions(todayRows, now: now)
          : null,
    ).withGlance();
  }

  static bool _isBotChat(ActiveChat chat) =>
      chat.sessionId.startsWith('mob-bot-');

  late final HomeBoardActions _boardActions = HomeBoardActions(
    answer: _answerApproval,
    answerQuestion: _answerQuestion,
    viewApproval: _viewApproval,
    viewQuestion: (question) {
      if (question.ref case final HomeChatQuestionRef ref) {
        _openAttachedChat(ref.chat);
      }
    },
    openTasks: (task) => _openTasks(
      taskId: switch (task?.ref) {
        final KanbanTask t => t.id,
        _ => null,
      },
    ),
    retry: _retryBoardReads,
    openChat: (chat) {
      if (chat.ref case final Session session) _openChat(session);
      if (chat.ref case final AgentSession thread) {
        unawaited(_openAgentThread(thread));
      }
    },
    openRoom: (roomKey) => _openInBots(
      MissionControlOpenTarget.room(sessionId: '', roomId: roomKey),
    ),
    openBot: (bot) => _openInBots(
      MissionControlOpenTarget.bot(
        sessionId: bot.profile?.canonicalBotChatSessionId ?? '',
        profile: bot.profileName,
      ),
    ),
    openAutomation: (automation) => _openAutomations(
      job: switch (automation?.ref) {
        final CronJob job => job,
        _ => null,
      },
    ),
    openServer: () {
      final conn = _active;
      if (conn != null) showInstanceStatusSheet(context, conn);
    },
    openSessions: () {
      final conn = _active;
      if (conn != null) openDockSessions(context, conn, widget.connManager);
    },
    openThread: (work) => unawaited(_openThread(work)),
    openThreadAsk: (ask) => unawaited(_openThreadAsk(ask)),
  );

  /// Answers with the request's own existing path: the attached chat's
  /// `resolveApproval`, or `groups.approve` for a room.
  Future<void> _answerApproval(
    HomeApprovalItem item, {
    required bool allow,
  }) async {
    final conn = _active;
    if (conn == null) return;
    if (conn.readOnly) {
      showReadOnlyNotice(context);
      return;
    }
    final choice = allow ? ApprovalScope.once.wire : ApprovalScope.deny.wire;
    // The chat's own rules: read-only mode blocks approving and approving
    // asks App Lock first; denying never does.
    final allowed = await approvalAnswerAllowed(
      context,
      choice: choice,
      readOnlyInstance: conn.readOnly,
      sessionId: switch (item.ref) {
        final HomeChatApprovalRef ref =>
          ref.chat.storedSessionId ?? ref.chat.sessionId,
        _ => null,
      },
      reason: Strings.of(context).chaApproveOnce,
      lock: _appLock,
    );
    if (!allowed || !mounted) return;
    try {
      switch (item.ref) {
        case final HomeChatApprovalRef ref:
          await ref.resolve(choice);
        case final HomeRoomApprovalRef ref:
          await (widget.roomApproveOverride ?? _pooledRoomApprove)(
            conn,
            roomId: ref.room.roomId,
            action: ref.action,
            choice: choice,
          );
          _answeredRoomApprovals.add(item.key);
      }
    } catch (error) {
      debugPrint(
        '[home-dashboard] approval answer failed (${error.runtimeType})',
      );
      if (mounted) {
        HermesNotice.of(context).showSnackBar(
          SnackBar(content: Text(Strings.of(context).inicioApprovalFailed)),
          kind: HermesNoticeKind.error,
        );
      }
    }
    if (mounted) setState(() => _activityRevision++);
  }

  /// Sends one of a question's own choices through the chat that asked
  /// (the chat's `clarify.respond`), only while it still waits on it.
  Future<void> _answerQuestion(HomeQuestionItem item, String choice) async {
    final conn = _active;
    if (conn == null) return;
    if (conn.readOnly) {
      showReadOnlyNotice(context);
      return;
    }
    try {
      switch (item.ref) {
        case final HomeChatQuestionRef ref:
          await ref.answer(choice);
      }
    } catch (error) {
      debugPrint(
        '[home-dashboard] question answer failed (${error.runtimeType})',
      );
      if (mounted) {
        HermesNotice.of(context).showSnackBar(
          SnackBar(content: Text(Strings.of(context).inicioApprovalFailed)),
          kind: HermesNoticeKind.error,
        );
      }
    }
    if (mounted) setState(() => _activityRevision++);
  }

  static Future<void> _pooledRoomApprove(
    SavedConnection connection, {
    required String roomId,
    required RoomApprovalAction action,
    required String choice,
  }) => pooledRoomApprove(
    connection,
    roomId: roomId,
    action: action,
    choice: choice,
  );

  void _viewApproval(HomeApprovalItem item) {
    switch (item.ref) {
      case final HomeRoomApprovalRef ref:
        _openInBots(
          MissionControlOpenTarget.room(sessionId: '', roomId: ref.room.roomId),
        );
      case final HomeChatApprovalRef ref:
        _openAttachedChat(ref.chat);
    }
  }

  /// Opens the screen of an attached chat that asks something: its Bot
  /// Chat in Bot Mode, or the conversation.
  void _openAttachedChat(ActiveChat chat) {
    final profile = Session.profileOwner(chat.sessionProfile);
    if (_isBotChat(chat)) {
      _openInBots(
        MissionControlOpenTarget.bot(
          sessionId: chat.storedSessionId ?? '',
          profile: profile,
        ),
      );
      return;
    }
    final id = chat.storedSessionId ?? chat.sessionId;
    final session =
        _recentSessions
            .where((s) => s.id == id || s.logicalId == id)
            .firstOrNull ??
        Session(
          id: id,
          title: chat.sessionTitle,
          model: 'hermes-agent',
          source: 'mobile',
          messageCount: 1,
          isActive: true,
          preview: '',
          startedAt: 0,
          profile: profile,
        );
    _openChat(session);
  }

  /// Bot Chats and rooms open through Bot Mode, as notifications do: the
  /// canonical chat or the room (landing on its «new» divider) on top.
  void _openInBots(MissionControlOpenTarget target) {
    final conn = _active;
    if (conn == null) return;
    final override = widget.botsOpenOverride;
    if (override != null) {
      override(target);
      return;
    }
    final navigator = Navigator.of(context);
    if (MissionControlScreen.openInExisting(navigator, conn.id, target)) {
      return;
    }
    navigator
        .push(
          MissionControlOwnerRoute<void>(
            builder: (_) => MissionControlScreen(
              connection: conn,
              connManager: widget.connManager,
              activeChats: _activeChats,
              initialOpenTarget: target,
            ),
          ),
        )
        .then((_) => _refreshWhenUncovered());
  }

  void _openTasks({String? taskId}) {
    final conn = _active;
    if (conn == null) return;
    Navigator.of(context)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => TasksScreen(
              connection: conn,
              connManager: widget.connManager,
              initialTaskId: taskId,
            ),
          ),
        )
        .then((_) {
          _tasksReadAt = null;
          _refreshWhenUncovered();
        });
  }

  void _openAutomations({CronJob? job}) {
    final conn = _active;
    if (conn == null) return;
    Navigator.of(context)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => CronScreen(
              connection: conn,
              connManager: widget.connManager,
              initialJobId: job?.id,
              profileOverride: job?.sourceProfile,
            ),
          ),
        )
        .then((_) {
          _cronReadAt = null;
          _refreshWhenUncovered();
        });
  }

  /// The board of the active connection + profile: the one the user
  /// arranged on this device, else the default (with bots or rooms: Ahora,
  /// Bots, Salas and Cron; one agent: Ahora, Chats, Cron and Tareas).
  ///
  /// Which default applies is remembered once a Bots read tells, so the
  /// first frame of the next launch already shows the right board.
  HomeBoardLayout _layoutFor(SavedConnection conn, {HomeBoardData? data}) {
    final owner = Session.profileOwner(
      widget.connManager.activeProfileFor(conn.id),
    );
    final scope = '${conn.id}\u0000$owner';
    final store = _boardStore ??= HomeBoardStore(widget.connManager.prefs);
    // With bots or rooms on screen it is the bots board; «one agent» only
    // once the server's own list says there are none.
    final bool? team = data == null
        ? null
        : data.bots.isNotEmpty || data.rooms.isNotEmpty
        ? true
        : data.botsKnown
        ? false
        : null;
    if (team != null) {
      if (store.team(conn.id, owner) != team) {
        unawaited(
          store.rememberTeam(conn.id, owner, team).catchError((Object error) {
            debugPrint('[home-board] default kept (${error.runtimeType})');
            return false;
          }),
        );
        if (!_boardArranged) _boardLayout = null;
      }
    }
    if (_boardLayout == null || _boardScope != scope) {
      _boardScope = scope;
      _boardArranged = store.read(conn.id, owner) != null;
      _boardLayout = store.load(conn.id, owner, team: team);
    }
    // v30 (R8): no «Hilos» widget, not even on a board saved with it.
    return HomeWidgetCatalog.shown(_boardLayout!);
  }

  void _saveLayout(SavedConnection conn, HomeBoardLayout layout) {
    final owner = Session.profileOwner(
      widget.connManager.activeProfileFor(conn.id),
    );
    setState(() {
      _boardLayout = layout;
      _boardArranged = true;
      _boardScope = '${conn.id}\u0000$owner';
    });
    unawaited(
      (_boardStore ??= HomeBoardStore(
        widget.connManager.prefs,
      )).save(conn.id, owner, layout).catchError((Object error) {
        debugPrint('[home-board] save failed (${error.runtimeType})');
      }),
    );
    // A widget added now may need data Home does not read for the others.
    _refreshBoardExtras(conn);
  }

  bool get _locked => _appLock?.locked.value == true;

  /// Reads only what a widget on the board needs and Home does not already
  /// read: the Bot Mode snapshot (Bots, Bot, Salas; at most once a minute),
  /// the server version/update (Servidor), the plan limits (Límites)
  /// and the Kanban board (Tareas). Runs on Home's own refresh cadence,
  /// never on a timer, and never while App Lock is locked.
  void _refreshBoardExtras(SavedConnection conn) {
    if (_locked || !_healthOk || _active?.id != conn.id) return;
    final layout = _boardLayout;
    if (layout == null) return;
    if (_boardNeedsMission) {
      _missionPrewarm.refreshForHome(connection: conn);
    }
    if (layout.contains(HomeWidgetKind.server)) {
      unawaited(_refreshServerInfo(conn));
    }
    if (layout.contains(HomeWidgetKind.planLimits)) {
      unawaited(_refreshLimits(conn));
    }
    if (layout.contains(HomeWidgetKind.tasks)) {
      unawaited(_refreshTasks(conn));
    }
  }

  Future<void> _refreshServerInfo(SavedConnection conn) async {
    final loader =
        widget.serverInfoLoader ??
        (widget.clientFactory == null ? _defaultServerInfo : null);
    if (loader == null) return;
    final now = DateTime.now();
    final at = _serverInfoAt;
    if (_serverInfoScope == conn.id &&
        at != null &&
        now.difference(at) < _serverInfoMaxAge) {
      return;
    }
    _serverInfoAt = now;
    _serverInfoScope = conn.id;
    ({String? version, bool? update})? info;
    try {
      info = await loader(conn);
    } catch (error) {
      debugPrint('[home-board] server info (${error.runtimeType})');
      info = null;
    }
    if (!mounted || _active?.id != conn.id || _locked || info == null) return;
    setState(() => _serverInfo = info);
  }

  static Future<({String? version, bool? update})> _defaultServerInfo(
    SavedConnection conn,
  ) async {
    final client = DashboardClient.lazy(conn);
    try {
      final status = await client.getServerStatus();
      final version = status['version']?.toString().trim();
      bool? update;
      try {
        final payload = await client.checkUpdate();
        update = HermesUpdatePresentation.fromPayload(
          payload,
          fallbackVersion: version ?? '',
        ).hasUpdate;
      } catch (_) {
        update = null;
      }
      return (
        version: version == null || version.isEmpty ? null : version,
        update: update,
      );
    } finally {
      client.close();
    }
  }

  /// Plan limits through an attached chat of this connection that already
  /// has a runtime (`session.usage`, as the model sheet reads them); Home
  /// never opens a runtime for it.
  Future<void> _refreshLimits(SavedConnection conn) async {
    final now = DateTime.now();
    final at = _limitsAt;
    if (_limitsScope == conn.id &&
        at != null &&
        now.difference(at) < _limitsMinInterval) {
      return;
    }
    final override = widget.limitsLoader;
    Future<AccountUsageLimits?> Function()? load;
    if (override != null) {
      load = () => override(conn);
    } else {
      final service = _activeChats;
      if (service == null) return;
      // The limits are those of the account behind the chat's model: the
      // active profile's own chat first, then any other with a runtime.
      final owner = Session.profileOwner(
        widget.connManager.activeProfileFor(conn.id),
      );
      ActiveChat? chosen;
      for (final chat in missionActiveChats(
        service,
        conn.id,
        _recentSessions,
      )) {
        if (!chat.hasDesktopRuntime) continue;
        chosen ??= chat;
        if (Session.profileOwner(chat.sessionProfile) == owner) {
          chosen = chat;
          break;
        }
      }
      load = chosen?.loadAccountUsage;
    }
    if (load == null) return;
    _limitsAt = now;
    _limitsScope = conn.id;
    AccountUsageLimits? limits;
    try {
      limits = await load();
    } catch (error) {
      debugPrint('[home-board] plan limits (${error.runtimeType})');
      limits = null;
    }
    if (!mounted || _active?.id != conn.id || _locked || limits == null) {
      return;
    }
    setState(() => _limits = limits);
    // The launcher widgets name the same subscription.
    final published = homeWidgetLimits(
      limits,
      Strings.of(context),
      languageCode: Localizations.localeOf(context).languageCode,
    );
    final app = context.findAncestorStateOfType<HermesAppState>();
    final update = widget.homeWidgetUpdateOverride ?? app?.updateHomeWidget;
    unawaited(
      update?.call((current) => current.copyWith(limits: published)) ??
          Future<void>.value(),
    );
  }

  /// What the keyboard takes from the page: the inset the Scaffold below
  /// shortens its body by. Looked up without depending on it, so Home is
  /// not rebuilt for the keyboard.
  double _keyboardInset() {
    if (!mounted) return 0;
    final query = context.getInheritedWidgetOfExactType<MediaQuery>();
    return query?.data.viewInsets.bottom ?? 0;
  }

  Widget _buildBoard(
    SavedConnection active, {
    required List<Widget> banners,
    required double bottomClearance,
  }) {
    final lock = _appLock?.locked;
    Widget board() {
      // App Lock: nothing private is derived or painted before unlock.
      if (_locked) {
        return ListView(
          key: const ValueKey('home-board-locked'),
          physics: const AlwaysScrollableScrollPhysics(),
        );
      }
      final data = _boardDataFor(active);
      final layout = _layoutFor(active, data: data);
      return HomeBoardSteady(
        keyboard: _keyboardInset,
        child: HomeBoardView(
          key: _boardViewKey,
          layout: layout,
          data: data,
          actions: _boardActions,
          newId: (_boardStore ??= HomeBoardStore(
            widget.connManager.prefs,
          )).newId,
          clock: _clock,
          onChanged: (next) => _saveLayout(active, next),
          // What is still unknown on a cold start waits inside its own
          // widget; the board keeps its rows.
          leading: [
            ...banners,
            if (_healthOk &&
                !active.readOnly &&
                data.chatsLoaded &&
                data.chats.isEmpty)
              HermesPrimaryButton(
                key: const ValueKey('home-first-chat'),
                label: Strings.of(context).mpnFirstChat(
                  mainProfileVisibleName(
                    BotRosterRegistry.shared.peek(active.id),
                  ),
                ),
                icon: HIcons.chat_bubble_outline,
                onTap: _newChat,
              ),
          ],
          bottomPadding: bottomClearance,
          initiallyEditing: widget.initiallyEditingBoard,
          onEditingChanged: (_) {
            // The header gives way to the edit bar, and comes back.
            if (mounted) setState(() {});
          },
        ),
      );
    }

    if (lock == null) return board();
    return ValueListenableBuilder<bool>(
      valueListenable: lock,
      builder: (context, _, _) => board(),
    );
  }

  @override
  Widget build(BuildContext context) =>
      EnclosingRoute(onRoute: _attachRoute, child: _buildScreen(context));

  Widget _buildScreen(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final dashboardLoginIssue =
        _healthOk &&
        (_dashboardAuth == DashboardAuthCheck.invalidCredentials ||
            _dashboardAuth == DashboardAuthCheck.loginRequired);
    final page = Scaffold(
      appBar: HermesAppBar(
        centerTitle: false,
        titleSpacing: 0,
        // Home's own header, as approved: a plain menu icon, the title block
        // as text at the start and the profile's round button standing
        // alone. Nothing scrolls under it, so nothing floats and no scrim.
        floatingLeading: false,
        titleInPill: false,
        actionsInPill: false,
        scrim: false,
        // Active profile, one tap from Home (Desktop's profile rail). Its
        // ring ends 16 dp from the screen edge, like the menu icon's side.
        // Before it, «Editar» opens the board's edit mode (the long press
        // on a tile still does); it steps aside on the narrowest screens.
        actions: [
          if (_active != null &&
              !_locked &&
              !_boardEditing &&
              MediaQuery.sizeOf(context).width >= _HeaderTextAction.minWidth)
            _HeaderTextAction(
              key: const ValueKey('home-header-edit'),
              label: Strings.of(context).commonEdit,
              onTap: () => _boardViewKey.currentState?.setEditing(true),
            ),
          if (_active != null)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 8, end: 14),
              child: ProfileSwitcherButton(
                connection: _active!,
                connManager: widget.connManager,
                compact: true,
                rosterRegistry: _rosterRegistry,
                // A tap opens the profile switcher; the active profile's page
                // is «Ver perfil» in that sheet and the long press.
                onOpenProfile: () => unawaited(
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ProfileHubScreen(
                        connection: _active!,
                        connManager: widget.connManager,
                        profile: _activeProfileName(_active!),
                        rosterRegistry: _rosterRegistry,
                      ),
                    ),
                  ),
                ),
                onManage: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ProfilesScreen(
                      connection: _active!,
                      connManager: widget.connManager,
                    ),
                  ),
                ),
              ),
            ),
        ],
        // Todo el bloque de título abre la hoja de estado: la línea de 16dp
        // sola quedaba lejísimos del target mínimo de 48dp, y el gesto no
        // tenía rol de botón ni pista de qué abre (spec 028 A-110).
        title: Semantics(
          button: _active != null,
          hint: _active == null ? null : Strings.of(context).homeOpenStatusHint,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _active == null
                ? null
                : () => showInstanceStatusSheet(context, _active!),
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              alignment: Alignment.centerLeft,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Título configurable (Ajustes › Título del header), REACTIVO:
                  // el notifier global lo refleja al instante al volver de Ajustes.
                  ValueListenableBuilder<String>(
                    valueListenable: headerTitleNotifier,
                    builder: (context, title, _) => Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SeasonalMark(key: ValueKey('home-header-mark')),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            title,
                            key: const ValueKey('home-header-title'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              letterSpacing: -0.2,
                              fontSize: 18,
                              color: colors.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 1),
                  // Línea de estado → hoja con el detalle de la instancia
                  // (gateway/dashboard/bridge/notificaciones). Solo si hay instancia.
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AnimatedContainer(
                        duration: reduceMotion
                            ? Duration.zero
                            : const Duration(milliseconds: 180),
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _statusChecking || dashboardLoginIssue
                              ? colors.warning
                              : _healthOk
                              ? colors.success
                              : colors.textDisabled,
                        ),
                      ),
                      const SizedBox(width: 6),
                      // Flexible: con el selector de perfil en la barra, la línea
                      // de estado debe recortarse en vez de desbordar.
                      Flexible(
                        child: _followsActiveProfile(
                          (context) => Text(
                            _statusChecking
                                ? Strings.of(context).homeStatusChecking(
                                    _active?.label ??
                                        Strings.of(
                                          context,
                                        ).homeStatusAgentConsole,
                                  )
                                : _healthOk &&
                                      _dashboardAuth ==
                                          DashboardAuthCheck.invalidCredentials
                                ? Strings.of(
                                    context,
                                  ).m1215HomeDashboardWrongPassword(
                                    _active?.label ?? '',
                                  )
                                : _healthOk &&
                                      _dashboardAuth ==
                                          DashboardAuthCheck.loginRequired
                                ? Strings.of(
                                    context,
                                  ).m1215HomeDashboardLoginRequired(
                                    _active?.label ?? '',
                                  )
                                : _healthOk
                                ? Strings.of(context).homeStatusOnline(
                                    _activeProfileLabel(context),
                                  )
                                : _active == null
                                ? Strings.of(context).homeStatusAgentConsole
                                : Strings.of(
                                    context,
                                  ).homeStatusOffline(_active!.label),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              // The board's own quiet line: the support
                              // size, no tracking, the secondary ink.
                              fontSize: HermesType.supportSize,
                              height: 16 / HermesType.supportSize,
                              color: colors.textSecondary,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      drawerEnableOpenDragGesture: HermesDrawer.openDragEnabled(context),
      drawerEdgeDragWidth: HermesDrawer.edgeDragWidth(context),
      drawer: HermesDrawer(
        connection: _active,
        connManager: widget.connManager,
        current: DrawerSection.home,
        connected: _healthOk && !_socketDown,
        link: _link?.kind,
        checking: _statusChecking,
        // A section closed. Going on to another section pops the first
        // and pushes the next at once: Home is covered, and reloading then
        // (status, list, cron, Bot Mode…) competed with the screen opening
        // (the owner, 8 dic). It waits to be seen, one refresh with didPopNext.
        onSectionReturn: () => _refreshWhenUncovered(reload: true),
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: () {
              final active = _active;
              if (_connections.isEmpty || active == null) {
                return _EmptyHomeState(
                  onAdd: _showAddDialog,
                  bottomClearance: FeatureFlags.instance.gestureDock.value
                      ? gestureDockFootprint(context)
                      : 48 + 12 + 6 + MediaQuery.paddingOf(context).bottom + 16,
                );
              }
              final isRemoteAndOffline =
                  _initialLoadComplete && !_healthOk && !_checking;
              // El dock flotante (`Dock`) se pinta como overlay
              // (Positioned) ENCIMA de esta lista, no reserva espacio por sí
              // mismo. Sin este margen extra, el último item de recientes
              // quedaba tapado/cortado por el dock (confirmado por captura
              // real del dispositivo). Reserva: alto del dock (48) + su
              // separación del borde (12) + el lift máximo de la profundidad
              // "Flotante" (6) + el inset seguro inferior del sistema +
              // un margen de aire adicional para que no quede pegado.
              // With the gesture dock (QA 9494 default) the clearance is
              // its own footprint: inset + gap + bar + breathing room.
              final dockBottomClearance =
                  FeatureFlags.instance.gestureDock.value
                  ? gestureDockFootprint(context)
                  : 48 + 12 + 6 + MediaQuery.paddingOf(context).bottom + 16;
              final banners = <Widget>[
                BatteryOptimizationPrompt(
                  prefs: widget.connManager.prefs,
                  hasConnection: _connections.isNotEmpty,
                ),
                // A failed refresh keeps the last good list, but still says
                // so and offers the retry.
                if (_recentListFailed && !isRemoteAndOffline)
                  _ProfileListErrorCard(
                    profile: ProfileScopeLabel.display(
                      Strings.of(context),
                      widget.connManager.activeProfileFor(active.id),
                    ),
                    onRetry: _refreshStatus,
                    onSignIn: _recentListLoginRefused ? _signInFromList : null,
                  ),
                if (isRemoteAndOffline)
                  _RemoteInstanceOfflineCard(
                    colors: colors,
                    label: active.label,
                    onRetry: _refreshStatus,
                    onEditInstance: _openInstances,
                  ),
              ];
              // El compositor y los avisos de estado viven fuera del área que
              // scrollea: solo la lista de conversaciones recientes se mueve
              // al hacer scroll, para que el compositor no "desaparezca" al
              // bajar por la lista (confirmado como bug real en dispositivo).
              final content = RefreshIndicator(
                color: colors.accent,
                onRefresh: _refreshStatus,
                child: _buildBoard(
                  active,
                  banners: banners,
                  bottomClearance: dockBottomClearance,
                ),
              );
              return content;
            }(),
          ),
          Dock(
            profileId: DockProfileId.general,
            showBackContext: dockShowsBack(context),
            onBack: () => Navigator.of(context).maybePop(),
            actions: {
              // Este dock YA vive en Inicio: "Inicio" se pinta como sección
              // activa y sin acción propia, en vez de navegar a sí mismo.
              DockItemId.home: const DockItemAction(selected: true),
              DockItemId.create: DockItemAction(
                onTap: _active == null ? null : _newChat,
              ),
              DockItemId.bots: DockItemAction(
                onTap: _active == null
                    ? null
                    : () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => MissionControlScreen(
                            connection: _active!,
                            connManager: widget.connManager,
                          ),
                        ),
                      ).then((_) => _refreshWhenUncovered()),
              ),
              DockItemId.settings: DockItemAction(
                onTap: _active == null
                    ? null
                    : () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => AppSettingsScreen(
                            connection: _active!,
                            connManager: widget.connManager,
                          ),
                        ),
                      ).then((_) => _refreshWhenUncovered(reload: true)),
              ),
              // Accesos directos opcionales (ocultos de fábrica en el
              // catálogo); mismas pantallas/criterios que ya usa HermesDrawer.
              DockItemId.cron: DockItemAction(
                onTap: _active == null
                    ? null
                    : () => openDockCron(context, _active!, widget.connManager),
              ),
              DockItemId.tasks: DockItemAction(
                onTap: _active == null
                    ? null
                    : () =>
                          openDockTasks(context, _active!, widget.connManager),
              ),
              DockItemId.sessions: DockItemAction(
                onTap: _active == null
                    ? null
                    : () => openDockSessions(
                        context,
                        _active!,
                        widget.connManager,
                      ),
              ),
              DockItemId.agents: DockItemAction(
                onTap: _active == null
                    ? null
                    : () =>
                          openDockAgents(context, _active!, widget.connManager),
              ),
            },
          ),
        ],
      ),
    );
    // Editing the board: the same page without its header, whose place
    // the board's edit bar takes.
    if (!_boardEditing || _active == null || _locked) return page;
    return Scaffold(
      drawerEnableOpenDragGesture: page.drawerEnableOpenDragGesture,
      drawerEdgeDragWidth: page.drawerEdgeDragWidth,
      drawer: page.drawer,
      body: page.body,
    );
  }
}

/// Estado editorial de la instancia remota. Diagnóstico y acciones permanecen
/// visibles; la explicación secundaria se pliega para no dominar el Home.
/// The active profile's list could not be read while the connection is up:
/// says so where the list goes, without turning Home offline.
class _ProfileListErrorCard extends StatelessWidget {
  final String profile;
  final VoidCallback onRetry;
  final VoidCallback? onSignIn;

  const _ProfileListErrorCard({
    required this.profile,
    required this.onRetry,
    this.onSignIn,
  });

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    return HermesEmptyState(
      key: const ValueKey('home-profile-list-error'),
      compact: true,
      title: s.homeProfileListErrorTitle(profile),
      body: onSignIn != null
          ? s.s2SessionExpiredBody
          : s.homeProfileListErrorBody,
      primaryLabel: onSignIn != null ? s.s2SessionExpiredSignIn : s.commonRetry,
      primaryIcon: onSignIn != null
          ? HIcons.login_rounded
          : HIcons.refresh_rounded,
      onPrimary: onSignIn ?? onRetry,
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 22),
    );
  }
}

class _RemoteInstanceOfflineCard extends StatefulWidget {
  final HermesThemeColors colors;
  final String label;
  final VoidCallback onRetry;
  final VoidCallback onEditInstance;

  const _RemoteInstanceOfflineCard({
    required this.colors,
    required this.label,
    required this.onRetry,
    required this.onEditInstance,
  });

  @override
  State<_RemoteInstanceOfflineCard> createState() =>
      _RemoteInstanceOfflineCardState();
}

class _RemoteInstanceOfflineCardState
    extends State<_RemoteInstanceOfflineCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = widget.colors;
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Material(
        color: colors.surfaceVariant.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        HIcons.cloud_off_rounded,
                        size: 18,
                        color: colors.textSecondary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          widget.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: colors.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Icon(HIcons.circle, size: 7, color: colors.textDisabled),
                      const SizedBox(width: 6),
                      Text(
                        Strings.of(context).homeOfflineChip,
                        style: TextStyle(
                          fontSize: 10.5,
                          color: colors.textSecondary,
                          letterSpacing: 0.25,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 4,
                    runSpacing: 2,
                    children: [
                      TextButton.icon(
                        key: const ValueKey('home-offline-retry'),
                        onPressed: widget.onRetry,
                        icon: const Icon(HIcons.refresh_rounded, size: 18),
                        label: Text(s.commonRetry),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(48, 48),
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          foregroundColor: colors.accentHover,
                        ),
                      ),
                      // A connection that only had the Gateway meets the
                      // Dashboard here: the official command, one tap away.
                      TextButton.icon(
                        key: const ValueKey('home-offline-dashboard-setup'),
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => ManualSetupPage(
                              connManager: context
                                  .findAncestorWidgetOfExactType<
                                    HomeDashboardScreen
                                  >()
                                  ?.connManager,
                            ),
                          ),
                        ),
                        icon: const Icon(HIcons.terminal_rounded, size: 18),
                        label: Text(s.homeOfflineDashboardSetup),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(48, 48),
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          foregroundColor: colors.accentHover,
                        ),
                      ),
                      TextButton.icon(
                        key: const ValueKey('home-offline-details'),
                        onPressed: () => setState(() => _expanded = !_expanded),
                        icon: AnimatedRotation(
                          turns: _expanded ? 0.5 : 0,
                          duration: reduceMotion
                              ? Duration.zero
                              : const Duration(milliseconds: 160),
                          curve: Curves.easeOutCubic,
                          child: const Icon(
                            HIcons.keyboard_arrow_down_rounded,
                            size: 19,
                          ),
                        ),
                        label: Text(
                          _expanded ? s.chaErrHideDetails : s.chaErrViewDetails,
                        ),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(48, 48),
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          foregroundColor: colors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            AnimatedSize(
              duration: reduceMotion
                  ? Duration.zero
                  : const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: !_expanded
                  ? const SizedBox(width: double.infinity)
                  : Padding(
                      padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            Strings.of(
                              context,
                            ).homeInstanceDownBody(widget.label),
                            style: TextStyle(
                              fontSize: 12.5,
                              height: 1.4,
                              color: colors.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          TextButton.icon(
                            onPressed: widget.onEditInstance,
                            icon: Icon(
                              HIcons.settings_rounded,
                              size: 16,
                              color: colors.textSecondary,
                            ),
                            label: Text(
                              Strings.of(context).homeEditInstance,
                              style: TextStyle(
                                color: colors.textSecondary,
                                fontSize: 12.5,
                              ),
                            ),
                            style: TextButton.styleFrom(
                              minimumSize: const Size(48, 48),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A word in the header that does something («Editar»): the accent ink,
/// a 48 dp target, a label that grows less than the text around it and
/// never wraps.
class _HeaderTextAction extends StatelessWidget {
  const _HeaderTextAction({
    super.key,
    required this.label,
    required this.onTap,
  });
  final String label;
  final VoidCallback onTap;

  /// Under this screen width the header has no room for it beside the
  /// title and the profile.
  static const double minWidth = 360;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: HermesSpace.tap,
            minHeight: HermesSpace.tap,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x2),
            child: Center(
              widthFactor: 1,
              child: Text(
                label,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.fade,
                textScaler: MediaQuery.textScalerOf(
                  context,
                ).clamp(maxScaleFactor: 1.3),
                style: TextStyle(
                  fontSize: HermesType.valueSize,
                  fontWeight: FontWeight.w600,
                  color: colors.accentText,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Console-style welcome shown when no Gateway connections exist yet.
class _EmptyHomeState extends StatelessWidget {
  final VoidCallback onAdd;

  /// What the floating dock covers at the bottom (the recents list keeps
  /// the same room).
  final double bottomClearance;

  const _EmptyHomeState({required this.onAdd, this.bottomClearance = 0});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    // Centred in the whole body as before; it scrolls only when it does not
    // fit (very large text: Android 200 % with Hermes at 150 % overflowed a
    // 360×690 phone by 136 px), and then its end clears the floating dock,
    // so «Connect» can always be scrolled above it.
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        padding: EdgeInsets.only(bottom: bottomClearance),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Center(child: _content(context, colors, reduceMotion)),
        ),
      ),
    );
  }

  Widget _content(
    BuildContext context,
    HermesThemeColors colors,
    bool reduceMotion,
  ) =>
      TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 220),
        curve: Curves.easeOut,
        builder: (context, t, child) => Opacity(
          opacity: t,
          child: Transform.translate(
            offset: Offset(0, 8 * (1 - t)),
            child: child,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Builder(
              builder: (context) {
                final controller = context
                    .findAncestorStateOfType<HermesAppState>()
                    ?.companion;
                if (controller == null) return const SizedBox.shrink();
                return AnimatedBuilder(
                  animation: controller,
                  builder: (context, _) {
                    if (!controller.isInitialized ||
                        !controller.enabled ||
                        !controller.presenceLevel.isVisible) {
                      return const SizedBox.shrink();
                    }
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CompanionProfileFace(
                          controller: controller,
                          size: 48,
                          animate: false,
                        ),
                        const SizedBox(height: 14),
                      ],
                    );
                  },
                );
              },
            ),
            // One plain sentence and one button: no ports, no jargon.
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Text(
                Strings.of(context).homeNoInstances,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 15,
                  height: 1.4,
                  color: colors.textSecondary,
                ),
              ),
            ),
            const SizedBox(height: 14),
            TextButton.icon(
              onPressed: onAdd,
              icon: Icon(HIcons.add, size: 18, color: colors.accent),
              label: Text(
                Strings.of(context).homeAddInstance,
                style: TextStyle(color: colors.accent),
              ),
            ),
          ],
        ),
      );
}

/// Add-instance dialog with live validation against the Dashboard before
/// saving.
/// Kept public so onboarding flows elsewhere can reuse it.
