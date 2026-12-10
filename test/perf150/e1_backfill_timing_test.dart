// PERF-150 E1, medida (no aserción): tiempo de host de bajar todo el
// historial de un chat con la forma del grande (≈6.900 filas, ≈3.450
// resultados de herramienta, 58 páginas de 120). Opt-in: es un cronómetro.
//
//   flutter test --tags opt-in test/perf150/e1_backfill_timing_test.dart
@Tags(['opt-in'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/tool_result_scan_memo.dart';

import '../support/perf150_media_corpus.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('bajar el historial del chat grande sintético', () async {
    final rows = perf150MediaRows(turns: 1150, outputChars: 2400);
    final chars = rows.fold<int>(
      0,
      (sum, row) => sum + '${row['content']}'.length,
    );
    final times = <int>[];
    for (var run = 0; run < 3; run++) {
      final chat = perf150Chat(perf150DashboardClient(rows));
      ToolResultScanMemo.debugReset();
      final watch = Stopwatch()..start();
      final pages = await perf150LoadAll(chat, rows.length);
      watch.stop();
      times.add(watch.elapsedMilliseconds);
      // ignore: avoid_print
      print(
        'PERF150 E1 tiempo: pasada ${run + 1} · ${rows.length} filas · '
        '$chars caracteres · $pages páginas antiguas · '
        '${ToolResultScanMemo.debugScans} escaneos · '
        '${watch.elapsedMilliseconds} ms',
      );
      chat.dispose();
    }
    times.sort();
    // ignore: avoid_print
    print('PERF150 E1 tiempo: mediana ${times[1]} ms');
  }, timeout: const Timeout(Duration(minutes: 20)));
}
