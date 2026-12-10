// The last pass on harness-plugin 371f4b6 (PROTOCOL §10.23): «Reintentar»
// only through `work.retry` (never the brief as the owner's message), the
// bot proposal answers by their `data` flags, the account of a new agent
// chat, the clone sentence that was missing, a refused message that keeps
// its attachment ids, and two cards of two agents with the same request id.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/widgets/island.dart' show IslandShell;
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_clone_sheet.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_screen.dart';
import 'package:hermes_android/core/console_agents/work_proposals.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';

import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';

final Strings _s = StringsEs();

Map<String, dynamic> _failedWork() {
  final work =
      FakeConsoleAgentsServer.resultOf('work.get')['work']
          as Map<String, dynamic>;
  return {...work, 'state': 'failed', 'attention': null, 'needs_count': 0};
}

FakeWork _failedServer({List<String>? features}) {
  final env = FakeWork(features: features);
  final work = _failedWork();
  env.client.answers['work.list'] = (_) => {
    'works': [work],
    'rev': work['rev'],
    'more': false,
  };
  env.client.answers['work.get'] = (_) => {
    'work': work,
    'sessions': <Object>[],
  };
  env.client.answers['session.resume'] = (p) => {
    'session': {'id': p['session'], 'agent': 'claude', 'state': 'idle'},
    'events': <Object>[],
    'more': false,
    'open_approvals': <Object>[],
    'running': false,
  };
  return env;
}

Future<void> _openFailed(WidgetTester tester, FakeWork env) async {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    workApp(
      WorkScreen(
        connection: env.connection,
        workId: _failedWork()['id'] as String,
        hub: env.hub,
      ),
    ),
  );
  await settle(tester);
}

