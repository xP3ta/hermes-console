// L3b (el propietario: «sólido como T3 y la app oficial en toda la app»). L3 dejó las
// primitivas sin cristal y lo comprobó en primitivas sueltas; quedaban
// sombras grandes y elevaciones de Material puestas a mano en pantallas y
// piezas (paletas flotantes, el cajón, la vista previa de Ajustes › Dock,
// tarjetas, paneles, avisos, menús).
//
// Dos capas:
// 1. Guardia de código en todo `lib/` (fuera de `lib/core/design`): ningún
//    `blurRadius:` con un número de más de HermesGel.boxShadowBlurMax y
//    ningún `elevation:` con un número de más de 0. Lo que queda tiene su
//    motivo en [_allowed] (y la guardia avisa si una excepción ya no hace
//    falta).
// 2. Pantallas y piezas reales montadas con el tema como lo monta main.dart
//    (hermesAmbientTheme), en cinco variantes: los tres temas de L3 y dos sin
//    cristal (el camino de un perfil o acento propio cuya tinta no se lee
//    sobre el cristal: GlassMaterial nulo). Se recorre el árbol de render
//    entero (también lo que abren: menús, el cajón, SnackBar) y falla con una
//    sombra de blur > 8, un degradado de varios colores, un brillo o una
//    elevación de Material con sombra visible, sea cual sea su tamaño.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/config/feature_flags.dart';
import 'package:hermes_android/core/design/ambient_backdrop.dart';
import 'package:hermes_android/core/design/box_edge.dart';
import 'package:hermes_android/core/design/tokens.dart';
import 'package:hermes_android/core/home/board/home_board_model.dart';
import 'package:hermes_android/core/home/board/home_board_sheets.dart';
import 'package:hermes_android/core/models/agent_profile.dart';
import 'package:hermes_android/core/screens/dock_settings_screen.dart';
import 'package:hermes_android/core/screens/projects_center_screen.dart';
import 'package:hermes_android/core/screens/settings_screen.dart';
import 'package:hermes_android/core/services/bot_mention_roster.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/dock_preferences_store.dart';
import 'package:hermes_android/core/shell/dock_geometry.dart';
import 'package:hermes_android/core/shell/dock_mode.dart';
import 'package:hermes_android/core/shell/gesture_dock_state.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/theme/glass_look.dart';
import 'package:hermes_android/core/widgets/chat_mention_palette.dart';
import 'package:hermes_android/core/widgets/feature_dependency_notice.dart';
import 'package:hermes_android/core/widgets/general_dock_shell.dart';
import 'package:hermes_android/core/widgets/hermes_drawer.dart';
import 'package:hermes_android/core/widgets/hermes_ui.dart'
    show HermesGroup, HermesInfoBanner, HermesPanel;
import 'package:hermes_android/core/widgets/kanban_selection_bar.dart';
import 'package:hermes_android/core/widgets/stacked_image_cards.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/pj1215_fake_projects_gateway.dart';
import 'support/test_api_client.dart';

const _maxBlur = HermesGel.boxShadowBlurMax;

// ─── 1. Guardia de código ──────────────────────────────────────────────────

