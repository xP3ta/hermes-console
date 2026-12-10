import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/tokens.dart' show HermesChrome;
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/theme/theme_contrast.dart';
import 'package:hermes_android/core/widgets/chat_status_pill.dart';
import 'package:hermes_android/core/widgets/hermes_app_bar.dart';
import 'package:hermes_android/core/widgets/hermes_notice.dart';
import 'package:hermes_android/core/widgets/island.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

const _card = ValueKey('hermes-notice-card-under-test');

/// App con un "composer" y un "dock" falsos pegados abajo, para medir que los
/// avisos nunca los tocan. Los insets (barra de estado, teclado) se fijan con
/// `tester.view`, igual que en el dispositivo.
Widget _app({
  String theme = 'dark',
  bool reduceMotion = false,
  double textScale = 1,
  Widget? body,
  GlobalKey<NavigatorState>? navigatorKey,
}) => MaterialApp(
  navigatorKey: navigatorKey,
  theme: AppTheme.fromId(theme),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      disableAnimations: reduceMotion,
      textScaler: TextScaler.linear(textScale),
    ),
    child: child!,
  ),
  home: Scaffold(
    body: Stack(
      children: [
        Positioned.fill(child: body ?? const SizedBox.expand()),
        const Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: SizedBox(key: ValueKey('fake-composer'), height: 72),
        ),
        const Positioned(
          left: 20,
          right: 20,
          bottom: 84,
          child: SizedBox(key: ValueKey('fake-dock'), height: 48),
        ),
      ],
    ),
  ),
);

void _phone(
  WidgetTester tester, {
  double top = 0,
  double bottom = 0,
  double keyboard = 0,
  Size size = const Size(320, 640),
}) {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size
    ..padding = FakeViewPadding(top: top, bottom: bottom)
    ..viewPadding = FakeViewPadding(top: top, bottom: bottom)
    ..viewInsets = FakeViewPadding(bottom: keyboard);
  addTearDown(tester.view.reset);
}

BuildContext _ctx(WidgetTester tester) =>
    tester.element(find.byKey(const ValueKey('fake-composer')));

Finder get _notices => find.byType(HermesNoticeCard);

/// The floating drawn pill of the notice in the top lane (30 dp subtle pill).
Finder get _surface => find
    .descendant(
      of: _notices,
      matching: find.byKey(const ValueKey('hermes-notice-pill-surface')),
    )
    .first;
Finder get _line => find.byKey(const ValueKey('island-event-line'));

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Widget _cardHost(
  Widget child, {
  bool reduceMotion = true,
  double textScale = 1,
  String theme = 'dark',
  Locale locale = const Locale('en'),
}) => MaterialApp(
  locale: locale,
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: AppTheme.fromId(theme),
  builder: (context, page) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      disableAnimations: reduceMotion,
      textScaler: TextScaler.linear(textScale),
    ),
    child: page!,
  ),
  home: Scaffold(
    body: Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: child,
      ),
    ),
  ),
);

HermesNoticeCard _sample({
  HermesNoticeKind kind = HermesNoticeKind.success,
  String? title = 'Respuesta lista',
  String message = 'Hermes termino el trabajo.',
  HermesNoticeAction? action,
  VoidCallback? onTap,
  VoidCallback? onDismissed,
  bool showDismiss = true,
  Color? tint,
  Key noticeKey = _card,
}) => HermesNoticeCard(
  noticeKey: noticeKey,
  kind: kind,
  tint: tint,
  title: title,
  message: message,
  action: action,
  onTap: onTap,
  onDismissed: onDismissed ?? () {},
  showDismiss: showDismiss,
  dismissLabel: 'Descartar',
);

