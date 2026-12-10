// Mobile Cron manager aligned with the current Hermes Desktop contract.
//
// Canonical endpoints:
//   GET    /api/cron/jobs
//   GET    /api/cron/jobs/:id/runs
//   GET    /api/cron/delivery-targets
//   GET    /api/cron/blueprints
//   GET    /api/model/options
//   POST   /api/cron/jobs | /pause | /resume | /trigger | /cancel
//   PUT    /api/cron/jobs/:id
//   DELETE /api/cron/jobs/:id
import '../services/screen_read_timing.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../../main.dart';
import '../models/agent_profile.dart';
import '../models/cron_job.dart';
import '../models/dock_config.dart' show DockItemId;
import '../navigation/chat_route.dart';
import '../navigation/enclosing_route.dart';
import '../services/bot_roster_store.dart';
import '../services/connection_manager.dart';
import '../services/cron_repository.dart';
import '../services/launcher_widget_cron.dart';
import '../design/hermes_design.dart';
import '../services/notifications/notification_mute_store.dart';
import '../services/notifications/notification_service.dart';
import '../services/tui_gateway_client.dart';
import '../theme/app_theme.dart';
import '../services/screen_snapshots.dart';
import '../utils/api_error.dart';
import '../widgets/feature_dependency_notice.dart';
import '../widgets/form_page.dart';
import '../widgets/general_dock_shell.dart';
import '../widgets/hermes_app_bar.dart';
import '../widgets/hermes_pill.dart' show TuiLoader;
import '../home/home_feed_cache.dart';
import '../widgets/hermes_premium_ui.dart'
    show HermesSegment, HermesSegmentedControl;
import '../widgets/hermes_ui.dart' show HermesField;
import '../widgets/mission_profile_avatar.dart';
import '../widgets/read_only.dart';
import '../utils/plain_preview.dart';
import 'cron_detail_page.dart';
import 'chat_screen.dart';
import 'instance_edit_screen.dart';
import 'notification_settings_screen.dart';
import '../feedback/feedback_policy.dart';

@visibleForTesting
const cronBackstopRefreshInterval = Duration(seconds: 60);

@visibleForTesting
bool isCronRefreshEvent(TuiGatewayEvent event) =>
    event.type == 'cron.changed' || event.type == 'sessions.changed';

class CronScreen extends StatefulWidget {
  final SavedConnection connection;
  final DashboardClient? clientOverride;
  final Stream<TuiGatewayEvent>? eventStreamOverride;
  final String? initialJobId;
  final String? profileOverride;
  final bool botRoutines;

  /// Cuando no es null, esta pantalla se envuelve con [GeneralDockShell]
  /// (mismo dock flotante que ya usan Ajustes y la lista de sesiones), con
  /// el "+" contextual abriendo un popover anclado en vez de navegar. Null
  /// en los call sites que todavía no tienen un `ConnectionManager` a mano
  /// (p.ej. dentro de una conversación abierta): la pantalla sigue
  /// funcionando igual, simplemente sin el dock.
  final ConnectionManager? connManager;

  /// Roster shared with every other screen; [BotRosterRegistry.shared] by
  /// default.
  final BotRosterRegistry? rosterRegistry;

  /// Replaces the local notification-policy write that follows a remote
  /// create/update (tests only: lets a test make that local step fail).
  final CronPolicyWriter? cronPolicyWriterOverride;

  const CronScreen({
    required this.connection,
    this.connManager,
    this.rosterRegistry,
    @visibleForTesting this.clientOverride,
    @visibleForTesting this.eventStreamOverride,
    @visibleForTesting this.cronPolicyWriterOverride,
    this.initialJobId,
    this.profileOverride,
    this.botRoutines = false,
    super.key,
  });

  @override
  State<CronScreen> createState() => _CronScreenState();
}

/// Persists the local notification policy of a Cron job.
typedef CronPolicyWriter =
    Future<void> Function({
      required String connId,
      required String profile,
      required String jobId,
      required CronNotifyPolicy policy,
    });

class _CronScreenState extends State<CronScreen> with WidgetsBindingObserver {
  late final DashboardClient _client;
  late CronRepository _repository;
  final TextEditingController _searchController = TextEditingController();
  Timer? _refreshTimer;
  Timer? _eventRefreshDebounce;
  Timer? _eventReconnectTimer;
  Timer? _eventStableTimer;
  final GatewayReconnectBackoff _eventReconnectBackoff =
      GatewayReconnectBackoff();
  StreamSubscription<TuiGatewayEvent>? _eventSubscription;
  TuiGatewayClient? _ownedEventClient;
  Stream<TuiGatewayEvent>? _eventStream;
  List<CronJob> _jobs = const [];

  /// Bot profiles by name (title, face) for owner lines and destinations.
  late final BotRosterRegistry _roster;
  late final BotRosterStore _rosterStore;
  MissionProfileAvatarCache? _avatarCache;
  String _profile = '';
  String _query = '';
  CronProfileScope _profileScope = CronProfileScope.active;
  String? _error;
  bool _loading = true;
  bool _fetching = false;
  bool _refreshQueued = false;
  bool _started = false;
  bool _foreground = true;
  bool _initialJobOpened = false;
  bool _legacyAllProfilesFallback = false;

  /// [_jobs] came from [HomeFeedCache] and no read of this screen has
  /// confirmed them yet.
  bool _jobsFromCache = false;

  /// ...and from the phone's copy ([HomeFeedCache.keptCron]): only what a
  /// row paints, so nothing opens, edits or acts on them until the read
  /// lands.
  bool _jobsFromKept = false;

  /// Pending Stops by job id: the attempt each one targets, '' until the
  /// cancel route names it.
  final Map<String, String> _stops = {};

  /// Jobs this screen started ("Run now" still running) or is stopping. The
  /// list is read every [cronLiveRunPollInterval] while one of them has a
  /// run in flight, as Desktop watches its selected job.
  final Set<String> _watchedRuns = {};
  Timer? _livePoll;

  DashboardDependencyFailure _dependencyFailure =
      DashboardDependencyFailure.other;

  @override
  void initState() {
    super.initState();
    // `[lecturas]`: every way in (menu, Home cards, dock, notifications,
    // a restored tab) starts this screen's load; the menu's mark is reused.
    ScreenReadTiming.opened('cron', owner: this);
    WidgetsBinding.instance.addObserver(this);
    _client = widget.clientOverride ?? DashboardClient.lazy(widget.connection);
    _repository = CronRepository(_client);
    _armRefreshTimer();
    _startEventUpdates();
    final gateway = _ownedEventClient;
    if (gateway != null) {
      _avatarCache = MissionProfileAvatarCache(
        loader: gateway.profileAvatar,
        connectionId: widget.connection.id,
      );
    }
    _roster = widget.rosterRegistry ?? BotRosterRegistry.shared;
    _roster.hydrate(widget.connection);
    _rosterStore = _roster.store(widget.connection.id)..addListener(_onRoster);
    unawaited(_loadProfiles());
  }

  void _onRoster() {
    if (mounted) setState(() {});
  }

  /// Best effort: without profile metadata the owner line still shows the
  /// procedural face and a readable name. The gateway roster carries the
  /// Bot Mode title and face; the dashboard list is the fallback.
  Future<void> _loadProfiles() async {
    final ticket = _roster.beginRead(widget.connection.id);
    try {
      final gateway = _ownedEventClient;
      List<AgentProfile> profiles;
      try {
        profiles = gateway == null
            ? await _client.getProfiles()
            : await gateway.listProfiles();
      } catch (_) {
        profiles = await _client.getProfiles();
      }
      // Shared with every screen; a late older read never wins.
      _roster.publish(
        widget.connection.id,
        widget.connection.label,
        profiles,
        ticket: ticket,
      );
    } catch (_) {}
  }

  AgentProfile? _profileInfo(String name) => _rosterStore.profile(name);

  /// Backstop refresh while the app is visible. It is cancelled in background
  /// (its ticks would only wake the isolate to find refresh disallowed) and
  /// re-armed on resume, right after the immediate resume refresh.
  void _armRefreshTimer() {
    _refreshTimer?.cancel();
    _refreshTimer = Timer.periodic(cronBackstopRefreshInterval, (_) {
      if (_refreshAllowed && !_fetching) {
        unawaited(_loadJobs(showLoader: false));
      }
    });
  }

