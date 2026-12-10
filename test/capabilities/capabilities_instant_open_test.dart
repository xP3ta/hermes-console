// Abrir al instante (el propietario, 8 dic: «deberías abrir todo al toque perfecto, no
// las cargas esas»). Extensiones (Skills, Plugins, MCP) y «Conectores»
// guardaban lo último leído solo en memoria (CapabilitiesSnapshotCache), así
// que la primera apertura tras arrancar enseñaba el cargador hasta la primera
// respuesta. Ahora pintan lo último leído de esa instancia y ese perfil
// guardado en el teléfono (ScreenSnapshots, sellado) y leen detrás. Solo se
// guarda lo que pintan las filas y las tarjetas: ni el catálogo, ni el
// comando, la URL o el entorno de un servidor MCP, ni las cuentas. Desktop
// siembra sus servidores locales igual, solo con nombre e interruptor
// (apps/desktop/src/app/capabilities/connectors/data/persist.ts:265-268).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/capabilities/capabilities_repository.dart';
import 'package:hermes_android/core/capabilities/capabilities_screen.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/services/cold_start_store.dart';
import 'package:hermes_android/core/services/connection_manager.dart'
    show DashboardHttpException;
import 'package:hermes_android/core/services/screen_snapshots.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart'
    show TuiGatewayRpcError;
import 'package:hermes_android/core/utils/byte_bounded_lru_cache.dart';

import '../cs1215_cold_start_store_test.dart' show MemoryColdStartStorage;
import 'capabilities_fakes.dart';

SavedConnection _connection(String id, {bool ssh = false}) => SavedConnection(
  id: id,
  label: id,
  host: 'hermes.local',
  port: 8642,
  apiKey: 'key',
  useHttps: true,
  // «Conectores» only: no forges (`gh`/`glab`), which are read live by the
  // agents plugin and are not part of what this page keeps.
  sshGateway: ssh,
);

/// [populatedServer] whose reads wait for [answer] while [held], or fail
/// while [down].
final class _Rest extends ScriptedRest {
  _Rest({this.held = false}) {
    gets.addAll(populatedServer().gets);
  }

  final bool held;
  bool down = false;
  final answer = Completer<void>();

  @override
  Future<Map<String, dynamic>> get(String endpoint) async {
    if (held) await answer.future;
    if (down) throw const DashboardHttpException(503);
    return super.get(endpoint);
  }
}

/// The Nous apps: Notion connected; held until [answer] while [held];
/// every `connectors.*` fails while [down].
final class _Hosted {
  _Hosted({this.held = false});

  final bool held;
  bool down = false;
  final answer = Completer<void>();

