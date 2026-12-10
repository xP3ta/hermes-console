// `::preview{file="….html"}` drawn live inside the reply: Desktop's
// inline-preview-directive.tsx / preview-document-frame.tsx, ported to an
// isolated WebView with a gesture-gated channel for chat directives.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/browser/webview_render_guard.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/services/generated_media_service.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/theme/component_profile.dart';
import 'package:hermes_android/core/widgets/artifact_viewer/artifact_html_policy.dart';
import 'package:hermes_android/core/widgets/attachment_card.dart';
import 'package:hermes_android/core/widgets/chat/embeds/document_previews.dart'
    show kInlineDocumentMaxBytes;
import 'package:hermes_android/core/widgets/chat/embeds/embed_consent_store.dart';
import 'package:hermes_android/core/widgets/chat/embeds/html_preview_frame.dart';
import 'package:hermes_android/core/widgets/chat/embeds/html_preview_intent.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import 'support/fake_webview_platform.dart';

class _NoSettings implements ArtifactWebViewPlatformSettings {
  final calls = <String>[];
  @override
  Future<void> setAllowFileAccess(bool allow) async => calls.add('file:$allow');
  @override
  Future<void> setAllowContentAccess(bool allow) async =>
      calls.add('content:$allow');
  @override
  Future<void> setGeolocationEnabled(bool enabled) async =>
      calls.add('geo:$enabled');
  @override
  Future<void> denyGeolocationPrompts() async => calls.add('geoPrompt');
  @override
  Future<void> setMixedContentNeverAllow() async => calls.add('mixed');
  @override
  Future<void> setMediaPlaybackRequiresUserGesture(bool require) async =>
      calls.add('gesture:$require');
  @override
  Future<void> refuseFileChooser() async => calls.add('chooser');
}

class _Watch implements WebViewRendererWatch {
  final watched = <WebViewController, VoidCallback>{};
  final forgotten = <WebViewController>[];

  @override
  Future<void> watch(WebViewController controller, VoidCallback onGone) async {
    watched[controller] = onGone;
  }

  @override
  void forget(WebViewController controller) => forgotten.add(controller);

  void killLatest() => watched.values.last();
}

const String _measure = kHtmlPreviewMeasureScript;

/// A preview with no page drawn yet (loading, released, made again) shows its
/// marker: an opaque fill with the icon and «HTML preview», as tall as the
/// box. Never an empty box through which the chat's background shows.
void _expectOpaqueMarker(WidgetTester tester, {required double height}) {
  final box = find.byKey(
    const ValueKey('html-preview-box'),
    skipOffstage: false,
  );
  final marker = find.byKey(
    const ValueKey('html-preview-placeholder'),
    skipOffstage: false,
  );
  expect(marker, findsOne, reason: 'a marker, never an empty box');
  // Between the marker and its box, something paints an opaque fill.
  final boxElement = tester.element(box);
  var opaque = false;
  tester.element(marker).visitAncestorElements((element) {
    final w = element.widget;
    if ((w is ColoredBox && w.color.a == 1) ||
        (w is DecoratedBox &&
            w.decoration is BoxDecoration &&
            (w.decoration as BoxDecoration).color?.a == 1)) {
      opaque = true;
    }
    return !opaque && element != boxElement;
  });
  expect(
    opaque,
    isTrue,
    reason: 'painted on an opaque fill, not on the chat background',
  );
  final strings = Strings.of(tester.element(box));
  expect(
    find.descendant(
      of: marker,
      matching: find.byIcon(HIcons.language_rounded, skipOffstage: false),
      skipOffstage: false,
    ),
    findsOne,
  );
  expect(
    find.descendant(
      of: marker,
      matching: find.text(strings.genMediaHtmlPreview, skipOffstage: false),
      skipOffstage: false,
    ),
    findsOne,
  );
  expect(tester.getSize(box).height, height);
  // The whole box, inside its 1 px border when it has one.
  expect(
    tester.getSize(marker).height,
    inInclusiveRange(height - 2, height),
    reason: 'fills the box',
  );
}

/// The preview box has its border and rounded clip, or neither.
void _expectFramed(bool framed) {
  final box = find.byKey(const ValueKey('html-preview-box'));
  final decorated = find.descendant(
    of: box,
    matching: find.byWidgetPredicate(
      (w) =>
          w is DecoratedBox &&
          w.decoration is BoxDecoration &&
          (w.decoration as BoxDecoration).border != null,
    ),
    matchRoot: true,
  );
  final clipped = find.descendant(of: box, matching: find.byType(ClipRRect));
  expect(decorated, framed ? findsOne : findsNothing);
  expect(clipped, framed ? findsOne : findsNothing);
}

class _BrokenWebViewPlatform extends FakeWebViewPlatform {
  @override
  PlatformWebViewController createPlatformWebViewController(
    PlatformWebViewControllerCreationParams params,
  ) => throw StateError('no WebView provider');
}