/// Lo que se queda, con su motivo: fichero y un trozo de la línea.
const _allowed = <(String, String, String)>[
  // Halos de acento y de estado: decisión del propietario (L3 §6.5), sin tocar.
  (
    'lib/core/screens/profile_editor_screen.dart',
    'blurRadius: 18',
    'halo de acento del avatar del perfil (decisión del propietario)',
  ),
  (
    'lib/core/screens/bot_create_screen.dart',
    'blurRadius: 18',
    'halo de acento del avatar del bot (decisión del propietario)',
  ),
  (
    'lib/core/screens/session_list_screen.dart',
    'blurRadius: 12',
    'pulso de la sesión viva (decisión del propietario)',
  ),
  (
    'lib/core/widgets/hermes_ui.dart',
    'blurRadius: glow ? 18 : 10',
    'HermesCard: con glow, halo de acento (18, decisión del propietario); sin él, '
        'la sombra estática (10) de los perfiles «soft» y «glass-lite», '
        'inalcanzables (main.dart usa minimal)',
  ),
  (
    'lib/core/widgets/hermes_ui.dart',
    'blurRadius: 12',
    'halo de acento del control activo (decisión del propietario)',
  ),
  (
    'lib/core/widgets/theme_color_picker.dart',
    'blurRadius: 10',
    'halo del color elegido (decisión del propietario)',
  ),
  // La receta del dock con cristal, inalcanzable con HermesChrome.solid
  // (L3, `resolveDockVisual`; lo prueba cristal_l3_superficies_test).
  ('lib/core/widgets/dock_style.dart', 'blurRadius: 18', 'receta tras solid'),
  ('lib/core/widgets/dock_style.dart', 'blurRadius: 40', 'receta tras solid'),
  // Los perfiles de componente «soft» y «glass-lite» (elevación 1–3): no se
  // alcanzan, main.dart fija ComponentProfiles.minimal (elevación 0).
  (
    'lib/core/theme/component_profile.dart',
    'ComponentElevationTokens(resting: 2, pressed: 1, modal: 3)',
    'perfil «soft», inalcanzable (main.dart usa minimal)',
  ),
  (
    'lib/core/theme/component_profile.dart',
    'ComponentElevationTokens(resting: 1, pressed: 0, modal: 2)',
    'perfil «glass-lite», inalcanzable (main.dart usa minimal)',
  ),
  // Fuera del carril (reglas: cabeceras, título e input son de L2).
  (
    'lib/core/widgets/chat/composer_reference_palette.dart',
    'blurRadius: 22',
    'paleta de referencias del composer: carril del composer, avisado',
  ),
  (
    'lib/core/widgets/attachment_source_sheet.dart',
    'elevation: const WidgetStatePropertyAll(8)',
    'menú «+» del composer: carril del composer, avisado',
  ),
  (
    'lib/core/widgets/activity_pill.dart',
    'elevation: inHeader ? 2 : 10',
    'píldora de actividad: fichero de la cabecera (L2). La elevación 10 '
        'solo sale sin headerBuilder, y el único uso de producción '
        '(chat_screen.dart:9915) lo pasa: inalcanzable',
  ),
];

final _knob = RegExp(r'\b(blurRadius|elevation):\s*([^,;\n]*)');
final _number = RegExp(r'(?<![\w.])(\d+(?:\.\d+)?)(?![\w.])');

// ─── 2. Pantallas reales ───────────────────────────────────────────────────

/// Las variantes: tema y nivel de cristal. Las dos «sin cristal» son el
/// camino de un tema propio cuyo GlassMaterial es nulo.
const _variants = <(String, String, GlassLevel)>[
  ('console', 'console', GlassLevel.full),
  ('console-light', 'console-light', GlassLevel.full),
  ('classic-dark', 'classic-dark', GlassLevel.full),
  ('console-light sin cristal', 'console-light', GlassLevel.off),
  ('classic-dark sin cristal', 'classic-dark', GlassLevel.off),
];

String _blurs(List<BoxShadow>? shadows) => (shadows ?? const [])
    .where((s) => s.blurRadius > _maxBlur)
    .map((s) => s.blurRadius.toStringAsFixed(0))
    .join('/');

/// Un degradado de cristal: varios colores. No lo es el fundido de la app
/// oficial (el color de la página que se funde a transparente bajo la
/// cabecera o sobre el dock, `HermesChrome.headerFade`): un solo color que
/// llega a alfa 0.
bool _glassGradient(Gradient? g) {
  if (g == null || g.colors.toSet().length < 2) return false;
  final hues = g.colors.map((c) => c.withValues(alpha: 1)).toSet();
  final fade = hues.length == 1 && g.colors.any((c) => c.a == 0);
  return !fade;
}

/// Lo que se queda en pantalla, por su clave, con su motivo.
const _screenAllowed = <String, String>{
  'settings-instance-card':
      'degradado de acento de la tarjeta de la instancia en Ajustes: '
      'decisión del propietario (L3 §6), no es cristal',
};

