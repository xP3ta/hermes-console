import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../utils/byte_bounded_lru_cache.dart';

/// M2: a title-only link preview reads at most this much of a page.
const int kLinkPreviewMaxBytes = 64 * 1024;

/// Maximum HTML bytes read when extracting full head metadata (`</head>` cap).
const int kLinkPreviewHtmlMaxBytes = 512 * 1024;

/// Maximum image bytes accepted for a link/news preview image (2 MB).
const int kLinkPreviewImageMaxBytes = 2 * 1024 * 1024;

/// Network timeout for link preview HTML and image requests.
const Duration kLinkPreviewTimeout = Duration(seconds: 8);

/// Maximum manual redirect hops allowed for a link preview fetch.
const int kLinkPreviewMaxRedirects = 5;

/// User-Agent sent for anonymous link preview fetches (no cookies/credentials).
const String kLinkPreviewUserAgent = 'HermesAndroid/1.0';

/// Test hook: observes where each preview parse ran (true = off main).
@visibleForTesting
void Function(bool offMain)? debugLinkPreviewParseObserver;

/// Metadata extracted from a page's `<head>`.
@immutable
final class LinkPreviewHead {
  const LinkPreviewHead({this.title, this.imageUrl});

  final String? title;
  final String? imageUrl;
}

final _titleEnd = ascii.encode('</title');
final _headEnd = ascii.encode('</head>');

final RegExp _headCutoff = RegExp(r'</head>|<body\b', caseSensitive: false);
final RegExp _htmlComment = RegExp(r'<!--[\s\S]*?-->');
final RegExp _metaTag = RegExp(
  r'''<meta\b((?:"[^"]*"|'[^']*'|[^>"'])*)>''',
  caseSensitive: false,
);
final RegExp _attrPattern = RegExp(
  r'''([a-zA-Z_:][-a-zA-Z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))''',
);
final RegExp _titleTag = RegExp(
  r'<title\b[^>]*>([\s\S]*?)</title>',
  caseSensitive: false,
);
final RegExp _htmlEntity = RegExp(r'&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);');
final RegExp _numericLabel = RegExp(r'^(?:0x[0-9a-f]+|\d+)$');
final RegExp _decimalOctet = RegExp(r'^(?:0|[1-9]\d{0,2})$');
final RegExp _ipv6Group = RegExp(r'^[0-9a-f]{1,4}$');

const Map<String, String> _namedEntities = {
  'amp': '&',
  'lt': '<',
  'gt': '>',
  'quot': '"',
  'apos': "'",
  'nbsp': ' ',
  'ndash': '–',
  'mdash': '—',
  'hellip': '…',
  'rsquo': '’',
  'lsquo': '‘',
  'rdquo': '”',
  'ldquo': '“',
  'middot': '·',
};

const List<String> _imageMetaPrecedence = [
  'og:image:secure_url',
  'og:image',
  'og:image:url',
  'twitter:image',
  'twitter:image:src',
];

// ---------------------------------------------------------------------------
// Photo or logo? (R150)
//
// Search engines often return a site's front page or section
// (`elpais.com/actualidad/`, `antena3.com/noticias/`) instead of an article.
// Those pages advertise the outlet's icon as `og:image` (Antena 3: the
// `apple-touch-icon-180x180.png`; El País: a `/300x300/` resizer), which the
// news card used to stretch to full width with `BoxFit.cover`. These checks
// are cheap and deterministic: the URL alone (before any download) and the
// pixel size read from the downloaded image's header (no full decode).
// ---------------------------------------------------------------------------

/// Narrowest image accepted as a news photo, in pixels.
///
/// WHY 400: the card is ~330 dp wide on a phone (~900 px at DPR 2.75), so
/// anything narrower is already upscaled >2x and looks soft. It rejects every
/// touch/app icon size (180, 192, 256) and El País' 300x300 front-page
/// resizer, while keeping og:image sizes publishers actually ship (600, 800,
/// 1024, 1200 px wide; Facebook recommends >= 600).
const int kNewsPhotoMinWidth = 400;

/// Shortest image accepted as a news photo, in pixels.
///
/// WHY 200: the card shows the photo 16:9 up to 160 dp tall (~440 px); below
/// 200 px the image is a banner or strip, not a photo. With the 400 px width
/// it is the 2:1 floor, just above og:image's 1.91:1.
const int kNewsPhotoMinHeight = 200;

/// Widest aspect ratio (width / height) accepted: 2.5:1.
///
/// WHY: photos are 4:3, 3:2, 16:9 (1.78) or og:image's 1.91:1; cinematic
/// crops reach ~2.4:1. Wider images are wordmark banners ("3Noticias" on a
/// strip) that `BoxFit.cover` crops to a meaningless middle slice.
const double kNewsPhotoMaxAspect = 2.5;

