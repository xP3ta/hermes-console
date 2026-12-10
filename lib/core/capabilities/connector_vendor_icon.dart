// The vendor's own mark of a Nous managed app, as Hermes Desktop shows it
// (`lib/connector-tools.ts` `connectorIconUrl`:
// `https://logos.composio.dev/api/<slug>`, the same public SVG Desktop puts
// in an `<img>`), for managed apps only and only when no bundled glyph names
// the app (`components/ui/connector-logo.tsx`).
//
// The request carries nothing of the owner's: a plain GET of a public image
// with no cookies, no credentials, no extra headers, no user agent, no
// redirects followed, at most 64 KiB, over https to that one host. The
// answer is drawn by a small reader of the SVG it serves (paths and basic
// shapes, solid and gradient fills, group transforms); anything else in it
// (an embedded image, text, a stroke, a mask, CSS) is not guessed at: the
// card keeps its monogram, as Desktop does for a logo that does not load.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../theme/connectors_tokens.dart';
import '../widgets/provider_logo.dart' show parseSvgPathData;

/// The only host a vendor icon is read from.
const String connectorIconHost = 'logos.composio.dev';

/// Desktop `connectorIconUrl`.
Uri? connectorIconUrl(String slug) =>
    RegExp(r'^[a-z0-9][a-z0-9_-]{0,63}$').hasMatch(slug)
    ? Uri.https(connectorIconHost, '/api/$slug')
    : null;

/// Test seam: what the icon request answers (the SVG text, or null).
@visibleForTesting
Future<String?> Function(Uri uri)? debugConnectorIconFetch;

final Map<String, Future<VendorIcon?>> _icons = {};

/// The vendor icon of [slug], read once per run; null when there is none
/// this reader can draw.
Future<VendorIcon?> loadVendorIcon(String slug) =>
    _icons.putIfAbsent(slug, () async {
      final uri = connectorIconUrl(slug);
      if (uri == null) return null;
      final text = await (debugConnectorIconFetch ?? _fetch)(uri);
      return text == null ? null : VendorIcon.tryParse(text);
    });

@visibleForTesting
void debugForgetVendorIcons() => _icons.clear();

Future<String?> _fetch(Uri uri) async {
  if (uri.scheme != 'https' || uri.host != connectorIconHost) return null;
  final client = HttpClient()
    ..userAgent = null
    ..connectionTimeout = HermesConnectors.iconTimeout;
  try {
    final request = await client
        .getUrl(uri)
        .timeout(HermesConnectors.iconTimeout);
    request
      ..followRedirects = false
      ..persistentConnection = false;
    final response = await request.close().timeout(
      HermesConnectors.iconTimeout,
    );
    final type = response.headers.contentType;
    if (response.statusCode != HttpStatus.ok ||
        type == null ||
        type.subType != 'svg+xml') {
      await response.drain<void>().catchError((_) {});
      return null;
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(HermesConnectors.iconTimeout)) {
      bytes.add(chunk);
      if (bytes.length > HermesConnectors.iconMaxBytes) return null;
    }
    return utf8.decode(bytes.takeBytes(), allowMalformed: false);
  } on Object {
    return null;
  } finally {
    client.close(force: true);
  }
}

// ── The SVG it serves ───────────────────────────────────────────────────────

sealed class _Fill {
  const _Fill();
}

final class _Solid extends _Fill {
  const _Solid(this.color);
  final Color color;
}

final class _Gradient extends _Fill {
  const _Gradient({
    required this.radial,
    required this.points,
    required this.colors,
    required this.stops,
    required this.userSpace,
    this.transform,
  });

  final bool radial;

  /// Linear: x1, y1, x2, y2. Radial: cx, cy, r.
  final List<double> points;
  final List<Color> colors;
  final List<double> stops;
  final bool userSpace;
  final Float64List? transform;
}

final class _Shape {
  const _Shape(
    this.path,
    this.fill,
    this.opacity,
    this.evenOdd, {
    this.stroke,
    this.strokeWidth = 1,
    this.round = false,
  });

