// Console Agents screens without a network: a client whose connection has
// no usable Bearer (it fails at once, no socket, no timers) and events fed
// through `debugApplyLive`. The wire itself is covered by
// agent_thread_controller_test.dart against the fake service.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_thread_controller.dart';
import 'package:hermes_android/core/console_agents/console_agents_client.dart';
import 'package:hermes_android/core/console_agents/console_agents_endpoint.dart';
import 'package:hermes_android/core/console_agents/console_agents_hub.dart';
import 'package:hermes_android/core/console_agents/console_agents_models.dart';
import 'package:hermes_android/core/console_agents/ui/agent_picker_sheet.dart';
import 'package:hermes_android/core/console_agents/ui/agent_thread_screen.dart';
import 'package:hermes_android/core/console_agents/ui/agents_url_field.dart';
import 'package:hermes_android/core/console_agents/ui/remote_access_setup_screen.dart';
import 'package:hermes_android/core/console_agents/ui/server_agents_screen.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';

Widget _app(Widget home) => MaterialApp(
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  locale: const Locale('es'),
  theme: AppTheme.hermesRedDark,
  home: home,
);

ConsoleAgentsClient _offlineClient() => ConsoleAgentsClient(
  endpoint: ConsoleAgentsEndpoint.parse('http://127.0.0.1:9'),
  bearer: ({bool forceRefresh = false}) async => null,
);

const _session = {
  'id': 'cas_AAAAAAAAAAAAAAAAAAAAAA',
  'agent': 'opencode',
  'cwd': '/srv/projects/app',
  'title': 'Arreglar tests',
  'agent_session': 'ses_1',
  'model': 'Big Pickle',
  'state': 'idle',
  'created_at': 1700000000.0,
  'updated_at': 1700000001.0,
  'last_seq': 0,
};

/// Records the session calls; opens no socket.
class _RecordingClient extends ConsoleAgentsClient {
  _RecordingClient()
    : super(
        endpoint: ConsoleAgentsEndpoint.parse('http://127.0.0.1:9'),
        bearer: ({bool forceRefresh = false}) async => null,
      );

  final List<String> calls = [];

  @override
  void start() {}

  List<ConsoleAgent> agents = const [];
  final List<bool> refreshes = [];

  @override
  Future<List<ConsoleAgent>> listAgents({bool refresh = false}) async {
    refreshes.add(refresh);
    return agents;
  }

  @override
  Future<List<AgentSession>> listSessions({
    String? agent,
    String? cwd,
    double? before,
    int? limit,
  }) async => [AgentSession.fromJson(_session)!];

  @override
  Future<AgentSession?> rename(String session, String title) async {
    calls.add('rename $title');
    return AgentSession.fromJson(_session)!.copyWith(title: title);
  }

  @override
  Future<void> setModel(String session, String model) async =>
      calls.add('set_model $model');

  @override
  Future<void> deleteSession(String session) async =>
      calls.add('delete $session');

  @override
  Future<({AgentSession session, List<AgentEvent> events})> createSession({
    required String agent,
    required String cwd,
    String? title,
    String? account,
  }) async {
    calls.add('create $agent $cwd${account == null ? '' : ' $account'}');
    return (
      session: AgentSession.fromJson({
        ..._session,
        'id': 'cas_BBBBBBBBBBBBBBBBBBBBBB',
        'title': 'El nuevo',
      })!,
      events: <AgentEvent>[],
    );
  }
}

AgentEvent _e(int seq, String type, Map<String, dynamic> payload) => AgentEvent(
  sessionId: _session['id']! as String,
  seq: seq,
  type: type,
  payload: payload,
);

