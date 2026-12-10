// How «Agentes» opens (v34, screen «Tocar agentes», and the owner's Fold
// capture of 1 dic, REFERENCIA-capsula-jose.jpg):
//
// - The keyboard goes first (ThreadDetailScreen.tsx:1711-1712,
//   Keyboard.dismiss), and the sheet waits for it to be down.
// - Then it rises at half the screen's height (route-options.ts:115-124 and
//   Stack.tsx:807-814, formSheet with detent 0.5); the list inside scrolls.
// - It never grows from the pill: it slides up into place. It stands where
//   the owner's capture has it, its bottom where the pill was and as wide as
//   the input, the island of the chat's sheets.
// - A tap on the scrim closes it.
//
// It is a popup route of its own, not a Material bottom sheet
// (`test/no_bottom_sheet_contract_test.dart`).
library;

import 'package:flutter/material.dart';

import '../../../design/modal.dart' show HermesScrim;
import '../../../design/tokens.dart' show HermesChrome;
import '../../../theme/app_theme.dart';
import '../../../theme/hermes_tokens.dart' show HermesLiveTiming;
import '../../../theme/motion.dart';
import '../../../theme/work_band_tokens.dart';
import '../../../widgets/pill_morph.dart' show PillMorphSurface;

/// The share of the screen's height the sheet takes (T3's 0.5 detent).
const double workHalfSheetDetent = 0.5;

/// How long the sheet waits at most for the keyboard to go down.
const Duration workHalfSheetKeyboardWait =
    HermesLiveTiming.halfSheetKeyboardWait;

/// Opens [child] at half the screen's height with its bottom where
/// [anchorKey] (the pill) is, as wide as [boundsKey] (the input), after the
/// keyboard is down. [sheetKey] marks its surface.
Future<T?> showWorkHalfSheet<T>(
  BuildContext context, {
  required Widget child,
  GlobalKey? anchorKey,
  GlobalKey? boundsKey,
  Key? sheetKey,
}) async {
  // What the push needs is taken now: closing the keyboard can rebuild the
  // pill that asked (r10_chat_live_test: the sheet never came).
  final navigator = Navigator.of(context);
  final view = View.maybeOf(context);
  double? inset() => view?.viewInsets.bottom;
  final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
  final barrierLabel = MaterialLocalizations.of(
    context,
  ).modalBarrierDismissLabel;
  // T3 closes the keyboard before the sheet; the field does not get it back.
  FocusManager.instance.primaryFocus?.unfocus();
  await _keyboardDown(inset);
  if (!navigator.mounted) return null;
  Rect? rectOf(GlobalKey? key) {
    final box = key?.currentContext?.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize
        ? box.localToGlobal(Offset.zero) & box.size
        : null;
  }

  return navigator.push<T>(
    _HalfSheetRoute<T>(
      anchor: rectOf(anchorKey),
      bounds: rectOf(boundsKey),
      reduceMotion: reduceMotion,
      barrierLabel: barrierLabel,
      sheetKey: sheetKey,
      sheet: child,
    ),
  );
}

/// Waits, a frame at a time, until the keyboard is down (or
/// [workHalfSheetKeyboardWait] passed), so the pill is measured where it
/// stays.
Future<void> _keyboardDown(double? Function() inset) async {
  final until = DateTime.now().add(workHalfSheetKeyboardWait);
  while ((inset() ?? 0) > 0 && DateTime.now().isBefore(until)) {
    WidgetsBinding.instance.scheduleFrame();
    await WidgetsBinding.instance.endOfFrame;
  }
  // Always one frame: the pill is laid out again once the field let go of
  // the focus (r10_chat_live_test: measured before, it was off the screen).
  WidgetsBinding.instance.scheduleFrame();
  await WidgetsBinding.instance.endOfFrame;
}

class _HalfSheetRoute<T> extends PopupRoute<T> {
  _HalfSheetRoute({
    required this.anchor,
    required this.bounds,
    required this.reduceMotion,
    required this.barrierLabel,
    required this.sheetKey,
    required this.sheet,
  });

  final Rect? anchor;
  final Rect? bounds;
  final bool reduceMotion;
  final Key? sheetKey;
  final Widget sheet;

  @override
  final String barrierLabel;

  @override
  bool get barrierDismissible => true;

  @override
  Color get barrierColor => HermesScrim.sheet.color;

  @override
  Duration get transitionDuration =>
      reduceMotion ? Duration.zero : HermesWorkBand.sheetIn;

  @override
  Duration get reverseTransitionDuration =>
      reduceMotion ? Duration.zero : HermesWorkBand.sheetOut;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final media = MediaQuery.of(context);
    final screen = media.size;
    const margin = PillMorphSurface.edgeMargin;
    final room = bounds;
    final double width;
    final double left;
    if (room != null && room.width > 0) {
      // As wide as the input, never wider (nor wider than a sheet).
      width = room.width.clamp(0.0, HermesWorkBand.sheetMaxWidth);
      left = room.left + (room.width - width) / 2;
    } else {
      width = (screen.width - 2 * margin).clamp(
        0.0,
        HermesWorkBand.sheetMaxWidth,
      );
      final centre = anchor?.center.dx ?? screen.width / 2;
      left = (centre - width / 2).clamp(
        margin,
        (screen.width - width - margin).clamp(margin, screen.width),
      );
    }
    // Its bottom where the pill's was, so the input stays in sight; never
    // below the screen.
    final floor = screen.height - media.padding.bottom;
    final at = anchor?.bottom ?? screen.height - media.padding.bottom - 96;
    final edge = at > floor ? floor : at;
    final fits = edge - media.padding.top - margin;
    final half = screen.height * workHalfSheetDetent;
    final height = (half < fits ? half : fits).clamp(0.0, screen.height);
    final chrome = HermesChrome.of(Theme.of(context).hermes);
    final surface = Material(
      key: sheetKey,
      color: chrome.opaque,
      surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(PillMorphSurface.sheetRadius),
        side: BorderSide(color: chrome.line),
      ),
      child: sheet,
    );
    return Stack(
      children: [
        Positioned(
          left: left,
          width: width,
          bottom: screen.height - edge,
          height: height,
          child: reduceMotion
              ? surface
              : SlideTransition(
                  position:
                      Tween(
                        begin: const Offset(0, 0.25),
                        end: Offset.zero,
                      ).animate(
                        CurvedAnimation(
                          parent: animation,
                          curve: HermesMotion.emphasized,
                          reverseCurve: HermesMotion.exit,
                        ),
                      ),
                  child: FadeTransition(opacity: animation, child: surface),
                ),
        ),
      ],
    );
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => child;
}
