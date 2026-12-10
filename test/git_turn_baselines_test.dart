// The last-turn base, as Hermes Desktop's `store/review.ts` captures it
// (`recordTurnBase`, the `$sessionStates` idle→busy edge, MAX_TURN_BASES).
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/git_review.dart';
import 'package:hermes_android/core/services/git_review_gateway.dart';
import 'package:hermes_android/core/services/git_turn_baselines.dart';
import 'package:hermes_android/core/services/git_turn_capture.dart'
    show ForegroundGitTurnFeed;
import 'package:hermes_android/core/services/global_activity_aggregate.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart'
    show TuiGatewayEvent;

import 'support/fake_git_review_gateway.dart';

const _sha1 = 'aaaaaaa1111111';
const _sha2 = 'bbbbbbb2222222';
const _sha3 = 'ccccccc3333333';

/// HEAD reads that answer when the test says so, in any order.
final class _HeldGateway implements HermesGitLastTurnGateway {
  final reads = <Completer<String?>>[];

  @override
  Future<String?> gitRevParse(String repoPath, {String? ref}) {
    final read = Completer<String?>();
    reads.add(read);
    return read.future;
  }

  @override
  Future<GitReviewList> gitReviewListSince(String repoPath, String base) =>
      throw UnimplementedError();

  @override
  Future<GitReviewDiff> gitReviewDiffSince(
    String repoPath,
    GitReviewFile file,
    String base,
  ) => throw UnimplementedError();
}

