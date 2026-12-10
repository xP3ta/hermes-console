import 'dart:convert';

import '../models/cron_job.dart';
import '../models/kanban.dart';
import '../models/session.dart';
import '../services/screen_snapshots.dart';
import '../utils/plain_preview.dart';

/// The last cron list and Kanban board Home read, per connection and
/// profile, in memory only (like the Bots snapshot cache).
///
/// Home paints them at once when it is built again (a profile switched
/// back, the screen recreated) and refreshes behind; a failed refresh
/// keeps them.
///
/// The phone keeps a copy of what is painted ([keptCron], [keptTasks],
/// sealed by [ScreenSnapshots]) so the first opening after a relaunch
/// paints too (el propietario, 8 dic: «abrir todo al toque»). That copy never fills
/// this memory cache: only a read of this process does.
final class HomeFeedCache {
  HomeFeedCache({this.capacity = 6});

  static final shared = HomeFeedCache();

  final int capacity;
  final Map<String, List<CronJob>> _cron = {};
  final Map<String, KanbanBoard> _tasks = {};

  static String scopeOf(String connectionId, String profile) =>
      '$connectionId\u0000$profile';

  List<CronJob>? cron(String scope) => _cron[scope];
  KanbanBoard? tasks(String scope) => _tasks[scope];

  void putCron(String scope, List<CronJob> jobs) => _put(_cron, scope, jobs);
  void putTasks(String scope, KanbanBoard board) => _put(_tasks, scope, board);

  void _put<T>(Map<String, T> entries, String scope, T value) {
    entries.remove(scope);
    entries[scope] = value;
    while (entries.length > capacity) {
      entries.remove(entries.keys.first);
    }
  }

  void clear() {
    _cron.clear();
    _tasks.clear();
  }

  /// One profile's cron list as kept on the phone (Home's «Cron» and
  /// Tareas programadas): only what their rows paint.
  static const keptCron = ScreenSnapshotKind<List<CronJob>>(
    'home_cron',
    encode: _encodeCron,
    decode: _decodeCron,
    maxBytes: keptMaxBytes,
  );

  /// One profile's watched Kanban board as kept on the phone (Home's
  /// «Tareas» and Kanban); its [ScreenSnapshots] scope is [keptTasksScope].
  static const keptTasks = ScreenSnapshotKind<KanbanBoard>(
    'home_kanban',
    encode: _encodeBoard,
    decode: _decodeBoard,
    maxBytes: keptMaxBytes,
  );

  /// The kept board belongs to the watched board it was read from.
  static String keptTasksScope(String? watchedBoard) => watchedBoard ?? '';

  /// Rows kept at most: the first ones the screens paint.
  static const keptCronRows = 100;
  static const keptTaskRows = 160;
  static const keptMaxBytes = 64 * 1024;

  /// The rows together stay under this, so a long list is kept cut rather
  /// than dropped whole by [keptMaxBytes].
  static const keptRowsBytes = 48 * 1024;
}

/// The leading rows of [rows] within [HomeFeedCache.keptRowsBytes].
List<Map<String, Object?>> _withinBytes(Iterable<Map<String, Object?>> rows) {
  final kept = <Map<String, Object?>>[];
  var bytes = 0;
  for (final row in rows) {
    bytes += utf8.encode(jsonEncode(row)).length + 1;
    if (bytes > HomeFeedCache.keptRowsBytes) break;
    kept.add(row);
  }
  return kept;
}

String _clip(String value, int max) {
  final runes = value.runes;
  if (runes.length <= max) return value;
  return '${String.fromCharCodes(runes.take(max - 1))}…';
}

Object? _time(Object? raw) => raw is num || raw is String ? raw : null;

Map<String, Object?>? _execution(CronJobExecution? execution) =>
    execution == null ? null : {'id': execution.id, 'status': execution.status};

