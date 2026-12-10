import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/desktop_control_center.dart';
import 'package:hermes_android/core/models/git_review.dart';
import 'package:hermes_android/core/models/session_workspace_move.dart';
import 'package:hermes_android/core/services/chat_folder_controller.dart';
import 'package:hermes_android/core/services/desktop_control_gateway.dart';
import 'package:hermes_android/core/services/session_workspace_gateway.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/chat_folder_widgets.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import 'support/fake_git_hub_gateway.dart';

class _Gateway implements HermesSessionWorkspaceGateway {
  final calls = <String>[];
  Object? treeFailure;
  Object? infoFailure;
  Object? setFailure;
  String normalized = '/srv/app';

  @override
  Future<ProjectTreeSnapshot> projectTree({String? profile}) async {
    calls.add('tree:$profile');
    if (treeFailure case final failure?) throw failure;
    return const ProjectTreeSnapshot(projects: []);
  }

  @override
  Future<SessionFolderInfo> projectFolderInfo(
    String cwd, {
    String? profile,
  }) async {
    calls.add('info:$cwd');
    if (infoFailure case final failure?) throw failure;
    return SessionFolderInfo(cwd: normalized, branch: 'main');
  }

  @override
  Future<void> setSessionWorkingDirectory(String id, String path) async {
    calls.add('set:$id:$path');
    if (setFailure case final failure?) throw failure;
  }

  @override
  Future<SessionWorkspaceMoveResult> moveSessionWorkspace({
    required String sessionKey,
    required String cwd,
    String? profile,
  }) async {
    calls.add('move:$sessionKey:$cwd');
    return SessionWorkspaceMoveResult.tryParse({'cwd': cwd})!;
  }

  @override
  HermesPinnedProjectFiles workspaceFiles(String profile) => _Files();

  @override
  Future<String?> projectDefaultFolder() async => null;
}

class _Files implements HermesPinnedProjectFiles {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();

  Future<Uint8List> readBytes() async => Uint8List(0);
}

void main() {
  late _Gateway gateway;
  late ChatFolderSession session;
  FakeGitHubGateway? git;

  ChatFolderController controller() => ChatFolderController(
    readGateway: () => gateway,
    readGit: () => git,
    readSession: () => session,
    profile: 'coding',
  );

  setUp(() {
    gateway = _Gateway();
    session = (draft: true, runtimeId: null, storedId: null, busy: false);
    git = null;
  });

  test('a server without projects offers nothing', () async {
    gateway.treeFailure = const DesktopControlFailure(
      DesktopControlFailureKind.unsupported,
      code: -32601,
    );
    final folder = controller();
    await folder.probe();
    await folder.probe();
    expect(folder.available, isFalse);
    expect(gateway.calls, ['tree:coding']);
  });

  test('a passing failure is asked again', () async {
    gateway.treeFailure = const DesktopControlFailure(
      DesktopControlFailureKind.unavailable,
    );
    final folder = controller();
    await folder.probe();
    expect(folder.available, isFalse);
    gateway.treeFailure = null;
    await folder.probe();
    expect(folder.available, isTrue);
  });

  test('a draft pick stays here, normalized by the server', () async {
    final folder = controller();
    expect(folder.draftFolder('/from/project'), '/from/project');
    expect(await folder.apply('~/app'), ChatFolderOutcome.applied);
    expect(folder.draftFolder('/from/project'), '/srv/app');
    expect(gateway.calls, ['info:~/app']);
    expect(folder.clearDraftFolder(), ChatFolderOutcome.applied);
    expect(folder.draftFolder('/from/project'), isNull);
  });

  test('a draft keeps the picked path when the read fails', () async {
    gateway.infoFailure = StateError('offline');
    final folder = controller();
    await folder.apply('/srv/other');
    expect(folder.draftFolder(null), '/srv/other');
  });

  test('a live session uses session.cwd.set; 4009 is busy', () async {
    session = (draft: false, runtimeId: 'r1', storedId: 's1', busy: false);
    final folder = controller();
    expect(await folder.apply('/srv/app'), ChatFolderOutcome.applied);
    expect(gateway.calls, ['set:r1:/srv/app']);
    gateway.setFailure = const DesktopControlFailure(
      DesktopControlFailureKind.rejected,
      code: 4009,
    );
    expect(await folder.apply('/srv/app'), ChatFolderOutcome.busy);
    gateway.setFailure = const DesktopControlFailure(
      DesktopControlFailureKind.rejected,
      code: 4017,
    );
    expect(await folder.apply('/gone'), ChatFolderOutcome.missingFolder);
  });

  test('a stored session without runtime is moved', () async {
    session = (draft: false, runtimeId: null, storedId: 's1', busy: false);
    final folder = controller();
    await folder.apply('/srv/app');
    expect(gateway.calls, ['move:s1:/srv/app']);
    expect(folder.movedTo, '/srv/app');
  });

  test('nothing is sent while a turn runs', () async {
    session = (draft: false, runtimeId: 'r1', storedId: 's1', busy: true);
    expect(await controller().apply('/srv/app'), ChatFolderOutcome.busy);
    expect(gateway.calls, isEmpty);
  });

  group('branch', () {
    const branches = [
      ProjectGitBranch(name: 'main', checkedOut: true, isDefault: true),
      ProjectGitBranch(name: 'feature'),
    ];

    Future<ChatFolderController> open(
      WidgetTester tester, {
      required int changed,
    }) async {
      git = FakeGitHubGateway(
        status: GitRepoStatus(branch: 'main', changed: changed),
        branches: branches,
      );
      final folder = controller();
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.hermesRedDark,
          locale: const Locale('es'),
          localizationsDelegates: Strings.localizationsDelegates,
          supportedLocales: Strings.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showChatBranchSheet(
                  context,
                  controller: folder,
                  folder: '/srv/app',
                ),
                child: const Text('abrir'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('abrir'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('cwf150-branch-feature')));
      await tester.pumpAndSettle();
      return folder;
    }

    testWidgets('asks first, says what is uncommitted, cancel does nothing', (
      tester,
    ) async {
      await open(tester, changed: 2);
      expect(find.textContaining('/srv/app'), findsOneWidget);
      expect(find.textContaining('2 cambios'), findsOneWidget);
      expect(find.textContaining('No se fuerza nada'), findsOneWidget);
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();
      expect(git!.switched, isEmpty);
    });

    testWidgets('switches once after the confirmation', (tester) async {
      final folder = await open(tester, changed: 0);
      expect(git!.switched, isEmpty);
      await tester.tap(find.byKey(const ValueKey('cwf150-switch-here')));
      await tester.pumpAndSettle();
      expect(git!.switched, ['feature']);
      expect(folder.checkoutRevision, 1);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('a refusal from git is said in the app words', (tester) async {
      await open(tester, changed: 1);
      git!.writeFailure = const GitActionFailure(GitActionProblem.localChanges);
      await tester.tap(find.byKey(const ValueKey('cwf150-switch-here')));
      await tester.pumpAndSettle();
      expect(git!.switched, isEmpty);
      expect(find.textContaining('Git se detuvo'), findsOneWidget);
      await tester.pump(const Duration(seconds: 10));
    });
  });
}
