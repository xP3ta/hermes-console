// Server-wide parts of Hilos, 2nd round: one Bot Chat per bot also on older
// gateways (Desktop's registry rules), «Te necesita» of every server (desktop
// review finding 5), a bot's replayed proposal (finding 1), webhooks edited
// without changing their secret (gap e), and the notice of a helper's card.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/bots/state/bot_birth.dart';
import 'package:hermes_android/core/bots/state/bot_chat_registry.dart';
import 'package:hermes_android/core/bots/state/bot_chat_target.dart';
import 'package:hermes_android/core/console_agents/console_agents_directory.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/console_agents/work_notices.dart';
import 'package:hermes_android/core/console_agents/work_proposals.dart';
import 'package:hermes_android/core/console_agents/work_servers_watch.dart';
import 'package:hermes_android/core/console_agents/work_webhook_editor.dart';
import 'package:hermes_android/core/home/board/home_board_data.dart';
import 'package:hermes_android/core/home/board/home_board_kit.dart';
import 'package:hermes_android/core/models/admin_integrations.dart';
import 'package:hermes_android/core/models/agent_profile.dart';
import 'package:hermes_android/core/screens/admin_integrations_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/desktop_control_gateway.dart';
import 'package:hermes_android/core/widgets/hermes_drawer.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/bot_intro_fake.dart';
import '../../support/test_api_client.dart';
import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';

// ------------------------------------------------------------ Bot Chat

class _Registry implements BotChatTitleLookup, BotChatRegistryProbe {
  _Registry({this.found, this.lookupError, this.probes = const {}});

  final AgentProfileSessionSummary? found;
  final Object? lookupError;

  /// Per id: a [BotChatProbe] or an error to throw.
  final Map<String, Object> probes;
  final List<String> calls = [];

  @override
  Future<AgentProfileSessionSummary?> findBotChatByTitle(String profile) async {
    calls.add('lookup $profile');
    if (lookupError case final error?) throw error;
    return found;
  }

  @override
  Future<BotChatProbe> probeBotChat(String sessionId) async {
    calls.add('probe $sessionId');
    final answer = probes[sessionId];
    if (answer is BotChatProbe) return answer;
    throw answer ?? const BotChatProbeMissing();
  }
}

AgentProfile _bot({String? pointer}) => AgentProfile(
  name: 'ops',
  canonicalSession: pointer == null
      ? null
      : AgentProfileSessionSummary(id: pointer, title: 'Bot Chat'),
);

// ------------------------------------------------------------- webhooks