/// Both sides under this, and almost square, is a logo tile.
///
/// WHY 600: publishers ship logo cards at 400-512 px square (El País 400x400,
/// 14072 on the Pixel); real photos are wider than tall or, if square, larger.
const int kNewsLogoTileMaxSide = 600;

/// Tallest aspect ratio accepted, as height / width: 2.2 (i.e. 1:2.2).
///
/// WHY: portrait photos are 2:3 or 9:16 (1.78) and a phone screenshot ~2.17;
/// taller images are skyscraper ads or vertical strips, and a 16:9 cover crop
/// of them keeps under 25% of the picture.
const double kNewsPhotoMaxPortrait = 2.2;

/// Icon edge lengths that appear as a bare `_NN.` suffix (`escudo_64.png`).
///
/// WHY a fixed set and only after `_`: a hyphen or underscore plus a number
/// is also how CMSs name article photos (`nota-123.jpg`, `foto_2026.jpg`);
/// only the classic favicon/touch-icon/launcher sizes are treated as sizes.
const Set<int> _kIconEdgeSizes = {
  16, 24, 32, 36, 48, 57, 60, 64, 72, 76, 96, 114, 120, 128, 144, 152, //
  167, 180, 192, 256,
};

// Path tokens that name an icon, logo, sprite or brand asset. Matched against
// whole tokens (split on non-alphanumerics and camelCase), never substrings:
// `silicon-valley`, `psicologo`, `brandemburgo`, `iconico` are photos.
final RegExp _logoToken = RegExp(
  r'^(?:favicons?|icons?|logos?|logotipos?|logotypes?|sprites?|brands?)'
  r'(?:\d+x?)?$',
);
final RegExp _tokenSeparator = RegExp(r'[^a-zA-Z0-9]+');
final RegExp _camelBoundary = RegExp(r'(?<=[a-z0-9])(?=[A-Z])');

// `WxH` in the path delimited by `/ _ - . = ,` (`/300x300/`, `-180x180.png`).
// Tokens next to `:` or `(` are thumbor crop/focal boxes (`0x0:1200x675`,
// `focal(150x80:160x90)`), not the output size, and are ignored.
final RegExp _pathSize = RegExp(
  r'(?<=^|[/_\-.=,])(\d{1,5})[xX](\d{1,5})(?=$|[/_\-.,])',
);
final RegExp _iconEdgeSuffix = RegExp(
  r'_(\d{2,3})\.(?:png|jpe?g|gif|webp|ico)$',
  caseSensitive: false,
);

/// Whether [width] x [height] pixels look like a news photo rather than an
/// icon, a logo tile or a banner strip. See [kNewsPhotoMinWidth],
/// [kNewsPhotoMinHeight], [kNewsPhotoMaxAspect] and [kNewsPhotoMaxPortrait].
bool looksLikePhotoSize(int width, int height) {
  if (width < kNewsPhotoMinWidth || height < kNewsPhotoMinHeight) return false;
  // A small, almost square tile is an outlet's logo card, not a photo (El
  // País serves its logo as a 400x400 og:image): both sides under
  // [kNewsLogoTileMaxSide] and within 25% of square.
  if (width < kNewsLogoTileMaxSide &&
      height < kNewsLogoTileMaxSide &&
      width * 4 <= height * 5 &&
      height * 4 <= width * 5) {
    return false;
  }
  // Integer-safe ratio checks, so 1000x400 (2.5:1) and 400x880 (1:2.2) pass.
  return width * 10 <= height * (kNewsPhotoMaxAspect * 10).round() &&
      height * 10 <= width * (kNewsPhotoMaxPortrait * 10).round();
}

/// Whether a declared size (one side may be 0 = "auto") rules out a photo.
bool _declaredSizeTooSmall(int width, int height) {
  if (width > 0 && height > 0) return !looksLikePhotoSize(width, height);
  return (width > 0 && width < kNewsPhotoMinWidth) ||
      (height > 0 && height < kNewsPhotoMinHeight);
}

