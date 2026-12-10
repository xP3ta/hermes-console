import 'package:flutter/widgets.dart';

/// The one place the app decides whether to draw its high-contrast look.
///
/// Every piece that used to read `MediaQuery.highContrastOf` asks here
/// instead; nothing else in `lib/` reads the platform's high contrast.
abstract final class HermesContrast {
  /// Always false (r150-contraste, the owner's decision: the app looks THE SAME
  /// on every phone, whatever the system's contrast setting says).
  ///
  /// WHY: Android's contrast slider at a moderate value (Pixel, `settings
  /// secure contrast_level=0.5`) reaches Flutter as
  /// `MediaQuery.highContrast == true`. With the same APK (14069) the Pixel
  /// 9 Pro then drew the app flat (the plain effort bar in «Modelo y
  /// sesión», no ambient light, no glass on the surfaces, an opaque dock)
  /// while the Fold drew it whole; with `contrast_level=0.0` both matched.
  ///
  /// The cost, accepted: a person who turns on Android's real high contrast
  /// no longer gets the app's simplified look. The themes' own contrast
  /// (every ink at AA on its surface) and reduced motion
  /// (`MediaQuery.disableAnimationsOf`) are untouched.
  ///
  /// [context] stays in the signature so a future decision (a setting of
  /// the app's own, say) can read the tree again without touching callers;
  /// today it is deliberately not read, so no piece rebuilds when the
  /// system's contrast changes.
  static bool isHigh(BuildContext context) => false;
}
