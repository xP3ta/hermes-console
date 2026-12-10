// Proyectos v57 (aprobada el 03-dic): los proyectos del perfil activo, cada
// carpeta UNA fila (nombre, último chat en gris, punto verde si trabaja, nº
// de chats) y, dentro, sus chats uno por fila con el formato de
// Conversaciones. Fuera el selector «Todos los bots / Bot activo», la nota
// «Los cambios del proyecto se guardan en el bot activo» y la fila
// «Agentes del servidor».
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/screens/projects_center_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/projects_all_profiles.dart';
import 'package:hermes_android/core/services/global_activity_aggregate.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/utils/byte_bounded_lru_cache.dart';
import 'package:hermes_android/core/widgets/profile_face.dart';
import 'package:hermes_android/core/widgets/projects/project_folder_widgets.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:hermes_android/core/widgets/projects/projects_all_bots.dart';

import 'support/pj1215_fake_projects_gateway.dart';
import 'support/proj150_all_bots_support.dart';

const _agentsSlot = ValueKey('v57-server-agents-slot');

class _Harness {
  final List<ProjectChatRequest> launched = [];
  late Proj150Source source;
}

/// Hasta la 14067, con dos bots y un Hermes con la lectura de todos, la
/// pantalla abría en «Todos los bots» con el selector, la nota y la fila de
/// agentes.
Future<_Harness> _pump(
  WidgetTester tester, {
  GlobalActivityAggregate? activity,
  Proj150Source? source,
  Map<String, Object> prefs = const {},
}) async {
  PrivateRenderCaches.clearAll();
  SharedPreferences.setMockInitialValues(prefs);
  final manager = await ConnectionManager.create(
    await SharedPreferences.getInstance(),
  );
  final harness = _Harness()..source = source ?? Proj150Source();
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('es'),
      localizationsDelegates: Strings.localizationsDelegates,
      supportedLocales: Strings.supportedLocales,
      theme: AppTheme.fromId('dark'),
      home: ProjectsCenterScreen(
        connection: SavedConnection(
          id: 'v57',
          label: 'Hermes QA',
          host: '127.0.0.1',
          port: 8642,
          apiKey: 'k',
        ),
        connectionManager: manager,
        gateway: Pj1215FakeProjectsGateway.sample(),
        allBotsSource: harness.source.source,
        serverAgentsSection: const SizedBox(key: _agentsSlot, height: 48),
        activityOverride: activity,
        chatLauncher: (_, request) => harness.launched.add(request),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return harness;
}

/// A turn of [sessionId] starts under the default profile of `v57`.
void _start(GlobalActivityAggregate activity, String sessionId) =>
    activity.observeEvent(
      scope: GlobalActivityScope(
        connectionId: 'v57',
        profile: 'default',
        durableSessionId: sessionId,
        runtimeSessionId: 'rt-$sessionId',
        replayEpoch: 'e1',
      ),
      event: TuiGatewayEvent(
        type: 'message.start',
        sessionId: 'rt-$sessionId',
        payload: const {},
      ),
    );

const _dot = ValueKey('proj-working-dot');

Finder _inRow(String projectId, Finder matching) => find.descendant(
  of: find.byKey(ValueKey('pj1215-card-$projectId')),
  matching: matching,
);

void main() {
  testWidgets('sin selector de bots, sin nota de guardado y sin «Agentes '
      'del servidor»: los proyectos del perfil activo', (tester) async {
    final source = (await _pump(tester)).source;

    expect(find.text('Todos los bots'), findsNothing);
    expect(find.text('Bot activo'), findsNothing);
    expect(find.byKey(const ValueKey('proj-scope-all')), findsNothing);
    expect(
      find.text('Los cambios del proyecto se guardan en el bot activo'),
      findsNothing,
    );
    expect(find.byKey(_agentsSlot), findsNothing);
    // Los del bot activo (el árbol de `projects.tree`), no el de todos.
    expect(find.text('Hermes Console'), findsOneWidget);
    expect(find.text('Compartido'), findsNothing);
    expect(source.readLimits, isEmpty);
    expect(source.changes.hasListener, isFalse);
  });

  testWidgets('cada carpeta es una fila: nombre, último chat en gris y nº de '
      'chats', (tester) async {
    await _pump(tester);

    // Las cuatro carpetas del perfil, una fila cada una; ningún chat suelto.
    for (final id in [
      'p_console',
      'p_notes',
      '/srv/work/homelab',
      '__no_project__',
    ]) {
      expect(find.byKey(ValueKey('pj1215-card-$id')), findsOneWidget);
    }
    expect(
      find.byWidgetPredicate(
        (w) => '${w.key}'.contains("'pb1215-chat-"),
      ),
      findsNothing,
    );
    // Nombre, el último chat · cuándo, y el número a la derecha.
    expect(_inRow('p_console', find.text('Hermes Console')), findsOneWidget);
    expect(
      _inRow('p_console', find.text('Rediseñar Proyectos · hace 20 min')),
      findsOneWidget,
    );
    expect(_inRow('p_console', find.text('7')), findsOneWidget);
    expect(_inRow('p_notes', find.text('2')), findsOneWidget);
    expect(_inRow('__no_project__', find.text('4')), findsOneWidget);
    // Sin chevron: es una tarjeta como las de Conversaciones.
    expect(
      _inRow('p_console', find.byIcon(HIcons.chevron_right_rounded)),
      findsNothing,
    );
  });

  testWidgets('al tocar la carpeta, sus chats uno por fila con el formato de '
      'Conversaciones', (tester) async {
    await _pump(tester);
    await tester.tap(find.byKey(const ValueKey('pj1215-card-p_console')));
    await tester.pumpAndSettle();

    final rows = find.byWidgetPredicate(
      (w) => '${w.key}'.contains("'pb1215-chat-"),
    );
    expect(rows, findsWidgets);
    // Tarjetas separadas por aire, sin cara de bot ni filete entre filas.
    expect(
      find.descendant(of: rows.first, matching: find.byType(ProfileFace)),
      findsNothing,
    );
    expect(find.byType(ProjectRowDivider), findsNothing);
    // La hora, gris y sin negrita, como la de Conversaciones (w500).
    final when = tester.widget<Text>(
      find.descendant(
        of: find.byKey(const ValueKey('pb1215-chat-main-0')),
        matching: find.textContaining('hace '),
      ),
    );
    expect(when.style?.fontWeight, FontWeight.w500);
  });

  testWidgets('punto verde: en la carpeta y en el chat que trabajan, en vivo', (
    tester,
  ) async {
    final activity = GlobalActivityAggregate.inMemory();
    addTearDown(activity.dispose);
    await _pump(tester, activity: activity);
    expect(find.byKey(_dot), findsNothing);

    // «Rediseñar Proyectos» (s1) es uno de los chats de Hermes Console.
    _start(activity, 's1');
    await tester.pump();
    expect(_inRow('p_console', find.byKey(_dot)), findsOneWidget);
    expect(find.byKey(_dot), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('pj1215-card-p_console')));
    await tester.pumpAndSettle();
    expect(find.byKey(_dot), findsNothing);
    _start(activity, 'main-0');
    await tester.pump();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('pb1215-chat-main-0')),
        matching: find.byKey(_dot),
      ),
      findsOneWidget,
    );
    expect(find.byKey(_dot), findsOneWidget);
  });

  // Lo que 1.4.4 hacía con un solo bot o un Hermes antiguo (41563d71) es
  // ahora lo único: el árbol del bot activo, sin aviso y sin seguir
  // `projects.changed`.
  group('como 1.4.4', () {
    testWidgets('un Hermes sin la lectura de todos abre igual, sin aviso', (
      tester,
    ) async {
      final source = Proj150Source()
        ..onRead = (_) async => throw const ProjectsAllProfilesUnsupported();
      await _pump(tester, source: source);

      expect(find.text('Hermes Console'), findsOneWidget);
      expect(find.byKey(const ValueKey('proj-all-unsupported')), findsNothing);
      expect(source.readLimits, isEmpty);
    });

    testWidgets('con un solo bot nada escucha los cambios de todos', (
      tester,
    ) async {
      final source = Proj150Source()..bots = const [ProjectBot('alice')];
      await _pump(tester, source: source);

      expect(find.text('Hermes Console'), findsOneWidget);
      expect(source.changes.hasListener, isFalse);
    });

    testWidgets('un «Todos» guardado por la 1.5.0 ya no cambia la lista', (
      tester,
    ) async {
      final harness = await _pump(
        tester,
        prefs: {
          'proj150.scope.v57': 'all',
          // Lo que se ocultó en «Todos» era de esa vista, no del bot.
          'pj1215.hiddenAutoProjects.v57.profile.*': ['p_console'],
        },
      );

      expect(find.text('Hermes Console'), findsOneWidget);
      expect(find.text('Compartido'), findsNothing);
      expect(find.byKey(const ValueKey('proj-all-unsupported')), findsNothing);
      expect(harness.source.readLimits, isEmpty);
    });

    testWidgets('un chat de la carpeta se abre con el bot activo', (
      tester,
    ) async {
      final harness = await _pump(tester);
      await tester.tap(find.byKey(const ValueKey('pj1215-card-p_console')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('pb1215-chat-main-0')));
      await tester.pumpAndSettle();

      final request = harness.launched.single;
      expect(request.existing?.id, 'main-0');
      expect(request.profile, 'default');
    });
  });
}
