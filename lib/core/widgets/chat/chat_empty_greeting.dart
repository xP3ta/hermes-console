// L2 · chat vacío v60-B (the owner, 04-dic): T3's empty chat with the Console
// mark in the theme's ink (white on a dark theme), «¿En qué trabajamos?» in
// the middle and, right above the input, the chips of the folder and of the
// profile with its sprite.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../../l10n/app_localizations.dart';
import '../../design/hicons.dart';
import '../../screens/onboarding/onboarding_motion.dart' show ConsoleMark;
import '../../theme/app_theme.dart';
import '../../theme/hermes_tokens.dart';
import '../../theme/theme_contrast.dart';

/// What a new chat shows before its first message.
///
/// The mark and the greeting are centred in the room left between the
/// header ([topGap]) and the chips; the chips ([chips]) sit [bottomGap]
/// above the bottom, right over the input. Nothing here sends, picks or
/// moves anything: the chips are the chat's own (folder, branch, profile).
///
/// When the room left can't hold the chips whole (on its side with the
/// keyboard up only ~44 dp stay between the header and the input), they
/// step aside until it can: never cut, and never shrunk under their 48 dp
/// touch.
class ChatEmptyGreeting extends StatelessWidget {
  const ChatEmptyGreeting({
    super.key,
    this.chips = const [],
    this.topGap = 0,
    this.bottomGap = 0,
    this.above,
  });

  /// The folder, branch and profile chips, in one centred run that wraps.
  final List<Widget> chips;

  /// What the header covers at the top.
  final double topGap;

  /// What the input (and anything riding on it) covers at the bottom.
  final double bottomGap;

  /// Room kept above the mark (the companion's, when it is on screen).
  final Widget? above;

  /// The mark's size (v60-B).
  static const double markSize = HermesSpace.x8 + HermesSpace.x3;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Padding(
      padding: EdgeInsets.only(top: topGap, bottom: bottomGap),
      child: LayoutBuilder(
        builder: (context, box) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: HermesSpace.x6,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ?above,
                        ExcludeSemantics(
                          child: SizedBox.square(
                            key: const ValueKey('chat-empty-logo'),
                            dimension: markSize,
                            child: ConsoleMark(
                              size: markSize,
                              color: colors.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(height: HermesSpace.x5),
                        Text(
                          Strings.of(context).chatEmptyGreeting,
                          key: const ValueKey('chat-empty-greeting'),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: HermesType.displaySize,
                            fontWeight: FontWeight.w600,
                            color: colors.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (chips.isNotEmpty)
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: box.maxHeight),
                child: _WholeOrNothing(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: HermesSpace.x3,
                    ),
                    child: Wrap(
                      key: const ValueKey('chat-empty-chips'),
                      alignment: WrapAlignment.center,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: HermesSpace.x2,
                      children: chips,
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

/// Shows [child] at its own height when that fits the height it is given;
/// otherwise takes no height and neither paints it, lets it be touched nor
/// reads it out. The child stays mounted, so nothing in it restarts when the
/// room comes back.
class _WholeOrNothing extends SingleChildRenderObjectWidget {
  const _WholeOrNothing({required Widget super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderWholeOrNothing();
}

class _RenderWholeOrNothing extends RenderProxyBox {
  bool _fits = true;

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final own = child!.getDryLayout(
      constraints.copyWith(minHeight: 0, maxHeight: double.infinity),
    );
    return constraints.constrain(
      own.height <= constraints.maxHeight ? own : Size(own.width, 0),
    );
  }

  @override
  void performLayout() {
    final child = this.child!;
    child.layout(
      constraints.copyWith(minHeight: 0, maxHeight: double.infinity),
      parentUsesSize: true,
    );
    _fits = child.size.height <= constraints.maxHeight;
    size = constraints.constrain(
      _fits ? child.size : Size(child.size.width, 0),
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_fits) super.paint(context, offset);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      _fits && super.hitTestChildren(result, position: position);

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (_fits) super.visitChildrenForSemantics(visitor);
  }
}

/// A chip of a new chat (v60-B): a 32 dp stadium in the theme's surface,
/// opaque so it reads over a chat photo, touched on 48 dp. [leading] is an
/// icon or a sprite; [chevron] says it opens a choice. Without [onTap] it
/// only says what it shows.
class ChatDraftChip extends StatelessWidget {
  const ChatDraftChip({
    super.key,
    required this.leading,
    required this.label,
    this.onTap,
    this.chevron = false,
    this.semanticsLabel,
  });

  final Widget leading;
  final String label;
  final VoidCallback? onTap;
  final bool chevron;

  /// What a screen reader hears; null: [label].
  final String? semanticsLabel;

  /// The drawn chip's height.
  static const double faceHeight = HermesSpace.x8;

  /// The icon or sprite inside it.
  static const double leadingSize = HermesSpace.x5;

  /// Widest a chip's label may grow before it gives way.
  static const double maxLabelWidth = 220;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final ink = onTap == null ? colors.textSecondary : colors.textPrimary;
    final face = DecoratedBox(
      key: const ValueKey('chat-draft-chip-face'),
      decoration: ShapeDecoration(
        color: ThemeContrast.composite(colors.surface, colors.background),
        shape: StadiumBorder(side: BorderSide(color: colors.divider)),
      ),
      child: SizedBox(
        height: faceHeight,
        child: Padding(
          padding: EdgeInsetsDirectional.only(
            start: HermesSpace.x2,
            end: chevron ? HermesSpace.x2 : HermesSpace.x3,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconTheme(
                data: IconThemeData(size: leadingSize, color: ink),
                child: SizedBox.square(
                  dimension: leadingSize,
                  child: Center(child: leading),
                ),
              ),
              const SizedBox(width: HermesSpace.x2),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: maxLabelWidth),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: HermesType.valueSize,
                    fontWeight: FontWeight.w500,
                    color: ink,
                  ),
                ),
              ),
              if (chevron) ...[
                const SizedBox(width: HermesSpace.x1),
                Icon(
                  HIcons.expand_more_rounded,
                  size: HermesSpace.x4,
                  color: colors.textSecondary,
                ),
              ],
            ],
          ),
        ),
      ),
    );
    return Semantics(
      button: onTap != null,
      label: semanticsLabel ?? label,
      excludeSemantics: true,
      child: InkResponse(
        onTap: onTap,
        containedInkWell: true,
        customBorder: const StadiumBorder(),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: HermesSpace.tap),
          child: Center(widthFactor: 1, heightFactor: 1, child: face),
        ),
      ),
    );
  }
}
