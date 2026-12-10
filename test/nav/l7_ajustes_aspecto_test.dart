// L7 · Ajustes ordenados: UN «Aspecto» (temas, fuente, fondo, dock,
// mascotas y personajes, háptica), cada ajuste con UN control, cada pantalla
// abierta desde UNA fila, lo de chat y voz juntos, el recorrido en Ayuda, y
// todo lo que había sigue alcanzable. Sin «Look & Feel» suelto en español.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/app_settings_screen.dart';
import 'package:hermes_android/core/screens/characters/character_studio_screen.dart';
import 'package:hermes_android/core/screens/companion/mascotas_screen.dart';
import 'package:hermes_android/core/screens/gesture_dock_settings_screen.dart';
import 'package:hermes_android/core/screens/guided_tours_screen.dart';
import 'package:hermes_android/core/screens/look_feel_screen.dart';
import 'package:hermes_android/core/screens/settings_screen.dart';
import 'package:hermes_android/core/screens/themes_screen.dart';
import 'package:hermes_android/core/screens/tools_hub_screen.dart';
import 'package:hermes_android/core/screens/voice_settings_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/ssh_profile_presence.dart';
import 'package:hermes_android/core/settings/settings_sections.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import '../support/nav_harness.dart';

Future<ConnectionManager> _pumpHub(WidgetTester tester) async {
  navView(tester, size: const Size(390, 2400));
  final manager = await navManager();
  await tester.pumpWidget(
    navApp(
      AppSettingsScreen(connection: navConnection(), connManager: manager),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  return manager;
}

List<HermesToolDestination> _rows(WidgetTester tester) =>
    tester.widget<ToolsHubScreen>(find.byType(ToolsHubScreen)).destinations;

Widget _built(WidgetTester tester, String id) => _rows(tester)
    .singleWhere((d) => d.id == id)
    .builder(tester.element(find.byType(ToolsHubScreen)));

Strings _strings(WidgetTester tester) =>
    Strings.of(tester.element(find.byType(ToolsHubScreen)));

/// What a hub row opens, as a name two rows must not share.
String _screenOf(Widget w) => w is SettingsSectionScreen
    ? 'SettingsSectionScreen(${w.section.name})'
    : w.runtimeType.toString();

/// Every setting of «Aspecto» and the controls that change it. Two finders
/// for one setting are the duplicates this lane removes (the font picker and
/// «Animar bots» lived in both «Look & Feel» and the old Aspecto section).
Map<String, List<Finder>> _controls(Strings s) => {
  'modo claro/oscuro': [find.byKey(const ValueKey('lfl-appearance'))],
  'acento': [find.byKey(const ValueKey('lfl-accent-custom'))],
  'temas (catálogo)': [find.byKey(const ValueKey('lfl-more-themes'))],
  'fuente': [
    find.byKey(const ValueKey('lfl-font-system')),
    find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('settings-font-'),
    ),
  ],
  'fondo del chat': [find.byKey(const ValueKey('settings-chat-wallpaper'))],
  'usar dock': [find.byKey(const ValueKey('settings-use-dock'))],
  'dock': [find.byKey(const ValueKey('settings-dock'))],
  'mascotas': [find.byKey(const ValueKey('lfl-pets'))],
  'personajes': [find.byKey(const ValueKey('settings-characters'))],
  'animar bots': [
    find.byKey(const ValueKey('lfl-animate-bots')),
    find.byKey(const ValueKey('settings-animate-bots')),
  ],
  'háptica': [find.byKey(const ValueKey('lfl-haptics'))],
  'menú deslizando': [find.byKey(const ValueKey('lfl-drawer-swipe'))],
  'idioma': [find.text(s.setLanguage)],
  'nombre de la cabecera': [find.text(s.setHeaderTitle)],
  'abrir Bots al iniciar': [
    find.byKey(const ValueKey('settings-startup-bots')),
  ],
};

/// Mounts [screen] alone, tall enough that every row of it is built.
Future<void> _pumpScreen(WidgetTester tester, Widget screen) async {
  navView(tester, size: const Size(390, 6000));
  await tester.pumpWidget(navApp(screen));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SshProfilePresence.instance.value = false);

  testWidgets('un solo grupo «Aspecto», con una sola fila', (tester) async {
    await _pumpHub(tester);
    final s = _strings(tester);
    final look = [
      for (final row in _rows(tester))
        if (row.group == s.navGroupLook) row.id,
    ];
    expect(look, ['appearance'], reason: 'filas del grupo Aspecto');
    expect(
      _rows(tester).singleWhere((d) => d.id == 'appearance').label,
      s.navGroupLook,
      reason: 'la fila se llama como su grupo y su pantalla: «Aspecto»',
    );
    // Each group is one block: no group comes back after another one.
    final groups = [for (final row in _rows(tester)) row.group];
    final blocks = <String>[];
    for (final group in groups) {
      if (blocks.isEmpty || blocks.last != group) blocks.add(group);
    }
    expect(blocks, blocks.toSet().toList(), reason: 'grupos partidos');
  });

  testWidgets('ninguna pantalla se abre desde dos filas de Ajustes', (
    tester,
  ) async {
    await _pumpHub(tester);
    final byScreen = <String, List<String>>{};
    for (final row in _rows(tester)) {
      byScreen
          .putIfAbsent(_screenOf(_built(tester, row.id)), () => [])
          .add(row.id);
    }
    byScreen.removeWhere((_, ids) => ids.length < 2);
    expect(byScreen, isEmpty, reason: 'pantalla → filas que la abren');
  });

  testWidgets('chat y voz van juntos, fuera de Aspecto y de Avisos; el '
      'recorrido guiado está en Ayuda', (tester) async {
    await _pumpHub(tester);
    final s = _strings(tester);
    String groupOf(String id) =>
        _rows(tester).singleWhere((d) => d.id == id).group;
    expect(groupOf('chat'), groupOf('voice-app'));
    expect(groupOf('chat'), isNot(anyOf(s.navGroupLook, s.navGroupAlerts)));
    expect(_screenOf(_built(tester, 'chat')), 'SettingsSectionScreen(chat)');
    expect(_built(tester, 'voice-app'), isA<VoiceSettingsScreen>());
    final tour = _rows(tester).where((d) => d.id == 'tour').toList();
    expect(tour.map((d) => d.group), [s.navGroupHelp]);
    expect(_built(tester, 'tour'), isA<GuidedToursScreen>());
  });

  testWidgets('cada ajuste de Aspecto tiene UN control en todo Ajustes', (
    tester,
  ) async {
    final manager = await _pumpHub(tester);
    final s = _strings(tester);
    final controls = _controls(s);
    // Every screen a hub row opens that holds settings of its own (a
    // section's cards or the Aspecto screen), plus the deep link's.
    final screens = <String, Widget>{
      for (final row in _rows(tester))
        if (_built(tester, row.id) case final w
            when w is SettingsSectionScreen || w is LookFeelScreen)
          row.id: w,
      'deep-link(appearance)': settingsSectionScreen(
        section: SettingsSection.appearance,
        connection: navConnection(),
        connManager: manager,
      ),
    };
    final hubIds = screens.keys.where((id) => !id.startsWith('deep-link'));
    final counts = {for (final name in controls.keys) name: 0};
    final where = {for (final name in controls.keys) name: <String>[]};
    for (final id in hubIds) {
      await _pumpScreen(tester, screens[id]!);
      for (final MapEntry(key: name, value: finders) in controls.entries) {
        for (final finder in finders) {
          if (finder.evaluate().isNotEmpty) {
            counts[name] = counts[name]! + 1;
            where[name]!.add(id);
          }
        }
      }
    }
    expect(
      {
        for (final e in counts.entries)
          if (e.value != 1) e.key: '${e.value} (${where[e.key]!.join(', ')})',
      },
      isEmpty,
      reason: 'ajuste → controles encontrados ≠ 1 (filas que los muestran)',
    );

    // The deep link to Aspecto ends on the same screen as the row.
    expect(
      _screenOf(screens['deep-link(appearance)']!),
      _screenOf(screens['appearance']!),
    );
  });

  testWidgets('desde Aspecto se llega a temas, mascotas, dock y personajes', (
    tester,
  ) async {
    final manager = await navManager();
    final targets = <String, Finder>{
      'lfl-more-themes': find.byType(ThemesScreen),
      'lfl-pets': find.byType(MascotasScreen),
      'settings-dock': find.byType(GestureDockSettingsScreen),
      'settings-characters': find.byType(CharacterStudioScreen),
    };
    final reached = <String, bool>{};
    for (final MapEntry(key: key, value: screen) in targets.entries) {
      navView(tester, size: const Size(390, 6000));
      // A fresh app each time: the same MaterialApp would keep the route
      // the previous tap pushed on top.
      await tester.pumpWidget(
        KeyedSubtree(
          key: ValueKey('reach-$key'),
          child: navApp(
            settingsSectionScreen(
              section: SettingsSection.appearance,
              connection: navConnection(),
              connManager: manager,
            ),
          ),
        ),
      );
      await tester.pump();
      final row = find.byKey(ValueKey(key));
      if (row.evaluate().isEmpty) {
        reached[key] = false;
        continue;
      }
      await tester.tap(row.first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      reached[key] = screen.evaluate().isNotEmpty;
    }
    expect(
      [
        for (final e in reached.entries)
          if (!e.value) e.key,
      ],
      isEmpty,
      reason: 'filas de Aspecto que no llevan a su pantalla',
    );
  });

  testWidgets('lo que tenía fila propia se sigue encontrando con la búsqueda '
      'de Ajustes', (tester) async {
    await _pumpHub(tester);
    final s = _strings(tester);
    // What a user typed to reach the rows L7 folds into others, and the row
    // that leads there now.
    final terms = <String, String>{
      s.cacheTitle: 'data',
      s.petScreenTitle: 'appearance',
      s.charactersTitle: 'appearance',
      s.setLanguage: 'appearance',
      s.dockSettingsTitle: 'appearance',
      s.themesTitle: 'appearance',
      // PR #243 y #244: los dos ajustes nuevos viven en Ajustes → Chat y se
      // encuentran por su nombre, como el resto de filas plegadas.
      s.linkOpenOutsideTitle: 'chat',
      s.slSwipeArchiveTitle: 'chat',
    };
    final lost = <String>[];
    for (final MapEntry(key: term, value: id) in terms.entries) {
      await tester.enterText(
        find.descendant(
          of: find.byType(ToolsHubScreen),
          matching: find.byType(TextField),
        ),
        term,
      );
      await tester.pump();
      if (find.byKey(ValueKey('tool-$id')).evaluate().isEmpty) {
        lost.add('$term → $id');
      }
    }
    expect(lost, isEmpty, reason: 'búsquedas que ya no llevan a su sitio');
  });

  testWidgets('en español no queda «Look & Feel» ni en Ajustes ni en Aspecto', (
    tester,
  ) async {
    final manager = await _pumpHub(tester);
    expect(find.text('Look & Feel'), findsNothing, reason: 'Ajustes');
    await _pumpScreen(
      tester,
      settingsSectionScreen(
        section: SettingsSection.appearance,
        connection: navConnection(),
        connManager: manager,
      ),
    );
    expect(
      find.textContaining('Look & Feel'),
      findsNothing,
      reason: 'pantalla Aspecto',
    );
  });
}