  // The route arrives through [EnclosingRoute] (see `build`): reading
  // `ModalRoute.of(context)` from this guard subscribed the whole screen to
  // the route status, so it rebuilt in the first frame of every transition.
  ModalRoute<Object?>? _ownRoute;

  bool get _refreshAllowed =>
      mounted && _foreground && _ownRoute?.isCurrent != false;

  void _startEventUpdates() {
    final override = widget.eventStreamOverride;
    if (override != null) {
      _eventStream = override;
    } else if (widget.clientOverride == null) {
      final client = TuiGatewayClient(widget.connection);
      _ownedEventClient = client;
      _eventStream = client.events;
      unawaited(_connectEventClient());
    }
    _eventSubscription = _eventStream?.listen(
      _onDesktopEvent,
      onError: (_) {
        _eventStableTimer?.cancel();
        _eventStableTimer = null;
        _scheduleEventReconnect();
      },
    );
  }

  Future<void> _connectEventClient() async {
    final client = _ownedEventClient;
    if (client == null || client.isConnected) return;
    try {
      await client.connect();
      _eventStableTimer?.cancel();
      _eventStableTimer = Timer(GatewayReconnectBackoff.stableInterval, () {
        _eventStableTimer = null;
        if (_refreshAllowed) _eventReconnectBackoff.markHealthy();
      });
    } catch (_) {
      _scheduleEventReconnect();
    }
  }

  void _scheduleEventReconnect({bool immediate = false}) {
    final client = _ownedEventClient;
    if (!_refreshAllowed ||
        client == null ||
        client.isConnected ||
        _eventReconnectTimer != null) {
      return;
    }
    final delay = immediate
        ? Duration.zero
        : _eventReconnectBackoff.nextDelay();
    _eventReconnectTimer = Timer(delay, () {
      _eventReconnectTimer = null;
      if (_refreshAllowed) unawaited(_connectEventClient());
    });
  }

