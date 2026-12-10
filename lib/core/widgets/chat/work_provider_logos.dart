// Provider marks for the one work pill (owner's v30): which providers'
// agents are at work, drawn from bundled path data — no request ever leaves
// the phone.
//
// The path data of Claude, Cursor, OpenCode, Grok, Pi, FX and Muse is copied
// unchanged from an MIT-licensed mobile client (its ProviderIcon component
// and its provider packages' `client.ts`; MIT License, Copyright (c) 2026
// T3 Tools Inc.; see THIRD_PARTY_NOTICES.md). Codex is the mark
// the app already ships (agent_mark_glyphs.dart, LobeHub Icons, MIT) and
// Hermes is the Nous Research mark of ProviderLogo. Brand names and marks
// remain trademarks of their owners; they only name the agent beside them.
//
// Generated from the sources; do not edit the path strings by hand.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import '../../theme/provider_mark_colors.dart';
import '../agent_mark_glyphs.dart';
import '../provider_logo.dart' show ProviderLogo, parseSvgPathData;

/// A provider whose agents the work pill can show.
enum WorkProvider {
  claude,
  codex,
  cursor,
  openCode,
  grok,
  pi,
  fx,
  muse,
  hermes,
}

/// The provider of an agent by its id (a thread's `agents[].agent`);
/// Hermes' own for any other.
WorkProvider workProviderOf(String agent) => switch (agent.toLowerCase()) {
  'claude' || 'claude-code' || 'claudecode' => WorkProvider.claude,
  'codex' => WorkProvider.codex,
  'cursor' => WorkProvider.cursor,
  'opencode' => WorkProvider.openCode,
  'grok' => WorkProvider.grok,
  'pi' => WorkProvider.pi,
  'fx' => WorkProvider.fx,
  'muse' => WorkProvider.muse,
  _ => WorkProvider.hermes,
};

/// A `userSpaceOnUse` linear gradient of a mark, in its view box.
class WorkLogoGradient {
  const WorkLogoGradient(this.from, this.to, this.stops);

  final Offset from;
  final Offset to;
  final List<(double, Color)> stops;
}

/// One path of a mark: its data, and its own fill (else the mark's).
class WorkLogoLayer {
  const WorkLogoLayer(
    this.d, {
    this.light,
    this.dark,
    this.evenOdd = false,
    this.gradient,
  });

  final String d;
  final Color? light;
  final Color? dark;
  final bool evenOdd;
  final WorkLogoGradient? gradient;
}

/// A mark: its view box, its fill on light and dark themes, its paths.
class WorkLogo {
  const WorkLogo(
    this.viewBox, {
    required this.light,
    required this.dark,
    required this.layers,
  });

  final Rect viewBox;
  final Color light;
  final Color dark;
  final List<WorkLogoLayer> layers;
}