  final ui.Path path;
  final _Fill? fill;
  final double opacity;
  final bool evenOdd;
  final Color? stroke;
  final double strokeWidth;
  final bool round;
}

/// A vendor SVG this reader can draw.
final class VendorIcon {
  const VendorIcon._(this.viewBox, this._shapes);

  final Rect viewBox;
  final List<_Shape> _shapes;

  static final RegExp _tag = RegExp(
    r'<(/?)([A-Za-z][\w:.-]*)((?:\s+[\w:.-]+\s*=\s*(?:"[^"]*"|'
    "'[^']*'"
    r'))*)\s*(/?)>',
  );
  static final RegExp _attr = RegExp(
    r'([\w:.-]+)\s*=\s*(?:"([^"]*)"|'
    "'([^']*)')",
  );

  static const Set<String> _drawn = {
    'path',
    'rect',
    'circle',
    'ellipse',
    'polygon',
  };
  static const Set<String> _containers = {'svg', 'g'};

  /// What a group passes on to its shapes.
  static const List<String> _inheritable = [
    'fill',
    'fill-rule',
    'fill-opacity',
    'stroke-width',
    'stroke-linecap',
    'stroke-linejoin',
  ];

  /// Null for anything this reader would draw wrong.
  static VendorIcon? tryParse(String source) {
    try {
      return _parse(source);
    } on Object {
      return null;
    }
  }

  static VendorIcon? _parse(String raw) {
    final source = raw
        .replaceAll(RegExp(r'<!--[\s\S]*?-->'), '')
        .replaceAll(RegExp(r'<\?[\s\S]*?\?>'), '')
        .replaceAll(RegExp(r'<!DOCTYPE[^>]*>'), '');
    final tags = _tag.allMatches(source).toList();
    // Whatever is not a tag must be blank: text, CDATA or a tag this
    // reader does not understand is a no.
    final rest = source.replaceAll(_tag, '');
    if (rest.trim().isNotEmpty) return null;

    final gradients = <String, _Gradient>{};
    _readGradients(tags, gradients);

    Rect? box;
    final shapes = <_Shape>[];
    final transforms = <Float64List>[];
    final opacities = <double>[];
    final inherited = <Map<String, String>>[];
    var defs = 0;
    for (final tag in tags) {
      final closing = tag.group(1) == '/';
      final name = tag.group(2)!;
      final selfClosing = tag.group(4) == '/';
      final attrs = _attrs(tag.group(3) ?? '');
      if (name == 'defs' ||
          name == 'clipPath' ||
          name == 'linearGradient' ||
          name == 'radialGradient') {
        if (!selfClosing) defs += closing ? -1 : 1;
        continue;
      }
      if (defs > 0) continue;
      if (name == 'stop' || name == 'title' || name == 'desc') continue;
      if (closing) {
        if (_containers.contains(name) && transforms.isNotEmpty) {
          transforms.removeLast();
          opacities.removeLast();
          inherited.removeLast();
        }
        continue;
      }
      if (attrs.containsKey('style') ||
          attrs.containsKey('mask') ||
          attrs.containsKey('filter')) {
        return null;
      }
      final strokeValue = attrs['stroke'];
      final stroked = strokeValue != null && strokeValue != 'none';
      // A stroke is drawn on a shape, never inherited from a group.
      if (stroked && _containers.contains(name)) return null;
      if (name == 'svg' && box == null) {
        box = _viewBox(attrs);
        if (box == null) return null;
      }
      if (_containers.contains(name)) {
        final parent = transforms.isEmpty ? _identity() : transforms.last;
        final own = _transform(attrs['transform']);
        if (own == null) return null;
        if (selfClosing) continue;
        transforms.add(_multiply(parent, own));
        opacities.add(
          (opacities.isEmpty ? 1.0 : opacities.last) *
              _number(attrs['opacity'], 1),
        );
        inherited.add({
          if (inherited.isNotEmpty) ...inherited.last,
          for (final key in _inheritable) key: ?attrs[key],
        });
        continue;
      }
      if (!_drawn.contains(name)) return null;
      final up = inherited.isEmpty ? const <String, String>{} : inherited.last;
      String? read(String key) => attrs[key] ?? up[key];
      final local = _shapePath(name, attrs);
      if (local == null) return null;
      final own = _transform(attrs['transform']);
      if (own == null) return null;
      final matrix = _multiply(
        transforms.isEmpty ? _identity() : transforms.last,
        own,
      );
      final path = local.transform(matrix);
      final fillValue = read('fill') ?? '#000000';
      final fill = fillValue == 'none' ? null : _fill(fillValue, gradients);
      if (fillValue != 'none' && fill == null) return null;
      final stroke = stroked ? _color(strokeValue) : null;
      if (stroked && stroke == null) return null;
      if (fill == null && stroke == null) continue;
      shapes.add(
        _Shape(
          path,
          fill,
          (opacities.isEmpty ? 1.0 : opacities.last) *
              _number(attrs['opacity'], 1) *
              _number(read('fill-opacity'), 1),
          read('fill-rule') == 'evenodd',
          stroke: stroke,
          strokeWidth: _number(read('stroke-width'), 1),
          round:
              read('stroke-linecap') == 'round' ||
              read('stroke-linejoin') == 'round',
        ),
      );
    }
    if (box == null || shapes.isEmpty) return null;
    return VendorIcon._(box, shapes);
  }

