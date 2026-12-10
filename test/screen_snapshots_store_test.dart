// Abrir al instante (el propietario, 8 dic: «deberías abrir todo al toque perfecto, no
// las cargas esas»). Cada pantalla guarda lo último que leyó en el almacén
// sellado de la lista de Conversaciones (ColdStartStore), para pintarlo al
// abrir, también la primera vez tras arrancar. Lo que se prueba aquí es el
// almacén: por instancia, perfil y servidor (nunca cruza), con tope por
// pantalla y en total (sale lo guardado hace más), caducidad, apagado con la
// caché de listas, y lo borran «Borrar caché» y olvidar la instancia.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/services/app_lock_sensitive_read_fence.dart';
import 'package:hermes_android/core/services/cache_settings.dart';
import 'package:hermes_android/core/services/cold_start_store.dart';
import 'package:hermes_android/core/services/sealed_local_files.dart';
import 'package:hermes_android/core/services/screen_snapshots.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cs1215_cold_start_store_test.dart' show MemoryColdStartStorage;

const _kind = ScreenSnapshotKind<List<String>>(
  'demo',
  encode: _encode,
  decode: _decode,
);

Object? _encode(List<String> rows) => rows;
Object? _encodeNullable(List<String>? rows) => rows;
List<String>? _decode(Object? json) =>
    json is List ? [for (final row in json) '$row'] : null;

