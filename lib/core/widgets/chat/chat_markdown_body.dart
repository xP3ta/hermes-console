import 'package:hermes_android/core/design/hicons.dart';
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:highlight/highlight.dart' show highlight, Node;
import 'package:http/http.dart' as http;
import 'package:markdown/markdown.dart' as md;
import 'package:url_launcher/url_launcher.dart';

import '../../../l10n/app_localizations.dart';
import '../../browser/open_web_link.dart';
import '../../config/feature_flags.dart';
import '../../design/tokens.dart';
import '../../models/tool_output.dart' show WebSearchResult;
import '../../screens/image_viewer_screen.dart';
import '../../services/chat_stream_trace.dart';
import '../../services/link_opening_prefs.dart';
import '../../services/media_dimensions.dart' show imageDimensionsFromHeader;
import '../../theme/app_theme.dart';
import '../../theme/theme_contrast.dart';
import '../../utils/assistant_content.dart';
import '../../utils/byte_bounded_lru_cache.dart';
import '../../utils/latex/latex_parser.dart';
import '../../utils/markdown_math.dart';
import '../../utils/semantic_markdown.dart';
import '../../utils/streaming_normalizer.dart';
import '../../utils/transport_privacy.dart';
import '../artifact_viewer/artifact_viewer_screen.dart';
import '../callout_card.dart';
import '../latex/latex_view.dart';
import '../hermes_file_tree.dart';
import '../hermes_notice.dart';
import '../markdown_table.dart';
import '../../utils/chat_inline_refs.dart';
import 'a2ui/a2ui_fence_view.dart';
import 'chat_file_opener.dart';
import 'chat_inline_chips.dart';
import 'chat_link_card.dart';
import 'chat_news_card.dart';
import 'chat_message_selection_area.dart';
import 'chat_sources_list.dart';
import 'mention_chips.dart';
import 'tool_output_cards.dart' show FileDiffBody;
import '../artifact_viewer/web_preview.dart' show kMermaidMaxChars;
import 'embeds/document_previews.dart';
import 'embeds/embed_card.dart';
import 'embeds/embed_consent_store.dart';
import 'embeds/embed_detector.dart';
import '../../feedback/haptics.dart';

/// Render compartido del Markdown de las respuestas del chat (spec 070, T102).
///
/// Es la misma ruta que usa el chat principal: hoja de estilo compacta,
/// bloques de código con cabecera/copiar y resaltado, tablas propias, enlaces
/// filtrados por esquema e imágenes remotas bajo demanda. No depende de
/// `ActiveChat`: basta un `String` de Markdown y el tema actual.

/// Markdown completo de una respuesta: aplica las reparaciones conservadoras
/// de estructura, parte las tablas GFM en [MarkdownTable] y pinta el resto con
/// [ChatMarkdownBlock]. Opcionalmente envuelve el resultado en una
/// [ChatMessageSelectionArea] (selección parcial sin `SelectableText`).
class ChatMarkdownBody extends StatelessWidget {
  const ChatMarkdownBody({
    super.key,
    required this.data,
    this.isStreaming = false,
    this.selectable = true,
    this.selectionIdentity,
    this.onLinkTap,
    this.embeds = false,
    this.styleSheet,
    this.searchResults = const [],
    this.newsPreviewResolver,
  });

  /// Web search hits from the same assistant turn, used by [ChatNewsCard]
  /// when the reply omits inline source URLs.
  final List<WebSearchResult> searchResults;

  /// Optional resolver for [ChatNewsCard] preview images.
  final ChatNewsPreviewResolver? newsPreviewResolver;

  /// Alternative style sheet for every block (e.g. the compact one of
  /// [CompactMarkdown]); defaults to [assistantMarkdownStyleSheet].
  final MarkdownStyleSheet? styleSheet;

  /// Rich embeds for a finished message (never while [isStreaming]).
  final bool embeds;

  /// Markdown tal cual llegó (sin normalizar).
  final String data;

  /// Cierra vallas/énfasis a medias del bloque final mientras crece.
  final bool isStreaming;

  /// Envuelve el cuerpo en una [ChatMessageSelectionArea] (deshabilitada
  /// durante el streaming).
  final bool selectable;

  /// Identidad del mensaje; al cambiar se limpia la selección previa.
  final Object? selectionIdentity;

  /// Manejador de enlaces. Por defecto [openChatMarkdownLink].
  final void Function(String? href)? onLinkTap;

  @override
  Widget build(BuildContext context) {
    void tap(String? href) => onLinkTap != null
        ? onLinkTap!(href)
        : unawaited(openChatMarkdownLink(context, href));
    final blocks = data.trim().isEmpty
        ? const <Widget>[]
        : buildAssistantAnswerBlocks(
            data,
            isStreaming: isStreaming,
            markdown: (d) => ChatMarkdownBlock(
              data: d,
              onLinkTap: tap,
              styleSheet: styleSheet,
              embeds: embeds && !isStreaming,
              sourcesFrom: data,
              searchResults: searchResults,
              newsPreviewResolver: newsPreviewResolver,
            ),
            callout: (b) =>
                CalloutCard(kind: b.kind, title: b.title, body: b.body),
            onLinkTap: tap,
          );
    if (blocks.isEmpty) return const SizedBox.shrink();
    final Widget body = blocks.length == 1
        ? blocks.first
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: blocks,
          );
    if (!selectable) return body;
    // The region only arrives once the text stops streaming; its tables
    // are drawn for it from the start, so they keep their height then.
    return MarkdownTableSelectedByMessage(
      child: ChatMessageSelectionArea(
        enabled: !isStreaming,
        selectionIdentity: selectionIdentity,
        child: body,
      ),
    );
  }
}

/// Un único `MarkdownBody` ya normalizado, con la presentación del chat:
/// [assistantMarkdownStyleSheet], code blocks de Console, imágenes remotas
/// bajo demanda y saltos simples tratados como espacio (CommonMark).
class ChatMarkdownBlock extends StatelessWidget {
  const ChatMarkdownBlock({
    super.key,
    required this.data,
    this.onLinkTap,
    this.styleSheet,
    this.embeds = false,
    this.liveCode,
    this.sourcesFrom,
    this.searchResults = const [],
    this.newsPreviewResolver,
  });

  final String data;

  /// Web search hits from the same assistant turn.
  final List<WebSearchResult> searchResults;

  /// Optional resolver for [ChatNewsCard] preview images.
  final ChatNewsPreviewResolver? newsPreviewResolver;

  /// The whole reply [data] is a block of: where the sources a citation
  /// number points at are listed, since they may sit in another block.
  final String? sourcesFrom;

  /// The code of the fence still being written in [data], if any
  /// ([streamingOpenFenceCode]). F1: it is drawn plain, never folded, and
  /// highlighted once, when its fence closes.
  final String? liveCode;

  /// Rich embeds (consent-gated). Only for finished messages: a streaming
  /// block never embeds anything.
  final bool embeds;

  /// Manejador de enlaces. Por defecto [openChatMarkdownLink].
  final void Function(String? href)? onLinkTap;

  /// Hoja alternativa; por defecto [assistantMarkdownStyleSheet].
  final MarkdownStyleSheet? styleSheet;

  @override
  Widget build(BuildContext context) {
    final code = liveCode;
    if (code == null) return _build(context);
    return _LiveCodeScope(
      code: code,
      child: Builder(builder: _build),
    );
  }

