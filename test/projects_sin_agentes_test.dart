// Proyectos tal como la app lo abre (cajón, dock, perfil): el montaje real
// `projectsCenterWithAgents`. La v57 aprobada el 03-dic quitó «Agentes del
// servidor» de Proyectos; en la carpeta `estudio-chatgpt` del Fold del propietario
// seguía saliendo la sección de agentes de la carpeta (cabecera «Agentes del
// servidor», un «+» y una fila por sesión de agente: dos filas idénticas,
// la de código y la de revisión del mismo trabajo). Los agentes son para los
// hilos, no una fila de Proyectos.
//
// Y dos chats de la misma carpeta con el mismo título son dos chats: ninguno
// se esconde, pero tampoco se leen igual.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/own_address.dart';
import 'package:hermes_android/core/console_agents/ui/console_agents_entry.dart';
import 'package:hermes_android/core/models/desktop_control_center.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/utils/byte_bounded_lru_cache.dart';
import 'package:hermes_android/core/widgets/projects/projects_center_with_agents.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/pj1215_fake_projects_gateway.dart';

final _connection = SavedConnection(
  id: 'sin-agentes',
  label: 'Hermes QA',
  host: '127.0.0.1',
  port: 8642,
  apiKey: 'k',
);

Future<void> _pump(
  WidgetTester tester,
  Pj1215FakeProjectsGateway gateway,
) async {
  PrivateRenderCaches.clearAll();
  SharedPreferences.setMockInitialValues(const {});
  final manager = await ConnectionManager.create(
    await SharedPreferences.getInstance(),
  );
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
      home: projectsCenterWithAgents(
        connection: _connection,
        connectionManager: manager,
        gateway: gateway,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

const _title = 'Estudio ChatGPT: rendimiento y calidad';
const _folder = '/home/demo/hermes-console-wt/estudio-chatgpt';

double _ago(Duration duration, DateTime now) =>
    now.subtract(duration).millisecondsSinceEpoch / 1000;

/// Una carpeta con tres chats del mismo título y sin vista previa: dos en el
/// mismo «hace 2 h» y uno, además, en el mismo segundo que el primero.
Pj1215FakeProjectsGateway _sameTitleGateway() {
  final now = DateTime.now();
  Map<String, Object?> chat(String id, Duration ago) => {
    'id': id,
    'title': _title,
    'last_active': _ago(ago, now),
  };
  final project = {
    'id': 'p_study',
    'label': 'estudio-chatgpt',
    'path': _folder,
    'isAuto': false,
    'sessionCount': 3,
    'lastActive': _ago(const Duration(hours: 2), now),
    'repos': [
      {
        'id': _folder,
        'label': 'estudio-chatgpt',
        'path': _folder,
        'sessionCount': 3,
        'groups': [
          {
            'id': '$_folder::branch::main',
            'label': 'main',
            'path': _folder,
            'isMain': true,
            'totalCount': 3,
            'sessions': [
              chat('a', const Duration(hours: 2)),
              chat('b', const Duration(hours: 2, minutes: 10)),
              chat('c', const Duration(hours: 2)),
            ],
          },
        ],
      },
    ],
  };
  return Pj1215FakeProjectsGateway(
    tree: ProjectTreeSnapshot.fromJson({
      'active_id': 'p_study',
      'projects': [project],
    }),
    details: {'p_study': ProjectNode.tryParse(project)!},
  );
}

/// Lo que se lee en la fila de un chat: sus textos, en orden.
String _rowText(WidgetTester tester, String id) => tester
    .widgetList<Text>(
      find.descendant(
        of: find.byKey(ValueKey('pb1215-chat-$id')),
        matching: find.byType(Text),
      ),
    )
    .map((text) => text.data ?? '')
    .join(' | ');

void main() {
  // Sin lista de interfaces ni DNS bajo el reloj falso de un test de widget.
  setUp(() => OwnAddress.probe = (_) async => false);
  tearDown(() => OwnAddress.probe = OwnAddress.namesThisDevice);

  testWidgets('el montaje real de Proyectos no lleva nada de agentes', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(const {});
    final manager = await ConnectionManager.create(
      await SharedPreferences.getInstance(),
    );
    final screen = projectsCenterWithAgents(
      connection: _connection,
      connectionManager: manager,
      gateway: Pj1215FakeProjectsGateway.sample(),
    );
    expect(screen.serverAgentsSection, isNull);
    expect(screen.projectAgentThreads, isNull);
  });

  testWidgets('dentro de una carpeta: ni «Agentes del servidor», ni «+» de '
      'agente, ni filas de sesiones de agente', (tester) async {
    await _pump(tester, Pj1215FakeProjectsGateway.sample());
    expect(find.byType(ServerAgentsEntryTile), findsNothing);

    await tester.tap(find.byKey(const ValueKey('pj1215-card-p_console')));
    await tester.pumpAndSettle();

    // Sus chats, como en Conversaciones.
    expect(find.byKey(const ValueKey('pb1215-chat-main-0')), findsOneWidget);
    expect(find.byType(ProjectAgentThreadsSection), findsNothing);
    expect(find.byKey(const ValueKey('project-agent-threads')), findsNothing);
    expect(
      find.byKey(const ValueKey('project-agent-new-thread')),
      findsNothing,
    );
    expect(find.text('Agentes del servidor'), findsNothing);
    expect(find.byType(ServerAgentsEntryTile), findsNothing);
  });

  testWidgets('dos chats de la carpeta con el mismo título salen los dos y '
      'no se leen igual', (tester) async {
    await _pump(tester, _sameTitleGateway());
    await tester.tap(find.byKey(const ValueKey('pj1215-card-p_study')));
    await tester.pumpAndSettle();

    // Los tres, cada uno su fila: ninguno se esconde ni se agrupa.
    for (final id in ['a', 'b', 'c']) {
      expect(find.byKey(ValueKey('pb1215-chat-$id')), findsOneWidget);
      expect(_rowText(tester, id), contains(_title));
    }
    final rows = {
      for (final id in ['a', 'b', 'c']) _rowText(tester, id),
    };
    expect(rows, hasLength(3), reason: '$rows');
  });

  testWidgets('un título sin pareja conserva su «hace …»', (tester) async {
    await _pump(tester, Pj1215FakeProjectsGateway.sample());
    await tester.tap(find.byKey(const ValueKey('pj1215-card-p_console')));
    await tester.pumpAndSettle();
    expect(_rowText(tester, 'main-0'), contains('hace '));
    expect(_rowText(tester, 'main-0'), isNot(contains('(2)')));
  });
}
