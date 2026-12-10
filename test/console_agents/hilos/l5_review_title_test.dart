// L5 · 4 (el propietario, 04-dic): en la hoja «Trabajando», las tarjetas de revisor se
// llamaban todas «Revisa» y no decían de qué hilo eran. El plugin no manda
// `task` a los revisores (tabla `works`, 8 de 8 sin él), así que la tarjeta
// lleva el título del hilo. L14 (el propietario, 05-dic): el rol va delante del título
// («Revisa · <hilo>») y no en la segunda línea, donde se comía el modelo a
// 390 dp (l14_review_card_test.dart).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_agent_rows.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_texts.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

Work _work(String id, String title) => Work(
  id: id,
  title: title,
  state: WorkState.reviewing,
  folder: '/srv/repos/console',
  agents: [
    WorkAgent(
      agent: 'claude',
      role: WorkAgentRole.code,
      session: 'cas_code_$id',
      label: 'Claude Code',
    ),
    WorkAgent(
      agent: 'claude',
      role: WorkAgentRole.review,
      session: 'cas_review_$id',
      label: 'Claude Code',
      turn: 'running',
    ),
  ],
);

void main() {
  late WorkTexts t;

  setUpAll(() async {
    t = WorkTexts(await Strings.delegate.load(const Locale('es')));
  });

  List<WorkAgentEntry> entries(Work work) => workAgentEntries(
    work,
    t: t,
    nameOf: (agent) => agent,
    markOf: (agent) => '',
  );

  test('el revisor sin tarea lleva el título del hilo, no «Revisa»', () {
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
    // Negativa: nunca dos tarjetas iguales «Revisa».
    expect(titles, isNot(contains('Revisa')));
  });

  test('el revisor dice «Revisa» en el título; el que programa, no', () {
    final rows = entries(_work('w1', 'L5: chats de hilos y Pi'));
    final code = rows.first;
    final review = rows.last;
    // Las dos tarjetas dicen el mismo hilo; el rol las separa.
    expect(code.title, 'L5: chats de hilos y Pi');
    expect(review.title, 'Revisa · ${code.title}');
    // La segunda línea ya no repite el rol: es la del que programa.
    expect(workAgentMeta(review), 'Claude Code');
    expect(workAgentMeta(code), 'Claude Code');
  });
}
