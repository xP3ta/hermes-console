import '../models/desktop_control_center.dart';
import '../models/session_workspace_move.dart';
import 'desktop_control_gateway.dart';

/// The folder and branch Hermes resolves for a picked path
/// (`config.get {key: 'project'}`).
final class SessionFolderInfo {
  final String cwd;
  final String branch;

  const SessionFolderInfo({required this.cwd, this.branch = ''});
}

/// What choosing a chat's working folder needs, exactly the calls Hermes
/// Desktop makes: the projects tree, `config.get project` for a folder picked
/// before the first send, `session.cwd.set` for a live session and
/// `session.workspace.move` for a stored one.
abstract interface class HermesSessionWorkspaceGateway {
  /// `projects.tree` of [profile] (the server's launch profile when empty).
  Future<ProjectTreeSnapshot> projectTree({String? profile});

  /// `config.get {key: 'project', cwd}`.
  Future<SessionFolderInfo> projectFolderInfo(String cwd, {String? profile});

  /// `session.cwd.set`; Hermes refuses it (4009) while a turn runs.
  Future<void> setSessionWorkingDirectory(String runtimeSessionId, String path);

  /// `session.workspace.move` on the stored session id.
  Future<SessionWorkspaceMoveResult> moveSessionWorkspace({
    required String sessionKey,
    required String cwd,
    String? profile,
  });

  /// The server's folders as [profile] sees them.
  HermesPinnedProjectFiles workspaceFiles(String profile);

  /// `/api/fs/default-cwd`: where the folder picker starts.
  Future<String?> projectDefaultFolder();
}
