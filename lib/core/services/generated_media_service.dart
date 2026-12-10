import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../models/hosted_groups.dart' show HostedGroupAttachment;
import 'tool_result_scan_memo.dart';
import 'transcript_directive_parser.dart';

enum GeneratedMediaKind { image, video, audio, file }

/// What [GeneratedMediaService.ensureDownloaded] throws for a file with no
/// bytes: it is empty, not too large.
const generatedMediaEmptyMessage = 'generated media is empty';

enum GeneratedMediaSourceKind {
  serverPath,
  https,

  /// A file of a hosted room's own attachment store, read whole with
  /// `groups.attachment.download`. Its source is an identity (room, message
  /// and attachment ids), never a path or a URL, and its manifest gives the
  /// exact size the bytes must have.
  roomAttachment,
}

typedef GeneratedMediaProgress = void Function(int received, int? total);
typedef GeneratedMediaStreamingFetcher =
    Future<void> Function(
      String path,
      File destination,
      GeneratedMediaProgress onProgress,
      bool Function() isCancelled,
    );

class GeneratedMediaDownloadCancelled implements Exception {
  const GeneratedMediaDownloadCancelled();

  @override
  String toString() => 'generated_media_download_cancelled';
}

class GeneratedMediaAutoLoadCancellation {
  bool _isCancelled = false;
  final Set<void Function()> _listeners = {};

  bool get isCancelled => _isCancelled;

  void cancel() {
    if (_isCancelled) return;
    _isCancelled = true;
    final listeners = _listeners.toList(growable: false);
    _listeners.clear();
    for (final listener in listeners) {
      listener();
    }
  }