  Future<Map<String, dynamic>> call(
    String method,
    Map<String, dynamic> params,
  ) async {
    if (held) await answer.future;
    if (down && method.startsWith('connectors.')) {
      throw TuiGatewayRpcError(method, 'synthetic: unreachable', code: -32000);
    }
    switch (method) {
      case 'connectors.list':
        return {
          'available': true,
          'connectors': [
            {
              'connector': 'notion',
              'connected': true,
              'enabled': true,
              'connection_status': 'connected',
            },
          ],
        };
      case 'connectors.catalog':
        return {
          'connectors': [
            {
              'slug': 'notion',
              'name': 'Notion',
              'description': 'Docs',
              'category': 'docs',
            },
          ],
        };
      case 'connectors.accounts':
        return {
          'accounts': [
            {'connector': 'notion', 'connection_id': 'conn-secret-id-77'},
          ],
        };
    }
    throw TuiGatewayRpcError(method, 'nope', code: -32601);
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 30; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

const _arxiv = ValueKey('cph-row-skill:official:official/research/arxiv');
const _loading = ValueKey('cph-loading');

void main() {
  late MemoryColdStartStorage disk;

  setUp(() => disk = MemoryColdStartStorage());
  tearDown(() => ScreenSnapshots.store = null);

  // Made inside each test, so its queue runs in the test's (fake) zone.
  void launch() => ScreenSnapshots.store = ColdStartStore(storage: disk);

  // A new memory cache per opening: a relaunch keeps nothing in memory.
  Widget extensions(
    CapabilitiesRest rest, {
    String connection = 'c1',
    String profile = '',
    ExtensionsTab tab = ExtensionsTab.skills,
  }) => spanishApp(
    CapabilitiesScreen(
      repository: CapabilitiesRepository(
        rest: rest,
        profile: profile,
        sleep: (_) async {},
        actionPollInterval: Duration.zero,
      ),
      connection: _connection(connection),
      snapshotCache: CapabilitiesSnapshotCache(),
      snapshotKey: 'k',
      searchDebounce: Duration.zero,
      initialTab: tab,
    ),
  );

  Widget connectors(
    _Hosted hosted, {
    String connection = 'c1',
    String profile = '',
  }) => spanishApp(
    CapabilitiesScreen(
      repository: CapabilitiesRepository(
        rest: populatedServer(),
        rpc: hosted.call,
        profile: profile,
        sleep: (_) async {},
        actionPollInterval: Duration.zero,
      ),
      connection: _connection(connection, ssh: true),
      connectorsOnly: true,
      snapshotCache: CapabilitiesSnapshotCache(),
      snapshotKey: 'k|connectors',
      searchDebounce: Duration.zero,
    ),
  );

  /// Nothing in memory, the phone's snapshots warmed as launch does.
  Future<void> relaunch(
    WidgetTester tester, {
    String connection = 'c1',
    String profile = 'default',
  }) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester);
    PrivateRenderCaches.clearAll();
    launch();
    unawaited(
      ScreenSnapshots.store!.warmScreens(
        connectionId: connection,
        profile: profile,
      ),
    );
    await _settle(tester);
  }

  /// One opening of Extensions whose read landed, then a relaunch.
  Future<void> readThenRelaunch(
    WidgetTester tester, {
    String connection = 'c1',
    String profile = 'default',
  }) async {
    launch();
    await tester.pumpWidget(extensions(_Rest()));
    await _settle(tester);
    expect(find.byKey(_arxiv), findsOneWidget);
    await relaunch(tester, connection: connection, profile: profile);
  }

  /// The kept payload of [screen] as stored, or null.
  String? stored(String screen) {
    for (final value in disk.values.values) {
      if (value.contains('"k":"$screen"')) return value;
    }
    return null;
  }

  group('Extensiones', () {
    testWidgets('la primera vez tras arrancar, Skills, Plugins y MCP pintan '
        'lo último leído en el primer frame, sin cargador, con la lectura '
        'pendiente; la lectura lo sustituye', (tester) async {
      await setPhone(tester);
      await readThenRelaunch(tester);
      final rest = _Rest(held: true);
      // Live, the hand-made skill is gone: the kept row must go with it.
      (rest.gets['skills'] as List).removeLast();
      await tester.pumpWidget(extensions(rest));
      expect(find.byKey(_loading), findsNothing);
      expect(find.byKey(_arxiv), findsOneWidget);
      expect(
        find.byKey(const ValueKey('cph-row-skill:installed:notes')),
        findsOneWidget,
      );
      // Painted, not acted on: a switch waits for the read.
      final kept = tester.widget<Switch>(
        find.byKey(
          const ValueKey('spp-switch-skill:official:official/research/arxiv'),
        ),
      );
      expect(kept.onChanged, isNull);

      await tester.tap(find.byKey(const ValueKey('exu-tab-plugins')));
      await tester.pump();
      expect(find.byKey(_loading), findsNothing);
      expect(find.text('weather'), findsWidgets);

      await tester.tap(find.byKey(const ValueKey('exu-tab-mcp')));
      await tester.pump();
      expect(find.byKey(_loading), findsNothing);
      expect(
        find.byKey(const ValueKey('cph-row-mcp:server:docs')),
        findsOneWidget,
      );

      rest.answer.complete();
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('exu-tab-skills')));
      await _settle(tester);
      expect(find.byKey(_arxiv), findsOneWidget);
      expect(
        find.byKey(const ValueKey('cph-row-skill:installed:notes')),
        findsNothing,
      );
    });

