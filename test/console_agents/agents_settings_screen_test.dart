// Settings › Agents, «Talk to» on a new chat and the agent threads among the
// conversations. No network: the hub's bridge probe is injected and the
// client is a recording fake that opens no socket.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_bridge.dart';
import 'package:hermes_android/core/console_agents/console_agents_bridge_contract.dart';
import 'package:hermes_android/core/console_agents/console_agents_client.dart';
import 'package:hermes_android/core/console_agents/console_agents_directory.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_hub.dart';
import 'package:hermes_android/core/console_agents/console_agents_install.dart';
import 'package:hermes_android/core/console_agents/console_agents_models.dart';
import 'package:hermes_android/core/console_agents/ui/agent_talk_to.dart';
import 'package:hermes_android/core/console_agents/ui/agent_thread_screen.dart';
import 'package:hermes_android/core/console_agents/ui/agents_settings_screen.dart';
import 'package:hermes_android/core/console_agents/ui/server_agents_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_widgets.dart'
    show AgentMark;
import 'package:hermes_android/core/screens/session_list_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/global_activity_aggregate.dart';
import 'package:hermes_android/core/services/session_repository.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/hermes_premium_ui.dart'
    show HermesSegmentedControl;
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/test_api_client.dart';

const _sha = '0123456789abcdef0123456789abcdef01234567';

const _thread = {
  'id': 'cas_AAAAAAAAAAAAAAAAAAAAAA',
  'agent': 'claude',
  'cwd': '/srv/projects/app',
  'title': 'Arreglar tests',
  'agent_session': 'ses_1',
  'model': '',
  'state': 'idle',
  'created_at': 1700000000.0,
  'updated_at': 1700000001.0,
  'last_seq': 0,
};

ConsoleAgent _agent(
  String id, {
  bool enabled = true,
  bool detected = true,
  bool? signedIn = true,
  List<AgentPermissions> modes = AgentPermissions.values,
  AgentUnavailableReason? reason,
  String? minVersion,
  bool preapprovedRules = false,
}) => ConsoleAgent(
  id: id,
  label: id,
  kind: 'builtin',
  custom: false,
  program: id,
  installed: detected,
  login: '$id login',
  install: 'install $id',
  mark: id,
  continues: true,
  asksChecked: true,
  enabled: enabled,
  signedIn: signedIn,
  reason: reason,
  available: detected && reason == null,
  minVersion: minVersion,
  permissionsSupported: modes,
  preapprovedRules: preapprovedRules,
);

ConsoleAgent _signedOut(String id) =>
    _agent(id, signedIn: false, reason: AgentUnavailableReason.signedOut);

/// The server, as the screens see it.
class _Client extends ConsoleAgentsClient {
  _Client({
    required super.resolveEndpoint,
    required super.bearer,
    required super.readOnly,
    required this.server,
  });

  final _Server server;

  @override
  void start() {}

  @override
  Future<List<ConsoleAgent>> listAgents({bool refresh = false}) async {
    server.lists++;
    if (refresh) server.refreshes++;
    return server.agents;
  }

  @override
  Future<ConsoleAgent?> setAgentEnabled(String agent, bool enabled) async {
    server.calls.add('agents.set $agent $enabled');
    server.agents = [
      for (final a in server.agents)
        a.id == agent
            ? _agent(
                a.id,
                enabled: enabled,
                detected: a.detected,
                signedIn: a.signedIn,
                modes: a.permissionsSupported,
                preapprovedRules: a.preapprovedRules,
              )
            : a,
    ];
    return server.agents.firstWhere((a) => a.id == agent);
  }

  @override
  Future<ConsoleAgentsSettings> getSettings() async => server.settings;

  @override
  Future<ConsoleAgentsSettings> setSettings({
    AgentPermissions? permissions,
    String? defaultCwd,
    bool clearDefaultCwd = false,
  }) async {
    server.calls.add('settings.set ${permissions?.wire} $defaultCwd');
    // Plugin 1.2.1: a mode sent is saved, and threads follow it.
    final saved =
        permissions != null || server.settings.permissionsSaved == true;
    return server.settings = ConsoleAgentsSettings(
      permissions: permissions ?? server.settings.permissions,
      threadPermissions: permissions ?? server.settings.threadPermissions,
      permissionsSaved: saved,
      defaultCwd: clearDefaultCwd
          ? null
          : defaultCwd ?? server.settings.defaultCwd,
    );
  }

  @override
  Future<List<AgentSession>> listSessions({
    String? agent,
    String? cwd,
    double? before,
    int? limit,
  }) async => [for (final s in server.sessions) AgentSession.fromJson(s)!];

  @override
  Future<({AgentSession session, List<AgentEvent> events})> createSession({
    required String agent,
    required String cwd,
    String? title,
    String? account,
  }) async {
    server.calls.add('session.create $agent $cwd');
    final error = server.createError;
    if (error != null) throw error;
    return (
      session: AgentSession.fromJson({..._thread, 'agent': agent, 'cwd': cwd})!,
      events: <AgentEvent>[],
    );
  }

  @override
  Future<AgentSession?> rename(String session, String title) async {
    server.calls.add('session.rename $title');
    server.sessions = [
      {..._thread, 'title': title},
    ];
    return AgentSession.fromJson(server.sessions.single);
  }

  @override
  Future<void> deleteSession(String session) async {
    server.calls.add('session.delete $session');
    server.sessions = [];
  }
}

class _Server {
  /// What `session.create` answers instead of a thread.
  ConsoleAgentsRpcException? createError;

  List<ConsoleAgent> agents = [
    _agent('claude', modes: [AgentPermissions.ask, AgentPermissions.full]),
    _agent('codex', enabled: false, signedIn: false),
    _agent('opencode', detected: false, signedIn: null),
  ];
  ConsoleAgentsSettings settings = const ConsoleAgentsSettings(
    permissions: AgentPermissions.ask,
  );
  List<Map<String, Object>> sessions = [_thread];
  final List<String> calls = [];
  int lists = 0;
  int refreshes = 0;
  ConsoleAgentsBridgeStatus bridge = const ConsoleAgentsBridgeStatus(
    ConsoleAgentsBridgeState.ready,
    service: ConsoleAgentsBridgeService.ready,
    mode: ConsoleAgentsMode.personal,
  );

