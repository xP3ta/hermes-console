import 'package:hermes_android/core/design/hicons.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:highlight/highlight.dart' show highlight, Node;
import 'package:share_plus/share_plus.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../../l10n/app_localizations.dart';
import '../../services/artifact_viewer_kind.dart';
import '../../design/modal.dart';
import '../../theme/app_theme.dart';
import '../../theme/code_syntax_palette.dart';
import '../../browser/webview_render_guard.dart';
import '../chat/chat_markdown_body.dart';
import '../hermes_app_bar.dart';
import '../hermes_premium_ui.dart' show showHermesConfirmDialog;
import 'artifact_html_policy.dart';
import 'code_view_prefs.dart';
import 'pdf_document_view.dart';
import 'web_preview.dart';
import '../console_loader.dart';
import '../../feedback/feedback_policy.dart';

/// Bytes rendered before the viewer asks the user to "Mostrar todo".
const int artifactViewerInitialRenderBytes = 1024 * 1024;

/// Markdown is laid out eagerly by flutter_markdown, so its cap is lower.
const int artifactViewerMarkdownRenderBytes = 256 * 1024;

/// Syntax colouring runs synchronously; above this the text stays mono.
const int artifactViewerHighlightBytes = 256 * 1024;

const int _maxSearchMatches = 5000;

/// Opens [ArtifactViewerScreen] full screen for a file the app already holds
/// in private storage.
Future<void> openArtifactViewer(
  BuildContext context, {
  required String name,
  required String mimeType,
  required File file,
  int? sizeBytes,
  VoidCallback? onOpenExternal,
  VoidCallback? onShare,
  VoidCallback? onSave,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) => ArtifactViewerScreen(
      name: name,
      mimeType: mimeType,
      loadBytes: file.readAsBytes,
      file: file,
      sizeBytes: sizeBytes,
      onOpenExternal: onOpenExternal,
      onShare: onShare,
      onSave: onSave,
    ),
  ),
);

/// In-app, full-screen viewer for artifacts delivered in the chat.
///
/// HTML/SVG render in a locked-down system WebView (inline scripts run, as in
/// Desktop's sandboxed iframe, but there is no navigation, no network, file
/// or bridge access, and links tapped by the user open in the default
/// browser). Markdown, code and plain text render natively;
/// images zoom/pan; PDF and unknown types show their metadata with
/// "Abrir con…"/"Compartir".
class ArtifactViewerScreen extends StatefulWidget {
  const ArtifactViewerScreen({
    super.key,
    required this.name,
    required this.mimeType,
    required this.loadBytes,
    this.file,
    this.sizeBytes,
    this.onOpenExternal,
    this.onShare,
    this.onSave,
    this.onEdit,
    this.launchExternalLink,
    this.confirmExternalLink,
    this.webViewSettingsFor = defaultArtifactWebViewSettings,
    this.platformHardening = defaultArtifactPlatformHardening,
    this.rendererWatch,
    this.highlightLanguage,
    this.sourcePath,
    this.initialLine,
    this.endLine,
    this.allowActiveContent = true,
    this.allowShare = true,
    this.notice,
    this.onOpenFolder,
  });

  final String name;
  final String mimeType;
  final Future<Uint8List> Function() loadBytes;

  /// Private copy backing the bytes; needed only for the image viewer.
  final File? file;
  final int? sizeBytes;
  final VoidCallback? onOpenExternal;
  final VoidCallback? onShare;
  final VoidCallback? onSave;

  /// Shown as an "Editar" action when the caller can write the file back.
  final VoidCallback? onEdit;

  /// External opener for links tapped inside an HTML document (after the
  /// user confirmed it) or an SVG. Defaults to
  /// `launchUrl(..., mode: LaunchMode.externalApplication)`.
  final Future<bool> Function(Uri uri)? launchExternalLink;

  /// Replaces the «¿Abrir este enlace?» question before a tapped link of an
  /// HTML page leaves the app (tests); true opens it.
  final Future<bool> Function(BuildContext context, Uri uri)?
  confirmExternalLink;
  final ArtifactWebViewSettingsFactory webViewSettingsFor;

  /// Silences an HTML page's dialogs.
  final ArtifactPlatformHardening platformHardening;

  /// Watches an HTML page's renderer; [WebViewRenderGuard.instance] when
  /// null.
  final WebViewRendererWatch? rendererWatch;

  /// `highlight` language for text whose name carries no extension (a chat
  /// code block); null derives it from [name]/[mimeType].
  final String? highlightLanguage;

  /// Where the file lives (a file opened from a chat reply): adds «Copiar
  /// ruta» to the menu.
  final String? sourcePath;

  /// A 1-based line (and the end of a range) to show highlighted and scrolled
  /// into view; the document opens as text, not rendered.
  final int? initialLine;
  final int? endLine;

  /// False for a file the user did not make themselves: HTML and SVG are
  /// shown as text and nothing is rendered or run.
  final bool allowActiveContent;

  /// False for a document that may hold secrets: no «Compartir» of its text.
  final bool allowShare;

  /// A line above the document (the server cut the file).
  final String? notice;

  /// «Abrir carpeta»: shows the file's folder in the explorer.
  final VoidCallback? onOpenFolder;

  @override
  State<ArtifactViewerScreen> createState() => _ArtifactViewerScreenState();
}

class _ArtifactViewerScreenState extends State<ArtifactViewerScreen> {
  final GlobalKey _menuAnchor = GlobalKey();

  Future<void> _openMenu(Strings strings) async {
    final action = await showHermesMenu<String>(
      context: context,
      anchorKey: _menuAnchor,
      surfaceKey: const ValueKey('artifact-viewer-menu-surface'),
      actions: [
        if (_showsTextView && !_compact) ...[
          HermesAction(
            value: 'font-up',
            icon: HIcons.text_increase_rounded,
            label: strings.mc1215FontLarger,
          ),
          HermesAction(
            value: 'font-down',
            icon: HIcons.text_decrease_rounded,
            label: strings.mc1215FontSmaller,
          ),
        ],
        if (_isTextual)
          HermesAction(
            value: 'copy',
            icon: HIcons.copy_rounded,
            label: strings.commonCopy,
          ),
        if (widget.sourcePath != null)
          HermesAction(
            value: 'copy-path',
            icon: HIcons.link_rounded,
            label: strings.fcoCopyPath,
          ),
        if (widget.onOpenFolder != null)
          HermesAction(
            value: 'open-folder',
            icon: HIcons.folder_open_rounded,
            label: strings.fcoOpenFolder,
          ),
        if (widget.onShare != null)
          HermesAction(
            value: 'share',
            icon: HIcons.share_outlined,
            label: strings.commonShare,
          ),
        if (widget.onOpenExternal != null)
          HermesAction(
            value: 'open',
            icon: HIcons.open_in_new_rounded,
            label: strings.vw1215OpenOutside,
          ),
        if (widget.onSave != null)
          HermesAction(
            value: 'save',
            icon: HIcons.save_alt_rounded,
            label: strings.commonSave,
          ),
      ],
    );
    if (!mounted) return;
    switch (action) {
      case 'font-up':
        unawaited(CodeViewPrefs.shared.stepFont(1));
      case 'font-down':
        unawaited(CodeViewPrefs.shared.stepFont(-1));
      case 'copy':
        unawaited(_copy());
      case 'copy-path':
        unawaited(_copyPath());
      case 'open-folder':
        widget.onOpenFolder?.call();
      case 'share':
        widget.onShare?.call();
      case 'open':
        widget.onOpenExternal?.call();
      case 'save':
        widget.onSave?.call();
    }
  }

