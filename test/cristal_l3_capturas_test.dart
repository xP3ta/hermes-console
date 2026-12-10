// L3 (cristal fuera): capturas para comparar antes y después de quitar los
// brillos, degradados, halos y sombras grandes de las superficies. Seis
// pantallas a 390×844 (teléfono) y 630×900 (Fold abierto: el raíl), tema
// «console» como lo monta la app (hermesAmbientTheme sobre la luz ambiente),
// en español, a 2x.
//
// Fuentes: las de `loadDesignFonts` y las de los iconos (HermesSymbols).
//
// Los PNG (`<pantalla>_<ancho>.png`) se escriben donde apunta `L3_SHOTS`
// (un `--dart-define` o una variable de entorno). Sin ella, los tests se
// saltan.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/config/feature_flags.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_chat_band.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_clock.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/design/ambient_backdrop.dart';
import 'package:hermes_android/core/design/hermes_design.dart'
    show HermesSpace, HermesType;
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/screens/herdr_agents_screen.dart';
import 'package:hermes_android/core/screens/projects_center_screen.dart';
import 'package:hermes_android/core/screens/settings_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/dock_preferences_store.dart';
import 'package:hermes_android/core/services/herdr_agents.dart';
import 'package:hermes_android/core/services/herdr_harness.dart';
import 'package:hermes_android/core/services/herdr_status.dart';
import 'package:hermes_android/core/shell/dock_geometry.dart';
import 'package:hermes_android/core/shell/dock_mode.dart';
import 'package:hermes_android/core/shell/gesture_dock_state.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/theme/glass_look.dart';
import 'package:hermes_android/core/theme/motion.dart' show HermesMotion;
import 'package:hermes_android/core/widgets/dock_style.dart';
import 'package:hermes_android/core/widgets/general_dock_shell.dart';
import 'package:hermes_android/core/widgets/hermes_app_bar.dart';
import 'package:hermes_android/core/widgets/hermes_drawer.dart';
import 'package:hermes_android/core/widgets/hermes_ui.dart' show HermesCard;
import 'package:hermes_android/core/widgets/media_viewer/media_viewer.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'console_agents/hilos/t_agents_scenario.dart' as agents;
import 'console_agents/support/hilos_redesign_support.dart' as hilos;
import 'console_agents/support/work_fake_client.dart' as work;
import 'support/design_shots.dart' show loadDesignFonts;
import 'support/fake_folder_source.dart';
import 'support/fake_herdr_server.dart';
import 'support/pj1215_fake_projects_gateway.dart';
import 'support/test_api_client.dart';

const _shotKey = ValueKey('cristal-l3-shot');

const _widths = <int, Size>{390: Size(390, 844), 630: Size(630, 900)};

String _dir() {
  const defined = String.fromEnvironment('L3_SHOTS');
  return defined.isNotEmpty
      ? defined
      : (Platform.environment['L3_SHOTS'] ?? '');
}

/// El tema de la app: «console» sobre la luz ambiente (main.dart).
ThemeData _theme() => hermesAmbientTheme(AppTheme.fromId('console'));

SavedConnection _connection() => SavedConnection(
  id: 'cristal-l3',
  label: 'casa',
  host: '127.0.0.1',
  port: 8642,
  apiKey: 'test-only',
);

void _mockSecureStorage() {
  TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (call) async => call.method == 'readAll' ? <String, String>{} : null,
      );
}

bool _symbolsLoaded = false;

/// Las fuentes reales y, además, la de los iconos de la app (HIcons), que
/// `loadDesignFonts` no carga: sin ella salen cuadros.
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

/// Monta [home] a [size] como la app: el tema ambiente y, bajo el
/// navegador, la luz ambiente que pinta la página (main.dart).
Future<void> _pump(WidgetTester tester, Size size, Widget home) async {
  await _loadFonts();
  // Una SwitchListTile dentro de un grupo decorado dispara un aviso de
  // depuración sobre la tinta; todo lo demás sigue fallando el test.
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
  await tester.pumpWidget(
    RepaintBoundary(
      key: _shotKey,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: const Locale('es'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        theme: _theme(),
        builder: (context, child) => GlassLookScope(
          prefs: GlassLookPrefs.shared,
          child: HermesAmbientBackdrop(child: child!),
        ),
        home: home,
      ),
    ),
  );
  await _settle(tester);
}

/// Deja correr las animaciones (algunas no acaban nunca: sin pumpAndSettle).
Future<void> _settle(WidgetTester tester, [int times = 3]) async {
  for (var i = 0; i < times; i++) {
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

/// Una foto de prueba de 640×420 hecha en memoria: cielo, sol y colinas.
Future<Uint8List> _photo(WidgetTester tester) async {
  final bytes = await tester.runAsync(() async {
    const w = 640.0, h = 420.0;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, w, h),
      Paint()
        ..shader = ui.Gradient.linear(const Offset(0, 0), const Offset(0, h), [
          const Color(0xFF2E5C8A),
          const Color(0xFFF2B880),
        ]),
    );
    canvas.drawCircle(
      const Offset(w * .72, h * .38),
      48,
      Paint()..color = const Color(0xFFFFE08A),
    );
    final hills = Path()
      ..moveTo(0, h * .72)
      ..quadraticBezierTo(w * .25, h * .52, w * .5, h * .7)
      ..quadraticBezierTo(w * .75, h * .86, w, h * .64)
      ..lineTo(w, h)
      ..lineTo(0, h)
      ..close();
    canvas.drawPath(hills, Paint()..color = const Color(0xFF2F5D3A));
    final image = await recorder.endRecording().toImage(w.toInt(), h.toInt());
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  });
  return bytes!;
}

