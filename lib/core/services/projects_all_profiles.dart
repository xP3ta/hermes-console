// Reader of the all-bots project tree (`GET /api/profiles/projects/tree`)
// and the `projects.changed` signal that tells it to read again.
//
// References (Hermes Agent 0.23.4):
// - Route: `hermes_cli/web_routers/profiles.py::get_profiles_projects_tree`.
//   One read folds every profile's tree by folder (`_merge_profile_tree`).
//   `?profile=<p>` limits it to one profile: "a native grant may read only
//   its own, so the Desktop merges one such read per profile by each
//   project's `mergeKey`".
// - Native grant check: `hermes_cli/dashboard_auth/native_http.py`
//   (`_check_profile_scope`): the aggregate route without a `profile` the
//   grant owns is refused (`profile_scope_mismatch`, 403).
// - Per-profile assembly: Desktop
//   `apps/desktop/electron/profile-session-routing.ts`
//   (`fetchAllProfilesAggregatePerProfile`, `mergeProfileProjectTrees`,
//   `mergeProjectInto`, `mergeTreeById`), copied here rule for rule.
// - Event: `tui_gateway/contracts/events.py` `projects.changed`
//   ("projects.db moved; refetch the project list + tree"), sent by
//   `tui_gateway/change_watcher.py`; Desktop re-reads on it
//   (`use-message-stream/gateway-event/lifecycle.ts`), ccode too
//   (`src/hermes/client.ts::onGatewayEvent`).
import 'dart:convert';

import '../models/project_tree_all.dart';
import 'connection_manager.dart' show DashboardHttpException;
import 'tui_gateway_client.dart' show TuiGatewayEvent;

/// One Dashboard REST read (`DashboardClient.apiGetWithin`): [endpoint] is
/// the path after `/api/`, with its query.
typedef ProjectTreeGet = Future<Map<String, dynamic>> Function(String endpoint);

/// The bot names `GET /api/profiles` lists (a native grant may read it).
typedef ProfileNamesLoader = Future<List<String>> Function();

/// The server has no all-profiles tree (404/405: an older Hermes). The
/// caller keeps the per-bot tree; nothing is assembled by hand.
final class ProjectsAllProfilesUnsupported implements Exception {
  const ProjectsAllProfilesUnsupported();

  @override
  String toString() => 'ProjectsAllProfilesUnsupported';
}

/// No bot's tree could be read. [errors] names each bot and a reason class.
final class ProjectsAllProfilesUnavailable implements Exception {
  final List<ProjectTreeProfileError> errors;

  const ProjectsAllProfilesUnavailable(this.errors);

  @override
  String toString() => 'ProjectsAllProfilesUnavailable(${errors.length})';
}

final class ProjectsAllProfilesReader {
  ProjectsAllProfilesReader({required this.get, required this.profileNames});

  final ProjectTreeGet get;
  final ProfileNamesLoader profileNames;

  static const String route = 'profiles/projects/tree';

  /// The all-bots tree. One read first; when a grant scoped to one profile
  /// refuses it (403), or [perProfile] says so up front, one read per bot
  /// from `GET /api/profiles`, merged as Desktop merges them.
  Future<AllProfilesProjectTree> read({
    int previewLimit = 3,
    bool perProfile = false,
  }) async {
    final limit = previewLimit < 0 ? 0 : previewLimit;
    if (!perProfile) {
      try {
        final body = await get('$route?preview_limit=$limit');
        return AllProfilesProjectTree.fromJson(body);
      } on DashboardHttpException catch (error) {
        if (error.statusCode == 404 || error.statusCode == 405) {
          throw const ProjectsAllProfilesUnsupported();
        }
        if (error.statusCode != 403) rethrow;
      }
    }
    return _readPerProfile(limit);
  }

  Future<AllProfilesProjectTree> _readPerProfile(int previewLimit) async {
    final names = <String>[];
    for (final name in await profileNames()) {
      final trimmed = name.trim();
      if (trimmed.isNotEmpty && !names.contains(trimmed)) names.add(trimmed);
    }
    final reads = await Future.wait([
      for (final name in names) _readOne(name, previewLimit),
    ]);
    if (!reads.any((read) => read.data != null)) {
      // Every bot refused or failed: the single request would have failed
      // too. A route that is simply missing stays "unsupported".
      if (reads.isNotEmpty &&
          reads.every((read) => read.error?.reason == 'unavailable')) {
        throw const ProjectsAllProfilesUnsupported();
      }
      throw ProjectsAllProfilesUnavailable([
        for (final read in reads) ?read.error,
      ]);
    }
    return AllProfilesProjectTree.fromJson(
      mergeProfileProjectTrees(reads, previewLimit),
      assembledPerProfile: true,
    );
  }

  Future<ProfileTreeRead> _readOne(String profile, int previewLimit) async {
    final query =
        'preview_limit=$previewLimit'
        '&profile=${Uri.encodeQueryComponent(profile)}';
    try {
      return ProfileTreeRead.data(profile, await get('$route?$query'));
    } on DashboardHttpException catch (error) {
      return ProfileTreeRead.failed(
        profile,
        switch (error.statusCode) {
          401 || 403 => 'forbidden',
          404 || 405 => 'unavailable',
          _ => 'error',
        },
      );
    } catch (_) {
      return ProfileTreeRead.failed(profile, 'error');
    }
  }
}

/// One bot's read: its payload, or why it failed.
final class ProfileTreeRead {
  final String profile;
  final Map<String, dynamic>? data;
  final ProjectTreeProfileError? error;