  late final ArtifactViewerKind _kind = artifactViewerKindFor(
    name: widget.name,
    mimeType: widget.mimeType,
  );
  late final Future<Uint8List> _bytes = widget.loadBytes();
  final GlobalKey<_TextArtifactViewState> _textKey = GlobalKey();
  late bool _showSource = widget.initialLine != null;
  String? _decoded;

  /// HTML and SVG that must not be rendered: they are read as text.
  bool get _blockActive =>
      !widget.allowActiveContent &&
      (_kind == ArtifactViewerKind.html || _kind == ArtifactViewerKind.svg);

  bool get _isTextual => switch (_kind) {
    ArtifactViewerKind.html ||
    ArtifactViewerKind.svg ||
    ArtifactViewerKind.markdown ||
    ArtifactViewerKind.mermaid ||
    ArtifactViewerKind.text => true,
    _ => false,
  };

  bool get _showsTextView =>
      _kind == ArtifactViewerKind.text ||
      (_isTextual && (_showSource || _blockActive));

  String _decode(Uint8List bytes) =>
      _decoded ??= utf8.decode(bytes, allowMalformed: true);

  /// The fallback's sentence: it offers another app or a share only when
  /// the caller gave those actions.
  String _unsupported(Strings strings) =>
      widget.onOpenExternal == null &&
          widget.onShare == null &&
          widget.onSave == null
      ? strings.vwUnsupportedHere
      : strings.vw1215Unsupported;

  /// Phones get the thumb-reachable bottom bar instead of app-bar actions.
  bool get _compact =>
      MediaQuery.sizeOf(context).width < CodeViewPrefs.phoneMaxWidth;

  /// The caller's share (the file itself) or, for text the app only holds
  /// in memory (a chat code block), the text through the system sheet.
  Future<void> _share() async {
    final share = widget.onShare;
    if (share != null) return share();
    final text = _decode(await _bytes);
    try {
      await Share.share(text, subject: widget.name);
    } catch (_) {
      // No share target: copying stays available.
    }
  }

  Future<void> _copyPath() async {
    final path = widget.sourcePath;
    if (path == null) return;
    await Clipboard.setData(ClipboardData(text: path));
    if (!mounted) return;
    AppFeedback.of(
      context,
    ).notify(FeedbackKind.routine, Strings.of(context).chcPathCopied);
  }

  Future<void> _copy() async {
    final bytes = await _bytes;
    await Clipboard.setData(ClipboardData(text: _decode(bytes)));
    if (!mounted) return;
    AppFeedback.of(
      context,
    ).notify(FeedbackKind.routine, Strings.of(context).chaCopied);
  }

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context);
    return Scaffold(
      appBar: HermesAppBar(
        // No glass (Q9-CRISTAL): nothing scrolls under it.
        glass: false,
        // Search, source, edit and this viewer's own menu: all four stay.
        maxPillActions: 4,
        title: Text(widget.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (_showsTextView && !_compact) ...[
            IconButton(
              key: const ValueKey('artifact-viewer-search'),
              tooltip: strings.vw1215Search,
              icon: const Icon(HIcons.search_rounded),
              onPressed: () => _textKey.currentState?.openSearch(),
            ),
            const CodeWrapButton(),
          ],
          if (_isTextual && _kind != ArtifactViewerKind.text && !_blockActive)
            IconButton(
              key: const ValueKey('artifact-viewer-source-toggle'),
              tooltip: _showSource
                  ? strings.vw1215ViewRendered
                  : strings.vw1215ViewSource,
              icon: Icon(
                _showSource ? HIcons.preview_outlined : HIcons.code_rounded,
              ),
              onPressed: () => setState(() => _showSource = !_showSource),
            ),
          if (widget.onEdit != null)
            IconButton(
              key: const ValueKey('artifact-viewer-edit'),
              tooltip: strings.pw1215Edit,
              icon: const Icon(HIcons.edit_outlined),
              onPressed: widget.onEdit,
            ),
          IconButton(
            key: const ValueKey('artifact-viewer-menu'),
            // Anchor for the menu surface.
            icon: KeyedSubtree(
              key: _menuAnchor,
              child: const Icon(HIcons.more_vert_rounded),
            ),
            tooltip: MaterialLocalizations.of(context).showMenuTooltip,
            onPressed: () => unawaited(_openMenu(strings)),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (widget.notice != null)
              _NoticeBanner(
                key: const ValueKey('artifact-viewer-notice'),
                text: widget.notice!,
              ),
            Expanded(child: _body(strings)),
          ],
        ),
      ),
    );
  }

  Widget _body(Strings strings) => FutureBuilder<Uint8List>(
    future: _bytes,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const Center(child: ConsoleLoader.large());
      }
      final bytes = snapshot.data;
      if (snapshot.hasError || bytes == null) {
        return _FallbackCard(
          name: widget.name,
          mimeType: widget.mimeType,
          sizeBytes: widget.sizeBytes,
          message: strings.vw1215LoadFailed,
          onOpenExternal: widget.onOpenExternal,
          onShare: widget.onShare,
        );
      }
      return _buildBody(context, bytes);
    },
  );

  Widget _buildBody(BuildContext context, Uint8List bytes) {
    if (_showsTextView) {
      return _TextArtifactView(
        key: _textKey,
        text: _decode(bytes),
        totalBytes: bytes.length,
        language: _kind == ArtifactViewerKind.text
            ? widget.highlightLanguage ??
                  artifactHighlightLanguage(
                    name: widget.name,
                    mimeType: widget.mimeType,
                  )
            : switch (_kind) {
                ArtifactViewerKind.markdown => 'markdown',
                ArtifactViewerKind.mermaid => null,
                _ => 'xml',
              },
        compact: _compact,
        initialLine: widget.initialLine,
        endLine: widget.endLine,
        onCopy: () => unawaited(_copy()),
        onShare: widget.allowShare ? () => unawaited(_share()) : null,
      );
    }
    switch (_kind) {
      case ArtifactViewerKind.html:
        return _HtmlArtifactView(
          html: _decode(bytes),
          launchExternalLink: widget.launchExternalLink,
          confirmExternalLink: widget.confirmExternalLink,
          settingsFor: widget.webViewSettingsFor,
          platformHardening: widget.platformHardening,
          rendererWatch: widget.rendererWatch,
        );
      case ArtifactViewerKind.svg:
        return _HtmlArtifactView(
          html: _decode(bytes),
          svg: true,
          launchExternalLink: widget.launchExternalLink,
          settingsFor: widget.webViewSettingsFor,
        );
      case ArtifactViewerKind.markdown:
        return _MarkdownArtifactView(
          text: _decode(bytes),
          totalBytes: bytes.length,
        );
      case ArtifactViewerKind.image:
        return _ImageArtifactView(
          bytes: bytes,
          fallback: _FallbackCard(
            name: widget.name,
            mimeType: widget.mimeType,
            sizeBytes: widget.sizeBytes ?? bytes.length,
            message: Strings.of(context).artThumbUndecodable,
            onOpenExternal: widget.onOpenExternal,
            onShare: widget.onShare,
            onSave: widget.onSave,
          ),
        );
      case ArtifactViewerKind.mermaid:
        final colors = Theme.of(context).hermes;
        final dark = Theme.of(context).brightness == Brightness.dark;
        final source = _decode(bytes);
        return WebDocumentView(
          key: ValueKey('artifact-viewer-diagram-$dark'),
          settingsFor: widget.webViewSettingsFor,
          readyScript: kMermaidReadyScript,
          document: () => buildMermaidDocument(
            source,
            dark: dark,
            background: colors.background,
            ink: colors.textPrimary,
          ),
        );
      case ArtifactViewerKind.model3d:
        final background = Theme.of(context).hermes.background;
        if (bytes.length > kModelMaxBytes) {
          return _FallbackCard(
            name: widget.name,
            mimeType: widget.mimeType,
            sizeBytes: widget.sizeBytes ?? bytes.length,
            message: Strings.of(
              context,
            ).vwModelTooLarge(formatArtifactViewerBytes(kModelMaxBytes)),
            onOpenExternal: widget.onOpenExternal,
            onShare: widget.onShare,
            onSave: widget.onSave,
          );
        }
        return _ModelArtifactView(
          settingsFor: widget.webViewSettingsFor,
          document: () => buildModelDocument(
            bytes,
            mimeType: modelMimeFor(widget.name) ?? 'model/gltf-binary',
            background: background,
          ),
          failed: (message, detail, onRetry) => _FallbackCard(
            name: widget.name,
            mimeType: widget.mimeType,
            sizeBytes: widget.sizeBytes ?? bytes.length,
            message: message,
            detail: detail,
            onRetry: onRetry,
            onOpenExternal: widget.onOpenExternal,
            onShare: widget.onShare,
            onSave: widget.onSave,
          ),
        );
      case ArtifactViewerKind.pdf:
        return PdfDocumentView(
          bytes: bytes,
          fallback: _FallbackCard(
            name: widget.name,
            mimeType: widget.mimeType,
            sizeBytes: widget.sizeBytes ?? bytes.length,
            // A PDF is a type the viewer reads: one it cannot draw is
            // damaged or protected, except one over the renderer's limit.
            message: bytes.length > PdfDocumentView.maxBytes
                ? _unsupported(Strings.of(context))
                : Strings.of(context).vwPdfFailed,
            onOpenExternal: widget.onOpenExternal,
            onShare: widget.onShare,
            onSave: widget.onSave,
          ),
        );
      case ArtifactViewerKind.text:
      case ArtifactViewerKind.unsupported:
        return _FallbackCard(
          name: widget.name,
          mimeType: widget.mimeType,
          sizeBytes: widget.sizeBytes ?? bytes.length,
          message: _unsupported(Strings.of(context)),
          onOpenExternal: widget.onOpenExternal,
          onShare: widget.onShare,
          onSave: widget.onSave,
        );
    }
  }
}

String formatArtifactViewerBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final kib = bytes / 1024;
  if (kib < 1024) return '${kib.toStringAsFixed(kib < 10 ? 1 : 0)} KB';
  final mib = kib / 1024;
  return '${mib.toStringAsFixed(mib < 10 ? 1 : 0)} MB';
}

/// Cuts [text] to about [maxBytes] UTF-8 bytes at a line boundary.
String _prefixAtLineBoundary(String text, int maxBytes) {
  // Code units over-approximate bytes for ASCII and under-approximate them
  // for multi-byte text; either way the cut stays near the budget.
  var end = math.min(text.length, maxBytes);
  final newline = text.lastIndexOf('\n', end);
  if (newline > end ~/ 2) end = newline;
  return text.substring(0, end);
}

class _TruncationBanner extends StatelessWidget {
  const _TruncationBanner({
    required this.shownBytes,
    required this.totalBytes,
    required this.onShowAll,
  });

  final int shownBytes;
  final int totalBytes;
  final VoidCallback onShowAll;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final strings = Strings.of(context);
    return Container(
      key: const ValueKey('artifact-viewer-truncated'),
      width: double.infinity,
      color: colors.surfaceVariant,
      padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              strings.vw1215Truncated(
                formatArtifactViewerBytes(shownBytes),
                formatArtifactViewerBytes(totalBytes),
              ),
              style: TextStyle(color: colors.textSecondary, fontSize: 12),
            ),
          ),
          TextButton(
            key: const ValueKey('artifact-viewer-show-all'),
            onPressed: onShowAll,
            child: Text(strings.vw1215ShowAll),
          ),
        ],
      ),
    );
  }
}

/// A quiet line above the document (the server cut it, for one).
class _NoticeBanner extends StatelessWidget {
  const _NoticeBanner({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Container(
      width: double.infinity,
      color: colors.surfaceVariant,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Text(
        text,
        style: TextStyle(color: colors.textSecondary, fontSize: 12),
      ),
    );
  }
}

// ── HTML / SVG ────────────────────────────────────────────────────────────

/// An HTML page or an SVG, full screen.
///
/// An HTML page runs an agent's script, so it is guarded as the live preview
/// in the chat is: it never navigates, its dialogs are answered silently, and
/// a dead renderer becomes a failure with Retry. A link the user TAPPED (a
/// touch that did not move, not the end of a drag) asks «¿Abrir este
/// enlace?» with the whole address, and only Open sends it to the browser:
/// a script can turn any tap into a navigation that carries what was typed
/// into the page, so the user must see where it goes. Navigations without a
/// tap stay blocked. Desktop never opens a link from an agent page
/// (`preview-artifact.tsx:79-101`, `sandbox="allow-scripts"` without
/// `allow-popups`); asking first is the owner's choice for Console. An SVG
/// runs no script and has none of that.
class _HtmlArtifactView extends StatefulWidget {
  const _HtmlArtifactView({
    required this.html,
    required this.settingsFor,
    this.svg = false,
    this.launchExternalLink,
    this.confirmExternalLink,
    this.platformHardening = defaultArtifactPlatformHardening,
    this.rendererWatch,
  });

  final String html;
  final bool svg;
  final Future<bool> Function(Uri uri)? launchExternalLink;

  /// Replaces the «¿Abrir este enlace?» dialog (tests).
  final Future<bool> Function(BuildContext context, Uri uri)?
  confirmExternalLink;
  final ArtifactWebViewSettingsFactory settingsFor;
  final ArtifactPlatformHardening platformHardening;
  final WebViewRendererWatch? rendererWatch;