/// Whether [url] may point at a photo, judged from the URL alone so obvious
/// icons are refused before any download:
///
/// (a) a path token names an icon/logo asset: `apple-touch-icon`, `favicon`,
///     `icon`, `logo`, `sprite`, `brand` (case-insensitive, whole tokens);
/// (c) the path or query declares a small size: `/300x300/`,
///     `-180x180.png`, `_64.png`, `?width=300`.
///
/// The host and other query parameters are not inspected.
bool looksLikePhotoUrl(Uri url) {
  String path;
  try {
    path = Uri.decodeFull(url.path);
  } on ArgumentError {
    path = url.path; // malformed %-escape: judge the raw path
  }
  for (final token
      in path
          .replaceAll(_camelBoundary, '-')
          .toLowerCase()
          .split(_tokenSeparator)) {
    if (_logoToken.hasMatch(token)) return false;
  }
  for (final match in _pathSize.allMatches(path)) {
    final w = int.parse(match.group(1)!);
    final h = int.parse(match.group(2)!);
    if (_declaredSizeTooSmall(w, h)) return false;
  }
  final edge = _iconEdgeSuffix.firstMatch(path);
  if (edge != null && _kIconEdgeSizes.contains(int.parse(edge.group(1)!))) {
    return false;
  }
  final query = url.queryParameters;
  int param(String a, String b) =>
      int.tryParse(query[a] ?? query[b] ?? '') ?? 0;
  if (_declaredSizeTooSmall(param('width', 'w'), param('height', 'h'))) {
    return false;
  }
  return true;
}

/// Whether the image at [url] looks like a news photo. Checks the URL
/// ([looksLikePhotoUrl]) and, when the downloaded [bytes] are given, their
/// real pixel size ([readImageSize], [looksLikePhotoSize]); an unreadable
/// header is not drawn.
bool looksLikePhoto(Uri url, {Uint8List? bytes}) {
  if (!looksLikePhotoUrl(url)) return false;
  if (bytes == null) return true;
  final size = readImageSize(bytes);
  return size != null && looksLikePhotoSize(size.width, size.height);
}

/// Pixel size of a PNG, JPEG, GIF or WebP from its header only, without
/// decoding pixels (O(header): JPEG skips segments by their length). Null
/// when the header is unknown, truncated or malformed.
({int width, int height})? readImageSize(Uint8List b) {
  int be16(int i) => b[i] << 8 | b[i + 1];
  int le16(int i) => b[i] | b[i + 1] << 8;
  int le24(int i) => b[i] | b[i + 1] << 8 | b[i + 2] << 16;
  int be32(int i) => b[i] << 24 | b[i + 1] << 16 | b[i + 2] << 8 | b[i + 3];
  ({int width, int height})? sized(int w, int h) =>
      w > 0 && h > 0 ? (width: w, height: h) : null;

  // PNG: signature, then IHDR's width and height (big-endian) at 16..23.
  if (b.length >= 24 &&
      b[0] == 0x89 &&
      b[1] == 0x50 &&
      b[2] == 0x4e &&
      b[3] == 0x47 &&
      b[12] == 0x49 &&
      b[13] == 0x48 &&
      b[14] == 0x44 &&
      b[15] == 0x52) {
    return sized(be32(16), be32(20));
  }
  // GIF87a / GIF89a: logical screen size (little-endian) at 6..9.
  if (b.length >= 10 && b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) {
    return sized(le16(6), le16(8));
  }
  // WebP: RIFF....WEBP + first chunk.
  if (b.length >= 30 &&
      b[0] == 0x52 &&
      b[1] == 0x49 &&
      b[2] == 0x46 &&
      b[3] == 0x46 &&
      b[8] == 0x57 &&
      b[9] == 0x45 &&
      b[10] == 0x42 &&
      b[11] == 0x50) {
    final chunk = String.fromCharCodes(b, 12, 16);
    switch (chunk) {
      case 'VP8 ':
        if (b[23] != 0x9d || b[24] != 0x01 || b[25] != 0x2a) return null;
        return sized(le16(26) & 0x3fff, le16(28) & 0x3fff);
      case 'VP8L':
        if (b[20] != 0x2f) return null;
        final bits = b[21] | b[22] << 8 | b[23] << 16 | b[24] << 24;
        return sized((bits & 0x3fff) + 1, (bits >> 14 & 0x3fff) + 1);
      case 'VP8X':
        return sized(le24(24) + 1, le24(27) + 1);
    }
    return null;
  }
  // JPEG: walk the markers to the first SOFn (EXIF/ICC segments come first).
  if (b.length >= 4 && b[0] == 0xff && b[1] == 0xd8) {
    var i = 2;
    while (i + 3 < b.length) {
      if (b[i] != 0xff) return null;
      final marker = b[i + 1];
      if (marker == 0xff) {
        i++; // fill byte
        continue;
      }
      if (marker == 0xd9 || marker == 0xda) return null; // EOI/SOS, no SOF
      if (marker == 0x01 || (marker >= 0xd0 && marker <= 0xd7)) {
        i += 2; // standalone markers carry no length
        continue;
      }
      final length = be16(i + 2);
      if (length < 2) return null;
      final isSof =
          marker >= 0xc0 &&
          marker <= 0xcf &&
          marker != 0xc4 &&
          marker != 0xc8 &&
          marker != 0xcc;
      if (isSof) {
        if (i + 8 >= b.length) return null;
        return sized(be16(i + 7), be16(i + 5));
      }
      i += 2 + length;
    }
  }
  return null;
}