void main() {
  testWidgets('the default dismiss tooltip follows the app locale', (tester) async {
    final strings = lookupStrings(const Locale('fr'));
    var dismissed = false;
    await tester.pumpWidget(
      _cardHost(
        HermesNoticeCard(
          noticeKey: _card,
          message: 'Fixture',
          onDismissed: () => dismissed = true,
          showDismiss: true,
        ),
        locale: const Locale('fr'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip(strings.inAppDismiss), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('hermes-notice-dismiss')));
    expect(dismissed, isTrue);
  });

  group('HermesNotice: posicion y solapes', () {
    // Owner (1.2.15): on a screen with an island (chats, rooms) the island
    // says the notice; nothing floats over the chat. The whole behaviour is
    // in island_test.dart; here, the lane's side of it.
    testWidgets('with an island in view the lane draws nothing of its own, '
        'and keeps the timers', (tester) async {
      _phone(tester, top: 40, bottom: 24);
      addTearDown(IslandPresenters.resetForTesting);
      final owner = Object();
      var inView = true;
      IslandPresenters.claim(owner, () => inView);
      await tester.pumpWidget(_app());
      HermesNotice.of(_ctx(tester)).show(message: 'No se pudo copiar');
      await _settle(tester);
      expect(_notices, findsNothing);
      expect(
        find.byKey(const ValueKey('hermes-notice-in-island')),
        findsOneWidget,
      );
      // The island reads it from the feed.
      final feed = HermesNotice.feedOf(_ctx(tester))!;
      expect(feed.current!.line, 'No se pudo copiar');
      expect(feed.waiting, 0);
      // Covered by another route: the usual top lane, same notice.
      inView = false;
      IslandPresenters.changed();
      await _settle(tester);
      expect(tester.getRect(_notices).top, 40 + HermesNotice.laneTop);
      expect(find.text('No se pudo copiar'), findsOneWidget);
      // In view again: back in the island.
      inView = true;
      IslandPresenters.changed();
      await _settle(tester);
      expect(_notices, findsNothing);
      // Its time is up all the same (4 s since it was shown).
      await tester.pump(const Duration(seconds: 4));
      await _settle(tester);
      expect(feed.current, isNull);
      // Released: the top lane again.
      IslandPresenters.release(owner);
      HermesNotice.of(_ctx(tester)).show(message: 'Otra vez');
      await _settle(tester);
      expect(tester.getRect(_notices).top, 40 + HermesNotice.laneTop);
    });

    testWidgets('flota ARRIBA, bajo la barra de estado y la AppBar', (
      tester,
    ) async {
      _phone(tester, top: 40, bottom: 24);
      await tester.pumpWidget(_app());
      HermesNotice.of(_ctx(tester)).show(message: 'Copiado');
      await _settle(tester);

      expect(_notices, findsOneWidget);
      final rect = tester.getRect(_surface);
      expect(
        tester.getRect(_notices).top,
        40 + HermesNotice.laneTop,
        reason: 'safe area + la fila de la AppBar, nunca dentro de ella',
      );
      // Píldora sutil centrada de 30 dp de dibujo.
      expect(rect.center.dx, closeTo(160, 0.5));
      expect(rect.left, greaterThanOrEqualTo(16));
      expect(rect.right, lessThanOrEqualTo(320 - 16));
      expect(rect.height, ChatStatusPill.capsuleHeight);
      expect(rect.bottom, lessThan(640 / 3));
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('respeta el recorte lateral (notch en horizontal)', (
      tester,
    ) async {
      _phone(tester, size: const Size(640, 320));
      tester.view
        ..padding = const FakeViewPadding(left: 44, right: 44)
        ..viewPadding = const FakeViewPadding(left: 44, right: 44);
      await tester.pumpWidget(_app());
      HermesNotice.of(_ctx(tester)).show(message: 'Copiado');
      await _settle(tester);
      final rect = tester.getRect(_surface);
      expect(rect.left, greaterThanOrEqualTo(44 + 16));
      expect(rect.right, lessThanOrEqualTo(640 - 44 - 16));
    });

    testWidgets(
      'nunca toca el composer, el dock ni el teclado (ni con texto largo)',
      (tester) async {
        _phone(tester, top: 24, bottom: 24, keyboard: 300);
        await tester.pumpWidget(_app(textScale: 1.3));
        HermesNotice.of(_ctx(tester)).show(
          title: 'Hermes respondio en un chat con un nombre bastante largo',
          message:
              'Una respuesta larga que ocupa varias lineas para comprobar que '
              'el aviso crece hacia abajo desde el borde superior y no hacia '
              'el composer.',
          kind: HermesNoticeKind.warning,
          action: const HermesNoticeAction(label: 'Ir', onPressed: _noop),
        );
        await _settle(tester);

        final notice = tester.getRect(_surface);
        final composer = tester.getRect(
          find.byKey(const ValueKey('fake-composer')),
        );
        final dock = tester.getRect(find.byKey(const ValueKey('fake-dock')));
        final keyboard = Rect.fromLTWH(0, 640 - 300, 320, 300);
        for (final other in [composer, dock, keyboard]) {
          expect(notice.overlaps(other), isFalse, reason: '$notice vs $other');
        }
        expect(tester.getRect(_notices).top, 24 + HermesNotice.laneTop);
        expect(notice.bottom, lessThan(640 / 2));
        // Una linea y una accion: el texto largo se corta, la accion no.
        expect(tester.widget<Text>(_line).maxLines, 1);
        final action = tester.getRect(
          find.byKey(const ValueKey('hermes-notice-action')),
        );
        expect(action.right, lessThanOrEqualTo(notice.right));
        expect(find.text('Ir'), findsOneWidget);
        expect(tester.takeException(), isNull);
        // Tocarlo lo abre: el texto entero, sin salirse hacia el composer.
        await tester.tap(_line);
        await _settle(tester);
        final open = tester.getRect(_surface);
        expect(open.top, 24 + HermesNotice.laneTop);
        expect(open.height, greaterThan(notice.height));
        for (final other in [composer, dock, keyboard]) {
          expect(open.overlaps(other), isFalse, reason: '$open vs $other');
        }
        expect(tester.takeException(), isNull);
      },
    );

    // Ronda 150: el aviso nunca bloquea un control de la AppBar. La «×» y la
    // acción responden MIENTRAS el aviso sigue a la vista (no porque caduque).
    for (final (label, size, message) in const [
      (
        '390 dp, aviso corto',
        Size(390, 844),
        'Este servidor no admite esta acción.',
      ),
      (
        '320 dp, aviso largo',
        Size(320, 640),
        'No se pudo guardar la habilidad porque este servidor no admite '
            'esta acción todavía.',
      ),
    ]) {
      testWidgets('con un aviso visible, la «×» y la acción de la AppBar '
          'responden ($label)', (tester) async {
        _phone(tester, top: 24, bottom: 24, size: size);
        var closed = 0;
        var submitted = 0;
        await tester.pumpWidget(
          _app(
            body: Scaffold(
              appBar: HermesAppBar(
                centerTitle: false,
                leading: IconButton(
                  key: const ValueKey('bar-close'),
                  icon: const Icon(Icons.close),
                  onPressed: () => closed++,
                ),
                title: const Text('Nueva habilidad'),
                actions: [
                  Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: FilledButton(
                      key: const ValueKey('bar-submit'),
                      onPressed: () => submitted++,
                      child: const Text('Crear'),
                    ),
                  ),
                ],
              ),
              body: const SizedBox.expand(),
            ),
          ),
        );
        HermesNotice.of(
          _ctx(tester),
        ).show(message: message, kind: HermesNoticeKind.warning);
        await _settle(tester);
        expect(_notices, findsOneWidget);

        final close = find.byKey(const ValueKey('bar-close'));
        final submit = find.byKey(const ValueKey('bar-submit'));
        await tester.tap(close);
        await tester.pump();
        expect(closed, 1, reason: 'la «×» no respondió con el aviso visible');
        await tester.tap(submit);
        await tester.pump();
        expect(submitted, 1, reason: 'la acción no respondió con el aviso');
        final touch = tester.getRect(
          find.byKey(const ValueKey('island-event')),
        );
        for (final control in [close, submit]) {
          final rect = tester.getRect(control);
          expect(
            touch.overlaps(rect),
            isFalse,
            reason: 'la zona táctil del aviso $touch tapa $control $rect',
          );
        }
        // El aviso sigue ahí: no respondió porque caducara.
        expect(_notices, findsOneWidget);
        expect(find.text(message), findsOneWidget);
      });
    }
  });

  group('HermesNotice: carril unico', () {
    testWidgets('duplicados se fusionan y los distintos hacen cola FIFO', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(_app());
      final notices = HermesNotice.of(_ctx(tester));
      notices.show(message: 'Copiado');
      await _settle(tester);
      notices.show(message: 'Copiado');
      await tester.pump();
      expect(_notices, findsOneWidget);
      expect(find.text('Copiado'), findsOneWidget);

      // Otro mensaje distinto espera su turno: como maximo UNO visible.
      notices.show(message: 'Guardado', kind: HermesNoticeKind.success);
      await tester.pump(const Duration(milliseconds: 300));
      expect(_notices, findsOneWidget);
      expect(find.text('Copiado'), findsOneWidget);
      expect(find.text('Guardado'), findsNothing);

      // Con alguien esperando, el visible cede tras su tiempo minimo (2,5 s).
      await tester.pump(const Duration(milliseconds: 2400));
      await tester.pump(const Duration(milliseconds: 300));
      expect(_notices, findsOneWidget);
      expect(find.text('Guardado'), findsOneWidget);
      expect(find.text('Copiado'), findsNothing);
    });

    // QA 9491: a notice with an action (Undo) yielded to the queue after
    // 2.5 s, too short to reach the button. It holds 6 s, then yields.
    testWidgets('un aviso con accion espera 6 s antes de ceder a la cola', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(_app());
      final notices = HermesNotice.of(_ctx(tester));
      notices.show(
        message: 'Oculto',
        action: const HermesNoticeAction(label: 'Deshacer', onPressed: _noop),
      );
      await _settle(tester);
      notices.show(message: 'Siguiente');
      for (var t = 0; t < 55; t++) {
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('Oculto'), findsOneWidget, reason: '${t + 1}00 ms');
      }
      for (var t = 0; t < 10; t++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('Siguiente'), findsOneWidget);
      expect(find.text('Oculto'), findsNothing);
    });

    testWidgets('la cola es corta: se descartan los mas antiguos', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(_app());
      final notices = HermesNotice.of(_ctx(tester));
      for (var i = 1; i <= 6; i++) {
        notices.show(message: 'Aviso $i', kind: HermesNoticeKind.error);
      }
      await _settle(tester);
      expect(_notices, findsOneWidget);
      expect(find.text('Aviso 1'), findsOneWidget);
      final seen = <String>['Aviso 1'];
      for (var step = 0; step < 6; step++) {
        await tester.pump(const Duration(milliseconds: 2600));
        await tester.pump(const Duration(milliseconds: 300));
        for (var i = 2; i <= 6; i++) {
          if (find.text('Aviso $i').evaluate().isNotEmpty) seen.add('Aviso $i');
        }
        expect(_notices.evaluate().length, lessThanOrEqualTo(1));
      }
      // 1 visible + 3 en cola: el 2 y el 3 (los mas antiguos en espera) caen.
      expect(seen.toSet(), {'Aviso 1', 'Aviso 4', 'Aviso 5', 'Aviso 6'});
      await tester.pump(const Duration(seconds: 7));
      await tester.pump(const Duration(milliseconds: 300));
      expect(_notices, findsNothing);
    });

    testWidgets('en la cola, lo que fallo pasa delante de lo que informa', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(_app());
      final notices = HermesNotice.of(_ctx(tester));
      notices.show(message: 'Uno');
      notices.show(message: 'Guardado', kind: HermesNoticeKind.success);
      notices.show(message: 'Aviso', kind: HermesNoticeKind.warning);
      notices.show(message: 'Fallo', kind: HermesNoticeKind.error);
      await _settle(tester);
      expect(find.text('Uno'), findsOneWidget);
      // Uno a la vez; los que esperan se cuentan detras.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('island-waiting')),
          matching: find.text('+3'),
        ),
        findsOneWidget,
      );
      final seen = <String>[];
      for (var step = 0; step < 3; step++) {
        await tester.pump(const Duration(milliseconds: 2600));
        await tester.pump(const Duration(milliseconds: 300));
        for (final message in ['Guardado', 'Aviso', 'Fallo']) {
          if (find.text(message).evaluate().isNotEmpty &&
              !seen.contains(message)) {
            seen.add(message);
          }
        }
        expect(_notices.evaluate().length, lessThanOrEqualTo(1));
      }
      expect(seen, ['Fallo', 'Aviso', 'Guardado']);
      HermesNotice.of(_ctx(tester)).clearSnackBars();
      await _settle(tester);
    });

    testWidgets('hide muestra el siguiente y clear vacia toda la cola', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(_app());
      final notices = HermesNotice.of(_ctx(tester));
      notices.show(message: 'Uno');
      notices.show(message: 'Dos');
      await _settle(tester);
      notices.hideCurrentSnackBar();
      await tester.pump();
      await _settle(tester);
      expect(find.text('Dos'), findsOneWidget);
      expect(find.text('Uno'), findsNothing);

      notices.show(message: 'Tres');
      notices.clearSnackBars();
      await _settle(tester);
      expect(_notices, findsNothing);
    });

    testWidgets('un aviso importante vacia la cola y toma el carril', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(_app());
      final notices = HermesNotice.of(_ctx(tester));
      notices.show(message: 'Uno');
      notices.show(message: 'Dos');
      await _settle(tester);
      notices.show(
        message: 'Aprobacion',
        priority: HermesNoticePriority.high,
        sticky: true,
      );
      await _settle(tester);
      expect(find.text('Aprobacion'), findsOneWidget);
      expect(find.text('Uno'), findsNothing);
      await tester.pump(const Duration(seconds: 20));
      expect(find.text('Aprobacion'), findsOneWidget);
      expect(find.text('Dos'), findsNothing, reason: 'cola vaciada');
    });

    testWidgets('un duplicado reinicia el temporizador sin reanimar', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(_app());
      final notices = HermesNotice.of(_ctx(tester));
      notices.show(message: 'Copiado');
      await _settle(tester);
      await tester.pump(const Duration(seconds: 3));
      notices.show(message: 'Copiado');
      await tester.pump(const Duration(seconds: 3));
      // 6 s desde el primero, pero solo 3 s desde el ultimo duplicado.
      expect(_notices, findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 300));
      expect(_notices, findsNothing);
    });

    testWidgets('se cierra solo a los 4 s y no deja temporizadores', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(_app());
      HermesNotice.of(_ctx(tester)).show(message: 'Copiado');
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 3400));
      expect(_notices, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(_notices, findsNothing);
    });

    testWidgets('los errores duran mas y con accion aun mas', (tester) async {
      _phone(tester);
      await tester.pumpWidget(_app());
      final notices = HermesNotice.of(_ctx(tester));
      notices.show(message: 'Fallo', kind: HermesNoticeKind.error);
      await _settle(tester);
      await tester.pump(const Duration(seconds: 5));
      expect(_notices, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1500));
      await tester.pump(const Duration(milliseconds: 300));
      expect(_notices, findsNothing);

      notices.show(
        message: 'Borrado',
        action: const HermesNoticeAction(label: 'Deshacer', onPressed: _noop),
      );
      await _settle(tester);
      await tester.pump(const Duration(seconds: 7));
      expect(_notices, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1500));
      await tester.pump(const Duration(milliseconds: 300));
      expect(_notices, findsNothing);
    });

    testWidgets('sticky no caduca; el feedback normal lo aparca y vuelve', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(_app());
      final notices = HermesNotice.of(_ctx(tester));
      var closed = 0;
      notices.show(
        title: 'Necesita tu permiso',
        message: 'Aprobacion pendiente',
        priority: HermesNoticePriority.high,
        sticky: true,
        id: 'approval',
        onClosed: () => closed++,
      );
      await _settle(tester);
      await tester.pump(const Duration(seconds: 30));
      const approvalTitle = 'Necesita tu permiso';
      expect(find.text(approvalTitle), findsOneWidget);

      notices.show(message: 'Copiado');
      await _settle(tester);
      expect(_notices, findsOneWidget);
      expect(find.text('Copiado'), findsOneWidget);
      expect(find.text(approvalTitle), findsNothing);
      expect(closed, 0, reason: 'aparcado, no cerrado');
      // El que espera asoma detras.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('island-waiting')),
          matching: find.text('+1'),
        ),
        findsOneWidget,
      );

      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Copiado'), findsNothing);
      expect(find.text(approvalTitle), findsOneWidget);
      expect(closed, 0);
      await tester.pump(const Duration(seconds: 30));
      expect(find.text(approvalTitle), findsOneWidget);
    });

    testWidgets('hideCurrentSnackBar nunca retira un aviso importante', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(_app());
      final notices = HermesNotice.of(_ctx(tester));
      notices.show(
        message: 'Aprobacion',
        priority: HermesNoticePriority.high,
        sticky: true,
      );
      await _settle(tester);
      notices.hideCurrentSnackBar();
      notices.clearSnackBars();
      await _settle(tester);
      expect(find.text('Aprobacion'), findsOneWidget);
    });
  });

  group('HermesNotice: interaccion', () {
    testWidgets('la accion ejecuta su callback y cierra el aviso', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(_app());
      var pressed = 0;
      HermesNotice.of(_ctx(tester)).show(
        message: 'Borrado',
        action: HermesNoticeAction(
          label: 'Deshacer',
          onPressed: () => pressed++,
        ),
      );
      await _settle(tester);
      final action = find.byKey(const ValueKey('hermes-notice-action'));
      expect(tester.getSize(action).height, greaterThanOrEqualTo(48));
      await tester.tap(action);
      await _settle(tester);
      expect(pressed, 1);
      expect(_notices, findsNothing);
    });

    testWidgets('closesNotice:false deja el cierre al propietario', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(_app());
      var pressed = 0;
      final handle = HermesNotice.of(_ctx(tester)).show(
        message: 'Respuesta lista',
        sticky: true,
        action: HermesNoticeAction(
          label: 'Ir',
          onPressed: () => pressed++,
          closesNotice: false,
        ),
      );
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('hermes-notice-action')));
      await _settle(tester);
      expect(pressed, 1);
      expect(
        _notices,
        findsOneWidget,
        reason: 'sigue hasta que el dueño cierre',
      );
      handle!.dismiss();
      await _settle(tester);
      expect(_notices, findsNothing);
    });

    testWidgets('tocar la tarjeta, deslizar y el handle lo descartan', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(_app());
      final notices = HermesNotice.of(_ctx(tester));

      notices.show(message: 'Uno');
      await _settle(tester);
      await tester.tap(find.text('Uno'));
      await _settle(tester);
      expect(_notices, findsNothing);

      notices.show(message: 'Dos');
      await _settle(tester);
      await tester.drag(_notices, const Offset(-400, 0));
      await _settle(tester);
      expect(_notices, findsNothing);

      notices.show(message: 'Tres');
      await _settle(tester);
      await tester.fling(_notices, const Offset(0, -120), 1200);
      await _settle(tester);
      expect(_notices, findsNothing);

      final handle = notices.show(message: 'Cuatro');
      await _settle(tester);
      expect(handle!.isActive, isTrue);
      handle.dismiss();
      await _settle(tester);
      expect(_notices, findsNothing);
      expect(handle.isActive, isFalse);
    });

    testWidgets('onTap propio y onClosed se respetan', (tester) async {
      _phone(tester);
      await tester.pumpWidget(_app());
      var opened = 0;
      var closed = 0;
      HermesNotice.of(_ctx(tester)).show(
        title: 'Respuesta lista',
        message: 'Toca para abrir',
        onTap: () => opened++,
        onClosed: () => closed++,
        showDismiss: true,
        dismissLabel: 'Descartar',
      );
      await _settle(tester);
      await tester.tap(_line);
      await tester.pump();
      expect(opened, 1);
      expect(_notices, findsOneWidget, reason: 'onTap propio no cierra');
      // Sin X: se retira deslizandolo hacia arriba.
      expect(find.byTooltip('Descartar'), findsNothing);
      await tester.fling(_line, const Offset(0, -60), 800);
      await _settle(tester);
      expect(closed, 1);
      expect(_notices, findsNothing);
    });

    testWidgets('showSnackBar traduce texto, accion, duracion y clave', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(_app());
      var undone = 0;
      HermesNotice.of(_ctx(tester)).showSnackBar(
        SnackBar(
          key: const ValueKey('legacy-snack'),
          content: const Text('Chat borrado'),
          duration: const Duration(seconds: 2),
          action: SnackBarAction(label: 'Deshacer', onPressed: () => undone++),
        ),
        kind: HermesNoticeKind.success,
      );
      await _settle(tester);
      expect(find.byType(SnackBar), findsNothing);
      expect(find.byKey(const ValueKey('legacy-snack')), findsOneWidget);
      expect(find.text('Chat borrado'), findsOneWidget);
      await tester.tap(find.text('Deshacer'));
      await tester.pump();
      expect(undone, 1);
    });

    testWidgets('resuelve tambien desde el contexto del propio Navigator', (
      tester,
    ) async {
      _phone(tester);
      final key = GlobalKey<NavigatorState>();
      await tester.pumpWidget(_app(navigatorKey: key));
      HermesNotice.of(key.currentContext!).show(message: 'Desde el Navigator');
      await _settle(tester);
      expect(find.text('Desde el Navigator'), findsOneWidget);
      HermesNotice.ofNavigator(key.currentState)!.clearSnackBars();
      await _settle(tester);
      HermesNotice.ofNavigator(key.currentState)!.show(message: 'Otro');
      await _settle(tester);
      expect(find.text('Otro'), findsOneWidget);
    });

    testWidgets('sin Overlay degrada al SnackBar del ScaffoldMessenger', (
      tester,
    ) async {
      _phone(tester);
      late BuildContext aboveNavigator;
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) {
            aboveNavigator = context;
            return child!;
          },
          home: const Scaffold(body: SizedBox.expand()),
        ),
      );
      HermesNotice.of(aboveNavigator).show(message: 'Respaldo');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.text('Respaldo'), findsOneWidget);
    });
  });

  group('HermesNotice: movimiento', () {
    testWidgets('entra con fade + deslizamiento corto hacia abajo', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(_app());
      HermesNotice.of(_ctx(tester)).show(message: 'Copiado');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      final early = tester.getRect(_notices);
      await tester.pump(const Duration(milliseconds: 400));
      final settled = tester.getRect(_notices);
      expect(early.top, lessThan(settled.top), reason: 'viene desde arriba');
      expect(settled.top, HermesNotice.laneTop);
    });

    testWidgets('con reducir movimiento aparece ya en su sitio', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(_app(reduceMotion: true));
      HermesNotice.of(_ctx(tester)).show(message: 'Copiado');
      await tester.pump();
      expect(tester.getRect(_notices).top, HermesNotice.laneTop);
      final opacity = tester.widget<Opacity>(
        find.ancestor(of: _notices, matching: find.byType(Opacity)).first,
      );
      expect(opacity.opacity, 1);
      HermesNotice.of(_ctx(tester)).clearSnackBars();
      await tester.pump();
      expect(_notices, findsNothing);
    });
  });

  group('HermesNoticeCard', () {
    testWidgets('toda la tarjeta abre su destino', (tester) async {
      var opened = 0;
      await tester.pumpWidget(
        _cardHost(
          _sample(
            action: const HermesNoticeAction(label: 'Ir', onPressed: _noop),
            onTap: () => opened++,
          ),
        ),
      );
      expect(find.text('Respuesta lista'), findsOneWidget);
      expect(find.text('Hermes termino el trabajo.'), findsOneWidget);
      expect(find.byTooltip('Descartar'), findsOneWidget);
      await tester.tap(find.text('Respuesta lista'));
      await tester.pump();
      expect(opened, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('el deslizamiento horizontal solo descarta', (tester) async {
      var visible = true;
      var dismissed = 0;
      var opened = 0;
      await tester.pumpWidget(
        _cardHost(
          StatefulBuilder(
            builder: (context, setState) => visible
                ? _sample(
                    noticeKey: const ValueKey('approval-pending'),
                    onTap: () => opened++,
                    onDismissed: () {
                      dismissed++;
                      setState(() => visible = false);
                    },
                  )
                : const SizedBox.shrink(),
          ),
        ),
      );
      await tester.drag(
        find.byKey(const ValueKey('approval-pending')),
        const Offset(-600, 0),
      );
      await tester.pumpAndSettle();
      expect(dismissed, 1);
      expect(opened, 0);
      expect(find.text('Respuesta lista'), findsNothing);
    });

    testWidgets('descartar esta aislado de la accion y mide 48 dp', (
      tester,
    ) async {
      var opened = 0;
      var dismissed = 0;
      var acted = 0;
      await tester.pumpWidget(
        _cardHost(
          _sample(
            action: HermesNoticeAction(label: 'Ir', onPressed: () => acted++),
            onTap: () => opened++,
            onDismissed: () => dismissed++,
          ),
        ),
      );
      final action = tester.getRect(
        find.byKey(const ValueKey('hermes-notice-action')),
      );
      final dismiss = tester.getRect(
        find.byKey(const ValueKey('hermes-notice-dismiss')),
      );
      expect(dismiss.size, const Size(48, 48));
      expect(action.height, greaterThanOrEqualTo(48));
      expect(action.width, greaterThanOrEqualTo(48));
      expect(action.right, lessThanOrEqualTo(dismiss.left));

      await tester.tap(find.byKey(const ValueKey('hermes-notice-dismiss')));
      await tester.pump();
      expect((dismissed, opened, acted), (1, 0, 0));
      await tester.tap(find.byKey(const ValueKey('hermes-notice-action')));
      await tester.pump();
      expect((dismissed, opened, acted), (1, 0, 1));
    });

    for (final theme in ['dark', 'nous']) {
      testWidgets('solo usa tokens del tema: sin barra lateral ($theme)', (
        tester,
      ) async {
        const tint = Color(0xFF12AB34);
        await tester.pumpWidget(
          _cardHost(
            _sample(
              tint: tint,
              action: const HermesNoticeAction(label: 'Ir', onPressed: _noop),
              noticeKey: const ValueKey('neutral-style'),
            ),
            theme: theme,
          ),
        );
        final notice = find.byKey(const ValueKey('neutral-style'));
        final colors = Theme.of(tester.element(notice)).hermes;
        final chrome = HermesChrome.of(colors);

        final material = tester.widget<Material>(
          find.descendant(of: notice, matching: find.byType(Material)).first,
        );
        // Variante A (K2): superficie neutra del tema (chrome.opaque), sin
        // tinte de estado ni sombra de elevacion.
        expect(material.color, chrome.opaque);
        final decorations = find
            .descendant(of: notice, matching: find.byType(DecoratedBox))
            .evaluate()
            .map((e) => (e.widget as DecoratedBox).decoration)
            .whereType<BoxDecoration>()
            .toList();
        expect(material.elevation, 0);
        final hairline = Border.all(
          color: chrome.line.withValues(alpha: chrome.line.a * 0.5),
        );
        expect(decorations.any((d) => d.border == hairline), isTrue);

        // Sin barra lateral ni insignia de 32 dp: el estado vive solo en el
        // punto de color con contraste >= 3:1 sobre el relleno neutro.
        expect(
          find.descendant(of: notice, matching: find.byType(ColoredBox)),
          findsNothing,
        );
        final dotFinder = find.byKey(const ValueKey('hermes-notice-dot'));
        final dot = tester.widget<DecoratedBox>(dotFinder);
        final dotDecoration = dot.decoration as BoxDecoration;
        expect(dotDecoration.shape, BoxShape.circle);
        expect(
          dotDecoration.color,
          ThemeContrast.adjustForContrast(tint, [chrome.opaque], minimum: 3.0),
        );
        expect(tester.getSize(dotFinder), const Size.square(7));
        for (final decoration in decorations) {
          if (decoration.color != null && decoration.shape != BoxShape.circle) {
            expect(decoration.color!.withValues(alpha: 1), isNot(tint));
          }
        }
        expect(
          ThemeContrast.ratio(dotDecoration.color!, chrome.opaque),
          greaterThanOrEqualTo(3.0),
        );
        expect(
          tester.widget<Text>(find.text('Respuesta lista')).style?.color,
          colors.textPrimary,
        );
        expect(
          tester
              .widget<Text>(find.text('Hermes termino el trabajo.'))
              .style
              ?.color,
          colors.textSecondary,
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('mantiene una huella compacta', (tester) async {
      await tester.pumpWidget(
        _cardHost(
          _sample(
            action: const HermesNoticeAction(label: 'Ir', onPressed: _noop),
          ),
        ),
      );
      final size = tester.getSize(find.byKey(_card));
      // Variante A: con titulo, detalle y fila de botones debajo (toque 48 dp).
      expect(size.height, lessThanOrEqualTo(104));
      expect(size.height, greaterThanOrEqualTo(56));
      // Solo mensaje, sin titulo ni botones: una pastilla baja.
      await tester.pumpWidget(
        _cardHost(_sample(title: null, message: 'Copiado', showDismiss: false)),
      );
      expect(tester.getSize(find.byKey(_card)).height, lessThanOrEqualTo(60));
    });

    testWidgets('texto x2 a 320 dp no desborda y conserva los objetivos', (
      tester,
    ) async {
      _phone(tester);
      for (final withAction in [false, true]) {
        await tester.pumpWidget(
          _cardHost(
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: _sample(
                title: 'Hermes respondio en una conversacion con nombre largo',
                message:
                    'Una respuesta muy larga que tiene que envolverse sin '
                    'desbordar aunque el texto del sistema este al doble de '
                    'tamano en una pantalla de 320 dp de ancho.',
                action: withAction
                    ? const HermesNoticeAction(
                        label: 'Restablecer todo',
                        onPressed: _noop,
                      )
                    : null,
              ),
            ),
            textScale: 2,
          ),
        );
        expect(tester.takeException(), isNull, reason: 'accion=$withAction');
        final rect = tester.getRect(find.byKey(_card));
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(320));
        expect(
          tester.getSize(find.byKey(const ValueKey('hermes-notice-dismiss'))),
          const Size(48, 48),
        );
        if (withAction) {
          final action = tester.getRect(
            find.byKey(const ValueKey('hermes-notice-action')),
          );
          expect(action.height, greaterThanOrEqualTo(48));
          expect(action.right, lessThanOrEqualTo(rect.right));
        }
      }
    });

    testWidgets(
      'es un anuncio accesible: region viva con prefijo de severidad',
      (tester) async {
        final handle = tester.ensureSemantics();
        await tester.pumpWidget(
          _cardHost(
            _sample(
              kind: HermesNoticeKind.error,
            ).copyForTest(kindLabel: 'Error'),
          ),
        );
        final node = tester.getSemantics(
          find.bySemanticsLabel(
            'Error. Respuesta lista. Hermes termino el trabajo.',
          ),
        );
        expect(node.flagsCollection.isLiveRegion, isTrue);
        handle.dispose();
      },
    );

    testWidgets('26 temas x 4 severidades: glifo legible y sin errores', (
      tester,
    ) async {
      for (final preset in AppTheme.presets) {
        await tester.pumpWidget(
          _cardHost(
            Column(
              children: [
                for (final kind in HermesNoticeKind.values)
                  _sample(
                    kind: kind,
                    title: null,
                    message: 'Mensaje ${kind.name}',
                    showDismiss: false,
                    noticeKey: ValueKey('card-${kind.name}'),
                    action: const HermesNoticeAction(
                      label: 'Ir',
                      onPressed: _noop,
                    ),
                  ),
              ],
            ),
            theme: preset.id,
          ),
        );
        final colors = Theme.of(
          tester.element(find.byKey(const ValueKey('card-info'))),
        ).hermes;
        final chrome = HermesChrome.of(colors);
        for (final kind in HermesNoticeKind.values) {
          final card = find.byKey(ValueKey('card-${kind.name}'));
          final dot = tester.widget<DecoratedBox>(
            find.descendant(
              of: card,
              matching: find.byKey(const ValueKey('hermes-notice-dot')),
            ),
          );
          final dotColor = (dot.decoration as BoxDecoration).color!;
          expect(
            ThemeContrast.ratio(dotColor, chrome.opaque),
            greaterThanOrEqualTo(3.0),
            reason: '${preset.id}/${kind.name}',
          );
          expect(
            ThemeContrast.ratio(colors.textPrimary, chrome.opaque),
            greaterThanOrEqualTo(4.5),
            reason: '${preset.id} texto',
          );
          expect(
            ThemeContrast.ratio(colors.textSecondary, chrome.opaque),
            greaterThanOrEqualTo(4.5),
            reason: '${preset.id} secundario',
          );
        }
        expect(tester.takeException(), isNull, reason: preset.id);
      }
      expect(
        AppTheme.presets.any((p) => p.brightness == Brightness.light),
        isTrue,
      );
      expect(
        AppTheme.presets.any((p) => p.brightness == Brightness.dark),
        isTrue,
      );
    });
  });
}

void _noop() {}

extension on HermesNoticeCard {
  HermesNoticeCard copyForTest({String? kindLabel}) => HermesNoticeCard(
    noticeKey: noticeKey,
    kind: kind,
    icon: icon,
    tint: tint,
    title: title,
    message: message,
    action: action,
    onTap: onTap,
    onDismissed: onDismissed,
    showDismiss: showDismiss,
    dismissLabel: dismissLabel,
    kindLabel: kindLabel,
  );
}