    testWidgets('si la primera lectura falla, se ve su error como antes: lo '
        'guardado no prueba que el servidor responda', (tester) async {
      await setPhone(tester);
      await readThenRelaunch(tester);
      await tester.pumpWidget(extensions(_Rest()..down = true));
      expect(find.byKey(_arxiv), findsOneWidget);
      await _settle(tester);
      expect(find.byKey(_arxiv), findsNothing);
      expect(find.byKey(const ValueKey('cph-error')), findsOneWidget);
      expect(find.byKey(const ValueKey('cph-stale')), findsNothing);
    });

    testWidgets('un refresco fallido tras una lectura buena conserva las '
        'filas y lo dice', (tester) async {
      await setPhone(tester);
      launch();
      final rest = _Rest();
      await tester.pumpWidget(extensions(rest));
      await _settle(tester);
      expect(find.byKey(_arxiv), findsOneWidget);
      expect(find.byKey(const ValueKey('cph-stale')), findsNothing);

      rest.down = true;
      unawaited(
        tester
            .state<RefreshIndicatorState>(find.byType(RefreshIndicator).first)
            .show(),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await _settle(tester);
      expect(find.byKey(_arxiv), findsOneWidget);
      expect(find.byKey(const ValueKey('cph-stale')), findsOneWidget);
      expect(find.byKey(const ValueKey('cph-error')), findsNothing);
    });

    testWidgets('no cruza: lo guardado de otro perfil o de otra instancia no '
        'se pinta', (tester) async {
      await setPhone(tester);
      await readThenRelaunch(tester);
      // Another profile of the same instance.
      final research = _Rest(held: true);
      await tester.pumpWidget(extensions(research, profile: 'research'));
      expect(find.byKey(_arxiv), findsNothing);
      expect(find.byKey(_loading), findsOneWidget);
      await _settle(tester);
      expect(find.byKey(_arxiv), findsNothing);
      expect(find.byKey(_loading), findsOneWidget);
      research.answer.complete();
      await _settle(tester);

      // Another instance, same profile.
      await relaunch(tester, connection: 'c2');
      final other = _Rest(held: true);
      await tester.pumpWidget(extensions(other, connection: 'c2'));
      expect(find.byKey(_arxiv), findsNothing);
      expect(find.byKey(_loading), findsOneWidget);
      await _settle(tester);
      expect(find.byKey(_arxiv), findsNothing);
      expect(find.byKey(_loading), findsOneWidget);
      other.answer.complete();
      await _settle(tester);

      // Its own instance and profile do paint what they kept.
      await relaunch(tester);
      final own = _Rest(held: true);
      await tester.pumpWidget(extensions(own));
      expect(find.byKey(_loading), findsNothing);
      expect(find.byKey(_arxiv), findsOneWidget);
      own.answer.complete();
      await _settle(tester);
    });

    testWidgets('se guarda solo lo que se pinta: ni el catálogo, ni el '
        'comando, la URL, los argumentos o el entorno de MCP, ni claves o '
        'rutas en las descripciones', (tester) async {
      await setPhone(tester);
      launch();
      final rest = _Rest()
        ..gets['skills'] = [
          {
            'name': 'arxiv',
            'description': 'Search papers',
            'enabled': true,
            'provenance': 'hub',
          },
          {
            'name': 'leaky',
            'description':
                'Uses sk-secret-desc-123 from /home/me/secret-dir/notes',
            'enabled': true,
            'provenance': 'agent',
          },
        ]
        ..gets['dashboard/plugins/hub'] = {
          'plugins': [
            {
              'name': 'weather',
              'runtime_status': 'enabled',
              'source': 'https://git.example.com/w?token=origin-secret',
              'can_remove': true,
            },
          ],
        }
        ..gets['mcp/servers'] = {
          'servers': [
            {
              'name': 'docs',
              'transport': 'http',
              'url': 'https://mcp.example.com/docs?token=abc-url-secret',
              'enabled': true,
              'auth': 'header',
              'headers': {'Authorization': 'Bearer hdr-secret-42'},
              'env': {'API_KEY': 'sk-secret-123'},
            },
            {
              'name': 'local',
              'transport': 'stdio',
              'command': '/home/me/bin/mcp-local',
              'args': ['--api-key', 'sk-arg-secret-9'],
              'enabled': true,
            },
          ],
        }
        ..gets['mcp/catalog'] = {
          'entries': [
            {
              'name': 'github-mcp',
              'description': 'Catalog only entry',
              'install_url': 'https://git.example.com/x?token=install-secret',
              'required_env': [
                {'name': 'CATALOG_SECRET_ENV', 'prompt': 'Token'},
              ],
            },
          ],
        };
      await tester.pumpWidget(extensions(rest));
      await _settle(tester);
      expect(find.byKey(_arxiv), findsOneWidget);

      final payload = stored('extensions');
      expect(payload, isNotNull);
      // What the rows paint is there.
      expect(payload, contains('arxiv'));
      expect(payload, contains('weather'));
      expect(payload, contains('"docs"'));
      expect(payload, contains('leaky'));
      for (final secret in [
        'sk-secret-desc-123',
        'secret-dir',
        'origin-secret',
        'git.example.com',
        'abc-url-secret',
        'mcp.example.com',
        'hdr-secret-42',
        'sk-secret-123',
        'API_KEY',
        'sk-arg-secret-9',
        'mcp-local',
        'install-secret',
        'CATALOG_SECRET_ENV',
        'WEATHER_KEY',
        // The catalog: a skill only the hub lists, an MCP catalog entry.
        'official/devops/docker',
        'Manage containers',
        'github-mcp',
      ]) {
        expect(payload, isNot(contains(secret)), reason: 'kept: $secret');
      }
    });

    testWidgets('quinientas skills con descripciones largas caben: se guardan '
        'y se pintan tras arrancar', (tester) async {
      await setPhone(tester);
      launch();
      final long = List.filled(60, 'Descripción áéíóú larga ').join();
      final rest = _Rest()
        ..gets['skills'] = [
          for (var i = 0; i < 500; i++)
            {
              'name': 'skill-$i-con-nombre-largo',
              'description': '$i $long',
              'category': 'research',
              'enabled': i.isEven,
              'provenance': i % 3 == 0 ? 'hub' : 'agent',
            },
        ];
      await tester.pumpWidget(extensions(rest));
      await _settle(tester);
      final payload = stored('extensions');
      expect(payload, isNotNull);
      final bytes = utf8.encode(payload!).length;
      debugPrint('[medida] extensions 500 skills: $bytes bytes');
      expect(bytes, lessThanOrEqualTo(ColdStartStore.maxScreenBytes));

      await relaunch(tester);
      final held = _Rest(held: true);
      await tester.pumpWidget(extensions(held));
      expect(find.byKey(_loading), findsNothing);
      expect(
        find.byKey(
          const ValueKey('cph-row-skill:installed:skill-0-con-nombre-largo'),
        ),
        findsOneWidget,
      );
      held.answer.complete();
      await _settle(tester);
    });

    testWidgets('mil skills: las descripciones se acortan y lo guardado sigue '
        'cabiendo', (tester) async {
      await setPhone(tester);
      launch();
      final long = List.filled(60, 'Descripción áéíóú larga ').join();
      final rest = _Rest()
        ..gets['skills'] = [
          for (var i = 0; i < 1000; i++)
            {
              'name': 'skill-$i-con-nombre-largo',
              'description': '$i $long',
              'enabled': true,
              'provenance': 'agent',
            },
        ];
      await tester.pumpWidget(extensions(rest));
      await _settle(tester);
      final payload = stored('extensions');
      expect(payload, isNotNull);
      final bytes = utf8.encode(payload!).length;
      debugPrint('[medida] extensions 1000 skills: $bytes bytes');
      expect(bytes, lessThanOrEqualTo(ColdStartStore.maxScreenBytes));
      // Shortened: what 200 characters would keep is not there.
      expect(payload, contains('skill-999-con-nombre-largo'));
      expect(payload, isNot(contains(long.substring(0, 100))));
    });
  });

  group('Conectores', () {
    Future<void> readThenRelaunchConnectors(WidgetTester tester) async {
      launch();
      await tester.pumpWidget(connectors(_Hosted()));
      await _settle(tester);
      expect(find.text('Notion'), findsWidgets);
      await relaunch(tester);
    }

    testWidgets('la primera vez tras arrancar, el primer frame enseña las '
        'tarjetas guardadas, sin cargador, con connectors.* pendiente', (
      tester,
    ) async {
      await setPhone(tester);
      await readThenRelaunchConnectors(tester);
      final hosted = _Hosted(held: true);
      await tester.pumpWidget(connectors(hosted));
      expect(find.byKey(_loading), findsNothing);
      expect(find.text('Notion'), findsWidgets);
      hosted.answer.complete();
      await _settle(tester);
      expect(find.text('Notion'), findsWidgets);
    });

    testWidgets('si la primera lectura falla, se ve su aviso como antes', (
      tester,
    ) async {
      await setPhone(tester);
      await readThenRelaunchConnectors(tester);
      await tester.pumpWidget(connectors(_Hosted()..down = true));
      expect(find.text('Notion'), findsWidgets);
      await _settle(tester);
      expect(find.byKey(const ValueKey('cph-accounts-note')), findsOneWidget);
      expect(find.byKey(const ValueKey('cph-accounts-stale')), findsNothing);
      expect(find.text('Notion'), findsNothing);
    });

    testWidgets('no cruza: las tarjetas guardadas de otro perfil o de otra '
        'instancia no se pintan', (tester) async {
      await setPhone(tester);
      await readThenRelaunchConnectors(tester);
      final research = _Hosted(held: true);
      await tester.pumpWidget(connectors(research, profile: 'research'));
      await _settle(tester);
      expect(find.text('Notion'), findsNothing);
      expect(find.byKey(_loading), findsOneWidget);
      research.answer.complete();
      await _settle(tester);

      await relaunch(tester, connection: 'c2');
      final hosted = _Hosted(held: true);
      await tester.pumpWidget(connectors(hosted, connection: 'c2'));
      await _settle(tester);
      expect(find.text('Notion'), findsNothing);
      expect(find.byKey(_loading), findsOneWidget);
      hosted.answer.complete();
      await _settle(tester);

      // Its own instance and profile do paint what they kept.
      await relaunch(tester);
      final own = _Hosted(held: true);
      await tester.pumpWidget(connectors(own));
      expect(find.byKey(_loading), findsNothing);
      expect(find.text('Notion'), findsWidgets);
      own.answer.complete();
      await _settle(tester);
    });

    testWidgets('se guarda solo lo que pintan las tarjetas: ni la categoría '
        'ni las cuentas', (tester) async {
      await setPhone(tester);
      launch();
      await tester.pumpWidget(connectors(_Hosted()));
      await _settle(tester);
      final payload = stored('connectors');
      expect(payload, isNotNull);
      expect(payload, contains('Notion'));
      expect(payload, isNot(contains('conn-secret-id-77')));
      expect(payload, isNot(contains('"docs"')));
    });
  });
}
