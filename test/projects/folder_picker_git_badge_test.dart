// The server folder picker marks the folders that are a repository's root
// with their branch (git mock s1), as Desktop asks `/api/fs/git-root`; a
// plain folder has no badge.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/models/project_files.dart';
import 'package:hermes_android/core/services/desktop_control_gateway.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/projects/project_files_browser.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import '../support/pj1215_fake_projects_gateway.dart';

class _GitFolders extends Pc1215CreatingProjectsGateway
    implements HermesProjectFolderGitGateway {
  final Map<String, String> repoBranches = {};
  final List<String> asked = [];

  /// Holds every answer open until completed.
  Completer<void>? gate;
  int running = 0;
  int mostAtOnce = 0;

  /// The server has no `/api/fs/git-root`.
  bool gitRootMissing = false;

  @override
  Future<String?> projectFolderBranch(String folder) async {
    asked.add(folder);
    if (gitRootMissing) {
      throw const DesktopControlFailure(
        DesktopControlFailureKind.unsupported,
        code: 404,
      );
    }
    running++;
    if (running > mostAtOnce) mostAtOnce = running;
    await gate?.future;
    running--;
    return repoBranches[folder];
  }
}

List<ProjectFsEntry> _folders(int count) => [
  for (var i = 0; i < count; i++)
    ProjectFsEntry(name: 'd$i', path: '/srv/d$i', isDirectory: true),
];

Future<void> _openPicker(WidgetTester tester, _GitFolders gateway) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('es'),
      localizationsDelegates: Strings.localizationsDelegates,
      supportedLocales: Strings.supportedLocales,
      theme: AppTheme.fromId('dark'),
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => showServerFolderPicker(
            context,
            files: gateway,
            startPath: '/srv',
            failureText: (_) => 'x',
          ),
          child: const Text('go'),
        ),
      ),
    ),
  );
  await tester.tap(find.text('go'));
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Finder _chevronIn(String path) => find.descendant(
  of: find.byKey(ValueKey('pf1215-fs-entry-$path')),
  matching: find.byIcon(HIcons.chevron_right_rounded),
);

