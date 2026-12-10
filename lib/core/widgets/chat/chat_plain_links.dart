/// Links of agent text shown outside the Markdown renderer (a question, an
/// approval). They open through the chat's own policy
/// ([openChatMarkdownLink]) and can be copied; nothing here answers a request.
library;

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../design/hicons.dart';
import '../../design/tokens.dart';
import '../../theme/app_theme.dart';
import 'chat_file_opener.dart' show copyChatFilePath;
import 'chat_markdown_body.dart'
    show isAllowedMarkdownLinkScheme, openChatMarkdownLink;

/// A URL found in plain text, at `[start, end)`.
typedef PlainLink = ({int start, int end, String url});

// Stops at spaces, quotes, angle brackets, backslashes, the ellipsis and CJK
// punctuation.
final RegExp _candidate = RegExp(
  '(?:https?://|mailto:)'
  r'''[^\s<>"'`\\…　-〿＀-／：-＠]+''',
  caseSensitive: false,
);

const _closers = {')': '(', ']': '[', '}': '{'};

int _count(String text, String char) => char.allMatches(text).length;

String _trimTail(String url) {
  var out = url;
  while (out.isNotEmpty) {
    final last = out[out.length - 1];
    final opener = _closers[last];
    if ('.,;:!?*_~|'.contains(last) ||
        (opener != null && _count(out, last) > _count(out, opener))) {
      out = out.substring(0, out.length - 1);
    } else {
      break;
    }
  }
  return out;
}

/// The http(s) and mailto links of [text], in order. One cut by an ellipsis or
/// carrying user info (the place of a redacted credential) is left as text.
List<PlainLink> plainLinks(String text) {
  final out = <PlainLink>[];
  for (final match in _candidate.allMatches(text)) {
    if (match.end < text.length && text[match.end] == '…') continue;
    final url = _trimTail(match[0]!);
    final uri = Uri.tryParse(url);
    if (uri == null || !isAllowedMarkdownLinkScheme(url)) continue;
    if (uri.scheme == 'mailto'
        ? uri.path.isEmpty
        : uri.host.isEmpty || uri.userInfo.isNotEmpty) {
      continue;
    }
    out.add((start: match.start, end: match.start + url.length, url: url));
  }
  return out;
}

/// The distinct URLs of [texts], at most [limit].
List<String> plainLinkUrls(Iterable<String> texts, {int limit = 20}) => {
  for (final text in texts)
    for (final link in plainLinks(text)) link.url,
}.take(limit).toList(growable: false);

TextStyle _linkStyle(HermesThemeColors colors) => TextStyle(
  color: colors.accentText,
  decoration: TextDecoration.underline,
  decorationColor: colors.accentText.withValues(alpha: 0.5),
);

/// A [Text] whose links can be tapped.
class ChatLinkedText extends StatefulWidget {
  const ChatLinkedText(
    this.text, {
    this.style,
    this.maxLines,
    this.overflow,
    super.key,
  });

  final String text;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;

  @override
  State<ChatLinkedText> createState() => _ChatLinkedTextState();
}

class _ChatLinkedTextState extends State<ChatLinkedText> {
  final List<TapGestureRecognizer> _taps = [];

  void _disposeTaps() {
    for (final tap in _taps) {
      tap.dispose();
    }
    _taps.clear();
  }

  @override
  void dispose() {
    _disposeTaps();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = _linkStyle(Theme.of(context).hermes);
    _disposeTaps();
    final spans = <InlineSpan>[];
    var from = 0;
    for (final link in plainLinks(widget.text)) {
      final tap = TapGestureRecognizer()
        ..onTap = () => unawaited(openChatMarkdownLink(context, link.url));
      _taps.add(tap);
      spans
        ..add(TextSpan(text: widget.text.substring(from, link.start)))
        ..add(
          TextSpan(
            text: widget.text.substring(link.start, link.end),
            style: style,
            recognizer: tap,
          ),
        );
      from = link.end;
    }
    spans.add(TextSpan(text: widget.text.substring(from)));
    return Text.rich(
      TextSpan(children: spans),
      style: widget.style,
      maxLines: widget.maxLines,
      overflow: widget.overflow,
    );
  }
}

/// One row per URL: tap to open, button (or long press) to copy.
class ChatLinkList extends StatelessWidget {
  const ChatLinkList({required this.urls, super.key});

  final List<String> urls;

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context);
    final style = HermesType.support
        .copyWith(height: 1.3)
        .merge(_linkStyle(Theme.of(context).hermes));
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final url in urls)
          Row(
            children: [
              Expanded(
                child: Semantics(
                  link: true,
                  child: InkWell(
                    key: ValueKey('plain-link-open-$url'),
                    onTap: () => unawaited(openChatMarkdownLink(context, url)),
                    onLongPress: () => unawaited(_copy(context, url)),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: HermesSpace.tap,
                      ),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        heightFactor: 1,
                        child: Text(
                          url,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: style,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              IconButton(
                key: ValueKey('plain-link-copy-$url'),
                tooltip: strings.termUxCopyLink,
                constraints: const BoxConstraints(
                  minWidth: HermesSpace.tap,
                  minHeight: HermesSpace.tap,
                ),
                icon: const Icon(HIcons.content_copy, size: 18),
                onPressed: () => unawaited(_copy(context, url)),
              ),
            ],
          ),
      ],
    );
  }

  Future<void> _copy(BuildContext context, String url) => copyChatFilePath(
    context,
    url,
    message: Strings.of(context).mdpLinkCopied,
  );
}
