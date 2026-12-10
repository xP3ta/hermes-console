// el propietario (7 dic): Extensiones tardaba mucho en cargar. Medido en el Pixel:
// Plugins 11,4 s, MCP 7,7 s, Skills 7,6 s hasta la lista. Parte era de la
// app: cada pestaña esperaba a las seis listas REST (Plugins y MCP esperaban
// a las skills, la lectura más lenta del servidor), y las tres lecturas del
// gateway (`plugins.manage`, `mcp.servers.status`, `tools.list`) iban una
// detrás de otra, así que los interruptores de plugins esperaban también al
// estado de MCP. Estos tests fijan que cada pestaña pinta con sus propias
// listas y que cada lectura del gateway llega a la pantalla en cuanto llega.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/capabilities/capabilities_repository.dart';
import 'package:hermes_android/core/capabilities/capabilities_screen.dart';
import 'package:hermes_android/core/capabilities/capability_models.dart';

import '../support/inter_font.dart';
import 'capabilities_fakes.dart';

/// REST whose reads under [gated] answer only when [release] completes.
class _GatedRest extends ScriptedRest {
  _GatedRest(this.gated);

  final List<String> gated;
  final release = Completer<void>();

  @override
  Future<Map<String, dynamic>> get(String endpoint) async {
    final path = endpoint.split('?').first;
    if (gated.any((prefix) => path == prefix || path.startsWith('$prefix/'))) {
      await release.future;
    }
    return super.get(endpoint);
  }
}

_GatedRest _server(List<String> gated) {
  final rest = _GatedRest(gated);
  rest.gets.addAll(populatedServer().gets);
  return rest;
}

/// A gateway that answers `plugins.manage` with keys and holds the methods
/// in [held] until the test completes their gate.
final class _Gateway {
  _Gateway({this.held = const {}});

  final Set<String> held;
  final List<String> methods = [];
  final List<Map<String, dynamic>> params = [];
  final Map<String, Completer<void>> gates = {};

  Completer<void> gate(String method) =>
      gates.putIfAbsent(method, () => Completer<void>());

  void releaseAll() {
    for (final gate in gates.values) {
      if (!gate.isCompleted) gate.complete();
    }
  }

