// The screens of Hilos on a folded phone, a Pixel and an unfolded Fold, with
// large system text: nothing overflows and every touch target reaches 48 dp.
// Empty, offline, missing, read-only and a server without Hilos; and a
// thread a bot could only propose is created once when its turn ends.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/capabilities/capabilities_repository.dart';
import 'package:hermes_android/core/capabilities/capabilities_screen.dart';
import 'package:hermes_android/core/console_agents/console_agents_client.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_chat_band.dart';
import 'package:hermes_android/core/work_hermes/work_hermes.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_hosts_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_new_sheet.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_scope.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_widgets.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../capabilities/capabilities_fakes.dart'
    show ScriptedRest, populatedServer, repoOf;
import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';

const _running = 'wrk_Lg1nF1xAAAAAAAAAAAAAAA';
const _proposed = 'wrk_Pr0p0salAAAAAAAAAAAAAA';

const _sizes = <String, Size>{
  'cover': Size(360, 780),
  'pixel': Size(412, 915),
  'fold upright': Size(673, 841),
  'fold on its side': Size(933, 704),
};

void _view(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// A server whose agents have a conversation to show.
FakeWork _server({bool readOnly = false, List<String>? features}) {
  final env = FakeWork(readOnly: readOnly, features: features);
  final sessions =
      FakeConsoleAgentsServer.resultOf('session.list')['sessions']
          as List<dynamic>;
  env.client.answers['session.resume'] = (params) {
    final row = sessions.cast<Map<String, dynamic>>().firstWhere(
      (s) => s['id'] == params['session'],
      orElse: () => {...sessions.first as Map, 'id': params['session']},
    );
    return {
      'session': row,
      'events': [
        for (final (index, type) in const [
          'user.message',
          'plan',
          'tool.output',
        ].indexed)
          {
            'seq': index + 1,
            'type': type,
            'payload': FakeConsoleAgentsServer.eventPayload(type),
          },
      ],
      'more': false,
      'open_approvals': <Object>[],
      'running': false,
    };
  };
  env.client.answers['session.detach'] = (_) => <String, dynamic>{};
  return env;
}

Future<void> _checkTargets(WidgetTester tester) async {
  expect(tester.takeException(), isNull);
  await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() {
    debugWorkCapabilities = null;
    debugWorkTurnReader = null;
  });

  group('sizes', () {
    for (final MapEntry(key: name, value: size) in _sizes.entries) {
      for (final scale in const [1.0, 1.6]) {
        // There is no list of Hilos of its own: a thread whose chat is not
        // listed is a row of «Todo» in Conversations, painted as [WorkRow].
        testWidgets('the rows of «Todo», $name, text × $scale', (tester) async {
          final semantics = tester.ensureSemantics();
          _view(tester, size);
          final env = _server();
          final works = [
            for (final row
                in FakeConsoleAgentsServer.resultOf('work.list')['works']
                    as List<dynamic>)
              Work.fromJson(row as Map<String, dynamic>)!,
          ];
          expect(works.map((w) => w.id), contains(_running));
          final tapped = <String>[];
          await tester.pumpWidget(
            workApp(
              Scaffold(
                body: ListView(
                  children: [
                    for (final work in works)
                      WorkRow(
                        key: ValueKey('work-orphan-${work.id}'),
                        work: work,
                        connectionId: env.connection.id,
                        onTap: () => tapped.add(work.id),
                        onLongPress: () {},
                      ),
                  ],
                ),
              ),
              textScale: scale,
            ),
          );
          await settle(tester);
          final row = find.byKey(const ValueKey('work-orphan-$_running'));
          expect(row, findsOneWidget);
          await _checkTargets(tester);
          await tester.tap(row);
          expect(tapped, [_running]);
          semantics.dispose();
          await endWork(tester);
        });

        testWidgets('a thread, $name, text × $scale', (tester) async {
          final semantics = tester.ensureSemantics();
          _view(tester, size);
          final env = _server();
          await tester.pumpWidget(
            workApp(
              WorkScreen(
                connection: env.connection,
                workId: _running,
                hub: env.hub,
              ),
              textScale: scale,
            ),
          );
          await settle(tester);
          expect(env.client.sent('work.get'), isNotEmpty);
          expect(find.byKey(const ValueKey('work-missing')), findsNothing);
          await _checkTargets(tester);
          semantics.dispose();
          await endWork(tester);
        });
      }

      testWidgets('a proposed thread, $name', (tester) async {
        final semantics = tester.ensureSemantics();
        _view(tester, size);
        final env = _server();
        env.client.answers['work.get'] = (_) {
          final list = FakeConsoleAgentsServer.resultOf('work.list');
          return {
            'work': (list['works'] as List<dynamic>)
                .cast<Map<String, dynamic>>()
                .firstWhere((w) => w['id'] == _proposed),
            'sessions': <Object>[],
          };
        };
        await tester.pumpWidget(
          workApp(
            WorkScreen(
              connection: env.connection,
              workId: _proposed,
              hub: env.hub,
            ),
            textScale: 1.3,
          ),
        );
        await settle(tester);
        // No plan to confirm (owner, 29 nov): the screen starts it.
        expect(
          find.byKey(const ValueKey('work-plan-$_proposed')),
          findsNothing,
        );
        expect(
          env.client.sent('work.confirm').map((p) => p['work']),
          contains(_proposed),
        );
        await _checkTargets(tester);
        semantics.dispose();
        await endWork(tester);
      });
    }

    for (final pane in WorkPane.values) {
      // The terminal and files panes are the app's own screens,
      // covered by their tests.
      if (pane != WorkPane.changes && pane != WorkPane.usage) {
        continue;
      }
      for (final name in const ['cover', 'fold on its side']) {
        testWidgets('the ${pane.name} pane, $name', (tester) async {
          final semantics = tester.ensureSemantics();
          _view(tester, _sizes[name]!);
          final env = _server();
          await tester.pumpWidget(
            workApp(
              WorkScreen(
                connection: env.connection,
                workId: _running,
                hub: env.hub,
                initialPane: pane,
              ),
              textScale: 1.3,
            ),
          );
          await settle(tester);
          await _checkTargets(tester);
          semantics.dispose();
          await endWork(tester);
        });
      }
    }

    final screens = <String, Widget Function(FakeWork env)>{
      'computers': (env) =>
          WorkHostsSheet(connection: env.connection, hub: env.hub),
      // Hilos ⋯ → Conexiones: «Conectores».
      'connections': (env) => CapabilitiesScreen(
        repository: repoOf(populatedServer()),
        connectorsOnly: true,
        connection: env.connection,
        workHub: env.hub,
      ),
    };
    for (final MapEntry(key: name, value: build) in screens.entries) {
      testWidgets('$name, cover, large text', (tester) async {
        final semantics = tester.ensureSemantics();
        _view(tester, _sizes['cover']!);
        debugWorkCapabilities = (_) => CapabilitiesRepository(
          rest: ScriptedRest()
            ..gets['git/gh-auth'] = {'available': true, 'authenticated': true}
            ..gets['mcp/servers'] = {'servers': <Object>[]},
        );
        final env = _server();
        await tester.pumpWidget(workApp(build(env), textScale: 1.6));
        await settle(tester);
        await _checkTargets(tester);
        semantics.dispose();
        await endWork(tester);
      });
    }

    testWidgets('the new thread sheet, cover, large text', (tester) async {
      final semantics = tester.ensureSemantics();
      _view(tester, _sizes['cover']!);
      final env = _server();
      await tester.pumpWidget(workApp(const SizedBox()));
      final feed = WorkFeed.acquire(env.connection, hub: env.hub);
      await settle(tester);
      await tester.pumpWidget(
        workApp(
          Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  showNewWork(context, env.connection, feed, hub: env.hub),
              child: const Text('abrir'),
            ),
          ),
          textScale: 1.6,
        ),
      );
      await tester.tap(find.text('abrir'));
      await settle(tester);
      expect(find.byKey(const ValueKey('work-new-brief')), findsOneWidget);
      await _checkTargets(tester);
      semantics.dispose();
      await endWork(tester);
    });
  });

  group('states', () {
    // The empty list («no threads yet») went with the list of Hilos; a
    // server without Hilos: see 'without Hilos the chat shows and calls
    // nothing' below and r10_conversations_wide_test.
    testWidgets('the network drops: what was read stays, marked', (
      tester,
    ) async {
      final env = _server();
      await tester.pumpWidget(
        workApp(
          WorkScreen(
            connection: env.connection,
            workId: _running,
            hub: env.hub,
          ),
        ),
      );
      await settle(tester);
      final feed = WorkFeed.acquire(env.connection, hub: env.hub);
      addTearDown(feed.release);
      final work = feed.work(_running)!;
      expect(find.text(work.title), findsWidgets);
      expect(find.byKey(const ValueKey('work-offline')), findsNothing);
      env.client.fakeStatus.value = const ConsoleAgentsStatus(
        ConsoleAgentsConnectionState.backingOff,
        generation: 1,
      );
      await settle(tester);
      expect(find.byKey(const ValueKey('work-offline')), findsOneWidget);
      expect(find.text(work.title), findsWidgets);
      expect(find.byKey(const ValueKey('work-missing')), findsNothing);
      await endWork(tester);
    });

    testWidgets('a thread that is gone says so', (tester) async {
      final env = _server();
      env.client.answers['work.get'] = (_) =>
          throw const ConsoleAgentsRpcException(
            method: 'work.get',
            code: -32000,
            reason: ConsoleAgentsRpcReason.notFound,
            message: '',
          );
      env.client.answers['work.list'] = (_) => {
        'works': <Object>[],
        'rev': 1,
        'more': false,
      };
      await tester.pumpWidget(
        workApp(
          WorkScreen(
            connection: env.connection,
            workId: 'wrk_G0neAAAAAAAAAAAAAAAAAA',
            hub: env.hub,
          ),
        ),
      );
      await settle(tester);
      expect(find.byKey(const ValueKey('work-missing')), findsOneWidget);
      await endWork(tester);
    });

    testWidgets('read-only shows the thread and offers no write', (
      tester,
    ) async {
      final env = _server(readOnly: true);
      await tester.pumpWidget(
        workApp(
          WorkScreen(
            connection: env.connection,
            workId: _running,
            hub: env.hub,
          ),
        ),
      );
      await settle(tester);
      expect(find.byKey(const ValueKey('work-read-only')), findsOneWidget);
      expect(
        env.client.calls.map((c) => c.$1),
        everyElement(isIn(ConsoleAgentsClient.readMethods)),
      );
      await endWork(tester);
    });
  });

  group('inside a chat', () {
    Map<String, dynamic> fallback() => FakeConsoleAgentsServer.copy(
      FakeConsoleAgentsServer.fixtures['tool.work_create']!['fallback']
          as Map<String, dynamic>,
    );

    Future<(FakeWork, ValueNotifier<int>)> band(
      WidgetTester tester, {
      List<String>? features,
    }) async {
      final env = _server(features: features);
      debugWorkTurnReader = (_, _, _) async => [
        {'role': 'user', 'content': 'Exporta los pedidos'},
        {
          'role': 'assistant',
          'content': '',
          'tool_calls': [
            {
              'id': 'call_1',
              'type': 'function',
              'function': {'name': 'work_create', 'arguments': '{}'},
            },
          ],
        },
        {
          'role': 'tool',
          'tool_call_id': 'call_1',
          'content': jsonEncode(fallback()),
          'timestamp': DateTime.now().millisecondsSinceEpoch / 1000,
        },
      ];
      final turns = ValueNotifier(0);
      addTearDown(turns.dispose);
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: Column(
              children: [
                const Spacer(),
                WorkChatBand(
                  connection: env.connection,
                  hub: env.hub,
                  sessions: const {'fb4d759a'},
                  session: 'fb4d759a',
                  profile: 'atlas',
                  finishedTurns: turns,
                ),
              ],
            ),
          ),
        ),
      );
      await settle(tester);
      return (env, turns);
    }

    testWidgets('a proposed thread is created once', (tester) async {
      _view(tester, _sizes['cover']!);
      final (env, turns) = await band(tester);
      expect(env.client.sent('work.create'), isEmpty);
      turns.value++;
      await settle(tester);
      turns.value++;
      await settle(tester);
      final sent = env.client.sent('work.create').single;
      expect(sent['client_request_id'], 'call_1');
      expect(tester.takeException(), isNull);
      await endWork(tester);
    });

    testWidgets('without Hilos the chat shows and calls nothing', (
      tester,
    ) async {
      final (env, turns) = await band(tester, features: const []);
      turns.value++;
      await settle(tester);
      expect(env.client.sent('work.create'), isEmpty);
      expect(env.client.sent('work.list'), isEmpty);
      expect(tester.getSize(find.byType(WorkChatBand)).height, 0);
      await endWork(tester);
    });
  });
}