/// Lo que guarda la vista de agentes, en memoria.
class _AgentsStore implements HerdrAgentsStore {
  @override
  bool get hintDismissed => true;

  @override
  Future<void> dismissHint() async {}

  @override
  List<String> get folders => const [];

  @override
  Future<void> rememberFolder(String folder) async {}

  @override
  List<String> get favorites => const [];

  @override
  Future<void> toggleFavorite(String folder) async {}

  @override
  String? get lastKind => null;

  @override
  Future<void> setLastKind(String value) async {}
}

/// Una lista de conversaciones de relleno (detrás del cajón, del visor y
/// del dock).
Widget _chatList(BuildContext context) {
  final colors = Theme.of(context).hermes;
  return ListView(
    padding: const EdgeInsets.fromLTRB(
      HermesSpace.x1,
      HermesSpace.x2,
      HermesSpace.x1,
      HermesSpace.x6,
    ),
    children: [
      for (var i = 0; i < 14; i++)
        HermesCard(
          margin: const EdgeInsets.symmetric(
            horizontal: HermesSpace.x3,
            vertical: HermesSpace.x1,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Conversación $i con un título largo',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: HermesType.bodySize,
                  fontWeight: FontWeight.w600,
                  color: colors.textPrimary,
                ),
              ),
              Text(
                'Último mensaje · hace 2 h',
                style: TextStyle(
                  fontSize: HermesType.subtitleSize,
                  color: colors.textSecondary,
                ),
              ),
            ],
          ),
        ),
    ],
  );
}

