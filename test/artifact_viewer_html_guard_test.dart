// The full screen HTML viewer («Open» on a preview) is guarded as the live
// preview is: silent dialogs, a watched renderer. An SVG is as it was.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/browser/webview_render_guard.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/artifact_viewer/artifact_viewer_screen.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'support/fake_webview_platform.dart';

class _Watch implements WebViewRendererWatch {
  final watched = <WebViewController, VoidCallback>{};
  final forgotten = <WebViewController>[];

  /// How many pages were loaded when each watch started.
  final loadedAtWatch = <int>[];
  FakeWebViewPlatform? web;

  @override
  Future<void> watch(WebViewController controller, VoidCallback onGone) async {
    watched[controller] = onGone;
    loadedAtWatch.add(web!.last.loadedHtml.length);
  }

  @override
  void forget(WebViewController controller) => forgotten.add(controller);
}

void main() {
  late FakeWebViewPlatform web;
  late _Watch watch;
  late List<int> loadedAtHardening;

  setUp(() {
    web = FakeWebViewPlatform();
    WebViewPlatform.instance = web;
    watch = _Watch()..web = web;
    loadedAtHardening = [];
  });

  Widget viewer(String name, String mime, String body) => MaterialApp(
    theme: AppTheme.fromMode(AppThemeMode.dark),
    locale: const Locale('es'),
    localizationsDelegates: Strings.localizationsDelegates,
    supportedLocales: Strings.supportedLocales,
    home: ArtifactViewerScreen(
      name: name,
      mimeType: mime,
      loadBytes: () async => Uint8List.fromList(utf8.encode(body)),
      webViewSettingsFor: (_) => null,
      rendererWatch: watch,
      platformHardening: (_) async =>
          loadedAtHardening.add(web.last.loadedHtml.length),
    ),
  );

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  testWidgets('HTML: dialogs silenced and renderer watched before the load', (
    tester,
  ) async {
    await tester.pumpWidget(viewer('page.html', 'text/html', '<p>x</p>'));
    await settle(tester);
    expect(loadedAtHardening, [0]);
    expect(watch.loadedAtWatch, [0]);
    expect(web.last.loadedHtml, hasLength(1));

    await tester.pumpWidget(const SizedBox());
    expect(watch.forgotten, hasLength(1));
  });

  testWidgets('HTML: a dead renderer becomes a failure with Retry', (
    tester,
  ) async {
    await tester.pumpWidget(viewer('page.html', 'text/html', '<p>x</p>'));
    await settle(tester);
    const webView = ValueKey('artifact-viewer-webview');

    watch.watched.values.single();
    await tester.pump();
    expect(find.byKey(webView), findsNothing);
    expect(find.byKey(const ValueKey('web-page-failure')), findsOne);
    expect(watch.forgotten, hasLength(1));

    final strings = Strings.of(
      tester.element(find.byKey(const ValueKey('web-page-failure'))),
    );
    await tester.tap(find.text(strings.commonRetry));
    await settle(tester);
    expect(web.controllers, hasLength(2));
    expect(find.byKey(webView), findsOne);
    expect(web.last.loadedHtml.single, contains('<p>x</p>'));
    expect(loadedAtHardening, [0, 0]);
    expect(watch.watched, hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('SVG: as before, no extra guard', (tester) async {
    await tester.pumpWidget(
      viewer('a.svg', 'image/svg+xml', '<svg xmlns="x"/>'),
    );
    await settle(tester);
    expect(web.last.loadedHtml, hasLength(1));
    expect(loadedAtHardening, isEmpty);
    expect(watch.watched, isEmpty);
    await tester.pumpWidget(const SizedBox());
    expect(watch.forgotten, isEmpty);
  });
}
