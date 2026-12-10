// T3's shimmer over the words of a turn at work (ronda 1, the owner): a 72 dp
// band of the full ink sweeps over the muted words, in 12 steps over
// 1350 ms and then a 1450 ms rest (work-shimmer-steps.ts:1-21,
// thread-work-log.tsx:119, :286-388, the gradient's stops :349-357).
//
// Cost: steps, not frames. One small repaint per step, 12 every 2.8 s,
// inside its own RepaintBoundary; nothing runs with reduced motion or
// while the ticker mode is off (a hidden route).
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../theme/hermes_tokens.dart' show HermesLiveTiming;

/// T3's shimmer timing and band (work-shimmer-steps.ts:1-3,
/// thread-work-log.tsx:119).
abstract final class WorkShimmerSpec {
  static const Duration sweep = HermesLiveTiming.shimmerSweep;
  static const Duration pause = HermesLiveTiming.shimmerPause;
  static const int steps = 12;
  static const double band = 72;

  /// The band's opacity along its width (thread-work-log.tsx:349-357).
  static const List<double> stops = [0, 0.15, 0.35, 0.5, 0.65, 0.85, 1];
  static const List<double> alphas = [0, 0.12, 0.55, 1, 0.55, 0.12, 0];
}

/// [child] (its text in the muted [base] ink) with the band of [peak] ink
/// sweeping over it while [active].
class WorkShimmer extends StatefulWidget {
  const WorkShimmer({
    required this.child,
    required this.base,
    required this.peak,
    this.active = true,
    super.key,
  });

  final Widget child;
  final Color base;
  final Color peak;
  final bool active;

  @override
  State<WorkShimmer> createState() => _WorkShimmerState();
}

class _WorkShimmerState extends State<WorkShimmer> {
  final ValueNotifier<int> _step = ValueNotifier(0);
  Timer? _timer;

  bool _runs(BuildContext context) =>
      widget.active &&
      TickerMode.valuesOf(context).enabled &&
      !MediaQuery.disableAnimationsOf(context);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(WorkShimmer old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    final runs = _runs(context);
    if (runs && _timer == null) {
      _schedule(_stepTime);
    } else if (!runs && _timer != null) {
      _timer!.cancel();
      _timer = null;
      _step.value = 0;
    }
  }

  static final Duration _stepTime = Duration(
    microseconds:
        WorkShimmerSpec.sweep.inMicroseconds ~/ WorkShimmerSpec.steps,
  );

  // Steps 1..12; 0 and 12 both sit off the words, so the rest needs no
  // update (work-shimmer-steps.ts:5-6).
  void _schedule(Duration after) {
    _timer = Timer(after, () {
      if (!mounted) return;
      final next = _step.value % WorkShimmerSpec.steps + 1;
      _step.value = next;
      _schedule(
        next == WorkShimmerSpec.steps
            ? WorkShimmerSpec.pause + _stepTime
            : _stepTime,
      );
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _step.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_runs(context)) return widget.child;
    return RepaintBoundary(
      child: ValueListenableBuilder<int>(
        valueListenable: _step,
        child: widget.child,
        builder: (context, step, child) => ShaderMask(
          key: const ValueKey('work-shimmer'),
          blendMode: BlendMode.srcIn,
          shaderCallback: (bounds) => _shader(bounds, step),
          child: child,
        ),
      ),
    );
  }

  Shader _shader(Rect bounds, int step) {
    const band = WorkShimmerSpec.band;
    final progress = step / WorkShimmerSpec.steps;
    // From -band (before the words) to the words' end (after them).
    final left = -band + (bounds.width + band) * progress;
    final width = bounds.width <= 0 ? 1.0 : bounds.width;
    final colors = <Color>[widget.base];
    final stops = <double>[0];
    for (var i = 0; i < WorkShimmerSpec.stops.length; i++) {
      final at = (left + band * WorkShimmerSpec.stops[i]) / width;
      colors.add(
        Color.lerp(widget.base, widget.peak, WorkShimmerSpec.alphas[i])!,
      );
      stops.add(at.clamp(0.0, 1.0));
    }
    colors.add(widget.base);
    stops.add(1);
    return LinearGradient(
      colors: colors,
      stops: stops,
    ).createShader(Rect.fromLTWH(0, 0, width, bounds.height));
  }
}