  static Map<String, String> _attrs(String text) => {
    for (final m in _attr.allMatches(text))
      m.group(1)!: m.group(2) ?? m.group(3)!,
  };

  static void _readGradients(
    List<RegExpMatch> tags,
    Map<String, _Gradient> into,
  ) {
    Map<String, String>? open;
    var radial = false;
    final colors = <Color>[];
    final stops = <double>[];
    for (final tag in tags) {
      final name = tag.group(2)!;
      final closing = tag.group(1) == '/';
      final attrs = _attrs(tag.group(3) ?? '');
      if (name == 'linearGradient' || name == 'radialGradient') {
        if (!closing) {
          open = attrs;
          radial = name == 'radialGradient';
          colors.clear();
          stops.clear();
        }
        if (closing || tag.group(4) == '/') {
          final a = open;
          open = null;
          final id = a?['id'];
          if (a == null || id == null || colors.isEmpty) continue;
          if (a.containsKey('href') || a.containsKey('xlink:href')) continue;
          final matrix = a['gradientTransform'] == null
              ? null
              : _transform(a['gradientTransform']);
          if (a['gradientTransform'] != null && matrix == null) continue;
          final userSpace = a['gradientUnits'] == 'userSpaceOnUse';
          final points = radial
              ? [
                  _length(a['cx'], userSpace ? 0 : 0.5),
                  _length(a['cy'], userSpace ? 0 : 0.5),
                  _length(a['r'], userSpace ? 0 : 0.5),
                ]
              : [
                  _length(a['x1'], 0),
                  _length(a['y1'], 0),
                  _length(a['x2'], userSpace ? 0 : 1),
                  _length(a['y2'], 0),
                ];
          into[id] = _Gradient(
            radial: radial,
            points: points,
            colors: [...colors],
            stops: [...stops],
            userSpace: userSpace,
            transform: matrix,
          );
        }
        continue;
      }
      if (name == 'stop' && open != null && !closing) {
        final color = _color(attrs['stop-color'] ?? '#000000');
        if (color == null) continue;
        final alpha = _number(attrs['stop-opacity'], 1);
        colors.add(color.withValues(alpha: color.a * alpha));
        stops.add(_length(attrs['offset'], 0).clamp(0.0, 1.0));
      }
    }
  }