/// Returns true if [rawHost] points at a private network, loopback, link-local,
/// CGNAT, multicast, reserved, or non-public host that must never be fetched by
/// unprompted link previews.
bool isPrivateNetworkHost(String rawHost) {
  var host = rawHost.trim().toLowerCase();
  if (host.startsWith('[') && host.endsWith(']')) {
    host = host.substring(1, host.length - 1);
  }
  if (host.endsWith('.')) host = host.substring(0, host.length - 1);
  if (host.isEmpty) return true;
  if (host == 'localhost' ||
      host.endsWith('.localhost') ||
      host.endsWith('.local') ||
      host.endsWith('.internal') ||
      host.endsWith('.lan') ||
      host.endsWith('.home.arpa') ||
      host.endsWith('.ts.net')) {
    return true;
  }
  if (host.contains(':')) return _isPrivateIpv6(host);
  final labels = host.split('.');
  // Numeric hosts in non-canonical forms (`2130706433`, `0x7f.1`, `0177.0.0.1`,
  // `127.1`) can resolve to loopback/private addresses: only canonical dotted
  // quads are evaluated by range, all other numeric forms are rejected.
  if (labels.every((label) => _numericLabel.hasMatch(label))) {
    final octets = _dottedQuad(host);
    return octets == null || _isPrivateIpv4(octets);
  }
  // Single-label names (`intranet`, `router`) are never public DNS hosts.
  return labels.length == 1;
}

/// Returns true if [uri] is safe for an anonymous link preview fetch:
/// `http`/`https` only, non-empty public host, and no embedded credentials.
bool isAllowedLinkPreviewUri(Uri uri) {
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;
  if (uri.host.isEmpty || uri.userInfo.isNotEmpty) return false;
  return !isPrivateNetworkHost(uri.host);
}

List<int>? _dottedQuad(String host) {
  final parts = host.split('.');
  if (parts.length != 4) return null;
  final octets = <int>[];
  for (final part in parts) {
    if (!_decimalOctet.hasMatch(part)) return null;
    final value = int.parse(part);
    if (value > 255) return null;
    octets.add(value);
  }
  return octets;
}

bool _isPrivateIpv4(List<int> o) {
  final a = o[0];
  final b = o[1];
  final c = o[2];
  return a == 0 || // 0.0.0.0/8
      a == 10 || // 10.0.0.0/8
      (a == 100 && b >= 64 && b <= 127) || // 100.64.0.0/10 CGNAT / Tailscale
      a == 127 || // 127.0.0.0/8 loopback
      (a == 169 && b == 254) || // 169.254.0.0/16 link-local / cloud metadata
      (a == 172 && b >= 16 && b <= 31) || // 172.16.0.0/12
      (a == 192 && b == 0 && c == 0) || // 192.0.0.0/24
      (a == 192 && b == 0 && c == 2) || // 192.0.2.0/24 TEST-NET-1
      (a == 192 && b == 88 && c == 99) || // 192.88.99.0/24 6to4 relay
      (a == 192 && b == 168) || // 192.168.0.0/16
      (a == 198 && (b == 18 || b == 19)) || // 198.18.0.0/15 benchmarking
      (a == 198 && b == 51 && c == 100) || // 198.51.100.0/24 TEST-NET-2
      (a == 203 && b == 0 && c == 113) || // 203.0.113.0/24 TEST-NET-3
      a >= 224; // multicast, reserved, broadcast
}

bool _embeddedIpv4Private(int high, int low) =>
    _isPrivateIpv4([high >> 8, high & 0xff, low >> 8, low & 0xff]);

bool _isPrivateIpv6(String host) {
  final groups = _parseIpv6(host);
  if (groups == null) return true;
  final g = groups;
  final zeroHead = g.take(5).every((group) => group == 0);
  if (zeroHead && (g[5] == 0 || g[5] == 0xffff)) {
    return _embeddedIpv4Private(g[6], g[7]);
  }
  if (g[0] == 0x64 &&
      g[1] == 0xff9b &&
      g.skip(2).take(4).every((group) => group == 0)) {
    return _embeddedIpv4Private(g[6], g[7]);
  }
  if (g[0] == 0x2002) return _embeddedIpv4Private(g[1], g[2]);
  return (g[0] & 0xfe00) == 0xfc00 || // fc00::/7 ULA
      (g[0] & 0xffc0) == 0xfe80 || // fe80::/10 link-local
      (g[0] & 0xffc0) == 0xfec0 || // fec0::/10 site-local
      (g[0] & 0xff00) == 0xff00 || // ff00::/8 multicast
      (g[0] == 0x2001 && g[1] == 0x0db8); // 2001:db8::/32 documentation
}

