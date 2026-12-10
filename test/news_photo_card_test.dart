// R150: la tarjeta de noticia no debe pintar el logo del medio como foto.
//
// Casos medidos por el propietario (Pixel/Fold, QA 14070): el buscador devuelve
// portadas cuya og:image es un icono (Antena 3: apple-touch-icon 180x180;
// El País: resizer 300x300). Este fichero solo usa APIs que ya existían antes
// del arreglo, para que el rojo contra la base sea de comportamiento.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/link_preview_fetch.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/utils/byte_bounded_lru_cache.dart';
import 'package:hermes_android/core/widgets/chat/chat_news_card.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/synthetic_images.dart';

// URLs reales de la QA 14070.
const _antena3Icon =
    'https://www.antena3.com/public/img/antena3noticias/favicon/'
    'apple-touch-icon-180x180.png';
const _elpaisResizer300 =
    'https://imagenes.elpais.com/resizer/v2/'
    'kq1T7nE5tYbCzX9wQd0aHn4LmP8=/300x300/'
    'cloudfront-eu-central-1.images.arcpublishing.com/prisa/'
    'XJ3YQ5Z2LBGM5N7Q4ZQ.png';
const _lavanguardiaPhoto =
    'https://www.lavanguardia.com/files/og_thumbnail/uploads/2026/12/06/'
    '6b155bf1bfb26.jpeg';
const _elmundoPhoto =
    'https://e00-elmundo.uecdn.es/assets/multimedia/imagenes/2026/12/06/'
    '17965702216494.jpg';

final Uri _portada = Uri.parse('https://www.antena3.com/noticias/');

const _item = ChatNewsItemPart(
  headline: 'El Gobierno aprueba el decreto de vivienda.',
  summary: 'Entra en vigor mañana.',
  number: 1,
  url: 'https://www.antena3.com/noticias/',
);

Widget _app(Widget child) => MaterialApp(
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: AppTheme.fromMode(AppThemeMode.dark),
  builder: (context, home) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: true),
    child: home!,
  ),
  home: Scaffold(
    body: Align(
      alignment: Alignment.topCenter,
      child: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: child,
        ),
      ),
    ),
  ),
);

final Finder _card = find.byKey(const ValueKey('chat-news-card'));
final Finder _hero = find.byKey(const ValueKey('chat-news-card-image'));
final Finder _placeholder = find.byKey(
  const ValueKey('chat-news-card-image-placeholder'),
);
final Finder _markTile = find.byWidgetPredicate(
  (w) =>
      w is SizedBox &&
      w.width == ChatNewsCard.markTile &&
      w.height == ChatNewsCard.markTile,
);

/// Geometry of the card as painted without any image: the reference.
typedef _Layout = ({Size card, Rect domain, Rect headline, Rect mark});

_Layout _layout(WidgetTester tester) => (
  card: tester.getSize(_card),
  domain: tester.getRect(find.text(_item.domain)),
  headline: tester.getRect(find.text(_item.headline)),
  mark: tester.getRect(_markTile),
);

Future<_Layout> _baseline(WidgetTester tester) async {
  await tester.pumpWidget(_app(const ChatNewsCard(item: _item)));
  expect(_hero, findsNothing);
  expect(_markTile, findsOneWidget);
  final layout = _layout(tester);
  await tester.pumpWidget(const SizedBox.shrink());
  return layout;
}

/// Asserts the card is, at this frame, exactly the no-image card.
void _expectCompact(WidgetTester tester, _Layout baseline, String when) {
  expect(_hero, findsNothing, reason: 'hero visible $when');
  expect(_placeholder, findsNothing, reason: 'placeholder visible $when');
  expect(_markTile, findsOneWidget, reason: 'sin marca $when');
  expect(_layout(tester), baseline, reason: 'geometría distinta $when');
}

