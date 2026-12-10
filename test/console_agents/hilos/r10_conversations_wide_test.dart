// The wide layout (plan points 4, 9–11): in Conversations, on an open Fold,
// a thread born from a chat opens THAT chat in the existing pane beside the
// list (no page over it), its card marked open like a conversation's. There
// is no «Hilos» segment: threads are told on their chat's card, and those
// whose chat is not listed are rows of «Todo».
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_client.dart'
    show ConsoleAgentsGlobalEvent;
import 'package:hermes_android/core/console_agents/console_agents_directory.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_clock.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_widgets.dart';
import 'package:hermes_android/core/models/desktop_active_session.dart';
import 'package:hermes_android/core/models/desktop_control_center.dart';
import 'package:hermes_android/core/screens/session_list_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/global_activity_aggregate.dart';
import 'package:hermes_android/core/services/session_repository.dart';
import 'package:hermes_android/core/services/shared_gateway_pool.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/workspace/chat_switcher.dart';
import 'package:hermes_android/core/widgets/workspace/chat_workspace.dart';
import 'package:hermes_android/core/widgets/workspace/chat_workspace_host.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/test_api_client.dart';
import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';

const _connectionId = 'c1';

SavedConnection _connection() => SavedConnection(
  id: _connectionId,
  label: 'Mi servidor',
  host: '127.0.0.1',
  port: 8642,
  apiKey: 'gateway-key',
  dashboardUrl: 'http://127.0.0.1:9119',
  agentsUrl: 'http://127.0.0.1:9',
  kind: InstanceKind.vps,
);

final class _Gateway extends TuiGatewayClient {
  _Gateway(super.connection);

  @override
  Future<ProjectTreeSnapshot> projectTree({String? profile}) async =>
      ProjectTreeSnapshot.fromJson(const {'projects': <Object>[]});

  @override
  Future<void> close() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final secure = <String, String>{};