List<int>? _parseIpv6(String host) {
  if (host.contains('%')) return null;
  final compression = host.indexOf('::');
  if (compression != host.lastIndexOf('::')) return null;

  List<int>? side(String text) {
    if (text.isEmpty) return <int>[];
    final groups = <int>[];
    final tokens = text.split(':');
    for (var i = 0; i < tokens.length; i++) {
      final token = tokens[i];
      if (i == tokens.length - 1 && token.contains('.')) {
        final octets = _dottedQuad(token);
        if (octets == null) return null;
        groups
          ..add(octets[0] << 8 | octets[1])
          ..add(octets[2] << 8 | octets[3]);
        continue;
      }
      if (!_ipv6Group.hasMatch(token)) return null;
      groups.add(int.parse(token, radix: 16));
    }
    return groups;
  }

  if (compression < 0) {
    final all = side(host);
    return all != null && all.length == 8 ? all : null;
  }
  final head = side(host.substring(0, compression));
  final tail = side(host.substring(compression + 2));
  if (head == null || tail == null || head.length + tail.length > 7) {
    return null;
  }
  return [...head, ...List.filled(8 - head.length - tail.length, 0), ...tail];
}

/// Title of the page at [uri], or null when its first
/// [kLinkPreviewMaxBytes] hold none. Reading stops at the end of the title;
/// decoding and the regex run off the main isolate.
Future<String?> fetchLinkPreviewTitle(
  Uri uri, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final client = http.Client();
  try {
    final request = http.Request('GET', uri)
      ..headers['User-Agent'] = kLinkPreviewUserAgent;
    final head = await () async {
      final response = await client.send(request);
      final bytes = await _readUntil(
        response.stream,
        maxBytes: kLinkPreviewMaxBytes,
        stopNeedle: _titleEnd,
      );
      return (bytes: bytes, charset: _charset(response.headers));
    }().timeout(timeout);
    return await _parseTitleOffMain(head.bytes, head.charset);
  } finally {
    client.close();
  }
}

/// Fetches the HTML `<head>` of [uri] (up to [maxHtmlBytes], stopping at
/// `</head>`, [timeout] 8 s, no cookies/credentials, private hosts refused on
/// every redirect hop) and parses title + preview image URL off the main
/// isolate.
Future<LinkPreviewHead?> fetchLinkPreview(
  Uri uri, {
  Duration timeout = kLinkPreviewTimeout,
  int maxHtmlBytes = kLinkPreviewHtmlMaxBytes,
}) async {
  if (!isAllowedLinkPreviewUri(uri)) return null;
  final client = http.Client();
  try {
    final deadline = DateTime.now().add(timeout);
    final fetched = await _sendSafeGet(
      client,
      uri,
      accept: 'text/html,application/xhtml+xml',
      deadline: deadline,
    );
    if (fetched == null) return null;
    final contentType = fetched.response.headers['content-type'];
    if (!_isHtmlContentType(contentType)) {
      await _drainStream(fetched.response.stream);
      return null;
    }
    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      await _drainStream(fetched.response.stream);
      return null;
    }
    final bytes = await _readUntil(
      fetched.response.stream,
      maxBytes: maxHtmlBytes,
      stopNeedle: _headEnd,
    ).timeout(remaining);
    final charset = _charset(fetched.response.headers);
    final parsed = await _parseHeadOffMain(bytes, charset, fetched.finalUrl);
    String? safeImageUrl;
    if (parsed.imageUrl != null) {
      final imageUri = Uri.tryParse(parsed.imageUrl!);
      if (imageUri != null && isAllowedLinkPreviewUri(imageUri)) {
        safeImageUrl = imageUri.toString();
      }
    }
    return LinkPreviewHead(title: parsed.title, imageUrl: safeImageUrl);
  } catch (_) {
    return null;
  } finally {
    client.close();
  }
}

/// Downloads a preview image at [uri] within [maxBytes] (default 2 MB) and
/// [timeout] (default 8 s), refusing non-image responses, SVG, private hosts
/// (including redirects), and embedded credentials.
Future<Uint8List?> fetchLinkPreviewImage(
  Uri uri, {
  Duration timeout = kLinkPreviewTimeout,
  int maxBytes = kLinkPreviewImageMaxBytes,
}) async {
  if (!isAllowedLinkPreviewUri(uri)) return null;
  final client = http.Client();
  try {
    final deadline = DateTime.now().add(timeout);
    final fetched = await _sendSafeGet(
      client,
      uri,
      accept: 'image/*',
      deadline: deadline,
    );
    if (fetched == null) return null;
    final response = fetched.response;
    if (!_isRasterImageContentType(response.headers['content-type'])) {
      await _drainStream(response.stream);
      return null;
    }
    final declared = response.contentLength;
    if (declared != null && declared > maxBytes) {
      await _drainStream(response.stream);
      return null;
    }
    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      await _drainStream(response.stream);
      return null;
    }
    final bytes = await _readBounded(
      response.stream,
      maxBytes: maxBytes,
    ).timeout(remaining);
    if (bytes == null || !_hasRasterImageMagic(bytes)) return null;
    return bytes;
  } catch (_) {
    return null;
  } finally {
    client.close();
  }
}