/// The marks drawn from path data here (Codex and Hermes are drawn by the
/// app's own marks, see [WorkProviderLogo]).
const Map<WorkProvider, WorkLogo> workProviderLogos = {
  WorkProvider.claude: WorkLogo(
    Rect.fromLTWH(0.0, 0.0, 256.0, 257.0),
    light: WorkProviderMarkColors.cD97757,
    dark: WorkProviderMarkColors.cD97757,
    layers: [
      WorkLogoLayer(
        'm50.228 170.321 50.357-28.257.843-2.463-.843-1.361h-2.462l-8'
        '.426-.518-28.775-.778-24.952-1.037-24.175-1.296-6.092-1.297L'
        '0 125.796l.583-3.759 5.12-3.434 7.324.648 16.202 1.101 24.30'
        '4 1.685 17.629 1.037 26.118 2.722h4.148l.583-1.685-1.426-1.0'
        '37-1.101-1.037-25.147-17.045-27.22-18.017-14.258-10.37-7.713'
        '-5.25-3.888-4.925-1.685-10.758 7-7.713 9.397.649 2.398.648 9'
        '.527 7.323 20.35 15.75L94.817 91.9l3.889 3.24 1.555-1.102.19'
        '5-.777-1.75-2.917-14.453-26.118-15.425-26.572-6.87-11.018-1.'
        '814-6.61c-.648-2.723-1.102-4.991-1.102-7.778l7.972-10.823L71'
        '.42 0 82.05 1.426l4.472 3.888 6.61 15.101 10.694 23.786 16.5'
        '91 32.34 4.861 9.592 2.592 8.879.973 2.722h1.685v-1.556l1.36'
        '-18.211 2.528-22.36 2.463-28.776.843-8.1 4.018-9.722 7.971-5'
        '.25 6.222 2.981 5.12 7.324-.713 4.73-3.046 19.768-5.962 30.9'
        '8-3.889 20.739h2.268l2.593-2.593 10.499-13.934 17.628-22.036'
        ' 7.778-8.749 9.073-9.657 5.833-4.601h11.018l8.1 12.055-3.628'
        ' 12.443-11.342 14.388-9.398 12.184-13.48 18.147-8.426 14.518'
        '.778 1.166 2.01-.194 30.46-6.481 16.462-2.982 19.637-3.37 8.'
        '88 4.148.971 4.213-3.5 8.62-20.998 5.184-24.628 4.926-36.682'
        ' 8.685-.454.324.519.648 16.526 1.555 7.065.389h17.304l32.21 '
        '2.398 8.426 5.574 5.055 6.805-.843 5.184-12.962 6.611-17.498'
        '-4.148-40.83-9.721-14-3.5h-1.944v1.167l11.666 11.406 21.387 '
        '19.314 26.767 24.887 1.36 6.157-3.434 4.86-3.63-.518-23.526-'
        '17.693-9.073-7.972-20.545-17.304h-1.36v1.814l4.73 6.935 25.0'
        '17 37.59 1.296 11.536-1.814 3.76-6.481 2.268-7.13-1.297-14.6'
        '47-20.544-15.1-23.138-12.185-20.739-1.49.843-7.194 77.448-3.'
        '37 3.953-7.778 2.981-6.48-4.925-3.436-7.972 3.435-15.749 4.1'
        '48-20.544 3.37-16.333 3.046-20.285 1.815-6.74-.13-.454-1.49.'
        '194-15.295 20.999-23.267 31.433-18.406 19.702-4.407 1.75-7.6'
        '48-3.954.713-7.064 4.277-6.286 25.47-32.405 15.36-20.092 9.9'
        '17-11.6-.065-1.686h-.583L44.07 198.125l-12.055 1.555-5.185-4'
        '.86.648-7.972 2.463-2.593 20.35-13.999-.064.065Z',
      ),
    ],
  ),
  WorkProvider.cursor: WorkLogo(
    Rect.fromLTWH(0.0, 0.0, 466.73, 532.09),
    light: WorkProviderMarkColors.c26251E,
    dark: WorkProviderMarkColors.cEDECEC,
    layers: [
      WorkLogoLayer(
        'M457.43,125.94L244.42,2.96c-6.84-3.95-15.28-3.95-22.12,0L9.3'
        ',125.94c-5.75,3.32-9.3,9.46-9.3,16.11v247.99c0,6.65,3.55,12.'
        '79,9.3,16.11l213.01,122.98c6.84,3.95,15.28,3.95,22.12,0l213.'
        '01-122.98c5.75-3.32,9.3-9.46,9.3-16.11v-247.99c0-6.65-3.55-1'
        '2.79-9.3-16.11h-.01ZM444.05,151.99l-205.63,356.16c-1.39,2.4-'
        '5.06,1.42-5.06-1.36v-233.21c0-4.66-2.49-8.97-6.53-11.31L24.8'
        '7,145.67c-2.4-1.39-1.42-5.06,1.36-5.06h411.26c5.84,0,9.49,6.'
        '33,6.57,11.39h-.01Z',
      ),
    ],
  ),
  WorkProvider.openCode: WorkLogo(
    Rect.fromLTWH(0.0, 0.0, 32.0, 40.0),
    light: WorkProviderMarkColors.c211E1E,
    dark: WorkProviderMarkColors.cF1ECEC,
    layers: [
      WorkLogoLayer(
        'M24 32H8V16H24V32Z',
        light: WorkProviderMarkColors.cCFCECD,
        dark: WorkProviderMarkColors.c4B4646,
      ),
      WorkLogoLayer('M24 8H8V32H24V8ZM32 40H0V0H32V40Z'),
    ],
  ),
  WorkProvider.grok: WorkLogo(
    Rect.fromLTWH(0.0, 0.0, 24.0, 24.0),
    light: WorkProviderMarkColors.c0F0F0F,
    dark: WorkProviderMarkColors.cF5F5F5,
    layers: [
      WorkLogoLayer(
        'M9.26905 15.284L17.2479 9.36086C17.6391 9.07047 18.1981 9.18'
        '374 18.3845 9.63478C19.3655 12.0135 18.9272 14.8721 16.9755 '
        '16.8349C15.0238 18.7976 12.3082 19.228 9.8261 18.2477L7.1146'
        ' 19.5102C11.0037 22.1834 15.7263 21.5223 18.6774 18.5525C21.'
        '0182 16.1985 21.7432 12.9897 21.0653 10.0961L21.0714 10.1023'
        'C20.0884 5.85143 21.3131 4.15233 23.8218 0.677913C23.8812 0.'
        '595532 23.9406 0.513151 24 0.428711L20.6987 3.74866V3.73836L'
        '9.267 15.2861',
      ),
      WorkLogoLayer(
        'M7.62249 16.7237C4.83113 14.0422 5.3124 9.89222 7.69417 7.49'
        '905C9.45541 5.72786 12.341 5.00497 14.86 6.06768L17.5653 4.8'
        '1138C17.0779 4.45714 16.4533 4.07613 15.7365 3.80839C12.4966'
        ' 2.46764 8.6178 3.13492 5.98413 5.78141C3.45081 8.32904 2.65'
        '415 12.2463 4.02219 15.5889C5.04412 18.0871 3.36889 19.8541 '
        '1.68137 21.6377C1.08337 22.2699 0.483318 22.9022 0 23.5716L7'
        '.62045 16.7257',
      ),
    ],
  ),
  WorkProvider.pi: WorkLogo(
    Rect.fromLTWH(165.29, 165.29, 469.43, 469.43),
    light: WorkProviderMarkColors.c0F0F0F,
    dark: WorkProviderMarkColors.cF5F5F5,
    layers: [
      WorkLogoLayer(
        'M165.29 165.29H517.36V400H400V517.36H282.65V634.72H165.29ZM2'
        '82.65 282.65V400H400V282.65Z',
        evenOdd: true,
      ),
      WorkLogoLayer('M517.36 400H634.72V634.72H517.36Z'),
    ],
  ),
  WorkProvider.fx: WorkLogo(
    Rect.fromLTWH(166.241, 0.0, 155.861, 156.0),
    light: WorkProviderMarkColors.c0F0F0F,
    dark: WorkProviderMarkColors.cF5F5F5,
    layers: [
      WorkLogoLayer(
        'M237.89 0C243.18 0 249.38 1.42 253.03 3.07L255.09 4.01L250.0'
        '8 18.63L247.68 17.75C244.9 16.72 241.94 15.8 238.49 15.8C234'
        '.98 15.8 232.79 16.56 231.08 18.32C229.23 20.23 227.63 23.64'
        ' 226.23 29.76L226.23 29.76L226.23 29.76L225.14 34.85H241.67L'
        '260.43 34.95L260.69 34.95L260.84 35.17L278.85 61.63L296.74 3'
        '4.95H320.87L291.68 76.74L322.1 119.75H299.33L299.18 119.55L2'
        '41.14 40.48L239.35 49.4H222.07L205.69 127.21C203.93 135.71 2'
        '01.19 142.84 196.78 147.87C192.27 153.01 186.2 155.75 178.34'
        ' 155.75C174.18 155.75 170.75 155.11 167.91 154.11L166.24 153'
        '.52V137.18L166.9 137.4L169.53 138.28C172.18 139.16 174.41 13'
        '9.8 177.14 139.8C178.53 139.8 179.7 139.53 180.73 138.98C181'
        '.76 138.43 182.68 137.6 183.52 136.44C185.3 133.99 186.72 13'
        '0.13 187.9 124.67L203.76 49.4H189.87L191.76 39.44L192.04 39.'
        '35L206.82 34.47L208.15 28.64C210.52 18.21 213.77 10.94 218.7'
        '1 6.32C223.74 1.61 230.13 0 237.89 0ZM273.99 99.08L260.07 12'
        '0.25H234.54L261 82.02L273.99 99.08Z',
      ),
    ],
  ),
  WorkProvider.muse: WorkLogo(
    Rect.fromLTWH(0.0, 0.0, 287.56, 191.0),
    light: WorkProviderMarkColors.c0081FB,
    dark: WorkProviderMarkColors.c0081FB,
    layers: [
      WorkLogoLayer(
        'm31.06,125.96c0,10.98 2.41,19.41 5.56,24.51 4.13,6.68 10.29,'
        '9.51 16.57,9.51 8.1,0 15.51-2.01 29.79-21.76 11.44-15.83 24.'
        '92-38.05 33.99-51.98l15.36-23.6c10.67-16.39 23.02-34.61 37.1'
        '8-46.96 11.56-10.08 24.03-15.68 36.58-15.68 21.07,0 41.14,12'
        '.21 56.5,35.11 16.81,25.08 24.97,56.67 24.97,89.27 0,19.38-3'
        '.82,33.62-10.32,44.87-6.28,10.88-18.52,21.75-39.11,21.75l0-3'
        '1.02c17.63,0 22.03-16.2 22.03-34.74 0-26.42-6.16-55.74-19.73'
        '-76.69-9.63-14.86-22.11-23.94-35.84-23.94-14.85,0-26.8,11.2-'
        '40.23,31.17-7.14,10.61-14.47,23.54-22.7,38.13l-9.06,16.05c-1'
        '8.2,32.27-22.81,39.62-31.91,51.75-15.95,21.24-29.57,29.29-47'
        '.5,29.29-21.27,0-34.72-9.21-43.05-23.09-6.8-11.31-10.14-26.1'
        '5-10.14-43.06z',
      ),
      WorkLogoLayer(
        'm24.49,37.3c14.24-21.95 34.79-37.3 58.36-37.3 13.65,0 27.22,'
        '4.04 41.39,15.61 15.5,12.65 32.02,33.48 52.63,67.81l7.39,12.'
        '32c17.84,29.72 27.99,45.01 33.93,52.22 7.64,9.26 12.99,12.02'
        ' 19.94,12.02 17.63,0 22.03-16.2 22.03-34.74l27.4-.86c0,19.38'
        '-3.82,33.62-10.32,44.87-6.28,10.88-18.52,21.75-39.11,21.75-1'
        '2.8,0-24.14-2.78-36.68-14.61-9.64-9.08-20.91-25.21-29.58-39.'
        '71l-25.79-43.08c-12.94-21.62-24.81-37.74-31.68-45.04-7.39-7.'
        '85-16.89-17.33-32.05-17.33-12.27,0-22.69,8.61-31.41,21.78z',
        gradient: WorkLogoGradient(Offset(61.0, 117.0), Offset(259.0, 127.0), [
          (0.0, WorkProviderMarkColors.c0064E1),
          (0.4, WorkProviderMarkColors.c0064E1),
          (0.83, WorkProviderMarkColors.c0073EE),
          (1.0, WorkProviderMarkColors.c0082FB),
        ]),
      ),
      WorkLogoLayer(
        'm82.35,31.23c-12.27,0-22.69,8.61-31.41,21.78-12.33,18.61-19.'
        '88,46.33-19.88,72.95 0,10.98 2.41,19.41 5.56,24.51l-26.48,17'
        '.44c-6.8-11.31-10.14-26.15-10.14-43.06 0-30.75 8.44-62.8 24.'
        '49-87.55 14.24-21.95 34.79-37.3 58.36-37.3z',
        gradient: WorkLogoGradient(Offset(45.0, 139.0), Offset(45.0, 66.0), [
          (0.0, WorkProviderMarkColors.c0082FB),
          (1.0, WorkProviderMarkColors.c0064E0),
        ]),
      ),
    ],
  ),
};

