// L14 · 1 (el propietario, 05-dic): un hilo dice dónde trabaja y con qué permisos en
// el sitio que ya existe, su hoja «Permisos» (⋯ del hilo): el modo es la
// opción marcada y, ahora, la carpeta (o su copia aparte) va en la hoja. Y
// los hilos siguen sin pedir permiso para abrirse.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_models.dart'
    show AgentPermissions;
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_actions.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_screen.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';

Work _work({WorkTreeRef? worktree}) => Work(
  id: runningWork,
  title: 'L14: permisos',
  state: WorkState.running,
  folder: '/home/demo/code/hermes-console',
  worktree: worktree,
  permissions: AgentPermissions.edits,
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> openSheet(WidgetTester tester, Work work) async {
    final env = FakeWork();
    serve(env, [runningRow()]);
    late BuildContext context;
    await tester.pumpWidget(
      workApp(
        Scaffold(
          body: Builder(
            builder: (c) {
              context = c;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
    final feed = WorkFeed.acquire(env.connection, hub: env.hub);
    unawaited(changeWorkPermissions(context, feed, work));
    await settle(tester);
  }

  testWidgets('la hoja «Permisos» del hilo dice dónde trabaja', (
    tester,
  ) async {
    await openSheet(tester, _work());
    final sheet = find.byKey(const ValueKey('work-permissions'));
    expect(sheet, findsOneWidget);
    expect(
      find.descendant(
        of: sheet,
        matching: find.textContaining('Trabaja en ~/code/hermes-console'),
      ),
      findsOneWidget,
    );
    // El modo sigue siendo la opción marcada, y el aviso de un hilo vivo.
    expect(
      find.descendant(
        of: sheet,
        matching: find.byKey(const ValueKey('work-permission-edits')),
      ),
      findsOneWidget,
    );
    final s = lookupStrings(const Locale('es'));
    expect(
      find.descendant(
        of: sheet,
        matching: find.textContaining(s.hilPermChangeNote),
      ),
      findsOneWidget,
    );
    await endWork(tester);
  });

  testWidgets('con copia aparte, dice la copia, no la carpeta original', (
    tester,
  ) async {
    await openSheet(
      tester,
      _work(
        worktree: const WorkTreeRef(
          path: '/home/demo/.hermes/worktrees/l14',
          branch: 'hilo/l14',
          repoRoot: '/home/demo/code/hermes-console',
        ),
      ),
    );
    expect(
      find.textContaining('Trabaja en …/worktrees/l14'),
      findsOneWidget,
    );
    expect(find.textContaining('Trabaja en ~/code/'), findsNothing);
    await endWork(tester);
  });

  testWidgets('un hilo con «Todo» se abre sin pedir nada', (tester) async {
    final env = FakeWork();
    serve(env, [runningRow((w) => w['permissions'] = 'full')]);
    await tester.pumpWidget(
      workApp(
        WorkScreen(
          connection: env.connection,
          workId: runningWork,
          hub: env.hub,
        ),
      ),
    );
    await settle(tester);
    final s = lookupStrings(const Locale('es'));
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text(s.hilFullTitle), findsNothing);
    expect(find.byKey(const ValueKey('work-permissions')), findsNothing);
    expect(tester.takeException(), isNull);
    await endWork(tester);
  });
}