final _sessionsJson = jsonEncode({
  'sessions': [
    {
      'id': 'newest',
      'title': 'Rediseño premium',
      'last_active': '2026-07-29T08:00:00Z',
      'message_count': 4,
    },
    {
      'id': 'third',
      'title': 'Composer flotante',
      'last_active': '2026-07-29T07:00:00Z',
      'message_count': 3,
    },
    {
      'id': 'fourth',
      'title': 'Ajustes de voz',
      'last_active': '2026-07-29T06:00:00Z',
      'message_count': 3,
    },
    {
      'id': 'older',
      'title': 'Diseño anterior',
      'last_active': '2026-07-28T08:00:00Z',
      'message_count': 2,
    },
  ],
  'total': 4,
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final skip = _dir().isEmpty;

  // El mismo estado de partida en cada test, sea cual sea el orden.
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    _mockSecureStorage();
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
    testWidgets('ajustes · $width', skip: skip, (tester) async {
      final manager = await ConnectionManager.create(
        await SharedPreferences.getInstance(),
      );
      await _pump(
        tester,
        size,
        SettingsScreen(connection: _connection(), connManager: manager),
      );
      expect(find.byType(SettingsScreen), findsOneWidget);
      await _shot(tester, 'ajustes_$width');
    });

    testWidgets('proyectos · $width', skip: skip, (tester) async {
      final manager = await ConnectionManager.create(
        await SharedPreferences.getInstance(),
      );
      await _pump(
        tester,
        size,
        ProjectsCenterScreen(
          connection: _connection(),
          connectionManager: manager,
          gateway: Pj1215FakeProjectsGateway.sample(),
        ),
      );
      expect(find.text('Hermes Console'), findsWidgets);
      await _shot(tester, 'proyectos_$width');
    });

    testWidgets('cajón · $width', skip: skip, (tester) async {
      final manager = await ConnectionManager.create(
        await SharedPreferences.getInstance(),
      );
      final scaffold = GlobalKey<ScaffoldState>();
      await _pump(
        tester,
        size,
        Scaffold(
          key: scaffold,
          appBar: const HermesAppBar(title: Text('Conversaciones')),
          drawer: HermesDrawer(
            connection: _connection(),
            connManager: manager,
            current: DrawerSection.home,
            recentSessionsClientFactory: (saved) => testApiClient(
              baseUrl: saved.baseUrl,
              httpClient: MockClient(
                (request) async => http.Response(
                  _sessionsJson,
                  200,
                  headers: {'content-type': 'application/json'},
                ),
              ),
            ),
          ),
          body: Builder(builder: _chatList),
        ),
      );
      scaffold.currentState!.openDrawer();
      await _settle(tester);
      expect(find.byType(HermesDrawer), findsOneWidget);
      expect(find.text('Nuevo chat'), findsOneWidget);
      await _shot(tester, 'cajon_$width');
    });

    testWidgets('visor · $width', skip: skip, (tester) async {
      final photo = await _photo(tester);
      final items = [
        MediaViewerItem(
          kind: MediaViewerKind.image,
          name: 'atardecer.png',
          mimeType: 'image/png',
          sizeBytes: photo.length,
          conversation: 'Rediseño premium',
          bytes: photo,
        ),
        MediaViewerItem(
          kind: MediaViewerKind.image,
          name: 'colinas.png',
          mimeType: 'image/png',
          sizeBytes: photo.length,
          bytes: photo,
        ),
      ];
      await _pump(
        tester,
        size,
        Scaffold(
          appBar: const HermesAppBar(title: Text('Rediseño premium')),
          body: Builder(
            builder: (context) => Stack(
              children: [
                _chatList(context),
                Center(
                  child: FilledButton(
                    key: const ValueKey('cristal-l3-open-viewer'),
                    onPressed: () => showMediaViewer(context, items),
                    child: const Text('Abrir'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('cristal-l3-open-viewer')));
      await tester.pump();
      await tester.pump(HermesMotion.sheetOpen);
      // La decodificación de la foto no acaba en el tiempo falso.
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 300)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      await _settle(tester);
      expect(find.byType(MediaViewerScreen), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('generated-image-viewer-safe-area')),
        findsOneWidget,
      );
      await _shot(tester, 'visor_$width');
    });

    testWidgets('dock · $width', skip: skip, (tester) async {
      final manager = await ConnectionManager.create(
        await SharedPreferences.getInstance(),
      );
      await _pump(
        tester,
        size,
        Scaffold(
          drawer: const Drawer(),
          appBar: HermesAppBar(
            title: const Text('Conversaciones'),
            actions: [
              IconButton(
                tooltip: 'Nueva',
                icon: const Icon(HIcons.add_rounded),
                onPressed: () {},
              ),
            ],
          ),
          body: GeneralDockShell(
            connection: _connection(),
            connManager: manager,
            // Inicio es un lugar: el dock y el raíl pintan su indicador.
            gestureTab: GestureDockTab.home,
            body: Builder(builder: _chatList),
          ),
        ),
      );
      if (width == 630) {
        // A 630 dp el dock es el raíl vertical, con su indicador activo.
        expect(
          find.byWidgetPredicate(
            (w) => w is DockBar && w.axis == Axis.vertical,
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('dock-active-indicator')),
          findsOneWidget,
        );
      }
      await _shot(tester, 'dock_$width');
    });

    testWidgets('agentes · $width', skip: skip, (tester) async {
      final server = FakeHerdrServer(
        agents: [
          FakeAgent(
            'w1:p1',
            'claude',
            HerdrAgentStatus.working,
            name: 'reviewer',
          ),
          FakeAgent('w1:p2', 'codex', HerdrAgentStatus.blocked, seq: 2),
          FakeAgent(
            'w2:p1',
            'hermes',
            HerdrAgentStatus.idle,
            workspace: 'logs',
            cwd: '/home/demo/proyectos/logs',
          ),
        ],
      );
      final controller = HerdrAgentsController(
        run: server.call,
        store: _AgentsStore(),
        now: () => tester.binding.clock.now(),
        startRetry: Duration.zero,
        detector: HerdrHarnessDetector(),
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        controller.dispose();
      });
      await _pump(
        tester,
        size,
        Scaffold(
          body: SafeArea(
            child: HerdrAgentsView(
              controller: controller,
              server: 'casa',
              folders: FakeFolderSource(),
              onOpenTerminal: (_) async {},
            ),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('hda-row-w1:p1')), findsOneWidget);
      await _shot(tester, 'agentes_$width');
    });

    // La hoja «Agentes» de la píldora del chat (showWorkAgentsSheet), como
    // la abre f2_pill_test: la banda sobre la entrada y un toque.
    testWidgets('hoja de agentes · $width', skip: skip, (tester) async {
      SharedPreferences.setMockInitialValues({});
      debugWorkNow = () => DateTime.fromMillisecondsSinceEpoch(1795800170000);
      addTearDown(() {
        debugWorkNow = DateTime.now;
        WorkFeed.clock = DateTime.now;
      });
      final env = work.FakeWork();
      hilos.serve(env, agents.tFour());
      final turns = ValueNotifier(0);
      addTearDown(turns.dispose);
      await _pump(
        tester,
        size,
        Scaffold(
          body: Column(
            children: [
              Expanded(child: Builder(builder: _chatList)),
              WorkChatBand(
                connection: env.connection,
                hub: env.hub,
                sessions: const {hilos.chatSession},
                session: hilos.chatSession,
                profile: 'atlas',
                finishedTurns: turns,
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x3),
                child: Container(key: const ValueKey('l3-input'), height: 46),
              ),
            ],
          ),
        ),
      );
      await work.settle(tester);
      await tester.tap(find.byKey(const ValueKey('work-agents-pill')));
      await work.settle(tester);
      expect(find.byKey(const ValueKey('work-agents-sheet')), findsOneWidget);
      await _shot(tester, 'hoja_agentes_$width');
      await work.endWork(tester);
    });
  }
}
