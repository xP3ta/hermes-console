import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import 'package:flutter/material.dart';
import 'package:hermes_android/core/design/hicons.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../artifact_viewer/artifact_html_policy.dart';
import '../../artifact_viewer/web_preview.dart';
import '../chat_markdown_body.dart';

/// What the chat shows straight away for a document: the drawn diagram, the
/// rendered page, the model, the formatted note, as a still picture. Each one
/// opens live and full screen on a tap. All of them are drawn on the device, without the network.

/// Largest HTML, SVG or diagram source previewed inside the chat.
const int kInlineDocumentMaxBytes = 2 * 1024 * 1024;

/// A ```mermaid fence drawn in place; [fallback] (the code block) is shown
/// where the diagram cannot be made.
class MermaidFencePreview extends StatelessWidget {
  const MermaidFencePreview({
    super.key,
    required this.source,
    required this.fallback,
  });

  final String source;
  final Widget fallback;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final label = Strings.of(context).vwDiagramLabel;
    Future<String> document() => buildMermaidDocument(
      source,
      dark: dark,
      background: colors.surfaceVariant,
      ink: colors.textPrimary,
    );
    return InlineWebPreview(
      key: ValueKey('mermaid-$dark-${source.hashCode}'),
      document: document,
      label: label,
      icon: HIcons.account_tree_outlined,
      aspectRatio: 16 / 9,
      fitContent: true,
      snapshotKey: 'mermaid:$dark:${sha256.convert(utf8.encode(source))}',
      readyScript: kMermaidReadyScript,
      fallback: fallback,
      onOpen: () => Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => WebDocumentScreen(
            title: label,
            document: document,
            readyScript: kMermaidReadyScript,
          ),
        ),
      ),
    );
  }
}

/// The live preview of a document file the app already holds: an SVG, a
/// Mermaid source or a 3D model. Not an HTML page: its JavaScript runs only
/// after the user asks (`HtmlPreviewFrame`, «Run preview»).
class DocumentFilePreview extends StatefulWidget {
  const DocumentFilePreview.svg({
    super.key,
    required this.file,
    required this.onOpen,
    this.name,
  }) : _kind = _Kind.svg;

  const DocumentFilePreview.mermaid({
    super.key,
    required this.file,
    required this.onOpen,
    this.name,
  }) : _kind = _Kind.mermaid;

  const DocumentFilePreview.model({
    super.key,
    required this.file,
    required this.onOpen,
    this.name,
  }) : _kind = _Kind.model;

  final File file;

  /// The file's own name when the stored copy carries another.
  final String? name;
  final VoidCallback onOpen;
  final _Kind _kind;

  @override
  State<DocumentFilePreview> createState() => _DocumentFilePreviewState();
}

class _DocumentFilePreviewState extends State<DocumentFilePreview> {
  bool? _modelAutoLoad;
  int _sizeGeneration = 0;

  /// Stamp (path, size, mtime) of the bytes on disk, read off the UI thread.
  /// Until it arrives the path memo is trusted; once it differs from the
  /// memo, the memo is stale (the file was rewritten in place).
  String? _observedStamp;
  int _stampGeneration = 0;
  int _rewrites = 0;

  @override
  void initState() {
    super.initState();
    _resolveModelSizeIfNeeded();
    _observeStamp();
  }

  void _observeStamp() {
    final file = widget.file;
    final gen = ++_stampGeneration;
    unawaited(() async {
      final info = await _FileDigests.statAsync(file);
      if (!mounted || gen != _stampGeneration || info == null) return;
      final stale = _FileDigests.isStale(file.path, info.stamp);
      final sizeChanged = _FileDigests.knownSize(file.path) != info.size;
      _FileDigests.rememberSize(file.path, info.size);
      if (!stale && !sizeChanged && _observedStamp == info.stamp) return;
      setState(() {
        _observedStamp = info.stamp;
        if (stale) _rewrites++;
        if (widget._kind == _Kind.model) {
          _modelAutoLoad = info.size <= kModelInlineMaxBytes;
        }
      });
    }());
  }