/// La clave más cercana a [o] (la suya o la de un antepasado).
Key? _keyOf(RenderObject o) {
  final creator = o.debugCreator;
  if (creator is! DebugCreator) return null;
  Key? key = creator.element.widget.key;
  if (key is ValueKey) return key;
  creator.element.visitAncestorElements((e) {
    if (e.widget.key is ValueKey) {
      key = e.widget.key;
      return false;
    }
    return true;
  });
  return key;
}

/// Dónde está [o]: la clave más cercana y la cadena de quien lo crea.
String _where(RenderObject o) {
  final creator = o.debugCreator;
  if (creator is! DebugCreator) return '${o.runtimeType}';
  final element = creator.element;
  final key = _keyOf(o);
  final chain = <String>[];
  element.visitAncestorElements((e) {
    final name = '${e.widget.runtimeType}';
    if (!name.startsWith('_') && chain.length < 4) chain.add(name);
    return chain.length < 4;
  });
  return '${key ?? '-'} (${chain.join(' ← ')})';
}

void _decoration(Decoration? d, String where, Set<String> out) {
  Gradient? gradient;
  List<BoxShadow>? shadows;
  if (d is BoxDecoration) {
    gradient = d.gradient;
    shadows = d.boxShadow;
  } else if (d is ShapeDecoration) {
    gradient = d.gradient;
    shadows = d.shadows;
  } else {
    return;
  }
  if (_glassGradient(gradient)) {
    out.add('$where: degradado ${gradient!.colors}');
  }
  final big = _blurs(shadows);
  if (big.isNotEmpty) out.add('$where: sombra de blur $big');
}

void _painter(CustomPainter? p, String where, Set<String> out) {
  if (p == null) return;
  if (p is HermesBoxEdge && (p.top != p.bottom || p.light.a > 0)) {
    out.add('$where: contorno de cristal (dos tonos o medialunas)');
  }
  if (p is HermesBoxShadow && p.blur > _maxBlur) {
    out.add('$where: HermesBoxShadow de blur ${p.blur}');
  }
  final name = '${p.runtimeType}';
  if (name == '_LiftedGlow' || name == '_Rim') out.add('$where: brillo $name');
}

/// Todo el cristal pintado en pantalla, también en rutas y capas abiertas.
List<String> _glassOnScreen(WidgetTester tester) {
  final out = <String>{};
  for (final o in tester.allRenderObjects) {
    final key = _keyOf(o);
    if (key is ValueKey<String> && _screenAllowed.containsKey(key.value)) {
      continue;
    }
    if (o is RenderDecoratedBox) _decoration(o.decoration, _where(o), out);
    if (o is RenderCustomPaint) {
      _painter(o.painter, _where(o), out);
      _painter(o.foregroundPainter, _where(o), out);
    }
    final (double elevation, Color shadow)? physical = switch (o) {
      RenderPhysicalShape s => (s.elevation, s.shadowColor),
      RenderPhysicalModel m => (m.elevation, m.shadowColor),
      _ => null,
    };
    if (physical != null && physical.$1 > 0 && physical.$2.a > 0) {
      out.add(
        '${_where(o)}: elevación ${physical.$1.toStringAsFixed(0)} con sombra '
        '${physical.$2.toARGB32().toRadixString(16)}',
      );
    }
  }
  for (final ink in tester.widgetList<Ink>(find.byType(Ink))) {
    _decoration(ink.decoration, 'Ink ${ink.key ?? ''}', out);
  }
  return out.toList()..sort();
}

SavedConnection _connection() => SavedConnection(
  id: 'cristal-l3b',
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

/// Monta [home] a [size] como la app: el tema ambiente con el nivel de
/// cristal de la variante y, bajo el navegador, la luz ambiente.
Future<void> _pump(
  WidgetTester tester,
  String themeId,
  GlassLevel level,
  Widget home, {
  Size size = const Size(390, 844),
}) async {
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
  addTearDown(tester.view.reset);
  final prefs = GlassLookPrefs.inMemory(level);
  await tester.pumpWidget(
    MaterialApp(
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
  );
  await _settle(tester);
}

/// Sin pumpAndSettle: algunas animaciones no acaban nunca.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.pump(const Duration(milliseconds: 400));
  }
}

