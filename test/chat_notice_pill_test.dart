// Ronda 150 (el propietario, variante C de v71): los avisos del chat se quedan en la
// franja de la cabecera con la receta de la píldora de estado: dibujo de 30 dp,
// relleno mate sin aro dorado, texto en HermesType.support en tinta normal,
// punto de 6 dp con el color del estado (o giro pequeño si trabaja), detalle
// acortado solo en límite de palabra antes de la acción «Ir ›», y toques ≥48 dp
// sin inflar el dibujo.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/gel_surface.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/theme/hermes_tokens.dart';
import 'package:hermes_android/core/theme/theme_contrast.dart';
import 'package:hermes_android/core/widgets/chat_status_pill.dart';
import 'package:hermes_android/core/widgets/floating_chat_header.dart';
import 'package:hermes_android/core/widgets/hermes_notice.dart';
import 'package:hermes_android/core/widgets/island.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import 'support/design_shots.dart';

const _detail = 'En cola: esperando un hueco en el servidor remoto';
const _shortDetail = 'revisar el README';

final _navKey = GlobalKey<NavigatorState>();

Widget _chatApp({bool dark = true, VoidCallback? onContentTap}) => MaterialApp(
  navigatorKey: _navKey,
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: dark ? AppTheme.hermesRedDark : AppTheme.fromId('light'),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: true),
    child: child!,
  ),
  home: Scaffold(
    body: Stack(
      children: [
        Positioned.fill(
          // What the transcript puts under the header: tappable everywhere.
          child: onContentTap == null
              ? const SizedBox.expand()
              : GestureDetector(
                  key: const ValueKey('content-under-header'),
                  behavior: HitTestBehavior.opaque,
                  onTap: onContentTap,
                  child: const SizedBox.expand(),
                ),
        ),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: FloatingChatHeader(
            title: 'xPeta',
            glass: true,
            faces: const SizedBox.shrink(),
            leading: FloatingHeaderButton(
              key: const ValueKey('menu'),
              icon: HIcons.menu_rounded,
              tooltip: 'Menú',
              onPressed: () {},
            ),
            trailingSecondary: FloatingHeaderButton(
              key: const ValueKey('panel'),
              icon: HIcons.view_sidebar_outlined,
              tooltip: 'Panel',
              onPressed: () {},
            ),
            trailing: FloatingHeaderButton(
              key: const ValueKey('mas'),
              icon: HIcons.more_horiz_rounded,
              tooltip: 'Más',
              onPressed: () {},
            ),
            pill: Builder(
              builder: (context) => ChatIsland(
                name: 'xPeta',
                status: IslandStatus.idle,
                restHidden: true,
                notices: HermesNotice.feedOf(context),
              ),
            ),
          ),
        ),
      ],
    ),
  ),
);

