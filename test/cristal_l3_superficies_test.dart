// L3 (el propietario: «sólido como T3 y como la app oficial», el hilo solido-1464
// quedó a medias). Con HermesChrome.solid ya no hay filtro en ninguna
// superficie, pero las primitivas seguían pintando el cristal a mano: el
// contorno en dos tonos y las medialunas de luz de las cajas (el borde de la
// barra de búsqueda), el destello de los grupos, el degradado del botón
// primario, el halo de acento del dock y del raíl, la línea de luz del dock,
// y sombras grandes en hojas, menús, el dock y las ventanas elevadas.
//
// En sólido, una superficie es su fondo opaco con su línea fina: ningún
// degradado de varios colores, ningún brillo y ninguna sombra de más de
// HermesGel.boxShadowBlurMax («the ranges no box leaves»).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/ambient_backdrop.dart';
import 'package:hermes_android/core/design/box_edge.dart';
import 'package:hermes_android/core/design/floating.dart';
import 'package:hermes_android/core/design/liquid_sheen.dart';
import 'package:hermes_android/core/design/tokens.dart';
import 'package:hermes_android/core/models/dock_config.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/theme/glass_look.dart';
import 'package:hermes_android/core/widgets/dock_style.dart';
import 'package:hermes_android/core/widgets/hermes_premium_ui.dart'
    show HermesSearchField;
import 'package:hermes_android/core/widgets/hermes_ui.dart' show HermesGroup;
import 'package:hermes_android/l10n/app_localizations.dart';

const _themes = ['console', 'console-light', 'classic-dark'];

const _maxBlur = HermesGel.boxShadowBlurMax;

Widget _app(ThemeData theme, Widget child) => MaterialApp(
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: theme,
  home: Scaffold(
    body: Center(
      child: Padding(padding: const EdgeInsets.all(24), child: child),
    ),
  ),
);

String _blurs(List<BoxShadow> shadows) => shadows
    .where((s) => s.blurRadius > _maxBlur)
    .map((s) => s.blurRadius.toStringAsFixed(0))
    .join('/');

bool _multi(Gradient? g) => g != null && g.colors.toSet().length > 1;

void _decoration(Decoration? d, String where, List<String> out) {
  if (d is BoxDecoration) {
    if (_multi(d.gradient)) out.add('$where: degradado ${d.gradient!.colors}');
    final big = _blurs(d.boxShadow ?? const []);
    if (big.isNotEmpty) out.add('$where: sombra de blur $big');
  } else if (d is ShapeDecoration) {
    if (_multi(d.gradient)) out.add('$where: degradado ${d.gradient!.colors}');
    final big = _blurs(d.shadows ?? const []);
    if (big.isNotEmpty) out.add('$where: sombra de blur $big');
  }
}

void _painter(CustomPainter? p, List<String> out) {
  if (p == null) return;
  if (p is HermesBoxEdge) {
    if (p.top != p.bottom) {
      out.add('HermesBoxEdge: contorno en dos tonos ${p.top} → ${p.bottom}');
    }
    if (p.light.a > 0 || p.shade.a > 0) {
      out.add(
        'HermesBoxEdge: medialunas de luz ${p.light.a.toStringAsFixed(2)}'
        ' y sombra ${p.shade.a.toStringAsFixed(2)}',
      );
    }
  } else if (p is HermesBoxShadow && p.blur > _maxBlur) {
    out.add('HermesBoxShadow: sombra de blur ${p.blur}');
  }
  // Los brillos privados de las primitivas: el de la ventana elevada
  // (floating.dart) y el borde de luz líquida (liquid_sheen.dart).
  final name = p.runtimeType.toString();
  if (name == '_LiftedGlow' || name == '_Rim') out.add('brillo $name');
}

/// Todo el cristal que se pinta bajo [scope] (incluido): degradados de
/// varios colores, sombras de más de [_maxBlur], contornos en dos tonos,
/// medialunas de luz y brillos.
List<String> _glassUnder(WidgetTester tester, Finder scope) {
  final out = <String>[];
  final all = find.descendant(
    of: scope,
    matching: find.byWidgetPredicate((_) => true),
    matchRoot: true,
  );
  for (final w in tester.widgetList(all)) {
    final where = w.key == null ? '${w.runtimeType}' : '${w.key}';
    if (w is DecoratedBox) _decoration(w.decoration, where, out);
    if (w is Container) {
      _decoration(w.decoration, where, out);
      _decoration(w.foregroundDecoration, where, out);
    }
    if (w is Ink) _decoration(w.decoration, where, out);
    if (w is CustomPaint) {
      _painter(w.painter, out);
      _painter(w.foregroundPainter, out);
    }
  }
  return out;
}