void main() {
  _more();
  testWidgets('a repository folder shows its branch, others nothing', (
    tester,
  ) async {
    final gateway = _GitFolders()
      ..folders['/srv'] = const [
        ProjectFsEntry(name: 'notas', path: '/srv/notas', isDirectory: true),
        ProjectFsEntry(name: 'tienda', path: '/srv/tienda', isDirectory: true),
        ProjectFsEntry(name: 'a.txt', path: '/srv/a.txt', isDirectory: false),
      ]
      ..repoBranches['/srv/tienda'] = 'main';
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        theme: AppTheme.fromId('dark'),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showServerFolderPicker(
              context,
              files: gateway,
              startPath: '/srv',
              failureText: (_) => 'x',
            ),
            child: const Text('go'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();

    expect(find.text('main'), findsOneWidget);
    final badge = find.byKey(const ValueKey('pf-git-badge-/srv/tienda'));
    expect(
      find.descendant(of: badge, matching: find.text('main')),
      findsOneWidget,
    );
    // Files are never asked; each folder once.
    expect(gateway.asked, unorderedEquals(['/srv/notas', '/srv/tienda']));
  });
}

void _more() {
  testWidgets('every folder keeps its chevron, badge or not', (tester) async {
    final gateway = _GitFolders()
      ..folders['/srv'] = const [
        ProjectFsEntry(name: 'notas', path: '/srv/notas', isDirectory: true),
        ProjectFsEntry(name: 'tienda', path: '/srv/tienda', isDirectory: true),
      ]
      ..repoBranches['/srv/tienda'] = 'main';
    await _openPicker(tester, gateway);
    await tester.pumpAndSettle();
    expect(find.text('main'), findsOneWidget);
    expect(_chevronIn('/srv/notas'), findsOneWidget);
    expect(_chevronIn('/srv/tienda'), findsOneWidget);
  });

  testWidgets('at most four branch reads run at once', (tester) async {
    final gateway = _GitFolders()
      ..folders['/srv'] = _folders(12)
      ..gate = Completer<void>();
    await _openPicker(tester, gateway);
    expect(gateway.asked, hasLength(4));
    expect(gateway.mostAtOnce, 4);
    gateway.gate!.complete();
    await tester.pumpAndSettle();
    expect(gateway.asked, hasLength(12));
  });

  testWidgets('no git-root route: the rest of the listing is not asked', (
    tester,
  ) async {
    final gateway = _GitFolders()
      ..folders['/srv'] = _folders(20)
      ..gitRootMissing = true;
    await _openPicker(tester, gateway);
    await tester.pumpAndSettle();
    expect(gateway.asked, hasLength(4));
  });

  testWidgets('opening another folder drops what waits for the last one', (
    tester,
  ) async {
    final gate = Completer<void>();
    final gateway = _GitFolders()
      ..folders['/srv'] = _folders(12)
      ..folders['/srv/d0'] = const [
        ProjectFsEntry(name: 'x', path: '/srv/d0/x', isDirectory: true),
      ]
      ..gate = gate;
    await _openPicker(tester, gateway);
    await tester.tap(find.text('d0'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    gate.complete();
    await tester.pumpAndSettle();
    expect(gateway.asked.where((p) => !p.startsWith('/srv/d0/')), hasLength(4));
    expect(gateway.asked, contains('/srv/d0/x'));
  });

  testWidgets('closing the picker drops what waits', (tester) async {
    final gate = Completer<void>();
    final gateway = _GitFolders()
      ..folders['/srv'] = _folders(12)
      ..gate = gate;
    await _openPicker(tester, gateway);
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    gate.complete();
    await tester.pumpAndSettle();
    expect(gateway.asked, hasLength(4));
  });

  testWidgets('reads of the last listing hold no slot of the new one', (
    tester,
  ) async {
    final gateway = _GitFolders()
      ..folders['/srv'] = _folders(12)
      ..folders['/srv/d0'] = const [
        ProjectFsEntry(name: 'x', path: '/srv/d0/x', isDirectory: true),
      ]
      ..gate = Completer<void>();
    await _openPicker(tester, gateway);
    await tester.tap(find.text('d0'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    // The four of /srv still wait; the new listing is asked at once.
    expect(gateway.asked, contains('/srv/d0/x'));
    gateway.gate!.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('an empty folder opened drops what waits too', (tester) async {
    final gate = Completer<void>();
    final gateway = _GitFolders()
      ..folders['/srv'] = _folders(12)
      ..folders['/srv/d0'] = const []
      ..gate = gate;
    await _openPicker(tester, gateway);
    await tester.tap(find.text('d0'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    gate.complete();
    await tester.pumpAndSettle();
    expect(gateway.asked, hasLength(4));
  });

  testWidgets('a folder opened again is asked again', (tester) async {
    final gateway = _GitFolders()
      ..folders['/srv'] = _folders(2)
      ..folders['/srv/d0'] = const [];
    await _openPicker(tester, gateway);
    await tester.pumpAndSettle();
    await tester.tap(find.text('d0'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('pf1215-crumb-1')));
    await tester.pumpAndSettle();
    expect(gateway.asked.where((p) => p == '/srv/d1'), hasLength(2));
  });

  testWidgets('a 404 stops only its own listing', (tester) async {
    final gateway = _GitFolders()
      ..folders['/srv'] = _folders(6)
      ..folders['/srv/d0'] = const [
        ProjectFsEntry(name: 'x', path: '/srv/d0/x', isDirectory: true),
      ]
      ..repoBranches['/srv/d0/x'] = 'dev'
      ..gitRootMissing = true;
    await _openPicker(tester, gateway);
    await tester.pumpAndSettle();
    gateway.gitRootMissing = false;
    await tester.tap(find.text('d0'));
    await tester.pumpAndSettle();
    expect(find.text('dev'), findsOneWidget);
  });
}