void _viewport(WidgetTester tester, double width) {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = Size(width, 844)
    ..padding = const FakeViewPadding(top: 38)
    ..viewPadding = const FakeViewPadding(top: 38);
  addTearDown(tester.view.reset);
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Finder get _lane => find.byKey(const ValueKey('floating-header-lane'));

/// Finds the drawn pill surface inside the chat header lane: the subtle 30 dp
/// pill when present, or the legacy IslandSurface otherwise (for red tests).
Finder _drawnSurface() {
  final subtle = find.descendant(
    of: _lane,
    matching: find.byKey(const ValueKey('hermes-notice-pill-surface')),
  );
  if (subtle.evaluate().isNotEmpty) return subtle.first;
  return find.descendant(of: _lane, matching: find.byType(IslandSurface)).first;
}

/// Asserts that [drawn] ends on a whole word of [original] when ellipsised.
void _expectWholeWordDetail(String drawn, String original, String reason) {
  const sep = ' · ';
  final idx = drawn.indexOf(sep);
  expect(idx, greaterThan(-1), reason: '$reason: detalle ausente en "$drawn"');
  final shown = drawn.substring(idx + sep.length);
  if (!shown.endsWith('…')) {
    expect(shown, original, reason: '$reason: detalle alterado');
    return;
  }
  final prefix = shown.substring(0, shown.length - 1);
  expect(prefix, isNotEmpty, reason: '$reason: prefijo vacío');
  expect(
    original.startsWith(prefix),
    isTrue,
    reason: '$reason: "$prefix" no es prefijo de "$original"',
  );
  if (prefix.length < original.length) {
    final nextChar = original[prefix.length];
    final boundary =
        nextChar == ' ' || nextChar == ':' || nextChar == ',' || nextChar == ';';
    expect(
      boundary,
      isTrue,
      reason:
          '$reason: detalle cortado a mitad de palabra ("$shown" de "$original")',
    );
  }
}

void main() {
  setUpAll(() async {
    await loadDesignFonts();
    for (final (family, asset) in const [
      ('HermesSymbols', 'HermesSymbols.ttf'),
      ('HermesSymbolsFilled', 'HermesSymbolsFilled.ttf'),
    ]) {
      final loader = FontLoader(family)
        ..addFont(rootBundle.load('assets/fonts/$asset'));
      await loader.load();
    }
  });

  // Tanda 1 · L1 (el propietario): «● Copiado» ocupaba casi todo el ancho de la franja.
  // La píldora mide lo que su texto más el punto y va centrada; solo crece si
  // el texto lo pide. Dibujo de 30 dp y toque de 48 dp, como siempre.
  for (final width in const [390.0, 630.0]) {
    testWidgets('franja del chat a ${width.toInt()} dp: «Copiado» mide su '
        'texto y va centrado; un texto largo sí crece', (tester) async {
      _viewport(tester, width);
      await tester.pumpWidget(_chatApp());
      await tester.pump();
      final notices = HermesNotice.ofNavigator(_navKey.currentState)!;
      final copied = notices.show(
        id: 'copiado',
        message: 'Copiado',
        kind: HermesNoticeKind.success,
      );
      await _settle(tester);

      final surface = tester.getRect(_drawnSurface());
      final line = tester.getRect(
        find.descendant(
          of: _lane,
          matching: find.byKey(const ValueKey('island-event-line')),
        ),
      );
      // Punto de 6 dp, sus huecos (x3 + x2) y el margen final x3.
      const chrome = HermesSpace.x3 + 6 + HermesSpace.x2 + HermesSpace.x3;
      expect(
        surface.width,
        closeTo(line.width + chrome, 1),
        reason:
            'a ${width.toInt()} dp «Copiado» dibuja ${surface.width} dp de '
            'ancho; su texto mide ${line.width} dp (+$chrome de punto y '
            'márgenes)',
      );
      expect(
        surface.center.dx,
        closeTo(width / 2, 0.5),
        reason: 'centrado en la franja (${surface.center.dx} vs ${width / 2})',
      );
      expect(surface.height, closeTo(ChatStatusPill.capsuleHeight, 0.5));
      final touch = tester.getRect(
        find.descendant(of: _lane, matching: find.byKey(const ValueKey('island-event'))),
      );
      expect(touch.height, greaterThanOrEqualTo(HermesSize.tap));

      copied!.dismiss();
      await _settle(tester);
      notices.show(
        id: 'largo',
        message: 'La copia de seguridad terminó y se guardó en el servidor',
      );
      await _settle(tester);
      final long = tester.getRect(_drawnSurface());
      expect(long.width, greaterThan(surface.width + 100));
      expect(long.center.dx, closeTo(width / 2, 0.5));
    });
  }

  for (final width in const [390.0, 630.0]) {
    testWidgets(
      'franja del chat a ${width.toInt()} dp: dibujo de 30 dp, sin aro dorado '
      'ni cristal líquido, y toques ≥48 dp',
      (tester) async {
        _viewport(tester, width);
        var acted = 0;
        var dismissed = 0;
        await tester.pumpWidget(_chatApp());
        await tester.pump();

        final ctx = _navKey.currentContext!;
        final colors = Theme.of(ctx).hermes;
        HermesNotice.ofNavigator(_navKey.currentState)!.show(
          id: 'in-app-notice-approval-demo',
          icon: HIcons.verified_user_outlined,
          tint: colors.warning,
          title: 'Hermes te necesita',
          message: _detail,
          action: HermesNoticeAction(
            label: 'Ir',
            onPressed: () => acted++,
            closesNotice: false,
          ),
          showDismiss: true,
          dismissLabel: 'Descartar',
          priority: HermesNoticePriority.high,
          sticky: true,
          onClosed: () => dismissed++,
        );
        await _settle(tester);

        // 1. Alto dibujado de la pastilla: 30 dp (ChatStatusPill.capsuleHeight).
        final surfaceRect = tester.getRect(_drawnSurface());
        expect(
          surfaceRect.height,
          closeTo(ChatStatusPill.capsuleHeight, 0.5),
          reason:
              'a ${width.toInt()} dp la pastilla dibuja ${surfaceRect.height} dp '
              '(esperado ${ChatStatusPill.capsuleHeight} dp)',
        );

        // 2. Sin aro dorado ni cristal líquido (gel) en la pastilla.
        expect(
          find.descendant(of: _lane, matching: find.byType(HermesGelSurface)),
          findsNothing,
        );
        expect(
          find.descendant(of: _lane, matching: find.byType(BackdropFilter)),
          findsNothing,
        );

        // 3. Letra del paso pequeño de la escala (HermesType.support = 12.5).
        final lineFinder = find.descendant(
          of: _lane,
          matching: find.byKey(const ValueKey('island-event-line')),
        );
        final paragraph = tester.renderObject<RenderParagraph>(lineFinder);
        final baseStyle = paragraph.text.style;
        expect(baseStyle?.fontSize, HermesType.supportSize);
        expect(baseStyle?.fontWeight, isNot(FontWeight.w700));

        // 4. Acción «Ir» visible en acento y con toque ≥48 dp, antes del cierre.
        final actionFinder = find.byKey(const ValueKey('hermes-notice-action'));
        final dismissFinder = find.byKey(const ValueKey('island-event-dismiss'));
        expect(actionFinder.hitTestable(), findsOneWidget);
        expect(dismissFinder.hitTestable(), findsOneWidget);

        final actionRect = tester.getRect(actionFinder);
        final dismissRect = tester.getRect(dismissFinder);
        expect(actionRect.height, greaterThanOrEqualTo(48));
        expect(actionRect.width, greaterThanOrEqualTo(48));
        expect(dismissRect.height, greaterThanOrEqualTo(48));
        expect(dismissRect.width, greaterThanOrEqualTo(48));
        expect(actionRect.right, lessThanOrEqualTo(dismissRect.left + 0.5));
        expect(actionRect.right, lessThanOrEqualTo(width));
        expect(dismissRect.right, lessThanOrEqualTo(width));

        // El texto «Ir» va en el botón pequeño de acento (variante A), con
        // contraste AA garantizado sobre el relleno acento al 14 %.
        final actionPill = find.descendant(
          of: actionFinder,
          matching: find.byKey(const ValueKey('hermes-notice-action-pill')),
        );
        expect(actionPill, findsOneWidget);
        expect(tester.getRect(actionPill).height, closeTo(24, 0.5));
        final actionText = tester.widget<Text>(
          find.descendant(of: actionFinder, matching: find.text('Ir')),
        );
        final chrome = HermesChrome.of(colors);
        final actionGround = Color.alphaBlend(
          colors.accent.withValues(alpha: 0.14),
          chrome.opaque,
        );
        expect(
          actionText.style?.color,
          ThemeContrast.adjustForContrast(
            colors.accentText,
            [actionGround],
            minimum: 4.5,
          ),
        );
        expect(
          ThemeContrast.ratio(actionText.style!.color!, actionGround),
          greaterThanOrEqualTo(4.5),
        );

        // Las cápsulas de la cabecera siguen sin solaparse.
        final startCapsule = tester.getRect(
          find.byKey(const ValueKey('floating-header-capsule-start')),
        );
        final endCapsule = tester.getRect(
          find.byKey(const ValueKey('floating-header-capsule-end')),
        );
        expect(surfaceRect.overlaps(startCapsule), isFalse);
        expect(surfaceRect.overlaps(endCapsule), isFalse);

        // Toque en acción y en cerrar.
        await tester.tap(actionFinder);
        await _settle(tester);
        expect(acted, 1);

        await tester.tap(dismissFinder);
        await _settle(tester);
        expect(dismissed, 1);
      },
    );

    testWidgets(
      'franja del chat a ${width.toInt()} dp: el detalle nunca se corta a '
      'mitad de palabra',
      (tester) async {
        _viewport(tester, width);
        await tester.pumpWidget(_chatApp());
        await tester.pump();

        final ctx = _navKey.currentContext!;
        final colors = Theme.of(ctx).hermes;
        HermesNotice.ofNavigator(_navKey.currentState)!.show(
          id: 'in-app-notice-word-boundary',
          icon: HIcons.verified_user_outlined,
          tint: colors.warning,
          title: 'Hermes te necesita',
          message: _detail,
          action: HermesNoticeAction(
            label: 'Ir',
            onPressed: () {},
            closesNotice: false,
          ),
          showDismiss: true,
          dismissLabel: 'Descartar',
          priority: HermesNoticePriority.high,
          sticky: true,
        );
        await _settle(tester);

        final lineFinder = find.descendant(
          of: _lane,
          matching: find.byKey(const ValueKey('island-event-line')),
        );
        expect(lineFinder, findsOneWidget);
        final paragraph = tester.renderObject<RenderParagraph>(lineFinder);
        final renderedText = paragraph.text.toPlainText();
        expect(
          paragraph.didExceedMaxLines,
          isFalse,
          reason:
              'a ${width.toInt()} dp RenderParagraph cortó el texto por '
              'ellipsis: "$renderedText"',
        );
        _expectWholeWordDetail(renderedText, _detail, 'ancho ${width.toInt()}');
      },
    );
  }

  testWidgets(
    'a 390 dp, tocar el detalle acortado muestra el texto completo y mantiene '
    'la accesibilidad del aviso y del cierre',
    (tester) async {
      _viewport(tester, 390);
      final semantics = tester.ensureSemantics();
      var dismissed = 0;
      await tester.pumpWidget(_chatApp());
      await tester.pump();

      HermesNotice.ofNavigator(_navKey.currentState)!.show(
        id: 'a11y-truncated',
        title: 'Hermes te necesita',
        message: _detail,
        action: HermesNoticeAction(label: 'Ir', onPressed: () {}),
        showDismiss: true,
        dismissLabel: 'Descartar',
        priority: HermesNoticePriority.high,
        sticky: true,
        onClosed: () => dismissed++,
      );
      await _settle(tester);

      // El lector de pantalla oye el texto completo aunque visualmente esté acortado.
      expect(
        find.bySemanticsLabel(RegExp('Hermes te necesita.*$_detail')),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel('Descartar'), findsOneWidget);

      // Tocar el texto abre el detalle completo.
      await tester.tap(
        find.descendant(
          of: _lane,
          matching: find.byKey(const ValueKey('island-event-line')),
        ),
      );
      await _settle(tester);
      expect(find.text(_detail), findsOneWidget);

      // Cerrar funciona también abierto.
      await tester.tap(find.byKey(const ValueKey('island-event-dismiss')));
      await _settle(tester);
      expect(dismissed, 1);
      semantics.dispose();
    },
  );

  // Carril de costura (ronda 150): la franja vive dentro del alto que la
  // cabecera declara. El transcript reserva FloatingChatHeader.insetFor sobre
  // su primera fila, así que si la franja se sale de ese alto, la píldora (o un
  // evento de la isla) tapa el primer mensaje y se traga su toque (el
  // reintento de historial dejó de responder). Dibujo y toque, por separado.
  testWidgets(
    'la franja cabe en el alto que declara la cabecera: lo que queda bajo '
    'ella recibe su toque, no la píldora',
    (tester) async {
      _viewport(tester, 390);
      var under = 0;
      await tester.pumpWidget(_chatApp(onContentTap: () => under++));
      await tester.pump();

      HermesNotice.ofNavigator(_navKey.currentState)!.show(
        id: 'lane-inside-header',
        title: 'Hermes te necesita',
        message: _detail,
        action: HermesNoticeAction(
          label: 'Ir',
          onPressed: () {},
          closesNotice: false,
        ),
        showDismiss: true,
        dismissLabel: 'Descartar',
        priority: HermesNoticePriority.high,
        sticky: true,
      );
      await _settle(tester);

      final inset = FloatingChatHeader.insetFor(
        tester.element(find.byType(FloatingChatHeader)),
      );
      final island = tester.getRect(find.byKey(const ValueKey('island')));
      final drawn = tester.getRect(_drawnSurface());
      // Dibujo: 30 dp. Toque: 48 dp. Los dos, dentro del alto declarado.
      expect(drawn.height, closeTo(ChatStatusPill.capsuleHeight, 0.5));
      expect(island.height, greaterThanOrEqualTo(HermesSize.tap));
      expect(
        island.bottom,
        lessThanOrEqualTo(inset),
        reason: 'el toque de la píldora $island sale del alto declarado $inset',
      );

      // Justo bajo el alto declarado manda lo que hay debajo (el primer
      // mensaje, el reintento de historial), no la píldora.
      await tester.tapAt(Offset(island.center.dx, inset + 1));
      await _settle(tester);
      expect(under, 1);
      expect(find.text(_detail), findsNothing, reason: 'la píldora no se abre');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('el detalle corto entra entero a 390 dp sin puntos suspensivos', (
    tester,
  ) async {
    _viewport(tester, 390);
    await tester.pumpWidget(_chatApp());
    await tester.pump();

    HermesNotice.ofNavigator(_navKey.currentState)!.show(
      id: 'short-detail',
      title: 'Te necesita',
      message: _shortDetail,
      action: HermesNoticeAction(label: 'Ir', onPressed: () {}),
      showDismiss: true,
      dismissLabel: 'Descartar',
      priority: HermesNoticePriority.high,
      sticky: true,
    );
    await _settle(tester);

    final lineFinder = find.descendant(
      of: _lane,
      matching: find.byKey(const ValueKey('island-event-line')),
    );
    final paragraph = tester.renderObject<RenderParagraph>(lineFinder);
    expect(paragraph.didExceedMaxLines, isFalse);
    expect(paragraph.text.toPlainText(), 'Te necesita · $_shortDetail');
  });

  group('fitNoticeDetailAtWordBoundary', () {
    const style = HermesType.support;
    const scaler = TextScaler.noScaling;

    double measure(String s) {
      final p = TextPainter(
        text: TextSpan(text: s, style: style),
        maxLines: 1,
        textScaler: scaler,
        textDirection: TextDirection.ltr,
      )..layout();
      final w = p.width;
      p.dispose();
      return w;
    }

    test('devuelve el texto entero si cabe en el ancho', () {
      const text = 'En cola: revisar el README';
      final got = fitNoticeDetailAtWordBoundary(
        text: text,
        maxWidth: measure(text) + 4,
        style: style,
        textScaler: scaler,
        textDirection: TextDirection.ltr,
      );
      expect(got, text);
    });

    test('corta en el último espacio antes del límite y añade puntos suspensivos', () {
      const text = 'En cola: esperando un hueco en el servidor';
      // Ancho justo para "En cola: esperando…" pero no para "En cola: esperando un…"
      final fitWidth = measure('En cola: esperando…') + 2;
      final got = fitNoticeDetailAtWordBoundary(
        text: text,
        maxWidth: fitWidth,
        style: style,
        textScaler: scaler,
        textDirection: TextDirection.ltr,
      );
      expect(got, 'En cola: esperando…');
    });

    test('limpia puntuación colgante antes de los puntos suspensivos', () {
      const text = 'En cola: esperando un hueco';
      final fitWidth = measure('En cola…') + 2;
      final got = fitNoticeDetailAtWordBoundary(
        text: text,
        maxWidth: fitWidth,
        style: style,
        textScaler: scaler,
        textDirection: TextDirection.ltr,
      );
      expect(got, 'En cola…');
    });

    test('devuelve null si ni la primera palabra entera cabe con ellipsis', () {
      const text = 'Extraordinariamente largo';
      final tooTight = measure('Extra…');
      final got = fitNoticeDetailAtWordBoundary(
        text: text,
        maxWidth: tooTight,
        style: style,
        textScaler: scaler,
        textDirection: TextDirection.ltr,
      );
      expect(got, isNull);
    });

    test('devuelve null con texto vacío o ancho no positivo', () {
      expect(
        fitNoticeDetailAtWordBoundary(
          text: '   ',
          maxWidth: 200,
          style: style,
          textScaler: scaler,
          textDirection: TextDirection.ltr,
        ),
        isNull,
      );
      expect(
        fitNoticeDetailAtWordBoundary(
          text: 'Hola mundo',
          maxWidth: 0,
          style: style,
          textScaler: scaler,
          textDirection: TextDirection.ltr,
        ),
        isNull,
      );
    });
  });

  testWidgets(
    'los cuatro estados pintan solo el punto/giro y la acción en color, '
    'texto en tinta normal y dibujo de 30 dp sin aro dorado',
    (tester) async {
      _viewport(tester, 390);
      await tester.pumpWidget(_chatApp());
      await tester.pump();
      final ctx = _navKey.currentContext!;
      final colors = Theme.of(ctx).hermes;
      final chrome = HermesChrome.of(colors);
      final notices = HermesNotice.ofNavigator(_navKey.currentState)!;

      // 1. Te necesita (ámbar)
      notices.show(
        id: 'st-needs',
        title: 'Te necesita',
        message: 'revisar el README',
        kind: HermesNoticeKind.warning,
        priority: HermesNoticePriority.high,
        sticky: true,
        action: HermesNoticeAction(label: 'Ir', onPressed: () {}),
        showDismiss: true,
      );
      await _settle(tester);
      expect(
        tester.getRect(_drawnSurface()).height,
        closeTo(ChatStatusPill.capsuleHeight, 0.5),
      );
      final pillBox = tester.widget<DecoratedBox>(_drawnSurface());
      final pillDec = pillBox.decoration as ShapeDecoration;
      expect(pillDec.color, chrome.opaque, reason: 'relleno neutro sin tinte');
      final pillShape = pillDec.shape as StadiumBorder;
      expect(
        pillShape.side.color,
        chrome.line.withValues(alpha: chrome.line.a * 0.5),
        reason: 'borde suave neutro, sin aro dorado',
      );
      final dotNeeds = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey('hermes-notice-dot')),
      );
      expect(
        (dotNeeds.decoration as BoxDecoration).color,
        ThemeContrast.adjustForContrast(
          colors.warning,
          [chrome.opaque],
          minimum: 3.0,
        ),
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('hermes-notice-dot'))),
        const Size.square(6),
      );

      // 2. Trabajando (giro pequeño donde iría el punto)
      notices.show(
        id: 'st-working',
        title: 'Trabajando',
        message: 'Neon',
        kind: HermesNoticeKind.info,
        busy: true,
        priority: HermesNoticePriority.high,
        sticky: true,
      );
      await _settle(tester);
      expect(
        tester.getRect(_drawnSurface()).height,
        closeTo(ChatStatusPill.capsuleHeight, 0.5),
      );
      expect(find.byKey(const ValueKey('hermes-notice-spinner')), findsOneWidget);
      expect(find.byKey(const ValueKey('hermes-notice-dot')), findsNothing);

      // 3. Reconectando (acento)
      notices.show(
        id: 'st-reconnecting',
        title: 'Reconectando',
        message: 'vuelve solo',
        kind: HermesNoticeKind.info,
        priority: HermesNoticePriority.high,
        sticky: true,
      );
      await _settle(tester);
      final dotRecon = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey('hermes-notice-dot')),
      );
      expect((dotRecon.decoration as BoxDecoration).color, colors.accent);

      // 4. Falló (rojo)
      notices.show(
        id: 'st-error',
        title: 'El turno falló',
        message: '',
        kind: HermesNoticeKind.error,
        priority: HermesNoticePriority.high,
        sticky: true,
        action: HermesNoticeAction(label: 'Reenviar', onPressed: () {}),
      );
      await _settle(tester);
      final dotErr = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey('hermes-notice-dot')),
      );
      expect((dotErr.decoration as BoxDecoration).color, colors.error);
      final lineErr = tester.renderObject<RenderParagraph>(
        find.byKey(const ValueKey('island-event-line')),
      );
      expect(
        lineErr.text.style?.color,
        colors.textPrimary,
        reason: 'el texto queda en tinta normal incluso en error',
      );
    },
  );

  group('capturas visuales v72 (solo escriben si DESIGN_SHOTS_DIR está definido)', () {
    Widget chatScene() => Builder(
      builder: (context) {
        final colors = Theme.of(context).hermes;
        final topPad = MediaQuery.viewPaddingOf(context).top;
        return Scaffold(
          backgroundColor: colors.background,
          body: Stack(
            children: [
              Positioned.fill(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    16,
                    topPad + FloatingChatHeader.rowHeight + 52,
                    16,
                    16,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 9,
                          ),
                          decoration: BoxDecoration(
                            color: colors.surfaceVariant,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Text(
                            'Vale, lo miro y te digo.',
                            style: HermesType.text.copyWith(
                              color: colors.textSecondary,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Align(
                        alignment: Alignment.centerRight,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 9,
                          ),
                          decoration: BoxDecoration(
                            color: colors.accent.withValues(alpha: 0.22),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Text(
                            'Los avisos sutiles, como la píldora de abajo.',
                            style: HermesType.text.copyWith(
                              color: colors.textPrimary,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: FloatingChatHeader(
                  title: 'xPeta',
                  glass: true,
                  faces: const SizedBox.shrink(),
                  leading: FloatingHeaderButton(
                    icon: HIcons.menu_rounded,
                    tooltip: 'Menú',
                    onPressed: () {},
                  ),
                  trailingSecondary: FloatingHeaderButton(
                    icon: HIcons.view_sidebar_outlined,
                    tooltip: 'Panel',
                    onPressed: () {},
                  ),
                  trailing: FloatingHeaderButton(
                    icon: HIcons.more_horiz_rounded,
                    tooltip: 'Más',
                    onPressed: () {},
                  ),
                  pill: Builder(
                    builder: (context) => ChatIsland(
                      name: 'xPeta',
                      status: IslandStatus.idle,
                      restHidden: true,
                      notices: HermesNotice.feedOf(context),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );

    Future<void> captureFrame(WidgetTester tester, String name) async {
      final dir = Platform.environment['DESIGN_SHOTS_DIR'];
      if (dir == null || dir.isEmpty) return;
      final boundary =
          tester.renderObject(find.byKey(designShotKey))
              as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        Directory(dir).createSync(recursive: true);
        File('$dir/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
      });
    }

    Future<GlobalKey<NavigatorState>> pumpScene(
      WidgetTester tester,
      Size size,
    ) async {
      final nav = GlobalKey<NavigatorState>();
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = size
        ..padding = const FakeViewPadding(top: 24)
        ..viewPadding = const FakeViewPadding(top: 24);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        RepaintBoundary(
          key: designShotKey,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            navigatorKey: nav,
            locale: const Locale('es'),
            localizationsDelegates: Strings.localizationsDelegates,
            supportedLocales: Strings.supportedLocales,
            theme: AppTheme.fromId('console'),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: chatScene(),
          ),
        ),
      );
      await tester.pump();
      return nav;
    }

    testWidgets('captura 390 dp y 630 dp en oscuro', (tester) async {
      for (final (width, file) in const [
        (390.0, 'franja-390-oscuro'),
        (630.0, 'franja-630-oscuro'),
      ]) {
        final nav = await pumpScene(tester, Size(width, 320));
        final colors = Theme.of(nav.currentContext!).hermes;
        HermesNotice.ofNavigator(nav.currentState)!.show(
          id: 'shot-$width',
          icon: HIcons.verified_user_outlined,
          tint: colors.warning,
          title: 'Hermes te necesita',
          message: _detail,
          action: HermesNoticeAction(
            label: 'Ir',
            onPressed: () {},
            closesNotice: false,
          ),
          showDismiss: true,
          dismissLabel: 'Descartar',
          priority: HermesNoticePriority.high,
          sticky: true,
        );
        await _settle(tester);
        expect(tester.takeException(), isNull);
        await captureFrame(tester, file);
      }
    });

    testWidgets('captura «Copiado» a 390 dp y 630 dp en oscuro', (
      tester,
    ) async {
      for (final (width, file) in const [
        (390.0, 'copiado-390-oscuro'),
        (630.0, 'copiado-630-oscuro'),
      ]) {
        final nav = await pumpScene(tester, Size(width, 320));
        HermesNotice.ofNavigator(nav.currentState)!.show(
          id: 'copiado-$width',
          message: 'Copiado',
          kind: HermesNoticeKind.success,
        );
        await _settle(tester);
        expect(tester.takeException(), isNull);
        await captureFrame(tester, file);
      }
    });

    testWidgets('captura los cuatro estados en la franja (oscuro)', (
      tester,
    ) async {
      final nav = await pumpScene(tester, const Size(390, 320));
      final notices = HermesNotice.ofNavigator(nav.currentState)!;

      // 1. Te necesita
      notices.show(
        id: 'shot-st-needs',
        title: 'Te necesita',
        message: 'revisar el README',
        kind: HermesNoticeKind.warning,
        priority: HermesNoticePriority.high,
        sticky: true,
        action: HermesNoticeAction(label: 'Ir', onPressed: () {}),
        showDismiss: true,
      );
      await _settle(tester);
      await captureFrame(tester, 'estado-1-te-necesita');

      // 2. Trabajando
      notices.show(
        id: 'shot-st-working',
        title: 'Trabajando',
        message: 'Neon',
        kind: HermesNoticeKind.info,
        busy: true,
        priority: HermesNoticePriority.high,
        sticky: true,
      );
      await _settle(tester);
      await captureFrame(tester, 'estado-2-trabajando');

      // 3. Reconectando
      notices.show(
        id: 'shot-st-reconnecting',
        title: 'Reconectando',
        message: 'vuelve solo',
        kind: HermesNoticeKind.info,
        priority: HermesNoticePriority.high,
        sticky: true,
      );
      await _settle(tester);
      await captureFrame(tester, 'estado-3-reconectando');

      // 4. Falló
      notices.show(
        id: 'shot-st-error',
        title: 'El turno falló',
        message: '',
        kind: HermesNoticeKind.error,
        priority: HermesNoticePriority.high,
        sticky: true,
        action: HermesNoticeAction(label: 'Reenviar', onPressed: () {}),
        showDismiss: true,
      );
      await _settle(tester);
      await captureFrame(tester, 'estado-4-fallo');

      expect(tester.takeException(), isNull);
    });
  });
}