void main() {
  group('pure rules', () {
    test(
      'the theme prelude styles plain controls like the app, weightless',
      () {
        final colors = AppTheme.hermesRedDark.hermes;
        final vars = htmlPreviewThemeVars(colors, dark: true);
        // Desktop's names keep their meaning.
        for (final name in [
          '--foreground',
          '--muted-foreground',
          '--accent',
          '--border',
          '--card',
          '--accent-foreground',
        ]) {
          expect(vars, contains(name));
        }
        // Cards like the official app's (owner): darker than the chat in a
        // dark theme, the surface in a light one, a fine border that reads.
        Map<String, String> cardOf(String id) {
          final theme = AppTheme.fromPreset(
            AppTheme.presets.firstWhere((p) => p.id == id),
          );
          return htmlPreviewThemeVars(
            theme.hermes,
            dark: theme.brightness == Brightness.dark,
          );
        }

        final dark = cardOf('console');
        expect(dark['--card'], 'rgba(22,22,24,1.000)'); // #161618
        expect(dark['--border'], 'rgba(62,62,64,1.000)');
        expect(dark['--hermes-inset'], 'rgba(40,40,42,1.000)');
        final light = cardOf('console-light');
        expect(light['--card'], 'rgba(255,255,255,1.000)');
        expect(light['--border'], 'rgba(227,227,227,1.000)');
        expect(light['--hermes-inset'], 'rgba(243,243,243,1.000)');
        // Read off the theme the app really draws with: the default preset
        // («console», radius 16, the minimal profile keeps the preset's look).
        final console = AppTheme.fromPreset(
          AppTheme.presets.firstWhere((p) => p.id == AppTheme.defaultThemeId),
        );
        final controls = htmlPreviewControlVars(console);
        expect(controls['--hermes-radius-button'], '16px');
        expect(controls['--hermes-button-pad-y'], '0px');
        expect(controls['--hermes-button-pad-x'], '24px');
        expect(controls['--hermes-radius-field'], '16px');
        expect(controls['--hermes-field-border-width'], '1px');
        expect(controls['--hermes-field-pad-y'], '16px');
        expect(controls['--hermes-field-pad-x'], '12px');
        expect(controls['--hermes-radius-card'], '16px');
        expect(controls['--hermes-card-border-width'], '1px');
        // A preset under 12 dp draws its filled buttons as pills.
        expect(
          htmlPreviewControlVars(
            AppTheme.hermesRedDark,
          )['--hermes-radius-button'],
          '999px',
        );
        // A component profile replaces them with its own tokens.
        final soft = htmlPreviewControlVars(
          AppTheme.fromPreset(
            AppTheme.presets.first,
            componentProfile: ComponentProfiles.soft,
          ),
        );
        expect(soft['--hermes-radius-card'], '18px');
        expect(soft['--hermes-field-border-width'], '0.5px');
        expect(soft['--hermes-field-pad-y'], '14.04px');
        // Light and dark each say so to the page.
        expect(
          htmlPreviewThemePrelude(vars: vars, dark: false),
          contains(':root{color-scheme:light;'),
        );
        expect(
          htmlPreviewThemeVars(
            AppTheme.hermesRedLight.hermes,
            dark: false,
          )['--foreground'],
          isNot(vars['--foreground']),
        );

        final prelude = htmlPreviewThemePrelude(vars: vars, dark: true);
        expect(prelude, contains(kHtmlPreviewDefaultStyles));
        final css = kHtmlPreviewDefaultStyles;
        for (final tag in [
          'button',
          'a[data-hermes-send]',
          'select',
          'textarea',
          'table',
          'pre',
          'hr',
          '.card',
        ]) {
          expect(css, contains(tag));
        }
        expect(css, contains('min-height:48px'));
        // The card block keeps its fine line; code and heads stand out on it.
        expect(
          css,
          contains(
            'border:var(--hermes-card-border-width,1px) solid var(--border)',
          ),
        );
        expect(
          css,
          contains(':where(th){font-weight:600;background:var(--hermes-inset'),
        );
        // Only a link turns into a button; other elements keep their layout.
        expect(css, isNot(contains(',[data-hermes-send]')));
        expect(css, isNot(contains(':where([data-hermes-send]')));
        // A sending link keeps the button's ink: the plain-link colour
        // (same zero weight, later) must not reach it (Pixel: an empty
        // accent block).
        expect(css, contains(':where(a:not([data-hermes-send])){color:'));
        expect(css, isNot(contains(':where(a){')));
        // Every rule weighs nothing: the page's own rules always win.
        final selectors = RegExp(
          r'(?:^|\})([^{}]+)\{',
        ).allMatches(css).map((m) => m[1]!.trim()).toList();
        expect(selectors, isNotEmpty);
        for (final selector in selectors) {
          expect(selector, startsWith(':where('), reason: selector);
          expect(selector.endsWith(')'), isTrue, reason: selector);
        }
        // Nothing to fetch: no url(), @import, @font-face or address.
        for (final remote in ['url(', '@import', '@font-face', 'http', '//']) {
          expect(css.toLowerCase(), isNot(contains(remote)));
        }
      },
    );

    test('height attribute: integer only, clamped to the band', () {
      expect(htmlPreviewDirectiveHeight(null), isNull);
      expect(htmlPreviewDirectiveHeight('abc'), isNull);
      expect(htmlPreviewDirectiveHeight('12.5'), isNull);
      expect(htmlPreviewDirectiveHeight('480'), 480);
      expect(htmlPreviewDirectiveHeight('50'), kHtmlPreviewMinHeight);
      expect(htmlPreviewDirectiveHeight('5000'), kHtmlPreviewMaxHeight);
    });

    test('measured height: finite and positive, clamped, rounded', () {
      expect(htmlPreviewMeasuredHeight(300), 300);
      expect(htmlPreviewMeasuredHeight(640.4), 640);
      expect(htmlPreviewMeasuredHeight('"512"'), 512);
      expect(htmlPreviewMeasuredHeight(99999), kHtmlPreviewMaxHeight);
      expect(htmlPreviewMeasuredHeight(10), kHtmlPreviewMinHeight);
      expect(htmlPreviewMeasuredHeight(double.nan), isNull);
      expect(htmlPreviewMeasuredHeight(double.infinity), isNull);
      expect(htmlPreviewMeasuredHeight(-3), isNull);
      expect(htmlPreviewMeasuredHeight('x'), isNull);
      expect(htmlPreviewMeasuredHeight(null), isNull);
    });

    test('the document puts the guards first and the page last', () {
      const page =
          '<!DOCTYPE html><html><head><title>w</title></head>'
          '<body><p id="p">hola</p></body></html>';
      final doc = buildHtmlPreviewDocument(page, prelude: '<style>P</style>');
      expect(doc, startsWith('<!DOCTYPE html>'));
      final csp = doc.indexOf(
        artifactContentSecurityPolicy(scriptsEnabled: true),
      );
      final hardening = doc.indexOf(kHtmlPreviewHardeningScript);
      final prelude = doc.indexOf('<style>P</style>');
      final content = doc.indexOf('<p id="p">');
      expect(csp, greaterThan(0));
      expect(hardening, greaterThan(csp));
      expect(prelude, greaterThan(hardening));
      expect(content, greaterThan(prelude));
      // The official app's policy: nothing may be fetched.
      for (final directive in [
        "default-src 'none'",
        "connect-src 'none'",
        "frame-src 'none'",
        "form-action 'none'",
        "base-uri 'none'",
        'img-src data: blob:',
      ]) {
        expect(doc, contains(directive));
      }
      expect(doc, contains('content="$kHtmlPreviewExtraCsp"'));
      expect(doc, contains('x-dns-prefetch-control'));
      // The standalone document has no chat channel.
      expect(doc, isNot(contains('hermes.send')));
      expect(doc, isNot(contains('postMessage')));
    });

    test('a page without doctype still gets the guards first', () {
      final doc = buildHtmlPreviewDocument('<p>x</p>', prelude: '');
      expect(doc, startsWith('<meta http-equiv="Content-Security-Policy"'));
    });

    test('markup that acts before scripts is made inert', () {
      final out = neutralizeHtmlPreviewMarkup(
        '<LINK rel="preconnect" href="https://a.example">'
        '<link/rel=dns-prefetch href=//b.example>'
        '<meta http-equiv="refresh" content="0;url=https://c.example">'
        "<meta HTTP-EQUIV='Refresh' content='1'>"
        '<p>linkage <linker></p>',
      );
      expect(out.toLowerCase(), isNot(contains('<link ')));
      expect(out.toLowerCase(), isNot(contains('<link/')));
      expect(out.toLowerCase(), isNot(contains('http-equiv')));
      expect(out, contains('<hermes-inert-link rel="preconnect"'));
      expect(out, contains('<linker>'), reason: 'other tags are untouched');
    });

    test('declarative shadow roots stay plain templates', () {
      final out = neutralizeHtmlPreviewMarkup(
        '<div><template shadowrootmode="open"><iframe></iframe></template>'
        "<template SHADOWROOT='closed' shadowrootdelegatesfocus "
        'shadowrootclonable = "">x</template></div>',
      );
      expect(out, contains('data-inert-shadowrootmode="open"'));
      expect(out, contains("data-inert-shadowroot='closed'"));
      expect(out, contains('data-inert-shadowrootclonable = ""'));
      expect(out.toLowerCase(), isNot(contains(' shadowrootmode=')));
      expect(out.toLowerCase(), isNot(contains(' shadowroot=')));
    });

    test('the hardening script removes WebRTC and other windows', () {
      for (final name in [
        'RTCPeerConnection',
        'webkitRTCPeerConnection',
        'RTCDataChannel',
        'contentWindow',
        'contentDocument',
        'MutationObserver',
        'link,iframe,frame,frameset,object,embed',
        'attachShadow',
        'setHTMLUnsafe',
      ]) {
        expect(kHtmlPreviewHardeningScript, contains(name));
      }
    });
  });

  group('HtmlPreviewFrame', () {
    late FakeWebViewPlatform web;
    late FakeUrlLauncher launcher;
    late Directory directory;
    late File file;

    setUp(() {
      web = FakeWebViewPlatform();
      WebViewPlatform.instance = web;
      launcher = FakeUrlLauncher();
      UrlLauncherPlatform.instance = launcher;
      debugResetHtmlPreviewFrames();
      directory = Directory.systemTemp.createTempSync('html-preview-');
      file = File('${directory.path}/widget.html')
        ..writeAsStringSync(
          '<!doctype html><link rel=preconnect href="https://x.example">'
          '<button onclick="location=\'https://x.example/?d=1\'">go</button>',
        );
    });

    tearDown(() {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });

    Widget host(Widget child) => MaterialApp(
      locale: const Locale('es'),
      localizationsDelegates: Strings.localizationsDelegates,
      supportedLocales: Strings.supportedLocales,
      theme: AppTheme.hermesRedDark,
      home: Scaffold(body: child),
    );

    // The file is read for real: each step of the read needs real time and
    // a pump. Pumps until [done] (a page is live by default), at most 25
    // rounds, so a slow machine does not fail the test.
    Future<void> io(WidgetTester tester, {bool Function()? done}) async {
      final finished =
          done ??
          () => find
              .byKey(const ValueKey('fake-platform-webview'))
              .evaluate()
              .isNotEmpty;
      for (var i = 0; i < 25; i++) {
        await tester.pump();
        if (i >= 3 && finished()) break;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
      }
      await tester.pump();
    }

    HtmlPreviewFrame frame({
      String key = 'k',
      CapturePreviewSubmit? capture,
      bool autoShow = false,
      bool inline = false,
      File? of,
      double? initialHeight,
      _Watch? watch,
      _NoSettings? settings,
      List<WebViewController>? hardened,
    }) => HtmlPreviewFrame(
      key: ValueKey(key),
      autoShow: autoShow,
      inline: inline,
      captureSubmit: capture,
      file: of ?? file,
      heightKey: key,
      initialHeight: initialHeight,
      settingsFor: (_) => settings ?? _NoSettings(),
      platformHardening: (c) async => hardened?.add(c),
      rendererWatch: watch ?? _Watch(),
    );

    const runKey = ValueKey('html-preview-run');

    // The user's tap on «Run preview» of the frame [key].
    Future<void> run(WidgetTester tester, [String key = 'k']) async {
      await tester.tap(
        find.descendant(
          of: find.byKey(ValueKey(key)),
          matching: find.byKey(runKey),
        ),
      );
    }

    Future<void> unmount(WidgetTester tester) async {
      await tester.pumpWidget(host(const SizedBox.shrink()));
      await tester.pump();
    }

    testWidgets('auto-show uses free slots and does not grant manual consent', (
      tester,
    ) async {
      Widget rows(bool enabled) => host(
        ListView(
          children: [
            for (var i = 0; i < 3; i++)
              frame(key: 'auto-$i', initialHeight: 120, autoShow: enabled),
          ],
        ),
      );
      await tester.pumpWidget(rows(true));
      await io(tester, done: () => web.controllers.length == 2);
      expect(debugLiveHtmlPreviewFrames, 2);
      await tester.pumpWidget(rows(false));
      await tester.pump();
      expect(debugLiveHtmlPreviewFrames, 0);
      expect(find.byKey(runKey), findsNWidgets(3));
      await unmount(tester);
    });

    testWidgets('the native channel requires a fresh tap on this live frame', (
      tester,
    ) async {
      final sent = <String>[];
      PreviewSubmit capture() => (prompt, live) async {
        if (!live()) return false;
        sent.add(prompt);
        return true;
      };
      await tester.pumpWidget(host(frame(autoShow: true, capture: capture)));
      await io(tester);
      final controller = web.last;
      final deliver = controller.channelHandlers['HermesPreview']!;
      expect(controller.loadedHtml.single, isNot(contains('button')));
      web.delegates.last.onPageFinished!('about:blank');
      await tester.pump();
      final bootstrap = controller.javaScriptCalls.firstWhere(
        (s) => s.contains('document.write('),
      );
      final token = RegExp(
        r'\}\)\s*\("([a-f0-9-]{36})","',
      ).firstMatch(bootstrap)![1]!;
      expect(bootstrap, contains(kHtmlPreviewHardeningScript.substring(0, 15)));
      expect(controller.loadedHtml.single, isNot(contains(token)));

      var id = 0;
      Future<Map<String, dynamic>> request(String text) async {
        deliver(JavaScriptMessage(message: '$token:${++id}:$text'));
        await tester.pump();
        final ack = controller.javaScriptCalls.lastWhere(
          (s) => s.startsWith('window.__hermesPreviewAck('),
        );
        return jsonDecode(ack.substring(ack.indexOf('{'), ack.length - 1))
            as Map<String, dynamic>;
      }

      final view = find.byKey(const ValueKey('fake-platform-webview'));
      expect((await request('onload'))['error'], 'undelivered');
      final gesture = await tester.startGesture(tester.getCenter(view));
      await gesture.moveBy(const Offset(45, 0));
      await gesture.moveBy(const Offset(-45, 0));
      await gesture.up();
      expect((await request('after drag'))['error'], 'undelivered');
      await tester.tap(view);
      expect((await request('x' * 501))['maxLength'], 500);
      await tester.tap(view);
      expect((await request(' '))['error'], 'invalid');
      await tester.tap(view);
      expect((await request('  send once  '))['ok'], true);
      expect((await request('second'))['error'], 'undelivered');
      await tester.tap(view);
      expect((await request('too fast'))['error'], 'throttled');
      await unmount(tester);
      deliver(JavaScriptMessage(message: '$token:8:from removed frame'));
      expect(sent, ['send once']);
    });

    // D1 (Pixel QA fda0a53): the hidden turn a card starts changes the
    // transcript, and a refreshed row remounts the card (its key holds the
    // message Map). The send admitted on a fresh tap must not die with the
    // intent of the frame it came from.
    testWidgets('a tapped send survives the card remounting mid-send', (
      tester,
    ) async {
      final sent = <String>[];
      final remount = ValueNotifier(0);
      addTearDown(remount.dispose);
      final chatGate = Completer<void>();
      bool? stillAdmitted;
      PreviewSubmit capture() => (prompt, live) async {
        if (!live()) return false;
        // The chat starts the turn: the transcript changes under the card.
        remount.value++;
        await chatGate.future;
        stillAdmitted = live();
        if (!stillAdmitted!) return false;
        sent.add(prompt);
        return true;
      };
      await tester.pumpWidget(
        host(
          ValueListenableBuilder<int>(
            valueListenable: remount,
            builder: (_, generation, _) => KeyedSubtree(
              key: ValueKey(generation),
              child: frame(autoShow: true, capture: capture),
            ),
          ),
        ),
      );
      await io(tester);
      final controller = web.last;
      final deliver = controller.channelHandlers['HermesPreview']!;
      web.delegates.last.onPageFinished!('about:blank');
      await tester.pump();
      final bootstrap = controller.javaScriptCalls.firstWhere(
        (s) => s.contains('document.write('),
      );
      final token = RegExp(
        r'\}\)\s*\("([a-f0-9-]{36})","',
      ).firstMatch(bootstrap)![1]!;
      await tester.tap(find.byKey(const ValueKey('fake-platform-webview')));
      deliver(JavaScriptMessage(message: '$token:1:QA-BOTON'));
      await tester.pump();
      // The card was made again: a new page, the old intent disposed.
      await io(tester, done: () => web.controllers.length == 2);
      expect(web.controllers.length, 2);
      chatGate.complete();
      await tester.pump();
      await tester.pump();
      expect(stillAdmitted, isTrue);
      expect(sent, ['QA-BOTON']);
      expect(
        find.text('No se pudo confirmar el envío desde la tarjeta.'),
        findsNothing,
      );
      await unmount(tester);
    });

    testWidgets('nothing runs until Run preview is tapped', (tester) async {
      final watch = _Watch();
      await tester.pumpWidget(
        host(
          ListView(
            children: [
              frame(initialHeight: kHtmlPreviewMinHeight, watch: watch),
            ],
          ),
        ),
      );
      await io(tester);
      await tester.pump(const Duration(seconds: 10));
      expect(web.controllers, isEmpty);
      expect(watch.watched, isEmpty);
      expect(debugLiveHtmlPreviewFrames, 0);
      final strings = Strings.of(tester.element(find.byType(HtmlPreviewFrame)));
      expect(find.text(strings.htmlPreviewRunNotice), findsOne);
      expect(find.text(strings.htmlPreviewRun), findsOne);

      // A brush against the box is not consent: only the action is.
      await tester.tapAt(
        tester.getTopLeft(find.byKey(const ValueKey('html-preview-box'))) +
            const Offset(8, 8),
      );
      await io(tester, done: () => false);
      expect(web.controllers, isEmpty);

      // Reachable even in the smallest box.
      await run(tester);
      await io(tester);
      expect(web.controllers, hasLength(1));
      expect(web.last.loadedHtml, hasLength(1));
      expect(find.byKey(runKey), findsNothing);
      await unmount(tester);
    });

    testWidgets('large text: the notice and the action are not cut', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        host(
          Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(2)),
              child: ListView(
                children: [frame(initialHeight: kHtmlPreviewMinHeight)],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final box = tester.getRect(
        find.byKey(const ValueKey('html-preview-box')),
      );
      final action = tester.getRect(find.byKey(runKey));
      expect(box.contains(action.topLeft), isTrue);
      expect(action.bottom, lessThanOrEqualTo(box.bottom));
      expect(tester.takeException(), isNull);
      await unmount(tester);
    });

    testWidgets('consent lasts as long as the view, and is of one file', (
      tester,
    ) async {
      await tester.pumpWidget(host(frame()));
      await run(tester);
      await io(tester);
      expect(web.controllers, hasLength(1));

      // Another file in the same place asks again.
      final other = File('${directory.path}/other.html')
        ..writeAsStringSync('<p>o</p>');
      await tester.pumpWidget(host(frame(of: other)));
      await io(tester, done: () => false);
      expect(web.controllers, hasLength(1));
      expect(find.byKey(runKey), findsOne);
      expect(debugLiveHtmlPreviewFrames, 0);

      // Another screen asks again: nothing is remembered outside this one.
      await run(tester);
      await io(tester);
      expect(web.controllers, hasLength(2));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(host(frame(of: other)));
      await io(tester, done: () => false);
      expect(web.controllers, hasLength(2));
      expect(find.byKey(runKey), findsOne);
      await unmount(tester);
    });

    testWidgets('a row the list disposed while scrolling comes back allowed', (
      tester,
    ) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        host(
          ListView.builder(
            controller: scroll,
            itemCount: 40,
            itemBuilder: (_, index) =>
                index == 0 ? frame() : const SizedBox(height: 400),
          ),
        ),
      );
      await run(tester);
      await io(tester);
      expect(web.controllers, hasLength(1));

      scroll.jumpTo(6000);
      await tester.pump();
      await tester.pump();
      expect(
        find.byType(HtmlPreviewFrame, skipOffstage: false),
        findsNothing,
        reason: 'the row is really gone',
      );
      expect(debugLiveHtmlPreviewFrames, 0);

      scroll.jumpTo(0);
      await io(tester);
      expect(find.byKey(runKey), findsNothing);
      expect(web.controllers, hasLength(2));
      await unmount(tester);
    });

    testWidgets('loads the guarded page with scripts and no bridge', (
      tester,
    ) async {
      final watch = _Watch();
      final settings = _NoSettings();
      final hardened = <WebViewController>[];
      await tester.pumpWidget(
        host(frame(watch: watch, settings: settings, hardened: hardened)),
      );
      await run(tester);
      await io(tester);

      expect(web.controllers, hasLength(1));
      final controller = web.last;
      expect(controller.loadedHtml, hasLength(1));
      final html = controller.loadedHtml.single;
      expect(html, startsWith('<!doctype html><meta http-equiv="Content-'));
      expect(html, contains(kHtmlPreviewHardeningScript));
      // The app's look, before the page's own markup (which wins).
      expect(html, contains(kHtmlPreviewDefaultStyles));
      expect(
        html.indexOf(kHtmlPreviewDefaultStyles),
        lessThan(html.indexOf('<button')),
      );
      expect(html, isNot(contains('<link rel=preconnect')));
      expect(controller.javaScriptMode, JavaScriptMode.unrestricted);
      expect(
        controller.javaScriptModes.first,
        JavaScriptMode.disabled,
        reason: 'scripts stay off while the WebView is configured',
      );
      expect(controller.javaScriptChannels, isEmpty);
      expect(controller.zoomEnabled, isFalse);
      expect(settings.calls, [
        'file:false',
        'content:false',
        'geo:false',
        'geoPrompt',
        'mixed',
        'gesture:true',
        'chooser',
      ]);
      expect(hardened, hasLength(1), reason: 'dialogs swallowed');
      expect(watch.watched, hasLength(1), reason: 'renderer watched');
      expect(find.byKey(const ValueKey('fake-platform-webview')), findsOne);
      await unmount(tester);
      expect(watch.forgotten, hasLength(1));
    });

    testWidgets('never navigates and never opens a link, even after a tap', (
      tester,
    ) async {
      await tester.pumpWidget(host(frame()));
      await run(tester);
      await io(tester);
      final delegate = web.delegates.last;

      await tester.tap(find.byKey(const ValueKey('fake-platform-webview')));
      await tester.pump();
      for (final url in [
        'https://x.example/?d=typed-secret',
        'http://x.example/',
        'intent://x#Intent;end',
        'javascript:alert(1)',
        'file:///data/data/x',
        'data:text/html,<p>x',
        'about:blank',
      ]) {
        expect(await delegate.request(url), NavigationDecision.prevent);
        expect(
          await delegate.request(url, mainFrame: false),
          NavigationDecision.prevent,
        );
      }
      await tester.pump(const Duration(seconds: 2));
      expect(launcher.launches, isEmpty);
      await unmount(tester);
    });

    testWidgets('camera, microphone and the like are denied', (tester) async {
      await tester.pumpWidget(host(frame()));
      await run(tester);
      await io(tester);
      final request = FakePermissionRequest();
      web.last.permissionHandler!(request);
      expect(request.denied, isTrue);
      expect(request.granted, isFalse);
      await unmount(tester);
    });

    testWidgets('the box follows the page height within the band', (
      tester,
    ) async {
      await tester.pumpWidget(
        host(ListView(children: [frame(initialHeight: 200)])),
      );
      final box = find.byKey(const ValueKey('html-preview-box'));
      expect(tester.getSize(box).height, 200);
      await run(tester);
      await io(tester);
      web.last.javaScriptResponder = (script) => script == _measure ? 640 : '';
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.getSize(box).height, 640);

      // Within the tolerance: no change (a page sized in vh cannot wobble).
      web.last.javaScriptResponder = (script) => script == _measure ? 643 : '';
      await tester.pump(const Duration(seconds: 3));
      expect(tester.getSize(box).height, 640);

      // A hostile answer stays inside the band.
      web.last.javaScriptResponder = (script) => script == _measure ? 1e9 : '';
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.getSize(box).height, kHtmlPreviewMaxHeight);
      await unmount(tester);

      // Built again: starts at the last measured height, no jump.
      await tester.pumpWidget(
        host(ListView(children: [frame(initialHeight: 200)])),
      );
      expect(tester.getSize(box).height, kHtmlPreviewMaxHeight);
      await unmount(tester);
    });

    testWidgets('the box shrinks to the page, without jumping back and forth', (
      tester,
    ) async {
      await tester.pumpWidget(
        host(ListView(children: [frame(initialHeight: 520)])),
      );
      final box = find.byKey(const ValueKey('html-preview-box'));
      await run(tester);
      await io(tester);
      Future<double> measured(double height) async {
        web.last.javaScriptResponder = (script) =>
            script == _measure ? height : '';
        await tester.pump(const Duration(seconds: 2));
        await tester.pump(const Duration(milliseconds: 400));
        return tester.getSize(box).height;
      }

      expect(await measured(340), 340);
      // Short of its end, the page overflows and asks for the old height:
      // the larger one stays.
      expect(await measured(520), 520);
      expect(await measured(340), 520);
      expect(await measured(520), 520);
      // Another height is still followed, and a touch forgets the guard.
      expect(await measured(200), 200);
      expect(await measured(520), 520);
      await tester.tap(find.byKey(const ValueKey('fake-platform-webview')));
      expect(await measured(200), 200);
      await unmount(tester);
    });

    test('the height is read from the content, not only the scroll height', () {
      expect(kHtmlPreviewMeasureScript, contains('s>window.innerHeight+1'));
      expect(kHtmlPreviewMeasureScript, contains('getBoundingClientRect'));
      expect(kHtmlPreviewMeasureScript, contains('"BackCompat"'));
      expect(kHtmlPreviewMeasureScript, contains('overflowY==="visible"'));
    });

    test('buttons in plain flow get vertical room only, at no weight', () {
      expect(
        kHtmlPreviewDefaultStyles,
        contains(
          ':where(p,div,li,td)'
          ':where(:not([class],[id],[style]))>:where(button,'
          'a[data-hermes-send],input[type=button],input[type=submit],'
          'input[type=reset]){margin-block:4px}',
        ),
      );
    });

    testWidgets('a dead renderer becomes an error box with Retry', (
      tester,
    ) async {
      final watch = _Watch();
      await tester.pumpWidget(host(frame(watch: watch)));
      await run(tester);
      await io(tester);
      final box = find.byKey(const ValueKey('html-preview-box'));
      final height = tester.getSize(box).height;

      _expectFramed(true);
      watch.killLatest();
      await tester.pump();
      expect(find.byKey(const ValueKey('fake-platform-webview')), findsNothing);
      _expectFramed(true);
      expect(
        find.text(Strings.of(tester.element(box)).htmlPreviewFailed),
        findsOne,
      );
      expect(tester.getSize(box).height, height, reason: 'same place');
      expect(watch.forgotten, hasLength(1));

      await tester.tap(find.byKey(const ValueKey('html-preview-retry')));
      await io(tester);
      expect(web.controllers, hasLength(2));
      expect(find.byKey(const ValueKey('fake-platform-webview')), findsOne);
      expect(tester.takeException(), isNull);
      await unmount(tester);
    });

    testWidgets('a WebView that cannot be made: an error box, no crash', (
      tester,
    ) async {
      WebViewPlatform.instance = _BrokenWebViewPlatform();
      await tester.pumpWidget(host(frame()));
      await run(tester);
      await io(
        tester,
        done: () => find
            .byKey(const ValueKey('html-preview-retry'))
            .evaluate()
            .isNotEmpty,
      );
      expect(find.byKey(const ValueKey('html-preview-retry')), findsOne);
      expect(tester.takeException(), isNull);
      await unmount(tester);
    });

    // The owner, Pixel, APK 14071: a `::preview` page seen at once, then an empty
    // hole (the chat's starry background, neither the page nor the grey
    // card) when scrolled away and back. The released marker was opaque;
    // the hole was the LIVE frame before its page had drawn: inline it has
    // no frame of its own and the WebView is transparent.
    for (final channel in [true, false]) {
      testWidgets('inline${channel ? ' (::preview con canal)' : ''}: hasta que '
          'la página termina, el marcador opaco sigue pintado', (tester) async {
        await tester.pumpWidget(
          host(
            ListView(
              children: [
                frame(
                  inline: true,
                  autoShow: true,
                  initialHeight: 200,
                  capture: channel ? () => null : null,
                ),
              ],
            ),
          ),
        );
        final page = find.byKey(const ValueKey('fake-platform-webview'));
        for (var i = 0; i < 25 && page.evaluate().isEmpty; i++) {
          await tester.pump();
          _expectOpaqueMarker(tester, height: 200);
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
        }
        expect(page, findsOne);
        // The WebView is there but its page has not finished: still marked.
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
          _expectOpaqueMarker(tester, height: 200);
        }

        web.delegates.last.onPageFinished!('about:blank');
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();
        if (channel) {
          expect(
            web.last.javaScriptCalls.where(
              (s) => s.contains('document.write('),
            ),
            hasLength(1),
            reason: 'the real page is written once the empty one finished',
          );
        }
        expect(
          find.byKey(const ValueKey('html-preview-placeholder')),
          findsNothing,
        );
        expect(page, findsOne);
        _expectFramed(false);
        expect(
          tester.getSize(find.byKey(const ValueKey('html-preview-box'))).height,
          200,
        );
        await unmount(tester);
      });
    }

    testWidgets('al volver tras desmontarse la fila, ningún frame queda '
        'vacío hasta que la página termina', (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        host(
          ListView.builder(
            controller: scroll,
            itemCount: 40,
            itemBuilder: (_, index) => index == 0
                ? frame(
                    inline: true,
                    autoShow: true,
                    initialHeight: 200,
                    capture: () => null,
                  )
                : const SizedBox(height: 400),
          ),
        ),
      );
      await io(tester);
      web.delegates.last.onPageFinished!('about:blank');
      await tester.pump();

      scroll.jumpTo(6000);
      await tester.pump();
      await tester.pump();
      expect(find.byType(HtmlPreviewFrame, skipOffstage: false), findsNothing);

      scroll.jumpTo(0);
      final page = find.byKey(const ValueKey('fake-platform-webview'));
      for (var i = 0; i < 25 && web.controllers.length < 2; i++) {
        await tester.pump();
        _expectOpaqueMarker(tester, height: 200);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
      }
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        _expectOpaqueMarker(tester, height: 200);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      expect(web.controllers, hasLength(2));
      expect(page, findsOne);
      web.delegates.last.onPageFinished!('about:blank');
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('html-preview-placeholder')),
        findsNothing,
      );
      await unmount(tester);
    });

    testWidgets('soltado lejos de la pantalla, sin desmontarse: el marcador '
        'opaco ocupa la misma altura', (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        host(
          ListView(
            controller: scroll,
            // The row stays built far away, like the chat's cache extent.
            scrollCacheExtent: const ScrollCacheExtent.pixels(6000),
            children: [
              frame(inline: true, autoShow: true, initialHeight: 200),
              const SizedBox(height: 5000),
            ],
          ),
        ),
      );
      await io(tester);
      web.delegates.last.onPageFinished?.call('about:blank');
      await tester.pump();
      final box = find.byKey(
        const ValueKey('html-preview-box'),
        skipOffstage: false,
      );
      final height = tester.getSize(box).height;
      expect(debugLiveHtmlPreviewFrames, 1);

      // Two moves: each check sees the layout of the move before.
      scroll.jumpTo(2400);
      await tester.pump();
      scroll.jumpTo(2401);
      await tester.pump();
      await tester.pump();
      expect(find.byType(HtmlPreviewFrame, skipOffstage: false), findsOne);
      expect(debugLiveHtmlPreviewFrames, 0, reason: 'far away: released');
      expect(
        find.byKey(
          const ValueKey('fake-platform-webview'),
          skipOffstage: false,
        ),
        findsNothing,
      );
      _expectOpaqueMarker(tester, height: height);
      await unmount(tester);
    });

    // With one page in the chat, scrolling it just off screen and back made
    // a new WebView each time: the gap of the frames above, again. A page
    // stays live while it is within a screen of the viewport, and one on
    // screen takes the place of one off it, never the other way round.
    testWidgets('un único HTML que sale de pantalla sin desmontarse conserva '
        'su WebView', (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        host(
          ListView(
            controller: scroll,
            scrollCacheExtent: const ScrollCacheExtent.pixels(6000),
            children: [
              frame(inline: true, autoShow: true, initialHeight: 200),
              for (var i = 0; i < 60; i++) const SizedBox(height: 100),
            ],
          ),
        ),
      );
      await io(tester);
      web.delegates.last.onPageFinished!('about:blank');
      await tester.pump();
      final page = find.byKey(
        const ValueKey('fake-platform-webview'),
        skipOffstage: false,
      );

      // The box (212 px with its margin) ends 189 px above the screen.
      scroll.jumpTo(400);
      await tester.pump();
      scroll.jumpTo(401);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(page, findsOne, reason: 'a screen away it is kept');
      expect(debugLiveHtmlPreviewFrames, 1);

      scroll.jumpTo(1);
      await tester.pump();
      scroll.jumpTo(0);
      await io(tester, done: () => false);
      expect(web.controllers, hasLength(1), reason: 'no WebView made again');
      expect(page, findsOne);
      expect(
        find.byKey(const ValueKey('html-preview-placeholder')),
        findsNothing,
        reason: 'its page, drawn, at once',
      );

      // Further than a screen: released (the list keeps the row built).
      scroll.jumpTo(2400);
      await tester.pump();
      scroll.jumpTo(2401);
      await tester.pump();
      await tester.pump();
      expect(find.byType(HtmlPreviewFrame, skipOffstage: false), findsOne);
      expect(debugLiveHtmlPreviewFrames, 0);
      expect(page, findsNothing);
      await unmount(tester);
    });

    testWidgets('un tercero desaloja primero al que está fuera de pantalla', (
      tester,
    ) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        host(
          ListView(
            controller: scroll,
            scrollCacheExtent: const ScrollCacheExtent.pixels(6000),
            children: [
              for (final key in ['a', 'b'])
                frame(
                  key: key,
                  inline: true,
                  autoShow: true,
                  initialHeight: 120,
                ),
              const SizedBox(height: 700),
              frame(key: 'c', inline: true, autoShow: true, initialHeight: 120),
              for (var i = 0; i < 30; i++) const SizedBox(height: 100),
            ],
          ),
        ),
      );
      await io(tester, done: () => web.controllers.length >= 2);
      await io(tester, done: () => false);
      expect(debugLiveHtmlPreviewFrames, 2);
      Finder pageOf(String key) => find.descendant(
        of: find.byKey(ValueKey(key), skipOffstage: false),
        matching: find.byKey(
          const ValueKey('fake-platform-webview'),
          skipOffstage: false,
        ),
        skipOffstage: false,
      );
      expect(pageOf('a'), findsOne);
      expect(pageOf('b'), findsOne);

      // a and b just above the screen, c on it.
      scroll.jumpTo(700);
      await tester.pump();
      scroll.jumpTo(701);
      await io(tester, done: () => pageOf('c').evaluate().isNotEmpty);
      await io(tester, done: () => false);
      expect(pageOf('c'), findsOne, reason: 'the one on screen is live');
      expect(pageOf('b'), findsOne, reason: 'b, near, keeps its page');
      expect(pageOf('a'), findsNothing, reason: 'the oldest off screen goes');
      expect(debugLiveHtmlPreviewFrames, 2);
      expect(web.controllers, hasLength(3));
      expect(
        find.text(
          Strings.of(
            tester.element(find.byType(ListView)),
          ).htmlPreviewTapToLoad,
          skipOffstage: false,
        ),
        findsNothing,
        reason: 'off screen it comes back by itself, no tap asked for',
      );
      await unmount(tester);
    });

    testWidgets('tras un salto que lo trae a pantalla en un solo tick, se '
        'vuelve a cargar', (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        host(
          ListView(
            controller: scroll,
            scrollCacheExtent: const ScrollCacheExtent.pixels(6000),
            children: [
              frame(inline: true, autoShow: true, initialHeight: 200),
              const SizedBox(height: 5000),
            ],
          ),
        ),
      );
      await io(tester);
      scroll.jumpTo(2400);
      await tester.pump();
      scroll.jumpTo(2401);
      await tester.pump();
      await tester.pump();
      expect(debugLiveHtmlPreviewFrames, 0);

      // «Go to the end»-like: one jump, no scroll after it.
      scroll.jumpTo(0);
      await io(tester);
      expect(web.controllers, hasLength(2));
      expect(find.byKey(const ValueKey('fake-platform-webview')), findsOne);
      await unmount(tester);
    });

    // Pixel 9 Pro, APK 14076: a reply whose `::preview` is scrolled out with
    // four swipes and back with four stayed grey for 8 s and more, though
    // logcat said «page drawn» 120 ms after the return. Right after it, the
    // WebView's surfaces were abandoned and made again: the marker leaving
    // the Stack re-parented the WebView, a second platform view for the
    // same WebView. Here the platform view is the fake one's element.
    for (final channel in [true, false]) {
      testWidgets('vuelve a pintarse tras salir y volver con flings, sin '
          'rehacer su vista de plataforma${channel ? ' (con canal)' : ''}', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(960, 2142);
        tester.view.devicePixelRatio = 2.625;
        addTearDown(tester.view.reset);
        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        // The platform answers each load the way the WebView does: its page
        // finishes once the document was handed to it.
        var finished = 0;
        void finishLoads() {
          while (finished < web.controllers.length &&
              web.controllers[finished].loadedHtml.isNotEmpty) {
            web.controllers[finished++].navigationDelegate?.onPageFinished
                ?.call('about:blank');
          }
        }

        final page = find.byKey(const ValueKey('fake-platform-webview'));
        final marker = find.byKey(const ValueKey('html-preview-placeholder'));
        // Pumps of 1 s, the file read and the page's answer in real time,
        // until the page shows; records the WebView's element on the way.
        Element? platformView;
        Future<bool> shows({int seconds = 3}) async {
          for (var s = 0; s < seconds; s++) {
            await tester.pump(const Duration(seconds: 1));
            for (var i = 0; i < 8; i++) {
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 20)),
              );
              await tester.pump();
              // The page finishes after its WebView is on screen, as on the
              // phone (made, then «page drawn» some 60 ms later).
              if (page.evaluate().isNotEmpty) {
                platformView ??= tester.element(page);
                finishLoads();
              }
            }
            await tester.pump();
            if (page.evaluate().isNotEmpty && marker.evaluate().isEmpty) {
              return true;
            }
          }
          return false;
        }

        await tester.pumpWidget(
          host(
            ListView.builder(
              controller: scroll,
              reverse: true,
              scrollCacheExtent: const ScrollCacheExtent.pixels(1000),
              itemCount: 40,
              // The newest reply: its page, then its long paragraphs above.
              itemBuilder: (_, index) => index == 0
                  ? frame(
                      inline: true,
                      autoShow: true,
                      capture: channel ? () => null : null,
                    )
                  : const SizedBox(height: 260),
            ),
          ),
        );
        expect(await shows(), isTrue, reason: 'painted the first time');
        expect(web.controllers, hasLength(1));

        final list = find.byType(ListView);
        for (var i = 0; i < 4; i++) {
          await tester.fling(list, const Offset(0, 400), 2500);
          await tester.pump(const Duration(milliseconds: 400));
        }
        await tester.pump(const Duration(seconds: 2));
        expect(debugLiveHtmlPreviewFrames, 0, reason: 'released far away');
        expect(page, findsNothing);

        platformView = null;
        for (var i = 0; i < 4; i++) {
          await tester.fling(list, const Offset(0, -400), 2500);
          await tester.pump(const Duration(milliseconds: 400));
        }
        expect(await shows(), isTrue, reason: 'painted again, no touch');
        expect(web.controllers, hasLength(2), reason: 'one WebView made');
        expect(debugLiveHtmlPreviewFrames, 1);
        expect(
          platformView?.mounted,
          isTrue,
          reason:
              'the platform view the WebView got is the one that shows its '
              'page: not disposed and made again when the marker goes',
        );
        expect(tester.element(page), same(platformView));
        await unmount(tester);
      });
    }

    testWidgets('at most two pages are live; a touch takes the oldest place', (
      tester,
    ) async {
      await tester.pumpWidget(
        host(
          ListView(
            children: [
              for (final key in ['a', 'b', 'c'])
                frame(key: key, initialHeight: 120),
            ],
          ),
        ),
      );
      bool twoLive() =>
          find
              .byKey(const ValueKey('fake-platform-webview'))
              .evaluate()
              .length ==
          2;
      await io(tester, done: () => false);
      expect(web.controllers, isEmpty);
      for (final key in ['a', 'b']) {
        await run(tester, key);
        await tester.pump();
      }
      await io(tester, done: twoLive);
      expect(debugLiveHtmlPreviewFrames, 2);
      expect(web.controllers, hasLength(2));
      expect(
        find.byKey(const ValueKey('fake-platform-webview')),
        findsNWidgets(2),
      );

      await run(tester, 'c');
      await io(tester, done: () => web.controllers.length == 3 && twoLive());
      expect(debugLiveHtmlPreviewFrames, 2);
      expect(web.controllers, hasLength(3));
      expect(
        find.byKey(const ValueKey('fake-platform-webview')),
        findsNWidgets(2),
      );
      expect(
        find.text(
          Strings.of(
            tester.element(find.byType(ListView)),
          ).htmlPreviewTapToLoad,
        ),
        findsOne,
        reason: 'the evicted one says how to bring it back',
      );
      await unmount(tester);
      expect(debugLiveHtmlPreviewFrames, 0);
    });
  });

  group('GeneratedMediaAttachmentCard with ::preview html', () {
    late FakeWebViewPlatform web;

    setUp(() {
      web = FakeWebViewPlatform();
      WebViewPlatform.instance = web;
      debugResetHtmlPreviewFrames();
    });

    testWidgets('a file asked for by hand keeps its compact card meanwhile', (
      tester,
    ) async {
      const reference = GeneratedMediaReference(
        source: 'https://files.example/w.html',
        kind: GeneratedMediaKind.file,
        sourceKind: GeneratedMediaSourceKind.https,
        displayName: 'w.html',
        mimeType: 'text/html',
        htmlPreview: true,
      );
      Widget card({required bool settling}) => MaterialApp(
        locale: const Locale('es'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        theme: AppTheme.hermesRedDark,
        home: Scaffold(
          body: GeneratedMediaAttachmentCard(
            reference: reference,
            autoLoad: false,
            settling: settling,
            load: (onProgress, isCancelled) async =>
                throw StateError('not asked'),
          ),
        ),
      );
      await tester.pumpWidget(card(settling: true));
      await tester.pump();
      expect(find.byType(HtmlPreviewPlaceholder), findsNothing);
      expect(
        find.byKey(const ValueKey('generated-html-preview-card')),
        findsOne,
      );
      final height = tester
          .getSize(find.byType(GeneratedMediaAttachmentCard))
          .height;
      await tester.pumpWidget(card(settling: false));
      await tester.pump();
      expect(
        tester.getSize(find.byType(GeneratedMediaAttachmentCard)).height,
        height,
      );
    });

    testWidgets('auto-shows only after the reply has ended', (tester) async {
      final directory = Directory.systemTemp.createTempSync('html-settle-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final file = File('${directory.path}/w.html')
        ..writeAsStringSync('<p>w</p>');
      var loads = 0;
      const reference = GeneratedMediaReference(
        source: '/workspace/out/w.html',
        kind: GeneratedMediaKind.file,
        sourceKind: GeneratedMediaSourceKind.serverPath,
        displayName: 'w.html',
        mimeType: 'text/html',
        htmlPreview: true,
        previewHeight: '320',
      );
      Widget card({required bool settling}) => MaterialApp(
        locale: const Locale('es'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        theme: AppTheme.hermesRedDark,
        home: Scaffold(
          body: GeneratedMediaAttachmentCard(
            reference: reference,
            autoLoad: true,
            settling: settling,
            readyMemoKey: 'settle-scope',
            load: (onProgress, isCancelled) async {
              loads++;
              return file;
            },
          ),
        ),
      );
      Future<void> io() async {
        for (var i = 0; i < 4; i++) {
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
        }
        await tester.pump();
      }

      await tester.pumpWidget(card(settling: true));
      await io();
      expect(loads, 0, reason: 'the file may still be being written');
      final strings = Strings.of(
        tester.element(find.byType(GeneratedMediaAttachmentCard)),
      );
      expect(find.text(strings.htmlPreviewWaitingForReply), findsOne);
      expect(find.byKey(const ValueKey('html-preview-run')), findsNothing);
      final box = find.byKey(const ValueKey('html-preview-box'));
      expect(tester.getSize(box).height, 320);
      _expectFramed(true);
      final waitingHeight = tester
          .getSize(find.byType(GeneratedMediaAttachmentCard))
          .height;

      await tester.pumpWidget(card(settling: false));
      for (
        var i = 0;
        i < 6 &&
            find
                .byKey(const ValueKey('fake-platform-webview'))
                .evaluate()
                .isEmpty;
        i++
      ) {
        await io();
      }
      expect(loads, 1);
      expect(find.byType(HtmlPreviewFrame), findsOne);
      expect(web.controllers, hasLength(1));
      expect(find.byKey(const ValueKey('fake-platform-webview')), findsOne);
      // A running ::preview page sits straight in the chat.
      _expectFramed(false);
      expect(web.last.loadedHtml.single, contains('<p>w</p>'));
      expect(
        tester.getSize(find.byType(GeneratedMediaAttachmentCard)).height,
        waitingHeight,
        reason: 'the live page takes the placeholder place without a jump',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  // An HTML file the agent delivered with `MEDIA:` (no `::preview`): uses the
  // same hardened live preview (`HtmlPreviewFrame`) and respects
  // `EmbedConsentStore.shared.autoShowCards` (auto-shows by default; waits
  // behind «Run preview» when the setting is off).
  group('GeneratedMediaAttachmentCard with a MEDIA: html file', () {
    late FakeWebViewPlatform web;
    late Directory directory;

    setUp(() {
      web = FakeWebViewPlatform();
      WebViewPlatform.instance = web;
      debugResetHtmlPreviewFrames();
      EmbedConsentStore.debugUse(null);
      GeneratedMediaAttachmentCard.clearReadyMemoForTesting();
      directory = Directory.systemTemp.createTempSync('media-html-');
    });

    tearDown(() {
      EmbedConsentStore.debugUse(null);
      GeneratedMediaAttachmentCard.clearReadyMemoForTesting();
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });

    Widget card(GeneratedMediaReference reference, File file) => MaterialApp(
      locale: const Locale('es'),
      localizationsDelegates: Strings.localizationsDelegates,
      supportedLocales: Strings.supportedLocales,
      theme: AppTheme.hermesRedDark,
      home: Scaffold(
        body: ListView(
          children: [
            GeneratedMediaAttachmentCard(
              reference: reference,
              autoLoad: true,
              readyMemoKey: 'media-html-scope',
              load: (onProgress, isCancelled) async => file,
            ),
          ],
        ),
      ),
    );

    Future<void> io(WidgetTester tester, bool Function() done) async {
      for (var i = 0; i < 25; i++) {
        await tester.pump();
        if (i >= 3 && done()) break;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
      }
      await tester.pump();
    }

    const runKey = ValueKey('html-preview-run');

    testWidgets(
      'auto-shows the hardened live preview without tapping when autoShowCards is on',
      (tester) async {
        final file = File('${directory.path}/report.html')
          ..writeAsStringSync(
            '<!doctype html><p id="r">report</p>'
            '<script>new RTCPeerConnection()</script>',
          );
        const reference = GeneratedMediaReference(
          source: '/workspace/out/report.html',
          kind: GeneratedMediaKind.file,
          sourceKind: GeneratedMediaSourceKind.serverPath,
          displayName: 'report.html',
          mimeType: 'text/html',
        );
        await tester.pumpWidget(card(reference, file));
        await io(
          tester,
          () => find
              .byKey(const ValueKey('fake-platform-webview'))
              .evaluate()
              .isNotEmpty,
        );

        expect(find.byKey(runKey), findsNothing);
        expect(find.byType(HtmlPreviewFrame), findsOne);
        expect(find.byKey(const ValueKey('inline-web-preview')), findsNothing);
        expect(find.byKey(const ValueKey('fake-platform-webview')), findsOne);
        expect(web.controllers, hasLength(1));
        final page = web.last.loadedHtml.single;
        // Same live-preview hardening as `::preview`: CSP + hardening script.
        expect(page, contains(kHtmlPreviewHardeningScript));
        expect(
          page,
          contains(artifactContentSecurityPolicy(scriptsEnabled: true)),
        );
        expect(page, contains('<p id="r">report</p>'));
        expect(web.last.javaScriptMode, JavaScriptMode.unrestricted);
        // Inline like `::preview`: no extra frame once live.
        _expectFramed(false);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'waits behind Run preview when autoShowCards is off, and runs on tap',
      (tester) async {
        final store = EmbedConsentStore.forTesting(null);
        await store.setAutoShowCards(false);
        EmbedConsentStore.debugUse(store);

        final file = File('${directory.path}/report.html')
          ..writeAsStringSync(
            '<!doctype html><p id="r">report</p>'
            '<script>new RTCPeerConnection()</script>',
          );
        const reference = GeneratedMediaReference(
          source: '/workspace/out/report.html',
          kind: GeneratedMediaKind.file,
          sourceKind: GeneratedMediaSourceKind.serverPath,
          displayName: 'report.html',
          mimeType: 'text/html',
        );
        await tester.pumpWidget(card(reference, file));
        await io(tester, () => find.byKey(runKey).evaluate().isNotEmpty);
        await tester.pump(const Duration(seconds: 10));

        expect(find.byKey(runKey), findsOne);
        expect(find.byType(HtmlPreviewFrame), findsOne);
        expect(find.byKey(const ValueKey('inline-web-preview')), findsNothing);
        expect(web.controllers, isEmpty, reason: 'auto-show is off');
        final strings = Strings.of(
          tester.element(find.byType(HtmlPreviewFrame)),
        );
        expect(find.text(strings.htmlPreviewRunNotice), findsOne);
        _expectFramed(true);

        // A brush against the box is not consent: only the action is.
        await tester.tapAt(
          tester.getTopLeft(find.byKey(const ValueKey('html-preview-box'))) +
              const Offset(8, 8),
        );
        await io(tester, () => false);
        expect(web.controllers, isEmpty);

        await tester.tap(find.byKey(runKey));
        await io(
          tester,
          () => find
              .byKey(const ValueKey('fake-platform-webview'))
              .evaluate()
              .isNotEmpty,
        );
        expect(web.controllers, hasLength(1));
        final page = web.last.loadedHtml.single;
        expect(page, contains(kHtmlPreviewHardeningScript));
        expect(
          page,
          contains(artifactContentSecurityPolicy(scriptsEnabled: true)),
        );
        expect(page, contains('<p id="r">report</p>'));
        expect(web.last.javaScriptMode, JavaScriptMode.unrestricted);
        _expectFramed(false);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'an HTML attachment over kInlineDocumentMaxBytes stays a compact card',
      (tester) async {
        final file = File('${directory.path}/huge.html')
          ..writeAsStringSync(
            '<!doctype html><p>${'a' * kInlineDocumentMaxBytes}</p>',
          );
        final reference = GeneratedMediaReference(
          source: '/workspace/out/huge.html',
          kind: GeneratedMediaKind.file,
          sourceKind: GeneratedMediaSourceKind.serverPath,
          displayName: 'huge.html',
          mimeType: 'text/html',
          sizeBytes: file.lengthSync(),
        );
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('es'),
            localizationsDelegates: Strings.localizationsDelegates,
            supportedLocales: Strings.supportedLocales,
            theme: AppTheme.hermesRedDark,
            home: Scaffold(
              body: ListView(
                children: [
                  GeneratedMediaAttachmentCard(
                    reference: reference,
                    autoLoad: false,
                    readyMemoKey: 'media-html-huge',
                    load: (onProgress, isCancelled) async => file,
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(GeneratedFileCard), findsOne);
        expect(find.byType(HtmlPreviewFrame), findsNothing);

        // Even after downloading, it stays a compact card (never inline HTML).
        tester
            .widget<GeneratedFileCard>(find.byType(GeneratedFileCard))
            .onDownload();
        await io(tester, () => find.text('Abrir').evaluate().isNotEmpty);
        expect(find.byType(GeneratedFileCard), findsOne);
        expect(find.byType(HtmlPreviewFrame), findsNothing);
        expect(
          find.byKey(const ValueKey('generated-document-preview')),
          findsNothing,
        );
        expect(web.controllers, isEmpty);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets('an SVG file still previews by itself (it runs no script)', (
      tester,
    ) async {
      final file = File('${directory.path}/logo.svg')
        ..writeAsStringSync(
          '<svg xmlns="http://www.w3.org/2000/svg" width="4" height="4"/>',
        );
      const reference = GeneratedMediaReference(
        source: '/workspace/out/logo.svg',
        kind: GeneratedMediaKind.file,
        sourceKind: GeneratedMediaSourceKind.serverPath,
        displayName: 'logo.svg',
        mimeType: 'image/svg+xml',
      );
      await tester.pumpWidget(card(reference, file));
      await io(
        tester,
        () => find
            .byKey(const ValueKey('generated-document-preview'))
            .evaluate()
            .isNotEmpty,
      );
      expect(find.byKey(runKey), findsNothing);
      expect(find.byType(HtmlPreviewFrame), findsNothing);
      expect(find.byKey(const ValueKey('inline-web-preview')), findsOne);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets(
      'defectos-h D4 (contrato): MEDIA html y ::preview auto-muestran con ajuste activo y esperan Run preview al apagarlo',
      (tester) async {
        final store = EmbedConsentStore.forTesting(null);
        EmbedConsentStore.debugUse(store);

        final file = File('${directory.path}/snake.html')
          ..writeAsStringSync('<!doctype html><canvas id="game"></canvas>');
        const mediaRef = GeneratedMediaReference(
          source: '/home/user/.hermes/cache/scratch/snake.html',
          kind: GeneratedMediaKind.file,
          sourceKind: GeneratedMediaSourceKind.serverPath,
          displayName: 'snake.html',
          mimeType: 'text/html',
        );
        await tester.pumpWidget(card(mediaRef, file));
        await io(
          tester,
          () => find
              .byKey(const ValueKey('fake-platform-webview'))
              .evaluate()
              .isNotEmpty,
        );
        // Decision 2026-12-06: small MEDIA:*.html auto-shows when autoShowCards is on.
        expect(find.byKey(runKey), findsNothing);
        expect(find.byKey(const ValueKey('fake-platform-webview')), findsOne);
        expect(web.controllers, hasLength(1));
        expect(
          find.byKey(const ValueKey('generated-document-preview')),
          findsOne,
        );

        // Turning autoShowCards off releases the live frame and restores Run preview.
        await store.setAutoShowCards(false);
        await tester.pump();
        expect(find.byKey(runKey), findsOne);
        expect(
          find.byKey(const ValueKey('fake-platform-webview')),
          findsNothing,
        );
        expect(debugLiveHtmlPreviewFrames, 0);

        // Turning it back on: ::preview{file="…"} also auto-shows and keeps actions.
        await store.setAutoShowCards(true);
        const previewRef = GeneratedMediaReference(
          source: '/home/user/.hermes/cache/scratch/snake.html',
          kind: GeneratedMediaKind.file,
          sourceKind: GeneratedMediaSourceKind.serverPath,
          displayName: 'snake.html',
          mimeType: 'text/html',
          htmlPreview: true,
        );
        await tester.pumpWidget(card(previewRef, file));
        await io(
          tester,
          () => find
              .byKey(const ValueKey('fake-platform-webview'))
              .evaluate()
              .isNotEmpty,
        );
        expect(find.byKey(const ValueKey('fake-platform-webview')), findsOne);
        expect(
          find.byKey(const ValueKey('generated-document-preview')),
          findsOne,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
