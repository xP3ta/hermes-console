/// Silent replies (`[SILENT]`, `NO_REPLY`…): the agent chose not to answer.
///
/// Two scopes, and a real reply is never hidden in either:
/// - Bot Chat (`botChat: true`): a copy of the interactive rules of Hermes
///   0.23.4 `gateway/response_filters.py`, which the server applies only to
///   that surface (`tui_gateway/prompt_turn.py` `_is_bot_mode_session`).
/// - Every other chat (the default): only the exact, unambiguous markers.
///   `[SILENT]`, `NO_REPLY` or `NO REPLY` as the whole reply, and `[SILENT]`
///   or `NO_REPLY` on their own closing line. «Silent.», «SILENT», «沉默» or
///   «审核» are words a reply may well be, so they are shown. Desktop filters
///   nothing in its chats.
///
/// The server always stores the row as written, so Console applies the rules
/// to what it shows, speaks and notifies; the transcript is never rewritten.
/// The loose cron/webhook rules (prefix, damaged marker) are not copied: they
/// belong to autonomous lanes, and here they would swallow real replies.
library;

/// Whole replies a chat outside Bot Chat treats as silent, exactly as
/// written (case included) apart from surrounding blank space.
const Set<String> exactSilentReplies = {'[SILENT]', 'NO_REPLY', 'NO REPLY'};

/// Closing lines a chat outside Bot Chat drops, exactly as written.
const Set<String> exactClosingSilenceMarkers = {'[SILENT]', 'NO_REPLY'};

/// `LIVE_GATEWAY_SILENT_MARKERS`.
const Set<String> silentReplyMarkers = {
  '[SILENT]',
  'SILENT',
  'NO_REPLY',
  'NO REPLY',
  '[静默]',
  '静默',
  '[沉默]',
  '沉默',
  '[审核]',
  '审核',
};

const int _markerLengthCap = 64;

// Python's `str.split()` / `str.strip()` whitespace.
const String _ws =
    r'[\u0009-\u000d\u001c- \u0085   - '
    r'    　]';
final RegExp _wsRun = RegExp('$_ws+');
final RegExp _formatChars = RegExp(r'\p{Cf}', unicode: true);
final RegExp _punctuation = RegExp(r'^\p{P}$', unicode: true);
final RegExp _paddingAfterBracket = RegExp('\\[$_ws+');
final RegExp _paddingBeforeBracket = RegExp('$_ws+\\]');

bool _isSpace(int unit) =>
    unit >= 0x09 && unit <= 0x0d ||
    unit >= 0x1c && unit <= 0x20 ||
    unit == 0x85 ||
    unit == 0xa0 ||
    unit == 0x1680 ||
    unit >= 0x2000 && unit <= 0x200a ||
    unit == 0x2028 ||
    unit == 0x2029 ||
    unit == 0x202f ||
    unit == 0x205f ||
    unit == 0x3000;

// Loops, not `\s+$`: these run on whole replies at every streamed word.
String _rstrip(String text) {
  var end = text.length;
  while (end > 0 && _isSpace(text.codeUnitAt(end - 1))) {
    end--;
  }
  return text.substring(0, end);
}

String _strip(String text) {
  final trimmed = _rstrip(text);
  var start = 0;
  while (start < trimmed.length && _isSpace(trimmed.codeUnitAt(start))) {
    start++;
  }
  return trimmed.substring(start);
}

String _canonical(String text) => _strip(text.replaceAll(_formatChars, ''))
    .toUpperCase()
    .split(_wsRun)
    .where((part) => part.isNotEmpty)
    .join(' ')
    .replaceAll(_paddingAfterBracket, '[')
    .replaceAll(_paddingBeforeBracket, ']');

// Square brackets stay structural so a malformed `[SILENT` is not `SILENT`.
bool _isEdgePunctuation(int rune) {
  if (rune == 0x5b || rune == 0x5d) return false;
  return _punctuation.hasMatch(String.fromCharCode(rune));
}

String _stripEdgePunctuation(String text) {
  final runes = text.runes.toList(growable: false);
  var start = 0;
  var end = runes.length;
  while (start < end && _isEdgePunctuation(runes[start])) {
    start++;
  }
  while (end > start && _isEdgePunctuation(runes[end - 1])) {
    end--;
  }
  return _strip(String.fromCharCodes(runes, start, end));
}

