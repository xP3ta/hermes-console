// L14 · 3 (el propietario, 05-dic): las tarjetas de revisor de la hoja «Trabajando» se
// leían todas «Revisa». L5 puso el título del hilo y bajó el rol a la segunda
// línea, pero allí el rol se comió el modelo: a 390 dp, con el botón de parar,
// se leía «Claude Code · Revisa · O…». Ahora el rol va delante del título del
// hilo («Revisa · L2: cabeceras y marco») y la segunda línea es la del que
// programa: agente · modelo · esfuerzo, sin cortar el modelo.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_agent_rows.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_chat_band.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_texts.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/design_shots.dart' show loadDesignFonts;
import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';

Work _work(String id, String title, {String folder = '/srv/repos/console'}) =>
    Work(
  id: id,
  title: title,
  state: WorkState.reviewing,
  folder: folder,
  agents: [
    WorkAgent(
      agent: 'claude',
      role: WorkAgentRole.code,
      session: 'cas_code_$id',
      label: 'Claude Code',
      model: 'Opus 5.5',
    ),
    WorkAgent(
      agent: 'claude',
      role: WorkAgentRole.review,
      session: 'cas_review_$id',
      label: 'Claude Code',
      turn: 'running',
      model: 'Opus 5.5',
      effort: 'high',
    ),
  ],
);

/// Two threads in review, each with its reviewer at work (stop button on).
Map<String, dynamic> _thread(String id, String title, String code, String rv) =>
    runningRow((w) {
      w['id'] = id;
      w['title'] = title;
      w['state'] = 'reviewing';
      w['attention'] = null;
      w['needs_count'] = 0;
      w['subagents'] = <Object>[];
      w['current'] = null;
      w['agents'] = [
        {
          'session': code,
          'agent': 'claude',
          'label': 'Claude Code',
          'role': 'code',
          'state': 'stopped',
          'turn': 'idle',
          'model': 'Opus 5.5',
        },
        {
          'session': rv,
          'agent': 'claude',
          'label': 'Claude Code',
          'role': 'review',
          'state': 'running',
          'turn': 'running',
          'task': null,
          'model': 'Opus 5.5',
          'effort': 'high',
        },
      ];
    });

Future<void> _sheet(WidgetTester tester, double width) async {
  await loadDesignFonts();
  tester.view.physicalSize = Size(width, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final env = FakeWork();
  serve(env, [
    _thread('wrk_L5aaaaaaaaaaaaaaaaaaaa', 'L5: chats de hilos y Pi', 'cas_c5', 'cas_r5'),
    _thread('wrk_L2aaaaaaaaaaaaaaaaaaaa', 'L2: cabeceras y marco', 'cas_c2', 'cas_r2'),
  ]);
  final turns = ValueNotifier(0);
  addTearDown(turns.dispose);
  await tester.pumpWidget(
    workApp(
      Scaffold(
        body: Column(
          children: [
            const Spacer(),
            WorkChatBand(
              connection: env.connection,
              hub: env.hub,
              sessions: const {chatSession},
              session: chatSession,
              profile: 'atlas',
              finishedTurns: turns,
            ),
          ],
        ),
      ),
    ),
  );
  await settle(tester);
  await tester.tap(find.byKey(const ValueKey('work-agents-pill')));
  await settle(tester);
}

/// The texts of a card, as drawn: (text, cut by its ellipsis).
List<(String, bool)> _lines(WidgetTester tester, String session) => [
  for (final element in find
      .descendant(
        of: find.byKey(ValueKey('work-agents-info-$session')),
        matching: find.byType(RichText),
      )
      .evaluate())
    (
      (element.widget as RichText).text.toPlainText(),
      (element.renderObject! as RenderParagraph).didExceedMaxLines,
    ),
];

void main() {
  late WorkTexts t;

  setUpAll(() async {
    t = WorkTexts(await Strings.delegate.load(const Locale('es')));
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));

  List<WorkAgentEntry> entries(Work work) => workAgentEntries(
    work,
    t: t,
    nameOf: (agent) => agent,
    markOf: (agent) => '',
  );

  test('el título del revisor dice el rol y el hilo: «Revisa · <hilo>»', () {
    final titles = [
      for (final work in [
        _work('w1', 'L5: chats de hilos y Pi'),
        _work('w2', 'L2: cabeceras y marco'),
      ])
        entries(work).last.title,
    ];
    expect(titles, [
      'Revisa · L5: chats de hilos y Pi',
      'Revisa · L2: cabeceras y marco',
    ]);
    // Sin título de hilo, el proyecto; sin nada, solo el rol.
    expect(entries(_work('w3', '')).last.title, 'Revisa · console');
    expect(entries(_work('w4', '', folder: '')).last.title, 'Revisa');
    // Negativa: el que programa sigue llevando el título del hilo, sin rol.
    expect(entries(_work('w1', 'L5: chats de hilos y Pi')).first.title,
        'L5: chats de hilos y Pi');
  });

  test('la segunda línea del revisor es agente · modelo · esfuerzo, sin rol',
      () {
    final rows = entries(_work('w1', 'L5: chats de hilos y Pi'));
    expect(workAgentMeta(rows.last), 'Claude Code · Opus 5.5 · high');
    expect(workAgentMeta(rows.first), 'Claude Code · Opus 5.5');
  });

  testWidgets('390 dp con parar: título con el hilo y el modelo entero', (
    tester,
  ) async {
    await _sheet(tester, 390);
    for (final (session, thread) in [
      ('cas_r5', 'L5: chats de hilos y Pi'),
      ('cas_r2', 'L2: cabeceras y marco'),
    ]) {
      expect(
        find.byKey(ValueKey('work-agents-stop-$session')),
        findsOneWidget,
        reason: 'el revisor trabaja: lleva su botón de parar',
      );
      final lines = _lines(tester, session);
      final title = lines.first;
      expect(title.$1, startsWith('Revisa · '), reason: '$lines');
      expect(title.$1, contains(thread.substring(0, 2)), reason: '$lines');
      final meta = lines.firstWhere(
        (l) => l.$1.contains('Opus'),
        orElse: () => ('', true),
      );
      expect(meta.$1, contains('Opus 5.5'), reason: '$lines');
      expect(meta.$2, isFalse, reason: 'el modelo sale cortado: $lines');
    }
    expect(tester.takeException(), isNull);
    await endWork(tester);
  });

  testWidgets('630 dp: la segunda línea entera, con agente y esfuerzo', (
    tester,
  ) async {
    await _sheet(tester, 630);
    final lines = _lines(tester, 'cas_r5');
    final meta = lines.firstWhere((l) => l.$1.contains('Opus'));
    expect(meta.$1, startsWith('Claude Code · Opus 5.5 · high'));
    expect(meta.$2, isFalse, reason: '$lines');
    expect(tester.takeException(), isNull);
    await endWork(tester);
  });
}
