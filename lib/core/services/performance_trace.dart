import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' show FramePhase;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../config/flavor.dart';

/// Traza QA local de frames lentos. Nunca acepta ni conserva contenido del
/// transcript, IDs de sesión, rutas, prompts, herramientas o credenciales.
///
/// El colector vive solo en la variante QA cuando el build activa
/// `HERMES_PERFORMANCE_TRACE`, o en un build `--profile`; su salida
/// estructurada se recoge por ADB tras una reproducción guiada, sin subir
/// datos fuera del dispositivo. En un release normal no se registra nada.
///
/// Además del rastro de frames lentos, resume cada ráfaga de fotogramas
/// (un gesto: de su primer fotograma a una pausa sin fotogramas) en una
/// línea `[perf-trace] window …`, y la sesión de medida entera (ráfagas
/// seguidas hasta 10 s quietos) en `[perf-trace] session …`: total, jank y
/// percentiles del tiempo de fotograma.
///
/// Un fotograma va con jank cuando su build o su raster no cabe en el
/// intervalo de la pantalla (la regla de DevTools): las dos fases corren en
/// hilos distintos y se solapan con las del fotograma vecino, así que su
/// suma no dice si llegó tarde. El intervalo sale de la frecuencia real
/// (16,7 ms a 60 Hz, 8,3 ms a 120 Hz). El tiempo de fotograma de los
/// percentiles es el de su fase más larga.
///
/// Es la medida comparable a la línea base de ChatGPT (`gfxinfo` no ve los
/// fotogramas de Flutter): 10 s quieto, `adb logcat -c`, el gesto (p. ej. 20
/// swipes de 400 ms), 3 s quieto, y leer la última línea `session`.
class PerformanceTrace {
  static const _slowFrameBudget = Duration(milliseconds: 16);

  /// Una pausa así entre dos fotogramas cierra la ráfaga.
  static const windowGap = Duration(milliseconds: 1500);

  /// Una pausa así cierra la sesión de medida: la siguiente ráfaga empieza
  /// otra.
  static const sessionGap = Duration(seconds: 10);

  /// Sin informes de fotogramas durante este tiempo, la ráfaga abierta se
  /// emite (el motor entrega los tiempos por lotes de hasta ~1 s).
  static const _idleFlush = Duration(seconds: 3);

  /// Fotogramas por ráfaga como mucho; al llegar, se emite y empieza otra.
  static const _windowCapacity = 20000;

  /// Fotogramas por sesión como mucho; al pasarlos, empieza otra.
  static const _sessionCapacity = 60000;

  final bool enabled;
  final int capacity;
  final void Function(FrameWindowSummary summary) _onWindow;
  final void Function(FrameWindowSummary summary) _onSession;
  final int Function() _frameBudgetUs;
  final Queue<_SlowFrame> _slowFrames = Queue<_SlowFrame>();
  final List<int> _windowFrameUs = <int>[];
  final List<int> _sessionFrameUs = <int>[];
  int? _lastVsyncUs;
  Timer? _idle;
  var _slowFrameCount = 0;
  var _started = false;

  PerformanceTrace({
    required this.enabled,
    this.capacity = 120,
    void Function(FrameWindowSummary summary)? onWindow,
    void Function(FrameWindowSummary summary)? onSession,
    int Function()? frameBudgetUs,
  }) : assert(capacity > 0),
       _onWindow = onWindow ?? _logWindow,
       _onSession = onSession ?? _logWindow,
       _frameBudgetUs = frameBudgetUs ?? _displayFrameBudgetUs;

  static final qa = PerformanceTrace(
    enabled:
        kProfileMode ||
        (kHermesFlavor == 'qa' &&
            const bool.fromEnvironment(
              'HERMES_PERFORMANCE_TRACE',
              defaultValue: false,
            )),
  );

  static void _logWindow(FrameWindowSummary summary) =>
      debugPrint(summary.logLine);

