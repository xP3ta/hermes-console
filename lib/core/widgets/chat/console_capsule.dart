// The capsule over the chat box and its «go to the end» arrow, as T3's
// floating working control (apps/mobile/src/features/threads/
// floating-working-control.tsx, 7c4f882) with Console's colours (v34):
//
//   ( 👥 2/4 | ≡ 1 en cola )  (↓)
//
// The capsule is 44 dp tall and round, with a 1 dp line and a soft shadow
// (:348); each segment has 12 dp at each side (:217, :270, :289), a 16×1
// line before it (:219, :272, :292), 12 dp text of weight 500 (:274) and
// 13 dp icons (:273, :294). The arrow is a 44 dp circle with the same
// ground, 16 dp from the capsule (:336, :345, :362, :554-564); with no
// capsule it sits alone, centred over the box (:366-395).
//
// The chat lays a [ConsoleScrollToEndScope] around its capsule and box: a
// capsule drawn inside it puts the arrow beside itself
// ([ConsoleCapsuleArrow]); with none drawn, [ConsoleLoneScrollToEnd]
// draws it alone.
library;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;

import '../../../l10n/app_localizations.dart';
import '../../design/hicons.dart';
import '../../theme/app_theme.dart';
import '../../theme/hermes_tokens.dart' show HermesShade;

/// T3's capsule measures (floating-working-control.tsx).
abstract final class ConsoleCapsule {
  /// 32 dp, the size 1.4.4 drew its pill and its arrow with
  /// (8f87e2c2e delegated_work_pill.dart:419, chat_screen.dart:29175);
  /// ronda 1: T3's h-11 (:348, :362) read too big on the Fold.
  static const double height = 32;

  /// The target of the arrow: every control's 48 around its circle.
  static const double tap = 48;

  /// px-3 of each segment (:217, :270, :289).
  static const double segmentPadding = 12;

  /// The h-4 w-px line before a segment (:219, :272, :292).
  static const double separatorHeight = 16;
  static const double separatorWidth = 1;

  /// text-xs font-t3-medium (:274, :296).
  static const double fontSize = 12;
  static const FontWeight fontWeight = FontWeight.w500;

  /// size={13} (:273, :294).
  static const double icon = 13;

  /// gap-1.5 of the agents segment (:270), gap-2 of the queue's (:289).
  static const double agentsGap = 6;
  static const double queueGap = 8;

  /// gap-4 between the capsule and the arrow (:345).
  static const double arrowGap = 16;

  /// The arrow's chevron (the mock's 16 dp).
  static const double arrowIcon = 16;

  /// The text of a segment, in [color].
  static TextStyle text(Color color) => TextStyle(
    fontSize: fontSize,
    fontWeight: fontWeight,
    color: color,
    fontFeatures: const [FontFeature.tabularFigures()],
  );

  /// shadow-md shadow-black/10 (:348).
  static const List<BoxShadow> shadow = [
    BoxShadow(
      color: HermesShade.black10,
      offset: Offset(0, 4),
      blurRadius: 6,
      spreadRadius: -1,
    ),
    BoxShadow(
      color: HermesShade.black10,
      offset: Offset(0, 2),
      blurRadius: 4,
      spreadRadius: -2,
    ),
  ];

  /// The round ground of the capsule and of the arrow: Console's surface,
  /// a 1 dp line in the divider colour and the soft shadow.
  static ShapeDecoration decoration(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return ShapeDecoration(
      color: colors.surfaceVariant,
      shape: StadiumBorder(side: BorderSide(color: colors.divider)),
      shadows: shadow,
    );
  }
}

/// The 16×1 line before every segment but the first.
class ConsoleCapsuleSeparator extends StatelessWidget {
  const ConsoleCapsuleSeparator({super.key});

  @override
  Widget build(BuildContext context) => Container(
    key: const ValueKey('work-pill-separator'),
    width: ConsoleCapsule.separatorWidth,
    height: ConsoleCapsule.separatorHeight,
    color: Theme.of(context).hermes.divider,
  );
}

/// What the chat tells its capsule about the way to the end.
class ConsoleScrollToEndScope extends StatefulWidget {
  const ConsoleScrollToEndScope({
    required this.away,
    required this.onTap,
    required this.child,
    this.capsules,
    super.key,
  });

  /// Shared by two scopes over one chat (the box's and the lone arrow's,
  /// laid apart): how many capsules carry the arrow. Null: its own.
  final ValueNotifier<int>? capsules;

  /// The reader is away from the end: the arrow shows.
  final ValueListenable<bool> away;

  /// Back to the end.
  final VoidCallback onTap;

  final Widget child;

  /// The scope around [context], if any.
  static ConsoleScrollToEndData? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ScrollToEndInherited>()?.data;

  @override
  State<ConsoleScrollToEndScope> createState() =>
      _ConsoleScrollToEndScopeState();
}

/// The scope's data: [away], [onTap] and how many capsules carry the
/// arrow now ([capsules]); with none, the lone arrow draws it.
@immutable
class ConsoleScrollToEndData {
  const ConsoleScrollToEndData({
    required this.away,
    required this.onTap,
    required this.capsules,
  });

  final ValueListenable<bool> away;
  final VoidCallback onTap;
  final ValueNotifier<int> capsules;
}

