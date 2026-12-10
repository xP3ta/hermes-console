// The one stop of the «Trabajando» sheet (v58, the owner): a filled circle of
// 32 dp, the error ink's tint behind its ■, in a 48 dp target. Threads,
// subagents and processes stop with the same button.
import 'package:flutter/material.dart';

import '../design/hicons.dart';
import '../design/tokens.dart' show HermesSpace;
import '../theme/app_theme.dart';

class HermesStopCircle extends StatelessWidget {
  const HermesStopCircle({
    required this.label,
    required this.onPressed,
    this.about,
    super.key,
  });

  /// What a screen reader hears, and the tooltip: «Detener».
  final String label;

  /// What it stops, said after [label].
  final String? about;

  /// Null: shown, disabled (a stop already under way).
  final VoidCallback? onPressed;

  /// The circle.
  static const double size = 32;

  /// The ■ in it.
  static const double glyph = 14;

  /// The error ink at this alpha behind the ■.
  static const double tint = 0.18;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final enabled = onPressed != null;
    return Semantics(
      container: true,
      button: true,
      enabled: enabled,
      label: [label, ?about].join(', '),
      onTap: onPressed,
      excludeSemantics: true,
      child: Tooltip(
        message: label,
        child: SizedBox.square(
          dimension: HermesSpace.tap,
          child: Center(
            child: Material(
              key: const ValueKey('hermes-stop-circle'),
              color: colors.error.withValues(alpha: enabled ? tint : tint / 2),
              shape: const CircleBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onPressed,
                child: SizedBox.square(
                  dimension: size,
                  child: Center(
                    child: Icon(
                      HIcons.stop_rounded,
                      size: glyph,
                      color: enabled
                          ? colors.error
                          : colors.error.withValues(alpha: 0.5),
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
