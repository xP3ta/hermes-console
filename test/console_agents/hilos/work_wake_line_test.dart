// The plugin's wake line in Bot Chat (PROTOCOL §10.12, §10.24): Hermes stores
// `[console-work] wrk_…: <state>[, needs:<kind>]` as the owner's message;
// the chat shows a notice of the thread in the app's words instead.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_wake_line.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/l10n/app_localizations_en.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';

import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';

final Strings _s = StringsEs();
const _id = 'wrk_7WuWPV7hdyFYxCmwbSbP6Q';

void main() {
  test('only the exact line is one', () {
    final done = WorkWakeLine.parse('[console-work] $_id: done')!;
    expect(done.work, _id);
    expect(done.state, 'done');
    expect(done.need, isNull);
    final asks = WorkWakeLine.parse(
      '[console-work] $_id: proposed, needs:proposal',
    )!;
    expect(asks.state, 'proposed');
    expect(asks.need, 'proposal');
    for (final other in [
      'hola',
      '[console-work] $_id: done y algo más',
      'Mira esto: [console-work] $_id: done',
      '[console-work] wrk_short: done',
      '[console-work] $_id: Done',
      '[console-work] $_id: done, needs:',
    ]) {
      expect(WorkWakeLine.parse(other), isNull, reason: other);
    }
  });

  test('in the app\'s words: the title when known, the state and the need', () {
    final done = WorkWakeLine.parse('[console-work] $_id: done')!;
    expect(workWakeText(_s, done, title: 'Login'), 'Hilo «Login»: Terminado');
    expect(workWakeText(_s, done), 'Un hilo: Terminado');
    final asks = WorkWakeLine.parse(
      '[console-work] $_id: running, needs:approval',
    )!;
    expect(
      workWakeText(_s, asks, title: 'Login'),
      'Hilo «Login»: Programando · Pide permiso',
    );
    // The need that is the state itself is said once.
    final proposed = WorkWakeLine.parse(
      '[console-work] $_id: proposed, needs:proposal',
    )!;
    // «Sin empezar» (F2): neutral, the app may not be the one to start it.
    expect(workWakeText(_s, proposed), 'Un hilo: Sin empezar');
  });

  test('a wake line stored while the bot answered leaves the bubble', () {
    final rows = [
      'Arregla el login',
      '[console-work] $_id: done',
      'y añade una prueba',
    ];
    final split = splitWorkWakeLines<String>(rows, (row) => row);
    expect(split.wakes.single.state, 'done');
    expect(split.rest, ['Arregla el login', 'y añade una prueba']);
    expect(split.wakeFirst, isFalse);
    final first = splitWorkWakeLines<String>([
      '[console-work] $_id: proposed, needs:proposal',
      'Vale, adelante',
    ], (row) => row);
    expect(first.wakeFirst, isTrue);
    expect(first.rest, ['Vale, adelante']);
    expect(splitWorkWakeLines<String>(['hola'], (row) => row).wakes, isEmpty);
  });

  testWidgets('the notice takes the title from the feed the app holds', (
    tester,
  ) async {
    final env = FakeWork();
    final work =
        FakeConsoleAgentsServer.resultOf('work.get')['work']
            as Map<String, dynamic>;
    env.client.answers['work.list'] = (_) => {
      'works': [work],
      'rev': work['rev'],
      'more': false,
    };
    await tester.pumpWidget(workApp(const SizedBox()));
    final feed = WorkFeed.acquire(env.connection, hub: env.hub);
    await settle(tester);
    final id = work['id'] as String;
    await tester.pumpWidget(
      workApp(
        Scaffold(
          body: WorkWakeNotice(
            wake: WorkWakeLine.parse('[console-work] $id: done')!,
            connection: env.connection,
            hub: env.hub,
          ),
        ),
      ),
    );
    await settle(tester);
    expect(find.text('Hilo «${work['title']}»: Terminado'), findsOneWidget);
    expect(find.textContaining('[console-work]'), findsNothing);
    feed.release();
    await endWork(tester);
  });

  test('defectos-h D1: parses plugin trailing fields and coalesced wakes', () {
    final Strings en = StringsEn();
    const wid = 'wrk_YOSzCLLt7WwXIkHw6ABMYQ';
    final running = WorkWakeLine.parse(
      '[console-work] $wid: running verdict=none round=1/2',
    );
    expect(running, isNotNull);
    expect(running!.work, wid);
    expect(running.state, 'running');
    expect(running.verdict, 'none');
    expect(running.round, '1/2');
    expect(workWakeText(_s, running), 'Un hilo: Programando · ronda 1/2');
    expect(workWakeText(en, running), 'A thread: Coding · round 1/2');
    expect(
      workWakeText(_s, running, title: 'Defectos'),
      'Hilo «Defectos»: Programando · ronda 1/2',
    );
    expect(workWakeText(_s, running), isNot(contains('[console-work]')));

    final doneDirty = WorkWakeLine.parse(
      '[console-work] $wid: done verdict=changes round=2/2 exhausted dirty=3 ahead=1',
    );
    expect(doneDirty, isNotNull);
    expect(doneDirty!.state, 'done');
    expect(doneDirty.verdict, 'changes');
    expect(doneDirty.round, '2/2');
    expect(doneDirty.exhausted, isTrue);
    expect(doneDirty.dirty, 3);
    expect(doneDirty.ahead, 1);
    expect(workWakeText(_s, doneDirty), 'Un hilo: Terminado · ronda 2/2');
    expect(workWakeText(en, doneDirty), 'A thread: Finished · round 2/2');

    final failed = WorkWakeLine.parse(
      '[console-work] $wid: failed verdict=none round=1/3 error=turn_timeout',
    );
    expect(failed, isNotNull);
    expect(failed!.state, 'failed');
    expect(failed.error, 'turn_timeout');
    expect(workWakeText(_s, failed), 'Un hilo: Falló · ronda 1/3');
    expect(workWakeText(en, failed), 'A thread: Failed · round 1/3');

    final stopped = WorkWakeLine.parse('[console-work] $wid: stopped');
    expect(workWakeText(_s, stopped!), 'Un hilo: Parado');
    expect(workWakeText(en, stopped), 'A thread: Stopped');

    final waiting = WorkWakeLine.parse('[console-work] $wid: waiting');
    expect(workWakeText(_s, waiting!), 'Un hilo: Te espera');
    expect(workWakeText(en, waiting), 'A thread: Waits for you');

    final needsState = WorkWakeLine.parse(
      '[console-work] $wid: needs, needs:approval',
    );
    expect(
      workWakeText(_s, needsState!),
      'Un hilo: Te espera · Pide permiso',
    );
    expect(
      workWakeText(en, needsState),
      'A thread: Waits for you · Asks permission',
    );

    final stalled = WorkWakeLine.parse(
      '[console-work] $wid: running stalled=12m role=code future_key=v1',
    );
    expect(stalled, isNotNull);
    expect(stalled!.state, 'running');
    expect(stalled.stalled, '12m');
    expect(stalled.role, 'code');
    expect(stalled.extras, {'future_key': 'v1'});

    // Coalesced wake lines in one stored user message (state.db 583617).
    final split = splitWorkWakeLines<String>([
      '[console-work] $wid: proposed, needs:proposal verdict=none round=1/3\n\n'
          '[console-work] $_id: proposed, needs:proposal verdict=none round=1/3',
    ], (row) => row);
    expect(split.wakes, hasLength(2));
    expect(split.rest, isEmpty);
  });
}
