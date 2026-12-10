// The thin input (v29, T3): at rest the composer is ONE line of about
// 46 dp — «+», the text, the microphone or send — with no agent mascot and
// no model chip inside it. The model shows as a small line only once the
// field has focus. Measured on a 412 dp phone, with and without keyboard,
// under TalkBack and with reduced motion.
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/console_composer.dart';
import 'package:hermes_android/core/widgets/hermes_premium_ui.dart'
    show HermesComposerSurface;
import 'package:hermes_android/l10n/app_localizations.dart';

/// T3's resting box (~46 dp). The floor is the 48 dp touch target of the
/// field, «+» and the microphone (TalkBack), plus the 1 dp border.
const double _thinRest = 50;

Widget _host(
  Widget child, {
  double keyboard = 0,
  bool accessible = false,
  bool reduceMotion = false,
}) => MaterialApp(
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  locale: const Locale('es'),
  theme: AppTheme.hermesRedDark,
  home: Builder(
    builder: (context) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        size: const Size(412, 892),
        viewInsets: EdgeInsets.only(bottom: keyboard),
        accessibleNavigation: accessible,
        disableAnimations: reduceMotion,
      ),
      child: Scaffold(
        body: Align(alignment: Alignment.bottomCenter, child: child),
      ),
    ),
  ),
);

void main() {
  late TextEditingController controller;
  late FocusNode focusNode;

  setUp(() {
    controller = TextEditingController();
    focusNode = FocusNode();
  });

  tearDown(() {
    controller.dispose();
    focusNode.dispose();
  });

  Widget composer({bool reduceMotion = false}) => ConsoleComposer(
    controller: controller,
    focusNode: focusNode,
    onSend: (_, _) {},
    onAttach: (_) {},
    reduceMotion: reduceMotion,
    dictation: ConsoleComposerDictation(
      onStart: () {},
      onStop: () {},
      onCancel: () {},
      onSend: () {},
    ),
    // The chat's mode and model line: inside, only while writing.
    footer: const Text('Opus 5.5 · Alto', key: ValueKey('model-line')),
    footerInside: true,
    topPadding: 0,
  );

  double surfaceHeight(WidgetTester tester) =>
      tester.getSize(find.byType(HermesComposerSurface)).height;

  Future<void> pumpAt(
    WidgetTester tester, {
    double keyboard = 0,
    bool accessible = false,
    bool reduceMotion = false,
  }) async {
    tester.view.physicalSize = const Size(412, 892);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _host(
        composer(reduceMotion: reduceMotion),
        keyboard: keyboard,
        accessible: accessible,
        reduceMotion: reduceMotion,
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final keyboard in const [0.0, 300.0]) {
    testWidgets('at rest one thin line, keyboard $keyboard', (tester) async {
      await pumpAt(tester, keyboard: keyboard);
      expect(surfaceHeight(tester), lessThanOrEqualTo(_thinRest));
      expect(find.byKey(const ValueKey('model-line')), findsNothing);
      expect(find.byKey(const ValueKey('composer-add')), findsOneWidget);
      expect(find.byKey(const ValueKey('mic')), findsOneWidget);
    });
  }

  testWidgets('TalkBack keeps the thin line and 48 dp targets', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpAt(tester, accessible: true);
    expect(surfaceHeight(tester), lessThanOrEqualTo(_thinRest));
    // The touch target can spill past the drawn line; it never shrinks.
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    semantics.dispose();
  });

  testWidgets('reduced motion: thin at rest, model line on focus at once', (
    tester,
  ) async {
    await pumpAt(tester, reduceMotion: true);
    expect(surfaceHeight(tester), lessThanOrEqualTo(_thinRest));
    focusNode.requestFocus();
    // No time passes: with reduced motion the line is there at once.
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('model-line')), findsOneWidget);
    expect(surfaceHeight(tester), greaterThan(_thinRest));
  });

  testWidgets('writing grows the box', (tester) async {
    await pumpAt(tester);
    final rest = surfaceHeight(tester);
    focusNode.requestFocus();
    controller.text = List.filled(6, 'una línea larga de texto').join('\n');
    await tester.pumpAndSettle();
    expect(surfaceHeight(tester), greaterThan(rest));
  });

  // Android drops the field's focus on a mouse or stylus press outside it
  // (EditableText's tap-outside). The stacked row is part of the field: a
  // click on the chip, the microphone or send reaches it and the row stays.
  testWidgets('a mouse click on the stacked row keeps the focus', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 892);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var picked = 0;
    var mic = 0;
    var sent = 0;
    await tester.pumpWidget(
      _host(
        ConsoleComposer(
          controller: controller,
          focusNode: focusNode,
          onSend: (_, _) => sent++,
          onAttach: (_) {},
          dictation: ConsoleComposerDictation(
            onStart: () => mic++,
            onStop: () {},
            onCancel: () {},
            onSend: () {},
          ),
          footer: TextButton(
            key: const ValueKey('footer-chip'),
            onPressed: () => picked++,
            child: const Text('Claude Code'),
          ),
          footerInside: true,
          topPadding: 0,
        ),
      ),
    );
    focusNode.requestFocus();
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('composer-control-row'));
    expect(row, findsOneWidget);

    await tester.tap(
      find.descendant(
        of: row,
        matching: find.byKey(const ValueKey('footer-chip')),
      ),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(picked, 1);
    expect(focusNode.hasFocus, isTrue);
    expect(row, findsOneWidget);

    await tester.tap(
      find.descendant(of: row, matching: find.byKey(const ValueKey('mic'))),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(mic, 1);
    expect(focusNode.hasFocus, isTrue);
    expect(row, findsOneWidget);

    controller.text = 'hola';
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: row, matching: find.byType(ConsoleSendButton)),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(sent, 1);
    expect(focusNode.hasFocus, isTrue);
    expect(row, findsOneWidget);
  });

  group('T3 compact row (1462)', _t3CompactTests);
}

