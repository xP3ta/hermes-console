import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/media_dimensions.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/generated_image_card.dart';
import 'package:hermes_android/core/widgets/stacked_image_cards.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

Widget _app(
  Widget child, {
  AppThemeMode mode = AppThemeMode.dark,
  bool disableAnimations = true,
}) => MaterialApp(
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: AppTheme.fromMode(mode),
  builder: (context, home) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: disableAnimations),
    child: home!,
  ),
  home: Scaffold(
    body: Padding(
      padding: const EdgeInsets.fromLTRB(16, 80, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [child],
      ),
    ),
  ),
);

void _phone(WidgetTester tester, {Size size = const Size(390, 844)}) {
  tester.view.physicalSize = size * 3;
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
}

Future<File> _png(
  WidgetTester tester,
  Directory dir,
  String name,
  Color color,
) async {
  final bytes = await tester.runAsync(() async {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawRect(
      const Rect.fromLTWH(0, 0, 40, 30),
      Paint()..color = color,
    );
    final image = await recorder.endRecording().toImage(40, 30);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  });
  final file = File('${dir.path}/$name');
  file.writeAsBytesSync(bytes!);
  return file;
}

/// Extracts the underlying [File] and bounded resize width from an [Image]
/// widget rendered inside a behind card.
({File file, int? cacheWidth}) _behindImageInfo(
  WidgetTester tester,
  int depth,
) {
  final card = find.byKey(ValueKey('image-stack-behind-$depth'));
  final imageFinder = find.descendant(of: card, matching: find.byType(Image));
  expect(
    imageFinder,
    findsOneWidget,
    reason: 'behind card $depth should render an Image preview',
  );
  final image = tester.widget<Image>(imageFinder);
  expect(image.fit, BoxFit.cover);
  expect(image.excludeFromSemantics, isTrue);
  final provider = image.image;
  if (provider is ResizeImage) {
    expect(provider.imageProvider, isA<FileImage>());
    return (
      file: (provider.imageProvider as FileImage).file,
      cacheWidth: provider.width,
    );
  }
  expect(provider, isA<FileImage>());
  return (file: (provider as FileImage).file, cacheWidth: null);
}

class _DeferredImageCard extends StatefulWidget {
  const _DeferredImageCard({required this.fileNotifier});

  final ValueNotifier<File?> fileNotifier;

  @override
  State<_DeferredImageCard> createState() => _DeferredImageCardState();
}

class _DeferredImageCardState extends State<_DeferredImageCard> {
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<File?>(
    valueListenable: widget.fileNotifier,
    builder: (context, file, _) => file == null
        ? const GeneratedImageCard(
            status: GeneratedImageStatus.downloading,
            intrinsicSize: Size(40, 30),
          )
        : GeneratedImageCard(
            status: GeneratedImageStatus.ready,
            file: file,
            intrinsicSize: const Size(40, 30),
          ),
  );
}

