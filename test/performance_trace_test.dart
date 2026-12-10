import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/performance_trace.dart';

void main() {
  test('retains a bounded, content-free trace of slow frames', () {
    final trace = PerformanceTrace(enabled: true, capacity: 2);

    trace.recordFrameForTesting(buildMs: 18, rasterMs: 4);
    trace.recordFrameForTesting(buildMs: 8, rasterMs: 130);
    trace.recordFrameForTesting(buildMs: 3, rasterMs: 2);
    trace.recordFrameForTesting(buildMs: 120, rasterMs: 20);

    expect(trace.snapshotForTesting(), {
      'slowFrames': [
        {'buildMs': 8, 'rasterMs': 130, 'totalMs': 138},
        {'buildMs': 120, 'rasterMs': 20, 'totalMs': 140},
      ],
      'slowFrameCount': 3,
    });
  });

  // Paso 0 (L6): la misma medida que la línea base de ChatGPT (20 swipes de
  // 400 ms: 1162 fotogramas, 1,38 % jank, p95 11 ms), contada por la app,
  // porque `gfxinfo` no ve los fotogramas de Flutter.
  //
  // Revisión L6 (1): build y raster van en hilos distintos y se solapan
  // entre fotogramas; un fotograma llega tarde cuando una de sus fases no
  // cabe en el intervalo de la pantalla (la regla de DevTools), no cuando la
  // suma pasa de 16 ms. Y el intervalo sale de la frecuencia real (8,3 ms a
  // 120 Hz), no de 16 ms fijos.
  test('resume cada ráfaga de fotogramas: total, jank y percentiles', () {
    final reports = <FrameWindowSummary>[];
    final trace = PerformanceTrace(
      enabled: true,
      onWindow: reports.add,
      frameBudgetUs: () => 16667,
    );
    var vsyncUs = 0;
    void frame(int buildUs, {int rasterUs = 1000}) {
      trace.recordFrameForTesting(
        buildMs: buildUs ~/ 1000,
        rasterMs: rasterUs ~/ 1000,
        buildUs: buildUs,
        rasterUs: rasterUs,
        vsyncUs: vsyncUs,
      );
      vsyncUs += 8333;
    }

    // Ráfaga 1: 200 fotogramas; 190 de 4–8 ms y 10 por encima del
    // intervalo de 16,7 ms (5 %).
    for (var i = 0; i < 190; i++) {
      frame(4000 + (i % 5) * 1000);
    }
    for (var i = 0; i < 10; i++) {
      frame(17000 + i * 1000);
    }
    expect(reports, isEmpty, reason: 'la ráfaga sigue abierta');
    // Una pausa sin fotogramas cierra la ráfaga.
    vsyncUs += 2000000;
    frame(5000);

    expect(reports, hasLength(1));
    expect(reports.single.toJson(), {
      'frames': 200,
      'jankFrames': 10,
      'jankPct': 5.0,
      'p50Ms': 6.0,
      'p90Ms': 8.0,
      'p95Ms': 8.0,
      'p99Ms': 24.0,
      'maxMs': 26.0,
      'budgetMs': 16.7,
    });
    expect(
      reports.single.logLine,
      '[perf-trace] window frames=200 jank=10 jankPct=5.00 '
      'p50Ms=6.0 p90Ms=8.0 p95Ms=8.0 p99Ms=24.0 maxMs=26.0 budgetMs=16.7',
    );

    // Cerrar a mano (fin del gesto) emite la ráfaga en curso; una ráfaga
    // vacía no emite nada.
    trace.closeWindow();
    expect(reports, hasLength(2));
    expect(reports.last.frames, 1);
    trace.closeWindow();
    expect(reports, hasLength(2));
  });

  test('jank por fase y con el intervalo real de la pantalla', () {
    FrameWindowSummary burst(int budgetUs, List<(int, int)> phases) {
      final reports = <FrameWindowSummary>[];
      final trace = PerformanceTrace(
        enabled: true,
        onWindow: reports.add,
        frameBudgetUs: () => budgetUs,
      );
      var vsyncUs = 0;
      for (final (buildUs, rasterUs) in phases) {
        trace.recordFrameForTesting(
          buildMs: buildUs ~/ 1000,
          rasterMs: rasterUs ~/ 1000,
          buildUs: buildUs,
          rasterUs: rasterUs,
          vsyncUs: vsyncUs,
        );
        vsyncUs += budgetUs;
      }
      trace.closeWindow();
      return reports.single;
    }

    // 60 Hz: 9 + 9 ms llega a tiempo (fases solapadas con el fotograma
    // vecino); 17 ms de build no.
    final at60 = burst(16667, [(9000, 9000), (17000, 1000), (9000, 9000)]);
    expect(at60.jankFrames, 1);
    expect(at60.budgetMs, 16.7);
    // 120 Hz: 10 ms de build ya no cabe en 8,3 ms; 8 + 8 sí.
    final at120 = burst(8333, [(10000, 2000), (8000, 8000), (3000, 9000)]);
    expect(at120.jankFrames, 2);
    expect(at120.budgetMs, 8.3);
  });

  // Revisión L6 (1): entre los 20 swipes puede haber pausas que cierren la
  // ráfaga; la cifra comparable es el total de la sesión de medida, que solo
  // se corta tras 10 s quietos.
  test('suma las ráfagas de una sesión de medida hasta 10 s quietos', () {
    final sessions = <FrameWindowSummary>[];
    final trace = PerformanceTrace(
      enabled: true,
      onWindow: (_) {},
      onSession: sessions.add,
      frameBudgetUs: () => 16667,
    );
    var vsyncUs = 0;
    void swipe(int frames, {int buildUs = 5000}) {
      for (var i = 0; i < frames; i++) {
        trace.recordFrameForTesting(
          buildMs: buildUs ~/ 1000,
          rasterMs: 1,
          buildUs: buildUs,
          rasterUs: 1000,
          vsyncUs: vsyncUs,
        );
        vsyncUs += 8333;
      }
    }

    swipe(50);
    vsyncUs += 2000000; // pausa entre swipes: cierra la ráfaga
    swipe(60, buildUs: 20000);
    vsyncUs += 2000000;
    swipe(40);
    trace.closeWindow();
    expect(sessions.map((s) => s.frames), [50, 110, 150]);
    expect(sessions.last.jankFrames, 60);
    expect(sessions.last.logLine, startsWith('[perf-trace] session frames=150 '));

    // Diez segundos quietos: empieza otra sesión.
    vsyncUs += 11000000;
    swipe(30);
    trace.closeWindow();
    expect(sessions.last.frames, 30);
  });

  test('apagada (release normal) no cuenta ni emite nada', () {
    final reports = <FrameWindowSummary>[];
    final trace = PerformanceTrace(enabled: false, onWindow: reports.add)
      ..start();
    trace.closeWindow();
    expect(reports, isEmpty);
  });
}
