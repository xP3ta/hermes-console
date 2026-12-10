import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../design/hicons.dart';
import '../../design/tokens.dart';
import '../../models/tool_output.dart' show WebSearchResult;
import '../../services/link_preview_fetch.dart'
    show isAllowedLinkPreviewUri, kLinkPreviewUserAgent, looksLikePhotoUrl;
import '../../theme/app_theme.dart';
import '../../utils/byte_bounded_lru_cache.dart';
import '../../utils/chat_inline_refs.dart';
import '../link_brand_icon.dart';
import 'chat_file_opener.dart';
import 'chat_inline_chips.dart' show chatChipInk;

/// A finished reply's Markdown cut where a list item is a news item.
sealed class ChatNewsSplitPart {
  const ChatNewsSplitPart();
}

/// Markdown between news items, rendered as before.
final class ChatNewsTextPart extends ChatNewsSplitPart {
  const ChatNewsTextPart(this.markdown);
  final String markdown;
}

/// A news item: its headline, the rest of its line, and the first source it
/// cites that the reply lists.
final class ChatNewsItemPart extends ChatNewsSplitPart {
  const ChatNewsItemPart({
    required this.headline,
    required this.summary,
    required this.number,
    required this.url,
  });

  /// The bold opening, as the reader sees it.
  final String headline;

  /// The rest of the item, citations included; may be empty.
  final String summary;

  /// The citation number of [url].
  final int number;

  /// The first cited source the reply lists.
  final String url;

  /// The host without `www.`.
  String get domain => chatUrlDomain(url);
}

// The format Hermes writes with `grounded-citations` (reply of 04-dic):
// `- **A headline of three words or more.** what happened [2][3].` A bold
// label (`**Disponible:**`, `**Trenes**: …`) is not a headline.
final RegExp _bullet = RegExp(r'^[-*+][ \t]+\*\*([^*\n]+?)\*\*(.*)$');
final RegExp _trailingCitations = RegExp(
  r'((?:\[\d{1,3}\])+)[ \t]*[.;]?[ \t]*$',
);
final RegExp _citationNumber = RegExp(r'\d{1,3}');
// The format Hermes writes without `[n]` (reply of 06-dic): `- **Headline.**
// what happened. [Medium](url)[, [Medium 2](url2)]`. The links close the
// line; a link in the middle of the prose is not a citation.
final RegExp _trailingLinkCitations = RegExp(
  r'(\[[^\[\]\n]+\]\(https?://(?:[^\s()]|\([^\s()]*\))+\))'
  r'(?:(?:[ \t]*[,;·][ \t]*|[ \t]+(?:y|e|and)[ \t]+|[ \t]+)'
  r'\[[^\[\]\n]+\]\(https?://(?:[^\s()]|\([^\s()]*\))+\))*[ \t]*[.;]?[ \t]*$',
);
final RegExp _linkTarget = RegExp(r'\((https?://(?:[^\s()]|\([^\s()]*\))+)\)$');
final RegExp _leadingJoin = RegExp(r'^[\s,;—–-]+');
final RegExp _fence = RegExp(r'^ {0,3}(```|~~~)');
final RegExp _listOrHeading = RegExp(r'^(?:[-*+][ \t]|#)');
final RegExp _inlineMarks = RegExp(r'~~|__|`');
final RegExp _escaped = RegExp(r'\\(.)');

// Additional patterns used ONLY when resolving against turn `web_search`
// results (the text-cited path above remains identical to its base rules).
final RegExp _searchBullet = RegExp(
  r'^(?:[-*+]|\d{1,3}[.)])[ \t]+\*\*([^*\n]+?)\*\*(.*)$',
);
final RegExp _searchListOrHeading = RegExp(
  r'^(?:(?:[-*+]|\d{1,3}[.)])[ \t]|#)',
);
final RegExp _leadingPeriod = RegExp(r'^\.[ \t]+');
final RegExp _inlineLink = RegExp(r'\]\(https?://', caseSensitive: false);
final RegExp _wordToken = RegExp(r'[a-z0-9]{2,}');

const double _kMinSearchMatchScore = 0.25;
const double _kMinBlockHeadlineOverlap = 0.75;

const Set<String> _matchStopWords = {
  'al',
  'con',
  'del',
  'el',
  'en',
  'es',
  'la',
  'las',
  'le',
  'les',
  'lo',
  'los',
  'mas',
  'no',
  'para',
  'pero',
  'por',
  'que',
  'se',
  'si',
  'sin',
  'sobre',
  'su',
  'sus',
  'tras',
  'un',
  'una',
  'unas',
  'uno',
  'unos',
  'ya',
  'an',
  'and',
  'are',
  'as',
  'at',
  'be',
  'by',
  'for',
  'from',
  'has',
  'have',
  'in',
  'is',
  'it',
  'its',
  'of',
  'on',
  'or',
  'that',
  'the',
  'this',
  'to',
  'was',
  'were',
  'with',
};

