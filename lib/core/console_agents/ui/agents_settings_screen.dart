// Settings › Agents (1.5.0, «agents like T3»): the one place where the
// server's coding agents are switched on and configured, without a terminal.
//
// - One button for the plugin, by its state, read on opening: no plugin on
//   the Dashboard, «Activate» (installs and enables it,
//   [ConsoleAgentsInstaller], after a confirmation that names the source);
//   installed and current, only its state; installed with a newer version
//   ([consoleAgentsPluginOffer]), «Update», confirmed too. The source and its
//   commit are behind «Advanced», empty unless the build gave them.
// - A plugin of one's own (personal mode), one from before that mode or one
//   the app does not understand can be updated here; the new version loads
//   when the Dashboard restarts, which the app says and cannot do.
// - Every agent that cannot start a thread says what to do next. The states
//   are asked again on opening, on coming back to the app, every minute and
//   with «Check again» (`agents.list {"refresh": true}`).
// - Personal mode (`mode: "personal"`): every agent with its state and a
//   switch, what agents may do without asking (choosing «everything» asks to
//   confirm), the folder a new thread starts in, and how to sign an agent in.
// - Service mode (a shared server): the agents' state only, and the setup
//   steps of the system service. This is the only place, with a thread's
//   «signed out» notice, that shows them.
//
// Commands (`login`, `install`) are shown to be run on the server; the app
// never runs them.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../design/hicons.dart';
import '../../design/modal.dart';
import '../../design/tokens.dart' show HermesSpace, HermesType;
import '../../../l10n/app_localizations.dart';
import '../../models/connection.dart';
import '../../theme/app_theme.dart';
import '../../widgets/console_loader.dart';
import '../../widgets/hermes_app_bar.dart';
import '../../widgets/hermes_premium_ui.dart';
import '../../widgets/hermes_ui.dart';
import '../../widgets/ssh_gateway_unavailable_page.dart';
import '../console_agents_bridge.dart';
import '../console_agents_bridge_contract.dart';
import '../console_agents_client.dart';
import '../console_agents_directory.dart';
import '../console_agents_errors.dart';
import '../console_agents_hub.dart';
import '../console_agents_install.dart';
import '../console_agents_models.dart';
import 'agent_command_box.dart';
import 'agent_picker_sheet.dart';
import 'agents_texts.dart';
import 'agents_wall.dart';
import 'console_agents_entry.dart';
import 'remote_access_setup_screen.dart';

/// A group or a panel paints its body: a row's ink needs its own Material.
Widget _inked(Widget child) =>
    Material(type: MaterialType.transparency, child: child);

/// Opens Settings › Agents for [connection].
Future<void> openAgentsSettings(
  BuildContext context,
  SavedConnection connection, {
  ConsoleAgentsHub? hub,
  ConsoleAgentsInstaller? installer,
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => AgentsSettingsScreen(
      connection: connection,
      hub: hub,
      installer: installer,
    ),
  ),
);

class AgentsSettingsScreen extends StatelessWidget {
  const AgentsSettingsScreen({
    required this.connection,
    this.hub,
    this.installer,
    this.pluginBuild,
    this.pluginBuildVersion,
    super.key,
  });

  final SavedConnection connection;
  final ConsoleAgentsHub? hub;
  final ConsoleAgentsInstaller? installer;

  /// The build's plugin source and its version; null for the
  /// `--dart-define` values (tests give their own).
  final ConsoleAgentsPluginSource? pluginBuild;
  final String? pluginBuildVersion;

  @override
  Widget build(BuildContext context) {
    final t = AgentsTexts.of(context);
    // Gateway SSH has no agents.
    if (connection.sshGateway) {
      return SshGatewayUnavailablePage(title: t.s.agtTitle);
    }
    return ConsoleAgentsLeaseHost(
      connection: connection,
      hub: hub,
      builder: (context, lease) => lease == null
          ? Scaffold(
              appBar: HermesAppBar(title: Text(t.s.agtTitle)),
              body: _Message(
                key: const ValueKey('agents-settings-no-endpoint'),
                text: t.failure(ConsoleAgentsFailureKind.badEndpoint),
              ),
            )
          : _AgentsSettingsBody(
              key: ObjectKey(lease),
              connection: connection,
              lease: lease,
              hub: hub ?? ConsoleAgentsHub.instance,
              installer: installer ?? ConsoleAgentsInstaller(),
              build: pluginBuild ?? ConsoleAgentsPluginSource.build(),
              buildVersion:
                  pluginBuildVersion ?? ConsoleAgentsPluginSource.buildVersion,
            ),
    );
  }
}

class _AgentsSettingsBody extends StatefulWidget {
  const _AgentsSettingsBody({
    required this.connection,
    required this.lease,
    required this.hub,
    required this.installer,
    required this.build,
    required this.buildVersion,
    super.key,
  });

  final SavedConnection connection;
  final ConsoleAgentsLease lease;
  final ConsoleAgentsHub hub;
  final ConsoleAgentsInstaller installer;
  final ConsoleAgentsPluginSource build;
  final String buildVersion;

  @override
  State<_AgentsSettingsBody> createState() => _AgentsSettingsBodyState();
}

class _AgentsSettingsBodyState extends State<_AgentsSettingsBody> {
  /// How often the states are read again while the screen is open.
  static const Duration _every = Duration(minutes: 1);

  ConsoleAgentsDetection? _detection;
  List<ConsoleAgent>? _agents;
  ConsoleAgentsSettings? _settings;
  Object? _error;
  bool _loading = true;
  int _token = 0;

  /// A write in flight: its control is disabled meanwhile.
  String? _busy;