/// Usos de API de filtro, más amplio que la guardia de 1464: también
/// ImageFiltered y los push de capa a mano.
final _filterApi = RegExp(
  r'\bBackdropFilter(\.\w+)?\s*\(|\bBackdropFilterLayer\b|\bRenderBackdropFilter\b'
  r'|ImageFilter\.(blur|compose|shader)\b|\bImageFiltered\s*\('
  r'|\bpush(Backdrop|Image)Filter\s*\(',
);

void main() {
  test('ningún filtro de cristal fuera de lib/core/design', () {
    final offenders = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final path = entity.path.replaceAll(r'\', '/');
      if (path.startsWith('lib/core/design/')) continue;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i].trimLeft();
        if (line.startsWith('//')) continue;
        if (_filterApi.hasMatch(line)) offenders.add('$path:${i + 1}: $line');
      }
    }
    expect(offenders, isEmpty);
  });

  for (final id in _themes) {
    group(id, () {
      final theme = AppTheme.fromId(id);
      final colors = theme.hermes;
      final chrome = HermesChrome.of(colors);

      test('la sombra del chrome (hojas, menús, visor) no es grande', () {
        expect(_blurs(chrome.shadow), isEmpty);
      });

      test('el dock no lleva sombra grande ni resplandor, en ninguna '
          'profundidad ni transparencia', () {
        final found = <String>[];
        for (final depth in DockDepth.values) {
          for (final t in [0.0, DockStyle.glassTransparency, 1.0]) {
            final visual = resolveDockVisual(
              colors,
              DockStyle(depth: depth, transparency: t),
            );
            final big = _blurs(visual.shadows);
            if (big.isNotEmpty) found.add('${depth.name} a $t: $big');
          }
        }
        expect(found, isEmpty);
      });

      for (final axis in Axis.values) {
        testWidgets('dock ${axis.name}: indicador plano, sin línea de luz '
            'ni halo', (tester) async {
          await tester.pumpWidget(
            _app(
              theme,
              DockBar(
                style: const DockStyle(depth: DockDepth.floating),
                axis: axis,
                selectedIndex: 1,
                children: const [
                  SizedBox(width: 48, height: 48),
                  SizedBox(width: 48, height: 48),
                  SizedBox(width: 48, height: 48),
                ],
              ),
            ),
          );
          expect(_glassUnder(tester, find.byType(DockBar)), isEmpty);
          // El activo es una píldora de acento plana: el alfa que el halo ya
          // tenía bajo el icono, por debajo del velo contra el que está
          // certificada la tinta del dock en los dos tipos de página.
          final indicator = tester.widget<DecoratedBox>(
            find.descendant(
              of: find.byKey(const ValueKey('dock-active-indicator')),
              matching: find.byType(DecoratedBox),
            ),
          );
          final d = indicator.decoration as BoxDecoration;
          expect(d.gradient, isNull);
          expect(
            d.color,
            colors.accent.withValues(alpha: HermesGel.dockGlowMidAlpha),
          );
          expect(
            HermesGel.dockGlowMidAlpha,
            lessThanOrEqualTo(HermesGel.dockGlowCertified(chrome.dark)),
          );
        });
      }

      testWidgets('barra de búsqueda: borde de un tono, sin relieve', (
        tester,
      ) async {
        await tester.pumpWidget(
          _app(
            theme,
            const HermesSearchField(hintText: 'Buscar', clearTooltip: 'Borrar'),
          ),
        );
        final scope = find.byType(HermesSearchField);
        expect(
          find.descendant(
            of: scope,
            matching: find.byWidgetPredicate(
              (w) => w is CustomPaint && w.foregroundPainter is HermesBoxEdge,
            ),
          ),
          findsOneWidget,
          reason: 'el tema lleva el material de cristal: la caja se pinta',
        );
        expect(_glassUnder(tester, scope), isEmpty);
      });

      testWidgets('grupo de Ajustes y Proyectos: cuerpo sin destello', (
        tester,
      ) async {
        await tester.pumpWidget(
          _app(
            theme,
            const HermesGroup(
              children: [
                ListTile(title: Text('Fila uno')),
                ListTile(title: Text('Fila dos')),
              ],
            ),
          ),
        );
        expect(_glassUnder(tester, find.byType(HermesGroup)), isEmpty);
      });

      test('HermesGlassLook.decoration: el cuerpo es un color, no un '
          'degradado', () {
        final glass = GlassMaterial.resolve(colors, GlassLevel.full);
        expect(glass, isNotNull);
        final d = HermesGlassLook.decoration(glass!, BorderRadius.zero);
        expect(d.gradient, isNull);
        expect(d.color, glass.groupFill);
      });

      testWidgets('botón primario: relleno de acento plano', (tester) async {
        await tester.pumpWidget(
          _app(
            hermesAmbientTheme(theme, level: GlassLevel.full),
            FilledButton(onPressed: () {}, child: const Text('Guardar')),
          ),
        );
        expect(_glassUnder(tester, find.byType(FilledButton)), isEmpty);
      });

      for (final (name, modal, lifted) in [
        ('modal (hoja, menú, diálogo)', true, false),
        ('elevada (ventana del dueño)', false, true),
      ]) {
        testWidgets('superficie flotante $name: sin brillo ni sombra grande, '
            'con su línea fina', (tester) async {
          await tester.pumpWidget(
            _app(
              theme,
              HermesFloatingSurface(
                modal: modal,
                lifted: lifted,
                shape: HermesFloatingSurface.rounded(),
                child: const SizedBox(width: 200, height: 120),
              ),
            ),
          );
          final scope = find.byType(HermesFloatingSurface);
          expect(_glassUnder(tester, scope), isEmpty);
          final material = tester.widget<Material>(
            find.descendant(of: scope, matching: find.byType(Material)).first,
          );
          final side = (material.shape! as OutlinedBorder).side;
          expect(side.style, BorderStyle.solid, reason: 'línea fina');
          expect(side.color, chrome.line);
        });
      }

      for (final kind in ['diálogo', 'hoja', 'menú']) {
        testWidgets('$kind de Material: sin sombra de elevación', (
          tester,
        ) async {
          await tester.pumpWidget(
            _app(
              hermesAmbientTheme(theme, level: GlassLevel.full),
              Builder(
                builder: (context) => kind == 'menú'
                    ? PopupMenuButton<int>(
                        key: const ValueKey('abrir'),
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 1, child: Text('Uno')),
                        ],
                      )
                    : TextButton(
                        key: const ValueKey('abrir'),
                        onPressed: () => kind == 'diálogo'
                            ? showDialog<void>(
                                context: context,
                                builder: (_) =>
                                    const AlertDialog(content: Text('Hola')),
                              )
                            : showModalBottomSheet<void>(
                                context: context,
                                builder: (_) => const SizedBox(
                                  height: 200,
                                  child: Text('Hoja'),
                                ),
                              ),
                        child: const Text('Abrir'),
                      ),
              ),
            ),
          );
          await tester.tap(find.byKey(const ValueKey('abrir')));
          await tester.pump(const Duration(milliseconds: 600));
          final shadows = [
            for (final shape in tester.widgetList<PhysicalShape>(
              find.byType(PhysicalShape),
            ))
              if (shape.elevation > 0 && shape.shadowColor.a > 0)
                'elevación ${shape.elevation} con sombra '
                    '${shape.shadowColor.toARGB32().toRadixString(16)}',
          ];
          expect(shadows, isEmpty);
        });
      }

      testWidgets('HermesSheen no pinta borde de luz (guardia: ya verde en '
          'la base, dependía de la política)', (tester) async {
        await tester.pumpWidget(
          _app(
            theme,
            const HermesSheen(
              shape: StadiumBorder(),
              child: SizedBox(width: 120, height: 48),
            ),
          ),
        );
        expect(_glassUnder(tester, find.byType(HermesSheen)), isEmpty);
      });
    });
  }
}
