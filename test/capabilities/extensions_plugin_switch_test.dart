// el propietario (7 dic): en Extensiones > Plugins 15 de 23 interruptores estaban
// grises (self-hosted, session-token, default, disk-cleanup, deepinfra,
// fal…) sin decir por qué. No era el servidor: `plugins.manage` toggle acepta
// la clave de un plugin integrado. Era el cliente: la lista REST del hub no
// trae `key`, y las filas que no están en el catálogo nunca recogían la que
// sí trae `plugins.manage` list. Además dos plugins con el mismo nombre
// (`image_gen/fal`, `video_gen/fal`) eran la misma fila, y «not enabled» se
// leía como encendido. Estos tests fijan que esas filas se pueden cambiar con
// su clave y que una fila que no se puede cambiar dice por qué.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/capabilities/capabilities_repository.dart';
import 'package:hermes_android/core/capabilities/capabilities_screen.dart';

import '../support/inter_font.dart';
import 'capabilities_fakes.dart';

/// The REST hub lists two bundled plugins outside the catalog, one of them
/// twice under the same name, without a key (as the real server does).
ScriptedRest _server() {
  final rest = populatedServer();
  rest.gets['dashboard/plugins/hub'] = {
    'plugins': [
      {
        'name': 'weather',
        'runtime_status': 'enabled',
        'source': 'community',
        'can_remove': true,
      },
      {
        'name': 'disk-cleanup',
        'runtime_status': 'inactive',
        'source': 'bundled',
        'description': 'Removes old caches',
      },
      {'name': 'fal', 'runtime_status': 'enabled', 'source': 'bundled'},
      {'name': 'fal', 'runtime_status': 'enabled', 'source': 'bundled'},
    ],
  };
  return rest;
}

List<Map<String, dynamic>> _rows({bool keys = true}) => [
  {
    'name': 'weather',
    if (keys) 'key': 'weather',
    'catalog_name': 'weather',
    'status': 'enabled',
    'source': 'git',
  },
  {
    'name': 'disk-cleanup',
    if (keys) 'key': 'disk-cleanup',
    'status': 'not enabled',
    'source': 'bundled',
  },
  {
    'name': 'fal',
    if (keys) 'key': 'image_gen/fal',
    'status': 'enabled',
    'source': 'bundled',
  },
  {
    'name': 'fal',
    if (keys) 'key': 'video_gen/fal',
    'status': 'enabled',
    'source': 'bundled',
  },
];

final class _Gateway {
  _Gateway({this.keys = true, this.holdList = false});

  final bool keys;
  final bool holdList;
  final listGate = Completer<void>();
  final List<Map<String, dynamic>> toggles = [];

  Future<Map<String, dynamic>> call(
    String method,
    Map<String, dynamic> params,
  ) async {
    if (method != 'plugins.manage') return {};
    if (params['action'] == 'toggle') {
      toggles.add(params);
      return {'ok': true};
    }
    if (holdList) await listGate.future;
    return {'plugins': _rows(keys: keys)};
  }
}

