// The project tree of every bot at once: Hermes Desktop's all-profiles
// sidebar (`apps/desktop/src/store/projects.ts` `viewingAllProfiles`,
// `refreshProjectTreeAcrossProfiles`), read from
// `GET /api/profiles/projects/tree` (`hermes_cli/web_routers/profiles.py`).
//
// The server folds the same folder of several profiles into one project
// (keyed by `mergeKey`) and stamps every session row with the `profile` that
// owns it; a group header never claims a single owner.
import 'desktop_control_center.dart';

/// One project of the all-bots tree.
final class AllProfilesProject {
  /// The project as the per-profile tree models it; every session preview
  /// and lane row carries its owner in [ProjectSessionPreview.profile].
  final ProjectNode node;

  /// The server's folder identity (`_path_key`): the key two per-profile
  /// reads of the same folder share. Falls back to path, then id, as
  /// Desktop does.
  final String mergeKey;

  const AllProfilesProject({required this.node, required this.mergeKey});

  /// The bots that own at least one session listed under this project
  /// (previews and lanes), in first-seen order.
  List<String> get profiles {
    final seen = <String>{};
    void add(String profile) {
      if (profile.isNotEmpty) seen.add(profile);
    }

    for (final session in node.previewSessions) {
      add(session.profile);
    }
    for (final repo in node.repositories) {
      for (final lane in repo.lanes) {
        for (final session in lane.sessions) {
          add(session.profile);
        }
      }
    }
    return List.unmodifiable(seen);
  }
}

/// A bot whose tree could not be read this time (the server's `errors`, or a
/// per-profile read that failed). Only the bot name and a short reason
/// class; never the server's text.
final class ProjectTreeProfileError {
  final String profile;

  /// `forbidden` (the grant does not cover this bot), `unavailable`, or
  /// `error`.
  final String reason;

  const ProjectTreeProfileError({required this.profile, required this.reason});

  @override
  bool operator ==(Object other) =>
      other is ProjectTreeProfileError &&
      other.profile == profile &&
      other.reason == reason;

  @override
  int get hashCode => Object.hash(profile, reason);

  @override
  String toString() => 'ProjectTreeProfileError($profile, $reason)';
}

/// The all-bots tree. `active_id` is always null on this route: ownership is
/// per bot, so no project is "the active one".
final class AllProfilesProjectTree {
  final List<AllProfilesProject> projects;

  /// Sessions the tree places under a project (Desktop hides them from the
  /// unsorted list).
  final List<String> scopedSessionIds;

  final List<ProjectTreeProfileError> errors;

  /// True when the tree was assembled from one read per bot (a native grant
  /// that names one profile refused the single read).
  final bool assembledPerProfile;

  const AllProfilesProjectTree({
    required this.projects,
    required this.scopedSessionIds,
    required this.errors,
    this.assembledPerProfile = false,
  });

  /// Parses an already merged payload (`projects`, `scoped_session_ids`,
  /// `errors`). Rows Console cannot read are skipped, as
  /// [ProjectTreeSnapshot.fromJson] skips them.
  factory AllProfilesProjectTree.fromJson(
    Map<String, dynamic> json, {
    bool assembledPerProfile = false,
  }) {
    final projects = <AllProfilesProject>[];
    final rows = json['projects'];
    if (rows is List) {
      for (final row in rows) {
        if (row is! Map) continue;
        final map = Map<String, dynamic>.from(row);
        final node = ProjectNode.tryParse(map);
        if (node == null) continue;
        projects.add(
          AllProfilesProject(node: node, mergeKey: projectMergeKey(map)),
        );
      }
    }
    final scoped = json['scoped_session_ids'];
    return AllProfilesProjectTree(
      projects: List.unmodifiable(projects),
      scopedSessionIds: List.unmodifiable(
        scoped is List ? scoped.whereType<String>() : const <String>[],
      ),
      errors: List.unmodifiable(parseProjectTreeErrors(json['errors'])),
      assembledPerProfile: assembledPerProfile,
    );
  }
}

/// `mergeKey ?? path ?? id`, as Desktop keys a per-profile read
/// (`electron/profile-session-routing.ts::mergeProfileProjectTrees`).
String projectMergeKey(Map<String, dynamic> project) {
  for (final key in const ['mergeKey', 'path', 'id']) {
    final value = project[key];
    if (value is String && value.isNotEmpty) return value;
    if (value != null && value is! String) return '$value';
  }
  return '';
}

/// Reason classes Console keeps; the server's own error text is never one.
const Set<String> projectTreeErrorReasons = {'forbidden', 'unavailable', 'error'};

/// The `errors` rows (`{profile, error}`), reduced to the bot name and a
/// reason class: a per-bot read's class is kept, any server text becomes
/// `error`.
List<ProjectTreeProfileError> parseProjectTreeErrors(Object? raw) => [
  if (raw is List)
    for (final row in raw)
      if (row is Map && row['profile'] is String)
        ProjectTreeProfileError(
          profile: row['profile'] as String,
          reason: projectTreeErrorReasons.contains(row['error'])
              ? row['error'] as String
              : 'error',
        ),
];