void main() {
  group('Reintentar (§10.23)', () {
    testWidgets('with work_retry: work.retry, never the brief as a message', (
      tester,
    ) async {
      final env = _failedServer();
      await _openFailed(tester, env);
      expect(find.byKey(const ValueKey('work-failed')), findsOneWidget);
      // v30: a notice is an island of the chat's, floating under the
      // header: the turns still run under the header.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('work-failed')),
          matching: find.byType(IslandShell),
        ),
        findsOneWidget,
      );
      final list = find.byKey(const ValueKey('work-timeline'));
      expect(tester.getTopLeft(list).dy, 0);
      await tester.tap(find.byKey(const ValueKey('work-failed-retry')));
      await settle(tester);
      expect(env.client.sent('work.retry').single, {
        'work': _failedWork()['id'],
      });
      expect(env.client.sent('work.send'), isEmpty);
      await endWork(tester);
    });

    testWidgets('a refused retry is said', (tester) async {
      final env = _failedServer();
      env.client.answers['work.retry'] = (_) =>
          throw const ConsoleAgentsRpcException(
            method: 'work.retry',
            code: -32000,
            reason: ConsoleAgentsRpcReason.tooLarge,
            message: 'the brief is too long',
          );
      await _openFailed(tester, env);
      await tester.tap(find.byKey(const ValueKey('work-failed-retry')));
      await settle(tester);
      expect(find.byType(SnackBar), findsOneWidget);
      await endWork(tester);
    });

    testWidgets('without work_retry there is no «Reintentar»', (tester) async {
      final env = _failedServer(
        features: [
          for (final w in FakeConsoleAgentsServer.allFeatures)
            if (w != 'work_retry') w,
        ],
      );
      await _openFailed(tester, env);
      expect(find.byKey(const ValueKey('work-failed')), findsOneWidget);
      expect(find.byKey(const ValueKey('work-failed-retry')), findsNothing);
      // A notice with nothing to do is read as text, never as a button.
      final semantics = tester.ensureSemantics();
      final notice = tester.getSemantics(
        find.byKey(const ValueKey('work-failed-notice')),
      );
      expect(notice.label, isNotEmpty);
      expect(notice.flagsCollection.isButton, isFalse);
      semantics.dispose();
      expect(env.client.sent('work.send'), isEmpty);
      await endWork(tester);
    });
  });

  group('bot proposals answered by their flags (§10.23)', () {
    final fixture = FakeConsoleAgentsServer.fixtures['work.create']!;
    ConsoleAgentsRpcException errorOf(Map<String, dynamic> raw) {
      final error = raw['response']['error'] as Map<String, dynamic>;
      final data = (error['data'] as Map<String, dynamic>?) ?? const {};
      return ConsoleAgentsRpcException(
        method: 'work.create',
        code: error['code'] as int,
        reason: ConsoleAgentsRpcReason.of(data['reason']),
        message: error['message'] as String,
        data: data,
      );
    }

    final errors = [
      for (final raw in fixture['errors'] as List)
        errorOf(raw as Map<String, dynamic>),
    ];

    test('handled: true is handled; retry: true must be shown', () {
      final handled = errors.firstWhere((e) => e.data['handled'] == true);
      final retry = errors.firstWhere((e) => e.data['retry'] == true);
      expect(workProposalAlreadyHandled(handled), isTrue);
      expect(workProposalAlreadyHandled(retry), isFalse);
    });

    test('an older plugin is still read by its sentence', () {
      expect(
        workProposalAlreadyHandled(
          const ConsoleAgentsRpcException(
            method: 'work.create',
            code: -32000,
            reason: ConsoleAgentsRpcReason.refused,
            message: 'this bot proposal was already handled',
          ),
        ),
        isTrue,
      );
      // A temporary refusal says «already handled» nowhere and is shown.
      expect(
        workProposalAlreadyHandled(
          const ConsoleAgentsRpcException(
            method: 'work.create',
            code: -32000,
            reason: ConsoleAgentsRpcReason.refused,
            message: 'already handled',
            data: {'retry': true},
          ),
        ),
        isFalse,
      );
    });

    test('the client keeps the whole error data', () async {
      final client = FakeWorkClient();
      client.answers['work.create'] = (_) =>
          throw errors.firstWhere((e) => e.data['retry'] == true);
      try {
        await client.request('work.create', const {});
        fail('refused');
      } on ConsoleAgentsRpcException catch (error) {
        expect(error.data['retry'], isTrue);
      }
    });
  });

  test('the clone sentence that was missing is said in the app', () {
    final said = workCloneErrorText(
      _s,
      reason: 'refused',
      message: 'the new folder could not be made there',
    );
    expect(said.text, _s.hilTCloneCannotMake);
    expect(said.detail, isNull);
    // A failed status with git's own line keeps it only as detail.
    final git = workCloneErrorText(
      _s,
      reason: 'refused',
      message: "fatal: could not read Username for 'https://gitlab.com'",
    );
    expect(git.text, _s.hilTCloneFailed);
    expect(git.detail, startsWith('fatal:'));
  });

  testWidgets('two agents with the same request id show two cards', (
    tester,
  ) async {
    final env = FakeWork();
    final work =
        FakeConsoleAgentsServer.resultOf('work.get')['work']
            as Map<String, dynamic>;
    final card = {
      'request_id': 'acp-1',
      'title': 'Run this command?',
      'command': 'npm test',
      'choices': ['deny', 'once'],
      'cwd': '/home/me/work/tienda',
    };
    // Both wait for the owner (each has a card): both are followed live.
    for (final a in work['agents'] as List) {
      if ((a as Map)['role'] != 'helper') a['turn'] = 'waiting';
    }
    env.client.answers['work.get'] = (_) => {
      'work': work,
      'sessions': <Object>[],
    };
    env.client.answers['work.list'] = (_) => {
      'works': [work],
      'rev': work['rev'],
      'more': false,
    };
    env.client.answers['session.resume'] = (p) => {
      'session': {'id': p['session'], 'agent': 'claude', 'state': 'running'},
      'events': <Object>[],
      'more': false,
      'open_approvals': [
        {...card, 'command': 'npm test -- ${p['session']}'},
      ],
      'running': true,
    };
    tester.view.physicalSize = const Size(933, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      workApp(
        WorkScreen(
          connection: env.connection,
          workId: work['id'] as String,
          hub: env.hub,
        ),
      ),
    );
    await settle(tester);
    final team = [
      for (final a in work['agents'] as List)
        if ((a as Map)['role'] != 'helper') a['session'] as String,
    ];
    expect(tester.takeException(), isNull);
    // One pill above the input (v8-2, «1 de N»); a tap opens every card.
    expect(find.textContaining('1 de ${team.length}'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('work-permission-open')));
    await settle(tester);
    for (final session in team) {
      expect(
        find.byKey(ValueKey('agent-approval-$session-acp-1')),
        findsOneWidget,
        reason: session,
      );
    }
    // Every card, and the pill under them (covered, in the tree) with the
    // first one's command.
    expect(find.textContaining('npm test -- '), findsNWidgets(team.length + 1));
    await endWork(tester);
  });
}