/// A headline as the reader sees it: no `~~`, `__` or backticks, escapes
/// resolved, one space between words (a `*` never gets this far: the bold
/// that holds the headline admits none).
String _plainHeadline(String markdown) => markdown
    .replaceAll(_inlineMarks, '')
    .replaceAllMapped(_escaped, (m) => m[1]!)
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// A reply needs this many news items for any of them to be a card: one
/// bold headline with a source is just a sourced sentence.
const int kChatNewsMinItems = 2;

final class _NewsCandidate {
  _NewsCandidate({
    required this.lineIndex,
    required this.headline,
    required this.rest,
    required this.summary,
    required this.citationNumbers,
  });

  final int lineIndex;
  final String headline;
  final String rest;
  final String summary;
  final List<int> citationNumbers;
  late final Set<String> headlineTokens = _matchTokens(headline);
  late final Set<String> summaryTokens = _matchTokens(summary);
}

final class _IndexedSearchResult {
  _IndexedSearchResult(this.index, this.result)
    : titleTokens = _matchTokens(result.title),
      allTokens = {
        ..._matchTokens(result.title),
        ..._matchTokens(result.description),
        ..._matchTokens(chatUrlSlugTitle(result.url)),
      };

  final int index;
  final WebSearchResult result;
  final Set<String> titleTokens;
  final Set<String> allTokens;
}

String _foldDiacritics(String input) {
  final out = StringBuffer();
  for (final code in input.toLowerCase().runes) {
    out.write(switch (code) {
      0x00E0 || 0x00E1 || 0x00E2 || 0x00E3 || 0x00E4 || 0x00E5 => 'a',
      0x00E7 => 'c',
      0x00E8 || 0x00E9 || 0x00EA || 0x00EB => 'e',
      0x00EC || 0x00ED || 0x00EE || 0x00EF => 'i',
      0x00F1 => 'n',
      0x00F2 || 0x00F3 || 0x00F4 || 0x00F5 || 0x00F6 => 'o',
      0x00F9 || 0x00FA || 0x00FB || 0x00FC => 'u',
      0x00FD || 0x00FF => 'y',
      _ => String.fromCharCode(code),
    });
  }
  return out.toString();
}

Set<String> _matchTokens(String text) {
  if (text.isEmpty) return const {};
  final folded = _foldDiacritics(text);
  final tokens = <String>{};
  for (final match in _wordToken.allMatches(folded)) {
    final token = match.group(0)!;
    if (!_matchStopWords.contains(token)) tokens.add(token);
  }
  return tokens;
}

int _tokenHits(Set<String> query, Set<String> target) {
  if (query.isEmpty || target.isEmpty) return 0;
  var hits = 0;
  for (final token in query) {
    if (target.contains(token)) {
      hits++;
      continue;
    }
    if (token.length >= 5) {
      for (final other in target) {
        if (other.length >= 5 &&
            (token.startsWith(other) || other.startsWith(token))) {
          hits++;
          break;
        }
      }
    }
  }
  return hits;
}

double _searchMatchScore(
  _NewsCandidate candidate,
  _IndexedSearchResult result,
) {
  if (candidate.headlineTokens.isEmpty) return 0;
  final titleHits = _tokenHits(candidate.headlineTokens, result.titleTokens);
  final headlineHits = _tokenHits(candidate.headlineTokens, result.allTokens);
  final summaryHits = _tokenHits(candidate.summaryTokens, result.allTokens);
  final extraHeadlineHits = headlineHits - titleHits;
  final weighted =
      titleHits * 3.0 + extraHeadlineHits * 1.5 + summaryHits * 1.0;
  if (weighted <= 0) return 0;
  return weighted / (candidate.headlineTokens.length * 3.0);
}

_NewsCandidate? _parseSearchCandidate(List<String> lines, int index) {
  final line = lines[index];
  final match = _searchBullet.firstMatch(line);
  if (match == null) return null;
  final headline = _plainHeadline(match.group(1)!);
  final rest = match.group(2)!;
  if (headline.endsWith(':') || rest.trimLeft().startsWith(':')) return null;
  if (headline.split(' ').length < 3) return null;
  // A continuation (indented or lazy) belongs to the item: it stays text.
  if (index + 1 < lines.length) {
    final next = lines[index + 1];
    if (next.trim().isNotEmpty && !_searchListOrHeading.hasMatch(next)) {
      return null;
    }
  }
  final citations = _trailingCitations.firstMatch(rest);
  final numbers = citations == null
      ? const <int>[]
      : [
          for (final number in _citationNumber.allMatches(citations.group(1)!))
            int.parse(number.group(0)!),
        ];
  final summary = rest
      .replaceFirst(_leadingPeriod, '')
      .replaceFirst(_leadingJoin, '')
      .trimRight();
  return _NewsCandidate(
    lineIndex: index,
    headline: headline,
    rest: rest,
    summary: summary,
    citationNumbers: numbers,
  );
}

List<_NewsCandidate> _searchCandidates(List<String> lines) {
  final candidates = <_NewsCandidate>[];
  var fenced = false;
  for (var i = 0; i < lines.length; i++) {
    if (_fence.hasMatch(lines[i])) fenced = !fenced;
    if (fenced) continue;
    final candidate = _parseSearchCandidate(lines, i);
    if (candidate != null) candidates.add(candidate);
  }
  return candidates;
}

