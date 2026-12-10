// solido-1464 (el propietario, 2026-12-02 y 2026-12-03: «sólido como T3 y como la
// app oficial; se supone que se quitó el cristal y sigue por toda la
// app»). Un solo interruptor, HermesChrome.solid: FrostedBackdrop y
// HermesGlassStrip (con su cristal ahumado) pintan el color opaco de
// superficie del chrome con su borde fino. Ninguna capa de filtro, ningún
// relleno con alfa menor de 1 detrás del texto, y nadie vuelve a meter un
// BackdropFilter fuera de lib/core/design.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_half_sheet.dart';
import 'package:hermes_android/core/design/glass_strip.dart';
import 'package:hermes_android/core/design/liquid_glass.dart';
import 'package:hermes_android/core/design/smoked_glass.dart';
import 'package:hermes_android/core/design/tokens.dart';
import 'package:hermes_android/core/models/activity_snapshot.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/live_turn_pills.dart';
import 'package:hermes_android/core/widgets/chat_status_pill.dart';
import 'package:hermes_android/core/widgets/frosted_backdrop.dart';
import 'package:hermes_android/core/widgets/session_context_usage.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

const _themes = ['console', 'console-light', 'classic-dark'];

final _start = DateTime(2026, 12, 3, 11, 15);

Widget _app(ThemeData theme, Widget child) => MaterialApp(
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: theme,
  home: Scaffold(
    body: Stack(
      children: [
        // Texto nítido detrás: lo que no debe verse a través.
        ListView(
          children: [
            for (var i = 0; i < 40; i++)
              Text('Fila $i del chat que pasa por detrás'),
          ],
        ),
        Align(alignment: Alignment.bottomLeft, child: child),
      ],
    ),
  ),
);

/// Capas de filtro realmente enviadas al compositor.
void _expectNoFilter(WidgetTester tester) {
  expect(find.byType(BackdropFilter), findsNothing);
  expect(
    tester.layers.where(
      (l) => l is BackdropFilterLayer || l is ImageFilterLayer,
    ),
    isEmpty,
  );
}

/// El relleno de cada pieza de cristal (FrostedBackdrop.glass) bajo
/// [scope]: el color de superficie del chrome, opaco, con borde fino y sin
/// sombra alrededor.
void _expectSolidGlass(WidgetTester tester, Finder scope, HermesChrome chrome) {
  final fills = tester.widgetList<DecoratedBox>(
    find.descendant(
      of: scope,
      matching: find.byKey(const ValueKey('frosted-glass')),
    ),
  );
  expect(fills, isNotEmpty);
  for (final box in fills) {
    final d = box.decoration as BoxDecoration;
    expect(d.color!.a, 1, reason: 'opaco: nada se ve a través');
    expect(d.color, chrome.opaque, reason: 'superficie, no velo compuesto');
    expect(d.border, isNotNull, reason: 'borde fino');
  }
  for (final box in tester.widgetList<DecoratedBox>(
    find.descendant(
      of: scope,
      matching: find.byKey(const ValueKey('frosted-glass-shadow')),
    ),
  )) {
    final shadow = (box.decoration as BoxDecoration).boxShadow;
    expect(shadow == null || shadow.isEmpty, isTrue, reason: 'sin sombra');
  }
}

ActivitySnapshot _tool() => ActivitySnapshot(
  turnActive: true,
  turnStartedAt: _start,
  current: ActivityStep(
    id: 'tool-1',
    kind: ActivityStepKind.tool,
    label: 'browser_exec',
    status: ActivityStepStatus.running,
    detail: 'news.ycombinator.com',
    startedAt: _start,
  ),
);

/// Usos de API de filtro (no la palabra suelta: un nombre de campo o un
/// comentario no pintan nada).
final _filterApi = RegExp(
  r'\bBackdropFilter(\.\w+)?\s*\(|\bBackdropFilterLayer\b|\bRenderBackdropFilter\b'
  r'|ImageFilter\.(blur|compose)\b',
);

