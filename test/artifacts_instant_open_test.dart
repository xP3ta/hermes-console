// Abrir al instante (el propietario, 8 dic: «deberías abrir todo al toque perfecto, no
// las cargas esas»). «Artefactos» (y su «Galería») enseñaba «Indexando…» en
// la primera apertura tras arrancar: lo leído solo vivía en memoria. Ahora
// pinta la última lista de esa instancia y ese perfil guardada en el teléfono
// (ScreenSnapshots, sellado) y la lectura refresca detrás; actualizar ya no
// vacía la lista y un refresco fallido tras una lectura confirmada la
// conserva con un aviso. Desktop vacía la lista al fallar
// (apps/desktop/src/app/artifacts/index.tsx:174-175) y enseña su cargador en
// cada apertura (:118, :352-353).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/artifacts_screen.dart';
import 'package:hermes_android/core/screens/gallery_screen.dart';
import 'package:hermes_android/core/services/chat_content_extractor.dart';
import 'package:hermes_android/core/services/cold_start_store.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/global_artifacts.dart';
import 'package:hermes_android/core/services/screen_snapshots.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/utils/byte_bounded_lru_cache.dart';
import 'package:hermes_android/core/utils/session_title.dart';
import 'package:hermes_android/core/widgets/console_loader.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cs1215_cold_start_store_test.dart' show MemoryColdStartStorage;
import 'support/fake_global_artifacts_source.dart';

SavedConnection _connection(String id) => SavedConnection(
  id: id,
  label: 'Artifacts QA',
  host: '127.0.0.1',
  port: 8642,
  apiKey: 'test-only',
);

/// One conversation with one file named [name] (an image with [image]);
/// the listing waits for [answer] while [held], or fails while [down].
final class _Source extends FakeGlobalArtifactsSource {
  _Source(String name, {this.held = false, bool image = false})
    : super(
        [fakeArtifactSession('s0', at: 2000)],
        {
          's0': [fakeMediaRow('/out/$name.${image ? 'png' : 'pdf'}', ts: 2000)],
        },
      );

  final bool held;
  bool down = false;
  final answer = Completer<void>();

  @override
  Future<List<Session>> recentSessions(int limit) async {
    if (held) await answer.future;
    if (down) throw StateError('synthetic: list down');
    return super.recentSessions(limit);
  }
}

Finder _row(String name) =>
    find.byKey(ValueKey('sa1215-item-s0:/out/$name.pdf'));

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
}