void main() {
  setUp(PrivateRenderCaches.clearAll);
  tearDown(PrivateRenderCaches.clearAll);

  group('parseLinkPreviewImage descarta logos por URL', () {
    Uint8List head(String body) =>
        Uint8List.fromList(utf8.encode('<html><head>$body</head><body>'));

    test('og:image apple-touch-icon cae a twitter:image con foto', () {
      final url = parseLinkPreviewImage(
        head('''
<meta property="og:image" content="$_antena3Icon">
<meta name="twitter:image" content="$_elmundoPhoto">'''),
        'utf-8',
        _portada,
      );
      expect(url, _elmundoPhoto);
    });

    test('portada cuyo único candidato es un icono no tiene imagen', () {
      expect(
        parseLinkPreviewImage(
          head('<meta property="og:image" content="$_antena3Icon">'),
          'utf-8',
          _portada,
        ),
        isNull,
      );
      expect(
        parseLinkPreviewImage(
          head('<meta property="og:image" content="$_elpaisResizer300">'),
          'utf-8',
          Uri.parse('https://elpais.com/actualidad/'),
        ),
        isNull,
      );
    });

    test('artículos con foto real conservan su og:image', () {
      for (final photo in [_lavanguardiaPhoto, _elmundoPhoto]) {
        expect(
          parseLinkPreviewImage(
            head('<meta property="og:image" content="$photo">'),
            'utf-8',
            _portada,
          ),
          photo,
        );
      }
    });
  });

  group('loadCachedLinkPreviewImage solo cachea fotos', () {
    ({MockClient client, List<String> hits}) serve(Uint8List bytes) {
      final hits = <String>[];
      final client = MockClient.streaming((request, _) async {
        hits.add(request.url.toString());
        return http.StreamedResponse(
          Stream.value(bytes),
          200,
          headers: {'content-type': 'image/png'},
        );
      });
      return (client: client, hits: hits);
    }

    test('URL de icono o con tamaño pequeño: se rechaza sin descargar', () async {
      final server = serve(syntheticPng(1200, 630));
      for (final url in [_antena3Icon, _elpaisResizer300]) {
        final bytes = await http.runWithClient(
          () => loadCachedLinkPreviewImage(url),
          () => server.client,
        );
        expect(bytes, isNull, reason: url);
        expect(lookupCachedLinkPreviewImage(url), isNull, reason: url);
        expect(isFailedLinkPreviewImage(url), isTrue, reason: url);
      }
      expect(server.hits, isEmpty);
    });

    test('imagen descargada cuadrada pequeña (180x180, 300x300) no es foto; '
        'se recuerda como fallida y no se vuelve a pedir', () async {
      for (final side in [180, 300]) {
        final url = 'https://cdn.example/portada/og-$side.png';
        final server = serve(syntheticPng(side, side));
        final results = await http.runWithClient(
          () => Future.wait([
            loadCachedLinkPreviewImage(url),
            loadCachedLinkPreviewImage(url),
          ]),
          () => server.client,
        );
        expect(results, [isNull, isNull], reason: '$side');
        expect(server.hits, hasLength(1), reason: 'dedupe $side');
        expect(lookupCachedLinkPreviewImage(url), isNull);
        expect(isFailedLinkPreviewImage(url), isTrue);

        final again = await http.runWithClient(
          () => loadCachedLinkPreviewImage(url),
          () => server.client,
        );
        expect(again, isNull);
        expect(server.hits, hasLength(1), reason: 'sin segunda petición');
      }
    });

    test('foto 1200x630 de artículo se descarga una vez y se cachea', () async {
      final photo = syntheticPng(1200, 630);
      final server = serve(photo);
      final results = await http.runWithClient(
        () => Future.wait([
          loadCachedLinkPreviewImage(_lavanguardiaPhoto),
          loadCachedLinkPreviewImage(_lavanguardiaPhoto),
        ]),
        () => server.client,
      );
      expect(results, [photo, photo]);
      expect(server.hits, hasLength(1));
      expect(lookupCachedLinkPreviewImage(_lavanguardiaPhoto), photo);
      expect(isFailedLinkPreviewImage(_lavanguardiaPhoto), isFalse);
    });
  });

  group('ChatNewsCard sin foto = tarjeta sin imagen de antes', () {
    testWidgets('icono ya resuelto en caché: nunca hueco ni placeholder, '
        'ni descarga', (tester) async {
      final baseline = await _baseline(tester);
      var byteLoads = 0;
      final resolver = ChatNewsPreviewResolver(
        cachedImageUrl: (_) => _antena3Icon,
        loadImageUrl: (_) async => _antena3Icon,
        cachedImageBytes: (_) => null,
        loadImageBytes: (_) async {
          byteLoads++;
          return syntheticPng(180, 180);
        },
      );
      await tester.pumpWidget(
        _app(ChatNewsCard(item: _item, previewResolver: resolver)),
      );
      _expectCompact(tester, baseline, 'en el primer frame');
      await tester.pump();
      await tester.pump();
      _expectCompact(tester, baseline, 'tras resolver');
      expect(byteLoads, 0);
    });

    testWidgets('icono resuelto de forma asíncrona (resizer 300x300): '
        'la tarjeta no cambia', (tester) async {
      final baseline = await _baseline(tester);
      final urlCompleter = Completer<String?>();
      var byteLoads = 0;
      final resolver = ChatNewsPreviewResolver(
        cachedImageUrl: (_) => null,
        loadImageUrl: (_) => urlCompleter.future,
        cachedImageBytes: (_) => null,
        loadImageBytes: (_) async {
          byteLoads++;
          return null;
        },
      );
      await tester.pumpWidget(
        _app(ChatNewsCard(item: _item, previewResolver: resolver)),
      );
      _expectCompact(tester, baseline, 'mientras carga la página');
      urlCompleter.complete(_elpaisResizer300);
      await tester.pump();
      _expectCompact(tester, baseline, 'al resolver la URL');
      await tester.pump();
      _expectCompact(tester, baseline, 'al final');
      expect(byteLoads, 0);
    });

    testWidgets('URL limpia pero la descarga resulta no ser foto: ningún '
        'placeholder que luego desaparezca', (tester) async {
      final baseline = await _baseline(tester);
      final bytesCompleter = Completer<Uint8List?>();
      final resolver = ChatNewsPreviewResolver(
        cachedImageUrl: (_) => null,
        loadImageUrl: (_) async => 'https://cdn.example/portada/og.png',
        cachedImageBytes: (_) => null,
        loadImageBytes: (_) => bytesCompleter.future,
      );
      await tester.pumpWidget(
        _app(ChatNewsCard(item: _item, previewResolver: resolver)),
      );
      _expectCompact(tester, baseline, 'en el primer frame');
      await tester.pump();
      await tester.pump();
      _expectCompact(tester, baseline, 'mientras descarga la imagen');
      // El cargador real devuelve null cuando las dimensiones no son de foto.
      bytesCompleter.complete(null);
      await tester.pump();
      await tester.pump();
      _expectCompact(tester, baseline, 'tras rechazar la imagen');
    });

    testWidgets('URL limpia ya en caché pero bytes aún descargando (tarjeta '
        'remontada): ningún placeholder si resultan no ser foto', (
      tester,
    ) async {
      final baseline = await _baseline(tester);
      final bytesCompleter = Completer<Uint8List?>();
      var byteLoads = 0;
      final resolver = ChatNewsPreviewResolver(
        cachedImageUrl: (_) => 'https://cdn.example/portada/og.png',
        loadImageUrl: (_) async => 'https://cdn.example/portada/og.png',
        cachedImageBytes: (_) => null,
        loadImageBytes: (_) {
          byteLoads++;
          return bytesCompleter.future;
        },
      );
      await tester.pumpWidget(
        _app(ChatNewsCard(item: _item, previewResolver: resolver)),
      );
      _expectCompact(tester, baseline, 'en el primer frame');
      await tester.pump();
      _expectCompact(tester, baseline, 'mientras descarga la imagen');
      bytesCompleter.complete(null);
      await tester.pump();
      await tester.pump();
      _expectCompact(tester, baseline, 'tras rechazar la imagen');
      expect(byteLoads, 1);
    });

    testWidgets('imageUrl directa limpia con cargador: compacta hasta tener '
        'bytes de foto', (tester) async {
      final baseline = await _baseline(tester);
      final bytesCompleter = Completer<Uint8List?>();
      final resolver = ChatNewsPreviewResolver(
        cachedImageUrl: (_) => null,
        loadImageUrl: (_) async => null,
        cachedImageBytes: (_) => null,
        loadImageBytes: (_) => bytesCompleter.future,
      );
      await tester.pumpWidget(
        _app(
          ChatNewsCard(
            item: _item,
            imageUrl: _elmundoPhoto,
            previewResolver: resolver,
          ),
        ),
      );
      _expectCompact(tester, baseline, 'antes de tener los bytes');
      bytesCompleter.complete(syntheticPng(1200, 675));
      await tester.pump();
      expect(_hero, findsOneWidget);
    });

    testWidgets('imageUrl directa de icono sin resolver: no se pinta', (
      tester,
    ) async {
      final baseline = await _baseline(tester);
      await tester.pumpWidget(
        _app(const ChatNewsCard(item: _item, imageUrl: _antena3Icon)),
      );
      _expectCompact(tester, baseline, 'con imageUrl de icono');
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('foto real: aparece una sola vez, ya con bytes, en cover', (
      tester,
    ) async {
      final baseline = await _baseline(tester);
      final bytesCompleter = Completer<Uint8List?>();
      final resolver = ChatNewsPreviewResolver(
        cachedImageUrl: (_) => null,
        loadImageUrl: (_) async => _elmundoPhoto,
        cachedImageBytes: (_) => null,
        loadImageBytes: (_) => bytesCompleter.future,
      );
      await tester.pumpWidget(
        _app(ChatNewsCard(item: _item, previewResolver: resolver)),
      );
      await tester.pump();
      await tester.pump();
      _expectCompact(tester, baseline, 'antes de tener los bytes');
      bytesCompleter.complete(syntheticPng(1200, 675));
      await tester.pump();
      await tester.pump();
      expect(_hero, findsOneWidget);
      final image = tester.widget<Image>(
        find.descendant(of: _hero, matching: find.byType(Image)),
      );
      expect(image.fit, BoxFit.cover);
      expect(tester.getSize(_hero).height, lessThanOrEqualTo(160));
    });
  });
}