/// Base text-cited news item: exact rules for `grounded-citations` bullets.
ChatNewsItemPart? _newsItem(
  List<String> lines,
  int index,
  ChatCitationSources sources,
) {
  final line = lines[index];
  final match = _bullet.firstMatch(line);
  if (match == null) return null;
  final headline = _plainHeadline(match.group(1)!);
  final rest = match.group(2)!;
  if (headline.endsWith(':') || rest.trimLeft().startsWith(':')) return null;
  if (headline.split(' ').length < 3) return null;
  final citations = _trailingCitations.firstMatch(rest);
  if (citations == null) return null;
  // A continuation (indented or lazy) belongs to the item: it stays text.
  if (index + 1 < lines.length) {
    final next = lines[index + 1];
    if (next.trim().isNotEmpty && !_listOrHeading.hasMatch(next)) return null;
  }
  for (final number in _citationNumber.allMatches(citations.group(1)!)) {
    final n = int.parse(number.group(0)!);
    final url = sources[n];
    if (url == null) continue;
    return ChatNewsItemPart(
      headline: headline,
      summary: rest.replaceFirst(_leadingJoin, '').trimRight(),
      number: n,
      url: url,
    );
  }
  return null;
}

/// A news item that cites its media with links instead of `[n]`: the bold
/// is a headline that ends a sentence (`**Headline.**` or `**Headline**.`),
/// so a label (`**Nota:**`) or a bold word in a sentence (`**Firmware 1.7**
/// en…`, `**Sánchez** reivindicó…`) stays text; the item opens the first link
/// of its closing citation. [number] is the item's place in the reply.
ChatNewsItemPart? _linkCitedNewsItem(
  List<String> lines,
  int index,
  int number,
) {
  final match = _bullet.firstMatch(lines[index]);
  if (match == null) return null;
  final headline = _plainHeadline(match.group(1)!);
  final rest = match.group(2)!;
  if (!headline.endsWith('.') && !rest.startsWith('.')) return null;
  final citation = _trailingLinkCitations.firstMatch(rest);
  if (citation == null) return null;
  // A continuation (indented or lazy) belongs to the item: it stays text.
  if (index + 1 < lines.length) {
    final next = lines[index + 1];
    if (next.trim().isNotEmpty && !_listOrHeading.hasMatch(next)) return null;
  }
  return ChatNewsItemPart(
    headline: headline,
    summary: rest
        .replaceFirst(_leadingPeriod, '')
        .replaceFirst(_leadingJoin, '')
        .trimRight(),
    number: number,
    url: _linkTarget.firstMatch(citation.group(1)!)!.group(1)!,
  );
}

/// The lines of [lines] that are link-cited news items, outside fenced code.
List<(int, ChatNewsItemPart)> _linkCitedNewsItems(List<String> lines) {
  final items = <(int, ChatNewsItemPart)>[];
  var fenced = false;
  for (var i = 0; i < lines.length; i++) {
    if (_fence.hasMatch(lines[i])) fenced = !fenced;
    if (fenced) continue;
    final item = _linkCitedNewsItem(lines, i, items.length + 1);
    if (item != null) items.add((i, item));
  }
  return items;
}

/// The lines of [lines] that are text-cited news items, outside fenced code.
List<(int, ChatNewsItemPart)> _textCitedNewsItems(
  List<String> lines,
  ChatCitationSources sources,
) {
  if (sources.isEmpty) return const [];
  final items = <(int, ChatNewsItemPart)>[];
  var fenced = false;
  for (var i = 0; i < lines.length; i++) {
    if (_fence.hasMatch(lines[i])) fenced = !fenced;
    if (fenced) continue;
    final item = _newsItem(lines, i, sources);
    if (item != null) items.add((i, item));
  }
  return items;
}

