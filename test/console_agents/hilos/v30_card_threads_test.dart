// v30 (owner, 30 nov), v34 («Una sola línea "N hilos"», 03.png): what a
// chat's card in Conversations says of its threads, one state at a time,
// from the data the server gives today.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_agent_rows.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_agents_sheet.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_card_threads.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_texts.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import '../support/fake_console_agents_server.dart';

void main() {
  late Strings s;

  setUpAll(() async {
    s = await Strings.delegate.load(const Locale('es'));
  });

  /// A thread of chat `fb4d759a` (the fixture is a running one).
  Work work(
    String id, {
    String state = 'running',
    String? title,
    String? need,
    Map<String, dynamic>? changes,
    String agent = 'claude',
    double? createdAt,
  }) {
    final json =
        FakeConsoleAgentsServer.resultOf('work.get')['work']
            as Map<String, dynamic>;
    json['id'] = 'wrk_${id.padRight(22, 'A')}';
    json['state'] = state;
    json['title'] = title ?? 'Hilo $id';
    json['attention'] = need == null ? null : {'kind': need};
    if (changes != null) json['changes'] = changes;
    if (createdAt != null) json['created_at'] = createdAt;
    for (final row in json['agents'] as List) {
      if ((row as Map)['role'] == 'code') row['agent'] = agent;
    }
    return Work.fromJson(json)!;
  }

  const clean = {
    'files': 0,
    'additions': 0,
    'deletions': 0,
    'dirty': 0,
    'ahead': 0,
  };

  test('a chat without threads has no summary: its card stays as it was', () {
    expect(workCardSummary(const []), isNull);
  });

  test('one working', () {
    final summary = workCardSummary([work('a')])!;
    expect(summary.state, WorkCardState.working);
    expect(summary.tone, WorkTone.live);
    expect(workCardCount(s, summary), '1 hilo · trabajando');
  });

  test('working: the time of the longest one at work (v34, T3 real-04)', () {
    final a = work('a');
    final first = a.stages
        .map((stage) => stage.startedAt)
        .whereType<double>()
        .reduce((x, y) => x < y ? x : y);
    final now = DateTime.fromMillisecondsSinceEpoch(
      ((first + 180) * 1000).round(),
    );
    final summary = workCardSummary([
      a,
      work('b', state: 'done', changes: clean),
    ])!;
    expect(workCardWorkingSeconds(summary, now), 180);
    expect(workCardCount(s, summary, now: now), '2 hilos · trabajando 3 min');
  });

  test('several, one working and the rest finished', () {
    final summary = workCardSummary([
      work('a'),
      work('b', state: 'done', changes: clean),
      work('c', state: 'done', changes: clean, agent: 'codex'),
    ])!;
    expect(summary.state, WorkCardState.working);
    expect(workCardCount(s, summary), '3 hilos · trabajando');
    expect(summary.agents.map((a) => a.agent), ['claude', 'codex']);
  });

  test('every one finished', () {
    final summary = workCardSummary([
      work('a', state: 'done', changes: clean),
      work('b', state: 'done', changes: clean),
    ])!;
    expect(summary.state, WorkCardState.done);
    expect(summary.tone, WorkTone.plain);
    // v34: all ended, the count alone.
    expect(workCardCount(s, summary), '2 hilos');
  });

  test('stopped or undone threads are not «terminados»', () {
    final stopped = workCardSummary([
      work('a', state: 'stopped', changes: clean),
      work('b', state: 'undone', changes: clean),
    ])!;
    expect(stopped.state, WorkCardState.stopped);
    expect(stopped.tone, WorkTone.plain);
    expect(workCardCount(s, stopped), '2 hilos · 2 parados');
    // With finished ones, the stopped are told apart.
    final mixed = workCardSummary([
      work('a', state: 'done', changes: clean),
      work('b', state: 'stopped', changes: clean),
    ])!;
    expect(mixed.state, WorkCardState.stopped);
    expect(workCardCount(s, mixed), '2 hilos · 1 parado');
  });

  test('with an error', () {
    final summary = workCardSummary([work('a', state: 'failed')])!;
    expect(summary.state, WorkCardState.failed);
    expect(summary.tone, WorkTone.error);
    expect(workCardCount(s, summary), '1 hilo · falló');
  });

  test('an approval waits: it goes first, over one working', () {
    final summary = workCardSummary([work('a'), work('b', need: 'approval')])!;
    expect(summary.state, WorkCardState.approval);
    expect(summary.tone, WorkTone.attention);
    expect(workCardCount(s, summary), '2 hilos · pide aprobación');
  });

  test('another need is told as such, not as an approval', () {
    final summary = workCardSummary([work('a', need: 'signed_out')])!;
    expect(summary.state, WorkCardState.needsYou);
    expect(workCardCount(s, summary), '1 hilo · te necesita');
  });

  test('done with changes not saved', () {
    final summary = workCardSummary([work('a', state: 'done')])!;
    expect(summary.state, WorkCardState.unsaved);
    expect(workCardCount(s, summary), '1 hilo · sin guardar');
  });

  test('an older attempt a newer one replaced is not counted', () {
    final older = work(
      'a',
      state: 'failed',
      title: 'Igual',
      createdAt: 1795800000,
    );
    final newer = work(
      'b',
      state: 'done',
      title: 'Igual',
      changes: clean,
      createdAt: 1795800500,
    );
    final summary = workCardSummary([newer, older])!;
    expect(summary.works.map((w) => w.id), [newer.id]);
    expect(summary.state, WorkCardState.done);
  });

  test('how long a thread ran', () {
    final now = DateTime.fromMillisecondsSinceEpoch(1795800200 * 1000);
    final ended = work('a', state: 'done', changes: clean);
    expect(workCardSeconds(ended, now: now), isNotNull);
    final running = work('c');
    final first = running.stages
        .map((stage) => stage.startedAt)
        .whereType<double>()
        .reduce((a, b) => a < b ? a : b);
    expect(workCardSeconds(running, now: now), 1795800200 - first.round());
  });

  test('an ended thread lasts until its last stage, whatever comes after', () {
    final now = DateTime.fromMillisecondsSinceEpoch(1795900000 * 1000);
    Map<String, dynamic> row({
      double updatedAt = 1795800123,
      bool archived = false,
      String title = 'Hilo',
    }) {
      final json =
          FakeConsoleAgentsServer.resultOf('work.get')['work']
              as Map<String, dynamic>;
      json['state'] = 'stopped';
      json['title'] = title;
      json['archived'] = archived;
      json['updated_at'] = updatedAt;
      // Stopped mid-stage: no stage says when it ended.
      for (final stage in json['stages'] as List) {
        (stage as Map)['ended_at'] = null;
      }
      return json;
    }

    final stages = Work.fromJson(row())!.stages;
    final first = stages
        .map((stage) => stage.startedAt)
        .whereType<double>()
        .reduce((a, b) => a < b ? a : b);
    final last = stages
        .map((stage) => stage.startedAt)
        .whereType<double>()
        .reduce((a, b) => a > b ? a : b);
    final ran = workCardSeconds(Work.fromJson(row())!, now: now);
    expect(ran, (last - first).round());
    // Archived or renamed days later: the same time.
    final later = Work.fromJson(
      row(updatedAt: 1795899000, archived: true, title: 'Otro nombre'),
    )!;
    expect(workCardSeconds(later, now: now), ran);
  });

  test('an ended thread with a single stage event tells no time', () {
    final json =
        FakeConsoleAgentsServer.resultOf('work.get')['work']
            as Map<String, dynamic>;
    json['state'] = 'stopped';
    json['stages'] = [
      {
        'kind': 'code',
        'by': {'kind': 'agent', 'id': 'x'},
        'state': 'stopped',
        'started_at': 1795800000.0,
      },
    ];
    final now = DateTime.fromMillisecondsSinceEpoch(1795900000 * 1000);
    expect(workCardSeconds(Work.fromJson(json)!, now: now), isNull);
  });

  test('three threads with nested helpers: the card counts what the chat '
      'body counts, its team agents (workAgentCount), never «n/N»', () {
    // The fixture's thread: Claude codes, Codex reviews, and a Codex helper
    // hangs from Claude, with three subagents more.
    final works = [work('a'), work('b'), work('c', agent: 'codex')];
    final t = WorkTexts(s);
    for (final w in works) {
      expect(w.agents.where((a) => a.isHelper), isNotEmpty);
      expect(w.subagents, isNotEmpty);
      final count = workAgentCount(
        workAgentEntries(w, t: t, nameOf: (a) => a, markOf: (_) => ''),
      );
      // A helper adds nothing to the body's one count: the team only.
      expect(count.total, w.team.length);
    }
    final summary = workCardSummary(works)!;
    // The card stacks the team's agents once each, no helper.
    expect(summary.agents.every((a) => !a.isHelper), isTrue);
    expect(
      summary.agents.map((a) => a.agent).toSet(),
      {for (final w in works) ...w.team.map((a) => a.agent)},
    );
    final text = workCardCount(s, summary);
    expect(text, '3 hilos · trabajando');
    expect(text, isNot(contains('/')));
  });
}
