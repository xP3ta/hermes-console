// Carril M (el propietario, 2026-12-04):
// 1. Barrido de cristal líquido en toda la app (fuera HermesLiquidSurface,
//    FrostedBackdrop en visor/dock, HermesGlassStrip fuera de cabecera y
//    compositor, HermesGlassPanel en cajón, y cero BackdropFilter).
// 2. Visor de imágenes sin mando central − / +, zoom fluido con los dedos
//    (foco en los dedos, arrastre ampliado, rebote al encaje al soltar por
//    debajo de 1×, carrusel pausado mientras está ampliado y reanudado al
//    encajar), sin cambio de fuente de imagen a mitad de pellizco, y acciones
//    semánticas de accesibilidad (Ampliar / Reducir / Restablecer).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/glass_strip.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/models/dock_config.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/dock_style.dart';
import 'package:hermes_android/core/widgets/frosted_backdrop.dart';
import 'package:hermes_android/core/widgets/hermes_app_bar.dart';
import 'package:hermes_android/core/widgets/media_viewer/media_viewer.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

final _png1x1 = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk'
  '+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

/// Minimal valid RGB PNG of [width]×[height] with a subtle grid pattern so
/// the engine performs a real full-size decode.
Uint8List _encodePng(int width, int height) {
  final raw = BytesBuilder(copy: false);
  final row = Uint8List(1 + width * 3);
  for (var y = 0; y < height; y++) {
    row[0] = 0; // filter None
    final stripe = (y ~/ 64).isEven ? 40 : 180;
    for (var x = 0; x < width; x++) {
      final i = 1 + x * 3;
      row[i] = stripe;
      row[i + 1] = ((x ~/ 64).isEven ? 90 : 210);
      row[i + 2] = 140;
    }
    raw.add(row);
  }
  final idat = ZLibCodec(level: 1).encode(raw.takeBytes());

  final crcTable = Uint32List(256);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
    }
    crcTable[n] = c;
  }

  int crc32(List<int> bytes) {
    var c = 0xFFFFFFFF;
    for (final b in bytes) {
      c = crcTable[(c ^ b) & 0xFF] ^ (c >>> 8);
    }
    return c ^ 0xFFFFFFFF;
  }

  void writeChunk(BytesBuilder out, String type, List<int> data) {
    final len = ByteData(4)..setUint32(0, data.length);
    out.add(len.buffer.asUint8List());
    final body = BytesBuilder(copy: false)
      ..add(ascii.encode(type))
      ..add(data);
    final chunkBytes = body.takeBytes();
    out.add(chunkBytes);
    final crc = ByteData(4)..setUint32(0, crc32(chunkBytes));
    out.add(crc.buffer.asUint8List());
  }

  final ihdr = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8) // bit depth
    ..setUint8(9, 2) // RGB
    ..setUint8(10, 0)
    ..setUint8(11, 0)
    ..setUint8(12, 0);

  final out = BytesBuilder(copy: false)
    ..add(const [137, 80, 78, 71, 13, 10, 26, 10]);
  writeChunk(out, 'IHDR', ihdr.buffer.asUint8List());
  writeChunk(out, 'IDAT', idat);
  writeChunk(out, 'IEND', const []);
  return out.takeBytes();
}

void _phone(WidgetTester tester, [Size size = const Size(360, 800)]) {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size;
  addTearDown(tester.view.reset);
}

Widget _viewerApp(
  List<MediaViewerItem> items, {
  Locale locale = const Locale('es'),
  bool reduceMotion = false,
}) => MaterialApp(
  locale: locale,
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: AppTheme.fromId('console'),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
    child: child!,
  ),
  home: MediaViewerScreen(items: items),
);

/// Performs a two-finger pinch gesture around [focal], moving each finger from
/// half-span [startSpan]/2 to [endSpan]/2 across [steps] updates.
/// When [release] is false, returns the two active pointers still down.
Future<(TestGesture, TestGesture)> _pinch(
  WidgetTester tester, {
  required Offset focal,
  required double startSpan,
  required double endSpan,
  int steps = 10,
  bool release = true,
  void Function(int step)? onStep,
}) async {
  final p1 = await tester.startGesture(
    focal - Offset(startSpan / 2, 0),
    pointer: 101,
  );
  final p2 = await tester.startGesture(
    focal + Offset(startSpan / 2, 0),
    pointer: 102,
  );
  await tester.pump();
  for (var i = 1; i <= steps; i++) {
    final t = i / steps;
    final half = (startSpan + (endSpan - startSpan) * t) / 2;
    await p1.moveTo(focal - Offset(half, 0));
    await p2.moveTo(focal + Offset(half, 0));
    await tester.pump(const Duration(milliseconds: 16));
    onStep?.call(i);
  }
  if (release) {
    await p1.up();
    await p2.up();
    await tester.pump();
  }
  return (p1, p2);
}

