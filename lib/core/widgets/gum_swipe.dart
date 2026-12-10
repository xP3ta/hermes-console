import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart'
    show Simulation, SpringDescription, SpringSimulation;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;

import '../feedback/haptics.dart';
import '../theme/app_theme.dart';

/// One side of a [GumSwipe]: what it shows and what it does.
final class GumSwipeAction {
  const GumSwipeAction({
    required this.icon,
    required this.label,
    required this.onTriggered,
  });

  final IconData icon;

  /// Said to a screen reader as the row's custom action.
  final String label;
  final VoidCallback onTriggered;
}

/// A row that slides to reveal one action per side (v28 «Deslizar como un
/// chicle», audit R3; reshaped after the owner's Fold video of 07-dic). Dragging
/// it, a round button grows into the gap the row leaves, always whole
/// inside it; past [threshold] it fills with the accent: let go there and
/// the side's action runs; anywhere else nothing does. Either way the row
/// comes back on a critically damped [spring]: it never overshoots its
/// place, so the other side's action never peeks out on the way back. The
/// row itself never leaves the list by the drag: the actions here pin,
/// archive or open a menu (archiving moves the conversation to Archivo,
/// never deletes it).
///
/// [toEnd] runs dragging towards the end edge (right, left to right),
/// [toStart] towards the start edge. With reduced motion the row comes
/// back at once.
class GumSwipe extends StatefulWidget {
  const GumSwipe({
    required this.child,
    this.toEnd,
    this.toStart,
    this.reduceMotion = false,
    super.key,
  });

  final Widget child;
  final GumSwipeAction? toEnd;
  final GumSwipeAction? toStart;
  final bool reduceMotion;

  /// How far the row slides before letting go acts (v28: 96).
  static const double threshold = 96;

  /// The spring the row comes back on: v28's stiffness (k 170), critically
  /// damped (v28's c 18 overshot, and the row came back with a jump).
  static final SpringDescription spring = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 170,
  );

  /// The revealed button's diameter, and the air around it in the gap.
  static const double buttonSize = 40;
  static const double buttonMargin = 8;

  @override
  State<GumSwipe> createState() => _GumSwipeState();
}