  /// El intervalo entre fotogramas de la pantalla, en µs (16.667 si no se
  /// conoce la frecuencia).
  static int _displayFrameBudgetUs() {
    final displays = WidgetsBinding.instance.platformDispatcher.displays;
    final rate = displays.isEmpty ? 0.0 : displays.first.refreshRate;
    return rate.isFinite && rate >= 24 ? (1e6 / rate).round() : 16667;
  }

  void start() {
    if (!enabled || _started) return;
    _started = true;
    WidgetsBinding.instance.addTimingsCallback(_recordTimings);
    debugPrint('[perf-trace] enabled schema=1');
  }

  void _recordTimings(List<FrameTiming> timings) {
    for (final timing in timings) {
      _frame(
        vsyncUs: timing.timestampInMicroseconds(FramePhase.vsyncStart),
        frameUs: math.max(
          timing.buildDuration.inMicroseconds,
          timing.rasterDuration.inMicroseconds,
        ),
      );
      _record(
        buildMs: timing.buildDuration.inMilliseconds,
        rasterMs: timing.rasterDuration.inMilliseconds,
      );
    }
    _idle?.cancel();
    _idle = Timer(_idleFlush, closeWindow);
  }

  @visibleForTesting
  void recordFrameForTesting({
    required int buildMs,
    required int rasterMs,
    int? buildUs,
    int? rasterUs,
    int? vsyncUs,
  }) {
    if (vsyncUs != null) {
      _frame(
        vsyncUs: vsyncUs,
        frameUs: math.max(buildUs ?? buildMs * 1000, rasterUs ?? rasterMs * 1000),
      );
    }
    _record(buildMs: buildMs, rasterMs: rasterMs);
  }

  void _frame({required int vsyncUs, required int frameUs}) {
    final last = _lastVsyncUs;
    if (last != null && vsyncUs - last > windowGap.inMicroseconds) {
      closeWindow();
      if (vsyncUs - last >= sessionGap.inMicroseconds) _sessionFrameUs.clear();
    }
    _lastVsyncUs = vsyncUs;
    _windowFrameUs.add(frameUs.clamp(0, 60000000));
    if (_windowFrameUs.length >= _windowCapacity) closeWindow();
  }

  /// Emite el resumen de la ráfaga en curso, si la hay, y el total de la
  /// sesión de medida hasta ahí; luego empieza otra ráfaga.
  void closeWindow() {
    _idle?.cancel();
    _idle = null;
    if (!enabled || _windowFrameUs.isEmpty) return;
    final budgetUs = _frameBudgetUs();
    final window = FrameWindowSummary.of(_windowFrameUs, budgetUs: budgetUs);
    if (_sessionFrameUs.length + _windowFrameUs.length > _sessionCapacity) {
      _sessionFrameUs.clear();
    }
    _sessionFrameUs.addAll(_windowFrameUs);
    _windowFrameUs.clear();
    _onWindow(window);
    _onSession(
      FrameWindowSummary.of(
        _sessionFrameUs,
        budgetUs: budgetUs,
        kind: 'session',
      ),
    );
  }

  void _record({required int buildMs, required int rasterMs}) {
    final safeBuild = buildMs.clamp(0, 60000);
    final safeRaster = rasterMs.clamp(0, 60000);
    final total = safeBuild + safeRaster;
    if (total <= _slowFrameBudget.inMilliseconds) return;
    _slowFrameCount++;
    _slowFrames.add(
      _SlowFrame(buildMs: safeBuild, rasterMs: safeRaster, totalMs: total),
    );
    while (_slowFrames.length > capacity) {
      _slowFrames.removeFirst();
    }
    if (total >= 100) {
      debugPrint(
        '[perf-trace] slow-frame buildMs=$safeBuild rasterMs=$safeRaster '
        'totalMs=$total count=$_slowFrameCount',
      );
    }
  }