/// Title, owner, schedule, state and the one-line preview a row paints;
/// never the full prompt or script, the delivery target nor an error text.
Object? _encodeCron(List<CronJob> jobs) => _withinBytes([
  for (final job in jobs.take(HomeFeedCache.keptCronRows))
    <String, Object?>{
      'id': job.id,
      'name': _clip(job.name, 200),
      'prompt': plainPreview(
        Session.stripCronPreamble(job.preview),
        maxChars: 160,
      ),
      'profile': job.profile,
      'source_profile': job.sourceProfile,
      'schedule': {'expr': _clip(job.scheduleExpression, 120)},
      'schedule_display': _clip(job.scheduleDisplay, 120),
      'enabled': job.enabled,
      'state': job.state.name,
      'last_status': _clip(job.lastStatus, 40),
      'last_run_at': _time(job.lastRunAt),
      'next_run_at': _time(job.nextRunAt),
      'no_agent': job.noAgent,
      'latest_execution': _execution(job.latestExecution),
      'live_execution': _execution(job.liveExecution),
    },
]);

List<CronJob>? _decodeCron(Object? json) {
  if (json is! List) return null;
  return [
    for (final row in json)
      if (row is Map<String, dynamic>)
        CronJob.fromJson(row)
            .withSourceProfile(row['source_profile'] as String?),
  ];
}

int? _int(Object? value) => value is num ? value.toInt() : null;
String? _text(Object? value) => value is String ? value : null;

/// Columns and the cards they paint (title, status, assignee, priority,
/// counts, times, model); never a body, summary, result nor block reason.
/// Open columns first when the board has more than [keptTaskRows] cards.
Object? _encodeBoard(KanbanBoard board) {
  Map<String, Object?> task(KanbanTask t) => {
    'id': t.id,
    'title': _clip(t.title, 200),
    'status': t.status,
    'priority': t.priority,
    'assignee': t.assignee,
    'parent': t.parent,
    'created_at': t.createdAt,
    'started_at': t.startedAt,
    'completed_at': t.completedAt,
    'comment_count': t.commentCount,
    'progress_done': t.progressDone,
    'progress_total': t.progressTotal,
    'last_heartbeat_at': t.lastHeartbeatAt,
    'model_override': t.modelOverride,
    'provider_override': t.providerOverride,
    'reasoning_effort': t.reasoningEffort,
  };
  // How many leading cards of each column fit: open columns first.
  var rows = HomeFeedCache.keptTaskRows;
  var bytes = 0;
  final kept = <KanbanColumn, int>{};
  for (final done in [false, true]) {
    for (final column in board.columns) {
      final closed = column.name == 'done' || column.name == 'archived';
      if (closed != done) continue;
      var take = 0;
      for (final t in column.tasks) {
        if (rows == 0) break;
        bytes += utf8.encode(jsonEncode(task(t))).length + 1;
        if (bytes > HomeFeedCache.keptRowsBytes) {
          rows = 0;
          break;
        }
        take++;
        rows--;
      }
      kept[column] = take;
    }
  }
  return {
    'board': board.boardId,
    'latest_event_id': board.latestEventId,
    'columns': [
      for (final column in board.columns)
        {
          'name': column.name,
          'tasks': [
            for (final t in column.tasks.take(kept[column] ?? 0)) task(t),
          ],
        },
    ],
  };
}

KanbanBoard? _decodeBoard(Object? json) {
  if (json is! Map<String, dynamic>) return null;
  final columns = json['columns'];
  if (columns is! List) return null;
  KanbanTask task(Map<String, dynamic> t) => KanbanTask(
    id: _text(t['id']) ?? '',
    title: _text(t['title']) ?? '',
    body: '',
    status: _text(t['status']) ?? 'todo',
    priority: _text(t['priority']),
    assignee: _text(t['assignee']),
    parent: _text(t['parent']),
    createdAt: _int(t['created_at']),
    startedAt: _int(t['started_at']),
    completedAt: _int(t['completed_at']),
    commentCount: _int(t['comment_count']) ?? 0,
    progressDone: _int(t['progress_done']) ?? 0,
    progressTotal: _int(t['progress_total']) ?? 0,
    lastHeartbeatAt: _int(t['last_heartbeat_at']),
    modelOverride: _text(t['model_override']),
    providerOverride: _text(t['provider_override']),
    reasoningEffort: _text(t['reasoning_effort']),
  );
  return KanbanBoard(
    boardId: _text(json['board']),
    latestEventId: _int(json['latest_event_id']) ?? 0,
    columns: [
      for (final column in columns)
        if (column is Map<String, dynamic> && column['tasks'] is List)
          KanbanColumn(
            name: _text(column['name']) ?? '',
            tasks: [
              for (final t in column['tasks'] as List)
                if (t is Map<String, dynamic>) task(t),
            ],
          ),
    ],
  );
}
