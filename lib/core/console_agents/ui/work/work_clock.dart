// Rebuilds a small part of the screen as time passes (a running step's clock,
// «4 min» on a row). It ticks only while [active] and while the part is on a
// visible route.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';

/// Replaced by widget tests that need a fixed time.
DateTime Function() debugWorkNow = DateTime.now;

class WorkClock extends StatefulWidget {
  const WorkClock({
    required this.builder,
    this.every = const Duration(seconds: 1),
    this.active = true,
    super.key,
  });

  final Widget Function(BuildContext context, DateTime now) builder;
  final Duration every;
  final bool active;

  @override
  State<WorkClock> createState() => _WorkClockState();
}

class _WorkClockState extends State<WorkClock> {
  Timer? _timer;
  bool _visible = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Under another route (or in a hidden tab) nobody reads the clock.
    _visible = TickerMode.valuesOf(context).enabled;
    _sync();
  }

  @override
  void didUpdateWidget(WorkClock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.every != widget.every) {
      _timer?.cancel();
      _timer = null;
    }
    _sync();
  }

  void _sync() {
    if (!widget.active || !_visible) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    _timer ??= Timer.periodic(widget.every, (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, debugWorkNow());
}
