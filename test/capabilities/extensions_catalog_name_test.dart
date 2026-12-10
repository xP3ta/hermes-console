// el propietario (7 dic): con el catálogo diferido, las filas de los plugins que vienen
// del catálogo (Blender, Obsidian…) salían con un nombre y al llegar el
// catálogo cambiaban a su título. En el servidor real 6 de las 7 filas así
// cambiaban de nombre o de descripción: «blender» pasaba a «Blender»,
// «hermes-security» a «Security» y «claude-subscription-directsdk-
// experimental» al nombre de su entrada de catálogo, que no es el suyo.
// Las listas de instalados no traen el título, así que la fila de las
// pestañas dice desde el primer cuadro lo que dice el plugin instalado y el
// catálogo no lo cambia; los títulos siguen en la página del Plugin Hub.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/capabilities/capabilities_screen.dart';
import 'package:hermes_android/core/capabilities/capability_models.dart';
import 'package:hermes_android/core/capabilities/capability_plain_rows.dart';

import '../support/inter_font.dart';
import 'capabilities_fakes.dart';

/// REST whose plugin catalog answers only when [release] completes.
class _CatalogLate extends ScriptedRest {
  final release = Completer<void>();
  var catalogAsked = false;

  @override
  Future<Map<String, dynamic>> get(String endpoint) async {
    if (endpoint.split('?').first == 'dashboard/plugins/catalog') {
      catalogAsked = true;
      await release.future;
    }
    return super.get(endpoint);
  }
}

const _directSdk = 'claude-subscription-directsdk-experimental';

_CatalogLate _server() {
  final rest = _CatalogLate();
  rest.gets.addAll(populatedServer().gets);
  rest.gets['dashboard/plugins/hub'] = {
    'plugins': [
      {
        'name': 'blender',
        'version': '0.4.1',
        'description': 'Connect Hermes to the Blender Lab MCP server.',
        'source': 'user',
        'runtime_status': 'enabled',
        'can_remove': true,
      },
      {
        'name': _directSdk,
        'version': '0.3.3',
        'description': 'Drive your Claude subscription (experimental).',
        'source': 'user',
        'runtime_status': 'enabled',
        'can_remove': true,
      },
    ],
  };
  rest.gets['dashboard/plugins/catalog'] = {
    'entries': [
      {
        'name': 'blender',
        'title': 'Blender',
        'description': 'Official Blender Lab MCP server over stdio.',
        'tier': 'official',
        'version': '0.4.1',
        'installed': true,
        'runtime_status': 'enabled',
      },
      {
        // No title: the row used to take the entry's name, not its own.
        'name': 'claude-subscription-directsdk',
        'description': 'Experimental model provider on a Claude plan.',
        'tier': 'official',
        'version': '0.5.0',
        'installed': true,
        'runtime_status': 'enabled',
      },
    ],
    'removed': <Object>[],
  };
  return rest;
}

