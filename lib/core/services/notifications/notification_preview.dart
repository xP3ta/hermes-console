// The short, redacted line a notification may show of a reply or a title.
// Content stays on the phone: this only shapes what the tray displays.
import '../../utils/assistant_content.dart';
import '../../utils/plain_preview.dart';

/// One line without code, reasoning, control characters or Markdown. Redact
/// common credentials before truncating, so a cut cannot expose a partial key.
String notificationPreview(String? raw, {int max = 120}) {
  if (raw == null) return '';
  return plainPreview(
    _head(_redacted(raw), max * 4 < 1000 ? 1000 : max * 4),
    maxChars: max,
  );
}

/// [text] cut to [max] characters, after the redaction: the Markdown pass of
/// [plainPreview] slows down sharply on a long unbroken line, and no more
/// than this ever shows (review 4 M-1).
String _head(String text, int max) {
  if (text.length <= max) return text;
  final runes = text.runes;
  if (runes.length <= max) return text;
  return String.fromCharCodes(runes.take(max));
}

/// Most of a message an expanded notification carries (#233). Android keeps
/// far more (5,120 characters per text) but folds a long card itself; this is
/// what is worth reading in the shade, the rest is one tap away.
const int notificationExpandedTextMax = 1000;

/// Most lines of [notificationExpandedText].
const int notificationExpandedLinesMax = 24;

/// The message for an expandable notification (#233): what
/// [notificationPreview] keeps — no code, reasoning, control characters,
/// Markdown or credentials — but line by line, so the expanded card reads as
/// the reply did. The collapsed card shows its start; Android shows the rest
/// when it is expanded. Empty when nothing readable is left.
String notificationExpandedText(
  String? raw, {
  int max = notificationExpandedTextMax,
}) {
  if (raw == null) return '';
  final lines = <String>[];
  for (final line in _redacted(raw).split(RegExp(r'\r?\n'))) {
    final plain = plainPreview(_head(line, max + max ~/ 2));
    if (plain.isEmpty) continue;
    lines.add(plain);
    if (lines.length == notificationExpandedLinesMax) break;
  }
  final text = lines.join('\n');
  final runes = text.runes.toList(growable: false);
  if (runes.length <= max) return text;
  final cut = String.fromCharCodes(runes.take(max - 1)).trimRight();
  return '$cut…';
}

/// [raw] without code, reasoning, control characters or credentials, but
/// otherwise as written: lines and silence markers kept, nothing cut. For a
/// source that must not hold credentials while it waits for the notice that
/// shapes it ([notificationExpandedText], the silence rules).
String notificationRedactedSource(String raw) => _redacted(raw);

/// Most of a reply [notificationReplySource] redacts: four times what it
/// keeps, so a reply that starts with a lot of code (left out) still fills a
/// notice, while the work stays bounded on the main isolate.
const int notificationRedactedInputMax = 16000;

/// A finished reply as the reply notices take it (#233): redacted like
/// [notificationRedactedSource] and only then cut to [max] characters, so a
/// cut never leaves part of a key readable. Past
/// [notificationRedactedInputMax] characters the rest is not read, and the
/// line that bound falls in is dropped whole: what it cut through, a key
/// included, never shows in part.
String notificationReplySource(String raw, {required int max}) {
  var text = finalizedPublicAssistantText(raw);
  final bounded = text.length > notificationRedactedInputMax;
  if (bounded) text = text.substring(0, notificationRedactedInputMax);
  text = _redacted(text);
  if (bounded) {
    final end = text.lastIndexOf('\n');
    text = end < 0 ? '' : text.substring(0, end);
  }
  final runes = text.runes;
  if (runes.length <= max) return text;
  return '${String.fromCharCodes(runes.take(max))}…';
}

String _redacted(String raw) {
  var text = finalizedPublicAssistantText(raw)
      .replaceAll(RegExp(r'```[\s\S]*?(?:```|$)'), ' ')
      .replaceAll(RegExp(r'~~~[\s\S]*?(?:~~~|$)'), ' ')
      .replaceAll(RegExp(r'^(?: {4}|\t)[^\n]*', multiLine: true), ' ')
      .replaceAll(RegExp(r'`[^`\n]*`'), ' ')
      // `[^<>]`: a `<` never opened by a tag ends the search at the next
      // one, so a long run of them costs little (review 4 M-1).
      .replaceAll(RegExp(r'<[^<>]*>'), ' ')
      .replaceAll(
        RegExp(
          r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]',
        ),
        ' ',
      );
  text = text.replaceAll(
    RegExp(
      r'-----BEGIN [A-Z0-9 ]{1,64}-----[\s\S]*?(?:-----END [A-Z0-9 ]{1,64}-----|$)',
    ),
    '[redacted]',
  );
  text = text.replaceAll(RegExp(r'(https?://)[^/\s@]+@'), '[redacted]@');
  // A password in a URL of any scheme (postgres://user:pw@, redis://:pw@).
  // A bare user (ssh://git@host) is not a secret and stays.
  text = text.replaceAll(
    RegExp(
      r'[a-z][a-z0-9+.-]{0,31}://[^/\s@:]*:[^/\s@]+@',
      caseSensitive: false,
    ),
    '[redacted]@',
  );
  // Secrets that travel in a URL's query: a signed link is a credential.
  text = text.replaceAllMapped(
    RegExp(
      r'([?&](?:key|sig|signature|code|token|access_token|secret|apikey|api_key|x-amz-signature)=)[^&\s#]+',
      caseSensitive: false,
    ),
    (m) => '${m[1]}[redacted]',
  );
  text = text.replaceAll(
    RegExp(r'\bBearer\s+[^\s]+', caseSensitive: false),
    'Bearer [redacted]',
  );
  text = text.replaceAll(
    RegExp(
      // The name may go on after the word (AWS_SECRET_ACCESS_KEY), but only
      // past `_` or `-`, so «Tokens: 1200» stays. A name is only tried from
      // its start (`(?<![\w-])`): tried from every character of a long run,
      // `[\w-]*` made it quadratic (review 4 M-1). Any name the old form
      // matched still matches, as a whole.
      r'''["']?(?<![\w-])[\w-]*(?:api[_-]?key|token|password|passwd|secret|private[_-]?key|access[_-]?key|authorization)(?:[_-][\w-]{0,40})?["']?\s*[:=]\s*(?:"[^"]*"|'[^']*'|[^\s,;}\]]+)''',
      caseSensitive: false,
    ),
    '[redacted]',
  );
  // A Telegram bot token (`<bot id>:<35 characters>`), also inside its API
  // URL (`/bot123456:AA…`).
  text = text.replaceAll(
    RegExp(r'(?<![\d])\d{6,}:[A-Za-z0-9_-]{30,}'),
    '[redacted]',
  );
  text = text.replaceAll(
    RegExp(
      r'\b(?:sk-[A-Za-z0-9_-]{6,}|gh[pousr]_[A-Za-z0-9_]+|github_pat_[A-Za-z0-9_]+|xox[baprs]-[A-Za-z0-9-]+|(?:AKIA|ASIA)[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{20,}|npm_[A-Za-z0-9]{20,}|eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]*)',
    ),
    '[redacted]',
  );
  return text;
}
