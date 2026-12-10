// The plan card, «Dónde» and the clone of the second pass of Hilos
// (PROTOCOL §10.19 `repos.clone`, the 66f676b behaviours): what each
// button sends, in which order, and that nothing is sent without the
// owner's yes.
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_clone_sheet.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_hosts_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_actions.dart'
    show workAgentOnlyFull, workFullWarnedKey;
import 'package:hermes_android/core/console_agents/ui/work/work_new_sheet.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_plan_card.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/work_hermes/work_bot_tools.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';

final _s = StringsEs();
const _ssh = 'ssh_Lab0AAAAAAAAAAAAAAAAAA';

Future<WorkFeed> _readyFeed(WidgetTester tester, FakeWork env) async {
  await tester.pumpWidget(workApp(const SizedBox()));
  final feed = WorkFeed.acquire(env.connection, hub: env.hub);
  await settle(tester);
  expect(feed.state, WorkFeedState.ready);
  return feed;
}

/// Builds [finder] when it sits below the fold of a lazy list.
Future<void> _reach(WidgetTester tester, Finder finder) async {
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
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await _reach(tester, finder);
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await settle(tester);
}

Finder _key(String key) => find.byKey(ValueKey(key));

void _size(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    workClonePoll = const Duration(milliseconds: 10);
  });
  tearDown(() {
    debugWorkReloadBotTools = null;
    workClonePoll = const Duration(milliseconds: 1500);
  });

  group('pure rules', () {
    test('a clone address follows Console Code’s clone_source', () {
      expect(
        workCloneCheck('https://github.com/me/tienda.git').folder,
        'tienda',
      );
      expect(workCloneCheck('https://gitlab.com/me/notas/').folder, 'notas');
      expect(workCloneCheck('https://x.test/a', 'notas-2').folder, 'notas-2');
      for (final bad in [
        'git@github.com:me/x.git',
        'http://github.com/me/x',
        'https://token@github.com/me/x.git',
        'https://github.com/me/x?token=1',
        'https://github.com/me/x#main',
        'https://x.test/.git',
        'https://x.test/a/%2Db',
        'file:///tmp/a',
      ]) {
        expect(workCloneCheck(bad).problem, WorkCloneProblem.url, reason: bad);
      }
      for (final name in ['.hidden', '-x', 'a b', 'ñ']) {
        expect(
          workCloneCheck('https://x.test/a', name).problem,
          WorkCloneProblem.name,
          reason: name,
        );
      }
    });

    test('a clone error is said in the app’s language (finding 9)', () {
      final known = workCloneErrorText(
        _s,
        reason: 'refused',
        message: 'a file or folder of that name is already there',
      );
      expect(known.text, _s.hilTCloneExists);
      expect(known.detail, isNull);
      expect(
        workCloneErrorText(_s, reason: 'limit', message: 'two clones…').text,
        _s.hilTCloneLimit,
      );
      // git's own last line is only the detail, never the main text.
      final git = workCloneErrorText(
        _s,
        reason: 'refused',
        message: "fatal: could not read Username for 'https://gitlab.com'",
      );
      expect(git.text, _s.hilTCloneFailed);
      expect(git.detail, startsWith('fatal:'));
    });

    testWidgets('OpenCode runs only with «Todo» on an SSH computer', (
      tester,
    ) async {
      final env = FakeWork();
      final feed = await _readyFeed(tester, env);
      expect(workAgentOnlyFull(feed, 'opencode', ssh: true), isTrue);
      expect(workAgentOnlyFull(feed, 'opencode', ssh: false), isFalse);
      expect(workAgentOnlyFull(feed, 'claude', ssh: true), isFalse);
      await endWork(tester);
    });
  });

  group('plan card', () {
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

    testWidgets('a second coder is added with its part', (tester) async {
      final (env, proposal) = await open(tester);
      await _tap(tester, _key('work-plan-add-agent'));
      await _tap(tester, _key('work-plan-agent-codex'));
      await _tap(tester, _key('work-plan-role-code'));
      await tester.enterText(_key('work-text-field'), 'Solo las pruebas');
      await settle(tester);
      await _tap(tester, _key('work-text-confirm'));
      await _tap(tester, _key('work-plan-start'));
      final edits =
          env.client.sent('work.confirm').single['edits']
              as Map<String, dynamic>;
      expect(edits['agents'], [
        {'agent': 'claude', 'role': 'code'},
        {'agent': 'codex', 'role': 'code', 'task': 'Solo las pruebas'},
      ]);
      expect(env.client.sent('work.confirm').single['work'], proposal.id);
      await endWork(tester);
    });

  });

  group('new thread', () {
    // «Todo» is every thread's default now (owner, 29 nov); its one
    // sentence of warning was already said on this phone.
    setUp(
      () => SharedPreferences.setMockInitialValues({workFullWarnedKey: true}),
    );

    testWidgets('a create that failed shows the thread, never a second one', (
      tester,
    ) async {
      final env = FakeWork();
      final feed = await _readyFeed(tester, env);
      var creates = 0;
      env.client.answers['work.create'] = (_) {
        creates++;
        if (creates == 1) {
          throw const ConsoleAgentsRpcException(
            method: 'work.create',
            code: -32000,
            reason: ConsoleAgentsRpcReason.refused,
            message: 'no coder could take the brief',
          );
        }
        final result = FakeConsoleAgentsServer.resultOf('work.create');
        (result['work'] as Map<String, dynamic>)['state'] = 'failed';
        return result;
      };
      String? opened;
      await tester.pumpWidget(
        workApp(
          Builder(
            builder: (context) => TextButton(
              onPressed: () async =>
                  opened = await Navigator.of(context).push<String>(
                    MaterialPageRoute<String>(
                      builder: (_) => WorkNewScreen(
                        connection: env.connection,
                        feed: feed,
                        hub: env.hub,
                        folder: '/home/me/work/tienda',
                      ),
                    ),
                  ),
              child: const Text('go'),
            ),
          ),
        ),
      );
      await _tap(tester, find.text('go'));
      await tester.enterText(_key('work-new-brief'), 'Arregla el login');
      await settle(tester);
      await _tap(tester, _key('work-new-create'));
      final sent = env.client.sent('work.create');
      expect(sent, hasLength(2));
      expect(sent.first['client_request_id'], sent.last['client_request_id']);
      await _reach(tester, _key('work-new-failed'));
      expect(_key('work-new-failed'), findsOneWidget);
      await _tap(tester, _key('work-new-failed-retry'));
      // §10.23: the brief goes again by its own path, never as a message.
      expect(env.client.sent('work.retry').single, {'work': opened});
      expect(env.client.sent('work.send'), isEmpty);
      expect(opened, startsWith('wrk_'));
      await endWork(tester);
    });

    testWidgets('«Crear otro» keeps the origin of an issue (§10.13)', (
      tester,
    ) async {
      final env = FakeWork();
      final feed = await _readyFeed(tester, env);
      env.client.answers['work.create'] = (_) {
        final result = FakeConsoleAgentsServer.resultOf('work.create');
        (result['work'] as Map<String, dynamic>)['state'] = 'failed';
        return result;
      };
      await tester.pumpWidget(
        workApp(
          WorkNewScreen(
            connection: env.connection,
            feed: feed,
            hub: env.hub,
            folder: '/home/me/work/tienda',
            brief: 'Arregla el login',
            origin: const WorkOrigin(
              kind: 'issue',
              url: 'https://github.com/me/tienda/issues/41',
              ref: '#41',
              title: 'El login caduca',
            ),
          ),
        ),
      );
      await settle(tester);
      await _tap(tester, _key('work-new-create'));
      await _reach(tester, _key('work-new-failed-another'));
      await _tap(tester, _key('work-new-failed-another'));
      await _tap(tester, find.text(_s.hilTCreateAnother).last);
      final sent = env.client.sent('work.create');
      expect(sent, hasLength(2));
      expect(
        sent.last['client_request_id'],
        isNot(sent.first['client_request_id']),
      );
      expect(sent.last['origin'], sent.first['origin']);
      expect((sent.last['origin'] as Map)['kind'], 'issue');
      await endWork(tester);
    });

    testWidgets('a second coder is not added without its part', (tester) async {
      final env = FakeWork();
      final feed = await _readyFeed(tester, env);
      await tester.pumpWidget(
        workApp(
          WorkNewScreen(connection: env.connection, feed: feed, hub: env.hub),
        ),
      );
      await settle(tester);
      await _tap(tester, _key('work-new-add-agent'));
      await _tap(tester, _key('work-new-agent-codex'));
      await _tap(tester, _key('work-new-role-code'));
      // Its part is asked for; without it, it is not added.
      expect(_key('work-text-field'), findsOneWidget);
      await _tap(tester, find.text(_s.commonCancel));
      expect(_key('work-new-member-2'), findsNothing);
      expect(find.text(_s.hilErrTaskRequired), findsNothing);
      await endWork(tester);
    });
  });

  group('clone', () {
    testWidgets('clones on a computer and gives back the folder', (
      tester,
    ) async {
      final env = FakeWork();
      final feed = await _readyFeed(tester, env);
      String? got;
      await tester.pumpWidget(
        workApp(
          Builder(
            builder: (context) => TextButton(
              onPressed: () async => got = await showWorkClone(
                context,
                feed: feed,
                computer: const WorkComputer(
                  id: _ssh,
                  kind: 'ssh',
                  label: 'Portátil',
                  trusted: true,
                ),
              ),
              child: const Text('go'),
            ),
          ),
        ),
      );
      await _tap(tester, find.text('go'));
      await tester.enterText(_key('work-clone-url'), 'git@github.com:me/x');
      await settle(tester);
      expect(find.text(_s.hilTCloneBadUrl), findsOneWidget);
      await tester.enterText(
        _key('work-clone-url'),
        'https://github.com/me/tienda.git',
      );
      // F5: «Dentro de» is a row; on an SSH computer it asks for the path.
      await _tap(tester, _key('work-clone-parent'));
      await tester.enterText(_key('work-remote-folder-field'), '/home/me/src');
      await settle(tester);
      await _tap(tester, _key('work-remote-folder-use'));
      expect(find.text(_s.hilTCloneFolderWillBe('tienda')), findsOneWidget);
      await _tap(tester, _key('work-clone-start'));
      expect(env.client.sent('repos.clone').single, {
        'host': _ssh,
        'url': 'https://github.com/me/tienda.git',
        'parent': '/home/me/src',
      });
      await settle(tester);
      expect(got, '/home/me/src/tienda');
      await endWork(tester);
    });

    testWidgets('a failed clone shows the app’s words and git’s line', (
      tester,
    ) async {
      final env = FakeWork();
      final feed = await _readyFeed(tester, env);
      env.client.answers['repos.clone.status'] = (_) => {
        'op': 'clo_x',
        'state': 'failed',
        'host': 'local',
        'name': 'x',
        'folder': null,
        'error': "fatal: could not read Username for 'https://gitlab.com'",
        'reason': 'refused',
      };
      await tester.pumpWidget(
        workApp(WorkCloneScreen(feed: feed, parent: '/home/me/proyectos')),
      );
      await settle(tester);
      await tester.enterText(_key('work-clone-url'), 'https://gitlab.com/me/x');
      await settle(tester);
      await _tap(tester, _key('work-clone-start'));
      await settle(tester);
      expect(find.text(_s.hilTCloneFailed), findsOneWidget);
      expect(find.textContaining('fatal: could not read'), findsOneWidget);
      await endWork(tester);
    });

    testWidgets('«Traer un repositorio» only where the server can clone', (
      tester,
    ) async {
      final env = FakeWork();
      final hosts = FakeConsoleAgentsServer.resultOf('hosts.list');
      final ssh = (hosts['hosts'] as List<dynamic>)[1] as Map<String, dynamic>;
      ssh['trusted'] = false;
      env.client.answers['hosts.list'] = (_) => hosts;
      await tester.pumpWidget(
        workApp(WorkHostsSheet(connection: env.connection, hub: env.hub)),
      );
      await settle(tester);
      // F5: what can be done with a computer is in its menu (a tap, or a
      // long press).
      await _tap(tester, _key('work-host-row-local'));
      expect(_key('work-host-clone-local'), findsOneWidget);
      await tester.tapAt(const Offset(4, 4));
      await settle(tester);
      await tester.longPress(_key('work-host-row-$_ssh'));
      await settle(tester);
      expect(_key('work-host-remove-$_ssh'), findsOneWidget);
      expect(_key('work-host-clone-$_ssh'), findsNothing);
      await tester.tapAt(const Offset(4, 4));
      await settle(tester);
      // It worked before: confirm it again, not «changed».
      expect(find.textContaining(_s.hilTHostAgain), findsOneWidget);
      await endWork(tester);
    });
  });

  group('sizes', () {
    for (final size in const [Size(360, 780), Size(933, 704)]) {
      for (final scale in const [1.0, 1.6]) {
        testWidgets('fit at ${size.width.toInt()} · $scale', (tester) async {
          _size(tester, size);
          final env = FakeWork();
          final feed = await _readyFeed(tester, env);
          await tester.pumpWidget(
            workApp(WorkCloneScreen(feed: feed), textScale: scale),
          );
          await settle(tester);
          expect(tester.takeException(), isNull);
          await _reach(tester, _key('work-clone-start'));
          expect(
            tester.getSize(_key('work-clone-start')).height,
            greaterThanOrEqualTo(48),
          );
          await endWork(tester);
        });
      }
    }
  });
}
