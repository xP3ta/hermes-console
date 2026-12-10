import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';

/// #235: the Android system bars follow the app's own theme on every screen.
///
/// Flutter reads the style of the navigation bar from the region painted
/// under it; a screen sets nothing there, so without this the bar kept
/// Android's default (the native window theme follows the system, not the
/// theme chosen in Console) or the black of a stock [AppBar]'s style: a light
/// or black bar under a dark Console, or the reverse.
///
/// Wrapped once around the whole navigator (`MaterialApp.builder`), so every
/// route, dialog and sheet inherits it; a region deeper in the tree (an
/// [AppBar] at the top, [SystemBarsOverDark] on a black viewer) still wins
/// where it paints.
///
/// What each Android version does with it (Flutter's own engine rules):
/// - Below Android 15 the bar is opaque: it gets the theme's page colour and
///   icons that read on it (API 26+; older versions keep Android's bar).
/// - From Android 15 (targetSdk 35+) the app is always edge-to-edge and the
///   bar colour is ignored: the page already runs under the bar, and only the
///   icon brightness counts.
/// - Android's own contrast scrim behind 3-button navigation is off
///   ([SystemUiOverlayStyle.systemNavigationBarContrastEnforced] false).
///   Ronda 150 (the owner, build 14066): on its side the bar runs down a side
///   edge, and the scrim painted a light strip there over a dark chat, with
///   the icons white on it. The page under the bar is the app's own and the
///   icons are chosen to read on it, so the scrim has nothing to fix.
/// No screen changes layout: edge-to-edge is not forced on older versions.
class ThemedSystemBars extends StatelessWidget {
  const ThemedSystemBars({super.key, required this.child});

  final Widget child;

  /// The style for [theme]. Status bar: icons only (its colour stays whatever
  /// the screen's app bar sets).
  static SystemUiOverlayStyle styleFor(ThemeData theme) {
    // Always opaque: a translucent bar would show the native window (light)
    // through it again.
    final bar = theme.hermes.background.withAlpha(0xFF);
    // The icons read on the page actually painted under them, not on the
    // theme's declared brightness.
    final dark = ThemeData.estimateBrightnessForColor(bar) == Brightness.dark;
    final icons = dark ? Brightness.light : Brightness.dark;
    return SystemUiOverlayStyle(
      statusBarIconBrightness: icons,
      statusBarBrightness: dark ? Brightness.dark : Brightness.light,
      systemNavigationBarColor: bar,
      systemNavigationBarDividerColor: bar,
      systemNavigationBarIconBrightness: icons,
      systemNavigationBarContrastEnforced: false,
    );
  }

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
    value: styleFor(Theme.of(context)),
    child: child,
  );
}

/// A screen that is black whatever the theme (a video or a zoomed page):
/// a black navigation bar with light icons under it.
class SystemBarsOverDark extends StatelessWidget {
  const SystemBarsOverDark({super.key, required this.child});

  final Widget child;

  static const SystemUiOverlayStyle style = SystemUiOverlayStyle(
    statusBarIconBrightness: Brightness.light,
    statusBarBrightness: Brightness.dark,
    systemNavigationBarColor: Colors.black,
    systemNavigationBarDividerColor: Colors.black,
    systemNavigationBarIconBrightness: Brightness.light,
    systemNavigationBarContrastEnforced: false,
  );

  @override
  Widget build(BuildContext context) =>
      AnnotatedRegion<SystemUiOverlayStyle>(value: style, child: child);
}