Future<void> _open(
  WidgetTester tester,
  ScriptedRest rest, {
  _Gateway? gateway,
  bool readOnly = false,
  ExtensionsTab tab = ExtensionsTab.plugins,
  bool settle = true,
}) async {
  await setPhone(tester);
  await tester.pumpWidget(
    spanishApp(
      CapabilitiesScreen(
        repository: repoOf(rest, rpc: gateway?.call),
        readOnly: readOnly,
        initialTab: tab,
        searchDebounce: Duration.zero,
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }
}

Finder _switch(String id) => find.byKey(ValueKey('spp-switch-$id'));

bool _on(WidgetTester tester, String id) =>
    tester.widget<Switch>(_switch(id)).value;

bool _enabled(WidgetTester tester, String id) =>
    tester.widget<Switch>(_switch(id)).onChanged != null;

Finder _why(String id, String text) => find.descendant(
  of: find.byKey(ValueKey('cph-row-$id')),
  matching: find.text(text),
);

const _disk = 'plugin:installed:disk-cleanup';
const _falImage = 'plugin:installed:image_gen/fal';
const _falVideo = 'plugin:installed:video_gen/fal';

void main() {
  setUpAll(loadInterFont);

  testWidgets(
    'un plugin integrado fuera del catálogo se puede cambiar con la clave que '
    'da plugins.manage, y «not enabled» se lee apagado',
    (tester) async {
      final gateway = _Gateway();
      await _open(tester, _server(), gateway: gateway);

      expect(_switch(_disk), findsOneWidget);
      expect(_enabled(tester, _disk), isTrue);
      expect(_on(tester, _disk), isFalse);

      await tester.tap(_switch(_disk));
      await tester.pumpAndSettle();

      expect(gateway.toggles, [
        {'action': 'toggle', 'key': 'disk-cleanup', 'enable': true},
      ]);
      expect(_on(tester, _disk), isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'dos plugins con el mismo nombre son dos filas y cada una cambia la suya',
    (tester) async {
      final gateway = _Gateway();
      await _open(tester, _server(), gateway: gateway);

      expect(_switch(_falImage), findsOneWidget);
      expect(_switch(_falVideo), findsOneWidget);
      expect(_enabled(tester, _falVideo), isTrue);

      await tester.tap(_switch(_falVideo));
      await tester.pumpAndSettle();

      expect(gateway.toggles, [
        {'action': 'toggle', 'key': 'video_gen/fal', 'enable': false},
      ]);
      expect(_on(tester, _falVideo), isFalse);
      expect(_on(tester, _falImage), isTrue, reason: 'only its own row');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('sin plugins.manage una fila sin clave no se cambia (contrato de '
      'spp_switch_test: los nombres chocan entre categorías) y dice por qué', (
    tester,
  ) async {
    final rest = _server();
    // No gateway: no key for any row.
    await _open(tester, rest);

    expect(_enabled(tester, _disk), isFalse);
    expect(
      _why(_disk, 'Sin clave del servidor: no se puede cambiar aquí'),
      findsOneWidget,
    );
    // The two REST rows named `fal` stay two rows.
    expect(_switch('plugin:installed:fal'), findsOneWidget);
    expect(_switch('plugin:installed:fal#2'), findsOneWidget);
    expect(rest.mutations, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'mientras plugins.manage no responde, la fila dice que está comprobando',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final gateway = _Gateway(holdList: true);
      await _open(tester, _server(), gateway: gateway, settle: false);

      const id = 'plugin:installed:disk-cleanup';
      expect(_enabled(tester, id), isFalse);
      expect(_why(id, 'Comprobando el estado…'), findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp('disk-cleanup.*Comprobando el estado')),
        findsOneWidget,
      );

      gateway.listGate.complete();
      await tester.pumpAndSettle();
      expect(_why(_disk, 'Comprobando el estado…'), findsNothing);
      expect(_enabled(tester, _disk), isTrue);
      semantics.dispose();
    },
  );

  testWidgets(
    'si el servidor no da la clave, la fila dice que no se puede cambiar aquí',
    (tester) async {
      final gateway = _Gateway(keys: false);
      await _open(tester, _server(), gateway: gateway);

      expect(_enabled(tester, _disk), isFalse);
      expect(
        _why(_disk, 'Sin clave del servidor: no se puede cambiar aquí'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'un integrado que comparte nombre con un plugin de usuario no hereda su '
    '«se puede quitar»',
    (tester) async {
      final rest = _server();
      rest.gets['dashboard/plugins/hub'] = {
        'plugins': [
          {
            'name': 'fal',
            'runtime_status': 'enabled',
            'source': 'user',
            'can_remove': true,
            'description': 'User fal',
          },
          {'name': 'fal', 'runtime_status': 'enabled', 'source': 'bundled'},
        ],
      };
      final gateway = _Gateway();
      await _open(tester, rest, gateway: gateway);
      expect(_switch(_falImage), findsOneWidget);
      // The bundled row of a shared name never borrows the user row's text.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('cph-row-$_falImage')),
          matching: find.textContaining('User fal'),
        ),
        findsNothing,
      );
    },
  );

  test('dos entradas del catálogo que resuelven a la misma fila siguen '
      'instaladas, como antes', () async {
    final rest = _server()
      ..gets['dashboard/plugins/catalog'] = {
        'entries': [
          {'name': 'weather', 'tier': 'community'},
          {'name': 'weather-pro', 'tier': 'community'},
        ],
      };
    final repo = CapabilitiesRepository(
      rest: rest,
      rpc: (method, params) async => {
        'plugins': [
          {
            'name': 'weather-pro',
            'key': 'weather-pro',
            'catalog_name': 'weather',
            'status': 'enabled',
          },
        ],
      },
    );
    final snapshot = await CapabilitiesSnapshot.load(repo);
    for (final name in ['weather', 'weather-pro']) {
      final entry = snapshot.catalog.firstWhere((i) => i.installId == name);
      expect(entry.installed, isTrue, reason: name);
    }
  });

  test('si la lista del hub falla, plugins.manage no saca plugins ocultos ni '
      'desconocidos', () async {
    final rest = _server()
      ..gets['dashboard/plugins/hub'] = Exception('synthetic hub failure');
    final repo = CapabilitiesRepository(
      rest: rest,
      rpc: (method, params) async =>
          method == 'plugins.manage' ? {'plugins': _rows()} : {},
    );
    final snapshot = await CapabilitiesSnapshot.load(repo);
    final names = snapshot.installed.map((i) => i.installedName).toSet();
    expect(names, isNot(contains('disk-cleanup')));
    expect(names, contains('weather'), reason: 'the catalog row stands');
    // Under its installed name, like every row of the tab.
    expect(
      snapshot.installed.singleWhere((i) => i.installedName == 'weather').name,
      'weather',
    );
  });

  testWidgets('una conexión de solo lectura dice por qué no se puede cambiar', (
    tester,
  ) async {
    await _open(
      tester,
      populatedServer(),
      readOnly: true,
      tab: ExtensionsTab.skills,
    );

    const id = 'skill:installed:notes';
    expect(_enabled(tester, id), isFalse);
    expect(_why(id, 'Sin conexión de escritura'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('una fila que sí se puede cambiar no lleva motivo', (
    tester,
  ) async {
    await _open(tester, populatedServer(), tab: ExtensionsTab.skills);
    const id = 'skill:installed:notes';
    expect(_enabled(tester, id), isTrue);
    expect(
      find.byKey(const ValueKey('cph-switch-why-skill:installed:notes')),
      findsNothing,
    );
  });
}