List<(int, ChatNewsItemPart)> _searchBackedNewsItems(
  List<_NewsCandidate> allCandidates,
  ChatCitationSources sources,
  List<WebSearchResult> searchResults,
) {
  if (searchResults.isEmpty) return const [];
  final candidates = [
    for (final c in allCandidates)
      if (!_inlineLink.hasMatch(c.rest)) c,
  ];
  if (candidates.length < kChatNewsMinItems) return const [];
  final indexed = [
    for (var i = 0; i < searchResults.length; i++)
      _IndexedSearchResult(i, searchResults[i]),
  ];
  // Unique positive positions across the turn's search results, for replies
  // that keep `[n]` markers without listing a «Sources» section.
  final positionCounts = <int, int>{};
  final byPosition = <int, int>{};
  for (final entry in indexed) {
    final pos = entry.result.position;
    if (pos == null || pos <= 0) continue;
    positionCounts[pos] = (positionCounts[pos] ?? 0) + 1;
    byPosition[pos] = entry.index;
  }

  final lockedCited = List<ChatNewsItemPart?>.filled(candidates.length, null);
  final assigned = List<int?>.filled(candidates.length, null);
  final usedResults = <int>{};
  var hasAnchoredSearchMatch = false;

  // Mixed-case guard: an item whose own `[n]` already resolves in `sources`
  // keeps its text-cited URL instead of being reassigned from search results.
  if (!sources.isEmpty) {
    for (var ci = 0; ci < candidates.length; ci++) {
      final candidate = candidates[ci];
      for (final n in candidate.citationNumbers) {
        final url = sources[n];
        if (url == null) continue;
        lockedCited[ci] = ChatNewsItemPart(
          headline: candidate.headline,
          summary: candidate.rest.replaceFirst(_leadingJoin, '').trimRight(),
          number: n,
          url: url,
        );
        for (final entry in indexed) {
          if (entry.result.url == url) usedResults.add(entry.index);
        }
        break;
      }
    }
  }

  // Pass 0: explicit `[n]` pointing at a unique search position.
  for (var ci = 0; ci < candidates.length; ci++) {
    if (lockedCited[ci] != null) continue;
    for (final n in candidates[ci].citationNumbers) {
      if (positionCounts[n] != 1) continue;
      final ri = byPosition[n]!;
      if (usedResults.add(ri)) {
        assigned[ci] = ri;
        hasAnchoredSearchMatch = true;
        break;
      }
    }
  }

  // Pass 1: highest headline/summary similarity first so paraphrased items
  // never steal a search result that strongly matches a later headline.
  final scored = <(double, int, int)>[];
  for (var ci = 0; ci < candidates.length; ci++) {
    if (lockedCited[ci] != null || assigned[ci] != null) continue;
    for (final entry in indexed) {
      if (usedResults.contains(entry.index)) continue;
      final score = _searchMatchScore(candidates[ci], entry);
      if (score >= _kMinSearchMatchScore) {
        scored.add((score, ci, entry.index));
      }
    }
  }
  scored.sort((a, b) {
    final byScore = b.$1.compareTo(a.$1);
    if (byScore != 0) return byScore;
    final byCandidate = a.$2.compareTo(b.$2);
    if (byCandidate != 0) return byCandidate;
    return a.$3.compareTo(b.$3);
  });
  for (final (_, ci, ri) in scored) {
    if (assigned[ci] != null || usedResults.contains(ri)) continue;
    assigned[ci] = ri;
    usedResults.add(ri);
    hasAnchoredSearchMatch = true;
  }

  // Pass 2: remaining items fall back to unused search results in order ONLY
  // when at least one item in the reply anchored to the turn's search results
  // (preventing unrelated technical step lists from grabbing search URLs).
  if (hasAnchoredSearchMatch) {
    var nextResult = 0;
    for (var ci = 0; ci < candidates.length; ci++) {
      if (lockedCited[ci] != null || assigned[ci] != null) continue;
      while (nextResult < indexed.length && usedResults.contains(nextResult)) {
        nextResult++;
      }
      if (nextResult < indexed.length) {
        assigned[ci] = nextResult;
        usedResults.add(nextResult);
        nextResult++;
        continue;
      }
      var bestScore = 0.0;
      int? bestIndex;
      for (final entry in indexed) {
        final score = _searchMatchScore(candidates[ci], entry);
        if (score > bestScore) {
          bestScore = score;
          bestIndex = entry.index;
        }
      }
      if (bestIndex != null && bestScore >= _kMinSearchMatchScore) {
        assigned[ci] = bestIndex;
      }
    }
  }

  final items = <(int, ChatNewsItemPart)>[];
  for (var ci = 0; ci < candidates.length; ci++) {
    final cited = lockedCited[ci];
    if (cited != null) {
      items.add((candidates[ci].lineIndex, cited));
      continue;
    }
    final ri = assigned[ci];
    if (ri == null) continue;
    final candidate = candidates[ci];
    final hit = searchResults[ri];
    final number = hit.position != null && hit.position! > 0
        ? hit.position!
        : ri + 1;
    items.add((
      candidate.lineIndex,
      ChatNewsItemPart(
        headline: candidate.headline,
        summary: candidate.summary,
        number: number,
        url: hit.url,
      ),
    ));
  }
  return items;
}

/// Where a reply's news items come from.
enum _NewsOrigin { cited, linked, search }

final class _ResolvedNewsReply {
  const _ResolvedNewsReply({required this.items, required this.origin});

  static const _ResolvedNewsReply empty = _ResolvedNewsReply(
    items: [],
    origin: _NewsOrigin.cited,
  );

  final List<(int, ChatNewsItemPart)> items;
  final _NewsOrigin origin;

  bool get hasNews => items.length >= kChatNewsMinItems;
}

