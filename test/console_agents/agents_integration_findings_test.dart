// The integration pass against the real plugin (H5, H6) on the screens: at the
// server's limit a thread says what to do, leads to the sessions and recovers
// on the way back; the plugin's English lines about itself are said in the
// app's language. Also the notice of an agent's own rules (PROTOCOL §9.8). No
// socket: the client is a fake.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_thread_controller.dart';
import 'package:hermes_android/core/console_agents/console_agents_bridge.dart';
import 'package:hermes_android/core/console_agents/console_agents_bridge_contract.dart';
import 'package:hermes_android/core/console_agents/console_agents_client.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_hub.dart';
import 'package:hermes_android/core/console_agents/console_agents_models.dart';
import 'package:hermes_android/core/console_agents/ui/agent_thread_screen.dart';
import 'package:hermes_android/core/console_agents/ui/agents_texts.dart';
import 'package:hermes_android/core/console_agents/ui/server_agents_screen.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';

const _session = {
  'id': 'cas_AAAAAAAAAAAAAAAAAAAAAA',
  'agent': 'claude',
  'cwd': '/srv/projects/app',
  'title': 'Arreglar tests',
  'agent_session': 'ses_1',
  'model': '',
  'state': 'stopped',
  'created_at': 1700000000.0,
  'updated_at': 1700000001.0,
  'last_seq': 0,
};

const _limit = ConsoleAgentsRpcException(
  method: 'session.resume',
  code: -32000,
  reason: ConsoleAgentsRpcReason.limit,
  message: 'you run as many agents as allowed; close a session first',
);

AgentEvent _e(int seq, String type, Map<String, dynamic> payload) => AgentEvent(
  sessionId: _session['id']! as String,
  seq: seq,
  type: type,
  payload: payload,
);

/// Ready from the start; at the server's limit while [full].
class _Client extends ConsoleAgentsClient {
  _Client({
    required super.resolveEndpoint,
    required super.bearer,
    required super.readOnly,
  });

  final ValueNotifier<ConsoleAgentsStatus> _ready = ValueNotifier(
    const ConsoleAgentsStatus(
      ConsoleAgentsConnectionState.ready,
      generation: 1,
    ),
  );

  bool full = true;
  final List<String> calls = [];

  /// `permission_notes` of the thread's agent, and the permission mode.
  List<String> notes = const [];
  AgentPermissions mode = AgentPermissions.ask;

  @override
  ValueListenable<ConsoleAgentsStatus> get status => _ready;

  @override
  void start() {}

  @override
  Future<AgentResumeResult> resumeSession(
    String session, {
    int afterSeq = 0,
    int? limit,
  }) async {
    calls.add('resume');
    if (full) throw _limit;
    return AgentResumeResult(
      session: AgentSession.fromJson(_session)!,
      events: const [],
      more: false,
      openApprovals: const [],
      running: false,
    );
  }

  @override
  Future<AgentHistoryPage> history(
    String session, {
    int afterSeq = 0,
    int? limit,
  }) async => AgentHistoryPage(
    events: afterSeq > 0
        ? const []
        : [
            _e(1, 'message', {'id': 'a1', 'text': 'Lo de antes'}),
          ],
    more: false,
  );

  @override
  Future<List<ConsoleAgent>> listAgents({bool refresh = false}) async => [
    ?ConsoleAgent.fromJson({
      'id': 'claude',
      'installed': true,
      'permission_notes': notes,
    }),
  ];

  @override
  Future<ConsoleAgentsSettings> getSettings() async =>
      ConsoleAgentsSettings(permissions: mode);

  @override
  Future<List<AgentSession>> listSessions({
    String? agent,
    String? cwd,
    double? before,
    int? limit,
  }) async => [AgentSession.fromJson(_session)!];

  @override
  Future<({AgentSession session, List<AgentEvent> events})> createSession({
    required String agent,
    required String cwd,
    String? title,
    String? account,
  }) async => throw _limit;

  @override
  Future<bool> detach(String session, {String? subscription}) async => true;
}

class _Hub extends ConsoleAgentsHub {
  _Hub()
    : super(
        bearerSource: (_) =>
            (bearer: ({bool forceRefresh = false}) async => null, close: () {}),
        healthProbe: (_) async => false,
        overlayProbe: () async => false,
        bridgeProbe: (_, _, _) async => const ConsoleAgentsBridgeStatus(
          ConsoleAgentsBridgeState.ready,
          service: ConsoleAgentsBridgeService.ready,
          mode: ConsoleAgentsMode.personal,
        ),
        clientFactory: (endpoint, bearer, readOnly) => _Client(
          resolveEndpoint: endpoint,
          bearer: bearer,
          readOnly: readOnly,
        ),
      );
}

final _connection = SavedConnection(
  id: 'findings',
  label: 'findings',
  host: 'hermes.example.org',
  port: 443,
  apiKey: '',
  dashboardUrl: 'https://hermes.example.org',
);

Widget _app(Widget home) => MaterialApp(
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  locale: const Locale('es'),
  theme: AppTheme.hermesRedDark,
  home: home,
);

