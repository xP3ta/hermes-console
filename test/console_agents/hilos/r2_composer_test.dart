// The box of a thread, second round: the recipient does not change while the
// owner writes (desktop review finding 3), helpers that take messages,
// images and files through Hermes' upload (§10.19), and «n de m pruebas»
// only from output a test run really printed (mock f7).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_thread_controller.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_models.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_attachments.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_composer.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_composer_parts.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_sent_attachments.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_test_tally.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_widgets.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'package:hermes_android/core/widgets/attachment_card.dart';
import 'package:hermes_android/core/widgets/chat/console_composer.dart'
    show ConsoleComposer, ConsoleSendButton;
import 'package:hermes_android/core/work_hermes/work_upload.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';

const _claude = 'cas_C0deAAAAAAAAAAAAAAAAAA';
const _codex = 'cas_Rev1ewAAAAAAAAAAAAAAAA';
const _helper = 'cas_He1perAAAAAAAAAAAAAAAA';

/// The fixture's thread with [busy] (a session) as the one working.
Work _work({String? busy = _claude, bool helperTakes = true}) {
  final raw = FakeConsoleAgentsServer.resultOf('work.get')['work'] as Map;
  final json = FakeConsoleAgentsServer.copy(raw.cast<String, dynamic>());
  for (final agent in (json['agents'] as List).cast<Map<String, dynamic>>()) {
    final working = agent['session'] == busy;
    agent['turn'] = working ? 'running' : 'idle';
  }
  for (final sub in (json['subagents'] as List).cast<Map<String, dynamic>>()) {
    if (sub['subagent_id'] == 'sa-0-1a2b3c4d') {
      sub['accepting_steer'] = helperTakes;
    }
  }
  return Work.fromJson(json)!;
}

typedef _Sent = ({
  String text,
  String session,
  bool now,
  List<String>? attachments,
});

class _Harness extends StatefulWidget {
  const _Harness({
    required this.feed,
    required this.work,
    required this.sent,
    this.fail,
  });

  final WorkFeed feed;
  final ValueNotifier<Work> work;
  final List<_Sent> sent;
  final ValueNotifier<Object?>? fail;

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  @override
  Widget build(BuildContext context) => Scaffold(
    body: Align(
      alignment: Alignment.bottomCenter,
      child: ValueListenableBuilder<Work>(
        valueListenable: widget.work,
        builder: (context, work, _) => WorkComposer(
          work: work,
          feed: widget.feed,
          onSend: (text, {required session, required now, attachments}) async {
            final error = widget.fail?.value;
            if (error != null) throw error;
            widget.sent.add((
              text: text,
              session: session,
              now: now,
              attachments: attachments,
            ));
            return WorkDelivery.now;
          },
          onBot: (_, _) async {},
        ),
      ),
    ),
  );
}

