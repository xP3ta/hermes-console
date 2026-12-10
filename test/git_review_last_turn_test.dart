// The «último turno» scope of the review controller: base lookup, the
// since-reads, the empty states, and no writes.
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/git_review.dart';
import 'package:hermes_android/core/services/git_review_controller.dart';
import 'package:hermes_android/core/services/git_turn_baselines.dart';

import 'support/fake_git_review_gateway.dart';

const _sha = 'abcdef1234567';

({
  GitReviewController controller,
  FakeGitReviewGateway gateway,
  GitTurnBaselines baselines,
})
_make() {
  final gateway = FakeGitReviewGateway(
    status: const GitRepoStatus(branch: 'main', changed: 1),
    files: const [GitReviewFile(path: 'dirty.txt', status: 'M')],
  )..lastTurnFiles = const [GitReviewFile(path: 'turn.txt', status: 'M')];
  final baselines = GitTurnBaselines();
  final controller = GitReviewController(
    gateway: gateway,
    connectionId: 'c1',
    repoPath: '/srv/repo',
    cache: GitStatusCache.instance,
    baselines: baselines,
  );
  addTearDown(controller.dispose);
  return (controller: controller, gateway: gateway, baselines: baselines);
}

void main() {
  setUp(GitStatusCache.instance.clear);

  test('with a base it lists what changed since it', () async {
    final h = _make()..baselines.record('c1', '/srv/repo', _sha);
    await h.controller.setScope(GitReviewScope.lastTurn);
    expect(h.controller.phase, GitReviewPhase.ready);
    expect(h.controller.files.map((f) => f.path), ['turn.txt']);
    expect(h.controller.shownBase, _sha);
    expect(h.controller.lastTurnWithoutBase, isFalse);
    expect(h.gateway.calls, contains('list:lastTurn:$_sha'));
  });

  test('without a base it is empty and asks the server nothing', () async {
    final h = _make();
    await h.controller.setScope(GitReviewScope.lastTurn);
    expect(h.controller.phase, GitReviewPhase.ready);
    expect(h.controller.files, isEmpty);
    expect(h.controller.lastTurnWithoutBase, isTrue);
    expect(h.gateway.calls.where((c) => c.startsWith('list')), isEmpty);
  });

  test('diffs are read since the base; none without one', () async {
    final h = _make()..baselines.record('c1', '/srv/repo', _sha);
    h.gateway.diffs['turn.txt'] = const GitReviewDiff(binary: true);
    await h.controller.setScope(GitReviewScope.lastTurn);
    final diff = await h.controller.diffOf(h.controller.files.single);
    expect(diff.binary, isTrue);
    expect(
      h.gateway.calls.any((c) => c.startsWith('diff:lastTurn:')),
      isTrue,
    );
  });

  test('commit stays off outside the uncommitted scope', () async {
    final h = _make()..baselines.record('c1', '/srv/repo', _sha);
    await h.controller.setScope(GitReviewScope.lastTurn);
    expect(await h.controller.commit('msg'), isFalse);
    expect(h.gateway.commits, isEmpty);
  });

  test('going back to uncommitted forgets the base', () async {
    final h = _make()..baselines.record('c1', '/srv/repo', _sha);
    await h.controller.setScope(GitReviewScope.lastTurn);
    await h.controller.setScope(GitReviewScope.uncommitted);
    expect(h.controller.shownBase, isNull);
    expect(h.controller.files.map((f) => f.path), ['dirty.txt']);
  });
}
