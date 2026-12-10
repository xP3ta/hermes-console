// Decisión del propietario (2026-12-06): rediseño de todos los avisos flotantes y su
// detalle con la variante A de k2-avisos-flotantes (tonal neutro, estado solo
// en el punto, acción como botón pequeño de 24 dp con fondo de acento al 14 %,
// tarjeta de error con detalle y hoja de detalle estructurada con Copiar/Cerrar).

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/design/liquid_sheen.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/theme/hermes_tokens.dart';
import 'package:hermes_android/core/theme/theme_contrast.dart';
import 'package:hermes_android/core/widgets/chat/review_notice_row.dart';
import 'package:hermes_android/core/widgets/chat_status_pill.dart';
import 'package:hermes_android/core/widgets/hermes_notice.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

Widget _host({
  required String themeId,
  Widget? child,
  double textScale = 1,
  Locale locale = const Locale('es'),
}) => MaterialApp(
  locale: locale,
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: AppTheme.fromId(themeId),
  builder: (context, page) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      disableAnimations: true,
      textScaler: TextScaler.linear(textScale),
    ),
    child: page!,
  ),
  home: Scaffold(body: child ?? const SizedBox.expand(key: ValueKey('host'))),
);

void _phone(WidgetTester tester, {Size size = const Size(390, 844)}) {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size
    ..padding = const FakeViewPadding(top: 24)
    ..viewPadding = const FakeViewPadding(top: 24);
  addTearDown(tester.view.reset);
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

BuildContext _ctx(WidgetTester tester) =>
    tester.element(find.byKey(const ValueKey('host')));

void main() {
  group('Variante A · píldora corta (tema oscuro y claro)', () {
    for (final (label, themeId) in const [
      ('tema oscuro (console)', 'console'),
      ('tema claro (console-light)', 'console-light'),
    ]) {
      testWidgets(
        '$label: relleno neutro sin tinte de estado, borde suave, un solo peso '
        'sin negrita y estado solo en el punto',
        (tester) async {
          _phone(tester);
          await tester.pumpWidget(_host(themeId: themeId));
          final colors = Theme.of(_ctx(tester)).hermes;
          final chrome = HermesChrome.of(colors);
          final notices = HermesNotice.of(_ctx(tester));

          final cases = <(String, HermesNoticeKind, bool, Color)>[
            ('info', HermesNoticeKind.info, false, colors.accent),
            ('success', HermesNoticeKind.success, false, colors.success),
            ('warning', HermesNoticeKind.warning, false, colors.warning),
            ('error', HermesNoticeKind.error, false, colors.error),
            ('needsYou', HermesNoticeKind.warning, true, colors.warning),
          ];

          for (final (name, kind, needsYou, expectedToken) in cases) {
            final handle = notices.show(
              id: 'var-a-$name',
              title: name == 'needsYou' ? 'Te necesita' : 'Copiado',
              message: name == 'needsYou' ? 'revisar el README' : '',
              kind: kind,
              priority: needsYou
                  ? HermesNoticePriority.high
                  : HermesNoticePriority.normal,
              sticky: needsYou,
            );
            await _settle(tester);

            // 1. Relleno neutro del tema (chrome.opaque), nunca tintado por el estado.
            final surfaceFinder = find.byKey(
              const ValueKey('hermes-notice-pill-surface'),
            );
            expect(surfaceFinder, findsOneWidget, reason: '$label/$name');
            final surfaceBox = tester.widget<DecoratedBox>(surfaceFinder);
            final decoration = surfaceBox.decoration as ShapeDecoration;
            expect(
              decoration.color,
              chrome.opaque,
              reason: '$label/$name: el relleno no debe llevar tinte del estado',
            );

            // Borde fino con chrome.line a baja opacidad (más suave que el chrome.line pleno).
            final shape = decoration.shape as OutlinedBorder;
            expect(
              shape.side.color.a,
              lessThan(chrome.line.a),
              reason: '$label/$name: borde más suave que chrome.line pleno',
            );
            expect(
              shape.side.color.a,
              greaterThan(0),
              reason: '$label/$name: borde presente pero sutil',
            );

            // 2. Un solo peso de letra (w400, sin negrita) en el aviso corto.
            final lineFinder = find.byKey(const ValueKey('island-event-line'));
            final paragraph = tester.renderObject<RenderParagraph>(lineFinder);
            expect(
              paragraph.text.style?.fontWeight,
              FontWeight.w400,
              reason: '$label/$name: el aviso corto no debe ir en negrita',
            );
            expect(
              paragraph.text.style?.color,
              colors.textPrimary,
              reason: '$label/$name: título en colors.textPrimary',
            );

            if (name == 'needsYou') {
              // Detalle en textSecondary y también en w400.
              final textWidget = tester.widget<Text>(lineFinder);
              final spans = (textWidget.textSpan! as TextSpan).children!;
              final detailSpan = spans.last as TextSpan;
              expect(
                detailSpan.style?.color,
                colors.textSecondary,
                reason: '$label/$name: detalle en colors.textSecondary',
              );
              expect(
                detailSpan.style?.fontWeight ?? FontWeight.w400,
                FontWeight.w400,
                reason: '$label/$name: detalle sin negrita',
              );
            }

            // 3. El estado vive solo en el punto, con el token del tema y contraste ≥ 3:1.
            final dotFinder = find.byKey(const ValueKey('hermes-notice-dot'));
            expect(dotFinder, findsOneWidget, reason: '$label/$name');
            final dotColor =
                (tester.widget<DecoratedBox>(dotFinder).decoration
                        as BoxDecoration)
                    .color!;
            final expectedDot = ThemeContrast.adjustForContrast(
              expectedToken,
              [chrome.opaque],
              minimum: 3.0,
            );
            expect(dotColor, expectedDot, reason: '$label/$name: color del punto');
            expect(
              ThemeContrast.ratio(dotColor, chrome.opaque),
              greaterThanOrEqualTo(3.0),
              reason: '$label/$name: contraste 3:1 del punto',
            );

            handle?.dismiss();
            await _settle(tester);
          }
        },
      );

      testWidgets(
        '$label: la acción es un botón pequeño de 24 dp, radio completo, '
        'fondo acento ~14 %, texto acento w600 y toque ≥ 48 dp sin engordar la píldora',
        (tester) async {
          _phone(tester);
          await tester.pumpWidget(_host(themeId: themeId));
          final colors = Theme.of(_ctx(tester)).hermes;
          final chrome = HermesChrome.of(colors);
          var undone = 0;

          final handle = HermesNotice.of(_ctx(tester)).show(
            id: 'var-a-action',
            message: 'Pestaña cerrada',
            kind: HermesNoticeKind.info,
            action: HermesNoticeAction(
              label: 'Deshacer',
              onPressed: () => undone++,
            ),
          );
          await _settle(tester);

          // La píldora exterior sigue midiendo 30 dp.
          final surfaceRect = tester.getRect(
            find.byKey(const ValueKey('hermes-notice-pill-surface')),
          );
          expect(
            surfaceRect.height,
            closeTo(ChatStatusPill.capsuleHeight, 0.5),
            reason: '$label: la píldora no engorda por el botón',
          );

          // El área táctil de la acción mide ≥ 48 dp.
          final actionTouch = tester.getRect(
            find.byKey(const ValueKey('hermes-notice-action')),
          );
          expect(actionTouch.height, greaterThanOrEqualTo(HermesSize.tap));
          expect(actionTouch.width, greaterThanOrEqualTo(HermesSize.tap));

          // El botón dibujado mide 24 dp de alto, radio completo y fondo acento al 14 %.
          final pillFinder = find.byKey(
            const ValueKey('hermes-notice-action-pill'),
          );
          expect(pillFinder, findsOneWidget, reason: '$label: botón pill visible');
          final pillRect = tester.getRect(pillFinder);
          expect(
            pillRect.height,
            closeTo(24, 0.5),
            reason: '$label: altura 24 dp del botón de acción',
          );
          final pillBox = tester.widget<DecoratedBox>(pillFinder);
          final pillDec = pillBox.decoration as ShapeDecoration;
          expect(pillDec.shape, isA<StadiumBorder>());
          expect(
            pillDec.color,
            colors.accent.withValues(alpha: 0.14),
            reason: '$label: fondo acento al 14 %',
          );

          // Texto de la acción en acento con peso 600.
          final labelText = tester.widget<Text>(
            find.descendant(of: pillFinder, matching: find.text('Deshacer')),
          );
          expect(labelText.style?.fontWeight, FontWeight.w600);
          final ground = Color.alphaBlend(
            colors.accent.withValues(alpha: 0.14),
            chrome.opaque,
          );
          expect(
            ThemeContrast.ratio(labelText.style!.color!, ground),
            greaterThanOrEqualTo(4.5),
            reason: '$label: contraste AA del texto de acción',
          );

          await tester.tap(find.byKey(const ValueKey('hermes-notice-action')));
          await _settle(tester);
          expect(undone, 1);
          expect(handle!.isActive, isFalse);
        },
      );
    }
  });

  group('Variante A · tarjeta con detalle largo (error)', () {
    for (final (label, themeId) in const [
      ('tema oscuro (console)', 'console'),
      ('tema claro (console-light)', 'console-light'),
    ]) {
      testWidgets(
        '$label: aviso flotante de error con detalle usa tarjeta redondeada (~20), '
        'punto + título 13 w600 + detalle 12.5 secundario + fila de botones debajo',
        (tester) async {
          _phone(tester);
          await tester.pumpWidget(_host(themeId: themeId));
          final colors = Theme.of(_ctx(tester)).hermes;
          final chrome = HermesChrome.of(colors);
          var retried = 0;

          final handle = HermesNotice.of(_ctx(tester)).show(
            id: 'var-a-error-detail',
            title: 'No se pudo enviar',
            message: 'El servidor no respondió a tiempo.',
            kind: HermesNoticeKind.error,
            action: HermesNoticeAction(
              label: 'Reintentar',
              onPressed: () => retried++,
            ),
          );
          await _settle(tester);

          // Superficie redondeada ~20 (HermesRadius.card = 22) y relleno neutro.
          final surfaceBox = tester.widget<DecoratedBox>(
            find.byKey(const ValueKey('hermes-notice-pill-surface')),
          );
          final dec = surfaceBox.decoration as ShapeDecoration;
          expect(dec.color, chrome.opaque);
          final shape = dec.shape as RoundedRectangleBorder;
          final radius = shape.borderRadius.resolve(TextDirection.ltr);
          expect(radius.topLeft.x, inInclusiveRange(18, 24));
          expect(shape.side.color.a, lessThan(chrome.line.a));

          // Punto rojo (error) con contraste ≥ 3:1, sin insignia circular de 32 dp ni HermesSheen.
          expect(find.byKey(const ValueKey('hermes-notice-dot')), findsOneWidget);
          expect(find.byKey(const ValueKey('hermes-notice-badge')), findsNothing);
          expect(find.byType(HermesSheen), findsNothing);

          // Título en 13 w600 y detalle en 12.5 secundario.
          final titleWidget = tester.widget<Text>(find.text('No se pudo enviar'));
          expect(titleWidget.style?.fontSize, 13);
          expect(titleWidget.style?.fontWeight, FontWeight.w600);
          expect(titleWidget.style?.color, colors.textPrimary);

          final detailWidget = tester.widget<Text>(
            find.text('El servidor no respondió a tiempo.'),
          );
          expect(detailWidget.style?.fontSize, 12.5);
          expect(detailWidget.style?.color, colors.textSecondary);

          // Botón debajo del detalle.
          final detailRect = tester.getRect(
            find.text('El servidor no respondió a tiempo.'),
          );
          final actionPillRect = tester.getRect(
            find.byKey(const ValueKey('hermes-notice-action-pill')),
          );
          expect(
            actionPillRect.top,
            greaterThanOrEqualTo(detailRect.bottom - 1),
            reason: '$label: la fila de botones va debajo del detalle',
          );
          expect(actionPillRect.height, closeTo(24, 0.5));

          await tester.tap(find.byKey(const ValueKey('hermes-notice-action')));
          await _settle(tester);
          expect(retried, 1);
          expect(handle!.isActive, isFalse);
        },
      );
    }

    testWidgets(
      'HermesNoticeCard independiente usa diseño variante A sin HermesSheen ni '
      'insignia de 32 dp y escala a 2x en 320 dp sin desbordes',
      (tester) async {
        _phone(tester, size: const Size(320, 640));
        await tester.pumpWidget(
          _host(
            themeId: 'console',
            textScale: 2,
            child: Padding(
              padding: const EdgeInsets.all(HermesSpace.x4),
              child: HermesNoticeCard(
                noticeKey: const ValueKey('standalone-card'),
                kind: HermesNoticeKind.error,
                title: 'No se pudo enviar',
                message: 'El servidor no respondió a tiempo.',
                action: HermesNoticeAction(label: 'Reintentar', onPressed: () {}),
                onDismissed: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(HermesSheen), findsNothing);
        expect(find.byKey(const ValueKey('hermes-notice-badge')), findsNothing);
        expect(find.byKey(const ValueKey('hermes-notice-dot')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('hermes-notice-action-pill')),
          findsOneWidget,
        );
      },
    );
  });

  group('Variante A · detalle al abrir un aviso (_ReviewDetail)', () {
    for (final (label, themeId) in const [
      ('tema oscuro (console)', 'console'),
      ('tema claro (console-light)', 'console-light'),
    ]) {
      testWidgets(
        '$label: cabecera con icono circular (acento 18 %), título y subtítulo; '
        'filas con ✓ en success, fondo sutil 4 % y chip de código; pie con Copiar y Cerrar',
        (tester) async {
          _phone(tester);
          String? copied;
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            (call) async {
              if (call.method == 'Clipboard.setData') {
                copied = (call.arguments as Map)['text'] as String?;
              }
              return null;
            },
          );
          addTearDown(
            () => tester.binding.defaultBinaryMessenger
                .setMockMethodCallHandler(SystemChannels.platform, null),
          );

          await tester.pumpWidget(
            _host(
              themeId: themeId,
              child: const ReviewNoticeRow(
                text:
                    "Revisión de automejora: Skill 'xy-core-local-model-strata' "
                    'parchada (Un cambio) · Memoria: 1 entrada añadida',
              ),
            ),
          );
          await tester.pumpAndSettle();

          final colors = Theme.of(
            tester.element(find.byType(ReviewNoticeRow)),
          ).hermes;

          await tester.tap(find.byKey(const ValueKey('review-notice-pill')));
          await tester.pumpAndSettle();

          final sheet = find.byKey(const ValueKey('review-notice-detail'));
          expect(sheet, findsOneWidget);

          // 1. Cabecera: círculo de icono de 30 dp con acento al 18 %, título y subtítulo.
          final iconCircle = find.descendant(
            of: sheet,
            matching: find.byKey(const ValueKey('notice-detail-icon')),
          );
          expect(iconCircle, findsOneWidget);
          expect(tester.getSize(iconCircle), const Size.square(30));
          final iconBox = tester.widget<DecoratedBox>(
            find.descendant(of: iconCircle, matching: find.byType(DecoratedBox)).first,
          );
          final iconDec = iconBox.decoration as BoxDecoration;
          expect(iconDec.shape, BoxShape.circle);
          expect(iconDec.color, colors.accent.withValues(alpha: 0.18));

          expect(
            find.descendant(of: sheet, matching: find.text('Revisión de automejora')),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: sheet,
              matching: find.text('Hecho por Hermes tras tu último turno'),
            ),
            findsOneWidget,
          );

          // 2. Filas con marca ✓ en success y fondo sutil (4 % de textPrimary).
          final row0 = find.byKey(const ValueKey(('review-notice-action', 0)));
          final row1 = find.byKey(const ValueKey(('review-notice-action', 1)));
          expect(row0, findsOneWidget);
          expect(row1, findsOneWidget);
          final rowDec =
              tester.widget<DecoratedBox>(row0).decoration as BoxDecoration;
          expect(rowDec.color, colors.textPrimary.withValues(alpha: 0.04));

          final check0 = tester.widget<Icon>(
            find.byKey(const ValueKey(('notice-detail-check', 0))),
          );
          expect(check0.icon, HIcons.check_rounded);

          // 3. Código en línea con chip tonal.
          final codeChip = find.byKey(const ValueKey('notice-detail-code-chip'));
          expect(codeChip, findsOneWidget);
          expect(
            find.descendant(
              of: codeChip,
              matching: find.text('xy-core-local-model-strata'),
            ),
            findsOneWidget,
          );

          // 4. Pie con botones «Copiar» y «Cerrar».
          final copyBtn = find.byKey(const ValueKey('notice-detail-copy'));
          final closeBtn = find.byKey(const ValueKey('notice-detail-close'));
          expect(copyBtn, findsOneWidget);
          expect(closeBtn, findsOneWidget);
          expect(
            find.descendant(of: copyBtn, matching: find.text('Copiar')),
            findsOneWidget,
          );
          expect(
            find.descendant(of: closeBtn, matching: find.text('Cerrar')),
            findsOneWidget,
          );
          expect(tester.getSize(copyBtn).height, greaterThanOrEqualTo(48));
          expect(tester.getSize(closeBtn).height, greaterThanOrEqualTo(48));

          // Copiar escribe en portapapeles.
          await tester.tap(copyBtn);
          await _settle(tester);
          expect(copied, contains('xy-core-local-model-strata'));

          // Cerrar cierra la hoja.
          await tester.tap(closeBtn);
          await tester.pumpAndSettle();
          expect(sheet, findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets(
      'showHermesNoticeDetail abre la hoja equivalente con 320 dp y texto 2x '
      'sin desbordes',
      (tester) async {
        _phone(tester, size: const Size(320, 640));
        await tester.pumpWidget(_host(themeId: 'console', textScale: 2));
        final open = showHermesNoticeDetail(
          context: _ctx(tester),
          title: 'Detalle del aviso',
          subtitle: 'Hecho por Hermes tras tu último turno',
          items: const [
            'Skill `xy-core-local-model-strata` parchada (Un cambio)',
            'Memoria: 1 entrada añadida',
          ],
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('hermes-notice-detail')), findsOneWidget);
        expect(find.byKey(const ValueKey('notice-detail-code-chip')), findsOneWidget);
        expect(find.byKey(const ValueKey('notice-detail-copy')), findsOneWidget);
        expect(find.byKey(const ValueKey('notice-detail-close')), findsOneWidget);
        expect(tester.takeException(), isNull);

        final closeBtn = find.byKey(const ValueKey('notice-detail-close'));
        await tester.ensureVisible(closeBtn);
        await tester.pumpAndSettle();
        await tester.tap(closeBtn);
        await tester.pumpAndSettle();
        await open;
        expect(find.byKey(const ValueKey('hermes-notice-detail')), findsNothing);
      },
    );
  });

  testWidgets(
    'los 26 temas (claros y oscuros) mantienen relleno neutro y contraste '
    'en punto (≥ 3:1), textos y botón de acción (≥ 4.5:1)',
    (tester) async {
      _phone(tester);
      for (final preset in AppTheme.presets) {
        await tester.pumpWidget(_host(themeId: preset.id));
        await tester.pumpAndSettle();
        final colors = Theme.of(_ctx(tester)).hermes;
        final chrome = HermesChrome.of(colors);
        final notices = HermesNotice.of(_ctx(tester));

        for (final kind in HermesNoticeKind.values) {
          final handle = notices.show(
            id: 't26-${preset.id}-${kind.name}',
            title: 'Aviso',
            message: kind == HermesNoticeKind.error ? '' : 'detalle corto',
            kind: kind,
            action: HermesNoticeAction(label: 'Ir', onPressed: () {}),
          );
          await _settle(tester);

          final surface = tester.widget<DecoratedBox>(
            find.byKey(const ValueKey('hermes-notice-pill-surface')),
          );
          expect(
            (surface.decoration as ShapeDecoration).color,
            chrome.opaque,
            reason: '${preset.id}/${kind.name}: relleno neutro',
          );

          final dot = tester.widget<DecoratedBox>(
            find.byKey(const ValueKey('hermes-notice-dot')),
          );
          final dotColor = (dot.decoration as BoxDecoration).color!;
          expect(
            ThemeContrast.ratio(dotColor, chrome.opaque),
            greaterThanOrEqualTo(3.0),
            reason: '${preset.id}/${kind.name}: punto ≥ 3:1',
          );

          final actionText = tester.widget<Text>(
            find.descendant(
              of: find.byKey(const ValueKey('hermes-notice-action-pill')),
              matching: find.text('Ir'),
            ),
          );
          final actionGround = Color.alphaBlend(
            colors.accent.withValues(alpha: 0.14),
            chrome.opaque,
          );
          expect(
            ThemeContrast.ratio(actionText.style!.color!, actionGround),
            greaterThanOrEqualTo(4.5),
            reason: '${preset.id}/${kind.name}: acción ≥ 4.5:1',
          );

          handle?.dismiss();
          await _settle(tester);
        }
        expect(tester.takeException(), isNull, reason: preset.id);
      }
    },
  );
}