/// One provider's mark, [size] dp square (15 in the work pill).
class WorkProviderLogo extends StatelessWidget {
  const WorkProviderLogo(this.provider, {this.size = 15, super.key});

  final WorkProvider provider;
  final double size;

  @override
  Widget build(BuildContext context) {
    if (provider == WorkProvider.hermes) {
      return ProviderLogo(provider: 'nous', size: size);
    }
    final dark = Theme.of(context).brightness == Brightness.dark;
    final logo = workProviderLogos[provider];
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: logo != null
            ? WorkLogoPainter(logo, dark: dark)
            : _GlyphPainter(
                agentMarkGlyphs['codex']!,
                Theme.of(context).hermes.textPrimary,
              ),
      ),
    );
  }
}

/// The providers at work, side by side with a 5 dp gap (T3's stack).
class WorkProviderLogos extends StatelessWidget {
  const WorkProviderLogos(this.providers, {this.size = 15, super.key});

  /// The gap between two marks.
  static const double gap = 5;

  final List<WorkProvider> providers;
  final double size;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, provider) in providers.indexed) ...[
          if (i > 0) const SizedBox(width: gap),
          WorkProviderLogo(provider, size: size),
        ],
      ],
    ),
  );
}

final Map<String, ui.Path> _paths = {};