  Widget _build(BuildContext context) {
    if (!embeds) return _markdown(context);
    // PERF-07: the body does not depend on consent; built once as `child`,
    // a consent change only re-evaluates the cards below it.
    return ListenableBuilder(
      listenable: EmbedConsentStore.shared,
      child: _markdown(context),
      builder: (context, body) {
        body!;
        final store = EmbedConsentStore.shared;
        final cards = detectStandaloneEmbeds(data)
            .where((e) => store.modeFor(e.provider) != EmbedMode.off)
            .toList(growable: false);
        if (cards.isEmpty) return body;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            body,
            // The link stays in the text above; the card only adds the player.
            for (final embed in cards)
              EmbedCard(
                key: ValueKey(embed.id),
                descriptor: embed,
                fallback: const SizedBox.shrink(),
              ),
          ],
        );
      },
    );
  }

  /// A finished reply shows each news item as its card (L15); the rest
  /// goes on to the link cards and the Markdown body, as before.
  Widget _markdown(BuildContext context) {
    final news = embeds
        ? splitNewsItems(
            data,
            reply: sourcesFrom ?? data,
            searchResults: searchResults,
          )
        : null;
    if (news == null) return _linked(context, data);
    void tap(String href) => onLinkTap != null
        ? onLinkTap!(href)
        : unawaited(openChatMarkdownLink(context, href));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (index, part) in news.indexed)
          switch (part) {
            ChatNewsTextPart(:final markdown) => _linked(
              context,
              markdown,
              newsPart: index,
            ),
            final ChatNewsItemPart item => ChatNewsCard(
              item: item,
              summary: item.summary.isEmpty
                  ? null
                  : _body(context, item.summary, part: (index, 0)),
              onOpen: tap,
              previewResolver: newsPreviewResolver,
            ),
          },
      ],
    );
  }

  /// A finished reply shows a paragraph that is only a link as the L2 link
  /// card; everything else renders as one Markdown body, as before.
  /// [newsPart] is the news part [source] is (0 when the block has no news
  /// cards), so the bodies' keys stay apart and equal across rebuilds.
  Widget _linked(BuildContext context, String source, {int newsPart = 0}) {
    final parts = embeds ? splitStandaloneLinks(source) : null;
    if (parts == null) {
      return _body(context, source, part: newsPart == 0 ? 0 : (newsPart, 0));
    }
    void tap(String href) => onLinkTap != null
        ? onLinkTap!(href)
        : unawaited(openChatMarkdownLink(context, href));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (index, part) in parts.indexed)
          switch (part) {
            ChatLinkTextPart(:final markdown) => _body(
              context,
              markdown,
              part: newsPart == 0 ? index : (newsPart, index),
            ),
            ChatLinkCardPart(:final title, :final url) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: ChatLinkCard(
                title: title,
                url: url,
                onTap: () => tap(url.toString()),
              ),
            ),
          },
      ],
    );
  }

  /// [part] tells apart the bodies of one reply split around link and news
  /// cards: each needs its own key under the same Column (REVIEW-R5-B #2).
  Widget _body(BuildContext context, String source, {Object part = 0}) {
    final colors = Theme.of(context).hermes;
    // Mention chips under a [MentionChipScope]. flutter_markdown re-parses
    // only when the data changes, so a new roster (a new resolver) gets a
    // new body; the same one is never parsed again on a rebuild.
    final mentions = MentionChipScope.maybeOf(context);
    // A reply also names an agent by its id in inline code (`pi`); the
    // chip builder hands every other code span to the usual one.
    final chips = mentionChipMarkdown(
      mentions,
      source,
      names: true,
      inlineCode: ChatMathInlineBuilder(),
    );
    // File references and citation numbers; nothing is added to a block that
    // holds none, so its parse and its tree stay as they were.
    final inline = chatInlineChipMarkdown(
      source,
      onOpenUrl: (href) => onLinkTap != null
          ? onLinkTap!(href)
          : unawaited(openChatMarkdownLink(context, href)),
    );
    final syntaxes = [...chips.syntaxes, ...inline.syntaxes];
    final body = MarkdownBody(
      // Equal across rebuilds (no re-parse), new with a new roster.
      key: chips.builders.isEmpty ? null : ValueKey((part, mentions)),
      data: source,
      selectable: false,
      // CommonMark conserva los párrafos (líneas en blanco) y trata un salto
      // simple como espacio. Mostrar cada salto interno del modelo partía
      // frases después de paréntesis y hacía la respuesta demasiado estrecha.
      softLineBreak: false,
      onTapLink: (text, href, title) => onLinkTap != null
          ? onLinkTap!(href)
          : openChatMarkdownLink(context, href),
      sizedImageBuilder: (config) => ChatGatedImage(
        uri: config.uri,
        width: config.width,
        height: config.height,
        colors: colors,
      ),
      styleSheet: styleSheet ?? assistantMarkdownStyleSheet(context, source),
      inlineSyntaxes: syntaxes.isEmpty ? null : syntaxes,
      builders: {
        'pre': ChatCodeBlockBuilder(embeds: embeds),
        'code': ChatMathInlineBuilder(),
        ...chips.builders,
        ...inline.builders,
      },
    );
    return chatCitationScoped(
      source: source,
      data: sourcesFrom ?? data,
      onOpen: (linkContext, href) => onLinkTap != null
          ? onLinkTap!(href)
          : unawaited(openChatMarkdownLink(linkContext, href)),
      child: body,
    );
  }
}

/// Hands the code still being written to the code blocks of a live block.
class _LiveCodeScope extends InheritedWidget {
  const _LiveCodeScope({required this.code, required super.child});

  final String code;

  /// Whether [code] is the one being written: what the block shows is what
  /// arrived so far, or that minus the end the normalizer hides (a trailing
  /// marker or backtick run). An earlier closed block whose code happens to
  /// start the live one is not it (REVIEW-T2-A): what is left over has to
  /// be such an end.
  static bool isLive(BuildContext context, String code) {
    final scope = context.dependOnInheritedWidgetOfExactType<_LiveCodeScope>();
    if (scope == null) return false;
    final shown = code.trimRight();
    if (shown.isEmpty || !scope.code.startsWith(shown)) return false;
    return _hiddenEnd.hasMatch(scope.code.substring(shown.length));
  }

  static final RegExp _hiddenEnd = RegExp(r'^\s*[`~*_\-+>#.)\[!\d]*\s*$');

  @override
  bool updateShouldNotify(_LiveCodeScope oldWidget) => code != oldWidget.code;
}

/// Entradas actuales de la caché de resaltado de bloques de código.
int chatCodeHighlightCacheLength() =>
    _CodeBlockWrapperState._highlightCache.length;

/// Esquemas permitidos para un enlace del markdown del chat. Pura (sin I/O)
/// para poder testearla: bloquea `intent://`, `file://`, `tel:` inyectado,
/// etc. — el `href` puede venir de un modelo remoto, no es de confiar sin
/// filtrar. Público para test unitario (`test/chat_markdown_link_test.dart`).
bool isAllowedMarkdownLinkScheme(String? href) {
  const allowedSchemes = {'http', 'https', 'mailto'};
  final uri = href == null ? null : Uri.tryParse(href);
  return uri != null && allowedSchemes.contains(uri.scheme);
}