class _Webhooks
    implements HermesDesktopControlGateway, HermesWebhookManagementGateway {
  WebhookSnapshot snapshot = WebhookSnapshot.fromJson({
    'enabled': true,
    'base_url': 'https://agent.example',
    'subscriptions': [
      {
        'name': 'github-prs',
        'description': 'PRs de la tienda',
        'events': ['pull_request'],
        'deliver': 'telegram',
        'prompt': 'Resume el PR.',
        'script': 'filter.py',
        'skills': <String>[],
        'secret_set': true,
        'enabled': false,
      },
    ],
  });
  final List<WebhookDraft> created = [];
  final List<(String, bool)> toggles = [];

  @override
  Future<WebhookSnapshot> webhookSnapshot() async => snapshot;

  @override
  Future<WebhookEnableResult> enableWebhooks() async =>
      const WebhookEnableResult(
        ok: true,
        enabled: true,
        restartStarted: false,
        needsRestart: false,
      );

  @override
  Future<WebhookCreateReceipt> createWebhook(WebhookDraft draft) async {
    created.add(draft);
    return WebhookCreateReceipt.fromJson({
      'name': draft.name,
      'events': draft.events,
      'deliver': draft.deliver,
      'secret_set': true,
      'enabled': true,
      'secret': 'nuevo-secreto-de-una-vez',
    });
  }

  @override
  Future<void> setWebhookEnabled(String name, bool enabled) async =>
      toggles.add((name, enabled));

  @override
  Future<void> removeWebhook(String name) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Editor implements HermesWebhookEditor {
  _Editor({this.keeps = true, this.error});

  final bool keeps;
  final Object? error;
  final List<(String, Map<String, dynamic>)> updates = [];

  @override
  Future<bool> keepsSecret() async => keeps;

  @override
  Future<WebhookRoute> updateWebhook(
    String name,
    Map<String, dynamic> changes,
  ) async {
    updates.add((name, changes));
    if (error case final e?) throw e;
    return WebhookRoute(name: name);
  }
}

Future<void> _openEdit(WidgetTester tester, String name) async {
  await tester.tap(find.byKey(ValueKey('webhook-menu-$name')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(ValueKey('webhook-edit-$name')));
  await tester.pumpAndSettle();
}

SavedConnection _other(String id, String label) => SavedConnection(
  id: id,
  label: label,
  host: '127.0.0.2',
  port: 8642,
  apiKey: '',
  agentsUrl: 'http://127.0.0.2:9',
);

void main() {
  group('one Bot Chat per bot (Desktop canonical-chat.ts)', () {
    test('a failed lookup never makes a new chat', () async {
      final registry = _Registry(lookupError: StateError('backend warming'));
      await expectLater(
        resolveCanonicalBotChat(_bot(), lookup: registry, probe: registry),
        throwsA(isA<BotChatRegistryUnconfirmed>()),
      );
      // Nor after a stale pointer.
      await expectLater(
        resolveCanonicalBotChat(
          _bot(pointer: 'gone'),
          lookup: registry,
          probe: registry,
        ),
        throwsA(isA<BotChatRegistryUnconfirmed>()),
      );
    });

    test(
      'a gateway without the lookup keeps the pointer and drops the pin',
      () async {
        final resolved = await resolveCanonicalBotChat(
          _bot(pointer: 'forever'),
          legacyPin: () async => 'pin',
        );
        expect(resolved.target.sessionId, 'forever');
        expect(resolved.retirePin, isTrue);
      },
    );

    test('a live Bot Chat at the pointer is opened, never a new one', () async {
      final registry = _Registry(
        probes: {'forever': const BotChatProbe(title: 'Bot Chat')},
      );
      final resolved = await resolveCanonicalBotChat(
        _bot(pointer: 'forever'),
        lookup: registry,
        probe: registry,
      );
      expect(resolved.target.sessionId, 'forever');
      // The pointer is the server's own registry answer: no second lookup,
      // so a gateway whose lookup misses hidden rows never blocks it.
      expect(registry.calls, ['probe forever']);
    });

    test(
      'an archived, renamed or missing pointer is confirmed absence',
      () async {
        for (final answer in <Object>[
          const BotChatProbe(title: 'Bot Chat', archived: true),
          const BotChatProbe(),
          const BotChatProbeMissing(),
        ]) {
          final registry = _Registry(probes: {'retired': answer});
          final resolved = await resolveCanonicalBotChat(
            _bot(pointer: 'retired'),
            lookup: registry,
            probe: registry,
          );
          expect(resolved.target.exists, isFalse, reason: '$answer');
          expect(resolved.target.source, BotChatTargetSource.create);
        }
      },
    );

    test('a probe that fails for another reason fails closed', () async {
      final registry = _Registry(probes: {'forever': StateError('offline')});
      await expectLater(
        resolveCanonicalBotChat(
          _bot(pointer: 'forever'),
          lookup: registry,
          probe: registry,
        ),
        throwsA(isA<BotChatRegistryUnconfirmed>()),
      );
    });

    test(
      'the registry row wins over the pointer and retires the pin',
      () async {
        final registry = _Registry(
          found: const AgentProfileSessionSummary(
            id: 'row',
            resolvedId: 'tip',
            title: 'Bot Chat',
          ),
        );
        final resolved = await resolveCanonicalBotChat(
          _bot(pointer: 'stale'),
          lookup: registry,
          probe: registry,
          legacyPin: () async => 'pin',
        );
        expect(resolved.target.sessionId, 'tip');
        expect(resolved.retirePin, isTrue);
        expect(registry.calls, ['probe stale', 'lookup ops']);
      },
    );

    test('a gateway that cannot title finds its chat by the pin', () async {
      // Live and untitled: the chat the app made there.
      var registry = _Registry(probes: {'pin': const BotChatProbe()});
      var resolved = await resolveCanonicalBotChat(
        _bot(),
        lookup: registry,
        probe: registry,
        legacyPin: () async => 'pin',
      );
      expect(resolved.target.sessionId, 'pin');
      expect(resolved.retirePin, isFalse);
      // Without session.info nothing shows it is that chat: a local pin is
      // never an identity on its own (spec 070 T206), so it goes.
      registry = _Registry(probes: {'pin': const BotChatProbeUnsupported()});
      resolved = await resolveCanonicalBotChat(
        _bot(),
        lookup: registry,
        probe: registry,
        legacyPin: () async => 'pin',
      );
      expect(resolved.target.exists, isFalse);
      expect(resolved.retirePin, isTrue);
      resolved = await resolveCanonicalBotChat(
        _bot(),
        lookup: registry,
        legacyPin: () async => 'pin',
      );
      expect(resolved.target.exists, isFalse);
      expect(resolved.retirePin, isTrue);
      // Gone or renamed by the owner: a new one, and the pin goes.
      for (final answer in <Object>[
        const BotChatProbeMissing(),
        const BotChatProbe(title: 'Notas'),
      ]) {
        registry = _Registry(probes: {'pin': answer});
        resolved = await resolveCanonicalBotChat(
          _bot(),
          lookup: registry,
          probe: registry,
          legacyPin: () async => 'pin',
        );
        expect(resolved.target.exists, isFalse);
        expect(resolved.retirePin, isTrue);
      }
    });

    test(
      'title unsupported: the kickoff persists it and its id is kept',
      () async {
        final gateway = FakeBotIntro()
          ..titleError = StateError('unknown method');
        final kept = <String>[];
        final born = await introduceNewBot(
          gateway,
          profile: 'research',
          kickoff: false,
          intro: 'hola',
          openAfter: const Duration(milliseconds: 50),
          untitled: (stored) async => kept.add(stored),
        );
        expect(born, 'stored-born');
        // Desktop's compat path: the prompt persists the lazy row.
        expect(gateway.submits, hasLength(1));
        expect(kept, ['stored-born']);
      },
    );

    test(
      'title conflict: the winner is adopted, nothing is sent or kept',
      () async {
        final gateway = FakeBotIntro()
          ..titleError = StateError('title already in use')
          ..winner = 'winner-1';
        final kept = <String>[];
        final born = await introduceNewBot(
          gateway,
          profile: 'research',
          kickoff: true,
          intro: 'hola',
          openAfter: const Duration(milliseconds: 50),
          untitled: (stored) async => kept.add(stored),
        );
        expect(born, isNull);
        expect(gateway.submits, isEmpty);
        expect(kept, isEmpty);
      },
    );

    test('a titled chat keeps no pin', () async {
      final gateway = FakeBotIntro();
      final kept = <String>[];
      await introduceNewBot(
        gateway,
        profile: 'research',
        kickoff: true,
        intro: 'hola',
        openAfter: const Duration(milliseconds: 50),
        untitled: (stored) async => kept.add(stored),
      );
      expect(kept, isEmpty);
    });
  });

  group('a bot proposal seen again (desktop review finding 1)', () {
    test('«already handled» is not an error to show', () {
      expect(
        workProposalAlreadyHandled(
          const ConsoleAgentsRpcException(
            method: 'work.create',
            code: -32000,
            reason: ConsoleAgentsRpcReason.refused,
            message:
                'this bot proposal was already handled and made no thread '
                '(bot_forbidden)',
          ),
        ),
        isTrue,
      );
      expect(
        workProposalAlreadyHandled(
          const ConsoleAgentsRpcException(
            method: 'work.create',
            code: -32000,
            reason: ConsoleAgentsRpcReason.refused,
            message: 'agent is off',
          ),
        ),
        isFalse,
      );
      expect(workProposalAlreadyHandled(StateError('x')), isFalse);
    });

    test('an old chat materializes nothing', () {
      final rows = [
        {'role': 'user', 'content': 'hola'},
        {
          'role': 'assistant',
          'tool_calls': [
            {
              'id': 'call-1',
              'function': {'name': 'work_create', 'arguments': '{}'},
            },
          ],
        },
        {
          'role': 'tool',
          'tool_call_id': 'call-1',
          'timestamp': 1000.0,
          'content':
              '{"ok":true,"materialized":false,"proposal":'
              '{"title":"T","brief":"B"}}',
        },
      ];
      final now = DateTime.fromMillisecondsSinceEpoch(1000 * 1000);
      expect(
        workProposalDrafts(rows, chatSession: 's', profile: 'p', now: now),
        hasLength(1),
      );
      expect(
        workProposalDrafts(
          rows,
          chatSession: 's',
          profile: 'p',
          now: now.add(workProposalMaxAge + const Duration(minutes: 1)),
        ),
        isEmpty,
      );
    });
  });

  group('«Te necesita» of every server (desktop review finding 5)', () {
    tearDown(WorkFeed.disposeShared);

    testWidgets('the watch sums every server and pauses in the background', (
      tester,
    ) async {
      final fake = FakeWork();
      final second = _other('c2', 'Casa');
      final watch = WorkServersWatch(
        connections: () => [fake.connection, second],
        hub: () => fake.hub,
      );
      addTearDown(watch.dispose);
      watch.sync();
      await settle(tester);
      // The fixture's count less its proposals, which the app starts
      // itself (owner, 29 nov) and never counts.
      final listed = FakeConsoleAgentsServer.resultOf('needs.list');
      final count =
          (listed['count'] as int) -
          (listed['needs'] as List)
              .where((n) => (n as Map)['kind'] == 'proposal')
              .length;
      expect(watch.feeds.keys, unorderedEquals(['c1', 'c2']));
      expect(watch.needsCount, count * 2);
      final besides = watch.needsBesides('c1');
      expect(besides, hasLength(count));
      expect(besides.every((row) => row.feed.connection.id == 'c2'), isTrue);
      // In the background it keeps no socket.
      watch.pause();
      expect(watch.feeds, isEmpty);
      watch.resume();
      expect(watch.feeds, hasLength(2));
      await endWork(tester);
    });

    testWidgets('a server without Hilos is let go', (tester) async {
      final fake = FakeWork(features: const []);
      final watch = WorkServersWatch(
        connections: () => [fake.connection],
        hub: () => fake.hub,
      );
      addTearDown(watch.dispose);
      watch.sync();
      await settle(tester);
      expect(watch.feeds, isEmpty);
      // Not asked again until the app comes back to the front.
      watch.sync();
      expect(watch.feeds, isEmpty);
      await endWork(tester);
    });

    testWidgets('without the app\'s agents directory nothing is followed', (
      tester,
    ) async {
      final fake = FakeWork();
      final watch = WorkServersWatch(
        connections: () => [fake.connection],
        hub: () => null,
      );
      addTearDown(watch.dispose);
      watch.sync();
      expect(watch.feeds, isEmpty);
      await endWork(tester);
    });

    test('a need of another server says its server and opens there', () {
      final other = _other('c2', 'Casa');
      const work = Work(
        id: 'wrk_x',
        title: 'Arreglar',
        state: WorkState.running,
      );
      final ask = HomeThreadAsk(
        key: 'c2/need_1',
        title: 'Arreglar',
        kind: WorkNeedKind.approval,
        work: work,
        connection: other,
        server: other.label,
      );
      final now = HomeNow.derive(
        chats: const [],
        bots: const [],
        rooms: const [],
        approvals: const [],
        questions: const [],
        threadAsks: [ask],
      );
      expect(now.asks.single.where, 'Arreglar · Casa');
      HomeThreadAsk? opened;
      Work? openedWork;
      final actions = HomeBoardActions(
        answer: (_, {required allow}) async {},
        viewApproval: (_) {},
        openChat: (_) {},
        openRoom: (_) {},
        openBot: (_) {},
        openAutomation: (_) {},
        openServer: () {},
        openSessions: () {},
        openThread: (w) => openedWork = w,
        openThreadAsk: (a) => opened = a,
      );
      actions.open(ask);
      expect(opened?.connection?.id, 'c2');
      expect(openedWork, isNull);
    });

    // The menu had a «Hilos» entry with every server's number; threads now
    // live in their chat, and another server's needs on Home (above).
    testWidgets('the menu has no «Hilos» entry, not for any server', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final fake = FakeWork();
      final second = _other('c2', 'Casa');
      // What used to paint the entry: the app's agents directory and the
      // watch over every server, both with Hilos.
      ConsoleAgentsDirectory.instance = ConsoleAgentsDirectory(hub: fake.hub);
      addTearDown(() => ConsoleAgentsDirectory.instance = null);
      final watch = WorkServersWatch.instance = WorkServersWatch(
        connections: () => [fake.connection, second],
        hub: () => fake.hub,
      )..sync();
      addTearDown(watch.dispose);
      SharedPreferences.setMockInitialValues({});
      final manager = await ConnectionManager.create(
        await SharedPreferences.getInstance(),
      );
      final scaffold = GlobalKey<ScaffoldState>();
      await tester.pumpWidget(
        workApp(
          Scaffold(
            key: scaffold,
            drawer: HermesDrawer(
              connection: fake.connection,
              connManager: manager,
              current: DrawerSection.home,
              recentSessionsClientFactory: (saved) => testApiClient(
                baseUrl: saved.baseUrl,
                httpClient: MockClient(
                  (_) async => http.Response(
                    jsonEncode({'sessions': <Object>[], 'total': 0}),
                    200,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      scaffold.currentState!.openDrawer();
      await settle(tester);
      // The menu is open and both servers have needs to tell.
      expect(find.byType(HermesDrawer), findsOneWidget);
      expect(find.text('Nuevo chat'), findsWidgets);
      expect(watch.feeds.keys, unorderedEquals(['c1', 'c2']));
      expect(watch.needsBesides('c1'), isNotEmpty);
      expect(find.byKey(const ValueKey('drawer-threads')), findsNothing);
      expect(find.byKey(const ValueKey('drawer-work-server-c1')), findsNothing);
      expect(find.byKey(const ValueKey('drawer-work-server-c2')), findsNothing);
      expect(find.textContaining(RegExp(r'^Hilos')), findsNothing);
      await endWork(tester);
    });

    test('a helper\'s card says which helper asks', () {
      final needs = WorkNeeds.fromJson(
        FakeConsoleAgentsServer.resultOf('needs.list'),
      );
      final notices = workNeedNotices(needs, (agent) => 'Claude Code');
      final helper = notices.firstWhere(
        (n) => n.needId == 'need_apr_SubAAAAAAAAAAAAAAAAAAA',
      );
      expect(helper.who, 'Claude Code · general-purpose');
      expect(helper.workId, startsWith('wrk_'));
      expect(notices.first.who, 'Claude Code');
    });
  });

  group('webhooks: edit keeping the secret (gap e)', () {
    test('only what changed is sent', () {
      final before = WebhookRoute(
        name: 'h',
        description: 'd',
        events: const ['push'],
        deliver: 'telegram',
        prompt: 'p',
      );
      final after = WebhookDraft(
        name: 'h',
        description: 'd',
        events: const ['push', 'pull_request'],
        deliver: 'telegram',
        prompt: 'p2',
      );
      expect(webhookEditChanges(before, after), {
        'events': ['push', 'pull_request'],
        'prompt': 'p2',
      });
      expect(
        webhookEditChanges(
          before,
          WebhookDraft(
            name: 'h',
            description: 'd',
            events: const ['push'],
            deliver: 'telegram',
            prompt: 'p',
          ),
        ),
        isEmpty,
      );
    });

    Widget screen(_Webhooks gateway, {HermesWebhookEditor? editor}) => workApp(
      AdminIntegrationsScreen(
        gateway: gateway,
        webhookGateway: gateway,
        webhookEditor: editor,
        initialSection: AdminIntegrationsSection.webhooks,
      ),
    );

    testWidgets('with webhooks.update it edits in place', (tester) async {
      final gateway = _Webhooks();
      final editor = _Editor();
      await tester.pumpWidget(screen(gateway, editor: editor));
      await tester.pumpAndSettle();
      await _openEdit(tester, 'github-prs');
      // The name is fixed and the form says the secret stays.
      expect(
        find.byKey(const ValueKey('webhook-edit-surface')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<TextField>(
              find.descendant(
                of: find.byKey(const ValueKey('webhook-draft-name')),
                matching: find.byType(TextField),
              ),
            )
            .enabled,
        isFalse,
      );
      await tester.enterText(
        find.byKey(const ValueKey('webhook-draft-prompt')),
        'Resume el PR y avisa si falla CI.',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('webhook-draft-submit')));
      await tester.pumpAndSettle();
      expect(editor.updates.single.$1, 'github-prs');
      expect(editor.updates.single.$2, {
        'prompt': 'Resume el PR y avisa si falla CI.',
      });
      expect(gateway.created, isEmpty);
      expect(find.text('nuevo-secreto-de-una-vez'), findsNothing);
    });

    testWidgets('changed meanwhile: it says so and reads it again', (
      tester,
    ) async {
      final gateway = _Webhooks();
      final editor = _Editor(error: const WebhookEditConflict());
      await tester.pumpWidget(screen(gateway, editor: editor));
      await tester.pumpAndSettle();
      await _openEdit(tester, 'github-prs');
      await tester.enterText(
        find.byKey(const ValueKey('webhook-draft-description')),
        'Otra',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('webhook-draft-submit')));
      await tester.pumpAndSettle();
      expect(editor.updates, hasLength(1));
      expect(gateway.created, isEmpty);
      expect(
        find.textContaining('cambió mientras lo editabas'),
        findsOneWidget,
      );
    });

    testWidgets('without it, editing re-creates only after a yes', (
      tester,
    ) async {
      final gateway = _Webhooks();
      await tester.pumpWidget(screen(gateway, editor: _Editor(keeps: false)));
      await tester.pumpAndSettle();
      await _openEdit(tester, 'github-prs');
      // The owner is told the secret changes before any form.
      expect(find.textContaining('cambiar su secreto'), findsOneWidget);
      await tester.tap(find.text('Crear de nuevo'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('webhook-draft-description')),
        'Otra',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('webhook-draft-submit')));
      await tester.pumpAndSettle();
      final draft = gateway.created.single;
      expect(draft.name, 'github-prs');
      // Nothing of the old one is lost: its script and its «off».
      expect(draft.script, 'filter.py');
      expect(gateway.toggles, [('github-prs', false)]);
      // The new secret is shown once.
      expect(find.text('nuevo-secreto-de-una-vez'), findsOneWidget);
    });

    testWidgets('a «no» re-creates nothing', (tester) async {
      final gateway = _Webhooks();
      await tester.pumpWidget(screen(gateway));
      await tester.pumpAndSettle();
      await _openEdit(tester, 'github-prs');
      await tester.tap(find.text('Cancelar').last);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('webhook-edit-surface')), findsNothing);
      expect(gateway.created, isEmpty);
    });

    test('the plugin editor follows webhooks_update and names the '
        'profile', () async {
      addTearDown(WorkFeed.disposeShared);
      final fake = FakeWork();
      final editor = ConsoleAgentsWebhookEditor(
        fake.connection,
        profile: 'atlas',
        hub: fake.hub,
        readyTimeout: const Duration(seconds: 2),
      );
      expect(await editor.keepsSecret(), isTrue);
      await editor.updateWebhook('github-prs', {'prompt': 'x'});
      expect(fake.client.sent('webhooks.update').single, {
        'profile': 'atlas',
        'name': 'github-prs',
        'changes': {'prompt': 'x'},
      });
      fake.client.answers['webhooks.update'] = (_) =>
          throw const ConsoleAgentsRpcException(
            method: 'webhooks.update',
            code: -32000,
            reason: ConsoleAgentsRpcReason.busy,
            message: 'changed',
          );
      await expectLater(
        editor.updateWebhook('github-prs', {'prompt': 'y'}),
        throwsA(isA<WebhookEditConflict>()),
      );
      fake.client.said.remove('webhooks_update');
      expect(await editor.keepsSecret(), isFalse);
    });
  });
}
