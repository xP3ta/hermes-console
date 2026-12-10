// A thread with many agents (PROTOCOL §10.19, «Concurrencia»: 32 requests in
// flight per socket, `session.resume` two at a time): the app resumes at most
// [WorkThreadController.maxResuming] sessions at once and queues the rest, a
// helper only when asked for, and what one agent said shows while the others
// still load. Real loopback sockets, so no widget binding in this file.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_thread_controller.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';

import '../support/fake_console_agents_server.dart';
import '../support/wait.dart';
import '../support/work_test_server.dart';

void main() {
  group('many agents', () {
    late WorkTestServer env;
    setUp(() async => env = await WorkTestServer.start());
    tearDown(() async {
      WorkFeed.disposeShared();
      await env.close();
    });

    test(
      '40 agents resume at most 8 at a time and the thread never blanks',
      () async {
        final server = env.server;
        final ids = [
          for (var i = 0; i < 40; i++) server.seedSession(agent: 'claude').id,
        ];
        final helper = server.seedSession(agent: 'codex').id;
        server.emit(ids.first, 'message', {'id': 'm0', 'text': 'Empiezo.'});
        final base =
            FakeConsoleAgentsServer.resultOf('work.get')['work']
                as Map<String, dynamic>;
        final work = {
          ...base,
          'agents': [
            for (final (i, id) in ids.indexed)
              {
                'session': id,
                'agent': 'claude',
                'label': 'Claude $i',
                'role': i == 0 ? 'code' : 'review',
                // Working: only an active agent is resumed (a finished one's
                // history is read instead).
                'state': 'running',
                'turn': 'running',
              },
            {
              'session': helper,
              'agent': 'codex',
              'role': 'helper',
              'parent': ids.first,
              'subagent_id': 'sa-0-x',
              'depth': 0,
              'state': 'running',
              'turn': 'running',
            },
          ],
        };
        server.handlers['work.list'] = (socket, p) {
          if (p['watch'] == true) socket.watchingWork = true;
          return {
            'works': [work],
            'rev': work['rev'],
            'more': false,
          };
        };
        server.handlers['work.get'] = (_, _) => {
          'work': work,
          'sessions': <Object>[],
        };
        var inFlight = 0;
        var most = 0;
        var resumed = 0;
        final gate = Completer<void>();
        server.beforeAnswer = (socket, method, params) async {
          if (method != 'session.resume') return;
          inFlight++;
          if (inFlight > most) most = inFlight;
          if (params['session'] != ids.first) await gate.future;
          inFlight--;
          resumed++;
        };
        final feed = WorkFeed.standalone(
          env.connection(),
          hub: env.hub,
          notifyEvery: const Duration(milliseconds: 10),
        );
        unawaited(feed.refresh());
        await waitFor(() => feed.state == WorkFeedState.ready);
        final c = WorkThreadController(
          feed: feed,
          workId: work['id'] as String,
        );
        addTearDown(() {
          c.dispose();
          feed.release();
        });
        await waitFor(() => c.threadFor(ids.first)?.items.isNotEmpty ?? false);
        await waitFor(() => inFlight >= WorkThreadController.maxResuming - 1);
        // The first agent said something; the others still load: shown.
        expect(c.historyLoading, isFalse);
        expect(c.resuming, lessThanOrEqualTo(WorkThreadController.maxResuming));
        expect(c.queued, greaterThan(0));
        gate.complete();
        await waitFor(
          () => resumed >= 40,
          timeout: const Duration(seconds: 15),
        );
        expect(most, lessThanOrEqualTo(WorkThreadController.maxResuming));
        // A helper is opened only when asked for.
        expect(c.threadFor(helper), isNull);
        expect(c.ensureThread(helper), isNotNull);
        await waitFor(() => resumed == 41);
        expect(c.work, isNotNull);
      },
    );
  });
}