_ResolvedNewsReply _resolveReplyNews(
  String reply,
  List<WebSearchResult> searchResults,
) {
  final sources = chatCitationSources(reply);
  final lines = reply.split('\n');
  if (!sources.isEmpty) {
    final cited = _textCitedNewsItems(lines, sources);
    // Additive: when text citations already identify the news reply, keep
    // that exact resolution untouched (base rules, bullet-only).
    if (cited.length >= kChatNewsMinItems) {
      return _ResolvedNewsReply(
        items: List<(int, ChatNewsItemPart)>.unmodifiable(cited),
        origin: _NewsOrigin.cited,
      );
    }
  }
  // The reply's own links win over fuzzy matching with search results.
  final linked = _linkCitedNewsItems(lines);
  if (linked.length >= kChatNewsMinItems) {
    return _ResolvedNewsReply(
      items: List<(int, ChatNewsItemPart)>.unmodifiable(linked),
      origin: _NewsOrigin.linked,
    );
  }
  if (searchResults.isNotEmpty) {
    final items = _searchBackedNewsItems(
      _searchCandidates(lines),
      sources,
      searchResults,
    );
    if (items.length >= kChatNewsMinItems) {
      return _ResolvedNewsReply(
        items: List<(int, ChatNewsItemPart)>.unmodifiable(items),
        origin: _NewsOrigin.search,
      );
    }
  }
  return _ResolvedNewsReply.empty;
}

String _searchCacheKey(List<WebSearchResult> searchResults) {
  if (searchResults.isEmpty) return '';
  return searchResults
      .map(
        (r) =>
            '${r.position ?? ''}\u0000${r.title}\u0000${r.url}\u0000${r.description}',
      )
      .join('\u0001');
}

// Keys are whole private replies (and their turn search results): emptied with
// App Lock, a disconnection or a change of authority, like ToolResultScanMemo
// (L6 1b).
final Map<(String, String), _ResolvedNewsReply> _newsReplyCache = () {
  // A map literal keeps insertion order: the first key is the oldest.
  final cache = <(String, String), _ResolvedNewsReply>{};
  PrivateRenderCaches.register(cache.clear);
  PrivateRenderCaches.registerConnection((_) => cache.clear());
  return cache;
}();

/// Replies [chatReplyHasNews] remembers.
@visibleForTesting
int get debugChatNewsCacheLength => _newsReplyCache.length;

_ResolvedNewsReply _cachedReplyNews(
  String reply,
  List<WebSearchResult> searchResults,
) {
  if (!reply.contains('**')) return _ResolvedNewsReply.empty;
  final hasSearch = searchResults.isNotEmpty;
  if (!hasSearch && !reply.contains('http')) return _ResolvedNewsReply.empty;
  final key = (reply, _searchCacheKey(searchResults));
  final cached = _newsReplyCache.remove(key);
  if (cached != null) {
    _newsReplyCache[key] = cached;
    return cached;
  }
  final resolved = _resolveReplyNews(reply, searchResults);
  _newsReplyCache[key] = resolved;
  if (_newsReplyCache.length > 24) {
    _newsReplyCache.remove(_newsReplyCache.keys.first);
  }
  return resolved;
}

double _headlineTokenOverlap(Set<String> a, Set<String> b) {
  if (a.isEmpty || b.isEmpty) return 0;
  final hits = _tokenHits(a, b);
  final maxLen = a.length > b.length ? a.length : b.length;
  return hits / maxLen;
}

/// Whether [reply] lists at least [kChatNewsMinItems] news items, backed by
/// either cited sources in [reply] or [searchResults] from the same turn.
/// Memoised like [chatCitationSources]: a reply drawn again is not scanned
/// again.
bool chatReplyHasNews(
  String reply, {
  List<WebSearchResult> searchResults = const [],
}) => _cachedReplyNews(reply, searchResults).hasNews;

