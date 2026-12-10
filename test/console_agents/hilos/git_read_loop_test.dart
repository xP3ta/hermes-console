// «Cambios» reads a thread's files again whenever asked (a tick of its
// refresh signal, a pull, «Crear repositorio»): whoever asks gets a read
// that started after asking, an older answer never overwrites a newer
// one, and what waits on a read (the pull's spinner) always ends. The
// thread's copy in the one panel (v31, G1) is the chat's Git panel,
// embedded, as WorkGitCopy draws it.
//
// Not kept from the thread's own view (carril cambios r2, 2 Dec): its
// reads in loops of at most three turns (each ask is now a read of its
// own and the newest wins), and the read again when the plugin counts
// the thread's changes anew: nothing in the app ticks the copy's refresh
// signal yet.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/git_review.dart';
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

/// A folder read on cue: what it holds is taken as a read starts.
final class _Folder extends FakeGitHubGateway {
  _Folder(this.reload);

  /// The copy's refresh signal: each tick asks for a read.
  final ValueNotifier<int> reload;

  int reads = 0;

  /// Reads still to ask for another one as they end.
  int chain = 0;

  /// How long read number n takes to answer (none: at once).
  Duration Function(int read)? lasts;

  /// Called as read number n starts (after what it answers was taken).
  void Function(int read)? onStart;

  /// Holds the next status read; what it answers is taken as it starts.
  Completer<void>? statusHold;

  @override
  Future<GitRepoStatus?> gitRepoStatus(String repoPath) async {
    final answer = status;
    final hold = statusHold;
    statusHold = null;
    if (hold != null) await hold.future;
    return answer;
  }

  @override
  Future<GitReviewList> gitReviewList(
    String repoPath, {
    GitReviewScope scope = GitReviewScope.uncommitted,
  }) async {
    final read = ++reads;
    final answer = await super.gitReviewList(repoPath, scope: scope);
    onStart?.call(read);
    final wait = lasts?.call(read) ?? Duration.zero;
    if (wait > Duration.zero) await Future<void>.delayed(wait);
    if (chain > 0) {
      chain--;
      reload.value++;
    }
    return answer;
  }
}

_Folder _folder() {
  final reload = ValueNotifier(0);
  addTearDown(reload.dispose);
  return _Folder(reload);
}

Finder _key(String key) => find.byKey(ValueKey(key));

void main() {
  setUpAll(loadAppFonts);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    GitStatusCache.instance.clear();
  });

  /// The thread's copy over [folder]: its own tab (with «Guardar») or,
  /// with [gitInit], its ⋯ in agent mode, where a folder that is no
  /// repository can become one.
  Future<void> pumpHost(
    WidgetTester tester,
    _Folder folder, {
    WorkGitInit? gitInit,
  }) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      workApp(
        GitHubScreen(
          gateway: folder,
          connectionId: 'c1',
          repoPath: _threadPath,
          embedded: true,
          saves: gitInit == null,
          agentSaves: gitInit != null,
          refreshSignal: folder.reload,
          findGitInit: () async => gitInit,
        ),
      ),
    );
    await settle(tester);
  }

  testWidgets('asked while a read runs: a later read answers', (tester) async {
    final folder = _folder()
      ..files = [const GitReviewFile(path: 'lib/viejo.dart', added: 1)];
    await pumpHost(tester, folder);
    expect(find.text('viejo.dart'), findsOneWidget);
    final first = folder.reads;
    // A read is asked; as it starts the folder changes and a read is asked
    // again. The first one answers last, with what it took.
    folder.lasts = (read) =>
        read == first + 1 ? const Duration(milliseconds: 300) : Duration.zero;
    folder.onStart = (read) {
      if (read != first + 1) return;
      folder.files = [const GitReviewFile(path: 'lib/nuevo.dart', added: 2)];
      folder.reload.value++;
    };
    folder.reload.value++;
    await settle(tester);
    expect(folder.reads, first + 2);
    expect(find.textContaining('nuevo.dart'), findsWidgets);
    expect(find.textContaining('viejo.dart'), findsNothing);
    await endWork(tester);
  });

  testWidgets('git init while an older read runs: read after it', (
    tester,
  ) async {
    final folder = _folder()..status = null;
    final older = Completer<void>();
    Future<void> init(String path) async {
      // A read starts before the repository is there, and answers late.
      folder.statusHold = older;
      folder.reload.value++;
      folder.status = const GitRepoStatus(branch: 'main');
    }

    await pumpHost(tester, folder, gitInit: init);
    expect(_key('git-no-repo'), findsOneWidget);
    await tester.tap(_key('git-no-repo-create'));
    await settle(tester);
    await tester.tap(_key('hermes-confirm-dialog-confirm'));
    await settle(tester);
    expect(folder.statusHold, isNull);
    expect(_key('git-no-repo'), findsNothing);
    older.complete();
    await settle(tester);
    expect(_key('git-no-repo'), findsNothing);
    expect(find.textContaining(_s.hilGitCreateRepoFailed), findsNothing);
    expect(find.text(_s.hilGitCreateRepoNotSeen), findsNothing);
    await endWork(tester);
  });

  testWidgets('reads asked without pause: the pull\'s spinner still ends', (
    tester,
  ) async {
    final folder = _folder();
    folder.lasts = (_) => const Duration(milliseconds: 100);
    await pumpHost(tester, folder);
    folder.chain = 1000;
    await tester.fling(_key('git-state-no-diffs'), const Offset(0, 400), 1000);
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    // Reads still go on, and the pull that asked for one is done.
    expect(folder.chain, greaterThan(0));
    expect(find.byType(RefreshProgressIndicator), findsNothing);
    folder.chain = 0;
    await settle(tester);
    await endWork(tester);
  });
}
