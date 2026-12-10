// Capturas de la lista de Conversaciones v3 (estilo T3) a 390 y 630 dp, con
// texto normal y al 200 %, con las fuentes reales y el tema ambiente de la
// app (cristal), como las de «Novedades». Sin `LISTA_SHOTS` solo comprueba
// que se pinta sin errores; con `LISTA_SHOTS=<dir>` deja los PNG allí.
// Datos sintéticos, con fechas relativas a ahora.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_clock.dart';
import 'package:hermes_android/core/design/ambient_backdrop.dart';
import 'package:hermes_android/core/models/desktop_active_session.dart';
import 'package:hermes_android/core/models/desktop_control_center.dart';
import 'package:hermes_android/core/models/session.dart';
import 'package:hermes_android/core/models/session_live_status.dart';
import 'package:hermes_android/core/screens/session_list_screen.dart';
import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/services/global_activity_aggregate.dart';
import 'package:hermes_android/core/services/session_archive.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/theme/glass_look.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/a11y_main_screen_harness.dart'
    show
        A11yApiClient,
        a11yConnection,
        clearA11yPlatformMocks,
        createA11yManager,
        installA11yPlatformMocks;
import 'support/design_shots.dart' show loadDesignFonts;
import 'support/l11_hilo_support.dart' show l11Ago, l11Row;

const _shotKey = ValueKey('lista-v3-shot');