  static Rect? _viewBox(Map<String, String> attrs) {
    final box = attrs['viewBox'];
    if (box != null) {
      final v = _numbers(box);
      if (v.length != 4 || v[2] <= 0 || v[3] <= 0) return null;
      return Rect.fromLTWH(v[0], v[1], v[2], v[3]);
    }
    final w = double.tryParse(attrs['width'] ?? '');
    final h = double.tryParse(attrs['height'] ?? '');
    if (w == null || h == null || w <= 0 || h <= 0) return null;
    return Rect.fromLTWH(0, 0, w, h);
  }

  static ui.Path? _shapePath(String name, Map<String, String> a) {
    switch (name) {
      case 'path':
        final d = a['d'];
        return d == null ? null : parseSvgPathData(d);
      case 'rect':
        final rect = Rect.fromLTWH(
          _number(a['x'], 0),
          _number(a['y'], 0),
          _number(a['width'], 0),
          _number(a['height'], 0),
        );
        final rx = _number(a['rx'], _number(a['ry'], 0));
        final ry = _number(a['ry'], rx);
        return ui.Path()..addRRect(RRect.fromRectXY(rect, rx, ry));
      case 'circle':
        final r = _number(a['r'], 0);
        return ui.Path()..addOval(
          Rect.fromCircle(
            center: Offset(_number(a['cx'], 0), _number(a['cy'], 0)),
            radius: r,
          ),
        );
      case 'ellipse':
        return ui.Path()..addOval(
          Rect.fromCenter(
            center: Offset(_number(a['cx'], 0), _number(a['cy'], 0)),
            width: 2 * _number(a['rx'], 0),
            height: 2 * _number(a['ry'], 0),
          ),
        );
      case 'polygon':
        final v = _numbers(a['points'] ?? '');
        if (v.length < 6 || v.length.isOdd) return null;
        return ui.Path()..addPolygon([
          for (var i = 0; i < v.length; i += 2) Offset(v[i], v[i + 1]),
        ], true);
    }
    return null;
  }

  static _Fill? _fill(String value, Map<String, _Gradient> gradients) {
    final ref = RegExp(r'^url\(\s*#([^)\s]+)\s*\)$').firstMatch(value.trim());
    if (ref != null) return gradients[ref.group(1)!];
    final color = _color(value);
    return color == null ? null : _Solid(color);
  }

  static Color? _color(String raw) {
    final value = raw.trim().toLowerCase();
    if (value == 'white') return const Color.fromARGB(255, 255, 255, 255);
    if (value == 'black') return const Color.fromARGB(255, 0, 0, 0);
    final hex = RegExp(r'^#([0-9a-f]{3}|[0-9a-f]{6})$').firstMatch(value);
    if (hex == null) return null;
    var digits = hex.group(1)!;
    if (digits.length == 3) {
      digits = digits.split('').map((c) => '$c$c').join();
    }
    return Color(0xFF000000 | int.parse(digits, radix: 16));
  }

  static double _number(String? raw, double fallback) =>
      double.tryParse(raw?.trim() ?? '') ?? fallback;

  /// A length or a fraction (`50%` → 0.5).
  static double _length(String? raw, double fallback) {
    final value = raw?.trim();
    if (value == null || value.isEmpty) return fallback;
    if (value.endsWith('%')) {
      return (double.tryParse(value.substring(0, value.length - 1)) ??
              fallback * 100) /
          100;
    }
    return double.tryParse(value) ?? fallback;
  }

  static List<double> _numbers(String text) => [
    for (final m in RegExp(
      r'[-+]?(?:\d*\.\d+|\d+\.?)(?:[eE][-+]?\d+)?',
    ).allMatches(text))
      double.parse(m.group(0)!),
  ];

  static Float64List _identity() => Matrix4.identity().storage;

  static Float64List _multiply(Float64List a, Float64List b) =>
      (Matrix4.fromFloat64List(
        a,
      )..multiply(Matrix4.fromFloat64List(b))).storage;