  @override
  State<_HtmlArtifactView> createState() => _HtmlArtifactViewState();
}

class _HtmlArtifactViewState extends State<_HtmlArtifactView> {
  late final ArtifactHtmlNavigationPolicy _policy =
      ArtifactHtmlNavigationPolicy(
        launchExternal: _launch,
        confirmExternal: widget.svg ? null : _confirm,
      );

  /// Where the touch now on the page went down: only a touch that ends
  /// where it started (within the touch slop) is a tap.
  int? _downPointer;
  Offset? _downAt;

  /// Null once its renderer died, until Retry.
  WebViewController? _controller;

  /// Counts the WebViews made: callbacks of an older one are ignored.
  int _generation = 0;
  Future<void> _pending = Future<void>.value();

  WebViewRendererWatch get _watch =>
      widget.rendererWatch ?? WebViewRenderGuard.instance;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _dropController();
    super.dispose();
  }

  void _start() {
    final controller = WebViewController(
      onPermissionRequest: denyArtifactPermissionRequest,
    );
    _controller = controller;
    _pending = _configureAndLoad(controller, ++_generation);
  }

  void _dropController() {
    final controller = _controller;
    _controller = null;
    _generation++;
    if (controller != null && !widget.svg) _watch.forget(controller);
  }

  Future<bool> _launch(Uri uri) async {
    final launcher = widget.launchExternalLink ?? launchArtifactLinkExternally;
    final ok = await launcher(uri);
    if (!ok && mounted) {
      AppFeedback.of(context).notify(
        FeedbackKind.error,
        Strings.of(context).vw1215LinkOpenFailed,
        warning: true,
      );
    }
    return ok;
  }

  Future<bool> _confirm(Uri uri) async {
    if (!mounted) return false;
    final custom = widget.confirmExternalLink;
    if (custom != null) return custom(context, uri);
    final strings = Strings.of(context);
    final accepted = await showHermesConfirmDialog(
      context: context,
      title: strings.vwHtmlLinkConfirmTitle,
      // The whole address, as it will be opened: nothing is cut.
      message: uri.toString(),
      confirmLabel: strings.commonOpen,
      cancelLabel: strings.commonCancel,
    );
    return accepted && mounted;
  }

  void _pointerDown(PointerDownEvent event) {
    _downPointer = event.pointer;
    _downAt = event.position;
  }

  void _pointerUp(PointerUpEvent event) {
    final at = _downAt;
    final tap =
        event.pointer == _downPointer &&
        at != null &&
        (event.position - at).distance < kTouchSlop;
    _downPointer = null;
    _downAt = null;
    if (tap) _policy.registerUserTap();
  }

  void _pointerCancel(PointerCancelEvent event) {
    _downPointer = null;
    _downAt = null;
  }

  Future<void> _configureAndLoad(
    WebViewController controller,
    int generation,
  ) async {
    bool current() => mounted && generation == _generation;
    await configureArtifactWebView(
      controller,
      policy: _policy,
      settingsFor: widget.settingsFor,
    );
    if (!widget.svg) {
      await widget.platformHardening(controller);
      if (!current()) return;
      // After the navigation delegate (the guard wraps its client) and before
      // the page is loaded.
      await _watch.watch(controller, () {
        if (current()) setState(_dropController);
      });
      if (!current()) {
        _watch.forget(controller);
        return;
      }
    }
    await _load(controller);
  }

  /// Inline scripts always run for HTML (never for SVG, which is embedded as
  /// an image). Isolation comes from [configureArtifactWebView] and the guard
  /// document, not from asking the user: see [ArtifactHtmlNavigationPolicy].
  Future<void> _load(WebViewController controller) async {
    final scripts = !widget.svg;
    await controller.setJavaScriptMode(
      scripts ? JavaScriptMode.unrestricted : JavaScriptMode.disabled,
    );
    await controller.loadHtmlString(
      widget.svg
          ? buildGuardedSvgHtml(widget.html)
          : buildGuardedArtifactHtml(
              neutralizeHtmlMetaRefresh(widget.html),
              scriptsEnabled: scripts,
            ),
    );
  }

  @override
  void didUpdateWidget(covariant _HtmlArtifactView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.html != widget.html) {
      final generation = _generation;
      _pending = _pending.then((_) async {
        final controller = _controller;
        if (controller != null && generation == _generation) {
          await _load(controller);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null) {
      return WebPageFailureView(
        failure: const WebPageFailure(
          WebPageFailureKind.notMade,
          cause: 'renderer gone',
        ),
        onRetry: () => setState(_start),
      );
    }
    return Listener(
      behavior: HitTestBehavior.translucent,
      // A tap, not the end of a drag, may open a link (HTML: after asking).
      onPointerDown: _pointerDown,
      onPointerUp: _pointerUp,
      onPointerCancel: _pointerCancel,
      child: WebViewWidget(
        key: const ValueKey('artifact-viewer-webview'),
        controller: controller,
      ),
    );
  }
}

// ── Markdown ──────────────────────────────────────────────────────────────

class _MarkdownArtifactView extends StatefulWidget {
  const _MarkdownArtifactView({required this.text, required this.totalBytes});

  final String text;
  final int totalBytes;

  @override
  State<_MarkdownArtifactView> createState() => _MarkdownArtifactViewState();
}

class _MarkdownArtifactViewState extends State<_MarkdownArtifactView> {
  bool _showAll = false;

  @override
  Widget build(BuildContext context) {
    final capped =
        !_showAll && widget.totalBytes > artifactViewerMarkdownRenderBytes;
    final data = capped
        ? _prefixAtLineBoundary(widget.text, artifactViewerMarkdownRenderBytes)
        : widget.text;
    return Column(
      children: [
        if (capped)
          _TruncationBanner(
            shownBytes: utf8.encode(data).length,
            totalBytes: widget.totalBytes,
            onShowAll: () => setState(() => _showAll = true),
          ),
        Expanded(
          child: SingleChildScrollView(
            key: const ValueKey('artifact-viewer-markdown'),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            child: ChatMarkdownBody(data: data),
          ),
        ),
      ],
    );
  }
}

// ── Images ────────────────────────────────────────────────────────────────

/// An image that zooms and pans; one the decoder cannot read gives way to
/// [fallback], which says so and keeps the file's actions.
class _ImageArtifactView extends StatefulWidget {
  const _ImageArtifactView({required this.bytes, required this.fallback});

  final Uint8List bytes;
  final Widget fallback;

  @override
  State<_ImageArtifactView> createState() => _ImageArtifactViewState();
}

class _ImageArtifactViewState extends State<_ImageArtifactView> {
  bool _broken = false;

  @override
  Widget build(BuildContext context) {
    if (_broken) return widget.fallback;
    return ColoredBox(
      color: Colors.black,
      child: InteractiveViewer(
        key: const ValueKey('artifact-viewer-image'),
        minScale: 1,
        maxScale: 8,
        child: Center(
          child: Image.memory(
            widget.bytes,
            fit: BoxFit.contain,
            gaplessPlayback: true,
            errorBuilder: (context, _, _) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && !_broken) setState(() => _broken = true);
              });
              return Icon(
                HIcons.broken_image_outlined,
                size: 48,
                color: Theme.of(context).hermes.textSecondary,
              );
            },
          ),
        ),
      ),
    );
  }
}