/// Abre un enlace tocado dentro del markdown del chat (usuario o agente),
/// validando el esquema con [isAllowedMarkdownLinkScheme] antes de lanzarlo.
/// Un enlace `http`/`https` se abre donde diga el ajuste (Ajustes → Chat →
/// «Abrir los enlaces fuera»): por defecto aquí dentro, en el navegador de la
/// app, como desde la 1.4.0; con el ajuste encendido, fuera, en el navegador
/// del teléfono, que es el único con las sesiones de la persona. `mailto:`
/// sigue yendo a la app de correo.
Future<void> openChatMarkdownLink(BuildContext context, String? href) async {
  // A link to a file of the agent's machine opens as the file chip does:
  // in the viewer when the conversation can read it, else its path is copied.
  final fileRef = chatLinkFileRef(href);
  if (fileRef != null) {
    final opener = ChatFileChipScope.maybeOf(context);
    if (opener != null && opener.canOpen(fileRef)) {
      await opener.open(context, fileRef);
    } else {
      await copyChatFilePath(context, fileRef.path);
    }
    return;
  }
  if (!isAllowedMarkdownLinkScheme(href)) {
    debugPrint(
      'Enlace de markdown bloqueado (esquema no permitido: '
      '${Uri.tryParse(href ?? '')?.scheme ?? ''})',
    );
    if (context.mounted) {
      HermesNotice.of(context).showSnackBar(
        SnackBar(
          content: Text(Strings.of(context).chaLinkSchemeBlocked),
          duration: const Duration(seconds: 2),
        ),
        kind: HermesNoticeKind.warning,
      );
    }
    return;
  }
  final uri = Uri.parse(href!);
  // In the app's own browser unless Settings sends them out (Settings → Chat →
  // «Abrir los enlaces fuera»): a WebView has none of the person's logins, and
  // the system browser has none of the chat around it.
  if (!LinkOpeningPrefs.openOutside && openWebLinkInApp(context, uri)) return;
  try {
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (e) {
    debugPrint(
      'No se pudo abrir el enlace de markdown (${uri.scheme}://${uri.host}): '
      '${e.runtimeType}',
    );
  }
}

/// Construye la respuesta del asistente respetando la estructura que escribió el
/// modelo. La ruta compartida por el chat y [AssistantMarkdownView] solo aplica
/// reparaciones sintácticas conservadoras; no inventa títulos, callouts ni chips
/// inline a partir de prosa corriente.
///
/// [markdown] recibe el texto normalizado para un MarkdownBody. [callout] se
/// conserva en la firma por compatibilidad con los hosts existentes, pero los
/// callouts solo podrán volver a la ruta normal con una sintaxis explícita.
List<Widget> buildAssistantAnswerBlocks(
  String answer, {
  required bool isStreaming,
  bool structured = false,
  required Widget Function(String data) markdown,
  required Widget Function(CalloutContentBlock block) callout,
  void Function(String? href)? onLinkTap,
}) {
  // Conserva la estructura escrita por el modelo. Solo normalizamos comandos
  // inequívocos y encabezados Markdown pegados (`##Título`), sin convertir
  // prosa corta, etiquetas con `:` ni líneas sueltas en títulos o listas.
  final protectedAnswer = protectMarkdownMath(answer);
  final enhanced = structured
      ? protectedAnswer
      : prepareAssistantAnswerStructure(protectedAnswer);
  final blocks = enhanced.trim().isEmpty
      ? const <ContentBlock>[]
      : <ContentBlock>[MarkdownContentBlock(enhanced)];
  final widgets = <Widget>[];
  for (var i = 0; i < blocks.length; i++) {
    final b = blocks[i];
    if (widgets.isNotEmpty) widgets.add(const SizedBox(height: 4));
    if (b is MarkdownContentBlock) {
      // El streaming (cierre de vallas/backticks a medias) solo aplica al
      // último bloque, que es el que sigue creciendo.
      final streamingTail = isStreaming && i == blocks.length - 1;
      // Escapa primero los globs de rutas: sus asteriscos son literales y no
      // deben participar en el balanceo visual de énfasis Markdown. Las rutas
      // normales permanecen como texto; solo el backtick explícito crea código.
      final escaped = escapePathGlobs(b.text);
      // Durante el streaming se normalizan también los bloques cerrados para
      // que un delimitador huérfano como `**` no llegue como texto visible. El
      // bloque terminal se pinta tal cual llegó del servidor.
      final data = normalizeStreamingMarkdown(
        escaped,
        isStreaming: streamingTail,
      );
      // Las tablas GFM completas y la lista de fuentes se pintan con un render
      // propio. En streaming, la tabla se pinta desde que hay cabecera y
      // separador (o un esqueleto) y las fuentes cuando están enteras: nunca
      // las barras ni los `[n] https://…` en bruto (ver [splitAnswerTables]).
      widgets.addAll(
        chatAnswerSegmentWidgets(
          data,
          live: streamingTail,
          markdown: markdown,
          onLinkTap: onLinkTap,
        ),
      );
    } else if (b is CalloutContentBlock) {
      widgets.add(callout(b));
    }
  }
  return widgets;
}

/// The widgets of one stretch of Markdown [data]: its text as [markdown]
/// blocks, its tables as [MarkdownTable] (or the frame of one that is still
/// arriving when [live]) and its list of sources as [ChatSourcesList], each
/// separated by 4 dp. One place for the finished reply and the live one, so
/// the second is drawn the way the first ends up.
List<Widget> chatAnswerSegmentWidgets(
  String data, {
  required bool live,
  required Widget Function(String data) markdown,
  void Function(String? href)? onLinkTap,
}) {
  final widgets = <Widget>[];
  var first = true;
  for (final seg in splitAnswerTables(data, live: live)) {
    if (!first) widgets.add(const SizedBox(height: 4));
    first = false;
    switch (seg) {
      case TableSegment(:final rows, live: final arriving):
        widgets.add(
          MarkdownTable(
            rows: rows,
            onLinkTap: onLinkTap,
            minBodyRows: arriving ? kLiveTableMinBodyRows : 0,
          ),
        );
      case TableSkeletonSegment():
        widgets.add(const ChatTableSkeleton());
      case SourcesSegment(:final entries):
        widgets.add(
          ChatSourcesList(
            entries: entries,
            onOpen: onLinkTap == null ? null : (href) => onLinkTap(href),
          ),
        );
      case MarkdownSegment(:final text):
        widgets.add(markdown(text));
    }
  }
  return widgets;
}

/// Body rows a live table keeps room for while its rows arrive.
const int kLiveTableMinBodyRows = 2;

/// Primera fase pura del render del asistente. Separarla permite ejecutarla una
/// sola vez antes de dividir una respuesta larga en hijos virtualizados; la
/// ruta habitual sigue llamándola desde [buildAssistantAnswerBlocks].
String prepareAssistantAnswerStructure(String answer) =>
    enhanceCommandBlocks(tidyAssistantMarkdown(flattenInlineHtml(answer)));

void validateRemoteChatImageTransport(Uri uri) {
  TransportPrivacy.requireAllowed(uri.toString());
}

Uri validateRemoteChatImageRedirect(Uri current, String location) {
  final target = current.resolve(location);
  validateRemoteChatImageTransport(target);
  if (target.origin != current.origin) {
    throw ArgumentError.value(
      target,
      'location',
      'Redirect cross-origin no permitido',
    );
  }
  return target;
}

/// Imagen incrustada en una respuesta del agente. Las imágenes remotas
/// (`http`/`https`) NO se cargan solas — cargarlas automáticamente sería un
/// beacon de IP hacia el host que las sirve, disparado por texto que puede
/// venir de un modelo remoto. Se muestra un placeholder con el dominio y
/// solo se pide la imagen cuando el usuario la toca. Las URIs locales
/// (`data:`/`file:`, si las hubiera) se cargan igual que antes.
/// Why a remote image the user asked for is not shown.
enum _RemoteImageRefusal { tooLarge, notImage, format }

class _RemoteImageRefused implements Exception {
  const _RemoteImageRefused(this.reason);

  final _RemoteImageRefusal reason;
}

class ChatGatedImage extends StatefulWidget {
  final Uri uri;
  final double? width;
  final double? height;
  final HermesThemeColors colors;

  const ChatGatedImage({
    super.key,
    required this.uri,
    required this.colors,
    this.width,
    this.height,
  });

  @override
  State<ChatGatedImage> createState() => _ChatGatedImageState();
}

class _ChatGatedImageState extends State<ChatGatedImage> {
  bool _loadRequested = false;
  bool _loading = false;
  Uint8List? _bytes;

  /// Pixel size read from [_bytes]'s header (M6).
  Size? _headerSize;
  Object? _loadError;
  final Object _heroTag = Object();

  static const int _maxRemoteImageBytes = 20 * 1024 * 1024;

  bool get _isRemote =>
      widget.uri.scheme == 'http' || widget.uri.scheme == 'https';

  Future<void> _loadRemoteImage() async {
    if (_loading) return;
    setState(() {
      _loadRequested = true;
      _loading = true;
      _loadError = null;
    });
    try {
      final client = http.Client();
      try {
        var current = widget.uri;
        http.StreamedResponse? response;
        for (var redirects = 0; redirects <= 5; redirects++) {
          validateRemoteChatImageTransport(current);
          final request = http.Request('GET', current)..followRedirects = false;
          final candidate = await client
              .send(request)
              .timeout(const Duration(seconds: 15));
          if (!candidate.isRedirect) {
            response = candidate;
            break;
          }
          final location = candidate.headers['location'];
          await candidate.stream.listen((_) {}).cancel();
          if (location == null || location.trim().isEmpty || redirects == 5) {
            throw const HttpException('Redirect de imagen no permitido');
          }
          current = validateRemoteChatImageRedirect(current, location);
        }
        if (response == null) {
          throw const HttpException('Demasiados redirects de imagen');
        }
        if (response.statusCode < 200 || response.statusCode >= 300) {
          throw HttpException('HTTP ${response.statusCode}');
        }
        final type = (response.headers['content-type'] ?? '').toLowerCase();
        if (!type.startsWith('image/')) {
          throw const _RemoteImageRefused(_RemoteImageRefusal.notImage);
        }
        final declared = response.contentLength;
        if (declared != null && declared > _maxRemoteImageBytes) {
          throw const _RemoteImageRefused(_RemoteImageRefusal.tooLarge);
        }
        final builder = BytesBuilder(copy: false);
        await for (final chunk in response.stream.timeout(
          const Duration(seconds: 15),
        )) {
          if (builder.length + chunk.length > _maxRemoteImageBytes) {
            throw const _RemoteImageRefused(_RemoteImageRefusal.tooLarge);
          }
          builder.add(chunk);
        }
        final bytes = builder.takeBytes();
        if (!_hasSupportedImageMagic(bytes)) {
          throw const _RemoteImageRefused(_RemoteImageRefusal.format);
        }
        if (!mounted) return;
        final size = imageDimensionsFromHeader(bytes);
        setState(() {
          _bytes = bytes;
          _headerSize = size;
        });
      } finally {
        client.close();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _loadError = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// What the card says about [error] under its retry icon (Desktop says
  /// «Couldn't load {name}.» for a broken image: markdown-text.tsx,
  /// MarkdownImageContent).
  static String _reason(Strings strings, Object error) => switch (error) {
    _RemoteImageRefused(reason: _RemoteImageRefusal.tooLarge) =>
      strings.artThumbTooLarge,
    _RemoteImageRefused(reason: _RemoteImageRefusal.notImage) =>
      strings.artThumbNotImage,
    _RemoteImageRefused(reason: _RemoteImageRefusal.format) =>
      strings.artThumbUndecodable,
    TimeoutException() => strings.artThumbTimedOut,
    _ => strings.artThumbRemote,
  };

  /// The box of a picture that cannot be shown, saying why.
  Widget _failedBox(IconData icon, String reason) {
    final colors = widget.colors;
    return Container(
      key: const ValueKey('chat-gated-image-failed'),
      width: widget.width,
      height: widget.height ?? 80,
      decoration: BoxDecoration(
        color: colors.surfaceVariant,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.divider.withValues(alpha: 0.55)),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: colors.textSecondary, size: 26),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              reason,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: colors.textSecondary),
            ),
          ),
        ],
      ),
    );
  }

  /// M6: until its first frame is decoded the picture holds the box its
  /// header announces, so the reply does not jump when the frame lands.
  Widget _reserveBox(
    BuildContext context,
    Widget child,
    int? frame,
    bool wasSynchronouslyLoaded,
  ) {
    final size = _headerSize;
    if (frame != null ||
        wasSynchronouslyLoaded ||
        size == null ||
        widget.width != null ||
        widget.height != null) {
      return child;
    }
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: size.width),
      child: AspectRatio(aspectRatio: size.width / size.height, child: child),
    );
  }

  static bool _hasSupportedImageMagic(Uint8List bytes) {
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
    return bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50;
  }

  @override
  Widget build(BuildContext context) {
    final colors = widget.colors;
    if (_isRemote && !_loadRequested) {
      final host = widget.uri.host.isNotEmpty
          ? widget.uri.host
          : widget.uri.toString();
      final domain = host.length > 28 ? '${host.substring(0, 28)}…' : host;
      // A-115 (spec 028): la tarjeta "tocar para cargar" expone que es
      // accionable y de dónde viene la imagen (antes TalkBack solo leía el
      // dominio suelto).
      return Semantics(
        button: true,
        label: Strings.of(context).chaLoadImageFrom(domain),
        child: GestureDetector(
          onTap: _loadRemoteImage,
          child: Container(
            width: widget.width,
            height: widget.height ?? 80,
            decoration: BoxDecoration(
              color: colors.surfaceVariant,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: colors.divider.withValues(alpha: 0.55)),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  HIcons.image_outlined,
                  color: colors.textDisabled,
                  size: 26,
                ),
                const SizedBox(height: 4),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    domain,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    // A-112 (spec 028): texto informativo en textSecondary
                    // (textDisabled no llega a 4.5:1).
                    style: TextStyle(fontSize: 10, color: colors.textSecondary),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    final loadError = _loadError;
    if (_isRemote && !_loading && loadError != null) {
      return GestureDetector(
        onTap: _loadRemoteImage,
        child: _failedBox(
          HIcons.refresh_rounded,
          _reason(Strings.of(context), loadError),
        ),
      );
    }
    if (_isRemote && _loading) {
      return Container(
        width: widget.width,
        height: widget.height ?? 80,
        decoration: BoxDecoration(
          color: colors.surfaceVariant,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: colors.divider.withValues(alpha: 0.55)),
        ),
        child: const Center(
          child: SizedBox.square(
            dimension: 24,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    // A-115 (spec 028): anuncia imagen + acción de ampliar para TalkBack.
    final imgLabel = widget.uri.host.isNotEmpty
        ? Strings.of(context).chatImageFromHostTapToEnlarge(widget.uri.host)
        : Strings.of(context).chatImageTapToEnlarge;
    return Semantics(
      image: true,
      button: true,
      label: imgLabel,
      child: GestureDetector(
        onTap: () => showChatImage(
          context,
          imageUrl: widget.uri.toString(),
          imageBytes: _bytes,
          heroTag: _heroTag,
        ),
        child: Hero(
          tag: _heroTag,
          // The viewer is a sheet over the chat: the picture stays in place
          // under it instead of leaving a hole.
          placeholderBuilder: (_, _, child) => child,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: _bytes != null
                ? Image.memory(
                    _bytes!,
                    width: widget.width,
                    height: widget.height,
                    fit: BoxFit.cover,
                    cacheWidth: 1600,
                    frameBuilder: _reserveBox,
                    errorBuilder: (context, _, _) => _failedBox(
                      HIcons.broken_image_outlined,
                      Strings.of(context).artThumbUndecodable,
                    ),
                  )
                : Image.network(
                    widget.uri.toString(),
                    width: widget.width,
                    height: widget.height,
                    fit: BoxFit.cover,
                    cacheWidth: 1600,
                    errorBuilder: (context, error, _) => _failedBox(
                      HIcons.broken_image_outlined,
                      Strings.of(context).artThumbUndecodable,
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

/// Intercepts fenced code blocks so they render inside [_CodeBlockWrapper]
/// (horizontal scroll + copy button). The default `codeblockDecoration`
/// container is still applied by flutter_markdown around the returned widget.
/// Bloque verbatim que el modelo envolvió en ``` pero que es prosa (no código).
/// Se muestra legible y proporcional, con un fondo/borde sutiles para seguir
/// señalando que es un bloque, sin la dureza monoespaciada de un code block.
class _PlainTextBlock extends StatelessWidget {
  final String text;
  const _PlainTextBlock({required this.text});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.hermes;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      decoration: BoxDecoration(
        color: colors.surfaceVariant.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.divider.withValues(alpha: 0.4)),
      ),
      child: Text(
        text,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: colors.textPrimary,
          height: 1.5,
        ),
      ),
    );
  }
}

/// Builder del código en línea que lleva una fórmula (`$...$`): la pinta con
/// el renderizador TeX nativo, dentro del párrafo y sobre su línea base. El
/// resto del código en línea no se toca (devuelve null), salvo el que nombra
/// un archivo o una carpeta, que sale como chip. Si la fórmula no se
/// puede analizar, queda el código tal cual, sin la marca.
class ChatMathInlineBuilder extends MarkdownElementBuilder {
  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final text = element.textContent;
    // Plain inline code stays code, unless it names a file or a folder.
    if (!text.startsWith(kMathInlineMarker)) {
      return chatInlineCodeChip(text, parentStyle);
    }
    final source = text.substring(kMathInlineMarker.length).trim();
    if (tryParseLatex(source) == null) {
      return Text.rich(
        TextSpan(
          text: source,
          style: parentStyle == null
              ? preferredStyle
              : parentStyle.merge(preferredStyle),
        ),
      );
    }
    // A WidgetSpan is merged into the paragraph's own spans, so the formula
    // flows and wraps with the text around it. The paragraph scales inline
    // widgets by the text scale (from this span's font size), so the formula
    // is laid out at the unscaled size.
    return Text.rich(
      TextSpan(
        children: [
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            style: parentStyle,
            child: LatexView(
              source: source,
              style: parentStyle,
              scaleText: false,
            ),
          ),
        ],
      ),
    );
  }
}

/// Fórmula de bloque (valla `math`). Mientras la valla se está escribiendo, o
/// si no se puede analizar, se queda como bloque de código.
class _MathBlock extends StatelessWidget {
  const _MathBlock({required this.code});

  final String code;

  @override
  Widget build(BuildContext context) {
    final source = code.trim();
    if (_LiveCodeScope.isLive(context, code) || tryParseLatex(source) == null) {
      return _CodeBlockWrapper(code: code, lang: null);
    }
    final colors = Theme.of(context).hermes;
    final size = HermesType.reading.fontSize ?? 15.0;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: size * 0.75),
      child: LatexView(
        source: source,
        display: true,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
          color: colors.textPrimary,
          fontSize: size,
        ),
      ),
    );
  }
}

/// Builder de `pre` del chat: árbol de ficheros, prosa o bloque de código.
class ChatCodeBlockBuilder extends MarkdownElementBuilder {
  ChatCodeBlockBuilder({this.embeds = false});

  /// ```svg fences become consent-gated embeds; the code block is the
  /// fallback and exactly what an `off` type shows.
  final bool embeds;

  // Como registramos un builder para `pre`, flutter_markdown enruta el texto
  // interno del code block a ESTE builder vía visitText. El contenido ya lo
  // extraemos del elemento en visitElementAfter, así que aquí devolvemos un
  // widget vacío: si devolviéramos null, el texto se filtraría como inline y
  // dispararía el assert `_inlines.isEmpty` (pantalla rota con código).
  @override
  Widget visitText(md.Text text, TextStyle? preferredStyle) =>
      const SizedBox.shrink();

  @override
  Widget? visitElementAfter(md.Element element, TextStyle? preferredStyle) {
    var code = element.textContent;
    if (code.endsWith('\n')) code = code.substring(0, code.length - 1);
    final lang = _languageOf(element);
    final normalizedLanguage = (lang ?? '').toLowerCase();
    if (normalizedLanguage == kMathFenceLanguage) {
      return _MathBlock(code: code);
    }
    if (normalizedLanguage == 'tree' || normalizedLanguage == 'filetree') {
      final nodes = parseHermesFileTree(code);
      if (nodes != null) return HermesFileTree(nodes: nodes);
    }
    // Vallas sin lenguaje / "text" cuyo contenido NO parece código (un resumen,
    // una nota, una lista que el modelo metió en ```): se muestran como texto
    // legible en vez de caja monoespaciada estilo "log".
    if (_isPlainProse(code, lang)) {
      return _PlainTextBlock(text: code);
    }
    final block = _CodeBlockWrapper(code: code, lang: lang);
    // A2UI prototype (off by default): a finished ```a2ui fence of
    // Console's own catalog is drawn as its card; anything else stays the
    // code block, which is also the fallback.
    if (embeds &&
        normalizedLanguage == kA2uiFenceLanguage &&
        FeatureFlags.instance.a2uiCards) {
      return A2uiFenceView(source: code, fallback: block);
    }
    if (embeds && normalizedLanguage == 'svg') {
      return EmbedCard(svgSource: code, fallback: block);
    }
    // A finished ```mermaid fence is drawn in place; its source stays one
    // tap away in the full screen view, and it is the fallback.
    if (embeds &&
        normalizedLanguage == 'mermaid' &&
        code.trim().isNotEmpty &&
        code.length <= kMermaidMaxChars) {
      return MermaidFencePreview(source: code, fallback: block);
    }
    return block;
  }

  /// Heurística conservadora: solo es "prosa" si NO hay lenguaje real y el
  /// contenido no presenta señales de código/log/tabla (llaves, indentación,
  /// columnas alineadas, prompts de shell, tags…). Ante la duda → código.
  static bool _isPlainProse(String code, String? lang) {
    final l = (lang ?? '').toLowerCase();
    // `markdown`/`md` incluidos: un modelo que envuelve PROSA en ```markdown no
    // debe verse como caja de código. Si el contenido tiene señales de código
    // reales (abajo) se mantiene como bloque; aquí solo lo habilitamos.
    const texty = {'', 'text', 'txt', 'plain', 'plaintext', 'markdown', 'md'};
    if (!texty.contains(l)) return false;
    if (code.trim().isEmpty) return false;
    final codeSignals = RegExp(
      r'[{};\t\u2500-\u257F]|=>|=&|\|\||&&|</?[a-zA-Z]|^\s*[#$>]\s',
      multiLine: true,
    );
    for (final line in code.split('\n')) {
      if (codeSignals.hasMatch(line)) return false;
      if (RegExp(r'^\s{2,}\S').hasMatch(line)) return false; // indentación
      if (RegExp(r'\S {2,}\S').hasMatch(line.trimRight())) {
        return false; // columnas alineadas (tablas ascii / logs)
      }
      if (line.split('|').length > 2) return false; // tabla con pipes
    }
    return true;
  }

  /// Infiere el lenguaje del bloque a partir de la clase `language-xxx` que
  /// flutter_markdown pone en el `<code>` hijo del `<pre>` (```python, etc.).
  static String? _languageOf(md.Element pre) {
    final children = pre.children;
    if (children == null) return null;
    for (final child in children) {
      if (child is md.Element && child.tag == 'code') {
        final cls = child.attributes['class'];
        if (cls != null && cls.startsWith('language-')) {
          return cls.substring('language-'.length);
        }
      }
    }
    return null;
  }
}

/// Monospace family of chat code. Bundled (SIL OFL) so every phone gets the
/// same advances: Android's system `monospace` has no box-drawing glyphs and
/// borrowed them from a full-width fallback, which broke trees and diagrams.
const String kChatCodeFontFamily = HermesType.monoFamily;

/// Tab stops of chat code, in columns.
const int kChatCodeTabWidth = 4;

/// Lines shown before a long block collapses behind "Show all".
const int kChatCodeCollapsedLines = 18;

/// Blocks with more lines than this get a line-number gutter.
const int kChatCodeGutterAfterLines = 5;

/// Expands tabs to the next [kChatCodeTabWidth] stop and drops `\r`, so the
/// painted columns match what an editor shows. Copy keeps the original text.
String expandChatCodeTabs(String code) {
  if (!code.contains('\t') && !code.contains('\r')) return code;
  final out = StringBuffer();
  var column = 0;
  for (final rune in code.runes) {
    if (rune == 0x0D) continue;
    if (rune == 0x0A) {
      out.writeCharCode(rune);
      column = 0;
    } else if (rune == 0x09) {
      final pad = kChatCodeTabWidth - column % kChatCodeTabWidth;
      out.write(' ' * pad);
      column += pad;
    } else {
      out.writeCharCode(rune);
      column++;
    }
  }
  return out.toString();
}

/// Text style of chat code. Every metric that could shift a column is pinned:
/// no inherited letter/word spacing, weight or ligatures, tabular figures.
TextStyle chatCodeTextStyle(Color color, {double fontSize = 13}) => TextStyle(
  fontFamily: kChatCodeFontFamily,
  fontFamilyFallback: const ['monospace'],
  fontSize: fontSize,
  height: 1.45,
  leadingDistribution: TextLeadingDistribution.even,
  letterSpacing: 0,
  wordSpacing: 0,
  fontWeight: FontWeight.w400,
  fontStyle: FontStyle.normal,
  decoration: TextDecoration.none,
  fontFeatures: const [
    FontFeature.tabularFigures(),
    FontFeature.disable('liga'),
    FontFeature.disable('calt'),
  ],
  color: color,
);

/// One line box for every line, whatever font draws an emoji or CJK glyph.
const StrutStyle kChatCodeStrut = StrutStyle(
  fontFamily: kChatCodeFontFamily,
  fontFamilyFallback: ['monospace'],
  fontSize: 13,
  height: 1.45,
  leadingDistribution: TextLeadingDistribution.even,
  forceStrutHeight: true,
);

class _CodeBlockWrapper extends StatefulWidget {
  final String code;

  /// Lenguaje inferido del bloque (p. ej. `python`, `bash`), o null.
  final String? lang;

  const _CodeBlockWrapper({required this.code, this.lang});

  @override
  State<_CodeBlockWrapper> createState() => _CodeBlockWrapperState();
}

/// A highlighted run: text plus the hljs class that styles it.
typedef _CodeRun = ({String text, String? cls});

class _CodeBlockWrapperState extends State<_CodeBlockWrapper> {
  static const int _maxSyntaxHighlightChars = 16000;
  static const int _maxHighlightCacheEntries = 32;
  // Claves y runs son código de conversaciones privadas: se vacía con los
  // cambios de autoridad (borrar conexión, revocar keys, cambiar perfil).
  // Guarda clases hljs, no colores: el color sale del tema en cada build.
  static final LinkedHashMap<(String, String), List<_CodeRun>?>
  _highlightCache = _createHighlightCache();

  static LinkedHashMap<(String, String), List<_CodeRun>?>
  _createHighlightCache() {
    // ignore: prefer_collection_literals
    final cache = LinkedHashMap<(String, String), List<_CodeRun>?>();
    PrivateRenderCaches.register(cache.clear);
    return cache;
  }

  bool _copied = false;
  bool _expanded = false;
  Timer? _resetTimer;

  void _copy() {
    Clipboard.setData(ClipboardData(text: widget.code));
    HermesHaptics.selection();
    _resetTimer?.cancel();
    setState(() => _copied = true);
    _resetTimer = Timer(const Duration(milliseconds: 800), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  /// Full-screen reading: wrap, code size, find and copy of the exact block.
  void _openInViewer() {
    final raw = widget.lang?.toLowerCase().trim() ?? '';
    final language = raw.isEmpty ? null : (_langAliases[raw] ?? raw);
    final bytes = Uint8List.fromList(utf8.encode(widget.code));
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => ArtifactViewerScreen(
            name: Strings.of(context).mc1215CodeTitle(_languageLabel),
            mimeType: 'text/plain',
            loadBytes: () async => bytes,
            highlightLanguage: language,
          ),
        ),
      ),
    );
  }

  /// ```diff / ```patch fences reuse the tool cards' diff renderer, so
  /// removed lines read red instead of hljs's grey `deletion`.
  bool get _isDiff {
    final l = widget.lang?.toLowerCase().trim();
    return l == 'diff' || l == 'patch';
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final strings = Strings.of(context);
    final surface = colors.surfaceVariant;

    final Widget body;
    Widget? footer;
    if (_isDiff) {
      body = FileDiffBody(diff: widget.code);
    } else {
      final display = expandChatCodeTabs(widget.code);
      final lineCount = '\n'.allMatches(display).length + 1;
      // F1: the code being written is plain and whole; it is highlighted
      // (and may fold) once its fence closes.
      final live = _LiveCodeScope.isLive(context, widget.code);
      final collapsible = !live && lineCount > kChatCodeCollapsedLines;
      final collapsed = collapsible && !_expanded;
      final visibleLines = collapsed ? kChatCodeCollapsedLines : lineCount;
      final visibleChars = collapsed
          ? _offsetOfLine(display, kChatCodeCollapsedLines) - 1
          : display.length;
      final base = chatCodeTextStyle(colors.textPrimary);
      final runs = live ? null : _highlightRuns(display);
      final Widget codeText = Text.rich(
        TextSpan(
          children: runs == null
              ? [TextSpan(text: display.substring(0, visibleChars))]
              : _spansFor(runs, visibleChars, colors, surface),
        ),
        key: const ValueKey('chat-code-text'),
        style: base,
        strutStyle: kChatCodeStrut,
        softWrap: false,
      );
      final gutter = lineCount > kChatCodeGutterAfterLines;
      body = Stack(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (gutter)
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 2, 0, 14),
                  // Fuera de la selección: copiar un trozo no arrastra números.
                  child: SelectionContainer.disabled(
                    child: Text(
                      [for (var i = 1; i <= visibleLines; i++) '$i'].join('\n'),
                      key: const ValueKey('chat-code-gutter'),
                      textAlign: TextAlign.right,
                      strutStyle: kChatCodeStrut,
                      softWrap: false,
                      style: base.copyWith(
                        color: colors.textSecondary.withValues(alpha: 0.6),
                      ),
                    ),
                  ),
                ),
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: EdgeInsets.fromLTRB(gutter ? 12 : 16, 2, 16, 14),
                  child: codeText,
                ),
              ),
            ],
          ),
          if (collapsed)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 40,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [surface.withValues(alpha: 0), surface],
                    ),
                  ),
                ),
              ),
            ),
        ],
      );
      if (collapsible) {
        footer = InkWell(
          key: const ValueKey('chat-code-expand'),
          onTap: () => setState(() => _expanded = !_expanded),
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(color: colors.divider.withValues(alpha: 0.35)),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    _expanded
                        ? strings.cb1215ShowLess
                        : strings.cb1215ShowAllLines(lineCount),
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: colors.accent,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  _expanded
                      ? HIcons.keyboard_arrow_up_rounded
                      : HIcons.keyboard_arrow_down_rounded,
                  size: 18,
                  color: colors.accent,
                ),
              ],
            ),
          ),
        );
      }
    }

    // Cabecera de una fila: lenguaje + abrir en el visor + copiar (iconos).
    final Widget header = Padding(
      padding: const EdgeInsets.only(left: 16, right: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              _languageLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.2,
                color: colors.textSecondary,
              ),
            ),
          ),
          // Objetivos táctiles de 48dp en cualquier densidad del tema.
          SizedBox.square(
            dimension: 48,
            child: IconButton(
              key: const ValueKey('chat-code-open-viewer'),
              tooltip: strings.mc1215OpenInViewer,
              onPressed: _openInViewer,
              iconSize: 17,
              color: colors.textSecondary,
              icon: const Icon(HIcons.open_in_full_rounded),
            ),
          ),
          SizedBox.square(
            dimension: 48,
            child: IconButton(
              key: const ValueKey('chat-code-copy'),
              tooltip: _copied
                  ? strings.chaCodeCopied
                  : strings.chaCodeCopyTooltip,
              onPressed: _copy,
              iconSize: 17,
              icon: AnimatedSwitcher(
                duration: const Duration(milliseconds: 150),
                transitionBuilder: (child, anim) =>
                    ScaleTransition(scale: anim, child: child),
                child: Icon(
                  _copied ? HIcons.check : HIcons.content_copy,
                  key: ValueKey<bool>(_copied),
                  color: _copied ? colors.accent : colors.textSecondary,
                ),
              ),
            ),
          ),
        ],
      ),
    );

    // El código nunca se refleja dentro de un mensaje RTL.
    return Directionality(
      textDirection: TextDirection.ltr,
      child: SizedBox(
        key: const ValueKey('chat-code-block'),
        width: double.infinity,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.divider.withValues(alpha: 0.35)),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: ColoredBox(
              color: surface,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [header, body, ?footer],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Offset just past the [n]-th newline (start of line n, 0-based).
  static int _offsetOfLine(String text, int n) {
    var offset = 0;
    for (var i = 0; i < n; i++) {
      final next = text.indexOf('\n', offset);
      if (next < 0) return text.length + 1;
      offset = next + 1;
    }
    return offset;
  }

  /// Etiqueta legible del lenguaje para la cabecera. Sin lenguaje declarado
  /// muestra "texto"/"text" (no inventa nada).
  String get _languageLabel {
    final raw = widget.lang?.trim();
    if (raw == null || raw.isEmpty) return Strings.of(context).cb1215PlainCode;
    return raw.toLowerCase();
  }

  // ── Syntax highlighting (paquete `highlight`) ──────────────────────────────
  //
  // Alias de lenguajes markdown comunes → ids registrados en `highlight`.
  static const Map<String, String> _langAliases = {
    'sh': 'bash',
    'shell': 'bash',
    'zsh': 'bash',
    'console': 'bash',
    'js': 'javascript',
    'ts': 'typescript',
    'py': 'python',
    'yml': 'yaml',
    'html': 'xml',
    'c++': 'cpp',
    'rs': 'rust',
    'kt': 'kotlin',
  };

  /// Runs resaltados del código ya expandido, o null si no hay lenguaje
  /// inferible o el parser falla (se cae a texto plano sin romper el render).
  List<_CodeRun>? _highlightRuns(String display) {
    final raw = widget.lang;
    if (raw == null) return null;
    final lang =
        _langAliases[raw.toLowerCase().trim()] ?? raw.toLowerCase().trim();
    if (lang.isEmpty) return null;
    // highlight.parse es síncrono. En un bloque enorme el color no compensa
    // bloquear el hilo UI; se conserva el código completo como texto mono.
    if (display.length > _maxSyntaxHighlightChars) return null;
    final key = (lang, display);
    if (_highlightCache.containsKey(key)) {
      final cached = _highlightCache.remove(key);
      _highlightCache[key] = cached;
      return cached;
    }
    List<_CodeRun>? runs;
    try {
      ChatStreamTrace.mark(ChatStreamPoint.highlight, chars: display.length);
      final result = highlight.parse(display, language: lang);
      final nodes = result.nodes;
      if (nodes != null && nodes.isNotEmpty) {
        runs = <_CodeRun>[];
        _flatten(nodes, null, runs);
      }
    } catch (_) {}
    _highlightCache[key] = runs;
    while (_highlightCache.length > _maxHighlightCacheEntries) {
      _highlightCache.remove(_highlightCache.keys.first);
    }
    return runs;
  }

  static void _flatten(List<Node> nodes, String? cls, List<_CodeRun> out) {
    for (final n in nodes) {
      final own = n.className ?? cls;
      final children = n.children;
      if (n.value != null) {
        out.add((text: n.value!, cls: own));
      } else if (children != null && children.isNotEmpty) {
        _flatten(children, own, out);
      }
    }
  }

  /// Spans of the first [limit] characters, coloured from the theme.
  static List<TextSpan> _spansFor(
    List<_CodeRun> runs,
    int limit,
    HermesThemeColors colors,
    Color background,
  ) {
    final palette = _CodePalette(colors, background);
    final out = <TextSpan>[];
    var used = 0;
    for (final run in runs) {
      if (used >= limit) break;
      final take = math.min(run.text.length, limit - used);
      final color = palette.colorFor(run.cls);
      out.add(
        TextSpan(
          text: take == run.text.length
              ? run.text
              : run.text.substring(0, take),
          style: color == null ? null : TextStyle(color: color),
        ),
      );
      used += take;
    }
    return out;
  }
}

/// Restrained syntax colours from the app theme: three roles on top of the
/// text colour (keywords, literals, comments), each nudged toward the text
/// colour until it reads at 4.5:1 on the block surface in every theme.
class _CodePalette {
  _CodePalette(HermesThemeColors colors, Color background)
    : keyword = _readable(colors.accent, colors.textPrimary, background),
      literal = _readable(colors.secondary, colors.textPrimary, background),
      comment = _readable(colors.textSecondary, colors.textPrimary, background);

  final Color keyword;
  final Color literal;
  final Color comment;

  Color? colorFor(String? cls) {
    switch (cls) {
      case 'keyword':
      case 'built_in':
      case 'literal':
      case 'type':
      case 'meta':
      case 'meta-keyword':
      case 'selector-tag':
        return keyword;
      case 'string':
      case 'regexp':
      case 'symbol':
      case 'template-string':
      case 'number':
      case 'addition':
      case 'attr':
      case 'attribute':
        return literal;
      case 'comment':
      case 'quote':
      case 'deletion':
        return comment;
      default:
        return null; // hereda el color de texto
    }
  }

  static double _contrast(Color a, Color b) {
    final la = a.computeLuminance(), lb = b.computeLuminance();
    return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
  }

  static Color _readable(Color tint, Color text, Color background) {
    for (var t = 0.0; t <= 1.0; t += 0.1) {
      final c = Color.lerp(tint, text, t)!;
      if (_contrast(c, background) >= 4.5) return c;
    }
    return text;
  }
}

/// A line that could start an ordered list item (in a quote or nested
/// too). Text without one has no ordinal to measure, so it is not parsed.
/// A false match only costs the parse it would have cost anyway.
final RegExp _orderedListMarker = RegExp(
  r'^[ \t>]*\d{1,9}[.)](?:[ \t]|$)',
  multiLine: true,
);

/// Measured indents by text and style: the same reply built again (a
/// rebuild, the live tail, scrolling back) is not parsed again.
final LinkedHashMap<String, double> _listIndentCache = LinkedHashMap();
const int _listIndentCacheSize = 256;

/// How many times the list indent parsed a document (tests).
@visibleForTesting
int debugAssistantListIndentParses = 0;

@visibleForTesting
void debugClearAssistantListIndentCache() {
  _listIndentCache.clear();
  debugAssistantListIndentParses = 0;
}

// flutter_markdown constrains the marker to listIndent (padding is separate).
// Measure the rendered ordinals, including CommonMark's implicit increments,
// rather than guessing a fixed gutter or suppressing wrapping/clipping.
double _assistantListIndent(
  BuildContext context,
  String data,
  TextStyle style,
) {
  final scaler = MediaQuery.textScalerOf(context);
  final direction = Directionality.of(context);
  final ordered = _orderedListMarker.hasMatch(data);
  // Without an ordinal only the bullet counts, whatever the text.
  final key = [
    ordered ? '${data.length}:${data.hashCode}' : '-',
    style.hashCode,
    scaler,
    direction.name,
  ].join('|');
  final cached = _listIndentCache.remove(key);
  if (cached != null) {
    _listIndentCache[key] = cached;
    return cached;
  }
  final width = _measureAssistantListIndent(
    data,
    style,
    scaler,
    direction,
    ordered: ordered,
  );
  _listIndentCache[key] = width;
  if (_listIndentCache.length > _listIndentCacheSize) {
    _listIndentCache.remove(_listIndentCache.keys.first);
  }
  return width;
}

double _measureAssistantListIndent(
  String data,
  TextStyle style,
  TextScaler scaler,
  TextDirection direction, {
  required bool ordered,
}) {
  var width = 16.0;
  final painter = TextPainter(textDirection: direction, textScaler: scaler);
  void measure(String marker) {
    painter.text = TextSpan(text: marker, style: style);
    painter.layout();
    width = math.max(width, painter.width.ceilToDouble());
  }

  void visit(md.Node node) {
    if (node is! md.Element) return;
    if (node.tag == 'ol') {
      var ordinal = int.tryParse(node.attributes['start'] ?? '') ?? 1;
      for (final child in node.children ?? const <md.Node>[]) {
        if (child is md.Element && child.tag == 'li') {
          measure('${ordinal++}.');
        }
      }
    }
    for (final child in node.children ?? const <md.Node>[]) {
      visit(child);
    }
  }

  try {
    measure('•');
    if (!ordered) return width;
    debugAssistantListIndentParses++;
    for (final node in md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
    ).parseLines(data.split('\n'))) {
      visit(node);
    }
    return width;
  } finally {
    painter.dispose();
  }
}