void main() {
  final es = StringsEs();
  final banner = find.byKey(const ValueKey('agent-limit-banner'));
  final seeSessions = find.byKey(const ValueKey('agent-see-sessions'));

  Future<(_Hub, ConsoleAgentsLease, _Client, AgentThreadController)> open(
    WidgetTester tester,
  ) async {
    final hub = _Hub();
    final lease = hub.acquire(_connection);
    final client = lease.client as _Client;
    final controller = AgentThreadController.open(
      client,
      AgentSession.fromJson(_session)!,
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      _app(
        AgentThreadScreen(
          controller: controller,
          ownsController: false,
          sharedServer: false,
          hub: hub,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (hub, lease, client, controller);
  }

  testWidgets('at the limit the thread is still read, says what to do, leads '
      'to the sessions and is resumed on the way back', (tester) async {
    final (hub, lease, client, controller) = await open(tester);
    expect(controller.loadError, isNull);
    expect(
      find.textContaining('Lo de antes', findRichText: true),
      findsOneWidget,
    );
    expect(banner, findsOneWidget);
    expect(find.text(es.acpLimit), findsOneWidget);

    await tester.tap(seeSessions);
    await tester.pumpAndSettle();
    expect(find.byType(ServerAgentsScreen), findsOneWidget);
    expect(
      find.byKey(ValueKey('agent-session-${_session['id']}')),
      findsOneWidget,
    );

    // A session was closed there.
    client.full = false;
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(client.calls, ['resume', 'resume']);
    expect(controller.limitReached, isFalse);
    expect(banner, findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    lease.release();
    expect(hub.liveClientCount, 0, reason: 'the list let its lease go');
  });

  testWidgets('a new chat refused for the limit leads to the sessions', (
    tester,
  ) async {
    final (hub, lease, client, controller) = await open(tester);
    client.full = false;
    await controller.reload();
    controller.debugApplyLive([
      _e(2, 'session.error', {'kind': 'resume_failed', 'message': 'no'}),
    ]);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('agent-notice-new-chat')));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pumpAndSettle();
    expect(find.text(es.acpLimit), findsOneWidget);
    await tester.tap(find.text(es.agtSeeSessions));
    await tester.pumpAndSettle();
    expect(find.byType(ServerAgentsScreen), findsOneWidget);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpWidget(const SizedBox.shrink());
    lease.release();
    expect(hub.liveClientCount, 0);
  });

  testWidgets('the thread says that the agent\'s own rules run unasked, only '
      'outside «Everything» and only for the code it knows', (tester) async {
    final (_, lease, client, controller) = await open(tester);
    addTearDown(lease.release);
    final note = find.byKey(const ValueKey('agent-preapproved-rules'));
    client.full = false;
    var seq = 1;
    // The agent stops (a change of mode does that): the thread asks again.
    Future<void> restart(List<String> notes, AgentPermissions mode) async {
      client
        ..notes = notes
        ..mode = mode;
      controller.debugApplyLive([
        _e(++seq, 'session.state', {'state': 'stopped'}),
      ]);
      await tester.pumpAndSettle();
    }

    client.notes = ['preapproved_rules'];
    await controller.reload();
    await tester.pumpAndSettle();
    expect(note, findsOneWidget);
    expect(find.text(es.agtPreapprovedRules), findsOneWidget);

    await restart(['preapproved_rules'], AgentPermissions.full);
    expect(note, findsNothing);
    await restart(['preapproved_rules'], AgentPermissions.edits);
    expect(note, findsOneWidget);
    await restart(['something_new'], AgentPermissions.ask);
    expect(note, findsNothing);
    await restart(['something_new', 'preapproved_rules'], AgentPermissions.ask);
    expect(note, findsOneWidget);
    await restart(const [], AgentPermissions.ask);
    expect(note, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the plugin\'s lines about itself are said in the app\'s '
      'language; any other stays as it came', (tester) async {
    final (_, lease, client, controller) = await open(tester);
    addTearDown(lease.release);
    client.full = false;
    await controller.reload();
    controller.debugApplyLive([
      _e(2, 'status', {'text': 'The plugin was disabled in the dashboard.'}),
      _e(3, 'status', {
        'text':
            'This agent was stopped to make room for another one; your next '
            'message starts it again.',
      }),
      _e(4, 'exit', {'code': null, 'reason': 'Claude Code was stopped.'}),
      _e(5, 'status', {'text': 'Something the app does not know.'}),
      _e(6, 'session.state', {'state': 'idle'}),
      _e(7, 'exit', {
        'code': 1,
        'reason': 'Claude Code stopped unexpectedly (exit code 1).',
      }),
    ]);
    await tester.pumpAndSettle();
    expect(find.text(es.agtPluginWasDisabled), findsOneWidget);
    expect(find.text(es.agtStoppedForRoom), findsOneWidget);
    expect(find.text(es.acpSessionEnded), findsOneWidget);
    expect(find.text('Something the app does not know.'), findsOneWidget);
    expect(
      find.textContaining('stopped unexpectedly (exit code 1)'),
      findsOneWidget,
    );
    expect(find.textContaining('disabled in the dashboard'), findsNothing);

    // The same refusal as an answer to a request.
    final t = AgentsTexts.of(tester.element(find.byType(AgentThreadScreen)));
    expect(
      t.error(
        const ConsoleAgentsRpcException(
          method: 'session.create',
          code: -32000,
          reason: ConsoleAgentsRpcReason.refused,
          message: 'the plugin was disabled in the dashboard',
        ),
      ),
      es.agtPluginDisabled,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
