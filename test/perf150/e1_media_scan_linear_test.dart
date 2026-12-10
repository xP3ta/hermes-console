// PERF-150 E1: bajar el historial de un chat largo escanea cada resultado
// de herramienta una vez, no una vez por página ya cargada.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/services/generated_image_service.dart';
import 'package:hermes_android/core/services/tool_result_scan_memo.dart';
import 'package:hermes_android/core/utils/byte_bounded_lru_cache.dart';

import '../support/perf150_media_corpus.dart';

const _turnsPerPage =
    ActiveChat.authoritativeTranscriptPageSize ~/ perf150RowsPerTurn;

Future<
  ({
    int scans,
    int mapScans,
    int pages,
    int toolResults,
    List<Map<String, dynamic>> messages,
  })
>
_backfill(int pages, {bool memo = true}) async {
  final rows = perf150MediaRows(turns: pages * _turnsPerPage);
  final chat = perf150Chat(perf150DashboardClient(rows));
  addTearDown(chat.dispose);
  ToolResultScanMemo.debugReset();
  ToolResultScanMemo.enabled = memo;
  final loaded = await perf150LoadAll(chat, rows.length);
  return (
    scans: ToolResultScanMemo.debugScans,
    mapScans: ToolResultScanMemo.debugMapScans,
    pages: loaded,
    toolResults: rows.where((row) => row['role'] == 'tool').length,
    messages: chat.messages,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'los escaneos de medios crecen lineales con el historial bajado',
    () async {
      addTearDown(ToolResultScanMemo.debugReset);
      final small = await _backfill(4);
      final large = await _backfill(16);
      // ignore: avoid_print
      print(
        'PERF150 E1 escaneos: 4 páginas=${small.scans} '
        '(${small.toolResults} resultados, ${small.pages} antiguas) · '
        '16 páginas=${large.scans} '
        '(${large.toolResults} resultados, ${large.pages} antiguas) · '
        'ratio=${(large.scans / small.scans).toStringAsFixed(2)}x · '
        'revalidaciones de mapa: ${small.mapScans} → ${large.mapScans}',
      );

      expect(large.pages, greaterThan(small.pages * 3));
      // Cuatro veces el historial: como mucho ~4,5 veces los escaneos.
      expect(large.scans / small.scans, lessThanOrEqualTo(4.5));
      // Y en absoluto: cada resultado, como mucho una vez por clase de escaneo.
      expect(
        large.scans,
        lessThanOrEqualTo(large.toolResults * ToolResultScan.values.length),
      );
    },
  );

  test('cada imagen y cada audio quedan en la respuesta de su turno', () async {
    final run = await _backfill(4);
    final finals = {
      for (final message in run.messages)
        if (message['role'] == 'assistant' &&
            '${message['content']}'.startsWith('respuesta p150-'))
          '${message['content']}'.substring('respuesta p150-'.length):
              message['_generatedImages'],
    };
    expect(finals, hasLength(4 * _turnsPerPage));
    for (final MapEntry(key: turn, value: media) in finals.entries) {
      final index = int.parse(turn);
      final sources = [
        for (final item in (media as List?) ?? const []) '${item['source']}',
      ];
      expect(sources, [
        if (index % 5 == 0) '/home/demo/.hermes/cache/images/p150_$index.png',
        if (index % 7 == 0) '/home/demo/.hermes/cache/audio/p150_$index.mp3',
      ], reason: 'turno $index');
    }
  });

  test('con memoria o sin ella, el transcript bajado es idéntico', () async {
    addTearDown(ToolResultScanMemo.debugReset);
    final scanned = await _backfill(4, memo: false);
    final memoized = await _backfill(4);
    // ignore: avoid_print
    print(
      'PERF150 E1 equivalencia (4 páginas): escaneos de texto sin memoria='
      '${scanned.scans} · con memoria=${memoized.scans}',
    );
    expect(memoized.scans, lessThan(scanned.scans));
    expect(memoized.messages, hasLength(scanned.messages.length));
    expect(memoized.messages, equals(scanned.messages));
  });

  test('un historial mayor que el tope desaloja el menos usado', () {
    addTearDown(ToolResultScanMemo.debugReset);
    ToolResultScanMemo.debugReset();
    final results = [
      for (var i = 0; i <= ToolResultScanMemo.maxEntries; i++) 'resultado $i',
    ];
    for (final raw in results) {
      ToolResultScanMemo.scan(ToolResultScan.toolText, raw, () => [raw]);
    }
    expect(
      ToolResultScanMemo.debugRetainedEntries,
      ToolResultScanMemo.maxEntries,
    );
    final scans = ToolResultScanMemo.debugScans;
    // El último sigue en memoria; el primero salió.
    ToolResultScanMemo.scan(
      ToolResultScan.toolText,
      results.last,
      () => ['otro'],
    );
    expect(ToolResultScanMemo.debugScans, scans);
    ToolResultScanMemo.scan(
      ToolResultScan.toolText,
      results.first,
      () => ['otro'],
    );
    expect(ToolResultScanMemo.debugScans, scans + 1);
  });

  // La memoria guarda como clave el texto crudo de cada resultado (salidas
  // de terminal, rutas): se vacía con las demás cachés privadas (App Lock,
  // desconexión) y al cambiar la autoridad de una conexión.
  for (final (name, wipe) in <(String, void Function())>[
    ('PrivateRenderCaches.clearAll', PrivateRenderCaches.clearAll),
    (
      'PrivateRenderCaches.forgetConnection',
      () => PrivateRenderCaches.forgetConnection('perf150'),
    ),
  ]) {
    test('$name vacía la memoria de escaneos', () {
      addTearDown(ToolResultScanMemo.debugReset);
      ToolResultScanMemo.debugReset();
      ToolResultScanMemo.scan(
        ToolResultScan.toolText,
        '{"output": "secreto"}',
        () => const <Object>[],
      );
      expect(ToolResultScanMemo.debugRetainedEntries, 1);
      wipe();
      expect(ToolResultScanMemo.debugRetainedEntries, 0);
      expect(ToolResultScanMemo.debugRetainedChars, 0);
    });
  }

  // Revisión L6 (5): lo que sirve la memoria lo comparten todas las pasadas;
  // si un llamador pudiera modificarlo, corrompería la caché.
  test('lo que sirve la memoria no se puede modificar', () {
    addTearDown(ToolResultScanMemo.debugReset);
    ToolResultScanMemo.debugReset();
    final raw = jsonEncode({
      'success': true,
      'image': '/home/demo/.hermes/cache/images/p150_x.png',
      'agent_visible_image': '/tmp/agent/p150_x.png',
    });
    final refs = GeneratedImageService.imageReferencesFromResult(raw);
    expect(refs, hasLength(1));
    expect(() => refs.add(refs.first), throwsUnsupportedError);
    expect(() => refs.single.echoSources.add('x'), throwsUnsupportedError);
  });

  // Revisión L6 (4): las revalidaciones de una ruta ya asociada, hechas como
  // mapa desde `active_chat_service.dart` (fichero de L1, prohibido en este
  // carril), siguen creciendo cuadráticas: 816 → 8.640 (10,6x) con 4x de
  // historial. Hacerlas una vez por fila exige tocar ese fichero.
  test(
    'las revalidaciones de mapa crecen lineales con el historial',
    () async {
      addTearDown(ToolResultScanMemo.debugReset);
      final small = await _backfill(4);
      final large = await _backfill(16);
      expect(large.mapScans / small.mapScans, lessThanOrEqualTo(4.5));
    },
    skip:
        'Traspaso a L1: `_associateGeneratedImagesNewestFirst` revalida cada '
        'ruta asociada en cada pasada (active_chat_service.dart, prohibido en '
        'L6). Hoy 10,6x; el trinquete de abajo impide que empeore.',
  );

  test('trinquete: las revalidaciones de mapa no empeoran de 10,6x', () async {
    addTearDown(ToolResultScanMemo.debugReset);
    final small = await _backfill(4);
    final large = await _backfill(16);
    // ignore: avoid_print
    print(
      'PERF150 E1 revalidaciones de mapa: ${small.mapScans} → '
      '${large.mapScans} (${(large.mapScans / small.mapScans).toStringAsFixed(2)}x)',
    );
    expect(large.mapScans / small.mapScans, lessThanOrEqualTo(10.6));
  });
}