/// Hoja de estilo del Markdown del asistente en el chat principal. [data] se
/// usa para medir el sangrado de las listas ordenadas.
MarkdownStyleSheet assistantMarkdownStyleSheet(
  BuildContext context,
  String data,
) {
  final theme = Theme.of(context);
  final colors = theme.hermes;
  // Links use the theme's contrast colour, lifted (only when needed) to AA
  // on every surface a reply can sit on.
  final link = ThemeContrast.adjustForContrast(colors.secondary, [
    colors.background,
    colors.surface,
    colors.surfaceVariant,
  ], minimum: 4.5);
  // The chat's reading size (the owner, 1.4.0: 15, line 1.5), one token.
  final listBullet = (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
    fontSize: HermesType.reading.fontSize,
    height: HermesType.reading.height,
    color: colors.textPrimary,
  );
  return MarkdownStyleSheet(
    p: theme.textTheme.bodyMedium?.copyWith(
      color: colors.textPrimary,
      fontSize: HermesType.reading.fontSize,
      height: HermesType.reading.height,
    ),
    blockSpacing: 10,
    pPadding: const EdgeInsets.only(bottom: 2),
    // Código inline: píldora sutil en la misma familia mono que los bloques;
    // sin `height` propio, hereda la línea del párrafo y no la hace saltar.
    code: TextStyle(
      backgroundColor: colors.surfaceVariant.withValues(alpha: 0.85),
      fontFamily: kChatCodeFontFamily,
      fontFamilyFallback: const ['monospace'],
      fontSize: 13,
      letterSpacing: 0,
      // Opaque ink: at 92% it fell under AA on low-contrast skins.
      color: colors.textPrimary,
    ),
    // Sin borde: un borde aquí encoge el bloque 1px por lado; el bloque de
    // código pinta el suyo encima y queda a ras del mensaje.
    codeblockDecoration: BoxDecoration(
      color: colors.surfaceVariant,
      borderRadius: BorderRadius.circular(12),
    ),
    // El padding interno lo gestiona _CodeBlockWrapper (necesita que la
    // cabecera de lenguaje quede a ras del borde); aquí lo anulamos.
    codeblockPadding: EdgeInsets.zero,
    // Enlaces en el color de contraste del tema (como en el resto de la app).
    a: TextStyle(
      color: link,
      decoration: TextDecoration.underline,
      decorationColor: link.withValues(alpha: 0.5),
    ),
    // Jerarquía compacta para móvil: los encabezados deben ordenar la respuesta
    // sin convertirse en carteles ni romper la densidad del chat.
    h1: theme.textTheme.titleLarge?.copyWith(
      color: colors.textPrimary,
      fontSize: 18,
      height: 1.32,
      fontWeight: FontWeight.w700,
    ),
    h2: theme.textTheme.titleMedium?.copyWith(
      color: colors.textPrimary,
      fontSize: 16.5,
      height: 1.35,
      fontWeight: FontWeight.w700,
    ),
    h3: theme.textTheme.bodyLarge?.copyWith(
      color: colors.textPrimary,
      fontSize: 15.5,
      height: 1.4,
      fontWeight: FontWeight.w600,
    ),
    h4: theme.textTheme.bodyLarge?.copyWith(
      color: colors.textPrimary,
      fontSize: 15,
      height: 1.45,
      fontWeight: FontWeight.w600,
    ),
    h5: theme.textTheme.bodyMedium?.copyWith(
      color: colors.textPrimary,
      fontSize: 15,
      height: 1.45,
      fontWeight: FontWeight.w600,
    ),
    h6: theme.textTheme.bodyMedium?.copyWith(
      color: colors.textPrimary,
      fontSize: 15,
      height: 1.45,
      fontWeight: FontWeight.w600,
    ),
    h1Padding: const EdgeInsets.only(top: 11, bottom: 3),
    h2Padding: const EdgeInsets.only(top: 10, bottom: 3),
    h3Padding: const EdgeInsets.only(top: 8, bottom: 2),
    h4Padding: const EdgeInsets.only(top: 8, bottom: 2),
    h5Padding: const EdgeInsets.only(top: 7, bottom: 2),
    h6Padding: const EdgeInsets.only(top: 7, bottom: 2),
    blockquote: TextStyle(
      color: colors.textSecondary,
      fontStyle: FontStyle.italic,
    ),
    blockquoteDecoration: BoxDecoration(
      border: Border(
        left: BorderSide(
          color: colors.divider.withValues(alpha: 0.65),
          width: 2,
        ),
      ),
    ),
    blockquotePadding: const EdgeInsets.fromLTRB(10, 2, 0, 2),
    listIndent: _assistantListIndent(context, data, listBullet),
    listBulletPadding: const EdgeInsets.only(right: 6),
    listBullet: listBullet,
    // Tablas legibles: bordes sutiles, cabecera marcada y celdas con aire.
    tableHead: theme.textTheme.bodyMedium?.copyWith(
      color: colors.textPrimary,
      fontWeight: FontWeight.w700,
    ),
    tableBody: theme.textTheme.bodyMedium?.copyWith(color: colors.textPrimary),
    tableBorder: TableBorder.all(
      color: colors.divider.withValues(alpha: 0.45),
      width: 1,
    ),
    // Ajusta cada columna a su contenido en vez de comprimirlas por igual; con
    // anchos intrínsecos flutter_markdown envuelve la tabla en scroll
    // horizontal, así una tabla ancha se desplaza en lugar de partir el texto
    // letra a letra en pantallas estrechas.
    tableColumnWidth: const IntrinsicColumnWidth(),
    tableCellsPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    tableCellsDecoration: BoxDecoration(
      color: colors.surfaceVariant.withValues(alpha: 0.25),
    ),
    // El énfasis hereda tamaño y color del bloque. Así una palabra en negrita
    // dentro de un heading no fragmenta visualmente el título.
    em: const TextStyle(fontStyle: FontStyle.italic),
    strong: const TextStyle(fontWeight: FontWeight.w700),
  );
}