void main() {
  test('ningún BackdropFilter fuera de lib/core/design', () {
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

  test('perfil propio con página translúcida: el chrome sigue opaco', () {
    for (final id in _themes) {
      final colors = AppTheme.fromId(id).hermes;
      for (final alpha in [0.0, 0.5, 0.9]) {
        final chrome = HermesChrome.of(
          colors.copyWith(
            background: colors.background.withValues(alpha: alpha),
          ),
        );
        expect(chrome.opaque.a, 1, reason: '$id, página a $alpha');
        expect(chrome.fill.a, 1, reason: '$id, página a $alpha');
      }
    }
  });

  for (final id in _themes) {
    group('sólido ($id)', () {
      final theme = AppTheme.fromId(id);
      final chrome = HermesChrome.of(theme.hermes);

      testWidgets('píldoras del turno: superficie opaca, sin filtro', (
        tester,
      ) async {
        await tester.pumpWidget(
          _app(
            theme,
            SizedBox(
              width: 388,
              child: LiveTurnPills(
                snapshot: _tool(),
                clock: () => _start.add(const Duration(seconds: 8)),
                avatar: const SizedBox.square(
                  dimension: LiveTurnPills.avatarSize,
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        _expectSolidGlass(
          tester,
          find.byKey(const ValueKey('live-turn-pills')),
          chrome,
        );
        _expectNoFilter(tester);
      });

      testWidgets('píldora de estado en la franja ahumada del pie: opaca', (
        tester,
      ) async {
        final metrics = ValueNotifier(const SessionContextMetrics(percent: 10));
        addTearDown(metrics.dispose);
        await tester.pumpWidget(
          _app(
            theme,
            HermesGlassStrip(
              zone: FrostedZone.bottom,
              tone: HermesSmokedGlass.of(chrome),
              toneInks: HermesSmokedGlass.footInks(theme.hermes),
              child: ChatStatusPill(
                metrics: metrics,
                onOpenContext: () {},
                modelLabel: 'Opus 5.5',
                onOpenModel: () {},
              ),
            ),
          ),
        );
        final capsule =
            tester
                    .widget<Container>(
                      find.byKey(const ValueKey('status-pill-capsule')),
                    )
                    .decoration
                as BoxDecoration;
        expect(capsule.color!.a, 1);
        expect(capsule.color, chrome.opaque);
        expect(capsule.border, isNotNull, reason: 'borde fino');
        _expectNoFilter(tester);
      });

      testWidgets('cristal del chrome (FrostedBackdrop.glass): superficie', (
        tester,
      ) async {
        await tester.pumpWidget(
          _app(
            theme,
            SizedBox(
              width: 300,
              height: 48,
              child: FrostedBackdrop.glass(
                key: const ValueKey('pieza'),
                zone: FrostedZone.bottom,
                borderRadius: BorderRadius.circular(24),
                child: const Text('Poner en cola…'),
              ),
            ),
          ),
        );
        _expectSolidGlass(tester, find.byKey(const ValueKey('pieza')), chrome);
        _expectNoFilter(tester);
      });

      testWidgets('superficie sin blur con tinte translúcido: opaca', (
        tester,
      ) async {
        await tester.pumpWidget(
          _app(
            theme,
            SizedBox(
              width: 300,
              height: 56,
              child: FrostedBackdrop(
                sigma: 0,
                tint: theme.hermes.surface.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(28),
                builder: (context, fill) => DecoratedBox(
                  key: const ValueKey('fill'),
                  decoration: BoxDecoration(color: fill),
                ),
              ),
            ),
          ),
        );
        final d =
            tester
                    .widget<DecoratedBox>(find.byKey(const ValueKey('fill')))
                    .decoration
                as BoxDecoration;
        expect(d.color!.a, 1);
        _expectNoFilter(tester);
      });

      testWidgets('dock (tinte translúcido con blur): opaco, sin filtro', (
        tester,
      ) async {
        await tester.pumpWidget(
          _app(
            theme,
            SizedBox(
              width: 300,
              height: 56,
              child: FrostedBackdrop(
                sigma: 18,
                liquid: HermesLiquid.dock,
                zone: FrostedZone.bottom,
                tint: theme.hermes.surface.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(28),
                builder: (context, fill) => DecoratedBox(
                  key: const ValueKey('fill'),
                  decoration: BoxDecoration(color: fill),
                ),
              ),
            ),
          ),
        );
        final d =
            tester
                    .widget<DecoratedBox>(find.byKey(const ValueKey('fill')))
                    .decoration
                as BoxDecoration;
        expect(d.color!.a, 1);
        _expectNoFilter(tester);
      });

      testWidgets('tira de cabecera: piezas opacas, sin capa de filtro', (
        tester,
      ) async {
        await tester.pumpWidget(
          _app(
            theme,
            SizedBox(
              height: 80,
              width: 400,
              child: HermesGlassStrip(
                child: Builder(
                  builder: (context) => HermesGlassPiece(
                    shape: const StadiumBorder(),
                    child: Material(
                      key: const ValueKey('pieza'),
                      color: HermesGlassStrip.of(context)?.veil ?? chrome.fill,
                      shape: const StadiumBorder(),
                      child: const SizedBox(width: 96, height: 44),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        expect(
          tester.widget<Material>(find.byKey(const ValueKey('pieza'))).color!.a,
          1,
        );
        _expectNoFilter(tester);
      });

      testWidgets('hoja de segundo plano (media hoja): opaca, sin filtro', (
        tester,
      ) async {
        await tester.pumpWidget(_app(theme, const SizedBox()));
        final context = tester.element(find.byType(ListView));
        showWorkHalfSheet<void>(
          context,
          sheetKey: const ValueKey('hoja'),
          child: const Text('EN SEGUNDO PLANO'),
        );
        await tester.pumpAndSettle();
        final sheet = tester.widget<Material>(
          find.byKey(const ValueKey('hoja')),
        );
        expect(sheet.color!.a, 1);
        expect(sheet.color, chrome.opaque);
        _expectNoFilter(tester);
      });
    });
  }
}