  Future<Map<String, dynamic>> call(
    String method,
    Map<String, dynamic> p,
  ) async {
    methods.add(method);
    params.add(p);
    if (held.contains(method)) await gate(method).future;
    switch (method) {
      case 'plugins.manage':
        if (p['action'] == 'toggle') return {'ok': true};
        return {
          'plugins': [
            {
              'name': 'weather',
              'key': 'weather',
              'catalog_name': 'weather',
              'status': 'enabled',
              'source': 'git',
            },
          ],
        };
      case 'mcp.servers.status':
        return {'servers': <Object>[]};
    }
    return {};
  }
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _open(
  WidgetTester tester,
  ScriptedRest rest, {
  required ExtensionsTab tab,
  CapabilitiesRpc? rpc,
  CapabilitiesSnapshotCache? cache,
}) async {
  await setPhone(tester);
  await tester.pumpWidget(
    spanishApp(
      CapabilitiesScreen(
        key: UniqueKey(),
        repository: repoOf(rest, rpc: rpc),
        snapshotCache: cache,
        snapshotKey: 'conn|default',
        initialTab: tab,
        searchDebounce: Duration.zero,
      ),
    ),
  );
  await _frames(tester);
}

// The tab row keeps the installed id once the catalog arrives.
const _weatherSwitch = ValueKey('spp-switch-plugin:installed:weather');

bool _switchOn(WidgetTester tester) =>
    tester.widget<Switch>(find.byKey(_weatherSwitch)).value;

bool _switchEnabled(WidgetTester tester) =>
    tester.widget<Switch>(find.byKey(_weatherSwitch)).onChanged != null;

void main() {
  setUpAll(loadInterFont);

  testWidgets('Plugins pinta sus filas sin esperar a las listas de skills', (
    tester,
  ) async {
    final rest = _server(['skills']);
    await _open(tester, rest, tab: ExtensionsTab.plugins);

    expect(find.byKey(const ValueKey('cph-loading-installed')), findsNothing);
    // The hub's row, under the name it keeps when the catalog arrives.
    expect(
      find.byKey(const ValueKey('cph-row-plugin:installed:weather')),
      findsOneWidget,
    );

    rest.release.complete();
    await tester.pumpAndSettle();
    expect(rest.calls, contains('GET dashboard/plugins/catalog'));
    expect(find.text('weather'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Plugins pinta lo instalado sin esperar al catálogo (2917 entradas, '
    '5,9 MB en el servidor real) y sus interruptores funcionan',
    (tester) async {
      final rest = _server(['dashboard/plugins/catalog']);
      final gateway = _Gateway();
      await _open(tester, rest, tab: ExtensionsTab.plugins, rpc: gateway.call);

      expect(find.byKey(const ValueKey('cph-loading-installed')), findsNothing);
      const early = ValueKey('spp-switch-plugin:installed:weather');
      expect(find.byKey(early), findsOneWidget);
      expect(
        tester.widget<Switch>(find.byKey(early)).onChanged,
        isNotNull,
        reason: 'plugins.manage gave its key',
      );

      rest.release.complete();
      await tester.pumpAndSettle();
      expect(rest.calls, contains('GET dashboard/plugins/catalog'));
      expect(find.text('weather'), findsOneWidget);
      expect(_switchEnabled(tester), isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Skills sin nada instalado no espera al catálogo oficial para decirlo',
    (tester) async {
      final rest = _server(['skills/hub/official'])..gets['skills'] = [];
      await _open(tester, rest, tab: ExtensionsTab.skills);
      expect(find.byKey(const ValueKey('cph-loading-installed')), findsNothing);
      rest.release.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'el catálogo de plugins (11 MB sin comprimir en el servidor real) se pide '
    'cuando han respondido las demás listas, no a la vez',
    (tester) async {
      final rest = _server(['dashboard/plugins/hub']);
      await _open(tester, rest, tab: ExtensionsTab.plugins);
      expect(rest.calls, isNot(contains('GET dashboard/plugins/catalog')));

      rest.release.complete();
      await tester.pumpAndSettle();
      expect(rest.calls, contains('GET dashboard/plugins/catalog'));
      expect(find.text('weather'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('la página del Plugin Hub pide el catálogo enseguida', (
    tester,
  ) async {
    final rest = _server(['dashboard/plugins/hub']);
    await setPhone(tester);
    await tester.pumpWidget(
      spanishApp(
        CapabilitiesScreen(
          repository: repoOf(rest),
          initialSegment: CapabilitiesSegment.catalog,
          initialKind: CapabilityKind.plugin,
          searchDebounce: Duration.zero,
        ),
      ),
    );
    await _frames(tester);
    expect(rest.calls, contains('GET dashboard/plugins/catalog'));
    rest.release.complete();
    await tester.pumpAndSettle();
  });

  test('con las demás listas caídas el catálogo diferido no se pide: el error '
      'sale sin esperar otra lectura de 11 MB', () async {
    final previous = CapabilitiesSnapshot.readTimingLog;
    CapabilitiesSnapshot.readTimingLog = (_) {};
    addTearDown(() => CapabilitiesSnapshot.readTimingLog = previous);
    final rest = populatedServer();
    for (final path in [
      'skills',
      'skills/hub/official',
      'dashboard/plugins/hub',
      'mcp/catalog',
      'mcp/servers',
    ]) {
      rest.gets[path] = TimeoutException('synthetic');
    }
    await expectLater(
      CapabilitiesSnapshot.load(repoOf(rest), deferPluginCatalog: true),
      throwsA(isA<CapabilityFailure>()),
    );
    expect(rest.calls, isNot(contains('GET dashboard/plugins/catalog')));
  });

  testWidgets(
    'el catálogo diferido espera a todas las demás listas, no solo al hub',
    (tester) async {
      final rest = _server(['mcp/catalog']);
      await _open(tester, rest, tab: ExtensionsTab.plugins);
      expect(rest.calls, isNot(contains('GET dashboard/plugins/catalog')));
      rest.release.complete();
      await tester.pumpAndSettle();
      expect(rest.calls, contains('GET dashboard/plugins/catalog'));
    },
  );

  testWidgets('el Plugin Hub de todos los tipos pide el catálogo enseguida', (
    tester,
  ) async {
    final rest = _server(['dashboard/plugins/hub']);
    await setPhone(tester);
    await tester.pumpWidget(
      spanishApp(
        CapabilitiesScreen(
          repository: repoOf(rest),
          initialSegment: CapabilitiesSegment.catalog,
          searchDebounce: Duration.zero,
        ),
      ),
    );
    await _frames(tester);
    expect(rest.calls, contains('GET dashboard/plugins/catalog'));
    rest.release.complete();
    await tester.pumpAndSettle();
  });

  testWidgets(
    'una lectura a medias que ya tenía las claves no se cambia por otra que '
    'aún las espera: el interruptor no vuelve a «Comprobando el estado…»',
    (tester) async {
      final cache = CapabilitiesSnapshotCache();
      // First tab: plugins.manage answers, mcp.servers.status never does.
      final first = _Gateway(held: const {'mcp.servers.status'});
      await _open(
        tester,
        populatedServer(),
        tab: ExtensionsTab.plugins,
        rpc: first.call,
        cache: cache,
      );
      expect(_switchEnabled(tester), isTrue);
      await tester.pumpWidget(const SizedBox());
      first.releaseAll();
      await tester.pump();
      expect(cache.readProvisional('conn|default'), isNotNull);

      // Next tab: the lists answer at once, plugins.manage is held.
      final next = _Gateway(held: const {'plugins.manage'});
      await _open(
        tester,
        populatedServer(),
        tab: ExtensionsTab.plugins,
        rpc: next.call,
        cache: cache,
      );
      expect(_switchEnabled(tester), isTrue);
      expect(find.text('Comprobando el estado…'), findsNothing);

      next.releaseAll();
      await tester.pumpAndSettle();
      expect(_switchEnabled(tester), isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('MCP pinta sus servidores sin esperar a skills ni plugins', (
    tester,
  ) async {
    final rest = _server(['skills', 'dashboard/plugins']);
    await _open(tester, rest, tab: ExtensionsTab.mcp);

    expect(find.byKey(const ValueKey('cph-loading-installed')), findsNothing);
    expect(find.text('docs'), findsOneWidget);

    rest.release.complete();
    await tester.pumpAndSettle();
    expect(find.text('docs'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('las lecturas del gateway se piden a la vez, no una tras otra', (
    tester,
  ) async {
    final gateway = _Gateway(
      held: const {'plugins.manage', 'mcp.servers.status'},
    );
    await _open(
      tester,
      populatedServer(),
      tab: ExtensionsTab.plugins,
      rpc: gateway.call,
    );

    // `plugins.manage` is still pending: the MCP reads are already asked.
    expect(
      gateway.methods,
      containsAll(<String>['plugins.manage', 'mcp.servers.status']),
    );
    // As Hermes Desktop: MCP counts come from mcp.servers.status.
    expect(gateway.methods, isNot(contains('tools.list')));

    gateway.releaseAll();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'el interruptor de un plugin se activa cuando responde plugins.manage, '
    'sin esperar al estado de MCP',
    (tester) async {
      final gateway = _Gateway(held: const {'mcp.servers.status'});
      await _open(
        tester,
        populatedServer(),
        tab: ExtensionsTab.plugins,
        rpc: gateway.call,
      );

      expect(find.byKey(_weatherSwitch), findsOneWidget);
      expect(_switchEnabled(tester), isTrue);
      expect(_switchOn(tester), isTrue);

      gateway.releaseAll();
      await tester.pumpAndSettle();
      expect(_switchEnabled(tester), isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'un cambio confirmado deja la lectura en caché con el valor nuevo, no la '
    'borra',
    (tester) async {
      final cache = CapabilitiesSnapshotCache();
      final gateway = _Gateway();
      await _open(
        tester,
        populatedServer(),
        tab: ExtensionsTab.plugins,
        rpc: gateway.call,
        cache: cache,
      );
      await tester.pumpAndSettle();
      expect(cache.read('conn|default'), isNotNull);

      await tester.tap(find.byKey(_weatherSwitch));
      await tester.pumpAndSettle();

      expect(gateway.params.last, {
        'action': 'toggle',
        'key': 'weather',
        'enable': false,
      });
      final cached = cache.read('conn|default');
      expect(cached, isNotNull, reason: 'the confirmed state is still true');
      final weather = cached!.installed.firstWhere(
        (item) => item.installedName == 'weather',
      );
      expect(weather.enabled, isFalse);
      expect(tester.takeException(), isNull);
    },
  );
}
