// «Crear repositorio» on an SSH server without `sh` (Windows): the run
// fails harmlessly and the failure says why in one more line. A thread's
// copy in the one «Cambios» panel (v31, G1) is the chat's Git panel,
// embedded, in agent mode: what WorkGitCopy draws for the thread's ⋯.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/git_hub_screen.dart';
import 'package:hermes_android/core/services/git_review_controller.dart'
    show GitStatusCache;
import 'package:hermes_android/core/work_hermes/work_git_init.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_git_hub_gateway.dart';
import '../support/hilos_redesign_support.dart' show loadAppFonts;
import '../support/work_fake_client.dart';

final Strings _s = StringsEs();

/// Where the fixture's thread runs its git (its worktree).
const _threadPath =
    '/home/me/work/tienda/.worktrees/arreglar-el-inicio-de-sesion';

Finder _key(String key) => find.byKey(ValueKey(key));

void main() {
  setUpAll(loadAppFonts);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    GitStatusCache.instance.clear();
  });

  testWidgets('no `sh` on the server: the failure says so', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final made = <String>[];
    await tester.pumpWidget(
      workApp(
        GitHubScreen(
          gateway: FakeGitHubGateway(status: null),
          connectionId: 'c1',
          repoPath: _threadPath,
          embedded: true,
          agentSaves: true,
          findGitInit: () async => (path) async {
            made.add(path);
            throw const WorkGitInitNoShell();
          },
        ),
      ),
    );
    await settle(tester);
    await tester.tap(_key('git-no-repo-create'));
    await settle(tester);
    await tester.tap(_key('hermes-confirm-dialog-confirm'));
    await settle(tester);
    expect(made, [_threadPath]);
    expect(
      find.text('${_s.hilGitCreateRepoFailed}\n${_s.hilGitCreateRepoNoSh}'),
      findsOneWidget,
    );
    // The notice's own time runs out before the test ends.
    await tester.pump(const Duration(seconds: 10));
  });
}
