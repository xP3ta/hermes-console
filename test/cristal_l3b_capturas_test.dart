// L3b (cristal restante): capturas para comparar antes y después de quitar
// las sombras grandes y las elevaciones de Material puestas a mano. Cada
// escena a 390×844 (teléfono) y 630×900 (Fold abierto), con el tema como lo
// monta la app (hermesAmbientTheme sobre la luz ambiente), en español, a 2x.
// «console» (oscuro) y «console-light»; un grupo y un panel además sin
// cristal, el camino de un tema propio cuyo GlassMaterial es nulo.
//
// Los PNG (`<escena>_<tema>_<ancho>.png`) se escriben donde apunta
// `L3B_SHOTS` (un `--dart-define` o una variable de entorno). Sin ella, los
// tests se saltan.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/config/feature_flags.dart';
import 'package:hermes_android/core/design/ambient_backdrop.dart';
import 'package:hermes_android/core/models/agent_profile.dart';
import 'package:hermes_android/core/screens/dock_settings_screen.dart';
import 'package:hermes_android/core/services/bot_mention_roster.dart';
import 'package:hermes_android/core/services/dock_preferences_store.dart';
import 'package:hermes_android/core/shell/dock_geometry.dart';
import 'package:hermes_android/core/shell/dock_mode.dart';
import 'package:hermes_android/core/shell/gesture_dock_state.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/theme/glass_look.dart';
import 'package:hermes_android/core/widgets/chat_mention_palette.dart';
import 'package:hermes_android/core/widgets/feature_dependency_notice.dart';
import 'package:hermes_android/core/widgets/hermes_ui.dart'
    show HermesGroup, HermesInfoBanner, HermesPanel;
import 'package:hermes_android/core/widgets/kanban_selection_bar.dart';
import 'package:hermes_android/core/widgets/stacked_image_cards.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/design_shots.dart' show loadDesignFonts;

const _shotKey = ValueKey('cristal-l3b-shot');

const _widths = <int, Size>{390: Size(390, 844), 630: Size(630, 900)};

const _themes = ['console', 'console-light'];

String _dir() {
  const defined = String.fromEnvironment('L3B_SHOTS');
  return defined.isNotEmpty
      ? defined
      : (Platform.environment['L3B_SHOTS'] ?? '');
}

bool _symbolsLoaded = false;

Future<void> _loadFonts() async {
  await loadDesignFonts();
  if (_symbolsLoaded) return;
  for (final family in const ['HermesSymbols', 'HermesSymbolsFilled']) {
    final loader = FontLoader(family)
      ..addFont(rootBundle.load('assets/fonts/$family.ttf'));
    await loader.load();
  }
  _symbolsLoaded = true;
}

Future<void> _pump(
  WidgetTester tester,
  Size size,
  String themeId,
  Widget home, {
  GlassLevel level = GlassLevel.full,
}) async {
  await _loadFonts();
  final previousOnError = FlutterError.onError;
  FlutterError.onError = (details) {
    if (details.exceptionAsString().contains(
      'ListTile background color or ink splashes may be invisible',
    )) {
      return;
    }
    previousOnError?.call(details);
  };
  addTearDown(() => FlutterError.onError = previousOnError);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.view.padding = const FakeViewPadding(top: 36, bottom: 24);
  tester.view.viewPadding = const FakeViewPadding(top: 36, bottom: 24);
  addTearDown(tester.view.reset);
  final prefs = GlassLookPrefs.inMemory(level);
  await tester.pumpWidget(
    RepaintBoundary(
      key: _shotKey,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: const Locale('es'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        theme: hermesAmbientTheme(AppTheme.fromId(themeId), level: level),
        builder: (context, child) => GlassLookScope(
          prefs: prefs,
          child: HermesAmbientBackdrop(child: child!),
        ),
        home: home,
      ),
    ),
  );
  await _settle(tester);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.pump(const Duration(milliseconds: 400));
  }
}