  /// `translate`, `scale`, `rotate` and `matrix`, in order; null for
  /// anything else.
  static Float64List? _transform(String? raw) {
    final m = Matrix4.identity();
    if (raw == null || raw.trim().isEmpty) return m.storage;
    final calls = RegExp(r'(\w+)\s*\(([^)]*)\)').allMatches(raw).toList();
    if (calls.isEmpty) return null;
    for (final call in calls) {
      final v = _numbers(call.group(2)!);
      switch (call.group(1)) {
        case 'translate' when v.isNotEmpty:
          m.translateByDouble(v[0], v.length > 1 ? v[1] : 0, 0, 1);
        case 'scale' when v.isNotEmpty:
          m.scaleByDouble(v[0], v.length > 1 ? v[1] : v[0], 1, 1);
        case 'rotate' when v.length == 1:
          m.rotateZ(v[0] * math.pi / 180);
        case 'matrix' when v.length == 6:
          m.multiply(
            Matrix4(
              v[0],
              v[1],
              0,
              0, //
              v[2],
              v[3],
              0,
              0,
              0,
              0,
              1,
              0,
              v[4],
              v[5],
              0,
              1,
            ),
          );
        default:
          return null;
      }
    }
    return m.storage;
  }

  void paint(Canvas canvas, Size size) {
    final scale = math.min(
      size.width / viewBox.width,
      size.height / viewBox.height,
    );
    canvas
      ..save()
      ..clipRect(Offset.zero & size)
      ..translate(
        (size.width - viewBox.width * scale) / 2,
        (size.height - viewBox.height * scale) / 2,
      )
      ..scale(scale)
      ..translate(-viewBox.left, -viewBox.top);
    for (final shape in _shapes) {
      final path = shape.path
        ..fillType = shape.evenOdd
            ? PathFillType.evenOdd
            : PathFillType.nonZero;
      final paint = Paint()..isAntiAlias = true;
      switch (shape.fill) {
        case _Solid(:final color):
          paint.color = color.withValues(alpha: color.a * shape.opacity);
          canvas.drawPath(path, paint);
        case final _Gradient g:
          paint
            ..shader = _shader(g, path.getBounds())
            ..color = Color.fromRGBO(0, 0, 0, shape.opacity);
          canvas.drawPath(path, paint);
        case null:
          break;
      }
      final stroke = shape.stroke;
      if (stroke != null) {
        canvas.drawPath(
          path,
          Paint()
            ..isAntiAlias = true
            ..style = PaintingStyle.stroke
            ..strokeWidth = shape.strokeWidth
            ..strokeCap = shape.round ? StrokeCap.round : StrokeCap.butt
            ..strokeJoin = shape.round ? StrokeJoin.round : StrokeJoin.miter
            ..color = stroke.withValues(alpha: stroke.a * shape.opacity),
        );
      }
    }
    canvas.restore();
  }

  static Shader _shader(_Gradient g, Rect bounds) {
    Offset at(double x, double y) => g.userSpace
        ? Offset(x, y)
        : Offset(
            bounds.left + x * bounds.width,
            bounds.top + y * bounds.height,
          );
    final stops = g.stops.length == g.colors.length ? g.stops : null;
    if (g.radial) {
      final center = at(g.points[0], g.points[1]);
      final radius = g.userSpace
          ? g.points[2]
          : g.points[2] * math.max(bounds.width, bounds.height);
      return ui.Gradient.radial(
        center,
        radius,
        g.colors,
        stops,
        TileMode.clamp,
        g.transform,
      );
    }
    var from = at(g.points[0], g.points[1]);
    var to = at(g.points[2], g.points[3]);
    final t = g.transform;
    if (t != null) {
      final m = Matrix4.fromFloat64List(t);
      from = MatrixUtils.transformPoint(m, from);
      to = MatrixUtils.transformPoint(m, to);
    }
    return ui.Gradient.linear(from, to, g.colors, stops);
  }
}

/// Paints a [VendorIcon] in its own colours.
class VendorIconPainter extends CustomPainter {
  const VendorIconPainter(this.icon);

  final VendorIcon icon;

  @override
  void paint(Canvas canvas, Size size) => icon.paint(canvas, size);

  @override
  bool shouldRepaint(VendorIconPainter old) => old.icon != icon;
}