/// Splits [markdown], a block of [reply], at every news item: in text-cited
/// replies, a top-level bullet that opens with a bold headline of three words
/// or more (not a `label:`), has no continuation lines, and ends with
/// citations pointing at a source [reply] lists; in link-cited replies, a
/// top-level bullet whose bold headline ends a sentence and whose line ends
/// with `[Medium](url)` links (the first one is the card's); in search-backed
/// replies,
/// top-level bullets or numbered items matched to the turn's `web_search`
/// results. Null when [reply] has fewer than [kChatNewsMinItems] such items or
/// [markdown] none: the caller renders as before. Nothing is dropped: the text
/// parts keep every other line.
List<ChatNewsSplitPart>? splitNewsItems(
  String markdown, {
  required String reply,
  List<WebSearchResult> searchResults = const [],
}) {
  final resolved = _cachedReplyNews(reply, searchResults);
  if (!resolved.hasNews) return null;
  final lines = markdown.split('\n');
  final Map<int, ChatNewsItemPart> items;
  if (markdown == reply) {
    items = {for (final (lineIndex, item) in resolved.items) lineIndex: item};
  } else if (resolved.origin == _NewsOrigin.cited) {
    items = {
      for (final (lineIndex, item) in _textCitedNewsItems(
        lines,
        chatCitationSources(reply),
      ))
        lineIndex: item,
    };
  } else if (resolved.origin == _NewsOrigin.linked) {
    // A block numbers its items as the whole reply does.
    final replyItems = [for (final (_, item) in resolved.items) item];
    var next = 0;
    items = <int, ChatNewsItemPart>{};
    for (final (lineIndex, item) in _linkCitedNewsItems(lines)) {
      for (var i = next; i < replyItems.length; i++) {
        if (replyItems[i].headline == item.headline &&
            replyItems[i].summary == item.summary) {
          items[lineIndex] = replyItems[i];
          next = i + 1;
          break;
        }
      }
    }
  } else {
    final replyItems = resolved.items;
    final replyTokens = [
      for (final (_, item) in replyItems) _matchTokens(item.headline),
    ];
    final usedReplyItems = List<bool>.filled(replyItems.length, false);
    items = <int, ChatNewsItemPart>{};
    for (final candidate in _searchCandidates(lines)) {
      int? matchIndex;
      for (var i = 0; i < replyItems.length; i++) {
        if (usedReplyItems[i]) continue;
        final item = replyItems[i].$2;
        if (item.headline == candidate.headline &&
            item.summary == candidate.summary) {
          matchIndex = i;
          break;
        }
      }
      if (matchIndex == null) {
        for (var i = 0; i < replyItems.length; i++) {
          if (usedReplyItems[i]) continue;
          if (replyItems[i].$2.headline == candidate.headline) {
            matchIndex = i;
            break;
          }
        }
      }
      if (matchIndex == null && candidate.headlineTokens.isNotEmpty) {
        var bestOverlap = 0.0;
        for (var i = 0; i < replyItems.length; i++) {
          if (usedReplyItems[i]) continue;
          final overlap = _headlineTokenOverlap(
            candidate.headlineTokens,
            replyTokens[i],
          );
          if (overlap >= _kMinBlockHeadlineOverlap && overlap > bestOverlap) {
            bestOverlap = overlap;
            matchIndex = i;
          }
        }
      }
      if (matchIndex != null) {
        usedReplyItems[matchIndex] = true;
        items[candidate.lineIndex] = replyItems[matchIndex].$2;
      }
    }
  }
  if (items.isEmpty) return null;
  final parts = <ChatNewsSplitPart>[];
  final text = <String>[];

  void flushText() {
    while (text.isNotEmpty && text.first.trim().isEmpty) {
      text.removeAt(0);
    }
    while (text.isNotEmpty && text.last.trim().isEmpty) {
      text.removeLast();
    }
    if (text.isNotEmpty) parts.add(ChatNewsTextPart(text.join('\n')));
    text.clear();
  }

  for (var i = 0; i < lines.length; i++) {
    final item = items[i];
    if (item == null) {
      text.add(lines[i]);
      continue;
    }
    flushText();
    parts.add(item);
  }
  flushText();
  return parts;
}

/// Resolves a news article URL to its validated preview image URL and optional
/// bounded bytes, reusing the host screen's link preview cache and in-flight
/// deduplication.
final class ChatNewsPreviewResolver {
  const ChatNewsPreviewResolver({
    required this.cachedImageUrl,
    required this.loadImageUrl,
    this.cachedImageBytes,
    this.loadImageBytes,
  });

  /// Synchronous lookup of an already-resolved preview image URL for
  /// [articleUrl], or null when unknown or absent.
  final String? Function(String articleUrl) cachedImageUrl;

  /// Deduped async fetch returning the validated preview image URL for
  /// [articleUrl], or null when unavailable.
  final Future<String?> Function(String articleUrl) loadImageUrl;

  /// Optional synchronous lookup of already-downloaded bounded image bytes.
  final Uint8List? Function(String imageUrl)? cachedImageBytes;

  /// Optional bounded, SSRF-safe downloader for preview image bytes (<= 2 MB).
  /// When null, [ChatNewsCard] falls back to [Image.network] with `cacheWidth`.
  final Future<Uint8List?> Function(String imageUrl)? loadImageBytes;
}

/// One news item as a card, in the style of the reply's source rows
/// ([ChatSourceRow]): optional page preview image above when available, the
/// source's mark and domain, the headline, and the rest of the item ([summary],
/// drawn by the caller as the reply's Markdown, its citation chips included).
/// When no preview image is available or loading fails, the card falls back to
/// its compact icon + domain layout.
class ChatNewsCard extends StatefulWidget {
  const ChatNewsCard({
    super.key,
    required this.item,
    this.summary,
    this.onOpen,
    this.imageUrl,
    this.previewResolver,
  });

  final ChatNewsItemPart item;

  /// The item's text after the headline, already built.
  final Widget? summary;

  /// Opens a source address; null leaves the card without a tap.
  final void Function(String href)? onOpen;

  /// Explicit preview image URL override (validated before use).
  final String? imageUrl;

  /// Host-provided preview resolver backed by the screen's link preview cache.
  final ChatNewsPreviewResolver? previewResolver;

  /// The headline row is at least this tall: a touch target.
  static const double minHeadHeight = 48;

  /// Side of the source mark's tile.
  static const double markTile = 32;

  /// Maximum height of the card's preview image (~16:9 bounded).
  static const double maxImageHeight = 160;

  /// Target aspect ratio for the card's preview image.
  static const double imageAspectRatio = 16 / 9;

