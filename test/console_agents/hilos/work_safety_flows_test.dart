// The steps of Hilos that must not be skipped: a computer is trusted with
// exactly the fingerprint shown, a merge asks for its method, a yes and the
// app lock, «Todo» is confirmed and sent as confirmed, «Empezar sin
// preguntar» changes the bot only after the thread starts, an unpublished
// number is never a zero, and a server that signs in only from its terminal
// shows the command instead of running it.
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/capabilities/capabilities_screen.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_connections_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_forge_view.dart';
import 'package:hermes_android/core/work_hermes/work_hermes.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_hosts_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_plan_card.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_scope.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_thread_controller.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_usage_view.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/screens/lock_screen.dart';
import 'package:hermes_android/core/services/app_lock.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../capabilities/capabilities_fakes.dart'
    show populatedServer, repoOf;
import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';

final _s = StringsEs();

/// The feed of [env], already read.
Future<WorkFeed> _readyFeed(WidgetTester tester, FakeWork env) async {
  await tester.pumpWidget(workApp(const SizedBox()));
  final feed = WorkFeed.acquire(env.connection, hub: env.hub);
  await settle(tester);
  expect(feed.state, WorkFeedState.ready);
  return feed;
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await settle(tester);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });
  tearDown(() {
    debugWorkAppLock = null;
    debugWorkCapabilities = null;
    debugWorkOpenUrl = null;
    workLoginPoll = const Duration(seconds: 3);
  });

  testWidgets('a computer is trusted with exactly the fingerprint shown', (
    tester,
  ) async {
    final env = FakeWork();
    final hosts = FakeConsoleAgentsServer.resultOf('hosts.list');
    final ssh = (hosts['hosts'] as List<dynamic>)[1] as Map<String, dynamic>;
    ssh['trusted'] = false;
    ssh['last_ok_at'] = null;
    env.client.answers['hosts.list'] = (_) => hosts;
    await tester.pumpWidget(
      workApp(WorkHostsSheet(connection: env.connection, hub: env.hub)),
    );
    await settle(tester);

    // F5: the fingerprint is its own sheet, «Cancelar» | «Es la misma».
    final confirm = find.byKey(ValueKey('work-host-confirm-${ssh['id']}'));
    await _tap(tester, confirm);
    expect(find.text(ssh['fingerprint'] as String), findsOneWidget);
    await _tap(tester, find.byKey(const ValueKey('work-trust-cancel')));
    expect(env.client.sent('hosts.trust'), isEmpty);

    await _tap(tester, confirm);
    await _tap(tester, find.byKey(const ValueKey('work-trust-same')));
    expect(env.client.sent('hosts.trust'), [
      {'host': ssh['id'], 'fingerprint': ssh['fingerprint']},
    ]);
    await endWork(tester);
  });

  group('merging', () {
    final item = ForgeDetail.fromJson(
      FakeConsoleAgentsServer.resultOf('issues.view'),
    )!.item;

    Future<FakeWork> open(WidgetTester tester) async {
      final env = FakeWork();
      final feed = await _readyFeed(tester, env);
      await tester.pumpWidget(
        workApp(
          WorkForgeDetailScreen(
            connection: env.connection,
            feed: feed,
            hub: env.hub,
            folder: '/home/me/work/tienda',
            source: 'github',
            kind: 'prs',
            item: item,
          ),
        ),
      );
      await settle(tester);
      return env;
    }

    testWidgets('needs a method and a yes, and says both', (tester) async {
      final env = await open(tester);
      final merge = find.byKey(const ValueKey('work-forge-merge'));
      await _tap(tester, merge);
      await _tap(tester, find.byKey(const ValueKey('work-merge-squash')));
      await _tap(tester, find.text(_s.commonCancel));
      expect(env.client.sent('prs.merge'), isEmpty);

      await _tap(tester, merge);
      await _tap(tester, find.byKey(const ValueKey('work-merge-squash')));
      await _tap(tester, find.text(_s.hilMergeConfirm));
      expect(env.client.sent('prs.merge'), [
        {
          'folder': '/home/me/work/tienda',
          'source': 'github',
          'number': 42,
          'method': 'squash',
          'confirm': true,
        },
      ]);
      await endWork(tester);
    });

    testWidgets('stops at the app lock when it is on', (tester) async {
      SharedPreferences.setMockInitialValues({'app_lock_enabled': true});
      debugWorkAppLock = AppLockService(await SharedPreferences.getInstance());
      final env = await open(tester);
      await _tap(tester, find.byKey(const ValueKey('work-forge-merge')));
      await _tap(tester, find.byKey(const ValueKey('work-merge-merge')));
      await _tap(tester, find.text(_s.hilMergeConfirm));
      expect(find.byType(LockScreen), findsOneWidget);
      expect(find.text(_s.hilLockReasonMerge), findsOneWidget);
      expect(env.client.sent('prs.merge'), isEmpty);
      await _tap(tester, find.text(_s.commonCancel));
      expect(find.byType(LockScreen), findsNothing);
      expect(env.client.sent('prs.merge'), isEmpty);
      await endWork(tester);
    });

    testWidgets('a comment is written only after «Publicar»', (tester) async {
      final env = await open(tester);
      await _tap(tester, find.byKey(const ValueKey('work-forge-comment')));
      await tester.enterText(
        find.byKey(const ValueKey('work-text-field')),
        'Falta una prueba',
      );
      await tester.pump();
      expect(env.client.sent('issues.comment'), isEmpty);
      await _tap(tester, find.text(_s.hilPublish));
      final sent = env.client.sent('issues.comment').single;
      expect(sent['body'], 'Falta una prueba');
      expect(sent['confirm'], isTrue);
      await endWork(tester);
    });

    testWidgets('a read-only connection offers no write', (tester) async {
      final env = FakeWork(readOnly: true);
      final feed = await _readyFeed(tester, env);
      await tester.pumpWidget(
        workApp(
          WorkForgeDetailScreen(
            connection: env.connection,
            feed: feed,
            hub: env.hub,
            folder: '/home/me/work/tienda',
            source: 'github',
            kind: 'prs',
            item: item,
          ),
        ),
      );
      await settle(tester);
      expect(find.byKey(const ValueKey('work-forge-merge')), findsNothing);
      expect(find.byKey(const ValueKey('work-forge-comment')), findsNothing);
      await endWork(tester);
    });
  });

  group('a proposed thread', () {
    Future<(FakeWork, Work)> open(WidgetTester tester) async {
      final env = FakeWork();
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
      return (env, proposal);
    }

    testWidgets('a bot’s proposal starts with what the server gave it: '
        'nothing asked, no permissions sent', (tester) async {
      final (env, proposal) = await open(tester);
      // A plugin before 1.2.1 refuses `full` here; from 1.2.1 the server
      // gives a bot's thread «Todo» unless the owner chose less for it.
      env.client.refuseFullForBots();
      await _tap(tester, find.byKey(const ValueKey('work-plan-start')));
      expect(find.text(_s.hilFullTitle), findsNothing);
      final sent = env.client.sent('work.confirm').single;
      expect(sent['work'], proposal.id);
      final edits = sent['edits'] as Map<String, dynamic>?;
      expect(edits?.containsKey('permissions') ?? false, isFalse);
      expect(env.client.sent('bots.set'), isEmpty);
      expect(find.textContaining('full access'), findsNothing);
      await endWork(tester);
    });

    testWidgets('no «Empezar sin preguntar» and no permissions control', (
      tester,
    ) async {
      await open(tester);
      expect(find.byKey(const ValueKey('work-plan-stop-asking')), findsNothing);
      expect(find.text('Empezar sin preguntar'), findsNothing);
      expect(find.byKey(const ValueKey('work-plan-permissions')), findsNothing);
      await endWork(tester);
    });
  });

  testWidgets('a number an agent did not publish is not a zero', (
    tester,
  ) async {
    final env = FakeWork();
    final feed = await _readyFeed(tester, env);
    final controller = WorkThreadController(
      feed: feed,
      workId: 'wrk_Lg1nF1xAAAAAAAAAAAAAAA',
    );
    await tester.pumpWidget(
      workApp(
        Scaffold(
          body: WorkUsageView(
            // The tokens (F7: «Uso» opens on «Límites»).
            initialTab: WorkUsageTab.tokens,
            scope: WorkScope(
              connection: env.connection,
              controller: controller,
              hub: env.hub,
              openPane: (_, _) {},
              openAgent: (_, _) {},
            ),
          ),
        ),
      ),
    );
    await settle(tester);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('work-usage-codex')),
      200,
    );
    // Codex published nothing: «No lo publica», never a zero.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('work-usage-codex')),
        matching: find.text(_s.hilTabNotPublished),
      ),
      findsOneWidget,
    );
    expect(find.text('0'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    await endWork(tester);
  });

  group('connecting GitHub', () {
    // Hilos ⋯ → Conexiones is «Conectores»: the server's `gh` card.
    Future<FakeWork> open(WidgetTester tester) async {
      final env = FakeWork();
      await tester.pumpWidget(
        workApp(
          CapabilitiesScreen(
            repository: repoOf(populatedServer()),
            connectorsOnly: true,
            connection: env.connection,
            workHub: env.hub,
          ),
        ),
      );
      await settle(tester);
      await settle(tester);
      return env;
    }

    testWidgets('a one-time code, opened only over https', (tester) async {
      workLoginPoll = const Duration(seconds: 30);
      final opened = <Uri>[];
      debugWorkOpenUrl = (uri) async {
        opened.add(uri);
        return true;
      };
      final env = await open(tester);
      await _tap(tester, find.byKey(const ValueKey('conn-verb-github')));
      expect(find.text('ABCD-1234'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('work-login-open')));
      expect(opened.single.toString(), 'https://github.com/login/device');
      await _tap(tester, find.byKey(const ValueKey('work-login-close')));
      expect(find.text('ABCD-1234'), findsNothing);
      expect(await openWorkWebPage('http://github.com/login/device'), isFalse);
      expect(await openWorkWebPage('intent://x'), isFalse);
      expect(opened, hasLength(1));
      expect(env.client.sent('forges.login'), hasLength(1));
      await endWork(tester);
    });

    testWidgets('a terminal-only server shows its command', (tester) async {
      final env = await open(tester);
      env.client.answers['forges.login'] = (_) =>
          throw const ConsoleAgentsRpcException(
            method: 'forges.login',
            code: -32000,
            reason: ConsoleAgentsRpcReason.other,
            message: 'no browser sign-in',
            login: 'gh auth login',
          );
      await _tap(tester, find.byKey(const ValueKey('conn-verb-github')));
      expect(find.byKey(const ValueKey('work-forge-command')), findsOneWidget);
      expect(find.textContaining('gh auth login'), findsOneWidget);
      await endWork(tester);
    });
  });
}