  void _addListener(void Function() listener) {
    if (_isCancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void _removeListener(void Function() listener) {
    _listeners.remove(listener);
  }
}

class _GeneratedMediaAutoLoadWaiter {
  final Completer<void> completer = Completer<void>();
}

class GeneratedMediaReference {
  final String source;
  final GeneratedMediaKind kind;
  final GeneratedMediaSourceKind sourceKind;
  final String displayName;
  final String mimeType;
  final int? sizeBytes;
  final DateTime? modifiedAt;

  /// True for a `::preview{file="….html"}` directive: Console draws the page
  /// live inside the reply (`HtmlPreviewFrame`, Desktop's sandboxed inline
  /// frame), never as an inline source-text preview.
  final bool htmlPreview;

  /// The directive's raw `height="…"`: only the preview's starting height
  /// (the page's measured height wins, as on Desktop). Null without one.
  final String? previewHeight;

  const GeneratedMediaReference({
    required this.source,
    required this.kind,
    required this.sourceKind,
    this.displayName = 'file',
    this.mimeType = 'application/octet-stream',
    this.sizeBytes,
    this.modifiedAt,
    this.htmlPreview = false,
    this.previewHeight,
  });
}

sealed class GeneratedMediaSegment {
  const GeneratedMediaSegment();
}

class GeneratedMediaTextSegment extends GeneratedMediaSegment {
  final String text;
  const GeneratedMediaTextSegment(this.text);
}

class GeneratedMediaFileSegment extends GeneratedMediaSegment {
  final GeneratedMediaReference reference;
  const GeneratedMediaFileSegment(this.reference);
}

/// Detects Hermes' canonical `MEDIA:<path-or-url>` directives and Desktop's
/// `::preview{file="…"}` transcript directive, and keeps their bytes in
/// app-private storage. Server paths are fetched by the authenticated
/// Dashboard client supplied by the caller; they are never exposed as public
/// URLs or Android external-storage paths.
class GeneratedMediaService {
  static const int maxImageBytes = 25 * 1024 * 1024;
  static const int maxVideoBytes = 100 * 1024 * 1024;
  static const int maxFileBytes = 100 * 1024 * 1024;
  static const int maxAutoImageBytes = 15 * 1024 * 1024;
  static const int maxAutoTextBytes = 2 * 1024 * 1024;
  static const int maxAutoPdfBytes = 20 * 1024 * 1024;
  static const int maxAutoAudioBytes = 25 * 1024 * 1024;
  static const int maxAutoVideoBytes = 60 * 1024 * 1024;
  static const int maxConcurrentAutoLoads = 2;
  static const int _maxCacheBytes = 512 * 1024 * 1024;

  /// Overrides the disk cache byte cap in tests.
  @visibleForTesting
  static int? maxCacheBytesForTesting;

  static int get _cacheCap => maxCacheBytesForTesting ?? _maxCacheBytes;

  /// App-support root, remembered after its first async resolution so a
  /// row can look up the disk cache synchronously on its first frame.
  static Directory? _cacheRoot;

  @visibleForTesting
  static set cacheRootForTesting(Directory? root) => _cacheRoot = root;

  /// Resolves the cache root ahead of the first chat (startup).
  static Future<void> warmCacheRoot() async {
    try {
      _cacheRoot = await getApplicationSupportDirectory();
    } catch (_) {
      // No path provider (tests, early startup): lookups stay async.
    }
  }

  static const int _maxRedirects = 3;

  static const Set<String> _imageExtensions = {
    '.png',
    '.jpg',
    '.jpeg',
    '.gif',
    '.webp',
    '.bmp',
    '.tiff',
  };
  static const Set<String> _videoExtensions = {
    '.mp4',
    '.mov',
    '.avi',
    '.mkv',
    '.webm',
    '.3gp',
  };
  static const Set<String> _audioExtensions = {
    '.mp3',
    '.m2a',
    '.wav',
    '.ogg',
    '.opus',
    '.m4a',
    '.flac',
  };
  static const Set<String> _executableExtensions = {
    '.apk',
    '.exe',
    '.msi',
    '.dmg',
    '.sh',
  };
  static const Set<String> _sensitiveDirectoryNames = {
    '.ssh',
    '.gnupg',
    '.aws',
    '.kube',
    '.docker',
    '.azure',
    '.gcloud',
  };
  static const Set<String> _sensitiveBasenames = {
    '.netrc',
    '.npmrc',
    '.pgpass',
    '.git-credentials',
    '.bash_history',
    '.zsh_history',
    '.python_history',
    '.psql_history',
    'authorized_keys',
    'key.properties',
    'credentials.json',
    'secrets.json',
    'id_rsa',
    'id_dsa',
    'id_ecdsa',
    'id_ed25519',
  };
  static const Set<String> _sensitiveExtensions = {
    '.jks',
    '.keystore',
    '.p12',
    '.pfx',
    '.pem',
    '.key',
    '.keytab',
    '.ovpn',
  };
  static const Set<String> _knownFileExtensions = {
    '.svg',
    '.pdf',
    '.docx',
    '.doc',
    '.odt',
    '.rtf',
    '.txt',
    '.md',
    '.epub',
    '.xlsx',
    '.xls',
    '.ods',
    '.csv',
    '.tsv',
    '.json',
    '.xml',
    '.yaml',
    '.yml',
    '.kmz',
    '.kml',
    '.geojson',
    '.gpx',
    '.pptx',
    '.ppt',
    '.odp',
    '.key',
    '.zip',
    '.tar',
    '.gz',
    '.tgz',
    '.bz2',
    '.xz',
    '.7z',
    '.rar',
    '.ipa',
    '.html',
    '.htm',
  };

  static final Map<String, Future<File>> _inFlight = {};
  static final List<_GeneratedMediaAutoLoadWaiter> _autoLoadWaiters = [];
  static int _activeAutoLoads = 0;

  static bool isTextLike(GeneratedMediaReference reference) {
    if (_isExecutableOrInstaller(
      reference.displayName,
      mimeType: reference.mimeType,
    )) {
      return false;
    }
    final lower = reference.displayName.toLowerCase();
    final dot = lower.lastIndexOf('.');
    final extension = dot < 0 ? '' : lower.substring(dot);
    return reference.mimeType.startsWith('text/') ||
        const {
          '.txt',
          '.md',
          '.log',
          '.json',
          '.yaml',
          '.yml',
          '.csv',
          '.py',
          '.dart',
          '.js',
          '.ts',
          '.sh',
          '.xml',
          '.html',
          '.toml',
          '.ini',
        }.contains(extension);
  }

  static bool allowsAutoLoad(GeneratedMediaReference reference) =>
      !_isExecutableOrInstaller(
        reference.displayName,
        mimeType: reference.mimeType,
      );

  static bool allowsExternalOpen(File file, {required String mimeType}) =>
      !_isExecutableOrInstaller(file.path, mimeType: mimeType);

  static Future<bool> isSafeForInlinePreview(
    GeneratedMediaReference reference,
    File file,
  ) async {
    final sourcePath = reference.sourceKind == GeneratedMediaSourceKind.https
        ? Uri.tryParse(reference.source)?.path ?? reference.source
        : reference.source;
    if (_isSensitivePath(sourcePath) ||
        _isSensitiveName(reference.displayName)) {
      return false;
    }
    try {
      final resolvedPath = await file.resolveSymbolicLinks();
      return !_isSensitivePath(resolvedPath);
    } on FileSystemException {
      return false;
    }
  }

  /// [isSafeForInlinePreview] without leaving the frame: the same checks on
  /// the same paths. For a copy already in the private cache, so a file
  /// card can be painted ready on its first frame.
  static bool isSafeForInlinePreviewSync(
    GeneratedMediaReference reference,
    File file,
  ) {
    final sourcePath = reference.sourceKind == GeneratedMediaSourceKind.https
        ? Uri.tryParse(reference.source)?.path ?? reference.source
        : reference.source;
    if (_isSensitivePath(sourcePath) ||
        _isSensitiveName(reference.displayName)) {
      return false;
    }
    try {
      return !_isSensitivePath(file.resolveSymbolicLinksSync());
    } on FileSystemException {
      return false;
    }
  }

  static ({String connectionKey, String fileKey})? cacheLocator(File file) {
    final fileName = file.uri.pathSegments.isEmpty
        ? ''
        : file.uri.pathSegments.last;
    final dot = fileName.indexOf('.');
    final fileKey = dot < 0 ? fileName : fileName.substring(0, dot);
    final parentSegments = file.parent.uri.pathSegments
        .where((segment) => segment.isNotEmpty)
        .toList();
    final rootSegments = file.parent.parent.uri.pathSegments
        .where((segment) => segment.isNotEmpty)
        .toList();
    final connectionKey = parentSegments.isEmpty ? '' : parentSegments.last;
    final rootName = rootSegments.isEmpty ? '' : rootSegments.last;
    final sha256Key = RegExp(r'^[a-f0-9]{64}$');
    if (rootName != 'generated_media' ||
        !sha256Key.hasMatch(connectionKey) ||
        !sha256Key.hasMatch(fileKey)) {
      return null;
    }
    return (connectionKey: connectionKey, fileKey: fileKey);
  }

  static int autoLoadLimit(GeneratedMediaReference reference) {
    if (reference.kind == GeneratedMediaKind.image) return maxAutoImageBytes;
    if (reference.kind == GeneratedMediaKind.video) return maxAutoVideoBytes;
    if (reference.kind == GeneratedMediaKind.audio) return maxAutoAudioBytes;
    if (isTextLike(reference)) return maxAutoTextBytes;
    if (reference.mimeType == 'application/pdf' ||
        reference.displayName.toLowerCase().endsWith('.pdf')) {
      return maxAutoPdfBytes;
    }
    return maxAutoPdfBytes;
  }

  static Future<T> runAutoLoad<T>(
    Future<T> Function() load, {
    GeneratedMediaAutoLoadCancellation? cancellation,
    bool Function()? isCancelled,
  }) async {
    bool cancelled() =>
        cancellation?.isCancelled == true || (isCancelled?.call() ?? false);

    if (cancelled()) throw const GeneratedMediaDownloadCancelled();

    if (_activeAutoLoads < maxConcurrentAutoLoads) {
      _activeAutoLoads++;
    } else {
      final waiter = _GeneratedMediaAutoLoadWaiter();
      void cancelWaiter() {
        if (_autoLoadWaiters.remove(waiter)) {
          waiter.completer.completeError(
            const GeneratedMediaDownloadCancelled(),
          );
        }
      }

      cancellation?._addListener(cancelWaiter);
      _autoLoadWaiters.add(waiter);
      try {
        await waiter.completer.future;
      } finally {
        cancellation?._removeListener(cancelWaiter);
      }
      if (cancelled()) {
        _releaseAutoLoadSlot();
        throw const GeneratedMediaDownloadCancelled();
      }
    }

    try {
      return await load();
    } finally {
      _releaseAutoLoadSlot();
    }
  }

  /// Drops slots held by loads a previous widget test abandoned.
  @visibleForTesting
  static void resetAutoLoadsForTesting() {
    _activeAutoLoads = 0;
    _autoLoadWaiters.clear();
  }

  static void _releaseAutoLoadSlot() {
    _activeAutoLoads--;
    if (_autoLoadWaiters.isEmpty) return;
    final waiter = _autoLoadWaiters.removeAt(0);
    _activeAutoLoads++;
    waiter.completer.complete();
  }

  static List<GeneratedMediaSegment> parseSegments(String content) {
    if (content.isEmpty ||
        (!content.contains('MEDIA:') && !content.contains('::preview'))) {
      return <GeneratedMediaSegment>[GeneratedMediaTextSegment(content)];
    }

    final segments = <GeneratedMediaSegment>[];
    final lines = content.split('\n');
    final text = StringBuffer();
    String? fenceMarker;
    var fenceWidth = 0;
    var withheldDirective = false;
    // One file, one piece: index in [segments] of each file already placed.
    final placed = <String, int>{};

    void flushText() {
      if (text.isEmpty) return;
      segments.add(GeneratedMediaTextSegment(text.toString()));
      text.clear();
    }

    for (var index = 0; index < lines.length; index++) {
      final line = lines[index];
      final hasNewline = index < lines.length - 1;
      final trimmed = line.trimLeft();
      final fence = RegExp(r'^(`{3,}|~{3,})').firstMatch(trimmed)?.group(1);
      if (fence != null &&
          (fenceMarker == null ||
              (fence[0] == fenceMarker && fence.length >= fenceWidth))) {
        if (fenceMarker == null) {
          fenceMarker = fence[0];
          fenceWidth = fence.length;
        } else {
          fenceMarker = null;
          fenceWidth = 0;
        }
        text.write(line);
        if (hasNewline) text.write('\n');
        continue;
      }

      final reference = fenceMarker != null ? null : _parseLine(line);
      if (reference == null) {
        // Outside a code fence, MEDIA is a control directive rather than prose.
        // Drop malformed/unsupported directives so local paths, signed URLs or
        // traversal attempts never leak through Markdown, clipboard or TTS.
        if (fenceMarker == null &&
            (line.trimLeft().startsWith('MEDIA:') ||
                _isRejectedPreviewDirective(line))) {
          withheldDirective = true;
          if (hasNewline) text.write('\n');
          continue;
        }
        text.write(line);
        if (hasNewline) text.write('\n');
        continue;
      }

      final identity = _fileIdentity(reference);
      final earlier = placed[identity];
      if (earlier != null) {
        // Same file named again (`MEDIA:` and `::preview`, in either order):
        // it keeps its first place; a live HTML preview wins over a plain
        // file so its frame and height are not lost.
        final kept = (segments[earlier] as GeneratedMediaFileSegment).reference;
        if (reference.htmlPreview && !kept.htmlPreview) {
          segments[earlier] = GeneratedMediaFileSegment(reference);
        }
        if (hasNewline) text.write('\n');
        continue;
      }
      flushText();
      placed[identity] = segments.length;
      segments.add(GeneratedMediaFileSegment(reference));
      if (hasNewline) text.write('\n');
    }
    flushText();
    if (segments.isNotEmpty) return segments;
    return <GeneratedMediaSegment>[
      GeneratedMediaTextSegment(withheldDirective ? '' : content),
    ];
  }

  /// What makes two directives the same file: the source kind and its
  /// normalized source. A server path has each segment percent-decoded (the
  /// parser already refused empty, `.` and `..` segments); an https source
  /// is already `Uri`-canonical without its fragment.
  static String _fileIdentity(GeneratedMediaReference reference) {
    final source = reference.source;
    String decoded(String segment) {
      try {
        return decodeMediaSegment(segment);
      } on FormatException {
        return segment;
      }
    }

    final normalized = reference.sourceKind == GeneratedMediaSourceKind.https
        ? source
        : source.split('/').map(decoded).join('/');
    return '${reference.sourceKind.name}\u0000$normalized';
  }

  static GeneratedMediaReference? referenceFromSource(String rawSource) {
    final source = rawSource.trim();
    if (source.isEmpty) return null;
    return _parseDirective('MEDIA:$source');
  }

  /// An item of «Artefactos» to fetch the way Hermes Desktop does
  /// (`downloadGatewayMediaFile`, `/api/fs/download` with the session): an
  /// `https` URL as [referenceFromSource] takes it, or a path on the Hermes
  /// machine in any form Desktop hands to the gateway (absolute, `~/…`,
  /// relative to the conversation's folder, `file:`, a Windows path), which
  /// the gateway resolves against that session's folder and guards. The
  /// same sensitive-path refusal as `MEDIA:` applies. Null for anything
  /// else: `http:`, `data:`, other schemes, credentials in the query, a
  /// sensitive path.
  static GeneratedMediaReference? artifactReference(String rawValue) {
    final value = rawValue.trim();
    if (value.isEmpty ||
        value.length > 2048 ||
        value.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
      return null;
    }
    if (value.toLowerCase().startsWith('https:')) {
      return referenceFromSource(value);
    }
    final windows = RegExp(r'^[A-Za-z]:[\\/]').hasMatch(value);
    final scheme = windows ? null : Uri.tryParse(value)?.scheme.toLowerCase();
    var path = value;
    if (scheme != null && scheme.isNotEmpty) {
      if (scheme != 'file') return null;
      final uri = Uri.tryParse(value);
      if (uri == null) return null;
      path = uri.path;
    }
    if (_isSensitivePath(path)) return null;
    final rawName = _decodedBasename(path);
    if (rawName.isEmpty || _isSensitiveName(rawName)) return null;
    final displayName = _displayName(rawName);
    final lower = rawName.toLowerCase();
    final kind = _imageExtensions.any(lower.endsWith)
        ? GeneratedMediaKind.image
        : _videoExtensions.any(lower.endsWith)
        ? GeneratedMediaKind.video
        : _audioExtensions.any(lower.endsWith)
        ? GeneratedMediaKind.audio
        : GeneratedMediaKind.file;
    return GeneratedMediaReference(
      source: value,
      kind: kind,
      sourceKind: GeneratedMediaSourceKind.serverPath,
      displayName: displayName,
      mimeType: _mimeType(displayName, kind),
    );
  }

  /// One transcript line: a `MEDIA:` directive or a whole-line
  /// `::preview{file="…"}` directive (Desktop contract). Any other `::name`
  /// stays prose.
  static GeneratedMediaReference? _parseLine(String line) =>
      _parseDirective(line) ?? _parsePreviewDirective(line);

  static const Set<String> _htmlExtensions = {'.html', '.htm', '.xhtml'};

  /// `::preview{file="X"}`: X is handled exactly like `MEDIA:X` (same path
  /// and URL protections). An `.html` target is flagged
  /// [GeneratedMediaReference.htmlPreview] (a live preview) and keeps its
  /// `height` as [GeneratedMediaReference.previewHeight].
  static GeneratedMediaReference? _parsePreviewDirective(String line) {
    final directive = parseTranscriptDirective(line);
    if (directive == null || directive.name != 'preview') return null;
    final file = directive.attrs['file'];
    if (file == null) return null;
    final reference = referenceFromSource(file);
    if (reference == null) return null;
    final lowerName = reference.displayName.toLowerCase();
    if (!_htmlExtensions.any(lowerName.endsWith)) return reference;
    return GeneratedMediaReference(
      source: reference.source,
      kind: GeneratedMediaKind.file,
      sourceKind: reference.sourceKind,
      displayName: reference.displayName,
      mimeType: 'text/html',
      sizeBytes: reference.sizeBytes,
      modifiedAt: reference.modifiedAt,
      htmlPreview: true,
      previewHeight: directive.attrs['height'],
    );
  }

  /// A well-formed `::preview{file="…"}` whose target was rejected: withheld
  /// like a malformed `MEDIA:` line so the path never reaches the transcript.
  static bool _isRejectedPreviewDirective(String line) {
    final directive = parseTranscriptDirective(line);
    return directive != null &&
        directive.name == 'preview' &&
        directive.attrs.containsKey('file');
  }

  /// Extracts only successful first-party producer results. `agent_visible_image`
  /// is deliberately never fetched: it may be a sandbox-only path.
  static List<GeneratedMediaReference> referencesFromToolResult(
    String? toolName,
    Object? rawResult,
  ) {
    final normalizedName = toolName?.trim().toLowerCase();
    if (normalizedName != 'image_generate' &&
        normalizedName != 'video_generate') {
      return const [];
    }
    return ToolResultScanMemo.scan(
      normalizedName == 'image_generate'
          ? ToolResultScan.imageProducer
          : ToolResultScan.videoProducer,
      rawResult,
      () => _referencesFromProducerResult(normalizedName!, rawResult),
    );
  }

  static List<GeneratedMediaReference> _referencesFromProducerResult(
    String normalizedName,
    Object? rawResult,
  ) {
    Object? decoded = rawResult;
    if (decoded is String) {
      try {
        decoded = jsonDecode(decoded);
      } catch (_) {
        return const [];
      }
    }
    if (decoded is! Map || decoded['success'] != true) return const [];

    final fields = normalizedName == 'image_generate'
        ? const ['host_image', 'image']
        : const ['video'];
    for (final field in fields) {
      final value = decoded[field];
      if (value is! String) continue;
      final reference = referenceFromSource(value);
      if (reference == null) continue;
      final expectedKind = normalizedName == 'image_generate'
          ? GeneratedMediaKind.image
          : GeneratedMediaKind.video;
      if (reference.kind == expectedKind) {
        return List<GeneratedMediaReference>.unmodifiable([reference]);
      }
    }
    return const [];
  }

  /// Canonical `MEDIA:` directives carried by a plain-text tool result (TTS,
  /// MCP image/audio blocks, custom tools), plus the JSON `media_tag` field
  /// that some tools return. Only whole-line directives outside code fences
  /// count, exactly like assistant text; the cheap `MEDIA:` probe keeps
  /// ordinary tool output off the parser.
  static List<GeneratedMediaReference> referencesFromToolText(Object? raw) {
    if (raw is! String) return const [];
    return ToolResultScanMemo.scan(
      ToolResultScan.toolText,
      raw,
      () => _referencesFromToolText(raw),
    );
  }

  static List<GeneratedMediaReference> _referencesFromToolText(String raw) {
    if (!raw.contains('MEDIA:')) return const [];
    final references = <GeneratedMediaReference>[];
    final seen = <String>{};
    void collect(String text) {
      for (final segment in parseSegments(text)) {
        if (segment is! GeneratedMediaFileSegment) continue;
        if (seen.add(segment.reference.source)) {
          references.add(segment.reference);
        }
      }
    }

    collect(raw);
    final trimmed = raw.trimLeft();
    if (trimmed.startsWith('{')) {
      try {
        final decoded = jsonDecode(trimmed);
        final tag = decoded is Map ? decoded['media_tag'] : null;
        if (tag is String) collect(tag);
      } catch (_) {
        // Not JSON: the line scan above already covered it.
      }
    }
    return List<GeneratedMediaReference>.unmodifiable(references);
  }

  static GeneratedMediaReference? _parseDirective(String line) {
    final match = RegExp(r'^\s*MEDIA:\s*(.*?)\s*$').firstMatch(line);
    if (match == null) return null;
    var source = (match.group(1) ?? '').trim();
    if (source.length >= 2 &&
        ((source.startsWith('"') && source.endsWith('"')) ||
            (source.startsWith("'") && source.endsWith("'")))) {
      source = source.substring(1, source.length - 1).trim();
    }
    if (source.isEmpty || source.contains('\u0000')) return null;

    final uri = Uri.tryParse(source);
    final sourceKind = uri != null && uri.scheme.toLowerCase() == 'https'
        ? GeneratedMediaSourceKind.https
        : GeneratedMediaSourceKind.serverPath;
    if (uri != null &&
        uri.hasScheme &&
        sourceKind != GeneratedMediaSourceKind.https) {
      // Explicitly reject http:, file:, data: and custom schemes.
      return null;
    }
    if (sourceKind == GeneratedMediaSourceKind.https) {
      if (uri == null ||
          !uri.hasAuthority ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty ||
          _hasCredentialQuery(uri)) {
        return null;
      }
      source = uri.removeFragment().toString();
    }
    if (sourceKind == GeneratedMediaSourceKind.serverPath &&
        !_isSafeServerPath(source)) {
      return null;
    }

    final path = sourceKind == GeneratedMediaSourceKind.https
        ? uri!.path
        : source;
    if (_isSensitivePath(path)) return null;
    final rawName = _decodedBasename(path);
    if (_isSensitiveName(rawName)) return null;
    final displayName = _displayName(rawName);
    final lower = path.toLowerCase();
    final kind = _imageExtensions.any(lower.endsWith)
        ? GeneratedMediaKind.image
        : _videoExtensions.any(lower.endsWith)
        ? GeneratedMediaKind.video
        : _audioExtensions.any(lower.endsWith)
        ? GeneratedMediaKind.audio
        : GeneratedMediaKind.file;
    return GeneratedMediaReference(
      source: source,
      kind: kind,
      sourceKind: sourceKind,
      displayName: displayName,
      mimeType: _mimeType(displayName, kind),
    );
  }

  static bool _hasCredentialQuery(Uri uri) {
    try {
      return uri.queryParametersAll.keys.any(
        (key) => RegExp(
          r'(^|[_-])(token|key|secret|signature|credential|password|auth)($|[_-])',
          caseSensitive: false,
        ).hasMatch(key),
      );
    } on FormatException {
      return true;
    }
  }

  /// Percent-decodes one path segment of a MEDIA reference. A segment with
  /// no `%` is already literal (raw Unicode included) and is returned as is;
  /// [Uri.decodeComponent] would throw an [ArgumentError] on it. A malformed
  /// escape surfaces as [FormatException] so callers withhold the directive.
  static String decodeMediaSegment(String raw) {
    if (!raw.contains('%')) return raw;
    try {
      return Uri.decodeComponent(raw);
    } on ArgumentError catch (error) {
      throw FormatException(error.message?.toString() ?? 'Invalid encoding');
    }
  }

  static String _decodedBasename(String path) {
    final raw = path.replaceAll('\\', '/').split('/').last;
    try {
      return decodeMediaSegment(raw);
    } on FormatException {
      return raw;
    }
  }

  static String _displayName(String name) {
    var safe = name
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f\x7f]'), '_')
        .replaceAll(RegExp(r'\.{2,}'), '.')
        .trim();
    safe = safe.replaceFirst(RegExp(r'^\.+'), '');
    if (safe.length > 120) safe = safe.substring(0, 120);
    return safe.isEmpty ? 'file' : safe;
  }

  /// Strict lexical gate for generated images before any host read or cache.
  /// Encoded/file-URL aliases are refused, never silently decoded/rebased.
  static bool isSafeGeneratedImageSource(String source) {
    if (source.isEmpty ||
        source.length > 4096 ||
        source.contains('%') ||
        source.contains(String.fromCharCode(92)) ||
        source.contains(RegExp(r'[\x00-\x20\x7f]')) ||
        source.startsWith('file:')) {
      return false;
    }
    final path = source.startsWith('https://')
        ? Uri.tryParse(source)?.path
        : source;
    if (path == null || path.isEmpty) return false;
    final parts = path.split('/');
    if (parts
        .skip(path.startsWith('/') ? 1 : 0)
        .any((p) => p.isEmpty || p == '.' || p == '..')) {
      return false;
    }
    if (_isSensitivePath(path)) return false;
    for (final part in parts.where((p) => p.isNotEmpty)) {
      if (_sensitiveDirectoryNames.contains(part.toLowerCase()) ||
          _isSensitiveName(part)) {
        return false;
      }
    }
    final name = parts.last.toLowerCase();
    if (!_imageExtensions.any(name.endsWith)) return false;
    return !_sensitiveBasenames.any((s) => name.startsWith('$s.'));
  }

  static bool _isSensitiveName(String name) {
    final lower = name.toLowerCase();
    if (lower == '.env' ||
        lower.endsWith('.env') ||
        lower.startsWith('.env.') ||
        _sensitiveBasenames.contains(lower)) {
      return true;
    }
    return _sensitiveExtensions.any(lower.endsWith);
  }

  static bool _isSensitivePath(String path) {
    final components = _decodedPathComponents(path);
    if (components == null || components.isEmpty) return true;
    final lower = components
        .map((component) => component.toLowerCase())
        .toList();
    if (path.startsWith('/') &&
        const {'proc', 'sys', 'dev'}.contains(lower.first)) {
      return true;
    }
    if (_isSensitiveName(lower.last)) return true;

    for (var index = 0; index < lower.length; index++) {
      final component = lower[index];
      if (component == '.config' &&
          index + 1 < lower.length &&
          lower[index + 1] == 'gcloud') {
        return true;
      }
      if (!_sensitiveDirectoryNames.contains(component)) continue;
      final isAllowedSshPublicFile =
          component == '.ssh' &&
          index == lower.length - 2 &&
          !lower.last.startsWith('.') &&
          (lower.last == 'known_hosts' || lower.last.endsWith('.pub'));
      if (!isAllowedSshPublicFile) return true;
    }
    return false;
  }

  static List<String>? _decodedPathComponents(String path) {
    final components = <String>[];
    for (final raw in path.replaceAll('\\', '/').split('/')) {
      if (raw.isEmpty) continue;
      try {
        final decoded = decodeMediaSegment(raw);
        if (decoded.isEmpty ||
            decoded.contains('/') ||
            decoded.contains('\\')) {
          return null;
        }
        components.add(decoded);
      } on FormatException {
        return null;
      }
    }
    return components;
  }

  static bool _isExecutableOrInstaller(String name, {String? mimeType}) {
    if (mimeType?.toLowerCase() == 'application/vnd.android.package-archive') {
      return true;
    }
    final lower = _decodedBasename(name).toLowerCase();
    return _executableExtensions.any(lower.endsWith);
  }

  static String _mimeType(String name, GeneratedMediaKind kind) {
    final lower = name.toLowerCase();
    if (kind == GeneratedMediaKind.image) {
      if (lower.endsWith('.png')) return 'image/png';
      if (lower.endsWith('.gif')) return 'image/gif';
      if (lower.endsWith('.webp')) return 'image/webp';
      if (lower.endsWith('.bmp')) return 'image/bmp';
      if (lower.endsWith('.tiff')) return 'image/tiff';
      return 'image/jpeg';
    }
    if (kind == GeneratedMediaKind.video) {
      if (lower.endsWith('.webm')) return 'video/webm';
      if (lower.endsWith('.mov')) return 'video/quicktime';
      if (lower.endsWith('.avi')) return 'video/x-msvideo';
      if (lower.endsWith('.mkv')) return 'video/x-matroska';
      if (lower.endsWith('.3gp')) return 'video/3gpp';
      return 'video/mp4';
    }
    if (kind == GeneratedMediaKind.audio) {
      if (lower.endsWith('.wav')) return 'audio/wav';
      if (lower.endsWith('.ogg') || lower.endsWith('.opus')) return 'audio/ogg';
      if (lower.endsWith('.m4a') || lower.endsWith('.m2a')) return 'audio/mp4';
      if (lower.endsWith('.flac')) return 'audio/flac';
      return 'audio/mpeg';
    }
    final dot = lower.lastIndexOf('.');
    final extension = dot < 0 ? '' : lower.substring(dot);
    if (!_knownFileExtensions.contains(extension)) {
      return 'application/octet-stream';
    }
    return switch (extension) {
      '.pdf' => 'application/pdf',
      '.txt' || '.md' || '.csv' || '.tsv' => 'text/plain',
      '.json' || '.geojson' => 'application/json',
      '.xml' => 'application/xml',
      '.yaml' || '.yml' => 'application/yaml',
      '.svg' => 'image/svg+xml',
      '.html' || '.htm' => 'text/html',
      '.zip' => 'application/zip',
      _ => 'application/octet-stream',
    };
  }

  static bool _isSafeServerPath(String source) {
    if (source.length > 2048 ||
        !source.startsWith('/') ||
        source.startsWith('//') ||
        source.contains('\\') ||
        source.contains(RegExp(r'[\x00-\x1f\x7f]')) ||
        source.contains('?') ||
        source.contains('#')) {
      return false;
    }
    for (final raw in source.split('/').skip(1)) {
      if (raw.isEmpty || raw == '.' || raw == '..') return false;
      String decoded;
      try {
        decoded = decodeMediaSegment(raw);
      } on FormatException {
        return false;
      }
      if (decoded.isEmpty ||
          decoded == '.' ||
          decoded == '..' ||
          decoded.contains('/') ||
          decoded.contains('\\') ||
          decoded.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
        return false;
      }
    }
    return !_isSensitivePath(source);
  }

  /// Text suitable for copy, read-aloud and notification previews: prose is
  /// preserved while server-local paths and signed media URLs stay private.
  static String stripDirectives(String content) => parseSegments(content)
      .whereType<GeneratedMediaTextSegment>()
      .map((segment) => segment.text)
      .join();

  /// Where the private copy of [reference] lives for [connectionId]: keyed
  /// by connection scope, server path, size and mtime.
  static File _cacheTarget(
    Directory root,
    String connectionId,
    GeneratedMediaReference reference,
  ) {
    final connectionHash = sha256.convert(utf8.encode(connectionId)).toString();
    final cacheIdentity = [
      reference.source,
      reference.sizeBytes?.toString() ?? '',
      reference.modifiedAt?.toUtc().microsecondsSinceEpoch.toString() ?? '',
    ].join('\u0000');
    final sourceHash = sha256.convert(utf8.encode(cacheIdentity)).toString();
    final suffix = _extensionFor(reference.displayName, reference.kind);
    return File(
      '${root.path}/generated_media/$connectionHash/$sourceHash$suffix',
    );
  }

  /// The verified private copy of [reference], synchronously and without any
  /// network: null when it is not cached yet or the cache root is unknown.
  /// A hit counts as a use for the LRU cleanup.
  static File? cachedFileSync(
    String connectionId,
    GeneratedMediaReference reference, {
    Directory? baseDir,
  }) {
    final root = baseDir ?? _cacheRoot;
    if (root == null) return null;
    final target = _cacheTarget(root, connectionId, reference);
    RandomAccessFile? handle;
    try {
      if (!target.existsSync()) return null;
      final length = target.lengthSync();
      if (length <= 0 || length > _maxBytes(reference.kind)) return null;
      handle = target.openSync();
      if (!validateBytes(handle.readSync(32), reference.kind)) return null;
      try {
        target.setLastModifiedSync(DateTime.now());
      } catch (_) {}
      return target;
    } catch (_) {
      return null;
    } finally {
      try {
        handle?.closeSync();
      } catch (_) {}
    }
  }

  /// Identity of a reference's ready copy within a cache scope; shared by
  /// the row memo and the prefetcher so both name the same file.
  static String readyKey(String scope, GeneratedMediaReference reference) => [
    scope,
    reference.source,
    reference.kind.name,
    reference.sizeBytes?.toString() ?? '',
    reference.modifiedAt?.toUtc().microsecondsSinceEpoch.toString() ?? '',
  ].join('\u0000');

  static Future<File> ensureDownloaded(
    String connectionId,
    GeneratedMediaReference reference, {
    Future<Uint8List> Function(String path)? fetchServerPath,
    Future<void> Function(String path, File destination)? fetchServerPathToFile,
    GeneratedMediaStreamingFetcher? fetchServerPathToFileWithProgress,
    Future<Uint8List> Function(String source)? fetchRoomAttachment,
    GeneratedMediaProgress? onProgress,
    bool Function()? isCancelled,
    Directory? baseDir,
    bool followCrossOriginRedirects = false,
    Duration? deadline,
  }) {
    if (reference.sourceKind == GeneratedMediaSourceKind.serverPath &&
        fetchServerPath == null &&
        fetchServerPathToFile == null &&
        fetchServerPathToFileWithProgress == null) {
      throw ArgumentError('A server-path fetcher is required');
    }
    if (reference.sourceKind == GeneratedMediaSourceKind.roomAttachment &&
        fetchRoomAttachment == null) {
      throw ArgumentError('A room attachment fetcher is required');
    }
    final key =
        '${baseDir?.path ?? 'app'}\u0000$connectionId\u0000${reference.source}';
    final existing = _inFlight[key];
    if (existing != null) return existing;
    final future = _ensureDownloaded(
      connectionId,
      reference,
      fetchServerPath: fetchServerPath,
      fetchServerPathToFile: fetchServerPathToFile,
      fetchServerPathToFileWithProgress: fetchServerPathToFileWithProgress,
      fetchRoomAttachment: fetchRoomAttachment,
      onProgress: onProgress,
      isCancelled: isCancelled,
      baseDir: baseDir,
      followCrossOriginRedirects: followCrossOriginRedirects,
      deadline: deadline,
    );
    _inFlight[key] = future;
    unawaited(
      future.then<void>(
        (_) {
          _inFlight.remove(key);
        },
        onError: (Object _, StackTrace _) {
          _inFlight.remove(key);
        },
      ),
    );
    return future;
  }

  static Future<File> _ensureDownloaded(
    String connectionId,
    GeneratedMediaReference reference, {
    Future<Uint8List> Function(String path)? fetchServerPath,
    Future<void> Function(String path, File destination)? fetchServerPathToFile,
    GeneratedMediaStreamingFetcher? fetchServerPathToFileWithProgress,
    Future<Uint8List> Function(String source)? fetchRoomAttachment,
    GeneratedMediaProgress? onProgress,
    bool Function()? isCancelled,
    Directory? baseDir,
    bool followCrossOriginRedirects = false,
    Duration? deadline,
  }) async {
    if (isCancelled?.call() ?? false) {
      throw const GeneratedMediaDownloadCancelled();
    }
    final root =
        baseDir ?? (_cacheRoot = await getApplicationSupportDirectory());
    final target = _cacheTarget(root, connectionId, reference);
    final directory = target.parent;
    await directory.create(recursive: true);

    if (await target.exists()) {
      try {
        final length = await target.length();
        if (length > 0 && length <= _maxBytes(reference.kind)) {
          final probe = await _readPrefix(target, 32);
          if (validateBytes(probe, reference.kind)) {
            if (isCancelled?.call() ?? false) {
              throw const GeneratedMediaDownloadCancelled();
            }
            onProgress?.call(length, length);
            await target.setLastModified(DateTime.now());
            return target;
          }
        }
      } catch (_) {
        // A concurrent prune may have removed the cache entry. Re-download.
      }
      if (await target.exists()) {
        await target.delete().catchError((_) => target);
      }
    }

    final temporary = File(
      '${target.path}.tmp-${DateTime.now().microsecondsSinceEpoch}',
    );
    try {
      if (reference.sourceKind == GeneratedMediaSourceKind.serverPath &&
          fetchServerPathToFileWithProgress != null) {
        await fetchServerPathToFileWithProgress(
          reference.source,
          temporary,
          onProgress ?? (_, _) {},
          isCancelled ?? () => false,
        );
      } else if (reference.sourceKind == GeneratedMediaSourceKind.serverPath &&
          fetchServerPathToFile != null) {
        await fetchServerPathToFile(reference.source, temporary);
      } else if (reference.sourceKind == GeneratedMediaSourceKind.serverPath) {
        final bytes = await fetchServerPath!(reference.source);
        if (bytes.isEmpty) {
          throw const FormatException(generatedMediaEmptyMessage);
        }
        if (bytes.length > _maxBytes(reference.kind)) {
          throw const FormatException('generated media exceeds its size limit');
        }
        if (isCancelled?.call() ?? false) {
          throw const GeneratedMediaDownloadCancelled();
        }
        await temporary.writeAsBytes(bytes, flush: true);
        onProgress?.call(bytes.length, bytes.length);
      } else if (reference.sourceKind ==
          GeneratedMediaSourceKind.roomAttachment) {
        // The whole file arrives in one answer: it must be exactly the size
        // its manifest states, within the room store's per-file cap
        // (`gateway/hosted_room_attachments.py` `MAX_ATTACHMENT_BYTES`).
        final bytes = await fetchRoomAttachment!(reference.source);
        if (bytes.length != reference.sizeBytes ||
            bytes.length > HostedGroupAttachment.maxBytes) {
          throw const FormatException(
            'room attachment does not match its manifest',
          );
        }
        if (isCancelled?.call() ?? false) {
          throw const GeneratedMediaDownloadCancelled();
        }
        await temporary.writeAsBytes(bytes, flush: true);
        onProgress?.call(bytes.length, bytes.length);
      } else {
        await _downloadHttpsToFile(
          reference.source,
          reference.kind,
          temporary,
          onProgress: onProgress,
          isCancelled: isCancelled,
          followCrossOriginRedirects: followCrossOriginRedirects,
          deadline: deadline,
        );
      }

      if (isCancelled?.call() ?? false) {
        throw const GeneratedMediaDownloadCancelled();
      }
      final length = await temporary.length();
      if (length <= 0) {
        throw const FormatException(generatedMediaEmptyMessage);
      }
      if (length > _maxBytes(reference.kind)) {
        throw const FormatException('generated media exceeds its size limit');
      }
      final probe = await _readPrefix(temporary, 32);
      if (!validateBytes(probe, reference.kind)) {
        throw const FormatException('generated media signature is invalid');
      }
      await temporary.rename(target.path);
    } finally {
      if (await temporary.exists()) {
        await temporary.delete().catchError((_) => temporary);
      }
    }
    await _pruneCache(Directory('${root.path}/generated_media'));
    return target;
  }

  static int _maxBytes(GeneratedMediaKind kind) => switch (kind) {
    GeneratedMediaKind.image => maxImageBytes,
    GeneratedMediaKind.video => maxVideoBytes,
    GeneratedMediaKind.audio || GeneratedMediaKind.file => maxFileBytes,
  };

  static String _extensionFor(String name, GeneratedMediaKind kind) {
    final dot = name.lastIndexOf('.');
    if (dot >= 0) {
      final extension = name.substring(dot).toLowerCase();
      final allowed = switch (kind) {
        GeneratedMediaKind.image => _imageExtensions,
        GeneratedMediaKind.video => _videoExtensions,
        GeneratedMediaKind.audio => _audioExtensions,
        GeneratedMediaKind.file => _knownFileExtensions,
      };
      if (allowed.contains(extension) ||
          (kind == GeneratedMediaKind.file &&
              RegExp(r'^\.[a-z0-9]{1,16}$').hasMatch(extension))) {
        return extension;
      }
    }
    return switch (kind) {
      GeneratedMediaKind.image => '.img',
      GeneratedMediaKind.video => '.video',
      GeneratedMediaKind.audio => '.audio',
      GeneratedMediaKind.file => '.file',
    };
  }

  static Future<Uint8List> _readPrefix(File file, int count) async {
    final handle = await file.open();
    try {
      return Uint8List.fromList(await handle.read(count));
    } finally {
      await handle.close();
    }
  }

  static bool validateBytes(Uint8List bytes, GeneratedMediaKind kind) {
    if (kind == GeneratedMediaKind.image) {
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
      if (bytes.length >= 3 &&
          bytes[0] == 0xff &&
          bytes[1] == 0xd8 &&
          bytes[2] == 0xff) {
        return true;
      }
      if (bytes.length >= 6) {
        final signature = String.fromCharCodes(bytes.sublist(0, 6));
        if (signature == 'GIF87a' || signature == 'GIF89a') return true;
      }
      if (bytes.length >= 12 &&
          String.fromCharCodes(bytes.sublist(0, 4)) == 'RIFF' &&
          String.fromCharCodes(bytes.sublist(8, 12)) == 'WEBP') {
        return true;
      }
      if (bytes.length >= 4) {
        final signature = bytes.sublist(0, 4);
        if ((signature[0] == 0x49 &&
                signature[1] == 0x49 &&
                signature[2] == 0x2a &&
                signature[3] == 0x00) ||
            (signature[0] == 0x4d &&
                signature[1] == 0x4d &&
                signature[2] == 0x00 &&
                signature[3] == 0x2a)) {
          return true;
        }
      }
      return bytes.length >= 2 && bytes[0] == 0x42 && bytes[1] == 0x4d;
    }

    if (kind == GeneratedMediaKind.file) return bytes.isNotEmpty;
    if (kind == GeneratedMediaKind.audio) {
      if (bytes.length >= 3 &&
          String.fromCharCodes(bytes.sublist(0, 3)) == 'ID3') {
        return true;
      }
      if (bytes.length >= 2 && bytes[0] == 0xff && (bytes[1] & 0xe0) == 0xe0) {
        return true;
      }
      if (bytes.length >= 4) {
        final signature = String.fromCharCodes(bytes.sublist(0, 4));
        if (signature == 'OggS' || signature == 'fLaC') return true;
      }
      if (bytes.length >= 12 &&
          String.fromCharCodes(bytes.sublist(0, 4)) == 'RIFF' &&
          String.fromCharCodes(bytes.sublist(8, 12)) == 'WAVE') {
        return true;
      }
      return bytes.length >= 12 &&
          String.fromCharCodes(bytes.sublist(4, 8)) == 'ftyp';
    }

    if (bytes.length >= 12 &&
        String.fromCharCodes(bytes.sublist(4, 8)) == 'ftyp') {
      return true;
    }
    if (bytes.length >= 4 &&
        bytes[0] == 0x1a &&
        bytes[1] == 0x45 &&
        bytes[2] == 0xdf &&
        bytes[3] == 0xa3) {
      return true;
    }
    return bytes.length >= 12 &&
        String.fromCharCodes(bytes.sublist(0, 4)) == 'RIFF' &&
        String.fromCharCodes(bytes.sublist(8, 12)) == 'AVI ';
  }

  /// [followCrossOriginRedirects] lets an `https` redirect move to another
  /// `https` host, as a browser image does (a GitHub file answers from
  /// `raw.githubusercontent.com`). Only «Artefactos» asks for it; the bytes
  /// are still capped and must look like [kind]. [deadline] bounds the
  /// whole download: past it the connection is closed and a
  /// [TimeoutException] is thrown, so a host that trickles bytes cannot hold
  /// it forever.
  static Future<void> _downloadHttpsToFile(
    String source,
    GeneratedMediaKind kind,
    File target, {
    GeneratedMediaProgress? onProgress,
    bool Function()? isCancelled,
    bool followCrossOriginRedirects = false,
    Duration? deadline,
  }) async {
    var uri = Uri.parse(source);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    var expired = false;
    final timer = deadline == null
        ? null
        : Timer(deadline, () {
            expired = true;
            client.close(force: true);
          });
    try {
      for (var redirect = 0; redirect <= _maxRedirects; redirect++) {
        if (isCancelled?.call() ?? false) {
          throw const GeneratedMediaDownloadCancelled();
        }
        if (uri.scheme != 'https' ||
            uri.host.isEmpty ||
            uri.userInfo.isNotEmpty) {
          throw const FormatException(
            'only credential-free HTTPS media is supported',
          );
        }
        final request = await client
            .getUrl(uri)
            .timeout(const Duration(seconds: 20));
        request.followRedirects = false;
        final response = await request.close().timeout(
          const Duration(seconds: 30),
        );
        if (response.isRedirect) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          await _cancelHttpResponse(response);
          if (location == null || redirect == _maxRedirects) {
            throw const HttpException('invalid media redirect');
          }
          final next = uri.resolve(location);
          if (next.scheme != 'https' ||
              (!followCrossOriginRedirects && next.origin != uri.origin)) {
            throw const HttpException('cross-origin media redirect rejected');
          }
          uri = next;
          continue;
        }
        if (response.statusCode < 200 || response.statusCode >= 300) {
          await _cancelHttpResponse(response);
          throw HttpException('media download failed (${response.statusCode})');
        }
        final maxBytes = _maxBytes(kind);
        final declared = response.contentLength;
        final total = declared >= 0 ? declared : null;
        if (declared > maxBytes) {
          await _cancelHttpResponse(response);
          throw const HttpException('generated media is too large');
        }

        final sink = target.openWrite(mode: FileMode.writeOnly);
        var received = 0;
        try {
          await for (final chunk in response.timeout(
            const Duration(minutes: 2),
          )) {
            if (isCancelled?.call() ?? false) {
              throw const GeneratedMediaDownloadCancelled();
            }
            received += chunk.length;
            if (received > maxBytes) {
              throw const HttpException('generated media is too large');
            }
            sink.add(chunk);
            onProgress?.call(received, total);
            if (isCancelled?.call() ?? false) {
              throw const GeneratedMediaDownloadCancelled();
            }
          }
          await sink.flush();
        } finally {
          await sink.close();
        }
        // Closed by the deadline: a body without a length just ends, and
        // must not be kept as if it were whole.
        if (expired) {
          throw TimeoutException('media download took too long', deadline);
        }
        if (received <= 0) {
          throw const HttpException('generated media is empty');
        }
        if (total != null && received != total) {
          throw const HttpException('generated media download was incomplete');
        }
        return;
      }
      throw const HttpException('too many media redirects');
    } catch (_) {
      if (expired) {
        throw TimeoutException('media download took too long', deadline);
      }
      rethrow;
    } finally {
      timer?.cancel();
      client.close(force: true);
    }
  }

  static Future<void> _cancelHttpResponse(HttpClientResponse response) async {
    final subscription = response.listen((_) {});
    await subscription.cancel();
  }

  static Future<void> _pruneCache(Directory root) async {
    if (!await root.exists()) return;
    final files = <File>[];
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is File && !entity.path.contains('.tmp-')) files.add(entity);
    }
    var total = 0;
    final entries = <({File file, int bytes, DateTime modified})>[];
    for (final file in files) {
      try {
        final stat = await file.stat();
        total += stat.size;
        entries.add((file: file, bytes: stat.size, modified: stat.modified));
      } catch (_) {
        // A concurrent cleanup may already have removed it.
      }
    }
    final cap = _cacheCap;
    if (total <= cap) return;
    entries.sort((a, b) => a.modified.compareTo(b.modified));
    for (final entry in entries) {
      if (total <= cap) break;
      try {
        await entry.file.delete();
        total -= entry.bytes;
      } catch (_) {
        // Best effort cache maintenance.
      }
    }
  }
}
