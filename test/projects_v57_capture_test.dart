// Evidencia visual de Proyectos v57 (es, oscuro) a 390 y 630 dp: la lista
// (con un chat trabajando), una carpeta abierta, una carpeta vacía y sin
// proyectos. Escribe los PNG solo con V57_SHOTS_DIR; si no, es una prueba de
// maquetación (sin excepciones de layout). Datos sintéticos.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/config/feature_flags.dart';
import 'package:hermes_android/core/models/desktop_control_center.dart';
import 'package:hermes_android/core/screens/projects_center_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/global_activity_aggregate.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';
import 'package:hermes_android/core/shell/dock_geometry.dart';
import 'package:hermes_android/core/shell/dock_mode.dart';
import 'package:hermes_android/core/shell/gesture_dock_state.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/utils/byte_bounded_lru_cache.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/design_shots.dart' show loadDesignFonts;
import 'support/pj1215_fake_projects_gateway.dart';

const _shotKey = ValueKey('v57-shot');
const _connectionId = 'v57-shots';

double _ago(Duration d) =>
    DateTime.now().subtract(d).millisecondsSinceEpoch / 1000;

Map<String, dynamic> _chat(String id, String title, Duration ago) => {
  'id': id,
  'title': title,
  'last_active': _ago(ago),
};

/// Las carpetas de un teléfono real: una con chats (uno trabajando), dos
/// con historia, una vacía y el cajón «Otros chats».
Pc1215CreatingProjectsGateway _gateway({bool empty = false}) {
  if (empty) {
    return Pc1215CreatingProjectsGateway(
      tree: ProjectTreeSnapshot.fromJson({'projects': <Object>[]}),
    );
  }
  final json = pj1215SampleTreeJson();
  final projects = <Map<String, dynamic>>[
    for (final project in json['projects'] as List)
      Map<String, dynamic>.from(project as Map),
  ];
  json['projects'] = projects;
  projects[0]['previewSessions'] = [
    _chat('s1', 'Rediseñar Proyectos', const Duration(minutes: 20)),
    _chat('s2', 'Arreglar notificaciones', const Duration(hours: 3)),
  ];
  projects[1]['previewSessions'] = [
    _chat('n1', 'Itinerario de Lisboa', const Duration(days: 3)),
  ];
  projects[2]['previewSessions'] = [
    _chat('h_dns', 'Renovar certificados', const Duration(hours: 5)),
  ];
  final home = projects.removeAt(3)
    ..['sessionCount'] = 84
    ..['previewSessions'] = [
      _chat('h1', 'Receta de pan de centeno', const Duration(hours: 1)),
    ];
  projects.addAll([
    {
      'id': 'p_garden',
      'label': 'Huerto',
      'path': '/home/demo/garden',
      'sessionCount': 0,
      'repos': [],
    },
    home,
  ]);
  final gateway = Pc1215CreatingProjectsGateway(
    tree: ProjectTreeSnapshot.fromJson(json),
  );
  final detail = pj1215ConsoleDetailJson();
  final lanes =
      ((detail['repos'] as List).first as Map<String, dynamic>)['groups']
          as List;
  final main = lanes.first as Map<String, dynamic>;
  main['sessions'] = [
    for (final session in main['sessions'] as List)
      {
        ...(session as Map<String, dynamic>),
        'preview': 'Revisa el cambio y dime si se puede subir hoy',
      },
  ];
  gateway.details['p_console'] = ProjectNode.tryParse(detail)!;
  return gateway;
}

/// «Rediseñar Proyectos» (lista) y el primer chat del tronco (dentro)
/// están trabajando.
GlobalActivityAggregate _working() {
  final activity = GlobalActivityAggregate.inMemory();
  for (final id in ['s1', 'main-0']) {
    activity.observeEvent(
      scope: GlobalActivityScope(
        connectionId: _connectionId,
        profile: 'default',
        durableSessionId: id,
        runtimeSessionId: 'rt-$id',
        replayEpoch: 'e1',
      ),
      event: TuiGatewayEvent(
        type: 'message.start',
        sessionId: 'rt-$id',
        payload: const {},
      ),
    );
  }
  return activity;
}

Future<void> _pump(
  WidgetTester tester,
  double width, {
  bool empty = false,
}) async {
  await loadDesignFonts();
  SharedPreferences.setMockInitialValues({});
  final manager = await ConnectionManager.create(
    await SharedPreferences.getInstance(),
  );
  final activity = _working();
  addTearDown(activity.dispose);
  tester.view.physicalSize = Size(width, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    RepaintBoundary(
      key: _shotKey,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: const Locale('es'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        theme: AppTheme.hermesRedDark,
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: ProjectsCenterScreen(
              connection: SavedConnection(
                id: _connectionId,
                label: 'Hermes QA',
                host: '127.0.0.1',
                port: 8642,
                apiKey: 'k',
              ),
              connectionManager: manager,
              gateway: _gateway(empty: empty),
              activityOverride: activity,
              chatLauncher: (_, _) {},
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _save(WidgetTester tester, String name) async {
  expect(tester.takeException(), isNull);
  final dir = Platform.environment['V57_SHOTS_DIR'];
  if (dir == null || dir.isEmpty) return;
  final boundary =
      tester.renderObject(find.byKey(_shotKey)) as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    Directory(dir).createSync(recursive: true);
    File('$dir/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
  });
}

void main() {
  setUp(PrivateRenderCaches.clearAll);
  // El dock de gestos (por defecto desde QA 9495), con Proyectos elegido.
  setUp(() {
    FeatureFlags.instance.resetForTesting(gestureDock: true);
    GestureDockController.instance.resetForTesting(
      settings: const GestureDockSettings(),
    );
    DockGeometry.instance.resetForTesting();
    DockModes.instance.resetForTesting();
  });
  tearDown(() {
    FeatureFlags.instance.resetForTesting();
  });

  for (final width in [390.0, 630.0]) {
    final dp = width.round();

    testWidgets('$dp dp: lista', (tester) async {
      await _pump(tester, width);
      await _save(tester, 'v57-lista-$dp');
    });

    testWidgets('$dp dp: carpeta abierta', (tester) async {
      await _pump(tester, width);
      await tester.tap(find.byKey(const ValueKey('pj1215-card-p_console')));
      await tester.pumpAndSettle();
      await _save(tester, 'v57-carpeta-abierta-$dp');
    });

    testWidgets('$dp dp: carpeta vacía', (tester) async {
      await _pump(tester, width);
      await tester.tap(find.byKey(const ValueKey('pj1215-card-p_garden')));
      await tester.pumpAndSettle();
      await _save(tester, 'v57-carpeta-vacia-$dp');
    });

    testWidgets('$dp dp: sin proyectos', (tester) async {
      await _pump(tester, width, empty: true);
      await _save(tester, 'v57-sin-proyectos-$dp');
    });
  }
}