  @override
  State<ChatNewsCard> createState() => _ChatNewsCardState();
}

class _ChatNewsCardState extends State<ChatNewsCard> {
  String? _imageUrl;
  Uint8List? _imageBytes;
  bool _imageFailed = false;
  int _loadEpoch = 0;

  @override
  void initState() {
    super.initState();
    _syncAndLoadPreview();
  }

  @override
  void didUpdateWidget(covariant ChatNewsCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.url != widget.item.url ||
        oldWidget.imageUrl != widget.imageUrl ||
        oldWidget.previewResolver != widget.previewResolver) {
      _syncAndLoadPreview();
    }
  }

  // An outlet's icon or logo (`apple-touch-icon-180x180.png`, `/300x300/`)
  // is not a photo: refused here, before any placeholder or download, so the
  // card keeps its compact icon + domain layout from the first frame.
  String? _validatedUrl(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final uri = Uri.tryParse(raw);
    if (uri == null || !isAllowedLinkPreviewUri(uri)) return null;
    if (!looksLikePhotoUrl(uri)) return null;
    return uri.toString();
  }

  void _syncAndLoadPreview() {
    final epoch = ++_loadEpoch;
    _imageFailed = false;
    _imageBytes = null;
    _imageUrl = null;

    final resolver = widget.previewResolver;
    final direct = _validatedUrl(widget.imageUrl);
    if (direct != null) {
      _showImage(direct, epoch, resolver, inBuildSetup: true);
      return;
    }
    if (resolver == null) return;

    final cachedUrl = _validatedUrl(resolver.cachedImageUrl(widget.item.url));
    if (cachedUrl != null) {
      _showImage(cachedUrl, epoch, resolver, inBuildSetup: true);
      return;
    }
    unawaited(_resolvePreviewUrl(epoch, resolver));
  }

  Future<void> _resolvePreviewUrl(
    int epoch,
    ChatNewsPreviewResolver resolver,
  ) async {
    String? resolved;
    try {
      resolved = _validatedUrl(await resolver.loadImageUrl(widget.item.url));
    } catch (_) {
      resolved = null;
    }
    if (!mounted || epoch != _loadEpoch || resolved == null) return;
    _showImage(resolved, epoch, resolver, inBuildSetup: false);
  }

  /// Shows [imageUrl] as the hero once it is known to be drawable.
  ///
  /// With a bytes loader (the chat screen's bounded, deduplicated cache) the
  /// card stays compact until the bytes are in and the loader has judged them
  /// a photo ([looksLikePhoto]): a logo found only by its pixel size never
  /// shows a placeholder that then collapses, on any path (fresh resolution,
  /// URL already cached, explicit [ChatNewsCard.imageUrl]). A photo grows the
  /// card once. Already-cached bytes show from the first frame.
  ///
  /// Without a loader the card falls back to [Image.network]: only the URL
  /// check ([looksLikePhotoUrl]) applies there, as pixel sizes are unknown
  /// before decoding. The chat screen always provides a loader.
  void _showImage(
    String imageUrl,
    int epoch,
    ChatNewsPreviewResolver? resolver, {
    required bool inBuildSetup,
  }) {
    final cached = resolver?.cachedImageBytes?.call(imageUrl);
    final loader = resolver?.loadImageBytes;
    if (cached != null || loader == null) {
      _setHero(imageUrl, cached, inBuildSetup: inBuildSetup);
      return;
    }
    unawaited(() async {
      Uint8List? bytes;
      try {
        bytes = await loader(imageUrl);
      } catch (_) {
        bytes = null;
      }
      if (!mounted || epoch != _loadEpoch || bytes == null) return;
      _setHero(imageUrl, bytes, inBuildSetup: false);
    }());
  }

  void _setHero(
    String imageUrl,
    Uint8List? bytes, {
    required bool inBuildSetup,
  }) {
    void apply() {
      _imageUrl = imageUrl;
      _imageBytes = bytes;
      _imageFailed = false;
    }

    // initState/didUpdateWidget build right after: no setState there.
    if (inBuildSetup) {
      apply();
    } else {
      setState(apply);
    }
  }

  void _markImageFailed() {
    if (_imageFailed) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _imageFailed) return;
      setState(() => _imageFailed = true);
    });
  }

  void _copy(BuildContext context) {
    final strings = Localizations.of<Strings>(context, Strings);
    unawaited(
      copyChatFilePath(
        context,
        widget.item.url,
        message: strings?.mdpLinkCopied,
      ),
    );
  }

  Widget _imagePlaceholder(HermesThemeColors colors, double height) => SizedBox(
    key: const ValueKey('chat-news-card-image-placeholder'),
    width: double.infinity,
    height: height,
    child: ColoredBox(
      color: colors.surfaceVariant.withValues(alpha: 0.55),
      child: Center(
        child: Icon(
          HIcons.image_outlined,
          size: HermesSpace.x6,
          color: colors.textTertiary.withValues(alpha: 0.45),
        ),
      ),
    ),
  );

  Widget _buildHeroImage(
    BuildContext context,
    HermesThemeColors colors,
    VoidCallback? open,
  ) {
    final imageUrl = _imageUrl!;
    final bytes = _imageBytes;
    return ExcludeSemantics(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: open,
        onLongPress: () => _copy(context),
        child: ClipRRect(
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(HermesRadius.control),
          ),
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: colors.divider.withValues(alpha: 0.25),
                ),
              ),
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final width =
                    constraints.hasBoundedWidth && constraints.maxWidth > 0
                    ? constraints.maxWidth
                    : 284.0;
                final height = math.min(
                  width / ChatNewsCard.imageAspectRatio,
                  ChatNewsCard.maxImageHeight,
                );
                final dpr = MediaQuery.devicePixelRatioOf(
                  context,
                ).clamp(1.0, 3.0);
                final cacheWidth = (width * dpr).round().clamp(120, 960);

                final Widget content;
                if (bytes != null) {
                  content = Image.memory(
                    bytes,
                    width: double.infinity,
                    height: height,
                    fit: BoxFit.cover,
                    cacheWidth: cacheWidth,
                    gaplessPlayback: true,
                    frameBuilder: (context, child, frame, syncLoaded) =>
                        frame != null || syncLoaded
                        ? child
                        : _imagePlaceholder(colors, height),
                    errorBuilder: (context, error, stackTrace) {
                      _markImageFailed();
                      return const SizedBox.shrink();
                    },
                  );
                } else {
                  // No bytes loader (see _showImage): URL check only.
                  content = Image.network(
                    imageUrl,
                    width: double.infinity,
                    height: height,
                    fit: BoxFit.cover,
                    cacheWidth: cacheWidth,
                    headers: const {
                      'Accept': 'image/*',
                      'User-Agent': kLinkPreviewUserAgent,
                    },
                    loadingBuilder: (context, child, progress) =>
                        progress == null
                        ? child
                        : _imagePlaceholder(colors, height),
                    errorBuilder: (context, error, stackTrace) {
                      _markImageFailed();
                      return const SizedBox.shrink();
                    },
                  );
                }

                return SizedBox(
                  key: const ValueKey('chat-news-card-image'),
                  width: double.infinity,
                  height: height,
                  child: content,
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final colors = Theme.of(context).hermes;
    final strings = Localizations.of<Strings>(context, Strings);
    final theme = Theme.of(context).textTheme.bodyMedium ?? const TextStyle();
    final ink = chatChipInk(colors);
    final open = widget.onOpen == null ? null : () => widget.onOpen!(item.url);
    final showHero = _imageUrl != null && !_imageFailed;
    final mark = DecoratedBox(
      decoration: BoxDecoration(
        color: ink.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(HermesRadius.control),
      ),
      child: SizedBox.square(
        dimension: ChatNewsCard.markTile,
        child: Center(
          child: resolveLinkBrandSlug(item.domain) == null
              ? Icon(HIcons.article_outlined, size: HermesSpace.x5, color: ink)
              : LinkBrandIcon(url: item.url, color: ink),
        ),
      ),
    );
    final textColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          item.domain,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.copyWith(
            fontSize: HermesType.captionSize,
            height: 1.25,
            fontWeight: FontWeight.w500,
            color: colors.textSecondary,
          ),
        ),
        const SizedBox(height: HermesSpace.x1 / 2),
        Text(
          item.headline,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: theme.copyWith(
            fontSize: HermesType.bodySize,
            height: 1.3,
            fontWeight: FontWeight.w600,
            color: colors.textPrimary,
          ),
        ),
      ],
    );
    final Widget head = showHero
        ? textColumn
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              mark,
              const SizedBox(width: HermesSpace.x3),
              Expanded(child: textColumn),
            ],
          );
    final body = widget.summary;
    final textSection = Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: HermesSpace.x3,
        vertical: HermesSpace.x2,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // The headline is the link; the summary below keeps its own
          // nodes and chips, so it is not merged into this one.
          Semantics(
            container: true,
            link: true,
            label: strings?.mdpSourceLabel(
              item.number,
              item.headline,
              item.domain,
            ),
            hint: strings?.mdpSourceOpenHint,
            excludeSemantics: true,
            onTap: open,
            onLongPress: () => _copy(context),
            child: GestureDetector(
              key: const ValueKey('chat-news-card-head'),
              behavior: HitTestBehavior.opaque,
              onTap: open,
              onLongPress: () => _copy(context),
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  minHeight: ChatNewsCard.minHeadHeight,
                ),
                child: Align(alignment: Alignment.centerLeft, child: head),
              ),
            ),
          ),
          if (body != null) ...[const SizedBox(height: HermesSpace.x1), body],
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: HermesSpace.x1),
      child: DecoratedBox(
        key: const ValueKey('chat-news-card'),
        decoration: BoxDecoration(
          color: colors.surfaceVariant.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(HermesRadius.control),
          border: Border.all(color: colors.divider.withValues(alpha: 0.4)),
        ),
        child: showHero
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [_buildHeroImage(context, colors, open), textSection],
              )
            : textSection,
      ),
    );
  }
}
