import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../services/chat_wallpaper_store.dart';
import '../../theme/app_theme.dart';

/// The owner's photo under the chat, covered by a veil of the chat's own
/// surface colour ([HermesThemeColors.background], what the chat Scaffold
/// paints) at the opacity of the chosen [ChatWallpaperStrength].
///
/// Without a photo it is an empty box: the chat looks exactly as before.
/// Header, bubbles, composer and sheets keep their own opaque tokens on top.
class ChatWallpaperLayer extends StatelessWidget {
  const ChatWallpaperLayer({super.key, this.store});

  /// Defaults to [ChatWallpaperStore.shared].
  final ChatWallpaperStore? store;

  /// The decode size: the window's longest side in physical pixels. It does
  /// not change with the keyboard, so the photo is decoded once.
  static int decodeSizeOf(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final ratio = MediaQuery.devicePixelRatioOf(context);
    return math.max(1, (size.longestSide * ratio).round());
  }

  @override
  Widget build(BuildContext context) {
    final source = store ?? ChatWallpaperStore.shared;
    return ListenableBuilder(
      listenable: source,
      builder: (context, _) {
        final image = source.image;
        if (image == null) return const SizedBox.shrink();
        final colors = Theme.of(context).hermes;
        final window = MediaQuery.sizeOf(context);
        final decode = decodeSizeOf(context);
        return RepaintBoundary(
          key: const ValueKey('chat-wallpaper'),
          child: ExcludeSemantics(
            // Sized to the window, not to the body: the body shrinks with
            // the keyboard and the photo must not jump or re-scale with it.
            child: OverflowBox(
              alignment: Alignment.topCenter,
              minHeight: window.height,
              maxHeight: window.height,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Image(
                    key: const ValueKey('chat-wallpaper-image'),
                    image: ResizeImage(
                      image,
                      width: decode,
                      height: decode,
                      policy: ResizeImagePolicy.fit,
                      allowUpscaling: false,
                    ),
                    fit: BoxFit.cover,
                    alignment: Alignment.center,
                    gaplessPlayback: true,
                    excludeFromSemantics: true,
                    filterQuality: FilterQuality.medium,
                  ),
                  ColoredBox(
                    key: const ValueKey('chat-wallpaper-veil'),
                    color: colors.background.withValues(
                      alpha: source.strength.veil,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
