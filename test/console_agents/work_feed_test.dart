// The shared feed of Hilos against the fake service: hidden without `work`,
// the one amber number from `needs.changed`, live changes told in batches,
// the newest revision wins, archived threads leave, and a reconnect asks only
// for what changed.
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';

import 'support/fake_console_agents_server.dart';
import 'support/wait.dart';
import 'support/work_test_server.dart';

void main() {
  late WorkTestServer env;
  final feeds = <WorkFeed>[];

  setUp(() async {
    env = await WorkTestServer.start();
  });

  tearDown(() async {
    for (final feed in feeds) {
      feed.release();
    }
    feeds.clear();
    WorkFeed.disposeShared();
    await env.close();
  });

  WorkFeed feed({Duration notifyEvery = const Duration(milliseconds: 20)}) {
    final f = WorkFeed.standalone(
      env.connection(),
      hub: env.hub,
      notifyEvery: notifyEvery,
    );
    feeds.add(f);
    f.refresh();
    return f;
  }

  Map<String, dynamic> row(
    String id, {
    required int rev,
    String title = 'Hilo',
    bool archived = false,
    double updatedAt = 1795800000,
  }) {
    final base =
        FakeConsoleAgentsServer.eventPayload('work.changed')['work']
            as Map<String, dynamic>;
    return {
      ...base,
      'id': id,
      'rev': rev,
      'title': title,
      'archived': archived,
      'updated_at': updatedAt,
    };
  }

  test('a server without «work» shows nothing and is sent nothing', () async {
    env.server.features = null;
    final f = feed();
    await waitFor(() => f.state == WorkFeedState.hidden);
    expect(f.visible, isFalse);
    expect(f.works, isEmpty);
    expect(f.needsCount, 0);
    expect(env.server.framesOf('work.list'), isEmpty);
    expect(env.server.framesOf('needs.list'), isEmpty);
  });

  test('reads the threads, the needs and the agents, watching', () async {
    final f = feed();
    await waitFor(() => f.state == WorkFeedState.ready);
    await waitFor(() => f.agents.isNotEmpty);
    expect(f.works, isNotEmpty);
    // As the server counts it (§10.7), less its `proposal` needs: the app
    // starts a proposed thread itself (owner, 29 nov).
    final listed = FakeConsoleAgentsServer.resultOf('needs.list');
    final proposals = (listed['needs'] as List)
        .where((n) => (n as Map)['kind'] == 'proposal')
        .length;
    expect(f.needsCount, (listed['count'] as int) - proposals);
    expect(f.supports(WorkFeature.issues), isTrue);
    expect(f.agentLabel('opencode'), 'OpenCode');
    expect(f.agentLabel('unknown'), 'unknown');
    expect(
      env.server.framesOf('work.list').single['params'],
      containsPair('watch', true),
    );
    expect(
      env.server.framesOf('needs.list').single['params'],
      containsPair('watch', true),
    );
    // Newest first.
    final times = f.works.map((w) => w.updatedAt).toList();
    expect(times, [...times]..sort((a, b) => b.compareTo(a)));
  });

  test('a burst of changes is told in a batch; the newest wins', () async {
    final f = feed(notifyEvery: const Duration(milliseconds: 80));
    await waitFor(() => f.state == WorkFeedState.ready);
    await waitFor(() => f.agents.isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    var told = 0;
    f.addListener(() => told++);
    for (var rev = 100; rev < 130; rev++) {
      env.server.emitWorkChanged(row('wrk_burst', rev: rev, title: 'r$rev'));
    }
    // An older row arriving late changes nothing.
    env.server.emitWorkChanged(row('wrk_burst', rev: 90, title: 'old'));
    await waitFor(() => f.work('wrk_burst')?.rev == 129);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(f.work('wrk_burst')!.title, 'r129');
    expect(told, inInclusiveRange(1, 4));
  });

  test('archived threads leave; needs.changed sets the number', () async {
    final f = feed();
    await waitFor(() => f.state == WorkFeedState.ready);
    env.server.emitWorkChanged(row('wrk_a', rev: 200));
    await waitFor(() => f.work('wrk_a') != null);
    env.server.emitWorkChanged(row('wrk_a', rev: 201, archived: true));
    await waitFor(() => f.work('wrk_a') == null);
    // The number is the server's `count`, not the rows counted here.
    env.server.emitNeedsChanged({'count': 7, 'needs': <Object>[]});
    await waitFor(() => f.needsCount == 7);
  });

  test('a lost socket shows offline, then asks for what changed', () async {
    final f = feed();
    await waitFor(() => f.state == WorkFeedState.ready);
    final before = f.works.length;
    final rev = env.server.framesOf('work.list').length;
    expect(rev, 1);
    env.server.handlers['work.list'] = (socket, p) {
      socket.watchingWork = true;
      return p['after_rev'] != null
          ? {'works': <Object>[], 'rev': 50, 'more': false}
          : FakeConsoleAgentsServer.resultOf('work.list');
    };
    await env.server.closeSocket(env.server.lastSocket, 1011);
    await waitFor(() => env.server.framesOf('work.list').length == 2);
    await waitFor(() => f.state == WorkFeedState.ready);
    final again =
        env.server.framesOf('work.list').last['params'] as Map<String, dynamic>;
    expect(again['after_rev'], isNotNull);
    expect(again['watch'], isTrue);
    expect(f.works.length, before);
    expect(env.server.framesOf('needs.list').length, 2);
  });

  test('pull to refresh reads everything again', () async {
    final f = feed();
    await waitFor(() => f.state == WorkFeedState.ready);
    await f.refresh();
    await waitFor(() => env.server.framesOf('work.list').length >= 2);
    expect(
      env.server.framesOf('work.list').last['params'],
      isNot(contains('after_rev')),
    );
  });

  test('screens share one feed; the last release closes it', () async {
    final first = WorkFeed.acquire(
      env.connection(),
      hub: env.hub,
      linger: Duration.zero,
      notifyEvery: const Duration(milliseconds: 10),
    );
    final second = WorkFeed.acquire(env.connection(), hub: env.hub);
    expect(identical(first, second), isTrue);
    await waitFor(() => first.state == WorkFeedState.ready);
    expect(env.hub.liveClientCount, 1);
    second.release();
    expect(env.hub.liveClientCount, 1);
    first.release();
    await waitFor(() => env.hub.liveClientCount == 0);
    final third = WorkFeed.acquire(env.connection(), hub: env.hub);
    expect(identical(third, first), isFalse);
    third.release();
  });
}
