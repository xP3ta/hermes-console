// Fixtures of the projects tests that need the bots of a Hermes: a source
// whose reads the test controls, and one project shared by two bots. Since
// v57 the centre reads only the roster from it (the new-worktree bot pick);
// a read of every bot's tree is recorded so a test can prove none is made.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/project_tree_all.dart';
import 'package:hermes_android/core/screens/projects_center_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/desktop_control_gateway.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/utils/byte_bounded_lru_cache.dart';
import 'package:hermes_android/core/widgets/projects/projects_all_bots.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

const proj150Folder = '/home/demo/shared';

Map<String, dynamic> proj150Session(String id, String profile, String title) => {
  'id': id,
  'title': title,
  'profile': profile,
  'last_active': DateTime.now().millisecondsSinceEpoch / 1000 - 60,
  'message_count': 3,
};

/// One folder, two bots: alice owns a thread in the trunk, bob one in a
/// worktree-less trunk too.
Map<String, dynamic> proj150Project({String label = 'Compartido'}) => {
  'id': 'p_shared',
  'mergeKey': proj150Folder,
  'label': label,
  'path': proj150Folder,
  'isAuto': false,
  'sessionCount': 2,
  'lastActive': DateTime.now().millisecondsSinceEpoch / 1000 - 60,
  'previewSessions': [
    proj150Session('s_alice', 'alice', 'Hilo de Alice'),
    proj150Session('s_bob', 'bob', 'Hilo de Bob'),
  ],
  'repos': [
    {
      'id': proj150Folder,
      'label': 'shared',
      'path': proj150Folder,
      'sessionCount': 2,
      'groups': [
        {
          'id': '$proj150Folder::branch::main',
          'label': 'main',
          'path': proj150Folder,
          'isMain': true,
          'totalCount': 2,
          'sessions': [
            proj150Session('s_alice', 'alice', 'Hilo de Alice'),
            proj150Session('s_bob', 'bob', 'Hilo de Bob'),
          ],
        },
      ],
    },
  ],
};

AllProfilesProjectTree proj150Tree({
  String label = 'Compartido',
  List<Map<String, dynamic>> errors = const [],
}) => AllProfilesProjectTree.fromJson({
  'projects': [proj150Project(label: label)],
  'scoped_session_ids': ['s_alice', 's_bob'],
  'errors': errors,
});

const proj150Bots = [ProjectBot('alice', 'Alice'), ProjectBot('bob', 'Bob')];

/// A source the test drives: every read is recorded and answered by
/// [onRead]; [changes] pushes `projects.changed`.
final class Proj150Source {
  final List<int> readLimits = [];
  final StreamController<void> changes = StreamController<void>.broadcast();
  Future<AllProfilesProjectTree> Function(int call) onRead = (_) async =>
      proj150Tree();
  List<ProjectBot> bots = proj150Bots;

  ProjectsAllBotsSource get source => ProjectsAllBotsSource(
    read: ({int previewLimit = 3}) {
      readLimits.add(previewLimit);
      return onRead(readLimits.length);
    },
    bots: () async => bots,
    changes: () => changes.stream,
  );
}

final class Proj150Harness {
  final List<ProjectChatRequest> launched = [];
  late ConnectionManager manager;
}

Future<Proj150Harness> proj150Pump(
  WidgetTester tester, {
  required HermesDesktopControlGateway gateway,
  required ProjectsAllBotsSource source,
  Map<String, Object> prefs = const {},
}) async {
  PrivateRenderCaches.clearAll();
  SharedPreferences.setMockInitialValues(prefs);
  final harness = Proj150Harness()
    ..manager = await ConnectionManager.create(
      await SharedPreferences.getInstance(),
    );
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('es'),
      localizationsDelegates: Strings.localizationsDelegates,
      supportedLocales: Strings.supportedLocales,
      theme: AppTheme.fromId('dark'),
      home: ProjectsCenterScreen(
        connection: SavedConnection(
          id: 'proj150',
          label: 'Hermes QA',
          host: '127.0.0.1',
          port: 8642,
          apiKey: 'k',
        ),
        connectionManager: harness.manager,
        gateway: gateway,
        allBotsSource: source,
        chatLauncher: (_, request) => harness.launched.add(request),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return harness;
}
