import 'dart:async';

import 'package:hermes_android/core/models/git_review.dart';
import 'package:hermes_android/core/services/desktop_control_gateway.dart';
import 'package:hermes_android/core/services/git_review_gateway.dart';

/// Deterministic in-memory [HermesGitReviewGateway]: no socket, no timer.
/// Each read answers from the fields; a [Completer] in [statusGate] holds
/// the next status read until the test completes it.
class FakeGitReviewGateway
    implements HermesGitReviewGateway, HermesGitLastTurnGateway {
  FakeGitReviewGateway({
    this.status = const GitRepoStatus(branch: 'main'),
    List<GitReviewFile> files = const [],
    this.writes = true,
  }) : files = List.of(files);

  GitRepoStatus? status;
  List<GitReviewFile> files;
  bool writes;

  /// Answers the branch scope (the branch against its base).
  List<GitReviewFile> branchFiles = const [];

  /// Thrown by every read while set.
  Object? readFailure;

  /// Thrown by commit / stage while set.
  Object? writeFailure;

  /// Answers [gitReviewDiff]; a missing path is an empty diff.
  final Map<String, GitReviewDiff> diffs = {};

  /// Holds the next status read open until completed.
  Completer<void>? statusGate;

  /// Holds the next commit open until completed (a slow commit).
  Completer<void>? commitGate;

  /// Holds the next stage / unstage open until completed.
  Completer<void>? stageGate;

  /// Like the server with nothing staged: `git add -A` runs before the
  /// commit, so a refused commit still leaves every file staged.
  bool stagesAllBeforeCommit = false;

  final List<String> calls = [];
  final List<String> commits = [];
  bool unsupported = false;

  @override
  bool get gitWritesAllowed => writes;

  @override
  bool get gitReviewKnownUnsupported => unsupported;

  void _read() {
    final failure = readFailure;
    if (failure != null) throw failure;
  }

  @override
  Future<GitRepoStatus?> gitRepoStatus(String repoPath) async {
    calls.add('status');
    final gate = statusGate;
    if (gate != null) {
      statusGate = null;
      await gate.future;
    }
    _read();
    final failure = statusFailure;
    if (failure != null) throw failure;
    return status;
  }

  @override
  Future<GitReviewList> gitReviewList(
    String repoPath, {
    GitReviewScope scope = GitReviewScope.uncommitted,
  }) async {
    calls.add(scope == GitReviewScope.uncommitted ? 'list' : 'list:branch');
    final listFailed = listFailure;
    if (listFailed != null && scope == GitReviewScope.uncommitted) {
      throw listFailed;
    }
    // The branch scope answers what it held when asked, after [branchGate].
    final answerFiles = scope == GitReviewScope.uncommitted
        ? files
        : branchFiles;
    final gate = scope == GitReviewScope.branch ? branchGate : null;
    if (gate != null) {
      branchGate = null;
      await gate.future;
    }
    _read();
    return GitReviewList(
      files: List.unmodifiable(answerFiles),
      base: scope == GitReviewScope.uncommitted ? null : branchBase,
    );
  }

  @override
  Future<GitReviewDiff> gitReviewDiff(
    String repoPath,
    GitReviewFile file, {
    GitReviewScope scope = GitReviewScope.uncommitted,
  }) async {
    // The branch scope apart: a saved file's diff is not the working
    // tree's.
    calls.add(
      scope == GitReviewScope.branch
          ? 'diff:branch:${file.path}'
          : 'diff:${file.path}:${file.staged}',
    );
    _read();
    return diffs[file.path] ?? const GitReviewDiff();
  }

  /// Holds the next branch-scope list open until completed.
  Completer<void>? branchGate;

  /// Thrown by the uncommitted list alone (the status still answers).
  Object? listFailure;

  /// Thrown by [gitRepoStatus] alone (the list still answers).
  Object? statusFailure;

  /// The base the branch scope answers with; null as a server without one.
  String? branchBase = 'abc123';

  /// Answers [gitRevParse] per folder; a missing folder is not a repository.
  final Map<String, String> heads = {};

  /// Answers the last-turn scope (everything since the captured base).
  List<GitReviewFile> lastTurnFiles = const [];

  @override
  Future<String?> gitRevParse(String repoPath, {String? ref}) async {
    calls.add('rev-parse:$repoPath');
    _read();
    return heads[repoPath];
  }

  @override
  Future<GitReviewList> gitReviewListSince(String repoPath, String base) async {
    calls.add('list:lastTurn:$base');
    _read();
    return GitReviewList(files: List.unmodifiable(lastTurnFiles), base: base);
  }

  @override
  Future<GitReviewDiff> gitReviewDiffSince(
    String repoPath,
    GitReviewFile file,
    String base,
  ) async {
    calls.add('diff:lastTurn:${file.path}:$base');
    _read();
    return diffs[file.path] ?? const GitReviewDiff();
  }

  void _write() {
    if (!writes) {
      throw const DesktopControlFailure(DesktopControlFailureKind.forbidden);
    }
    final failure = writeFailure;
    if (failure != null) throw failure;
  }

  Future<void> _holdStage() async {
    final gate = stageGate;
    if (gate != null) {
      stageGate = null;
      await gate.future;
    }
  }

  GitReviewFile _withStaged(GitReviewFile file, bool staged) => GitReviewFile(
    path: file.path,
    added: file.added,
    removed: file.removed,
    status: file.status,
    staged: staged,
  );

  @override
  Future<void> gitStage(String repoPath, String file) async {
    calls.add('stage:$file');
    await _holdStage();
    _write();
    files = [for (final f in files) f.path == file ? _withStaged(f, true) : f];
  }

  @override
  Future<void> gitUnstage(String repoPath, String file) async {
    calls.add('unstage:$file');
    await _holdStage();
    _write();
    files = [for (final f in files) f.path == file ? _withStaged(f, false) : f];
  }

  @override
  Future<void> gitCommit(String repoPath, String message) async {
    calls.add('commit');
    final gate = commitGate;
    if (gate != null) {
      commitGate = null;
      await gate.future;
    }
    if (stagesAllBeforeCommit && files.every((f) => !f.staged)) {
      files = [for (final f in files) _withStaged(f, true)];
    }
    _write();
    commits.add(message);
    files = [];
    final current = status;
    if (current != null) {
      status = GitRepoStatus(branch: current.branch, ahead: current.ahead + 1);
    }
  }
}
