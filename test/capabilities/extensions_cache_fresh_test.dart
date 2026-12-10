// el propietario (7 dic): desde Perfil, cada pestaña de Extensiones (Plugins, MCP,
// Skills) abre su propia pantalla, y cada una volvía a leer todo el servidor
// aunque la anterior lo acabara de leer: otros 7-11 s por pestaña. Una
// lectura completa de hace unos segundos se pinta y no se vuelve a pedir;
// pasado ese margen, o al deslizar para refrescar, sí.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/capabilities/capabilities_screen.dart';
import 'package:hermes_android/core/capabilities/capability_models.dart';

import '../support/inter_font.dart';
import 'capabilities_fakes.dart';

int _reads(ScriptedRest rest) =>
    rest.calls.where((call) => call.startsWith('GET ')).length;

Future<void> _open(
  WidgetTester tester,
  ScriptedRest rest,
  CapabilitiesSnapshotCache cache,
  ExtensionsTab tab,
) async {
  await setPhone(tester);
  await tester.pumpWidget(
    spanishApp(
      CapabilitiesScreen(
        key: UniqueKey(),
        repository: repoOf(rest),
        snapshotCache: cache,
        snapshotKey: 'conn|default',
        initialTab: tab,
        searchDebounce: Duration.zero,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// REST that holds the reads under [held] (prefixes) until [release].
class _HeldRest extends ScriptedRest {
  Set<String> held = const {};
  final release = Completer<void>();

  /// Every read asked, held or not.
  int asked = 0;

  @override
  Future<Map<String, dynamic>> get(String endpoint) async {
    asked++;
    final path = endpoint.split('?').first;
    if (held.any(path.startsWith)) await release.future;
    return super.get(endpoint);
  }
}

Future<void> _openHeld(
  WidgetTester tester,
  ScriptedRest rest,
  CapabilitiesSnapshotCache cache,
  ExtensionsTab tab,
) async {
  await setPhone(tester);
  await tester.pumpWidget(
    spanishApp(
      CapabilitiesScreen(
        key: UniqueKey(),
        repository: repoOf(rest),
        snapshotCache: cache,
        snapshotKey: 'conn|default',
        initialTab: tab,
        searchDebounce: Duration.zero,
      ),
    ),
  );
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUpAll(loadInterFont);

  testWidgets(
    'una carga a medias se pinta en la pestaña siguiente, que relee detrás',
    (tester) async {
      final cache = CapabilitiesSnapshotCache(
        freshFor: const Duration(seconds: 30),
      );
      final rest = _HeldRest()..gets.addAll(populatedServer().gets);
      // The first tab leaves before the slowest list answers.
      rest.held = {'skills/hub/official'};
      await _openHeld(tester, rest, cache, ExtensionsTab.plugins);
      // The hub's row: the catalog (titles) is asked after the other lists.
      expect(
        find.byKey(const ValueKey('cph-row-plugin:installed:weather')),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());

      // The next tab finds the server slow on every read.
      rest.held = {'skills', 'dashboard', 'mcp'};
      final before = rest.asked;
      await _openHeld(tester, rest, cache, ExtensionsTab.mcp);
      expect(find.text('docs'), findsOneWidget, reason: 'the partial read');
      expect(rest.asked, greaterThan(before), reason: 'and it reads again');

      rest.release.complete();
      await tester.pumpAndSettle();
      expect(find.text('docs'), findsOneWidget);
      // The complete read takes the provisional's place.
      expect(cache.readProvisional('conn|default'), isNull);
      expect(cache.read('conn|default'), isNotNull);
    },
  );

  testWidgets(
    'una lectura con una fuente caída se pinta en la pestaña siguiente, que '
    'relee detrás',
    (tester) async {
      final cache = CapabilitiesSnapshotCache(
        freshFor: const Duration(seconds: 30),
      );
      final rest = _HeldRest()..gets.addAll(populatedServer().gets);
      rest.gets['dashboard/plugins/catalog'] = Exception('synthetic failure');
      await _openHeld(tester, rest, cache, ExtensionsTab.plugins);
      await tester.pumpAndSettle();
      expect(cache.read('conn|default'), isNull, reason: 'partial: not fresh');
      await tester.pumpWidget(const SizedBox());

      rest.held = {'skills', 'dashboard', 'mcp'};
      final before = rest.asked;
      await _openHeld(tester, rest, cache, ExtensionsTab.mcp);
      expect(find.text('docs'), findsOneWidget);
      expect(rest.asked, greaterThan(before));

      // The source is back: the complete read takes the provisional's place.
      rest.gets['dashboard/plugins/catalog'] =
          populatedServer().gets['dashboard/plugins/catalog']!;
      rest.release.complete();
      await tester.pumpAndSettle();
      expect(cache.readProvisional('conn|default'), isNull);
      expect(cache.read('conn|default'), isNotNull);
    },
  );

  testWidgets(
    'una lectura completa con una fuente caída no frena la relectura: en '
    'cuanto la nueva tiene lo mismo, se pinta sin el aviso de parcial',
    (tester) async {
      final cache = CapabilitiesSnapshotCache(
        freshFor: const Duration(seconds: 30),
      );
      final rest = _HeldRest()..gets.addAll(populatedServer().gets);
      rest.gets['dashboard/plugins/catalog'] = Exception('synthetic failure');
      await _openHeld(tester, rest, cache, ExtensionsTab.plugins);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('cph-partial')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());

      // The catalog is back but slow; every other list answers at once.
      rest.gets['dashboard/plugins/catalog'] =
          populatedServer().gets['dashboard/plugins/catalog']!;
      rest.held = {'dashboard/plugins/catalog'};
      await _openHeld(tester, rest, cache, ExtensionsTab.plugins);
      expect(find.byKey(const ValueKey('cph-partial')), findsNothing);
      expect(
        find.byKey(const ValueKey('cph-row-plugin:installed:weather')),
        findsOneWidget,
      );

      rest.release.complete();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('cph-partial')), findsNothing);
    },
  );

  testWidgets(
    'otra pestaña abierta a los pocos segundos usa la lectura sin pedirla',
    (tester) async {
      var now = DateTime(2026, 12, 7, 10);
      final cache = CapabilitiesSnapshotCache(
        freshFor: const Duration(seconds: 30),
        clock: () => now,
      );
      final rest = populatedServer();
      await _open(tester, rest, cache, ExtensionsTab.plugins);
      final first = _reads(rest);
      expect(first, greaterThan(0));
      await tester.pumpWidget(const SizedBox());

      now = now.add(const Duration(seconds: 5));
      await _open(tester, rest, cache, ExtensionsTab.mcp);
      expect(find.text('docs'), findsOneWidget);
      expect(_reads(rest), first, reason: 'fresh: nothing read again');
      expect(find.byKey(const ValueKey('cph-loading-more')), findsNothing);
      await tester.pumpWidget(const SizedBox());

      // Past the margin the next tab reads again behind the cached paint.
      now = now.add(const Duration(seconds: 40));
      await _open(tester, rest, cache, ExtensionsTab.skills);
      expect(_reads(rest), greaterThan(first));
    },
  );

  testWidgets('deslizar para refrescar lee aunque la caché esté fresca', (
    tester,
  ) async {
    final now = DateTime(2026, 12, 7, 10);
    final cache = CapabilitiesSnapshotCache(
      freshFor: const Duration(seconds: 30),
      clock: () => now,
    );
    // Long enough to scroll: a short list cannot be pulled down.
    final rest = populatedServer()
      ..gets['skills'] = [
        for (var i = 0; i < 40; i++)
          {'name': 'skill-$i', 'enabled': true, 'provenance': 'agent'},
      ];
    await _open(tester, rest, cache, ExtensionsTab.skills);
    await tester.pumpWidget(const SizedBox());
    await _open(tester, rest, cache, ExtensionsTab.skills);
    final before = _reads(rest);

    await tester.fling(
      find.byKey(const ValueKey('cph-list')),
      const Offset(0, 500),
      1000,
    );
    await tester.pumpAndSettle();
    expect(_reads(rest), greaterThan(before));
  });

  testWidgets(
    'una lectura fresca recuerda lo que el servidor no ofrece (sin «Añadir '
    'MCP» si no hay ruta de servidores MCP)',
    (tester) async {
      final now = DateTime(2026, 12, 7, 10);
      final cache = CapabilitiesSnapshotCache(
        freshFor: const Duration(seconds: 30),
        clock: () => now,
      );
      final rest = populatedServer()..gets.remove('mcp/servers');
      await _open(tester, rest, cache, ExtensionsTab.mcp);
      expect(find.byKey(const ValueKey('spp-add-mcp-empty')), findsNothing);
      await tester.pumpWidget(const SizedBox());

      await _open(tester, rest, cache, ExtensionsTab.mcp);
      expect(find.byKey(const ValueKey('spp-add-mcp-empty')), findsNothing);
      expect(
        find.byKey(const ValueKey('cph-no-mcp')),
        findsOneWidget,
        reason: 'the cached read was shown',
      );
    },
  );

  test('un cambio que no se puede parchear borra la entrada', () {
    final cache = CapabilitiesSnapshotCache(
      freshFor: const Duration(seconds: 30),
    );
    cache.write('k', const CapabilitiesSnapshot());
    expect(cache.isFresh('k'), isTrue);
    cache.patch('k', const CapabilitiesSnapshot(partial: true));
    expect(cache.read('k'), isNull);
  });

  test('una lectura a medias no se guarda detrás de una completa', () {
    final cache = CapabilitiesSnapshotCache();
    cache.write('k', const CapabilitiesSnapshot());
    cache.writeProvisional('k', const CapabilitiesSnapshot(complete: false));
    expect(cache.readProvisional('k'), isNull);
    // When the complete entry leaves, no older half read comes back.
    for (var i = 0; i < cache.capacity; i++) {
      cache.write('other$i', const CapabilitiesSnapshot());
    }
    expect(cache.read('k'), isNull);
    expect(cache.readProvisional('k'), isNull);
  });

  test('un cambio confirmado sin entrada completa borra la lectura a medias '
      'anterior al cambio', () {
    final cache = CapabilitiesSnapshotCache();
    cache.writeProvisional('k', const CapabilitiesSnapshot(complete: false));
    cache.patch('k', const CapabilitiesSnapshot());
    expect(cache.readProvisional('k'), isNull);
  });

  test('un interruptor confirmado no cambia lo que la lectura sabía del '
      'catálogo (si no, la provisional exigiría un catálogo que no tenía)', () {
    for (final read in [true, false]) {
      final patched = CapabilitiesSnapshot(
        complete: false,
        pluginCatalogRead: read,
      ).withEnabled(CapabilityKind.plugin, 'weather', false);
      expect(patched.pluginCatalogRead, read, reason: '$read');
    }
    // Built anywhere else, a snapshot asks nothing of the catalog.
    expect(const CapabilitiesSnapshot().pluginCatalogRead, isFalse);
  });

  test('la caché compartida guarda unos segundos; una nueva, ninguno', () {
    expect(
      CapabilitiesSnapshotCache.shared.freshFor,
      greaterThanOrEqualTo(const Duration(seconds: 10)),
    );
    expect(CapabilitiesSnapshotCache().freshFor, Duration.zero);
  });
}