// ── 3D model ──────────────────────────────────────────────────────────────

/// A 3D model full screen. One that does not draw says why ([failed]),
/// with the file's actions and a way to try again.
class _ModelArtifactView extends StatefulWidget {
  const _ModelArtifactView({
    required this.document,
    required this.settingsFor,
    required this.failed,
  });

  final Future<String> Function() document;
  final ArtifactWebViewSettingsFactory settingsFor;
  final Widget Function(String message, String? detail, VoidCallback retry)
  failed;

  @override
  State<_ModelArtifactView> createState() => _ModelArtifactViewState();
}

class _ModelArtifactViewState extends State<_ModelArtifactView> {
  WebPageFailure? _failure;
  int _attempt = 0;

  @override
  Widget build(BuildContext context) {
    final failure = _failure;
    if (failure != null) {
      final text = describeWebPageFailure(
        Strings.of(context),
        failure,
        model: true,
      );
      return widget.failed(
        text.title,
        text.detail,
        () => setState(() {
          _failure = null;
          _attempt++;
        }),
      );
    }
    return WebDocumentView(
      key: ValueKey('artifact-viewer-model-$_attempt'),
      settingsFor: widget.settingsFor,
      document: widget.document,
      readyScript: kModelReadyScript,
      deadline: kModelPageDeadline,
      model: true,
      onFailed: (failed) => setState(() => _failure = failed),
    );
  }
}

// ── Fallback (PDF / unknown) ──────────────────────────────────────────────

class _FallbackCard extends StatelessWidget {
  const _FallbackCard({
    required this.name,
    required this.mimeType,
    required this.message,
    this.sizeBytes,
    this.onOpenExternal,
    this.onShare,
    this.onSave,
    this.detail,
    this.onRetry,
  });

  final String name;
  final String mimeType;
  final int? sizeBytes;
  final String message;

