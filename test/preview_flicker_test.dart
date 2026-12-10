// Opening a chat with several previews made its rows jump and blink.
//
// A file already on the phone (a page, a note, a PDF) drew its Download
// button, then a progress bar, then the file, three heights in a list that
// grows upwards. A page preview dropped its live page in the very frame the
// still picture was set, before the picture had a frame, leaving the box
// empty; and built again it showed a placeholder although its picture was
// in memory. Each is asserted on the frames in between, not on the end.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/generated_media_service.dart';
import 'package:hermes_android/core/services/media_prefetcher.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/artifact_viewer/web_preview.dart';
import 'package:hermes_android/core/widgets/attachment_card.dart';
import 'package:hermes_android/core/widgets/chat/embeds/embed_consent_store.dart';
import 'package:hermes_android/core/widgets/chat/embeds/html_preview_frame.dart'
    show debugResetHtmlPreviewFrames;
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import 'support/fake_webview_platform.dart';

const _pngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAY'
    'AAjCB0C8AAAAASUVORK5CYII=';

const String _scope = 'conn-flicker\u0000default';

Widget _host(Widget child) => MaterialApp(
  locale: const Locale('en'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: AppTheme.fromMode(AppThemeMode.dark),
  home: Scaffold(
    body: ListView(children: [child, const SizedBox(height: 40)]),
  ),
);

void main() {
  group('a file already on the phone', () {
    late Directory temp;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('preview-flicker-');
      GeneratedMediaAttachmentCard.clearReadyMemoForTesting();
      MediaPrefetcher.instance.resetForTesting();
      GeneratedMediaService.cacheRootForTesting = temp;
    });

    tearDown(() {
      GeneratedMediaService.cacheRootForTesting = null;
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    GeneratedMediaReference note(String name) => GeneratedMediaReference(
      source: '/workspace/out/$name',
      kind: GeneratedMediaKind.file,
      sourceKind: GeneratedMediaSourceKind.serverPath,
      displayName: name,
      mimeType: 'text/plain',
    );

    testWidgets('is its ready card on the first frame after a restart: no '
        'Download button, no progress, no fetch', (tester) async {
      final reference = note('notes.txt');
      await tester.runAsync(
        () => GeneratedMediaService.ensureDownloaded(
          _scope,
          reference,
          fetchServerPath: (_) async =>
              Uint8List.fromList(utf8.encode('first line\nsecond line\n')),
          baseDir: temp,
        ),
      );
      // A restart: nothing remembered in memory, only the copy on disk.
      GeneratedMediaAttachmentCard.clearReadyMemoForTesting();
      var loads = 0;
      await tester.pumpWidget(
        _host(
          GeneratedMediaAttachmentCard(
            reference: reference,
            autoLoad: true,
            readyMemoKey: _scope,
            load: (_, _) async {
              loads++;
              throw StateError('a cached file must not be fetched');
            },
          ),
        ),
      );
      final strings = Strings.of(tester.element(find.byType(Scaffold)));

      // The very first frame, and the ones after it.
      for (var frame = 0; frame < 4; frame++) {
        expect(
          find.byType(GeneratedTextPreviewCard),
          findsOneWidget,
          reason: 'frame $frame',
        );
        expect(find.text(strings.commonDownload), findsNothing);
        expect(find.byType(LinearProgressIndicator), findsNothing);
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(find.textContaining('first line'), findsOneWidget);
      expect(loads, 0);
    });

    testWidgets('a name that is never previewed is still not restored', (
      tester,
    ) async {
      final secret = File('${temp.path}/secret.env')..writeAsStringSync('K=1');
      final reference = note('prod.env');
      expect(
        GeneratedMediaService.isSafeForInlinePreviewSync(reference, secret),
        isFalse,
      );
      final plain = File('${temp.path}/plain.txt')..writeAsStringSync('hello');
      final ok = note('plain.txt');
      final sync = GeneratedMediaService.isSafeForInlinePreviewSync(ok, plain);
      final later = await tester.runAsync(
        () => GeneratedMediaService.isSafeForInlinePreview(ok, plain),
      );
      expect(sync, later, reason: 'the same answer as the check of a load');
    });
  });

  group('an HTML page downloaded for the first time', () {
    late Directory temp;
    late FakeWebViewPlatform web;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('preview-first-');
      debugResetHtmlPreviewFrames();
      EmbedConsentStore.debugUse(null);
      GeneratedMediaAttachmentCard.clearReadyMemoForTesting();
      MediaPrefetcher.instance.resetForTesting();
      GeneratedMediaService.cacheRootForTesting = temp;
      WebViewPlatform.instance = web = FakeWebViewPlatform();
    });

    tearDown(() {
      EmbedConsentStore.debugUse(null);
      debugResetHtmlPreviewFrames();
      GeneratedMediaService.cacheRootForTesting = null;
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    GeneratedMediaReference page(String name, {int? size}) =>
        GeneratedMediaReference(
          source: '/workspace/out/$name',
          kind: GeneratedMediaKind.file,
          sourceKind: GeneratedMediaSourceKind.serverPath,
          displayName: name,
          mimeType: 'text/html',
          sizeBytes: size,
        );

    double height(WidgetTester tester) =>
        tester.getSize(find.byType(GeneratedMediaAttachmentCard)).height;

    final loading = find.byKey(
      const ValueKey<String>('generated-document-loading'),
    );
    final ready = find.byKey(
      const ValueKey<String>('generated-document-preview'),
    );

    // The compact download card grew into the preview when the file came
    // and pushed the rest of the reply down. The card now has the size of
    // its preview from the first frame of the download.
    testWidgets('holds the place of its preview while it downloads: the '
        'card is as tall before the file as with it, in every frame', (
      tester,
    ) async {
      final file = File('${temp.path}/report.html')
        ..writeAsStringSync('<!doctype html><p>report</p>');
      final arrived = Completer<File>();
      await tester.pumpWidget(
        _host(
          GeneratedMediaAttachmentCard(
            reference: page('report.html'),
            autoLoad: true,
            readyMemoKey: _scope,
            load: (onProgress, _) {
              onProgress(10, 40);
              return arrived.future;
            },
          ),
        ),
      );
      final progress = find.byType(LinearProgressIndicator);
      for (var i = 0; i < 40 && progress.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        // Waiting to start it already holds the place: never the row.
        expect(find.byType(GeneratedFileCard), findsNothing);
      }
      expect(loading, findsOneWidget);
      expect(find.byType(GeneratedFileCard), findsNothing);
      // The live preview's own box.
      expect(
        find.byKey(const ValueKey('html-preview-placeholder')),
        findsOneWidget,
      );
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 400));
      final reserved = height(tester);
      expect(reserved, greaterThan(200), reason: 'a preview, not a row');

      arrived.complete(file);
      for (var i = 0; i < 80 && ready.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 16));
        expect(height(tester), reserved, reason: 'frame $i');
      }
      expect(ready, findsOneWidget);
      expect(loading, findsNothing);
      final webview = find.byKey(const ValueKey('fake-platform-webview'));
      for (var i = 0; i < 40; i++) {
        if (webview.evaluate().isEmpty) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        await tester.pump(const Duration(milliseconds: 16));
        expect(height(tester), reserved, reason: 'frame $i after the file');
      }
      // Ready with autoShowCards on (default), it runs live without tapping.
      expect(webview, findsOneWidget);
      expect(find.byKey(const ValueKey('html-preview-run')), findsNothing);
      expect(find.byKey(const ValueKey('inline-web-preview')), findsNothing);
      expect(web.controllers, hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets(
      'with autoShowCards off, holds the place without jumping and waits for Run preview',
      (tester) async {
        final store = EmbedConsentStore.forTesting(null);
        await store.setAutoShowCards(false);
        EmbedConsentStore.debugUse(store);

        final file = File('${temp.path}/report.html')
          ..writeAsStringSync('<!doctype html><p>report</p>');
        final arrived = Completer<File>();
        await tester.pumpWidget(
          _host(
            GeneratedMediaAttachmentCard(
              reference: page('report.html'),
              autoLoad: true,
              readyMemoKey: _scope,
              load: (onProgress, _) {
                onProgress(10, 40);
                return arrived.future;
              },
            ),
          ),
        );
        final progress = find.byType(LinearProgressIndicator);
        for (var i = 0; i < 40 && progress.evaluate().isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 50));
          expect(find.byType(GeneratedFileCard), findsNothing);
        }
        await tester.pump(const Duration(milliseconds: 400));
        final reserved = height(tester);
        expect(reserved, greaterThan(200));

        arrived.complete(file);
        for (var i = 0; i < 80 && ready.evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 16));
          expect(height(tester), reserved, reason: 'frame $i');
        }
        expect(ready, findsOneWidget);
        expect(loading, findsNothing);
        for (var i = 0; i < 30; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(height(tester), reserved, reason: 'frame $i after the file');
        }
        expect(find.byKey(const ValueKey('html-preview-run')), findsOneWidget);
        expect(find.byKey(const ValueKey('inline-web-preview')), findsNothing);
        expect(web.controllers, isEmpty);
      },
    );

    testWidgets('Cancel is in the box and goes back to the compact card '
        'with its Download button', (tester) async {
      await tester.pumpWidget(
        _host(
          GeneratedMediaAttachmentCard(
            reference: page('report.html'),
            autoLoad: true,
            readyMemoKey: _scope,
            load: (_, _) => Completer<File>().future,
          ),
        ),
      );
      final progress = find.byType(LinearProgressIndicator);
      for (var i = 0; i < 40 && progress.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        // Waiting to start it already holds the place: never the row.
        expect(find.byType(GeneratedFileCard), findsNothing);
      }
      final strings = Strings.of(tester.element(find.byType(Scaffold)));
      await tester.tap(
        find.byKey(const ValueKey<String>('generated-document-cancel')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(loading, findsNothing);
      expect(find.byType(GeneratedFileCard), findsOneWidget);
      expect(find.text(strings.commonDownload), findsOneWidget);
    });

    testWidgets('a page too big for the inline preview keeps the compact '
        'card', (tester) async {
      await tester.pumpWidget(
        _host(
          GeneratedMediaAttachmentCard(
            reference: page('huge.html', size: 900 * 1024 * 1024),
            autoLoad: true,
            readyMemoKey: _scope,
            load: (_, _) => Completer<File>().future,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(loading, findsNothing);
      expect(find.byType(GeneratedFileCard), findsOneWidget);
    });
  });

  testWidgets('a page preview keeps its page under the picture until the '
      'picture has a frame, and is its picture at once when built again', (
    tester,
  ) async {
    final web = FakeWebViewPlatform();
    WebViewPlatform.instance = web;
    const key = 'flicker-test:page-one';

    Widget preview({
      Future<String?> Function()? resolve,
      String? Function()? known,
      Key? boxKey,
    }) => SizedBox(
      key: boxKey,
      width: 240,
      child: InlineWebPreview(
        document: () async => '<!doctype html><p>page</p>',
        label: 'HTML',
        icon: Icons.language,
        snapshotKey: resolve == null ? key : null,
        resolveSnapshotKey: resolve,
        knownSnapshotKey: known,
        readyScript: 'READY',
        captureScript: 'CAPTURE',
      ),
    );

    await tester.pumpWidget(_host(preview(boxKey: const ValueKey('first'))));
    final page = find.byKey(const ValueKey('inline-web-preview-page'));
    final picture = find.byKey(const ValueKey('inline-web-preview-picture'));

    var sawPage = false;
    for (var i = 0; i < 60 && picture.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (web.controllers.isNotEmpty) {
        web.last.javaScriptResponder ??= (script) {
          if (script.contains('CAPTURE')) {
            return '"data:image/png;base64,$_pngBase64"';
          }
          if (script.contains('READY')) return 1;
          if (script.contains('scrollHeight')) return 120;
          return 0;
        };
      }
      if (page.evaluate().isNotEmpty) sawPage = true;
      if (sawPage) {
        expect(
          page.evaluate().isNotEmpty || picture.evaluate().isNotEmpty,
          isTrue,
          reason: 'never a frame with neither the page nor its picture',
        );
      }
    }
    expect(sawPage, isTrue);
    expect(picture, findsOneWidget);
    // The picture is set but not decoded yet: the page is still under it.
    expect(page, findsOneWidget);

    for (var i = 0; i < 60 && page.evaluate().isNotEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 16));
      expect(picture, findsOneWidget);
    }
    expect(page, findsNothing, reason: 'the page goes once the picture drew');
    expect(picture, findsOneWidget);
    final pagesMade = web.controllers.length;

    // Built again (the chat opened a second time) with a key that takes
    // work to work out, but is already known for these bytes.
    await tester.pumpWidget(_host(const SizedBox.shrink()));
    await tester.pumpWidget(
      _host(
        preview(
          boxKey: const ValueKey('second'),
          resolve: () => Completer<String?>().future,
          known: () => key,
        ),
      ),
    );
    expect(picture, findsOneWidget, reason: 'on its first frame');
    await tester.pump(const Duration(milliseconds: 400));
    expect(picture, findsOneWidget);
    expect(web.controllers, hasLength(pagesMade), reason: 'no page is made');
  });
}