SavedConnection _connection(String id, {String host = 'hermes.local'}) =>
    SavedConnection(
      id: id,
      label: id,
      host: host,
      port: 8642,
      apiKey: 'key',
      useHttps: true,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => ScreenSnapshots.store = null);

  Future<void> save(
    SavedConnection connection,
    String profile,
    List<String> rows, {
    String scope = '',
  }) async {
    ScreenSnapshots.save(_kind, connection, profile, rows, scope: scope);
    // The save is queued behind the store's own work.
    await ScreenSnapshots.store!.loadScreen(
      'flush',
      connectionId: '-',
      profile: '-',
      endpoint: '-',
    );
  }

  test('lo guardado se pinta en el siguiente proceso tras calentar el '
      'ámbito, y antes de calentarlo no', () async {
    final storage = MemoryColdStartStorage();
    final a = _connection('a');
    ScreenSnapshots.store = ColdStartStore(storage: storage);
    await save(a, 'default', ['uno', 'dos']);
    expect(ScreenSnapshots.peek(_kind, a, 'default'), ['uno', 'dos']);

    // Another process over the same disk.
    final next = ScreenSnapshots.store = ColdStartStore(storage: storage);
    expect(ScreenSnapshots.peek(_kind, a, 'default'), isNull);
    await next.warmScreens(connectionId: 'a', profile: 'default');
    expect(ScreenSnapshots.peek(_kind, a, 'default'), ['uno', 'dos']);
    expect(await ScreenSnapshots.load(_kind, a, 'default'), ['uno', 'dos']);
  });

  test('no cruza: otro perfil, otra instancia, otro servidor bajo la misma '
      'instancia u otro ámbito no ven lo guardado', () async {
    final storage = MemoryColdStartStorage();
    ScreenSnapshots.store = ColdStartStore(storage: storage);
    final a = _connection('a');
    await save(a, 'research', ['de research']);
    await save(a, 'default', ['de default'], scope: '/repo/uno');

    expect(ScreenSnapshots.peek(_kind, a, 'default'), isNull);
    expect(ScreenSnapshots.peek(_kind, a, 'research'), ['de research']);
    expect(ScreenSnapshots.peek(_kind, _connection('b'), 'research'), isNull);
    expect(
      ScreenSnapshots.peek(
        _kind,
        _connection('a', host: 'otro.local'),
        'research',
      ),
      isNull,
    );
    expect(
      ScreenSnapshots.peek(_kind, a, 'default', scope: '/repo/dos'),
      isNull,
    );
    expect(ScreenSnapshots.peek(_kind, a, 'default', scope: '/repo/uno'), [
      'de default',
    ]);
    // After a relaunch too.
    final next = ScreenSnapshots.store = ColdStartStore(storage: storage);
    await next.warmScreens(connectionId: 'b', profile: 'research');
    await next.warmScreens(connectionId: 'a', profile: 'default');
    expect(ScreenSnapshots.peek(_kind, a, 'research'), isNull);
    expect(
      await ScreenSnapshots.load(_kind, _connection('b'), 'research'),
      isNull,
    );
    expect(
      await ScreenSnapshots.load(
        _kind,
        _connection('a', host: 'otro.local'),
        'research',
      ),
      isNull,
    );
  });

  test(
    'tope en total: guardar una más saca la guardada hace más; una '
    'lectura más grande que su tope no se guarda y borra la anterior',
    () async {
      final storage = MemoryColdStartStorage();
      final store = ScreenSnapshots.store = ColdStartStore(storage: storage);
      final a = _connection('a');
      for (var i = 0; i <= ColdStartStore.maxScreenSnapshots; i++) {
        await save(a, 'default', ['fila $i'], scope: 'ambito$i');
      }
      expect(
        storage.values.keys.where((k) => k.startsWith('cold_start_screen_v1.')),
        hasLength(ColdStartStore.maxScreenSnapshots),
      );
      expect(
        await ScreenSnapshots.load(_kind, a, 'default', scope: 'ambito0'),
        isNull,
      );
      expect(
        await ScreenSnapshots.load(_kind, a, 'default', scope: 'ambito1'),
        ['fila 1'],
      );

      const small = ScreenSnapshotKind<List<String>>(
        'demo',
        encode: _encode,
        decode: _decode,
        maxBytes: 300,
      );
      ScreenSnapshots.save(small, a, 'default', ['x' * 400], scope: 'ambito1');
      await store.loadScreen(
        'flush',
        connectionId: '-',
        profile: '-',
        endpoint: '-',
      );
      expect(
        await ScreenSnapshots.load(_kind, a, 'default', scope: 'ambito1'),
        isNull,
      );
    },
  );

  test('caduca a los 30 días', () async {
    final storage = MemoryColdStartStorage();
    var now = DateTime(2026, 12, 8).millisecondsSinceEpoch;
    ScreenSnapshots.store = ColdStartStore(storage: storage, nowMs: () => now);
    final a = _connection('a');
    await save(a, 'default', ['viejo']);
    now += const Duration(days: 31).inMilliseconds;
    expect(ScreenSnapshots.peek(_kind, a, 'default'), isNull);
    expect(await ScreenSnapshots.load(_kind, a, 'default'), isNull);
  });

  test('«Borrar caché» (clearLists) y olvidar la instancia o el perfil lo '
      'borran', () async {
    final storage = MemoryColdStartStorage();
    final store = ScreenSnapshots.store = ColdStartStore(storage: storage);
    final a = _connection('a');
    final b = _connection('b');
    await save(a, 'default', ['a default']);
    await save(a, 'research', ['a research']);
    await save(b, 'default', ['b default']);

    await store.forgetScope('a', profile: 'research');
    expect(await ScreenSnapshots.load(_kind, a, 'research'), isNull);
    expect(await ScreenSnapshots.load(_kind, a, 'default'), ['a default']);

    await store.forgetScope('a');
    expect(await ScreenSnapshots.load(_kind, a, 'default'), isNull);
    expect(await ScreenSnapshots.load(_kind, b, 'default'), ['b default']);

    await store.clearLists();
    expect(await ScreenSnapshots.load(_kind, b, 'default'), isNull);
    expect(
      storage.values.keys.where((k) => k.startsWith('cold_start_screen_v1.')),
      isEmpty,
    );
  });

  test('con la caché de la lista de chats apagada no se guarda ni se pinta '
      'nada', () async {
    final prefs = await SharedPreferences.getInstance();
    final settings = CacheSettings(prefs);
    await settings.setChatList(false);
    final storage = MemoryColdStartStorage();
    ScreenSnapshots.store = ColdStartStore(
      storage: storage,
      settings: settings,
    );
    final a = _connection('a');
    await save(a, 'default', ['nada']);
    expect(storage.values, isEmpty);
    expect(ScreenSnapshots.peek(_kind, a, 'default'), isNull);
  });

  test(
    'en disco solo va sellado: ni en claro ni en el almacén seguro',
    () async {
      final secure = <String, String>{};
      TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
            (call) async {
              final args = (call.arguments as Map?) ?? {};
              switch (call.method) {
                case 'read':
                  return secure[args['key']];
                case 'write':
                  secure[args['key'] as String] = args['value'] as String;
                case 'delete':
                  secure.remove(args['key']);
                case 'readAll':
                  return Map<String, String>.of(secure);
              }
              return null;
            },
          );
      addTearDown(
        () => TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel(
                'plugins.it_nomads.com/flutter_secure_storage',
              ),
              null,
            ),
      );
      final files = <String, Uint8List>{};
      SealedLocalFiles.resetForTesting();
      SealedLocalFiles.ioForTesting = (family, _) => _MemoryIo(files);
      addTearDown(() {
        SealedLocalFiles.ioForTesting = null;
        SealedLocalFiles.resetForTesting();
      });
      final dir = Directory.systemTemp.createTempSync('screen-at-rest');
      addTearDown(() => dir.deleteSync(recursive: true));
      ScreenSnapshots.store = ColdStartStore(
        storage: SecureColdStartStorage(directory: () async => dir),
      );
      final a = _connection('a');
      await save(a, 'default', ['titulo-secreto']);
      expect(secure.values.any((v) => v.contains('titulo-secreto')), isFalse);
      expect(files, isNotEmpty);
      for (final bytes in files.values) {
        expect(latin1.decode(bytes), isNot(contains('titulo-secreto')));
      }
      ScreenSnapshots.store = ColdStartStore(
        storage: SecureColdStartStorage(directory: () async => dir),
      );
      expect(await ScreenSnapshots.load(_kind, a, 'default'), [
        'titulo-secreto',
      ]);
    },
  );

  test('guardar y calentar lo de una pantalla no toca el almacén seguro: '
      'esas claves nunca tuvieron entrada antigua que mudar', () async {
    final secure = <String, String>{};
    final touched = <String>[];
    const channel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    final messenger = TestWidgetsFlutterBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = (call.arguments as Map?) ?? {};
      final key = args['key'];
      if (key is String && key.startsWith('cold_start_screen_v1.')) {
        touched.add('${call.method} $key');
      }
      switch (call.method) {
        case 'read':
          return secure[key];
        case 'write':
          secure[key as String] = args['value'] as String;
        case 'delete':
          secure.remove(key);
        case 'readAll':
          return Map<String, String>.of(secure);
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final files = <String, Uint8List>{};
    SealedLocalFiles.resetForTesting();
    SealedLocalFiles.ioForTesting = (family, _) => _MemoryIo(files);
    addTearDown(() {
      SealedLocalFiles.ioForTesting = null;
      SealedLocalFiles.resetForTesting();
    });
    final dir = Directory.systemTemp.createTempSync('screen-no-legacy');
    addTearDown(() => dir.deleteSync(recursive: true));
    ScreenSnapshots.store = ColdStartStore(
      storage: SecureColdStartStorage(directory: () async => dir),
    );
    final a = _connection('a');
    await save(a, 'default', ['uno'], scope: 'x');
    await save(a, 'default', ['dos'], scope: 'y');

    // Another process over the same disk.
    SealedLocalFiles.resetForTesting();
    final next = ScreenSnapshots.store = ColdStartStore(
      storage: SecureColdStartStorage(directory: () async => dir),
    );
    await next.warmScreens(connectionId: 'a', profile: 'default');
    expect(ScreenSnapshots.peek(_kind, a, 'default', scope: 'x'), ['uno']);
    expect(await ScreenSnapshots.load(_kind, a, 'default', scope: 'z'), isNull);
    await save(a, 'default', ['tres'], scope: 'y');
    expect(touched, isEmpty);
  });

  test('calentar lo guardado al arrancar no hace esperar a los últimos '
      'mensajes de un chat: esperan una lectura como mucho', () async {
    final storage = _CountingStorage();
    ScreenSnapshots.store = ColdStartStore(storage: storage);
    final a = _connection('a');
    for (var i = 0; i < 10; i++) {
      await save(a, 'default', ['fila $i'], scope: 'ambito$i');
    }

    // Another process over the same disk: launch warms the screens and,
    // right after, a chat asks for its last messages.
    final next = ScreenSnapshots.store = ColdStartStore(storage: storage);
    storage.screenReads = 0;
    final warm = next.warmScreens(connectionId: 'a', profile: 'default');
    await next.loadTails();
    expect(storage.screenReads, lessThanOrEqualTo(1));
    await warm;
    expect(storage.screenReads, 10);
    expect(ScreenSnapshots.peek(_kind, a, 'default', scope: 'ambito9'), [
      'fila 9',
    ]);
  });

  test('olvidar lo de una pantalla (guardar null) no ocupa sitio ni saca a '
      'otra: borra la suya', () async {
    final storage = MemoryColdStartStorage();
    ScreenSnapshots.store = ColdStartStore(storage: storage);
    final a = _connection('a');
    const nullable = ScreenSnapshotKind<List<String>?>(
      'demo',
      encode: _encodeNullable,
      decode: _decode,
    );
    for (var i = 0; i < ColdStartStore.maxScreenSnapshots; i++) {
      await save(a, 'default', ['fila $i'], scope: 'ambito$i');
    }
    ScreenSnapshots.save(nullable, a, 'default', null, scope: 'nuevo');
    await save(a, 'default', ['fila 0'], scope: 'ambito0');
    for (var i = 0; i < ColdStartStore.maxScreenSnapshots; i++) {
      expect(
        await ScreenSnapshots.load(_kind, a, 'default', scope: 'ambito$i'),
        ['fila $i'],
      );
    }
    ScreenSnapshots.save(nullable, a, 'default', null, scope: 'ambito1');
    expect(
      await ScreenSnapshots.load(_kind, a, 'default', scope: 'ambito1'),
      isNull,
    );
    expect(
      storage.values.keys.where((k) => k.startsWith('cold_start_screen_v1.')),
      hasLength(ColdStartStore.maxScreenSnapshots - 1),
    );
  });

  test('lo guardado por carpeta (Cambios, PR/Issues) no saca lo que cada '
      'perfil guarda una vez (Proyectos, Inicio, Extensiones)', () async {
    final storage = MemoryColdStartStorage();
    ScreenSnapshots.store = ColdStartStore(storage: storage);
    final a = _connection('a');
    ScreenSnapshotKind<List<String>> kind(String name) =>
        ScreenSnapshotKind<List<String>>(
          name,
          encode: _encode,
          decode: _decode,
        );
    final perProfile = [
      kind('projects'),
      kind('home_cron'),
      kind('extensions'),
    ];
    for (final k in perProfile) {
      ScreenSnapshots.save(k, a, 'default', [k.name]);
    }
    for (var i = 0; i < ColdStartStore.maxScreenSnapshots + 10; i++) {
      ScreenSnapshots.save(kind('git_changes'), a, 'default', [
        'c$i',
      ], scope: '/repo/$i');
      ScreenSnapshots.save(kind('forge_items'), a, 'default', [
        'f$i',
      ], scope: 'prs|/repo/$i');
    }
    await save(a, 'default', ['flush'], scope: 'flush');
    for (final k in perProfile) {
      expect(await ScreenSnapshots.load(k, a, 'default'), [k.name]);
    }
    // The newest of each folder are still there.
    expect(
      await ScreenSnapshots.load(
        kind('git_changes'),
        a,
        'default',
        scope: '/repo/${ColdStartStore.maxScreenSnapshots + 9}',
      ),
      ['c${ColdStartStore.maxScreenSnapshots + 9}'],
    );
  });

  test('releer lo mismo la mantiene viva: no sale antes que lo que cambió '
      'después', () async {
    final storage = MemoryColdStartStorage();
    ScreenSnapshots.store = ColdStartStore(storage: storage);
    final a = _connection('a');
    await save(a, 'default', ['estable'], scope: 'estable');
    for (var i = 1; i < ColdStartStore.maxScreenSnapshots; i++) {
      await save(a, 'default', ['fila $i'], scope: 'ambito$i');
    }
    // Read again, the same.
    await save(a, 'default', ['estable'], scope: 'estable');
    await save(a, 'default', ['una más'], scope: 'otra');
    expect(await ScreenSnapshots.load(_kind, a, 'default', scope: 'estable'), [
      'estable',
    ]);
    expect(
      await ScreenSnapshots.load(_kind, a, 'default', scope: 'ambito1'),
      isNull,
    );
  });

  test('un chat borrado no sobrevive en los Artefactos guardados de ningún '
      'perfil de la instancia: listan chats de todos', () async {
    final storage = MemoryColdStartStorage();
    final store = ScreenSnapshots.store = ColdStartStore(storage: storage);
    final a = _connection('a');
    const artifacts = ScreenSnapshotKind<List<String>>(
      'artifacts',
      encode: _encode,
      decode: _decode,
    );
    ScreenSnapshots.save(artifacts, a, 'research', ['s1 · informe.pdf']);
    await save(a, 'default', ['cambios']);
    await store.forgetSession(
      connectionId: 'a',
      profile: 'default',
      sessionId: 's1',
    );
    ScreenSnapshots.store = ColdStartStore(storage: storage);
    expect(await ScreenSnapshots.load(artifacts, a, 'research'), isNull);
    expect(await ScreenSnapshots.load(_kind, a, 'default'), ['cambios']);
  });

  test('un chat borrado en el servidor no sobrevive en el árbol de Proyectos '
      'guardado: olvidar la sesión lo borra, y lo demás se queda', () async {
    final storage = MemoryColdStartStorage();
    final store = ScreenSnapshots.store = ColdStartStore(storage: storage);
    final a = _connection('a');
    const projects = ScreenSnapshotKind<List<String>>(
      'projects',
      encode: _encode,
      decode: _decode,
    );
    ScreenSnapshots.save(projects, a, 'default', ['s1 · plan de tienda']);
    ScreenSnapshots.save(projects, a, 'research', ['s9 · otro perfil']);
    await save(a, 'default', ['cambios']);

    await store.forgetSession(
      connectionId: 'a',
      profile: 'default',
      sessionId: 's1',
    );
    expect(ScreenSnapshots.peek(projects, a, 'default'), isNull);
    // Another process over the same disk.
    ScreenSnapshots.store = ColdStartStore(storage: storage);
    expect(await ScreenSnapshots.load(projects, a, 'default'), isNull);
    expect(await ScreenSnapshots.load(projects, a, 'research'), [
      's9 · otro perfil',
    ]);
    expect(await ScreenSnapshots.load(_kind, a, 'default'), ['cambios']);
  });

  test('la clave no lleva legible la carpeta ni el repo del ámbito', () {
    const folder = '/home/me/tienda';
    String hex(int width) => [
      for (final unit in folder.codeUnits)
        unit.toRadixString(16).padLeft(width, '0'),
    ].join();
    final key = ColdStartStore.screenKey('demo', 'a', 'default', folder);
    expect(key, isNot(contains(hex(2))));
    expect(key, isNot(contains(hex(4))));
    expect(key, isNot(contains('tienda')));
    expect(
      ColdStartStore.screenKey('demo', 'a', 'default', '/home/me/otra'),
      isNot(key),
    );
  });

  test('releer lo mismo en varias pantallas no reescribe el disco', () async {
    final storage = MemoryColdStartStorage();
    ScreenSnapshots.store = ColdStartStore(storage: storage);
    final a = _connection('a');
    await save(a, 'default', ['uno'], scope: 'x');
    await save(a, 'default', ['dos'], scope: 'y');
    final writes = storage.writes;
    for (var i = 0; i < 3; i++) {
      await save(a, 'default', ['uno'], scope: 'x');
      await save(a, 'default', ['dos'], scope: 'y');
    }
    expect(storage.writes, writes);
    // A change is written.
    await save(a, 'default', ['tres'], scope: 'x');
    expect(storage.writes, greaterThan(writes));
  });

  test('con App Lock cerrado no se lee ni se pinta nada guardado', () async {
    final storage = MemoryColdStartStorage();
    ScreenSnapshots.store = ColdStartStore(storage: storage);
    final a = _connection('a');
    await save(a, 'default', ['privado']);
    SharedPreferences.setMockInitialValues({'app_lock_enabled': true});
    final prefs = await SharedPreferences.getInstance();
    final issuer = Object();
    final locked = ValueNotifier<bool>(true);
    AppLockSensitiveReadFence.bind(issuer, prefs, locked);
    addTearDown(() => AppLockSensitiveReadFence.unbind(issuer));
    expect(ScreenSnapshots.peek(_kind, a, 'default'), isNull);
    expect(await ScreenSnapshots.load(_kind, a, 'default'), isNull);
    final next = ScreenSnapshots.store = ColdStartStore(storage: storage);
    await next.warmScreens(connectionId: 'a', profile: 'default');
    expect(
      next.peekScreen(
        'demo',
        connectionId: 'a',
        profile: 'default',
        endpoint: ScreenSnapshots.endpointOf(a),
      ),
      isNull,
    );
    // Open again, it is there.
    locked.value = false;
    AppLockSensitiveReadFence.configurationChanged(issuer);
    expect(await ScreenSnapshots.load(_kind, a, 'default'), ['privado']);
  });
}

final class _MemoryIo implements SealedFileIo {
  _MemoryIo(this.files);

  final Map<String, Uint8List> files;

  @override
  Future<Uint8List?> readFile(String name) async => files[name];

  @override
  Future<void> writeFile(String name, Uint8List bytes) async =>
      files[name] = Uint8List.fromList(bytes);

  @override
  Future<void> deleteFile(String name) async => files.remove(name);

  @override
  Future<List<String>> fileNames() async => files.keys.toList();
}

final class _CountingStorage extends MemoryColdStartStorage {
  int screenReads = 0;

  @override
  Future<String?> read(String key) {
    if (key.startsWith('cold_start_screen_v1.')) screenReads += 1;
    return super.read(key);
  }
}
