// Console Code accounts per agent in Hilos (PROTOCOL §10.20, word
// `accounts`): the picker shows only with the word, on this server itself and
// for an agent with accounts; the account travels exactly in
// `work.create.agents[]`, `work.confirm.edits.agents[]` and `work.add_agent`;
// the dashboard's own sign-in sends nothing; rows and the use say it.
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_accounts.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_actions.dart'
    show workFullWarnedKey;
import 'package:hermes_android/core/console_agents/ui/work/work_new_sheet.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_plan_card.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_scope.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_thread_controller.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_usage_view.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';

final _s = StringsEs();
const _running = 'wrk_Lg1nF1xAAAAAAAAAAAAAAA';
const _ssh = 'ssh_Lab0AAAAAAAAAAAAAAAAAA';

/// Every word but `accounts`.
final List<String> _withoutAccounts = [
  for (final word in FakeConsoleAgentsServer.allFeatures)
    if (word != 'accounts') word,
];

/// A fake server whose Claude Code has two Console Code accounts.
FakeWork _env({List<String>? features}) {
  final env = FakeWork(features: features);
  env.client.agentRows.first['accounts'] = ['default', 'personal', 'trabajo'];
  return env;
}

Future<WorkFeed> _readyFeed(WidgetTester tester, FakeWork env) async {
  await tester.pumpWidget(workApp(const SizedBox()));
  final feed = WorkFeed.acquire(env.connection, hub: env.hub);
  await settle(tester);
  expect(feed.state, WorkFeedState.ready);
  return feed;
}

Finder _key(String key) => find.byKey(ValueKey(key));

Future<void> _tap(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      finder,
      120,
      scrollable: find
          .descendant(
            of: find.byType(ListView).last,
            matching: find.byType(Scrollable),
          )
          .first,
    );
  }
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await settle(tester);
}