  const ProfileTreeRead.data(this.profile, Map<String, dynamic> this.data)
    : error = null;

  ProfileTreeRead.failed(this.profile, String reason)
    : data = null,
      error = ProjectTreeProfileError(profile: profile, reason: reason);
}

/// Desktop's `mergeProfileProjectTrees`: one group per folder key
/// (`mergeKey ?? path ?? id`), a declared project wins over another bot's
/// automatic entry for the same folder, totals add up, the newest previews
/// across bots are kept, and failed bots are reported in `errors`.
Map<String, dynamic> mergeProfileProjectTrees(
  List<ProfileTreeRead> reads,
  int previewLimit,
) {
  final merged = <String, Map<String, dynamic>>{};
  final order = <String>[];
  final scoped = <Object?>[];
  final errors = <Map<String, dynamic>>[];
  for (final read in reads) {
    final error = read.error;
    if (error != null) {
      errors.add({'profile': error.profile, 'error': error.reason});
      continue;
    }
    // A private copy: merging mutates rows.
    final data = jsonDecode(jsonEncode(read.data)) as Map<String, dynamic>;
    final ids = data['scoped_session_ids'];
    if (ids is List) scoped.addAll(ids);
    final dataErrors = data['errors'];
    if (dataErrors is List) {
      for (final row in dataErrors) {
        if (row is Map) errors.add(Map<String, dynamic>.from(row));
      }
    }
    final projects = data['projects'];
    if (projects is! List) continue;
    for (final incoming in projects) {
      if (incoming is! Map) continue;
      var project = Map<String, dynamic>.from(incoming);
      final key = projectMergeKey(project);
      var existing = merged[key];
      if (existing == null) {
        merged[key] = project;
        order.add(key);
        continue;
      }
      if (existing['isAuto'] == true && project['isAuto'] != true) {
        final swap = existing;
        existing = project;
        project = swap;
        merged[key] = existing;
      }
      _mergeProjectInto(existing, project, previewLimit);
    }
  }
  final projects = [for (final key in order) merged[key]!];
  // Stable sort, newest first, as `Array.prototype.sort` is stable.
  final indexed = projects.asMap().entries.toList()
    ..sort((a, b) {
      final byTime = _number(
        b.value['lastActive'],
      ).compareTo(_number(a.value['lastActive']));
      return byTime != 0 ? byTime : a.key.compareTo(b.key);
    });
  return {
    'projects': [for (final entry in indexed) entry.value],
    'active_id': null,
    'scoped_session_ids': scoped,
    'errors': errors,
  };
}

void _mergeProjectInto(
  Map<String, dynamic> existing,
  Map<String, dynamic> project,
  int previewLimit,
) {
  final repos = _byId(existing['repos']);
  _mergeTreeById(repos, _rows(project['repos']), 'groups');
  existing['repos'] = repos.values.toList();
  for (final total in const ['sessionCount', 'totalTokens', 'totalCostUsd']) {
    existing[total] = _number(existing[total]) + _number(project[total]);
  }
  existing['lastActive'] = _max(existing['lastActive'], project['lastActive']);
  final previews = [
    ..._rows(existing['previewSessions']),
    ..._rows(project['previewSessions']),
  ];
  final ranked = previews.asMap().entries.toList()
    ..sort((a, b) {
      final byTime = _recency(b.value).compareTo(_recency(a.value));
      return byTime != 0 ? byTime : a.key.compareTo(b.key);
    });
  existing['previewSessions'] = [
    for (final entry in ranked.take(previewLimit)) entry.value,
  ];
}

void _mergeTreeById(
  Map<String, Map<String, dynamic>> into,
  List<Map<String, dynamic>> entries,
  String childKey,
) {
  for (final entry in entries) {
    final id = '${entry['id']}';
    final existing = into[id];
    if (existing == null) {
      into[id] = entry;
      continue;
    }
    if (childKey == 'sessions') {
      existing['sessions'] = [
        ..._rows(existing['sessions']),
        ..._rows(entry['sessions']),
      ];
    } else {
      final children = _byId(existing[childKey]);
      _mergeTreeById(children, _rows(entry[childKey]), 'sessions');
      existing[childKey] = children.values.toList();
    }
    if (existing.containsKey('sessionCount')) {
      existing['sessionCount'] =
          _number(existing['sessionCount']) + _number(entry['sessionCount']);
    }
  }
}

Map<String, Map<String, dynamic>> _byId(Object? rows) => {
  for (final row in _rows(rows)) '${row['id']}': row,
};

List<Map<String, dynamic>> _rows(Object? raw) => [
  if (raw is List)
    for (final row in raw)
      if (row is Map) Map<String, dynamic>.from(row),
];

num _number(Object? value) => value is num ? value : 0;

num _max(Object? a, Object? b) {
  final left = _number(a);
  final right = _number(b);
  return left >= right ? left : right;
}

/// `last_active || started_at || 0`, as the server's `_recency`.
num _recency(Map<String, dynamic> row) {
  final last = _number(row['last_active']);
  if (last != 0) return last;
  return _number(row['started_at']);
}

/// `projects.changed`: the projects database moved; read the tree again.
/// The payload carries nothing Console needs (`ChangeSignalPayload`).
bool isProjectsChangedEvent(TuiGatewayEvent event) =>
    event.type == 'projects.changed';

/// The connection's `projects.changed` signals, one `void` per push.
Stream<void> projectsChanges(Stream<TuiGatewayEvent> events) =>
    events.where(isProjectsChangedEvent).map((_) {});