// Shared bounded memory cache for fetched news preview image bytes, cleared on
// App Lock or connection authority change.
const int _kImageCacheMaxEntries = 32;
const int _kImageCacheMaxBytes = 16 * 1024 * 1024;
const int _kFailedImageUrlsMax = 128;

final ByteBoundedLruCache<String, Uint8List> _previewImageCache = () {
  final cache = ByteBoundedLruCache<String, Uint8List>(
    maxEntries: _kImageCacheMaxEntries,
    maxBytes: _kImageCacheMaxBytes,
    sizeOf: (key, value) => key.length * 2 + value.length,
  );
  PrivateRenderCaches.register(() {
    cache.clear();
    _previewImageFetches.clear();
    _failedImageUrls.clear();
  });
  PrivateRenderCaches.registerConnection((_) {
    cache.clear();
    _previewImageFetches.clear();
    _failedImageUrls.clear();
  });
  return cache;
}();

final Map<String, Future<Uint8List?>> _previewImageFetches = {};
final Set<String> _failedImageUrls = <String>{};

/// Synchronously returns cached preview image bytes for [imageUrl], if present.
Uint8List? lookupCachedLinkPreviewImage(String imageUrl) =>
    _previewImageCache.lookup(imageUrl)?.value;

/// Whether [imageUrl] already failed to download in this session.
bool isFailedLinkPreviewImage(String imageUrl) =>
    _failedImageUrls.contains(imageUrl);

/// Downloads and caches preview image bytes for [imageUrl], deduplicating
/// concurrent callers for the same URL. Resolves to null, without caching,
/// when the image is not a photo ([looksLikePhoto]): an outlet's icon or logo
/// is never drawn as the news card's picture.
Future<Uint8List?> loadCachedLinkPreviewImage(String imageUrl) {
  final cached = _previewImageCache.lookup(imageUrl);
  if (cached != null) return SynchronousFuture<Uint8List?>(cached.value);
  if (_failedImageUrls.contains(imageUrl)) {
    return SynchronousFuture<Uint8List?>(null);
  }
  return _previewImageFetches[imageUrl] ??= _loadAndCachePreviewImage(imageUrl);
}

Future<Uint8List?> _loadAndCachePreviewImage(String imageUrl) async {
  try {
    final uri = Uri.tryParse(imageUrl);
    // An icon-looking URL is refused before any download.
    if (uri == null ||
        !isAllowedLinkPreviewUri(uri) ||
        !looksLikePhotoUrl(uri)) {
      _recordFailedImageUrl(imageUrl);
      return null;
    }
    final bytes = await fetchLinkPreviewImage(uri);
    // Only photos are cached: a logo or banner is remembered as failed, so the
    // card stays compact and the URL is not requested again this session.
    if (bytes == null || !looksLikePhoto(uri, bytes: bytes)) {
      _recordFailedImageUrl(imageUrl);
      return null;
    }
    _previewImageCache.put(imageUrl, bytes);
    return bytes;
  } finally {
    _previewImageFetches.remove(imageUrl);
  }
}

void _recordFailedImageUrl(String url) {
  if (_failedImageUrls.length >= _kFailedImageUrlsMax) {
    _failedImageUrls.remove(_failedImageUrls.first);
  }
  _failedImageUrls.add(url);
}

Future<({http.StreamedResponse response, Uri finalUrl})?> _sendSafeGet(
  http.Client client,
  Uri initialUri, {
  required String accept,
  required DateTime deadline,
  int maxRedirects = kLinkPreviewMaxRedirects,
}) async {
  var current = initialUri;
  for (var redirects = 0; redirects <= maxRedirects; redirects++) {
    if (!isAllowedLinkPreviewUri(current)) return null;
    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) return null;
    final request = http.Request('GET', current)
      ..followRedirects = false
      ..headers['Accept'] = accept
      ..headers['User-Agent'] = kLinkPreviewUserAgent;
    final response = await client.send(request).timeout(remaining);
    if (response.statusCode >= 300 && response.statusCode < 400) {
      final location = response.headers['location'];
      await _drainStream(response.stream);
      if (location == null ||
          location.trim().isEmpty ||
          redirects == maxRedirects) {
        return null;
      }
      Uri next;
      try {
        next = current.resolve(location.trim());
      } on FormatException {
        return null;
      }
      if (!isAllowedLinkPreviewUri(next)) return null;
      current = next;
      continue;
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await _drainStream(response.stream);
      return null;
    }
    return (response: response, finalUrl: current);
  }
  return null;
}