// 1462 (the owner, «sería calcarlo», maqueta v44): with the model as an icon in
// the thin row (T3 `iconOnly={!compactEditor.isExpanded}`), focus alone no
// longer opens the box. It opens, as T3's compact editor, when the draft
// needs a second line or is wider than its compact slot; then the controls
// go to the row under the text and the model shows its name.
void _t3CompactTests() {
  late TextEditingController controller;
  late FocusNode focusNode;

  setUp(() {
    controller = TextEditingController();
    focusNode = FocusNode();
  });

  tearDown(() {
    controller.dispose();
    focusNode.dispose();
  });

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(412, 892);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _host(
        ConsoleComposer(
          controller: controller,
          focusNode: focusNode,
          onSend: (_, _) {},
          onAttach: (_) {},
          dictation: ConsoleComposerDictation(
            onStart: () {},
            onStop: () {},
            onCancel: () {},
            onSend: () {},
          ),
          modelIcon: const SizedBox.square(
            key: ValueKey('model-icon'),
            dimension: 44,
          ),
          footer: const Text('Sonnet 5.5 · Medio', key: ValueKey('model-line')),
          footerInside: true,
          topPadding: 0,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  final row = find.byKey(const ValueKey('composer-control-row'));
  final icon = find.byKey(const ValueKey('model-icon'));
  final line = find.byKey(const ValueKey('model-line'));

  testWidgets('at rest: one thin row with the model as an icon', (
    tester,
  ) async {
    await pump(tester);
    expect(
      tester.getSize(find.byType(HermesComposerSurface)).height,
      lessThanOrEqualTo(_thinRest),
    );
    expect(icon, findsOneWidget);
    expect(line, findsNothing);
  });

  // The owner (focal 1462, «no perder nada que Console ya hace»): with focus the
  // status pill (model, context, permissions) is reachable as in the
  // 14061, under the one row; the model icon steps aside so the model is
  // never drawn twice.
  testWidgets('focus and one short line keep the one row, the pill reachable '
      'under it and the model once', (tester) async {
    await pump(tester);
    focusNode.requestFocus();
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'hola');
    await tester.pumpAndSettle();
    expect(row, findsNothing);
    expect(line, findsOneWidget);
    expect(icon, findsNothing);
  });

  testWidgets('focus with nothing written already shows the pill', (
    tester,
  ) async {
    await pump(tester);
    focusNode.requestFocus();
    await tester.pumpAndSettle();
    expect(line, findsOneWidget);
    expect(icon, findsNothing);
    // Leaving the field brings the thin row with its icon back.
    focusNode.unfocus();
    await tester.pumpAndSettle();
    expect(line, findsNothing);
    expect(icon, findsOneWidget);
  });

  testWidgets('a second line opens: controls below, the model named', (
    tester,
  ) async {
    await pump(tester);
    focusNode.requestFocus();
    await tester.enterText(find.byType(TextField), 'una\notra');
    await tester.pumpAndSettle();
    expect(row, findsOneWidget);
    expect(find.descendant(of: row, matching: line), findsOneWidget);
    expect(icon, findsNothing);
    // Emptying closes it again: one row, the pill (still focused) under it.
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    expect(row, findsNothing);
    expect(line, findsOneWidget);
    expect(icon, findsNothing);
  });

  testWidgets('one line wider than the compact slot opens', (tester) async {
    await pump(tester);
    focusNode.requestFocus();
    await tester.enterText(
      find.byType(TextField),
      'Revisa también la hoja de abajo y dime si el proceso aparece como '
      'activo cuando lo lanzo desde el chat',
    );
    await tester.pumpAndSettle();
    expect(row, findsOneWidget);
  });
}