void main() {
  late MemoryColdStartStorage disk;

  setUp(() {
    disk = MemoryColdStartStorage();
    SharedPreferences.setMockInitialValues({});
    GlobalArtifactsController.clearMemory();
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

  Widget app(Widget home) => MaterialApp(
    locale: const Locale('es'),
    localizationsDelegates: Strings.localizationsDelegates,
    supportedLocales: Strings.supportedLocales,
    theme: AppTheme.fromId('dark'),
    home: home,
  );

  Future<void> open(
    WidgetTester tester,
    ConnectionManager manager,
    _Source source, {
    String connection = 'c1',
  }) => tester.pumpWidget(
    app(
      ArtifactsScreen(
        connection: _connection(connection),
        connManager: manager,
        source: source,
        openChat: (_, _) {},
      ),
    ),
  );

  /// One opening whose read landed, then a relaunch: nothing in memory,
  /// the phone's snapshots warmed as launch does.
  Future<void> readThenRelaunch(
    WidgetTester tester,
    ConnectionManager manager, {
    String profile = 'default',
    bool image = false,
  }) async {
    launch();
    await open(tester, manager, _Source('old', image: image));
    await _settle(tester);
    expect(
      image
          ? find.byKey(const ValueKey('sa1215-item-s0:/out/old.png'))
          : _row('old'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester);
    PrivateRenderCaches.clearAll();
    launch();
    unawaited(
      ScreenSnapshots.store!.warmScreens(connectionId: 'c1', profile: profile),
    );
    await _settle(tester);
  }

  testWidgets('la primera vez tras arrancar, el primer frame enseña los '
      'últimos artefactos, sin cargador, con la lista pendiente', (
    tester,
  ) async {
    final connManager = await manager('default');
    await readThenRelaunch(tester, connManager);
    final source = _Source('new', held: true);
    await open(tester, connManager, source);
    expect(_row('old'), findsOneWidget);
    expect(find.byType(ConsoleLoader), findsNothing);
    expect(find.byKey(const ValueKey('artifacts-failed')), findsNothing);
    await _settle(tester);
    // Still pending: the kept list stays, a thin line says it refreshes.
    expect(_row('old'), findsOneWidget);
    expect(find.byKey(const ValueKey('artifacts-refreshing')), findsOneWidget);
    expect(find.byType(ConsoleLoader), findsNothing);

    source.answer.complete();
    await _settle(tester);
    expect(_row('new'), findsOneWidget);
    expect(_row('old'), findsNothing);
    expect(find.byKey(const ValueKey('artifacts-refreshing')), findsNothing);
  });

  testWidgets('si la primera lectura falla, se ve su error como antes: lo '
      'guardado no prueba que el servidor responda', (tester) async {
    final connManager = await manager('default');
    await readThenRelaunch(tester, connManager);
    await open(tester, connManager, _Source('new')..down = true);
    expect(_row('old'), findsOneWidget);
    await _settle(tester);
    expect(_row('old'), findsNothing);
    expect(find.byKey(const ValueKey('artifacts-failed')), findsOneWidget);
    expect(find.byKey(const ValueKey('artifacts-stale')), findsNothing);
  });

  testWidgets('no cruza: los artefactos guardados de otro perfil o de otra '
      'instancia no se pintan', (tester) async {
    final connManager = await manager('research');
    await readThenRelaunch(tester, connManager, profile: 'research');
    await connManager.setActiveProfile('c1', 'default');
    await open(tester, connManager, _Source('new', held: true));
    await _settle(tester);
    expect(_row('old'), findsNothing);
    expect(find.byKey(const ValueKey('artifacts-progress')), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await connManager.setActiveProfile('c1', 'research');
    await open(
      tester,
      connManager,
      _Source('new', held: true),
      connection: 'c2',
    );
    await _settle(tester);
    expect(_row('old'), findsNothing);
    expect(find.byKey(const ValueKey('artifacts-progress')), findsOneWidget);
  });

  testWidgets('actualizar no vacía la lista mientras lee, y un refresco '
      'fallido tras una lectura confirmada la conserva con un aviso', (
    tester,
  ) async {
    final connManager = await manager('default');
    launch();
    final source = _Source('old');
    await open(tester, connManager, source);
    await _settle(tester);
    expect(_row('old'), findsOneWidget);

    source.gate = Completer<void>();
    await tester.tap(find.byKey(const ValueKey('artifacts-refresh')));
    await _settle(tester);
    expect(_row('old'), findsOneWidget);
    expect(find.byKey(const ValueKey('artifacts-refreshing')), findsOneWidget);
    source.gate!.complete();
    source.gate = null;
    await _settle(tester);
    expect(_row('old'), findsOneWidget);

    source.listFails = true;
    await tester.tap(find.byKey(const ValueKey('artifacts-refresh')));
    await _settle(tester);
    expect(_row('old'), findsOneWidget);
    expect(find.byKey(const ValueKey('artifacts-failed')), findsNothing);
    expect(find.byKey(const ValueKey('artifacts-stale')), findsOneWidget);
    expect(
      find.text(
        'No se pudo actualizar — se muestra el último estado conocido.',
      ),
      findsOneWidget,
    );

    source.listFails = false;
    await tester.tap(find.byKey(const ValueKey('artifacts-refresh')));
    await _settle(tester);
    expect(find.byKey(const ValueKey('artifacts-stale')), findsNothing);
  });

  testWidgets('la Galería también abre con las últimas imágenes tras '
      'arrancar', (tester) async {
    final connManager = await manager('default');
    await readThenRelaunch(tester, connManager, image: true);
    final source = _Source('new', held: true, image: true);
    await tester.pumpWidget(
      app(
        GalleryScreen(
          connection: _connection('c1'),
          connManager: connManager,
          source: source,
          openChat: (_, _) {},
        ),
      ),
    );
    expect(
      find.byKey(const ValueKey('gallery-tile-s0:/out/old.png')),
      findsOneWidget,
    );
    // Thumbnails load lazily; the read's own progress is not shown.
    expect(find.byKey(const ValueKey('gallery-progress')), findsNothing);
    expect(find.byKey(const ValueKey('gallery-failed')), findsNothing);
    source.answer.complete();
    await _settle(tester);
    expect(
      find.byKey(const ValueKey('gallery-tile-s0:/out/new.png')),
      findsOneWidget,
    );
  });

  testWidgets('la Galería abierta desde Artefactos mientras lee enseña lo '
      'guardado, no un «Aún no hay imágenes» falso', (tester) async {
    final connManager = await manager('default');
    await readThenRelaunch(tester, connManager, image: true);
    final source = _Source('new', held: true, image: true);
    await open(tester, connManager, source);
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('artifacts-gallery')));
    await _settle(tester);
    expect(
      find.byKey(const ValueKey('gallery-tile-s0:/out/old.png')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('gallery-empty')), findsNothing);
    source.answer.complete();
    await _settle(tester);
    expect(
      find.byKey(const ValueKey('gallery-tile-s0:/out/new.png')),
      findsOneWidget,
    );
  });

  group('lo guardado', () {
    GlobalArtifact artifact(
      String value, {
      Session? session,
      ChatContentKind kind = ChatContentKind.file,
      int? ms,
    }) => GlobalArtifact(
      item: ChatContentItem(
        kind: kind,
        value: value,
        href: value.startsWith('/') ? Uri.file(value).toString() : value,
        label: value.split('/').last,
        timestamp: ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms),
      ),
      session: session ?? fakeArtifactSession('s0'),
    );

    test('solo lleva lo que pinta la fila: ni el texto de los mensajes ni '
        'enlaces que puedan llevar credenciales', () {
      final session = Session.tryParse({
        'id': 'mob-1',
        'title': 'Untitled',
        // The row's title is its first six words; the rest is the body.
        'preview':
            'Hola equipo revisa esto ahora mismo CUERPO-PRIVADO del '
            'mensaje entero',
        'profile': 'work',
        'source': 'mobile',
        'message_count': 4,
        'started_at': 1000,
      })!;
      final kept = encodeKeptArtifacts([
        artifact('/out/a.pdf', session: session, ms: 5000),
        artifact(
          'https://bucket.example/x.png?X-Amz-Signature=SECRETO',
          kind: ChatContentKind.image,
        ),
        artifact(
          'https://user:CLAVE@example.com/a',
          kind: ChatContentKind.link,
        ),
        artifact(
          'https://example.com/cb#access_token=TOKEN',
          kind: ChatContentKind.link,
        ),
        artifact('data:image/png;base64,AAAABBBB', kind: ChatContentKind.image),
        artifact('https://example.com/doc', kind: ChatContentKind.link),
      ]);
      final bytes = jsonEncode(kept);
      for (final secret in [
        'CUERPO-PRIVADO',
        'del mensaje entero',
        'SECRETO',
        'CLAVE',
        'TOKEN',
        'base64',
      ]) {
        expect(bytes, isNot(contains(secret)));
      }
      final back = decodeKeptArtifacts(jsonDecode(bytes))!;
      expect(
        [for (final a in back) a.item.value],
        ['/out/a.pdf', 'https://example.com/doc'],
      );
      final first = back.first;
      expect(first.item.href, 'file:///out/a.pdf');
      expect(first.item.timestamp, DateTime.fromMillisecondsSinceEpoch(5000));
      expect(first.session.id, 'mob-1');
      expect(first.session.profile, 'work');
      // A chat opened from a kept row is not taken for an unsent draft.
      expect(first.session.isUnpersistedMobileDraft, isFalse);
    });

    testWidgets('el título que se pinta es el mismo, también los genéricos', (
      tester,
    ) async {
      late Strings strings;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
          localizationsDelegates: Strings.localizationsDelegates,
          supportedLocales: Strings.supportedLocales,
          home: Builder(
            builder: (context) {
              strings = Strings.of(context);
              return const SizedBox();
            },
          ),
        ),
      );
      final sessions = [
        Session.tryParse({'id': 'a', 'title': 'Informe trimestral'})!,
        Session.tryParse({
          'id': 'b',
          'title': 'Untitled',
          'preview': 'Prepara el informe de ventas de marzo por favor',
        })!,
        Session.tryParse({
          'id': 'c',
          'title': 'work kanban task t_123',
          'preview': 'work kanban task t_123',
        })!,
        Session.tryParse({'id': 'cron_1_2', 'title': 'Untitled'})!,
        Session.tryParse({
          'id': 'e',
          'title': '[IMPORTANT: internal]',
          'preview': '',
        })!,
      ];
      final back = decodeKeptArtifacts(
        jsonDecode(
          jsonEncode(
            encodeKeptArtifacts([
              for (final s in sessions)
                artifact('/out/${s.id}.pdf', session: s),
            ]),
          ),
        ),
      )!;
      expect(
        [for (final a in back) localizedSessionTitle(strings, a.session)],
        [for (final s in sessions) localizedSessionTitle(strings, s)],
      );
      // A chat opened from a kept row still names its Kanban task.
      expect(back[2].session.title, 'work kanban task t_123');
      expect(
        jsonEncode(
          encodeKeptArtifacts([artifact('/out/b.pdf', session: sessions[1])]),
        ),
        isNot(contains('por favor')),
      );
    });

    test('como mucho las 300 más nuevas y 200 KB, medido con rutas largas', () {
      final sessions = [
        for (var s = 0; s < 30; s++)
          Session.tryParse({
            'id': '20261208_101500_${'a' * 8}$s',
            'title': 'Revisión del despliegue de la semana $s con el equipo',
            'profile': 'profile-$s',
            'source': 'cli',
            'message_count': 120,
            'started_at': 1765000000 + s,
            'last_active': 1765100000 + s,
          })!,
      ];
      final many = [
        for (var i = 0; i < 3000; i++)
          artifact(
            '/home/operator/projects/hermes-console/outputs/2026/12/'
            'release-candidate-$i/screenshots/pantalla-de-ajustes-$i.png',
            session: sessions[i % 30],
            kind: ChatContentKind.image,
            ms: 1765000000000 - i,
          ),
      ];
      final kept = encodeKeptArtifacts(many)! as Map;
      final size = utf8.encode(jsonEncode(kept)).length;
      expect((kept['rows'] as List).length, lessThanOrEqualTo(300));
      expect(size, lessThanOrEqualTo(keptArtifactBytes));
      expect(size, lessThan(ColdStartStore.maxScreenBytes));
      // The newest are the ones kept.
      final back = decodeKeptArtifacts(jsonDecode(jsonEncode(kept)))!;
      expect(back.first.item.value, many.first.item.value);
      // Measured: 300 rows, 103 503 bytes.
      expect(back, hasLength(300));
    });
  });
}