Future<void> _drainStream(Stream<List<int>> stream) async {
  try {
    await stream.listen((_) {}).cancel();
  } catch (_) {
    // Ignore close/cancel errors on discarded streams.
  }
}

// Top-level functions so isolate closures capture only their arguments.
Future<String?> _parseTitleOffMain(Uint8List head, String? charset) {
  debugLinkPreviewParseObserver?.call(true);
  return Isolate.run(() => parseLinkPreviewTitle(head, charset));
}

Future<LinkPreviewHead> _parseHeadOffMain(
  Uint8List head,
  String? charset,
  Uri finalUrl,
) {
  debugLinkPreviewParseObserver?.call(true);
  return Isolate.run(() => parseLinkPreviewHead(head, charset, finalUrl));
}

/// The `<title>` of an HTML [head] encoded in [charset] (Latin-1 when
/// unknown, as `http.Response.body` decodes it).
@visibleForTesting
String? parseLinkPreviewTitle(Uint8List head, String? charset) {
  final encoding = charset == null ? null : Encoding.getByName(charset);
  final text = switch (encoding) {
    null => latin1.decode(head),
    final Utf8Codec _ => utf8.decode(head, allowMalformed: true),
    final Encoding other => other.decode(head),
  };
  final match = RegExp(
    r'<title[^>]*>(.*?)</title>',
    caseSensitive: false,
    dotAll: true,
  ).firstMatch(text);
  return match?.group(1)?.trim().replaceAll(RegExp(r'\s+'), ' ');
}

/// Extracts the absolute preview image URL from an HTML [head] encoded in
/// [charset], resolving relative URLs against [finalUrl].
///
/// Precedence: `og:image:secure_url` > `og:image` > `og:image:url` >
/// `twitter:image` > `twitter:image:src`. Returns null when none is found or
/// none resolves to an `http`/`https` URL.
String? parseLinkPreviewImage(Uint8List head, String? charset, Uri finalUrl) =>
    parseLinkPreviewHead(head, charset, finalUrl).imageUrl;

/// Extracts both title (`og:title` > `twitter:title` > `<title>`) and preview
/// image URL from an HTML [head] encoded in [charset], resolved against
/// [finalUrl].
LinkPreviewHead parseLinkPreviewHead(
  Uint8List head,
  String? charset,
  Uri finalUrl,
) {
  if (head.isEmpty) return const LinkPreviewHead();
  final decoded = _decodeHtml(head, charset);
  final cutoff = _headCutoff.firstMatch(decoded);
  final headSlice = cutoff == null
      ? decoded
      : decoded.substring(0, cutoff.start);
  final cleanHead = headSlice.replaceAll(_htmlComment, '');

  final metas = <String, String>{};
  for (final tagMatch in _metaTag.allMatches(cleanHead)) {
    final attrsText = tagMatch.group(1);
    if (attrsText == null || attrsText.isEmpty) continue;
    String? property;
    String? name;
    String? content;
    for (final attr in _attrPattern.allMatches(attrsText)) {
      final attrName = attr.group(1)!.toLowerCase();
      final value = attr.group(2) ?? attr.group(3) ?? attr.group(4) ?? '';
      if (attrName == 'property') {
        property ??= value;
      } else if (attrName == 'name') {
        name ??= value;
      } else if (attrName == 'content') {
        content ??= value;
      }
    }
    final key = (property ?? name)?.trim().toLowerCase();
    if (key == null || key.isEmpty || content == null) continue;
    final value = _unescapeHtmlEntities(content).trim();
    if (value.isEmpty) continue;
    metas.putIfAbsent(key, () => value);
  }

  String? imageUrl;
  for (final key in _imageMetaPrecedence) {
    final raw = metas[key];
    if (raw == null) continue;
    final resolved = _resolveHttpUrl(finalUrl, raw);
    // A front page's icon (`apple-touch-icon-180x180.png`, `/300x300/`) is
    // skipped so a later candidate with a real photo can still win.
    if (resolved != null && looksLikePhotoUrl(Uri.parse(resolved))) {
      imageUrl = resolved;
      break;
    }
  }

  String? title = metas['og:title'] ?? metas['twitter:title'];
  if (title == null) {
    final titleMatch = _titleTag.firstMatch(cleanHead);
    final rawTitle = titleMatch?.group(1);
    if (rawTitle != null) {
      final cleaned = _unescapeHtmlEntities(
        rawTitle,
      ).trim().replaceAll(RegExp(r'\s+'), ' ');
      if (cleaned.isNotEmpty) title = cleaned;
    }
  } else {
    title = title.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (title.isEmpty) title = null;
  }

  return LinkPreviewHead(title: title, imageUrl: imageUrl);
}