Future<Map<String, dynamic>> _rpc(String method, Map<String, dynamic> p) async {
  switch (method) {
    case 'plugins.manage':
      return {
        'plugins': [
          {
            'name': 'blender',
            'key': 'blender',
            'catalog_name': 'blender',
            'version': '0.4.1',
            'description': 'Connect Hermes to the Blender Lab MCP server.',
            'status': 'enabled',
            'source': 'user',
          },
          {
            'name': _directSdk,
            'key': _directSdk,
            'catalog_name': 'claude-subscription-directsdk',
            'version': '0.3.3',
            'description': 'Drive your Claude subscription (experimental).',
            'status': 'enabled',
            'source': 'user',
          },
        ],
      };
    case 'mcp.servers.status':
      return {'servers': <Object>[]};
    case 'tools.list':
      return {'toolsets': <Object>[]};
  }
  return {};
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// What each plugin row of the tab shows: its key, title and text.
Map<String, String> _rows(WidgetTester tester) => {
  for (final row in tester.widgetList<CapabilityPlainRow>(
    find.byType(CapabilityPlainRow),
  ))
    '${row.key}': '${row.title} | ${row.description}',
};

void main() {
  setUpAll(loadInterFont);

  testWidgets(
    'el nombre, el texto y la clave de una fila de Plugins no cambian al '
    'llegar el catálogo',
    (tester) async {
      final rest = _server();
      await setPhone(tester);
      await tester.pumpWidget(
        spanishApp(
          CapabilitiesScreen(
            repository: repoOf(rest, rpc: _rpc),
            initialTab: ExtensionsTab.plugins,
            searchDebounce: Duration.zero,
          ),
        ),
      );
      await _frames(tester);

      final before = _rows(tester);
      expect(before, hasLength(2));
      expect(find.text('blender'), findsOneWidget);
      expect(find.text(_directSdk), findsOneWidget);
      expect(rest.catalogAsked, isTrue, reason: 'the catalog is on its way');

      rest.release.complete();
      await tester.pumpAndSettle();

      expect(_rows(tester), before);
      expect(find.text('Blender'), findsNothing);
      expect(find.text('claude-subscription-directsdk'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'sin respuesta de plugins.manage, el catálogo no añade filas a Plugins: '
    'una entrada «instalada» que las listas de instalados no tienen no sale',
    (tester) async {
      CapabilitiesSnapshot.enrichmentWait = const Duration(seconds: 2);
      addTearDown(
        () => CapabilitiesSnapshot.enrichmentWait = const Duration(seconds: 15),
      );
      final rest = _server();
      final never = Completer<Map<String, dynamic>>();
      await setPhone(tester);
      await tester.pumpWidget(
        spanishApp(
          CapabilitiesScreen(
            repository: repoOf(
              rest,
              rpc: (method, p) =>
                  method == 'plugins.manage' ? never.future : _rpc(method, p),
            ),
            initialTab: ExtensionsTab.plugins,
            searchDebounce: Duration.zero,
          ),
        ),
      );
      await _frames(tester);
      final before = _rows(tester);
      expect(before, hasLength(2));

      rest.release.complete();
      await _frames(tester);
      expect(_rows(tester), before);
      expect(find.text('claude-subscription-directsdk'), findsNothing);

      // The gateway read gives up: the rows are still the same.
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(_rows(tester), before);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'dos entradas del catálogo que casan con el mismo plugin instalado dan '
    'una sola fila, con una sola clave',
    (tester) async {
      final rest = _server()
        ..gets['dashboard/plugins/hub'] = {
          'plugins': [
            {
              'name': 'blender-exp',
              'version': '0.1.0',
              'description': 'Blender, experimental build.',
              'source': 'user',
              'runtime_status': 'enabled',
              'can_remove': true,
            },
          ],
        }
        ..gets['dashboard/plugins/catalog'] = {
          'entries': [
            for (final (name, title) in const [
              ('blender', 'Blender'),
              ('blender-exp', 'Blender Exp'),
            ])
              {
                'name': name,
                'title': title,
                'description': 'Catalog text of $name.',
                'tier': 'official',
                'version': '0.2.0',
                'installed': true,
                'runtime_status': 'enabled',
              },
          ],
          'removed': <Object>[],
        };
      await setPhone(tester);
      await tester.pumpWidget(
        spanishApp(
          CapabilitiesScreen(
            repository: repoOf(
              rest,
              rpc: (method, p) async => method == 'plugins.manage'
                  ? {
                      'plugins': [
                        {
                          'name': 'blender-exp',
                          'key': 'blender-exp',
                          'catalog_name': 'blender',
                          'version': '0.1.0',
                          'description': 'Blender, experimental build.',
                          'status': 'enabled',
                          'source': 'user',
                        },
                      ],
                    }
                  : _rpc(method, p),
            ),
            initialTab: ExtensionsTab.plugins,
            searchDebounce: Duration.zero,
          ),
        ),
      );
      await _frames(tester);
      final before = _rows(tester);
      expect(before, hasLength(1));

      rest.release.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // The map would fold two rows of one key into one: count them too.
      expect(find.byType(CapabilityPlainRow), findsOneWidget);
      expect(_rows(tester), before);
    },
  );

  testWidgets('la página del Plugin Hub sigue con los títulos del catálogo', (
    tester,
  ) async {
    final rest = _server()..release.complete();
    await setPhone(tester);
    await tester.pumpWidget(
      spanishApp(
        CapabilitiesScreen(
          repository: repoOf(rest, rpc: _rpc),
          initialSegment: CapabilitiesSegment.catalog,
          initialKind: CapabilityKind.plugin,
          searchDebounce: Duration.zero,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Blender'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