void _size(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> _newScreen(
  WidgetTester tester,
  FakeWork env,
  WorkFeed feed, {
  String? host,
  double textScale = 1,
}) async {
  await tester.pumpWidget(
    workApp(
      WorkNewScreen(
        connection: env.connection,
        feed: feed,
        hub: env.hub,
        host: host,
        folder: host == null ? '/home/me/work/tienda' : null,
      ),
      textScale: textScale,
    ),
  );
  await settle(tester);
}

WorkScope _scope(FakeWork env, WorkThreadController controller) => WorkScope(
  connection: env.connection,
  controller: controller,
  hub: env.hub,
  openPane: (_, _) {},
  openAgent: (_, _) {},
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  group('rules', () {
    testWidgets('only with the word, on this server, for an agent with '
        'accounts', (tester) async {
      final env = _env();
      final feed = await _readyFeed(tester, env);
      expect(workAccountOptions(feed, 'claude'), [
        'default',
        'personal',
        'trabajo',
      ]);
      // Codex lists none here: nothing to choose.
      expect(workAccountOptions(feed, 'codex'), isEmpty);
      expect(workAccountsOffered(feed, local: true), isTrue);
      expect(workAccountsOffered(feed, local: false), isFalse);
      expect(workAccountsOffered(feed, local: true, adopt: true), isFalse);
      expect(workAccountToSend('default'), isNull);
      expect(workAccountToSend(null), isNull);
      expect(workAccountToSend('trabajo'), 'trabajo');
      expect(workAccountLabel(_s, null), _s.hilAPanelSession);
      expect(workAccountLabel(_s, 'trabajo'), 'trabajo');
      expect(workAccountNote(_s, 'default'), isNull);
      await endWork(tester);

      final without = _env(features: _withoutAccounts);
      final plain = await _readyFeed(tester, without);
      expect(workAccountOptions(plain, 'claude'), isEmpty);
      expect(workAccountsOffered(plain, local: true), isFalse);
      await endWork(tester);
    });
  });

  group('new thread', () {
    // «Todo» is every thread's default now (owner, 29 nov); its one
    // sentence of warning was already said on this phone.
    setUp(
      () => SharedPreferences.setMockInitialValues({workFullWarnedKey: true}),
    );

    testWidgets('«Todo» always: no permissions row, nothing asked, sent '
        'with confirm_full', (tester) async {
      final env = _env();
      final feed = await _readyFeed(tester, env);
      await _newScreen(tester, env, feed);
      // The Hermes profile governs what the agents may do (owner): a thread
      // is born with everything and the sheet asks nothing about it.
      expect(_key('work-new-permissions'), findsNothing);
      expect(_key('work-new-permissions-help'), findsNothing);
      expect(find.text(_s.hilPermFull), findsNothing);
      expect(find.text('Empezar sin preguntar'), findsNothing);
      await tester.scrollUntilVisible(
        _key('work-new-brief'),
        -200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.enterText(_key('work-new-brief'), 'Arregla el login');
      await settle(tester);
      await _tap(tester, _key('work-new-create'));
      final sent = env.client.sent('work.create').single;
      expect(sent['permissions'], 'full');
      expect(sent['confirm_full'], isTrue);
      await endWork(tester);
    });

    testWidgets('the account goes in work.create.agents[]', (tester) async {
      final env = _env();
      final feed = await _readyFeed(tester, env);
      await _newScreen(tester, env, feed);
      await tester.enterText(_key('work-new-brief'), 'Arregla el login');
      await settle(tester);
      await _tap(tester, _key('work-new-code'));
      expect(_key('work-new-member-account'), findsOneWidget);
      await _tap(tester, _key('work-new-member-account'));
      // The phone names accounts by their id, and says why.
      expect(find.text(_s.hilAHelp), findsOneWidget);
      expect(_key('work-account-option-default'), findsOneWidget);
      await _tap(tester, _key('work-account-option-personal'));
      expect(
        find.textContaining(_s.hilAAccountRow('personal')),
        findsOneWidget,
      );
      // The reviewer (Codex) has no accounts here: no picker.
      await _tap(tester, _key('work-new-review'));
      expect(_key('work-new-member-account'), findsNothing);
      await tester.tapAt(const Offset(4, 4));
      await settle(tester);
      await _tap(tester, _key('work-new-create'));
      final agents = env.client.sent('work.create').single['agents'] as List;
      expect(agents.first, {
        'agent': 'claude',
        'role': 'code',
        'account': 'personal',
      });
      expect((agents.last as Map).containsKey('account'), isFalse);
      await endWork(tester);
    });

    testWidgets('the panel\'s own sign-in sends nothing', (tester) async {
      final env = _env();
      final feed = await _readyFeed(tester, env);
      await _newScreen(tester, env, feed);
      await tester.enterText(_key('work-new-brief'), 'Arregla el login');
      await settle(tester);
      await _tap(tester, _key('work-new-code'));
      await _tap(tester, _key('work-new-member-account'));
      await _tap(tester, _key('work-account-option-trabajo'));
      await _tap(tester, _key('work-new-code'));
      await _tap(tester, _key('work-new-member-account'));
      await _tap(tester, _key('work-account-option-default'));
      await _tap(tester, _key('work-new-create'));
      final agents = env.client.sent('work.create').single['agents'] as List;
      for (final agent in agents) {
        expect((agent as Map).containsKey('account'), isFalse);
      }
      await endWork(tester);
    });

    testWidgets('no picker on an SSH computer nor without the word', (
      tester,
    ) async {
      final env = _env();
      final feed = await _readyFeed(tester, env);
      await _newScreen(tester, env, feed, host: _ssh);
      await _tap(tester, _key('work-new-code'));
      expect(_key('work-new-member-agent'), findsOneWidget);
      expect(_key('work-new-member-account'), findsNothing);
      await endWork(tester);

      final plain = _env(features: _withoutAccounts);
      final plainFeed = await _readyFeed(tester, plain);
      await _newScreen(tester, plain, plainFeed);
      await tester.enterText(_key('work-new-brief'), 'Arregla el login');
      await settle(tester);
      await _tap(tester, _key('work-new-code'));
      expect(_key('work-new-member-agent'), findsOneWidget);
      expect(_key('work-new-member-account'), findsNothing);
      await tester.tapAt(const Offset(4, 4));
      await settle(tester);
      await _tap(tester, _key('work-new-create'));
      final agents = plain.client.sent('work.create').single['agents'] as List;
      for (final agent in agents) {
        expect((agent as Map).containsKey('account'), isFalse);
      }
      await endWork(tester);
    });

    testWidgets('a refused account is said in the app\'s language', (
      tester,
    ) async {
      final env = _env();
      env.client.answers['work.create'] = (_) =>
          throw const ConsoleAgentsRpcException(
            method: 'work.create',
            code: -32000,
            reason: ConsoleAgentsRpcReason.notFound,
            message: 'no such account folder',
          );
      final feed = await _readyFeed(tester, env);
      await _newScreen(tester, env, feed);
      await tester.enterText(_key('work-new-brief'), 'Arregla el login');
      await settle(tester);
      await _tap(tester, _key('work-new-code'));
      await _tap(tester, _key('work-new-member-account'));
      await _tap(tester, _key('work-account-option-trabajo'));
      await _tap(tester, _key('work-new-create'));
      await tester.scrollUntilVisible(
        _key('work-new-error'),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text(_s.hilAAccountGone), findsOneWidget);
      expect(find.textContaining('no such account'), findsNothing);
      await endWork(tester);
    });

    for (final (size, scale) in const [
      (Size(360, 780), 1.0),
      (Size(360, 780), 1.6),
      (Size(933, 704), 1.0),
      (Size(933, 704), 1.6),
    ]) {
      testWidgets('fits ${size.width.round()} wide, text × $scale', (
        tester,
      ) async {
        _size(tester, size);
        final semantics = tester.ensureSemantics();
        final env = _env();
        final feed = await _readyFeed(tester, env);
        await _newScreen(tester, env, feed, textScale: scale);
        await _tap(tester, _key('work-new-code'));
        await _tap(tester, _key('work-new-member-account'));
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await _tap(tester, _key('work-account-option-trabajo'));
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        semantics.dispose();
        await endWork(tester);
      });
    }
  });

  group('plan card', () {
    testWidgets('the account goes in work.confirm.edits.agents[]', (
      tester,
    ) async {
      final env = _env();
      final feed = await _readyFeed(tester, env);
      final proposal = feed.works.firstWhere(
        (w) => w.state == WorkState.proposed,
      );
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: SingleChildScrollView(
              child: WorkPlanCard(
                connection: env.connection,
                feed: feed,
                hub: env.hub,
                work: proposal,
              ),
            ),
          ),
        ),
      );
      await settle(tester);
      await _tap(tester, _key('work-plan-code'));
      await _tap(tester, _key('work-plan-member-account'));
      await _tap(tester, _key('work-account-option-trabajo'));
      expect(find.textContaining(_s.hilAAccountRow('trabajo')), findsWidgets);
      await _tap(tester, _key('work-plan-start'));
      final edits =
          env.client.sent('work.confirm').single['edits']
              as Map<String, dynamic>;
      expect(edits['agents'], [
        {'agent': 'claude', 'role': 'code', 'account': 'trabajo'},
      ]);
      await endWork(tester);
    });

    testWidgets('an untouched team sends no agents: accounts stay', (
      tester,
    ) async {
      final env = _env();
      final feed = await _readyFeed(tester, env);
      final proposal = feed.works.firstWhere(
        (w) => w.state == WorkState.proposed,
      );
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: SingleChildScrollView(
              child: WorkPlanCard(
                connection: env.connection,
                feed: feed,
                hub: env.hub,
                work: proposal,
              ),
            ),
          ),
        ),
      );
      await settle(tester);
      await _tap(tester, _key('work-plan-start'));
      final edits =
          env.client.sent('work.confirm').single['edits']
              as Map<String, dynamic>?;
      expect(edits?.containsKey('agents') ?? false, isFalse);
      await endWork(tester);
    });
  });

  group('use', () {
    Future<void> usage(WidgetTester tester, FakeWork env) async {
      final feed = await _readyFeed(tester, env);
      final controller = WorkThreadController(feed: feed, workId: _running);
      await settle(tester);
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: WorkUsageView(
              // The sums by account are tokens (F7: «Uso» opens on
              // «Límites»).
              initialTab: WorkUsageTab.tokens,
              scope: _scope(env, controller),
            ),
          ),
        ),
      );
      await settle(tester);
      addTearDown(controller.dispose);
    }

    testWidgets('by agent and account; the panel\'s own sign-in named', (
      tester,
    ) async {
      final env = _env();
      await usage(tester, env);
      final section = _key('work-usage-accounts');
      await tester.scrollUntilVisible(section, 300);
      expect(section, findsOneWidget);
      final mine = _key('work-usage-account-claude-trabajo');
      await tester.scrollUntilVisible(mine, 200);
      expect(mine, findsOneWidget);
      final panel = _key('work-usage-account-codex-default');
      await tester.scrollUntilVisible(panel, 200);
      expect(
        find.descendant(
          of: panel,
          matching: find.textContaining(_s.hilAPanelSession),
        ),
        findsOneWidget,
      );
      // Codex published nothing: said so, never a zero.
      expect(
        find.descendant(of: panel, matching: find.text(_s.hilUsageNone)),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
      await endWork(tester);
    });

    testWidgets('without the word no section', (tester) async {
      final env = _env(features: _withoutAccounts);
      await usage(tester, env);
      expect(_key('work-usage-accounts'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await endWork(tester);
    });
  });
}