  /// Counts the changes made from here: a read that started before one is
  /// older than what is shown.
  int _edits = 0;

  /// «Check again» in flight.
  bool _checking = false;
  Timer? _timer;
  late final AppLifecycleListener _lifecycle;

  // Activation and update.
  ConsoleAgentsPluginSourceStore? _store;
  final TextEditingController _source = TextEditingController();
  final TextEditingController _ref = TextEditingController();

  /// «Advanced» (the source and its commit); null until the person opens or
  /// closes it.
  bool? _advanced;

  /// No valid source when the screen opened: «Advanced» starts open where
  /// one is needed.
  bool _sourceMissing = false;

  /// The commit last installed from this phone on this connection.
  String? _installedFromHere;
  bool _activating = false;
  ConsoleAgentsActivation? _activation;

  /// The install in flight, or the last one, replaced an installed plugin.
  bool _updating = false;

  /// What was detected when the last install started: what it says about a
  /// restart is only about that install once it is replaced.
  ConsoleAgentsDetection? _beforeInstall;

  ConsoleAgentsClient get _client => widget.lease.client;
  bool get _readOnly => widget.connection.readOnly;

  /// A server that is not known to be the personal one is a shared one: its
  /// switches live on the server.
  bool get _personal =>
      _detection?.route == ConsoleAgentsRoute.bridge &&
      _detection?.bridge?.mode == ConsoleAgentsMode.personal &&
      _settings != null;

  @override
  void initState() {
    super.initState();
    _load();
    _readSource();
    _timer = Timer.periodic(_every, (_) => unawaited(_refreshAgents()));
    // Back from signing an agent in on the server, perhaps.
    _lifecycle = AppLifecycleListener(
      onResume: () => unawaited(_refreshAgents(refresh: true)),
    );
  }