String _decodeHtml(Uint8List bytes, String? charset) {
  final normalized = charset?.trim().replaceAll('"', '').replaceAll("'", '');
  final encoding = normalized == null || normalized.isEmpty
      ? null
      : Encoding.getByName(normalized);
  return switch (encoding) {
    null || Utf8Codec _ => utf8.decode(bytes, allowMalformed: true),
    final Encoding other => other.decode(bytes),
  };
}

String _unescapeHtmlEntities(String input) {
  if (!input.contains('&')) return input;
  return input.replaceAllMapped(_htmlEntity, (match) {
    final token = match.group(1)!;
    if (token.startsWith('#x') || token.startsWith('#X')) {
      final code = int.tryParse(token.substring(2), radix: 16);
      if (_isValidScalarValue(code)) return String.fromCharCode(code!);
      return match.group(0)!;
    }
    if (token.startsWith('#')) {
      final code = int.tryParse(token.substring(1));
      if (_isValidScalarValue(code)) return String.fromCharCode(code!);
      return match.group(0)!;
    }
    return _namedEntities[token.toLowerCase()] ?? match.group(0)!;
  });
}

bool _isValidScalarValue(int? code) =>
    code != null &&
    code > 0 &&
    code <= 0x10ffff &&
    !(code >= 0xd800 && code <= 0xdfff);

String? _resolveHttpUrl(Uri base, String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  try {
    final resolved = base.resolve(trimmed.replaceAll(' ', '%20'));
    final scheme = resolved.scheme.toLowerCase();
    if ((scheme == 'http' || scheme == 'https') && resolved.host.isNotEmpty) {
      return resolved.toString();
    }
  } on FormatException {
    return null;
  }
  return null;
}

Future<Uint8List> _readUntil(
  Stream<List<int>> body, {
  required int maxBytes,
  required List<int> stopNeedle,
}) async {
  final buffer = Uint8List(maxBytes);
  var length = 0;
  await for (final chunk in body) {
    final take = chunk.length < buffer.length - length
        ? chunk.length
        : buffer.length - length;
    final from = length > stopNeedle.length ? length - stopNeedle.length : 0;
    buffer.setRange(length, length + take, chunk);
    length += take;
    if (length == buffer.length ||
        _containsAsciiNeedle(buffer, from, length, stopNeedle)) {
      break;
    }
  }
  return buffer.sublist(0, length);
}

Future<Uint8List?> _readBounded(
  Stream<List<int>> body, {
  required int maxBytes,
}) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in body) {
    if (builder.length + chunk.length > maxBytes) {
      return null;
    }
    builder.add(chunk);
  }
  return builder.takeBytes();
}

bool _containsAsciiNeedle(Uint8List bytes, int from, int to, List<int> needle) {
  outer:
  for (var i = from; i + needle.length <= to; i++) {
    for (var j = 0; j < needle.length; j++) {
      // ASCII lower-casing; the needle is all lower case.
      var byte = bytes[i + j];
      if (byte >= 0x41 && byte <= 0x5a) byte += 0x20;
      if (byte != needle[j]) continue outer;
    }
    return true;
  }
  return false;
}

bool _isHtmlContentType(String? contentType) {
  if (contentType == null) return false;
  final lower = contentType.toLowerCase();
  return lower.contains('text/html') || lower.contains('xhtml');
}

bool _isRasterImageContentType(String? contentType) {
  if (contentType == null) return false;
  final mime = contentType.split(';').first.trim().toLowerCase();
  return mime.startsWith('image/') && mime != 'image/svg+xml';
}

bool _hasRasterImageMagic(Uint8List bytes) {
  // PNG
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4e &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0d &&
      bytes[5] == 0x0a &&
      bytes[6] == 0x1a &&
      bytes[7] == 0x0a) {
    return true;
  }
  // JPEG
  if (bytes.length >= 3 &&
      bytes[0] == 0xff &&
      bytes[1] == 0xd8 &&
      bytes[2] == 0xff) {
    return true;
  }
  // WebP
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return true;
  }
  // GIF87a / GIF89a
  return bytes.length >= 6 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38 &&
      (bytes[4] == 0x37 || bytes[4] == 0x39) &&
      bytes[5] == 0x61;
}

String? _charset(Map<String, String> headers) {
  final type = headers['content-type'];
  if (type == null) return null;
  final match = RegExp(
    r'charset\s*=\s*"?([^";\s]+)',
    caseSensitive: false,
  ).firstMatch(type);
  return match?.group(1);
}