  /// What the viewer itself said, under [message].
  final String? detail;
  final VoidCallback? onRetry;
  final VoidCallback? onOpenExternal;
  final VoidCallback? onShare;
  final VoidCallback? onSave;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final strings = Strings.of(context);
    final size = sizeBytes;
    final detail = this.detail;
    return Center(
      key: const ValueKey('artifact-viewer-fallback'),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              HIcons.insert_drive_file_outlined,
              size: 56,
              color: colors.textSecondary,
            ),
            const SizedBox(height: 16),
            SelectableText(
              name,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 18,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              [
                if (mimeType.isNotEmpty) mimeType,
                if (size != null) formatArtifactViewerBytes(size),
              ].join(' · '),
              textAlign: TextAlign.center,
              style: TextStyle(color: colors.textSecondary),
            ),
            const SizedBox(height: 16),
            Text(
              message,
              key: const ValueKey('artifact-viewer-fallback-message'),
              textAlign: TextAlign.center,
              style: TextStyle(color: colors.textSecondary, fontSize: 13),
            ),
            if (detail != null) ...[
              const SizedBox(height: 6),
              Text(
                detail,
                key: const ValueKey('artifact-viewer-fallback-detail'),
                textAlign: TextAlign.center,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: colors.textTertiary, fontSize: 12),
              ),
            ],
            const SizedBox(height: 20),
            if (onOpenExternal != null)
              FilledButton.icon(
                key: const ValueKey('artifact-viewer-open-with'),
                onPressed: onOpenExternal,
                icon: const Icon(HIcons.open_in_new_rounded),
                label: Text(strings.genMediaOpenWith),
              ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              alignment: WrapAlignment.center,
              children: [
                if (onRetry != null)
                  TextButton.icon(
                    key: const ValueKey('artifact-viewer-retry'),
                    onPressed: onRetry,
                    icon: const Icon(HIcons.refresh_rounded),
                    label: Text(strings.commonRetry),
                  ),
                if (onShare != null)
                  TextButton.icon(
                    onPressed: onShare,
                    icon: const Icon(HIcons.share_outlined),
                    label: Text(strings.commonShare),
                  ),
                if (onSave != null)
                  TextButton.icon(
                    onPressed: onSave,
                    icon: const Icon(HIcons.save_alt_rounded),
                    label: Text(strings.commonSave),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ── Code / text ───────────────────────────────────────────────────────────

/// A flat run of text with an optional syntax colour, used to split a
/// highlighted document into lines.
typedef _Run = ({String text, CodeSyntaxRole? role});

class _SearchMatch {
  const _SearchMatch(this.line, this.start);

  final int line;
  final int start;
}

/// Toggles [CodeViewPrefs.setWrap] for this device; shows the action the
/// tap performs.
class CodeWrapButton extends StatelessWidget {
  const CodeWrapButton({super.key});

  @override
  Widget build(BuildContext context) {
    final prefs = CodeViewPrefs.shared;
    return ListenableBuilder(
      listenable: prefs,
      builder: (context, _) {
        final strings = Strings.of(context);
        final wrap = prefs.wrapFor(MediaQuery.sizeOf(context).width);
        return IconButton(
          key: const ValueKey('artifact-viewer-wrap'),
          tooltip: wrap ? strings.mc1215NoWrapLines : strings.mc1215WrapLines,
          isSelected: wrap,
          icon: const Icon(HIcons.wrap_text_rounded),
          onPressed: () => unawaited(prefs.setWrap(!wrap)),
        );
      },
    );
  }
}

/// Start offsets of the rows [line] occupies when wrapped at [cols]
/// monospace columns. Breaks after the last space in the second half of a
/// row, otherwise mid-word; never inside a surrogate pair. The rows
/// concatenate back to [line] exactly.
@visibleForTesting
List<int> codeWrapStarts(String line, int cols) {
  final width = math.max(1, cols);
  final starts = <int>[0];
  var start = 0;
  while (line.length - start > width) {
    var next = start + width;
    for (var j = next; j > start + width ~/ 2; j--) {
      final unit = line.codeUnitAt(j - 1);
      if (unit == 0x20 || unit == 0x09) {
        next = j;
        break;
      }
    }
    if (next < line.length && _isLowSurrogate(line.codeUnitAt(next))) {
      next = next - 1 > start ? next - 1 : next + 1;
    }
    starts.add(next);
    start = next;
  }
  return starts;
}

bool _isLowSurrogate(int unit) => unit >= 0xDC00 && unit <= 0xDFFF;

typedef _Segment = ({String text, TextStyle? style});

class _TextArtifactView extends StatefulWidget {
  const _TextArtifactView({
    super.key,
    required this.text,
    required this.totalBytes,
    this.language,
    this.compact = false,
    this.initialLine,
    this.endLine,
    this.onCopy,
    this.onShare,
  });

  final String text;
  final int totalBytes;
  final String? language;

  /// 1-based line (and range end) to highlight and scroll to.
  final int? initialLine;
  final int? endLine;

  /// Phone layout: actions and search live in a bottom bar.
  final bool compact;
  final VoidCallback? onCopy;
  final VoidCallback? onShare;

  @override
  State<_TextArtifactView> createState() => _TextArtifactViewState();
}

class _TextArtifactViewState extends State<_TextArtifactView> {
  final ScrollController _vertical = ScrollController();
  final TextEditingController _query = TextEditingController();
  final FocusNode _queryFocus = FocusNode();
  final CodeViewPrefs _prefs = CodeViewPrefs.shared;
  bool _showAll = false;
  bool _searching = false;
  late List<String> _lines;
  List<List<_Run>>? _highlighted;
  CodeSyntaxPalette? _palette;
  HermesThemeColors? _paletteColors;
  int _shownBytes = 0;
  List<_SearchMatch> _matches = const [];
  int _current = 0;

  // Wrapped layout: rows per line as a prefix sum, for [_wrapCols] columns.
  int _wrapCols = 0;
  Int32List? _rowStart;
  final Map<int, List<int>> _startsCache = {};

  // Layout of the last frame, to keep the reading position across toggles.
  bool _builtWrap = false;
  double _builtExtent = 0;

  bool get _capped =>
      !_showAll && widget.totalBytes > artifactViewerInitialRenderBytes;

  @override
  void initState() {
    super.initState();
    _prefs.addListener(_onPrefsChanged);
    _prepare();
    if (widget.initialLine != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _revealLine());
    }
  }

  /// Whether [index] (0-based) is inside the range the caller pointed at.
  bool _marked(int index) {
    final from = widget.initialLine;
    if (from == null) return false;
    final to = widget.endLine ?? from;
    return index + 1 >= from && index + 1 <= to;
  }

  /// Scrolls the pointed line to a third of the viewport, once laid out.
  void _revealLine() {
    final from = widget.initialLine;
    if (!mounted || from == null || !_vertical.hasClients) return;
    final position = _vertical.position;
    final line = (from - 1).clamp(0, _lines.length - 1);
    final target =
        (_rowOf(line, 0) * _builtExtent - position.viewportDimension / 3).clamp(
          0.0,
          position.maxScrollExtent,
        );
    _vertical.jumpTo(target);
  }

  @override
  void didUpdateWidget(covariant _TextArtifactView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) _prepare();
  }

  void _prepare() {
    final text = _capped
        ? _prefixAtLineBoundary(widget.text, artifactViewerInitialRenderBytes)
        : widget.text;
    _shownBytes = _capped ? utf8.encode(text).length : widget.totalBytes;
    _lines = const LineSplitter().convert(text);
    if (_lines.isEmpty) _lines = const [''];
    _highlighted = text.length <= artifactViewerHighlightBytes
        ? _highlightLines(text, widget.language)
        : null;
    _resetWrap();
    _recomputeMatches();
  }

  void _resetWrap() {
    _wrapCols = 0;
    _rowStart = null;
    _startsCache.clear();
  }

  /// Keeps the first visible logical line on screen when wrap or the font
  /// size changes; only the visible window is laid out again.
  void _onPrefsChanged() {
    if (!mounted) return;
    final anchor = _vertical.hasClients ? _lineAtOffset(_vertical.offset) : 0;
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_vertical.hasClients) return;
      final position = _vertical.position;
      position.jumpTo(
        (_rowOf(anchor, 0) * _builtExtent).clamp(0.0, position.maxScrollExtent),
      );
    });
  }

  int _lineAtOffset(double offset) {
    if (_builtExtent <= 0) return 0;
    final row = (offset / _builtExtent).floor();
    if (!_builtWrap || _rowStart == null) {
      return row.clamp(0, _lines.length - 1);
    }
    return _lineOfRow(row);
  }

  void openSearch() {
    setState(() => _searching = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _queryFocus.requestFocus();
    });
  }

  void _closeSearch() {
    setState(() {
      _searching = false;
      _query.clear();
      _matches = const [];
      _current = 0;
    });
  }

  void _recomputeMatches() {
    final query = _query.text.toLowerCase();
    if (query.isEmpty) {
      _matches = const [];
      _current = 0;
      return;
    }
    final matches = <_SearchMatch>[];
    for (var i = 0; i < _lines.length; i++) {
      final line = _lines[i].toLowerCase();
      var from = 0;
      while (true) {
        final at = line.indexOf(query, from);
        if (at < 0) break;
        matches.add(_SearchMatch(i, at));
        if (matches.length >= _maxSearchMatches) break;
        from = at + query.length;
      }
      if (matches.length >= _maxSearchMatches) break;
    }
    _matches = matches;
    _current = 0;
  }

  void _onQueryChanged(String _) {
    setState(_recomputeMatches);
    _revealCurrent();
  }

  void _step(int delta) {
    if (_matches.isEmpty) return;
    setState(() {
      _current = (_current + delta) % _matches.length;
      if (_current < 0) _current += _matches.length;
    });
    _revealCurrent();
  }

  // ── Layout metrics ──────────────────────────────────────────────────────

  static const double _baseFontSize = 13;
  static const double _lineHeight = 1.45;
  static const double _gutterGap = 12;
  static const double _hPadding = 16;
  static const StrutStyle _lineStrut = StrutStyle(
    fontSize: _baseFontSize,
    height: _lineHeight,
    forceStrutHeight: true,
  );

  /// System text scale times the viewer's own zoom, within bounds.
  TextScaler _scaler(BuildContext context) => TextScaler.linear(
    CodeViewPrefs.effectiveScale(
      system:
          MediaQuery.textScalerOf(context).scale(_baseFontSize) / _baseFontSize,
      user: _prefs.fontScale,
    ),
  );

  double _lineExtent(TextScaler scaler) =>
      (scaler.scale(_baseFontSize) * _lineHeight).ceilToDouble();

  bool _wrapOn(BuildContext context) =>
      _prefs.wrapFor(MediaQuery.sizeOf(context).width);

  // ── Wrapped rows ────────────────────────────────────────────────────────

  /// Prefix sum of rows per line for [cols] columns: plain arithmetic over
  /// the lines, no text layout, recomputed only when the columns change.
  void _ensureRows(int cols) {
    if (_rowStart != null && _wrapCols == cols) return;
    _wrapCols = cols;
    _startsCache.clear();
    final starts = Int32List(_lines.length + 1);
    var total = 0;
    for (var i = 0; i < _lines.length; i++) {
      starts[i] = total;
      final length = _lines[i].length;
      total += length <= cols ? 1 : codeWrapStarts(_lines[i], cols).length;
    }
    starts[_lines.length] = total;
    _rowStart = starts;
  }

  List<int> _startsOf(int line) {
    final cached = _startsCache[line];
    if (cached != null) return cached;
    if (_startsCache.length > 512) _startsCache.clear();
    return _startsCache[line] = codeWrapStarts(_lines[line], _wrapCols);
  }

  int _lineOfRow(int row) {
    final starts = _rowStart!;
    var lo = 0;
    var hi = _lines.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (starts[mid] <= row) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  /// Row index (wrapped or not) that shows [offset] of [line].
  int _rowOf(int line, int offset) {
    final starts = _rowStart;
    if (!_builtWrap || starts == null) return line;
    final rowStarts = _startsOf(line);
    var chunk = 0;
    while (chunk + 1 < rowStarts.length && rowStarts[chunk + 1] <= offset) {
      chunk++;
    }
    return starts[line] + chunk;
  }

  void _revealCurrent() {
    if (_matches.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_vertical.hasClients) return;
      final match = _matches[_current];
      final position = _vertical.position;
      final target =
          (_rowOf(match.line, match.start) * _builtExtent -
                  position.viewportDimension / 3)
              .clamp(0.0, position.maxScrollExtent);
      _vertical.jumpTo(target);
    });
  }

  @override
  void dispose() {
    _prefs.removeListener(_onPrefsChanged);
    _vertical.dispose();
    _query.dispose();
    _queryFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final scaler = _scaler(context);
    final extent = _lineExtent(scaler);
    final wrap = _wrapOn(context);
    final style = TextStyle(
      color: colors.textPrimary,
      fontFamily: 'monospace',
      fontSize: _baseFontSize,
      height: _lineHeight,
    );
    final charWidth = _charAdvance(context, style, scaler);
    final currentMatch = _matches.isEmpty ? null : _matches[_current];
    // Line-number gutter: fixed width from the digit count of the last line
    // (no extra pass over the text), muted and outside the selection, so
    // copying never picks the numbers up.
    final gutterStyle = style.copyWith(color: colors.textTertiary);
    final gutterWidth = _gutterWidth(context, gutterStyle, scaler);
    _builtWrap = wrap;
    _builtExtent = extent;

    Widget numberCell(int index, {required bool numbered}) =>
        SelectionContainer.disabled(
          child: ExcludeSemantics(
            child: SizedBox(
              width: gutterWidth,
              child: numbered
                  ? Text(
                      '${index + 1}',
                      key: ValueKey('artifact-viewer-gutter-$index'),
                      style: gutterStyle,
                      textAlign: TextAlign.right,
                      maxLines: 1,
                      softWrap: false,
                      strutStyle: _lineStrut,
                      textScaler: scaler,
                    )
                  : null,
            ),
          ),
        );

    Widget row(
      int index, {
      int chunk = 0,
      int? start,
      int? end,
    }) => DecoratedBox(
      key: _marked(index) ? ValueKey('artifact-viewer-marked-$index') : null,
      decoration: BoxDecoration(
        color: _marked(index) ? colors.accent.withValues(alpha: 0.16) : null,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          numberCell(index, numbered: chunk == 0),
          const SizedBox(width: _gutterGap),
          Expanded(
            child: Text.rich(
              _lineSpan(index, currentMatch, colors, start: start, end: end),
              key: ValueKey(
                chunk == 0
                    ? 'artifact-viewer-line-$index'
                    : 'artifact-viewer-line-$index-$chunk',
              ),
              style: style,
              maxLines: 1,
              softWrap: false,
              strutStyle: _lineStrut,
              textScaler: scaler,
            ),
          ),
        ],
      ),
    );

    const padding = EdgeInsets.symmetric(horizontal: _hPadding, vertical: 12);
    final Widget text = LayoutBuilder(
      builder: (context, constraints) {
        if (wrap) {
          final textWidth =
              constraints.maxWidth - 2 * _hPadding - gutterWidth - _gutterGap;
          final cols = math.max(8, (textWidth / charWidth).floor());
          _ensureRows(cols);
          final rows = _rowStart!;
          return SelectionArea(
            child: ListView.builder(
              key: const ValueKey('artifact-viewer-text'),
              controller: _vertical,
              padding: padding,
              itemExtent: extent,
              itemCount: rows[_lines.length],
              itemBuilder: (context, r) {
                final index = _lineOfRow(r);
                final chunk = r - rows[index];
                if (rows[index + 1] - rows[index] == 1) return row(index);
                final starts = _startsOf(index);
                return row(
                  index,
                  chunk: chunk,
                  start: starts[chunk],
                  end: chunk + 1 < starts.length
                      ? starts[chunk + 1]
                      : _lines[index].length,
                );
              },
            ),
          );
        }
        final longest = _lines.fold<int>(0, (m, l) => math.max(m, l.length));
        final contentWidth = math.min(longest * charWidth + 32, 20000.0);
        return SelectionArea(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: math.max(
                constraints.maxWidth,
                contentWidth + gutterWidth + _gutterGap,
              ),
              child: ListView.builder(
                key: const ValueKey('artifact-viewer-text'),
                controller: _vertical,
                padding: padding,
                itemExtent: extent,
                itemCount: _lines.length,
                itemBuilder: (context, index) => row(index),
              ),
            ),
          ),
        );
      },
    );

    final compact = widget.compact;
    return Column(
      children: [
        if (_capped)
          _TruncationBanner(
            shownBytes: _shownBytes,
            totalBytes: widget.totalBytes,
            onShowAll: () => setState(() {
              _showAll = true;
              _prepare();
            }),
          ),
        if (_searching && !compact) _searchBar(context),
        Expanded(child: text),
        if (compact) _searching ? _searchBar(context) : _actionBar(context),
      ],
    );
  }

  Widget _searchBar(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final strings = Strings.of(context);
    return Container(
      key: const ValueKey('artifact-viewer-search-bar'),
      color: colors.surfaceVariant,
      padding: const EdgeInsets.fromLTRB(12, 2, 4, 2),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              key: const ValueKey('artifact-viewer-search-field'),
              controller: _query,
              focusNode: _queryFocus,
              onChanged: _onQueryChanged,
              onSubmitted: (_) => _step(1),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                hintText: strings.vw1215Search,
              ),
            ),
          ),
          Text(
            _query.text.isEmpty
                ? ''
                : _matches.isEmpty
                ? strings.vw1215NoMatches
                : strings.vw1215SearchCount(_current + 1, _matches.length),
            key: const ValueKey('artifact-viewer-search-count'),
            style: TextStyle(color: colors.textSecondary, fontSize: 12),
          ),
          IconButton(
            key: const ValueKey('artifact-viewer-search-prev'),
            tooltip: strings.vw1215PreviousMatch,
            onPressed: _matches.isEmpty ? null : () => _step(-1),
            icon: const Icon(HIcons.keyboard_arrow_up_rounded),
          ),
          IconButton(
            key: const ValueKey('artifact-viewer-search-next'),
            tooltip: strings.vw1215NextMatch,
            onPressed: _matches.isEmpty ? null : () => _step(1),
            icon: const Icon(HIcons.keyboard_arrow_down_rounded),
          ),
          IconButton(
            tooltip: strings.vw1215CloseSearch,
            onPressed: _closeSearch,
            icon: const Icon(HIcons.close_rounded),
          ),
        ],
      ),
    );
  }

  /// Thumb-reachable actions for phones: search, wrap, code size, copy and
  /// share, in one row above the system navigation area.
  Widget _actionBar(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final strings = Strings.of(context);
    return Semantics(
      container: true,
      label: strings.mc1215ViewerActions,
      child: Material(
        key: const ValueKey('artifact-viewer-actions'),
        color: colors.surfaceVariant,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            IconButton(
              key: const ValueKey('artifact-viewer-search'),
              tooltip: strings.vw1215Search,
              icon: const Icon(HIcons.search_rounded),
              onPressed: openSearch,
            ),
            const CodeWrapButton(),
            IconButton(
              key: const ValueKey('artifact-viewer-font-down'),
              tooltip: strings.mc1215FontSmaller,
              icon: const Icon(HIcons.text_decrease_rounded),
              onPressed: _prefs.canShrink
                  ? () => unawaited(_prefs.stepFont(-1))
                  : null,
            ),
            IconButton(
              key: const ValueKey('artifact-viewer-font-up'),
              tooltip: strings.mc1215FontLarger,
              icon: const Icon(HIcons.text_increase_rounded),
              onPressed: _prefs.canGrow
                  ? () => unawaited(_prefs.stepFont(1))
                  : null,
            ),
            IconButton(
              key: const ValueKey('artifact-viewer-copy'),
              tooltip: strings.commonCopy,
              icon: const Icon(HIcons.copy_rounded),
              onPressed: widget.onCopy,
            ),
            if (widget.onShare != null)
              IconButton(
                key: const ValueKey('artifact-viewer-share'),
                tooltip: strings.commonShare,
                icon: const Icon(HIcons.share_outlined),
                onPressed: widget.onShare,
              ),
          ],
        ),
      ),
    );
  }

  /// Width of the widest line number, measured once on a run of zeros with
  /// the same effective style the gutter [Text] inherits (theme letter
  /// spacing included), so the last number is never clipped.
  double _gutterWidth(
    BuildContext context,
    TextStyle style,
    TextScaler scaler,
  ) {
    final digits = _lines.length.toString().length;
    final painter = TextPainter(
      text: TextSpan(
        text: '0' * digits,
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      strutStyle: _lineStrut,
      maxLines: 1,
    )..layout();
    final width = painter.width.ceilToDouble();
    painter.dispose();
    return width;
  }

  /// Advance of one monospace character in the effective line style (theme
  /// letter spacing and text scale included), measured on a short run so the
  /// horizontal range always reaches the end of the longest line.
  double _charAdvance(
    BuildContext context,
    TextStyle style,
    TextScaler scaler,
  ) {
    const sample = 64;
    final painter = TextPainter(
      text: TextSpan(
        text: '0' * sample,
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      strutStyle: _lineStrut,
      maxLines: 1,
    )..layout();
    final advance = painter.width / sample;
    painter.dispose();
    return advance;
  }

  /// Line [index] (or its `[start, end)` row when wrapped) with search
  /// matches or syntax colours.
  TextSpan _lineSpan(
    int index,
    _SearchMatch? currentMatch,
    HermesThemeColors colors, {
    int? start,
    int? end,
  }) {
    final segments = _lineSegments(index, currentMatch, colors);
    if (start == null || end == null) {
      if (segments.length == 1 && segments.single.style == null) {
        return TextSpan(text: segments.single.text);
      }
      return TextSpan(
        children: [
          for (final s in segments) TextSpan(text: s.text, style: s.style),
        ],
      );
    }
    final children = <TextSpan>[];
    var at = 0;
    for (final s in segments) {
      final from = math.max(start, at);
      final to = math.min(end, at + s.text.length);
      if (from < to) {
        children.add(
          TextSpan(text: s.text.substring(from - at, to - at), style: s.style),
        );
      }
      at += s.text.length;
      if (at >= end) break;
    }
    return TextSpan(children: children);
  }

  List<_Segment> _lineSegments(
    int index,
    _SearchMatch? currentMatch,
    HermesThemeColors colors,
  ) {
    final line = _lines[index];
    final query = _query.text;
    if (query.isNotEmpty && line.toLowerCase().contains(query.toLowerCase())) {
      final lower = line.toLowerCase();
      final q = query.toLowerCase();
      final segments = <_Segment>[];
      var from = 0;
      while (true) {
        final at = lower.indexOf(q, from);
        if (at < 0) break;
        if (at > from) {
          segments.add((text: line.substring(from, at), style: null));
        }
        final isCurrent =
            currentMatch != null &&
            currentMatch.line == index &&
            currentMatch.start == at;
        segments.add((
          text: line.substring(at, at + q.length),
          style: TextStyle(
            backgroundColor: isCurrent
                ? colors.accent
                : colors.accent.withValues(alpha: 0.3),
            color: isCurrent ? colors.onAccent : null,
          ),
        ));
        from = at + q.length;
      }
      if (from < line.length) {
        segments.add((text: line.substring(from), style: null));
      }
      return segments;
    }
    final runs = _highlighted;
    if (runs == null || index >= runs.length) {
      return [(text: line, style: null)];
    }
    final palette = _syntaxPalette(colors);
    return [
      for (final run in runs[index])
        (
          text: run.text,
          style: switch (run.role) {
            final role? => TextStyle(color: palette.colorOf(role)),
            null => null,
          },
        ),
    ];
  }

  /// Syntax colours of the theme, readable on the page the code sits on.
  CodeSyntaxPalette _syntaxPalette(HermesThemeColors colors) {
    if (!identical(colors, _paletteColors) || _palette == null) {
      _paletteColors = colors;
      _palette = CodeSyntaxPalette(colors, colors.background);
    }
    return _palette!;
  }
}

/// Highlights [text] as one document (so multi-line strings/comments keep
/// their colour) and splits the coloured runs into lines.
List<List<_Run>>? _highlightLines(String text, String? language) {
  if (language == null || text.isEmpty) return null;
  List<Node>? nodes;
  try {
    nodes = highlight.parse(text, language: language).nodes;
  } catch (_) {
    return null;
  }
  if (nodes == null || nodes.isEmpty) return null;
  final runs = <_Run>[];
  void walk(List<Node> list, CodeSyntaxRole? inherited) {
    for (final node in list) {
      final role = CodeSyntaxPalette.roleOf(node.className) ?? inherited;
      final value = node.value;
      if (value != null) {
        runs.add((text: value, role: role));
      } else if (node.children != null) {
        walk(node.children!, role);
      }
    }
  }

  walk(nodes, null);
  final lines = <List<_Run>>[<_Run>[]];
  for (final run in runs) {
    final parts = run.text.split('\n');
    for (var i = 0; i < parts.length; i++) {
      if (i > 0) lines.add(<_Run>[]);
      final part = parts[i].replaceAll('\r', '');
      if (part.isNotEmpty) lines.last.add((text: part, role: run.role));
    }
  }
  return lines;
}