String _dir() {
  const defined = String.fromEnvironment('LISTA_SHOTS');
  return defined.isNotEmpty
      ? defined
      : (Platform.environment['LISTA_SHOTS'] ?? '');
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

/// The maqueta's list: three pinned (two at work, one unread), and today
/// one unread, one read, one at work and one with no read datum; then
/// yesterday's.
List<Session> _sessions() => [
  l11Row('pin-cj', 'Crear Juego', const Duration(minutes: 2)),
  l11Row(
    'pin-rc',
    'Revisar y corregir issues y PR de Console',
    const Duration(minutes: 6),
    cwd: '/home/demo/hermes-console',
  ),
  l11Row(
    'pin-ph',
    'Crear panel Home',
    const Duration(minutes: 20),
    unread: true,
  ),
  l11Row(
    'tm',
    'Texto de 400 palabras sobre las mareas',
    const Duration(minutes: 3),
    unread: true,
  ),
  l11Row(
    'q3',
    'QA 233: seis líneas LINEA 1 a LINEA 6',
    const Duration(minutes: 18),
    unread: false,
  ).copyWith(lastReadAt: l11Ago(const Duration(minutes: 15))),
  l11Row('in', 'Importar notas de cocina', const Duration(minutes: 12)),
  l11Row(
    'tf',
    'Texto de 3000 palabras sobre el clima',
    const Duration(minutes: 53),
    unread: false,
  ).copyWith(lastReadAt: l11Ago(const Duration(minutes: 40))),
  l11Row(
    'ay',
    'Resumen de la reunión de ayer',
    const Duration(days: 1, hours: 2),
    unread: false,
  ).copyWith(lastReadAt: l11Ago(const Duration(hours: 20))),
];

const _working = {'pin-cj', 'pin-rc', 'in'};

/// The chats at work with a client on this device and their turn's age,
/// as the maqueta's («2:14», «1:02:40»). «in» works on another surface:
/// no start here, the ring alone.
const _turnAges = {
  'pin-cj': Duration(minutes: 2, seconds: 14),
  'pin-rc': Duration(hours: 1, minutes: 2, seconds: 40),
};

/// The chats' clients, each turn seeded with its start.
ActiveChatService _activeChats(DateTime now) {
  final chats = ActiveChatService();
  for (final entry in _turnAges.entries) {
    chats
        .attach(
          connection: a11yConnection,
          sessionId: entry.key,
          sessionTitle: entry.key,
          api: A11yApiClient(sessions: const []),
        )
        .seedProvisionalLiveStatus(
          const SessionLiveStatus(phase: SessionLivePhase.working),
          turnStartedAt: now.subtract(entry.value),
        );
  }
  return chats;
}

Future<void> _pump(
  WidgetTester tester,
  Size size, {
  String themeId = 'console',
  double textScale = 1,
}) async {
  await _loadFonts();
  addTearDown(clearA11yPlatformMocks);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.view.padding = const FakeViewPadding(top: 36, bottom: 24);
  tester.view.viewPadding = const FakeViewPadding(top: 36, bottom: 24);
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  installA11yPlatformMocks();
  // A still clock: the times on the shots are the maqueta's.
  final now = DateTime.now();
  debugWorkNow = () => now;
  addTearDown(() => debugWorkNow = DateTime.now);
  final manager = await createA11yManager();
  final aggregate = GlobalActivityAggregate.inMemory(
    now: () => tester.binding.clock.now(),
  );
  addTearDown(aggregate.dispose);
  await tester.pumpWidget(
    RepaintBoundary(
      key: _shotKey,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: const Locale('es'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        theme: hermesAmbientTheme(AppTheme.fromId(themeId)),
        builder: (context, child) => GlassLookScope(
          prefs: GlassLookPrefs.shared,
          child: HermesAmbientBackdrop(child: child!),
        ),
        home: SessionListScreen(
          connection: a11yConnection,
          connManager: manager,
          clientOverride: A11yApiClient(sessions: _sessions()),
          eventStreamOverride: const Stream.empty(),
          globalActivityOverride: aggregate,
          activeChatsOverride: _activeChats(now),
          activeSessionListLoader: () async => DesktopActiveSessionList(
            sessions: [
              for (final id in _working)
                DesktopActiveSession(
                  runtimeSessionId: 'rt-$id',
                  storedSessionId: id,
                  status: 'working',
                ),
            ],
          ),
          agentCenterSnapshotLoader: (_) async =>
              const AgentCenterSnapshot(snapshots: [], processes: []),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  final archive = SessionArchive.loadSync(
    await SharedPreferences.getInstance(),
    a11yConnection.id,
  );
  for (final id in ['pin-cj', 'pin-rc', 'pin-ph']) {
    await archive.pin(id);
  }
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

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  for (final width in [390.0, 630.0]) {
    for (final scale in [1.0, 2.0]) {
      final tag = '${width.toInt()}${scale == 1 ? '' : '-texto200'}';
      testWidgets('lista v3 $tag', (tester) async {
        await _pump(tester, Size(width, 844), textScale: scale);
        await _shot(tester, 'lista-$tag');
        await _unmount(tester);
      });
    }
  }

  testWidgets('lista v3 390 claro', (tester) async {
    await _pump(tester, const Size(390, 844), themeId: 'console-light');
    await _shot(tester, 'lista-390-claro');
    await _unmount(tester);
  });

  testWidgets('la píldora elegida se distingue de las otras sobre el cristal', (
    tester,
  ) async {
    await _pump(tester, const Size(390, 844));
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(_shotKey),
    );
    // The pill's own ground: just inside its left edge, before the text.
    Offset ground(String key) {
      final pill = tester.getRect(find.byKey(ValueKey(key)));
      final ink = find.descendant(
        of: find.byKey(ValueKey(key)),
        matching: find.byType(DecoratedBox),
      );
      final box = tester.getRect(ink.first);
      expect(box.height, lessThan(pill.height), reason: key);
      return Offset(box.left + 5, box.center.dy);
    }

    final on = ground('session-quick-all');
    final off = ground('session-quick-unread');
    final pixels = await tester.runAsync(() async {
      final image = await boundary.toImage();
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final width = image.width;
      image.dispose();
      List<int> at(Offset p) {
        final i = (p.dy.round() * width + p.dx.round()) * 4;
        return [for (var c = 0; c < 3; c++) data!.getUint8(i + c)];
      }

      return (at(on), at(off));
    });
    final (chosen, other) = pixels!;
    final apart = [
      for (var c = 0; c < 3; c++) (chosen[c] - other[c]).abs(),
    ].reduce((a, b) => a > b ? a : b);
    expect(
      apart,
      greaterThanOrEqualTo(24),
      reason: 'chosen $chosen, other $other',
    );
    await _unmount(tester);
  });

  testWidgets('lista v3 390 filtro Sin leer', (tester) async {
    await _pump(tester, const Size(390, 844));
    await tester.tap(find.byKey(const ValueKey('session-quick-unread')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await _shot(tester, 'lista-390-filtro-sin-leer');
    await _unmount(tester);
  });
}
