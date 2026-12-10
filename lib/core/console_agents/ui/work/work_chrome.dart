// The one format of the screens that open from Hilos and Conectores (owner,
// 29 nov: «no comparten reglas»): the same header (one line, the theme's
// app bar), the same page padding, one segmented control per screen at the
// scale of [HermesPaneScale], secondary filters as compact chips that
// scroll sideways, and the same loading, empty and error states.
library;

import 'package:flutter/material.dart';

import '../../../design/content.dart'
    show HermesEmptyStateView, HermesInlineNotice;
import '../../../design/hicons.dart';
import '../../../design/tokens.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/console_loader.dart';
import '../../../widgets/hermes_app_bar.dart' show HermesAppBar;
import '../../../widgets/hermes_premium_ui.dart'
    show HermesSegment, HermesSegmentedControl;

/// A second-level screen: one-line title (never a title and a subtitle),
/// optional actions, and either [children] in the page's one scroll or a
/// [body] of its own (a pane with a fixed foot).
class WorkSubpage extends StatelessWidget {
  const WorkSubpage({
    required this.title,
    this.children,
    this.body,
    this.actions,
    this.bottom,
    this.listKey,
    this.padding = HermesPaneScale.page,
    this.pill = false,
    super.key,
  }) : assert((children == null) != (body == null));

  /// The title in a pill between round buttons, as the v2 mocks draw every
  /// page (HermesAppBar's own pill).
  final bool pill;

  final String title;
  final List<Widget>? children;
  final Widget? body;
  final List<Widget>? actions;

  /// Pinned under the scroll (a screen's one primary action).
  final Widget? bottom;
  final Key? listKey;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final content =
        body ?? ListView(key: listKey, padding: padding, children: children!);
    return Scaffold(
      appBar: pill
          ? HermesAppBar(
              title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
              titleInPill: true,
              actions: actions,
            )
          : HermesAppBar(
              title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
              actions: actions,
            ),
      body: SafeArea(
        top: false,
        child: bottom == null
            ? content
            : Column(
                children: [
                  Expanded(child: content),
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      padding.left,
                      HermesSpace.x2,
                      padding.right,
                      HermesSpace.x3,
                    ),
                    child: bottom,
                  ),
                ],
              ),
      ),
    );
  }
}

/// The screen's one segmented control, at the pane scale.
class WorkSegmented<T> extends StatelessWidget {
  const WorkSegmented({
    required this.value,
    required this.segments,
    required this.onChanged,
    super.key,
  });

  final T value;
  final List<HermesSegment<T>> segments;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) => HermesSegmentedControl<T>(
    value: value,
    segments: segments,
    onChanged: onChanged,
    minSegmentHeight: HermesPaneScale.segment,
  );
}

/// One chip of [WorkChips].
class WorkChip<T> {
  const WorkChip({
    required this.value,
    required this.label,
    this.key,
    this.avatar,
  });

  final T value;
  final String label;
  final Key? key;

  /// Before the label: an agent's mark (the one «Cambios», v31-c2).
  final Widget? avatar;
}

/// A secondary filter: compact chips in one row that scrolls sideways, so a
/// long label never pushes the others off the screen.
class WorkChips<T> extends StatelessWidget {
  const WorkChips({
    required this.chips,
    required this.selected,
    required this.onSelected,
    super.key,
  });

  final List<WorkChip<T>> chips;
  final T? selected;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.hermes;
    // The theme's chip style has a colour and no family: take the family of
    // the theme's text, or the label is drawn in the platform's font.
    final base = (theme.textTheme.labelLarge ?? const TextStyle()).merge(
      HermesType.support,
    );
    // A row that scrolls sideways and grows with the text, so every chip
    // keeps its 48 dp target at any text size.
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (var index = 0; index < chips.length; index++) ...[
            if (index > 0) const SizedBox(width: HermesSpace.x2),
            Builder(
              builder: (context) {
                final chip = chips[index];
                final on = chip.value == selected;
                return ChoiceChip(
                  key: chip.key,
                  avatar: chip.avatar,
                  label: Text(
                    chip.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: base.copyWith(
                      color: on ? colors.textPrimary : colors.textSecondary,
                      fontWeight: on ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                  selected: on,
                  showCheckmark: false,
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                  shape: const StadiumBorder(),
                  onSelected: (_) => onSelected(chip.value),
                );
              },
            ),
          ],
        ],
      ),
    );
  }
}

/// Loading: one loader, centred, the same everywhere.
class WorkLoading extends StatelessWidget {
  const WorkLoading({super.key});

  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.symmetric(vertical: HermesSpace.x8),
    child: Center(child: ConsoleLoader.medium()),
  );
}

/// Empty: the design's empty state, without a button unless one is given.
class WorkEmpty extends StatelessWidget {
  const WorkEmpty({
    required this.title,
    this.body,
    this.icon = HIcons.info_outline_rounded,
    this.actionLabel,
    this.onAction,
    this.actionBusy = false,
    super.key,
  });

  final String title;
  final String? body;
  final IconData icon;

  /// One action under the reason (e.g. «Ver lo guardado»).
  final String? actionLabel;
  final VoidCallback? onAction;

  /// The action runs: its button stays, disabled.
  final bool actionBusy;

  @override
  Widget build(BuildContext context) => HermesEmptyStateView(
    icon: icon,
    title: title,
    body: body,
    actionLabel: actionLabel,
    onAction: onAction,
    actionBusy: actionBusy,
  );
}

/// Error: one line in the error tone, with «Reintentar» when it can.
class WorkErrorLine extends StatelessWidget {
  const WorkErrorLine({
    required this.message,
    this.retryLabel,
    this.onRetry,
    super.key,
  });

  final String message;
  final String? retryLabel;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => HermesInlineNotice(
    icon: HIcons.error_outline_rounded,
    tone: HermesStatusTone.error,
    message: message,
    actionLabel: retryLabel,
    onAction: onRetry,
  );
}
