// The last words of Hilos for the forge and the test counts (PROTOCOL
// §10.21–§10.22, harness-plugin 146c400): «3 de 3 pruebas» only from the
// server's own count (`test_tally`), the «Cerradas» filter
// (`issues_closed`), the files of any pull request (`pr_files`) and the
// forge calls by thread, which give a thread on an SSH computer its PR and
// Issues tabs (`forges_work`). Without each word, the app does as before.
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_thread_controller.dart';
import 'package:hermes_android/core/console_agents/agent_timeline.dart';
import 'package:hermes_android/core/console_agents/console_agents_models.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/agent_timeline_views.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_changes_panel.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_forge_view.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_new_sheet.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_scope.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_test_tally.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_widgets.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/models/activity_snapshot.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';
import 'r2_panes_support.dart';

final _s = StringsEs();

const _session = 'cas_C0deAAAAAAAAAAAAAAAAAA';

const _sizes = <String, Size>{
  'cover': Size(360, 780),
  'fold on its side': Size(933, 704),
};

List<String> _without(List<String> words) => [
  for (final w in FakeConsoleAgentsServer.allFeatures)
    if (!words.contains(w)) w,
];

void _view(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> _checkTargets(WidgetTester tester) async {
  expect(tester.takeException(), isNull);
  await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
  await tester.pump();
  await tester.tap(finder);
  await settle(tester);
}

Future<WorkFeed> _readyFeed(WidgetTester tester, FakeWork env) async {
  await tester.pumpWidget(workApp(const SizedBox()));
  final feed = WorkFeed.acquire(env.connection, hub: env.hub);
  await settle(tester);
  expect(feed.state, WorkFeedState.ready);
  return feed;
}

AgentEvent _event(int seq, String type, Map<String, dynamic> p) => AgentEvent(
  sessionId: _session,
  seq: seq,
  type: type,
  payload: p,
  ts: seq.toDouble(),
);

AgentThreadController _thread(FakeWork env) => AgentThreadController.open(
  env.client,
  AgentSession.fromJson({
    'id': _session,
    'agent': 'claude',
    'cwd': '/x',
    'state': 'idle',
  })!,
);

Work _fixtureWork() =>
    Work.fromJson(FakeConsoleAgentsServer.resultOf('work.get')['work'])!;

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  group('test counts (test_tally)', () {
    test('a step says what the server counted, for any agent', () async {
      final env = FakeWork();
      final thread = _thread(env);
      addTearDown(thread.dispose);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      thread.debugApplyLive([
        _event(900, 'tool.start', {
          'tool_id': 't1',
          'name': 'terminal',
          'detail': 'npm test',
        }),
        _event(901, 'tool.end', {
          'tool_id': 't1',
          'name': '',
          'ok': false,
          'ms': 9120,
          'tests': {'passed': 2, 'failed': 1, 'total': 3},
        }),
      ]);
      final step = thread.items.whereType<AgentStepItem>().single;
      expect(step.tests!.failed, 1);
      expect(workTestTally([thread]), const WorkTestTally(passed: 2, total: 3));
    });

    test('a counting server is never second-guessed by parsing', () async {
      final env = FakeWork();
      final thread = _thread(env);
      addTearDown(thread.dispose);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      // Codex printed a summary live, but the server gave no count.
      thread.debugApplyLive([
        _event(900, 'tool.start', {
          'tool_id': 't1',
          'name': 'terminal',
          'detail': 'npm test',
        }),
        _event(0, 'tool.output', {
          'tool_id': 't1',
          'text': 'Tests:       3 passed, 3 total\n',
        }),
        _event(901, 'tool.end', {'tool_id': 't1', 'name': '', 'ok': true}),
      ]);
      expect(workTestTally([thread]), isNull);
    });

    test('an impossible count is dropped, never shown', () async {
      for (final raw in <Object?>[
        {'passed': 3, 'failed': 1, 'total': 3},
        {'passed': 0, 'failed': 0, 'total': 0},
        {'passed': -1, 'failed': 2, 'total': 1},
        {'passed': '3', 'failed': 0, 'total': 3},
        'x',
      ]) {
        expect(WorkTestCount.fromJson(raw), isNull, reason: '$raw');
        expect(WorkLastTests.fromJson(raw), isNull, reason: '$raw');
      }
    });

    test('a reopened thread keeps the count (Work.tests)', () {
      final work = _fixtureWork();
      expect(work.tests, isNotNull);
      expect(
        workTestTally(const [], work: work),
        const WorkTestTally(passed: 3, total: 3),
      );
      expect(
        workTestTallyOf('c-tally', work),
        const WorkTestTally(passed: 3, total: 3),
      );
      // Kept for the bot's chat, by server and thread.
      expect(
        WorkTestTallies.instance.of('c-tally', work.id),
        const WorkTestTally(passed: 3, total: 3),
      );
    });

    for (final MapEntry(key: name, value: size) in _sizes.entries) {
      for (final scale in const [1.0, 1.6]) {
        testWidgets('the step and the summary say it, $name, × $scale', (
          tester,
        ) async {
          _view(tester, size);
          await tester.pumpWidget(
            workApp(
              Scaffold(
                body: ListView(
                  children: [
                    AgentToolStepRow(
                      step: const ActivityStep(
                        id: 't-1',
                        kind: ActivityStepKind.tool,
                        label: 'terminal',
                        detail: 'npm test',
                        status: ActivityStepStatus.failed,
                      ),
                      now: DateTime(2026),
                      tests: const WorkTestCount(
                        passed: 2,
                        failed: 1,
                        total: 3,
                      ),
                    ),
                    AgentToolStepRow(
                      step: const ActivityStep(
                        id: 't-2',
                        kind: ActivityStepKind.tool,
                        label: 'terminal',
                        detail: 'git status',
                        status: ActivityStepStatus.done,
                      ),
                      now: DateTime(2026),
                    ),
                    // The thread's own count, without any seen output.
                    WorkFinishedExtras(work: _fixtureWork()),
                  ],
                ),
              ),
              textScale: scale,
            ),
          );
          await tester.pump();
          expect(find.text('2 de 3 pruebas · 1 falla'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('agent-step-tests-t-2')),
            findsNothing,
          );
          expect(find.text('3 de 3 pruebas'), findsOneWidget);
          await _checkTargets(tester);
        });
      }
    }
  });

  group('the issues and pull requests of a thread', () {
    Future<FakeWork> list(
      WidgetTester tester, {
      List<String>? features,
      String kind = 'issues',
      String? host,
    }) async {
      final env = FakeWork(features: features);
      final feed = await _readyFeed(tester, env);
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: WorkForgeList(
              connection: env.connection,
              feed: feed,
              folder: '/home/me/tienda/.worktrees/arreglar-sesion-4f2a',
              workId: workSshId,
              host: host,
              kind: kind,
              hub: env.hub,
            ),
          ),
        ),
      );
      await settle(tester);
      return env;
    }

    testWidgets('by thread and with «Cerradas», when the server says so', (
      tester,
    ) async {
      final env = await list(tester);
      expect(env.client.sent('issues.list').first, {
        'work': workSshId,
        'source': 'github',
        'kind': 'issues',
        'filter': 'open',
        'page': 0,
      });
      await _tap(
        tester,
        find.byKey(const ValueKey('work-forge-filter-closed')),
      );
      expect(find.text(_s.hilGFilterClosed), findsOneWidget);
      expect(env.client.sent('issues.list').last['filter'], 'closed');
      await endWork(tester);
    });

    testWidgets('without the words: the folder, and no «Cerradas»', (
      tester,
    ) async {
      final env = await list(
        tester,
        features: _without(const ['issues_closed', 'forges_work']),
      );
      expect(
        find.byKey(const ValueKey('work-forge-filter-closed')),
        findsNothing,
      );
      expect(env.client.sent('issues.list').first, {
        'folder': '/home/me/tienda/.worktrees/arreglar-sesion-4f2a',
        'source': 'github',
        'kind': 'issues',
        'filter': 'open',
        'page': 0,
      });
      await endWork(tester);
    });

    testWidgets('«Trabajar» on an SSH thread\'s issue starts it there', (
      tester,
    ) async {
      const host = 'ssh_CasaAAAAAAAAAAAAAAAAAA';
      final env = await list(tester, host: host);
      await _tap(tester, find.byKey(const ValueKey('work-forge-work-41')));
      expect(env.client.sent('issues.view').single['work'], workSshId);
      final sheet = tester.widget<WorkNewScreen>(find.byType(WorkNewScreen));
      expect(sheet.host, host);
      expect(sheet.folder, '/home/me/tienda/.worktrees/arreglar-sesion-4f2a');
      await endWork(tester);
    });
  });

  group('the files of any pull request (pr_files)', () {
    final item = ForgeDetail.fromJson(
      FakeConsoleAgentsServer.resultOf('issues.view'),
    )!.item;

    Future<FakeWork> open(
      WidgetTester tester, {
      List<String>? features,
      double scale = 1,
    }) async {
      final env = FakeWork(features: features);
      final feed = await _readyFeed(tester, env);
      await tester.pumpWidget(
        workApp(
          WorkForgeDetailScreen(
            connection: env.connection,
            feed: feed,
            hub: env.hub,
            folder: '/home/me/work/tienda',
            workId: workLocalId,
            source: 'github',
            kind: 'prs',
            item: item,
          ),
          textScale: scale,
        ),
      );
      await settle(tester);
      await _tap(tester, find.byKey(const ValueKey('work-forge-tab-files')));
      return env;
    }

    for (final MapEntry(key: name, value: size) in _sizes.entries) {
      for (final scale in const [1.0, 1.6]) {
        testWidgets('listed by the server, a diff per file, $name × $scale', (
          tester,
        ) async {
          _view(tester, size);
          final env = await open(tester, scale: scale);
          expect(env.client.sent('prs.files').single, {
            'work': workLocalId,
            'source': 'github',
            'number': item.number,
          });
          expect(
            find.byKey(const ValueKey('work-pr-files-server')),
            findsOneWidget,
          );
          expect(find.text(_s.hilGPrFileAdded), findsOneWidget);
          expect(
            find.text(_s.hilGPrFileRenamed('src/pago-viejo.js')),
            findsOneWidget,
          );
          await _checkTargets(tester);
          await _tap(
            tester,
            find.byKey(const ValueKey('work-pr-file-src/pago.js')),
          );
          expect(env.client.sent('prs.diff').single, {
            'work': workLocalId,
            'source': 'github',
            'number': item.number,
            'path': 'src/pago.js',
          });
          expect(find.textContaining('pedido.pagado'), findsWidgets);
          await endWork(tester);
        });
      }
    }

    testWidgets('a file the forge gave no diff for opens nothing', (
      tester,
    ) async {
      final env = FakeWork();
      env.client.answers['prs.files'] = (_) => {
        'files': [
          {
            'path': 'assets/video.mp4',
            'old_path': null,
            'kind': 'update',
            'additions': 0,
            'deletions': 0,
            'diff': false,
          },
        ],
        'truncated': true,
      };
      final feed = await _readyFeed(tester, env);
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: WorkPrFilesView(
              prFiles: null,
              number: 52,
              feed: feed,
              folder: '/home/me/work/tienda',
            ),
          ),
        ),
      );
      await settle(tester);
      expect(
        env.client.sent('prs.files').single['folder'],
        '/home/me/work/tienda',
      );
      expect(find.textContaining(_s.hilGPrFileNoDiff), findsOneWidget);
      expect(
        find.byKey(const ValueKey('work-pr-files-truncated')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('work-pr-file-assets/video.mp4')),
      );
      await settle(tester);
      expect(env.client.sent('prs.diff'), isEmpty);
      await endWork(tester);
    });

    testWidgets('without pr_files: only the thread\'s own, as before', (
      tester,
    ) async {
      final env = await open(
        tester,
        features: _without(const ['pr_files', 'forges_work']),
      );
      expect(env.client.sent('prs.files'), isEmpty);
      expect(find.text(_s.hilPPrFilesOther), findsOneWidget);
      expect(env.client.sent('issues.view').single['folder'], isNotNull);
      await endWork(tester);
    });
  });

  group('a thread on an SSH computer (forges_work)', () {
    // F7 (owner, 29 nov, mock 08): a thread's «Cambios» has no PR and
    // Issues tabs; the list by thread is «the issues and pull requests of a
    // thread» above (`workId`, word `forges_work`).
    testWidgets('its «Cambios» has no PR nor Issues tab', (tester) async {
      final env = FakeWork();
      env.client.answers['work.get'] = (_) => sshWorkAnswer();
      await tester.pumpWidget(
        workApp(
          PaneHarness(env: env, workId: workSshId, pane: WorkPane.changes),
        ),
      );
      await settle(tester);
      expect(find.byKey(const ValueKey('work-cambios-tabs')), findsNothing);
      // G1 (carril cambios r2): the SSH thread's «Cambios» is the one
      // panel, its files read through the plugin's `work.git`.
      expect(find.byType(WorkChangesPanel), findsOneWidget);
      expect(
        env.client.sent('work.git').map((p) => p['op']),
        contains('list'),
      );
      expect(find.byKey(const ValueKey('git-repo-sections')), findsNothing);
      expect(env.client.sent('issues.list'), isEmpty);
      await endWork(tester);
    });

    testWidgets('without the word: only its changes, as before', (
      tester,
    ) async {
      final env = FakeWork(features: _without(const ['forges_work']));
      env.client.answers['work.get'] = (_) => sshWorkAnswer();
      await tester.pumpWidget(
        workApp(
          PaneHarness(env: env, workId: workSshId, pane: WorkPane.changes),
        ),
      );
      await settle(tester);
      expect(find.byKey(const ValueKey('work-cambios-tabs')), findsNothing);
      expect(env.client.sent('issues.list'), isEmpty);
      await endWork(tester);
    });
  });
}