Widget _page(Widget child) => Scaffold(
  body: SafeArea(
    child: Padding(padding: const EdgeInsets.all(24), child: child),
  ),
);

void main() {
  test('ninguna sombra de blur > 8 ni elevación de Material puesta a mano '
      'fuera de lib/core/design, salvo las excepciones con motivo', () {
    final offenders = <String>[];
    final used = <(String, String, String)>{};
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final path = entity.path.replaceAll(r'\', '/');
      if (path.startsWith('lib/core/design/')) continue;
      if (path.startsWith('lib/l10n/')) continue;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i].trimLeft();
        if (line.startsWith('//')) continue;
        for (final match in _knob.allMatches(line)) {
          final limit = match.group(1) == 'blurRadius' ? _maxBlur : 0.0;
          final numbers = _number
              .allMatches(match.group(2)!)
              .map((n) => double.parse(n.group(1)!));
          if (!numbers.any((n) => n > limit)) continue;
          final allowed = _allowed.where(
            (a) => a.$1 == path && line.contains(a.$2),
          );
          if (allowed.isEmpty) {
            offenders.add('$path:${i + 1}: $line');
          } else {
            used.addAll(allowed);
          }
        }
      }
    }
    expect(offenders, isEmpty);
    expect(
      _allowed.where((a) => !used.contains(a)).map((a) => '${a.$1}: ${a.$2}'),
      isEmpty,
      reason: 'una excepción que ya no hace falta: quítala de la lista',
    );
  });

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

  for (final (name, themeId, level) in _variants) {
    group(name, () {
      testWidgets('Ajustes', (tester) async {
        final manager = await ConnectionManager.create(
          await SharedPreferences.getInstance(),
        );
        await _pump(
          tester,
          themeId,
          level,
          SettingsScreen(connection: _connection(), connManager: manager),
        );
        expect(find.byType(SettingsScreen), findsOneWidget);
        expect(_glassOnScreen(tester), isEmpty);
      });

      testWidgets('Proyectos', (tester) async {
        final manager = await ConnectionManager.create(
          await SharedPreferences.getInstance(),
        );
        await _pump(
          tester,
          themeId,
          level,
          ProjectsCenterScreen(
            connection: _connection(),
            connectionManager: manager,
            gateway: Pj1215FakeProjectsGateway.sample(),
          ),
        );
        expect(_glassOnScreen(tester), isEmpty);
      });

      testWidgets('cajón abierto', (tester) async {
        final manager = await ConnectionManager.create(
          await SharedPreferences.getInstance(),
        );
        final scaffold = GlobalKey<ScaffoldState>();
        await _pump(
          tester,
          themeId,
          level,
          Scaffold(
            key: scaffold,
            drawer: HermesDrawer(
              connection: _connection(),
              connManager: manager,
              current: DrawerSection.home,
              recentSessionsClientFactory: (saved) => testApiClient(
                baseUrl: saved.baseUrl,
                httpClient: MockClient(
                  (request) async => http.Response(
                    '{"sessions": [], "total": 0}',
                    200,
                    headers: {'content-type': 'application/json'},
                  ),
                ),
              ),
            ),
            body: const SizedBox.expand(),
          ),
        );
        scaffold.currentState!.openDrawer();
        await _settle(tester);
        expect(find.byType(HermesDrawer), findsOneWidget);
        expect(_glassOnScreen(tester), isEmpty);
      });

      testWidgets('Ajustes › Dock: las miniaturas pintan las sombras del '
          'dock real (ninguna)', (tester) async {
        await _pump(tester, themeId, level, const DockSettingsScreen());
        expect(_glassOnScreen(tester), isEmpty);
        // La vista previa es el dock real (resolveDockVisual, sin sombras en
        // sólido): una miniatura con sombra ya no se parece a lo que elige.
        // Están en «Estilo», al final: se baja hasta ellas.
        final swatches = find.byWidgetPredicate(
          (w) => '${w.runtimeType}' == '_StyleSwatch',
        );
        await tester.drag(
          find.byType(Scrollable).first,
          const Offset(0, -3000),
        );
        await _settle(tester);
        expect(swatches, findsWidgets);
        expect(_glassOnScreen(tester), isEmpty, reason: 'en «Estilo»');
        final shadows = [
          for (final box in tester.widgetList<DecoratedBox>(
            find.descendant(of: swatches, matching: find.byType(DecoratedBox)),
          ))
            if (box.decoration is BoxDecoration)
              ...?(box.decoration as BoxDecoration).boxShadow?.map(
                (s) => 'blur ${s.blurRadius.toStringAsFixed(1)}',
              ),
        ];
        expect(shadows, isEmpty);
      });

      testWidgets('raíl a 630 dp', (tester) async {
        final manager = await ConnectionManager.create(
          await SharedPreferences.getInstance(),
        );
        await _pump(
          tester,
          themeId,
          level,
          Scaffold(
            body: GeneralDockShell(
              connection: _connection(),
              connManager: manager,
              gestureTab: GestureDockTab.home,
              body: const SizedBox.expand(),
            ),
          ),
          size: const Size(630, 900),
        );
        expect(_glassOnScreen(tester), isEmpty);
      });

      testWidgets('paleta de menciones: sin sombra, con la línea del chrome', (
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
        ]);
        await _pump(
          tester,
          themeId,
          level,
          Scaffold(
            body: Column(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                ChatMentionPalette(
                  controller: controller,
                  focusNode: focus,
                  connectionId: 'local',
                  profile: 'default',
                  roster: roster,
                ),
                TextField(controller: controller, focusNode: focus),
              ],
            ),
          ),
        );
        await tester.tap(find.byType(TextField));
        await tester.enterText(find.byType(TextField), '@b');
        await tester.pump();
        final palette = find.byKey(const ValueKey('chat-mention-palette'));
        expect(palette, findsOneWidget);
        expect(_glassOnScreen(tester), isEmpty);
        // Sin sombra, la línea del chrome la recorta de la página, como a
        // los menús.
        final box =
            tester.widget<Container>(palette).decoration! as BoxDecoration;
        expect(
          (box.border as Border?)?.top.color,
          HermesChrome.ofContext(tester.element(palette)).line,
        );
      });

      testWidgets('piezas: pila de imágenes, barra de selección, avisos, '
          'grupo, panel y tamaño del tablero', (tester) async {
        await _pump(
          tester,
          themeId,
          level,
          _page(
            SingleChildScrollView(
              child: Column(
                children: [
                  StackedImageCards(
                    onOpenGallery: (_, _) {},
                    children: const [
                      SizedBox(width: 200, height: 200),
                      SizedBox(width: 200, height: 200),
                    ],
                  ),
                  KanbanSelectionBar(
                    count: 2,
                    onMove: () {},
                    onAssign: () {},
                    onArchive: () {},
                    onDelete: () {},
                    onClose: () {},
                  ),
                  const HermesInfoBanner('Aviso informativo'),
                  const FeatureDependencyNotice(
                    noticeId: 'l3b',
                    kind: FeatureDependencyKind.gateway,
                    title: 'Falta el gateway',
                    message: 'Instálalo para usar esto.',
                  ),
                  const HermesGroup(children: [ListTile(title: Text('Fila'))]),
                  const HermesPanel(child: SizedBox(height: 40)),
                  HomeSizeControl(
                    id: 'l3b',
                    sizes: HomeWidgetSize.values,
                    selected: HomeWidgetSize.small,
                    fits: (_) => true,
                    onChanged: (_) {},
                  ),
                ],
              ),
            ),
          ),
        );
        expect(find.byType(HermesInfoBanner), findsOneWidget);
        expect(_glassOnScreen(tester), isEmpty);
        // Sin sombra, la barra de selección flota sobre el tablero recortada
        // por la línea del chrome.
        final bar = find.byKey(const ValueKey('kanban-selection-bar'));
        final shape = tester.widget<Material>(bar).shape as OutlinedBorder?;
        expect(
          shape?.side.color,
          HermesChrome.ofContext(tester.element(bar)).line,
        );
      });

      if (level == GlassLevel.off && themeId == 'console-light') {
        testWidgets('grupo y panel sin cristal en página clara: contorno en '
            'vez de la sombra ancha', (tester) async {
          await _pump(
            tester,
            themeId,
            level,
            _page(
              const Column(
                children: [
                  HermesGroup(children: [ListTile(title: Text('Fila'))]),
                  HermesPanel(child: SizedBox(height: 40)),
                ],
              ),
            ),
          );
          for (final type in [HermesGroup, HermesPanel]) {
            final box = tester
                .widgetList<Container>(
                  find.descendant(
                    of: find.byType(type),
                    matching: find.byType(Container),
                  ),
                )
                .map((c) => c.decoration)
                .whereType<BoxDecoration>()
                .firstWhere((d) => d.color != null);
            expect(box.border, isNotNull, reason: '$type: contorno');
            expect(_blurs(box.boxShadow), isEmpty, reason: '$type');
          }
        });
      }

      testWidgets('botones flotantes (FAB) del tema: sin sombra de elevación '
          'en ningún estado; tarjeta y botón elevado, tampoco', (tester) async {
        await _pump(
          tester,
          themeId,
          level,
          _page(
            Column(
              children: [
                FloatingActionButton(
                  onPressed: () {},
                  child: const Icon(Icons.add),
                ),
                FloatingActionButton.small(
                  onPressed: () {},
                  child: const Icon(Icons.add),
                ),
                FloatingActionButton.extended(
                  onPressed: () {},
                  icon: const Icon(Icons.add),
                  label: const Text('Nueva sesión'),
                ),
                const Card(child: SizedBox(width: 120, height: 40)),
                ElevatedButton(onPressed: () {}, child: const Text('Elevado')),
              ],
            ),
          ),
        );
        expect(_glassOnScreen(tester), isEmpty);
        // En reposo no basta: al pasar por encima, con el foco o pulsado,
        // Material 3 sube el FAB a 6–8 con la sombra negra del tema.
        final fab = Theme.of(
          tester.element(find.byType(Column).first),
        ).floatingActionButtonTheme;
        expect([
          fab.elevation,
          fab.focusElevation,
          fab.hoverElevation,
          fab.highlightElevation,
          fab.disabledElevation,
        ], everyElement(0));
      });

      testWidgets('menú, desplegable y SnackBar del tema', (tester) async {
        await _pump(
          tester,
          themeId,
          level,
          Builder(
            builder: (context) => _page(
              Column(
                children: [
                  PopupMenuButton<int>(
                    key: const ValueKey('l3b-menu'),
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 1, child: Text('Uno')),
                    ],
                  ),
                  TextButton(
                    key: const ValueKey('l3b-snack'),
                    onPressed: () => ScaffoldMessenger.of(
                      context,
                    ).showSnackBar(const SnackBar(content: Text('Hecho'))),
                    child: const Text('Aviso'),
                  ),
                  const DropdownMenu<int>(
                    key: ValueKey('l3b-dropdown'),
                    dropdownMenuEntries: [
                      DropdownMenuEntry(value: 1, label: 'Uno'),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.tap(find.byKey(const ValueKey('l3b-snack')));
        await tester.pump(const Duration(milliseconds: 600));
        await tester.tap(find.byKey(const ValueKey('l3b-menu')));
        await tester.pump(const Duration(milliseconds: 600));
        expect(_glassOnScreen(tester), isEmpty, reason: 'menú y SnackBar');
        await tester.tapAt(const Offset(5, 5));
        await tester.pump(const Duration(milliseconds: 600));
        await tester.tap(find.byKey(const ValueKey('l3b-dropdown')));
        await tester.pump(const Duration(milliseconds: 600));
        expect(_glassOnScreen(tester), isEmpty, reason: 'desplegable');
      });
    });
  }
}
