// Abrir al instante (el propietario, 8 dic: «deberías abrir todo al toque perfecto, no
// las cargas esas»). Proyectos enseñaba «Cargando proyectos…» en la primera
// apertura tras arrancar y tras cada cambio de perfil, hasta que llegaba
// `projects.tree`: su caché era solo de memoria. Ahora pinta el último árbol
// de esa instancia y ese perfil guardado en el teléfono (ScreenSnapshots,
// sellado) y la lectura refresca detrás. Desktop pinta sus proyectos de
// memoria y solo enseña el cargador sin proyecto
// (apps/desktop/src/app/chat/sidebar/use-entered-project-sessions.ts:68).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/desktop_control_center.dart';
import 'package:hermes_android/core/screens/projects_center_screen.dart';
import 'package:hermes_android/core/services/cold_start_store.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/screen_snapshots.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/utils/byte_bounded_lru_cache.dart';
import 'package:hermes_android/core/widgets/console_loader.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cs1215_cold_start_store_test.dart' show MemoryColdStartStorage;
import 'support/pj1215_fake_projects_gateway.dart';

SavedConnection _connection(String id) => SavedConnection(
  id: id,
  label: 'Hermes QA',
  host: 'hermes.local',
  port: 8642,
  apiKey: 'test-only',
);

/// The sample tree, answered when [answer] completes ([held]) or at once;
/// or a failure while [down].
final class _Gateway extends Pj1215ReadOnlyProjectsGateway {
  _Gateway({this.held = false})
    : super(tree: ProjectTreeSnapshot.fromJson(pj1215SampleTreeJson()));

  final bool held;
  bool down = false;
  final answer = Completer<void>();

  @override
  Future<ProjectTreeSnapshot> projectTree() async {
    if (held) await answer.future;
    if (down) throw StateError('synthetic: gateway down');
    return super.projectTree();
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  late MemoryColdStartStorage disk;

  setUp(() {
    disk = MemoryColdStartStorage();
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() => ScreenSnapshots.store = null);

  // Made inside each test, so its queue runs in the test's (fake) zone.
  void launch() => ScreenSnapshots.store = ColdStartStore(storage: disk);

  Future<ConnectionManager> manager(String profile) async {
    final manager = await ConnectionManager.create(
      await SharedPreferences.getInstance(),
    );
    if (profile != 'default') {
      await manager.setActiveProfile('c1', profile);
    }
    return manager;
  }

  Future<void> open(
    WidgetTester tester,
    ConnectionManager manager,
    _Gateway gateway, {
    String connection = 'c1',
  }) => tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: Strings.localizationsDelegates,
      supportedLocales: Strings.supportedLocales,
      theme: AppTheme.fromId('dark'),
      home: ProjectsCenterScreen(
        connection: _connection(connection),
        connectionManager: manager,
        gateway: gateway,
        chatLauncher: (_, _) {},
      ),
    ),
  );

  /// One opening whose read landed, then a relaunch: nothing in memory,
  /// the phone's snapshots warmed as launch does.
  Future<void> readThenRelaunch(
    WidgetTester tester,
    ConnectionManager manager, {
    String profile = 'default',
  }) async {
    launch();
    await open(tester, manager, _Gateway());
    await _settle(tester);
    expect(find.text('Hermes Console'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester);
    PrivateRenderCaches.clearAll();
    launch();
    unawaited(
      ScreenSnapshots.store!.warmScreens(connectionId: 'c1', profile: profile),
    );
    await _settle(tester);
  }

  testWidgets('la primera vez tras arrancar, el primer frame enseña el '
      'último árbol, sin cargador, con projects.tree pendiente', (
    tester,
  ) async {
    final connManager = await manager('default');
    await readThenRelaunch(tester, connManager);
    final gateway = _Gateway(held: true);
    await open(tester, connManager, gateway);
    expect(find.text('Hermes Console'), findsWidgets);
    expect(find.byType(ConsoleLoader), findsNothing);
    gateway.answer.complete();
    await _settle(tester);
    expect(find.text('Hermes Console'), findsWidgets);
  });

  testWidgets('si la primera lectura falla, se ve su error como antes: lo '
      'guardado no prueba que el servidor responda', (tester) async {
    final connManager = await manager('default');
    await readThenRelaunch(tester, connManager);
    await open(tester, connManager, _Gateway()..down = true);
    expect(find.text('Hermes Console'), findsWidgets);
    await _settle(tester);
    expect(find.text('Hermes Console'), findsNothing);
  });

  testWidgets('no cruza: el árbol guardado de otro perfil o de otra '
      'instancia no se pinta', (tester) async {
    final connManager = await manager('research');
    await readThenRelaunch(tester, connManager, profile: 'research');
    await connManager.setActiveProfile('c1', 'default');
    await open(tester, connManager, _Gateway(held: true));
    await _settle(tester);
    expect(find.text('Hermes Console'), findsNothing);
    expect(find.byType(ConsoleLoader), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await connManager.setActiveProfile('c1', 'research');
    await open(tester, connManager, _Gateway(held: true), connection: 'c2');
    await _settle(tester);
    expect(find.text('Hermes Console'), findsNothing);
    expect(find.byType(ConsoleLoader), findsOneWidget);
  });

  testWidgets('un árbol guardado no abre el detalle de un proyecto (ni su '
      'menú) hasta que la lectura lo confirma', (tester) async {
    final card = find.byWidgetPredicate((widget) {
      final key = widget.key;
      return key is ValueKey<String> && key.value.startsWith('pj1215-card-');
    });
    final connManager = await manager('default');
    await readThenRelaunch(tester, connManager);
    final gateway = _Gateway(held: true);
    await open(tester, connManager, gateway);
    expect(card, findsWidgets);
    await tester.tap(card.first);
    await _settle(tester);
    expect(find.byKey(const ValueKey('pj1215-detail-menu')), findsNothing);

    gateway.answer.complete();
    await _settle(tester);
    await tester.tap(card.first);
    await _settle(tester);
    expect(find.byKey(const ValueKey('pj1215-detail-menu')), findsOneWidget);
  });
}
