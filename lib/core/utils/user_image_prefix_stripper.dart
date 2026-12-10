/// Lifts Hermes server-persisted image-attachment prefixes out of a user's
/// stored message into canonical `@image:<path>` references so the chat bubble
/// renders the attachment preview/card instead of raw model instructions.
///
/// Only the exact server formats emitted by Hermes Agent are stripped, and only
/// at the start of the message so user-written text quoting them is untouched:
///
/// * `tui_gateway/session_history.py` (`_build_image_ref_message`):
///   `[The user attached an image: <name>]\n[Examine it with the vision_analyze tool using image_url: <path>]`
/// * `hermes_cli/cli_stream_mixin.py` (`_preprocess_images_with_vision`):
///   - `[The user attached an image. Here's what it contains:\n<desc>]\n[If you need a closer look, use vision_analyze with image_url: <path>]`
///   - `[The user attached an image but it couldn't be analyzed. You can try examining it with vision_analyze using image_url: <path>]`
///   - `[The user attached an image but analysis failed (<err>). You can try examining it with vision_analyze using image_url: <path>]`
library;

/// Matches one leading server-persisted image prefix block, terminated either
/// by a blank line (`\n\n`) before the next block/user text or by end-of-text.
final RegExp _leadingImageRefBlock = RegExp(
  r'^\[The user attached an image: [^\r\n]+\]\r?\n'
  r'\[Examine it with the vision_analyze tool using image_url: ([^\r\n]+)\]'
  r'(?:\r?\n\r?\n|$)',
);

final RegExp _leadingVisionDescribedBlock = RegExp(
  r"^\[The user attached an image\. Here's what it contains:\r?\n"
  r'[\s\S]*?\]\r?\n'
  r'\[If you need a closer look, use vision_analyze with image_url: ([^\r\n]+)\]'
  r'(?:\r?\n\r?\n|$)',
);

final RegExp _leadingVisionFallbackBlock = RegExp(
  r"^\[The user attached an image but (?:it couldn't be analyzed|analysis failed \([^\r\n]*\))\. "
  r'You can try examining it with vision_analyze using image_url: ([^\r\n]+)\]'
  r'(?:\r?\n\r?\n|$)',
);

final List<RegExp> _leadingImageBlocks = <RegExp>[
  _leadingImageRefBlock,
  _leadingVisionDescribedBlock,
  _leadingVisionFallbackBlock,
];

/// Desktop `formatRefValue` (`directive-text.tsx`): a value with spaces is
/// quoted.
String formatContextReferenceValue(String value) {
  if (!value.contains(RegExp(r'\s'))) return value;
  if (!value.contains('`')) return '`$value`';
  if (!value.contains('"')) return '"$value"';
  return "'$value'";
}

/// Strips any consecutive leading Hermes image-attachment instruction blocks
/// from [raw] and returns the remaining text alongside the lifted `@image:`
/// directive lines in order.
({String text, List<String> refs}) liftUserImagePrefixes(String raw) {
  if (!raw.startsWith('[The user attached an image')) {
    return (text: raw, refs: const []);
  }
  var remaining = raw;
  final refs = <String>[];
  while (remaining.startsWith('[The user attached an image')) {
    RegExpMatch? matched;
    for (final pattern in _leadingImageBlocks) {
      matched = pattern.firstMatch(remaining);
      if (matched != null) break;
    }
    if (matched == null) break;
    final path = matched.group(1)?.trim() ?? '';
    if (path.isEmpty) break;
    refs.add('@image:${formatContextReferenceValue(path)}');
    remaining = remaining.substring(matched.end);
  }
  if (refs.isEmpty) return (text: raw, refs: const []);
  return (text: remaining, refs: List<String>.unmodifiable(refs));
}
