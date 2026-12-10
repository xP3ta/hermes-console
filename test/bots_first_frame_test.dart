// Abrir al instante (el propietario, 8 dic) y Bots. Lo que se ve en Bots (aprobaciones,
// salas, quién trabaja) es a propósito solo de memoria (MissionSnapshotCache:
// «a killed process starts from a real read again»). Pero la primera
// apertura tras arrancar ya no espera en «Cargando»: pinta los nombres del
// último roster leído (ScreenSnapshots, sellado, por instancia y perfil),
// sin estado, sin salas y sin acciones, y la lectura real lo sustituye. Sin
// estado: cada bot diría «Libre» sin pruebas (dots_home_view.dart:492).
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/agent_profile.dart';
import 'package:hermes_android/core/models/kanban.dart';
import 'package:hermes_android/core/models/mission_control.dart';
import 'package:hermes_android/core/screens/mission_control_screen.dart';
import 'package:hermes_android/core/services/bot_roster_cache.dart';
import 'package:hermes_android/core/services/bot_roster_store.dart';
import 'package:hermes_android/core/services/cold_start_store.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/screen_snapshots.dart';
import 'package:hermes_android/core/services/mission_snapshot_cache.dart';
import 'package:hermes_android/core/services/mission_control_repository.dart';
import 'package:flutter/material.dart';

import 'cs1215_cold_start_store_test.dart' show MemoryColdStartStorage;
import 'support/bot_roster_fakes.dart';
import 'support/fake_bot_chat_title_lookup.dart';

/// Each load waits until the test answers it.
final class _HeldSource implements MissionControlDataSource {
  final loads = <Completer<MissionBackendSnapshot>>[];

  @override
  Future<MissionBackendSnapshot> load() {
    final answer = Completer<MissionBackendSnapshot>();
    loads.add(answer);
    return answer.future;
  }

  @override
  Stream<KanbanEvent>? watchKanban({required int since}) => null;

  @override
  void close() {}
}

Finder _bot(String name) =>
    inPane('B', find.byKey(ValueKey('mission-bot-row-$name')));

Finder _kept(String name) =>
    inPane('B', find.byKey(ValueKey('mission-kept-bot-$name')));

