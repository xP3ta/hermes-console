// A connector's mark, resolved as Hermes Desktop resolves it
// (`components/ui/connector-logo.tsx`, `lib/mcp-brands.tsx`): the curated
// brand glyph first, then the vendor's own icon for a managed app
// (`logos.composio.dev`, [loadVendorIcon]), then a neutral glyph where
// Desktop draws a monogram (no letters standing in for a brand). Desktop's
// favicon rung is left out: the app never asks other sites for theirs. The
// mark stands bare, with no tile behind it.
library;

import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../theme/connectors_tokens.dart';
import '../design/hicons.dart';
import '../widgets/connector_brand_glyphs.dart';
import '../widgets/link_brand_glyphs.dart';
import '../widgets/provider_logo.dart'
    show ProviderGlyphPainter, parseSvgPathData;
import 'connector_vendor_icon.dart';

String _squash(String value) =>
    value.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');

/// Desktop `brandFor`: the Simple Icons slug of the connector called
/// [name] (`unreal-engine`, `Unreal Engine`, `github-mcp`), or null.
String? connectorBrandSlug(String name) {
  final target = _squash(name);
  if (target.isEmpty) return null;
  for (final entry in connectorBrandSlugs.entries) {
    if (_squash(entry.key) == target) return entry.value;
  }
  for (final entry in connectorBrandSlugs.entries) {
    if (target.contains(_squash(entry.key))) return entry.value;
  }
  return null;
}

String? _glyphData(String slug) =>
    connectorBrandGlyphPaths[slug] ?? linkBrandGlyphPaths[slug];

final Map<String, ui.Path> _paths = {};

/// What a bundled brand glyph fills of the logo's square: the same area as
/// an agent's mark in Hilos (`workMarkGlyphScale`).
const double connectorLogoGlyphScale = 0.75;

class ConnectorLogo extends StatefulWidget {
  const ConnectorLogo({
    required this.name,
    required this.title,
    this.managed = false,
    this.size = HermesConnectors.logo,
    super.key,
  });

  /// The slug or server name the brand is matched on.
  final String name;

  /// What the screen reader says.
  final String title;

  /// A Nous managed app: its vendor icon may be read.
  final bool managed;
  final double size;

  @override
  State<ConnectorLogo> createState() => _ConnectorLogoState();
}

class _ConnectorLogoState extends State<ConnectorLogo> {
  VendorIcon? _icon;

  String? get _brand => connectorBrandSlug(widget.name);

  @override
  void initState() {
    super.initState();
    _ask();
  }

  @override
  void didUpdateWidget(ConnectorLogo old) {
    super.didUpdateWidget(old);
    if (old.name != widget.name || old.managed != widget.managed) {
      _icon = null;
      _ask();
    }
  }

  void _ask() {
    if (!widget.managed || _brand != null) return;
    final name = widget.name;
    loadVendorIcon(name).then((icon) {
      if (mounted && icon != null && widget.name == name) {
        setState(() => _icon = icon);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final size = widget.size;
    final brand = _brand;
    final data = brand == null ? null : _glyphData(brand);
    final icon = _icon;
    final Widget child;
    if (brand != null && data != null) {
      child = SizedBox.square(
        key: ValueKey('connector-brand-$brand'),
        dimension: size * connectorLogoGlyphScale,
        child: CustomPaint(
          painter: ProviderGlyphPainter(
            path: _paths.putIfAbsent(brand, () => parseSvgPathData(data)),
            color: colors.textPrimary,
          ),
        ),
      );
    } else if (icon != null) {
      child = SizedBox.square(
        key: ValueKey('connector-vendor-${widget.name}'),
        dimension: size * connectorLogoGlyphScale,
        child: CustomPaint(painter: VendorIconPainter(icon)),
      );
    } else {
      // No mark of its own: a neutral glyph, never letters standing in for
      // a brand.
      child = Icon(
        HIcons.device_hub_rounded,
        key: const ValueKey('connector-neutral'),
        size: size * connectorLogoGlyphScale,
        color: colors.textSecondary,
      );
    }
    // The mark alone, as an app's official icon reads in a list: no tile,
    // fill or border of Console's own behind it (the owner, fold-02). A
    // vendor icon keeps whatever its own drawing paints.
    return Semantics(
      label: widget.title,
      image: true,
      child: ExcludeSemantics(
        child: SizedBox.square(
          dimension: size,
          child: Center(child: child),
        ),
      ),
    );
  }
}
