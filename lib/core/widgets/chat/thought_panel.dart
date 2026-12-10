// What a thought said, opened under its «Pensó N s» row, as T3 draws it
// (ronda 1 tramo 2, el propietario: «copia T3 tal cual»): ml-7 py-1
// (thread-work-log.tsx:1277), a scroll of its own no taller than max-h-96
// (:590), and a 12 dp fade at its foot that is there only while there is
// more below (:577-584, WORK_GROUP_EDGE_FADE_HEIGHT :444).
library;

import 'package:flutter/material.dart';

/// T3's measures of the opened thought.
abstract final class ThoughtPanelSpec {
  /// ml-7.
  static const double start = 28;

  /// py-1.
  static const double vertical = 4;

  /// max-h-96: a group of only thoughts (ThreadReasoningGroup, :587).
  static const double maxHeight = 384;

  /// max-h-60: one thought's row opened (thread-work-log.tsx:1306).
  static const double singleMaxHeight = 240;

  /// `contentContainerStyle={{ paddingRight: 8 }}` of the single row (:1307).
  static const double singleEnd = 8;

  /// WORK_GROUP_EDGE_FADE_HEIGHT.
  static const double fade = 12;
}

/// [child] (the thought's text) in T3's opened panel over [background].
class ThoughtPanel extends StatefulWidget {
  const ThoughtPanel({
    required this.child,
    required this.background,
    this.grouped = false,
    super.key,
  });

  final Widget child;

  /// A group of only thoughts: max-h-96 and the fade at the foot (T3
  /// :567-610). Otherwise one thought's row: max-h-60, no fade (:1277-1316).
  final bool grouped;

  /// The ground the fade melts into.
  final Color background;

  @override
  State<ThoughtPanel> createState() => _ThoughtPanelState();
}

class _ThoughtPanelState extends State<ThoughtPanel> {
  final ScrollController _scroll = ScrollController();

  /// How much is left below, 0..1 of the fade's height (T3 :577-584).
  final ValueNotifier<double> _fade = ValueNotifier(0);

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_measure);
    // The first layout sends no metrics notification: measure after it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _measure();
    });
  }

  void _measure() {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    if (!position.hasContentDimensions) return;
    final below = position.maxScrollExtent - position.pixels;
    _fade.value = (below / ThoughtPanelSpec.fade).clamp(0.0, 1.0);
  }

  @override
  void dispose() {
    _scroll.dispose();
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.grouped) {
      // One thought's row (thread-work-log.tsx:1277-1316): `ml-7 py-1`
      // around a ScrollView `max-h-60` with `paddingRight: 8`; no fade.
      return Padding(
        padding: const EdgeInsetsDirectional.only(
          start: ThoughtPanelSpec.start,
          top: ThoughtPanelSpec.vertical,
          bottom: ThoughtPanelSpec.vertical,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxHeight: ThoughtPanelSpec.singleMaxHeight,
          ),
          child: SingleChildScrollView(
            key: const ValueKey('thought-panel-scroll'),
            controller: _scroll,
            padding: const EdgeInsetsDirectional.only(
              end: ThoughtPanelSpec.singleEnd,
            ),
            child: widget.child,
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: ThoughtPanelSpec.start),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxHeight: ThoughtPanelSpec.maxHeight,
        ),
        child: Stack(
          children: [
            NotificationListener<ScrollMetricsNotification>(
              onNotification: (_) {
                _measure();
                return false;
              },
              child: SingleChildScrollView(
                key: const ValueKey('thought-panel-scroll'),
                controller: _scroll,
                padding: const EdgeInsets.symmetric(
                  vertical: ThoughtPanelSpec.vertical,
                ),
                child: widget.child,
              ),
            ),
            PositionedDirectional(
              start: 0,
              end: 0,
              bottom: 0,
              height: ThoughtPanelSpec.fade,
              child: IgnorePointer(
                child: ValueListenableBuilder<double>(
                  valueListenable: _fade,
                  builder: (context, fade, _) => Opacity(
                    key: const ValueKey('thought-panel-fade'),
                    opacity: fade,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            widget.background.withValues(alpha: 0),
                            widget.background,
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