  @override
  void didUpdateWidget(DocumentFilePreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.file.path != widget.file.path ||
        oldWidget._kind != widget._kind) {
      _observedStamp = null;
      _resolveModelSizeIfNeeded();
      _observeStamp();
    }
  }

  void _resolveModelSizeIfNeeded() {
    // Every path through here supersedes a length() still in flight.
    final gen = ++_sizeGeneration;
    if (widget._kind != _Kind.model) {
      _modelAutoLoad = null;
      return;
    }
    final path = widget.file.path;
    final cachedSize = _FileDigests.knownSize(path);
    if (cachedSize != null) {
      _modelAutoLoad = cachedSize <= kModelInlineMaxBytes;
      return;
    }
    _modelAutoLoad = null;
    unawaited(() async {
      var auto = true;
      try {
        final length = await widget.file.length();
        _FileDigests.rememberSize(path, length);
        auto = length <= kModelInlineMaxBytes;
      } catch (_) {
        // Unreadable: the preview reports it when it loads.
      }
      if (!mounted || gen != _sizeGeneration) return;
      setState(() => _modelAutoLoad = auto);
    }());
  }

  @override
  Widget build(BuildContext context) {
    final file = widget.file;
    final name = widget.name;
    final onOpen = widget.onOpen;
    final kindEnum = widget._kind;
    final colors = Theme.of(context).hermes;
    final strings = Strings.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final Future<String> Function() document;
    final String label;
    final IconData icon;
    var aspect = 4 / 3;
    var fit = false;
    String? ready;
    String? capture;
    final auto = kindEnum == _Kind.model ? (_modelAutoLoad ?? false) : true;
    var deadline = kWebPageDeadline;
    // The picture belongs to these very bytes, wherever the copy is stored.
    final path = file.path;
    final kind = kindEnum.name;
    Future<String?> pictureKey() async {
      try {
        final info = await _FileDigests.statAsync(file);
        final digest = await compute(_fileDigest, path);
        if (info != null) {
          _FileDigests.remember(path, info.stamp, digest, size: info.size);
        }
        return 'file:$kind:$dark:$digest';
      } catch (_) {
        return null;
      }
    }

    String? knownPictureKey() {
      final digest = _FileDigests.recallByPath(path, _observedStamp);
      return digest == null ? null : 'file:$kind:$dark:$digest';
    }
    // Read as the full viewer reads it: a stray byte that is not UTF-8 does
    // not keep the page from being drawn.
    Future<String> text() async =>
        utf8.decode(await file.readAsBytes(), allowMalformed: true);
    switch (kindEnum) {
      case _Kind.svg:
        document = () async => buildGuardedSvgHtml(await text());
        label = strings.embedSvgLabel;
        icon = HIcons.image_outlined;
        aspect = 16 / 10;
      case _Kind.mermaid:
        document = () async => buildMermaidDocument(
          await text(),
          dark: dark,
          background: colors.surfaceVariant,
          ink: colors.textPrimary,
        );
        label = strings.vwDiagramLabel;
        icon = HIcons.account_tree_outlined;
        aspect = 16 / 9;
        fit = true;
        ready = kMermaidReadyScript;
      case _Kind.model:
        document = () async => buildModelDocument(
          await file.readAsBytes(),
          mimeType: modelMimeFor(name ?? file.path) ?? 'model/gltf-binary',
          background: colors.surfaceVariant,
        );
        label = strings.vwModelLabel;
        icon = HIcons.view_in_ar_outlined;
        aspect = 1.2;
        ready = kModelReadyScript;
        capture = kModelCaptureScript;
        deadline = kModelPageDeadline;
    }
    if (kindEnum == _Kind.model && _modelAutoLoad == null) {
      return AspectRatio(
        aspectRatio: aspect,
        child: const SizedBox.shrink(),
      );
    }
    return InlineWebPreview(
      // A rewrite in place makes a new preview: it resolves the new bytes.
      key: ValueKey('document-preview-${file.path}-$dark-$_rewrites'),
      document: document,
      label: label,
      icon: icon,
      aspectRatio: aspect,
      fitContent: fit,
      resolveSnapshotKey: pictureKey,
      knownSnapshotKey: knownPictureKey,
      autoLoad: auto,
      readyScript: ready,
      captureScript: capture,
      deadline: deadline,
      model: kindEnum == _Kind.model,
      onOpen: onOpen,
    );
  }
}

enum _Kind { svg, mermaid, model }

/// Digests of files already read in this run, by path, size and time of
/// change: reading a file to name its picture takes another isolate, so a
/// preview built again (the chat opened a second time) would otherwise show
/// a placeholder first although its picture is in memory. Lookups during
/// `build()` stay strictly in-memory with zero synchronous disk I/O (PERF-06).
final class _FileDigests {
  static const int _max = 64;
  static final Map<String, String> _byStamp = {};
  static final Map<String, ({String stamp, String digest})> _byPath = {};
  static final Map<String, int> _sizeByPath = {};

  static Future<({String stamp, int size})?> statAsync(File file) async {
    try {
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) return null;
      return (
        stamp:
            '${file.path}\u0000${stat.size}\u0000'
            '${stat.modified.microsecondsSinceEpoch}',
        size: stat.size,
      );
    } catch (_) {
      return null;
    }
  }

  static void remember(
    String path,
    String stamp,
    String digest, {
    int? size,
  }) {
    _byStamp.remove(stamp);
    _byStamp[stamp] = digest;
    while (_byStamp.length > _max) {
      _byStamp.remove(_byStamp.keys.first);
    }
    _byPath.remove(path);
    _byPath[path] = (stamp: stamp, digest: digest);
    while (_byPath.length > _max) {
      _byPath.remove(_byPath.keys.first);
    }
    if (size != null) rememberSize(path, size);
  }

  static void rememberSize(String path, int size) {
    _sizeByPath.remove(path);
    _sizeByPath[path] = size;
    while (_sizeByPath.length > _max) {
      _sizeByPath.remove(_sizeByPath.keys.first);
    }
  }

  static int? knownSize(String path) => _sizeByPath[path];

  /// The digest remembered for [path], unless [observedStamp] (when known)
  /// shows the file changed since: then those bytes are gone.
  static String? recallByPath(String path, [String? observedStamp]) {
    final entry = _byPath[path];
    if (entry == null) return null;
    if (observedStamp != null && observedStamp != entry.stamp) return null;
    return entry.digest;
  }

  static bool isStale(String path, String stamp) {
    final entry = _byPath[path];
    return entry != null && entry.stamp != stamp;
  }
}

/// SHA-256 of the file at [path]. Top level: it runs in another isolate.
String _fileDigest(String path) =>
    sha256.convert(File(path).readAsBytesSync()).toString();

/// The head of a Markdown file as it reads, cut to a few lines' height with
/// a fade; a tap opens the whole note.
class MarkdownFilePreview extends StatelessWidget {
  const MarkdownFilePreview({
    super.key,
    required this.text,
    required this.onOpen,
  });

  final String text;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 300),
        child: Material(
          key: const ValueKey('markdown-file-preview'),
          color: colors.surfaceVariant,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: colors.divider),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onOpen,
            child: ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (rect) => const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.black, Colors.black, Colors.transparent],
                stops: [0, 0.82, 1],
              ).createShader(rect),
              child: SingleChildScrollView(
                physics: const NeverScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
                child: IgnorePointer(
                  child: ChatMarkdownBody(data: text, selectable: false),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
