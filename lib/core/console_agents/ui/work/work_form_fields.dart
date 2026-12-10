// The fields of the forms that open from Hilos (mocks v2 04-06): one-line
// fields drawn as capsules with their icon at the start and the hint as the
// only label, the «¿Qué hay que hacer?» box with its count inside, a radio
// row of a group and the small «Necesita servidor» tag. The theme's fill and
// borders, only rounder; nothing here has a colour of its own.
library;

import 'package:flutter/material.dart';

import '../../../design/hicons.dart';
import '../../../design/tokens.dart';
import '../../../theme/app_theme.dart';

/// A capsule field: the theme's decoration with the pill radius, an optional
/// leading [icon] and [hint] as its only label.
InputDecoration workPillDecoration(
  BuildContext context, {
  String? hint,
  IconData? icon,
  String? errorText,
  String? helperText,
  Widget? suffixIcon,
}) {
  final theme = Theme.of(context).inputDecorationTheme;
  const radius = BorderRadius.all(Radius.circular(HermesRadius.tag));
  InputBorder? round(InputBorder? border) => border is OutlineInputBorder
      ? border.copyWith(borderRadius: radius)
      : border;
  final colors = Theme.of(context).hermes;
  return InputDecoration(
    hintText: hint,
    errorText: errorText,
    helperText: helperText,
    helperMaxLines: 2,
    errorMaxLines: 3,
    prefixIcon: icon == null
        ? null
        : Icon(icon, size: 20, color: colors.textSecondary),
    suffixIcon: suffixIcon,
    contentPadding: const EdgeInsets.symmetric(
      horizontal: HermesSpace.x5,
      vertical: HermesSpace.rowH,
    ),
    border: round(theme.border),
    enabledBorder: round(theme.enabledBorder),
    focusedBorder: round(theme.focusedBorder),
    disabledBorder: round(theme.disabledBorder ?? theme.enabledBorder),
    errorBorder: round(theme.errorBorder),
    focusedErrorBorder: round(theme.focusedErrorBorder),
  );
}

/// «¿Qué hay que hacer?»: a box of several lines with the count of what was
/// written at its lower right, inside it (mock 04).
class WorkBriefBox extends StatelessWidget {
  const WorkBriefBox({
    required this.controller,
    required this.hint,
    required this.maxLength,
    this.fieldKey,
    this.onChanged,
    super.key,
  });

  final TextEditingController controller;
  final String hint;
  final int maxLength;
  final Key? fieldKey;
  final ValueChanged<String>? onChanged;

  /// The box's least height (mock 04: 112).
  static const double minHeight = 112;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final input = Theme.of(context).inputDecorationTheme;
    final side = input.enabledBorder is OutlineInputBorder
        ? (input.enabledBorder! as OutlineInputBorder).borderSide
        : BorderSide(color: colors.divider);
    return Container(
      constraints: const BoxConstraints(minHeight: minHeight),
      padding: const EdgeInsets.fromLTRB(
        HermesSpace.x4,
        HermesSpace.x1,
        HermesSpace.x4,
        HermesSpace.x3,
      ),
      decoration: BoxDecoration(
        color: input.fillColor ?? colors.surfaceVariant,
        borderRadius: BorderRadius.circular(HermesRadius.card),
        border: Border.fromBorderSide(side),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: fieldKey,
            controller: controller,
            maxLength: maxLength,
            minLines: 3,
            maxLines: 8,
            onChanged: onChanged,
            style: HermesType.body.copyWith(color: colors.textPrimary),
            // The count is drawn below, inside the box.
            buildCounter:
                (_, {required currentLength, required isFocused, maxLength}) =>
                    null,
            decoration: InputDecoration(
              hintText: hint,
              hintStyle: HermesType.body.copyWith(color: colors.textSecondary),
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              contentPadding: const EdgeInsets.symmetric(
                vertical: HermesSpace.x3,
              ),
            ),
          ),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: controller,
            builder: (context, value, _) => Text(
              '${value.text.characters.length}/$maxLength',
              key: const ValueKey('work-brief-count'),
              textAlign: TextAlign.end,
              style: HermesType.caption.copyWith(color: colors.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}

/// The small tag of an option the server does not offer yet.
class WorkNeedsServerTag extends StatelessWidget {
  const WorkNeedsServerTag(this.label, {super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: HermesSpace.x2,
        vertical: HermesSpace.x1,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(HermesRadius.tag),
        border: Border.all(color: colors.warning.withValues(alpha: 0.4)),
      ),
      child: Text(
        label,
        maxLines: 1,
        style: HermesType.caption.copyWith(
          color: colors.warning,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// A radio mark drawn in the theme's accent (mock 05/06).
class WorkRadioMark extends StatelessWidget {
  const WorkRadioMark({required this.selected, this.enabled = true, super.key});

  final bool selected;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Icon(
      selected ? HIcons.radio_button_checked : HIcons.radio_button_unchecked,
      size: 22,
      color: !enabled
          ? colors.textDisabled
          : selected
          ? colors.accent
          : colors.textSecondary,
    );
  }
}

/// One choice of a group: title, a line under it, and at the right the radio
/// (or [trailing]). [onTap] null draws it muted.
class WorkChoiceRow extends StatelessWidget {
  const WorkChoiceRow({
    required this.title,
    required this.selected,
    this.subtitle,
    this.leading,
    this.trailing,
    this.onTap,
    this.onLongPress,
    this.muted = false,
    this.semanticLabel,
    this.longPressHint,
    super.key,
  });

  final String title;
  final String? subtitle;
  final bool selected;
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool muted;
  final String? semanticLabel;

  /// What a long press does, said to screen readers (it has no mark).
  final String? longPressHint;

  /// Two lines: the mock's 56–58 dp.
  static const double minHeight = 58;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final dim = muted;
    return Semantics(
      label: semanticLabel,
      selected: trailing == null ? selected : null,
      inMutuallyExclusiveGroup: trailing == null,
      enabled: onTap != null || onLongPress != null,
      onLongPressHint: onLongPress == null ? null : longPressHint,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: minHeight),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: HermesPaneScale.cardPadding,
              vertical: HermesSpace.x2,
            ),
            child: Row(
              children: [
                if (leading != null) ...[
                  IconTheme.merge(
                    data: IconThemeData(
                      size: 20,
                      color: dim ? colors.textDisabled : colors.textSecondary,
                    ),
                    child: leading!,
                  ),
                  const SizedBox(width: HermesSpace.x3),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: HermesType.body.copyWith(
                          fontWeight: FontWeight.w600,
                          color: dim
                              ? colors.textSecondary
                              : colors.textPrimary,
                        ),
                      ),
                      if (subtitle != null && subtitle!.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          subtitle!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: HermesType.support.copyWith(
                            // Read-only text of a dimmed option: quieter,
                            // still legible.
                            color: dim
                                ? colors.textTertiary
                                : colors.textSecondary,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: HermesSpace.x3),
                trailing ??
                    WorkRadioMark(selected: selected, enabled: onTap != null),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
