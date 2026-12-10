// La ventana de «Novedades de esta versión»: a 390 dp es una página entera,
// a 630 dp (Fold abierto) una hoja ancha centrada; con texto grande no
// desborda. Reabrirla desde Acerca de no toca la marca.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/screens/about_screen.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/whats_new/whats_new_entries.dart';
import 'package:hermes_android/core/whats_new/whats_new_gate.dart';
import 'package:hermes_android/core/whats_new/whats_new_sheet.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _openKey = ValueKey('open-whats-new');
const _page = ValueKey('whats-new-page');
const _surface = ValueKey('whats-new-surface');
const _list = ValueKey('whats-new-list');
const _done = ValueKey('whats-new-done');
const _fullLog = ValueKey('whats-new-full-log');

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void _sized(WidgetTester tester, double width, double height) {
  tester.view.devicePixelRatio = 3;
  tester.view.physicalSize = Size(width * 3, height * 3);
  addTearDown(tester.view.reset);
}

Widget _app({required Widget home, Locale locale = const Locale('es')}) =>
    MaterialApp(
      theme: AppTheme.fromId('dark'),
      locale: locale,
      localizationsDelegates: Strings.localizationsDelegates,
      supportedLocales: Strings.supportedLocales,
      home: home,
    );

void main() {
  for (final (width, height, wide) in [
    (390.0, 844.0, false),
    (630.0, 900.0, true),
  ]) {
    for (final locale in const [Locale('es'), Locale('de')]) {
      testWidgets('${width.toInt()} dp, texto al 200 %, $locale: '
          '${wide ? 'hoja ancha' : 'página entera'} sin desbordar; '
          '«Ver el registro completo» y «Entendido»', (tester) async {
        _sized(tester, width, height);
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final opened = <Uri>[];
        await tester.pumpWidget(
          _app(
            locale: locale,
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    key: _openKey,
                    onPressed: () => showWhatsNew(
                      context,
                      release: whatsNewLatest,
                      openLink: (_, uri) => opened.add(uri),
                    ),
                    child: const Text('x'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.byKey(_openKey));
        await _settle(tester);

        expect(find.byKey(wide ? _surface : _page), findsOneWidget);
        expect(find.byKey(wide ? _page : _surface), findsNothing);
        if (wide) {
          final surface = tester.getSize(find.byKey(_surface));
          expect(surface.width, greaterThan(width * 0.8),
              reason: 'hoja ancha, no un diálogo estrecho');
        }
        // Done and the full log stay on screen while the list scrolls.
        expect(find.byKey(_done).hitTestable(), findsOneWidget);
        expect(find.byKey(_fullLog).hitTestable(), findsOneWidget);

        final s = lookupStrings(locale);
        // La lista es perezosa: el encabezado de la comunidad y cada autor
        // solo existen una vez que se llega a ellos, y un autor puede repetirse
        // (varios PR de la misma persona).
        final scrollable = find
            .descendant(of: find.byKey(_list), matching: find.byType(Scrollable))
            .first;
        await tester.scrollUntilVisible(
          find.text(s.whatsNewCommunityHeader.toUpperCase()),
          300,
          scrollable: scrollable,
        );
        expect(find.text(s.whatsNewCommunityHeader.toUpperCase()),
            findsOneWidget);
        for (final credit in whatsNewLatest.shippedCredits) {
          final row = find.byKey(
            ValueKey('whats-new-credit-${credit.numbers.first}'),
          );
          await tester.scrollUntilVisible(row, 300, scrollable: scrollable);
          expect(row, findsOneWidget);
          expect(
            find.descendant(of: row, matching: find.text(credit.author)),
            findsOneWidget,
          );
        }
        expect(tester.takeException(), isNull);

        await tester.tap(find.byKey(_fullLog));
        await tester.pump();
        expect(opened, [Uri.parse(kWhatsNewFullLogUrl)]);

        await tester.tap(find.byKey(_done));
        await _settle(tester);
        expect(find.byKey(_page), findsNothing);
        expect(find.byKey(_surface), findsNothing);
      });
    }
  }

  for (final (width, height) in const [(390.0, 844.0), (630.0, 900.0)]) {
    for (final scale in const [1.0, 2.0]) {
      testWidgets('${width.toInt()} dp, texto al ${(scale * 100).toInt()} %: '
          'arriba el objetivo y «Cómo se usa», dentro de la lista; cada '
          'destacado con su título y su frase; cada crédito con su corazón '
          'y su aportación', (tester) async {
        _sized(tester, width, height);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final semantics = tester.ensureSemantics();
        await tester.pumpWidget(
          _app(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  key: _openKey,
                  onPressed: () => showWhatsNew(
                    context,
                    release: whatsNewLatest,
                    openLink: (_, _) {},
                  ),
                  child: const Text('x'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.byKey(_openKey));
        await _settle(tester);
        final s = lookupStrings(const Locale('es'));
        final colors = AppTheme.fromId('dark').hermes;
        final list = find.byKey(_list);
        final scrollable = find
            .descendant(of: list, matching: find.byType(Scrollable))
            .first;

        // La introducción va con la lista (y se desplaza con ella), no
        // fija en la cabecera de la hoja: con texto grande no se la come.
        for (final text in [
          s.whatsNewIntro,
          s.whatsNewHowToTitle,
          s.whatsNewHowToBody,
        ]) {
          final found = find.descendant(of: list, matching: find.text(text));
          await tester.scrollUntilVisible(found, 200, scrollable: scrollable);
          expect(found, findsOneWidget, reason: text);
        }
        expect(find.text(s.whatsNewIntro), findsOneWidget);

        for (final h in whatsNewLatest.highlights) {
          final row = find.byKey(ValueKey('whats-new-highlight-${h.text.name}'));
          await tester.scrollUntilVisible(row, 200, scrollable: scrollable);
          final title = find.descendant(
            of: row,
            matching: find.text(whatsNewCopy(s, h.title)),
          );
          expect(title, findsOneWidget, reason: '${h.text}');
          expect(
            tester.widget<Text>(title).style?.fontWeight,
            FontWeight.w600,
            reason: 'título en negrita',
          );
          final line = find.descendant(
            of: row,
            matching: find.text(whatsNewCopy(s, h.text)),
          );
          expect(line, findsOneWidget, reason: '${h.text}');
          expect(tester.widget<Text>(line).style?.color, colors.textSecondary,
              reason: 'la frase, en gris');
          final icons = tester.widgetList<Icon>(
            find.descendant(of: row, matching: find.byType(Icon)),
          );
          expect(icons, hasLength(1), reason: '${h.text}: un icono');
          expect(icons.single.color, colors.textSecondary,
              reason: '${h.text}: icono monocromo del tema');
          for (final paint in const [DecoratedBox, ColoredBox, Material]) {
            expect(
              find.descendant(of: row, matching: find.byType(paint)),
              findsNothing,
              reason: '${h.text}: sin fondo propio ($paint)',
            );
          }
          // TalkBack: una sola parada con el título y la frase.
          expect(
            find.bySemanticsLabel(
              '${whatsNewCopy(s, h.title)}\n${whatsNewCopy(s, h.text)}',
            ),
            findsOneWidget,
            reason: '${h.text}: una parada',
          );
        }

        for (final credit in whatsNewLatest.shippedCredits) {
          final row = find.byKey(
            ValueKey('whats-new-credit-${credit.numbers.first}'),
          );
          await tester.scrollUntilVisible(row, 200, scrollable: scrollable);
          final heart = find.descendant(
            of: row,
            matching: find.byIcon(HIcons.favorite_rounded),
          );
          expect(heart, findsOneWidget, reason: credit.author);
          expect(
            find.descendant(
              of: row,
              matching: find.textContaining(whatsNewCopy(s, credit.text)),
            ),
            findsOneWidget,
            reason: '${credit.author}: lo que aportó',
          );
        }
        expect(tester.takeException(), isNull);
        semantics.dispose();
      });
    }
  }

  testWidgets('tocar un crédito abre su PR', (tester) async {
    _sized(tester, 390, 844);
    final credit = whatsNewLatest.shippedCredits.first;
    final opened = <Uri>[];
    await tester.pumpWidget(
      _app(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              key: _openKey,
              onPressed: () => showWhatsNew(
                context,
                release: whatsNewLatest,
                openLink: (_, uri) => opened.add(uri),
              ),
              child: const Text('x'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(_openKey));
    await _settle(tester);
    final row = find.byKey(ValueKey('whats-new-credit-${credit.numbers.first}'));
    await tester.scrollUntilVisible(
      row,
      200,
      scrollable: find
          .descendant(of: find.byKey(_list), matching: find.byType(Scrollable))
          .first,
    );
    // scrollUntilVisible para en cuanto la fila existe (aún en la caché,
    // bajo el borde) y su último ensureVisible no se pinta: sin este pump el
    // tap usa la posición vieja, que cae sobre el pie.
    await tester.pump();
    await tester.tap(row);
    await tester.pump();
    expect(opened, [credit.url]);
  });

  testWidgets('Acerca de → «Novedades de esta versión» abre la misma ventana '
      'y no guarda marca', (tester) async {
    _sized(tester, 390, 844);
    WhatsNewGate.resetForTesting();
    SharedPreferences.setMockInitialValues({kWhatsNewSeenVersionKey: '1.4.4'});
    PackageInfo.setMockInitialValues(
      appName: 'Console',
      packageName: 'dev.xpetalab.hermes',
      version: '1.5.0',
      buildNumber: '14050',
      buildSignature: '',
    );
    await tester.pumpWidget(_app(home: const AboutScreen()));
    await tester.pump();
    final row = find.byKey(const ValueKey('about-whats-new'));
    await tester.scrollUntilVisible(row, 200);
    expect(
      find.descendant(of: row, matching: find.text('Novedades de esta versión')),
      findsOneWidget,
    );
    await tester.tap(row);
    await _settle(tester);
    expect(find.byKey(_page), findsOneWidget);
    await tester.tap(find.byKey(_done));
    await _settle(tester);
    expect(find.byKey(_page), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(kWhatsNewSeenVersionKey), '1.4.4');
    final gate = WhatsNewGate(prefs);
    expect(gate.due('1.5.0', upgraded: true), isNotNull,
        reason: 'reabrir no cuenta como la vez tras actualizar');
  });
}
