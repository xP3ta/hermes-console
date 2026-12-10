import 'package:hermes_android/core/design/hicons.dart';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../utils/external_link_labels.dart';
import 'link_brand_glyphs.dart';
import 'provider_logo.dart' show ProviderGlyphPainter, parseSvgPathData;

/// Hermes Desktop `resolveBrandIcon` (`lib/brand-icon.ts`): the Simple Icons
/// slug of [hostname], walking its suffixes so a subdomain inherits its
/// parent's mark (`api.github.com` → `github.com`). The longest match wins
/// (`docs.google.com` beats `google.com`); the bare TLD is never tested.
String? resolveLinkBrandSlug(String hostname) {
  var host = hostname.trim().toLowerCase();
  if (host.startsWith('www.')) host = host.substring(4);
  if (!host.contains('.')) return null;
  final parts = host.split('.');
  for (var i = 0; i < parts.length - 1; i++) {
    final slug = linkBrandHostSlugs[parts.sublist(i).join('.')];
    if (slug != null) return slug;
  }
  return null;
}

/// Services whose bundled mark stands for a connected app, a Git forge or a
/// tool server of exactly that name. A short list on purpose: a server its
/// owner called `go` or `x` is not that brand.
const Set<String> serviceBrandSlugs = {
  'asana', 'atlassian', 'bitbucket', 'circleci', 'cloudflare', 'codecov', //
  'confluence', 'datadog', 'digitalocean', 'discord', 'dropbox', 'figma',
  'firebase', 'github', 'gitlab', 'gmail', 'googledocs', 'googledrive',
  'googlemaps', 'grafana', 'huggingface', 'jira', 'linear', 'miro',
  'mongodb', 'netlify', 'notion', 'paypal', 'postman', 'sentry', 'shopify',
  'snyk', 'stripe', 'supabase', 'telegram', 'trello', 'vercel', 'webflow',
  'wordpress', 'youtube', 'zoom',
};

/// The bundled mark of the service called [name] (`google_drive`, `Sentry`),
/// or null when none is bundled: the caller shows initials then.
String? serviceBrandSlug(String name) {
  final slug = name.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');
  return serviceBrandSlugs.contains(slug) ? slug : null;
}

final Map<String, ui.Path> _glyphCache = {};

ui.Path _brandPath(String slug, String data) =>
    _glyphCache.putIfAbsent(slug, () => parseSvgPathData(data));

/// The bundled glyph of a service ([serviceBrandSlug]) in one theme [color].
/// Nothing is fetched to draw it.
class ServiceBrandIcon extends StatelessWidget {
  const ServiceBrandIcon({
    required this.slug,
    required this.color,
    this.size = 18,
    super.key,
  });

  final String slug;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final data = linkBrandGlyphPaths[slug];
    if (data == null) return SizedBox.square(dimension: size);
    return SizedBox.square(
      key: ValueKey('service-brand-$slug'),
      dimension: size,
      child: CustomPaint(
        painter: ProviderGlyphPainter(
          path: _brandPath(slug, data),
          color: color,
        ),
      ),
    );
  }
}

/// The brand glyph of [url]'s host in one theme [color], or the generic link
/// icon when Desktop has no mark for it. Drawn from bundled path data: never
/// a favicon request.
class LinkBrandIcon extends StatelessWidget {
  const LinkBrandIcon({
    required this.url,
    required this.color,
    this.size = 18,
    super.key,
  });

  final String url;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final slug = resolveLinkBrandSlug(shortHostLabel(url));
    final data = slug == null ? null : linkBrandGlyphPaths[slug];
    if (slug == null || data == null) {
      return Icon(HIcons.link_rounded, size: size, color: color);
    }
    final path = _brandPath(slug, data);
    return SizedBox.square(
      key: ValueKey('link-brand-$slug'),
      dimension: size,
      child: CustomPaint(
        painter: ProviderGlyphPainter(path: path, color: color),
      ),
    );
  }
}