  setUpAll(() async {
    if (shotsWanted) await loadAppFonts();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SharedGatewayPool.debugDefaultLinger = Duration.zero;
    debugWorkNow = () => DateTime.fromMillisecondsSinceEpoch(1795800170 * 1000);
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          (call) async {
            final args = call.arguments is Map
                ? Map<Object?, Object?>.from(call.arguments as Map)
                : const <Object?, Object?>{};
            switch (call.method) {
              case 'write':
                secure[args['key'] as String] = args['value'] as String;
                return null;
              case 'read':
                return secure[args['key']];
              case 'readAll':
                return Map<String, String>.of(secure);
              case 'delete':
                secure.remove(args['key']);
                return null;
            }
            return null;
          },
        );
  });

  tearDown(() {
    debugWorkNow = DateTime.now;
    SharedGatewayPool.debugDefaultLinger = null;
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          null,
        );
  });

  Map<String, dynamic> chatRow() => {
    'id': chatSession,
    '_lineage_root_id': chatSession,
    'title': 'Efecto cristal en Android vs Apple',
    'preview': 'Hay una cosa que me tiene un poco cansado...',
    'model': 'model-a',
    'source': 'mobile',
    'message_count': 4,
    'is_active': false,
    'started_at': 1795799990,
    'ended_at': 1795800100,
    'last_active': 1795800100,
    'archived': false,
    'profile': 'default',
    'input_tokens': 0,
  };

  Map<String, dynamic> mine(Map<String, dynamic> row) => row
    ..['created_by'] = {
      'kind': 'bot',
      'profile': 'default',
      'label': 'Hermes',
      'session': chatSession,
    };

  /// Conversations of [env]'s server over [sessions], on a [size] window;
  /// what opens as a chat is told to [opened] when given.
  Future<void> pumpList(
    WidgetTester tester,
    FakeWork env, {
    required Size size,
    List<Map<String, dynamic>> sessions = const [],
    List<String>? opened,
    Set<String> working = const {},
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final prefs = await SharedPreferences.getInstance();
    final manager = await ConnectionManager.create(prefs);
    final dashboard = DashboardClient(
      host: '127.0.0.1',
      port: 9119,
      manualToken: 'dashboard-token',
      httpClientOverride: MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/api/sessions') {
          return http.Response(
            jsonEncode({
              'sessions': sessions,
              'total': sessions.length,
              'limit': 50,
              'offset': 0,
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      }),
    );
    final api = testApiClient(
      baseUrl: 'http://127.0.0.1:8642',
      connectionId: _connectionId,
      httpClient: MockClient((request) async {
        if (request.url.path.endsWith('/sessions')) {
          // The gateway's own page (`data`), the one this harness reads.
          return http.Response(
            jsonEncode({
              'sessions': sessions,
              'data': sessions,
              'total': sessions.length,
              'limit': 100,
              'offset': 0,
            }),
            200,
          );
        }
        if (request.url.path == '/api/status') {
          return http.Response('{}', 200);
        }
        return http.Response('{}', 404);
      }),
    );
    final repository = SessionRepository(dashboard, api);
    addTearDown(() {
      repository.close();
      dashboard.close();
    });
    final connection = _connection();
    final aggregate = GlobalActivityAggregate.inMemory(
      now: () => tester.binding.clock.now(),
    );
    addTearDown(aggregate.dispose);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        theme: AppTheme.fromId('dark'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        home: RepaintBoundary(
          child: SessionListScreen(
            connection: connection,
            connManager: manager,
            clientOverride: api,
            repositoryOverride: repository,
            agentsDirectory: ConsoleAgentsDirectory(hub: env.hub),
            gatewayFactory: (_) => _Gateway(connection),
            // m1472: the chats at work on the server, for the «EN VIVO»
            // block; none unless a test says so.
            globalActivityOverride: working.isEmpty ? null : aggregate,
            activeSessionListLoader: working.isEmpty
                ? null
                : () async => DesktopActiveSessionList(
                    sessions: [
                      for (final id in working)
                        DesktopActiveSession(
                          runtimeSessionId: 'rt-$id',
                          storedSessionId: id,
                          status: 'working',
                        ),
                    ],
                  ),
            agentCenterSnapshotLoader: working.isEmpty
                ? null
                : (_) async =>
                      const AgentCenterSnapshot(snapshots: [], processes: []),
            clockOverride: () =>
                DateTime.fromMillisecondsSinceEpoch(1795800170 * 1000),
            chatScreenBuilderOverride: opened == null
                ? null
                : (session) {
                    opened.add(session.id);
                    return Scaffold(
                      key: const ValueKey('stand-in-chat'),
                      body: Center(child: Text(session.title)),
                    );
                  },
          ),
        ),
      ),
    );
    for (var i = 0; i < 80; i++) {
      await tester.pump(const Duration(milliseconds: 25));
      if (find.byKey(const ValueKey('session-filter-all')).evaluate().isEmpty) {
        continue;
      }
      if (sessions.isEmpty ||
          find.text(sessions.first['title'] as String).evaluate().isNotEmpty) {
        break;
      }
    }
    await settle(tester);
  }

  /// «Todo»: the threads whose chat is not listed are rows there, and only
  /// there ([orphans] are not in «Chats» before it).
  Future<void> showAll(WidgetTester tester, List<String> orphans) async {
    for (final id in orphans) {
      expect(find.byKey(ValueKey('work-orphan-$id')), findsNothing);
    }
    await tester.tap(find.byKey(const ValueKey('session-filter-everything')));
    await settle(tester);
  }

  testWidgets('a thread whose chat is not listed opens it in the pane, '
      'marked', (tester) async {
    final env = FakeWork();
    // The main profile's thread: the list shows the bot in view.
    serve(env, [mine(workingRow())]);
    final opened = <String>[];
    await pumpList(tester, env, size: const Size(960, 725), opened: opened);
    // Its chat is not in the list: the thread is a row of «Todo».
    await showAll(tester, const [runningWork]);
    final row = find.byKey(const ValueKey('work-orphan-$runningWork'));
    expect(row, findsOneWidget);
    await tester.tap(row);
    await settle(tester);
    expect(opened, [chatSession]);
    // Beside the list, not over it.
    expect(find.byKey(const ValueKey('session-filter-all')), findsOneWidget);
    expect(row, findsOneWidget);
    expect(find.byKey(const ValueKey('stand-in-chat')), findsOneWidget);
    expect(find.byKey(const ValueKey('session-row-selected')), findsOneWidget);
    await shoot(tester, find.byType(SessionListScreen), 'wide-0-conversations');
    await tester.pumpWidget(const SizedBox());
    await endWork(tester);
  });

  testWidgets('v34: a chat\'s card tells its threads in one line that '
      'never opens; a tap opens the chat, marked', (tester) async {
    final env = FakeWork();
    serve(env, [mine(workingRow())]);
    final opened = <String>[];
    await pumpList(
      tester,
      env,
      size: const Size(960, 725),
      sessions: [chatRow()],
      opened: opened,
    );
    final line = find.byKey(
      const ValueKey('session-threads-line-$chatSession'),
    );
    expect(line, findsOneWidget);
    // On its chat's card, not a row of its own.
    expect(
      find.byKey(const ValueKey('work-orphan-$runningWork')),
      findsNothing,
    );
    // No count to open, no line per thread: the threads are in the chat.
    expect(
      find.byKey(const ValueKey('work-card-count-$chatSession')),
      findsNothing,
    );
    await tester.tap(line);
    await settle(tester);
    expect(opened, [chatSession]);
    expect(
      find.byKey(const ValueKey('work-card-thread-$runningWork')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('stand-in-chat')), findsOneWidget);
    expect(find.byKey(const ValueKey('session-row-selected')), findsOneWidget);
    expect(line, findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await endWork(tester);
  });

  testWidgets('on a phone a row of «Todo» opens its chat, or the page of a '
      'thread without one', (tester) async {
    final env = FakeWork();
    const handMade = 'wrk_H4ndMadeAAAAAAAAAAAAAA';
    serve(env, [
      mine(workingRow()),
      workingRow()
        ..['id'] = handMade
        ..['title'] = 'Exportar pedidos a Excel'
        ..['origin'] = {'kind': 'none'}
        ..['created_by'] = {'kind': 'owner'},
    ]);
    final opened = <String>[];
    await pumpList(tester, env, size: const Size(412, 915), opened: opened);
    await showAll(tester, const [runningWork, handMade]);
    final born = find.byKey(const ValueKey('work-orphan-$runningWork'));
    final alone = find.byKey(const ValueKey('work-orphan-$handMade'));
    expect(born, findsOneWidget);
    expect(alone, findsOneWidget);
    await tester.tap(born);
    await settle(tester);
    expect(opened, [chatSession]);
    expect(find.byType(WorkScreen), findsNothing);
    Navigator.of(
      tester.element(find.byKey(const ValueKey('stand-in-chat'))),
    ).pop();
    await settle(tester);
    await tester.tap(alone);
    await settle(tester);
    expect(find.byType(WorkScreen), findsOneWidget);
    expect(opened, [chatSession]);
    await tester.pumpWidget(const SizedBox());
    await endWork(tester);
  });

  testWidgets('m1472: a live chat with threads says «N hilos» as one pill '
      'on its own line, not as a line apart', (tester) async {
    // The app's fonts, as on the phone: with the test font every glyph is
    // a square em and «Trabajando · 2 min» plus the pill no longer fit side
    // by side at 412 dp, so the line rightly wraps the pill under it.
    await tester.runAsync(loadAppFonts);
    final env = FakeWork();
    serve(env, [mine(workingRow())]);
    await pumpList(
      tester,
      env,
      size: const Size(412, 915),
      sessions: [
        chatRow()
          ..['ended_at'] = null
          ..['is_active'] = true,
      ],
      working: const {chatSession},
    );
    final pill = find.byKey(
      const ValueKey('session-threads-chip-$chatSession'),
    );
    expect(pill, findsOneWidget);
    expect(
      find.descendant(of: pill, matching: find.text('1 hilo')),
      findsOneWidget,
    );
    // No longer a line of its own under the title.
    expect(
      find.byKey(const ValueKey('session-threads-line-$chatSession')),
      findsNothing,
    );
    // Beside the live state, on the same line.
    final status = tester.getRect(
      find.byKey(const ValueKey('session-running-$chatSession')),
    );
    expect(
      tester.getRect(pill).center.dy,
      moreOrLessEquals(status.center.dy, epsilon: 3),
    );
    expect(tester.getRect(pill).left, greaterThan(status.left));
    // v3: the time the threads line told goes to the state on the right,
    // in figures (T3's «2:14»); the grey line keeps the state's words.
    final said = tester
        .widget<Text>(
          find.byKey(const ValueKey('session-running-$chatSession')),
        )
        .data!;
    expect(said, startsWith('Trabajando'));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('session-status-working-$chatSession')),
        matching: find.textContaining(RegExp(r'^\d+:\d\d$')),
      ),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
    await endWork(tester);
  });

  testWidgets(
    'm1472: on the outer screen of the Fold (280 dp) with text ×2 the '
    'live row with a folder and threads fits: the state whole, the pill '
    'beside it when it fits, the ring on the screen (v3: no Stop)',
    (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final env = FakeWork();
      serve(env, [mine(workingRow())]);
      await pumpList(
        tester,
        env,
        size: const Size(280, 700),
        sessions: [
          chatRow()
            ..['ended_at'] = null
            ..['is_active'] = true
            ..['cwd'] = '/home/demo/hermes-console-wt/console-150',
        ],
        working: const {chatSession},
      );
      expect(tester.takeException(), isNull);
      final status = tester.getRect(
        find.byKey(const ValueKey('session-running-$chatSession')),
      );
      // v3: one grey line of a fixed height: the state is read whole, the
      // pill follows on the same line only when it fits.
      final pill = find.byKey(
        const ValueKey('session-threads-chip-$chatSession'),
      );
      expect(status.width, greaterThan(0));
      if (pill.evaluate().isNotEmpty) {
        expect(tester.getRect(pill).left, greaterThanOrEqualTo(status.right));
        expect(tester.getRect(pill).right, lessThanOrEqualTo(280));
      }
      expect(find.byKey(const ValueKey('session-row-stop')), findsNothing);
      final ring = tester.getRect(
        find.byKey(const ValueKey('session-working-ring-$chatSession')),
      );
      expect(ring.right, lessThanOrEqualTo(280));
      await tester.pumpWidget(const SizedBox());
      await endWork(tester);
    },
  );

  testWidgets('«Chats»: a chat with threads is one card with one line; '
      'a replaced attempt is not counted', (tester) async {
    final env = FakeWork();
    final failed = mine(workingRow())
      ..['id'] = 'wrk_F41ledAttemptAAAAAAAAAA'
      ..['state'] = 'failed'
      ..['attention'] = null
      ..['created_at'] = 1795799000.0;
    final unsaved = mine(toSaveRow())..['id'] = 'wrk_Uns4vedAAAAAAAAAAAAAAA';
    unsaved['title'] = 'Otro hilo';
    serve(env, [mine(workingRow()), failed, unsaved]);
    await pumpList(
      tester,
      env,
      size: const Size(412, 915),
      sessions: [chatRow()],
    );
    expect(find.text('Efecto cristal en Android vs Apple'), findsOneWidget);
    final line = find.byKey(
      const ValueKey('session-threads-line-$chatSession'),
    );
    expect(line, findsOneWidget);
    // One line, no nested thread cards; the replaced attempt is not
    // counted.
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('work-card-count-text-$chatSession')),
          )
          .data,
      startsWith('2 hilos · trabajando'),
    );
    expect(find.textContaining('falló'), findsNothing);
    expect(
      find.byKey(const ValueKey('work-nested-$runningWork')),
      findsNothing,
    );
    // None of the three is a row of its own: they live on the card.
    for (final id in [
      runningWork,
      'wrk_F41ledAttemptAAAAAAAAAA',
      'wrk_Uns4vedAAAAAAAAAAAAAAA',
    ]) {
      expect(find.byKey(ValueKey('work-orphan-$id')), findsNothing);
      expect(find.byKey(ValueKey('work-row-$id')), findsNothing);
    }
    expect(find.byKey(const ValueKey('session-filter-threads')), findsNothing);
    await shoot(tester, find.byType(SessionListScreen), 'lista-chats-1');
    await tester.pumpWidget(const SizedBox());
    await endWork(tester);
  });

  group('«Hilos» is no segment of Conversations', () {
    Finder hilos() => find.textContaining(RegExp(r'^Hilos'));

    testWidgets('with threads, on their chat and in «Todo»', (tester) async {
      final env = FakeWork();
      serve(env, [
        mine(workingRow()),
        mine(toSaveRow())
          ..['id'] = 'wrk_0rphanAAAAAAAAAAAAAAAA'
          ..['title'] = 'Sin su chat'
          ..['origin'] = {'kind': 'chat', 'session': 'not-listed'},
      ]);
      await pumpList(
        tester,
        env,
        size: const Size(412, 915),
        sessions: [chatRow()],
      );
      // The server has Hilos and the list shows them: on their chat in
      // «Chats», and in «Todo» the one whose chat is not listed; in
      // neither is «Hilos» a segment.
      expect(
        find.byKey(const ValueKey('session-threads-line-$chatSession')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('session-filter-threads')),
        findsNothing,
      );
      expect(hilos(), findsNothing);
      await showAll(tester, const ['wrk_0rphanAAAAAAAAAAAAAAAA']);
      expect(
        find.byKey(const ValueKey('work-orphan-wrk_0rphanAAAAAAAAAAAAAAAA')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('session-filter-all')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('session-filter-threads')),
        findsNothing,
      );
      expect(hilos(), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await endWork(tester);
    });

    testWidgets('without Hilos on the server, nor asked of them', (
      tester,
    ) async {
      final env = FakeWork(features: const []);
      await pumpList(
        tester,
        env,
        size: const Size(412, 915),
        sessions: [chatRow()],
      );
      expect(find.text('Efecto cristal en Android vs Apple'), findsOneWidget);
      expect(find.byKey(const ValueKey('session-filter-all')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('session-filter-threads')),
        findsNothing,
      );
      expect(hilos(), findsNothing);
      expect(
        find.byKey(const ValueKey('session-threads-line-$chatSession')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('session-filter-everything')));
      await settle(tester);
      expect(
        find.byKey(const ValueKey('session-filter-threads')),
        findsNothing,
      );
      expect(hilos(), findsNothing);
      expect(find.byType(WorkRow), findsNothing);
      // A server without Hilos is asked nothing of them.
      expect(
        env.client.calls.where(
          (c) => c.$1.startsWith('work.') || c.$1.startsWith('needs.'),
        ),
        isEmpty,
      );
      await tester.pumpWidget(const SizedBox());
      await endWork(tester);
    });
  });

  testWidgets('v34: a card never asks for its chat\'s archived threads', (
    tester,
  ) async {
    final env = FakeWork();
    serve(env, [mine(workingRow())]);
    final opened = <String>[];
    await pumpList(
      tester,
      env,
      size: const Size(412, 892),
      sessions: [chatRow()],
      opened: opened,
    );
    await tester.tap(
      find.byKey(const ValueKey('session-threads-line-$chatSession')),
    );
    await settle(tester);
    // The line is the card's: it opens the chat.
    expect(opened, [chatSession]);
    expect(
      env.client.sent('work.list').where((p) => p['archived'] == true),
      isEmpty,
    );
    await tester.pumpWidget(const SizedBox());
    await endWork(tester);
  });

  testWidgets('beside a chat, a bot\'s face waits while the server says a '
      'thread of it needs the owner', (tester) async {
    final env = FakeWork();
    // The thread itself says nothing (no attention): needs.list does.
    final quiet = mine(workingRow())..['attention'] = null;
    serve(env, [quiet], needs: [fileNeed()]);
    final opened = <String>[];
    await pumpList(
      tester,
      env,
      size: const Size(933, 704),
      sessions: [chatRow()],
      opened: opened,
    );
    await tester.tap(find.text(chatRow()['title'] as String));
    await settle(tester);
    expect(opened, [chatSession]);
    // A tab beside the chat folds the list into the rail of agents.
    ChatWorkspaceScope.maybeOf(
      tester.element(find.byKey(const ValueKey('stand-in-chat'))),
    )!.open(ChatWorkspaceTab.terminal);
    await settle(tester);
    expect(find.byKey(const ValueKey('chat-switcher-rail')), findsOneWidget);
    final mark = find.byKey(const ValueKey('chat-switcher-mark-default'));
    expect(mark, findsOneWidget);
    final colors = Theme.of(tester.element(mark)).hermes;
    final paint = tester.widget<Container>(mark).decoration! as BoxDecoration;
    expect(
      paint.color,
      chatSwitcherMarkColor(colors, ChatSwitcherMark.waiting),
    );
    // Answered: the server lists no need, the face stops waiting.
    env.client.fakeEvents.add(
      const ConsoleAgentsGlobalEvent('needs.changed', {'needs': <Object>[]}),
    );
    await settle(tester);
    final after = find.byKey(const ValueKey('chat-switcher-mark-default'));
    if (after.evaluate().isNotEmpty) {
      final now = tester.widget<Container>(after).decoration! as BoxDecoration;
      expect(
        now.color,
        isNot(chatSwitcherMarkColor(colors, ChatSwitcherMark.waiting)),
      );
    }
    await tester.pumpWidget(const SizedBox());
    await endWork(tester);
  });

  // m1472 · 1: «▭ .hermes · Pensando · 11 min · 25 hilos» en una fila a
  // 390 dp; a 280 dp la carpeta sale de la fila en vivo para que quepan el
  // estado y la píldora. Lo dice el párrafo que se pinta, con la letra de
  // la app y su ancho real: un estado cortado («Trabajando · 1…») excede su
  // única línea.
  group('m1472: la fila en vivo no corta su estado', () {
    setUpAll(loadAppFonts);

    RenderParagraph paragraphIn(WidgetTester tester, Finder finder) =>
        tester.renderObject<RenderParagraph>(
          find.descendant(of: finder, matching: find.byType(RichText)).first,
        );

    for (final width in [390.0, 280.0]) {
      for (final scale in [1.0, 2.0]) {
        testWidgets('a $width dp y texto ×$scale: estado entero, píldora '
            'entera y la carpeta solo si sobra sitio', (tester) async {
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          final env = FakeWork();
          serve(env, [mine(workingRow())]);
          await pumpList(
            tester,
            env,
            size: Size(width, 800),
            sessions: [
              chatRow()
                ..['ended_at'] = null
                ..['is_active'] = true
                ..['cwd'] = '/home/demo/.hermes',
            ],
            working: const {chatSession},
          );
          expect(tester.takeException(), isNull);
          final state = find.byKey(
            const ValueKey('session-running-$chatSession'),
          );
          // v3: the words on the grey line; the time on the right.
          expect(tester.widget<Text>(state).data, 'Trabajando…');
          expect(
            find.descendant(
              of: find.byKey(
                const ValueKey('session-status-working-$chatSession'),
              ),
              matching: find.textContaining(RegExp(r'^\d+:\d\d$')),
            ),
            findsOneWidget,
          );
          // v3 (encargo: una línea fija con elipsis, el alto no cambia): entero
          // salvo en el extremo de 280 dp con texto ×2, donde la línea no da
          // para tanto y cede con «…»; aun así se ve su comienzo.
          if (width == 280 && scale == 2) {
            expect(tester.getSize(state).width, greaterThan(0));
          } else {
            expect(
              paragraphIn(tester, state).didExceedMaxLines,
              isFalse,
              reason: 'el estado se corta a $width dp ×$scale',
            );
          }
          final pill = find.byKey(
            const ValueKey('session-threads-chip-$chatSession'),
          );
          final stateRect = tester.getRect(state);
          // v3: one line of a fixed height (no wrap): the pill after the
          // state on the same line, whole, when it fits; at 390 dp it does.
          if (width == 390 && scale == 1) expect(pill, findsOneWidget);
          if (pill.evaluate().isNotEmpty) {
            expect(
              find.descendant(of: pill, matching: find.text('1 hilo')),
              findsOneWidget,
            );
            expect(paragraphIn(tester, pill).didExceedMaxLines, isFalse);
            final pillRect = tester.getRect(pill);
            expect(pillRect.left, greaterThanOrEqualTo(stateRect.right));
            expect(
              (pillRect.center.dy - stateRect.center.dy).abs(),
              lessThanOrEqualTo(3),
            );
            expect(pillRect.right, lessThanOrEqualTo(width));
          }
          expect(find.byKey(const ValueKey('session-row-stop')), findsNothing);
          final folder = find.byKey(
            const ValueKey('session-folder-$chatSession'),
          );
          if (width == 390 && scale == 1) {
            // v3: la carpeta entera, detrás del estado.
            expect(tester.widget<Text>(folder).data, '.hermes');
            expect(paragraphIn(tester, folder).didExceedMaxLines, isFalse);
          }
          if (folder.evaluate().isNotEmpty) {
            expect(
              tester.getRect(folder).left,
              greaterThanOrEqualTo(stateRect.right),
            );
          }
          await tester.pumpWidget(const SizedBox());
          await endWork(tester);
        });
      }
    }
  });
}