class _ConsoleScrollToEndScopeState extends State<ConsoleScrollToEndScope> {
  final ValueNotifier<int> _capsules = ValueNotifier(0);

  @override
  void dispose() {
    _capsules.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _ScrollToEndInherited(
    data: ConsoleScrollToEndData(
      away: widget.away,
      onTap: widget.onTap,
      capsules: widget.capsules ?? _capsules,
    ),
    child: widget.child,
  );
}

class _ScrollToEndInherited extends InheritedWidget {
  const _ScrollToEndInherited({required this.data, required super.child});

  final ConsoleScrollToEndData data;

  @override
  bool updateShouldNotify(_ScrollToEndInherited old) =>
      old.data.away != data.away ||
      old.data.onTap != data.onTap ||
      old.data.capsules != data.capsules;
}

/// The round «go to the end» button (T3's ScrollToEndButton,
/// :554-564), [ConsoleCapsule.height] across inside a 48 dp target: the
/// capsule's ground, a chevron down.
class ConsoleScrollToEndButton extends StatelessWidget {
  const ConsoleScrollToEndButton({required this.onTap, super.key});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Semantics(
      button: true,
      label: Strings.of(context).chaScrollToBottom,
      onTap: onTap,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox.square(
          dimension: ConsoleCapsule.tap,
          child: Center(
            child: Container(
              key: const ValueKey('console-scroll-to-end'),
              width: ConsoleCapsule.height,
              height: ConsoleCapsule.height,
              decoration: ConsoleCapsule.decoration(context),
              alignment: Alignment.center,
              child: Icon(
                HIcons.keyboard_arrow_down_rounded,
                size: ConsoleCapsule.arrowIcon,
                color: colors.textPrimary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The arrow beside a drawn capsule (16 dp from it) while the reader is
/// away from the end. Mounted with the capsule, it tells the scope a
/// capsule carries the arrow, so the lone one stays away. Nothing
/// without a scope.
class ConsoleCapsuleArrow extends StatefulWidget {
  const ConsoleCapsuleArrow({super.key});

  @override
  State<ConsoleCapsuleArrow> createState() => _ConsoleCapsuleArrowState();
}

class _ConsoleCapsuleArrowState extends State<ConsoleCapsuleArrow> {
  ValueNotifier<int>? _claimed;

  /// Counts are changed after the frame: never while another widget
  /// builds.
  void _change(ValueNotifier<int> capsules, int by) {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      try {
        capsules.value += by;
      } on FlutterError {
        // The scope went with this frame: nothing to tell.
      }
    });
    SchedulerBinding.instance.scheduleFrame();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final capsules = ConsoleScrollToEndScope.maybeOf(context)?.capsules;
    if (capsules == _claimed) return;
    if (_claimed case final old?) _change(old, -1);
    if (capsules != null) _change(capsules, 1);
    _claimed = capsules;
  }

  @override
  void dispose() {
    if (_claimed case final old?) _change(old, -1);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scope = ConsoleScrollToEndScope.maybeOf(context);
    if (scope == null) return const SizedBox.shrink();
    return ValueListenableBuilder<bool>(
      valueListenable: scope.away,
      builder: (context, away, _) => away
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // The target's margin is part of the 16 dp gap.
                const SizedBox(
                  width:
                      ConsoleCapsule.arrowGap -
                      (ConsoleCapsule.tap - ConsoleCapsule.height) / 2,
                ),
                ConsoleScrollToEndButton(onTap: scope.onTap),
              ],
            )
          : const SizedBox.shrink(),
    );
  }
}

/// The arrow alone, centred (T3 :366-395): while the reader is away from
/// the end and no capsule carries it. Lay it over the chat, just above
/// the box.
class ConsoleLoneScrollToEnd extends StatelessWidget {
  const ConsoleLoneScrollToEnd({super.key});

  @override
  Widget build(BuildContext context) {
    final scope = ConsoleScrollToEndScope.maybeOf(context);
    if (scope == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: Listenable.merge([scope.away, scope.capsules]),
      builder: (context, _) => scope.away.value && scope.capsules.value == 0
          ? Center(
              key: const ValueKey('console-lone-scroll-to-end'),
              child: ConsoleScrollToEndButton(onTap: scope.onTap),
            )
          : const SizedBox.shrink(),
    );
  }
}

/// True while [controller]'s list is more than [threshold] from its end
/// (the newest row at the bottom; a reversed list counts from its start).
class ScrollAwayFromEnd extends ValueNotifier<bool> {
  ScrollAwayFromEnd(this.controller, {this.threshold = 100}) : super(false) {
    controller.addListener(update);
  }

  final ScrollController controller;

  /// How far, in dp, before the arrow shows (the chat's 100).
  final double threshold;

  /// Reads the list again (also after a layout that moved its end).
  void update() {
    if (!controller.hasClients) {
      value = false;
      return;
    }
    final position = controller.position;
    if (!position.hasContentDimensions || !position.hasPixels) return;
    final reversed = axisDirectionIsReversed(position.axisDirection);
    final fromEnd = reversed
        ? position.pixels - position.minScrollExtent
        : position.maxScrollExtent - position.pixels;
    value = fromEnd > threshold;
  }

  @override
  void dispose() {
    controller.removeListener(update);
    super.dispose();
  }
}
