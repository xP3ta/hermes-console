import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/settings_screen.dart'
    show ChatWallpaperTile;
import 'package:hermes_android/core/services/chat_wallpaper_store.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/chat_wallpaper.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 1461 · chat background photo: the veil values decided on 2026-12-02,
/// no photo = the chat as it was, the photo appears and «Quitar» removes it.
/// A real 1×1 PNG, so a decode never reports a broken image.
final Uint8List _photo = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

Widget _app(Widget child, {ThemeData? theme, MediaQueryData? media}) =>
    MaterialApp(
      locale: const Locale('es'),
      localizationsDelegates: Strings.localizationsDelegates,
      supportedLocales: Strings.supportedLocales,
      theme: theme ?? AppTheme.hermesRedDark,
      home: MediaQuery(
        data: media ?? const MediaQueryData(size: Size(360, 720)),
        child: Scaffold(
          body: Stack(
            children: [
              Positioned.fill(child: child),
              const Center(child: Text('fila')),
            ],
          ),
        ),
      ),
    );

final _image = find.byKey(const ValueKey('chat-wallpaper-image'));
final _veil = find.byKey(const ValueKey('chat-wallpaper-veil'));

void main() {
  group('ChatWallpaperStrength', () {
    test('veil values are exactly Faint 0.88 / Medium 0.75 / Strong 0.55', () {
      expect(ChatWallpaperStrength.values, [
        ChatWallpaperStrength.faint,
        ChatWallpaperStrength.medium,
        ChatWallpaperStrength.strong,
      ]);
      expect(ChatWallpaperStrength.faint.veil, 0.88);
      expect(ChatWallpaperStrength.medium.veil, 0.75);
      expect(ChatWallpaperStrength.strong.veil, 0.55);
    });
  });

  group('ChatWallpaperStore', () {
    late Directory dir;
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      dir = Directory.systemTemp.createTempSync('wallpaper1461');
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test(
      'no default photo, Faint by default, shared store never sees one',
      () async {
        final prefs = await SharedPreferences.getInstance();
        final store = await ChatWallpaperStore.load(prefs, () async => dir);
        expect(store.hasPhoto, isFalse);
        expect(store.image, isNull);
        expect(store.strength, ChatWallpaperStrength.faint);
        ChatWallpaperStore.debugUse(null);
        expect(ChatWallpaperStore.shared.hasPhoto, isFalse);
      },
    );

    test('one local copy: set keeps it across loads, last write wins, '
        'clear deletes it', () async {
      final prefs = await SharedPreferences.getInstance();
      final store = await ChatWallpaperStore.load(prefs, () async => dir);
      await store.setPhoto(_photo);
      final second = Uint8List.fromList([9, 9, 9]);
      await store.setPhoto(second);
      expect(dir.listSync().whereType<File>().length, 1);
      await store.setStrength(ChatWallpaperStrength.strong);

      final again = await ChatWallpaperStore.load(prefs, () async => dir);
      expect(again.hasPhoto, isTrue);
      expect(again.image!.bytes, second);
      expect(again.strength, ChatWallpaperStrength.strong);

      await again.clear();
      expect(again.hasPhoto, isFalse);
      expect(dir.listSync(), isEmpty);
      final gone = await ChatWallpaperStore.load(prefs, () async => dir);
      expect(gone.hasPhoto, isFalse);
      ChatWallpaperStore.debugUse(null);
    });
  });

  group('ChatWallpaperLayer', () {
    testWidgets('without a photo it paints nothing: the chat as it was', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(ChatWallpaperLayer(store: ChatWallpaperStore.memory())),
      );
      expect(_image, findsNothing);
      expect(_veil, findsNothing);
      expect(find.byType(Image), findsNothing);
      expect(find.byKey(const ValueKey('chat-wallpaper')), findsNothing);
    });

    for (final (name, theme) in [
      ('dark', AppTheme.hermesRedDark),
      ('light', AppTheme.hermesRedLight),
    ]) {
      for (final strength in ChatWallpaperStrength.values) {
        testWidgets('$name · ${strength.name}: cover photo under a veil of '
            'the chat surface at ${strength.veil}', (tester) async {
          tester.view
            ..physicalSize = const Size(360, 720)
            ..devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final store = ChatWallpaperStore.memory(
            bytes: _photo,
            strength: strength,
          );
          await tester.pumpWidget(
            _app(ChatWallpaperLayer(store: store), theme: theme),
          );
          final image = tester.widget<Image>(_image);
          expect(image.fit, BoxFit.cover);
          final veil = tester.widget<ColoredBox>(_veil);
          final background = theme.hermes.background;
          expect(veil.color.a, closeTo(strength.veil, 0.001));
          expect(
            veil.color.withValues(alpha: 1),
            background.withValues(alpha: 1),
          );
          // The photo and its veil fill the chat behind the rows.
          expect(tester.getSize(_veil), const Size(360, 720));
        });
      }
    }

    testWidgets('decoded once at the window size: the keyboard does not '
        'decode it again', (tester) async {
      final store = ChatWallpaperStore.memory(bytes: _photo);
      const media = MediaQueryData(size: Size(360, 720), devicePixelRatio: 3);
      await tester.pumpWidget(
        _app(ChatWallpaperLayer(store: store), media: media),
      );
      final before = tester.widget<Image>(_image).image as ResizeImage;
      expect(before.width, 2160);
      expect(before.height, 2160);
      expect(before.imageProvider, same(store.image));
      await tester.pumpWidget(
        _app(
          ChatWallpaperLayer(store: store),
          media: media.copyWith(viewInsets: const EdgeInsets.only(bottom: 300)),
        ),
      );
      final after = tester.widget<Image>(_image).image as ResizeImage;
      expect(after.width, before.width);
      expect(after.height, before.height);
      expect(after.imageProvider, same(before.imageProvider));
    });

    testWidgets('the photo appears when set and «Quitar» takes it away', (
      tester,
    ) async {
      final store = ChatWallpaperStore.memory();
      await tester.pumpWidget(_app(ChatWallpaperLayer(store: store)));
      expect(_image, findsNothing);
      await store.setPhoto(_photo);
      await tester.pump();
      expect(_image, findsOneWidget);
      expect(_veil, findsOneWidget);
      await store.clear();
      await tester.pump();
      expect(_image, findsNothing);
      expect(_veil, findsNothing);
    });
  });

  group('Ajustes › Apariencia › Fondo del chat', () {
    Widget tile(
      ChatWallpaperStore store, {
      Future<Uint8List?> Function()? pick,
    }) => MaterialApp(
      locale: const Locale('es'),
      localizationsDelegates: Strings.localizationsDelegates,
      supportedLocales: Strings.supportedLocales,
      theme: AppTheme.hermesRedDark,
      home: Scaffold(
        body: ListView(
          children: [ChatWallpaperTile(store: store, pick: pick)],
        ),
      ),
    );

    testWidgets('without a photo: «Elegir foto», no «Quitar», no '
        '«Intensidad»', (tester) async {
      await tester.pumpWidget(tile(ChatWallpaperStore.memory()));
      expect(find.text('Fondo del chat'), findsOneWidget);
      expect(find.text('Elegir foto'), findsOneWidget);
      expect(find.text('Quitar'), findsNothing);
      expect(find.text('Intensidad'), findsNothing);
      final thumb = tester.getSize(
        find.byKey(const ValueKey('settings-chat-wallpaper-thumb')),
      );
      expect(thumb, const Size(40, 64));
    });

    testWidgets('pick → «Cambiar», «Quitar», three strengths; «Quitar» '
        'goes back', (tester) async {
      final store = ChatWallpaperStore.memory();
      await tester.pumpWidget(tile(store, pick: () async => _photo));
      await tester.tap(find.text('Elegir foto'));
      await tester.pump();
      await tester.pump();
      expect(store.hasPhoto, isTrue);
      expect(find.text('Cambiar'), findsOneWidget);
      expect(find.text('Quitar'), findsOneWidget);
      expect(find.text('Intensidad'), findsOneWidget);
      expect(find.text('Tenue'), findsOneWidget);
      expect(find.text('Media'), findsOneWidget);
      expect(find.text('Fuerte'), findsOneWidget);

      await tester.tap(find.text('Fuerte'));
      await tester.pump();
      expect(store.strength, ChatWallpaperStrength.strong);

      await tester.tap(find.text('Quitar'));
      await tester.pump();
      expect(store.hasPhoto, isFalse);
      expect(find.text('Elegir foto'), findsOneWidget);
      expect(find.text('Quitar'), findsNothing);
      expect(find.text('Intensidad'), findsNothing);
    });

    testWidgets('a photo that cannot be read says so', (tester) async {
      await tester.pumpWidget(
        tile(
          ChatWallpaperStore.memory(),
          pick: () async => throw const FileSystemException('x'),
        ),
      );
      await tester.tap(find.text('Elegir foto'));
      await tester.pump();
      await tester.pump();
      expect(find.text('No se pudo usar esa foto.'), findsOneWidget);
    });
  });
}
