import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/tokens.dart';
import 'package:hermes_android/core/services/link_preview_fetch.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/utils/byte_bounded_lru_cache.dart';
import 'package:hermes_android/core/widgets/chat/chat_news_card.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/synthetic_images.dart';

/// Valid 1x1 RGB PNG (69 bytes) for deterministic image decoding in tests.
final Uint8List _kTinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ'
  '/pLvAAAAAElFTkSuQmCC',
);

/// Corrupt PNG (valid header, invalid IDAT CRC) to verify decode-error fallback.
final Uint8List _kCorruptPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a'
  'R0kAAAAASUVORK5CYII=',
);

final Uri _kArticleUri = Uri.parse('https://noticias.example/espana/nota-1');

class _StreamingPage {
  _StreamingPage(
    this.head, {
    this.chunk = 4096,
    this.fillerChunks = 256,
  });

  final List<int> head;
  final int chunk;
  final int fillerChunks;
  int pulled = 0;

  Stream<List<int>> bytes() async* {
    for (var i = 0; i < head.length; i += chunk) {
      final end = i + chunk > head.length ? head.length : i + chunk;
      final piece = head.sublist(i, end);
      pulled += piece.length;
      yield piece;
    }
    final filler = List<int>.filled(chunk, 0x61);
    for (var i = 0; i < fillerChunks; i++) {
      pulled += filler.length;
      yield filler;
    }
  }
}

Widget _app(
  Widget child, {
  AppThemeMode mode = AppThemeMode.dark,
  double width = 360,
}) => MaterialApp(
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: AppTheme.fromMode(mode),
  builder: (context, home) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: true),
    child: home!,
  ),
  home: Scaffold(
    body: Center(
      child: SizedBox(
        width: width,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: child,
        ),
      ),
    ),
  ),
);

const _sampleItem = ChatNewsItemPart(
  headline: 'PP y Vox cierran el Gobierno de coalición.',
  summary: 'Acuerdan un mando político único.',
  number: 1,
  url: 'https://www.rtve.es/noticias/20261204/nota-1.shtml',
);

