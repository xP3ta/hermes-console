/// The colours of the coding agents' marks, as their sources paint them (see
/// `lib/core/widgets/agent_mark_glyphs.dart`). A brand keeps its own colours,
/// whatever the theme.
library;

import 'package:flutter/painting.dart';

abstract final class AgentMarkColors {
  static const Color claude = Color(0xFFD97757);

  /// The `linearGradient` of Codex.
  static const List<Color> codex = [
    Color(0xFFB1A7FF),
    Color(0xFF7A9DFF),
    Color(0xFF3941FF),
  ];

  /// The `linearGradient` of Gemini CLI, and the plate over it.
  static const List<Color> gemini = [
    Color(0xFFEE4D5D),
    Color(0xFFB381DD),
    Color(0xFF207CFE),
  ];
  static const Color geminiPlate = Color(0xFF1E1E2E);

  static const Color qwen = Color(0xFF082DFF);
}