  ConsoleAgentsHub hub() => ConsoleAgentsHub(
    bearerSource: (_) =>
        (bearer: ({bool forceRefresh = false}) async => null, close: () {}),
    healthProbe: (_) async => false,
    overlayProbe: () async => false,
    bridgeProbe: (_, _, _) async => bridge,
    clientFactory: (endpoint, bearer, readOnly) => _Client(
      resolveEndpoint: endpoint,
      bearer: bearer,
      readOnly: readOnly,
      server: this,
    ),
  );
}

/// Records what «Activate» asked for.
class _Installer extends ConsoleAgentsInstaller {
  _Installer(this.then);
  final void Function() then;
  final List<ConsoleAgentsPluginSource> asked = [];
  final List<ConsoleAgentsPluginSource> updated = [];

  @override
  Future<ConsoleAgentsActivation> update(
    SavedConnection connection,
    ConsoleAgentsPluginSource source,
  ) async {
    updated.add(source);
    then();
    return const ConsoleAgentsActivation.done();
  }

  @override
  Future<ConsoleAgentsActivation> activate(
    SavedConnection connection,
    ConsoleAgentsPluginSource source,
  ) async {
    asked.add(source);
    then();
    return const ConsoleAgentsActivation.done();
  }
}

SavedConnection _connection({bool readOnly = false}) => SavedConnection(
  id: 'agents-ui',
  label: 'agents-ui',
  host: 'hermes.example.org',
  port: 8642,
  apiKey: 'k',
  dashboardUrl: 'https://hermes.example.org',
  readOnly: readOnly,
);

Widget _app(Widget home) => MaterialApp(
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  locale: const Locale('es'),
  theme: AppTheme.fromId('dark'),
  home: home,
);

void _phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Finder _key(String key) => find.byKey(ValueKey(key));

Future<void> _tap(WidgetTester tester, String key) async {
  await tester.ensureVisible(_key(key));
  await tester.pumpAndSettle();
  await tester.tap(_key(key));
  await tester.pumpAndSettle();
}

/// R1: an agent's switch, notes and commands are in its detail, opened
/// from its logo on the wall.
Future<void> _detail(WidgetTester tester, String id) =>
    _tap(tester, 'agents-settings-agent-$id');

Future<void> _close(WidgetTester tester) async {
  await tester.tap(_key('agents-detail-close'));
  await tester.pumpAndSettle();
}