  void _onDesktopEvent(TuiGatewayEvent event) {
    if (!_refreshAllowed || !isCronRefreshEvent(event)) return;
    _eventRefreshDebounce?.cancel();
    _eventRefreshDebounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted && _foreground) unawaited(_loadJobs(showLoader: false));
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final manager = context
        .findAncestorStateOfType<HermesAppState>()
        ?.connManager;
    final activeProfile = manager?.activeProfileFor(widget.connection.id) ?? '';
    final override = widget.profileOverride?.trim() ?? '';
    final profile = override.isNotEmpty ? override : activeProfile;
    if (!_started || profile != _profile) {
      _started = true;
      _profile = profile;
      _forgetRuns();
      _repository = CronRepository(
        _client,
        profile: profile,
        botRoutines: widget.botRoutines,
      );
      // What Home (or this screen) read last of this profile paints at
      // once and the read refreshes it behind, as Desktop paints its shared
      // `$cronJobs` and shows its loader only while empty
      // (apps/desktop/src/app/cron/index.tsx:319-320, :717).
      final active = _profileScope == CronProfileScope.active;
      final cached = active ? HomeFeedCache.shared.cron(_feedScope) : null;
      // Else the list kept on the phone, after a relaunch too (the owner, 8 dic:
      // «abrir todo al toque»).
      final kept = active && cached == null
          ? ScreenSnapshots.peek(
              HomeFeedCache.keptCron,
              widget.connection,
              _profileOrDefault,
            )
          : null;
      _jobsFromKept = false;
      if (cached != null || kept != null) {
        _jobs = (cached ?? kept)!;
        _jobsFromCache = true;
        _jobsFromKept = kept != null;
        _loading = false;
      } else if (active) {
        _loadKeptJobs(profile);
      }
      unawaited(_loadJobs(showLoader: cached == null && kept == null));
    }
  }

  /// The phone's copy of [profile]'s list when this process does not hold
  /// it yet: painted only while this opening still shows its loader.
  void _loadKeptJobs(String profile) {
    unawaited(
      ScreenSnapshots.load(
        HomeFeedCache.keptCron,
        widget.connection,
        profile.isEmpty ? 'default' : profile,
      ).then((kept) {
        if (kept == null ||
            !mounted ||
            profile != _profile ||
            _profileScope != CronProfileScope.active ||
            !_loading ||
            _jobs.isNotEmpty ||
            _error != null) {
          return;
        }
        setState(() {
          _jobs = kept;
          _jobsFromCache = true;
          _jobsFromKept = true;
          _loading = false;
        });
      }),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) {
      if (_refreshTimer == null) _armRefreshTimer();
      _scheduleEventReconnect(immediate: true);
      if (!_fetching) unawaited(_loadJobs(showLoader: false));
    } else {
      if (state != AppLifecycleState.inactive) {
        _refreshTimer?.cancel();
        _refreshTimer = null;
        _livePoll?.cancel();
        _livePoll = null;
      }
      _eventReconnectTimer?.cancel();
      _eventReconnectTimer = null;
      _eventStableTimer?.cancel();
      _eventStableTimer = null;
    }
  }

  @override
  void dispose() {
    _rosterStore.removeListener(_onRoster);
    WidgetsBinding.instance.removeObserver(this);
    _refreshTimer?.cancel();
    _eventRefreshDebounce?.cancel();
    _eventReconnectTimer?.cancel();
    _eventStableTimer?.cancel();
    _livePoll?.cancel();
    unawaited(_eventSubscription?.cancel());
    unawaited(_ownedEventClient?.close());
    _searchController.dispose();
    _client.close();
    super.dispose();
  }

  Future<void> _loadJobs({bool showLoader = false}) async {
    if (_fetching) {
      _refreshQueued = true;
      return;
    }
    _fetching = true;
    if (mounted && (showLoader || _jobs.isEmpty)) {
      setState(() {
        _loading = true;
        _error = null;
        _dependencyFailure = DashboardDependencyFailure.other;
      });
    }
    final scope = _profileScope;
    final feedScope = scope == CronProfileScope.active ? _feedScope : null;
    final profile = _profileOrDefault;
    // The scope or the profile changed while this read was on its way: its
    // listing belongs to the old one, and the queued read asks for the new.
    bool stale() => scope != _profileScope || profile != _profileOrDefault;
    try {
      final listing = await _repository.listJobsForScope(scope);
      final jobs = listing.jobs;
      // The next opening (and Home) paint this listing at once.
      if (feedScope != null) {
        HomeFeedCache.shared.putCron(feedScope, jobs);
        // ...after a relaunch too.
        ScreenSnapshots.save(
          HomeFeedCache.keptCron,
          widget.connection,
          profile,
          jobs,
        );
      }
      if (stale()) return;
      // The Cron launcher widget shows this same listing (no request of
      // its own): every profile's jobs, or only this profile's.
      unawaited(
        LauncherWidgetCronPublisher.instance.offer(
          connectionId: widget.connection.id,
          jobs: jobs,
          profile:
              scope == CronProfileScope.all && !listing.usedLegacyActiveFallback
              ? null
              : profile,
        ),
      );
      if (!mounted) return;
      setState(() {
        _jobs = jobs;
        _jobsFromCache = false;
        _jobsFromKept = false;
        _loading = false;
        _error = null;
        _legacyAllProfilesFallback = listing.usedLegacyActiveFallback;
      });
      _settleRuns(jobs);
      _openInitialJobIfAvailable(jobs);
    } catch (error) {
      if (!mounted || stale()) return;
      final message = localizedApiError(Strings.of(context), error);
      setState(() {
        // A list painted from the cache is not proof the server answers:
        // a failed first read shows its notice (and retry), as before.
        if (_jobsFromCache) {
          _jobs = const [];
          _jobsFromCache = false;
          _jobsFromKept = false;
        }
        _loading = false;
        _error = message;
        _dependencyFailure = classifyDashboardDependencyFailure(error);
      });
    } finally {
      _fetching = false;
      if (_refreshQueued && mounted) {
        _refreshQueued = false;
        unawaited(_loadJobs(showLoader: false));
      } else if (mounted) {
        _armLivePoll();
      }
    }
  }

  /// Settles the pending Stops against a fresh listing (Desktop
  /// `useCronRunStop.settle`) and stops watching runs that have ended.
  void _settleRuns(List<CronJob> jobs) {
    CronJob? listed(String id) {
      for (final job in jobs) {
        if (job.id == id) return job;
      }
      return null;
    }

    final s = Strings.of(context);
    for (final MapEntry(key: id, value: target) in [..._stops.entries]) {
      final outcome = cronStopOutcome(listed(id), target);
      if (outcome == CronStopOutcome.pending) continue;
      _stops.remove(id);
      AppFeedback.of(context).notify(
        FeedbackKind.routine,
        outcome == CronStopOutcome.cancelled
            ? s.crnRunStopped
            : s.crnRunFinishedFirst,
      );
    }
    _watchedRuns.removeWhere(
      (id) => !_stops.containsKey(id) && listed(id)?.runInFlight != true,
    );
  }

  /// One read [cronLiveRunPollInterval] after the last one ended, while a
  /// watched run is live or a Stop is pending; never overlapping.
  void _armLivePoll() {
    _livePoll?.cancel();
    _livePoll = null;
    if (_watchedRuns.isEmpty && _stops.isEmpty) return;
    _livePoll = Timer(cronLiveRunPollInterval, () {
      _livePoll = null;
      if (_refreshAllowed) unawaited(_loadJobs(showLoader: false));
    });
  }

  /// A Stop sent for another profile or scope is no evidence about this
  /// listing: dropped, as Desktop drops a Stop left behind by a switch.
  void _forgetRuns() {
    _stops.clear();
    _watchedRuns.clear();
    _livePoll?.cancel();
    _livePoll = null;
  }

  /// Stops [job]'s live run (Desktop `useCronRunStop.stop`), then reads the
  /// list until that attempt has finished.
  Future<void> _stopRun(CronJob job) async {
    if (_mutationsDisabled) return _showMutationsDisabledNotice();
    if (_stops.containsKey(job.id)) return;
    final s = Strings.of(context);
    final feedback = AppFeedback.of(context);
    setState(() {
      _stops[job.id] = '';
      _watchedRuns.add(job.id);
    });
    try {
      final result = await _repository.cancelRun(job);
      if (!mounted) return;
      if (!result.cancelled) {
        setState(() => _stops.remove(job.id));
        feedback.notify(FeedbackKind.routine, s.crnNothingToStop);
      } else if (_stops.containsKey(job.id)) {
        _stops[job.id] = result.executionId;
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _stops.remove(job.id));
      _refreshIfMissing(error);
      feedback.notify(
        FeedbackKind.error,
        s.crnStopFailed(localizedApiError(s, error)),
      );
    }
    if (mounted) unawaited(_loadJobs(showLoader: false));
  }

  String get _profileOrDefault => _profile.isEmpty ? 'default' : _profile;

  /// This profile's key in [HomeFeedCache], the one Home reads it under.
  String get _feedScope => HomeFeedCache.scopeOf(
    widget.connection.id,
    Session.profileOwner(_profile),
  );

  bool get _mutationsDisabled =>
      widget.connection.readOnly || _profileScope == CronProfileScope.all;

  /// Explains why a mutation is blocked: a read-only instance, or only the
  /// aggregated "All profiles" view on an instance that is writable.
  void _showMutationsDisabledNotice() {
    if (widget.connection.readOnly) return showReadOnlyNotice(context);
    AppFeedback.of(context).notify(
      FeedbackKind.error,
      Strings.of(context).crnAllScopeReadOnly,
      warning: true,
      duration: const Duration(seconds: 3),
    );
  }

  void _selectProfileScope(Set<CronProfileScope> selection) {
    final scope = selection.firstOrNull;
    if (scope == null || scope == _profileScope) return;
    _forgetRuns();
    setState(() {
      _profileScope = scope;
      _legacyAllProfilesFallback = false;
    });
    unawaited(_loadJobs(showLoader: true));
  }

  void _openInitialJobIfAvailable(List<CronJob> jobs) {
    final requested = widget.initialJobId?.trim();
    if (_initialJobOpened || requested == null || requested.isEmpty) return;
    for (final job in jobs) {
      if (job.id != requested && job.name != requested) continue;
      _initialJobOpened = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _showJobDetail(job);
      });
      return;
    }
  }

  Future<void> _configureDependencies() async {
    final app = context.findAncestorStateOfType<HermesAppState>();
    if (app == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => InstanceEditScreen(
          connManager: app.connManager,
          initial: widget.connection,
        ),
      ),
    );
    if (mounted) await _loadJobs(showLoader: true);
  }

  void _replaceJob(CronJob updated) {
    if (updated.id.isEmpty) {
      unawaited(_loadJobs(showLoader: false));
      return;
    }
    final index = _jobs.indexWhere((job) => job.id == updated.id);
    setState(() {
      if (index < 0) {
        _jobs = [..._jobs, updated];
      } else {
        final copy = [..._jobs];
        copy[index] = updated;
        _jobs = copy;
      }
    });
  }

  Future<void> _pauseOrResume(CronJob job) async {
    if (_mutationsDisabled) return _showMutationsDisabledNotice();
    try {
      final updated = await _repository.pauseOrResume(job);
      if (!mounted) return;
      _replaceJob(updated);
      AppFeedback.of(context).notify(
        FeedbackKind.routine,
        job.isPaused
            ? Strings.of(context).crnJobResumed
            : Strings.of(context).crnJobPaused,
      );
    } catch (error) {
      _showFailure(error);
    }
  }

  /// A 404 in the owner profile means the list is stale: refresh it so the
  /// row stays only if the server still lists it.
  void _refreshIfMissing(Object error) {
    if (error is CronJobNotFoundException && mounted) {
      unawaited(_loadJobs(showLoader: false));
    }
  }

  Future<void> _trigger(CronJob job) async {
    if (_mutationsDisabled) return _showMutationsDisabledNotice();
    try {
      final updated = await _repository.trigger(job);
      if (!mounted) return;
      _replaceJob(updated);
      AppFeedback.of(
        context,
      ).notify(FeedbackKind.routine, Strings.of(context).crnJobTriggered);
    } on CronRunInProgress {
      // Started and still running: the list is read until it ends.
      if (!mounted) return;
      AppFeedback.of(
        context,
      ).notify(FeedbackKind.routine, Strings.of(context).crnJobTriggered);
      _watchedRuns.add(job.id);
      unawaited(_loadJobs(showLoader: false));
    } catch (error) {
      _showFailure(error);
    }
  }

  void _showFailure(Object error) {
    if (!mounted) return;
    _refreshIfMissing(error);
    final s = Strings.of(context);
    AppFeedback.of(
      context,
    ).notify(FeedbackKind.error, s.crnFailed(localizedApiError(s, error)));
  }

  Future<bool> _delete(CronJob job) async {
    if (_mutationsDisabled) {
      _showMutationsDisabledNotice();
      return false;
    }
    final s = Strings.of(context);
    final repository = _repository;
    final connection = widget.connection;
    final confirmed = await showHermesDialog<bool>(
      context: context,
      surfaceKey: const ValueKey('cron-delete-dialog'),
      title: s.crnDeleteTitle,
      message: s.crnDeleteConfirm(job.title),
      actions: [
        HermesDialogAction(
          label: s.commonCancel,
          value: false,
          style: HermesDialogActionStyle.cancel,
        ),
        HermesDialogAction(
          key: const ValueKey('cron-delete-confirm'),
          label: s.commonDelete,
          value: true,
          style: HermesDialogActionStyle.destructive,
        ),
      ],
    );
    if (confirmed != true || !mounted) return false;
    if (_mutationsDisabled ||
        !identical(repository, _repository) ||
        !identical(connection, widget.connection)) {
      _showMutationsDisabledNotice();
      return false;
    }

    try {
      // The profile that holds the job, never the screen's: the default
      // profile's list also shows other profiles' (bot) jobs.
      final owner = CronRepository.ownerProfileOf(job);
      final manager = context
          .findAncestorStateOfType<HermesAppState>()
          ?.connManager;
      if (manager != null) {
        await manager.deleteLinkedCronJob(
          widget.connection,
          job.id,
          profile: owner,
        );
      } else {
        await _client.deleteCronJob(job.id, profile: owner);
      }
      if (!mounted) return true;
      setState(() => _jobs = _jobs.where((row) => row.id != job.id).toList());
      AppFeedback.of(context).notify(
        FeedbackKind.routine,
        Strings.of(context).crnJobDeleted(job.title),
      );
      return true;
    } on CronDeleteRejectedException {
      if (mounted) {
        AppFeedback.of(context).notify(
          FeedbackKind.error,
          Strings.of(context).crnDeleteRejected,
          warning: true,
        );
      }
    } catch (error) {
      if (!mounted) return false;
      _refreshIfMissing(error);
      final strings = Strings.of(context);
      AppFeedback.of(context).notify(
        FeedbackKind.error,
        strings.crnDeleteFailed(localizedApiError(strings, error)),
      );
    }
    return false;
  }

  NotificationService? get _notifications =>
      context.findAncestorStateOfType<HermesAppState>()?.notifications;

  /// Create/edit is a full page (spec 080): a long form never lives in a
  /// floating card; its pickers are floating surfaces.
  Future<CronJob?> _showEditor({CronJob? job}) async {
    if (_mutationsDisabled) {
      _showMutationsDisabledNotice();
      return null;
    }
    final notif = _notifications;
    final repository = _repository;
    final connection = widget.connection;
    final revokedMessage = Strings.of(context).statusReadOnly;
    return Navigator.of(context).push<CronJob>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => _CronEditorPage(
          repository: repository,
          onSave: (result) {
            if (!mounted ||
                _mutationsDisabled ||
                !identical(repository, _repository) ||
                !identical(connection, widget.connection)) {
              throw StateError(revokedMessage);
            }
            return _applyEditorResult(result, job);
          },
          job: job,
          initialPolicy: job == null || notif == null
              ? CronNotifyPolicy.all
              : notif.muteStore.cronPolicy(
                  connId: widget.connection.id,
                  profile: job.profile.isNotEmpty ? job.profile : _profile,
                  jobId: job.id,
                ),
          notificationsAvailable: notif != null,
        ),
      ),
    );
  }

  /// The dock's contextual "+" opens the same editor page.
  Future<void> _showAnchoredEditor(GlobalKey anchorKey) async {
    await _showEditor();
  }

  Future<CronJob?> _applyEditorResult(
    _CronEditorResult? result,
    CronJob? job,
  ) async {
    if (result == null || !mounted) return null;
    if (_mutationsDisabled) {
      throw StateError(Strings.of(context).crnAllScopeReadOnly);
    }
    final CronJob updated;
    try {
      switch (result) {
        case _ManualCronResult(:final values):
          updated = job == null
              ? await _repository.create(
                  name: values.name,
                  prompt: values.prompt,
                  schedule: values.schedule,
                  deliver: values.deliver,
                  model: values.model,
                  provider: values.provider,
                  catchUp: values.catchUp ?? CronCatchUp.serverDefault,
                )
              : await _repository.update(
                  job,
                  name: values.name,
                  prompt: values.prompt,
                  schedule: values.schedule,
                  deliver: values.deliver,
                  model: values.model,
                  provider: values.provider,
                  catchUp: values.catchUp,
                );
        case _BlueprintCronResult(:final blueprint, :final values):
          updated = await _repository.instantiateBlueprint(blueprint, values);
      }
    } catch (error) {
      if (!mounted) return null;
      _refreshIfMissing(error);
      final strings = Strings.of(context);
      final message = job == null
          ? strings.crnAddFailed(localizedApiError(strings, error))
          : strings.crnUpdateFailed(localizedApiError(strings, error));
      AppFeedback.of(
        context,
      ).notify(FeedbackKind.error, message, warning: true);
      rethrow;
    }
    // The server accepted the mutation. From here on nothing may report a
    // failed save or keep the editor open: a second Save would POST again
    // and create the job twice. A failing local step is reported on its own.
    var policySaved = true;
    final jobId = updated.id.isNotEmpty ? updated.id : job?.id ?? '';
    final notif = _notifications;
    final CronPolicyWriter? writePolicy =
        widget.cronPolicyWriterOverride ?? notif?.muteStore.setCronPolicy;
    if (writePolicy != null && jobId.isNotEmpty) {
      try {
        await writePolicy(
          connId: widget.connection.id,
          profile: updated.profile.isNotEmpty ? updated.profile : _profile,
          jobId: jobId,
          policy: result.policy,
        );
      } catch (_) {
        policySaved = false;
      }
    }
    if (!mounted) return updated;
    _replaceJob(updated);
    final strings = Strings.of(context);
    AppFeedback.of(context).notify(
      FeedbackKind.routine,
      job == null ? strings.crnJobCreated : strings.crnJobUpdated,
    );
    if (!policySaved) {
      AppFeedback.of(context).notify(
        FeedbackKind.error,
        strings.crnNotifyPolicyNotSaved,
        warning: true,
      );
    }
    unawaited(_loadJobs(showLoader: false));
    return updated;
  }

  Future<void> _openRun(Session session) async {
    await openChatFromHome<void>(
      context,
      builder: (_) =>
          ChatScreen(connection: widget.connection, session: session),
    );
  }

  Future<void> _showJobDetail(CronJob job) async {
    // Reads (job, runs) go to the profile that holds the job; actions take
    // it from the job itself.
    final owner = job.targetProfile;
    final detailRepository = owner != null && owner != _profileOrDefault
        ? CronRepository(
            _client,
            profile: owner == 'default' ? '' : owner,
            botRoutines: widget.botRoutines,
          )
        : _repository;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => CronJobDetailPage(
          initialJob: job,
          repository: detailRepository,
          readOnly: _mutationsDisabled,
          eventStream: _eventStream,
          connectionId: widget.connection.id,
          profile: _profile,
          notifications: _notifications,
          onEdit: (current) => _showEditor(job: current),
          onDelete: _delete,
          onChanged: _replaceJob,
          onOpenRun: _openRun,
          profileInfo: _profileInfo,
          avatarCache: _avatarCache,
          onOpenNotificationSettings: () => Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => const NotificationSettingsScreen(),
            ),
          ),
        ),
      ),
    );
    if (mounted) unawaited(_loadJobs(showLoader: false));
  }

  Future<void> _showJobMenu(CronJob job, BuildContext anchor) async {
    final s = Strings.of(context);
    final stopping = _stops.containsKey(job.id);
    final action = await showHermesMenu<String>(
      context: context,
      originRect: hermesOriginOf(anchor),
      surfaceKey: ValueKey('cron-job-menu-surface-${job.id}'),
      actions: [
        // A live run offers Stop instead: the server refuses a second run
        // of a job that is running.
        if (job.runInFlight || stopping)
          HermesAction(
            key: ValueKey('cron-job-stop-${job.id}'),
            value: 'stop',
            icon: HIcons.stop_rounded,
            label: stopping ? s.crnStopping : s.crnStop,
          )
        else
          HermesAction(
            value: 'trigger',
            icon: HIcons.play_arrow_rounded,
            label: s.crnRunNow,
          ),
        HermesAction(
          value: 'edit',
          icon: HIcons.edit_outlined,
          label: s.commonEdit,
        ),
        HermesAction(
          value: 'toggle',
          icon: job.isPaused
              ? HIcons.play_circle_outline
              : HIcons.pause_circle_outline,
          label: job.isPaused ? s.crnResume : s.crnPause,
        ),
        HermesAction(
          value: 'delete',
          icon: HIcons.delete_outline_rounded,
          label: s.commonDelete,
          destructive: true,
        ),
      ],
    );
    switch (action) {
      case 'stop':
        await _stopRun(job);
      case 'trigger':
        await _trigger(job);
      case 'edit':
        await _showEditor(job: job);
      case 'toggle':
        await _pauseOrResume(job);
      case 'delete':
        await _delete(job);
    }
  }

  List<CronJob> get _visibleJobs {
    final query = _query.trim().toLowerCase();
    final rows = query.isEmpty
        ? [..._jobs]
        : _jobs.where((job) {
            final s = Strings.of(context);
            return [
              job.title,
              job.preview,
              cronScheduleLabel(s, job),
              job.scheduleExpression,
              cronDeliveryLabel(job.deliver, s, ownProfile: job.profile),
              job.profile,
              if (job.ownerBot != null)
                cronBotName(job.ownerBot!, info: _profileInfo(job.ownerBot!)),
            ].any((value) => value.toLowerCase().contains(query));
          }).toList();
    rows.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    return rows;
  }

  @override
  Widget build(BuildContext context) => EnclosingRoute(
    onRoute: (route) => _ownRoute = route,
    child: _buildScreen(context),
  );

  Widget _buildScreen(BuildContext context) {
    final s = Strings.of(context);
    return Scaffold(
      appBar: HermesAppBar(
        centerTitle: false,
        title: Text(s.crnTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (widget.connection.readOnly)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Center(
                child: HermesTag(
                  label: _capitalize(s.statusReadOnly),
                  tone: HermesStatusTone.warn,
                ),
              ),
            ),
          // This screen's own way to add a job lives up here, with the dock
          // on, off or hidden (the dock's "+" is a new chat).
          if (!_mutationsDisabled)
            IconButton(
              key: const ValueKey('cron-create'),
              icon: const Icon(HIcons.add_rounded),
              tooltip: s.crnAddNew,
              onPressed: _loading ? null : () => _showEditor(),
            ),
          IconButton(
            icon: const Icon(HIcons.refresh),
            tooltip: s.crnRetry,
            onPressed: _fetching ? null : () => _loadJobs(showLoader: false),
          ),
        ],
      ),
      body: _wrapWithDock(_buildBody),
    );
  }

  Widget _wrapWithDock(Widget Function(double) buildBody) {
    final connManager = widget.connManager;
    if (connManager == null) return buildBody(0);
    return GeneralDockShell(
      connection: widget.connection,
      connManager: connManager,
      onCreateAnchored: _showAnchoredEditor,
      currentDestination: DockItemId.cron,
      bodyBuilder: (_, bottomClearance) => buildBody(bottomClearance),
    );
  }

  Widget _scopeHeader() {
    final s = Strings.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: HermesSpace.x2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          HermesSegmentedControl<CronProfileScope>(
            key: const ValueKey('cron-profile-scope'),
            value: _profileScope,
            onChanged: (scope) => _selectProfileScope({scope}),
            segments: [
              HermesSegment(
                value: CronProfileScope.active,
                label: s.crnScopeThisProfile,
              ),
              HermesSegment(value: CronProfileScope.all, label: s.crnScopeAll),
            ],
          ),
          if (_profileScope == CronProfileScope.all) ...[
            const SizedBox(height: HermesSpace.x2),
            HermesInlineNotice(
              key: const ValueKey('cron-profile-all-readonly'),
              icon: HIcons.visibility_outlined,
              message: _capitalize(s.statusReadOnly),
            ),
          ],
          if (_legacyAllProfilesFallback)
            HermesInlineNotice(
              key: const ValueKey('cron-profile-all-legacy'),
              message: '${s.commonNotAvailable} · ${s.crnScopeThisProfile}',
            ),
        ],
      ),
    );
  }

  Widget _buildBody(double bottomClearance) {
    final s = Strings.of(context);
    if (_loading && _jobs.isEmpty) return const Center(child: TuiLoader());

    if (_error != null && _jobs.isEmpty) {
      final needsDashboard =
          _dependencyFailure == DashboardDependencyFailure.credentials;
      return Padding(
        padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + bottomClearance),
        child: FeatureDependencyNotice(
          noticeId:
              'cron-${needsDashboard ? 'dashboard' : 'load'}-${widget.connection.id}',
          kind: needsDashboard
              ? FeatureDependencyKind.dashboard
              : FeatureDependencyKind.gateway,
          title: needsDashboard
              ? s.dependencyDashboardTitle
              : s.dependencyLoadFailedTitle,
          message: needsDashboard
              ? s.dependencyDashboardBody
              : s.dependencyLoadFailedBody(_error!),
          primaryActionLabel: needsDashboard ? s.dependencyConfigure : null,
          onPrimaryAction: needsDashboard ? _configureDependencies : null,
          retryLabel: s.dependencyRetry,
          onRetry: () => _loadJobs(showLoader: true),
          dismissible: false,
        ),
      );
    }

    final jobs = _visibleJobs;
    final notif = _notifications;
    return RefreshIndicator(
      onRefresh: () => _loadJobs(showLoader: false),
      child: ListView(
        key: const ValueKey('cron-list'),
        clipBehavior: hermesUnderHeader,
        padding: EdgeInsets.fromLTRB(
          HermesSpace.pageH,
          HermesSpace.pageTop,
          HermesSpace.pageH,
          96 + MediaQuery.paddingOf(context).bottom + bottomClearance,
        ),
        children: [
          _scopeHeader(),
          // A refresh that failed after a read keeps the list and says so.
          if (_error != null && _jobs.isNotEmpty)
            HermesInlineNotice(
              key: const ValueKey('cron-stale'),
              message: s.projectsCenterStaleView(_error!),
            ),
          if (_jobs.isEmpty)
            HermesEmptyStateView(
              icon: HIcons.schedule_outlined,
              title: s.crnEmpty,
              body: s.crnCreateDescription,
              actionLabel: _mutationsDisabled ? null : s.crnAddJob,
              onAction: _mutationsDisabled ? null : () => _showEditor(),
            )
          else ...[
            TextField(
              key: const ValueKey('cron-search'),
              controller: _searchController,
              onChanged: (value) => setState(() => _query = value),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: s.crnSearch,
                prefixIcon: const Icon(HIcons.search, size: 20),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: s.slClearSearch,
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _query = '');
                        },
                        icon: const Icon(HIcons.close, size: 18),
                      ),
              ),
            ),
            const SizedBox(height: HermesSpace.x3),
            if (jobs.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 48),
                child: Text(
                  s.designNoMatches,
                  textAlign: TextAlign.center,
                  style: HermesType.support.copyWith(
                    color: Theme.of(context).hermes.textSecondary,
                  ),
                ),
              )
            else
              HermesListGroup(
                dividerIndent: HermesSpace.rowH,
                children: [
                  for (final job in jobs)
                    _CronJobRow(
                      key: ValueKey('cron-job-${job.id}'),
                      job: job,
                      readOnly: _mutationsDisabled,
                      notifies:
                          notif == null ||
                          notif.muteStore.cronPolicy(
                                connId: widget.connection.id,
                                profile: job.profile.isNotEmpty
                                    ? job.profile
                                    : _profile,
                                jobId: job.id,
                              ) !=
                              CronNotifyPolicy.off,
                      showProfile: _profileScope == CronProfileScope.all,
                      profileInfo: _profileInfo,
                      avatarCache: _avatarCache,
                      // A kept row carries only what it paints: it opens
                      // once the read confirms it.
                      onTap: () {
                        if (!_jobsFromKept) _showJobDetail(job);
                      },
                      onMenu: (anchor) {
                        if (!_jobsFromKept) _showJobMenu(job, anchor);
                      },
                    ),
                ],
              ),
          ],
        ],
      ),
    );
  }
}

