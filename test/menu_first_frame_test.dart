// Abrir al instante (el propietario, 8 dic: «deberías abrir todo al toque perfecto, no
// las cargas esas»), FASE 1: lo que enseña el PRIMER frame de Perfil, Ajustes
// y Gestionar perfiles con toda lectura de red pendiente, la primera vez tras
// arrancar y al reabrir. Documentan el estado: Ajustes no lee nada al abrir;
// Perfil pinta la lista de bots que ya hay (en memoria, o la guardada en el
// teléfono tras arrancar) y la fila Modelo no espera al catálogo.
// (Voz e Instancias: voice_instant_open_test, instances_instant_open_test.)
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/bots/ui/profile/profile_hub_screen.dart';
import 'package:hermes_android/core/capabilities/capabilities_screen.dart'
    show CapabilitiesSnapshotCache;
import 'package:hermes_android/core/models/agent_profile.dart';
import 'package:hermes_android/core/screens/app_settings_screen.dart';
import 'package:hermes_android/core/screens/profiles_screen.dart';
import 'package:hermes_android/core/services/bot_roster_cache.dart';
import 'package:hermes_android/core/services/bot_roster_store.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/widgets/console_loader.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/nav_harness.dart';
import 'support/profile_model_fakes.dart';

const _secondary = AgentProfile(
  name: navSecondary,
  description: 'Revisa pull requests y mantiene el changelog',
  model: 'gpt-5.5',
  provider: 'openai',
  skillCount: 7,
);

const _roster = [
  AgentProfile(name: 'default', isDefault: true, model: 'base-model'),
  _secondary,
];

Finder _loaders() => find.byWidgetPredicate(
  (w) => w is ConsoleLoader || w is CircularProgressIndicator,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Perfil', () {
    Future<FakeModelGateway> open(
      WidgetTester tester,
      ConnectionManager manager,
      BotRosterRegistry registry,
    ) async {
      navView(tester);
      // `model.options` stays on the wire: nothing the page reads answers.
      final gateway = FakeModelGateway()..hang = true;
      await tester.pumpWidget(
        navApp(
          ProfileHubScreen(
            connection: navConnection(),
            connManager: manager,
            profile: navSecondary,
            rosterRegistry: registry,
            modelGateway: gateway,
            profileGateway: gateway,
            capabilitiesCache: CapabilitiesSnapshotCache(),
            preferences: manager.prefs,
          ),
        ),
      );
      return gateway;
    }

    String name(WidgetTester tester) => tester
        .widget<Text>(find.byKey(const ValueKey('profile-hub-name')))
        .data!;

    testWidgets('al reabrir, el primer frame ya enseña nombre, descripción y '
        'modelo del perfil sin esperar a ninguna lectura', (tester) async {
      final manager = await navManager();
      final gateway = await open(tester, manager, navRoster(navConnection()));
      expect(name(tester), navSecondary);
      expect(find.text(_secondary.description), findsOneWidget);
      expect(find.text('openai · gpt-5.5'), findsOneWidget);
      expect(_loaders(), findsNothing);
      gateway.pending?.complete(modelCatalog());
      await tester.pump();
    });

    testWidgets('la primera vez tras arrancar, el primer frame ya enseña el '
        'perfil con la lista de bots guardada sin esperar a ninguna lectura; '
        'esa caché no guarda modelo ni descripción, que llegan con la '
        'próxima lectura de la lista', (tester) async {
      final manager = await navManager();
      await BotRosterCache(manager.prefs).write(navConnection(), _roster);
      // A relaunch: the registry holds nothing until it hydrates.
      final registry = BotRosterRegistry();
      final gateway = await open(tester, manager, registry);
      expect(name(tester), navSecondary);
      expect(find.byKey(const ValueKey('profile-hub-model')), findsOneWidget);
      expect(find.text('openai · gpt-5.5'), findsNothing);
      expect(find.text(_secondary.description), findsNothing);
      expect(_loaders(), findsNothing);
      // Another screen reads `profiles.list`: the page fills in place.
      registry.publish(navConnection().id, 'Nav QA', _roster);
      await tester.pump();
      expect(find.text('openai · gpt-5.5'), findsOneWidget);
      expect(find.text(_secondary.description), findsOneWidget);
      gateway.pending?.complete(modelCatalog());
      await tester.pump();
    });
  });

  testWidgets('Ajustes: el primer frame ya enseña sus filas sin esperar a '
      'ninguna lectura (no lee nada del servidor al abrir)', (tester) async {
    navView(tester, size: const Size(390, 2400));
    final manager = await navManager();
    await tester.pumpWidget(
      navApp(
        AppSettingsScreen(connection: navConnection(), connManager: manager),
      ),
    );
    for (final id in ['instances', 'security', 'data', 'appearance', 'chat']) {
      expect(find.byKey(ValueKey('tool-$id')), findsOneWidget, reason: id);
    }
    expect(_loaders(), findsNothing);
  });

  group('Gestionar perfiles', () {
    Future<Completer<List<AgentProfile>>> open(
      WidgetTester tester,
      ConnectionManager manager,
      BotRosterRegistry registry,
    ) async {
      navView(tester);
      final list = Completer<List<AgentProfile>>();
      final dashboard = DashboardClient(
        host: 'hermes.local',
        manualToken: 'test-token',
        httpClientOverride: MockClient((_) async => http.Response('{}', 404)),
      );
      addTearDown(dashboard.close);
      await tester.pumpWidget(
        navApp(
          ProfilesScreen(
            connection: navConnection(),
            connManager: manager,
            rosterRegistry: registry,
            clientOverride: dashboard,
            gatewayProfilesOverride: () => list.future,
          ),
        ),
      );
      return list;
    }

    testWidgets('la primera vez tras arrancar, el primer frame ya enseña la '
        'lista de perfiles guardada con profiles.list pendiente', (
      tester,
    ) async {
      final manager = await navManager();
      await BotRosterCache(manager.prefs).write(navConnection(), _roster);
      final registry = BotRosterRegistry()
        ..attachPersistence(manager.prefs, [navConnection()]);
      final list = await open(tester, manager, registry);
      expect(find.text(navSecondary), findsWidgets);
      expect(find.byType(ConsoleLoader), findsNothing);
      list.complete(_roster);
      await tester.pump();
    });

    testWidgets('sin lista guardada nunca, el primer frame enseña un cargador '
        'hasta profiles.list', (tester) async {
      final manager = await navManager();
      final registry = BotRosterRegistry()
        ..attachPersistence(manager.prefs, [navConnection()]);
      final list = await open(tester, manager, registry);
      await tester.pump();
      expect(find.byType(ConsoleLoader), findsOneWidget);
      list.complete(_roster);
      await tester.pump();
      expect(find.text(navSecondary), findsWidgets);
    });
  });
}
