// SPDX-License-Identifier: GPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 Hermes Console contributors
//
// A2UI prototype (FeatureFlags.a2uiCards, off): Console's own catalog. The
// agent's payload is not trusted, so the catalog is the whole attack surface:
// one component, no functions (no `openUrl`), nothing from the basic catalog
// (whose Image/Video fetch on their own). A NoticiaCard fetches nothing by
// itself: its image waits for a tap ([ChatGatedImage]) and its source opens
// only on a tap, through the chat's link filter.
import 'dart:async';

import 'package:a2ui_core/a2ui_core.dart';
import 'package:a2ui_flutter/a2ui_flutter.dart';
import 'package:flutter/material.dart';
import 'package:json_schema_builder/json_schema_builder.dart';

import '../../../design/tokens.dart';
import '../../../theme/app_theme.dart';
import '../chat_markdown_body.dart'
    show ChatGatedImage, openChatMarkdownLink;
import '../../../utils/chat_inline_refs.dart' show chatUrlDomain;

/// Id of Console's own A2UI catalog. Never fetched: only compared with the
/// `catalogId` a payload names.
const String kConsoleA2uiCatalogId =
    'https://hermes-console.invalid/a2ui/catalogs/console/v1';

/// Largest ```a2ui fence that is processed at all.
const int kA2uiMaxFenceChars = 16 * 1024;

/// The one component of the prototype's catalog.
const String kNoticiaCardComponent = 'NoticiaCard';

/// An http(s) address with a host: the only kind a card links or loads.
Uri? a2uiHttpUri(String? raw) {
  if (raw == null) return null;
  final uri = Uri.tryParse(raw.trim());
  if (uri == null || uri.host.isEmpty) return null;
  if (uri.scheme != 'http' && uri.scheme != 'https') return null;
  return uri;
}

final ComponentImplementation _noticiaCard = ComponentImplementation(
  name: kNoticiaCardComponent,
  schema: S.object(
    description:
        'A news item: headline, one-paragraph summary, outlet and link. '
        'The optional image is a photo URL the reader may choose to load.',
    properties: {
      'titular': S.string(minLength: 1, maxLength: 300),
      'resumen': S.string(minLength: 1, maxLength: 2000),
      'medio': S.string(minLength: 1, maxLength: 120),
      'url': S.string(maxLength: 2048, pattern: r'^https?://[^\s]+$'),
      'imagen': S.string(maxLength: 2048),
    },
    required: const ['titular', 'resumen', 'medio', 'url'],
  ),
  builder: (context, node, props, buildChild) => A2uiNoticiaCard(
    titular: props.string('titular') ?? '',
    resumen: props.string('resumen') ?? '',
    medio: props.string('medio') ?? '',
    url: a2uiHttpUri(props.string('url')),
    imagen: a2uiHttpUri(props.string('imagen')),
  ),
);

/// Console's catalog: [kNoticiaCardComponent] only, and no function.
CatalogImplementation consoleA2uiCatalog() => CatalogImplementation(
  id: kConsoleA2uiCatalogId,
  components: [_noticiaCard],
  protocolVersion: A2uiProtocolVersion.v1_0,
  title: 'Hermes Console',
  description: 'Native cards Console draws inside a chat reply.',
);

/// The card a NoticiaCard draws: headline, summary, outlet · domain and,
/// when given, an image that loads on a tap. The whole card opens [url] on a
/// tap, through [openChatMarkdownLink] (scheme filter, in-app browser).
class A2uiNoticiaCard extends StatelessWidget {
  const A2uiNoticiaCard({
    super.key = const ValueKey('a2ui-noticia-card'),
    required this.titular,
    required this.resumen,
    required this.medio,
    required this.url,
    this.imagen,
  });

  final String titular;
  final String resumen;
  final String medio;

  /// Null when the payload's address is not http(s): no tap then.
  final Uri? url;
  final Uri? imagen;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final textTheme = Theme.of(context).textTheme;
    final link = url;
    final domain = link == null ? '' : chatUrlDomain(link.toString());
    final source = [
      if (medio.trim().isNotEmpty) medio.trim(),
      if (domain.isNotEmpty && domain != medio.trim()) domain,
    ].join(' · ');
    final image = imagen;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Material(
        color: colors.surfaceVariant,
        borderRadius: BorderRadius.circular(HermesRadius.row),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: link == null
              ? null
              : () => unawaited(openChatMarkdownLink(context, link.toString())),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (image != null) ...[
                  ChatGatedImage(uri: image, colors: colors),
                  const SizedBox(height: 8),
                ],
                Text(
                  titular,
                  style: textTheme.titleSmall?.copyWith(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (resumen.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    resumen,
                    style: textTheme.bodyMedium?.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                ],
                if (source.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    source,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.labelSmall?.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