  Future<void> _readSource() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    final store = ConsoleAgentsPluginSourceStore(
      prefs,
      widget.connection.id,
      givenBuild: widget.build,
    );
    final source = store.read();
    setState(() {
      _store = store;
      _source.text = source.identifier;
      _ref.text = source.ref;
      _sourceMissing = !source.valid;
      _installedFromHere = store.installedRef();
    });
  }

  /// The mode an agent's notes speak of: a work thread's when the server
  /// says it (plugin 1.2.1), else the one mode there is.
  AgentPermissions? get _agentMode =>
      _settings?.threadPermissions ?? _settings?.permissions;

  static String _modeLabel(Strings s, AgentPermissions mode) => switch (mode) {
    AgentPermissions.ask => s.agtPermAsk,
    AgentPermissions.edits => s.agtPermEdits,
    AgentPermissions.full => s.agtPermFull,
  };

  /// Bumped on every change of this screen: an agent's detail, open over
  /// it, follows its switch and its state (R1).
  final ValueNotifier<int> _revision = ValueNotifier(0);

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _revision.value++;
  }

  /// R1: an agent's switch, notes and commands, in a detail opened from
  /// its logo on the wall (v22a-hoja-gemini.png), never in the list.
  Future<void> _openAgent(ConsoleAgent agent) {
    final t = AgentsTexts.of(context);
    return showHermesSurface<void>(
      context: context,
      surfaceKey: ValueKey('agents-detail-${agent.id}'),
      builder: (context) => ValueListenableBuilder<int>(
        valueListenable: _revision,
        builder: (context, _, _) {
          final now =
              (_agents ?? const <ConsoleAgent>[])
                  .where((a) => a.id == agent.id)
                  .firstOrNull ??
              agent;
          final personal = _personal;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AgentDetailHeader(agent: now, state: t.agentState(now)),
              Flexible(
                child: SingleChildScrollView(
                  child: _AgentCard(
                    agent: now,
                    personal: personal,
                    permissions: _agentMode,
                    onEnabled:
                        personal &&
                            !_readOnly &&
                            _busy == null &&
                            (now.detected || now.enabled)
                        ? (value) => _setEnabled(now, value)
                        : null,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  void dispose() {
    _revision.dispose();
    _timer?.cancel();
    _lifecycle.dispose();
    _source.dispose();
    _ref.dispose();
    super.dispose();
  }

  Future<void> _load({bool force = false}) async {
    final token = ++_token;
    setState(() {
      _loading = true;
      _error = null;
    });
    ConsoleAgentsDetection? detected;
    try {
      final detection = await widget.lease.detect(force: force);
      if (!mounted || token != _token) return;
      detected = detection;
      if (!detection.available) {
        setState(() {
          _detection = detection;
          _agents = null;
          _settings = null;
          _loading = false;
        });
        return;
      }
      final status = _client.status.value;
      if (status.state == ConsoleAgentsConnectionState.failed) {
        _client.reconnect();
      } else {
        _client.start();
      }
      final agents = await _client.listAgents(refresh: true);
      ConsoleAgentsSettings? settings;
      if (detection.bridge?.mode == ConsoleAgentsMode.personal &&
          detection.route == ConsoleAgentsRoute.bridge) {
        try {
          settings = await _client.getSettings();
        } on ConsoleAgentsRpcException catch (error) {
          // -32601: this server has no settings (a shared one).
          if (error.code != -32601) rethrow;
        }
      }
      if (!mounted || token != _token) return;
      setState(() {
        _detection = detection;
        _agents = agents;
        _settings = settings;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted || token != _token) return;
      setState(() {
        _detection = detected ?? _detection;
        _error = error;
        _loading = false;
      });
    }
  }

  /// Reads the agents again without covering the screen; a failure keeps
  /// what is shown.
  Future<void> _refreshAgents({bool refresh = false}) async {
    if (!mounted || _detection?.available != true || _agents == null) return;
    if (_loading || _busy != null || _activating) return;
    final token = _token;
    final edits = _edits;
    try {
      final agents = await _client.listAgents(refresh: refresh);
      if (!mounted || token != _token || edits != _edits) return;
      ConsoleAgentsDirectory.instance?.forget(widget.connection);
      setState(() => _agents = agents);
    } on Object {
      // Nobody asked: the next one, or «Check again», says what is wrong.
    }
  }

  /// «Check again»: the Dashboard is asked about the plugin too (it may
  /// have been restarted) and each agent for its state.
  Future<void> _checkAgain() async {
    if (_checking || _activating) return;
    setState(() => _checking = true);
    ConsoleAgentsDirectory.instance?.forget(widget.connection);
    await _load(force: true);
    if (mounted) setState(() => _checking = false);
  }

  void _snack(String text) => ScaffoldMessenger.maybeOf(
    context,
  )?.showSnackBar(SnackBar(content: Text(text)));

  /// One write at a time; its failure is said and the screen read again.
  Future<void> _write(String key, Future<void> Function() write) async {
    if (_busy != null) return;
    _edits++;
    setState(() => _busy = key);
    try {
      await write();
      ConsoleAgentsDirectory.instance?.forget(widget.connection);
    } on Object catch (error) {
      if (!mounted) return;
      _snack(AgentsTexts.of(context).error(error));
      unawaited(_load());
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  /// An agent whose permission mode the server cannot make true (it only
  /// supports «Everything») is switched on only after saying so.
  Future<void> _setEnabled(ConsoleAgent agent, bool enabled) async {
    if (_busy != null) return;
    if (enabled && agent.onlyFullPermissions) {
      final s = AgentsTexts.of(context).s;
      final ok = await showHermesDialog<bool>(
        context: context,
        title: s.agtNoAskTitle(agent.displayName),
        message: s.agtNoAskBody(agent.displayName),
        useRootNavigator: true,
        actions: [
          HermesDialogAction(
            label: s.commonCancel,
            value: false,
            style: HermesDialogActionStyle.cancel,
          ),
          HermesDialogAction(
            key: const ValueKey('agents-no-ask-confirm'),
            label: s.agtNoAskConfirm,
            value: true,
            style: HermesDialogActionStyle.destructive,
          ),
        ],
      );
      if (ok != true || !mounted) return;
    }
    await _write('agent-${agent.id}', () async {
      final updated = await _client.setAgentEnabled(agent.id, enabled);
      if (!mounted) return;
      if (updated == null) {
        await _load();
        return;
      }
      setState(() {
        _agents = [
          for (final a in _agents ?? const <ConsoleAgent>[])
            a.id == updated.id ? updated : a,
        ];
      });
    });
  }

  /// Only a mode the person picks is sent: sending the one read back would
  /// save it, and with plugin 1.2.1 threads would leave «full» for it.
  Future<void> _setPermissions(AgentPermissions mode) async {
    final settings = _settings;
    // Never chosen (plugin 1.2.1): no mode is marked, and any one picked,
    // the one read too, is the person's choice.
    final chosen = settings?.permissionsSaved != false;
    if ((chosen && mode == settings?.permissions) || _busy != null) return;
    if (mode == AgentPermissions.full) {
      final s = AgentsTexts.of(context).s;
      final ok = await showHermesDialog<bool>(
        context: context,
        title: s.agtFullTitle,
        message: s.agtFullBody,
        useRootNavigator: true,
        actions: [
          HermesDialogAction(
            label: s.commonCancel,
            value: false,
            style: HermesDialogActionStyle.cancel,
          ),
          HermesDialogAction(
            key: const ValueKey('agents-full-confirm'),
            label: s.agtFullConfirm,
            value: true,
            style: HermesDialogActionStyle.destructive,
          ),
        ],
      );
      if (ok != true || !mounted) return;
    }
    await _write('permissions', () async {
      final settings = await _client.setSettings(permissions: mode);
      if (mounted) setState(() => _settings = settings);
      // What each agent can honour, and whether it is checked to ask, may
      // change with the mode.
      final agents = await _client.listAgents();
      if (mounted) setState(() => _agents = agents);
    });
  }

  Future<void> _pickFolder() async {
    final folder = await showAgentFolderBrowser(
      context,
      client: _client,
      start: _settings?.defaultCwd,
    );
    if (folder == null || !mounted) return;
    await _write('folder', () async {
      final settings = await _client.setSettings(defaultCwd: folder);
      if (mounted) setState(() => _settings = settings);
      await _readAgentsAfterFolder();
    });
  }

  Future<void> _clearFolder() => _write('folder', () async {
    final settings = await _client.setSettings(clearDefaultCwd: true);
    if (mounted) setState(() => _settings = settings);
    await _readAgentsAfterFolder();
  });

  /// The usual folder's own rules count in what an agent says of itself.
  Future<void> _readAgentsAfterFolder() async {
    final agents = await _client.listAgents();
    if (mounted) setState(() => _agents = agents);
  }

  ConsoleAgentsPluginSource get _typedSource =>
      ConsoleAgentsPluginSource(_source.text, _ref.text);

  /// «Activate», or with [update] «Update»: asked for, confirmed with the
  /// source named, then installed and enabled.
  Future<void> _install({required bool update}) async {
    final source = _typedSource;
    if (!source.valid || _activating || _readOnly) return;
    final s = AgentsTexts.of(context).s;
    final ok = await showHermesDialog<bool>(
      context: context,
      title: update ? s.agtUpdateConfirmTitle : s.agtConfirmTitle,
      // The source and its short commit. The scan's «caution» is said, and
      // the public repository is named as such only when it is the build's.
      message: update
          ? s.agtUpdateConfirmBody(source.identifier, source.shortRef)
          : source.identifier == widget.build.identifier
          ? s.agtConfirmBody(source.identifier, source.shortRef)
          : s.agtConfirmBodyOwn(source.identifier, source.shortRef),
      useRootNavigator: true,
      actions: [
        HermesDialogAction(
          label: s.commonCancel,
          value: false,
          style: HermesDialogActionStyle.cancel,
        ),
        HermesDialogAction(
          key: ValueKey(
            update ? 'agents-update-confirm' : 'agents-activate-confirm',
          ),
          label: update ? s.agtUpdate : s.agtActivate,
          value: true,
          style: HermesDialogActionStyle.primary,
        ),
      ],
    );
    if (ok != true || !mounted) return;
    _edits++;
    setState(() {
      _activating = true;
      _updating = update;
      _activation = null;
      _beforeInstall = _detection;
    });
    await _store?.write(source);
    final result = update
        ? await widget.installer.update(widget.connection, source)
        : await widget.installer.activate(widget.connection, source);
    if (!mounted) return;
    setState(() {
      _activating = false;
      _activation = result;
    });
    if (!result.ok) return;
    // What is on the server now, as far as this phone knows; an enabled
    // plugin that was there already is not known to be this commit.
    if (update || !result.alreadyInstalled) {
      await _store?.writeInstalledRef(source.ref);
      if (mounted) setState(() => _installedFromHere = source.ref);
    }
    ConsoleAgentsDirectory.instance?.forget(widget.connection);
    await _load(force: true);
    if (!mounted || update || !result.alreadyInstalled) return;
    if (_detection?.available == true) {
      _snack(AgentsTexts.of(context).s.agtAlreadyInstalled);
    }
  }

  String? _activationText(AgentsTexts t) {
    final result = _activation;
    if (result == null) return null;
    final s = t.s;
    return switch (result.failure) {
      // The Dashboard that is running keeps the code it loaded, unless it
      // says (asked again since) that it runs what is installed.
      null
          when _updating &&
              !identical(_detection, _beforeInstall) &&
              _detection?.bridge?.restartRequired == false &&
              _detection?.bridge?.statesMode == true =>
        s.agtUpdatedRunning,
      null when _updating => s.agtUpdated,
      null when result.restartRequired => s.agtRestartNeeded,
      // Enabled, and the Dashboard still says it has no such plugin.
      null
          when _detection?.availability ==
              ConsoleAgentsAvailability.pluginMissing =>
        s.agtNotAnswering,
      null => null,
      ConsoleAgentsActivationFailure.readOnly => s.readOnlyNotice,
      ConsoleAgentsActivationFailure.insecurePath => t.failure(
        ConsoleAgentsFailureKind.insecurePath,
      ),
      ConsoleAgentsActivationFailure.signIn => s.agtFailSignIn,
      ConsoleAgentsActivationFailure.wrongPlugin => s.agtFailWrongPlugin(
        result.detail,
      ),
      ConsoleAgentsActivationFailure.refused =>
        result.detail.isEmpty
            ? s.agtFailRefused
            : s.agtFailRefusedBecause(result.detail),
      ConsoleAgentsActivationFailure.scanUnconfirmed =>
        s.agtFailScanUnconfirmed,
      ConsoleAgentsActivationFailure.unsupported => s.agtFailUnsupported,
      ConsoleAgentsActivationFailure.unreachable => s.agtFailUnreachable,
    };
  }

  /// Why the Dashboard has to be restarted, if it has to: the plugin says
  /// the installed code is not the running one, or what was just installed
  /// from here answers like a plugin from before the personal mode (an old
  /// one still loaded).
  String? _restartText(AgentsTexts t, ConsoleAgentsDetection? detection) {
    final bridge = detection?.bridge;
    if (bridge == null || bridge.state == ConsoleAgentsBridgeState.absent) {
      return null;
    }
    final s = t.s;
    if (bridge.restartRequired == true) {
      final installed = bridge.installedVersion;
      return installed == null || installed == bridge.pluginVersion
          ? s.agtRestartPending
          : s.agtRestartPendingVersion(installed);
    }
    final result = _activation;
    final freshOld =
        result != null &&
        result.ok &&
        !result.alreadyInstalled &&
        !_updating &&
        !bridge.statesMode &&
        bridge.pluginVersion != null;
    return freshOld ? s.agtRestartPending : null;
  }

  /// The installed plugin is replaced from here when it is one's own, one
  /// from before the personal mode, or one the app does not understand. A
  /// server that says it is shared is updated where its service is.
  bool _updatable(ConsoleAgentsDetection detection) {
    final bridge = detection.bridge;
    if (_readOnly || bridge == null) return false;
    final answered = switch (bridge.state) {
      ConsoleAgentsBridgeState.ready ||
      ConsoleAgentsBridgeState.noService ||
      ConsoleAgentsBridgeState.unsupported => true,
      _ => false,
    };
    return answered &&
        (bridge.mode == ConsoleAgentsMode.personal || !bridge.statesMode);
  }

  @override
  Widget build(BuildContext context) {
    final t = AgentsTexts.of(context);
    return Scaffold(
      appBar: HermesAppBar(
        title: Text(t.s.agtTitle),
        actions: [
          IconButton(
            key: const ValueKey('agents-settings-refresh'),
            tooltip: t.refresh,
            icon: const Icon(HIcons.refresh_rounded),
            onPressed: _loading || _activating
                ? null
                : () => _load(force: true),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => _load(force: true),
        child: ListView(
          key: const ValueKey('agents-settings'),
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(
            HermesSpace.pageH,
            HermesSpace.pageTop,
            HermesSpace.pageH,
            HermesSpace.pageBottom + MediaQuery.paddingOf(context).bottom,
          ),
          children: _content(context, t),
        ),
      ),
    );
  }

  List<Widget> _content(BuildContext context, AgentsTexts t) {
    final restart = _restartText(t, _detection);
    return [
      if (restart != null) _restartNotice(context, restart),
      ..._body(context, t),
    ];
  }

  Widget _restartNotice(BuildContext context, String text) {
    final colors = Theme.of(context).hermes;
    return Padding(
      padding: const EdgeInsets.only(bottom: HermesSpace.x3),
      child: HermesPanel(
        key: const ValueKey('agents-restart'),
        child: Padding(
          padding: const EdgeInsets.all(HermesSpace.x4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(HIcons.warning_amber_rounded, color: colors.warning),
              const SizedBox(width: HermesSpace.x3),
              Expanded(
                child: Text(
                  text,
                  style: HermesType.text.copyWith(color: colors.textPrimary),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _body(BuildContext context, AgentsTexts t) {
    final detection = _detection;
    final error = _error;
    if (error != null) {
      return [
        _Message(
          key: const ValueKey('agents-settings-error'),
          text: t.error(error),
          action: t.retry,
          onAction: () => _load(force: true),
        ),
        if (detection != null && _updatable(detection))
          ..._pluginSection(context, t, detection),
      ];
    }
    if (detection == null || (_loading && _agents == null)) {
      return const [
        Padding(
          padding: EdgeInsets.all(HermesSpace.x8),
          child: Center(child: ConsoleLoader.medium()),
        ),
      ];
    }
    if (!detection.available) return _unavailable(context, t, detection);
    return [
      ..._available(context, t),
      if (_updatable(detection)) ..._pluginSection(context, t, detection),
    ];
  }

  List<Widget> _unavailable(
    BuildContext context,
    AgentsTexts t,
    ConsoleAgentsDetection detection,
  ) {
    final shared =
        detection.availability == ConsoleAgentsAvailability.serviceUnavailable;
    if (detection.availability == ConsoleAgentsAvailability.pluginMissing) {
      return _activateCard(context, t);
    }
    final personal = detection.bridge?.mode == ConsoleAgentsMode.personal;
    return [
      _Message(
        key: ValueKey('agents-settings-state-${detection.availability.name}'),
        text: shared && detection.bridge != null
            ? t.bridgeService(detection.bridge!)
            : t.failure(detection.failure),
        next: switch (detection.availability) {
          ConsoleAgentsAvailability.unsupported => t.s.agtNextUnsupported,
          ConsoleAgentsAvailability.absent => t.s.agtNextRetry,
          ConsoleAgentsAvailability.insecurePath => t.s.agtNextInsecure,
          ConsoleAgentsAvailability.serviceUnavailable when personal =>
            t.s.agtNextRetry,
          _ => null,
        },
        action: t.setupCheckAgain,
        onAction: () => _load(force: true),
      ),
      if (shared && !personal) _sharedServer(context, t),
      if (_updatable(detection)) ..._pluginSection(context, t, detection),
    ];
  }

  List<Widget> _activateCard(BuildContext context, AgentsTexts t) {
    final colors = Theme.of(context).hermes;
    final s = t.s;
    final source = _typedSource;
    final problem = _readOnly
        ? s.readOnlyNotice
        : !source.hasIdentifier || _ref.text.trim().isEmpty
        ? s.agtSourceMissing
        : !source.pinned
        ? s.agtRefInvalid
        : null;
    final result = _updating ? null : _activationText(t);
    return [
      HermesCard(
        key: const ValueKey('agents-activate-card'),
        padding: const EdgeInsets.all(HermesSpace.x5),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Icon(HIcons.smart_toy_outlined, size: 32, color: colors.accent),
            const SizedBox(height: HermesSpace.x3),
            Text(
              s.agtActivateTitle,
              textAlign: TextAlign.center,
              style: HermesType.title.copyWith(color: colors.textPrimary),
            ),
            const SizedBox(height: HermesSpace.x2),
            Text(
              s.agtActivateBody,
              textAlign: TextAlign.center,
              style: HermesType.text.copyWith(color: colors.textSecondary),
            ),
            const SizedBox(height: HermesSpace.x4),
            FilledButton(
              key: const ValueKey('agents-activate'),
              style: FilledButton.styleFrom(
                shape: const StadiumBorder(),
                minimumSize: const Size.fromHeight(HermesSpace.tap),
              ),
              onPressed: problem != null || _activating
                  ? null
                  : () => _install(update: false),
              child: Text(s.agtActivate),
            ),
            if (_activating) ...[
              const SizedBox(height: HermesSpace.x3),
              const LinearProgressIndicator(minHeight: 2),
              const SizedBox(height: HermesSpace.x2),
              Text(
                s.agtActivating,
                textAlign: TextAlign.center,
                style: HermesType.support.copyWith(color: colors.textSecondary),
              ),
            ] else if (problem != null) ...[
              const SizedBox(height: HermesSpace.x2),
              Text(
                problem,
                key: const ValueKey('agents-activate-problem'),
                textAlign: TextAlign.center,
                style: HermesType.support.copyWith(color: colors.textSecondary),
              ),
              if (_readOnly) ...[
                const SizedBox(height: HermesSpace.x1),
                Text(
                  s.agtNextReadOnly,
                  textAlign: TextAlign.center,
                  style: HermesType.support.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
              ],
            ],
            if (result != null && !_activating) ...[
              const SizedBox(height: HermesSpace.x3),
              Text(
                result,
                key: const ValueKey('agents-activate-result'),
                textAlign: TextAlign.center,
                style: HermesType.support.copyWith(color: colors.warning),
              ),
            ],
          ],
        ),
      ),
      if (!_readOnly) ..._advancedSource(s, open: _advanced ?? _sourceMissing),
    ];
  }

  /// «Advanced»: the source and its commit, folded.
  List<Widget> _advancedSource(Strings s, {required bool open}) => [
    const SizedBox(height: HermesSpace.x2),
    Align(
      alignment: AlignmentDirectional.centerStart,
      child: TextButton.icon(
        key: const ValueKey('agents-advanced'),
        onPressed: () => setState(() => _advanced = !open),
        icon: Icon(
          open
              ? HIcons.keyboard_arrow_up_rounded
              : HIcons.keyboard_arrow_down_rounded,
        ),
        label: Text(s.agtAdvanced),
      ),
    ),
    if (open)
      HermesPanel(
        child: Padding(
          padding: const EdgeInsets.all(HermesSpace.x4),
          child: _sourceFields(s),
        ),
      ),
  ];

  /// Where the plugin comes from, and the commit.
  Widget _sourceFields(Strings s) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TextField(
        key: const ValueKey('agents-plugin-source'),
        controller: _source,
        enabled: !_activating,
        autocorrect: false,
        enableSuggestions: false,
        keyboardType: TextInputType.url,
        onChanged: (_) => setState(() => _activation = null),
        decoration: InputDecoration(
          labelText: s.agtSourceLabel,
          helperText: _source.text.trim().isEmpty
              ? [s.agtSourceHelp, s.agtSourceNone].join(' ')
              : s.agtSourceHelp,
          helperMaxLines: 4,
        ),
      ),
      const SizedBox(height: HermesSpace.x3),
      TextField(
        key: const ValueKey('agents-plugin-ref'),
        controller: _ref,
        enabled: !_activating,
        autocorrect: false,
        enableSuggestions: false,
        onChanged: (_) => setState(() => _activation = null),
        decoration: InputDecoration(labelText: s.agtRefLabel),
      ),
    ],
  );

  /// The installed plugin: its version, its state and, when there is a
  /// newer one, the one button, «Update». Nothing to tap when it is current.
  List<Widget> _pluginSection(
    BuildContext context,
    AgentsTexts t,
    ConsoleAgentsDetection detection,
  ) {
    final s = t.s;
    final colors = Theme.of(context).hermes;
    final bridge = detection.bridge!;
    final version = bridge.pluginVersion;
    final source = _typedSource;
    final build = widget.build;
    final offer = consoleAgentsPluginOffer(
      serverVersion: bridge.installedVersion ?? bridge.pluginVersion,
      statesMode: bridge.statesMode,
      wanted: source,
      build: build,
      buildVersion: widget.buildVersion,
      installedFromHere: _installedFromHere,
    );
    final update = offer == ConsoleAgentsPluginOffer.update;
    // The build's commit is named by its version, another one by itself.
    final newer =
        source.identifier == build.identifier &&
            source.ref == build.ref &&
            widget.buildVersion.isNotEmpty
        ? widget.buildVersion
        : source.shortRef;
    final problem = !source.hasIdentifier || _ref.text.trim().isEmpty
        ? s.agtUpdateSourceMissing
        : !source.pinned
        ? s.agtRefInvalid
        : null;
    final inFlight = _activating && _updating;
    // The activate card's result is its own.
    final result = _updating ? _activationText(t) : null;
    final support = HermesType.support.copyWith(color: colors.textSecondary);
    return [
      HermesSectionHeader(s.agtPluginSection),
      HermesPanel(
        key: const ValueKey('agents-plugin'),
        child: Padding(
          padding: const EdgeInsets.all(HermesSpace.x4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                [
                  ConsoleAgentsBridgeContract.pluginName,
                  if (version != null) s.agtVersion(version),
                ].join(' · '),
                style: HermesType.text.copyWith(color: colors.textPrimary),
              ),
              if (!bridge.statesMode)
                Text(
                  s.agtPluginOld,
                  key: const ValueKey('agents-plugin-old'),
                  style: support.copyWith(color: colors.warning),
                )
              // Nothing compared, nothing said: only the version above.
              else if (offer != ConsoleAgentsPluginOffer.unknown)
                Text(
                  update ? s.agtPluginNewer(newer) : s.agtPluginCurrent,
                  key: const ValueKey('agents-plugin-state'),
                  style: support,
                ),
              if (update && !inFlight) ...[
                const SizedBox(height: HermesSpace.x3),
                FilledButton.tonal(
                  key: const ValueKey('agents-update'),
                  style: FilledButton.styleFrom(
                    shape: const StadiumBorder(),
                    minimumSize: const Size.fromHeight(HermesSpace.tap),
                  ),
                  onPressed: problem != null || _activating
                      ? null
                      : () => _install(update: true),
                  child: Text(s.agtUpdate),
                ),
                if (problem != null && !_activating) ...[
                  const SizedBox(height: HermesSpace.x2),
                  Text(problem, style: support),
                ],
              ],
              if (inFlight) ...[
                const SizedBox(height: HermesSpace.x3),
                const LinearProgressIndicator(minHeight: 2),
                const SizedBox(height: HermesSpace.x2),
                Text(s.agtUpdating, style: support),
              ],
              if (result != null && !_activating) ...[
                const SizedBox(height: HermesSpace.x3),
                Text(
                  result,
                  key: const ValueKey('agents-update-result'),
                  style: support.copyWith(color: colors.warning),
                ),
              ],
            ],
          ),
        ),
      ),
      ..._advancedSource(s, open: _advanced ?? (update && _sourceMissing)),
    ];
  }

  List<Widget> _available(BuildContext context, AgentsTexts t) {
    final s = t.s;
    final colors = Theme.of(context).hermes;
    final agents = _agents ?? const <ConsoleAgent>[];
    final settings = _settings;
    final personal = _personal;
    final unchosen =
        settings?.permissionsSaved == false &&
        settings?.threadPermissions != null;
    Widget note(String text, {Key? key}) => Padding(
      key: key,
      padding: const EdgeInsets.fromLTRB(
        HermesSpace.x1,
        HermesSpace.x2,
        HermesSpace.x1,
        0,
      ),
      child: Text(
        text,
        style: HermesType.support.copyWith(color: colors.textSecondary),
      ),
    );
    return [
      if (_readOnly) note(s.readOnlyNotice),
      HermesSectionHeader(s.agtAgentsSection),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: TextButton.icon(
          key: const ValueKey('agents-check-again'),
          onPressed: _checking || _busy != null ? null : _checkAgain,
          icon: _checking
              ? const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(HIcons.refresh_rounded, size: 18),
          label: Text(t.setupCheckAgain),
        ),
      ),
      if (agents.isEmpty) note(t.noAgents),
      // R1: the wall of logos; each agent's switch and commands are in its
      // detail (_openAgent).
      if (agents.isNotEmpty) ...[
        AgentsWallSummary(agents: agents),
        AgentsWall(
          agents: agents,
          stateOf: t.agentState,
          onOpen: (agent) => unawaited(_openAgent(agent)),
        ),
        note(s.agtWallHint),
      ],
      if (personal) note(s.agtRunNote),
      if (personal && settings != null) ...[
        HermesSectionHeader(s.agtPermissions),
        // Plugin 1.2.1: work threads have their own mode, «full» until a
        // mode is saved with the selector (an agent chat's outside a
        // thread), which new threads then follow too.
        if (settings.threadPermissions case final threads?) ...[
          note(
            settings.permissionsSaved == false
                ? s.agtPermThreadsDefault(_modeLabel(s, threads))
                : s.agtPermThreads(_modeLabel(s, threads)),
            key: const ValueKey('agents-thread-permissions'),
          ),
          note(s.agtPermChats, key: const ValueKey('agents-permissions-chats')),
          const SizedBox(height: HermesSpace.x2),
        ],
        // A read-only connection reads the mode, it cannot change it.
        IgnorePointer(
          ignoring: _readOnly || _busy != null,
          child: Opacity(
            opacity: _readOnly ? 0.5 : 1,
            child: HermesSegmentedControl<AgentPermissions?>(
              key: const ValueKey('agents-permissions'),
              value: unchosen ? null : settings.permissions,
              semanticLabel: settings.threadPermissions == null
                  ? s.agtPermissions
                  : s.agtPermChats,
              onChanged: (mode) {
                if (mode != null) unawaited(_setPermissions(mode));
              },
              segments: [
                HermesSegment(
                  key: const ValueKey('agents-permission-ask'),
                  value: AgentPermissions.ask,
                  label: s.agtPermAsk,
                ),
                HermesSegment(
                  key: const ValueKey('agents-permission-edits'),
                  value: AgentPermissions.edits,
                  label: s.agtPermEdits,
                ),
                HermesSegment(
                  key: const ValueKey('agents-permission-full'),
                  value: AgentPermissions.full,
                  label: s.agtPermFull,
                ),
              ],
            ),
          ),
        ),
        note(switch (settings.permissions) {
          final mode? when unchosen => s.agtPermChatsUnset(
            _modeLabel(s, mode),
          ),
          AgentPermissions.ask => s.agtPermAskHelp,
          AgentPermissions.edits => s.agtPermEditsHelp,
          AgentPermissions.full => s.agtPermFullHelp,
          null => s.agtPermUnknown,
        }, key: const ValueKey('agents-permission-help')),
        // Outside «Everything», an agent's own rules still run unasked.
        if (_agentMode != AgentPermissions.full)
          for (final agent in agents)
            if (agent.preapprovedRules && agent.enabled && agent.detected)
              note(
                '${agent.displayName}: ${s.agtPreapprovedRules}',
                key: ValueKey('agents-preapproved-${agent.id}'),
              ),
        HermesSectionHeader(s.agtDefaultFolder),
        HermesGroup(
          children: [
            _inked(
              ListTile(
                key: const ValueKey('agents-default-folder'),
                enabled: !_readOnly && _busy == null,
                leading: const Icon(HIcons.folder_outlined),
                title: Text(
                  settings.defaultCwd ?? s.agtDefaultFolderNone,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: settings.defaultCwd == null || _readOnly
                    ? const Icon(HIcons.chevron_right_rounded)
                    : IconButton(
                        key: const ValueKey('agents-clear-folder'),
                        tooltip: s.agtClearFolder,
                        icon: const Icon(HIcons.close_rounded),
                        onPressed: _busy == null ? _clearFolder : null,
                      ),
                onTap: _readOnly || _busy != null ? null : _pickFolder,
              ),
            ),
          ],
        ),
      ],
      if (!personal) _sharedServer(context, t),
    ];
  }

  /// A shared server: its service is configured on the server.
  Widget _sharedServer(BuildContext context, AgentsTexts t) {
    final s = t.s;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        HermesSectionHeader(s.agtSharedServer),
        HermesGroup(
          children: [
            _inked(
              ListTile(
                key: const ValueKey('agents-shared-server'),
                leading: const Icon(HIcons.router_outlined),
                title: Text(s.agtSharedServerSteps),
                subtitle: Text(s.agtSharedNote),
                trailing: const Icon(HIcons.chevron_right_rounded),
                onTap: () async {
                  final again = await openRemoteAccessSetup(
                    context,
                    bridge: _detection?.bridge,
                  );
                  if (again && mounted) await _load(force: true);
                },
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// An agent's switch, state, notes and commands: the body of its detail
/// (R1), no longer a card in the list.
class _AgentCard extends StatelessWidget {
  const _AgentCard({
    required this.agent,
    required this.personal,
    required this.permissions,
    required this.onEnabled,
  });

  static const EdgeInsets _commandPadding = EdgeInsets.fromLTRB(
    HermesSpace.x4,
    0,
    HermesSpace.x4,
    HermesSpace.x3,
  );

  final ConsoleAgent agent;
  final bool personal;
  final AgentPermissions? permissions;
  final ValueChanged<bool>? onEnabled;

  @override
  Widget build(BuildContext context) {
    final t = AgentsTexts.of(context);
    final s = t.s;
    final colors = Theme.of(context).hermes;
    final ready = agent.usable;
    final mode = permissions;
    // Whatever the mode, such an agent only asks what its own settings say.
    final noAsk = personal && agent.onlyFullPermissions;
    final limited =
        !noAsk &&
        personal &&
        mode != null &&
        agent.permissionsSupported.isNotEmpty &&
        !agent.permissionsSupported.contains(mode);
    final status = [
      t.agentState(agent),
      if (agent.version != null) s.agtVersion(agent.version!),
      if (personal && agent.detected && agent.signedIn == null)
        s.agtSignInUnknown,
    ].join(' · ');
    final reason = agent.reason;
    final signedOut =
        agent.signedIn == false || reason == AgentUnavailableReason.signedOut;
    final next = t.nextStep(agent, personal: personal);
    final missing =
        !agent.detected ||
        reason == AgentUnavailableReason.unsupportedVersion ||
        reason == AgentUnavailableReason.missingDependency;
    final showInstall = missing && agent.install.isNotEmpty;
    // In personal mode the command is run as it is, by the server's owner.
    // On a shared server it only works inside the setup steps' block, never
    // on its own as the service account.
    final showLogin =
        personal &&
        !missing &&
        agent.login.isNotEmpty &&
        agent.signedIn != true;
    // The next step heads the command that carries it out.
    final headed = showInstall || (showLogin && signedOut && next != null);
    final nextKey = ValueKey('agents-next-${agent.id}');
    // With «everything» allowed nothing is expected to ask.
    final unchecked =
        !noAsk &&
        agent.detected &&
        !agent.asksChecked &&
        mode != AgentPermissions.full;
    final body = _inked(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (personal)
            HermesSwitchTile(
              controlKey: ValueKey('agents-switch-${agent.id}'),
              title: agent.displayName,
              subtitle: status,
              value: agent.enabled && agent.detected,
              onChanged: onEnabled,
            )
          else
            ListTile(
              leading: Icon(
                HIcons.smart_toy_outlined,
                color: ready ? colors.accent : colors.textSecondary,
              ),
              title: Text(agent.displayName),
              subtitle: Text(status),
            ),
          if (showInstall)
            AgentCommandBox(
              key: ValueKey('agents-install-${agent.id}'),
              padding: _AgentCard._commandPadding,
              title: next ?? s.agtNextInstall,
              titleKey: nextKey,
              command: agent.install,
            ),
          if (showLogin)
            AgentCommandBox(
              key: ValueKey('agents-login-${agent.id}'),
              padding: _AgentCard._commandPadding,
              title: signedOut && next != null ? next : s.agtHowSignIn,
              titleKey: signedOut && next != null ? nextKey : null,
              command: agent.login,
              warning: signedOut,
            ),
          if (next != null && !headed)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                HermesSpace.x4,
                0,
                HermesSpace.x4,
                HermesSpace.x3,
              ),
              child: Text(
                next,
                key: nextKey,
                style: HermesType.support.copyWith(color: colors.warning),
              ),
            ),
          if (noAsk || limited || unchecked)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                HermesSpace.x4,
                0,
                HermesSpace.x4,
                HermesSpace.x3,
              ),
              child: Text(
                [
                  if (noAsk) s.agtPermFullOnly,
                  if (limited) s.agtPermLimited,
                  if (unchecked) t.asksUnchecked,
                ].join('\n'),
                style: HermesType.support.copyWith(color: colors.warning),
              ),
            ),
        ],
      ),
    );
    return body;
  }
}

class _Message extends StatelessWidget {
  const _Message({
    required this.text,
    this.next,
    this.action,
    this.onAction,
    super.key,
  });

  final String text;

  /// What to do about it, when [text] does not say.
  final String? next;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(HermesSpace.x6),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          text,
          textAlign: TextAlign.center,
          style: TextStyle(color: Theme.of(context).hermes.textSecondary),
        ),
        if (next != null) ...[
          const SizedBox(height: HermesSpace.x2),
          Text(
            next!,
            key: const ValueKey('agents-settings-next'),
            textAlign: TextAlign.center,
            style: TextStyle(color: Theme.of(context).hermes.textPrimary),
          ),
        ],
        if (action != null && onAction != null) ...[
          const SizedBox(height: HermesSpace.x4),
          FilledButton.tonal(onPressed: onAction, child: Text(action!)),
        ],
      ],
    ),
  );
}