Future<void> _shot(WidgetTester tester, String name) async {
  expect(tester.takeException(), isNull, reason: name);
  final dir = _dir();
  if (dir.isEmpty) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_shotKey),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    Directory(dir).createSync(recursive: true);
    File('$dir/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final skip = _dir().isEmpty;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          (call) async => call.method == 'readAll' ? <String, String>{} : null,
        );
    FeatureFlags.instance.resetToDefaultForTesting();
    GestureDockController.instance.resetForTesting(
      settings: const GestureDockSettings(),
    );
    DockGeometry.instance.resetForTesting();
    DockModes.instance.resetForTesting();
    await DockPreferencesController.instance.setUseDock(true);
  });
  tearDown(FeatureFlags.instance.resetForTesting);

  for (final MapEntry(key: width, value: size) in _widths.entries) {
    for (final themeId in _themes) {
      testWidgets('Ajustes › Dock, «Estilo» · $themeId · $width', skip: skip, (
        tester,
      ) async {
        await _pump(tester, size, themeId, const DockSettingsScreen());
        await tester.drag(
          find.byType(Scrollable).first,
          const Offset(0, -3000),
        );
        await _settle(tester);
        await _shot(tester, 'dock_ajustes_${themeId}_$width');
      });

      testWidgets('paleta de menciones · $themeId · $width', skip: skip, (
        tester,
      ) async {
        final roster = BotMentionRoster();
        final controller = TextEditingController();
        final focus = FocusNode();
        addTearDown(() {
          controller.dispose();
          focus.dispose();
          roster.dispose();
        });
        roster.replace('local', 'Local', [
          const AgentProfile(name: 'default'),
          const AgentProfile(name: 'builder'),
          const AgentProfile(name: 'bibliotecaria'),
        ]);
        await _pump(
          tester,
          size,
          themeId,
          Scaffold(
            body: SafeArea(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  ChatMentionPalette(
                    controller: controller,
                    focusNode: focus,
                    connectionId: 'local',
                    profile: 'default',
                    roster: roster,
                  ),
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: TextField(controller: controller, focusNode: focus),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.tap(find.byType(TextField));
        await tester.enterText(find.byType(TextField), '@b');
        await _settle(tester);
        await _shot(tester, 'paleta_${themeId}_$width');
      });

      testWidgets(
        'avisos, barra de selección y pila · $themeId · $width',
        skip: skip,
        (tester) async {
          await _pump(
            tester,
            size,
            themeId,
            Builder(
              builder: (context) => Scaffold(
                body: SafeArea(
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      const HermesInfoBanner('Aviso informativo de ejemplo'),
                      const SizedBox(height: 16),
                      const FeatureDependencyNotice(
                        noticeId: 'l3b',
                        kind: FeatureDependencyKind.gateway,
                        title: 'Falta el gateway',
                        message: 'Instálalo para usar esta función.',
                      ),
                      const SizedBox(height: 16),
                      KanbanSelectionBar(
                        count: 2,
                        onMove: () {},
                        onAssign: () {},
                        onArchive: () {},
                        onDelete: () {},
                        onClose: () {},
                      ),
                      const SizedBox(height: 24),
                      StackedImageCards(
                        onOpenGallery: (_, _) {},
                        children: [
                          for (final c in const [
                            Color(0xFF2E5C8A),
                            Color(0xFFF2B880),
                            Color(0xFF2F5D3A),
                          ])
                            ColoredBox(color: c),
                        ],
                      ),
                      const SizedBox(height: 16),
                      TextButton(
                        key: const ValueKey('l3b-snack'),
                        onPressed: () =>
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Copiado')),
                            ),
                        child: const Text('Aviso'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.byKey(const ValueKey('l3b-snack')));
          await _settle(tester);
          await _shot(tester, 'piezas_${themeId}_$width');
        },
      );
    }

    testWidgets(
      'grupo y panel sin cristal (página clara) · $width',
      skip: skip,
      (tester) async {
        await _pump(
          tester,
          size,
          'console-light',
          const Scaffold(
            body: SafeArea(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Column(
                  children: [
                    HermesGroup(
                      children: [
                        ListTile(
                          title: Text('Conexión'),
                          subtitle: Text('casa'),
                        ),
                        ListTile(title: Text('Notificaciones')),
                        ListTile(title: Text('Privacidad')),
                      ],
                    ),
                    SizedBox(height: 16),
                    HermesPanel(
                      child: Padding(
                        padding: EdgeInsets.all(16),
                        child: Text('Un panel con su contenido'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          level: GlassLevel.off,
        );
        await _shot(tester, 'grupos_sin_cristal_$width');
      },
    );
  }
}