  /// Emite un informe pequeño y saneado a logcat cuando la persona que prueba
  /// avisa del tirón. El marcador no añade ningún dato de conversación.
  void markUserReportedIssue() {
    if (!enabled) return;
    final latest = _slowFrames.isEmpty ? null : _slowFrames.last;
    debugPrint(
      '[perf-trace] user-report slowFrameCount=$_slowFrameCount '
      'retained=${_slowFrames.length} '
      'latestBuildMs=${latest?.buildMs ?? 0} '
      'latestRasterMs=${latest?.rasterMs ?? 0} '
      'latestTotalMs=${latest?.totalMs ?? 0}',
    );
  }

  @visibleForTesting
  Map<String, dynamic> snapshotForTesting() => {
    'slowFrames': [for (final frame in _slowFrames) frame.toJson()],
    'slowFrameCount': _slowFrameCount,
  };
}

/// Resumen de una ráfaga o de una sesión de fotogramas: tiempo por
/// fotograma (su fase más larga, build o raster), jank (por encima del
/// intervalo de la pantalla) y percentiles por rango más cercano.
@immutable
class FrameWindowSummary {
  /// `window` (una ráfaga) o `session` (la sesión de medida).
  final String kind;
  final int frames;
  final int jankFrames;
  final double p50Ms;
  final double p90Ms;
  final double p95Ms;
  final double p99Ms;
  final double maxMs;

  /// Intervalo de la pantalla con el que se contó el jank.
  final double budgetMs;

  const FrameWindowSummary({
    this.kind = 'window',
    required this.frames,
    required this.jankFrames,
    required this.p50Ms,
    required this.p90Ms,
    required this.p95Ms,
    required this.p99Ms,
    required this.maxMs,
    required this.budgetMs,
  });

  factory FrameWindowSummary.of(
    List<int> frameUs, {
    required int budgetUs,
    String kind = 'window',
  }) {
    final sorted = List<int>.of(frameUs)..sort();
    double at(double percentile) {
      final rank = (percentile * sorted.length).ceil().clamp(1, sorted.length);
      return _ms(sorted[rank - 1]);
    }

    return FrameWindowSummary(
      kind: kind,
      frames: sorted.length,
      jankFrames: sorted.where((us) => us > budgetUs).length,
      p50Ms: at(.50),
      p90Ms: at(.90),
      p95Ms: at(.95),
      p99Ms: at(.99),
      maxMs: _ms(sorted.last),
      budgetMs: _ms(budgetUs),
    );
  }

  static double _ms(int us) => (us / 100).round() / 10;

  double get jankPct =>
      frames == 0 ? 0 : (jankFrames * 10000 / frames).round() / 100;

  String get logLine =>
      '[perf-trace] $kind frames=$frames jank=$jankFrames '
      'jankPct=${jankPct.toStringAsFixed(2)} '
      'p50Ms=${p50Ms.toStringAsFixed(1)} p90Ms=${p90Ms.toStringAsFixed(1)} '
      'p95Ms=${p95Ms.toStringAsFixed(1)} p99Ms=${p99Ms.toStringAsFixed(1)} '
      'maxMs=${maxMs.toStringAsFixed(1)} '
      'budgetMs=${budgetMs.toStringAsFixed(1)}';

  Map<String, Object> toJson() => {
    'frames': frames,
    'jankFrames': jankFrames,
    'jankPct': jankPct,
    'p50Ms': p50Ms,
    'p90Ms': p90Ms,
    'p95Ms': p95Ms,
    'p99Ms': p99Ms,
    'maxMs': maxMs,
    'budgetMs': budgetMs,
  };
}

class _SlowFrame {
  final int buildMs;
  final int rasterMs;
  final int totalMs;

  const _SlowFrame({
    required this.buildMs,
    required this.rasterMs,
    required this.totalMs,
  });

  Map<String, int> toJson() => {
    'buildMs': buildMs,
    'rasterMs': rasterMs,
    'totalMs': totalMs,
  };
}