void _view(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<({FakeWork env, WorkFeed feed})> _open(
  WidgetTester tester, {
  required ValueNotifier<Work> work,
  required List<_Sent> sent,
  List<String>? features,
  ValueNotifier<Object?>? fail,
  double scale = 1,
}) async {
  final env = FakeWork(features: features);
  final feed = WorkFeed.acquire(env.connection, hub: env.hub);
  addTearDown(feed.release);
  await tester.pumpWidget(
    workApp(
      _Harness(feed: feed, work: work, sent: sent, fail: fail),
      textScale: scale,
    ),
  );
  await settle(tester);
  return (env: env, feed: feed);
}

/// The box's recipient names [name] (v2 mock: the «Para …» button is
/// gone). At rest the thin box draws no mark (v29): the field takes the
/// focus and the chip drawn under the text says who gets the message.
Future<bool> _for(WidgetTester tester, String name) async {
  if (!tester.widget<EditableText>(_field).focusNode.hasFocus) {
    await tester.tap(_field);
    await settle(tester);
  }
  final chip = find.descendant(
    of: find.byKey(const ValueKey('composer-control-row')),
    matching: find.byWidgetPredicate(
      (w) => w is WorkRecipientChip && w.name == name,
    ),
  );
  return chip.evaluate().length == 1;
}

/// While nobody writes the box keeps no focus (focus fixes the recipient):
/// its hint names who gets the message.
bool _hintFor(String name) {
  final box =
      find.byKey(const ValueKey('work-composer-box')).evaluate().single.widget
          as ConsoleComposer;
  return box.hintText?.contains(name) ?? false;
}

/// The box's field and send button (the thread's box is the chat's own
/// [ConsoleComposer] since the v2 mock).
final Finder _field = find.descendant(
  of: find.byKey(const ValueKey('work-composer-box')),
  matching: find.byType(EditableText),
);
final Finder _sendButton = find.byType(ConsoleSendButton);

/// Lets the real file reads and the fake answers of an upload finish.
Future<void> _io(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() {
    debugWorkAttachmentPicker = null;
    debugWorkAttachmentUploader = null;
  });

  group('recipient (desktop finding 3)', () {
    testWidgets('follows the busy agent while nobody writes', (tester) async {
      _view(tester, const Size(412, 915));
      final work = ValueNotifier(_work());
      final sent = <_Sent>[];
      await _open(tester, work: work, sent: sent);
      expect(_hintFor('Claude Code'), isTrue);
      work.value = _work(busy: _codex);
      await tester.pump();
      expect(_hintFor('Codex'), isTrue);
      await endWork(tester);
    });

    testWidgets('stays put once the owner starts writing', (tester) async {
      _view(tester, const Size(412, 915));
      final work = ValueNotifier(_work());
      final sent = <_Sent>[];
      await _open(tester, work: work, sent: sent);
      await tester.tap(_field);
      await tester.enterText(_field, 'Usa 7 días exactos');
      await tester.pump();
      // Claude's turn ends and Codex starts while the owner writes.
      work.value = _work(busy: _codex);
      await tester.pump();
      expect(await _for(tester, 'Claude Code'), isTrue);
      await settle(tester);
      await tester.tap(_sendButton);
      await settle(tester);
      expect(sent.single.session, _claude);
      expect(sent.single.text, 'Usa 7 días exactos');
      // Sent and left: it follows whoever works again.
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      work.value = _work(busy: _codex);
      await tester.pump();
      expect(_hintFor('Codex'), isTrue);
      await endWork(tester);
    });
  });

  group('helpers as recipients (§10.17)', () {
    test('only a requested helper that takes messages is listed', () {
      final targets = workTargets(_work());
      final helper = targets.whereType<WorkAgentTarget>().firstWhere(
        (t) => t.agent.session == _helper,
      );
      expect(workSendAddress(helper.agent), 'sa-0-1a2b3c4d');
      expect(
        workSendAddress(
          targets
              .whereType<WorkAgentTarget>()
              .firstWhere((t) => t.agent.session == _claude)
              .agent,
        ),
        _claude,
      );
      final closed = workTargets(_work(helperTakes: false));
      expect(
        closed.whereType<WorkAgentTarget>().map((t) => t.agent.session),
        isNot(contains(_helper)),
      );
    });

    test('a busy helper never becomes the default recipient', () {
      final target = workDefaultTarget(_work(busy: _helper));
      expect(target, isNot(isA<WorkAgentTarget>()));
    });
  });

  group('attachments (§10.19)', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('work-attach-');
    });
    tearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    Future<List<({String path, String name, bool image})>> files() async {
      final png = File('${dir.path}/captura pantalla.png')
        ..writeAsBytesSync(List.filled(64, 7));
      final log = File('${dir.path}/app.log')..writeAsStringSync('error\n');
      return [
        (path: png.path, name: 'captura pantalla.png', image: true),
        (path: log.path, name: 'app.log', image: false),
      ];
    }

    void numbered(FakeWork env) {
      var n = 0;
      env.client.answers['attachments.prepare'] = (params) {
        final result = FakeConsoleAgentsServer.resultOf('attachments.prepare');
        final id = 'att_Test${n++}AAAAAAAAAAAAAAAAAA';
        (result['attachment'] as Map)['id'] = id;
        (result['attachment'] as Map)['name'] = params['name'];
        return result;
      };
    }

    Future<void> pick(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('composer-add')));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      await tester.tap(find.byIcon(HIcons.attach_file_rounded).last);
      await tester.pump();
      await _io(tester);
    }

    for (final size in const [Size(360, 780), Size(933, 704)]) {
      for (final scale in const [1.0, 1.6]) {
        testWidgets('upload, chips and send, ${size.width} × $scale', (
          tester,
        ) async {
          final semantics = tester.ensureSemantics();
          _view(tester, size);
          final picked = await tester.runAsync(files);
          debugWorkAttachmentPicker = (_) async => picked;
          final uploads = <(String, String, Map<String, String>)>[];
          debugWorkAttachmentUploader =
              (
                connection,
                slot, {
                required localPath,
                required filename,
              }) async {
                uploads.add((slot.route, filename, slot.fields));
              };
          final work = ValueNotifier(_work());
          final sent = <_Sent>[];
          final opened = await _open(
            tester,
            work: work,
            sent: sent,
            scale: scale,
          );
          final env = opened.env;
          numbered(env);
          await pick(tester);
          expect(find.byType(AttachmentCard), findsNWidgets(2));
          expect(env.client.sent('attachments.prepare').map((p) => p['name']), [
            'captura pantalla.png',
            'app.log',
          ]);
          expect(uploads.map((u) => u.$1).toSet(), {workUploadRoute});
          expect(uploads.first.$3['overwrite'], 'false');
          expect(
            find.byKey(const ValueKey('work-attachments-note')),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          // Only attachments: the text may stay empty.
          await tester.tap(_sendButton);
          await settle(tester);
          expect(sent.single.text, isEmpty);
          expect(sent.single.attachments, [
            'att_Test0AAAAAAAAAAAAAAAAAA',
            'att_Test1AAAAAAAAAAAAAAAAAA',
          ]);
          expect(find.byType(AttachmentCard), findsNothing);
          // Sent ids are spent, never dropped.
          expect(env.client.sent('attachments.drop'), isEmpty);
          // Its private copy is gone once sent (security review finding
          // 12); these 64 bytes are no image, so no thumbnail is kept.
          expect(
            WorkSentAttachments.instance.localPathOf(
              'att_Test0AAAAAAAAAAAAAAAAAA',
            ),
            isNull,
          );
          semantics.dispose();
          await endWork(tester);
        });
      }
    }

    testWidgets('a refused message keeps its chips; an expired id re-uploads', (
      tester,
    ) async {
      _view(tester, const Size(412, 915));
      final picked = await tester.runAsync(files);
      debugWorkAttachmentPicker = (_) async => picked;
      debugWorkAttachmentUploader =
          (connection, slot, {required localPath, required filename}) async {};
      final work = ValueNotifier(_work());
      final sent = <_Sent>[];
      final fail = ValueNotifier<Object?>(
        const ConsoleAgentsRpcException(
          method: 'work.send',
          code: -32000,
          reason: ConsoleAgentsRpcReason.refused,
          message: 'not started',
        ),
      );
      final opened = await _open(tester, work: work, sent: sent, fail: fail);
      numbered(opened.env);
      await pick(tester);
      await tester.tap(_sendButton);
      await settle(tester);
      expect(find.byType(AttachmentCard), findsNWidgets(2));
      expect(opened.env.client.sent('attachments.drop'), isEmpty);
      tester
          .state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger))
          .clearSnackBars();
      await settle(tester);
      fail.value = const ConsoleAgentsRpcException(
        method: 'work.send',
        code: -32000,
        reason: ConsoleAgentsRpcReason.notFound,
        message: '',
      );
      await tester.tap(_sendButton);
      await settle(tester);
      // Both chips must go up again before the next send.
      final send = tester.widget<ConsoleSendButton>(_sendButton);
      expect(send.enabled, isFalse);
      expect(find.text(_Es.expired), findsWidgets);
      await endWork(tester);
    });

    testWidgets('a refused message keeps its ids usable (1.2.0-c29)', (
      tester,
    ) async {
      _view(tester, const Size(412, 915));
      final picked = await tester.runAsync(files);
      debugWorkAttachmentPicker = (_) async => picked;
      debugWorkAttachmentUploader =
          (connection, slot, {required localPath, required filename}) async {};
      final sent = <_Sent>[];
      final fail = ValueNotifier<Object?>(
        const ConsoleAgentsRpcException(
          method: 'work.send',
          code: -32000,
          reason: ConsoleAgentsRpcReason.refused,
          message: 'the agent is off',
        ),
      );
      final opened = await _open(
        tester,
        work: ValueNotifier(_work()),
        sent: sent,
        fail: fail,
      );
      numbered(opened.env);
      await pick(tester);
      await tester.tap(_sendButton);
      await settle(tester);
      tester
          .state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger))
          .clearSnackBars();
      await settle(tester);
      fail.value = null;
      await tester.tap(_sendButton);
      await settle(tester);
      // The same ids go: nothing was uploaded or prepared again.
      expect(sent.last.attachments, [
        'att_Test0AAAAAAAAAAAAAAAAAA',
        'att_Test1AAAAAAAAAAAAAAAAAA',
      ]);
      expect(opened.env.client.sent('attachments.prepare'), hasLength(2));
      expect(opened.env.client.sent('attachments.drop'), isEmpty);
      await endWork(tester);
    });

    testWidgets('a chip that failed to go up goes up again on «Retry»', (
      tester,
    ) async {
      _view(tester, const Size(412, 915));
      final picked = await tester.runAsync(files);
      debugWorkAttachmentPicker = (_) async => picked!.take(1).toList();
      var uploads = 0;
      debugWorkAttachmentUploader =
          (connection, slot, {required localPath, required filename}) async {
            uploads++;
            if (uploads == 1) throw const FileSystemException('network');
          };
      final sent = <_Sent>[];
      final opened = await _open(
        tester,
        work: ValueNotifier(_work()),
        sent: sent,
      );
      numbered(opened.env);
      await pick(tester);
      final retry = find.byTooltip(StringsEs().chaRetryAttachment);
      expect(retry, findsOneWidget);
      await tester.tap(retry);
      await _io(tester);
      await settle(tester);
      // Prepared and uploaded again, with a new id.
      expect(uploads, 2);
      expect(opened.env.client.sent('attachments.prepare'), hasLength(2));
      expect(retry, findsNothing);
      await tester.tap(_sendButton);
      await settle(tester);
      expect(sent.single.attachments, ['att_Test1AAAAAAAAAAAAAAAAAA']);
      await endWork(tester);
    });

    testWidgets('removing a chip gives its id back', (tester) async {
      _view(tester, const Size(412, 915));
      final picked = await tester.runAsync(files);
      debugWorkAttachmentPicker = (_) async => picked!.take(1).toList();
      debugWorkAttachmentUploader =
          (connection, slot, {required localPath, required filename}) async {};
      final opened = await _open(
        tester,
        work: ValueNotifier(_work()),
        sent: [],
      );
      numbered(opened.env);
      await pick(tester);
      await tester.tap(find.byTooltip('Quitar adjunto').first);
      await settle(tester);
      expect(find.byType(AttachmentCard), findsNothing);
      expect(opened.env.client.sent('attachments.drop').single, {
        'attachment': 'att_Test0AAAAAAAAAAAAAAAAAA',
      });
      await endWork(tester);
    });

    testWidgets('without the word there is no attach button', (tester) async {
      _view(tester, const Size(412, 915));
      await _open(
        tester,
        work: ValueNotifier(_work()),
        sent: [],
        features: [
          for (final f in FakeConsoleAgentsServer.allFeatures)
            if (f != 'work_attachments') f,
        ],
      );
      expect(find.byKey(const ValueKey('composer-add')), findsNothing);
      await endWork(tester);
    });

    test('what each failure means', () {
      expect(
        WorkAttachmentsController.problemFor(const WorkUploadRejected(413)),
        WorkAttachmentProblem.tooLarge,
      );
      expect(
        WorkAttachmentsController.problemFor(const WorkUploadRejected(403)),
        WorkAttachmentProblem.refused,
      );
      expect(
        WorkAttachmentsController.problemFor(const WorkUploadRouteRefused()),
        WorkAttachmentProblem.refused,
      );
      ConsoleAgentsRpcException rpc(ConsoleAgentsRpcReason reason) =>
          ConsoleAgentsRpcException(
            method: 'attachments.prepare',
            code: -32000,
            reason: reason,
            message: '',
          );
      expect(
        WorkAttachmentsController.problemFor(
          rpc(ConsoleAgentsRpcReason.tooLarge),
        ),
        WorkAttachmentProblem.tooLarge,
      );
      expect(
        WorkAttachmentsController.problemFor(rpc(ConsoleAgentsRpcReason.limit)),
        WorkAttachmentProblem.serverFull,
      );
      expect(
        WorkAttachmentsController.problemFor(
          rpc(ConsoleAgentsRpcReason.hostUnreachable),
        ),
        WorkAttachmentProblem.hostUnreachable,
      );
      expect(
        WorkAttachmentsController.problemFor(const FileSystemException('gone')),
        WorkAttachmentProblem.unreadable,
      );
    });

    test('an upload never goes to another route than Hermes\' own', () async {
      final slot = WorkAttachmentSlot.fromJson({
        'attachment': {'id': 'att_x', 'name': 'a.png'},
        'upload': {
          'route': '/api/plugins/evil/upload',
          'file_field': 'file',
          'fields': {'path': '/tmp/x'},
        },
      })!;
      await expectLater(
        uploadWorkAttachment(
          FakeWork().connection,
          slot,
          localPath: '/nonexistent',
          filename: 'a.png',
        ),
        throwsA(isA<WorkUploadRouteRefused>()),
      );
    });
  });

  group('tests count (mock f7)', () {
    test('known runners', () {
      for (final command in const [
        'npm test',
        'pnpm run test -- sesion',
        'npx vitest run',
        'pytest -q',
        'python -m pytest tests/',
        'cargo test --all',
        'go test ./...',
        'flutter test test/a_test.dart',
        'cd app && npm test',
      ]) {
        expect(isWorkTestCommand(command), isTrue, reason: command);
      }
      for (final command in const ['git status', 'npm install', 'ls tests']) {
        expect(isWorkTestCommand(command), isFalse, reason: command);
      }
    });

    test('each format, only what it printed', () {
      const t = WorkTestTally.new;
      expect(
        parseWorkTestOutput('Tests:       1 failed, 2 passed, 3 total\n'),
        t(passed: 2, total: 3),
      );
      expect(
        parseWorkTestOutput(
          ' Test Files  1 passed (1)\n      Tests  3 passed (3)\n',
        ),
        t(passed: 3, total: 3),
      );
      expect(
        parseWorkTestOutput('===== 3 passed, 1 failed in 0.12s =====\n'),
        t(passed: 3, total: 4),
      );
      expect(
        parseWorkTestOutput(
          'test result: ok. 3 passed; 0 failed; 0 ignored\n'
          'test result: FAILED. 1 passed; 1 failed; 0 ignored\n',
        ),
        t(passed: 4, total: 5),
      );
      expect(
        parseWorkTestOutput('  3 passing (12ms)\n  1 failing\n'),
        t(passed: 3, total: 4),
      );
      expect(
        parseWorkTestOutput('# tests 3\n# pass 3\n# fail 0\n'),
        t(passed: 3, total: 3),
      );
      expect(
        parseWorkTestOutput('00:01 +2: a\n00:02 +3 -1: Some tests failed.\n'),
        t(passed: 3, total: 4),
      );
      expect(
        parseWorkTestOutput(
          '--- PASS: TestA (0.00s)\n--- PASS: TestB (0.00s)\n'
          '--- FAIL: TestC (0.00s)\n',
        ),
        t(passed: 2, total: 3),
      );
      expect(
        parseWorkTestOutput('\x1b[32m  3 passing\x1b[0m\n'),
        t(passed: 3, total: 3),
      );
      expect(parseWorkTestOutput('ok   tienda 0.01s\n'), isNull);
      expect(parseWorkTestOutput(''), isNull);
    });

    test('a thread counts the last test run whose output it saw', () async {
      // Only a server without `test_tally` (§10.21) leaves the app to read
      // a live Codex output; a counting server is r3_tally_forges_test.
      final client = FakeWork(
        features: [
          for (final w in FakeConsoleAgentsServer.allFeatures)
            if (w != WorkFeature.testTally) w,
        ],
      ).client;
      final thread = AgentThreadController.open(
        client,
        AgentSession.fromJson({
          'id': _claude,
          'agent': 'codex',
          'cwd': '/x',
          'state': 'idle',
        })!,
      );
      addTearDown(thread.dispose);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      AgentEvent event(int seq, String type, Map<String, dynamic> p) =>
          AgentEvent(
            sessionId: _claude,
            seq: seq,
            type: type,
            payload: p,
            ts: seq.toDouble(),
          );
      thread.debugApplyLive([
        event(900, 'tool.start', {
          'tool_id': 't1',
          'name': 'terminal',
          'detail': 'npm test',
        }),
        event(0, 'tool.output', {
          'tool_id': 't1',
          'text': 'Tests:       3 passed, 3 total\n',
        }),
        event(901, 'tool.start', {
          'tool_id': 't2',
          'name': 'terminal',
          'detail': 'git status',
        }),
        event(0, 'tool.output', {'tool_id': 't2', 'text': '2 passing\n'}),
      ]);
      expect(workTestTally([thread]), const WorkTestTally(passed: 3, total: 3));
      // A test run whose output was not seen (Claude, ACP, a reopened
      // thread): no count.
      thread.debugApplyLive([
        event(902, 'tool.start', {
          'tool_id': 't3',
          'name': 'terminal',
          'detail': 'pytest',
        }),
      ]);
      expect(workTestTally([thread]), const WorkTestTally(passed: 3, total: 3));
    });

    testWidgets('the line under the summary', (tester) async {
      _view(tester, const Size(360, 780));
      var asked = 0;
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: WorkFinishedExtras(
              work: _work(),
              tests: const WorkTestTally(passed: 3, total: 3),
              onAskSummary: () => asked++,
            ),
          ),
          textScale: 1.6,
        ),
      );
      expect(find.text('3 de 3 pruebas'), findsOneWidget);
      await tester.tap(find.text('Pedir resumen'));
      expect(asked, 1);
      expect(tester.takeException(), isNull);
      // A thread the server did not count, without a bot: nothing.
      final uncounted = Work.fromJson({
        'id': 'wrk_x',
        'title': 't',
        'state': 'done',
      })!;
      await tester.pumpWidget(
        workApp(Scaffold(body: WorkFinishedExtras(work: uncounted))),
      );
      expect(find.byType(Wrap), findsNothing);
    });
  });
}

/// The Spanish texts the tests look for.
abstract final class _Es {
  static const String expired =
      'Un adjunto ya no vale (se usó, se quitó o tiene más de un día). '
      'Vuelve a subirlo.';
}