void main() {
  group('StackedImageCards behind card previews', () {
    late Directory dir;

    setUp(() => dir = Directory.systemTemp.createTempSync('stack-behind-'));
    tearDown(() => dir.deleteSync(recursive: true));

    Future<List<File>> makeImages(WidgetTester tester, int count) async {
      const palette = [
        Color(0xffcc3344),
        Color(0xff2277cc),
        Color(0xff33aa66),
        Color(0xffdd9922),
      ];
      return [
        for (var i = 0; i < count; i++)
          await _png(tester, dir, 'img-$i.png', palette[i % palette.length]),
      ];
    }

    List<Widget> readyCards(List<File> files) => [
      for (final f in files)
        GeneratedImageCard(
          status: GeneratedImageStatus.ready,
          file: f,
          intrinsicSize: const Size(40, 30),
        ),
    ];

    for (final disableAnimations in [true, false]) {
      testWidgets(
        'first frame (disableAnimations=$disableAnimations): behind cards show previews right after pumpWidget with no extra pump',
        (tester) async {
          _phone(tester);
          final images = await makeImages(tester, 3);
          await tester.pumpWidget(
            _app(
              StackedImageCards(children: readyCards(images)),
              disableAnimations: disableAnimations,
            ),
          );

          // No extra tester.pump(): previews must already be present on frame 1
          // so the deck never flashes grey on mount.
          expect(_behindImageInfo(tester, 1).file.path, images[1].path);
          expect(_behindImageInfo(tester, 2).file.path, images[2].path);
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets(
      '3 ready images: behind-1 and behind-2 show next images with bounded cacheWidth',
      (tester) async {
        _phone(tester);
        final images = await makeImages(tester, 3);
        await tester.pumpWidget(
          _app(StackedImageCards(children: readyCards(images))),
        );
        await tester.pump();

        final first = _behindImageInfo(tester, 1);
        final second = _behindImageInfo(tester, 2);

        expect(first.file.path, images[1].path);
        expect(second.file.path, images[2].path);
        expect(first.cacheWidth, isNotNull);
        expect(first.cacheWidth, lessThanOrEqualTo(generatedImageDecodeWidth));
        expect(second.cacheWidth, isNotNull);
        expect(second.cacheWidth, lessThanOrEqualTo(generatedImageDecodeWidth));

        // Depth attenuation: behind-2 is dimmer than behind-1.
        final img1 = tester.widget<Image>(
          find.descendant(
            of: find.byKey(const ValueKey('image-stack-behind-1')),
            matching: find.byType(Image),
          ),
        );
        final img2 = tester.widget<Image>(
          find.descendant(
            of: find.byKey(const ValueKey('image-stack-behind-2')),
            matching: find.byType(Image),
          ),
        );
        expect(img1.opacity, isNotNull);
        expect(img2.opacity, isNotNull);
        expect(img2.opacity!.value, lessThan(img1.opacity!.value));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'pending image without File falls back to grey box and updates locally when File arrives',
      (tester) async {
        _phone(tester);
        final images = await makeImages(tester, 3);
        final slot1File = ValueNotifier<File?>(null);
        addTearDown(slot1File.dispose);

        var parentBuilds = 0;
        await tester.pumpWidget(
          _app(
            Builder(
              builder: (context) {
                parentBuilds++;
                return StackedImageCards(
                  children: [
                    GeneratedImageCard(
                      status: GeneratedImageStatus.ready,
                      file: images[0],
                      intrinsicSize: const Size(40, 30),
                    ),
                    _DeferredImageCard(fileNotifier: slot1File),
                    GeneratedImageCard(
                      status: GeneratedImageStatus.ready,
                      file: images[2],
                      intrinsicSize: const Size(40, 30),
                    ),
                  ],
                );
              },
            ),
          ),
        );
        await tester.pump();

        final behind1 = find.byKey(const ValueKey('image-stack-behind-1'));
        final initialRect = tester.getRect(behind1);

        // Slot 1 is not ready yet: falls back to the flat grey card.
        expect(
          find.descendant(of: behind1, matching: find.byType(Image)),
          findsNothing,
        );
        expect(
          find.descendant(of: behind1, matching: find.byType(DecoratedBox)),
          findsOneWidget,
        );
        // Slot 2 is already ready: shows its preview.
        expect(_behindImageInfo(tester, 2).file.path, images[2].path);

        final buildsBeforeReport = parentBuilds;

        // Slot 1 finishes downloading and reports its File.
        slot1File.value = images[1];
        await tester.pump();
        await tester.pump();

        expect(_behindImageInfo(tester, 1).file.path, images[1].path);
        // No layout jump and no parent rebuild.
        expect(tester.getRect(behind1), initialRect);
        expect(parentBuilds, buildsBeforeReport);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'swiping recalculates behind-1 and behind-2 in circular order',
      (tester) async {
        _phone(tester);
        final images = await makeImages(tester, 3);
        await tester.pumpWidget(
          _app(StackedImageCards(children: readyCards(images))),
        );
        await tester.pump();

        // Top = 0 -> behind-1 = 1, behind-2 = 2.
        expect(_behindImageInfo(tester, 1).file.path, images[1].path);
        expect(_behindImageInfo(tester, 2).file.path, images[2].path);

        // Swipe left -> Top = 1 -> behind-1 = 2, behind-2 = 0.
        await tester.fling(
          find.byKey(const ValueKey('image-stack')),
          const Offset(-200, 0),
          1200,
        );
        await tester.pumpAndSettle();
        expect(_behindImageInfo(tester, 1).file.path, images[2].path);
        expect(_behindImageInfo(tester, 2).file.path, images[0].path);

        // Swipe left again -> Top = 2 -> behind-1 = 0, behind-2 = 1.
        await tester.fling(
          find.byKey(const ValueKey('image-stack')),
          const Offset(-200, 0),
          1200,
        );
        await tester.pumpAndSettle();
        expect(_behindImageInfo(tester, 1).file.path, images[0].path);
        expect(_behindImageInfo(tester, 2).file.path, images[1].path);

        // Swipe right -> Top = 1 -> behind-1 = 2, behind-2 = 0.
        await tester.fling(
          find.byKey(const ValueKey('image-stack')),
          const Offset(200, 0),
          1200,
        );
        await tester.pumpAndSettle();
        expect(_behindImageInfo(tester, 1).file.path, images[2].path);
        expect(_behindImageInfo(tester, 2).file.path, images[0].path);
      },
    );

    testWidgets('2 images: only one behind card, showing the other image', (
      tester,
    ) async {
      _phone(tester);
      final images = await makeImages(tester, 2);
      await tester.pumpWidget(
        _app(StackedImageCards(children: readyCards(images))),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('image-stack-behind-1')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('image-stack-behind-2')), findsNothing);
      expect(_behindImageInfo(tester, 1).file.path, images[1].path);

      // Swipe left -> Top = 1, behind-1 = 0.
      await tester.fling(
        find.byKey(const ValueKey('image-stack')),
        const Offset(-200, 0),
        1200,
      );
      await tester.pumpAndSettle();
      expect(_behindImageInfo(tester, 1).file.path, images[0].path);
      expect(find.byKey(const ValueKey('image-stack-behind-2')), findsNothing);
    });

    for (final mode in [AppThemeMode.light, AppThemeMode.dark]) {
      testWidgets(
        '${mode.name}: preserves divider border and excludes behind cards from semantics',
        (tester) async {
          _phone(tester);
          final handle = tester.ensureSemantics();
          try {
            final images = await makeImages(tester, 3);
            await tester.pumpWidget(
              _app(StackedImageCards(children: readyCards(images)), mode: mode),
            );
            await tester.pump();

            final colors = AppTheme.fromMode(mode).hermes;
            for (final depth in [1, 2]) {
              final card = find.byKey(ValueKey('image-stack-behind-$depth'));
              final box = tester.widget<DecoratedBox>(
                find.descendant(of: card, matching: find.byType(DecoratedBox)),
              );
              final deco = box.decoration as BoxDecoration;
              expect((deco.border as Border?)?.top.color, colors.divider);
              expect(
                find.descendant(
                  of: card,
                  matching: find.byType(ExcludeSemantics),
                ),
                findsOneWidget,
              );
            }
            expect(
              find.bySemanticsLabel(RegExp(r'^Imagen 1 de 3\.')),
              findsOneWidget,
            );
          } finally {
            handle.dispose();
          }
        },
      );
    }
  });
}
