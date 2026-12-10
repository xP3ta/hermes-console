// L6·2 (E6 «placeholder de dimensión reservada»): una imagen generada cuyo
// tamaño ya se conoce reserva su proporción desde el primer fotograma del
// esqueleto. La lista perezosa desmonta las filas lejanas; al volver, la
// tarjeta arranca otra vez en «descargando» y el esqueleto salía 16:9 para
// luego saltar al tamaño real.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/media_dimensions.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/generated_image_card.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

/// PNG signature and IHDR of a [width] × [height] picture: enough for the
/// header probe (the bytes are never decoded as a picture here).
Uint8List _pngHeader(int width, int height) {
  final ihdr = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8)
    ..setUint8(9, 2);
  return Uint8List.fromList([
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // signature
    0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52, // IHDR length + type
    ...ihdr.buffer.asUint8List(),
    0, 0, 0, 0, // CRC (not checked by the probe)
  ]);
}

Widget _host(Widget child) => MaterialApp(
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: AppTheme.hermesRedDark,
  home: MediaQuery(
    data: const MediaQueryData(size: Size(390, 844), disableAnimations: true),
    child: Scaffold(body: SingleChildScrollView(child: child)),
  ),
);

void main() {
  late Directory directory;
  setUp(() {
    directory = Directory.systemTemp.createTempSync('l6-image-box-');
    MediaDimensionsCache.clearForTesting();
  });
  tearDown(() => directory.deleteSync(recursive: true));

  testWidgets('a generated image seen before keeps its own box while it is '
      'fetched again', (tester) async {
    final file = File('${directory.path}/retrato.png')
      ..writeAsBytesSync(_pngHeader(600, 900));
    const key = 'scope\u0000/home/demo/.hermes/cache/images/retrato.png';

    // First mount: the picture arrives and its size is learnt.
    await tester.pumpWidget(
      _host(
        GeneratedImageCard(
          key: const ValueKey('first'),
          status: GeneratedImageStatus.ready,
          file: file,
          dimensionsKey: key,
        ),
      ),
    );
    await tester.pump();
    final readyBox = tester.getSize(
      find.byKey(const ValueKey('generated-image-thumbnail')),
    );

    // The lazy list dropped the row; it comes back fetching again.
    await tester.pumpWidget(
      _host(
        const GeneratedImageCard(
          key: ValueKey('again'),
          status: GeneratedImageStatus.downloading,
          dimensionsKey: key,
        ),
      ),
    );
    await tester.pump();

    final box = tester.getSize(
      find.byKey(const ValueKey('generated-image-skeleton')),
    );
    // ignore: avoid_print
    print(
      'L6 E6 esqueleto: ${box.width} × ${box.height} · '
      'imagen lista: ${readyBox.width} × ${readyBox.height}',
    );
    // The skeleton holds the ready picture's own box (232 × 232 for a
    // 600 × 900 picture: the thumbnail is capped at 232 dp), not the 16:9
    // one (232 × 130.5) that jumped when the bytes came back.
    expect(box, readyBox);
    expect(box, generatedImageBoxSize(const Size(600, 900), maxWidth: 390));
    expect(box.height, isNot(closeTo(box.width * 9 / 16, 1)));
  });
}