void main() {
  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => null);
  });
  tearDown(() {
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  MissionBackendSnapshot read(List<String> names) => MissionBackendSnapshot(
    profiles: [
      for (final name in names)
        AgentProfile(name: name, isDefault: name == 'default'),
    ],
    board: const KanbanBoard(columns: []),
    profilesCapability: MissionCapabilityState.available,
    sessionsCapability: MissionCapabilityState.available,
    kanbanCapability: MissionCapabilityState.available,
    loadedAt: DateTime.fromMillisecondsSinceEpoch(120000),
  );

  Widget screen(
    ConnectionManager connManager,
    _HeldSource source, {
    SavedConnection? at,
  }) => panes([
    (
      'B',
      MissionControlScreen(
        connection: at ?? connection,
        connManager: connManager,
        dataSource: source,
        // A relaunched process: nothing of Bots in memory.
        snapshotCache: MissionSnapshotCache(),
        rosterRegistry: BotRosterRegistry(),
        botChatTitleLookup: FakeBotChatTitleLookup(),
      ),
    ),
  ]);

  /// An opening whose read landed, then a relaunch over the same disk,
  /// warmed as launch does.
  Future<ConnectionManager> readThenRelaunch(
    WidgetTester tester,
    MemoryColdStartStorage disk,
  ) async {
    final connManager = await manager();
    ScreenSnapshots.store = ColdStartStore(storage: disk);
    final first = _HeldSource();
    await tester.pumpWidget(screen(connManager, first));
    first.loads.single.complete(read(['default', 'ops']));
    await tester.pump();
    await tester.pump();
    expect(_bot('ops'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    ScreenSnapshots.store = ColdStartStore(storage: disk);
    unawaited(
      ScreenSnapshots.store!.warmScreens(
        connectionId: connection.id,
        profile: connManager.activeProfileFor(connection.id),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    return connManager;
  }

  tearDown(() => ScreenSnapshots.store = null);

  testWidgets('Bots tras arrancar: el primer frame pinta los nombres del '
      'último roster leído, sin «Cargando» y sin estado; la lectura lo '
      'sustituye', (tester) async {
    useWideView(tester);
    final connManager = await readThenRelaunch(
      tester,
      MemoryColdStartStorage(),
    );
    final source = _HeldSource();
    await tester.pumpWidget(screen(connManager, source));
    expect(inPane('B', find.text('Loading profiles…')), findsNothing);
    expect(_kept('ops'), findsOneWidget);
    // Kept names only: no live rows (no status, no actions) yet.
    expect(_bot('ops'), findsNothing);
    expect(source.loads, hasLength(1));

    source.loads.single.complete(read(['default', 'ops', 'qa']));
    await tester.pump();
    await tester.pump();
    expect(_kept('ops'), findsNothing);
    expect(_bot('ops'), findsOneWidget);
    expect(_bot('qa'), findsOneWidget);
  });

  testWidgets('Bots: si la primera lectura falla, se ve como antes: lo '
      'guardado no prueba que el servidor responda', (tester) async {
    useWideView(tester);
    final connManager = await readThenRelaunch(
      tester,
      MemoryColdStartStorage(),
    );
    final source = _HeldSource();
    await tester.pumpWidget(screen(connManager, source));
    expect(_kept('ops'), findsOneWidget);
    source.loads.single.completeError(StateError('synthetic: server down'));
    await tester.pump();
    await tester.pump();
    expect(_kept('ops'), findsNothing);
    expect(
      inPane('B', find.textContaining('Hermes is unavailable')),
      findsOneWidget,
    );
  });

  testWidgets('Bots: no cruza, el roster guardado de otro perfil o de otra '
      'instancia no se pinta', (tester) async {
    useWideView(tester);
    final disk = MemoryColdStartStorage();
    final connManager = await readThenRelaunch(tester, disk);

    // Another profile of the same instance.
    await connManager.setActiveProfile(connection.id, 'research');
    final other = _HeldSource();
    await tester.pumpWidget(screen(connManager, other));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(_kept('ops'), findsNothing);
    expect(inPane('B', find.text('Loading profiles…')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());

    // Another instance.
    await connManager.setActiveProfile(connection.id, 'default');
    final elsewhere = SavedConnection(
      id: 'otra',
      label: 'QA',
      host: 'hermes.local',
      port: 8642,
      apiKey: 'k',
      useHttps: true,
    );
    final third = _HeldSource();
    await tester.pumpWidget(screen(connManager, third, at: elsewhere));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(_kept('ops'), findsNothing);
    expect(inPane('B', find.text('Loading profiles…')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());

    // Its own instance and profile: painted.
    final own = _HeldSource();
    await tester.pumpWidget(screen(connManager, own));
    expect(_kept('ops'), findsOneWidget);
  });

  test('el roster guardado no cruza de instancia ni de dirección', () async {
    final connManager = await manager();
    final prefs = connManager.prefs;
    final cache = BotRosterCache(prefs);
    await cache.write(connection, [const AgentProfile(name: 'ops')]);
    expect(cache.read(connection).map((p) => p.name), ['ops']);
    // Another instance (saved connection) reads nothing of it.
    final other = SavedConnection(
      id: 'otra',
      label: 'QA',
      host: 'hermes.local',
      port: 8642,
      apiKey: 'k',
      useHttps: true,
    );
    expect(cache.read(other), isEmpty);
    // The same saved connection pointed elsewhere reads nothing of it.
    final moved = SavedConnection(
      id: connection.id,
      label: 'QA',
      host: 'otro.local',
      port: 8642,
      apiKey: 'k',
      useHttps: true,
    );
    expect(cache.read(moved), isEmpty);
  });
}
