// R150: decisión pura "¿foto o logo?" para la imagen de la tarjeta de noticia.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/link_preview_fetch.dart';

import 'support/synthetic_images.dart';

// URLs reales de la QA 14070 (Pixel/Fold).
final Uri _antena3Icon = Uri.parse(
  'https://www.antena3.com/public/img/antena3noticias/favicon/'
  'apple-touch-icon-180x180.png',
);
final Uri _elpaisResizer300 = Uri.parse(
  'https://imagenes.elpais.com/resizer/v2/'
  'kq1T7nE5tYbCzX9wQd0aHn4LmP8=/300x300/'
  'cloudfront-eu-central-1.images.arcpublishing.com/prisa/'
  'XJ3YQ5Z2LBGM5N7Q4ZQ.png',
);
final Uri _lavanguardiaPhoto = Uri.parse(
  'https://www.lavanguardia.com/files/og_thumbnail/uploads/2026/12/06/'
  '6b155bf1bfb26.jpeg',
);
final Uri _elmundoPhoto = Uri.parse(
  'https://e00-elmundo.uecdn.es/assets/multimedia/imagenes/2026/12/06/'
  '17965702216494.jpg',
);

Uri _u(String path) => Uri.parse('https://cdn.example$path');

void main() {
  group('looksLikePhoto con las URLs medidas', () {
    test('apple-touch-icon 180x180 de Antena 3 no es foto', () {
      expect(looksLikePhotoUrl(_antena3Icon), isFalse);
      // Ni aunque los bytes fueran grandes: la URL ya lo delata.
      expect(
        looksLikePhoto(_antena3Icon, bytes: syntheticPng(1200, 630)),
        isFalse,
      );
    });

    test('resizer 300x300 de El País no es foto (sin descargar)', () {
      expect(looksLikePhotoUrl(_elpaisResizer300), isFalse);
    });

    test('og_thumbnail 1200x630 de La Vanguardia es foto', () {
      expect(looksLikePhotoUrl(_lavanguardiaPhoto), isTrue);
      expect(
        looksLikePhoto(
          _lavanguardiaPhoto,
          bytes: syntheticJpegHeader(1200, 630),
        ),
        isTrue,
      );
    });

    test('jpg 1200x675 de El Mundo es foto', () {
      expect(looksLikePhotoUrl(_elmundoPhoto), isTrue);
      expect(
        looksLikePhoto(_elmundoPhoto, bytes: syntheticJpegHeader(1200, 675)),
        isTrue,
      );
    });

    test('URL limpia con bytes de icono (180x180, 300x300) no es foto', () {
      expect(
        looksLikePhoto(_elmundoPhoto, bytes: syntheticPng(180, 180)),
        isFalse,
      );
      expect(
        looksLikePhoto(_elmundoPhoto, bytes: syntheticPng(300, 300)),
        isFalse,
      );
    });

    test('bytes ilegibles: no se arriesga a pintarlos', () {
      expect(
        looksLikePhoto(_elmundoPhoto, bytes: Uint8List.fromList([1, 2, 3])),
        isFalse,
      );
    });
  });

  group('(a) palabras de logo en la ruta, por tokens', () {
    test('rechaza nombres de icono, logo, sprite o marca', () {
      for (final path in [
        '/favicon.png',
        '/img/favicon-32x32.png',
        '/apple-touch-icon.png',
        '/icons/share.png',
        '/img/logo.png',
        '/static/elpais_logo.png',
        '/assets/site-logo@2x.png',
        '/img/siteLogo.png',
        '/img/LOGO-Blanco.JPG',
        '/logos/3noticias.png',
        '/img/logotipo-antena3.jpg',
        '/sprites/news.png',
        '/Brand/header.png',
        '/brands/elpais/og.png',
        '/img/icon192.png',
      ]) {
        expect(looksLikePhotoUrl(_u(path)), isFalse, reason: path);
      }
    });

    test('no confunde palabras que solo contienen esas letras', () {
      for (final path in [
        '/2026/12/06/silicon-valley-despidos.jpg',
        '/fotos/el-psicologo-que-atendio.jpg',
        '/uploads/brandemburgo-puerta.jpg',
        '/iconico-retrato-de-la-reina.jpg',
        '/sprinter-gana-la-etapa.jpg',
        '/logopeda-infantil.jpg',
      ]) {
        expect(looksLikePhotoUrl(_u(path)), isTrue, reason: path);
      }
    });

    test('las palabras de logo solo cuentan en la ruta, no en el host ni '
        'en la consulta', () {
      expect(
        looksLikePhotoUrl(Uri.parse('https://logos.example/2026/foto.jpg')),
        isTrue,
      );
      expect(looksLikePhotoUrl(_u('/2026/foto.jpg?ref=logo')), isTrue);
    });
  });

  group('(c) tamaño explícito pequeño en la URL', () {
    test('rechaza tamaños de icono o miniatura', () {
      for (final path in [
        '/resizer/abc=/300x300/foo.png',
        '/img/apple-touch-icon-180x180.png',
        '/wp-content/uploads/2026/12/foto-150x150.jpg',
        '/wp-content/uploads/2026/12/foto-300x169.jpg',
        '/img/escudo_64.png',
        '/img/marca_180.png',
        '/thumbor/0x150/foto.jpg',
        '/resizer/abc=/1200x300/foto.jpg', // tira 4:1
      ]) {
        expect(looksLikePhotoUrl(_u(path)), isFalse, reason: path);
      }
    });

    test('rechaza width/height pequeños en la consulta', () {
      expect(looksLikePhotoUrl(_u('/foto.jpg?width=300&height=300')), isFalse);
      expect(looksLikePhotoUrl(_u('/foto.jpg?w=200')), isFalse);
      expect(looksLikePhotoUrl(_u('/foto.jpg?width=1200&height=675')), isTrue);
    });

    test('acepta tamaños de foto, recortes thumbor y números que no son '
        'tamaños', () {
      for (final path in [
        '/resizer/abc=/1200x675/foto.jpg',
        '/wp-content/uploads/2026/12/foto-1200x630.jpg',
        '/resizer/abc=/0x0:1200x675/1200x0/filters:focal(150x80:160x90)/a.jpg',
        '/2026/12/06/nota-123.jpg',
        '/2026/12/06/nota_123.jpg',
        '/2026/12/06/foto_2026.jpg',
        '/2026/12/06/ley-de-1964.jpg',
        '/assets/foto@2x.jpg',
      ]) {
        expect(looksLikePhotoUrl(_u(path)), isTrue, reason: path);
      }
    });
  });

  group('(b) dimensiones reales', () {
    test('umbrales: ancho >= 400, alto >= 200, aspecto 1:2.2 .. 2.5:1', () {
      expect(looksLikePhotoSize(1200, 630), isTrue);
      expect(looksLikePhotoSize(1200, 675), isTrue);
      expect(looksLikePhotoSize(400, 200), isTrue); // borde exacto
      expect(looksLikePhotoSize(399, 300), isFalse); // estrecha
      expect(looksLikePhotoSize(400, 199), isFalse); // baja
      expect(looksLikePhotoSize(180, 180), isFalse); // apple-touch-icon
      // 14072 en el Pixel: El País sirve su logo como og:image de 400x400
      // (PNG de 2,4 KB). Una ficha cuadrada pequeña es un logo, no una foto.
      expect(looksLikePhotoSize(400, 400), isFalse);
      expect(looksLikePhotoSize(512, 512), isFalse);
      expect(looksLikePhotoSize(500, 460), isFalse); // casi cuadrada
      expect(looksLikePhotoSize(1080, 1080), isTrue); // foto cuadrada grande
      expect(looksLikePhotoSize(600, 400), isTrue); // 3:2 normal
      expect(looksLikePhotoSize(300, 300), isFalse); // resizer de portada
      expect(looksLikePhotoSize(1000, 400), isTrue); // 2.5:1 exacto
      expect(looksLikePhotoSize(1001, 400), isFalse);
      expect(looksLikePhotoSize(3000, 400), isFalse); // tira 7.5:1
      expect(looksLikePhotoSize(400, 880), isTrue); // 1:2.2 exacto
      expect(looksLikePhotoSize(400, 881), isFalse);
      expect(looksLikePhotoSize(1080, 1920), isTrue); // vertical 9:16
      expect(looksLikePhotoSize(1080, 1080), isTrue); // cuadrada grande
    });

    test('readImageSize lee la cabecera de PNG, JPEG, GIF y WebP', () {
      expect(readImageSize(syntheticPng(1200, 630)), (
        width: 1200,
        height: 630,
      ));
      expect(readImageSize(syntheticJpegHeader(1200, 675)), (
        width: 1200,
        height: 675,
      ));
      expect(readImageSize(syntheticJpegHeader(1600, 900, sof: 0xc2)), (
        width: 1600,
        height: 900,
      ), reason: 'JPEG progresivo');
      expect(readImageSize(syntheticJpegHeader(800, 450, app1Bytes: 60000)), (
        width: 800,
        height: 450,
      ), reason: 'EXIF grande antes del SOF');
      expect(readImageSize(syntheticGifHeader(640, 360)), (
        width: 640,
        height: 360,
      ));
      expect(readImageSize(syntheticWebpVp8Header(1200, 630)), (
        width: 1200,
        height: 630,
      ));
      expect(readImageSize(syntheticWebpVp8lHeader(1024, 576)), (
        width: 1024,
        height: 576,
      ));
      expect(readImageSize(syntheticWebpVp8xHeader(2048, 1152)), (
        width: 2048,
        height: 1152,
      ));
    });

    test('readImageSize devuelve null con cabeceras rotas', () {
      expect(readImageSize(Uint8List(0)), isNull);
      expect(readImageSize(syntheticPng(1200, 630).sublist(0, 20)), isNull);
      expect(
        readImageSize(Uint8List.fromList([0xff, 0xd8, 0xff, 0xd9])),
        isNull,
        reason: 'JPEG sin SOF',
      );
      final truncatedJpeg = syntheticJpegHeader(1200, 675);
      expect(readImageSize(truncatedJpeg.sublist(0, 200)), isNull);
      expect(readImageSize(Uint8List.fromList('hola mundo'.codeUnits)), isNull);
    });
  });
}