void main() {
  late GitTurnBaselines baselines;
  late FakeGitReviewGateway gateway;

  setUp(() {
    baselines = GitTurnBaselines();
    gateway = FakeGitReviewGateway()..heads['/repo'] = _sha1;
  });

  Future<void> turn(bool busy, {String? cwd = '/repo', String s = 's1'}) =>
      baselines.observeBusy(
        connectionId: 'c1',
        sessionKey: s,
        busy: busy,
        cwd: cwd,
        gateway: gateway,
      );

  test('captures HEAD once, on the idle→busy edge', () async {
    await turn(true);
    expect(baselines.baseFor('c1', '/repo'), _sha1);
    expect(gateway.calls, ['rev-parse:/repo']);
    // Still busy (a new message segment): no second capture.
    gateway.heads['/repo'] = _sha2;
    await turn(true);
    expect(gateway.calls, ['rev-parse:/repo']);
    expect(baselines.baseFor('c1', '/repo'), _sha1);
    // The next turn captures again.
    await turn(false);
    await turn(true);
    expect(baselines.baseFor('c1', '/repo'), _sha2);
  });

  test('idle, empty cwd or no gateway capture nothing', () async {
    await turn(false);
    await turn(true, cwd: '  ', s: 's2');
    await baselines.observeBusy(
      connectionId: 'c1',
      sessionKey: 's3',
      busy: true,
      cwd: '/repo',
      gateway: null,
    );
    expect(gateway.calls, isEmpty);
    expect(baselines.baseFor('c1', '/repo'), isNull);
  });

  test('a folder that is not a repository leaves no base', () async {
    await turn(true, cwd: '/plain');
    expect(baselines.baseFor('c1', '/plain'), isNull);
  });

  test('a failing read leaves no base and does not throw', () async {
    gateway.readFailure = StateError('offline');
    await turn(true);
    expect(baselines.baseFor('c1', '/repo'), isNull);
  });

  test('keys are per connection and per trimmed folder', () async {
    await turn(true);
    expect(baselines.baseFor('c1', ' /repo '), _sha1);
    expect(baselines.baseFor('c2', '/repo'), isNull);
    expect(baselines.baseFor('c1', '/repo/'), isNull);
  });

  test('only a commit sha is recorded', () {
    baselines.record('c1', '/repo', 'HEAD');
    baselines.record('c1', '/repo', 'abc');
    baselines.record('c1', '/repo', '--output=x');
    expect(baselines.baseFor('c1', '/repo'), isNull);
    baselines.record('c1', '/repo', _sha2);
    expect(baselines.baseFor('c1', '/repo'), _sha2);
  });

  test('beyond the cap the least recently captured folder goes', () {
    final small = GitTurnBaselines(maxEntries: 3);
    for (var i = 0; i < 3; i++) {
      small.record('c1', '/r$i', 'aaaaaaa$i');
    }
    // Re-capturing /r0 makes it the newest.
    small.record('c1', '/r0', 'bbbbbbb0');
    small.record('c1', '/r3', 'aaaaaaa3');
    expect(small.baseFor('c1', '/r1'), isNull);
    expect(small.baseFor('c1', '/r0'), 'bbbbbbb0');
    expect(small.baseFor('c1', '/r2'), 'aaaaaaa2');
    expect(small.baseFor('c1', '/r3'), 'aaaaaaa3');
  });

  test('recording the same sha again notifies nobody', () {
    var notified = 0;
    baselines.addListener(() => notified++);
    baselines.record('c1', '/repo', _sha1);
    baselines.record('c1', '/repo', _sha1);
    expect(notified, 1);
  });

  group('following the activity aggregate (integration part 1)', () {
    GlobalActivityScope scope(String id) => GlobalActivityScope(
      connectionId: 'c1',
      profile: 'default',
      durableSessionId: id,
      runtimeSessionId: 'rt-$id',
      replayEpoch: 'e1',
    );
    void start(GlobalActivityAggregate aggregate, String id) =>
        aggregate.observeEvent(
          scope: scope(id),
          event: TuiGatewayEvent(
            type: 'message.start',
            sessionId: 'rt-$id',
            payload: const {},
          ),
        );

    test('a turn already running when following starts is not captured; '
        'the folder is looked up only on an idle→busy edge', () async {
      final aggregate = GlobalActivityAggregate.inMemory();
      addTearDown(aggregate.dispose);
      start(aggregate, 'restored');
      final resolved = <String>[];
      final stop = baselines.follow(
        aggregate,
        cwdOf: (_) => null,
        gatewayOf: (_) => gateway,
        resolveCwdOf: (s) async {
          resolved.add(s.durableSessionId);
          return '/repo';
        },
      );
      addTearDown(stop);

      start(aggregate, 'new');
      await pumpEventQueue();
      expect(resolved, ['new']);
      expect(gateway.calls, ['rev-parse:/repo']);
      expect(baselines.baseFor('c1', '/repo'), _sha1);

      // More notifications while both stay busy: no lookup, no capture.
      start(aggregate, 'new');
      aggregate.clearSession('c1', 'default', 'other');
      await pumpEventQueue();
      expect(resolved, ['new']);
      expect(gateway.calls, ['rev-parse:/repo']);

      // The restored one ends and starts again: now it is a new turn.
      aggregate.clearSession('c1', 'default', 'restored');
      await pumpEventQueue();
      gateway.heads['/repo'] = _sha2;
      start(aggregate, 'restored');
      await pumpEventQueue();
      expect(resolved, ['new', 'restored']);
      expect(baselines.baseFor('c1', '/repo'), _sha2);
    });
  });

  group('the chat in front (integration part 2)', () {
    var busy = false;
    String? cwd = '/repo';
    var ids = {'s-front'};
    ForegroundGitTurnFeed feed({bool withGateway = true}) {
      final created = ForegroundGitTurnFeed(
        connectionId: 'c1',
        sessionKey: 's-front',
        busy: () => busy,
        sessionIds: () => ids,
        cwd: () => cwd,
        gateway: () => withGateway ? gateway : null,
        baselines: baselines,
      );
      addTearDown(created.dispose);
      return created;
    }

    setUp(() {
      busy = false;
      cwd = '/repo';
      ids = {'s-front'};
    });

    test('one capture per turn, on the idle→busy edge', () async {
      final front = feed();
      front.observe();
      await front.pending;
      expect(gateway.calls, isEmpty);
      busy = true;
      front.observe();
      await front.pending;
      expect(gateway.calls, ['rev-parse:/repo']);
      expect(baselines.baseFor('c1', '/repo'), _sha1);
      // More frames of the same turn: nothing read.
      gateway.heads['/repo'] = _sha2;
      front.observe();
      await front.pending;
      expect(gateway.calls, ['rev-parse:/repo']);
      // busy → idle → busy: the next turn.
      busy = false;
      front.observe();
      busy = true;
      front.observe();
      await front.pending;
      expect(gateway.calls, ['rev-parse:/repo', 'rev-parse:/repo']);
      expect(baselines.baseFor('c1', '/repo'), _sha2);
    });

    test('a chat opened mid-turn does not capture that turn', () async {
      busy = true;
      final front = feed();
      front.observe();
      await front.pending;
      expect(gateway.calls, isEmpty);
      expect(baselines.baseFor('c1', '/repo'), isNull);
      busy = false;
      front.observe();
      busy = true;
      front.observe();
      await front.pending;
      expect(gateway.calls, ['rev-parse:/repo']);
    });

    test('no folder or no git routes at the edge: nothing is read', () async {
      cwd = null;
      final front = feed();
      busy = true;
      front.observe();
      await front.pending;
      var otherBusy = false;
      final routeless = ForegroundGitTurnFeed(
        connectionId: 'c1',
        sessionKey: 's-other',
        busy: () => otherBusy,
        sessionIds: () => const {'s-other'},
        cwd: () => '/repo',
        gateway: () => null,
        baselines: baselines,
      );
      addTearDown(routeless.dispose);
      otherBusy = true;
      routeless.observe();
      await routeless.pending;
      expect(gateway.calls, isEmpty);
      expect(baselines.baseFor('c1', '/repo'), isNull);
    });

    test('the aggregate does not capture a turn of the claimed session; '
        'released, it captures again', () async {
      final aggregate = GlobalActivityAggregate.inMemory();
      addTearDown(aggregate.dispose);
      final stop = baselines.follow(
        aggregate,
        cwdOf: (_) => '/repo',
        gatewayOf: (_) => gateway,
      );
      addTearDown(stop);
      GlobalActivityScope scope(String id) => GlobalActivityScope(
        connectionId: 'c1',
        profile: 'default',
        durableSessionId: id,
        runtimeSessionId: 'rt-$id',
        replayEpoch: 'e1',
      );
      void start(String id) => aggregate.observeEvent(
        scope: scope(id),
        event: TuiGatewayEvent(
          type: 'message.start',
          sessionId: 'rt-$id',
          payload: const {},
        ),
      );

      // The chat in front recorded its turn's base; the roster hears the
      // same turn late, after the agent committed.
      final front = feed();
      busy = true;
      front.observe();
      await front.pending;
      expect(baselines.baseFor('c1', '/repo'), _sha1);
      gateway.heads['/repo'] = _sha2;
      start('s-front');
      await pumpEventQueue();
      expect(gateway.calls, ['rev-parse:/repo']);
      expect(baselines.baseFor('c1', '/repo'), _sha1);

      // A session id the chat learns later (the stored id) is claimed too.
      ids = {'s-front', 's-stored'};
      front.observe();
      start('s-stored');
      await pumpEventQueue();
      expect(gateway.calls, ['rev-parse:/repo']);

      // Closed mid-turn: the turn still running is not captured mid-way;
      // the next one, heard only by the aggregate, is.
      front.dispose();
      aggregate.clearSession('c1', 'default', 's-stored');
      start('s-front');
      await pumpEventQueue();
      expect(gateway.calls, ['rev-parse:/repo']);
      aggregate.clearSession('c1', 'default', 's-front');
      await pumpEventQueue();
      start('s-front');
      await pumpEventQueue();
      expect(gateway.calls, ['rev-parse:/repo', 'rev-parse:/repo']);
      expect(baselines.baseFor('c1', '/repo'), _sha2);
    });

    test('closed mid-turn before the aggregate heard that turn: its late '
        'roster does not replace the base (review 1, finding 4)', () async {
      final aggregate = GlobalActivityAggregate.inMemory();
      addTearDown(aggregate.dispose);
      final stop = baselines.follow(
        aggregate,
        cwdOf: (_) => '/repo',
        gatewayOf: (_) => gateway,
      );
      addTearDown(stop);
      void start(String id) => aggregate.observeEvent(
        scope: GlobalActivityScope(
          connectionId: 'c1',
          profile: 'default',
          durableSessionId: id,
          runtimeSessionId: 'rt-$id',
          replayEpoch: 'e1',
        ),
        event: TuiGatewayEvent(
          type: 'message.start',
          sessionId: 'rt-$id',
          payload: const {},
        ),
      );

      // The chat in front captures its turn; the agent then commits.
      final front = feed();
      busy = true;
      front.observe();
      await front.pending;
      expect(baselines.baseFor('c1', '/repo'), _sha1);
      gateway.heads['/repo'] = _sha2;

      // Closed with the turn running; the aggregate had not listed it yet.
      front.dispose();
      start('s-front');
      await pumpEventQueue();
      expect(gateway.calls, ['rev-parse:/repo'], reason: 'no mid-turn read');
      expect(baselines.baseFor('c1', '/repo'), _sha1);

      // That turn ends; the next one, heard only by the aggregate, counts.
      aggregate.clearSession('c1', 'default', 's-front');
      await pumpEventQueue();
      start('s-front');
      await pumpEventQueue();
      expect(gateway.calls, ['rev-parse:/repo', 'rev-parse:/repo']);
      expect(baselines.baseFor('c1', '/repo'), _sha2);
    });

    test(
      'closed while idle: the aggregate captures the next turn at once',
      () async {
        final aggregate = GlobalActivityAggregate.inMemory();
        addTearDown(aggregate.dispose);
        final stop = baselines.follow(
          aggregate,
          cwdOf: (_) => '/repo',
          gatewayOf: (_) => gateway,
        );
        addTearDown(stop);
        final front = feed();
        front.observe();
        await front.pending;
        front.dispose();
        aggregate.observeEvent(
          scope: const GlobalActivityScope(
            connectionId: 'c1',
            profile: 'default',
            durableSessionId: 's-front',
            runtimeSessionId: 'rt-s-front',
            replayEpoch: 'e1',
          ),
          event: TuiGatewayEvent(
            type: 'message.start',
            sessionId: 'rt-s-front',
            payload: const {},
          ),
        );
        await pumpEventQueue();
        expect(gateway.calls, ['rev-parse:/repo']);
        expect(baselines.baseFor('c1', '/repo'), _sha1);
      },
    );

    test('closed mid-turn, then reopened and closed at rest: the hold goes '
        '(review 2, finding D)', () async {
      final aggregate = GlobalActivityAggregate.inMemory();
      addTearDown(aggregate.dispose);
      final stop = baselines.follow(
        aggregate,
        cwdOf: (_) => '/repo',
        gatewayOf: (_) => gateway,
      );
      addTearDown(stop);

      // A turn captured by the chat, closed while it runs; the aggregate
      // never lists it (it ended before the roster came).
      final front = feed();
      busy = true;
      front.observe();
      await front.pending;
      expect(baselines.baseFor('c1', '/repo'), _sha1);
      gateway.heads['/repo'] = _sha2;
      front.dispose();

      // Reopened at rest and closed at rest: that turn is over.
      busy = false;
      final again = feed();
      again.observe();
      await again.pending;
      again.dispose();
      expect(gateway.calls, ['rev-parse:/repo']);

      // A later turn heard only by the aggregate (started from Desktop) gets
      // its own base, not the one of the turn before.
      aggregate.observeEvent(
        scope: const GlobalActivityScope(
          connectionId: 'c1',
          profile: 'default',
          durableSessionId: 's-front',
          runtimeSessionId: 'rt-s-front',
          replayEpoch: 'e1',
        ),
        event: TuiGatewayEvent(
          type: 'message.start',
          sessionId: 'rt-s-front',
          payload: const {},
        ),
      );
      await pumpEventQueue();
      expect(gateway.calls, ['rev-parse:/repo', 'rev-parse:/repo']);
      expect(baselines.baseFor('c1', '/repo'), _sha2);
    });
  });

  group('a slow HEAD read (review 1, finding 5)', () {
    test('an older turn answering last does not replace a newer turn\'s '
        'base', () async {
      final held = _HeldGateway();
      Future<void> edge(String session) => baselines.observeBusy(
        connectionId: 'c1',
        sessionKey: session,
        busy: true,
        cwd: '/repo',
        gateway: held,
      );
      final older = edge('s-old');
      final newer = edge('s-new');
      expect(held.reads, hasLength(2));
      held.reads[1].complete(_sha2);
      await newer;
      expect(baselines.baseFor('c1', '/repo'), _sha2);
      held.reads[0].complete(_sha1);
      await older;
      expect(baselines.baseFor('c1', '/repo'), _sha2);

      // A later turn still moves it.
      final later = edge('s-later');
      held.reads[2].complete(_sha3);
      await later;
      expect(baselines.baseFor('c1', '/repo'), _sha3);
    });

    test('the order is the turns\', not the folder lookups\'', () async {
      final held = _HeldGateway();
      final slowCwd = Completer<String?>();
      final older = baselines.observeBusy(
        connectionId: 'c1',
        sessionKey: 's-old',
        busy: true,
        cwd: null,
        gateway: held,
        resolveCwd: () => slowCwd.future,
      );
      final newer = baselines.observeBusy(
        connectionId: 'c1',
        sessionKey: 's-new',
        busy: true,
        cwd: '/repo',
        gateway: held,
      );
      held.reads.single.complete(_sha2);
      await newer;
      slowCwd.complete('/repo');
      await pumpEventQueue();
      held.reads[1].complete(_sha1);
      await older;
      expect(baselines.baseFor('c1', '/repo'), _sha2);
    });

    test('other folders keep their own order', () async {
      final held = _HeldGateway();
      Future<void> edge(String session, String cwd) => baselines.observeBusy(
        connectionId: 'c1',
        sessionKey: session,
        busy: true,
        cwd: cwd,
        gateway: held,
      );
      final a = edge('s-a', '/a');
      final b = edge('s-b', '/b');
      held.reads[1].complete(_sha2);
      await b;
      held.reads[0].complete(_sha1);
      await a;
      expect(baselines.baseFor('c1', '/a'), _sha1);
      expect(baselines.baseFor('c1', '/b'), _sha2);
    });
  });
}