class _GumSwipeState extends State<GumSwipe>
    with SingleTickerProviderStateMixin {
  late final AnimationController _dx = AnimationController.unbounded(
    vsync: this,
  );

  /// Whether the drag already passed the threshold (one tick each way).
  bool _over = false;

  @override
  void dispose() {
    _dx.dispose();
    super.dispose();
  }

  /// +1 when a positive dx moves towards the end edge.
  double get _sign =>
      Directionality.of(context) == TextDirection.rtl ? -1.0 : 1.0;

  GumSwipeAction? _actionFor(double dx) {
    final towardsEnd = dx * _sign > 0;
    return towardsEnd ? widget.toEnd : widget.toStart;
  }

  void _update(DragUpdateDetails details) {
    final next = _dx.value + details.delta.dx;
    if (next != 0 && _actionFor(next) == null) {
      _dx.value = 0;
      return;
    }
    _dx.stop();
    _dx.value = next;
    final over = next.abs() >= GumSwipe.threshold;
    if (over != _over) {
      _over = over;
      HermesHaptics.selection();
    }
  }

  void _end(DragEndDetails details) {
    final dx = _dx.value;
    final action = dx == 0 ? null : _actionFor(dx);
    _over = false;
    _back(details.primaryVelocity ?? 0);
    if (action != null && dx.abs() >= GumSwipe.threshold) {
      action.onTriggered();
    }
  }

  void _back(double velocity) {
    final from = _dx.value;
    final reduce =
        widget.reduceMotion || MediaQuery.disableAnimationsOf(context);
    if (reduce || from == 0) {
      _dx.value = 0;
      return;
    }
    // A release still moving away from home is not carried further out:
    // the row turns back from where the finger left it. One flung towards
    // home keeps its speed up to what the critically damped spring can take
    // without crossing home (|v| ≤ ω·|x|): it eases in, never slams to a
    // stop at home nor passes it.
    final side = from.sign;
    final spring = GumSwipe.spring;
    final most = math.sqrt(spring.stiffness / spring.mass) * from.abs();
    final towardsHome = velocity * side < 0
        ? velocity.clamp(-most, most)
        : 0.0;
    final settled = _dx.animateWith(
      _HomeBound(
        SpringSimulation(GumSwipe.spring, from, 0, towardsHome),
        side: side,
      ),
    );
    // The spring ends within its tolerance: the row rests exactly home.
    unawaited(
      settled.then((_) {
        if (mounted) _dx.value = 0;
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final toEnd = widget.toEnd;
    final toStart = widget.toStart;
    return Semantics(
      container: true,
      customSemanticsActions: {
        if (toEnd != null)
          CustomSemanticsAction(label: toEnd.label): toEnd.onTriggered,
        if (toStart != null)
          CustomSemanticsAction(label: toStart.label): toStart.onTriggered,
      },
      child: GestureDetector(
        key: const ValueKey('gum-swipe'),
        behavior: HitTestBehavior.translucent,
        onHorizontalDragUpdate: _update,
        onHorizontalDragEnd: _end,
        onHorizontalDragCancel: () => _back(0),
        child: AnimatedBuilder(
          animation: _dx,
          child: widget.child,
          builder: (context, child) {
            final dx = _dx.value;
            final action = dx == 0 ? null : _actionFor(dx);
            final over = dx.abs() >= GumSwipe.threshold;
            return Stack(
              clipBehavior: Clip.hardEdge,
              children: [
                if (action != null)
                  ?_RevealedAction.of(
                    gap: dx.abs(),
                    fromLeft: dx > 0,
                    icon: action.icon,
                    over: over,
                    fill: over ? colors.accent : colors.surfaceVariant,
                    ink: over ? colors.onAccent : colors.textPrimary,
                  ),
                Transform.translate(offset: Offset(dx, 0), child: child),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// The side's action in the gap the row leaves: a round button centred in
/// the gap, grown from nothing as the gap opens so that it is always whole
/// inside it (never a half disc at the edge), its icon in the middle.
class _RevealedAction extends StatelessWidget {
  const _RevealedAction._({
    required this.gap,
    required this.fromLeft,
    required this.icon,
    required this.scale,
    required this.fill,
    required this.ink,
    required this.over,
  });

  /// The button for a [gap] that wide, or null while it would not show.
  static Widget? of({
    required double gap,
    required bool fromLeft,
    required IconData icon,
    required bool over,
    required Color fill,
    required Color ink,
  }) {
    final scale = revealedActionScale(gap);
    if (scale <= 0) return null;
    return _RevealedAction._(
      gap: gap,
      fromLeft: fromLeft,
      icon: icon,
      scale: scale,
      fill: fill,
      ink: ink,
      over: over,
    );
  }

  final double gap;
  final bool fromLeft;
  final IconData icon;
  final double scale;
  final Color fill;
  final Color ink;
  final bool over;

  @override
  Widget build(BuildContext context) {
    const size = GumSwipe.buttonSize;
    return Positioned(
      top: 0,
      bottom: 0,
      left: fromLeft ? 0 : null,
      right: fromLeft ? null : 0,
      width: gap,
      child: Center(
        child: Opacity(
          opacity: scale,
          child: SizedBox.square(
            dimension: size * scale,
            child: DecoratedBox(
              key: const ValueKey('gum-swipe-drop'),
              decoration: BoxDecoration(color: fill, shape: BoxShape.circle),
              child: FittedBox(
                child: SizedBox.square(
                  dimension: size,
                  child: Center(
                    child: Icon(
                      icon,
                      key: const ValueKey('gum-swipe-icon'),
                      size: over ? 22 : 20,
                      color: ink,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// How grown the revealed button is for a [gap] that wide: 0 until there is
/// room for any of it, 1 once it fits whole with its margins.
double revealedActionScale(double gap) =>
    ((gap - 2 * GumSwipe.buttonMargin) / GumSwipe.buttonSize).clamp(0.0, 1.0);

/// [inner], stopped where it reaches home: the row comes back to its place
/// and stays there, never past it on the [side] it came from.
class _HomeBound extends Simulation {
  _HomeBound(this.inner, {required this.side});

  final Simulation inner;
  final double side;

  bool _home(double time) => inner.x(time) * side <= 0;

  @override
  double x(double time) => _home(time) ? 0 : inner.x(time);

  @override
  double dx(double time) => _home(time) ? 0 : inner.dx(time);

  @override
  bool isDone(double time) => _home(time) || inner.isDone(time);
}