void main() {
  late _Server server;
  final es = StringsEs();

  setUp(() {
    server = _Server();
    SharedPreferences.setMockInitialValues({});
  });

  group('Settings › Agents', () {
    testWidgets('«Activate» waits for a source and a full commit, confirms '
        'with both named and reads the agents again', (tester) async {
      _phone(tester);
      server.bridge = const ConsoleAgentsBridgeStatus(
        ConsoleAgentsBridgeState.absent,
      );
      final installer = _Installer(
        () => server.bridge = const ConsoleAgentsBridgeStatus(
          ConsoleAgentsBridgeState.ready,
          service: ConsoleAgentsBridgeService.ready,
          mode: ConsoleAgentsMode.personal,
        ),
      );
      final hub = server.hub();
      await tester.pumpWidget(
        _app(
          AgentsSettingsScreen(
            connection: _connection(),
            hub: hub,
            installer: installer,
          ),
        ),
      );
      await tester.pumpAndSettle();
      bool enabled() =>
          tester.widget<FilledButton>(_key('agents-activate')).onPressed !=
          null;
      // Nothing built in: the advanced fields start open and empty.
      for (final field in ['agents-plugin-source', 'agents-plugin-ref']) {
        expect(tester.widget<TextField>(_key(field)).controller!.text, isEmpty);
      }
      expect(enabled(), isFalse);
      await tester.enterText(
        _key('agents-plugin-source'),
        'https://forge.invalid/agents.git',
      );
      await tester.enterText(_key('agents-plugin-ref'), 'main');
      await tester.pump();
      expect(enabled(), isFalse);
      expect(find.text(es.agtRefInvalid), findsOneWidget);
      await tester.enterText(_key('agents-plugin-ref'), _sha);
      await tester.pump();
      expect(enabled(), isTrue);

      await _tap(tester, 'agents-activate');
      // The source and its short commit, the scan's «caution» and why: a
      // source typed here is not said to be the public repository.
      expect(
        find.text(
          es.agtConfirmBodyOwn(
            'https://forge.invalid/agents.git',
            _sha.substring(0, 12),
          ),
        ),
        findsOneWidget,
      );
      expect(installer.asked, isEmpty);
      await _tap(tester, 'agents-activate-confirm');
      expect(installer.asked.single.ref, _sha);
      expect(
        installer.asked.single.identifier,
        'https://forge.invalid/agents.git',
      );
      expect(_key('agents-activate-card'), findsNothing);
      expect(_key('agents-settings-agent-claude'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(hub.liveClientCount, 0);
    });

    testWidgets('personal mode: switches, sign-in and install commands, and '
        '«everything» only after a confirmation', (tester) async {
      _phone(tester);
      await tester.pumpWidget(
        _app(
          AgentsSettingsScreen(connection: _connection(), hub: server.hub()),
        ),
      );
      await tester.pumpAndSettle();
      await _detail(tester, 'claude');
      expect(_key('agents-switch-claude'), findsOneWidget);
      expect(_key('agents-login-claude'), findsNothing, reason: 'signed in');
      await _close(tester);
      await _detail(tester, 'opencode');
      expect(_key('agents-install-opencode'), findsOneWidget);
      await _close(tester);
      await _detail(tester, 'codex');
      expect(_key('agents-login-codex'), findsOneWidget);
      await _tap(tester, 'agents-switch-codex');
      expect(server.calls, ['agents.set codex true']);
      await _close(tester);
      expect(_key('agents-shared-server'), findsNothing);

      server.calls.clear();
      await tester.scrollUntilVisible(
        _key('agents-permission-full'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await _tap(tester, 'agents-permission-full');
      expect(find.text(es.agtFullTitle), findsOneWidget);
      await tester.tap(find.text(es.commonCancel));
      await tester.pumpAndSettle();
      expect(server.calls, isEmpty);
      await _tap(tester, 'agents-permission-full');
      await _tap(tester, 'agents-full-confirm');
      expect(server.calls, ['settings.set full null']);

      server.calls.clear();
      await _tap(tester, 'agents-permission-edits');
      expect(find.text(es.agtFullTitle), findsNothing);
      expect(server.calls, ['settings.set edits null']);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a shared server: no switches or permissions, only its setup '
        'steps', (tester) async {
      _phone(tester);
      server.bridge = const ConsoleAgentsBridgeStatus(
        ConsoleAgentsBridgeState.ready,
        service: ConsoleAgentsBridgeService.ready,
      );
      await tester.pumpWidget(
        _app(
          AgentsSettingsScreen(connection: _connection(), hub: server.hub()),
        ),
      );
      await tester.pumpAndSettle();
      await _detail(tester, 'claude');
      expect(_key('agents-switch-claude'), findsNothing);
      await _close(tester);
      await _detail(tester, 'codex');
      expect(_key('agents-login-codex'), findsNothing);
      await _close(tester);
      await tester.scrollUntilVisible(
        _key('agents-shared-server'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(_key('agents-permissions'), findsNothing);
      expect(server.calls, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    Future<void> open(
      WidgetTester tester, {
      ConsoleAgentsInstaller? installer,
    }) async {
      _phone(tester);
      await tester.pumpWidget(
        _app(
          AgentsSettingsScreen(
            connection: _connection(),
            hub: server.hub(),
            installer: installer,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> show(WidgetTester tester, String key) async {
      await tester.scrollUntilVisible(
        _key(key),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
    }

    String text(WidgetTester tester, String key) =>
        tester.widget<Text>(_key(key)).data!;

    testWidgets('each agent that cannot start says what to do; «Check again» '
        'asks the agents anew, and so does the clock', (tester) async {
      server.agents = [
        _signedOut('claude'),
        _agent(
          'codex',
          reason: AgentUnavailableReason.unsupportedVersion,
          minVersion: '0.125.0',
        ),
        _agent(
          'gemini',
          enabled: false,
          reason: AgentUnavailableReason.disabled,
        ),
        _agent(
          'qwen',
          detected: false,
          signedIn: null,
          reason: AgentUnavailableReason.notInstalled,
        ),
      ];
      await open(tester);
      expect(server.refreshes, 1, reason: 'asked on opening');
      await _detail(tester, 'claude');
      expect(text(tester, 'agents-next-claude'), es.agtNextSignIn);
      expect(_key('agents-login-claude'), findsOneWidget);
      await _close(tester);
      await _detail(tester, 'codex');
      expect(
        text(tester, 'agents-next-codex'),
        es.agtNextUpgradeMin('0.125.0'),
      );
      expect(_key('agents-install-codex'), findsOneWidget);
      await _close(tester);
      await _detail(tester, 'gemini');
      expect(text(tester, 'agents-next-gemini'), es.agtNextEnable);
      await _close(tester);
      await _detail(tester, 'qwen');
      expect(text(tester, 'agents-next-qwen'), es.agtNextInstall);
      await _close(tester);

      final before = server.lists;
      await tester.pump(const Duration(seconds: 61));
      await tester.pumpAndSettle();
      expect(server.lists, before + 1);
      expect(server.refreshes, 1, reason: 'the clock reads what is known');

      server.agents = [_agent('claude')];
      await tester.scrollUntilVisible(
        _key('agents-check-again'),
        -200,
        scrollable: find.byType(Scrollable).first,
      );
      await _tap(tester, 'agents-check-again');
      expect(server.refreshes, 2);
      await _detail(tester, 'claude');
      expect(_key('agents-next-claude'), findsNothing);
      expect(_key('agents-login-claude'), findsNothing);
      await _close(tester);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('«Update» forces the new commit after saying so, and then '
        'asks for the restart', (tester) async {
      server.bridge = const ConsoleAgentsBridgeStatus(
        ConsoleAgentsBridgeState.ready,
        service: ConsoleAgentsBridgeService.ready,
        mode: ConsoleAgentsMode.personal,
        pluginVersion: '1.1.0',
        installedVersion: '1.1.0',
        restartRequired: false,
      );
      final installer = _Installer(
        () => server.bridge = const ConsoleAgentsBridgeStatus(
          ConsoleAgentsBridgeState.ready,
          service: ConsoleAgentsBridgeService.ready,
          mode: ConsoleAgentsMode.personal,
          pluginVersion: '1.1.0',
          installedVersion: '1.2.0',
          restartRequired: true,
        ),
      );
      await open(tester, installer: installer);
      expect(_key('agents-restart'), findsNothing);
      // Nothing to compare in this build: only its version (not «Up to
      // date»), no button, and the source behind «Advanced».
      await show(tester, 'agents-plugin');
      expect(_key('agents-plugin-state'), findsNothing);
      expect(_key('agents-update'), findsNothing);
      expect(_key('agents-update-open'), findsNothing);
      expect(_key('agents-plugin-source'), findsNothing);
      await show(tester, 'agents-advanced');
      await _tap(tester, 'agents-advanced');
      await show(tester, 'agents-plugin-source');
      await tester.enterText(
        _key('agents-plugin-source'),
        'https://forge.invalid/agents.git',
      );
      await tester.enterText(_key('agents-plugin-ref'), _sha);
      await tester.pumpAndSettle();
      // Another commit was written: the one button offers it.
      await show(tester, 'agents-plugin-state');
      expect(
        text(tester, 'agents-plugin-state'),
        es.agtPluginNewer(_sha.substring(0, 12)),
      );
      await show(tester, 'agents-update');
      await _tap(tester, 'agents-update');
      expect(
        find.text(
          es.agtUpdateConfirmBody(
            'https://forge.invalid/agents.git',
            _sha.substring(0, 12),
          ),
        ),
        findsOneWidget,
      );
      expect(installer.updated, isEmpty);
      await _tap(tester, 'agents-update-confirm');
      expect(installer.updated.single.ref, _sha);
      expect(installer.asked, isEmpty);
      await show(tester, 'agents-update-result');
      expect(text(tester, 'agents-update-result'), es.agtUpdated);
      // Installed from here: nothing more to offer.
      expect(_key('agents-update'), findsNothing);
      expect(text(tester, 'agents-plugin-state'), es.agtPluginCurrent);
      await tester.scrollUntilVisible(
        _key('agents-restart'),
        -200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text(es.agtRestartPendingVersion('1.2.0')), findsOneWidget);
      // Restarted on the server: «Check again» reads the status too.
      server.bridge = const ConsoleAgentsBridgeStatus(
        ConsoleAgentsBridgeState.ready,
        service: ConsoleAgentsBridgeService.ready,
        mode: ConsoleAgentsMode.personal,
        pluginVersion: '1.2.0',
        installedVersion: '1.2.0',
        restartRequired: false,
      );
      await show(tester, 'agents-check-again');
      await _tap(tester, 'agents-check-again');
      expect(_key('agents-restart'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a plugin from before the personal mode offers its update at '
        'once; a server that says it is shared does not', (tester) async {
      server.bridge = const ConsoleAgentsBridgeStatus(
        ConsoleAgentsBridgeState.ready,
        service: ConsoleAgentsBridgeService.ready,
        statesMode: false,
        pluginVersion: '1.0.0',
      );
      await open(tester);
      await show(tester, 'agents-plugin-old');
      await show(tester, 'agents-update');
      await tester.pumpWidget(const SizedBox.shrink());

      server.bridge = const ConsoleAgentsBridgeStatus(
        ConsoleAgentsBridgeState.ready,
        service: ConsoleAgentsBridgeService.ready,
        pluginVersion: '1.1.0',
      );
      await open(tester);
      await show(tester, 'agents-shared-server');
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -600));
      await tester.pumpAndSettle();
      expect(_key('agents-plugin'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    // 1.5.0 on a phone: with the plugin 1.2.0 on the server and a build of
    // 1.2.1, «Update» opened with both fields empty and the button off.
    // Updating needs nothing typed: the build's source is filled in, one tap
    // confirms with the repository and the short commit named. Leaving and
    // coming back, and another connection, keep it so.
    group('«Update» with the build\'s source', () {
      const repo = 'https://forge.invalid/agents.git';
      final built = ConsoleAgentsPluginSource(repo, _sha);
      const at120 = ConsoleAgentsBridgeStatus(
        ConsoleAgentsBridgeState.ready,
        service: ConsoleAgentsBridgeService.ready,
        mode: ConsoleAgentsMode.personal,
        pluginVersion: '1.2.0',
        installedVersion: '1.2.0',
        restartRequired: false,
      );

      Future<void> openBuilt(
        WidgetTester tester,
        SavedConnection connection,
        ConsoleAgentsInstaller installer,
      ) async {
        _phone(tester);
        await tester.pumpWidget(
          _app(
            AgentsSettingsScreen(
              connection: connection,
              hub: server.hub(),
              installer: installer,
              pluginBuild: built,
              pluginBuildVersion: '1.2.1',
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      bool updateEnabled(WidgetTester tester) =>
          tester.widget<FilledButton>(_key('agents-update')).onPressed != null;

      Future<void> expectFilled(WidgetTester tester) async {
        await show(tester, 'agents-advanced');
        await _tap(tester, 'agents-advanced');
        await show(tester, 'agents-plugin-source');
        expect(
          tester
              .widget<TextField>(_key('agents-plugin-source'))
              .controller!
              .text,
          repo,
        );
        expect(
          tester.widget<TextField>(_key('agents-plugin-ref')).controller!.text,
          _sha,
        );
        expect(find.textContaining(es.agtSourceNone), findsNothing);
      }

      testWidgets('one tap updates; leaving, coming back and another '
          'connection keep the source', (tester) async {
        server.bridge = at120;
        final installer = _Installer(
          () => server.bridge = const ConsoleAgentsBridgeStatus(
            ConsoleAgentsBridgeState.ready,
            service: ConsoleAgentsBridgeService.ready,
            mode: ConsoleAgentsMode.personal,
            pluginVersion: '1.2.0',
            installedVersion: '1.2.1',
            restartRequired: true,
          ),
        );
        await openBuilt(tester, _connection(), installer);
        await show(tester, 'agents-plugin-state');
        expect(text(tester, 'agents-plugin-state'), es.agtPluginNewer('1.2.1'));
        await show(tester, 'agents-update');
        expect(updateEnabled(tester), isTrue);
        // The source is not needed: «Advanced» stays folded.
        expect(_key('agents-plugin-source'), findsNothing);
        expect(find.text(es.agtUpdateSourceMissing), findsNothing);

        await _tap(tester, 'agents-update');
        expect(
          find.text(es.agtUpdateConfirmBody(repo, _sha.substring(0, 12))),
          findsOneWidget,
        );
        await _tap(tester, 'agents-update-confirm');
        expect(installer.updated.single.identifier, repo);
        expect(installer.updated.single.ref, _sha);
        expect(installer.asked, isEmpty);
        await show(tester, 'agents-plugin-state');
        expect(text(tester, 'agents-plugin-state'), es.agtPluginCurrent);
        await expectFilled(tester);

        // Out of the screen and back: installed from here, nothing to offer,
        // the source still there.
        await tester.pumpWidget(const SizedBox.shrink());
        await openBuilt(tester, _connection(), installer);
        await show(tester, 'agents-plugin-state');
        expect(text(tester, 'agents-plugin-state'), es.agtPluginCurrent);
        expect(_key('agents-update'), findsNothing);
        await expectFilled(tester);

        // A new sign-in: the same connection with another key, the screen
        // rebuilt where it is (a new lease, a new body).
        await openBuilt(
          tester,
          SavedConnection(
            id: _connection().id,
            label: 'agents-ui',
            host: 'hermes.example.org',
            port: 8642,
            apiKey: 'k2',
            dashboardUrl: 'https://hermes.example.org',
          ),
          installer,
        );
        await show(tester, 'agents-plugin-state');
        expect(text(tester, 'agents-plugin-state'), es.agtPluginCurrent);
        await expectFilled(tester);

        // Another connection, to a server still on 1.2.0, chosen with the
        // screen open: the same one tap.
        server.bridge = at120;
        final other = SavedConnection(
          id: 'agents-ui-other',
          label: 'agents-ui-other',
          host: 'hermes-b.example.org',
          port: 8642,
          apiKey: 'k',
          dashboardUrl: 'https://hermes-b.example.org',
        );
        await openBuilt(tester, other, installer);
        await show(tester, 'agents-update');
        expect(updateEnabled(tester), isTrue);
        expect(_key('agents-plugin-source'), findsNothing);
        await _tap(tester, 'agents-update');
        await _tap(tester, 'agents-update-confirm');
        expect(installer.updated, hasLength(2));
        expect(installer.updated.last.ref, _sha);
        await tester.pumpWidget(const SizedBox.shrink());
      });

      // The 14050 APK of the morning (built before 641e0248, without the
      // plugin's `--dart-define`) showed «Update» on a plugin 1.2.0 whatever
      // it had to install: tapping it unfolded both fields empty, «none
      // published yet» and the button off. With nothing built in and nothing
      // saved, «Update» is not offered at all. Read from the build itself,
      // nothing injected (the default run has no `--dart-define`).
      testWidgets(
        'with no source built in or saved, «Update» is not offered',
        skip: ConsoleAgentsPluginSource.build().valid,
        (tester) async {
          server.bridge = at120;
          await open(tester);
          await show(tester, 'agents-plugin');
          expect(
            find.descendant(
              of: _key('agents-plugin'),
              matching: find.textContaining('1.2.0'),
            ),
            findsOneWidget,
          );
          expect(find.text(es.agtUpdate), findsNothing);
          expect(_key('agents-update'), findsNothing);
          expect(find.text(es.agtUpdateSourceMissing), findsNothing);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );

      // The APK the phone ran in the afternoon carries the build's source
      // (`CONSOLE_AGENTS_PLUGIN_SOURCE`, `_REF`, `_VERSION`); this reads them
      // as such, nothing injected. Run it with those three `--dart-define`.
      testWidgets(
        'with the source built in, nothing typed: one tap updates, also '
        'over a field saved empty and after a restart of the app',
        tags: 'opt-in',
        skip: !ConsoleAgentsPluginSource.build().valid ||
            ConsoleAgentsPluginSource.buildVersion.isEmpty,
        (tester) async {
          final compiled = ConsoleAgentsPluginSource.build();
          const version = ConsoleAgentsPluginSource.buildVersion;
          // A server older than any build; a field saved empty from before.
          server.bridge = const ConsoleAgentsBridgeStatus(
            ConsoleAgentsBridgeState.ready,
            service: ConsoleAgentsBridgeService.ready,
            mode: ConsoleAgentsMode.personal,
            pluginVersion: '0.0.1',
            installedVersion: '0.0.1',
            restartRequired: false,
          );
          SharedPreferences.setMockInitialValues({
            'saved_connections': [
              jsonEncode({
                'id': _connection().id,
                'label': 'agents-ui',
                'host': 'hermes.example.org',
                'port': 8642,
              }),
            ],
            '${ConsoleAgentsPluginSourceStore.keyPrefix}source_'
                    '${_connection().id}':
                '',
          });
          final installer = _Installer(() {});
          await tester.runAsync(() async {
            const secure = MethodChannel(
              'plugins.it_nomads.com/flutter_secure_storage',
            );
            TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
                .setMockMethodCallHandler(secure, (call) async => null);
            try {
              await ConnectionManager.create(
                await SharedPreferences.getInstance(),
              );
            } finally {
              TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
                  .setMockMethodCallHandler(secure, null);
            }
          });
          await open(tester, installer: installer);
          await show(tester, 'agents-plugin-state');
          expect(text(tester, 'agents-plugin-state'), es.agtPluginNewer(version));
          await show(tester, 'agents-update');
          expect(updateEnabled(tester), isTrue);
          expect(_key('agents-plugin-source'), findsNothing);
          await _tap(tester, 'agents-update');
          expect(
            find.text(
              es.agtUpdateConfirmBody(compiled.identifier, compiled.shortRef),
            ),
            findsOneWidget,
          );
          await _tap(tester, 'agents-update-confirm');
          expect(installer.updated.single.identifier, compiled.identifier);
          expect(installer.updated.single.ref, compiled.ref);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );

      // The app's start removed what was typed here and the commit installed
      // from here (ConnectionManager's prune read `source_<id>` as the id).
      testWidgets('a source of one\'s own outlives a restart of the app', (
        tester,
      ) async {
        const mine = 'fedcba9876543210fedcba9876543210fedcba98';
        server.bridge = at120;
        final installer = _Installer(
          () => server.bridge = const ConsoleAgentsBridgeStatus(
            ConsoleAgentsBridgeState.ready,
            service: ConsoleAgentsBridgeService.ready,
            mode: ConsoleAgentsMode.personal,
            pluginVersion: '1.2.0',
            installedVersion: '1.2.0',
            restartRequired: true,
          ),
        );
        Future<void> openOwn() async {
          _phone(tester);
          await tester.pumpWidget(
            _app(
              AgentsSettingsScreen(
                connection: _connection(),
                hub: server.hub(),
                installer: installer,
                pluginBuild: ConsoleAgentsPluginSource('', ''),
                pluginBuildVersion: '',
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        await openOwn();
        await show(tester, 'agents-advanced');
        await _tap(tester, 'agents-advanced');
        await show(tester, 'agents-plugin-source');
        await tester.enterText(_key('agents-plugin-source'), repo);
        await tester.enterText(_key('agents-plugin-ref'), mine);
        await tester.pumpAndSettle();
        await show(tester, 'agents-update');
        await _tap(tester, 'agents-update');
        await _tap(tester, 'agents-update-confirm');
        expect(installer.updated.single.ref, mine);
        await tester.pumpWidget(const SizedBox.shrink());

        // The app starts again with this connection saved.
        await tester.runAsync(() async {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setStringList('saved_connections', [
            jsonEncode({
              'id': _connection().id,
              'label': 'agents-ui',
              'host': 'hermes.example.org',
              'port': 8642,
            }),
          ]);
          const secure = MethodChannel(
            'plugins.it_nomads.com/flutter_secure_storage',
          );
          TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(secure, (call) async => null);
          try {
            await ConnectionManager.create(prefs);
          } finally {
            TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
                .setMockMethodCallHandler(secure, null);
          }
        });

        await openOwn();
        // Installed from here: nothing offered again.
        await show(tester, 'agents-plugin-state');
        expect(text(tester, 'agents-plugin-state'), es.agtPluginCurrent);
        expect(_key('agents-update'), findsNothing);
        await show(tester, 'agents-advanced');
        await _tap(tester, 'agents-advanced');
        await show(tester, 'agents-plugin-source');
        expect(
          tester
              .widget<TextField>(_key('agents-plugin-source'))
              .controller!
              .text,
          repo,
        );
        expect(
          tester.widget<TextField>(_key('agents-plugin-ref')).controller!.text,
          mine,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      });
    });

    testWidgets('an agent the server only offers with «everything» says so '
        'and is switched on only after a confirmation', (tester) async {
      _phone(tester);
      server.agents = [
        _agent(
          'gemini',
          enabled: false,
          modes: [AgentPermissions.full],
          reason: AgentUnavailableReason.disabled,
        ),
        _agent('claude'),
      ];
      await tester.pumpWidget(
        _app(
          AgentsSettingsScreen(connection: _connection(), hub: server.hub()),
        ),
      );
      await tester.pumpAndSettle();
      await _detail(tester, 'gemini');
      expect(find.textContaining(es.agtPermFullOnly), findsOneWidget);
      expect(find.textContaining(es.agtPermLimited), findsNothing);

      await _tap(tester, 'agents-switch-gemini');
      expect(find.text(es.agtNoAskTitle('gemini')), findsOneWidget);
      expect(find.text(es.agtNoAskBody('gemini')), findsOneWidget);
      await tester.tap(find.text(es.commonCancel));
      await tester.pumpAndSettle();
      expect(server.calls, isEmpty);

      await _tap(tester, 'agents-switch-gemini');
      await _tap(tester, 'agents-no-ask-confirm');
      expect(server.calls, ['agents.set gemini true']);
      // Off again, and an agent that asks: no question either way.
      await _tap(tester, 'agents-switch-gemini');
      await _close(tester);
      await _detail(tester, 'claude');
      await _tap(tester, 'agents-switch-claude');
      await _tap(tester, 'agents-switch-claude');
      await _close(tester);
      expect(server.calls, [
        'agents.set gemini true',
        'agents.set gemini false',
        'agents.set claude false',
        'agents.set claude true',
      ]);
      expect(find.byKey(const ValueKey('agents-no-ask-confirm')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('an agent\'s own rules are said under the mode, except in '
        '«Everything»', (tester) async {
      _phone(tester);
      server.agents = [
        _agent('claude'),
        _agent('codex', preapprovedRules: true),
        _agent('opencode', enabled: false, preapprovedRules: true),
      ];
      await tester.pumpWidget(
        _app(
          AgentsSettingsScreen(connection: _connection(), hub: server.hub()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        _key('agents-preapproved-codex'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('codex: ${es.agtPreapprovedRules}'), findsOneWidget);
      expect(_key('agents-preapproved-claude'), findsNothing);
      expect(_key('agents-preapproved-opencode'), findsNothing);

      await _tap(tester, 'agents-permission-edits');
      expect(_key('agents-preapproved-codex'), findsOneWidget);
      await _tap(tester, 'agents-permission-full');
      await _tap(tester, 'agents-full-confirm');
      expect(_key('agents-preapproved-codex'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    // Plugin 1.2.1 on a phone: «Permissions» showed «Ask» while threads are
    // born in «Everything». The screen says what each mode covers, and the
    // mode read is never sent back unless the person changes it (sending
    // the `ask` read saves it and threads would ask).
    testWidgets('«Permissions»: threads in «Everything» by default, the '
        'chats\' mode apart and never sent unless chosen', (tester) async {
      _phone(tester);
      server.agents = [_agent('claude'), _agent('codex', preapprovedRules: true)];
      server.settings = const ConsoleAgentsSettings(
        permissions: AgentPermissions.ask,
        threadPermissions: AgentPermissions.full,
        permissionsSaved: false,
        defaultCwd: '/srv/projects/app',
      );
      await tester.pumpWidget(
        _app(
          AgentsSettingsScreen(connection: _connection(), hub: server.hub()),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> show(String key) async {
        await tester.scrollUntilVisible(
          _key(key),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
      }

      // A note's key is on its padding.
      String text(String key) => tester
          .widget<Text>(
            find.descendant(of: _key(key), matching: find.byType(Text)),
          )
          .data!;
      AgentPermissions? selected() => tester
          .widget<HermesSegmentedControl<AgentPermissions?>>(
            _key('agents-permissions'),
          )
          .value;

      await show('agents-thread-permissions');
      expect(
        text('agents-thread-permissions'),
        es.agtPermThreadsDefault(es.agtPermFull),
      );
      await show('agents-permissions-chats');
      expect(text('agents-permissions-chats'), es.agtPermChats);
      // Nothing chosen yet: no mode marked, and what loose chats use said.
      expect(selected(), isNull);
      await show('agents-permission-help');
      expect(
        text('agents-permission-help'),
        es.agtPermChatsUnset(es.agtPermAsk),
      );
      // Threads do not ask: an agent's own rules are not said.
      expect(_key('agents-preapproved-codex'), findsNothing);

      // A change of folder sends no `permissions`.
      await show('agents-clear-folder');
      await _tap(tester, 'agents-clear-folder');
      expect(server.calls, ['settings.set null null']);
      expect(selected(), isNull);
      await show('agents-thread-permissions');
      expect(
        text('agents-thread-permissions'),
        es.agtPermThreadsDefault(es.agtPermFull),
      );

      // «Ask», chosen: sent, and threads follow it as the server answers.
      await _tap(tester, 'agents-permission-ask');
      expect(server.calls.last, 'settings.set ask null');
      expect(selected(), AgentPermissions.ask);
      await show('agents-thread-permissions');
      expect(
        text('agents-thread-permissions'),
        es.agtPermThreads(es.agtPermAsk),
      );
      await show('agents-preapproved-codex');
      // The mode already chosen is not sent again.
      await _tap(tester, 'agents-permission-ask');
      expect(server.calls, hasLength(2));

      await _tap(tester, 'agents-permission-edits');
      expect(server.calls.last, 'settings.set edits null');
      await show('agents-thread-permissions');
      expect(
        text('agents-thread-permissions'),
        es.agtPermThreads(es.agtPermEdits),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });

    // R1 (v22 «muro de logos», option A chosen by el propietario; 14054 audit:
    // agents_settings_screen.dart:966-979, 1167-1177): a wall of the
    // agents' logos, three a row, ready first and the ones not installed
    // faded; a line that counts them; the switch and the commands in a
    // detail opened from the logo, never in the list.
    testWidgets('a wall of logos; the commands only in an agent\'s detail', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(
        _app(
          AgentsSettingsScreen(connection: _connection(), hub: server.hub()),
        ),
      );
      await tester.pumpAndSettle();
      final tiles = [
        for (final id in const ['claude', 'codex', 'opencode'])
          _key('agents-settings-agent-$id'),
      ];
      for (final tile in tiles) {
        expect(tile, findsOneWidget);
        final mark = tester.widget<AgentMark>(
          find.descendant(of: tile, matching: find.byType(AgentMark)),
        );
        expect(mark.size, 48);
      }
      // Three in a row, in the order: ready, needs attention, not installed.
      final tops = {for (final t in tiles) tester.getTopLeft(t).dy};
      expect(tops, hasLength(1));
      final lefts = [for (final t in tiles) tester.getTopLeft(t).dx];
      expect(lefts, orderedEquals([...lefts]..sort()));
      // The one not installed is faded (38 %).
      expect(
        tester.widget<Opacity>(_key('agents-wall-fade-opencode')).opacity,
        closeTo(0.38, 0.001),
      );
      expect(
        tester.widget<Opacity>(_key('agents-wall-fade-claude')).opacity,
        1,
      );
      expect(
        find.descendant(
          of: _key('agents-wall-summary'),
          matching: find.text(es.agtWallReady(1)),
        ),
        findsOneWidget,
      );
      expect(find.text(es.agtWallMissing(1)), findsOneWidget);
      // No switch nor command on the wall.
      for (final key in const [
        'agents-switch-claude',
        'agents-login-codex',
        'agents-install-opencode',
      ]) {
        expect(_key(key), findsNothing, reason: key);
      }
      await _detail(tester, 'codex');
      expect(_key('agents-detail-codex'), findsOneWidget);
      expect(
        find.descendant(
          of: _key('agents-detail-codex'),
          matching: _key('agents-login-codex'),
        ),
        findsOneWidget,
      );
      await _close(tester);
      expect(_key('agents-detail-codex'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a read-only connection changes nothing', (tester) async {
      _phone(tester);
      await tester.pumpWidget(
        _app(
          AgentsSettingsScreen(
            connection: _connection(readOnly: true),
            hub: server.hub(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _detail(tester, 'claude');
      await tester.tap(_key('agents-switch-claude'), warnIfMissed: false);
      await tester.pumpAndSettle();
      await _close(tester);
      await tester.scrollUntilVisible(
        _key('agents-permission-full'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(_key('agents-permission-full'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.text(es.agtFullTitle), findsNothing);
      expect(server.calls, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('«Talk to» on a new chat', () {
    Widget chat(ConsoleAgentsDirectory directory, List<String> taken) => _app(
      Scaffold(
        body: AgentTalkToChip(
          connection: _connection(),
          directory: directory,
          folder: '/srv/projects/app',
          takeDraft: () {
            taken.add('taken');
            return 'revisa los tests';
          },
        ),
      ),
    );

    testWidgets('without an agent switched on the chat is as before', (
      tester,
    ) async {
      server.agents = [_agent('codex', enabled: false)];
      await tester.pumpWidget(
        chat(ConsoleAgentsDirectory(hub: server.hub()), []),
      );
      await tester.pumpAndSettle();
      expect(_key('agents-talk-to'), findsNothing);
    });

    testWidgets('a signed-out agent says how to sign in, can be checked '
        'again and still be chosen', (tester) async {
      _phone(tester);
      server.agents = [_signedOut('claude')];
      final hub = server.hub();
      await tester.pumpWidget(chat(ConsoleAgentsDirectory(hub: hub), []));
      await tester.pumpAndSettle();
      await _tap(tester, 'agents-talk-to');
      expect(_key('agent-pick-copy-login-claude'), findsOneWidget);
      expect(find.text(es.agtNextSignIn), findsOneWidget);
      await _tap(tester, 'agent-pick-check-again');
      expect(server.refreshes, 1);
      await _tap(tester, 'agent-pick-claude');
      await _tap(tester, 'agent-pick-start');
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
      expect(server.calls, ['session.create claude /srv/projects/app']);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });

    testWidgets('on a shared server the sign-in command is not offered', (
      tester,
    ) async {
      _phone(tester);
      server
        ..bridge = const ConsoleAgentsBridgeStatus(
          ConsoleAgentsBridgeState.ready,
          service: ConsoleAgentsBridgeService.ready,
        )
        ..agents = [_signedOut('claude')];
      await tester.pumpWidget(
        chat(ConsoleAgentsDirectory(hub: server.hub()), []),
      );
      await tester.pumpAndSettle();
      await _tap(tester, 'agents-talk-to');
      expect(_key('agent-pick-copy-login-claude'), findsNothing);
      expect(find.text(es.agtNextSignInShared), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });

    testWidgets('at the server\'s limit the notice leads to the sessions', (
      tester,
    ) async {
      _phone(tester);
      server.createError = const ConsoleAgentsRpcException(
        method: 'session.create',
        code: -32000,
        reason: ConsoleAgentsRpcReason.limit,
        message: 'too many sessions; delete some first',
      );
      final taken = <String>[];
      final hub = server.hub();
      await tester.pumpWidget(chat(ConsoleAgentsDirectory(hub: hub), taken));
      await tester.pumpAndSettle();
      await _tap(tester, 'agents-talk-to');
      await _tap(tester, 'agent-pick-claude');
      await _tap(tester, 'agent-pick-start');
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
      expect(find.text(es.acpLimit), findsOneWidget);
      expect(taken, isEmpty, reason: 'the draft stays in the chat');

      await tester.tap(find.text(es.agtSeeSessions));
      await tester.pumpAndSettle();
      expect(find.byType(ServerAgentsScreen), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(hub.liveClientCount, 0);
    });

    testWidgets('choosing an agent creates its thread and moves the draft '
        'there, sending nothing', (tester) async {
      _phone(tester);
      final taken = <String>[];
      final hub = server.hub();
      await tester.pumpWidget(chat(ConsoleAgentsDirectory(hub: hub), taken));
      await tester.pumpAndSettle();
      await _tap(tester, 'agents-talk-to');
      expect(_key('agent-pick-hermes'), findsOneWidget);
      expect(_key('agent-pick-codex'), findsNothing, reason: 'switched off');
      await _tap(tester, 'agent-pick-hermes');
      expect(server.calls, isEmpty);
      expect(taken, isEmpty);

      await _tap(tester, 'agents-talk-to');
      await _tap(tester, 'agent-pick-claude');
      await _tap(tester, 'agent-pick-start');
      // `AgentThreadController.create` awaits a stream cancel, whose future
      // belongs to the real event loop.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
      expect(server.calls, ['session.create claude /srv/projects/app']);
      expect(find.byType(AgentThreadScreen), findsOneWidget);
      expect(taken, ['taken']);
      expect(find.text('revisa los tests'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(hub.liveClientCount, 0);
    });
  });

  group('agent threads among the conversations', () {
    const secureChannel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );

    Future<void> pump(
      WidgetTester tester,
      ConsoleAgentsDirectory? directory,
    ) async {
      TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(secureChannel, (call) async => null);
      addTearDown(
        () => TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(secureChannel, null),
      );
      _phone(tester);
      final prefs = await SharedPreferences.getInstance();
      final manager = await ConnectionManager.create(prefs);
      final aggregate = GlobalActivityAggregate.inMemory();
      addTearDown(aggregate.dispose);
      final dashboard = DashboardClient(
        host: 'hermes.example.org',
        useHttps: true,
        manualToken: 'dashboard-token',
        httpClientOverride: MockClient((request) async {
          if (request.url.path != '/api/sessions') {
            return http.Response('{}', 404);
          }
          return http.Response(
            jsonEncode({
              'sessions': [
                {
                  'id': 's1',
                  '_lineage_root_id': 's1',
                  'title': 'Chat de Hermes',
                  'preview': '',
                  'model': 'm',
                  'source': 'cli',
                  'message_count': 4,
                  'is_active': false,
                  'started_at': 10,
                  'ended_at': 19,
                  'last_active': 20,
                  'archived': false,
                  'profile': 'default',
                },
              ],
              'total': 1,
              'limit': 50,
              'offset': 0,
            }),
            200,
          );
        }),
      );
      final gateway = testApiClient(
        baseUrl: 'http://127.0.0.1:8642',
        connectionId: 'agents-ui',
        httpClient: MockClient((request) async => http.Response('{}', 200)),
      );
      final repository = SessionRepository(dashboard, gateway);
      addTearDown(() {
        repository.close();
        dashboard.close();
      });
      await tester.pumpWidget(
        _app(
          SessionListScreen(
            clockOverride: _listNow,
            connection: _connection(),
            connManager: manager,
            clientOverride: gateway,
            repositoryOverride: repository,
            globalActivityOverride: aggregate,
            agentsDirectory: directory,
          ),
        ),
      );
      for (var i = 0; i < 80; i++) {
        await tester.pump(const Duration(milliseconds: 25));
      }
    }

    testWidgets('without agents the list is as before', (tester) async {
      await pump(tester, null);
      expect(find.text('Chat de Hermes'), findsOneWidget);
      expect(_key('agent-chat-${_thread['id']}'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a thread is listed with its agent’s label, and is renamed '
        'and deleted there', (tester) async {
      final hub = server.hub();
      await pump(tester, ConsoleAgentsDirectory(hub: hub));
      final row = _key('agent-chat-${_thread['id']}');
      expect(find.text('Chat de Hermes'), findsOneWidget);
      expect(row, findsOneWidget);
      expect(
        _key('session-agent-badge-console-agent:${_thread['id']}'),
        findsOneWidget,
      );
      expect(hub.liveClientCount, 1, reason: 'kept for the next refresh');

      Future<void> settle() async {
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      await tester.longPress(row);
      await settle();
      await tester.tap(_key('agent-chat-rename'));
      await settle();
      await tester.enterText(_key('agent-rename-field'), 'Otro nombre');
      await tester.pump();
      await tester.tap(_key('agent-rename-save'));
      await settle();
      expect(server.calls, ['session.rename Otro nombre']);
      expect(find.text('Otro nombre'), findsOneWidget);

      server.calls.clear();
      await tester.longPress(row);
      await settle();
      await tester.tap(_key('agent-chat-delete'));
      await settle();
      expect(server.calls, isEmpty, reason: 'asked first');
      await tester.tap(_key('agent-chat-delete-confirm'));
      await settle();
      expect(server.calls, ['session.delete ${_thread['id']}']);
      expect(row, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(hub.liveClientCount, 0, reason: 'let go with the list');
    });
  });
}

/// L11: the list's clock at its fixtures' time. Closed chats older than a
/// week on that clock fold into «Terminados»; these rows are recent there.
DateTime _listNow() => DateTime.fromMillisecondsSinceEpoch(3600 * 1000);