ui.Path _path(String d) => _paths.putIfAbsent(d, () => parseSvgPathData(d));

/// Paints a [WorkLogo] contained and centred in its box.
class WorkLogoPainter extends CustomPainter {
  const WorkLogoPainter(this.logo, {required this.dark});

  final WorkLogo logo;
  final bool dark;

  /// The bounds of [layer]'s path, in its mark's view box.
  @visibleForTesting
  static Rect layerBounds(WorkLogoLayer layer) => _path(layer.d).getBounds();

  @override
  void paint(Canvas canvas, Size size) {
    final box = logo.viewBox;
    final scale = math.min(size.width / box.width, size.height / box.height);
    canvas.save();
    canvas.translate(
      (size.width - box.width * scale) / 2,
      (size.height - box.height * scale) / 2,
    );
    canvas.scale(scale);
    canvas.translate(-box.left, -box.top);
    for (final layer in logo.layers) {
      final path = _path(
        layer.d,
      )..fillType = layer.evenOdd ? PathFillType.evenOdd : PathFillType.nonZero;
      final paint = Paint()..isAntiAlias = true;
      final gradient = layer.gradient;
      if (gradient != null) {
        paint.shader = ui.Gradient.linear(
          gradient.from,
          gradient.to,
          [for (final s in gradient.stops) s.$2],
          [for (final s in gradient.stops) s.$1],
        );
      } else {
        paint.color = dark
            ? layer.dark ?? logo.dark
            : layer.light ?? logo.light;
      }
      canvas.drawPath(path, paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(WorkLogoPainter old) =>
      old.logo != logo || old.dark != dark;
}

/// Codex: the app's own mark (24×24 box), as the agents' rows draw it.
class _GlyphPainter extends CustomPainter {
  const _GlyphPainter(this.glyph, this.ink);

  final AgentMarkGlyph glyph;
  final Color ink;

  @override
  void paint(Canvas canvas, Size size) {
    const box = 24.0;
    final scale = math.min(size.width, size.height) / box;
    canvas.save();
    canvas.scale(scale);
    for (final layer in glyph.layers) {
      final path = _path(
        layer.d,
      )..fillType = glyph.evenOdd ? PathFillType.evenOdd : PathFillType.nonZero;
      final paint = Paint()..isAntiAlias = true;
      final gradient = layer.gradient;
      if (gradient != null) {
        paint.shader = gradient.createShader(
          const Rect.fromLTWH(0, 0, box, box),
        );
      } else {
        paint.color = layer.color ?? ink;
      }
      canvas.drawPath(path, paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GlyphPainter old) => old.glyph != glyph || old.ink != ink;
}