void main() {
  // R10 of the 14054 audit (agent_thread_screen.dart:278): no AppBar, the
  // header language of Hermes' chat (v34 agentTop: a round back button, the
  // title in a pill, round buttons on the right).
  testWidgets('the header is Hermes\', not an AppBar', (tester) async {
    final client = _offlineClient();
    final controller = AgentThreadController.open(
      client,
      AgentSession.fromJson(_session)!,
    );
    await tester.pump();
    await tester.pumpWidget(
      _app(AgentThreadScreen(controller: controller, ownsController: false)),
    );
    await tester.pump();
    expect(find.byType(AppBar), findsNothing);
    final header = find.byKey(const ValueKey('agent-thread-header'));
    expect(header, findsOneWidget);
    final pill = find.byKey(const ValueKey('agent-thread-title'));
    expect(
      find.descendant(of: pill, matching: find.text('Arreglar tests')),
      findsOneWidget,
    );
    // The title is not a giant one: the chat's own size.
    final title = tester.widget<Text>(
      find.descendant(of: pill, matching: find.text('Arreglar tests')),
    );
    expect(title.style?.fontSize, lessThanOrEqualTo(16));
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    await client.dispose();
  });

  testWidgets('approval cards offer only «once» and «deny»; login is shown', (
    tester,
  ) async {
    final client = _offlineClient();
    final controller = AgentThreadController.open(
      client,
      AgentSession.fromJson(_session)!,
    );
    await tester.pump();
    controller.debugApplyLive([
      _e(1, 'user.message', {'id': 'other-device', 'text': 'Corre los tests'}),
      _e(2, 'turn.start', {}),
      _e(3, 'tool.start', {
        'tool_id': 't1',
        'name': 'terminal',
        'detail': 'flutter test',
      }),
      _e(4, 'approval.request', {
        'request_id': 'acp-1',
        'title': 'Run this command?',
        'command': 'flutter test',
        'choices': ['deny', 'once', 'always'],
        'cwd': '/srv/projects/app',
      }),
      _e(5, 'approval.request', {
        'request_id': 'acp-2',
        'title': 'Delete build?',
        'command': 'rm -rf build',
        'choices': ['deny'],
        'cwd': '/srv/projects/app',
      }),
      _e(6, 'session.error', {
        'message': 'not signed in',
        'kind': 'signed_out',
        'login': 'opencode auth login',
      }),
    ]);
    await tester.pumpWidget(
      _app(AgentThreadScreen(controller: controller, ownsController: false)),
    );
    await tester.pump();

    expect(find.text('Arreglar tests'), findsOneWidget);
    expect(
      find.textContaining('Corre los tests', findRichText: true),
      findsWidgets,
    );

    final full = find.byKey(const ValueKey('agent-approval-acp-1'));
    final denyOnly = find.byKey(const ValueKey('agent-approval-acp-2'));
    expect(full, findsOneWidget);
    expect(denyOnly, findsOneWidget);
    expect(
      find.descendant(of: full, matching: find.text('Permitir una vez')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: full, matching: find.text('Denegar')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: denyOnly,
        matching: find.byKey(const ValueKey('agent-approval-once')),
      ),
      findsNothing,
    );
    expect(find.textContaining('always'), findsNothing);
    // Signed out: the text names the sign-in step (empty HOME, env -i from
    // /, never -H) and quotes the agent's `login` inside it; no block to
    // copy and paste on its own as the service account (DESPLIEGUE.md
    // condition 7).
    final signedOut = find.byKey(const ValueKey('agent-notice-signed-out'));
    expect(signedOut, findsOneWidget);
    final notice = tester.widget<Text>(signedOut).data!;
    expect(notice, contains('opencode auth login'));
    expect(notice, contains('env -i'));
    expect(notice, contains('sudo -u console-agents -H'));
    expect(notice, contains('DESPLIEGUE.md'));
    expect(
      find.byWidgetPredicate(
        (w) => w is SelectableText && (w.data ?? '').contains('auth login'),
      ),
      findsNothing,
    );
    for (final locale in Strings.supportedLocales) {
      final text = lookupStrings(locale).acpSignedOut('opencode auth login');
      for (final token in [
        'opencode auth login',
        'env -i',
        'sudo -u console-agents -H',
        'DESPLIEGUE.md',
      ]) {
        expect(text, contains(token), reason: '$locale: $token');
      }
    }

    // The connection cannot reach agents (no Bearer for this auth mode).
    expect(
      find.byKey(const ValueKey('agent-connection-banner')),
      findsOneWidget,
    );
    expect(
      find.textContaining('no puede usar los agentes del servidor'),
      findsOneWidget,
    );

    // Running turn: Stop is offered.
    expect(find.byKey(const ValueKey('agent-stop')), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    await client.dispose();
  });

  // The notice sends the person to step 2 of the remote access steps: it
  // opens them there, and says why instead of «the plugin is missing».
  for (final (origin, event) in [
    ('session.error', {'kind': 'signed_out', 'login': 'opencode auth login'}),
    (
      'turn.end',
      {'outcome': 'error', 'signed_out': true, 'login': 'opencode auth login'},
    ),
  ]) {
    testWidgets('signed out ($origin): a button opens the setup steps at '
        'the sign-in step', (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final es = StringsEs();
      final client = _RecordingClient();
      final controller = AgentThreadController.open(
        client,
        AgentSession.fromJson(_session)!,
      );
      await tester.pump();
      controller.debugApplyLive([_e(1, origin, event)]);
      await tester.pumpWidget(
        _app(AgentThreadScreen(controller: controller, ownsController: false)),
      );
      await tester.pump();

      final open = find.byKey(const ValueKey('agent-signed-out-setup'));
      expect(open, findsOneWidget);
      expect(
        find.descendant(
          of: open,
          matching: find.text(es.acpSignedOutOpenSteps),
        ),
        findsOneWidget,
      );
      await tester.tap(open);
      await tester.pumpAndSettle();

      expect(find.byType(RemoteAccessSetupScreen), findsOneWidget);
      final state = tester.widget<Text>(
        find.byKey(const ValueKey('agents-setup-state')),
      );
      expect(state.data, es.acpSetupSignedOutState);
      expect(find.text(es.acpPluginMissing), findsNothing);
      // At the sign-in step: its heading is at the top of the page, the
      // first step is scrolled away.
      final page = tester.getRect(find.byKey(const ValueKey('agents-setup')));
      final login = tester.getRect(find.text(es.acpSetupStepLogin));
      expect(login.top, inInclusiveRange(page.top - 1, page.top + 48));
      expect(
        tester.getRect(find.text(es.acpSetupStepPtrace)).bottom,
        lessThanOrEqualTo(page.top),
      );
      // «Check again» asks about the plugin, which a thread does not wait
      // on: here it would do nothing, so it is not offered.
      expect(
        find.byKey(const ValueKey('agents-setup-check-again')),
        findsNothing,
      );

      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      expect(find.byType(RemoteAccessSetupScreen), findsNothing);
      expect(find.byType(AgentThreadScreen), findsOneWidget);
      expect(client.calls, isEmpty, reason: 'reading the steps sends nothing');

      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      await client.dispose();
    });
  }

  testWidgets('a server of one’s own: one sign-in card per message, the '
      'command to copy, «Check again», and the conversation stays', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final es = StringsEs();
    ConsoleAgent claude({bool? signedIn, bool available = true}) =>
        ConsoleAgent(
          id: 'opencode',
          label: 'OpenCode',
          kind: 'builtin',
          custom: false,
          program: 'opencode',
          installed: true,
          login: 'opencode auth login',
          install: '',
          mark: 'opencode',
          continues: true,
          asksChecked: true,
          signedIn: signedIn,
          available: available,
          reason: signedIn == false ? AgentUnavailableReason.signedOut : null,
        );
    final client = _RecordingClient()
      ..agents = [claude(signedIn: false, available: false)];
    final controller = AgentThreadController.open(
      client,
      AgentSession.fromJson(_session)!,
    );
    await tester.pump();
    controller.debugApplyLive([
      _e(1, 'user.message', {'id': 'a', 'text': 'Corre los tests'}),
      _e(2, 'session.error', {
        'kind': 'signed_out',
        'login': 'opencode auth login',
      }),
      _e(3, 'turn.end', {
        'outcome': 'error',
        'signed_out': true,
        'login': 'opencode auth login',
      }),
    ]);
    await tester.pumpWidget(
      _app(
        AgentThreadScreen(
          controller: controller,
          ownsController: false,
          sharedServer: false,
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('agent-signed-out-card')), findsOneWidget);
    expect(find.text(es.agtSignedOutBody), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (w) => w is SelectableText && w.data == 'opencode auth login',
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('agent-signed-out-setup')), findsNothing);
    // The conversation is there and can go on.
    expect(
      find.textContaining('Corre los tests', findRichText: true),
      findsWidgets,
    );
    expect(find.byKey(const ValueKey('agent-composer')), findsOneWidget);

    Future<void> check(String expected) async {
      await tester.tap(find.byKey(const ValueKey('agent-signed-out-check')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 800));
      expect(find.text(expected), findsOneWidget);
    }

    await check(es.agtStillSignedOut);
    client.agents = [claude(signedIn: true)];
    await check(es.agtSignedInAgain);
    // An agent that cannot say so is not claimed to be signed in.
    client.agents = [claude()];
    await check(es.agtSignInUnverified);
    expect(client.refreshes, [true, true, true]);
    expect(client.calls, isEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    await client.dispose();
  });

  testWidgets('a message over the limit is refused on the phone', (
    tester,
  ) async {
    final client = _offlineClient();
    final controller = AgentThreadController.open(
      client,
      AgentSession.fromJson(_session)!,
    );
    controller.debugApplyLive(const []);
    await tester.pumpWidget(
      _app(AgentThreadScreen(controller: controller, ownsController: false)),
    );
    await tester.enterText(
      find.byKey(const ValueKey('agent-composer')),
      'x' * (consoleAgentsDefaultMaxTextBytes + 1),
    );
    await tester.tap(find.byKey(const ValueKey('agent-send')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('demasiado largo'), findsOneWidget);
    expect(controller.items, isEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    await client.dispose();
  });

  testWidgets('thread menus: a model is picked, a command is written in the '
      'composer, a rename needs a title', (tester) async {
    final client = _RecordingClient();
    final controller = AgentThreadController.open(
      client,
      AgentSession.fromJson(_session)!,
    );
    await tester.pump();
    controller.debugApplyLive([
      _e(1, 'session.models', {
        'options': [
          {'id': 'big', 'label': 'Big Pickle'},
          {'id': 'small', 'label': 'Small'},
        ],
      }),
      _e(2, 'session.commands', {
        'commands': [
          {'name': 'review', 'description': 'Review the diff'},
        ],
      }),
    ]);
    await tester.pumpWidget(
      _app(AgentThreadScreen(controller: controller, ownsController: false)),
    );
    await tester.pump();
    final es = StringsEs();

    await tester.tap(find.byKey(const ValueKey('agent-model-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Small'));
    await tester.pumpAndSettle();
    expect(client.calls, ['set_model small']);

    await tester.tap(find.byKey(const ValueKey('agent-commands-menu')));
    await tester.pumpAndSettle();
    expect(find.text('Review the diff'), findsOneWidget);
    await tester.tap(find.text('/review'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('agent-composer')))
          .controller!
          .text,
      '/review ',
    );

    final field = find.byKey(const ValueKey('agent-rename-field'));
    final save = find.byKey(const ValueKey('agent-rename-save'));
    await tester.tap(find.byTooltip(es.acpRenameSession));
    await tester.pumpAndSettle();
    await tester.enterText(field, '   ');
    await tester.pump();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(field, findsOneWidget, reason: 'an empty title is not saved');
    await tester.enterText(field, '  Nuevo nombre ');
    await tester.pump();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(field, findsNothing);
    expect(client.calls, ['set_model small', 'rename Nuevo nombre']);
    expect(find.text('Nuevo nombre'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    await client.dispose();
  });

  testWidgets('session menu: cancelling keeps the thread; only the '
      'confirmation deletes it', (tester) async {
    final client = _RecordingClient();
    await tester.pumpWidget(
      _app(
        ServerAgentsScreen(
          client: client,
          detect: ({bool force = false}) async =>
              const ConsoleAgentsDetection(ConsoleAgentsAvailability.available),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final es = StringsEs();
    final menu = find.byKey(ValueKey('agent-session-menu-${_session['id']}'));

    Future<void> choose(String label) async {
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await choose(es.acpRenameSession);
    await tester.tap(find.text(es.commonCancel));
    await tester.pumpAndSettle();
    await choose(es.commonDelete);
    await tester.tap(find.text(es.commonCancel));
    await tester.pumpAndSettle();
    // Dismissed without an answer.
    await choose(es.commonDelete);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('agent-delete-confirm')), findsNothing);
    expect(client.calls, isEmpty);
    expect(find.text('Arreglar tests'), findsOneWidget);

    await choose(es.commonDelete);
    await tester.tap(find.byKey(const ValueKey('agent-delete-confirm')));
    await tester.pumpAndSettle();
    expect(client.calls, ['delete ${_session['id']}']);
    expect(find.text('Arreglar tests'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await client.dispose();
  });

  testWidgets('picker: uninstalled agents are disabled, unchecked ones warn', (
    tester,
  ) async {
    final client = _offlineClient();
    final agents = [
      for (final raw in [
        {
          'id': 'opencode',
          'label': 'OpenCode',
          'installed': true,
          'asks_checked': true,
        },
        {
          'id': 'gemini',
          'label': 'Gemini CLI',
          'installed': true,
          'asks_checked': false,
        },
        {
          'id': 'qwen',
          'label': 'Qwen Code',
          'installed': false,
          'asks_checked': false,
        },
      ])
        ConsoleAgent.fromJson(raw)!,
    ];
    AgentPick? picked;
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                picked = await showAgentPickerSheet(
                  context,
                  client: client,
                  agents: agents,
                  defaultFolder: '/srv/projects/app',
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('No instalado'), findsOneWidget);
    expect(find.textContaining('sin pedirte permiso'), findsOneWidget);
    final start = find.byKey(const ValueKey('agent-pick-start'));
    expect(tester.widget<FilledButton>(start).onPressed, isNull);

    await tester.tap(find.byKey(const ValueKey('agent-pick-qwen')));
    await tester.pump();
    expect(tester.widget<FilledButton>(start).onPressed, isNull);

    await tester.tap(find.byKey(const ValueKey('agent-pick-opencode')));
    await tester.pump();
    expect(tester.widget<FilledButton>(start).onPressed, isNotNull);
    await tester.tap(start);
    await tester.pumpAndSettle();
    expect(picked, (
      agent: 'opencode',
      folder: '/srv/projects/app',
      account: null,
    ));

    await client.dispose();
  });

  test('URL field: empty derives, public http is refused', () {
    expect(AgentsUrlField.normalize('  '), isNull);
    expect(AgentsUrlField.problem(''), isNull);
    expect(AgentsUrlField.problem('100.64.2.3:9131'), isNull);
    expect(AgentsUrlField.problem('https://agents.example.org'), isNull);
    expect(
      AgentsUrlField.problem('http://203.0.113.4:9131'),
      ConsoleAgentsFailureKind.badEndpoint,
    );
  });

  // 1.5.0 fix 2, item 6: a URL the Bearer would never travel to is refused
  // while it is typed, not found out at runtime.
  test('URL field: cleartext the Bearer never travels to is refused', () {
    for (final url in const [
      'http://192.168.1.10:9131',
      '10.0.0.7:9131',
      'http://hermes.local:9131',
      'http://servidor:9131',
      'ws://172.16.4.2:9131',
    ]) {
      expect(
        AgentsUrlField.problem(url),
        ConsoleAgentsFailureKind.insecurePath,
        reason: url,
      );
    }
    for (final url in const [
      'https://192.168.1.10:9131',
      'https://agents.example.org',
      'http://100.93.10.20:9131',
      'http://hermes-box.tail1234.ts.net:9131',
      'http://127.0.0.1:9131',
      'http://localhost:9131',
      'http://[::1]:9131',
    ]) {
      expect(AgentsUrlField.problem(url), isNull, reason: url);
    }
  });

  testWidgets('URL field shows the reserved label and the refusal', (
    tester,
  ) async {
    final text = TextEditingController();
    addTearDown(text.dispose);
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: Form(child: AgentsUrlField(controller: text)),
        ),
      ),
    );
    expect(find.text('URL de Console Agents'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('agents-url-field')),
      'http://203.0.113.4:9131',
    );
    await tester.pump();
    expect(
      find.textContaining('URL de Console Agents no vale'),
      findsOneWidget,
    );

    await tester.enterText(
      find.byKey(const ValueKey('agents-url-field')),
      'http://192.168.1.10:9131',
    );
    await tester.pump();
    final es = StringsEs();
    expect(find.text(es.acpUrlNoSignIn), findsOneWidget);
    expect(find.text(es.acpBadEndpoint), findsNothing);
  });

  test('the empty-field help says when port 9131 is used, in every '
      'language', () {
    for (final locale in Strings.supportedLocales) {
      final s = lookupStrings(locale);
      expect(s.acpConnectionUrlHint, contains('9131'), reason: '$locale');
      expect(s.acpConnectionUrlHint, contains('Tailscale'), reason: '$locale');
      expect(s.acpConnectionUrlHint, contains('http'), reason: '$locale');
      for (final text in [s.acpUrlNoSignIn, s.acpBadEndpoint]) {
        expect(text, contains('https://'), reason: '$locale');
        expect(text, contains('Tailscale'), reason: '$locale');
        expect(text, contains('localhost'), reason: '$locale');
      }
      expect(s.acpInsecurePath, contains('Tailscale'), reason: '$locale');
      expect(s.acpInsecurePath, isNot(contains('URL')), reason: '$locale');
    }
  });

  // Review 1, finding 3: a read-only connection reads the thread and can do
  // nothing else in it.
  testWidgets('read-only: the thread is shown without a single write '
      'control', (tester) async {
    final client = ConsoleAgentsClient(
      endpoint: ConsoleAgentsEndpoint.parse('http://127.0.0.1:9'),
      bearer: ({bool forceRefresh = false}) async => null,
      readOnly: true,
    );
    final controller = AgentThreadController.open(
      client,
      AgentSession.fromJson(_session)!,
    );
    await tester.pump();
    controller.debugApplyLive([
      _e(1, 'user.message', {'id': 'other-device', 'text': 'Corre los tests'}),
      _e(2, 'turn.start', {}),
      _e(3, 'session.models', {
        'options': [
          {'id': 'big', 'label': 'Big Pickle'},
          {'id': 'small', 'label': 'Small'},
        ],
      }),
      _e(4, 'session.commands', {
        'commands': [
          {'name': 'review', 'description': 'Review the diff'},
        ],
      }),
      _e(5, 'approval.request', {
        'request_id': 'acp-1',
        'title': 'Run this command?',
        'command': 'flutter test',
        'choices': ['deny', 'once'],
        'cwd': '/srv/projects/app',
      }),
    ]);
    await tester.pumpWidget(_app(AgentThreadScreen(controller: controller)));
    await tester.pump();
    final es = StringsEs();
    // What a writable thread would offer, here: not a single one.
    expect(controller.models, hasLength(2));
    expect(controller.commands, hasLength(1));
    expect(controller.running, isTrue);
    expect(controller.openApprovals, hasLength(1));
    expect(find.text('Corre los tests'), findsOneWidget);
    // The card's headline is the app's, never the service's English.
    expect(find.text(es.hilPermRun('opencode')), findsOneWidget);
    expect(find.text('Run this command?'), findsNothing);
    expect(find.text('flutter test'), findsOneWidget);
    for (final key in const [
      'agent-composer',
      'agent-send',
      'agent-stop',
      'agent-approval-deny',
      'agent-approval-once',
      'agent-model-menu',
      'agent-commands-menu',
    ]) {
      expect(find.byKey(ValueKey(key)), findsNothing, reason: key);
    }
    expect(find.byTooltip(es.acpRenameSession), findsNothing);
    expect(find.byKey(const ValueKey('agent-read-only')), findsOneWidget);
    expect(find.text(es.readOnlyNotice), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await client.dispose();
  });

  testWidgets('«could not open the earlier conversation» offers a new chat '
      'with the same agent and folder, until an answer follows', (
    tester,
  ) async {
    final client = _RecordingClient();
    final controller = AgentThreadController.open(
      client,
      AgentSession.fromJson(_session)!,
    );
    addTearDown(controller.dispose);
    await tester.pump();
    controller.debugApplyLive([
      _e(1, 'user.message', {'id': 'other-device', 'text': 'Sigue'}),
      _e(2, 'session.error', {
        'kind': 'resume_failed',
        'message': 'could not open',
        'code': -32603,
      }),
    ]);
    await tester.pumpWidget(
      _app(AgentThreadScreen(controller: controller, ownsController: false)),
    );
    await tester.pump();
    final es = StringsEs();
    expect(
      find.text('${es.agtResumeFailed} ${es.agtErrorCode('-32603')}'),
      findsOneWidget,
    );
    final button = find.byKey(const ValueKey('agent-notice-new-chat'));
    expect(button, findsOneWidget);

    controller.debugApplyLive([
      _e(3, 'message', {'id': 'a1', 'text': 'Aquí sigo'}),
    ]);
    await tester.pump();
    expect(button, findsNothing);

    controller.debugApplyLive([
      _e(4, 'user.message', {'id': 'other-device-2', 'text': 'Otra vez'}),
      _e(5, 'session.error', {'kind': 'resume_failed', 'message': 'again'}),
    ]);
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'sin enviar');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(client.calls, ['create opencode /srv/projects/app']);
    expect(find.text('El nuevo'), findsOneWidget);
    expect(find.text('sin enviar'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a new chat keeps the Console Code account of the one before', (
    tester,
  ) async {
    final client = _RecordingClient();
    final controller = AgentThreadController.open(
      client,
      AgentSession.fromJson({..._session, 'account': 'trabajo'})!,
    );
    addTearDown(controller.dispose);
    await tester.pump();
    controller.debugApplyLive([
      _e(1, 'user.message', {'id': 'other-device', 'text': 'Sigue'}),
      _e(2, 'session.error', {'kind': 'resume_failed', 'message': 'x'}),
    ]);
    await tester.pumpWidget(
      _app(AgentThreadScreen(controller: controller, ownsController: false)),
    );
    await tester.pump();
    final button = find.byKey(const ValueKey('agent-notice-new-chat'));
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(client.calls, ['create opencode /srv/projects/app trabajo']);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