/// Canonical forms of a marker-sized text; empty when it cannot be a marker.
List<String> _candidates(String text) {
  final stripped = _strip(text);
  // A code point is at most two units: the length bounds the rune count.
  if (stripped.isEmpty ||
      stripped.length > _markerLengthCap * 2 ||
      stripped.runes.length > _markerLengthCap) {
    return const [];
  }
  final bare = _stripEdgePunctuation(stripped);
  return [_canonical(stripped), if (bare != stripped) _canonical(bare)];
}

/// True only when [text] is exactly a silence marker (prose that mentions one
/// is not, and neither is a blank reply). [botChat] applies the server's full
/// Bot Chat rules; otherwise only [exactSilentReplies] count.
bool isSilentReply(String text, {bool botChat = false}) => botChat
    ? _candidates(text).any(silentReplyMarkers.contains)
    : exactSilentReplies.contains(_strip(text));

/// True while [text] could still become a bare silence marker.
bool isPartialSilenceMarker(String text, {bool botChat = false}) {
  if (!botChat) return _isExactPrefix(text, exactSilentReplies);
  return _candidates(text).any(
    (candidate) =>
        candidate.isNotEmpty &&
        silentReplyMarkers.any((marker) => marker.startsWith(candidate)),
  );
}

// Exact rules: a reply still being written may become one of [markers] only
// while it is a case-sensitive prefix of one (blank space around it aside).
bool _isExactPrefix(String text, Set<String> markers) {
  final stripped = _strip(text);
  return stripped.isNotEmpty &&
      markers.any((marker) => marker.startsWith(stripped));
}

bool _isClosingMarker(String line, {required bool botChat}) => botChat
    ? isSilentReply(line, botChat: true)
    : exactClosingSilenceMarkers.contains(_strip(line));

bool _mayBecomeClosingMarker(String line, {required bool botChat}) => botChat
    ? isPartialSilenceMarker(line, botChat: true)
    : _isExactPrefix(line, exactClosingSilenceMarkers);

/// Where the last line starts and what precedes it, ignoring trailing blank
/// space; null when there is only one line.
({int start, String head, String tail})? _lastLine(String text) {
  final trimmed = _rstrip(text);
  final newline = trimmed.lastIndexOf('\n');
  if (newline < 0) return null;
  final head = _rstrip(trimmed.substring(0, newline));
  if (head.isEmpty) return null;
  return (start: newline + 1, head: head, tail: trimmed.substring(newline + 1));
}

/// Drops a marker that closes a real reply on its own line; a bare marker is
/// returned unchanged ([isSilentReply] decides that one).
String stripTrailingSilenceMarker(String text, {bool botChat = false}) {
  final last = _lastLine(text);
  return last != null && _isClosingMarker(last.tail, botChat: botChat)
      ? last.head
      : text;
}

final RegExp _closedThinking = RegExp(
  r'^(?:\s*<(think|thinking)>[\s\S]*?</\1>)+\s*',
  caseSensitive: false,
);

// Inline reasoning is not the reply: the rules read what follows it.
String _afterThinking(String content, String Function(String) visible) {
  final thinking = content.contains('<')
      ? _closedThinking.firstMatch(content)?.group(0)
      : null;
  if (thinking == null) return visible(content);
  final reply = content.substring(thinking.length);
  final shown = visible(reply);
  return shown == reply ? content : '$thinking$shown';
}

/// What a completed, successful reply shows: nothing when it is a marker,
/// without its closing marker line otherwise. [botChat] as in [isSilentReply].
String completedVisibleReply(String content, {bool botChat = false}) =>
    _afterThinking(
      content,
      (reply) => isSilentReply(reply, botChat: botChat)
          ? ''
          : stripTrailingSilenceMarker(reply, botChat: botChat),
    );

/// What a reply still being written shows (`SilenceMarkerStreamHold`): nothing
/// while it may become a bare marker, all but the last line while that line
/// may become a closing one. What was shown is never taken back.
String streamingVisibleReply(String content, {bool botChat = false}) =>
    _afterThinking(content, (reply) {
      if (isPartialSilenceMarker(reply, botChat: botChat)) return '';
      final last = _lastLine(reply);
      return last != null &&
              _mayBecomeClosingMarker(last.tail, botChat: botChat)
          ? reply.substring(0, last.start)
          : reply;
    });
