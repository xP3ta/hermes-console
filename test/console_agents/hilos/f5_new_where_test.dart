// F5 (mocks v2 04, 05 and 06): «Nuevo hilo» creates at once (no computer
// picker since 30 nov), the computers are a sheet, the fingerprint has its
// own sheet, «Añadir equipo» sends exactly what `hosts.add` takes, and
// importing a key needs the server.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_actions.dart'
    show workFullWarnedKey;
import 'package:hermes_android/core/console_agents/ui/work/work_add_host_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_clone_sheet.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_form_fields.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_hosts_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_new_sheet.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/design/list.dart';
import 'package:hermes_android/core/design/tokens.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_console_agents_server.dart';
import '../support/hilos_redesign_support.dart' show loadAppFonts;
import '../support/work_fake_client.dart';

final _s = StringsEs();
const _lab = 'ssh_Lab0AAAAAAAAAAAAAAAAAA';
const _new = 'ssh_Pruebas0AAAAAAAAAAAAA';
const _fingerprint = 'SHA256:7Jq3xK9pVw2mT0aYc4Hn8LbRd5eFg1uZs6oXi3QkN+A';

Finder _key(String key) => find.byKey(ValueKey(key));

void _view(WidgetTester tester, [Size size = const Size(412, 915)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await settle(tester);
}

/// The hosts of the fixture plus one not confirmed yet.
Map<String, dynamic> _hosts() {
  final hosts = FakeConsoleAgentsServer.resultOf('hosts.list');
  (hosts['hosts'] as List<dynamic>).add({
    'id': _new,
    'kind': 'ssh',
    'label': 'Servidor de pruebas',
    'host': 'pruebas.example',
    'user': 'me',
    'port': 22,
    'fingerprint': _fingerprint,
    'trusted': false,
    'last_ok_at': null,
  });
  return hosts;
}

Future<WorkFeed> _readyFeed(WidgetTester tester, FakeWork env) async {
  await tester.pumpWidget(workApp(const SizedBox()));
  final feed = WorkFeed.acquire(env.connection, hub: env.hub);
  await settle(tester);
  expect(feed.state, WorkFeedState.ready);
  return feed;
}

Future<void> _newThread(
  WidgetTester tester,
  FakeWork env,
  WorkFeed feed,
) async {
  await tester.pumpWidget(
    workApp(
      WorkNewScreen(
        connection: env.connection,
        feed: feed,
        hub: env.hub,
        folder: '/home/me/work/tienda',
      ),
    ),
  );
  await settle(tester);
}

void main() {
  setUpAll(loadAppFonts);
  setUp(
    () => SharedPreferences.setMockInitialValues({workFullWarnedKey: true}),
  );
  tearDown(() {
    WorkFeed.disposeShared();
  });

  group('Nuevo hilo (mock 04)', () {
    testWidgets('the brief box counts inside; team as chips, the coder '
        'marked; «Dónde» one group', (tester) async {
      _view(tester);
      final env = FakeWork();
      final feed = await _readyFeed(tester, env);
      await _newThread(tester, env, feed);
      expect(tester.takeException(), isNull);
      // One box with its count inside it.
      final box = find.byType(WorkBriefBox);
      expect(box, findsOneWidget);
      expect(
        find.descendant(of: box, matching: find.text('0/8000')),
        findsOneWidget,
      );
      expect(find.text(_s.hilNewWhatToDo), findsOneWidget);
      // No title field any more: the brief names the thread.
      expect(_key('work-new-title'), findsNothing);
      // «Quién trabaja»: chips, the coder marked, the reviewer not.
      expect(find.text(_s.hilNewWho.toUpperCase()), findsOneWidget);
      final code = tester.widget<WorkTeamChip>(_key('work-new-code'));
      final review = tester.widget<WorkTeamChip>(_key('work-new-review'));
      expect(code.marked, isTrue);
      expect(review.marked, isFalse);
      expect(code.label, 'Claude Code');
      expect(
        tester.widget<WorkTeamChip>(_key('work-new-add-agent')).label,
        _s.hilNewAgentChip,
      );
      // Chips sit on one line at 412 dp, each a 48 dp target.
      final top = tester.getTopLeft(_key('work-new-code')).dy;
      for (final key in ['work-new-review', 'work-new-add-agent']) {
        expect(tester.getTopLeft(_key(key)).dy, top, reason: key);
        expect(tester.getSize(_key(key)).height, HermesSpace.tap);
      }
      // «Dónde»: folder and copy in one group; no computer picker (owner,
      // 30 nov: Hermes chooses where) and no permissions (born «Todo»).
      expect(find.text(_s.hilNewWhere.toUpperCase()), findsOneWidget);
      expect(_key('work-new-computer'), findsNothing);
      for (final key in ['work-new-folder']) {
        expect(tester.getSize(_key(key)).height, HermesPaneScale.row);
      }
      // Screen readers can press the chips, and hear the role.
      final semantics = tester.ensureSemantics();
      expect(
        tester.getSemantics(
          find.bySemanticsLabel('Claude Code · ${_s.hilRoleCode}'),
        ),
        matchesSemantics(
          isButton: true,
          hasTapAction: true,
          label: 'Claude Code · ${_s.hilRoleCode}',
        ),
      );
      expect(_key('work-new-permissions'), findsNothing);
      semantics.dispose();
      // The link is a quiet row until it is wanted.
      expect(_key('work-new-link'), findsNothing);
      await _tap(tester, _key('work-new-add-link'));
      expect(_key('work-new-link'), findsOneWidget);
      await endWork(tester);
    });

    testWidgets('«Crear hilo» creates at once: no confirmation, no «Empezar»', (
      tester,
    ) async {
      _view(tester);
      final env = FakeWork();
      final feed = await _readyFeed(tester, env);
      await _newThread(tester, env, feed);
      expect(find.text(_s.hilStart), findsNothing);
      final create = _key('work-new-create');
      expect(
        find.descendant(of: create, matching: find.text(_s.hilNewCreate)),
        findsOneWidget,
      );
      await tester.enterText(_key('work-new-brief'), 'Arregla el login');
      await settle(tester);
      expect(find.text('16/8000'), findsOneWidget);
      await _tap(tester, create);
      // No dialog of any kind before the request.
      expect(find.byType(AlertDialog), findsNothing);
      expect(_key('hermes-confirm-dialog'), findsNothing);
      final sent = env.client.sent('work.create').single;
      expect(sent['brief'], 'Arregla el login');
      expect(sent['title'], 'Arregla el login');
      // Created and set going by the same request.
      expect(sent['start'], isTrue);
      expect(sent['permissions'], 'full');
      expect(sent['confirm_full'], isTrue);
      expect(env.client.sent('work.confirm'), isEmpty);
      await endWork(tester);
    });

    testWidgets('«Todo» is not warned of, not even the first time on a '
        'phone', (tester) async {
      SharedPreferences.setMockInitialValues({});
      _view(tester);
      final env = FakeWork();
      final feed = await _readyFeed(tester, env);
      await _newThread(tester, env, feed);
      await tester.enterText(_key('work-new-brief'), 'Arregla el login');
      await settle(tester);
      await _tap(tester, _key('work-new-create'));
      expect(find.text(_s.hilFullTitle), findsNothing);
      final sent = env.client.sent('work.create').single;
      expect(sent['permissions'], 'full');
      expect(sent['confirm_full'], isTrue);
      await endWork(tester);
    });

    testWidgets('opened as a page of its own: ✕ at the start of the header', (
      tester,
    ) async {
      _view(tester);
      final env = FakeWork();
      final feed = await _readyFeed(tester, env);
      await tester.pumpWidget(
        workApp(
          Builder(
            builder: (context) => Scaffold(
              body: Column(
                children: [
                  TextButton(
                    onPressed: () => showNewWork(
                      context,
                      env.connection,
                      feed,
                      hub: env.hub,
                    ),
                    child: const Text('nuevo'),
                  ),
                  TextButton(
                    onPressed: () => showWorkClone(context, feed: feed),
                    child: const Text('clonar'),
                  ),
                  TextButton(
                    onPressed: () => showWorkAddHost(context, feed),
                    child: const Text('equipo'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      for (final (button, page) in [
        ('nuevo', WorkNewScreen),
        ('clonar', WorkCloneScreen),
        ('equipo', WorkAddHostScreen),
      ]) {
        await _tap(tester, find.text(button));
        expect(find.byType(page), findsOneWidget);
        final close = find.descendant(
          of: find.byType(page),
          matching: find.byType(CloseButton),
        );
        expect(close, findsOneWidget, reason: button);
        await _tap(tester, close);
        expect(find.byType(page), findsNothing);
      }
      await endWork(tester);
    });

  });

  group('¿Dónde trabaja? (mock 05)', () {

    testWidgets('«Confirmar»: «Cancelar» trusts nothing; «Es la misma» calls '
        'hosts.trust with exactly the fingerprint shown', (tester) async {
      _view(tester);
      final env = FakeWork();
      env.client.answers['hosts.list'] = (_) => _hosts();
      env.client.answers['hosts.trust'] = (p) {
        final host = Map<String, dynamic>.from(
          (_hosts()['hosts'] as List<dynamic>).last as Map,
        )..['trusted'] = true;
        return {'host': host};
      };
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: WorkHostsSheet(connection: env.connection, hub: env.hub),
          ),
        ),
      );
      await settle(tester);
      await _tap(tester, _key('work-host-confirm-$_new'));
      expect(find.text(_s.hilNewTrustTitle('Servidor de pruebas')), findsOne);
      final shown = tester.widget<SelectableText>(
        find.descendant(
          of: _key('work-trust-fingerprint'),
          matching: find.byType(SelectableText),
        ),
      );
      expect(shown.data, _fingerprint);
      expect(shown.style?.fontFamily, HermesType.monoFamily);
      expect(find.text(_s.hilNewTrustBody), findsOneWidget);
      await _tap(tester, _key('work-trust-cancel'));
      expect(env.client.sent('hosts.trust'), isEmpty);
      await _tap(tester, _key('work-host-confirm-$_new'));
      await _tap(tester, _key('work-trust-same'));
      expect(env.client.sent('hosts.trust'), [
        {'host': _new, 'fingerprint': _fingerprint},
      ]);
      await endWork(tester);
    });

    testWidgets('a long press shows what can be done, «Quitar equipo» too', (
      tester,
    ) async {
      _view(tester);
      final env = FakeWork();
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: WorkHostsSheet(connection: env.connection, hub: env.hub),
          ),
        ),
      );
      await settle(tester);
      expect(find.text(_s.hilNewHostsHint), findsOneWidget);
      await tester.longPress(_key('work-host-row-$_lab'));
      await settle(tester);
      expect(_key('work-host-check-$_lab'), findsOneWidget);
      await _tap(tester, _key('work-host-remove-$_lab'));
      await _tap(tester, find.text(_s.hilRemove).last);
      expect(env.client.sent('hosts.remove'), [
        {'host': _lab},
      ]);
      await endWork(tester);
    });

    test('no route to the old screen: the sheet is the only way', () {
      final source = File(
        'lib/core/console_agents/ui/work/work_hosts_screen.dart',
      ).readAsStringSync();
      expect(source.contains('class WorkHostsScreen'), isFalse);
      expect(source.contains('MaterialPageRoute'), isFalse);
      for (final file in Directory(
        'lib',
      ).listSync(recursive: true).whereType<File>()) {
        if (!file.path.endsWith('.dart')) continue;
        expect(
          file.readAsStringSync().contains('WorkHostsScreen'),
          isFalse,
          reason: file.path,
        );
      }
    });
  });

  group('Añadir equipo (mock 06)', () {
    Future<WorkFeed> open(WidgetTester tester, FakeWork env) async {
      _view(tester);
      final feed = await _readyFeed(tester, env);
      await tester.pumpWidget(workApp(WorkAddHostScreen(feed: feed)));
      await settle(tester);
      return feed;
    }

    Future<void> fill(WidgetTester tester) async {
      await tester.enterText(
        _key('work-add-host-label'),
        'Portátil del taller',
      );
      await tester.enterText(_key('work-add-host-host'), 'taller.example');
      await tester.enterText(_key('work-add-host-user'), 'me');
      await tester.enterText(_key('work-add-host-port'), '2222');
      await settle(tester);
    }

    testWidgets('«La del servidor»: hosts.add without a key', (tester) async {
      final env = FakeWork();
      await open(tester, env);
      expect(find.text(_s.hilNewKeyTitle.toUpperCase()), findsOneWidget);
      expect(
        tester.widget<WorkChoiceRow>(_key('work-add-host-key-server')).selected,
        isTrue,
      );
      expect(_key('work-add-host-key'), findsNothing);
      expect(
        tester.widget<FilledButton>(_key('work-add-host-save')).onPressed,
        isNull,
      );
      await fill(tester);
      expect(find.text(_s.hilNewCheckAndAdd), findsOneWidget);
      await _tap(tester, _key('work-add-host-save'));
      expect(env.client.sent('hosts.add'), [
        {
          'label': 'Portátil del taller',
          'host': 'taller.example',
          'user': 'me',
          'port': 2222,
        },
      ]);
      await endWork(tester);
    });

    testWidgets('«Ruta en el servidor»: an absolute path, sent as key', (
      tester,
    ) async {
      final env = FakeWork();
      await open(tester, env);
      await fill(tester);
      await _tap(tester, _key('work-add-host-key-path'));
      expect(_key('work-add-host-key'), findsOneWidget);
      await tester.enterText(_key('work-add-host-key'), 'id_ed25519');
      await settle(tester);
      expect(find.text(_s.hilTAbsolutePath), findsOneWidget);
      expect(
        tester.widget<FilledButton>(_key('work-add-host-save')).onPressed,
        isNull,
      );
      await tester.enterText(
        _key('work-add-host-key'),
        '/home/me/.ssh/id_ed25519',
      );
      await settle(tester);
      await _tap(tester, _key('work-add-host-save'));
      expect(
        env.client.sent('hosts.add').single['key'],
        '/home/me/.ssh/id_ed25519',
      );
      await endWork(tester);
    });

    testWidgets('«Importar una clave» is greyed out, «Necesita servidor»', (
      tester,
    ) async {
      final env = FakeWork();
      await open(tester, env);
      final import = tester.widget<WorkChoiceRow>(
        _key('work-add-host-key-import'),
      );
      expect(import.onTap, isNull);
      expect(import.muted, isTrue);
      expect(
        find.descendant(
          of: _key('work-add-host-key-import'),
          matching: find.text(_s.hilNewNeedsServer),
        ),
        findsOneWidget,
      );
      await tester.tap(_key('work-add-host-key-import'));
      await settle(tester);
      expect(
        tester.widget<WorkChoiceRow>(_key('work-add-host-key-server')).selected,
        isTrue,
      );
      expect(_key('work-add-host-lock-note'), findsOneWidget);
      await endWork(tester);
    });

    testWidgets('from the sheet: added, then its fingerprint is confirmed', (
      tester,
    ) async {
      _view(tester);
      final env = FakeWork();
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: WorkHostsSheet(connection: env.connection, hub: env.hub),
          ),
        ),
      );
      await settle(tester);
      await _tap(tester, _key('work-hosts-add'));
      expect(find.byType(WorkAddHostScreen), findsOneWidget);
      await fill(tester);
      await _tap(tester, _key('work-add-host-save'));
      expect(env.client.sent('hosts.add'), hasLength(1));
      // The page closed; the fingerprint of what was added is asked.
      expect(find.byType(WorkAddHostScreen), findsNothing);
      expect(_key('work-trust-same'), findsOneWidget);
      await _tap(tester, _key('work-trust-same'));
      expect(env.client.sent('hosts.trust'), hasLength(1));
      await endWork(tester);
    });
  });

  testWidgets('Traer un repositorio (mock 04): link and folder fields, '
      '«Clonar en» (no picker) and «Dentro de» rows, the note, «Clonar» at '
      'the foot', (
    tester,
  ) async {
    _view(tester);
    final env = FakeWork();
    final feed = await _readyFeed(tester, env);
    await tester.pumpWidget(
      workApp(
        WorkCloneScreen(
          feed: feed,
          url: 'https://github.com/acme/tienda.git',
          parent: '/proyectos',
        ),
      ),
    );
    await settle(tester);
    expect(find.text(_s.hilTBringRepo), findsOneWidget);
    expect(find.text(_s.hilNewCloneOn), findsOneWidget);
    expect(find.text(_s.hilNewCloneInside), findsOneWidget);
    expect(find.text('/proyectos'), findsOneWidget);
    expect(find.text(_s.hilTCloneCredsServer), findsOneWidget);
    expect(
      tester.widget<FilledButton>(_key('work-clone-start')).onPressed,
      isNotNull,
    );
    // «Clonar en» says where and opens nothing (owner, 30 nov).
    expect(
      tester.widget<HermesListRow>(_key('work-clone-where')).onTap,
      isNull,
    );
    await endWork(tester);
  });
}