void main() {
  group('Tarea 1 — barrido de cristal líquido', () {
    test('HermesLiquidSurface ya no existe ni se usa en lib/', () {
      final hits = <String>[];
      for (final entity in Directory('lib').listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final path = entity.path.replaceAll(r'\', '/');
        final lines = entity.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final line = lines[i].trimLeft();
          if (line.startsWith('//')) continue;
          if (line.contains('HermesLiquidSurface')) {
            hits.add('$path:${i + 1}: $line');
          }
        }
      }
      expect(hits, isEmpty);
    });

    test('pantallas barridas no usan FrostedBackdrop, HermesGlassStrip ni '
        'HermesGlassPanel ni smoked_glass', () {
      const cleaned = [
        'lib/core/widgets/media_viewer/media_viewer.dart',
        'lib/core/shell/gesture_dock.dart',
        'lib/core/widgets/dock_style.dart',
        'lib/core/widgets/hermes_drawer.dart',
        'lib/core/widgets/hermes_app_bar.dart',
        'lib/core/console_agents/ui/work/work_screen.dart',
      ];
      final forbidden = RegExp(
        r'\b(HermesLiquidSurface|HermesGlassStrip|HermesGlassPanel|'
        r'FrostedBackdrop|HermesSmokedGlass|BackdropFilter)\b',
      );
      final hits = <String>[];
      for (final path in cleaned) {
        final lines = File(path).readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final line = lines[i].trimLeft();
          if (line.startsWith('//')) continue;
          if (forbidden.hasMatch(line)) {
            hits.add('$path:${i + 1}: $line');
          }
        }
      }
      expect(hits, isEmpty);
    });

    testWidgets('visor, dock y app bar sin FrostedBackdrop ni HermesGlassStrip', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(
        _viewerApp([
          MediaViewerItem(
            kind: MediaViewerKind.image,
            name: 'foto.png',
            mimeType: 'image/png',
            bytes: _png1x1,
          ),
        ]),
      );
      await tester.pumpAndSettle();
      expect(find.byType(FrostedBackdrop), findsNothing);
      expect(find.byType(HermesGlassStrip), findsNothing);
      expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.fromId('console'),
          home: Scaffold(
            appBar: const HermesAppBar(title: Text('Ajustes')),
            bottomNavigationBar: DockBar(
              style: const DockStyle(transparency: .6),
              children: [
                Expanded(
                  child: IconButton(
                    icon: const Icon(HIcons.home_rounded),
                    onPressed: () {},
                  ),
                ),
              ],
            ),
            body: const SizedBox.expand(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(FrostedBackdrop), findsNothing);
      expect(find.byType(HermesGlassStrip), findsNothing);
      expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);
    });
  });

  group('Tarea 2 — visor de imágenes sin −/+ y zoom fluido con los dedos', () {
    late Directory dir;
    late File bigFile;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('carril-m-mv-');
      bigFile = File('${dir.path}/grande.png')
        ..writeAsBytesSync(_encodePng(2400, 1800));
    });

    tearDown(() => dir.deleteSync(recursive: true));

    MediaViewerItem fileItem(String name, File f) => MediaViewerItem(
      kind: MediaViewerKind.image,
      name: name,
      mimeType: 'image/png',
      file: f,
    );

    testWidgets('no hay ningún mando central − / + visible', (tester) async {
      _phone(tester);
      await tester.pumpWidget(_viewerApp([fileItem('a.png', bigFile)]));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('media-viewer-zoom')), findsNothing);
      expect(find.byKey(const ValueKey('media-viewer-zoom-in')), findsNothing);
      expect(find.byKey(const ValueKey('media-viewer-zoom-out')), findsNothing);
      expect(
        find.byKey(const ValueKey('media-viewer-zoom-reset')),
        findsNothing,
      );
      expect(find.byIcon(HIcons.zoom_in_rounded), findsNothing);
      expect(find.byIcon(HIcons.zoom_out_rounded), findsNothing);
    });

    testWidgets('pellizco sigue el foco, arrastra ampliado, desactiva '
        'carrusel y rebota al encaje al soltar por debajo de 1×', (
      tester,
    ) async {
      _phone(tester);
      final second = File('${dir.path}/b.png')..writeAsBytesSync(_png1x1);
      await tester.pumpWidget(
        _viewerApp([fileItem('a.png', bigFile), fileItem('b.png', second)]),
      );
      await tester.pumpAndSettle();

      final pages = find.byKey(const ValueKey('image-gallery-pages'));
      final viewer = find.byType(InteractiveViewer);
      TransformationController controller() =>
          tester.widget<InteractiveViewer>(viewer).transformationController!;
      ScrollPhysics? physics() => tester.widget<PageView>(pages).physics;

      expect(physics(), isA<PageScrollPhysics>());
      expect(controller().value.getMaxScaleOnAxis(), closeTo(1.0, 0.01));

      // 1. Pellizco descentrado: sube por encima de 2× y el punto de escena
      //    bajo los dedos se mantiene bajo el punto focal.
      final stage = tester.getRect(viewer);
      final focal = stage.topLeft + Offset(stage.width * 0.7, stage.height * 0.35);
      final localFocal = focal - stage.topLeft;
      final sceneBefore = controller().toScene(localFocal);

      await _pinch(
        tester,
        focal: focal,
        startSpan: 60,
        endSpan: 260,
        steps: 10,
      );
      await tester.pumpAndSettle();

      final zoomedScale = controller().value.getMaxScaleOnAxis();
      expect(zoomedScale, greaterThan(2.0));
      final sceneAfter = controller().toScene(localFocal);
      expect(
        (sceneAfter - sceneBefore).distance,
        lessThan(18),
        reason: 'el pellizco debe seguir al punto donde están los dedos',
      );
      expect(
        physics(),
        isA<NeverScrollableScrollPhysics>(),
        reason: 'carrusel desactivado mientras está ampliado',
      );

      // 2. Arrastre ampliado: desplaza la imagen sin cambiar de página ni cerrar.
      final txBefore = controller().value.getTranslation().x;
      await tester.drag(viewer, const Offset(60, 40));
      await tester.pumpAndSettle();
      expect(find.byType(MediaViewerScreen), findsOneWidget);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('image-gallery-position')))
            .data,
        '1 de 2',
      );
      expect(
        (controller().value.getTranslation().x - txBefore).abs(),
        greaterThan(10),
        reason: 'arrastre con un dedo mueve la imagen ampliada',
      );

      // 3. Pellizco hacia dentro por debajo del encaje (1×): al soltar,
      //    vuelve sola a encajar (1.0×) y el carrusel vuelve a funcionar.
      await _pinch(
        tester,
        focal: stage.center,
        startSpan: 220,
        endSpan: 40,
        steps: 10,
      );
      await tester.pumpAndSettle();

      expect(
        controller().value.getMaxScaleOnAxis(),
        closeTo(1.0, 0.01),
        reason: 'al soltar por debajo del encaje vuelve sola a 1.0×',
      );
      expect(
        controller().value.getTranslation().length,
        closeTo(0.0, 0.5),
        reason: 'encaje centrado al volver a 1.0×',
      );
      expect(
        physics(),
        isA<PageScrollPhysics>(),
        reason: 'carrusel vuelve a funcionar al encajar',
      );

      // Comprobar que el pase horizontal realmente pasa a la página 2.
      await tester.fling(pages, const Offset(-300, 0), 1500);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('image-gallery-position')))
            .data,
        '2 de 2',
      );
    });

    testWidgets('medida de pellizco: no cambia de fuente en mitad del gesto', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(_viewerApp([fileItem('grande.png', bigFile)]));
      await tester.pumpAndSettle();

      final pages = find.byKey(const ValueKey('image-gallery-pages'));
      final pageImage = find.descendant(
        of: pages,
        matching: find.byType(Image),
      );
      final viewer = find.byType(InteractiveViewer);
      final stage = tester.getRect(viewer);

      final initialProvider = tester.widget<Image>(pageImage).image;
      var swapsDuringPinch = 0;
      var previousProvider = initialProvider;
      final frameUs = <int>[];
      final sw = Stopwatch();

      final (p1, p2) = await _pinch(
        tester,
        focal: stage.center,
        startSpan: 60,
        endSpan: 280,
        steps: 12,
        release: false,
        onStep: (_) {
          sw
            ..reset()
            ..start();
          final current = tester.widget<Image>(pageImage).image;
          sw.stop();
          frameUs.add(sw.elapsedMicroseconds);
          if (current != previousProvider) {
            swapsDuringPinch++;
            previousProvider = current;
          }
        },
      );

      // Medir también cuánto tarda en completarse la imagen nítida tras el gesto.
      final settleSw = Stopwatch()..start();
      await p1.up();
      await p2.up();
      await tester.pump();
      var settleFrames = 0;
      while (tester.widget<Image>(pageImage).image is! FileImage &&
          settleFrames < 40) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 16));
        settleFrames++;
      }
      settleSw.stop();
      final finalProvider = tester.widget<Image>(pageImage).image;

      // ignore: avoid_print
      print(
        'ZOOM-BENCH swapsMidPinch=$swapsDuringPinch '
        'initial=${initialProvider.runtimeType} '
        'final=${finalProvider.runtimeType} '
        'settleMs=${settleSw.elapsedMilliseconds} '
        'settleFrames=$settleFrames',
      );

      expect(
        swapsDuringPinch,
        0,
        reason: 'nada de cambiar de ImageProvider a mitad de pellizco',
      );
      expect(
        finalProvider,
        isA<FileImage>(),
        reason:
            'tras soltar por encima de 2× la precarga en segundo plano debe '
            'cambiar a resolución completa',
      );
    });

    testWidgets('accesibilidad sin botones visibles: doble toque y '
        'CustomSemanticsAction Ampliar / Reducir / Restablecer', (
      tester,
    ) async {
      _phone(tester);
      final sem = tester.ensureSemantics();

      await tester.pumpWidget(_viewerApp([fileItem('a.png', bigFile)]));
      await tester.pumpAndSettle();

      final viewer = find.byType(InteractiveViewer);
      TransformationController controller() =>
          tester.widget<InteractiveViewer>(viewer).transformationController!;

      // 1. Doble toque sigue ampliando y restableciendo.
      final center = tester.getCenter(viewer);
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(controller().value.getMaxScaleOnAxis(), greaterThan(2.0));

      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(controller().value.getMaxScaleOnAxis(), closeTo(1.0, 0.01));

      // 2. Acciones semánticas propias en el nodo de la imagen.
      final strings = Strings.of(tester.element(viewer));
      final owner = tester.binding.renderViews.first.owner!.semanticsOwner!;
      SemanticsNode? findNodeWithAction(String label) {
        final targetId = CustomSemanticsAction.getIdentifier(
          CustomSemanticsAction(label: label),
        );
        SemanticsNode? found;
        void visit(SemanticsNode node) {
          if (found != null) return;
          final ids = node.getSemanticsData().customSemanticsActionIds;
          if (ids != null && ids.contains(targetId)) {
            found = node;
            return;
          }
          node.visitChildren((child) {
            visit(child);
            return found == null;
          });
        }

        visit(owner.rootSemanticsNode!);
        return found;
      }

      final zoomInNode = findNodeWithAction(strings.mvZoomIn);
      expect(
        zoomInNode,
        isNotNull,
        reason: 'el lector de pantalla debe tener acción propia para ampliar',
      );
      final zoomInId = CustomSemanticsAction.getIdentifier(
        CustomSemanticsAction(label: strings.mvZoomIn),
      );
      owner.performAction(
        zoomInNode!.id,
        SemanticsAction.customAction,
        zoomInId,
      );
      await tester.pumpAndSettle();
      final afterIn = controller().value.getMaxScaleOnAxis();
      expect(afterIn, greaterThan(1.1));

      final zoomOutNode = findNodeWithAction(strings.mvZoomOut);
      expect(
        zoomOutNode,
        isNotNull,
        reason: 'el lector de pantalla debe tener acción propia para reducir',
      );
      final zoomOutId = CustomSemanticsAction.getIdentifier(
        CustomSemanticsAction(label: strings.mvZoomOut),
      );
      owner.performAction(
        zoomOutNode!.id,
        SemanticsAction.customAction,
        zoomOutId,
      );
      await tester.pumpAndSettle();
      expect(controller().value.getMaxScaleOnAxis(), closeTo(1.0, 0.01));

      // Ampliar de nuevo y usar Restablecer.
      final zoomInAgain = findNodeWithAction(strings.mvZoomIn);
      expect(zoomInAgain, isNotNull);
      owner.performAction(
        zoomInAgain!.id,
        SemanticsAction.customAction,
        zoomInId,
      );
      await tester.pumpAndSettle();
      expect(controller().value.getMaxScaleOnAxis(), greaterThan(1.1));

      // Buscar acción de restablecer (etiqueta mvZoomReset con el porcentaje).
      SemanticsNode? resetNode;
      int? resetId;
      void findReset(SemanticsNode node) {
        if (resetNode != null) return;
        final ids = node.getSemanticsData().customSemanticsActionIds;
        if (ids != null) {
          for (final id in ids) {
            final action = CustomSemanticsAction.getAction(id);
            if (action != null &&
                (action.label?.toLowerCase().contains('restablecer') ??
                    false)) {
              resetNode = node;
              resetId = id;
              return;
            }
          }
        }
        node.visitChildren((child) {
          findReset(child);
          return resetNode == null;
        });
      }

      findReset(owner.rootSemanticsNode!);
      expect(
        resetNode,
        isNotNull,
        reason:
            'el lector de pantalla debe tener acción propia para restablecer zoom',
      );
      owner.performAction(
        resetNode!.id,
        SemanticsAction.customAction,
        resetId,
      );
      await tester.pumpAndSettle();
      expect(controller().value.getMaxScaleOnAxis(), closeTo(1.0, 0.01));
      sem.dispose();
    });
  });
}
