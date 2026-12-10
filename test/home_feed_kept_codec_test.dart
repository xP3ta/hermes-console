// Lo que Inicio, Tareas programadas y Kanban guardan en el teléfono para
// abrir al instante (el propietario, 8 dic: «abrir todo al toque») es solo lo que
// pintan sus filas y tarjetas: nunca el prompt entero, el script, el
// destino de entrega, un error, el cuerpo de una tarea ni su resultado; con
// tope de filas y de bytes.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/home/home_feed_cache.dart';
import 'package:hermes_android/core/models/cron_job.dart';
import 'package:hermes_android/core/models/kanban.dart';

void main() {
  test('cron: lo guardado es lo que pinta una fila, con tope de filas y '
      'bytes', () {
    // The row paints one line: what follows is never kept.
    final secret = 'Use the token ${'y' * 400} sk-live-${'x' * 40}';
    final jobs = [
      for (var i = 0; i < 20; i++)
        CronJob.fromJson({
          'id': 'job-$i',
          'name': '[bot:atlas] Resumen diario $i',
          'schedule': {'kind': 'cron', 'expr': '0 9 * * *'},
          'schedule_display': 'Every day at 09:00',
          'prompt': secret,
          'script': 'curl -H "Authorization: Bearer abc" https://x',
          'deliver': 'telegram:123456789',
          'model': 'gpt-5',
          'provider': 'openai',
          'last_error': 'Traceback /home/user/.hermes/secret',
          'last_status': 'ok',
          'last_run_at': '2026-12-08T09:00:00Z',
          'next_run_at': '2026-12-09T09:00:00Z',
          'profile': 'atlas',
          'enabled': true,
          'state': 'scheduled',
          'latest_execution': {
            'id': 'e1',
            'status': 'completed',
            'error': 'private error',
          },
        }),
    ];
    final encoded = jsonEncode(HomeFeedCache.keptCron.encode(jobs));
    for (final private in [
      'sk-live',
      'y' * 200,
      'Bearer',
      'telegram',
      'Traceback',
      'private error',
      'gpt-5',
    ]) {
      expect(encoded, isNot(contains(private)));
    }
    final back = HomeFeedCache.keptCron.decode(jsonDecode(encoded))!;
    expect(back, hasLength(20));
    expect(back.first.title, 'Resumen diario 0');
    expect(back.first.ownerBot, 'atlas');
    expect(back.first.targetProfile, 'atlas');
    expect(back.first.scheduleExpression, '0 9 * * *');
    expect(back.first.state, CronJobState.scheduled);
    expect(back.first.nextRunAt, '2026-12-09T09:00:00Z');
    expect(back.first.preview, startsWith('Use the token'));
    final bytes = utf8.encode(encoded).length;
    expect(bytes, lessThan(HomeFeedCache.keptMaxBytes));
    debugPrint('[kept] home_cron 20 jobs: $bytes bytes');

    final many = [for (var i = 0; i < 500; i++) jobs.first];
    final capped = HomeFeedCache.keptCron.encode(many)! as List;
    expect(capped.length, lessThanOrEqualTo(HomeFeedCache.keptCronRows));
    expect(capped, isNotEmpty);
    final cappedBytes = utf8.encode(jsonEncode(capped)).length;
    expect(cappedBytes, lessThanOrEqualTo(HomeFeedCache.keptRowsBytes));
    debugPrint('[kept] home_cron 500 jobs capped: $cappedBytes bytes');

    // Long rows are cut by bytes instead of dropping the whole list.
    final wide = [
      for (var i = 0; i < 100; i++)
        CronJob.fromJson({
          'id': 'wide-$i',
          'name': 'n' * 400,
          'schedule': {'kind': 'cron', 'expr': 'e' * 400},
          'schedule_display': 'd' * 400,
          'prompt': 'p' * 400,
        }),
    ];
    final wideBytes = utf8
        .encode(jsonEncode(HomeFeedCache.keptCron.encode(wide)))
        .length;
    expect(wideBytes, lessThanOrEqualTo(HomeFeedCache.keptRowsBytes));
    expect(HomeFeedCache.keptCron.encode(wide)! as List, isNotEmpty);
  });

  test('kanban: lo guardado es lo que pinta una tarjeta, abiertas primero, '
      'con tope de tarjetas y bytes', () {
    Map<String, Object?> task(int i, String status) => {
      'id': 't$i',
      'title': 'Tarea $i',
      'body': 'cuerpo privado $i',
      'status': status,
      'priority': 3,
      'assignee': i.isEven ? 'astra' : null,
      'block_reason': status == 'blocked' ? 'motivo privado' : null,
      'latest_summary': 'resumen privado',
      'result': 'resultado privado',
      'idempotency_key': 'idem-key',
      'worker_pid': 4242,
      'comment_count': 2,
      'progress': {'done': 1, 'total': 3},
      'created_at': 1790000000,
    };
    KanbanBoard board(int open, int done) => KanbanBoard.fromJson({
      'latest_event_id': 77,
      'columns': [
        {
          'name': 'done',
          'tasks': [for (var i = 0; i < done; i++) task(1000 + i, 'done')],
        },
        {
          'name': 'todo',
          'tasks': [
            for (var i = 0; i < open; i++)
              task(i, i % 5 == 0 ? 'blocked' : 'todo'),
          ],
        },
      ],
    }, boardId: 'ops');
    final encoded = jsonEncode(HomeFeedCache.keptTasks.encode(board(30, 10)));
    for (final private in [
      'cuerpo privado',
      'motivo privado',
      'resumen privado',
      'resultado privado',
      'idem-key',
      '4242',
    ]) {
      expect(encoded, isNot(contains(private)));
    }
    final back = HomeFeedCache.keptTasks.decode(jsonDecode(encoded))!;
    expect(back.boardId, 'ops');
    expect(back.latestEventId, 77);
    expect(back.taskCount, 40);
    final first = back.columns[1].tasks.first;
    expect(first.title, 'Tarea 0');
    expect(first.status, 'blocked');
    expect(first.priority, 'high');
    expect(first.assignee, 'astra');
    expect(first.commentCount, 2);
    expect(first.progressTotal, 3);
    final bytes = utf8.encode(encoded).length;
    expect(bytes, lessThan(HomeFeedCache.keptMaxBytes));
    debugPrint('[kept] home_kanban 40 tasks: $bytes bytes');

    // Over the cap the open cards are kept before the done ones.
    final big = HomeFeedCache.keptTasks.decode(
      jsonDecode(jsonEncode(HomeFeedCache.keptTasks.encode(board(100, 400)))),
    )!;
    expect(big.taskCount, lessThanOrEqualTo(HomeFeedCache.keptTaskRows));
    expect(big.columns[1].tasks, hasLength(100));
    expect(big.columns[0].tasks, isNotEmpty);
    final bigBytes = utf8
        .encode(jsonEncode(HomeFeedCache.keptTasks.encode(board(100, 400))))
        .length;
    expect(bigBytes, lessThan(HomeFeedCache.keptMaxBytes));
    debugPrint('[kept] home_kanban 500 tasks capped: $bigBytes bytes');
  });
}
