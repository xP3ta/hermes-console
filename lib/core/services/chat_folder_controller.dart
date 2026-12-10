import 'package:flutter/foundation.dart';

import '../models/desktop_control_center.dart';
import '../models/git_review.dart';
import 'desktop_control_gateway.dart';
import 'git_hub_gateway.dart';
import 'session_workspace_gateway.dart';

/// Where the conversation stands: it decides which Hermes call applies a
/// folder (Desktop `use-cwd-actions.ts` and the session list's move).
typedef ChatFolderSession = ({
  /// A new chat that has sent nothing yet.
  bool draft,
  String? runtimeId,
  String? storedId,

  /// A turn runs: Hermes refuses to re-home it.
  bool busy,
});

enum ChatFolderOutcome {
  applied,
  busy,
  missingFolder,
  failed,
  unsupported,

  /// The chat had already started: there is no draft left to change.
  alreadyStarted,
}

/// The working folder of one conversation.
///
/// Before the first send the pick stays here and travels on `session.create`
/// (`cwd` + `cwd_explicit`); afterwards it is applied on the server.
class ChatFolderController extends ChangeNotifier {
  ChatFolderController({
    required this.readGateway,
    required this.readGit,
    required this.readSession,
    required String profile,
  }) : profile = profile.trim();

  final HermesSessionWorkspaceGateway? Function() readGateway;
  final HermesGitHubGateway? Function() readGit;
  final ChatFolderSession Function() readSession;
  final String profile;

  ProjectTreeSnapshot? _tree;
  bool? _supported;
  bool _probing = false;
  bool _applying = false;
  bool _disposed = false;

  /// Null: nothing picked here. Empty: "the server's default folder".
  String? _pick;
  String? _movedTo;
  int _pickGeneration = 0;

  GitRepoStatus? _status;
  String? _statusFolder;
  int _statusGeneration = 0;
  int _checkoutRevision = 0;

  /// True once the server proved it serves projects. Until then, and on a
  /// server that does not, nothing of this is drawn.
  bool get available => _supported == true && readGateway() != null;

  bool get applying => _applying;

  List<ProjectNode> get projects => _tree?.projects ?? const [];

  ChatFolderSession get session => readSession();

  HermesSessionWorkspaceGateway? get gateway => readGateway();

  HermesGitHubGateway? get git => readGit();

  /// The folder a new chat will be created in: the pick made here, else
  /// [preselected] (a chat opened from a project).
  String? draftFolder(String? preselected) {
    final folder = (_pick ?? preselected)?.trim() ?? '';
    return folder.isEmpty ? null : folder;
  }

  /// The folder a stored session was moved to from this chat, until a live
  /// runtime reports its own.
  String? get movedTo => _movedTo;

  /// The branch git reports for [folder]; null when unread or not a
  /// repository.
  GitRepoStatus? statusOf(String? folder) =>
      folder != null && folder == _statusFolder ? _status : null;

  /// Reads `projects.tree` once; a failure that is not "unsupported" is
  /// retried by the next call.
  Future<void> probe({bool refresh = false}) async {
    final gateway = readGateway();
    if (gateway == null || _probing || _supported == false) return;
    if (_supported == true && !refresh) return;
    _probing = true;
    try {
      final tree = await gateway.projectTree(
        profile: profile.isEmpty ? null : profile,
      );
      _tree = tree;
      _supported = true;
    } on DesktopControlFailure catch (failure) {
      if (failure.kind == DesktopControlFailureKind.unsupported) {
        _supported = false;
      }
    } catch (error) {
      debugPrint('[chat-folder] probe failed (${error.runtimeType})');
    } finally {
      _probing = false;
      _notify();
    }
  }

  /// Bumped after this chat switched a checkout, so the screen reads git
  /// again.
  int get checkoutRevision => _checkoutRevision;

  /// After `git switch` in [folder]: reads its status again.
  Future<void> branchSwitched(String folder) async {
    _checkoutRevision++;
    await readStatus(folder);
  }

  /// Reads git's status of [folder]. Null when it is not a repository, the
  /// server has no git routes or the read failed.
  Future<GitRepoStatus?> readStatus(String folder) async {
    final git = readGit();
    final generation = ++_statusGeneration;
    GitRepoStatus? status;
    if (git != null && !git.gitReviewKnownUnsupported) {
      try {
        status = await git.gitRepoStatus(folder);
      } catch (error) {
        debugPrint('[chat-folder] git status failed (${error.runtimeType})');
      }
    }
    if (generation == _statusGeneration) {
      _statusFolder = folder;
      _status = status;
      _notify();
    }
    return status;
  }

  /// "The server's default folder" for a chat not yet created.
  ChatFolderOutcome clearDraftFolder() {
    final now = readSession();
    if (!_isDraft(now)) return ChatFolderOutcome.alreadyStarted;
    _pickGeneration++;
    _pick = '';
    _notify();
    return ChatFolderOutcome.applied;
  }

  static bool _isDraft(ChatFolderSession session) =>
      session.draft && session.runtimeId == null && session.storedId == null;

  Future<ChatFolderOutcome> apply(String folder) async {
    final gateway = readGateway();
    final path = folder.trim();
    if (gateway == null || path.isEmpty) return ChatFolderOutcome.failed;
    final now = readSession();
    if (now.busy || _applying) return ChatFolderOutcome.busy;
    _applying = true;
    _notify();
    try {
      if (_isDraft(now)) return await _pickForDraft(gateway, path);
      final runtime = now.runtimeId;
      if (runtime != null) {
        await gateway.setSessionWorkingDirectory(runtime, path);
        _movedTo = null;
        return ChatFolderOutcome.applied;
      }
      final stored = now.storedId;
      if (stored == null) return ChatFolderOutcome.failed;
      final moved = await gateway.moveSessionWorkspace(
        sessionKey: stored,
        cwd: path,
        profile: profile.isEmpty ? null : profile,
      );
      _movedTo = moved.cwd;
      return ChatFolderOutcome.applied;
    } on DesktopControlFailure catch (failure) {
      if (failure.kind == DesktopControlFailureKind.unsupported) {
        _supported = false;
        return ChatFolderOutcome.unsupported;
      }
      return switch (failure.code) {
        4009 => ChatFolderOutcome.busy,
        4016 || 4017 => ChatFolderOutcome.missingFolder,
        _ => ChatFolderOutcome.failed,
      };
    } catch (error) {
      debugPrint('[chat-folder] apply failed (${error.runtimeType})');
      return ChatFolderOutcome.failed;
    } finally {
      _applying = false;
      _notify();
    }
  }

  /// Desktop's order: the pick counts at once, then the server's normalized
  /// folder replaces it. A failed read keeps the picked path.
  Future<ChatFolderOutcome> _pickForDraft(
    HermesSessionWorkspaceGateway gateway,
    String path,
  ) async {
    final generation = ++_pickGeneration;
    _pick = path;
    _notify();
    try {
      final info = await gateway.projectFolderInfo(
        path,
        profile: profile.isEmpty ? null : profile,
      );
      if (generation != _pickGeneration) return ChatFolderOutcome.applied;
      // A session created meanwhile took the picked path; leave it.
      if (!_isDraft(readSession())) return ChatFolderOutcome.applied;
      _pick = info.cwd;
    } catch (error) {
      debugPrint('[chat-folder] project read failed (${error.runtimeType})');
    }
    return ChatFolderOutcome.applied;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