void main() {
  group('parseLinkPreviewImage', () {
    test('respeta la precedencia og:image:secure_url > og:image > '
        'og:image:url > twitter:image > twitter:image:src', () {
      const fullHead = '''
<html><head>
  <meta name="twitter:image:src" content="https://cdn.example/tw-src.jpg">
  <meta name="twitter:image" content="https://cdn.example/tw.jpg">
  <meta property="og:image:url" content="https://cdn.example/og-url.jpg">
  <meta property="og:image" content="https://cdn.example/og.jpg">
  <meta property="og:image:secure_url" content="https://cdn.example/og-secure.jpg">
</head><body></body></html>
''';
      expect(
        parseLinkPreviewImage(
          Uint8List.fromList(utf8.encode(fullHead)),
          'utf-8',
          _kArticleUri,
        ),
        'https://cdn.example/og-secure.jpg',
      );

      const withoutSecure = '''
<head>
  <meta name="twitter:image:src" content="https://cdn.example/tw-src.jpg">
  <meta name="twitter:image" content="https://cdn.example/tw.jpg">
  <meta property="og:image:url" content="https://cdn.example/og-url.jpg">
  <meta property="og:image" content="https://cdn.example/og.jpg">
</head>
''';
      expect(
        parseLinkPreviewImage(
          Uint8List.fromList(utf8.encode(withoutSecure)),
          'utf-8',
          _kArticleUri,
        ),
        'https://cdn.example/og.jpg',
      );

      const onlyOgUrlAndTwitter = '''
<head>
  <meta name="twitter:image" content="https://cdn.example/tw.jpg">
  <meta property="og:image:url" content="https://cdn.example/og-url.jpg">
</head>
''';
      expect(
        parseLinkPreviewImage(
          Uint8List.fromList(utf8.encode(onlyOgUrlAndTwitter)),
          'utf-8',
          _kArticleUri,
        ),
        'https://cdn.example/og-url.jpg',
      );

      const onlyTwitter = '''
<head>
  <meta name="twitter:image:src" content="https://cdn.example/tw-src.jpg">
  <meta name="twitter:image" content="https://cdn.example/tw.jpg">
</head>
''';
      expect(
        parseLinkPreviewImage(
          Uint8List.fromList(utf8.encode(onlyTwitter)),
          'utf-8',
          _kArticleUri,
        ),
        'https://cdn.example/tw.jpg',
      );

      const onlyTwitterSrc = '''
<head>
  <meta name="twitter:image:src" content="https://cdn.example/tw-src.jpg">
</head>
''';
      expect(
        parseLinkPreviewImage(
          Uint8List.fromList(utf8.encode(onlyTwitterSrc)),
          'utf-8',
          _kArticleUri,
        ),
        'https://cdn.example/tw-src.jpg',
      );
    });

    test('resuelve URLs relativas y protocol-relative contra finalUrl', () {
      const rootRelative =
          '<head><meta property="og:image" content="/media/portada.jpg"></head>';
      expect(
        parseLinkPreviewImage(
          Uint8List.fromList(utf8.encode(rootRelative)),
          'utf-8',
          _kArticleUri,
        ),
        'https://noticias.example/media/portada.jpg',
      );

      const pathRelative =
          '<head><meta property="og:image" content="fotos/hero.webp"></head>';
      expect(
        parseLinkPreviewImage(
          Uint8List.fromList(utf8.encode(pathRelative)),
          'utf-8',
          _kArticleUri,
        ),
        'https://noticias.example/espana/fotos/hero.webp',
      );

      const protocolRelative =
          '<head><meta property="og:image" content="//img.noticias.example/a.jpg"></head>';
      expect(
        parseLinkPreviewImage(
          Uint8List.fromList(utf8.encode(protocolRelative)),
          'utf-8',
          _kArticleUri,
        ),
        'https://img.noticias.example/a.jpg',
      );
    });

    test('soporta atributos invertidos, comillas simples y entidades &amp;', () {
      const invertedSingleQuotesAndEntities = '''
<html><HEAD>
  <META content='https://img.example/foto.jpg?w=800&amp;q=80&#38;fmt=webp' property='og:image' />
</HEAD><body>
  <meta property="og:image:secure_url" content="https://ignored.example/body.jpg">
</body></html>
''';
      expect(
        parseLinkPreviewImage(
          Uint8List.fromList(utf8.encode(invertedSingleQuotesAndEntities)),
          'utf-8',
          _kArticleUri,
        ),
        'https://img.example/foto.jpg?w=800&q=80&fmt=webp',
      );

      const invertedTwitter =
          "<head><meta content='/tw/foto.png?a=1&amp;b=2' name='twitter:image'></head>";
      expect(
        parseLinkPreviewImage(
          Uint8List.fromList(utf8.encode(invertedTwitter)),
          null,
          _kArticleUri,
        ),
        'https://noticias.example/tw/foto.png?a=1&b=2',
      );
    });

    test('decodifica charset declarado y descarta esquemas no http(s)', () {
      final latinHead = Uint8List.fromList(
        latin1.encode(
          '<head><meta property="og:image" content="/imágenes/niño.jpg"></head>',
        ),
      );
      expect(
        parseLinkPreviewImage(latinHead, 'iso-8859-1', _kArticleUri),
        'https://noticias.example/im%C3%A1genes/ni%C3%B1o.jpg',
      );

      const unsafeThenSafe = '''
<head>
  <meta property="og:image:secure_url" content="javascript:alert(1)">
  <meta property="og:image" content="data:image/png;base64,AAAA">
  <meta name="twitter:image" content="https://cdn.example/safe.jpg">
</head>
''';
      expect(
        parseLinkPreviewImage(
          Uint8List.fromList(utf8.encode(unsafeThenSafe)),
          'utf-8',
          _kArticleUri,
        ),
        'https://cdn.example/safe.jpg',
      );
    });

    test('ignora comentarios HTML, metas en <body> y devuelve null si no hay', () {
      const commentedAndBody = '''
<html><head>
  <!-- <meta property="og:image" content="https://cdn.example/commented.jpg"> -->
  <title>Solo titular</title>
</head><body>
  <meta property="og:image" content="https://cdn.example/in-body.jpg">
</body></html>
''';
      expect(
        parseLinkPreviewImage(
          Uint8List.fromList(utf8.encode(commentedAndBody)),
          'utf-8',
          _kArticleUri,
        ),
        isNull,
      );
      expect(
        parseLinkPreviewImage(Uint8List(0), 'utf-8', _kArticleUri),
        isNull,
      );
    });
  });

  group('isPrivateNetworkHost y seguridad de URLs', () {
    test('rechaza hosts privados, loopback, link-local y esquemas inválidos', () {
      const blockedHosts = [
        '',
        'localhost',
        'sub.localhost',
        '127.0.0.1',
        '127.42.0.1',
        '127.1',
        '2130706433',
        '0x7f.0.0.1',
        '0177.0.0.1',
        '0.0.0.0',
        '10.0.0.1',
        '172.16.0.1',
        '172.31.255.254',
        '192.168.1.1',
        '169.254.169.254',
        '100.64.0.1',
        '224.0.0.1',
        '::1',
        '[::1]',
        '::ffff:127.0.0.1',
        '::ffff:192.168.0.5',
        'fe80::1',
        'fc00::1',
        'fd12:3456::1',
        'printer.local',
        'db.internal',
        'box.ts.net',
        'intranet',
      ];
      for (final host in blockedHosts) {
        expect(
          isPrivateNetworkHost(host),
          isTrue,
          reason: 'debe rechazar host privado: $host',
        );
      }

      const allowedHosts = [
        'rtve.es',
        'www.elpais.com',
        'noticias.example',
        '1.1.1.1',
        '8.8.8.8',
        '172.32.0.1',
        '2606:4700:4700::1111',
      ];
      for (final host in allowedHosts) {
        expect(
          isPrivateNetworkHost(host),
          isFalse,
          reason: 'debe permitir host público: $host',
        );
      }

      expect(
        isAllowedLinkPreviewUri(Uri.parse('file:///etc/passwd')),
        isFalse,
      );
      expect(
        isAllowedLinkPreviewUri(Uri.parse('ftp://noticias.example/a')),
        isFalse,
      );
      expect(
        isAllowedLinkPreviewUri(
          Uri.parse('https://user:pass@noticias.example/a'),
        ),
        isFalse,
      );
      expect(
        isAllowedLinkPreviewUri(Uri.parse('https://noticias.example/a')),
        isTrue,
      );
    });
  });

  group('fetchLinkPreview y fetchLinkPreviewImage', () {
    final parsePaths = <bool>[];

    setUp(() {
      parsePaths.clear();
      debugLinkPreviewParseObserver = parsePaths.add;
      PrivateRenderCaches.clearAll();
    });

    tearDown(() {
      debugLinkPreviewParseObserver = null;
      PrivateRenderCaches.clearAll();
    });

    test('expone los límites oficiales: 512 KB HTML, 2 MB imagen, 8 s timeout', () {
      expect(kLinkPreviewHtmlMaxBytes, 524288);
      expect(kLinkPreviewImageMaxBytes, 2097152);
      expect(kLinkPreviewTimeout, const Duration(seconds: 8));
    });

    test('corta lectura al </head>, parsea fuera del isolate, sin cookies y '
        'sigue redirect seguro resolviendo og:image contra finalUrl', () async {
      final seenRequests = <http.BaseRequest>[];
      final headPart1 = utf8.encode(
        '<html><head><title>Noticia</title>'
        '<meta property="og:image" content="/img/portada.jpg"></he',
      );
      final page = _StreamingPage(
        [...headPart1, ...utf8.encode('ad><body>cuerpo')],
        chunk: headPart1.length,
      );

      final client = MockClient.streaming((request, _) async {
        seenRequests.add(request);
        if (request.url.host == 'short.example') {
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {
              'location': 'https://www.medio.example/articulo/123',
            },
          );
        }
        return http.StreamedResponse(
          page.bytes(),
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      });

      final result = await http.runWithClient(
        () => fetchLinkPreview(Uri.parse('https://short.example/go')),
        () => client,
      );

      expect(result, isNotNull);
      expect(result!.title, 'Noticia');
      expect(result.imageUrl, 'https://www.medio.example/img/portada.jpg');
      expect(parsePaths, [true]);
      expect(page.pulled, lessThanOrEqualTo(3 * page.chunk));
      expect(seenRequests, hasLength(2));
      for (final req in seenRequests) {
        expect(req.followRedirects, isFalse);
        expect(req.headers['Accept'], 'text/html,application/xhtml+xml');
        expect(req.headers.containsKey('Cookie'), isFalse);
        expect(req.headers.containsKey('Authorization'), isFalse);
      }
    });

    test('exige content-type html/xhtml y corta al tope de 512 KB', () async {
      final nonHtmlClient = MockClient.streaming(
        (_, _) async => http.StreamedResponse(
          Stream.value(utf8.encode('{"ok":true}')),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );
      expect(
        await http.runWithClient(
          () => fetchLinkPreview(Uri.parse('https://api.example/news')),
          () => nonHtmlClient,
        ),
        isNull,
      );

      final hugePage = _StreamingPage(
        utf8.encode('<html><head><title>Sin cierre</title>'),
        chunk: 16384,
        fillerChunks: 64, // 1 MB total
      );
      final hugeClient = MockClient.streaming(
        (_, _) async => http.StreamedResponse(
          hugePage.bytes(),
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      );
      final hugeResult = await http.runWithClient(
        () => fetchLinkPreview(Uri.parse('https://big.example/page')),
        () => hugeClient,
      );
      expect(hugeResult?.title, 'Sin cierre');
      expect(
        hugePage.pulled,
        lessThanOrEqualTo(kLinkPreviewHtmlMaxBytes + 2 * hugePage.chunk),
      );
    });

    test('rechaza hosts privados en URL inicial, en redirect y en og:image', () async {
      var requests = 0;
      final client = MockClient.streaming((request, _) async {
        requests++;
        if (request.url.path == '/redirect-private') {
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {'location': 'http://169.254.169.254/latest/meta-data/'},
          );
        }
        return http.StreamedResponse(
          Stream.value(
            utf8.encode(
              '<head><title>Hola</title>'
              '<meta property="og:image" content="http://127.0.0.1/secret.png">'
              '</head>',
            ),
          ),
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      });

      final directPrivate = await http.runWithClient(
        () => fetchLinkPreview(Uri.parse('http://192.168.1.10/admin')),
        () => client,
      );
      expect(directPrivate, isNull);
      expect(requests, 0);

      final redirectedPrivate = await http.runWithClient(
        () => fetchLinkPreview(
          Uri.parse('https://public.example/redirect-private'),
        ),
        () => client,
      );
      expect(redirectedPrivate, isNull);
      expect(requests, 1);

      final privateOgImage = await http.runWithClient(
        () => fetchLinkPreview(Uri.parse('https://public.example/article')),
        () => client,
      );
      expect(privateOgImage, isNotNull);
      expect(privateOgImage!.title, 'Hola');
      expect(privateOgImage.imageUrl, isNull);
    });

    test('fetchLinkPreviewImage acepta imagen válida <= 2 MB y rechaza > 2 MB '
        'o content-type no imagen', () async {
      final seenHeaders = <Map<String, String>>[];
      final client = MockClient.streaming((request, _) async {
        seenHeaders.add(Map<String, String>.from(request.headers));
        switch (request.url.path) {
          case '/ok.png':
            return http.StreamedResponse(
              Stream.value(_kTinyPng),
              200,
              headers: {'content-type': 'image/png'},
            );
          case '/too-big.png':
            return http.StreamedResponse(
              Stream.fromIterable([
                _kTinyPng,
                Uint8List(kLinkPreviewImageMaxBytes),
              ]),
              200,
              headers: {'content-type': 'image/png'},
            );
          case '/svg.svg':
            return http.StreamedResponse(
              Stream.value(utf8.encode('<svg></svg>')),
              200,
              headers: {'content-type': 'image/svg+xml'},
            );
          default:
            return http.StreamedResponse(
              Stream.value(utf8.encode('<html>not an image</html>')),
              200,
              headers: {'content-type': 'text/html'},
            );
        }
      });

      final ok = await http.runWithClient(
        () => fetchLinkPreviewImage(Uri.parse('https://cdn.example/ok.png')),
        () => client,
      );
      expect(ok, _kTinyPng);
      expect(seenHeaders.first['Accept'], 'image/*');
      expect(seenHeaders.first.containsKey('Cookie'), isFalse);

      final tooBig = await http.runWithClient(
        () =>
            fetchLinkPreviewImage(Uri.parse('https://cdn.example/too-big.png')),
        () => client,
      );
      expect(tooBig, isNull);

      final svg = await http.runWithClient(
        () => fetchLinkPreviewImage(Uri.parse('https://cdn.example/svg.svg')),
        () => client,
      );
      expect(svg, isNull);

      final html = await http.runWithClient(
        () => fetchLinkPreviewImage(Uri.parse('https://cdn.example/html')),
        () => client,
      );
      expect(html, isNull);
    });

    test('loadCachedLinkPreviewImage deduplica y se limpia con '
        'PrivateRenderCaches.clearAll', () async {
      // R150: la caché solo guarda fotos; un 1x1 ya no lo es.
      final photo = syntheticPng(1200, 630);
      var hits = 0;
      final client = MockClient.streaming((request, _) async {
        hits++;
        return http.StreamedResponse(
          Stream.value(photo),
          200,
          headers: {'content-type': 'image/png'},
        );
      });

      final results = await http.runWithClient(
        () => Future.wait([
          loadCachedLinkPreviewImage('https://cdn.example/shared.png'),
          loadCachedLinkPreviewImage('https://cdn.example/shared.png'),
        ]),
        () => client,
      );
      expect(hits, 1);
      expect(results, [photo, photo]);
      expect(
        lookupCachedLinkPreviewImage('https://cdn.example/shared.png'),
        photo,
      );

      PrivateRenderCaches.clearAll();
      expect(
        lookupCachedLinkPreviewImage('https://cdn.example/shared.png'),
        isNull,
      );
    });

    test('timeout acotado devuelve null sin lanzar excepción', () async {
      final slowClient = MockClient.streaming((request, _) async {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        return http.StreamedResponse(
          Stream.value(utf8.encode('<head><title>Lento</title></head>')),
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      });

      final result = await http.runWithClient(
        () => fetchLinkPreview(
          Uri.parse('https://slow.example/news'),
          timeout: const Duration(milliseconds: 30),
        ),
        () => slowClient,
      );
      expect(result, isNull);
    });
  });

  group('ChatNewsCard con imagen', () {
    testWidgets(
      'compacta mientras descarga; la imagen aparece una vez, sin saltos al '
      'decodificar (<= 160 dp, radio de tarjeta, cacheWidth) en tema oscuro y '
      'claro',
      (tester) async {
        for (final mode in [AppThemeMode.dark, AppThemeMode.light]) {
          final bytesCompleter = Completer<Uint8List?>();
          final taps = <String>[];
          final resolver = ChatNewsPreviewResolver(
            cachedImageUrl: (_) => 'https://cdn.rtve.es/foto.png',
            loadImageUrl: (_) async => 'https://cdn.rtve.es/foto.png',
            cachedImageBytes: (_) => null,
            loadImageBytes: (_) => bytesCompleter.future,
          );

          await tester.pumpWidget(
            _app(
              ChatNewsCard(
                item: _sampleItem,
                onOpen: taps.add,
                previewResolver: resolver,
              ),
              mode: mode,
            ),
          );

          final imageBoxFinder = find.byKey(
            const ValueKey('chat-news-card-image'),
          );
          // R150: hasta que el cargador da por buenos los bytes (foto, no
          // logo) la tarjeta es la compacta: ningún hueco que luego colapse.
          expect(imageBoxFinder, findsNothing);
          expect(
            find.byKey(const ValueKey('chat-news-card-image-placeholder')),
            findsNothing,
          );

          bytesCompleter.complete(_kTinyPng);
          await tester.pump();
          await tester.pump();

          expect(imageBoxFinder, findsOneWidget);
          final sizeOnArrival = tester.getSize(imageBoxFinder);
          expect(sizeOnArrival.height, greaterThan(0));
          expect(sizeOnArrival.height, lessThanOrEqualTo(160));
          final cardWidth = tester
              .getSize(find.byKey(const ValueKey('chat-news-card')))
              .width;
          expect(sizeOnArrival.width, closeTo(cardWidth, 2));

          // Decodificar no cambia la altura (placeholder -> imagen sin salto).
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump();
          final sizeAfterDecode = tester.getSize(imageBoxFinder);
          expect(sizeAfterDecode, sizeOnArrival);

          final imageWidget = tester.widget<Image>(
            find.descendant(of: imageBoxFinder, matching: find.byType(Image)),
          );
          expect(imageWidget.fit, BoxFit.cover);
          expect(imageWidget.image, isA<ResizeImage>());
          final resized = imageWidget.image as ResizeImage;
          expect(resized.width, isNotNull);
          expect(resized.width!, greaterThan(0));

          final clip = tester.widget<ClipRRect>(
            find.ancestor(
              of: imageBoxFinder,
              matching: find.byType(ClipRRect),
            ).first,
          );
          expect(
            clip.borderRadius,
            const BorderRadius.vertical(
              top: Radius.circular(HermesRadius.control),
            ),
          );

          await tester.tap(imageBoxFinder);
          expect(taps, [_sampleItem.url]);
        }
      },
    );

    testWidgets(
      'si falla o no hay imagen cae exactamente a la tarjeta actual (icono + dominio)',
      (tester) async {
        final resolver = ChatNewsPreviewResolver(
          cachedImageUrl: (_) => 'https://cdn.rtve.es/rota.png',
          loadImageUrl: (_) async => 'https://cdn.rtve.es/rota.png',
          cachedImageBytes: (_) => null,
          loadImageBytes: (_) async => null,
        );

        await tester.pumpWidget(
          _app(ChatNewsCard(item: _sampleItem, previewResolver: resolver)),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        await tester.pump();

        expect(
          find.byKey(const ValueKey('chat-news-card-image')),
          findsNothing,
        );
        expect(find.text('rtve.es'), findsOneWidget);
        expect(find.text(_sampleItem.headline), findsOneWidget);
      },
    );

    testWidgets(
      'dos tarjetas con la misma URL disparan una sola petición a través del resolver',
      (tester) async {
        var htmlCalls = 0;
        final inFlight = <String, Future<String?>>{};
        final cache = <String, String?>{};
        Future<String?> dedupedLoad(String url) =>
            inFlight[url] ??= Future<String?>.microtask(() {
              htmlCalls++;
              return cache[url] = 'https://cdn.rtve.es/foto.png';
            });

        final resolver = ChatNewsPreviewResolver(
          cachedImageUrl: (url) => cache[url],
          loadImageUrl: dedupedLoad,
          cachedImageBytes: (_) => _kTinyPng,
          loadImageBytes: (_) async => _kTinyPng,
        );

        await tester.pumpWidget(
          _app(
            Column(
              children: [
                ChatNewsCard(item: _sampleItem, previewResolver: resolver),
                ChatNewsCard(item: _sampleItem, previewResolver: resolver),
              ],
            ),
          ),
        );
        await tester.pump();
        await tester.pump();

        expect(htmlCalls, 1);
        expect(
          find.byKey(const ValueKey('chat-news-card-image')),
          findsNWidgets(2),
        );
      },
    );

    testWidgets(
      'imagen corrupta al decodificar colapsa limpiamente al fallback y '
      'imageUrl privada es rechazada',
      (tester) async {
        final resolver = ChatNewsPreviewResolver(
          cachedImageUrl: (_) => 'https://cdn.rtve.es/corrupt.png',
          loadImageUrl: (_) async => 'https://cdn.rtve.es/corrupt.png',
          cachedImageBytes: (_) => _kCorruptPng,
          loadImageBytes: (_) async => _kCorruptPng,
        );

        await tester.pumpWidget(
          _app(ChatNewsCard(item: _sampleItem, previewResolver: resolver)),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        await tester.pump();

        expect(
          find.byKey(const ValueKey('chat-news-card-image')),
          findsNothing,
        );
        expect(find.text('rtve.es'), findsOneWidget);

        // Una imageUrl hacia red privada nunca se pinta.
        await tester.pumpWidget(
          _app(
            const ChatNewsCard(
              item: _sampleItem,
              imageUrl: 'http://127.0.0.1/internal.png',
            ),
          ),
        );
        expect(
          find.byKey(const ValueKey('chat-news-card-image')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'imageUrl directa pública usa Image.network con cacheWidth acotado',
      (tester) async {
        await tester.pumpWidget(
          _app(
            const ChatNewsCard(
              item: _sampleItem,
              imageUrl: 'https://cdn.rtve.es/portada.jpg',
            ),
          ),
        );

        final imageBox = find.byKey(const ValueKey('chat-news-card-image'));
        expect(imageBox, findsOneWidget);
        final imageWidget = tester.widget<Image>(
          find.descendant(of: imageBox, matching: find.byType(Image)),
        );
        expect(imageWidget.image, isA<ResizeImage>());
        final resized = imageWidget.image as ResizeImage;
        expect(resized.width, isNotNull);
        expect(resized.imageProvider, isA<NetworkImage>());
      },
    );
  });
}