String _capitalize(String v) =>
    v.isEmpty ? v : v[0].toUpperCase() + v.substring(1);

/// Editorial job row: title, inline status + schedule, one-line preview.
class _CronJobRow extends StatelessWidget {
  final CronJob job;
  final bool readOnly;
  final bool notifies;
  final bool showProfile;
  final AgentProfile? Function(String profile) profileInfo;
  final MissionProfileAvatarCache? avatarCache;
  final VoidCallback onTap;
  final ValueChanged<BuildContext> onMenu;

  const _CronJobRow({
    super.key,
    required this.job,
    required this.readOnly,
    required this.notifies,
    required this.showProfile,
    required this.profileInfo,
    required this.avatarCache,
    required this.onTap,
    required this.onMenu,
  });

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final status = cronStatusOf(s, job);
    // Status + human schedule only: the next run lives in the detail header,
    // which keeps every row within the three-line budget.
    final meta = cronScheduleLabel(s, job);
    final owner = job.ownerBot;
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 64),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(HermesSpace.rowH, 10, 2, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            job.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: HermesType.body.copyWith(
                              color: colors.textPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (!notifies) ...[
                          const SizedBox(width: 6),
                          Icon(
                            HIcons.notifications_off_outlined,
                            size: 15,
                            color: colors.textDisabled,
                            semanticLabel: s.crnNotifyFinish,
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    HermesStatusText(
                      label: status.label,
                      tone: status.tone,
                      meta: meta.isEmpty ? null : meta,
                      // The schedule is the row's point: wrap, never cut.
                      maxLines: 2,
                    ),
                    if (owner != null) ...[
                      const SizedBox(height: 3),
                      // Line 3: the owner bot's face + name, then the task.
                      CronOwnerLine(
                        key: ValueKey('cron-job-owner-${job.id}'),
                        profile: owner,
                        info: profileInfo(owner),
                        avatarCache: avatarCache,
                        faceSize: 16,
                        trailing: job.preview.isEmpty
                            ? null
                            : plainPreview(
                                Session.stripCronPreamble(job.preview),
                              ),
                      ),
                    ] else if (job.preview.isNotEmpty || showProfile) ...[
                      const SizedBox(height: 2),
                      Text(
                        [
                          if (showProfile && job.profile.isNotEmpty)
                            cronBotName(
                              job.profile,
                              info: profileInfo(job.profile),
                            ),
                          if (job.preview.isNotEmpty)
                            plainPreview(
                              Session.stripCronPreamble(job.preview),
                            ),
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: HermesType.support.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (!readOnly)
                Builder(
                  builder: (anchor) => IconButton(
                    key: ValueKey('cron-job-menu-${job.id}'),
                    tooltip: s.crnMore,
                    icon: Icon(
                      HIcons.more_vert_rounded,
                      color: colors.textSecondary,
                    ),
                    onPressed: () => onMenu(anchor),
                  ),
                )
              else
                Padding(
                  padding: const EdgeInsets.only(top: 12, right: 10),
                  child: Icon(
                    HIcons.chevron_right_rounded,
                    size: 18,
                    color: colors.textDisabled,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

sealed class _CronEditorResult {
  final CronNotifyPolicy policy;
  const _CronEditorResult(this.policy);
}

class _ManualCronResult extends _CronEditorResult {
  final _CronEditorValues values;
  const _ManualCronResult(this.values, super.policy);
}

class _BlueprintCronResult extends _CronEditorResult {
  final AutomationBlueprint blueprint;
  final Map<String, String> values;
  const _BlueprintCronResult(this.blueprint, this.values, super.policy);
}

class _CronEditorValues {
  final String name;
  final String prompt;
  final String schedule;
  final String deliver;
  final String model;
  final String provider;

  /// Null when the user left the missed-run choice as it was.
  final CronCatchUp? catchUp;

  const _CronEditorValues({
    required this.name,
    required this.prompt,
    required this.schedule,
    required this.deliver,
    required this.model,
    required this.provider,
    this.catchUp,
  });
}

/// Create/edit page (spec 080): text fields, select rows opening floating
/// pickers, the schedule builder for "When", and the notification toggles.
class _CronEditorPage extends StatefulWidget {
  final CronRepository repository;
  final CronJob? job;
  final Future<CronJob?> Function(_CronEditorResult) onSave;
  final CronNotifyPolicy initialPolicy;
  final bool notificationsAvailable;

  const _CronEditorPage({
    required this.repository,
    required this.onSave,
    required this.initialPolicy,
    required this.notificationsAvailable,
    this.job,
  });

  @override
  State<_CronEditorPage> createState() => _CronEditorPageState();
}

/// Error text for the Cron editor. Always localized: the server's response
/// body is never shown, whatever its HTTP status or field (`detail`,
/// `message`, `error`, HTML). A rejection body is untrusted text and can
/// carry paths, tracebacks or other server internals; there is no structured
/// error-code contract for Cron to translate instead.
String cronEditorErrorText(Strings strings, Object error) =>
    localizedApiError(strings, error);

class _CronEditorPageState extends State<_CronEditorPage> {
  static const _defaultModel = HermesModelChoice.defaultModel();

  late final TextEditingController _nameController;
  late final TextEditingController _promptController;
  CronEditorResources? _resources;
  AutomationBlueprint? _blueprint;
  Map<String, String> _blueprintValues = {};
  bool _loadingResources = true;
  bool _saving = false;
  late String _schedule;
  late String _deliver;
  late HermesModelChoice _model;
  late CronCatchUp _catchUp;
  late CronNotifyPolicy _policy;
  String? _error;
  late final String _initialName;
  late final String _initialPrompt;
  late final String _initialSchedule;
  late final String _initialDeliver;
  late final HermesModelChoice _initialModel;
  late final CronCatchUp _initialCatchUp;

  bool get _editing => widget.job != null;
  bool get _scriptOnly => widget.job?.isScriptOnly == true;

  /// Save is offered only when the form can actually be saved.
  bool get _canSubmit {
    if (_loadingResources || _saving) return false;
    final blueprint = _blueprint;
    if (blueprint != null) {
      return blueprint.fields.every(
        (field) =>
            field.optional ||
            (_blueprintValues[field.name] ?? '').trim().isNotEmpty,
      );
    }
    return _schedule.trim().isNotEmpty &&
        (_scriptOnly || _promptController.text.trim().isNotEmpty);
  }

  bool get _dirty =>
      _blueprint != null ||
      _nameController.text.trim() != _initialName.trim() ||
      _promptController.text.trim() != _initialPrompt.trim() ||
      _schedule != _initialSchedule ||
      _deliver != _initialDeliver ||
      _model != _initialModel ||
      _catchUp != _initialCatchUp ||
      _policy != widget.initialPolicy;

  void _onTextChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    final job = widget.job;
    // The technical `[bot:<name>]` owner prefix is kept out of the field and
    // restored on save.
    _nameController = TextEditingController(
      text: job == null ? '' : CronJob.displayName(job.name),
    );
    _promptController = TextEditingController(text: job?.prompt ?? '');
    _schedule = job?.scheduleExpression.isNotEmpty == true
        ? job!.scheduleExpression
        : '0 9 * * *';
    _deliver = job?.deliver.isNotEmpty == true
        ? job!.deliver
        : widget.repository.botRoutines
        ? 'bot-chat'
        : 'local';
    _model = job?.model.isNotEmpty == true
        ? HermesModelChoice(job!.provider, job.model)
        : _defaultModel;
    _catchUp = job?.catchUp ?? CronCatchUp.serverDefault;
    _initialCatchUp = _catchUp;
    _policy = widget.initialPolicy;
    _initialName = _nameController.text;
    _initialPrompt = _promptController.text;
    _initialSchedule = _schedule;
    _initialDeliver = _deliver;
    _initialModel = _model;
    _nameController.addListener(_onTextChanged);
    _promptController.addListener(_onTextChanged);
    unawaited(_loadResources());
  }

  Future<void> _loadResources() async {
    try {
      final resources = await widget.repository.editorResources();
      if (!mounted) return;
      setState(() {
        _resources = resources;
        _loadingResources = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _resources = const CronEditorResources(
          deliveryTargets: [CronDeliveryTarget.local],
          modelProviders: [],
          blueprints: [],
        );
        _loadingResources = false;
        _error = localizedApiError(Strings.of(context), error);
      });
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _promptController.dispose();
    super.dispose();
  }

  List<CronDeliveryTarget> get _targets {
    final targets = [...?_resources?.deliveryTargets];
    if (!targets.any((target) => target.id == _deliver)) {
      targets.add(
        CronDeliveryTarget(id: _deliver, name: _deliver, homeTargetSet: true),
      );
    }
    return targets;
  }

  Future<void> _pickTemplate(BuildContext anchor) async {
    final s = Strings.of(context);
    const custom = '__custom__';
    final picked = await showHermesOptions<String>(
      context: context,
      surfaceKey: const ValueKey('cron-template-surface'),
      originRect: hermesOriginOf(anchor),
      title: s.crnStartFrom,
      selected: _blueprint?.key ?? custom,
      options: [
        HermesOption(value: custom, label: s.crnCustomSetup),
        for (final item in _resources!.blueprints)
          HermesOption(
            value: item.key,
            label: item.title,
            subtitle: item.description,
          ),
      ],
    );
    if (picked == null || !mounted) return;
    setState(() {
      _error = null;
      if (picked == custom) {
        _blueprint = null;
        _blueprintValues = {};
      } else {
        _blueprint = _resources!.blueprints.firstWhere((b) => b.key == picked);
        _blueprintValues = _blueprint!.initialValues();
      }
    });
  }

  Future<void> _pickSchedule() async {
    final cron = await showHermesScheduleBuilder(
      context,
      initialCron: _schedule,
    );
    if (cron != null && mounted) {
      setState(() {
        _schedule = cron;
        _error = null;
      });
    }
  }

  Future<String?> _pickDelivery(BuildContext anchor, String current) {
    final s = Strings.of(context);
    return showHermesOptions<String>(
      context: context,
      surfaceKey: const ValueKey('cron-delivery-surface'),
      originRect: hermesOriginOf(anchor),
      title: s.crnDeliveryLabel,
      selected: current,
      options: [
        for (final target in _targets)
          HermesOption(
            key: ValueKey('cron-delivery-${target.id}'),
            value: target.id,
            label: _deliveryTargetLabel(target, s),
          ),
      ],
    );
  }

  Future<void> _pickModel(BuildContext anchor) async {
    final s = Strings.of(context);
    final groups = [
      for (final provider
          in _resources?.modelProviders ?? const <ModelProvider>[])
        if (provider.models.isNotEmpty)
          HermesModelGroup(
            slug: provider.slug,
            name: provider.name,
            models: provider.models,
          ),
    ];
    final picked = await showHermesModelPicker(
      context: context,
      surfaceKey: const ValueKey('cron-model-picker'),
      keyPrefix: 'cron-model',
      originRect: hermesOriginOf(anchor),
      title: s.crnModelLabel,
      defaultLabel: s.crnModelDefault,
      current: _model,
      groups: groups,
    );
    if (picked != null && mounted) setState(() => _model = picked);
  }

  String _ownedName(String name) {
    final owner = widget.job?.ownerBot;
    if (owner == null || name.isEmpty) return name;
    return '[bot:$owner] $name';
  }

  Future<void> _submit() async {
    if (_saving) return;
    final s = Strings.of(context);
    if (_blueprint != null) {
      for (final field in _blueprint!.fields) {
        if (!field.optional &&
            (_blueprintValues[field.name] ?? '').trim().isEmpty) {
          setState(() => _error = s.crnFieldRequired);
          return;
        }
      }
      await _save(
        _BlueprintCronResult(_blueprint!, Map.of(_blueprintValues), _policy),
      );
      return;
    }
    final prompt = _promptController.text.trim();
    final schedule = _schedule.trim();
    if (schedule.isEmpty) {
      setState(() => _error = s.crnScheduleRequired);
      return;
    }
    if (prompt.isEmpty && !_scriptOnly) {
      setState(() => _error = s.crnPromptRequired);
      return;
    }
    await _save(
      _ManualCronResult(
        _CronEditorValues(
          name: _ownedName(_nameController.text.trim()),
          prompt: prompt,
          schedule: schedule,
          deliver: _deliver,
          model: _model.isDefault ? '' : _model.model,
          provider: _model.isDefault ? '' : _model.provider,
          catchUp: _catchUp == _initialCatchUp ? null : _catchUp,
        ),
        _policy,
      ),
    );
  }

  String _catchUpLabel(Strings s, CronCatchUp choice) => switch (choice) {
    CronCatchUp.serverDefault => s.crnCatchUpDefault,
    CronCatchUp.run => s.crnCatchUpRun,
    CronCatchUp.skip => s.crnCatchUpSkip,
  };

  /// Desktop `CatchUpField` (apps/desktop/src/app/cron/catch-up-field.tsx).
  Future<void> _pickCatchUp(BuildContext anchor) async {
    final s = Strings.of(context);
    final picked = await showHermesOptions<CronCatchUp>(
      context: context,
      surfaceKey: const ValueKey('cron-catch-up-surface'),
      originRect: hermesOriginOf(anchor),
      title: s.crnCatchUpLabel,
      selected: _catchUp,
      options: [
        for (final choice in CronCatchUp.values)
          HermesOption(
            key: ValueKey('cron-catch-up-${choice.name}'),
            value: choice,
            label: _catchUpLabel(s, choice),
          ),
      ],
    );
    if (picked != null && mounted) setState(() => _catchUp = picked);
  }

  Future<void> _save(_CronEditorResult result) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final updated = await widget.onSave(result);
      if (!mounted) return;
      if (updated != null) Navigator.pop(context, updated);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = cronEditorErrorText(Strings.of(context), error),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    return HermesFormPage(
      title: _editing ? s.crnEditJob : s.crnAddJob,
      submitLabel: _blueprint != null
          ? s.crnBlueprintCreate
          : (_editing ? s.commonSave : s.crnAdd),
      submitKey: const ValueKey('cron-editor-submit'),
      bodyKey: const ValueKey('cron-editor'),
      onSubmit: _canSubmit ? _submit : null,
      dirty: _dirty,
      children: _loadingResources
          ? const [
              Padding(
                padding: EdgeInsets.only(top: 120),
                child: Center(child: TuiLoader()),
              ),
            ]
          : [
              if (!_editing &&
                  (_resources?.blueprints.isNotEmpty ?? false)) ...[
                HermesListGroup(
                  children: [
                    Builder(
                      builder: (anchor) => HermesSelectRow(
                        key: const ValueKey('cron-template-row'),
                        icon: HIcons.auto_awesome_outlined,
                        title: s.crnStartFrom,
                        value: _blueprint?.title ?? s.crnCustomSetup,
                        subtitle: _blueprint?.description,
                        onTap: () => _pickTemplate(anchor),
                      ),
                    ),
                  ],
                ),
              ],
              if (_blueprint != null)
                ..._buildBlueprintFields()
              else
                ..._buildManualFields(),
              HermesSectionHeader(s.crnNotifications),
              HermesListGroup(
                dividerIndent: HermesSpace.rowH,
                children: [
                  HermesToggleRow(
                    switchKey: const ValueKey('cron-editor-notify'),
                    title: s.crnNotifyFinish,
                    value: _policy != CronNotifyPolicy.off,
                    onChanged: widget.notificationsAvailable
                        ? (v) => setState(
                            () => _policy = v
                                ? CronNotifyPolicy.all
                                : CronNotifyPolicy.off,
                          )
                        : null,
                  ),
                  HermesToggleRow(
                    switchKey: const ValueKey('cron-editor-notify-fail'),
                    title: s.crnNotifyFailOnly,
                    value: _policy == CronNotifyPolicy.failuresOnly,
                    onChanged:
                        widget.notificationsAvailable &&
                            _policy != CronNotifyPolicy.off
                        ? (v) => setState(
                            () => _policy = v
                                ? CronNotifyPolicy.failuresOnly
                                : CronNotifyPolicy.all,
                          )
                        : null,
                  ),
                ],
              ),
              if (_error != null) ...[
                const SizedBox(height: HermesSpace.x3),
                HermesInlineNotice(
                  key: const ValueKey('cron-editor-error'),
                  icon: HIcons.error_outline_rounded,
                  tone: HermesStatusTone.error,
                  message: _error!,
                ),
              ],
            ],
    );
  }

  List<Widget> _buildManualFields() {
    final s = Strings.of(context);
    final schedule = HermesSchedule.parse(_schedule);
    final next = schedule.nextRun(DateTime.now());
    final hasModels = (_resources?.modelProviders ?? const <ModelProvider>[])
        .any((p) => p.models.isNotEmpty);
    return [
      const SizedBox(height: HermesSpace.x3),
      HermesField(
        key: const ValueKey('cron-name-field'),
        controller: _nameController,
        label: s.crnFieldName,
        hint: s.crnFieldNameHint,
      ),
      const SizedBox(height: 14),
      if (_scriptOnly) ...[
        HermesInlineNotice(message: s.crnScriptOnlyHint),
        const SizedBox(height: 10),
      ],
      HermesField(
        key: const ValueKey('cron-prompt-field'),
        controller: _promptController,
        label: s.crnPromptLabel,
        hint: s.crnFieldPromptHint,
        keyboardType: TextInputType.multiline,
        // Grows with the text; the page scrolls, never a small inner box.
        minLines: 6,
        maxLines: null,
      ),
      HermesSectionHeader(s.crnWhen),
      HermesListGroup(
        children: [
          HermesListRow(
            key: const ValueKey('cron-schedule-row'),
            icon: HIcons.schedule_rounded,
            title: schedule.describe(s),
            subtitle: next == null
                ? null
                : s.schNextRun(hermesFormatNextRun(s, next)),
            onTap: _pickSchedule,
          ),
        ],
      ),
      if (next != null)
        _CronNextRuns(schedule: _schedule, from: DateTime.now()),
      HermesSectionHeader(s.crnDetails),
      HermesListGroup(
        children: [
          Builder(
            builder: (anchor) => HermesSelectRow(
              key: const ValueKey('cron-delivery-row'),
              icon: HIcons.send_outlined,
              title: s.crnDeliveryLabel,
              value: _deliveryTargetLabel(
                _targets.firstWhere((t) => t.id == _deliver),
                s,
              ),
              onTap: () async {
                final picked = await _pickDelivery(anchor, _deliver);
                if (picked != null && mounted) {
                  setState(() => _deliver = picked);
                }
              },
            ),
          ),
          if (!_scriptOnly)
            Builder(
              builder: (anchor) => HermesSelectRow(
                key: const ValueKey('cron-model-row'),
                icon: HIcons.memory_rounded,
                title: s.crnModelLabel,
                value: _model.isDefault ? s.crnModelDefault : _model.model,
                subtitle: hasModels ? null : s.crnModelUnavailable,
                onTap: () => _pickModel(anchor),
              ),
            ),
          Builder(
            builder: (anchor) => HermesSelectRow(
              key: const ValueKey('cron-catch-up-row'),
              icon: HIcons.history_rounded,
              title: s.crnCatchUpLabel,
              value: _catchUpLabel(s, _catchUp),
              subtitle: s.crnCatchUpHint,
              onTap: () => _pickCatchUp(anchor),
            ),
          ),
        ],
      ),
    ];
  }

  List<Widget> _buildBlueprintFields() {
    final s = Strings.of(context);
    final rows = <Widget>[];
    final texts = <Widget>[];
    for (final field in _blueprint!.fields) {
      final value = _blueprintValues[field.name] ?? '';
      if (field.name == 'deliver') {
        rows.add(
          Builder(
            builder: (anchor) => HermesSelectRow(
              key: ValueKey('${_blueprint!.key}-${field.name}'),
              title: field.label,
              subtitle: field.help.isEmpty ? null : field.help,
              value: _deliveryTargetLabel(
                _targets.firstWhere(
                  (t) => t.id == value,
                  orElse: () => CronDeliveryTarget.local,
                ),
                s,
              ),
              onTap: () async {
                final picked = await _pickDelivery(anchor, value);
                if (picked != null && mounted) {
                  setState(() => _blueprintValues[field.name] = picked);
                }
              },
            ),
          ),
        );
      } else if (field.type == AutomationBlueprintFieldType.time) {
        rows.add(
          HermesSelectRow(
            key: ValueKey('${_blueprint!.key}-${field.name}'),
            icon: HIcons.schedule_rounded,
            title: field.label,
            subtitle: field.help.isEmpty ? null : field.help,
            value: value.isEmpty ? '09:00' : value,
            onTap: () async {
              final parts = (value.isEmpty ? '09:00' : value).split(':');
              final initial = TimeOfDay(
                hour: int.tryParse(parts.first) ?? 9,
                minute: parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0,
              );
              final picked = await showHermesTimePicker(context, initial);
              if (picked != null && mounted) {
                setState(
                  () => _blueprintValues[field.name] =
                      HermesSchedule.formatTime24(picked.hour, picked.minute),
                );
              }
            },
          ),
        );
      } else if (field.type == AutomationBlueprintFieldType.enumValue ||
          field.type == AutomationBlueprintFieldType.weekdays) {
        final options = [...field.options];
        if (value.isNotEmpty && !options.contains(value)) {
          options.insert(0, value);
        }
        rows.add(
          Builder(
            builder: (anchor) => HermesSelectRow(
              key: ValueKey('${_blueprint!.key}-${field.name}'),
              title: field.label,
              subtitle: field.help.isEmpty ? null : field.help,
              value: value,
              onTap: () async {
                final picked = await showHermesOptions<String>(
                  context: context,
                  originRect: hermesOriginOf(anchor),
                  title: field.label,
                  selected: value,
                  options: [
                    for (final option in options)
                      HermesOption(value: option, label: option),
                  ],
                );
                if (picked != null && mounted) {
                  setState(() => _blueprintValues[field.name] = picked);
                }
              },
            ),
          ),
        );
      } else {
        texts.add(
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: TextFormField(
              key: ValueKey('${_blueprint!.key}-${field.name}'),
              initialValue: value,
              decoration: InputDecoration(
                labelText: field.label,
                hintText: field.help.isEmpty ? null : field.help,
              ),
              onChanged: (next) =>
                  setState(() => _blueprintValues[field.name] = next),
            ),
          ),
        );
      }
    }
    return [
      ...texts,
      if (rows.isNotEmpty) ...[
        HermesSectionHeader(s.crnDetails),
        HermesListGroup(dividerIndent: HermesSpace.rowH, children: rows),
      ],
    ];
  }
}

/// The next [count] runs of [schedule] after [from], strictly increasing;
/// fewer when the schedule has no further runs (or none is computable).
List<DateTime> cronUpcomingRuns(
  String schedule,
  DateTime from, {
  int count = 3,
}) {
  final runs = <DateTime>[];
  var cursor = from;
  while (runs.length < count) {
    final next = hermesScheduleNextRun(schedule, cursor);
    if (next == null || !next.isAfter(cursor)) break;
    runs.add(next);
    cursor = next;
  }
  return runs;
}

/// Preview under the schedule: the next three runs with weekday and date, so
/// the human summary above can be checked against real times.
class _CronNextRuns extends StatelessWidget {
  final String schedule;
  final DateTime from;

  const _CronNextRuns({required this.schedule, required this.from});

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final runs = cronUpcomingRuns(schedule, from);
    if (runs.isEmpty) return const SizedBox.shrink();
    final style = TextStyle(
      color: colors.textSecondary,
      fontSize: 12.5,
      height: 1.45,
    );
    return Padding(
      key: const ValueKey('cron-next-runs'),
      padding: const EdgeInsets.fromLTRB(6, 10, 6, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            s.fp1215NextRuns,
            style: style.copyWith(fontWeight: FontWeight.w600),
          ),
          for (final (index, run) in runs.indexed)
            Text(
              '${HermesSchedule.weekdayAbbr(s, run.weekday)} ${run.day}/'
              '${run.month} · ${HermesSchedule.formatTime24(run.hour, run.minute)}',
              key: ValueKey('cron-next-run-$index'),
              style: style,
            ),
        ],
      ),
    );
  }
}

String _deliveryTargetLabel(CronDeliveryTarget target, Strings s) {
  final base = target.id == 'local'
      ? s.crnDeliveryLocal
      : target.id.startsWith('bot-chat') || target.id == target.name
      ? cronDeliveryLabel(target.id, s)
      : target.name;
  return target.id != 'local' && !target.homeTargetSet
      ? '$base — ${s.crnDeliveryNeedsHome}'
      : base;
}

extension<T> on Iterable<T> {
  T? get firstOrNull {
    final iterator = this.iterator;
    return iterator.moveNext() ? iterator.current : null;
  }
}
